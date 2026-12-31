#!/usr/bin/env bash
# Smoke test for scripts/luna/pipeline-cadence.sh (cron path,
# daily harvest+triage worker, no-LLM fetch-health worker).
#
# Four cadence tasks are armed: HIMMEL-Pipeline-FetchHealth (daily 03:30 ->
# direct fetch-health.py), HIMMEL-Pipeline-Harvest (daily 02:00 ->
# /harvest-clips + /triage-clips), HIMMEL-Pipeline-Synthesize (daily 03:05
# -> /synthesize-clips + /archive-clips), and HIMMEL-Pipeline-Health (daily
# 04:00 -> vault-lint / obsidian-triage:vault-lint).
# The three Claude workers launch with explicit --model pins
# (harvest/synth and health, routed); fetch health is a plain
# Python script. All four workers are exercised throughout the dry-run / arm /
# shape / status / dedup / force / disarm / rollback tests below.
#
# Strategy: replace the scheduler with a fake — crontab via the
# PIPELINE_CRONTAB seam (a state-file crontab that supports -l and -
# install); point PIPELINE_BAT_DIR at a temp dir so the runners (.sh) are
# inspectable; put a fake `claude` first on PATH. The POSIX code path is
# forced with an OSTYPE override.
#
# Cron suite covers (C*):
#   C1.  status with empty crontab ("no crontab for user") -> not armed.
#   C2.  arm --dry-run prints runner bodies + all four entries, touches nothing.
#   C3.  arm installs the marker-tagged entries (all daily: 30 03 and
#        00 02, 05 03, 00 04) + executable runner .sh files; pre-existing
#        unrelated crontab lines survive.
#   C4.  Runner .sh is interactive-claude shaped: bounded `< /dev/null`,
#        chained synthesize->archive prompt, NO -p/--print/--bg, log
#        rotation + fire stamp.
#   C5.  status after arm -> all four ARMED (+ run-log line).
#   C6.  Re-arm without --force -> exit 3 (dedup), nothing duplicated.
#   C7.  Re-arm --force + flag overrides -> entries replaced, unrelated
#        line still intact, still exactly four markers.
#   C8.  disarm removes entries + runners, keeps unrelated lines;
#        second disarm is a no-op (rc 0).
#   C9.  Fail-closed: crontab -l fails (rc 1 + stderr) -> arm/status
#        exit 2; disarm exits 2 and keeps the runners.
#   C9b. Crashed crontab -l (rc=255, EMPTY stderr) is NOT trusted-empty.
#   C10. crontab install failure on fresh arm -> rc 4; no runner promoted
#        to its final path, no staged .tmp litter.
#   C10b. --force re-arm with failing install -> rc 4; OLD runners + OLD
#        entries fully intact (no new-config half-state).
#   C10c. disarm with failing install -> rc 4; entries + runners kept
#        (install-succeeds-BEFORE-rm ordering invariant).
#   C11. Hostile vault dirname + runner dir (& $ space %) land %q/\%-
#        escaped in runner + entry — no fire-time injection.
#   C15. Armed runner .sh EXECUTES end-to-end (recording claude stub,
#        hostile dirnames): log created with stub output + [fired] stamp,
#        prompt arrives as a SINGLE argv, cwd resolves to the vault,
#        second fire rotates .log -> .log.prev, status shows a real
#        mtime (date -r / stat -f fallback, not '?').
#   C12. Validation rejects bad input on the cron path -> rc 1.
#   C13. Unknown platform (OSTYPE=beos) -> exit 2.
#   C14. Dry-run disarm with armed entries prints DRY tail, touches
#        nothing.
set -euo pipefail
unset STUB_EFFORT

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/pipeline-cadence.sh"
HOME_LIB="$SCRIPT_DIR/../lib/resolve-user-home.sh"

PASS=0
FAIL=0
TMP_ROOT=""

# shellcheck disable=SC2329 # cleanup runs only via the EXIT trap
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }
assert_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F -- "$needle"; then pass "$name"; else fail "$name" "missing: $needle"; fi
}
assert_not_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F -- "$needle"; then fail "$name" "unexpected: $needle"; else pass "$name"; fi
}
assert_rc() {
    local name="$1" want="$2" got="$3"
    if [ "$got" = "$want" ]; then pass "$name"; else fail "$name" "expected rc=$want, got rc=$got"; fi
}
summary() {
    echo
    echo "===================================="
    echo "test summary: $PASS passed, $FAIL failed"
    echo "===================================="
    [ "$FAIL" -gt 0 ] && exit 1 || exit 0
}

build_hook_sandbox() {
    local sb="$1" real_hooks real_lib
    real_hooks="$(cd "$SCRIPT_DIR/../hooks" && pwd)"
    real_lib="$(cd "$SCRIPT_DIR/../lib" && pwd)"
    mkdir -p "$sb/scripts/hooks" "$sb/scripts/luna" "$sb/scripts/lib"
    cp "$SCRIPT" "$sb/scripts/luna/pipeline-cadence.sh"
    cp "$HOME_LIB" "$sb/scripts/lib/resolve-user-home.sh"
    cp "$real_lib/cadence-format.sh" "$sb/scripts/lib/cadence-format.sh"
    cp "$real_lib/crontab-locked-rmw.sh" "$real_lib/prim.sh" "$sb/scripts/lib/"
    cp "$real_lib/flow-run-ledger.sh" "$sb/scripts/lib/flow-run-ledger.sh"
    cp "$real_lib/flow-run-ledger-path.sh" "$sb/scripts/lib/flow-run-ledger-path.sh"
    cp "$real_lib/macos-fda-warning.sh" "$sb/scripts/lib/macos-fda-warning.sh"
    cp "$real_hooks/auto-approve-safe-bash.sh" "$sb/scripts/hooks/"
    cp "$real_hooks/cadence-deny-background.sh" "$sb/scripts/hooks/"
    cp "$real_hooks/cadence-approve-engines.sh" "$sb/scripts/hooks/"
    cp "$real_hooks/cadence-deny-powershell.sh" "$sb/scripts/hooks/"
    printf '%s' "$sb/scripts/luna/pipeline-cadence.sh"
}

TMP_ROOT=$(mktemp -d) || { echo "cannot make a scratch folder" >&2; exit 1; }
export HOME="$TMP_ROOT/home"
mkdir -p "$HOME"
export HIMMEL_STATE_DIR="$TMP_ROOT/state"
export HIMMEL_POLICY_FOLLOWS_HOME=1
unset HIMMEL_JOBS_DIR HIMMEL_CLAUDE_TOKEN_FILE CADENCE_ALERT_STREAK_DIR
export HIMMEL_PROVENANCE_DIR="$TMP_ROOT/provenance"
export CADENCE_USAGE_SKIP_REFRESH=1
export CADENCE_USAGE_CACHE="$TMP_ROOT/no-such-usage-cache.json"
export CADENCE_USAGE_LEDGER="$TMP_ROOT/cadence-ledger.jsonl"
export HIMMEL_ROUTE_LEDGER="$TMP_ROOT/route-ledger.jsonl" ROUTE_ASK_LOG="$TMP_ROOT/route-asks"

mkdir -p "$TMP_ROOT/bin"
cat > "$TMP_ROOT/route-ok.mjs" <<'JS'
import { appendFileSync } from 'node:fs';
appendFileSync(process.env.ROUTE_ASK_LOG, `${process.argv.slice(2).join(' ')}\n`);
process.stdout.write(JSON.stringify({ model: `${process.argv[4].replace('pipeline-', 'stub-')}-model`, effort_sent: process.env.STUB_EFFORT ?? null }));
JS
printf 'process.exit(3);\n' > "$TMP_ROOT/route-fail.mjs"
export PIPELINE_ROUTE_MJS="$TMP_ROOT/route-ok.mjs"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP_ROOT/bin/claude"
chmod +x "$TMP_ROOT/bin/claude"
printf '#!/bin/sh\necho "no crontab for fakeuser" >&2\nexit 1\n' > "$TMP_ROOT/bin/crontab"
chmod +x "$TMP_ROOT/bin/crontab"
export PATH="$TMP_ROOT/bin:$PATH"

FAKE_WSCRIPT="$TMP_ROOT/wscript-fake.exe"
printf '#!/bin/sh\nexit 0\n' > "$FAKE_WSCRIPT"
chmod +x "$FAKE_WSCRIPT"
FAKE_WSH_POWERSHELL="$TMP_ROOT/powershell-wsh-fake.sh"
printf '#!/bin/sh\necho ABSENT\n' > "$FAKE_WSH_POWERSHELL"
chmod +x "$FAKE_WSH_POWERSHELL"
export CADENCE_WSCRIPT_BIN="$FAKE_WSCRIPT"
export CADENCE_WSH_POWERSHELL="$FAKE_WSH_POWERSHELL"

export WORKSPACE_TRUST_CONFIG="$TMP_ROOT/claude-trust.json"
export HIMMEL_FLOW_RUNS_LEDGER="$TMP_ROOT/flow-runs.jsonl"
export HIMMEL_JOBS_DIR="$TMP_ROOT/jobs"
DEFAULT_JOBS="$HOME/.himmel/state/jobs"
mkdir -p "$DEFAULT_JOBS"
echo '{}' > "$DEFAULT_JOBS/pipeline-harvest.json"
touch -t 200001010000 "$DEFAULT_JOBS/pipeline-harvest.json"
default_jobs_snapshot() {
    find "$DEFAULT_JOBS" -type f | LC_ALL=C sort | while IFS= read -r f; do
        printf '%s %s\n' "$f" "$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f")"  # gnu-ok: BSD stat -f is paired on the same line
    done
}
DEFAULT_JOBS_BEFORE=$(default_jobs_snapshot)
export CADENCE_ALERT_FILE="$TMP_ROOT/cadence-alerts.log"
export CADENCE_ALERT_DEDUPE_DIR="$TMP_ROOT/cadence-alert-sent"
export CADENCE_ALERT_SEND_FAILED_MARK="$TMP_ROOT/send-failed-mark"
ALERT_SENDS="$TMP_ROOT/alert-sends.log"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n' "$ALERT_SENDS" > "$TMP_ROOT/alert-send-rec"
chmod +x "$TMP_ROOT/alert-send-rec"
export CADENCE_ALERT_SEND_CMD="$TMP_ROOT/alert-send-rec"

VAULT="$TMP_ROOT/vault"
mkdir -p "$VAULT"

HEADLESS_RE='(^|[^A-Za-z0-9_-])claude[[:space:]]+(-p|--print|--bg)($|[^A-Za-z0-9_-])'

echo "TEST: default_vault resolves the cross-platform default vault"
DV_SRC="$(sed -n '/^resolve_user_home()/,/^}/p' "$HOME_LIB"; sed -n '/^default_vault()/,/^}/p' "$HOME_LIB")"
run_dv() { env "$@" bash -c "$DV_SRC"$'\n'"default_vault"; }

dv_a=$(run_dv LUNA_VAULT_PATH="/some/explicit/vault" USERPROFILE='C:\Users\x')
assert_contains "default_vault honors LUNA_VAULT_PATH" "/some/explicit/vault" "$dv_a"
assert_not_contains "LUNA_VAULT_PATH used verbatim (no Documents/luna append)" "Documents/luna" "$dv_a"

dv_b=$(run_dv -u LUNA_VAULT_PATH -u USERPROFILE HOME="/posix/home")
assert_contains "default_vault POSIX shape is \$HOME/Documents/luna" "/posix/home/Documents/luna" "$dv_b"

dv_d=$(run_dv -u LUNA_VAULT_PATH -u USERPROFILE -u HOME)
assert_contains "default_vault falls back to /tmp when HOME+USERPROFILE unset" "/tmp/Documents/luna" "$dv_d"

echo "TEST: resolve_user_home resolves the cross-platform user home"
RUH_SRC="$(sed -n '/^resolve_user_home()/,/^}/p' "$HOME_LIB")"
run_ruh() { env "$@" bash -c "$RUH_SRC"$'\n'"resolve_user_home"; }

ruh_posix=$(run_ruh -u USERPROFILE HOME="/posix/home")
assert_contains "resolve_user_home POSIX shape is \$HOME" "/posix/home" "$ruh_posix"
assert_not_contains "resolve_user_home returns home only (no Documents append)" "Documents" "$ruh_posix"

ruh_floor=$(run_ruh -u USERPROFILE -u HOME)
assert_contains "resolve_user_home floor is /tmp when HOME+USERPROFILE unset" "/tmp" "$ruh_floor"

CSTATE="$TMP_ROOT/cron-state"
mkdir -p "$CSTATE"

FAKE_CRONTAB="$TMP_ROOT/crontab-fake.sh"
cat >"$FAKE_CRONTAB" <<FAKE
#!/usr/bin/env bash
CSTATE="$CSTATE"
FAKE
cat >>"$FAKE_CRONTAB" <<'FAKE'
case "${1:-}" in
    -l)
        # `touch $CSTATE/fail-list`: -l fails like a permission error —
        # rc=1 with stderr that is NOT the no-crontab signature.
        if [ -e "$CSTATE/fail-list" ]; then
            echo "crontab: must be privileged to use -l" >&2
            exit 1
        fi
        # `touch $CSTATE/fail-list-255`: crashed tool — rc=255 with
        # EMPTY stderr. Must NOT be trusted as "empty crontab".
        if [ -e "$CSTATE/fail-list-255" ]; then
            exit 255
        fi
        if [ -f "$CSTATE/crontab" ]; then
            cat "$CSTATE/crontab"
        else
            echo "no crontab for fakeuser" >&2
            exit 1
        fi
        ;;
    -)
        # `touch $CSTATE/fail-write`: install from stdin fails.
        if [ -e "$CSTATE/fail-write" ]; then
            echo "crontab: error writing new crontab" >&2
            exit 1
        fi
        cat > "$CSTATE/crontab"
        ;;
    *)
        echo "crontab-fake: unsupported argv: $*" >&2
        exit 64
        ;;
esac
FAKE
chmod +x "$FAKE_CRONTAB"

CRON_DIR="$TMP_ROOT/cron-runners"

run_cron() {
    env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" \
        PIPELINE_BAT_DIR="$CRON_DIR" bash "$SCRIPT" "$@"
}

echo "TEST: missing / unknown subcommand rejected"
rc=0; out=$(run_cron 2>&1) || rc=$?
assert_rc "no subcommand -> rc 1" 1 "$rc"
rc=0; out=$(run_cron frobnicate 2>&1) || rc=$?
assert_rc "unknown subcommand -> rc 1" 1 "$rc"

echo "TEST: cron status with no crontab installed"
out=$(run_cron status)
assert_contains "cron fetch-health not armed" "not armed  HIMMEL-Pipeline-FetchHealth" "$out"
assert_contains "cron harvest not armed"    "not armed  HIMMEL-Pipeline-Harvest"    "$out"
assert_contains "cron harvest not-armed summary names the full daily chain" "-> /harvest-clips + /triage-clips + /ig-media-enrich" "$out"
assert_contains "cron synthesize not armed" "not armed  HIMMEL-Pipeline-Synthesize" "$out"
assert_contains "cron health not armed"     "not armed  HIMMEL-Pipeline-Health"     "$out"

echo "TEST: cron arm rejects invalid input (shared validation)"
rc=0; out=$(run_cron arm --vault "$VAULT" --fetch-health-time 24:61 2>&1) || rc=$?
assert_rc "cron bad --fetch-health-time -> rc 1" 1 "$rc"
rc=0; out=$(run_cron arm --vault "$VAULT" --harvest-time 24:61 2>&1) || rc=$?
assert_rc "cron bad --harvest-time -> rc 1" 1 "$rc"
rc=0; out=$(run_cron arm --vault "$VAULT" --synth-time 25:00 2>&1) || rc=$?
assert_rc "cron bad --synth-time -> rc 1" 1 "$rc"
rc=0; out=$(run_cron arm --vault "$VAULT" --ig-limit abc 2>&1) || rc=$?
assert_rc "cron bad --ig-limit (abc) -> rc 1" 1 "$rc"
assert_contains "cron bad --ig-limit message names flag" "--ig-limit must be a non-negative integer" "$out"
rc=0; out=$(run_cron arm --vault "$VAULT" --synth-day mon 2>&1) || rc=$?
assert_rc "cron removed --synth-day -> rc 1" 1 "$rc"
assert_contains "cron --synth-day message points at daily" "daily now" "$out"
rc=0; out=$(run_cron arm --vault "$VAULT" --health-day sun --dry-run 2>&1) || rc=$?
assert_rc "cron --health-day sun accepted" 0 "$rc"
assert_contains "cron --health-day sun -> weekly Sunday entry" "00 04 * * 0" "$out"
rc=0; out=$(run_cron arm --vault "$VAULT" --health-day daily --dry-run 2>&1) || rc=$?
assert_rc "cron --health-day daily accepted" 0 "$rc"
assert_contains "cron --health-day daily -> every-day entry" "00 04 * * *" "$out"
rc=0; out=$(run_cron arm --vault "$VAULT" --health-day=15 2>&1) || rc=$?
assert_rc "cron bad --health-day -> rc 1" 1 "$rc"
assert_contains "cron bad --health-day names the accepted set" "MON TUE WED THU FRI SAT SUN DAILY" "$out"
rc=0; out=$(run_cron arm --vault "$VAULT" --health-model "" 2>&1) || rc=$?
assert_rc "cron empty --health-model -> rc 1" 1 "$rc"
rc=0; out=$(run_cron arm --vault "$VAULT" --harvest-model "" 2>&1) || rc=$?
assert_rc "cron empty --harvest-model -> rc 1" 1 "$rc"
assert_contains "cron empty --harvest-model message names the flag + grammar" "--harvest-model must match [A-Za-z0-9][A-Za-z0-9._:-]*" "$out"
rc=0; out=$(run_cron arm --vault "$VAULT" --harvest-model 'a"&b' 2>&1) || rc=$?
assert_rc "cron hostile --harvest-model (\" and &) -> rc 1" 1 "$rc"
assert_contains "cron hostile model message names the flag" "--harvest-model" "$out"
assert_contains "cron hostile model message names the grammar" "[A-Za-z0-9][A-Za-z0-9._:-]*" "$out"
assert_contains "cron hostile model message echoes the offending value" "a\"&b" "$out"
rc=0; out=$(run_cron arm --vault "$VAULT" --harvest-model " " 2>&1) || rc=$?
assert_rc "cron whitespace-only --harvest-model -> rc 1" 1 "$rc"
assert_contains "cron whitespace model message names the flag" "--harvest-model" "$out"
rc=0; out=$(run_cron arm --vault "$TMP_ROOT/does-not-exist" 2>&1) || rc=$?
assert_rc "cron missing vault dir -> rc 1" 1 "$rc"

