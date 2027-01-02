#!/usr/bin/env bash
# test-steering-cull-cadence.sh - the weekly read-only steering-file cull run, its proposal doc,
# the chief escalation line and the cron arm/disarm. Hermetic: every dependency is a stub.
# shellcheck disable=SC2015  # `A && pass || fail`: pass always succeeds
set -uo pipefail
unset STUB_EFFORT

DIR="$(cd "$(dirname "$0")" && pwd)"
REAL_ROOT="$(cd "$DIR/../.." && pwd)"
PASSED=0; FAILED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }
has() { if grep -qF -- "$2" "$3" 2>/dev/null; then pass "$1"; else fail "$1 (no '$2' in $3)"; fi; }
hasnt() { if grep -qF -- "$2" "$3" 2>/dev/null; then fail "$1 ('$2' present in $3)"; else pass "$1"; fi; }

W="$(mktemp -d "${TMPDIR:-/tmp}/steercull-cad.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME/.claude"
export HIMMEL_FLOW_RUNS_LEDGER="$W/flow-runs.jsonl"
export HIMMEL_ROUTE_LEDGER="$W/route-ledger.jsonl" ROUTE_ASK_LOG="$W/route-asks"

P="$W/primary"
mkdir -p "$P/scripts/cleanup" "$P/scripts/luna" "$P/scripts/lib" "$P/scripts/t3"
git init -q "$P"
cp "$DIR/steering-cull-cadence.sh" "$P/scripts/cleanup/" 2>/dev/null || true
cp "$REAL_ROOT/scripts/cadence-cron.sh" "$P/scripts/cadence-cron.sh"
cp "$REAL_ROOT/scripts/luna/cadence-alert.sh" "$P/scripts/luna/"
cp "$REAL_ROOT/scripts/luna/cadence-preflight.sh" "$P/scripts/luna/"
cp "$REAL_ROOT/scripts/lib/llm-backend.sh" "$P/scripts/lib/"
cp "$REAL_ROOT/scripts/lib/cadence-format.sh" "$P/scripts/lib/"
cp "$REAL_ROOT/scripts/lib/crontab-locked-rmw.sh" "$REAL_ROOT/scripts/lib/prim.sh" "$P/scripts/lib/"
cp "$REAL_ROOT/scripts/t3/chief-thread.sh" "$P/scripts/t3/"
cat > "$P/scripts/t3/t3-send.sh" <<'SH'
#!/usr/bin/env bash
[ ! -e "$STUB_DIR/send.fail" ] || exit 6
while [ "$#" -gt 2 ]; do case "$1" in --idempotency-key) shift 2 ;; *) shift ;; esac; done
printf '%s\t%s\n' "$1" "$(cat)" >> "$STUB_DIR/sent.log"
SH
printf '@AGENTS.md\n' > "$P/CLAUDE.md"
printf '# project rules\n' > "$P/AGENTS.md"
git -C "$P" add -A
git -C "$P" -c user.name=t -c user.email=t@t commit -q -m fixture
CAD="$P/scripts/cleanup/steering-cull-cadence.sh"

printf '# global\n' > "$HOME/.claude/CLAUDE.md"
printf '# rtk\n' > "$HOME/.claude/RTK.md"

cat > "$W/claude.sh" <<'SH'
#!/usr/bin/env bash
{ printf 'cwd=%s\n' "$PWD"; printf 'arg=%s\n' "$@"; } >> "$STUB_DIR/argv"
printf 'key=%s auth=%s orga=%s orgb=%s orgc=%s orgd=%s lq=%s\n' "${ANTHROPIC_API_KEY:-unset}" "${ANTHROPIC_AUTH_TOKEN:-unset}" "${ANTHROPIC_ORG_A_KEY:-unset}" "${ANTHROPIC_ORG_B_KEY:-unset}" "${ANTHROPIC_ORG_C_KEY:-unset}" "${ANTHROPIC_ORG_D_KEY:-unset}" "${LQ_API_KEY:-unset}" >> "$STUB_DIR/cred"
cat "$STUB_DIR/claude.json"
exit "$(cat "$STUB_DIR/claude.rc" 2>/dev/null || echo 0)"
SH
chmod +x "$W/claude.sh"
cat > "$W/preflight.sh" <<'SH'
#!/usr/bin/env bash
cat "$STUB_DIR/preflight" 2>/dev/null || echo PROCEED
SH
chmod +x "$W/preflight.sh"
export STUB_DIR="$W"

