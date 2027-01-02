#!/usr/bin/env bash
# feature: install
# evidence: launch-guard passes a non-himmel project on the given-scopes list that carries the adopted chain, with no handover registry entry and no user-layer hooks, and refuses the same project unlisted with the spec's text.
# not-shown: a real adopt run (test-launch-guard-check.sh holds it), the picker and adopter readers, the VM run and macOS
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-scopes.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)"
unset CLAUDE_CONFIG_DIR HIMMELCTL_CACHE_DIR HIMMEL_REPO HANDOVER_DIR

p="$w/project"
wire="$PWD/scripts/lib/wire-pretooluse-hooks.sh"
mkdir -p "$w/u/.claude/himmel" "$p/.claude" "$p/scripts/hooks"
git -C "$p" init -q -b main
# shellcheck disable=SC2016  # the chain keeps $CLAUDE_PROJECT_DIR literal
bash "$wire" --print-chain '$CLAUDE_PROJECT_DIR' | jq '{hooks:{PreToolUse:[.[].stanza]}}' > "$p/.claude/settings.json"
bash "$wire" --print-trio "$PWD" --node "$(command -v node)" --bash "$(command -v bash)" \
    | jq '{hooks:{PreToolUse:[.[].stanza]}}' > "$p/.claude/settings.local.json"
{ bash "$wire" --print-hook-set | jq -r '.[].script'; bash "$wire" --print-starter-files | jq -r '.[]'; } \
    | while IFS= read -r s; do mkdir -p "$(dirname "$p/$s")"; printf '#!/usr/bin/env bash\n' > "$p/$s"; done

run() {
    HOME="$w/u" HIMMEL_REPO="$PWD" bash scripts/lib/launch-guard-check.sh "$p" 2>&1 | sed "s|$w|<scratch>|g"
    return "${PIPESTATUS[0]}"
}

bad=""
echo "1. unlisted"
said=$(run) && bad="$bad unlisted-passed"
printf '%s\n' "$said"
[ "$said" = "not a given scope: <scratch>/project (run himmelctl migrate-scopes --adopt <scratch>/project, or adopt it at project scope)" ] \
    || bad="$bad unlisted-text"

echo "2. listed"
HOME="$w/u" node scripts/himmelctl/lib/state.js add-target "$p" >/dev/null || bad="$bad add-target"
said=$(run) || bad="$bad listed-refused"
printf '%s\n' "$said"
[ "$said" = "guarded: project <scratch>/project" ] || bad="$bad listed-text"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
