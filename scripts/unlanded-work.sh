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
                    (objects only, no ref written).
  -h, --help       This message.

Read-only and advisory: always exits 0 unless the command line itself is bad
(exit 2) or --health found an alarm (exit 1). Never touches a worktree, never
deletes a branch. When in doubt (e.g. a deleted common line re-added elsewhere
or separate commits editing the same line), patch-id checks fail safe and
classify the branch as not landed.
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

reverse_applies() {
    printf '%s\n' "$1" | GIT_INDEX_FILE="$idx" git apply --cached --check -R - >/dev/null 2>&1
}
forward_applies() {
    printf '%s\n' "$1" | GIT_INDEX_FILE="$idx" git apply --cached --check - >/dev/null 2>&1
}

commit_still_live() {
    local sha="$1" inv_pid="$2"
    shift 2
    local diff_file="$work_dir/csl.diff" del_file="$work_dir/csl.del" add_file="$work_dir/csl.add"
    local rev_hit empty_diff added_n=0 deleted_n=0 blamed_n=0 f n
    rev_hit="$(git log "${sha}..${BASE}" --grep="This reverts commit ${sha}" --format=%H -1 2>/dev/null)" || return 1
    [ -n "$rev_hit" ] && return 1
    if [ -n "$inv_pid" ]; then
        git --literal-pathspecs log --no-merges -p "${sha}..${BASE}" -- "$@" > "$work_dir/csl.log" 2>/dev/null || return 1
        git patch-id --verbatim < "$work_dir/csl.log" 2>/dev/null \
            | awk -v p="$inv_pid" '$1==p {found=1; exit} END {exit !found}' && return 1
    fi
    git --literal-pathspecs show --format= -p -U0 "$sha" -- "$@" > "$diff_file" 2>/dev/null || return 1
    grep -qE '^(old|new) mode ' "$diff_file" && return 1
    added_n="$(awk '/^\+/ && !/^\+\+\+ / {c++} END {print c+0}' "$diff_file")"
    deleted_n="$(awk '/^-/ && !/^--- / {c++} END {print c+0}' "$diff_file")"
    if [ "$added_n" -eq 0 ] && [ "$deleted_n" -eq 0 ]; then
        empty_diff="$(git --literal-pathspecs diff "${sha}..${BASE}" -- "$@" 2>/dev/null)" || return 1
        [ -z "$empty_diff" ] || return 1
        return 0
    fi
    if [ "$added_n" -gt 0 ]; then
        for f in "$@"; do
            git cat-file -e "${BASE}:${f}" 2>/dev/null || continue
            git --literal-pathspecs blame --line-porcelain "$BASE" -- "$f" > "$work_dir/csl.blame" 2>/dev/null || return 1
            n="$(grep -c "^${sha} " "$work_dir/csl.blame" || true)"
            blamed_n=$((blamed_n + n))
        done
        [ "$blamed_n" -eq "$added_n" ] || return 1
    fi
    if [ "$deleted_n" -gt 0 ]; then
        awk '/^-/ && !/^--- / {print substr($0, 2)}' "$diff_file" > "$del_file"
        git --literal-pathspecs diff -U0 "${sha}..${BASE}" -- "$@" > "$work_dir/csl.d1" 2>/dev/null || return 1
        git --literal-pathspecs log --no-merges -p -U0 "${sha}..${BASE}" -- "$@" > "$work_dir/csl.d2" 2>/dev/null || return 1
        awk '/^\+/ && !/^\+\+\+ / {print substr($0, 2)}' "$work_dir/csl.d1" "$work_dir/csl.d2" > "$add_file"
        if [ -s "$add_file" ] && awk 'NR==FNR {d[$0]=1; next} ($0 in d) {found=1; exit} END {exit !found}' "$del_file" "$add_file"; then
            return 1
        fi
    fi
    return 0
}

