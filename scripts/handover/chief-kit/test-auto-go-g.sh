#!/usr/bin/env bash
# Promise: auto-go.sh part g rows (the GO-withdraw and earlier-head rows) hold exactly as in test-auto-go.sh.
# selector: names test-auto-go.sh auto-go.sh go.sh go-gate.sh go-deliver.sh ready-go.sh ready-check.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-auto-go.sh" --part g
