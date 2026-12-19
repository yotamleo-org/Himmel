#!/usr/bin/env bash
# Promise: auto-go.sh part c rows (the fixed-tree go.sh rows and the two-token read rows) hold exactly as in test-auto-go.sh.
# selector: names auto-go.sh go.sh go-gate.sh go-deliver.sh ready-go.sh ready-check.sh gh-read.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-auto-go.sh" --part c
