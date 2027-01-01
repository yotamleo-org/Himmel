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
    out="$(go_check_answers)"
    case "$out" in
        "$text"*) printf 'ok   %s\n' "$label" ;;
        *) printf 'FAIL %s: %s\n' "$label" "$out"; failures=$((failures + 1)) ;;
    esac
}
sum() { if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi | cut -d ' ' -f 1; }
row() { printf '%s %s %s\n' "$(sum "$REPO_ROOT/$1")" "$(git hash-object --no-filters -- "$REPO_ROOT/$1")" "$1"; }
PIN="$REPO_ROOT/scripts/hooks/lib/phase-pin.sh"
H="$REPO_ROOT/scripts/himmel"
pin() {
    {
        printf '# shellcheck shell=bash\nexport PHASE_PIN_PROGRAM=%s\n' "$1"
        [ $# -lt 2 ] || printf 'export PHASE_PIN_PROGRAM_%s\n' "${@:2}"
        printf "export PHASE_PIN_WRAPPER=%s\nexport PHASE_PIN_ENTRY='shell-chain %s %s'\n" "$(sum "$H/phase-entry.sh")" "$(sum "$H/phase/shell-chain.json")" "$(sum "$H/phase/shell-chain.checks")"
    } > "$PIN"
}

mkdir -p "$REPO_ROOT/scripts/hooks/lib" "$REPO_ROOT/scripts/himmel/phase" "$HOME/.himmel/phase"
chain() {
    printf '%s\n' "$@" > "$H/phase/shell-chain.checks"
    jq -n '{format: 1, groups: [{id: "claude:PreToolUse:0", event: "PreToolUse", matcher: "Bash", harnesses: ["claude"],
        members: ($ARGS.positional | to_entries | map({script: ("scripts/hooks/" + .value), guard: (.value | rtrimstr(".sh")), order: .key, timeout_ms: 9500}))}]}' --args "$@" > "$H/phase/shell-chain.json"
}
chain one.sh two.sh
cp "$HERE/../himmel/phase-program.sh" "$H/"
echo 'the starter' > "$H/phase-entry.sh"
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
chmod 755 "$program"
pin "$(sum "$program")"
want "every file is the compared one" "OK C157-go-answers: Go answers: 2 of 2 checks"

echo 'shared=2' > "$REPO_ROOT/scripts/hooks/lib/shared.sh"
want "a file that one check reads changed" "WARN C157-go-answers: Go answers: 1 of 2 checks before a shell command; these run as slower scripts because their files changed after the program was built: two |"
echo 'shared=1' > "$REPO_ROOT/scripts/hooks/lib/shared.sh"

none="WARN C157-go-answers: Go answers: 0 of 2 checks before a shell command;"
chmod 644 "$program"
want "a program that may not be started" "$none the program here may not be started"
chmod 755 "$program"
mv "$H/phase/shell-chain.json" "$W/index"
want "no index" "$none the starter or its list is missing"
echo '{"other":1}' > "$H/phase/shell-chain.json"
want "another index" "$none the starter or its list is missing or not the one"
mv "$W/index" "$H/phase/shell-chain.json"
echo 'another starter' > "$H/phase-entry.sh"
want "another starter" "$none the starter or its list is missing or not the one"
echo 'the starter' > "$H/phase-entry.sh"
mv "$PIN" "$W/pin"
want "no pin file" "$none $PIN is missing"
mkfifo "$PIN"
want "a pipe in place of the pin file" "$none $PIN is missing"
rm "$PIN"
ln -s "$W/pin" "$PIN"
want "a link in place of the pin file" "$none $PIN is missing or a link"
rm "$PIN"
cp "$W/pin" "$PIN"
mv "${PIN%/*}" "$W/lib-away"
ln -s "$W/lib-away" "${PIN%/*}"
want "a link in place of its folder" "$none $PIN is missing or a link"
rm "${PIN%/*}"
mv "$W/lib-away" "${PIN%/*}"
rm "$PIN"
zeros=$(printf '%064d' 0) own=$(sum "$program") lines=()
for s in darwin_amd64 darwin_arm64 linux_amd64 linux_arm64; do lines+=("$s=$own"); done
pin "$zeros" "${lines[@]}"
want "the line of this system names the program" "OK C157-go-answers: Go answers: 2 of 2 checks"
other=darwin_arm64
[ "$(uname -s)" != Darwin ] || other=linux_arm64
form="$none the pin file has another form or no line for this computer"
pin "$own" "$other=$own"
want "only another system has a line" "$form"
pin "$own" "solaris_sparc=$own"
want "a line for an unknown system" "$form"
pin "$own"
echo >> "$PIN"
want "an empty line after the entries" "$form"
pin "$own"
printf '%s' "$(cat "$PIN")" > "$W/cut"
cat "$W/cut" > "$PIN"
want "no end of line at the end" "$form"
pin "$own"

chain one.sh two.sh three.sh
pin "$own"
want "a check the program does not know" "WARN C157-go-answers: Go answers: 2 of 3 checks before a shell command; these run as slower scripts because their files changed after the program was built: three |"

pin 0000000000000000000000000000000000000000000000000000000000000000
want "a program the checkout does not name" "WARN C157-go-answers: Go answers: 0 of 3 checks before a shell command; the program here is not the one this checkout names"

printf '%s failure(s)\n' "$failures"
[ "$failures" -eq 0 ]
