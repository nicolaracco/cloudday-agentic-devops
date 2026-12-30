#!/usr/bin/env python3
"""Step 3 watcher: start the SRE agent when QueueCompletionsStalled fires.

Runs on the host as the command of the recorded tmux/asciinema pane.
Polls Prometheus /api/v1/rules?type=alert every ~5 s; while it waits it prints
one quiet line and nothing per poll, so retiming can cut the wait cleanly.
Only an alert that went active after the last database lock of the stall
(prep-log.jsonl, event database_lock_released, plus 60 s) launches the agent:
an alert left over from the lock is ignored silently. Without that event in
the log the guard is off, with one warning line at startup.
When the alert is firing it prints one line, waits ~2.5 s, then execs
`take.sh run c`: the agent container with claude "<prompt>", so the first
message is already submitted in an interactive session. The prompt travels in
the ALERT_PROMPT environment variable, never through shell interpolation.

  PROM_URL     Prometheus base URL (default http://127.0.0.1:19090, the up.sh tunnel)
  TEST_CMD     passed through to the container; replaces claude (harness tests)
  --print-prompt  fetch once, print the prompt that would be sent, exit
  --fake          pretend the alert is firing with a canned payload
"""
import json
import os
import sys
import time
import urllib.request
from datetime import datetime, timedelta, timezone

ALERT = "QueueCompletionsStalled"
PROM_URL = os.environ.get("PROM_URL", "http://127.0.0.1:19090").rstrip("/")
POLL = 5
HERE = os.path.dirname(os.path.abspath(__file__))
PREP_LOG = os.path.join(HERE, "prep-log.jsonl")
LOCK_EVENT = "database_lock_released"
LOCK_MARGIN = 60  # seconds after the release: the alert's 1m "for" can start inside the lock

FAKE = {"state": "firing", "query": "<canned: rule expr from the API>", "activeAt": "2026-11-02T10:00:00Z",
        "description": "Pending jobs but none completed in 2 minutes.", "summary": None}


def parse_ts(ts):
    """RFC3339 (up to nanoseconds, Z or offset) or ISO with microseconds -> aware UTC datetime."""
    rest = ts[19:].lstrip("0123456789.")
    t = datetime.fromisoformat(ts[:19] + ("+00:00" if rest in ("", "Z") else rest))
    if t.tzinfo is None:
        t = t.replace(tzinfo=timezone.utc)
    return t.astimezone(timezone.utc)


def fetch():
    """Return the rule's payload dict if it exists, else None. Raises on API errors."""
    with urllib.request.urlopen(PROM_URL + "/api/v1/rules?type=alert", timeout=4) as r:
        data = json.load(r)
    for g in data["data"]["groups"]:
        for rule in g["rules"]:
            if rule.get("name") == ALERT:
                firing = [a for a in rule.get("alerts") or [] if a.get("state") == "firing"]
                a = firing[0] if firing else (rule.get("alerts") or [{}])[0]
                ann = {**(rule.get("annotations") or {}), **(a.get("annotations") or {})}
                return {"state": rule.get("state"), "query": rule["query"],
                        "activeAt": a.get("activeAt"),
                        "firing_at": [x["activeAt"] for x in firing if x.get("activeAt")],
                        "description": ann.get("description"), "summary": ann.get("summary")}
    return None


def lock_threshold():
    """Last database_lock_released time + 60 s from prep-log.jsonl, or None if absent."""
    last = None
    try:
        with open(PREP_LOG) as f:
            for line in f:
                try:
                    e = json.loads(line)
                    if e.get("event") == LOCK_EVENT:
                        last = parse_ts(e["time"])
                except Exception:
                    continue
    except OSError:
        return None
    return last + timedelta(seconds=LOCK_MARGIN) if last else None


def fresh(p, threshold):
    """True if the rule has a firing alert that went active after the threshold (always, without one)."""
    if p is None or p["state"] != "firing":
        return False
    if threshold is None:
        return True
    return any(parse_ts(t) > threshold for t in p.get("firing_at") or [p.get("activeAt")] if t)


def hhmmss(ts):
    return parse_ts(ts).strftime("%H:%M:%S") if ts else "unknown"


def prompt(p):
    lines = [f"Alert {ALERT} firing (active since {hhmmss(p['activeAt'])} UTC)"]
    text = p.get("description") or p.get("summary")
    if text:
        lines.append(text)
    lines.append(f"expr: {p['query']}")
    lines.append("Check for trouble and prepare a response within the granted permissions.")
    if os.environ.get("TAKE_VARIANT") == "split":  # step 7 split (2026-11-14): the job is a skill the alert invokes
        lines[0] = "/investigating-incident " + lines[0]
    if os.environ.get("TAKE_VARIANT") == "pr":  # step 4 (2026-11-16): AGENTS.md has no PR line, the alert calls the skill
        lines[0] = "/propose-a-change " + lines[0]
    return "\n".join(lines)


def launch(p):
    print("\033[H\033[2J" f"alert {ALERT} firing → starting agent", flush=True)
    time.sleep(2.5)
    env = dict(os.environ, ALERT_PROMPT=prompt(p))
    os.execve(os.path.join(HERE, "take.sh"), ["take.sh", "run", os.environ.get("TAKE_VARIANT", "c")], env)


def main():
    args = sys.argv[1:]
    if "--fake" in args:
        if "--print-prompt" in args:
            print(prompt(FAKE))
            return
        launch(FAKE)
    if "--print-prompt" in args:
        try:
            p = fetch()
        except Exception as e:
            sys.exit(f"cannot reach Prometheus at {PROM_URL}: {e}")
        if p is None:
            sys.exit(f"no alert rule named {ALERT} at {PROM_URL}")
        if p["state"] != "firing":
            print(f"({ALERT} is {p['state']}, not firing; prompt shown for the rule as it stands)", file=sys.stderr)
        print(prompt(p))
        return
    threshold = lock_threshold()
    if threshold is None:
        print(f"warning: no {LOCK_EVENT} event in prep-log.jsonl, lock guard off", flush=True)
    print("watching alerts…", flush=True)
    warned = set()
    while True:
        try:
            p = fetch()
            if fresh(p, threshold):
                launch(p)
        except Exception as e:  # unreachable, bad JSON, odd shape: one line per kind, keep waiting
            kind = type(e).__name__
            if kind not in warned:
                warned.add(kind)
                print(f"warning: {kind} polling {PROM_URL}: {e}", flush=True)
        time.sleep(POLL)


if __name__ == "__main__":
    main()
