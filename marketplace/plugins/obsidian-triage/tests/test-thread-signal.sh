#!/usr/bin/env bash
set -u
exec node "$(dirname "$0")/test-thread-signal.mjs"
