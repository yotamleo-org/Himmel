#!/usr/bin/env bash
# test-tart-refresh.sh: the real tart-refresh.sh over a fake tart and a fake ssh whose images are folders.
# Usage: test-tart-refresh.sh
# Promise: the old image is replaced only when a booted clone of the updated copy reports the new version.
# shellcheck disable=SC2015
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
tmp=$(mktemp -d "${TMPDIR:?}/test-tart-refresh.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0
ok() { echo "ok: $1"; }
bad() { echo "FAIL: $1"; fails=$((fails + 1)); }

mkdir -p "$tmp/bin"
cat >"$tmp/bin/tart" <<'EOF'
#!/usr/bin/env bash
s=$TART_STORE
case $1 in
    list) ls "$s" ;;
    get) printf '{"State" : "%s"}\n' "$(cat "$s/$2/state")" ;;
    clone)
        cp -R "$s/$2" "$s/$3"
        echo stopped >"$s/$3/state"
        case $3 in *--refresh-probe) [ -z "${FAKE_CLONE_VERSION:-}" ] || echo "$FAKE_CLONE_VERSION" >"$s/$3/version" ;; esac ;;
    run) for n in "$@"; do :; done; echo running >"$s/$n/state" ;;
    ip) [ "$(cat "$s/$2/state")" = running ] && echo "$2" ;;
    stop) echo stopped >"$s/$2/state" ;;
    rename)
        [ "$2" != "${FAKE_RENAME_FAILS:-}" ] || exit 1
        [ "$2" != "${FAKE_RENAME_KILLS:-}" ] || { kill -TERM "$PPID"; exit 1; }
        mv "$s/$2" "$s/$3" ;;
    delete) rm -rf "${s:?}/$2" ;;
esac
EOF
cat >"$tmp/bin/ssh" <<'EOF'
#!/usr/bin/env bash
while [ "$1" != "${1#-}" ]; do shift 2; done
n=${1#*@}
shift
s=$TART_STORE/$n
case "$*" in
    *"softwareupdate --list"*)
        [ -z "${FAKE_LIST_FAILS:-}" ] || exit 1
        [ -z "${FAKE_UPDATE:-}" ] || printf '* Label: %s\n' "$FAKE_UPDATE"
        [ -z "${FAKE_OLDER:-}" ] || printf '* Label: %s\n' "$FAKE_OLDER" ;;
    *"softwareupdate --install"*)
        cat >/dev/null
        [ -z "${FAKE_INSTALL_FAILS:-}" ] || exit 1
        v=${*#*--install \'}
        v=${v%%-*}
        echo "${v##* }" >"$s/version" ;;
    *sw_vers*) cat "$s/version" ;;
    *shutdown*) echo stopped >"$s/state" ;;
    "zsh -s") cat >/dev/null; [ -z "${FAKE_BREW_FAILS:-}" ] ;;
esac
EOF
chmod +x "$tmp/bin/tart" "$tmp/bin/ssh"
touch "$tmp/key"

run() {
    local case_dir="$tmp/$1"
    shift
    store="$case_dir/store"
    mkdir -p "$store/gold" "$case_dir/tmp"
    echo stopped >"$store/gold/state"
    echo 26.6 >"$store/gold/version"
    env PATH="$tmp/bin:$PATH" TART_STORE="$store" TMPDIR="$case_dir/tmp" HIMMEL_TART_KEY="$tmp/key" HIMMEL_TART_POLL=0 \
        "$@" bash "$here/tart-refresh.sh" gold >"$case_dir/out" 2>&1
    rc=$?
    out=$(cat "$case_dir/out")
}
left() { find "$store" -mindepth 1 -maxdepth 1 | sed 's|.*/||' | LC_ALL=C sort | tr '\n' ' '; }
gold() { cat "$store/gold/version"; }
update="macOS Tahoe 26.7.5-25H00"

run update FAKE_UPDATE="$update"
[ "$rc" = 0 ] && [ "$(gold)" = 26.7.5 ] && [ "$(left)" = "gold " ] &&
    ok "an update lands in the image and the old one is deleted" || bad "update: rc=$rc left=$(left) $out"
grep -q '26.6 -> 26.7.5' <<<"$out" && ok "the versions before and after are printed" || bad "versions: $out"

run major FAKE_UPDATE="macOS Golden Gate 27.0-26A00"
[ "$rc" = 0 ] && [ "$(gold)" = 26.6 ] && ! grep -q installing <<<"$out" &&
    ok "another major version is not installed" || bad "major: rc=$rc $out"

run wrong FAKE_UPDATE="$update" FAKE_CLONE_VERSION=26.6
[ "$rc" != 0 ] && [ "$(gold)" = 26.6 ] && [ "$(left)" = "gold gold--refresh-new " ] &&
    ok "a clone that reports the old version leaves the image in place" || bad "wrong: rc=$rc left=$(left) $out"

run brew FAKE_UPDATE="$update" FAKE_BREW_FAILS=1
[ "$rc" != 0 ] && [ "$(gold)" = 26.6 ] && grep -q 'tool update failed' <<<"$out" &&
    ok "a failed tool update leaves the image in place" || bad "brew: rc=$rc $out"

run listfail FAKE_UPDATE="$update" FAKE_LIST_FAILS=1
[ "$rc" != 0 ] && [ "$(gold)" = 26.6 ] && grep -q 'cannot list the updates' <<<"$out" &&
    ok "a failed update listing is not read as no update" || bad "listfail: rc=$rc $out"

run rename FAKE_UPDATE="$update" FAKE_RENAME_FAILS=gold--refresh-new
[ "$rc" != 0 ] && [ "$(gold)" = 26.6 ] && [ "$(left)" = "gold gold--refresh-new " ] &&
    ok "a failed swap puts the old image back" || bad "rename: rc=$rc left=$(left) $out"

run newest FAKE_UPDATE="$update" FAKE_OLDER="macOS Tahoe 26.7-25G00"
[ "$rc" = 0 ] && [ "$(gold)" = 26.7.5 ] &&
    ok "the newest of several updates is installed" || bad "newest: rc=$rc $out"

run install FAKE_UPDATE="macOS Tahoe 26.6-25G99" FAKE_INSTALL_FAILS=1
[ "$rc" != 0 ] && grep -q 'macOS update failed' <<<"$out" && [ "$(left)" = "gold gold--refresh-new " ] &&
    ok "a failed install stops, also when the version would not change" || bad "install: rc=$rc left=$(left) $out"

run killed FAKE_UPDATE="$update" FAKE_RENAME_KILLS=gold--refresh-new
[ "$rc" != 0 ] && [ "$(gold)" = 26.6 ] && [ "$(left)" = "gold gold--refresh-new " ] &&
    ok "a run that dies between the renames restores the name" || bad "killed: rc=$rc left=$(left) $out"

mkdir -p "$tmp/leftover/store/gold--refresh-new"
run leftover
[ "$rc" != 0 ] && grep -q 'left from an earlier run' <<<"$out" && [ "$(cat "$store/gold/state")" = stopped ] &&
    ok "a copy left from an earlier run stops the next one" || bad "leftover: rc=$rc $out"

[ "$fails" = 0 ] && echo "PASS test-tart-refresh" || { echo "$fails FAILED"; exit 1; }
