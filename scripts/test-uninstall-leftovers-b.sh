#!/usr/bin/env bash
# Promise: uninstall says so when a record or folder cannot be read or removed, as in test-uninstall-leftovers.sh.
# feature: install
# selector: names test-uninstall-leftovers.sh testlib-adopt-sequences.sh adopt.sh uninstall.sh settings.json .claude/settings.json docs/setup/settings-template.json scripts/adopt.sh scripts/himmel-doctor.sh scripts/himmelctl/bin.js scripts/lib/hermetic-path.sh scripts/uninstall.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-uninstall-leftovers.sh" --part b
