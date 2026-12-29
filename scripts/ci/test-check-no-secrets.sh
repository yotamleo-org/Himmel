#!/usr/bin/env bash
# Smoke test for scripts/ci/check-no-secrets.sh.
#
# Creates hermetic sandboxes (mktemp -d), exercises each case, asserts rc.
# The guard accepts an optional positional scan dir; tests pass the sandbox dir.
#
# Usage: bash scripts/ci/test-check-no-secrets.sh
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

GUARD="$(cd "$(dirname "$0")" && pwd)/check-no-secrets.sh"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

echo "== Case A: clean workflow =="
dir_a=$(mktemp -d)
cat > "$dir_a/clean.yml" <<'YAML'
name: CI
on: [push]
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
YAML
bash "$GUARD" "$dir_a"
rc=$?
if [ "$rc" -eq 0 ]; then pass "clean.yml -> exit 0"; else fail "clean.yml -> expected 0 got $rc"; fi
rm -rf "$dir_a"

echo "== Case B: leaking workflow =="
dir_b=$(mktemp -d)
# shellcheck disable=SC2016  # single-quotes intentional: prevent ${{ expansion
piece1='${{ '
piece2='secrets.FOO }}'
printf 'name: Release\non: [push]\njobs:\n  deploy:\n    runs-on: ubuntu-latest\n    env:\n      TOKEN: %s%s\n' \
  "$piece1" "$piece2" > "$dir_b/leak.yml"
out=$(bash "$GUARD" "$dir_b" 2>&1)
rc=$?
if [ "$rc" -eq 1 ]; then pass "leak.yml -> exit 1"; else fail "leak.yml -> expected 1 got $rc"; fi
if grepq "$out" -F "leak.yml"; then
  pass "leak.yml -> filename reported"
else
  fail "leak.yml -> expected filename in output, got: $out"
fi
rm -rf "$dir_b"

echo "== Case C: comment-only mention of secrets =="
dir_c=$(mktemp -d)
cat > "$dir_c/comment.yml" <<'YAML'
name: Docs
# This job does NOT use any secrets.
# See docs/secrets-policy.md for the secrets rotation schedule.
on: [push]
jobs:
  docs:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
YAML
bash "$GUARD" "$dir_c"
rc=$?
if [ "$rc" -eq 0 ]; then pass "comment-only secrets -> exit 0 (no FP)"; else fail "comment-only secrets -> expected 0 got $rc"; fi
rm -rf "$dir_c"

REAL_SNYK="$(cd "$(dirname "$0")/../.." && pwd)/.github/workflows/snyk-weekly.yml"
allowed_line="      SNYK_TOKEN: ${piece1}secrets.SNYK_TOKEN }}"

echo "== Case D: the real snyk-weekly.yml =="
dir_d=$(mktemp -d "${TMPDIR:-/tmp}/no-secrets.XXXXXX") || exit 1
cp "$REAL_SNYK" "$dir_d/snyk-weekly.yml" || fail "the fixture copy failed"
bash "$GUARD" "$dir_d" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass "snyk-weekly.yml SNYK_TOKEN line -> exit 0"; else fail "snyk-weekly.yml SNYK_TOKEN line -> expected 0 got $rc"; fi
rm -rf "$dir_d"

echo "== Case E: a second secret in snyk-weekly.yml =="
dir_e=$(mktemp -d "${TMPDIR:-/tmp}/no-secrets.XXXXXX") || exit 1
cp "$REAL_SNYK" "$dir_e/snyk-weekly.yml" || fail "the fixture copy failed"
printf '      OTHER: %ssecrets.OTHER }}\n' "$piece1" >> "$dir_e/snyk-weekly.yml"
bash "$GUARD" "$dir_e" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then pass "second secret in snyk-weekly.yml -> exit 1"; else fail "second secret in snyk-weekly.yml -> expected 1 got $rc"; fi
rm -rf "$dir_e"

echo "== Case F: the same line in another workflow =="
dir_f=$(mktemp -d "${TMPDIR:-/tmp}/no-secrets.XXXXXX") || exit 1
printf 'name: X\non: [push]\njobs:\n  j:\n    runs-on: ubuntu-latest\n    env:\n%s\n' "$allowed_line" > "$dir_f/other.yml"
bash "$GUARD" "$dir_f" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then pass "SNYK_TOKEN line in other.yml -> exit 1"; else fail "SNYK_TOKEN line in other.yml -> expected 1 got $rc"; fi
rm -rf "$dir_f"

