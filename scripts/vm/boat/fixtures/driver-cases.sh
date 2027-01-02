#!/usr/bin/env bash
# driver-cases.sh — offline boat-run.sh cases, one per private network namespace.
# Usage (inside netns.sh): driver-cases.sh <case-dir> <case-name>
# shellcheck disable=SC2329,SC1091
set -u
umask 022
CASE="$1" NAME="$2"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BOAT="$HERE/.."
RUN_SH="$BOAT/boat-run.sh"
KEY="boat_$(printf %s {0..9} {a..p})"
KEY_SHA="$(printf %s "$KEY" | sha256sum | cut -d' ' -f1)"
ACCT=acct_1
T0=1797768000
bad=0

ok() { local n="$1"; shift; if "$@"; then echo "ok $NAME: $n"; else echo "bad $NAME: $n (rc=${rc:-}) $(head -c 600 "$CASE/err" 2>/dev/null)"; bad=1; fi; }
rc_is() { [ "$rc" -eq "$1" ]; }
said() { grep -qF -- "$1" "$CASE/err"; }
requests() { [ -f "$CASE/requests.jsonl" ] && jq -r '"\(.method) \(.path)"' "$CASE/requests.jsonl"; }
no_requests() { [ ! -s "$CASE/requests.jsonl" ]; }
count_req() { requests | grep -c -- "^$1" ; }

gate() {
    local file="$1" kind="$2" plan="$3" decision="$4" date="${5:-2026-12-19T09:00:00Z}" extra="${6-}"
    [ -n "$extra" ] || extra='{}'
    jq -cn --arg g "$kind" --arg p "$plan" --arg d "$decision" --arg date "$date" --arg a "$ACCT" --argjson x "$extra" \
        '{gate: $g, decision: $d, account_id: $a, plan: $p, date: $date, recorded_by: "operator"} + $x' >"$CASE/evidence/gates/$file.json"
}
oc1_extra() {
    jq -cn --arg s "$KEY_SHA" '{key_sha256: $s, key_id: "key_1", expires_at: "2027-01-15T00:00:00Z", trial_end: "2026-12-27T00:00:00Z", environment_id: "env_1", environment_version: 1}'
}
limits() {
    jq -cn '{canStart: true, billingStatus: "trialing", nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 2,
        sandboxPlanKey: "trial", subscriptionTrialEndsAt: "2026-12-27T00:00:00Z", trialComputeUsedSeconds: 0, trialComputeCapSeconds: 90000,
        starts: {unlimited: false, minute: {limit: 5, used: 0}, hour: {limit: 25, used: 0}, day: {limit: 75, used: 0}}}'
}
fake() { jq -c "$1" "$CASE/fake.json" >"$CASE/fake.tmp" && mv "$CASE/fake.tmp" "$CASE/fake.json"; }

setup() {
    mkdir -p "$CASE/evidence/gates" "$CASE/inputs" "$CASE/forge" "$CASE/keyring" "$CASE/state"
    echo '{"trial":{"share":1,"active":3},"plan_mid":{"share":1,"active":7},"plan_A":{"share":0.25,"active":7},"plan_B":{"share":0.5,"active":11},"plan_C":{"share":0.75,"day_share":0.997,"active":25}}' | jq -c 'map_values(.usd_hour = 0.1)' >"$CASE/boat-limits.json"
    export HOME="$CASE/home-root" TMPDIR="$CASE/home-root/himmel_tmp/run.case"
    mkdir -p "$TMPDIR/stubs" && ln -s "$TMPDIR/stubs" "$CASE/stubs"
    printf '#!/bin/sh\necho "b false"\n' >"$CASE/stubs/busctl"
    cat >"$CASE/stubs/secret-tool" <<EOF
#!/bin/bash
verb="\$1"; shift
name="" scope=user
while [ "\$#" -gt 0 ]; do
    case "\$1" in
        key) name="\$2"; shift 2 ;;
        project) scope=project; shift 2 ;;
        --label) shift 2 ;;
        *) shift ;;
    esac
done
f='$CASE/keyring/'"\$scope.\$name"
case "\$verb" in
    lookup) [ -f "\$f" ] && cat "\$f" ;;
    store) cat >"\$f" ;;
    search) exit 0 ;;
    *) exit 1 ;;
esac
EOF
    chmod +x "$CASE/stubs/busctl" "$CASE/stubs/secret-tool"
    export PATH="$CASE/stubs:$PATH" XDG_RUNTIME_DIR="$CASE" HIMMEL_SECRETS_KEYRING=on
    printf %s "$KEY" >"$CASE/keyring/user.BOAT_API_KEY"
    printf 'scripts/a/test-a.sh\n' >"$CASE/inputs/poc-suites.txt"
    cp "$BOAT/model-case.jsonl" "$CASE/inputs/model-case.jsonl"
    printf 'PUBLIC\n' >"$CASE/forge/visibility"
    printf '%040d\n' 1 >"$CASE/forge/on-main"
    jq -cn --arg a "$ACCT" --arg c "$(printf '%040d' 1)" \
        --arg p "$(sha256sum "$CASE/inputs/poc-suites.txt" | cut -d' ' -f1)" --arg m "$(sha256sum "$CASE/inputs/model-case.jsonl" | cut -d' ' -f1)" \
        '{account_id: $a, plan: "trial", run_commit: $c, poc_suites_sha256: $p, model_case_sha256: $m, ticket: "T-0", run_budget_usd: 2, month_budget_usd: 7}' >"$CASE/state/config.json"
    gate golive go-live both yes
    gate oc1 oc1 trial yes 2026-12-19T09:00:00Z "$(oc1_extra)"
    gate oc4 oc4 both yes 2026-12-19T09:00:00Z '{"cleanup_survives_withdrawal": true}'
    gate oc5 oc5 both yes
    echo "$T0" >"$CASE/clock"
    jq -cn --arg a "$ACCT" --arg s "$KEY_SHA" --argjson l "$(limits)" \
        '{account_id: $a, key_sha256: $s, key_id: "key_1", environment_id: "env_1", environment_version: 1, limits: $l, sandboxes: []}' >"$CASE/fake.json"
    node "$HERE/fake-boat-api.mjs" "$CASE" &
    FAKE=$!
    trap 'kill "$FAKE" 2>/dev/null' EXIT
    for _ in $(seq 100); do [ -s "$CASE/fake.port" ] && break; sleep 0.05; done
    port="$(cat "$CASE/fake.port")"
    export HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_API="http://127.0.0.1:$port/api/v1" \
        HIMMEL_BOAT_STATE="$CASE/state" HIMMEL_BOAT_EVIDENCE="$CASE/evidence" HIMMEL_BOAT_INPUTS="$CASE/inputs" \
        HIMMEL_BOAT_CLOCK="$CASE/clock" HIMMEL_BOAT_FORGE="$CASE/forge" LAUNCH_GUEST_COST_LEDGER="$CASE/ledger/vm-cost.jsonl"
    printf %s "$KEY" >"$CASE/observe.key"
}

boat() { bash "$RUN_SH" "$@" >"$CASE/out" 2>"$CASE/err"; rc=$?; }

lib() {
    export BOAT_STATE="$CASE/state" BOAT_ACCOUNTS_DIR="$CASE/evidence/accounts" BOAT_ACCOUNT="$ACCT" BOAT_GATES_DIR="$CASE/evidence/gates" BOAT_NOW="$T0"
    . "$BOAT/lib/boat-gates.sh"
    . "$BOAT/lib/boat-ledger.sh"
}

seed_live() {
    local survives="$1"
    boat enroll
    [ "$rc" = 0 ] || { echo "bad $NAME: seed enroll rc=$rc $(cat "$CASE/err")"; exit 1; }
    lib
    boat_append run "$(jq -cn --argjson d $((T0 + 7200)) --argjson s "$survives" '{run_id: "run1", plan: "trial", account_id: "acct_1", key_id: "key_1", cap_deadline: $d, opt_in: "flag",
        grant: {cleanup_survives_withdrawal: $s}, entries: [{op: "create", role: "golden", state: "live", id: "sbx_000001", ttl: 3600, reservation: {wall: 3600, weighted: 1800, hours: 0.5, usd: 0.018}}]}')"
    fake '.sandboxes = [{id: "sbx_000001", labels: {"himmel-run": "run1", "himmel-role": "golden"}, createdByApiKey: {id: "key_1"}}]
        | .usage = {sbx_000001: {dollars: 0.004, seconds: 400, billingMultiplier: 0.5}}'
    : >"$CASE/requests.jsonl"
}
release() {
    local file="$1" i="$2" cause="$3" outcome="$4" proof="$5" date="${6:-2026-12-20T11:00:00Z}"
    jq -cn --arg a "$ACCT" --argjson i "$i" --arg c "$cause" --arg o "$outcome" --arg d "$date" \
        "{gate: \"release\", decision: \"yes\", account_id: \$a, date: \$d, recorded_by: \"operator\", run_id: \"run1\", entry: \$i, cause: \$c, outcome: \$o, proof: $proof}" >"$CASE/evidence/gates/release-$file.json"
    boat release --record "$CASE/evidence/gates/release-$file.json"
}
seed_intent() {
    lib
    boat_append run "$(jq -c --argjson t "$T0" '.entries[0] = {op: "create", role: "golden", state: "held", cause: "unresolved-intent", idempotency_key: "idem-1", ttl: 3600,
        attempts: [{send_at: $t}], reservation: .entries[0].reservation}' "$CASE/state/runs/run1.json")"
    fake '.sandboxes = []'
}
SKEY="boat_successor$(printf %s {0..9} {a..f})"
successor() {
    local filter="${1:-.}" sexp="${2:-2027-03-01T00:00:00Z}" proof sha
    sha="$(printf %s "$SKEY" | sha256sum | cut -d' ' -f1)"
    proof="$(jq -cn '{account_id: "acct_1", original_key_id: "key_1", successor_key_id: "key_2", ref: "support#1"}' | jq -c "$filter")"
    gate oc1 oc1 trial yes 2026-12-19T09:00:00Z "$(oc1_extra | jq -c '.expires_at = "2026-12-20T11:00:00Z"')"
    gate inv oc1 trial yes 2026-12-20T09:00:00Z "$(jq -cn --arg s "$sha" --argjson p "$proof" --arg e "$sexp" '{purpose: "inventory", original_key_id: "key_1", key_id: "key_2", key_sha256: $s, expires_at: $e, visibility_proof: $p}')"
    printf %s "$SKEY" >"$CASE/keyring/user.BOAT_API_KEY_SUCCESSOR"
    fake ".key_sha256 = \"$sha\" | .key_id = \"key_2\""
}
starts() { grep -c . "$CASE/state/starts.jsonl"; }
paid20_config() {
    jq -c '.plan = "paid20"' "$CASE/state/config.json" >"$CASE/c" && cp "$CASE/c" "$CASE/state/config.json"
    gate oc1p oc1 paid20 yes 2026-12-19T09:00:00Z "$(oc1_extra)"
    gate oc3 oc3 paid20 yes 2026-12-20T09:00:00Z '{"plan_key": "plan_mid", "price_dollars": 3}'
    fake '.limits |= (.billingStatus = "active" | .sandboxPlanKey = "plan_mid" | .sandboxPlanDollars = 3 | .subscriptionCurrentPeriodEnd = "2027-01-20T00:00:00Z"
        | .planIncluded = {vmHoursRemaining: 100, periodEnd: "2027-01-20T00:00:00Z"} | .startLimitsWithWallet = null | .maxActiveSandboxes = 10
        | .starts = {minute: {limit: 12, used: 0}, hour: {limit: 60, used: 0}, day: {limit: 200, used: 0}})'
}
yes100() {
    case "$1" in
        go-live | oc5) gate "y-$1" "$1" paid100 yes 2026-12-19T09:00:30Z ;;
        oc4) gate y-oc4 oc4 paid100 yes 2026-12-19T09:00:30Z "{\"cleanup_survives_withdrawal\": ${2:-true}}" ;;
        oc6) gate y-oc6 oc6 paid100 yes 2026-12-19T10:00:00Z "$(jq -cn --arg s "plan_${2:-A}" '{price_dollars: 7, plan_key: $s, asked_at: "2026-12-19T09:30:00Z", quote_ref: "note#1"}')" ;;
        oc1) gate y-oc1 oc1 paid100 yes 2026-12-19T11:00:00Z "$(oc1_extra | jq -c '. + {extra_starts: "fail", auto_topup: "off", wallet_dollars: 0}')" ;;
    esac
}
use_plan() { jq -c --arg p "$1" '.plan = $p' "$CASE/state/config.json" >"$CASE/c" && cp "$CASE/c" "$CASE/state/config.json"; }
paid100_limits() {
    fake '.limits |= (.billingStatus = "active" | .sandboxPlanKey = "plan_A" | .sandboxPlanDollars = 7 | .subscriptionCurrentPeriodEnd = "2027-01-20T00:00:00Z"
        | .planIncluded = {vmHoursRemaining: 100, periodEnd: "2027-01-20T00:00:00Z"} | .startLimitsWithWallet = null | .wallet = {balanceDollars: 0}
        | .keepGoing = {mode: "fail"} | .maxActiveSandboxes = 500 | .activeSandboxes = 0 | .nextStartDollars = 0
        | .starts = {minute: {limit: 40, used: 0}, hour: {limit: 400, used: 0}, day: {limit: 1000, used: 0}})'
    jq -c .limits "$CASE/fake.json" >"$CASE/limits.good"
}
good_limits() { fake ".limits = $(cat "$CASE/limits.good")"; }
paid100_config() {
    local g
    use_plan paid100
    for g in go-live oc4 oc5 oc6 oc1; do yes100 "$g"; done
    paid100_limits
}
record() { jq -c "$2" "$CASE/evidence/gates/$1.json" >"$CASE/record.tmp" && mv "$CASE/record.tmp" "$CASE/evidence/gates/$1.json"; }
granted_are() { [ "$(jq -c 'map(.id)' "$CASE/granted.json" 2>/dev/null)" = "$1" ]; }
run100() { boat run --plan paid100 --waves "$1" --billed --log "$CASE/run-$2.log"; }
seed_live100() {
    seed_live "$1"
    paid100_config
    boat_append run "$(jq -c '.plan = "paid100"' "$CASE/state/runs/run1.json")"
}
hold_lock() { (exec 8>"$CASE/boat-account-$ACCT.lock"; flock 8; : >"$CASE/held"; exec sleep "$1") >/dev/null 2>&1 & for _ in $(seq 100); do [ -e "$CASE/held" ] && break; sleep 0.05; done; }
# flock_codes <code>...: the next run-lock calls (flock -n) end with these codes; after them the real flock answers.
REAL_FLOCK="$(type -P flock)"
flock_codes() {
    printf '%s\n' "$@" >"$CASE/flock.codes"
    cat >"$CASE/stubs/flock" <<EOF
#!/bin/bash
if [ "\$1" = -n ] && read -r code <'$CASE/flock.codes'; then
    sed 1d '$CASE/flock.codes' >'$CASE/flock.rest'; mv '$CASE/flock.rest' '$CASE/flock.codes'
    exit "\$code"
fi
exec '$REAL_FLOCK' "\$@"
EOF
    chmod +x "$CASE/stubs/flock"
}
lock_failure_named() { [ "$(grep -c 'lock call' "$CASE/err")" -gt 0 ]; }
no_lock_failure_named() { ! lock_failure_named; }
run_setup() {
    local plan="${1:-trial}" s
    for s in a b c d e f; do printf 'scripts/%s/test-%s.sh\n' "$s" "$s"; done >"$CASE/inputs/poc-suites.txt"
    jq -c --arg p "$(sha256sum "$CASE/inputs/poc-suites.txt" | cut -d' ' -f1)" '.poc_suites_sha256 = $p' "$CASE/state/config.json" >"$CASE/c" && cp "$CASE/c" "$CASE/state/config.json"
    boat enroll
    [ "$rc" = 0 ] || { echo "bad $NAME: enroll rc=$rc $(cat "$CASE/err")"; exit 1; }
    case "$plan" in paid20) paid20_config ;; paid100) paid100_config ;; esac
    : >"$CASE/requests.jsonl"
}
entry() { jq -r ".entries[0].$1" "$CASE/state/runs/run1.json"; }
ledger_rows() { grep -c . "$CASE/ledger/vm-cost.jsonl" 2>/dev/null || true; }

