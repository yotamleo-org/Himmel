#!/usr/bin/env bash
# scripts/himmel/test-route-engine.sh - go vet and the race tests of controlplane/internal/route.
# Promise: A route change that launches without an admit verdict, or lets an author review itself, would go unnoticed.
# Platform guard: Linux/macOS bash 3.2+, the Go version of controlplane/go.mod and a C compiler; SKIP without Go.
set -uo pipefail

cd "$(dirname "$0")/../../controlplane" || exit 2
export GOTOOLCHAIN=local GOWORK=off
if ! awk -v have="$(cd / && go env GOVERSION 2>/dev/null)" '$1 == "go" { sub(/^go/, "", have); split(have, h, "."); split($2, n, "."); for (i = 1; i <= 3; i++) if (h[i]+0 != n[i]+0) exit !(h[i]+0 > n[i]+0) }' go.mod; then
    [ "$(uname -s)" = Linux ] || { echo "SKIP: Go toolchain unavailable"; exit 0; }
    image=docker.io/library/golang:$(awk '$1 == "go" { print $2 }' go.mod)-alpine
    podman image exists "$image" 2>/dev/null || { echo "SKIP: Go toolchain unavailable"; exit 0; }
    # shellcheck source=scripts/lib/prim.sh
    . ../scripts/lib/prim.sh || exit 1
    scratch="$(tmpdir)" || exit 1
    trap 'rm -rf "$scratch"' EXIT
    podman run --rm --pull=never --network=none "$image" tar -C /usr/local -cf - go | tar -C "$scratch" -xf - || exit 1
    export PATH="$scratch/go/bin:$PATH"
fi

go vet ./internal/route || exit 1
CGO_ENABLED=1 go test -race -count=1 ./internal/route
