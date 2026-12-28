#!/usr/bin/env bash
# Tests for scripts/lib/ci-green-gate.sh. Hermetic: gh is stubbed, page by page.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"

mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "${GH_STUB_LOG:?}"
case "${GH_STUB_MODE:?}" in
  error) exit 1 ;;   # gh pr view itself fails -> rc=3 selector-unresolvable
esac
page=$(printf '%s' "${2:-}" | sed -n 's/.*[?&]page=\([0-9][0-9]*\).*/\1/p'); page=${page:-1}
gen() { jq -nc --argjson n "$1" '[range($n) | {id: (100000 - .), name: "job-\(.)", status: "completed", conclusion: (if . % 4 == 0 then "skipped" elif . % 7 == 0 then "neutral" else "success" end), app: {id: 15368}, check_suite: {id: 1}}]'; }
runs_page() { jq -c --argjson p "$page" '{total_count: length, check_runs: .[(($p - 1) * 100):($p * 100)]}'; }
sgen() { jq -nc --argjson n "$1" '[range($n) | {id: (50000 - .), context: "ci/ctx\(. % 13)", state: "success", creator: {id: 1, login: "ci", type: "Bot"}}] + [{id: 40000, context: "CodeRabbit", state: "pending", creator: {id: 136622811, login: "coderabbitai[bot]", type: "Bot"}}]'; }
status_page() { jq -c --argjson p "$page" '.[(($p - 1) * 100):($p * 100)]'; }
run() { printf '{"id":%s,"name":"%s","status":"%s","conclusion":%s,"started_at":%s,"app":{"id":%s},"check_suite":{"id":%s}}' "$1" "$2" "$3" "$4" "$5" "$6" "$7"; }
case "$1 $2" in
  "pr view")
    echo '{"number":42,"headRefOid":"abc123","url":"https://github.com/o/r/pull/42"}' ;;
  "api repos/o/r/commits/abc123/check-runs"*)
    case "$GH_STUB_MODE" in
      api-error)    exit 1 ;;                                  # page-1 API fail -> rc=0 fail-open
      quota-pause)  echo 'QUOTA-PAUSE github core nothing-was-judged' >&2; exit 75 ;;
      red-run)     echo '{"check_runs":[{"name":"CI Build","status":"completed","conclusion":"failure"}]}' ;;
      pending-run) echo '{"check_runs":[{"name":"CI Lint","status":"in_progress","conclusion":null}]}' ;;
      short-read)  echo '{"check_runs":[{"id":1,"name":"CI","status":"completed","conclusion":"success"}],"total_count":150}' ;;
      checkless)   echo '{"check_runs":[]}' ;;
      many-green)  gen 137 | runs_page ;;
      exactly-100) gen 100 | runs_page ;;
      many-red-latest) gen 137 | jq -c '.[120].conclusion = "failure"' | runs_page ;;
      cross-page-superseded) gen 137 | jq -c '.[0].name = "flaky" | .[0].conclusion = "success" | .[130].name = "flaky" | .[130].conclusion = "failure"' | runs_page ;;
      page2-api-error) [ "$page" = 1 ] || exit 1; gen 137 | runs_page ;;
      page2-parse-error) [ "$page" = 1 ] || { echo 'not json'; exit 0; }; gen 137 | runs_page ;;
      page-cap)    jq -nc --argjson p "$page" '{total_count: 900, check_runs: [range(100) | {id: (100000 - ($p * 100) - .), name: "job-\($p)-\(.)", status: "completed", conclusion: "success", app: {id: 15368}, check_suite: {id: 1}}]}' ;;
      rerun-red-then-green) echo "{\"total_count\":2,\"check_runs\":[$(run 11 build completed '"success"' '"2026-12-04T22:45:00Z"' 15368 1),$(run 10 build completed '"failure"' '"2026-12-04T22:16:00Z"' 15368 1)]}" ;;
      rerun-green-then-red) echo "{\"total_count\":2,\"check_runs\":[$(run 11 build completed '"failure"' '"2026-12-04T22:45:00Z"' 15368 1),$(run 10 build completed '"success"' '"2026-12-04T22:16:00Z"' 15368 1)]}" ;;
      rerun-green-then-queued) echo "{\"total_count\":2,\"check_runs\":[$(run 11 build queued null null 15368 1),$(run 10 build completed '"success"' '"2026-12-04T22:16:00Z"' 15368 1)]}" ;;
      other-app-same-name) echo "{\"total_count\":2,\"check_runs\":[$(run 11 build completed '"success"' null 999 2),$(run 10 build completed '"failure"' null 15368 1)]}" ;;
      other-workflow-same-name|same-workflow-new-suite-green|cross-event-same-workflow|wf-map-unreadable|fork-run-same-workflow|wf-map-page2-fail|wf-map-missing-suite|wf-run-no-head-repo|wf-run-no-event|same-repo-other-pr)
                   echo "{\"total_count\":2,\"check_runs\":[$(run 11 build completed '"success"' null 15368 2),$(run 10 build completed '"failure"' null 15368 1)]}" ;;
      unknown-conclusion) echo "{\"total_count\":1,\"check_runs\":[$(run 1 mystery-check completed '"mystery"' null 15368 1)]}" ;;
      rerun-red-then-skipped) echo "{\"total_count\":2,\"check_runs\":[$(run 11 build completed '"skipped"' null 15368 1),$(run 10 build completed '"failure"' null 15368 1)]}" ;;
      rerun-green-then-skipped) echo "{\"total_count\":2,\"check_runs\":[$(run 11 build completed '"skipped"' null 15368 1),$(run 10 build completed '"success"' null 15368 1)]}" ;;
      no-suite-runs) echo '{"total_count":2,"check_runs":[{"id":11,"name":"build","status":"completed","conclusion":"success","app":{"id":15368}},{"id":10,"name":"build","status":"completed","conclusion":"failure","app":{"id":15368}}]}' ;;
      no-app-runs) echo '{"total_count":2,"check_runs":[{"id":11,"name":"build","status":"completed","conclusion":"success","check_suite":{"id":1}},{"id":10,"name":"build","status":"completed","conclusion":"failure","check_suite":{"id":1}}]}' ;;
      page2-reduce-error) [ "$page" = 1 ] || { echo '{"total_count":137,"check_runs":["x"]}'; exit 0; }; gen 137 | runs_page ;;
      dup-ids) gen 100 | jq -c --argjson p "$page" '{total_count: 137, check_runs: (if $p == 1 then . else .[0:37] end)}' ;;
      rerun-green-red-then-skipped) echo "{\"total_count\":3,\"check_runs\":[$(run 12 build completed '"skipped"' null 15368 1),$(run 11 build completed '"failure"' null 15368 1),$(run 10 build completed '"success"' null 15368 1)]}" ;;
      rerun-red-green-then-skipped) echo "{\"total_count\":3,\"check_runs\":[$(run 12 build completed '"skipped"' null 15368 1),$(run 11 build completed '"success"' null 15368 1),$(run 10 build completed '"failure"' null 15368 1)]}" ;;
      coderabbit-red-checkrun) echo "{\"total_count\":2,\"check_runs\":[$(run 2 CodeRabbit completed '"failure"' null 347564 3),$(run 1 build completed '"success"' null 15368 1)]}" ;;
      total-count-not-number) gen 137 | runs_page | jq -c --argjson p "$page" 'if $p > 1 then .total_count = "137" else . end' ;;
      idless-red-not-superseded) echo '{"check_runs":[{"id":11,"name":"build","status":"completed","conclusion":"success"},{"name":"build","status":"completed","conclusion":"failure"}]}' ;;
      *)           echo '{"check_runs":[{"name":"CI","status":"completed","conclusion":"success"}]}' ;;
    esac ;;
  "api repos/o/r/actions/runs"*)
    case "$GH_STUB_MODE" in
      wf-map-unreadable) exit 1 ;;
      other-workflow-same-name) echo '{"total_count":2,"workflow_runs":[{"check_suite_id":1,"workflow_id":100,"event":"pull_request","head_repository":{"id":7}},{"check_suite_id":2,"workflow_id":200,"event":"pull_request","head_repository":{"id":7}}]}' ;;
      same-workflow-new-suite-green) echo '{"total_count":2,"workflow_runs":[{"check_suite_id":1,"workflow_id":100,"event":"pull_request","head_repository":{"id":7}},{"check_suite_id":2,"workflow_id":100,"event":"pull_request","head_repository":{"id":7}}]}' ;;
      cross-event-same-workflow) echo '{"total_count":2,"workflow_runs":[{"check_suite_id":1,"workflow_id":100,"event":"pull_request","head_repository":{"id":7}},{"check_suite_id":2,"workflow_id":100,"event":"workflow_dispatch","head_repository":{"id":7}}]}' ;;
      fork-run-same-workflow) echo '{"total_count":2,"workflow_runs":[{"check_suite_id":1,"workflow_id":100,"event":"pull_request","head_repository":{"id":7}},{"check_suite_id":2,"workflow_id":100,"event":"pull_request","head_repository":{"id":8}}]}' ;;
      wf-map-page2-fail) [ "$page" = 1 ] || exit 1; jq -nc '{total_count: 101, workflow_runs: ([{check_suite_id: 2, workflow_id: 100, event: "pull_request", head_repository: {id: 7}}] + [range(99) | {check_suite_id: (1000 + .), workflow_id: 300, event: "push", head_repository: {id: 7}}])}' ;;
      wf-map-missing-suite) echo '{"total_count":1,"workflow_runs":[{"check_suite_id":2,"workflow_id":100,"event":"pull_request","head_repository":{"id":7}}]}' ;;
      wf-run-no-head-repo) echo '{"total_count":2,"workflow_runs":[{"check_suite_id":1,"workflow_id":100,"event":"pull_request"},{"check_suite_id":2,"workflow_id":100,"event":"pull_request"}]}' ;;
      wf-run-no-event) echo '{"total_count":2,"workflow_runs":[{"check_suite_id":1,"workflow_id":100,"head_repository":{"id":7}},{"check_suite_id":2,"workflow_id":100,"head_repository":{"id":7}}]}' ;;
      same-repo-other-pr) echo '{"total_count":2,"workflow_runs":[{"check_suite_id":1,"workflow_id":100,"event":"pull_request","head_repository":{"id":7},"pull_requests":[{"number":42}]},{"check_suite_id":2,"workflow_id":100,"event":"pull_request","head_repository":{"id":7},"pull_requests":[{"number":43}]}]}' ;;
      *) echo '{"total_count":0,"workflow_runs":[]}' ;;
    esac ;;
  "api repos/o/r/commits/abc123/status?"*)
    case "$GH_STUB_MODE" in
      statuses-combined-error) exit 1 ;;
      statuses-combined-short) echo '{"state":"success","total_count":15}' ;;
      *) echo '{"state":"success","total_count":14}' ;;
    esac ;;
  # The LIST endpoint, not the combined one: the combined /status
  # folds every context into one aggregate .state, which silently dragged
  # CodeRabbit's own pending review into this gate's verdict — false-blocking on
  # the very signal this gate documents that it excludes. The list carries
  # creator identity, so CodeRabbit can actually be excluded. Newest-first.
  "api repos/o/r/commits/abc123/statuses"*)
    case "$GH_STUB_MODE" in
      red-status)   echo '[{"context":"ci/legacy","state":"failure","created_at":"2026-07-16T19:10:05Z","creator":{"id":1,"login":"ci","type":"Bot"}}]' ;;
      pend-status)  echo '[{"context":"ci/a","state":"pending","created_at":"2026-07-16T19:10:05Z","creator":{"id":1,"login":"ci","type":"Bot"}},{"context":"ci/b","state":"pending","created_at":"2026-07-16T19:10:05Z","creator":{"id":1,"login":"ci","type":"Bot"}}]' ;;
      error-status) echo '[{"context":"ci/legacy","state":"error","created_at":"2026-07-16T19:10:05Z","creator":{"id":1,"login":"ci","type":"Bot"}}]' ;;
      status-api-error) exit 1 ;;
      status-quota-pause) echo 'QUOTA-PAUSE github core nothing-was-judged' >&2; exit 75 ;;
      checkless)   echo '[]' ;;
      many-statuses-green) sgen 130 | status_page ;;
      statuses-page2-pending) sgen 130 | jq -c '.[125].context = "ci/late" | .[125].state = "pending"' | status_page ;;
      statuses-cross-page-superseded) sgen 130 | jq -c '.[0].context = "ci/x" | .[125].context = "ci/x" | .[125].state = "pending"' | status_page ;;
      statuses-page2-api-error) [ "$page" = 1 ] || exit 1; sgen 130 | status_page ;;
      statuses-combined-short|statuses-combined-error) sgen 130 | status_page ;;
      statuses-page2-reduce-error) [ "$page" = 1 ] || { echo '["x"]'; exit 0; }; sgen 130 | status_page ;;
      statuses-page-cap) jq -nc --argjson p "$page" '[range(100) | {id: (90000 - ($p * 100) - .), context: "ci/\($p)-\(.)", state: "success", creator: {id: 1, login: "ci", type: "Bot"}}]' ;;
      idless-status-not-superseded) echo '[{"id":2,"context":"ci/a","state":"success","creator":{"id":1,"login":"ci","type":"Bot"}},{"context":"ci/a","state":"failure","creator":{"id":1,"login":"ci","type":"Bot"}}]' ;;
      unknown-state) echo '[{"id":5,"context":"ci/odd","state":"weird","creator":{"id":1,"login":"ci","type":"Bot"}}]' ;;
      # CodeRabbit pending + real CI green: the CR gate owns CodeRabbit, so this
      # gate must NOT block. Pre-1072 the combined aggregate made it block here.
      cr-pending-only) echo '[{"context":"CodeRabbit","state":"pending","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}},{"context":"ci/legacy","state":"success","created_at":"2026-07-16T19:10:05Z","creator":{"id":1,"login":"ci","type":"Bot"}}]' ;;
      # The exclusion is by creator IDENTITY, not by context string (coderabbit-14):
      # a pending status wearing the "CodeRabbit" context but posted by a FOREIGN
      # creator is NOT CodeRabbit's, so it is ordinary CI and must BLOCK. Without
      # this case a context-string exclusion would pass the suite — and would let
      # anyone silence the CI gate by naming their status "CodeRabbit".
      cr-foreign-context) echo '[{"context":"CodeRabbit","state":"pending","created_at":"2026-07-16T19:10:05Z","creator":{"id":999999,"login":"impostor","type":"Bot"}},{"context":"ci/legacy","state":"success","created_at":"2026-07-16T19:10:05Z","creator":{"id":1,"login":"ci","type":"Bot"}}]' ;;
      # A stale pending superseded by a newer success on the SAME context is
      # green. Two contexts INTERLEAVED newest-first (codex-1): a single-context
      # fixture cannot catch a per-context reduction that picks the wrong
      # element, since any ordering yields the same answer. `z/` sorts AFTER
      # `ci/` so a key-sorted reduction reorders them — if the reduction ever
      # returns a group's older entry, `z/late`'s stale pending blocks and this
      # case flips to 2.
      superseded)   echo '[{"id":40,"context":"z/late","state":"success","created_at":"2026-07-16T19:10:06Z","creator":{"id":1,"login":"ci","type":"Bot"}},{"id":30,"context":"ci/legacy","state":"success","created_at":"2026-07-16T19:10:05Z","creator":{"id":1,"login":"ci","type":"Bot"}},{"id":20,"context":"z/late","state":"pending","created_at":"2026-07-16T19:08:01Z","creator":{"id":1,"login":"ci","type":"Bot"}},{"id":10,"context":"ci/legacy","state":"pending","created_at":"2026-07-16T19:08:00Z","creator":{"id":1,"login":"ci","type":"Bot"}}]' ;;
      superseded-shuffled) echo '[{"id":1,"context":"ci/a","state":"pending","creator":{"id":1,"login":"ci","type":"Bot"}},{"id":2,"context":"ci/a","state":"success","creator":{"id":1,"login":"ci","type":"Bot"}}]' ;;
      *)            echo '[{"context":"ci/legacy","state":"success","created_at":"2026-07-16T19:10:05Z","creator":{"id":1,"login":"ci","type":"Bot"}}]' ;;
    esac ;;
  *) echo '{}' ;;