model_setup() {
    unset LUNA_VAULT_PATH LUNA_VAULT HANDOVER_DIR
    run_setup
    cat >"$CASE/stub.js" <<'JS'
const http = require("http"), fs = require("fs");
const [, , portFile, logFile] = process.argv;
http.createServer((req, res) => {
  const send = (code, obj) => { res.writeHead(code, { "content-type": "application/json" }); res.end(JSON.stringify(obj)); };
  req.on("data", () => {});
  req.on("end", () => {
    fs.appendFileSync(logFile, req.method + " " + req.url + "\n");
    if (req.url === "/credits") return send(200, { data: { total_credits: 50, total_usage: 0 } });
    if (req.url === "/key") return send(200, { data: { limit_remaining: 40 } });
    const usage = { prompt_tokens: 40, completion_tokens: 12, cost: Number(process.env.STUB_COST || 0.0001) };
    if (process.env.STUB_NOCOST) delete usage.cost;
    send(Number(process.env.STUB_STATUS || 200), { choices: [{ message: { role: "assistant", content: process.env.STUB_BAD ? "nope" : '{"status":"ok","count":3}' } }], usage });
  });
}).listen(0, "127.0.0.1", function () { fs.writeFileSync(portFile, String(this.address().port)); });
JS
    env STUB_STATUS="${STUB_STATUS:-200}" STUB_BAD="${STUB_BAD:-}" STUB_NOCOST="${STUB_NOCOST:-}" STUB_COST="${STUB_COST:-}" node "$CASE/stub.js" "$CASE/up.port" "$CASE/upstream.log" &
    UP=$!
    for _ in $(seq 100); do [ -s "$CASE/up.port" ] && break; sleep 0.05; done
    cat >"$CASE/secrets-stub" <<EOF
#!/bin/bash
env | cut -d= -f1 >"$CASE/proxy-env"
while [ "\$1" != "--" ]; do shift; done
shift
export OPENROUTER_TEST_API_KEY="sk-or-v1-$(printf %s {0..9} {a..j})"
exec "\$@"
EOF
    chmod +x "$CASE/secrets-stub"
    export HIMMEL_SLIM_SECRETS_BIN="$CASE/secrets-stub" HIMMEL_VERIFY_DIR="$CASE/verify" HIMMEL_SLIM_UPSTREAM
    HIMMEL_SLIM_UPSTREAM="http://127.0.0.1:$(cat "$CASE/up.port")"
    bash "$HERE/sshd-fixture.sh" start "$CASE/sshd" 2222 "${SSHD_PERMIT:-18765}" || { echo "bad $NAME: sshd fixture"; exit 1; }
    trap 'kill "$FAKE" "$UP" "$(cat "$CASE/sshd/sshd.pid" "$CASE/sshd/launcher.pid" 2>/dev/null)" 2>/dev/null' EXIT
    mkdir -p "$CASE/guest-home" && ln -s "$(cd "$BOAT/../../.." && pwd)" "$CASE/guest-home/himmel"
    fake ".ssh = {authorized_keys: \"$CASE/sshd/authorized_keys\", endpoint: \"127.0.0.1:2222\", host_key: \"$(cut -d' ' -f1,2 "$CASE/sshd/${SSHD_HOSTKEY:-host}.pub")\"} | .real_guest = [\"listen\", \"echo\", \"model\"]"
}
proxy_up() {
    local d="$1"; shift
    mkdir -p "$d"
    env MAX_CASES=1 bash "$BOAT/../../verify/openrouter-slim-runner.sh" --billed --host-proxy --port-file "$d/port.json" \
        --dataset "$BOAT/model-case.jsonl" --family claude --proxy-log "$d/receipt.jsonl" "$@" >"$d/out" 2>&1 &
    for _ in $(seq 200); do [ -s "$d/port.json" ] && return 0; sleep 0.05; done
    echo "bad $NAME: proxy did not start: $(cat "$d/out")"; exit 1
}
post() {
    local to="$1" from="${2:-$1}" body
    body="$(node -e 'const c=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8").split("\n")[0]);process.stdout.write(JSON.stringify({model:"anthropic/claude-haiku-5.5",case:c.id,provider:"Anthropic",digest:require("crypto").createHash("sha256").update(JSON.stringify(c)).digest("hex")}))' "$BOAT/model-case.jsonl")"
    curl -s -o /dev/null -w '%{http_code}' --max-time 10 -H "x-slim-token: $(jq -r .token "$from/port.json")" -d "$body" "http://127.0.0.1:$(jq -r .port "$to/port.json")/case"
}
accept() {
    local HERE="$BOAT"
    (
        log() { :; }
        log_event() { :; }
        . "$BOAT/lib/boat-model.sh"
        model_fail() { echo "$1"; return 5; }
        model_accept "$CASE/r.jsonl" "$1"
    )
}
model_run() { boat run --plan trial --waves 2 --billed --model-check --log "$CASE/run.log"; }
model_result() { jq -r 'select(.step == "model") | .result + ":" + (.reason // "")' "$CASE/run.log"; }
chats() { cat "$CASE/upstream.log" 2>/dev/null | grep -c 'POST /chat/completions'; }
all_deleted() { jq -e '.sandboxes | all(.deleted)' "$CASE/fake.json" >/dev/null; }
token_sends() { jq -r 'select(.body.command == "# himmel:model 18765") | .body.stdin_sha' "$CASE/requests.jsonl" | grep -c . ; }

setup

case "$NAME" in
preflight-control)
    boat preflight
    ok "exit 0" rc_is 0
    ok "no request" no_requests ;;
forbidden-env-refused)
    for v in ANTHROPIC_API_KEY GH_TOKEN OPENROUTER_TEST_API_KEY BOAT_API_KEY; do
        env "$v=x" bash "$RUN_SH" preflight >"$CASE/out" 2>"$CASE/err"; rc=$?
        ok "$v exit 2" rc_is 2
        ok "$v named" said "$v"
    done
    ok "no request" no_requests ;;
slim-override-refused-live)
    for v in HIMMEL_SLIM_UPSTREAM HIMMEL_VERIFY_DIR MAX_DAILY_USD LAUNCH_GUEST_COST_LEDGER HIMMEL_BOAT_API; do
        env -i PATH="$PATH" HOME="$HOME" "$v=x" bash "$RUN_SH" preflight >"$CASE/out" 2>"$CASE/err"; rc=$?
        ok "$v exit 2" rc_is 2
        ok "$v named" said "$v"
    done
    ok "no request" no_requests ;;
run-option-value-and-optin-refused)
    boat run --plan trial --waves 1 --log
    ok "an option with no value: exit 2" rc_is 2
    ok "value named" said "missing option value"
    boat run --plan trial --waves 2,2 --billed --log "$CASE/run.log"
    ok "a repeated width: exit 2" rc_is 2
    ok "repeat named" said "may appear once"
    boat run --plan trial --waves 3 --billed --log "$CASE/run.log"
    ok "a trial wave of 3: exit 2" rc_is 2
    ok "width named" said "at most 2 wide"
    boat run --plan trial --waves 1 --log "$CASE/run.log"
    ok "no billed opt-in: exit 2" rc_is 2
    ok "opt-in named" said "--billed"
    ok "no request" no_requests ;;
key-shaped-arg-refused)
    boat teardown --run "sk-or-v1-abc"
    ok "exit 2" rc_is 2
    ok "reason" said "key-shaped" ;;
boat-key-shape-arg-refused)
    boat teardown --run "$KEY"
    ok "exit 2" rc_is 2
    ok "reason" said "key-shaped" ;;
stale-commit-refused)
    printf '%040d\n' 2 >"$CASE/forge/on-main"
    boat preflight
    ok "exit 2" rc_is 2
    ok "reason" said "origin/main" ;;
digest-changed-refused)
    echo extra >>"$CASE/inputs/poc-suites.txt"
    boat preflight
    ok "exit 2" rc_is 2
    ok "reason" said "digest changed" ;;
visibility-private-or-unknown-refused)
    for v in PRIVATE ""; do
        echo "$v" >"$CASE/forge/visibility"
        boat preflight
        ok "'$v' exit 2" rc_is 2
    done ;;
oc1-environment-required)
    for field in environment_id environment_version; do
        gate oc1 oc1 trial yes 2026-12-19T09:00:00Z "$(oc1_extra | jq -c --arg f "$field" 'del(.[$f])')"
        for verb in preflight enroll run; do
            args=()
            [ "$verb" != run ] || args=(--plan trial --waves 1 --billed --log "$CASE/run.log")
            boat "$verb" "${args[@]}"
            ok "no $field: $verb exit 2" rc_is 2
            ok "no $field: $verb names it" said "oc1 attests no environment id and version"
        done
    done
    ok "no request" no_requests
    gate oc1 oc1 trial yes 2026-12-19T09:00:00Z "$(oc1_extra)"
    boat preflight
    ok "control" rc_is 0 ;;
oc1-environment-missing-with-held-entry)
    seed_live true
    jq -c '.entries[0] |= (.state = "held" | .cause = "malformed-id")' "$CASE/state/runs/run1.json" >"$CASE/r" && cp "$CASE/r" "$CASE/state/runs/run1.json"
    gate oc1 oc1 trial yes 2026-12-19T09:00:00Z "$(oc1_extra | jq -c 'del(.environment_id)')"
    boat run --plan trial --waves 1 --billed --log "$CASE/run.log"
    ok "exit 6" rc_is 6
    ok "both named" said "oc1 attests no environment id and version; entries stay held"
    ok "no request" no_requests ;;
oc4-gate-required)
    mv "$CASE/evidence/gates/oc4.json" "$CASE/oc4.saved"
    boat preflight
    ok "missing: exit 2" rc_is 2
    ok "missing: named" said "oc4"
    mv "$CASE/oc4.saved" "$CASE/evidence/gates/oc4.json"
    boat preflight
    ok "control" rc_is 0 ;;
gate-negative-refused)
    gate later go-live trial no 2026-12-20T09:00:00Z
    boat preflight
    ok "a later trial no beats an earlier both yes" rc_is 2
    gate later2 go-live both yes 2026-12-20T10:00:00Z
    boat preflight
    ok "a later both yes beats it" rc_is 0 ;;
gate-equal-dates-refused)
    gate dup go-live trial yes
    boat preflight
    ok "exit 2" rc_is 2 ;;
gate-malformed-refused)
    echo '{"gate":' >"$CASE/evidence/gates/golive.json"
    boat preflight
    ok "exit 2" rc_is 2 ;;
gate-malformed-withdrawal-refused)
    gate golive go-live both yes 2026-12-19T09:00:00Z
    boat preflight
    ok "control" rc_is 0
    gate withdrawn go-live both no 2026-12-20
    boat preflight
    ok "a withdrawal with an unparsable date refuses" rc_is 2 ;;
gate-mistyped-plan-withdrawal-refused)
    gate golive go-live both yes 2026-12-19T09:00:00Z
    gate withdrawn go-live paid-20 no 2026-12-20T09:00:00Z
    boat preflight
    ok "a withdrawal naming no known plan refuses" rc_is 2 ;;
gate-recorder-refused)
    gate golive go-live both yes 2026-12-19T09:00:00Z '{"recorded_by": "chief"}'
    boat preflight
    ok "chief without quote_ref" rc_is 2
    gate golive go-live both yes 2026-12-19T09:00:00Z '{"recorded_by": "chief", "quote_ref": "note#1"}'
    boat preflight
    ok "control" rc_is 0 ;;
gate-wrong-plan-refused)
    gate golive go-live paid20 yes
    boat preflight
    ok "exit 2" rc_is 2 ;;
oc3-cutoff)
    lib
    export BOAT_NOW=$((T0 + 8 * 86400))
    for row in "2026-12-24T23:59:59Z:0" "2026-12-25T00:00:00Z:1" "2026-12-25T00:00:01Z:1"; do
        gate oc3 oc3 paid20 yes "${row%:*}"
        boat_oc3_timely; rc=$?
        ok "${row%:*}" rc_is "${row##*:}"
    done ;;
oc3-timely-then-no)
    lib
    export BOAT_NOW=$((T0 + 8 * 86400))
    gate oc3 oc3 paid20 yes 2026-12-21T00:00:00Z
    gate oc3no oc3 paid20 no 2026-12-26T00:00:00Z
    boat_oc3_timely; rc=$?
    ok "withdrawn" rc_is 1 ;;
oc3-malformed-withdrawal)
    lib
    export BOAT_NOW=$((T0 + 8 * 86400))
    gate oc3 oc3 paid20 yes 2026-12-21T00:00:00Z
    gate oc3no oc3 paid20 no 2026-12-26
    boat_oc3_timely; rc=$?
    ok "an unparsable withdrawal refuses" rc_is 2 ;;
oc3-withdrawal-without-account-refused)
    lib
    export BOAT_NOW=$((T0 + 8 * 86400))
    gate oc3 oc3 paid20 yes 2026-12-21T00:00:00Z
    boat_oc3_timely; rc=$?
    ok "control: timely" rc_is 0
    gate oc3no oc3 paid20 no 2026-12-26T00:00:00Z '{"account_id": null}'
    boat_oc3_timely; rc=$?
    ok "a null account_id refuses" rc_is 2
    gate oc3no oc3 paid20 no 2026-12-26T00:00:00Z
    jq -c 'del(.account_id)' "$CASE/evidence/gates/oc3no.json" >"$CASE/w.tmp" && mv "$CASE/w.tmp" "$CASE/evidence/gates/oc3no.json"
    boat_oc3_timely; rc=$?
    ok "a missing account_id refuses" rc_is 2
    ok "no request" no_requests ;;
billed-optin-required)
    seed_live true
    boat gate-check --run run1 --action model
    ok "recorded opt-in allows" grep -qx allow "$CASE/out"
    jq -c 'del(.opt_in)' "$CASE/state/runs/run1.json" >"$CASE/r" && cp "$CASE/r" "$CASE/state/runs/run1.json"
    boat gate-check --run run1 --action model
    ok "no opt-in: exit 2" rc_is 2
    ok "no opt-in: no allow" test ! -s "$CASE/out"
    ok "no request" no_requests ;;
enroll-first-use)
    boat enroll
    ok "exit 0" rc_is 0
    ok "account record" test -f "$CASE/evidence/accounts/$ACCT.json"
    ok "ledger created empty" test -f "$CASE/ledger/vm-cost.jsonl" -a ! -s "$CASE/ledger/vm-cost.jsonl"
    ok "identity then list" test "$(requests | tr '\n' ' ')" = "GET /me GET /limits GET /sandboxes?createdByApiKeyId=key_1 "
    ok "api-key-value-in-header" jq -es 'all(.[]; .bearer_ok and .org == "personal" and .content_type == null)' "$CASE/requests.jsonl"
    ok "curl-exec-observed" test "$(sort -u "$CASE/exec.log")" = "argv0=/usr/bin/curl first=-q env=HOME,PATH key_in_argv=false body_in_argv=false"
    ok "api-key-not-in-argv-or-files" test -z "$(grep -rlF "$KEY" "$CASE/state" "$CASE/evidence" "$CASE/out" "$CASE/err" "$CASE/exec.log" "$CASE/requests.jsonl" 2>/dev/null)"
    boat enroll
    ok "second enrollment refused" rc_is 2 ;;
curl-argv-leak-mutant)
    HIMMEL_BOAT_CURL_LEAK=1 boat enroll
    ok "the fake still got a valid request" test "$rc" = 0
    ok "the observer records the leak" grep -q key_in_argv=true "$CASE/exec.log" ;;
resolver-missing-key-exit2)
    mv "$CASE/keyring/user.BOAT_API_KEY" "$CASE/key.saved"
    boat enroll
    ok "exit 2" rc_is 2
    ok "no request" no_requests ;;
key-digest-mismatch-no-request)
    printf %s "boat_$(printf 'z%.0s' {1..24})" >"$CASE/keyring/user.BOAT_API_KEY"
    boat enroll
    ok "exit 2" rc_is 2
    ok "no request" no_requests ;;
key-project-scope-preferred-refused)
    printf %s "boat_$(printf 'project%.0s' 1 2 3)00" >"$CASE/keyring/project.BOAT_API_KEY"
    boat enroll
    ok "exit 2" rc_is 2
    ok "no request" no_requests ;;
enroll-key-local-only)
    rm "$CASE/keyring/user.BOAT_API_KEY"
    printf '%s\n' "$KEY" | bash "$RUN_SH" enroll-key >"$CASE/out" 2>"$CASE/err"; rc=$?
    ok "exit 0" rc_is 0
    ok "digest only" test "$(cat "$CASE/out")" = "key_sha256 $KEY_SHA"
    ok "no request" no_requests
    printf %s "boat_$(printf 'project%.0s' 1 2 3)00" >"$CASE/keyring/project.BOAT_API_KEY"
    printf '%s\n' "$KEY" | bash "$RUN_SH" enroll-key >"$CASE/out" 2>"$CASE/err"; rc=$?
    ok "shadowing project key: exit 2" rc_is 2 ;;
