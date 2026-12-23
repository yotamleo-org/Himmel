#!/usr/bin/env bash
# shellcheck disable=SC2016  # the backticks in the patterns below are literal characters
# Promise: the add-model skill is in the skill index /skill-find searches, and every repo file it sends a worker to still exists.
# Layer: contract test over the skill text and the real index builder | Nearest test: test-minerva-brainstorming-anchors.sh checks one skill's anchors, not this one's paths | Seen failing: at 3784aeef90 there is no skill | Deterministic: repo files plus an index built into the himmel tmp root, no network, no fixed wait
# selector: tree-scan
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd -P)"
root="$(cd "$here/../../../.." && pwd -P)"
skill="$here/../skills/add-model/SKILL.md"
[ -f "$skill" ] || { echo "FAIL - $skill not found"; exit 1; }
# shellcheck source=../../../../scripts/lib/himmel-tmp.sh
. "$root/scripts/lib/himmel-tmp.sh" || { echo "FAIL - himmel-tmp.sh"; exit 1; }
tmp="$(himmel_tmp_mkdir add-model-skill)" || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0

if (cd "$root" && HOME="$tmp" bash scripts/skill-index/build-skill-index.sh --out "$tmp/index" >/dev/null 2>&1) \
  && grep -q '^name: himmel-ops:add-model$' "$tmp/index/"*add-model.md 2>/dev/null; then
  echo "ok - the skill index lists himmel-ops:add-model"
else
  echo "FAIL - the skill index does not list himmel-ops:add-model"; fails=$((fails + 1))
fi

paths="$(grep -oE '(scripts|docs)/[A-Za-z0-9_./-]+[A-Za-z0-9_/]' "$skill" | sort -u)"
[ -n "$paths" ] || { echo "FAIL - the skill names no repo path"; exit 1; }
missing=""
while IFS= read -r p; do
  [ -e "$root/$p" ] || missing="$missing $p"
done <<< "$paths"
if [ -z "$missing" ]; then echo "ok - every repo path the skill names exists"
else echo "FAIL - the skill names missing paths:$missing"; fails=$((fails + 1)); fi

[ "$fails" -eq 0 ]
