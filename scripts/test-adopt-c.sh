#!/usr/bin/env bash
# Promise: adopt.sh leaves its own clone alone, prints its footprint, writes the uninstall bundle and follows the router, as in test-adopt.sh.
# selector: names test-adopt.sh adopt.sh adopt-test-fixture.sh block-edit-on-main.sh worktree.sh project-mode.sh settings.json check-commit-msg.sh uninstall.sh standalone.js route.mjs
set -uo pipefail
exec bash "$(dirname "$0")/test-adopt.sh" --part c
