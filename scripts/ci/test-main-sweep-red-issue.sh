#!/usr/bin/env bash
# scripts/ci/test-main-sweep-red-issue.sh -- suite for
# scripts/ci/main-sweep-red-issue.sh.
#
# A stub `gh` on PATH serves canned answers from a per-case stub dir and logs
# every invocation, so each case asserts the issue mutations the script chose:
# open, update in place, no false close, and close ONLY after a later sweep
# actually ran (and passed) every job recorded as failed. No network, no auth.
#
# Usage: bash scripts/ci/test-main-sweep-red-issue.sh
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/scripts/ci/main-sweep-red-issue.sh"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }
has()   { if grepq "$2" -e "$1"; then ok "$3"; else bad "$3; log: $2"; fi; }
hasnt() { if grepq "$2" -e "$1"; then bad "$3; log: $2"; else ok "$3"; fi; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/main-sweep-red.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; mkdir -p "$BIN"

cat > "$BIN/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "gh $*" >> "$STUB/gh.log"
case "$*" in
  "api "*"/jobs"*)
    id="${2#*/runs/}"; id="${id%%/*}"
    if [ -e "$STUB/jobs-$id.tsv" ]; then cat "$STUB/jobs-$id.tsv"; else cat "$STUB/jobs.tsv" 2>/dev/null; fi ;;
  "api "*"/check-runs/"*"/annotations"*)
    [ -e "$STUB/ann_fail" ] && exit 1
    id="${2#*/check-runs/}"; id="${id%%/*}"
    if [ -e "$STUB/ann-$id.json" ]; then jq -r "$4" "$STUB/ann-$id.json"; else cat "$STUB/ann-$id" 2>/dev/null; fi ;;
  "api "*"/compare/"*)      cat "$STUB/range.txt" 2>/dev/null ;;
  "api "*"/workflows/ci.yml/runs"*"status=completed"*)
    [ -e "$STUB/newer_list_fail" ] && exit 1
    if [ -e "$STUB/newer-runs.json" ]; then
      f=""; prev=""
      for a in "$@"; do [ "$prev" = "--jq" ] && f="$a"; prev="$a"; done
      jq -r "$f" "$STUB/newer-runs.json"
    fi ;;
  "api "*"/workflows/ci.yml/runs"*)
    if [ -e "$STUB/runs.json" ]; then
      # Apply the caller's real --jq filter to a canned runs list (the filter is the unit under test).
      f=""; prev=""
      for a in "$@"; do [ "$prev" = "--jq" ] && f="$a"; prev="$a"; done
      jq -r "$f" "$STUB/runs.json"
    else
      cat "$STUB/lastgreen" 2>/dev/null
    fi ;;
  "api "*"/actions/runs?head_sha="*)
    f=""; prev=""
    for a in "$@"; do [ "$prev" = "--jq" ] && f="$a"; prev="$a"; done
    jq -r "$f" "$STUB/pushed.json" ;;
  "api "*"/actions/runs/"*) cat "$STUB/run.txt" ;;
  "issue list"*"--state closed"*) [ -e "$STUB/closed_list_fail" ] && exit 1; cat "$STUB/closed_issue" 2>/dev/null ;;
  "issue list"*)            [ -e "$STUB/list_fail" ] && exit 1; cat "$STUB/open_issue" 2>/dev/null ;;
  "issue edit"*)            [ -e "$STUB/edit_fail" ] && exit 1 ;;
  "issue view"*)
    [ -e "$STUB/view_fail" ] && exit 1
    if [ -e "$STUB/closed_body_$3" ]; then cat "$STUB/closed_body_$3"
    elif [ -e "$STUB/closed_issue" ] && [ "$3" = "$(head -n 1 "$STUB/closed_issue")" ]; then cat "$STUB/closed_body" 2>/dev/null
    else cat "$STUB/issue_body" 2>/dev/null; fi ;;
  "issue create"*|"issue comment"*|"issue close"*|"label create"*) : ;;
  *) echo "stub gh: unhandled: $*" >&2; exit 99 ;;
esac
exit 0
STUB
chmod +x "$BIN/gh"

newcase() {
  STUB="$TMP/$1"; mkdir -p "$STUB"; export STUB
  printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa failure https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
  printf '%s\n' "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" > "$STUB/lastgreen"
  printf '%s\n' "abc123456 feat(x): [ACME-1] one" "def123456 fix(y): [ACME-2] two" > "$STUB/range.txt"
  : > "$STUB/gh.log"
}
sweep() {
  out="$(PATH="$BIN:$PATH" GITHUB_REPOSITORY=o/r bash "$SCRIPT" 900 2>&1)"; rc=$?
  log="$(cat "$STUB/gh.log")"
}

tab="$(printf '\t')"

if [ -f "$SCRIPT" ] && bash -n "$SCRIPT"; then ok "syntax (bash -n)"; else bad "script missing or syntax error"; fi
PATH="$BIN:$PATH" bash "$SCRIPT" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then ok "no args -> exit 2"; else bad "no args exit=$rc (expected 2)"; fi

