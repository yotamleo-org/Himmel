#!/usr/bin/env bash
# selector: tree-scan
# Test for scripts/ci/check-manifest-coverage.sh.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
LINT="$HERE/check-manifest-coverage.sh"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
FIX="$HERE/test-check-manifest-coverage-fixtures"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/h7173.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

expect() {
  bash "$LINT" "$3" >"$tmp/out" 2>&1; rc=$?
  if [ "$rc" -eq "$2" ]; then pass "$1 -> exit $2"; else fail "$1 -> expected $2 got $rc"; sed -n '1,6p' "$tmp/out"; fi
}
says() {
  if grep -qF -- "$2" "$tmp/out"; then pass "$1"; else fail "$1 (missing: $2)"; fi
}

subst() { sed "$1" "$2" > "$2.new" && mv "$2.new" "$2"; }

live() {
  local d="$tmp/$1" f
  LIVE=$d
  mkdir -p "$d" || return 1
  while IFS= read -r f; do
    mkdir -p "$d/$(dirname "$f")" && cp "$REPO_ROOT/$f" "$d/$f" || return 1
  done < <(cd "$REPO_ROOT" && git ls-files | grep -E '(^|/)(package\.json|requirements[^/]*\.txt|Dockerfile|bun\.lockb?|package-lock\.json|bunfig\.toml|\.npmrc|uv\.toml|dependabot\.yml|go\.mod|pin-holds\.json)$')
  [ -f "$d/.github/dependabot.yml" ] || return 1
}

echo "== pre-fix dependabot.yml (verbatim fixture) =="
live prefix || { echo "live copy failed"; exit 1; }
pf=$LIVE
cp "$FIX/dependabot.pre-7173.yml" "$pf/.github/dependabot.yml"
expect "pre-fix config is refused" 1 "$pf"
says "himmel-bus is named" "marketplace/plugins/himmel-bus/package.json: no npm entry"
says "agui-web is named" "scripts/config-ui/agui-web/package.json: no bun entry"
says "e2e is named" "scripts/config-ui/tests/e2e/package.json: no bun entry"
says "site is named" "site/package.json: no npm entry"
says "obsidian-triage pip requirements are named" "requirements-whisper.txt: no pip entry"
if grep -q 'claude-hud' "$tmp/out"; then fail "vendored claude-hud must stay exempt"; else pass "vendored claude-hud stays exempt"; fi

echo "== scan failure =="
expect "an unreadable root is a scan failure, not a clean scan" 2 "$tmp/no-such-root"

echo "== live tree =="
live ok || { echo "live copy failed"; exit 1; }
lv=$LIVE
expect "live tree is covered and buffered" 0 "$lv"
says "summary line is printed" "0 violation(s)"

echo "== pinned statechart vendor =="
expect "pinned statechart manifest is owned by re-vendor" 0 "$lv"
live adjacentvendor || { echo "live copy failed"; exit 1; }
m=$LIVE
mkdir -p "$m/marketplace/plugins/pstack/skills/statechart/scripts-local"
printf '{}\n' > "$m/marketplace/plugins/pstack/skills/statechart/scripts-local/package.json"
expect "an adjacent own-package still requires coverage" 1 "$m"
says "the adjacent package is named" "marketplace/plugins/pstack/skills/statechart/scripts-local/package.json: no npm entry"

echo "== mutations =="
live nobun || { echo "live copy failed"; exit 1; }
m=$LIVE
subst '/minimumReleaseAge/d' "$m/scripts/luna-vitals/bunfig.toml"
expect "bunfig without minimumReleaseAge is refused" 1 "$m"
says "the bunfig is named" "scripts/luna-vitals/bunfig.toml: no [install] minimumReleaseAge"

live shortbun || { echo "live copy failed"; exit 1; }
m=$LIVE
subst 's/259200/86400/' "$m/marketplace/plugins/telegram-himmel/bunfig.toml"
expect "a 1-day minimumReleaseAge is refused" 1 "$m"
says "the short bun buffer is named" "minimumReleaseAge 86400 is below 259200"

live nonpmrc || { echo "live copy failed"; exit 1; }
m=$LIVE
rm "$m/scripts/jira/.npmrc"
expect "a package-lock.json without .npmrc is refused" 1 "$m"
says "the .npmrc is named" "scripts/jira/.npmrc: no min-release-age"

