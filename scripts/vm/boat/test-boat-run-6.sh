#!/usr/bin/env bash
# Promise: part 6 of the offline boat-run.sh driver cases passes in isolated namespaces.
# selector: names boat-run.sh boat-api.sh boat-gates.sh boat-ledger.sh boat-model.sh driver-cases.sh fake-boat-api.mjs netns.sh sshd-fixture.sh
# shellcheck source=test-boat-run.sh
. "$(dirname "$0")/test-boat-run.sh"
