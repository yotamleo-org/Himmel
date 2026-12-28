#!/usr/bin/env bash
# evidence: The himmel-guard plugin suite refuses a hooks.json that reaches into the project folder a second time, beyond the one dedupe check.
# verify: fix
# mutate: marketplace/plugins/himmel-guard/test-himmel-guard.sh::if only_dedupe "$GUARD/hooks/hooks.json"
# not-shown: the install rows of the suite, which need the claude CLI (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
w="$(mktemp -d "${TMPDIR:?}/ev-10339.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
cp -R "$root/scripts" "$root/marketplace" "$w/" || { echo "setup: copy failed"; exit 2; }
hooks="$w/marketplace/plugins/himmel-guard/hooks/hooks.json"
jq '.hooks.PreToolUse[1].hooks[0].command += "; cat \"${CLAUDE_PROJECT_DIR}/x\""' "$hooks" > "$w/second.json" || { echo "setup: jq failed"; exit 2; }
cp "$w/second.json" "$hooks" || { echo "setup: copy failed"; exit 2; }

out="$(bash "$w/marketplace/plugins/himmel-guard/test-himmel-guard.sh" 2>&1)"; rc=$?
echo "suite exit $rc"
printf '%s\n' "$out" | grep -E 'CLAUDE_PROJECT_DIR|project script reach'
printf '%s\n' "$out" | grep -q '^FAIL: hooks.json reaches into CLAUDE_PROJECT_DIR beyond the dedupe check' || fail "the suite accepts a second reach into the project folder"
[ "$rc" -ne 0 ] || fail "the suite ended green on a second reach"
echo "EVIDENCE-CLAIM holds"
