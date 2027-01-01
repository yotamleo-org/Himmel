#!/usr/bin/env bash
# The prompt to paste in docs/setup/install.md must give the same commands as the page below it.
# Usage: bash scripts/docs/test-install-prompt.sh [<page>]; exit 0 = every case passed, 1 = at least one failed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PAGE="${1:-$ROOT/docs/setup/install.md}"

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { echo "FAIL: $*" >&2; fail=$((fail + 1)); }

prompt=$(awk '/^## /{on = ($0 == "## Paste one prompt")} on && /^```/{if (in_p) exit; in_p = ($0 == "```text"); next} on && in_p' "$PAGE")
page=$(awk '/^```/{in_b = ($0 == "```bash" && !in_b); next} in_b' "$PAGE")
commands=$(sed -n 's/^    //p' <<<"$prompt")
prose=$(grep -v '^    ' <<<"$prompt")

while IFS= read -r line; do
  [ -n "$line" ] || continue
  if grep -qxF -- "$line" <<<"$page"; then ok; else bad "the prompt's command stands in no bash block of the page: $line"; fi
done <<<"$commands"

# the page's own steps: a command added or changed there has to reach the prompt
for head in '## Before you start' '## Install' '## Persist: commit it before you branch' '## A notes vault for this project (optional)'; do
  step=$(awk -v h="$head" '/^## /{on = ($0 == h)} on && /^```/{in_b = ($0 == "```bash" && !in_b); next} on && in_b && !/^#/' "$PAGE")
  [ -n "$step" ] || bad "no commands under '$head' (the heading moved?)"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    if grep -qxF -- "$line" <<<"$commands"; then ok; else bad "the page's command is missing in the prompt ($head): $line"; fi
  done <<<"$step"
done

if grep -qE 'himmel/scripts/|himmelctl' <<<"$prose"; then
  bad "the prompt has a himmel command inside a sentence, where this test cannot compare it: $(grep -m1 -E 'himmel/scripts/|himmelctl' <<<"$prose")"
else
  ok
fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
