#!/usr/bin/env bash
# Promise: a file made executable between two runs stays out of the install commit until its mode is back (a part of test-adopt-commit-repeat.sh).
# selector: names test-adopt-commit-repeat.sh scripts/test-adopt-commit-repeat.sh adopt-test-fixture.sh adopt-commit-fixture.sh settings.json scripts/lib/adopt-test-fixture.sh scripts/lib/adopt-commit-fixture.sh .claude/settings.json templates/luna-second-brain/_profiles/salus/.claude/settings.json
set -uo pipefail
exec bash "$(dirname "$0")/test-adopt-commit-repeat.sh" --part c
