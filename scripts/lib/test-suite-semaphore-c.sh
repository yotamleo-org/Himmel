#!/usr/bin/env bash
# Promise: a busy report names one retry command, both slot folders are kept in step, and of two racers one gets in (a part of test-suite-semaphore.sh).
# selector: names test-suite-semaphore.sh scripts/lib/test-suite-semaphore.sh portable-time.sh quiet-run.sh run-shell-tests.sh suite-semaphore.sh proc-tree.sh testlib-late-mkdir.sh scripts/lib/portable-time.sh scripts/quiet-run.sh scripts/ci/run-shell-tests.sh scripts/lib/suite-semaphore.sh scripts/lib/proc-tree.sh scripts/lib/testlib-late-mkdir.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-suite-semaphore.sh" --part c
