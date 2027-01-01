#!/usr/bin/env bash
# scripts/t3/test-impl-family-sweep.sh - fixture suite for impl-family-sweep.sh.
# Promise: an unsettled T3 thread's worktree branch gets its author-model lineage row in its own ledger, and a chief override, a settled thread, a default branch or a stale path never gets one.
# Every row runs in temp repos under $TMPDIR with a fixture HOME (signing key) and a stubbed T3_SEND_BIN: no real ledger, key or T3 server.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SWEEP="$HERE/impl-family-sweep.sh"
WRITER="$HERE/../handover/set-impl-family.sh"
# shellcheck source=../lib/himmel-tmp.sh
. "$HERE/../lib/himmel-tmp.sh" || exit 1
T="$(himmel_tmp_mkdir implfam-test)" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got: [$2] want: [$3])"; fi; }

mkdir -p "$T/home/.config/himmel" "$T/userdata" "$T/proc/sys/kernel/random"
printf '%064d\n' 1 > "$T/home/.config/himmel/go-hmac.key"
echo boot-1 > "$T/proc/sys/kernel/random/boot_id"
cat > "$T/t3" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "thread list") cat "$STUB_LIST" ;;
  "thread show") cat "$STUB_DIR/show-$3.json" ;;
esac
STUB
chmod +x "$T/t3"
export T3_SEND_BIN="$T/t3" T3_SEND_PROJECT="$T" STUB_LIST="$T/list.json" STUB_DIR="$T" T3_USERDATA="$T/userdata" T3_PROC="$T/proc"

mkrepo() {
    git -c init.defaultBranch=main init -q "$1"
    git -C "$1" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m base
}
mkrepo "$T/repoA"; mkrepo "$T/repoB"
wt() { git -C "$1" worktree add -q -b "$2" "$3"; }
for n in 1 2 3 4 7 8; do wt "$T/repoA" "feat/t$n" "$T/wtA$n"; done
wt "$T/repoA" feat/same "$T/wtAsame"
wt "$T/repoB" feat/same "$T/wtBsame"
wt "$T/repoA" feat/gone "$T/wtAgone"

THREADS=()
thread() {
    local settled="${4:-false}" wtp=null
    [ "$3" = - ] || wtp="\"$3\""
    THREADS+=("{\"threadId\":\"$1\",\"title\":\"x\",\"status\":\"idle\",\"settled\":$settled,\"blockedOnThreadWait\":false,\"model\":\"$2\",\"createdAt\":\"2026-12-01T00:00:00.000Z\",\"updatedAt\":\"2026-12-01T00:00:00.000Z\"}")
    echo "{\"thread\":{\"threadId\":\"$1\",\"worktreePath\":$wtp},\"messages\":[]}" > "$T/show-$1.json"
}
publish() { local IFS=,; echo "[${THREADS[*]}]" > "$T/list.json"; THREADS=(); }
sweep() { OUT="$(HOME="$T/home" bash "$SWEEP" 2>"$T/err")"; RC=$?; }
rows() { { jq -r 'select(.kind == "lineage") | "\(.branch) \(.family) \(.model) \(.actor) \(.source)"' "$1/.git/cr-critic-scores.jsonl" 2>/dev/null || true; }; }

thread t1 gemini-4-neon "$T/wtA1"; publish; sweep
check "T1 a gemini-4-neon thread: exit 0" "$RC" "0"
check "T1 ... prints nothing" "$OUT" ""
check "T1 ... stamps its worktree's branch in that worktree's ledger" "$(rows "$T/repoA" | grep -F feat/t1)" "feat/t1 google gemini-4-neon sweep t3:t1"
sweep
check "T1 a second pass with the same model appends nothing" "$(rows "$T/repoA" | grep -cF feat/t1)" "1"

thread t2 auto "$T/wtA2"; publish; sweep
check "T2 an auto thread prints UNSTAMPABLE" "$OUT" "UNSTAMPABLE t2 auto"
check "T2 ... and appends an unknown row" "$(rows "$T/repoA" | grep -F feat/t2)" "feat/t2 unknown auto sweep t3:t2"

