#!/usr/bin/env bash
# Promise: Check 19 bounds evidence reads and accounts for cached and JS results.
# shellcheck disable=SC2015,SC2034,SC2153,SC2154
KP=HIMMEL
set -uo pipefail
part=1
if [ "${1:-}" = --part ]; then
    case "${2:-}" in
        1|2|3) part=$2 ;;
        *) echo "test-ready-check-g.sh: --part takes 1, 2 or 3" >&2; exit 2 ;;
    esac
    shift 2
fi
# shellcheck source=test-ready-check-f.sh
. "$(cd "$(dirname "$0")" && pwd)/test-ready-check-f.sh"

s17_js_man() {
    local d="$1/$2/js-suite-manifest-$3"
    shift 3
    mkdir -p "$d"
    printf '%s\n' "$@" > "$d/manifest-js-${d##*/js-suite-manifest-}.txt"
}
S17_JSN="note: from JS manifests: $S17_JS"
S17_JSM_OK="$tmp/s17-jsm-ok"; s17_js_man "$S17_JSM_OK" 555 bun-suites "ran 0 $S17_JS" "ran 0 scripts/lib/other.test.mjs"
S17_JSM_556="$tmp/s17-jsm-556"; s17_js_man "$S17_JSM_556" 556 bun-suites "ran 0 $S17_JS"
S17_JSM_NONE="$tmp/s17-jsm-none"; s17_js_man "$S17_JSM_NONE" 555 bun-suites "ran 0 scripts/lib/other.test.mjs"
S17_JSM_RED="$tmp/s17-jsm-red"; s17_js_man "$S17_JSM_RED" 555 bun-suites "ran 0 $S17_JS"; s17_js_man "$S17_JSM_RED" 555 lanes-and-trust-suites "ran 1 $S17_JS"
S17_JSM_SKIP="$tmp/s17-jsm-skip"; s17_js_man "$S17_JSM_SKIP" 555 bun-suites "skip $S17_JS"

if [ "$part" = 1 ]; then
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
s17_t0=$SECONDS; s17_at "$S17_H1"; s17_base=$((SECONDS - s17_t0))
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_DL_SLEEP=10; READY_CHECK_ITEM19_BOUND=2
s17_t0=$SECONDS; s17_at "$S17_H1"; s17_dt=$((SECONDS - s17_t0))
contains "19 T17 a stalled download: names the read and shared budget" "$(line17 "$out")" "[FAIL] 19. suite evidence: gh run download 555 (shell-unit-manifest-ubuntu-latest-shard1): 2s manifest download budget exhausted"
check "19 T17: bounded (${s17_dt}s, an unstalled run took ${s17_base}s)" "$((s17_dt < s17_base + 6))" "1"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_RUN_SLEEP=10; READY_CHECK_ITEM19_BOUND=2
s17_at "$S17_H1"
contains "19 T17b a stalled run read: names the read" "$(line17 "$out")" "[FAIL] 19. suite evidence: gh api actions/runs/555 timed out after 2s"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; READY_CHECK_ITEM19_BOUND=99
s17_at "$S17_H1"
check "19 a higher bound override is ignored: exit 0" "$rc" "0"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_DL_SLEEP=40; READY_CHECK_ITEM19_BOUND=0
s17_at "$S17_H1"
contains "19 a zero bound override is ignored: the default bound ends a stalled read" "$(line17 "$out")" "[FAIL] 19. suite evidence: gh run download 555 (shell-unit-manifest-ubuntu-latest-shard1): 30s manifest download budget exhausted"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
mkdir -p "$tmp/no-timeout/scripts/handover/chief-kit" || exit 1
cp "$SCRIPT" "$tmp/no-timeout/scripts/handover/chief-kit/ready-check.sh" || exit 1
cp -R "$REPO_ROOT/scripts/lib" "$tmp/no-timeout/scripts/lib" || exit 1
rm "$tmp/no-timeout/scripts/lib/shims/timeout" || exit 1
RUN_SCRIPT="$tmp/no-timeout/scripts/handover/chief-kit/ready-check.sh" PATH="$tmp/no-timeout:$PATH" s17_at "$S17_H1"
contains "19 T18 no timeout binary: FAIL" "$(line17 "$out")" "[FAIL] 19. suite evidence: no timeout binary"

mkdir -p "$tmp/bad-grep"
cat > "$tmp/bad-grep/grep" <<SH
#!/usr/bin/env bash
case "\$*" in '-v ^\$ '*imp.raw) exit 2 ;; esac
exec $(command -v grep) "\$@"
SH
chmod +x "$tmp/bad-grep/grep"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
PATH="$tmp/bad-grep:$PATH" s17_at "$S17_H1"
contains "19 an unreadable impacted list: FAIL, not 0 impacted" "$(line17 "$out")" "[FAIL] 19. suite evidence: cannot read the impacted list"

s17_clear
s17_at fedcba9876543210fedcba9876543210fedcba98
contains "19 T23 an unfetchable head: FAIL" "$(line17 "$out")" "[FAIL] 19. suite evidence: cannot resolve the range: cannot fetch PR head"
s17_clear
s17_at "$S17_ORPHAN"
contains "19 T23 no merge-base: FAIL" "$(line17 "$out")" "[FAIL] 19. suite evidence: cannot read the impacted list"
notcontains "19 T23: never a PASS" "$out" "[PASS] 19."
s17_t23_l20=$(printf '%s\n' "$out" | grep -F '] 20. ' || true)
s17_clear

S17_LID=1111111111111111111111111111111111111111
S17_LIST_AB="$tmp/s17-list-ab.txt"; printf '%s\n%s\n' "$S17_A" "$S17_B" > "$S17_LIST_AB"
S17_LIST_0="$tmp/s17-list-0.txt"; : > "$S17_LIST_0"
s17_slow() { READY_CHECK_ITEM19_BOUND=2; STUB_IMPACTED_SLEEP=5; }
s17_good() {
    s17_slow; s17_list "$S17_LIST_AB"; S17_MB="$S17_BASE"; S17_LISTER="$S17_LID"; STUB_LISTER_ID="$S17_LID"
    S17_LP="[\"$S17_A\",\"$S17_B\"]"
}
S17_REMEDY="the chief re-records it with pr-check step 3.6's record fence"
s17_falls_back() {
    contains "19 $1: note $2" "$out" "$2"
    contains "19 $1: the live read then times out" "$(line17 "$out")" "[FAIL] 19. suite evidence: cannot read the impacted list for origin/main..${S17_H1:0:7}: impacted-suites.sh timed out after 2s"
    if [ "$3" = yes ]; then
        contains "19 $1: the remedy line names the condition" "$out" "did not stand ($2)"
        contains "19 $1: the remedy names the chief and the fence" "$out" "$S17_REMEDY"
        contains "19 $1: the remedy names HIMMEL_REPO's own path" "$out" "by HIMMEL_REPO's own path"
    else
        notcontains "19 $1: no remedy line" "$out" "did not stand"
    fi
}

