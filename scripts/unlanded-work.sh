#!/usr/bin/env bash
# unlanded-work.sh — find local branches ahead of main that never became a PR
#
# /clean only prunes a worktree whose branch already has a MERGED PR — a
set -uo pipefail

BASE="origin/main"
AGE_THRESHOLD=24
TSV=0
FORGE_ON=1
CLASS_FILTER=""
HEALTH=0

usage() {
    cat <<'EOF'
Usage: unlanded-work.sh [--tsv] [--age-hours N] [--no-forge] [--class CLASS] [--base REF] [--health] [-h|--help]

  --tsv            One row per branch, tab-separated, no header:
                    CLASS  BRANCH  AHEAD  AGE_HOURS  AGED(0|1)  EVIDENCE  WORKTREE_PATH_OR_EMPTY
  --age-hours N    Age threshold in hours for the AGED flag (default 24).
  --no-forge       Skip the gh PR lookup (rules 1/2 never fire; classification
                    falls through to the git-only rules).
  --class CLASS    Only report this class: ACTIVE | LANDED-ELSEWHERE | STALE | SUPERSEDED | FIXTURE | UNLANDED-LIVE.
  --base REF       Compare against REF instead of origin/main.
  --health         Print only alarm lines (LOST-COMMITS / SWEEP-ERROR); empty =
                    healthy. Exit 1 when any alarm was printed. Excludes --tsv
                    and --class. Fetches missing merged PR heads by sha first
                    (objects only, no ref written). Names a branch whose commit
                    or tree cannot be read; does not check anything below the
                    tree: git fsck does.
  -h, --help       This message.

UNLANDED_BUDGET_SECS=N stops the scan after N seconds: --tsv then ends with
the row PARTIAL LOOKED TOTAL, --health with a SWEEP-ERROR that says "partial".
UNLANDED_REMEMBER=1 keeps answers in ~/.himmel/state/unlanded-work: a later run
asks the forge only for what is new, and compares a branch again only when the
base changed a file of that branch or got a commit for its ticket. A scan that
ran out of its budget goes on from there in the next run.

Read-only and advisory: always exits 0 unless the command line itself is bad
(exit 2) or --health found an alarm (exit 1). Never touches a worktree, never
deletes a branch. A patch-id match with a commit on the base is only named as
a probable landing (class STALE); it never yields a drop command. A drop command
is printed only for a merged PR or when merging the branch would change nothing
on the base.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --tsv) TSV=1; shift ;;
        --age-hours)
            [ $# -ge 2 ] || { echo "unlanded-work: --age-hours requires N" >&2; exit 2; }
            case "$2" in ''|*[!0-9]*) echo "unlanded-work: --age-hours must be a non-negative integer, got '$2'" >&2; exit 2 ;; esac
            AGE_THRESHOLD="$2"; shift 2 ;;
        --no-forge) FORGE_ON=0; shift ;;
        --class)
            [ $# -ge 2 ] || { echo "unlanded-work: --class requires a value" >&2; exit 2; }
            case "$2" in
                ACTIVE|LANDED-ELSEWHERE|STALE|SUPERSEDED|FIXTURE|UNLANDED-LIVE) CLASS_FILTER="$2" ;;
                *) echo "unlanded-work: --class must be one of ACTIVE|LANDED-ELSEWHERE|STALE|SUPERSEDED|FIXTURE|UNLANDED-LIVE, got '$2'" >&2; exit 2 ;;
            esac
            shift 2 ;;
        --base)
            [ $# -ge 2 ] || { echo "unlanded-work: --base requires a REF" >&2; exit 2; }
            BASE="$2"; shift 2 ;;
        --health) HEALTH=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unlanded-work: unknown arg '$1'" >&2; exit 2 ;;
    esac
done

if [ "$HEALTH" = 1 ] && { [ "$TSV" = 1 ] || [ -n "$CLASS_FILTER" ]; }; then
    echo "unlanded-work: --health cannot be combined with --tsv or --class" >&2
    exit 2
fi

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$REPO_ROOT" ]; then
    echo "unlanded-work: not inside a git repo — nothing to report" >&2
    [ "$HEALTH" = 1 ] && { echo "SWEEP-ERROR (sweep) not inside a git repo — nothing was checked"; exit 1; }
    exit 0
fi
cd "$REPO_ROOT" || exit 0

if ! git rev-parse --verify -q "${BASE}^{commit}" >/dev/null 2>&1; then
    echo "unlanded-work: base ref '$BASE' does not resolve here (fetch it, or pass --base) — nothing to report" >&2
    [ "$HEALTH" = 1 ] && { echo "SWEEP-ERROR (sweep) base ref '$BASE' does not resolve here — nothing was checked"; exit 1; }
    exit 0
fi

# shellcheck source=lib/prim.sh
if ! { . "$SELF_DIR/lib/prim.sh" && work_dir="$(tmpdir)"; }; then
    echo "unlanded-work: cannot create a work dir — nothing was checked" >&2
    [ "$HEALTH" = 1 ] && { echo "SWEEP-ERROR (sweep) cannot create a work dir — nothing was checked"; exit 1; }
    exit 0
fi
idx="$work_dir/idx"
rows_file="$work_dir/rows"
health_file="$work_dir/health"
err_file="$work_dir/err"
cache_file="$work_dir/cache"
pairs_file="$work_dir/pairs"
lookup_file="$work_dir/lookup"
: > "$rows_file"; : > "$health_file"; : > "$err_file"; : > "$cache_file"; : > "$pairs_file"; : > "$lookup_file"
trap 'rm -rf "$work_dir"' EXIT
GIT_INDEX_FILE="$idx" git read-tree "$BASE" >/dev/null 2>&1 || true

now="$(date +%s)"
BUDGET="${UNLANDED_BUDGET_SECS:-}"
case "$BUDGET" in *[!0-9]*) BUDGET="" ;; esac
over_budget() { [ -n "$BUDGET" ] && [ "$SECONDS" -ge "$((10#$BUDGET))" ]; }
partial=""; looked=0; total=0; SHARDS=4
US=$'\037'

BASE_OID="$(git rev-parse "$BASE^{commit}")"
STORE=""
if [ "${UNLANDED_REMEMBER:-}" = 1 ] && [ -n "${HOME:-}" ] && mkdir -p "$HOME/.himmel/state/unlanded-work" 2>/dev/null; then
    STORE="$HOME/.himmel/state/unlanded-work/$(printf '%s %s' "$(cd "$(git rev-parse --git-common-dir)" && pwd -P)" "$BASE" | cksum | cut -d' ' -f1)"
    [ "$HEALTH" = 0 ] || STORE="$STORE.health"
fi
STORE_MARK="$(cksum < "${BASH_SOURCE[0]}" | tr ' ' -)"

