#!/usr/bin/env python3
"""Isolated Redis/Postgres demonstration. Python stdlib; no shared services.

Run: python3 lab.py [--pause-at-stall] [--output PATH]
The queue deliberately copies payloads on claim; it is not a Redis default.
"""
import argparse
from contextlib import nullcontext
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import time
import threading
from queue_ops import claim


class RedisError(RuntimeError):
    pass


def redis(sockpath, *args):
    persistent = isinstance(sockpath, socket.socket)
    with nullcontext(sockpath) if persistent else socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(5)
        if not persistent:
            sock.connect(str(sockpath))
        parts = [str(a).encode() if not isinstance(a, bytes) else a for a in args]
        sock.sendall(b'*%d\r\n' % len(parts) + b''.join(
            b'$%d\r\n' % len(p) + p + b'\r\n' for p in parts))
        stream = sock.makefile('rb')

        def read():
            line = stream.readline()
            tag, value = line[:1], line[1:-2]
            if tag == b'-':
                raise RedisError(value.decode())
            if tag == b'+':
                return value.decode()
            if tag == b':':
                return int(value)
            if tag == b'$':
                n = int(value)
                if n == -1:
                    return None
                data = stream.read(n)
                assert stream.read(2) == b'\r\n'
                return data.decode()
            if tag == b'*':
                return None if int(value) == -1 else [read() for _ in range(int(value))]
            raise RedisError(f'Invalid RESP response: {line!r}')
        try:
            return read()
        finally:
            stream.close()