s17_clear; READY_CHECK_ITEM19_BOUND=2; STUB_IMPACTED_SLEEP=5
s17_at "$S17_H1"
contains "19 R0 probe: the stub's sleep runs before the real script" "$(line17 "$out")" "impacted-suites.sh timed out after 2s"

s17_clear; s17_good
s17_at "$S17_H1"
check "19 R1 a standing row: exit 0" "$rc" "0"
contains "19 R1: PASS from the recorded list" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 0 from CI run -, 2 local"
contains "19 R1: the ledger-row note" "$out" "impacted list from the ledger row at ${S17_H1:0:7} (2026-11-05T00:00:00Z, 2 suites)"
notcontains "19 R1: no live read timed out" "$out" "timed out"

s17_clear; s17_slow
s17_at "$S17_H1"
s17_falls_back R2 "no impacted row" yes

s17_clear; s17_good; S17_ROW_HEAD="$S17_BASE"
s17_at "$S17_H1"
s17_falls_back R3a "no impacted row" yes
s17_clear; s17_good; S17_ROW_BRANCH=feat/other
s17_at "$S17_H1"
s17_falls_back R3b "no impacted row" yes

s17_clear; s17_good; S17_LISTER=2222222222222222222222222222222222222222
s17_at "$S17_H1"
s17_falls_back R4 "lister moved" yes

S17_LIST_A="$tmp/s17-list-a.txt"; printf '%s\n' "$S17_A" > "$S17_LIST_A"
s17_short() { s17_list "$S17_LIST_A"; S17_MB="$S17_BASE"; S17_LISTER="$S17_LID"; STUB_LISTER_ID="$S17_LID"; S17_LP="[\"$S17_A\"]"; }
s17_clear; s17_short
s17_at "$S17_H1"
contains "19 R4b control: an unmoved list of one proven suite stands" "$(line17 "$out")" "[PASS] 19. suite evidence: 1 impacted, 0 from CI run -, 1 local"
s17_clear; s17_short; S17_LISTER=2222222222222222222222222222222222222222
s17_at "$S17_H1"
contains "19 R4b a list that grew after the last check: the new suite is refused by name" "$(line17 "$out")" "[FAIL] 19. suite evidence: 1 suite(s) proven nowhere: $S17_B"
contains "19 R4b: the note says the lister moved" "$out" "(lister moved); reading it live"
s17_clear; s17_short; S17_LISTER=2222222222222222222222222222222222222222; STUB_MANIFEST_DIR="$S17_MAN_AB"
s17_at "$S17_H1"
contains "19 R4b: CI's run of the new suite proves it" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 1 from CI run 555, 1 local"

s17_clear; s17_good; S17_MB="$S17_H1"
s17_at "$S17_H1"
s17_falls_back R5 "merge-base differs" yes

s17_clear; s17_good; printf 'scripts/forged.sh\n' > "$S17R/.git/impacted-lists/$S17_SUITES_BLOB.txt"
s17_at "$S17_H1"
s17_falls_back R6a "list file missing or altered" yes
s17_clear; s17_good; rm -f "$S17R/.git/impacted-lists/$S17_SUITES_BLOB.txt"
s17_at "$S17_H1"
s17_falls_back R6b "list file missing or altered" yes

s17_clear; s17_good; S17_LP="[\"$S17_A\"]"
s17_at "$S17_H1"
contains "19 R7 the recorded list feeds the per-suite proof" "$(line17 "$out")" "[FAIL] 19. suite evidence: 1 suite(s) proven nowhere: $S17_B"
contains "19 R7: from the ledger row" "$out" "impacted list from the ledger row at"

s17_clear; s17_good; unset STUB_LISTER_ID; STUB_LISTER_RC=1
s17_at "$S17_H1"
s17_falls_back "R8a lister exits 1" "lister unreadable" no
s17_clear; s17_good; STUB_LISTER_ID=not-hex
s17_at "$S17_H1"
s17_falls_back "R8b lister prints no hex id" "lister unreadable" no

s17_clear; s17_good; S17_ROWS_PRE=$(SHA="$S17_H1" s17_row_json); unset S17_SUITES_BLOB; S17_ROW_FORCE=1
s17_at "$S17_H1"
s17_falls_back R9 "the row has no list" yes

s17_clear; s17_good; s17_list "$S17_LIST_0"
s17_at "$S17_H1"
check "19 R10 a recorded empty list: exit 0" "$rc" "0"
contains "19 R10: the 0 impacted PASS" "$(line17 "$out")" "[PASS] 19. suite evidence: 0 impacted, nothing to prove"
contains "19 R10: the ledger-row note" "$out" "impacted list from the ledger row at ${S17_H1:0:7} (2026-11-05T00:00:00Z, 0 suites)"

s17_clear; s17_good; cp "$S17_LIST_AB" "$S17R/.git/x.txt"; S17_SUITES_BLOB=../x
s17_at "$S17_H1"
s17_falls_back R11 "the row has no list" yes
rm -f "$S17R/.git/x.txt"

s17_clear; s17_slow; STUB_MANIFEST_DIR="$S17_MAN_AB"; S17_RUNBOOK_CMD="$S17_RUN_CMD"
s17_at "$S17_H1"
check "19 R12 the real recorder's row stands for the real item 19: exit 0" "$rc" "0"
contains "19 R12: PASS from the recorded list" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 0 from CI run -, 2 local"
contains "19 R12: the ledger-row note" "$out" "impacted list from the ledger row at ${S17_H1:0:7}"

S17_LLOG="$tmp/s17-lister.log"
s17_clear; s17_good; S17_MB="$S17_H1"; S17_LISTER=2222222222222222222222222222222222222222; STUB_LISTER_LOG="$S17_LLOG"; : > "$S17_LLOG"
s17_at "$S17_H1"
contains "19 R13a: the merge-base is checked before the lister" "$out" "merge-base differs"
check "19 R13a: the lister is never read" "$(wc -l < "$S17_LLOG" | tr -d ' ')" "0"
s17_clear; s17_good; S17_SUITES_BLOB=not-hex; S17_MB="$S17_H1"
s17_at "$S17_H1"
contains "19 R13b: the fields are checked first" "$out" "the row has no list"
notcontains "19 R13b: never the merge-base note" "$out" "merge-base differs"
s17_clear; s17_good; S17_LISTER=2222222222222222222222222222222222222222; printf 'x\n' > "$S17R/.git/impacted-lists/$S17_SUITES_BLOB.txt"
s17_at "$S17_H1"
contains "19 R13c: the lister is checked before the file" "$out" "lister moved"
notcontains "19 R13c: never the file note" "$out" "list file missing or altered"