newcase red-open
printf 'success%sbun-suites (ubuntu-latest)\nfailure%slint\nfailure%sshell-unit-shard (ubuntu-latest, 3)\nfailure%sshell-unit (ubuntu-latest)\n' "$tab" "$tab" "$tab" "$tab" > "$STUB/jobs.tsv"
sweep
if [ "$rc" -eq 0 ]; then ok "red/no-issue exits 0"; else bad "red/no-issue exit=$rc; out: $out"; fi
has "gh issue create" "$log" "red/no-issue -> creates the issue"
has "--label main-red" "$log" "created with the main-red label"
hasnt "gh issue edit" "$log" "red/no-issue does not edit"
hasnt "gh issue close" "$log" "red never closes"
n_create="$(grep -c 'gh issue create' "$STUB/gh.log")"
if [ "$n_create" -eq 1 ]; then ok "exactly one issue created"; else bad "created $n_create issues"; fi
has "tested sha: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" "$out" "report names the tested sha"
has "since last green: bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" "$out" "report names the range since the last green sweep"
has "abc123456 feat(x)" "$out" "report lists the commits in the range"
has "failed: lint" "$out" "report lists a failed job"
has "failed: shell-unit (ubuntu-latest)" "$out" "the aggregator stands for the shards"
hasnt "failed: shell-unit-shard" "$out" "individual shard jobs are collapsed into the aggregator"
hasnt "failed: bun-suites" "$out" "a passing job is not reported failed"

newcase red-update
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '7\n' > "$STUB/open_issue"
printf 'old body\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
has "gh issue edit 7" "$log" "red/existing -> edits #7 in place"
has "gh issue comment 7" "$log" "red/existing -> adds a still-red comment"
hasnt "gh issue create" "$log" "red/existing never opens a duplicate"
hasnt "gh issue close" "$log" "red/existing never closes"

newcase green-close
printf 'success%slint\nsuccess%sshell-unit (ubuntu-latest)\n' "$tab" "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'body\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
has "gh issue comment 7" "$log" "green after a passing rerun -> comments"
has "gh issue close 7" "$log" "green sweep that ran the failed job -> closes #7"

newcase green-no-close-skipped
printf 'success%sshell-unit (ubuntu-latest)\nskipped%slint\n' "$tab" "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'body\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
hasnt "gh issue close" "$log" "green sweep where the failed job was SKIPPED does not close"
newcase green-no-close-absent
printf 'success%sshell-unit (ubuntu-latest)\n' "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'body\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
hasnt "gh issue close" "$log" "green sweep where the failed job is ABSENT does not close"
newcase green-no-close-cancelled
printf 'cancelled%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa cancelled https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'body\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
hasnt "gh issue close" "$log" "cancelled job does not close"
hasnt "gh issue create" "$log" "cancelled job does not open a new issue"

newcase green-no-marker
printf 'success%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'a hand-written issue\n' > "$STUB/issue_body"
sweep
hasnt "gh issue close" "$log" "issue with no recorded failed set is never auto-closed"

newcase empty-run
: > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa cancelled https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'body\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
if [ "$rc" -eq 0 ]; then ok "0-job run exits 0"; else bad "0-job run exit=$rc"; fi
hasnt "gh issue \(create\|edit\|comment\|close\)" "$log" "0-job run makes no issue mutation"

newcase partial
printf 'success%slint\nfailure%ssecret-scan\n' "$tab" "$tab" > "$STUB/jobs.tsv"
printf '7\n' > "$STUB/open_issue"
printf 'body\n<!-- main-red-failed: lint -->\n<!-- main-red-failed: leak-classes -->\n' > "$STUB/issue_body"
sweep
has "failed: secret-scan" "$out" "new failure joins the set"
has "failed: leak-classes" "$out" "a recorded job that did not run stays in the set"
hasnt "failed: lint" "$out" "a recorded job that now passed leaves the set"

newcase lookup-fail
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
: > "$STUB/list_fail"
sweep
if [ "$rc" -eq 1 ]; then ok "red + lookup failure -> exit 1"; else bad "red + lookup failure exit=$rc"; fi
hasnt "gh issue create" "$log" "lookup failure never opens a duplicate"

newcase no-lastgreen
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
: > "$STUB/lastgreen"
sweep
has "gh issue create" "$log" "no earlier green sweep -> still opens the issue"
has "since last green: unknown" "$out" "range is reported unknown, not invented"

if command -v jq >/dev/null 2>&1; then
  newcase earlier-green
  printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
  printf '%s\n' '{"workflow_runs":[{"id":950,"head_sha":"cccccccccccccccccccccccccccccccccccccccc"},{"id":800,"head_sha":"dddddddddddddddddddddddddddddddddddddddd"}]}' > "$STUB/runs.json"
  sweep
  has "since last green: dddddddddddddddddddddddddddddddddddddddd" "$out" "range anchors on the newest green sweep before the reported run"
  if grep -q 'cccccccccccccccccccccccccccccccccccccccc' <<< "$out"; then bad "range anchored on a NEWER green sweep (950 > 900)"; else ok "a newer green sweep is never the range anchor"; fi
else
  ok "SKIP earlier-green case (jq not installed)"
fi

newcase cancelled-run
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa cancelled https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf 'cancelled%sshell-unit%s11\ncancelled%slint%s12\ncancelled%sdoc-invariants%s13\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" > "$STUB/jobs.tsv"
sweep
if [ "$rc" -eq 0 ]; then ok "a cancelled run exits 0"; else bad "a cancelled run exits $rc: $out"; fi
hasnt "issue create" "$log" "a cancelled run with a failed aggregator opens no issue"
hasnt "issue edit" "$log" "a cancelled run edits no issue"
hasnt "issue comment" "$log" "a cancelled run comments on no issue"
hasnt "issue close" "$log" "a cancelled run closes no issue"
hasnt "issue list" "$log" "a cancelled run does not even look up the issue"

