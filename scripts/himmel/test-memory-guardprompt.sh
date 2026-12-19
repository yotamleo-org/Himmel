#!/usr/bin/env bash
# Promise: Prompt and ticket previews refuse secrets without calling a hook or changing enforcement.
# Platform guard: Linux/macOS, Go 1.27.5 and a host C compiler for the race detector.
set -uo pipefail

cd "$(dirname "$0")/../../controlplane" || exit 1
export GOWORK=off GOPROXY=off GOTOOLCHAIN=local
if ! command -v go >/dev/null; then
    # shellcheck source=scripts/lib/prim.sh
    . ../scripts/lib/prim.sh || exit 1
    scratch="$(tmpdir)" || exit 1
    trap 'rm -rf "$scratch"' EXIT
    podman run --rm --pull=never --network=none docker.io/library/golang:1.27.5-alpine \
        tar -C /usr/local -cf - go | tar -C "$scratch" -xf - || exit 1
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
