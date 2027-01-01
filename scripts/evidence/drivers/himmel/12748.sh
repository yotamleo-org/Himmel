#!/usr/bin/env bash
# evidence: with an earlier-round finding due for promotion, a red CI refuses with exit 16 and leaves the review ledger byte for byte unchanged
# not-shown: a merge-forward tip (its rows are still written before check-ci), the lock and race refusals, a real check-ci, pull request or remote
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
g config user.email t@fixture || fail "git identity"
echo hi > "$r/f.txt"
g add f.txt || fail "base commit"
g commit -qm base || fail "base commit"
g checkout -qb feat/x || fail "branch"
echo more >> "$r/f.txt"
g commit -qam work || fail "work commit"
first="$(g rev-parse --short=8 HEAD)" || fail "first head"

cp -R "$src/scripts/cr" "$src/scripts/lib" "$src/scripts/lint" "$r/scripts/" || fail "copy of the scripts under test"
mkdir -p "$r/scripts/handover" || fail "copy of the shared folder"; find "$src/scripts/handover" -maxdepth 1 -type f ! -name 'test-*' -exec cp {} "$r/scripts/handover/" \;
g init -q --bare .git/test-origin.git || fail "fixture remote"
g remote add origin .git/test-origin.git || fail "fixture remote"

printf 'echo a\n' > "$r/a.sh"
g add a.sh || fail "tip commit"
g commit -qm fix || fail "tip commit"
g push -q -u origin feat/x 2>/dev/null || fail "tip push"
tip="$(g rev-parse --verify HEAD)" || fail "tip"
base="$(g rev-parse --verify main)" || fail "base"

printf '#!/usr/bin/env bash\necho "check-ci: a required check is red" >&2\nexit 1\n' > "$r/scripts/check-ci.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" = "--head" ] && { echo "7 %s"; exit 0; }; done\nexit 1\n' "$tip" > "$r/bin/gh"
chmod +x "$r/scripts/check-ci.sh" "$r/bin/gh" || fail "stubs"

mkdir -p "$r/.git/cr-pending/feat" "$r/.git/cr-class-sweeps/feat" || fail "marker folders"
printf '2026-12-01T10:00:00+00:00 | %s | full | origin | refs/heads/feat/x | .git/test-origin.git | %s\n' "$tip" "$base" > "$r/.git/cr-pending/feat/x"
printf 'SWEEP [r1-agreed@%s] class=unquoted path :: sites=a.sh:1, f.txt:1\n' "$first" > "$r/.git/cr-class-sweeps/feat/x"

ledger="$r/.git/cr-critic-scores.jsonl"
{
    printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1-agreed","severity":"imp","file":"a.sh","line":1,"verdict":"agreed","fingerprint":"fp-r1"}\n' "$first"
    printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$tip"
} > "$ledger"
ledger_sha() { sha256sum < "$ledger" | cut -d' ' -f1; }
clear_marker() { (cd "$r" && HIMMEL_REPO="$r" PATH="$r/bin:$PATH" bash "$r/scripts/cr/clear-review-marker.sh" 2>&1); }
before="$(ledger_sha)"
[ -n "$before" ] || fail "ledger hash"

echo "an earlier-round finding is due for promotion and the pull request's CI is red"
out="$(clear_marker)"
rc=$?
after="$(ledger_sha)"
echo "exit: $rc"
printf '%s\n' "$out" | grep -o 'REFUSED reason=[a-z-]*'
echo "ledger sha256 before: $before"
echo "ledger sha256 after:  $after"

[ "$rc" -eq 16 ] || fail "exit $rc, not 16"
[ -f "$r/.git/cr-pending/feat/x" ] || fail "the marker was cleared"
[ "$before" = "$after" ] || fail "the refused run changed the ledger"

echo "the same ledger once CI is green"
printf '#!/usr/bin/env bash\nexit 0\n' > "$r/scripts/check-ci.sh"
out="$(clear_marker)"
rc=$?
echo "exit: $rc"
[ "$rc" -eq 0 ] || fail "the green run exited $rc: $out"
grep -qF 'Promoted from agreed' "$ledger" || fail "the green run wrote no promotion" # read-sink-ok: the ledger this driver wrote in its own scratch directory
[ ! -e "$r/.git/cr-pending/feat/x" ] || fail "the green run left the marker"
echo "promotion written, marker cleared"
echo "EVIDENCE-CLAIM holds"
exit 0
