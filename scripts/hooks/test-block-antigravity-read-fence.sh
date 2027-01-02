#!/usr/bin/env bash
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HOOKS/../.." && pwd)"
FENCE="$REPO/scripts/hooks/block-antigravity-read-fence.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=../lib/override-env.sh
# shellcheck disable=SC1091
. "$HOOKS/../lib/override-env.sh"
scrub_override_env

BASH32_BIN=""
for c in "${BASH32:-}" /bin/bash "$HOME/.local/opt/bash-3.2.57/bash"; do
    [ -n "$c" ] && [ -x "$c" ] || continue
    case "$("$c" --version 2>/dev/null)" in *"version 3.2."*) ;; *) continue ;; esac
    BASH32_BIN="$c"
    break
done

FIXTURE_PARENT="/var/tmp"
if [ ! -d "$FIXTURE_PARENT" ] || [ ! -w "$FIXTURE_PARENT" ]; then
    FIXTURE_PARENT="$REPO"
fi
TMP="$(mktemp -d "$FIXTURE_PARENT/block-agy-read-fence.XXXXXX")" || exit 1
TMP="$(cd "$TMP" && pwd -P)" || exit 1
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
export T3CODE_HOME="$TMP/t3home"
export TMPDIR="$T3CODE_HOME/userdata/antigravity-tmp/run1"
export CLAUDE_GLM_CONFIG_DIR="$TMP/glm-cfg"
export LUNA_VAULT="$TMP/luna"
export LUNA_VAULT_PATH="$TMP/luna"
export HANDOVER_DIR="$TMP/handovers"
export GRAPHIFY_HIMMEL_ROOT="$TMP/himmel-code"

ARTIFACT_DIR="$T3CODE_HOME/userdata/providers/antigravity/hash1/antigravity-acp/brain/conv-1"
OTHER_ART="$T3CODE_HOME/userdata/providers/antigravity/hash1/antigravity-acp/brain/conv-other"
SALUS_DIR="$TMP/salus-vault"

mkdir -p "$HOME/.gemini/config" \
    "$HOME/.t3/userdata/providers/antigravity/hash0/config" \
    "$T3CODE_HOME/userdata/providers/antigravity/hash1/config" \
    "$ARTIFACT_DIR/scratch" "$OTHER_ART" \
    "$TMPDIR" "$CLAUDE_GLM_CONFIG_DIR" \
    "$LUNA_VAULT/Clippings" "$HANDOVER_DIR" "$GRAPHIFY_HIMMEL_ROOT" "$SALUS_DIR"

touch "$SALUS_DIR/.salus"
printf 'token\n' > "$T3CODE_HOME/userdata/providers/antigravity/hash1/antigravity-oauth-token"
printf '{}\n' > "$T3CODE_HOME/userdata/providers/antigravity/hash1/config/hooks.json"
printf '{}\n' > "$HOME/.t3/userdata/providers/antigravity/hash0/config/hooks.json"
printf '{}\n' > "$HOME/.gemini/config/hooks.json"
printf '{}\n' > "$HOME/.gemini/settings.json"
printf 'art\n' > "$ARTIFACT_DIR/plan.md"
printf 'scratch\n' > "$ARTIFACT_DIR/scratch/note.txt"
printf 'other\n' > "$OTHER_ART/secret.md"
printf 'tmp\n' > "$TMPDIR/out.log"
printf 'code\n' > "$GRAPHIFY_HIMMEL_ROOT/README.md"
printf 'ho\n' > "$HANDOVER_DIR/note.md"
printf 'luna\n' > "$LUNA_VAULT/journal.md"
printf 'clip\n' > "$LUNA_VAULT/Clippings/clip.md"
printf 'phi\n' > "$SALUS_DIR/patient.md"

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }

run_fence() {
    local json="$1"
    shift
    [ -f "$FENCE" ] || { printf 'missing fence\n' >&2; return 127; }
    printf '%s' "$json" | env HIMMEL_ANTIGRAVITY_ARTIFACT_DIR="$ARTIFACT_DIR" "$@" "${FENCE_BASH:-bash}" "$FENCE" 2>&1
}

assert_allow() {
    local label="$1" json="$2"
    shift 2
    local out rc
    out="$(run_fence "$json" "$@")"; rc=$?
    if [ "$rc" -eq 0 ]; then ok "$label"; else bad "$label (expected rc=0; got rc=$rc out=$out)"; fi
}

assert_deny() {
    local label="$1" needle="$2" json="$3"
    shift 3
    local out rc
    out="$(run_fence "$json" "$@")"; rc=$?
    if [ "$rc" -eq 2 ]; then
        if [ -z "$needle" ] || grep -qiF -- "$needle" <<<"$out"; then
            ok "$label"
        else
            bad "$label (missing '$needle' in: $out)"
        fi
    else
        bad "$label (expected rc=2; got rc=$rc out=$out)"
    fi
}

mk_read() { jq -cn --arg p "$1" --arg c "${2:-$GRAPHIFY_HIMMEL_ROOT}" '{hook_event_name:"PreToolUse",tool_name:"Read",tool_input:{file_path:$p},cwd:$c}'; }
mk_bash() { jq -cn --arg cmd "$1" --arg c "${2:-$GRAPHIFY_HIMMEL_ROOT}" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$cmd},cwd:$c}'; }
mk_res()  { jq -cn --arg t "$1" --arg u "$2" --arg c "${3:-$GRAPHIFY_HIMMEL_ROOT}" '{hook_event_name:"PreToolUse",tool_name:$t,tool_input:{Uri:$u},cwd:$c}'; }

