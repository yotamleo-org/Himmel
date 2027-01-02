#!/usr/bin/env bash
# Promise: adopt.sh leaves its own clone alone, prints its footprint, writes the uninstall bundle and follows the router, as in test-adopt.sh.
# feature: install
# selector: names test-adopt.sh adopt.sh adopt-test-fixture.sh block-edit-on-main.sh worktree.sh project-mode.sh settings.json check-commit-msg.sh uninstall.sh standalone.js route.mjs .claude/commands/worktree.md .claude/settings.json docs/adoption-trail-levels.html docs/setup/settings-template.json scripts/adopt.sh scripts/guardrails/lib.sh scripts/hooks/block-edit-on-main.sh scripts/hooks/check-commit-msg.sh scripts/lanes/route.mjs scripts/lib/adopt-test-fixture.sh scripts/lib/git-clean.sh scripts/lib/hermetic-path.sh scripts/lib/project-mode.sh scripts/uninstall.sh scripts/worktree.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-adopt.sh" --part c
