#!/usr/bin/env bash
# Promise: auto-go.sh part e rows (the carry and judge-delta rows) hold exactly as in test-auto-go.sh.
# selector: names test-auto-go.sh auto-go.sh go.sh go-gate.sh go-deliver.sh ready-go.sh ready-check.sh chain-plan-core.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-auto-go.sh" --part e