reverse_applies() {
    GIT_INDEX_FILE="$idx" git apply --cached --check -R - < "$1" >/dev/null 2>&1
}
content_on_main() {
    local merged
    merged="$(git merge-tree --write-tree "$BASE" "$1" 2>/dev/null)" || return 1
    [ -n "$merged" ] && [ "$merged" = "$(git rev-parse "$BASE^{tree}" 2>/dev/null)" ]
}
forward_applies() {
    GIT_INDEX_FILE="$idx" git apply --cached --check - < "$1" >/dev/null 2>&1
}

patch_id_search() {
    local branch="$1" f branch_pid
    local -a files=()
    while IFS= read -r -d '' f; do
        [ -n "$f" ] && files+=("$f")
    done < <(git -c core.quotePath=false diff --name-only -z "${mb}..${branch}" 2>/dev/null)
    [ "${#files[@]}" -gt 0 ] || return 1

    local main_pids="$work_dir/main_pids.$shard"
    git --literal-pathspecs log --no-merges -p "${seen:-$mb}..${BASE}" -- "${files[@]}" 2>/dev/null | git patch-id --verbatim 2>/dev/null > "$main_pids" || return 1

    branch_pid="$(git diff "${mb}..${branch}" 2>/dev/null | git patch-id --verbatim 2>/dev/null | awk '{print $1; exit}')"
    [ -n "$branch_pid" ] || return 1
    match_sha="$(awk -v p="$branch_pid" '$1==p {print $2; exit}' "$main_pids")"
    [ -n "$match_sha" ] || match_sha="$old_match"
}

patch_id_landed() {
    local branch="$1" match_sha=""
    PATCH_ID_EVIDENCE=""
    [ -n "$mb" ] || return 1
    if [ -n "$seen" ] && [ "$whole" = 0 ]; then
        match_sha="$old_match"
    elif patch_id_search "$branch"; then
        whole=0
        [ -z "$id" ] || printf '%s\n' "P$US$branch$US$id$US$BASE_OID$US$match_sha" >> "$work_dir/new-seen.$shard"
    fi
    [ -n "$match_sha" ] || return 1
    PATCH_ID_EVIDENCE="patch-id matches commit ${match_sha:0:9} on $BASE_BARE; probably landed there, compare before dropping"
}

WT_PATHS=(); WT_BRANCHES=()
_wt_path=""; _wt_branch=""
_wt_flush() {
    if [ -n "$_wt_path" ]; then WT_PATHS+=("$_wt_path"); WT_BRANCHES+=("$_wt_branch"); fi
    _wt_path=""; _wt_branch=""
}
while IFS= read -r _line; do
    case "$_line" in
        worktree\ *) _wt_flush; _wt_path="${_line#worktree }" ;;
        branch\ refs/heads/*) _wt_branch="${_line#branch refs/heads/}" ;;
        "") _wt_flush ;;
    esac
done < <(git worktree list --porcelain 2>/dev/null)
_wt_flush

for i in "${!WT_BRANCHES[@]}"; do
    [ -z "${WT_BRANCHES[$i]}" ] || printf '%s%s%s\n' "${WT_BRANCHES[$i]}" "$US" "${WT_PATHS[$i]}"
done > "$work_dir/worktrees"

BASE_BARE="$BASE"
REMOTE_NAME="origin"
if git rev-parse --verify -q "refs/remotes/${BASE}" >/dev/null 2>&1; then
    case "$BASE" in */*) BASE_BARE="${BASE#*/}"; REMOTE_NAME="${BASE%%/*}" ;; esac
fi

FORGE_PR_FIELDS='number state headRefOid baseRefName headRefName'
PAIR_N=(); PAIR_T=()

forge_collect_pairs() {
    local name tip
    if [ "$HEALTH" = 1 ]; then
        while IFS=$'\t' read -r name tip; do
            [ -n "$name" ] || continue
            PAIR_N+=("$name"); PAIR_T+=("$tip")
        done < <(git for-each-ref --format='%(refname:lstrip=2)%09%(objectname)' refs/heads/
                 git for-each-ref --format='%(refname:lstrip=3)%09%(objectname)' "refs/remotes/$REMOTE_NAME/")
    else
        while IFS=$'\t' read -r name tip; do
            [ -n "$name" ] || continue
            PAIR_N+=("$name"); PAIR_T+=("$tip")
        done < <(git for-each-ref --no-merged "$BASE" --format='%(refname:lstrip=2)%09%(objectname)' refs/heads/)
    fi
}

