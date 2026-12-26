#!/usr/bin/env bash
# verify: fix
# evidence: With the planner and cron in one time zone, a session start planned three days ahead as a crontab entry does not launch on an earlier day, launches at the planned minute and removes its entry; a start planned within the next day launches at its time.
# mutate: scripts/handover/arm-resume.sh::-ge $((TARGET_EPOCH - 43200))
# not-shown: a real cron firing the entry, whose five fields carry no date (https://man7.org/linux/man-pages/man5/crontab.5.html), a real session, two time zones, and a real daylight-saving change
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
broke() { echo "EVIDENCE-HARNESS error: $1"; exit 2; }

cd "${EVIDENCE_REPO:-.}" || broke "no checkout"
. "$PWD/scripts/lib/prim.sh" || broke "no prim helpers"
T=$(tmpdir) || broke "mktemp"
trap 'rm -rf "$T"' EXIT

export TZ=UTC0 HEADED_ARM_CPUSLICE=off HOME="$T/home"
export HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_CONFIG_DIR="$T/conf" ARM_RESUME_DOTENV_ROOT="$T/dotenv"
export ARM_RESUME_LOG_DIR="$T/logs" SKILL_TELEMETRY_DIR="$T/telemetry" WORKER_BRIDGE_ROOT="$T/bridge"
export WORKSPACE_TRUST_CONFIG="$T/trust.json" HIMMEL_FLOW_RUNS_LEDGER="$T/flows.jsonl"
export CADENCE_USAGE_CACHE="$T/bank.json" CLAUDE_USAGE_CACHE="$T/bank.json" CLAUDE_ACCOUNT_CONFIG="$T/account.json"
export ARM_TEMP_CWD_OK=1 UNGUARDED_LAUNCH_OK=1
BIN="$T/bin" STORE="$T/cron.store" NOW="$T/now" LAUNCHED="$T/launched" HANDOVERS="$T/statedocs/handovers"
export TMPDIR="$T" HANDOVER_DIR="$HANDOVERS"
unset _ARM_CACHE_DIR
mkdir -p "$BIN" "$HOME" "$HIMMEL_CONFIG_DIR" "$ARM_RESUME_DOTENV_ROOT" "$HANDOVERS" "$T/work" || broke "mkdir"
git init -q "$T/work" || broke "git init"
git init -q "$T/statedocs" || broke "git init"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-made-up"}}' >"$CLAUDE_ACCOUNT_CONFIG"
. "$PWD/scripts/lib/fleet-slots-shield.sh" || broke "no fleet shield"
fleet_slots_shield "$T" || broke "fleet shield"
. "$PWD/scripts/lib/usage-cache-identity.sh" || broke "no usage identity"
ACCT=$(current_account_hash)

printf '#!/bin/sh\nexit 1\n' >"$BIN/at"
printf '#!/bin/sh\nexit 0\n' >"$BIN/atq"
cat >"$BIN/crontab" <<EOF
#!/bin/sh
case "\$1" in
  -l) if [ -s "$STORE" ]; then cat "$STORE"; else exit 1; fi ;;
  -)  cat > "$STORE" ;;
esac
EOF
cat >"$BIN/date" <<EOF
#!/bin/sh
if [ "\$*" = "+%s" ] && [ -s "$NOW" ]; then cat "$NOW"; else exec "$(command -v date)" "\$@"; fi
EOF
cat >"$BIN/claude" <<EOF
#!/bin/sh
if [ "\$1" = "--version" ]; then echo "2.1.296 (Claude Code)"; exit 0; fi
echo launched >> "$LAUNCHED"
EOF
chmod +x "$BIN/at" "$BIN/atq" "$BIN/crontab" "$BIN/date" "$BIN/claude" || broke "stubs"

RESET=$(( ($(date +%s) + 259200) / 60 * 60 ))
python3 -I - "$T/slot.json" "$RESET" "$ACCT" <<'PY' || broke "usage figures"
import datetime as d, json, sys
iso = lambda t: d.datetime.fromtimestamp(t, d.timezone.utc).isoformat()
reset = int(sys.argv[2])
json.dump({"five_hour": {"utilization": 0.0, "resets_at": iso(reset - 259200 + 7200)},
           "seven_day": {"utilization": 100.0, "resets_at": iso(reset)}, "account": sys.argv[3]}, open(sys.argv[1], "w"))
PY

arm() {
    local name=$1 line task; shift
    : >"$STORE"; rm -f "$LAUNCHED" "$NOW"
    printf -- '---\nsession_kind: test\nresume_cwd: %s\n---\n# made-up handover\n' "$T/work" >"$HANDOVERS/$name.md"
    env PATH="$BIN:$PATH" OSTYPE=darwin23 ARM_TERMINAL_APP=none ARM_RUNNER_DIR="$T/runners-$name" \
        RESUME_SLOT_CACHE="$T/slot.json" SLOT_MAX_AGE=0 FLEET_CAP_OK=1 ARM_WITH_LIVE_WORKERS=1 \
        bash "$PWD/scripts/handover/arm-resume.sh" --handover "$HANDOVERS/$name.md" "$@" >"$T/arm.out" 2>&1 \
        || { tail -n 20 "$T/arm.out"; broke "arm $name"; }
    line=$(grep -F '# HIMMEL-Resume-' "$STORE" | head -n 1)
    [ -n "$line" ] || broke "arm $name installed no entry"
    task=${line##*# }
    RUNNER="$T/runners-$name/$task.sh"
    AT=$(printf '%s\n' "$line" | awk '{ print ($2 * 60 + $1) * 60 }')
}
launches() { if [ -f "$LAUNCHED" ]; then grep -c launched "$LAUNCHED"; else echo 0; fi; }
entries() { grep -cF '# HIMMEL-Resume-' "$STORE" || true; }
fire() {
    printf '%s\n' "$1" >"$NOW"
    env PATH="$BIN:$PATH" /bin/sh "$RUNNER" >"$T/fire.out" 2>&1 || { tail -n 20 "$T/fire.out"; broke "the runner failed ($2)"; }
    echo "   tick $2: launches=$(launches) entries=$(entries)"
}
early() {
    fire "$1" "$2"
    [ "$(launches)" -eq 0 ] && [ "$(entries)" -eq 1 ] || fail "it did not wait for the planned day ($2)"
}

echo "1. a start planned three days ahead"
arm ahead --time smart --long-gap --force
[ "$AT" -eq "$(( RESET % 86400 ))" ] || broke "the entry does not hold the planned minute"
early "$((RESET - 172800))" "two days early"
early "$((RESET - 86400))" "one day early"
early "$((RESET - 82800))" "one day early across a spring change"
fire "$RESET" "the planned minute"
[ "$(launches)" -eq 1 ] && [ "$(entries)" -eq 0 ] || fail "it did not launch once at the planned minute"

echo "2. a tick an hour before the planned moment, as across a spring change"
arm spring --time smart --long-gap --force
fire "$((RESET - 3600))" "an hour early"
[ "$(launches)" -eq 1 ] || fail "a tick an hour early did not launch"

echo "3. a start planned within the next day"
SOON=$(( ($(date +%s) + 1800) / 60 * 60 ))
arm soon --time "$(printf '%02d:%02d' "$(( SOON % 86400 / 3600 ))" "$(( SOON % 3600 / 60 ))")"
[ "$AT" -eq "$(( SOON % 86400 ))" ] || broke "the entry does not hold the minute asked for"
fire "$SOON" "its time"
[ "$(launches)" -eq 1 ] && [ "$(entries)" -eq 0 ] || fail "it did not launch at its time"
echo "EVIDENCE-CLAIM holds"
