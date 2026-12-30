#!/usr/bin/env python3
"""Step 7 watcher (split, 2026-11-14): start the improver when a push to main touches incidents/.

Runs on the host, the twin of alert-watch.py. Polls lab/cluster's main every ~5 s
through the Forgejo API (admin credentials from the lab's secrets.env, never in the
container). On a new head it fetches main into a local bare mirror and diffs it
against the last head it saw; if the push changed anything under incidents/, it
builds the improver's own clone (workspace.sh split, ROLE=improver, LASTING=1) and
runs `take.sh improve` with the message in PUSH_PROMPT:

  /lasting-fix Commit <sha> on lab/cluster main changed incidents/<file>.

One improver run per push. With --once it exits after the first run (a take).

  --since SHA   the head to diff from (default: main when it starts)
  --out DIR     where the run goes: output.txt, transcript.jsonl, run.json, watch.log
  --once        stop after one improver run
  --dry-run     print the message instead of starting the improver
"""
import argparse
import base64
import glob
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.request
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
API = "http://127.0.0.1:13000/api/v1/repos/lab/cluster"
SECRETS = os.path.expanduser("~/oncall/.secrets")
MIRROR = os.path.join(SECRETS, "push-watch.git")
IWS = os.environ.get("IMPROVER_WS", os.path.expanduser("~/oncall/improver"))
PROJ = os.path.expanduser("~/oncall/.claude/projects/-home-oncall-improver")
POLL = 5


def env_file(path):
    out = {}
    for line in open(path):
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            out[k.removeprefix("export ").strip()] = v.strip().strip('"').strip("'")
    return out


LAB = env_file(os.path.join(os.path.dirname(os.path.abspath(__file__)), "../lab/secrets.env"))
AUTH = base64.b64encode(f"{LAB['LAB_UI_USER']}:{LAB['LAB_UI_PASSWORD']}".encode()).decode()


def now():
    return datetime.now(timezone.utc).strftime("%H:%M:%S")


def say(msg, log=None):
    line = f"[{now()}] {msg}"
    print(line, flush=True)
    if log:
        with open(log, "a") as f:
            f.write(line + "\n")


def main_sha():
    req = urllib.request.Request(f"{API}/branches/main", headers={"Authorization": f"Basic {AUTH}"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.load(r)["commit"]["id"]


def git(*args, **kw):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True, **kw).stdout


def changed_incidents(base, head):
    if not os.path.isdir(MIRROR):
        git("init", "-q", "--bare", MIRROR)
    git("-C", MIRROR, "-c", f"http.extraHeader=Authorization: Basic {AUTH}",
        "fetch", "-q", "http://127.0.0.1:13000/lab/cluster.git", "+main:refs/heads/main")
    names = git("-C", MIRROR, "diff", "--name-only", base, head).split()
    return [n for n in names if n.startswith("incidents/")]


def run_improver(prompt, out, log, skills=None):
    env = dict(os.environ, WS=IWS, ROLE="improver", **(skills or {"LASTING": "1"}))
    b = subprocess.run([os.path.join(HERE, "workspace.sh"), "split"], env=env, capture_output=True, text=True)
    say(b.stdout.strip() or b.stderr.strip(), log)
    if b.returncode:
        return {"end": "workspace failed"}
    before = set(glob.glob(os.path.join(PROJ, "*.jsonl")))
    t0 = time.time()
    with open(os.path.join(out, "output.txt"), "w") as f:
        rc = subprocess.run([os.path.join(HERE, "take.sh"), "improve"], env=dict(os.environ, PUSH_PROMPT=prompt),
                            stdout=f, stderr=subprocess.STDOUT).returncode
    secs = int(time.time() - t0)
    new = sorted(set(glob.glob(os.path.join(PROJ, "*.jsonl"))) - before, key=os.path.getmtime)
    if new:
        with open(os.path.join(out, "transcript.jsonl"), "w") as dst:
            for p in new:
                dst.write(open(p).read())
    shutil.copy(os.path.join(IWS, "CLAUDE.md"), os.path.join(out, "agent-CLAUDE.md"))
    return {"end": "done" if rc == 0 else f"exit {rc}", "seconds": secs, "transcripts": len(new)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--since")
    ap.add_argument("--out", default=os.path.join(HERE, "takes", "improver-" + datetime.now().strftime("%Y%m%d-%H%M%S")))
    ap.add_argument("--once", action="store_true")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    log = os.path.join(a.out, "watch.log")
    seen = a.since or main_sha()
    say(f"Watching lab/cluster main for pushes that touch incidents/ (from {seen[:7]})", log)
    while True:
        time.sleep(POLL)
        try:
            head = main_sha()
        except Exception as e:  # a dropped tunnel: the watchdog brings it back
            say(f"poll failed: {e}", log)
            continue
        if head == seen:
            continue
        files = changed_incidents(seen, head)
        if not files:
            say(f"push {seen[:7]}..{head[:7]}: nothing under incidents/", log)
            seen = head
            continue
        prompt = f"/lasting-fix Commit {head[:7]} on lab/cluster main changed {', '.join(files)}."
        say(f"push {seen[:7]}..{head[:7]} changed {', '.join(files)}: starting the improver", log)
        say(f"message: {prompt}", log)
        if a.dry_run:
            res = {"end": "dry-run"}
        else:
            res = run_improver(prompt, a.out, log)
        res.update({"since": seen, "head": head, "files": files, "prompt": prompt})
        json.dump(res, open(os.path.join(a.out, "run.json"), "w"), indent=1)
        say(f"improver {res['end']}" + (f" after {res['seconds']}s" if "seconds" in res else ""), log)
        seen = head
        if a.once:
            return 0


if __name__ == "__main__":
    sys.exit(main())