forge_run_batch() {
    local lo="$1" hi="$2" i j=0 decl="" sel="" out want=$(($2 - $1 + 1))
    local -a args=(api graphql -F 'owner=:owner' -F 'name=:repo')
    for ((i = lo; i <= hi; i++)); do
        decl="$decl,\$n$j:String!,\$o$j:GitObjectID!"
        sel="$sel b$j:pullRequests(headRefName:\$n$j,first:100,states:[OPEN,CLOSED,MERGED]){pageInfo{hasNextPage} nodes{$FORGE_PR_FIELDS}} t$j:object(oid:\$o$j){...on Commit{associatedPullRequests(first:10){pageInfo{hasNextPage} nodes{$FORGE_PR_FIELDS}}}}"
        args+=(-f "n$j=${PAIR_N[i]}" -f "o$j=${PAIR_T[i]}")
        j=$((j + 1))
    done
    args+=(-f "query=query(\$owner:String!,\$name:String!$decl){repository(owner:\$owner,name:\$name){$sel}}")
    out="$(${tcmd:+"$tcmd" "$FORGE_TIMEOUT"} "$GH_BIN" "${args[@]}" 2>/dev/null)" || return 1
    printf '%s' "$out" | jq -ec --argjson want "$want" '
        if .errors or ((.data.repository | type) != "object")
           or ([.data.repository | to_entries[] | select((.key | startswith("b")) and ((.value.nodes // null) | type) == "array")] | length) != $want
           or any(.data.repository[]?; type == "object" and (.pageInfo.hasNextPage == true or .associatedPullRequests.pageInfo.hasNextPage == true))
        then error("incomplete")
        else [.data.repository[] | objects | (.nodes // .associatedPullRequests.nodes // [])[]
              | {headRefName, number, state, headRefOid, baseRefName}] end' > "$cache_file.$lo" 2>/dev/null || return 1
    : > "$cache_file.$lo.ok"
}

forge_news() {
    local since="$1" after="" out more
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        out="$(${tcmd:+"$tcmd" "$FORGE_TIMEOUT"} "$GH_BIN" api graphql -F 'owner=:owner' -F 'name=:repo' ${after:+-f "after=$after"} \
            -f "query=query(\$owner:String!,\$name:String!,\$after:String){repository(owner:\$owner,name:\$name){pullRequests(first:100,after:\$after,orderBy:{field:UPDATED_AT,direction:DESC}){pageInfo{hasNextPage endCursor} nodes{updatedAt $FORGE_PR_FIELDS}}}}" 2>/dev/null)" || return 1
        printf '%s' "$out" | jq -ec --argjson since "$since" '
            if .errors or ((.data.repository.pullRequests.nodes | type) != "array") then error("incomplete") else .data.repository.pullRequests end
            | [.nodes[] | select((.updatedAt | fromdate) >= $since) | {headRefName, number, state, headRefOid, baseRefName}]' >> "$work_dir/news" 2>/dev/null || return 1
        more="$(printf '%s' "$out" | jq -r --argjson since "$since" '.data.repository.pullRequests
            | if .pageInfo.hasNextPage and ((.nodes | last | .updatedAt | fromdate) >= $since) then .pageInfo.endCursor else "" end')" || return 1
        [ -n "$more" ] || return 0
        after="$more"
    done
    return 2
}

forge_recall() {
    local since rc=0 old="$work_dir/old-prs"
    : > "$work_dir/news"; : > "$work_dir/asked"; : > "$work_dir/known"
    [ -n "$STORE" ] && cp "$STORE.prs" "$old" 2>/dev/null || return 0
    [ "$(head -n 1 "$old")" = "$STORE_MARK" ] || return 0
    since="$(sed -n '2p' "$old")"
    case "$since" in ''|*[!0-9]*) return 0 ;; esac
    forge_news "$since" || rc=$?
    [ "$rc" != 1 ] || return 1
    if [ "$rc" = 2 ]; then : > "$work_dir/news"; return 0; fi
    sed -n '3p' "$old" > "$work_dir/known"
    sed '1,3d' "$old" > "$work_dir/asked"
}

forge_keep() {
    [ -n "$STORE" ] || return 0
    { printf '%s\n%s\n%s\n' "$STORE_MARK" "$((now - 600))" "$FORGE_CACHE" && cat "$work_dir/asked"; } > "$work_dir/new-prs" && atomic_write "$STORE.prs" < "$work_dir/new-prs" || true
}

forge_load() {
    local n lo=0 hi bs="${FORGE_BATCH:-100}" i rc=0 started
    case "$bs" in ''|*[!0-9]*) bs=100 ;; *) bs=$((10#$bs)); [ "$bs" -gt 0 ] || bs=100 ;; esac
    i=0
    while [ "$i" -lt "${#PAIR_N[@]}" ]; do printf '%s\t%s\n' "${PAIR_N[i]}" "${PAIR_T[i]}"; i=$((i + 1)); done > "$pairs_file"
    forge_recall || return 1
    awk 'NR == FNR { now[$0]; next } $0 in now' "$pairs_file" "$work_dir/asked" > "$work_dir/asked.now" && mv "$work_dir/asked.now" "$work_dir/asked"
    PAIR_N=(); PAIR_T=()
    while IFS=$'\t' read -r name tip; do
        PAIR_N+=("$name"); PAIR_T+=("$tip")
    done < <(awk -v asked="$work_dir/asked" 'BEGIN { while ((getline l < asked) > 0) have[l] } !($0 in have)' "$pairs_file")
    n="${#PAIR_N[@]}"
    while [ "$lo" -lt "$n" ]; do
        if [ -n "$STORE" ] && over_budget; then partial=1; break; fi
        started=""
        for i in 1 2 3 4; do
            [ "$lo" -lt "$n" ] || break
            hi=$((lo + bs - 1)); [ "$hi" -lt "$n" ] || hi=$((n - 1))
            forge_run_batch "$lo" "$hi" &
            started="$started $lo:$hi"
            lo=$((hi + 1))
        done
        wait
        for i in $started; do
            if [ ! -f "$cache_file.${i%:*}.ok" ]; then rc=1; continue; fi
            cat "$cache_file.${i%:*}" >> "$cache_file"
            hi="${i#*:}"; i="${i%:*}"
            while [ "$i" -le "$hi" ]; do printf '%s\t%s\n' "${PAIR_N[i]}" "${PAIR_T[i]}"; i=$((i + 1)); done >> "$work_dir/asked"
        done
        [ "$rc" = 0 ] || break
    done
    FORGE_CACHE="$(cat "$work_dir/news" "$cache_file" "$work_dir/known" | jq -s -c 'add // [] | unique_by(.number)' 2>/dev/null)" || return 1
    printf '%s' "$FORGE_CACHE" | jq -e 'type=="array"' >/dev/null 2>&1 || return 1
    forge_keep
    return "$rc"
}

FORGE_OK=0
FORGE_CACHE=""
if [ "$FORGE_ON" = 1 ] && command -v jq >/dev/null 2>&1; then
    GH_BIN="${GH_CMD:-}"
    if [ -z "$GH_BIN" ]; then
        GH_BIN="$SELF_DIR/lib/gh-read.sh"
        [ -x "$GH_BIN" ] || GH_BIN=gh
    fi
    FORGE_TIMEOUT="${UNLANDED_FORGE_TIMEOUT:-30}"
    tcmd=""
    if command -v timeout >/dev/null 2>&1; then tcmd="timeout"
    elif command -v gtimeout >/dev/null 2>&1; then tcmd="gtimeout"
    fi
    forge_collect_pairs
    if forge_load; then
        FORGE_OK=1
        printf '%s' "$FORGE_CACHE" | jq -r --arg base "$BASE_BARE" --rawfile pairs "$pairs_file" '
            . as $c
            | ($pairs | split("\n") | map(select(length > 0) | split("\t")) | map({b: .[0], t: .[1]})) as $p
            | $p[] | . as $x
            | ([$c[] | select(.headRefName == $x.b and .state == "OPEN")][0].number) as $o
            | ([$c[] | select(.headRefName == $x.b and .state == "MERGED" and .headRefOid == $x.t and .baseRefName == $base)][0].number) as $m
            | ([$c[] | select(.headRefName == $x.b and .state == "CLOSED" and .headRefOid == $x.t) | .number] | max) as $cl
            | (if $o then "\($x.b)\t\($x.t)\tOPEN\t\($o)" else empty end),
              (if $m then "\($x.b)\t\($x.t)\tMERGED\t\($m)" else empty end),
              (if $cl then "\($x.b)\t\($x.t)\tCLOSED\t\($cl)" else empty end)' > "$lookup_file" 2>/dev/null || FORGE_OK=0
    fi
    [ "$FORGE_OK" = 1 ] || { FORGE_CACHE=""; : > "$lookup_file"; }
fi

MERGED_HEADS=""
if [ "$FORGE_OK" = 1 ]; then
    _mh="$(printf '%s' "$FORGE_CACHE" | jq -r --arg base "$BASE_BARE" \
        '.[] | select(.state=="MERGED" and .baseRefName==$base and ((.headRefOid // "") | length) > 0) | "\(.headRefOid) \(.number)"' 2>/dev/null)"
    if [ -n "$_mh" ]; then
        _present="$(printf '%s\n' "$_mh" | cut -d' ' -f1 | git cat-file --batch-check='%(objectname) %(objecttype)' 2>/dev/null | awk '$2=="commit"{print $1}')"
        if [ -n "$_present" ]; then
            MERGED_HEADS="$(printf '%s\n' "$_mh" | awk 'NR==FNR{p[$1]=1;next} ($1 in p)' <(printf '%s\n' "$_present") -)"
        fi
    fi
fi

MH_OID=()
while read -r _o _n; do
    [ -n "$_o" ] || continue
    MH_OID+=("$_o")
done <<EOF
$MERGED_HEADS
EOF

forge_rows() {
    awk -F'\t' '
        $3 == "OPEN" && !($1 in open) { open[$1]; print $1 "\t" $2 "\tOPEN\t" $4 }
        $3 == "MERGED" { merged[$1 FS $2]; if (!($1 in open)) print $1 "\t" $2 "\tMERGED\t" $4 }' "$lookup_file" > "$work_dir/forge"
    if [ "${#MH_OID[@]}" -gt 0 ] \
        && { printf '%s\n' "${MH_OID[@]}"; printf '^%s\n' "$BASE_OID"; } | git rev-list --parents --stdin > "$work_dir/parents" 2>/dev/null; then
        printf '%s\n' "$MERGED_HEADS" > "$work_dir/heads"
        awk -v parents="$work_dir/parents" -v heads="$work_dir/heads" -v known="$work_dir/forge" '
            BEGIN {
                while ((getline l < parents) > 0) { c = l; sub(/ .*/, "", c); up[c] = substr(l, length(c) + 2) }
                while ((getline l < heads) > 0) {
                    split(l, h, " "); todo[top = 1] = h[1]
                    while (top > 0) {
                        c = todo[top--]
                        if (!(c in up) || (c in pr)) continue
                        pr[c] = h[2]; n = split(up[c], a, " ")
                        for (i = 1; i <= n; i++) todo[++top] = a[i]
                    }
                }
                while ((getline l < known) > 0) { split(l, f, "\t"); have[f[1]] }
            }
            { split($0, f, "\t"); if (!(f[1] in have) && (f[2] in pr)) print $0 "\tTIPMERGED\t" pr[f[2]] }' "$pairs_file" > "$work_dir/inside"
        cat "$work_dir/inside" >> "$work_dir/forge"
    fi
    awk -F'\t' -v known="$work_dir/forge" 'BEGIN { while ((getline l < known) > 0) { split(l, f, "\t"); have[f[1]] } } $3 == "CLOSED" && !($1 in have)' "$lookup_file" > "$work_dir/closed"
    cat "$work_dir/closed" >> "$work_dir/forge"
}

diff_failure_cause() {
    local first
    if ! git merge-base "$BASE" "$1" >/dev/null 2>&1; then
        printf 'no merge base with %s — unrelated history' "$BASE"
        return 0
    fi
    first="$(head -1 "$err_file.$shard" 2>/dev/null)"
    printf 'git diff failed (rc=%s)%s' "$2" "${first:+: $first}"
}

sorted_branches() {
    local order=--sort=refname list
    [ -z "$BUDGET" ] || order=--sort=committerdate
    if { [ "$HEALTH" = 1 ] || [ -n "$BUDGET" ]; } \
        && list="$(git for-each-ref --no-merged "$BASE" "$order" --format='%(refname:short)' refs/heads/ 2>/dev/null)"; then
        printf '%s\n' "$list"
    else
        git for-each-ref "$order" --format='%(refname:short)' refs/heads/
    fi
}
branches="$(sorted_branches)"
total="$(printf '%s\n' "$branches" | grep -c . || true)"
facts="$work_dir/facts"
git for-each-ref --no-merged "$BASE" --format="%(refname:short)$US%(objectname)$US%(committerdate:unix)$US%(ahead-behind:$BASE)" refs/heads/ > "$facts" 2>/dev/null \
    || git for-each-ref --format="%(refname:short)$US%(objectname)$US$US" refs/heads/ > "$facts" 2>/dev/null || : > "$facts"

if [ -n "$partial" ]; then
    if [ "$HEALTH" = 1 ]; then printf 'SWEEP-ERROR (sweep) partial: looked at 0 of %s\n' "$total"; exit 1; fi
    [ "$TSV" = 1 ] || echo "unlanded-work: the forge lookup ran out of its time budget; the next run goes on from there"
    printf 'PARTIAL 0 %s\n' "$total"
    exit 0
fi

if [ "$HEALTH" = 1 ]; then
    refs="$(git for-each-ref --format='%(objectname) %(refname:short)' refs/heads/)"
    if [ -n "$refs" ]; then
        while read -r branch kinds; do
            case "$kinds" in
                'commit tree') ;;
                'commit '*) printf 'SWEEP-ERROR %s its tree cannot be read — branch not classified\n' "$branch" >> "$health_file" ;;
                *) printf 'SWEEP-ERROR %s its commit cannot be read — branch not classified\n' "$branch" >> "$health_file" ;;
            esac
        done < <(paste -d' ' <(cut -d' ' -f2 <<< "$refs") <(cut -d' ' -f1 <<< "$refs" | sed 'p;s/$/^{tree}/' | git cat-file --batch-check='%(objecttype)' 2>/dev/null | paste -d' ' - -))
    fi
    base_count="$(git rev-list --count "$BASE" 2>/dev/null)" || base_count=""
    awk -F"$US" -v n="$base_count" 'n != "" { split($4, c, " "); if (c[2] != "" && c[2] != n) print $1 }' "$facts" > "$work_dir/sound"
    while IFS=$'\t' read -r sound branch; do
        [ -n "$branch" ] || continue
        if over_budget; then partial=1; break; fi
        looked=$((looked + 1))
        [ "$sound" = 0 ] || continue
        if ! git rev-list --count "${BASE}..${branch}" >/dev/null 2>&1; then
            printf 'SWEEP-ERROR %s git rev-list failed against %s — branch not classified\n' "$branch" "$BASE" >> "$health_file"
        elif ! git merge-base "$BASE" "$branch" >/dev/null 2>&1; then
            printf 'SWEEP-ERROR %s no merge base with %s — unrelated history\n' "$branch" "$BASE" >> "$health_file"
        fi
    done < <(awk -v sound="$work_dir/sound" 'BEGIN { while ((getline l < sound) > 0) ok[l] } { print (($0 in ok) ? 1 : 0) "\t" $0 }' <<< "$branches")
    branches=""
fi

base_log() { git log -m --no-renames --name-only --format='%x01%h%n%B%x02' "$1" 2>/dev/null; }

recall_verdicts() {
    : > "$work_dir/verdicts"; : > "$work_dir/files"
    [ -n "$STORE" ] && cp "$STORE.verdicts" "$work_dir/old-verdicts" 2>/dev/null || return 0
    local mark old
    read -r mark old < "$work_dir/old-verdicts"
    [ "$mark" = "$STORE_MARK" ] && git merge-base --is-ancestor "$old" "$BASE_OID" 2>/dev/null || return 0
    base_log "$old..$BASE_OID" > "$work_dir/moved" || return 0
    awk -F"$US" -v OFS="$US" -v moved="$work_dir/moved" -v verdicts="$work_dir/verdicts" -v files="$work_dir/files" -v seen="$work_dir/seen" -v again="$work_dir/again" '
        function whole(id,   i, n, c) {
            n = split(met[id], c, " ")
            for (i = 1; i <= n; i++) if (hits[id, c[i]] == size[id]) return 1
            return 0
        }
        BEGIN {
            while ((getline l < moved) > 0) {
                if (l ~ /^\001/) { body = 1; commits++; continue }
                if (body) {
                    for (m = l; match(m, /\[[A-Z]+-[0-9]+\]/); m = substr(m, RSTART + RLENGTH)) key[substr(m, RSTART + 1, RLENGTH - 2)]
                    if (l ~ /\002$/) body = 0
                } else if (l != "") touched[l] = touched[l] " " commits
            }
        }
        { id = $2 FS $3 }
        $1 == "F" {
            print > files
            size[id]++
            if ($4 in touched) {
                n = split(touched[$4], c, " ")
                for (i = 1; i <= n; i++) if (!hits[id, c[i]]++) met[id] = met[id] " " c[i]
            }
        }
        $1 == "P" { print > seen }
        $1 == "V" {
            if ((id in met) || ($6 != "" && ($6 in key))) print "G", $2, $3, $7, ($8 || whole(id)) + 0 > again
            else print > verdicts
        }
        $1 == "G" { print "G", $2, $3, $4, ($5 || whole(id)) + 0 > again }' "$work_dir/old-verdicts"
}

keep_verdicts() {
    [ -n "$STORE" ] || return 0
    cat "$work_dir"/new-verdicts.* > "$work_dir/judged" 2>/dev/null
    cat "$work_dir"/new-files.* >> "$work_dir/files" 2>/dev/null
    cat "$work_dir"/new-seen.* >> "$work_dir/seen" 2>/dev/null
    printf '%s %s\n' "$STORE_MARK" "$BASE_OID" > "$work_dir/new-store" \
        && awk -F"$US" -v facts="$facts" -v judged="$work_dir/judged" '
            BEGIN {
                while ((getline < facts) > 0) { split($4, c, " "); here[$1 FS $2 ":" c[1]] }
                while ((getline < judged) > 0) done[$2 FS $3]
            }
            !(($2 FS $3) in here) { next }
            $1 == "G" && (($2 FS $3) in done) { next }
            $1 == "P" { last[$2] = $0; next }
            { print }
            END { for (b in last) print last[b] }' "$work_dir/files" "$work_dir/verdicts" "$work_dir/judged" "$work_dir/again" "$work_dir/seen" >> "$work_dir/new-store" \
        && atomic_write "$STORE.verdicts" < "$work_dir/new-store" || true
}

work_list() {
    awk -F"$US" -v OFS="$US" -v facts="$facts" -v forge="$work_dir/forge" -v verdicts="$work_dir/verdicts" -v again="$work_dir/again" -v seen="$work_dir/seen" -v trees="$work_dir/worktrees" '
        BEGIN {
            while ((getline < facts) > 0) { tip[$1] = $2; ct[$1] = $3; split($4, c, " "); ahead[$1] = c[1] }
            while ((getline < verdicts) > 0) verdict[$2 FS $3] = $4 FS $5
            while ((getline < again) > 0) known[$2 FS $3] = $4 FS $5
            while ((getline < seen) > 0) searched[$2 FS $3] = $4 FS $5
            while ((getline < trees) > 0) if (!($1 in tree)) tree[$1] = $2
            while ((getline l < forge) > 0) { split(l, f, "\t"); pr[f[1]] = f[2] FS f[3] "\t" f[4] }
        }
        $0 != "" {
            key = ""
            if (match(tolower($0), /(himmel|luna|salus)-[0-9]+/)) key = toupper(substr($0, RSTART, RLENGTH))
            split(pr[$0], f, FS)
            id = $0 FS tip[$0] ":" ahead[$0]
            print ++n, $0, tip[$0], ct[$0], ahead[$0], key, (f[1] == tip[$0] || f[2] ~ /^OPEN/ ? f[2] : ""), tree[$0], (id in verdict ? verdict[id] : FS), (id in known ? known[id] : FS), (id in searched ? searched[id] : FS)
        }' <<< "$branches"
}

: > "$work_dir/forge"; : > "$work_dir/keys"; : > "$work_dir/key-files"; : > "$work_dir/verdicts"; : > "$work_dir/files"; : > "$work_dir/seen"; : > "$work_dir/again"
if [ -n "$branches" ]; then
    [ "$FORGE_OK" != 1 ] || forge_rows
    recall_verdicts
    work_list | awk -F"$US" '$7 != "" || $9 != "" { print; next } $11 != "" { known[++m] = $0; next } { rest[++n] = $0 } END { for (i = 1; i <= m; i++) print known[i]; for (i = 1; i <= n; i++) print rest[i] }' > "$work_dir/work"
    if awk -F"$US" '$6 != "" && $7 !~ /^(OPEN|MERGED|TIPMERGED)/ && $9 == "" { found = 1; exit } END { exit !found }' "$work_dir/work"; then
        git log "$BASE" --name-only --format='%x01%h%n%B%x02' 2>/dev/null | awk -v keys="$work_dir/keys" -v files="$work_dir/key-files" '
            /^\001/ { sha = substr($0, 2); split("", has); body = 1; next }
            body {
                for (m = $0; match(m, /\[[A-Z]+-[0-9]+\]/); m = substr(m, RSTART + RLENGTH)) {
                    k = substr(m, RSTART + 1, RLENGTH - 2); has[k]
                    if (!(k in seen)) { seen[k]; print k "\t" sha > keys }
                }
                if (/\002$/) body = 0
                next
            }
            $0 != "" { for (k in has) print k "\t" $0 > files }'
    fi
fi

known_deltas() {
    awk -F"$US" -v shard="$shard" -v shards="$SHARDS" '$1 % shards == shard && $9 == "" && $11 != "" && $7 !~ /^(OPEN|MERGED|TIPMERGED)/ { print $3, $11 }' "$work_dir/work" > "$work_dir/pairs.$shard"
    [ -s "$work_dir/pairs.$shard" ] || return 1
    git diff-tree --stdin -r --raw -p -M --binary < "$work_dir/pairs.$shard" 2>/dev/null | LC_ALL=C awk -v out="$work_dir/delta.$shard." '
        length($0) == 40 && /^[0-9a-f]+$/ { if (file != "") { close(file); close(file ".names") } file = out $0; printf "" > file; body = 0; next }
        /^diff --git / { body = 1 }
        body { print > file; next }
        /^:/ { sub(/.*\t/, ""); print > (file ".names") }' || return 1
    awk -F"$US" -v shard="$shard" -v shards="$SHARDS" -v keys="$work_dir/keys" -v files="$work_dir/key-files" -v names="$work_dir/delta.$shard." -v out="$work_dir/key." '
        BEGIN {
            while ((getline l < keys) > 0) { split(l, a, "\t"); sha[a[1]] = a[2] }
            while ((getline l < files) > 0) has[l]
        }
        $1 % shards == shard && $9 == "" && $11 != "" && ($6 in sha) {
            print sha[$6] > (out $1); close(out $1)
            list = names $3 ".names"
            while ((getline l < list) > 0) if (!(($6 "\t" l) in has)) print $1 "\t" l
            close(list)
        }' "$work_dir/work" | sort -t "$(printf '\t')" -k1,1n -k2 | awk -F'\t' -v out="$work_dir/missing." '
        $1 != seq { if (seq != "") { print list > (out seq); close(out seq) } seq = $1; list = $2; n = 1; next }
        n < 3 { list = list "," $2; n++ }
        END { if (seq != "") print list > (out seq) }'
}

scan_shard() {
local shard="$1" deltas=0 id mb whole
! known_deltas || deltas=1
while IFS="$US" read -r seq branch tip committed ahead key forge_row wt old_class old_evidence known_mb whole seen old_match; do
    [ "$((seq % SHARDS))" = "$shard" ] || continue
    if over_budget; then : > "$work_dir/partial"; break; fi
    printf '.\n' >> "$work_dir/looked.$shard"

    id=""
    if [ -n "$STORE" ] && [ -n "$ahead" ]; then id="$tip:$ahead"; fi
    if [ -z "$ahead" ] && ! ahead="$(git rev-list --count "${BASE}..${branch}" 2>/dev/null)"; then
        printf 'SWEEP-ERROR %s git rev-list failed against %s — branch not classified\n' "$branch" "$BASE" >> "$health_file.$shard"
        continue
    fi
    case "$ahead" in ''|*[!0-9]*) ahead=0 ;; esac
    [ "$ahead" -gt 0 ] || continue

    [ -n "$tip" ] || tip="$(git rev-parse "refs/heads/$branch" 2>/dev/null)" || tip=""
    [ -n "$committed" ] || committed="$(git show -s --format=%ct "$branch" 2>/dev/null)" || committed=""
    age_hours=0
    case "$committed" in
        ''|*[!0-9]*) ;;
        *) age_hours=$(( (now - committed) / 3600 )); [ "$age_hours" -ge 0 ] || age_hours=0 ;;
    esac

    class=""; evidence=""; aged=0; closed_pr=""; delta_rc=0

    case "$forge_row" in
        OPEN*)   class="ACTIVE";           evidence="open PR #${forge_row#OPEN$'\t'}" ;;
        MERGED*) class="LANDED-ELSEWHERE"; evidence="merged PR #${forge_row#MERGED$'\t'}" ;;
        TIPMERGED*) class="LANDED-ELSEWHERE"; evidence="merged PR #${forge_row#TIPMERGED$'\t'} (ref tip is at or behind the PR head)" ;;
        CLOSED*) closed_pr="${forge_row#CLOSED$'\t'}" ;;
    esac

    if [ -z "$class" ] && [[ $branch =~ ^claude/backup-[0-9]+-lq-[0-9]{8}T[0-9]{6}Z- ]]; then
        class="FIXTURE"; evidence="lane-quality fixture branch, never meant to land"
    fi

    if [ -z "$class" ] && [ -n "$old_class" ]; then
        class="$old_class"; evidence="$old_evidence"
        [ "$class" != UNLANDED-LIVE ] || [ "$age_hours" -le "$AGE_THRESHOLD" ] || aged=1
    fi

    if [ -z "$class" ]; then
        key_sha=""; missing_files=""; delta="$work_dir/delta.$shard.$tip"
        mb="$known_mb"; whole="${whole:-0}"
        if [ "$deltas" = 0 ]; then known_mb=""; fi
        if [ -n "$known_mb" ]; then
            [ ! -f "$work_dir/key.$seq" ] || IFS= read -r key_sha < "$work_dir/key.$seq"
            [ ! -f "$work_dir/missing.$seq" ] || IFS= read -r missing_files < "$work_dir/missing.$seq"
        elif [ -n "$key" ]; then
            key_sha="$(awk -F'\t' -v k="$key" '$1 == k { print $2; exit }' "$work_dir/keys")"
        fi
        [ -n "$mb" ] || mb="$(git merge-base "$BASE" "$branch" 2>/dev/null)" || mb=""
        if [ -z "$known_mb" ]; then
            git diff --binary "${BASE}...${branch}" > "$delta" 2>"$err_file.$shard" || delta_rc=$?
        elif [ ! -f "$delta" ]; then
            : > "$delta"
        fi
        if [ "$delta_rc" -ne 0 ]; then
            class="UNLANDED-LIVE"
            cause="$(diff_failure_cause "$branch" "$delta_rc")"
            evidence="$cause; could not compute a delta"
            printf 'SWEEP-ERROR %s %s\n' "$branch" "$cause" >> "$health_file.$shard"
        elif { [ ! -s "$delta" ] || reverse_applies "$delta"; } && content_on_main "$tip"; then
            class="LANDED-ELSEWHERE"
            evidence="content already on main"
        elif forward_applies "$delta"; then
            class="UNLANDED-LIVE"
            if [ -n "$key_sha" ]; then
                evidence="partial: $key on main as $key_sha"
            fi
            [ "$age_hours" -gt "$AGE_THRESHOLD" ] && aged=1
        else
            if [ -n "$key_sha" ]; then
                [ -n "$known_mb" ] || missing_files="$(comm -23 \
                    <(git diff --name-only "${BASE}...${branch}" 2>/dev/null | sort -u) \
                    <(awk -F'\t' -v k="$key" '$1 == k { print $2 }' "$work_dir/key-files" | sort -u) \
                    | head -3 | paste -sd, -)"
                if [ -n "$missing_files" ]; then
                    class="UNLANDED-LIVE"
                    evidence="partial: $key on main as $key_sha but no [$key] commit there touches $missing_files"
                    [ "$age_hours" -gt "$AGE_THRESHOLD" ] && aged=1
                else
                    class="STALE"
                    evidence="$key is on main as $key_sha, but this branch's content is not shown to be on main; look first"
                fi
            else
                class="STALE"
                evidence="delta conflicts with main; no ${key:-ticket} commit on main"
            fi
            if patch_id_landed "$branch"; then class="STALE"; aged=0; evidence="$PATCH_ID_EVIDENCE"; fi
        fi
        [ "$delta_rc" -eq 0 ] || id=""
        if [ -n "$id" ] && [ -z "$known_mb" ]; then
            if git diff --no-renames --name-only "${BASE}...${branch}" > "$work_dir/names.$shard" 2>/dev/null; then
                awk -v OFS="$US" -v b="$branch" -v id="$id" '{ print "F", b, id, $0 }' "$work_dir/names.$shard" >> "$work_dir/new-files.$shard"
            else
                id=""
            fi
        fi
        [ -z "$id" ] || printf '%s\n' "V$US$branch$US$id$US$class$US$evidence$US$key$US$mb$US$whole" >> "$work_dir/new-verdicts.$shard"
    fi

    if [ -n "$closed_pr" ] && [ "$delta_rc" -eq 0 ] && { [ "$class" = "UNLANDED-LIVE" ] || [ "$class" = "STALE" ]; }; then
        class="SUPERSEDED"; aged=0
        evidence="head of closed PR #${closed_pr}, never merged"
    fi

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$seq" "$class" "$branch" "$ahead" "$age_hours" "$aged" "$evidence" "$wt" >> "$rows_file.$shard"
done < "$work_dir/work"
}