s17_clear; s17_good; S17_IMPACTED_N=3
s17_at "$S17_H1"
s17_falls_back R14 "list file missing or altered" yes

s17_fifo_row() {
    local label="$1" fifo="$2" wpid
    check "19 $label: the fixture is a FIFO" "$([ -p "$fifo" ] && echo yes)" "yes"
    ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 300} tee "$fifo" < /dev/null > /dev/null 2>&1 &
    wpid=$!
    s17_at "$S17_H1"
    s17_falls_back "$label" "list file missing or altered" yes
    check "19 $label: item 19 never opened the FIFO (its writer is still blocked)" "$(kill -0 "$wpid" 2>/dev/null && echo blocked)" "blocked"
    kill "$wpid" 2>/dev/null; wait "$wpid" 2>/dev/null
}
s17_clear; s17_good; rm -f "$S17R/.git/impacted-lists/$S17_SUITES_BLOB.txt"; mkfifo "$S17R/.git/impacted-lists/$S17_SUITES_BLOB.txt"
s17_fifo_row "R18a a FIFO at the list path" "$S17R/.git/impacted-lists/$S17_SUITES_BLOB.txt"
s17_clear; s17_good; rm -f "$S17R/.git/impacted-lists/$S17_SUITES_BLOB.txt"; mkfifo "$tmp/s17-fifo"; ln -s "$tmp/s17-fifo" "$S17R/.git/impacted-lists/$S17_SUITES_BLOB.txt"
check "19 R18b: the fixture is a symlink" "$([ -L "$S17R/.git/impacted-lists/$S17_SUITES_BLOB.txt" ] && echo yes)" "yes"
s17_fifo_row "R18b a symlink to a FIFO at the list path" "$tmp/s17-fifo"
rm -f "$tmp/s17-fifo"

s17_clear; S17_ROW_HEAD="$S17_ORPHAN"; s17_list "$S17_LIST_AB"; S17_MB="$S17_BASE"; S17_LISTER="$S17_LID"; STUB_LISTER_ID="$S17_LID"; S17_LP="[\"$S17_A\"]"
s17_at "$S17_ORPHAN"
contains "19 R15 an orphan head with a row: note" "$out" "merge-base unreadable"
contains "19 R15: today's FAIL" "$(line17 "$out")" "[FAIL] 19. suite evidence: cannot read the impacted list"
notcontains "19 R15: no remedy line" "$out" "did not stand"
check "19 R15: item 20's line equals T23's" "$(printf '%s\n' "$out" | grep -F '] 20. ' || true)" "$s17_t23_l20"

s17_clear; s17_good; STUB_LISTER_SLEEP=5
s17_at "$S17_H1"
s17_falls_back "R16 a stalled lister" "lister unreadable" no

S17_WT="$tmp/s17-wt"
git -C "$S17R" worktree add -q --detach "$S17_WT" "$S17_H1"
mkdir -p "$S17_WT/scripts/handover/chief-kit" "$S17_WT/scripts/cr" "$S17R/scripts/cr"
cp "$SCRIPT" "$S17_WT/scripts/handover/chief-kit/ready-check.sh"
rm -rf "$S17_WT/scripts/lib"; cp -R "$HERE/../../lib" "$S17_WT/scripts/lib"
cp "$TP_ANCHOR/scripts/cr/impacted-suites.sh" "$S17R/scripts/cr/impacted-suites.sh"
cp "$TP_ANCHOR/scripts/cr/impacted-suites.sh" "$S17_WT/scripts/cr/impacted-suites.sh"
s17_clear; s17_good; STUB_LISTER_LOG="$S17_LLOG"; : > "$S17_LLOG"
READY_CHECK_ANCHOR="" RUN_CWD="$S17_WT" RUN_SCRIPT="$S17_WT/scripts/handover/chief-kit/ready-check.sh" s17_at "$S17_H1"
s17_llog=$(head -n 1 "$S17_LLOG")
s17_lprim="$(cd "$S17R/scripts/cr" && pwd -P)/impacted-suites.sh"
check "19 R17 from a linked worktree the lister read is the primary's copy" "$( [ -n "$s17_llog" ] && cd "${s17_llog%/*}" 2>/dev/null && printf '%s/%s' "$(pwd -P)" "${s17_llog##*/}" )" "$s17_lprim"
rm -f "$S17R/scripts/cr/impacted-suites.sh"
git -C "$S17R" worktree remove --force "$S17_WT"
s17_clear
fi

if [ "$part" = 2 ]; then
S17_FL="$tmp/s17-ci-failures.jsonl"; rm -f "$S17_FL"
s17_fl() { jq -c "select($1)" "$S17_FL" 2>/dev/null | wc -l | tr -d ' '; }
S17_MAN_BRED="$tmp/s17-man-bred"; s17_man "$S17_MAN_BRED" "ran 0 $S17_A" "ran 1 $S17_B"
S17_RED="[$(s17_agg COMPLETED FAILURE 2026-11-05T02:00:00Z 556)]"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_BRED"; S17_ROLLUP="$S17_RED"
READY_CHECK_FAIL_LEDGER="$S17_FL" s17_at "$S17_H1"
contains "19 T24 a red CI run: still no settled CI run" "$(line17 "$out")" "(no settled CI run (latest shell-unit (ubuntu-latest): COMPLETED/FAILURE 556))"
check "19 T24: one fail row, for the suite CI failed" "$(s17_fl ".kind == \"fail\" and .repo == \"$NWO\" and .pr == 77 and .head == \"$S17_H1\" and .suite == \"$S17_B\" and .run == 556 and .rc == 1")" "1"
check "19 T24: the suite that ran 0 has no row" "$(s17_fl ".suite == \"$S17_A\"")" "0"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_BRED"; S17_ROLLUP="$S17_RED"
READY_CHECK_FAIL_LEDGER="$S17_FL" s17_at "$S17_H1"
check "19 T24b the same run read twice: still one row" "$(s17_fl '.kind == "fail"')" "1"
check "19 T24b: no round at the same head" "$(s17_fl '.kind == "round"')" "0"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_BRED"; S17_ROLLUP="$S17_RED"; S17_LP="[\"$S17_B\"]"
READY_CHECK_FAIL_LEDGER="$tmp/s17-fl-local.jsonl" s17_at "$S17_H1"
check "19 T24c a suite with a local PASS is not left to CI: no row" "$(cat "$tmp/s17-fl-local.jsonl" 2>/dev/null | wc -l | tr -d ' ')" "0"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
READY_CHECK_FAIL_LEDGER="$S17_FL" s17_at "$S17_HJS"
check "19 T25 a later head of the PR: one round row" "$(s17_fl ".kind == \"round\" and .repo == \"$NWO\" and .pr == 77 and .head == \"$S17_H1\" and .next == \"$S17_HJS\"")" "1"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
READY_CHECK_FAIL_LEDGER="$S17_FL" s17_at "$S17_HJS"
check "19 T25b read again: still one round row" "$(s17_fl '.kind == "round"')" "1"
printf '{"kind":"fail","repo":"other/x","pr":77,"head":"%s","suite":"a","run":1,"rc":1}\n' "$S17_BASE" > "$tmp/s17-fl-other.jsonl"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
READY_CHECK_FAIL_LEDGER="$tmp/s17-fl-other.jsonl" s17_at "$S17_H1"
check "19 T25c a fail row of another repo's PR 77: no round" "$(jq -c 'select(.kind == "round")' "$tmp/s17-fl-other.jsonl" | wc -l | tr -d ' ')" "0"
s17_clear

