#!/usr/bin/env bash
# Test for scripts/ci/queue-latency.sh.
# A fake gh serves canned Actions API fixtures and applies the script's own
# --jq expression with real jq, so the filters are exercised, not stubbed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="${QUEUE_LATENCY_SCRIPT:-$ROOT/scripts/ci/queue-latency.sh}"
TMP="$(mktemp -d "${TMPDIR:-.}/himmel-test-queue-latency.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 2; }
TMP="$(cd "$TMP" && pwd -P)" || exit 2
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_QUOTA_DIR="$TMP/quota"
# shellcheck source=../lib/timeout-bin.sh
. "$ROOT/scripts/lib/timeout-bin.sh" 2>/dev/null

fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }
is()  { if [ "$3" = "$2" ]; then ok "$1"; else bad "$1: want '$2' got '$3'"; fi; }

mkdir -p "$TMP/bin" "$TMP/fx" "$TMP/env"
printf '%s\n' 'himmel_github_token_vm2=fixture_read_token' > "$TMP/env/.env"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
# fake gh: `gh api <path> --jq <expr>`; fixtures live in $FX.
[ -n "${FAKE_GH_FAIL:-}" ] && { echo "fake-gh: simulated API failure" >&2; exit 1; }
shift; path="$1"; shift
echo "$path $*" >> "$FX/calls.log"
if [ "${GH_TOKEN:-}" = fixture_read_token ]; then echo read >> "$FX/tokens.log"; else echo other >> "$FX/tokens.log"; fi
expr=""; paginate=""
while [ $# -gt 0 ]; do case "$1" in --jq) expr="$2"; shift 2 ;; --paginate) paginate=1; shift ;; *) shift ;; esac; done
case "$path" in
  *status=in_progress*) f="$FX/runs-in_progress.json" ;;
  *status=queued*)      f="$FX/runs-queued.json" ;;
  *status=pending*)     f="$FX/runs-pending.json"; [ -f "$f" ] || echo '{"workflow_runs":[]}' > "$f" ;;
  */runs/*/jobs*)       [ -z "${FAKE_GH_SLOW:-}" ] || sleep 8
                       id="${path#*/runs/}"; id="${id%%/*}"; f="$FX/jobs-$id.json" ;;
  *) echo "fake-gh: unsupported $path" >&2; exit 1 ;;
esac
[ -f "$f" ] || { echo "fake-gh: no fixture $f" >&2; exit 1; }
jq -r "$expr" < "$f" || exit 1
# gh applies --jq per page; count each page as a REST request.
page=2
while [ -n "$paginate" ] && [ -f "${f%.json}-p$page.json" ]; do
  echo "$path $* page=$page" >> "$FX/calls.log"
  jq -r "$expr" < "${f%.json}-p$page.json" || exit 1
  page=$((page + 1))
done
EOF
chmod +x "$TMP/bin/gh"

now=$(date +%s)
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
t10=$(iso $((now - 600)))
t3=$(iso $((now - 180)))

jobs_json() {
  local out='{"jobs":[' sep='' i
  for ((i = 0; i < $1; i++)); do out+="$sep{\"status\":\"in_progress\",\"labels\":[\"ubuntu-latest\"],\"created_at\":\"$t10\"}"; sep=','; done
  for ((i = 0; i < $2; i++)); do out+="$sep{\"status\":\"in_progress\",\"labels\":[\"macos-latest\"],\"created_at\":\"$t10\"}"; sep=','; done
  for ((i = 0; i < $3; i++)); do out+="$sep{\"status\":\"queued\",\"labels\":[\"ubuntu-latest\"],\"created_at\":\"$4\"}"; sep=','; done
  echo "$out]}"
}
runs_json() {
  local st="$1" out='{"workflow_runs":[' sep=''; shift
  for id in "$@"; do out+="$sep{\"id\":$id,\"status\":\"$st\",\"created_at\":\"$t10\"}"; sep=','; done
  echo "$out]}"
}
reset() { rm -f "$TMP"/fx/*; }
run() { GH_READ_ENV_ROOT="$TMP/env" FX="$TMP/fx" PATH="$TMP/bin:$PATH" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 45} bash "$SCRIPT" -R owner/repo 2> "$TMP/stderr"; }

reset
runs_json in_progress 39312674478 > "$TMP/fx/runs-in_progress.json"
runs_json queued > "$TMP/fx/runs-queued.json"
cat > "$TMP/fx/jobs-39312674478.json" <<'EOF'
{"total_count":1,"jobs":[{"id":118267302169,"run_id":39312674478,"workflow_name":"PR Title Lint","head_branch":"fix/acme-2053-hermes-cr-gate-parity","run_url":"https://api.github.com/repos/yotamleo-org/Himmel/actions/runs/39312674478","run_attempt":1,"node_id":"CR_kwDOS8WKNM8AAAAbiUfRGQ","head_sha":"965a4d4cf1aebd617f288d66f4fa5d284d34dc42","url":"https://api.github.com/repos/yotamleo-org/Himmel/actions/jobs/118267302169","html_url":"https://github.com/yotamleo-org/Himmel/actions/runs/39312674478/job/118267302169","status":"completed","conclusion":"success","created_at":"2026-10-19T19:41:11Z","started_at":"2026-10-19T20:05:52Z","completed_at":"2026-10-19T20:06:01Z","name":"pr-title-lint","steps":[{"name":"Set up job","status":"completed","conclusion":"success","number":1,"started_at":"2026-10-19T20:05:53Z","completed_at":"2026-10-19T20:05:54Z"},{"name":"Run actions/checkout@v7","status":"completed","conclusion":"success","number":2,"started_at":"2026-10-19T20:05:54Z","completed_at":"2026-10-19T20:05:58Z"},{"name":"Lint the PR title","status":"completed","conclusion":"success","number":3,"started_at":"2026-10-19T20:05:58Z","completed_at":"2026-10-19T20:05:58Z"},{"name":"Post Run actions/checkout@v7","status":"completed","conclusion":"success","number":6,"started_at":"2026-10-19T20:05:58Z","completed_at":"2026-10-19T20:05:59Z"},{"name":"Complete job","status":"completed","conclusion":"success","number":7,"started_at":"2026-10-19T20:05:59Z","completed_at":"2026-10-19T20:05:59Z"}],"check_run_url":"https://api.github.com/repos/yotamleo-org/Himmel/check-runs/118267302169","labels":["ubuntu-latest"],"runner_id":1000002305,"runner_name":"GitHub Actions 1000002305","runner_group_id":0,"runner_group_name":"GitHub Actions"}]}
EOF
out="$(unset CI_MAX_JOBS; run)"
is "real jobs payload uses Enterprise plan figure" "ci-queue: jobs_in_progress=0/500 macos=0/5 queued=0 oldest_wait=0m" "$out"
if grep -q 'source=default:github-enterprise' "$TMP/stderr"; then ok "default cap source logged"; else bad "default cap source missing"; fi
out="$(CI_MAX_JOBS=500 run)"
if grep -q 'source=env:CI_MAX_JOBS' "$TMP/stderr"; then ok "explicit plan-sized cap keeps env provenance"; else bad "explicit cap source missing"; fi
for cap in 0 00 abc ''; do
  out="$(CI_MAX_JOBS="$cap" run)"
  is "invalid cap '$cap' falls back to Enterprise figure" "ci-queue: jobs_in_progress=0/500 macos=0/5 queued=0 oldest_wait=0m" "$out"
  if grep -q 'source=default:github-enterprise' "$TMP/stderr"; then ok "invalid cap '$cap' logs default source"; else bad "invalid cap '$cap' source missing"; fi
done

reset
ids=()
for ((id = 1; id <= 33; id++)); do
  ids+=("$id")
  jobs_json 2 0 1 "$t10" > "$TMP/fx/jobs-$id.json"
done
runs_json in_progress "${ids[@]}" > "$TMP/fx/runs-in_progress.json"
runs_json queued > "$TMP/fx/runs-queued.json"
out="$(CI_MAX_JOBS=500 run)"
is "sampled waiting below cap remains parser-compatible" $'ci-queue: jobs_in_progress=64/500 macos=0/5 queued=32 oldest_wait=10m\nci-queue: sampled=true' "$out"
for id in "${ids[@]}"; do jobs_json 2 0 0 "$t10" > "$TMP/fx/jobs-$id.json"; done
out="$(CI_MAX_JOBS=60 run)"
is "sampled no-wait count above cap stays partial" "ci-queue: jobs_in_progress=64/60 macos=0/5 queued=0 oldest_wait=0m sampled=true" "$out"

if [ "${1:-}" = --cap ]; then
  if [ "$fails" -eq 0 ]; then echo "PASSED"; exit 0; else echo "FAILED=$fails"; exit 1; fi
fi

for count in 150 400; do
  reset
  runs_json in_progress > "$TMP/fx/runs-in_progress.json"
  page=1; ids=()
  for ((id = 1; id <= count; id++)); do
    ids+=("$id")
    jobs_json 1 0 1 "$t10" > "$TMP/fx/jobs-$id.json"
    if [ "${#ids[@]}" -eq 100 ] || [ "$id" -eq "$count" ]; then
      f="$TMP/fx/runs-queued.json"
      [ "$page" -eq 1 ] || f="$TMP/fx/runs-queued-p$page.json"
      runs_json queued "${ids[@]}" > "$f"
      page=$((page + 1)); ids=()
    fi
  done
  started=$SECONDS
  out="$(run)"; rc=$?
  elapsed=$((SECONDS - started))
  is "$count runs: finishes inside tick timeout" "0" "$rc"
  if [ "$elapsed" -lt 45 ]; then ok "$count runs: elapsed ${elapsed}s below 45s"; else bad "$count runs: elapsed ${elapsed}s"; fi
  calls=$(grep -c '^repos/' "$TMP/fx/calls.log")
  if [ "$calls" -le 38 ]; then ok "$count runs: $calls REST requests within 38/probe budget"; else bad "$count runs: $calls REST requests exceeds 38/probe budget"; fi
  is "$count runs: bounded jobs reads" "32" "$(grep -c '/jobs?' "$TMP/fx/calls.log")"
  is "$count runs: partial waiting counts labelled" $'ci-queue: jobs_in_progress=32/500 macos=0/5 queued=32 oldest_wait=10m\nci-queue: sampled=true' "$out"
  is "$count runs: uses read token" "0" "$(grep -c '^other$' "$TMP/fx/tokens.log")"
done

for count in 75 150; do
  reset
  ids=()
  for ((id = 1; id <= count; id++)); do
    ids+=("$id")
    jobs_json 2 0 1 "$t10" > "$TMP/fx/jobs-$id.json"
  done
  runs_json in_progress "${ids[@]}" > "$TMP/fx/runs-in_progress.json"
  runs_json queued > "$TMP/fx/runs-queued.json"
  out="$(CI_MAX_JOBS=60 run)"
  is "$count runs: observed waiting remains parser-compatible" $'ci-queue: jobs_in_progress=64/60 macos=0/5 queued=32 oldest_wait=10m\nci-queue: sampled=true' "$out"
done

if [ -n "$_TIMEOUT_BIN" ]; then
  reset
  runs_json in_progress 1 > "$TMP/fx/runs-in_progress.json"; runs_json queued > "$TMP/fx/runs-queued.json"
  jobs_json 1 0 0 "$t10" > "$TMP/fx/jobs-1.json"
  started=$SECONDS
  out="$(FAKE_GH_SLOW=1 run)"
  elapsed=$((SECONDS - started))
  is "slow jobs call times out as unknown" "ci-queue: unknown" "$out"
  if [ "$elapsed" -lt 7 ]; then ok "slow jobs call cut off before completion"; else bad "slow jobs call took ${elapsed}s"; fi
fi

reset
mkdir -p "$TMP/no-timeout"
printf '#!/bin/sh\nexit 1\n' > "$TMP/no-timeout/timeout"
cp "$TMP/no-timeout/timeout" "$TMP/no-timeout/gtimeout"
chmod +x "$TMP/no-timeout/timeout" "$TMP/no-timeout/gtimeout"
runs_json in_progress > "$TMP/fx/runs-in_progress.json"; runs_json queued > "$TMP/fx/runs-queued.json"
mkdir -p "$TMP/no-timeout/scripts/ci" || exit 1
cp "$SCRIPT" "$TMP/no-timeout/scripts/ci/queue-latency.sh" || exit 1
cp -R "$ROOT/scripts/lib" "$TMP/no-timeout/scripts/lib" || exit 1
rm "$TMP/no-timeout/scripts/lib/shims/timeout" || exit 1
out="$(SCRIPT="$TMP/no-timeout/scripts/ci/queue-latency.sh" PATH="$TMP/no-timeout:$PATH" run)"
is "no timeout binary reports unknown" "ci-queue: unknown" "$out"
if [ ! -e "$TMP/fx/calls.log" ]; then ok "no timeout binary makes no API calls"; else bad "no timeout binary ran gh unbounded"; fi

reset
runs_json in_progress > "$TMP/fx/runs-in_progress.json"; runs_json queued > "$TMP/fx/runs-queued.json"
for cap in 0 00 abc ''; do
  out="$(CI_MAX_JOBS="$cap" run)"
  is "bad CI_MAX_JOBS '$cap': default" "ci-queue: jobs_in_progress=0/500 macos=0/5 queued=0 oldest_wait=0m" "$out"
  if grep -q 'invalid CI_MAX_JOBS' "$TMP/stderr"; then ok "bad CI_MAX_JOBS '$cap': warning"; else bad "bad CI_MAX_JOBS '$cap': no warning"; fi
done
out="$(CI_MAX_JOBS=20 run)"
is "nondefault cap preserves stdout" "ci-queue: jobs_in_progress=0/20 macos=0/5 queued=0 oldest_wait=0m" "$out"
if grep -q 'CI_MAX_JOBS=20' "$TMP/stderr"; then ok "nondefault cap logged"; else bad "nondefault cap not logged"; fi

if [ "${1:-}" = --budget ]; then
  if [ "$fails" -eq 0 ]; then echo "PASSED"; exit 0; else echo "FAILED=$fails"; exit 1; fi
fi

if bash -n "$SCRIPT"; then ok "syntax (bash -n)"; else bad "syntax"; fi

reset
runs_json in_progress > "$TMP/fx/runs-in_progress.json"; runs_json queued > "$TMP/fx/runs-queued.json"
out="$(run)"
is "idle" "ci-queue: jobs_in_progress=0/500 macos=0/5 queued=0 oldest_wait=0m" "$out"

reset
runs_json in_progress 1 2 > "$TMP/fx/runs-in_progress.json"; runs_json queued 3 > "$TMP/fx/runs-queued.json"
jobs_json 12 0 0 "$t10" > "$TMP/fx/jobs-1.json"
jobs_json 8 0 0 "$t10" > "$TMP/fx/jobs-2.json"
jobs_json 0 0 2 "$t10" > "$TMP/fx/jobs-3.json"
out="$(run)"
is "20 running, 2 queued" "ci-queue: jobs_in_progress=20/500 macos=0/5 queued=2 oldest_wait=10m" "$out"

reset
runs_json in_progress 1 > "$TMP/fx/runs-in_progress.json"; runs_json queued > "$TMP/fx/runs-queued.json"
jobs_json 3 5 0 "$t3" > "$TMP/fx/jobs-1.json"
out="$(run)"
is "macOS 5/5" "ci-queue: jobs_in_progress=8/500 macos=5/5 queued=0 oldest_wait=0m" "$out"

reset
runs_json in_progress 1 > "$TMP/fx/runs-in_progress.json"; runs_json queued 1 > "$TMP/fx/runs-queued.json"
jobs_json 2 0 0 "$t3" > "$TMP/fx/jobs-1.json"
out="$(run)"
case "$out" in *jobs_in_progress=2/500*) ok "dedupe run listed twice" ;; *) bad "dedupe: $out" ;; esac

reset
runs_json in_progress > "$TMP/fx/runs-in_progress.json"; runs_json queued 7 8 > "$TMP/fx/runs-queued.json"
echo '{"jobs":[]}' > "$TMP/fx/jobs-7.json"; echo '{"jobs":[]}' > "$TMP/fx/jobs-8.json"
out="$(run)"
is "queued runs with 0 jobs" "ci-queue: jobs_in_progress=0/500 macos=0/5 queued=2 oldest_wait=10m" "$out"

reset
ids=(); for ((i = 0; i < 72; i++)); do ids+=($((100 + i))); done
runs_json in_progress 1 2 3 > "$TMP/fx/runs-in_progress.json"; runs_json queued "${ids[@]}" > "$TMP/fx/runs-queued.json"
for i in 1 2 3; do jobs_json 5 0 0 "$t10" > "$TMP/fx/jobs-$i.json"; done
for id in "${ids[@]}"; do jobs_json 1 0 1 "$t10" > "$TMP/fx/jobs-$id.json"; done
out="$(run)"
is "75 runs: in-progress first, labelled lower bounds" $'ci-queue: jobs_in_progress=44/500 macos=0/5 queued=29 oldest_wait=10m\nci-queue: sampled=true' "$out"

reset
runs_json in_progress > "$TMP/fx/runs-in_progress.json"; runs_json queued > "$TMP/fx/runs-queued.json"
runs_json pending 5 6 7 > "$TMP/fx/runs-pending.json"
for id in 5 6 7; do echo '{"jobs":[]}' > "$TMP/fx/jobs-$id.json"; done
out="$(run)"
is "pending runs counted" "ci-queue: jobs_in_progress=0/500 macos=0/5 queued=3 oldest_wait=10m" "$out"

reset
runs_json in_progress > "$TMP/fx/runs-in_progress.json"; runs_json queued > "$TMP/fx/runs-queued.json"
out="$(CI_MAX_JOBS=20 run)"
is "CI_MAX_JOBS override" "ci-queue: jobs_in_progress=0/20 macos=0/5 queued=0 oldest_wait=0m" "$out"
out="$(CI_MAX_JOBS=abc run)"
is "non-numeric CI_MAX_JOBS -> default" "ci-queue: jobs_in_progress=0/500 macos=0/5 queued=0 oldest_wait=0m" "$out"

reset
runs_json in_progress > "$TMP/fx/runs-in_progress.json"; runs_json queued 39312674478 > "$TMP/fx/runs-queued.json"
cat > "$TMP/fx/jobs-39312674478.json" <<'EOF'
{"total_count":1,"jobs":[{"id":118267302169,"run_id":39312674478,"workflow_name":"PR Title Lint","head_branch":"fix/acme-2053-hermes-cr-gate-parity","run_url":"https://api.github.com/repos/yotamleo-org/Himmel/actions/runs/39312674478","run_attempt":1,"node_id":"CR_kwDOS8WKNM8AAAAbiUfRGQ","head_sha":"965a4d4cf1aebd617f288d66f4fa5d284d34dc42","url":"https://api.github.com/repos/yotamleo-org/Himmel/actions/jobs/118267302169","html_url":"https://github.com/yotamleo-org/Himmel/actions/runs/39312674478/job/118267302169","status":"queued","conclusion":null,"created_at":"2026-10-19T19:41:11Z","started_at":"2026-10-19T19:41:11Z","completed_at":null,"name":"pr-title-lint","steps":[],"check_run_url":"https://api.github.com/repos/yotamleo-org/Himmel/check-runs/118267302169","labels":["ubuntu-latest"],"runner_id":0,"runner_name":"","runner_group_id":0,"runner_group_name":""}]}
EOF
out="$(run)"
case "$out" in "ci-queue: jobs_in_progress=0/500 macos=0/5 queued=1 oldest_wait="*) ok "real jobs payload" ;; *) bad "real jobs payload: $out" ;; esac

reset
runs_json in_progress > "$TMP/fx/runs-in_progress.json"; : > "$TMP/fx/runs-queued.json"
out="$(run)"
is "empty-body queued listing -> unknown" "ci-queue: unknown" "$out"
reset
: > "$TMP/fx/runs-in_progress.json"; runs_json queued > "$TMP/fx/runs-queued.json"
out="$(run)"
is "empty-body in_progress listing -> unknown" "ci-queue: unknown" "$out"

reset
runs_json in_progress > "$TMP/fx/runs-in_progress.json"; echo '{"workflow_runs":{}}' > "$TMP/fx/runs-queued.json"
out="$(run)"
is "non-array workflow_runs -> unknown" "ci-queue: unknown" "$out"

reset
runs_json in_progress 1 > "$TMP/fx/runs-in_progress.json"; runs_json queued > "$TMP/fx/runs-queued.json"
: > "$TMP/fx/jobs-1.json"
out="$(run)"
is "empty-body jobs listing -> unknown" "ci-queue: unknown" "$out"

reset
runs_json in_progress > "$TMP/fx/runs-in_progress.json"; runs_json queued > "$TMP/fx/runs-queued.json"
out="$(run)"
is "runs listings carry --paginate" "3" "$(grep -c 'actions/runs?status=.*--paginate' "$TMP/fx/calls.log")"

reset
runs_json in_progress 1 > "$TMP/fx/runs-in_progress.json"; runs_json in_progress 2 > "$TMP/fx/runs-in_progress-p2.json"
runs_json queued > "$TMP/fx/runs-queued.json"
jobs_json 3 0 0 "$t3" > "$TMP/fx/jobs-1.json"; jobs_json 4 0 0 "$t3" > "$TMP/fx/jobs-2.json"
out="$(run)"
is "run on listing page two counted" "ci-queue: jobs_in_progress=7/500 macos=0/5 queued=0 oldest_wait=0m" "$out"

reset
runs_json in_progress 1 > "$TMP/fx/runs-in_progress.json"; runs_json queued > "$TMP/fx/runs-queued.json"
echo '{"total_count":150,"jobs":[]}' > "$TMP/fx/jobs-1.json"
out="$(run)"
is "truncated jobs page -> unknown" "ci-queue: unknown" "$out"

reset
runs_json in_progress 1 > "$TMP/fx/runs-in_progress.json"; runs_json queued > "$TMP/fx/runs-queued.json"
echo '{"total_count":0,"jobs":{}}' > "$TMP/fx/jobs-1.json"
out="$(run)"
is "non-array jobs -> unknown" "ci-queue: unknown" "$out"

reset
out="$(FAKE_GH_FAIL=1 run)"; rc=$?
is "API error -> unknown" "ci-queue: unknown" "$out"
is "API error -> rc 0" "0" "$rc"

reset
runs_json in_progress 1 > "$TMP/fx/runs-in_progress.json"; runs_json queued > "$TMP/fx/runs-queued.json"
out="$(run)"
is "per-run jobs failure -> unknown" "ci-queue: unknown" "$out"

if [ -n "$_TIMEOUT_BIN" ]; then
  "$_TIMEOUT_BIN" 5 bash "$SCRIPT" -R >/dev/null 2>&1; rc=$?
  is "-R without value exits 2" "2" "$rc"
else
  echo "skip - -R without value: no timeout binary"
fi

echo "---"
if [ "$fails" -eq 0 ]; then echo "PASSED"; exit 0; else echo "FAILED=$fails"; exit 1; fi
