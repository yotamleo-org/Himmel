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
    local cfg="$1" allow="$2" rel built slug
    built=$'\nindex'
    while IFS= read -r rel; do
        [ -f "$DOCS/$rel" ] || continue
        built="$built"$'\n'"$(slug_of "$rel")"
    done < <(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$allow" | grep -vE '^(#|$)') # pipefail-ok: small input
    while IFS= read -r slug; do
        grep -qxF -- "$slug" <<< "$built" || echo "sidebar-slug-not-built:$slug"
    done < <(grep -oE "slug: ['\"][^'\"]+['\"]" "$cfg" | sed -e 's/^slug: .//' -e 's/.$//') # pipefail-ok: small input
}

[ -f "$CFG" ] && [ -f "$ALLOW" ] || { bad "config or allowlist missing"; exit 1; }
n=$(grep -cE "slug: ['\"][^'\"]+['\"]" "$CFG")
if [ "$n" -gt 0 ]; then ok "found $n sidebar slugs"; else bad "no sidebar slugs found in $CFG"; fi

got=$(check "$CFG" "$ALLOW")
if [ -z "$got" ]; then ok "every sidebar slug resolves to a built page"; else bad "unbuilt sidebar slugs: ${got//$'\n'/ }"; fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/sidebar-slugs.XXXXXX") || exit 1; trap 'rm -rf "$tmp"' EXIT

sed -e "s/slug: ['\"]credits['\"]/slug: 'no-such-page'/" "$CFG" > "$tmp/fake.mjs"
if grep -qx 'sidebar-slug-not-built:no-such-page' <<< "$(check "$tmp/fake.mjs" "$ALLOW")"; then ok "control: fake slug detected"; else bad "control: fake slug NOT detected"; fi

sed -e "s/slug: ['\"]credits['\"]/slug: \"no-such-page\"/" "$CFG" > "$tmp/fake2.mjs"
if grep -qx 'sidebar-slug-not-built:no-such-page' <<< "$(check "$tmp/fake2.mjs" "$ALLOW")"; then ok "control: double-quoted fake slug detected"; else bad "control: double-quoted fake slug NOT detected"; fi

grep -vxF 'credits.md' "$ALLOW" > "$tmp/allow.txt"
if grep -qx 'sidebar-slug-not-built:credits' <<< "$(check "$CFG" "$tmp/allow.txt")"; then ok "control: dropped allowlist entry detected"; else bad "control: dropped allowlist entry NOT detected"; fi

[ "$fails" -eq 0 ] || exit 1
echo "all cases passed"
