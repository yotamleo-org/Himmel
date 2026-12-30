#!/usr/bin/env bash
# Promise: Check 19 accepts only suite evidence for the right head and run.
# shellcheck disable=SC2015,SC2034,SC2153,SC2154
KP=HIMMEL
set -uo pipefail
# shellcheck source=scripts/lib/portable-timeout.sh
. "$(cd "$(dirname "$0")" && pwd)/../../lib/portable-timeout.sh"

s17_setup() {
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

jira_db_bug_rows
S17_REAL="$HERE/../../cr/impacted-suites.sh"
S17R="$tmp/s17-repo"
S17_A=scripts/test-s17-a.sh
S17_B=scripts/test-s17-b.sh
S17_JS=scripts/lib/s17.test.mjs
git init -q --bare "$tmp/s17-origin.git"
git init -q "$S17R"
git -C "$S17R" config user.email t@example.com
git -C "$S17R" config user.name tester
mkdir -p "$S17R/scripts/lib"
printf 'v1\n' > "$S17R/scripts/lib/s17-lib.sh"
printf 'v1\n' > "$S17R/scripts/lib/s17-b-dep.sh"
printf 'v1\n' > "$S17R/scripts/lib/s17-dep.mjs"
printf '#!/usr/bin/env bash\n. scripts/lib/s17-lib.sh\n' > "$S17R/$S17_A"
printf '#!/usr/bin/env bash\n. scripts/lib/s17-lib.sh\n. scripts/lib/s17-b-dep.sh\n' > "$S17R/$S17_B"
printf "import './s17-dep.mjs';\n" > "$S17R/$S17_JS"
git -C "$S17R" add -A
git -C "$S17R" commit -q -m "chore: base"
git -C "$S17R" remote add origin "$tmp/s17-origin.git"
git -C "$S17R" push -q origin HEAD:refs/heads/main
S17_BASE=$(git -C "$S17R" rev-parse HEAD)
printf 'v2\n' > "$S17R/scripts/lib/s17-lib.sh"
git -C "$S17R" commit -q -am "feat(x): [$KP-1] change the lib"
S17_H1=$(git -C "$S17R" rev-parse HEAD)
git -C "$S17R" checkout -q "$S17_BASE"
printf 'v2\n' > "$S17R/scripts/lib/s17-dep.mjs"
git -C "$S17R" commit -q -am "build(deps): bump the dep"
S17_HJS=$(git -C "$S17R" rev-parse HEAD)
git -C "$S17R" checkout -q --orphan s17-orphan
git -C "$S17R" commit -q -m "chore: unrelated history"
S17_ORPHAN=$(git -C "$S17R" rev-parse HEAD)
git -C "$S17R" checkout -q "$S17_BASE"
printf 'v2\n' > "$S17R/scripts/lib/s17-lib.sh"
printf 'v3\n' > "$S17R/scripts/lib/s17-dep.mjs"
git -C "$S17R" commit -q -am "feat(x): [$KP-1] change the lib and the dep"
S17_HMIX=$(git -C "$S17R" rev-parse HEAD)
git -C "$S17R" checkout -q "$S17_H1"
s17_agg() {
    local c="$2"
    [ "$c" = null ] || c="\"$c\""
    printf '{"name":"%s","workflowName":"CI","status":"%s","conclusion":%s,"startedAt":"%s","completedAt":"%s","detailsUrl":"https://github.com/acme/repo/actions/runs/%s/job/9%s"}' \
        "${5:-shell-unit (ubuntu-latest)}" "$1" "$c" "$3" "$3" "$4" "$4"
}
S17_GREEN="[{\"name\":\"build\",\"status\":\"COMPLETED\",\"conclusion\":\"SUCCESS\"},$(s17_agg COMPLETED SUCCESS 2026-11-05T01:00:00Z 555)]"
s17_man() {
    local d="$1/shell-unit-manifest-ubuntu-latest-shard1"
    shift
    mkdir -p "$d"
    { printf 'head 1111111111111111111111111111111111111111\nmode impacted\nshard 1/1\n'; printf '%s\n' "$@"; } > "$d/manifest-shard1.txt"
}
S17_MAN_AB="$tmp/s17-man-ab"; s17_man "$S17_MAN_AB" "ran 0 $S17_A" "ran 0 $S17_B"
S17_MAN_ASKIPB="$tmp/s17-man-askipb"; s17_man "$S17_MAN_ASKIPB" "ran 0 $S17_A" "skip $S17_B"
S17_MAN_A="$tmp/s17-man-a"; s17_man "$S17_MAN_A" "ran 0 $S17_A"
S17_MAN_NEAR="$tmp/s17-man-near"; s17_man "$S17_MAN_NEAR" "ran 0 $S17_A" "ran 00 $S17_B" "ran 10 $S17_B" "ran 0 $S17_B.bak"
s17_row_json() {
    local lf=""
    [ -z "${S17_SUITES_BLOB:-}" ] || lf=$(printf ',"suites_blob":"%s","mb":"%s","lister":"%s"' "$S17_SUITES_BLOB" "${S17_MB:-}" "${S17_LISTER:-}")
    printf '{"kind":"impacted","ts":"2026-11-05T00:00:00Z","source":"pr-check","branch":"%s","head":"%s","pr":%s,"status":"ok","impacted_n":%s,"unverdicted_n":0,"skip_n":0,"rc":0,"local_pass":%s,"ruled_skip":%s%s}\n' \
        "${S17_ROW_BRANCH:-${STUB_PR_BRANCH:-feat/${kpl}-100-thing}}" "${S17_ROW_HEAD:-$SHA}" "${S17_ROW_PR:-77}" "${S17_IMPACTED_N:-2}" "${S17_LP:-[]}" "${S17_RS:-[]}" "$lf"
}
s17_list() {
    S17_SUITES_BLOB=$(git hash-object --no-filters -- "$1")
    mkdir -p "$S17R/.git/impacted-lists"
    cp "$1" "$S17R/.git/impacted-lists/$S17_SUITES_BLOB.txt"
    S17_IMPACTED_N=$(wc -l < "$1" | tr -d ' ')  # read-sink-ok: a test helper handed only this suite's own fixture lists
}
s17_at() {
    local keep_sha="$SHA" keep_repo="$REPO" keep_ledger="$LEDGER"
    SHA="$1"; REPO="$S17R"; LEDGER="$S17R/.git/cr-critic-scores.jsonl"
    seed_ledger_ok
    [ -z "${S17_ROWS_PRE:-}" ] || printf '%s\n' "$S17_ROWS_PRE" >> "$LEDGER"
    if [ -n "${S17_LP:-}${S17_RS:-}${S17_SUITES_BLOB:-}${S17_ROW_FORCE:-}" ]; then
        s17_row_json >> "$LEDGER"
    fi
    if [ -n "${S17_RUNBOOK_CMD:-}" ]; then
        s17_rb=$( cd "$S17R" && bash -c "$S17_RUNBOOK_CMD" 2>&1 ) || echo "s17_at: the runbook command failed: $s17_rb"
    fi
    : > "$GH_LOG"
    rc=0; out="$(STUB_IMPACTED_REAL="$S17_REAL" STUB_ROLLUP="${S17_ROLLUP-$S17_GREEN}" run)" || rc=$?
    SHA="$keep_sha"; REPO="$keep_repo"; LEDGER="$keep_ledger"
}
line17() { printf '%s\n' "$1" | grep -F '] 19. ' || true; }
s17_tier() {
    mkdir -p "$TP_ANCHOR/scripts/ci"
    printf '%s\t%s\ttest fixture\n' "$1" "$2" > "$TP_ANCHOR/scripts/ci/suite-tiers.tsv"
}
s17_clear() {
    rm -f "$TP_ANCHOR/scripts/ci/suite-tiers.tsv"; rm -rf "$S17R/.git/impacted-lists"
    unset S17_RUNBOOK_CMD S17_LP S17_RS S17_ROW_BRANCH S17_ROW_PR S17_ROLLUP STUB_MANIFEST_DIR STUB_DL_FAIL STUB_DL_SLEEP STUB_RUN_SLEEP STUB_RUN_HEAD_SHA STUB_RUN_CONC READY_CHECK_ITEM19_BOUND STUB_JS_MANIFEST_DIR STUB_JS_DL_FAIL STUB_JOBS STUB_JOBS_FAIL
    unset S17_IMPACTED_N S17_SUITES_BLOB S17_MB S17_LISTER S17_ROW_HEAD S17_ROW_FORCE S17_ROWS_PRE STUB_IMPACTED_SLEEP STUB_LISTER_ID STUB_LISTER_RC STUB_LISTER_LOG STUB_LISTER_SLEEP
    reset_stubs
}

S17_MD="$HERE/../../cr/pr-check-ref/33-step3-impacted.md"
S17_FENCE=$(awk '/^   ```bash$/ { f = 1; next } /^   ```/ { f = 0 } f && /--record/ { print; exit }' "$S17_MD")
S17_VERDICTS="$tmp/s17-verdicts.txt"
printf 'SUITE %s = PASS\nSUITE %s = PASS\n' "$S17_A" "$S17_B" > "$S17_VERDICTS"
S17_RUN_CMD=$(printf '%s' "$S17_FENCE" | sed -e "s#<himmel_dir>#$HERE/../../..#" -e "s#<base>#$S17_BASE#" -e "s#<head>#$S17_H1#g" -e "s#<scratch-path>#$S17_VERDICTS#" -e "s#<headRefName>#feat/${kpl}-100-thing#")
# shellcheck source=scripts/lib/timeout-bin.sh
. "$HERE/../../lib/timeout-bin.sh"
}

