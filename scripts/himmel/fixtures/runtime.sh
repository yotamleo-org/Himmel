# shellcheck shell=bash
stub_manifest() (
    cd "$1" || exit 1
    mkdir -p registry scripts/hooks scripts/guardrails scripts/harnesses || exit 1
    echo '{"format":1,"groups":[{"id":"stub","event":"PreToolUse","members":[{"guard":"check","script":"scripts/hooks/check.sh"}]}]}' > registry/guards.index.json
    echo 'exit 0' > scripts/hooks/check.sh
    echo '{"guards":[{"id":"check","script":"check.sh"}]}' > scripts/guardrails/guards.json
    echo '{}' > scripts/harnesses/claude.json
    for f in himmel registry/guards.index.json scripts/hooks/check.sh scripts/guardrails/guards.json scripts/harnesses/claude.json; do
        printf '%s %s\n' "$f" "$(sha_of "$f")"
    done | jq -Rn '{files: [inputs | split(" ") | {key:.[0],value:.[1]}] | from_entries}' > manifest.json || exit 1
    sha_of manifest.json
)
