#!/usr/bin/env bash
# evidence: when the watcher meets a settings file for the first time and only a retired key is gone since its last snapshot, the health check reports no change, and a later edit by hand is still reported.
# verify: fix
# mutate: scripts/lib/config-audit.sh::p.lost.some((k) => !RETIRED_KEYS.includes(k))
# not-shown: the Telegram bridge that runs the watcher every minute and sends the alert (here the watcher is run by hand and its alert goes to a file), a station's own database and settings, a deleted or emptied file, and macOS
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
repo="$PWD"
[ -f "$repo/scripts/lib/config-audit.sh" ] || { echo "setup: no config-audit at this ref"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }
base="$(cd "${TMPDIR:?}" && pwd -P)" || { echo "setup: no scratch root"; exit 2; }
w="$(mktemp -d "$base/ev-14544.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/h/station" "$w/claude" || { echo "setup: no fixture folders"; exit 2; }

export HOME="$w/h" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/h/state-db"
export HIMMEL_CONFIG_DIR="$w/h/station" HIMMEL_CONFIG_AUDIT_ENV_FILE="$w/none" HIMMEL_DOCTOR_ENV_FILE="$w/none"
export HIMMEL_POLICY_FOLLOWS_HOME="1" HIMMELCTL_CACHE_DIR="$w/no-cache" HIMMEL_TEST_FIXTURE="1" HIMMEL_CONFIG_AUDIT_REREAD_MS="0"
export HIMMEL_CONFIG_ALERT_CMD="$w/alert" CLAUDE_DIR="$w/claude" DOCTOR_OBSERVABILITY_SKIP="1"
conf="$w/h/station/himmel.conf"
printf '#!/usr/bin/env bash\necho alert >> "%s/alerts"\n' "$w" > "$w/alert"
chmod +x "$w/alert"
: > "$w/alerts"
bad=""

audit() { bash "$repo/scripts/lib/config-audit.sh" "$@" 2>/dev/null; }
doctor() { bash "$repo/scripts/himmel-doctor.sh" --root "$repo" --no-color --only C74 2>/dev/null | sed -n 's/^\([A-Z]*\) *C74-config-drift:.*/\1/p' | head -n 1; }
step() {
    local got
    got="drift check: $(doctor), alerts sent: $(wc -l < "$w/alerts" | tr -d ' ')"
    echo "$1"
    echo "   $got"
    [ "$got" = "drift check: $2, alerts sent: $3" ] || bad="$bad [$1]"
}

printf 'TELEGRAM_ALERTS_CHAT_ID=x\nHANDOVER_DIR=x\n' > "$conf"
audit watch || fail "the pass before the database exists failed"
printf 'HANDOVER_DIR=x\n' > "$conf"
node --no-warnings "$repo/scripts/state/himmel-state.mjs" enable >/dev/null 2>&1 || { echo "setup: the state database cannot be enabled"; exit 2; }
audit watch || fail "the first pass with a database failed"
step "1. a retired key left the file before the database first saw it" OK 1

printf 'HANDOVER_DIR=y\n' > "$conf"
audit watch || fail "the pass after the edit failed"
step "2. the file is then edited by hand" WARN 2

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
