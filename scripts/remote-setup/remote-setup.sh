#!/usr/bin/env bash
# shellcheck disable=SC2034  # the OPT_* flags are read by the part functions as they are built
# shellcheck disable=SC2016  # the jq programs are single-quoted on purpose: $name there is jq's, not the shell's
# remote-setup.sh: set up the remote pieces of a himmel station from one entry.
#
#   bash scripts/remote-setup/remote-setup.sh bot [--replace]
#   bash scripts/remote-setup/remote-setup.sh away [--off]
#   bash scripts/remote-setup/remote-setup.sh sudo [--replace]
#   bash scripts/remote-setup/remote-setup.sh monitor
#   bash scripts/remote-setup/remote-setup.sh status [--json]
#
# Run each writing part in a separate plain Terminal (not inside Claude, not with !), from your
# himmel folder. Every run ends with one `DONE: ...` (exit 0) or one `FIX: ...` (exit 3) line;
# a usage error exits 2. `status` only reads. See docs/setup/remote-setup.md.
#
# bash 3.2-safe.

RS_SELF_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib.sh
. "$RS_SELF_DIR/lib.sh"

rs_usage() {
    {
        case "${1:-}" in
            bot) echo "usage: remote-setup.sh bot [--replace]" ;;
            away) echo "usage: remote-setup.sh away [--off]" ;;
            sudo) echo "usage: remote-setup.sh sudo [--replace]" ;;
            monitor) echo "usage: remote-setup.sh monitor" ;;
            status) echo "usage: remote-setup.sh status [--json]" ;;
            *) echo "usage: remote-setup.sh {bot|away|sudo|monitor|status} [--replace] [--json] [--off]" ;;
        esac
    } >&2
    RS_FINISHED=1
    exit 2
}

rs_flag_allowed() {
    case "$1:$2" in
        bot:--replace | sudo:--replace | away:--off | status:--json) return 0 ;;
    esac
    return 1
}

OPT_REPLACE=0
OPT_OFF=0
OPT_JSON=0

SUB=${1:-}
case "$SUB" in
    bot | away | sudo | monitor | status) shift ;;
    *) rs_usage ;;
esac
for a in "$@"; do
    rs_flag_allowed "$SUB" "$a" || rs_usage "$SUB"
    case "$a" in
        --replace) OPT_REPLACE=1 ;;
        --off) OPT_OFF=1 ;;
        --json) OPT_JSON=1 ;;
    esac
done

rs_later() {
    rs_fix "$1 is not part of this himmel version yet: it arrives in a later update, so run /himmel-ops:himmel-update now and then, and see docs/setup/remote-setup.md"
}

cmd_away() { rs_later "part 2 (away launches)"; }
cmd_sudo() { rs_later "part 3 (sudo bot)"; }

