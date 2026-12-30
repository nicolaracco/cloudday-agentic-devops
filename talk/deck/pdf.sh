#!/usr/bin/env bash
# Print talk/presentation/index.html to agentic-devops.pdf, one page per slide, with Chrome.
# CHROME=<path> to use another Chromium.
set -euo pipefail
here="$(cd "$(dirname "$0")/../presentation" && pwd)"
"${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}" --headless --disable-gpu \
  --user-data-dir="$(mktemp -d)" --virtual-time-budget=10000 --no-pdf-header-footer \
  --print-to-pdf="$here/agentic-devops.pdf" "file://$here/index.html"
