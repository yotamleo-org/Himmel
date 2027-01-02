#!/usr/bin/env bash
# Promise: the cross-family code review is on unless the user chose otherwise, now or in an older setting, comes from another family first, falls back to the same family, and its answer is recorded in the form the merge check reads.
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)" || exit 1
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$root/scripts/lib/fixture-tempdir.sh" || exit 1
tmp="$(mktemp -d -t code-review.XXXXXX)" || exit 1
trap 'rm -rf "$tmp"' EXIT
fixture_enter_git_init_dir "$tmp" || exit 1
git init -q -b main . && git config user.name t && git config user.email t@t && git commit -q --allow-empty -m one || exit 1
mkdir -p scripts/cr scripts/lib scripts/handover home/.himmel && cp "$root/scripts/handover/code-review.sh" "$root/scripts/handover/record-review.sh" "$root/scripts/handover/reader-models.tsv" "$root/scripts/handover/measured-models.tsv" "$root/scripts/handover/own-review.py" scripts/handover/ || exit 1
cp "$root"/scripts/lib/*.sh "$root"/scripts/lib/*.cjs scripts/lib/ && cp "$root/scripts/cr/ledger-append.sh" "$root/scripts/cr/anchor-handoff.sh" "$root/scripts/cr/ledger-amend-auth.js" scripts/cr/ && cp "$root/scripts/handover/critics.json" scripts/handover/ || exit 1
export HOME="$tmp/home" HIMMEL_POLICY_FOLLOWS_HOME=1
unset CR_PROFILE CR_REQUIRE_CROSS_MODEL CRITICS_JSON CRITICS_BASE_JSON CRITICS_LOCAL_JSON HIMMELCTL_CACHE_DIR

bad=0
is() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: wanted [$3], got [$2]"; bad=1; fi; }
ask() { bash scripts/handover/code-review.sh next "$@" 2>&1; }

setting() { bash scripts/handover/code-review.sh setting 2>&1; }

all() { bash scripts/handover/code-review.sh settings 2>&1; }
put() { bash scripts/handover/code-review.sh set "$@" 2>/dev/null; echo "rc $?"; }

is "never set: on" "$(setting)" "cross-family"
is "never set: all of them" "$(all)" '{"review":"cross-family","from":"default","judge":"auto","coderabbit":"off","own":null}'
is "the page sets the review" "$(put review cross-family-only)" '{"review":"cross-family-only","from":"project","judge":"auto","coderabbit":"off","own":null}
rc 0'
is "the page sets the judge" "$(put judge always)" '{"review":"cross-family-only","from":"project","judge":"always","coderabbit":"off","own":null}
rc 0'
is "the page lets the merge wait for CodeRabbit" "$(put coderabbit required)" '{"review":"cross-family-only","from":"project","judge":"always","coderabbit":"required","own":null}
rc 0'
is "and takes that back" "$(put coderabbit best-effort)" '{"review":"cross-family-only","from":"project","judge":"always","coderabbit":"best-effort","own":null}
rc 0'
is "a value nobody knows is not written" "$(put judge maybe; all)" 'rc 2
{"review":"cross-family-only","from":"project","judge":"always","coderabbit":"best-effort","own":null}'
git config --local --remove-section himmel
git config --local himmel.codeReview off
is "switched off" "$(setting) $(ask claude-opus-5-6)" "off off"
git config --local --unset himmel.codeReview
is "an older choice of no review stays" "$(CR_PROFILE=none setting)" "off"
echo '{"review":"no_code_review"}' > scripts/cr/critics.local.json
is "no review in an older reviewer list stays" "$(setting)" "off"
git config --local himmel.codeReview cross-family
is "a new choice counts over an older no review" "$(setting)" "cross-family"
rm scripts/cr/critics.local.json
echo '{"policy":{"CR_REQUIRE_CROSS_MODEL":true}}' > home/.himmel/config.json
git config --local himmel.codeReview off
is "the older duty of a second family is not switched off by the new setting" "$(setting)" "cross-family-only"
is "and the page learns that the computer decides" "$(all | jq -r .from)" "computer"
rm home/.himmel/config.json
git config --local himmel.codeReview cross-family
printf 'claude\tgpt-1 grok-1 claude-1\ngpt\tclaude-1 gpt-1\ngemini\tclaude-1\ngrok\tgpt-1\n*\tgemini-1\n' > scripts/handover/reader-models.tsv
is "Claude wrote it" "$(ask claude-opus-5-6)" "gpt-1 other family"
is "Codex wrote it" "$(ask gpt-6.2-sol)" "claude-1 other family"
is "Gemini wrote it" "$(ask gemini-4-neon)" "claude-1 other family"
is "Grok Build wrote it" "$(ask grok-4.7)" "gpt-1 other family"
is "an unknown model wrote it" "$(ask llama-9)" "gemini-1 other family"
is "the next family when one is not there" "$(ask claude-opus-5-6 gpt-1)" "grok-1 other family"
is "the same family when no other one is left" "$(ask claude-opus-5-6 gpt-1 grok-1)" "claude-1 same family"
is "nobody left is said, not hidden" "$(ask gpt-6.2-sol claude-1 gpt-1; echo "rc $?")" "code-review: every model was tried, so nobody has reviewed this change. Do not wait: tell the user.
rc 1"
sed 's/gpt-1/gpt-2/' scripts/handover/reader-models.tsv > new.tsv && cp new.tsv scripts/handover/reader-models.tsv
is "a newer list counts without a new answer of the user" "$(ask claude-opus-5-6)" "gpt-2 other family"
git worktree add -q -b work "$tmp/work" || exit 1
is "another work folder has the same setting" "$(cd "$tmp/work" && bash "$tmp/scripts/handover/code-review.sh" next claude-opus-5-6)" "gpt-2 other family"
is "and says it in one word" "$(cd "$tmp/work" && bash "$tmp/scripts/handover/code-review.sh" setting 2>&1)" "cross-family"
is "a model Himmel has not measured is refused" "$(bash scripts/handover/code-review.sh set review my-model-1 2>&1 | grep -c 'name a reviewer file of your own'; git config --local --get himmel.codeReview)" "1
cross-family"
git config --local himmel.codeReview my-model-1
is "also when somebody wrote it into the setting" "$(setting | grep -c 'has not measured the model my-model-1')" "1"
printf 'my-model-1\t80\t40\t2027-01-01\n' >> scripts/handover/measured-models.tsv
is "a measured model the user picked comes first" "$(ask claude-opus-5-6)" "my-model-1 other family"
is "without it the list goes on" "$(ask claude-opus-5-6 my-model-1)" "gpt-2 other family"
git config --local himmel.codeReview cross-family-only
is "only another family: it reads" "$(ask claude-opus-5-6)" "gpt-2 other family"
is "only another family and none there: said at once" "$(ask claude-opus-5-6 gpt-2 grok-1 | grep -c 'Do not wait: tell the user to add an agent of another family')" "1"

coderabbit() { bash -c '. scripts/lib/critics-config.sh && critics_config_resolve' | jq -r '.panel[] | select(.slug == "coderabbit") | .mode'; }
is "CodeRabbit does not hold a merge by being away" "$(coderabbit)" "best-effort"
git config --local himmel.coderabbitRequired true
is "the user wants the merge to wait for CodeRabbit" "$(coderabbit)" "hard"

head="$(git rev-parse HEAD)"
record() { bash scripts/handover/code-review.sh record "$@" > /dev/null 2>&1; echo "rc $?"; }
is "a short commit is not recorded" "$(record work "${head:0:10}" gpt-2 claude-opus-5-6)" "rc 2"
is "a model name with a quote is not recorded" "$(record work "$head" 'a"b' claude-opus-5-6)" "rc 2"
is "nothing was written for them" "$(ls .git/cr-critic-scores.jsonl 2>/dev/null)" ""
is "the answer is recorded" "$(record work "$head" gpt-2 claude-opus-5-6)" "rc 0"
is "as the record the merge check reads" "$(jq -r '[.kind, .branch, .head, .model, .status, .responding_model] | join(" ")' .git/cr-critic-scores.jsonl)" "avail work $head reader ok gpt-2"
is "and names who wrote the change" "$(jq -r .writer_model .git/cr-critic-scores.jsonl)" "claude-opus-5-6"

known="$(jq -r '.family_defaults | .gpt, .gemini, .grok, .sonnet' "$root/scripts/models/supported-models.json" | sort | tr '\n' ' ')"
while IFS=$'\t' read -r family models; do
  case "$family" in '#'*) continue ;; esac
  is "$family: the shipped list names Himmel's own default of each family" "$(tr ' ' '\n' <<< "$models" | sort | tr '\n' ' ')" "$known"
  [ "$family" = '*' ] || is "$family: its own family reads last" "$(tr ' ' '\n' <<< "$models" | tail -n 1 | cut -d- -f1)" "$family"
done < "$root/scripts/handover/reader-models.tsv"
exit "$bad"
