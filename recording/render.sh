#!/usr/bin/env bash
# render.sh in.cast out.mp4 [highlights.json] : asciicast -> 1600x900 MP4 (the clip frame's size),
# constant 30 fps, in the deck's Drawing Room look, plus out-poster.png (the first frame).
# With pace.py's highlights.json, each held step is banded, the rest dimmed, captions added.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
in=$1 out=$2 hl=${3:-}
gif="${out%.mp4}.gif"
# Lab host and commit email out of the picture (same-length, see redact.py), then the deck palette.
red=$(mktemp -t cast.XXXXXX).cast; "$here/redact.py" "$in" "$red"
col=$(mktemp -t cast.XXXXXX).cast; "$here/recolor.py" "$red" "$col"; in=$col
# retime.py ends a final hold with a no-op event; agg merges it and shows the
# last frame for --last-frame-duration (default 3 s), so pass the hold there.
last=$(tail -n 1 "$in" | python3 -c 'import json,sys; t,k,d=json.load(sys.stdin); print(t if d=="\x1b[0m" else 3)')
# 100x26 at 26 px / 1.28 renders 1591x899: rows at y = 17 + 33.28 r (see highlight.py).
# Theme: lacquer ground, ivory text, then the 8 ANSI colours (brights repeat them).
pal=1B2335,E39A92,9CCB98,DDBF7E,C8A25C,E39A92,E8D5A6,F1EBDD
agg --last-frame-duration "$last" --font-size 26 --line-height 1.28 --theme "121826,F1EBDD,$pal,$pal" \
  --idle-time-limit 10 --font-family "JetBrains Mono,Menlo,Apple Symbols" \
  --font-dir "$here/fonts" --font-dir /System/Library/Fonts "$in" "$gif" >/dev/null
if [ -n "$hl" ]; then
  # Bands and captions: highlight.py runs the ffmpeg step itself.
  "$here/.venv/bin/python" "$here/highlight.py" "$gif" "$out" "$hl"
else
  ffmpeg -loglevel error -y -i "$gif" \
    -vf "fps=30,pad=1600:900:(ow-iw)/2:(oh-ih)/2:color=#121826,format=yuv420p" \
    -c:v libx264 -crf 16 -movflags +faststart "$out"
fi
ffmpeg -loglevel error -y -i "$out" -frames:v 1 "${out%.mp4}-poster.png"
ffprobe -v error -show_entries stream=width,height,r_frame_rate:format=duration -of compact "$out"
