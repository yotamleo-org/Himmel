#!/usr/bin/env bash
# scripts/ci/propose-phase-program.sh - say whether main needs a new himmel program, and write its digests into the pin file.
# Usage: propose-phase-program.sh due <commit> [<newer>] (exit 0 when the program built from <commit> is behind <newer>, 1 when not; without <newer> it is HEAD) | write <digest-lines> <commit> | there <pin-file> <asset-lines> (exit 0 when every file the pin file names is among the lines "sha256:<sha256> himmel-<sha256>"). Platform guard: POSIX bash 3.2+, git.
set -uo pipefail

usage() { echo "usage: propose-phase-program.sh due <commit> [<newer>] | write <digest-lines> <commit> | there <pin-file> <asset-lines>" >&2; exit 2; }
die() { echo "phase program proposal: $*" >&2; exit 2; }
root=$(cd "$(dirname "$0")/../.." && pwd) && cd "$root" || exit 2
pin=scripts/hooks/lib/phase-pin.sh
named=scripts/himmel/phase-program.commit
sheet=core/internal/guards/ported.sha256
lists=scripts/himmel/phase

live_sums() {
    local list='' names name one
    names=$(git show "$2:$pin" | sed -n "s/^export PHASE_PIN_ENTRY='\([A-Za-z0-9.-]*\) .*/\1/p") && [ -n "$names" ] || return
    for name in $names; do
        one=$(git show "$2:$lists/$name.checks") && [ -n "$one" ] || return
        list="$list$one"$'\n'
    done
    git show "$1:$sheet" | awk '
        NR == FNR { live[$1] = 1; next }
        $1 == "check" { on = ($2 in live) }
        on || $1 == "shfmt" { print }
    ' <(echo "$list") -
}

asked_lines() {
    local name file sums _ list=$1
    [ -f "$list" ] || return 0
    while read -r _ name _; do
        sums=''
        for file in "$lists/$name.json" "$lists/$name.checks"; do
            if command -v sha256sum > /dev/null 2>&1; then file=$(sha256sum < "$file"); else file=$(shasum -a 256 < "$file"); fi || return
            sums="$sums ${file%% *}"
        done
        echo "export PHASE_PIN_ENTRY='$name$sums'"
    done < "$list"
}

case "${1:-}" in
    due)
        [ $# -eq 2 ] || [ $# -eq 3 ] || usage
        git rev-parse --verify --quiet "$2^{commit}" > /dev/null || die "no commit $2 here"
        if ! grep -q '^export PHASE_PIN_PROGRAM_' "$pin"; then echo "due: the pin file has no line per system"; exit 0; fi
        before=$(live_sums "$2" "${3:-HEAD}") || die "cannot read $sheet at $2"
        now=$(live_sums "${3:-HEAD}" "${3:-HEAD}") || die "cannot read $sheet"
        if [ "$before" != "$now" ]; then echo "due: a file that a switched-on check reads has changed since $2"; exit 0; fi
        git diff --quiet "$2" "${3:-HEAD}" -- scripts/himmel/build-phase-program.sh core/go.mod core/go.sum core/cmd core/internal \
            ":(exclude)$sheet" ':(exclude,glob)core/**/*_test.go' ':(exclude,glob)core/**/testdata/**'
        case $? in
            0) echo "not due: nothing the program needs has changed since $2"; exit 1 ;;
            1) echo "due: the code of the program has changed since $2"; exit 0 ;;
            *) die "cannot compare with $2" ;;
        esac ;;
    write)
        [ $# -eq 3 ] || usage
        commit=$(git rev-parse --verify --quiet "$3^{commit}") || die "no commit $3 here"
        ! grep -qvE '^(darwin|linux)_(amd64|arm64)=[0-9a-f]{64}$' "$2" || die "$2 has a line of another form"
        [ "$(cut -d= -f1 "$2" | LC_ALL=C sort | xargs)" = 'darwin_arm64 linux_amd64 linux_arm64' ] || die "$2 does not name each system once"
        entries=$(asked_lines "$lists/plugin" && asked_lines "$lists/antigravity" && sed -n "/^export PHASE_PIN_ENTRY='himmel-ops-/d; /^export PHASE_PIN_ENTRY='agy-/d; /^export PHASE_PIN_ENTRY=/p" "$pin") || die "cannot read the entries of the plugin and of Antigravity"
        entries=$(printf '%s\n' "$entries" | LC_ALL=C sort)
        general=$(sed -n 's/^linux_amd64=//p' "$2")
        {
            echo '# shellcheck shell=bash'
            echo "export PHASE_PIN_PROGRAM=$general"
            LC_ALL=C sort "$2" | sed 's/^/export PHASE_PIN_PROGRAM_/'
            grep '^export PHASE_PIN_WRAPPER=' "$pin"
            printf '%s\n' "$entries"
        } > "$pin.new" || die "cannot write $pin.new"
        cat "$pin.new" > "$pin" || die "cannot write $pin"
        rm -f "$pin.new"
        echo "$commit" > "$named" || die "cannot write $named" ;;
    there)
        [ $# -eq 3 ] || usage
        digests=$(sed -n 's/^export PHASE_PIN_PROGRAM_[a-z0-9_]*=//p' "$2") || die "cannot read $2"
        case "$(sed -n 's/^export PHASE_PIN_PROGRAM_//p' "$2" | sed -E 's/=[0-9a-f]{64}$/=digest/' | tr '\n' ' ')" in
            ''|'darwin_arm64=digest linux_amd64=digest linux_arm64=digest ') ;;
            *) echo "$2 does not name each system once"; exit 1 ;;
        esac
        for digest in $digests; do
            grep -qxF "sha256:$digest himmel-$digest" "$3" || { echo "the release has no right file himmel-$digest"; exit 1; }
        done ;;
    *) usage ;;
esac