enroll-needs-oc4-and-oc5)
    for g in golive oc1 oc4 oc5; do
        cp "$CASE/evidence/gates/$g.json" "$CASE/$g.saved"
        rm "$CASE/evidence/gates/$g.json"
        boat enroll
        ok "$g missing: exit 2" rc_is 2
        cp "$CASE/$g.saved" "$CASE/evidence/gates/$g.json"
    done
    ok "no request" no_requests ;;
enroll-refuses-nonempty-account)
    fake '.sandboxes = [{id: "sbx_000009", labels: {}}]'
    boat enroll
    ok "exit 2" rc_is 2
    ok "no account record" test ! -e "$CASE/evidence/accounts/$ACCT.json" ;;
enroll-refuses-used-starts)
    fake '.limits.starts.day.used = 1'
    boat enroll
    ok "exit 2" rc_is 2 ;;
wrong-principal-no-start)
    fake '.account_id = "acct_other"'
    boat enroll
    ok "exit 5" rc_is 5
    ok "only /me" test "$(requests)" = "GET /me" ;;
team-wallet-no-start)
    fake '.limits.teamId = "team_1"'
    boat enroll
    ok "exit 5" rc_is 5 ;;
list-page-error-unreadable)
    fake '.faults = [{method: "GET", path: "^/sandboxes", status: 500, times: -1}]'
    boat enroll
    ok "exit 5" rc_is 5
    ok "no account record" test ! -e "$CASE/evidence/accounts/$ACCT.json" ;;
admission)
    boat enroll
    ok "enrolled" rc_is 0
    lib
    r="$(boat_reservation 3600 0.5 0.1)"
    ok "units-normalised" jq -e '.wall == 3600 and .weighted == 1800 and .hours == 0.5 and .usd == 0.05' <<<"$r"
    p="$(boat_price trial)"; rc=$?
    ok "the price is the plan's own" test "$rc:$p" = "0:0.1"
    adm() {
        boat_admission trial "$(limits | jq -c "${1:-.}")" "${2:-$T0}" "$r" "${3:-{\}}" '{"run_id":"run1","run":2,"month":7}' >"$CASE/out"
        rc=$?
    }
    adm; ok "control admits" rc_is 0
    refuses() { adm "$1" "${3:-$T0}" "${4:-{\}}"; ok "$2 refused" test "$rc:$(cat "$CASE/out")" = "4:$2"; }
    adm '.billingStatus = "active"'; ok "an active trial account admits" rc_is 0
    refuses '.billingStatus = "past_due"' account-cannot-start
    refuses '.canStart = false' account-cannot-start
    gate oc3 oc3 paid20 yes 2026-12-19T09:00:00Z '{"plan_key": "plan_mid", "price_dollars": 3}'
    for row in active:0: trialing:4:account-cannot-start; do
        IFS=: read -r status want reason <<<"$row"
        boat_admission paid20 "$(limits | jq -c --arg s "$status" '.billingStatus = $s | .sandboxPlanKey = "plan_mid" | .planIncluded = {vmHoursRemaining: 100, periodEnd: "2027-01-20T00:00:00Z"}')" \
            "$T0" "$r" '{}' '{"run_id":"run1","run":2,"month":7}' >"$CASE/out"; rc=$?
        ok "paid20 with billingStatus $status" test "$rc:$(cat "$CASE/out")" = "$want:$reason"
    done
    refuses '.starts.minute = {limit: 12, used: 9}' remote-window-minute
    adm '.starts.minute = {limit: 12, used: 8}'; ok "admission-at-8-of-12" rc_is 0
    refuses '.activeSandboxes = 2' active-cap
    refuses '.nextStartDollars = 0.1' next-start-paid
    refuses '.nextStartDollars = null' next-start-paid
    gate oc1 oc1 trial yes 2026-12-19T09:30:00Z "$(oc1_extra | jq -c '. + {extra_starts: "wallet", auto_topup: "off", wallet_dollars: 8}')"
    w='.keepGoing = {mode: "wallet", enabled: false} | .wallet = {balanceDollars: 5} | .startLimitsWithWallet = {perDay: 6000, perHour: 2400, perMinute: 240}'
    adm "$w"; ok "wallet: a free start" rc_is 0
    adm "$w | .wallet.balanceDollars = 0"; ok "wallet: a free start with an empty wallet" rc_is 0
    adm "$w | .nextStartDollars = 0.5 | .starts.day.used = 75"; ok "wallet: a paid start past the day of the plan" rc_is 0
    refuses "$w | .nextStartDollars = 0.5 | .wallet.balanceDollars = 0" "starts-used-up: the included starts are used, and the wallet does not cover a paid start"
    refuses "$w | .nextStartDollars = 6" "starts-used-up: the included starts are used, and the wallet does not cover a paid start"
    refuses "$w | .wallet.balanceDollars = 9" wallet-changed
    refuses "$w | .keepGoing.enabled = true" extra-starts-not-wallet
    refuses "$w | del(.wallet)" missing-counter
    refuses "$w | .nextStartDollars = null" next-start-paid
    refuses "$w | .nextStartDollars = 0.5 | del(.startLimitsWithWallet)" missing-counter
    refuses "$w | .starts.day.used = 60" remote-window-day
    refuses "$w | .nextStartDollars = 0.5 | .starts.day.used = 4800" remote-window-day
    gate oc1 oc1 trial yes 2026-12-19T09:00:00Z "$(oc1_extra)"
    refuses 'del(.starts.hour.used)' missing-counter
    refuses . stale-limits $((T0 - 31))
    refuses '.trialComputeUsedSeconds = 71000' trial-compute
    refuses '.subscriptionTrialEndsAt = "2026-12-20T12:30:00Z"' period-rollover
    refuses . local-window-minute "$T0" '{"minute": 0}'
    adm . "$T0" '{"minute": 99}'; ok "override-only-tightens control" rc_is 0
    for i in 1 2 3 4 5; do boat_start_record "a$i" 60; boat_start_result "a$i" ok; done
    export BOAT_NOW=$((T0 + 119)); refuses . local-window-minute $((T0 + 119))
    export BOAT_NOW=$((T0 + 120)); adm "." "$BOAT_NOW"; ok "window-minute-boundary-trial" rc_is 0
    export BOAT_NOW=$T0
    boat_start_record a6 60
    refuses '.starts.minute.used = 3' remote-window-minute
    echo '{}' >"$CASE/boat-limits.json"
    adm; ok "a trial with no entry is refused" test "$rc:$(cat "$CASE/out")" = "4:own-limits: $CASE/boat-limits.json has no entry for trial"
    boat_admission paid20 "$(limits)" "$T0" "$r" '{}' '{"run_id":"run1","run":2,"month":7}' >"$CASE/out"; rc=$?
    ok "a smaller paid plan with no entry is refused" test "$rc:$(cat "$CASE/out")" = "4:own-limits: $CASE/boat-limits.json has no entry for plan_mid"
    rm "$CASE/boat-limits.json"
    adm; ok "a trial with no settings file is refused" test "$rc:$(cat "$CASE/out")" = "4:own-limits: $CASE/boat-limits.json has no entry for trial" ;;
price-missing)
    jq -c 'del(.trial.usd_hour)' "$CASE/boat-limits.json" >"$CASE/c" && mv "$CASE/c" "$CASE/boat-limits.json"
    run_setup trial
    boat run --plan trial --waves 1 --billed --log "$CASE/run.log"
    ok "a run with no price: exit 4" rc_is 4
    ok "a run with no price: the file and the field are named" said "own-limits: $CASE/boat-limits.json has no usd_hour for trial"
    ok "a run with no price: no start" test "$(count_req POST)" = 0 ;;
admission-budgets)
    boat enroll
    lib
    r="$(boat_reservation 3600 0.5 0.1)"
    seed() { boat_append run "$(jq -cn --arg id "$2" --argjson e "$1" '{run_id: $id, plan: "trial", account_id: "acct_1", key_id: "key_1", entries: $e}')"; }
    bud() { boat_admission trial "$(limits)" "$T0" "$r" '{}' '{"run_id":"run1","run":2,"month":7}' >"$CASE/out"; rc=$?; }
    seed '[{"op":"create","role":"golden","state":"settled","idempotency_key":"i1","booking":{"usd":7},"row":"{\"ts\":\"2026-11-15T00:00:00Z\"}"}]' run0
    bud; ok "last month's booking does not count" test "$rc:$(cat "$CASE/out")" = "0:"
    seed '[{"op":"create","role":"golden","state":"settled","idempotency_key":"i1","booking":{"usd":7},"row":"{\"ts\":\"2026-12-02T00:00:00Z\"}"}]' run0
    bud; ok "this month's booking counts" test "$rc:$(cat "$CASE/out")" = "4:month-budget"
    seed '[]' run0
    seed '[{"op":"create","role":"golden","state":"void","idempotency_key":"i1","reservation":{"usd":5}}]' run1
    bud; ok "a void entry does not spend the run budget" test "$rc:$(cat "$CASE/out")" = "0:" ;;
journal-crash-tail-applied)
    seed_live true
    lib
    cp "$CASE/evidence/accounts/$ACCT.json" "$CASE/record.before"
    cp -a "$CASE/state" "$CASE/state.before"
    boat_start_record a1 60
    cp "$CASE/record.before" "$CASE/evidence/accounts/$ACCT.json"
    cp "$CASE/state.before/meta.json" "$CASE/state/meta.json"
    cp "$CASE/state.before/starts.jsonl" "$CASE/state/starts.jsonl"
    boat_check_state; rc=$?
    ok "one tail line applied" rc_is 0
    ok "row present once" test "$(grep -c '"a1"' "$CASE/state/starts.jsonl")" = 1 ;;
stale-state-copy-and-restore)
    seed_live true
    cp -a "$CASE/state" "$CASE/stale"
    lib
    boat_start_record a1 60
    cp "$CASE/stale/meta.json" "$CASE/state/meta.json"
    cp "$CASE/stale/starts.jsonl" "$CASE/state/starts.jsonl"
    boat recover
    ok "stale copy: exit 2" rc_is 2
    ok "stale copy: zero calls" no_requests
    boat restore
    ok "no reconcile record: exit 2" rc_is 2
    gate rec reconcile trial yes 2026-12-20T11:00:00Z '{"scope": {"account": "acct_1"}, "loss_date": "2026-12-20T10:00:00Z"}'
    # Ubuntu 24.04's mv has no --exchange, even on a filesystem that supports it.
    cat >"$CASE/stubs/mv" <<'EOF'
#!/bin/sh
for arg do
    [ "$arg" != --exchange ] || exit 1
done
exec /usr/bin/mv "$@"
EOF
    chmod +x "$CASE/stubs/mv"
    boat restore
    ok "restored" rc_is 0
    ok "restore makes no call" no_requests
    ok "history rebuilt" grep -q '"a1"' "$CASE/state/starts.jsonl"
    ok "old state kept" cmp "$CASE/stale/meta.json" "$CASE"/state.kept-*/meta.json
    ok "no marker published" test ! -e "$CASE/state/restore.marker"
    boat recover
    ok "recover proceeds" rc_is 0 ;;
restore-broken-chain-blocked)
    seed_live true
    sed -i '2s/sbx_000001/sbx_000002/' "$CASE/evidence/accounts/$ACCT.journal.jsonl" # gnu-ok: Linux namespace fixture
    gate rec reconcile trial yes 2026-12-20T11:00:00Z '{"scope": {"account": "acct_1"}, "loss_date": "2026-12-20T10:00:00Z"}'
    boat restore
    ok "exit 2" rc_is 2
    ok "no call" no_requests ;;
teardown-success)
    seed_live true
    boat teardown --run run1
    ok "exit 0" rc_is 0
    ok "settled" test "$(entry state)" = settled
    ok "one ledger row" test "$(ledger_rows)" = 1
    ok "usage booked" jq -e '.usd == 0.004 and .usd_source == "boat-usage" and .vm == "sbx_000001"' "$CASE/ledger/vm-cost.jsonl"
    ok "delete-confirm-header-exact" jq -es '[.[] | select(.method == "DELETE")] | length == 1 and .[0].confirm == "sbx_000001" and .[0].content_type == null' "$CASE/requests.jsonl"
    : >"$CASE/requests.jsonl"
    boat teardown --run run1
    ok "teardown-twice-idempotent: exit 2" rc_is 2
    ok "teardown-twice-idempotent: zero calls" no_requests
    ok "one row still" test "$(ledger_rows)" = 1 ;;
missing-usage-worst-case)
    seed_live true
    fake '.usage = {}'
    boat recover
    ok "exit 0" rc_is 0
    ok "worst case booked" jq -e '.usd == 0.018 and .usd_source == "boat-worst-case"' "$CASE/ledger/vm-cost.jsonl" ;;
identity-conflict-held)
    seed_live true
    fake '.sandboxes[0].labels["himmel-run"] = "other"'
    boat recover
    ok "exit 6" rc_is 6
    ok "held" test "$(entry cause)" = identity-conflict
    ok "no DELETE" test "$(count_req DELETE)" = 0 ;;
operation-blocked-held)
    seed_live true
    fake '.delete_status = "blocked"'
    boat recover
    ok "exit 6" rc_is 6
    ok "held" test "$(entry cause)" = operation-unproven
    boat recover
    ok "no second DELETE" test "$(count_req DELETE)" = 1
    ok "still held" test "$rc:$(entry cause)" = 6:operation-unproven
    fake '.delete_statuses = ["completed"]'
    boat recover
    ok "a later completed status settles it" test "$rc:$(entry state)" = 0:settled
    ok "still one DELETE" test "$(count_req DELETE)" = 1 ;;
operation-blocked-retried)
    seed_live true
    fake '.delete_status = "pending" | .delete_statuses = ["processing", "blocked", "blocked", "completed"]'
    boat recover
    ok "exit 0" rc_is 0
    ok "settled" test "$(entry state)" = settled
    ok "one DELETE" test "$(count_req DELETE)" = 1 ;;
lost-operation-id-held)
    seed_live true
    fake '.faults = [{method: "DELETE", path: "^/sandboxes/", status: 500, times: 1}]'
    boat recover
    ok "exit 6" rc_is 6
    ok "held" test "$(entry cause)" = lost-operation
    boat recover
    ok "no second DELETE" test "$(count_req DELETE)" = 1 ;;
unrecorded-label-held)
    seed_live true
    fake '.sandboxes += [{id: "sbx_000077", labels: {"himmel-run": "run1"}}]'
    boat recover
    ok "exit 6" rc_is 6
    ok "the stray is not deleted" test "$(count_req DELETE)" = 1
    ok "run not clear" test "$(jq -r '.inventory // "none"' "$CASE/state/runs/run1.json")" != clear ;;
matrix-later-no)
    seed_live true
    gate later go-live trial no 2026-12-20T09:00:00Z
    boat recover
    ok "with survival: cleanup runs, exit 0" rc_is 0 ;;
matrix-later-no-without-survival)
    seed_live false
    gate later go-live trial no 2026-12-20T09:00:00Z
    boat recover
    ok "exit 6" rc_is 6
    ok "zero calls" no_requests ;;
matrix-oc1-withdrawn)
    seed_live true
    gate later oc1 trial no 2026-12-20T09:00:00Z
    boat recover
    ok "exit 6" rc_is 6
    ok "zero calls" no_requests ;;
gate-oc1-both-withdrawal-refused)
    seed_live true
    gate later oc1 both no 2026-12-20T09:00:00Z
    boat preflight
    ok "preflight: exit 2" rc_is 2
    boat run --plan trial --waves 1 --billed --log "$CASE/run.log"
    ok "run: exit 2" rc_is 2
    boat recover
    ok "recover: exit 6" rc_is 6
    ok "zero calls" no_requests ;;
gate-withdrawal-without-account-refused)
    gate golive go-live both yes 2026-12-19T09:00:00Z
    gate withdrawn go-live both no 2026-12-20T09:00:00Z '{"account_id": null}'
    boat preflight
    ok "a null account_id refuses" rc_is 2
    gate withdrawn go-live both no 2026-12-20T09:00:00Z
    jq -c 'del(.account_id)' "$CASE/evidence/gates/withdrawn.json" >"$CASE/w.tmp" && mv "$CASE/w.tmp" "$CASE/evidence/gates/withdrawn.json"
    boat preflight
    ok "a missing account_id refuses" rc_is 2 ;;
gate-two-records-in-one-file-refused)
    gate golive go-live both yes 2026-12-19T09:00:00Z
    boat preflight
    ok "control" rc_is 0
    jq -cn --arg a "$ACCT" '{gate: "go-live", decision: "no", account_id: $a, plan: "both", date: "2026-12-20T09:00:00Z", recorded_by: "operator"}' >>"$CASE/evidence/gates/golive.json"
    boat preflight
    ok "two records in one file refuse" rc_is 2 ;;
