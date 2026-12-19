#!/usr/bin/env bash
# Promise: ported EREs match grep -E on the shell corpus and reject backreferences.
# Platform guard: Linux/macOS, Bash 3.2+, Go and grep.
set -uo pipefail

cd "$(dirname "$0")/../../core" || exit 1
command -v go >/dev/null || { echo "SKIP: Go is required for regex parity"; exit 0; }
go test -count=1 -v -run '^TestRegexParity$' ./internal/shell
