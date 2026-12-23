#!/usr/bin/env bash
# scripts/cr/test-critic-panel-triviality.sh -- triviality-gate wiring.
# Proves the panel drops the PAID tier when the diff classifies 'trivial', keeps
# both tiers on a nontrivial diff, honors CR_TRIVIALITY_OVERRIDE=full, and does
# NOT apply the gate in --check mode. The member seam is CRITIC_FIRST_PASS
# (stubbed, records every invoked model). Bash 3.2 safe.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

unset CR_PROFILE CRITIC_PANEL_TIERS CR_TRIVIALITY_OVERRIDE CR_REQUIRE_CROSS_MODEL \
    CRITIC_LEDGER_APPEND CR_LEDGER CRITIC_FIRST_PASS CRITICS_JSON \
    CRITIC_PARALLEL CRITIC_TIMEOUT_SECS CRITIC_PANEL_TOTAL_TIMEOUT_SECS \
    CRITIC_PANEL_STARTED_AT 2>/dev/null || true

HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/../lib/timeout-bin.sh"
PANEL="$HERE/critic-panel.sh"
tmp="$(mktemp -d -t critic-panel-triviality-test.XXXXXX)"
# shellcheck disable=SC2064
trap "rm -rf $tmp" EXIT
mkdir -p "$tmp/home"
export HOME="$tmp/home" HIMMEL_POLICY_FOLLOWS_HOME=1
git init -q --bare -b main "$tmp/origin"
git clone -q "$tmp/origin" "$tmp/work"
cd "$tmp/work" || exit 1
mkdir -p scripts/ci
echo '^scripts/evidence/' > scripts/ci/ci-trust-paths.txt
git add scripts
git -c user.name=fixture -c user.email=fixture commit -qm base
git push -q origin main
fails=0
_skips=0
LEDGER_NOOP="$tmp/ledger-noop.sh"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$LEDGER_NOOP"
chmod +x "$LEDGER_NOOP"
export CRITIC_LEDGER_APPEND="$LEDGER_NOOP"

check() {
    if [ "$2" = "$3" ]; then
        echo "ok - $1"
    else
        echo "FAIL - $1: got [$2] want [$3]"
        fails=$((fails + 1))
    fi
}

check_contains() {
    if grepq "$2" -F -- "$3"; then
        echo "ok - $1"
    else
        echo "FAIL - $1: expected to contain [$3]"
        fails=$((fails + 1))
    fi
}

skip() {
    echo "SKIP - $1"
    _skips=$((_skips + 1))
}

FREE_MODEL="vendor/free-model"
PAID_MODEL="vendor/paid-model"
JSON="$tmp/critics-tg.json"
printf '{"panel":[
  {"slug":"freecrit","model":"%s","provider":"test","tier":"free"},
  {"slug":"paidcrit","model":"%s","provider":"test","tier":"paid"}
]}' "$FREE_MODEL" "$PAID_MODEL" > "$JSON"

STUB="$tmp/stub-cfp.sh"
cat > "$STUB" <<'EOS'
#!/usr/bin/env bash
set -uo pipefail
model=""
slug=""
while [ $# -gt 0 ]; do
    case "$1" in
        --model) model="$2"; shift 2 ;;
        --slug)  slug="$2";  shift 2 ;;
        --perspective-file) shift 2 ;;
        *) shift ;;
    esac
done
cat >/dev/null
[ -n "${TG_CAPTURE:-}" ] && printf '%s\n' "$model" >> "$TG_CAPTURE"
printf '# %s First-Pass Review\n\n' "$slug"
printf '## Critical Issues (0 found)\n\n'
printf '## Important Issues (0 found)\n\n'
printf '## Suggestions (0 found)\n'
exit 0
EOS
chmod +x "$STUB"

TRIVIAL_DIFF='diff --git a/src/foo.py b/src/foo.py
--- a/src/foo.py
+++ b/src/foo.py
@@ -1,1 +1,2 @@
 existing
+one line'

NONTRIVIAL_DIFF='diff --git a/src/foo.py b/src/foo.py
--- a/src/foo.py
+++ b/src/foo.py
@@ -1,1 +1,4 @@
 existing
+a
+b
+c'

run_case() {
    _d="$1"; _o="$2"; _e="$3"; _c="$4"
    : > "$_c"
    printf '%s' "$_d" | CRITICS_JSON="$JSON" CRITIC_FIRST_PASS="$STUB" \
        TG_CAPTURE="$_c" bash "$PANEL" >"$_o" 2>"$_e"
}

CR_PROFILE="free,paid" run_case "$TRIVIAL_DIFF" "$tmp/out1" "$tmp/err1" "$tmp/cap1"
out1="$(cat "$tmp/out1")"; err1="$(cat "$tmp/err1")"
check "1: free member invoked" "$(grep -cF -- "$FREE_MODEL" "$tmp/cap1")" "1"
check "1: paid member NOT invoked" "$(grep -cF -- "$PAID_MODEL" "$tmp/cap1")" "0"
check_contains "1: skip line names verdict + override hint" "$err1" \
    "triviality-gate verdict=trivial (one-liner) - paid tier skipped (CR_TRIVIALITY_OVERRIDE=full to force)"
