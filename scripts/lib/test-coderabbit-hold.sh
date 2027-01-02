#!/usr/bin/env bash
# Promise: an open CodeRabbit comment holds the merge; when CodeRabbit gives no answer the merge check names the reason, and the merge waits only if the user set that.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)" || exit 1
# shellcheck source=fixture-tempdir.sh
. "$here/fixture-tempdir.sh" || exit 1
tmp="$(mktemp -d -t coderabbit-hold.XXXXXX)" || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" HIMMEL_POLICY_FOLLOWS_HOME=1 GH_READ_QUIET=1 S="$tmp/s"
export GH_READ_ENV_ROOT="$HOME" CRITICS_BASE_JSON="$tmp/critics.json" CRITICS_LOCAL_JSON="$tmp/local.json"
unset CR_PROFILE CR_APP CR_MERGE_GATE_OK CRITICS_JSON CR_REQUIRE_CROSS_MODEL HIMMEL_REPO GH_CMD HIMMEL_CONFIG_DIR HIMMEL_PROFILE CODERABBIT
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
  "api repos/o/r/commits/abc123/check-runs"*) [ ! -f "$S/runs-now" ] || { cat "$S/runs-now"; exit; }; file runs '{"check_runs":[]}' ;;
  "api repos/o/r/commits/abc123/check-suites"*) file suites '{"check_suites":[]}' ;;
  "api repos/o/r/commits/abc123"*) echo '{"commit":{"committer":{"date":"2027-01-01T00:00:00Z"}}}' ;;
  "api repos/o/r/commits/older/check-runs"*) file runs '{"check_runs":[]}' ;;
  "api repos/o/r/pulls?"*) echo older ;;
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
installed() { jq -n --arg t "$(ago 60)" '{check_suites: [{app: {id: 347564}, status: "queued", created_at: $t}]}' > "$S/suites"; }
conf="$HOME/.himmel/himmel.conf"
set_to() { rm -f "$conf"; [ -z "$1" ] || echo "CODERABBIT=$1" > "$conf"; }
older() { set_to ""; git config --local --unset himmel.coderabbit; git config --local --unset himmel.coderabbitRequired; [ -z "$1" ] || git config --local himmel.coderabbit "$1"; }
state() { cr_answer o r 42 abc123 | cut -d'|' -f"${1:-1}"; }
merge() { local rc=0 out; out="$(cr_merge_gate 42 o/r 2>/dev/null)" || rc=$?; printf 'rc %s %s' "$rc" "$out"; }
verdict() { local rc=0; cr_merge_gate 42 o/r > /dev/null 2>&1 || rc=$?; case "$rc" in 0) echo goes ;; 2) echo waits ;; *) echo "rc $rc" ;; esac; }
each() {
  local v
  for v in unset best-effort wait off; do ( HIMMEL_CONFIG_DIR="$tmp/conf-$v" verdict > "$tmp/says-$v" ) & done
  wait
  cat "$tmp/says-unset" "$tmp/says-best-effort" "$tmp/says-wait" "$tmp/says-off" | paste -sd ' ' -
}
for v in unset best-effort wait off; do mkdir "$tmp/conf-$v" || exit 1; [ "$v" = unset ] || echo "CODERABBIT=$v" > "$tmp/conf-$v/himmel.conf"; done

limit_text='> ## Review limit reached
> Enable usage-based reviews in Billing to review now. Otherwise, wait until the next included review is available.
> **Next included review available in 52 minutes.**'

