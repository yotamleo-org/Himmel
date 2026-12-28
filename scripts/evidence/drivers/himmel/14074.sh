#!/usr/bin/env bash
# evidence: the session report counts both files across a broken line, status refuses report options, and a missing vault argument stops the sweep
# verify: fix
# mutate: scripts/insights/session-analyzer.sh::fromjson? | objects |
# not-shown: Jira, the command wrapper and VM provisioning need separate fixtures or installed dependencies (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
. scripts/lib/prim.sh || fail "no scratch helper"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME" "$w/projects/demo" || fail "cannot prepare fixture"

printf '%s\n' '{"type":"system","timestamp":"2026-03-01T08:00:00Z"}' '{"type":' > "$w/projects/demo/a.jsonl" || fail "cannot write the broken transcript"
printf '%s\n' '{"type":"system","timestamp":"2026-04-02T08:00:00Z"}' > "$w/projects/demo/b.jsonl" || fail "cannot write the later transcript"
bash scripts/insights/session-analyzer.sh --projects-dir "$w/projects" > "$w/report" || fail "report failed"
grep -Fx 'Sessions analyzed: 2' "$w/report" || fail "missing session after the broken line"
grep -qF '2026-04' "$w/report" || fail "the second month is missing"

for flag in --deep --guard --no-network; do
    rc=0
    node scripts/himmelctl/bin.js status "$flag" > "$w/status" 2>&1 || rc=$?
    [ "$rc" = 2 ] || fail "status $flag exited $rc"
    grep -F -- "$flag is not valid with 'status'" "$w/status" || fail "wrong status error for $flag"
done

. scripts/lib/timeout-bin.sh || exit 2
[ -n "$_TIMEOUT_BIN" ] || { echo "setup: a timeout command is required" >&2; exit 2; }
rc=0
"$_TIMEOUT_BIN" 5 bash scripts/luna-upgrade-all.sh --vault > "$w/sweep" 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "missing vault value exited $rc"
grep -Fx 'luna-upgrade-all: --vault needs a value' "$w/sweep" || fail "wrong error for missing vault value"
echo "EVIDENCE-CLAIM holds"
