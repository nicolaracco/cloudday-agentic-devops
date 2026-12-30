#!/usr/bin/env bash
# frame-pair.sh a.cast Ta b.cast Tb out.png : the screen of each cast at its raw time T (seconds from start),
# both rendered through render.sh (redact, recolor, agg), labelled and stacked side by side.
# For checking a replayed -p take against the original interactive take (2026-11-14).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp=$(mktemp -d -t pair)
cut() { python3 - "$1" "$2" "$3" <<'PY'
import json, sys
src, T, dst = sys.argv[1], float(sys.argv[2]), sys.argv[3]
lines = open(src).read().splitlines()
out, t = [lines[0]], 0.0
for l in lines[1:]:
    ev = json.loads(l); t += ev[0]          # asciicast v3: relative times
    if t > T: break
    out.append(l)
out.append(json.dumps([1.0, 'o', '\x1b[0m']))
open(dst, 'w').write('\n'.join(out) + '\n')
PY
}
cut "$1" "$2" "$tmp/a.cast"; cut "$3" "$4" "$tmp/b.cast"
"$here/render.sh" "$tmp/a.cast" "$tmp/a.mp4" >/dev/null; "$here/render.sh" "$tmp/b.cast" "$tmp/b.mp4" >/dev/null
for x in a b; do ffmpeg -loglevel error -y -sseof -0.1 -i "$tmp/$x.mp4" -frames:v 1 "$tmp/$x.png"; done
"$here/.venv/bin/python" - "$tmp/a.png" "$tmp/b.png" "$5" "${LA:-original}" "${LB:-replay}" <<'PY'
import sys
from PIL import Image, ImageDraw, ImageFont
a, b = Image.open(sys.argv[1]).convert('RGB'), Image.open(sys.argv[2]).convert('RGB')
im = Image.new('RGB', (a.width + b.width + 24, a.height + 64), '#0B0F18')
im.paste(a, (0, 64)); im.paste(b, (a.width + 24, 64))
d = ImageDraw.Draw(im)
try: f = ImageFont.truetype('/System/Library/Fonts/Supplemental/Arial.ttf', 34)
except OSError: f = ImageFont.load_default()
d.text((24, 14), sys.argv[4], fill='#C8A25C', font=f); d.text((a.width + 48, 14), sys.argv[5], fill='#C8A25C', font=f)
im.save(sys.argv[3])
PY
echo "$5"
