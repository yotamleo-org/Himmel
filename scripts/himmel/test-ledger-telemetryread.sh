#!/usr/bin/env bash
# Promise: Concurrent ledger writes stay private and the ledger imports no other control-plane package.
# Platform guard: Linux and macOS, Bash 3.2+, Go.
set -uo pipefail
cd "$(dirname "$0")/../../controlplane" || exit 1

export GOTOOLCHAIN=local
if ! awk -v have="$(cd / && go env GOVERSION 2>/dev/null)" '$1 == "go" { sub(/^go/, "", have); split(have, h, "."); split($2, n, "."); for (i = 1; i <= 3; i++) if (h[i]+0 != n[i]+0) exit !(h[i]+0 > n[i]+0) }' go.mod; then
    command -v gcc >/dev/null || command -v clang >/dev/null || { echo "SKIP: no C compiler for go test -race"; exit 0; }
    image=docker.io/library/golang:1.27.5-alpine
    { [ "$(uname -s)" = Linux ] && podman image exists "$image" 2>/dev/null; } || { echo "SKIP: Go toolchain unavailable"; exit 0; }
    # shellcheck source=scripts/lib/prim.sh
    . ../scripts/lib/prim.sh || exit 1
    scratch="$(tmpdir)" || exit 1
    trap 'rm -rf "$scratch"' EXIT
    podman run --rm --pull=never --network=none "$image" tar -C /usr/local -cf - go | tar -C "$scratch" -xf - || exit 1
    export PATH="$scratch/go/bin:$PATH"
fi
go test -count=1 -race ./internal/ledger/... || exit 1
graph=$(go list -f '{{.ImportPath}} {{join .Deps " "}}' ./internal/...) || exit 1
awk '
    { sub(/^himmel\/controlplane\/internal\//, "", $1) }
    $1 == "ledger" && / himmel\/controlplane\/internal\// { bad=1 }
    $1 ~ /^(quota|auth|sign|route)(\/|$)/ && $1 != "quota/attrib" &&
        / himmel\/controlplane\/internal\/telemetryread( |$)/ { bad=1 }
    bad { print "T11 forbidden dependency from " $1; exit 1 }
' <<<"$graph" || exit 1
