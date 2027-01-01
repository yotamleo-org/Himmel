#!/bin/bash
# cron-entry v1: set or remove ONE line tagged "# HIMMEL-<tag>" in the operator's crontab.
set -u
PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
case "${1:-}" in
-h|--help)
  cat <<'EOF'
cron-entry.sh: set or remove ONE line tagged "# HIMMEL-<tag>" in the operator's crontab.
Run by the afk-sudo helper as root from the root-owned installed copy: --check before the operator
approves, the change after.
Usage: cron-entry.sh [--check] --id ID --operator-user U --action set --tag T --schedule S --command C
       cron-entry.sh [--check] --id ID --operator-user U --action remove --tag T
--check writes nothing. A repeated call reports result=unchanged.
Exit: 0 ok, 2 this help, 3 bad parameter, 1 failed. The last line is op=cron-entry ... result=...
EOF
  exit 2 ;;
esac
ROOT=""
WANT_UID=0
if [ "$(id -u)" != 0 ]; then
    ROOT=${HIMMEL_OPS_ROOT:-}
    WANT_UID=$(id -u)
    [ -z "${HIMMEL_OPS_BIN:-}" ] || PATH="$HIMMEL_OPS_BIN:$PATH"
fi

id=- check=0
user='' action='' tag='' schedule='' command=''
say() {
    if [ $# -eq 3 ]; then printf 'op=cron-entry id=%s result=%s name=%s detail=%s\n' "$id" "$1" "$2" "$3"
    else printf 'op=cron-entry id=%s result=%s detail=%s\n' "$id" "$1" "$2"; fi
}
bad() { say bad-param "$1" "$2"; exit 3; }
die() { say failed "$1"; exit 1; }

while [ $# -gt 0 ]; do
    if [ "$1" = --check ]; then check=1; shift; continue; fi
    [ $# -ge 2 ] || die "missing value for $1"
    case $1 in
        --id) id=$2 ;;
        --operator-user) user=$2 ;;
        --action) action=$2 ;;
        --tag) tag=$2 ;;
        --schedule) schedule=$2 ;;
        --command) command=$2 ;;
        *) die "unknown argument $1" ;;
    esac
    shift 2
done

re_tag='^[A-Za-z0-9-]{1,40}$'
re_sched='^[0-9*/,-]+( [0-9*/,-]+){4}$'
[[ $user =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "no valid operator user"
case $action in set | remove) ;; *) bad action "must be set or remove" ;; esac
[[ $tag =~ $re_tag ]] || bad tag "A-Za-z0-9- and at most 40 characters"

opener_ok() {
    local p=$1 rel real owner mode
    [[ $p =~ ^/[A-Za-z0-9._/-]{1,250}$ ]] || return 1
    case "$p/" in *"/../"* | *"/./"* | *"//"*) return 1 ;; esac
    rel=${p#"$ROOT"}
    [ "$rel" != "$p" ] || [ -z "$ROOT" ] || return 1
    case $rel in /usr/local/bin/*) ;; *) return 1 ;; esac
    [ -f "$p" ] && [ -x "$p" ] || return 1
    real=$(readlink -f -- "$p") || return 1 # prim-ok: self-contained root-owned op, sources no libs # gnu-ok: Linux only
    [ "$(dirname -- "$real")" = "$(readlink -f -- "$ROOT/usr/local/bin")" ] || return 1 # prim-ok: self-contained root-owned op # gnu-ok: Linux only
    read -r owner mode < <(stat -c "%u %a" "$real" 2>/dev/null) || return 1 # gnu-ok: Linux only
    [ "$owner" = "$WANT_UID" ] || return 1
    [ $((8#$mode & 8#022)) -eq 0 ]
}

desired=''
if [ "$action" = set ]; then
    [[ $schedule =~ $re_sched ]] || bad schedule "five cron fields of digits and * / , -"
    opener_ok "$command" || bad command "one root-owned executable path, no arguments, under /usr/local/bin"
    desired="$schedule $command # HIMMEL-$tag"
else
    [ -z "$schedule$command" ] || bad "$([ -n "$schedule" ] && echo schedule || echo command)" "not allowed with remove"
fi

err_file=$(mktemp -t cron-entry.XXXXXX) || die "cannot make a scratch file"
trap 'rm -f "$err_file"' EXIT
cur=$(crontab -u "$user" -l 2>"$err_file")
status=$?
if [ "$status" -ne 0 ]; then
    err=$(cat "$err_file")
    re_none='^([^[:space:]]*crontab: )?no crontab for [^[:space:]]+$'
    [ "$status" -eq 1 ] && [ -z "$cur" ] && [[ $err =~ $re_none ]] || die "cannot read the crontab of $user: $err"
fi

orig='' new='' found=0
if [ -n "$cur" ]; then
    orig="$cur"$'\n'
    while IFS= read -r line; do
        if [[ $line == *" # HIMMEL-$tag" ]]; then
            if [ "$action" = set ] && [ $found -eq 0 ]; then new+="$desired"$'\n'; fi
            found=$((found + 1))
            continue
        fi
        new+="$line"$'\n'
    done <<< "$cur"
fi
if [ "$action" = set ] && [ $found -eq 0 ]; then new+="$desired"$'\n'; fi

if [ "$new" = "$orig" ]; then say unchanged "the crontab of $user already matches (HIMMEL-$tag $action)"; exit 0; fi
if [ "$action" = set ]; then what="will set in the crontab of $user: $desired"; else what="will remove the HIMMEL-$tag line from the crontab of $user"; fi
if [ $check -eq 1 ]; then say would-change "$what"; exit 0; fi
printf '%s' "$new" | crontab -u "$user" - || die "crontab -u $user - failed"
say changed "${what/will /}"
