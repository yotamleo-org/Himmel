#!/usr/bin/env bash
set -uo pipefail

usage() {
    printf '%s\n' \
        'usage: outside-issue-search.sh --repo <owner/repo> --ticket <KEY> --query <text> [--action new|comment|link] [--limit N]' \
        '       outside-issue-search.sh --check --repo <owner/repo> [--ticket <KEY>] [--max-age <seconds>]' \
        '                               [--need-action new|comment|link [--title <text>] [--need-witness]]' \
        '       outside-issue-search.sh --witness --repo <owner/repo> --ticket <KEY> --sha <upstream HEAD sha>' \
        '                               --command <text> --failure <text>' \
        'A witness is a record of a claim by the session, not proof that the command ran.' \
        'exit: 0 ok | 1 check failed, search failed or witness not recorded | 2 bad usage | 3 hits found, rerun with --action' \
        '      4 (--check) fresh records, none with the needed action' \
        '      5 (--check) a record has the needed action, none shares a keyword with the title' \
        '      6 (--check) the title has no keyword' \
        '      8 (--check) no matching record has a fresh reproduction witness' >&2
    exit 2
}

if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "outside-issue-search.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

keywords() {
    printf '%s\n' "$1" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_\n' ' ' | awk '
        BEGIN { split("the and for with that this from not are can has was but you your", s, " "); for (i in s) stop[s[i]] = 1 }
        { for (i = 1; i <= NF; i++) if (length($i) >= 3 && !($i in stop)) print $i }'
}

placeholder() {
    local s
    s=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr '\n\r\t' '   ' | sed -e 's/^ *//' -e 's/ *$//')
    case "$s" in
        "" | todo | tbd | tbc | n/a | na | none | wip | placeholder | unknown | 'fill in' | 'fill me in') return 0 ;;
        '<'*'>') return 0 ;;
    esac
    case "$s" in *[![:punct:][:space:]]*) return 1 ;; esac
    return 0
}

repo="" ticket="" query="" action="" limit=20 check=0 max_age=86400 need="" title="" have_title=0
witness=0 need_witness=0 sha="" cmd_text="" failure=""
while [ $# -gt 0 ]; do
    case "$1" in
        --repo) repo="${2:-}"; shift 2 || usage ;;
        --ticket) ticket="${2:-}"; shift 2 || usage ;;
        --query) query="${2:-}"; shift 2 || usage ;;
        --action) action="${2:-}"; shift 2 || usage ;;
        --limit) limit="${2:-}"; shift 2 || usage ;;
        --max-age) max_age="${2:-}"; shift 2 || usage ;;
        --need-action) need="${2:-}"; shift 2 || usage ;;
        --title) title="${2:-}"; have_title=1; shift 2 || usage ;;
        --check) check=1; shift ;;
        --witness) witness=1; shift ;;
        --need-witness) need_witness=1; shift ;;
        --sha) sha="${2:-}"; shift 2 || usage ;;
        --command) cmd_text="${2:-}"; shift 2 || usage ;;
        --failure) failure="${2:-}"; shift 2 || usage ;;
        *) usage ;;
    esac
done

case "$repo" in
    */*/* | */ | /* | "" | *[!A-Za-z0-9._/-]*) echo "outside-issue-search: --repo must be <owner>/<repo>" >&2; exit 2 ;;
    */*) ;;
    *) echo "outside-issue-search: --repo must be <owner>/<repo>" >&2; exit 2 ;;
esac
if [ -n "$ticket" ] || [ "$check" -eq 0 ]; then
    case "$ticket" in
        "" | *[!A-Za-z0-9_-]*) echo "outside-issue-search: --ticket must be a ticket key" >&2; exit 2 ;;
    esac