export STEERING_CULL_CLAUDE="$W/claude.sh"
cat > "$W/route-ok.mjs" <<'JS'
import { appendFileSync } from 'node:fs';
appendFileSync(process.env.ROUTE_ASK_LOG, `${process.argv.slice(2).join(' ')}\n`);
process.stdout.write(JSON.stringify({ alias: 'stub-routed-alias', effort_sent: process.env.STUB_EFFORT ?? null }));
JS
printf 'process.exit(3);\n' > "$W/route-fail.mjs"
export STEERING_CULL_ROUTE_MJS="$W/route-ok.mjs"
export STEERING_CULL_PREFLIGHT_CMD="$W/preflight.sh"
export STEERING_CULL_BACKEND=claude-cli
export STEERING_CULL_STATE_DIR="$W/state"
export CADENCE_ALERT_FILE="$W/alerts.log"
export CADENCE_ALERT_DEDUPE_DIR="$W/alert-sent"
export CADENCE_ALERT_STREAK_DIR="$W/skip-streak"
export CADENCE_ALERT_SEND_CMD="$W/send.sh"
printf '#!/bin/sh\nexit 0\n' > "$W/send.sh"; chmod +x "$W/send.sh"

PROP="$W/proposals"
INBOX="$W/sent.log"; : > "$INBOX"
export CP_STATE_DIR="$W/cp"; mkdir -p "$CP_STATE_DIR"
printf '{"chiefs":{"test-chief":{"mode":"t3","state":"active","threadId":"thread-test"},"new-chief":{"mode":"t3","state":"active","primary":true,"threadId":"thread-new"},"old-chief":{"mode":"t3","state":"retired","threadId":"thread-old"}}}\n' > "$CP_STATE_DIR/chief-target.json"

TODAY="2026-10-14"
export STEERING_CULL_DATE="$TODAY"

RESULT=$'## Proposal\n- [LOW] CLAUDE.md:10-12 — duplicate of a rule in docs\n- [LOW] CLAUDE.md:20 — stale pointer\n- [MEDIUM] CLAUDE.md:30-40 — behavioural rule, needs a judgement call\n- [LOW] /home/x/.claude/CLAUDE.md:5 — live file, always escalates\n- [LOW] ../outside/CLAUDE.md:1 — traversal, escalates\n- [LOW] misspelt.md:1 — not a repo file, escalates\n'
node -e 'console.log(JSON.stringify({type:"result",is_error:false,result:process.argv[1]}))' "$RESULT" > "$W/claude.json"
bash "$CAD" run --repo "$P" --proposal-dir "$PROP" --chief test-chief >"$W/run1.out" 2>&1
check "run exits 0" 0 $?
DOC="$PROP/steering-cull-$TODAY.md"
[ -f "$DOC" ] && pass "proposal doc written at the dated path" || fail "no proposal doc at $DOC"
has "doc carries the model output" "stale pointer" "$DOC"
has "doc counts 2 low repo cuts" "low: 2" "$DOC"
has "doc counts 4 escalated (medium, live, traversal, unknown path)" "escalated: 4" "$DOC"
has "the message to the named chief names the doc" "thread-test	steering-cull: proposal $DOC" "$INBOX"
has "and carries the counts" "2 low, 4 escalated" "$INBOX"

has "claude is asked about AGENTS.md too" "- $P/AGENTS.md" "$W/argv"
has "claude gets -p" "arg=-p" "$W/argv"
has "claude gets json output" "arg=json" "$W/argv"
has "claude gets plan permission mode" "arg=plan" "$W/argv"
has "claude is restricted to the Read tool" "arg=--tools" "$W/argv"
hasnt "claude never gets bypassPermissions" "bypassPermissions" "$W/argv"
has "claude runs in the repo" "cwd=$P" "$W/argv"
has "claude gets the routed model" "arg=stub-routed-alias" "$W/argv"
hasnt "claude gets no --effort when the router names none" "arg=--effort" "$W/argv"
check "the run asks for its own kind and records the ask" "ask --kind steering-cull --no-lanes --record" "$(cat "$W/route-asks")"

rm -f "$W/argv" "$DOC"
STUB_EFFORT=stub-effort bash "$CAD" run --repo "$P" --proposal-dir "$PROP" --chief test-chief >/dev/null 2>&1
check "claude gets the routed effort" "arg=stub-effort" "$(grep -A1 '^arg=--effort$' "$W/argv" | tail -n 1)"

