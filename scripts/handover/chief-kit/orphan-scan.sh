#!/usr/bin/env bash
# scripts/handover/chief-kit/orphan-scan.sh - the live sessions, T3 threads and open pull requests
# a chief does not hold. Reads only: it writes, signals, stops and messages nothing.
#   orphan-scan.sh --fleet <manifest> [--self <session name>]... [--prefix <p>] [--repo <path>]
#   orphan-scan.sh --t3 --chief <thread id> [--chief <thread id>]... [--repo <path>]
#
# Prints one line per finding on stdout, nothing else:
#   # orphan session <name> <reason>        a live claude session named <prefix>... (default HIMMEL-)
#                                           that no fleet doc's session names cover
#   # orphan pr <n> <reason>                an open PR whose head branch names no ticket of a listed worker (and no
#                                           manifest `watch` row), or with --t3 of no unsettled thread's link, title or path
#   # orphan finished <name> pr=<n> merged=<sha>
#                                           a live listed worker whose doc names a merged PR (the newest
#                                           `READY <n>` / `PR <n>` bullet) and whose tail is not WRAPPED;
#                                           have it write WRAPPED, then wrap-merged.sh retires it
#   # orphan thread <id> <reason>           --t3: unsettled, has a parent, its chain reaches no --chief
#   # unknown thread <id> <reason>          --t3: missing parent or loop (--census --also, at most five rounds)
# --fleet: a session is listed when its name, or its name without a trailing -r<N>, is one of
# worker_identity's names for a listed doc (each also with -RESUME). --self: the chief (repeatable, comma lists ok).
# Fork PRs and Dependabot's are left out: the Dependabot sweep owns those.
# Seams: ORPHAN_SCAN_GH (gh), ORPHAN_SCAN_THREAD_LIST (thread-list.sh), CLAUDE_SESSIONS_PROC (/proc).
# Exit: 0 scan complete; 2 usage; 3 incomplete (the session census, thread list, PR list or a PR read failed;
# `# orphan-scan: unavailable (...)` goes to stderr and every line that could be read still prints).
# PLATFORM GUARD: bash 3.2+, needs jq; --fleet needs /proc (Linux), --t3 does not.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/worker-identity.sh
. "$HERE/../../lib/worker-identity.sh"
# shellcheck source=../../lib/worker-tail-status.sh
. "$HERE/../../lib/worker-tail-status.sh"
# shellcheck source=../../lanes/lib/claude-sessions.sh
. "$HERE/../../lanes/lib/claude-sessions.sh"
JQ_W='def W: .workers;'
GH_READ_BIN="$HERE/../../lib/gh-read.sh"
GH="${ORPHAN_SCAN_GH:-$GH_READ_BIN}"
THREAD_LIST="${ORPHAN_SCAN_THREAD_LIST:-$HERE/../../t3/thread-list.sh}"

usage() {
    echo "usage: orphan-scan.sh --fleet <manifest> [--self <session name>]... [--prefix <p>] [--repo <path>]" >&2
    echo "       orphan-scan.sh --t3 --chief <thread id> [--chief <thread id>]... [--repo <path>]" >&2
    exit 2
}
fleet=""; prefix="HIMMEL-"; repo="$(cd "$HERE/../../.." && pwd)"; selves=","
t3=0; chiefs="[]"; fleet_given=0; repo_given=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --fleet) [ "$#" -ge 2 ] || usage; fleet="$2"; fleet_given=1; shift 2 ;;
        --t3) t3=1; shift ;;
        --chief) [ "$#" -ge 2 ] && [ -n "$2" ] || usage
            chiefs=$(jq -cn --argjson c "$chiefs" --arg i "$2" '$c + [$i]') || usage; shift 2 ;;
        --prefix) [ "$#" -ge 2 ] || usage; prefix="$2"; shift 2 ;;
        --repo) [ "$#" -ge 2 ] || usage; repo="$2"; repo_given=1; shift 2 ;;
        --self) [ "$#" -ge 2 ] || usage; selves="$selves$2,"; shift 2 ;;
        *) usage ;;
    esac
done
if [ "$t3" -eq 1 ]; then
    [ "$fleet_given" -eq 0 ] && [ "$chiefs" != "[]" ] || usage
else
    [ "$chiefs" = "[]" ] && [ -n "$fleet" ] && [ -r "$fleet" ] || usage
    docs=$(jq -r "$JQ_W"'W[]?.doc // empty' "$fleet") || usage
    watched=$(jq -r '(.watch // [])[]?.pr // empty' "$fleet") || usage
