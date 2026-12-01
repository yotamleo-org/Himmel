#!/usr/bin/env bash
# test-bank-preflight.sh — Hermetic: fixture caches, stub producer.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$REPO/scripts/lib/usage-preflight.sh"
PASS=0; FAIL=0
W="$(mktemp -d -t bank-preflight.XXXXXX)" || exit 1
trap 'rm -rf "$W"' EXIT
cd "$W" || exit 1
unset FLEET_LAUNCH_WORKER_INTENT FLEET_LAUNCH_ATTEMPT FLEET_LAUNCH_DOC FLEET_LAUNCH_MANIFEST \
  HIMMEL_CONSOLE_LEG WORKER_SESSION_PROFILE WORKER_SESSION_DOC WORKER_SESSION_ATTEMPT_ID \
  CLAUDE_ACCOUNT_CONFIG CLAUDE_CONFIG_DIR CADENCE_USAGE_BURST_CAP
# All bank reads prune reservations, so isolate even bank-only cases.
export HIMMEL_FLEET_SLOTS="$W/fleet-slots" HIMMEL_FLEET_CAP=4 CADENCE_USAGE_LANE=native
# a launching shell that exports the 95 workaround must not move the ceiling under test.
export CADENCE_USAGE_MAX_PCT=85 CADENCE_USAGE_MAX_AGE=600

# NO_FLEET: an empty-output ps stub, isolating every bank-only case below
# from this machine's OWN running fleet (a real `ps -eo args` would count
# whatever HIMMEL-/LUNA-named sessions genuinely happen to be running here
# and could trip the fleet cap for reasons unrelated to what
# these cases test) — the fleet cap gets its own dedicated cases further
# down, with a real stub feeding FLEET_PS_CMD.
NO_FLEET="$W/no-fleet-ps.sh"; printf '%s\n' '#!/usr/bin/env bash' 'true' > "$NO_FLEET"; chmod +x "$NO_FLEET"
export CADENCE_USAGE_STATUS_CMD="$NO_FLEET"

# hermetic identity so every fixture below can stamp the SAME
# matching account hash -- this suite is about verdict logic, not identity,
# and a dedicated account-mismatch case is added separately below. A test
# further down explicitly unsets HOME for one call to cover that path; it
# uses env -u HOME on that one subshell only, so this export is unaffected.
export HOME="$W/home"; mkdir -p "$HOME"
# The fleet cap is gate policy: load_policy reads it from ~/.himmel/config.json
# and ignores the env, so pin the policy dir to this HOME and the cap to 4.
export HIMMEL_POLICY_FOLLOWS_HOME=1
set_cap() { mkdir -p "$HOME/.himmel"; printf '{"policy":{"HIMMEL_FLEET_CAP":%s}}\n' "$1" > "$HOME/.himmel/config.json"; }
with_cap() { local cap="$1" rc; shift; set_cap "$cap"; "$@"; rc=$?; set_cap 4; return "$rc"; }
set_cap 4
export USAGE_LIFT_FILE="$W/home/.himmel/state/usage-lift.json"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-bank-preflight-test"}}' > "$HOME/.claude.json"
IDLIB="$REPO/scripts/lib/usage-cache-identity.sh"
# shellcheck source=usage-cache-identity.sh
# shellcheck disable=SC1091
. "$IDLIB"
ACCT="$(current_account_hash)"
# Injects "account":"$ACCT" into a JSON object literal (every fixture below
# starts with '{'), so a single call site stamps ad-hoc JSON without every
# caller repeating the field.
stamp_account() { local body="${1:1}"; printf '{"account":"%s",%s' "$ACCT" "$body"; }

# fx <five_hour> <seven_day> [stamp] [extra_usage]: one fixture body. Used
# instead of an inline "{\"...\"}" literal, which bash 3.2 (macOS) misparses
# when nested in "$( ... )".
Q_DOT='"."'; Q_VER='"1.2.3"'
fx() {
  local ex='' st=''
  [ -n "${4:-}" ] && ex=',"extra_usage":{"utilization":'"$4"'}'
  [ -n "${3:-}" ] && st=',"primaries_refreshed_at":'"$3"
  printf '{"five_hour":{"utilization":%s},"seven_day":{"utilization":%s}%s%s}' "$1" "$2" "$ex" "$st"
}
verdict() {
  printf '%s' "$(stamp_account "$1")" > "$W/c.json"
  CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
  FLEET_PS_CMD="$NO_FLEET" \
    bash "$SUT" </dev/null 2>"$W/err.log"
}
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok - $1";
  else FAIL=$((FAIL+1)); echo "FAIL - $1: expected '$2' got '$3' (acct-hash-len=${#ACCT} sut-stderr: $(tr '\n' ' ' < "$W/err.log" 2>/dev/null | cut -c1-200))"; fi; }
NOW=$(date +%s)

check "below threshold -> PROCEED" PROCEED \
 "$(verdict "$(fx 10 20 "$NOW" "")")"
check "at threshold -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(fx 85 20 "$NOW" "")")"
check "no override: default ceiling 100 permits five_hour=99" PROCEED \
 "$(CADENCE_USAGE_MAX_PCT='' verdict "$(fx 99 20 "$NOW" "")")"
check "no override: default ceiling 100 refuses five_hour=100" 'bank-preflight: at/over 100% — skipping worker=testleg' \
 "$(CADENCE_USAGE_MAX_PCT='' verdict "$(fx 100 20 "$NOW" "")" >/dev/null; grep -o 'bank-preflight: at/over .*' "$W/err.log")"
check "explicit override 90 is honoured at five_hour=90" SKIPPED-BANK \
 "$(CADENCE_USAGE_MAX_PCT=90 verdict "$(fx 90 20 "$NOW" "")")"
check "mixed, seven_day over -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(fx 10 93 "$NOW" "")")"
check "extra_usage high, primaries low -> PROCEED" PROCEED \
 "$(verdict "$(fx 10 20 "$NOW" 99)")"
check "one primary null, other below -> PROCEED" PROCEED \
 "$(verdict "$(fx null 20 "$NOW" "")")"
check "one primary null, other over -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(fx null 91 "$NOW" "")")"
check "both primaries null -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(verdict "$(fx null null "$NOW" "")")"
check "bare dot utilization -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(verdict "$(fx "$Q_DOT" null "$NOW" "")")"
check "stamp absent -> BANK-STALE" BANK-STALE \
 "$(verdict "$(fx 10 20 "" "")")"
check "non-numeric max age -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(CADENCE_USAGE_MAX_AGE=abc verdict "$(fx 10 20 "$NOW" "")")"
check "non-numeric max pct -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(CADENCE_USAGE_MAX_PCT=abc verdict "$(fx 10 20 "$NOW" "")")"
check "valid max age, stamp too old -> BANK-STALE" BANK-STALE \
 "$(CADENCE_USAGE_MAX_AGE=600 verdict "$(fx 10 20 $((NOW-99999)) "")")"
check "non-integer stamp -> BANK-STALE" BANK-STALE \
 "$(verdict "$(fx 10 20 "$Q_VER" "")")"
# CADENCE_USAGE_LEDGER is required here too — without it the SUT falls back to
# its default and this "hermetic" suite appends a row outside $W on every run.
check "missing cache -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(CADENCE_USAGE_CACHE="$W/gone.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>/dev/null)"

# a cache stamped for a different account is distrusted exactly
# like a missing one -- the number is never attributed to this session.
printf '%s' "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20},\"primaries_refreshed_at\":$NOW,\"account\":\"deadbeefdeadbeef\"}" > "$W/mismatch.json"
mismatch_out=$(CADENCE_USAGE_CACHE="$W/mismatch.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>"$W/mismatch.err")
check "account-mismatched cache -> BANK-UNKNOWN" BANK-UNKNOWN "$mismatch_out"
if grep -q 'account does not match' "$W/mismatch.err"; then
  PASS=$((PASS+1)); echo "ok - account mismatch surfaces the reason on stderr"
else
  FAIL=$((FAIL+1)); echo "FAIL - no account-mismatch reason on stderr"
fi

mkdir -p "$W/cfg-a" "$W/cfg-b" "$W/loggedout"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-config-dir-a"}}' > "$W/cfg-a/.claude.json"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-config-dir-b"}}' > "$W/cfg-b/.claude.json"
cp -R "$W/home/.himmel" "$W/loggedout/.himmel"
ACCT_A="$(current_account_hash "$W/cfg-a/.claude.json")"
printf '{"five_hour":{"utilization":10},"seven_day":{"utilization":20},"primaries_refreshed_at":%s,"account":"%s"}' "$NOW" "$ACCT_A" > "$W/cfg-a-cache.json"
cfg_verdict() {
  CADENCE_USAGE_CACHE="$W/cfg-a-cache.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
  FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>"$W/err.log"
}
check "config dir matches cache, default home logged out -> PROCEED" PROCEED \
 "$(HOME="$W/loggedout" CLAUDE_CONFIG_DIR="$W/cfg-a" cfg_verdict)"
check "config dir matches cache, default home on another account -> PROCEED" PROCEED \
 "$(CLAUDE_CONFIG_DIR="$W/cfg-a" cfg_verdict)"
mkdir -p "$W/cfg-empty" || exit 1
check "config dir without a .claude.json keeps the default home's account -> PROCEED" PROCEED \
 "$(CLAUDE_CONFIG_DIR="$W/cfg-empty" verdict "$(fx 10 20 "$NOW" "")")"
check "config dir without a .claude.json still checks the default account -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(CLAUDE_CONFIG_DIR="$W/cfg-empty" cfg_verdict)"
check "an empty CLAUDE_CONFIG_DIR keeps the default home's account -> PROCEED" PROCEED \
 "$(CLAUDE_CONFIG_DIR='' verdict "$(fx 10 20 "$NOW" "")")"
check "config dir on another account than the cache -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(CLAUDE_CONFIG_DIR="$W/cfg-b" cfg_verdict)"
check "explicit CLAUDE_ACCOUNT_CONFIG wins over CLAUDE_CONFIG_DIR -> PROCEED" PROCEED \
 "$(CLAUDE_ACCOUNT_CONFIG="$W/cfg-a/.claude.json" CLAUDE_CONFIG_DIR="$W/cfg-b" cfg_verdict)"
check "explicit CLAUDE_ACCOUNT_CONFIG wins over a matching CLAUDE_CONFIG_DIR -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(CLAUDE_ACCOUNT_CONFIG="$W/cfg-b/.claude.json" CLAUDE_CONFIG_DIR="$W/cfg-a" cfg_verdict)"

home_unset_out=$(env -u HOME CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_CACHE="$W/gone-home.json" \
  CADENCE_USAGE_SKIP_REFRESH=1 FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>/dev/null)
home_unset_rc=$?
case "$home_unset_out" in
  PROCEED|SKIPPED-BANK|BANK-STALE|BANK-UNKNOWN) home_unset_token=true ;;
  *) home_unset_token=false ;;
esac
if [ "$home_unset_rc" -eq 0 ] && [ "$home_unset_token" = true ]; then
  PASS=$((PASS+1)); echo "ok - HOME unset still yields a verdict"
else
  FAIL=$((FAIL+1)); echo "FAIL - HOME unset returned rc=$home_unset_rc output='$home_unset_out'"
fi

# Ledger row written
if grep -q '"verdict":"PROCEED"' "$W/ledger.jsonl" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - ledger row written"
else
  FAIL=$((FAIL+1)); echo "FAIL - no ledger row"
fi

# Ledger preserves whether the verdict used one primary or both.
rm -f "$W/ledger.jsonl"
verdict "{\"five_hour\":{\"utilization\":null},\"seven_day\":{\"utilization\":20},\"primaries_refreshed_at\":$NOW}" >/dev/null
single_degraded=false; grep -q '"degraded":true' "$W/ledger.jsonl" && single_degraded=true
rm -f "$W/ledger.jsonl"
verdict "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20},\"primaries_refreshed_at\":$NOW}" >/dev/null
two_healthy=false; grep -q '"degraded":false' "$W/ledger.jsonl" && two_healthy=true
if [ "$single_degraded" = true ] && [ "$two_healthy" = true ]; then
  PASS=$((PASS+1)); echo "ok - ledger records degraded state"
