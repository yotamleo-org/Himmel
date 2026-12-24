#!/usr/bin/env bash
# evidence: an unlanded-work scan that runs out of its time budget says how far it got, and the doctor warns instead of calling it healthy
# verify: fix
# mutate: scripts/unlanded-work.sh::    if over_budget; then partial=1; break; fi
# not-shown: a real slow repository or GitHub (the budget is set to 0 here, see https://git-scm.com/docs/git-for-each-ref for the listing), the --health scan and the budget the doctor sets in a full run (the suites cover both)
set -uo pipefail

[ -f scripts/unlanded-work.sh ] || { echo "setup: no script"; exit 2; }
t="$(mktemp -d -t ev-12153.XXXXXX)" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/home" "$t/claude"
setup() { echo "setup: no scratch repo"; exit 2; }
g() { git -C "$t/repo" -c user.email=fixture -c user.name=fixture "$@"; }
git init -q "$t/repo" || setup
g commit -q --allow-empty -m init || setup
g update-ref refs/remotes/origin/main HEAD || setup
g checkout -q -b feat/one || setup
g commit -q --allow-empty -m work || setup

out="$(HOME="$t/home" CLAUDE_DIR="$t/claude" UNLANDED_BUDGET_SECS=0 DOCTOR_UNLANDED_DIR="$t/repo" GH_CMD="$t/no-gh" bash scripts/himmel-doctor.sh --root "$PWD" --only C23 --no-color 2>&1)"
printf '%s\n' "$out"

if grep 'WARN C23-unlanded: .*not judged healthy: looked at 0 of 1 ' <<< "$out" >/dev/null; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: a scan past its budget did not say how far it got"
exit 1
