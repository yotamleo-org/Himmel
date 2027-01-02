#!/usr/bin/env bash
# Promise: chief.sh arms, hands over and refuses as in test-chief-b.sh (the rows from 88 on).
# selector: names test-chief-b.sh chief.sh testlib-chief.sh chief-wait.sh action-zero.sh himmel-doctor.sh 9649.sh usage-preflight.sh rulings-in-force.sh rulings-inbox.sh live-state.sh queue-lock.sh permission-test.sh host-caps.sh timeout-bin.sh himmel-tmp.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-chief-b.sh" --part b
