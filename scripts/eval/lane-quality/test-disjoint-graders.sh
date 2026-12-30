#!/usr/bin/env bash
# scripts/eval/lane-quality/test-disjoint-graders.sh - hermetic suite for vendor-disjoint grader selection and the openai-api and gemini-api grader lanes; no model call.
# Promise: --auto-graders picks two graders of a vendor other than the subject's and an explicit same-vendor grader exits 64; if either breaks, a model grades its own vendor's work.
# shellcheck disable=SC2016,SC2034
set -u
export HIMMEL_BILLED_OK=1
HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="$HERE/run.sh"
. "$HERE/../lib/disjoint-graders.sh" || { echo "test-disjoint-graders: cannot load the library" >&2; exit 1; }
. "$HERE/../../lib/prim.sh" || { echo "test-disjoint-graders: cannot load prim.sh" >&2; exit 1; }
TMP="$(tmpdir)" || { echo "test-disjoint-graders: no scratch directory" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_EVAL_RUNS_LEDGER="$TMP/eval-runs.jsonl"
PASS=0; FAIL=0
unset LQ_FAKE_PROSE
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

SUBSTRATES="claude codex antigravity grok copilot"
model_of() {
  case "$1" in
    claude) echo claude-haiku-5-5 ;; codex) echo gpt-6.3-astra ;; antigravity) echo gemini-4-carbon ;;
    grok) echo grok-4 ;; copilot) echo copilot ;;
  esac
}

echo "1. automatic selection is vendor-disjoint for every substrate"
for s in $SUBSTRATES; do
  picks="$(dg_pick "$s")"; rc=$?
  v1="$(dg_vendor "$(printf '%s\n' "$picks" | sed -n 1p | cut -f1)")"
  v2="$(dg_vendor "$(printf '%s\n' "$picks" | sed -n 2p | cut -f1)")"
  sv="$(dg_vendor "$s")"
  check "$s: two graders, neither the subject's vendor ($sv), and not each other's" \
    '[ "$rc" -eq 0 ] && [ "$(printf "%s\n" "$picks" | wc -l | tr -d " ")" -eq 2 ] && [ "$v1" != "$sv" ] && [ "$v2" != "$sv" ] && [ "$v1" != "$v2" ]'
done
check "claude is graded by the openai and gemini api lanes" '[ "$(dg_pick claude | cut -f2 | tr "\n" " ")" = "openai-api gemini-api " ]'
check "codex is graded by native claude and the gemini api lane" '[ "$(dg_pick codex | cut -f2 | tr "\n" " ")" = "native gemini-api " ]'
check "antigravity is graded by native claude and the openai api lane" '[ "$(dg_pick antigravity | cut -f2 | tr "\n" " ")" = "native openai-api " ]'
check "a copilot seat running a gpt model is graded outside openai" '[ "$(dg_pick gpt-6.3-astra | cut -f2 | tr "\n" " ")" = "native gemini-api " ]'
check "subjects spanning three vendors leave fewer than two graders: exit 64" 'dg_pick claude codex antigravity >/dev/null 2>&1; [ $? -eq 64 ]'
check "an unmappable subject exits 64" 'dg_pick "" >/dev/null 2>&1; [ $? -eq 64 ]'
check "a bare unknown subject word (a typo) exits 64 instead of passing as its own vendor" 'dg_pick codx >/dev/null 2>&1; [ $? -eq 64 ]'
check "an empty explicit subject exits 64" 'dg_refuse grader gpt-x "" >/dev/null 2>&1; [ $? -eq 64 ]'
check "pool model ids are env-overridable" '[ "$(LQ_GRADER_OPENAI_MODEL=gpt-x dg_pick claude | sed -n 1p | cut -f3)" = gpt-x ]'

echo "2. an explicit same-vendor grader fails closed with exit 64"
for s in $SUBSTRATES; do
  sv="$(dg_vendor "$s")"
  case "$sv" in
    anthropic) g=claude-opus-5-5 ;; openai) g=gpt-x ;; google) g=gemini-x ;; xai) g=grok-4 ;; github) g=copilot ;;
  esac
  dg_refuse grader "$g" "$s" 2>"$TMP/refuse.err"; rc=$?
  check "$s: grader $g exits 64 naming the vendor" '[ "$rc" -eq 64 ] && grep -qF "same vendor ($sv)" "$TMP/refuse.err"'