echo "TEST: cron arm --dry-run prints plan, installs nothing"
out=$(run_cron arm --vault "$VAULT" --dry-run)
assert_contains "dry-run daily fetch-health entry" "30 03 * * *" "$out"
assert_contains "dry-run fetch-health marker" "# HIMMEL-Pipeline-FetchHealth" "$out"
assert_contains "dry-run fetch-health runner is no-LLM" "fetch-health.py" "$out"
assert_contains "dry-run daily harvest entry" "00 02 * * *" "$out"
assert_contains "dry-run daily synth entry at 03:05" "05 03 * * *" "$out"
assert_not_contains "dry-run synth entry is off the vault sweep minute" "00 03 * * *" "$out"
assert_contains "dry-run weekly health entry"  "00 04 * * 0" "$out"
assert_contains "dry-run harvest marker" "# HIMMEL-Pipeline-Harvest" "$out"
assert_contains "dry-run synth marker"  "# HIMMEL-Pipeline-Synthesize" "$out"
assert_contains "dry-run shows bounded run" "< /dev/null" "$out"
assert_contains "dry-run pre-trusts vault" "would pre-trust workspace '$VAULT'" "$out"
if [ ! -f "$CSTATE/crontab" ]; then
    pass "dry-run installed no crontab"
else
    fail "dry-run installed a crontab" "$(cat "$CSTATE/crontab")"
fi
if [ ! -d "$CRON_DIR" ]; then
    pass "dry-run wrote no runner .sh"
else
    fail "dry-run wrote runners" "$(ls "$CRON_DIR")"
fi

echo "TEST: cron arm installs entries with defaults, preserves unrelated lines"
printf '5 5 * * * /usr/bin/true # keep-me\n' > "$CSTATE/crontab"
out=$(run_cron arm --vault "$VAULT")
assert_contains "cron arm banner" "PIPELINE CADENCE ARMED" "$out"
if command -v node >/dev/null 2>&1; then
    trust=$(WT_F="$WORKSPACE_TRUST_CONFIG" WT_K="$VAULT" node -e 'try{const j=JSON.parse(require("fs").readFileSync(process.env.WT_F,"utf8"));process.stdout.write(String(j.projects&&j.projects[process.env.WT_K]&&j.projects[process.env.WT_K].hasTrustDialogAccepted))}catch(e){process.stdout.write("ERR")}')
    assert_contains "cron arm pre-trusts vault in config" "true" "$trust"
fi
tab=$(cat "$CSTATE/crontab" 2>/dev/null || echo MISSING)
assert_contains "daily fetch-health entry 03:30, after the harvest" "30 03 * * *" "$tab"
fh_time=$(awk '/# HIMMEL-Pipeline-FetchHealth/{printf "%02d%02d", $2, $1}' "$CSTATE/crontab")
hv_time=$(awk '/# HIMMEL-Pipeline-Harvest/{printf "%02d%02d", $2, $1}' "$CSTATE/crontab")
if [ -n "$fh_time" ] && [ -n "$hv_time" ] && [ "$fh_time" -gt "$hv_time" ]; then
    pass "fetch-health is scheduled after the harvest"
else
    fail "fetch-health ($fh_time) is not after the harvest ($hv_time)" "$tab"
fi
assert_contains "fetch-health entry marker-tagged" "# HIMMEL-Pipeline-FetchHealth" "$tab"
assert_contains "fetch-health entry fires the runner" "pipeline-fetch-health.sh" "$tab"
assert_contains "daily harvest entry 02:00"  "00 02 * * *" "$tab"
assert_contains "daily synth entry 03:05"    "05 03 * * *" "$tab"
assert_contains "weekly health entry SUN 04:00"   "00 04 * * 0" "$tab"
assert_contains "harvest entry marker-tagged" "# HIMMEL-Pipeline-Harvest"     "$tab"
assert_contains "synth entry marker-tagged"  "# HIMMEL-Pipeline-Synthesize" "$tab"
assert_contains "health entry marker-tagged" "# HIMMEL-Pipeline-Health"     "$tab"
jobs=$( . "$SCRIPT_DIR/../lib/provenance.sh" && . "$SCRIPT_DIR/../lib/provenance-read.sh" && prov_read_load >/dev/null && prov_read_units --kind job | jq -r '"\(.unit) ours=\(.ours) scheduler=\(.fields.scheduler)"' | LC_ALL=C sort )
assert_contains "arm recorded all four pipeline jobs (ours, cron)" \
    "HIMMEL-Pipeline-FetchHealth ours=true scheduler=cron
HIMMEL-Pipeline-Harvest ours=true scheduler=cron
HIMMEL-Pipeline-Health ours=true scheduler=cron
HIMMEL-Pipeline-Synthesize ours=true scheduler=cron" "$jobs"
assert_contains "harvest entry fires the runner" "pipeline-harvest.sh"    "$tab"
assert_contains "synth entry fires the runner"  "pipeline-synthesize.sh" "$tab"
assert_contains "health entry fires the runner" "pipeline-health.sh"     "$tab"
assert_contains "unrelated entry preserved" "keep-me" "$tab"
if [ -x "$CRON_DIR/pipeline-fetch-health.sh" ] && [ -x "$CRON_DIR/pipeline-harvest.sh" ] && [ -x "$CRON_DIR/pipeline-synthesize.sh" ] && [ -x "$CRON_DIR/pipeline-health.sh" ]; then
    pass "runner .sh files written + executable"
else
    fail "runner .sh files missing or not executable" "$(ls -l "$CRON_DIR" 2>/dev/null || true)"
fi

echo "TEST: runner .sh is bounded interactive claude (no headless flags)"
fetch_health_sh=$(cat "$CRON_DIR/pipeline-fetch-health.sh" 2>/dev/null || echo MISSING)
harvest_sh=$(cat "$CRON_DIR/pipeline-harvest.sh" 2>/dev/null || echo MISSING)
synth_sh=$(cat "$CRON_DIR/pipeline-synthesize.sh" 2>/dev/null || echo MISSING)
health_sh=$(cat "$CRON_DIR/pipeline-health.sh" 2>/dev/null || echo MISSING)
# shellcheck source=../lib/cadence-format.sh
# shellcheck disable=SC1091
. "$(dirname "$0")/../lib/cadence-format.sh"
FMT="$CADENCE_RUNNER_FORMAT_VERSION"
assert_contains "harvest runner writes the ok status through job-status.sh" "job-status.sh write pipeline-harvest 0 ok" "$harvest_sh"
assert_contains "harvest runner writes the failed status with its error code" "write pipeline-harvest \"\$_jrc\" failed \"\$_fail\"" "$harvest_sh"
assert_contains "harvest runner records a bank skip as skipped bank-at-threshold" "write pipeline-harvest 0 skipped bank-at-threshold" "$harvest_sh"
assert_contains "synth runner records a no-new-input skip" "write pipeline-synthesize 0 skipped no-new-input" "$synth_sh"
assert_contains "fetch-health runner stamps the format version" "# himmel-cadence-runner-format: $FMT" "$fetch_health_sh"
assert_contains "fetch-health runner invokes the plain probe script" "fetch-health.py" "$fetch_health_sh"
assert_not_contains "fetch-health runner invokes no claude" "claude --model" "$fetch_health_sh"
assert_contains "fetch-health runner restores arming PATH" '; export PATH' "$fetch_health_sh"
assert_contains "fetch-health runner guards the repo .env source" '] && . ' "$fetch_health_sh"
assert_contains "fetch-health runner .env source targets the repo env file" '/.env' "$fetch_health_sh"
assert_contains "fetch-health runner opens a flow-run ledger row" '--append-start pipeline-fetch-health' "$fetch_health_sh"
assert_contains "fetch-health runner closes the flow-run ledger row" '--append-end pipeline-fetch-health' "$fetch_health_sh"
assert_contains "fetch-health runner names the worker's task in the start row" 'HIMMEL-Pipeline-FetchHealth' "$fetch_health_sh"
# shellcheck disable=SC2016  # the runner's own $_rc, asserted as literal emitted text
assert_contains "fetch-health runner derives the outcome from the probe rc" '_flow_outcome=complete; [ "$_rc" = 0 ] || _flow_outcome=error' "$fetch_health_sh"

echo "TEST: fetch-health runner PATH export resolves a probe binary under env -i"
if command -v env >/dev/null 2>&1 && [ -x /bin/sh ]; then
    stub_dir="$TMP_ROOT/c4d-stubbin"
    mkdir -p "$stub_dir"
    probe_stub="$stub_dir/fetch-health-probe-stub"
    printf '#!/bin/sh\nexit 0\n' > "$probe_stub"
    chmod +x "$probe_stub"
    q_clean_path=$(printf '%q' "$stub_dir:/usr/bin:/bin")
    with_export="$TMP_ROOT/env-i-with-path.sh"
    without_export="$TMP_ROOT/env-i-without-path.sh"
    {
        printf '#!/bin/sh\n'
        printf 'PATH=%s; export PATH\n' "$q_clean_path"
        printf 'command -v fetch-health-probe-stub >/dev/null 2>&1\n'
    } > "$with_export"
    printf '#!/bin/sh\ncommand -v fetch-health-probe-stub >/dev/null 2>&1\n' > "$without_export"
    chmod +x "$with_export" "$without_export"
    if env -i /bin/sh "$with_export" >/dev/null 2>&1 && ! env -i /bin/sh "$without_export" >/dev/null 2>&1; then
        pass "fetch-health runner PATH export restores binary resolution under env -i"
    else
        fail "fetch-health runner PATH export did not gate binary resolution under env -i" "clean_path=$q_clean_path"
    fi
else
    pass "fetch-health runner env -i execution skipped (host lacks env -i / /bin/sh)"
fi
assert_contains "harvest runner stamps the format version" "# himmel-cadence-runner-format: $FMT" "$harvest_sh"
assert_contains "synth runner stamps the format version"   "# himmel-cadence-runner-format: $FMT" "$synth_sh"
assert_contains "health runner stamps the format version"  "# himmel-cadence-runner-format: $FMT" "$health_sh"
ENV_LINE='export BASH_DEFAULT_TIMEOUT_MS=600000 CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1'
for what in harvest synth health; do
    body_var="${what}_sh"
    body="${!body_var}"
    env_count=$(grep -cxF -- "$ENV_LINE" <<< "$body" || true)
    assert_rc "$what runner sets both Claude settings exactly once" 1 "$env_count"
    env_at=$(grep -nxF -- "$ENV_LINE" <<< "$body" | cut -d: -f1 || true)
    call_at=$(grep -nF -m1 -- '--permission-mode' <<< "$body" | cut -d: -f1 || true)
    if [ -n "$env_at" ] && [ -n "$call_at" ] && [ "$env_at" -lt "$call_at" ]; then
        pass "$what runner sets both Claude settings before the claude call"
    else
        fail "$what runner does not set both Claude settings before the claude call" "settings line: $env_at, claude line: $call_at"
    fi
done
assert_not_contains "fetch-health runner sets no Claude background setting" "CLAUDE_CODE_DISABLE_BACKGROUND_TASKS" "$fetch_health_sh"
assert_contains "harvest runner restores arm-time PATH snapshot" '; export PATH' "$harvest_sh"
assert_contains "synth runner restores arm-time PATH snapshot"   '; export PATH' "$synth_sh"
assert_contains "health runner restores arm-time PATH snapshot"  '; export PATH' "$health_sh"

echo "TEST: claude runners load the OAuth token from a file, fetch-health does not (SCRUM-4)"
if [ "$FMT" -ge 24 ]; then pass "runner format is at least v24 (token-file load)"; else fail "runner format is $FMT, want >= 24"; fi
for _w in harvest synth health; do
    _rsh_var="${_w}_sh"
    _rsh="${!_rsh_var}"
    assert_contains "$_w runner has the token-file load" 'CLAUDE_CODE_OAUTH_TOKEN' "$_rsh"
    assert_contains "$_w runner names the default token path" '/.himmel/secrets/claude-oauth-token' "$_rsh"
    assert_contains "$_w runner honours HIMMEL_CLAUDE_TOKEN_FILE" 'HIMMEL_CLAUDE_TOKEN_FILE' "$_rsh"
