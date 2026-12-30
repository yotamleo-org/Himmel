#!/usr/bin/env bash
# scripts/ci/test-main-sweep-red-workflow.sh -- shape guard for
# .github/workflows/main-sweep-red.yml: the reporter that
# runs scripts/ci/main-sweep-red-issue.sh after each completed main CI sweep
# (push / cron / dispatch). Text assertions over the workflow with
# comments stripped; no network.
#
# It pins the properties that make the reporter safe: it triggers only on a
# completed CI run on main, only reports push / schedule / dispatch events, holds issues: write
# without any write to code, checks out the default branch (never the swept
# sha), serialises without cancelling, and runs the script with the run id.
#
#
# Usage: bash scripts/ci/test-main-sweep-red-workflow.sh
# Env:   MAIN_SWEEP_RED_YML  workflow under test (default: the tracked file).
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WF="${MAIN_SWEEP_RED_YML:-$ROOT/.github/workflows/main-sweep-red.yml}"
CI_YML="$ROOT/.github/workflows/ci.yml"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

if [ ! -f "$WF" ]; then
  bad "workflow file missing: $WF"
  echo "$fails check(s) failed." >&2
  exit 1
fi

s="$(sed -e '/^[[:space:]]*#/d' -e 's/[[:space:]][[:space:]]*#.*$//' "$WF")"
has() { grep -Eq -- "$1" <<< "$s"; }
job_text() { awk -v head="  $1:" '$0 == head { f = 1; next } f && /^ ? ?[^ ]/ { f = 0 } f' <<< "$s"; }
issue_job="$(job_text main-sweep-red)"
job="$(job_text rerun-once)"
issue_has() { grep -Eq -- "$1" <<< "$issue_job"; }
job_has() { grep -Eq -- "$1" <<< "$job"; }

ci_name="$(sed -n 's/^name:[[:space:]]*//p' "$CI_YML" | head -n 1)"
if has "^[[:space:]]+workflows: \[$ci_name\]"; then
  ok "triggers on workflow_run of '$ci_name' (ci.yml's own name)"
else
  bad "workflow_run must name ci.yml's workflow '$ci_name'"
fi
if has '^[[:space:]]+types: \[completed\]'; then ok "fires on completed runs only"; else bad "types must be [completed]"; fi
if has '^[[:space:]]+branches: \[main\]'; then ok "limited to runs on main"; else bad "branches must be [main]"; fi

if issue_has "github.event.workflow_run.event == 'schedule'" \
   && issue_has "github.event.workflow_run.event == 'workflow_dispatch'" \
   && issue_has "workflow_run.event == 'push'" \
   && ! issue_has "workflow_run.event == 'pull_request'"; then
  ok "job is gated to the push, schedule and workflow_dispatch events"
else
  bad "job must be gated on workflow_run.event push / schedule / workflow_dispatch only"
fi

perms="$(awk '/^permissions:/ {f=1; next} f && /^[a-z]/ {f=0} f' <<< "$s")"
if grep -Eq 'issues: write' <<< "$perms" && grep -Eq 'contents: read' <<< "$perms" \
   && grep -Eq 'actions: read' <<< "$perms" \
   && ! grep -Eq '(contents|pull-requests|actions|checks|statuses|packages): write' <<< "$perms"; then
  ok "permissions: issues write, contents/actions read, no other write"
else
  bad "permissions must be exactly issues:write + contents:read + actions:read"
fi

if has '^[[:space:]]+ref:' || has 'workflow_run\.head_(sha|branch)'; then
  bad "checkout must not pin the swept commit (default-branch code holds issues: write)"
else
  ok "checkout is the default branch, not the swept commit"
fi

queue_row="concurrency must be the job's group main-sweep-red with cancel-in-progress false and queue max"
if issue_has '^      group: main-sweep-red$' && issue_has '^      cancel-in-progress: false$' \
   && issue_has '^      queue: max$' && ! has '^concurrency:'; then
  ok "concurrency: one main-sweep-red group on the job, no report cancelled or replaced"
