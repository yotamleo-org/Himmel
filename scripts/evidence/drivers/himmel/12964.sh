#!/usr/bin/env bash
# evidence: ledger-drift.sh replays a PR-shaped run at the shard count its logs show (20, not a fixed 8) and reports the retry seconds, so a retried suite that drifts the 20 shards is flagged while the same logs at 8 shards and a retry-free control pass
# verify: fix
# mutate: scripts/ci/ledger-drift.sh::if (shards + 0 == 0) shards = (maxidx > 0) ? maxidx : 8
set -u
# not-shown: a real CI run and its logs from https://cli.github.com/manual/gh_run_view; the logs here are synthetic 40-suite fixtures with one retried suite

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
ld="$tree/scripts/ci/ledger-drift.sh"
[ -f "$ld" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-12964.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/retry" "$w/clean"
mkdir -p "$w/retry" "$w/clean" || fail "cannot create fixture directories"
for i in $(seq 1 40); do printf 'scripts/x/test-%02d.sh\t100\n' "$i"; done > "$w/ledger.tsv"
: > "$w/tracked"
printf '# tiers\n' > "$w/tiers.tsv"
mklog() {
  local flake_sec=$1 i line
  for i in $(seq 1 40); do
    if [ "$i" -eq 1 ] && [ "$flake_sec" -gt 0 ]; then
      line="[FLAKE] scripts/x/test-01.sh (first run rc=1, passed on retry, ${flake_sec}s)"
    else
      line=$(printf '[PASS] scripts/x/test-%02d.sh (100s)' "$i")
    fi
    printf 'shell-unit-shard (ubuntu-latest, %d)\trun\t2026-12-18T00:00:00Z %s\n' $(((i - 1) % 20 + 1)) "$line"
  done
}
mklog 250 > "$w/retry/run-1.log"
mklog 0 > "$w/clean/run-1.log"

drift() { bash "$ld" --logs "$1" --ledger "$w/ledger.tsv" --tiers "$w/tiers.tsv" --tracked "$w/tracked" "${@:2}" 2>&1; }

echo "1. the retried run at the shard count its logs show"
out=$(drift "$w/retry"); rc=$?
printf '%s\n' "$out" | grep -oE 'shards=[0-9]+|retries=[0-9]+|slowest/floor=[0-9.]+' | sed -E 's|slowest/floor=|slowest over floor |; s/^([a-z]+)=/\1 /'
[ "$rc" -eq 1 ] || fail "the retried 20-shard run did not drift (rc $rc)"
[[ "$out" == *'shards=20 '* ]] || fail "the replay did not use the 20 shards of the logs"
[[ "$out" == *'retries=1 retry-seconds=150s'* ]] || fail "the retry seconds were not reported"

echo "2. the same logs at a fixed 8 shards"
drift "$w/retry" --shards 8 > /dev/null; rc8=$?
echo "exit code $rc8"
[ "$rc8" -eq 0 ] || fail "8 shards also flagged the run, so it proves no shard-count gap (rc $rc8)"

echo "3. a control without the retry"
drift "$w/clean" > /dev/null; rcc=$?
echo "exit code $rcc"
[ "$rcc" -eq 0 ] || fail "the retry-free control drifted (rc $rcc)"
echo "EVIDENCE-CLAIM holds"