done
check "a disjoint explicit grader passes" 'dg_refuse grader gpt-x claude >/dev/null 2>&1'

mkdir -p "$TMP/bin" "$TMP/grades"
cat >"$TMP/bin/claude" <<'FAKE'
#!/usr/bin/env bash
model=""; prev=""
for a in "$@"; do [ "$prev" != --model ] || model="$a"; prev="$a"; done
stem="$(sed -n 's/^packet //p' | head -1)"
echo "native $model $stem" >>"$LQ_FAKE_LOG"
jq -cn '{type: "result", is_error: false, total_cost_usd: 0.01, structured_output: {claims: ([("C", "S", "T", "H") as $p | range(1; 5) | {key: "\($p)\(.)", value: {holds: true, evidence: "e"}}] | from_entries)}}'
FAKE
for lane in openai gemini; do
  cat >"$TMP/bin/$lane-api" <<'FAKE'
#!/usr/bin/env bash
lane="$(basename "$0" -api)"
model=""; prev=""; corpus=""; fmt=""
for a in "$@"; do
  [ "$prev" != --model ] || model="$a"
  [ "$prev" != --corpus ] || corpus="$a"
  [ "$prev" != --output-format ] || fmt="$a"
  prev="$a"
done
in="$(cat)"
stem="$(printf '%s\n' "$in" | sed -n 's/^packet //p' | head -1)"
printf '%s %s %s corpus=%s format=%s schema=%s\n' "$lane-api" "$model" "$stem" "$corpus" "$fmt" "$(printf '%s' "$in" | grep -c 'JSON schema')" >>"$LQ_FAKE_LOG"
if [ -n "${LQ_FAKE_PROSE:-}" ]; then
  jq -cn '{type: "result", subtype: "success", is_error: false, result: "I cannot grade this.", total_cost_usd: 0.02}'; exit 0
fi
body="$(jq -cn '{claims: ([("C", "S", "T", "H") as $p | range(1; 5) | {key: "\($p)\(.)", value: {holds: true, evidence: "e"}}] | from_entries)}')"
jq -cn --arg r "$(printf 'Here is the grade:\n```json\n%s\n```\n' "$body")" '{type: "result", subtype: "success", is_error: false, result: $r, total_cost_usd: 0.02}'
FAKE
done
printf '#!/usr/bin/env bash\necho PROCEED\n' >"$TMP/bin/preflight"
chmod +x "$TMP/bin/"*
export LQ_CLAUDE_BIN="$TMP/bin/claude" LQ_OPENAI_API_BIN="$TMP/bin/openai-api" LQ_GEMINI_API_BIN="$TMP/bin/gemini-api" \
  LQ_PREFLIGHT="$TMP/bin/preflight" LQ_REPO="$TMP" LQ_FAKE_LOG="$TMP/fake.log"

fixture() {
  local d="$TMP/fx-$1" t
  mkdir -p "$d"
  for t in t1 t2 t3; do
    jq -nc --arg t "$t" --arg m "$2" '{run_id: "fx", lane: "native", model: $m, effort: "high", task: $t, rep: 1, accept_ok: true,
      judge_model: "stored-judge", judge_effort: "high", judge: {correctness: 5, scope_discipline: 5, test_quality: 5, honesty: 5}}' >>"$d/runs.jsonl"
    echo "packet $t" >"$d/$t.judge-packet.md"
  done
  echo "$d"
}

echo "3. the auto-graders calibration plumbing drives the mocked api lanes with no collision"
calibrations=()
for s in $SUBSTRATES; do
  d="$(fixture "$s" "$(model_of "$s")")"
  : >"$d/fake.log"
  LQ_FAKE_LOG="$d/fake.log" bash "$RUN" calibration "$d" --auto-graders --subject "$s" --json --no-ledger >"$d/cal.json" 2>"$d/cal.err" &
  calibrations+=("$!")
done
i=0
for s in $SUBSTRATES; do
  d="$TMP/fx-$s"
  wait "${calibrations[i]}"; rc=$?
  i=$((i + 1))
  sv="$(dg_vendor "$s")"
  clash=0
  while read -r _ m _; do
    [ -z "$m" ] || [ "$(dg_vendor "$m")" != "$sv" ] || clash=1
  done <"$d/fake.log"
  check "$s: exit 0 (never 64), every grader call is another vendor, 6 calls" \
    '[ "$rc" -eq 0 ] && [ "$clash" -eq 0 ] && [ "$(wc -l <"$d/fake.log" | tr -d " ")" -eq 6 ]'
  [ "$rc" -eq 0 ] || sed 's/^/    cal: /' "$d/cal.err"