echo "== 1. Provider home and ~/.gemini/config hard denies =="
assert_deny "read_file denies antigravity-oauth-token" "oauth-token" \
    "$(mk_read "$T3CODE_HOME/userdata/providers/antigravity/hash1/antigravity-oauth-token")"
assert_deny "read_file denies T3 provider config/hooks.json" "provider home" \
    "$(mk_read "$T3CODE_HOME/userdata/providers/antigravity/hash1/config/hooks.json")"
assert_deny "read_file denies HOME ~/.t3 provider config/hooks.json" "provider home" \
    "$(mk_read "$HOME/.t3/userdata/providers/antigravity/hash0/config/hooks.json")"
assert_deny "read_file denies another conversation artifact dir" "provider home" \
    "$(mk_read "$OTHER_ART/secret.md")"
assert_deny "read_file denies ~/.gemini/config/hooks.json" ".gemini/config" \
    "$(mk_read "$HOME/.gemini/config/hooks.json")"
assert_deny "read_file denies ~/.gemini/settings.json" ".gemini" \
    "$(mk_read "$HOME/.gemini/settings.json")"
TILDE="~"
assert_deny "read_file denies tilde ~/.gemini/config/hooks.json" ".gemini/config" \
    "$(mk_read "${TILDE}/.gemini/config/hooks.json")"
assert_deny "read_file denies spoofed artifactDirectoryPath at provider root" "provider home" \
    "$(mk_read "$T3CODE_HOME/userdata/providers/antigravity/hash1/config/hooks.json")" \
    HIMMEL_ANTIGRAVITY_ARTIFACT_DIR="$T3CODE_HOME/userdata/providers/antigravity/hash1"

echo "== 2. run_command and MCP resource read denies =="
assert_deny "run_command denies reading antigravity-oauth-token" "oauth-token" \
    "$(mk_bash "cat $T3CODE_HOME/userdata/providers/antigravity/hash1/antigravity-oauth-token")"
assert_deny "run_command denies reading ~/.gemini/config/hooks.json" ".gemini" \
    "$(mk_bash "cat ~/.gemini/config/hooks.json")"
assert_deny "run_command denies ~/.gemini/./config/hooks.json" ".gemini" \
    "$(mk_bash "cat ~/.gemini/./config/hooks.json")"
assert_deny "run_command denies ~/.gemini/x/../config/hooks.json" ".gemini" \
    "$(mk_bash "cat ~/.gemini/x/../config/hooks.json")"
assert_deny "run_command denies \$HOME/.gemini//config/hooks.json" ".gemini" \
    "$(mk_bash "cat \$HOME/.gemini//config/hooks.json")"
assert_deny "run_command denies cd ~/.gemini && cat config/hooks.json" ".gemini" \
    "$(mk_bash "cd ~/.gemini && cat config/hooks.json")"
assert_deny "run_command denies .gemini/config/.. pre-normalization collapse" ".gemini" \
    "$(mk_bash "p=\$HOME/.gemini/config/..; cat \"\$p/config/hooks.json\"")"
assert_deny "run_command denies reading T3 provider home outside artifact dir" "provider home" \
    "$(mk_bash "ls $T3CODE_HOME/userdata/providers/antigravity/hash1/config")"
assert_deny "run_command denies userdata/./providers/antigravity traversal" "provider home" \
    "$(mk_bash "cat $T3CODE_HOME/userdata/./providers/antigravity/hash1/config/hooks.json")"
assert_deny "run_command denies userdata/x/../providers/antigravity traversal" "provider home" \
    "$(mk_bash "cat $T3CODE_HOME/userdata/x/../providers/antigravity/hash1/config/hooks.json")"
assert_deny "run_command denies artifact dir ../ escape to provider config" "provider home" \
    "$(mk_bash "cat $ARTIFACT_DIR/../../../config/hooks.json")"
assert_deny "run_command denies sibling artifact dir prefix collision" "provider home" \
    "$(mk_bash "cat ${ARTIFACT_DIR}0/secret.md")"
assert_deny "run_command from forbidden ~/.gemini/config cwd denied" ".gemini" \
    "$(mk_bash "cat hooks.json" "$HOME/.gemini/config")"
assert_deny "read_resource denies file:// to antigravity-oauth-token" "oauth-token" \
    "$(mk_res read_resource "file://$T3CODE_HOME/userdata/providers/antigravity/hash1/antigravity-oauth-token")"
assert_deny "read_resource denies file:// to ~/.gemini/config/hooks.json" ".gemini" \
    "$(mk_res read_resource "file://$HOME/.gemini/config/hooks.json")"
assert_deny "list_resources denies payload naming ~/.gemini/config" ".gemini" \
    "$(mk_res list_resources "$HOME/.gemini/config")"