rm -f "$W/argv" "$DOC"
STEERING_CULL_ROUTE_MJS="$REAL_ROOT/scripts/lanes/route.mjs" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$W/no-lane-policy.json" \
    bash "$CAD" run --repo "$P" --proposal-dir "$PROP" --chief test-chief >/dev/null 2>&1
check "the real row gives the model the site used before the row" "arg=sonnet" "$(grep -A1 '^arg=--model$' "$W/argv" | tail -n 1)"
hasnt "the real row passes no effort, as before the row" "arg=--effort" "$W/argv"
has "the ledger names the site's row" '"rule":"O2"' "$HIMMEL_ROUTE_LEDGER"

rm -f "$W/argv" "$DOC"
STEERING_CULL_ROUTE_MJS="$W/route-fail.mjs" bash "$CAD" run --repo "$P" --proposal-dir "$PROP" --chief test-chief >"$W/run-noroute.out" 2>&1
check "a failing router exits 1" 1 $?
[ ! -e "$W/argv" ] && pass "a failing router never calls claude" || fail "claude called with no routed model"
[ ! -e "$DOC" ] && pass "a failing router writes no doc" || fail "doc written with no routed model"
has "a failing router says so" "route.mjs gave no model" "$W/run-noroute.out"

rm -f "$W/argv" "$DOC"
echo "HOLD bank at 91%" > "$W/preflight"
bash "$CAD" run --repo "$P" --proposal-dir "$PROP" --chief test-chief >"$W/run3.out" 2>&1
check "held preflight exits 0" 0 $?
[ ! -e "$W/argv" ] && pass "held preflight never calls claude" || fail "claude called despite HOLD"
[ ! -e "$DOC" ] && pass "held preflight writes no doc" || fail "doc written despite HOLD"
rm -f "$W/preflight"

echo "skip alerts"
printf '%s\n' '#!/bin/sh' "echo \"\$1\" >> \"$W/skip-send.log\"" > "$W/skip-send.sh"; chmod +x "$W/skip-send.sh"
SK_SEND_PREV="$CADENCE_ALERT_SEND_CMD"; export CADENCE_ALERT_SEND_CMD="$W/skip-send.sh"
skip_rows() { local n; n="$(grep -c "steering-cull-skip" "$W/alerts.log" 2>/dev/null)"; echo "${n:-0}"; }
skip_sends() { local n; n="$(grep -c . "$W/skip-send.log" 2>/dev/null)"; echo "${n:-0}"; }
skip_reset() { rm -f "$W/argv" "$DOC" "$W/skip-send.log" "$W/preflight"; : > "$W/alerts.log"; rm -rf "$W/skip-streak" "$W/alert-sent"; }
skip_run() { printf '%s\n' "$1" > "$W/preflight"; rm -f "$W/argv" "$DOC"; bash "$CAD" run --repo "$P" --proposal-dir "$PROP" --chief test-chief >"$W/skip-run.out" 2>&1; }
skip_reset; skip_run PROCEED
[ -e "$W/argv" ] && pass "verdict 'PROCEED' runs claude" || fail "verdict 'PROCEED' did not run claude"
check "verdict 'PROCEED' writes no skip alert row" 0 "$(skip_rows)"
for v in BANK-STALE BANK-UNKNOWN; do
    skip_reset; skip_run "$v"
    [ ! -e "$W/argv" ] && pass "verdict '$v' never calls claude" || fail "verdict '$v' called claude"
    check "verdict '$v' writes a skip alert row" 1 "$(skip_rows)"
