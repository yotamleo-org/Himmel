#!/usr/bin/env bash
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
registry="$here/harness-homes.json"
doc="$here/../../docs/internals/harness-compat.md"

validate() {
    jq -es '
        def nonempty: type == "string" and length > 0;
        def names: type == "array" and all(.[]; nonempty);
        def count: type == "number" and . >= 0 and . == floor;
        def public_names($allowed):
            type == "array" and all(.[]; type == "string" and
                (. as $name | $allowed | index($name) != null));
        def public_skills: public_names([
            "clean",
            "clean-garden",
            "context-hop",
            "cr-scores",
            "handover-arm-resume",
            "handover-commit",
            "handover-flush",
            "handover-link",
            "handover-pr-merge",
            "handover-pr-open",
            "luna-backfill",
            "pipeline-cadence",
            "pr-check",
            "quiet-run",
            "retitle",
            "shell-lint",
            "skill-find",
            "worktree",
            "handover:handover",
            "himmel-ops:docs-reviewer",
            "himmel-ops:effort-assess",
            "himmel-ops:memory-compound",
            "himmel-ops:minerva",
            "himmel-ops:pr-check",
            "himmel-ops:release-manager",
            "himmel-ops:stuck-playbook",
            "himmel-ops:ticket-standard",
            "himmel-ops:vm"
        ]);
        def public_mcp: public_names(["qmd", "obsidian-vault", "t3-code", "context7"]);
        def skill_sources:
            type == "object" and keys == [
                ".agents/skills", ".claude/skills", "~/.agents/skills",
                "~/.codex/skills", "~/.cursor", "~/.gemini/antigravity-cli/skills",
                "~/.gemini/config/skills"
            ] and all(.[]; . == "reported" or . == "not visible");
        def probe:
            (.date | nonempty)
            and if .status == "reported" then
                keys == ["date", "results", "stationCliVersion", "status"]
                and (.stationCliVersion | nonempty) and (.results |
                    keys == ["mcpServers", "otherMcpServers", "otherSkills", "reportedDuplicateSkillNames",
                        "rules", "skillSources", "skills"]
                    and (.skills | public_skills) and (.mcpServers | public_mcp)
                    and (.otherSkills | count) and (.otherMcpServers | count)
                    and (.rules | names) and (.reportedDuplicateSkillNames | count)
                    and (.skillSources | skill_sources))
            elif .status == "not run" then
                keys == ["date", "failure", "status"] and (.failure | nonempty)
            else false end;
        def inventory:
            .version == 1 and (.harnesses | map(.id) | sort) ==
            ["antigravity", "claude", "codex", "grok", "grok-build"]
        and all(.harnesses[];
            (.home | nonempty)
            and has("rulesHome") and (.rulesHome == null or (.rulesHome | nonempty))
            and (.skills | type == "array" and all(.[]; (.link | nonempty) and (.target | nonempty)))
            and (if has("skillConfiguration") then (.skillConfiguration | names) else true end)
            and (.mcp | type == "array" and all(.[]; (.path | nonempty) and (.note | nonempty)))
            and (.probe | probe));
        length == 1 and (.[0] | inventory)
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
    date, status: "not run", failure: "fixture launch failed"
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

unlisted_skill=$(jq '(.harnesses[] | select(.id == "codex") | .probe.results.skills) += ["unlisted-fixture"]' "$registry") || exit 1
expect_invalid 'rejects a skill name outside the public allowlist' "$unlisted_skill"

unlisted_mcp=$(jq '(.harnesses[] | select(.id == "codex") | .probe.results.mcpServers) += ["unlisted-fixture"]' "$registry") || exit 1
expect_invalid 'rejects an MCP server name outside the public allowlist' "$unlisted_mcp"

nested_skill=$(jq '(.harnesses[] | select(.id == "codex") | .probe.results.skills) += [["pr-check"]]' "$registry") || exit 1
expect_invalid 'rejects a nested array in the skill names' "$nested_skill"

multiple_documents=$(jq -c '.,.' "$registry") || exit 1
expect_invalid 'rejects multiple inventory documents' "$multiple_documents"
