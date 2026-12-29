#!/usr/bin/env bash
# scripts/himmel/test-route-replay.sh - go vet and the race tests of controlplane/internal/route/replay, then the offline replay of the committed fixtures and sample ledgers, run twice.
# Promise: Replay detects drift in pinned tokens, required fixture classes and demonstrated route coverage.
# Platform guard: Linux/macOS bash 3.2+, the Go version of controlplane/go.mod, jq and a C compiler; SKIP without Go. The replay reads files only and has no live mode.
set -uo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$repo/controlplane" || exit 2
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

pkg=./internal/route/replay
go vet "$pkg/..." || exit 1
CGO_ENABLED=1 go test -race -count=1 "$pkg/..." || exit 1

fx="$pkg/testdata"
for pinned in usage-preflight.sh usage-lift.sh usage-cache-identity.sh; do
    grep -qF "\"scripts/lib/$pinned\"" "$fx/pins.json" || { echo "FAIL: testdata/pins.json does not pin scripts/lib/$pinned"; exit 1; }
done
run() { go run "$pkg/cmd/route-replay" -fixtures "$fx" -corpus "$fx/samples" -repo "$repo"; }
a="$(run)" || { printf '%s\n' "$a"; echo "FAIL: the replay of the committed fixtures is red"; exit 1; }
b="$(run)" || exit 1
[ "$a" = "$b" ] || { echo "FAIL: two replays of the same input printed different reports"; exit 1; }
expected="$(cat "$fx/golden-report.txt")" || exit 1
if [ "$(uname -s)" != Darwin ]; then
    expected="$(printf '%s\n' "$expected" | sed '/^  darwin-platform:/s/ ok$/ token-only (Darwin unverified)/')" || exit 1
fi
[ "$a" = "$expected" ] || { printf '%s\n' "$a"; echo "FAIL: the report differs from testdata/golden-report.txt"; exit 1; }
printf '%s\n' "$a"
echo "PASS: route replay"
