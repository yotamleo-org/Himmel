#!/usr/bin/env bash
# scripts/where-are-we/statusline-rollup.sh — detached, lock-gated epic-rollup cache refresh for the status line.
# CLI: statusline-rollup.sh --key KEY --out CACHE_FILE [--jira-cmd "CMD"]
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "statusline-rollup.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

# shellcheck source=../lib/prim.sh
. "$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/prim.sh" || exit 2

key="" out="" jira_cmd=""
while [ $# -gt 0 ]; do
    case "$1" in
        --key)      key="${2:-}"; shift 2 ;;
        --out)      out="${2:-}"; shift 2 ;;
        --jira-cmd) jira_cmd="${2:-}"; shift 2 ;;
        *)          shift ;;
    esac
done
[ -n "$key" ] || exit 2
[ -n "$out" ] || exit 2

ttl="${HIMMEL_WHERE_ARE_WE_ROLLUP_TTL:-900}"
case "$ttl" in ''|*[!0-9]*) ttl=900 ;; esac
reap="$ttl"
if [ "$reap" -lt 300 ]; then reap=300; fi

lock="$out.lock"
now="$(date +%s)"

if [ -d "$lock" ]; then
    lmt="$(stat -c %Y "$lock" 2>/dev/null || stat -f %m "$lock" 2>/dev/null || echo 0)"
    age=$(( now - lmt ))
    if [ "$age" -gt "$reap" ]; then
        rmdir "$lock" 2>/dev/null || true
    fi
fi

# prim-ok: fail-fast, a held lock exits 0 at once; with_lock would wait for the other refresh
mkdir "$lock" 2>/dev/null || exit 0
trap 'rmdir "$lock" 2>/dev/null || true' EXIT

if [ -z "$jira_cmd" ]; then
    sd="$(cd "$(dirname "$0")" && pwd)"
    root="$(cd "$sd/../.." && pwd)"
    jira_cmd="node $root/scripts/jira/dist/index.js"
fi

jira_timeout="${HIMMEL_WHERE_ARE_WE_JIRA_TIMEOUT:-8}"
case "$jira_timeout" in ''|*[!0-9]*) jira_timeout=8 ;; esac

run_jira() {
    if command -v timeout >/dev/null 2>&1; then
        # shellcheck disable=SC2086  # $jira_cmd is the intentional "node <path>" seam word-split
        timeout "$jira_timeout" $jira_cmd "$@" 2>/dev/null
    else
        # shellcheck disable=SC2086
        $jira_cmd "$@" 2>/dev/null
    fi
}

iso="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

write_cache() {
    local e="$1" d="$2" t="$3"
    if [ -z "$e" ]; then
        printf '{"epic":null,"done":0,"total":0,"refreshed_at":"%s"}\n' "$iso" | atomic_write "$out" 2>/dev/null || true
    else
        printf '{"epic":"%s","done":%s,"total":%s,"refreshed_at":"%s"}\n' "$e" "$d" "$t" "$iso" | atomic_write "$out" 2>/dev/null || true
    fi
}

get_rc=0
getjson="$(run_jira get "$key" --json)" || get_rc=$?
if [ "$get_rc" -ne 0 ]; then exit 0; fi
epic="$(printf '%s' "$getjson" | jq -r '.fields.parent.key // empty' 2>/dev/null || true)"

if [ -z "$epic" ]; then
    write_cache "" 0 0
    exit 0
fi

list_rc=0
rows="$(run_jira list --jql "parent = $epic" --limit 500)" || list_rc=$?
if [ "$list_rc" -ne 0 ]; then exit 0; fi
counts="$(printf '%s\n' "$rows" | awk -F'\t+' '
    { sub(/^\t+/, "") }
    $1 ~ /^[A-Z]+-[0-9]+$/ { t++; if (tolower($3) == "done") d++ }
    END { print d + 0, t + 0 }')" || exit 0
done_n="${counts% *}"
total_n="${counts#* }"

write_cache "$epic" "$done_n" "$total_n"
exit 0