echo "== every state, by status and by check run; verdicts for: not set, best-effort, wait, off"
fresh; status success "Review completed"
is "reviewed (status)" "$(state) $(each)" "reviewed goes goes goes goes"
fresh; run completed success Finished
is "reviewed (check run)" "$(state) $(each)" "reviewed goes goes goes goes"
thread
is "an open comment holds unless it is off" "$(each)" "waits waits waits goes"
set_to best-effort; has "and is named" "$(merge)" "BLOCK: 1 unresolved CodeRabbit review thread(s) on PR #42 [a.sh:7]"
fresh; status success "Review rate limited"; comment "$limit_text"; thread
is "an open comment holds also when the limit is used up" "$(each)" "waits waits waits goes"
fresh; status pending "Review in progress" 10
is "still reviewing" "$(state) $(each)" "working goes goes waits goes"
fresh; run in_progress "" "Review in progress" 10
is "still reviewing (check run)" "$(state)" "working"
fresh; status success "Review rate limited"; comment "$limit_text"
is "limit used up" "$(state) $(each)" "limit goes goes waits goes"
is "the time is CodeRabbit's own" "$(state 2)" "$(jq -r '.[0].updated_at | fromdateiso8601 + 3120 | strftime("%Y-%m-%dT%H:%MZ")' "$S/comments")"
set_to best-effort; has "best-effort says that it went on without a review" "$(merge)" "NOTE: CodeRabbit has not reviewed commit abc123 of PR #42: its review limit is used up, by its own words until about"
set_to wait; has "wait says until when" "$(merge)" "The merge waits until then"
comment "$limit_text" 90
said="$(merge)"
has "and when the time is over it still waits for a review" "$said" "rc 2 BLOCK:"
has "and says how to ask for one" "$said" "That time is over (review.coderabbit is wait). To ask it again: comment '@coderabbitai full review' on the PR."
fresh; run completed neutral "Review rate limited"
is "limit used up (check run)" "$(state)" "limit"
fresh; comment "$limit_text"
is "limit used up, said only in a comment" "$(state)" "limit"
fresh; status pending "Review in progress" 40
is "a review that never ends" "$(state) $(each)" "down goes goes waits goes"
fresh
is "no sign of it an hour after the push" "$(state) $(each)" "down goes goes waits goes"
set_to wait; has "then the end is not known" "$(merge)" "with no known end"
ago 2 > "$S/opened"
is "no sign of it right after the push" "$(state)" "working"
fresh; echo 0 > "$S/seen"
is "not installed" "$(state) $(each)" "not-installed goes goes goes goes"
echo '{"check_runs":[]}' > "$S/runs-now"; run completed success Finished
is "silent, and its check is on an earlier pull request" "$(state) $(each)" "down goes goes waits goes"
rm "$S/runs-now" "$S/runs"; installed
is "installed but silent, also where it never wrote a comment" "$(state) $(each)" "down goes goes waits goes"
set_to ""; has "not set: the reason is named where the app is installed" "$(merge)" "NOTE: CodeRabbit has not reviewed commit abc123 of PR #42: it does not answer"
comment "$limit_text"
has "also a limit said only in a comment" "$(merge)" "its review limit is used up"
fresh; status success "Internal error occurred during review"
is "ended with an error" "$(state) $(each)" "failed goes goes waits goes"
fresh; run completed cancelled "Review cancelled"
is "stopped (check run)" "$(state)" "failed"
fresh; status success "Review skipped: 710 files exceed the limit of 300"
is "skipped, too large" "$(state) $(each)" "skipped goes goes goes goes"
set_to wait; has "with its reason" "$(merge)" "it skipped this change: too many files. No answer will come, so the merge goes on without it."
fresh; run completed skipped "No files to review"
is "skipped, nothing to review" "$(state) $(each)" "skipped goes goes goes goes"
fresh; status success "Review skipped: automatic reviews are disabled"
is "skipped, but it can be asked" "$(state) $(each)" "skipped goes goes waits goes"
fresh; status success "Review skipped"; comment "No files to review. Too many files."
is "words in a comment alone do not end the waiting" "$(state) $(each)" "skipped goes goes waits goes"
fresh; jq -n '[range(100) | {context: "ci/\(.)", state: "success", creator: {id: 1, type: "Bot"}}]' > "$S/statuses"
is "its row may stand behind 100 others" "$(state) $(each)" "unreadable goes goes waits goes"
fresh; status success "Something new"
is "a wording nobody knows is no review" "$(state) $(each)" "skipped goes goes waits goes"
fresh; : > "$S/broken"
is "GitHub does not answer" "$(state) $(each)" "unreadable goes goes waits goes"
fresh; run completed success Finished 30 1
is "another app's check with the same name is not CodeRabbit" "$(state)" "down"

