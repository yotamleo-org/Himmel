#!/usr/bin/env bash
# Promise: a project inside another one stays as it was, and no plugin source of himmel is left in either of two projects (a part of test-uninstall-two-projects.sh).
# selector: names test-uninstall-two-projects.sh scripts/test-uninstall-two-projects.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-uninstall-two-projects.sh" --part c
