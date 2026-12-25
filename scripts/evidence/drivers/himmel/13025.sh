#!/usr/bin/env bash
# evidence: adding code to worker-impl keeps all eleven tool denials and leaves workflows disabled.
# verify: fix
# mutate: scripts/lanes/plugin-profiles.mjs::const deny = new Set(resolved.flatMap((r) => r.permissions?.deny ?? []));
set -uo pipefail
# not-shown: other combinations and conflicting grants (resolver tests cover them), and deny precedence in a live session (https://code.claude.com/docs/en/permissions)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || exit 2
cli="$PWD/scripts/lanes/plugin-profiles.mjs"
worker=$(node "$cli" worker-impl | jq -ce '.permissions.deny | sort | select(length == 11)') || exit 2
combined=$(node "$cli" worker-impl,code) || fail "worker-impl,code did not resolve"
echo "$combined" | jq '{deny: .permissions.deny, disableWorkflows}'
echo "$combined" | jq -e --argjson expected "$worker" '
    (.permissions.deny | sort) == $expected and .disableWorkflows == true
' >/dev/null || fail "worker-impl,code lost worker restrictions"
echo "EVIDENCE-CLAIM holds"
