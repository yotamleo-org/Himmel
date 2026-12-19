#!/usr/bin/env bash
# scripts/himmel/test-core-version.sh - `himmel-core version` names its build; a bad or missing verb exits 2, never 42.
# Promise: a himmel-core build that misreports its version, or exits wrong on a bad verb, would go unnoticed.
# Builds core/ (SKIP if go is absent or older than go.mod), or tests HIMMEL_CORE_BIN. Platform guard: Linux/macOS bash 3.2+ (go, jq).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CORE="$(cd "$HERE/../../core" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
tmp="$(tmpdir)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0; passes=0
pass()     { echo "ok - $1"; passes=$((passes+1)); }
flunk()    { echo "FAIL - $1"; fails=$((fails+1)); }
check()    { if [ "$2" = "$3" ]; then pass "$1"; else flunk "$1: [$2]!=[$3]"; fi; }
contains() { if grep -q -F -e "$3" <<< "$2"; then pass "$1"; else flunk "$1: output does not contain [$3]"; fi; }

command -v jq >/dev/null 2>&1 || { echo "FAIL: jq is required" >&2; exit 1; }

want_ver=v0.0.0-test
if [ -n "${HIMMEL_CORE_BIN:-}" ]; then
    BIN=$HIMMEL_CORE_BIN
    want_ver=""
    case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) os=unknown ;; esac
    case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) arch=unknown ;; esac
    want_triple="$os-$arch"
else
    export GOTOOLCHAIN=local; awk -v have="$(cd "$tmp" && go env GOVERSION 2>/dev/null)" '$1 == "go" { sub(/^go/, "", have); split(have, h, "."); split($2, n, "."); for (i = 1; i <= 3; i++) if (h[i]+0 != n[i]+0) exit !(h[i]+0 > n[i]+0) }' "$CORE/go.mod" || { echo "SKIP: go is absent or older than core/go.mod (or set HIMMEL_CORE_BIN)"; exit 0; }
    BIN="$tmp/himmel-core"
    CGO_ENABLED=0 go -C "$CORE" build -trimpath -ldflags="-s -w -X himmel/core/internal/cli.Version=$want_ver" \
        -o "$BIN" ./cmd/himmel-core || { echo "FAIL: go build" >&2; exit 1; }
    want_triple="$(go -C "$CORE" env GOOS)-$(go -C "$CORE" env GOARCH)"
fi
[ -x "$BIN" ] || { echo "FAIL: no binary at $BIN" >&2; exit 1; }

want_sh=$(awk '{ for (i = 1; i < NF; i++) if ($i == "mvdan.cc/sh/v3") { print $(i + 1); exit } }' "$CORE/go.mod")
[ -n "$want_sh" ] || { echo "FAIL: go.mod does not require mvdan.cc/sh/v3" >&2; exit 1; }

run_core() {
    local name=$1; shift
    rc=0
    "$BIN" "$@" >"$tmp/$name.out" 2>"$tmp/$name.err" || rc=$?
    out=$(cat "$tmp/$name.out"); err=$(cat "$tmp/$name.err")
}

run_core json version --json
check "version --json: rc 0" "$rc" "0"
check "version --json: stdout is one JSON object" "$(jq -s 'length == 1 and (.[0] | type) == "object"' <<< "$out")" "true"
check "version --json: triple" "$(jq -r .triple <<< "$out")" "$want_triple"
check "version --json: mvdan.cc/sh version equals go.mod" "$(jq -r .mvdan_sh <<< "$out")" "$want_sh"
check "version --json: schemas is an object of versions" \
    "$(jq '(.schemas | type) == "object" and ([.schemas[] | type] | all(. == "number"))' <<< "$out")" "true"
check "version --json: index_formats is an array of numbers" \
    "$(jq '(.index_formats | type) == "array" and ([.index_formats[] | type] | all(. == "number"))' <<< "$out")" "true"
check "version --json: go names a Go release" "$(jq -r '.go | startswith("go1.")' <<< "$out")" "true"
if [ -n "$want_ver" ]; then
    check "version --json: ldflags version" "$(jq -r .version <<< "$out")" "$want_ver"
fi
check "version --json: stderr empty" "$err" ""

run_core text version
check "version: rc 0" "$rc" "0"
contains "version: names the triple" "$out" "$want_triple"
contains "version: names the shell parser" "$out" "mvdan.cc/sh/v3 $want_sh"

rc=0; out=$(env -i "$BIN" version --json 2>/dev/null) || rc=$?
check "version under env -i: rc 0" "$rc" "0"
check "version under env -i: triple" "$(jq -r .triple <<< "$out")" "$want_triple"
rc=0; env -i "$BIN" frobnicate >/dev/null 2>&1 || rc=$?
check "unknown verb under env -i: rc 2" "$rc" "2"

for args in "frobnicate" "hook" "help" "-x" "version --bogus" "version extra"; do
    # shellcheck disable=SC2086
    run_core bad $args
    check "[$args]: rc 2" "$rc" "2"
    check "[$args]: stdout empty" "$out" ""
    if [ -n "$err" ]; then pass "[$args]: stderr says why"; else flunk "[$args]: stderr empty"; fi
done
run_core unknown frobnicate
contains "unknown command: named on stderr" "$err" '"frobnicate"'

run_core none
check "no command: rc 2" "$rc" "2"
contains "no command: usage on stderr" "$err" "usage: himmel-core"

echo "test-core-version: $passes passed, $fails failed"
[ "$fails" -eq 0 ]
