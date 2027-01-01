#!/usr/bin/env bash
# The scratch repo of every real case: built, two commits, and nothing of the key or the results in it.
# Each case has a folder of its own and only reads the source repo, so four are built side by side.
# shellcheck disable=SC2034,SC2153,SC2154  # state and helpers are shared through the sourced lib
set -u
# shellcheck source=test_review_panel_lib.sh
. "$(cd "$(dirname "$0")" && pwd)/test_review_panel_lib.sh"

canary_all=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["canary"])' "$KEY_ALL")
mkdir -p "$TMP/iso" "$TMP/seen"
build() {
  local rid="$1" riso="$TMP/iso/$1" seen="$TMP/seen/$1" rc
  bash "$RUN" --case-repo "$rid" --out "$riso" --fixtures "$FIX_ALL" --key "$KEY_ALL" >/dev/null 2>&1; rc=$?
  echo "$rc" > "$seen.rc"
  echo "$(git -C "$riso" rev-list --count HEAD 2>/dev/null):$(git -C "$riso" ls-files -- scripts/eval/review-panel | wc -l | tr -d ' '):$(find "$riso/.git" -name 'cr-*' | wc -l | tr -d ' '):$(git -C "$riso" grep -c "$canary_all" | wc -l | tr -d ' ')" > "$seen.state"
  git -C "$riso" diff --name-only HEAD~1 HEAD | wc -l | tr -d ' ' > "$seen.files"
  rm -rf "$riso"  # 10,000 files each: gone before they have to reach the disk
}
n=0
for rp in "$FIX_ALL"/real-*.patch; do
  build "$(basename "$rp" .patch)" &
  n=$((n + 1))
  [ $((n % 4)) -ne 0 ] || wait
done
wait
for rp in "$FIX_ALL"/real-*.patch; do
  rid=$(basename "$rp" .patch); seen="$TMP/seen/$rid"
  eq "case-repo $rid: built" "$(cat "$seen.rc")" "0"
  eq "case-repo $rid: 2 commits, no key or results file, no review ledger, no canary" "$(cat "$seen.state")" "2:0:0:0"
  eq "case-repo $rid: the head commit is exactly the case diff" "$(cat "$seen.files")" "$(grep -c '^diff --git ' "$rp")"
done

echo
echo "test-review-panel-c: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
