#!/usr/bin/env bash
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
registry="$here/harness-homes.json"
doc="$here/../../docs/internals/harness-compat.md"

validate() {
    jq -e '
        def nonempty: type == "string" and length > 0;
        def names: type == "array" and all(.[]; nonempty);
        def skill_sources:
            type == "object" and keys == [
                ".agents/skills", ".claude/skills", "~/.agents/skills",
                "~/.codex/skills", "~/.cursor", "~/.gemini/antigravity-cli/skills",
                "~/.gemini/config/skills"
            ] and all(.[]; . == "reported" or . == "not visible");
        def probe:
            (.date | nonempty) and (.sessionId | nonempty)
            and if .status == "reported" then
                (.stationCliVersion | nonempty) and (.results |
                    (.skills | names) and (.mcpServers | names)
                    and (.rules | names) and (.duplicateSkillNames | nonempty)
                    and (.skillSources | skill_sources))
            elif .status == "not run" then
                (.failure | nonempty) and (has("results") | not)
            else false end;
        .version == 1 and (.harnesses | map(.id) | sort) ==
            ["antigravity", "claude", "codex", "grok", "grok-build"]
        and all(.harnesses[];
            (.home | nonempty)
            and has("rulesHome") and (.rulesHome == null or (.rulesHome | nonempty))
            and (.skills | type == "array" and all(.[]; (.link | nonempty) and (.target | nonempty)))
            and (if has("skillConfiguration") then (.skillConfiguration | names) else true end)
            and (.mcp | type == "array" and all(.[]; (.path | nonempty) and (.note | nonempty)))
            and (.probe | probe))
    ' "$@" >/dev/null
}

expect_invalid() {
    local label="$1" fixture="$2" rc=0
    validate <<< "$fixture" || rc=$?
    if [[ "$rc" -ne 1 ]]; then
        echo "FAIL: $label (expected jq false, got exit $rc)" >&2
        exit 1
    fi
    echo "PASS: $label"
}

missing=0
if [[ ! -f "$registry" ]]; then
    echo 'FAIL: missing harness-homes.json' >&2
    missing=1
fi
if ! grep -Fxq '## Where each T3 harness reads skills and MCP servers' "$doc"; then
    echo 'FAIL: missing T3 harness inventory section' >&2
    missing=1
fi
[[ "$missing" -eq 0 ]] || exit 1

if ! validate "$registry"; then
    echo 'FAIL: invalid harness inventory' >&2
    exit 1
fi
echo 'PASS: harness inventory and documentation section'

without_probe=$(jq 'del(.harnesses[0].probe)' "$registry") || exit 1
expect_invalid 'rejects a row without a probe' "$without_probe"

not_run=$(jq '.harnesses[0].probe |= {
    date, sessionId, status: "not run", failure: "fixture launch failed"
}' "$registry") || exit 1
if ! validate <<< "$not_run"; then
    echo 'FAIL: rejects a valid not-run probe fixture' >&2
    exit 1
fi
with_results=$(jq '.harnesses[0].probe.results = {}' <<< "$not_run") || exit 1
expect_invalid 'rejects results on a not-run probe' "$with_results"

empty_results=$(jq '.harnesses[0].probe += {
    status: "reported", stationCliVersion: "fixture CLI", results: {}
}' "$registry") || exit 1
expect_invalid 'rejects empty results on a reported probe' "$empty_results"

invalid_config=$(jq '.harnesses[0].skillConfiguration = false' "$registry") || exit 1
expect_invalid 'rejects a boolean skill configuration' "$invalid_config"

invalid_sources=$(jq '.harnesses[0].probe.results.skillSources = {}' "$registry") || exit 1
expect_invalid 'rejects an empty skill-source map' "$invalid_sources"