patch_id_landed() {
    local branch="$1" mb f branch_pid inv_pid all_ok has_commit c cpid cinv match_sha
    local -a files=() c_files=()
    PATCH_ID_EVIDENCE=""
    mb="$(git merge-base "$BASE" "$branch" 2>/dev/null)" || return 1
    git diff --numstat "${mb}..${branch}" 2>/dev/null | grep -q $'^-\t-\t' && return 1
    while IFS= read -r -d '' f; do
        [ -n "$f" ] && files+=("$f")
    done < <(git -c core.quotePath=false diff --name-only -z "${mb}..${branch}" 2>/dev/null)
    [ "${#files[@]}" -gt 0 ] || return 1

    local main_pids="$work_dir/main_pids"
    : > "$main_pids"
    git --literal-pathspecs log --no-merges -p "${mb}..${BASE}" -- "${files[@]}" 2>/dev/null | git patch-id --verbatim 2>/dev/null > "$main_pids" || true

    branch_pid="$(git diff "${mb}..${branch}" 2>/dev/null | git patch-id --verbatim 2>/dev/null | awk '{print $1; exit}')"
    inv_pid="$(git diff "${branch}..${mb}" 2>/dev/null | git patch-id --verbatim 2>/dev/null | awk '{print $1; exit}')"
    if [ -n "$branch_pid" ]; then
        match_sha="$(awk -v p="$branch_pid" '$1==p {print $2; exit}' "$main_pids")"
        if [ -n "$match_sha" ] && commit_still_live "$match_sha" "$inv_pid" "${files[@]}"; then
            PATCH_ID_EVIDENCE="patch-id matches commit ${match_sha:0:9} on $BASE_BARE"
            return 0
        fi
    fi

    [ "$(git rev-list --merges --count "${mb}..${branch}" 2>/dev/null)" = "0" ] || return 1

    all_ok=1; has_commit=0
    while IFS= read -r c; do
        [ -n "$c" ] || continue
        git diff-tree --no-commit-id --numstat --root -r "$c" 2>/dev/null | grep -q $'^-\t-\t' && { all_ok=0; break; }
        cpid="$(git diff-tree -p --root "$c" 2>/dev/null | git patch-id --verbatim 2>/dev/null | awk '{print $1; exit}')"
        [ -n "$cpid" ] || continue
        has_commit=1
        c_files=()
        while IFS= read -r -d '' f; do
            [ -n "$f" ] && c_files+=("$f")
        done < <(git -c core.quotePath=false diff-tree --no-commit-id --name-only -r --root -z "$c" 2>/dev/null)
        cinv="$(git diff "${c}" "${c}^" 2>/dev/null | git patch-id --verbatim 2>/dev/null | awk '{print $1; exit}')"
        match_sha="$(awk -v p="$cpid" '$1==p {print $2; exit}' "$main_pids")"
        if [ -n "$match_sha" ] && [ "${#c_files[@]}" -gt 0 ] && commit_still_live "$match_sha" "$cinv" "${c_files[@]}"; then
            continue
        fi
        all_ok=0; break
    done < <(git rev-list --no-merges "${mb}..${branch}" 2>/dev/null)
    if [ "$has_commit" -eq 1 ] && [ "$all_ok" -eq 1 ]; then
        PATCH_ID_EVIDENCE="commit patch-ids match landed work on $BASE_BARE"
        return 0
    fi
    return 1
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

worktree_for_branch() {
    local b="$1" i
    for i in "${!WT_BRANCHES[@]}"; do
        [ "${WT_BRANCHES[$i]}" = "$b" ] && { printf '%s' "${WT_PATHS[$i]}"; return 0; }
    done
    printf ''
}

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
              | {headRefName, number, state, headRefOid, baseRefName}] end' >> "$cache_file" 2>/dev/null
}