else
  FAIL=$((FAIL+1)); echo "FAIL - ledger does not record degraded state"
fi

# Zero usable primaries is total blindness: the row must say degraded:true, not look healthy.
rm -f "$W/ledger.jsonl"
blind_out="$(verdict "$(fx null null "$NOW" "")")"
check "zero usable primaries -> BANK-UNKNOWN" BANK-UNKNOWN "$blind_out"
blind_degraded=false; grep -q '"verdict":"BANK-UNKNOWN".*"degraded":true' "$W/ledger.jsonl" && blind_degraded=true
check "zero-usable BANK-UNKNOWN row logs degraded:true" true "$blind_degraded"

# A non-numeric primary must not reach the ledger row raw (a quote or brace in
# the cache JSON would make the line invalid JSONL for every ledger reader).
rm -f "$W/ledger.jsonl"
bad_out=$(verdict "{\"five_hour\":{\"utilization\":55},\"seven_day\":{\"utilization\":\"5\\\"}x\"},\"primaries_refreshed_at\":$NOW}")
check "non-numeric seven_day -> BANK-UNKNOWN (malformed primary refuses)" BANK-UNKNOWN "$bad_out"
check "non-numeric seven_day -> ledger row is valid JSON" true "$(tail -1 "$W/ledger.jsonl" | jq -e . >/dev/null 2>&1 && echo true || echo false)"
check "non-numeric seven_day -> numeric five_hour kept" 55 "$(tail -1 "$W/ledger.jsonl" | jq -r '.five_hour' 2>/dev/null)"

# The mirror case: a hostile FIVE_HOUR with a numeric seven_day. emit() blanks a
# non-numeric fh; without that the quote or brace lands raw in the row.
rm -f "$W/ledger.jsonl"
fh_bad_out=$(verdict "{\"five_hour\":{\"utilization\":\"5\\\"}x\"},\"seven_day\":{\"utilization\":30},\"primaries_refreshed_at\":$NOW}")
check "quote+brace five_hour -> BANK-UNKNOWN (malformed primary refuses)" BANK-UNKNOWN "$fh_bad_out"
check "quote+brace five_hour -> ledger row is valid JSON" true "$(tail -1 "$W/ledger.jsonl" | jq -e . >/dev/null 2>&1 && echo true || echo false)"
check "quote+brace five_hour -> five_hour blanked in the row" "" "$(tail -1 "$W/ledger.jsonl" | jq -r '.five_hour' 2>/dev/null)"
check "quote+brace five_hour -> numeric seven_day kept" 30 "$(tail -1 "$W/ledger.jsonl" | jq -r '.seven_day' 2>/dev/null)"
# Numeric-looking with trailing junk must be blanked too, not passed through.
rm -f "$W/ledger.jsonl"
fh_junk_out=$(verdict "{\"five_hour\":{\"utilization\":\"55abc\"},\"seven_day\":{\"utilization\":30},\"primaries_refreshed_at\":$NOW}")
check "numeric five_hour with trailing junk -> BANK-UNKNOWN" BANK-UNKNOWN "$fh_junk_out"
check "numeric five_hour with trailing junk -> ledger row is valid JSON" true "$(tail -1 "$W/ledger.jsonl" | jq -e . >/dev/null 2>&1 && echo true || echo false)"
check "numeric five_hour with trailing junk -> five_hour blanked in the row" "" "$(tail -1 "$W/ledger.jsonl" | jq -r '.five_hour' 2>/dev/null)"
check "numeric five_hour with trailing junk -> numeric seven_day kept" 30 "$(tail -1 "$W/ledger.jsonl" | jq -r '.seven_day' 2>/dev/null)"

# A newline inside a utilization STRING must not shift later
# lines into sd/xu/stamp. five_hour "10\n10" would otherwise forge sd=10 and
# hide the real, spent seven_day=95.
# The stamp is fresh so a forged shift would PROCEED; the ledger row proves the
# real seven_day=95 was read, not a forged one.
rm -f "$W/ledger.jsonl"
nl_out=$(verdict "{\"five_hour\":{\"utilization\":\"10\\n10\\n\\n$NOW\"},\"seven_day\":{\"utilization\":95},\"primaries_refreshed_at\":$NOW}")
check "newline in five_hour string cannot forge sd+stamp -> BANK-UNKNOWN" BANK-UNKNOWN "$nl_out"
check "newline in five_hour string -> real seven_day=95 was read" 95 "$(tail -1 "$W/ledger.jsonl" | jq -r '.seven_day' 2>/dev/null)"
# ...and a newline in seven_day must not forge the stamp (xu/stamp shift).
rm -f "$W/ledger.jsonl"
nl_stamp_out=$(verdict "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":\"20\\n\\n$NOW\"},\"primaries_refreshed_at\":1}")
check "newline in seven_day string cannot forge stamp -> BANK-UNKNOWN" BANK-UNKNOWN "$nl_stamp_out"
check "newline in seven_day string -> real five_hour=10 was read" 10 "$(tail -1 "$W/ledger.jsonl" | jq -r '.five_hour' 2>/dev/null)"
# One malformed primary must not let the other carry the verdict alone.
check "malformed five_hour, healthy seven_day -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(verdict "{\"five_hour\":{\"utilization\":\"95\\n\"},\"seven_day\":{\"utilization\":10},\"primaries_refreshed_at\":$NOW}")"
# A 20-digit stamp wraps in $((10#...)): 2^64 + NOW would read as NOW.
WRAP_STAMP=$(python3 -c "print(2**64 + $NOW)")
check "oversized stamp (wraps to now) -> BANK-STALE" BANK-STALE \
 "$(verdict "$(fx 10 20 "$WRAP_STAMP" "")")"
# A non-UTF-8 byte in WORKER must not give a strict-invalid ledger row.
rm -f "$W/ledger.jsonl"
printf '%s' "$(stamp_account "$(fx 10 20 "$NOW")")" > "$W/c.json"
CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" \
  CADENCE_USAGE_WORKER="$(printf 'worker\377x')" FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null >/dev/null 2>&1
# jq silently repairs invalid UTF-8, so decode strictly. Positive control: the
# same decoder must reject a raw invalid byte.
strict_utf8() { python3 -I -c 'import sys; sys.stdin.buffer.read().decode("utf-8")' < "$1" >/dev/null 2>&1 && echo true || echo false; }
printf 'worker\377x\n' > "$W/badbyte.txt"
check "strict decoder rejects a raw invalid byte (control)" false "$(strict_utf8 "$W/badbyte.txt")"
check "non-UTF-8 WORKER -> ledger row is strict-valid UTF-8" true "$(strict_utf8 "$W/ledger.jsonl")"

