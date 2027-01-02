#!/usr/bin/env bash
# Promise: the live-settings guard refuses and allows as in test-block-edit-live-settings.sh (the rows from 457 on).
# selector: names scripts/hooks/test-block-edit-live-settings.sh scripts/hooks/block-edit-live-settings.sh .claude/settings.json scripts/hooks/run-hook-with-bash.js scripts/cr/impacted-suites.sh scripts/himmelctl/test/test-wizard-install-engine.sh scripts/hooks/block-write-into-main-checkout.sh scripts/ci/ci-trust-paths.txt prs.json scripts/vm/guest-exec.sh scripts/handover/chief-kit/append-results.sh index.js scripts/t3/provider-instances.sh scripts/himmel-update.sh .agents/skills.json scripts/lib/himmel-tmp.sh scripts/harnesses/codex.json scripts/lib/gh-read.sh scripts/cr/review-round.sh scripts/handover/chief-kit/rulings-in-force.sh scripts/handover/rulings-inbox.sh .claude/commands/pr-check.md .agents/hooks.json
set -uo pipefail
exec bash "$(dirname "$0")/test-block-edit-live-settings.sh" --part b