forge_load() {
    local n="${#PAIR_N[@]}" lo=0 hi bs="${FORGE_BATCH:-100}"
    case "$bs" in ''|*[!0-9]*) bs=100 ;; *) bs=$((10#$bs)); [ "$bs" -gt 0 ] || bs=100 ;; esac
    : > "$cache_file"
    while [ "$lo" -lt "$n" ]; do
        hi=$((lo + bs - 1)); [ "$hi" -lt "$n" ] || hi=$((n - 1))
        forge_run_batch "$lo" "$hi" || return 1
        lo=$((hi + 1))
    done
    FORGE_CACHE="$(jq -s -c 'add // [] | unique_by(.number)' "$cache_file" 2>/dev/null)" || return 1
    printf '%s' "$FORGE_CACHE" | jq -e 'type=="array"' >/dev/null 2>&1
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
        n_pairs="${#PAIR_N[@]}"
        k=0
        while [ "$k" -lt "$n_pairs" ]; do
            printf '%s\t%s\n' "${PAIR_N[k]}" "${PAIR_T[k]}"
            k=$((k + 1))
        done > "$pairs_file"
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

MH_OID=(); MH_NUM=()
while read -r _o _n; do
    [ -n "$_o" ] || continue
    MH_OID+=("$_o"); MH_NUM+=("$_n")
done <<EOF
$MERGED_HEADS
EOF

tip_in_heads() {
    local k
    [ "$(for ((k = $2; k <= $3; k++)); do printf '^%s\n' "${MH_OID[k]}"; done | git rev-list --count --stdin "$1" 2>/dev/null)" = 0 ]
}

forge_tip_lookup() {
    local lo=0 hi=$(( ${#MH_OID[@]} - 1 )) mid
    [ "$hi" -ge 0 ] || return 0
    tip_in_heads "$1" "$lo" "$hi" || return 0
    while [ "$lo" -lt "$hi" ]; do
        mid=$(( (lo + hi) / 2 ))
        if tip_in_heads "$1" "$lo" "$mid"; then hi=$mid; else lo=$((mid + 1)); fi
    done
    printf 'TIPMERGED\t%s\n' "${MH_NUM[lo]}"
}

forge_lookup() {
    local row
    [ "$FORGE_OK" = 1 ] || return 0
    row="$(awk -F'\t' -v b="$1" '($1 "")==(b "") && $3=="OPEN" {print "OPEN\t" $4; exit}' "$lookup_file")"
    [ -n "$row" ] || row="$(awk -F'\t' -v b="$1" -v t="$2" '($1 "")==(b "") && $2==t && $3=="MERGED" {print "MERGED\t" $4; exit}' "$lookup_file")"
    if [ -n "$row" ]; then printf '%s\n' "$row"; return 0; fi
    row="$(forge_tip_lookup "$2")"
    if [ -n "$row" ]; then printf '%s\n' "$row"; return 0; fi
    awk -F'\t' -v b="$1" -v t="$2" '($1 "")==(b "") && $2==t && $3=="CLOSED" {print "CLOSED\t" $4; exit}' "$lookup_file"
}

diff_failure_cause() {
    local first
    if ! git merge-base "$BASE" "$1" >/dev/null 2>&1; then
        printf 'no merge base with %s — unrelated history' "$BASE"
        return 0
    fi
    first="$(head -1 "$err_file" 2>/dev/null)"
    printf 'git diff failed (rc=%s)%s' "$2" "${first:+: $first}"
}

now="$(date +%s)"

while IFS= read -r branch; do
    [ -n "$branch" ] || continue

    if ! ahead="$(git rev-list --count "${BASE}..${branch}" 2>/dev/null)"; then
        printf 'SWEEP-ERROR %s git rev-list failed against %s — branch not classified\n' "$branch" "$BASE" >> "$health_file"
        continue
    fi
    case "$ahead" in ''|*[!0-9]*) ahead=0 ;; esac
    [ "$ahead" -gt 0 ] || continue

    tip="$(git rev-parse "refs/heads/$branch" 2>/dev/null)" || tip=""

    committed="$(git show -s --format=%ct "$branch" 2>/dev/null)" || committed=""
    age_hours=0
    case "$committed" in
        ''|*[!0-9]*) ;;
        *) age_hours=$(( (now - committed) / 3600 )); [ "$age_hours" -ge 0 ] || age_hours=0 ;;
    esac

    key="$(printf '%s' "$branch" | grep -oiE '(himmel|luna|salus)-[0-9]+' | head -1 | tr '[:lower:]' '[:upper:]')"
    key_sha=""
    if [ -n "$key" ]; then
        key_sha="$(git log "$BASE" --grep="\[$key\]" -E --format=%h -1 2>/dev/null)"
    fi

    class=""; evidence=""; aged=0; closed_pr=""; delta_rc=0

    forge_row="$(forge_lookup "$branch" "$tip")"
    case "$forge_row" in
        OPEN*)   class="ACTIVE";           evidence="open PR #${forge_row#OPEN$'\t'}" ;;
        MERGED*) class="LANDED-ELSEWHERE"; evidence="merged PR #${forge_row#MERGED$'\t'}" ;;
        TIPMERGED*) class="LANDED-ELSEWHERE"; evidence="merged PR #${forge_row#TIPMERGED$'\t'} (ref tip is at or behind the PR head)" ;;
        CLOSED*) closed_pr="${forge_row#CLOSED$'\t'}" ;;
    esac

    if [ -z "$class" ] && [[ $branch =~ ^claude/backup-[0-9]+-lq-[0-9]{8}T[0-9]{6}Z- ]]; then
        class="FIXTURE"; evidence="lane-quality fixture branch, never meant to land"
    fi

    if [ -z "$class" ]; then
        delta="$(git diff --binary "${BASE}...${branch}" 2>"$err_file")" || delta_rc=$?
        if [ "$delta_rc" -ne 0 ]; then
            class="UNLANDED-LIVE"
            cause="$(diff_failure_cause "$branch" "$delta_rc")"
            evidence="$cause; could not compute a delta"
            printf 'SWEEP-ERROR %s %s\n' "$branch" "$cause" >> "$health_file"
        elif [ -z "$delta" ] || reverse_applies "$delta"; then
            class="LANDED-ELSEWHERE"
            evidence="content already on main"
        elif forward_applies "$delta"; then
            class="UNLANDED-LIVE"
            if [ -n "$key_sha" ]; then
                evidence="partial: $key on main as $key_sha"
            fi
            [ "$age_hours" -gt "$AGE_THRESHOLD" ] && aged=1
        elif patch_id_landed "$branch"; then
            class="LANDED-ELSEWHERE"
            evidence="$PATCH_ID_EVIDENCE"
        else
            if [ -n "$key_sha" ]; then
                missing_files="$(comm -23 \
                    <(git diff --name-only "${BASE}...${branch}" 2>/dev/null | sort -u) \
                    <(git log "$BASE" --grep="\[$key\]" -E --name-only --format= 2>/dev/null | sort -u) \
                    | head -3 | paste -sd, -)"
                if [ -n "$missing_files" ]; then
                    class="UNLANDED-LIVE"
                    evidence="partial: $key on main as $key_sha but no [$key] commit there touches $missing_files"
                    [ "$age_hours" -gt "$AGE_THRESHOLD" ] && aged=1
                else
                    class="LANDED-ELSEWHERE"
                    evidence="$key landed on main as $key_sha; delta no longer applies"
                fi
            else
                class="STALE"
                evidence="delta conflicts with main; no ${key:-ticket} commit on main"
            fi
        fi
    fi

    if [ -n "$closed_pr" ] && [ "$delta_rc" -eq 0 ] && { [ "$class" = "UNLANDED-LIVE" ] || [ "$class" = "STALE" ]; }; then
        class="SUPERSEDED"; aged=0
        evidence="head of closed PR #${closed_pr}, never merged"
    fi

    wt="$(worktree_for_branch "$branch")"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$class" "$branch" "$ahead" "$age_hours" "$aged" "$evidence" "$wt" >> "$rows_file"