newcase failfast-red
printf 'failure%sshell-unit-shard (ubuntu-latest, 3)\ncancelled%sshell-unit-shard (ubuntu-latest, 4)\ncancelled%sshell-unit-shard (ubuntu-latest, 5)\nfailure%sshell-unit (ubuntu-latest)\n' "$tab" "$tab" "$tab" "$tab" > "$STUB/jobs.tsv"
sweep
if [ "$rc" -eq 0 ]; then ok "fail-fast red run exits 0"; else bad "fail-fast red run exits $rc: $out"; fi
has "gh issue create" "$log" "a failed run with cancelled sibling shards opens the issue"
has "failed: shell-unit (ubuntu-latest)" "$out" "the aggregator is reported failed"
hasnt "failed: shell-unit-shard (ubuntu-latest, 4)" "$out" "a cancelled sibling is not reported as the failure"

newcase timeout-cancelled-run
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa cancelled https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf 'cancelled%sshell-unit-shard (ubuntu-latest, 2)%s21\nfailure%sshell-unit (ubuntu-latest)%s22\ncancelled%slint%s23\ncancelled%sdoc-invariants%s24\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" > "$STUB/jobs.tsv"
printf 'The job running on runner X has exceeded the maximum execution time of 25 minutes.\n' > "$STUB/ann-23"
sweep
if [ "$rc" -eq 0 ]; then ok "timed-out cancelled run exits 0"; else bad "timed-out cancelled run exits $rc: $out"; fi
has "gh issue create" "$log" "a cancelled run with a timed-out job and failed aggregator opens the issue"
hasnt "failed: shell-unit" "$out" "an aggregate failed only by a cancelled shard is not reported"
has "failed: lint" "$out" "a timed-out non-shard job is reported failed"
hasnt "failed: doc-invariants" "$out" "a plain cancelled job (no timeout note) is not reported failed"

if command -v jq >/dev/null 2>&1; then
  newcase cron-anchor
  printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
  printf '%s\n' '{"workflow_runs":[{"id":850,"event":"pull_request","head_sha":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"},{"id":800,"event":"schedule","head_sha":"dddddddddddddddddddddddddddddddddddddddd"}]}' > "$STUB/runs.json"
  sweep
  has "since last green: dddddddddddddddddddddddddddddddddddddddd" "$out" "range anchors on the newest earlier cron run, not a PR run"
  hasnt "event=push" "$log" "the range lookup no longer filters on event=push"
else
  ok "SKIP cron-anchor case (jq not installed)"
fi

newcase nightly-only-jobs
printf 'failure%sshell-unit (macos-latest)\nfailure%sbun-suites (macos-latest)\nfailure%sguard-corpus-full\nsuccess%sshell-unit (ubuntu-latest)\n' "$tab" "$tab" "$tab" "$tab" > "$STUB/jobs.tsv"
sweep
if [ "$rc" -eq 0 ]; then ok "nightly-only reds exit 0"; else bad "nightly-only reds exit=$rc; out: $out"; fi
hasnt "gh issue create" "$log" "a red macOS worker / guard-corpus-full opens no main-red issue"

newcase nightly-red
printf 'success%sbun-suites (macos-latest)\nsuccess%sguard-corpus-full\nfailure%sshell-unit (ubuntu-latest)\n' "$tab" "$tab" "$tab" > "$STUB/jobs.tsv"
sweep
if [ "$rc" -eq 0 ]; then ok "red nightly exits 0"; else bad "red nightly exit=$rc; out: $out"; fi
hasnt "gh issue create" "$log" "a red nightly (tier=all shell-unit) opens no main-red issue"

newcase nightly-green-open
printf 'success%sguard-corpus-full\nsuccess%sshell-unit (ubuntu-latest)\nsuccess%slint\n' "$tab" "$tab" "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'old body\n<!-- main-red-failed: shell-unit (ubuntu-latest) -->\n' > "$STUB/issue_body"
sweep
hasnt "gh issue close" "$log" "a green nightly never closes an open main-red issue"
hasnt "gh issue comment" "$log" "a green nightly never touches the issue"

newcase nightly-red-open
printf 'failure%sshell-unit (ubuntu-latest)\nsuccess%sguard-corpus-full\n' "$tab" "$tab" > "$STUB/jobs.tsv"
printf '7\n' > "$STUB/open_issue"
printf 'old body\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
hasnt "gh issue edit" "$log" "a red nightly does not refresh an open issue"

newcase sweep-skipped-corpus
printf 'skipped%sguard-corpus-full\nfailure%sshell-unit (ubuntu-latest)\n' "$tab" "$tab" > "$STUB/jobs.tsv"
sweep
has "gh issue create" "$log" "a red sweep with a skipped guard-corpus-full still opens the issue"
has "main-red-run: 900" "$out" "the report records the run id marker"

newcase order-older-green
printf 'success%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'old body\n<!-- main-red-run: 950 -->\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
hasnt "gh issue close" "$log" "an older green run does not close a newer red"
hasnt "gh issue comment" "$log" "an older run does not touch the issue"

newcase order-older-red
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '7\n' > "$STUB/open_issue"
printf 'old body\n<!-- main-red-run: 950 -->\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
hasnt "gh issue edit" "$log" "an older red run does not overwrite a newer report"

newcase order-newer-green
printf 'success%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'old body\n<!-- main-red-run: 800 -->\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
has "gh issue close 7" "$log" "a newer green run closes the older red"

