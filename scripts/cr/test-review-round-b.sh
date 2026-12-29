#!/usr/bin/env bash
# Promise: the rows of review-round.sh that test-review-round.sh leaves to part b; set-up and early rows run again here.
# shellcheck disable=SC2034
RR_PART=b
# shellcheck source=scripts/cr/test-review-round.sh
. "$(dirname "$0")/test-review-round.sh"
