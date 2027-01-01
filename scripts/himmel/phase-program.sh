#!/usr/bin/env bash
# scripts/himmel/phase-program.sh - place or remove the himmel program that phase-entry.sh asks, count its calls.
# standalone-cli: operator — run by hand, the on and off switch of the program on this machine.
# Usage: phase-program.sh on <built-file> <sha256> [<live-list>] | off | state | count. Platform guard: POSIX bash 3.2+, no sourced files; sha256sum or shasum.
set -uo pipefail

usage() { echo "usage: phase-program.sh on <built-file> <sha256> [<live-list>] | off | state | count" >&2; exit 2; }
die() { echo "phase program: $*" >&2; exit 1; }
sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{ print $1 }'
    else shasum -a 256 "$1" | awk '{ print $1 }'; fi
}
this_system() {
    local os='' machine=''
    case "$OSTYPE" in linux*) os=linux ;; darwin*) os=darwin ;; esac
    case "$HOSTTYPE" in x86_64|amd64) machine=amd64 ;; aarch64|arm64*) machine=arm64 ;; esac
    printf '%s_%s' "$os" "$machine"
}

[ -n "${HOME:-}" ] || die "no home directory"
dir=$HOME/.himmel/phase

case "${1:-}" in
    on)
        [ $# -eq 3 ] || [ $# -eq 4 ] || usage
        [ $# -eq 3 ] || { [ -f "$4" ] && [ -r "$4" ]; } || die "no file at $4"
        [ ! -d "$dir/live" ] || die "$dir/live is a directory; remove it first"
        case "$3" in ''|*[!0-9a-f]*) usage ;; esac
        [ "${#3}" -eq 64 ] || usage
        [ -f "$2" ] || die "no file at $2"
        pin=$(dirname "$0")/../hooks/lib/phase-pin.sh
        [ -f "$pin" ] || die "no pin file in this checkout; nothing changed"
        line=PHASE_PIN_PROGRAM
        ! grep -q '^export PHASE_PIN_PROGRAM_' "$pin" || line=PHASE_PIN_PROGRAM_$(this_system)
        grep -q "^export $line=" "$pin" || die "the pin file of this checkout has no program line for this computer; nothing changed"
        grep -qx "export $line=$3" "$pin" || die "the pin file of this checkout names another digest; nothing changed"
        [ ! -d "$dir/himmel" ] || die "$dir/himmel is a directory; remove it first"
        [ ! -d "$dir/placed" ] || die "$dir/placed is a directory; remove it first"
        mkdir -p "$dir" || die "cannot create $dir"
        mkdir "$dir/.lock" 2>/dev/null || die "another on is running; if none is, remove $dir/.lock" # prim-ok: the program command runs with no shared lib loaded
        new=''
        trap '[ -z "$new" ] || rm -f "$new" "$new.placed" "$new.live"; rmdir "$dir/.lock"' EXIT
        new=$(mktemp "$dir/.new.XXXXXX") || die "cannot write in $dir" # prim-ok: the new file must be on the same filesystem as its place
        cp -- "$2" "$new" || die "cannot copy $2"
        [ "$(sha256_of "$new")" = "$3" ] || die "the file does not have the digest $3; nothing changed"
        chmod 755 "$new" || die "cannot make the file runnable"
        mtime=$(stat -c %Y "$new" 2>/dev/null || stat -f %m "$new") || die "cannot read the file's time"
        printf 'sha256=%s\nsize=%s\nmtime=%s\n' "$3" "$(wc -c < "$new" | tr -d ' ')" "$mtime" > "$new.placed" || die "cannot write the record"
        [ $# -eq 3 ] || { cp -- "$4" "$new.live" && chmod 600 "$new.live"; } || die "cannot copy the live list; nothing changed"
        mv -f "$new" "$dir/himmel" || die "cannot place the file"
        mv -f "$new.placed" "$dir/placed" || die "cannot place the record"
        if [ $# -eq 4 ]; then
            mv -f "$new.live" "$dir/live" || die "cannot place the live list"
        else
            rm -f "$dir/live" || die "cannot remove the old live list"
        fi
        [ -f "$dir/himmel" ] || die "it was switched off meanwhile, so it is off"
        echo "phase program: on, $3" ;;
    off)
        [ $# -eq 1 ] || usage
        rm -f "$dir/himmel" "$dir/placed" "$dir/live" || die "cannot remove the program"
        echo "phase program: off" ;;
    state)
        [ $# -eq 1 ] || usage
        here=$(dirname "$0")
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