done
export CADENCE_PREFLIGHT_RETRY_SECS=0
cat > "$W/pf-silent.sh" <<'SH'
#!/bin/sh
n=$(cat "$STUB_DIR/pf.n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$STUB_DIR/pf.n"
[ "$n" -ge "$(cat "$STUB_DIR/pf.answer-at")" ] && { echo PROCEED; exit 0; }
echo "usage-preflight.sh: seam refused" >&2; exit 96
SH
chmod +x "$W/pf-silent.sh"
silent_run() {
    skip_reset
    rm -f "$W/pf.n"
    echo "$1" > "$W/pf.answer-at"
    STEERING_CULL_PREFLIGHT_CMD="$W/pf-silent.sh" bash "$CAD" run --repo "$P" --proposal-dir "$PROP" --chief test-chief >"$W/skip-run.out" 2>&1
}
silent_run 9; src=$?
check "a check that stays silent skips with rc 0" 0 "$src"
[ ! -e "$W/argv" ] && pass "a silent check never calls claude" || fail "claude called on a silent check"
has "a silent check logs its exit code and error line" "exit 96, usage-preflight.sh: seam refused" "$W/skip-run.out"
check "a silent check alerts the first time" "1:1" "$(grep -c 'steering-cull-skip bank preflight gave no answer twice' "$W/alerts.log"):$(skip_sends)"
check "exactly two attempts produce one row" "2:1" "$(cat "$W/pf.n"):$(skip_rows)"
STEERING_CULL_PREFLIGHT_CMD="$W/pf-silent.sh" bash "$CAD" run --repo "$P" --proposal-dir "$PROP" --chief test-chief >"$W/skip-run.out" 2>&1
check "continued silence logs the next skip without a second send" "2:1" "$(skip_rows):$(skip_sends)"
silent_run 2
[ -e "$W/argv" ] && pass "one silent answer then PROCEED runs claude" || fail "one silent answer lost the run"
check "one silent answer then PROCEED writes no alert row" 0 "$(skip_rows)"
for v in SKIPPED-BANK SKIPPED-FLEET; do
    skip_reset; skip_run "$v"; src=$?
    check "verdict '${v:-<empty>}' skips with rc 0" 0 "$src"
    [ ! -e "$W/argv" ] && pass "verdict '${v:-<empty>}' never calls claude" || fail "claude called on '${v:-<empty>}'"
    check "verdict '${v:-<empty>}' writes one skip alert row" 1 "$(skip_rows)"
    check "verdict '${v:-<empty>}': one skip sends nothing to the chief" 0 "$(skip_sends)"
done
skip_reset; skip_run SKIPPED-BANK; skip_run SKIPPED-BANK
check "two skips in a row write two rows" 2 "$(skip_rows)"
check "two skips in a row reach the chief once, at CRITICAL" "1:1" "$(skip_sends):$(grep -c '^\[CRITICAL\] steering-cull-skip' "$W/skip-send.log" 2>/dev/null)"
skip_reset; skip_run SKIPPED-BANK; skip_run PROCEED; skip_run SKIPPED-BANK
check "a run between two skips resets the streak: two rows, no chief send" "2:0" "$(skip_rows):$(skip_sends)"
export CADENCE_ALERT_SEND_CMD="$SK_SEND_PREV"; skip_reset

printf '{"type":"result","is_error":true,"result":"boom"}\n' > "$W/claude.json"
: > "$W/alerts.log"
bash "$CAD" run --repo "$P" --proposal-dir "$PROP" --chief test-chief >"$W/run4.out" 2>&1
check "claude error exits 1" 1 $?
has "claude error alerts" "steering-cull" "$W/alerts.log"
[ ! -e "$DOC" ] && pass "claude error writes no doc" || fail "doc written on claude error"

printf '{"type":"result","is_error":false}\n' > "$W/claude.json"
: > "$W/alerts.log"
bash "$CAD" run --repo "$P" --proposal-dir "$PROP" --chief test-chief >"$W/run4b.out" 2>&1
check "success flag without a result exits 1" 1 $?
has "missing result alerts" "empty-result" "$W/alerts.log"
[ ! -e "$DOC" ] && pass "missing result writes no doc" || fail "doc written with no result"

node -e 'console.log(JSON.stringify({type:"result",is_error:false,result:"- [MEDIUM] CLAUDE.md:1 — x\n"}))' > "$W/claude.json"
: > "$W/alerts.log"
bash "$CAD" run --repo "$P" --proposal-dir "$PROP" --chief no-such-chief >"$W/run5.out" 2>&1
check "a chief that is not registered exits 1" 1 $?
[ -f "$DOC" ] && pass "and still writes the doc" || fail "doc lost when the chief is not registered"
has "and alerts" "no-chief" "$W/alerts.log"
: > "$W/alerts.log"; : > "$W/send.fail"
bash "$CAD" run --repo "$P" --proposal-dir "$PROP" >"$W/run5b.out" 2>&1
check "a message that cannot be sent exits 1" 1 $?
has "and alerts with the doc" "not-sent" "$W/alerts.log"
rm -f "$W/send.fail"

cat > "$W/crontab.sh" <<'SH'
#!/usr/bin/env bash
f="$STUB_DIR/crontab.txt"
if [ "${1:-}" = "-l" ]; then [ -s "$f" ] && cat "$f" || { echo "no crontab for t" >&2; exit 1; }
else cat > "$f"; fi
SH
chmod +x "$W/crontab.sh"
export STEERING_CULL_CRONTAB="$W/crontab.sh"
export STEERING_CULL_RUNNER_DIR="$W/runner"
bash "$CAD" arm --dry-run --chief test-chief --proposal-dir "$PROP" >"$W/arm0.out" 2>&1
has "dry-run shows a weekly entry (Monday 07:00)" "00 07 * * 1" "$W/arm0.out"
[ ! -s "$W/crontab.txt" ] && pass "dry-run installs nothing" || fail "dry-run touched the crontab"
bash "$CAD" arm --chief test-chief --proposal-dir "$PROP" >"$W/arm1.out" 2>&1
check "arm exits 0" 0 $?
has "crontab carries the tag" "# HIMMEL-SteeringCull" "$W/crontab.txt"
has "runner calls run with the chief" "--chief test-chief" "$W/runner/steering-cull-cadence.sh"
bash "$CAD" arm --chief test-chief --proposal-dir "$PROP" >"$W/arm2.out" 2>&1
check "double arm refused" 3 $?
bash "$CAD" arm --proposal-dir "$PROP" --force >"$W/arm3.out" 2>&1
check "arm without --chief is accepted (resolved at run time)" 0 $?
hasnt "runner armed without --chief bakes none" "--chief" "$W/runner/steering-cull-cadence.sh"
( cd "$W" && bash "$CAD" arm --force --chief test-chief --proposal-dir rel/props ) >"$W/arm4.out" 2>&1
has "arm resolves a relative --proposal-dir to an absolute path" "$W/rel/props" "$W/runner/steering-cull-cadence.sh"
bash "$CAD" status >"$W/st.out" 2>&1
has "status reports ARMED" "ARMED" "$W/st.out"
cp "$W/crontab.txt" "$W/crontab.live"
printf '  # %s\n' "$(grep -F '# HIMMEL-SteeringCull' "$W/crontab.live" | head -1)" >"$W/crontab.txt"
bash "$CAD" status >"$W/st-paused.out" 2>&1
has "commented-out row reports not armed" "not armed" "$W/st-paused.out"
cp "$W/crontab.live" "$W/crontab.txt"
bash "$CAD" disarm >"$W/dis.out" 2>&1
check "disarm exits 0" 0 $?
hasnt "disarm removes the entry" "HIMMEL-SteeringCull" "$W/crontab.txt"

node -e 'console.log(JSON.stringify({type:"result",is_error:false,result:"- [LOW] CLAUDE.md:1 - x\n"}))' > "$W/claude.json"
: > "$W/alerts.log"; : > "$INBOX"
mkdir -p "$W/alert-sent"; : > "$W/alert-sent/steering-cull.no-chief"
bash "$CAD" run --repo "$P" --proposal-dir "$PROP" >"$W/run7.out" 2>&1
check "run without --chief exits 0" 0 $?
has "the running chief gets the message in its thread" "thread-new	steering-cull: proposal $DOC" "$INBOX"
hasnt "nobody else gets it" "thread-test" "$INBOX"
hasnt "no alert is raised" "no-chief" "$W/alerts.log"
if [ -e "$W/alert-sent/steering-cull.no-chief" ]; then fail "the alert of an earlier run is still open"; else pass "the alert of an earlier run is cleared"; fi

printf '{"chiefs":{"old-chief":{"mode":"t3","state":"retired","primary":true,"threadId":"thread-old"}}}\n' > "$CP_STATE_DIR/chief-target.json"
: > "$W/alerts.log"; : > "$INBOX"
bash "$CAD" run --repo "$P" --proposal-dir "$PROP" >"$W/run7c.out" 2>&1
check "no running chief exits 1 (alert path)" 1 $?
check "a retired chief gets nothing" "" "$(cat "$INBOX")"
has "no running chief raises the shared cadence alert" "no-chief" "$W/alerts.log"
has "the alert names the proposal doc" "$DOC" "$W/alerts.log"

cat > "$W/lane.sh" <<'SH'
#!/usr/bin/env bash
{ printf 'cwd=%s\n' "$PWD"; printf 'arg=%s\n' "$@"; printf 'tools=%s\n' "${HIMMEL_API_TOOLS:-}"; printf 'acct=%s\n' "${HIMMEL_API_ACCOUNT:-}"; } >> "$STUB_DIR/lane-argv"
cat "$STUB_DIR/claude.json"
SH
chmod +x "$W/lane.sh"
export STEERING_CULL_API_LANE="$W/lane.sh"
node -e 'console.log(JSON.stringify({type:"result",is_error:false,result:"- [LOW] CLAUDE.md:1 - x\n"}))' > "$W/claude.json"
rm -f "$W/argv" "$W/lane-argv"
: > "$INBOX"; : > "$W/alerts.log"
printf '{"chiefs":{"new-chief":{"mode":"t3","state":"active","primary":true,"threadId":"thread-new"}}}\n' > "$CP_STATE_DIR/chief-target.json"

rm -f "$W/cred"
env -u STEERING_CULL_BACKEND -u HIMMEL_API_LANE -u HIMMEL_API_ACCOUNT ANTHROPIC_API_KEY=dummy-not-a-key ANTHROPIC_AUTH_TOKEN=dummy-not-a-token ANTHROPIC_ORG_A_KEY=dummy-not-a-key ANTHROPIC_ORG_B_KEY=dummy-not-a-key ANTHROPIC_ORG_C_KEY=dummy-not-a-key ANTHROPIC_ORG_D_KEY=dummy-not-a-key LQ_API_KEY=dummy-not-a-key bash "$CAD" run --repo "$P" --proposal-dir "$PROP" >"$W/run8d.out" 2>&1
check "default backend with the lane off exits 0" 0 $?
[ "$(cat "$W/cred" 2>/dev/null)" = "key=unset auth=unset orga=unset orgb=unset orgc=unset orgd=unset lq=unset" ] && pass "the claude-cli launch drops an exported API key, auth token, all four org keys and LQ key" || fail "the claude-cli launch inherited an API credential: $(cat "$W/cred" 2>/dev/null)"
hasnt "the default backend never refuses on the API lane" "HIMMEL_API_LANE=on" "$W/run8d.out"
[ -e "$W/argv" ] && [ ! -e "$W/lane-argv" ] && pass "default backend runs the subscription claude, not the API lane" || fail "default backend did not run on the subscription"
_argv_flat="$(tr '\n' ' ' < "$W/argv" 2>/dev/null)"
case "$_argv_flat" in
    *"arg=--tools arg=Read arg=--allowedTools arg=Read "*) pass "the default backend grants the Read tool only, in both --tools and --allowedTools" ;;
    *) fail "the default backend's tool grant is not Read in both flags: $_argv_flat" ;;
