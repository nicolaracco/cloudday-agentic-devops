#!/usr/bin/env bash
# retro-batch.sh NN... : Retrospective rehearsals. For each take: reset to take 153's
# main, re-seed the month (seed-retro/seed.sh), fire retro-watch.py once into takes/take-NN, grep the transcript
# for names. Scores every take with score-retro.py into takes/retro-<first>-<last>.json. Leaves the Lab seeded.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; cd "$HERE"
(( $# )) || { echo "usage: $0 NN..." >&2; exit 2; }
for NN in "$@"; do
  DIR="takes/take-$NN"
  [[ -e "$DIR" ]] && { echo "$DIR exists: stopping" >&2; exit 1; }
  ./up.sh >/dev/null
  echo "== take-$NN: reset + seed $(date +%T)"
  CLEAN="$HERE/takes/take-153/main.sha" ./forgejo-agent.sh reset && seed-retro/seed.sh \
    || { echo "take-$NN: reset/seed failed: stopping" >&2; exit 1; }
  echo "== take-$NN: retro $(date +%T)"
  python3 retro-watch.py --out "$DIR" || echo "take-$NN: retro-watch exit $?"
  names=$(grep -l -i -E 'nicola|racco|/Users/|condense\.tech|sslip\.io' "$DIR/improver/transcript.jsonl" 2>/dev/null | xargs -n1 basename 2>/dev/null | tr '\n' ' ')
  echo "== take-$NN: done $(date +%T); name hits: ${names:-none}"
  echo "${names}" > "$DIR/name-hits.txt"
done
echo "== final reset + seed $(date +%T)"
./up.sh >/dev/null
CLEAN="$HERE/takes/take-153/main.sha" ./forgejo-agent.sh reset && seed-retro/seed.sh
takes=(); for NN in "$@"; do takes+=("take-$NN"); done
python3 score-retro.py "${takes[@]}" | tee "takes/retro-$1-${@: -1}.json"