s17_man_cs() {
    local d="$1/shell-unit-manifest-ubuntu-latest-shard-claude-startup"
    shift
    mkdir -p "$d"
    { printf 'head 1111111111111111111111111111111111111111\nmode impacted\nshard claude-startup\n'; printf '%s\n' "$@"; } > "$d/manifest-shard-claude-startup.txt"
}
S17_MAN_CS_OK="$tmp/s17-man-cs-ok"; s17_man "$S17_MAN_CS_OK" "ran 0 $S17_A" "skip $S17_B"; s17_man_cs "$S17_MAN_CS_OK" "ran 0 $S17_B"
S17_MAN_CS_ONLYA="$tmp/s17-man-cs-onlya"; s17_man "$S17_MAN_CS_ONLYA" "skip $S17_A" "skip $S17_B"; s17_man_cs "$S17_MAN_CS_ONLYA" "ran 0 $S17_A"
S17_MAN_CS_77="$tmp/s17-man-cs-77"; s17_man "$S17_MAN_CS_77" "ran 0 $S17_A" "skip $S17_B"; s17_man_cs "$S17_MAN_CS_77" "ran 77 $S17_B"
S17_MAN_CS_BOTH="$tmp/s17-man-cs-both"; s17_man "$S17_MAN_CS_BOTH" "ran 0 $S17_A" "ran 0 $S17_B"; s17_man_cs "$S17_MAN_CS_BOTH" "ran 77 $S17_B"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_CS_OK"
S17_RETRY_SHARD=shell-unit-manifest-ubuntu-latest-shard1
STUB_DL_SHARD="$S17_RETRY_SHARD" STUB_DL_ONCE="$tmp/s17-dl-once" s17_at "$S17_H1"
contains "19 retry: a transient shard 503 recovers" "$(line17 "$out")" "[PASS] 19."
check "19 retry: one pattern attempt" "$(grep -cF -- '-p shell-unit-manifest-ubuntu-latest-shard* ' "$GH_LOG")" "1"
check "19 retry: only the failed shard is fetched again" "$(grep -cF -- "-n $S17_RETRY_SHARD " "$GH_LOG")" "1"
notcontains "19 retry: the completed startup shard is never fetched by name" "$(gh_log)" "-n shell-unit-manifest-ubuntu-latest-shard-claude-startup "
STUB_DL_SHARD="$S17_RETRY_SHARD" s17_at "$S17_H1"
contains "19 retry: a persistent 503 fails closed" "$(line17 "$out")" "[FAIL] 19."
contains "19 retry: a persistent 503 names the shard" "$(line17 "$out")" "$S17_RETRY_SHARD"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_CS_OK"
s17_at "$S17_H1"
check "19 T26 the shard skipped B, the published file ran it: exit 0" "$rc" "0"
contains "19 T26: both suites proven from CI" "$out" "[PASS] 19. suite evidence: 2 impacted, 2 from CI run 555, 0 local"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_CS_ONLYA"
s17_at "$S17_H1"
check "19 T26b the published file proves only A, the shard skipped B: exit 0" "$rc" "0"
contains "19 T26b: B is tier-skipped as a CI skip" "$(line17 "$out")" "1 tier-skipped: $S17_B (CI skip)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_CS_77"
s17_at "$S17_H1"
check "19 T26c the published file says ran 77 for B: exit 1" "$rc" "1"
contains "19 T26c: B is the suite proven nowhere (CI ran it and it failed)" "$(line17 "$out")" "[FAIL] 19. suite evidence: 1 suite(s) proven nowhere: $S17_B (CI ran it and it failed)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_CS_BOTH"
s17_at "$S17_H1"
check "19 T26d a ran 0 row and a ran 77 row for B in two shards: exit 1" "$rc" "1"
contains "19 T26d: the green shard does not mask the red one" "$(line17 "$out")" "[FAIL] 19. suite evidence: 1 suite(s) proven nowhere: $S17_B (CI ran it and it failed)"
s17_clear

