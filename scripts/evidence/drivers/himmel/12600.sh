#!/usr/bin/env bash
# evidence: uninstall removes an install-created trust entry only when known empty defaults remain, keeping unknown keys and earlier entries
# verify: fix
# mutate: scripts/lib/provenance-read.sh::| if ($pc and ($p|length) > 1 and ((getpath($p[:-1]) // null) | type == "object" and (. == {} or ($trust and (to_entries | all(.[]; . as $e | ($claude_trust_defaults | has($e.key)) and $claude_trust_defaults[$e.key] == $e.value)))))) then delpaths([$p[:-1]]) else . end
set -u
# not-shown: a real Claude Code session filling the entry with its defaults (https://docs.anthropic.com/en/docs/claude-code/overview); the defaults are written by hand

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v jq >/dev/null 2>&1 || fail "jq not installed"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
repo="$(pwd)"
w="$(mktemp -d "${TMPDIR:?}/ev-12600.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/h" HIMMEL_POLICY_FOLLOWS_HOME=1
export HIMMEL_PROVENANCE_DIR="$w/h/prov"
mkdir -p "$HOME" || fail "sandbox home"
cfg="$HOME/.claude.json"
key="$(printf '%sAccepted' hasTrustDialog)"
defaults='{"allowedTools":[],"mcpContextUris":[],"mcpServers":{},"projectOnboardingSeenCount":0}'

# shellcheck source=/dev/null
. "$repo/scripts/lib/provenance.sh" || fail "provenance.sh not found"
# shellcheck source=/dev/null
. "$repo/scripts/lib/provenance-read.sh" || fail "provenance-read.sh not found"

remove_trust() {
    prov_read_load || fail "ledger did not load"
    local u
    u="$(prov_read_units --path "$cfg" --row workspace-trust --kind json-key | head -n1)"
    [ -n "$u" ] || fail "no workspace-trust unit in the ledger"
    prov_read_apply "$u" remove || fail "apply remove failed"
}

record() {
    ( prov_begin --writer himmelctl-bin.js -- seed >/dev/null
      prov_record create json-key "$cfg" --unit "/projects/~1proj/$key" --scope user --class code \
        --writer himmelctl-bin.js --row workspace-trust --pre-absent --post-json true \
        --field preexisted=false --field "parent_created=$1" >/dev/null
      prov_end ok >/dev/null )
}

jq -n --argjson d "$defaults" '{projects: {"/other": {x: 1}, "/proj": ({hasTrustDialogAccepted: true} + $d)}}' > "$cfg"
record true
remove_trust
[ "$(jq -c '.projects | has("/proj")' "$cfg")" = "false" ] || fail "the project entry install created is still in .claude.json: $(jq -c '.projects."/proj"' "$cfg")"
[ "$(jq -c '.projects."/other"' "$cfg")" = '{"x":1}' ] || fail "another project's entry changed"
echo "install-created entry: removed with its empty defaults"

rm -rf "$HIMMEL_PROVENANCE_DIR"
jq -n --argjson d "$defaults" '{projects: {"/proj": ({hasTrustDialogAccepted: true} + $d)}}' > "$cfg"
record false
remove_trust
[ "$(jq -c '.projects."/proj" | has("allowedTools")' "$cfg")" = "true" ] || fail "an entry that pre-existed install was removed"
[ "$(jq -c '.projects."/proj" | has("hasTrustDialogAccepted")' "$cfg")" = "false" ] || fail "the trust key was left"
echo "pre-existing entry: kept, minus the trust key"
rm -rf "$HIMMEL_PROVENANCE_DIR"
mine='{"mineF":false,"mine0":0,"mineS":"","mineA":[],"mineO":{}}'
jq -n --argjson d "$defaults" --argjson m "$mine" '{projects: {"/proj": ({hasTrustDialogAccepted: true} + $d + $m)}}' > "$cfg"
record true
remove_trust
[ "$(jq -S -c '.projects."/proj"' "$cfg")" = "$(jq -n -S -c --argjson d "$defaults" --argjson m "$mine" '$d + $m')" ] \
    || fail "unknown keys at empty values did not survive: $(jq -c '.projects' "$cfg")"
echo "unknown keys at empty values: kept, minus the trust key"

rm -rf "$HIMMEL_PROVENANCE_DIR"
jq -n '{projects: {"/proj": {mine: true, allowedTools: []}}}' > "$cfg"
( prov_begin --writer himmelctl-bin.js -- seed >/dev/null
  prov_record create json-key "$cfg" --unit '/projects/~1proj/mine' --scope user --class code \
    --writer himmelctl-bin.js --row other-row --pre-absent --post-json true --field parent_created=true >/dev/null
  prov_end ok >/dev/null )
prov_read_load || fail "ledger did not load"
u="$(prov_read_units --path "$cfg" --row other-row --kind json-key | head -n1)"
[ -n "$u" ] || fail "no other-row unit in the ledger"
prov_read_apply "$u" remove || fail "apply remove failed"
[ "$(jq -c '.projects."/proj"' "$cfg")" = '{"allowedTools":[]}' ] || fail "a non-trust removal swept the parent"
echo "non-trust removal: parent kept"
echo "EVIDENCE-CLAIM holds"
exit 0
