#!/usr/bin/env bash
# scripts/luna/vault-stall-chief.sh tells the live chief a vault stall or repair in
# its T3 Code thread, and hands every other case to vault-stall-alert.sh (Telegram).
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
export BRIDGE_ROOT="$TMP/bridge" PATH="$TMP/bin:$PATH"
export MERGE_BLOCK_ALERT_CMD="$TMP/sender.sh"
export TELEGRAM_ACCESS_PATH="$TMP/access.json"
mkdir -p "$TMP/bin" "$TMP/bridge/consoles"
cat >"$TMP/bin/bun" <<EOF
#!/usr/bin/env bash
[ "\$3" = alert ] || exit 2
printf '%s\n' "\$(cat)" >>"$TMP/t3.log"
exit "\${T3_RC:-0}"
EOF
# shellcheck disable=SC2016  # the stub's own $1 and $2 stay literal
printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$1" "$2" >>"%s"\n' "$TMP/sent.log" >"$TMP/sender.sh"
chmod +x "$TMP/bin/bun" "$TMP/sender.sh"
printf '{"allowFrom":["4242"]}\n' >"$TMP/access.json"

count() { if [ -f "$1" ]; then grep -c . "$1"; else echo 0; fi; }
live="$TMP/bridge/consoles/live-chief.json"
chief_case() {
    local rc=0
    rm -f "$TMP/sent.log" "$TMP/t3.log" "$VAULT_STALL_ALERT_STATE"
    if [ "$2" = live ]; then printf '{}\n' >"$live"; else rm -f "$live"; fi
    HIMMEL_ALERT_KIND="$1" bash "$SINK" "$3" 2>/dev/null || rc=$?
    echo "$rc"
}

rc="$(chief_case cadence:vault-stall live "msg one")"
assert_eq "C1 the live chief gets the stall as one message, Telegram is not used, exit 0" \
    "0 1 msg one 0" "$rc $(count "$TMP/t3.log") $(cat "$TMP/t3.log") $(count "$TMP/sent.log")"
rc="$(chief_case cadence:vault-stall none "msg two")"
assert_eq "C2 no live chief: Telegram gets it" "0 0 1" "$rc $(count "$TMP/t3.log") $(count "$TMP/sent.log")"
rc="$(T3_RC=1 chief_case cadence:vault-stall-repair live "msg three")"
assert_eq "C3 an unconfirmed T3 send goes to the operator" "0 1 1" "$rc $(count "$TMP/t3.log") $(count "$TMP/sent.log")"
rc="$(chief_case cadence:qmd-reindex live "msg four")"
assert_eq "C4 another cadence kind goes to Telegram even with a chief live" "0 0 1" "$rc $(count "$TMP/t3.log") $(count "$TMP/sent.log")"
rc="$(chief_case cadence:vault-stall-repair live "vault-stall REPAIRED: x")"
assert_eq "C5 a stall repair goes to the live chief" \
    "0 1 vault-stall REPAIRED: x 0" "$rc $(count "$TMP/t3.log") $(cat "$TMP/t3.log") $(count "$TMP/sent.log")"
rc="$(chief_case cadence:for-you live "msg five")"
assert_eq "C11 a stall that is kept as an alert row goes to the live chief too" \
    "0 1 msg five 0" "$rc $(count "$TMP/t3.log") $(cat "$TMP/t3.log") $(count "$TMP/sent.log")"
rc=0
bash "$SINK" 2>/dev/null || rc=$?
assert_eq "C6 empty message: rejected (2)" "2" "$rc"

if [ "$(uname -s)" = Linux ]; then
    rm -f "$TMP/sent.log" "$TMP/t3.log"
    rc=0
    env -u MERGE_BLOCK_ALERT_CMD HIMMEL_TEST_FIXTURE=1 HIMMEL_REAL_STATE_ASSUME_STATION=1 BRIDGE_ROOT='' \
        HIMMEL_ALERT_KIND=cadence:vault-stall bash "$SINK" "from a test" 2>/dev/null || rc=$?
    assert_eq "C7 a test reaches no chief, and Telegram's refusal exits 77" "77 0" "$rc $(count "$TMP/t3.log")"
fi

home_bridge="$TMP/home/.claude/handover/bridge"
mkdir -p "$home_bridge/consoles"
printf '{}\n' > "$home_bridge/consoles/live-chief.json"
rc="$(unset BRIDGE_ROOT HIMMEL_TEST_FIXTURE; export HOME="$TMP/home"; chief_case cadence:vault-stall none 'from a suite')"
assert_eq "C10 a suite with a stub sender and no bridge root never reaches the home T3 chief" \
    '0 0 1' "$rc $(count "$TMP/t3.log") $(count "$TMP/sent.log")"

echo "----"
if [ "$FAILED" -eq 0 ]; then echo "PASS: vault-stall-chief ($0)"; else echo "FAIL: vault-stall-chief — $FAILED failed ($0)" >&2; exit 1; fi
