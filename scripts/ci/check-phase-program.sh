#!/usr/bin/env bash
# scripts/ci/check-phase-program.sh - the digests in the pin file come from the commit the repository names, and that commit is on main.
# Usage: check-phase-program.sh needed <base> (exit 0 when the change touches them, 1 when not) | build <base> | same <branch head> (exit 0 when the merged files name what that head names). Platform guard: POSIX bash 3.2+, git, go for build.
set -uo pipefail

usage() { echo "usage: check-phase-program.sh needed|build|same <commit>" >&2; exit 2; }
die() { echo "phase program check: $*" >&2; exit 1; }
[ $# -eq 2 ] || usage
root=$(cd "$(dirname "$0")/../.." && pwd) && cd "$root" || exit 2
pin=scripts/hooks/lib/phase-pin.sh
named=scripts/himmel/phase-program.commit
base=$(git rev-parse --verify --quiet "$2^{commit}") || { echo "phase program check: no commit $2 here" >&2; exit 2; }
programs() { awk '/^export PHASE_PIN_PROGRAM/'; }

case "$1" in
    needed)
        before=$(git show "$base:$pin" | programs) && now=$(programs < "$pin") || exit 2
        [ "$before" = "$now" ] || exit 0
        git diff --quiet "$base" HEAD -- "$named" scripts/himmel/build-phase-program.sh scripts/ci/check-phase-program.sh
        case $? in 0) exit 1 ;; 1) exit 0 ;; *) exit 2 ;; esac ;;
    same)
        git diff --quiet "$base" HEAD -- "$pin" "$named"
        case $? in 0) ;; 1) die "the target branch changes $pin or $named; join it into this branch first" ;; *) exit 2 ;; esac ;;
    build)
        commit=$(cat "$named") || die "cannot read $named"
        case "$commit" in *[!0-9a-f]*) die "$named does not hold one full commit" ;; esac
        [ "${#commit}" -eq 40 ] || die "$named does not hold one full commit"
        git merge-base --is-ancestor "$commit" "$base" || die "the commit $commit is not on main"
        # shellcheck source=../lib/prim.sh
        . "$root/scripts/lib/prim.sh" || exit 1
        tmp=$(tmpdir) || die "cannot create a scratch directory"
        trap 'rm -rf "$tmp"' EXIT
        bash scripts/himmel/build-phase-program.sh "$commit" "$tmp" > "$tmp/built" || die "$commit does not build"
        echo "built from $commit on $(uname -sm):"
        cat "$tmp/built"
        programs < "$pin" > "$tmp/have" || die "cannot read $pin"
        sed -n 's/^linux_amd64=/export PHASE_PIN_PROGRAM=/p' "$tmp/built" > "$tmp/want" || die "cannot compare"
        lines=$(awk 'END { print NR }' "$tmp/have")
        [ "$lines" -le 1 ] || sed 's/^/export PHASE_PIN_PROGRAM_/' "$tmp/built" >> "$tmp/want" || die "cannot compare"
        diff "$tmp/want" "$tmp/have" || die "the pin file names other digests (>) than this build gives (<)"
        echo "the pin file names the same digests" ;;
    *) usage ;;
esac