live shortnpm || { echo "live copy failed"; exit 1; }
m=$LIVE
subst 's/min-release-age=3/min-release-age=1/' "$m/site/.npmrc"
expect "a 1-day min-release-age is refused" 1 "$m"
says "the short npm buffer is named" "site/.npmrc: min-release-age 1 is below 3 days"

live nouv || { echo "live copy failed"; exit 1; }
m=$LIVE
rm "$m/.github/ci-image/uv.toml"
expect "pip requirements without uv.toml are refused" 1 "$m"
says "the uv.toml is named" ".github/ci-image/uv.toml: no exclude-newer"

live dropdir || { echo "live copy failed"; exit 1; }
m=$LIVE
subst '/"\/site"/d' "$m/.github/dependabot.yml"
expect "a dropped npm directory is refused" 1 "$m"
says "the dropped directory is named" "site/package.json: no npm entry for /site"

live newmanifest || { echo "live copy failed"; exit 1; }
m=$LIVE
mkdir -p "$m/tools/newpkg" && printf '{}\n' > "$m/tools/newpkg/package.json"
expect "a new unlisted manifest is refused" 1 "$m"
says "the new manifest is named" "tools/newpkg/package.json: no npm entry for /tools/newpkg"

live bunasnpm || { echo "live copy failed"; exit 1; }
m=$LIVE
subst 's|^      - "/site"$|&\
      - "/scripts/luna-vitals"|' "$m/.github/dependabot.yml"
expect "a folder with a bun.lock under npm is refused" 1 "$m"
says "the bun folder is named" "/scripts/luna-vitals has a bun.lock and stands under npm"

live nobunentry || { echo "live copy failed"; exit 1; }
m=$LIVE
subst '/"\/scripts\/luna-vitals"/d' "$m/.github/dependabot.yml"
expect "a dropped bun directory is refused" 1 "$m"
says "the dropped bun directory is named" "scripts/luna-vitals/package.json: no bun entry for /scripts/luna-vitals"

live nogo || { echo "live copy failed"; exit 1; }
m=$LIVE
subst '/^      - "\/core"$/d' "$m/.github/dependabot.yml"
expect "a dropped Go module is refused" 1 "$m"
says "the dropped Go module is named" "core/go.mod: no gomod entry for /core"

echo "== left out =="
live holdgone || { echo "live copy failed"; exit 1; }
m=$LIVE
subst '/"key": "tokenizers"/d' "$m/scripts/upstreams/pin-holds.json"
subst 's/"key": "pyee", \(.*\)},$/"key": "pyee", \1}/' "$m/scripts/upstreams/pin-holds.json"
expect "an exclusion whose hold has ended is refused" 1 "$m"
says "the ended hold is named" "is left out for the hold 'tokenizers'"

live noreason || { echo "live copy failed"; exit 1; }
m=$LIVE
subst 's/ # hold: tokenizers$//' "$m/.github/dependabot.yml"
expect "an exclusion without a hold or a reason is refused" 1 "$m"
says "the exclusion is named" '"tokenizers" is left out without'

echo "== labels =="
live nolabels || { echo "live copy failed"; exit 1; }
m=$LIVE
subst '/^    labels: \[\]$/d' "$m/.github/dependabot.yml"
expect "an updates entry without labels: [] is refused" 1 "$m"
says "the first entry without labels is named" "updates entry 1 (npm) must set labels: []"

live labelslist || { echo "live copy failed"; exit 1; }
m=$LIVE
subst '1,/^    labels: \[\]$/s/^    labels: \[\]$/    labels: ["python"]/' "$m/.github/dependabot.yml"
expect "a non-empty labels list is refused" 1 "$m"
says "the non-empty list is named" "updates entry 1 (npm) must set labels: []"

live labelscomment || { echo "live copy failed"; exit 1; }
m=$LIVE
subst 's/^    labels: \[\]$/    labels: [] # no default labels/' "$m/.github/dependabot.yml"
expect "a trailing comment after labels: [] is accepted" 0 "$m"

echo "== no dependabot.yml =="
mkdir -p "$tmp/empty"
expect "a root without dependabot.yml is a scan failure" 2 "$tmp/empty"

if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$failures FAILED"
exit 1
