#!/usr/bin/env bash
# no-operator-literals.sh - no file adopt.sh copies to adopters (PORTABLE_FILES) names the org slug
# or carries the operator's critic compliance ruling (docs/internals/critic-panel-compliance.md).
# A RESIDUAL file names the slug until its own slice converts it; a stale entry fails.
# shellcheck disable=SC2015  # A && B || C: both branches only print and count
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RESIDUAL='
scripts/cr/critics.json
scripts/hooks/check-worktree-isolation.sh
scripts/lib/coderabbit-trigger-ledger.sh
scripts/handover/merge-on-green.sh
'

portable_files() {
  awk '/^PORTABLE_FILES=\(/{on=1; next} on && /^\)/{exit} on{sub(/#.*/, ""); gsub(/["\047]/, ""); for (i = 1; i <= NF; i++) print $i}' "$1/scripts/adopt.sh"
}

is_residual() { case "$1" in *"
$2
"*) return 0 ;; esac; return 1; }

lint() {
  local root="$1" residual="$2" n=0 f listed
  listed="
$(portable_files "$root")
"
  for f in $residual; do
    is_residual "$listed" "$f" || echo "FAIL: $f is listed as a residual but is not in PORTABLE_FILES"
  done
  while IFS= read -r f; do
    n=$((n+1))
    [ -f "$root/$f" ] || continue
    [ -r "$root/$f" ] || { echo "FAIL: $f cannot be read"; continue; }
    if grep -qi 'yotamleo-org' "$root/$f"; then
      is_residual "$residual" "$f" || echo "FAIL: $f names the operator's org slug"
    elif is_residual "$residual" "$f"; then
      echo "FAIL: $f is listed as a residual but no longer names the org slug: drop it from RESIDUAL"
    fi
    grep -qE '"_compliance"|operator-authorized' "$root/$f" && echo "FAIL: $f carries the operator's compliance ruling"
  done < <(portable_files "$root")
  [ "$n" -gt 0 ] || echo "FAIL: scripts/adopt.sh has no PORTABLE_FILES entries"
}

fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1"; printf '      got: %s\n' "$2"; fails=$((fails+1)); }; }

check "the repo's PORTABLE_FILES carry no operator literal" "$(lint "$REPO_ROOT" "$RESIDUAL")" ""

# shellcheck source=../lib/prim.sh
. "$REPO_ROOT/scripts/lib/prim.sh" || exit 1
tmp="$(tmpdir)" || { echo "FAIL: tmpdir failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/scripts/cr"
printf '%s\n' 'PORTABLE_FILES=(' '  scripts/cr/a.json  # a comment' '  scripts/cr/b.sh' '  scripts/cr/gone.sh' ')' 'echo scripts/cr/c.sh' > "$tmp/scripts/adopt.sh"
printf '%s\n' '{ "panel": [] }' > "$tmp/scripts/cr/a.json"
printf '%s\n' 'echo hi' > "$tmp/scripts/cr/b.sh"
printf '%s\n' 'echo yotamleo-org' > "$tmp/scripts/cr/c.sh"
check "CONTROL: a clean fixture passes (a file outside the list is not read)" "$(lint "$tmp" "")" ""
printf '%s\n' '{ "origin_nwo": "Yotamleo-Org/Himmel" }' > "$tmp/scripts/cr/a.json"
check "RED: the org slug in a portable file fails, in any case" "$(lint "$tmp" "")" "FAIL: scripts/cr/a.json names the operator's org slug"
check "CONTROL: a residual file may still name the slug" "$(lint "$tmp" "
scripts/cr/a.json
")" ""
printf '%s\n' '{ "panel": [] }' > "$tmp/scripts/cr/a.json"
check "RED: a residual that no longer names the slug fails" "$(lint "$tmp" "
scripts/cr/a.json
")" "FAIL: scripts/cr/a.json is listed as a residual but no longer names the org slug: drop it from RESIDUAL"
printf '%s\n' '{ "_compliance": "x", "panel": [] }' > "$tmp/scripts/cr/a.json"
check "RED: a _compliance field fails" "$(lint "$tmp" "")" "FAIL: scripts/cr/a.json carries the operator's compliance ruling"
printf '%s\n' '{ "panel": [] }' > "$tmp/scripts/cr/a.json"
printf '%s\n' 'echo "EXCEPTION (operator-authorized 2026-07-17)"' > "$tmp/scripts/cr/b.sh"
check "RED: an operator-authorized exception fails" "$(lint "$tmp" "")" "FAIL: scripts/cr/b.sh carries the operator's compliance ruling"
check "RED: a residual outside PORTABLE_FILES fails" "$(lint "$tmp" "
scripts/cr/typo.sh
")" "FAIL: scripts/cr/typo.sh is listed as a residual but is not in PORTABLE_FILES
FAIL: scripts/cr/b.sh carries the operator's compliance ruling"
printf '%s\n' 'PORTABLE_FILES=(' ')' > "$tmp/scripts/adopt.sh"
check "RED: an empty PORTABLE_FILES list fails" "$(lint "$tmp" "")" "FAIL: scripts/adopt.sh has no PORTABLE_FILES entries"

[ "$fails" -eq 0 ] && echo "PASS: no-operator-literals" || echo "FAIL: no-operator-literals ($fails)"
[ "$fails" -eq 0 ]
