#!/usr/bin/env python3
"""Turn agg's GIF into the 1600x900 MP4 with pace.py's bands and captions.

usage: highlight.py in.gif out.mp4 highlights.json   (needs Pillow: use .venv)

agg at --font-size 26 --line-height 1.28 puts row r at y = 17 + 33.28 r (measured).
During a hold the rest of the terminal sinks toward the lacquer ground and the
held rows, left at full contrast, are inlaid with brass: hairlines above and
below and a bar at the left edge. A step with a caption also gets a square
raised-lacquer panel, as wide as the terminal, with a brass rule, under its
rows (above them when there is no room), set in Jost.
With pace.py's "fast" stretches (pace.json "ff": true), each one gets a
fast-forward mark: a brass ▶▶ FAST FORWARD tag in the bottom-right corner, like a
VCR's on-screen display. (The rolling tracking bands were dropped on 2026-11-16:
they read as a stray grey line.)
"""
import json
import os
import subprocess
import sys
import tempfile
import textwrap

from PIL import Image, ImageDraw, ImageFont

TOP, ROW = 17, 33.28
X0, X1 = 16, 1576                     # the terminal's text area
W, H = 1600, 900                      # the clip frame on the slide
DIM = '0x121826@0.5'                  # lacquer; dimmed ivory stays at 4.6:1
LINE = '0xC8A25C@0.7'                 # brass hairlines
BAR = '0xC8A25C'
FONT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'fonts', 'Jost.ttf')
SIZE, PAD_X, PAD_Y, GAP = 32, 30, 18, 12
PANEL, RULE, INK = '#1B2335', '#C8A25C', '#F1EBDD'

gif, out, hl = sys.argv[1:4]
data = json.load(open(hl))
width, height = Image.open(gif).size
font = ImageFont.truetype(FONT, SIZE)
font.set_variation_by_axes([500])
tmp = tempfile.mkdtemp(prefix='captions-')


def card(text, path, extra=0):
    w = X1 - X0
    max_w = w - 2 * PAD_X - 8
    chars = max(20, int(max_w / (SIZE * 0.5)))
    lines = textwrap.wrap(text, chars)
    while any(font.getlength(l) > max_w for l in lines):
        chars -= 2
        lines = textwrap.wrap(text, chars)
    line_h = int(SIZE * 1.3)
    h = line_h * len(lines) + 2 * PAD_Y + extra
    im = Image.new('RGB', (w, h), PANEL)
    d = ImageDraw.Draw(im)
    d.rectangle([0, 0, w - 1, h - 1], outline=RULE, width=2)
    d.rectangle([0, 0, 7, h - 1], fill=RULE)
    for i, l in enumerate(lines):
        d.text((8 + PAD_X, PAD_Y + extra // 2 + i * line_h + (line_h - SIZE) // 2 - 3), l, font=font, fill=INK)
    im.save(path)
    return w, h


def ff_tag(path):
    # Two triangles drawn (Jost has no ▶), then the words; a lacquer shadow keeps it off the text.
    f = ImageFont.truetype(FONT, 30)
    f.set_variation_by_axes([600])
    label = 'FAST FORWARD'
    tw = int(f.getlength(label))
    w, h = 22 + 22 + 16 + tw + 8, 44
    im = Image.new('RGBA', (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    for dx, dy, col in ((2, 2, (18, 24, 38, 230)), (0, 0, (200, 162, 92, 255))):
        for k in (0, 22):
            d.polygon([(k + dx, 9 + dy), (k + 22 + dx, 22 + dy), (k + dx, 35 + dy)], fill=col)
        d.text((60 + dx, 4 + dy), label, font=f, fill=col)
    im.save(path)
    return w, h


boxes, overlays, inputs = [], [], []
for k, h in enumerate(data['highlights']):
    on = f"enable='between(t,{h['from']},{h['to']})'"
    r0, r1 = h['rows']
    y0, y1 = round(TOP + ROW * r0) - 3, round(TOP + ROW * (r1 + 1)) + 3
    boxes.append(f'drawbox=x=0:y=0:w=iw:h={y0}:color={DIM}:t=fill:{on}')
    boxes.append(f'drawbox=x=0:y={y1}:w=iw:h=ih-{y1}:color={DIM}:t=fill:{on}')
    boxes.append(f'drawbox=x=0:y={y0 - 2}:w=iw:h=2:color={LINE}:t=fill:{on}')
    boxes.append(f'drawbox=x=0:y={y1}:w=iw:h=2:color={LINE}:t=fill:{on}')
    boxes.append(f'drawbox=x=3:y={y0}:w=5:h={y1 - y0}:color={BAR}:t=fill:{on}')
    if h.get('caption'):
        path = os.path.join(tmp, f'caption-{k}.png')
        w, ch = card(h['caption'], path)
        # Grow the panel to a row boundary so no half-covered glyphs peek past it.
        if y1 + 2 + GAP + ch <= height - 8:
            y = y1 + 2 + GAP
            edge = min(height, next(round(TOP + ROW * r) + 2 for r in range(40) if TOP + ROW * r + 2 >= y + ch))
            card(h['caption'], path, edge - y - ch)
        else:
            y = y0 - 2 - GAP - ch
            edge = max(0, max(round(TOP + ROW * r) - 2 for r in range(40) if TOP + ROW * r - 2 <= y))
            card(h['caption'], path, y - edge)
            y = edge
        inputs += ['-loop', '1', '-i', path]
        overlays.append((len(inputs) // 4, X0, max(0, y), on))

fast = data.get('fast', [])
if fast:
    on = "enable='" + '+'.join(f'between(t,{a},{b})' for a, b in fast) + "'"
    path = os.path.join(tmp, 'ff.png')
    w, h = ff_tag(path)
    inputs += ['-loop', '1', '-i', path]
    x, y = width - w - 28, round(TOP + ROW * 24.5) - h // 2 - 2
    # Blank the footer under the tag: Claude Code's right-hand status (effort, etc.) shows through otherwise.
    boxes.append(f'drawbox=x={x - 16}:y={y}:w=iw-{x - 16}:h={h}:color=0x121826:t=fill:{on}')
    overlays.append((len(inputs) // 4, x, y, on))

graph = f"[0:v]fps=30,{','.join(boxes) or 'null'}[v0]"
for n, (idx, x, y, on) in enumerate(overlays, 1):
    graph += f";[v{n - 1}][{idx}:v]overlay=x={x}:y={y}:shortest=0:eof_action=pass:{on}[v{n}]"
graph += f";[v{len(overlays)}]pad={W}:{H}:(ow-iw)/2:(oh-ih)/2:color=#121826,format=yuv420p[out]"
# The looped caption images never end: bound the output by the GIF's length.
dur = subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', gif],
                     capture_output=True, text=True).stdout.strip()
subprocess.run(['ffmpeg', '-loglevel', 'error', '-y', '-i', gif, *inputs, '-filter_complex', graph,
                '-map', '[out]', '-t', dur, '-c:v', 'libx264', '-crf', '16', '-movflags', '+faststart', out],
               check=True)