if [ -n "$branches" ]; then
    for shard in 0 1 2 3; do scan_shard "$shard" & done
    wait
    [ ! -e "$work_dir/partial" ] || partial=1
    looked="$(cat "$work_dir"/looked.* 2>/dev/null | grep -c . || true)"
    cat "$rows_file".* 2>/dev/null | sort -n | cut -f2- > "$rows_file.all" && mv "$rows_file.all" "$rows_file"
    cat "$health_file".* >> "$health_file" 2>/dev/null
    keep_verdicts
fi

lost_scan() {
    local label="$1" tip="$2" info="$3" pr n oid k d
    local healthy=0 best_k="" best_n="" unknown_n="" base_ahead
    for pr in ${info//,/ }; do
        n="${pr%%:*}"; oid="${pr#*:}"
        if [ -n "$oid" ] && git cat-file -e "${oid}^{commit}" 2>/dev/null; then
            k="$(git rev-list --count "$tip" "^$oid" "^$BASE" 2>/dev/null)" || k=""
            case "$k" in ''|*[!0-9]*) unknown_n="$n"; continue ;; esac
            if [ "$k" -eq 0 ]; then healthy=1; printf '%s\t%s\n' "$tip" "$info" >> "$work_dir/sound-tips.$shard"; break; fi
            d="$work_dir/lost-delta.$shard"
            if git diff --binary "$oid" "$tip" > "$d" 2>/dev/null && { [ ! -s "$d" ] || reverse_applies "$d"; }; then healthy=1; break; fi
            if [ -z "$best_k" ] || [ "$k" -lt "$best_k" ]; then best_k="$k"; best_n="$n"; fi
        else
            unknown_n="$n"
        fi
    done
    [ "$healthy" = 1 ] && return 0
    if [ -n "$best_k" ]; then
        printf '%s LOST-COMMITS %s pr#%s ahead=%s\n' "$seq" "$label" "$best_n" "$best_k"
    elif [ -n "$unknown_n" ]; then
        base_ahead="$(git rev-list --count "$tip" "^$BASE" 2>/dev/null)" || base_ahead=1
        [ "$base_ahead" = 0 ] && return 0
        printf '%s SWEEP-ERROR %s merged PR #%s head is not present locally — cannot tell whether %s commit(s) landed\n' "$seq" "$label" "$unknown_n" "$base_ahead"
    fi
    return 0
}

