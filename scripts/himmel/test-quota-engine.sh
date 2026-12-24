#!/usr/bin/env bash
# Promise: Concurrent dispatches cannot spend the same headroom or release another owner's hold.
# Platform guard: Linux/macOS, Bash 3.2+, Go with race detector and a C compiler.
set -uo pipefail

cd "$(dirname "$0")/../../controlplane" || exit 2
export GOTOOLCHAIN=local
if ! awk -v have="$(cd / && go env GOVERSION 2>/dev/null)" '$1 == "go" { sub(/^go/, "", have); split(have, h, "."); split($2, n, "."); for (i = 1; i <= 3; i++) if (h[i]+0 != n[i]+0) exit !(h[i]+0 > n[i]+0) }' go.mod; then
    [ "$(uname -s)" = Linux ] || { echo "SKIP: Go toolchain unavailable"; exit 0; }
    image=docker.io/library/golang:1.27.5-alpine
    podman image exists "$image" 2>/dev/null || { echo "SKIP: Go toolchain unavailable"; exit 0; }
    # shellcheck source=scripts/lib/prim.sh
    . ../scripts/lib/prim.sh || exit 1
    scratch="$(tmpdir)" || exit 1
    trap 'rm -rf "$scratch"' EXIT
    podman run --rm --pull=never --network=none "$image" tar -C /usr/local -cf - go | tar -C "$scratch" -xf - || exit 1
    export PATH="$scratch/go/bin:$PATH"
fi
go test -race -count=1 -v ./internal/quota/...
