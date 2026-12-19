#!/usr/bin/env bash
# Promise: Concurrent dispatches cannot spend the same headroom or release another owner's hold.
# Platform guard: Linux/macOS, Bash 3.2+, Go with race detector and a C compiler.
set -uo pipefail

cd "$(dirname "$0")/../../controlplane" || exit 2
export GOTOOLCHAIN=local
if ! awk -v have="$(go env GOVERSION 2>/dev/null || true)" '
    $1 == "go" {
        sub(/^go/, "", have)
        split(have, h, "."); split($2, n, ".")
        for (i = 1; i <= 3; i++)
            if (h[i]+0 != n[i]+0) exit !(h[i]+0 > n[i]+0)
    }
' go.mod; then
    echo "SKIP: go is absent or older than controlplane/go.mod"
    exit 0
fi
go test -race -count=1 -v ./internal/quota/...
