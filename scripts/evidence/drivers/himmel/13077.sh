#!/usr/bin/env bash
# evidence: The gate-closure lint follows a JavaScript or Python child process and the code of an attached --eval= flag into scripts/telemetry/, so a gate script that reaches telemetry through one is refused, while a plain git child passes.
# verify: fix
# mutate: scripts/lint/check-state-db-writes.sh::self.javascript_children(rel, source, tokens, line)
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

echo "1. a JavaScript child process that runs a script naming telemetry"
root
put "$ck/go.sh" 'node lib/a.mjs'
put "$ck/lib/a.mjs" "const { spawnSync } = require('child_process'); spawnSync('bash', ['./child.sh']);"
put "$ck/lib/child.sh" 'cat scripts/telemetry/read.mjs'
refused "js spawnSync"

echo "2. a Python child process that runs a script naming telemetry"
root
put "$ck/go.sh" 'python3 -I lib/a.py'
put "$ck/lib/a.py" "import subprocess
subprocess.run(['bash', './child.sh'])"
put "$ck/lib/child.sh" 'cat scripts/telemetry/read.mjs'
refused "python subprocess.run"

echo "3. the code of an attached --eval= flag"
root
put "$ck/go.sh" "node --eval='require(\"./lib/c.js\")'"
put "$ck/lib/c.js" 'import { readStoreCoverage } from "../../../telemetry/read.mjs";'
refused "attached --eval="

echo "4. a child process that runs a clean script is not refused"
root
put "$ck/go.sh" 'node lib/a.mjs'
put "$ck/lib/a.mjs" "const { spawnSync } = require('child_process'); spawnSync('git', ['status']); spawnSync('bash', ['./ok.sh']);"
put "$ck/lib/ok.sh" 'echo ok'
lint
echo "clean child -> rc=$rc: $out"
[ "$rc" -eq 0 ] || fail "a clean child process is refused"

echo "EVIDENCE-CLAIM holds"
