#!/usr/bin/env bash
# path-check.sh <check.mjs>: runs the models beside some code and drives their bad paths on that code. Needs Java 11+ and tla2tools.jar.
# exit 0 the code stops every bad path, 1 it does not, 4 the code has moved and the model is old, 2 or 3 not checked
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JAVA="$(command -v "${JAVA:-java}")" || { echo "path-check.sh: no Java; set JAVA" >&2; exit 2; }
for jar in "${TLA2TOOLS:-}" "${XDG_DATA_HOME:-$HOME/.local/share}"/himmel/statechart/*/tla2tools.jar /opt/offbox-tools/tla2tools.jar; do
    [ ! -f "$jar" ] || break
done
[ -f "$jar" ] || { echo "path-check.sh: no tla2tools.jar; run scripts/machine-setup/setup-statechart.sh --install or set TLA2TOOLS" >&2; exit 2; }
. "$here/../lib/himmel-tmp.sh" || exit 2
HIMMEL_TMP_ROOT="$(himmel_tmp_mkdir path-check)" || exit 2
trap 'rm -rf "$HIMMEL_TMP_ROOT"' EXIT
export JAVA TLA2TOOLS="$jar" HIMMEL_TMP_ROOT
node "$1"
