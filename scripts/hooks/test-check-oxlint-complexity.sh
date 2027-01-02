#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-oxlint-complexity.sh.
#
# Three cases: a clean fixture passes, a fixture function above the ratchet
# fails with a per-function listing, and a PATH with no bunx/bun fails OPEN
# (exit 0, loud WARN) rather than blocking the commit.
#
# Hermetic: throwaway tempdirs (never a git repo — same non-repo guarantee
# fixture-tempdir.sh gives the other suites here) holding a tiny
# scripts/lanes/*.mjs fixture, so the gate's own `git rev-parse
# --show-toplevel` falls back to the tempdir as repo root and only ever
# scans the fixture file, not this repo's real tree. OXLINT_COMPLEXITY_MAX
# is overridden low so a handful of if-statements is enough to trip the
# ratchet without needing a genuinely gnarly fixture. Needs a real
# bunx/oxlint on PATH for cases 1-2 (network-free once oxlint is cached);
# case 3 only needs PATH manipulation.
#
# Usage: bash scripts/hooks/test-check-oxlint-complexity.sh
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
GATE="$SCRIPT_DIR/check-oxlint-complexity.sh"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/fixture-tempdir.sh"

BASH_ABS=$(command -v bash)
if [ -z "$BASH_ABS" ]; then
    echo "FATAL: cannot resolve bash on PATH" >&2
    exit 1
