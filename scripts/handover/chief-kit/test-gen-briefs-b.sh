#!/usr/bin/env bash
# Promise: the rows of gen-briefs.py that test-gen-briefs.sh leaves to part b; set-up and shared rows run again here.
# shellcheck disable=SC2034
GB_PART=b
# shellcheck source=scripts/handover/chief-kit/test-gen-briefs.sh
. "$(dirname "$0")/test-gen-briefs.sh"
