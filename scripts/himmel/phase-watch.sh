#!/usr/bin/env bash
# phase-watch.sh look | facts - tell the chief once when, for ten minutes, the placed safety program is not the one main
# names, or checks are asked and it answers none. `look` asks this computer, and over ssh each host named in
# ~/.himmel/state/phase-watch.hosts (one a line); `facts` prints what one computer knows.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd -P)" || exit 1
root="$(cd "$here/../.." && pwd -P)" || exit 1
lasts=600

changed_at() { if stat --version > /dev/null 2>&1; then stat -c %Y "$1"; else stat -f %m "$1"; fi; }

facts() {
    local phase="$HOME/.himmel/phase" log="$HOME/.himmel/log/answered.log" behind="" asked=0 answered=0
    bash "$here/phase-program.sh" due refs/remotes/origin/main > /dev/null
    case $? in
        0) behind=behind ;;
        3) ;;
        *) return 1 ;;
    esac
    if [ -f "$phase/himmel" ]; then
        [ -f "$log" ] || log="$phase/himmel"
        asked="$(changed_at "$phase")" && answered="$(changed_at "$log")" || return 1
    fi
    echo "$behind now=$(date +%s) asked=$asked answered=$answered"
}

look_at() {
    local host="$1" said now asked answered behind=0 silent=0 since_behind=0 since_silent=0 told=no why="" todo file
    case "$host" in -*|*[!A-Za-z0-9._-]*) echo "phase-watch: not a host name: $host" >&2; return 1 ;; esac
    if [ -z "$host" ]; then said="$(facts)"
    else said="$(timeout 6 ssh -o BatchMode=yes -o ConnectTimeout=3 "$host" "bash $(printf %q "${root#"$HOME"/}/scripts/himmel/phase-watch.sh") facts" < /dev/null)"; fi
    [[ "$said" =~ ^(behind)?\ now=([0-9]+)\ asked=([0-9]+)\ answered=([0-9]+)$ ]] ||
        { echo "phase-watch: no answer from ${host:-this computer}" >&2; return 1; }
    now=${BASH_REMATCH[2]} asked=${BASH_REMATCH[3]} answered=${BASH_REMATCH[4]}
    [ -z "${BASH_REMATCH[1]}" ] || behind=1
    [ "$((now - asked))" -ge "$lasts" ] || [ "$((asked - answered))" -lt 60 ] || silent=1

    file="$HOME/.himmel/state/phase-watch/${host:+host-}${host:-here}"
    [ ! -f "$file" ] || read -r since_behind since_silent told < "$file"
    if [ "$behind" = 0 ]; then since_behind=0; elif [ "$since_behind" = 0 ]; then since_behind=$now; fi
    if [ "$silent" = 0 ]; then since_silent=0; elif [ "$since_silent" = 0 ]; then since_silent=$now; fi
    [ "$((behind + silent))" != 0 ] || told=no
    if [ "$silent" = 1 ] && [ "$((now - since_silent))" -ge "$lasts" ]; then
        why="it answered no check for $(((now - answered) / 60)) minutes although commands run"
        todo="In the Himmel folder there, bash scripts/himmel/phase-program.sh count names the cause."
    fi
    if [ "$behind" = 1 ] && [ "$((now - since_behind))" -ge "$lasts" ]; then
        why="${why:+$why, and }the placed one is not the one main names"
        todo="Run himmel-update there; it places the right program."
    fi
    if [ -n "$why" ] && [ "$told" != yes ]; then
        if bash "$root/scripts/audits/chief-alert.sh" "The built safety program needs a look on ${host:-this computer}: $why. Commands are still checked, but that can be slow and start very many processes. $todo" < /dev/null; then told=yes
        else echo "phase-watch: not sent, the next look tries again" >&2; fi
    fi
    echo "$since_behind $since_silent $told" | atomic_write "$file"
}

look() {
    local host pid pids="" rc=0
    . "$root/scripts/lib/prim.sh" && . "$root/scripts/lib/portable-timeout.sh" && mkdir -p "$HOME/.himmel/state/phase-watch" || return 1
    look_at "" || rc=1
    [ ! -f "$HOME/.himmel/state/phase-watch.hosts" ] || while read -r host || [ -n "$host" ]; do
        [ -z "$host" ] || { look_at "$host" & pids="$pids $!"; }
    done < "$HOME/.himmel/state/phase-watch.hosts"
    for pid in $pids; do wait "$pid" || rc=1; done
    return "$rc"
}

case "${1:-}:$#" in
    facts:1|look:1) "$1" ;;
    *) echo "usage: phase-watch.sh look | facts" >&2; exit 2 ;;
esac
