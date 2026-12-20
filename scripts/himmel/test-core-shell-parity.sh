#!/usr/bin/env bash
# Promise: the native shell model and debug AST stay equal to ba::model and the station's shfmt.
# Platform guard: Linux/macOS, Bash 3.2+, Go, shfmt and jq.
set -uo pipefail

cd "$(dirname "$0")/../../core" || exit 1
command -v go >/dev/null || { echo "SKIP: Go is required for shell parity"; exit 0; }
for tool in shfmt jq; do
    command -v "$tool" >/dev/null && continue
    [ "${HIMMEL_REQUIRE_SHFMT:-}" != 1 ] || { echo "FAIL: $tool is required (HIMMEL_REQUIRE_SHFMT=1)"; exit 1; }
    echo "SKIP: $tool is required for shell parity"
    exit 0
done
go test -count=1 -v -run '^TestShellParity$' ./internal/shell