thread t3 claude-opus-5-5 "$T/wtA3"; publish; sweep
thread t3 gpt-6.2-sol "$T/wtA3"; publish; sweep
check "T3 a pass after a model switch appends one more row" "$(rows "$T/repoA" | grep -cF feat/t3)" "2"
check "T3 ... the newest is the new model" "$(rows "$T/repoA" | grep -F feat/t3 | tail -n 1)" "feat/t3 openai gpt-6.2-sol sweep t3:t3"

thread t4 claude-opus-5-5 "$T/wtA4" true; publish; sweep
check "T4 a settled thread is skipped" "$(rows "$T/repoA" | grep -cF feat/t4)" "0"
check "T4 ... and prints nothing" "$OUT" ""

thread t5a claude-opus-5-5 "$T/wtAsame"; thread t5b gemini-4-neon "$T/wtBsame"; publish; sweep
check "T5 repo A's same-named branch holds only its own row" "$(rows "$T/repoA" | grep -F feat/same)" "feat/same anthropic claude-opus-5-5 sweep t3:t5a"
check "T5 repo B's same-named branch holds only its own row" "$(rows "$T/repoB" | grep -F feat/same)" "feat/same google gemini-4-neon sweep t3:t5b"

thread t6a claude-opus-5-5 "$T/repoA"; publish; sweep
check "T6 a default-branch worktree appends nothing" "$(rows "$T/repoA" | grep -c '^main ')" "0"
check "T6 ... and prints nothing" "$OUT" ""
thread t6b claude-opus-5-5 "$T/wtAgone"; publish
rm -rf "$T/wtAgone"
sweep
check "T6 a pruned path prints STALE-WORKTREE" "$OUT" "STALE-WORKTREE t6b $T/wtAgone"

HOME="$T/home" bash "$WRITER" --model gpt-6.2-sol --source t3:t7 --actor chief --worktree "$T/wtA7"
thread t7 claude-opus-5-5 "$T/wtA7"; publish; sweep; sweep
check "T7 after an actor-chief row for t3:t7, passes append nothing" "$(rows "$T/repoA" | grep -F feat/t7)" "feat/t7 openai gpt-6.2-sol chief t3:t7"
check "T7 ... and print nothing" "$OUT" ""

mv "$T/home/.config/himmel/go-hmac.key" "$T/key.off"
thread t8 claude-opus-5-5 "$T/wtA8"; publish; sweep
check "T8 a pass with no signing key prints STAMP-FAILED with the exit code" "$OUT" "STAMP-FAILED t8 14"
mv "$T/key.off" "$T/home/.config/himmel/go-hmac.key"

mkrepo "$T/repoC"; wt "$T/repoC" feat/t9 "$T/wtC9"
mkdir "$T/repoC/.git/cr-critic-scores.jsonl"
thread t9 claude-opus-5-5 "$T/wtC9"; publish; sweep
check "T9 a lineage ledger that cannot be read prints STAMP-FAILED and stamps nothing" "$OUT" "STAMP-FAILED t9 13"
if [ -d "$T/repoC/.git/cr-critic-scores.jsonl" ] && [ -z "$(ls -A "$T/repoC/.git/cr-critic-scores.jsonl")" ]; then ok "T9 ... the unreadable ledger is untouched"; else bad "T9 ... the unreadable ledger is untouched"; fi

T3_SEND_BIN="$T/missing" sweep
check "a thread list that cannot be read exits 2" "$RC" "2"

OLD_WRITER="$HERE/../cr/set-impl-family.sh"
wt "$T/repoA" feat/old "$T/wtAold"
OUT="$(HOME="$T/home" bash "$OLD_WRITER" --model claude-opus-5-5 --source t3:old --actor sweep --worktree "$T/wtAold" 2>&1)"; RC=$?
check "the old place of the writer stamps the branch" "$RC|$OUT|$(rows "$T/repoA" | grep -F feat/old)" "0||feat/old anthropic claude-opus-5-5 sweep t3:old"
check "the old place of the writer refuses an unknown option" "$(bash "$OLD_WRITER" --bogus x 2>&1; echo "rc=$?")" $'set-impl-family: unknown option --bogus\nrc=2'

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
