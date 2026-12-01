#!/usr/bin/env bash
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
registry="$here/harness-homes.json"
doc="$here/../../docs/internals/harness-compat.md"

if [[ ! -f "$registry" ]]; then
    echo 'FAIL: missing harness-homes.json' >&2
    exit 1
fi

if ! grep -Fxq '## T3 harness configuration paths' "$doc"; then
    echo 'FAIL: missing T3 harness configuration section' >&2
    exit 1
fi

if ! jq -es '
    def path: type == "string" and length > 0;
    def inventory:
        keys == ["harnesses", "version"] and .version == 1
        and (.harnesses | type == "array" and
            (map(.id) | sort) == ["antigravity", "claude", "codex", "grok", "grok-build"]
            and all(.[];
                keys == ["home", "id", "mcp", "rulesHome", "skills"]
                and (.home | path)
                and (.rulesHome == null or (.rulesHome | path))
                and (.skills | type == "array" and all(.[];
                    keys == ["link", "target"] and (.link | path) and (.target | path)))
                and (.mcp | type == "array" and all(.[];
                    keys == ["path"] and (.path | path)))));
    length == 1 and (.[0] | inventory)
' "$registry" >/dev/null; then
    echo 'FAIL: invalid harness configuration paths' >&2
    exit 1
fi

echo 'PASS: harness configuration paths and documentation section'
