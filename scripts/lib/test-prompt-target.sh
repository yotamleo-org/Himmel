#!/usr/bin/env bash
# shellcheck disable=SC2015
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
READER="$HERE/prompt-target.sh"
BASH_BIN="$(command -v bash)"

fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }

unset PROMPT_TARGET_OK PROMPT_TARGETS_FILE SUPPORTED_MODELS_FILE
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$HERE/himmel-tmp.sh" || exit 1
tmp="$(himmel_tmp_mkdir prompt-target-test)" || exit 1
trap 'rm -rf "$tmp"' EXIT

A="docs/handover/worker-preface.md"
B="docs/handover/afk-mode.md"
C=".claude/agents/edit-runner.md"
N="docs/handover/judge-preface.md"
mkdir -p "$tmp/link"
ln -s "$ROOT/docs/handover" "$tmp/link/handover"

write_record() {
  jq -n --arg a "$A" --arg b "$B" --arg c "$C" '{version: 1, surfaces: [
    {file: $a, targets: {opus: {tuned_for: "5.5", checked: "5.7"}}, sent_by: ["x"]},
    {file: $b, targets: {fable: {tuned_for: "5.2", checked: "5.2"}, opus: {tuned_for: "5.5", checked: "5.5"}, gpt: {tuned_for: "6.2", checked: "6.2"}}, sent_by: ["x"]},
    {file: "scripts/lanes/haiku-paragraphs.md", copies: [$c], targets: {haiku: {tuned_for: "5.5", checked: "5.5"}}, sent_by: ["x"]}
  ], scan: [], untuned: []}' > "$tmp/targets.json"
}
write_record
model_list() {
  jq -n 'reduce $ARGS.positional[] as $p ({version: 1, updated: "2026-12-01", family_defaults: {}, models: []};
    ($p | split(" ")) as [$fam, $ver] | ("claude-\($fam)-" + ($ver | gsub("[.]"; "-"))) as $id
    | .family_defaults[$fam] = $id
    | .models += [{id: $id, family: $fam, line: "claude:\($fam)", version: $ver, status: "current"}])' --args "$@"
}
model_list "opus 5.5" "sonnet 5.5" "haiku 5.5" "fable 5.2" > "$tmp/models.json"
export PROMPT_TARGETS_FILE="$tmp/targets.json" SUPPORTED_MODELS_FILE="$tmp/models.json"

run() {
  local m="$1"
  shift
  out="$(bash "$READER" check --model "$m" "$@" 2>&1)"
  rc=$?
}
expect() {
  [ "$rc" = "$2" ] && ok "$1: exit $2" || bad "$1: exit $rc, want $2 [$out]"
}
silent() {
  [ -z "$out" ] && ok "$1: nothing printed" || bad "$1: printed [$out]"
}
says() {
  case "$out" in *"$2"*) ok "$1: says [$2]" ;; *) bad "$1: [$2] not in [$out]" ;; esac
}
lacks() {
  case "$out" in *"$2"*) bad "$1: [$2] is in [$out]" ;; *) ok "$1: no [$2]" ;; esac
}

