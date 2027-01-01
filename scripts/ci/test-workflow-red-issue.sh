#!/usr/bin/env bash
# test-workflow-red-issue.sh: suite for workflow-red-issue.sh (gh is stubbed).
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/scripts/ci/workflow-red-issue.sh"
LIST="$ROOT/scripts/ci/workflow-red-list.txt"
FIX="$ROOT/scripts/ci/test-workflow-red-fixtures"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }
has()   { if grepq "$2" -e "$1"; then ok "$3"; else bad "$3; log: $2"; fi; }
hasnt() { grepq "$2" -e "$1"; local r=$?; if [ "$r" -eq 1 ]; then ok "$3"; else bad "$3 (grep rc=$r); log: $2"; fi; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/workflow-red.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; mkdir -p "$BIN"

cat > "$BIN/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "gh $*" >> "$STUB/gh.log"
case "$*" in
  "api "*"/jobs"*)          cat "$STUB/jobs.tsv" 2>/dev/null ;;
  "api "*"/actions/runs/"*) cat "$STUB/run.tsv" ;;
  "api "*"/issues?"*)
    [ -e "$STUB/list_fail" ] && exit 1
    f=""; prev=""; keep=true
    case "$*" in *"state=open"*) keep='.state == "open"' ;; esac
    for a in "$@"; do [ "$prev" = "--jq" ] && f="$a"; prev="$a"; done
    total="$(jq length "$STUB/issues.json")"; i=0
    case " $* " in *" --paginate "*) : ;; *) total=$(( total < 100 ? total : 100 )) ;; esac
    while [ "$i" -lt "$total" ]; do
      jq -r "[.[$i:$((i + 100))][] | .state //= \"open\" | select($keep)] | $f" "$STUB/issues.json"
      i=$((i + 100))
    done
    [ "$keep" != true ] && [ -e "$STUB/open_fail" ] && exit 1 ;;
  "api repos/"*"--jq .default_branch") [ -e "$STUB/default_branch_fail" ] && exit 1; cat "$STUB/default_branch" 2>/dev/null || echo main ;;
  "issue create"*)          [ -e "$STUB/mut_fail" ] && exit 1 ;;
  "issue edit"*)
    [ -e "$STUB/edit_fail" ] && exit 1
    prev=""; for a in "$@"; do [ "$prev" = "--body-file" ] && cp "$a" "$STUB/edit-$3.md"; prev="$a"; done ;;
  "issue close"*)           [ -e "$STUB/close_fail" ] && exit 1 ;;
  "issue comment"*|"label create"*) : ;;
  *) echo "stub gh: unhandled: $*" >&2; exit 99 ;;
esac
exit 0
STUB
chmod +x "$BIN/gh"

newcase() {
  STUB="$TMP/$1"; mkdir -p "$STUB"; export STUB
  sed 's/^CI (os:macos cadence)/proofs-nightly/' "$FIX/run-38401182192-macos-cadence-red.tsv" > "$STUB/run.tsv"
  cp "$FIX/jobs-38401182192-macos-cadence-red.tsv" "$STUB/jobs.tsv"
  printf '[]\n' > "$STUB/issues.json"
  : > "$STUB/gh.log"
}
setrun() {
  awk -F'\t' -v OFS='\t' -v c="$1" -v v="$2" '{ $c = v; print }' "$STUB/run.tsv" > "$STUB/run.new" && mv "$STUB/run.new" "$STUB/run.tsv"
}
report() {
  out="$(PATH="$BIN:$PATH" GITHUB_REPOSITORY=o/r WORKFLOW_RED_LIST="$LIST" bash "$SCRIPT" "${1:-900}" 2>&1)"; rc=$?
  log="$(cat "$STUB/gh.log")"
}
BODY_MAIN='old\n<!-- ci-red-branch: main -->\n<!-- ci-red-run: 800 -->\n'

if [ -f "$SCRIPT" ] && bash -n "$SCRIPT"; then ok "syntax (bash -n)"; else bad "script missing or syntax error"; fi
newcase usage
PATH="$BIN:$PATH" bash "$SCRIPT" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then ok "no args -> exit 2"; else bad "no args exit=$rc (expected 2)"; fi

