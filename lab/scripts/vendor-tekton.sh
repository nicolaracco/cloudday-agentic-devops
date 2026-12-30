#!/usr/bin/env bash
# Vendors Tekton's release manifests into local charts under core/charts/tekton/,
# since Tekton publishes no Helm charts. Bump a version below and rerun to upgrade.
set -euo pipefail

PIPELINE=v1.15.5
TRIGGERS=v0.37.2
DASHBOARD=v0.73.0

BASE=https://infra.tekton.dev/tekton-releases
DEST="$(cd "$(dirname "$0")/.." && pwd)/core/charts/tekton"

# vendor <chart> <version> <url>
vendor() {
  local dir="$DEST/$1"
  mkdir -p "$dir/templates"
  cat > "$dir/Chart.yaml" <<EOF
apiVersion: v2
name: tekton-$1
description: Tekton's upstream release manifest, vendored by scripts/vendor-tekton.sh
version: ${2#v}
appVersion: "$2"
EOF
  # helmfile creates the tekton-pipelines namespace itself (it holds the Helm
  # releases), so drop it from the manifest or Helm refuses to adopt it.
  curl -fsSL "$3" | awk '
    /^---$/ { flush(); next }
    { doc = doc $0 "\n" }
    function flush() {
      if (doc !~ /\nkind: Namespace\n/ || doc !~ /\n  name: tekton-pipelines\n/) printf "---\n%s", doc
      doc = ""
    }
    END { flush() }
  ' > "$dir/templates/release.yaml"
  echo "vendored $1 $2"
}

vendor pipelines "$PIPELINE" "$BASE/pipeline/previous/$PIPELINE/release.yaml"
vendor triggers "$TRIGGERS" "$BASE/triggers/previous/$TRIGGERS/release.yaml"
vendor interceptors "$TRIGGERS" "$BASE/triggers/previous/$TRIGGERS/interceptors.yaml"
vendor dashboard "$DASHBOARD" "$BASE/dashboard/previous/$DASHBOARD/release.yaml"

# Triggers' pods exit until config-triggers-core-interceptors exists, but upstream ships
# it with the interceptors, installed only once Triggers is ready (Helm 4 never gets
# past that wait). Move the ConfigMap to the triggers chart.
python3 - "$DEST" <<'PY'
import pathlib, sys
dest = pathlib.Path(sys.argv[1])
source, target = (dest / c / 'templates/release.yaml' for c in ('interceptors', 'triggers'))
docs = source.read_text().split('---\n')
moved = [d for d in docs if '\nkind: ConfigMap\n' in d and '\n  name: config-triggers-core-interceptors\n' in d]
assert len(moved) == 1, 'config-triggers-core-interceptors not found in interceptors.yaml'
source.write_text('---\n'.join(d for d in docs if d is not moved[0]))
target.write_text(target.read_text().rstrip('\n') + '\n---\n' + moved[0])
PY
