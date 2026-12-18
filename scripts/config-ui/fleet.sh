#!/usr/bin/env bash
# fleet.sh — read-only session census for the AG-UI fleet page.
# Composes the existing owners and parses nothing itself, like workers.sh: the live
# claude processes from claude-sessions.sh's claude_sessions() (the census
# tick.sh's procs= and board.mjs read), the handover root from
# `load_dotenv HANDOVER_DIR` + `handover_root` (anchored as workers.sh does), each
# session's worker doc (<root>/**/<session name>.md) and its status from
# worker_tail_status. Prints one JSON object:
#   {"census": "ok"|"degraded"|"unavailable", "sessions": [{"pid": "<pid>",
#    "name": "<-n value>", "model": "<--model value>", "doc": "<path>"|"",
#    "status": "<marker>"|"", "autocompact": "<--autocompact value>"|""}],
#    "cloudRoutes": ["<bucket>/cloud-route.jsonl", ...]}
# cloudRoutes = every chief bucket's cloud-route.jsonl under the
# handover root, the routing log fleet-cloud.ts reads the cloud sessions from.
# census: degraded = some live pid's argv was unreadable (claude_sessions rc 3),
# unavailable = the scan itself failed. No handover root is not an error: the
# sessions are still listed, with no doc.
# Bash 3.2-compatible; needs jq.
self=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
common=$(git -C "$self" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && anchor=$(cd "$common/.." && pwd) || anchor=$(cd "$self/../.." && pwd)

# shellcheck source=../lib/load-dotenv.sh
. "$self/../lib/load-dotenv.sh"
# shellcheck source=../lib/handover-path.sh
. "$self/../lib/handover-path.sh"
# shellcheck source=../lib/worker-tail-status.sh
. "$self/../lib/worker-tail-status.sh"
# shellcheck source=../lanes/lib/claude-sessions.sh
. "$self/../lanes/lib/claude-sessions.sh"

load_dotenv --root "$anchor" HANDOVER_DIR
root=$(cd "$anchor" && handover_root 2>/dev/null) || root=""

scan=""
[ -n "$root" ] && scan=$(find "$root" -maxdepth 4 -type f \( -name '*.md' -o -name cloud-route.jsonl -o -name '*.fleet.json' \) 2>/dev/null) # gnu-ok: BSD find also supports -maxdepth
pick() { printf '%s\n' "$scan" | awk -v mode="$1" -v want="$2" 'function ends(s, t) { return length(s) >= length(t) && substr(s, length(s) - length(t) + 1) == t } { n = split($0, p, "/"); b = p[n] } mode == "eq" && b == want { print; exit } mode == "all" && b == want { print } mode == "suffix" && ends(b, want) { print } mode == "chief" && (ends(b, "-console.md") || ends(b, "-chief.md")) { print }'; }

out=$(claude_sessions)
rc=$?
census=ok
if [ "$rc" -eq 3 ] && [ -n "$out" ]; then census=degraded
elif [ "$rc" -ne 0 ]; then census=unavailable; out=""
fi

rows=""
sep=$(printf '\037')
out=$(printf '%s\n' "$out" | tr '\t' '\037')
while IFS="$sep" read -r pid name model autocompact _; do
    case "$pid" in ''|'#'*) continue ;; esac
    helper=0 expect=""
    cmdline="${CLAUDE_SESSIONS_PROC:-/proc}/$pid/cmdline"
    if [ -r "$cmdline" ]; then
        while IFS= read -r -d '' arg; do
            if [ -n "$expect" ]; then expect=""; continue; fi
            case "$arg" in
                --) break ;;
                --chrome-native-host|--claude-in-chrome-mcp|--mcp-server) helper=1 ;;
                -n|--model|--autocompact|--append-system-prompt|--append-system-prompt-file|--system-prompt|--system-prompt-file) expect=skip ;;
            esac
        done < "$cmdline"
    fi
    [ "$helper" -eq 1 ] && continue
    doc="" status=""
    case "$name" in ''|*[!A-Za-z0-9._+-]*) plain="" ;; *) plain=1 ;; esac
    if [ -n "$root" ] && [ -n "$plain" ]; then
        doc=$(pick eq "$name.md")
        [ -n "$doc" ] && status=$(worker_tail_status "$doc")
    fi
    started=""
    elapsed=$(ps -o etimes= -p "$pid" 2>/dev/null | tr -d '[:space:]')
    case "$elapsed" in ''|*[!0-9]*) ;; *) started=$(( $(date +%s) - elapsed )) ;; esac
    rows="$rows$pid	$name	$model	$doc	$status	$autocompact	$started
"
done <<EOF
$out
EOF
routes="" manifests="" chiefs=""
if [ -n "$root" ]; then
    routes=$(pick all cloud-route.jsonl)
    manifests=$(pick suffix .fleet.json)
    chiefs=$(pick chief x)
fi
jq -n --arg census "$census" --rawfile rows <(printf '%s' "$rows") --rawfile routes <(printf '%s' "$routes") --rawfile manifests <(printf '%s' "$manifests") --rawfile chiefs <(printf '%s' "$chiefs") '{census: $census, sessions: [$rows | split("\n")[] | select(length > 0) | split("\t") | {pid: .[0], name: .[1], model: .[2], doc: .[3], status: (.[4] // ""), autocompact: (.[5] // ""), startedAt: (if (.[6] // "") == "" then null else (.[6] | tonumber) * 1000 end)}], cloudRoutes: [$routes | split("\n")[] | select(length > 0)], manifests: [$manifests | split("\n")[] | select(length > 0)], consoleDocs: [$chiefs | split("\n")[] | select(length > 0)]}'
