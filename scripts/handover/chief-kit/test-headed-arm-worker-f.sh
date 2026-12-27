#!/usr/bin/env bash
# Promise: the launcher's brake, lane, profile and environment checks run on the pull request.
# selector: names headed-arm-worker.sh test-headed-arm-worker.sh testlib-headed-arm-worker.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-headed-arm-worker.sh" --part-f