lost_shard() {
    local shard="$1" seq=0 label tip info
    while IFS=$'\t' read -r label tip info; do
        seq=$((seq + 1))
        [ "$((seq % SHARDS))" = "$shard" ] || continue
        if over_budget; then : > "$work_dir/lost-partial"; break; fi
        printf '.\n' >> "$work_dir/lost-looked.$shard"
        lost_scan "$label" "$tip" "$info"
    done < "$work_dir/picked" > "$work_dir/lost.$shard"
}

keep_sound() {
    [ -n "$STORE" ] || return 0
    printf '%s %s\n' "$STORE_MARK" "$BASE_OID" > "$work_dir/new-sound" \
        && cat "$work_dir"/sound-tips* | awk -F'\t' 'NR == FNR { here[$2 FS $3]; next } $0 in here' "$work_dir/candidates" - >> "$work_dir/new-sound" \
        && atomic_write "$STORE.sound" < "$work_dir/new-sound" || true
}

lost_candidates() {
    git for-each-ref --format='%(refname)%09%(objectname)' refs/heads/ "refs/remotes/$REMOTE_NAME/" > "$work_dir/refs" || return 1
    printf '%s' "$FORGE_CACHE" | jq -r --arg base "$BASE_BARE" --arg remote "$REMOTE_NAME" --rawfile refs "$work_dir/refs" '
        (map(select(.headRefName | type == "string")) | group_by(.headRefName)
            | map({key: .[0].headRefName, value: .}) | from_entries) as $by
        | [$refs | split("\n")[] | select(length > 0) | split("\t") | {ref: .[0], tip: .[1], here: (.[0] | startswith("refs/heads/"))}
            | .name = (if .here then (.ref | ltrimstr("refs/heads/")) else (.ref | ltrimstr("refs/remotes/\($remote)/")) end)] as $all
        | ([$all[] | select(.here) | {key: .name, value: .tip}] | from_entries) as $local
        | [$all[] | select(.name != $base and (.here or (.name != "HEAD" and $local[.name] != .tip)))] as $c
        | "\($c | length)",
          ($c[] | . as $x | ($by[.name] // []) as $prs
            | select(any($prs[]; .state == "OPEN") | not)
            | [$prs[] | select(.state == "MERGED" and .baseRefName == $base)] as $m
            | select(($m | length) > 0 and (any($m[]; .headRefOid == $x.tip) | not))
            | "\(if .here then .name else "\($remote)/\(.name)" end)\t\(.tip)\t\($m | map("\(.number):\(.headRefOid // "")") | join(","))")'
}

prefetch_merged_heads() {
    local remote="$1" oid kind missing=()
    { git for-each-ref --format='%(refname:lstrip=2)' refs/heads/; git for-each-ref --format='%(refname:lstrip=3)' "refs/remotes/$remote/"; } > "$work_dir/names"
    while read -r oid kind; do
        case "$oid" in ''|*[!0-9a-f]*) continue ;; esac
        [ "$kind" = commit ] || missing+=("$oid")
    done < <(printf '%s' "$FORGE_CACHE" | jq -r --arg base "$BASE_BARE" --rawfile names "$work_dir/names" '
        ($names | split("\n") | map({key: ., value: true}) | from_entries) as $n
        | .[] | select(.state=="MERGED" and .baseRefName==$base and (.headRefOid // "") != "")
        | select($n[.headRefName // ""]) | .headRefOid' 2>/dev/null | sort -u | git cat-file --batch-check='%(objectname) %(objecttype)' 2>/dev/null)
    [ "${#missing[@]}" -gt 0 ] || return 0
    if [ -n "$tcmd" ]; then
        GIT_TERMINAL_PROMPT=0 "$tcmd" "${UNLANDED_FETCH_TIMEOUT:-30}" git fetch --quiet --no-tags --no-write-fetch-head "$remote" "${missing[@]}" >/dev/null 2>&1
    else
        GIT_TERMINAL_PROMPT=0 git fetch --quiet --no-tags --no-write-fetch-head "$remote" "${missing[@]}" >/dev/null 2>&1
    fi
    return 0
}

if [ "$HEALTH" = 1 ]; then
    if [ "$FORGE_ON" = 1 ] && [ "$FORGE_OK" != 1 ]; then
        echo "SWEEP-ERROR (forge) PR listing unavailable (gh failed, timed out or jq missing) — LOST-COMMITS check skipped" >> "$health_file"
    elif [ "$FORGE_OK" = 1 ]; then
        over_budget || prefetch_merged_heads "$REMOTE_NAME"
        if candidates="$(lost_candidates)"; then
            refs_total="$(printf '%s\n' "$candidates" | head -n 1)"
            printf '%s\n' "$candidates" | sed '1d' > "$work_dir/candidates"
            : > "$work_dir/sound-tips"
            if [ -n "$STORE" ] && cp "$STORE.sound" "$work_dir/old-sound" 2>/dev/null && read -r mark old < "$work_dir/old-sound" \
                && [ "$mark" = "$STORE_MARK" ] && git merge-base --is-ancestor "$old" "$BASE_OID" 2>/dev/null; then
                sed '1d' "$work_dir/old-sound" > "$work_dir/sound-tips"
            fi
            awk -F'\t' -v sound="$work_dir/sound-tips" 'BEGIN { while ((getline l < sound) > 0) have[l] } $1 != "" && !(($2 FS $3) in have)' "$work_dir/candidates" > "$work_dir/picked"
            left="$(grep -c . "$work_dir/picked" || true)"
            total=$((total + refs_total))
            for shard in 0 1 2 3; do lost_shard "$shard" & done
            wait
            [ ! -e "$work_dir/lost-partial" ] || partial=1
            looked=$((looked + refs_total - left + $(cat "$work_dir"/lost-looked.* 2>/dev/null | grep -c . || true)))
            cat "$work_dir"/lost.[0-3] | sort -n | cut -d' ' -f2- >> "$health_file"
            keep_sound
        else
            echo "SWEEP-ERROR (sweep) the merged PR listing could not be joined to the refs — LOST-COMMITS check skipped" >> "$health_file"
        fi
    fi
    [ -z "$partial" ] || printf 'SWEEP-ERROR (sweep) partial: looked at %s of %s\n' "$looked" "$total" >> "$health_file"
    if [ -s "$health_file" ]; then cat "$health_file"; exit 1; fi
    exit 0
fi

if [ "$TSV" = 1 ]; then
    if [ -n "$CLASS_FILTER" ]; then
        awk -F'\t' -v c="$CLASS_FILTER" '$1==c' "$rows_file"
    else
        cat "$rows_file"
    fi
    [ -z "$partial" ] || printf 'PARTIAL %s %s\n' "$looked" "$total"
    exit 0
fi

n_active=$(awk -F'\t' '$1=="ACTIVE"' "$rows_file" | grep -c . || true)
n_landed=$(awk -F'\t' '$1=="LANDED-ELSEWHERE"' "$rows_file" | grep -c . || true)
n_stale=$(awk -F'\t' '$1=="STALE"' "$rows_file" | grep -c . || true)
n_super=$(awk -F'\t' '$1=="SUPERSEDED"' "$rows_file" | grep -c . || true)
n_fixture=$(awk -F'\t' '$1=="FIXTURE"' "$rows_file" | grep -c . || true)
n_unlanded=$(awk -F'\t' '$1=="UNLANDED-LIVE"' "$rows_file" | grep -c . || true)
n_aged=$(awk -F'\t' '$1=="UNLANDED-LIVE" && $5=="1"' "$rows_file" | grep -c . || true)

echo "unlanded-work: local branches ahead of $BASE"
echo "  ACTIVE=$n_active  LANDED-ELSEWHERE=$n_landed  STALE=$n_stale  SUPERSEDED=$n_super  FIXTURE=$n_fixture  UNLANDED-LIVE=$n_unlanded (aged=$n_aged)"
echo

print_class() {
    local cls="$1" label="$2"
    [ -n "$CLASS_FILTER" ] && [ "$CLASS_FILTER" != "$cls" ] && return 0
    echo "== $label =="
    local hit=0
    while IFS=$'\t' read -r c b ahead age aged ev wt; do
        [ "$c" = "$cls" ] || continue
        hit=1
        local agedtag=""
        [ "$aged" = "1" ] && agedtag=" [AGED]"
        printf '  %s (+%s, age %sh)%s — %s\n' "$b" "$ahead" "$age" "$agedtag" "${ev:-—}"
    done < "$rows_file"
    [ "$hit" = 1 ] || echo "  (none)"
    echo
}

print_class "ACTIVE" "ACTIVE — open PR exists, no action needed"

print_class "LANDED-ELSEWHERE" "LANDED-ELSEWHERE — safe to drop"
if [ -z "$CLASS_FILTER" ] || [ "$CLASS_FILTER" = "LANDED-ELSEWHERE" ]; then
    if [ "$n_landed" -gt 0 ]; then
        echo "  Drop commands:"
        while IFS=$'\t' read -r c b ahead age aged ev wt; do
            [ "$c" = "LANDED-ELSEWHERE" ] || continue
            if [ -n "$wt" ]; then
                printf '    git -C %q status --short --ignored --untracked-files=all\n' "$wt"
                printf '    # Save any files you need. Run cleanup from the parent checkout. Stop on failure.\n'
                printf '    # Refused because the branch was never pushed? Push it, then run cleanup again.\n'
                printf '    # bash scripts/clean.sh --only %q --only-allow-unmerged\n' "$wt"
            else
                printf '    git branch -D %q\n' "$b"
            fi
        done < "$rows_file"
        echo
    fi
fi

print_class "STALE" "STALE — review before dropping"
if [ -z "$CLASS_FILTER" ] || [ "$CLASS_FILTER" = "STALE" ]; then
    if [ "$n_stale" -gt 0 ]; then
        echo "  No ready-to-run destructive command here on purpose: a STALE branch"
        echo "  may carry never-landed work that merely no longer applies against main."
        echo
    fi
fi

print_class "SUPERSEDED" "SUPERSEDED — head of a closed PR, review before dropping"
print_class "FIXTURE" "FIXTURE — lane-quality test branch, never meant to land"

print_class "UNLANDED-LIVE" "UNLANDED-LIVE — active work, never opened as a PR"
[ -z "$partial" ] || printf 'PARTIAL %s %s\n' "$looked" "$total"

exit 0