S17_JSM_MIXEMPTY="$tmp/s17-jsm-mixempty"
s17_js_man "$S17_JSM_MIXEMPTY" 555 bun-suites "ran 0 $S17_JS"
s17_js_man "$S17_JSM_MIXEMPTY" 555 lanes-and-trust-suites
: > "$S17_JSM_MIXEMPTY/555/js-suite-manifest-lanes-and-trust-suites/manifest-js-lanes-and-trust-suites.txt"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_MIXEMPTY"
s17_at "$S17_HJS"
contains "19 an empty JS manifest supplies no proof and the other JS proof stands" "$(line17 "$out")" "[PASS] 19. suite evidence: 1 impacted, 1 from CI run 555, 0 local"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"
s17_at "$S17_HJS"
check "19 T-JS1 an unchanged JS suite with ran 0 in the run's JS manifest: exit 0" "$rc" "0"
contains "19 T-JS1: PASS from the run" "$(line17 "$out")" "[PASS] 19. suite evidence: 1 impacted, 1 from CI run 555, 0 local"
contains "19 T-JS1: the JS manifests of run 555 are downloaded" "$(gh_log)" "run download 555 -R $NWO -p js-suite-manifest-*"
contains "19 T-JS1: the note names the suite proven from a JS manifest" "$out" "       $S17_JSN"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_556"
s17_at "$S17_HJS"
contains "19 T-JS1 the same artifact only under run 556: no proof" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_JS (no ran-0 row in run 555)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"
s17_at "$S17_H1"
notcontains "19 T-JS1 control: suites proven by shell lines print no JS note" "$out" "note: from JS manifests"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_NONE"
s17_at "$S17_HJS"
contains "19 T-JS2 no JS line for the suite: FAIL" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_JS (no ran-0 row in run 555)"
contains "19 T-JS2: the JS manifests were read" "$(gh_log)" "run download 555 -R $NWO -p js-suite-manifest-*"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"; STUB_FILES="$S17_JS"
s17_at "$S17_HJS"
contains "19 T-JS3 a changed JS suite with a CI line and no local PASS: FAIL" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_JS (the PR changed it: a CI line does not count, run it locally)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"; STUB_FILES="$S17_JS"; S17_LP="[\"$S17_JS\"]"
s17_at "$S17_HJS"
check "19 T-JS4 control: the changed JS suite with its local PASS: exit 0" "$rc" "0"
contains "19 T-JS4: counted local" "$(line17 "$out")" "[PASS] 19. suite evidence: 1 impacted, 0 from CI run -, 1 local"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_FILES="$S17_A"
s17_at "$S17_H1"
contains "19 T-JS5 a changed shell suite with a shard ran 0 and no local PASS: FAIL" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_A (the PR changed it: a CI line does not count, run it locally)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_RED"
s17_at "$S17_HJS"
contains "19 T-JS6 ran 0 in one JS artifact, ran 1 in another: FAIL" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_JS (CI ran it and it failed)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_SKIP"
s17_at "$S17_HJS"
contains "19 T-JS7 a JS skip line: tier-skipped" "$(line17 "$out")" "[PASS] 19. suite evidence: 1 impacted, 0 from CI run 555, 0 local, 1 tier-skipped: $S17_JS (CI skip)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"; STUB_RUN_HEAD_SHA="$S17_BASE"
s17_at "$S17_HJS"
contains "19 T-JS8 control: the run is at another head: FAIL" "$(line17 "$out")" "(no settled CI run (run 555 is not at ${S17_HJS:0:7}))"
notcontains "19 T-JS8 control: no JS download" "$(gh_log)" "js-suite-manifest"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"; STUB_JS_DL_FAIL=1
s17_at "$S17_HJS"
contains "19 T-JS9 a failed JS download: FAIL naming it" "$(line17 "$out")" "[FAIL] 19. suite evidence: gh run download 555 (js-suite-manifest-bun-suites) failed (rc 1: HTTP 502)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
s17_at "$S17_HJS"
contains "19 T-JS9 control: no JS artifact at all reads as no proof" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_JS (no ran-0 row in run 555)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"
s17_at "$S17_H1"
check "19 T-JS10 control: every suite has a shell ran 0: exit 0" "$rc" "0"
notcontains "19 T-JS10 control: no JS download" "$(gh_log)" "js-suite-manifest"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"; STUB_FILES_FAIL=1
s17_at "$S17_HJS"
contains "19 T-JS11 an unreadable PR file list: FAIL" "$(line17 "$out")" "[FAIL] 19. suite evidence: cannot read the PR's file list"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"; STUB_FILES="$S17_JS"; S17_RS="[\"$S17_JS\"]"
s17_at "$S17_HJS"
check "19 T-JS12 control: a changed suite with a ruled SKIP: exit 0" "$rc" "0"
contains "19 T-JS12: named in the ruled list" "$(line17 "$out")" "1 ruled SKIP: $S17_JS"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_FILES="$S17_A"; STUB_BODY="${GREEN_BODY}Local suites: $S17_A\n"
s17_at "$S17_H1"
contains "19 T-JS12 control: a changed suite on a Local suites line: the Local suites reason" "$(line17 "$out")" "$S17_A (Local suites line, no local PASS)"
notcontains "19 T-JS12: not the changed reason" "$(line17 "$out")" "the PR changed it"
s17_clear; STUB_FILES_FAIL=1
s17_at "$S17_BASE"
contains "19 T-JS13 control: 0 impacted with an unreadable file list: PASS" "$(line17 "$out")" "[PASS] 19. suite evidence: 0 impacted, nothing to prove"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"
s17_at "$S17_HMIX"
contains "19 T-JS14 one shell suite unproven, the JS suite proven: FAIL on the shell suite" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_B (no ran-0 row in run 555)"
contains "19 T-JS14: the JS note prints under the FAIL" "$out" "       $S17_JSN"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"; STUB_JOBS="failure|bun-suites (ubuntu-latest)
success|shell-unit (ubuntu-latest)"
s17_at "$S17_HJS"
contains "19 T-JS15 ran 0 from a job that failed: FAIL" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_JS (CI job bun-suites did not succeed)"
notcontains "19 T-JS15: no JS note" "$out" "note: from JS manifests"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"; STUB_JOBS="success|bun-suites (ubuntu-latest)
success|shell-unit (ubuntu-latest)"
s17_at "$S17_HJS"
check "19 T-JS16 the same, the job succeeded: exit 0" "$rc" "0"
contains "19 T-JS16: the jobs of the picked run are read" "$(gh_log)" "actions/runs/555/jobs"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"; STUB_JOBS_FAIL=1
s17_at "$S17_HJS"
contains "19 T-JS17 an unreadable jobs list: FAIL naming the read" "$(line17 "$out")" "[FAIL] 19. suite evidence: gh api actions/runs/555/jobs failed (rc 1: HTTP 502)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"; STUB_JOBS="success|shell-unit (ubuntu-latest)
success|bun-suites-extra (ubuntu-latest)"
s17_at "$S17_HJS"
contains "19 T-JS18 a manifest whose job is not in the run: no proof" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_JS (CI job bun-suites did not succeed)"
S17_JSM_MX="$tmp/s17-jsm-mx"; s17_js_man "$S17_JSM_MX" 555 node-suites-himmel-gh "ran 0 $S17_JS"; s17_js_man "$S17_JSM_MX" 555 node-suites-jira "ran 0 scripts/lib/other.test.mjs"
S17_JSM_MXR="$tmp/s17-jsm-mxr"; s17_js_man "$S17_JSM_MXR" 555 node-suites-jira "ran 0 $S17_JS"; s17_js_man "$S17_JSM_MXR" 555 node-suites-himmel-gh "ran 0 scripts/lib/other.test.mjs"
S17_JOBS_MX="failure|node-suites (jira)
success|node-suites (himmel-gh, plugins/himmel-gh)
success|shell-unit (ubuntu-latest)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_MX"; STUB_JOBS="$S17_JOBS_MX"
s17_at "$S17_HJS"
check "19 T-JS19 a matrix package green, another red: the green package's suite is proven" "$rc" "0"
contains "19 T-JS19: from the green package" "$out" "       $S17_JSN"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_JS_MANIFEST_DIR="$S17_JSM_MXR"; STUB_JOBS="$S17_JOBS_MX"
s17_at "$S17_HJS"
contains "19 T-JS19 the suite only in the red package: no proof" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_JS (CI job node-suites-jira did not succeed)"
s17_clear

fi

if [ "$part" = 3 ]; then
S17_CHANGED="(the PR changed it: a CI line does not count, run it locally)"
git -C "$S17R" checkout -q -f "$S17_BASE"
mkdir -p "$S17R/scripts/ci" "$S17R/scripts/qa/models" "$S17R/scripts/pathfile" "$S17R/scripts/model"
printf '^scripts/trustlisted/\n^scripts/lib/s17-lib\n' > "$S17R/scripts/ci/ci-trust-paths.txt"
printf '^scripts/corefile/\n' > "$S17R/scripts/ci/ci-trust-paths-core.txt"
printf '^scripts/pathfile/\n' > "$S17R/scripts/ci/core-paths.txt"
printf '{"models":[{"id":"m","synced":{"blobs":[{"path":"scripts/model/covered.txt"}]},"sha256":[{"path":"scripts/qa/models/m.tla","sha256":"0"}],"replay":[{"cmd":["bash","%s"]}]},{"id":"solo","synced":{"blobs":[]},"sha256":[{"path":"scripts/qa/models/solo.tla","sha256":"0"}],"replay":[]}]}\n' "$S17_A" > "$S17R/scripts/qa/model-registry.json"
printf 'a\n' > "$S17R/scripts/qa/models/m.tla"
printf 'a\n' > "$S17R/scripts/qa/models/solo.tla"
printf 'a\n' > "$S17R/scripts/pathfile/a.txt"
printf 'a\n' > "$S17R/scripts/model/covered.txt"
git -C "$S17R" add -A
git -C "$S17R" commit -q -m "chore: the lists"
S17_GB=$(git -C "$S17R" rev-parse HEAD)
git -C "$S17R" push -q origin HEAD:refs/heads/main
s17_gh_head() {
    local f
    git -C "$S17R" checkout -q -f "$S17_GB"
    for f in "$@"; do printf '# changed\n' >> "$S17R/$f"; done
    git -C "$S17R" commit -q -a -m "test: change the suite"
    git -C "$S17R" rev-parse HEAD
}
S17_HG=$(s17_gh_head "$S17_A")
S17_HGCORE=$(s17_gh_head "$S17_A" scripts/pathfile/a.txt)
S17_HGMODEL=$(s17_gh_head "$S17_A" scripts/model/covered.txt)
S17_HGJS=$(s17_gh_head "$S17_JS")
git -C "$S17R" checkout -q -f "$S17_GB"
git -C "$S17R" mv scripts/pathfile/a.txt scripts/moved.txt
printf '# changed\n' >> "$S17R/$S17_A"
git -C "$S17R" commit -q -a -m "test: move a file away"
S17_HGMOVE=$(git -C "$S17R" rev-parse HEAD)
S17_MAN_SKIPA="$tmp/s17-man-skipa"; s17_man "$S17_MAN_SKIPA" "skip $S17_A" "ran 0 $S17_B"
S17_MAN_B="$tmp/s17-man-b"; s17_man "$S17_MAN_B" "ran 0 $S17_B"
S17_MAN_ARED="$tmp/s17-man-ared"; s17_man "$S17_MAN_ARED" "ran 1 $S17_A"

s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; STUB_FILES="$S17_A"
s17_at "$S17_HG"
contains "19 WB a touched suite, green at GitHub at the head, no listed file: point 12 says no" "$out" "TRUST-PATH: no"
contains "19 WB a touched suite, green at GitHub at the head, no listed file: passes" "$(line17 "$out")" "[PASS] 19. suite evidence: 1 impacted, 1 from CI run 555, 0 local"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; STUB_FILES="$S17_A
scripts/lib/s17-lib.sh"
s17_at "$S17_HG"
contains "19 WB the same with a trust file: point 12 says yes" "$out" "TRUST-PATH: yes"
contains "19 WB the same with a trust file: refused" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_A $S17_CHANGED"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; STUB_FILES="$S17_A"; STUB_TRUST_LIST_FAIL=1
s17_at "$S17_HG"
notcontains "19 WB an unreadable trust list: point 12 says nothing" "$out" "TRUST-PATH: no"
contains "19 WB an unreadable trust list: refused" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_A $S17_CHANGED"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; STUB_FILES="$S17_A
scripts/pathfile/a.txt"
s17_at "$S17_HGCORE"
contains "19 WB the same with a core file: point 12 says no" "$out" "TRUST-PATH: no"
contains "19 WB the same with a core file: refused" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_A $S17_CHANGED"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; STUB_FILES="$S17_A
scripts/pathfile/a.txt"; S17_LP="[]"; S17_RS="[]"
s17_at "$S17_HGCORE"
contains "19 WB the same with a bare SKIP recorded: refused by name" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_A $S17_CHANGED"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; STUB_FILES="$S17_A
scripts/pathfile/a.txt"; S17_LP="[]"; S17_RS="[\"$S17_A\"]"
s17_at "$S17_HGCORE"
contains "19 WB the same with the ruled SKIP: passes and names it" "$(line17 "$out")" "[PASS] 19. suite evidence: 1 impacted, 0 from CI run -, 0 local, 1 ruled SKIP: $S17_A"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; STUB_FILES="$S17_A
scripts/moved.txt"
s17_at "$S17_HGMOVE"
contains "19 WB the same with a core file moved away: refused" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_A $S17_CHANGED"
s17_result() {
    local id=${3:-m}
    mkdir -p "$S17R/.git/qa-replay"
    jq -n --arg h "$1" --arg b "$(git -C "$S17R" merge-base refs/remotes/origin/main "$1")" --arg k "$(git -C "$S17R" rev-parse refs/remotes/origin/main:scripts/qa/model-registry.json)" --arg id "$id" \
        '{v: 1, head: $h, base: $b, key: $k, models: [{id: $id, verdict: "CLEAR-BOUNDED", reason: "", infra: null, started: true, file: null}]}' |
        jq "${2:-.}" > "$S17R/.git/qa-replay/$1.json"
}
rm -rf "$S17R/.git/qa-replay"
s17_result "$S17_HGMODEL"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; STUB_FILES="$S17_A
scripts/model/covered.txt"
s17_at "$S17_HGMODEL"
contains "19 MR a covered change that touches the replayed suite, green at GitHub: passes" "$(line17 "$out")" "[PASS] 19. suite evidence: 1 impacted, 1 from CI run 555, 0 local"
S17_HMR=$(s17_gh_head scripts/model/covered.txt scripts/lib/s17-lib.sh)
S17_HNOMR=$(s17_gh_head scripts/lib/s17-lib.sh)
S17_OWED="1 suite(s) proven nowhere: $S17_A (the model m replays it for a changed source and run 555 has no ran-0 row for it)"
S17_HMF=$(s17_gh_head scripts/qa/models/m.tla scripts/lib/s17-lib.sh)
S17_HSOLO=$(s17_gh_head scripts/qa/models/solo.tla)
S17_NONE="the model run of ${S17_HMR:0:7} has no result that counts: m: no result is kept for this version"
S17_ASK="run pr-check-prepublish.sh check --tests github again on the branch, with PREPUBLISH_LEFT_OUT on boat"
s17_model_row() {
    s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
    s17_result "$S17_HMR" "$2"
    s17_at "$S17_HMR"
    contains "$1" "$(line17 "$out")" "$3"
}
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
s17_at "$S17_HMR"
contains "19 MR green suites and no kept result: refused, the models are named" "$(line17 "$out")" "$S17_NONE"
contains "19 MR green suites and no kept result: the command is named" "$out" "$S17_ASK"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_SKIPA"; S17_RS="[\"$S17_A\"]"
s17_at "$S17_HMR"
contains "19 MR R11 a ruled SKIP for the replayed suite and no result: still refused" "$(line17 "$out")" "$S17_NONE"
contains "19 MR R11 and only Yotam can make an exception" "$out" "only Yotam can make an exception"
s17_model_row "19 MR a result of another version: refused" '.head = "1111111111111111111111111111111111111111"' "the kept result is for another version"
s17_model_row "19 MR a result of another merge base: refused" '.base = "1111111111111111111111111111111111111111"' "the kept result is for another merge base"
s17_model_row "19 MR a result of another registry: refused" '.key = "1111111111111111111111111111111111111111"' "the kept result is for another model registry"
s17_model_row "19 MR a result without the covering model: refused, the model is named" '.models[0].id = "other"' "m: the kept result has no answer for it"
s17_model_row "19 MR a CONFIRMED result: refused, the model is named" '.models[0].verdict = "CONFIRMED"' "m: CONFIRMED"
for s17_infra in java-absent jar-absent jar-mismatch tlc-error tlc-incomplete model-absent model-mismatch; do
    s17_model_row "19 MR $s17_infra: refused, model and reason are named" ".models[0] |= (.infra = \"$s17_infra\" | .verdict = \"INCONCLUSIVE\")" "m: it did not run: $s17_infra"
done
s17_model_row "19 MR a time-out before TLC started: refused" '.models[0] |= (.infra = "tlc-timeout" | .started = false | .verdict = "INCONCLUSIVE")' "m: it did not run: tlc-timeout"
s17_model_row "19 MR control: a time-out of a model that TLC had started: passes" '.models[0] |= (.infra = "tlc-timeout" | .verdict = "INCONCLUSIVE")' "[PASS] 19."
s17_model_row "19 MR a result without a verdict: refused" 'del(.models[0].verdict)' "m: it did not run: the answer has no known verdict"
s17_model_row "19 MR a result with an unknown verdict: refused" '.models[0].verdict = "PASS"' "m: it did not run: the answer has no known verdict"
for s17_verdict in INCONCLUSIVE MODEL-ONLY PREEXISTING CLEAR-BOUNDED; do
    s17_model_row "19 MR control: a counted $s17_verdict result: passes" ".models[0].verdict = \"$s17_verdict\"" "[PASS] 19."
done
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
printf 'not json\n' > "$S17R/.git/qa-replay/$S17_HMR.json"
s17_at "$S17_HMR"
contains "19 MR a result that cannot be read: refused, the reason is named" "$(line17 "$out")" "m: the kept result cannot be read"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
mkdir -p "$tmp/s17-nopaste" && printf '#!/usr/bin/env bash\n[ "$*" != "-sd , -" ] || exit 1\nexec %q "$@"\n' "$(command -v paste)" > "$tmp/s17-nopaste/paste" && chmod +x "$tmp/s17-nopaste/paste"
PATH="$tmp/s17-nopaste:$PATH" s17_at "$S17_HMR"
contains "19 MR the covering models cannot be listed: refused, never taken for none" "$(line17 "$out")" "cannot list the models that cover"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
mkdir -p "$tmp/s17-nocut" && printf '#!/usr/bin/env bash\ncase "$*" in "-f 1 "*/replayed) exit 1 ;; esac\nexec %q "$@"\n' "$(command -v cut)" > "$tmp/s17-nocut/cut" && chmod +x "$tmp/s17-nocut/cut"
PATH="$tmp/s17-nocut:$PATH" s17_at "$S17_HMR"
contains "19 MR the first step of that list fails: refused too" "$(line17 "$out")" "cannot list the models that cover"
s17_result "$S17_HMR"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_SKIPA"
mkdir -p "$tmp/s17-noawk" && printf '#!/usr/bin/env bash\ncase "$*" in *source*print*/replayed) exit 1 ;; esac\nexec %q "$@"\n' "$(command -v awk)" > "$tmp/s17-noawk/awk" && chmod +x "$tmp/s17-noawk/awk"
PATH="$tmp/s17-noawk:$PATH" s17_at "$S17_HMR"
contains "19 MR the suites a CI skip does not clear cannot be listed: refused" "$(line17 "$out")" "cannot list the suites a CI skip does not clear"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_SKIPA"
s17_result "$S17_HMF"
s17_at "$S17_HMF"
contains "19 MR control: only a model file of this repository changed, counted result, no line for the model's suites: passes" "$(line17 "$out")" "1 tier-skipped: $S17_A (CI skip)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
s17_at "$S17_HSOLO"
contains "19 MR a model without suites, a file under scripts/qa/models, no result: refused, the model is named" "$(line17 "$out")" "solo: no result is kept for this version"
s17_result "$S17_HSOLO" . solo
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
s17_at "$S17_HSOLO"
contains "19 MR control: the same with a counted result: passes" "$(line17 "$out")" "[PASS] 19."
s17_result "$S17_HMR"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
s17_at "$S17_HMR"
contains "19 MR control: a replayed suite that GitHub ran green: passes" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 2 from CI run 555, 0 local"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_SKIPA"
s17_at "$S17_HMR"
contains "19 MR a replayed suite that GitHub skipped: refused, suite and model are named" "$(line17 "$out")" "$S17_OWED"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_B"; s17_tier "$S17_A" local
s17_at "$S17_HMR"
contains "19 MR a replayed suite of the tier local without a line from GitHub: refused, suite and model are named" "$(line17 "$out")" "$S17_OWED"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_SKIPA"; S17_LP="[\"$S17_A\"]"
s17_at "$S17_HMR"
contains "19 MR control: the same with a pass from a test machine: passes" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 1 from CI run 555, 1 local"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_SKIPA"; S17_RS="[\"$S17_A\"]"
s17_at "$S17_HMR"
contains "19 MR control: the same with a ruled SKIP: passes and names it" "$(line17 "$out")" "1 ruled SKIP: $S17_A"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_SKIPA"
s17_at "$S17_HNOMR"
contains "19 MR control: the same skip for a change that no model covers: passes" "$(line17 "$out")" "1 tier-skipped: $S17_A (CI skip)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"; STUB_FILES="$S17_A"; STUB_RUN_HEAD_SHA="$S17_GB"
s17_at "$S17_HG"
contains "19 WB green at another head: refused" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_A (no settled CI run (run 555 is not at ${S17_HG:0:7}))"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_SKIPA"; STUB_FILES="$S17_A"
s17_at "$S17_HG"
contains "19 WB a touched suite with only a CI skip line: refused" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_A (the PR changed it and run 555 has no ran-0 row for it)"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_ARED"; STUB_FILES="$S17_A"
s17_at "$S17_HG"
contains "19 WB a touched suite that GitHub ran red: refused" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_A (CI ran it and it failed)"
for s17_t in daily local quarantine; do
    s17_clear; STUB_MANIFEST_DIR="$S17_MAN_B"; STUB_FILES="$S17_A"; s17_tier "$S17_A" "$s17_t"
    s17_at "$S17_HG"
    contains "19 WB a touched suite of tier $s17_t with no ran-0 row: refused" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_A (the PR changed it and run 555 has no ran-0 row for it)"
done
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_B"; STUB_JS_MANIFEST_DIR="$S17_JSM_OK"; STUB_FILES="$S17_JS"
s17_at "$S17_HGJS"
contains "19 WB a touched JS suite with ran 0 in a JS manifest: passes" "$(line17 "$out")" "[PASS] 19. suite evidence: 1 impacted, 1 from CI run 555, 0 local"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_B"; STUB_JS_MANIFEST_DIR="$S17_JSM_SKIP"; STUB_FILES="$S17_JS"
s17_at "$S17_HGJS"
contains "19 WB a touched JS suite with only a skip line: refused" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_JS (the PR changed it and run 555 has no ran-0 row for it)"
s17_clear


# shellcheck source=scripts/lib/signed-yes-fixture.sh
. "$HERE/../../lib/signed-yes-fixture.sh"
S17_YB="feat/${kpl}-100-thing"
S17_HGTRUST=$(s17_gh_head "$S17_A" scripts/lib/s17-lib.sh)
git -C "$S17R" checkout -q -B "$S17_YB"
sy_setup "$(cd "$HERE/../../.." && pwd)" "$S17R"
trap 'sy_gone; rm -rf "$tmp"' EXIT
: > "$S17R/.git/cr-critic-scores.jsonl"
SY_BRANCH=$S17_YB; export SY_BRANCH
sy_author; check "19 PR set-up: the branch has an author" "$?" 0
S17_AUTHOR=$(cat "$S17R/.git/cr-critic-scores.jsonl")
git -C "$S17R" checkout -q --detach
s17_yes_at() {
    S17_ROWS_PRE=$S17_AUTHOR; STUB_FILES="$S17_A
$2"
    RUN_HOME="$SY_HOME" RUN_LAUNCH_CACHE="$SY/cache"
    export "${SY_ENV[@]}"
    s17_at "$1"
    unset "${SY_ENV[@]%%=*}" RUN_HOME RUN_LAUNCH_CACHE
}
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
s17_yes_at "$S17_HGTRUST" scripts/lib/s17-lib.sh
contains "19 PR3 a trust file without a judge's yes: point 12 says yes" "$out" "TRUST-PATH: yes"
contains "19 PR3 a trust file without a judge's yes: refused" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_A $S17_CHANGED"
sy_yes pr1 "$S17_HGTRUST" "$S17_YB" "$PR"; check "19 PR1 set-up: a signed yes" "$?" 0
sy_yes pr2 "$S17_HGCORE" "$S17_YB" "$PR"; check "19 PR2 set-up: a signed yes" "$?" 0
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"
s17_yes_at "$S17_HGTRUST" scripts/lib/s17-lib.sh
contains "19 PR1 the same with the yes for this pull request: passes" "$(line17 "$out")" "[PASS] 19. suite evidence: 2 impacted, 2 from CI run 555, 0 local"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_A"
s17_yes_at "$S17_HGCORE" scripts/pathfile/a.txt
contains "19 PR2 a core file with the yes: passes" "$(line17 "$out")" "[PASS] 19. suite evidence: 1 impacted, 1 from CI run 555, 0 local"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_RUN_HEAD_SHA="$S17_GB"
s17_yes_at "$S17_HGTRUST" scripts/lib/s17-lib.sh
contains "19 PR4 the yes, green at another head: refused" "$(line17 "$out")" "(no settled CI run (run 555 is not at ${S17_HGTRUST:0:7}))"
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_SKIPA"
s17_yes_at "$S17_HGTRUST" scripts/lib/s17-lib.sh
contains "19 PR4 the yes, only a skip line: refused" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_A ("
s17_clear; STUB_MANIFEST_DIR="$S17_MAN_AB"; STUB_TRUST_LIST_FAIL=1
s17_yes_at "$S17_HGTRUST" scripts/lib/s17-lib.sh
contains "19 PR4 the yes, point 12 says nothing: refused" "$(line17 "$out")" "1 suite(s) proven nowhere: $S17_A $S17_CHANGED"
s17_clear
sy_gone
fi

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
