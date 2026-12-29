#!/usr/bin/env bash
set -u
exec node "$(dirname "$0")/test-x-thread-follow.mjs"
