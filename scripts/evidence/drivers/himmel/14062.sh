#!/usr/bin/env bash
# verify: fix
# evidence: The settings watcher's alarm reaches the operator's private chat also when the config file it watches names another chat for such lines or is damaged. https://github.com/yotamleo-org/Himmel
# not-shown: a send to a real Telegram chat; the alarm is read from the bridge's outbox of a made-up home (https://github.com/yotamleo-org/Himmel)
# mutate: scripts/telegram/message-classes.json::"kind": "config-audit",::+2
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/config-audit.sh ] || fail "no config audit at this ref"

tmp="$(mktemp -d "${TMPDIR:?}/ev-alarm-dm.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'find "$tmp" -delete 2>/dev/null' EXIT
station="$tmp/station"
bridge="$tmp/bridge"
mkdir -p "$tmp/user" "$station" "$bridge" "$tmp/clone"
printf '{"allowFrom":["7"]}\n' > "$tmp/access.json"
printf 'PLAIN_SETTING=1\n' > "$tmp/clone/env-fixture"
outbox="$bridge/sessions/__chat__/outbox.jsonl"

watch() {
    env -u HIMMEL_CONFIG_AUDIT_DIR -u HIMMEL_CONFIG_ALERT_CMD -u HIMMEL_TEST_FIXTURE HOME="$tmp/user" HIMMEL_CONFIG_DIR="$station" \
        HIMMEL_CONFIG_AUDIT_ENV_FILE="$tmp/clone/env-fixture" HIMMELCTL_CACHE_DIR="$tmp/no-cache" \
        HIMMEL_CONFIG_AUDIT_REREAD_MS=0 BRIDGE_ROOT="$bridge" \
        TELEGRAM_ACCESS_PATH="$tmp/access.json" bash scripts/lib/config-audit.sh watch >/dev/null 2>&1
}
config() {
    printf '{"telegram":{"chats":{"needs-you":{"id":-1001234567999,"state":"reply"}}}%s}\n' "$1" > "$station/config.json"
}

echo "1. a watched key is lost while the file names another chat for such lines"
config ',"made":{"up":1}'
watch || fail "the healthy pass did not succeed"
config ''
watch || fail "the pass with a loss did not succeed"
grep -q 'made\.up' "$outbox" 2>/dev/null || fail "the alarm did not reach the private chat"

echo "2. the watched file is damaged"
: > "$outbox"
printf '{' > "$station/config.json"
watch || fail "the pass with a damaged file did not succeed"
grep -q 'config\.json' "$outbox" || fail "the alarm for a damaged file did not reach the private chat"
echo "3. the table of message kinds names the private chat for this alarm"
node -e 'const r = JSON.parse(require("fs").readFileSync("scripts/telegram/message-classes.json", "utf8")).kinds.find((k) => k.kind === "config-audit"); process.exit(r && r.group === "dm" ? 0 : 1)' \
    || fail "the table does not name the private chat for this alarm"
echo "EVIDENCE-CLAIM holds"
