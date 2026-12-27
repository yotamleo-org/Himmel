#!/usr/bin/env bash
# Promise: uninstall keeps edited station facts without blocking other cleanup.
# Layer: real uninstaller, recorded working principles and a disposable home.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd) || exit 1
CLI="$here/uninstall.sh"
scratch=$(cd -P -- "${TMPDIR:-.}" && pwd) || exit 1
TMP=$(mktemp -d "$scratch/station-uninstall.XXXXXX") || exit 1
# shellcheck source=tests/testlib-uninstall.sh
. "$here/tests/testlib-uninstall.sh" || exit 1
# shellcheck source=lib/user-claude-md.sh
. "$here/lib/user-claude-md.sh" || exit 1
fixture_home="$TMP/suitehome"
export HOME="$fixture_home"
unset CLAUDE_CONFIG_DIR HIMMEL_PROVENANCE_IID
link_hermetic_tool python3 "$HBIN" || exit 1
link_hermetic_tool dd "$HBIN" || exit 1
hash_tool=sha256sum
command -v sha256sum >/dev/null || hash_tool=shasum
link_hermetic_tool "$hash_tool" "$HBIN" || exit 1

claude="$fixture_home/.claude/CLAUDE.md"
codex="$fixture_home/.codex/AGENTS.md"
gemini="$fixture_home/.gemini/GEMINI.md"
body=$'scratch: Example folder\n'
digest=$(prov_sha_text "$body") || exit 1
printf 'keep me\n<!-- BEGIN HIMMEL:station-facts %s 1 0 -->\n%s<!-- END HIMMEL:station-facts -->\n' "$digest" "$body" > "$TMP/intact"
printf 'keep me' > "$TMP/expected"
seed_facts() {
    mk_state "$fixture_home"
    mkdir -p "$fixture_home/.codex" "$fixture_home/.gemini" || exit 1
    for file in "$claude" "$codex" "$gemini"; do
        cp "$TMP/intact" "$file" || exit 1
    done
}
uninstall_fixture() {
    HOME="$fixture_home" PATH="$HBIN" HIMMEL_UNINSTALL_REAL_HOME=1 TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" \
        bash "$CLI" --yes --skip-tasks --skip-plugins --skip-hooks "$@" </dev/null
}

seed_facts
uninstall_fixture --dry-run > "$TMP/preview" || exit 1
grep -q 'would remove station facts' "$TMP/preview" || exit 1
cmp "$TMP/intact" "$codex" || exit 1
sed 's/scratch:/edited:/' "$TMP/intact" > "$codex" || exit 1
uninstall_fixture --dry-run > "$TMP/damaged" 2>&1
grep -q 'checksum' "$TMP/damaged" || exit 1
if grep -Fq "would remove station facts from $codex" "$TMP/damaged"; then exit 1; fi
cp "$TMP/intact" "$codex" || exit 1
uninstall_fixture > "$TMP/removed" 2>&1 || { tail "$TMP/removed"; exit 1; }
for file in "$claude" "$codex" "$gemini"; do
    cmp "$TMP/expected" "$file" || exit 1
done
echo "PASS uninstall preserves all three files outside the block"

seed_facts
sed 's/scratch:/edited:/' "$TMP/intact" > "$claude" || exit 1
cp "$claude" "$TMP/edited" || exit 1
prov_begin --writer adopt.sh -- seed-block >/dev/null || exit 1
wire_user_claude_md "$here/../docs/setup/user-scope-claude-md-template.md" "$claude" || exit 1
prov_end ok >/dev/null || exit 1
ledger=$(prov_ledger_path) || exit 1
jq -es 'any(.[]; .kind == "block" and .op == "insert")' "$ledger" >/dev/null || exit 1
uninstall_fixture > "$TMP/kept" 2>&1 || { grep -E 'station facts|checksum|Halted' "$TMP/kept"; exit 1; }
cmp "$TMP/edited" "$claude" || exit 1
grep -Fq "kept station facts in $claude" "$TMP/kept" || exit 1
grep -q 'checksum' "$TMP/kept" || exit 1
grep -Fq 'by hand from <!-- BEGIN HIMMEL:station-facts' "$TMP/kept" || exit 1
grep -Fq 'through <!-- END HIMMEL:station-facts -->' "$TMP/kept" || exit 1
cmp "$TMP/expected" "$codex" || exit 1
cmp "$TMP/expected" "$gemini" || exit 1
echo "PASS uninstall keeps edited facts, strips recorded working principles and cleans later files"
