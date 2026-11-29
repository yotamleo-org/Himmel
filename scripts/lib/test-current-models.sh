#!/usr/bin/env bash
# scripts/lib/test-current-models.sh - suite for scripts/lib/current-models.sh.
# Fixture registries live under mktemp; the real registries are read only.
# Platform guard: bash 3.2+; jq, awk.
# shellcheck disable=SC2015  # A && ok || bad is intentional: ok never fails
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
LIB="$HERE/current-models.sh"
ROOT="$(cd "$HERE/../.." && pwd)"

fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: [$3] not in output" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1: [$3] is in the output" ;; *) ok "$1" ;; esac; }

# shellcheck source=current-models.sh
. "$LIB" || { bad "the helper does not source"; echo "# fails=$fails"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/current-models-test.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT

echo "== real registries"
cur="$(current_models_ids)"
has "the codex critic pin is current" "$cur" "gpt-6.2-sol"
has "the newest astra is current" "$cur" "gpt-6.2-astra"
has "a Claude pin is current" "$cur" "claude-opus-5-5"
has "the newest fable is current" "$cur" "claude-fable-5-2"
lacks "gpt-6.1-sol is superseded by gpt-6.2-sol" "$cur" "gpt-6.1-sol"
lacks "gpt-6-sol is superseded" "$cur" "gpt-6-sol"
lacks "fable 5.1 is superseded by fable 5.2" "$cur" "claude-fable-5-1"
has "a one-id line stays current (terra)" "$cur" "gpt-6.1-terra"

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

echo "== a re-pinned registry makes the old id stale with no regex edit"
cp "$ROOT/scripts/lanes/lanes.json" "$tmp/lanes.json"
cp "$ROOT/scripts/lanes/lib/model-prices.tsv" "$tmp/prices.tsv"
sed 's/"model": "gpt-6.2-sol"/"model": "gpt-6.3-sol"/' "$ROOT/scripts/cr/critics.json" > "$tmp/critics.json"
printf 'gpt-6.3-sol\t2\t10\t0.10\t2.50\t5\n' >> "$tmp/prices.tsv"
export CURRENT_MODELS_LANES="$tmp/lanes.json" CURRENT_MODELS_CRITICS="$tmp/critics.json" CURRENT_MODELS_PRICES="$tmp/prices.tsv"
printf 'critic on gpt-6.2-sol\ncritic on gpt-6.3-sol\n' > "$page"
out="$(current_models_stale "$page")"
has "the old pin is flagged after the re-pin" "$out" "$page	1	gpt-6.2-sol"
lacks "the new pin is not flagged" "$out" "$page	2"

echo "== a missing or empty registry is an error, never an empty pass"
export CURRENT_MODELS_CRITICS="$tmp/absent.json"
current_models_ids > /dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "a missing registry file gives rc 2" || bad "a missing registry file gives rc 2 (got $rc)"
current_models_stale "$page" > /dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "a scan with a missing registry gives rc 2" || bad "a scan with a missing registry gives rc 2 (got $rc)"
printf '{"lanes":[]}\n' > "$tmp/lanes.json"
printf '{"panel":[]}\n' > "$tmp/critics.json"
printf '# none\n' > "$tmp/prices.tsv"
export CURRENT_MODELS_CRITICS="$tmp/critics.json"
current_models_ids > /dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "registries naming no model give rc 2" || bad "registries naming no model give rc 2 (got $rc)"

echo "== the family regex"
re="$(current_models_family_regex)"
printf 'claude-haiku-5-5\n' | grep -q -E "$re" && ok "the regex matches a Claude id" || bad "the regex matches a Claude id"
printf 'gpt-6.2-astra\n' | grep -q -E "$re" && ok "the regex matches a gpt id" || bad "the regex matches a gpt id"
printf 'a Linux host\n' | grep -q -E "$re" && bad "the regex matches plain prose" || ok "the regex ignores plain prose"

echo "# fails=$fails"
[ "$fails" -eq 0 ]