esac
EOF
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH"

# shellcheck disable=SC1091
. "$SCRIPT_DIR/ci-green-gate.sh"

pass=0; fail=0
t() {
  local name="$1" want="$2" rc=0
  export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
  ci_green_gate 42 o/r >"$TMP/out-$name" 2>"$TMP/err-$name" || rc=$?
  if [ "$rc" = "$want" ]; then pass=$((pass+1)); echo "ok   $name"
  else fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want)"; sed 's/^/  out: /' "$TMP/out-$name"; sed 's/^/  err: /' "$TMP/err-$name"; fi
}
has() {
  local f="$TMP/$2-$1"; [ "$2" = calls ] && f="$TMP/calls-$1.log"
  grep -qF -- "$3" "$f" 2>/dev/null || { echo "FAIL $1: $2 lacks '$3'"; fail=$((fail+1)); }
}
lacks() {
  local f="$TMP/$2-$1"; [ "$2" = calls ] && f="$TMP/calls-$1.log"
  if grep -qF -- "$3" "$f" 2>/dev/null; then echo "FAIL $1: $2 has '$3'"; fail=$((fail+1)); fi
}

GH_STUB_MODE=clean         t all-green-allows 0
GH_STUB_MODE=red-run       t failing-checkrun-blocks 2
GH_STUB_MODE=pending-run   t pending-checkrun-blocks 2
GH_STUB_MODE=red-status    t status-failure-blocks 2
GH_STUB_MODE=pend-status   t status-pending-blocks 2
GH_STUB_MODE=error-status  t status-error-blocks 2
GH_STUB_MODE=checkless     t checkless-pr-allows 0
GH_STUB_MODE=cr-pending-only t coderabbit-pending-does-not-block-ci-gate 0
GH_STUB_MODE=cr-foreign-context t foreign-creator-in-coderabbit-context-blocks 2
GH_STUB_MODE=superseded    t superseded-pending-status-allows 0
GH_STUB_MODE=error         t gh-pr-view-fails-rc3 3
GH_STUB_MODE=api-error     t api-error-fails-open 0
GH_STUB_MODE=status-api-error t status-api-error-fails-open 0
GH_STUB_MODE=quota-pause   t quota-paused-check-runs-block 2
has quota-paused-check-runs-block out "paused to save quota"
GH_STUB_MODE=status-quota-pause t quota-paused-statuses-block 2
has quota-paused-statuses-block out "paused to save quota"