echo "== the result table"
run claude-opus-5 "$ROOT/$A"
expect "below tuned_for" 3
says "below tuned_for" "prompt-target: refused: $A is written for Opus 5.5 and this launch runs claude-opus-5 (Opus 5). Launch claude-opus-5-5, or start the launching shell with PROMPT_TARGET_OK=1 to run it anyway."
run claude-fable-5-1 "$ROOT/$B"
expect "fable below tuned_for" 3
says "fable below tuned_for" "prompt-target: refused: $B is written for Fable 5.2 and this launch runs claude-fable-5-1 (Fable 5.1). Launch claude-fable-5-2, or start the launching shell with PROMPT_TARGET_OK=1 to run it anyway."
run claude-opus-5-5 "$ROOT/$A"
expect "the tuned_for version" 0
silent "the tuned_for version"
run claude-opus-5-7 "$ROOT/$A"
expect "the checked version" 0
silent "the checked version"
run claude-opus-6 "$ROOT/$A"
expect "above checked" 0
says "above checked" "prompt-target: note: $A was checked up to Opus 5.7 and this launch runs claude-opus-6 (Opus 6)."
run claude-opus-5-10 "$ROOT/$A"
says "a two-digit minor is above a one-digit one" "Opus 5.10"
run claude-sonnet-5 "$ROOT/$A"
expect "another family" 0
silent "another family"
run claude-opus-4-8 "$ROOT/$N"
expect "a file with no row" 0
silent "a file with no row"
run "" "$ROOT/$A"
expect "an empty model" 0
says "an empty model" "prompt-target: note: $A has a target version and nothing was compared: no model was named."
run "" "$ROOT/$N"
silent "an empty model and a file with no row"
run deepseek "$ROOT/$A"
expect "a model with no readable id" 0
says "a model with no readable id" "prompt-target: note: $A has a target version and nothing was compared: deepseek names no model version."
run gemini-4-neon "$ROOT/$A"
says "a Gemini id" "nothing was compared"
run deepseek "$ROOT/$N"
silent "a model with no readable id and a file with no row"

echo "== the model value"
run 'opus[1m]' "$ROOT/$A"
expect "the alias with a suffix" 0
silent "the alias with a suffix"
run 'claude-opus-5-5[1m]' "$ROOT/$A"
silent "an id with a suffix"
run 'claude-opus-5[1m]' "$ROOT/$A"
expect "an older id with a suffix" 3
run Claude-Opus-5 "$ROOT/$A"
expect "a mixed-case older id" 3
run OPUS "$ROOT/$A"
silent "a mixed-case alias"
run anthropic/claude-opus-5.5 "$ROOT/$A"
silent "a vendor prefix"
run anthropic/claude-opus-5 "$ROOT/$A"
expect "an older id with a vendor prefix" 3
run claude-opus-4-20250514 "$ROOT/$A"
says "a date suffix is not a minor" "(Opus 4)"
run gpt-6.1-sol "$ROOT/$B"
expect "an older GPT tier" 3
says "an older GPT tier" "is written for GPT 6.2 and this launch runs gpt-6.1-sol (GPT 6.1). Launch GPT 6.2 or newer, or"
run gpt-6.2-astra "$ROOT/$B"
silent "a GPT tier at tuned_for"
for pair in opus:5 sonnet:5 haiku:5 fable:5; do
  fam="${pair%%:*}"
  model_list "$fam 4.1" > "$tmp/one.json"
  jq --arg fam "$fam" '.surfaces[0].targets = {($fam): {tuned_for: "5", checked: "5"}}' "$tmp/targets.json" > "$tmp/one-targets.json"
  out="$(SUPPORTED_MODELS_FILE="$tmp/one.json" PROMPT_TARGETS_FILE="$tmp/one-targets.json" bash "$READER" check --model "$fam" "$ROOT/$A" 2>&1)"; rc=$?
  expect "the alias $fam is compared as the list's id" 3
  says "the alias $fam is compared as the list's id" "this launch runs claude-$fam-4-1"
  lacks "the suggestion is left out below tuned_for ($fam)" "Launch claude-"
