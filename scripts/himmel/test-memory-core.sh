#!/usr/bin/env bash
# Promise: A broken or rule-like note must be named, and a note scan must never leave its store or write.
# Platform guard: Linux/macOS, Go (controlplane/go.mod) and a host C compiler for the race detector.
set -uo pipefail

cd "$(dirname "$0")/../../controlplane" || exit 1
if ! command -v go >/dev/null 2>&1; then
    echo "SKIP: Go toolchain unavailable"
    exit 0
fi
GOWORK=off GOPROXY=off go test -race -count=1 ./internal/memory/...
