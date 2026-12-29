#!/usr/bin/env bash
# Promise: the rows of go.sh that test-go.sh leaves to part b; the shared fixture runs again here.
export GO_PART=b
# shellcheck source=scripts/handover/chief-kit/test-go.sh
. "$(dirname "$0")/test-go.sh"
