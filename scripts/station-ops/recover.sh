#!/usr/bin/env bash
# recover.sh - the user-side half of the reboot-recover station op.
# Run by the user unit himmel-recover.service (installed by reboot-recover.sh) at the operator's login. Acts only
# when root armed a marker (/var/lib/himmel/reboot-recover.json) for THIS user, and only once per arming:
#   1. checks the services (default telegram-bridge.service; HIMMEL_RECOVER_SERVICES overrides), starting one that is down
#   2. verifies the Telegram bridge (<repo>/scripts/telegram/restart-bridge.sh status)
#   3. records the arming as used, then sends the one T3 chief registered with the marker's doc a message (<repo>/scripts/t3/t3-send.sh)
#   4. sends a one-message status: through chief-route.ts reply --kind (recover-failed when the exit code will be
#      non-zero, else recover-ok) when the bridge is up; else straight to the bot API (token and operator id as afk-run reads them)
# With no marker, a marker for another user, or an arming already recovered: prints why and does nothing (exit 0).
# Exit 0 normally; 1 when the marker is unreadable or a step the marker asked for failed (the status still goes out).
# Env (test seams, all optional): HIMMEL_RECOVER_ROOT (path prefix for /var/lib/himmel and /etc/himmel),
# HIMMEL_RECOVER_STATE (state dir), HIMMEL_RECOVER_BRIDGE_TIMEOUT, HIMMEL_RECOVER_T3_WAIT (probe seconds, at most 120), HIMMEL_RECOVER_T3_PROBE, T3_SEND_BIN, TELEGRAM_ENV, AFK_TELEGRAM_API.
set -u
RR=${HIMMEL_RECOVER_ROOT:-}
marker="$RR/var/lib/himmel/reboot-recover.json"
state_dir=${HIMMEL_RECOVER_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/himmel}
done_file="$state_dir/recover-done"

if [ ! -f "$marker" ]; then echo "recover: no marker, nothing to do"; exit 0; fi
mkdir -p "$state_dir" 2>/dev/null && [ -w "$state_dir" ] || { echo "recover: cannot record completion in $state_dir; not recovering" >&2; exit 1; }
exec 9> "$state_dir/recover.lock"
lock_rc=0
flock -n 9 || lock_rc=$? # gnu-ok: Linux only # prim-ok: a user-side Linux unit, sources no libs
[ "$lock_rc" -ne 1 ] || { echo "recover: already running; nothing to do"; exit 0; }
[ "$lock_rc" -eq 0 ] || { echo "recover: cannot take $state_dir/recover.lock (lock call exit $lock_rc)" >&2; exit 1; }
fields=$(python3 -I -c 'import json, sys
m = json.load(open(sys.argv[1]))
print("\n".join(str(m[k]) for k in ("user", "doc", "repo", "armed_at")))' "$marker" 2>/dev/null) || { echo "recover: the marker $marker is unreadable" >&2; exit 1; }
{ read -r m_user; read -r m_doc; read -r m_repo; read -r m_armed; } <<< "$fields"
if [ "$m_user" != "$(id -un)" ]; then echo "recover: the marker is for $m_user, not $(id -un); nothing to do"; exit 0; fi
if [ -f "$done_file" ] && [ "$(cat "$done_file")" = "$m_armed" ]; then echo "recover: this arming was already recovered; nothing to do"; exit 0; fi

rc=0
svc_report=''
for svc in ${HIMMEL_RECOVER_SERVICES:-telegram-bridge.service}; do
    if systemctl --user is-active --quiet "$svc"; then svc_report="$svc_report $svc=up"
    else
        systemctl --user start "$svc" >/dev/null 2>&1
        sleep 1
        if systemctl --user is-active --quiet "$svc"; then svc_report="$svc_report $svc=started"
        else svc_report="$svc_report $svc=DOWN"; rc=1; fi
    fi
done

if bash "$m_repo/scripts/telegram/restart-bridge.sh" status --repo "$m_repo" >/dev/null 2>&1; then bridge=up
else bridge=DOWN; rc=1; fi

t3_wait=${HIMMEL_RECOVER_T3_WAIT:-120}
case $t3_wait in ''|*[!0-9]*) t3_wait=120 ;; esac
if [ "${#t3_wait}" -gt 3 ] || [ "$((10#$t3_wait))" -gt 120 ]; then t3_wait=120; fi
if [ -n "${HIMMEL_RECOVER_T3_PROBE:-}" ]; then read -ra t3_probe <<< "$HIMMEL_RECOVER_T3_PROBE"
else t3_probe=("${T3_SEND_BIN:-$HOME/.t3/bin/t3}" thread show); fi
probe() {
    local end=$((SECONDS + 10#$t3_wait)) left answer
    while :; do
        left=$((end - SECONDS))
        [ "$left" -le 10 ] || left=10
        [ "$left" -ge 1 ] || left=1
        answer=$(timeout -k 2 "$left" "${t3_probe[@]}" "$1" 2>&1) && return 0 # gnu-ok: Linux only # prim-ok: a user-side Linux unit, sources no libs
        case $answer in *'no longer available'*) return 2 ;; esac
        left=$((end - SECONDS))
        [ "$left" -gt 0 ] || return 1
        [ "$left" -le 5 ] || left=5
        sleep "$left"
    done
}

name=$(basename "$m_doc"); name=${name:0:80}
reopen='unsettle it in T3 Code, or open a new thread and register it as chief'
register='register the chief thread, then give /op chief-restart'
state=none why='' advice=''
wake() {
    local thread out send_rc msg="$state_dir/recover-wake.msg"
    [ -f "$m_doc" ] || { why="no such doc" advice="arm again with a doc that exists"; return; }
    thread=$(bash "$m_repo/scripts/t3/chief-thread.sh" --doc "$m_doc" 2>&1) || {
        send_rc=$?
        case "$send_rc $thread" in
            3*'more than one'*) why="two or more chiefs are registered with this doc" ;;
            3*) why="no chief is registered with this doc" ;;
            *) why="the chief registry cannot be read" ;;
        esac
        advice=$register; return
    }
    probe "$thread"
    case $? in
        0) ;;
        2) why="the thread is gone" advice=$reopen; return ;;
        *) why="T3 not reachable after ${t3_wait}s" advice='open T3 Code, then give /op chief-restart again'; return ;;
    esac
    printf 'Reboot recovery (arming %s): reload your handover doc %s and continue from it.\n' "$m_armed" "$m_doc" > "$msg" \
        || { why="cannot write the message in the state directory" advice='give /op chief-restart'; return; }
    out=$(bash "$m_repo/scripts/t3/t3-send.sh" --refuse-settled "$thread" "$msg" 2>&1)
    send_rc=$?
    case $'\n'$out in *$'\n'"sent $thread "*) state=sent; return ;; esac
    [ "$send_rc" -ne 6 ] || { why="the thread is settled" advice=$reopen; return; }
    case $out in *'WRITE_STATE: unknown'* | *'ALREADY_SENT '*) send_rc=124 ;; esac
    [ "$send_rc" -lt 124 ] || { state=unknown; return; }
    why=$(printf '%s' "$out" | tail -n 1) advice='give /op chief-restart'
}
if ! printf '%s\n' "$m_armed" 2>/dev/null > "$done_file"; then
    echo "recover: cannot record completion in $done_file" >&2
    chief="NOT woken from $name: cannot record completion, so nothing was sent; the next login tries again"; rc=1
