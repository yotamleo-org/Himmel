#!/usr/bin/env bash
# evidence: merging starts no count, the pulse counts at low priority once within an hour, failed counts retry, and stale counts alert.
# verify: fix
# mutate: scripts/observability/station-state-pulse.sh::last="$(_sh_num
# not-shown: live scheduling or real records. The fixture checks relative niceness (https://man7.org/linux/man-pages/man1/nice.1.html).
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}" || fail "no checkout"
d="$(mktemp -d "${TMPDIR:?}/usage-hour.XXXXXX")" || fail "no scratch directory" # prim-ok: isolated evidence sandbox
trap 'rm -rf "$d"' EXIT
unset COUNT_RC
unset SS_STATE SS_HEALTH_DIR SS_STATE_HEALTH_REGISTRY SS_USAGE_DIAG_DIR SS_USAGE_NOW
unset PULSE_HEALTH_DIR PULSE_CHIEF_TARGET PULSE_TIMEOUT
export HOME="$d/home" PULSE_STATE_DIR="$d/state" HIMMEL_USAGE_STORE="$d/store"
export HIMMEL_TEST_FIXTURE=1 PULSE_REPO="$PWD" PULSE_ALERT="$d/alert" PULSE_BRANCHES="/bin/true"
export PULSE_USAGE="$d/count" PULSE_GIT="$d/git" PULSE_SYNC="/bin/true"
mkdir -p "$HOME" "$HIMMEL_USAGE_STORE"
printf 'exit 0\n' > "$PULSE_ALERT"
printf '#!/bin/sh\necho fixture\n' > "$PULSE_GIT"
# shellcheck disable=SC2016
printf '#!/bin/sh\nnice >> "$HOME/starts"\nexit "${COUNT_RC:-0}"\n' > "$PULSE_USAGE"
chmod +x "$PULSE_USAGE" "$PULSE_GIT"
: > "$HOME/starts"
printf 'docs/x.md\n' > "$d/files"
printf '#!/bin/sh\necho "    himmel current v1 v1"\n' > "$d/update"
chmod +x "$d/update"
SS_PRIMARY="$PWD" SS_UPDATE="$d/update" SS_QMD_CLONE="$d/missing" SS_USAGE_COMPUTE="$PULSE_USAGE" \
    bash scripts/handover/chief-kit/station-sync.sh --files "$d/files" > "$d/sync" || fail "sync"
echo "merge starts: $(wc -l < "$HOME/starts")"
[ ! -s "$HOME/starts" ] || fail "merge started a count"

pulse() { bash scripts/observability/station-state-pulse.sh run > "$d/output" 2>&1; }
pulse || fail "first pulse"
pulse || fail "second pulse"
[ "$(wc -l < "$HOME/starts")" -eq 1 ] || fail "two pulses should count once"
[ "$(cat "$HOME/starts")" -gt "$(nice)" ] || fail "count priority"
echo "two pulses: one low priority count"
echo '{"last_rc":0,"last_ok_ts":1}' > "$d/state/health/usage.json"
echo '{"last_window":"2000-01-01"}' > "$d/store/build-checkpoint.json"
COUNT_RC=3 pulse && fail "count failure hidden"
[ "$(wc -l < "$HOME/starts")" -eq 2 ] || fail "old success blocked count"
grep -q 'ALERT usage_store stale=last_window=2000-01-01' "$d/output" || fail "missing stale alarm on failure"
pulse || fail "retry"
[ "$(wc -l < "$HOME/starts")" -eq 3 ] || fail "old success or failure blocked retry"
grep -q 'ALERT usage_store stale=last_window=2000-01-01' "$d/output" || fail "missing stale alarm"
echo "old success: attempted, retried and alerted"
echo "EVIDENCE-CLAIM holds"
