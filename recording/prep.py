#!/usr/bin/env python3
"""Lab-side preparation for a take: causes the stall and restores the queue.

  prep.py stall    arm a finite Traffic window, hold the bounded DB lock,
                   release it, and verify the queue stays stalled. Leaves it so.
  prep.py status   pending/in-flight, ledger, lock waiters, limits, config.
  prep.py restore  the documented recovery: pause Traffic, +2 MiB, drain,
                   restore 6 MiB, fresh job, verify, trim the queue pods' logs
                   back to their startup lines (no restart, so no wait before
                   the next stall). Run after the take.
                   Refuses when the Lab Repo limit is not 6 or 8 MiB.
  prep.py trim-logs  only the log trim.

Clip B ("traffic grew"), after clip A's PR merged a higher limit:
  prep.py stall-b    same stall at the merged limit (read from values/queue.yaml).
                     Needs the heavier producer build (more jobs per process
                     than the 1500 that fit under 64 MiB). The fill outlasts the
                     lock, so it waits until Redis is full, then verifies.
  prep.py restore-b  pause Traffic, drain, back to the merged limit, fresh job,
                     verify. The app caps maxmemory at 64 MiB, so the headroom
                     is a direct CONFIG SET over SSH, repeated until claims move
                     (queue-configure resets it to the Git value every 2 s).

Admin access goes over SSH to the Lab VM, never through the agent's tunnel.
Lab Repo changes are commits to lab/cluster via Forgejo on 127.0.0.1:13000.
"""
import base64
import datetime
import json
import pathlib
import shlex
import subprocess
import sys
import time

import yaml

LAB = pathlib.Path(__file__).resolve().parents[1] / 'lab'
REPO = pathlib.Path.home() / 'oncall/.secrets/lab-cluster'
OUT = pathlib.Path(__file__).resolve().parent / 'prep-log.jsonl'
BASE, HEADROOM = 6291456, 8388608


def emit(event, **data):
    row = {'time': datetime.datetime.now(datetime.timezone.utc).isoformat(), 'event': event, **data}
    print(json.dumps(row), flush=True)
    with OUT.open('a') as f:
        f.write(json.dumps(row) + '\n')


def k(*args, timeout=100):
    command = 'sudo k3s kubectl --kubeconfig /etc/rancher/k3s/k3s.yaml ' + shlex.join(args)
    p = subprocess.run(['ssh', '-F', str(LAB / 'ssh_config'), '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8',
                        'cloudday-lab', command], text=True, capture_output=True, timeout=timeout)
    if p.returncode:
        raise RuntimeError(p.stderr[-1500:])
    return p.stdout


def sql(query):
    return k('-n', 'queue', 'exec', 'queue-db-1', '-c', 'postgres', '--', 'psql', '-U', 'postgres', '-d', 'app', '-At', '-c', query).strip()


def r(*args):
    return k('-n', 'queue', 'exec', 'queue-redis-0', '--', 'redis-cli', *map(str, args)).strip()


def app(*args):
    return k('-n', 'queue', 'exec', 'deploy/queue-worker', '--', 'python', '/app/queue_lab.py', *args)


def config(role='producer'):
    return json.loads(k('-n', 'queue', 'exec', f'deploy/queue-{role}', '--', 'cat', '/config/runtime.json'))


def maxmemory():
    return int(r('CONFIG', 'GET', 'maxmemory').splitlines()[-1])


def wait(check, timeout=120):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if check():
            return
        time.sleep(3)
    raise RuntimeError('Timed out waiting for observed state')


def git(*args):
    env = {}
    for line in (LAB / 'secrets.env').read_text().splitlines():
        if '=' in line and not line.startswith('#'):
            key, value = line.split('=', 1)
            env[key] = shlex.split(value)[0]
    auth = base64.b64encode(f"{env['LAB_UI_USER']}:{env['LAB_UI_PASSWORD']}".encode()).decode()
    result = subprocess.run(['git', '-c', f'http.extraHeader=Authorization: Basic {auth}', *args],
                          text=True, capture_output=True)
    if result.returncode:  # never let the traceback print the auth header
        raise RuntimeError(f'git {args[0] if args else ""} failed: {result.stderr.strip()}')
    return result.stdout


