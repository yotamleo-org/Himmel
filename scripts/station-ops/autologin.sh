#!/bin/bash
# autologin v2: turn the display manager's automatic login for the operator user on or off.
set -u
PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
case "${1:-}" in
-h|--help)
  cat <<'EOF'
autologin.sh: turn the display manager's automatic login for the operator user on or off.
Run by the afk-sudo helper as root from the root-owned installed copy: --check before the operator
approves, the change after.
A login keyring stays locked after an automatic login.
Usage: autologin.sh [--check] --id ID --operator-user U --action enable --session S
       autologin.sh [--check] --id ID --operator-user U --action disable
--check writes nothing. S is an installed desktop session; GDM needs it too, but does not use it.
Supports SDDM, LightDM and GDM; any other display manager is refused.
Exit: 0 ok, 2 this help, 3 bad parameter, 1 failed. The last line is op=autologin ... result=...
EOF
  exit 2 ;;
esac
ROOT=""
if [ "$(id -u)" != 0 ]; then
    ROOT=${HIMMEL_OPS_ROOT:-}
    [ -z "${HIMMEL_OPS_BIN:-}" ] || PATH="$HIMMEL_OPS_BIN:$PATH"
fi

id=- check=0 user='' action='' session=''
say() {
    if [ $# -eq 3 ]; then printf 'op=autologin id=%s result=%s name=%s detail=%s\n' "$id" "$1" "$2" "$3"
    else printf 'op=autologin id=%s result=%s detail=%s\n' "$id" "$1" "$2"; fi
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
        --session) session=$2 ;;
        *) die "unknown argument $1" ;;
    esac
    shift 2
done

[[ $id =~ ^[A-Za-z0-9-]{1,40}$ ]] || id=-
[[ $user =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "no valid operator user"
case $action in enable | disable) ;; *) bad action "must be enable or disable" ;; esac
if [ "$action" = enable ]; then
    [[ $session =~ ^[A-Za-z0-9._-]{1,60}$ ]] || bad session "enable needs the name of an installed desktop session"
    case $session in .* | *..*) bad session "no dots at the start or in a row" ;; esac
    [ -f "$ROOT/usr/share/xsessions/$session.desktop" ] || [ -f "$ROOT/usr/share/wayland-sessions/$session.desktop" ] \
        || bad session "no installed session $session (/usr/share/xsessions or wayland-sessions)"
else
    [ -z "$session" ] || bad session "not allowed with disable"
fi
home=$(getent passwd "$user" | cut -d: -f6)
[ -n "$home" ] || die "no such user $user"

keyring=none
[ -e "$ROOT$home/.local/share/keyrings/login.keyring" ] && keyring=present-locked-at-autologin

link=$(readlink "$ROOT/etc/systemd/system/display-manager.service") || die "no display manager is enabled (no /etc/systemd/system/display-manager.service)"
dm=$(basename "$link" .service)
case $dm in
    sddm) kind=sddm; file="$ROOT/etc/sddm.conf.d/himmel-autologin.conf"
        want="[Autologin]
User=$user
Session=$session.desktop" ;;
    lightdm) kind=lightdm; file="$ROOT/etc/lightdm/lightdm.conf.d/50-himmel-autologin.conf"
        want="[Seat:*]
autologin-user=$user
autologin-session=$session" ;;
    gdm | gdm3) kind=gdm
        file="$ROOT/etc/gdm3/custom.conf"
        [ -e "$ROOT/etc/gdm/custom.conf" ] && [ ! -e "$file" ] && file="$ROOT/etc/gdm/custom.conf" ;;
    *) die "unsupported display manager '$dm': only SDDM, GDM and LightDM (keyring=$keyring)" ;;
esac

write_file() {
    local dir tmp
    dir=$(dirname "$1")
    mkdir -p "$dir" || return 1
    tmp=$(mktemp "$dir/.himmel-autologin.XXXXXX") || return 1
    # prim-ok: self-contained root-owned op, sources no libs
    if printf '%s\n' "$2" > "$tmp" && chmod 0644 "$tmp" && mv "$tmp" "$1"; then return 0; fi
    rm -f "$tmp"
    return 1
}