esac
rm -f "$W/argv"
env -u STEERING_CULL_BACKEND HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A bash "$CAD" run --repo "$P" --proposal-dir "$PROP" >"$W/run8e.out" 2>&1
check "default backend with the lane on exits 0" 0 $?
[ -e "$W/argv" ] && [ ! -e "$W/lane-argv" ] && pass "the lane being on does not move the default off the subscription" || fail "default backend reached the API lane"
rm -f "$W/argv" "$W/lane-argv"

STEERING_CULL_BACKEND=bogus bash "$CAD" run --repo "$P" --proposal-dir "$PROP" >"$W/run8a.out" 2>&1
check "unknown backend exits 1" 1 $?
[ ! -e "$W/argv" ] && [ ! -e "$W/lane-argv" ] && pass "unknown backend calls no model" || fail "model called for an unknown backend"

STEERING_CULL_BACKEND=claude-api bash "$CAD" run --repo "$P" --proposal-dir "$PROP" >"$W/run8b.out" 2>&1
check "claude-api with the lane off exits 1" 1 $?
has "lane-off refusal says no fallback" "no claude-cli fallback" "$W/run8b.out"
[ ! -e "$W/argv" ] && [ ! -e "$W/lane-argv" ] && pass "lane-off calls no model, no subscription fallback" || fail "model called with the lane off"

