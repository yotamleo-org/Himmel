#!/usr/bin/env bash
# Promise: every row of limits/protected.tsv still finds its number in its home file, and raising a soft limit
# needs no trust review while the checks that hold the limits do, and those checks take no limit from a new variable.
# Platform guard (posix-bash): POSIX bash 3.2+.
set -uo pipefail

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

rc=0
grep -q 6144 "$REPO/scripts/ci/check-claude-md-budget.sh" && rc=1
grep -q 'ROWS=' "$REPO/scripts/ci/check-doc-byte-budgets.sh" && rc=1
[ -f "$REPO/limits/soft.tsv" ] || rc=1
grep -Eq 'LIMITS_|SOFT_FILE|process\.env' "$REPO/scripts/ci/check-claude-md-budget.sh" "$REPO/scripts/ci/check-doc-byte-budgets.sh" && rc=1
# shellcheck disable=SC2016
extra=$(grep -o '\${[A-Z_]*:-' "$REPO/scripts/ci/check-claude-md-budget.sh" | tr -d '${:-' | grep -vx -e TMPDIR -e CLAUDE_MD_MAX_BYTES)
[ -z "$extra" ] || rc=1
if [ "$rc" -eq 0 ]; then pass no-literal-in-checks; else fail "no-literal-in-checks: a budget literal or a new env name is in a check script (extra=$extra)"; fi

matches_any() {
    local p
    while IFS= read -r p; do
        case "$p" in ''|'#'*) continue ;; esac
        if grep -Eq -- "$p" <<< "$2"; then return 0; fi
    done < "$1"
    return 1
}
rc=0
[ -f "$REPO/limits/soft.tsv" ] || rc=1
for f in "$REPO/scripts/ci/ci-trust-paths.txt" "$REPO/scripts/ci/core-paths.txt"; do
    if matches_any "$f" limits/soft.tsv || matches_any "$f" limits/protected.tsv; then rc=1; fi
done
for p in scripts/ci/check-claude-md-budget.sh scripts/ci/check-doc-byte-budgets.sh .pre-commit-config.yaml; do
    matches_any "$REPO/scripts/ci/ci-trust-paths.txt" "$p" || rc=1
done
if [ "$rc" -eq 0 ]; then pass soft-not-trust-path; else fail "soft-not-trust-path: limits/ matches a trust or core pattern, or an enforcing file no longer does"; fi

rc=0 bad=""
if [ ! -f "$REPO/limits/protected.tsv" ]; then rc=1 bad="no limits/protected.tsv"; fi
while IFS=$'\t' read -r id value _ home needle _ _; do
    case "$id" in ''|'#'*) continue ;; esac
    needle=${needle//\\t/$'\t'}
    if ! [[ "$value" =~ ^([0-9]+(\.[0-9]+)?|-)$ ]]; then rc=1; bad="$bad $id:value"; continue; fi
    if [ ! -f "$REPO/$home" ]; then rc=1; bad="$bad $id:home"; continue; fi
    if ! grep -qF -e "$needle" "$REPO/$home"; then rc=1; bad="$bad $id:needle"; continue; fi
    needle_lines=$(grep -F -e "$needle" "$REPO/$home")
    if [ "$value" != "-" ] && ! grep -qF -e "$value" <<< "$needle_lines"; then rc=1; bad="$bad $id:value-not-on-line"; fi
done < "$REPO/limits/protected.tsv"
if [ "$rc" -eq 0 ]; then pass inventory-needles; else fail "inventory-needles:$bad"; fi

echo
if [ "$failures" -eq 0 ]; then echo "all cases passed"; exit 0; fi
printf '%s case(s) failed\n' "$failures"
exit 1