withdrawal-before-delete)
    seed_live true
    gate later oc1 trial no 2026-12-20T09:00:00Z
    mv "$CASE/evidence/gates/later.json" "$CASE/withdrawal.json"
    fake ".on_request = {method: \"GET\", path: \"^/sandboxes/sbx\", file: \"$CASE/evidence/gates/later.json\", content: $(jq -Rs . "$CASE/withdrawal.json")}"
    boat recover
    ok "exit 6" rc_is 6
    ok "no DELETE" test "$(count_req DELETE)" = 0
    ok "entry stays live" test "$(entry state)" = live ;;
external-teardown-locked-run)
    seed_live true
    exec 8>"$CASE/boat-run-run1.lock"
    flock 8
    boat teardown --run run1
    ok "exit 6" rc_is 6
    ok "a held lock is no failed call" no_lock_failure_named
    ok "zero calls" no_requests ;;
release-deleted-dashboard)
    seed_live false
    release r 0 no-authority deleted '{source: "dashboard", ref: "shot#1", id: "sbx_000002"}'
    ok "another id refused" rc_is 2
    release r 0 no-authority deleted '{source: "dashboard", ref: "shot#1", id: "sbx_000001"}'
    ok "exit 0" rc_is 0
    ok "settled" test "$(entry state)" = settled
    ok "worst case" jq -e '.usd == 0.018 and .usd_source == "boat-worst-case"' "$CASE/ledger/vm-cost.jsonl"
    ok "no call" no_requests ;;
release-wrong-cause-and-lock)
    seed_live true
    fake '.faults = [{method: "DELETE", path: "^/sandboxes/", status: 500, times: 1}]'
    boat recover
    ok "held" test "$(entry cause)" = lost-operation
    release r 0 operation-unproven deleted '{source: "support", ref: "t1", id: "sbx_000001"}'
    ok "wrong cause" rc_is 2
    release r 0 lost-operation void '{source: "support", ref: "t1", id: "sbx_000001"}'
    ok "outcome does not fit" rc_is 2
    exec 8>"$CASE/boat-run-run1.lock"
    flock 8
    release r 0 lost-operation delete-recorded '{source: "support", ref: "t1", id: "sbx_000001"}'
    ok "held run lock" rc_is 2
    exec 8>&-
    release r 0 lost-operation delete-recorded '{source: "support", ref: "t1", id: "sbx_000001"}'
    ok "delete never accepted: live" test "$rc:$(entry state)" = 0:live
    boat recover
    ok "then cleaned" test "$rc:$(entry state)" = 0:settled ;;
unsent-intent-voided)
    seed_live true
    lib
    boat_append run "$(jq -c '.entries[0] = {op: "fork", role: "shard", state: "intent", idempotency_key: "idem-9", source: "sbx_000001", ttl: 3600, attempts: [],
        reservation: .entries[0].reservation}' "$CASE/state/runs/run1.json")"
    fake '.sandboxes = []'
    boat recover
    ok "a fork never sent is void, not held" test "$(entry state)" = void ;;
write-off-chain)
    seed_live true
    seed_intent
    release r 0 unresolved-intent written-off '{}' 2026-12-20T12:00:00Z
    ok "too early" rc_is 2
    later=$((T0 + 86400 + 3600))
    echo "$later" >"$CASE/clock"
    release r 0 unresolved-intent written-off '{}' 2026-12-21T12:00:00Z
    ok "exit 0" rc_is 0
    ok "written off with obligation" test "$(entry state):$(entry obligation)" = written-off:true
    ok "unlinked row" jq -es 'length == 1 and .[0].vm == "unlinked-idem-1" and .[0].usd == 0.018' "$CASE/ledger/vm-cost.jsonl"
    boat recover
    ok "obligation keeps the run uncleared" rc_is 6
    release s 0 obligation obligation-linked '{source: "support", ref: "t2", idempotency_key: "idem-1", id: "sbx_000001"}' 2026-12-21T12:30:00Z
    ok "linked" test "$rc:$(entry state)" = 0:live-after-write-off
    fake '.sandboxes = [{id: "sbx_000001", labels: {"himmel-run": "run1", "himmel-role": "golden"}, createdByApiKey: {id: "key_1"}}]'
    boat recover
    ok "cleaned" test "$rc:$(entry state):$(entry obligation)" = 0:written-off:false
    ok "never a second row" test "$(ledger_rows)" = 1 ;;
unresolved-intent-linked-and-void)
    seed_live true
    seed_intent
    release r 0 unresolved-intent linked '{source: "dashboard", ref: "shot", idempotency_key: "idem-1", id: "sbx_000001"}'
    ok "labels are never proof" rc_is 2
    release r 0 unresolved-intent void '{source: "support", ref: "t", idempotency_key: "idem-2"}'
    ok "wrong key" rc_is 2
    release r 0 unresolved-intent void '{source: "support", ref: "t", idempotency_key: "idem-1"}'
    ok "void" test "$rc:$(entry state)" = 0:void
    ok "no row" test "$(ledger_rows)" = 0 ;;
sighting-held-then-not-ours)
    seed_live true
    fake '.sandboxes += [{id: "sbx_000077", labels: {"himmel-run": "run1"}}]'
    boat recover
    ok "exit 6" rc_is 6
    ok "sighting recorded" jq -e '.sightings | length == 1 and .[0].id == "sbx_000077" and .[0].state == "held"' "$CASE/state/runs/run1.json"
    jq -cn --arg a "$ACCT" '{gate: "release", decision: "yes", account_id: $a, date: "2026-12-20T11:00:00Z", recorded_by: "operator", run_id: "run1", sighting: "sbx_000077", cause: "unrecorded", outcome: "not-ours", proof: {source: "dashboard", ref: "x"}}' >"$CASE/evidence/gates/sight.json"
    boat release --record "$CASE/evidence/gates/sight.json"
    ok "closed" rc_is 0
    boat recover
    ok "run clear" test "$rc:$(jq -r .inventory "$CASE/state/runs/run1.json")" = 0:clear
    ok "the stray was never deleted" test "$(count_req "DELETE /sandboxes/sbx_000077")" = 0 ;;
reconcile-terminal-read)
    seed_live true
    boat reconcile --run run1
    ok "open entry refused" rc_is 2
    boat recover
    : >"$CASE/requests.jsonl"
    fake '.usage.sbx_000001.dollars = 0.006'
    boat reconcile --run run1
    ok "exit 0" rc_is 0
    ok "variance recorded" jq -e '.booked_usd == 0.004 and .usage_usd == 0.006' "$CASE/evidence/reconcile/run1.jsonl"
    ok "no second row" test "$(ledger_rows)" = 1
    ok "reads only" test "$(requests | grep -vc '^GET ')" = 0 ;;
reconcile-operator-record)
    seed_live true
    boat recover
    : >"$CASE/requests.jsonl"
    gate rec reconcile trial yes 2026-12-20T11:00:00Z '{"scope": {"run": "run1"}}'
    boat reconcile --run run1
    ok "closed locally" test "$rc:$(jq -r .terminal_read "$CASE/state/runs/run1.json")" = 0:operator
    ok "no call" no_requests ;;
successor-binding-local)
    gate inv oc1 trial yes 2026-12-20T09:00:00Z '{"purpose": "inventory", "original_key_id": "key_9"}'
    printf '%s\n' "$SKEY" | bash "$RUN_SH" enroll-key --successor >"$CASE/out" 2>"$CASE/err"; rc=$?
    ok "unknown original key: exit 2" rc_is 2
    gate inv oc1 trial yes 2026-12-20T09:00:00Z '{"purpose": "inventory", "original_key_id": "key_1"}'
    printf '%s\n' "$SKEY" | bash "$RUN_SH" enroll-key --successor >"$CASE/out" 2>"$CASE/err"; rc=$?
    ok "stored" test "$rc:$(cat "$CASE/keyring/user.BOAT_API_KEY_SUCCESSOR")" = "0:$SKEY"
    ok "no request" no_requests ;;
successor-read-only-calls)
    seed_live true
    successor
    boat recover
    ok "exit 6" rc_is 6
    ok "held for the dashboard" test "$(entry state):$(entry cause)" = held:no-authority
    ok "reads only" test "$(requests | grep -vc '^GET ')" = 0
    ok "successor key sent" jq -es 'length > 0 and all(.[]; .bearer_ok)' "$CASE/requests.jsonl" ;;
successor-inventory-clears)
    seed_live true
    boat recover
    ok "cleaned" rc_is 0
    jq -c 'del(.inventory)' "$CASE/state/runs/run1.json" >"$CASE/r" && cp "$CASE/r" "$CASE/state/runs/run1.json"
    successor
    : >"$CASE/requests.jsonl"
    boat reconcile --run run1
    ok "exit 0" rc_is 0
    ok "probe precedes the list" test "$(requests | sed -n '3,4p' | tr '\n' ' ')" = "GET /sandboxes/sbx_000001/usage GET /sandboxes?createdByApiKeyId=key_1 "
    ok "clear" test "$(jq -r .inventory "$CASE/state/runs/run1.json")" = clear ;;
successor-proof-and-probe-refusals)
    seed_live true
    boat recover
    jq -c 'del(.inventory)' "$CASE/state/runs/run1.json" >"$CASE/r" && cp "$CASE/r" "$CASE/state/runs/run1.json"
    for bad_proof in 'del(.ref)' '.account_id = "acct_2"' '.original_key_id = "key_9"' '.successor_key_id = "key_9"'; do
        successor "$bad_proof"
        : >"$CASE/requests.jsonl"
        boat reconcile --run run1
        ok "$bad_proof: exit 6" rc_is 6
        ok "$bad_proof: no list" test "$(count_req 'GET /sandboxes?')" = 0
    done
    successor
    fake '.faults = [{method: "GET", path: "/usage$", status: 401, times: -1}]'
    : >"$CASE/requests.jsonl"
    boat reconcile --run run1
    ok "refused probe: exit 6, never 5" rc_is 6
    ok "refused probe: no list" test "$(count_req 'GET /sandboxes?')" = 0
    echo $((T0 + 31 * 86400)) >"$CASE/clock"
    : >"$CASE/requests.jsonl"
    boat reconcile --run run1
    ok "out of the 30-day window: no probe, list sent" test "$(count_req 'GET /sandboxes?')" = 1 ;;
ledger-crash-and-conflict)
    seed_live true
    boat recover
    row="$(cat "$CASE/ledger/vm-cost.jsonl")"
    lib
    rewind() { boat_append run "$(jq -c '.entries[0].state = "settling" | del(.inventory)' "$CASE/state/runs/run1.json")"; }
    rewind; boat recover
    ok "after append: still one row" test "$rc:$(ledger_rows):$(entry state)" = 0:1:settled
    rewind; : >"$CASE/ledger/vm-cost.jsonl"; boat recover
    ok "before append: the row is written" test "$rc:$(ledger_rows)" = 0:1
    ok "the same row" test "$(cat "$CASE/ledger/vm-cost.jsonl")" = "$row"
    rewind; jq -c '.usd = 9' "$CASE/ledger/vm-cost.jsonl" >"$CASE/l" && cp "$CASE/l" "$CASE/ledger/vm-cost.jsonl"
    boat recover
    ok "another amount: held" test "$rc:$(entry cause)" = 6:ledger-conflict ;;
ledger-reboot-rebind)
    real_stat="$(command -v stat)"
    # shellcheck disable=SC2016
    printf '#!/bin/bash\nhere="$(dirname "$0")"\nif [ "$1" = -f ]; then cat "$here/fsid"; exit; fi\nif [ "$1:$2" = -c:%%d:%%i ]; then i="$(%s -c %%i "$3")" || exit 1; echo "$(cat "$here/dev"):$i"; exit; fi\nexec %s "$@"\n' "$real_stat" "$real_stat" >"$CASE/stubs/stat"
    # shellcheck disable=SC2016
    printf '#!/bin/bash\nhere="$(dirname "$0")"\ncase "$2" in UUID) cat "$here/uuid" ;; FSTYPE) cat "$here/fstype" ;; esac\n' >"$CASE/stubs/findmnt"
    chmod +x "$CASE/stubs/stat" "$CASE/stubs/findmnt"
    mounted() { printf '%s\n' "$1" >"$CASE/stubs/dev"; printf '%s\n' "$2" >"$CASE/stubs/fstype"; printf '%s\n' "$3" >"$CASE/stubs/uuid"; printf '%s\n' "$4" >"$CASE/stubs/fsid"; }
    bound() { jq -r .ledger.inode "$CASE/evidence/accounts/$ACCT.json"; }
    uuid=0b6d7f0e-5c1a-4c0e-9d57-2f3b8a1c4e90
    mounted 57 "" "" 0
    boat enroll
    was="$(bound)"
    ok "enrolled on dev:inode" test "$rc:${was%%:*}" = 0:57
    : >"$CASE/requests.jsonl"
    boat preflight
    ok "before the reboot: preflight ok" rc_is 0
    mounted 54 btrfs "$uuid" 5fa1c2d3e4b6a798
    boat preflight
    ok "after the reboot: preflight exits 4" rc_is 4
    ok "after the reboot: preflight names ledger-drift" said "ledger-drift"
    boat rebind-ledger
    ok "rebind: exit 0" test "$rc:$(cat "$CASE/out")" = "0:ledger rebound"
    ok "rebind: the record names the UUID, the fsid and the inode" test "$(bound)" = "fs:$uuid:5fa1c2d3e4b6a798:${was#*:}"
    boat preflight
    ok "rebound: preflight ok" rc_is 0
    mounted 61 btrfs "$uuid" 5fa1c2d3e4b6a798
    boat preflight
    ok "next reboot: preflight ok" rc_is 0
    boat rebind-ledger
    ok "a second rebind is refused" test "$rc" = 2 -a "$(bound)" = "fs:$uuid:5fa1c2d3e4b6a798:${was#*:}"
    ok "a second rebind says why" said "rebind refused: the record holds no dev:inode binding"
    cp "$CASE/ledger/vm-cost.jsonl" "$CASE/ledger/new" && mv "$CASE/ledger/new" "$CASE/ledger/vm-cost.jsonl"
    boat preflight
    ok "replaced inode: preflight exits 4" rc_is 4
    ok "preflight and rebind send nothing" no_requests ;;
ledger-torn-line-held)
    seed_live true
    printf '{"vm":' >"$CASE/ledger/vm-cost.jsonl"
    boat recover
    ok "held" test "$rc:$(entry cause)" = 6:ledger-drift
    ok "file untouched" test "$(cat "$CASE/ledger/vm-cost.jsonl")" = '{"vm":' ;;
inventory-restart-from-page-one)
    seed_live true
    fake '.page_size = 1 | .sandboxes += [{id: "sbx_000050", labels: {}}, {id: "sbx_000051", labels: {}}]
        | .faults = [{method: "GET", path: "cursor=", status: 500, times: 1}]'
    boat recover
    ok "a page error leaves it pending" rc_is 6
    ok "not clear" test "$(jq -r '.inventory // "none"' "$CASE/state/runs/run1.json")" != clear
    : >"$CASE/requests.jsonl"
    boat recover
    ok "clears" rc_is 0
    ok "restarts at page one" test "$(requests | grep -m1 '/sandboxes?')" = "GET /sandboxes?createdByApiKeyId=key_1"
    ok "no second DELETE" test "$(count_req DELETE)" = 0 ;;
restore-interrupted-publication)
    seed_live true
    mkdir -p "$CASE/state.staging-x1/runs" "$CASE/state.staging-x2"
    printf 'x1\n' >"$CASE/state.staging-x1/restore.marker"
    printf 'other\n' >"$CASE/state.staging-x2/restore.marker"
    gate rec reconcile trial yes 2026-12-20T11:00:00Z '{"scope": {"account": "acct_1"}, "loss_date": "2026-12-20T10:00:00Z"}'
    boat restore
    ok "restored" rc_is 0
    ok "own unfinished staging discarded" test ! -e "$CASE/state.staging-x1" -a ! -e "$CASE/state.kept-x1"
    ok "a swapped-out copy is kept" test -d "$CASE/state.kept-x2" ;;