future=$(( $(date +%s) + 86400 ))
printf '%s' "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20},\"primaries_refreshed_at\":$future,\"account\":\"$ACCT\"}" > "$W/c.json"
future_out=$(CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" FLEET_PS_CMD="$NO_FLEET" bash "$SUT" 2>/dev/null || true)
if [ "$future_out" = "BANK-STALE" ]; then
  PASS=$((PASS+1)); echo "ok - future-dated stamp is stale"
else
  FAIL=$((FAIL+1)); echo "FAIL - future-dated stamp did not yield BANK-STALE"
fi

# Held-open stdin via a FIFO, refresh ENABLED against a stub producer that reads
# stdin. A FIFO opened read-write never EOFs and has no writer to wait on, so a
# correct SUT returns at once and only a blocked one pays the timeout. This
# replaces `sleep N | timeout M`: sleep itself bounds stdin, so no timeout value
# can distinguish a correct SUT from one blocked on stdin. The watchdog is
# bash 3.2-compatible; GNU timeout is absent on macOS and Windows timeout.exe
# has incompatible semantics.
watchdog_after_25s() {
  local watched_pid="$1" sleeper_pid
  sleep 25 &
  sleeper_pid=$!
  trap 'kill "$sleeper_pid" 2>/dev/null; wait "$sleeper_pid" 2>/dev/null; exit 0' TERM INT
  wait "$sleeper_pid"
  kill -TERM "-$watched_pid" 2>/dev/null
}

stub="$W/prod.sh"; printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' > "$stub"; chmod +x "$stub"
printf '%s' "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20},\"primaries_refreshed_at\":$NOW,\"account\":\"$ACCT\"}" > "$W/c.json"
# Monitor mode gives the SUT a dedicated process group so the watchdog also
# terminates a blocked producer descendant, not just its waiting parent shell.
set -m
if mkfifo "$W/fifo" 2>/dev/null; then
  exec 3<>"$W/fifo"
  CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_PRODUCER="$stub" FLEET_PS_CMD="$NO_FLEET" \
    CADENCE_USAGE_LEDGER="$W/ledger.jsonl" bash "$SUT" <&3 >/dev/null 2>&1 &
  sut_pid=$!
else
  # Fallback where mkfifo is unavailable: keep stdin open with a separate holder.
  (
    set +m
    exec 4< <(sleep 60)
    holder_pid=$!
    CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_PRODUCER="$stub" FLEET_PS_CMD="$NO_FLEET" \
      CADENCE_USAGE_LEDGER="$W/ledger.jsonl" bash "$SUT" <&4 >/dev/null 2>&1
    rc=$?
    exec 4<&-
    kill "$holder_pid" 2>/dev/null || true
    wait "$holder_pid" 2>/dev/null || true
    exit "$rc"
  ) &
  sut_pid=$!
fi
set +m
watchdog_after_25s "$sut_pid" &
watchdog_pid=$!
if wait "$sut_pid"; then rc=0; else rc=$?; fi
kill "$watchdog_pid" 2>/dev/null || true
wait "$watchdog_pid" 2>/dev/null || true
[ -e "$W/fifo" ] && exec 3>&-
if [ "$rc" -eq 0 ]; then PASS=$((PASS+1)); echo "ok - does not block on held-open stdin"
else FAIL=$((FAIL+1)); echo "FAIL - blocked on held-open stdin (missing </dev/null?)"; fi

# --- fleet-size cap --------------------------------------------
# mk_ps_stub <dir> <pid>:<comm>:<argv-line>... - writes a FLEET_PS_CMD stub
# (matching the real `ps -eo pid=,args=` default: headerless "PID ARGV"
# lines) AND a FLEET_PROC fixture tree with one comm file per pid, so the
# codex-3 comm-confirmation step below has something real to read. <comm>
# is settable PER ENTRY so a case can plant a non-claude WRAPPER (e.g.
# konsole) whose own argv happens to embed the claude invocation as text,
# without it being counted twice (codex-3 review finding).
mk_ps_stub() {
  local dir="$1"; shift
  mkdir -p "$dir/proc"
  local data="$dir/ps.data" entry pid comm argv
  : > "$data"
  for entry in "$@"; do
    pid="${entry%%:*}"; entry="${entry#*:}"
    comm="${entry%%:*}"; argv="${entry#*:}"
    printf '%s %s\n' "$pid" "$argv" >> "$data"
    mkdir -p "$dir/proc/$pid"
    printf '%s' "$comm" > "$dir/proc/$pid/comm"
  done
  printf '%s\n' '#!/usr/bin/env bash' "cat '$data'" > "$dir/ps"
  chmod +x "$dir/ps"
}

HEALTHY_CACHE="{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20},\"primaries_refreshed_at\":$NOW,\"account\":\"$ACCT\"}"

# fleet_verdict <ps-stub-dir> [extra env assignments...] - same shape as
# verdict(), but with FLEET_PS_CMD/FLEET_PROC pointed at the given stub
# fixture instead of NO_FLEET, and a healthy cache (these cases test the
# fleet gate, not the bank thresholds it runs ahead of).
# codex-3 (CR review, 4th panel round, Suggestion): `env "$@" ... VAR=val
# bash "$SUT"` only ADDS/overrides vars, it does not clear the rest of the
# inherited environment - a launching shell that already has FLEET_CAP_OK
# set (plausible: an operator debugging a fleet refusal) would silently
# bypass every ordinary refusal case below, unless a case's own "$@"
# happens to override it. Default it to unset here, BEFORE "$@" is
# applied, so only a case that explicitly asks for the bypass gets it.
# These cases simulate an actual ARM attempt, so
# CADENCE_USAGE_LAUNCH defaults on via the FLEET_VERDICT_LAUNCH shell
# variable (bash's prefix-assignment-to-function scoping - visible inside
# fleet_verdict, restored after) rather than an env "$@" override, since
# env's own -u/NAME=VALUE parsing requires every -u option to precede every
# assignment and this helper already emits CADENCE_USAGE_CACHE=... etc. The
# launch-intent gate itself gets its own dedicated case further below, via
# `FLEET_VERDICT_LAUNCH= fleet_verdict ...`.
fleet_verdict() {
  local dir="$1"; shift
  printf '%s' "$HEALTHY_CACHE" > "$W/c.json"
  # a FRESH slot dir per call - these cases share the fixed
  # CADENCE_USAGE_WORKER=testleg name and run under cap (creating a reservation)
  # repeatedly; a shared/real slot dir would carry a reservation from one
  # call into the next call's "duplicate" refusal, and would pollute this
  # machine's real fleet slots besides.
  # An unchecked mktemp failure here
  # left HIMMEL_FLEET_SLOTS empty, and usage-preflight.sh's own
  # `${HIMMEL_FLEET_SLOTS:-default}` treats a set-but-empty var the same as
  # unset — silently falling BACK to this machine's real fleet slot dir,
  # exactly the pollution this fresh-per-call dir exists to avoid. Fail loud
  # instead.
  local _slots
  _slots="$(mktemp -d "$W/slots.XXXXXX")" || { echo "fleet_verdict: mktemp -d failed" >&2; return 1; }
  env -u FLEET_CAP_OK "$@" CADENCE_USAGE_LAUNCH="${FLEET_VERDICT_LAUNCH-1}" \
    CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
    CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
    FLEET_PS_CMD="$dir/ps" FLEET_PROC="$dir/proc" \
    HIMMEL_FLEET_SLOTS="$_slots" \
    bash -o pipefail "$SUT" </dev/null 2>"$W/err.log"
}

# 4 fake workers, cap 4 (n >= CAP) -> SKIPPED-FLEET.
p4="$W/ps4"; mk_ps_stub "$p4" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-1002-worker load doc' \
  '9004:claude:--model claude-opus-5 -n HIMMEL-1003-worker load doc'
check "4 workers, cap=4 -> SKIPPED-FLEET" SKIPPED-FLEET \
  "$(fleet_verdict "$p4" HIMMEL_FLEET_CAP=4)"

# 3 fake workers, cap 4 (n < CAP) -> falls through to the (healthy) bank check.
p3="$W/ps3"; mk_ps_stub "$p3" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n LUNA-2000-worker load doc'
check "3 workers (HIMMEL+LUNA), cap=4 -> PROCEED" PROCEED \
  "$(fleet_verdict "$p3" HIMMEL_FLEET_CAP=4)"

# Same 4-worker fixture as the first case, but FLEET_CAP_OK=1 bypasses the cap.
check "4 workers, cap=4, FLEET_CAP_OK=1 -> PROCEED (bypass)" PROCEED \
  "$(fleet_verdict "$p4" HIMMEL_FLEET_CAP=4 FLEET_CAP_OK=1)"

# Chiefs are not workers: 3 real workers + 1 chief named -console (named to collide on prefix
# if the exclusion were substring-only) still counts as 3, under cap 4.
pconsole="$W/psconsole"; mk_ps_stub "$pconsole" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-1002-worker load doc' \
  '9004:claude:--model claude-opus-5 -n HIMMEL-nextleg-2026-09-05V-console load doc'
check "3 workers + 1 console-named chief, cap=4 -> PROCEED (console excluded)" PROCEED \
  "$(fleet_verdict "$pconsole" HIMMEL_FLEET_CAP=4)"

# A chief (-n name ends -chief) is excluded the same way.
pchief="$W/pschief"; mk_ps_stub "$pchief" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-1002-worker load doc' \
  '9004:claude:--model claude-opus-5 -n HIMMEL-nextleg-2026-10-25A-roadmap-chief load doc'
check "3 workers + 1 chief, cap=4 -> PROCEED (chief excluded)" PROCEED \
  "$(fleet_verdict "$pchief" HIMMEL_FLEET_CAP=4)"

# Only a name ENDING -console or -chief is excluded: a worker whose slug merely
# contains -chief- or -console- still counts toward the cap.
pslug="$W/psslug"; mk_ps_stub "$pslug" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-7600-N3001-chief-handoff-2026-10-26 load doc' \
  '9004:claude:--model claude-opus-5 -n HIMMEL-7601-N3002-console-wait-fix-2026-10-26 load doc'
check "2 workers + 2 workers with chief/console in the slug, cap=4 -> SKIPPED-FLEET" SKIPPED-FLEET \
  "$(fleet_verdict "$pslug" HIMMEL_FLEET_CAP=4)"

# HIMMEL_FLEET_CAP is configurable: the same 3-worker fixture trips a cap of 2.
check "3 workers, cap=2 (HIMMEL_FLEET_CAP override) -> SKIPPED-FLEET" SKIPPED-FLEET \
  "$(with_cap 2 fleet_verdict "$p3")"

# The cap is gate policy: an exported HIMMEL_FLEET_CAP cannot lower or raise it,
# and a config.json that cannot be parsed keeps the default 4.
check "3 workers, config cap=4, env HIMMEL_FLEET_CAP=2 -> PROCEED (env ignored)" PROCEED \
  "$(fleet_verdict "$p3" HIMMEL_FLEET_CAP=2)"
check "4 workers, config cap=4, env HIMMEL_FLEET_CAP=50 -> SKIPPED-FLEET (env ignored)" SKIPPED-FLEET \
  "$(fleet_verdict "$p4" HIMMEL_FLEET_CAP=50)"
printf '{' > "$HOME/.himmel/config.json"
check "4 workers, unparseable config.json, env HIMMEL_FLEET_CAP=50 -> SKIPPED-FLEET (default 4)" SKIPPED-FLEET \
  "$(fleet_verdict "$p4" HIMMEL_FLEET_CAP=50)"
set_cap 4

# FLEET n/CAP is printed on EVERY call, including a PROCEED (below cap).
# The line now names the lane breakdown too - p3's fixture has
# no environ files (mk_ps_stub only writes comm), so every candidate falls
# back to "native" (the safe default for an unreadable/missing environ).
fleet_verdict "$p3" HIMMEL_FLEET_CAP=4 >/dev/null
if grep -q 'FLEET native=3 claudex=0 openrouter=0 reserved=0 total=3/4' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - FLEET n/CAP printed on a PROCEED call"
else
  FAIL=$((FAIL+1)); echo "FAIL - FLEET n/CAP not printed on a PROCEED call"
fi

# a claudex candidate (CLAUDEX_LANE_OK=1 in its own
# /proc/<pid>/environ) is named separately from native ones in the FLEET
# line - mk_ps_stub_environ below extends mk_ps_stub with a per-entry
# environ file so this can be asserted directly.
mk_ps_stub_environ() {
  local dir="$1"; shift
  mkdir -p "$dir/proc"
  local data="$dir/ps.data" entry pid comm argv env_body
  : > "$data"
  for entry in "$@"; do
    pid="${entry%%:*}"; entry="${entry#*:}"
    comm="${entry%%:*}"; entry="${entry#*:}"
    env_body="${entry%%:*}"; argv="${entry#*:}"
    printf '%s %s\n' "$pid" "$argv" >> "$data"
    mkdir -p "$dir/proc/$pid"
    printf '%s' "$comm" > "$dir/proc/$pid/comm"
    printf '%s' "$env_body" | tr ',' '\0' > "$dir/proc/$pid/environ"
  done
  printf '%s\n' '#!/usr/bin/env bash' "cat '$data'" > "$dir/ps"
  chmod +x "$dir/ps"
}
pclaudex="$W/psclaudex"; mk_ps_stub_environ "$pclaudex" \
  '9001:claude:HOME=/home/x,CLAUDEX_LANE_OK=1:--model gpt-6.1-sol -n HIMMEL-1000-worker load doc' \
  '9002:claude:HOME=/home/x:--model claude-opus-5 -n HIMMEL-1001-worker load doc'
fleet_verdict "$pclaudex" HIMMEL_FLEET_CAP=4 >/dev/null
if grep -q 'FLEET native=1 claudex=1 openrouter=0 reserved=0 total=2/4' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - claudex candidate named separately in the FLEET line"
else
  FAIL=$((FAIL+1)); echo "FAIL - claudex candidate not named separately in the FLEET line"
fi

# explicit pipefail mode plus a large environ catches an early
# grep exit closing tr's pipe before the producer has drained the input.
# Production defaults to set -u only; fleet_verdict deliberately opts in.
plarge="$W/pslarge"; mk_ps_stub_environ "$plarge" \
  '9001:claude:CLAUDEX_LANE_OK=1:--model gpt-6.1-sol -n HIMMEL-1000-worker load doc' \
  '9002:claude:WORKER_SESSION_LANE=openrouter:--model sonnet -n HIMMEL-1001-worker load doc'
for pid in 9001 9002; do
  awk 'BEGIN { for (i=0;i<32768;i++) printf "%cFILLER_%d=padding-padding-padding", 0, i }' >> "$plarge/proc/$pid/environ"
done
fleet_verdict "$plarge" HIMMEL_FLEET_CAP=4 >/dev/null
if grep -q 'FLEET native=0 claudex=1 openrouter=1 reserved=0 total=2/4' "$W/err.log"; then
  PASS=$((PASS+1)); echo "ok - pipefail keeps both lane labels with a large environ"
else
  FAIL=$((FAIL+1)); echo "FAIL - pipefail mislabels lanes with a large environ"
fi

# codex-1 (CR review): a session with NO argument between "claude" and "-n"
# (e.g. `claude -n some-worker ...`) must still be counted - the old
# `claude .* -n ...` pattern required TWO separate whitespace runs and
# silently missed this shape, undercounting the fleet.
pminimal="$W/psminimal"; mk_ps_stub "$pminimal" \
  '9001:claude:-n HIMMEL-1000-worker load doc' \
  '9002:claude:-n HIMMEL-1001-worker load doc' \
  '9003:claude:-n HIMMEL-1002-worker load doc' \
  '9004:claude:-n HIMMEL-1003-worker load doc'
check "4 workers with NO args before -n, cap=4 -> SKIPPED-FLEET (codex-1)" SKIPPED-FLEET \
  "$(fleet_verdict "$pminimal" HIMMEL_FLEET_CAP=4)"

# codex-3 (CR review): a WRAPPER process (e.g. konsole, comm != claude)
# whose own argv EMBEDS the claude invocation it launched as literal text
# must not be counted ALONGSIDE the real claude child it wraps - that would
# double-count ONE worker (some-worker here) as two. pid 9001 is konsole
# wrapping some-worker (its argv embeds the full claude command as
# text, same shape headed-arm.sh launches with); pid 9002 is the REAL
# claude child for that SAME worker; pid 9003 is a second, distinct real worker.
# Two genuine workers total. cap=3 differentiates: the FIXED (comm-filtered)
# count is 2 -> PROCEED; the OLD buggy (argv-text-only) count would have
# been 3 (double-counting 9001+9002 as separate workers) -> SKIPPED-FLEET.
pwrapper="$W/pswrapper"; mk_ps_stub "$pwrapper" \
  '9001:konsole:--workdir /repo -e env -u X claude --model claude-opus-5 -n HIMMEL-1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-1000-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-1001-worker load doc'
check "wrapper + its real child count as ONE worker, cap=3 -> PROCEED (comm-filtered, codex-3)" PROCEED \
  "$(with_cap 3 fleet_verdict "$pwrapper")"

# codex-2 (CR review, 2nd panel round): a host with NO usable procfs at
# FLEET_PROC must not silently report fleet_n=0 forever (which would
# NEVER enforce the cap there) - it falls back to argv-only matching
# instead. Reuses the wrapper fixture: WITHOUT comm confirmation the
# konsole wrapper line (9001) counts alongside its own real child (9002),
# so the fallback count is 3 (not the comm-filtered 2 case "wrapper..."
# above asserts) - cap=3 still trips SKIPPED-FLEET, proving the cap keeps
# enforcing (less precisely) rather than silently going permanently dark.
fleet_verdict_no_procfs() {
  local dir="$1"; shift
  printf '%s' "$HEALTHY_CACHE" > "$W/c.json"
  # CodeRabbit finding: this helper is a separate function from
  # fleet_verdict() and needs the SAME FLEET_CAP_OK isolation - a
  # launching shell that already has it set would silently make this
  # helper's own refusal cases pass through the bypass branch instead of
  # exercising the fallback logic they are meant to test.
  local _slots
  _slots="$(mktemp -d "$W/slots.XXXXXX")" || { echo "fleet_verdict_no_procfs: mktemp -d failed" >&2; return 1; }
  env -u FLEET_CAP_OK "$@" CADENCE_USAGE_LAUNCH="${FLEET_VERDICT_LAUNCH-1}" \
    CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
    CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
    FLEET_PS_CMD="$dir/ps" FLEET_PROC="$dir/no-such-proc-dir" \
    HIMMEL_FLEET_SLOTS="$_slots" \
    bash "$SUT" </dev/null 2>"$W/err.log"
}
check "no procfs at FLEET_PROC, cap=3 -> SKIPPED-FLEET (argv-only fallback, codex-2)" SKIPPED-FLEET \
  "$(with_cap 3 fleet_verdict_no_procfs "$pwrapper")"
if grep -q 'comm unreadable for at least one fleet candidate' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - no-procfs fallback logs the degradation loudly"
else
  FAIL=$((FAIL+1)); echo "FAIL - no-procfs fallback did not log the degradation"
fi

# codex-2 (CR review, 3rd panel round): the procfs ROOT existing does not
# establish that an INDIVIDUAL candidate's own comm file is readable (a
# partial/unsupported procfs, or the pid already exited) - decide per
# candidate, not once for the whole host. pid 9003's comm file is
# deliberately absent even though $dir/proc itself exists (unlike the
# no-procfs case above, which points FLEET_PROC at a directory that does
# not exist at all); the fallback must still count it. 2 workers with a
# readable comm (9001, 9002) + 1 with an unreadable one (9003, counted via
# the argv fallback) = 3 -> cap=3 trips SKIPPED-FLEET.
ppartial="$W/pspartial"; mk_ps_stub "$ppartial" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-1002-worker load doc'
rm -f "$ppartial/proc/9003/comm"
check "readable procfs root, one unreadable comm file, cap=3 -> SKIPPED-FLEET (per-candidate fallback, codex-2 round 3)" SKIPPED-FLEET \
  "$(with_cap 3 fleet_verdict "$ppartial")"

# codex-3 (CR review, 3rd panel round): a FAILED census command (ps
# missing, an unsupported FLEET_PS_CMD) must not be indistinguishable from
# "genuinely zero matching processes" - both would otherwise produce empty
# output and silently permit every launch. A non-zero exit refuses
# (SKIPPED-FLEET) rather than reading as a clean, empty fleet.
pbroken="$W/psbroken"; mkdir -p "$pbroken"
printf '%s\n' '#!/usr/bin/env bash' 'echo "ps: command not found" >&2' 'exit 127' > "$pbroken/ps"
chmod +x "$pbroken/ps"
check "census command fails (rc=127), cap=4 -> SKIPPED-FLEET (fail-safe, codex-3 round 3)" SKIPPED-FLEET \
  "$(fleet_verdict "$pbroken" HIMMEL_FLEET_CAP=4)"
if grep -q 'fleet process census failed' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - failed census logs the reason loudly"
else
  FAIL=$((FAIL+1)); echo "FAIL - failed census did not log the reason"
fi

# codex-2 (CR review, 4th panel round, Suggestion): FLEET_CAP_OK=1 must
# recover a launch on a broken/unsupported census too - the override is
# not reachable only on the ordinary at/over-cap path.
check "census command fails, FLEET_CAP_OK=1 -> PROCEED (bypass reaches the census-failure path too, codex-2 round 4)" PROCEED \
  "$(fleet_verdict "$pbroken" HIMMEL_FLEET_CAP=4 FLEET_CAP_OK=1)"

# codex-3 (CR review, 2nd panel round, Suggestion): FLEET_CAP_OK=0 must
# NOT bypass the cap - only the exact value "1" does.
check "4 workers, cap=4, FLEET_CAP_OK=0 -> SKIPPED-FLEET (exact-match bypass)" SKIPPED-FLEET \
  "$(fleet_verdict "$p4" HIMMEL_FLEET_CAP=4 FLEET_CAP_OK=0)"

# --- the fleet cap's REFUSAL requires declared launch intent --
# Same over-cap fixture as "4 workers, cap=4 -> SKIPPED-FLEET" above, but with
# CADENCE_USAGE_LAUNCH explicitly unset (FLEET_VERDICT_LAUNCH= overrides
# fleet_verdict()'s own default-on) - a plain bank READ, e.g. hermes-
# critic.sh's /pr-check pass or a statusline probe, must never be refused
# by a cap meant to gate NEW arms, not reads.
# shellcheck disable=SC1007  # deliberate empty-string prefix assignment, not a typo'd `VAR =`
check "4 workers, cap=4, no CADENCE_USAGE_LAUNCH -> PROCEED (read-only, not refused)" PROCEED \
  "$(FLEET_VERDICT_LAUNCH= fleet_verdict "$p4" HIMMEL_FLEET_CAP=4)"

# The informational FLEET line still prints on a plain read - only the
# refusal is gated, never the visibility.
# shellcheck disable=SC1007  # deliberate empty-string prefix assignment, not a typo'd `VAR =`
FLEET_VERDICT_LAUNCH= fleet_verdict "$p4" HIMMEL_FLEET_CAP=4 >/dev/null
if grep -q 'FLEET native=4 claudex=0 openrouter=0 reserved=0 total=4/4' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - a plain read still prints the FLEET line"
else
  FAIL=$((FAIL+1)); echo "FAIL - a plain read suppressed the FLEET line"
fi

# --- CADENCE_USAGE_LANE=claudex parks on the codex bank -------
# claudex_verdict <status-stub-output> - same shape as verdict(), but with
# CADENCE_USAGE_LANE=claudex and CADENCE_USAGE_STATUS_CMD pointed at a stub
# that just echoes the given line (mirroring scripts/lanes/usage-status.ts's
# own "<lane> <state> <detail>" stdout contract). NO_FLEET keeps this
# isolated from the fleet gate, which runs first regardless of lane.
claudex_verdict() {
  local status_line="$1"
  local stub="$W/claudex-status.sh"
  printf '%s\n' '#!/usr/bin/env bash' "printf '%s\n' '$status_line'" > "$stub"
  chmod +x "$stub"
  printf '%s' "$HEALTHY_CACHE" > "$W/c.json"
  CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
  FLEET_PS_CMD="$NO_FLEET" CADENCE_USAGE_LANE=claudex CADENCE_USAGE_STATUS_CMD="$stub" \
    bash "$SUT" </dev/null 2>"$W/err.log"
}

check "claudex lane, codex bank funded -> PROCEED" PROCEED \
  "$(claudex_verdict "claudex funded measured weekly used=10% free=90%")"
check "claudex lane, codex bank spent -> SKIPPED-BANK (parks on the codex bank, never the Claude check)" SKIPPED-BANK \
  "$(claudex_verdict "claudex spent measured weekly used=99% free=1%")"
check "claudex lane, codex bank unknown -> PROCEED (WARN, never refuses on an unmeasurable claudex bank)" PROCEED \
  "$(claudex_verdict "claudex unknown unmeasurable reason=probe-failure")"
if grep -q 'claudex lane state unmeasurable/unknown' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - unmeasurable claudex bank WARNs by name"
else
  FAIL=$((FAIL+1)); echo "FAIL - unmeasurable claudex bank did not WARN by name"
fi

# A missing/empty status line (e.g. the probe crashed outright, usage-status.ts
# itself errored) must fall to the SAME unknown/WARN/PROCEED path, never a
# crash or a false refusal.
check "claudex lane, status command produces nothing -> PROCEED (WARN)" PROCEED \
  "$(claudex_verdict "")"

# native lane (the default) is completely unaffected by CADENCE_USAGE_LANE
# being unset - the pre-existing Claude bank thresholds still govern, and a
# claudex-shaped healthy cache never leaks into the native path.
check "native lane (no CADENCE_USAGE_LANE): still governed by the Claude bank check" PROCEED \
  "$(verdict "$HEALTHY_CACHE")"

# a CADENCE_USAGE_STATUS_CMD override whose
# path contains a space must not be word-split (same bug class as
# FLEET_PS_CMD's own quoting fix, applied here to the codex-bank command).
# Spent distinguishes a successful call from the unknown-state
# PROCEED fallback that a word-split invocation would silently reach.
SPACE_DIR="$W/dir with space"
mkdir -p "$SPACE_DIR"
SPACE_STUB="$SPACE_DIR/bank-status.sh"
printf '%s\n' '#!/usr/bin/env bash' "printf '%s\n' 'claudex spent measured weekly used=99% free=1%'" > "$SPACE_STUB"
chmod +x "$SPACE_STUB"
printf '%s' "$HEALTHY_CACHE" > "$W/c.json"
check "claudex lane, CADENCE_USAGE_STATUS_CMD path contains a space -> SKIPPED-BANK (not word-split into a bogus command)" SKIPPED-BANK \
  "$(CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
     CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
     FLEET_PS_CMD="$NO_FLEET" CADENCE_USAGE_LANE=claudex CADENCE_USAGE_STATUS_CMD="$SPACE_STUB" \
       bash "$SUT" </dev/null 2>"$W/err.log")"