if [ "${BASH_SOURCE[0]}" != "$0" ]; then
    s17_setup
    return 0
fi

check_carry() (
s17_setup
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
s17_at "$S17_H1"
check "19 T6 every suite ran 0 in CI: exit 0" "$rc" "0"
contains "19 T6: PASS with the CI count and run" "$out" "[PASS] 19. suite evidence: 2 impacted, 2 from CI run 555, 0 local"
contains "19 T21: check 9 has no plugin files" "$out" "[PASS] 9. no plugin files touched"
contains "19 T6: the manifests of the head's run are downloaded" "$(gh_log)" "run download 555"
notcontains "19 T6: never lists runs" "$(gh_log)" "run list"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
S17_EXPIRED_SHARD=shell-unit-manifest-ubuntu-latest-shard0
mkdir -p "$S17_MAN_AB/$S17_EXPIRED_SHARD"
STUB_EXPIRED_ARTIFACT="$S17_EXPIRED_SHARD" s17_at "$S17_H1"
contains "19 expired shard adds no requirement while a current shard proves both suites" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 2 from CI run 555, 0 local"
notcontains "19 expired shard is never downloaded" "$(gh_log)" "-n $S17_EXPIRED_SHARD"
rmdir "$S17_MAN_AB/$S17_EXPIRED_SHARD"

s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; READY_CHECK_ITEM19_BOUND=08
s17_at "$S17_H1"
contains "19 a zero-padded bound is decimal: PASS" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 2 from CI run 555, 0 local"

s17_clear; STUB_MANIFEST_DIR="$S17_MAN_ASKIPB"
s17_at "$S17_H1"
check "19 T7 CI skipped a suite: exit 0" "$rc" "0"
contains "19 T7: the CI-skipped suite is named as tier-skipped" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 1 from CI run 555, 0 local, 1 tier-skipped: $S17_B (CI skip)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; s17_tier "$S17_B" daily
s17_at "$S17_H1"
check "19 T7b daily-tier suite with no CI row: exit 0" "$rc" "0"
contains "19 T7b: the daily-tier suite is named with its tier" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 1 from CI run 555, 0 local, 1 tier-skipped: $S17_B (daily)"
for s17_t in local quarantine; do
    s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; s17_tier "$S17_B" "$s17_t"
    s17_at "$S17_H1"
    contains "19 T7b $s17_t-tier suite with no CI row: tier-skipped" "$(line17 "$out")" "1 tier-skipped: $S17_B ($s17_t)"
done
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; s17_tier "$S17_B" pr
s17_at "$S17_H1"
check "19 T7c pr-tier suite with no CI row: exit 1" "$rc" "1"
contains "19 T7c: names the suite" "$(line17 "$out")" "[FAIL] 19. suite evidence: 1 suite(s) proven nowhere: $S17_B (no ran-0 row in run 555)"
contains "19 T7c: the hint says a suite CI does not run needs no local run" "$out" "a suite CI does not run (tier daily, local or quarantine, or a CI skip) needs no local run"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; s17_tier "$S17_B" flow
s17_at "$S17_H1"
check "19 T7c2 flow-tier suite with no CI row: exit 1" "$rc" "1"
contains "19 T7c2: names the suite" "$(line17 "$out")" "[FAIL] 19. suite evidence: 1 suite(s) proven nowhere: $S17_B (no ran-0 row in run 555)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; s17_tier "$S17_B" bogus
s17_at "$S17_H1"
check "19 T7d an unknown tier fails closed: exit 1" "$rc" "1"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; s17_tier "$S17_B" daily; STUB_FILES="$S17_B"
s17_at "$S17_H1"
contains "19 T7e a changed daily-tier suite with no local PASS: FAIL" "$(line17 "$out")" "$S17_B (the PR changed it: a CI line does not count, run it locally)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_ASKIPB"; S17_LP="[\"$S17_B\"]"
s17_at "$S17_H1"
check "19 T8 that suite passed locally: exit 0" "$rc" "0"
contains "19 T8: one from CI, one local" "$out" "[PASS] 19. suite evidence: 2 impacted, 1 from CI run 555, 1 local"

contains "19 T8b: the runbook's default fence records (not only on outside-pr: yes)" "$S17_FENCE" "--record --branch '<headRefName>' --head <head>"
notcontains "19 T8b: the runbook does not gate --record on outside-pr: yes" "$(cat "$S17_MD")" "On \`outside-pr: yes\` (step 0), record the verdicts"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_RUNBOOK_CMD="$S17_RUN_CMD"
s17_at "$S17_H1"
check "19 T8b the row the runbook fence wrote: exit 0" "$rc" "0"
contains "19 T8b: item 19 reads that row (both suites local, nothing left to CI)" "$out" "[PASS] 19. suite evidence: 2 impacted, 0 from CI run -, 2 local"

git -C "$S17R" checkout -q "$S17_H1"
printf 'v2\n' > "$S17R/scripts/lib/s17-b-dep.sh"
git -C "$S17R" commit -q -am "feat: change suite B's dependency"
S17_H2=$(git -C "$S17R" rev-parse HEAD)
printf 'docs\n' > "$S17R/README.md"
git -C "$S17R" add README.md
git -C "$S17R" commit -q -m "docs: add a readme"
S17_H3=$(git -C "$S17R" rev-parse HEAD)
printf '\n# updated suite\n' >> "$S17R/$S17_B"
git -C "$S17R" commit -q -am "test: update suite B"
S17_H4=$(git -C "$S17R" rev-parse HEAD)
git -C "$S17R" checkout -q "$S17_H2"
git -C "$S17R" commit -q --allow-empty -m "docs: another head"
S17_SIBLING=$(git -C "$S17R" rev-parse HEAD)

s17_clear; S17_ROLLUP='[]'
S17_ROWS_PRE=$(S17_ROW_HEAD="$S17_H1" S17_LP="[\"$S17_A\"]" s17_row_json
               S17_ROW_HEAD="$S17_H2" S17_LP="[\"$S17_B\"]" s17_row_json)
s17_at "$S17_H3"
contains "19 B6e: the third head carries both ancestor PASS results" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 0 from CI run -, 2 local"
contains "19 B6e: suite A names its proof head" "$out" "$S17_A carried from ${S17_H1:0:8}"
contains "19 B6e: suite B names its proof head" "$out" "$S17_B carried from ${S17_H2:0:8}"

s17_clear; S17_ROLLUP='[]'; S17_LP="[\"$S17_B\"]"
S17_ROWS_PRE=$(S17_ROW_HEAD="$S17_H1" S17_LP="[\"$S17_A\"]" s17_row_json)
s17_at "$S17_H3"
contains "19 B5: one ancestor PASS and one current PASS are enough" "$(line17 "$out")" "2 impacted, 0 from CI run -, 2 local"
notcontains "19 B5: the current PASS does not need a carry" "$out" "$S17_B carried from"

s17_clear; S17_ROLLUP='[]'; S17_LP="[\"$S17_A\"]"
S17_ROWS_PRE=$(S17_ROW_HEAD="$S17_H1" S17_LP="[\"$S17_B\"]" s17_row_json)
s17_at "$S17_H3"
contains "19 B6: a changed dependency invalidates proof" "$(line17 "$out")" "[FAIL] 19. suite evidence: 1 suite(s) proven nowhere: $S17_B"

s17_clear; S17_ROLLUP='[]'; S17_LP="[\"$S17_A\"]"
S17_ROWS_PRE=$(S17_ROW_HEAD="$S17_SIBLING" S17_LP="[\"$S17_B\"]" s17_row_json)
s17_at "$S17_H3"
contains "19 B6b: a sibling head cannot prove the suite" "$(line17 "$out")" "[FAIL] 19. suite evidence: 1 suite(s) proven nowhere: $S17_B"

s17_clear; S17_ROLLUP='[]'; S17_LP="[\"$S17_A\"]"
S17_ROWS_PRE=$(S17_ROW_HEAD="$S17_H2" S17_LP='[]' S17_RS="[\"$S17_B\"]" s17_row_json)
s17_at "$S17_H3"
contains "19 B6c: a ruled SKIP cannot carry" "$(line17 "$out")" "[FAIL] 19. suite evidence: 1 suite(s) proven nowhere: $S17_B"

S17_OMIT="$tmp/s17-omit.sh"
S17_OMITTED="$tmp/s17-omitted"
printf "#!/usr/bin/env bash\nif [ \"\$1\" = %q ]; then : > %q; exit 0; fi\nexec bash %q \"\$@\"\n" \
    "$S17_H3..$S17_H4" "$S17_OMITTED" "$S17_REAL" > "$S17_OMIT"
s17_clear; S17_ROLLUP='[]'; S17_LP="[\"$S17_A\"]"
S17_ROWS_PRE=$(S17_ROW_HEAD="$S17_H3" S17_LP="[\"$S17_B\"]" s17_row_json)
S17_REAL="$S17_OMIT" s17_at "$S17_H4"
check "19 B6d: the delta selector returned an empty list for the expected range" "$([ -f "$S17_OMITTED" ] && printf yes)" yes
contains "19 B6d: a changed suite cannot carry even if the delta selector omits it" "$(line17 "$out")" "[FAIL] 19. suite evidence: 1 suite(s) proven nowhere: $S17_B"

S17_CARRY_BIN="$tmp/s17-carry-bin"
S17_CARRY_STARTED="$tmp/s17-carry-started"
S17_CARRY_ESCAPED="$tmp/s17-carry-escaped"
S17_CARRY_FIFO="$tmp/s17-carry-wait"
if ! mkdir "$S17_CARRY_BIN" || ! mkfifo "$S17_CARRY_FIFO"; then
    echo "FAIL - 19 B6f: cannot set up the carry-scan stall"
    exit 1
fi
printf "#!/usr/bin/env bash\nif [ \"\$#\" -eq 2 ] && [ \"\$1\" = -r ] && [ \"\$2\" = '.[]' ]; then\n  : > %q\n  exec 3<> %q\n  read -r -t 25 unused <&3\n  : > %q\nfi\nexec %q \"\$@\"\n" \
    "$S17_CARRY_STARTED" "$S17_CARRY_FIFO" "$S17_CARRY_ESCAPED" "$(command -v jq)" > "$S17_CARRY_BIN/jq"
chmod +x "$S17_CARRY_BIN/jq"
s17_clear; READY_CHECK_ITEM19_BOUND=15; STUB_MANIFEST_DIR="$S17_MAN_AB"
S17_ROWS_PRE=$(S17_ROW_HEAD="$S17_H1" S17_LP="[\"$S17_A\"]" s17_row_json
               S17_ROW_HEAD="$S17_H2" S17_LP="[\"$S17_B\"]" s17_row_json)
PATH="$S17_CARRY_BIN:$PATH" s17_at "$S17_H3"
check "19 B6f: the ancestor list subprocess started" "$([ -f "$S17_CARRY_STARTED" ] && printf yes)" yes
check "19 B6f: the scan timed out before the subprocess could recover" "$([ -f "$S17_CARRY_ESCAPED" ] && printf yes)" ""
contains "19 B6f: after carry times out CI proof still counts" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 2 from CI run 555, 0 local"

s17_clear; READY_CHECK_ITEM19_BOUND=08; S17_ROLLUP='[]'; S17_LP="[\"$S17_B\"]"
S17_ROWS_PRE=$(S17_ROW_HEAD="$S17_H1" S17_LP="[\"$S17_A\"]" s17_row_json)
s17_at "$S17_H3"
contains "19 B6g: an item 19 bound with a leading zero permits carry" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 0 from CI run -, 2 local"
git -C "$S17R" checkout -q "$S17_H1"

if [ -z "$_TIMEOUT_BIN" ]; then
echo "ok - 19 T8c and T8d killed-mid-read rows skipped: no GNU timeout on this host"
else
S17_TO_PID="$tmp/s17-term-timeout.pid"
printf '#!/usr/bin/env bash\necho $$ > %q\nexec %q 120 bash %q "$@"\n' "$S17_TO_PID" "$_TIMEOUT_BIN" "$SCRIPT" > "$tmp/s17-term-wrap.sh"
S17_SLOW="$tmp/slow-rm"; mkdir -p "$S17_SLOW"
# shellcheck disable=SC2016
printf '%s\n' '#!/usr/bin/env bash' \
    'case "$*" in *ready-check-19.*) trap "" TERM; : > "${0%/*}/held"; sleep "$(cat "${0%/*}/hold")" ;; esac' \
    'PATH="${PATH#"${0%/*}:"}"; exec rm "$@"' > "$S17_SLOW/rm"
chmod +x "$S17_SLOW/rm"
s17_term() {
    local label="$1"
    S17_TMP="$tmp/s17-term-tmp-$label"; mkdir -p "$S17_TMP"
    printf '%s\n' "$2" > "$S17_SLOW/hold"; rm -f "$S17_SLOW/held"
    s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_DL_SLEEP=20; STUB_DL_STARTED="$tmp/s17-term-started"
    rm -f "$STUB_DL_STARTED" "$S17_TO_PID"
    ( for _ in $(seq 1 1000); do
        [ -f "$STUB_DL_STARTED" ] && { kill -ALRM "$(cat "$S17_TO_PID")"; exit 0; }
        sleep 0.1
    done ) &
    S17_WATCH=$!
    PATH="$S17_SLOW:$PATH" RUN_SCRIPT="$tmp/s17-term-wrap.sh" TMPDIR="$S17_TMP" s17_at "$S17_H1"
    unset RUN_SCRIPT
    wait "$S17_WATCH"
    check "19 $label: the stalled item-19 read was started, so the kill had something to interrupt" "$([ -f "$STUB_DL_STARTED" ] && echo yes || echo no)" "yes"
    check "19 $label: the outer timeout is what ended the run (exit 124)" "$rc" "124"
    unset STUB_DL_STARTED
    check "19 $label: killed mid-read, no ready-check-19 temp dir is left" "0" "$(find "$S17_TMP" -name 'ready-check-19.*' | wc -l | tr -d ' ')"
    check "19 $label: and no run dir is left" "0" "$(find "$S17_TMP" -name 'ready-check-run.*' | wc -l | tr -d ' ')"
}
s17_term T8c 0
for _ in 1 2 3 4 5; do
    s17_term T8s 7
    [ ! -f "$S17_SLOW/held" ] || break
done
check "19 T8s control: the seam held the item-19 cleanup" "$([ -f "$S17_SLOW/held" ] && echo yes || echo no)" "yes"

S_KW="$tmp/kill-wrap"; mkdir -p "$S_KW"
printf '#!/usr/bin/env bash\necho started > "%s/started"\nsleep 40 &\necho $! > "%s/sleep.pid"\nwait\n' "$S_KW" "$S_KW" > "$S_KW/slow-gh"; chmod +x "$S_KW/slow-gh"
kw_sleep_alive() { local p; p=$(cat "$S_KW/sleep.pid" 2>/dev/null); if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then kill "$p" 2>/dev/null; echo yes; else echo no; fi; }
kw_t0=$SECONDS
kw_rc=0
(cd "$REPO" && HIMMEL_REPO="$REPO" TMPDIR="$S_KW" GH_CMD="$S_KW/slow-gh" "$_TIMEOUT_BIN" 3 bash "$SCRIPT" --observe "$PR" "$SHA" > /dev/null 2>&1) || kw_rc=$?
kw_took=$((SECONDS - kw_t0))
sleep 1
check "T8d: the outer timeout is what ended the run (exit 124)" "$kw_rc" "124"
check "T8d: the stalled read was started, so the cancel had something to cancel" "$([ -f "$S_KW/started" ] && echo yes || echo no)" "yes"
check "T8d: a ready-check killed by an outer timeout returns within the bound (took ${kw_took}s)" "$([ "$kw_took" -le 12 ] && echo yes || echo no)" "yes"
check "T8d: the killed wrapper leaves none of its scratch files" "$(find "$S_KW" -maxdepth 1 -name 'ready-check-*' | wc -l | tr -d ' ')" "0"
check "T8d: the killed wrapper leaves no stalled child" "$(pgrep -f "$S_KW/slow-gh" | wc -l | tr -d ' ')" "0"
check "T8d: the stalled read's own sleep is gone too" "$(kw_sleep_alive)" "no"
rm -f "$S_KW/started" "$S_KW/sleep.pid"
kw_rc=0
(cd "$REPO" && READY_CHECK_DEADLINE=0 HIMMEL_REPO="$REPO" TMPDIR="$S_KW" GH_CMD="$S_KW/slow-gh" "$_TIMEOUT_BIN" 3 bash "$SCRIPT" --observe "$PR" "$SHA" > /dev/null 2>&1) || kw_rc=$?
sleep 1
check "T8d: unarmed, the outer timeout ended the run (exit 124)" "$kw_rc" "124"
check "T8d: unarmed, the stalled read was started" "$([ -f "$S_KW/started" ] && echo yes || echo no)" "yes"
check "T8d: unarmed, the killed wrapper leaves no stalled child" "$(pgrep -f "$S_KW/slow-gh" | wc -l | tr -d ' ')" "0"
check "T8d: unarmed, the stalled read's own sleep is gone too" "$(kw_sleep_alive)" "no"
check "T8d: unarmed, the killed wrapper leaves none of its scratch files" "$(find "$S_KW" -maxdepth 1 -name 'ready-check-*' | wc -l | tr -d ' ')" "0"
fi

[ "$fails" -eq 0 ]
)

