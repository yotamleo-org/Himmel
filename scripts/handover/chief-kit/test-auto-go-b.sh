#!/usr/bin/env bash
# Promise: auto-go.sh part b rows (the go.sh hand-off, verdict and carry rows) hold exactly as in test-auto-go.sh.
# selector: names auto-go.sh go.sh go-gate.sh go-deliver.sh ready-go.sh ready-check.sh chain-plan-core.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-auto-go.sh" --part b
