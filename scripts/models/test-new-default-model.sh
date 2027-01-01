#!/usr/bin/env bash
# selector: tree-scan
# Promise: a newer model that is put into the model list, its lane and the price table is what every short name, the router and the scripts take, with no other edit; the model it replaces can still be named.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
fail=0
pass=0
ok() { pass=$((pass + 1)); }
bad() { printf 'FAIL %s\n' "$1"; fail=$((fail + 1)); }
is() { if [ "$2" = "$3" ]; then ok; else bad "$1: got [$2], want [$3]"; fi; }
has() { case "$2" in *"$3"*) ok ;; *) bad "$1: [$3] not in: $2" ;; esac; }

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh" || exit 1
tmp="$(himmel_tmp_mkdir new-default-model-test)" || exit 1
trap 'rm -rf "$tmp"' EXIT
T="$tmp/tree"
mkdir -p "$T" "$tmp/home" "$tmp/config" || exit 1
(cd "$ROOT" && git ls-files -z -- scripts docs/internals .claude/agents marketplace/plugins/himmel-ops ':!scripts/evidence' ':!scripts/eval' |
  tar --null -T - -cf -) | tar -C "$T" -xf - || { bad "the tree was not copied"; exit 1; }

export HOME="$tmp/home" HIMMEL_CONFIG_DIR="$tmp/config" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$tmp/home/no-policy.json"
export HIMMEL_PROVIDER_HEALTH="$tmp/health" CLAUDE_USAGE_CACHE="$tmp/claude-usage" CODEX_USAGE_CACHE="$tmp/codex-usage" HIMMEL_ROUTE_LEDGER="$tmp/routes"
unset SUPPORTED_MODELS_FILE SUPPORTED_MODEL_OK HIMMEL_LUNA_CONFIG_PATH ANTHROPIC_API_KEY CRYSTALLIZE_MODEL
unset OPENROUTER_MODEL OPENROUTER_HAIKU OPENROUTER_SONNET OPENROUTER_OPUS

cat > "$tmp/picks.mjs" <<'JS'
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
const lanesDir = join(process.argv[2], 'scripts', 'lanes');
const { decide, loadTable, resolveModel, withSites } = await import(pathToFileURL(join(lanesDir, 'route.mjs')));
const table = loadTable();
const registry = JSON.parse(readFileSync(join(lanesDir, 'lanes.json'), 'utf8'));
const snapshot = { trust: 'no', class: 'himmel-code', session_trust: 'no', openings: {}, lanes: null };
for (const kind of [...new Set(withSites(table).rows.flatMap((row) => row.kinds))].sort()) {
  const answer = decide(table, snapshot, { kind }, registry);
  console.log(`kind ${kind}: ${answer.model ?? answer.refusal ?? '-'}`);
}
for (const { id: lane } of registry.lanes) {
  for (const modelClass of table.classes) {
    for (const chain of Object.keys(table.chains)) {
      for (const effort of ['low', 'medium', 'high']) {
        const pick = resolveModel(registry, { lane, modelClass, chain, effort });
        if (pick.model) console.log(`lane ${lane} ${modelClass} ${chain} ${effort}: ${pick.model}`);
      }
    }
  }
}
JS
picks() { node "$tmp/picks.mjs" "$T"; }
list() { bash "$T/scripts/lib/supported-models.sh" "$@"; }

NAMES="haiku sonnet opus fable"
olds=() news=()
for name in $NAMES; do
  olds+=("$(list resolve --model "$name")")
  news+=("claude-$name-9-9")
done
olds+=("$(list list --current --family gpt | grep -- '-astra$')")
news+=(gpt-9.9-astra)
NEW_OPUS=claude-opus-9-9
NEW_HAIKU=claude-haiku-9-9
before="$(picks)" || bad "the router gave no picks before the change"
for old in "${olds[@]}"; do has "picks before the change" "$before" ": $old"; done