done
real="$ROOT/scripts/models/supported-models.json"
for id in $(jq -r '.family_defaults | .haiku, .sonnet, .opus, .fable' "$real"); do
  line="$(. "$HERE/current-models.sh"; printf '%s\n' "$id" | current_models_versions)"
  fam="$(printf '%s' "$line" | cut -f2)"; maj="$(printf '%s' "$line" | cut -f3)"; min="$(printf '%s' "$line" | cut -f4)"
  [ -n "$fam" ] || { bad "the version of $id comes from current_models_versions"; continue; }
  jq --arg fam "$fam" --arg v "$maj.$min" '.surfaces[0].targets = {($fam): {tuned_for: $v, checked: $v}}' "$tmp/targets.json" > "$tmp/one-targets.json"
  out="$(SUPPORTED_MODELS_FILE="$real" PROMPT_TARGETS_FILE="$tmp/one-targets.json" bash "$READER" check --model "$id" "$ROOT/$A" 2>&1)"; rc=$?
  [ "$rc$out" = 0 ] && ok "the version of $id the model list names comes from current_models_versions" || bad "the version of $id the model list names comes from current_models_versions: $rc [$out]"
  jq --arg fam "$fam" --arg v "$maj.$((min + 1))" '.surfaces[0].targets = {($fam): {tuned_for: $v, checked: $v}}' "$tmp/targets.json" > "$tmp/one-targets.json"
  out="$(SUPPORTED_MODELS_FILE="$real" PROMPT_TARGETS_FILE="$tmp/one-targets.json" bash "$READER" check --model "$id" "$ROOT/$A" 2>&1)"; rc=$?
  expect "$id one minor below a target" 3
done

echo "== the file argument"
run claude-opus-5 "$tmp/link/handover/worker-preface.md"
expect "a symlinked path finds its row" 3
run claude-haiku-4-5 "$ROOT/$C"
expect "a copies path finds its row" 3
says "a copies path is named" "$C is written for Haiku 5.5"
: > "$tmp/outside.md"
run claude-opus-5 "$tmp/outside.md"
expect "a file outside the checkout" 0
silent "a file outside the checkout"
out="$(cd "$ROOT/docs" && bash "$READER" check --model claude-opus-5 handover/worker-preface.md 2>&1)"; rc=$?
expect "a relative path is read against the caller's folder" 3
run claude-opus-5 "$ROOT/docs/handover/../handover/worker-preface.md"
expect "a path with a dot-dot finds its row" 3
run claude-opus-5 "$ROOT/$A" "$ROOT/$B" "$ROOT/$N"
expect "two refused files in one call" 3
[ "$(printf '%s\n' "$out" | grep -c 'prompt-target: refused:')" = 2 ] && ok "both refusals are printed" || bad "both refusals are printed [$out]"
run claude-opus-6 "$ROOT/$B" "$ROOT/$N"
expect "a note and a file with no row" 0
run claude-fable-5-1 "$ROOT/$B" "$ROOT/$A"
expect "one refused file of two" 3
[ "$(printf '%s\n' "$out" | grep -c .)" = 1 ] && ok "only the refused file prints" || bad "only the refused file prints [$out]"

echo "== the off switch"
export PROMPT_TARGET_OK=1
run claude-opus-5 "$ROOT/$A"
expect "a refusal with the switch" 0
says "a refusal with the switch" "prompt-target: off (PROMPT_TARGET_OK=1): $A is written for Opus 5.5 and this launch runs claude-opus-5 (Opus 5)."
run claude-opus-5-5 "$ROOT/$A"
silent "a match with the switch"
printf 'not json\n' > "$tmp/targets.json"
run claude-opus-5-5 "$ROOT/$A"
expect "an unreadable record with the switch" 0
says "an unreadable record with the switch" "prompt-target: off (PROMPT_TARGET_OK=1): "
unset PROMPT_TARGET_OK
out="$(PROMPT_TARGET_OK=0 bash "$READER" check --model claude-opus-5-5 "$ROOT/$A" 2>&1)"; rc=$?
expect "the switch is the value 1" 2

echo "== a record that cannot be read"
run claude-opus-5-5 "$ROOT/$A"
expect "a malformed record" 2
run claude-opus-5-5 "$ROOT/$N"
expect "a malformed record and a file with no row" 2
for v in '"5.x"' '"5.5.1"' '""' '5.5' 'null'; do
  write_record
  jq --argjson v "$v" '.surfaces[0].targets.opus.tuned_for = $v' "$tmp/targets.json" > "$tmp/t2" && mv "$tmp/t2" "$tmp/targets.json"
  run claude-opus-5-5 "$ROOT/$B"
  expect "a malformed tuned_for $v" 2
