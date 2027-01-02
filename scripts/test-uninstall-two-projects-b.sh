#!/usr/bin/env bash
# Promise: with --project one project is taken out and the other stays as it was, and plugin sources you changed stay and are named (a part of test-uninstall-two-projects.sh).
# selector: names test-uninstall-two-projects.sh scripts/test-uninstall-two-projects.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-uninstall-two-projects.sh" --part b
