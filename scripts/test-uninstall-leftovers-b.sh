#!/usr/bin/env bash
# Promise: uninstall says so when a record or folder cannot be read or removed, as in test-uninstall-leftovers.sh.
# selector: names test-uninstall-leftovers.sh testlib-adopt-sequences.sh adopt.sh uninstall.sh settings.json
set -uo pipefail
exec bash "$(dirname "$0")/test-uninstall-leftovers.sh" --part b
