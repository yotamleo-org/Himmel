#!/usr/bin/env bash
# Promise: the native shell model and debug AST stay equal to ba::model and the station's shfmt.
# Platform guard: Linux/macOS, Bash 3.2+, Go, shfmt and jq.
set -uo pipefail

cd "$(dirname "$0")/../../core" || exit 1
command -v go >/dev/null || { echo "SKIP: Go is required for shell parity"; exit 0; }
go test -count=1 -v -run '^TestShellParity$' ./internal/shell
