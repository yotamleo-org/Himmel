#!/usr/bin/env bash
# Unit and contract suite for scripts/lib/supported-models.cjs and scripts/lib/supported-models.sh.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
SH_READER="$HERE/supported-models.sh"
CJS_READER="$HERE/supported-models.cjs"
LIST="$ROOT/scripts/models/supported-models.json"

unset SUPPORTED_MODEL_OK SUPPORTED_MODELS_FILE

# shellcheck source=scripts/lib/resolve-node.sh
. "$HERE/resolve-node.sh" || { echo "FAIL resolve-node.sh"; exit 1; }
NODE_BIN="$(resolve_node)" || { echo "FAIL no node"; exit 1; }
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$HERE/himmel-tmp.sh" || { echo "FAIL himmel-tmp.sh"; exit 1; }
tmp="$(himmel_tmp_mkdir supported-models-lib-test)" || exit 1
trap 'rm -rf "$tmp"' EXIT

fails=0
passes=0
ok() { echo "ok - $1"; passes=$((passes + 1)); }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }

run_sh() {
  out="$(bash "$SH_READER" "$@" 2>&1)"
  rc=$?
}
run_cjs() {
  out="$("$NODE_BIN" "$CJS_READER" "$@" 2>&1)"
  rc=$?
}
expect_rc() {
  if [ "$rc" = "$2" ]; then ok "$1 (exit $2)"; else bad "$1: exit $rc, want $2 [$out]"; fi
}
expect_eq() {
  if [ "$out" = "$2" ]; then ok "$1"; else bad "$1: got [$out], want [$2]"; fi
}
expect_silent() {
  if [ -z "$out" ]; then ok "$1 (silent)"; else bad "$1: expected silent, got [$out]"; fi
}
expect_contains() {
  case "$out" in *"$2"*) ok "$1" ;; *) bad "$1: [$2] not in [$out]" ;; esac
}

echo "== subcommand: path =="
run_sh path
expect_rc "path exits 0" 0
expect_eq "path prints repo-relative list path" "scripts/models/supported-models.json"

echo "== R5 control loop: every listed id exits 0 silent on cjs and sh =="
r5_rows="$(jq -r '.models[] | [.id, ((.lanes // [""])[0])] | @tsv' "$LIST")" || { bad "R5 jq failed reading $LIST"; r5_rows=""; }
r5_count=0
if [ -z "$r5_rows" ]; then
  bad "R5 returned no model rows from $LIST"
else
  while IFS=$'\t' read -r id lane; do
    [ -n "$id" ] || continue
    r5_count=$((r5_count + 1))
    if [ -n "$lane" ]; then
      run_cjs check --model "$id" --lane "$lane"
      expect_rc "R5 cjs $id (--lane $lane)" 0
      expect_silent "R5 cjs $id (--lane $lane)"
      run_sh check --model "$id" --lane "$lane"
      expect_rc "R5 sh $id (--lane $lane)" 0
      expect_silent "R5 sh $id (--lane $lane)"
    else
      run_cjs check --model "$id"
      expect_rc "R5 cjs $id" 0
      expect_silent "R5 cjs $id"
      run_sh check --model "$id"
      expect_rc "R5 sh $id" 0
      expect_silent "R5 sh $id"
    fi
  done <<< "$r5_rows"
fi
if [ "$r5_count" -gt 0 ]; then ok "R5 checked $r5_count listed models"; else bad "R5 checked 0 models"; fi

echo "== empty / unnamed model =="
run_sh check --model ""
expect_rc "empty model exits 0" 0
expect_silent "empty model silent"
run_sh check --model "   "
expect_rc "whitespace-only model exits 0" 0
expect_silent "whitespace-only model silent"

echo "== normalization, aliases, and provider slugs =="
for m in opus sonnet haiku fable OPUS "opus[1m]" "claude-opus-5-6[1m]" "CLAUDE-SONNET-5-5" "CLAUDE-SONNET-5-6" "anthropic/claude-sonnet-5.6" "anthropic/claude-opus-5.6" "anthropic/claude-haiku-5.5"; do
  run_sh check --model "$m"
  expect_rc "normalized $m passes" 0
  expect_silent "normalized $m silent"
done
run_sh resolve --model "anthropic/claude-sonnet-5.5"
expect_rc "resolve openrouter slug exits 0" 0
expect_eq "resolve openrouter slug returns canonical id" "claude-sonnet-5-5"
run_sh resolve --model "anthropic/claude-sonnet-5.6"
expect_rc "resolve Sonnet 5.6 openrouter slug exits 0" 0
expect_eq "resolve Sonnet 5.6 openrouter slug returns canonical id" "claude-sonnet-5-6"
run_sh resolve --model "opus[1m]"
expect_rc "resolve alias[1m] exits 0" 0
expect_eq "resolve alias[1m] returns canonical id" "claude-opus-5-6"

