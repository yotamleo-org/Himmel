#!/usr/bin/env bash
# Test that shipped lockfiles resolve a package at or above the release that fixes an
# advisory: postcss-selector-parser in the docs site (GHSA-rj75-hqrm-r3gf) and zod under
# the MCP server and AG-UI client lockfiles (SNYK-JS-ZOD-20510278, CVE-2023-54404).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
FIX="$HERE/test-lockfile-advisory-floor-fixtures"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

lock_versions() {
  case "$1" in
    *.mod) awk -v m="$2" '{ sub(/\/\/.*/, ""); gsub(/["`]/, ""); sub(/^[[:space:]]*(require|replace)[[:space:]]+/, "") } $1 == m && /=>/ { exit 1 } $1 == m { sub(/^v/, "", $2); print $2 }' "$1"; return ;;
    *.lock) grep -oE "\[\"$2@[^\"]+\"" "$1" | sed -E 's/^.*@//; s/"$//' ; return ;;
  esac
  node -e 'const l = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); const n = "node_modules/" + process.argv[2]; for (const [k, v] of Object.entries(l.packages)) if (k === n || k.endsWith("/" + n)) { if (!v.version) process.exit(1); console.log(v.version) }' "$1" "$2"
}

version_ge() {
  local IFS=. i a b
  local -a have want
  read -r -a have <<< "$1"
  read -r -a want <<< "$2"
  for i in 0 1 2; do
    a="${have[i]:-0}"
    b="${want[i]:-0}"
    case "$a$b" in *[!0-9]*) return 1 ;; esac
    [ "$a" -gt "$b" ] && return 0
    [ "$a" -lt "$b" ] && return 1
  done
  return 0
}

meets_floor() {
  local versions v
  versions=$(lock_versions "$1" "$2" 2>/dev/null) || return 2
  [ -n "$versions" ] || return 2
  while IFS= read -r v; do
    v="${v%%+*}"
    version_ge "${v%%-*}" "$3" || return 1
    [ "$v" = "${v%%-*}" ] || [ "${v%%-*}" != "$3" ] || return 1
  done <<< "$versions"
  return 0
}

meets_floor "$FIX/site-package-lock.pre-fix.json" postcss-selector-parser 7.1.6
case $? in
  1) pass "pre-fix fixture is flagged below the 7.1.6 floor" ;;
  0) fail "pre-fix fixture is not flagged: it resolves postcss-selector-parser at or above 7.1.6" ;;
  *) fail "pre-fix fixture lookup failed: missing, malformed or no postcss-selector-parser entry" ;;
esac

meets_floor "$REPO_ROOT/site/package-lock.json" postcss-selector-parser 7.1.6
case $? in
  0) pass "site/package-lock.json resolves postcss-selector-parser >= 7.1.6 (GHSA-rj75-hqrm-r3gf)" ;;
  1) fail "site/package-lock.json resolves postcss-selector-parser $(lock_versions "$REPO_ROOT/site/package-lock.json" postcss-selector-parser | tr '\n' ' ')below 7.1.6 (GHSA-rj75-hqrm-r3gf)" ;;
  *) fail "site/package-lock.json lookup failed: unreadable or no postcss-selector-parser entry" ;;
esac

lgpl_raw=$(node -e 'const l = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); for (const [k, v] of Object.entries(l.packages)) if (/LGPL/.test(v.license || "")) console.log(k.replace(/^.*node_modules\//, ""))' "$REPO_ROOT/site/package-lock.json")
lgpl_rc=$?
lgpl_pkgs=$(printf '%s\n' "$lgpl_raw" | sed -E 's#^(@img/sharp(-libvips)?)-.*#\1#' | sort -u)
missing=""
for p in $lgpl_pkgs; do
  grep -qF "\`$p\`" "$REPO_ROOT/scripts/docs/licence-records.md" || missing="$missing $p"
done
if [ "$lgpl_rc" -ne 0 ]; then
  fail "site/package-lock.json LGPL enumeration failed: unreadable or malformed lockfile"
elif [ -z "$lgpl_pkgs" ]; then
  pass "site/package-lock.json carries no LGPL package"
elif [ -z "$missing" ]; then
  pass "every LGPL family in site/package-lock.json is recorded in scripts/docs/licence-records.md"
else
  fail "LGPL packages in site/package-lock.json missing from scripts/docs/licence-records.md:$missing"
fi

floor_rows() {
  meets_floor "$FIX/$1" "$3" "$4"
  case $? in
    1) pass "$1 is flagged below the $4 floor" ;;
    0) fail "$1 is not flagged: it resolves $3 at or above $4" ;;
    *) fail "$1 lookup failed: missing, malformed or no $3 entry" ;;
  esac
  meets_floor "$REPO_ROOT/$2" "$3" "$4"
  case $? in
    0) pass "$2 resolves $3 >= $4 ($5)" ;;
    1) fail "$2 resolves $3 $(lock_versions "$REPO_ROOT/$2" "$3" | tr '\n' ' ')below $4 ($5)" ;;
    *) fail "$2 lookup failed: unreadable or no $3 entry" ;;
  esac
}

zod_adv=SNYK-JS-ZOD-20510278
floor_rows jira-package-lock.pre-fix.json scripts/jira/package-lock.json zod 4.6.6 "$zod_adv"
floor_rows luna-correlate-bun.pre-fix.lock marketplace/plugins/luna-correlate/bun.lock zod 4.6.6 "$zod_adv"
floor_rows telegram-himmel-bun.pre-fix.lock marketplace/plugins/telegram-himmel/bun.lock zod 4.6.6 "$zod_adv"
floor_rows agui-web-bun.pre-fix.lock scripts/config-ui/agui-web/bun.lock zod 4.6.6 "$zod_adv"
floor_rows core-go.pre-fix.mod core/go.mod golang.org/x/text 0.41.0 "GHSA-jpjm-c3r5-q96r, GO-2026-6629"
meets_floor "$FIX/go-single-line.mod" golang.org/x/text 0.41.0
case $? in
  0) pass "a require on one line of go.mod is read" ;;
  *) fail "a require on one line of go.mod is not read" ;;
esac
for replaced in go-replaced.mod go-replaced-quoted.mod; do
  if [ -r "$FIX/$replaced" ] && ! lock_versions "$FIX/$replaced" golang.org/x/text >/dev/null; then pass "$replaced replaces the package and is refused"
  else fail "$replaced replaces the package and is read as if it did not"; fi
done
meets_floor "$REPO_ROOT/marketplace/plugins/himmel-bus/package-lock.json" zod 4.6.6
case $? in
  0) pass "marketplace/plugins/himmel-bus/package-lock.json resolves zod >= 4.6.6 ($zod_adv)" ;;
  *) fail "marketplace/plugins/himmel-bus/package-lock.json is below the zod 4.6.6 floor or unreadable ($zod_adv)" ;;
esac

if [ "$failures" -eq 0 ]; then
  echo "all cases passed"
  exit 0
fi
echo "$failures case(s) failed"
exit 1
