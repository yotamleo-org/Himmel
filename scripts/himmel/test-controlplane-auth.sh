#!/usr/bin/env bash
# scripts/himmel/test-controlplane-auth.sh - provider auth keeps one sign-in per provider and never leaks a key.
# Promise: a second sign-in accepted, a staged key left active, or a telemetry import in internal/auth would go unnoticed.
# Runs go test (SKIP if go is absent or older than go.mod). Platform guard: Linux/macOS bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MOD="$(cd "$HERE/../../controlplane" && pwd)"

export GOTOOLCHAIN=local
awk -v have="$(cd "$HERE" && go env GOVERSION 2>/dev/null)" '$1 == "go" { sub(/^go/, "", have); split(have, h, "."); split($2, n, "."); for (i = 1; i <= 3; i++) if (h[i]+0 != n[i]+0) exit !(h[i]+0 > n[i]+0) }' "$MOD/go.mod" || { echo "SKIP: go is absent or older than controlplane/go.mod"; exit 0; }

go -C "$MOD" test -race -count=1 ./internal/auth/...
