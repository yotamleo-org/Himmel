#!/usr/bin/env bash
# test-check-go-hygiene.sh — tests for scripts/lint/check-go-hygiene.sh and its Go package.
# Promise: a stray Go comment, bare nolint, commented-out code or a function grown above the complexity limit is refused at its file:line, and unreadable input never passes.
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
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_PREFIX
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
mkdir -p "$T/gitonly"
for t in git dirname mktemp rm cat; do ln -s "$(command -v "$t")" "$T/gitonly/$t"; done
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

R=""
g() { git -C "$R" "$@"; }
mkrepo() {
    R="$(tmpdir "$T/repo.XXXXXX")" || exit 1
    g init -q -b main && g config user.email t@example.invalid && g config user.name t || exit 1
    printf 'package p\n\nfunc Old() {\n\t// old note\n}\n' > "$R/old.go"
    printf '// Package p is documented.\npackage p\n' > "$R/doc.go"
    printf 'notes\n' > "$R/notes.txt"
    commit base
}
commit() { g add -A && g commit -q -m "$1" || exit 1; BASE="$(g rev-parse HEAD~0)"; }
gate() { OUT="$(cd "$R" && bash "$CHECK" "$@" 2>"$T/err")"; RC=$?; ERR="$(cat "$T/err")"; }
nogo() { OUT="$(cd "$R" && PATH="$T/gitonly" "$BASH" "$CHECK" "$@" 2>"$T/err")"; RC=$?; ERR="$(cat "$T/err")"; }
staged() { g add -A || exit 1; gate --staged; }

mkrepo
printf 'package p\n\nfunc N() {\n\t// narrate\n}\n' > "$R/new.go"
staged
expect "staged: a new file with a stray comment is refused" 1 "new.go:4: stray comment"
g commit -q -m new || exit 1
gate --range "$BASE"
expect "range: a new file with a stray comment is refused" 1 "new.go:4: stray comment"
gate --range "$BASE" --tip "$BASE"
expect "range: an explicit tip without the change passes" 0

mkrepo
printf 'package p\n\nfunc Old() {\n\t// old note\n\t// fresh note\n}\n' > "$R/old.go"
staged
expect "a touched file gaining a comment is refused at the new line" 1 "old.go:5: stray comment"
case "$OUT" in *"old.go:4:"*) fail "the old comment is billed: $OUT" ;; *) pass "the old comment is not billed" ;; esac

mkrepo
printf 'package p\n\nfunc Old() {\n\t// old note\n\tprintln()\n}\n' > "$R/old.go"
staged
expect "a touched file with old findings and no new one passes" 0

mkrepo
g mv old.go moved.go || exit 1
staged
expect "a rename keeps the old allowance" 0
printf 'package p\n\nfunc Old() {\n\t// old note\n\t// fresh note\n}\n' > "$R/moved.go"
staged
expect "a rename that gains a comment is refused" 1 "moved.go:5:"

mkrepo
g mv notes.txt notes.go || exit 1
printf 'package p\n\nfunc N() {\n\t// narrate\n}\n' > "$R/notes.go"
staged
expect "a file renamed into Go is allowed none" 1 "notes.go:4:"

branches() {
    printf 'package p\n\nfunc %s(a int) {\n' "$1"
    local i=1
    while [ "$i" -lt "$2" ]; do printf '\tif a == %s {\n\t\tprintln(a)\n\t}\n' "$i"; i=$((i + 1)); done
    printf '}\n'
}
mkrepo
branches N 30 > "$R/n.go"
staged
expect "a new function at the complexity limit passes" 0
branches N 31 > "$R/n.go"
staged
expect "a new function above the limit is refused" 1 "n.go:3: N has a complexity of 31"
commit over
branches N 31 | sed 's/println(a)/print(a)/' > "$R/n.go"
staged
expect "a changed older function above the limit that did not grow passes" 0
branches N 32 > "$R/n.go"
staged
expect "an older function above the limit that grows is refused" 1 "N has a complexity of 32"
branches M 31 > "$R/n.go"
staged
expect "another function above the limit does not inherit the allowance" 1 "M has a complexity of 31"
branches N 31 > "$R/n.go"
g mv n.go moved.go || exit 1
staged
expect "a moved file keeps its older function" 0
printf 'package p\n\nfunc L(a, b bool, c chan int) {\n\tfor a && b || a {\n\t\tselect {\n\t\tcase <-c:\n\t\tdefault:\n\t\t}\n\t}\n' > "$R/l.go"
i=0
while [ "$i" -lt 26 ]; do printf '\tfunc() {\n\t\tfor range c {\n\t\t}\n\t}()\n' >> "$R/l.go"; i=$((i + 1)); done
printf '}\n' >> "$R/l.go"
staged
expect "loops, select cases, && and || count, also in a nested function" 1 "L has a complexity of 31"

mkrepo
{ echo 'package p'; echo; branches V 31 | sed '1,2d; s/^func V(/var V = func(/'; } > "$R/v.go"
staged
expect "a function held by a package variable counts" 1 "v.go:3: the function in V has a complexity of 31"
commit var
{ echo 'package p'; echo; branches V 2 | sed '1,2d; s/^func V(/var V, W = func(/; $ s/$/,/'; branches V 31 | sed '1,2d; s/^func V(/func(/'; } > "$R/v.go"
staged
expect "a function for the second variable does not inherit the allowance of the first" 1 "the function in W has a complexity of 31"
inits() { echo 'package p'; for n in "$@"; do echo; branches init "$n" | sed '1,2d; s/init(a int) {/init() {\n\ta := 0/'; done; }
inits 31 > "$R/v.go"
commit init
inits 31 31 > "$R/v.go"
staged
expect "a second init does not inherit the allowance of the first" 1 "init has a complexity of 31"

