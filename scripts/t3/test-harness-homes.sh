#!/usr/bin/env bash
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
registry="$here/harness-homes.json"
doc="$here/../../docs/internals/harness-compat.md"

validate() {
    jq -e '
        def nonempty: type == "string" and length > 0;
        def probe:
            (.date | nonempty) and (.sessionId | nonempty)
            and if .status == "reported" then
                (.harnessVersion | nonempty) and (.results | type == "object")
            elif .status == "not run" then
                (.failure | nonempty) and (has("results") | not)
            else false end;
        (.harnesses | map(.id) | sort) ==
            ["antigravity", "claude", "codex", "grok", "grok-build"]
        and all(.harnesses[];
            (.home | nonempty)
            and has("rulesHome") and (.rulesHome == null or (.rulesHome | nonempty))
            and (.skills | type == "array" and all(.[]; (.link | nonempty) and (.target | nonempty)))
            and (.mcp | type == "array" and all(.[]; (.path | nonempty) and (.note | nonempty)))
            and (.probe | probe))
    ' "$@" >/dev/null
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
if validate <<< "$without_probe"; then
    echo 'FAIL: row without a probe passed' >&2
    exit 1
fi
echo 'PASS: rejects a row without a probe'

with_results=$(jq '(.harnesses[] | select(.probe.status == "not run") | .probe.results) = {}' "$registry") || exit 1
if validate <<< "$with_results"; then
    echo 'FAIL: not-run probe with results passed' >&2
    exit 1
fi
echo 'PASS: rejects results on a not-run probe'
