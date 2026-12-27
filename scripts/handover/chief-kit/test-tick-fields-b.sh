#!/usr/bin/env bash
# Promise: the tick field rows of part b hold exactly as in test-tick-fields.sh.
# selector: names tick.sh owe.sh tick-test-fixture.sh test-tick-fields.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-tick-fields.sh" --part b