# --- the native path's bank line carries the codex bank too -----
# native_codex_run <status-cmd> [cache-json] - the DEFAULT (native) lane with
# CADENCE_USAGE_STATUS_CMD pointed at a stub; the stdout verdict is returned and
# stderr lands in $W/err.log. The codex figure rides the existing
# `worker=... five_hour=... seven_day=... extra_usage=... age=...` line as
# `codex=5h<n>/wk<n>` (tick.sh's own spelling) or `codex=?`.
# shellcheck source=scripts/lib/timeout-bin.sh
. "$REPO/scripts/lib/timeout-bin.sh"
native_codex_run() {
  if [ -n "${2:-}" ]; then printf '%s' "$(stamp_account "$2")" > "$W/c.json"; else printf '%s' "$HEALTHY_CACHE" > "$W/c.json"; fi
  CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
  FLEET_PS_CMD="$NO_FLEET" CADENCE_USAGE_STATUS_CMD="$1" \
    ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 20} bash "$SUT" </dev/null 2>"$W/err.log"
}
bank_line() { grep -E '^bank-preflight: worker=' "$W/err.log" | head -1; }
stub_status() { # stub_status <name> <body-line...> -> path of an executable stub
  local p="$W/$1.sh"; shift
  printf '%s\n' '#!/usr/bin/env bash' "$@" > "$p"; chmod +x "$p"; printf '%s' "$p"
}

S_BOTH="$(stub_status codex-both "printf '%s\n' 'haiku funded measured 5h used=26% free=74%; weekly used=13% free=87%' 'claudex funded measured 5h used=12% free=88%; weekly used=34% free=66% resets=2026-09-20T00:00:00Z'")"
# A funded reading needs the bounded read to run, which needs a timeout binary;
# on a host without one production prints codex=? (asserted further down).
if [ -n "$_TIMEOUT_BIN" ]; then
  check "native lane, codex funded -> PROCEED (verdict untouched)" PROCEED "$(native_codex_run "$S_BOTH")"
  check "bank line prints BOTH banks: Claude five_hour/seven_day AND codex=5h12/wk34" \
    "bank-preflight: worker=testleg five_hour=10 seven_day=20 extra_usage=n/a age=0s codex=5h12/wk34" "$(bank_line | sed 's/age=[0-9]*s/age=0s/')"

  S_WK="$(stub_status codex-wk "printf '%s\n' 'claudex funded measured weekly used=6% free=94% resets=2026-10-20T05:00:09.000Z'")"
  native_codex_run "$S_WK" >/dev/null
  case "$(bank_line)" in *' codex=5hnone/wk6') PASS=$((PASS+1)); echo "ok - weekly-only codex reading (real row, HIMMEL-5670) -> codex=5hnone/wk6" ;;
    *) FAIL=$((FAIL+1)); echo "FAIL - weekly-only codex reading: '$(bank_line)'" ;; esac
