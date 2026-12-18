#!/usr/bin/env bash
# Promise: auto-go.sh part d rows (the late-verdict, no-flock and lock rows) hold exactly as in test-auto-go.sh.
# selector: names auto-go.sh go.sh go-gate.sh go-deliver.sh ready-go.sh ready-check.sh flock.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-auto-go.sh" --part d
