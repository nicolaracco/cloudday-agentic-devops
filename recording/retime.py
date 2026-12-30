#!/usr/bin/env python3
"""Retime an asciicast v3 without reordering or dropping output.

usage: retime.py raw.cast cuts.json out.cast

cuts.json: {"default": 8, "idle_cap": 0.4,
            "realtime": [[start, end], ...],   # seconds in the raw take
            "holds": [[at, seconds], ...],     # pause on the frame shown at `at`
            "end": seconds}                    # drop output after this point
Events inside a realtime window keep their original pace (idle capped at 2 s);
everything else runs at `default`x with gaps capped at `idle_cap` seconds.
"""
import json
import sys

raw, cuts_path, out = sys.argv[1:4]
cuts = json.load(open(cuts_path))
fast, idle_cap = cuts.get('default', 8), cuts.get('idle_cap', 0.4)
windows = cuts.get('realtime', [])
holds = sorted(cuts.get('holds', []))
end = cuts.get('end')

with open(raw) as f:
    header = json.loads(f.readline())
    events = [json.loads(line) for line in f if line.strip()]

def realtime(t):
    return any(a <= t <= b for a, b in windows)

clock, kept = 0.0, []
for interval, kind, data in events:   # v3: time is the interval since the previous event
    clock += interval
    if end is not None and clock > end:
        break
    new = min(interval, 2.0) if realtime(clock) else min(interval / fast, idle_cap)
    while holds and holds[0][0] <= clock:
        new += holds.pop(0)[1]
    kept.append([round(new, 6), kind, data])
if holds and kept:   # a hold after the last kept event extends the final frame
    # A no-op SGR reset, not '': agg drops empty events and the hold with them.
    kept.append([sum(h[1] for h in holds), 'o', '\x1b[0m'])

header.pop('idle_time_limit', None)
with open(out, 'w') as f:
    f.write(json.dumps(header) + '\n')
    for e in kept:
        f.write(json.dumps(e) + '\n')
print(f'{clock:.1f}s raw -> {sum(e[0] for e in kept):.1f}s')
