#!/usr/bin/env bash
# Checks the models of the state database and drives their bad paths on the real code. Page: README.md. Needs Linux, Java 11+ and tla2tools.jar.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ "$(uname -s)" = Linux ] || { echo "check.sh: the state database needs flock and /proc (Linux)" >&2; exit 2; }
JAVA="$(command -v "${JAVA:-java}")" || { echo "check.sh: no Java; set JAVA" >&2; exit 2; }
for jar in "${TLA2TOOLS:-}" "${XDG_DATA_HOME:-$HOME/.local/share}"/himmel/statechart/*/tla2tools.jar /opt/offbox-tools/tla2tools.jar; do
    [ ! -f "$jar" ] || break
done
[ -f "$jar" ] || { echo "check.sh: no tla2tools.jar; run scripts/machine-setup/setup-statechart.sh --install or set TLA2TOOLS" >&2; exit 2; }
. "$here/../../lib/himmel-tmp.sh" || exit 2
HIMMEL_TMP_ROOT="$(himmel_tmp_mkdir state-model)" || exit 2
trap 'rm -rf "$HIMMEL_TMP_ROOT"' EXIT
unset HIMMEL_STATE_MONO HIMMEL_STATE_TEST_PAUSE HIMMEL_STATE_TEST_FAULT HIMMEL_STATE_TEST_BUDGET TICKET_STATUS_STATE_DIR HIMMEL_JIRA_MIRROR
export JAVA TLA2TOOLS="$jar" HIMMEL_TMP_ROOT
node "$here/check.mjs"