old='' new=''
if [ "$kind" = gdm ]; then
    [ ! -e "$file" ] || old=$(cat "$file") || die "cannot read $file"
    sect=daemon # t13b-ok: GDM names its auto-login ini section daemon, no process is started
    new=$(printf '%s\n' "$old" | awk -v enable="$([ "$action" = enable ] && echo 1 || echo 0)" -v user="$user" -v sect="$sect" '
        BEGIN { sect_re = "^[ \t]*\\[" sect "\\][ \t\r]*$" }
        function emit() { if (enable == 1) { print "AutomaticLoginEnable=True"; print "AutomaticLogin=" user } }
        /^[ \t]*\[/ { in_sect = ($0 ~ sect_re) }
        in_sect && /^[ \t]*(AutomaticLoginEnable|AutomaticLogin)[ \t]*=/ { next }
        { print }
        $0 ~ sect_re { seen = 1; emit() }
        END { if (!seen && enable == 1) { print "[" sect "]"; emit() } }')
    new=${new#$'\n'}
    same=0; [ "$new" = "$old" ] && same=1
else
    [ ! -e "$file" ] || old=$(cat "$file") || die "cannot read $file"
    if [ "$action" = enable ]; then same=0; [ -e "$file" ] && [ "$old" = "$want" ] && same=1
    else same=0; [ -e "$file" ] || same=1; fi
    new=$want
fi

auto_in() {
    awk -v sec="$2" -v key="$3" '
        BEGIN { in_s = (sec == "") }
        /^[ \t]*\[/ { in_s = (sec == "" || index($0, "[" sec "]") > 0); next }
        in_s && $0 ~ ("^[ \t]*" key "[ \t]*=[ \t]*[^ \t]") { found = 1 }
        END { exit(found ? 0 : 1) }' "$1" 2>/dev/null
}
others=''
case $kind in
    sddm) for f in "$ROOT/etc/sddm.conf" "$ROOT"/etc/sddm.conf.d/*.conf; do
            [ -f "$f" ] && [ "$f" != "$file" ] && auto_in "$f" Autologin User && others="$others $f"
        done ;;
    lightdm) for f in "$ROOT/etc/lightdm/lightdm.conf" "$ROOT"/etc/lightdm/lightdm.conf.d/*.conf; do
            [ -f "$f" ] && [ "$f" != "$file" ] && auto_in "$f" '' autologin-user && others="$others $f"
        done ;;
    gdm) if [ -f "$file" ] && awk -v sec="$sect" '
            /^[ \t]*\[/ { in_s = ($0 ~ ("^[ \t]*\\[" sec "\\][ \t\r]*$")); next }
            in_s && /^[ \t]*TimedLoginEnable[ \t]*=[ \t]*([Tt]rue|1)[ \t\r]*$/ { found = 1 }
            END { exit(found ? 0 : 1) }' "$file" 2>/dev/null; then others="$file(timed-login)"; fi ;;
esac
others=${others# }
keyring="$keyring; other-autologin=${others:-none}"
still=''
[ "$action" = disable ] && [ -n "$others" ] && still="; auto-login is still enabled by $others (edit it by hand)"

where="$dm via $file"
if [ $same -eq 1 ]; then
    say unchanged "auto-login for $user is already ${action}d in $where; keyring=$keyring$still"
    exit 0
fi
if [ $check -eq 1 ]; then say would-change "will $action auto-login for $user in $where; keyring=$keyring"; exit 0; fi
if [ "$kind" = gdm ]; then
    write_file "$file" "$new" || die "cannot write $file"
elif [ "$action" = enable ]; then
    write_file "$file" "$new" || die "cannot write $file"
else
    rm -f "$file" || die "cannot remove $file"
fi
say changed "${action}d auto-login for $user in $where; takes effect at the next boot or display manager restart; keyring=$keyring$still"