GH_STUB_MODE=many-green    t over-100-all-green-allows 0
GH_STUB_MODE=exactly-100   t exactly-100-reads-empty-page-2-allows 0
GH_STUB_MODE=many-red-latest t over-100-one-latest-red-blocks 2
GH_STUB_MODE=cross-page-superseded t cross-page-superseded-red-allows 0
GH_STUB_MODE=rerun-red-then-green t rerun-red-then-green-allows 0
GH_STUB_MODE=rerun-green-then-red t rerun-green-then-red-blocks 2
GH_STUB_MODE=rerun-green-then-queued t rerun-green-then-queued-blocks 2
GH_STUB_MODE=other-app-same-name t other-app-same-name-red-blocks 2
GH_STUB_MODE=other-workflow-same-name t other-workflow-same-name-red-blocks 2
GH_STUB_MODE=same-workflow-new-suite-green t same-workflow-new-suite-green-allows 0
GH_STUB_MODE=cross-event-same-workflow t cross-event-same-workflow-red-blocks 2
GH_STUB_MODE=wf-map-unreadable t workflow-map-unreadable-judges-per-suite 2
GH_STUB_MODE=unknown-conclusion t unknown-conclusion-blocks 2
GH_STUB_MODE=idless-red-not-superseded t idless-red-not-superseded-blocks 2
GH_STUB_MODE=page2-api-error t page-2-api-error-blocks 2
GH_STUB_MODE=page2-parse-error t page-2-parse-error-blocks 2
GH_STUB_MODE=page-cap      t page-cap-blocks 2
GH_STUB_MODE=short-read    t total-count-short-read-blocks 2
GH_STUB_MODE=many-statuses-green t statuses-over-100-all-green-allows 0
GH_STUB_MODE=statuses-page2-pending t statuses-over-100-latest-pending-blocks 2
GH_STUB_MODE=statuses-cross-page-superseded t statuses-cross-page-superseded-allows 0
GH_STUB_MODE=statuses-page2-api-error t statuses-page-2-api-error-blocks 2
GH_STUB_MODE=superseded-shuffled t status-latest-by-id-not-order-allows 0
GH_STUB_MODE=unknown-state t unknown-status-state-blocks 2
GH_STUB_MODE=rerun-red-then-skipped t rerun-red-then-skipped-blocks 2
GH_STUB_MODE=rerun-green-then-skipped t rerun-green-then-skipped-allows 0
GH_STUB_MODE=fork-run-same-workflow t fork-run-same-workflow-does-not-clear-red 2
GH_STUB_MODE=no-suite-runs t no-suite-runs-judged-alone-blocks 2
GH_STUB_MODE=no-app-runs t no-app-runs-judged-alone-blocks 2
GH_STUB_MODE=wf-map-page2-fail t workflow-map-page-2-fail-judges-per-suite 2
GH_STUB_MODE=wf-map-missing-suite t workflow-map-missing-suite-judges-per-suite 2
GH_STUB_MODE=page2-reduce-error t page-2-reduction-parse-error-blocks 2
GH_STUB_MODE=dup-ids t duplicate-ids-across-pages-count-once-blocks 2
GH_STUB_MODE=statuses-page2-reduce-error t statuses-page-2-parse-error-blocks 2
GH_STUB_MODE=statuses-page-cap t statuses-page-cap-blocks 2
GH_STUB_MODE=statuses-combined-short t statuses-combined-count-short-blocks 2
GH_STUB_MODE=statuses-combined-error t statuses-combined-unreadable-blocks 2
GH_STUB_MODE=idless-status-not-superseded t idless-status-judged-alone-blocks 2
GH_STUB_MODE=rerun-green-red-then-skipped t rerun-green-red-then-skipped-blocks 2
GH_STUB_MODE=rerun-red-green-then-skipped t rerun-red-green-then-skipped-allows 0
GH_STUB_MODE=wf-run-no-head-repo t workflow-run-no-head-repo-judged-per-suite-blocks 2
GH_STUB_MODE=wf-run-no-event t workflow-run-no-event-judged-per-suite-blocks 2
GH_STUB_MODE=same-repo-other-pr t same-repo-other-pr-same-workflow-green-allows 0
GH_STUB_MODE=total-count-not-number t total-count-not-number-blocks 2
GH_STUB_MODE=coderabbit-red-checkrun t coderabbit-red-checkrun-does-not-block-allows 0

