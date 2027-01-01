#!/usr/bin/env bash
# test-site-sidebar-slugs.sh: every docs-site sidebar slug resolves to a built page.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CFG="${SITE_CONFIG:-$ROOT/site/astro.config.mjs}"
ALLOW="${SITE_ALLOWLIST:-$ROOT/site/allowlist.txt}"
DOCS="${SITE_DOCS:-$ROOT/docs}"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

slug_of() {
    case "$1" in
        README.md) echo docs-map ;;
        *) local s="${1%.md}"; s="${s%/README}"; [ "$s" = README ] && s=""; echo "${s:-index}" ;;
    esac
}

check() {
    local cfg="$1" allow="$2" rel built slug pages links
    pages=$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^#/d' -e '/^$/d' "$allow") || return 2
    links=$(grep -oE "slug: ['\"][^'\"]+['\"]" "$cfg") || { [ "$?" -eq 1 ] || return 2; }
    links=$(sed -e 's/^slug: .//' -e 's/.$//' <<< "$links") || return 2
    built=$'\nindex'
    while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        if [ "${3:-}" = --list-new-files ]; then
            git cat-file -e "$rev:docs/$rel" 2>/dev/null || continue
        else
            [ -f "$DOCS/$rel" ] || continue
        fi
        built="$built"$'\n'"$(slug_of "$rel")"
    done <<< "$pages"
    while IFS= read -r slug; do
        [ -n "$slug" ] || continue
        if [[ "$built"$'\n' != *$'\n'"$slug"$'\n'* ]]; then
            echo "sidebar-slug-not-built:$slug"
        fi
    done <<< "$links"
}

if [ "${1:-}" = --list-new-files ]; then
    [ "$#" -eq 2 ] || [ "$#" -eq 3 ] || exit 2
    rev="${3:-}"
    missing=$(check "$2/site/astro.config.mjs" "$2/site/allowlist.txt" "$1") || exit 2
    while IFS= read -r page; do
        case "$page" in
            docs/*.md)
                slug=$(slug_of "${page#docs/}") || exit 2
                if [[ $'\n'"$missing"$'\n' == *$'\n'"sidebar-slug-not-built:$slug"$'\n'* ]]; then
                    printf '%s\n' "$page"
                fi ;;
        esac
    done
    exit 0
fi

[ -f "$CFG" ] && [ -f "$ALLOW" ] || { bad "config or allowlist missing"; exit 1; }
n=$(grep -cE "slug: ['\"][^'\"]+['\"]" "$CFG")
if [ "$n" -gt 0 ]; then ok "found $n sidebar slugs"; else bad "no sidebar slugs found in $CFG"; fi

got=$(check "$CFG" "$ALLOW") || exit 1
if [ -z "$got" ]; then ok "every sidebar slug resolves to a built page"; else bad "unbuilt sidebar slugs: ${got//$'\n'/ }"; fi

# shellcheck source=../lib/prim.sh
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/prim.sh" || exit 1
tmp="$(tmpdir)" || exit 1
trap 'rm -rf "$tmp"' EXIT

sed -e "s/slug: ['\"]credits['\"]/slug: 'no-such-page'/" "$CFG" > "$tmp/fake.mjs"
if grep -qx 'sidebar-slug-not-built:no-such-page' <<< "$(check "$tmp/fake.mjs" "$ALLOW")"; then ok "control: fake slug detected"; else bad "control: fake slug NOT detected"; fi

sed -e "s/slug: ['\"]credits['\"]/slug: \"no-such-page\"/" "$CFG" > "$tmp/fake2.mjs"
if grep -qx 'sidebar-slug-not-built:no-such-page' <<< "$(check "$tmp/fake2.mjs" "$ALLOW")"; then ok "control: double-quoted fake slug detected"; else bad "control: double-quoted fake slug NOT detected"; fi

grep -vxF 'credits.md' "$ALLOW" > "$tmp/allow.txt"
if grep -qx 'sidebar-slug-not-built:credits' <<< "$(check "$CFG" "$tmp/allow.txt")"; then ok "control: dropped allowlist entry detected"; else bad "control: dropped allowlist entry NOT detected"; fi

mkdir -p "$tmp/site" || exit 1
: > "$tmp/site/allowlist.txt" || exit 1
rc=0
bash "$ROOT/scripts/ci/test-site-sidebar-slugs.sh" --list-new-files "$tmp" </dev/null >/dev/null 2>&1 || rc=$?
printf '%s\n' 'export default []' > "$tmp/site/astro.config.mjs" || exit 1
if [ "$rc" -eq 2 ] && got=$(check "$tmp/site/astro.config.mjs" "$tmp/site/allowlist.txt") && [ -z "$got" ]; then
    ok "an empty sidebar has no missing slugs and an unreadable config returns 2"
else
    bad "expected no missing slugs for an empty sidebar and status 2 for an unreadable config"
fi

[ "$fails" -eq 0 ] || exit 1
echo "all cases passed"
