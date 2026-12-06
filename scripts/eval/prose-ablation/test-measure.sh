#!/usr/bin/env bash
# scripts/eval/prose-ablation/test-measure.sh - suite for the hooks-on measurement harness: arm
# trees, run isolation, the leak audit, the pre-registered scoring rule, task selection and the
# coding-task grader. Fixture trees only: no network, no model, no billed call.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
command -v python3 >/dev/null 2>&1 || { echo "SKIP test-measure: python3 not on PATH"; exit 0; }
command -v git >/dev/null 2>&1 || { echo "SKIP test-measure: git not on PATH"; exit 0; }
# shellcheck source=../../lib/himmel-tmp.sh
. "$HERE/../../lib/himmel-tmp.sh" || { echo "test-measure: cannot load himmel-tmp.sh" >&2; exit 1; }
TMP="$(himmel_tmp_mkdir measure-test)" || { echo "test-measure: no scratch dir" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
export TMPDIR="$TMP" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset HIMMEL_BILLED_OK

OUT="$(python3 -I -B -W ignore::ResourceWarning "$HERE/measure/test_measure.py" 2>&1)"
RC=$?
printf '%s\n' "$OUT" | tail -n 25
if [ "$RC" -eq 0 ]; then echo "test-measure: ok"; else echo "test-measure: FAILED"; fi
exit "$RC"
