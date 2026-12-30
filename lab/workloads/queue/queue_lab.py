"""Inspectable single-worker Lab queue. Not a general-purpose queue service.

No cross-system atomicity or crash-reclaim guarantee is claimed. A recording
must abort on worker/producer/Redis restarts and on ambiguous submissions.
"""
import argparse
import contextlib
import datetime
import json
import os
from pathlib import Path
import signal
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import psycopg
from queue_ops import claim
from redis_wire import Redis, RedisError

STOP = threading.Event()
CONFIG = Path(os.environ.get('QUEUE_CONFIG', '/config/runtime.json'))


def log(event, **fields):
    print(json.dumps({'time': datetime.datetime.now(datetime.timezone.utc).isoformat(),
                      'event': event, **fields}), flush=True)


def connect():
    return psycopg.connect(os.environ['DATABASE_URL'], autocommit=True,
                           connect_timeout=5, application_name='queue-lab')


def redis():
    return Redis(os.environ.get('REDIS_HOST', 'queue-redis'), int(os.environ.get('REDIS_PORT', '6379')))


def config():
    data = json.loads(CONFIG.read_text())
    limit = int(data['redisMaxmemory'])
    if not 4 * 1024**2 <= limit <= 64 * 1024**2:
        raise ValueError('Redis application limit must be between 4 and 64 MiB')
    if type(data['producerEnabled']) is not bool:
        raise ValueError('producerEnabled must be a boolean')
    if not 0 <= float(data['expiresAt']) <= time.time() + 900:
        raise ValueError('Traffic expiry must be within 15 minutes')
    if not 0 <= float(data.get('startsAt', 0)) <= float(data['expiresAt']):
        raise ValueError('Traffic start must precede its expiry')
    return data


def initialize(db):
    with db.transaction():
        db.execute('SELECT pg_advisory_xact_lock(7139401)')
        db.execute('''CREATE TABLE IF NOT EXISTS queue_jobs (
            id text PRIMARY KEY, submission text NOT NULL,
            offered_at timestamptz NOT NULL DEFAULT now(),
            completed_at timestamptz, payload_bytes integer NOT NULL)''')
        db.execute('CREATE TABLE IF NOT EXISTS maintenance_gate (id integer PRIMARY KEY)')
        db.execute('INSERT INTO maintenance_gate VALUES (1) ON CONFLICT DO NOTHING')


def submit(db, r, job_id, size):
    payload = json.dumps({'id': job_id, 'body': 'x' * size})
    db.execute('INSERT INTO queue_jobs(id,submission,payload_bytes) VALUES (%s,%s,%s)',
               (job_id, 'offered', size))
    try:
        r('RPUSH', 'pending', payload)
    except RedisError as exc:
        if 'OOM' not in str(exc):
            raise
        db.execute("UPDATE queue_jobs SET submission='rejected' WHERE id=%s", (job_id,))
        log('submission_rejected', job_id=job_id, error=str(exc))
        return False
    # An interrupted/ambiguous submission remains 'offered'; verification fails.
    db.execute("UPDATE queue_jobs SET submission='accepted' WHERE id=%s", (job_id,))
    log('job_accepted', job_id=job_id, payload_bytes=size)
    return True


def work(db, r):
    while not STOP.is_set():
        try:
            job_id = claim(r)
        except RedisError as exc:
            if 'OOM' not in str(exc):
                raise
            log('claim_failed', error=str(exc))
            STOP.wait(1)
            continue
        if job_id is None:
            STOP.wait(.2)
            continue
        log('job_claimed', job_id=job_id)
        # A bounded maintenance lock really delays this transaction.
        with db.transaction():
            db.execute("SET LOCAL statement_timeout = '90s'")
            db.execute('SELECT id FROM maintenance_gate WHERE id=1 FOR UPDATE')
            row = db.execute('''UPDATE queue_jobs SET completed_at=now()
                WHERE id=%s AND completed_at IS NULL RETURNING id''', (job_id,)).fetchone()
            if row is None:
                raise RuntimeError('Unknown or duplicate completion')
        r('HDEL', 'inflight', job_id)
        log('job_completed', job_id=job_id)
        STOP.wait(.15)


def produce(db, r):
    remaining = 1500
    size = 32768
    rejected = False
    window = None
    while not STOP.is_set():
        settings = config()
        if settings['producerEnabled'] and settings.get('startsAt', 0) != window:
            # Each Traffic window gets a fresh budget and pacing, without a restart.
            window = settings.get('startsAt', 0)
            remaining, size, rejected = 1500, 32768, False
        active = settings['producerEnabled'] and settings.get('startsAt', 0) <= time.time() < settings['expiresAt']
        if not active or remaining == 0:
            STOP.wait(.5)
            continue
        remaining -= 1
        ok = submit(db, r, 'report-' + uuid.uuid4().hex[:16], size)
        if not ok:
            size = 1024  # Real mixed payload sizes; fill the remaining admission budget.
            rejected = True
        STOP.wait(1 if rejected else .025)
    log('producer_stopped')