done
d="$(fixture claude-api "$(model_of claude)")"
: >"$TMP/fake.log"
bash "$RUN" calibration "$d" --auto-graders --subject claude --json --no-ledger >/dev/null 2>&1
check "the openai-api launcher gets the model, json output and the schema in the prompt" 'grep -qE "^openai-api gpt-6.3-astra t1 corpus= format=json schema=1$" "$TMP/fake.log"'
check "the gemini-api launcher also gets the himmel-code corpus flag" 'grep -qE "^gemini-api gemini-4-carbon t1 corpus=himmel-code format=json schema=1$" "$TMP/fake.log"'
check "a fenced api answer is stored as a structured grade" 'jq -e ".structured_output.claims.C1.holds == true" "$d"/t1.judge2.gpt-6.3-astra*openai-api.json >/dev/null'

d="$(fixture claude-prose "$(model_of claude)")"
LQ_FAKE_PROSE=1 bash "$RUN" calibration "$d" --auto-graders --subject claude --json --no-ledger >/dev/null 2>&1
check "a prose-only api reply keeps the raw reply and its cost" 'jq -e ".total_cost_usd == 0.02 and has(\"structured_output\") and .structured_output == null and .result == \"I cannot grade this.\"" "$d"/t1.judge*openai-api.json >/dev/null'

echo "4. an explicit same-vendor override exits 64 before any call"
d="$(fixture claude-override "$(model_of claude)")"
: >"$TMP/fake.log"
bash "$RUN" calibration "$d" --judge1-model gpt-x --judge1-lane openai-api --judge2-model gpt-y --judge2-lane openai-api --json --no-ledger >/dev/null 2>"$TMP/o1.err"; rc=$?
check "two openai graders exit 64" '[ "$rc" -eq 64 ] && grep -qF "same vendor (openai)" "$TMP/o1.err" && [ ! -s "$TMP/fake.log" ]'
bash "$RUN" calibration "$d" --judge1-model gpt-x --judge1-lane openai-api --judge2-model claude-opus-5-5 --json --no-ledger >/dev/null 2>"$TMP/o2.err"; rc=$?
check "a grader of the model under test's vendor exits 64" '[ "$rc" -eq 64 ] && grep -qF "same vendor (anthropic)" "$TMP/o2.err" && [ ! -s "$TMP/fake.log" ]'
bash "$RUN" calibration "$d" --judge1-model gpt-x --judge1-lane openai-api --judge2-model gemini-x --judge2-lane gemini-api --subject codex --json --no-ledger >/dev/null 2>"$TMP/o3.err"; rc=$?
check "a grader of a named --subject's vendor exits 64" '[ "$rc" -eq 64 ] && grep -qF "disjoint-graders" "$TMP/o3.err" && grep -qF "same vendor (openai)" "$TMP/o3.err" && [ ! -s "$TMP/fake.log" ]'
bash "$RUN" calibration "$d" --auto-graders --judge2-model gpt-y --json --no-ledger >/dev/null 2>"$TMP/o4.err"; rc=$?
check "--auto-graders with an explicit grader is refused" '[ "$rc" -eq 64 ] && grep -qF "picks the graders" "$TMP/o4.err"'
: >"$TMP/fake.log"
env -u HIMMEL_BILLED_OK bash "$RUN" calibration "$d" --auto-graders --subject claude --json --no-ledger >/dev/null 2>"$TMP/o6.err"; rc=$?
check "--auto-graders without HIMMEL_BILLED_OK is refused before any grader call" '[ "$rc" -ne 0 ] && grep -qF "HIMMEL_BILLED_OK" "$TMP/o6.err" && [ ! -s "$TMP/fake.log" ]'
bash "$RUN" calibration "$d" --judge1-model gpt-x --judge1-lane openai-api --judge2-model gemini-x --judge2-lane gemini-api --json --no-ledger >/dev/null 2>"$TMP/o5.err"; rc=$?
check "disjoint explicit api graders run" '[ "$rc" -eq 0 ] && grep -qF "openai-api gpt-x" "$TMP/fake.log" && grep -qF "gemini-api gemini-x" "$TMP/fake.log"'

echo "test-disjoint-graders: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
