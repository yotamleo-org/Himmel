#!/usr/bin/env bash
# Promise: a merge waits for CodeRabbit only if the project wants it, and when CodeRabbit gives no answer the merge check names the reason and follows the one setting for it.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)" || exit 1
# shellcheck source=fixture-tempdir.sh
. "$here/fixture-tempdir.sh" || exit 1
tmp="$(mktemp -d -t coderabbit-hold.XXXXXX)" || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" HIMMEL_POLICY_FOLLOWS_HOME=1 GH_READ_QUIET=1 S="$tmp/s"
export GH_READ_ENV_ROOT="$HOME" CRITICS_BASE_JSON="$tmp/critics.json" CRITICS_LOCAL_JSON="$tmp/local.json"
unset CR_PROFILE CR_APP CR_MERGE_GATE_OK CRITICS_JSON CR_REQUIRE_CROSS_MODEL HIMMEL_REPO GH_CMD
fixture_enter_git_init_dir "$tmp" || exit 1
mkdir -p "$HOME/.himmel" "$tmp/bin" "$S" || exit 1
mkdir repo && cd repo && git init -q -b main . && git remote add origin https://github.com/o/r.git || exit 1
mkdir -p scripts/handover/chief-kit
echo '{"panel":[{"slug":"codex","model":"m","provider":"openai-codex","mode":"hard","required":true},{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}]}' > "$tmp/critics.json"
echo '{"kind":"avail","head":"abc123","model":"codex","status":"ok","reason":"","detail":""}' > .git/cr-critic-scores.jsonl
cat > "$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$S/calls"
file() { if [ -f "$S/$1" ]; then cat "$S/$1"; else echo "$2"; fi; }
case "$1 $2" in
  "pr view") echo '{"number":42,"headRefOid":"abc123","headRefName":"feat/x","author":{"login":"dev"},"baseRefOid":"","url":"https://github.com/o/r/pull/42"}' ;;
  "api graphql") file threads '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}}}' ;;
  "api repos/o/r/commits/abc123/statuses"*) [ ! -f "$S/broken" ] || exit 1; file statuses '[]' ;;
  "api repos/o/r/commits/abc123/check-runs"*) file runs '{"check_runs":[]}' ;;
  "api repos/o/r/commits/abc123/check-suites"*) file suites '{"check_suites":[]}' ;;
  "api repos/o/r/commits/abc123"*) echo '{"commit":{"committer":{"date":"2027-01-01T00:00:00Z"}}}' ;;
  "api repos/o/r/pulls/42") printf '{"created_at":"%s"}\n' "$(cat "$S/opened")" ;;
  "api repos/o/r/issues/42/comments"*) file comments '[]' ;;
  "api search/issues"*) file seen 3 ;;
  *) echo '[]' ;;
esac
GH
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"
# shellcheck source=review-merge-gate.sh
. "$here/review-merge-gate.sh" || exit 1

