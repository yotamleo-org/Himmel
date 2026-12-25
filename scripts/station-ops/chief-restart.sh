#!/bin/bash
# chief-restart v2: send the operator's registered T3 chief thread a message to reload its handover doc. It stops
# nothing and starts no session.
# Run by the afk-sudo helper as the OPERATOR USER (never root) after a Telegram approval, from the root-owned copy in
# /usr/local/libexec/himmel/ops/.
#
#   chief-restart.sh [--check] --id ID --operator-user U --session S --chief NAME --doc DOC --repo REPO
#
# A request whose session equals --chief or the chief's thread id fails with "self-restart" and sends nothing.
# A settled thread is not revived (t3-send.sh --refuse-settled). --check reports result=would-change and sends nothing.
# A failure says "nothing sent" or "may have been sent, look at the thread before you repeat".
# Last stdout line: op=chief-restart id=ID result=changed|would-change|bad-param|failed [name=P] detail=...
# Exit 0 ok, 3 bad-param, 1 failed.
set -u
PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin

id=- check=0 user='' session='' chief='' doc='' repo=''
say() {
    if [ $# -eq 3 ]; then printf 'op=chief-restart id=%s result=%s name=%s detail=%s\n' "$id" "$1" "$2" "$3"
    else printf 'op=chief-restart id=%s result=%s detail=%s\n' "$id" "$1" "$2"; fi
}
bad() { say bad-param "$1" "$2"; exit 3; }
die() { say failed "$1"; exit 1; }

while [ $# -gt 0 ]; do
    if [ "$1" = --check ]; then check=1; shift; continue; fi
    [ $# -ge 2 ] || die "missing value for $1"
    case $1 in
        --id) id=$2 ;;
        --operator-user) user=$2 ;;
        --session) session=$2 ;;
        --chief) chief=$2 ;;
        --doc) doc=$2 ;;
        --repo) repo=$2 ;;
        *) die "unknown argument $1" ;;
    esac
    shift 2
done

[[ $id =~ ^[A-Za-z0-9-]{1,40}$ ]] || id=-
[[ $user =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "no valid operator user"
[ "$(id -un)" = "$user" ] || die "must run as the operator user $user, not $(id -un)"
[[ $chief =~ ^[A-Za-z0-9][A-Za-z0-9._-]{2,119}$ ]] || bad chief "a session name"
[[ $doc =~ ^/[A-Za-z0-9._/-]{1,300}\.md$ ]] || bad doc "an absolute path to a .md handover doc"
[[ $repo =~ ^/[A-Za-z0-9._/-]{1,250}$ ]] || bad repo "an absolute path"
case "$doc" in *"/../"* | *"/./"* | *"//"*) bad doc "no .. . or // segments" ;; esac
case "$repo/" in *"/../"* | *"/./"* | *"//"*) bad repo "no .. . or // segments" ;; esac

self_refused() { die "self-restart refused: the session $session is the chief's own; ask another session or the operator"; }
[ "$session" != "$chief" ] || self_refused
[ -f "$doc" ] || die "no handover doc at $doc"
[ -f "$repo/scripts/t3/chief-thread.sh" ] || die "no chief-thread.sh under $repo"
[ -f "$repo/scripts/t3/t3-send.sh" ] || die "no t3-send.sh under $repo"

[ -n "${HIMMEL_OPS_ROOT:-}" ] && [ -n "${HIMMEL_OPS_CP_STATE_DIR:-}" ] && export CP_STATE_DIR="$HIMMEL_OPS_CP_STATE_DIR"
found=$(bash "$repo/scripts/t3/chief-thread.sh" --name "$chief" --with-doc 2>/dev/null) \
    || die "nothing sent: no active T3 chief registered as $chief in chief-target.json; register the chief thread first"
IFS=$'\t' read -r thread registered <<< "$found"
[[ $thread =~ ^[A-Za-z0-9%:._-]{1,512}$ ]] || die "nothing sent: the registered thread id for $chief is not a plain id"
[ "$session" != "$thread" ] || self_refused

if [ $check -eq 1 ]; then
    note=''
    if [ "$registered" != "$doc" ]; then
        registered=$(printf '%s' "$registered" | tr -cd 'A-Za-z0-9._/-' | cut -c1-200)
        note="; the registered doc is ${registered:-empty}, not this one"
    fi
    say would-change "will send a message to thread $thread of $chief to reload $doc; nothing is stopped$note"
    exit 0
fi

msg=$(mktemp "${TMPDIR:-/tmp}/chief-restart.XXXXXX") || die "nothing sent: cannot create a message file"
trap 'rm -f "$msg"' EXIT
printf 'Operator restart (request %s): reload your handover doc %s and continue from it.\n' "$id" "$doc" > "$msg" \
    || die "nothing sent: cannot write the message file"
out=$(bash "$repo/scripts/t3/t3-send.sh" --refuse-settled "$thread" "$msg" 2>&1)
rc=$?
case $'\n'$out in
    *$'\n'"sent $thread "*) say changed "sent a message to thread $thread of $chief to reload $doc; nothing was stopped"; exit 0 ;;
esac
[ "$rc" -ne 6 ] || die "nothing sent: thread $thread of $chief is settled; unsettle it in T3 Code, or open a new thread and register it as chief"
case $out in
    *'WRITE_STATE: unknown'* | *'ALREADY_SENT '*) rc=124 ;;
esac
[ "$rc" -lt 124 ] || die "may have been sent, look at the thread before you repeat: thread $thread of $chief"
die "nothing sent to thread $thread of $chief: $(printf '%s' "$out" | tail -n 1 | cut -c1-200)"