rs_create_allowlist() (
    local dir=${1%/*} tmp
    umask 077
    mkdir -p "$dir" || exit 1
    tmp=$(mktemp "$dir/.access.json.XXXXXX") || exit 1
    trap 'rm -f "$tmp"' EXIT
    printf '{"allowFrom":["%s"]}\n' "$2" > "$tmp" || exit 1
    node -e 'require("fs").linkSync(process.argv[1], process.argv[2])' "$tmp" "$1"
)

cmd_bot() {
    rs_preflight curl jq node bun
    local access="$HOME/.claude/channels/telegram/access.json"
    local access_id tok="" pasted=0 stored_tok stored_id="" prev_tok="" conflict crc err out rc detail lbl doc state

    access_id=$(rs_access_id "$access") \
        || rs_fix "$(rs_tilde "$access") must hold exactly one Telegram id, like {\"allowFrom\":[\"123456789\"]}, and it does not: it was left unchanged. Fix it or move it away, then run the same command again"
    rs_step "checked the tools and access.json"

    rs_secret tok "Paste the bot token from @BotFather (or press Enter to keep the one already stored):" \
        || rs_fix "no token was entered: run the same command again and paste the token from @BotFather"
    stored_tok=$(rs_stored_token)
    if [ -n "$tok" ]; then
        rs_token_shape_ok "$tok" \
            || rs_fix "that is not a bot token: copy the whole token from @BotFather again, it looks like 123456789 then a colon then 35 letters and digits"
        pasted=1
    else
        [ -n "$stored_tok" ] || rs_fix "no bot token is stored yet: run the same command again and paste the token from @BotFather"
        tok=$stored_tok
    fi
    RS_TOKEN=$tok
    tok=""
    rs_getme
    rs_step "the token works (@$RS_BOT_USER, bot id $RS_BOT_ID)"

    if [ "$pasted" = 1 ]; then
        conflict=$(rs_role_check "$RS_BOT_ID" main)
        crc=$?
        if [ "$crc" -eq 2 ]; then
            rs_fix "the other bots' ids could not be checked: run the same command again, and if it repeats tell your chief"
        elif [ "$crc" -eq 1 ]; then
            rs_fix "this bot is already your ${conflict%%|*} bot: each role needs its own bot, so make a new one with @BotFather (send /newbot) for the main bot, then run the same command again"
        fi
        case "$stored_tok" in [0-9]*:*) stored_id=${stored_tok%%:*} ;; esac
        if [ -n "$stored_id" ] && [ "$stored_id" != "$RS_BOT_ID" ] && [ "$OPT_REPLACE" != 1 ]; then
            rs_fix "a different main bot is already set up (bot id $stored_id): to switch to @$RS_BOT_USER on purpose, run: bash scripts/remote-setup/remote-setup.sh bot --replace"
        fi

        if [ "$RS_TOKEN" = "$stored_tok" ]; then
            rs_step "the token is already stored" skip
        else
            prev_tok=$stored_tok
            err=$(printf '%s\n' "$RS_TOKEN" | rs_store_token 2>&1) \
                || rs_fix "the token could not be saved (${err#store refused: }): fix that, then run the same command again"
            out=$(node "$RS_ROOT/scripts/himmelctl/bin.js" status --items distinct-tokens --json 2> /dev/null)
            rc=$?
            state=$(printf '%s' "$out" | jq -r '[.items[]? | select(.id == "distinct-tokens")] | first | .severity // ""' 2> /dev/null)
            if [ "$rc" -ne 0 ] || [ -z "$state" ]; then
                rs_fix "the new token is saved, but it could not be checked against your other bots because himmelctl status gave no answer: run the same command again, and if it repeats tell your chief"
            fi
            case "$state" in
                degraded | red)
                    detail=$(rs_clean "$(printf '%s' "$out" | jq -r '[.items[] | select(.id == "distinct-tokens")] | first | .detail // ""' 2> /dev/null)")
                    if [ -n "$prev_tok" ]; then
                        if printf '%s\n' "$prev_tok" | rs_store_token > /dev/null 2>&1; then
                            rs_fix "the new token collides with another bot (${detail:0:160}), so the previous token was restored: make a new bot with @BotFather (send /newbot), then run the same command again"
                        fi
                        rs_fix "the new token collides with another bot (${detail:0:160}) and the previous token could NOT be put back, so the new token is still saved: put your previous token back into $(rs_tilde "$HOME")/.claude/channels/telegram/.env by hand, then run the same command again"
                    fi
                    if rs_store_remove > /dev/null 2>&1; then
                        rs_fix "the new token collides with another bot (${detail:0:160}), so it was removed again: make a new bot with @BotFather (send /newbot), then run the same command again"
                    fi
                    rs_fix "the new token collides with another bot (${detail:0:160}) and could NOT be removed again: delete the TELEGRAM_BOT_TOKEN line in $(rs_tilde "$HOME")/.claude/channels/telegram/.env by hand, then run the same command again"
                    ;;
            esac
            rs_step "the token is saved"
        fi
        prev_tok=""
        stored_tok=""
    fi

    if [ "$pasted" = 1 ] || [ -z "$access_id" ]; then
        rs_pair
        lbl=$(printf '%s' "$RS_PAIR_LABEL" | LC_ALL=C tr -d '\000-\037\177')
        rs_step "paired with ${lbl:0:40} (Telegram id $RS_PAIR_ID)"
        if [ -z "$access_id" ]; then
            access_id=$(rs_access_id "$access") \
                || rs_fix "access.json appeared during pairing and must be a regular file listing one Telegram account. Check it and run the same command again"
        fi
        if [ -z "$access_id" ]; then
            rs_create_allowlist "$access" "$RS_PAIR_ID" 2> /dev/null \
                || rs_fix "the allowlist could not be written to $(rs_tilde "$access"): check that the folder is writable (an allowlist that appeared meanwhile is left unchanged), then run the same command again"
            rs_step "the allowlist lists only your Telegram id ($RS_PAIR_ID)"
        elif [ "$access_id" != "$RS_PAIR_ID" ]; then
            rs_fix "access.json already lists a different Telegram account than the one that pressed Start, and it was left unchanged: press Start from the account it lists, or have your chief fix access.json, then run the same command again"
        fi
    else
        rs_step "pairing" skip
    fi

    out=$(node "$RS_ROOT/scripts/himmelctl/bin.js" bridge enable 2> /dev/null)
    rc=$?
    if [ "$rc" -ne 0 ] || [ "$(printf '%s' "$out" | jq -r '.ok == true' 2> /dev/null)" != true ]; then
        detail=$(rs_clean "$(printf '%s' "$out" | jq -r '.detail // "no detail"' 2> /dev/null)")
        rs_fix "the bridge could not be turned on (${detail:0:200}): fix that, then run the same command again"
    fi
    rs_step "the bridge is on and set to start again after a reboot"

    doc=$("$BASH" "$RS_SELF_DIR/remote-setup.sh" status --json 2> /dev/null)
    if [ "$(printf '%s' "$doc" | jq -r '.parts[0].state // "error"' 2> /dev/null)" != ok ]; then
        detail=$(rs_clean "$(printf '%s' "$doc" | jq -r '.parts[0].detail // "no detail"' 2> /dev/null)")
        rs_fix "the bridge is not healthy yet (${detail:0:200}): wait a minute, then run the same command again"
    fi
    rs_step "the status check passes"
    rs_done "bot — @$RS_BOT_USER (id $RS_BOT_ID) reachable, bridge running, survives reboot"
}

monitor_stored() {
    node -e '
const fs = require("fs");
const roles = require(process.argv[1]);
const key = process.argv[2];
let raw = "";
try { raw = fs.readFileSync(roles.mainEnvFile({ home: process.env.HOME, env: process.env }), "utf8"); } catch (e) { process.exit(e && e.code === "ENOENT" ? 0 : 1); }
for (const line of raw.split(/\r?\n/)) {
  const m = /^\s*(?:export\s+)?([A-Z_]+)\s*=\s*(.*?)\s*$/.exec(line);
  if (m && m[1] === key) { process.stdout.write(m[2].replace(/^(["\x27])(.*)\1$/, (_all, _quote, inner) => inner)); break; }
}
' "$RS_ROOT/scripts/himmelctl/lib/bot-roles.js" "$1"
}

monitor_store() {
    node -e '
const fs = require("fs");
const path = require("path");
const cp = require("child_process");
const root = process.argv[1];
const key = process.argv[2];
const store = require(root + "/scripts/himmelctl/lib/secret-store.js");
const value = fs.readFileSync(0, "utf8").replace(/\r?\n$/, "");
const gitCheckIgnore = (f) => cp.spawnSync("git", ["check-ignore", "-q", f], { cwd: path.dirname(f) }).status === 0;
const ctx = { home: process.env.HOME, himmelRoot: root, projectRoot: root, env: process.env, gitCheckIgnore };
try {
  if (value === "") store.remove(key, ctx); else store.write(key, value, ctx);
} catch (e) {
  process.stderr.write("store refused: " + (e && e.message ? e.message : "unknown") + "\n");
  process.exit(1);
}
' "$RS_ROOT" "$1"
}

cmd_monitor() {
    rs_preflight curl jq node
    local chat="" tok="" out type title members_post status prev_chat err
    rs_secret chat "Paste the monitoring group's chat id (a negative number such as -1001234567890):" \
        || rs_fix "no chat id was entered: run the same command again and paste the monitoring group's chat id; nothing was written"
    [[ $chat =~ ^-[0-9]{1,15}$ ]] \
        || rs_fix "that is not a group chat id: a group's id is a negative number such as -1001234567890. Nothing was written"
    rs_secret tok "Paste the monitor bot's token from @BotFather (a second bot, not your main one):" \
        || rs_fix "no token was entered: run the same command again and paste the monitor bot's token; nothing was written"
    rs_token_shape_ok "$tok" \
        || rs_fix "that is not a bot token: copy the whole token from @BotFather again, it looks like 123456789 then a colon then 35 letters and digits. Nothing was written"
    [ "$tok" != "$(rs_stored_token)" ] \
        || rs_fix "that is your main bot's token: the monitoring group needs a second bot, so make one with @BotFather (send /newbot). Nothing was written"
    RS_TOKEN=$tok
    tok=""
    rs_getme
    rs_step "the monitor bot works (@$RS_BOT_USER)"
    out=$(rs_tg getChat "{\"chat_id\":$chat}") || rs_tg_fail "$out" "the group check"
    type=$(printf '%s' "$out" | jq -r '.result.type // ""' 2>/dev/null)
    case "$type" in
        group | supergroup) ;;
        *) rs_fix "chat $chat is not a group (Telegram says ${type:-nothing}): use the monitoring group's id. Nothing was written" ;;
    esac
    title=$(rs_clean "$(printf '%s' "$out" | jq -r '.result.title // ""' 2>/dev/null)")
    members_post=$(printf '%s' "$out" | jq -r '.result.permissions.can_send_messages != false' 2>/dev/null)
    out=$(rs_tg getChatMember "{\"chat_id\":$chat,\"user_id\":$RS_BOT_ID}") || rs_tg_fail "$out" "the membership check"
    status=$(printf '%s' "$out" | jq -r 'if .result.status == "restricted" and (.result.can_send_messages != true or .result.is_member != true) then "muted" else .result.status // "" end' 2>/dev/null)
    [ "$status" != member ] || [ "$members_post" = true ] || status=muted
    case "$status" in
        member | restricted | administrator | creator) ;;
        *) rs_fix "@$RS_BOT_USER is not a member of ${title:0:60} that may post there: add it to the monitoring group, then run the same command again. Nothing was written" ;;
    esac
    rs_step "the monitor bot is in the group ${title:0:60} and may post there"

    prev_chat=$(monitor_stored TELEGRAM_MONITOR_CHAT_ID) \
        || rs_fix "the bridge settings file could not be read, so nothing was written: check that $(rs_tilde "$HOME")/.claude/channels/telegram/.env is yours and readable, then run the same command again"
    err=$(printf '%s\n' "$chat" | monitor_store TELEGRAM_MONITOR_CHAT_ID 2>&1) \
        || rs_fix "the chat id could not be saved (${err#store refused: }). Nothing was written"
    if ! err=$(printf '%s\n' "$RS_TOKEN" | monitor_store TELEGRAM_MONITOR_BOT_TOKEN 2>&1); then
        printf '%s\n' "$prev_chat" | monitor_store TELEGRAM_MONITOR_CHAT_ID > /dev/null 2>&1 \
            || rs_fix "the token could not be saved (${err#store refused: }) and the chat id could NOT be put back: delete the TELEGRAM_MONITOR_CHAT_ID line in $(rs_tilde "$HOME")/.claude/channels/telegram/.env by hand, then run the same command again"
        rs_fix "the token could not be saved (${err#store refused: }), so the chat id was put back as it was"
    fi
    rs_step "both values are saved"
    rs_done "monitoring: ok ${title:0:60}. Restart the bridge so it starts posting there: bash scripts/telegram/restart-bridge.sh"
}

rs_part_table() {
    cat <<'EOF'
1|Main bot|bridge-health bridge-persistence distinct-tokens|bash scripts/remote-setup/remote-setup.sh bot|docs/setup/remote-setup.md#part-1
2|Away launches|local|node scripts/himmelctl/bin.js bypass on|docs/internals/bypass-launch-route.md
3|Sudo bot|local|sudo bash scripts/lib/afk-sudo/install.sh --user "$USER"|docs/internals/afk-sudo.md
EOF
}

rs_iso() {
    date -u -d "@$1" '+%Y-%m-%d %H:%M UTC' 2> /dev/null || date -u -r "$1" '+%Y-%m-%d %H:%M UTC'
}

rs_away_read() {
    local conf="$HOME/.himmel/state/bypass-service/config" bucket f exp pid renew now left args form
    L_STATE=off L_DETAIL="not set up as a service (optional; a launcher started by hand is not seen here)" L_CMD=""
    bucket=$(sed -n 's/^bucket=//p' "$conf" 2> /dev/null | head -n 1)
    [ -n "$bucket" ] || return 0
    if [ -e "$bucket/bypass-queue/stop" ]; then L_DETAIL="turned off (optional)"; return 0; fi
    L_CMD="node scripts/himmelctl/bin.js bypass status"
    f="$bucket/bypass-queue/.expiry"
    if [ ! -f "$f" ] || [ -L "$f" ]; then
        L_STATE=partial L_DETAIL="turned on, but the away launcher has left no expiry record yet: is it running?"
        return 0
    fi
    exp=$(sed -n 's/^expires=//p' "$f" | head -n 1)
    pid=$(sed -n 's/^pid=//p' "$f" | head -n 1)
    renew=$(sed -n 's/^renew=//p' "$f" | head -n 1)
    case "$renew" in auto) form="auto" ;; tap) form="on your tap" ;; *) form="never" ;; esac
    now=$(date +%s)
    case "$exp" in
        '' | *[!0-9]*) ;;
        *)
            if [ "$exp" -le "$now" ]; then
                L_STATE=partial L_DETAIL="the away lease ended $(rs_iso "$exp")"
                return 0
            fi ;;
    esac
    args=""
    case "$pid" in
        '' | *[!0-9]*) ;;
        *) kill -0 "$pid" 2> /dev/null && args=$(ps -p "$pid" -o args= 2> /dev/null) ;;
    esac
    case "$args" in
        *bypass-launchd.sh*) ;;
        *) L_STATE=partial L_DETAIL="the away launcher is not running: start it again from your own terminal"; return 0 ;;
    esac
    if [ -f "$bucket/bypass-queue/.hold" ]; then L_STATE=partial L_DETAIL="the away launcher is on hold after an update and launches nothing until it is restarted"; return 0; fi
    case "$exp" in
        forever) L_STATE=ok L_DETAIL="running as a service, no end date"; L_CMD=""; return 0 ;;
        '' | *[!0-9]*) L_STATE=partial L_DETAIL="the expiry record cannot be read"; return 0 ;;
    esac
    left=$(( (exp - now) / 3600 ))
    L_STATE=ok L_CMD=""
    L_DETAIL="armed until $(rs_iso "$exp"), renews: $form"
    [ "$left" -ge 24 ] || L_DETAIL="armed until $(rs_iso "$exp") (ends in $left h), renews: $form"
}

rs_sudo_read() {
    local root="${RS_AFK_ROOT:-}" helper conf row enabled op kind missing=""
    helper="$root/usr/local/libexec/himmel/afk-sudo"
    conf="$root/etc/himmel/afk-sudo.json"
    L_STATE=off L_DETAIL="not set up (optional)" L_CMD=""
    [ -e "$helper" ] || [ -e "$conf" ] || return 0
    L_STATE=partial L_CMD="sudoedit /etc/himmel/afk-sudo.json"
    [ -x "$helper" ] || L_CMD='sudo bash scripts/lib/afk-sudo/install.sh --user "$USER"'
    row=$(jq -r 'def set_: (. // 0 | tostring) as $v | $v != "0" and $v != ""; [(.enabled == true), (.operator_id | set_), ((.run.enabled == true) or (.grant.enabled == true) or (.ops.enabled == true) or ((.classes // {}) | length > 0))] | map(tostring) | join(" ")' "$conf" 2> /dev/null) || row=""
    if [ -z "$row" ]; then
        L_DETAIL="installed, but its settings file cannot be read here"
        return 0
    fi
    # shellcheck disable=SC2086
    set -- $row
    enabled=$1 op=$2 kind=$3
    [ "$enabled" = true ] || missing="not enabled"
    [ "$op" = true ] || missing="${missing:+$missing, }no operator set"
    [ "$kind" = true ] || missing="${missing:+$missing, }no kind of request switched on"
    [ -x "$helper" ] || missing="${missing:+$missing, }approval helper missing"
    if [ -n "$missing" ]; then
        L_DETAIL="installed, not finished: $missing"
        return 0
    fi
    L_STATE=ok L_CMD=""
    L_DETAIL="switched on; not checked here: the notice bot's token, which only root can read"
}

rs_items_shipped_all() {
    local i
    for i in "$@"; do
        case " $RS_ITEMS_SHIPPED " in *" $i "*) ;; *) return 1 ;; esac
    done
    return 0
}

rs_part_json() {
    jq -nc --argjson part "$1" --arg name "$2" --arg state "$3" --arg detail "$4" --arg command "$5" --arg guide "$6" --arg error "${7:-}" \
        '{part: $part, name: $name, state: $state, detail: $detail, command: (if $command == "" then null else $command end), guide: $guide}
         + (if $error == "" then {} else {error: $error} end)'
}

cmd_status() {
    rs_preflight node jq
    local num name items command guide ids="" csv raw="" qerr="" qrc
    while IFS='|' read -r num name items command guide; do
        # shellcheck disable=SC2086
        rs_items_shipped_all $items && ids="$ids $items"
    done <<EOF
$(rs_part_table)
EOF
    csv=$(printf '%s' "$ids" | tr -s ' ' ',' | sed 's/^,//')
    raw=$(node "$RS_ROOT/scripts/himmelctl/bin.js" status --items "$csv" --json 2>/dev/null)
    qrc=$?
    if [ "$qrc" -ne 0 ]; then
        qerr="himmelctl status failed (exit $qrc)"
    elif ! printf '%s' "$raw" | jq -e '.items | type == "array"' >/dev/null 2>&1; then
        qerr="himmelctl status gave no readable answer"
    fi

    local parts="" part1_state="" state detail cmdline err obj item row sev idetail greens nas others missing first_bad detail_ok
    while IFS='|' read -r num name items command guide; do
        err=""
        cmdline=""
        L_CMD=""
        # shellcheck disable=SC2086
        if [ "$items" = local ]; then
            case "$num" in 2) rs_away_read ;; 3) rs_sudo_read ;; esac
            state=$L_STATE
            detail=$L_DETAIL
            case "$state" in off | partial) cmdline=${L_CMD:-$command} ;; esac
        elif ! rs_items_shipped_all $items; then
            state=skipped
            detail="arrives in a later update"
        elif [ -n "$qerr" ]; then
            state=error
            detail="could not read this part's status"
            err=$qerr
        else
            greens=0 nas=0 others=0 missing="" first_bad="" detail_ok=""
            for item in $items; do
                row=$(printf '%s' "$raw" | jq -c --arg id "$item" '[.items[] | select(.id == $id)] | first // empty')
                if [ -z "$row" ]; then
                    missing="${missing:+$missing, }$item"
                    continue
                fi
                sev=$(printf '%s' "$row" | jq -r '.severity // "n/a"')
                idetail=$(rs_clean "$(printf '%s' "$row" | jq -r '.detail // ""')")
                case "$sev" in
                    green) greens=$((greens + 1)); [ -z "$detail_ok" ] && detail_ok=${idetail:0:160} ;;
                    n/a) nas=$((nas + 1)); [ -z "$first_bad" ] && first_bad="$item: ${idetail:0:160}" ;;
                    *) others=$((others + 1)); [ -z "$first_bad" ] && first_bad="$item: ${idetail:0:160}" ;;
                esac
            done
            if [ -n "$missing" ]; then
                state=error
                detail="could not read this part's status"
                err="himmelctl status had no answer for $missing"
            elif [ "$others" -eq 0 ] && [ "$nas" -eq 0 ]; then
                state=ok
                detail=${detail_ok:-ok}
                cmdline=""
            elif [ "$greens" -eq 0 ] && [ "$others" -eq 0 ]; then
                state="not set"
                detail="not set up yet"
                cmdline=$command
            else
                state=partial
                detail=$first_bad
                cmdline=$command
            fi
        fi
        [ "$num" = 1 ] && part1_state=$state
        if [ "$num" != 1 ] && [ "$state" != ok ] && [ "$state" != skipped ] && [ "$state" != error ] && [ "$part1_state" != ok ]; then
            detail="do part 1 first"
            cmdline=""
        fi
        obj=$(rs_part_json "$num" "$name" "$state" "$detail" "$cmdline" "$guide" "$err")
        parts="${parts}${obj}"$'\n'
    done <<EOF
$(rs_part_table)
EOF

    local doc ok first_idx
    doc=$(printf '%s' "$parts" | jq -sc '{parts: ., ok: (all(.[]; .state == "ok" or .state == "skipped" or .state == "off"))}')
    ok=$(printf '%s' "$doc" | jq -r '.ok')
    if [ "$OPT_JSON" = 1 ]; then
        printf '%s\n' "$doc"
    else
        printf '%s' "$doc" | jq -r '.parts[] | "  \(.part)  \(.name)  \(.state)  \(.detail)"'
    fi
    if [ "$ok" = true ]; then
        rs_done "status — all shipped parts ok"
    fi
    first_idx=$(printf '%s' "$doc" | jq -r '[.parts | to_entries[] | select(.value.state != "ok" and .value.state != "skipped" and .value.state != "off")] | first | .key')
    local p_num p_name p_state p_detail p_cmd p_err
    p_num=$(printf '%s' "$doc" | jq -r ".parts[$first_idx].part")
    p_name=$(printf '%s' "$doc" | jq -r ".parts[$first_idx].name")
    p_state=$(printf '%s' "$doc" | jq -r ".parts[$first_idx].state")
    p_detail=$(printf '%s' "$doc" | jq -r ".parts[$first_idx].detail")
    p_cmd=$(printf '%s' "$doc" | jq -r ".parts[$first_idx].command // empty")
    p_err=$(printf '%s' "$doc" | jq -r ".parts[$first_idx].error // empty")
    case "$p_state" in
        error) rs_fix "part $p_num ($p_name) could not be read: $p_err. Run the same command again" ;;
        "not set") rs_fix "part $p_num ($p_name) is not set up. Run: $p_cmd" ;;
        *)
            if [ -z "$p_cmd" ]; then
                rs_fix "part $p_num ($p_name) needs part 1 first. Run: bash scripts/remote-setup/remote-setup.sh bot"
            fi
            rs_fix "part $p_num ($p_name) is partly set up ($p_detail). Run: $p_cmd"
            ;;
    esac
}

case "$SUB" in
    status)
        [ "$OPT_JSON" = 1 ] && RS_JSON_MODE=1
        rs_begin status "show each remote part and its next step"
        ;;
    bot) rs_begin bot "set up your main bot, the one your chief talks to you through" ;;
    away) rs_begin away "arm away launches" ;;
    sudo) rs_begin sudo "set up the sudo bot" ;;
    monitor) rs_begin monitor "set up the monitoring group's bot" ;;
esac

[ "$SUB" = status ] || rs_guard
rs_need_checkout

case "$SUB" in
    bot) cmd_bot ;;
    away) cmd_away ;;
    sudo) cmd_sudo ;;
    monitor) cmd_monitor ;;
    status) cmd_status ;;
esac