check_contains "1: only the free member responded (1/1)" "$out1" "(1/1 critics responded)"

CR_PROFILE="free,paid" run_case "$NONTRIVIAL_DIFF" "$tmp/out2" "$tmp/err2" "$tmp/cap2"
out2="$(cat "$tmp/out2")"; err2="$(cat "$tmp/err2")"
check "2: free member invoked" "$(grep -cF -- "$FREE_MODEL" "$tmp/cap2")" "1"
check "2: paid member invoked" "$(grep -cF -- "$PAID_MODEL" "$tmp/cap2")" "1"
check "2: NO triviality skip line" "$(printf '%s\n' "$err2" | grep -cF 'triviality-gate verdict=trivial')" "0"
check_contains "2: both members responded (2/2)" "$out2" "(2/2 critics responded)"

CR_PROFILE="free,paid" CR_TRIVIALITY_OVERRIDE=full \
    run_case "$TRIVIAL_DIFF" "$tmp/out3" "$tmp/err3" "$tmp/cap3"
out3="$(cat "$tmp/out3")"; err3="$(cat "$tmp/err3")"
check "3: free member invoked" "$(grep -cF -- "$FREE_MODEL" "$tmp/cap3")" "1"
check "3: paid member invoked (override forces full panel)" "$(grep -cF -- "$PAID_MODEL" "$tmp/cap3")" "1"
check "3: NO triviality skip line under override=full" "$(printf '%s\n' "$err3" | grep -cF 'triviality-gate verdict=trivial')" "0"
check_contains "3: both members responded (2/2)" "$out3" "(2/2 critics responded)"

CHK_INVOKE="$tmp/chk-invoke.sh"
cat > "$CHK_INVOKE" <<'EOS'
#!/usr/bin/env bash
m=""
while [ $# -gt 0 ]; do case "$1" in --model) m="$2"; shift 2;; --prompt-file) shift 2;; *) shift;; esac; done
printf 'ok\n'; exit 0
EOS
chmod +x "$CHK_INVOKE"

if [ -n "$_TIMEOUT_BIN" ]; then
    chk_out="$(CR_PROFILE="free,paid" CRITICS_JSON="$JSON" CRITIC_INVOKE="$CHK_INVOKE" \
        "$_TIMEOUT_BIN" 15 bash "$PANEL" --check --all-tiers </dev/null 2>&1)"; chk_rc=$?
    check "4: --check terminates (not 124 timeout)" "$([ "$chk_rc" != "124" ] && echo ok)" "ok"
    check_contains "4: --check --all-tiers reaches the paid row (gate not applied)" "$chk_out" "row paidcrit: dead (no launcher for provider 'test')"
    check "4: --check emits NO triviality skip line" "$(printf '%s\n' "$chk_out" | grep -cF 'triviality-gate')" "0"
else
    skip "4: no timeout binary"
    skip "4: no timeout binary"
    skip "4: no timeout binary"
fi

PAID_ONLY_JSON="$tmp/critics-paidonly.json"
printf '{"panel":[{"slug":"paidcrit","model":"%s","provider":"test","tier":"paid"}]}' \
    "$PAID_MODEL" > "$PAID_ONLY_JSON"
: > "$tmp/cap5"
printf '%s' "$TRIVIAL_DIFF" | CR_PROFILE=paid CR_REQUIRE_CROSS_MODEL=0 CRITICS_JSON="$PAID_ONLY_JSON" \
    CRITIC_FIRST_PASS="$STUB" TG_CAPTURE="$tmp/cap5" bash "$PANEL" >"$tmp/out5" 2>"$tmp/err5"
rc5=$?
err5="$(cat "$tmp/err5")"
check "5: paid-only + trivial, cross-model unset -> exit 0" "$rc5" "0"
check "5: exactly ONE member invoked" "$(grep -c . "$tmp/cap5")" "1"
check_contains "5: says why it kept a critic" "$err5" "keeping exactly ONE external critic"
check_contains "5: the surviving critic answered" "$(cat "$tmp/out5")" "(1/1 critics responded)"
check "5: NO paid-tier-skipped line (the strip is total, not partial)" \
    "$(printf '%s\n' "$err5" | grep -cF 'paid tier skipped')" "0"

PAID2_MODEL="vendor/paid-model-2"
JSON2="$tmp/critics-tg2.json"
printf '{"panel":[
  {"slug":"paidcrit","model":"%s","provider":"test","tier":"paid"},
  {"slug":"paidcrit2","model":"%s","provider":"test","tier":"paid"}
]}' "$PAID_MODEL" "$PAID2_MODEL" > "$JSON2"