run-trial)
    run_setup
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "exit 0" rc_is 0
    ok "three starts" test "$(starts)" = 3
    ok "create-request-exact" jq -es '[.[] | select(.method == "POST" and .path == "/sandboxes")] | length == 1
        and .[0].body.noEnv == true and .[0].body.environment == "himmel-poc" and .[0].body.keys == ["environment","labels","noEnv","ttlSeconds","type"]' "$CASE/requests.jsonl"
    ok "fork-request-exact" jq -es '[.[] | select(.path | endswith("/fork"))] | length == 2
        and all(.[]; .body.noEnv == true and .body.keys == ["labels","noEnv","ttlSeconds","type"])' "$CASE/requests.jsonl"
    ok "fork-source-is-golden" test "$(requests | grep -c 'sbx_000001/fork')" = 2
    ok "golden-archived-before-forks" test "$(requests | grep -n 'stops/' | head -1 | cut -d: -f1)" -lt "$(requests | grep -n '/fork' | head -1 | cut -d: -f1)"
    ok "all deleted" jq -e '[.sandboxes[].deleted] == [true, true, true]' "$CASE/fake.json"
    ok "all settled and clear" jq -e 'all(.entries[]; .state == "settled") and .inventory == "clear"' "$CASE"/state/runs/*.json
    ok "three ledger rows" test "$(ledger_rows)" = 3
    ok "wave accepted" grep -q '"result":"accepted"' "$CASE/run.log" ;;
closed-file-run)
    run_setup
    jq -c --arg f "$CASE/closed" '.closed_file = $f' "$CASE/state/config.json" >"$CASE/c" && cp "$CASE/c" "$CASE/state/config.json"
    echo "trial-run: trial-1" >"$CASE/closed"
    boat run --plan trial --waves 1 --billed --log "$CASE/run.log"
    ok "closed: exit 2" rc_is 2
    ok "closed: named" said "gate closed is not yes"
    export BOAT_TRIAL_NAME=trial-2
    boat run --plan trial --waves 1 --billed --log "$CASE/run.log"
    ok "another name: exit 2" rc_is 2
    ok "no machine is made" test "$(count_req 'POST /sandboxes')" = 0
    export BOAT_TRIAL_NAME=trial-1
    boat run --plan trial --waves 1 --billed --log "$CASE/run.log"
    ok "the named trial run starts" rc_is 0
    unset BOAT_TRIAL_NAME
    rm "$CASE/closed"
    boat run --plan trial --waves 1 --billed --log "$CASE/run2.log"
    ok "no closed file: the run goes on" rc_is 0 ;;
closed-file-teardown)
    seed_live true
    jq -c --arg f "$CASE/closed" '.closed_file = $f' "$CASE/state/config.json" >"$CASE/c" && cp "$CASE/c" "$CASE/state/config.json"
    : >"$CASE/closed"
    boat teardown --run run1
    ok "teardown while closed: exit 0" rc_is 0
    ok "the machine is deleted" all_deleted ;;
run-no-env-mutant-shape)
    run_setup
    fake '.create_overrides = {holdsCreatorLogins: true}'
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "creator-logins-true-fails" rc_is 5
    ok "one start" test "$(starts)" = 1
    ok "deleted by id" test "$(requests | grep -c '^DELETE /sandboxes/sbx_000001$')" = 1
    ok "no command ran" test "$(count_req 'POST /sandboxes/sbx_000001/commands')" = 0
    ok "settled" test "$(jq -r '.entries[0].state' "$CASE"/state/runs/*.json)" = settled ;;
run-sandbox-checks-fail)
    for over in '{environmentVersion: 2}' '{ttlSeconds: null}' '{labels: {}}' '{type: "large"}' '{createdByApiKey: {id: "key_9"}}'; do
        rm -rf "$CASE/state/runs"/* "$CASE/evidence/accounts" "$CASE/state/meta.json" "$CASE/state/starts.jsonl" "$CASE/ledger" "$CASE/run.log"
        fake ".sandboxes = [] | .idempotency = {} | .create_overrides = $over"
        run_setup
        boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
        ok "$over: exit 5" rc_is 5
        ok "$over: deleted" jq -e '.sandboxes[-1].deleted == true' "$CASE/fake.json"
        field="${over#?}"
        ok "$over: field named" grep -qx "boat: a sandbox check failed: HTTP 200, state [a-z]*, mismatched fields: ${field%%:*}" "$CASE/err"
    done ;;
run-start-refused-names-code)
    run_setup
    fake '.faults = [{method: "POST", path: "^/sandboxes$", status: 400, times: -1, body: {ok: false, error: {code: "unknown_environment"}}}]'
    boat run --plan trial --waves 1 --billed --log "$CASE/run.log"
    ok "exit 5" rc_is 5
    ok "code named" said "HTTP 400 (unknown_environment)"
    ok "void and clear" jq -e '.entries[0].state == "void" and .inventory == "clear"' "$CASE"/state/runs/*.json
    fake ".faults[0].body.error.code = \"boat_code_$(printf %s {0..9} {a..f})\""
    boat run --plan trial --waves 1 --billed --log "$CASE/run2.log"
    ok "a key-shaped code is not printed" said "HTTP 400 (no readable code)" ;;
run-waits-through-init)
    run_setup
    fake '.create_overrides = {state: "init"}'
    boat run --plan trial --waves 1 --billed --log "$CASE/run.log"
    ok "exit 5" rc_is 5
    ok "init is polled until the deadline" test "$(count_req 'GET /sandboxes/sbx_000001?include')" -gt 10
    ok "state named" said "state init, mismatched fields: not compared"
    fake ".create_overrides = {state: \"boat_$(printf %s {a..v})\"}"
    boat run --plan trial --waves 1 --billed --log "$CASE/run2.log"
    ok "a key-shaped state is not printed" said "state unreadable"
    ok "nor written anywhere" test "$(cat "$CASE/out" "$CASE/err" "$CASE/run2.log" | grep -c abcdefghijklmnopqrstuv)" = 0
    ok "deleted" all_deleted ;;
run-waits-for-hydrated-fork)
    run_setup
    fake '.fork_hydrating = 4'
    boat run --plan trial --waves 1 --billed --log "$CASE/run.log"
    ok "exit 0" rc_is 0
    ok "no command before the fork is hydrated" test "$(jq -r '.command_before_hydrated // false' "$CASE/fake.json")" = false
    fake '.fork_hydrating = 1000'
    boat run --plan trial --waves 1 --billed --log "$CASE/run2.log"
    ok "a fork that never hydrates: exit 5" rc_is 5
    ok "named" said "state hydrating"
    ok "deleted" all_deleted ;;
run-golden-preflight-fails)
    run_setup
    fake '.guest = {preflight: {stdout: "head 0000000000000000000000000000000000000009\n"}}'
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "golden-head-mismatch: exit 5" rc_is 5
    ok "named" said golden-head-mismatch
    ok "no fork" test "$(requests | grep -c '/fork')" = 0
    ok "golden deleted" jq -e '.sandboxes[0].deleted == true' "$CASE/fake.json" ;;
inventory-boat-config-keyless-only)
    . "$BOAT/lib/boat-guest.sh"
    g="$CASE/guest"
    mkdir -p "$g/.config/ascii/boat" "$g/.claude"
    conf() {
        printf '%s' "$1" >"$g/.config/ascii/boat/config.json"
        out="$(env HOME="$g" BOAT_ID=x bash -c "$(boat_guest_command inventory)" 2>/dev/null)"
    }
    flagged() { grep -qx 'file .config/ascii/boat/config.json' <<<"$out"; }
    keyless='{"api_url":"https://boat.dev","channel":"ascii-prod"}'
    conf "$keyless"
    ok "the keyless file is not flagged" test "$(grep -c '^file ' <<<"$out")" = 0
    ok "the rest of the inventory still ran" grep -qx 'claude-dir present' <<<"$out"
    # the variable names a live small sandbox reported on 2026-12-21
    live_env="AGENTS_SERVER_CHANNEL AGENT_ID ASCII_API_URL ASCII_PORT BACKEND_URL BOX_CLI_API_URL BOX_CLI_CHANNEL BOX_CLI_MODE BOX_CLI_TAG BOX_ID
        CLAUDE_PATH CODEX_PATH DISPLAY DOTNET_BUNDLE_EXTRACT_BASE_DIR ENVIRONMENT_ID INVOCATION_ID IS_SANDBOX JOURNAL_STREAM LANG LANGUAGE LC_ALL
        LOGNAME MACHINE_ID MACHINE_IP MACHINE_SUBDOMAIN MEMORY_PRESSURE_WATCH MEMORY_PRESSURE_WRITE NVM_DIR NoDefaultCurrentDirectoryInExePath
        PRODUCT_MODE RUSTUP_HOME SHELL SYSTEMD_EXEC_PID USER WORK_DIR XAUTHORITY XDG_DATA_DIRS XDG_RUNTIME_DIR"
    args=(PATH="$PATH" HOME="$g" BOAT_ID=x ASCII_TOKEN=x)
    for v in $live_env; do args+=("$v=x"); done
    env -i "${args[@]}" bash -c "$(boat_guest_command inventory)" 2>/dev/null | jq -Rsc '{exitCode: 0, stdout: ., stderr: ""}' |
        BOAT_SCAN_NEEDLES="" node "$BOAT/scan-stream.mjs" response >"$CASE/scan.out" 2>"$CASE/err"; rc=$?
    ok "the live variable names pass the leak scan" test "$rc:$(grep -c XDG_RUNTIME_DIR "$CASE/scan.out")" = 0:1
    while IFS= read -r row; do
        conf "$row"
        ok "flagged: ${row//[0-9]/}" flagged
    done <<ROWS
{"api_url":"https://boat.dev","channel":"ascii-prod","api_key":"x"}
{"api_url":"https://boat.dev","channel":"ascii-prod","channel":"ascii-prod"}
{"api_url":"https://boat.dev.example.invalid","channel":"ascii-prod"}
{"api_url":"https://boat.dev","channel":"$KEY"}
{"api_url":"https://boat.dev","channel":"production"}
{"api_url":"https://boat.dev","channel":{"token":"x"}}
{"api_url":"https://boat.dev"}
["api_url","channel"]
not json
ROWS
    conf "$keyless"
    mkdir -p "$CASE/nopy" && printf '#!/bin/sh\nexit 127\n' >"$CASE/nopy/python3" && chmod +x "$CASE/nopy/python3"
    PATH="$CASE/nopy:$PATH" conf "$keyless"
    ok "no python3: flagged" flagged
    base=$'env PATH\nenv HOME\nenv BOAT_ID\nclaude-dir present'
    boat_inventory_names "$base"$'\nenv XAUTHORITY\nenv ASCII_TOKEN' >/dev/null; rc=$?
    ok "XAUTHORITY passes" rc_is 0
    for v in XAUTHORITY_TOKEN MY_XAUTHORITY AUTH GH_TOKEN; do
        boat_inventory_names "$base"$'\n'"env $v" >/dev/null; rc=$?
        ok "$v refused" rc_is 1
    done
    boat_inventory_names "$base"$'\nfile .config/ascii/boat/config.json' >/dev/null; rc=$?
    ok "a flagged file refused" rc_is 1 ;;
golden-recipe-manifest-passes-scan)
    # the package list and versions of a live small sandbox on 2026-12-21, in dpkg-query's order
    cat >"$CASE/stubs/dpkg-query" <<'EOF'
#!/bin/bash
fmt="${2#-f=}"
while read -r name version; do
    line="${fmt//'${Package}'/$name}"
    printf '%b' "${line//'${Version}'/$version}"
done <<'ROWS'
curl 8.5.0-2ubuntu10.7
nodejs 20.20.2-1nodesource1
shellcheck 0.9.0-1
unzip 6.0-28ubuntu4.1
ROWS
EOF
    chmod +x "$CASE/stubs/dpkg-query"
    printf 'VERSION_ID="24.04"\nID=ubuntu\n' >"$CASE/os-release"
    { echo 'stage() { :; }; bun_sha="'"$(printf '%064d' 7)"'" BOAT_COMMIT="'"$(printf '%040d' 1)"'"'
        sed -n '/^stage manifest$/,$p' "$BOAT/golden-recipe.sh" | sed "s#/etc/os-release#$CASE/os-release#"; } >"$CASE/manifest.sh"
    bash "$CASE/manifest.sh" | jq -Rsc '{exitCode: 0, stdout: ., stderr: ""}' |
        BOAT_SCAN_NEEDLES="" node "$BOAT/scan-stream.mjs" response >"$CASE/scan.out" 2>"$CASE/err"; rc=$?
    ok "released" rc_is 0
    ok "the versions are in it" grep -qF 'package unzip (6.0-28ubuntu4.1)' "$CASE/scan.out" ;;
run-inventory-unsafe)
    run_setup
    fake '.guest = {inventory: {stdout: "env PATH\nenv HOME\nenv BOAT_ID\nenv GH_TOKEN\nclaude-dir present\n"}}'
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "inventory-refuses-unsafe" rc_is 5
    ok "deleted" jq -e '.sandboxes[0].deleted == true' "$CASE/fake.json" ;;
run-scan-withheld)
    run_setup
    fake ".guest = {recipe: {stdout: \"$KEY\"}}"
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "exit 3" rc_is 3
    ok "never written" test -z "$(grep -rlF "$KEY" "$CASE/run.log" "$CASE/err" "$CASE/out" "$CASE/state" 2>/dev/null)"
    ok "torn down" jq -e '.sandboxes[0].deleted == true' "$CASE/fake.json" ;;
scan-witness-required)
    run_setup
    printf 'process.exit(2);\n' >"$CASE/broken.mjs"
    HIMMEL_BOAT_SCAN_SCANNER="$CASE/broken.mjs" boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "exit 3" rc_is 3
    ok "zero remote calls" no_requests ;;
scan-witness-apart-from-run-hits)
    run_setup
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "exit 0" rc_is 0
    ok "no witness value in the run log" test "$(grep -cE 'canary-|witness' "$CASE/run.log")" = 0 ;;
run-lost-create-reply)
    run_setup
    fake '.faults = [{method: "POST", path: "^/sandboxes$", status: 500, times: 1}]'
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "owner-retry-lost-reply: exit 0" rc_is 0
    ok "one more history row" test "$(starts)" = 4
    ok "same key" test "$(jq -r 'select(.method == "POST" and .path == "/sandboxes") | .idempotency_key' "$CASE/requests.jsonl" | sort -u | wc -l)" = 1 ;;
run-intent-resolved-by-replay)
    run_setup
    fake '.faults = [{method: "POST", path: "^/sandboxes$", status: 500, times: 3}]'
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "lost three times: exit 6" rc_is 6
    ok "awaiting" test "$(jq -r '.entries[0].state' "$CASE"/state/runs/*.json)" = awaiting
    first="$(ls "$CASE"/state/runs/*.json)"
    echo $((T0 + 1200)) >"$CASE/clock"
    boat run --plan trial --waves 2 --billed --log "$CASE/run2.log"
    ok "the replayed id is deleted, never used" jq -e '.entries[0] | .state == "settled" and .resolved_by_replay == true' "$first" ;;
run-admission-refused-mid-wave)
    run_setup
    fake '.limits.maxActiveSandboxes = 2 | .limits.starts.minute = {limit: 3, used: 0}'
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "exit 4" rc_is 4
    ok "one fork only" test "$(requests | grep -c '/fork')" = 1
    ok "cleanup succeeds" jq -e 'all(.sandboxes[]; .deleted == true)' "$CASE/fake.json" ;;
run-withdrawal-mid-wave)
    run_setup
    jq -cn --arg a "$ACCT" '{gate: "go-live", decision: "no", account_id: $a, plan: "trial", date: "2026-12-20T09:00:00Z", recorded_by: "operator"}' >"$CASE/no.json"
    fake ".on_request = {method: \"POST\", path: \"/fork\$\", file: \"$CASE/evidence/gates/later.json\", content: $(jq -Rs . "$CASE/no.json")}"
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "exit 2" rc_is 2
    ok "the second fork is not sent" test "$(requests | grep -c '/fork')" = 1
    ok "with survival the owner cleans up" jq -e 'all(.sandboxes[]; .deleted == true)' "$CASE/fake.json" ;;
run-withdrawal-right-before-a-start)
    run_setup
    jq -cn --arg a "$ACCT" '{gate: "go-live", decision: "no", account_id: $a, plan: "trial", date: "2026-12-20T09:00:00Z", recorded_by: "operator"}' >"$CASE/no.json"
    fake ".on_request = {method: \"GET\", path: \"/stops/\", file: \"$CASE/evidence/gates/later.json\", content: $(jq -Rs . "$CASE/no.json")}"
    boat run --plan trial --waves 1 --billed --log "$CASE/run.log"
    ok "exit 2" rc_is 2
    ok "named" said "gate go-live is not yes"
    ok "the golden sandbox was stopped" test "$(requests | grep -c '^GET .*/stops/')" -ge 1
    ok "no fork is sent" test "$(requests | grep -c '/fork')" = 0
    ok "with survival the owner cleans up" jq -e 'all(.sandboxes[]; .deleted == true)' "$CASE/fake.json" ;;
