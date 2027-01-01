#!/usr/bin/env bash
# scripts/himmel/phase-program.sh - fetch, place or remove the himmel program that phase-entry.sh asks, count its calls.
# standalone-cli: operator — run by hand, the on and off switch of the program on this machine.
# Usage: phase-program.sh on <built-file> <sha256> [<live-list>] | due [<commit>] | fetch | pinned | off | state | count. Platform guard: POSIX bash 3.2+; sha256sum or shasum.
set -uo pipefail

usage() { echo "usage: phase-program.sh on <built-file> <sha256> [<live-list>] | due [<commit>] | fetch | pinned | off | state | count" >&2; exit 2; }
die() { echo "phase program: $*" >&2; exit 1; }
sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{ print $1 }'
    else shasum -a 256 "$1" | awk '{ print $1 }'; fi
}
pinned_program() {
    local system_name='' last_byte
    case "$(command -p uname -sm)" in
        'Linux x86_64') system_name=linux_amd64 ;;
        'Linux aarch64') system_name=linux_arm64 ;;
        'Darwin arm64') system_name=darwin_arm64 ;;
        'Darwin x86_64') system_name=darwin_amd64 ;;
    esac
    [ "$(LC_ALL=C tr -d '\000' < "$1" | wc -c)" -eq "$(wc -c < "$1")" ] && last_byte=$(tail -c 1 "$1") && [ -z "$last_byte" ] || return 1
    LC_ALL=C awk -v system_name="$system_name" '
        function no() { bad = 1; exit 1 }
        function hex(s) { return length(s) == 64 && s !~ /[^0-9a-f]/ }
        NR == 1 { if ($0 != "# shellcheck shell=bash") no(); next }
        NR == 2 { program = substr($0, 26); if (index($0, "export PHASE_PIN_PROGRAM=") != 1 || !hex(program)) no(); next }
        !wrapped && index($0, "export PHASE_PIN_PROGRAM_") == 1 {
          if (split(substr($0, 26), pair, "=") != 2 || pair[1] !~ /^(darwin|linux)_(amd64|arm64)$/ || !hex(pair[2]) || pair[1] "" <= last "") no()
          if (last == "") program = ""
          last = pair[1]
          if (pair[1] == system_name) program = pair[2]
          next
        }
        !wrapped { if (index($0, "export PHASE_PIN_WRAPPER=") != 1 || !hex(substr($0, 26))) no(); wrapped = 1; next }
        { if (index($0, "export PHASE_PIN_ENTRY=\047") != 1 || substr($0, length($0)) != "\047") no()
          value = substr($0, 25, length($0) - 25)
          if (split(value, part, " ") != 3 || value != part[1] " " part[2] " " part[3]) no()
          if (part[1] !~ /^[A-Za-z0-9-]+([.][A-Za-z0-9-]+)?$/ || !hex(part[2]) || !hex(part[3]) || part[1] "" <= last_entry "") no()
          last_entry = part[1] }
        END { if (bad || !wrapped || last_entry == "") exit 1; if (program == "") exit 3; print program }
    ' "$1"
}

record_of() {
    local mtime
    mtime=$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1") || return
    printf 'sha256=%s\nsize=%s\nmtime=%s\n' "$2" "$(wc -c < "$1" | tr -d ' ')" "$mtime"
}
switched_off() { [ -e "$dir/off" ] || [ -L "$dir/off" ]; }
due_program() {
    local copy=$1 from=$2 want blob main
    ! switched_off || return 3
    if [ -n "$from" ]; then git -C "$here" show "$from:scripts/hooks/lib/phase-pin.sh" > "$copy" 2>/dev/null
    else cat "$here/../hooks/lib/phase-pin.sh" > "$copy" 2>/dev/null; fi || return 3
    grep -q '^export PHASE_PIN_PROGRAM_' "$copy" || return 3
    want=$(pinned_program "$copy") || return
    if [ -x "$dir/himmel" ] && [ -f "$dir/placed" ] && [ "$(sha256_of "$dir/himmel")" = "$want" ] &&
        [ "$(record_of "$dir/himmel" "$want")" = "$(cat "$dir/placed")" ]; then return 3; fi
    blob=$(git hash-object --no-filters -- "$copy") &&
        main=$(git -C "$here" log -1 -m --first-parent --format=%H --find-object="$blob" refs/remotes/origin/main -- ../hooks/lib/phase-pin.sh) &&
        [ -n "$main" ] || return 4
    [ ! -L "$dir" ] || return 5
    echo "$want"
}

