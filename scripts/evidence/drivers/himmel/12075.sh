#!/usr/bin/env bash
# evidence: the doctor's sudo chat check accepts three members only when Telegram confirms the operator, the sudo bot and the configured bridge bot among them, and still fails on a stranger, on a fourth member, without the key and when the second count of a three-member chat is refused
# verify: fix
# mutate: scripts/himmel-doctor.sh::sudo_bot=yes bridge_bot=yes count=3
set -u
# not-shown: what the live Telegram Bot API answers and the installed root helper on a station (https://github.com/yotamleo-org/Himmel)

no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }

src="${EVIDENCE_REPO:-$PWD}"
[ "$(id -u)" -ne 0 ] || setup "the helper's sandbox seam needs a non-root user"
w="$(mktemp -d "${TMPDIR:?}/ev-12075.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || setup "no real path"
root="$w/root"
etc="$root/etc/himmel"
mkdir -p "$etc/afk-sudo" "$w/home" || setup "no sandbox root"
(umask 077; printf 'TELEGRAM_BOT_TOKEN=%s:%s\n' 9 aaaaaaaaaaaaaaaaaaaaaaaaaa >"$etc/afk-sudo/notice-bot.env") || setup "no stub token"

cat >"$w/curl" <<'PY'
#!/usr/bin/env python3
import json, os, re, sys
cfg = sys.stdin.read()
here = os.path.dirname(os.path.abspath(sys.argv[0]))
with open(os.path.join(here, "chat.json")) as f:
    chat = json.load(f)
if "/getChatMemberCount" in cfg:
    counted = os.path.join(here, "counted")
    refused = chat["last_fails"] and os.path.exists(counted)
    open(counted, "w").close()
    print(json.dumps({"ok": False} if refused else {"ok": True, "result": chat["count"]}))
else:
    user = re.search(r"user_id=([0-9]+)", cfg).group(1)
    status = "member" if int(user) in chat["members"] else "left"
    print(json.dumps({"ok": True, "result": {"status": status}}))
PY
printf '#!/bin/sh\nAFK_SUDO_ROOT="%s" AFK_SUDO_CURL="%s" exec python3 -I "%s" "$@"\n' \
    "$root" "$w/curl" "$src/scripts/lib/afk-sudo/afk_sudo.py" >"$w/helper"
chmod 0755 "$w/curl" "$w/helper" || setup "no stubs"

row() {
    local label=$1 want=$2 key=$3 count=$4 members=$5 last_fails=${6:-false} out got
    printf '{"operator_id": 7, "notice_chat_id": -5%s}\n' "$key" >"$etc/afk-sudo.json"
    chmod 0644 "$etc/afk-sudo.json"
    printf '{"count": %s, "members": [%s], "last_fails": %s}\n' "$count" "$members" "$last_fails" >"$w/chat.json"
    rm -f "$w/counted"
    out="$(cd "$src" && env -i PATH="$PATH" HOME="$w/home" TMPDIR="$w" HIMMEL_DOCTOR_AFK_CONFIG="$etc/afk-sudo.json" \
        HIMMEL_DOCTOR_AFK_HELPER="$w/helper" bash scripts/himmel-doctor.sh --no-color --only C118 2>&1)"
    got="$(printf '%s\n' "$out" | sed -n 's/^ *\([A-Z]*\) *C118-sudo-chat: .*/\1/p' | head -n 1)"
    echo "$label: ${got:-no row} (expected $want)"
    [ "$got" = "$want" ] || no "$label gave ${got:-no row}, expected $want"
}

key=', "bridge_bot_id": 8'
row "operator, sudo bot and bridge bot" OK "$key" 3 "7, 9, 8"
row "a stranger in place of the bridge bot" FAIL "$key" 3 "7, 9, 6"
row "a stranger in place of the operator" FAIL "$key" 3 "6, 9, 8"
row "a fourth member" FAIL "$key" 4 "7, 9, 8, 6"
row "three members and no bridge_bot_id" FAIL "" 3 "7, 9, 8"
row "operator and sudo bot" OK "$key" 2 "7, 9"
row "operator and a stranger" FAIL "$key" 2 "7, 6"
row "three members and the last count request fails" FAIL "$key" 3 "7, 9, 8" true
echo "EVIDENCE-CLAIM holds"
