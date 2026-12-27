#!/usr/bin/env bash
# evidence: before an ordinary shell command the changed plugin checks start fewer programs than before, each within the number named here, and they give the same answer to every call tried here: allowed or refused.
# verify: feature
# mutate: scripts/hooks/block-merged-pr-commit.sh::case "$raw_cmd" in *commit*) ;; *) exit 0 ;; esac
# billed-exempt: the commands are hook input text and none of them is run
# not-shown: the time saved on a busy computer, a live session with the installed plugins, Windows and macOS (https://docs.anthropic.com/en/docs/claude-code/hooks). Requires jq and Git.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tree=$PWD
for tool in jq git; do
    command -v "$tool" >/dev/null 2>&1 || { echo "setup: $tool is required" >&2; exit 2; }
done
w="$(mktemp -d "${TMPDIR:?}/ev-13011.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/shim" "$w/user/.claude/plugins" "$w/proj/.claude" "$w/wired/.claude" || { echo "setup: no scratch directory"; exit 2; }
for tool in jq tr grep sed cat cut head tail dirname basename git awk uname date wc; do
    real=$(command -v "$tool") || continue
    printf '#!/bin/sh\necho %s >>"%s/log"\nexec %s "$@"\n' "$tool" "$w" "$real" >"$w/shim/$tool"
    chmod +x "$w/shim/$tool"
done

printf '{"plugins":{"himmel-ops@himmel":[{"scope":"user"}]}}\n' >"$w/user/.claude/plugins/installed_plugins.json"
printf '{"enabledPlugins":{"himmel-ops@himmel":true}}\n' >"$w/user/.claude/settings.json"
printf '{}\n' >"$w/proj/.claude/settings.json"
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash block-infra-destroy.sh"}]}]}}\n' >"$w/wired/.claude/settings.json"
for dir in "$w/proj" "$w/wired"; do
    git init -q "$dir" || { echo "setup: git init"; exit 2; }
done

translate="$PWD/marketplace/plugins/himmel-guard/hooks/translate-tool-call.sh"
destroy="$PWD/marketplace/plugins/himmel-guard/hooks/fences/hooks/block-infra-destroy.sh"

answer() {
    local project=$1 command=$2 payload
    shift 2
    payload=$(jq -cn --arg c "$command" --arg d "$w/$project" '{session_id:"ev",hook_event_name:"PreToolUse",tool_name:"Bash",cwd:$d,tool_input:{command:$c}}')
    : >"$w/log"
    (cd "$w/$project" && printf '%s' "$payload" |
        HOME="$w/user" CLAUDE_PROJECT_DIR="$w/$project" PATH="$w/shim:$PATH" bash "$@" >/dev/null 2>&1)
    rc=$?
    starts=$(wc -l <"$w/log")
}

bad=""
counted() {
    local name=$1 limit=$2
    shift 2
    answer proj "ls -la" "$@"
    echo "$name: $starts programs started (limit $limit), exit $rc"
    [ "$rc" = 0 ] || bad="$bad $name-exit-$rc"
    [ "$starts" -le "$limit" ] || bad="$bad $name-$starts-over-$limit"
}
tried() {
    local name=$1 want=$2 project=$3 command=$4
    shift 4
    answer "$project" "$command" "$@"
    echo "$name, $command: exit $rc"
    [ "$rc" = "$want" ] || bad="$bad $name-exit-$rc-not-$want"
}

echo "== programs started before an ordinary command"
counted graphify 6 "$tree/scripts/hooks/block-graphify-egress.sh"
counted merged-commit 2 "$tree/scripts/hooks/block-merged-pr-commit.sh"
counted codex-exec 3 "$tree/scripts/hooks/block-rogue-codex-exec.sh"
counted plugin-wrapper 17 "$translate" --himmel-skip "$destroy"

echo "== the answers"
tried graphify 2 proj "graphify extract ." "$tree/scripts/hooks/block-graphify-egress.sh"
tried codex-exec 2 proj "codex exec --dangerously-bypass-approvals-and-sandbox hello" "$tree/scripts/hooks/block-rogue-codex-exec.sh"
tried codex-exec 2 proj "Codex exec --dangerously-bypass-approvals-and-sandbox hello" "$tree/scripts/hooks/block-rogue-codex-exec.sh"
tried codex-exec 0 proj "command -v codex exec" "$tree/scripts/hooks/block-rogue-codex-exec.sh"
tried merged-commit 0 proj "git commit -m x" "$tree/scripts/hooks/block-merged-pr-commit.sh"
tried plugin-wrapper 2 proj "terraform destroy -auto-approve" "$translate" --himmel-skip "$destroy"
tried plugin-wrapper 0 proj "terraform plan" "$translate" --himmel-skip "$destroy"
tried project-has-the-check 0 wired "terraform destroy -auto-approve" "$translate" --himmel-skip "$destroy"

[ -z "$bad" ] || fail "${bad# }"
echo "EVIDENCE-CLAIM holds"