newcase closed-newer-green
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '6\n' > "$STUB/closed_issue"
printf 'old body\n<!-- main-red-run: 800 -->\n<!-- main-red-failed: lint -->\n\n<!-- main-red-closed-run: 950 -->\n' > "$STUB/closed_body"
sweep
if [ "$rc" -eq 0 ]; then ok "older red after a newer close exits 0"; else bad "older red after a newer close exit=$rc; out: $out"; fi
hasnt "gh issue create" "$log" "an older red run does not reopen a report a newer green closed"

newcase closed-older-green
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '6\n' > "$STUB/closed_issue"
printf 'old body\n<!-- main-red-run: 700 -->\n<!-- main-red-closed-run: 800 -->\n' > "$STUB/closed_body"
sweep
has "gh issue create" "$log" "a red run newer than the closing run still opens the issue"

newcase closed-by-hand-newer
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '6\n' > "$STUB/closed_issue"
printf 'body\n<!-- main-red-run: 950 -->\n<!-- main-red-failed: lint -->\n' > "$STUB/closed_body"
sweep
hasnt "gh issue create" "$log" "an older red run does not reopen over a hand-closed newer report"

newcase closed-real-premarker
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '2262\n' > "$STUB/closed_issue"
cat > "$STUB/closed_body" <<'REAL'
**Automated main-red report** -- maintained in place by main-sweep-red.yml. Do not open duplicates; this issue is refreshed each completed push-to-main sweep and is closed automatically only after a later sweep runs and passes every job listed below.

Policy (CI red triage): a green merge followed by a red main means **fix main**. Find the owning PR from the range below and bisect by the failed jobs.

- tested sha: f343c0e266336aee395f2612d8f62ca3b927528f
- sweep: https://github.com/yotamleo/Himmel/actions/runs/37964772913
- last red sweep: 2026-10-09 18:25 UTC
- since last green: a1c73a992bd541e611a63ae8d639748ffc30d651

Failed jobs (still unresolved):
- failed: shell-unit (ubuntu-latest)

<!-- main-red-failed: shell-unit (ubuntu-latest) -->
REAL
sweep
has "gh issue create" "$log" "a pre-marker closed report does not block a new red"

newcase closed-lookup-fail
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
: > "$STUB/closed_list_fail"
sweep
if [ "$rc" -eq 1 ]; then ok "red + closed lookup failure -> exit 1"; else bad "red + closed lookup failure exit=$rc"; fi
hasnt "gh issue create" "$log" "closed lookup failure never opens a report"

newcase close-records-run
printf 'success%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'body\n<!-- main-red-run: 800 -->\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
has "main-red-closed-run: 900" "$out" "the close records the closing run id in the body"
has "gh issue edit 7" "$log" "the close edits the body"
has "gh issue close 7" "$log" "the close still closes"

newcase closed-two-order-differs
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '9\n6\n' > "$STUB/closed_issue"
printf 'b\n<!-- main-red-run: 700 -->\n<!-- main-red-closed-run: 750 -->\n' > "$STUB/closed_body_9"
printf 'b\n<!-- main-red-run: 800 -->\n<!-- main-red-closed-run: 950 -->\n' > "$STUB/closed_body_6"
sweep
hasnt "gh issue create" "$log" "the highest marker across closed reports wins, not the newest-created"

newcase closed-two-all-older
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '9\n6\n' > "$STUB/closed_issue"
printf 'b\n<!-- main-red-closed-run: 750 -->\n' > "$STUB/closed_body_9"
printf 'b\n<!-- main-red-closed-run: 800 -->\n' > "$STUB/closed_body_6"
sweep
has "gh issue create" "$log" "every closed report older than this run still opens the issue"

newcase open-stamped-newer
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '7\n' > "$STUB/open_issue"
printf 'old body\n<!-- main-red-run: 800 -->\n<!-- main-red-failed: lint -->\n\n<!-- main-red-closed-run: 950 -->\n' > "$STUB/issue_body"
sweep
hasnt "gh issue edit" "$log" "an older red run does not overwrite an open issue stamped by a newer green close"

newcase order-equal-red
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '7\n' > "$STUB/open_issue"
printf 'old body\n<!-- main-red-run: 900 -->\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
has "gh issue edit 7" "$log" "a re-run of the same run id refreshes the issue"

newcase order-equal-green
printf 'success%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'old body\n<!-- main-red-run: 900 -->\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
has "gh issue close 7" "$log" "a green re-run of the same run id still closes"

if command -v jq >/dev/null 2>&1; then
  newcase newer-push-green
  printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
  printf '%s\n' '{"workflow_runs":[{"id":960,"event":"push","conclusion":"cancelled"},{"id":950,"event":"push","conclusion":"success"}]}' > "$STUB/newer-runs.json"
  printf 'success\tlint\n' > "$STUB/jobs-950.tsv"
  sweep
  has "superseded: the newer sweep 950" "$out" "a newer green push run supersedes an older red run"
  hasnt "actions/runs/960" "$log" "a cancelled waiting push run is not read"
else
  ok "SKIP newer-push case (jq not installed)"
fi

first_red() {
  newcase "$1"
  printf 'success%sbun-suites (ubuntu-latest)\nfailure%slint\nfailure%sshell-unit-shard (ubuntu-latest, 3)\nfailure%sshell-unit (ubuntu-latest)\n' "$tab" "$tab" "$tab" "$tab" > "$STUB/jobs.tsv"
  sweep
  has "gh issue create" "$log" "$1: the first attempt opens the issue"
  printf '%s\n' "$out" | sed '/^main-sweep-red-issue: /d' > "$STUB/issue_body"
  has "^<!-- main-red-failed: lint -->\$" "$(cat "$STUB/issue_body")" "$1: the issue body is the text the first call wrote"
  printf '7\n' > "$STUB/open_issue"
  : > "$STUB/gh.log"
}