echo "== 3. Allowed corpora and explicit allow set =="
assert_allow "allows himmel-code" "$(mk_read "$GRAPHIFY_HIMMEL_ROOT/README.md")"
assert_allow "allows handover-state" "$(mk_read "$HANDOVER_DIR/note.md")"
assert_allow "allows luna-personal" "$(mk_read "$LUNA_VAULT/journal.md")"
assert_allow "allows luna-clippings" "$(mk_read "$LUNA_VAULT/Clippings/clip.md")"
assert_allow "allows salus (Decision 1259)" "$(mk_read "$SALUS_DIR/patient.md")"
assert_allow "allows /tmp" "$(mk_read "/tmp/himmel-read-fence-ok.txt")"
assert_allow "allows TMPDIR under antigravity-tmp" "$(mk_read "$TMPDIR/out.log")"
assert_allow "allows session artifactDirectoryPath" "$(mk_read "$ARTIFACT_DIR/plan.md")"
assert_allow "allows session artifactDirectoryPath scratch" "$(mk_read "$ARTIFACT_DIR/scratch/note.txt")"
assert_allow "run_command referencing own artifactDirectoryPath allowed" \
    "$(mk_bash "cat $ARTIFACT_DIR/plan.md")"
assert_allow "benign read_resource allowed" "$(mk_res read_resource "himmel://docs/readme")"

echo "== 3b. Own lazy MCP schemas: Read only =="
PROV="$T3CODE_HOME/userdata/providers/antigravity"
OWN_MCP="$PROV/hash1/antigravity-acp/mcp"
FOREIGN_MCP="$PROV/hash0/antigravity-acp/mcp"
mkdir -p "$OWN_MCP/playwright" "$FOREIGN_MCP/playwright" "${OWN_MCP}0/playwright"
for d in "$OWN_MCP" "$FOREIGN_MCP" "${OWN_MCP}0"; do
    printf '{}\n' > "$d/playwright/browser_navigate.json"
done
printf 'how\n' > "$OWN_MCP/playwright/instructions.md"
printf 'x\n' > "$OWN_MCP/playwright/notes.txt"
printf 'x\n' > "$OWN_MCP/playwright/antigravity-oauth-token.json"
ln -s "$PROV/hash1/config/hooks.json" "$OWN_MCP/playwright/to_hooks.json"
ln -s "$PROV/hash1/antigravity-oauth-token" "$OWN_MCP/playwright/to_token.json"
ln -s "$OTHER_ART/secret.md" "$OWN_MCP/playwright/to_brain.json"
ln -s "$TMPDIR/out.log" "$OWN_MCP/playwright/to_tmp.json"
ln -s "$GRAPHIFY_HIMMEL_ROOT/README.md" "$OWN_MCP/playwright/to_code.json"
ln -s "$OWN_MCP/playwright/browser_navigate.json" "$OWN_MCP/playwright/to_sibling.json"
ln -s "$PROV/hash1/config" "$OWN_MCP/to_config"
ln -s "$FOREIGN_MCP/playwright" "$OWN_MCP/to_foreign"

assert_allow "allows own mcp/<server>/<tool>.json" "$(mk_read "$OWN_MCP/playwright/browser_navigate.json")"
assert_allow "allows own mcp/<server>/instructions.md" "$(mk_read "$OWN_MCP/playwright/instructions.md")"
OWN_ACP="${OWN_MCP%/mcp}"
mkdir -p "$OWN_ACP/builtin/skills/guide/docs" "$OWN_ACP/builtin/plugins/p" "${FOREIGN_MCP%/mcp}/builtin/skills/guide"
for f in builtin/skills/guide/SKILL.md builtin/skills/guide/docs/hooks.md builtin/skills/guide/run.sh builtin/skills/top.md builtin/plugins/p/README.md; do
    printf 'page\n' > "$OWN_ACP/$f"
done
printf 'page\n' > "${FOREIGN_MCP%/mcp}/builtin/skills/guide/SKILL.md"
ln -s "$PROV/hash1/antigravity-oauth-token" "$OWN_ACP/builtin/skills/guide/token.md"
ln -s "$PROV/hash1/config/hooks.json" "$OWN_ACP/builtin/skills/guide/hooks.md"
ln -s "$PROV/hash1/config" "$OWN_ACP/builtin/skills/conf"
assert_allow "allows an own built-in skill page" "$(mk_read "$OWN_ACP/builtin/skills/guide/SKILL.md")"
assert_allow "allows a page an own built-in skill names" "$(mk_read "$OWN_ACP/builtin/skills/guide/docs/hooks.md")"
for f in builtin/skills/guide/run.sh builtin/skills/top.md builtin/plugins/p/README.md builtin/skills/guide/hooks.md builtin/skills/conf/hooks.json builtin/skills builtin/skills/guide/../../../mcp/playwright/notes.txt; do
    assert_deny "denies own $f" "provider home" "$(mk_read "$OWN_ACP/$f")"
done
assert_deny "denies a sign-in file behind an own built-in page" "oauth-token" "$(mk_read "$OWN_ACP/builtin/skills/guide/token.md")"
assert_deny "denies another home's built-in page" "provider home" "$(mk_read "${FOREIGN_MCP%/mcp}/builtin/skills/guide/SKILL.md")"
assert_deny "run_command cat on an own built-in page denied" "provider home" "$(mk_bash "cat $OWN_ACP/builtin/skills/guide/SKILL.md" "$GRAPHIFY_HIMMEL_ROOT")"
assert_allow "allows own mcp schema as read_file" \
    "$(jq -cn --arg p "$OWN_MCP/playwright/browser_navigate.json" --arg c "$GRAPHIFY_HIMMEL_ROOT" '{toolCall:{name:"read_file",args:{Path:$p}},cwd:$c}')"