done
assert_not_contains "fetch-health runner has no token-file load" 'CLAUDE_CODE_OAUTH_TOKEN' "$fetch_health_sh"
tok_snippet="$TMP_ROOT/token-snippet.sh"
awk '/^if \[ -z "\$\{CLAUDE_CODE_OAUTH_TOKEN/{p=1} p{print} p&&/^fi$/{exit}' "$CRON_DIR/pipeline-harvest.sh" > "$tok_snippet"
tok_probe="$TMP_ROOT/token-probe.sh"
cat > "$tok_probe" <<'PROBE'
# read-sink-ok: test probe sources the snippet under test, a fixture file under the test's own TMP_ROOT
. "$1"
exec /bin/sh -c 'printf "<%s>" "${CLAUDE_CODE_OAUTH_TOKEN-UNSET}"'
PROBE
run_token_snippet() { env -i PATH=/usr/bin:/bin "$@" /bin/sh "$tok_probe" "$tok_snippet"; }
printf 'fake-token-123\n' > "$TMP_ROOT/fake-token"
assert_contains "extracted token snippet is non-empty" 'CLAUDE_CODE_OAUTH_TOKEN' "$(cat "$tok_snippet")"
assert_rc "token file present -> exported, nothing printed" "<fake-token-123>" "$(run_token_snippet HIMMEL_CLAUDE_TOKEN_FILE="$TMP_ROOT/fake-token")"
assert_rc "token file absent -> nothing exported, nothing printed" "<UNSET>" "$(run_token_snippet HIMMEL_CLAUDE_TOKEN_FILE="$TMP_ROOT/no-such-token")"
assert_rc "variable already set -> not overwritten" "<already-set>" "$(run_token_snippet HIMMEL_CLAUDE_TOKEN_FILE="$TMP_ROOT/fake-token" CLAUDE_CODE_OAUTH_TOKEN=already-set)"
assert_contains "harvest runner cds into vault" "cd $VAULT || {" "$harvest_sh"
assert_contains "harvest runner runs /harvest-clips" "/harvest-clips" "$harvest_sh"
assert_contains "harvest runner chains /triage-clips" "/triage-clips" "$harvest_sh"
harvest_sh_plain=${harvest_sh//\\/}
assert_contains "harvest runner chains /ig-media-enrich default limit" "/ig-media-enrich --limit 10" "$harvest_sh_plain"
assert_contains "harvest runner passes --include-evidence to /ig-media-enrich" "/ig-media-enrich --limit 10 --include-evidence" "$harvest_sh_plain"
assert_contains "harvest runner names --include-evidence on the step sentence too" "step uses --limit 10 --include-evidence" "$harvest_sh_plain"
assert_contains "harvest runner fail-opens ig-media-enrich" "must not abort" "$harvest_sh_plain"
assert_contains "harvest runner fail-opens x-media-enrich" "it must not abort or fail the harvest+triage worker" "$harvest_sh_plain"
assert_contains "harvest runner holds the default nightly X media limit of 40" "/x-media-enrich --limit 40 --include-evidence" "$harvest_sh_plain"
assert_contains "harvest runner holds one bounded thread step" "x-thread-backfill.mjs --vault $VAULT --needs-thread --apply --limit 40 --budget-s 300" "$harvest_sh_plain"
assert_contains "harvest runner counts the enrichment queue" "enrich-queue-alert.sh" "$harvest_sh_plain"
assert_contains "harvest x-media-enrich call passes the 1500000 ms Bash tool timeout" "timeout parameter set to 1500000" "$harvest_sh_plain"
assert_contains "harvest x-media-enrich call takes no shell prefix" "with no timeout, env or other prefix" "$harvest_sh_plain"
assert_contains "harvest x-media-enrich says the fetch ends inside the tool timeout" "stops starting clips once its 1200 s run budget is spent" "$harvest_sh_plain"
assert_contains "harvest runner sets the fetch budget and a tool limit above it" "export X_MEDIA_BUDGET_S=1200 BASH_MAX_TIMEOUT_MS=1500000" "$harvest_sh"
assert_contains "harvest x-media-enrich prints one named done line with its counts" "X-MEDIA-ENRICH done: <E> enriched, <F> failed, <P> pending" "$harvest_sh_plain"
assert_contains "harvest x-media-enrich pending counts failed and partial retries too" "the sum of its partial and failed counts and its remaining and not started counts" "$harvest_sh_plain"
assert_contains "harvest x-media-enrich names an unfinished step" "X-MEDIA-ENRICH unfinished: <reason>" "$harvest_sh_plain"
assert_contains "harvest x-media-enrich still runs digest and re-scan after a tool timeout" "still run the digest and re-scan steps for the clips it wrote" "$harvest_sh_plain"
if command -v jq >/dev/null 2>&1; then
    x_hook="$SCRIPT_DIR/../hooks/cadence-approve-engines.sh"
    x_root=$(cd "$SCRIPT_DIR/../.." && pwd)
    x_vault=$(mktemp -d "$TMP_ROOT/x-vault.XXXXXX") || exit 1
    x_vault=$(cd "$x_vault" && pwd -P)
    x_cmd=${harvest_sh_plain#*"exactly this form: "}
    x_cmd=${x_cmd%% with no *}
    x_cmd=${x_cmd//<plugin>/$x_root/marketplace/plugins/obsidian-triage}
    x_cmd=${x_cmd//<vault>/$x_vault}
    x_decide() {
        printf '{"tool_name":"Bash","tool_input":{"command":%s},"cwd":%s}' "$(printf '%s' "$1" | jq -Rs .)" "$(printf '%s' "$x_vault" | jq -Rs .)" | bash "$x_hook" 2>/dev/null
    }
    assert_contains "cadence hook grants the exact x-media-fetch command the harvest prompt gives" '"permissionDecision":"allow"' "$(x_decide "$x_cmd")"
    assert_not_contains "cadence hook refuses the same command behind a timeout prefix" '"permissionDecision":"allow"' "$(x_decide "timeout -k 20 540 $x_cmd")"
else
    echo "  SKIP: cadence hook grant rows (jq absent)"
fi
assert_contains "harvest DONE: a remaining backlog still completes" "A backlog left for later runs is not unfinished work" "$harvest_sh_plain"
assert_contains "harvest DONE: backlog is reported, not withheld" "report the remaining counts and still print the marker" "$harvest_sh_plain"
assert_contains "harvest DONE: a real step failure withholds it" "Withhold the marker only when a step itself failed or aborted" "$harvest_sh_plain"
assert_contains "harvest runner bounded run"         "< /dev/null"    "$harvest_sh"
assert_contains "synth runner cds into vault" "cd $VAULT || {" "$synth_sh"
assert_contains "synth runner runs /synthesize-clips" "/synthesize-clips" "$synth_sh"
assert_contains "synth runner chains /archive-clips"  "/archive-clips"    "$synth_sh"
assert_contains "synth runner bounded run"            "< /dev/null"       "$synth_sh"
synth_sh_plain=${synth_sh//\\/}
assert_contains "synth DONE: archive-clips (stuck) clips are structural backlog" "archive-clips reports clips as (stuck)" "$synth_sh_plain"
assert_contains "synth DONE: stuck clips still print the marker" "report the stuck count and still print the marker" "$synth_sh_plain"
assert_contains "synth DONE: a real step failure withholds it" "Withhold the marker when a step itself failed or aborted" "$synth_sh_plain"
assert_contains "synth DONE: blocked, parked or early-bailed still withholds it" "or the worker was blocked, parked, or bailed early; do not withhold it only because stuck clips remain" "$synth_sh_plain"
assert_not_contains "synth DONE: no clause makes stuck clips withhold the marker" "stuck clips remain, do not print" "$synth_sh_plain"
# shellcheck disable=SC2016  # literal $log needles — the runner expands them at fire time
assert_contains "synth runner rotates the log" 'mv -f "$log" "$log.prev"' "$synth_sh"
assert_contains "synth runner stamps every fire" '[fired' "$synth_sh"
# shellcheck disable=SC2016
assert_contains "synth runner captures output to log" '>> "$log" 2>&1' "$synth_sh"
assert_contains "health runner runs vault-lint" "obsidian-triage:vault-lint" "$health_sh"
assert_contains "health runner bounded run"           "< /dev/null"      "$health_sh"
for what in harvest synth health; do
    body=$(eval "printf '%s' \"\$${what}_sh\"")
    body_plain=${body//\\/}
    assert_contains "$what runner requires foreground execution" "Run every command in the foreground. Never background a command or wait for a notification." "$body_plain"
    assert_contains "$what runner carries the fail-closed bare marker instruction" "Only if this cadence worker genuinely completed all of its work, print exactly PIPELINE-WORKER-DONE as the final line of your output, on its own line with no prefix, suffix, or punctuation." "$body_plain"
done
for what in harvest synth health; do
    body=$(eval "printf '%s' \"\$${what}_sh\"")
    assert_contains "$what runner classifies against the completion marker" '"" PIPELINE-WORKER-DONE 2>/dev/null' "$body"
    # shellcheck disable=SC2016  # emitted runner text, asserted literally
    assert_contains "$what runner fails closed when the classifier is silent" 'if [ "$_flow_outcome" = "" ]; then if [ "$_rc" = 0 ]; then _flow_outcome=parked; else _flow_outcome=error; fi; fi' "$body"
    assert_not_contains "$what runner has no complete-by-default fallback" '_flow_outcome=complete' "$body"
    # shellcheck disable=SC2016  # the runner's own $_flow_outcome/$_rc, asserted as literal emitted text
    assert_contains "$what runner raises a no-op worker (rc 0, not complete) to exit 3" 'if [ "$_rc" = 0 ] && [ "$_flow_outcome" != complete ]; then exit 3; fi' "$body"
done
# shellcheck disable=SC2016  # literal $_attempt/$_rc needles — the runner expands them at fire time
for what in harvest synth health; do
    body=$(eval "printf '%s' \"\$${what}_sh\"")
    assert_contains "$what runner wraps claude in the retry loop" "while :; do" "$body"
    assert_contains "$what runner stamps a per-attempt marker" "cadence-attempt \$_attempt/3" "$body"
    assert_contains "$what runner gates the retry on the transient signature" "--is-transient" "$body"
    assert_contains "$what runner bounds the attempts at 3" '[ "$_attempt" -ge 3 ] && break' "$body"
    assert_contains "$what runner backs off 60s then 180s" '_delay=60; [ "$_attempt" -ge 2 ] && _delay=180' "$body"
    assert_contains "$what runner tags each ledger end row with its attempt" 'attempt=$_attempt/3' "$body"
done
for what in harvest synth health; do
    body=$(eval "printf '%s' \"\$${what}_sh\"")
    if printf '%s\n' "$body" | grep -E "$HEADLESS_RE" >/dev/null 2>&1; then
        fail "$what runner is headless-shaped" "$body"
    else
        pass "$what runner has no headless claude flags"
    fi
done

echo "TEST: runner_path_snapshot prepends node_dir only when missing"
RPS_SRC="$(sed -n '/^runner_path_snapshot()/,/^}/p' "$SCRIPT")"
run_rps() { bash -c "$RPS_SRC"$'\n'"runner_path_snapshot \"\$1\" \"\$2\"" _ "$1" "$2"; }

rps_missing=$(run_rps "/usr/bin:/bin" "/opt/nvm/node/bin")
assert_contains "runner_path_snapshot prepends a node_dir absent from the snapshot" "/opt/nvm/node/bin" "$rps_missing"
case "$rps_missing" in
    "/opt/nvm/node/bin:"*) pass "runner_path_snapshot puts the missing node_dir FIRST" ;;
    *) fail "runner_path_snapshot did not prepend the missing node_dir first" "$rps_missing" ;;
esac

rps_present=$(run_rps "/opt/nvm/node/bin:/usr/bin:/bin" "/opt/nvm/node/bin")
occurrences=$(printf '%s' "$rps_present" | grep -o "/opt/nvm/node/bin" | wc -l | tr -d ' ')
if [ "$occurrences" = "1" ]; then
    pass "runner_path_snapshot does not duplicate a node_dir already on the snapshot"
else
    fail "runner_path_snapshot duplicated a node_dir already on the snapshot" "$rps_present"
fi

rps_no_node=$(run_rps "/usr/bin:/bin" "")
assert_contains "runner_path_snapshot with no node_dir echoes the snapshot as-is" "/usr/bin:/bin" "$rps_no_node"

echo "TEST: arm writes nothing of the calling session into the runners"
sess_root="$TMP_ROOT/tmproot"
mkdir -p "$sess_root/session.caller" "$TMP_ROOT/.claude/rm-guard/abc"
out=$(env HIMMEL_TMP_ROOT="$sess_root" TMPDIR="$sess_root/session.caller" PATH="$TMP_ROOT/.claude/rm-guard/abc:$PATH" \
    OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" PIPELINE_BAT_DIR="$CRON_DIR" \
    bash "$SCRIPT" arm --vault "$VAULT" --force --dry-run 2>&1)
assert_contains "the runners still get a session folder of their own" "TMPDIR=$sess_root/session." "$out"
assert_not_contains "the caller's temp folder is not written into a runner" "session.caller" "$out"
assert_not_contains "the caller's session PATH entry is not written into a runner" ".claude/rm-guard/" "$out"

echo "TEST: emitted runner PATH line resolves an arm-time-only ~/.local/bin stub under env -i (RED control)"
if command -v env >/dev/null 2>&1 && [ -x /bin/sh ]; then
    localbin_dir="$TMP_ROOT/c4f-localbin"
    mkdir -p "$localbin_dir"
    localbin_stub="$localbin_dir/gallery-dl-stub"
    printf '#!/bin/sh\nexit 0\n' > "$localbin_stub"
    chmod +x "$localbin_stub"
    fake_node_dir="$TMP_ROOT/c4f-fake-node-bin"
    mkdir -p "$fake_node_dir"

    arm_time_path="$localbin_dir:/usr/bin:/bin"
    q_new_path=$(run_rps "$arm_time_path" "$fake_node_dir")
    new_shape="$TMP_ROOT/c4f-new-shape.sh"
    {
        printf '#!/bin/sh\n'
        printf 'PATH=%s; export PATH\n' "$q_new_path"
        printf 'command -v gallery-dl-stub >/dev/null 2>&1\n'
    } > "$new_shape"
    chmod +x "$new_shape"

    q_old_node_dir=$(printf '%q' "$fake_node_dir")
    old_shape="$TMP_ROOT/c4f-old-shape.sh"
    {
        printf '#!/bin/sh\n'
        # shellcheck disable=SC2016  # literal $PATH — the OLD runner shape expands it at fire time, not here
        printf 'export PATH=%s:$PATH\n' "$q_old_node_dir"
        printf 'command -v gallery-dl-stub >/dev/null 2>&1\n'
    } > "$old_shape"
    chmod +x "$old_shape"

    if env -i PATH=/usr/bin:/bin /bin/sh "$new_shape" >/dev/null 2>&1; then
        pass "GREEN: new PATH-snapshot shape resolves the arm-time-only stub under env -i"
    else
        fail "GREEN: new PATH-snapshot shape failed to resolve the stub" "path=$arm_time_path node_dir=$fake_node_dir"
    fi
    if env -i PATH=/usr/bin:/bin /bin/sh "$old_shape" >/dev/null 2>&1; then
        fail "RED control: old node-dir-only prepend unexpectedly resolved the stub" "old_shape should never see $localbin_dir"
    else
        pass "RED control: old node-dir-only prepend fails to resolve the stub (the bug this ticket fixes)"
    fi
else
    pass "emitted runner PATH-snapshot env -i execution skipped (host lacks env -i / /bin/sh)"
fi

echo "TEST: cron runners carry the per-worker --model pin"
assert_contains "harvest runner pins --model stub-harvest-model and no effort" "--model stub-harvest-model --permission-mode" "$harvest_sh"
assert_contains "synth runner pins --model stub-synthesize-model and no effort" "--model stub-synthesize-model --permission-mode" "$synth_sh"
assert_contains "health runner pins --model stub-health-model and no effort" "--model stub-health-model --permission-mode" "$health_sh"

echo "TEST: each worker asks for its own kind, and only a real arm records the ask"
for _kind in pipeline-harvest pipeline-synthesize pipeline-health; do
    assert_contains "a real arm records the $_kind ask" "ask --kind $_kind --no-lanes --record" "$(cat "$ROUTE_ASK_LOG")"
done
: > "$ROUTE_ASK_LOG"
out=$(STUB_EFFORT=stub-effort run_cron arm --vault "$VAULT" --dry-run --force 2>&1)
assert_contains "the harvest runner carries the routed effort" "--model stub-harvest-model --effort stub-effort --permission-mode" "$out"
assert_contains "the synth runner carries the routed effort" "--model stub-synthesize-model --effort stub-effort --permission-mode" "$out"
assert_contains "the health runner carries the routed effort" "--model stub-health-model --effort stub-effort --permission-mode" "$out"
assert_contains "a dry run asks" "ask --kind pipeline-health --no-lanes" "$(cat "$ROUTE_ASK_LOG")"
assert_not_contains "a dry run records no ask" "--record" "$(cat "$ROUTE_ASK_LOG")"
out=$(STUB_EFFORT='two words' run_cron arm --vault "$VAULT" --dry-run --force 2>&1)
assert_contains "effort stays one argument in the generated runner" '--effort two\ words --permission-mode' "$out"

echo "TEST: the real rows give the models the workers used before the rows, and no effort"
alias_id() { node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).alias[process.argv[2]])' "$SCRIPT_DIR/../lanes/routing-table.json" "$1"; }
out=$(PIPELINE_ROUTE_MJS="$SCRIPT_DIR/../lanes/route.mjs" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$TMP_ROOT/no-lane-policy.json" run_cron arm --vault "$VAULT" --dry-run --force 2>&1)
assert_rc "harvest and synthesize run on Sonnet" 2 "$(grep -cF -- "--model $(alias_id sonnet) --permission-mode" <<< "$out" || true)"
assert_rc "health runs on Haiku" 1 "$(grep -cF -- "--model $(alias_id haiku) --permission-mode" <<< "$out" || true)"

echo "TEST: a failing router arms nothing and falls back to no model"
NR_DIR="$TMP_ROOT/noroute-runners"
rc=0; out=$(env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" PIPELINE_BAT_DIR="$NR_DIR" PIPELINE_ROUTE_MJS="$TMP_ROOT/route-fail.mjs" bash "$SCRIPT" arm --vault "$VAULT" 2>&1) || rc=$?
assert_rc "arm with a failing router exits 1" 1 "$rc"
assert_contains "the refusal names route.mjs" "route.mjs gave no model" "$out"
assert_not_contains "no runner is written for a failed route" "--model" "$(cat "$NR_DIR"/* 2>/dev/null)"
rc=0; out=$(env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" PIPELINE_BAT_DIR="$NR_DIR" PIPELINE_ROUTE_MJS="$TMP_ROOT/route-fail.mjs" bash "$SCRIPT" arm --vault "$VAULT" --harvest-model sonnet --synth-model sonnet --health-model haiku --dry-run --force 2>&1) || rc=$?
assert_rc "explicit operator model flags need no router" 0 "$rc"

echo "TEST: cron runners omit the print-only bg-wait ceiling override"
assert_not_contains "harvest runner omits bg-wait ceiling override" "CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS" "$harvest_sh"
assert_not_contains "synth runner omits bg-wait ceiling override"   "CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS" "$synth_sh"
assert_not_contains "health runner omits bg-wait ceiling override"  "CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS" "$health_sh"

echo "TEST: cron claude runners preflight the bank, attribute the worker, pin the mode"
for _worker in harvest:pipeline-harvest synth:pipeline-synthesize health:pipeline-health; do
    _name=${_worker%%:*}; _flow=${_worker#*:}
    _body=$(eval "printf '%s' \"\$${_name}_sh\"")
    assert_contains "$_name runner calls bank-preflight" "usage-preflight.sh" "$_body"
    assert_contains "$_name runner sets CADENCE_USAGE_WORKER=$_flow" "CADENCE_USAGE_WORKER=$_flow" "$_body"
    assert_contains "$_name runner refuses on SKIPPED-BANK" "SKIPPED-BANK" "$_body"
    assert_contains "$_name runner pins --permission-mode" "--permission-mode" "$_body"
    assert_not_contains "$_name runner never bypasses permissions" "bypassPermissions" "$_body"
done
assert_contains "synth runner runs the input gate" "synth-input-check.sh" "$synth_sh"
assert_contains "synth runner skips on NONE" "NONE" "$synth_sh"
assert_contains "synth runner logs the skip marker" "PIPELINE-WORKER-SKIPPED" "$synth_sh"
assert_contains "synth runner stamps a completed worker" "--stamp" "$synth_sh"
assert_not_contains "harvest runner is not input-gated" "synth-input-check.sh" "$harvest_sh"
assert_not_contains "health runner is not input-gated" "synth-input-check.sh" "$health_sh"

echo "TEST: cron runners inject --settings + fragment wires auto-approve hook"
assert_contains "harvest runner injects --settings" "--settings" "$harvest_sh"
assert_contains "synth runner injects --settings"   "--settings" "$synth_sh"
assert_contains "health runner injects --settings"  "--settings" "$health_sh"
assert_contains "harvest runner --settings targets the fragment" "cadence-settings.json" "$harvest_sh"
frag="$CRON_DIR/cadence-settings.json"
if [ -f "$frag" ]; then
    pass "settings fragment written to the runner dir"
else
    fail "settings fragment missing at $frag"
fi
frag_body=$(cat "$frag" 2>/dev/null || echo MISSING)
if command -v jq >/dev/null 2>&1; then
    if printf '%s' "$frag_body" | jq -e '.hooks.PreToolUse[0].matcher == "Bash"' >/dev/null 2>&1; then
        pass "fragment is valid JSON wiring a PreToolUse Bash hook"
    else
        fail "fragment JSON does not wire a PreToolUse Bash hook" "$frag_body"
    fi
    hookcmd=$(printf '%s' "$frag_body" | jq -r '.hooks.PreToolUse[0].hooks[-1].command' 2>/dev/null || echo "")
    hookorder=$(printf '%s' "$frag_body" | jq -r '[.hooks.PreToolUse[0].hooks[].command | gsub("\"";"") | sub("^.*/"; "")] | join(",")' 2>/dev/null || echo "")
    if [ "$hookorder" = "cadence-deny-background.sh,cadence-approve-engines.sh,auto-approve-safe-bash.sh" ]; then
        pass "fragment wires deny-background, then approve-engines, then auto-approve"
    else
        fail "fragment PreToolUse hook order is wrong" "$hookorder"
    fi
    pwshorder=$(printf '%s' "$frag_body" | jq -r '[.hooks.PreToolUse[] | select(.matcher == "PowerShell") | .hooks[].command | gsub("\"";"") | sub("^.*/"; "")] | join(",")' 2>/dev/null || echo "")
    if [ "$pwshorder" = "cadence-deny-powershell.sh" ]; then
        pass "fragment wires a PowerShell matcher denying the PowerShell tool"
    else
        fail "fragment PowerShell matcher block is wrong" "$pwshorder"
    fi
else
    hookcmd="$frag_body"
fi
assert_contains "fragment command references auto-approve-safe-bash" "auto-approve-safe-bash.sh" "$hookcmd"
case "$frag_body" in
    *'"command": "bash '*) fail "fragment emits a bare 'bash ' interpreter token" "$frag_body" ;;
    *)                     pass "fragment emits no bare 'bash ' interpreter token" ;;
esac
case "$frag_body" in
    *[Ss]ystem32*) fail "fragment resolved the interpreter to the System32 WSL stub" "$frag_body" ;;
    *)             pass "fragment interpreter is not the System32 WSL stub" ;;
esac
hookpath=$(printf '%s' "$hookcmd" | sed -n 's/^"[^"]*" "\(.*\)"$/\1/p')
case "$hookpath" in
    /*|?:/*) pass "fragment references the hook by absolute path" ;;
    *)       fail "fragment hook path is not absolute" "$hookpath" ;;
esac
hookpath_check="$hookpath"
if [ -f "$hookpath_check" ]; then
    pass "fragment hook path resolves to a real file"
else
    fail "fragment hook path does not resolve to a file" "$hookpath_check"
fi

if command -v jq >/dev/null 2>&1; then
    if printf '%s' "$frag_body" | jq -e '.enabledPlugins["obsidian-triage@himmel"] == true' >/dev/null 2>&1; then
        pass "fragment force-enables obsidian-triage@himmel"
    else
        fail "fragment does not force-enable obsidian-triage@himmel" "$frag_body"
    fi
else
    assert_contains "fragment force-enables obsidian-triage" "obsidian-triage@himmel" "$frag_body"
fi

for _allow in \
    'Skill(obsidian-triage:harvest-clips)' 'Skill(obsidian-triage:triage-clips)' \
    'Skill(obsidian-triage:ig-media-enrich)' 'Skill(obsidian-triage:x-media-enrich)' \
    'Skill(obsidian-triage:synthesize-clips)' 'Skill(obsidian-triage:archive-clips)' \
    'Skill(obsidian-triage:vault-lint)' \
    'Read(~/.claude/plugins/cache/himmel/obsidian-triage/*/commands/*.md)'
do
    if command -v jq >/dev/null 2>&1; then
        if printf '%s' "$frag_body" | jq -e --arg a "$_allow" '.permissions.allow | index($a)' >/dev/null 2>&1; then
            pass "fragment allows $_allow"
        else
            fail "fragment does not allow $_allow" "$frag_body"
        fi
    else
        assert_contains "fragment allows $_allow" "\"$_allow\"" "$frag_body"
    fi
done

SB_CRON="$TMP_ROOT/hook-sb-cron"
SB_CRON_SCRIPT="$(build_hook_sandbox "$SB_CRON")"
SB_CRON_HOOKS="$(cd "$SB_CRON/scripts/hooks" && pwd)"
sb_cron() {
    env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" \
        PIPELINE_BAT_DIR="$CRON_DIR" bash "$SB_CRON_SCRIPT" "$@"
}

echo "TEST: cron arm warns when the deny-background hook is unreadable"
mv "$SB_CRON_HOOKS/cadence-deny-background.sh" "$SB_CRON_HOOKS/cadence-deny-background.sh.hidden"
out=$(sb_cron arm --vault "$VAULT" --force --dry-run 2>&1)
assert_contains "cron arm warns on unreadable deny-background hook" "deny-background hook not readable at $SB_CRON_HOOKS/cadence-deny-background.sh" "$out"
mv "$SB_CRON_HOOKS/cadence-deny-background.sh.hidden" "$SB_CRON_HOOKS/cadence-deny-background.sh"

echo "TEST: cron arm warns when the approve-engines hook is unreadable"
mv "$SB_CRON_HOOKS/cadence-approve-engines.sh" "$SB_CRON_HOOKS/cadence-approve-engines.sh.hidden"
out=$(sb_cron arm --vault "$VAULT" --force --dry-run 2>&1)
assert_contains "cron arm warns on unreadable approve-engines hook" "approve-engines hook not readable at $SB_CRON_HOOKS/cadence-approve-engines.sh" "$out"
mv "$SB_CRON_HOOKS/cadence-approve-engines.sh.hidden" "$SB_CRON_HOOKS/cadence-approve-engines.sh"

echo "TEST: cron arm stays silent when both cadence hooks are readable"
out=$(sb_cron arm --vault "$VAULT" --force --dry-run 2>&1)
assert_not_contains "cron arm silent on deny-background hook when present" "deny-background hook not readable" "$out"
assert_not_contains "cron arm silent on approve-engines hook when present" "approve-engines hook not readable" "$out"

echo "TEST: cron status reflects armed entries"
out=$(run_cron status)
assert_contains "cron fetch-health armed" "ARMED      HIMMEL-Pipeline-FetchHealth" "$out"
assert_contains "cron fetch-health status is no-LLM" "clip-source fetch probes [no LLM]" "$out"
assert_contains "cron harvest armed"    "ARMED      HIMMEL-Pipeline-Harvest"    "$out"
assert_contains "cron synthesize armed" "ARMED      HIMMEL-Pipeline-Synthesize" "$out"
assert_contains "cron health armed"     "ARMED      HIMMEL-Pipeline-Health"     "$out"
assert_contains "cron status daily row mentions ig-media-enrich" "/ig-media-enrich" "$out"
assert_contains "cron status surfaces run log state" "run log" "$out"
harvest_line=$(printf '%s\n' "$out" | grep 'HIMMEL-Pipeline-Harvest')
synth_line=$(printf '%s\n' "$out"   | grep 'HIMMEL-Pipeline-Synthesize')
health_line=$(printf '%s\n' "$out"  | grep 'HIMMEL-Pipeline-Health')
assert_contains "cron harvest status line armed"      "ARMED"           "$harvest_line"
assert_contains "cron harvest status shows model pin" "[model: stub-harvest-model]" "$harvest_line"
assert_contains "cron synth status shows model pin"   "[model: stub-synthesize-model]" "$synth_line"
assert_contains "cron health status shows model pin"  "[model: stub-health-model]"  "$health_line"

echo "TEST: status_log shows 'rotated' when .log absent but .log.prev present"
printf 'prev run output\n' > "$CRON_DIR/pipeline-synthesize.log.prev"
rm -f "$CRON_DIR/pipeline-synthesize.log"
out=$(run_cron status)
assert_contains "cron rotated-log message says rotated" "rotated" "$out"
if grepq "$(printf '%s\n' "$out" | grep -F "pipeline-synthesize.log ")" -F "absent — task has not fired yet"; then
    fail "cron synth rotated-log must not say 'absent'" "$(printf '%s\n' "$out" | grep -F 'pipeline-synthesize.log ')"
else
    pass "cron synth rotated-log does not say 'absent'"
fi
rm -f "$CRON_DIR/pipeline-synthesize.log.prev"

echo "TEST: cron armed task with runner file deleted shows [runner missing]"
cp "$CRON_DIR/pipeline-synthesize.sh" "$CRON_DIR/pipeline-synthesize.sh.bak"
rm -f "$CRON_DIR/pipeline-synthesize.sh"
rc=0; out=$(run_cron status) || rc=$?
assert_rc "cron runner-missing status does not error" 0 "$rc"
synth_line=$(printf '%s\n' "$out" | grep 'HIMMEL-Pipeline-Synthesize')
assert_contains "cron synth runner-missing shows [runner missing]" "[runner missing]" "$synth_line"
assert_not_contains "cron synth runner-missing has no [model:] suffix" "[model:" "$synth_line"
harvest_line=$(printf '%s\n' "$out" | grep 'HIMMEL-Pipeline-Harvest')
assert_contains "cron harvest still pinned while synth runner missing" "[model: stub-harvest-model]" "$harvest_line"
mv "$CRON_DIR/pipeline-synthesize.sh.bak" "$CRON_DIR/pipeline-synthesize.sh"

echo "TEST: cron re-arm without --force blocked (rc 3)"
rc=0; out=$(run_cron arm --vault "$VAULT" 2>&1) || rc=$?
assert_rc "cron dedup block rc 3" 3 "$rc"
assert_contains "cron dedup message names existing entries" "HIMMEL-Pipeline-Synthesize" "$out"
if [ "$(grep -c 'HIMMEL-Pipeline-' "$CSTATE/crontab")" -eq 4 ]; then
    pass "no duplicate entries after blocked re-arm"
else
    fail "entry count changed on blocked re-arm" "$(cat "$CSTATE/crontab")"
fi

echo "TEST: cron re-arm --force applies flag overrides"
out=$(run_cron arm --vault "$VAULT" --force \
    --fetch-health-time 00:45 --harvest-time 01:15 --ig-limit 25 --synth-time 02:30 --health-time 05:00 --harvest-model opus 2>&1)
tab=$(cat "$CSTATE/crontab" 2>/dev/null || echo MISSING)
harvest_sh=$(cat "$CRON_DIR/pipeline-harvest.sh" 2>/dev/null || echo MISSING)
assert_contains "cron daily fetch-health override"             "45 00 * * *" "$tab"
assert_contains "cron daily harvest override"                  "15 01 * * *" "$tab"
assert_contains "cron --ig-limit override reaches harvest runner" "/ig-media-enrich --limit 25" "${harvest_sh//\\/}"
assert_contains "cron --harvest-model override reaches runner" "--model opus" "${harvest_sh//\\/}"
assert_contains "cron daily synth override (time only, daily)" "30 02 * * *" "$tab"
assert_contains "cron health override (time only, still weekly)" "00 05 * * 0" "$tab"
assert_contains "unrelated entry survives --force re-arm" "keep-me" "$tab"
if [ "$(grep -c 'HIMMEL-Pipeline-' "$CSTATE/crontab")" -eq 4 ]; then
    pass "still exactly four entries after --force re-arm"
else
    fail "duplicate entries after --force re-arm" "$(cat "$CSTATE/crontab")"
fi

out=$(run_cron arm --vault "$VAULT" --force --ig-limit 0 --harvest-model opus 2>&1)
harvest_sh=$(cat "$CRON_DIR/pipeline-harvest.sh" 2>/dev/null || echo MISSING)
assert_contains "cron --ig-limit 0 reaches harvest runner" "/ig-media-enrich --limit 0" "${harvest_sh//\\/}"

out=$(run_cron arm --vault "$VAULT" --force --x-media-limit 16 --harvest-model opus 2>&1)
harvest_sh=$(cat "$CRON_DIR/pipeline-harvest.sh" 2>/dev/null || echo MISSING)
assert_contains "cron --x-media-limit reaches the harvest runner" "/x-media-enrich --limit 16 --include-evidence" "${harvest_sh//\\/}"

echo "TEST: cron dry-run disarm prints DRY tail, touches nothing"
out=$(run_cron disarm --dry-run)
assert_contains "cron dry disarm lists removals" "would remove crontab entry" "$out"
assert_contains "cron dry disarm closing summary" "no changes made" "$out"
if [ "$(grep -c 'HIMMEL-Pipeline-' "$CSTATE/crontab")" -eq 4 ]; then
    pass "dry-run disarm removed no entries"
else
    fail "dry-run disarm changed crontab state" "$(cat "$CSTATE/crontab")"
fi
if [ -f "$CRON_DIR/pipeline-fetch-health.sh" ] && [ -f "$CRON_DIR/pipeline-harvest.sh" ] && [ -f "$CRON_DIR/pipeline-synthesize.sh" ] && [ -f "$CRON_DIR/pipeline-health.sh" ]; then
    pass "dry-run disarm kept the runner .sh files"
else
    fail "dry-run disarm deleted runner .sh files"
fi

echo "TEST: cron disarm removes entries + runners, keeps unrelated lines"
out=$(run_cron disarm)
assert_contains "cron disarm reports" "cadence disarmed" "$out"
tab=$(cat "$CSTATE/crontab" 2>/dev/null || echo MISSING)
assert_not_contains "cadence entries removed" "HIMMEL-Pipeline-" "$tab"
assert_contains "unrelated entry survives disarm" "keep-me" "$tab"
if [ ! -f "$CRON_DIR/pipeline-fetch-health.sh" ] && [ ! -f "$CRON_DIR/pipeline-harvest.sh" ] && [ ! -f "$CRON_DIR/pipeline-synthesize.sh" ] && [ ! -f "$CRON_DIR/pipeline-health.sh" ]; then
    pass "runner .sh files removed"
else
    fail "runner .sh files left after disarm"
fi
if [ ! -f "$CRON_DIR/cadence-settings.json" ]; then
    pass "settings fragment removed on disarm"
else
    fail "settings fragment left after disarm"
fi
rc=0; out=$(run_cron disarm) || rc=$?
assert_rc "cron second disarm rc 0" 0 "$rc"
assert_contains "cron second disarm is a no-op" "no-op" "$out"

echo "TEST: cron arm/status/disarm with failing crontab -l exit 2"
touch "$CSTATE/fail-list"
rc=0; out=$(run_cron arm --vault "$VAULT" 2>&1) || rc=$?
assert_rc "cron fail-closed arm rc 2" 2 "$rc"
assert_contains "cron arm failure surfaces stderr" "must be privileged" "$out"
assert_contains "fail-closed message carries the empty-crontab remediation hint" "crontab - </dev/null" "$out"
rc=0; out=$(run_cron status 2>&1) || rc=$?
assert_rc "cron fail-closed status rc 2" 2 "$rc"
rm -f "$CSTATE/fail-list"
out=$(run_cron arm --vault "$VAULT")
touch "$CSTATE/fail-list"
rc=0; out=$(run_cron disarm 2>&1) || rc=$?
assert_rc "cron fail-closed disarm rc 2" 2 "$rc"
assert_not_contains "no false no-op on failing crontab -l" "no-op" "$out"
if [ -f "$CRON_DIR/pipeline-fetch-health.sh" ] && [ -f "$CRON_DIR/pipeline-harvest.sh" ] && [ -f "$CRON_DIR/pipeline-synthesize.sh" ] && [ -f "$CRON_DIR/pipeline-health.sh" ]; then
    pass "runner .sh files NOT deleted on crontab -l failure"
else
    fail "runner .sh files deleted despite crontab -l failure"
fi
rm -f "$CSTATE/fail-list"
run_cron disarm >/dev/null

echo "TEST: cron disarm with crashed crontab -l (rc=255, empty stderr) exits 2"
out=$(run_cron arm --vault "$VAULT")
touch "$CSTATE/fail-list-255"
rc=0; out=$(run_cron disarm 2>&1) || rc=$?
assert_rc "cron crashed-list disarm rc 2" 2 "$rc"
assert_not_contains "no false no-op on crashed crontab -l" "no-op" "$out"
if [ -f "$CRON_DIR/pipeline-fetch-health.sh" ] && [ -f "$CRON_DIR/pipeline-harvest.sh" ] && [ -f "$CRON_DIR/pipeline-synthesize.sh" ] && [ -f "$CRON_DIR/pipeline-health.sh" ]; then
    pass "runner .sh files NOT deleted on crashed crontab -l"
else
    fail "runner .sh files deleted despite crashed crontab -l"
fi
rm -f "$CSTATE/fail-list-255"
run_cron disarm >/dev/null

echo "TEST: cron arm with failing crontab install exits 4"
touch "$CSTATE/fail-write"
rc=0; out=$(run_cron arm --vault "$VAULT" 2>&1) || rc=$?
assert_rc "cron install failure rc 4" 4 "$rc"
assert_contains "cron install failure surfaces stderr" "error writing new crontab" "$out"
if ! grep -q 'HIMMEL-Pipeline-' "$CSTATE/crontab" 2>/dev/null; then
    pass "no cadence entries installed on write failure"
else
    fail "cadence entries installed despite write failure" "$(cat "$CSTATE/crontab")"
fi
if [ ! -f "$CRON_DIR/pipeline-fetch-health.sh" ] && [ ! -f "$CRON_DIR/pipeline-harvest.sh" ] && [ ! -f "$CRON_DIR/pipeline-synthesize.sh" ] && [ ! -f "$CRON_DIR/pipeline-health.sh" ]; then
    pass "no runner promoted to its final path on write failure"
else
    fail "runner files left despite write failure" "$(ls "$CRON_DIR" 2>/dev/null || true)"
fi
if ! compgen -G "$CRON_DIR/*.tmp.*" >/dev/null; then
    pass "no staged .tmp runner litter on write failure"
else
    fail "staged .tmp runner litter left" "$(ls "$CRON_DIR")"
fi
if [ ! -f "$CRON_DIR/cadence-settings.json" ]; then
    pass "no orphan settings fragment on write failure"
else
    fail "settings fragment orphaned on failed arm" "$(ls "$CRON_DIR")"
fi
rm -f "$CSTATE/fail-write"
run_cron disarm >/dev/null

echo "TEST: cron --force re-arm with failing install keeps old runners + entries"
out=$(run_cron arm --vault "$VAULT")
VAULT2="$TMP_ROOT/vault2"
mkdir -p "$VAULT2"
touch "$CSTATE/fail-write"
rc=0; out=$(run_cron arm --vault "$VAULT2" --force 2>&1) || rc=$?
assert_rc "cron force re-arm install failure rc 4" 4 "$rc"
synth_sh=$(cat "$CRON_DIR/pipeline-synthesize.sh" 2>/dev/null || echo MISSING)
assert_contains "old runner still points at the old vault" "cd $VAULT || {" "$synth_sh"
assert_not_contains "no new-config runner promoted" "vault2" "$synth_sh"
if ! compgen -G "$CRON_DIR/*.tmp.*" >/dev/null; then
    pass "no staged .tmp runner litter after failed --force re-arm"
else
    fail "staged .tmp runner litter left" "$(ls "$CRON_DIR")"
fi
if [ "$(grep -c 'HIMMEL-Pipeline-' "$CSTATE/crontab")" -eq 4 ]; then
    pass "old entries still armed after failed --force re-arm"
else
    fail "entry count changed on failed --force re-arm" "$(cat "$CSTATE/crontab")"
fi
rm -f "$CSTATE/fail-write"
run_cron disarm >/dev/null

echo "TEST: cron disarm with failing crontab install exits 4, keeps entries + runners"
out=$(run_cron arm --vault "$VAULT")
touch "$CSTATE/fail-write"
rc=0; out=$(run_cron disarm 2>&1) || rc=$?
assert_rc "cron disarm install failure rc 4" 4 "$rc"
assert_contains "disarm install failure surfaces stderr" "error writing new crontab" "$out"
if [ "$(grep -c 'HIMMEL-Pipeline-' "$CSTATE/crontab")" -eq 4 ]; then
    pass "entries still in crontab after failed disarm install"
else
    fail "entries lost despite failed disarm install" "$(cat "$CSTATE/crontab")"
fi
if [ -f "$CRON_DIR/pipeline-fetch-health.sh" ] && [ -f "$CRON_DIR/pipeline-harvest.sh" ] && [ -f "$CRON_DIR/pipeline-synthesize.sh" ] && [ -f "$CRON_DIR/pipeline-health.sh" ]; then
    pass "runner .sh files NOT deleted on failed disarm install"
else
    fail "runner .sh files deleted despite failed disarm install"
fi
rm -f "$CSTATE/fail-write"
run_cron disarm >/dev/null

echo "TEST: cron entries + runner escape hostile vault/runner paths"
EVIL_VAULT="$TMP_ROOT/va&ult \$X y"
EVIL_DIR="$TMP_ROOT/cr%on rnr"
mkdir -p "$EVIL_VAULT"
out=$(env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" \
    PIPELINE_BAT_DIR="$EVIL_DIR" bash "$SCRIPT" arm --vault "$EVIL_VAULT")
synth_sh=$(cat "$EVIL_DIR/pipeline-synthesize.sh" 2>/dev/null || echo MISSING)
assert_contains "ampersand %q-escaped in runner" 'va\&ult' "$synth_sh"
# shellcheck disable=SC2016  # literal \$X needle — asserting the %q escape itself
assert_contains "dollar %q-escaped in runner" '\$X' "$synth_sh"
assert_not_contains "raw &ult survives unescaped" 'va&ult ' "$synth_sh"
tab=$(cat "$CSTATE/crontab" 2>/dev/null || echo MISSING)
assert_contains "percent cron-escaped in entry (\\%)" 'cr\%on' "$tab"
assert_contains "space %q-escaped in entry" 'cr\%on\ rnr' "$tab"
env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" \
    PIPELINE_BAT_DIR="$EVIL_DIR" bash "$SCRIPT" disarm >/dev/null

echo "TEST: arm with control char in runner dir is rejected (rc 2)"
CTRL_DIR="$TMP_ROOT/cron-ctrl-$(printf 'a\tb')"
mkdir -p "$CTRL_DIR"
rc=0; out=$(env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" \
    PIPELINE_BAT_DIR="$CTRL_DIR" bash "$SCRIPT" arm --vault "$VAULT" 2>&1) || rc=$?
assert_rc "cron_escape rejects control char in runner path (rc 2)" 2 "$rc"
assert_contains "cron_escape error mentions control characters" "control characters" "$out"

echo "TEST: armed runner .sh executes end-to-end (recording claude stub)"
FIRE_VAULT="$TMP_ROOT/fire va&ult \$Z dir"
FIRE_DIR="$TMP_ROOT/fire rnr"
mkdir -p "$FIRE_VAULT"
seed_triaged_clip() {
    mkdir -p "$1/Clippings"
    printf -- '---
triaged_at: 2026-08-23
processed: true
---
fixture
' > "$1/Clippings/fixture.md"
    touch -t 209901010000 "$1/Clippings/fixture.md" || {
        fail "seed_triaged_clip: touch -t failed for $1/Clippings/fixture.md — the fire tests need a fixture newer than the runner's completion stamp"
        return 1
    }
}
seed_triaged_clip "$FIRE_VAULT"
REC="$TMP_ROOT/claude-record"
mkdir -p "$TMP_ROOT/bin-rec"
cat >"$TMP_ROOT/bin-rec/claude" <<STUB
#!/usr/bin/env bash
REC="$REC"
STUB
cat >>"$TMP_ROOT/bin-rec/claude" <<'STUB'
{
    echo "argc=$#"
    for a in "$@"; do printf 'arg=%s\n' "$a"; done
    printf 'cwd=%s\n' "$(pwd)"
    printf 'timeout=%s\n' "${BASH_DEFAULT_TIMEOUT_MS:-unset}"
    printf 'background-off=%s\n' "${CLAUDE_CODE_DISABLE_BACKGROUND_TASKS:-unset}"
} > "$REC"
echo "claude-stub-ran"
# A completed worker ends with the bare marker; the blocked-worker
# twin below omits it and must surface as exit 3.
echo "PIPELINE-WORKER-DONE"
STUB
chmod +x "$TMP_ROOT/bin-rec/claude"
cat >"$TMP_ROOT/bin-rec/python3" <<'STUB'
#!/usr/bin/env bash
echo "fetch-health-stub-ran"
exit "${FETCH_HEALTH_STUB_RC:-0}"
STUB
chmod +x "$TMP_ROOT/bin-rec/python3"
BIN_REC_POSIX="$TMP_ROOT/bin-rec"
unset BASH_DEFAULT_TIMEOUT_MS CLAUDE_CODE_DISABLE_BACKGROUND_TASKS
env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" \
    PIPELINE_BAT_DIR="$FIRE_DIR" PATH="$BIN_REC_POSIX:$PATH" \
    bash "$SCRIPT" arm --vault "$FIRE_VAULT" >/dev/null
if ! grep -q "bin-rec" "$FIRE_DIR/pipeline-synthesize.sh"; then
    fail "runner must reference the claude STUB (refusing to execute real claude)" \
        "baked: $(grep -m1 'claude' "$FIRE_DIR/pipeline-synthesize.sh")"
    rc=99
else
    rc=0; sh "$FIRE_DIR/pipeline-synthesize.sh" || rc=$?
fi
assert_rc "runner fires cleanly under plain sh" 0 "$rc"
log=$(cat "$FIRE_DIR/pipeline-synthesize.log" 2>/dev/null || echo MISSING)
assert_contains "fire log captures claude output" "claude-stub-ran" "$log"
assert_contains "fire log carries the [fired stamp" "[fired" "$log"
cat >"$TMP_ROOT/bin-rec/claude" <<'STUB'
#!/usr/bin/env bash
echo "claude-stub-ran"
echo "**Cadence worker blocked:** needs permission approval"
STUB
chmod +x "$TMP_ROOT/bin-rec/claude"
if grep -q "bin-rec" "$FIRE_DIR/pipeline-synthesize.sh"; then
    rc=0; sh "$FIRE_DIR/pipeline-synthesize.sh" || rc=$?
    assert_rc "runner raises a parked worker (rc 0, no marker) to exit 3" 3 "$rc"
    log=$(cat "$FIRE_DIR/pipeline-synthesize.log" 2>/dev/null || echo MISSING)
    assert_contains "parked fire log still captures claude output" "claude-stub-ran" "$log"
fi
cat >"$TMP_ROOT/bin-rec/claude" <<'STUB'
#!/usr/bin/env bash
echo "claude-stub-ran"
echo "PIPELINE-WORKER-DONE"
STUB
chmod +x "$TMP_ROOT/bin-rec/claude"
if grep -q "bin-rec" "$FIRE_DIR/pipeline-synthesize.sh"; then
    sed 's#flow-run-ledger\.sh#flow-run-ledger-MISSING.sh#g' "$FIRE_DIR/pipeline-synthesize.sh" > "$FIRE_DIR/pipeline-synthesize-noclassify.sh"
    rc=0; sh "$FIRE_DIR/pipeline-synthesize-noclassify.sh" || rc=$?
    assert_rc "runner with an unavailable classifier fails closed (exit 3, not complete)" 3 "$rc"
fi
recdata=$(cat "$REC" 2>/dev/null || echo MISSING)
assert_contains "claude invoked with --model + --permission-mode + --settings injection" "argc=7" "$recdata"
assert_contains "model flag passed to claude" "arg=--model" "$recdata"
assert_contains "model value (stub-synthesize-model) passed to claude" "arg=stub-synthesize-model" "$recdata"
assert_contains "settings flag passed to claude" "arg=--settings" "$recdata"
assert_contains "settings fragment path passed to claude" "cadence-settings.json" "$recdata"
assert_contains "chained prompt intact as a SINGLE argv" \
    "arg=Run /synthesize-clips to completion, then run /archive-clips." "$recdata"
expected_cwd=$(cd "$FIRE_VAULT" && pwd)
assert_contains "runner cd'd into the (hostile) vault" "cwd=$expected_cwd" "$recdata"
assert_contains "the fired runner hands claude the 10 minute Bash time limit" "timeout=600000" "$recdata"
assert_contains "the fired runner hands claude background tasks switched off" "background-off=1" "$recdata"
echo "RUN1-SENTINEL" >> "$FIRE_DIR/pipeline-synthesize.log"
sh "$FIRE_DIR/pipeline-synthesize.sh"
prev=$(cat "$FIRE_DIR/pipeline-synthesize.log.prev" 2>/dev/null || echo MISSING)
cur=$(cat "$FIRE_DIR/pipeline-synthesize.log" 2>/dev/null || echo MISSING)
assert_contains "second fire rotated first log to .log.prev" "RUN1-SENTINEL" "$prev"
assert_not_contains "fresh log after rotation" "RUN1-SENTINEL" "$cur"
assert_contains "fresh log captured the second fire" "claude-stub-ran" "$cur"
echo "TEST: armed fetch-health runner writes flow-run ledger start+end rows"
: > "$HIMMEL_FLOW_RUNS_LEDGER"
if ! grep -q "bin-rec" "$FIRE_DIR/pipeline-fetch-health.sh"; then
    fail "fetch-health runner must reference the python STUB (refusing to run the real probe)" \
        "baked: $(grep -m1 'python' "$FIRE_DIR/pipeline-fetch-health.sh")"
else
    rc=0; sh "$FIRE_DIR/pipeline-fetch-health.sh" || rc=$?
    assert_rc "fetch-health runner fires cleanly under plain sh" 0 "$rc"
    fh_ledger=$(cat "$HIMMEL_FLOW_RUNS_LEDGER" 2>/dev/null || echo MISSING)
    assert_contains "fire wrote a fetch-health START row" '"ev":"start","flow":"pipeline-fetch-health"' "$fh_ledger"
    assert_contains "fire wrote a fetch-health END row" '"ev":"end","flow":"pipeline-fetch-health"' "$fh_ledger"
    assert_contains "fetch-health start row carries the worker's task name" '"task_name":"HIMMEL-Pipeline-FetchHealth"' "$fh_ledger"
    assert_contains "a clean probe run closes as outcome=complete" '"outcome":"complete"' "$fh_ledger"
    : > "$HIMMEL_FLOW_RUNS_LEDGER"
    rc=0; FETCH_HEALTH_STUB_RC=3 sh "$FIRE_DIR/pipeline-fetch-health.sh" || rc=$?
    assert_rc "fetch-health runner propagates the probe's non-zero rc" 3 "$rc"
    fh_ledger=$(cat "$HIMMEL_FLOW_RUNS_LEDGER" 2>/dev/null || echo MISSING)
    assert_contains "a failing probe run closes as outcome=error" '"outcome":"error"' "$fh_ledger"
    assert_contains "the failing end row carries the true exit code" '"exit_code":3' "$fh_ledger"
fi

echo "TEST: failed cadence workers alert once, through seams"
reset_alerts() { rm -rf "$CADENCE_ALERT_DEDUPE_DIR"; : > "$CADENCE_ALERT_FILE"; : > "$ALERT_SENDS"; }
count_lines() { grep -c . "$1" 2>/dev/null || true; }
cat >"$TMP_ROOT/bin-rec/claude-parked" <<'STUB'
#!/usr/bin/env bash
echo "claude-stub-ran"
echo "Skill obsidian-triage:harvest-clips errored, nothing harvested"
STUB
cat >"$TMP_ROOT/bin-rec/claude-ok" <<'STUB'
#!/usr/bin/env bash
echo "claude-stub-ran"
echo "X-MEDIA-ENRICH done: 2 enriched, 1 failed, 7 pending"
echo "PIPELINE-WORKER-DONE"
STUB
cat >"$TMP_ROOT/bin-rec/claude-ok-nox" <<'STUB'
#!/usr/bin/env bash
echo "claude-stub-ran"
echo "X-MEDIA-ENRICH unfinished: hit the 600 s tool timeout"
echo "PIPELINE-WORKER-DONE"
STUB
chmod +x "$TMP_ROOT/bin-rec/claude-ok-nox"
cat >"$TMP_ROOT/bin-rec/claude-rc5" <<'STUB'
#!/usr/bin/env bash
echo "claude-stub-ran"
exit 5
STUB
chmod +x "$TMP_ROOT/bin-rec/claude-parked" "$TMP_ROOT/bin-rec/claude-ok" "$TMP_ROOT/bin-rec/claude-rc5"
use_claude() { cp "$TMP_ROOT/bin-rec/claude-$1" "$TMP_ROOT/bin-rec/claude"; }
for _worker in harvest synthesize health; do
    _runner="$FIRE_DIR/pipeline-$_worker.sh"
    grep -q "bin-rec" "$_runner" || { fail "$_worker runner must reference the claude STUB"; continue; }
    reset_alerts
    use_claude parked
    rc=0; sh "$_runner" || rc=$?
    assert_rc "$_worker: a zero-rc worker without the marker exits non-zero" 3 "$rc"
    assert_contains "$_worker: log names the no-op" "[PIPELINE-WORKER-FAILED no-completion-marker]" "$(cat "$FIRE_DIR/pipeline-$_worker.log")"
    assert_rc "$_worker: exactly one alert line" 1 "$(count_lines "$CADENCE_ALERT_FILE")"
    assert_contains "$_worker: alert line is <ts> <worker> <reason> <log>" "pipeline-$_worker no-completion-marker $FIRE_DIR/pipeline-$_worker.log" "$(cat "$CADENCE_ALERT_FILE")"
    if grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z ' "$CADENCE_ALERT_FILE"; then
        pass "$_worker: alert line starts with a UTC ISO timestamp"
    else
        fail "$_worker: alert line has no ISO timestamp" "$(cat "$CADENCE_ALERT_FILE")"
    fi
    assert_rc "$_worker: exactly one Telegram send" 1 "$(count_lines "$ALERT_SENDS")"
    assert_contains "$_worker: the send names worker and reason" "pipeline-$_worker: no-completion-marker." "$(cat "$ALERT_SENDS")"
done
reset_alerts
use_claude parked
sh "$FIRE_DIR/pipeline-harvest.sh" || true
sh "$FIRE_DIR/pipeline-harvest.sh" || true
assert_rc "repeat failure appends a second alert line" 2 "$(count_lines "$CADENCE_ALERT_FILE")"
assert_rc "repeat failure does not re-send" 1 "$(count_lines "$ALERT_SENDS")"
use_claude ok
rc=0; sh "$FIRE_DIR/pipeline-harvest.sh" || rc=$?
assert_rc "a completed worker exits 0" 0 "$rc"
assert_rc "a completed worker appends no alert" 2 "$(count_lines "$CADENCE_ALERT_FILE")"
assert_not_contains "a completed worker logs no FAILED line" "PIPELINE-WORKER-FAILED" "$(cat "$FIRE_DIR/pipeline-harvest.log")"
use_claude parked
sh "$FIRE_DIR/pipeline-harvest.sh" || true
assert_rc "after a completed worker the next failure sends again" 2 "$(count_lines "$ALERT_SENDS")"
reset_alerts
use_claude ok-nox
rc=0; sh "$FIRE_DIR/pipeline-harvest.sh" || rc=$?
assert_rc "a completed harvest with an unfinished x-media step still exits 0" 0 "$rc"
assert_contains "an unfinished x-media step alerts under its own key" "pipeline-harvest-x-media x-media-unfinished $FIRE_DIR/pipeline-harvest.log" "$(cat "$CADENCE_ALERT_FILE")"
assert_not_contains "an unfinished x-media step does not fail the harvest worker" "pipeline-harvest no-completion-marker" "$(cat "$CADENCE_ALERT_FILE")"
use_claude ok
sh "$FIRE_DIR/pipeline-harvest.sh" || true
assert_rc "a done x-media line raises no new alert" 1 "$(count_lines "$CADENCE_ALERT_FILE")"
use_claude ok-nox
sh "$FIRE_DIR/pipeline-harvest.sh" || true
assert_rc "after a done night the next unfinished x-media step sends again" 2 "$(count_lines "$ALERT_SENDS")"
reset_alerts
use_claude rc5
rc=0; sh "$FIRE_DIR/pipeline-harvest.sh" || rc=$?
assert_rc "a non-zero worker keeps its rc" 5 "$rc"
assert_contains "non-zero rc is logged as FAILED" "[PIPELINE-WORKER-FAILED rc=5]" "$(cat "$FIRE_DIR/pipeline-harvest.log")"
assert_contains "non-zero rc alerts with reason rc-5" "pipeline-harvest rc-5 " "$(cat "$CADENCE_ALERT_FILE")"
assert_rc "non-zero rc sends once" 1 "$(count_lines "$ALERT_SENDS")"
cat >"$TMP_ROOT/bin-rec/claude-truncated" <<'STUB'
#!/usr/bin/env bash
echo "claude-stub-ran"
echo "Background tasks still running, terminating"
STUB
chmod +x "$TMP_ROOT/bin-rec/claude-truncated"
reset_alerts
use_claude truncated
rc=0; sh "$FIRE_DIR/pipeline-harvest.sh" || rc=$?
assert_rc "a truncated worker (rc 0) exits 3" 3 "$rc"
assert_contains "a truncated worker is logged as FAILED" "[PIPELINE-WORKER-FAILED no-completion-marker]" "$(cat "$FIRE_DIR/pipeline-harvest.log")"
assert_contains "a truncated worker alerts with reason no-completion-marker" "pipeline-harvest no-completion-marker " "$(cat "$CADENCE_ALERT_FILE")"
assert_rc "a truncated worker sends once" 1 "$(count_lines "$ALERT_SENDS")"
sed "s#^    cd [^ ]* #    cd $TMP_ROOT/no-such-vault #" "$FIRE_DIR/pipeline-harvest.sh" > "$FIRE_DIR/pipeline-harvest-novault.sh"
reset_alerts
use_claude ok
rc=0; sh "$FIRE_DIR/pipeline-harvest-novault.sh" || rc=$?
assert_rc "a runner that cannot cd into the vault exits 1" 1 "$rc"
assert_contains "a vault cd failure is logged as FAILED" "[PIPELINE-WORKER-FAILED cd-vault]" "$(cat "$FIRE_DIR/pipeline-harvest.log")"
assert_contains "a vault cd failure alerts with reason cd-vault" "pipeline-harvest cd-vault " "$(cat "$CADENCE_ALERT_FILE")"
assert_rc "a vault cd failure sends once" 1 "$(count_lines "$ALERT_SENDS")"
printf '#!/bin/sh\necho SKIPPED-BANK\n' > "$TMP_ROOT/bank-skip-stub.sh"
chmod +x "$TMP_ROOT/bank-skip-stub.sh"
sed "s#[^ ]*usage-preflight\\.sh#$TMP_ROOT/bank-skip-stub.sh#" "$FIRE_DIR/pipeline-harvest.sh" > "$FIRE_DIR/pipeline-harvest-bankskip.sh"
reset_alerts
use_claude ok
sh "$FIRE_DIR/pipeline-harvest.sh" || true
rc=0; sh "$FIRE_DIR/pipeline-harvest-bankskip.sh" || rc=$?
assert_rc "a bank skip still exits 0" 0 "$rc"
assert_rc "one bank skip does not alert" 0 "$(count_lines "$CADENCE_ALERT_FILE")"
sh "$FIRE_DIR/pipeline-harvest-bankskip.sh" || true
assert_rc "two bank skips running alert once" 1 "$(count_lines "$CADENCE_ALERT_FILE")"
assert_contains "the bank alert names its reason" "pipeline-harvest bank-skip-2-nights " "$(cat "$CADENCE_ALERT_FILE")"
assert_rc "two bank skips running send once" 1 "$(count_lines "$ALERT_SENDS")"
reset_alerts
rc=0; FETCH_HEALTH_STUB_RC=3 sh "$FIRE_DIR/pipeline-fetch-health.sh" || rc=$?
assert_rc "fetch-health still propagates its rc" 3 "$rc"
assert_rc "fetch-health failure: one alert line" 1 "$(count_lines "$CADENCE_ALERT_FILE")"
assert_contains "fetch-health alert reason is probe-bad" "pipeline-fetch-health probe-bad $FIRE_DIR/pipeline-fetch-health.log" "$(cat "$CADENCE_ALERT_FILE")"
assert_rc "fetch-health failure: one send" 1 "$(count_lines "$ALERT_SENDS")"
sh "$FIRE_DIR/pipeline-fetch-health.sh" || true
FETCH_HEALTH_STUB_RC=3 sh "$FIRE_DIR/pipeline-fetch-health.sh" || true
assert_rc "a clean probe clears the dedupe, so the next bad probe sends" 2 "$(count_lines "$ALERT_SENDS")"
use_claude ok

echo "TEST: runners run daily-timeline.mjs, must-not-abort"
REAL_NODE=$(command -v node || true)
TL_REC="$TMP_ROOT/timeline-record"
cat >"$TMP_ROOT/bin-rec/node" <<STUB
#!/bin/sh
case "\$1" in
    *daily-timeline.mjs) printf '%s\\n' "\$*" >> "$TL_REC"; echo "timeline-stub-ran"; exit "\${TIMELINE_STUB_RC:-0}" ;;
esac
exec "$REAL_NODE" "\$@"
STUB
chmod +x "$TMP_ROOT/bin-rec/node"
for _worker in harvest synthesize; do
    _runner="$FIRE_DIR/pipeline-$_worker.sh"
    assert_contains "$_worker runner calls the daily timeline" "obsidian-triage/tools/daily-timeline.mjs" "$(cat "$_runner")"
    reset_alerts; : > "$TL_REC"; use_claude ok
    rc=0; sh "$_runner" || rc=$?
    assert_rc "$_worker: a completed worker with a good timeline exits 0" 0 "$rc"
    assert_contains "$_worker: timeline gets --vault and today's --date" "--vault $FIRE_VAULT --date $(date +%Y-%m-%d)" "$(cat "$TL_REC")"
    reset_alerts; : > "$TL_REC"
    rc=0; TIMELINE_STUB_RC=1 sh "$_runner" || rc=$?
    assert_rc "$_worker: a failing timeline leaves rc 0" 0 "$rc"
    assert_contains "$_worker: the failure is logged" "[daily-timeline failed rc=1 - continuing]" "$(cat "$FIRE_DIR/pipeline-$_worker.log")"
    assert_not_contains "$_worker: a failing timeline is not a WORKER-FAILED" "PIPELINE-WORKER-FAILED" "$(cat "$FIRE_DIR/pipeline-$_worker.log")"
    assert_rc "$_worker: a failing timeline raises no alert" 0 "$(count_lines "$CADENCE_ALERT_FILE")"
    use_claude parked
    rc=0; TIMELINE_STUB_RC=1 sh "$_runner" || rc=$?
    assert_rc "$_worker: a parked worker still exits 3 beside a failing timeline" 3 "$rc"
    assert_contains "$_worker: a parked worker still logs WORKER-FAILED" "[PIPELINE-WORKER-FAILED no-completion-marker]" "$(cat "$FIRE_DIR/pipeline-$_worker.log")"
    use_claude rc5
    rc=0; TIMELINE_STUB_RC=1 sh "$_runner" || rc=$?
    assert_rc "$_worker: a failed worker keeps its own rc beside a failing timeline" 5 "$rc"
done
: > "$TL_REC"; use_claude ok
sh "$FIRE_DIR/pipeline-health.sh" || true
assert_rc "the health runner never runs the timeline" 0 "$(count_lines "$TL_REC")"
assert_not_contains "health runner has no timeline call" "daily-timeline.mjs" "$(cat "$FIRE_DIR/pipeline-health.sh")"
rm -f "$TMP_ROOT/bin-rec/node"
use_claude ok

reset_alerts
: > "$TMP_ROOT/not-a-dir"
CADENCE_ALERT_DEDUPE_DIR="$TMP_ROOT/not-a-dir/sent" bash "$SCRIPT_DIR/cadence-alert.sh" fail pipeline-harvest rc-1 /x.log
assert_rc "unwritable dedupe dir still sends" 1 "$(count_lines "$ALERT_SENDS")"
reset_alerts
printf '#!/bin/sh\nls "%s" | wc -l | tr -d " " >> "%s"\n' "$CADENCE_ALERT_DEDUPE_DIR" "$ALERT_SENDS" > "$TMP_ROOT/alert-send-peek"
chmod +x "$TMP_ROOT/alert-send-peek"
CADENCE_ALERT_SEND_CMD="$TMP_ROOT/alert-send-peek" bash "$SCRIPT_DIR/cadence-alert.sh" fail pipeline-harvest rc-1 /x.log
assert_rc "no dedupe sentinel exists while the send is in flight" 0 "$(cat "$ALERT_SENDS")"
reset_alerts
CADENCE_ALERT_SEND_CMD=false bash "$SCRIPT_DIR/cadence-alert.sh" fail pipeline-harvest rc-1 /x.log
bash "$SCRIPT_DIR/cadence-alert.sh" fail pipeline-harvest rc-1 /x.log
assert_rc "a failed send leaves no sentinel, so the next failure retries" 1 "$(count_lines "$ALERT_SENDS")"
reset_alerts
rm -f "$CADENCE_ALERT_SEND_FAILED_MARK"
CADENCE_ALERT_SEND_CMD=false bash "$SCRIPT_DIR/cadence-alert.sh" fail pipeline-harvest rc-1 /x.log 2>/dev/null
assert_contains "a failed send writes the doctor marker naming worker and reason" "pipeline-harvest rc-1" "$(cat "$CADENCE_ALERT_SEND_FAILED_MARK" 2>/dev/null)"
bash "$SCRIPT_DIR/cadence-alert.sh" fail pipeline-harvest rc-1 /x.log
assert_rc "a delivered send clears the doctor marker" 0 "$([ -e "$CADENCE_ALERT_SEND_FAILED_MARK" ] && echo 1 || echo 0)"
reset_alerts
bash "$SCRIPT_DIR/cadence-alert.sh" fail a.b rc-1 /x.log
bash "$SCRIPT_DIR/cadence-alert.sh" clear a
bash "$SCRIPT_DIR/cadence-alert.sh" fail a.b rc-1 /x.log
assert_rc "clearing one worker leaves a dotted sibling's dedupe intact" 1 "$(count_lines "$ALERT_SENDS")"

echo "TEST: transient upstream API error is retried, other failures are not"
RETRY_COUNT="$TMP_ROOT/retry-attempts"
cat >"$TMP_ROOT/bin-rec/claude" <<STUB
#!/usr/bin/env bash
RETRY_COUNT="$RETRY_COUNT"
STUB
cat >>"$TMP_ROOT/bin-rec/claude" <<'STUB'
echo "x" >> "$RETRY_COUNT"
_n=$(wc -l < "$RETRY_COUNT" | tr -d '[:space:]')
echo "claude-stub-attempt-$_n"
case "${RETRY_STUB_MODE:-}" in
    transient-once)
        # The verbatim line from the incident, then a clean completing run.
        if [ "$_n" = 1 ]; then
            echo "API Error: Server error mid-response. The response above may be incomplete."
            exit 1
        fi
        echo "PIPELINE-WORKER-DONE"
        ;;
    eintr-once)
        if [ "$_n" = 1 ]; then
            echo "Can't read the current directory (EINTR). Start Claude Code from a different directory."
            exit 1
        fi
        echo "PIPELINE-WORKER-DONE"
        ;;
    transient-always)
        echo "API Error: 529 {\"type\":\"overloaded_error\"}"
        exit 1
        ;;
    *)
        # A real failure: non-zero, no transient signature anywhere in it.
        echo "Error: the vault path does not exist"
        exit 2
        ;;
esac
STUB
chmod +x "$TMP_ROOT/bin-rec/claude"
if ! grep -q "bin-rec" "$FIRE_DIR/pipeline-synthesize.sh"; then
    fail "retry fixture: runner must reference the claude STUB (refusing to execute real claude)" \
        "baked: $(grep -m1 'claude' "$FIRE_DIR/pipeline-synthesize.sh")"
else
    : > "$RETRY_COUNT"; : > "$HIMMEL_FLOW_RUNS_LEDGER"
    rc=0
    env RETRY_STUB_MODE=transient-once PIPELINE_CADENCE_SLEEP_CMD=: \
        sh "$FIRE_DIR/pipeline-synthesize.sh" || rc=$?
    attempts=$(wc -l < "$RETRY_COUNT" | tr -d '[:space:]')
    log=$(cat "$FIRE_DIR/pipeline-synthesize.log" 2>/dev/null || echo MISSING)
    ledger=$(cat "$HIMMEL_FLOW_RUNS_LEDGER" 2>/dev/null || echo MISSING)
    assert_rc "transient death then success exits clean" 0 "$rc"
    assert_rc "transient death is re-invoked exactly once" 2 "$attempts"
    assert_contains "the retry is logged with its backoff" "[retry 1/2 after transient upstream API error" "$log"
    assert_contains "attempt 1 lands its own ledger end row" '"note":"attempt=1/3"' "$ledger"
    assert_contains "attempt 2 lands its own ledger end row" '"note":"attempt=2/3"' "$ledger"
    assert_not_contains "a worker that recovered never reaches attempt 3" '"note":"attempt=3/3"' "$ledger"
    assert_contains "the failed attempt is recorded as an error" '"outcome":"error"' "$ledger"
    assert_contains "the recovering attempt is recorded as complete" '"outcome":"complete"' "$ledger"

    : > "$RETRY_COUNT"; : > "$HIMMEL_FLOW_RUNS_LEDGER"
    rc=0
    env RETRY_STUB_MODE=real-failure PIPELINE_CADENCE_SLEEP_CMD=: \
        sh "$FIRE_DIR/pipeline-synthesize.sh" || rc=$?
    attempts=$(wc -l < "$RETRY_COUNT" | tr -d '[:space:]')
    log=$(cat "$FIRE_DIR/pipeline-synthesize.log" 2>/dev/null || echo MISSING)
    ledger=$(cat "$HIMMEL_FLOW_RUNS_LEDGER" 2>/dev/null || echo MISSING)
    assert_rc "a non-transient failure propagates its own rc" 2 "$rc"
    assert_rc "a non-transient failure is tried exactly once" 1 "$attempts"
    assert_not_contains "a non-transient failure logs no retry" "[retry" "$log"
    assert_not_contains "a non-transient failure lands no second attempt row" '"note":"attempt=2/3"' "$ledger"

    : > "$RETRY_COUNT"; : > "$HIMMEL_FLOW_RUNS_LEDGER"
    rc=0
    env RETRY_STUB_MODE=transient-always PIPELINE_CADENCE_SLEEP_CMD=: \
        sh "$FIRE_DIR/pipeline-synthesize.sh" || rc=$?
    attempts=$(wc -l < "$RETRY_COUNT" | tr -d '[:space:]')
    ledger=$(cat "$HIMMEL_FLOW_RUNS_LEDGER" 2>/dev/null || echo MISSING)
    assert_rc "an unrecoverable transient run still fails" 1 "$rc"
    assert_rc "the retry bound holds at 3 attempts" 3 "$attempts"
    assert_contains "attempt 1 is in the ledger" '"note":"attempt=1/3"' "$ledger"
    assert_contains "attempt 2 is in the ledger" '"note":"attempt=2/3"' "$ledger"
    assert_contains "attempt 3 is in the ledger" '"note":"attempt=3/3"' "$ledger"

    : > "$RETRY_COUNT"; : > "$HIMMEL_FLOW_RUNS_LEDGER"
    rc=0
    env RETRY_STUB_MODE=eintr-once PIPELINE_CADENCE_SLEEP_CMD=: \
        sh "$FIRE_DIR/pipeline-synthesize.sh" || rc=$?
    attempts=$(wc -l < "$RETRY_COUNT" | tr -d '[:space:]')
    log=$(cat "$FIRE_DIR/pipeline-synthesize.log" 2>/dev/null || echo MISSING)
    assert_rc "an EINTR start-up failure then success exits clean" 0 "$rc"
    assert_rc "an EINTR start-up failure is re-invoked exactly once" 2 "$attempts"
    assert_contains "the EINTR retry is logged with its backoff" "[retry 1/2 after transient upstream API error" "$log"
fi

out=$(env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" \
    PIPELINE_BAT_DIR="$FIRE_DIR" bash "$SCRIPT" status)
assert_contains "status surfaces the fired log's last line" "last line:" "$out"
assert_not_contains "status resolves a real mtime (no '?' fallback)" "last write: ?" "$out"
env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" \
    PIPELINE_BAT_DIR="$FIRE_DIR" bash "$SCRIPT" disarm >/dev/null

echo "TEST: nightly feeds, promote and actions steps: order, limits, one line each"
NT_DIR="$TMP_ROOT/nt-rnr"
NT_VAULT="$TMP_ROOT/nt-vault"
NT_TOOLS="$TMP_ROOT/nt-tools"
NT_REC="$TMP_ROOT/nt-record"
mkdir -p "$NT_VAULT" "$NT_TOOLS"
git -C "$NT_VAULT" init -q
seed_triaged_clip "$NT_VAULT"
for _t in feed-clip x-thread-backfill synthesize-stubs apply-clip-actions; do : > "$NT_TOOLS/$_t.mjs"; done
cat >"$TMP_ROOT/bin-rec/node" <<STUB
#!/bin/sh
NT_REC="$NT_REC"
REAL_NODE="$REAL_NODE"
STUB
cat >>"$TMP_ROOT/bin-rec/node" <<'STUB'
case "$1" in
    *daily-timeline.mjs) echo "timeline-stub-ran"; exit "${NT_RC_TIMELINE:-0}" ;;
    *feed-clip.mjs) kind=feeds; rc=${NT_RC_FEEDS:-0} ;;
    *x-thread-backfill.mjs) kind=threads; rc=${NT_RC_THREADS:-0} ;;
    *synthesize-stubs.mjs) kind=promote; rc=${NT_RC_PROMOTE:-0} ;;
    *apply-clip-actions.mjs) kind=actions; rc=${NT_RC_ACTIONS:-0} ;;
    *) exec "$REAL_NODE" "$@" ;;
esac
lock=free; [ -e .git/index.lock ] && lock=held
shift
printf '%s lock=%s %s\n' "$kind" "$lock" "$*" >> "$NT_REC"
if [ -n "${NT_HANG:-}" ] && [ "$kind" = promote ]; then echo $$ > "$NT_PIDFILE"; exec sleep 20; fi
echo "per-item detail line for $kind"
if [ -n "${NT_ESC:-}" ]; then printf '%s-summary: \033[31mred\033[0m\r done\n' "$kind"; else echo "$kind-summary: 3 done"; fi
exit "$rc"
STUB
chmod +x "$TMP_ROOT/bin-rec/node"
nt_arm() {
    env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" PIPELINE_BAT_DIR="$NT_DIR" \
        PIPELINE_TRIAGE_TOOLS_DIR="$NT_TOOLS" PATH="$BIN_REC_POSIX:$PATH" \
        bash "$SCRIPT" arm --force --vault "$NT_VAULT" "$@" >/dev/null 2>&1 || fail "nt_arm: arm $* failed"
}
nt_count() { grep -cF -- "$2" "$1" || true; }
nt_line() { { grep -nF -m1 -- "$2" "$1" || true; } | cut -d: -f1; }
nt_fire() {
    : > "$NT_REC"; reset_alerts; rc=0; sh "$NT_DIR/pipeline-$1.sh" || rc=$?
    NT_LOG=$(cat "$NT_DIR/pipeline-$1.log" 2>/dev/null || echo MISSING)
}
nt_arm
use_claude ok

nt_fire harvest
assert_rc "harvest: the feed pull leaves the runner's rc at 0" 0 "$rc"
assert_contains "harvest: the feed pull gets the vault and the default cap of 2" "feeds lock=free --vault $NT_VAULT --cap 2" "$(cat "$NT_REC")"
assert_rc "harvest: exactly one feeds line in the log" 1 "$(nt_count "$NT_DIR/pipeline-harvest.log" '[nightly-feeds]')"
assert_contains "harvest: the feeds line is the tool's own summary" "[nightly-feeds] feeds-summary: 3 done" "$NT_LOG"
assert_not_contains "harvest: the tool's per-item lines stay out of the log" "per-item detail line" "$NT_LOG"
if [ "$(nt_line "$NT_DIR/pipeline-harvest.log" '[nightly-feeds]')" -lt "$(nt_line "$NT_DIR/pipeline-harvest.log" 'claude-stub-ran')" ] 2>/dev/null; then
    pass "harvest: the feed pull runs before the worker"
else
    fail "harvest: the feed pull runs before the worker" "$NT_LOG"
fi
assert_not_contains "harvest: no promotion in the harvest runner" "promote lock=" "$(cat "$NT_REC")"
assert_not_contains "harvest: no action apply in the harvest runner" "actions lock=" "$(cat "$NT_REC")"

nt_fire synthesize
assert_rc "synthesize: the steps leave the runner's rc at 0" 0 "$rc"
assert_contains "synthesize: promotion applies with the default limit of 5 and no digest" "promote lock=held $NT_VAULT --apply --limit 5 --no-telegram-digest" "$(cat "$NT_REC")"
assert_contains "synthesize: the action apply uses the default limit of 5" "actions lock=held --vault $NT_VAULT --apply --limit 5" "$(cat "$NT_REC")"
assert_not_contains "synthesize: no feed pull in the synthesize runner" "feeds lock=" "$(cat "$NT_REC")"
assert_rc "synthesize: exactly one promote line" 1 "$(nt_count "$NT_DIR/pipeline-synthesize.log" '[nightly-promote]')"
assert_rc "synthesize: exactly one actions line" 1 "$(nt_count "$NT_DIR/pipeline-synthesize.log" '[nightly-actions]')"
assert_contains "synthesize: the promote line is the tool's own summary" "[nightly-promote] promote-summary: 3 done" "$NT_LOG"
l_claude=$(nt_line "$NT_DIR/pipeline-synthesize.log" 'claude-stub-ran'); l_pro=$(nt_line "$NT_DIR/pipeline-synthesize.log" '[nightly-promote]')
l_act=$(nt_line "$NT_DIR/pipeline-synthesize.log" '[nightly-actions]'); l_tl=$(nt_line "$NT_DIR/pipeline-synthesize.log" 'timeline-stub-ran')
if [ "${l_claude:-0}" -lt "${l_pro:-0}" ] && [ "${l_pro:-0}" -lt "${l_act:-0}" ] && [ "${l_act:-0}" -lt "${l_tl:-0}" ] 2>/dev/null; then
    pass "synthesize: worker, then promote, then actions, then the day-note refresh"
else
    fail "synthesize: order is worker, promote, actions, timeline" "claude=$l_claude promote=$l_pro actions=$l_act timeline=$l_tl"
fi
assert_rc "synthesize: the vault's git index lock is released after the steps" 0 "$([ -e "$NT_VAULT/.git/index.lock" ] && echo 1 || echo 0)"
assert_rc "synthesize: a good night raises no alert" 0 "$(count_lines "$CADENCE_ALERT_FILE")"

NT_ESC=1 nt_fire harvest
assert_contains "an escape sequence in the tool's line is stripped, its text kept" "[nightly-feeds] feeds-summary: [31mred[0m done" "$NT_LOG"
assert_not_contains "no ESC byte reaches the log" "$(printf '\033')" "$NT_LOG"
assert_not_contains "no CR byte reaches the log" "$(printf '\r')" "$NT_LOG"

assert_contains "harvest: one bounded thread step over the flagged clips" "threads lock=free --vault $NT_VAULT --needs-thread --apply --limit 40 --budget-s 300" "$(nt_fire harvest; cat "$NT_REC")"
NT_RC_THREADS=3 nt_fire harvest
assert_rc "failing thread step: the harvest runner still exits 0" 0 "$rc"
assert_contains "failing thread step: reported with its rc" "[nightly-threads] failed rc=3:" "$NT_LOG"
assert_contains "failing thread step: the worker still ran" "claude-stub-ran" "$NT_LOG"
assert_not_contains "failing thread step: not a WORKER-FAILED" "PIPELINE-WORKER-FAILED" "$NT_LOG"

nt_arm --feed-cap 4 --promote-limit 7 --actions-limit 9
nt_fire harvest
assert_contains "--feed-cap reaches the feed pull" "feeds lock=free --vault $NT_VAULT --cap 4" "$(cat "$NT_REC")"
nt_fire synthesize
assert_contains "--promote-limit reaches the promotion" "--apply --limit 7 --no-telegram-digest" "$(cat "$NT_REC")"
assert_contains "--actions-limit reaches the action apply" "actions lock=held --vault $NT_VAULT --apply --limit 9" "$(cat "$NT_REC")"
for _flag in --feed-cap --promote-limit --actions-limit --x-media-limit; do
    for _bad in 0 -1 many 1.5 ""; do
        rc=0; env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" PIPELINE_BAT_DIR="$TMP_ROOT/nt-bad" \
            bash "$SCRIPT" arm --vault "$NT_VAULT" "$_flag" "$_bad" >/dev/null 2>&1 || rc=$?
        assert_rc "arm refuses $_flag '$_bad'" 1 "$rc"
    done
done
nt_arm

mv "$NT_TOOLS/apply-clip-actions.mjs" "$NT_TOOLS/apply-clip-actions.away"
nt_fire synthesize
assert_rc "absent actions tool: the runner still exits 0" 0 "$rc"
assert_contains "absent actions tool: reported as skipped" "[nightly-actions] skipped: tool not installed" "$NT_LOG"
assert_rc "absent actions tool: exactly one actions line" 1 "$(nt_count "$NT_DIR/pipeline-synthesize.log" '[nightly-actions]')"
assert_contains "absent actions tool: the promotion before it still ran" "promote lock=held" "$(cat "$NT_REC")"
assert_contains "absent actions tool: the day-note refresh after it still ran" "timeline-stub-ran" "$NT_LOG"
mv "$NT_TOOLS/apply-clip-actions.away" "$NT_TOOLS/apply-clip-actions.mjs"
mv "$NT_TOOLS/synthesize-stubs.mjs" "$NT_TOOLS/synthesize-stubs.away"
nt_fire synthesize
assert_contains "absent promotion tool: reported as skipped" "[nightly-promote] skipped: tool not installed" "$NT_LOG"
assert_contains "absent promotion tool: the action apply after it still ran" "actions lock=held" "$(cat "$NT_REC")"
mv "$NT_TOOLS/synthesize-stubs.away" "$NT_TOOLS/synthesize-stubs.mjs"
mv "$NT_TOOLS/feed-clip.mjs" "$NT_TOOLS/feed-clip.away"
nt_fire harvest
assert_rc "absent feed tool: the harvest runner still exits 0" 0 "$rc"
assert_contains "absent feed tool: reported as skipped" "[nightly-feeds] skipped: tool not installed" "$NT_LOG"
assert_contains "absent feed tool: the worker still ran" "claude-stub-ran" "$NT_LOG"
mv "$NT_TOOLS/feed-clip.away" "$NT_TOOLS/feed-clip.mjs"

NT_RC_PROMOTE=3 nt_fire synthesize
assert_rc "failing promotion: the runner still exits 0" 0 "$rc"
assert_contains "failing promotion: reported with its rc and the tool's last line" "[nightly-promote] failed rc=3: promote-summary: 3 done" "$NT_LOG"
assert_contains "failing promotion: the action apply after it still ran" "actions lock=held" "$(cat "$NT_REC")"
assert_not_contains "failing promotion: not a WORKER-FAILED" "PIPELINE-WORKER-FAILED" "$NT_LOG"
assert_rc "failing promotion: raises no alert" 0 "$(count_lines "$CADENCE_ALERT_FILE")"
assert_rc "failing promotion: the index lock is still released" 0 "$([ -e "$NT_VAULT/.git/index.lock" ] && echo 1 || echo 0)"
NT_RC_ACTIONS=4 nt_fire synthesize
assert_contains "failing actions: reported with its rc" "[nightly-actions] failed rc=4:" "$NT_LOG"
NT_RC_FEEDS=2 nt_fire harvest
assert_rc "failing feed pull: the harvest runner still exits 0" 0 "$rc"
assert_contains "failing feed pull: reported with its rc" "[nightly-feeds] failed rc=2:" "$NT_LOG"
assert_contains "failing feed pull: the worker still ran" "claude-stub-ran" "$NT_LOG"
use_claude parked
NT_RC_PROMOTE=3 nt_fire synthesize
assert_rc "a parked worker beside a failing step still exits 3" 3 "$rc"
use_claude ok

printf '#!/bin/sh\necho NONE\n' > "$TMP_ROOT/gate-none-stub.sh"
printf '#!/bin/sh\necho SKIPPED-BANK\n' > "$TMP_ROOT/bank-skip-stub2.sh"
chmod +x "$TMP_ROOT/gate-none-stub.sh" "$TMP_ROOT/bank-skip-stub2.sh"
sed "s#[^ (]*synth-input-check\\.sh#$TMP_ROOT/gate-none-stub.sh#" "$NT_DIR/pipeline-synthesize.sh" > "$NT_DIR/pipeline-synthesize-none.sh"
: > "$NT_REC"; rc=0; sh "$NT_DIR/pipeline-synthesize-none.sh" || rc=$?
NT_LOG=$(cat "$NT_DIR/pipeline-synthesize.log")
assert_rc "no new input: exits 0" 0 "$rc"
assert_not_contains "no new input: the worker did not run" "claude-stub-ran" "$NT_LOG"
assert_contains "no new input: the promotion still ran" "[nightly-promote] promote-summary: 3 done" "$NT_LOG"
assert_contains "no new input: the action apply still ran" "[nightly-actions] actions-summary: 3 done" "$NT_LOG"
assert_contains "no new input: the day note is refreshed" "timeline-stub-ran" "$NT_LOG"
l_act=$(nt_line "$NT_DIR/pipeline-synthesize.log" '[nightly-actions]'); l_tl=$(nt_line "$NT_DIR/pipeline-synthesize.log" 'timeline-stub-ran')
if [ "${l_act:-0}" -lt "${l_tl:-0}" ] 2>/dev/null; then
    pass "no new input: the day-note refresh comes after the nightly writers"
else
    fail "no new input: the day-note refresh comes after the nightly writers" "actions=$l_act timeline=$l_tl"
fi
: > "$NT_REC"; rc=0; NT_RC_TIMELINE=1 sh "$NT_DIR/pipeline-synthesize-none.sh" || rc=$?
NT_LOG=$(cat "$NT_DIR/pipeline-synthesize.log")
assert_rc "no new input: a failing day-note refresh still exits 0" 0 "$rc"
assert_contains "no new input: the failing refresh is logged" "[daily-timeline failed rc=1 - continuing]" "$NT_LOG"
sed "s#[^ ]*usage-preflight\\.sh#$TMP_ROOT/bank-skip-stub2.sh#" "$NT_DIR/pipeline-synthesize.sh" > "$NT_DIR/pipeline-synthesize-bank.sh"
: > "$NT_REC"; rc=0; sh "$NT_DIR/pipeline-synthesize-bank.sh" || rc=$?
NT_LOG=$(cat "$NT_DIR/pipeline-synthesize.log")
assert_rc "bank at threshold: exits 0" 0 "$rc"
assert_not_contains "bank at threshold: the worker did not run" "claude-stub-ran" "$NT_LOG"
assert_contains "bank at threshold: the promotion still ran" "[nightly-promote] promote-summary: 3 done" "$NT_LOG"
assert_contains "bank at threshold: the day note is refreshed" "timeline-stub-ran" "$NT_LOG"
l_act=$(nt_line "$NT_DIR/pipeline-synthesize.log" '[nightly-actions]'); l_tl=$(nt_line "$NT_DIR/pipeline-synthesize.log" 'timeline-stub-ran')
if [ "${l_act:-0}" -lt "${l_tl:-0}" ] 2>/dev/null; then
    pass "bank at threshold: the day-note refresh comes after the nightly writers"
else
    fail "bank at threshold: the day-note refresh comes after the nightly writers" "actions=$l_act timeline=$l_tl"
fi
: > "$NT_REC"; rc=0; NT_RC_TIMELINE=1 sh "$NT_DIR/pipeline-synthesize-bank.sh" || rc=$?
NT_LOG=$(cat "$NT_DIR/pipeline-synthesize.log")
assert_rc "bank at threshold: a failing day-note refresh still exits 0" 0 "$rc"
assert_contains "bank at threshold: the failing refresh is logged" "[daily-timeline failed rc=1 - continuing]" "$NT_LOG"
sed "s#[^ ]*usage-preflight\\.sh#$TMP_ROOT/bank-skip-stub2.sh#" "$NT_DIR/pipeline-harvest.sh" > "$NT_DIR/pipeline-harvest-bank.sh"
: > "$NT_REC"; rc=0; sh "$NT_DIR/pipeline-harvest-bank.sh" || rc=$?
assert_contains "bank at threshold: the feed pull still ran" "[nightly-feeds] feeds-summary: 3 done" "$(cat "$NT_DIR/pipeline-harvest.log")"
rm -f "$NT_DIR"/pipeline-synthesize-none.sh "$NT_DIR"/pipeline-synthesize-bank.sh "$NT_DIR"/pipeline-harvest-bank.sh

: > "$NT_VAULT/.git/index.lock"
nt_slept="$TMP_ROOT/nt-slept"; : > "$nt_slept"
cat > "$TMP_ROOT/nt-sleep.sh" <<STUB
#!/bin/sh
echo "\$1" >> "$nt_slept"
if [ "\$(wc -l < "$nt_slept")" -ge "\${NT_FREE_AFTER:-9999}" ]; then rm -f "$NT_VAULT/.git/index.lock"; fi
STUB
chmod +x "$TMP_ROOT/nt-sleep.sh"
export PIPELINE_CADENCE_SLEEP_CMD="$TMP_ROOT/nt-sleep.sh"
NT_FREE_AFTER=3 nt_fire synthesize
assert_contains "sync busy, then released: the promotion runs" "[nightly-promote] promote-summary: 3 done" "$NT_LOG"
assert_contains "sync busy, then released: the action apply runs" "[nightly-actions] actions-summary: 3 done" "$NT_LOG"
assert_not_contains "sync busy, then released: nothing is skipped" "vault sync busy" "$NT_LOG"
assert_rc "sync busy, then released: stops waiting once the lock is free" 3 "$(count_lines "$nt_slept")"
: > "$NT_VAULT/.git/index.lock"; : > "$nt_slept"
nt_fire synthesize
assert_rc "sync busy: the runner still exits 0" 0 "$rc"
assert_rc "sync busy: the wait is bounded at 120 s" 120 "$(awk '{ s += $1 } END { print s + 0 }' "$nt_slept")"
assert_contains "sync busy: the promotion is skipped and says why" "[nightly-promote] skipped: vault sync busy" "$NT_LOG"
assert_contains "sync busy: the action apply is skipped and says why" "[nightly-actions] skipped: vault sync busy" "$NT_LOG"
assert_rc "sync busy: no tool ran" 0 "$(count_lines "$NT_REC")"
assert_rc "sync busy: someone else's lock is left alone" 1 "$([ -e "$NT_VAULT/.git/index.lock" ] && echo 1 || echo 0)"
rm -f "$NT_VAULT/.git/index.lock"
printf 'himmel-nightly 2147483646\n' > "$NT_VAULT/.git/index.lock"
: > "$nt_slept"
nt_fire synthesize
assert_rc "stale own lock: no wait for a dead owner" 0 "$(count_lines "$nt_slept")"
assert_contains "stale own lock (dead pid): both steps skip and name the pid and the file" "[nightly-promote] skipped: vault sync busy (stale himmel-nightly lock of dead pid 2147483646, remove .git/index.lock)" "$NT_LOG"
assert_contains "stale own lock: the action apply skips too" "[nightly-actions] skipped: vault sync busy (stale himmel-nightly lock of dead pid 2147483646" "$NT_LOG"
assert_rc "stale own lock: no tool ran" 0 "$(count_lines "$NT_REC")"
assert_rc "stale own lock: left in place for the operator, never removed by a runner" 1 "$([ -e "$NT_VAULT/.git/index.lock" ] && echo 1 || echo 0)"
assert_contains "stale own lock: alerts under its own key" "pipeline-synthesize-index-lock stale-lock $NT_DIR/pipeline-synthesize.log" "$(cat "$CADENCE_ALERT_FILE")"
assert_rc "stale own lock: the runner still exits 0" 0 "$rc"
assert_rc "stale own lock: one send" 1 "$(count_lines "$ALERT_SENDS")"
sh "$NT_DIR/pipeline-synthesize.sh" || true
assert_rc "the same stale lock the next night does not send again" 1 "$(count_lines "$ALERT_SENDS")"
rm -f "$NT_VAULT/.git/index.lock"
: > "$NT_REC"; rc=0; sh "$NT_DIR/pipeline-synthesize.sh" || rc=$?
assert_contains "once the lock is gone the steps run again" "promote lock=held" "$(cat "$NT_REC")"
printf 'himmel-nightly 2147483646\n' > "$NT_VAULT/.git/index.lock"
: > "$ALERT_SENDS"; : > "$NT_REC"
sh "$NT_DIR/pipeline-synthesize.sh" || true
assert_rc "after a good night a new stale lock sends again" 1 "$(count_lines "$ALERT_SENDS")"
rm -f "$NT_VAULT/.git/index.lock"
printf 'himmel-nightly %s\n' "$$" > "$NT_VAULT/.git/index.lock"
nt_fire synthesize
assert_contains "own lock of a live pid: treated as busy" "[nightly-promote] skipped: vault sync busy" "$NT_LOG"
unset PIPELINE_CADENCE_SLEEP_CMD
rm -f "$NT_VAULT/.git/index.lock"
nt_fire synthesize
assert_contains "a git vault: held while the tools run" "promote lock=held" "$(cat "$NT_REC")"
NT_PIDFILE="$TMP_ROOT/nt-stub-pid"
nt_term() {
    local runner="$1" i=0 runner_pid stub_pid p
    : > "$NT_REC"; rm -f "$NT_PIDFILE"
    NT_HANG=1 NT_PIDFILE="$NT_PIDFILE" sh "$runner" >/dev/null 2>&1 &
    runner_pid=$!
    while [ ! -s "$NT_PIDFILE" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    stub_pid=$(cat "$NT_PIDFILE" 2>/dev/null || true)
    NT_HELD_MID_STEP=free; [ -e "$NT_VAULT/.git/index.lock" ] && NT_HELD_MID_STEP=held
    kill -TERM "$runner_pid" 2>/dev/null || true
    if [ -n "$stub_pid" ]; then kill -TERM "$stub_pid" 2>/dev/null || true; fi
    i=0; while kill -0 "$runner_pid" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    NT_LEFT=0
    for p in "$runner_pid" $stub_pid; do
        if kill -0 "$p" 2>/dev/null; then NT_LEFT=$((NT_LEFT + 1)); kill -KILL "$p" 2>/dev/null || true; fi
    done
    { wait "$runner_pid" || true; } 2>/dev/null
    NT_LOCK_AFTER=free; [ -e "$NT_VAULT/.git/index.lock" ] && NT_LOCK_AFTER=held
    rm -f "$NT_VAULT/.git/index.lock"
}
nt_term "$NT_DIR/pipeline-synthesize.sh"
assert_rc "TERM mid-step: the promotion was running with the lock held" "held" "$NT_HELD_MID_STEP"
assert_rc "TERM mid-step: the vault lock is gone once the runner is stopped" "free" "$NT_LOCK_AFTER"
assert_rc "TERM mid-step: no process of the run is left" 0 "$NT_LEFT"
env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" PIPELINE_BAT_DIR="$TMP_ROOT/nt-rnr-nogit" \
    PIPELINE_TRIAGE_TOOLS_DIR="$NT_TOOLS" PATH="$BIN_REC_POSIX:$PATH" \
    bash "$SCRIPT" arm --force --vault "$FIRE_VAULT" >/dev/null 2>&1
: > "$NT_REC"; rc=0; sh "$TMP_ROOT/nt-rnr-nogit/pipeline-synthesize.sh" || rc=$?
assert_contains "no git repo: the promotion runs without a lock" "promote lock=free" "$(cat "$NT_REC")"
assert_rc "no git repo: exits 0" 0 "$rc"

assert_contains "synthesize runner names the promotion tool" "synthesize-stubs.mjs" "$(cat "$NT_DIR/pipeline-synthesize.sh")"
assert_contains "harvest runner names the feed tool" "feed-clip.mjs" "$(cat "$NT_DIR/pipeline-harvest.sh")"
assert_not_contains "health runner has no nightly step" "nightly" "$(cat "$NT_DIR/pipeline-health.sh")"
assert_not_contains "fetch-health runner has no nightly step" "nightly" "$(cat "$NT_DIR/pipeline-fetch-health.sh")"
rm -f "$TMP_ROOT/bin-rec/node"
env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" PIPELINE_BAT_DIR="$NT_DIR" bash "$SCRIPT" disarm >/dev/null 2>&1
use_claude ok

echo "TEST: fire with .log absent does not clobber .log.prev (PR430 CR regression)"
REGR_DIR="$TMP_ROOT/regr-rotation"
mkdir -p "$FIRE_VAULT"
seed_triaged_clip "$FIRE_VAULT"
env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" \
    PIPELINE_BAT_DIR="$REGR_DIR" PATH="$BIN_REC_POSIX:$PATH" \
    bash "$SCRIPT" arm --vault "$FIRE_VAULT" >/dev/null
printf 'SENTINEL-PREV-CONTENT\n' > "$REGR_DIR/pipeline-synthesize.log.prev"
rm -f "$REGR_DIR/pipeline-synthesize.log"
sh "$REGR_DIR/pipeline-synthesize.sh" >/dev/null 2>&1 || true
prev_after=$(cat "$REGR_DIR/pipeline-synthesize.log.prev" 2>/dev/null || echo MISSING)
assert_contains "rotation-absent: .log.prev still holds sentinel (not clobbered)" \
    "SENTINEL-PREV-CONTENT" "$prev_after"
if grepq "$prev_after" '^$'; then
    fail "rotation-absent: .log.prev is empty — clobber bug reproduced" "$prev_after"
fi
env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" \
    PIPELINE_BAT_DIR="$REGR_DIR" bash "$SCRIPT" disarm >/dev/null

echo "TEST: unknown platform (OSTYPE=beos) exits 2"
rc=0; out=$(env OSTYPE=beos bash "$SCRIPT" status 2>&1) || rc=$?
assert_rc "unknown platform rc 2" 2 "$rc"
assert_contains "unknown platform message" "unsupported platform" "$out"

for ostype in msys cygwin; do
    echo "TEST: Windows platform (OSTYPE=$ostype) exits 2"
    rc=0; out=$(env OSTYPE="$ostype" bash "$SCRIPT" status 2>&1) || rc=$?
    assert_rc "$ostype rc 2" 2 "$rc"
    assert_contains "$ostype unsupported platform message" "unsupported platform" "$out"
done

CSTATE_FDA="$TMP_ROOT/cron-state-darwin"
mkdir -p "$CSTATE_FDA"
FAKE_CRONTAB_FDA="$TMP_ROOT/crontab-fake-darwin.sh"
cat >"$FAKE_CRONTAB_FDA" <<FAKE
#!/bin/sh
CSTATE="$CSTATE_FDA"
FAKE
cat >>"$FAKE_CRONTAB_FDA" <<'FAKE'
case "${1:-}" in
    -l)
        if [ -f "$CSTATE/crontab" ]; then
            cat "$CSTATE/crontab"
        else
            echo "no crontab for fakeuser" >&2
            exit 1
        fi
        ;;
    -) cat > "$CSTATE/crontab" ;;
    *) echo "crontab-fake: unsupported argv: $*" >&2; exit 64 ;;
esac
FAKE
chmod +x "$FAKE_CRONTAB_FDA"
CRON_DIR_FDA="$TMP_ROOT/cron-runners-darwin"
FDA_HOME="$TMP_ROOT/fda-home"
FDA_VAULT="$FDA_HOME/Documents/luna"
mkdir -p "$FDA_VAULT"
FDA_OUTSIDE_VAULT="$TMP_ROOT/fda-outside-vault"
mkdir -p "$FDA_OUTSIDE_VAULT"
run_fda() {
    local ostype="$1"; shift
    env OSTYPE="$ostype" HOME="$FDA_HOME" PIPELINE_CRONTAB="$FAKE_CRONTAB_FDA" \
        PIPELINE_BAT_DIR="$CRON_DIR_FDA" bash "$SCRIPT" "$@"
}

echo "TEST: Darwin arm warns about Full Disk Access when the vault sits under ~/Documents"
out=$(run_fda darwin23 arm --vault "$FDA_VAULT")
assert_contains "Darwin arm names the FDA requirement"        "Full Disk Access required" "$out"
assert_contains "Darwin arm names cron itself as the grantee" "/usr/sbin/cron"             "$out"
assert_contains "Darwin arm heading carries no issue number"  "Full Disk Access required:"  "$out"
assert_rc "Darwin arm FDA heading line is exactly the plain heading" "  ⚠ Full Disk Access required:" "$(grep -F -m1 'Full Disk Access required' <<<"$out")"
assert_contains "Darwin arm names the protected vault path"   "$FDA_VAULT"                 "$out"
run_fda darwin23 disarm >/dev/null 2>&1

echo "TEST: Darwin arm stays silent when the vault sits outside every TCC-protected folder"
out=$(run_fda darwin23 arm --vault "$FDA_OUTSIDE_VAULT")
assert_not_contains "Darwin arm on an unprotected vault prints no FDA warning" "Full Disk Access" "$out"
run_fda darwin23 disarm >/dev/null 2>&1

echo "TEST: non-Darwin arm on the IDENTICAL protected vault path never warns (the control)"
out=$(run_fda linux-gnu arm --vault "$FDA_VAULT")
assert_not_contains "Linux arm on the same protected path prints no FDA warning" "Full Disk Access" "$out"
run_fda linux-gnu disarm >/dev/null 2>&1

echo "TEST: job status stays out of the default folder"
assert_rc "default job status folder is unchanged (files and times)" "$DEFAULT_JOBS_BEFORE" "$(default_jobs_snapshot)"
for _job in pipeline-harvest pipeline-synthesize pipeline-health; do
    assert_contains "$_job: the fired runner wrote its status into the suite's folder" "\"job\": \"$_job\"" "$(cat "$TMP_ROOT/jobs/$_job.json" 2>/dev/null || echo MISSING)"
done

summary
