#!/usr/bin/env bash
# Promise: gate.sh refuses changed assets, unsafe file names, report links, FIFOs and a failing scanner, as in test-gate.sh.
# feature: evidence
# selector: names test-gate.sh gate.sh secret-scan.mjs himmel-tmp.sh scripts/evidence/test-gate.sh scripts/evidence/gate.sh scripts/evidence/secret-scan.mjs scripts/lib/himmel-tmp.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-gate.sh" --part b
