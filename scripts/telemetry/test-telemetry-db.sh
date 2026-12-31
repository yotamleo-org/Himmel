#!/usr/bin/env bash
# Promise: Telemetry database regressions propagate a failing suite exit status.
# Platform guard (posix-bash): POSIX bash 3.2+.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
scratch="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp/telemetry-tests}"
mkdir -p "$scratch" || exit 1
root="$(mktemp -d "$scratch/telemetry-suite.XXXXXX")" || exit 1 # prim-ok: isolated SQLite fixture root
root="$(cd "$root" && pwd -P)" || exit 1
trap 'rm -rf -- "$root"' EXIT
mkdir "$root/home" "$root/tmp" "$root/t3" || exit 1
export HOME="$root/home" HIMMEL_TMP_ROOT="$root" HIMMEL_TELEMETRY_DB_DIR="$root/store"
export TMPDIR="$root/tmp" SQLITE_TMPDIR="$root/tmp" HIMMEL_USAGE_STORE="$root/usage" HIMMEL_EVAL_RUNS_LEDGER="$root/eval.jsonl"
export CR_LEDGER="$root/cr.jsonl" RUN_HOOK_CHAIN_RUN_LOG="$root/hooks.jsonl" HIMMEL_LEDGER_REGISTRY="$root/registry.json"
unset T3CODE_HOME
rc=0
bash ../lib/js-tests-end.sh -- node --test \
  tests/backup.test.mjs \
  tests/ingest-jsonl.test.mjs \
  tests/ingest-jsonl-resume.test.mjs \
  tests/read-ui.test.mjs \
  tests/schedule.test.mjs \
  tests/schema-catalog.test.mjs \
  tests/telemetry.test.mjs || rc=1
bash ../lib/js-tests-end.sh -- node --test tests/ingest-t3.test.mjs || rc=1
bash ../lib/js-tests-end.sh -- node --test ../observability/tests/registry-ingest-cli.test.mjs || rc=1
exit "$rc"
