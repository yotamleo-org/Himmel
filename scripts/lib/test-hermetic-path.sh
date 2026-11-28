#!/usr/bin/env bash
# scripts/lib/test-hermetic-path.sh — unit tests for the shared hermetic-PATH
# helpers.
#
# The library had NO direct test: every assertion about it was indirect, through
# whichever suite happened to source it. That is how the same defect class shipped
# three times in one week (node, bun,
# uv/graphify) plus its inverse (an allowlist built from a
# directory). These cases pin the CONTRACT itself, so the next regression is
# caught here rather than in a downstream fixture's confusing red.
#
# Platform guard: POSIX bash 3.2+. Pure shell over a scratch dir.
# The library under test is itself sourced only by shell suites; these cases
# name their stub files through HERMETIC_EXE_SUFFIX, the same constant it uses.
#
# Usage: bash scripts/lib/test-hermetic-path.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

pass=0
fails=0
ok()  { pass=$((pass+1)); echo "  ok: $1"; }
bad() { fails=$((fails+1)); echo "  FAIL: $1"; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
check_not() { local d="$1"; shift; if "$@"; then bad "$d"; else ok "$d"; fi; }

# shellcheck disable=SC2317,SC2329
fail() { printf 'test-hermetic-path: %s\n' "$*" >&2; return 1; }

# shellcheck source=scripts/lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/hermetic-path.sh"

tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/hermetic-path-test.XXXXXX")" || {
    echo "FATAL: could not create scratch dir" >&2; exit 1; }
trap 'rm -rf "$tmpdir"' EXIT

echo "[test-hermetic-path] build_hermetic_bin links bash even when unnamed"
d1="$tmpdir/d1"
build_hermetic_bin "$d1" sed
check "bash is linked without being asked for" test -e "$d1/bash$HERMETIC_EXE_SUFFIX"
check "the named tool is linked" test -e "$d1/sed$HERMETIC_EXE_SUFFIX"
check "an unnamed tool is NOT linked" test ! -e "$d1/awk$HERMETIC_EXE_SUFFIX"

echo "[test-hermetic-path] the built dir actually RESOLVES its tools"
check "bash resolves under the built dir alone" \
  env PATH="$d1" bash -c 'command -v bash >/dev/null'
check "sed resolves under the built dir alone" \
  env PATH="$d1" bash -c 'command -v sed >/dev/null'
check "an unlinked tool does NOT resolve there" \
  env PATH="$d1" bash -c '! command -v awk >/dev/null'

echo "[test-hermetic-path] build_hermetic_bin creates a dir that does not exist yet"
d2="$tmpdir/nested/deeper"
build_hermetic_bin "$d2" cat
check "nested destination created" test -d "$d2"
check "tool present in nested destination" test -e "$d2/cat$HERMETIC_EXE_SUFFIX"

echo "[test-hermetic-path] a missing tool is REPORTED, not masked (fail-open guard)"
d4="$tmpdir/d4"
check_not "a missing NON-FINAL tool makes build_hermetic_bin fail" \
  build_hermetic_bin "$d4" definitely-not-a-real-tool-2535 sed
check "the tools that DID resolve are still linked (every tool is attempted)" \
  test -e "$d4/sed$HERMETIC_EXE_SUFFIX"
check "the missing tool leaves no poisoned stub behind" \
  test ! -e "$d4/definitely-not-a-real-tool-2535$HERMETIC_EXE_SUFFIX"

echo "[test-hermetic-path] hermetic_path_excludes"
withbun="$tmpdir/withbun"; mkdir -p "$withbun"
printf '#!/bin/sh\nexit 0\n' > "$withbun/bun$HERMETIC_EXE_SUFFIX"
chmod +x "$withbun/bun$HERMETIC_EXE_SUFFIX"
check "hermetic_path_excludes is in scope for the negative cases below" \
  test "$(type -t hermetic_path_excludes 2>/dev/null)" = function
check "reports EXCLUDED when the tool is absent" \
  hermetic_path_excludes "$d1" bun
check_not "reports NOT-excluded when the tool is present" \
  hermetic_path_excludes "$withbun" bun
check_not "a later dir carrying the tool is still caught" \
  hermetic_path_excludes "$d1:$withbun" bun
check_not "checks every named tool, not just the first" \
  hermetic_path_excludes "$withbun" node bun
check "empty PATH segments do not crash it" \
  hermetic_path_excludes ":$d1:" bun
_prev_cwd="$PWD"
cd "$withbun" || bad "could not cd into the fixture dir"
check_not "an empty segment is read as the cwd, not skipped" \
  hermetic_path_excludes ":/nonexistent:" bun
check_not "an entirely empty PATH is the cwd (0 fields, not 'nothing')" \
  hermetic_path_excludes "" bun
check_not "a lone ':' is the cwd" \
  hermetic_path_excludes ":" bun
check_not "a TRAILING empty segment is not dropped" \
  hermetic_path_excludes "/nonexistent:" bun
check_not "a LEADING empty segment is not dropped" \
  hermetic_path_excludes ":/nonexistent" bun
check "a path with no empty segment still reports EXCLUDED" \
  hermetic_path_excludes "/nonexistent" bun
cd "$_prev_cwd" || bad "could not restore cwd"

echo "[test-hermetic-path] scrub_path still drops a dir WHOLESALE (the hazard the helpers exist for)"
check "a dir carrying the scrubbed tool is dropped entirely" \
  test -z "$(scrub_path "$withbun" bun)"
printf "x" > "$withbun/sed$HERMETIC_EXE_SUFFIX"; chmod +x "$withbun/sed$HERMETIC_EXE_SUFFIX"
check "sibling tools in that dir go with it" \
  test -z "$(scrub_path "$withbun" bun)"

echo "[test-hermetic-path] the documented composition is safe end to end"
d3="$tmpdir/d3"
build_hermetic_bin "$d3" sed
composed="$d3:$(scrub_path "$withbun" bun)"
check "composed PATH resolves the interpreter" \
  env PATH="$composed" bash -c 'command -v bash >/dev/null'
check "composed PATH excludes the scrubbed tool" hermetic_path_excludes "$composed" bun

echo "[test-hermetic-path] HIMMEL-2538: PATH splitting must not glob-expand a segment"
globdir="$tmpdir/globdir"; mkdir -p "$globdir"
realmatch="$globdir/xAAA"; mkdir -p "$realmatch"
printf '#!/bin/sh\nexit 0\n' > "$realmatch/bun$HERMETIC_EXE_SUFFIX"
chmod +x "$realmatch/bun$HERMETIC_EXE_SUFFIX"
globseg="$globdir/x*"
check "sanity: the literal glob-metacharacter path does not exist as a real dir" \
  test ! -e "$globseg"
check "hermetic_path_excludes must not glob-expand the segment into a real match (correctly EXCLUDED: the literal segment does not exist)" \
  hermetic_path_excludes "$globseg" bun
check "scrub_path must not drop a dir it glob-expanded into by accident" \
  test "$(scrub_path "$globseg" bun)" = "$globseg"

echo "[test-hermetic-path] HIMMEL-2538: the caller's noglob (\$-'s f flag) state is restored"
set +f
hermetic_path_excludes "$tmpdir" bun >/dev/null 2>&1
case "$-" in
  *f*) bad "hermetic_path_excludes leaves noglob ON when the caller had it OFF" ;;
  *) ok "hermetic_path_excludes restores noglob OFF" ;;
esac
scrub_path "$tmpdir" bun >/dev/null 2>&1
case "$-" in
  *f*) bad "scrub_path leaves noglob ON when the caller had it OFF" ;;
  *) ok "scrub_path restores noglob OFF" ;;
esac
set -f
hermetic_path_excludes "$tmpdir" bun >/dev/null 2>&1
case "$-" in
  *f*) ok "hermetic_path_excludes leaves noglob ON when the caller had it ON" ;;
  *) bad "hermetic_path_excludes turned noglob OFF when the caller had it ON" ;;
esac
scrub_path "$tmpdir" bun >/dev/null 2>&1
case "$-" in
  *f*) ok "scrub_path leaves noglob ON when the caller had it ON" ;;
  *) bad "scrub_path turned noglob OFF when the caller had it ON" ;;
esac
set +f

echo
if [ "$fails" -eq 0 ]; then echo "[test-hermetic-path] pass=$pass fail=0"; exit 0; fi
echo "[test-hermetic-path] pass=$pass fail=$fails"; exit 1