assert_deny "denies other provider home mcp schema" "provider home" \
    "$(mk_read "$FOREIGN_MCP/playwright/browser_navigate.json")"
assert_deny "denies mcp0 prefix collision" "provider home" \
    "$(mk_read "${OWN_MCP}0/playwright/browser_navigate.json")"
assert_deny "denies a non-schema file under own mcp/" "provider home" \
    "$(mk_read "$OWN_MCP/playwright/notes.txt")"
mkdir -p "$OWN_MCP/playwright/sub"
printf '{}\n' > "$OWN_MCP/playwright/sub/browser_navigate.json"
assert_deny "denies a deeper path under own mcp/" "provider home" \
    "$(mk_read "$OWN_MCP/playwright/sub/browser_navigate.json")"
assert_deny "denies the own mcp/ directory itself" "provider home" "$(mk_read "$OWN_MCP")"
printf '{}\n' > "$OWN_MCP/top.json"
printf '{}\n' > "$PROV/hash1/antigravity-acp/sibling.json"
assert_deny "denies a *.json directly under mcp/ (no server dir)" "provider home" "$(mk_read "$OWN_MCP/top.json")"
assert_deny "denies a sibling *.json outside mcp/" "provider home" \
    "$(mk_read "$PROV/hash1/antigravity-acp/sibling.json")"
for link in to_hooks.json to_token.json to_brain.json to_tmp.json to_code.json to_sibling.json; do
    assert_deny "denies symlink inside mcp/ ($link)" "" "$(mk_read "$OWN_MCP/playwright/$link")"
done
assert_deny "denies symlinked server dir to config/" "symlink" "$(mk_read "$OWN_MCP/to_config/hooks.json")"
assert_deny "denies symlinked server dir to another home" "symlink" \
    "$(mk_read "$OWN_MCP/to_foreign/browser_navigate.json")"
ln -s "$OWN_MCP/playwright" "$TMP/alias-server"
assert_deny "denies an in-tree symlink reached through an alias to the server dir" "provider home" \
    "$(mk_read "$TMP/alias-server/to_sibling.json")"
assert_deny "denies a schema reached through an alias to the server dir" "provider home" \
    "$(mk_read "$TMP/alias-server/browser_navigate.json")"
mkdir -p "$OWN_MCP/playwright/dir.json"
if [ -d "$OWN_MCP/playwright/dir.json" ]; then ok "fixture: the schema-named directory exists"
else bad "fixture: the schema-named directory exists"; fi
assert_deny "denies a directory named like a schema" "provider home" "$(mk_read "$OWN_MCP/playwright/dir.json")"
assert_deny "denies .. traversal out of mcp/" "provider home" \
    "$(mk_read "$OWN_MCP/playwright/../../../config/hooks.json")"
assert_deny "denies .. traversal back into mcp/" "provider home" \
    "$(mk_read "$OWN_MCP/playwright/../playwright/browser_navigate.json")"
assert_deny "denies antigravity-oauth-token named inside mcp/" "oauth-token" \
    "$(mk_read "$OWN_MCP/playwright/antigravity-oauth-token.json")"
assert_deny "denies mcp schema with empty ARTIFACT_DIR" "provider home" \
    "$(mk_read "$OWN_MCP/playwright/browser_navigate.json")" HIMMEL_ANTIGRAVITY_ARTIFACT_DIR=""
assert_deny "denies mcp schema with ARTIFACT_DIR spoofed at provider root" "provider home" \
    "$(mk_read "$OWN_MCP/playwright/browser_navigate.json")" HIMMEL_ANTIGRAVITY_ARTIFACT_DIR="$PROV/hash1"
mkdir -p "$PROV/hash1/config/antigravity-acp/mcp/playwright"
printf '{}\n' > "$PROV/hash1/config/antigravity-acp/mcp/playwright/browser_navigate.json"
assert_deny "denies spoofed ARTIFACT_DIR with extra components before antigravity-acp" "provider home" \
    "$(mk_read "$PROV/hash1/config/antigravity-acp/mcp/playwright/browser_navigate.json")" \
    HIMMEL_ANTIGRAVITY_ARTIFACT_DIR="$PROV/hash1/config/antigravity-acp/brain/conv-1"
SPOOF_PROV="$TMP/elsewhere/userdata/providers/antigravity/hash1/antigravity-acp"
mkdir -p "$SPOOF_PROV/mcp/playwright"
printf '{}\n' > "$SPOOF_PROV/mcp/playwright/browser_navigate.json"
assert_deny "denies spoofed ARTIFACT_DIR outside every T3 home" "provider home" \
    "$(mk_read "$SPOOF_PROV/mcp/playwright/browser_navigate.json")" \
    HIMMEL_ANTIGRAVITY_ARTIFACT_DIR="$SPOOF_PROV/brain/conv-1"
mkdir -p "$PROV/hash2/antigravity-acp/brain/conv-1"
ln -s "$PROV/hash1/config" "$PROV/hash2/antigravity-acp/mcp"
assert_deny "denies when mcp/ itself is a symlink" "symlink" \
    "$(mk_read "$PROV/hash2/antigravity-acp/mcp/hooks.json")" \
    HIMMEL_ANTIGRAVITY_ARTIFACT_DIR="$PROV/hash2/antigravity-acp/brain/conv-1"
assert_deny "run_command cat on own mcp/ denied" "provider home" \
    "$(mk_bash "cat $OWN_MCP/playwright/browser_navigate.json")"
