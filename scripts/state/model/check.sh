#!/usr/bin/env bash
# Checks the models of the state database and drives their bad paths on the real code. Page: README.md. Needs Linux, Java 11+ and tla2tools.jar.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ "$(uname -s)" = Linux ] || { echo "check.sh: the state database needs flock and /proc (Linux)" >&2; exit 2; }
unset HIMMEL_STATE_MONO HIMMEL_STATE_TEST_PAUSE HIMMEL_STATE_TEST_FAULT HIMMEL_STATE_TEST_BUDGET TICKET_STATUS_STATE_DIR HIMMEL_JIRA_MIRROR
exec bash "$here/../../qa/path-check.sh" "$here/check.mjs"