else
  bad "$queue_row"
fi

if issue_has '^ +run: bash scripts/ci/main-sweep-red-issue\.sh "[$]RUN_ID"$' \
   && issue_has '^ +RUN_ID: \$\{\{ inputs\.run \|\| github\.event\.workflow_run\.id \}\}$'; then
  ok "runs main-sweep-red-issue.sh with the swept run id"
else
  bad "must run scripts/ci/main-sweep-red-issue.sh with inputs.run or workflow_run.id"
fi
if [ "$(grep -cE '^ +GH_TOKEN: \$\{\{ github\.token \}\}$' <<< "$issue_job")" -eq 2 ]; then ok "authenticates gh with the workflow token"; else bad "GH_TOKEN must be github.token"; fi

report="$(sed -e '/^[[:space:]]*#/d' "$CI_YML" | awk '$0 == "  main-sweep-report:" { f = 1; next } f && /^ ? ?[^ ]/ { f = 0 } f')"
# shellcheck disable=SC2016 # the text of the workflow and of the stub, not of this shell
if has '^  workflow_dispatch:$' && has '^      run:$' && ! has '^  push:$' \
   && grep -Fxq "    if: \${{ always() && github.ref == 'refs/heads/main' && github.actor == 'github-actions[bot]' }}" <<< "$report" \
   && grep -Fxq '    needs: ci-gate' <<< "$report" \
   && grep -Fxq '        run: gh workflow run main-sweep-red.yml --repo "$GITHUB_REPOSITORY" --ref main -f run="$GITHUB_RUN_ID"' <<< "$report"; then
  ok "the last job of ci.yml hands in a run that main-full.yml started"
else
  bad "ci.yml must hand its run to main-sweep-red.yml when main-full.yml started it"
fi

wait_dir="$(mktemp -d "${TMPDIR:?}/main-sweep-wait.XXXXXX")" || exit 1
awk '/^        run: [|]$/ { f = 1; next } f && /^ ? ? ? ? ? ? ? ?[^ ]/ { exit } f { sub(/^          /, ""); print }' <<< "$issue_job" > "$wait_dir/wait.sh"
# shellcheck disable=SC2016 # the text of the workflow and of the stub, not of this shell
printf '%s\n' '#!/usr/bin/env bash' 'echo x >> "$ASKED"' 'state=completed; [ "$(grep -c x "$ASKED")" -ge "$ENDS_AT" ] || state=in_progress' 'jq -nr --arg s "$state" --arg b "${BRANCH:-main}" "{status: \$s, head_branch: \$b, path: \".github/workflows/ci.yml@main\"} | $4"' > "$wait_dir/gh"
chmod +x "$wait_dir/gh"
waited() { rm -f "$wait_dir/asked"; PATH="$wait_dir:$PATH" ASKED="$wait_dir/asked" ENDS_AT="$1" WAIT_SEC=0 RUN_ID=5 GITHUB_REPOSITORY=o/r bash "$wait_dir/wait.sh" > /dev/null 2>&1; echo "$? $(grep -c x "$wait_dir/asked")"; }
if [ "$(waited 3)" = "0 3" ] && [ "$(waited 999)" = "1 60" ] && [ "$(BRANCH=topic waited 1)" = "1 60" ]; then
  ok "a handed in run is read only after its end, and only a run of main"
else
  bad "the issue job must wait for the end of a handed in run: $(waited 3), $(waited 999)"
fi
rm -rf "$wait_dir"

if has '^[[:space:]]+pull_request(_target)?:'; then
  bad "reporter must not trigger on pull_request (it would add a PR context)"
else
  ok "no pull_request trigger"
fi

cond="$(awk '/^    if:/ { f = 1; sub(/^    if:[[:space:]]*(>-)?/, ""); print; next } f && /^ ? ? ? ?[^ ]/ { f = 0 } f' <<< "$job" \
  | tr -s '[:space:]' ' ' | sed -e 's/^ //' -e 's/ *$/ \&\&/')"