fi

incomplete=0
unavailable() { echo "# orphan-scan: unavailable ($1)" >&2; incomplete=1; }
ticket_of() { printf '%s' "$1" | grep -oiE '[a-z]+-[0-9]+' | head -n 1 | tr '[:lower:]' '[:upper:]'; }

open_prs() {
    if ! prs=$(cd "$repo" && GH_READ_QUIET=1 "$GH" pr list --state open --limit 200 --json number,headRefName,isCrossRepository,author,url) \
        || ! rows=$(printf '%s' "$prs" | jq -r '.[] | select((.isCrossRepository | not) and ((.author.login // "") | test("dependabot") | not) and ((.headRefName // "") | startswith("dependabot/") | not)) | [.number, .headRefName, (.url // "")] | @tsv'); then
        unavailable "gh pr list"
        rows=""
    elif [ "$(printf '%s' "$prs" | jq 'length')" -ge 200 ]; then
        unavailable "gh pr list reached its 200 PR limit"
    fi
}

census() {
    local out
    out=$(T3_SEND_PROJECT="$project" "$THREAD_LIST" --census "$@") || return 1
    printf '%s' "$out" | jq -es 'length == 1 and (.[0].threads | type == "array" and all(.[]; .threadId | type == "string"))' >/dev/null 2>&1 || return 1
    printf '%s' "$out"
}

