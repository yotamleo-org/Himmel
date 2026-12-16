#!/usr/bin/env bash
# evidence: himmelctl migrate-scopes --remove takes himmel's entries out of the user settings file, marks them off, keeps the operator's own, and --undo restores the file byte for byte; inside a Claude session it refuses.
# not-shown: the read-back of listed projects, worktrees and default branches, unlisted projects, graphify MCP, the himmel tree and --adopt (the test-migrate-scopes suites hold those)
# not-shown: a VM run and macOS
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-migrate.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
for v in $(compgen -e | grep -E '^(CLAUDECODE$|CLAUDE_CODE_)'); do unset "$v"; done
unset CLAUDE_CONFIG_DIR HIMMELCTL_CACHE_DIR HIMMELCTL_REPO_ROOT HIMMEL_REPO LUNA_VAULT_PATH HANDOVER_DIR

mkdir -p "$w/u/.claude" "$w/conf"
printf 'HIMMEL_REPO=%s\n' "$PWD" > "$w/conf/himmel.conf"
jq -n --arg a "$PWD" '{ theme: "dark", env: { HIMMEL_REPO: $a }, enabledPlugins: { "himmel-ops@himmel": true, "other@market": true } }' \
    > "$w/u/.claude/settings.json"
cp "$w/u/.claude/settings.json" "$w/pre.json"

run() {
    HOME="$w/u" HIMMEL_CONFIG_DIR="$w/conf" HIMMEL_PROVENANCE_DIR="$w/prov" node scripts/himmelctl/bin.js migrate-scopes "$@" 2>&1 | sed "s|$w|<scratch>|g;s|$PWD|<repo>|g"
    return "${PIPESTATUS[0]}"
}

bad=""
echo "1. --remove"
run --remove --yes || bad="$bad remove-failed"
jq -c . "$w/u/.claude/settings.json"
jq -s -e 'length == 1 and (.[0] | .theme == "dark" and .enabledPlugins == {"other@market": true} and ((.["env"] // {}) | has("HIMMEL_REPO") | not))' \
    "$w/u/.claude/settings.json" >/dev/null 2>&1 || bad="$bad user-entries-left"
jq -s -e 'length == 1 and (.[0].targets.user.items["station-env-keys"] | .enabled == false and (.overrides.migratedOff | type) == "string")' \
    "$w/u/.claude/himmel/state.json" >/dev/null 2>&1 || bad="$bad not-marked-off"

echo "2. --undo"
run --undo || bad="$bad undo-failed"
cmp -s "$w/pre.json" "$w/u/.claude/settings.json" || bad="$bad undo-not-byte-identical"

echo "3. --remove inside a Claude session"
said=$(CLAUDECODE=1 run --remove --yes) && bad="$bad ran-in-claude-session"
printf '%s\n' "$said"
case "$said" in *operator-only*) ;; *) bad="$bad no-operator-refusal" ;; esac
cmp -s "$w/pre.json" "$w/u/.claude/settings.json" || bad="$bad claude-session-wrote"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