fi
case "$limit" in "" | *[!0-9]*) echo "outside-issue-search: --limit is a whole number" >&2; exit 2 ;; esac
case "$max_age" in "" | *[!0-9]*) echo "outside-issue-search: --max-age is a whole number" >&2; exit 2 ;; esac
case "$action" in "" | new | comment | link) ;; *) echo "outside-issue-search: --action is new, comment or link" >&2; exit 2 ;; esac
case "$need" in "" | new | comment | link) ;; *) echo "outside-issue-search: --need-action is new, comment or link" >&2; exit 2 ;; esac
if [ "$check" -eq 0 ] && { [ -n "$need" ] || [ "$have_title" -eq 1 ]; }; then
    echo "outside-issue-search: --need-action and --title go with --check" >&2; exit 2
fi
if [ "$have_title" -eq 1 ] && [ -z "$need" ]; then
    echo "outside-issue-search: --title needs --need-action" >&2; exit 2
fi

if [ "$need_witness" -eq 1 ] && [ -z "$need" ]; then
    echo "outside-issue-search: --need-witness needs --check --need-action" >&2; exit 2
fi
if [ "$witness" -eq 1 ]; then
    if [ "$check" -eq 1 ] || [ -n "$query$action" ]; then
        echo "outside-issue-search: --witness does not go with --check, --query or --action" >&2; exit 2
    fi
    sha=$(printf '%s' "$sha" | tr '[:upper:]' '[:lower:]')
    case "$sha" in *[!0-9a-f]*) sha="" ;; esac
    [ "${#sha}" -eq 40 ] || { echo "outside-issue-search: --sha must be a full 40-hex commit sha" >&2; exit 2; }
    if placeholder "$cmd_text"; then echo "outside-issue-search: --command is empty or a placeholder" >&2; exit 2; fi
    if placeholder "$failure"; then echo "outside-issue-search: --failure is empty or a placeholder" >&2; exit 2; fi
elif [ -n "$sha$cmd_text$failure" ]; then
    echo "outside-issue-search: --sha, --command and --failure go with --witness" >&2; exit 2
fi

state="${HIMMEL_STATE_DIR:-$HOME/.himmel/state}"
name=$(printf '%s' "${repo/\//__}" | tr '[:upper:]' '[:lower:]')
record="$state/outside-issue-search/$ticket/$name.json"

witness_ok() {
    local w=$1 rid=$3 made wrepo wticket wsha wcmd wfail
    [ -f "$w" ] || { echo "outside-issue-search: no reproduction witness for $repo / $2" >&2; return 1; }
    jq -e . "$w" >/dev/null 2>&1 || { echo "outside-issue-search: malformed reproduction witness $w" >&2; return 1; }
    made=$(jq -r '.created_epoch // empty' "$w" 2>/dev/null)
    wrepo=$(jq -r '.repo // empty' "$w" 2>/dev/null | tr '[:upper:]' '[:lower:]')
    wticket=$(jq -r '.ticket // empty' "$w" 2>/dev/null)
    wsha=$(jq -r '.sha // empty' "$w" 2>/dev/null)
    wcmd=$(jq -r '.command // empty' "$w" 2>/dev/null)
    wfail=$(jq -r '.failure // empty' "$w" 2>/dev/null)
    case "$made" in "" | *[!0-9]*) made="" ;; esac
    case "$wsha" in *[!0-9a-f]*) wsha="" ;; esac
    if [ -z "$made" ] || [ "${#wsha}" -ne 40 ] || [ "$wticket" != "$2" ] || placeholder "$wcmd" || placeholder "$wfail"; then
        echo "outside-issue-search: malformed reproduction witness $w" >&2; return 1
    fi
    if [ "$wrepo" != "$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')" ]; then
        echo "outside-issue-search: reproduction witness $w is for another repo" >&2; return 1
    fi
    if [ -z "$rid" ] || [ "$(jq -r '.search_id // empty' "$w" 2>/dev/null)" != "$rid" ]; then
        echo "outside-issue-search: reproduction witness $w is for another search: record it again after the search" >&2; return 1
    fi
    if [ $((now - made)) -lt 0 ]; then
        echo "outside-issue-search: reproduction witness for $repo / $2 is dated in the future" >&2; return 1
    fi
    if [ $((now - made)) -gt "$max_age" ]; then
        echo "outside-issue-search: reproduction witness for $repo / $2 is $((now - made))s old (max ${max_age}s)" >&2; return 1
    fi
}

