#!/usr/bin/env bash
# tart-refresh.sh: update a copy of a macOS golden image, prove a clone of it, then put it in the golden's place.
# Usage: tart-refresh.sh <image>    (on the Mac that holds the image)
set -uo pipefail

usage="usage: tart-refresh.sh <image>"
image=${1:-}
{ [ $# -eq 1 ] && [[ "$image" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; } || { echo "$usage" >&2; exit 2; }

PATH="$PATH:/opt/homebrew/bin"
key=${HIMMEL_TART_KEY:-$HOME/.ssh/tart_vm_ed25519}
user=${HIMMEL_TART_USER:-admin}
password=${HIMMEL_TART_PASSWORD:-admin}
boot_wait=${HIMMEL_TART_BOOT_TIMEOUT:-300}
update_wait=${HIMMEL_TART_UPDATE_TIMEOUT:-5400}
poll=${HIMMEL_TART_POLL:-10}
new="$image--refresh-new" probe="$image--refresh-probe" old="$image--refresh-old"

say() { echo "tart-refresh: $*"; }
die() { echo "tart-refresh: $*" >&2; exit 1; }

command -v tart >/dev/null 2>&1 || die "tart not found"
[ -r "$key" ] || die "no ssh key at $key"
listed=$(tart list --source local --quiet) || die "tart list failed"
has() { grep -Fxq -- "$1" <<<"$listed"; }
has "$image" || die "no local image $image"
for n in "$new" "$probe" "$old"; do
    ! has "$n" || die "$n is left from an earlier run; look at it, then: tart delete $n"
done
state() { tart get "$1" --format json | grep -Eo '"State"[[:space:]]*:[[:space:]]*"[a-z]+"' | grep -Eo '[a-z]+"$' | tr -d '"'; }
[ "$(state "$image")" = stopped ] || die "$image is not stopped"

. "$(dirname "${BASH_SOURCE[0]}")/../lib/prim.sh" || die "cannot load prim.sh"
logs=$(tmpdir) || die "no log folder"
started="" aside=""
on_exit() {
    local names
    [ -z "$started" ] || tart stop "$started" >/dev/null 2>&1 || true
    [ -n "$aside" ] || return 0
    names=$(tart list --source local --quiet) || names=""
    ! grep -Fxq -- "$image" <<<"$names" || return 0
    if tart rename "$old" "$image"; then say "$image has its old content again; the updated copy is $new"
    else say "the old image is $old and the new one is $new; rename one to $image by hand"; fi
}
trap on_exit EXIT

guest() {
    local ip=$1
    shift
    ssh -i "$key" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
        -o ConnectTimeout=8 -o ServerAliveInterval=30 -o ServerAliveCountMax=20 "$user@$ip" "$@"
}

boot() {
    local end=$((SECONDS + boot_wait))
    nohup tart run --no-graphics --no-audio --no-clipboard "$1" >"$logs/$1.log" 2>&1 &
    started=$1
    while :; do
        ip=$(tart ip "$1" 2>/dev/null) || ip=""
        [ -z "$ip" ] || ! guest "$ip" true </dev/null >/dev/null 2>&1 || return 0
        [ "$SECONDS" -lt "$end" ] || die "$1 did not answer ssh within ${boot_wait}s; see $logs/$1.log"
        sleep "$poll"
    done
}

halt() {
    local name=$1 address=$2 end=$((SECONDS + 180))
    guest "$address" 'sync; sudo -n shutdown -h now' </dev/null >/dev/null 2>&1 || true
    while [ "$(state "$name")" != stopped ]; do
        [ "$SECONDS" -lt "$end" ] || { tart stop "$name" >/dev/null || die "$name does not stop"; break; }
        sleep "$poll"
    done
    started=""
}

version() { guest "$1" sw_vers -productVersion </dev/null; }

tart clone "$image" "$new" || die "cannot copy $image"
boot "$new"
before=$(version "$ip") || die "cannot read the version of $new"
say "$image before: macOS $before"

listing=$(guest "$ip" softwareupdate --list </dev/null 2>/dev/null) || die "cannot list the updates in $new; $image is unchanged"
label=$(sed -n "s/.*Label: \(macOS [A-Za-z ]*\(${before%%.*}\.[0-9.]*\)-[A-Za-z0-9]*\) *\$/\2 \1/p" <<<"$listing" | sort -V | tail -n 1)
label=${label#* }
expected=$before
[ -n "$label" ] || say "no newer macOS ${before%%.*} is listed"
if [ -n "$label" ]; then
    expected=${label%-*}
    expected=${expected##* }
    say "installing $label"
    installed=0
    printf '%s\n' "$password" | guest "$ip" "sudo -n softwareupdate --install '$label' --restart --agree-to-license --user '$user' --stdinpass" || installed=$?
    case $installed in
        0) ;;
        255) say "the update command ended with the connection; waiting for the guest" ;;
        *) die "the macOS update failed in $new (exit $installed); $image is unchanged" ;;
    esac
    end=$((SECONDS + update_wait))
    while :; do
        ip=$(tart ip "$new" 2>/dev/null) || ip=""
        [ -z "$ip" ] || [ "$(version "$ip" 2>/dev/null)" != "$expected" ] || break
        [ "$SECONDS" -lt "$end" ] || die "$new did not report macOS $expected within ${update_wait}s; $image is unchanged"
        sleep "$poll"
    done
fi

guest "$ip" zsh -s <<'EOF' || die "the tool update failed in $new; $image is unchanged"
export PATH=/opt/homebrew/bin:$PATH HOMEBREW_NO_ENV_HINTS=1
command -v brew >/dev/null || exit 0
brew update -q >/dev/null && brew upgrade -q && brew cleanup -q >/dev/null
EOF
halt "$new" "$ip"

tart clone "$new" "$probe" || die "cannot clone $new"
boot "$probe"
after=$(version "$ip") || after=""
halt "$probe" "$ip"
tart delete "$probe" || die "cannot delete $probe"
[ "$after" = "$expected" ] ||
    die "the booted clone reports macOS '${after:-nothing}', expected $expected; $image is unchanged, the copy is $new"
say "booted clone reports macOS $after"

aside=1
tart rename "$image" "$old" || die "cannot set $image aside; the copy is $new"
tart rename "$new" "$image" || die "cannot put $new in place"
aside=""
tart delete "$old" || die "$image is refreshed; delete $old by hand"
say "$image refreshed: macOS $before -> $after"
