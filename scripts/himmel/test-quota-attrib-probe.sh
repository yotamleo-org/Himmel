#!/usr/bin/env bash
# scripts/himmel/test-quota-attrib-probe.sh - the quota attrib and probe packages build, vet, are gofmt-clean and pass their tests.
# Promise: a probe that zeroes an unreadable reading, or an attribution that gates or writes, would go unnoticed.
# Runs controlplane/internal/quota/{attrib,probe} with a go matching go.mod, else the cached golang:1.27.5-alpine image (SKIP if neither). Platform guard: Linux/macOS bash 3.2+ (go or podman).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CP="$(cd "$HERE/../../controlplane" && pwd)" || { echo "FAIL: controlplane/ is missing" >&2; exit 1; }
IMAGE=docker.io/library/golang:1.27.5-alpine
PKGS="./internal/quota/attrib/... ./internal/quota/probe/..."

export GOTOOLCHAIN=local
runner=""
if command -v go > /dev/null 2>&1 \
    && awk -v have="$(cd "$CP" && go env GOVERSION 2> /dev/null)" '$1 == "go" { sub(/^go/, "", have); split(have, h, "."); split($2, n, "."); for (i = 1; i <= 3; i++) if (h[i]+0 != n[i]+0) exit !(h[i]+0 > n[i]+0) }' "$CP/go.mod"; then
    runner=go
elif command -v podman > /dev/null 2>&1 && podman image exists "$IMAGE" > /dev/null 2>&1; then
    runner=podman
else
    echo "SKIP: no go matching controlplane/go.mod and no cached $IMAGE"
    exit 0
fi

# shellcheck disable=SC2016 # the steps run in the inner sh, which expands them
steps='
test -z "$(gofmt -l internal/quota)" || { echo "FAIL: gofmt differs:"; gofmt -l internal/quota; exit 1; }
go vet '"$PKGS"' || exit 1
race=""
if [ "${CGO_ENABLED:-1}" != 0 ] && command -v gcc > /dev/null 2>&1; then race=-race; else echo "NOTE: cgo off or no C compiler, running without -race"; fi
CGO_ENABLED=${CGO_ENABLED:-1}; [ -n "$race" ] || CGO_ENABLED=0; export CGO_ENABLED
go test $race -cover '"$PKGS"' || exit 1
'

rc=0
case "$runner" in
    go)
        (cd "$CP" && sh -c "$steps") || rc=$?
        ;;
    podman)
        podman run --rm --network=none -v "$CP:/src:z" -w /src -e GOFLAGS=-buildvcs=false -e GOTOOLCHAIN=local "$IMAGE" \
            sh -c "$steps" || rc=$?
        ;;
esac

if [ "$rc" -eq 0 ]; then echo "test-quota-attrib-probe: ok ($runner)"; else echo "test-quota-attrib-probe: FAIL ($runner, rc $rc)" >&2; fi
[ "$rc" -eq 0 ]
