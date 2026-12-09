#!/usr/bin/env bash
# Promise: the HB, TK, RD and PL rows of test-chief-wait-duty.sh keep running in CI, in their own suite so neither half nears the 600 s cap.
set -u
DUTY_PART=b exec bash "$(cd "$(dirname "$0")" && pwd)/test-chief-wait-duty.sh"