LIST="$T/scripts/models/supported-models.json"
LANES="$T/scripts/lanes/lanes.json"
PRICES="$T/scripts/lanes/lib/model-prices.tsv"
add_model() {
  if ! jq --arg old "$1" --arg new "$2" --arg slug "$3" '
    (.models[] | select(.id == $old)) as $row
    | (.models[] | select(.id == $old) | .status) = "selectable"
    | .models += [$row + {id: $new, version: "9.9", status: "current"}
        + (if $row.provider_slugs then {provider_slugs: {openrouter: $slug}} else {} end)]
    | .family_defaults |= map_values(if . == $old then $new else . end)' "$LIST" > "$tmp/list.json" ||
    ! jq --arg old "$1" --arg new "$2" '
    .lanes |= map(if .models then .models += [.models[] | select(.id == $old) | .id = $new] else . end)' "$LANES" > "$tmp/lanes.json" ||
    ! cp "$tmp/list.json" "$LIST" || ! cp "$tmp/lanes.json" "$LANES"; then
    bad "$2 was not added"
    exit 1
  fi
}
price() { printf '%s\t1\t2\t0.1\t1.25\t2\n' "$1" >> "$PRICES"; }

cp "$LANES" "$tmp/old-lanes.json"
for i in "${!olds[@]}"; do
  case "${news[i]}" in claude-*) slug="anthropic/${news[i]%-9-9}-9.9" ;; *) slug="openai/${news[i]}" ;; esac
  add_model "${olds[i]}" "${news[i]}" "$slug"
done

CHECK="$ROOT/scripts/models/test-supported-models.sh"
if out="$(bash "$CHECK" "$T" 2>&1)"; then bad "a new default without a price passes"; fi
for new in "${news[@]}"; do
  has "a new default without a price" "$out" "$new is unpriced"
  price "$new"
done
if out="$(bash "$CHECK" "$T" 2>&1)"; then ok; else bad "the list with the new models is refused: $out"; fi

cp "$LANES" "$tmp/new-lanes.json"
cp "$tmp/old-lanes.json" "$LANES"
if out="$(node "$T/scripts/lanes/route.mjs" table --lint 2>&1)"; then bad "a new default on no lane passes"; fi
for new in "${news[@]}"; do has "a new default on no lane" "$out" "$new"; done
for lane in "" native; do
  has "the router does not fall back to the older model ($lane)" "$(node "$T/scripts/lanes/route.mjs" ask --kind telegram-run --no-lanes ${lane:+--lane "$lane"} 2>&1)" "but has no row on that lane"
done
cp "$tmp/new-lanes.json" "$LANES"
if out="$(node "$T/scripts/lanes/route.mjs" table --lint 2>&1)"; then ok; else bad "the routing lint refuses the new models: $out"; fi

for name in $NAMES; do is "the short name $name" "$(list resolve --model "$name")" "claude-$name-9-9"; done
is "the OpenRouter name of opus" "$(list resolve --model opus --provider openrouter)" anthropic/claude-opus-9.9
for old in "${olds[@]}"; do is "the older model can still be named" "$(list resolve --model "$old")" "$old"; done

swaps=()
for i in "${!olds[@]}"; do swaps+=(-e "s/: ${olds[i]}\$/: ${news[i]}/"); done
printf '%s\n' "$before" | sed "${swaps[@]}" > "$tmp/want"
picks > "$tmp/after" || bad "the router gave no picks after the change"
if out="$(diff "$tmp/want" "$tmp/after")"; then ok; else bad "the router does not take the new models everywhere it took the old ones: $out"; fi

printf '%s\n' '{"providers": {"openrouter": {"region": "US", "note": "test"}}, "default": "deny",
  "rules": [{"corpus": "*", "provider": "openrouter", "purpose": "*", "verdict": "allow", "why": "test"}]}' > "$tmp/matrix.json"
mkdir -p "$tmp/bin"
cat > "$tmp/bin/curl" <<'SH'
#!/usr/bin/env bash
printf '{"data":{"total_credits":21,"total_usage":1,"limit":null,"limit_remaining":null}}'
SH
chmod +x "$tmp/bin/curl"
out="$(cd "$tmp" && PATH="$tmp/bin:$PATH" CLAUDE_OPENROUTER_EGRESS_MATRIX="$tmp/matrix.json" OPENROUTER_API_BASE=http://127.0.0.1:9 \
  OPENROUTER_API_KEY=not-a-key OPENROUTER_NO_SEED=1 bash "$T/scripts/claude-openrouter" --print-env 2>&1)" || bad "the OpenRouter start ended red"
has "the OpenRouter start" "$out" "ANTHROPIC_MODEL=anthropic/claude-opus-9.9"
has "the OpenRouter start" "$out" "ANTHROPIC_DEFAULT_HAIKU_MODEL=anthropic/claude-haiku-9.9"
has "the OpenRouter start" "$out" "ANTHROPIC_DEFAULT_SONNET_MODEL=anthropic/claude-sonnet-9.9"