assert_deny "run_command from own mcp/ cwd denied" "provider home" \
    "$(mk_bash "cat browser_navigate.json" "$OWN_MCP/playwright")"
assert_deny "read_resource file:// on own mcp/ denied" "provider home" \
    "$(mk_res read_resource "file://$OWN_MCP/playwright/browser_navigate.json")"
assert_deny "list_resources on own mcp/ denied" "provider home" \
    "$(mk_res list_resources "$OWN_MCP/playwright/browser_navigate.json")"

ln -s "$T3CODE_HOME" "$TMP/t3link"
assert_allow "allows own mcp schema through a symlinked T3 home" \
    "$(mk_read "$TMP/t3link/userdata/providers/antigravity/hash1/antigravity-acp/mcp/playwright/browser_navigate.json")" \
    T3CODE_HOME="$TMP/t3link"

echo "== 3c. Writes to own mcp/ stay denied (the adapter owns writes) =="
ADAPTER="$REPO/scripts/hooks/antigravity-hook-adapter.sh"
HEX="$(printf '%064d' 1)"
WR_ACP="$PROV/$HEX/antigravity-acp"
mkdir -p "$WR_ACP/brain/conv-1" "$WR_ACP/mcp/playwright"
printf '{}\n' > "$WR_ACP/mcp/playwright/browser_navigate.json"
run_adapter_write() {
    jq -cn --arg t "$1" --arg p "$2" --arg c "$GRAPHIFY_HIMMEL_ROOT" --arg art "$WR_ACP/brain/conv-1" \
        '{hookEventName:"PreToolUse",conversationId:"conv-1",cwd:$c,artifactDirectoryPath:$art,transcriptPath:($art+"/t.jsonl"),toolCall:{id:"c1",name:$t,args:{Path:$p}}}' |
        env HIMMEL_ANTIGRAVITY_PROJECT_DIR="$REPO" RUN_HOOK_CHAIN_RUN_LOG="$TMP/hook-runs.jsonl" \
            RUN_HOOK_CHAIN_SKIP_LOG="$TMP/hook-skips.jsonl" HIMMEL_HOOK_INTEGRITY_DIR="$TMP/integrity" \
            HIMMEL_PRIMARY_BASELINE_DIR="$TMP/baseline" bash "$ADAPTER" 2>/dev/null
}
for tool in write_file edit_file; do
    for f in browser_navigate.json new.json; do
        out="$(run_adapter_write "$tool" "$WR_ACP/mcp/playwright/$f")"
        if [ "$(jq -r '.decision // empty' <<<"$out")" = deny ] &&
            grep -qF 'self-protect denies modifying T3 Antigravity provider home' <<<"$out"; then
            ok "$tool denied on own mcp/playwright/$f"
        else
            bad "$tool denied on own mcp/playwright/$f (out=$out)"
        fi
    done
    out="$(run_adapter_write "$tool" "$WR_ACP/brain/conv-1/plan.md")"; rc=$?
    if [ "$rc" -eq 0 ] && [ -z "$out" ]; then
        ok "control: $tool in the own artifact dir is allowed"
    else
        bad "control: $tool in the own artifact dir is allowed (rc=$rc out=$out)"
    fi
done
assert_deny "run_command redirect into own mcp/ denied" "provider home" \
    "$(mk_bash "echo x > $OWN_MCP/playwright/browser_navigate.json")"

echo "== 3d. Own ACP worktree: reads and commands allowed there, nothing wider =="
WT_HEX="$(printf '%064d' 0 | tr 0 a)"
WT_OTHER_HEX="$(printf '%064d' 0 | tr 0 b)"
WT_CID="20f1ea03-906c-4a09-ac02-911ed0c18f68"
WT_ACP="$PROV/$WT_HEX/antigravity-acp"
WT_BRAIN="$WT_ACP/brain/66666666-6666-4666-8666-666666666666"
WT_ROOT="$WT_ACP/worktrees/$WT_CID"
WT_FOREIGN="$PROV/$WT_OTHER_HEX/antigravity-acp/worktrees/$WT_CID"
WT_NOCID="$WT_ACP/worktrees/not-a-cid"
WT_SHORT="$PROV/hash1/antigravity-acp/worktrees/$WT_CID"
mkdir -p "$WT_BRAIN" "$WT_ROOT/src" "$WT_FOREIGN/src" "$WT_NOCID/src" "$WT_SHORT/src" "$WT_ACP/mcp"
printf 'own\n' > "$WT_ROOT/src/a.txt"
printf 'foreign\n' > "$WT_FOREIGN/src/a.txt"
printf 'nocid\n' > "$WT_NOCID/src/a.txt"
printf 'short\n' > "$WT_SHORT/src/a.txt"
printf 'token\n' > "$WT_ACP/antigravity-oauth-token"
printf '{}\n' > "$WT_ACP/mcp/x.json"
ln -s "$HOME/.gemini/config/hooks.json" "$WT_ROOT/src/to_gemini.json"
ln -s "$WT_ACP/antigravity-oauth-token" "$WT_ROOT/src/to_token"
ln -s "$WT_ACP/mcp/x.json" "$WT_ROOT/src/to_mcp.json"
mkdir -p "$WT_ROOT/sp ace"
ln -s "$HOME/.gemini/config/hooks.json" "$WT_ROOT/sp ace/to_gemini.json"
WT_ENV="HIMMEL_ANTIGRAVITY_ARTIFACT_DIR=$WT_BRAIN"

