#!/usr/bin/env bash
# billed-exempt: local Go tests with the standard library only
# evidence: the path fence resolves symlink targets and parent components, preserves final entries on request and rejects loops.
# not-shown: shell parsing, live guard verdicts, and other platforms. Requires Go from core/go.mod on PATH.
# mutate: core/internal/pathfence/limits.json::"max_symlink_hops": 40
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}/core" || fail "no core module"
[ -f internal/pathfence/path.go ] || fail "no native path fence"
command -v go >/dev/null || { echo "setup: Go is required" >&2; exit 2; }
export GOTOOLCHAIN=local GOPROXY=off
go test -gcflags=runtime=-dwarf=false -count=1 -run '^TestResolve$' ./internal/pathfence || fail "path resolution fixtures"
echo "EVIDENCE-CLAIM holds"
