#!/usr/bin/env bash
# evidence: The Go comment checker refuses a change that adds a stray comment to a Go file, staged or across a range, judging each touched file against its base version so comments already there bill nobody, and it fails closed on Go that does not parse; the path mode still refuses the same files.
# verify: feature
# mutate: scripts/lint/check-go-hygiene.sh::-diff "$W/manifest"
# not-shown: the CI step running on a pull request, which needs the pipeline (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_PREFIX GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
chk=scripts/lint/check-go-hygiene.sh
[ -f "$chk" ] || fail "no Go comment hygiene checker at this ref"
command -v go >/dev/null 2>&1 || { echo "setup: no go toolchain"; exit 2; }
export GOTOOLCHAIN=local GOPROXY=off
export GOFLAGS='-gcflags=runtime=-dwarf=false'

[ -f scripts/lib/prim.sh ] || { echo "setup: no scripts/lib/prim.sh"; exit 2; }
. scripts/lib/prim.sh || exit 2
t="$(tmpdir)" || { echo "setup: no scratch dir"; exit 2; }
trap 'rm -rf "$t"' EXIT

printf '%s\n' '// Package p is documented.' 'package p' '' '// Add sums.' 'func Add(a, b int) int { return a + b }' > "$t/clean.go"
printf '%s\n' 'package p' '' 'func F() int {' '	x := 1' '	// bump x' '	x++' '	return x' '}' > "$t/stray.go"
printf '%s\n' '//go:build linux' '' 'package p' '' 'func F() {' '	g() //nolint:errcheck // advisory result' '}' '' 'func g() error { return nil }' > "$t/accepted.go"
printf '%s\n' 'package p' '' 'func F() {' '	g() //nolint' '}' '' 'func g() error { return nil }' > "$t/bare.go"
printf '%s\n' 'package p' '' 'func F() {' '	// x := compute(1)' '}' > "$t/code.go"
printf '%s\n' 'package p' 'func (' > "$t/bad.go"

echo "1. a documented package, a directive and a nolint with a reason pass"
bash "$chk" "$t/clean.go" "$t/accepted.go" >/dev/null 2>&1 || fail "a clean file was refused"

echo "2. a stray narration comment is refused at its exact line"
out="$(bash "$chk" "$t/stray.go" 2>/dev/null)"; rc=$?
echo "   exit $rc: ${out##*/}"
[ "$rc" -eq 1 ] || fail "stray comment exit $rc, want 1"
case "$out" in *"stray.go:5: "*) ;; *) fail "finding does not name stray.go:5" ;; esac

echo "3. a bare nolint and commented-out code are refused"
out="$(bash "$chk" "$t/bare.go" 2>/dev/null)"; rc=$?
[ "$rc" -eq 1 ] || fail "bare nolint exit $rc, want 1"
case "$out" in *"bare.go:4: "*) ;; *) fail "finding does not name bare.go:4" ;; esac
out="$(bash "$chk" "$t/code.go" 2>/dev/null)"; rc=$?
[ "$rc" -eq 1 ] || fail "commented-out code exit $rc, want 1"
case "$out" in *"code.go:4: commented-out code"*) ;; *) fail "finding does not name code.go:4" ;; esac

echo "4. invalid Go and a missing path fail closed"
bash "$chk" "$t/bad.go" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] || fail "invalid Go exit $rc, want 2"
bash "$chk" "$t/absent.go" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] || fail "missing path exit $rc, want 2"

echo "5. a change is judged against its base version"
chk_abs="$PWD/$chk"
r="$t/repo"
git init -q "$r" || { echo "setup: git init failed"; exit 2; }
printf '%s\n' 'package p' '' 'func Old() {' '	// old note' '}' > "$r/old.go"
{ git -C "$r" add -A && git -C "$r" -c user.name=e -c user.email=none commit -qm base; } || { echo "setup: commit failed"; exit 2; }
printf '%s\n' 'package p' '' 'func Old() {' '	// old note' '	println()' '}' > "$r/old.go"
git -C "$r" add -A || exit 2
(cd "$r" && bash "$chk_abs" --staged) >/dev/null 2>&1 || fail "an old comment was billed to an unrelated edit"
printf '%s\n' 'package p' '' 'func Old() {' '	// old note' '	// fresh note' '}' > "$r/old.go"
git -C "$r" add -A || exit 2
out="$(cd "$r" && bash "$chk_abs" --staged 2>/dev/null)"; rc=$?
echo "   exit $rc"
[ "$rc" -eq 1 ] || fail "an added comment exit $rc, want 1"
case "$out" in *"old.go:5: "*) ;; *) fail "finding does not name old.go:5" ;; esac
git -C "$r" -c user.name=e -c user.email=none commit -qm add || { echo "setup: commit failed"; exit 2; }
(cd "$r" && bash "$chk_abs" --range HEAD~1) >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] || fail "range mode exit $rc, want 1"

echo "6. the suite passes"
if [ -f scripts/lint/test-check-go-hygiene.sh ]; then
  sout="$(bash scripts/lint/test-check-go-hygiene.sh 2>&1)"; rc=$?
  printf '%s\n' "$sout" | grep -E '^(  FAIL|check-go-hygiene:)'
  [ "$rc" -eq 0 ] || fail "the suite failed"
  printf '%s\n' "$sout" | grep -q ' passed, 0 failed$' || fail "the suite did not report a clean pass"
else
  fail "no suite at this ref"
fi

echo "EVIDENCE-CLAIM holds"
