#!/usr/bin/env bash
# evidence: With CR_IMPL_FAMILY_SINCE unset, the merge gate and the review gate hold a change whose signed writer record says GPT when only Codex reviewed it, and pass it once Claude also reviewed (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/lib/model-family.cjs::else if (row.kind_of === "model" && row.family !== "unknown") writers.add(row.family);
# not-shown: a real pull request, a real critic run, and the accepted Claude floor, which the gate suites cover (https://github.com/yotamleo-org/Himmel)
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR CR_LEDGER CR_IMPL_FAMILY_SINCE CR_MERGE_GATE_OK CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK CRITICS_JSON CR_PROFILE HIMMEL_REPO

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
checkout="$PWD"
. "$checkout/scripts/lib/prim.sh" || fail "no prim.sh"
work="$(tmpdir)" || fail "no work directory"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME/.config/himmel" "$work/bin" || fail "no fixture home"
printf '%064d\n' 1 > "$HOME/.config/himmel/go-hmac.key"
printf '{"panel":[{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","mode":"hard","required":true}]}\n' > "$work/critics.json"
export CRITICS_BASE_JSON="$work/critics.json" CRITICS_LOCAL_JSON="$work/no-overlay.json"
printf '#!/bin/sh\nprintf %s\n' "'{\"headRefName\":\"feat/x\"}'" > "$work/bin/gh"
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"

export GIT_AUTHOR_DATE='2026-01-01T00:00:00Z' GIT_COMMITTER_DATE='2026-01-01T00:00:00Z'
say() { printf '%s gate rc=%s\n' "$1" "$2"; grep -F "writer family '" <<< "$3" | head -n 1 | sed 's/[0-9]\{4\}-[0-9][0-9]-[0-9][0-9]T[0-9:]*Z/TIME/g'; }
g() { git -C "$work/repo" -c user.name=fixture -c user.email=fixture -c core.hooksPath=/dev/null "$@" >/dev/null 2>&1; }
git init -q -b main "$work/repo" || fail "git init"
g commit --allow-empty -m base || fail "base commit"
git init -q --bare "$work/origin.git" || fail "bare init"
g remote add origin "$work/origin.git" || fail "remote"
g push -u origin main || fail "push"
g remote set-head origin main
g checkout -b feat/x || fail "branch"
echo change > "$work/repo/f.txt"
g add f.txt || fail "add"
g commit -m change || fail "change commit"
head="$(git -C "$work/repo" rev-parse HEAD)"
ledger="$work/repo/.git/cr-critic-scores.jsonl"

(cd "$work/repo" && CR_LEDGER="$ledger" bash "$checkout/scripts/cr/ledger-append.sh" lineage --branch feat/x --kind-of model \
    --family openai --model gpt-6.2-sol --source t3:fixture --actor launcher >/dev/null 2>&1) || fail "the signed writer row did not append"
row() { (cd "$work/repo" && CR_LEDGER="$ledger" bash "$checkout/scripts/cr/ledger-append.sh" avail --branch feat/x --head "$head" --model "$1" --status ok --responding-model "$2" >/dev/null 2>&1) || fail "the reading row did not append"; }

merge_gate() {
    (cd "$work/repo" && . "$checkout/scripts/lib/review-merge-gate.sh" && cr_reviewer_gate 42 "$head" o/r) 2>&1
}
review_gate() {
    (cd "$work/repo" && bash "$checkout/scripts/cr/clear-review-marker.sh" --pre-push) 2>&1
}

row codex gpt-6.2-sol
echo "1. signed writer gpt-6.2-sol, only codex reviewed"
out="$(merge_gate)"; rc=$?
say merge "$rc" "$out"
[ "$rc" -eq 1 ] || fail "the merge gate lets a GPT change pass on a Codex review"
grep -q "writer family 'openai'" <<< "$out" || fail "the merge gate holds for another reason"
out="$(review_gate)"; rc=$?
say review "$rc" "$out"
[ "$rc" -ne 0 ] || fail "the review gate lets a GPT change pass on a Codex review"
grep -q "writer family 'openai'" <<< "$out" || fail "the review gate refuses for another reason"

row claude claude-opus-5-5
echo "2. the same with a Claude review"
out="$(merge_gate)"; rc=$?
say merge "$rc" "$out"
[ "$rc" -eq 0 ] || fail "the merge gate holds a GPT change that Claude reviewed"
out="$(review_gate)"; rc=$?
say review "$rc" "$out"
[ "$rc" -eq 0 ] || fail "the review gate refuses a GPT change that Claude reviewed"

echo "EVIDENCE-CLAIM holds"
exit 0
