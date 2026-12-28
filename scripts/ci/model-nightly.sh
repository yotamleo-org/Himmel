#!/usr/bin/env bash
# scripts/ci/model-nightly.sh -- the body of .github/workflows/model-nightly.yml.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

if [ -z "${OPENROUTER_TEST_API_KEY:-}" ]; then
  echo "::error::no key set: OPENROUTER_TEST_API_KEY is empty, so no model check ran"
  exit 1
fi

# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
out="$(tmpdir)" || exit 1
trap 'rm -rf "$out"' EXIT

scrub() {
  sed -u -E -e 's/\$-?[0-9][0-9,]*(\.[0-9]+)?([eE]-?[0-9]+)?/$-/g' \
    -e 's/(MAX_[A-Z_]+|OPENROUTER_MIN_CREDIT_USD)=[0-9.]+/\1=-/g' \
    -e 's/##\[/## [/g'
}

bash "$ROOT/scripts/verify/openrouter-slim-runner.sh" --family all --billed --out "$out/llm-slim.json" 2>&1 | scrub
rc=$?

if [ -f "$out/llm-slim.json" ]; then
  jq -r '.cases[] | select(.pass | not) | "failed: \(.family) \(.id): \(.detail)" | gsub("[\r\n]+"; " ")' "$out/llm-slim.json" \
    | scrub || { [ "$rc" -ne 0 ] || rc=1; }
fi
exit "$rc"