bad=0
is() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: wanted [$3], got [$2]"; bad=1; fi; }
has() { case "$2" in *"$3"*) echo "PASS $1" ;; *) echo "FAIL $1: [$3] is not in [$2]"; bad=1 ;; esac; }
ago() { jq -rn --argjson m "$1" 'now - $m * 60 | todate'; }
fresh() { rm -f "${S:?}"/*; ago 60 > "$S/opened"; }
status() { jq -n --arg s "$1" --arg d "$2" --arg t "$(ago "${3:-30}")" '[{context: "CodeRabbit", state: $s, description: $d, created_at: $t, creator: {id: 136622811, type: "Bot"}}]' > "$S/statuses"; }
run() { jq -n --arg s "$1" --arg c "$2" --arg d "$3" --arg t "$(ago "${4:-30}")" --argjson app "${5:-347564}" '{check_runs: [{name: "CodeRabbit", app: {id: $app}, status: $s, conclusion: (if $c == "" then null else $c end), output: {title: $d}, started_at: $t}]}' > "$S/runs"; }
comment() { jq -n --arg b "$1" --arg t "$(ago "${2:-10}")" '[{user: {id: 136622811}, body: $b, created_at: $t, updated_at: $t}]' > "$S/comments"; }
thread() { echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[{"id":"T1","path":"a.sh","line":7,"isResolved":false,"comments":{"nodes":[{"author":{"login":"coderabbitai"}}]}}]}}}}}' > "$S/threads"; }
set_to() { git config --local --unset himmel.coderabbit; git config --local --unset himmel.coderabbitRequired; [ -z "$1" ] || git config --local himmel.coderabbit "$1"; }
state() { cr_answer o r 42 abc123 | cut -d'|' -f"${1:-1}"; }
merge() { local rc=0 out; out="$(cr_merge_gate 42 o/r 2>/dev/null)" || rc=$?; printf 'rc %s %s' "$rc" "$out"; }
verdict() { local rc=0; cr_merge_gate 42 o/r > /dev/null 2>&1 || rc=$?; case "$rc" in 0) echo goes ;; 2) echo waits ;; *) echo "rc $rc" ;; esac; }
each() { local v out=""; for v in "" show hold hold-and-wait off; do set_to "$v"; out="$out $(verdict)"; done; echo "${out# }"; }

limit_text='> ## Review limit reached
> Enable usage-based reviews in Billing to review now. Otherwise, wait until the next included review is available.
> **Next included review available in 52 minutes.**'

echo "== every state, by status and by check run; verdicts for: not set, show, hold, hold-and-wait, off"
fresh; status success "Review completed"
is "reviewed (status)" "$(state) $(each)" "reviewed goes goes goes goes goes"
fresh; run completed success Finished
is "reviewed (check run)" "$(state) $(each)" "reviewed goes goes goes goes goes"
thread
is "an open finding holds only after a yes" "$(each)" "goes goes waits waits goes"
set_to show; has "and is shown after a no" "$(merge)" "1 unresolved CodeRabbit review thread(s) on PR #42 [a.sh:7]. It does not hold a merge here"
fresh; status pending "Review in progress" 10
is "still reviewing" "$(state) $(each)" "working goes goes waits waits goes"
fresh; run in_progress "" "Review in progress" 10
is "still reviewing (check run)" "$(state)" "working"
fresh; status success "Review rate limited"; comment "$limit_text"
is "limit used up" "$(state) $(each)" "limit goes goes goes waits goes"
is "the time is CodeRabbit's own" "$(state 2)" "$(jq -rn 'now - 600 + 3120 | strftime("%Y-%m-%dT%H:%MZ")')"
set_to hold; has "hold says that it went on without a review" "$(merge)" "NOTE: CodeRabbit has not reviewed commit abc123 of PR #42: its review limit is used up, by its own words until about"
set_to hold-and-wait; has "hold-and-wait says until when" "$(merge)" "The merge waits until then"
comment "$limit_text" 90
has "and when the time is over" "$(merge)" "That time is over"
fresh; run completed neutral "Review rate limited"
is "limit used up (check run)" "$(state)" "limit"
fresh; comment "$limit_text"
is "limit used up, said only in a comment" "$(state)" "limit"
fresh; status pending "Review in progress" 40
is "a review that never ends" "$(state) $(each)" "down goes goes goes waits goes"
fresh
is "no sign of it an hour after the push" "$(state) $(each)" "down goes goes goes waits goes"
set_to hold-and-wait; has "then the end is not known" "$(merge)" "with no known end"
ago 2 > "$S/opened"
is "no sign of it right after the push" "$(state)" "working"
fresh; echo 0 > "$S/seen"
is "not installed" "$(state) $(each)" "not-installed goes goes goes goes goes"
fresh; status success "Internal error occurred during review"
is "ended with an error" "$(state) $(each)" "failed goes goes goes waits goes"
fresh; run completed cancelled "Review cancelled"
is "stopped (check run)" "$(state)" "failed"
fresh; status success "Review skipped: 710 files exceed the limit of 300"
is "skipped, too large" "$(state) $(each)" "skipped goes goes goes goes goes"
set_to hold-and-wait; has "with its reason" "$(merge)" "it skipped this change: too many files. No answer will come, so the merge goes on without it."
fresh; run completed skipped "No files to review"
is "skipped, nothing to review" "$(state) $(each)" "skipped goes goes goes goes goes"
fresh; status success "Review skipped: automatic reviews are disabled"
is "skipped, but it can be asked" "$(state) $(each)" "skipped goes goes goes waits goes"
fresh; status success "Something new"
is "a wording nobody knows is no review" "$(state) $(each)" "skipped goes goes goes waits goes"
fresh; : > "$S/broken"
is "GitHub does not answer" "$(state) $(each)" "unreadable goes goes goes waits goes"
fresh; run completed success Finished 30 1; set_to hold
is "another app's check with the same name is not CodeRabbit" "$(state)" "down"

echo "== the setting"
fresh; thread; set_to ""
is "not set and no CodeRabbit here: no word about it" "$(merge)" "rc 0 "
has "and its threads are not read" "$(cat "$S/calls"; echo end)" "end"
is "no thread was read" "$(grep -c graphql "$S/calls")" 0
status success "Review completed"; set_to true
is "the older yes holds on a finding" "$(cr_hold_mode) $(verdict)" "hold waits"
git config --local himmel.coderabbitRequired true
is "the older duty waits for an answer" "$(cr_hold_mode)" "hold-and-wait"
set_to true; echo '{"panel":[{"slug":"coderabbit","mode":"hard"}]}' > "$tmp/local.json"
fresh; status success "Review rate limited"
is "the older row in the reviewer list waits too" "$(verdict)" "waits"
set_to hold
is "a new choice counts over the older row" "$(verdict)" "goes"
echo '{"panel":[{"slug":"coderabbit","drop":true}]}' > "$tmp/local.json"
fresh; status success "Review completed"; thread
set_to true; is "a dropped row stays dropped" "$(verdict)" "goes"
set_to hold; is "until the user chooses hold" "$(verdict)" "waits"
rm "$tmp/local.json"
set_to false; is "the older no" "$(cr_hold_mode) $(verdict)" "off goes"
set_to ture
is "a value nobody knows holds and names the command" "$(merge)" "rc 2 BLOCK: CodeRabbit: the setting himmel.coderabbit has a value Himmel does not know, so it cannot tell whether a merge waits for CodeRabbit. Set it: git config --local himmel.coderabbit show (or hold, hold-and-wait, off)."

echo "== the program"
prog="$here/../handover/code-review.sh"
now() { bash "$prog" settings | jq -r .coderabbit; }
set_to ""; is "not set is show" "$(now)" "show"
git config --local himmel.coderabbitRequired true
for v in hold hold-and-wait off show; do is "set $v" "$(bash "$prog" set coderabbit "$v" | jq -r .coderabbit) $(now)" "$v $v"; done
is "the older second setting is gone" "$(git config --local --get himmel.coderabbitRequired)" ""
is "an older word is refused" "$(bash "$prog" set coderabbit required 2>/dev/null; echo "rc $?")" "rc 2"
set_to true; is "the page shows an older yes as hold" "$(now)" "hold"
git config --local himmel.coderabbitRequired true; is "and the older duty as hold-and-wait" "$(now)" "hold-and-wait"
exit "$bad"