assert_allow "W1 read_file in the own worktree allowed" "$(mk_read "$WT_ROOT/src/a.txt")" "$WT_ENV"
assert_allow "W1 read_file of the own worktree root allowed" "$(mk_read "$WT_ROOT")" "$WT_ENV"
assert_allow "W1 run_command git status from the own worktree cwd allowed" "$(mk_bash "git status" "$WT_ROOT")" "$WT_ENV"
assert_allow "W1 run_command touch f from the own worktree cwd allowed" "$(mk_bash "touch f" "$WT_ROOT")" "$WT_ENV"
assert_allow "W1 run_command naming an own worktree path allowed" "$(mk_bash "cat $WT_ROOT/src/a.txt")" "$WT_ENV"
assert_allow "W1 run_command cd into the own worktree allowed" "$(mk_bash "cd $WT_ROOT && git status")" "$WT_ENV"
assert_allow "W1 read_resource file:// in the own worktree allowed" "$(mk_res read_resource "file://$WT_ROOT/src/a.txt")" "$WT_ENV"
assert_allow "W1 own worktree through a symlinked T3 home allowed" \
    "$(mk_read "$TMP/t3link/userdata/providers/antigravity/$WT_HEX/antigravity-acp/worktrees/$WT_CID/src/a.txt")" \
    T3CODE_HOME="$TMP/t3link" "$WT_ENV"

assert_deny "D1 another home's worktree denied" "provider home" "$(mk_read "$WT_FOREIGN/src/a.txt")" "$WT_ENV"
assert_deny "D1 another home's worktree as cwd denied" "provider home" "$(mk_bash "git status" "$WT_FOREIGN")" "$WT_ENV"
assert_deny "D1 run_command naming another home's worktree denied" "provider home" "$(mk_bash "cat $WT_FOREIGN/src/a.txt")" "$WT_ENV"
assert_deny "D1 the provider home root denied" "provider home" "$(mk_read "$PROV")" "$WT_ENV"
assert_deny "D1 the worktrees dir itself denied" "provider home" "$(mk_read "$WT_ACP/worktrees")" "$WT_ENV"
assert_deny "D1 a worktree whose name is not a cid denied" "provider home" "$(mk_read "$WT_NOCID/src/a.txt")" "$WT_ENV"
assert_deny "D1 a cid with a suffix denied" "provider home" "$(mk_read "${WT_ROOT}0/src/a.txt")" "$WT_ENV"
assert_deny "D1 a non-cid worktree as cwd denied" "provider home" "$(mk_bash "git status" "$WT_NOCID/src")" "$WT_ENV"
assert_deny "D1 the own brain/../worktrees path denied" "provider home" \
    "$(mk_read "$WT_BRAIN/../../worktrees/$WT_CID/src/a.txt")" "$WT_ENV"
assert_deny "D1 a .. inside the own worktree path denied" "provider home" \
    "$(mk_read "$WT_ROOT/../$WT_CID/src/a.txt")" "$WT_ENV"
assert_deny "D1 a symlink in the worktree to ~/.gemini/config denied" ".gemini" \
    "$(mk_read "$WT_ROOT/src/to_gemini.json")" "$WT_ENV"
assert_deny "D1 a symlink in the worktree to the oauth token denied" "oauth-token" \
    "$(mk_read "$WT_ROOT/src/to_token")" "$WT_ENV"
assert_deny "D1 a symlink in the worktree to the provider mcp dir denied" "provider home" \
    "$(mk_read "$WT_ROOT/src/to_mcp.json")" "$WT_ENV"
assert_deny "D1 run_command naming the oauth token from the worktree denied" "oauth-token" \
    "$(mk_bash "cat $WT_ACP/antigravity-oauth-token" "$WT_ROOT")" "$WT_ENV"
assert_deny "D1 run_command with a relative path to the oauth token denied" "oauth-token" \
    "$(mk_bash "cat ../../antigravity-oauth-token" "$WT_ROOT")" "$WT_ENV"
assert_deny "D1 run_command listing the acp dir above the worktrees denied" "provider home" \
    "$(mk_bash "ls $WT_ACP/" "$WT_ROOT")" "$WT_ENV"
assert_deny "D1 run_command escaping the worktree with .. denied" "provider home" \
    "$(mk_bash "cat $WT_ROOT/../../mcp/x.json" "$WT_ROOT")" "$WT_ENV"
assert_deny "D1 run_command naming a non-cid worktree denied" "provider home" \
    "$(mk_bash "cat $WT_NOCID/src/a.txt")" "$WT_ENV"
assert_deny "D1 run_command with a relative path out of the worktree denied" "provider home" \
    "$(mk_bash "cat ../../mcp/x.json" "$WT_ROOT")" "$WT_ENV"
assert_deny "D1 run_command with a relative symlink to ~/.gemini/config denied" ".gemini" \
    "$(mk_bash "cat src/to_gemini.json" "$WT_ROOT")" "$WT_ENV"