outer="$(awk '{ gsub(/[(][^()]*[)]/, "") } 1' <<< "$cond")"
cond_has() { grep -Fq -- "$1" <<< "$cond"; }
line_of() { grep -nE -- "$1" <<< "$job" | head -n 1 | cut -d: -f1; }
in_order() {
  local prev=0 n
  for n in "$@"; do
    [ -n "$n" ] || return 1
    [ "$n" -gt "$prev" ] || return 1
    prev="$n"
  done
}
rerun_line="$(line_of '^ +gh run rerun "[$]RUN_ID" --failed --repo "[$]GITHUB_REPOSITORY"$')"

if [ -n "$rerun_line" ] && [ "$(grep -c 'gh run rerun' <<< "$s")" -eq 1 ] \
   && job_has '^ +RUN_ID: \$\{\{ inputs\.run \|\| github\.event\.workflow_run\.id \}\}$' \
   && job_has '^ +GH_TOKEN: \$\{\{ github\.token \}\}$'; then
  ok "W1: a job re-runs the failed jobs of the finished run"
else
  bad "W1: the job rerun-once must run 'gh run rerun --failed' on workflow_run.id, and nothing else may"
fi

if cond_has "&& (github.event.workflow_run.run_attempt == 1 || github.event_name == 'workflow_dispatch') &&" \
   && cond_has "&& (github.event.workflow_run.conclusion == 'failure' || github.event.workflow_run.conclusion == 'timed_out' || github.event_name == 'workflow_dispatch') &&" \
   && ! grep -Fq '||' <<< "$outer" \
   && in_order "$(line_of '^ +run="repos/[$]GITHUB_REPOSITORY/actions/runs/[$]RUN_ID"$')" \
        "$(line_of '^ +attempt="[$]\(gh api "[$]run" --jq \.run_attempt\)"$')" \
        "$(line_of '^ +if \[ "[$]attempt" != 1 \]; then$')" "$(line_of '^ +exit 0$')" \
        "$(line_of '^ +case "[$][(]gh api "[$]run" --jq \.conclusion[)]" in failure[|]timed_out[)] ;; [*][)] .*exit 0 ;; esac$')" "$rerun_line"; then
  ok "W2: only a first attempt that failed or timed out, asked in the condition and again before the repeat"
else
  bad "W2: the repeat must be limited to attempt 1 after failure / timed_out, in the condition and in the step"
fi

if cond_has "&& (github.event.workflow_run.event == 'push' || github.event.workflow_run.event == 'schedule' || github.event.workflow_run.event == 'workflow_dispatch' || github.event_name == 'workflow_dispatch') &&" \
   && [ "$(grep -o 'workflow_run\.event ' <<< "$job" | grep -c .)" -eq 3 ]; then
  ok "W3: only push, schedule and workflow_dispatch runs are repeated"
else
  bad "W3: the repeat must be limited to the events push, schedule and workflow_dispatch"
fi

if job_has '^    needs: main-sweep-red$' && [ "${cond#'!cancelled() && '}" != "$cond" ]; then
  ok "W4: the repeat waits for the issue job and runs even if that failed"
else
  bad "W4: the job rerun-once must have needs: main-sweep-red and a condition that starts with !cancelled()"
fi

job_rights="$(awk '/^    permissions:/ { f = 1; next } f && /^ ? ? ? ?[^ ]/ { f = 0 } f' <<< "$job" | tr -d ' ')"
if [ "$job_rights" = "actions:write" ] && ! job_has 'actions/checkout' && ! has 'write-all' \
   && [ "$(grep -Eo 'actions:[[:space:]]*.?write' <<< "$s" | grep -c .)" -eq 1 ]; then
  ok "W5: the right to start runs stands once, in the job rerun-once, with no other right and no checkout"
else
  bad "W5: actions: write must stand once, as the only right of the job rerun-once, which checks out nothing"
fi