run_case2() {
    _d="$1"; _o="$2"; _e="$3"; _c="$4"
    : > "$_c"
    printf '%s' "$_d" | CRITICS_JSON="$JSON2" CRITIC_FIRST_PASS="$STUB" \
        TG_CAPTURE="$_c" bash "$PANEL" >"$_o" 2>"$_e"
}

CR_PROFILE="paid" CR_REQUIRE_CROSS_MODEL=1 \
    run_case2 "$TRIVIAL_DIFF" "$tmp/out6" "$tmp/err6" "$tmp/cap6"
rc6=$?
CR_PROFILE=paid run_case2 "${NONTRIVIAL_DIFF//src\/foo.py/test-foo.sh}" "$tmp/outT" "$tmp/errT" "$tmp/capT"
check "test-only keeps one paid critic" "$(grep -c . "$tmp/capT")" 1

out6="$(cat "$tmp/out6")"; err6="$(cat "$tmp/err6")"
check "6: panel does NOT degrade to claude-only" "$rc6" "0"
check "6: exactly ONE critic ran" "$(grep -c . "$tmp/cap6")" "1"
check_contains "6: says why it kept a critic" "$err6" "keeping exactly ONE external critic"
check_contains "6: names the cap it applied" "$err6" "panel capped to 1 critic"
check_contains "6: the surviving critic answered" "$out6" "(1/1 critics responded)"
check_contains "6: dropped critic reported keep-one-skipped" "$err6" \
    "panel-availability: paidcrit2 unavailable (trivial-diff keep-one cap) reason=keep-one-skipped"
check "6: dropped critic never actually consulted (no ok line)" \
    "$(printf '%s\n' "$err6" | grep -cF 'panel-availability: paidcrit2 ok')" "0"

LEDGER6="$tmp/ledger6.jsonl"
: > "$LEDGER6"
: > "$tmp/cap6c"
printf '%s' "$TRIVIAL_DIFF" | CR_PROFILE="paid" CR_REQUIRE_CROSS_MODEL=1 \
    CR_LEDGER="$LEDGER6" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$JSON2" CRITIC_FIRST_PASS="$STUB" TG_CAPTURE="$tmp/cap6c" \
    bash "$PANEL" >"$tmp/out6c" 2>"$tmp/err6c"
rc6c=$?
ledger6_summary="$(python3 - "$LEDGER6" <<'PYEOF'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
avail = [r for r in rows if r.get('kind') == 'avail']
p2 = [r for r in avail if r.get('model') == 'paidcrit2']
print('avail=' + str(len(avail)))
print('ok=' + str(sum(r.get('status') == 'ok' for r in avail)))
print('p2-count=' + str(len(p2)))
print('p2-status=' + (p2[0].get('status', '') if p2 else 'MISSING'))
print('p2-reason=' + (p2[0].get('reason', '') if p2 else 'MISSING'))
PYEOF
)"
check "6c: panel exit code unaffected" "$rc6c" "0"
check "6c: 2 avail rows (1 real responder + 1 keep-one-skipped)" \
    "$(printf '%s\n' "$ledger6_summary" | sed -n 's/^avail=//p')" "2"
check "6c: the 1 real responder is still ok" "$(printf '%s\n' "$ledger6_summary" | sed -n 's/^ok=//p')" "1"
check "6c: exactly one paidcrit2 avail row (not double-counted)" \
    "$(printf '%s\n' "$ledger6_summary" | sed -n 's/^p2-count=//p')" "1"
check "6c: paidcrit2 row is unavailable" "$(printf '%s\n' "$ledger6_summary" | sed -n 's/^p2-status=//p')" "unavailable"
check "6c: paidcrit2 reason is keep-one-skipped (NOT an exhaustion class)" \
    "$(printf '%s\n' "$ledger6_summary" | sed -n 's/^p2-reason=//p')" "keep-one-skipped"

CR_PROFILE="paid" CR_REQUIRE_CROSS_MODEL=0 \
    run_case2 "$TRIVIAL_DIFF" "$tmp/out7" "$tmp/err7" "$tmp/cap7"
rc7=$?
check "7: cross-model unset keeps one critic (rc 0)" "$rc7" "0"
check "7: exactly one critic was spent" "$(grep -c . "$tmp/cap7")" "1"

CR_PROFILE="paid" CR_REQUIRE_CROSS_MODEL=1 \
    run_case2 "$NONTRIVIAL_DIFF" "$tmp/out8" "$tmp/err8" "$tmp/cap8"
check "8: nontrivial diff still runs the whole paid panel" "$(grep -c . "$tmp/cap8")" "2"

if [ "$fails" -eq 0 ]; then
    if [ "$_skips" -gt 0 ]; then
        echo "ALL PASS ($_skips skipped)"
    else
        echo "ALL PASS"
    fi
else
    echo "$fails FAILED"
    exit 1
fi