def wait_for(check, timeout=10):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            if check():
                return
        except (OSError, RedisError):
            pass
        time.sleep(0.05)
    raise RuntimeError('Timed out waiting for isolated service')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pause-at-stall', action='store_true')
    parser.add_argument('--operator-console', action='store_true', help='Serve the live recording console on localhost:8765')
    parser.add_argument('--output', type=Path, default=Path('runs/queue-stall'))
    args = parser.parse_args()
    for binary in ('redis-server', 'redis-cli', 'initdb', 'pg_ctl', 'psql'):
        if not shutil.which(binary):
            parser.error(f'{binary} must be installed and on PATH')
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / 'result.json').unlink(missing_ok=True)
    events = []
    started = time.monotonic()

    def emit(phase, **values):
        record = dict(seconds=round(time.monotonic() - started, 3), phase=phase, **values)
        events.append(record)
        print(json.dumps(record), flush=True)
        (args.output / 'events.jsonl').write_text(''.join(json.dumps(e) + '\n' for e in events))

    # Short, private Unix paths avoid macOS's socket path length limit.
    root = Path(tempfile.mkdtemp(prefix='queue-', dir='/tmp'))
    os.chmod(root, 0o700)
    rs = root / 'redis.sock'
    pg = root / 'postgres'
    rp = blocker = worker = None
    pg_started = False
    connection = None
    redis_lock = threading.RLock()
    console = None
    env = os.environ.copy()
    env.update(PGHOST=str(root), PGPORT='5432', PGUSER='queue_demo', PGDATABASE='postgres')
    # Ignore caller's libpq settings; never contact a configured external database.
    for key in list(env):
        if key.startswith('PG') and key not in ('PGHOST', 'PGPORT', 'PGUSER', 'PGDATABASE'):
            del env[key]
    psql = ['psql', '-X', '-v', 'ON_ERROR_STOP=1', '-At']

    def sql(query):
        return subprocess.check_output(psql + ['-c', query], env=env, text=True,
                                       stderr=subprocess.STDOUT, timeout=10).strip()

    def r(*cmd):
        with redis_lock:
            return redis(connection if connection is not None else rs, *cmd)

    def take():
        with redis_lock:
            return claim(r)

    def enqueue(job_id, payload):
        r('RPUSH', 'pending', json.dumps(dict(id=job_id, body=payload)))

    def snapshot(phase, **extra):
        memory = dict(line.split(':', 1) for line in r('INFO', 'memory').splitlines()
                      if ':' in line)
        emit(phase, pending=r('LLEN', 'pending'), inflight=r('HLEN', 'inflight'),
             completed=int(sql('select count(*) from completed_jobs')),
             used_memory=int(memory['used_memory']), maxmemory=int(memory['maxmemory']), **extra)

    try:
        subprocess.run(['initdb', '-D', str(pg), '-U', 'queue_demo', '--auth=trust', '--no-locale'],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        subprocess.run(['pg_ctl', '-D', str(pg), '-l', str(root / 'postgres.log'),
                        '-o', f"-k {root} -c listen_addresses='' -c max_connections=10 -c shared_buffers=16MB",
                        '-w', 'start'], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        pg_started = True
        rp = subprocess.Popen(['redis-server', '--port', '0', '--unixsocket', str(rs),
                               '--unixsocketperm', '700', '--save', '', '--appendonly', 'no',
                               '--maxmemory-policy', 'noeviction', '--dir', str(root)],
                              stdout=(root / 'redis.log').open('w'), stderr=subprocess.STDOUT)
        wait_for(lambda: r('PING') == 'PONG')
        connection = socket.socket(socket.AF_UNIX)
        connection.connect(str(rs))
        sql('create table completed_jobs (id text primary key)')
        # Warm command/connection allocations before selecting a bounded queue budget.
        enqueue('warmup', 'small notification')
        assert take() == 'warmup'
        sql("insert into completed_jobs values ('warmup')")
        r('HDEL', 'inflight', 'warmup')
        snapshot('healthy', redis_version=r('INFO', 'server').split('redis_version:')[1].splitlines()[0],
                 postgres_version=sql('show server_version'))
        baseline = int(dict(line.split(':', 1) for line in r('INFO', 'memory').splitlines()
                            if ':' in line)['used_memory'])
        limit = baseline + 4 * 1024 * 1024
        r('CONFIG', 'SET', 'maxmemory', limit)
        # A database row lock delays an actual worker insert, not a simulated timer.
        sql('create table maintenance_gate (id int primary key); insert into maintenance_gate values (1)')
        blocker = subprocess.Popen(psql, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, text=True, bufsize=1)
        blocker.stdin.write("begin; select id from maintenance_gate for update; select 'locked';\n")
        blocker.stdin.flush()
        assert blocker.stdout.readline().strip() == 'BEGIN'
        assert blocker.stdout.readline().strip() == '1'
        assert blocker.stdout.readline().strip() == 'locked'
        enqueue('notification', 'small notification')
        assert take() == 'notification'
        worker = subprocess.Popen(psql + ['-c', "begin; select id from maintenance_gate for update; "
                                          "insert into completed_jobs values ('notification'); commit;"],
                                  env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        wait_for(lambda: sql("select count(*) from pg_stat_activity where wait_event_type='Lock'") == '1')
        snapshot('database_blocked')
        accepted = ['warmup', 'notification']
        # Variable task sizes are explicit: tiny notification followed by large reports.
        # This avoids freeing a full report's worth of memory when the first job completes.
        for index in range(1000):
            job_id = f'report-{index:04d}'
            try:
                enqueue(job_id, 'x' * (32 * 1024))
                accepted.append(job_id)
            except RedisError as error:
                assert 'OOM' in str(error), str(error)
                emit('producer_rejected', job_id=job_id, error=str(error))
                break
        else:
            raise AssertionError('Queue failed to reach its memory limit')
        # Smaller notifications can still fit after large reports are rejected.
        # Continue real offered work until even these are refused.
        for index in range(1000):
            job_id = f'report-small-{index:04d}'
            try:
                enqueue(job_id, 'x' * 1024)
                accepted.append(job_id)
            except RedisError as error:
                assert 'OOM' in str(error), str(error)
                emit('small_producer_rejected', job_id=job_id, error=str(error))
                break
        else:
            raise AssertionError('Small tasks failed to reach the memory limit')
        snapshot('queue_full')
        blocker.stdin.write('commit;\n\\q\n')
        blocker.stdin.flush()
        blocker.communicate(timeout=10)
        output, error = worker.communicate(timeout=10)
        assert worker.returncode == 0, (output, error)
        r('HDEL', 'inflight', 'notification')
        # Show the original dependency can perform real work again.
        assert sql('begin; select id from maintenance_gate for update; rollback;').splitlines()[1] == '1'
        remaining = r('LLEN', 'pending')
        assert remaining > 0
        for _ in range(3):
            try:
                take()
            except RedisError as error:
                assert 'OOM' in str(error), str(error)
                emit('worker_claim_failed', error=str(error))
            else:
                raise AssertionError('Claim unexpectedly succeeded after database recovery')
            time.sleep(1)
        assert r('LLEN', 'pending') == remaining
        assert r('HLEN', 'inflight') == 0
        snapshot('database_recovered_queue_stalled', lock_waiters=int(sql(
            "select count(*) from pg_stat_activity where wait_event_type='Lock'")))
        if args.operator_console:
            from operator_console import OperatorConsole
            console = OperatorConsole(r, sql, take, enqueue, accepted, events, limit,
                                      redis_lock, args.output)
            console.start()
            print('Live operator console: http://127.0.0.1:8765', flush=True)
            console.finished.wait()
            console.stop_worker()
        elif args.pause_at_stall:
            print(f'\nInspect: redis-cli -s {rs} INFO memory', flush=True)
            print(f'Inspect DB: PGHOST={root} PGUSER=queue_demo psql -d postgres', flush=True)
            input('Press Enter to approve the bounded lab recovery, or Ctrl-C to stop: ')
        # Producers have stopped. This isolated server has no container memory ceiling.
        # Reserve two extra MiB for the copy-on-claim, then drain without deleting work.
        r('CONFIG', 'SET', 'maxmemory', limit + 2 * 1024 * 1024)
        emit('lab_recovery', producers='stopped', maxmemory=limit + 2 * 1024 * 1024,
             approval='interactive' if args.pause_at_stall else 'scripted validation')
        while (job_id := take()) is not None:
            assert job_id in accepted
            sql(f"insert into completed_jobs values ('{job_id}')")
            r('HDEL', 'inflight', job_id)
        completed = sql('select id from completed_jobs order by id').splitlines()
        assert completed == sorted(accepted), (completed, accepted)
        assert r('HLEN', 'inflight') == 0
        assert r('KEYS', 'job:*') == []
        r('CONFIG', 'SET', 'maxmemory', limit)
        # Recovery includes new work under the original limit, not merely an empty queue.
        enqueue('followup', 'x' * (32 * 1024))
        assert take() == 'followup'
        sql("insert into completed_jobs values ('followup')")
        r('HDEL', 'inflight', 'followup')
        accepted.append('followup')
        completed = sql('select id from completed_jobs order by id').splitlines()
        assert completed == sorted(accepted)
        snapshot('recovered', accepted_jobs=len(accepted), lost_jobs=0, duplicate_jobs=0)
        (args.output / 'result.json').write_text(json.dumps(dict(
            status='passed', accepted_jobs=len(accepted), completed_jobs=len(completed),
            pending=0, inflight=0, lost_jobs=0, duplicate_jobs=0,
            database_recovered_before_queue=True, claim_oom_attempts=3,
            recovery='stop producers, add bounded Redis headroom, drain, restore limit'), indent=2) + '\n')
    finally:
        if console:
            console.close()
        if connection:
            connection.close()
        for process in (worker, blocker):
            if process and process.poll() is None:
                process.terminate()
                process.wait(timeout=5)
        if rp:
            rp.terminate()
            rp.wait(timeout=5)
        if pg_started:
            subprocess.run(['pg_ctl', '-D', str(pg), '-m', 'fast', '-w', 'stop'],
                           stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, check=True)
        for name in ('redis.log', 'postgres.log'):
            if (root / name).exists():
                shutil.copy(root / name, args.output / name)
        shutil.rmtree(root)


if __name__ == '__main__':
    main()
