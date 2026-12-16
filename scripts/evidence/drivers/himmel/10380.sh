#!/usr/bin/env bash
# evidence: a launched judge may write its own successor brief (the qid with b appended) and no other new judge doc under the handover root.
# not-shown: a real headed judge session at 60 % context, and the preface text (covered by the suite rows in test-guard-judge-writes.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

hook="$PWD/scripts/hooks/guard-judge-writes.sh"
[ -f "$hook" ] || fail "the checkout has no guard-judge-writes.sh"
command -v jq >/dev/null 2>&1 || fail "jq is missing"

w="$(mktemp -d "${HOME:?}/ev-10380.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

root="$w/handovers"
mkdir -p "$root/u/himmel/verdicts/J1" "$w/home/.cache/himmel/verdicts/J1" || fail "fixture folders"
own="$root/u/himmel/PROJ-1-judge-J1-2026-10-06.md"

write_rc() {
    local payload rc
    payload="$(jq -nc --arg p "$1" '{tool_name:"Write", tool_input:{file_path:$p, content:"x"}}')"
    printf '%s' "$payload" | env HOME="$w/home" HANDOVER_DIR="$root" HIMMEL_CONSOLE_JUDGE=1 HIMMEL_CONSOLE_JUDGE_DOC="$own" HIMMEL_CONSOLE_JUDGE_QID=J1 bash "$hook" >/dev/null 2>&1
    rc=$?
    printf '%s' "$rc"
}

succ_rc="$(write_rc "$root/u/himmel/PROJ-1-judge-J1b-2026-10-06.md")"
other_rc="$(write_rc "$root/u/himmel/PROJ-1-judge-X-2026-10-06.md")"
twice_rc="$(write_rc "$root/u/himmel/PROJ-1-judge-J1bb-2026-10-06.md")"
nl_rc="$(write_rc "$root/u/himmel/PROJ-1-judge-J1b-2026-10-06.md"$'\n')"
echo "newline-suffixed successor write: rc=$nl_rc (2 = denied)"
echo "successor brief write: rc=$succ_rc (0 = allowed)"
echo "another judge doc write: rc=$other_rc (2 = denied)"
echo "second-generation brief write: rc=$twice_rc (2 = denied)"

bad=""
[ "$succ_rc" = 0 ] || bad="$bad [the judge's own successor brief is denied, rc=$succ_rc]"
[ "$other_rc" = 2 ] || bad="$bad [another judge doc is not denied, rc=$other_rc]"
[ "$nl_rc" = 2 ] || bad="$bad [a newline-suffixed successor is not denied, rc=$nl_rc]"
[ "$twice_rc" = 2 ] || bad="$bad [a second-generation brief is not denied, rc=$twice_rc]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