first_red second-attempt-green
printf 'success%sbun-suites (ubuntu-latest)\nsuccess%slint\nsuccess%sshell-unit-shard (ubuntu-latest, 3)\nsuccess%sshell-unit (ubuntu-latest)\n' "$tab" "$tab" "$tab" "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
sweep
has "gh issue close 7" "$log" "S1: a green second attempt closes the issue with the text the first call wrote"
hasnt "gh issue create" "$log" "S1: a green second attempt opens no issue"

first_red second-attempt-red
printf 'success%sbun-suites (ubuntu-latest)\nsuccess%slint\nfailure%sshell-unit-shard (ubuntu-latest, 3)\nfailure%sshell-unit (ubuntu-latest)\n' "$tab" "$tab" "$tab" "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa failure https://github.com/o/r/actions/runs/900/attempts/2" > "$STUB/run.txt"
sweep
has "gh issue edit 7" "$log" "S2: a red second attempt refreshes the issue"
has "failed: shell-unit (ubuntu-latest)" "$out" "S2: the job that failed again stays in the issue"
hasnt "failed: lint" "$out" "S2: the job that passed the second time leaves the issue"
hasnt "gh issue create" "$log" "S2: a red second attempt opens no second issue"
hasnt "gh issue close" "$log" "S2: a red second attempt leaves the issue open"

newcase wide-open-newer
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '7\n' > "$STUB/open_issue"
printf 'old body\n<!-- main-red-run: 1000 -->\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
hasnt "gh issue edit" "$log" "open guard compares numerically: run 1000 is newer than 900"
if [ "$rc" -eq 0 ]; then ok "wide-open-newer stands down with exit 0"; else bad "wide-open-newer exit=$rc; out: $out"; fi
has "ignoring this older run" "$out" "wide-open-newer says it stood down"

newcase wide-open-sort
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '7\n' > "$STUB/open_issue"
printf 'old body\n<!-- main-red-run: 1000 -->\n<!-- main-red-failed: lint -->\n\n<!-- main-red-closed-run: 99 -->\n' > "$STUB/issue_body"
sweep
hasnt "gh issue edit" "$log" "open guard takes the numeric max of its markers (1000 over 99)"
if [ "$rc" -eq 0 ]; then ok "wide-open-sort stands down with exit 0"; else bad "wide-open-sort exit=$rc; out: $out"; fi
has "ignoring this older run" "$out" "wide-open-sort says it stood down"

newcase wide-closed-newer
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '6\n' > "$STUB/closed_issue"
printf 'b\n<!-- main-red-closed-run: 1000 -->\n' > "$STUB/closed_body"
sweep
hasnt "gh issue create" "$log" "closed guard compares numerically: run 1000 is newer than 900"
if [ "$rc" -eq 0 ]; then ok "wide-closed-newer stands down with exit 0"; else bad "wide-closed-newer exit=$rc; out: $out"; fi
has "ignoring this older red run" "$out" "wide-closed-newer says it stood down"

newcase wide-closed-sort
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '6\n' > "$STUB/closed_issue"
printf 'b\n<!-- main-red-run: 1000 -->\n<!-- main-red-closed-run: 99 -->\n' > "$STUB/closed_body"
sweep
hasnt "gh issue create" "$log" "closed guard takes the numeric max of one report's markers"
if [ "$rc" -eq 0 ]; then ok "wide-closed-sort stands down with exit 0"; else bad "wide-closed-sort exit=$rc; out: $out"; fi
has "ignoring this older red run" "$out" "wide-closed-sort says it stood down"

newcase wide-closed-max
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '9\n6\n' > "$STUB/closed_issue"
printf 'b\n<!-- main-red-closed-run: 1000 -->\n' > "$STUB/closed_body_9"
printf 'b\n<!-- main-red-closed-run: 99 -->\n' > "$STUB/closed_body_6"
sweep
hasnt "gh issue create" "$log" "the running maximum across closed reports is numeric (1000 survives 99)"
if [ "$rc" -eq 0 ]; then ok "wide-closed-max stands down with exit 0"; else bad "wide-closed-max exit=$rc; out: $out"; fi
has "ignoring this older red run" "$out" "wide-closed-max says it stood down"

newcase closed-equal-red
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '6\n' > "$STUB/closed_issue"
printf 'b\n<!-- main-red-closed-run: 900 -->\n' > "$STUB/closed_body"
sweep
has "gh issue create" "$log" "a closed report stamped by the same run id does not block its red re-run"

newcase close-stamp-edit-fails
printf 'success%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'body\n<!-- main-red-run: 800 -->\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
: > "$STUB/edit_fail"
sweep
if [ "$rc" -eq 1 ]; then ok "a failed closing-run stamp exits 1"; else bad "failed stamp exit=$rc; out: $out"; fi
hasnt "gh issue close" "$log" "a failed closing-run stamp never closes the issue"
hasnt "gh issue comment" "$log" "a failed closing-run stamp posts no green comment"

newcase closed-view-fails
printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '6\n' > "$STUB/closed_issue"
printf 'b\n<!-- main-red-closed-run: 700 -->\n' > "$STUB/closed_body"
: > "$STUB/view_fail"
sweep
if [ "$rc" -eq 1 ]; then ok "a failed closed-issue read exits 1"; else bad "failed closed read exit=$rc; out: $out"; fi
hasnt "gh issue create" "$log" "a failed closed-issue read never opens a report"

