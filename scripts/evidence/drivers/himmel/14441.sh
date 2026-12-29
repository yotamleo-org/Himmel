#!/usr/bin/env bash
# evidence: the state database write check names each planted write and telemetry breach, leaves the read-only twin alone, and passes a clean tree
# verify: refactor
# mutate: scripts/lint/check-state-db-writes.sh::$matching
# not-shown: how long a run takes, an unreadable file, a failed search, the closure walk over the four merge gates, and macOS
set -u

L=scripts/lint/check-state-db-writes.sh
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
w="$(mktemp -d "${TMPDIR:?}/ev-lint.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/t/scripts/zz" "$w/t/scripts/state" "$w/t/marketplace" || fail "no fixture tree"
put() { printf '%s\n' "$2" > "$w/t/$1" || fail "cannot write the fixture"; }

cli='sqlite3'
js='DatabaseSync'
py='sqlite3.connect'
api='openTelemetryWriter'
put 'scripts/zz/w space.sh' "$cli \"\$HOME/x/himmel-state.db\" \"INSERT INTO e VALUES (1);\""
put scripts/zz/r.sh "$cli -readonly \"\$HOME/x/himmel-state.db\" \"SELECT 1;\""
put scripts/state/own.sh "$cli himmel-state.db \"DELETE FROM e;\""
put scripts/zz/t.mjs "const db = new $js(\"himmel-telemetry.db\");"
put scripts/zz/api.mjs "import { $api as w } from \"../telemetry/db.mjs\";"
put scripts/zz/c.py "db = $py(os.environ['HIMMEL_STATE_DB_DIR'])"
put scripts/zz/go.sh 'bash scripts/telemetry/x.sh'
put scripts/zz/plain.sh 'echo plain'

echo "1. a tree with planted breaches"
out="$(bash "$L" --root "$w/t" 2>&1)"
rc=$?
printf '%s\n' "$out" | sed 's/^/| /'
echo "exit $rc"
expect() { printf '%s\n' "$1" >> "$w/want"; }
expect 'TELEMETRY-DB-WRITE scripts/zz/api.mjs:1 telemetry writer API'
expect 'STATE-DB-WRITE scripts/zz/c.py:1 sqlite3.connect'
expect 'TELEMETRY-GATE-ISOLATION scripts/zz/go.sh:1'
expect 'TELEMETRY-DB-WRITE scripts/zz/t.mjs:1 DatabaseSync'
expect 'STATE-DB-WRITE scripts/zz/w space.sh:1 sqlite3'
expect 'TELEMETRY-READ-API scripts/zz/api.mjs:1 import from of db.mjs'
want="$(cat "$w/want")"
{ [ "$rc" -eq 1 ] && [ "$out" = "$want" ]; } || fail "the planted tree was not reported as written here"

echo "2. the same tree with the breaches removed"
rm -f "$w/t/scripts/zz/w space.sh" "$w/t/scripts/zz/t.mjs" "$w/t/scripts/zz/api.mjs" "$w/t/scripts/zz/c.py" "$w/t/scripts/zz/go.sh"
out="$(bash "$L" --root "$w/t" 2>&1)"
rc=$?
printf '%s\n' "$out" | sed 's/^/| /'
echo "exit $rc"
{ [ "$rc" -eq 0 ] && [ "$out" = "state-db-writes: ok" ]; } || fail "the clean tree did not pass"
echo "EVIDENCE-CLAIM holds"
