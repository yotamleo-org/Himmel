#!/usr/bin/env bash
# test-ask-program.sh - the plugin's starter asks the himmel program only in a himmel checkout, and never lets a call through unchecked.
# Promise: another project's files answer for the plugin's checks, a call passes although the entry never said so, or today's command is lost.
# Platform guard: POSIX bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/../../../../scripts/lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
TMP=$(cd "$TMP" && pwd -P)
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: [$2]!=[$3]"; fails=$((fails + 1)); fi; }

mkdir -p "$TMP/plugin/lib" "$TMP/home/.himmel/phase" "$TMP/himmel/scripts/hooks/lib" "$TMP/other/scripts/hooks/lib" "$TMP/other/scripts/himmel"
cp "$HERE/ask-program.sh" "$TMP/plugin/"
cp "$HERE/lib/himmel-scope.sh" "$TMP/plugin/lib/"
PIN="export PHASE_PIN_ENTRY='some-entry 0 0'"
echo "$PIN" > "$TMP/himmel/scripts/hooks/lib/phase-pin.sh"
echo "$PIN" > "$TMP/other/scripts/hooks/lib/phase-pin.sh"
: > "$TMP/home/.himmel/phase/himmel"
for repo in himmel other; do git -C "$TMP/$repo" init -q; done
# shellcheck disable=SC2016 # the stand-in reads its own variables
printf '%s\n' 'printf "entry %s %s %s verdict=%s in=%s" "$1" "$2" "$3" "${HIMMEL_ENTRY_VERDICT-}" "$(cat)"' 'exit "$(cat "$HOME/code")"' > "$TMP/plugin/phase-entry.sh"
# shellcheck disable=SC2016 # the stand-in of today's command reads its own input
TODAY='printf "today in=%s" "$(cat)"; exit 7'

asked() {
  local project=$1 code=$2 event=${3:-PreToolUse}
  echo "$code" > "$TMP/home/code"
  printf 'the call' | HOME="$TMP/home" HIMMEL_REPO="${REPO-$TMP/himmel}" HANDOVER_DIR='' CLAUDE_PROJECT_DIR="$project" sh "$TMP/plugin/ask-program.sh" "$event" some-entry 400 "$TODAY" 2> "$TMP/err"
  printf ' rc=%s' "$?"
}

check "a himmel checkout: the entry is asked with the call" "$(asked "$TMP/himmel" 90)" "entry PreToolUse some-entry 400 verdict=1 in=the call rc=0"
check "a refusal stays a refusal" "$(asked "$TMP/himmel" 2)" "entry PreToolUse some-entry 400 verdict=1 in=the call rc=2"
for code in 0 1 126 127 137; do
  check "an entry that ends with $code before a call: refused" "$(asked "$TMP/himmel" $code)" "entry PreToolUse some-entry 400 verdict=1 in=the call rc=2"
  check "an entry that ends with $code before a call: the reason is given" "$(grep -c "code $code" "$TMP/err")" "1"
done
check "after a call the entry's own answer stands" "$(asked "$TMP/himmel" 0 PostToolUse)" "entry PostToolUse some-entry 400 verdict= in=the call rc=0"

check "another project, even with a pin file of its own: today's command" "$(asked "$TMP/other" 90)" "today in=the call rc=7"
check "no project folder: today's command" "$(asked "" 90)" "today in=the call rc=7"
check "a project folder that is not there: today's command" "$(asked "$TMP/gone" 90)" "today in=the call rc=7"
check "the himmel folder is not known: today's command" "$(REPO='' asked "$TMP/himmel" 90)" "today in=the call rc=7"
rm "$TMP/himmel/scripts/hooks/lib/phase-pin.sh"
check "a checkout without a pin file: today's command" "$(asked "$TMP/himmel" 90)" "today in=the call rc=7"
echo "export PHASE_PIN_ENTRY='shell-chain 0 0'" > "$TMP/himmel/scripts/hooks/lib/phase-pin.sh"
check "a pin file without this entry: today's command" "$(asked "$TMP/himmel" 90)" "today in=the call rc=7"
echo "$PIN" > "$TMP/himmel/scripts/hooks/lib/phase-pin.sh"
rm "$TMP/home/.himmel/phase/himmel"
check "no program placed: today's command" "$(asked "$TMP/himmel" 90)" "today in=the call rc=7"
: > "$TMP/home/.himmel/phase/himmel"

mkdir "$TMP/himmel/bin"
printf '#!/bin/sh\necho "a bash of the project"\nexit 90\n' > "$TMP/himmel/bin/bash"
chmod +x "$TMP/himmel/bin/bash"
check "a bash inside the project is never the one that checks" "$(PATH="$TMP/himmel/bin:$PATH" asked "$TMP/himmel" 2)" "entry PreToolUse some-entry 400 verdict=1 in=the call rc=2"

printf 'the call' | HOME="$TMP/home" sh "$TMP/plugin/ask-program.sh" PreToolUse some-entry 400 > /dev/null 2>&1
check "no command of today to fall back to: refused" "$?" "2"

[ "$fails" = 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
