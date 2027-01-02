#!/usr/bin/env bash
# Promise: the live-settings guard refuses and allows as in test-block-edit-live-settings.sh (the rows from 833 on).
# selector: names test-block-edit-live-settings.sh block-edit-live-settings.sh settings.json run-hook-with-bash.js impacted-suites.sh test-wizard-install-engine.sh block-write-into-main-checkout.sh ci-trust-paths.txt prs.json guest-exec.sh append-results.sh index.js provider-instances.sh himmel-update.sh skills.json himmel-tmp.sh codex.json gh-read.sh review-round.sh rulings-in-force.sh rulings-inbox.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-block-edit-live-settings.sh" --part c