mkrepo
g rm -q old.go || exit 1
staged
expect "a deletion passes" 0

mkrepo
printf 'more\n' >> "$R/notes.txt"
g add -A || exit 1
nogo --staged
expect "a change without Go files passes without a toolchain" 0
printf 'package p\n\nvar V int\n' > "$R/v.go"
g add -A || exit 1
nogo --staged
expect "a changed Go file without a toolchain fails closed" 2 "no go toolchain"

mkrepo
printf 'package p\nfunc (\n' > "$R/broken.go"
staged
expect "staged invalid Go fails closed and names the file" 2 "cannot parse broken.go"

mkrepo
printf 'package p\nfunc (\n' > "$R/old.go"
commit broken
printf 'package p\n' > "$R/old.go"
staged
expect "repairing a base that did not parse passes when clean" 0

mkrepo
mkdir -p "$R/testdata" "$R/vendor/x"
printf 'package p\nfunc (\n' > "$R/testdata/bad.go"
printf 'package x\n\n// narrate\n\nvar A int\n' > "$R/vendor/x/a.go"
staged
expect "testdata and vendor are left out, as in path mode" 0

mkrepo
printf 'package p\n\nfunc N() {\n\t// narrate\n}\n' > "$R/a b.go"
staged
expect "a path with a space is judged" 1 "a b.go:4:"
printf 'package p\n' > "$R/a b.go"
gate --staged
expect "staged judges the index, not the work tree" 1 "a b.go:4:"

mkrepo
g checkout -q -b side || exit 1
printf 'package p\n\nfunc S() {\n\t// from side\n}\n' > "$R/side.go"
commit side
g checkout -q main || exit 1
printf 'x\n' >> "$R/notes.txt"
commit main
g merge -q --no-commit --no-ff side >/dev/null 2>&1 || exit 1
gate --staged
expect "a merge does not bill the other parent's comments" 0
printf 'package p\n\nfunc S() {\n\t// from side\n\t// in the merge\n}\n' > "$R/side.go"
staged
expect "a comment added while merging is refused" 1 "side.go:5:"

unborn() {
    R="$(tmpdir "$T/repo.XXXXXX")" || exit 1
    g init -q -b main && g config user.email t@example.invalid && g config user.name t || exit 1
    printf 'notes\n' > "$R/notes.txt"
}
unborn
staged
expect "a first commit without Go files passes" 0 "no Go file changed"
printf 'package p\n' > "$R/new.go"
staged
expect "a first commit with a clean Go file passes" 0
printf 'package p\n\nfunc N() {\n\t// narrate\n}\n' > "$R/new.go"
staged
expect "a first commit with a stray comment is refused" 1 "new.go:4: stray comment"

mkrepo
g checkout -q --orphan fresh || exit 1
g rm -q --cached old.go || exit 1
gate --staged
expect "a first commit on an orphan branch passes" 0

mkrepo
printf '%s\n' 1111111111111111111111111111111111111111 > "$R/.git/refs/heads/main"
gate --staged
expect "a HEAD that names a missing commit fails closed" 2 "cannot read HEAD"
printf 'broken\n' > "$R/.git/refs/heads/main"
gate --staged
expect "a branch ref that cannot be read fails closed" 2 "cannot read HEAD"

mkrepo
gate --range no-such-ref
expect "an unreadable base fails closed" 2 "cannot evaluate"
gate --range
expect "range without a base fails closed" 2 "usage"
gate --staged extra
expect "staged with an extra argument fails closed" 2 "usage"

ci_step() { OUT="$(cd "$R" && bash "$SELF_DIR/../ci/lint-changed.sh" "$(tmpdir "$T/runner.XXXXXX")" HEAD^1 HEAD^1 go-comments 2>"$T/err")"; RC=$?; ERR="$(cat "$T/err")"; }
pr_commit() {
    g checkout -q -b pr || exit 1
    printf 'package p\n\nfunc N() {\n\t// narrate\n}\n' > "$R/new.go"
    commit change
    g checkout -q main && g merge -q --no-ff -m merge pr || exit 1
}

mkrepo
pr_commit
ci_step
expect "ci: a base without the gate is red" 1 "check-go-hygiene.sh absent at base"

mkrepo
mkdir -p "$R/scripts/lint" "$R/scripts/lib"
cp "$CHECK" "$R/scripts/lint/"
cp -R "$SELF_DIR/gohygiene" "$R/scripts/lint/"
cp "$SELF_DIR/../lib/prim.sh" "$R/scripts/lib/"
commit gate
g checkout -q -b weaken || exit 1
printf '#!/usr/bin/env bash\nexit 0\n' > "$R/scripts/lint/check-go-hygiene.sh"
printf 'package main\n\nfunc main() {}\n' > "$R/scripts/lint/gohygiene/main.go"
printf 'package p\n\nfunc N() {\n\t// narrate\n}\n' > "$R/new.go"
commit weaken
g checkout -q main && g merge -q --no-ff -m merge weaken || exit 1
ci_step
expect "ci: the base copy judges a change that weakens the gate" 1 "new.go:4: stray comment"

if (cd "$SELF_DIR/gohygiene" && go test ./... >"$T/gotest" 2>&1); then
    pass "go unit tests"
else
    fail "go unit tests: $(cat "$T/gotest")"
fi

run "$SELF_DIR/gohygiene"
expect "the checker's own package is clean" 0 "clean"

echo "check-go-hygiene: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
