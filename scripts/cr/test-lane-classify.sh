#!/usr/bin/env bash
# Smoke test for scripts/cr/lane-classify.sh (WS7, spec D1.1).
# The suite is the spec: positive markers classify cheap; absence never does.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/cr/lane-classify.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$DIR/lane-classify.sh"
fail=0
check() { [ "$1" = "$2" ] || { echo "FAIL: got '$1' want '$2'"; fail=1; }; }
check "$(lane_classify glm/spike-a)"        claude   # glm/* is no longer a cheap-lane marker
check "$(lane_classify codex/hermes-task)"  cheap-codex
check "$(lane_classify feat/himmel-654)"    claude
check "$(lane_classify main)"               claude
check "$(lane_classify glmfoo)"             claude   # prefix must be a path segment, not substring
# CLI form matches sourced form
check "$(bash "$DIR/lane-classify.sh" codex/x)" cheap-codex
check "$(lane_classify_record feat/x native)"         claude
check "$(lane_classify_record feat/x native claudex)" cheap-codex
check "$(lane_classify_record feat/x codex)"          cheap-codex
check "$(lane_classify_record codex/x)"               cheap-codex
check "$(lane_classify_record feat/x deepseek)"       claude
check "$(lane_classify_record feat/x)"                claude
[ "$fail" -eq 0 ] && echo "PASS test-lane-classify" || exit 1