assert_deny "D1 run_command cd .. out of the worktree denied" "provider home" \
    "$(mk_bash "cd .. && ls" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 cd into a subdir then cat a symlink to ~/.gemini/config denied" ".gemini" \
    "$(mk_bash "cd src && cat to_gemini.json" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 cd into a subdir then cat a symlink to the oauth token denied" "oauth-token" \
    "$(mk_bash "cd src && cat to_token" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 cd with ; then cat a symlink denied" ".gemini" \
    "$(mk_bash "cd src; cat to_gemini.json" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 a subshell (cd ...) then cat a symlink denied" ".gemini" \
    "$(mk_bash "(cd src && cat to_gemini.json)" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 pushd into a subdir then cat a symlink denied" ".gemini" \
    "$(mk_bash "pushd src && cat to_gemini.json" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 git -C a subdir naming a symlink denied" ".gemini" \
    "$(mk_bash "git -C src diff --no-index /dev/null to_gemini.json" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 two cds then cat a symlink denied" "oauth-token" \
    "$(mk_bash "cd src && cd . && cat to_token" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 cd -P into a subdir then cat a symlink denied" ".gemini" \
    "$(mk_bash "cd -P src && cat to_gemini.json" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 cd to HOME then a relative .gemini config path denied" ".gemini" \
    "$(mk_bash "cd ~ && cat .gemini/config/hooks.json" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 bare cd then a relative .gemini config path denied" ".gemini" \
    "$(mk_bash "cd; cat .gemini/config/hooks.json" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 cd - from an own worktree denied" "cd -" \
    "$(mk_bash "cd - && cat x" "$WT_ROOT")" "$WT_ENV"