newcase close-order
printf 'success%slint\n' "$tab" > "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'body\n<!-- main-red-run: 800 -->\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
sweep
edit_ln="$(grep -n '^gh issue edit 7' "$STUB/gh.log" | head -n 1 | cut -d: -f1)"
close_ln="$(grep -n '^gh issue close 7' "$STUB/gh.log" | head -n 1 | cut -d: -f1)"
if [ -n "$edit_ln" ] && [ -n "$close_ln" ] && [ "$edit_ln" -lt "$close_ln" ]; then ok "the closing-run stamp edit precedes the close"; else bad "edit line '$edit_ln' not before close line '$close_ln'"; fi

FIX="$ROOT/scripts/ci/test-main-sweep-red-fixtures"
PUSH_FIX="$FIX/run-38014176513-push-cancelled-shards.tsv"
DISPATCH_FIX="$FIX/run-38031316100-dispatch-green.tsv"

newcase cancelled-shards-not-red
cp "$PUSH_FIX" "$STUB/jobs.tsv"
sweep
hasnt "gh issue create" "$log" "an aggregate failed only by cancelled shards opens no report"
hasnt "failed: shell-unit" "$out" "a cancelled-shard aggregate failure is not recorded as failed"

newcase red-shard-aggregate-red
sed 's/^cancelled\(\tshell-unit-shard (ubuntu-latest, 3)\)$/failure\1/' "$PUSH_FIX" > "$STUB/jobs.tsv"
sweep
has "gh issue create" "$log" "a failed shard + failed aggregate is still red"
has "failed: shell-unit (ubuntu-latest)" "$out" "the aggregate is recorded when a shard really failed"

newcase red-shards-say-why
printf 'failure%sshell-unit-shard (ubuntu-latest, 3)%s51\nfailure%sshell-unit-shard (ubuntu-latest, 4)%s52\nfailure%sshell-unit (ubuntu-latest)\n' "$tab" "$tab" "$tab" "$tab" "$tab" > "$STUB/jobs.tsv"
printf '%s\n' '[{"title":"","message":"Process completed with exit code 1."},{"title":"Failed suites","message":"scripts/test-a.sh (rc=1);scripts/test-b.sh (rc=2)"}]' > "$STUB/ann-51.json"
printf '%s\n' '[{"title":"Shard ran out of time","message":"still running: scripts/test-c.sh (900s); never ran: 2 suite(s), named in the log"}]' > "$STUB/ann-52.json"
sweep
has "^- shell-unit-shard (ubuntu-latest, 3): Failed suites: scripts/test-a.sh (rc=1);scripts/test-b.sh (rc=2)$" "$out" "the report names the failed suites"
has "^- shell-unit-shard (ubuntu-latest, 4): Shard ran out of time: still running: scripts/test-c.sh (900s)" "$out" "the report tells a shard that ran out of time from a failed suite"
hasnt "Process completed" "$out" "the report leaves GitHub's own note out"
hasnt "main-red-failed: shell-unit-shard" "$out" "a shard's note is not a recorded job"

newcase timed-out-shard-aggregate-red
awk -F'\t' -v OFS='\t' '$2=="shell-unit-shard (ubuntu-latest, 3)"{print $1,$2,"4242";next}{print}' "$PUSH_FIX" > "$STUB/jobs.tsv"
printf 'The job running on runner X has exceeded the maximum execution time of 30 minutes.\n' > "$STUB/ann-4242"
sweep
has "gh issue create" "$log" "a timed-out shard keeps the aggregate failure red"
has "failed: shell-unit (ubuntu-latest)" "$out" "the aggregate is recorded when a shard timed out"

newcase timed-out-aggregate-red
awk -F'\t' -v OFS='\t' '$2=="shell-unit (ubuntu-latest)"{print "cancelled",$2,"4545";next}{print}' "$PUSH_FIX" > "$STUB/jobs.tsv"
printf 'The job running on runner X has exceeded the maximum execution time of 30 minutes.\n' > "$STUB/ann-4545"
sweep
has "gh issue create" "$log" "a timed-out aggregate is red whatever its shards did"
has "failed: shell-unit (ubuntu-latest)" "$out" "the aggregate is recorded when it timed out itself"

newcase unreadable-annotation-shard-aggregate-red
awk -F'\t' -v OFS='\t' '$2=="shell-unit-shard (ubuntu-latest, 3)"{print $1,$2,"4343";next}{print}' "$PUSH_FIX" > "$STUB/jobs.tsv"
: > "$STUB/ann_fail"
sweep
has "gh issue create" "$log" "an unreadable shard annotation keeps the aggregate failure red"
has "failed: shell-unit (ubuntu-latest)" "$out" "the aggregate is recorded when a shard annotation was unreadable"

newcase push-aggregate-closes-on-dispatch
cp "$DISPATCH_FIX" "$STUB/jobs.tsv"
printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
printf '7\n' > "$STUB/open_issue"
printf 'body\n<!-- main-red-run: 800 -->\n<!-- main-red-failed: shell-unit (ubuntu-latest) -->\n' > "$STUB/issue_body"
sweep
has "gh issue close 7" "$log" "a report recorded from the push aggregate closes on a green dispatch run"

newcase dispatch-aggregate-red-name
sed 's/^success\(\tshell-unit-shard (ubuntu-latest, 3)\)$/failure\1/; s/^success\(\tshell-unit (dispatch verify) (ubuntu-latest)\)$/failure\1/' "$DISPATCH_FIX" > "$STUB/jobs.tsv"
sweep
has "failed: shell-unit (ubuntu-latest)" "$out" "a dispatch aggregate failure is recorded under the event-independent name"
hasnt "dispatch verify" "$out" "the report never names the event-dependent aggregate"