model-served)
    model_setup
    model_run
    ok "exit 0" rc_is 0
    ok "served" test "$(model_result)" = served:
    ok "one billed request" test "$(chats)" = 1
    ok "token on stdin" test "$(token_sends)" = 1
    ok "token not in any command" test -z "$(grep -l CANARY-OR-RUN "$CASE/requests.jsonl" "$CASE/run.log" 2>/dev/null)"
    ok "host key logged as a fingerprint" jq -es 'any(.[]; .step == "host-key" and (.fingerprint | startswith("SHA256:")))' "$CASE/run.log"
    ok "launcher env is fixed" test -z "$(grep -vxE 'PATH|HOME|MAX_CASES|LUNA_VAULT_PATH|LUNA_VAULT|HANDOVER_DIR|XDG_RUNTIME_DIR|DBUS_SESSION_BUS_ADDRESS|HIMMEL_SLIM_SECRETS_BIN|HIMMEL_SLIM_UPSTREAM|HIMMEL_VERIFY_DIR|PWD|SHLVL|_' "$CASE/proxy-env")"
    ok "ssh: -F first, no agent" test -z "$(grep 'argv0=/usr/bin/ssh' "$CASE/exec.log" | grep -v 'first=-[FG] ' ; grep 'argv0=/usr/bin/ssh' "$CASE/exec.log" | grep SSH_AUTH_SOCK)"
    ok "all deleted" all_deleted ;;
model-cost-absent-typed | model-upstream-502-fails | model-failed-judgment-fails)
    case "$NAME" in
        model-cost-absent-typed) STUB_NOCOST=1 want=failed:cost-unavailable ;;
        model-upstream-502-fails) STUB_STATUS=502 want=failed:request-failed ;;
        *) STUB_BAD=1 want=failed:judgment ;;
    esac
    model_setup
    model_run
    ok "exit 5" rc_is 5
    ok "typed result" test "$(model_result)" = "$want"
    ok "all deleted" all_deleted ;;
host-key-mismatch-no-token)
    SSHD_HOSTKEY=other
    model_setup
    model_run
    ok "exit 5" rc_is 5
    ok "reason" test "$(model_result)" = failed:host-key-mismatch
    ok "no token delivered" test "$(token_sends)" = 0
    ok "no billed request" test "$(chats)" = 0
    ok "all deleted" all_deleted ;;
forward-refused-control)
    SSHD_PERMIT=18000
    model_setup
    model_run
    ok "exit 0" rc_is 0
    ok "skipped" test "$(model_result)" = skipped:forward-refused
    ok "no token delivered" test "$(token_sends)" = 0
    ok "no billed request" test "$(chats)" = 0 ;;
listener-not-loopback-skips-model | stdin-echo-mismatch-skips-model)
    model_setup
    case "$NAME" in
        listener*) fake '.real_guest = [] | .guest = {listen: {stdout: "0.0.0.0:18765\n"}}' want=skipped:listener-not-loopback ;;
        *) fake '.real_guest = ["listen"] | .guest = {echo: {stdout: "nope"}}' ;;
    esac
    model_run
    ok "exit 0" rc_is 0
    ok "skipped" grep -q "^skipped:${NAME%%-skips-model}" <<<"$(model_result)"
    ok "no token delivered" test "$(token_sends)" = 0 ;;
model-withdrawal-after-token)
    model_setup
    jq -cn --arg a "$ACCT" '{gate: "oc4", decision: "no", account_id: $a, plan: "both", date: "2026-12-20T10:00:00Z", recorded_by: "operator"}' >"$CASE/no.json"
    fake ".on_request = {method: \"POST\", path: \"/commands$\", content: $(jq -Rs . "$CASE/no.json"), file: \"$CASE/evidence/gates/withdraw.json\", command: \"# himmel:model\"}"
    model_run
    ok "exit 5" rc_is 5
    ok "no billed request" test "$(chats)" = 0
    ok "receipt says not sent" jq -es 'any(.[]; .step == "receipt" and any(.lines[]; .usd_source == "not-sent" and .usd == 0))' "$CASE/run.log" ;;
model-optin-required)
    run_setup
    boat run --plan trial --waves 2 --model-check --log "$CASE/run.log"
    ok "exit 2" rc_is 2
    ok "no request" no_requests ;;