else
  echo "skip - funded codex readings: no timeout binary on this host (codex=? asserted below)"
fi

# The codex figure DEGRADES: missing / failing / empty / unmeasurable / hung
# probe -> `codex=?`, and the verdict is exactly what the Claude bank says.
S_UNMEAS="$(stub_status codex-unmeas "printf '%s\n' 'claudex unknown unmeasurable reason=\"codex bank cache stale\"'")"
S_FAIL="$(stub_status codex-fail 'exit 7')"
S_EMPTY="$(stub_status codex-empty 'true')"
S_PRINTFAIL="$(stub_status codex-printfail "printf '%s\n' 'claudex funded measured 5h used=12% free=88% weekly used=14% free=86%'; exit 7")"
S_JUNK="$(stub_status codex-junk "printf '%s\n' 'claudex funded measured weekly used=oops% free=?'")"
for _c in "missing:$W/no-such-status-cmd" "failing:$S_FAIL" "empty:$S_EMPTY" "unmeasurable:$S_UNMEAS" "junk:$S_JUNK" "print-then-fail:$S_PRINTFAIL"; do
  _kind="${_c%%:*}"; _cmd="${_c#*:}"
  check "codex probe $_kind, healthy Claude bank -> PROCEED (rc/verdict unchanged)" PROCEED "$(native_codex_run "$_cmd")"
  case "$(bank_line)" in *' codex=?') PASS=$((PASS+1)); echo "ok - codex probe $_kind -> codex=?" ;;
    *) FAIL=$((FAIL+1)); echo "FAIL - codex probe $_kind: '$(bank_line)'" ;; esac
  check "codex probe $_kind, Claude bank at threshold -> SKIPPED-BANK (refusal unchanged)" SKIPPED-BANK \
    "$(native_codex_run "$_cmd" "$(fx 90 20 "$NOW" "")")"
done
check "codex funded but Claude bank at threshold -> SKIPPED-BANK (the codex figure never rescues a spent Claude bank)" SKIPPED-BANK \
  "$(native_codex_run "$S_BOTH" "$(fx 90 20 "$NOW" "")")"

# A HUNG probe must not hang the preflight: bounded by CADENCE_USAGE_CODEX_TIMEOUT,
# and the grandchild it forked (a `sleep` holding the stdout pipe) must not keep
# the command substitution open. A row whose assertion IS "this terminates" must
# not run unbounded without a timeout binary (scripts/lib/timeout-bin.sh).
S_HANG="$(stub_status codex-hang 'sleep 30' 'echo unreachable')"
if [ -n "$_TIMEOUT_BIN" ]; then
  _t0=$(date +%s)
  _hung_verdict="$(CADENCE_USAGE_CODEX_TIMEOUT=1 native_codex_run "$S_HANG")"
  _elapsed=$(( $(date +%s) - _t0 ))
  check "hung codex probe -> PROCEED (bounded, verdict unchanged)" PROCEED "$_hung_verdict"
  if [ "$_elapsed" -lt 10 ]; then PASS=$((PASS+1)); echo "ok - hung codex probe bounded (${_elapsed}s < 10s)"
  else FAIL=$((FAIL+1)); echo "FAIL - hung codex probe took ${_elapsed}s"; fi
  case "$(bank_line)" in *' codex=?') PASS=$((PASS+1)); echo "ok - hung codex probe -> codex=?" ;;
    *) FAIL=$((FAIL+1)); echo "FAIL - hung codex probe: '$(bank_line)'" ;; esac
else
  echo "skip - hung codex probe: no timeout binary"
fi

# No timeout binary at all -> the codex read is skipped (codex=?), never unbounded.
NOTO_BIN="$W/no-timeout-bin"; mkdir -p "$NOTO_BIN"
for _t in bash env cat grep head sed awk date jq mkdir dirname tr rm ps printf sleep cut sha256sum shasum; do
  _p="$(command -v "$_t" 2>/dev/null)"; case "$_p" in /*) ln -sf "$_p" "$NOTO_BIN/$_t" ;; esac
done
printf '%s' "$HEALTHY_CACHE" > "$W/c.json"
_noto_verdict="$(PATH="$NOTO_BIN" CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg FLEET_PS_CMD="$NO_FLEET" \
  CADENCE_USAGE_STATUS_CMD="$S_BOTH" "$NOTO_BIN/bash" "$SUT" </dev/null 2>"$W/err.log")"
check "no timeout binary -> PROCEED, codex read skipped (never unbounded)" PROCEED "$_noto_verdict"
case "$(bank_line)" in *' codex=?') PASS=$((PASS+1)); echo "ok - no timeout binary -> codex=?" ;;
  *) FAIL=$((FAIL+1)); echo "FAIL - no timeout binary: '$(bank_line)'" ;; esac

# metered workers use the backend credit floor, never either bank.
# Removing the lane branch must refuse this 99% fixture; removing fleet
# admission must incorrectly admit the full-fleet fixture below.
printf '%s' "$(stamp_account "$(fx 99 99 "$NOW" "")")" > "$W/c.json"
OR_STATUS="$(stub_status openrouter-status "echo called >> '$W/or-status-calls'" "echo 'claudex spent measured weekly used=99% free=1%'")"
# Keep this funded-lane fixture independent of real keys, balances and HTTP.
mkdir -p "$W/openrouter-repo/scripts/lib" "$W/openrouter-repo/scripts/lanes"
cp "$REPO/scripts/lib/"*.sh "$W/openrouter-repo/scripts/lib/"
printf '%s\n' '#!/usr/bin/env bash' "echo 'balance=10.00:credit spend=?'" \
  > "$W/openrouter-repo/scripts/lanes/openrouter-cost.sh"
check "OpenRouter lane, native bank 99 -> PROCEED" PROCEED \
  "$(CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
     CADENCE_USAGE_LEDGER="$W/ledger.jsonl" FLEET_PS_CMD="$NO_FLEET" \
     WORKER_SESSION_LANE=openrouter CADENCE_USAGE_LANE=openrouter CADENCE_USAGE_STATUS_CMD="$OR_STATUS" \
     OPENROUTER_MIN_CREDIT_USD=3 \
       bash "$W/openrouter-repo/scripts/lib/usage-preflight.sh" </dev/null 2>"$W/err.log")"
check "OpenRouter skips codex status read" absent "$(if [ -e "$W/or-status-calls" ]; then echo present; else echo absent; fi)"
check "native lane without lane env, native bank 99 -> SKIPPED-BANK" SKIPPED-BANK \
  "$(env -u WORKER_SESSION_LANE -u CADENCE_USAGE_LANE CADENCE_USAGE_CACHE="$W/c.json" \
     CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" \
     FLEET_PS_CMD="$NO_FLEET" CADENCE_USAGE_STATUS_CMD="$OR_STATUS" \
       bash "$SUT" </dev/null 2>"$W/err.log")"
check "OpenRouter launch still refuses fleet at cap" SKIPPED-FLEET \
  "$(fleet_verdict "$p4" HIMMEL_FLEET_CAP=4 CADENCE_USAGE_LANE=openrouter WORKER_SESSION_LANE=openrouter)"
por="$W/psopenrouter"; mk_ps_stub_environ "$por" \
  '9001:claude:WORKER_SESSION_LANE=openrouter:--model sonnet -n HIMMEL-1000-worker load doc' \
  '9002:claude:CLAUDEX_LANE_OK=1:--model gpt-6.1-sol -n HIMMEL-1001-worker load doc' \
  '9003:claude:HOME=/home/x:--model claude-opus-5 -n HIMMEL-1002-worker load doc'
fleet_verdict "$por" HIMMEL_FLEET_CAP=4 >/dev/null
check "fleet reports all three lanes and total" \
  'bank-preflight: FLEET native=1 claudex=1 openrouter=1 reserved=0 total=3/4' \
  "$(grep '^bank-preflight: FLEET ' "$W/err.log")"
check "OpenRouter processes count toward fleet refusal" SKIPPED-FLEET \
  "$(with_cap 3 fleet_verdict "$por" CADENCE_USAGE_LANE=openrouter)"

# usage-lift. An operator-set, expiring, account-bound lift skips
# ONLY the seven_day comparison. USAGE_LIFT_FILE points into the scratch HOME.
export USAGE_LIFT_FILE="$W/home/.himmel/state/usage-lift.json"; mkdir -p "$W/home/.himmel/state"
write_lift() { # <until> <account> [window]
  printf '{"window":"%s","until":%s,"account":"%s","set_by":"t","set_at":"x"}' "${3:-seven_day}" "$1" "$2" > "$USAGE_LIFT_FILE"
}
LRESET=$((NOW+7200))
lfx() { # fx plus a seven_day.resets_at, which a lift's validity is bounded by
  fx "$@" | sed "s/\"seven_day\":{\"utilization\":\([^}]*\)}/\"seven_day\":{\"utilization\":\1,\"resets_at\":$LRESET}/"
}
rm -f "$USAGE_LIFT_FILE"
check "no lift, sd=98 -> SKIPPED-BANK (RED control)" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
write_lift $((NOW+3600)) "$ACCT"
check "lift valid, sd=98 -> PROCEED" PROCEED \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
check "lift valid, ledger row carries lift:true" true \
 "$(tail -1 "$W/ledger.jsonl" | jq -r '.lift')"
check "lift valid + fh=90 -> SKIPPED-BANK (five_hour ceiling binds)" SKIPPED-BANK \
 "$(verdict "$(lfx 90 98 "$NOW" "")")"
write_lift $((NOW-10)) "$ACCT"
check "lift expired, sd=98 -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
check "no valid lift, ledger row carries lift:false" false \
 "$(tail -1 "$W/ledger.jsonl" | jq -r '.lift')"
write_lift $((NOW+3600)) "deadbeefdeadbeef"
check "lift for another account, sd=98 -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
write_lift $((NOW+3600)) "$ACCT" five_hour
check "lift for wrong window, sd=98 -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
printf '%s' '{not json' > "$USAGE_LIFT_FILE"
check "malformed lift file, sd=98 -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
write_lift $((NOW+3600)) "$ACCT"; printf '%s' '{not json' >> "$USAGE_LIFT_FILE"
check "valid lift object then trailing garbage, sd=98 -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
printf '%s' '{"window":"seven_day","until":"soon","account":"x"}' > "$USAGE_LIFT_FILE"
check "non-numeric lift until, sd=98 -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
write_lift $((NOW+3600)) "$ACCT"
check "lift + CADENCE_USAGE_MAX_PCT=95 still binds five_hour" SKIPPED-BANK \
 "$(CADENCE_USAGE_MAX_PCT=95 verdict "$(lfx 96 98 "$NOW" "")")"
write_lift 9999999999 "$ACCT"
check "far-future until (hand-written) outlives resets_at -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
write_lift $((LRESET+2)) "$ACCT"
check "until beyond one-second jitter -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
write_lift "$LRESET" "$ACCT"
check "until == resets_at -> PROCEED" PROCEED \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
check "valid lift, cache without resets_at -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(fx 10 98 "$NOW" "")")"
printf '%s' "$(stamp_account "$(lfx 10 98 "$NOW" "")")" > "$W/c.json"
sed -i.bak 's/"resets_at":[0-9]*/"resets_at":"not-a-date"/' "$W/c.json"
check "valid lift, unparseable resets_at -> SKIPPED-BANK" SKIPPED-BANK \
 "$(CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>/dev/null)"
