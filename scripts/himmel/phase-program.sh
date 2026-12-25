#!/usr/bin/env bash
# scripts/himmel/phase-program.sh - place or remove the himmel program that phase-entry.sh asks, count its calls, write its pin file.
# standalone-cli: operator — run by hand, the on and off switch of the program on this machine.
# Usage: phase-program.sh on <built-file> <sha256> | off | count | pin <built-file> <name>. Platform guard: POSIX bash 3.2+, no sourced files; sha256sum or shasum.
set -uo pipefail

usage() { echo "usage: phase-program.sh on <built-file> <sha256> | off | count | pin <built-file> <name>" >&2; exit 2; }
die() { echo "phase program: $*" >&2; exit 1; }
sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{ print $1 }'
    else shasum -a 256 "$1" | awk '{ print $1 }'; fi
}

[ -n "${HOME:-}" ] || die "no home directory"
dir=$HOME/.himmel/phase

case "${1:-}" in
    on)
        [ $# -eq 3 ] || usage
        case "$3" in ''|*[!0-9a-f]*) usage ;; esac
        [ "${#3}" -eq 64 ] || usage
        [ -f "$2" ] || die "no file at $2"
        [ ! -d "$dir/himmel" ] || die "$dir/himmel is a directory; remove it first"
        mkdir -p "$dir" || die "cannot create $dir"
        new=$(mktemp "$dir/.new.XXXXXX") || die "cannot write in $dir" # prim-ok: the new file must be on the same filesystem as its place
        trap 'rm -f "$new" "$new.placed"' EXIT
        cp -- "$2" "$new" || die "cannot copy $2"
        [ "$(sha256_of "$new")" = "$3" ] || die "the file does not have the digest $3; nothing changed"
        chmod 755 "$new" || die "cannot make the file runnable"
        mtime=$(stat -c %Y "$new" 2>/dev/null || stat -f %m "$new") || die "cannot read the file's time"
        printf 'sha256=%s\nsize=%s\nmtime=%s\n' "$3" "$(wc -c < "$new" | tr -d ' ')" "$mtime" > "$new.placed" || die "cannot write the record"
        mv -f "$new" "$dir/himmel" || die "cannot place the file"
        mv -f "$new.placed" "$dir/placed" || die "cannot place the record"
        echo "phase program: on, $3" ;;
    off)
        [ $# -eq 1 ] || usage
        rm -f "$dir/himmel" "$dir/placed" || die "cannot remove the program"
        echo "phase program: off" ;;
    count)
        [ $# -eq 1 ] || usage
        cat "$HOME/.himmel/log/answered.log" "$HOME/.himmel/log/fallback.log" 2>/dev/null | awk '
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
    pin)
        [ $# -eq 3 ] || usage
        case "$3" in ''|*[!A-Za-z0-9_-]*) usage ;; esac
        root=$(cd "$(dirname "$0")/../.." && pwd) || die "cannot find the checkout"
        lines=''
        for part in "PROGRAM $2" "INDEX $root/scripts/himmel/phase/$3.json" "CHECKS $root/scripts/himmel/phase/$3.checks" "WRAPPER $root/scripts/himmel/phase-entry.sh"; do
            file=${part#* }
            [ -f "$file" ] || die "no file at $file; nothing written"
            digest=$(sha256_of "$file") && [ -n "$digest" ] || die "cannot read $file; nothing written"
            lines="${lines}PHASE_PIN_${part%% *}=$digest
"
        done
        out=$root/scripts/hooks/lib/phase-pin.sh
        new=$(mktemp "$root/scripts/hooks/lib/.pin.XXXXXX") || die "cannot write beside $out" # prim-ok: the new file must be on the same filesystem as its place
        trap 'rm -f "$new"' EXIT
        { printf '%s' "$lines" > "$new" && chmod 644 "$new" && mv -f "$new" "$out"; } || die "cannot write $out"
        echo "phase program: pin file written, $out" ;;
    *) usage ;;
esac
