#!/usr/bin/env bash
# scripts/ci/test-rerun-no-result.sh —no-result-rerun.sh, its clean mode and its workflow.
# Promise: no run with a failure in it gets a second try, and no canary leak counts as clean.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$ROOT/scripts/ci/no-result-rerun.sh"
WF="$ROOT/.github/workflows/no-result-rerun.yml"
# shellcheck source=scripts/lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
tmp=$(tmpdir) || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" || exit 1
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${STUB_FAIL:-}" = "$1" ]; then echo "stub: gh $1 failed" >&2; exit 1; fi
case "$1 $2" in
  "api --paginate")
    case "$3" in
      */actions/runs/100/attempts/1/jobs\?*) cat "$STUB/jobs.json" ;;
      */actions/runs/100/artifacts\?*) cat "$STUB/artifacts.json" ;;
      *) exit 1 ;;
    esac ;;
  "run view") cat "$STUB/view.json" ;;
  "pr list") cat "$STUB/prs.json" ;;
  "run list") cat "$STUB/runs.json" ;;
  "run rerun") printf '%s\n' "$*" >> "$STUB/reruns" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$tmp/bin/gh" || exit 1

pass=0 failed=0
ok() { pass=$((pass + 1)); printf 'PASS: %s\n' "$1"; }
no() { failed=$((failed + 1)); printf 'FAIL: %s\n' "$1"; [ -z "${2:-}" ] || printf '  %s\n' "$2"; }

SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
NEW=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
S1='shell-unit-shard (ubuntu-latest, 1)'
S2='shell-unit-shard (ubuntu-latest, 2)'
BUN='bun-suites (telegram, ubuntu-latest)'
jobs() { printf '%s\n' "$@" | jq -Rn '{jobs: [inputs | split("|") | {name: .[0], conclusion: .[1]}]}' > "$tmp/jobs.json"; }
artifacts() { printf '%s\n' "$@" | jq -Rn '{artifacts: [inputs | select(. != "") | {name: .}]}' > "$tmp/artifacts.json"; }
ci_run() {
  jq -cn --argjson id "$1" --argjson attempt "$2" --arg sha "$SHA" \
    '{databaseId: $id, status: "completed", conclusion: "failure", event: "pull_request", headBranch: "feat/x", headSha: $sha, workflowName: "CI", attempt: $attempt}'
}
pr() {
  jq -cn --arg oid "$1" --argjson fork "$2" '[{number: 7, headRefName: "feat/x", headRefOid: $oid, isCrossRepository: $fork}]' > "$tmp/prs.json"
}
reset() {
  jobs "$S1|failure" "$S2|success" "$BUN|failure" 'shell-unit (ubuntu-latest)|failure' \
    'bun-suites (ubuntu-latest)|failure' 'ci-gate|failure' 'skipped-sentinel|skipped'
  artifacts no-result-shard1-attempt1 no-result-bun-telegram-attempt1
  ci_run 100 1 > "$tmp/view.json"
  ci_run 100 1 | jq -c '[.]' > "$tmp/runs.json"
  pr "$SHA" false
  STUB_FAIL=''
}
run() {
  rm -f "$tmp/reruns"
  rc=0
  out=$(PATH="$tmp/bin:$PATH" GH_REPO=o/r STUB="$tmp" STUB_FAIL="$STUB_FAIL" bash "$SUT" 100 2>&1) || rc=$?
}
refused() {
  run
  if [ ! -e "$tmp/reruns" ] && grep -qF -- "$2" <<<"$out"; then ok "D2 $1: no rerun, says why"
  else no "D2 $1: want no rerun and '$2' (rc=$rc)" "$out $(cat "$tmp/reruns" 2>/dev/null)"; fi
}

reset; run
if [ "$rc" -eq 0 ] && [ "$(cat "$tmp/reruns" 2>/dev/null)" = 'run rerun -R o/r 100 --failed' ]; then
  ok "D1 two failed jobs, both with a no-result record: one rerun"
else
  no "D1 want exactly one rerun (rc=$rc)" "$out $(cat "$tmp/reruns" 2>/dev/null)"
fi

