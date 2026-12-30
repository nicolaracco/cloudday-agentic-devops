#!/usr/bin/env python3
"""redact.py in.cast out.cast : same-length substitutions for lab hosts and emails.

Same length keeps the cursor-positioned words after them in place. Exits 1 if a
host or name is still in the event text afterwards (split by an escape sequence).
"""
import json, re, sys
SUBS = {'203.0.113.19.sslip.io': 'lab.cloudday.internal', 'lab@condense.tech': 'lab@cloudday.test'}
assert all(len(a) == len(b) for a, b in SUBS.items())
LEFT = re.compile(r'(?i)sslip|condense|nicola|racco|/Users/|203\.0\.113')
src, dst = sys.argv[1:3]
bad = 0
with open(src) as f, open(dst, 'w') as o:
    o.write(f.readline())  # header: metadata only, not rendered
    for line in f:
        e = json.loads(line)
        if len(e) > 2 and isinstance(e[2], str):
            for a, b in SUBS.items():
                e[2] = e[2].replace(a, b)
            plain = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', e[2]).replace('nicola@condense.tech', '').replace('user.name=nicola', '')
            plain = re.sub(r'nicola@c?o?n?d?e?n?s?e?…', '', plain)  # the same address cut off by the screen edge  # public: may stay
            if LEFT.search(plain):
                bad += 1; print('left:', repr(plain[:120]), file=sys.stderr)
        o.write(json.dumps(e, ensure_ascii=False) + '\n')
sys.exit(1 if bad else 0)