echo "HOLD bank at 91%" > "$W/preflight"
HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=B STEERING_CULL_BACKEND=api bash "$CAD" run --repo "$P" --proposal-dir "$PROP" >"$W/run8c.out" 2>&1
check "api backend runs even while the bank is held" 0 $?
rm -f "$W/preflight"
has "lane gets -p" "arg=-p" "$W/lane-argv"
has "lane gets json output" "arg=json" "$W/lane-argv"
has "lane gets plan permission mode" "arg=plan" "$W/lane-argv"
has "lane gets a budget cap" "arg=--max-budget-usd" "$W/lane-argv"
has "lane tool grant is Read only" "tools=Read" "$W/lane-argv"
has "lane runs on the chosen account" "acct=B" "$W/lane-argv"
hasnt "lane argv never carries bypassPermissions" "bypassPermissions" "$W/lane-argv"
hasnt "lane argv never carries --tools (the lane adds its own)" "arg=--tools" "$W/lane-argv"
[ ! -e "$W/argv" ] && pass "api backend never runs the subscription claude" || fail "subscription claude ran on the api backend"
has "api run still delivers to the chief" "thread-new	steering-cull: proposal" "$INBOX"
rm -f "$W/lane-argv"
HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=D STEERING_CULL_BACKEND=api bash "$CAD" run --repo "$P" --proposal-dir "$PROP" >"$W/run8dd.out" 2>&1
check "api backend on account D exits 0" 0 $?
has "lane runs on account D" "acct=D" "$W/lane-argv"
rm -f "$W/lane-argv"
HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=E STEERING_CULL_BACKEND=api bash "$CAD" run --repo "$P" --proposal-dir "$PROP" >"$W/run8ee.out" 2>&1
check "api backend on account E exits 1" 1 $?
[ ! -e "$W/lane-argv" ] && pass "account E calls no model" || fail "the lane ran on account E"

