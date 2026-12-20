#!/usr/bin/env bash
# Promise: one confirmed digest files at most one ticket; SKIPs without go or its C compiler.
set -uo pipefail
cd "$(dirname "$0")/../../controlplane" || exit 1
export GOWORK=off GOPROXY=off
command -v go >/dev/null 2>&1 || { echo "SKIP: go toolchain unavailable"; exit 0; }
command -v gcc >/dev/null 2>&1 || command -v clang >/dev/null 2>&1 || { echo "SKIP: no C compiler for go test -race"; exit 0; }
go test -race -count=1 ./internal/ticket/...
