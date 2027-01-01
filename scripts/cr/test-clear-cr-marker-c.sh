#!/usr/bin/env bash
# Promise: the rows of clear-review-marker.sh that test-clear-cr-marker.sh leaves to part c.
# selector: names test-clear-cr-marker.sh anchor-handoff.sh blast-scope.cjs claude-floor-review.sh claude-floor.mjs clear-review-marker.sh critic-first-pass.sh critic-pair.cjs critic-panel.sh finding-fingerprint.js floor-provenance.sh ledger-amend-auth.js ledger-append.sh review-round.sh set-impl-family.sh single-family.sh write-verdicts.sh .agents/skills/pr-check/SKILL.md scripts/check-ci.sh scripts/ci/ci-trust-paths.txt scripts/guardrails/lib.sh scripts/handover/critics.json scripts/handover/merge-on-green.sh scripts/handover/set-impl-family.sh scripts/handover/single-family.sh scripts/lib/chokepoint-seam-guard.sh scripts/lib/fixture-tempdir.sh scripts/lib/gh-quota.sh scripts/lib/git-clean.sh scripts/lib/load-dotenv.sh scripts/lib/merge-block-alert.sh scripts/lib/model-family.cjs scripts/lib/pair-scope.sh scripts/lib/prim.sh scripts/lib/red-control.sh scripts/lib/review-default-base.sh scripts/lib/review-merge-gate.sh scripts/lib/shared-branch-lock.sh scripts/lib/timeout-bin.sh scripts/lint/check-history-comments.sh scripts/lint/ticket-refs.awk
# shellcheck disable=SC2034
CM_PART=c
# shellcheck source=scripts/cr/test-clear-cr-marker.sh
. "$(dirname "$0")/test-clear-cr-marker.sh"
