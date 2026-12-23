#!/usr/bin/env bash
# scripts/lanes/test-oneshot-cadence-router.sh - a scheduled one-shot cadence
# script asks scripts/lanes/route.mjs for its model, fails closed without one, and pins none.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${ONESHOT_SCAN_ROOT:-$(cd "$HERE/../.." && pwd)}"
PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "ok - $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }

SCRIPTS=(
  scripts/cr/dependabot-go.sh
  scripts/cleanup/steering-cull-cadence.sh
  scripts/handover/compound-distill.sh
  scripts/luna/pipeline-cadence.sh
  scripts/luna/clip-relevance-cadence.sh
  scripts/graphify/refresh-graph-map.sh
)

PIN='(--model[[:space:]=]+["'"'"']?(claude-|sonnet|haiku|opus|fable))|(MODEL=["'"'"']?(claude-|sonnet|haiku|opus|fable))|(\$\{[^}:-]*:?-(claude-(sonnet|haiku|opus|fable|[0-9])|sonnet|haiku|opus|fable))'

pinned_lines() { grep -nE -- "$PIN" "$1" | grep -vE '^[0-9]+:[[:space:]]*#'; }

TMPD="$(mktemp -d "${TMPDIR:-${HOME:?}}/oneshot-router.XXXXXX")" || { echo "FAIL - mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMPD"' EXIT

printf '%s\n' 'claude -p x --model sonnet --output-format json' > "$TMPD/a.sh"
printf '%s\n' 'MODEL="claude-sonnet-5-5"' > "$TMPD/b.sh"
printf '%s\n' "x --model \"\${model:-sonnet}\"" > "$TMPD/c.sh"
printf '%s\n' "x --model \"\${model:-claude-sonnet-5-5}\"" > "$TMPD/e.sh"
printf '%s\n' '# claude --model sonnet is only prose here' "x --model \"\$ROUTED\"" > "$TMPD/d.sh"
flagged() { if [ -n "$(pinned_lines "$2")" ]; then pass "$1"; else fail "$1"; fi; }
unflagged() { if [ -z "$(pinned_lines "$2")" ]; then pass "$1"; else fail "$1"; fi; }
flagged "control: a --model alias is flagged" "$TMPD/a.sh"
flagged "control: a MODEL= pin is flagged" "$TMPD/b.sh"
flagged "control: a :-alias fallback is flagged" "$TMPD/c.sh"
flagged "control: a :-full-model-id fallback is flagged" "$TMPD/e.sh"
printf '%s\n' "x --model \"\${1:-sonnet}\"" > "$TMPD/f.sh"
printf '%s\n' "x --model \"\${model:-claude-3-5-sonnet-20241022}\"" > "$TMPD/g.sh"
flagged "control: a positional-parameter fallback is flagged" "$TMPD/f.sh"
flagged "control: a dated full-model-id fallback is flagged" "$TMPD/g.sh"
unflagged "control: a comment and a variable are not flagged" "$TMPD/d.sh"

for rel in "${SCRIPTS[@]}"; do
  f="$ROOT/$rel"
  if [ ! -f "$f" ]; then fail "$rel exists"; continue; fi
  if grep -qF 'lanes/route.mjs' "$f"; then pass "$rel asks route.mjs"; else fail "$rel asks route.mjs"; fi
  if grep -qF 'route.mjs gave no model' "$f"; then pass "$rel fails closed when route.mjs gives no model"; else fail "$rel fails closed when route.mjs gives no model"; fi
  hits="$(pinned_lines "$f")"
  if [ -z "$hits" ]; then pass "$rel pins no model"; else fail "$rel pins a model: $hits"; fi
done

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