t3_scan() {
    local list="" have=0 asked="" round=0 missing more num head url key held
    project="${T3_SEND_PROJECT:-}"
    [ "$repo_given" -eq 0 ] || project="${T3_SEND_PROJECT:-$repo}"

    if list=$(census); then have=1; else unavailable "thread list"; fi
    while [ "$have" -eq 1 ] && [ "$round" -lt 5 ]; do
        missing=$(printf '%s' "$list" | jq -r --argjson chiefs "$chiefs" --arg asked "$asked" '
            [.threads[].threadId] as $known
            | [.threads[] | select(.threadId | IN($chiefs[]) | not) | .parentThreadId | strings | select(length > 0 and (contains(",") | not))
               | select(IN($known[], $chiefs[], ($asked | split(","))[]) | not)]
            | unique | join(",")') || { unavailable "thread list parents"; break; }
        [ -n "$missing" ] || break
        asked="${asked:+$asked,}$missing"
        round=$((round+1))
        if more=$(census --also "$asked"); then list="$more"; else unavailable "thread list --also"; break; fi
    done

    if [ "$have" -eq 1 ]; then
        printf '%s' "$list" | jq -r --argjson chiefs "$chiefs" '
            def clean: gsub("[[:cntrl:]]"; "?");
            INDEX(.threads[]; .threadId) as $byid
            | def verdict($cur; $seen):
                if $cur == null or $cur == "" then "orphan"
                elif IN($cur; $chiefs[]) then "held"
                elif $seen[$cur] then "loop"
                elif ($byid | has($cur) | not) then "missing " + $cur
                else verdict($byid[$cur].parentThreadId; $seen + {($cur): true}) end;
            .threads[]
            | select(.state != "settled" and ((.parentThreadId // "") != "") and (IN(.threadId; $chiefs[]) | not))
            | (.threadId | clean) as $id
            | verdict(.parentThreadId; {(.threadId): true})
            | if . == "orphan" then "# orphan thread \($id) its parent chain reaches no given chief"
              elif . == "loop" then "# unknown thread \($id) its parent chain loops"
              elif startswith("missing ") then "# unknown thread \($id) parent \(.[8:] | clean) is not in the thread list"
              else empty end' || unavailable "thread chains"
    fi

    open_prs
    while IFS=$'\t' read -r num head url; do
        [ -n "$num" ] || continue
        if [ "$have" -eq 1 ]; then
            held=$(printf '%s' "$list" | jq -r --argjson n "$num" --arg u "$url" '
                any(.threads[] | select(.state != "settled") | (.linkedPullRequests // [])[];
                    .number == $n and (.repository as $r | $u == "" or $r == null
                        or ($u | ascii_downcase | contains("/" + ($r | ascii_downcase) + "/pull/"))))') || { unavailable "thread links"; continue; }
            [ "$held" != true ] || continue
        fi
        key=$(ticket_of "$head") || key=""
        if [ -z "$key" ]; then
            echo "# orphan pr $num its branch $head names no ticket"
        elif [ "$have" -eq 1 ]; then
            held=$(printf '%s' "$list" | jq -r --arg k "$key" '
                any(.threads[] | select(.state != "settled") | .title, .worktreePath | strings;
                    test("(^|[^A-Za-z0-9])" + $k + "($|[^0-9])"; "i"))') || { unavailable "thread titles"; continue; }
            [ "$held" = true ] || echo "# orphan pr $num no unsettled thread holds $key"
        fi
    done <<EOF
$rows
EOF
}

if [ "$t3" -eq 1 ]; then
    t3_scan
    [ "$incomplete" -eq 0 ] || exit 3
    exit 0
fi

doc_names() {
    local d="$1" ident label base n o
    ident=$(worker_identity "$d")
    label="${ident%%$'\t'*}"
    base=$(worker_base "$d")
    for n in $(printf '%s' "${ident#*$'\t'}" | tr ',' ' '); do
        printf '%s\n%s\n' "$n" "$n-RESUME"
        if [[ $d == *-RESUME.md && $base != "$label" ]]; then
            o=$(printf '%s' "$n" | sed -E "s/-(leg)?${label}(-|\$)/-\\1${base}\\2/")
            printf '%s\n%s\n' "$o" "$o-RESUME"
        fi
    done
}

listed_names=","; listed_tickets=","
while IFS= read -r doc; do
    [ -n "$doc" ] || continue
    for n in $(doc_names "$doc"); do listed_names="$listed_names$n,"; done
    key=$(printf '%s' "${doc##*/}" | grep -oE '^[A-Za-z]+-[0-9]+' | tr '[:lower:]' '[:upper:]') || key=""
    [ -z "$key" ] || listed_tickets="$listed_tickets$key,"
done <<EOF
$docs
EOF

sessions=$(claude_sessions); census_rc=$?
[ "$census_rc" -eq 0 ] || unavailable "session census rc=$census_rc"
live_names=","
while IFS=$'\t' read -r pid name _model _ac; do
    [ -n "$pid" ] || continue
    case "$name" in '#'*|'') continue ;; esac
    case "$name" in "$prefix"*) ;; *) continue ;; esac
    case "$selves" in *",${name},"*) continue ;; esac
    base=$(printf '%s' "$name" | sed -E 's/-r[0-9]+$//')
    case "$listed_names" in
        *",${name},"*|*",${base},"*) live_names="$live_names$base:$name," ;;
        *) echo "# orphan session $name not in the fleet list" ;;
    esac
done <<EOF
$sessions
EOF

while IFS= read -r doc; do
    [ -n "$doc" ] && [ -r "$doc" ] || continue
    live=""
    for cand in $(doc_names "$doc"); do
        case "$live_names" in
            *",${cand}:"*) rest="${live_names#*",${cand}:"}"; live="${rest%%,*}"; break ;;
        esac
    done
    [ -n "$live" ] || continue
    [ "$(worker_tail_status "$doc")" != WRAPPED ] || continue
    pr=$(grep -E '^- .*(READY|PR) #?[0-9]+' "$doc" | tail -n 1 | grep -oE '(READY|PR) #?[0-9]+' | tail -n 1 | grep -oE '[0-9]+') || pr=""
    [ -n "$pr" ] || continue
    if ! view=$(cd "$repo" && GH_READ_QUIET=1 "$GH" pr view "$pr" --json state,mergeCommit); then
        unavailable "gh pr view $pr"; continue
    fi
    if ! state=$(printf '%s' "$view" | jq -r '.state // empty') || ! sha=$(printf '%s' "$view" | jq -r '.mergeCommit.oid // empty'); then
        unavailable "gh pr view $pr returned unreadable JSON"; continue
    fi
    [ "$state" = MERGED ] && [ -n "$sha" ] || continue
    echo "# orphan finished $live pr=$pr merged=$sha"
done <<EOF
$docs
EOF

open_prs
while IFS=$'\t' read -r num head _; do
    [ -n "$num" ] || continue
    case ",$(printf '%s' "$watched" | tr '\n' ','), " in *",${num},"*) continue ;; esac
    key=$(ticket_of "$head") || key=""
    if [ -z "$key" ]; then
        echo "# orphan pr $num its branch $head names no ticket"
    else
        case "$listed_tickets" in *",${key},"*) ;; *) echo "# orphan pr $num no listed worker holds $key" ;; esac
    fi
done <<EOF
$rows
EOF

[ "$incomplete" -eq 0 ] || exit 3
exit 0