done < <(git for-each-ref --format='%(refname:short)' refs/heads/)

lost_scan() {
    local label="$1" name="$2" tip="$3" info n oid k d
    local healthy=0 best_k="" best_n="" unknown_n="" base_ahead
    info="$(printf '%s' "$FORGE_CACHE" | jq -r --arg b "$name" --arg base "$BASE_BARE" '
        if any(.[]; .headRefName==$b and .state=="OPEN") then "OPEN"
        else (.[] | select(.headRefName==$b and .state=="MERGED" and .baseRefName==$base)
              | "\(.number) \(.headRefOid // "")") end' 2>/dev/null)" || return 0
    [ -n "$info" ] || return 0
    case "$info" in OPEN*) return 0 ;; esac
    while read -r n oid; do
        [ -n "$n" ] || continue
        if [ "$oid" = "$tip" ]; then healthy=1; break; fi
        if [ -n "$oid" ] && git cat-file -e "${oid}^{commit}" 2>/dev/null; then
            k="$(git rev-list --count "$tip" "^$oid" "^$BASE" 2>/dev/null)" || k=""
            case "$k" in ''|*[!0-9]*) unknown_n="$n"; continue ;; esac
            if [ "$k" -eq 0 ]; then healthy=1; break; fi
            d="$(git diff --binary "$oid" "$tip" 2>/dev/null)" || d="x"
            if [ -z "$d" ] || { [ "$d" != "x" ] && reverse_applies "$d"; }; then healthy=1; break; fi
            if [ -z "$best_k" ] || [ "$k" -lt "$best_k" ]; then best_k="$k"; best_n="$n"; fi
        else
            unknown_n="$n"
        fi
    done <<EOF
