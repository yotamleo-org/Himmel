#!/usr/bin/env bash
# Promise: settings or a file saved while the installer fails or writes its note stay out of the commit of the repeat (a part of test-adopt-commit-repeat.sh).
# selector: names test-adopt-commit-repeat.sh scripts/test-adopt-commit-repeat.sh adopt-test-fixture.sh adopt-commit-fixture.sh settings.json scripts/lib/adopt-test-fixture.sh scripts/lib/adopt-commit-fixture.sh .claude/settings.json templates/luna-second-brain/_profiles/salus/.claude/settings.json
set -uo pipefail
exec bash "$(dirname "$0")/test-adopt-commit-repeat.sh" --part b