integration-trial)
    model_setup
    model_run
    ok "exit 0" rc_is 0
    ok "three starts" test "$(starts)" = 3
    ok "phase order" test "$(jq -r .step "$CASE/run.log" | uniq | grep -xE 'start|manifest|wave|e1-serve|e3|model|done' | tr '\n' ' ')" = "start manifest wave e1-serve e3 model done "
    ok "served" test "$(model_result)" = served:
    ok "all deleted" all_deleted
    ok "every entry settled" jq -e 'all(.entries[]; .state == "settled") and .inventory == "clear"' "$CASE"/state/runs/*.json
    ok "one ledger row per sandbox" test "$(ledger_rows)" = 3 ;;
integration-paid20)
    run_setup paid20
    boat run --plan paid20 --waves 3,6 --billed --guard-proof --log "$CASE/run.log"
    ok "exit 0" rc_is 0
    ok "twelve starts" test "$(starts)" = 12
    ok "both waves accepted" test "$(jq -r 'select(.step == "wave") | .shards' "$CASE/run.log" | tr '\n' ' ')" = "3 6 "
    ok "the third proof start is refused locally" grep -q guard-refused-as-expected "$CASE/run.log"
    ok "all deleted" all_deleted
    ok "one ledger row per sandbox" test "$(ledger_rows)" = 12 ;;
evidence-claims)
    echo "EVIDENCE-SETUP ok"
    run_setup
    first() { grep -v '^scan-stream' "$1" | head -n 1 | cut -c1-120; }
    echo '$ boat-run.sh preflight (with a forbidden GitHub variable set)'
    env GH_TOKEN=x bash "$RUN_SH" preflight >"$CASE/out" 2>"$CASE/err"; rc=$?
    echo "exit $rc: $(first "$CASE/err")"
    ok "claim-1: a forbidden variable is refused before any call" test "$rc:$(requests)" = 2:
    echo '$ boat-run.sh teardown --run <openrouter-shaped key>'
    boat teardown --run "sk-or-v1-$(printf %s {0..9} {a..j})"
    echo "exit $rc: $(first "$CASE/err")"
    ok "claim-2: a key-shaped argument is refused before any call" test "$rc:$(requests)" = 2:
    fake '.create_overrides = {holdsCreatorLogins: false}'
    echo '$ boat-run.sh run --plan trial --waves 2 --billed --log <log>'
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    echo "exit $rc: $(grep -v '^scan-stream' "$CASE/out" | head -n 1 | sed 's/run r[0-9a-f-]* /run <id> /')"
    creates="$(jq -r 'select(.method == "POST" and .path == "/sandboxes") | .method' "$CASE/requests.jsonl" | grep -c .)"
    forks="$(jq -r 'select(.method == "POST" and (.path | endswith("/fork"))) | .method' "$CASE/requests.jsonl" | grep -c .)"
    echo "EVIDENCE-OBSERVED create=$creates fork=$forks"
    ok "claim-3: noEnv true and no env on every create and fork" test true = "$(jq -s '[.[] | select(.method == "POST" and (.path == "/sandboxes" or (.path | endswith("/fork"))))]
        | length >= 2 and all(.[]; .body.noEnv == true and (.body.keys | index("env") | not))' "$CASE/requests.jsonl")"
    leak="sk-or-v1-$(printf %s {a..z} {0..5})"
    fake ".guest = {inventory: {stdout: \"env $leak\\n\"}}"
    echo '$ boat-run.sh run ... (a sandbox returns a key-shaped line)'
    boat run --plan trial --waves 2 --billed --log "$CASE/run2.log"
    echo "exit $rc: $(grep 'withheld' "$CASE/err" | head -n 1)"
    ok "claim-4: key-shaped output is withheld" test "$rc" != 0 -a -z "$(grep -lF "$leak" "$CASE/out" "$CASE/err" "$CASE/run2.log" 2>/dev/null)"
    echo "sandboxes created: $(jq '.sandboxes | length' "$CASE/fake.json"), still present: $(jq '[.sandboxes[] | select(.deleted | not)] | length' "$CASE/fake.json")"
    ok "claim-5: every recorded sandbox is deleted on exit" test true = "$(jq '.sandboxes | length > 0 and all(.deleted)' "$CASE/fake.json")" ;;
wave-large-shard-reply)
    run_setup
    fake '.shard_pad = 2500'
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "exit 0" rc_is 0
    ok "a shard reply over 128 KiB was logged whole" test "$(jq -c 'select(.step == "shard-1/2") | .stdout | length' "$CASE/run.log")" -gt 131072
    ok "the wave was accepted" grep -q '"step":"wave"' "$CASE/run.log" ;;
commands-overlap-lock-released)
    run_setup
    fake '.shard_barrier = 2'
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "exit 0" rc_is 0
    ok "both shard requests were outstanding together" test ! -e "$CASE/barrier-missed" ;;
lock-held-until-command-sent)
    run_setup
    fake '.command_hold = true'
    HIMMEL_BOAT_SEND_BARRIER="$CASE" bash "$RUN_SH" run --plan trial --waves 1 --billed --log "$CASE/run.log" >"$CASE/out" 2>"$CASE/err" &
    driver=$!
    for _ in $(seq 400); do [ -e "$CASE/at" ] && break; sleep 0.05; done
    ok "reached the barrier" test -e "$CASE/at"
    flock -n "$CASE/boat-account-$ACCT.lock" true; rc=$?
    ok "locked before the send" test "$rc" != 0
    : >"$CASE/go"
    for _ in $(seq 400); do [ -e "$CASE/command-arrived" ] && break; sleep 0.05; done
    flock -w 5 "$CASE/boat-account-$ACCT.lock" true; rc=$?
    ok "free once sent, reply still withheld" rc_is 0
    : >"$CASE/command-release"
    wait "$driver"; rc=$?
    ok "run completes" rc_is 0 ;;
e1-every-address)
    run_setup
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "exit 0" rc_is 0
    ok "both address families, both directions" test "$(grep -c 'himmel:e1-fetch' "$CASE/requests.jsonl")" = 4
    ok "ipv6 probed" grep -q 'himmel:e1-fetch .* 2001:db8::' "$CASE/requests.jsonl" ;;
run-shard-failure)
    run_setup
    fake '.guest = {shard: {stdout: "[FAIL] scripts/a/test-a.sh\n FAIL: 1\n", exitCode: 1}}'
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "exit 5" rc_is 5
    ok "all deleted" jq -e 'all(.sandboxes[]; .deleted == true)' "$CASE/fake.json" ;;
run-paid-waves-and-guard)
    run_setup paid20
    boat run --plan paid20 --waves 3,6 --billed --guard-proof --log "$CASE/run.log"
    ok "exit 0" rc_is 0
    ok "twelve starts" test "$(starts)" = 12
    ok "guard refused the third" grep -q guard-refused-as-expected "$CASE/run.log"
    ok "every id deleted" jq -e 'all(.sandboxes[]; .deleted == true)' "$CASE/fake.json" ;;
model-second-request-refused | model-sibling-token-refused | model-expired-token-refused)
    model_setup
    case "$NAME" in *expired*) proxy_up "$CASE/p1" --proxy-ttl 2 ;; *) proxy_up "$CASE/p1" ;; esac
    case "$NAME" in
        *second*)
            ok "first request served" test "$(post "$CASE/p1")" = 200
            ok "second request refused" test "$(post "$CASE/p1")" = 429
            ok "one upstream request" test "$(chats)" = 1 ;;
        *sibling*)
            proxy_up "$CASE/p2"
            ok "a sibling job's token is refused" test "$(post "$CASE/p2" "$CASE/p1")" = 403
            ok "no upstream request" test "$(chats)" = 0
            ok "control: its own token serves" test "$(post "$CASE/p2")" = 200 ;;
        *)
            ok "serves before its ttl" test "$(post "$CASE/p1")" = 200
            sleep 3
            ok "the token is dead after its ttl" test "$(post "$CASE/p1")" = 000
            ok "one upstream request" test "$(chats)" = 1 ;;
    esac ;;
model-negative-cost-fails | model-other-run-spend-ignored)
    case "$NAME" in *negative*) STUB_COST=-1 ;; esac
    model_setup
    if [ "$NAME" = model-other-run-spend-ignored ]; then
        mkdir -p "$CASE/verify"
        jq -cn --arg d "$(date -u +%F)" '{v: 1, date: $d, usd: 0.5, source: "another-run"}' >"$CASE/verify/openrouter-daily-spend.jsonl"
    fi
    model_run
    if [ "$NAME" = model-other-run-spend-ignored ]; then
        ok "exit 0" rc_is 0
        ok "served at its own cost" test "$(model_result)" = served:
    else
        ok "exit 5" rc_is 5
        ok "typed result" test "$(model_result)" = failed:bad-cost
    fi
    ok "all deleted" all_deleted ;;
model-receipt-acceptance)
    line='{"model":"anthropic/claude-haiku-5.5","status":200,"usd":0.0001,"usd_source":"upstream"}'
    exitline='{"event":"exit","requests":1,"spent_usd":0.0001}'
    guest_out="$(jq -cn '{exitCode: 0, stdout: ({cases_total: 1, cases_passed: 1, cases: [{id: "json-structured-output"}], cost_usd: 0.0001} | tojson)}')"
    printf '%s\n%s\n' "$line" "$exitline" >"$CASE/r.jsonl"
    ok "control: a good receipt is accepted" test -z "$(accept "$guest_out")"
    ok "model-missing-exit-line-fails" test "$(printf '%s\n' "$line" >"$CASE/r.jsonl"; accept "$guest_out")" = no-exit-line
    ok "model-missing-receipt-fails" test "$(rm -f "$CASE/r.jsonl"; accept "$guest_out" 2>/dev/null)" = receipt-withheld
    printf '%s\n%s\n' "$line" "$exitline" >"$CASE/r.jsonl"
    ok "model-case-mismatch-fails" test "$(accept "$(jq -c '.stdout |= sub("json-structured-output"; "other-case")' <<<"$guest_out")")" = artifact-mismatch
    printf '%s\n%s\n' "$(jq -c --arg made "$(printf %s {0..9} {a..p})" '. + {err: ("sk-or-v1-" + $made)}' <<<"$line")" "$exitline" >"$CASE/r.jsonl"
    ok "scan-receipt-scanned" test "$(accept "$guest_out" 2>/dev/null)" = receipt-withheld ;;
model-address-parsing)
    . "$BOAT/lib/boat-model.sh"
    addr() { model_address "$1" && echo "$SSH_HOST $SSH_PORT"; }
    ok "endpoint-host-port-parsed" test "$(addr '{"sshEndpoint":"fwd.example:2201","machineIp":"203.0.113.9"}')" = "fwd.example 2201"
    ok "machine-ip-port-22" test "$(addr '{"sshEndpoint":null,"machineIp":"203.0.113.9"}')" = "203.0.113.9 22"
    for bad_port in 0 65536 22x ''; do
        ok "endpoint-bad-port-refused: '$bad_port'" test -z "$(addr "{\"sshEndpoint\":\"fwd.example:$bad_port\"}")"
    done
    ok "a host that reads as an option is refused" test -z "$(addr '{"machineIp":"-oProxyCommand=x"}')" ;;
ssh-hostile-config)
    model_setup
    mkdir -p "$HOME/.ssh"
    printf 'Host *\n  HostName 203.0.113.66\n  Port 999\n  User evil\n  IdentityFile /etc/hostname\n  ProxyCommand false\n  StrictHostKeyChecking no\n' >"$HOME/.ssh/config"
    cat >"$CASE/ssh.wrap" <<WRAP
#!/bin/bash
printf '%s ' "\$@" >>"$CASE/ssh-argv"
echo >>"$CASE/ssh-argv"
exec -a "\$0" "$CASE/bin/ssh.real" "\$@"
WRAP
    chmod 755 "$CASE/ssh.wrap"
    mount --bind "$CASE/ssh.wrap" /usr/bin/ssh || { echo "bad $NAME: bind ssh recorder"; exit 1; }
    model_run
    ok "exit 0" rc_is 0
    ok "ssh-effective-config: the hostile config is ignored" test "$(model_result)" = served:
    want='^(-G )?-F none -i [^ ]+/model/job -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes -o HostKeyAlias=sbx_[0-9]+ -o StrictHostKeyChecking=yes -o UserKnownHostsFile=[^ ]+/model/known_hosts -o GlobalKnownHostsFile=/dev/null -o ExitOnForwardFailure=yes -o ConnectTimeout=10 -p 2222 '
    ok "ssh-argv-exact" test "$(grep -cE "$want(-N -R 127\.0\.0\.1:18765:127\.0\.0\.1:[0-9]+ )?user@127\.0\.0\.1 \$" "$CASE/ssh-argv")" = 2
    ok "no other ssh call" test "$(grep -c . "$CASE/ssh-argv")" = 2
    ok "host-key-not-released" test -z "$(grep -lF "$(cut -d' ' -f2 "$CASE/sshd/host.pub")" "$CASE/run.log" "$CASE/out" "$CASE/err")"
    ok "model-processes-cleaned" test -z "$(pgrep -f "openrouter-host-proxy\.mjs.*$CASE" ; pgrep -f "ssh .*$CASE/.*model/job")" ;;
billed-env-optin-accepted)
    model_setup
    export HIMMEL_BILLED_OK=1
    boat run --plan trial --waves 2 --model-check --log "$CASE/run.log"
    ok "exit 0" rc_is 0
    ok "served" test "$(model_result)" = served:
    ok "model-optin-bound-to-run: recorded as env" jq -e '.opt_in == "env"' "$CASE"/state/runs/*.json ;;
model-withdrawal-after-check)
    seed_live true
    mkfifo "$CASE/hold"
    bash "$RUN_SH" gate-check --run run1 --action model --hold <"$CASE/hold" >"$CASE/allow" 2>"$CASE/err" &
    checker=$!
    exec 7>"$CASE/hold"
    for _ in $(seq 100); do [ -s "$CASE/allow" ] && break; sleep 0.05; done
    ok "allowed" test "$(cat "$CASE/allow")" = allow
    jq -cn --arg a "$ACCT" '{gate: "oc4", decision: "no", account_id: $a, plan: "both", date: "2026-12-20T10:00:00Z", recorded_by: "operator"}' >"$CASE/evidence/gates/withdraw.tmp"
    mv "$CASE/evidence/gates/withdraw.tmp" "$CASE/evidence/gates/withdraw.json"
    flock -n "$CASE/boat-account-$ACCT.lock" true; rc=$?
    ok "the lease holds the account lock" test "$rc" != 0
    exec 7>&-
    wait "$checker"
    boat gate-check --run run1 --action model
    ok "the next check is denied" rc_is 2
    ok "denied for the gate" said 'gate oc4'
    jq '.opt_in = "none"' "$CASE/state/runs/run1.json" >"$CASE/r" && cp "$CASE/r" "$CASE/state/runs/run1.json"
    rm "$CASE/evidence/gates/withdraw.json"
    boat gate-check --run run1 --action model
    ok "model-optin-bound-to-run: a run without opt-in is refused" said 'no billed opt-in' ;;
deny-root-luna-vault-path | deny-root-luna-vault | deny-root-handover-dir)
    case "$NAME" in *vault-path) v=LUNA_VAULT_PATH ;; *luna-vault) v=LUNA_VAULT ;; *) v=HANDOVER_DIR ;; esac
    model_setup
    export "$v=$BOAT"
    model_run
    ok "launcher-deny-roots-kept: exit 5" rc_is 5
    ok "typed setup failure" test "$(model_result)" = failed:proxy-setup
    ok "no key resolved, no upstream call" test ! -e "$CASE/proxy-env" -a "$(chats)" = 0
    ok "all deleted" all_deleted ;;
receipt-reused-or-unwritable)
    model_setup
    mkdir -p "$CASE/p1"
    : >"$CASE/p1/receipt.jsonl"
    bash "$BOAT/../../verify/openrouter-slim-runner.sh" --billed --host-proxy --port-file "$CASE/p1/port.json" \
        --dataset "$BOAT/model-case.jsonl" --family claude --proxy-log "$CASE/p1/receipt.jsonl" >"$CASE/err" 2>&1; rc=$?
    ok "a reused receipt is refused" rc_is 2
    ok "zero key resolutions" test ! -e "$CASE/proxy-env" ;;
model-case-digest | model-dataset-invalid-is-setup-failure)
    mkdir -p "$CASE/co"
    cp -R "$BOAT/../.." "$CASE/co/scripts"
    copy="$CASE/co/scripts/vm/boat"
    echo 'not json' >"$copy/model-case.jsonl"
    model_setup
    RUN_SH="$copy/boat-run.sh"
    if [ "$NAME" = model-dataset-invalid-is-setup-failure ]; then
        cp "$copy/model-case.jsonl" "$CASE/inputs/model-case.jsonl"
        jq -c --arg m "$(sha256sum "$copy/model-case.jsonl" | cut -d' ' -f1)" '.model_case_sha256 = $m' "$CASE/state/config.json" >"$CASE/c" && cp "$CASE/c" "$CASE/state/config.json"
        want=failed:proxy-setup
    else
        want=failed:model-case-digest
    fi
    model_run
    ok "exit 5" rc_is 5
    ok "typed result" test "$(model_result)" = "$want"
    ok "no upstream call" test "$(chats)" = 0
    ok "all deleted" all_deleted ;;
integration-failure-cleanup-golden | integration-failure-cleanup-fork | integration-failure-cleanup-fork-lost | integration-failure-cleanup-shard | integration-failure-cleanup-probe | integration-failure-cleanup-model | integration-failure-cleanup-teardown)
    want=5 model=()
    case "$NAME" in
        *-model) STUB_STATUS=502 model=(--model-check); model_setup ;;
        *) run_setup ;;
    esac
    case "$NAME" in
        *-golden) fake '.guest = {recipe: {exitCode: 1}}' ;;
        *-fork) fake '.faults = [{method: "POST", path: "/fork$", status: 400, times: -1}]' ;;
        *-shard) fake '.guest = {shard: {stdout: "[FAIL] scripts/a/test-a.sh\n FAIL: 1\n", exitCode: 1}}' ;;
        *-probe) fake '.guest = {"mark-read": {stdout: "own-present\npeer-present\n"}}' ;;
        *-teardown) fake '.faults = [{method: "DELETE", path: "^/sandboxes/", status: 500, times: -1}]'; want=6 ;;
        *-fork-lost) fake '.faults = [{method: "POST", path: "/fork$", status: 500, times: -1}]'; want=6 ;;
    esac
    boat run --plan trial --waves 2 --billed "${model[@]}" --log "$CASE/run.log"
    ok "exit $want" rc_is "$want"
    ok "a sandbox was started" test "$(jq '.sandboxes | length' "$CASE/fake.json")" -ge 1
    if [ "$want" = 6 ]; then
        ok "a delete was sent" test "$(count_req 'DELETE ')" -ge 1
        ok "entries stay unsettled" jq -e 'any(.entries[]; .state != "settled")' "$CASE"/state/runs/*.json
    else
        ok "all deleted" all_deleted
        ok "every entry settled or void" jq -e 'all(.entries[]; .state == "settled" or .state == "void")' "$CASE"/state/runs/*.json
    fi ;;
run-trial-guard-proof-refused-upfront)
    run_setup
    boat run --plan trial --waves 2 --billed --guard-proof --log "$CASE/run.log"
    ok "exit 2" rc_is 2
    ok "names the paid20 requirement" said "--guard-proof requires --plan paid20"
    ok "no request of any kind" no_requests
    ok "no start recorded" test ! -s "$CASE/state/starts.jsonl"
    ok "no run journalled" test -z "$(ls "$CASE"/state/runs/*.json 2>/dev/null)" ;;
teardown-5xx-pre-delete-get-retried)
    seed_live true
    fake '.faults = [{method: "GET", path: "^/sandboxes/sbx_000001[?]include", status: 503, times: 2}]'
    boat recover
    ok "exit 0" rc_is 0
    ok "settled" test "$(entry state)" = settled
    ok "three reads of the sandbox" test "$(requests | grep -c '^GET /sandboxes/sbx_000001?include')" = 3
    ok "one DELETE" test "$(count_req DELETE)" = 1 ;;
teardown-5xx-pre-delete-get-persistent)
    seed_live true
    fake '.faults = [{method: "GET", path: "^/sandboxes/sbx_000001[?]include", status: 502, times: -1}]'
    boat recover
    ok "exit 6" rc_is 6
    ok "held unreadable-sandbox" test "$(entry state):$(entry cause)" = held:unreadable-sandbox
    ok "the retry is bounded" test "$(requests | grep -c '^GET /sandboxes/sbx_000001?include')" -le 5
    ok "no DELETE" test "$(count_req DELETE)" = 0 ;;
teardown-5xx-operation-poll-retried)
    seed_live true
    fake '.faults = [{method: "GET", path: "^/deletion-operations/", status: 502, times: 2}]'
    boat recover
    ok "exit 0" rc_is 0
    ok "settled" test "$(entry state)" = settled
    ok "three polls" test "$(count_req 'GET /deletion-operations/')" = 3
    ok "one DELETE" test "$(count_req DELETE)" = 1 ;;
teardown-5xx-operation-poll-persistent)
    seed_live true
    fake '.faults = [{method: "GET", path: "^/deletion-operations/", status: 503, times: -1}]'
    boat recover
    ok "exit 6" rc_is 6
    ok "held operation-unproven" test "$(entry state):$(entry cause)" = held:operation-unproven
    ok "the retry is bounded" test "$(count_req 'GET /deletion-operations/')" -le 5
    ok "one DELETE" test "$(count_req DELETE)" = 1 ;;
run-awaiting-create-not-replayed-under-another-plan)
    run_setup
    fake '.faults = [{method: "POST", path: "^/sandboxes$", status: 500, times: 3}]'
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "lost three times: exit 6" rc_is 6
    ok "awaiting under trial" jq -e '.plan == "trial" and .entries[0].state == "awaiting"' "$CASE"/state/runs/*.json
    first="$(ls "$CASE"/state/runs/*.json)"
    paid20_config
    echo $((T0 + 1200)) >"$CASE/clock"
    : >"$CASE/requests.jsonl"
    boat run --plan paid20 --waves 2 --billed --log "$CASE/run2.log"
    ok "fails closed: exit 6" rc_is 6
    ok "the old create is not replayed" test "$(count_req 'POST /sandboxes$')" = 0
    ok "no start of any kind" test "$(count_req POST)" = 0
    ok "still awaiting under its own plan" jq -e '.plan == "trial" and .entries[0].state == "awaiting" and (.entries[0].resolved_by_replay // false) == false' "$first"
    ok "said why" said "belongs to plan trial" ;;
recover-uses-each-runs-own-key)
    seed_live true
    lib
    boat_append run "$(jq -c '.run_id = "run2" | .key_id = "key_9" | .entries[0].id = "sbx_000002"' "$CASE/state/runs/run1.json")"
    fake '.sandboxes += [{id: "sbx_000002", labels: {"himmel-run": "run2", "himmel-role": "golden"}, createdByApiKey: {id: "key_9"}}]'
    successor
    : >"$CASE/requests.jsonl"
    boat recover
    ok "exit 6" rc_is 6
    ok "run1 reads with the successor and is held read-only" jq -e '.entries[0].state == "held" and .entries[0].cause == "no-authority"' "$CASE/state/runs/run1.json"
    ok "run2 is not bound to run1's successor key" jq -es 'any(.[]; .bearer_ok == false)' "$CASE/requests.jsonl"
    ok "run2 is not held read-only" jq -e '.entries[0].cause != "no-authority"' "$CASE/state/runs/run2.json" ;;
run-leftover-unreadable-key-fails-closed)
    run_setup
    lib
    boat_append run "$(jq -cn --argjson d $((T0 + 7200)) '{run_id: "run1", plan: "trial", account_id: "acct_1", key_id: "key_1", cap_deadline: $d, opt_in: "flag",
        grant: {cleanup_survives_withdrawal: true}, entries: [{op: "create", role: "golden", state: "live", id: "sbx_000001", ttl: 3600, reservation: {wall: 3600, weighted: 1800, hours: 0.5, usd: 0.018}}]}')"
    fake '.sandboxes = [{id: "sbx_000001", labels: {"himmel-run": "run1", "himmel-role": "golden"}, createdByApiKey: {id: "key_1"}}]'
    paid20_config
    successor . 2026-12-20T11:30:00Z
    fake ".key_sha256 = \"$KEY_SHA\" | .key_id = \"key_1\""
    : >"$CASE/requests.jsonl"
    boat run --plan paid20 --waves 2 --billed --log "$CASE/run2.log"
    ok "fails closed: exit 6" rc_is 6
    ok "no start of any kind" test "$(count_req POST)" = 0
    ok "the trial sandbox is not deleted" test "$(count_req DELETE)" = 0
    ok "said why" said "no readable key" ;;
recover-unreadable-first-run-does-not-skip-the-next)
    seed_live true
    lib
    paid20_config
    boat_append run "$(jq -c '.run_id = "run2" | .plan = "paid20" | .entries[0].id = "sbx_000002"' "$CASE/state/runs/run1.json")"
    fake '.sandboxes += [{id: "sbx_000002", labels: {"himmel-run": "run2", "himmel-role": "golden"}, createdByApiKey: {id: "key_1"}}] | .usage.sbx_000002 = .usage.sbx_000001'
    successor . 2026-12-20T11:30:00Z
    fake ".key_sha256 = \"$KEY_SHA\" | .key_id = \"key_1\""
    : >"$CASE/requests.jsonl"
    boat recover
    ok "exit 6: the unreadable run is not called clean" rc_is 6
    ok "the readable paid20 run is torn down" jq -e '.entries[0].state == "settled"' "$CASE/state/runs/run2.json"
    ok "its sandbox is deleted" test "$(count_req 'DELETE /sandboxes/sbx_000002')" = 1
    ok "the unreadable run stays open" jq -e '.entries[0].state == "live"' "$CASE/state/runs/run1.json"
    ok "nothing is sent for it" test "$(count_req 'DELETE /sandboxes/sbx_000001')" = 0 ;;
paid100-b1-five-yeses-run)
    run_setup paid100
    run100 2 a
    ok "exit 0" rc_is 0
    ok "three starts" test "$(starts)" = 3
    ok "all deleted" all_deleted
    ok "no start is left recorded" granted_are '[]' ;;
paid100-b2-each-yes)
    run_setup paid100
    for g in go-live oc4 oc5 oc6 oc1; do
        for change in missing no malformed; do
            case "$change" in
                missing) rm "$CASE/evidence/gates/y-$g.json" ;;
                no) record "y-$g" '.decision = "no"' ;;
                malformed) record "y-$g" '.decision = "perhaps"' ;;
            esac
            run100 1 "$g-$change"
            ok "$g $change: exit 2" rc_is 2
            ok "$g $change: named" said "gate $g is not yes"
            yes100 "$g"
        done
    done
    ok "no request" no_requests ;;
paid100-b2-no-between-two-starts)
    run_setup paid100
    jq -cn --arg a "$ACCT" '{gate: "oc6", decision: "no", account_id: $a, plan: "paid100", date: "2026-12-20T09:00:00Z", recorded_by: "operator"}' >"$CASE/no.json"
    fake ".on_request = {method: \"POST\", path: \"/fork\$\", file: \"$CASE/evidence/gates/later.json\", content: $(jq -Rs . "$CASE/no.json")}"
    run100 2 a
    ok "exit 2" rc_is 2
    ok "named" said "gate oc6 is not yes"
    ok "the second fork is not sent" test "$(requests | grep -c '/fork')" = 1
    ok "cleaned up" all_deleted ;;
paid100-b2-no-right-before-a-start)
    run_setup paid100
    jq -cn --arg a "$ACCT" '{gate: "oc6", decision: "no", account_id: $a, plan: "paid100", date: "2026-12-20T09:00:00Z", recorded_by: "operator"}' >"$CASE/no.json"
    fake ".on_request = {method: \"GET\", path: \"/stops/\", file: \"$CASE/evidence/gates/later.json\", content: $(jq -Rs . "$CASE/no.json")}"
    run100 1 a
    ok "exit 2" rc_is 2
    ok "named" said "gate oc6 is not yes"
    ok "the golden sandbox was stopped" test "$(requests | grep -c '^GET .*/stops/')" -ge 1
    ok "no fork is sent" test "$(requests | grep -c '/fork')" = 0
    ok "cleaned up" all_deleted ;;
paid100-b2-no-while-boat-answers)
    run_setup paid100
    gate later oc4 paid100 no 2026-12-20T09:00:00Z
    mv "$CASE/evidence/gates/later.json" "$CASE/no.json"
    mv "$CASE/stubs/secret-tool" "$CASE/stubs/secret-tool.real"
    printf '#!/bin/bash\n! grep -qs %s %s/runs/*.json || mv %s %s 2>/dev/null\nexec %s "$@"\n' "'\"state\":\"intent\"'" "$CASE/state" \
        "$CASE/no.json" "$CASE/evidence/gates/later.json" "$CASE/stubs/secret-tool.real" >"$CASE/stubs/secret-tool"
    chmod +x "$CASE/stubs/secret-tool"
    run100 1 a
    ok "exit 2" rc_is 2
    ok "named" said "gate oc4 is not yes"
    ok "Boat was asked right before the start" test "$(count_req 'GET /limits')" = 2
    ok "no start" test "$(count_req POST)" = 0 ;;
