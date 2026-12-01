#!/usr/bin/env bash
# scripts/lib/test-current-models.sh - suite for scripts/lib/current-models.sh.
# Fixture registries live in a temp dir; the real registries are read only.
# Platform guard: bash 3.2+; jq, awk.
# shellcheck disable=SC2015  # A && ok || bad is intentional: ok never fails
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
LIB="$HERE/current-models.sh"

fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }
die() { bad "$1"; echo "# fails=$fails"; exit 1; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: [$3] not in output" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1: [$3] is in the output" ;; *) ok "$1" ;; esac; }

unset CURRENT_MODELS_ROOT CURRENT_MODELS_LANES CURRENT_MODELS_CRITICS CURRENT_MODELS_PRICES
# shellcheck source=current-models.sh
. "$LIB" || { bad "the helper does not source"; echo "# fails=$fails"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/current-models-test.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT

echo "== real registries"
cur="$(current_models_ids)"
[ -n "$cur" ] && ok "the registries name current ids" || bad "the registries name current ids"

printf '%s\n' '{"lanes":[{"id":"a","profileDefaultModel":"gpt-6.1-sol","models":[{"id":"gpt-6.1-terra"},{"id":"gpt-6-luna"},{"id":"gpt-6.2-astra"},{"id":"gpt-6-astra"},{"id":"gemini-4-neon"}]}]}' > "$tmp/lanes.json"
printf '%s\n' '{"claude_floor":{"model":"claude-opus-5-5"},"panel":[{"slug":"codex","model":"gpt-6.2-sol"},{"slug":"coderabbit"}]}' > "$tmp/critics.json"
printf '# prices\nclaude-fable-5-1\t10\t50\nclaude-fable-5-2\t8\t40\nclaude-haiku-5-5\t1\t5\ngpt-6.1-sol\t2\t10\n' > "$tmp/prices.tsv"
export CURRENT_MODELS_LANES="$tmp/lanes.json" CURRENT_MODELS_CRITICS="$tmp/critics.json" CURRENT_MODELS_PRICES="$tmp/prices.tsv"

echo "== fixture registries: the newest generation per line is current"
cur="$(current_models_ids)"
has "the codex critic pin is current" "$cur" "gpt-6.2-sol"
has "the newest astra is current" "$cur" "gpt-6.2-astra"
has "a Claude pin is current" "$cur" "claude-opus-5-5"
has "the newest fable is current" "$cur" "claude-fable-5-2"
lacks "gpt-6.1-sol is superseded by gpt-6.2-sol" "$cur" "gpt-6.1-sol"
lacks "gpt-6-astra is superseded" "$cur" "gpt-6-astra"
lacks "fable 5.1 is superseded by fable 5.2" "$cur" "claude-fable-5-1"
has "a one-id line stays current (terra)" "$cur" "gpt-6.1-terra"
lacks "an id outside the families is not an id" "$cur" "gemini"

page="$tmp/page.md"
printf '%s\n' 'run the critic on gpt-6.1-sol today' 'run the critic on gpt-6.2-sol today' \
  'the old gpt-5.6-sol[1m] pin' 'use Opus 4.8 here' 'use Opus 5.5 here' 'use claude-opus-5.5 or claude-opus-5-5' \
  'GPT-6.1 Sol and GPT-6.2 Sol' 'xgpt-5.5 is not a model id' 'a Linux host' 'see #prompting-gpt-62-sol-and-astra' 'Opus 1M and Opus 200k' > "$page"
out="$(current_models_stale "$page")"
has "a page naming gpt-6.1-sol is flagged" "$out" "$page	1	gpt-6.1-sol	run the critic on gpt-6.1-sol today"
lacks "a current id is not flagged" "$out" "gpt-6.2-sol today"
has "a retired id with a suffix is flagged" "$out" "$page	3	gpt-5.6-sol"
has "a prose name of an old model is flagged" "$out" "$page	4	claude-opus-4-8"
lacks "a prose name of a current model is not flagged" "$out" "$page	5"
lacks "a dotted Claude id of a current model is not flagged" "$out" "$page	6"
has "the prose form of a stale id is flagged" "$out" "$page	7	gpt-6.1-sol"
lacks "a word ending in gpt is not an id" "$out" "$page	8"
lacks "plain prose is not flagged" "$out" "$page	9"
lacks "a hyphenated heading slug is not an id" "$out" "$page	10"
lacks "a context size after the name is not a version" "$out" "$page	11"
n="$(current_models_stale "$page" | wc -l | tr -d ' ')"
[ "$n" = 4 ] && ok "four lines flagged in all" || bad "four lines flagged in all (got $n)"
out="$(printf 'pinned gpt-6.1-sol\n' | current_models_stale)"
has "stdin is read when no file is named" "$out" "-	1	gpt-6.1-sol"

echo "== a bare generation name"
printf '%s\n' 'the GPT-6.2 prompting guide' 'the GPT-6.1 prompting guide' 'gpt-6.2 and gpt-6.1' > "$page"
out="$(current_models_stale "$page")"
lacks "the newest generation's bare name is current" "$out" "$page	1"
has "a superseded generation's bare name is stale" "$out" "$page	2	gpt-6.1"
has "a bare id on one line is judged per id" "$out" "$page	3	gpt-6.1"
lacks "the newest bare id on the same line is current" "$out" "$page	3	gpt-6.2"

printf 'gpt-6.1\t2\t10\n' >> "$tmp/prices.tsv"
lacks "a registry row for a bare older generation is not current" "$(current_models_ids)" "gpt-6.1
"
out="$(current_models_stale "$page")"
has "a bare older generation named by a registry is still stale" "$out" "$page	2	gpt-6.1"

echo "== a re-pinned registry makes the old id stale with no regex edit"
printf 'critic on gpt-6.2-sol\ncritic on gpt-6.3-sol\n' > "$page"
out="$(current_models_stale "$page")"
lacks "before the re-pin the pin is current" "$out" "$page	1"
printf '%s\n' '{"claude_floor":{"model":"claude-opus-5-5"},"panel":[{"slug":"codex","model":"gpt-6.3-sol"}]}' > "$tmp/critics.json"
out="$(current_models_stale "$page")"
has "the old pin is flagged after the re-pin" "$out" "$page	1	gpt-6.2-sol"
lacks "the new pin is not flagged" "$out" "$page	2"

echo "== a missing or empty registry is an error, never an empty pass"
cp "$tmp/critics.json" "$tmp/critics.ok" || die "the critics fixture backup failed"
export CURRENT_MODELS_CRITICS="$tmp/absent.json"
current_models_ids > /dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "a missing registry file gives rc 2" || bad "a missing registry file gives rc 2 (got $rc)"
current_models_stale "$page" > /dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "a scan with a missing registry gives rc 2" || bad "a scan with a missing registry gives rc 2 (got $rc)"
printf '{"panel":[]}\n' > "$tmp/critics.json"
export CURRENT_MODELS_CRITICS="$tmp/critics.json"
current_models_ids > /dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "one empty registry gives rc 2 though the others name ids" || bad "one empty registry gives rc 2 though the others name ids (got $rc)"
cp "$tmp/critics.ok" "$tmp/critics.json" || die "the critics fixture restore failed"
cp "$tmp/lanes.json" "$tmp/lanes.ok" || die "the lanes fixture backup failed"
printf '{"lanes":[]}\n' > "$tmp/lanes.json"
current_models_ids > /dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "an empty lanes registry gives rc 2 though the others name ids" || bad "an empty lanes registry gives rc 2 though the others name ids (got $rc)"
cp "$tmp/lanes.ok" "$tmp/lanes.json" || die "the lanes fixture restore failed"
printf '# none\n' > "$tmp/prices.tsv"
current_models_ids > /dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "an empty price table gives rc 2 though the others name ids" || bad "an empty price table gives rc 2 though the others name ids (got $rc)"
printf '{"lanes":[]}\n' > "$tmp/lanes.json"
printf '{"panel":[]}\n' > "$tmp/critics.json"
current_models_ids > /dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "registries naming no model give rc 2" || bad "registries naming no model give rc 2 (got $rc)"

echo "== the family regex"
re="$(current_models_family_regex)"
grep -q -E "$re" <<< 'claude-haiku-5-5' && ok "the regex matches a Claude id" || bad "the regex matches a Claude id"
grep -q -E "$re" <<< 'gpt-6.2-astra' && ok "the regex matches a gpt id" || bad "the regex matches a gpt id"
grep -q -E "$re" <<< 'a Linux host' && bad "the regex matches plain prose" || ok "the regex ignores plain prose"

echo "== family and version of an id"
ver() {
  local got
  got="$(printf '%s\n' "$2" | current_models_versions 2>&1)"
  [ "$got" = "$3" ] && ok "$1" || bad "$1: got [$got], want [$3]"
}
ver "a Claude id with a minor" "claude-opus-5-5" "claude-opus-5-5	opus	5	5"
ver "a Claude id with no minor" "claude-opus-5" "claude-opus-5	opus	5	0"
ver "a date suffix is not a minor" "claude-opus-4-20250514" "claude-opus-4-20250514	opus	4	0"
ver "a dotted Claude id" "claude-fable-5.2" "claude-fable-5-2	fable	5	2"
ver "a gpt tier id" "gpt-6.2-sol" "gpt-6.2-sol	gpt	6	2"
ver "a gpt tier id with no minor" "gpt-6-astra" "gpt-6-astra	gpt	6	0"
ver "a prose name" "Opus 5" "claude-opus-5	opus	5	0"
ver "two ids on one line" "claude-haiku-5-5 and gpt-6.1-terra" "claude-haiku-5-5	haiku	5	5
gpt-6.1-terra	gpt	6	1"
ver "a line with no id" "deepseek" ""
ver "a two-digit minor" "claude-sonnet-5-12" "claude-sonnet-5-12	sonnet	5	12"

echo "# fails=$fails"
[ "$fails" -eq 0 ]