bash "$CAD" arm --force --chief test-chief --proposal-dir "$PROP" --backend claude-api >"$W/arm8a.out" 2>&1
check "arm --backend claude-api without an account is refused" 1 $?
bash "$CAD" arm --force --chief test-chief --proposal-dir "$PROP" --backend claude-api --api-account auto >"$W/arm8auto.out" 2>&1
check "arm --backend claude-api --api-account auto is refused (decision 525)" 1 $?
has "the auto refusal names the accepted accounts" "A, B, C or D" "$W/arm8auto.out"
bash "$CAD" arm --force --chief test-chief --proposal-dir "$PROP" --backend claude-api --api-account C --dry-run >"$W/arm8c.out" 2>&1
check "arm --backend claude-api --api-account C is accepted" 0 $?
bash "$CAD" arm --force --chief test-chief --proposal-dir "$PROP" --backend claude-api --api-account D --dry-run >"$W/arm8dd.out" 2>&1
check "arm --backend claude-api --api-account D is accepted" 0 $?
bash "$CAD" arm --force --chief test-chief --proposal-dir "$PROP" --backend claude-api --api-account E --dry-run >"$W/arm8ee.out" 2>&1
check "arm --backend claude-api --api-account E is refused" 1 $?
has "the E refusal names the accepted accounts" "A, B, C or D" "$W/arm8ee.out"
bash "$CAD" arm --force --chief test-chief --proposal-dir "$PROP" --backend claude-api --api-account B >"$W/arm8b.out" 2>&1
check "arm --backend claude-api --api-account B exits 0" 0 $?
has "runner bakes the backend" "STEERING_CULL_BACKEND=claude-api" "$W/runner/steering-cull-cadence.sh"
has "runner bakes the lane switch" "HIMMEL_API_LANE=on" "$W/runner/steering-cull-cadence.sh"
has "runner bakes the account" "HIMMEL_API_ACCOUNT=B" "$W/runner/steering-cull-cadence.sh"
bash "$CAD" arm --force --chief test-chief --proposal-dir "$PROP" >"$W/arm8c.out" 2>&1
check "a default arm exits 0" 0 $?
has "a default arm bakes claude-cli" "STEERING_CULL_BACKEND=claude-cli" "$W/runner/steering-cull-cadence.sh"
hasnt "a default arm never bakes the API lane switch" "HIMMEL_API_LANE=on" "$W/runner/steering-cull-cadence.sh"
hasnt "a default arm never bakes an API account" "HIMMEL_API_ACCOUNT" "$W/runner/steering-cull-cadence.sh"
bash "$CAD" arm --force --chief test-chief --proposal-dir "$PROP" --api-account A >"$W/arm8e.out" 2>&1
check "a default arm with --api-account is refused" 1 $?
bash "$CAD" arm --force --chief test-chief --proposal-dir "$PROP" --backend claude-cli >"$W/arm8d.out" 2>&1
check "arm --backend claude-cli exits 0" 0 $?
has "an explicit claude-cli arm pins the backend against an inherited env" "STEERING_CULL_BACKEND=claude-cli" "$W/runner/steering-cull-cadence.sh"
has "a claude-cli runner loads the OAuth token file" "export CLAUDE_CODE_OAUTH_TOKEN" "$W/runner/steering-cull-cadence.sh"
has "a claude-cli runner names the default token path" "$HOME/.himmel/secrets/claude-oauth-token" "$W/runner/steering-cull-cadence.sh"
bash "$CAD" arm --force --chief test-chief --proposal-dir "$PROP" --backend claude-api --api-account B >"$W/arm8f.out" 2>&1
check "arm --backend claude-api exits 0 again" 0 $?
hasnt "a claude-api runner never loads the OAuth token file" "CLAUDE_CODE_OAUTH_TOKEN" "$W/runner/steering-cull-cadence.sh"
# shellcheck source=../lib/cadence-format.sh
. "$REAL_ROOT/scripts/lib/cadence-format.sh"
check "a claude-api runner carries the current format stamp" "$CADENCE_RUNNER_FORMAT_VERSION" "$(cadence_runner_stamp "$W/runner")"