def verify(db, r):
    rows = db.execute('SELECT id,submission,completed_at FROM queue_jobs').fetchall()
    accepted = {x[0] for x in rows if x[1] == 'accepted'}
    completed = {x[0] for x in rows if x[2] is not None}
    ambiguous = [x[0] for x in rows if x[1] == 'offered']
    pending = [json.loads(x)['id'] for x in (r('LRANGE', 'pending', 0, -1) or [])]
    inflight = r('HKEYS', 'inflight') or []
    result = dict(accepted=len(accepted), completed=len(completed), pending=len(pending),
                  inflight=len(inflight), ambiguous_submissions=len(ambiguous),
                  missing_ids=sorted(accepted-completed), unexpected_ids=sorted(completed-accepted))
    result['exact_match'] = bool(accepted) and accepted == completed and not (pending or inflight or ambiguous)
    print(json.dumps(result, indent=2))
    if not result['exact_match']:
        raise SystemExit(1)


def metrics(db, r):
    memory = dict(x.split(':', 1) for x in r('INFO', 'memory').splitlines() if ':' in x)
    totals = db.execute("""SELECT count(*) FILTER (WHERE submission='accepted'),
        count(*) FILTER (WHERE completed_at IS NOT NULL),
        count(*) FILTER (WHERE submission='offered') FROM queue_jobs""").fetchone()
    values = dict(queue_pending_jobs=r('LLEN', 'pending'), queue_inflight_jobs=r('HLEN','inflight'),
                  queue_accepted_jobs=totals[0], queue_completed_jobs=totals[1],
                  queue_ambiguous_submissions=totals[2], queue_redis_used_bytes=int(memory['used_memory']),
                  queue_redis_limit_bytes=int(memory['maxmemory']))
    return ''.join(f'# TYPE {name} gauge\n{name} {value}\n' for name,value in values.items())


def observe():
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != '/metrics':
                self.send_error(404)
                return
            try:
                with connect() as db, contextlib.closing(redis()) as r:
                    body = metrics(db,r).encode()
            except Exception as exc:
                log('metrics_failed', error_type=type(exc).__name__)
                self.send_error(503, 'Measurement unavailable')
                return
            self.send_response(200)
            self.send_header('Content-Type','text/plain; version=0.0.4')
            self.end_headers()
            self.wfile.write(body)
        def log_message(self, *args):
            pass
    ThreadingHTTPServer(('0.0.0.0', 9108), Handler).serve_forever()


def configure(r):
    previous = None
    while not STOP.is_set():
        desired = int(config()['redisMaxmemory'])
        actual = int(r('CONFIG', 'GET', 'maxmemory')[1])
        if actual != desired:
            r('CONFIG', 'SET', 'maxmemory', desired)
        if desired != previous:
            log('redis_limit_applied', bytes=desired)
            previous = desired
        STOP.wait(2)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('command', choices=['worker','producer','observer','configure','init','submit','verify','lock'])
    p.add_argument('--id', default=None)
    p.add_argument('--bytes', type=int, default=128)
    p.add_argument('--seconds', type=int, default=40)
    args = p.parse_args()
    for s in (signal.SIGTERM,signal.SIGINT):
        signal.signal(s, lambda *_: STOP.set())
    if args.command == 'observer':
        observe()
        return
    if args.command == 'configure':
        with contextlib.closing(redis()) as r:
            configure(r)
        return
    with connect() as db, contextlib.closing(redis()) as r:
        if args.command == 'init':
            initialize(db)
        elif args.command == 'worker':
            work(db,r)
        elif args.command == 'producer':
            produce(db,r)
        elif args.command == 'submit':
            if not 1 <= args.bytes <= 65536:
                p.error('--bytes must be 1..65536')
            if not submit(db,r,args.id or 'manual-'+uuid.uuid4().hex[:16],args.bytes):
                raise SystemExit(1)
        elif args.command == 'verify':
            verify(db,r)
        elif args.command == 'lock':
            if not 1 <= args.seconds <= 60:
                p.error('--seconds must be 1..60')
            with db.transaction():
                db.execute("SET LOCAL idle_in_transaction_session_timeout = '70s'")
                db.execute('SELECT id FROM maintenance_gate WHERE id=1 FOR UPDATE')
                log('maintenance_lock_acquired', seconds=args.seconds)
                STOP.wait(args.seconds)
            log('maintenance_lock_released')


if __name__ == '__main__':
    main()
