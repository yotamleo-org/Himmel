#!/usr/bin/env bash
# scripts/luna/vault-stall-chief.sh tells the live T3 chief a vault stall or repair, and hands every other case to vault-stall-alert.sh (Telegram).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SINK="$ROOT/scripts/luna/vault-stall-chief.sh"
FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1 — $2"; FAILED=$((FAILED + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$2', got '$3'"; fi; }

command -v jq >/dev/null 2>&1 || { echo "SKIP all — jq not on PATH"; exit 0; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/vault-stall-chief.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
export VAULT_STALL_ALERT_STATE="$TMP/last-finding"
export MERGE_BLOCK_ALERT_CMD="$TMP/sender.sh"
export TELEGRAM_ACCESS_PATH="$TMP/access.json"
# shellcheck disable=SC2016  # the stub's own $1 and $2 stay literal
printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$1" "$2" >>"%s"\n' "$TMP/sent.log" >"$TMP/sender.sh"
chmod +x "$TMP/sender.sh"
printf '{"allowFrom":["4242"]}\n' >"$TMP/access.json"
mkdir -p "$TMP/bin" "$TMP/bridge/consoles"
cat > "$TMP/bin/bun" <<'EOF'
#!/usr/bin/env bash
[ "$3" = alert ] || exit 2
jq -e '(.thread | type == "string" and test("^thread:(mcp|project|delegated-task)(:[A-Za-z0-9_.%-]+)+$")) and (.name | type == "string") and (.checkout | type == "string") and (.project | type == "string")' "$BRIDGE_ROOT/consoles/live-chief.json" >/dev/null 2>&1 || exit 3
cat >> "$BRIDGE_ROOT/t3.log"
echo >> "$BRIDGE_ROOT/t3.log"
exit "${T3_RC:-0}"
EOF
chmod +x "$TMP/bin/bun"
export PATH="$TMP/bin:$PATH" BRIDGE_ROOT="$TMP/bridge" T3_SEND_BIN="$TMP/bin/bun"
LIVE="$TMP/bridge/consoles/live-chief.json"
live_record() { jq -cn --arg c "$ROOT" '{project: ($c | split("/") | last | ascii_downcase), checkout: $c, thread: "thread:mcp:opsdesk", name: "opsdesk", since: "2026-01-01T00:00:00.000Z"}'; }
live_record >"$LIVE"

count() { if [ -f "$1" ]; then grep -c . "$1"; else echo 0; fi; }
chief_case() {
    local rc=0
    rm -f "$TMP/sent.log" "$TMP/bridge/t3.log" "$VAULT_STALL_ALERT_STATE"
    HIMMEL_ALERT_KIND="$1" bash "$SINK" "$2" 2>/dev/null || rc=$?
    echo "$rc"
}

rc="$(chief_case cadence:vault-stall "msg one")"
assert_eq "C1 the live T3 chief gets the stall, Telegram is not used, exit 0" \
    "0 msg one 0" "$rc $(cat "$TMP/bridge/t3.log") $(count "$TMP/sent.log")"
rm -f "$LIVE"
rc="$(chief_case cadence:vault-stall "msg two")"
assert_eq "C2 no live chief: Telegram gets it, the chief nothing" "0 0 1" "$rc $(count "$TMP/bridge/t3.log") $(count "$TMP/sent.log")"
live_record >"$LIVE"
rc="$(chief_case cadence:qmd-reindex "msg four")"
assert_eq "C4 another cadence kind goes to Telegram even with a chief live" "0 0 1" "$rc $(count "$TMP/bridge/t3.log") $(count "$TMP/sent.log")"
rc="$(chief_case cadence:vault-stall-repair "vault-stall REPAIRED: x")"
assert_eq "C5 a stall repair goes to the live chief" \
    "0 vault-stall REPAIRED: x 0" "$rc $(cat "$TMP/bridge/t3.log") $(count "$TMP/sent.log")"
rc=0
bash "$SINK" 2>/dev/null || rc=$?
assert_eq "C6 empty message: rejected (2)" "2" "$rc"

if [ "$(uname -s)" = Linux ]; then
    rm -f "$TMP/sent.log" "$TMP/bridge/t3.log"
    rc=0
    env -u MERGE_BLOCK_ALERT_CMD HIMMEL_TEST_FIXTURE=1 HIMMEL_REAL_STATE_ASSUME_STATION=1 BRIDGE_ROOT='' \
        HIMMEL_ALERT_KIND=cadence:vault-stall bash "$SINK" "from a test" 2>/dev/null || rc=$?
    assert_eq "C7 the guard skips the chief and Telegram's refusal exits 77" "77 0" "$rc $(count "$TMP/bridge/t3.log")"
fi

rc="$(T3_RC=1 chief_case cadence:vault-stall-repair 'repair for T3')"
assert_eq "C9 an unconfirmed T3 send goes to the operator" \
    '0 repair for T3 1' "$rc $(cat "$TMP/bridge/t3.log") $(count "$TMP/sent.log")"
home_bridge="$TMP/home/.claude/handover/bridge"
mkdir -p "$home_bridge/consoles"
live_record > "$home_bridge/consoles/live-chief.json"
rc="$(unset BRIDGE_ROOT T3_SEND_BIN HIMMEL_TEST_FIXTURE; export HOME="$TMP/home"; chief_case cadence:vault-stall 'from a suite')"
assert_eq "C10 a suite with a stub sender and no bridge root never reaches the home T3 chief" \
    '0 0' "$rc $(count "$home_bridge/t3.log")"

printf '{"thread":"thread:mcp:chief-x"}\n' >"$TMP/bridge/consoles/chief-x.t3.json"
# shellcheck disable=SC2016  # the stub's own $3 stays literal
printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$3" "$(cat)" >>"%s"\n' "$TMP/bridge/t3.log" >"$TMP/t3-send.sh"
rm -f "$LIVE"
rc="$(MERGE_BLOCK_ALERT_T3_SEND="$TMP/t3-send.sh" chief_case cadence:vault-stall 'for the registered chief')"
assert_eq "C11 with no live chief known the registered T3 chief takes the stall" \
    '0 thread:mcp:chief-x|for the registered chief 0' "$rc $(cat "$TMP/bridge/t3.log") $(count "$TMP/sent.log")"

echo "----"
if [ "$FAILED" -eq 0 ]; then echo "PASS: vault-stall-chief ($0)"; else echo "FAIL: vault-stall-chief — $FAILED failed ($0)" >&2; exit 1; fi