# The preflight's own identity gate refuses a mismatched cache earlier (BANK-UNKNOWN),
# so the lift's own account/identity branches are exercised through usage_lift_valid.
lift_rc() { ( . "$REPO/scripts/lib/usage-lift.sh"; usage_lift_valid "$1" >/dev/null 2>&1; echo $? ); }
printf '%s' "$(stamp_account "$(lfx 10 98 "$NOW" "")")" > "$W/c.json"
check "usage_lift_valid, matching cache -> valid (control)" 0 "$(lift_rc "$W/c.json")"
printf '%s' "$(lfx 10 98 "$NOW" "" | sed 's/^{/{"account":"deadbeefdeadbeef",/')" > "$W/c2.json"
check "usage_lift_valid, cache of a different account -> no lift" 1 "$(lift_rc "$W/c2.json")"
check "usage_lift_valid, cache file missing -> no lift" 1 "$(lift_rc "$W/absent.json")"
mv "$HOME/.claude.json" "$HOME/.claude.json.off"
check "usage_lift_valid, no identity (~/.claude.json absent) -> no lift" 1 "$(lift_rc "$W/c.json")"
mv "$HOME/.claude.json.off" "$HOME/.claude.json"
chmod 666 "$USAGE_LIFT_FILE"
check "lift file world-writable -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
chmod 620 "$USAGE_LIFT_FILE"
check "lift file group-writable -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
chmod 600 "$USAGE_LIFT_FILE"
check "lift file owner-only 600 -> PROCEED (mode control)" PROCEED \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
# A foreign owner cannot be created without root: stub `id` so the current uid differs from the file's.
mkdir -p "$W/idstub"; printf '%s\n' '#!/usr/bin/env bash' 'echo 4242424' > "$W/idstub/id"; chmod +x "$W/idstub/id"
check "lift file owned by another uid -> no lift" 1 "$(PATH="$W/idstub:$PATH" lift_rc "$W/c.json")"
check "lift file owned by the current uid -> valid (owner control)" 0 "$(lift_rc "$W/c.json")"
check "valid lift, sd=100 -> SKIPPED-BANK (never extra_usage)" SKIPPED-BANK \
 "$(verdict "$(lfx 10 100 "$NOW" "")")"
check "valid lift, sd=99.9 -> PROCEED" PROCEED \
 "$(verdict "$(lfx 10 99.9 "$NOW" "")")"
lift=true; export lift
check "no lift, inherited env lift=true cannot leak into the ledger row" false \
 "$(rm -f "$USAGE_LIFT_FILE"; verdict "$(fx null null "$NOW" "")" >/dev/null; tail -1 "$W/ledger.jsonl" | jq -r '.lift')"
unset lift
rm -f "$USAGE_LIFT_FILE"

# usage-lift.sh set|show|clear
LIFT="$REPO/scripts/lib/usage-lift.sh"
RESET_ISO="$(date -u -d "@$((NOW+7200))" +%Y-%m-%dT%H:%M:%S.123456+00:00 2>/dev/null || date -u -r "$((NOW+7200))" +%Y-%m-%dT%H:%M:%S.123456+00:00)"  # gnu-ok: BSD -r fallback
printf '%s' "{\"account\":\"$ACCT\",\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":98,\"resets_at\":\"$RESET_ISO\"},\"primaries_refreshed_at\":$NOW}" > "$W/lc.json"
bash "$LIFT" set "$W/lc.json" >/dev/null 2>&1
check "usage-lift set -> file holds until == resets_at" "$((NOW+7200))" "$(jq -r '.until' "$USAGE_LIFT_FILE" 2>/dev/null)"
check "usage-lift set -> account bound" "$ACCT" "$(jq -r '.account' "$USAGE_LIFT_FILE" 2>/dev/null)"
check "usage-lift show reports VALID" "usage-lift: VALID" "$(bash "$LIFT" show "$W/lc.json" 2>/dev/null | tail -1)"
check "set lift lets sd=98 PROCEED" PROCEED "$(verdict "$(lfx 10 98 "$NOW" "")")"
bash "$LIFT" clear >/dev/null 2>&1
# a permissive caller umask must not make set write a file the validator rejects
( umask 0002; bash "$LIFT" set "$W/lc.json" >/dev/null 2>&1 )
check "usage-lift set under umask 0002 is still VALID" "usage-lift: VALID" "$(bash "$LIFT" show "$W/lc.json" 2>/dev/null | tail -1)"
check "usage-lift set writes mode 600" 600 "$(stat -c '%a' "$USAGE_LIFT_FILE" 2>/dev/null || stat -f '%Lp' "$USAGE_LIFT_FILE" 2>/dev/null)"  # gnu-ok: BSD stat fallback
bash "$LIFT" clear >/dev/null 2>&1
check "usage-lift clear removes the file" absent "$([ -e "$USAGE_LIFT_FILE" ] && echo present || echo absent)"
printf '%s' "{\"account\":\"deadbeefdeadbeef\",\"seven_day\":{\"resets_at\":\"$RESET_ISO\"}}" > "$W/lc2.json"
bash "$LIFT" set "$W/lc2.json" >/dev/null 2>&1
check "usage-lift set refuses another account's cache" absent "$([ -e "$USAGE_LIFT_FILE" ] && echo present || echo absent)"

# catches strict reset comparison, nonpersistent standing policy,
# and validators that discard the reason. All writes stay in the scratch HOME.
printf '%s' "{\"account\":\"$ACCT\",\"seven_day\":{\"resets_at\":\"2026-10-09T20:59:59.996777+00:00\"}}" > "$W/jitter.json"
# shellcheck disable=SC1090,SC2317,SC2329 # sourced fixture; date override invoked by validator
jitter_rc() { ( . "$LIFT"; date() { if [ "$*" = '+%s' ]; then echo 1791400000; else command date "$@"; fi; }; usage_lift_valid "$W/jitter.json"; echo $? ); }
write_lift 1791579600 "$ACCT"
check "exact live 4ms reset jitter remains valid" 0 "$(jitter_rc)"
write_lift 1790974800 "$ACCT"
check "previous weekly window remains invalid" 1 "$(jitter_rc)"
write_lift 1792184400 "$ACCT"
check "next weekly window remains invalid" 1 "$(jitter_rc)"
# set floors fractional timestamps once; validating its result must agree.
RESET_996="${RESET_ISO%%.*}.996777+00:00"
printf '%s' "{\"account\":\"$ACCT\",\"seven_day\":{\"resets_at\":\"$RESET_996\"}}" > "$W/lc.json"
bash "$LIFT" set "$W/lc.json" >/dev/null 2>&1
check "set against .996 timestamp records stable whole seconds" "$((NOW+7200))" "$(jq -r '.until' "$USAGE_LIFT_FILE")"
check "set against .996 then validate" 0 "$(lift_rc "$W/lc.json")"
( env -u USER bash "$LIFT" set --standing "$W/lc.json" >/dev/null 2>&1 )
check "standing set with USER unset stamps set_by from id -un" "$(id -un)" "$(jq -r '.set_by' "$USAGE_LIFT_FILE")"
bash "$LIFT" set --standing "$W/lc.json" >/dev/null 2>&1
check "standing set stamps set_by from id -un" "$(id -un)" "$(jq -r '.set_by' "$USAGE_LIFT_FILE")"
check "operator standing set persists policy in fenced lift file" true "$(jq -r '.standing' "$USAGE_LIFT_FILE")"
# The old until is now expired, but the policy applies to the fresh window.
jq '.until=1' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
check "standing policy renews into next current window" 0 "$(lift_rc "$W/lc.json")"
# Native Windows jq emits CRLF. Keep identity/cache reads unchanged so this
# isolates the serialized policy fields rather than mocking the validator.
# shellcheck disable=SC1090,SC2317,SC2329 # jq function called indirectly by validator
crlf_lift() { (
  . "$LIFT"
  jq() {
    local arg last=''
    for arg; do last="$arg"; done
    if [ "$last" = "$USAGE_LIFT_FILE" ]; then command jq "$@" | sed 's/$/\r/'; else command jq "$@"; fi
  }
  usage_lift_valid "$W/lc.json"
  local rc=$?
  # shellcheck disable=SC2031 # validator sets it in this same subshell
  printf '%s:%s' "$rc" "$USAGE_LIFT_STANDING"
); }
check "CRLF jq output renews standing policy" '0:true' "$(crlf_lift)"
check "standing default ceiling permits both banks at 99" PROCEED "$(CADENCE_USAGE_MAX_PCT='' verdict "$(lfx 99 99 "$NOW" "")")"
check "standing ceiling still refuses full five-hour bank" SKIPPED-BANK "$(CADENCE_USAGE_MAX_PCT='' verdict "$(lfx 100 99 "$NOW" "")")"
check "standing ceiling still refuses full weekly bank" SKIPPED-BANK "$(CADENCE_USAGE_MAX_PCT='' verdict "$(lfx 99 100 "$NOW" "")")"
check "standing preserves explicit five-hour ceiling" SKIPPED-BANK "$(verdict "$(lfx 90 99 "$NOW" "")")"
check "standing preserves an explicit CADENCE_USAGE_MAX_PCT five-hour ceiling" SKIPPED-BANK "$(CADENCE_USAGE_MAX_PCT=85 verdict "$(lfx 90 99 "$NOW" "")")"
jq --arg a "1234abcd1234abcd" --arg me "$(id -un)" '.account=$a | .set_by=$me' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
check "renewed standing lift from another account, set_by the user -> follows" 'usage-lift: VALID' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
jq '.set_by="t"' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
check "renewed standing lift from another account, set_by another user -> INVALID: set_by" 'usage-lift: INVALID: set_by' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
jq --arg a "$ACCT" '.account=$a' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 666 "$USAGE_LIFT_FILE"
check "standing cannot renew from untrusted file" 1 "$(lift_rc "$W/lc.json")"
chmod 600 "$USAGE_LIFT_FILE"
check "standing cannot renew without a current reset" 1 "$(lift_rc "$W/absent.json")"
jq '.seven_day.resets_at=1' "$W/lc.json" > "$W/old-window.json"
check "standing cannot renew against an expired cache reset" 1 "$(lift_rc "$W/old-window.json")"
write_lift "$((NOW+3600))" "$ACCT"
jq --arg a "$ACCT" '.account=($a+"\ntrue")' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
check "multiline account cannot smuggle standing authorization" 1 "$(lift_rc "$W/lc.json")"
write_lift "$((NOW+3600))" "$ACCT"
jq --arg a "$ACCT" --arg u "$((NOW+3600))" '.window=("seven_day\n"+$u+"\n"+$a+"\ntrue")' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
check "multiline window cannot smuggle standing authorization" 1 "$(lift_rc "$W/lc.json")"
write_lift "$((NOW+3600))" "$ACCT"
printf '\n%s' "{\"window\":\"seven_day\",\"until\":1,\"account\":\"$ACCT\",\"standing\":true}" >> "$USAGE_LIFT_FILE"
check "multiple lift objects cannot smuggle standing policy" 1 "$(lift_rc "$W/lc.json")"
write_lift "$((NOW+3600))" "$ACCT"
jq '.standing="true"' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
check "string standing flag fails closed" 1 "$(lift_rc "$W/lc.json")"
write_lift $((NOW-10)) "$ACCT"
check "show explains expired lift" 'usage-lift: INVALID: expired' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
write_lift $((NOW+3600)) deadbeefdeadbeef
check "show explains account mismatch" 'usage-lift: INVALID: account' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
write_lift $((NOW+604800)) "$ACCT"
check "show explains wrong reset window" 'usage-lift: INVALID: window' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
chmod 666 "$USAGE_LIFT_FILE"
check "show explains untrusted file" 'usage-lift: INVALID: trust' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
chmod 600 "$USAGE_LIFT_FILE"
printf '%s' '{broken' > "$USAGE_LIFT_FILE"
check "show explains malformed file" 'usage-lift: INVALID: parse' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
rm -f "$USAGE_LIFT_FILE"

