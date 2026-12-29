#!/usr/bin/env bash
# Promise: the gate rows of go.sh that test-go-gates.sh leaves to part b; the shared fixture runs again here.
export GO_GATES_PART=b
# shellcheck source=scripts/handover/chief-kit/test-go-gates.sh
. "$(dirname "$0")/test-go-gates.sh"
