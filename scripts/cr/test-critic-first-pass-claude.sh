#!/usr/bin/env bash
# test-critic-first-pass-claude.sh — the Claude critic row.
# critic-first-pass.sh routes a claude-api / claude-subscription provider to the
# official claude binary instead of hermes. Fakes record argv/env/cwd; nothing
# here reaches a network or spends.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
CFP="$REPO/scripts/cr/critic-first-pass.sh"
PASS=0; FAIL=0
W="$(mktemp -d -t cfp-claude-test.XXXXXX)" || { echo "FAIL - mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
ok() { PASS=$((PASS+1)); echo "ok - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$2' got '$3'"; fi; }
has() { if grep -qF -- "$2" "$3" 2>/dev/null; then ok "$1"; else bad "$1: '$2' not in $3"; fi; }
hasnt() { if grep -qE -- "$2" "$3" 2>/dev/null; then bad "$1: /$2/ found in $3"; else ok "$1"; fi; }

# throwaway HOME: bank-preflight, the ledger and the registry never touch the real ones
export HOME="$W/home" HIMMEL_FLOW_RUNS_LEDGER="$W/flow-runs.jsonl" CR_LEDGER="$W/ledger.jsonl"
mkdir -p "$HOME"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-cfp-claude-test"}}' > "$HOME/.claude.json"
# shellcheck source=../lib/usage-cache-identity.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/usage-cache-identity.sh"
ACCT="$(current_account_hash)"
bank() { # bank <five_hour %>: a fresh usage cache at that utilization
    printf '{"account":"%s","five_hour":{"utilization":%s},"seven_day":{"utilization":20},"primaries_refreshed_at":%s}\n' "$ACCT" "$1" "$(date +%s)" > "$W/bank.json"
}
export CADENCE_USAGE_CACHE="$W/bank.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/bank-ledger.jsonl"
printf '%s\n' '#!/usr/bin/env bash' 'true' > "$W/no-fleet.sh"; chmod +x "$W/no-fleet.sh"
export FLEET_PS_CMD="$W/no-fleet.sh"

DIFF='diff --git a/foo.sh b/foo.sh
index 0000000..1111111 100644
--- a/foo.sh
+++ b/foo.sh
@@ -1,2 +1,3 @@
 line
+for i in 1 2 3; do :; done
+another line'

cat > "$W/review.txt" <<'EOF'
## Critical Issues (1 found)
- [CRITIC-1]: off-by-one in loop bound [foo.sh:3]
## Important Issues (0 found)
## Suggestions (0 found)
EOF
# the JSON envelope both fakes print: the review text rides in .result
node -e 'const fs=require("fs");process.stdout.write(JSON.stringify({type:"result",subtype:"success",is_error:false,result:fs.readFileSync(process.argv[1],"utf8"),total_cost_usd:0.1234,usage:{input_tokens:1000,output_tokens:200}}))' "$W/review.txt" > "$W/envelope.json"

# fake claude (subscription path): records argv, cwd, stdin, and the canonical env
FAKE="$W/fake-claude.sh"
cat > "$FAKE" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$REC/argv"
pwd > "$REC/cwd"
cat > "$REC/stdin"
env | grep -E '^(ANTHROPIC_|CLAUDE_CODE_USE_)' > "$REC/env" || true
cat "$ENVELOPE"
EOF
chmod +x "$FAKE"
# fake API launcher (api path): records argv/env, prints the envelope or refuses like claude-api.sh
LAUNCH="$W/fake-claude-api.sh"
cat > "$LAUNCH" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$REC/argv"
pwd > "$REC/cwd"
cat > "$REC/stdin"
printf '%s\n' "HIMMEL_API_TOOLS_SET=${HIMMEL_API_TOOLS+yes}" "HIMMEL_API_TOOLS=${HIMMEL_API_TOOLS:-}" "HIMMEL_API_KIND=${HIMMEL_API_KIND:-}" \
    "HIMMEL_API_BRANCH=${HIMMEL_API_BRANCH:-}" "HIMMEL_API_HEAD=${HIMMEL_API_HEAD:-}" "HIMMEL_API_PR=${HIMMEL_API_PR:-}" \
    "HIMMEL_API_FALLBACK=${HIMMEL_API_FALLBACK:-}" "HIMMEL_API_AUTO_REPO_DIR=${HIMMEL_API_AUTO_REPO_DIR:-}" > "$REC/env"
if [ -n "${FAKE_SUBFALLBACK:-}" ]; then
    echo "claude-api: fallback: running on the subscription (preflight PROCEED)" >&2
    cat "$ENVELOPE"; exit 0
fi
if [ -n "${FAKE_REFUSE:-}" ]; then echo "claude-api: refused: $FAKE_REFUSE" >&2; exit "${FAKE_REFUSE_RC:-2}"; fi
if [ -n "${FAKE_POLICY:-}" ]; then
    echo "claude-api: refused: $FAKE_POLICY" >&2
    echo "claude-api: policy refusal: this call was not sent, and no alert or fallback follows. Name an account (A, B, C or D) instead of auto" >&2
    exit 2
fi
[ -z "${FAKE_FAIL:-}" ] || { echo "boom" >&2; exit 1; }
[ -z "${FAKE_RC5:-}" ] || { echo "boom" >&2; exit 5; }
cat "$ENVELOPE"
EOF
chmod +x "$LAUNCH"
export ENVELOPE="$W/envelope.json" HIMMEL_CLAUDE_BIN="$FAKE" CFP_CLAUDE_API_LAUNCHER="$LAUNCH"
ALERTS="$W/critic-alerts.log"
cat > "$W/alert-rec.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$TG_NOTIFICATION_TYPE" "$TG_KIND" "$TG_MESSAGE" >> "$ALERTS"
EOF
chmod +x "$W/alert-rec.sh"
export HIMMEL_API_LANE=on CR_CRITIC_ALERT_CMD="$W/alert-rec.sh" ALERTS
export BRIDGE_ROOT="$W/bridge" HIMMEL_CONSOLE_NAME=test-chief
CHIEF_INBOX="$BRIDGE_ROOT/consoles/test-chief.md"
mkdir -p "$BRIDGE_ROOT/consoles"
alerts() { if [ -f "$ALERTS" ]; then grep -c . "$ALERTS"; else echo 0; fi; }
reset_alerts() { rm -f "$ALERTS"; : > "$CHIEF_INBOX"; }
chief_lines() { grep -c 'CRITIC-ALERT' "$CHIEF_INBOX" 2>/dev/null || true; }

fresh_rec() { REC="$W/rec.$1"; rm -rf "$REC"; mkdir -p "$REC"; export REC; }
run_cfp() { # run_cfp <provider> [extra args]; stdout -> $W/out, stderr -> $W/err
    local p="$1"; shift
    RC=0; printf '%s\n' "$DIFF" | bash "${CFP_RUN:-$CFP}" --model claude-opus-5-5 --slug claude --provider "$p" "$@" >"$W/out" 2>"$W/err" || RC=$?
}

# A readonly routing variable survives the pin: skip without leaking its scratch.
_test_native_auth_skip() {
    fresh_rec native-auth-skip; bank 10
    mkdir -p "$W/native-auth-tmp"
    printf 'readonly ANTHROPIC_TEST_PIN=fixture\n' > "$W/readonly-pin.sh"
    BASH_ENV="$W/readonly-pin.sh" TMPDIR="$W/native-auth-tmp" run_cfp claude-subscription
    check "native-auth refusal exits 5" 5 "$RC"
    has "native-auth refusal reaches the skip branch" "native auth pin could not clear" "$W/err"
    check "native-auth refusal prints no review" "" "$(cat "$W/out")"
    check "native-auth refusal does not launch claude" no "$([ -e "$REC/argv" ] && echo yes || echo no)"
    check "native-auth refusal removes the critic scratch directory" "" "$(find "$W/native-auth-tmp" -name 'prim.*' -type d -print)"
}

if [ "${1:-}" = --native-auth-skip ]; then
    _test_native_auth_skip
    echo "pass=$PASS fail=$FAIL"
    [ "$FAIL" -eq 0 ]; exit "$?"
fi

row="$(node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.stdout.write(j.panel.some(r=>r.slug==="claude")?"PRESENT":"none")' "$REPO/scripts/cr/critics.json")"
check "0 critics.json has no standing claude panel row" none "$row"
row="$(node -e 'const f=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).claude_floor||{};process.stdout.write([f.slug,f.model,f.provider,f.effort,f.when].join(" "))' "$REPO/scripts/cr/critics.json")"
check "0 the claude_floor field: claude, opus, claude-subscription, medium, codex-exhausted" "claude claude-opus-5-5 claude-subscription medium codex-exhausted" "$row"

# --- 1. api provider: the review parses through the normalizer ------------
fresh_rec 1; unset FAKE_REFUSE FAKE_FAIL
run_cfp claude-api
check "1 api review exits 0" 0 "$RC"
has "1 header carries the slug" "# claude First-Pass Review" "$W/out"
has "1 the finding is renumbered under the slug" "- [claude-1]: off-by-one in loop bound [foo.sh:3]" "$W/out"
has "1 model passed" "claude-opus-5-5" "$REC/argv"
has "1 effort medium by default" "medium" "$REC/argv"
has "1 explicit dontAsk permission mode" "dontAsk" "$REC/argv"
has "1 json output" "json" "$REC/argv"
hasnt "1 never bypassPermissions" "bypassPermissions" "$REC/argv"
has "1 the tool variable is set, to nothing" "HIMMEL_API_TOOLS_SET=yes" "$REC/env"
hasnt "1 no tool named in the launcher env" "HIMMEL_API_TOOLS=.+" "$REC/env"
has "1 the prompt reaches the launcher on stdin" "<diff>" "$REC/stdin"
has "1 the prompt on stdin opens with the critic marker" "[critic-first-pass]" "$REC/stdin"
hasnt "1 the argv never tells the critic to read a file" "review-prompt" "$REC/argv"
has "1 cost logged from the usage block" "cost_usd=0.1234" "$W/err"
fresh_rec 1k
CR_TARGET_BRANCH=feat/keyed CR_TARGET_HEAD=abc1234 CR_TARGET_PR=4242 run_cfp claude-api
has "1k branch reaches the launcher" "HIMMEL_API_BRANCH=feat/keyed" "$REC/env"
has "1k head reaches the launcher" "HIMMEL_API_HEAD=abc1234" "$REC/env"
has "1k PR reaches the launcher" "HIMMEL_API_PR=4242" "$REC/env"

# --- 2. api provider refusal (lane off / no key / exhausted) is a clean skip ---
fresh_rec 2; export FAKE_REFUSE="api lane is OFF (set HIMMEL_API_LANE=on)"
run_cfp claude-api
check "2 a refusal exits 5 (skipped), not 1 (failed)" 5 "$RC"
check "2 a skip prints no review" "" "$(cat "$W/out")"
has "2 stderr names the skip and the reason" "SKIPPED" "$W/err"
has "2 the refusal reason is forwarded" "api lane is OFF" "$W/err"
unset FAKE_REFUSE

# --- 3. api provider real failure stays a failure (exit 1) -----------------
fresh_rec 3; export FAKE_FAIL=1
run_cfp claude-api
check "3 a launcher crash exits 1" 1 "$RC"
unset FAKE_FAIL
fresh_rec 3b; export FAKE_RC5=1
run_cfp claude-api
check "3b a child crash that happens to exit 5 is a failure (1), not a skip" 1 "$RC"
unset FAKE_RC5

# --- 4. subscription provider: PROCEED runs the native read-only call ------
fresh_rec 4; bank 10
run_cfp claude-subscription
check "4 subscription review exits 0" 0 "$RC"
has "4 finding present" "- [claude-1]: off-by-one in loop bound [foo.sh:3]" "$W/out"
has "4 -p print mode" "-p" "$REC/argv"
has "4 json output" "json" "$REC/argv"
has "4 dontAsk" "dontAsk" "$REC/argv"
hasnt "4 no allowedTools grant" "allowedTools|Read,Glob,Grep" "$REC/argv"
has "4 model" "claude-opus-5-5" "$REC/argv"
hasnt "4 never bypassPermissions" "bypassPermissions" "$REC/argv"
case "$(cat "$REC/cwd" 2>/dev/null)" in "$REPO"|"$REPO"/*) bad "4 cwd must not be the repo" ;; *) ok "4 cwd is a scratch dir outside the repo" ;; esac
has "4 the prompt reaches claude on stdin" "<diff>" "$REC/stdin"

# --- 5. subscription provider: bank exhausted skips, never launches --------
fresh_rec 5; bank 100
run_cfp claude-subscription
check "5 SKIPPED-BANK exits 5" 5 "$RC"
check "5 claude is not launched" "no" "$([ -e "$REC/argv" ] && echo yes || echo no)"
has "5 stderr names SKIPPED-BANK" "SKIPPED-BANK" "$W/err"
check "5 no review on stdout" "" "$(cat "$W/out")"

# --- 6. native-auth pin: an inherited proxy var never reaches claude --------
fresh_rec 6; bank 10
RC=0; printf '%s\n' "$DIFF" | ANTHROPIC_BASE_URL=http://127.0.0.1:9 ANTHROPIC_AUTH_TOKEN=tok bash "$CFP" --model claude-opus-5-5 --slug claude --provider claude-subscription >"$W/out" 2>"$W/err" || RC=$?
check "6 still reviews under an ambient ANTHROPIC_BASE_URL" 0 "$RC"
check "6 claude saw no ANTHROPIC_/CLAUDE_CODE_USE_ variable" "" "$(cat "$REC/env" 2>/dev/null)"

# --- 7. effort override ---------------------------------------------------
fresh_rec 7; unset FAKE_REFUSE
RC=0; printf '%s\n' "$DIFF" | CR_CLAUDE_CRITIC_EFFORT=high bash "$CFP" --model claude-opus-5-5 --slug claude --provider claude-api >"$W/out" 2>"$W/err" || RC=$?
has "7 CR_CLAUDE_CRITIC_EFFORT overrides the row" "high" "$REC/argv"

# --- 7b. the claude row's effort follows the merged registry (overlay over base) ---
unset CR_CLAUDE_CRITIC_EFFORT CRITICS_JSON
printf '%s\n' '{"panel":[{"slug":"claude","effort":"xhigh"}]}' > "$W/local-effort.json"
fresh_rec 7b; unset FAKE_REFUSE
RC=0; printf '%s\n' "$DIFF" | CRITICS_BASE_JSON="$REPO/scripts/cr/critics.json" CRITICS_LOCAL_JSON="$W/local-effort.json" bash "$CFP" --model claude-opus-5-5 --slug claude --provider claude-api >"$W/out" 2>"$W/err" || RC=$?
effort_of() { awk 'p{print;exit} $0=="--effort"{p=1}' "$REC/argv"; }
check "7b the run succeeds" 0 "$RC"
check "7b an overlay effort reaches the claude critic as --effort" xhigh "$(effort_of)"
fresh_rec 7c; unset FAKE_REFUSE
RC=0; printf '%s\n' "$DIFF" | CR_CLAUDE_CRITIC_EFFORT=low CRITICS_BASE_JSON="$REPO/scripts/cr/critics.json" CRITICS_LOCAL_JSON="$W/local-effort.json" bash "$CFP" --model claude-opus-5-5 --slug claude --provider claude-api >"$W/out" 2>"$W/err" || RC=$?
check "7c the run succeeds" 0 "$RC"
check "7c CR_CLAUDE_CRITIC_EFFORT still wins over the overlay" low "$(effort_of)"
printf '%s\n' '{"panel":[{"slug":"claude","effort":"extreme"}]}' > "$W/local-bad.json"
fresh_rec 7d; unset FAKE_REFUSE
RC=0; printf '%s\n' "$DIFF" | CRITICS_BASE_JSON="$REPO/scripts/cr/critics.json" CRITICS_LOCAL_JSON="$W/local-bad.json" bash "$CFP" --model claude-opus-5-5 --slug claude --provider claude-api >"$W/out" 2>"$W/err" || RC=$?
check "7d the run succeeds" 0 "$RC"
check "7d an unknown overlay effort falls to medium" medium "$(effort_of)"
printf '%s\n' '{"panel":[{"slug":"claude","drop":true}]}' > "$W/local-drop.json"
fresh_rec 7e; unset FAKE_REFUSE
RC=0; printf '%s\n' "$DIFF" | CRITICS_BASE_JSON="$REPO/scripts/cr/critics.json" CRITICS_LOCAL_JSON="$W/local-drop.json" bash "$CFP" --model claude-opus-5-5 --slug claude --provider claude-api >"$W/out" 2>"$W/err" || RC=$?
check "7e the run succeeds" 0 "$RC"
check "7e a dropped claude row falls to medium" medium "$(effort_of)"

# --- 8. the other families are untouched: --print-prompt still works -------
RC=0; printf '%s\n' "$DIFF" | bash "$CFP" --model claude-opus-5-5 --slug claude --provider claude-api --print-prompt >"$W/out" 2>"$W/err" || RC=$?
check "8 --print-prompt exits 0 for the claude row" 0 "$RC"
has "8 claude family scaffolding" "IMPORTANT: Output EXACTLY" "$W/out"

# --- 9. the short provider spellings api / subscription ---------------------
fresh_rec 9; unset FAKE_REFUSE FAKE_FAIL
run_cfp api
check "9 provider 'api' routes to the API launcher" 0 "$RC"
has "9 launcher saw the call" "dontAsk" "$REC/argv"
fresh_rec 10; bank 10
run_cfp subscription
check "9 provider 'subscription' routes to the native claude" 0 "$RC"
has "9 claude saw the call" "dontAsk" "$REC/argv"

_test_native_auth_skip

# --- 10. broke is not disabled: a crashed gate exits 1 (BROKE), a decision exits 5 (SKIPPED) ---
unset FAKE_REFUSE FAKE_REFUSE_RC
broke_case() { # broke_case <id> <refusal text>: the launcher refuses with that text
    fresh_rec "$1"; export FAKE_REFUSE="$2"
    run_cfp claude-api
    unset FAKE_REFUSE
}
broke_case 10a "no scratch file"
check "10a a scratch-file refusal is broke: exits 1" 1 "$RC"
has "10a stderr names BROKE" "claude critic BROKE" "$W/err"
broke_case 10b 'reservation refused: '
check "10b a reservation that returned no verdict is broke: exits 1" 1 "$RC"
has "10b stderr names BROKE" "claude critic BROKE" "$W/err"
broke_case 10c 'reservation refused: {"verdict":"HOLD","reason":"cap"}'
check "10c a reservation that said HOLD is a decision: exits 5" 5 "$RC"
has "10c stderr names SKIPPED" "claude critic SKIPPED" "$W/err"
broke_case 10c2 'reservation refused: {"verdict":"BANK-UNKNOWN","reason":"state-io-failure"}'
check "10c2 a reservation that answered BANK-UNKNOWN is broke: exits 1" 1 "$RC"
has "10c2 stderr names BROKE" "claude critic BROKE" "$W/err"
broke_case 10c4 'reservation refused: {"verdict":"SKIPPED-BANK","reason":"insufficient-headroom"}'
check "10c4 a reservation that said SKIPPED-BANK is a decision: exits 5" 5 "$RC"
broke_case 10c5 'reservation refused: {"verdict":""}'
check "10c5 a reservation with an empty verdict is broke: exits 1" 1 "$RC"
broke_case 10c6 'reservation refused: {"verdict":"WAT"}'
check "10c6 a reservation with an unrecognized verdict is broke: exits 1" 1 "$RC"
broke_case 10c3 'reservation refused: {"verdict":null}'
check "10c3 a reservation whose verdict is not a string is broke: exits 1" 1 "$RC"
broke_case 10d "api bank gate said BANK-UNKNOWN"
check "10d a bank preflight that crashed (BANK-UNKNOWN) is broke: exits 1" 1 "$RC"
has "10d stderr names BROKE" "claude critic BROKE" "$W/err"
broke_case 10e "api bank gate said HOLD"
check "10e a bank gate that said HOLD is a decision: exits 5" 5 "$RC"
# a refusal-shaped line from anything but the launcher's own exit 2 is not a skip
fresh_rec 10f; export FAKE_REFUSE="api lane is OFF (set HIMMEL_API_LANE=on)" FAKE_REFUSE_RC=1
run_cfp claude-api
check "10f a refusal line with exit 1 (not the launcher's own exit 2) is a failure" 1 "$RC"
unset FAKE_REFUSE FAKE_REFUSE_RC

fresh_rec 10k
ALERT_DIR_10K="$W/alerts.10k"; mkdir -p "$ALERT_DIR_10K"
printf '#!/bin/sh\ntouch "%s"\n' "$W/alert-ran.10k" > "$W/alert-stub.10k"; chmod +x "$W/alert-stub.10k"
printf '%s\n' '#!/usr/bin/env bash' "HIMMEL_API_AUTO_REPO_DIR=/nonexistent/other-repo/.git exec bash \"$REPO/scripts/api-lane/claude-api.sh\" \"\$@\"" > "$W/other-repo-launch.10k"; chmod +x "$W/other-repo-launch.10k"
RC=0; printf '%s\n' "$DIFF" | env -u ANTHROPIC_API_KEY CFP_CLAUDE_API_LAUNCHER="$W/other-repo-launch.10k" \
    HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=auto HIMMEL_API_ALERT_CMD="$W/alert-stub.10k" HIMMEL_API_ALERT_DIR="$ALERT_DIR_10K" \
    bash "$CFP" --model claude-opus-5-5 --slug claude --provider claude-api >"$W/out" 2>"$W/err" || RC=$?
check "10k the real launcher's policy refusal is broke: exits 1" 1 "$RC"
has "10k stderr names BROKE" "claude critic BROKE" "$W/err"
hasnt "10k stderr never says SKIPPED" "SKIPPED" "$W/err"
check "10k a broke critic prints no review" "" "$(cat "$W/out")"
check "10k the launcher recorded the policy refusal (one record per attempt)" yes "$([ "$(grep -c '"kind":"critic"' "$ALERT_DIR_10K/policy-refusals.jsonl" 2>/dev/null)" -ge 1 ] && echo yes || echo no)"
check "10k the policy refusal sent no alert" no "$([ -e "$W/alert-ran.10k" ] && echo yes || echo no)"
fresh_rec 10l; export FAKE_REFUSE="auto routing is for the himmel graph pass only (kind critic, repo none); name HIMMEL_API_ACCOUNT=A, B or C"
run_cfp claude-api
check "10l the policy wording without the launcher's marker line is a decision: exits 5" 5 "$RC"
unset FAKE_REFUSE
fresh_rec 10m; export FAKE_POLICY="auto routing is for the himmel graph pass only (kind critic, repo none); name HIMMEL_API_ACCOUNT=A, B or C"
run_cfp claude-api
unset FAKE_POLICY
check "10m a policy refusal is broke: exits 1" 1 "$RC"
has "10m stderr says policy refusal with the launcher's reason" "claude critic BROKE (policy refusal (a caller asked for account auto): auto routing is for the himmel graph pass only (kind critic, repo none)" "$W/err"
# shellcheck source=failure-classify.sh
# shellcheck disable=SC1091
( . "$REPO/scripts/cr/failure-classify.sh"; first_signal_line "$W/err" ) > "$W/signal.10m"
has "10m the panel's signal line is the BROKE line, not the empty raw tail" "critic-first-pass.sh: claude critic BROKE (policy refusal" "$W/signal.10m"

# a tree whose cfp is the real one but whose usage-preflight and hermes invoke are stubs
mk_tree() { # mk_tree <name>
    local T="$W/tree.$1" f
    rm -rf "$T"; mkdir -p "$T/scripts/cr" "$T/scripts/lib" "$T/scripts/hermes"
    for f in "$REPO"/scripts/cr/*; do ln -s "$f" "$T/scripts/cr/$(basename "$f")"; done
    for f in "$REPO"/scripts/lib/*; do ln -s "$f" "$T/scripts/lib/$(basename "$f")"; done
    rm "$T/scripts/cr/critic-first-pass.sh"; cp "$CFP" "$T/scripts/cr/critic-first-pass.sh"
    CFP_RUN="$T/scripts/cr/critic-first-pass.sh"; TREE="$T"
}
fresh_rec 10g; bank 10; mk_tree 10g
rm "$TREE/scripts/lib/usage-preflight.sh"
printf '%s\n' '#!/usr/bin/env bash' 'exit 3' > "$TREE/scripts/lib/usage-preflight.sh"
run_cfp claude-subscription
check "10g a subscription bank preflight that crashed (no verdict) is broke: exits 1" 1 "$RC"
has "10g stderr names BROKE" "claude critic BROKE" "$W/err"
check "10g claude is not launched" "no" "$([ -e "$REC/argv" ] && echo yes || echo no)"
fresh_rec 10h; mk_tree 10h
rm "$TREE/scripts/lib/usage-preflight.sh"
printf '%s\n' '#!/usr/bin/env bash' 'echo HOLD' > "$TREE/scripts/lib/usage-preflight.sh"
run_cfp claude-subscription
check "10h a subscription bank verdict that is not PROCEED is a decision: exits 5" 5 "$RC"
fresh_rec 10i; mk_tree 10i
rm "$TREE/scripts/lib/usage-preflight.sh"
printf '%s\n' '#!/usr/bin/env bash' 'echo BANK-UNKNOWN' > "$TREE/scripts/lib/usage-preflight.sh"
run_cfp claude-subscription
check "10i a subscription bank verdict of BANK-UNKNOWN is broke: exits 1" 1 "$RC"
has "10i stderr names BROKE" "claude critic BROKE" "$W/err"
fresh_rec 10j; mk_tree 10j
rm "$TREE/scripts/lib/usage-preflight.sh"
printf '%s\n' '#!/usr/bin/env bash' 'echo SKIPPED-BANK' > "$TREE/scripts/lib/usage-preflight.sh"
run_cfp claude-subscription
check "10j a subscription bank verdict of SKIPPED-BANK is a decision: exits 5" 5 "$RC"

# --- 11. an rc 5 from the hermes invoke or the envelope unwrap is a failure, never a skip ---
fresh_rec 11a; mk_tree 11a
printf '%s\n' '#!/usr/bin/env bash' 'echo "invoke crashed" >&2' 'exit 5' > "$TREE/scripts/hermes/invoke.sh"
RC=0; printf '%s\n' "$DIFF" | bash "$CFP_RUN" --model qwen/qwen3-coder-480b-a35b-instruct >"$W/out" 2>"$W/err" || RC=$?
check "11a a hermes invoke that exits 5 is a failure (1), not a skip" 1 "$RC"
fresh_rec 11b; bank 10; mk_tree 11b
mkdir -p "$W/shim11b"
printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in *"j.type"*) cat >/dev/null; exit 5 ;; esac' "exec $(command -v node) \"\$@\"" > "$W/shim11b/node"
chmod +x "$W/shim11b/node"
PATH="$W/shim11b:$PATH" run_cfp claude-subscription
check "11b an envelope unwrap that exits 5 is a failure (1), not a skip" 1 "$RC"
unset CFP_RUN

reach_shape() {
    local cwd argv grant
    cwd="$(cat "$2/cwd" 2>/dev/null)"; argv="$(cat "$2/argv" 2>/dev/null)"
    case "$cwd" in ""|/) echo "cwd '$cwd'"; return;; esac
    case "$cwd" in "${TMPDIR:-/tmp}"/*) ;; *) echo "cwd '$cwd' not under TMPDIR"; return;; esac
    case "$REPO/" in "$cwd"/*) echo "the repo sits inside cwd '$cwd'"; return;; esac
    case "$cwd/" in "$REPO"/*) echo "cwd '$cwd' is inside the repo"; return;; esac
    case "$argv" in *--add-dir*) echo "--add-dir in argv"; return;; esac
    if [ "$3" = sub ]; then
        case "$argv" in *--allowedTools*) echo "--allowedTools in argv"; return;; esac
        grant="$(printf '%s\n' "$argv" | awk 'f { print "[" $0 "]"; exit } $0 == "--tools" { f = 1 }')"
        [ "$grant" = "[]" ] || { echo "--tools value '$grant'"; return; }
    else
        [ "$(sed -n 's/^HIMMEL_API_TOOLS_SET=//p' "$2/env")" = yes ] || { echo "HIMMEL_API_TOOLS not set"; return; }
        grant="$(sed -n 's/^HIMMEL_API_TOOLS=//p' "$2/env")"
        [ -z "$grant" ] || { echo "grant '$grant'"; return; }
    fi
    echo ok
}
fresh_rec 12a; unset FAKE_REFUSE FAKE_FAIL; run_cfp claude-api
check "12a api route: scratch cwd, no --add-dir, HIMMEL_API_TOOLS set and empty" ok "$(reach_shape 12a "$REC" api)"
has "12a api route: the critic still returns its findings" "- [claude-1]: off-by-one in loop bound [foo.sh:3]" "$W/out"
has "12a api route: the prompt rides on stdin" "<diff>" "$REC/stdin"
fresh_rec 12b; bank 10; run_cfp claude-subscription
check "12b subscription route: scratch cwd, no --add-dir, no --allowedTools, --tools empty" ok "$(reach_shape 12b "$REC" sub)"
has "12b subscription route: the critic still returns its findings" "- [claude-1]: off-by-one in loop bound [foo.sh:3]" "$W/out"
has "12b subscription route: the prompt rides on stdin" "<diff>" "$REC/stdin"
mutate() {
    sed "$2" "$TREE/scripts/cr/critic-first-pass.sh" > "$W/mutant.sh"
    if cmp -s "$W/mutant.sh" "$TREE/scripts/cr/critic-first-pass.sh"; then bad "$1: the mutant is a no-op (vacuous control)"; else ok "$1: the mutant differs from the script"; fi
    cp "$W/mutant.sh" "$TREE/scripts/cr/critic-first-pass.sh"
}
fresh_rec 12c; bank 10; mk_tree 12c
mutate 12c 's|--tools ""|--add-dir / --tools ""|'
run_cfp claude-subscription
check "12c control: a call that widens the reach with --add-dir is told apart" "--add-dir in argv" "$(reach_shape 12c "$REC" sub)"
unset CFP_RUN
fresh_rec 12d; bank 10; mk_tree 12d
mutate 12d 's|--tools ""|--tools "" --allowedTools Read,Glob,Grep|'
run_cfp claude-subscription
check "12d mutant: restoring the Read,Glob,Grep grant on the subscription route fails 12b" "--allowedTools in argv" "$(reach_shape 12d "$REC" sub)"
unset CFP_RUN
fresh_rec 12f; unset FAKE_REFUSE FAKE_FAIL; mk_tree 12f
mutate 12f "s|HIMMEL_API_TOOLS='' |HIMMEL_API_TOOLS=Read,Glob,Grep |"
run_cfp claude-api
check "12f mutant: restoring the Read,Glob,Grep grant on the API route fails 12a" "grant 'Read,Glob,Grep'" "$(reach_shape 12f "$REC" api)"
unset CFP_RUN
fresh_rec 12g; unset FAKE_REFUSE FAKE_FAIL; mk_tree 12g
mutate 12g "s|HIMMEL_API_TOOLS='' ||"
run_cfp claude-api
check "12g mutant: an unset HIMMEL_API_TOOLS on the API route (an inherited grant could ride in) fails 12a" "HIMMEL_API_TOOLS not set" "$(reach_shape 12g "$REC" api)"
unset CFP_RUN
hasnt "12e api route: no tool name in the recorded argv" "Read|Glob|Grep|Edit|Write|Bash|WebFetch|WebSearch" "$W/rec.12a/argv"
hasnt "12e subscription route: no tool name in the recorded argv" "Read|Glob|Grep|Edit|Write|Bash|WebFetch|WebSearch" "$W/rec.12b/argv"
ok "12e NOT-VERIFIED: the claude binary's own refusal of a tool call under --tools empty (a recorder sees what is offered, not what the binary does)"

fresh_rec 13a; rm -f "$ALERTS"; unset FAKE_REFUSE FAKE_FAIL
RC=0; printf '%s\n' "$DIFF" | env -u HIMMEL_API_LANE bash "$CFP" --model claude-opus-5-5 --slug claude --provider claude-api >"$W/out" 2>"$W/err" || RC=$?
check "13a lane off: the claude-api critic exits 5 (absent)" 5 "$RC"
check "13a lane off: the launcher is never called" no "$([ -e "$REC/argv" ] && echo yes || echo no)"
has "13a lane off: stderr says the lane is OFF" "api lane is OFF" "$W/err"
check "13a lane off: no alert (the lane is off by design)" 0 "$(alerts)"
fresh_rec 13b; rm -f "$ALERTS"
run_cfp claude-api
check "13b lane on: the stubbed API path runs and reviews" 0 "$RC"
has "13b lane on: the critic turns the launcher's subscription fallback off" "HIMMEL_API_FALLBACK=off" "$REC/env"
has "13c lane on: the launcher call names its own repo for the same-repo check from the temp directory" "HIMMEL_API_AUTO_REPO_DIR=$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)" "$REC/env"
check "13b lane on: no alert" 0 "$(alerts)"
fresh_rec 13c; reset_alerts; export FAKE_SUBFALLBACK=1
run_cfp claude-api
unset FAKE_SUBFALLBACK
check "13c a subscription fallback is broke: exits 1" 1 "$RC"
has "13c stderr names BROKE" "claude critic BROKE" "$W/err"
check "13c the subscription review is not used" "" "$(cat "$W/out")"
check "13c exactly one loud Telegram alert" 1 "$(alerts)"
has "13c the alert says the subscription was used" "subscription" "$ALERTS"
has "13c the alert is a no-review escalation" "critic subscription-used|critic-no-review|" "$ALERTS"
has "13c the alert carries a Do: step" ". Do: check the API lane account" "$ALERTS"
check "13c exactly one line to the chief's inbox" 1 "$(chief_lines)"
fresh_rec 13d; reset_alerts; mkdir -p "$W/alerts.13d"
printf '%s\n' '#!/usr/bin/env bash' "echo \"called key=\${ANTHROPIC_API_KEY:+set}\" >> \"$REC/sub-claude\"" 'exit 0' > "$W/sub-claude.sh"; chmod +x "$W/sub-claude.sh"
printf '%s\n' '#!/usr/bin/env bash' "echo sent >> \"$REC/api-alert\"" > "$W/api-alert.sh"; chmod +x "$W/api-alert.sh"
bank 10
RC=0; printf '%s\n' "$DIFF" | env -u ANTHROPIC_API_KEY CFP_CLAUDE_API_LAUNCHER="$REPO/scripts/api-lane/claude-api.sh" HIMMEL_API_CREDIT_CONFIG="$W/no-credit-config.json" \
    HIMMEL_API_ACCOUNT=A HIMMEL_API_CLAUDE_BIN="$W/sub-claude.sh" HIMMEL_API_ALERT_CMD="$W/api-alert.sh" HIMMEL_API_ALERT_DIR="$W/alerts.13d" \
    bash "$CFP" --model claude-opus-5-5 --slug claude --provider claude-api >"$W/out" 2>"$W/err" || RC=$?
check "13d the real launcher's refusal makes no claude call at all" no "$([ -e "$REC/sub-claude" ] && echo yes || echo no)"
hasnt "13d the station's real credit ledger was never read" "api:A grant-cycle" "$W/err"
hasnt "13d the launcher did not run on the subscription" "fallback: running on the subscription" "$W/err"
check "13d the critic prints no review" "" "$(cat "$W/out")"
for sp in claude-subscription subscription; do
    fresh_rec "13e-$sp"; reset_alerts; bank 10
    run_cfp "$sp"
    check "13e provider $sp named explicitly: reviews" 0 "$RC"
    check "13e provider $sp named explicitly: claude runs" yes "$([ -e "$REC/argv" ] && echo yes || echo no)"
    check "13e provider $sp named explicitly: no alert" 0 "$(alerts)"
done
check "13e an explicit subscription run wrote nothing to the chief's inbox" 0 "$(chief_lines)"

printf '%s\n' '{"panel":[{"slug":"codex","model":"gpt-6.1-sol","provider":"openai-codex","tier":"paid"},{"slug":"claude","model":"claude-opus-5-5","provider":"claude-api","route_provider":"claude-api","tier":"paid"}]}' > "$W/base-with-claude.json"
printf '%s\n' '{"panel":[{"slug":"claude","drop":true}]}' > "$W/local-drop14.json"
fresh_rec 14a; reset_alerts; bank 10
RC=0; printf '%s\n' "$DIFF" | CRITICS_BASE_JSON="$W/base-with-claude.json" CRITICS_LOCAL_JSON="$W/local-drop14.json" \
    bash "$CFP" --model claude-opus-5-5 --slug claude >"$W/out" 2>"$W/err" || RC=$?
check "14a an overlay drop: --slug claude exits 5 SKIPPED" 5 "$RC"
has "14a stderr says no claude row" "no claude row in the merged critics registry" "$W/err"
check "14a no API launcher and no subscription claude call" no "$([ -e "$REC/argv" ] && echo yes || echo no)"
check "14a no alert" 0 "$(alerts)"
fresh_rec 14b; bank 10
RC=0; printf '%s\n' "$DIFF" | CRITICS_BASE_JSON="$REPO/scripts/cr/critics.json" CRITICS_LOCAL_JSON="$W/none14.json" \
    bash "$CFP" --model claude-opus-5-5 >"$W/out" 2>"$W/err" || RC=$?
check "14b the shipped registry: a claude model with no --provider exits 5" 5 "$RC"
check "14b no Claude critic ran" no "$([ -e "$REC/argv" ] && echo yes || echo no)"
fresh_rec 14c; bank 10
RC=0; printf '%s\n' "$DIFF" | CRITICS_BASE_JSON="$W/base-with-claude.json" CRITICS_LOCAL_JSON="$W/none14.json" \
    bash "$CFP" --model claude-opus-5-5 --slug claude >"$W/out" 2>"$W/err" || RC=$?
check "14c control: a base claude row defaults the provider and reviews" 0 "$RC"
has "14c the provider came from the registry" "--provider defaulted to 'claude-api'" "$W/err"
printf '%s\n' '{"panel":[{"slug":"claude","model":"claude-opus-5-5","provider":"claude-subscription","tier":"paid"}]}' > "$W/local-readd14.json"
fresh_rec 14d; reset_alerts; bank 10
RC=0; printf '%s\n' "$DIFF" | CRITICS_BASE_JSON="$REPO/scripts/cr/critics.json" CRITICS_LOCAL_JSON="$W/local-readd14.json" \
    bash "$CFP" --model claude-opus-5-5 --slug claude >"$W/out" 2>"$W/err" || RC=$?
check "14d an adopter overlay row on the subscription reviews" 0 "$RC"
has "14d the provider came from the overlay" "--provider defaulted to 'claude-subscription'" "$W/err"
check "14d no per-call alert" 0 "$(alerts)"
printf '%s\n' '{not json' > "$W/local-broken14.json"
fresh_rec 14e; reset_alerts; bank 10
RC=0; printf '%s\n' "$DIFF" | CRITICS_BASE_JSON="$W/base-with-claude.json" CRITICS_LOCAL_JSON="$W/local-broken14.json" \
    bash "$CFP" --model claude-opus-5-5 --slug claude >"$W/out" 2>"$W/err" || RC=$?
check "14e a broken overlay: --slug claude exits 5 SKIPPED" 5 "$RC"
check "14e a broken overlay: no Claude critic ran" no "$([ -e "$REC/argv" ] && echo yes || echo no)"
for sp in api subscription; do
    printf '{"panel":[{"slug":"claude","model":"claude-opus-5-5","provider":"%s","tier":"paid"}]}\n' "$sp" > "$W/base-alias14.json"
    fresh_rec "14e-$sp"; bank 10
    RC=0; printf '%s\n' "$DIFF" | CRITICS_BASE_JSON="$W/base-alias14.json" CRITICS_LOCAL_JSON="$W/local-broken14.json" \
        bash "$CFP" --model claude-opus-5-5 --slug claude >"$W/out" 2>"$W/err" || RC=$?
    check "14e a broken overlay, base provider $sp: exits 5 SKIPPED" 5 "$RC"
    check "14e a broken overlay, base provider $sp: no Claude critic ran" no "$([ -e "$REC/argv" ] && echo yes || echo no)"
done
printf '%s\n' '{"claude_floor":{"slug":"claude","model":"claude-opus-5-5","provider":"claude-subscription","effort":"high","when":"codex-exhausted"}}' > "$W/local-floor14.json"
fresh_rec 14f; bank 10
RC=0; printf '%s\n' "$DIFF" | CRITICS_BASE_JSON="$REPO/scripts/cr/critics.json" CRITICS_LOCAL_JSON="$W/local-floor14.json" \
    bash "$CFP" --model claude-opus-5-5 --slug claude --provider claude-subscription >"$W/out" 2>"$W/err" || RC=$?
check "14f the floor run reviews" 0 "$RC"
check "14f an overlay floor effort reaches --effort" high "$(effort_of)"

BASE_REV=4a8c98b5aaee40fa3ae1420146595db3a672d220
unset FAKE_REFUSE FAKE_REFUSE_RC FAKE_FAIL FAKE_RC5 FAKE_POLICY FAKE_SUBFALLBACK CR_CLAUDE_CRITIC_EFFORT CRITICS_JSON CRITIC_LAUNCH_RECEIPTS
BASE_TREE="$W/base-tree"; mkdir -p "$BASE_TREE"
base_ok=no
if env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$REPO" cat-file -e "$BASE_REV^{commit}" 2>/dev/null; then
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$REPO" archive "$BASE_REV" -- scripts | tar -x -C "$BASE_TREE" && base_ok=yes
fi
check "receipt rows: this clone holds the base commit $BASE_REV" yes "$base_ok"
BASE_CFP="$BASE_TREE/scripts/cr/critic-first-pass.sh"
RFAKE="$W/rcpt-claude.sh"
cat > "$RFAKE" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$REC/calls"
if [ "${1:-}" = --version ]; then echo "9.9.9 (Claude Code)"; exit 0; fi
printf '%s\n' "$@" > "$REC/argv"
echo cli > "$REC/who"
cat > "$REC/stdin"
cat "${RF_OUT:-$ENVELOPE}"
exit "${RF_RC:-0}"
EOF
RLAUNCH="$W/rcpt-claude-api.sh"
cat > "$RLAUNCH" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$REC/argv"
echo api > "$REC/who"
cat > "$REC/stdin"
printf '%s\n' "${HIMMEL_API_JOB_ID:-}" > "$REC/job"
[ -z "${RL_SUB:-}" ] || echo "claude-api: fallback: running on the subscription (preflight PROCEED)" >&2
[ -z "${RL_REFUSE:-}" ] || echo "claude-api: refused: $RL_REFUSE" >&2
[ -z "${RL_BOOM:-}" ] || echo "boom" >&2
[ -n "${RL_NOOUT:-}" ] || cat "${RL_OUT:-$ENVELOPE}"
exit "${RL_RC:-0}"
EOF
VAPI="$W/rcpt-api-bin.sh"
cat > "$VAPI" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$VAPI_CALLS"
[ "${1:-}" = --version ] && echo "8.8.8 (Claude Code)"
EOF
chmod +x "$RFAKE" "$RLAUNCH" "$VAPI"
export VAPI_CALLS="$W/vapi.calls"
printf '%s' 'plain text, no result envelope' > "$W/plain.txt"
BASE_DIFFS=""; COMPARED=0
rrun() {
    local tag="$1" p="$2" which script; shift 2
    RD="$W/rcpt.$tag"; rm -rf "$RD"; mkdir -p "$RD"
    for which in base new; do
        fresh_rec "r$tag"
        script="$CFP"; [ "$which" = new ] || script="$BASE_CFP"
        RC=0
        printf '%s\n' "$DIFF" | CRITIC_LAUNCH_RECEIPTS="$RD" HIMMEL_CLAUDE_BIN="${R_BIN-$RFAKE}" CFP_CLAUDE_API_LAUNCHER="$RLAUNCH" HIMMEL_API_CLAUDE_BIN="${R_APIBIN-$VAPI}" \
            bash "$script" --model claude-opus-5-5 --slug claude ${p:+--provider "$p"} "$@" >"$W/out.$which" 2>"$W/err.$which" || RC=$?
        printf '%s\n' "$RC" > "$W/rc.$which"
    done
    cp "$W/out.new" "$W/out"; cp "$W/err.new" "$W/err"
    if ! cmp -s "$W/out.base" "$W/out.new" || ! cmp -s "$W/rc.base" "$W/rc.new" \
        || [ "$(grep 'cost_usd=' "$W/err.base")" != "$(grep 'cost_usd=' "$W/err.new")" ]; then
        BASE_DIFFS="$BASE_DIFFS $tag"
    fi
    COMPARED=$((COMPARED + 1))
}
lsd() { find "$1" ! -path "$1" -prune 2>/dev/null | sed 's|.*/||'; }
rfile() {
    local n; n="$(lsd "$RD" | grep "^claude\.[0-9]*\.${1:-1}\.json$" | head -n 1)"
    [ -z "$n" ] || printf '%s\n' "$RD/$n"
}
rpid() { lsd "$RD" | sed -n 's/^claude\.\([0-9][0-9]*\)\.1\.begin$/\1/p' | head -n 1; }
rj() {
    local f; f="$(rfile)"
    [ -n "$f" ] || { printf 'no-receipt'; return 0; }
    node -e 'const d=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.stdout.write(JSON.stringify(eval(process.argv[2])))' "$f" "$1" 2>/dev/null
}
rnames() { lsd "$RD" | sed 's/^claude\.[0-9][0-9]*\./claude.P./' | LC_ALL=C sort | tr '\n' ' '; }
ONE_LAUNCH="claude.P.1.begin claude.P.1.json claude.P.1.launch.json "
NO_LAUNCH="claude.P.1.begin claude.P.1.json "
NULL_USAGE='{"input_tokens":null,"output_tokens":null,"reasoning_tokens":null,"cache_read_tokens":null,"total_tokens":null,"total_including_auxiliary":null,"cost_usd":null,"cost_status":null}'
mk_envelope() {
    node -e 'const fs=require("fs");const e=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));const o=eval("("+process.argv[3]+")");
      for (const k of Object.keys(o)) { if (o[k]===undefined) delete e[k]; else e[k]=o[k]; }
      fs.writeFileSync(process.argv[2],JSON.stringify(e))' "$W/envelope.json" "$1" "$2"
}

bank 10; rrun cli claude-subscription
check "receipt: claude-cli records the passed effort and model, reported.model null, tokens and cost from the replayed result, and tool_version_source binary" \
    "0|$ONE_LAUNCH|[1,\"claude\",\"claude-cli\",true,\"9.9.9 (Claude Code)\",\"binary\",\"claude-subscription\",{\"model\":\"claude-opus-5-5\",\"provider\":\"claude-subscription\",\"profile\":null},{\"model\":\"claude-opus-5-5\",\"provider\":\"claude-subscription\",\"effort\":\"medium\",\"profile\":null},{\"model\":null,\"provider\":null,\"effort\":null,\"model_usage_keys\":null,\"session_id\":null},{\"input_tokens\":1000,\"output_tokens\":200,\"reasoning_tokens\":null,\"cache_read_tokens\":null,\"total_tokens\":null,\"total_including_auxiliary\":null,\"cost_usd\":0.1234,\"cost_status\":null},null,0]" \
    "$RC|$(rnames)|$(rj '[d.v,d.slug,d.path,d.spawned,d.tool_version,d.tool_version_source,d.handed_provider,d.asked,d.passed,d.reported,d.usage,d.lane_job_id,d.rc]')"
check "receipt: the claude-cli receipt has the fourteen keys of its kind and its own attempt name" \
    "[\"v\",\"slug\",\"attempt\",\"path\",\"spawned\",\"tool_version\",\"tool_version_source\",\"handed_provider\",\"asked\",\"passed\",\"reported\",\"usage\",\"lane_job_id\",\"rc\"]\"claude.$(rpid).1\"" \
    "$(rj 'Object.keys(d)')$(rj 'd.attempt')"
check "receipt: a result envelope without modelUsage gives reported.model_usage_keys null" '[true,null]' "$(rj '[d.spawned,d.reported.model_usage_keys]')"

mk_envelope "$W/env-mu.json" '{modelUsage:{"zeta-model":{inputTokens:5},"alpha-model":{inputTokens:6}}}'
bank 10; ENVELOPE="$W/env-mu.json" rrun mu claude-subscription
check "receipt: a result envelope with modelUsage gives its key names in reported.model_usage_keys, in the result's order, and reported.model null" \
    '[["zeta-model","alpha-model"],null]' "$(rj '[d.reported.model_usage_keys,d.reported.model]')"

mk_envelope "$W/env-nousage.json" '{usage:undefined,total_cost_usd:undefined}'
bank 10; ENVELOPE="$W/env-nousage.json" rrun nousage claude-subscription
check "receipt: a result envelope with no usage gives null counts, never 0, and a null cost, never the word unknown" \
    "0|[true,$NULL_USAGE]" "$RC|$(rj '[d.spawned,d.usage]')"

bank 10; RF_RC=7 rrun rc7 claude-subscription
check "receipt: a non-zero exit that carries a result envelope keeps its counts and its rc" \
    '1|[true,1000,200,0.1234,7]' "$RC|$(rj '[d.spawned,d.usage.input_tokens,d.usage.output_tokens,d.usage.cost_usd,d.rc]')"

bank 10; RF_OUT="$W/plain.txt" rrun notjson claude-subscription
check "receipt: stdout that is not JSON gives usage null" '1|[true,null,null]' "$RC|$(rj '[d.spawned,d.usage,d.reported.model_usage_keys]')"

rrun api claude-api
check "receipt: claude-api records what was handed to the launcher stand-in and lane_job_id cr-claude-critic-<pid>" \
    "0|$ONE_LAUNCH|[\"claude-api\",true,\"8.8.8 (Claude Code)\",\"binary\",{\"model\":\"claude-opus-5-5\",\"provider\":\"claude-api\",\"effort\":\"medium\",\"profile\":null},\"cr-claude-critic-$(rpid)\",1000,0]|cr-claude-critic-$(rpid)|medium|claude-opus-5-5" \
    "$RC|$(rnames)|$(rj '[d.path,d.spawned,d.tool_version,d.tool_version_source,d.passed,d.lane_job_id,d.usage.input_tokens,d.rc]')|$(cat "$REC/job" 2>/dev/null)|$(effort_of)|$(awk 'p{print;exit} $0=="--model"{p=1}' "$REC/argv" 2>/dev/null)"

HIMMEL_API_LANE=off rrun laneoff claude-api
check "receipt: the lane off leaves a begin mark and a receipt with spawned false and no launch file" \
    "5|$NO_LAUNCH|[false,null,null,null,null,\"binary\",5]" "$RC|$(rnames)|$(rj '[d.spawned,d.passed,d.reported,d.usage,d.tool_version,d.tool_version_source,d.rc]')"

bank 100; rrun bankskip claude-subscription
check "receipt: a bank preflight skip leaves a begin mark and a receipt with spawned false and no launch file" \
    "5|$NO_LAUNCH|[false,null,null,5]" "$RC|$(rnames)|$(rj '[d.spawned,d.passed,d.tool_version,d.rc]')"

printf 'readonly ANTHROPIC_TEST_PIN=fixture\n' > "$W/readonly-pin.sh"
bank 10; BASH_ENV="$W/readonly-pin.sh" rrun pinskip claude-subscription
check "receipt: the auth pin skip leaves a begin mark and a receipt with spawned false and no launch file" \
    "5|$NO_LAUNCH|[false,null,null,5]|no" "$RC|$(rnames)|$(rj '[d.spawned,d.passed,d.tool_version,d.rc]')|$([ -e "$REC/calls" ] && echo yes || echo no)"

RL_REFUSE="api lane is OFF (set HIMMEL_API_LANE=on)" RL_NOOUT=1 RL_RC=2 rrun refused claude-api
check "receipt: the launcher stand-in exiting 2 with a refused: line gives a launch file and a receipt with spawned false" \
    "5|$ONE_LAUNCH|[false,null,null,\"medium\",\"8.8.8 (Claude Code)\",5]" "$RC|$(rnames)|$(rj '[d.spawned,d.reported,d.usage,d.passed.effort,d.tool_version,d.rc]')"

RL_BOOM=1 RL_NOOUT=1 RL_RC=2 rrun rc2 claude-api
check "receipt: the launcher stand-in exiting 2 with no refused: line gives spawned null" '1|[null,null,2]' "$RC|$(rj '[d.spawned,d.usage,d.rc]')"

RL_BOOM=1 RL_NOOUT=1 RL_RC=10 rrun rc10 claude-api
check "receipt: the launcher stand-in exiting 10 gives spawned null, the receipt is on file and the script still exits 10" \
    "10|$ONE_LAUNCH|[null,null,10]" "$RC|$(rnames)|$(rj '[d.spawned,d.usage,d.rc]')"

RL_OUT="$W/plain.txt" rrun noenv claude-api
check "receipt: a launcher return with exit 0 and no result envelope gives spawned null" '1|[null,null]' "$RC|$(rj '[d.spawned,d.usage]')"

reset_alerts; RL_SUB=1 rrun sub claude-api
check "receipt: the launcher stand-in running on the subscription gives spawned true and reported.provider claude-subscription" \
    "1|$ONE_LAUNCH|[true,\"claude-subscription\",1000,1]" "$RC|$(rnames)|$(rj '[d.spawned,d.reported.provider,d.usage.input_tokens,d.rc]')"

reset_alerts; RL_SUB=1 RL_OUT="$W/plain.txt" rrun subnoenv claude-api
check "receipt: the launcher stand-in on the subscription with no result envelope gives spawned true and usage null" \
    '1|[true,null,"claude-subscription"]' "$RC|$(rj '[d.spawned,d.usage,d.reported.provider]')"

RL_REFUSE="api lane is OFF (set HIMMEL_API_LANE=on)" RL_RC=2 rrun refusedenv claude-api
check "receipt: the launcher stand-in exiting 2 with a refused: line and a result envelope on stdout gives spawned true" \
    '5|[true,1000,5]' "$RC|$(rj '[d.spawned,d.usage.input_tokens,d.rc]')"
reset_alerts

check "receipt: for each row above the review text on stdout and the cost_usd= line on stderr equal what the base commit's critic-first-pass.sh prints for the same stand-in" \
    "16:" "$COMPARED:$BASE_DIFFS"

i6_run() {
    fresh_rec "i6$1"; mkdir -p "$W/i6-tmp"
    printf '%s\n' "$DIFF" | TMPDIR="$W/i6-tmp" HIMMEL_CLAUDE_BIN="$RFAKE" CFP_CLAUDE_API_LAUNCHER="$RLAUNCH" HIMMEL_API_CLAUDE_BIN="$VAPI" \
        bash "$3" --model claude-opus-5-5 --slug claude --provider "$2" >/dev/null 2>&1
    cp "$REC/argv" "$W/i6.$1.argv" 2>/dev/null
}
rm -f "$VAPI_CALLS"
bank 10
i6_run cli-base claude-subscription "$BASE_CFP"; i6_run api-base claude-api "$BASE_CFP"
i6_run cli-new claude-subscription "$CFP"; cli_calls="$(grep -c . "$REC/calls" 2>/dev/null)"
i6_run api-new claude-api "$CFP"
check "I6 Test: with CRITIC_LAUNCH_RECEIPTS unset, on claude-cli and on claude-api, the command line the stand-in binary and the stand-in launcher receive is byte-equal to the base commit's and no file is written" \
    "same:same:1:no:" \
    "$([ -s "$W/i6.cli-new.argv" ] && cmp -s "$W/i6.cli-new.argv" "$W/i6.cli-base.argv" && echo same || echo differs):$([ -s "$W/i6.api-new.argv" ] && cmp -s "$W/i6.api-new.argv" "$W/i6.api-base.argv" && echo same || echo differs):$cli_calls:$([ -e "$VAPI_CALLS" ] && echo yes || echo no):$(lsd "$W/i6-tmp" | tr '\n' ' ')"

sed 's/off-by-one in loop bound/CANARY-RESULT-4e1f off-by-one/' "$W/review.txt" > "$W/review-canary.txt"
node -e 'const fs=require("fs");const e=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));e.result=fs.readFileSync(process.argv[2],"utf8");fs.writeFileSync(process.argv[3],JSON.stringify(e))' \
    "$W/envelope.json" "$W/review-canary.txt" "$W/env-canary.json"
bank 10; ENVELOPE="$W/env-canary.json" R_BIN="$FAKE" rrun canarycli claude-subscription
i7="$RC:$(grep -c 'CANARY-RESULT-4e1f' "$W/out"):$(rnames):$(rj '[d.spawned,d.usage.input_tokens,d.tool_version]'):$(grep -r -l 'CANARY' "$RD" 2>/dev/null | wc -l | tr -d '[:space:]')"
ENVELOPE="$W/env-canary.json" R_APIBIN="$FAKE" rrun canaryapi claude-api
i7="$i7|$RC:$(grep -c 'CANARY-RESULT-4e1f' "$W/out"):$(rnames):$(rj '[d.spawned,d.usage.input_tokens,d.tool_version]'):$(grep -r -l 'CANARY' "$RD" 2>/dev/null | wc -l | tr -d '[:space:]')"
check "I7 Test: a canary placed in the result text of the replayed envelope is in no file of the directory" \
    "0:1:$ONE_LAUNCH:[true,1000,null]:0|0:1:$ONE_LAUNCH:[true,1000,null]:0" "$i7"

RD="$W/rcpt.noprovider"; rm -rf "$RD"; mkdir -p "$RD"; fresh_rec rnoprovider
RC=0; printf '%s\n' "$DIFF" | CRITIC_LAUNCH_RECEIPTS="$RD" HIMMEL_CLAUDE_BIN="$RFAKE" CFP_CLAUDE_API_LAUNCHER="$RLAUNCH" CRITICS_BASE_JSON="$REPO/scripts/cr/critics.json" CRITICS_LOCAL_JSON="$W/none14.json" \
    bash "$CFP" --model claude-opus-5-5 --slug claude >"$W/out" 2>"$W/err" || RC=$?
check "receipt: a Claude row with no provider (exit 5 before the loop) leaves the directory empty" "5::no" "$RC:$(rnames):$([ -e "$REC/argv" ] && echo yes || echo no)"

pl() {
    local p="$1"; shift
    PLRC=0; fresh_rec pl
    PL="$(env "$@" HIMMEL_CLAUDE_BIN="$RFAKE" CFP_CLAUDE_API_LAUNCHER="$RLAUNCH" HIMMEL_API_CLAUDE_BIN="$VAPI" \
        bash "$CFP" --print-launch --model claude-opus-5-5 --slug claude --provider "$p" <&- 2>"$W/pl.err")" || PLRC=$?
    [ ! -e "$REC/argv" ] || PL="$PL (a stand-in ran)"
}
pl api; pl_api="$PLRC:$PL"
pl subscription; pl_sub="$PLRC:$PL"
pl claude-api CR_CLAUDE_CRITIC_EFFORT=extreme; pl_coerced="$PLRC:$PL"
pl claude-api CR_CLAUDE_CRITIC_EFFORT=xhigh HIMMEL_API_LANE=off; pl_named="$PLRC:$PL"
check "print-launch: provider api prints claude-api and path claude-api; provider subscription prints claude-subscription and path claude-cli; a level the script coerces prints the coerced level" \
    '0:{"path":"claude-api","provider":"claude-api","profile":null,"effort":"medium"}|0:{"path":"claude-cli","provider":"claude-subscription","profile":null,"effort":"medium"}|0:{"path":"claude-api","provider":"claude-api","profile":null,"effort":"medium"}|0:{"path":"claude-api","provider":"claude-api","profile":null,"effort":"xhigh"}' \
    "$pl_api|$pl_sub|$pl_coerced|$pl_named"

pick() { node -e 'const d=JSON.parse(process.argv[1]);process.stdout.write(JSON.stringify([d.path,d.provider,d.effort]))' "$1" 2>/dev/null; }
pl claude-subscription CR_CLAUDE_CRITIC_EFFORT=high; ans_cli="$PL"
bank 10; CR_CLAUDE_CRITIC_EFFORT=high rrun i9cli claude-subscription
i9="$(rj '[d.path,d.asked.provider,d.passed.effort]')|$(effort_of)|$(cat "$REC/who" 2>/dev/null)"
pl claude-api CR_CLAUDE_CRITIC_EFFORT=low; ans_api="$PL"
CR_CLAUDE_CRITIC_EFFORT=low rrun i9api claude-api
i9="$i9|$(rj '[d.path,d.asked.provider,d.passed.effort]')|$(effort_of)|$(cat "$REC/who" 2>/dev/null)"
check "I9 Test: for a claude-cli row and a claude-api row the --print-launch answer equals path, asked.provider and passed.effort of the receipt a stand-in launch of the same row leaves" \
    "$(pick "$ans_cli")|high|cli|$(pick "$ans_api")|low|api" "$i9"
check "I9 Test: the two answers compared above name the two Claude paths" \
    '["claude-cli","claude-subscription","high"]["claude-api","claude-api","low"]' "$(pick "$ans_cli")$(pick "$ans_api")"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
