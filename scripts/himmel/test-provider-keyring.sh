#!/usr/bin/env bash
# Promise: A second provider sign-in or a substituted API key must be refused.
# Platform guard: Linux/macOS, Bash 3.2+, Go with race detector and a C compiler.
set -uo pipefail

cd "$(dirname "$0")/../../controlplane" || exit 1
GOTOOLCHAIN=local go test -race -count=1 -v ./internal/keyring/... ./internal/provider/...
