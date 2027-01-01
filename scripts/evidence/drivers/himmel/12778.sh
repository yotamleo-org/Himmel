#!/usr/bin/env bash
# evidence: with the reviewer gate reading the ledger inside check-ci, a red CI on a clean merge-forward tip refuses with exit 16 and leaves the review ledger byte for byte unchanged, and the green rerun writes the carry row
# not-shown: the CR-first label release, the lock and race refusals, a real check-ci, pull request or remote
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE ARMAUTOMERGE CR_MERGE_GATE_OK CR_REQUIRE_CROSS_MODEL HIMMEL_REPO CR_PROFILE CRITICS_JSON
src="$PWD"
[ -f "$src/scripts/cr/clear-review-marker.sh" ] || fail "clear-review-marker.sh missing from the checkout"

w="$(mktemp -d "${TMPDIR:?}/ev-12778.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, under its own TMPDIR
trap 'rm -rf "$w"' EXIT
r="$w/repo"
mkdir -p "$w/home" "$r/scripts" "$r/bin" || fail "fixture folders"
export HOME="$w/home" HIMMEL_POLICY_FOLLOWS_HOME=1 MERGE_BLOCK_ALERT_CMD=true

git init -q -b main "$r" || fail "git init"
g() { git -C "$r" "$@"; }
g config user.name t || fail "git identity"
g config user.email t@fixture || fail "git identity"
printf 'l1\nl2\nl3\nl4\nl5\n' > "$r/c.txt"
g add c.txt || fail "base commit"
g commit -qm base || fail "base commit"
g checkout -qb feat/x || fail "branch"
sed 's/^l2$/L2/' "$r/c.txt" > "$w/c.new" || fail "branch edit"
cp "$w/c.new" "$r/c.txt" || fail "branch edit"
g commit -qam work || fail "work commit"
reviewed="$(g rev-parse --verify HEAD)" || fail "reviewed head"
g checkout -q main || fail "main"
sed 's/^l4$/L4/' "$r/c.txt" > "$w/c.new" || fail "main edit"
cp "$w/c.new" "$r/c.txt" || fail "main edit"
g commit -qam upstream || fail "main commit"
base="$(g rev-parse --verify HEAD)" || fail "base"
g update-ref refs/remotes/origin/main "$base" || fail "origin/main"
g checkout -q feat/x || fail "branch"
g merge -q --no-ff --no-edit main >/dev/null 2>&1 || fail "merge-forward"
tip="$(g rev-parse --verify HEAD)" || fail "tip"

cp -R "$src/scripts/cr" "$src/scripts/lib" "$src/scripts/lint" "$r/scripts/" || fail "copy of the scripts under test"
mkdir -p "$r/scripts/handover" || fail "copy of the shared folder"; find "$src/scripts/handover" -maxdepth 1 -type f ! -name 'test-*' -exec cp {} "$r/scripts/handover/" \;
g init -q --bare .git/test-origin.git || fail "fixture remote"
g remote add origin .git/test-origin.git || fail "fixture remote"
g push -q -u origin feat/x 2>/dev/null || fail "tip push"

printf '{"panel":[{"slug":"codex","model":"m","provider":"openai-codex","mode":"hard","required":true}]}\n' > "$w/critics.json" || fail "critics config"
export CRITICS_BASE_JSON="$w/critics.json" CRITICS_LOCAL_JSON="$w/no-overlay.json"

cat > "$r/scripts/check-ci.sh" <<EOF
#!/usr/bin/env bash
. "$r/scripts/lib/review-merge-gate.sh" || exit 2
if cr_reviewer_gate 7 "$tip" o/r; then echo pass > "$w/gate"; else echo hold > "$w/gate"; exit 1; fi
exit "\$(cat "$w/ci")"
EOF
cat > "$r/bin/gh" <<EOF
#!/usr/bin/env bash
case "\$*" in
    *"--json headRefName"*) echo '{"headRefName":"feat/x","baseRefOid":"$base"}'; exit 0 ;;
    *"pr list"*"--head"*) echo "7 $tip"; exit 0 ;;
esac
exit 1
EOF
chmod +x "$r/scripts/check-ci.sh" "$r/bin/gh" || fail "stubs"

mkdir -p "$r/.git/cr-pending/feat" "$r/.git/cr-review-rounds/feat" || fail "marker folders"
printf '2026-12-01T10:00:00+00:00 | %s | full | origin | refs/heads/feat/x | .git/test-origin.git | %s\n' "$tip" "$base" > "$r/.git/cr-pending/feat/x"
printf '%s\n' "$reviewed" > "$r/.git/cr-review-rounds/feat/x.head"

ledger="$r/.git/cr-critic-scores.jsonl"
printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$reviewed" > "$ledger"
ledger_sha() { sha256sum < "$ledger" | cut -d' ' -f1; }
clear_marker() { (cd "$r" && HIMMEL_REPO="$r" PATH="$r/bin:$PATH" bash "$r/scripts/cr/clear-review-marker.sh" 2>&1); }
before="$(ledger_sha)"
[ -n "$before" ] || fail "ledger hash"

echo "a clean merge-forward tip with no rows of its own, and the pull request's CI is red"
echo 1 > "$w/ci"
out="$(clear_marker)"
rc=$?
after="$(ledger_sha)"
gate="$(cat "$w/gate" 2>/dev/null)"
echo "reviewer gate: ${gate:-not run}"
echo "exit: $rc"
printf '%s\n' "$out" | grep -o 'REFUSED reason=[a-z-]*'
echo "ledger sha256 before: $before"
echo "ledger sha256 after:  $after"

[ "$gate" = pass ] || fail "the reviewer gate did not pass the merge-forward tip: $out"
[ "$rc" -eq 16 ] || fail "exit $rc, not 16"
[ -f "$r/.git/cr-pending/feat/x" ] || fail "the marker was cleared"
[ "$before" = "$after" ] || fail "the refused run changed the ledger"

echo "the same ledger once CI is green"
echo 0 > "$w/ci"
out="$(clear_marker)"
rc=$?
echo "exit: $rc"
[ "$rc" -eq 0 ] || fail "the green run exited $rc: $out"
grep -qF "trivial-descendant of reviewed head $reviewed" "$ledger" || fail "the green run wrote no carry row"
[ ! -e "$r/.git/cr-pending/feat/x" ] || fail "the green run left the marker"
echo "carry row written, marker cleared"
echo "EVIDENCE-CLAIM holds"
exit 0