echo "== lane restriction (I6 / R7 unit) =="
for pair in claude-fable-5-1=claude-fable-5-2 anthropic/claude-fable-5.1=claude-fable-5-2 \
  claude-opus-5-5=claude-opus-5-6 anthropic/claude-opus-5.5=claude-opus-5-6; do
  m="${pair%%=*}"; latest="${pair#*=}"
  run_sh check --model "$m" --lane openrouter
  expect_rc "$m on openrouter passes" 0
  expect_silent "$m on openrouter silent"

  run_sh check --model "$m" --lane native
  expect_rc "$m on native warns" 0
  expect_contains "$m on native names nearest $latest" "Nearest supported model: $latest."
  expect_contains "$m on native says warning" "supported-models: warning:"

  run_sh check --model "$m"
  expect_rc "$m with no lane warns" 0
  expect_contains "$m with no lane names $latest" "Nearest supported model: $latest."
done
run_sh check --model claude-opus-5-5 --lane antigravity-t3
expect_rc "claude-opus-5-5 on antigravity-t3 passes" 0
expect_silent "claude-opus-5-5 on antigravity-t3 silent"

echo "== nearest supported model (Steps A, B, C, D) =="
for pair in \
  "claude-opus-5=claude-opus-5-6" \
  "claude-opus-4-8=claude-opus-5-6" \
  "claude-opus-4-7-20260101=claude-opus-5-6" \
  "claude-sonnet-4-6=claude-sonnet-5-6" \
  "claude-haiku-4-5=claude-haiku-5-5" \
  "gpt-5.6-sol=gpt-6.2-sol" \
  "gpt-5.6-terra=gpt-6.1-terra" \
  "gpt-5.6-luna=gpt-6-luna" \
  "gemini-2.5-flash-lite=gemini-3.8-flash" \
  "gemini-2.5-pro=gemini-4-neon" \
  "gpt-4o=gpt-6.3-astra" \
  "gpt-5.5=gpt-6.3-astra" \
  "deepseek-v4=deepseek-flash"; do
  given="${pair%%=*}"
  want="${pair#*=}"
  run_sh check --model "$given"
  expect_rc "unlisted $given warns, exit 0 (G12)" 0
  expect_eq "Case A exact wording for $given" \
    "supported-models: warning: $given is not a supported model. Nearest supported model: $want."
  run_sh nearest --model "$given"
  expect_rc "nearest $given exits 0" 0
  expect_eq "nearest $given returns $want" "$want"
done

cat > "$tmp/stepb.json" <<'JSON'
{
  "version": 1,
  "updated": "2026-12-01",
  "family_defaults": { "gpt": "gpt-6.2-astra" },
  "models": [
    { "id": "gpt-6.2-astra", "family": "gpt", "line": "gpt:astra", "version": "6.2", "status": "current" },
    { "id": "gpt-5.9-sol",   "family": "gpt", "line": "gpt:sol",   "version": "5.9", "status": "selectable" },
    { "id": "gpt-6.1-sol",   "family": "gpt", "line": "gpt:sol",   "version": "6.1", "status": "selectable" }
  ]
}
JSON
out="$(SUPPORTED_MODELS_FILE="$tmp/stepb.json" bash "$SH_READER" nearest --model gpt-5.8-sol 2>&1)"; rc=$?
expect_rc "Step B closest lower exits 0" 0
expect_eq "Step B closest to 5.8 is 5.9" "gpt-5.9-sol"
out="$(SUPPORTED_MODELS_FILE="$tmp/stepb.json" bash "$SH_READER" nearest --model gpt-6.2-sol 2>&1)"; rc=$?
expect_rc "Step B closest higher exits 0" 0
expect_eq "Step B closest to 6.2 is 6.1" "gpt-6.1-sol"
cat > "$tmp/stepb-tie.json" <<'JSON'
{
  "version": 1,
  "updated": "2026-12-01",
  "family_defaults": { "gpt": "gpt-6.2-astra" },
  "models": [
    { "id": "gpt-6.2-astra", "family": "gpt", "line": "gpt:astra", "version": "6.2", "status": "current" },
    { "id": "gpt-5.4-sol",   "family": "gpt", "line": "gpt:sol",   "version": "5.4", "status": "selectable" },
    { "id": "gpt-5.8-sol",   "family": "gpt", "line": "gpt:sol",   "version": "5.8", "status": "selectable" }
  ]
}
JSON
out="$(SUPPORTED_MODELS_FILE="$tmp/stepb-tie.json" bash "$SH_READER" nearest --model gpt-5.6-sol 2>&1)"; rc=$?
expect_rc "Step B tie-breaker exits 0" 0
expect_eq "Step B tie-breaker prefers higher version" "gpt-5.8-sol"

