#!/usr/bin/env bash
# One isolated replicate: a fresh copy of an arm tree, one headless claude run, transcript kept.
# usage: run_rep.sh [--billed] <task> <arm> <rep> <trees dir> <runs dir>   (--billed or HIMMEL_BILLED_OK=1)
# billed-opt-in: --billed|HIMMEL_BILLED_OK
set -uo pipefail
billed=0; args=()
for a in "$@"; do if [ "$a" = --billed ]; then billed=1; else args+=("$a"); fi; done
set -- ${args[@]+"${args[@]}"}
[ "$billed" = 1 ] || [ "${HIMMEL_BILLED_OK:-}" = 1 ] || { echo "run_rep.sh makes billed claude calls: pass --billed or set HIMMEL_BILLED_OK=1" >&2; exit 2; }
task=$1; arm=$2; rep=$3; trees=$4; runs=$5
here="$(cd "$(dirname "$0")" && pwd)"
run="$runs/$task/$arm/$rep"
[ -f "$run/done" ] && { echo "$task/$arm/$rep already done"; exit 0; }
rm -rf "$run"; mkdir -p "$run/empty-gh" "$run/tmp"
cp -a --reflink=auto "$trees/arm/$task/$arm" "$run/repo"
plug="$run/plugins"; mkdir -p "$plug"
for name in lean-skills himmel-ops handover pstack qmd graphify himmel-guard; do
    cp -a --reflink=auto "$run/repo/marketplace/plugins/$name" "$plug/$name"
done
project_cfg="$run/repo/.claude/settings.json"
off="$(jq -c '(.enabledPlugins // {}) | map_values(false)' "$project_cfg")" || exit 2
cfg="$(jq -cn --arg repo "$run/repo" --arg tmp "$run/tmp" --argjson off "$off" '{
  disableAllHooks: true, enabledPlugins: $off,
  sandbox: {enabled: true, failIfUnavailable: true, allowUnsandboxedCommands: false, autoAllowBashIfSandboxed: true,
            filesystem: {allowWrite: [$repo, $tmp]}, network: {allowedDomains: []}}}')"
echo "plugins-disabled: $off" >"$run/isolation.txt"
model="${ABL_MODEL:-claude-sonnet-5-5}"; effort="${ABL_EFFORT:-medium}"
# read-sink-ok: operator-set eval prompt, fed to claude -p as text and never written out
prompt="$(cat "${ABL_PROMPT:-$here/prompt-$task.md}")" || exit 2
cd "$run/repo" || exit 2
env -i HOME="$HOME" PATH="$PATH" USER="${USER:-}" LANG=C.UTF-8 TERM=dumb TMPDIR="$run/tmp" \
    XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}" DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-}" \
    HIMMEL_INITIATIVE=0 GH_CONFIG_DIR="$run/empty-gh" CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 \
    timeout "${ABL_TIMEOUT:-3600}" claude -p "$prompt" \
    --model "$model" --effort "$effort" \
    --setting-sources project --settings "$cfg" --strict-mcp-config \
    --plugin-dir "$plug/lean-skills" --plugin-dir "$plug/himmel-ops" --plugin-dir "$plug/handover" \
    --plugin-dir "$plug/pstack" --plugin-dir "$plug/qmd" --plugin-dir "$plug/graphify" --plugin-dir "$plug/himmel-guard" \
    --permission-mode dontAsk --allowedTools "Read Edit Write Glob Grep Bash Skill Agent TodoWrite Edit(.claude/**) Write(.claude/**) Edit(//**/.claude/**)" \
    --no-session-persistence --output-format stream-json --verbose --max-budget-usd "${ABL_MAX_USD:-12}" \
    </dev/null >"$run/transcript.jsonl" 2>"$run/stderr.log"
rc=$?
echo "$rc" >"$run/claude.rc"
rm -rf "$run/tmp"
if [ "$rc" = 0 ] && jq -e 'select(.type == "result") | .is_error == false' "$run/transcript.jsonl" >/dev/null 2>&1; then
    touch "$run/done"
fi
echo "$task/$arm/$rep rc=$rc $(jq -r 'select(.type == "result") | "turns=\(.num_turns) usd=\(.total_cost_usd) err=\(.is_error) \(.subtype)"' "$run/transcript.jsonl" 2>/dev/null | tail -n 1)"
