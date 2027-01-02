#!/usr/bin/env bash
# Promise: a review by the user's own reviewer file counts as "none" only when a program could read that answer, from the named model, with commit and files untouched, and the user's file stays as it is.
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)" || exit 1
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$root/scripts/lib/fixture-tempdir.sh" || exit 1
tmp="$(mktemp -d -t own-review.XXXXXX)" && tmp="$(cd "$tmp" && pwd -P)" || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/p" && fixture_enter_git_init_dir "$tmp/p" || exit 1
git init -q -b main . && git config user.name t && git config user.email t@t || exit 1
mkdir -p scripts/cr scripts/lib scripts/handover agents "$tmp/home/.himmel" "$tmp/t3/userdata" "$tmp/t3/caches"
cp "$root"/scripts/handover/{code-review.sh,record-review.sh,own-review.py,reader-models.tsv,measured-models.tsv,critics.json} scripts/handover/ || exit 1
cp "$root"/scripts/lib/*.sh "$root"/scripts/lib/*.cjs scripts/lib/ && cp "$root"/scripts/cr/{ledger-append.sh,anchor-handoff.sh,ledger-amend-auth.js} scripts/cr/ || exit 1
export HOME="$tmp/home" T3CODE_HOME="$tmp/t3" HIMMEL_POLICY_FOLLOWS_HOME=1
unset CR_PROFILE CR_REQUIRE_CROSS_MODEL CRITICS_JSON CRITICS_BASE_JSON CRITICS_LOCAL_JSON HIMMELCTL_CACHE_DIR
printf -- '---\nname: strict\nmodel: opus\ntools: Bash, Write\n---\nLook for wrong sums.\n' > agents/strict.md
printf 'model = "gpt-9-x"\ndeveloper_instructions = """\nLook for lost money.\n"""\n' > agents/strict.toml
echo one > a.txt; git add -A; git commit -q -m one
git checkout -q -b work; echo two > a.txt; git commit -qam two
head="$(git rev-parse HEAD)"
echo "Say two in a.txt." > "$tmp/request"
file="$(git hash-object agents/strict.md)"

bad=0
is() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: wanted [$3], got [$2]"; bad=1; fi; }
has() { case "$2" in *"$3"*) echo "PASS $1" ;; *) echo "FAIL $1: [$3] is not in [$2]"; bad=1 ;; esac; }
cr() { bash scripts/handover/code-review.sh "$@" 2>&1; echo "rc $?"; }
own() { python3 scripts/handover/own-review.py "$@" 2>&1; echo "rc $?"; }
noted() { jq -r '[.branch, .head, .model, .status, .responding_model, .writer_model] | join(" ")' .git/cr-critic-scores.jsonl 2>/dev/null; }
say() {
  python3 - "$tmp/t3/userdata/statev2.sqlite" "$task" "$@" <<'PY'
import json, sqlite3, sys
store, task, thread, model, text, *more = sys.argv[1:]
c = sqlite3.connect(store)
c.executescript("""CREATE TABLE IF NOT EXISTS orchestration_v2_projection_runs (run_id TEXT, thread_id TEXT, ordinal INTEGER, completed_at TEXT, payload_json TEXT);
CREATE TABLE IF NOT EXISTS orchestration_v2_projection_messages (thread_id TEXT, run_id TEXT, role TEXT, streaming INTEGER, created_at TEXT, payload_json TEXT);""")
n = c.execute("SELECT count(*) FROM orchestration_v2_projection_messages").fetchone()[0]
c.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?, ?, ?, ?, ?)", (f"run{n}", thread, n, None if "working" in more else "then", json.dumps({"modelSelection": {"model": model}})))
c.execute("INSERT INTO orchestration_v2_projection_messages VALUES (?, ?, 'user', 0, ?, ?)", (thread, f"run{n}", "%05d" % n, json.dumps({"text": "Thanks, and now another thing." if "other" in more else f"Read {task} and do what it says."})))
c.execute("INSERT INTO orchestration_v2_projection_messages VALUES (?, ?, 'assistant', 0, ?, ?)", (thread, f"run{n}", "%05d" % n, json.dumps({"text": text})))
c.commit()
PY
}
begin() { read -r number model family _ task < <(python3 scripts/handover/own-review.py start work "$head" "$tmp/request" claude-a-1); }

has "a model of no exact name is refused" "$(cr own agents/strict.md - reader)" "names only opus: choose an exact model"
has "a missing file is refused" "$(cr own agents/none.md gpt-9-x reader)" "cannot be read"
has "another kind of file is refused" "$(cr own a.txt gpt-9-x reader)" "a reviewer is an agent file"
has "no reviewer set, no review" "$(own start work "$head" "$tmp/request" claude-a-1)" "no reviewer of your own is set"
has "the file and its model are set" "$(cr own agents/strict.toml - judge)" '"own":{"file":"agents/strict.toml","model":"gpt-9-x","for":"judge"}}'
is "as a judge it is not the reader" "$(cr next claude-a-1)" "gpt-6.2-sol other family
rc 0"
has "one at a time: now the reader" "$(cr own agents/strict.md gpt-9-y reader)" '"own":{"file":"agents/strict.md","model":"gpt-9-y","for":"reader"}}'
is "the own reviewer comes first" "$(cr next claude-a-1)" "own gpt-9-y other family
rc 0"
is "the same family is said" "$(cr next gpt-6.2-sol)" "own gpt-9-y same family
rc 0"
is "without it the list goes on" "$(cr next claude-a-1 own)" "gpt-6.2-sol other family
rc 0"
git config --local himmel.codeReview cross-family-only
has "only another family: the same one does not count" "$(cr next gpt-6.2-sol)" "claude-sonnet-5-6 other family"
git config --local --unset himmel.codeReview

begin
is "the model is the chosen one" "$model $family" "gpt-9-y other"
has "the task holds the text of the file" "$(cat "$task")" "Look for wrong sums."
is "but none of its settings" "$(grep -c 'tools:\|Write$' "$task")" "0"
has "and the branch" "$(cat "$task")" "of the branch work,"
has "and the request" "$(cat "$task")" "Say two in a.txt."
say t1 gpt-other "none
$head"
has "another model's answer does not count" "$(own answer "$number" t1)" "runs on gpt-other"
say t1 gpt-9-y "I read the change now." working
has "a reviewer that is still working is not judged by its notes" "$(own answer "$number" t1)" "rc 4"
say t1 gpt-9-y "I found nothing worth a remark."
has "an answer outside the form is asked for once more" "$(own answer "$number" t1)" "rc 3"
has "the same answer is not counted twice" "$(own answer "$number" t1)" "rc 4"
say t1 gpt-9-y "All fine, none.
$head"
has "the second time it is no review" "$(own answer "$number" t1)" "so this is no review
rc 2"
is "and nothing was noted" "$(noted)" ""

begin
say t2 gpt-9-y "none
${head:0:12}"
has "a short commit as last line is not enough" "$(own answer "$number" t2)" "rc 3"
say t2 gpt-9-y "a.txt:1: says two, and three was asked
$head"
is "findings are handed on" "$(own answer "$number" t2)" "a.txt:1: says two, and three was asked
rc 1"

begin
echo changed > "$(dirname "$task")/tree/a.txt"
say t3 gpt-9-y "none
$head"
has "changed files are no review" "$(own answer "$number" t3)" "changed the commit or the files"
begin
git -C "$(dirname "$task")/tree" commit -q --allow-empty -m more
say t3 gpt-9-y "none
$head"
has "a moved commit is no review" "$(own answer "$number" t3)" "changed the commit or the files"
is "still nothing noted" "$(noted)" ""

begin
has "an agent that was not given this review does not count" "$(own answer "$number" t3)" "that was given this review
rc 2"
is "and nothing is noted for it" "$(noted)" ""
say t3 gpt-9-y "none
$head"
has "none is noted" "$(own answer "$number" t3)" "rc 0"
is "as the record the merge check reads" "$(noted)" "work $head reader ok gpt-9-y claude-a-1"
has "the same review is not answered twice" "$(own answer "$number" t3)" "there is no open review"
is "no folder is left" "$(ls .git/himmel-review; git worktree list | wc -l | tr -d ' ')" "1"
is "the user's file is as it was" "$(git hash-object agents/strict.md) $(git status --porcelain)" "$file "

begin
say t4 gpt-9-y "a.txt:1: wrong
$head"
say t4 gpt-9-y "none
$head" other
is "a later answer of the same agent to another request does not count" "$(own answer "$number" t4)" "a.txt:1: wrong
rc 1"
has "the writer's name may say its size" "$(own start work "$head" "$tmp/request" 'claude-a-1[1m]')" "gpt-9-y other family"
own drop "$(ls .git/himmel-review)" > /dev/null
has "a nickname of the writer is refused" "$(own start work "$head" "$tmp/request" opus)" "opus is no exact model name"
begin
has "a second review of the same branch waits for the first" "$(own start work "$head" "$tmp/request" claude-a-1)" "review $number of this branch has no answer yet"
is "and the first keeps its folder" "$(ls .git/himmel-review)" "$number"
own drop "$number" > /dev/null
is "a review that is given up leaves no folder" "$(ls .git/himmel-review; git worktree list | wc -l | tr -d ' ')" "1"

cr own agents/strict.md claude-b-1 judge > /dev/null
has "a judge of the same family is named so" "$(own start work "$head" "$tmp/request" claude-a-1)" "claude-b-1 same family"
own drop "$(ls .git/himmel-review)" > /dev/null
git config --local himmel.codeReview cross-family-only
has "and does not count when only another family may" "$(own start work "$head" "$tmp/request" claude-a-1)" "its review would not count"
cr own agents/strict.md anthropic/claude-b-1 reader > /dev/null
has "the family is the one the merge check sees" "$(cr next claude-a-1)" "gpt-6.2-sol other family"
has "also for a writer named with its maker" "$(cr next openrouter/claude-a-1)" "gpt-6.2-sol other family"
has "also at the start" "$(own start work "$head" "$tmp/request" claude-a-1)" "of the same family as claude-a-1"
cr own agents/strict.md my-model-1 reader > /dev/null
has "a family the merge check does not know does not count either" "$(own start work "$head" "$tmp/request" claude-a-1)" "not known to be of another family"
has "nor one for a writer it does not know" "$(cr own agents/strict.md gpt-9-y reader > /dev/null; own start work "$head" "$tmp/request" my-model-2)" "not known to be of another family"
git config --local --unset himmel.codeReview
cr own agents/strict.md gpt-9-y reader > /dev/null

echo "Say yes." >> agents/strict.md; git commit -qam three; head="$(git rev-parse HEAD)"
has "a change of the reviewer's own file is not reviewed by it" "$(own start work "$head" "$tmp/request" claude-a-1)" "edits the reviewer's own file"
git mv agents/strict.md agents/other.md; git commit -qm four; head="$(git rev-parse HEAD)"
has "the file is gone: said, no review" "$(own start work "$head" "$tmp/request" claude-a-1)" "cannot be read"
has "taken back" "$(cr own off)" '"own":null}'

now="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
entry() { printf '{"instanceId":"%s","driver":"%s","displayName":"N","enabled":%s,"installed":true,"status":"ready","checkedAt":"%s","auth":{"email":"secret"},"models":[{"slug":"%s","name":"M","isDefault":true,"isCustom":false}]}' "$@"; }
entry codex codex true "$now" gpt-9-y > "$tmp/t3/caches/codex.json"
entry codex_two codex true "$now" gpt-9-y > "$tmp/t3/caches/codex_two.json"
entry off grok false "$now" grok-1-a > "$tmp/t3/caches/off.json"
entry old gemini true 2020-01-01T00:00:00.000Z gem-1-a > "$tmp/t3/caches/old.json"
echo broken > "$tmp/t3/caches/broken.json"
is "the models T3 Code offers, each once, and nothing of the account" "$(bash scripts/handover/code-review.sh models | jq -c .offered)" \
  '[{"entry":"codex","name":"N","driver":"codex","models":[{"slug":"gpt-9-y","name":"M","isDefault":true,"isCustom":false}]}]'
is "in Himmel's list a measured model of another family comes before one that is not measured" "$(awk -F'\t' '/^#/ { next } FNR == NR { m[$1]; next } { n = split($2, a, " "); gap = 0; for (i = 1; i <= n; i++) if (!(a[i] in m)) gap = 1; else if (gap && index(a[i], $1 "-") != 1) print $1, a[i] }' scripts/handover/measured-models.tsv scripts/handover/reader-models.tsv)" ""
printf 'claude\tgpt-9-y claude-opus-5-6\n*\tgpt-9-y\n' > scripts/handover/reader-models.tsv
order() { bash scripts/handover/code-review.sh models | jq -r '.order.claude // [] | map(.model + " " + .family + " " + (.here | tostring) + (if .own then " own" else "" end)) | join(", ")'; }
is "the order that is really used, and who is there" "$(order)" "gpt-9-y other true, claude-opus-5-6 same false"
git config --local himmel.codeReview claude-opus-5-6
is "a picked model stands first, and once" "$(order)" "claude-opus-5-6 same false, gpt-9-y other true"
git config --local himmel.codeReview cross-family-only
is "only another family" "$(order)" "gpt-9-y other true"
git config --local himmel.codeReview cross-family
cr own agents/other.md gem-1-a reader > /dev/null
is "the own reviewer stands first" "$(order)" "gem-1-a other false own, gpt-9-y other true, claude-opus-5-6 same false"
cr own off > /dev/null
git config --local himmel.codeReview off
is "switched off: no order" "$(order)" ""
git config --local --unset himmel.codeReview
rm "$tmp"/t3/caches/*.json
is "without T3 Code the measured ones are left, without numbers" "$(bash scripts/handover/code-review.sh models | jq -c '[.measured, .offered]')" '[["gpt-6.2-sol","claude-opus-5-6","claude-sonnet-5-6","claude-fable-5-2"],[]]'
exit "$bad"
