#!/usr/bin/env bash
# Promise: the second reviewer stays as the user set it, comes from another family first, falls back to the same family, and its answer is recorded in the form the merge check reads.
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)" || exit 1
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$root/scripts/lib/fixture-tempdir.sh" || exit 1
tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT
fixture_enter_git_init_dir "$tmp" || exit 1
git init -q -b main . && git config user.name t && git config user.email t@t && git commit -q --allow-empty -m one || exit 1
mkdir -p scripts/cr && cp "$root/scripts/cr/second-reviewer.sh" "$root/scripts/cr/reader-models.tsv" scripts/cr/ || exit 1

bad=0
is() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: wanted [$3], got [$2]"; bad=1; fi; }
ask() { bash scripts/cr/second-reviewer.sh next "$@" 2>&1; }

is "never set: off" "$(ask claude-opus-5-6)" "off"
git config --local himmel.secondReviewer himmel
printf 'claude\tgpt-1 grok-1 claude-1\ngpt\tclaude-1 gpt-1\ngemini\tclaude-1\ngrok\tgpt-1\n*\tgemini-1\n' > scripts/cr/reader-models.tsv
is "Claude wrote it" "$(ask claude-opus-5-6)" "gpt-1 other family"
is "Codex wrote it" "$(ask gpt-6.2-sol)" "claude-1 other family"
is "Gemini wrote it" "$(ask gemini-4-neon)" "claude-1 other family"
is "Grok Build wrote it" "$(ask grok-4.7)" "gpt-1 other family"
is "an unknown model wrote it" "$(ask llama-9)" "gemini-1 other family"
is "the next family when one is not there" "$(ask claude-opus-5-6 gpt-1)" "grok-1 other family"
is "the same family when no other one is left" "$(ask claude-opus-5-6 gpt-1 grok-1)" "claude-1 same family"
is "nobody left is said, not hidden" "$(ask gpt-6.2-sol claude-1 gpt-1; echo "rc $?")" "second-reviewer: every model was tried, so nobody has read this change
rc 1"
sed 's/gpt-1/gpt-2/' scripts/cr/reader-models.tsv > new.tsv && cp new.tsv scripts/cr/reader-models.tsv
is "a newer list counts without a new answer of the user" "$(ask claude-opus-5-6)" "gpt-2 other family"
git worktree add -q -b work "$tmp/work" || exit 1
is "another work folder has the same setting" "$(cd "$tmp/work" && bash "$tmp/scripts/cr/second-reviewer.sh" next claude-opus-5-6)" "gpt-2 other family"
git config --local himmel.secondReviewer my-model-1
is "the user's own model comes first" "$(ask claude-opus-5-6)" "my-model-1 other family"
is "without it the list goes on" "$(ask claude-opus-5-6 my-model-1)" "gpt-2 other family"

head="$(git rev-parse HEAD)"
record() { bash scripts/cr/second-reviewer.sh record "$@" > /dev/null 2>&1; echo "rc $?"; }
is "a short commit is not recorded" "$(record work "${head:0:10}" gpt-2)" "rc 2"
is "a model name with a quote is not recorded" "$(record work "$head" 'a"b')" "rc 2"
is "nothing was written for them" "$(ls .git/cr-critic-scores.jsonl 2>/dev/null)" ""
is "the answer is recorded" "$(record work "$head" gpt-2)" "rc 0"
CR_LEDGER="$tmp/official.jsonl" bash "$root/scripts/cr/ledger-append.sh" avail --branch work --head "$head" --model reader --responding-model gpt-2 --status ok > /dev/null 2> official.err || { echo "FAIL the official record: $(cat official.err)"; bad=1; }
is "in the form of the official record" "$(jq -cS 'del(.ts)' .git/cr-critic-scores.jsonl)" "$(jq -cS 'del(.ts)' official.jsonl)"
is "with a time in the same form" "$(jq -r '.ts | gsub("[0-9]"; "9")' .git/cr-critic-scores.jsonl)" "$(jq -r '.ts | gsub("[0-9]"; "9")' official.jsonl)"

known="$(jq -r '.family_defaults | .gpt, .gemini, .grok, .sonnet' "$root/scripts/models/supported-models.json" | sort | tr '\n' ' ')"
while IFS=$'\t' read -r family models; do
  case "$family" in '#'*) continue ;; esac
  is "$family: the shipped list names Himmel's own default of each family" "$(tr ' ' '\n' <<< "$models" | sort | tr '\n' ' ')" "$known"
  [ "$family" = '*' ] || is "$family: its own family reads last" "$(tr ' ' '\n' <<< "$models" | tail -n 1 | cut -d- -f1)" "$family"
done < "$root/scripts/cr/reader-models.tsv"
exit "$bad"