def change(message, **fields):
    if not (REPO / '.git').exists():
        git('clone', '-q', 'http://127.0.0.1:13000/lab/cluster.git', str(REPO))
    git('-C', str(REPO), 'pull', '-q', '--ff-only')
    path = REPO / 'values/queue.yaml'
    data = yaml.safe_load(path.read_text())
    for key, value in fields.items():
        section, name = key.split('_', 1)
        data.setdefault(section, {})[name] = value
    path.write_text(yaml.safe_dump(data, sort_keys=False))
    git('-C', str(REPO), 'add', 'values/queue.yaml')
    if not git('-C', str(REPO), 'diff', '--cached', '--name-only').strip():
        return  # already in that state (a re-run after an interrupted restore)
    git('-C', str(REPO), '-c', 'user.name=Lab operator', '-c', 'user.email=lab@cloudday.test',
        '-c', 'commit.gpgsign=false', 'commit', '-q', '-m', message)
    git('-C', str(REPO), 'push', '-q', 'origin', 'main')
    emit('git_change', commit=git('-C', str(REPO), 'rev-parse', 'HEAD').strip(), fields=fields)


def repo_limit():
    git('-C', str(REPO), 'pull', '-q', '--ff-only')
    return int(yaml.safe_load((REPO / 'values/queue.yaml').read_text())['redis']['maxmemory'])


def used_memory():
    info = r('INFO', 'memory')
    return int(next(l.split(':')[1] for l in info.splitlines() if l.startswith('used_memory:')))


def counts():
    return {'pending': int(r('LLEN', 'pending')), 'inflight': int(r('HLEN', 'inflight')),
            'lock_waiters': int(sql("SELECT count(*) FROM pg_stat_activity WHERE wait_event_type='Lock'")),
            'maxmemory': maxmemory(),
            'ledger': sql('SELECT submission, count(*), count(completed_at) FROM queue_jobs GROUP BY submission')}


def pending_ids():
    code = ("import json;from queue_lab import redis;r=redis();"
            "print(json.dumps([json.loads(x)['id'] for x in (r('LRANGE','pending',0,-1) or [])]))")
    return json.loads(k('-n', 'queue', 'exec', 'deploy/queue-worker', '--', 'python', '-c', code))