echo "== the setting"
fresh; set_to ""
is "not set and no CodeRabbit here: no word about it" "$(merge)" "rc 0 "
thread
is "not set: an open comment holds also without a review on the commit" "$(verdict)" "waits"
fresh; set_to wait; mkdir -p .himmel; echo CODERABBIT=off > .himmel/project.conf
is "the project's value counts over the computer's" "$(cr_hold_mode)" "off"
git worktree add -q "$tmp/wt" 2>/dev/null || { git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m start && git worktree add -q "$tmp/wt"; }
mkdir -p "$tmp/wt/.himmel"; echo CODERABBIT=best-effort > "$tmp/wt/.himmel/project.conf"
is "a worktree's own copy of the file does not count" "$(cr_hold_mode "$tmp/wt")" "off"
rm .himmel/project.conf
is "a value in the environment does not count" "$(CODERABBIT=off cr_hold_mode)" "wait"
set_to soon
is "a value nobody knows holds and names the command" "$(merge)" "rc 2 BLOCK: CodeRabbit: the setting review.coderabbit has a value Himmel does not know, so it cannot tell what you want. Set it: himmelctl config set review.coderabbit best-effort --layer project (or wait, or off)."

echo "== a comment to CodeRabbit goes out only where the project itself chose it"
asks() { if cr_app_chosen_here; then echo yes; else echo no; fi; }
set_to best-effort; is "a value for the whole computer" "$(asks)" no
echo CODERABBIT=best-effort > .himmel/project.conf; is "a value of the project" "$(asks)" yes
echo CODERABBIT=off > .himmel/project.conf; is "off in the project" "$(asks)" no
rm .himmel/project.conf; older true; is "the older yes of the project" "$(asks)" yes

echo "== the older settings"
fresh; status success "Review completed"; thread
is "the older yes" "$(cr_hold_mode) $(verdict)" "best-effort waits"
git config --local himmel.coderabbitRequired true
is "the older duty" "$(cr_hold_mode)" "wait"
set_to best-effort; is "a new choice counts over it" "$(cr_hold_mode)" "best-effort"
fresh; status success "Review rate limited"
is "also for the merge" "$(verdict)" "goes"
older true; echo '{"panel":[{"slug":"coderabbit","mode":"hard"}]}' > "$tmp/local.json"
is "the older row in the reviewer list waits too" "$(verdict)" "waits"
set_to best-effort
is "a new choice counts over the older row" "$(verdict)" "goes"
git config --local himmel.coderabbitRequired ture
is "and over an older value nobody knows" "$(verdict)" "goes"
git config --local --unset himmel.coderabbitRequired
echo '{"panel":[{"slug":"coderabbit","drop":true}]}' > "$tmp/local.json"
fresh; status success "Review completed"; thread
older true; is "a dropped row stays dropped" "$(verdict)" "goes"
set_to best-effort; is "until the user chooses" "$(verdict)" "waits"
rm "$tmp/local.json"
older false; is "the older no" "$(cr_hold_mode) $(verdict)" "off goes"
older ture; is "an older value nobody knows" "$(cr_hold_mode) $(verdict)" "broken waits"

echo "== the program"
prog="$here/../handover/code-review.sh"
now() { bash "$prog" settings | jq -r .coderabbit; }
older ""; is "not set is best-effort" "$(now)" "best-effort"
for v in wait off best-effort; do set_to "$v"; is "$v is shown" "$(now)" "$v"; done
has "the older way to set it names the new one" "$(bash "$prog" set coderabbit off 2>&1; echo "rc $?")" "himmelctl config set review.coderabbit best-effort|wait|off
rc 2"
exit "$bad"
