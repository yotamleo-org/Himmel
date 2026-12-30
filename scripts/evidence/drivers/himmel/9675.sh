#!/usr/bin/env bash
# evidence: app.css styles the Board Find search input and select.rm-theme with palette tokens, and visual-tokens.e2e.ts enables data-theme="light" and asserts the light background token.
# verify: fix
# mutate: scripts/config-ui/public/app.css::.fields select,.fields input[type=search]{
# not-shown: live Chromium rendering in light mode, covered by scripts/config-ui/tests/e2e/visual-tokens.e2e.ts and board.e2e.ts (https://playwright.dev)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
css=scripts/config-ui/public/app.css
e2e=scripts/config-ui/tests/e2e/visual-tokens.e2e.ts
[ -f "$css" ] && [ -f "$e2e" ] || fail "required files missing"

grep -qF '.fields select,.fields input[type=search]{background:var(--bg);color:var(--ink);' "$css" || fail "Board Find input missing token colors in app.css"
grep -qF '.rm-theme{max-width:100%;font:inherit;background:var(--bg);color:var(--ink);' "$css" || fail "select.rm-theme missing token colors in app.css"
grep -qF 'localStorage.setItem("himmel-theme", "light")' "$e2e" || fail "visual-tokens.e2e.ts does not enable light theme"
grep -qF 'rgb(243, 246, 248)' "$e2e" || fail "visual-tokens.e2e.ts does not assert light background token"

echo "1. app.css styles .fields input[type=search] and .rm-theme with --bg/--ink"
echo "2. visual-tokens.e2e.ts activates light theme and asserts rgb(243, 246, 248)"
echo "EVIDENCE-CLAIM holds"
