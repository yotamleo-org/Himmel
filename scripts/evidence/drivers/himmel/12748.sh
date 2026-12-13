#!/usr/bin/env bash
# evidence: one clear-review-marker run names all three missing same-head prerequisites, exits 14 and leaves the ledger unchanged
# not-shown: the exit 15 blocker path, a live pull request, check-ci or a real pushed remote
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE ARMAUTOMERGE CR_MERGE_GATE_OK CR_REQUIRE_CROSS_MODEL HIMMEL_REPO
src="$PWD"
[ -f "$src/scripts/cr/clear-review-marker.sh" ] || fail "clear-review-marker.sh missing from the checkout"

w="$(mktemp -d "${TMPDIR:?}/ev-12748.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, under its own TMPDIR
trap 'rm -rf "$w"' EXIT
r="$w/repo"
mkdir -p "$w/home" "$r/scripts" "$r/bin" || fail "fixture folders"
export HOME="$w/home" HIMMEL_POLICY_FOLLOWS_HOME=1 MERGE_BLOCK_ALERT_CMD=true

git init -q -b main "$r" || fail "git init"
g() { git -C "$r" "$@"; }
g config user.name t || fail "git identity"
g config user.email t@t.t || fail "git identity"
echo hi > "$r/f.txt"
g add f.txt || fail "base commit"
g commit -qm base || fail "base commit"
g checkout -qb feat/x || fail "branch"
echo more >> "$r/f.txt"
g commit -qam work || fail "work commit"
first="$(g rev-parse --short=8 HEAD)" || fail "first head"

cp -R "$src/scripts/cr" "$src/scripts/lib" "$src/scripts/lint" "$r/scripts/" || fail "copy of the scripts under test"
g init -q --bare .git/test-origin.git || fail "fixture remote"
g remote add origin .git/test-origin.git || fail "fixture remote"

mkdir -p "$r/src" || fail "source folder"
printf '# keep the lock order stable\necho hi\n' > "$r/src/a.sh"
printf 'echo a\n' > "$r/a.sh"
printf 'echo b\n' > "$r/b.sh"
printf 'echo c\n' > "$r/c.sh"
g add src/a.sh a.sh b.sh c.sh || fail "tip commit"
g commit -qm sites || fail "tip commit"
g push -q -u origin feat/x 2>/dev/null || fail "tip push"
tip="$(g rev-parse --verify HEAD)" || fail "tip"
base="$(g rev-parse --verify main)" || fail "base"

printf '#!/usr/bin/env bash\nexit 0\n' > "$r/scripts/check-ci.sh"
# shellcheck disable=SC2016  # the stub expands these when it runs
printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" = "--head" ] && exit 0; done\nexit 1\n' > "$r/bin/gh"
chmod +x "$r/scripts/check-ci.sh" "$r/bin/gh" || fail "stubs"

mkdir -p "$r/.git/cr-pending/feat" "$r/.git/cr-class-sweeps/feat" || fail "marker folders"
printf '2026-12-01T10:00:00+00:00 | %s | full | origin | refs/heads/feat/x | .git/test-origin.git | %s\n' "$tip" "$base" > "$r/.git/cr-pending/feat/x"
: > "$r/.git/cr-class-sweeps/feat/x"

ledger="$r/.git/cr-critic-scores.jsonl"
{
    printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1-agreed","severity":"imp","file":"a.sh","line":1,"verdict":"agreed","fingerprint":"fp-r1"}\n' "$first"
    printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"tip-1","severity":"sug","file":"","line":0,"verdict":""}\n' "$tip"
    printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$tip"
} > "$ledger"
before="$(git hash-object --no-filters "$ledger")" || fail "ledger hash"

echo "missing at the tip: the variant sweep, a finding verdict and the comment review"
out="$(cd "$r" && HIMMEL_REPO="$r" PATH="$r/bin:$PATH" bash "$r/scripts/cr/clear-review-marker.sh" 2>&1)"
rc=$?
reasons="$(printf '%s\n' "$out" | grep -o 'REFUSED reason=[a-z-]*')"
echo "exit: $rc"
printf '%s\n' "$reasons" | sed 's/$/;/'
after="$(git hash-object --no-filters "$ledger")" || fail "ledger hash after the run"

[ -f "$r/.git/cr-pending/feat/x" ] || fail "the marker was cleared"
[ "$before" = "$after" ] || fail "the refused run changed the ledger"
echo "ledger: unchanged"
[ "$rc" -eq 14 ] || fail "exit $rc, not 14"
for want in missing-variant-sweep unadjudicated-findings missing-comment-review; do
    printf '%s\n' "$reasons" | grep -qx "REFUSED reason=$want" || fail "the run did not report $want"
done
n="$(printf '%s\n' "$reasons" | grep -c .)"
[ "$n" -eq 3 ] || fail "$n refusal lines, not 3"
echo "EVIDENCE-CLAIM holds: all three gaps reported in one run"
exit 0
