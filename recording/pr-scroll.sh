#!/usr/bin/env bash
# pr-scroll.sh DIR CONV_END FILES_FROM FILES_TO [NAME] : a PR scroll from pr-capture.js's two screenshots.
# NAME (the output prefix) defaults to memory-pr. V (env) is the pan speed in px/s, default 64.
# Stacks DIR/NAME/conversation.png (rows 0..CONV_END: title to the end of the description)
# over DIR/NAME/files.png (rows FILES_FROM..FILES_TO: the changed-files bar to where the
# scroll ends) into DIR/NAME-page.png, then pans a 1920x1080 window down it at 64 px/s (take
# 152's pace): 3 s on the title, 2.5 s on the files bar, 3 s at the end.
# Writes DIR/NAME-scroll.mp4 and DIR/NAME-scroll-poster.png.
set -euo pipefail
D=$1 C=$2 F0=$3 F1=$4 N=${5:-memory-pr}
ffmpeg -loglevel error -y -i "$D/$N/conversation.png" -i "$D/$N/files.png" \
  -filter_complex "[0]crop=1920:$C:0:0[a];[1]crop=1920:$((F1 - F0)):0:$F0[b];[a][b]vstack" "$D/$N-page.png"
H=$(sips -g pixelHeight "$D/$N-page.png" | awk '/pixelHeight/{print $2}')
read -r T E < <(python3 -c "
H, C, v = $H, $C, float(${V:-64})
t1 = 3 + C / v; t2 = t1 + 2.5; ymax = H - 1080; t3 = t2 + (ymax - C) / v
print(f'{t3 + 3:.2f}', f'if(lt(t,3),0,if(lt(t,{t1:.3f}),(t-3)*{v},if(lt(t,{t2:.3f}),{C},if(lt(t,{t3:.3f}),{C}+(t-{t2:.3f})*{v},{ymax}))))')")
ffmpeg -loglevel error -y -loop 1 -framerate 30 -t "$T" -i "$D/$N-page.png" \
  -vf "crop=1920:1080:0:'$E',format=yuv420p" -c:v libx264 -crf 18 -r 30 "$D/$N-scroll.mp4"
ffmpeg -loglevel error -y -i "$D/$N-scroll.mp4" -frames:v 1 "$D/$N-scroll-poster.png"
echo "$D/$N-scroll.mp4: ${T}s, page ${H}px"
