#!/usr/bin/env bash
# evidence: The gate-closure lint follows a child script whose path a JavaScript or Python gate file computes, so a gate script that reaches telemetry through one is refused, while a computed clean child passes.
# verify: feature
# mutate: scripts/lint/check-state-db-writes.sh::self.add(value[1], rel)
# not-shown: the working-directory and import-form variants, covered by scripts/lint/test-check-state-db-writes.sh (https://github.com/yotamleo-org/Himmel)
# not-shown: the Linux bubblewrap run of the lint, pending a certified Linux station (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="${EVIDENCE_REPO:-$PWD}"
[ -f "$tree/scripts/lint/check-state-db-writes.sh" ] || fail "no lint at this ref"
n=0
ck=scripts/handover/chief-kit
trap 'rm -rf "${w:-}"' EXIT
w="$(mktemp -d "${TMPDIR:?}/ev.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib

root() {
    n=$((n + 1))
    r="$w/r$n"
    mkdir -p "$r/scripts/other" "$r/scripts/state" "$r/scripts/lib" "$r/$ck/lib" "$r/scripts/telemetry" || fail "no fixture root"
    for g in "$ck/ready-check.sh" "$ck/go.sh" scripts/lib/go-gate.sh scripts/handover/merge-on-green.sh; do
        mkdir -p "$r/$(dirname "$g")" || fail "no gate directory"
        echo 'echo gate' > "$r/$g" || fail "no gate file"
    done
    echo 'export const x = 1;' > "$r/scripts/telemetry/read.mjs"
}
put() { printf '%s\n' "$2" > "$r/$1" || fail "cannot write $1"; }
lint() { out="$(bash "$tree/scripts/lint/check-state-db-writes.sh" --root "$r" 2>&1)"; rc=$?; }
refused() {
    lint
    echo "$1 -> rc=$rc: $out"
    [ "$rc" -eq 1 ] || fail "$1 is not refused"
    grep -q 'TELEMETRY-GATE-ISOLATION' <<< "$out" || fail "$1 is not named"
}

echo "1. a JavaScript child path built with path.join(__dirname, ...)"
root
put "$ck/go.sh" 'node lib/a.mjs'
put "$ck/lib/a.mjs" "const path = require('path'); const { spawnSync } = require('child_process'); spawnSync('bash', [path.join(__dirname, 'child.sh')]);"
put "$ck/lib/child.sh" 'cat scripts/telemetry/read.mjs'
refused "js computed child"

echo "2. a Python child path built from Path(__file__)"
root
put "$ck/go.sh" 'python3 -I lib/a.py'
put "$ck/lib/a.py" "import subprocess
from pathlib import Path
HERE = Path(__file__).resolve().parent
subprocess.run(['bash', str(HERE / 'child.sh')])"
put "$ck/lib/child.sh" 'cat scripts/telemetry/read.mjs'
refused "python computed child"

echo "3. a computed child that runs a clean script is not refused"
root
put "$ck/go.sh" 'node lib/a.mjs'
put "$ck/lib/a.mjs" "const path = require('path'); const { spawnSync } = require('child_process'); spawnSync('bash', [path.join(__dirname, 'ok.sh')]);"
put "$ck/lib/ok.sh" 'echo ok'
lint
echo "clean computed child -> rc=$rc: $out"
[ "$rc" -eq 0 ] || fail "a clean computed child is refused"

echo "EVIDENCE-CLAIM holds"