$info
EOF
    [ "$healthy" = 1 ] && return 0
    if [ -n "$best_k" ]; then
        printf 'LOST-COMMITS %s pr#%s ahead=%s\n' "$label" "$best_n" "$best_k" >> "$health_file"
    elif [ -n "$unknown_n" ]; then
        base_ahead="$(git rev-list --count "$tip" "^$BASE" 2>/dev/null)" || base_ahead=1
        [ "$base_ahead" = 0 ] && return 0
        printf 'SWEEP-ERROR %s merged PR #%s head is not present locally — cannot tell whether %s commit(s) landed\n' "$label" "$unknown_n" "$base_ahead" >> "$health_file"
    fi
    return 0
}

prefetch_merged_heads() {
    local remote="$1" names oid missing=()
    names="$(git for-each-ref --format='%(refname:lstrip=2)' refs/heads/; git for-each-ref --format='%(refname:lstrip=3)' "refs/remotes/$remote/")"
    while read -r oid; do
        case "$oid" in ''|*[!0-9a-f]*) continue ;; esac
        git cat-file -e "${oid}^{commit}" 2>/dev/null || missing+=("$oid")
    done < <(printf '%s' "$FORGE_CACHE" | jq -r --arg base "$BASE_BARE" --arg names "$names" '
        ($names | split("\n")) as $n
        | .[] | select(.state=="MERGED" and .baseRefName==$base and (.headRefOid // "") != "")
        | select(.headRefName as $h | any($n[]; . == $h)) | .headRefOid' 2>/dev/null | sort -u)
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
        prefetch_merged_heads "$REMOTE_NAME"
        while IFS=$'\t' read -r ref tip; do
            [ -n "$ref" ] || continue
            name="${ref#refs/heads/}"
            [ "$name" = "$BASE_BARE" ] && continue
            lost_scan "$name" "$name" "$tip"
        done < <(git for-each-ref --format='%(refname)%09%(objectname)' refs/heads/)
        while IFS=$'\t' read -r ref tip; do
            [ -n "$ref" ] || continue
            name="${ref#refs/remotes/"$REMOTE_NAME"/}"
            case "$name" in HEAD|"$BASE_BARE") continue ;; esac
            [ "$(git rev-parse -q --verify "refs/heads/$name" 2>/dev/null)" = "$tip" ] && continue
            lost_scan "$REMOTE_NAME/$name" "$name" "$tip"
        done < <(git for-each-ref --format='%(refname)%09%(objectname)' "refs/remotes/$REMOTE_NAME/")
    fi
    if [ -s "$health_file" ]; then cat "$health_file"; exit 1; fi
    exit 0
fi

if [ "$TSV" = 1 ]; then
    if [ -n "$CLASS_FILTER" ]; then
        awk -F'\t' -v c="$CLASS_FILTER" '$1==c' "$rows_file"
    else
        cat "$rows_file"
    fi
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
            [ -n "$wt" ] && printf '    git worktree remove %q\n' "$wt"
            printf '    git branch -D %q\n' "$b"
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

exit 0