fi
case "$BASH_ABS" in
    /*) ;;
    *) echo "FATAL: bash resolved to a non-absolute path ('$BASH_ABS') — this fixture invokes it after a cd and/or as a shim shebang, both of which need an absolute path" >&2; exit 1 ;;
esac

FAILED=0

assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label"
    else
        echo "FAIL $label"
        echo "     expected: $expected"
        echo "     actual:   $actual"
        FAILED=$((FAILED + 1))
    fi
}

assert_says() {
    local label="$1" needle="$2" text="$3"
    if grepq "$text" -- "$needle"; then
        echo "PASS $label"
    else
        echo "FAIL $label"
        echo "     output: $text"
        FAILED=$((FAILED + 1))
    fi
}

PIN=$(node -p 'require(process.argv[1]).dependencies.oxlint' "$SCRIPT_DIR/../lint/landmines/package.json") || exit 1

BUN_ONLY=$(fixture_mktemp_dir) || exit 1
mkdir -p "$BUN_ONLY/scripts/lanes"
printf '%s\n' 'export function add(a, b) { return a + b; }' > "$BUN_ONLY/scripts/lanes/clean.mjs"
BUN_ONLY_BIN=$(fixture_mktemp_dir) || exit 1
GREP_ABS=$(command -v grep)
ln -s "$GREP_ABS" "$BUN_ONLY_BIN/grep"
cat > "$BUN_ONLY_BIN/bun" <<EOF
#!$BASH_ABS
printf 'arg=%s\n' "\$@" > "$BUN_ONLY/record.txt"
if [ "\${OXLINT_STUB_REGRESSION:-}" = 1 ]; then
    echo 'eslint(complexity): Function has a complexity of 30. Maximum allowed is 20.'
    exit 1
fi
exit 0
EOF
chmod +x "$BUN_ONLY_BIN/bun"
if PATH="$BUN_ONLY_BIN" command -v bunx >/dev/null 2>&1 || ! PATH="$BUN_ONLY_BIN" command -v bun >/dev/null 2>&1; then
    echo "FAIL fixture control: bun-only PATH must resolve bun and not bunx"
    FAILED=$((FAILED + 1))
else
    echo "PASS fixture control: bun-only PATH resolves bun and not bunx"
fi
rc=0
out=$(cd "$BUN_ONLY" && PATH="$BUN_ONLY_BIN" "$BASH_ABS" "$GATE" 2>&1) || rc=$?
assert_eq "bun without bunx → gate passes (exit 0)" "0" "$rc"
rec=$(cat "$BUN_ONLY/record.txt" 2>/dev/null || true)
assert_says "bun without bunx → ran oxlint through bun x" "arg=x" "$rec"
assert_says "bun without bunx → pinned package" "arg=oxlint@$PIN" "$rec"
rm -f "$BUN_ONLY/record.txt"
rc=0
out=$(cd "$BUN_ONLY" && OXLINT_STUB_REGRESSION=1 OXLINT_COMPLEXITY_MAX=22 PATH="$BUN_ONLY_BIN" "$BASH_ABS" "$GATE" 2>&1) || rc=$?
assert_eq "bun without bunx → a regression still blocks (exit 1)" "1" "$rc"
mkdir -p "$BUN_ONLY/scripts/hooks" "$BUN_ONLY/scripts/lint/landmines"
rm -f "$BUN_ONLY/record.txt"
cp "$GATE" "$BUN_ONLY/scripts/hooks/"
printf '{\n  "dependencies": {\n    "oxlint": "9.8.7"\n  }\n}\n' > "$BUN_ONLY/scripts/lint/landmines/package.json"
(cd "$BUN_ONLY" && PATH="$BUN_ONLY_BIN" "$BASH_ABS" scripts/hooks/check-oxlint-complexity.sh --files scripts/lint/landmines/package.json > out.txt 2>&1)
rec=$(cat "$BUN_ONLY/record.txt" "$BUN_ONLY/out.txt")
assert_says "a new version in package.json is the one that runs" "arg=oxlint@9.8.7" "$rec"
assert_says "a new version looks at the whole surface" "arg=scripts/lanes" "$rec"
echo '{}' > "$BUN_ONLY/scripts/lint/landmines/package.json"
rc=0
(cd "$BUN_ONLY" && PATH="$BUN_ONLY_BIN" "$BASH_ABS" scripts/hooks/check-oxlint-complexity.sh > /dev/null 2>&1) || rc=$?
assert_eq "no version in package.json → refused (exit 2)" "2" "$rc"
rm -rf "$BUN_ONLY" "$BUN_ONLY_BIN"

FILES_FX=$(fixture_mktemp_dir) || exit 1
mkdir -p "$FILES_FX/scripts/lanes" "$FILES_FX/docs" "$FILES_FX/scripts/lanes/fixtures" "$FILES_FX/scripts/hooks" "$FILES_FX/scripts/observability"
printf '%s\n' 'export function add(a, b) { return a + b; }' > "$FILES_FX/scripts/lanes/clean.mjs"
printf '%s\n' 'export const h = 1;' > "$FILES_FX/scripts/hooks/g.mjs"
printf '%s\n' 'export const o = 1;' > "$FILES_FX/scripts/observability/o.mjs"
printf '%s\n' '# notes' > "$FILES_FX/docs/notes.md"
printf '%s\n' 'x' > "$FILES_FX/scripts/lanes/fixtures/skip.mjs"
FILES_BIN=$(fixture_mktemp_dir) || exit 1
ln -s "$(command -v grep)" "$FILES_BIN/grep"
cat > "$FILES_BIN/bun" <<EOF
#!$BASH_ABS
printf 'arg=%s\n' "\$@" > "$FILES_FX/record.txt"
echo 'scripts/lanes/b.mjs:1:8: warning eslint(complexity): function \`b\` has a complexity of 26. Maximum allowed is 20.'
exit 0
EOF
chmod +x "$FILES_BIN/bun"
rc=0
out=$(cd "$FILES_FX" && PATH="$FILES_BIN" "$BASH_ABS" "$GATE" --files docs/notes.md scripts/lanes/fixtures/skip.mjs scripts/lanes/gone.mjs 2>&1) || rc=$?
assert_eq "--files with nothing in the surface → exit 0" "0" "$rc"
assert_says "--files with nothing in the surface → says nothing to lint" "nothing to lint" "$out"
if [ -e "$FILES_FX/record.txt" ]; then
    echo "FAIL --files with nothing in the surface → oxlint must not run"
    FAILED=$((FAILED + 1))
else
    echo "PASS --files with nothing in the surface → oxlint not run"
fi
rc=0
out=$(cd "$FILES_FX" && PATH="$FILES_BIN" "$BASH_ABS" "$GATE" --files docs/notes.md scripts/lanes/clean.mjs 2>&1) || rc=$?
rec=$(cat "$FILES_FX/record.txt" 2>/dev/null || true)
assert_says "--files lints the surface file" "arg=scripts/lanes/clean.mjs" "$rec"
if grepq "$rec" -- "docs/notes.md"; then
    echo "FAIL --files must drop a path outside the surface"
    FAILED=$((FAILED + 1))
else
    echo "PASS --files drops a path outside the surface"
fi
assert_eq "--files with a function below the default ratchet (58) → exit 0" "0" "$rc"
rc=0
out=$(cd "$FILES_FX" && OXLINT_COMPLEXITY_MAX=22 PATH="$FILES_BIN" "$BASH_ABS" "$GATE" --files .oxlintrc.json 2>&1) || rc=$?
assert_eq "config change still blocks a regression" 1 "$rc"
rec=$(cat "$FILES_FX/record.txt" 2>/dev/null || true)
for target in scripts/lanes scripts/jira/src scripts/telegram scripts/luna-vitals scripts/himmel-run scripts/hooks/g.mjs scripts/observability/o.mjs; do
    assert_says "config changes lint $target" "arg=$target" "$rec"
done
rc=0
out=$(cd "$FILES_FX" && OXLINT_COMPLEXITY_MAX=22 PATH="$FILES_BIN" "$BASH_ABS" "$GATE" --files scripts/lanes/clean.mjs 2>&1) || rc=$?
assert_eq "--files with a function above the ratchet → exit 1" "1" "$rc"
rc=0
out=$(cd "$FILES_FX" && PATH="$FILES_BIN" "$BASH_ABS" "$GATE" scripts/lanes/clean.mjs 2>&1) || rc=$?
assert_eq "a bare path argument (no --files) → usage exit 2" "2" "$rc"
rc=0
out=$(cd "$FILES_FX" && OXLINT_FAIL_CLOSED=1 PATH="$(fixture_mktemp_dir)" "$BASH_ABS" "$GATE" --files scripts/lanes/clean.mjs 2>&1) || rc=$?
assert_eq "OXLINT_FAIL_CLOSED=1 with no bun → exit 2 (not fail-open)" "2" "$rc"
CRASH_BIN=$(fixture_mktemp_dir) || exit 1
ln -s "$(command -v grep)" "$CRASH_BIN/grep"
cat > "$CRASH_BIN/bun" <<EOF
#!$BASH_ABS
echo 'error: failed to fetch oxlint' >&2
exit 1
EOF
chmod +x "$CRASH_BIN/bun"
rc=0
out=$(cd "$FILES_FX" && OXLINT_FAIL_CLOSED=1 PATH="$CRASH_BIN" "$BASH_ABS" "$GATE" --files scripts/lanes/clean.mjs 2>&1) || rc=$?
assert_eq "OXLINT_FAIL_CLOSED=1 with an oxlint crash (stderr, exit 1) → exit 2" "2" "$rc"
rc=0
out=$(cd "$FILES_FX" && PATH="$CRASH_BIN" "$BASH_ABS" "$GATE" --files scripts/lanes/clean.mjs 2>&1) || rc=$?
assert_eq "OXLINT_FAIL_CLOSED unset with an oxlint crash → exit 0 (fail-open)" "0" "$rc"
rm -rf "$CRASH_BIN"
printf '%s\n' 'export function add(a, b) { return a + b; }' > "$FILES_FX/scripts/lanes/my file.mjs"
rm -f "$FILES_FX/record.txt"
rc=0
out=$(cd "$FILES_FX" && PATH="$FILES_BIN" "$BASH_ABS" "$GATE" --files "scripts/lanes/my file.mjs" 2>&1) || rc=$?
rec=$(cat "$FILES_FX/record.txt" 2>/dev/null || true)
assert_says "--files keeps a path with a space whole and lints it" "arg=scripts/lanes/my file.mjs" "$rec"
rm -rf "$FILES_FX" "$FILES_BIN"

if ! command -v bunx >/dev/null 2>&1; then
    if [ "$FAILED" -eq 0 ]; then
        echo "SKIP test-check-oxlint-complexity: bunx not on PATH — cannot exercise the pass/fail cases"
        exit 0
    fi
    echo "SKIP test-check-oxlint-complexity: bunx not on PATH — cannot exercise the pass/fail cases (pin/parity checks above already FAILED)"
    exit 1
fi

make_clean_fixture() {
    local dir
    dir=$(fixture_mktemp_dir) || return 1
    mkdir -p "$dir/scripts/lanes"
    cat > "$dir/scripts/lanes/clean.mjs" <<'EOF'
export function add(a, b) {
  return a + b;
}
EOF
    echo "$dir"
}

make_regressed_fixture() {
    local dir i
    dir=$(fixture_mktemp_dir) || return 1
    mkdir -p "$dir/scripts/lanes"
    {
        echo 'export function branchy(n) {'
        i=1
        while [ "$i" -le 25 ]; do
            echo "  if (n === $i) return $i;"
            i=$((i + 1))
        done
        echo '  return 0;'
        echo '}'
    } > "$dir/scripts/lanes/branchy.mjs"
    echo "$dir"
}

CLEAN=$(make_clean_fixture) || exit 1
rc=0
out=$(cd "$CLEAN" && OXLINT_COMPLEXITY_MAX=5 bash "$GATE" 2>&1) || rc=$?
assert_eq "clean fixture → gate passes (exit 0)" "0" "$rc"
rm -rf "$CLEAN"

REGRESSED=$(make_regressed_fixture) || exit 1
rc=0
out=$(cd "$REGRESSED" && OXLINT_COMPLEXITY_MAX=22 bash "$GATE" 2>&1) || rc=$?
assert_eq "regressed fixture → gate blocks (exit 1)" "1" "$rc"
assert_says "regressed fixture → names the offending function" "branchy" "$out"
assert_says "regressed fixture → names the ratchet value" "max 22" "$out"
rm -rf "$REGRESSED"

NOTOOL=$(make_clean_fixture) || exit 1
NO_BUNX_PATH=$(fixture_mktemp_dir) || exit 1
if PATH="$NO_BUNX_PATH" command -v bunx >/dev/null 2>&1 || PATH="$NO_BUNX_PATH" command -v bun >/dev/null 2>&1; then
    echo "FAIL fixture control: allowlist PATH still resolves bun/bunx"
    FAILED=$((FAILED + 1))
else
    echo "PASS fixture control: allowlist PATH resolves no bun/bunx"
fi
rc=0
out=$(cd "$NOTOOL" && PATH="$NO_BUNX_PATH" "$BASH_ABS" "$GATE" 2>&1) || rc=$?
assert_eq "no bunx on PATH → gate fails open (exit 0)" "0" "$rc"
assert_says "no bunx on PATH → loud WARN" "WARN" "$out"
rm -rf "$NOTOOL" "$NO_BUNX_PATH"

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
fi
echo "$FAILED case(s) FAILED"
exit 1
