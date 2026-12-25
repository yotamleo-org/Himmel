#!/usr/bin/env bash
# Promise: Prompt and ticket previews refuse secrets without calling a hook or changing enforcement.
# Platform guard: Linux/macOS, Go 1.27.5 and a host C compiler for the race detector.
set -uo pipefail

cd "$(dirname "$0")/../../controlplane" || exit 1
export GOWORK=off GOPROXY=off GOTOOLCHAIN=local
if ! awk -v have="$(cd / && go env GOVERSION 2>/dev/null)" '$1 == "go" { sub(/^go/, "", have); split(have, h, "."); split($2, n, "."); for (i = 1; i <= 3; i++) if (h[i]+0 != n[i]+0) exit !(h[i]+0 > n[i]+0) }' go.mod; then
    image=docker.io/library/golang:1.27.5-alpine
    [ "$(uname -s)" = Linux ] || { echo "SKIP: Go toolchain unavailable"; exit 0; }
    podman image exists "$image" 2>/dev/null || { echo "SKIP: Go toolchain unavailable"; exit 0; }
    # shellcheck source=scripts/lib/prim.sh
    . ../scripts/lib/prim.sh || exit 1
    scratch="$(tmpdir)" || exit 1
    trap 'rm -rf "$scratch"' EXIT
    podman run --rm --pull=never --network=none "$image" tar -C /usr/local -cf - go | tar -C "$scratch" -xf - || exit 1
    export PATH="$scratch/go/bin:$PATH"
fi

packages=./internal/memory/guardprompt/...
imports="$(go list -f '{{range .Imports}}{{println .}}{{end}}' "$packages")" || exit 1
while IFS= read -r dep; do
    case "$dep" in
        ''|crypto/sha256|embed|encoding/json|errors|fmt|math|path|regexp|slices|strings|unicode/utf8) ;;
        himmel/controlplane/internal/memory/guardprompt/secretscan) ;;
        *) echo "Unexpected guardprompt dependency: $dep" >&2; exit 1 ;;
    esac
done <<< "$imports"
go test -race -count=1 "$packages"
