#!/usr/bin/env python3
"""Retrospective trigger (2026-11-15): the calendar's turn, sibling of alert-watch.py and push-watch.py.

On stage it runs every Monday morning; in the Lab it fires once, on demand. It builds the
improver's clone with the retro skill (workspace.sh split, ROLE=improver, RETRO=1) and runs
`take.sh improve` with:

  /retro Weekly retrospective. Today is <date>.

Then it saves the PRs on lab/cluster and lab/queue-service, as run-take.sh does, so
score-retro.py can read them before the next reset.

  --out DIR     the take folder: improver/ (run.json, transcript.jsonl, output.txt, watch.log) and prs/
  --date DATE   the day the run believes it is (default 2026-12-15: the seeded month's end)
  --dry-run     print the message instead of starting the improver
"""
import argparse
import importlib.util
import json
import os
import sys
import urllib.request
from datetime import datetime

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("push_watch", os.path.join(HERE, "push-watch.py"))
pw = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(pw)
API = "http://127.0.0.1:13000/api/v1/repos/lab"


def get(path, raw=False):
    req = urllib.request.Request(f"{API}/{path}", headers={"Authorization": f"Basic {pw.AUTH}"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return r.read().decode() if raw else json.load(r)


def save_prs(out):
    d = os.path.join(out, "prs")
    os.makedirs(d, exist_ok=True)
    counts = {}
    for repo in ("cluster", "queue-service"):
        prs = [{"number": p["number"], "title": p["title"], "state": p["state"], "merged": p["merged"],
                "user": p["user"]["login"], "head": p["head"]["ref"], "base": p["base"]["ref"], "body": p["body"]}
               for p in get(f"{repo}/pulls?state=all&limit=50")]
        json.dump(prs, open(os.path.join(d, f"{repo}.json"), "w"), indent=1)
        for p in prs:
            open(os.path.join(d, f"{repo}-{p['number']}.diff"), "w").write(get(f"{repo}/pulls/{p['number']}.diff", raw=True))
        counts[repo] = len(prs)
    return counts


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.join(HERE, "takes", "retro-" + datetime.now().strftime("%Y%m%d-%H%M%S")))
    ap.add_argument("--date", default="2026-12-15")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()
    imp = os.path.join(a.out, "improver")
    os.makedirs(imp, exist_ok=True)
    log = os.path.join(imp, "watch.log")
    prompt = f"/retro Weekly retrospective. Today is {a.date}."
    head = pw.main_sha()
    pw.say(f"Calendar: Monday morning on lab/cluster main {head[:7]}: starting the improver", log)
    pw.say(f"message: {prompt}", log)
    if a.dry_run:
        res = {"end": "dry-run"}
    else:
        res = pw.run_improver(prompt, imp, log, skills={"LASTING": "0", "RETRO": "1"})
        res["prs"] = save_prs(a.out)
    res.update({"head": head, "prompt": prompt, "trigger": "calendar"})
    json.dump(res, open(os.path.join(imp, "run.json"), "w"), indent=1)
    pw.say(f"improver {res['end']}" + (f" after {res['seconds']}s" if "seconds" in res else ""), log)
    return 0


if __name__ == "__main__":
    sys.exit(main())