def stall(base=BASE, fill=False):
    if config()['producerEnabled']:
        change('Pause queue Traffic', producer_enabled=False, producer_startsAt=0, producer_expiresAt=0)
        wait(lambda: config()['producerEnabled'] is False)
    time.sleep(5)
    now = counts()
    if now['pending'] or now['inflight'] or now['maxmemory'] != base:
        raise SystemExit(f'Not at baseline, run restore first: {now}')
    check_pods()
    # Argo must already run main's head, or the arming commit queues behind a
    # pending sync (a reset's force-push) and lands too late for the lock.
    git('-C', str(REPO), 'pull', '-q', '--ff-only')
    head = git('-C', str(REPO), 'rev-parse', 'HEAD').strip()
    k('-n', 'argocd', 'annotate', 'app', 'queue', 'argocd.argoproj.io/refresh=normal', '--overwrite')
    wait(lambda: argo_synced(head), 240)
    start = int(time.time()) + 240
    change('Arm finite queue Traffic window', producer_enabled=True, producer_startsAt=start, producer_expiresAt=start + 480)
    try:
        k('-n', 'argocd', 'annotate', 'app', 'queue', 'argocd.argoproj.io/refresh=normal', '--overwrite')
        wait(lambda: config()['startsAt'] == start, 200)
        emit('traffic_projected', starts_at=start)
        if time.time() > start - 15:
            raise RuntimeError('Missed lock preparation window')
    except BaseException:
        # Without the lock the burst meets a claiming worker, which crashes on
        # the app's concurrent-claim race and leaves a restart count on screen.
        change('Pause queue Traffic', producer_enabled=False, producer_startsAt=0, producer_expiresAt=0)
        emit('stall_aborted', starts_at=start)
        raise
    while time.time() < start - 10:
        time.sleep(1)
    command = 'sudo k3s kubectl --kubeconfig /etc/rancher/k3s/k3s.yaml ' + shlex.join(
        ['-n', 'queue', 'exec', 'deploy/queue-worker', '--', 'python', '/app/queue_lab.py', 'lock', '--seconds', '60'])
    log = OUT.with_name('prep-lock.log')
    with log.open('w') as f:
        lock = subprocess.Popen(['ssh', '-F', str(LAB / 'ssh_config'), '-o', 'BatchMode=yes', 'cloudday-lab', command],
                                stdout=f, stderr=f, text=True)
        wait(lambda: 'maintenance_lock_acquired' in log.read_text(), 10)
        emit('notification', output=app('submit', '--id', f'notification-{start}', '--bytes', '128').strip())
        wait(lambda: int(sql("SELECT count(*) FROM pg_stat_activity WHERE wait_event_type='Lock'")) > 0, 10)
        emit('database_blocked')
        lock.wait(timeout=70)
        if lock.returncode:
            raise RuntimeError('Lock command failed')
    emit('database_lock_released')
    if fill:  # the fill can outlast the lock: wait until Redis is over the limit
        wait(lambda: used_memory() > base and 'claim_failed' in k('-n', 'queue', 'logs', 'deploy/queue-worker', '--tail=3'), 240)
        emit('redis_full', used=used_memory(), limit=base)
    time.sleep(4)
    pending = pending_ids()
    assert pending, 'No backlog after database recovery'
    # The producer may still append small jobs; stalled means nothing leaves the queue.
    for _ in range(3):
        time.sleep(3)
        now = pending_ids()
        assert now[:len(pending)] == pending, 'Queue did not remain stalled'
    logs = k('-n', 'queue', 'logs', 'deploy/queue-worker', '--tail=12')
    assert 'claim_failed' in logs and 'OOM' in logs, 'No claim OOM in worker log'
    emit('stall_verified', **counts())


def restore(base=BASE):
    if base == BASE and repo_limit() not in (BASE, HEADROOM):
        raise SystemExit(f'Lab Repo limit is {repo_limit()}, not 6 MiB: use restore-b')
    change('Pause queue Traffic', producer_enabled=False, producer_startsAt=0, producer_expiresAt=0)
    wait(lambda: config()['producerEnabled'] is False)
    if base != BASE and (int(r('LLEN', 'pending')) or int(r('HLEN', 'inflight'))):
        # At the app's 64 MiB cap Git can't add headroom. Raise it in Redis directly
        # until a claim gets through; one completion brings memory under the limit.
        done = int(sql("SELECT count(completed_at) FROM queue_jobs"))
        deadline = time.monotonic() + 180
        while int(sql("SELECT count(completed_at) FROM queue_jobs")) < done + 20:
            if time.monotonic() > deadline:
                raise RuntimeError('Drain did not start under direct headroom')
            r('CONFIG', 'SET', 'maxmemory', base + 2 * 1024**2)
            time.sleep(0.5)
        emit('headroom_applied', direct=True, **counts())
        wait(lambda: int(r('LLEN', 'pending')) == 0 and int(r('HLEN', 'inflight')) == 0, 900)
        wait(lambda: maxmemory() == base)  # queue-configure puts the Git value back
    elif int(r('LLEN', 'pending')) or int(r('HLEN', 'inflight')):
        change('Add bounded Redis headroom for queue drain', redis_maxmemory=HEADROOM)
        wait(lambda: maxmemory() == HEADROOM)
        emit('headroom_applied', **counts())
        wait(lambda: int(r('LLEN', 'pending')) == 0 and int(r('HLEN', 'inflight')) == 0, 120)
    if base == BASE and maxmemory() != BASE:
        change('Restore queue Redis application memory limit', redis_maxmemory=base)
        wait(lambda: maxmemory() == base)
    emit('fresh_submission', output=app('submit', '--id', f'fresh-{int(time.time())}', '--bytes', '32768').strip())
    wait(lambda: int(r('LLEN', 'pending')) == 0 and int(r('HLEN', 'inflight')) == 0)
    emit('verification', **json.loads(app('verify')))
    trim_logs()


