"""Real Redis/PostgreSQL failure and recovery; owns only disposable local services."""
import contextlib
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time


def wait(check, seconds=30):
    deadline=time.monotonic()+seconds
    while time.monotonic()<deadline:
        if check(): return
        time.sleep(.1)
    raise AssertionError('Condition did not become true')


def main():
    with tempfile.TemporaryDirectory(prefix='qtest-',dir='/tmp') as folder:
        root=Path(folder);pg=root/'pg';processes=[];started=False
        port_socket=socket.socket();port_socket.bind(('127.0.0.1',0));port=port_socket.getsockname()[1];port_socket.close()
        os.environ.update(DATABASE_URL=f'postgresql://queue_demo@/postgres?host={root}',REDIS_HOST='127.0.0.1',REDIS_PORT=str(port),QUEUE_CONFIG=str(root/'runtime.json'))
        import queue_lab as q
        limit=6*1024**2
        def settings(memory):
            temporary=root/'new.json';temporary.write_text(json.dumps(dict(redisMaxmemory=memory,producerEnabled=False,expiresAt=0)));temporary.replace(root/'runtime.json')
        settings(limit)
        try:
            subprocess.run(['initdb','-D',str(pg),'-U','queue_demo','--auth=trust','--no-locale','--encoding=UTF8'],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE)
            subprocess.run(['pg_ctl','-D',str(pg),'-l',str(root/'pg.log'),'-o',f"-k {root} -c listen_addresses='' -c shared_buffers=16MB -c max_connections=15",'-w','start'],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE);started=True
            log=(root/'process.log').open('w')
            processes.append(subprocess.Popen(['redis-server','--bind','127.0.0.1','--port',str(port),'--save','','--appendonly','yes','--dir',folder,'--maxmemory',str(limit),'--maxmemory-policy','noeviction'],stdout=log,stderr=log))
            time.sleep(.3)
            with q.connect() as db,contextlib.closing(q.redis()) as r:
                q.initialize(db)
                for role in ['worker','configure']:
                    processes.append(subprocess.Popen([sys.executable,str(Path(q.__file__)),role],stdout=log,stderr=log))
                q.submit(db,r,'healthy',128)
                wait(lambda:db.execute("SELECT completed_at IS NOT NULL FROM queue_jobs WHERE id='healthy'").fetchone()[0])
                with q.connect() as blocker:
                    with blocker.transaction():
                        blocker.execute('SELECT * FROM maintenance_gate FOR UPDATE')
                        q.submit(db,r,'notification',128)
                        wait(lambda:r('HLEN','inflight')==1)
                        for size in [32768,1024]:
                            for i in range(2000):
                                if not q.submit(db,r,f'job-{size}-{i}',size):break
                            else:raise AssertionError('Failed to fill Redis')
                wait(lambda:db.execute("SELECT completed_at IS NOT NULL FROM queue_jobs WHERE id='notification'").fetchone()[0])
                count=r('LLEN','pending');assert count>0
                for _ in range(3):
                    time.sleep(1);assert r('LLEN','pending')==count;assert r('HLEN','inflight')==0
                assert db.execute("SELECT count(*) FROM pg_stat_activity WHERE wait_event_type='Lock'").fetchone()[0]==0
                assert 'claim_failed' in (root/'process.log').read_text()
                settings(limit+2*1024**2)
                wait(lambda:int(r('CONFIG','GET','maxmemory')[1])==limit+2*1024**2)
                wait(lambda:r('LLEN','pending')==0 and r('HLEN','inflight')==0,60)
                settings(limit);wait(lambda:int(r('CONFIG','GET','maxmemory')[1])==limit)
                q.submit(db,r,'fresh',32768)
                wait(lambda:db.execute("SELECT completed_at IS NOT NULL FROM queue_jobs WHERE id='fresh'").fetchone()[0])
                q.verify(db,r)
                assert all(p.poll() is None for p in processes)
                print('PASS: real lock, cleared dependency, repeated claim OOM, no restarts, live configuration recovery, exact IDs, fresh work')
        finally:
            for p in reversed(processes):
                p.terminate()
                try:p.wait(timeout=8)
                except subprocess.TimeoutExpired:p.kill();p.wait()
            if started:subprocess.run(['pg_ctl','-D',str(pg),'-m','fast','-w','stop'],stdout=subprocess.DEVNULL,check=True)


if __name__=='__main__':main()
