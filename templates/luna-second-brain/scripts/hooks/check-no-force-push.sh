#!/usr/bin/env bash
# Pre-push hook: refuse a rewrite of protected refs. Reads git's "local_ref local_sha remote_ref remote_sha" lines;
# a rewrite is a remote_sha not reachable from local_sha. On main → exit 1; on any other ref → warn, rc=0.
# Bypass for non-main refs only: SKIP_FORCE_PUSH_GATE=1 on the push command.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../guardrails/lib.sh"

z40="0000000000000000000000000000000000000000"
saw_force_main=0
saw_force_other=0
warn_lines=""

while read -r _local_ref local_sha remote_ref remote_sha; do
    if [ "$remote_sha" = "$z40" ] || [ -z "$remote_sha" ]; then
        continue
    fi
    if [ "$local_sha" = "$z40" ] || [ -z "$local_sha" ]; then
        continue
    fi
    if git merge-base --is-ancestor "$remote_sha" "$local_sha" 2>/dev/null; then
        continue
    fi
    if is_main_ref "$remote_ref"; then
        cat >&2 <<EOF
ERROR: Force-push to 'main' is not allowed.
       Local SHA: $local_sha
       Remote SHA: $remote_sha (would be overwritten)

       No bypass available for main. Resolve via PR + merge instead.
EOF
        saw_force_main=1
    else
        warn_lines="${warn_lines}WARN: force-push detected on $remote_ref (local $local_sha vs remote $remote_sha)
"
        saw_force_other=1
    fi
done

if [ "$saw_force_main" -eq 1 ]; then
    exit 1
fi

if [ "$saw_force_other" -eq 1 ]; then
    if [ "${SKIP_FORCE_PUSH_GATE:-0}" = "1" ]; then
        printf '%s' "$warn_lines" >&2
        echo "→ no-force-push: SKIP_FORCE_PUSH_GATE=1 — warnings only, proceeding" >&2
        exit 0
    fi
    printf '%s' "$warn_lines" >&2
    echo "→ no-force-push: proceeding with force-push warnings (set SKIP_FORCE_PUSH_GATE=1 to silence)" >&2
    exit 0
fi

exit 0
