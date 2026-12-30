#!/usr/bin/env python3
"""Map a Claude Code asciicast into the deck's Drawing Room palette.

usage: recolor.py in.cast out.cast

Claude Code's dark theme speaks in 256-colour codes; each one used in the takes
is rewritten as a 24-bit colour from the deck (lacquer ground, ivory, brass,
rose, green), every one at least 7:1 against the #121826 ground. Non-breaking
spaces become spaces (agg drew them as a stray Apple Symbols glyph after ⎿).
Text and timing don't change. Unmapped codes are reported on stderr.
"""
import json
import re
import sys

IVORY, BRASS, BRASS_LT, GOLD = 'F1EBDD', 'C8A25C', 'DDBF7E', 'E8D5A6'
DIM, ROSE, GREEN = 'B0A895', 'E39A92', '9CCB98'
FG = {
    '231': IVORY, '15': IVORY,
    '174': BRASS,                                          # Claude accent: spinner, status
    '216': BRASS_LT, '215': BRASS_LT, '180': BRASS_LT, '179': BRASS_LT, '220': BRASS_LT,
    '221': BRASS_LT, '185': BRASS_LT, '186': BRASS_LT, '187': BRASS_LT, '181': BRASS_LT,
    '141': BRASS_LT,
    '153': GOLD,                                           # inline code, paths
    '114': GREEN, '72': GREEN, '77': GREEN, '148': GREEN,  # tool bullets, diff +
    '211': ROSE, '167': ROSE, '203': ROSE, '204': ROSE,    # mode line, errors, diff -
    '244': DIM, '145': DIM, '246': DIM, '247': DIM, '248': DIM, '249': DIM,
}
BG = {
    '237': '232C42',                                       # message box: raised lacquer
    '16': '1B2335',
    '22': '1E3A2A', '28': '1E3A2A',                        # diff added
    '52': '4A1A24', '88': '4A1A24',                        # diff removed: oxblood
}
unmapped = set()


def rgb(h):
    return f'{int(h[0:2], 16)};{int(h[2:4], 16)};{int(h[4:6], 16)}'


def fix(params):
    out, parts, i = [], params.split(';'), 0
    while i < len(parts):
        p = parts[i]
        if p in ('38', '48') and i + 2 < len(parts) and parts[i + 1] == '5':
            n, table = parts[i + 2], FG if p == '38' else BG
            if n in table:
                out += [p, '2', rgb(table[n])]
            else:
                unmapped.add(f'{p};5;{n}')
                out += [p, '5', n]
            i += 3
            continue
        out.append(p)
        i += 1
    return ';'.join(out)


src, dst = sys.argv[1:3]
with open(src) as f, open(dst, 'w') as g:
    g.write(f.readline())
    for line in f:
        t, kind, data = json.loads(line)
        if kind == 'o':
            data = re.sub(r'\x1b\[([0-9;]*)m', lambda m: '\x1b[' + fix(m.group(1)) + 'm', data)
            data = data.replace('\xa0', ' ')
        g.write(json.dumps([t, kind, data]) + '\n')
if unmapped:
    print('recolor: unmapped', ' '.join(sorted(unmapped)), file=sys.stderr)
