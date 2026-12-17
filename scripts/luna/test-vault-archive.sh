#!/usr/bin/env bash
# Promise: a project-record writer lands in 40-Archive/himmel/ (created on first use), the template and docs name both archive halves, and an old flat 40-Archive/ is read and reported without a file moving.
# Platform guard (posix-bash): POSIX bash 3.2+.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ARCH="$SCRIPT_DIR/vault-archive.sh"
TMPL="$ROOT/templates/luna-second-brain"

FAILED=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; FAILED=1; }

W="$(mktemp -d "${TMPDIR:-/tmp}/vault-archive.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT

V1="$W/v1"; mkdir -p "$V1/40-Archive"
out="$(bash "$ARCH" dir "$V1" himmel 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$V1/40-Archive/himmel" ] && [ -d "$V1/40-Archive/himmel" ]; then
  pass "dir himmel creates 40-Archive/himmel/ on first use and prints it"
else fail "dir himmel (rc=$rc out=$out)"; fi

out="$(bash "$ARCH" dir "$V1" personal 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$V1/40-Archive/personal" ] && [ -d "$V1/40-Archive/personal" ]; then
  pass "dir personal creates 40-Archive/personal/ as a sibling"
else fail "dir personal (rc=$rc out=$out)"; fi

V1B="$W/v1b"; mkdir -p "$V1B"
if bash "$ARCH" dir "$V1B" himmel >/dev/null 2>&1 && [ -d "$V1B/40-Archive/himmel" ]; then
  pass "dir himmel creates 40-Archive/himmel/ even with no 40-Archive/ yet"
else fail "dir himmel on a vault without 40-Archive"; fi

V1C="$W/v1c"; mkdir -p "$V1C"
bash "$ARCH" dir "$V1C" bogus >/dev/null 2>&1; rc1=$?
bash "$ARCH" dir "$W/no-such-vault" himmel >/dev/null 2>&1; rc2=$?
if [ "$rc1" -ne 0 ] && [ "$rc2" -ne 0 ] && [ ! -e "$V1C/40-Archive" ] && [ ! -e "$W/no-such-vault" ]; then
  pass "unknown half and missing vault are refused, nothing created"
else fail "refusals (rc1=$rc1 rc2=$rc2)"; fi

V2="$W/v2"; mkdir -p "$V2/40-Archive/old-project"
printf '# Old project\n' > "$V2/40-Archive/old-project/README.md"
printf '# Flat note\n' > "$V2/40-Archive/flat-note.md"
printf '# Archive\n' > "$V2/40-Archive/_index.md"
before="$(cd "$V2" && find . -type f | LC_ALL=C sort)"
out="$(bash "$ARCH" list "$V2" 2>&1)"; rc=$?
after="$(cd "$V2" && find . -type f | LC_ALL=C sort)"
if [ "$rc" -eq 0 ] \
   && printf '%s\n' "$out" | grep -q '^legacy-flat: 2$' \
   && printf '%s\n' "$out" | grep -q 'flat-note.md' \
   && printf '%s\n' "$out" | grep -q 'old-project' \
   && printf '%s\n' "$out" | grep -q '^himmel: 0$' \
   && printf '%s\n' "$out" | grep -q '^personal: 0$'; then
  pass "old flat layout is listed as legacy-flat (2 entries), halves report 0"
else fail "flat list (rc=$rc out=$out)"; fi
if [ "$before" = "$after" ] && [ ! -e "$V2/40-Archive/himmel" ] && [ ! -e "$V2/40-Archive/personal" ]; then
  pass "list never moves or creates anything in a flat vault"
else fail "list mutated the flat vault"; fi

V3="$W/v3"; mkdir -p "$V3/40-Archive/himmel" "$V3/40-Archive/personal"
printf 'x\n' > "$V3/40-Archive/himmel/proj-a.md"
printf 'x\n' > "$V3/40-Archive/himmel/proj-b.md"
printf 'x\n' > "$V3/40-Archive/personal/hw.md"
printf 'x\n' > "$V3/40-Archive/legacy.md"
out="$(bash "$ARCH" list "$V3" 2>&1)"
if printf '%s\n' "$out" | grep -q '^himmel: 2$' && printf '%s\n' "$out" | grep -q '^personal: 1$' \
   && printf '%s\n' "$out" | grep -q '^legacy-flat: 1$'; then
  pass "mixed layout: himmel 2, personal 1, legacy-flat 1"
else fail "mixed list (out=$out)"; fi

V4="$W/v4"; mkdir -p "$V4"
out="$(bash "$ARCH" list "$V4" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -q '^legacy-flat: 0$' && [ ! -e "$V4/40-Archive" ]; then
  pass "vault without 40-Archive lists cleanly and stays untouched"
else fail "empty list (rc=$rc out=$out)"; fi

idx="$TMPL/40-Archive/_index.md"
if grep -qE '^- .*personal/.*(station|hardware|life)' "$idx" && grep -qE '^- .*himmel/.*project' "$idx"; then
  pass "template 40-Archive/_index.md names personal/ and himmel/ one line each"
else fail "template _index.md does not name both halves"; fi
if [ -f "$TMPL/40-Archive/personal/_index.md" ] && [ -f "$TMPL/40-Archive/himmel/_index.md" ]; then
  pass "template ships 40-Archive/personal/_index.md and 40-Archive/himmel/_index.md"
else fail "template halves missing their _index.md"; fi

if grep -q '40-Archive/personal/' "$ROOT/docs/luna/README.md" && grep -q '40-Archive/himmel/' "$ROOT/docs/luna/README.md"; then
  pass "docs/luna/README.md names both archive halves"
else fail "docs/luna/README.md does not name both halves"; fi

[ "$FAILED" -eq 0 ] && { echo "ALL PASS"; exit 0; }
echo "FAILED"; exit 1