paid100-b3-both-never-counts)
    run_setup paid100
    for g in go-live oc4 oc5; do
        rm "$CASE/evidence/gates/y-$g.json"
        run100 1 "$g-both"
        ok "$g only for both: refused" said "gate $g is not yes"
        yes100 "$g"
        gate later "$g" both no 2026-12-20T09:00:00Z
        run100 1 "$g-no"
        ok "a later no to $g for both: refused" said "gate $g is not yes"
        rm "$CASE/evidence/gates/later.json"
    done
    ok "no request" no_requests ;;
paid100-b4-b5-the-new-conditions)
    run_setup paid100
    n=0
    while IFS='|' read -r g change; do
        n=$((n + 1))
        record "y-$g" "$change"
        run100 1 "$n"
        ok "$g with $change: exit 2" rc_is 2
        ok "$g with $change: named" said "gate $g is not yes"
        yes100 "$g"
    done <<'ROWS'
oc6|del(.price_dollars)
oc6|del(.asked_at)
oc6|.asked_at = "2026-12-19T10:30:00Z"
oc6|del(.quote_ref)
oc6|del(.plan_key)
oc6|.plan_key = ""
oc6|.plan = "both"
oc1|.date = "2026-12-19T09:59:59Z"
oc1|.extra_starts = "continue"
oc1|.auto_topup = "on"
oc1|del(.wallet_dollars)
oc1|.wallet_dollars = "none"
oc1|.wallet_dollars = -1
ROWS
    ok "all rows were read" test "$n" = 13
    ok "no request" no_requests ;;
paid100-b6-another-plan)
    run_setup paid100
    n=0
    while IFS='|' read -r text change; do
        n=$((n + 1))
        fake ".limits |= ($change)"
        run100 1 "$n"
        ok "$change: exit 5" rc_is 5
        ok "$change: named" grep -qx "plan-mismatch $text" "$CASE/err"
        good_limits
    done <<'ROWS'
plan_other|.sandboxPlanKey = "plan_other"
plan_A|.sandboxPlanDollars = 8
unreadable|del(.sandboxPlanKey)
unreadable|.sandboxPlanKey = "plan 7;x"
ROWS
    ok "no start" test "$(count_req POST)" = 0
    use_plan paid500
    run100 1 unknown
    ok "an unknown plan: exit 2" rc_is 2
    ok "an unknown plan: named" said "unknown plan: paid500" ;;
paid100-b7-answers-first | paid100-b7-answers-second)
    run_setup paid100
    n=0
    while IFS='|' read -r half text change; do
        [ "$NAME" = "paid100-b7-answers-$half" ] || continue
        n=$((n + 1))
        fake ".limits |= ($change)"
        run100 1 "$n"
        ok "$change: exit 4" rc_is 4
        ok "$change: its text" grep -qx "boat: admission refused: $text" "$CASE/err"
        good_limits
    done <<'ROWS'
first|account-cannot-start|.canStart = false
first|account-cannot-start|.billingStatus = "past_due"
first|extra-starts-not-fail|.keepGoing.mode = "wallet"
first|wallet-ceiling|.startLimitsWithWallet = {day: 9}
first|next-start-paid|.nextStartDollars = 0.03
first|wallet-changed|.wallet.balanceDollars = 15
second|period-rollover|.planIncluded.periodEnd = "2026-12-20T13:00:59Z"
second|period-rollover|.subscriptionCurrentPeriodEnd = "2026-12-20T13:00:59Z"
second|missing-counter|del(.wallet.balanceDollars)
second|missing-counter|del(.activeSandboxes)
second|missing-counter|del(.planIncluded.vmHoursRemaining)
second|missing-counter|del(.subscriptionCurrentPeriodEnd)
ROWS
    ok "all rows were read" test "$n" = 6
    ok "no start" test "$(count_req POST)" = 0 ;;
paid100-b7-wallet)
    run_setup paid100
    record y-oc1 '.extra_starts = "wallet" | .wallet_dollars = 8'
    fake '.limits |= (.keepGoing = {mode: "wallet", enabled: false} | .wallet = {balanceDollars: 5} | .nextStartDollars = 0.5
        | .startLimitsWithWallet = {perDay: 6000, perHour: 2400, perMinute: 240} | .starts.day.used = 1000)'
    jq -c .limits "$CASE/fake.json" >"$CASE/limits.good"
    n=0
    while IFS='|' read -r text change; do
        n=$((n + 1))
        fake ".limits |= ($change)"
        run100 1 "$n"
        ok "$change: exit 4" rc_is 4
        ok "$change: its text" grep -qx "boat: admission refused: $text" "$CASE/err"
        good_limits
    done <<'ROWS'
extra-starts-not-wallet|.keepGoing.enabled = true
starts-used-up: the included starts are used, and the wallet does not cover a paid start|.wallet.balanceDollars = 0
wallet-changed|.wallet.balanceDollars = 9
missing-counter|del(.startLimitsWithWallet)
ROWS
    ok "all rows were read" test "$n" = 4
    ok "no start" test "$(count_req POST)" = 0
    run100 1 paid
    ok "a paid start from the wallet: exit 0" rc_is 0
    ok "a start was sent" test "$(count_req POST)" -gt 0 ;;
paid100-b7-record-of-granted-starts)
    run_setup paid100
    echo '[{"id":' >"$CASE/granted.json"
    run100 1 broken
    ok "broken: exit 4" rc_is 4
    ok "broken: named" said "admission refused: missing-counter"
    rm "$CASE/granted.json"
    mkdir "$CASE/granted.json.tmp"
    run100 1 unwritable
    ok "not writable: exit 4" rc_is 4
    ok "not writable: named" said "admission refused: missing-counter"
    ok "no start" test "$(count_req POST)" = 0 ;;
paid100-b8-limits-and-the-pools-starts)
    run_setup paid100
    n=0
    while read -r set text at field; do
        n=$((n + 1))
        yes100 oc6 "$set"
        fake ".limits.$field = $at | .limits.sandboxPlanKey = \"plan_$set\""
        run100 1 "$n"
        ok "set $set, $text at $at: exit 4" rc_is 4
        ok "set $set, $text at $at: named" said "admission refused: $text"
        good_limits
    done <<'ROWS'
A active-cap 7 activeSandboxes
A remote-window-minute 10 starts.minute.used
B active-cap 11 activeSandboxes
B remote-window-day 500 starts.day.used
C active-cap 25 activeSandboxes
C remote-window-day 997 starts.day.used
ROWS
    yes100 oc6
    fake '.limits.activeSandboxes = 6'
    jq -cn --argjson t "$T0" '[{id: "s1-pool", at: $t}]' >"$CASE/granted.json"
    run100 1 pool
    ok "the pool's open start counts: exit 4" rc_is 4
    ok "the pool's open start counts: named" said "admission refused: active-cap"
    ok "no start" test "$(count_req POST)" = 0
    rm "$CASE/granted.json"
    run100 1 below
    ok "six machines at set A: exit 0" rc_is 0 ;;
paid100-b8-second-try-with-five-machines)
    run_setup paid100
    fake '.limits.activeSandboxes = 6 | .faults = [{method: "POST", path: "^/sandboxes$", status: 500, times: 1}]'
    run100 1 a
    ok "exit 0" rc_is 0
    ok "the create went out twice" test "$(count_req 'POST /sandboxes$')" = 2
    ok "no start is left recorded" granted_are '[]' ;;
paid100-b8-an-unclear-409-after-a-lost-answer | paid100-b8-a-400-after-a-lost-answer)
    run_setup paid100
    status=400
    case "$NAME" in *409*) status=409 ;; esac
    fake ".faults = [{method: \"POST\", path: \"^/sandboxes\$\", status: 500, times: 1}, {method: \"POST\", path: \"^/sandboxes\$\", status: $status, times: 1, body: {error: {code: \"conflict\"}}}]"
    run100 1 a
    ok "exit 6" rc_is 6
    ok "the create went out twice" test "$(count_req 'POST /sandboxes$')" = 2
    ok "the start is unresolved" jq -es 'any(.[]; .entries[0].state == "held" and .entries[0].cause == "unresolved-intent")' "$CASE"/state/runs/*.json
    ok "its record stays" test "$(jq length "$CASE/granted.json")" = 1 ;;
paid100-b8-a-400-at-once)
    run_setup paid100
    fake '.faults = [{method: "POST", path: "^/sandboxes$", status: 400, times: 1}]'
    run100 1 a
    ok "exit 5" rc_is 5
    ok "one create went out" test "$(count_req 'POST /sandboxes$')" = 1
    ok "no start is left recorded" granted_are '[]' ;;
paid100-b8-a-deletion-without-an-answer)
    run_setup paid100
    fake '.create_overrides = {state: "error"} | .faults = [{method: "DELETE", path: "^/sandboxes/", status: 500, times: 1}]'
    run100 1 a
    ok "exit 6" rc_is 6
    ok "the deletion is unresolved" jq -es 'any(.[]; .entries[0].state == "held" and .entries[0].cause == "lost-operation")' "$CASE"/state/runs/*.json
    ok "its record stays" test "$(jq length "$CASE/granted.json")" = 1 ;;
paid100-b8-open-start-of-an-earlier-run)
    run_setup paid100
    fake '.faults = [{method: "POST", path: "^/sandboxes$", status: 500, times: 3}]'
    run100 1 a
    ok "lost three times: exit 6" rc_is 6
    ok "its record stays" test "$(jq length "$CASE/granted.json")" = 1
    echo $((T0 + 300)) >"$CASE/clock"
    run100 1 b
    ok "the next run: exit 0" rc_is 0
    ok "the open start was resolved" jq -es 'any(.[]; .entries[0].resolved_by_replay == true and .entries[0].state == "settled")' "$CASE"/state/runs/*.json
    ok "no start is left recorded" granted_are '[]' ;;
paid100-b9-hours)
    run_setup paid100
    fake '.limits |= (.activeSandboxes = 6 | .planIncluded.vmHoursRemaining = 23.98)'
    run100 1 a
    ok "a minute less than 24 hours: exit 4" rc_is 4
    ok "a minute less than 24 hours: named" said "admission refused: included-hours"
    ok "a minute less than 24 hours: no start" test "$(count_req POST)" = 0
    fake '.limits.planIncluded.vmHoursRemaining = 24'
    run100 1 b
    ok "24 hours: exit 0" rc_is 0 ;;
paid100-b11-no-to-oc6-then-a-new-one | paid100-b11-new-oc6-and-a-damaged-state)
    seed_live100 false
    case "$NAME" in
        *new-one)
            gate later oc6 paid100 no 2026-12-20T09:00:00Z
            boat preflight
            ok "nothing starts" said "gate oc6 is not yes" ;;
        *)
            gate later oc6 paid100 yes 2026-12-20T09:00:00Z '{"price_dollars": 7, "plan_key": "plan_B", "asked_at": "2026-12-20T08:00:00Z", "quote_ref": "note#2"}'
            boat preflight
            ok "nothing starts before a new oc1" said "gate oc1 is not yes"
            echo '{}' >"$CASE/state/meta.json"
            gate rec reconcile paid100 yes 2026-12-20T11:00:00Z '{"scope": {"account": "acct_1"}, "loss_date": "2026-12-20T10:00:00Z"}'
            boat recover
            ok "the damaged state is refused" rc_is 2
            boat restore
            ok "restored" rc_is 0 ;;
    esac
    boat recover
    ok "cleaned up" test "$rc:$(entry state)" = 0:settled ;;
paid100-b11-no-to-oc4-without-survival | paid100-b11-no-to-oc4-with-survival)
    case "$NAME" in *without*) seed_live100 false ;; *) seed_live100 true ;; esac
    gate later oc4 paid100 no 2026-12-20T09:00:00Z
    : >"$CASE/requests.jsonl"
    boat recover
    case "$NAME" in
        *without*)
            ok "not cleaned up" rc_is 6
            ok "zero calls" no_requests ;;
        *) ok "cleaned up" test "$rc:$(entry state)" = 0:settled ;;
    esac ;;
paid100-b12-upgrade-day)
    run_setup paid20
    paid100_limits
    boat run --plan paid20 --waves 1 --billed --log "$CASE/old.log"
    ok "after the upgrade: exit 5" rc_is 5
    ok "after the upgrade: named" grep -qx plan-mismatch "$CASE/err"
    use_plan paid100
    for g in go-live oc4 oc5 oc6 oc1; do
        run100 1 "before-$g"
        ok "before the yes to $g: refused" test "$rc" = 2 -a -n "$(grep "gate $g is not yes" "$CASE/err")"
        yes100 "$g"
    done
    fake '.limits.sandboxPlanKey = "plan_other"'
    run100 1 other
    ok "another key: named" grep -qx "plan-mismatch plan_other" "$CASE/err"
    ok "up to here no start" test "$(count_req POST)" = 0
    good_limits
    run100 1 trial
    ok "the trial: exit 0" rc_is 0
    ok "the trial: two starts" test "$(jq '.sandboxes | length' "$CASE/fake.json")" = 2
    ok "the trial: cleaned up" all_deleted ;;
paid100-b13-cleaning-up-waits)
    seed_live100 true
    hold_lock 40
    boat recover
    ok "a lock held for 40 seconds: cleaned up" test "$rc:$(entry state)" = 0:settled ;;
paid100-b13-lock-never-free)
    seed_live100 true
    hold_lock 100
    HIMMEL_BOAT_LOCK_SECS=20 boat recover
    ok "exit 2" rc_is 2
    ok "named" said "account lock"
    ok "nothing deleted" test "$(count_req DELETE)" = 0 ;;
cleanup-failed-lock-call-is-reported)
    seed_live true
    lib
    boat_append run "$(jq -c '.run_id = "run2" | .entries[0].id = "sbx_000002"' "$CASE/state/runs/run1.json")"
    fake '.sandboxes += [{id: "sbx_000002", labels: {"himmel-run": "run2", "himmel-role": "golden"}, createdByApiKey: {id: "key_1"}}]
        | .usage.sbx_000002 = .usage.sbx_000001'
    flock_codes 65
    boat teardown --run run1
    ok "teardown: exit 6" rc_is 6
    ok "teardown: named with its exit code" said "the lock call for run run1 failed with exit code 65"
    ok "teardown: no call" no_requests
    flock_codes 65
    boat recover
    ok "recover: exit 6" rc_is 6
    ok "recover: named" said "the lock call failed for run(s) run1"
    ok "recover: run1 stays live" test "$(entry state)" = live
    ok "recover: the other run is cleaned" test "$(jq -r '.entries[0].state' "$CASE/state/runs/run2.json")" = settled
    boat recover
    ok "with a working lock: cleaned" test "$rc:$(entry state)" = 0:settled ;;
run-failed-lock-call-starts-nothing)
    seed_live true
    fake '.seq = 1'
    flock_codes 65
    boat run --plan trial --waves 1 --billed --log "$CASE/run.log"
    ok "exit 6" rc_is 6
    ok "named" said "the lock call for run run1 failed with exit code 65"
    ok "nothing is started" test "$(count_req POST)" = 0 ;;
run-held-lock-is-passed-over)
    seed_live true
    fake '.seq = 1'
    exec 8>"$CASE/boat-run-run1.lock"
    flock 8
    boat run --plan trial --waves 1 --billed --log "$CASE/run.log"
    ok "exit 0" rc_is 0
    ok "a held lock is no failed call" no_lock_failure_named
    ok "the held run stays live" test "$(entry state)" = live ;;
run-awaiting-create-and-the-run-lock)
    run_setup
    fake '.faults = [{method: "POST", path: "^/sandboxes$", status: 500, times: 3}]'
    boat run --plan trial --waves 2 --billed --log "$CASE/run.log"
    ok "awaiting" test "$(jq -r '.entries[0].state' "$CASE"/state/runs/*.json)" = awaiting
    first="$(ls "$CASE"/state/runs/*.json)"
    id="$(basename "$first" .json)"
    echo $((T0 + 1200)) >"$CASE/clock"
    : >"$CASE/requests.jsonl"
    exec 8>"$CASE/boat-run-$id.lock"
    flock 8
    boat run --plan trial --waves 2 --billed --log "$CASE/run2.log"
    ok "held: exit 6" rc_is 6
    ok "held: as before" said "an earlier run holds an entry; no new start"
    ok "held: no failed call is named" no_lock_failure_named
    exec 8>&-
    flock_codes 1 65
    boat run --plan trial --waves 2 --billed --log "$CASE/run3.log"
    ok "failed call: exit 6" rc_is 6
    ok "failed call: named" said "the lock call for run $id failed with exit code 65"
    ok "failed call: says what is left" said "the awaiting create of run $id is not replayed"
    ok "no start of any kind" test "$(count_req POST)" = 0 ;;
*) echo "bad $NAME: unknown case"; bad=1 ;;
esac
exit "$bad"