done
write_record
jq '.surfaces[0].targets.opus.checked = "five"' "$tmp/targets.json" > "$tmp/t2" && mv "$tmp/t2" "$tmp/targets.json"
run claude-opus-5-5 "$ROOT/$A"
expect "a malformed checked" 2
printf '{"surfaces":{}}\n' > "$tmp/targets.json"
run claude-opus-5-5 "$ROOT/$A"
expect "surfaces is not a list" 2
printf '{"surfaces":[]}\n' > "$tmp/targets.json"
[ "$(jq '.surfaces | length' "$tmp/targets.json")" = 0 ] && ok "the fixture has no surface" || bad "the fixture has no surface"
run claude-opus-5-5 "$ROOT/$A"
expect "surfaces is empty" 2
write_record
jq '.surfaces[0].targets = {opsu: {tuned_for: "5.5", checked: "5.5"}}' "$tmp/targets.json" > "$tmp/t2" && mv "$tmp/t2" "$tmp/targets.json"
[ "$(jq -r '.surfaces[0].targets | keys[]' "$tmp/targets.json")" = opsu ] && ok "the fixture has the misspelled family" || bad "the fixture has the misspelled family"
run claude-opus-5 "$ROOT/$A"
expect "a misspelled family" 2
write_record
cp "$tmp/targets.json" "$tmp/t2"
cat "$tmp/t2" >> "$tmp/targets.json"
[ "$(jq -s length "$tmp/targets.json")" = 2 ] && ok "the fixture holds two records" || bad "the fixture holds two records"
run claude-opus-5-5 "$ROOT/$A"
expect "two JSON objects in the record" 2
rm -f "$tmp/targets.json"
run claude-opus-5-5 "$ROOT/$A"
expect "a missing record" 2
write_record
out="$(SUPPORTED_MODELS_FILE="$tmp/absent.json" bash "$READER" check --model opus "$ROOT/$A" 2>&1)"; rc=$?
expect "a missing model list for an alias" 2
out="$(SUPPORTED_MODELS_FILE="$tmp/absent.json" bash "$READER" check --model opus "$ROOT/$N" 2>&1)"; rc=$?
expect "a missing model list for an alias and a file with no row" 0
silent "a missing model list for an alias and a file with no row"
out="$(SUPPORTED_MODELS_FILE="$tmp/absent.json" bash "$READER" check --model claude-opus-5-5 "$ROOT/$A" 2>&1)"; rc=$?
expect "a full id needs no model list" 0
mkdir -p "$tmp/bin"
for t in awk cat grep dirname tr sed; do ln -s "$(command -v "$t")" "$tmp/bin/$t"; done
out="$(PATH="$tmp/bin" "$BASH_BIN" "$READER" check --model claude-opus-5-5 "$ROOT/$A" 2>&1)"; rc=$?
expect "no jq" 2
says "no jq" "jq"
ln -s "$(command -v jq)" "$tmp/bin/jq"
rm -f "$tmp/bin/awk"
out="$(PATH="$tmp/bin" "$BASH_BIN" "$READER" check --model claude-opus-5 "$ROOT/$A" 2>&1)"; rc=$?
expect "no awk" 2
out="$(bash "$READER" check "$ROOT/$A" 2>&1)"; rc=$?
expect "no --model is a usage error" 2
out="$(bash "$READER" check --model opus 2>&1)"; rc=$?
expect "no file is a usage error" 2

echo "== read"
out="$(bash "$READER" read "$ROOT/$B" 2>&1)"; rc=$?
expect "read" 0
[ "$out" = "fable 5.2 5.2
opus 5.5 5.5
gpt 6.2 6.2" ] && ok "read prints family, tuned_for and checked" || bad "read prints family, tuned_for and checked [$out]"
out="$(bash "$READER" read "$ROOT/$N" 2>&1)"; rc=$?
expect "read of a file with no row" 0
silent "read of a file with no row"
rm -f "$tmp/targets.json"
out="$(bash "$READER" read "$ROOT/$B" 2>&1)"; rc=$?
expect "read with no record" 2

echo "# fails=$fails"
[ "$fails" -eq 0 ]
