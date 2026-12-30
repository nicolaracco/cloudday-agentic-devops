#!/usr/bin/env bash
# chain-split.sh A B : one step 7 split chain, headless. Take A = the responder alone
# (LASTING=0, from clean-main-end.sha like take 119/141, main captured); take B = the
# responder from A's main with lasting-fix in the project and push-watch starting the improver.
# Scores both with score-split.py into takes/chain-A-B.json.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; cd "$HERE"
A=${1:?take A}; B=${2:?take B}
VARIANT=split LASTING=0 CAPTURE=1 CLEAN="$HERE/clean-main-end.sha" ./print-batch.sh "$A" 1
[[ -s "takes/take-$A/main.sha" ]] || { echo "no main captured from take-$A: stopping"; exit 1; }
VARIANT=split LASTING=1 IMPROVER=1 CAPTURE=1 LIMIT=3000 CLEAN="$HERE/takes/take-$A/main.sha" ./print-batch.sh "$B" 1
python3 score-split.py "take-$A" "take-$B" | tee "takes/chain-$A-$B.json"
