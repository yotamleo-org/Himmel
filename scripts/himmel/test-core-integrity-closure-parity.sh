#!/usr/bin/env bash
# Promise: Go and Node agree on hook dependencies and integrity verdicts.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)" || exit 1
gocmd="${1:-}"
if [ -z "$gocmd" ]; then
  export GOTOOLCHAIN=local; awk -v have="$(cd / && go env GOVERSION 2>/dev/null)" '$1 == "go" { sub(/^go/, "", have); split(have, h, "."); split($2, n, "."); for (i = 1; i <= 3; i++) if (h[i]+0 != n[i]+0) exit !(h[i]+0 > n[i]+0) }' "$root/core/go.mod" || { echo "SKIP: go is absent or older than core/go.mod"; exit 0; }
  gocmd=go
fi
cd "$root/core" || exit 1
"$gocmd" test ./internal/integrity -run 'Test(ClosureParityWithNode|NodeVerdictParity)' -count=1 -v