echo "== Case G: a forged path:line:content suffix in another workflow =="
dir_g=$(mktemp -d "${TMPDIR:-/tmp}/no-secrets.XXXXXX") || exit 1
printf 'name: X\non: [push]\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo %ssecrets.DEPLOY_KEY }} x/snyk-weekly.yml:1:SNYK_TOKEN: %ssecrets.SNYK_TOKEN }}\n' "$piece1" "$piece1" > "$dir_g/other.yml"
bash "$GUARD" "$dir_g" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then pass "forged snyk-weekly.yml suffix in other.yml -> exit 1"; else fail "forged snyk-weekly.yml suffix in other.yml -> expected 1 got $rc"; fi
rm -rf "$dir_g"

echo "== Case H: snyk-weekly.yml in a subdirectory =="
dir_h=$(mktemp -d "${TMPDIR:-/tmp}/no-secrets.XXXXXX") || exit 1
mkdir "$dir_h/subdir"
cp "$REAL_SNYK" "$dir_h/subdir/snyk-weekly.yml" || fail "the fixture copy failed"
bash "$GUARD" "$dir_h" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then pass "subdir/snyk-weekly.yml -> exit 1"; else fail "subdir/snyk-weekly.yml -> expected 1 got $rc"; fi
rm -rf "$dir_h"

REAL_SOCKET="$(cd "$(dirname "$0")/../.." && pwd)/.github/workflows/socket-scan.yml"
socket_line="      SOCKET_DEV_API_KEY: ${piece1}secrets.SOCKET_DEV_API_KEY }}"

echo "== Case I: the real socket-scan.yml =="
dir_i=$(mktemp -d "${TMPDIR:-/tmp}/no-secrets.XXXXXX") || exit 1
cp "$REAL_SOCKET" "$dir_i/socket-scan.yml" || fail "the fixture copy failed"
bash "$GUARD" "$dir_i" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass "socket-scan.yml SOCKET_DEV_API_KEY lines -> exit 0"; else fail "socket-scan.yml SOCKET_DEV_API_KEY lines -> expected 0 got $rc"; fi
rm -rf "$dir_i"

echo "== Case J: the same line in another workflow =="
dir_j=$(mktemp -d "${TMPDIR:-/tmp}/no-secrets.XXXXXX") || exit 1
printf 'name: X\non: [push]\njobs:\n  j:\n    runs-on: ubuntu-latest\n    env:\n%s\n' "$socket_line" > "$dir_j/other.yml"
bash "$GUARD" "$dir_j" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then pass "SOCKET_DEV_API_KEY line in other.yml -> exit 1"; else fail "SOCKET_DEV_API_KEY line in other.yml -> expected 1 got $rc"; fi
rm -rf "$dir_j"

echo "== Case K: another secret in socket-scan.yml =="
dir_k=$(mktemp -d "${TMPDIR:-/tmp}/no-secrets.XXXXXX") || exit 1
cp "$REAL_SOCKET" "$dir_k/socket-scan.yml" || fail "the fixture copy failed"
printf '      OTHER: %ssecrets.OTHER }}\n' "$piece1" >> "$dir_k/socket-scan.yml"
bash "$GUARD" "$dir_k" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then pass "second secret in socket-scan.yml -> exit 1"; else fail "second secret in socket-scan.yml -> expected 1 got $rc"; fi
rm -rf "$dir_k"

echo "== Case L: the snyk line in socket-scan.yml =="
dir_l=$(mktemp -d "${TMPDIR:-/tmp}/no-secrets.XXXXXX") || exit 1
cp "$REAL_SOCKET" "$dir_l/socket-scan.yml" || fail "the fixture copy failed"
printf '%s\n' "$allowed_line" >> "$dir_l/socket-scan.yml"
bash "$GUARD" "$dir_l" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then pass "SNYK_TOKEN line in socket-scan.yml -> exit 1"; else fail "SNYK_TOKEN line in socket-scan.yml -> expected 1 got $rc"; fi
rm -rf "$dir_l"

echo "== Case M: a suffix after the SNYK_TOKEN line in snyk-weekly.yml =="
dir_m=$(mktemp -d "${TMPDIR:-/tmp}/no-secrets.XXXXXX") || exit 1
printf 'name: X\non: [push]\njobs:\n  j:\n    runs-on: ubuntu-latest\n    env:\n%s %ssecrets.X }}\n' "$allowed_line" "$piece1" > "$dir_m/snyk-weekly.yml"
bash "$GUARD" "$dir_m" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then pass "suffixed SNYK_TOKEN line in snyk-weekly.yml -> exit 1"; else fail "suffixed SNYK_TOKEN line in snyk-weekly.yml -> expected 1 got $rc"; fi
rm -rf "$dir_m"

