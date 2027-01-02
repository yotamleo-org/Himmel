#!/usr/bin/env bash
# Promise: the short user pages name only programs, commands and flags that exist, and quote only messages that stand in the code.
# selector: tree-scan
# shellcheck disable=SC2016
# Usage: bash scripts/docs/test-short-user-pages.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
PAGES="docs/setup/update.md docs/setup/uninstall.md docs/guide/settings.md"
CTL="$ROOT/scripts/himmelctl/bin.js"

fail=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n       %s\n' "$1" "$2"; }

commands() {
  {
    awk '/^```/ { on = ($0 == "```bash"); next } on' "$1" | sed 's/  *#.*//; s/^#.*//'
    grep -oE '`(himmelctl|bash|node) [^`]*`' "$1" | tr -d '`'
  } | grep -E '^(himmelctl|bash|node) ' | sort -u
}
missing_commands() {
  local line program rest word
  while IFS= read -r line; do
    read -r program rest <<<"$line"
    if [ "$program" != himmelctl ]; then
      read -r word rest <<<"$rest"
      program="$ROOT/${word#*/himmel/}"
      if [ "${word%%/himmel/*}" != '~' ] || [ ! -f "$program" ]; then echo "$word"; continue; fi
      [ "$program" != "$CTL" ] || program=himmelctl
    fi
    if [ "$program" = himmelctl ]; then
      program="$CTL"
      read -r word rest <<<"$rest"
      [ -z "$word" ] || grep -qE "^      case '$word':|^  if \(argv\[(0|ci)\] === '$word'\)|^const SCRIPT_VERBS = .*[{ ]$word: " "$CTL" || echo "himmelctl $word"
    fi
    for word in $rest; do
      case "$word" in --*) grep -qE "^[^#]*(^|[ '|])${word}['|)]" "$program" || echo "${program##*/} $word" ;; esac
    done
  done < <(commands "$1")
}
messages() { sed -n 's/^| `\([^`]*\)`.*/\1/p' "$1"; }
missing_messages() {
  local message
  while IFS= read -r message; do
    git -C "$ROOT" grep -qF -e "$message" -- scripts ':!*.md' ':(exclude,glob)**/test-*' ':(exclude,glob)**/tests/**' ':(exclude,glob)**/fixtures/**' || echo "$message"
  done < <(messages "$1")
}
none() {
  if [ -z "$2" ]; then ok "$1"; else bad "$1" "not there: $(tr '\n' ';' <<<"$2")"; fi
}

for page in $PAGES; do
  if [ -z "$(commands "$ROOT/$page" 2>/dev/null)" ]; then bad "$page has commands" "no page, or nothing to compare"; continue; fi
  none "$page: every program, command and flag exists" "$(missing_commands "$ROOT/$page")"
  [ "$page" = docs/guide/settings.md ] || [ -n "$(messages "$ROOT/$page")" ] || bad "$page has messages" "nothing to compare"
  none "$page: every quoted message stands in the code" "$(missing_messages "$ROOT/$page")"
done

fx="$(tmpdir)" || exit 1
trap 'rm -rf "$fx"' EXIT
printf '%s\n' '```bash' 'himmelctl update' 'himmelctl made-up' 'bash ~/himmel/scripts/made-up.sh' 'bash ~/himmel/scripts/adopt.sh --scope project --made-up  # why' '```' 'and `himmelctl uninstall --made-up`' \
  '| `a message that no program prints` | x |' '| `histories diverged; resolve manually, then re-run` | x |' > "$fx/page.md"
got="$(missing_commands "$fx/page.md" | sort | tr '\n' ';')$(missing_messages "$fx/page.md")"
if [ "$got" = 'adopt.sh --made-up;bin.js --made-up;himmelctl made-up;~/himmel/scripts/made-up.sh;a message that no program prints' ]; then ok "control: made-up names are found, real ones pass"; else bad "control: made-up names are found, real ones pass" "got '$got'"; fi

[ "$fail" -eq 0 ]
