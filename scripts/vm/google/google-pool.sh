#!/usr/bin/env bash
# google-pool.sh — runs one command on a Google machine that already runs, as its login in a private copy of <dir>, one run per machine. It creates, starts, stops and deletes no machine.
# Usage: google-pool.sh run --payload <dir> [--timeout S] [--wait-secs S] [--google-hostkey "<type> <key>"] -- <cmd...> | never-boat, which prints the numbers in ~/.himmel/state/never-boat. Settings: ~/.himmel/state/google-pool.json with login, key, lease_dir, stop_file, money_file, money_stop (the spend at which Google closes; without it Google is closed) and machines [{"name": ..., "address": ...}]; the machines' one host key is policy.PREPUBLISH_GOOGLE_HOSTKEY in ~/.himmel/config.json.
# Exit: the command's exit code (124 on its timeout), where 90 means "not on this machine" and the next one is asked; 75 every machine was busy until the end of the wait; 125 no machine is left, Google is closed or the list is not good; 2 usage.
# shellcheck disable=SC2015,SC2016,SC2029
set -uo pipefail
export LC_ALL=C

USAGE="usage: google-pool.sh run --payload <dir> [--timeout S] [--wait-secs S] [--google-hostkey \"<type> <key>\"] -- <cmd...> | never-boat"
log() { printf 'google-pool: %s\n' "$*" >&2; }
die() { local rc="$1"; shift; log "$*"; exit "$rc"; }

if [ "$*" = never-boat ]; then
    list="${HOME:?}/.himmel/state/never-boat"
    [ -e "$list" ] || die 125 "the never-to-Boat list is missing"
    numbers=$(tr '\000 ' 'x\n' 2>/dev/null <"$list") || die 125 "the never-to-Boat list cannot be read"
    [[ "$numbers" =~ [^[:space:]] ]] || die 125 "the never-to-Boat list is empty"
    [[ "$numbers" =~ ^[0-9$'\n']+$ ]] || die 125 "the never-to-Boat list holds something other than numbers"
    printf '%s\n' "$numbers" | sed '/^$/d'
    exit 0
fi

lib="${BASH_SOURCE[0]%/*}/../../lib"
. "$lib/portable-time.sh" && . "$lib/prim.sh" || die 125 "a helper file is missing"

[ "${1:-}" = run ] || die 2 "$USAGE"
shift
payload="" limit=3600 wait_secs=0 hostkey=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --) shift; break ;;
        --payload | --timeout | --wait-secs | --google-hostkey) [ "$#" -ge 2 ] || die 2 "$USAGE" ;;
        *) die 2 "$USAGE" ;;
    esac
    case "$1" in
        --payload) payload="$2" ;;
        --timeout) limit="$2" ;;
        --wait-secs) wait_secs="$2" ;;
        --google-hostkey) hostkey="$2" ;;
    esac
    shift 2
done
[ "$#" -ge 1 ] && [ -d "$payload" ] || die 2 "$USAGE"
[[ "$limit $wait_secs" =~ ^[1-9][0-9]{0,5}\ [0-9]{1,6}$ ]] || die 2 "--timeout and --wait-secs take seconds"

config="${HOME:?}/.himmel/state/google-pool.json"
[ -f "$config" ] && [ ! -L "$config" ] || die 125 "Google has no pool settings"
jq -e '
    def like($form): type == "string" and test("\\A(" + $form + ")\\z");
    def word: like("[A-Za-z0-9][A-Za-z0-9-]{0,62}");
    (.login | like("[A-Za-z0-9][A-Za-z0-9_-]{0,62}")) and all(.key, .lease_dir, .stop_file, .money_file; like("/[A-Za-z0-9._/@+-]+"))
    and (.machines | type) == "array" and (.machines | length) > 0
    and all(.machines[]; (.name | word) and (.address | like("[0-9]{1,3}([.][0-9]{1,3}){3}")))
' "$config" >/dev/null 2>&1 || die 125 "Google's pool settings are malformed"
settings="$HOME/.himmel/config.json"
if [ -z "$hostkey" ] && [ -f "$settings" ] && [ ! -L "$settings" ]; then
    hostkey=$(jq -r '.policy.PREPUBLISH_GOOGLE_HOSTKEY | if . == null or . == "" then empty elif type == "string" and (test("[\n\r]") | not) then . else "?" end' "$settings" 2>/dev/null) || hostkey=""
fi
[ -n "$hostkey" ] || die 125 "Google is closed: the host key of our machines isn't set"
[[ "$hostkey" =~ ^ssh-ed25519\ AAAAC3NzaC1lZDI1NTE5AAAAI[A-Za-z0-9+/]{43}$ ]] || die 125 "Google is closed: the host key of our machines has the wrong form"
setting() { jq -r "$1" "$config"; }
login="$(setting .login)" key="$(setting .key)"
leases="$(setting .lease_dir)" stop_file="$(setting .stop_file)" money_file="$(setting .money_file)"
money_stop=$(jq -r '.money_stop | if type == "number" and . >= 1 and . == floor then . else empty end' "$config")
[[ "$money_stop" =~ ^[1-9][0-9]{0,8}$ ]] || die 125 "Google is closed: money_stop is not set in $config"
[ -d "$leases" ] || die 125 "Google's lease folder is missing"
command -v flock >/dev/null 2>&1 || die 125 "this computer has no flock"