newcase one-green-shard-aggregate-red
awk -F'\t' -v OFS='\t' '$2=="shell-unit-shard (ubuntu-latest, 3)"{print "success",$2;next}{print}' "$PUSH_FIX" > "$STUB/jobs.tsv"
sweep
has "gh issue create" "$log" "one green shard + cancelled rest + failed aggregate stays red"
has "failed: shell-unit (ubuntu-latest)" "$out" "the aggregate is recorded when one shard finished green"

newcase dispatch-verify-other-job-kept
printf 'failure%slint (dispatch verify)\n' "$tab" > "$STUB/jobs.tsv"
sweep
has "failed: lint (dispatch verify)" "$out" "a non-aggregate job named '(dispatch verify)' is not rewritten"

newcase dispatch-aggregate-macos-kept
printf 'failure%sshell-unit (dispatch verify) (macos-latest)\n' "$tab" > "$STUB/jobs.tsv"
sweep
has "failed: shell-unit (macos-latest)" "$out" "the dispatch aggregate keeps its macos-latest OS"
hasnt "dispatch verify" "$out" "the macos aggregate is reported without the dispatch suffix"

if command -v jq >/dev/null 2>&1; then
  NEWER='{"workflow_runs":[{"id":950,"event":"workflow_dispatch"},{"id":800,"event":"schedule"}]}'

  newcase stale-red-newer-green
  printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
  printf '%s\n' "$NEWER" > "$STUB/newer-runs.json"
  printf 'success%slint\nsuccess%sshell-unit (ubuntu-latest)\n' "$tab" "$tab" > "$STUB/jobs-950.tsv"
  sweep
  if [ "$rc" -eq 0 ]; then ok "stale red exits 0"; else bad "stale red exit=$rc; out: $out"; fi
  hasnt "gh issue \(create\|edit\|comment\|close\)" "$log" "an older red run with a newer all-green sweep and no open issue writes nothing"
  has "newer sweep 950 passed every job" "$out" "the stale red names the superseding sweep"

  newcase stale-red-newer-green-open
  printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
  printf '7\n' > "$STUB/open_issue"
  printf 'old body\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
  printf '%s\n' "$NEWER" > "$STUB/newer-runs.json"
  printf 'success%slint\n' "$tab" > "$STUB/jobs-950.tsv"
  sweep
  hasnt "gh issue \(create\|edit\|comment\|close\)" "$log" "a stale red run does not refresh an open issue either"

  newcase stale-red-newer-also-red
  printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
  printf '%s\n' "$NEWER" > "$STUB/newer-runs.json"
  printf 'failure%slint\n' "$tab" > "$STUB/jobs-950.tsv"
  sweep
  has "gh issue create" "$log" "a newer sweep that also failed the job still opens the issue"

  newcase stale-red-newer-partial
  printf 'failure%slint\nfailure%ssecret-scan\n' "$tab" "$tab" > "$STUB/jobs.tsv"
  printf '%s\n' "$NEWER" > "$STUB/newer-runs.json"
  printf 'success%slint\n' "$tab" > "$STUB/jobs-950.tsv"
  sweep
  has "gh issue create" "$log" "a newer sweep that did not run every failed job still opens the issue"

  newcase stale-red-newer-nightly
  printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
  printf '%s\n' "$NEWER" > "$STUB/newer-runs.json"
  printf 'success%slint\nsuccess%sguard-corpus-full\n' "$tab" "$tab" > "$STUB/jobs-950.tsv"
  sweep
  has "gh issue create" "$log" "a newer green nightly does not supersede a red fast sweep"

  newcase stale-red-newer-pr-run
  printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
  printf '%s\n' '{"workflow_runs":[{"id":950,"event":"pull_request"},{"id":800,"event":"schedule"}]}' > "$STUB/newer-runs.json"
  printf 'success%slint\n' "$tab" > "$STUB/jobs-950.tsv"
  sweep
  has "gh issue create" "$log" "a newer green pull_request run does not supersede a red sweep"

  newcase stale-red-only-older-green
  printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
  printf '%s\n' '{"workflow_runs":[{"id":800,"event":"schedule"},{"id":700,"event":"workflow_dispatch"}]}' > "$STUB/newer-runs.json"
  printf 'success%slint\n' "$tab" > "$STUB/jobs-800.tsv"
  printf 'success%slint\n' "$tab" > "$STUB/jobs-700.tsv"
  sweep
  has "gh issue create" "$log" "an older green sweep never supersedes a newer red run"

  newcase stale-red-lookup-fails
  printf 'failure%slint\n' "$tab" > "$STUB/jobs.tsv"
  printf '%s\n' "$NEWER" > "$STUB/newer-runs.json"
  printf 'success%slint\n' "$tab" > "$STUB/jobs-950.tsv"
  : > "$STUB/newer_list_fail"
  sweep
  has "gh issue create" "$log" "a failed newer-run lookup still reports the red"
else
  ok "SKIP stale-red cases (jq not installed)"
fi