newcase red-open
report
if [ "$rc" -eq 0 ]; then ok "red/no-issue exits 0"; else bad "red/no-issue exit=$rc; out: $out"; fi
has "gh issue create" "$log" "red/no-issue -> creates the issue"
has "--label ci-red" "$log" "created with the ci-red label"
has "wf:proofs-nightly" "$log" "created with the wf:<slug> label"
hasnt "gh issue close" "$log" "red never closes"
n_create="$(grep -c 'gh issue create' "$STUB/gh.log")"
if [ "$n_create" -eq 1 ]; then ok "exactly one issue created"; else bad "created $n_create issues"; fi
has "failed: macos-cadence / summary" "$out" "report names a failed job (real job names)"
has "tested sha: d0123766aa368a73065b84161893135d7ebd91e2" "$out" "report names the tested sha"
has "ci-red-branch: main" "$out" "report records the branch marker"

newcase red-refresh
printf '[{"number":7,"body":"%s"}]\n' "$BODY_MAIN" > "$STUB/issues.json"
report
has "gh issue edit 7" "$log" "second red -> edits #7 in place"
has "gh issue comment 7" "$log" "second red -> adds a still-red comment"
hasnt "gh issue create" "$log" "second red never opens a duplicate"
hasnt "gh issue close" "$log" "second red never closes"

newcase red-other-branch
printf '[{"number":7,"body":"%s"}]\n' "$BODY_MAIN" > "$STUB/issues.json"
setrun 3 "feat/x"
report
has "gh issue create" "$log" "red on another branch opens its own issue"
hasnt "gh issue edit 7" "$log" "another branch does not touch main's issue"

newcase quote-branch
printf '[{"number":9,"body":"x\\n<!-- ci-red-branch: a\\"b -->\\n<!-- ci-red-run: 800 -->\\n"}]\n' > "$STUB/issues.json"
setrun 3 'a"b'
report
has "gh issue edit 9" "$log" "a branch with a double quote finds its own issue"
hasnt "gh issue create" "$log" "a branch with a double quote opens no duplicate"

newcase green-close
printf '[{"number":7,"body":"%s"}]\n' "$BODY_MAIN" > "$STUB/issues.json"
setrun 5 success
report
has "gh issue comment 7" "$log" "green -> comments"
has "gh issue close 7" "$log" "green -> closes #7"

newcase green-none
setrun 5 success
report
hasnt "gh issue \(create\|edit\|close\|comment\)" "$log" "green/no-issue changes nothing"
newcase green-other-branch
printf '[{"number":7,"body":"%s"}]\n' "$BODY_MAIN" > "$STUB/issues.json"
setrun 5 success; setrun 3 "feat/x"
report
hasnt "gh issue close" "$log" "green on another branch does not close main's issue"

newcase pr-event
setrun 2 pull_request
report
if [ "$rc" -eq 0 ]; then ok "pull_request run exits 0"; else bad "pull_request exit=$rc"; fi
hasnt "gh issue\|gh label" "$log" "pull_request run makes no issue call"

newcase unlisted
setrun 1 "Some Other Workflow"
report
hasnt "gh issue\|gh label" "$log" "unlisted workflow makes no issue call"
has "not in" "$out" "unlisted workflow says why"

newcase older-run
printf '[{"number":7,"body":"%s"}]\n' '<!-- ci-red-branch: main -->\n<!-- ci-red-run: 950 -->\n' > "$STUB/issues.json"
report 900
hasnt "gh issue \(create\|edit\|close\|comment\)" "$log" "run 900 is older than recorded 950 -> ignored"

newcase cancelled
setrun 5 cancelled
report
hasnt "gh issue\|gh label" "$log" "cancelled run makes no issue call"

newcase lookup-fail
: > "$STUB/list_fail"
report
if [ "$rc" -eq 1 ]; then ok "lookup failure exits 1"; else bad "lookup failure exit=$rc"; fi
hasnt "gh issue create" "$log" "lookup failure never creates (no duplicate)"

newcase mut-fail
: > "$STUB/mut_fail"
report
if [ "$rc" -eq 1 ]; then ok "failed create exits 1"; else bad "failed create exit=$rc"; fi