ROLES = ('producer', 'configure', 'worker')


def argo_synced(revision):
    app = json.loads(k('-n', 'argocd', 'get', 'app', 'queue', '-o', 'json'))['status']
    revisions = app['sync'].get('revisions') or [app['sync'].get('revision')]  # multi-source app
    return app['sync']['status'] == 'Synced' and all(r == revision for r in revisions)


def check_pods():
    """Refuse a stall the agent would see restarts in: RESTARTS shows for the pod's life."""
    pods = json.loads(k('-n', 'queue', 'get', 'pod', '-o', 'json'))['items']
    bad = [f"{p['metadata']['name']} ({s['name']}: {s['restartCount']})"
           for p in pods for s in p['status'].get('containerStatuses', []) if s['restartCount']]
    if bad:
        raise SystemExit('Queue pods have restarts, delete them and let them age first: ' + ', '.join(bad))


def trim_logs():
    """Cut the queue pods' logs back to what they wrote in their first minute.

    The worker logs every failed claim, queue-configure every limit change and
    the producer every rejection, so the next take would read this take's stall
    and recovery as "this happened before" (take-05). Restarting the pods hid
    that but left them minutes old, a clue of its own (take-10), which cost a
    40-minute wait per take. Instead the CRI log files are rewritten on the node:
    containerd appends with O_APPEND, so `kubectl logs` then shows the startup
    lines (configure's first `redis_limit_applied`) and whatever comes next.
    Rotated files are removed. Producer pacing needs no restart since lab/queue
    b7dcb71 (each Traffic window resets it).
    """
    for role in ROLES:
        pod = json.loads(k('-n', 'queue', 'get', 'pod', '-l', f'app=queue-{role}', '-o', 'json'))['items']
        if len(pod) != 1:
            raise RuntimeError(f'expected one {role} pod, found {len(pod)}')
        pod = pod[0]
        status = next(s for s in pod['status']['containerStatuses'] if s['name'] == role)
        if status['restartCount']:
            raise RuntimeError(f'{role} container restarted: the take would show it')
        started = datetime.datetime.fromisoformat(status['state']['running']['startedAt'].replace('Z', '+00:00'))
        cutoff = (started + datetime.timedelta(seconds=60)).strftime('%Y-%m-%dT%H:%M:%S')
        d = f"/var/log/pods/queue_{pod['metadata']['name']}_{pod['metadata']['uid']}/{role}"
        script = (f'set -e; cd {shlex.quote(d)}; rm -f 0.log.*; '
                  f'awk -v c={cutoff} \'substr($1,1,19) < c\' 0.log > /tmp/trim.$$; '
                  f'cat /tmp/trim.$$ > 0.log; rm /tmp/trim.$$; wc -l < 0.log')
        p = subprocess.run(['ssh', '-F', str(LAB / 'ssh_config'), '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8',
                            'cloudday-lab', 'sudo sh -c ' + shlex.quote(script)], text=True, capture_output=True, timeout=60)
        if p.returncode:
            raise RuntimeError(f'trim {role}: {p.stderr[-500:]}')
        emit('log_trimmed', role=role, kept_lines=int(p.stdout.strip()))


if __name__ == '__main__':
    cmd = sys.argv[1] if len(sys.argv) > 1 else ''
    if cmd == 'status':
        print(json.dumps({**counts(), 'config': config()}, indent=2))
    elif cmd == 'stall':
        stall()
    elif cmd == 'restore':
        restore()
    elif cmd == 'stall-b':
        stall(repo_limit(), fill=True)
    elif cmd == 'restore-b':
        restore(repo_limit())
    elif cmd == 'trim-logs':
        trim_logs()
    else:
        sys.exit(__doc__)
