#!/usr/bin/env bash
# evidence: two command checks give one more way of writing a refused command the same refusal as the plain way, and keep allowing the plain reading command.
# verify: fix
# mutate: scripts/guardrails/lesson-write-fence.sh::[ -n "$word" ] || return 0
# not-shown: the other spellings; the two suites of these checks carry one row for each
set -u

lesson=$PWD/scripts/guardrails/lesson-write-fence.sh
graph=$PWD/scripts/guardrails/graphify-fence.sh
policy=$PWD/scripts/guardrails/enforcement-paths.json
[ -f "$lesson" ] && [ -f "$graph" ] && [ -f "$policy" ] || { echo "EVIDENCE-CLAIM fails: check-absent"; exit 1; }
command -v git >/dev/null 2>&1 || { echo "setup: git not on PATH"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-13984.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/repo/scripts/hooks" "$w/home/.claude" "$w/luna" "$w/hand" "$w/phi" "$w/code" || { echo "setup: no scratch tree"; exit 2; }
git -C "$w/repo" init -q || { echo "setup: no fixture repository"; exit 2; }
: >"$w/repo/scripts/hooks/a.sh"
: >"$w/luna/note.md"
bad=""

writes() {
    printf '{"tool_name":"Bash","tool_input":{"command":"%s","cwd":"%s"}}' "$1" "$w/repo" |
        env HOME="$w/home" HIMMEL_LESSON_LOOP=1 LESSON_FENCE_POLICY="$policy" bash "$lesson" >/dev/null 2>&1
    echo "$?"
}
sends() {
    (cd "$w/code" && env -u ANTHROPIC_BASE_URL -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN \
        -u CLAUDE_CODE_USE_BEDROCK -u CLAUDE_CODE_USE_VERTEX -u CLAUDE_CODE_USE_FOUNDRY \
        -u CLAUDE_CODE_USE_GATEWAY -u CLAUDE_CODE_USE_MANTLE -u CLAUDE_CODE_USE_ANTHROPIC_AWS \
        HOME="$w/home" LUNA_VAULT_PATH="$w/luna" HANDOVER_DIR="$w/hand" \
        CLAUDE_GLM_CONFIG_DIR="$w/phi" GRAPHIFY_HIMMEL_ROOT="$w/code" \
        bash "$graph" "$1" >/dev/null 2>&1)
    echo "$?"
}
row() {
    echo "   $1: exit $3, wanted $2"
    [ "$3" = "$2" ] || bad="$bad [$1]"
}

echo "== a write to a protected script"
row "plain write" 2 "$(writes "rm scripts/hooks/a.sh")"
row "write through a reader's option" 2 "$(writes "sort -o scripts/hooks/a.sh /dev/null")"
row "write handed to a shell" 2 "$(writes "echo 'rm scripts/hooks/a.sh' | bash")"
row "plain read" 0 "$(writes "sort scripts/hooks/a.sh")"

echo "== a graph run on private notes"
row "plain run" 0 "$(sends "graphify update $w/luna/note.md --backend claude-cli")"
row "redirected run, known name" 2 "$(sends "CLAUDE_CODE_USE_VERTEX=1 graphify update $w/luna/note.md --backend claude-cli")"
row "redirected run, further name" 2 "$(sends "CLAUDE_CODE_USE_FOUNDRY=1 graphify update $w/luna/note.md --backend claude-cli")"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