child="" tmp="" reason=""
# shellcheck disable=SC2329
finish() {
    local rc=$?
    trap - EXIT
    [ -z "$child" ] || kill -TERM "$child" 2>/dev/null
    [ -z "$tmp" ] || rm -rf "$tmp"
    exit "$rc"
}
trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
tmp=$(TMPDIR="$HOME/.himmel/state" tmpdir) && tar -C "$payload" -czf "$tmp/payload" . || die 125 "cannot pack the payload"
printf 'himmel-last-check %s\n' "$hostkey" >"$tmp/known_hosts" || die 125 "cannot write the host key"

google_open() {
    local age
    [ ! -e "$stop_file" ] || { reason="Google is closed: the money is used up"; return 1; }
    [ -f "$money_file" ] || { reason="Google is closed: $money_file is missing"; return 1; }
    age=$((($(date +%s) - $(portable_mtime "$money_file")) / 60))
    [ "$age" -lt 20 ] || { reason="Google is closed: $money_file is $age minutes old"; return 1; }
    [[ "$(cat "$money_file" 2>/dev/null)" =~ ^([0-9]{1,9})(\.[0-9]+)?$ ]] || { reason="Google is closed: $money_file is not readable"; return 1; }
    [ "$((10#${BASH_REMATCH[1]}))" -lt "$money_stop" ] || { reason="Google is closed: the money is used up"; return 1; }
}

IFS= read -r -d '' FAR <<'FAR' || true
set -uo pipefail
umask 077
limit=$1
shift
rm -rf "$HOME"/.offbox-run.*
work="$HOME/.offbox-run.$$"
mkdir "$work" || exit 90
trap 'rm -rf "$work"' EXIT
IFS= read -r -t 120 size && [[ "$size" =~ ^[0-9]+$ ]] && head -c "$size" | tar -C "$work" -xzf - && cd "$work" || { echo "google-pool: the payload did not arrive" >&2; exit 90; }
exec 3<&0
timeout -k 100 "$limit" "$@" </dev/null 3<&- &
command=$!
{
    exec >/dev/null 2>&1
    while IFS= read -r -t 120 _ <&3; do :; done
    kill -TERM "$command"
} &
watch=$!
wait "$command"
rc=$?
kill "$watch" 2>/dev/null
wait "$watch" 2>/dev/null
exit "$rc"
FAR
far_command="$(printf '%q ' bash -c "$FAR" google-pool "$limit" "$@")"

feed() {
    local n=0
    wc -c <"$tmp/payload" | tr -d ' ' && cat "$tmp/payload" || return
    while kill -0 "$$"; do
        sleep 1
        n=$((n + 1))
        [ "$((n % 20))" != 0 ] || echo || return
    done
}
run_on() {
    local machine=$1 address=$2 at rc
    at=(-T -F none -i "$key" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$tmp/known_hosts" -o GlobalKnownHostsFile=/dev/null
        -o HostKeyAlias=himmel-last-check -o ForwardAgent=no -o ClearAllForwardings=yes -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=4 "$login@$address")
    ssh "${at[@]}" 'sudo -n true' </dev/null >/dev/null 2>&1 7>&- || { reason="$machine does not answer"; return 90; }
    log "leased $machine $address"
    ssh "${at[@]}" "$far_command" < <(exec 7>&- 2>/dev/null; feed) 2>"$tmp/stderr" 7>&- &
    child=$!
    wait "$child"
    rc=$?
    child=""
    cat "$tmp/stderr" >&2
    case "$rc" in
        90) reason="$machine refuses the run: $(sed -n 's/^[a-z]*-[a-z]*: //p' "$tmp/stderr" | tail -n 1)" ;;
        255) reason="the connection to $machine was lost"; return 90 ;;
    esac
    return "$rc"
}

machines=()
while IFS= read -r machine; do machines+=("$machine"); done < <(setting '.machines[] | .name + " " + .address')
tried=" " started=0 told=0
while :; do
    busy=0
    for machine in "${machines[@]}"; do
        address=${machine#* } machine=${machine% *}
        case "$tried" in *" $machine "*) continue ;; esac
        exec 7>>"$leases/$machine.lease" || die 125 "cannot open a lease of Google's machines"
        # prim-ok: a try-lock held on fd 7 for the whole run; with_lock would wait for a busy machine instead of asking the next one
        if ! flock -n 7; then
            busy=1
            continue
        fi
        google_open || die 125 "$reason"
        [ "$started" = 0 ] || [ "$SECONDS" -le "$wait_secs" ] || die 125 "$reason, and too little time is left for another machine"
        started=1 rc=0
        run_on "$machine" "$address" || rc=$?
        [ "$rc" = 90 ] || exit "$rc"
        log "$reason"
        tried="$tried$machine "
    done
    exec 7>&-
    [ "$busy" = 1 ] || die 125 "no machine of Google is left: ${reason:-none is named}"
    google_open || die 125 "$reason"
    [ "$SECONDS" -lt "$wait_secs" ] || die 75 "every machine of Google is busy"
    if [ "$((SECONDS / 60))" -gt "$told" ]; then
        told=$((SECONDS / 60))
        log "waiting for a free machine, $SECONDS s"
    fi
    sleep "$((wait_secs - SECONDS < 5 ? 1 : 5))"
done
