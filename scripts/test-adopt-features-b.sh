#!/usr/bin/env bash
# Promise: the native git gate holds in linked worktrees and behind symlinks, and the optional qmd and jira steps run only when asked, as in test-adopt-features.sh.
# feature: install
# selector: names test-adopt-features.sh adopt.sh adopt-test-fixture.sh docs/setup/settings-template.json scripts/adopt.sh scripts/lib/adopt-test-fixture.sh scripts/lib/git-clean.sh scripts/lib/hermetic-path.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-adopt-features.sh" --part b