summary="$(awk '/^ +[{]$/ { f = 1 } f; /GITHUB_STEP_SUMMARY/ { f = 0 }' <<< "$job")"
list="$(grep -F "gh api --paginate \"\$run/jobs\" --jq '.jobs[] | select(" <<< "$summary")"
list_has() { grep -Fq -- "$1" <<< "$list"; }
if list_has '.conclusion == "failure"' && list_has '.conclusion == "timed_out"' && list_has '.conclusion == "cancelled"' \
   && list_has '"- \(.name) (\(.conclusion))"' && list_has '|| echo "- job names unreadable"' \
   && in_order "$(line_of '^ +[}] >> "[$]GITHUB_STEP_SUMMARY"$')" "$rerun_line"; then
  ok "W7: the failed, timed out and cancelled jobs go into the summary first, and an unreadable list does not stop the repeat"
else
  bad "W7: the summary must list failed, timed out and cancelled jobs before the repeat, and survive an unreadable list"
fi

if [ -z "${SELF_CONTROL:-}" ]; then
  mut="$(mktemp "${TMPDIR:-/tmp}/main-sweep-red-mut.XXXXXX")"
  sed -e 's/cancel-in-progress: false/cancel-in-progress: true/' \
      -e "s/== 'schedule'/== 'pull_request'/" \
      -e 's/^  issues: write/  issues: write\n  contents: write/' \
      -e 's/^on:/on:\n  pull_request:/' "$WF" > "$mut"
  if SELF_CONTROL=1 MAIN_SWEEP_RED_YML="$mut" bash "$0" > /dev/null 2>&1; then
    bad "control: a mutated workflow (cancelling, wrong event, contents:write, PR trigger) passed"
  else
    ok "control: the same checks fail on a mutated workflow"
  fi

  if SELF_CONTROL=1 MAIN_SWEEP_RED_YML="$WF" bash "$0" > /dev/null 2>&1; then
    ok "W6: the unchanged workflow passes"
  else
    bad "W6: the unchanged workflow does not pass"
  fi
  caught() {
    local label="$1" want="$2" got out rc=0
    awk "$3" "$WF" > "$mut"
    out="$(SELF_CONTROL=1 MAIN_SWEEP_RED_YML="$mut" bash "$0" 2>&1)" || rc=$?
    got="$(printf '%s\n' "$out" \
      | sed -n -e 's/^FAIL - \(W[0-9]\): .*/\1/p' -e 's/^FAIL - //p' | paste -s -d '|' -)"
    if cmp -s "$WF" "$mut"; then
      bad "$label: the copy does not differ from the workflow"
    elif [ "$rc" -eq 0 ]; then
      bad "$label: the suite ended with 0 on the faulty copy"
    elif [ "$got" = "$want" ]; then
      ok "$label: caught by its own row alone"
    else
      bad "$label: only '$want' may fail, got '$got'"
    fi
  }
  gate_row="job must be gated on workflow_run.event push / schedule / workflow_dispatch only"
  rights_row="permissions must be exactly issues:write + contents:read + actions:read"
  caught "W6 no attempt condition" W2 '!/run_attempt == 1 /'
  caught "W6 present number not asked" W2 '{ sub(/[$]\(gh api "[$]run" --jq \.run_attempt\)/, "1") } 1'
  caught "W6 no needs" W4 '!/^    needs: main-sweep-red$/'
  caught "W6 pending report replaced" "$queue_row" '!/^      queue: max$/'
  caught "W6 right at the top" "$rights_row|W5" '{ sub(/^  actions: read$/, "  actions: write") } 1'
  caught "W6 right in the issue job" W5 '{ print } /^    runs-on: / && !n++ { print "    permissions:"; print "      actions: write" }'
  caught "W6 no condition at the issue job" "$gate_row" '!/^    if: github\.event\./'
  caught "control: no token at the issue job" "GH_TOKEN must be github.token" '/^ +GH_TOKEN: / && !n++ { next } 1'
  rm -f "$mut"
fi

if [ "$fails" -gt 0 ]; then
  echo "$fails check(s) failed." >&2
  exit 1
fi
echo "all passed"