if [ "$check" -eq 1 ]; then
    tkw=""
    if [ "$have_title" -eq 1 ]; then
        tkw=$(keywords "$title")
        [ -n "$tkw" ] || { echo "outside-issue-search: the title has no keyword" >&2; exit 6; }
    fi
    if [ -n "$ticket" ]; then
        files="$record"
    else
        files=$(compgen -G "$state/outside-issue-search/*/$name.json" || true)
    fi
    now=$(date +%s)
    nfresh=0 hit="" newest_epoch=-1 newest_action="" have_need=0 unwitnessed=""
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        [ -f "$f" ] || { echo "outside-issue-search: no record for $repo / ${ticket:-any ticket}" >&2; continue; }
        rec=$(cat "$f" 2>/dev/null) # swallow-ok: an unreadable record is reported on the next test
        made=$(jq -r '.created_epoch // empty' <<<"$rec" 2>/dev/null) || made=""
        case "$made" in "" | *[!0-9]*) echo "outside-issue-search: unreadable record $f" >&2; continue ;; esac
        age=$((now - made))
        if [ "$age" -lt 0 ]; then
            echo "outside-issue-search: record for $repo / ${ticket:-any ticket} is dated in the future" >&2
            continue
        fi
        if [ "$age" -gt "$max_age" ]; then
            echo "outside-issue-search: record for $repo / ${ticket:-any ticket} is ${age}s old (max ${max_age}s)" >&2
            continue
        fi
        nfresh=$((nfresh + 1))
        got=$(jq -r '.action // empty' <<<"$rec" 2>/dev/null)
        if [ "$made" -gt "$newest_epoch" ]; then newest_epoch=$made; newest_action=$got; fi
        if [ -z "$need" ]; then
            [ -n "$hit" ] || hit=$f
            continue
        fi
        [ "$got" = "$need" ] || continue
        have_need=1
        [ -z "$hit" ] || continue
        if [ "$have_title" -eq 1 ]; then
            qkw=$(keywords "$(jq -r '.query // empty' <<<"$rec" 2>/dev/null)")
            [ -n "$qkw" ] && [ -n "$(comm -12 <(printf '%s\n' "$tkw" | sort -u) <(printf '%s\n' "$qkw" | sort -u))" ] || continue
        fi
        if [ "$need_witness" -eq 1 ]; then
            t=${f%/*}
            t=${t##*/}
            if ! witness_ok "${f%.json}.witness" "$t" "$(jq -r '.id // empty' <<<"$rec" 2>/dev/null)"; then unwitnessed=$t; continue; fi
        fi
        hit=$f
    done <<<"$files"
    [ "$nfresh" -gt 0 ] || exit 1
    if [ -n "$hit" ]; then echo "$hit"; exit 0; fi
    if [ -n "$unwitnessed" ]; then
        echo "ticket=$unwitnessed" >&2
        exit 8
    fi
    if [ "$have_need" -eq 1 ]; then
        echo "outside-issue-search: no fresh $need record for $repo shares a keyword with the title" >&2
        exit 5
    fi
    echo "action=$newest_action" >&2
    exit 4
fi

iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }

if [ "$witness" -eq 1 ]; then
    wfile=${record%.json}.witness
    rm -f "$wfile" || { echo "outside-issue-search: cannot remove the previous witness $wfile" >&2; exit 1; }
    rid=$(jq -r '.id // empty' "$record" 2>/dev/null) || rid="" # swallow-ok: no record leaves an empty id, refused on the next line
    [ -n "$rid" ] || { echo "outside-issue-search: no search record for $repo / $ticket: run the search first" >&2; exit 1; }
    head_sha=$(gh api --hostname github.com "repos/$repo/commits/HEAD" --jq .sha) || {
        echo "outside-issue-search: cannot read the HEAD of $repo from GitHub" >&2; exit 1; }
    if [ "$head_sha" != "$sha" ]; then
        echo "outside-issue-search: $sha is not the default-branch HEAD of $repo (HEAD is $head_sha): reproduce on HEAD first" >&2
        exit 1
    fi
    mkdir -p "$(dirname "$wfile")" || exit 1
    now=$(date +%s)
    # shellcheck source=scripts/lib/prim.sh
    . "$(dirname "${BASH_SOURCE[0]}")/prim.sh" || exit 1
    jq -n --arg repo "$repo" --arg ticket "$ticket" --arg sha "$sha" --arg command "$cmd_text" --arg failure "$failure" \
        --arg search_id "$rid" --arg at "$(iso "$now")" --argjson epoch "$now" \
        '{repo:$repo, ticket:$ticket, search_id:$search_id, sha:$sha, command:$command, failure:$failure, created_at:$at, created_epoch:$epoch}' \
        | atomic_write "$wfile" || exit 1
    echo "outside-issue-search: recorded reproduction claim for $repo at $sha in $wfile"
    exit 0
fi

[ -n "$query" ] || usage

rm -f "$record" "${record%.json}.witness" || { echo "outside-issue-search: cannot remove the previous record $record" >&2; exit 1; }

pairs=$(keywords "$query" | awk '{ w[++n] = $0 } END { for (i = 1; i < n && i <= 7; i++) print w[i] " " w[i + 1] }')
variants=$(printf '%s\n%s\n' "$query" "$pairs" | awk 'NF && !seen[$0]++' | head -8)

fields="number,title,state,url"
all="[]"
while IFS= read -r q; do
    for kind in issue pr; do
        out=$(gh search "${kind}s" --repo "$repo" --limit "$limit" --json "$fields" -- "$q") || {
            echo "outside-issue-search: gh search ${kind}s failed" >&2; exit 1; }
        all=$(jq -n --argjson a "$all" --argjson o "$out" --arg k "$kind" '$a + [$o[] | . + {kind:$k, w:(1 / ($o | length))}]') || {
            echo "outside-issue-search: unreadable gh output" >&2; exit 1; }
    done
done <<<"$variants"

hits=$(jq 'group_by([.kind, .number]) | map(.[0] + {matched: length, score: (map(.w) | add * 100 | round / 100)})
    | sort_by(-.score, -.number) | .[:15] | map({kind, number, title, state, url, matched, score})' <<<"$all") || {
    echo "outside-issue-search: unreadable gh output" >&2; exit 1; }
count=$(jq 'length' <<<"$hits")

echo "outside-issue-search: $count hit(s) in $repo for: $query"
jq -r '.[] | "  [\(.kind) #\(.number) \(.state) x\(.matched) s\(.score)] \(.title)  \(.url)"' <<<"$hits"

if [ -z "$action" ]; then
    if [ "$count" -eq 0 ]; then
        action=new
    else
        echo "outside-issue-search: hits found; rerun with --action comment|link (or new) to record the choice" >&2
        exit 3
    fi
fi

mkdir -p "$(dirname "$record")" || exit 1
now=$(date +%s)
# shellcheck source=scripts/lib/prim.sh
. "$(dirname "${BASH_SOURCE[0]}")/prim.sh" || exit 1
id=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
[ "${#id}" -eq 32 ] || { echo "outside-issue-search: cannot make a record id" >&2; exit 1; }
jq -n --arg id "$id" --arg repo "$repo" --arg ticket "$ticket" --arg query "$query" --arg action "$action" \
    --argjson hits "$hits" --arg at "$(iso "$now")" \
    --argjson epoch "$now" \
    '{id:$id, repo:$repo, ticket:$ticket, query:$query, hits:$hits, action:$action, created_at:$at, created_epoch:$epoch}' \
    | atomic_write "$record" || exit 1
echo "outside-issue-search: recorded action=$action in $record"