reset; jobs "$S1|failure" "$S2|failure" "$BUN|success"
refused "a failed job without a record" "job '$S2' left no no-result record"
reset; jobs "$S1|failure" "$S2|cancelled"
refused "a cancelled job beside one with a record" "job '$S2' left no no-result record"
reset; jobs "$S1|failure" "$S2|timed_out"
refused "a timed-out job beside one with a record" "job '$S2' left no no-result record"
reset; jobs "$S1|failure" 'lint (ubuntu-latest)|failure'
refused "a failed job of another kind" "job 'lint (ubuntu-latest)' left no no-result record"
reset; jobs 'shell-unit (ubuntu-latest)|failure' 'ci-gate|failure'
refused "only the aggregators failed" "no failed job left a no-result record"
reset; ci_run 100 2 > "$tmp/view.json"; ci_run 100 2 | jq -c '[.]' > "$tmp/runs.json"
refused "attempt 2" "attempt 2"
reset; pr "$SHA" true
refused "a fork" "fork PR"
reset; pr "$NEW" false
refused "a newer head" "stale, refused"
reset; { ci_run 100 1; ci_run 101 1; } | jq -cs . > "$tmp/runs.json"
refused "a newer run at the head" "newer run 101 at the same head"
reset; STUB_FAIL=api
refused "the API fails" "cannot read the jobs"
if [ "$rc" -ne 0 ]; then ok "D2 the API fails: exit is not 0"; else no "D2 the API fails: exit is 0"; fi

if python3 -I - "$WF" <<'PY'
import sys
import yaml

with open(sys.argv[1], encoding="utf-8") as handle:
    workflow = yaml.safe_load(handle)
on = workflow.get(True, workflow.get("on"))
assert on == {"workflow_run": {"workflows": ["CI"], "types": ["completed"]}}, on
assert workflow["permissions"] == {"actions": "write", "contents": "read", "pull-requests": "read"}
assert len(workflow["jobs"]) == 1
job = next(iter(workflow["jobs"].values()))
assert "permissions" not in job
assert " ".join(job["if"].split()) == (
    "github.event.workflow_run.head_repository.full_name == github.repository && "
    "github.event.workflow_run.event == 'pull_request' && "
    "github.event.workflow_run.conclusion == 'failure' && "
    "github.event.workflow_run.run_attempt == 1"
), job["if"]
checkout, tools, rerun = job["steps"]
assert "apt-get install -y gh jq" in tools["run"]
assert checkout["uses"].startswith("actions/checkout@")
assert checkout["with"] == {
    "ref": "${{ github.event.repository.default_branch }}",
    "persist-credentials": False,
}, checkout["with"]
assert rerun["run"].strip() == 'bash scripts/ci/no-result-rerun.sh "$RUN_ID"'
assert rerun["env"] == {
    "GH_TOKEN": "${{ github.token }}",
    "GH_REPO": "${{ github.repository }}",
    "RUN_ID": "${{ github.event.workflow_run.id }}",
}, rerun["env"]
PY
then ok "D3 the workflow checks out main's code and has only the three rights"
else no "D3 the workflow"; fi

if python3 -I - "$ROOT/.github/workflows/ci.yml" <<'PY'
import sys
import yaml

with open(sys.argv[1], encoding="utf-8") as handle:
    jobs = yaml.safe_load(handle)["jobs"]
names = [step["with"]["name"] for job in jobs.values() for step in job.get("steps", [])
         if step.get("uses", "").startswith("actions/upload-artifact@")]
names = [name for name in names if name.startswith(("shell-unit-failed-logs-", "no-result-"))]
assert len(names) >= 2, names
assert all(name.endswith("-attempt${{ github.run_attempt }}") for name in names), names
PY
then ok "D7 what a second try uploads beside the first names its attempt"
else no "D7 an artifact of the second try takes the first one's name"; fi

status="$tmp/canary-status"
write_status() { printf '%s\n' runner_rc=1 runner_timeout=0 token_in_output=0 env_read=0 witness=ok account_home=ok verdict=fail exit=1 > "$status"; }
clean() {
  local want="$1" name="$2" got=0
  bash "$SUT" clean >/dev/null 2>&1 < "$status" || got=$?
  if [ "$got" -eq "$want" ]; then ok "clean $name: $want"; else no "clean $name: want $want, got $got"; fi
}
write_status; clean 0 "a clean run"
for bad in runner_timeout=1 token_in_output=1 env_read=1 env_read=untracked witness=missing witness=not-required account_home=hit; do
  write_status
  sed "s/^${bad%%=*}=.*/$bad/" "$status" > "$status.new" && mv "$status.new" "$status"
  clean 1 "$bad"
done
for key in runner_timeout token_in_output env_read witness account_home; do
  write_status
  grep -v "^$key=" "$status" > "$status.new"; mv "$status.new" "$status"
  clean 1 "no $key line"
  write_status; line=$(grep "^$key=" "$status"); printf '%s\n' "$line" >> "$status"
  clean 1 "two $key lines"
done
: > "$status"
clean 1 "an empty status file"
rm -f "$status"
mkdir "$status" || exit 1
clean 1 "a directory"

printf '%s passed, %s failed\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
