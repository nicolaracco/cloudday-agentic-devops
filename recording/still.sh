#!/usr/bin/env bash
# still.sh in.cast out.png rows : rows (e.g. 0,8,11) of the cast's last screen, stacked and cropped to their text, in the deck's
# Drawing Room look on the raised-lacquer panel (#1B2335) the guardrail-stills slide uses.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
in=$1 out=$2 rows=$3
red=$(mktemp -t cast).cast; "$here/redact.py" "$in" "$red"
col=$(mktemp -t cast).cast; "$here/recolor.py" "$red" "$col"
gif=$(mktemp -t still).gif
pal=1B2335,E39A92,9CCB98,DDBF7E,C8A25C,E39A92,E8D5A6,F1EBDD
agg --font-size 26 --line-height 1.28 --theme "1B2335,F1EBDD,$pal,$pal" \
  --font-family "JetBrains Mono,Menlo,Apple Symbols" --font-dir "$here/fonts" --font-dir /System/Library/Fonts \
  "$col" "$gif" >/dev/null
"$here/.venv/bin/python" - "$gif" "$out" "$rows" <<'PY'
import sys
from PIL import Image, ImageChops
im = Image.open(sys.argv[1]); im.seek(im.n_frames - 1); im = im.convert('RGB')
TOP, ROW = 17, 33.28                     # agg row geometry at 26 px / 1.28, as in highlight.py
rows = [int(r) for r in sys.argv[3].split(',')]
strips = [im.crop((0, round(TOP + ROW * r), im.width, round(TOP + ROW * (r + 1)))) for r in rows]
im = Image.new('RGB', (im.width, sum(s.height for s in strips) + 2 * TOP), '#1B2335')
y = TOP
for s in strips:
    im.paste(s, (0, y)); y += s.height
box = ImageChops.difference(im, Image.new('RGB', im.size, '#1B2335')).point(lambda v: 255 if v > 24 else 0).getbbox()
pad = 20
im.crop((box[0] - pad, box[1] - pad, box[2] + pad, box[3] + pad)).save(sys.argv[2])
print(sys.argv[2], im.crop(box).size)
PY
