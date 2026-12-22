#!/usr/bin/env bash
# test-check-go-hygiene.sh — tests for scripts/lint/check-go-hygiene.sh and its Go package.
# Promise: a stray Go comment, bare nolint or commented-out code is refused at its file:line, and unreadable input never passes.
# Exit: 0 all passed, 1 any failed. bash 3.2-safe.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
CHECK="$SELF_DIR/check-go-hygiene.sh"
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

if [ ! -f "$CHECK" ]; then
    echo "FAIL: $CHECK does not exist yet (RED)"
    exit 1
fi

. "$SELF_DIR/../lib/prim.sh" || exit 1
T="$(tmpdir)" || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

OUT=""; ERR=""; RC=0
run() {
    OUT="$(bash "$CHECK" "$@" 2>"$T/err")"; RC=$?
    ERR="$(cat "$T/err")"
}
expect() {
    local name="$1" want="$2" pat="${3:-}"
    if [ "$RC" -ne "$want" ]; then fail "$name: exit $RC, want $want ($OUT $ERR)"; return; fi
    case "$OUT$ERR" in
        *"$pat"*) pass "$name" ;;
        *) fail "$name: output lacks '$pat': $OUT $ERR" ;;
    esac
}

mkdir -p "$T/nogo"
ln -s "$(command -v dirname)" "$T/nogo/dirname"
printf 'package p\n' > "$T/min.go"
OUT="$(PATH="$T/nogo" "$BASH" "$CHECK" "$T/min.go" 2>"$T/err")"; RC=$?
ERR="$(cat "$T/err")"
expect "a missing go toolchain fails closed" 2 "no go toolchain"

if ! command -v go >/dev/null 2>&1; then
    echo "SKIP: go toolchain unavailable, the rows that build the checker did not run"
    echo "check-go-hygiene: $PASS passed, $FAIL failed"
    [ "$FAIL" -eq 0 ]
    exit
fi

cat > "$T/clean.go" <<'EOF'
// Package p is documented.
package p

// Add sums two ints.
func Add(a, b int) int { return a + b }
EOF
run "$T/clean.go"
expect "documented package passes" 0 "1 file(s) clean"

cat > "$T/stray.go" <<'EOF'
package p

func F() int {
	x := 1
	// bump x
	x++
	return x
}
EOF
run "$T/stray.go"
expect "inline narration is flagged at its exact line" 1 "stray.go:5: stray comment"

cat > "$T/accepted.go" <<'EOF'
//go:build linux

// Package p is documented.
package p

//go:generate echo hi
var _ = 1

// Why: the call result is advisory only.
func F() {
	g() //nolint:errcheck // advisory result
}

func g() error { return nil }
EOF
run "$T/accepted.go"
expect "directives, nolint with a reason and a rationale header pass" 0 "clean"

cat > "$T/bare.go" <<'EOF'
package p

func F() {
	g() //nolint
}

func g() error { return nil }
EOF
run "$T/bare.go"
expect "bare nolint is refused" 1 "bare.go:4: nolint without"

cat > "$T/code.go" <<'EOF'
package p

func F() {
	// x := compute(1)
}
EOF
run "$T/code.go"
expect "commented-out code is named" 1 "code.go:4: commented-out code"

printf 'package p\nfunc (\n' > "$T/bad.go"
run "$T/bad.go"
expect "invalid Go fails closed" 2 "cannot parse"

run "$T/missing.go"
expect "missing path fails closed" 2 "no such file"

run
expect "no argument fails closed" 2 "usage"

mkdir -p "$T/empty"
run "$T/empty"
expect "a directory without Go files fails closed" 2 "holds no Go files"

mkdir -p "$T/tree/sub"
cp "$T/clean.go" "$T/tree/a.go"
cp "$T/stray.go" "$T/tree/sub/b.go"
run "$T/tree"
expect "a directory is walked and the nested file is flagged" 1 "sub/b.go:5:"

ln -s "$T/tree" "$T/link"
run "$T/link"
expect "a symlink to a directory is walked" 1 "b.go:5:"

if (cd "$SELF_DIR/gohygiene" && go test ./... >"$T/gotest" 2>&1); then
    pass "go unit tests"
else
    fail "go unit tests: $(cat "$T/gotest")"
fi

run "$SELF_DIR/gohygiene"
expect "the checker's own package is clean" 0 "clean"

echo "check-go-hygiene: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