cat > "$tmp/stepb-5digit.json" <<'JSON'
{
  "version": 1,
  "updated": "2026-12-01",
  "family_defaults": { "gpt": "gpt-6.2-astra" },
  "models": [
    { "id": "gpt-6.2-astra",    "family": "gpt", "line": "gpt:astra", "version": "6.2",     "status": "current" },
    { "id": "gpt-5.10001-sol",  "family": "gpt", "line": "gpt:sol",   "version": "5.10001", "status": "selectable" },
    { "id": "gpt-6.1-sol",      "family": "gpt", "line": "gpt:sol",   "version": "6.1",     "status": "selectable" }
  ]
}
JSON
out="$(SUPPORTED_MODELS_FILE="$tmp/stepb-5digit.json" bash "$SH_READER" nearest --model gpt-5.10000-sol 2>&1)"; rc=$?
expect_rc "Step B 5-digit minor exits 0" 0
expect_eq "Step B 5-digit minor prefers 5.10001 over 6.1" "gpt-5.10001-sol"

cat > "$tmp/proto-id.json" <<'JSON'
{
  "version": 1,
  "updated": "2026-12-01",
  "family_defaults": { "constructor": "constructor" },
  "models": [
    { "id": "constructor", "family": "constructor", "line": "constructor:base", "version": null, "status": "current", "priced": false }
  ]
}
JSON
out="$(SUPPORTED_MODELS_FILE="$tmp/proto-id.json" bash "$SH_READER" resolve --model constructor 2>&1)"; rc=$?
expect_rc "canonical constructor id resolves cleanly" 0
expect_eq "canonical constructor id not shadowed by Object.prototype" "constructor"

echo "== Case B: unknown family =="
run_sh check --model mistral-9
expect_rc "Case B unknown family warns, exit 0" 0
expect_contains "Case B names family mistral" "(no supported model in family mistral)"
expect_contains "Case B lists current models" "Supported current models:"
expect_contains "Case B points at list" "Add it to scripts/models/supported-models.json"
run_cjs check --model gemini-9-zircon
expect_rc "G12: an unknown gemini id exits 0" 0
expect_contains "G12: with a warning" "supported-models: warning: gemini-9-zircon"

run_sh check --model 12345
expect_rc "Case B numeric-only warns, exit 0" 0
expect_contains "Case B numeric-only uses unknown" "(no supported model in family unknown)"

echo "== Case C: missing, malformed, empty list fail closed (exit 2) =="
out="$(SUPPORTED_MODELS_FILE="$tmp/missing.json" bash "$SH_READER" check --model claude-opus-5-5 2>&1)"; rc=$?
expect_rc "missing list exits 2" 2
expect_eq "missing list exact Case C" \
  "supported-models: refused: cannot verify claude-opus-5-5: $tmp/missing.json cannot be read. Fix the list, or start the launching shell with SUPPORTED_MODEL_OK=1 to run it anyway."

printf '{bad json\n' > "$tmp/bad.json"
out="$(SUPPORTED_MODELS_FILE="$tmp/bad.json" bash "$SH_READER" check --model claude-opus-5-5 2>&1)"; rc=$?
expect_rc "malformed list exits 2" 2
expect_contains "malformed list reason" "$tmp/bad.json is malformed. Fix the list"

printf '{"version":1,"updated":"2026-12-01","family_defaults":{},"models":[]}\n' > "$tmp/empty.json"
out="$(SUPPORTED_MODELS_FILE="$tmp/empty.json" bash "$SH_READER" check --model claude-opus-5-5 2>&1)"; rc=$?
expect_rc "empty list exits 2" 2
expect_contains "empty list reason" "$tmp/empty.json lists no models. Fix the list"

echo "== I3: reader NEVER reads SUPPORTED_MODEL_OK =="
out="$(SUPPORTED_MODEL_OK=1 bash "$SH_READER" check --model gpt-5.6-sol 2>&1)"; rc=$?
expect_rc "reader ignores SUPPORTED_MODEL_OK=1" 0
expect_contains "reader still emits its warning" "supported-models: warning: gpt-5.6-sol"