newcase dispatch-feature-red
cp "$FIX/run-38660360246-dispatch-feature-red.tsv" "$STUB/run.tsv"
cp "$FIX/jobs-38660360246-dispatch-feature-red.tsv" "$STUB/jobs.tsv"
report 38660360246
if [ "$rc" -eq 0 ]; then ok "feature-branch dispatch red exits 0"; else bad "feature-branch dispatch red exit=$rc; out: $out"; fi
hasnt "gh issue \(create\|edit\|comment\)" "$log" "feature-branch dispatch red opens/refreshes nothing"
has "not tracked" "$out" "feature-branch dispatch red says why"
newcase dispatch-default-red
cp "$FIX/run-38660360246-dispatch-feature-red.tsv" "$STUB/run.tsv"
cp "$FIX/jobs-38660360246-dispatch-feature-red.tsv" "$STUB/jobs.tsv"
setrun 3 main
report 38660360246
has "gh issue create" "$log" "dispatch red on the default branch still opens the issue"
newcase default-branch-fail
cp "$FIX/run-38660360246-dispatch-feature-red.tsv" "$STUB/run.tsv"
cp "$FIX/jobs-38660360246-dispatch-feature-red.tsv" "$STUB/jobs.tsv"
: > "$STUB/default_branch_fail"
report 38660360246
if [ "$rc" -eq 1 ]; then ok "failed default-branch lookup exits 1"; else bad "failed default-branch lookup exit=$rc; out: $out"; fi
hasnt "gh issue \(create\|edit\|comment\|close\)" "$log" "failed default-branch lookup changes no issue"
newcase push-tag-red
setrun 2 push; setrun 3 v1.2.3
report
has "gh issue create" "$log" "push red on a tag still opens the issue"

newcase dispatch-feature-green
cp "$FIX/run-38660360246-dispatch-feature-red.tsv" "$STUB/run.tsv"
setrun 5 success
jq -n --rawfile b "$FIX/issue-2642-body.txt" '[{number: 2642, body: $b}]' > "$STUB/issues.json"
report 38660360300
has "gh issue close 2642" "$log" "green on the feature branch closes its leftover issue"

newcase green-stamps-run
printf '[{"number":7,"body":"%s"}]\n' "$BODY_MAIN" > "$STUB/issues.json"
setrun 5 success
report 900
has "gh issue close 7" "$log" "green closes #7"
has "ci-red-run: 900" "$(cat "$STUB/edit-7.md" 2>/dev/null)" "green close stamps its run id into the body"
newcase stamp-fails
printf '[{"number":7,"body":"%s"}]\n' "$BODY_MAIN" > "$STUB/issues.json"
setrun 5 success
: > "$STUB/edit_fail"
report 900
if [ "$rc" -eq 1 ]; then ok "failed stamp exits 1"; else bad "failed stamp exit=$rc"; fi
hasnt "gh issue close" "$log" "an issue whose stamp failed stays open (no lost watermark)"
newcase stale-red-after-green
printf '[{"number":7,"state":"closed","body":"%s"}]\n' '<!-- ci-red-branch: main -->\n<!-- ci-red-run: 950 -->\n' > "$STUB/issues.json"
report 900
hasnt "gh issue \(create\|edit\|comment\|close\)" "$log" "older red after a newer green closed it opens nothing"
newcase newer-red-after-closed
printf '[{"number":7,"state":"closed","body":"%s"}]\n' '<!-- ci-red-branch: main -->\n<!-- ci-red-run: 800 -->\n' > "$STUB/issues.json"
report 900
has "gh issue create" "$log" "a newer red after a closed issue opens a fresh one"
hasnt "gh issue \(edit\|close\) 7" "$log" "a closed issue is never reopened or edited by a red"

newcase paginate
jq -n '[range(0;150) | {number: (1000 + .), body: "<!-- ci-red-branch: b\(.) -->\n<!-- ci-red-run: 800 -->\n"}]
  + [{number: 7, body: "<!-- ci-red-branch: main -->\n<!-- ci-red-run: 800 -->\n"}]' > "$STUB/issues.json"
report
has "gh issue edit 7" "$log" "branch issue past the first 100 is found and refreshed"
hasnt "gh issue create" "$log" "no duplicate opened past 100 issues"