cat > "$tmp/claude" <<'SH'
#!/usr/bin/env bash
prev=''
for a in "$@"; do
  [ "$prev" != --model ] || printf '%s\n' "$a" > "$MODEL_SEEN"
  prev="$a"
done
exit 1
SH
chmod +x "$tmp/claude"
cat > "$tmp/note.md" <<'MD'
---
type: session
session_id: made-up
crystallized: false
crystallized_at:
---

## Summary

_Transcript unavailable; auto-summary not generated._ (speculation)

## Decisions

_None._
MD
printf '{}\n' > "$tmp/t.jsonl"
out="$(HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A CRYSTALLIZE_BACKEND=claude-api CRYSTALLIZE_CLAUDE_BIN="$tmp/claude" \
  CRYSTALLIZE_PID_DIR="$tmp/pids" MODEL_SEEN="$tmp/seen" bash "$T/scripts/luna/crystallize-note.sh" "$tmp/note.md" "$tmp/t.jsonl" 2>&1)"
if [ -f "$tmp/seen" ]; then is "the note summary" "$(cat "$tmp/seen")" "$NEW_OPUS"; else bad "the note summary started no model: $out"; fi

probe() {
  HIMMEL_API_KIND=probe HIMMEL_PROBE_RUN=1 HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A HIMMEL_API_CLAUDE_BIN="$tmp/claude" \
    bash "$T/scripts/api-lane/claude-api.sh" -p x --model "$1" --permission-mode default --output-format json --max-budget-usd 0.5 2>&1
}
has "the probe takes the new Haiku" "$(probe "$NEW_HAIKU")" "a probe budget is at most 0.020"
has "the probe takes no other model" "$(probe "$NEW_OPUS")" "a probe runs haiku only"
cp "$LIST" "$tmp/good-list.json"
WRONG_HAIKU=claude-opus-9-8
sed "s/$NEW_HAIKU/$WRONG_HAIKU/g" "$tmp/good-list.json" > "$LIST"
is "the list calls an Opus its haiku" "$(list resolve --model haiku)" "$WRONG_HAIKU"
has "the probe takes no Opus that the list calls haiku" "$(probe "$WRONG_HAIKU")" "a probe runs haiku only"
cp "$tmp/good-list.json" "$LIST"

cat > "$tmp/notes.py" <<'PY'
import importlib.util
import sys
spec = importlib.util.spec_from_file_location("enrich", sys.argv[1])
enrich = importlib.util.module_from_spec(spec)
spec.loader.exec_module(enrich)
print(enrich.current_model(enrich.PROVIDERS["claude"]["model"]))
PY
is "the chat notes" "$(python3 "$tmp/notes.py" "$T/scripts/luna/enrich-chat-notes.py")" "$NEW_HAIKU"

# The credit check makes a paid call, so its two helpers are stand-ins in the copied tree.
cp "$tmp/claude" "$T/scripts/api-lane/claude-api.sh"
printf 'process.exit(0);\n' > "$T/scripts/api-lane/grant-snapshot.mjs"
printf 'ANTHROPIC_API_KEY=not-a-key\n' > "$tmp/key"
rm -f "$tmp/seen"
MODEL_SEEN="$tmp/seen" bash "$T/scripts/api-lane/measure-credit.sh" A key-a "$tmp/key" 1 "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$tmp/credit" 2>&1
if [ -f "$tmp/seen" ]; then is "the credit check" "$(cat "$tmp/seen")" "$NEW_HAIKU"; else bad "the credit check started no model: $(cat "$tmp/credit")"; fi

rm -f "$tmp/seen"
sed "s/$NEW_HAIKU/$WRONG_HAIKU/g" "$tmp/good-list.json" > "$LIST"
has "the credit check takes no Opus that the list calls haiku" "$(MODEL_SEEN="$tmp/seen" bash "$T/scripts/api-lane/measure-credit.sh" A key-a "$tmp/key" 1 "$(date -u +%Y-%m-%dT%H:%M:%SZ)" 2>&1)" "which is no Haiku"
if [ -f "$tmp/seen" ]; then bad "the credit check started $(cat "$tmp/seen")"; else ok; fi

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
