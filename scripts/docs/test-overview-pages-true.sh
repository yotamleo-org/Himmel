#!/usr/bin/env bash
# Promise: the pages that explain the daily work name no check that nothing starts, and describe no step of the older review and approval flow as today's.
# selector: names docs/architecture.md docs/system-design.md docs/glossary.md scripts/testing/unwired-hooks-allowlist.txt docs/daily-loop.md docs/why-himmel.md docs/jarvis-subsystems.md docs/team.md docs/guide/second-model-review.md docs/guide/loops-and-graphs.html docs/guide/how-a-change-ships.html docs/configuration.md docs/handover/afk-mode.md
# Usage: bash scripts/docs/test-overview-pages-true.sh [<docs folder>]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DOCS="${1:-$ROOT/docs}"
ALLOW="$ROOT/scripts/testing/unwired-hooks-allowlist.txt"
# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
TMP="$(tmpdir)" || exit 1
trap 'rm -rf "$TMP"' EXIT

fail=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n       %s\n' "$1" "$2"; }

today() {
  awk '
    /^#+ / { old = ($0 ~ /^## (Identifier renames|Do not rename)$/ || $0 ~ /^### (Older review and approval words|Same harness word, different thing)$/) }
    !old && !/Older words|older word\]/ { print }' "$1"
}

idle() {
  local name
  grep 'taken out of the hook lists on purpose' "$ALLOW" | cut -d'|' -f1 | sed 's/\.[a-z]*$//' | while IFS= read -r name; do
    grep -qF "$name.sh" "$ROOT/scripts/adopt.sh" "$ROOT/scripts/lib/wire-pretooluse-hooks.sh" "$ROOT/scripts/machine-setup/macos.sh" || echo "$name"
  done
}

named() { today "$1" | grep -oE '[a-z][a-z0-9]*(-[a-z0-9]+)+' | sort -u | grep -Fxf "$TMP/idle"; }
OLD_FLOW='review-owed|CR marker|GO file|signed GO|nonce mint|READY report|attestation trailer|prepublish certificate|merge-on-green|clear-review-marker|(needs?|requires?) (a )?signed approval'
OLD_REVIEW='review-owed|ci:go|critic panel|paid panel|zero responders|review-gate marker|signed .?GO|signed approval|(three|3) full review rounds|attestation|CR_(PROFILE|CLAUDE_AGENTS|REQUIRE_CROSS_MODEL|FLOOR_FALLBACK)'
GATE_WORDS='[^ ]gh pr merge --squash[^ ]|/pr-check[^ ]? records (none|nothing)|every hard reviewer \(|has not passed at this commit|none \(the protection API|which critic tier [^ ]/pr-check[^ ] runs|next [^ ]/pr-check[^ ]|reviewers inside [^ ]/pr-check[^ ]|review-owed marker|codex is required: absent|>another model family, reads|critic panel is the steady-state|reader(\*\*)? (of another|\(other) model family( reads| \+|\))'
old_gate() { today "$1" | grep -nE "$GATE_WORDS" | cut -c1-120; }
old_review() { grep -nEi "$OLD_REVIEW" "$1" | cut -c1-120; }
old_flow() { today "$1" | grep -nEi "$OLD_FLOW" | cut -c1-120; }

idle > "$TMP/idle"
if [ "$(wc -l < "$TMP/idle")" -ge 20 ] && grep -qx guard-implementor-dispatch "$TMP/idle" && ! grep -qx block-edit-on-main "$TMP/idle"; then
  ok "the list of checks that nothing starts can be read"
else
  bad "the list of checks that nothing starts can be read" "$(wc -l < "$TMP/idle") names from $ALLOW"
fi

for page in architecture system-design glossary daily-loop why-himmel jarvis-subsystems guide/second-model-review team; do
  if [ ! -s "$DOCS/$page.md" ]; then bad "$page: page is there" "$DOCS/$page.md"; continue; fi
  found="$(named "$DOCS/$page.md" | tr '\n' ' ')"
  if [ -z "$found" ]; then ok "$page: no check is named that nothing starts"; else bad "$page: no check is named that nothing starts" "$found"; fi
  found="$(old_flow "$DOCS/$page.md")"
  if [ -z "$found" ]; then ok "$page: no step of the older approval flow"; else bad "$page: no step of the older approval flow" "$found"; fi
done

for page in daily-loop.md why-himmel.md jarvis-subsystems.md team.md guide/second-model-review.md guide/loops-and-graphs.html handover/afk-mode.md; do
  if [ ! -s "$DOCS/$page" ]; then bad "$page: page is there" "$DOCS/$page"; continue; fi
  found="$(old_review "$DOCS/$page")"
  if [ -z "$found" ]; then ok "$page: no word of the older review panel"; else bad "$page: no word of the older review panel" "$found"; fi
done

for page in daily-loop.md configuration.md glossary.md architecture.md system-design.md guide/second-model-review.md guide/loops-and-graphs.html guide/how-a-change-ships.html handover/afk-mode.md; do
  found="$(old_gate "$DOCS/$page" 2>&1)"
  if [ -z "$found" ]; then ok "$page: the merge and its review as they are today"; else bad "$page: the merge and its review as they are today" "$found"; fi
done

# shellcheck disable=SC2016
printf 'Before the merge, `guard-judge-writes.sh` looks.\nHimmel requires signed approval before merge.\n' > "$TMP/planted.md"
if [ "$(named "$TMP/planted.md")" = guard-judge-writes ] && [ -n "$(old_flow "$TMP/planted.md")" ]; then
  ok "control: a planted page with both faults is caught"
else
  bad "control: a planted page with both faults is caught" "named: $(named "$TMP/planted.md"); flow: $(old_flow "$TMP/planted.md")"
fi

printf 'A push writes a review-owed marker.\n' > "$TMP/panel.md"
if [ -n "$(old_review "$TMP/panel.md")" ]; then ok "control: a planted word of the older review panel is caught"; else bad "control: a planted word of the older review panel is caught" "nothing found"; fi

# shellcheck disable=SC2016
printf 'Claude runs `gh pr merge --squash` and /pr-check records none.\n' > "$TMP/gate.md"
if [ -n "$(old_gate "$TMP/gate.md")" ]; then ok "control: a planted old merge sentence is caught"; else bad "control: a planted old merge sentence is caught" "nothing found"; fi

echo
[ "$fail" -eq 0 ] && echo "all passed" || echo "$fail failed"
[ "$fail" -eq 0 ]