FA_CFG="$W/follow-a.json"; FB_CFG="$W/follow-b.json"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-lift-follow-a"}}' > "$FA_CFG"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-lift-follow-b"}}' > "$FB_CFG"
HA="$(current_account_hash "$FA_CFG")"; HB="$(current_account_hash "$FB_CFG")"
ME="$(id -un)"
follow_lift() {
  if [ -n "${3-}" ]; then
    jq -cn --arg a "$1" --argjson s "$2" --argjson u "$((NOW+3600))" --argjson by "$3" \
      '{window:"seven_day",until:$u,standing:$s,account:$a,set_by:$by,set_at:"x"}'
  else
    jq -cn --arg a "$1" --argjson s "$2" --argjson u "$((NOW+3600))" \
      '{window:"seven_day",until:$u,standing:$s,account:$a,set_at:"x"}'
  fi > "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
}
fcache() {
  printf '{"account":"%s","five_hour":{"utilization":%s},"seven_day":{"utilization":%s,"resets_at":%s},"primaries_refreshed_at":%s}' \
    "$1" "$2" "$3" "$LRESET" "$NOW" > "$W/fc.json"
}
fshow() { CLAUDE_ACCOUNT_CONFIG="$FB_CFG" bash "$LIFT" show "$W/fc.json" 2>/dev/null; }
fverdict() {
  fcache "$HB" "$1" "$2"
  CLAUDE_ACCOUNT_CONFIG="$FB_CFG" CADENCE_USAGE_CACHE="$W/fc.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg FLEET_PS_CMD="$NO_FLEET" \
    bash "$SUT" </dev/null 2>"$W/err.log"
}
FOLLOWED_LINE="usage-lift: followed: standing lift set on ${HA:0:4}…, now on ${HB:0:4}…"
follow_lift "$HA" true "\"$ME\""; fcache "$HB" 90 90
check "standing lift on another account follows: show" "$FOLLOWED_LINE
usage-lift: VALID" "$(fshow | tail -2)"
check "followed standing lift, five_hour=90 seven_day=90, no ceiling -> PROCEED" PROCEED \
  "$(CADENCE_USAGE_MAX_PCT='' fverdict 90 90)"
check "followed standing lift, ledger row carries lift_followed:true" true \
  "$(tail -1 "$W/ledger.jsonl" | jq -r '.lift_followed')"
fline="$(fshow | grep -E '^usage-lift: followed: standing lift set on [0-9a-f]{4}…, now on [0-9a-f]{4}…$')"
check "followed line prints at most 4 hex of each account" match "$([ -n "$fline" ] && echo match)"
lrow="$(tail -1 "$W/ledger.jsonl" | grep -E "${HA:0:5}|${HB:0:5}")"
check "ledger row of a followed lift carries no account hash" none "$([ -n "$lrow" ] && echo hash || echo none)"
follow_lift "$HA" false "\"$ME\""; fcache "$HB" 10 90
check "window lift on another account -> INVALID: account" 'usage-lift: INVALID: account' "$(fshow | tail -1)"
check "window lift on another account, seven_day=90 -> SKIPPED-BANK" SKIPPED-BANK "$(fverdict 10 90)"
follow_lift "$HA" true '"not-the-operator"'; fcache "$HB" 90 90
check "standing lift set by another user -> INVALID: set_by" 'usage-lift: INVALID: set_by' "$(fshow | tail -1)"
check "standing lift set by another user -> SKIPPED-BANK" SKIPPED-BANK "$(fverdict 10 90)"
follow_lift "$HA" true '"unknown"'; fcache "$HB" 90 90
check "standing lift set_by unknown -> INVALID: set_by" 'usage-lift: INVALID: set_by' "$(fshow | tail -1)"
follow_lift "$HA" true "$(jq -cn --arg me "$ME" '$me+"\nx"')"; fcache "$HB" 90 90
check "standing lift with a multiline set_by -> INVALID: set_by" 'usage-lift: INVALID: set_by' "$(fshow | tail -1)"
follow_lift "$HA" true 42; fcache "$HB" 90 90
check "standing lift with a numeric set_by -> INVALID: set_by" 'usage-lift: INVALID: set_by' "$(fshow | tail -1)"
follow_lift "$HA" true "\"$ME\""; fcache "$HA" 90 90
check "standing lift, cache still on the origin account -> INVALID: cache-account" \
  'usage-lift: INVALID: cache-account' "$(fshow | tail -1)"
follow_lift "$HA" true "\"$ME\""
check "followed lift, seven_day=100 -> SKIPPED-BANK (no extra_usage)" SKIPPED-BANK "$(CADENCE_USAGE_MAX_PCT='' fverdict 10 100)"
check "followed lift, explicit ceiling 85 binds five_hour=90" SKIPPED-BANK "$(CADENCE_USAGE_MAX_PCT=85 fverdict 90 10)"
follow_lift "$HB" true "\"$ME\""; fcache "$HB" 90 90
check "standing lift on its origin account -> VALID" 'usage-lift: VALID' "$(fshow | tail -1)"
check "standing lift on its origin account prints no followed line" 0 "$(fshow | grep -c '^usage-lift: followed:')"
check "standing lift on its origin account, ledger row carries lift_followed:false" false \
  "$(CADENCE_USAGE_MAX_PCT='' fverdict 90 90 >/dev/null; tail -1 "$W/ledger.jsonl" | jq -r '.lift_followed')"
follow_lift "$HB" true '"t"'
check "standing lift on its origin account, set_by t -> VALID" 'usage-lift: VALID' "$(fshow | tail -1)"
follow_lift "$HB" true '"unknown"'
check "standing lift on its origin account, set_by unknown -> VALID" 'usage-lift: VALID' "$(fshow | tail -1)"
follow_lift "$HB" true
check "standing lift on its origin account, no set_by -> VALID" 'usage-lift: VALID' "$(fshow | tail -1)"
follow_lift "$HA" true "\"$ME\""; fcache "$HB" 90 90
# shellcheck disable=SC1090,SC2030,SC2317,SC2329 # jq function called indirectly by validator
crlf_follow() { (
  export CLAUDE_ACCOUNT_CONFIG="$FB_CFG"
  . "$LIFT"
  jq() {
    local arg last=''
    for arg; do last="$arg"; done
    if [ "$last" = "$USAGE_LIFT_FILE" ]; then command jq "$@" | sed 's/$/\r/'; else command jq "$@"; fi
  }
  usage_lift_valid "$W/fc.json"
  local rc=$?
  # shellcheck disable=SC2031 # validator sets them in this same subshell
  printf '%s:%s:%s' "$rc" "$USAGE_LIFT_STANDING" "${USAGE_LIFT_FOLLOWED:-}"
); }
check "CRLF jq output still follows" '0:true:true' "$(crlf_follow)"
lift_state() {
  local sum mtime
  sum="$(sha256sum "$USAGE_LIFT_FILE" 2>/dev/null || shasum -a 256 "$USAGE_LIFT_FILE")"
  mtime="$(stat -c '%y' "$USAGE_LIFT_FILE" 2>/dev/null || stat -f '%Fm' "$USAGE_LIFT_FILE")"  # gnu-ok: BSD stat -f fallback
  # shellcheck disable=SC2012 # the listing itself (names, sizes, mtimes) is what is compared
  printf '%s|%s|%s' "$sum" "$mtime" "$(ls -la "$(dirname "$USAGE_LIFT_FILE")" | sed 1d)"
}
before_state="$(lift_state)"
fshow >/dev/null
# shellcheck disable=SC1090,SC2031 # $LIFT is the lib under test, read in its own subshell
( export CLAUDE_ACCOUNT_CONFIG="$FB_CFG"; . "$LIFT"; usage_lift_valid "$W/fc.json" >/dev/null 2>&1 )
CADENCE_USAGE_MAX_PCT='' fverdict 90 90 >/dev/null
check "reading a followed lift leaves the lift file and state dir unchanged" "$before_state" "$(lift_state)"
mkdir -p "$W/id-un-empty"
printf '%s\n' '#!/usr/bin/env bash' "if [ \"\${1:-}\" = -un ]; then echo ''; else exec $(command -v id) \"\$@\"; fi" > "$W/id-un-empty/id"; chmod +x "$W/id-un-empty/id"
follow_lift "$HA" true '""'; fcache "$HB" 90 90
check "empty id -un and empty set_by never follow -> INVALID: set_by" 'usage-lift: INVALID: set_by' "$(PATH="$W/id-un-empty:$PATH" fshow | tail -1)"
follow_lift "$HA" true "\"$ME\""
printf '{"five_hour":{"utilization":10},"seven_day":{"utilization":10,"resets_at":%s}}' "$LRESET" > "$W/fc-noacct.json"
check "login unreadable and cache without account -> INVALID: account" 'usage-lift: INVALID: account' \
  "$(CLAUDE_ACCOUNT_CONFIG="$W/absent-login.json" bash "$LIFT" show "$W/fc-noacct.json" 2>/dev/null | tail -1)"
rm -f "$USAGE_LIFT_FILE"
lift_followed=true; export lift_followed
check "no lift, inherited env lift_followed=true cannot leak into the ledger row" false \
  "$(fverdict null null >/dev/null; tail -1 "$W/ledger.jsonl" | jq -r '.lift_followed')"
unset lift_followed

# The lift file: the default path, then the USAGE_LIFT_FILE override.
NEWL="$W/home/.himmel/state/usage-lift.json"
put_lift() { # <file> <until> [standing]
  printf '{"window":"seven_day","until":%s,"standing":%s,"account":"%s","set_by":"t","set_at":"x"}' "$2" "${3:-false}" "$ACCT" > "$1"; chmod 600 "$1"
}
# shellcheck disable=SC1090,SC2031 # $LIFT is the lib under test, read in its own subshell
rb_lift() { ( unset USAGE_LIFT_FILE; . "$LIFT"; usage_lift_valid "$W/lc.json" >/dev/null 2>&1; printf '%s:%s' "$?" "$USAGE_LIFT_STANDING" ); }
# shellcheck disable=SC1090,SC2030
env_lift() { ( unset USAGE_LIFT_FILE; [ -z "$1" ] || export USAGE_LIFT_FILE="$1"; . "$LIFT"; usage_lift_valid "$W/lc.json" >/dev/null 2>&1; echo $? ); }
rm -f "$NEWL"
check "no lift file -> no lift" 1:false "$(rb_lift)"
put_lift "$NEWL" $((NOW+3600))
check "usage-lift.json alone lifts" 0:false "$(rb_lift)"
put_lift "$NEWL" $((NOW-10))
check "an expired usage-lift.json -> no lift" 1:false "$(rb_lift)"
put_lift "$NEWL" $((NOW+3600)) true
check "a standing usage-lift.json -> standing" 0:true "$(rb_lift)"
rm -f "$NEWL"
put_lift "$W/alt-new.json" $((NOW-10))
check "USAGE_LIFT_FILE names the lift file" 1 "$(env_lift "$W/alt-new.json")"
( unset USAGE_LIFT_FILE; bash "$LIFT" set "$W/lc.json" >/dev/null 2>&1 )
check "set writes usage-lift.json" present "$([ -e "$NEWL" ] && echo present || echo absent)"
( unset USAGE_LIFT_FILE; bash "$LIFT" clear >/dev/null 2>&1 )
check "clear removes the lift" absent "$([ -e "$NEWL" ] && echo present || echo absent)"
rm -f "$NEWL" "$W/alt-new.json"

