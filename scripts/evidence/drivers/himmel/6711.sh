#!/usr/bin/env bash
# evidence: The wizard's luna profile help no longer says secrets are a luna-only question, the guide shows the same text, and the site-guide check rejects a stale-word match inside a longer word.
# not-shown: A live wizard run answering the profile menu, and the guide rendered in a browser.
# mutate: scripts/himmelctl/bin.js::luna: 'starter + the second-brain surface, nothing else (vault/qmd/cadences/PHI/bridge questions); every profile is asked about secrets',
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v node >/dev/null 2>&1 || fail "node is missing"

cli_dir=scripts/himmelctl
bin="$cli_dir/bin.js"
guide_dir=docs/guide
guide="$guide_dir/installer-journey.html"
[ -f "$bin" ] && [ -f "$guide" ] || fail "bin.js or the guide is missing"

help="$(node -e '
const t = require("fs").readFileSync(process.argv[1], "utf8");
const i = t.indexOf("const PROFILE_HELP");
const m = /\n  luna: \x27([^\x27]*)\x27/.exec(t.slice(i));
if (i < 0 || !m) process.exit(1);
process.stdout.write(m[1]);
' "$bin")" || fail "no luna entry in PROFILE_HELP"
echo "wizard luna help: $help"

case "$help" in
    *"PHI/secrets/bridge"*) fail "the luna help still lists secrets among the luna-only questions" ;;
esac
case "$help" in
    *"every profile is asked about secrets"*) ;;
    *) fail "the luna help does not say every profile is asked about secrets" ;;
esac
grep -F -q -- "$help" "$guide" || fail "the guide does not carry the wizard's luna help text"

out="$(bash scripts/docs/test-site-guides.sh 2>&1)"
rc=$?
echo "   site-guides exit code: $rc, last line: $(printf '%s\n' "$out" | tail -n 1)"
[ "$rc" -eq 0 ] || fail "the site-guide check does not pass"
case "$out" in
    *"control: a longer word that merely contains a stale term is not reported"*) ;;
    *) fail "the site-guide check has no word-boundary control row" ;;
esac

echo "EVIDENCE-CLAIM holds"
