#!/usr/bin/env bash
# Usage: bash scripts/lib/test-doctor-go-checks.sh
# Promise: doctor C157 counts the shell checks the placed Go program can answer, WARNs when a checked file or the program itself is another one, and says OK without a program.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=fixture-tempdir.sh
. "$HERE/fixture-tempdir.sh" || exit 1
W="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$W"' EXIT
failures=0
REPO_ROOT="$W/repo"
export HOME="$W/home"
emit() { printf '%s %s: %s | %s\n' "$1" "$2" "$3" "${4:-}"; }
# shellcheck source=doctor-go-checks.sh
. "$HERE/doctor-go-checks.sh" || exit 1

want() {
    local label="$1" text="$2" out
    out="$(check_c157_go_answers)"
    case "$out" in
        "$text"*) printf 'ok   %s\n' "$label" ;;
        *) printf 'FAIL %s: %s\n' "$label" "$out"; failures=$((failures + 1)) ;;
    esac
}
sum() { if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi | cut -d ' ' -f 1; }
row() { printf '%s %s %s\n' "$(sum "$REPO_ROOT/$1")" "$(git hash-object --no-filters -- "$REPO_ROOT/$1")" "$1"; }
pin() { printf '# shellcheck shell=bash\nexport PHASE_PIN_PROGRAM=%s\n' "$1" > "$REPO_ROOT/scripts/hooks/lib/phase-pin.sh"; }

mkdir -p "$REPO_ROOT/scripts/hooks/lib" "$REPO_ROOT/scripts/himmel/phase" "$HOME/.himmel/phase"
printf 'one.sh\ntwo.sh\n' > "$REPO_ROOT/scripts/himmel/phase/shell-chain.checks"
for f in one two; do echo "echo $f" > "$REPO_ROOT/scripts/hooks/$f.sh"; done
echo 'shared=1' > "$REPO_ROOT/scripts/hooks/lib/shared.sh"
want "no program" "OK C157-go-answers: the Go program is not switched on here"

program="$HOME/.himmel/phase/himmel"
{
    printf '\177ELF\0\001\002\n# the list\n\ncheck one.sh\n'
    row scripts/hooks/one.sh
    printf '\ncheck two.sh\n'
    row scripts/hooks/two.sh
    row scripts/hooks/lib/shared.sh
    printf '\0\003more\n'
} > "$program"
pin "$(sum "$program")"
want "every file is the compared one" "OK C157-go-answers: Go answers: 2 of 2 checks"

echo 'shared=2' > "$REPO_ROOT/scripts/hooks/lib/shared.sh"
want "a file that one check reads changed" "WARN C157-go-answers: Go answers: 1 of 2 checks before a shell command; these run as slower scripts because their files changed after the program was built: two |"
echo 'shared=1' > "$REPO_ROOT/scripts/hooks/lib/shared.sh"

echo three.sh >> "$REPO_ROOT/scripts/himmel/phase/shell-chain.checks"
want "a check the program does not know" "WARN C157-go-answers: Go answers: 2 of 3 checks before a shell command; these run as slower scripts because their files changed after the program was built: three |"

pin 0000000000000000000000000000000000000000000000000000000000000000
want "a program the checkout does not name" "WARN C157-go-answers: Go answers: 0 of 3 checks before a shell command; the program here is not the one this checkout names"

printf '%s failure(s)\n' "$failures"
[ "$failures" -eq 0 ]
