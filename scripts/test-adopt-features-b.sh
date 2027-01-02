#!/usr/bin/env bash
# Promise: the native git gate holds in linked worktrees and behind symlinks, and the optional qmd and jira steps run only when asked, as in test-adopt-features.sh.
# selector: names test-adopt-features.sh adopt.sh adopt-test-fixture.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-adopt-features.sh" --part b
