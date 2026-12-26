#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
#
# test-check-skillspector-source.sh — tests for scripts/lint/check-skillspector-source.sh.
#
# Exit: 0 all passed, 1 any failed. bash 3.2-safe.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
REPO_ROOT="$(cd "$SELF_DIR/../.." && pwd)"
LINT="$SELF_DIR/check-skillspector-source.sh"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

TMPBASE="${TMPDIR:-$HOME/himmel_tmp}"
mkdir -p "$TMPBASE" || { echo "cannot make $TMPBASE" >&2; exit 1; }
T="$(mktemp -d "$TMPBASE/skillspector-source.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

mkrepo() {
    mkdir -p "$T/$1" && git -C "$T/$1" init -q && printf '%s' "$T/$1"
}
put() {
    mkdir -p "$(dirname "$1/$2")"
    printf '%s\n' "$3" > "$1/$2"
    git -C "$1" add -- "$2" || { echo "fixture setup failed: $2" >&2; exit 1; }
}
run() { OUT="$(bash "$LINT" "$1" 2>&1)"; RC=$?; }

if [ ! -f "$LINT" ]; then
    echo "FAIL: $LINT does not exist yet (RED)"
    exit 1
fi

echo "== 1. clean tree =="
r="$(mkrepo clean)"
put "$r" docs/a.md "nothing about the scanner here"
run "$r"
if [ "$RC" -eq 0 ]; then pass "clean tree -> exit 0"; else fail "clean tree -> rc=$RC: $OUT"; fi

echo "== 2. PyPI install line =="
r="$(mkrepo pipinstall)"
put "$r" docs/a.md "run: pip install skillspector in a venv"
run "$r"
if [ "$RC" -eq 1 ]; then pass "pip install line -> exit 1"; else fail "pip install line -> rc=$RC: $OUT"; fi
case "$OUT" in *docs/a.md*) pass "hit names the file" ;; *) fail "hit does not name the file: $OUT" ;; esac

echo "== 3. PyPI pin =="
r="$(mkrepo pin)"
put "$r" requirements.txt "skillspector==2.13.7"
run "$r"
if [ "$RC" -eq 1 ]; then pass "== pin -> exit 1"; else fail "== pin -> rc=$RC: $OUT"; fi

echo "== 4. PyPI project URL =="
r="$(mkrepo url)"
put "$r" docs/b.md "see https://pypi.org/project/skillspector/ for releases"
run "$r"
if [ "$RC" -eq 1 ]; then pass "pypi URL -> exit 1"; else fail "pypi URL -> rc=$RC: $OUT"; fi

echo "== 5. mixed case =="
r="$(mkrepo case)"
put "$r" docs/c.md "Pip Install SkillSpector"
run "$r"
if [ "$RC" -eq 1 ]; then pass "mixed-case line -> exit 1"; else fail "mixed-case line -> rc=$RC: $OUT"; fi

echo "== 6. uv tool install of the bare name =="
r="$(mkrepo uvbare)"
put "$r" docs/d.md "uv tool install skillspector"
run "$r"
if [ "$RC" -eq 1 ]; then pass "uv tool install <name> -> exit 1"; else fail "uv tool install <name> -> rc=$RC: $OUT"; fi

echo "== 6b. PyPI install with a flag, a quoted name, a range pin =="
for line in "pip install -U skillspector" "python -m pip install --upgrade 'skillspector'" "uv pip install \"skillspector\"" "skillspector>=2.13" "pip install --index-url https://pypi.org/simple skillspector" "pip install skillspector; pip install \"skillspector @ git+https://github.com/NVIDIA/skillspector.git@d501c0d5\"" "skillspector@git+https://github.com/NVIDIA/skillspector.git@d501c0d5;pip install skillspector" "pip install \"skillspector @ git+https://github.com/NVIDIA/skillspector.git@d501c0d5\""; do
    r="$(mkrepo "v6b-$PASS-$FAIL")"
    put "$r" docs/f.md "$line"
    run "$r"
    if [ "$RC" -eq 1 ]; then pass "refused: $line"; else fail "not refused: $line (rc=$RC)"; fi
done

echo "== 6c. a longer or prefixed package name is not a hit =="
for line in "pip install skillspector-extras" "my-skillspector==1.0" "see pypi.org/project/skillspector-extras"; do
    r="$(mkrepo "v6c-$PASS-$FAIL")"
    put "$r" docs/g.md "$line"
    run "$r"
    if [ "$RC" -eq 0 ]; then pass "not a hit: $line"; else fail "wrongly refused: $line (rc=$RC: $OUT)"; fi
done

echo "== 7. GitHub form =="
r="$(mkrepo github)"
put "$r" docs/e.md "uv tool install git+https://github.com/NVIDIA/skillspector.git@d501c0d5035c2ed6385740a384d942bb05651fda"
run "$r"
if [ "$RC" -eq 0 ]; then pass "GitHub form -> exit 0"; else fail "GitHub form -> rc=$RC: $OUT"; fi

echo "== 8. the lint's own fixture file is exempt =="
r="$(mkrepo own)"
put "$r" scripts/lint/test-check-skillspector-source.sh "pip install skillspector"
run "$r"
if [ "$RC" -eq 0 ]; then pass "own test fixture -> exit 0"; else fail "own test fixture -> rc=$RC: $OUT"; fi

echo "== 8b. file names with a space or pathspec characters are still read =="
r="$(mkrepo names)"
put "$r" "a b.md" "pip install skillspector"
put "$r" "x[1].md" "pip install skillspector"
run "$r"
if [ "$RC" -eq 1 ]; then pass "odd names -> exit 1"; else fail "odd names -> rc=$RC: $OUT"; fi
case "$OUT" in *"a b.md:1:"*"x[1].md:1:"*) pass "both odd names listed" ;; *) fail "odd names missing: $OUT" ;; esac

echo "== 8c. a failed listing cannot pass =="
r="$(mkrepo broken)"
put "$r" docs/a.md "clean"
printf 'junk' > "$r/.git/index"
run "$r"
if [ "$RC" -eq 2 ]; then pass "failed listing -> exit 2"; else fail "failed listing -> rc=$RC: $OUT"; fi

echo "== 8d. git's colour and full-name settings change nothing =="
r="$(mkrepo colour)"
put "$r" docs/a.md "pip install skillspector"
git -C "$r" config color.ui always
git -C "$r" config color.grep always
git -C "$r" config grep.fullName true
run "$r"
if [ "$RC" -eq 1 ]; then pass "colour settings -> exit 1"; else fail "colour settings -> rc=$RC: $OUT"; fi
run "$r/docs"
if [ "$RC" -eq 1 ]; then pass "subfolder with full names -> exit 1"; else fail "subfolder with full names -> rc=$RC: $OUT"; fi

echo "== 9. the real tree passes =="
run "$REPO_ROOT"
if [ "$RC" -eq 0 ]; then pass "real tree -> exit 0"; else fail "real tree -> rc=$RC: $OUT"; fi

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