RAW_BWK="needs.ci-quick.outputs.bwk-awk-mktemp-gate != 'pass' && 'bwk-awk-mktemp-gate' || 'bwk-awk-mktemp-gate (deferred)'"
RAW_JIRA="needs.ci-quick.outputs.jira-cli-smoke != 'pass' && 'jira-cli-smoke' || 'jira-cli-smoke (deferred)'"
deferred_case() {
  newcase "$1"
  printf '%s\tci-quick\n%s\t%s\n%s\t%s\n' "$2" "$3" "$RAW_BWK" "$3" "$RAW_JIRA" > "$STUB/jobs.tsv"
  printf '7\n' > "$STUB/open_issue"
  printf 'body\n<!-- main-red-failed: bwk-awk-mktemp-gate -->\n<!-- main-red-failed: jira-cli-smoke -->\n' > "$STUB/issue_body"
  sweep
}

deferred_case deferred-skipped-close success skipped
has "gh issue close 7" "$log" "skipped deferred sentinels with a green ci-quick -> closes #7"

deferred_case deferred-skipped-no-quick skipped skipped
hasnt "gh issue close" "$log" "skipped sentinels without a passing ci-quick never close"

for c in failure cancelled timed_out; do
  deferred_case "deferred-$c" success "$c"
  hasnt "gh issue close" "$log" "a $c raw-name sentinel never closes"
done
deferred_case deferred-failure-name success failure
has "failed: bwk-awk-mktemp-gate\$" "$out" "a failed raw-name sentinel is recorded under its static name (bwk)"
has "failed: jira-cli-smoke\$" "$out" "a failed raw-name sentinel is recorded under its static name (jira)"

if command -v jq >/dev/null 2>&1; then
  newcase stale-red-newer-deferred
  printf 'failure%sjira-cli-smoke\n' "$tab" > "$STUB/jobs.tsv"
  printf '%s\n' '{"workflow_runs":[{"id":950,"event":"schedule"}]}' > "$STUB/newer-runs.json"
  printf 'success%sci-quick\nskipped%s%s\n' "$tab" "$tab" "$RAW_JIRA" > "$STUB/jobs-950.tsv"
  sweep
  has "newer sweep 950 passed every job" "$out" "a newer sweep's skipped sentinel with a green ci-quick supersedes"
fi

REFUSED="GitHub refuses .github/workflows/ci.yml"
SHA_P=cccccccccccccccccccccccccccccccccccccccc
printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN/sleep"; chmod +x "$BIN/sleep"
refused() {
  out="$(PATH="$BIN:$PATH" GITHUB_REPOSITORY=o/r bash "$SCRIPT" --refused "$SHA_P" 2>&1)"; rc=$?
  log="$(cat "$STUB/gh.log")"
}

if command -v jq >/dev/null 2>&1; then
  newcase refused-open
  printf '%s\n' '{"workflow_runs":[{"id":900,"path":".github/workflows/ci.yml","name":".github/workflows/ci.yml"}]}' > "$STUB/pushed.json"
  : > "$STUB/jobs.tsv"
  refused
  if [ "$rc" -eq 0 ]; then ok "refused ci.yml exits 0"; else bad "refused exit=$rc; out: $out"; fi
  has "head_sha=$SHA_P" "$log" "the runs of the pushed commit are asked"
  has "gh issue create" "$log" "a refused ci.yml opens the issue"
  has "--label main-red" "$log" "the refused report is the main-red issue"
  has "failed: $REFUSED" "$out" "the report names the refused file"

  newcase refused-existing
  printf '%s\n' '{"workflow_runs":[{"id":900,"path":".github/workflows/ci.yml","name":".github/workflows/ci.yml"}]}' > "$STUB/pushed.json"
  : > "$STUB/jobs.tsv"
  printf '7\n' > "$STUB/open_issue"
  printf 'body\n<!-- main-red-failed: lint -->\n' > "$STUB/issue_body"
  refused
  has "gh issue edit 7" "$log" "refused with an open issue -> the same issue"
  hasnt "gh issue create" "$log" "refused never opens a second issue"
  has "failed: lint" "$out" "the other red job stays on the issue"

  newcase refused-ref-path
  printf '%s\n' '{"workflow_runs":[{"id":900,"path":".github/workflows/ci.yml@main","name":".github/workflows/ci.yml"}]}' > "$STUB/pushed.json"
  : > "$STUB/jobs.tsv"
  refused
  has "gh issue create" "$log" "a run path carrying @ref is still the refused ci.yml"

  newcase refused-unlisted
  printf '%s\n' '{"workflow_runs":[]}' > "$STUB/pushed.json"
  refused
  if [ "$rc" -eq 1 ]; then ok "no listed ci.yml run ends the step red"; else bad "unlisted exit=$rc; out: $out"; fi
  hasnt "gh issue" "$log" "an unlisted run touches no issue"

  newcase refused-accepted
  printf '%s\n' '{"workflow_runs":[{"id":900,"path":".github/workflows/ci.yml","name":"CI"}]}' > "$STUB/pushed.json"
  refused
  if [ "$rc" -eq 0 ]; then ok "accepted ci.yml exits 0"; else bad "accepted exit=$rc; out: $out"; fi
  hasnt "gh issue" "$log" "an accepted ci.yml touches no issue"

  newcase refused-then-green
  printf 'success%slint\n' "$tab" > "$STUB/jobs.tsv"
  printf '%s\n' "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa success https://github.com/o/r/actions/runs/900" > "$STUB/run.txt"
  printf '7\n' > "$STUB/open_issue"
  printf 'body\n<!-- main-red-failed: %s -->\n' "$REFUSED" > "$STUB/issue_body"
  sweep
  has "gh issue close 7" "$log" "a later sweep that ran closes the refused report"
fi

echo ""
if [ "$fails" -ne 0 ]; then echo "$fails check(s) failed."; exit 1; fi
echo "all checks passed."