echo "== Case N: a suffix after the SOCKET_DEV_API_KEY line in socket-scan.yml =="
dir_n=$(mktemp -d "${TMPDIR:-/tmp}/no-secrets.XXXXXX") || exit 1
printf 'name: X\non: [push]\njobs:\n  j:\n    runs-on: ubuntu-latest\n    env:\n%s %ssecrets.X }}\n' "$socket_line" "$piece1" > "$dir_n/socket-scan.yml"
bash "$GUARD" "$dir_n" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then pass "suffixed SOCKET_DEV_API_KEY line in socket-scan.yml -> exit 1"; else fail "suffixed SOCKET_DEV_API_KEY line in socket-scan.yml -> expected 1 got $rc"; fi
rm -rf "$dir_n"

echo "== Case O: a prefix before the SNYK_TOKEN line in snyk-weekly.yml =="
dir_o=$(mktemp -d "${TMPDIR:-/tmp}/no-secrets.XXXXXX") || exit 1
printf 'name: X\non: [push]\njobs:\n  j:\n    runs-on: ubuntu-latest\n    env:\n      OTHER: %ssecrets.X }} %s\n' "$piece1" "${allowed_line#      }" > "$dir_o/snyk-weekly.yml"
bash "$GUARD" "$dir_o" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then pass "prefixed SNYK_TOKEN line in snyk-weekly.yml -> exit 1"; else fail "prefixed SNYK_TOKEN line in snyk-weekly.yml -> expected 1 got $rc"; fi
rm -rf "$dir_o"

echo "== Case P: a prefix before the SOCKET_DEV_API_KEY line in socket-scan.yml =="
dir_p=$(mktemp -d "${TMPDIR:-/tmp}/no-secrets.XXXXXX") || exit 1
printf 'name: X\non: [push]\njobs:\n  j:\n    runs-on: ubuntu-latest\n    env:\n      OTHER: %ssecrets.X }} %s\n' "$piece1" "${socket_line#      }" > "$dir_p/socket-scan.yml"
bash "$GUARD" "$dir_p" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then pass "prefixed SOCKET_DEV_API_KEY line in socket-scan.yml -> exit 1"; else fail "prefixed SOCKET_DEV_API_KEY line in socket-scan.yml -> expected 1 got $rc"; fi
rm -rf "$dir_p"

REAL_MODEL="$(cd "$(dirname "$0")/../.." && pwd)/.github/workflows/model-nightly.yml"
model_line="          OPENROUTER_TEST_API_KEY: ${piece1}secrets.OPENROUTER_TEST_API_KEY }}"

# shellcheck source=../lib/prim.sh
. "$(dirname "$0")/../lib/prim.sh" || exit 1

echo "== Case Q: the real model-nightly.yml =="
dir_q=$(tmpdir) || exit 1
cp "$REAL_MODEL" "$dir_q/model-nightly.yml" || fail "the fixture copy failed"
bash "$GUARD" "$dir_q" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass "model-nightly.yml OPENROUTER_TEST_API_KEY line -> exit 0"; else fail "model-nightly.yml OPENROUTER_TEST_API_KEY line -> expected 0 got $rc"; fi
rm -rf "$dir_q"

echo "== Case R: the same line in another workflow =="
dir_r=$(tmpdir) || exit 1
printf 'name: X\non: [push]\njobs:\n  j:\n    runs-on: ubuntu-latest\n    env:\n%s\n' "$model_line" > "$dir_r/other.yml"
bash "$GUARD" "$dir_r" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then pass "OPENROUTER_TEST_API_KEY line in other.yml -> exit 1"; else fail "OPENROUTER_TEST_API_KEY line in other.yml -> expected 1 got $rc"; fi
rm -rf "$dir_r"

REAL_JIRA="${REAL_MODEL%/*}/jira-live.yml"

echo "== Case S: the real jira-live.yml =="
dir_s=$(tmpdir) || exit 1
cp "$REAL_JIRA" "$dir_s/jira-live.yml" || fail "the fixture copy failed"
bash "$GUARD" "$dir_s" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass "jira-live.yml three secret lines -> exit 0"; else fail "jira-live.yml three secret lines -> expected 0 got $rc"; fi
rm -rf "$dir_s"

echo "== Case T: each of those lines in another workflow =="
for name in JIRA_BASE_URL JIRA_EMAIL JIRA_API_TOKEN; do
  dir_t=$(tmpdir) || exit 1
  printf 'name: X\non: [push]\njobs:\n  j:\n    runs-on: ubuntu-latest\n    env:\n      %s: %ssecrets.%s }}\n' "$name" "$piece1" "$name" > "$dir_t/other.yml"
  bash "$GUARD" "$dir_t" >/dev/null 2>&1
  rc=$?
  if [ "$rc" -eq 1 ]; then pass "$name line in other.yml -> exit 1"; else fail "$name line in other.yml -> expected 1 got $rc"; fi
  rm -rf "$dir_t"
done

if [ "$failures" -eq 0 ]; then
  echo "OK: all cases passed"
  exit 0
else
  echo "FAIL: $failures case(s) failed"
  exit 1
fi