else
    wake
    case $state in
        sent) chief="sent the T3 chief thread a message to reload $name" ;;
        unknown) chief="may have been sent, look at the thread before you repeat ($name)"; rc=1 ;;
        *)  why=${why//$'\n'/ }
            chief="NOT woken from $name: ${why:0:100}; $advice; this arming is used; to arm the same doc again, disarm first, then arm"; rc=1 ;;
    esac
fi

status="reboot recovery on $(hostname -s): services$svc_report; bridge $bridge; chief $chief"
echo "recover: $status"

env_file=${TELEGRAM_ENV:-$HOME/.claude/channels/telegram/.env}
chat=$(python3 -I -c 'import json, sys
print(int(json.load(open(sys.argv[1])).get("operator_id") or 0) or "")' "$RR/etc/himmel/afk-sudo.json" 2>/dev/null)
token=$(sed -n 's/^TELEGRAM_BOT_TOKEN[[:space:]]*=[[:space:]]*//p' "$env_file" 2>/dev/null | tr -d '"'"'"' \r' | grep -m1 .)
if [ "$rc" -ne 0 ]; then kind=recover-failed; else kind=recover-ok; fi
sent=0
bridge_timeout=${HIMMEL_RECOVER_BRIDGE_TIMEOUT:-30}
case $bridge_timeout in ''|*[!0-9]*) bridge_timeout=30 ;; esac
if [ "${#bridge_timeout}" -gt 2 ] || [ "$((10#$bridge_timeout))" -lt 1 ] || [ "$((10#$bridge_timeout))" -gt 30 ]; then bridge_timeout=30; fi
[ -d "$HOME/.bun/bin" ] && case ":$PATH:" in *":$HOME/.bun/bin:"*) ;; *) PATH="$PATH:$HOME/.bun/bin" ;; esac
if [ -n "$chat" ] && [ "$bridge" = up ] && command -v bun >/dev/null 2>&1 \
    && timeout -k 5 "$bridge_timeout" bun "$m_repo/scripts/telegram/chief-route.ts" reply --kind "$kind" "$chat" "$status" >/dev/null 2>&1; then # gnu-ok: Linux only # prim-ok: a user-side Linux unit, sources no libs
    sent=1
fi
if [ "$sent" = 1 ]; then :
elif [ -n "$chat" ] && [ -n "$token" ]; then
    printf 'url = "%s/bot%s/sendMessage"\n' "${AFK_TELEGRAM_API:-https://api.telegram.org}" "$token" \
        | curl -sS -m 10 -o /dev/null -K - --data-urlencode "chat_id=$chat" --data-urlencode "text=$status" >/dev/null \
        || echo "recover: the Telegram status could not be sent" >&2
else
    echo "recover: no bridge token or operator id; status not sent" >&2
fi
exit $rc
