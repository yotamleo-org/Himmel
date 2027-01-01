#!/usr/bin/env bash
# Promise: archive cutover preserves every occurrence
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
scratch="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp/telemetry-tests}"
mkdir -p "$scratch" || exit 1
root="$(mktemp -d "$scratch/archive-suite.XXXXXX")" || exit 1 # prim-ok: isolated archive fixture root
root="$(cd "$root" && pwd -P)" || exit 1
trap 'rm -rf -- "$root"' EXIT
mkdir "$root/home" "$root/tmp" "$root/t3" || exit 1
export HOME="$root/home" HIMMEL_TMP_ROOT="$root" HIMMEL_TELEMETRY_DB_DIR="$root/store"
export TMPDIR="$root/tmp" SQLITE_TMPDIR="$root/tmp" HIMMEL_USAGE_STORE="$root/usage" HIMMEL_EVAL_RUNS_LEDGER="$root/eval.jsonl"
export CR_LEDGER="$root/cr.jsonl" RUN_HOOK_CHAIN_RUN_LOG="$root/hooks.jsonl" HIMMEL_LEDGER_REGISTRY="$root/registry.json"
export T3CODE_HOME="$root/t3"
bash "$DIR/../lib/js-tests-end.sh" -- node --max-old-space-size=256 --test "$DIR/tests/ledger-archive.test.mjs" "$DIR/tests/ledger-archive-crash.test.mjs"
