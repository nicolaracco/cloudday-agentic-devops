"""Live recording interface backed by the disposable lab's real services."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
import threading
import time


class OperatorConsole:
    def __init__(self, redis, sql, take, enqueue, accepted, events, limit, lock, output):
        self.r, self.sql, self.take, self.enqueue = redis, sql, take, enqueue
        self.accepted, self.events, self.limit, self.lock, self.output = accepted, events, limit, lock, output
        self.finished = threading.Event()
        self.stopping = threading.Event()
        self.producing = True
        self.panel = 'health'
        self.command = 'redis-cli PING   ·   psql -c "SELECT 1"   ·   worker heartbeat'
        self.result = 'Connectivity checks are passing.\nDo the jobs actually complete?'
        self.caption = 'The services answer. That does not prove the work is moving.'
        self.logs = []
        self.samples = []
        self.audit = []
        self.last_heartbeat = 0
        self.running_action = threading.Lock()
        self.job_index = 0
        self.enlarged = False
        self.restored = False
        self.verified = False
        self.start_time = time.monotonic()
        self.worker = threading.Thread(target=self.work, daemon=True)

    def record(self, action, **values):
        item = dict(seconds=round(time.monotonic()-self.start_time, 3), action=action, **values)
        self.audit.append(item)
        (self.output/'operator-audit.jsonl').write_text(''.join(json.dumps(e)+'\n' for e in self.audit))

    def work(self):
        while not self.stopping.is_set():
            self.last_heartbeat = time.monotonic()
            try:
                if self.producing:
                    with self.lock:
                        job = f'live-{self.job_index:05d}'
                        self.job_index += 1
                        try:
                            self.enqueue(job, 'r'*32768)
                            self.accepted.append(job)
                        except RuntimeError:
                            pass  # rejected submissions were never accepted
                job = self.take()
                if job:
                    assert job in self.accepted
                    self.sql(f"insert into completed_jobs values ('{job}')")
                    self.r('HDEL', 'inflight', job)
                else:
                    self.stopping.wait(.3)
            except RuntimeError as error:
                self.logs.append(f'{time.strftime("%H:%M:%S")}  ERROR claim_job  {error}')
                self.logs = self.logs[-30:]
                self.stopping.wait(1)
            except Exception as error:
                self.record('worker_failure', error=str(error))
                self.stopping.set()
            self.stopping.wait(.13)

    def state(self):
        with self.lock:
            info = dict(x.split(':',1) for x in self.r('INFO','memory').splitlines() if ':' in x)
            pending = self.r('LLEN','pending')
            inflight = self.r('HLEN','inflight')
            pong = self.r('PING') == 'PONG'
        db = self.sql('select 1') == '1'
        completed = int(self.sql('select count(*) from completed_jobs'))
        elapsed = round(time.monotonic()-self.start_time,1)
        if not self.samples or elapsed-self.samples[-1]['t'] >= 1:
            self.samples.append(dict(t=elapsed,pending=pending,completed=completed))
        self.samples = self.samples[-120:]
        return dict(panel=self.panel, command=self.command, result=self.result, caption=self.caption,
                    redis=pong, database=db, worker=not self.stopping.is_set() and time.monotonic()-self.last_heartbeat<4,
                    pending=pending, inflight=inflight, completed=completed, accepted=len(self.accepted),
                    memory=int(info['used_memory']), limit=int(info['maxmemory']), samples=self.samples,
                    producing=self.producing, enlarged=self.enlarged, restored=self.restored, verified=self.verified)

    def action(self, action):
        with self.running_action:
            self.panel = action
            if action == 'health':
                self.command = 'redis-cli PING   ·   psql -c "SELECT 1"   ·   worker heartbeat'
                s=self.state()
                self.result=f'Redis: PONG\nPostgres: SELECT 1 → {int(s["database"])}\nWorker process: {"heartbeat received" if s["worker"] else "not responding"}\n\nThese checks confirm responsiveness, not job completion.'
                self.caption='Everything here is green. The checks only test responsiveness.'
            elif action == 'queue':
                self.command='redis-cli LLEN pending; redis-cli HLEN inflight; SELECT count(*) FROM completed_jobs;'
                s=self.state()
                self.result=f'Pending:    {s["pending"]}\nIn-flight:  {s["inflight"]}\nCompleted:  {s["completed"]}\n\nWatch the trend: pending work remains, completions stay flat.'
                self.caption='The queue is not draining. Check useful progress, not just process health.'
            elif action == 'database':
                self.command="SELECT count(*) FROM pg_stat_activity WHERE wait_event_type = 'Lock';"
                waits=self.sql("select count(*) from pg_stat_activity where wait_event_type='Lock'")
                self.result=f'Database SELECT 1: {self.sql("select 1")}\nSessions waiting on a lock: {waits}\n\nThe original database lock has cleared.\nThe queue failure still needs an explanation.'
                self.caption='The database has recovered. Restarting it would not explain the stalled queue.'
            elif action == 'logs':
                self.command='worker log · latest claim attempts'
                self.result='\n\n'.join(self.logs[-3:])
                self.caption='The worker is alive, but every attempt to claim work fails.'
            elif action == 'code':
                self.command='queue_ops.py · claim() · transaction excerpt'
                source=(Path(__file__).parent/'queue_ops.py').read_text()
                self.result=source[source.index("    redis('MULTI')"):source.index("    if result is None:")].rstrip()
                self.caption='Claiming a job writes the in-flight copy before removing the pending item.'
            elif action == 'memory':
                self.command='redis-cli INFO memory; redis-cli CONFIG GET maxmemory-policy; memory_pressure -Q'
                s=self.state()
                policy=self.r('CONFIG','GET','maxmemory-policy')[1]
                payload=self.r('LINDEX','pending',0) or ''
                capacity=subprocess.check_output(['memory_pressure','-Q'],text=True,timeout=5).strip().splitlines()[-1]
                self.result=f'Redis used_memory: {s["memory"]:,} bytes\nRedis maxmemory:   {s["limit"]:,} bytes\nRedis headroom:    {s["limit"]-s["memory"]:,} bytes\nNext job payload:  {len(payload.encode()):,} bytes\nEviction policy:   {policy}\n{capacity}\nProposed temporary increase: 2 MiB (lab).'
                self.caption='Check both limits: Redis needs headroom, and the host must have room to provide it.'
            elif action == 'pause':
                with self.lock:
                    self.producing=False
                self.command='producer.pause()'
                self.result='Producer paused.\nNo further submissions will compete for memory.\n\nExisting pending work is preserved.'
                self.caption='First stop incoming work. Do not delete the queue.'
            elif action == 'headroom':
                assert not self.producing, 'Pause the producer first'
                self.command=f'redis-cli CONFIG SET maxmemory {self.limit+2097152}'
                self.r('CONFIG','SET','maxmemory',self.limit+2097152)
                self.enlarged=True
                self.result='OK\n\nTemporary headroom added: 2 MiB.\nThe existing worker continues claiming jobs.\nWatch pending work fall and completions rise.'
                self.caption='One bounded change. The same worker can now drain the queue.'
            elif action == 'restore':
                assert self.enlarged and not self.producing
                assert self.r('LLEN','pending')==0 and self.r('HLEN','inflight')==0, 'Wait until the queue drains'
                with self.lock:
                    self.r('CONFIG','SET','maxmemory',self.limit)
                    self.enqueue('operator-followup','v'*32768)
                    self.accepted.append('operator-followup')
                self.restored=True
                self.command=f'redis-cli CONFIG SET maxmemory {self.limit}; submit operator-followup'
                self.result='Original memory limit restored.\nFresh job submitted: operator-followup\n\nThe worker must complete new work under the original limit.'
                self.caption='An empty queue is not enough. Restore the limit and test fresh work.'
            elif action == 'verify':
                completed=self.sql('select id from completed_jobs order by id').splitlines()
                assert self.restored and completed==sorted(self.accepted)
                assert self.r('LLEN','pending')==0 and self.r('HLEN','inflight')==0
                self.verified=True
                self.command='compare accepted job IDs with completed_jobs; check pending and inflight'
                self.result=f'Accepted:  {len(self.accepted)}\nCompleted: {len(completed)}\nPending:   0\nIn-flight: 0\n\nNo accepted jobs lost. Fresh work completed.\nOriginal memory limit restored.'
                self.caption='Recovery verified. The work was connecting the evidence and choosing a safe change.'
                (self.output/'operator-result.json').write_text(json.dumps(dict(status='passed',accepted=len(self.accepted),completed=len(completed),pending=0,inflight=0,fresh_job='operator-followup',memory_limit_restored=True),indent=2))
            elif action == 'finish':
                assert self.verified
                self.finished.set()
            else:
                raise ValueError('Unknown action')
            self.record(action, command=self.command, output=self.result)
            return self.state()

    def start(self):
        console=self
        class Handler(BaseHTTPRequestHandler):
            def log_message(self,*args): pass
            def reply(self,code,content,kind):
                self.send_response(code);self.send_header('Content-Type',kind)
                self.send_header('Cache-Control','no-store');self.end_headers();self.wfile.write(content)
            def do_GET(self):
                try:
                    if self.path=='/api/state':
                        self.reply(200,json.dumps(console.state()).encode(),'application/json')
                    elif self.path in ('/','/record'):
                        self.reply(200,(Path(__file__).parent/'operator.html').read_bytes(),'text/html; charset=utf-8')
                    else:self.reply(404,b'Not found','text/plain')
                except Exception as e:self.reply(500,str(e).encode(),'text/plain')
            def do_POST(self):
                # Same-origin only, bound to loopback. Fixed actions, no arbitrary shell execution.
                if self.headers.get('Origin') not in (None,'http://127.0.0.1:8765','http://localhost:8765'):
                    self.reply(403,b'Origin denied','text/plain');return
                try:
                    data=json.loads(self.rfile.read(min(int(self.headers['Content-Length']),1024)))
                    result=console.action(data['action'])
                    self.reply(200,json.dumps(result).encode(),'application/json')
                except Exception as e:self.reply(400,str(e).encode(),'text/plain')
        self.server=ThreadingHTTPServer(('127.0.0.1',8765),Handler)
        self.worker.start()
        threading.Thread(target=self.server.serve_forever,daemon=True).start()
    def stop_worker(self):
        self.stopping.set();self.worker.join(timeout=10)
    def close(self):
        self.stop_worker();self.server.shutdown();self.server.server_close()