# shellcheck disable=SC2016
UNRESOLVED_CD='cd $SOMEWHERE && cat x'
assert_deny "D3 cd to an unresolved variable denied" "directory change" \
    "$(mk_bash "$UNRESOLVED_CD" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 cd into a double-quoted dir with a space then cat a symlink denied" "space" \
    "$(mk_bash 'cd "sp ace" && cat to_gemini.json' "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 cd into a single-quoted dir with a space then cat a symlink denied" "space" \
    "$(mk_bash "cd 'sp ace' && cat to_gemini.json" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 cd into a backslash-escaped dir with a space then cat a symlink denied" "space" \
    "$(mk_bash 'cd sp\ ace && cat to_gemini.json' "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 git -C a quoted dir with a space then naming a symlink denied" "space" \
    "$(mk_bash 'git -C "sp ace" diff --no-index /dev/null to_gemini.json' "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 cd into a partly quoted dir with a space then cat a symlink denied" "directory change" \
    "$(mk_bash 'cd ./"sp ace" && cat to_gemini.json' "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 cd into a globbed dir then cat a symlink denied" "directory change" \
    "$(mk_bash 'cd sr? && cat to_gemini.json' "$WT_ROOT")" "$WT_ENV"
# shellcheck disable=SC2016
BACKTICK_CD='cd `echo src` && cat to_gemini.json'
assert_deny "D3 cd into a command substitution then cat a symlink denied" "directory change" \
    "$(mk_bash "$BACKTICK_CD" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 a backslash-spelled cd then cat a symlink denied" "directory change" \
    "$(mk_bash '\cd src && cat to_gemini.json' "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 an attached -C operand then naming a symlink denied" ".gemini" \
    "$(mk_bash "env -Csrc cat to_gemini.json" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 a ~- directory shorthand denied" "directory change" \
    "$(mk_bash "cd src; cd ..; cat ~-/to_gemini.json" "$WT_ROOT")" "$WT_ENV"
assert_deny "D3 any quoting beside a directory change denied" "directory change" \
    "$(mk_bash 'cd "src" && cat a.txt' "$WT_ROOT")" "$WT_ENV"
assert_allow "D3 control: quoting with no directory change allowed" \
    "$(mk_bash 'cat "src/a.txt"' "$WT_ROOT")" "$WT_ENV"
assert_allow "D3 control: cd into a subdir then cat a plain file allowed" \
    "$(mk_bash "cd src && cat a.txt" "$WT_ROOT")" "$WT_ENV"
assert_allow "D3 control: git -C a subdir status allowed" \
    "$(mk_bash "git -C src status" "$WT_ROOT")" "$WT_ENV"

assert_deny "D2 an empty artifact dir allows no worktree read" "provider home" \
    "$(mk_read "$WT_ROOT/src/a.txt")" HIMMEL_ANTIGRAVITY_ARTIFACT_DIR=
assert_deny "D2 an empty artifact dir allows no worktree cwd" "provider home" \
    "$(mk_bash "git status" "$WT_ROOT")" HIMMEL_ANTIGRAVITY_ARTIFACT_DIR=
assert_deny "D2 an artifact dir with no conversation allows no worktree" "provider home" \
    "$(mk_read "$WT_ROOT/src/a.txt")" HIMMEL_ANTIGRAVITY_ARTIFACT_DIR="$WT_ACP/brain"
assert_deny "D2 a non-canonical artifact dir allows no worktree" "provider home" \
    "$(mk_read "$WT_ROOT/src/a.txt")" HIMMEL_ANTIGRAVITY_ARTIFACT_DIR="$WT_ACP/brain/x/../66666666-6666-4666-8666-666666666666"
assert_deny "D2 a home that is not 64-hex allows no worktree" "provider home" \
    "$(mk_read "$WT_SHORT/src/a.txt")"
assert_deny "D2 an artifact dir under another T3 root allows no worktree" "provider home" \
    "$(mk_read "$WT_ROOT/src/a.txt")" HIMMEL_ANTIGRAVITY_ARTIFACT_DIR="$TMP/elsewhere/userdata/providers/antigravity/$WT_HEX/antigravity-acp/brain/c1"
assert_deny "D2 a run_command naming the worktree with no artifact dir denied" "provider home" \
    "$(mk_bash "cat $WT_ROOT/src/a.txt")" HIMMEL_ANTIGRAVITY_ARTIFACT_DIR=

MUT_FENCE="$TMP/mutant-fence.sh"
sed -e "s|^SCRIPT_DIR=.*|SCRIPT_DIR=\"$HOOKS\"|" -e "s|\${BASH_SOURCE\[0\]%/\*}|$HOOKS|g" "$FENCE" |
    awk '$0 == "in_own_worktree() {" { print "in_own_worktree() { case \"$1\" in */worktrees/*) return 0 ;; esac; return 1; }"; print "in_own_worktree_unused() {"; next } { print }' > "$MUT_FENCE"
if cmp -s "$FENCE" "$MUT_FENCE" || ! grep -q '\*/worktrees/\*) return 0' "$MUT_FENCE"; then
    bad "C1 mutant fence was not built (in_own_worktree anchor missing)"
else
    mrc=0
    mout="$(mk_read "$WT_FOREIGN/src/a.txt" | env HIMMEL_ANTIGRAVITY_ARTIFACT_DIR="$WT_BRAIN" bash "$MUT_FENCE" 2>&1)" || mrc=$?
    if [ "$mrc" -eq 0 ]; then
        ok "C1 a fence widened to any */worktrees/* lets the foreign worktree through, so the D1 row catches it"
    else
        bad "C1 the widened mutant still denied the foreign worktree (rc=$mrc out=$mout); the D1 row proves nothing"
    fi
fi

echo "== 4. Fail-closed on malformed input and unreadable PHI list =="
assert_deny "malformed JSON stdin denied" "malformed" "{bad-json"
assert_deny "empty Read file_path denied" "empty" "$(mk_read "")"
touch "$CLAUDE_GLM_CONFIG_DIR/phi-roots"
chmod 000 "$CLAUDE_GLM_CONFIG_DIR/phi-roots"
assert_deny "unreadable phi-roots fails closed" "classify" "$(mk_read "$GRAPHIFY_HIMMEL_ROOT/README.md")"
chmod 600 "$CLAUDE_GLM_CONFIG_DIR/phi-roots"

NO_REALPATH="$TMP/no-realpath"
NO_RESOLVER="$TMP/no-resolver"
mkdir -p "$NO_REALPATH" "$NO_RESOLVER"
printf '#!/bin/sh\nexit 1\n' > "$NO_REALPATH/realpath"
cp "$NO_REALPATH/realpath" "$NO_RESOLVER/realpath"
cp "$NO_REALPATH/realpath" "$NO_RESOLVER/python3"
chmod +x "$NO_REALPATH/realpath" "$NO_RESOLVER/realpath" "$NO_RESOLVER/python3"
assert_deny "a forbidden working folder that cannot be resolved denied" "cannot resolve" \
    "$(mk_bash "cat hooks.json" "$HOME/.gemini/config")" PATH="$NO_RESOLVER:$PATH"
assert_deny "any named working folder that cannot be resolved denied" "cannot resolve" \
    "$(mk_bash "git status")" PATH="$NO_RESOLVER:$PATH"
assert_allow "control: no working folder named, nothing to resolve" \
    '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git status"}}' PATH="$NO_RESOLVER:$PATH"
assert_allow "control: python3 resolves the working folder when realpath fails" \
    "$(mk_bash "git status")" PATH="$NO_REALPATH:$PATH"
assert_deny "control: python3 resolves a forbidden working folder when realpath fails" ".gemini" \
    "$(mk_bash "cat hooks.json" "$HOME/.gemini/config")" PATH="$NO_REALPATH:$PATH"

echo "== 5. The same cleaned paths under bash 3.2 =="
if [ -z "$BASH32_BIN" ]; then
    echo "  SKIP no bash 3.2 found"
else
    FENCE_BASH="$BASH32_BIN"
    assert_deny "bash 3.2 denies ~/.gemini/./config" ".gemini" \
        "$(mk_bash "cat ~/.gemini/./config/hooks.json")"
    assert_deny "bash 3.2 denies \$HOME/.gemini//config" ".gemini" \
        "$(mk_bash "cat \$HOME/.gemini//config/hooks.json")"
    assert_deny "bash 3.2 denies sibling artifact dir prefix collision" "provider home" \
        "$(mk_bash "cat ${ARTIFACT_DIR}0/secret.md")"
    assert_allow "bash 3.2 control: own artifact dir allowed" \
        "$(mk_bash "cat $ARTIFACT_DIR/plan.md")"
    unset FENCE_BASH

    norm_src="$(awk '/^normalize_cmd_paths\(\) \{$/ { on = 1 } on { print } on && /^}$/ { exit }' "$FENCE")"
    for pair in 'cat a/b/..|cat a/' 'cat a/b/..;ls|cat a/;ls' 'cat a/b|cat a/b'; do
        got="$("$BASH32_BIN" -c "$norm_src"$'\nnormalize_cmd_paths "$1"; printf %s "$NORM_TEXT"' _ "${pair%|*}" 2>&1)"
        if [ "$got" = "${pair#*|}" ]; then ok "bash 3.2 cleans '${pair%|*}'"
        else bad "bash 3.2 cleans '${pair%|*}' (want '${pair#*|}', got '$got')"; fi
    done
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