bash "$CAD" arm --force --chief test-chief --proposal-dir "$PROP" --backend claude-cli >"$W/arm9.out" 2>&1
check "a claude-cli runner carries the current format stamp" "$CADENCE_RUNNER_FORMAT_VERSION" "$(cadence_runner_stamp "$W/runner")"
TOK="fixture-token-not-a-secret-7"
tok_block() { awk '/^# cron cannot read the macOS Keychain login/ { p = 1 } p { print } p && /^fi$/ { exit }' "$W/runner/steering-cull-cadence.sh"; }
tok_block >"$W/tokblock.sh"
# shellcheck disable=SC2016  # the child script's own expansion must stay literal
printf '%s' 'printf %s "${CLAUDE_CODE_OAUTH_TOKEN-UNSET}"' >"$W/tokchild.sh"
check "the emitted token block was found" 1 "$([ -s "$W/tokblock.sh" ] && echo 1 || echo 0)"
# shellcheck disable=SC2030,SC2031  # each run sets its own env inside a subshell on purpose
tok_run() {
    ( unset CLAUDE_CODE_OAUTH_TOKEN HIMMEL_CLAUDE_TOKEN_FILE
      [ "$1" = - ] || export HIMMEL_CLAUDE_TOKEN_FILE="$1"
      [ "$2" = - ] || export CLAUDE_CODE_OAUTH_TOKEN="$2"
      sh -c '. "$1"; sh "$2"' tokblock "$W/tokblock.sh" "$W/tokchild.sh" )
}
# shellcheck disable=SC2030,SC2031
tok_noise() {
    ( unset CLAUDE_CODE_OAUTH_TOKEN HIMMEL_CLAUDE_TOKEN_FILE
      [ "$1" = - ] || export HIMMEL_CLAUDE_TOKEN_FILE="$1"
      sh -c '. "$1"' tokblock "$W/tokblock.sh" 2>&1 )
}
printf '%s\n' "$TOK" >"$W/tokfile"
check "the token block exports the fixture token when the variable is unset" "$TOK" "$(tok_run "$W/tokfile" -)"
check "the token block prints nothing, so the token is never echoed" "" "$(tok_noise "$W/tokfile")"
check "a missing token file changes nothing" "UNSET" "$(tok_run "$W/no-such-token-file" -)"
check "a missing token file prints nothing" "" "$(tok_noise "$W/no-such-token-file")"
printf '  %s \r\n' "$TOK" >"$W/tokfile-ws"
check "surrounding whitespace and CR are stripped" "$TOK" "$(tok_run "$W/tokfile-ws" -)"
printf '\n' >"$W/tokfile-blank"
check "a blank token file exports nothing" "UNSET" "$(tok_run "$W/tokfile-blank" -)"
check "a token already in the environment is kept, the file is not read" "preset-value" "$(tok_run "$W/tokfile" preset-value)"
mkdir -p "$HOME/.himmel/secrets"; printf '%s\n' "$TOK" >"$HOME/.himmel/secrets/claude-oauth-token"
check "with no override the default path under the arming home is read" "$TOK" "$(tok_run - -)"
bash "$CAD" arm --force --chief test-chief --proposal-dir "$PROP" --backend claude-cli >"$W/arm10.out" 2>&1
check "re-arming with the token file in place exits 0" 0 $?
hasnt "the runner file never holds the token value" "$TOK" "$W/runner/steering-cull-cadence.sh"
bash "$CAD" disarm >/dev/null 2>&1

[ ! -e "$HOME/.himmel/state/cadence-skip-streak" ] && pass "no skip-streak state lands under the home directory" || fail "skip-streak state landed under the home directory"

echo "steering-cull-cadence: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