echo "== list filters =="
run_sh list --current --family gpt
expect_rc "list --current --family gpt exits 0" 0
expect_eq "list --current --family gpt prints 4 current gpt ids" "$(printf 'gpt-6.2-sol\ngpt-6.3-astra\ngpt-6.1-terra\ngpt-6-luna')"

run_sh list --lane native
expect_rc "list --lane native exits 0" 0
case "$out" in *claude-fable-5-1*) bad "list --lane native included openrouter-only fable-5-1" ;; *) ok "list --lane native excludes openrouter-only fable-5-1" ;; esac

run_sh list --lane openrouter
expect_rc "list --lane openrouter exits 0" 0
expect_contains "list --lane openrouter includes claude-fable-5-1" "claude-fable-5-1"

echo "== R6: deleted reader caller-first off-switch =="
cat > "$tmp/caller.sh" <<'SH'
#!/usr/bin/env bash
set -uo pipefail
_sm_reader="$1"
_sm_model="$2"
# supported-models-gate:
if [ "${SUPPORTED_MODEL_OK:-}" = 1 ]; then
  printf 'supported-models: off (SUPPORTED_MODEL_OK=1): %s bypassed (caller-first override)\n' "$_sm_model" >&2
elif [ ! -r "$_sm_reader" ]; then
  printf 'supported-models: refused: cannot verify %s: %s cannot be read. Fix the list, or start the launching shell with SUPPORTED_MODEL_OK=1 to run it anyway.\n' "$_sm_model" "$_sm_reader" >&2
  exit 2
elif ! _sm_err="$(bash "$_sm_reader" check --model "$_sm_model" 2>&1)"; then
  printf '%s\n' "$_sm_err" >&2
  exit 2
fi
exit 0
SH
chmod +x "$tmp/caller.sh"

out="$(bash "$tmp/caller.sh" "$tmp/deleted-reader.sh" "claude-opus-5-5" 2>&1)"; rc=$?
expect_rc "R6 missing reader without override refuses exit 2" 2
expect_contains "R6 missing reader Case C text" "cannot verify claude-opus-5-5: $tmp/deleted-reader.sh cannot be read"

out="$(SUPPORTED_MODEL_OK=1 bash "$tmp/caller.sh" "$tmp/deleted-reader.sh" "claude-opus-5-5" 2>&1)"; rc=$?
expect_rc "R6 missing reader with SUPPORTED_MODEL_OK=1 exits 0" 0
expect_contains "R6 missing reader prints Case D stderr notice" "supported-models: off (SUPPORTED_MODEL_OK=1): claude-opus-5-5 bypassed"

echo "== ladder keys =="
want_ids="$(jq -r '.models[] | select(.status == "current") | .id' "$LIST")"
run_cjs list --current
expect_rc "list --current on the extended file exits 0" 0
expect_eq "list --current on the extended file answers every current id" "$want_ids"
if jq -e 'has("bands") and has("lines") and has("family_patterns")' "$LIST" >/dev/null; then ok "shipped list carries bands, lines and family_patterns"; else bad "shipped list lacks a ladder key"; fi

variant() {
  jq "$2" "$LIST" > "$tmp/$1.json" || bad "variant $1: jq failed"
  out="$(SUPPORTED_MODELS_FILE="$tmp/$1.json" bash "$SH_READER" list --current 2>&1)"; rc=$?
}
variant v2 '.version = 2'
expect_rc "version 2 stays refused" 2
expect_contains "version 2 answers malformed" "is malformed"
variant model-rank '(.models[] | select(.id == "gpt-6.1-sol") | .rank) = 58'
expect_rc "a model rank override of 58 is accepted" 0
for bad_shape in \
  'band-from=.bands[3].from = 140' \
  'band-order=.bands[2].from = 25' \
  'band-dup=.bands[1].name = "leaf"' \
  'band-effort=.bands[0].efforts = ["huge"]' \
  'band-empty-efforts=.bands[0].efforts = []' \
  'band-key=.bands[0].x = 1' \
  'line-rank-string=.lines["claude:opus"].rank = "high"' \
  'line-rank-range=.lines["claude:opus"].rank = 101' \
  'line-key=.lines["opus"] = {rank: 1}' \
  'line-extra=.lines["claude:opus"].x = 1' \
  're-bad=.family_patterns[0].re = "("' \
  'model-rank-string=.models[0].rank = "high"'; do
  variant "${bad_shape%%=*}" "${bad_shape#*=}"
  expect_rc "shape violation ${bad_shape%%=*} exits 2" 2
  expect_contains "shape violation ${bad_shape%%=*} is malformed" "is malformed"
done

echo "== summary: $passes passed, $fails failed =="
[ "$fails" -eq 0 ]