GH_STUB_MODE=red-run CI_MERGE_GATE_OK=1 t bypass-env-allows 0
[ -s "$TMP/calls-bypass-env-allows.log" ] && { echo "FAIL bypass called gh"; fail=$((fail+1)); }
unset CI_MERGE_GATE_OK
GH_STUB_MODE=red-run CR_PROFILE=none t cr-profile-none-still-blocks 2
unset CR_PROFILE

has failing-checkrun-blocks out "failing checks"
has pending-checkrun-blocks out "still running"
has status-failure-blocks out "commit status"
has gh-pr-view-fails-rc3 err "degraded"
has api-error-fails-open err "degraded"
has status-api-error-fails-open err "degraded"
has checkless-pr-allows err "degraded"
[ ! -s "$TMP/err-all-green-allows" ] || { echo "FAIL all-green emitted stderr"; cat "$TMP/err-all-green-allows"; fail=$((fail+1)); }
for ok_case in coderabbit-pending-does-not-block-ci-gate superseded-pending-status-allows \
    over-100-all-green-allows exactly-100-reads-empty-page-2-allows cross-page-superseded-red-allows \
    rerun-red-then-green-allows same-workflow-new-suite-green-allows statuses-over-100-all-green-allows \
    statuses-cross-page-superseded-allows status-latest-by-id-not-order-allows rerun-green-then-skipped-allows \
    rerun-red-green-then-skipped-allows same-repo-other-pr-same-workflow-green-allows coderabbit-red-checkrun-does-not-block-allows; do
    lacks "$ok_case" err "degraded"
