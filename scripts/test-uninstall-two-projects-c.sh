#!/usr/bin/env bash
# Promise: a project inside another one stays as it was, and no plugin source of himmel is left in either of two projects (a part of test-uninstall-two-projects.sh).
# selector: names test-uninstall-two-projects.sh scripts/test-uninstall-two-projects.sh testlib-adopt-sequences.sh settings.json adopt.sh uninstall.sh check-ci.sh uninstall-plugins.sh seed-worktree-local.sh scripts/tests/testlib-adopt-sequences.sh .claude/settings.json templates/luna-second-brain/_profiles/salus/.claude/settings.json scripts/adopt.sh scripts/uninstall.sh scripts/check-ci.sh scripts/machine-setup/uninstall-plugins.sh scripts/lib/seed-worktree-local.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-uninstall-two-projects.sh" --part c