[ -n "${HOME:-}" ] || die "no home directory"
dir=$HOME/.himmel/phase
here=$(dirname "$0")

new='' locked='' work=''
trap clean_up EXIT
clean_up() {
    [ -z "$new" ] || rm -f "$new" "$new.placed" "$new.live"
    [ "$locked" != fetch ] || ! switched_off || rm -f "$dir/himmel" "$dir/placed" "$dir/live"
    [ -z "$locked" ] || rmdir "$dir/.lock"
    [ -z "$work" ] || { rm -f "$work/pin" "$work/himmel"; rmdir "$work"; }
}
place() {
    local pin pinned
    [ $# -eq 3 ] || { [ -f "$4" ] && [ -r "$4" ]; } || die "no file at $4"
    [ ! -d "$dir/live" ] || die "$dir/live is a directory; remove it first"
    case "$3" in ''|*[!0-9a-f]*) usage ;; esac
    [ "${#3}" -eq 64 ] || usage
    [ -f "$2" ] || die "no file at $2"
    pin=$here/../hooks/lib/phase-pin.sh
    [ -f "$pin" ] || die "no pin file in this checkout; nothing changed"
    pinned=$(pinned_program "$pin")
    case $? in
        0) [ "$pinned" = "$3" ] || die "the pin file of this checkout names another digest; nothing changed" ;;
        3) die "the pin file of this checkout has no program line for this computer; nothing changed" ;;
        *) die "the pin file of this checkout has another form; nothing changed" ;;
    esac
    [ ! -d "$dir/himmel" ] || die "$dir/himmel is a directory; remove it first"
    [ ! -d "$dir/placed" ] || die "$dir/placed is a directory; remove it first"
    [ "$1" = on ] || [ ! -L "$dir" ] || die "$dir is a link, and an update does not follow it; nothing changed"
    mkdir -p "$dir" || die "cannot create $dir"
    mkdir "$dir/.lock" 2>/dev/null || die "another on is running; if none is, remove $dir/.lock" # prim-ok: the program command runs with no shared lib loaded
    locked=$1
    new=$(mktemp "$dir/.new.XXXXXX") || die "cannot write in $dir" # prim-ok: the new file must be on the same filesystem as its place
    cp -- "$2" "$new" || die "cannot copy $2"
    [ "$(sha256_of "$new")" = "$3" ] || die "the file does not have the digest $3; nothing changed"
    chmod 755 "$new" || die "cannot make the file runnable"
    record_of "$new" "$3" > "$new.placed" || die "cannot write the record"
    [ $# -eq 3 ] || { cp -- "$4" "$new.live" && chmod 600 "$new.live"; } || die "cannot copy the live list; nothing changed"
    if [ "$1" = on ]; then rm -f "$dir/off" || die "cannot remove $dir/off"
    elif switched_off; then die "it was switched off meanwhile; nothing changed"; fi
    mv -f "$new" "$dir/himmel" || die "cannot place the file"
    mv -f "$new.placed" "$dir/placed" || die "cannot place the record"
    if [ $# -eq 4 ]; then
        mv -f "$new.live" "$dir/live" || die "cannot place the live list"
    else
        rm -f "$dir/live" || die "cannot remove the old live list"
    fi
    [ "$1" = on ] || ! switched_off || die "it was switched off meanwhile, so it is off"
    [ -f "$dir/himmel" ] || die "it was switched off meanwhile, so it is off"
    echo "phase program: on, $3"
}

case "${1:-}" in
    on)
        [ $# -eq 3 ] || [ $# -eq 4 ] || usage
        place on "${@:2}" ;;
    due|fetch)
        [ $# -eq 1 ] || { [ "$1" = due ] && [ $# -eq 2 ]; } || usage
        mkdir -p "${dir%/*}" || die "cannot create ${dir%/*}"
        work=$(mktemp -d "${dir%/*}/.program.XXXXXX") || die "cannot make a folder for the download" # prim-ok: the program command runs with no shared lib loaded
        want=$(due_program "$work/pin" "${2:-}")
        case $? in
            0) ;;
            3) echo "phase program: nothing to fetch"; exit 3 ;;
            4) die "the pin file of this checkout was never the one on main; nothing changed" ;;
            5) die "$dir is a link, and an update does not follow it; nothing changed" ;;
            *) die "the pin file of this checkout has another form; nothing changed" ;;
        esac
        [ "$1" = fetch ] || { echo "$want"; exit 0; }
        page=$(sed -n 's/^HIMMEL_RELEASES_PAGE="\(https:[^"]*\)".*/\1/p' "$here/../lib/release-check.sh") && [ -n "$page" ] ||
            die "cannot read where the releases are; nothing changed"
        curl -q -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 120 --max-filesize 100000000 \
            -o "$work/himmel" "$page/download/phase-program/himmel-$want" || die "the download failed; nothing changed"
        place fetch "$work/himmel" "$want" ;;
    pinned)
        [ $# -eq 1 ] || usage
        [ -f "$(dirname "$0")/../hooks/lib/phase-pin.sh" ] || die "no pin file in this checkout"
        pinned_program "$(dirname "$0")/../hooks/lib/phase-pin.sh" ;;
    off)
        [ $# -eq 1 ] || usage
        marked=''
        mkdir -p "$dir" && { { [ -f "$dir/off" ] && [ ! -L "$dir/off" ]; } || { rm -f "$dir/off" && (set -C; : > "$dir/off"); }; } && marked=1
        rm -f "$dir/himmel" "$dir/placed" "$dir/live" || die "cannot remove the program"
        [ -n "$marked" ] || die "it is off, but the next update may place it again: cannot write $dir/off"
        echo "phase program: off" ;;
    state)
        [ $# -eq 1 ] || usage
        program=$(sed -n 's/^sha256=//p' "$dir/placed" 2>/dev/null)
        lines=0 good=0
        while IFS=' ' read -r event name sha index blob; do
            lines=$((lines + 1))
            key=$event.$name
            [ -f "$here/phase/$key.json" ] || key=$name
            [ -f "$here/phase/$key.json" ] && [ "$sha" = "$program" ] && [ "$index" = "$(sha256_of "$here/phase/$key.json")" ] &&
                [ "$blob" = "$(git hash-object --no-filters -- "$here/../hooks/$(head -n 1 "$here/phase/$key.checks")" 2>/dev/null)" ] && good=$((good + 1))
        done 2>/dev/null < "$dir/live"
        note=''
        [ -z "$program" ] || { [ -f "$dir/himmel" ] && [ "$(sha256_of "$dir/himmel")" = "$program" ]; } || note=' (the placed file differs from this record)'
        echo "program: ${program:-none}$note"
        echo "live list: $lines lines, $good count in this checkout" ;;
    count)
        [ $# -eq 1 ] || usage
        { cat "$HOME/.himmel/log/answered.log" "$HOME/.himmel/log/fallback.log" 2>/dev/null || :; } | awk '
            { entry = ""; cause = ""
              for (i = 1; i <= NF; i++) { if ($i ~ /^entry=/) entry = substr($i, 7); if ($i ~ /^cause=/) cause = substr($i, 7) }
              if (entry == "") next
              seen[entry] = 1
              if (cause == "") go[entry]++; else if (cause == "pin") behind[entry]++; else { back[entry]++; by[entry " " cause]++ } }
            END { for (entry in seen) {
                    causes = ""
                    for (key in by) { split(key, part, " "); if (part[1] == entry) causes = causes (causes == "" ? "" : ", ") part[2] " " by[key] }
                    printf "%s: %d through Go, %d fallbacks%s%s\n", entry, go[entry], back[entry], (causes == "" ? "" : " (" causes ")"), (behind[entry] ? ", " behind[entry] " sessions behind the pin" : "") } }
        ' | sort | { grep . || echo "no calls yet"; } ;;
    *) usage ;;
esac