DOCS_FAIL='suite (docs/troubleshooting.md, test-troubleshooting-page.sh)'
newcase docs-check-red
cp "$FIX/run-docs-check-red.tsv" "$STUB/run.tsv"
cp "$FIX/jobs-docs-check-red.tsv" "$STUB/jobs.tsv"
report
if [ "$rc" -eq 0 ]; then ok "Docs check red exits 0"; else bad "Docs check red exit=$rc; out: $out"; fi
n_create="$(grep -c 'gh issue create' "$STUB/gh.log")"
if [ "$n_create" -eq 1 ]; then ok "Docs check red creates exactly one issue"; else bad "Docs check red created $n_create issues; out: $out"; fi
has "--label ci-red" "$log" "Docs check issue carries the ci-red label"
has "wf:docs-check" "$log" "Docs check issue carries the wf:docs-check label"
hasnt "wf:pages" "$log" "Docs check issue is not labelled wf:pages"
has "failed: $DOCS_FAIL" "$out" "Docs check report names the failed suite job and its page"

deleted_case() {
  newcase "$1"
  setrun 5 "$2"
  jq -n --arg evil '$(touch "$STUB/evaluated") *' '
    def issue($n; $who; $wf): {number: $n, user: {login: $who},
      body: "report\n\n- workflow: \($wf)\n- branch: old\n\n<!-- ci-red-branch: old -->\n<!-- ci-red-run: 800 -->\n"};
    "github-actions[bot]" as $bot
    | [issue(8880; $bot; "ledger-drift"), issue(8711; $bot; $evil),
       issue(21; $bot; "Pages"), issue(22; $bot; "CI (os:macos cadence)"), issue(23; "someone"; "ledger-drift"),
       (issue(24; $bot; "x") | .body |= sub("- workflow: x\n"; "")),
       (issue(25; $bot; "ledger-drift") | .body |= sub("<!-- ci-red-branch: old -->\n"; "")),
       (issue(26; $bot; "ledger-drift") | .state = "closed")]' > "$STUB/issues.json"
}
for c in success failure; do
  deleted_case "deleted-$c" "$c"
  report
  if [ "$rc" -eq 0 ]; then ok "deleted workflow, $c run: exits 0"; else bad "deleted workflow, $c run: exit=$rc; out: $out"; fi
  has "gh issue comment 8880 .*no longer exists" "$log" "deleted workflow, $c run: its issue gets the reason"
  has "gh issue close 8880" "$log" "deleted workflow, $c run: its issue is closed"
  has "gh issue close 8711" "$log" "deleted workflow, $c run: a name with shell characters is closed as plain text"
  if [ -e "$STUB/evaluated" ]; then bad "deleted workflow, $c run: the issue text was evaluated"; else ok "deleted workflow, $c run: the issue text is not evaluated"; fi
  hasnt "gh issue [a-z]* 21" "$log" "deleted workflow, $c run: a listed workflow's issue is left alone"
  hasnt "gh issue [a-z]* 22" "$log" "deleted workflow, $c run: the macOS cadence issue is left alone"
  hasnt "gh issue [a-z]* 23" "$log" "deleted workflow, $c run: another author's issue is left alone"
  hasnt "gh issue [a-z]* 24" "$log" "deleted workflow, $c run: an issue without a workflow line is left alone"
  hasnt "gh issue [a-z]* 25" "$log" "deleted workflow, $c run: an issue without the branch marker is left alone"
  hasnt "gh issue [a-z]* 26" "$log" "deleted workflow, $c run: a closed issue is left alone"
done
deleted_case deleted-read-fail success
: > "$STUB/open_fail"
report
if [ "$rc" -eq 1 ]; then ok "failed read of the open issues exits 1"; else bad "failed read of the open issues exit=$rc; out: $out"; fi
hasnt "gh issue" "$log" "failed read of the open issues closes nothing, even with a first page read"
deleted_case deleted-close-fail success
: > "$STUB/close_fail"
report
if [ "$rc" -eq 1 ]; then ok "failed close of a deleted workflow's issue exits 1"; else bad "failed close of a deleted workflow's issue exit=$rc; out: $out"; fi

echo
if [ "$fails" -ne 0 ]; then echo "$fails check(s) failed." >&2; exit 1; fi
echo "all passed."