# BSD `date -j` fallback. Stub `date` so GNU `-d` fails and `-j -f`
# behaves like BSD (trailing characters after the seconds are silently ignored).
mkdir -p "$W/bsddate"
cat > "$W/bsddate/date" <<'STUB'
#!/usr/bin/env bash
[ "$1" = "-d" ] && exit 1
if [ "$1" = "-j" ]; then
  # Portable epoch (days-from-civil), no GNU-only flags: runs on BSD/macOS too.
  v="${4:0:19}"
  y=$((10#${v:0:4})); m=$((10#${v:5:2})); d=$((10#${v:8:2}))
  H=$((10#${v:11:2})); M=$((10#${v:14:2})); S=$((10#${v:17:2}))
  [ "$m" -le 2 ] && y=$((y-1))
  era=$((y/400)); yoe=$((y-era*400))
  mp=$(( (m+9)%12 )); doy=$(( (153*mp+2)/5 + d-1 ))
  doe=$(( yoe*365 + yoe/4 - yoe/100 + doy ))
  days=$(( era*146097 + doe - 719468 ))
  echo $(( days*86400 + H*3600 + M*60 + S )); exit 0
fi
exec /usr/bin/date "$@"
STUB
chmod +x "$W/bsddate/date"
bsd_epoch() { ( PATH="$W/bsddate:$PATH"; . "$REPO/scripts/lib/usage-lift.sh"; _usage_lift_epoch "$1" 2>/dev/null || echo FAIL ); }
check "BSD fallback: +00:00 with fraction -> UTC epoch (control)" 1781006400 "$(bsd_epoch '2026-06-09T12:00:00.123456+00:00')"
check "BSD fallback: Z -> UTC epoch (control)" 1781006400 "$(bsd_epoch '2026-06-09T12:00:00Z')"
check "BSD fallback: +05:30 offset -> rejected, never read as UTC" FAIL "$(bsd_epoch '2026-06-09T12:00:00+05:30')"
check "BSD fallback: -07:00 offset -> rejected, never read as UTC" FAIL "$(bsd_epoch '2026-06-09T12:00:00.5-07:00')"
# every nonzero offset form fails closed, not just +HH:MM.
check "BSD fallback: +0530 offset -> rejected" FAIL "$(bsd_epoch '2026-06-09T12:00:00+0530')"
check "BSD fallback: -0700 offset -> rejected" FAIL "$(bsd_epoch '2026-06-09T12:00:00-0700')"
check "BSD fallback: +05 offset -> rejected" FAIL "$(bsd_epoch '2026-06-09T12:00:00+05')"
check "BSD fallback: -07 offset -> rejected" FAIL "$(bsd_epoch '2026-06-09T12:00:00-07')"
check "BSD fallback: +0000 -> UTC epoch (control)" 1781006400 "$(bsd_epoch '2026-06-09T12:00:00+0000')"
check "BSD fallback: +00 -> UTC epoch (control)" 1781006400 "$(bsd_epoch '2026-06-09T12:00:00+00')"
# an offset-less stamp is rejected on BOTH paths (the lift-file
# writer emits Python isoformat with an explicit offset; local-vs-UTC is ambiguous).
check "BSD fallback: offset-less -> rejected" FAIL "$(bsd_epoch '2026-06-09T12:00:00')"
gnu_epoch() { ( . "$REPO/scripts/lib/usage-lift.sh"; _usage_lift_epoch "$1" 2>/dev/null || echo FAIL ); }
check "GNU path: offset-less -> rejected" FAIL "$(gnu_epoch '2026-06-09T12:00:00')"
check "GNU path: +00:00 -> UTC epoch (control)" 1781006400 "$(gnu_epoch '2026-06-09T12:00:00+00:00')"
# a nonzero offset parses only where the host date is GNU (BSD fails closed by design)
if date -d @0 +%s >/dev/null 2>&1; then  # gnu-ok: probing for GNU date
  check "GNU path: +05:30 -> parsed correctly (control)" 1780986600 "$(gnu_epoch '2026-06-09T12:00:00+05:30')"
fi
# the BSD stub must not lean on GNU-only `date -d`.
check "BSD stub is portable (no GNU date -d)" 0 "$(grep -cE 'date .*-u -d|date -d' "$W/bsddate/date")"

# --- the CADENCE_USAGE_* names ---
lift_cache() { bash -c '. "$1/scripts/lib/usage-lift.sh"; _usage_lift_default_cache' _ "$REPO"; }
check "usage-lift default cache: CADENCE_USAGE_CACHE is read" "$W/u.json" \
  "$(CADENCE_USAGE_CACHE="$W/u.json" lift_cache)"
# The names alone are read; MAX_PCT is the ceiling.
verdict_new() {
  printf '%s' "$(stamp_account "$1")" > "$W/c.json"
  CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger-new.jsonl" CADENCE_USAGE_WORKER=newleg CADENCE_USAGE_LANE=native \
  FLEET_PS_CMD="$NO_FLEET" \
    bash "$SUT" </dev/null 2>"$W/err.log"
}
check "CADENCE_USAGE_CACHE is read" PROCEED \
  "$(verdict_new "$(fx 10 20 "$NOW" "")")"
check "ledger row goes to CADENCE_USAGE_LEDGER with CADENCE_USAGE_WORKER" newleg \
  "$(tail -1 "$W/ledger-new.jsonl" 2>/dev/null | jq -r '.worker' 2>/dev/null)"
check "a new ledger row carries no pre-rename leg key" false \
  "$(tail -1 "$W/ledger-new.jsonl" 2>/dev/null | jq -r 'has("leg")' 2>/dev/null)"
check "CADENCE_USAGE_MAX_PCT is the ceiling" SKIPPED-BANK \
  "$(CADENCE_USAGE_MAX_PCT=50 verdict_new "$(fx 60 20 "$NOW" "")")"
check "a non-numeric CADENCE_USAGE_MAX_PCT -> BANK-UNKNOWN" BANK-UNKNOWN \
  "$(CADENCE_USAGE_MAX_PCT=abc verdict_new "$(fx 10 20 "$NOW" "")")"
check "CADENCE_USAGE_MAX_AGE is read" BANK-STALE \
  "$(CADENCE_USAGE_MAX_AGE=5 verdict_new "$(fx 10 20 "$((NOW-60))" "")")"
_new_slots="$(mktemp -d "$W/slots.XXXXXX")" || exit 1
check "CADENCE_USAGE_LAUNCH=1 with the fleet at cap -> SKIPPED-FLEET" SKIPPED-FLEET \
  "$(printf '%s' "$(stamp_account "$(fx 10 20 "$NOW" "")")" > "$W/c.json"; CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
     CADENCE_USAGE_LEDGER="$W/ledger-new.jsonl" CADENCE_USAGE_WORKER=newleg CADENCE_USAGE_LAUNCH=1 HIMMEL_FLEET_CAP=4 \
     FLEET_PS_CMD="$p4/ps" FLEET_PROC="$p4/proc" HIMMEL_FLEET_SLOTS="$_new_slots" \
     env -u FLEET_CAP_OK bash -o pipefail "$SUT" </dev/null 2>"$W/err.log")"
_new_stub="$W/claudex-status-new.sh"
printf '%s\n' '#!/usr/bin/env bash' "printf '%s\n' 'claudex spent measured weekly used=99% free=1%'" > "$_new_stub"; chmod +x "$_new_stub"
check "CADENCE_USAGE_LANE=claudex with CADENCE_USAGE_STATUS_CMD parks on the codex bank" SKIPPED-BANK \
  "$(printf '%s' "$HEALTHY_CACHE" > "$W/c.json"; CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
     CADENCE_USAGE_LEDGER="$W/ledger-new.jsonl" CADENCE_USAGE_WORKER=newleg FLEET_PS_CMD="$NO_FLEET" \
     CADENCE_USAGE_LANE=claudex CADENCE_USAGE_STATUS_CMD="$_new_stub" bash "$SUT" </dev/null 2>"$W/err.log")"

bash "$LIFT" set --standing "$W/lc.json" >/dev/null 2>&1
# shellcheck disable=SC2031
check "burst: the standing lift is installed" true "$(jq -r '.standing' "$USAGE_LIFT_FILE")"
burst_decide() {
  CADENCE_USAGE_CACHE="$1/c.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/burst-ledger.jsonl" \
    CADENCE_USAGE_WORKER=testleg FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>"$W/err.log"
}
burst_verdict() {
  local d now; now=$(date +%s); d="$(mktemp -d "$W/burst.XXXXXX")" || return 1; printf '%s' "$d" > "$W/burst-last"
  printf '{"account":"%s","five_hour":{"utilization":%s},"seven_day":{"utilization":%s,"resets_at":"%s"},"primaries_refreshed_at":%s}' \
    "$ACCT" "$1" "$2" "$RESET_ISO" "$now" > "$d/c.json"
  [ "$3" = - ] || printf '%s %s\n' "$((now - ${4:-3420}))" "$3" > "$d/usage-burst-history.tsv"
  [ -z "${5:-}" ] || printf '%s %s\n' "$((now - 1200))" "$5" >> "$d/usage-burst-history.tsv"
  [ -z "${6:-}" ] || printf '%s %s\n' "$((now - 600))" "$6" >> "$d/usage-burst-history.tsv"
  burst_decide "$d"
}
check "burst: degraded, +10 in 57 min, standing lift valid -> SKIPPED-BANK" SKIPPED-BANK "$(burst_verdict null 20 10)"
check "burst: refusal names the cap variable" 1 "$(grep -c 'CADENCE_USAGE_BURST_CAP of 3 points' "$W/err.log")"
burst_rows() { wc -l < "$W/burst-ledger.jsonl" | tr -d ' '; }
burst_rows_before="$(burst_rows)"
check "burst: fresh five_hour, same +10 -> PROCEED" PROCEED "$(burst_verdict 10 20 10)"
check "burst: fresh five_hour decision appended a row" 1 "$(( $(burst_rows) - burst_rows_before ))"
check "burst: fresh five_hour omits the baseline" false \
  "$(tail -1 "$W/burst-ledger.jsonl" | jq 'has("burst_base")')"
burst_rows_before="$(burst_rows)"
check "burst: degraded, +1 under the cap -> PROCEED" PROCEED "$(burst_verdict null 11 10)"
check "burst: quiet degraded decision appended a row" 1 "$(( $(burst_rows) - burst_rows_before ))"
check "burst: quiet degraded decision omits the baseline" false \
  "$(tail -1 "$W/burst-ledger.jsonl" | jq 'has("burst_base")')"
check "burst: degraded, first run with no prior reading -> PROCEED" PROCEED "$(burst_verdict null 20 -)"
burst_verdict null 20 - >/dev/null
check "burst: first run records a reading" 1 "$(wc -l < "$(cat "$W/burst-last")/usage-burst-history.tsv" | tr -d ' ')"
check "burst: reading older than the hour is no baseline -> PROCEED" PROCEED "$(burst_verdict null 20 10 4000)"
check "burst: malformed history row is skipped -> PROCEED" PROCEED "$(burst_verdict null 20 junk)"
check "burst: a high pre-reset reading does not hide a post-reset rise -> SKIPPED-BANK" SKIPPED-BANK "$(burst_verdict null 20 95 3000 08.50 30)"
check "burst: refusal records the numeric minimum, not the newest sample" true \
  "$(tail -1 "$W/burst-ledger.jsonl" | jq '.verdict == "SKIPPED-BANK" and .burst_base == 8.5')"
burst_receipt_line="$(wc -l < "$W/burst-ledger.jsonl" | tr -d ' ')"
burst_dir="$(cat "$W/burst-last")"
printf '%s 19\n' "$(date +%s)" > "$burst_dir/usage-burst-history.tsv"
check "burst: later history changes the next verdict -> PROCEED" PROCEED "$(burst_decide "$burst_dir")"
check "burst: later history leaves the original baseline in the receipt" true \
  "$(sed -n "${burst_receipt_line}p" "$W/burst-ledger.jsonl" | jq '.burst_base == 8.5')"
check "burst: cap from the environment is honoured -> PROCEED" PROCEED "$(CADENCE_USAGE_BURST_CAP=12 burst_verdict null 20 10)"
check "burst: explicit off lets a degraded burst through -> PROCEED" PROCEED \
  "$(CADENCE_USAGE_BURST_CAP=off burst_verdict null 20 10)"
check "burst: invalid cap keeps the default brake -> SKIPPED-BANK" SKIPPED-BANK \
  "$(CADENCE_USAGE_BURST_CAP=-1 burst_verdict null 20 10)"
check "burst: invalid cap warns with the value and default" 1 \
  "$(grep -cF 'warning: invalid CADENCE_USAGE_BURST_CAP=-1, using default 3' "$W/err.log")"

check "burst: off still enforces the weekly ceiling -> SKIPPED-BANK" SKIPPED-BANK \
  "$(CADENCE_USAGE_BURST_CAP=off burst_verdict null 100 10)"
check "burst: unrelated ceiling refusal omits the baseline" false \
  "$(tail -1 "$W/burst-ledger.jsonl" | jq 'has("burst_base")')"

echo "passed=$PASS failed=$FAIL"; [ "$FAIL" -eq 0 ]
