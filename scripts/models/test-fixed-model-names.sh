#!/usr/bin/env bash
# selector: tree-scan
# Promise: a script that holds a model name as fixed text is listed with the reason in fixed-model-names.tsv; every other script asks the model list, so a new default reaches it without an edit.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
ROWS="$ROOT/scripts/models/fixed-model-names.tsv"
fail=0
bad() { printf 'FAIL %s\n' "$1"; fail=$((fail + 1)); }

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh" || exit 1
tmp="$(himmel_tmp_mkdir fixed-model-names-test)" || exit 1
trap 'rm -rf "$tmp"' EXIT

unnumbered="$(bash "$ROOT/scripts/lib/supported-models.sh" list | grep -- - | grep -v -- '-[0-9]' | paste -sd '|' -)"
[ -n "$unnumbered" ] || { bad "the model list cannot be read"; exit 1; }
NAME="(opus|sonnet|haiku|fable|gpt|gemini|grok)-[0-9][a-z0-9.-]*|$unnumbered"
names_in() {
  git -C "$1" grep --untracked -InE "$NAME" -- scripts marketplace .claude \
    ':!*.md' ':!*.json' ':!*.jsonl' ':!*.tsv' ':!*.txt' ':!*.yml' ':!*.yaml' ':!*.html' \
    ':!scripts/evidence/drivers' ':!*test-*' ':!*test_*' ':!*testlib*' ':!*.test.*' ':!*fixture*' \
    ':!*/test/*' ':!*/tests/*' ':!*/testdata/*' |
    awk -v name="$NAME" '
      {
        path = $0; sub(/:.*/, "", path)
        text = substr($0, length(path) + 2); sub(/^[0-9]+:/, "", text)
        if (text ~ /^[ \t]*(#|\/\/|\/?\*)/) next
        while (match(text, name)) {
          found = substr(text, RSTART, RLENGTH); sub(/[.-]+$/, "", found)
          print path "\t" found
          text = substr(text, RSTART + RLENGTH)
        }
      }' | LC_ALL=C sort -u
}

listed="$tmp/listed"
awk -F '\t' '/^#/ || !NF { next }
  NF != 3 || $3 == "" { print "bad row: " $0 > "/dev/stderr"; exit 1 }
  { n = split($2, names, " "); for (i = 1; i <= n; i++) print $1 "\t" names[i] }' "$ROWS" > "$tmp/rows" \
  || bad "a row of fixed-model-names.tsv is not path, names, reason"
LC_ALL=C sort -u "$tmp/rows" > "$listed"

names_in "$ROOT" > "$tmp/found"
[ -s "$tmp/found" ] || bad "the scan found no name at all"
while IFS=$'\t' read -r path name; do
  bad "$path holds $name as fixed text: ask scripts/lib/supported-models.cjs for it, or list it with the reason in scripts/models/fixed-model-names.tsv"
done < <(LC_ALL=C comm -23 "$tmp/found" "$listed")
while IFS=$'\t' read -r path name; do
  bad "$path no longer holds $name: take it out of scripts/models/fixed-model-names.tsv"
done < <(LC_ALL=C comm -13 "$tmp/found" "$listed")

mkdir -p "$tmp/tree/scripts/a" && git -C "$tmp/tree" init -q || exit 1
# shellcheck disable=SC2016
printf '# claude-opus-5-1 in a comment\nMODEL="${M:-claude-opus-5-6}"; OTHER=openai/gpt-6.2-sol; THIRD=deepseek-flash\n' > "$tmp/tree/scripts/a/start"
printf 'M = "claude-opus-5-6"\n' > "$tmp/tree/scripts/a/test-start.py"
got="$(names_in "$tmp/tree")"
want="$(printf 'scripts/a/start\tdeepseek-flash\nscripts/a/start\tgpt-6.2-sol\nscripts/a/start\topus-5-6')"
[ "$got" = "$want" ] || bad "a planted name is not found, or a comment or a test counts: $got"

[ "$fail" -eq 0 ] && echo "ok: every fixed model name has its reason"
[ "$fail" -eq 0 ]
