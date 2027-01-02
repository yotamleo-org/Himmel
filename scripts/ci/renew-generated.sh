#!/usr/bin/env bash
# Usage: renew-generated.sh, from the top of a checkout: writes every generated page and list again and names the ones that were old.
# Exit: 0 written or already fresh, 1 a generator refused its input, 2 usage.
set -uo pipefail
[ "$#" = 0 ] && [ -z "$(git rev-parse --show-prefix)" ] || { echo "renew-generated: run it from the top of the checkout, without arguments" >&2; exit 2; }

red=0
renew() {
    local said
    said=$("$@" 2>&1) || { printf 'FAIL %s\n%s\n' "$*" "$said"; red=1; }
}
renew node scripts/lib/gen-commands-catalog.mjs write
renew node scripts/lib/gen-secrets-doc.mjs write
renew node scripts/agents-md/skills.mjs --write
renew node scripts/observability/render-ledgers.mjs --write
renew bash scripts/docs/gen-cadence-table.sh
renew bash scripts/docs/gen-tooling-catalog.sh
renew bash scripts/docs/gen-profiles-catalog.sh
renew node scripts/docs/gen-checks-pages.mjs
renew node scripts/docs/gen-config-settings-page.mjs
renew node site/src/trail/render.mjs
git status --porcelain | sed 's/^.../renewed /'
exit "$red"