check_runs() (
s17_setup
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"
s17_at "$S17_H1"
contains "19 T9 a suite CI never ran, no row: FAIL" "$(line17 "$out")" "$S17_B (no ran-0 row in run 555)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; S17_LP="[\"$S17_B\"]"
s17_at "$S17_H1"
check "19 T9 with the row listing it: exit 0" "$rc" "0"

for s17_body in "Local suites: $S17_A\n" "Local suites: $S17_A \r\n"; do
    s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_BODY="${GREEN_BODY}${s17_body}"
    s17_at "$S17_H1"
    contains "19 T10 Local suites line [$s17_body], no local PASS: FAIL" "$(line17 "$out")" "$S17_A (Local suites line, no local PASS)"
    s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_BODY="${GREEN_BODY}${s17_body}"; S17_LP="[\"$S17_A\"]"
    s17_at "$S17_H1"
    check "19 T10 Local suites line [$s17_body] with the local PASS: exit 0" "$rc" "0"
done

s17_clear; STUB_DL_FAIL=1; S17_LP="[\"$S17_A\",\"$S17_B\"]"
s17_at "$S17_H1"
check "19 T15 every suite local: exit 0" "$rc" "0"
contains "19 T15: all local" "$out" "[PASS] 19. suite evidence: 2 impacted, 0 from CI run -, 2 local"
notcontains "19 T15: the manifests are never downloaded" "$(gh_log)" "run download"

s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_AUTHOR=app/dependabot; STUB_PR_BRANCH=dependabot/npm_and_yarn/dep-2
s17_at "$S17_HJS"
contains "19 T19 Dependabot JS/TS suite, no row: FAIL" "$(line17 "$out")" "$S17_JS (no ran-0 row in run 555)"
contains "19 T19: names the chief's remediation" "$out" "no impacted row at ${S17_HJS:0:7} on dependabot/npm_and_yarn/dep-2: the chief runs pr-check step 3.6"

s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; S17_RS="[\"$S17_B\"]"
s17_at "$S17_H1"
check "19 T20 ruled SKIP: exit 0" "$rc" "0"
contains "19 T20: the ruled SKIP is named and not counted as local" "$out" "1 from CI run 555, 0 local, 1 ruled SKIP: $S17_B"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; S17_LP="[\"$S17_A\"]"; S17_RS="[]"
s17_at "$S17_H1"
contains "19 T20 a bare SKIP (in neither list): FAIL" "$(line17 "$out")" "$S17_B (no ran-0 row in run 555)"

s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; S17_LP="[\"$S17_B\"]"; S17_ROW_BRANCH=other/branch
s17_at "$S17_H1"
contains "19 T5c a row of another branch gives no local proof" "$(line17 "$out")" "$S17_B (no ran-0 row in run 555)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; S17_LP="[\"$S17_B\"]"; S17_ROW_PR=78
s17_at "$S17_H1"
contains "19 T5c a row whose .pr names another PR gives no local proof" "$(line17 "$out")" "$S17_B (no ran-0 row in run 555)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; S17_LP="[\"$S17_B\"]"
s17_at "$S17_H1"
check "19 T5c control: the same row on this branch and PR proves it: exit 0" "$rc" "0"

s17_clear; STUB_MANIFEST_DIR="$S17_MAN_NEAR"
s17_at "$S17_H1"
contains "19 T22 ran 00, ran 10, a .bak path: not proof (ran 10 is a red CI run)" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_B (CI ran it and it failed)"

S17_OLDOK=$(s17_agg COMPLETED SUCCESS 2026-11-05T01:00:00Z 554)
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
S17_ROLLUP="[$S17_OLDOK,$(s17_agg IN_PROGRESS null 2026-11-05T02:00:00Z 555)]"
s17_at "$S17_H1"
contains "19 T12 in progress after a SUCCESS: no settled CI run" "$(line17 "$out")" "[FAIL] 19. suite evidence: 2 suite(s) proven nowhere: $S17_A (no settled CI run"
S17_DUP_OK=$(s17_agg COMPLETED SUCCESS 2026-11-11T09:00:05Z 42975581139)
S17_DUP_CANC=$(s17_agg COMPLETED CANCELLED 2026-11-11T09:00:09Z 42975581119)
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_DUP_OK,$S17_DUP_CANC]"
s17_at "$S17_H1"
check "19 T11 a CANCELLED run newer than a SUCCESS one: exit 0" "$rc" "0"
contains "19 T11: reads the SUCCESS run" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 2 from CI run 42975581139, 0 local"
contains "19 T11: the head check runs on the SUCCESS run" "$(gh_log)" "actions/runs/42975581139"
notcontains "19 T11: the cancelled run is never read" "$(gh_log)" "42975581119"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_DUP_CANC,$S17_DUP_OK]"
s17_at "$S17_H1"
contains "19 T11b the rollup rows in the other order: same run" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 2 from CI run 42975581139, 0 local"
S17_DUP_OLD=$(s17_agg COMPLETED SUCCESS 2026-11-11T08:00:00Z 42975500000)
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_DUP_OLD,$S17_DUP_OK,$S17_DUP_CANC]"
s17_at "$S17_H1"
contains "19 T11c two SUCCESS runs and a CANCELLED one: the newer SUCCESS" "$(line17 "$out")" "from CI run 42975581139"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_DUP_OK,$S17_DUP_CANC]"; STUB_RUN_HEAD_SHA="$S17_BASE"
s17_at "$S17_H1"
contains "19 T11d the SUCCESS run is at another head: FAIL" "$(line17 "$out")" "(no settled CI run (run 42975581139 is not at ${S17_H1:0:7}))"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_OLDOK,$(s17_agg COMPLETED FAILURE 2026-11-05T02:00:00Z 556)]"
s17_at "$S17_H1"
contains "19 T11e a real FAILURE after a SUCCESS: still no settled CI run" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): COMPLETED/FAILURE 556))"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$(s17_agg COMPLETED FAILURE 2026-11-05T01:00:00Z 556),$(s17_agg COMPLETED CANCELLED 2026-11-05T02:00:00Z 557)]"
s17_at "$S17_H1"
contains "19 T11f FAILURE then CANCELLED: the FAILURE stays the pick" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): COMPLETED/FAILURE 556))"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_DUP_CANC,$(s17_agg COMPLETED CANCELLED 2026-11-11T09:00:04Z 42975581100)]"
s17_at "$S17_H1"
check "19 T11g every run CANCELLED: exit 1" "$rc" "1"
contains "19 T11g: no settled CI run, naming the newest cancelled one" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): COMPLETED/CANCELLED 42975581119))"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_DUP_OK,$S17_DUP_CANC,$(s17_agg IN_PROGRESS null 2026-11-11T09:10:00Z 42975600000)]"
s17_at "$S17_H1"
contains "19 T12b in progress newest after a CANCELLED duplicate: no settled CI run" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): IN_PROGRESS/null 42975600000))"
S17_LIVE_FAIL=$(s17_agg COMPLETED FAILURE 2026-11-11T06:53:36Z 42975581119)
S17_LIVE_SHARD=$(s17_agg COMPLETED CANCELLED 2026-11-11T06:53:34Z 42975581119 shell-unit-shard)
# shellcheck disable=SC2016  # the unevaluated matrix name is literal on purpose
S17_LIVE_SKIP=$(s17_agg COMPLETED SKIPPED 2026-11-11T06:59:43Z 42975581139 'shell-unit${{ x }} (${{ matrix.os }})')
S17_LIVE_CONC="42975581119=cancelled 42975581139=success"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_LIVE_SHARD,$S17_LIVE_FAIL,$S17_LIVE_SKIP]"; STUB_RUN_CONC="$S17_LIVE_CONC"
s17_at "$S17_H1"
contains "19 T11h a FAILURE row of a cancelled run, the later run's shell-unit skipped: reads the later successful run" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 2 from CI run 42975581139, 0 local"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_LIVE_SKIP,$S17_LIVE_FAIL]"; STUB_RUN_CONC="$S17_LIVE_CONC"
s17_at "$S17_H1"
contains "19 T11h the rollup rows in the other order: same run" "$(line17 "$out")" "from CI run 42975581139"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_LIVE_FAIL,$S17_LIVE_SKIP]"
s17_at "$S17_H1"
contains "19 T11i the same rows, the FAILURE run not cancelled: the FAILURE stays the pick" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): COMPLETED/FAILURE 42975581119))"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_LIVE_FAIL,$S17_LIVE_SKIP]"; STUB_RUN_CONC="42975581119=cancelled 42975581139=failure"
s17_at "$S17_H1"
contains "19 T11j the later run did not succeed: the FAILURE stays the pick" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): COMPLETED/FAILURE 42975581119))"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_LIVE_FAIL,$S17_LIVE_SKIP]"; STUB_RUN_CONC="$S17_LIVE_CONC"; STUB_RUN_HEAD_SHA="$S17_BASE"
s17_at "$S17_H1"
contains "19 T11k the later run is at another head: the FAILURE stays the pick" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): COMPLETED/FAILURE 42975581119))"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_LIVE_FAIL,$S17_LIVE_SKIP,$(s17_agg IN_PROGRESS null 2026-11-11T07:10:00Z 42975600000)]"; STUB_RUN_CONC="$S17_LIVE_CONC"
s17_at "$S17_H1"
contains "19 T11l an in-progress run newer than the cancelled one: not settled" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): IN_PROGRESS/null 42975600000))"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$(s17_agg COMPLETED SUCCESS 2026-11-11T06:00:00Z 42975500000),$S17_LIVE_FAIL,$S17_LIVE_SKIP]"; STUB_RUN_CONC="$S17_LIVE_CONC"
s17_at "$S17_H1"
contains "19 T11m an older SUCCESS aggregator row is preferred to the run-level fallback" "$(line17 "$out")" "from CI run 42975500000"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_LIVE_FAIL]"; STUB_RUN_CONC="42975581119=cancelled"
s17_at "$S17_H1"
contains "19 T11n a cancelled run's FAILURE and no other run at the head: the FAILURE stays the pick" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): COMPLETED/FAILURE 42975581119))"
# shellcheck disable=SC2016  # the unevaluated matrix name is literal on purpose
S17_CAP_SKIPS="$(s17_agg COMPLETED SKIPPED 2026-11-11T06:01:00Z 701 'shell-unit${{ x }}'),$(s17_agg COMPLETED SKIPPED 2026-11-11T06:02:00Z 702 'shell-unit${{ x }}'),$(s17_agg COMPLETED SKIPPED 2026-11-11T06:03:00Z 703 'shell-unit${{ x }}'),$(s17_agg COMPLETED SKIPPED 2026-11-11T06:04:00Z 704 'shell-unit${{ x }}'),$(s17_agg COMPLETED SKIPPED 2026-11-11T06:05:00Z 705 'shell-unit${{ x }}'),$(s17_agg COMPLETED SKIPPED 2026-11-11T06:06:00Z 706 'shell-unit${{ x }}')"
S17_CAP_FAIL=$(s17_agg COMPLETED FAILURE 2026-11-11T06:00:00Z 700)
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_CAP_FAIL,$S17_CAP_SKIPS]"; STUB_RUN_CONC="700=cancelled 702=cancelled 703=cancelled 704=cancelled 705=cancelled 706=cancelled"
s17_at "$S17_H1"
contains "19 T11o the only successful other run is the 6th newest: not probed, the FAILURE stays the pick" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): COMPLETED/FAILURE 700))"
check "19 T11o: exactly 5 other runs are probed" "$(grep -c -E 'actions/runs/70[1-6]' "$GH_LOG")" "5"
notcontains "19 T11o: the 6th newest run is never read" "$(gh_log)" "actions/runs/701"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_CAP_FAIL,$S17_CAP_SKIPS]"; STUB_RUN_CONC="700=cancelled 701=failure 703=cancelled 704=cancelled 705=cancelled 706=cancelled"
s17_at "$S17_H1"
contains "19 T11p the only successful other run is the 5th newest: read and accepted" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 2 from CI run 702, 0 local"
S17_NC_CANC=$(s17_agg COMPLETED CANCELLED 2026-11-11T06:02:00Z 802)
# shellcheck disable=SC2016  # the unevaluated matrix name is literal on purpose
S17_NC_RUNS="$(s17_agg COMPLETED SKIPPED 2026-11-11T06:01:00Z 801 'shell-unit${{ x }}'),$(s17_agg COMPLETED SKIPPED 2026-11-11T06:00:00Z 800 'shell-unit${{ x }}')"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_NC_CANC,$S17_NC_RUNS]"; STUB_RUN_CONC="802=cancelled 801=failure 800=success"
s17_at "$S17_H1"
check "19 T11r newest cancelled, the next run failed, an older success: exit 1" "$rc" "1"
contains "19 T11r: the older success is not accepted" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): COMPLETED/CANCELLED 802))"
notcontains "19 T11r: the older success is never read" "$(gh_log)" "actions/runs/800"
contains "19 T11r: a note names the failed run that decided" "$out" "note: the newest non-cancelled other CI run 801 is not a success at ${S17_H1:0:7} (read: failure ${S17_H1})"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_NC_CANC,$S17_NC_RUNS]"; STUB_RUN_CONC="802=cancelled 801= 800=success"
s17_at "$S17_H1"
contains "19 T11s newest cancelled, the next run still in progress, an older success: the older success is not accepted" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): COMPLETED/CANCELLED 802))"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_NC_CANC,$S17_NC_RUNS]"; STUB_RUN_CONC="802=cancelled 801=success 800=failure"
s17_at "$S17_H1"
contains "19 T11t newest cancelled, the next run succeeded: that run is accepted" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 2 from CI run 801, 0 local"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_NC_CANC,$S17_NC_RUNS]"; STUB_RUN_CONC="802=cancelled 801=cancelled 800=success"
s17_at "$S17_H1"
contains "19 T11u two cancelled runs, then a success: the success is accepted" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 2 from CI run 800, 0 local"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_LIVE_FAIL]"; STUB_RUN_CONC="42975581119=failure"
# shellcheck disable=SC2329  # called by opt_read
s17_opt() { s17_at "$S17_H1"; printf '%s\n' "$out"; return "$rc"; }
opt_read "the CI failure ledger, the head of a failed run" 'actions/runs/42975581119 --jq \.head_sha' same s17_opt
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_ROLLUP="[$S17_LIVE_FAIL,$S17_LIVE_SKIP]"; STUB_RUN_CONC="$S17_LIVE_CONC"; STUB_RUN_SLEEP=10; READY_CHECK_ITEM19_BOUND=2
s17_at "$S17_H1"
contains "19 T11q a stalled run read on the FAILURE row: the verdict names the stalled read" "$(line17 "$out")" "gh api actions/runs/42975581119 timed out after 2s"
contains "19 T11q: it still names the FAILURE pick" "$(line17 "$out")" "latest shell-unit (ubuntu-latest): COMPLETED/FAILURE 42975581119"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
# shellcheck disable=SC2016  # the unevaluated matrix name is literal on purpose
S17_ROLLUP="[$(s17_agg COMPLETED SUCCESS 2026-11-05T01:00:00Z 555 'shell-unit (${{ matrix.os }})')]"
s17_at "$S17_H1"
contains "19 T13 only the unevaluated matrix name: no settled CI run" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): none))"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_RUN_HEAD_SHA="$S17_BASE"
s17_at "$S17_H1"
contains "19 T14 the run's head_sha is not SHA: FAIL" "$(line17 "$out")" "(no settled CI run (run 555 is not at ${S17_H1:0:7}))"
notcontains "19 T14: its manifests are never read" "$(gh_log)" "run download"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_RUN_HEAD_SHA="$S17_BASE"; S17_ROLLUP="[$S17_OLDOK]"
s17_at "$S17_H1"
contains "19 T14b the only SUCCESS run belongs to an older SHA: FAIL" "$(line17 "$out")" "(no settled CI run (run 554 is not at ${S17_H1:0:7}))"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
S17_ROLLUP="[$(s17_agg COMPLETED SUCCESS 2026-11-05T01:00:00Z 555),$(s17_agg COMPLETED SUCCESS 2026-11-05T03:00:00Z 600 'label-gate')]"
s17_at "$S17_H1"
check "19 T16 a later label run with no aggregator: exit 0" "$rc" "0"
contains "19 T16: the go run stands" "$out" "2 from CI run 555"
[ "$fails" -eq 0 ]
)

check_carry &
carry_pid=$!
status=0
check_runs || status=1
wait "$carry_pid" || status=1
echo "---"
if [ "$status" -eq 0 ]; then
    echo "ALL PASS"
else
    echo "FAILED"
fi
exit "$status"
