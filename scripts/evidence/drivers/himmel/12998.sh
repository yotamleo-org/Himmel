#!/usr/bin/env bash
# evidence: himmel-core built from core/ runs `version --json` under env -i and names its triple and shell parser; an unknown or missing verb exits 2, never 42.
# not-shown: the darwin-arm64 binary on a Mac and the release job's signing, which need a Mac and a core/v* tag
# mutate: core/cmd/himmel-core/main.go:40
# billed-exempt: hermetic Check 25 hook-probe driver; builds and runs the local core, makes no billed call
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f core/go.mod ] || fail "no core module at this ref"
command -v go >/dev/null 2>&1 || fail "no go toolchain"
command -v jq >/dev/null 2>&1 || fail "no jq"
sandbox=$(mktemp -d "${TMPDIR:?}/core-ev.XXXXXX") || fail "no sandbox"  # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$sandbox"' EXIT

echo "1. go build ./cmd/himmel-core (CGO off, static)"
CGO_ENABLED=0 go -C "$PWD/core" build -trimpath -o "$sandbox/himmel-core" ./cmd/himmel-core || fail "the core does not build"

echo "2. env -i himmel-core version --json"
out=$(env -i HOME="$sandbox" PATH=/usr/bin:/bin TMPDIR="$sandbox" "$sandbox/himmel-core" version --json)
rc=$?
printf '   %s\n   exit %s\n' "$out" "$rc"
[ "$rc" -eq 0 ] || fail "version exited $rc"
[ "$(jq -r .triple <<< "$out")" = "$(go env GOOS)-$(go env GOARCH)" ] || fail "version names the wrong triple"
jq -e '.mvdan_sh | startswith("v3.")' <<< "$out" >/dev/null || fail "version does not name the shell parser"

for args in frobnicate hook ""; do
    echo "3. env -i himmel-core ${args:-<no verb>}"
    # shellcheck disable=SC2086
    env -i HOME="$sandbox" PATH=/usr/bin:/bin TMPDIR="$sandbox" "$sandbox/himmel-core" $args >/dev/null 2>&1
    rc=$?
    echo "   exit $rc"
    [ "$rc" -ne 42 ] || fail "'${args:-<no verb>}' exited 42, the deliberate-deny status"
    [ "$rc" -eq 2 ] || fail "'${args:-<no verb>}' exited $rc, want 2"
done

echo "EVIDENCE-CLAIM holds"