done

has all-green-allows calls "commits/abc123/check-runs?filter=all&per_page=100&page=1"
has all-green-allows calls "commits/abc123/statuses?per_page=100&page=1"
lacks all-green-allows calls "actions/runs"
lacks all-green-allows calls "commits/abc123/status?"
has statuses-over-100-all-green-allows calls "commits/abc123/status?per_page=1"
has over-100-all-green-allows calls "check-runs?filter=all&per_page=100&page=2"
lacks over-100-all-green-allows calls "page=3"
has exactly-100-reads-empty-page-2-allows calls "check-runs?filter=all&per_page=100&page=2"
has over-100-one-latest-red-blocks out "job-120"
has rerun-green-then-red-blocks out "[build]"
has rerun-green-then-queued-blocks out "still running"
has other-workflow-same-name-red-blocks calls "actions/runs?head_sha=abc123"
has unknown-conclusion-blocks out "mystery-check"
has workflow-map-unreadable-judges-per-suite err "workflow-runs page 1 query failed"
lacks workflow-map-unreadable-judges-per-suite err "degraded"
for inc in page-2-api-error-blocks page-2-parse-error-blocks page-cap-blocks total-count-short-read-blocks statuses-page-2-api-error-blocks \
    page-2-reduction-parse-error-blocks statuses-page-2-parse-error-blocks statuses-page-cap-blocks statuses-combined-unreadable-blocks \
    total-count-not-number-blocks; do
    has "$inc" out "read incomplete"
done
[ "$(grep -c 'check-runs' "$TMP/calls-page-cap-blocks.log")" = 5 ] || { echo "FAIL page-cap read $(grep -c 'check-runs' "$TMP/calls-page-cap-blocks.log") pages, want 5"; fail=$((fail+1)); }
has statuses-over-100-latest-pending-blocks out "ci/late"
has unknown-status-state-blocks out "ci/odd"
has rerun-red-then-skipped-blocks out "[build]"
has fork-run-same-workflow-does-not-clear-red calls "actions/runs?head_sha=abc123"
has workflow-map-page-2-fail-judges-per-suite err "workflow-runs page 2 query failed"
has duplicate-ids-across-pages-count-once-blocks out "read 100 of 137 check-runs"
has statuses-combined-count-short-blocks out "read 14 of 15 status contexts"
has idless-status-judged-alone-blocks out "ci/a"
has rerun-green-red-then-skipped-blocks out "[build]"

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
