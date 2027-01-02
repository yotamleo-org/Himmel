#!/usr/bin/env bash
# Smoke test for scripts/unlanded-work.sh — hermetic: builds a
# throwaway git repo per case, stubs gh via GH_CMD so no test hits the network.
# Usage: bash scripts/test-unlanded-work.sh
KP=HIMMEL
kp=$(printf "%s" "$KP" | tr '[:upper:]' '[:lower:]')
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

REPO_ROOT="$(git rev-parse --show-toplevel)"
. "$REPO_ROOT/scripts/lib/prim.sh" || exit 1
SCRIPT="${UNLANDED_WORK_SCRIPT:-$REPO_ROOT/scripts/unlanded-work.sh}"
[ -f "$SCRIPT" ] || { echo "FAIL: $SCRIPT not found"; exit 1; }

unset UNLANDED_BUDGET_SECS UNLANDED_REMEMBER

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

make_repo() {
    local d="$1"
    mkdir -p "$d"
    git -C "$d" init -q
    git -C "$d" config user.email t@t
    git -C "$d" config user.name t
    printf 'base\n' > "$d/README.md"
    git -C "$d" add README.md
    git -C "$d" commit -q -m "init"
    git -C "$d" branch -M main
    git -C "$d" update-ref refs/remotes/origin/main refs/heads/main
}

commit_dated() {
    local d="$1" hours_ago="$2" f="$3" content="$4" msg="${5:-work: $3}" ts
    ts=$(( $(date +%s) - hours_ago * 3600 ))
    printf '%s\n' "$content" > "$d/$f"
    git -C "$d" add "$f"
    GIT_AUTHOR_DATE="@$ts +0000" GIT_COMMITTER_DATE="@$ts +0000" git -C "$d" commit -q -m "$msg"
}

make_gh_stub() {
    local d="$1"; shift
    mkdir -p "$d"
    local row branch state number sha base
    : > "$d/rows.ndjson"
    for row in "$@"; do
        IFS=: read -r branch state number sha base <<< "$row"
        jq -nc --arg b "$branch" --arg s "$state" --argjson n "$number" --arg o "${sha:-}" --arg base "${base:-main}" \
            '{headRefName:$b,state:$s,number:$n,headRefOid:$o,baseRefName:$base}' >> "$d/rows.ndjson"
    done
    jq -s . "$d/rows.ndjson" > "$d/rows.json"
    echo '[]' > "$d/news.json"
    : > "$d/calls.log"
    : > "$d/assoc.tsv"
    cat > "$d/gh" <<'STUB'
#!/bin/sh
# Answers only `gh api graphql`; every call is logged. $d/mode picks a failure:
# fail (exit 1), ratelimit / partial (GraphQL errors), truncated / truncated-assoc (hasNextPage), garbage.
# A query whose structure does not match its variables is refused like GitHub would.
d=$(dirname "$0")
echo "$1 $2" >> "$d/calls.log"
[ "$1" = api ] && [ "$2" = graphql ] || exit 1
mode=$(cat "$d/mode" 2>/dev/null)
[ "$mode" = fail ] && exit 1
names=""; oids=""; q=""
nl='
'
while [ $# -gt 0 ]; do
    case "$1" in
        -f)
            case "$2" in
                n[0-9]*=*) names="$names$2$nl"; printf '%s\n' "$2" >> "$d/args.log" ;;
                o[0-9]*=*) oids="$oids$2$nl" ;;
                query=*) q="${2#query=}"; printf '%s\n' "$q" >> "$d/query.log" ;;
            esac
            shift 2 ;;
        *) shift ;;
    esac
done
gql_validate() {
    printf '%s\n' "$3" | grep -qF 'query($owner:String!,$name:String!' || return 1
    n=$(printf '%s\n' "$1" | grep -c .); [ "$n" -gt 0 ] || return 1
    [ "$n" = "$(printf '%s\n' "$2" | grep -c .)" ] || return 1
    while IFS= read -r l; do
        [ -n "$l" ] || continue
        k=${l%%=*}; k=${k#n}
        printf '%s\n' "$3" | grep -qF "b$k:pullRequests(headRefName:\$n$k," || return 1
        printf '%s\n' "$3" | grep -qF "t$k:object(oid:\$o$k){" || return 1
        printf '%s\n' "$3" | grep -qF "\$o$k:GitObjectID!" || return 1
        o=$(printf '%s\n' "$2" | grep "^o$k=" | head -1); o=${o#o$k=}
        printf '%s' "$o" | grep -qE '^[0-9a-f]{40}$' || return 1
    done <<GQLEOF
$1
GQLEOF
}
case "$q" in
    *orderBy:*) jq -n --slurpfile rows "$d/news.json" '{data:{repository:{pullRequests:{pageInfo:{hasNextPage:false,endCursor:null},nodes:[$rows[0][] | .updatedAt = (now | todate)]}}}}'; exit ;;
esac
gql_validate "$names" "$oids" "$q" || exit 1
printf '%s\n' "$q" | grep -qF 'associatedPullRequests(first:10){pageInfo{hasNextPage}' || exit 1
case "$mode" in
    ratelimit) echo '{"errors":[{"type":"RATE_LIMITED","message":"API rate limit exceeded"}]}'; exit 0 ;;
    garbage) echo 'not json'; exit 0 ;;
    nulls) echo '{"data":{"repository":{"b0":null}}}'; exit 0 ;;
    empty) echo '{"data":{"repository":{}}}'; exit 0 ;;
esac
jq -n --slurpfile rows "$d/rows.json" --arg names "$names" --arg oids "$oids" --rawfile assoc "$d/assoc.tsv" --arg mode "$mode" '
    $rows[0] as $r
    | ($names | split("\n") | map(select(length > 0) | capture("^n(?<k>[0-9]+)=(?<v>.*)$"))) as $n
    | ($oids | split("\n") | map(select(length > 0) | capture("^o(?<k>[0-9]+)=(?<v>.*)$"))) as $o
    | ($assoc | split("\n") | map(select(length > 0) | split("\t"))) as $a
    | {data: {repository: ([$n[] | . as $x
          | ($o | map(select(.k == $x.k))[0].v) as $sha
          | {key: "b\($x.k)", value: {pageInfo: {hasNextPage: ($mode == "truncated")}, nodes: [$r[] | select(.headRefName == $x.v)]}},
            {key: "t\($x.k)", value: {associatedPullRequests: {pageInfo: {hasNextPage: ($mode == "truncated-assoc")},
                nodes: [$r[] | . as $pr | select($pr.headRefOid == $sha or any($a[]; .[0] == $sha and (.[1] | tonumber) == $pr.number))]}}}] | from_entries)}}
    + (if $mode == "partial" then {errors: [{message: "partial"}]} else {} end)'
STUB
    chmod +x "$d/gh"
}

tsv_row() { printf '%s\n' "$1" | awk -F'\t' -v b="$2" '$2==b'; }

echo "== --help exits 0 =="
out="$(bash "$SCRIPT" --help 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" 'Usage: unlanded-work.sh'; then pass "--help -> rc0"; else fail "--help -> rc=$rc"; fi

echo "== usage errors -> rc 2 =="
bash "$SCRIPT" --unknown-flag >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "unknown flag -> rc2"; else fail "unknown flag -> rc=$rc"; fi
bash "$SCRIPT" --class bogus >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "bad --class -> rc2"; else fail "bad --class -> rc=$rc"; fi
bash "$SCRIPT" --age-hours notanumber >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "bad --age-hours -> rc2"; else fail "bad --age-hours -> rc=$rc"; fi

echo "== unresolvable --base -> still exits 0, advisory =="
t="$(mktemp -d)"; make_repo "$t/repo"
out="$(cd "$t/repo" && bash "$SCRIPT" --base origin/does-not-exist --tsv 2>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass "unresolvable base -> rc0, no rows"; else fail "unresolvable base -> rc=$rc out=$out"; fi
rm -rf "$t"

echo "== branch whose delta reverse-applies -> LANDED-ELSEWHERE =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b feat/reverse-applies
commit_dated "$t/repo" 0 extra.md "reverse-apply me"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 extra.md "reverse-apply me" "landed on main: extra.md"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
row="$(tsv_row "$out" feat/reverse-applies)"
if grepq "$row" '^LANDED-ELSEWHERE' && grepq "$row" -F 'content already on main'; then
    pass "reverse-applies -> LANDED-ELSEWHERE"
else
    fail "reverse-applies -> $row"
fi
rm -rf "$t"

echo "== branch conflicts with main, ticket key ON main -> STALE, no delete command =="
t="$(tmpdir)" || exit 1; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "fix/${kp}-9101-thing"
commit_dated "$t/repo" 0 conflict.md "branch version"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 conflict.md "main version, different content"
git -C "$t/repo" commit -q --amend -m "fix: [${KP}-9101] landed a different way"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
txt="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main 2>&1)"
row="$(tsv_row "$out" "fix/${kp}-9101-thing")"
ev="$(printf '%s' "$row" | cut -f6)"
if grepq "$row" -E '^STALE'$'\t' && grepq "$ev" -F 'look first' && ! grepq "$txt" -F "git branch -D fix/${kp}-9101-thing"; then
    pass "conflict + key-on-main -> STALE with look first, no delete command"
else
    fail "conflict + key-on-main -> row=$row"
fi
rm -rf "$t"

echo "== branch conflicts with main, key on main but landing covers only part of the branch's files -> UNLANDED-LIVE =="
t="$(mktemp -d)" || exit 1; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "fix/${kp}-9103-thing"
commit_dated "$t/repo" 0 conflict.md "branch version"
commit_dated "$t/repo" 0 extra-only-on-branch.md "never landed"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 conflict.md "main version, different content" "fix: [${KP}-9103] first slice only"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
row="$(tsv_row "$out" "fix/${kp}-9103-thing")"
if grepq "$row" '^UNLANDED-LIVE' && grepq "$row" -F 'extra-only-on-branch.md'; then
    pass "conflict + key-on-main covering only part of the delta -> UNLANDED-LIVE"
else
    fail "partial key landing -> $row"
fi
rm -rf "$t"

echo "== branch conflicts with main, ticket key NOT on main -> STALE =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "fix/${kp}-9102-thing"
commit_dated "$t/repo" 0 conflict.md "branch version"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 conflict.md "unrelated main version"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
row="$(tsv_row "$out" "fix/${kp}-9102-thing")"
if grepq "$row" '^STALE' && grepq "$row" -F 'no '"${KP}"'-9102 commit on main'; then
    pass "conflict + no key-on-main -> STALE"
else
    fail "conflict + no key-on-main -> $row"
fi
rm -rf "$t"

echo "== branch applies cleanly, no PR -> UNLANDED-LIVE =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9103-clean"
commit_dated "$t/repo" 0 newfile.md "brand new content"
git -C "$t/repo" checkout -q main
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-9103-clean")"
if grepq "$row" '^UNLANDED-LIVE'; then
    pass "clean apply, no PR -> UNLANDED-LIVE"
else
    fail "clean apply, no PR -> $row"
fi
rm -rf "$t"

echo "== same branch backdated past the threshold -> AGED flag set =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9104-old"
commit_dated "$t/repo" 50 newfile.md "old content"
git -C "$t/repo" checkout -q main
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-9104-old")"
aged="$(printf '%s' "$row" | awk -F'\t' '{print $5}')"
if grepq "$row" '^UNLANDED-LIVE' && [ "$aged" = "1" ]; then
    pass "backdated branch -> AGED=1"
else
    fail "backdated branch -> $row"
fi
rm -rf "$t"

echo "== --age-hours raises the threshold -> same branch no longer AGED =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9105-old2"
commit_dated "$t/repo" 50 newfile.md "old content"
git -C "$t/repo" checkout -q main
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --age-hours 100 --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-9105-old2")"
aged="$(printf '%s' "$row" | awk -F'\t' '{print $5}')"
if grepq "$row" '^UNLANDED-LIVE' && [ "$aged" = "0" ]; then
    pass "--age-hours 100 -> AGED=0 for a 50h-old branch"
else
    fail "--age-hours 100 -> $row"
fi
rm -rf "$t"

echo "== forge: open PR -> ACTIVE =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9106-active"
commit_dated "$t/repo" 0 newfile.md "content"
git -C "$t/repo" checkout -q main
make_gh_stub "$t/stub" "feat/${kp}-9106-active:OPEN:42"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-9106-active")"
if grepq "$row" '^ACTIVE' && grepq "$row" -F 'open PR #42'; then
    pass "forge open PR -> ACTIVE"
else
    fail "forge open PR -> $row"
fi
rm -rf "$t"

echo "== forge: merged PR at the CURRENT tip -> LANDED-ELSEWHERE (even though the delta still conflicts) =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9107-merged"
commit_dated "$t/repo" 0 conflict.md "branch version"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 conflict.md "unrelated main version"
tip9107="$(git -C "$t/repo" rev-parse "feat/${kp}-9107-merged")"
make_gh_stub "$t/stub" "feat/${kp}-9107-merged:MERGED:43:$tip9107"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-9107-merged")"
if grepq "$row" '^LANDED-ELSEWHERE' && grepq "$row" -F 'merged PR #43'; then
    pass "forge merged PR (tip match) -> LANDED-ELSEWHERE"
else
    fail "forge merged PR (tip match) -> $row"
fi
rm -rf "$t"

echo "== forge: merged PR at a STALE (non-current) tip -> NOT LANDED-ELSEWHERE via forge =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9115-stale-tip"
commit_dated "$t/repo" 0 newfile.md "fresh content, never landed"
git -C "$t/repo" checkout -q main
make_gh_stub "$t/stub" "feat/${kp}-9115-stale-tip:MERGED:99:0000000000000000000000000000000000000000"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-9115-stale-tip")"
if grepq "$row" '^UNLANDED-LIVE'; then
    pass "forge merged PR (stale tip) -> falls through to UNLANDED-LIVE, not forge-asserted LANDED-ELSEWHERE"
else
    fail "forge merged PR (stale tip) -> $row"
fi
rm -rf "$t"

echo "== forge: merged PR against a DIFFERENT base branch -> NOT LANDED-ELSEWHERE via forge =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9117-wrong-base"
commit_dated "$t/repo" 0 newfile2.md "fresh content, never landed on main"
git -C "$t/repo" checkout -q main
tip9117="$(git -C "$t/repo" rev-parse "feat/${kp}-9117-wrong-base")"
make_gh_stub "$t/stub" "feat/${kp}-9117-wrong-base:MERGED:100:$tip9117:some-other-branch"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-9117-wrong-base")"
if grepq "$row" '^UNLANDED-LIVE'; then
    pass "forge merged PR (wrong base) -> falls through to UNLANDED-LIVE, not forge-asserted LANDED-ELSEWHERE"
else
    fail "forge merged PR (wrong base) -> $row"
fi
rm -rf "$t"

echo "== forge unavailable (--no-forge) -> classification stays LOUD, no crash, exit 0 =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9108-noforge"
commit_dated "$t/repo" 0 newfile.md "content"
git -C "$t/repo" checkout -q main
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"; rc=$?
row="$(tsv_row "$out" "feat/${kp}-9108-noforge")"
if [ "$rc" -eq 0 ] && grepq "$row" '^UNLANDED-LIVE'; then
    pass "--no-forge -> UNLANDED-LIVE (louder class), rc0"
else
    fail "--no-forge -> rc=$rc; $row"
fi
rm -rf "$t"

echo "== stub gh FAILS -> fail-OPEN: treated as forge-unknown, classes stay LOUD, no crash =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9109-ghfail"
commit_dated "$t/repo" 0 newfile.md "content"
git -C "$t/repo" checkout -q main
mkdir -p "$t/stub"; printf '#!/bin/sh\nexit 1\n' > "$t/stub/gh"; chmod +x "$t/stub/gh"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"; rc=$?
row="$(tsv_row "$out" "feat/${kp}-9109-ghfail")"
if [ "$rc" -eq 0 ] && grepq "$row" '^UNLANDED-LIVE'; then
    pass "gh failure -> fail-open, UNLANDED-LIVE, rc0"
else
    fail "gh failure -> rc=$rc; $row"
fi
rm -rf "$t"

echo "== --tsv column count and ordering =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9110-cols"
commit_dated "$t/repo" 0 newfile.md "content"
git -C "$t/repo" checkout -q main
git -C "$t/repo" worktree add -q "$t/wt-cols" "feat/${kp}-9110-cols"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-9110-cols")"
ncols="$(printf '%s' "$row" | awk -F'\t' '{print NF}')"
cls="$(printf '%s' "$row" | awk -F'\t' '{print $1}')"
branch="$(printf '%s' "$row" | awk -F'\t' '{print $2}')"
wt="$(printf '%s' "$row" | awk -F'\t' '{print $7}')"
if [ "$ncols" -eq 7 ] && [ "$cls" = "UNLANDED-LIVE" ] && [ "$branch" = "feat/${kp}-9110-cols" ] && [ -n "$wt" ]; then
    pass "--tsv: 7 columns, CLASS first, BRANCH second, worktree path populated"
else
    fail "--tsv columns -> ncols=$ncols cls=$cls branch=$branch wt=$wt"
fi
git -C "$t/repo" worktree remove --force "$t/wt-cols" >/dev/null 2>&1 || true
rm -rf "$t"

echo "== --class filters the TSV to one class =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9111-a"
commit_dated "$t/repo" 0 a.md "a"
git -C "$t/repo" checkout -q main
git -C "$t/repo" checkout -q -b "fix/${kp}-9112-b"
commit_dated "$t/repo" 0 b.md "b conflict"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 b.md "unrelated"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --class STALE --tsv 2>&1)"
if grepq "$out" -F "fix/${kp}-9112-b" && ! grepq "$out" -F "feat/${kp}-9111-a"; then
    pass "--class STALE -> only STALE rows"
else
    fail "--class STALE -> $out"
fi
rm -rf "$t"

echo "== human report: LANDED-ELSEWHERE drop commands present, STALE has none =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "glm/${kp}-9113-landed"
commit_dated "$t/repo" 0 same.md "content"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 same.md "content" "landed on main: same.md"
git -C "$t/repo" checkout -q -b "fix/${kp}-9114-stale"
commit_dated "$t/repo" 0 conflict2.md "branch"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 conflict2.md "unrelated"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main 2>&1)"
if grepq "$out" -F "git branch -D glm/${kp}-9113-landed" \
   && grepq "$out" -F 'No ready-to-run destructive command here on purpose'; then
    pass "human report: drop command for LANDED-ELSEWHERE, none for STALE"
else
    fail "human report -> $(printf '%s' "$out" | grep -A2 -E 'LANDED-ELSEWHERE|STALE')"
fi
rm -rf "$t"

echo "== human report: worktree path is shell-safe-quoted (%q) in the drop command (codex-5) =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "glm/${kp}-9116-quoted"
commit_dated "$t/repo" 0 same2.md "content"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 same2.md "content" "landed on main: same2.md"
mkdir -p "$t/with space"
git -C "$t/repo" worktree add -q "$t/with space/wt-quoted" "glm/${kp}-9116-quoted"
actual_wt="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1 | awk -F'\t' '$1=="LANDED-ELSEWHERE"{print $7; exit}')"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main 2>&1)"
expected_q="$(printf '%q' "$actual_wt")"
if [ -n "$actual_wt" ] && grepq "$out" -Fx "    # bash scripts/clean.sh --only $expected_q --only-allow-unmerged" && grepq "$out" -F '\ '; then
    pass "human report: worktree path with a space is shell-safe-quoted (%q) in the printed drop command"
else
    fail "human report worktree quoting -> actual_wt='$actual_wt'; $(printf '%s' "$out" | grep -A2 'LANDED-ELSEWHERE')"
fi
git -C "$t/repo" worktree remove --force "$t/with space/wt-quoted" >/dev/null 2>&1 || true
rm -rf "$t"

echo "== pr<N> review ref at or behind a MERGED PR's head -> LANDED-ELSEWHERE (matched by tip, not name) =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9200-prref"
commit_dated "$t/repo" 0 conflict.md "branch v1" "feat: first"
mid9200="$(git -C "$t/repo" rev-parse HEAD)"
commit_dated "$t/repo" 0 conflict.md "branch v2" "feat: second"
head9200="$(git -C "$t/repo" rev-parse HEAD)"
git -C "$t/repo" branch pr77 "$head9200"
git -C "$t/repo" branch pr78 "$mid9200"
git -C "$t/repo" checkout -q pr77
commit_dated "$t/repo" 0 conflict.md "branch v3" "feat: post-merge extra"
git -C "$t/repo" branch pr79 HEAD
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 conflict.md "unrelated main version" "main: unrelated"
git -C "$t/repo" branch -f pr77 "$head9200"
git -C "$t/repo" branch -D "feat/${kp}-9200-prref" >/dev/null 2>&1
make_gh_stub "$t/stub" "feat/${kp}-9200-prref:MERGED:77:$head9200"
printf '%s\t77\n' "$mid9200" >> "$t/stub/assoc.tsv"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
r77="$(tsv_row "$out" pr77)"; r78="$(tsv_row "$out" pr78)"; r79="$(tsv_row "$out" pr79)"
if grepq "$r77" '^LANDED-ELSEWHERE' && grepq "$r77" -F 'merged PR #77'; then pass "pr ref AT the merged head -> LANDED-ELSEWHERE"; else fail "pr ref at merged head -> $r77"; fi
if grepq "$r78" '^LANDED-ELSEWHERE'; then pass "pr ref BEHIND the merged head -> LANDED-ELSEWHERE"; else fail "pr ref behind merged head -> $r78"; fi
if grepq "$r79" '^STALE'; then pass "control: pr ref AHEAD of the merged head stays STALE (unlanded commits are never called landed)"; else fail "pr ref ahead of merged head -> $r79"; fi
make_gh_stub "$t/stub" "feat/${kp}-9200-prref:MERGED:77:$head9200:develop"
printf '%s\t77\n' "$mid9200" >> "$t/stub/assoc.tsv"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
r77="$(tsv_row "$out" pr77)"
if grepq "$r77" '^STALE'; then pass "control: merged PR into another base does not classify a pr ref LANDED"; else fail "pr ref, other-base PR -> $r77"; fi
rm -rf "$t"

echo "== tip lookup over many merged heads: same answer, no merge-base fork per head =="
t="$(mktemp -d "${TMPDIR:-/tmp}/unlanded-tip.XXXXXX")" || exit 1; make_repo "$t/repo"
rows=(); heads=()
for i in 1 2 3 4 5 6; do
    git -C "$t/repo" checkout -q -b "feat/${kp}-930$i-m" main
    commit_dated "$t/repo" 0 "m$i.md" "merged $i" "feat: merged $i"
    heads[i]="$(git -C "$t/repo" rev-parse HEAD)"
    rows+=("feat/${kp}-930$i-m:MERGED:90$i:${heads[$i]}")
    git -C "$t/repo" checkout -q main
    git -C "$t/repo" branch -q -D "feat/${kp}-930$i-m"
done
git -C "$t/repo" branch pr90 "${heads[4]}"
git -C "$t/repo" checkout -q -b "feat/${kp}-9390-ahead" main
commit_dated "$t/repo" 0 ahead.md "never merged" "feat: never merged"
git -C "$t/repo" checkout -q main
make_gh_stub "$t/stub" "${rows[@]}"
mkdir -p "$t/bin"
real_git="$(command -v git)"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" = merge-base ] && echo "$*" >> "%s/mb.log"\nexec "%s" "$@"\n' "$t" "$real_git" > "$t/bin/git"
chmod +x "$t/bin/git"
if ! out="$(cd "$t/repo" && PATH="$t/bin:$PATH" GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"; then
    fail "tip lookup command exited nonzero -> $out"
fi
r90="$(tsv_row "$out" pr90)"; rahead="$(tsv_row "$out" "feat/${kp}-9390-ahead")"
if grepq "$r90" '^LANDED-ELSEWHERE' && grepq "$r90" -F 'merged PR #904'; then pass "tip lookup: pr ref at the 4th of 6 merged heads -> merged PR #904"; else fail "tip lookup answer -> $r90"; fi
if [ -n "$rahead" ] && ! grepq "$rahead" '^LANDED-ELSEWHERE'; then pass "tip lookup control: an ahead, unmerged branch is not called landed"; else fail "tip lookup ahead control -> $rahead"; fi
n_fork="$(grep -c -F -e '--is-ancestor' "$t/mb.log" 2>/dev/null || true)"
if [ "${n_fork:-0}" -eq 0 ]; then pass "tip lookup: no merge-base --is-ancestor fork per merged head"; else fail "tip lookup forked merge-base --is-ancestor $n_fork times"; fi
rm -rf "$t"

echo "== no merge base with base -> readable cause, never a raw rc =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q --orphan "fix/${kp}-9210-unrelated"
git -C "$t/repo" rm -rq -f . >/dev/null 2>&1
commit_dated "$t/repo" 0 other-root.md "unrelated history" "root: unrelated"
git -C "$t/repo" checkout -q main
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
row="$(tsv_row "$out" "fix/${kp}-9210-unrelated")"
if grepq "$row" -F 'no merge base with main' && ! grepq "$row" -F 'rc='; then
    pass "no-merge-base branch -> evidence names the cause, no raw rc"
else
    fail "no-merge-base evidence -> $row"
fi
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --health 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -E "^SWEEP-ERROR fix/${kp}-9210-unrelated no merge base with main" && ! grepq "$out" -F 'rc='; then
    pass "--health: no-merge-base -> SWEEP-ERROR line with the cause, rc1"
else
    fail "--health no-merge-base -> rc=$rc out=$out"
fi
rm -rf "$t"

echo "== --health: LOST-COMMITS when a MERGED PR's branch tip is AHEAD of the merged head =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9220-lost"
commit_dated "$t/repo" 0 lost.md "shipped" "feat: shipped"
head9220="$(git -C "$t/repo" rev-parse HEAD)"
commit_dated "$t/repo" 0 lost2.md "post-merge commit that never landed" "feat: after merge"
git -C "$t/repo" checkout -q -b "feat/${kp}-9221-clean" "$head9220"
git -C "$t/repo" checkout -q -b "feat/${kp}-9222-active" "$head9220"
commit_dated "$t/repo" 0 active.md "wip" "feat: wip"
git -C "$t/repo" checkout -q main
git -C "$t/repo" update-ref "refs/remotes/origin/feat/${kp}-9223-remote" "$(git -C "$t/repo" rev-parse "feat/${kp}-9220-lost")"
make_gh_stub "$t/stub" \
    "feat/${kp}-9220-lost:MERGED:220:$head9220" \
    "feat/${kp}-9221-clean:MERGED:221:$head9220" \
    "feat/${kp}-9222-active:MERGED:222:$head9220" "feat/${kp}-9222-active:OPEN:223" \
    "feat/${kp}-9223-remote:MERGED:224:$head9220"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --health 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -x "LOST-COMMITS feat/${kp}-9220-lost pr#220 ahead=1"; then pass "local merged branch ahead of its merged head -> LOST-COMMITS ... ahead=1, rc1"; else fail "LOST-COMMITS local -> rc=$rc out=$out"; fi
if grepq "$out" -x "LOST-COMMITS origin/feat/${kp}-9223-remote pr#224 ahead=1"; then pass "remote-tracking branch ahead of its merged head -> LOST-COMMITS origin/..."; else fail "LOST-COMMITS remote -> $out"; fi
if ! grepq "$out" -F "${kp}-9221-clean" && ! grepq "$out" -F "${kp}-9222-active"; then pass "controls: branch at the merged head and branch with an open PR raise no alarm"; else fail "controls raised an alarm -> $out"; fi
rm -rf "$t"

echo "== --health: healthy repo -> empty output, rc0 =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9230-fine"
commit_dated "$t/repo" 0 fine.md "fine" "feat: fine"
head9230="$(git -C "$t/repo" rev-parse HEAD)"
git -C "$t/repo" checkout -q main
make_gh_stub "$t/stub" "feat/${kp}-9230-fine:MERGED:230:$head9230"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --health 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass "clean merged branch -> no alarm output, rc0"; else fail "healthy --health -> rc=$rc out=$out"; fi
rm -rf "$t"

echo "== --health: post-merge commits whose content is already on main are NOT lost =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9240-dup"
commit_dated "$t/repo" 0 dup.md "shipped" "feat: shipped"
head9240="$(git -C "$t/repo" rev-parse HEAD)"
commit_dated "$t/repo" 0 dup2.md "landed via another PR" "feat: follow-up"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 dup2.md "landed via another PR" "main: follow-up landed under another sha"
make_gh_stub "$t/stub" "feat/${kp}-9240-dup:MERGED:240:$head9240"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --health 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass "follow-up commit already on main under another sha -> no LOST-COMMITS"; else fail "dup follow-up -> rc=$rc out=$out"; fi
rm -rf "$t"

echo "== --health: merged head not fetched locally -> SWEEP-ERROR, never a silent pass =="
t="$(mktemp -d)"; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9250-nohead"
commit_dated "$t/repo" 0 nohead.md "unpushed tail" "feat: tail"
git -C "$t/repo" checkout -q main
make_gh_stub "$t/stub" "feat/${kp}-9250-nohead:MERGED:250:1111111111111111111111111111111111111111"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --health 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -E "^SWEEP-ERROR feat/${kp}-9250-nohead .*not present locally"; then pass "unfetched merged head -> SWEEP-ERROR with the cause"; else fail "unfetched head -> rc=$rc out=$out"; fi
rm -rf "$t"

echo "== --health: stale remote ref of a merged, deleted branch -> head fetched by sha, no alarm (#2453) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/unlanded-9260.XXXXXX")" || exit 1; make_repo "$t/repo"
git init -q --bare "$t/origin.git"
git -C "$t/origin.git" config uploadpack.allowReachableSHA1InWant true
git -C "$t/repo" remote add origin "$t/origin.git"
git -C "$t/repo" checkout -q -b "feat/${kp}-9260-stale"
commit_dated "$t/repo" 0 stale.md "first push" "feat: first push"
git -C "$t/repo" update-ref "refs/remotes/origin/feat/${kp}-9260-stale" HEAD
commit_dated "$t/repo" 0 stale2.md "pushed before merge" "feat: second push"
head9260="$(git -C "$t/repo" rev-parse HEAD)"
git -C "$t/repo" push -q origin "HEAD:refs/pull/260/head"
git -C "$t/repo" checkout -q main
git -C "$t/repo" branch -q -D "feat/${kp}-9260-stale"
git -C "$t/repo" reflog expire --expire=now --all
git -C "$t/repo" gc -q --prune=now
refs_before="$(git -C "$t/repo" for-each-ref)"
if git -C "$t/repo" cat-file -e "${head9260}^{commit}" 2>/dev/null; then fail "fixture: merged head should be absent locally"; fi
make_gh_stub "$t/stub" "feat/${kp}-9260-stale:MERGED:260:$head9260"
out="$(cd "$t/repo" && UNLANDED_BUDGET_SECS=0 GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --health 2>&1)"
if grepq "$out" -E '^SWEEP-ERROR \(sweep\) partial: ' && ! git -C "$t/repo" cat-file -e "${head9260}^{commit}" 2>/dev/null; then pass "a spent budget -> partial, and no head is fetched"; else fail "spent budget fetch -> $out"; fi
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --health 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass "stale remote ref behind its merged head -> head fetched, no SWEEP-ERROR, rc0"; else fail "stale remote ref -> rc=$rc out=$out"; fi
if [ "$(git -C "$t/repo" for-each-ref)" = "$refs_before" ] && [ ! -e "$t/repo/.git/FETCH_HEAD" ]; then pass "prefetch writes no ref and no FETCH_HEAD"; else fail "prefetch changed refs or wrote FETCH_HEAD"; fi
rm -rf "$t"

echo "== --health: forge unavailable -> SWEEP-ERROR (forge), not a silent healthy =="
t="$(mktemp -d)"; make_repo "$t/repo"
mkdir -p "$t/stub"; printf '#!/bin/sh\nexit 1\n' > "$t/stub/gh"; chmod +x "$t/stub/gh"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --health 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -E '^SWEEP-ERROR \(forge\) '; then pass "forge outage -> SWEEP-ERROR (forge), rc1"; else fail "forge outage --health -> rc=$rc out=$out"; fi
rm -rf "$t"

echo "== CLOSED PR whose head is the branch tip -> SUPERSEDED with the PR number, never aged =="
t="$(mktemp -d "${TMPDIR:-/tmp}/unlanded.XXXXXX")" || exit 1; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "docs/${kp}-6645-prose-terms-d1"
commit_dated "$t/repo" 7000 recut.md "left out of the recut"
tip6645="$(git -C "$t/repo" rev-parse HEAD)"
git -C "$t/repo" checkout -q main
make_gh_stub "$t/stub" "docs/${kp}-6645-prose-terms-d1:CLOSED:3494:$tip6645"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
row="$(tsv_row "$out" "docs/${kp}-6645-prose-terms-d1")"
if grepq "$row" -E "^SUPERSEDED"$'\t' && grepq "$row" -F 'PR #3494' && [ "$(printf '%s' "$row" | cut -f5)" = 0 ]; then
    pass "closed-PR head at the tip -> SUPERSEDED, PR #3494, aged=0"
else
    fail "closed-PR head -> $row"
fi
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --class UNLANDED-LIVE --tsv 2>&1)"
if [ -z "$out" ]; then pass "the SUPERSEDED branch is out of UNLANDED-LIVE"; else fail "still UNLANDED-LIVE: $out"; fi
rm -rf "$t"

echo "== CLOSED PR from long ago (any age), found by the batched name lookup -> SUPERSEDED =="
t="$(mktemp -d "${TMPDIR:-/tmp}/unlanded.XXXXXX")" || exit 1; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "fix/${kp}-7622-old-closed"
commit_dated "$t/repo" 7000 old.md "closed long ago"
tipold="$(git -C "$t/repo" rev-parse HEAD)"
git -C "$t/repo" checkout -q main
make_gh_stub "$t/stub" "fix/${kp}-7622-old-closed:CLOSED:3957:$tipold"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"; rc=$?
row="$(tsv_row "$out" "fix/${kp}-7622-old-closed")"
if [ "$rc" -eq 0 ] && grepq "$row" -E "^SUPERSEDED"$'\t' && grepq "$row" -F 'PR #3957' && [ "$(printf '%s' "$row" | cut -f5)" = 0 ]; then
    pass "old closed PR -> SUPERSEDED, PR #3957, aged=0"
else
    fail "old closed PR -> rc=$rc $row"
fi
rm -rf "$t"

echo "== --health: the GitHub lookup fails -> SWEEP-ERROR (forge), the branch stays loud =="
t="$(mktemp -d "${TMPDIR:-/tmp}/unlanded.XXXXXX")" || exit 1; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "fix/${kp}-7623-lookup-fails"
commit_dated "$t/repo" 7000 fails.md "closed long ago"
git -C "$t/repo" checkout -q main
make_gh_stub "$t/stub"
printf fail > "$t/stub/mode"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --health 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'SWEEP-ERROR (forge)'; then pass "failed lookup -> SWEEP-ERROR (forge), rc1"; else fail "failed lookup -> rc=$rc out=$out"; fi
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
row="$(tsv_row "$out" "fix/${kp}-7623-lookup-fails")"
if grepq "$row" -E "^UNLANDED-LIVE"$'\t'; then pass "failed lookup keeps UNLANDED-LIVE"; else fail "failed lookup -> $row"; fi
rm -rf "$t"

echo "== CLOSED PR but the branch moved on after it (tip is not the PR head) -> stays UNLANDED-LIVE =="
t="$(mktemp -d "${TMPDIR:-/tmp}/unlanded.XXXXXX")" || exit 1; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9301-closed-then-more"
commit_dated "$t/repo" 0 first.md "closed with this"
closedhead="$(git -C "$t/repo" rev-parse HEAD)"
commit_dated "$t/repo" 0 second.md "work after the PR closed"
git -C "$t/repo" checkout -q main
make_gh_stub "$t/stub" "feat/${kp}-9301-closed-then-more:CLOSED:301:$closedhead"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-9301-closed-then-more")"
if grepq "$row" -E "^UNLANDED-LIVE"$'\t'; then pass "commits past the closed head -> UNLANDED-LIVE (fail-loud)"; else fail "closed + later commits -> $row"; fi
rm -rf "$t"

echo "== CLOSED PR head whose content is already on main -> stays LANDED-ELSEWHERE (keeps its drop command) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/unlanded.XXXXXX")" || exit 1; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9302-closed-landed"
commit_dated "$t/repo" 0 extra.md "landed another way"
closedlanded="$(git -C "$t/repo" rev-parse HEAD)"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 extra.md "landed another way" "landed on main: extra.md"
make_gh_stub "$t/stub" "feat/${kp}-9302-closed-landed:CLOSED:302:$closedlanded"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-9302-closed-landed")"
if grepq "$row" -E "^LANDED-ELSEWHERE"$'\t'; then pass "closed head + content on main -> LANDED-ELSEWHERE"; else fail "closed head, landed -> $row"; fi
rm -rf "$t"

echo "== lane-quality lq- backup branch with a pinned 2026-01-01 commit date -> FIXTURE, never aged =="
t="$(mktemp -d "${TMPDIR:-/tmp}/unlanded.XXXXXX")" || exit 1; make_repo "$t/repo"
lqbranch="claude/backup-6584-lq-20261009T001656Z-api-claude-sonnet-5-5-doc-plus-code"
git -C "$t/repo" checkout -q -b "$lqbranch"
ts=1767225600
printf 'fixture\n' > "$t/repo/lq-work.md"; git -C "$t/repo" add lq-work.md
GIT_AUTHOR_DATE="@$ts +0000" GIT_COMMITTER_DATE="@$ts +0000" git -C "$t/repo" commit -q -m "lane-quality fixture: doc-plus-code"
git -C "$t/repo" checkout -q main
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
row="$(tsv_row "$out" "$lqbranch")"
if grepq "$row" -E "^FIXTURE"$'\t' &&[ "$(printf '%s' "$row" | cut -f5)" = 0 ]; then
    pass "lq- backup branch -> FIXTURE, aged=0"
else
    fail "lq- fixture -> $row"
fi
rm -rf "$t"

echo "== an ordinary branch that merely contains an lq-<run id>- segment is NOT a FIXTURE =="
t="$(mktemp -d "${TMPDIR:-/tmp}/unlanded.XXXXXX")" || exit 1; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b feat/lq-20261009T001656Z-fix
commit_dated "$t/repo" 0 real.md "real work"
git -C "$t/repo" checkout -q main
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
row="$(tsv_row "$out" feat/lq-20261009T001656Z-fix)"
if grepq "$row" -E "^UNLANDED-LIVE"$'\t'; then pass "lookalike lq- segment -> UNLANDED-LIVE"; else fail "lookalike -> $row"; fi
rm -rf "$t"

echo "== human report: SUPERSEDED and FIXTURE get their own sections and no drop command; counts show them =="
t="$(mktemp -d "${TMPDIR:-/tmp}/unlanded.XXXXXX")" || exit 1; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "docs/${kp}-6645-prose-terms-d1"
commit_dated "$t/repo" 0 recut.md "left out of the recut"
tipsup="$(git -C "$t/repo" rev-parse HEAD)"
git -C "$t/repo" checkout -q main
git -C "$t/repo" branch "$lqbranch" "$tipsup"
make_gh_stub "$t/stub" "docs/${kp}-6645-prose-terms-d1:CLOSED:3494:$tipsup"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main 2>&1)"
if grepq "$out" -F 'SUPERSEDED=1' && grepq "$out" -F 'FIXTURE=1' && grepq "$out" -F 'UNLANDED-LIVE=0 (aged=0)' \
   && grepq "$out" -F '== SUPERSEDED' && grepq "$out" -F '== FIXTURE' && ! grepq "$out" -F 'git branch -D'; then
    pass "report: both classes counted, sectioned, no drop commands"
else
    fail "report -> $out"
fi
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --class SUPERSEDED --tsv 2>&1)"
if [ "$(printf '%s\n' "$out" | wc -l)" -eq 1 ] && grepq "$out" -E "^SUPERSEDED"$'\t'"docs/${kp}-6645-prose-terms-d1"$'\t' && ! grepq "$out" -F 'FIXTURE'; then pass "--class SUPERSEDED filters the TSV"; else fail "--class SUPERSEDED -> $out"; fi
rm -rf "$t"

echo "== batched lookup: 50 branches, half merged >1000 PRs ago -> <=3 gh calls, none serial, merged ones LANDED-ELSEWHERE =="
t="$(tmpdir)" || exit 1; make_repo "$t/repo"
rows=()
for i in $(seq 1 50); do
    git -C "$t/repo" checkout -q -b "feat/${kp}-940$i-b" main
    commit_dated "$t/repo" 0 "b$i.md" "branch $i" "feat: $i"
    if [ "$i" -le 25 ]; then rows+=("feat/${kp}-940$i-b:MERGED:$((i + 10)):$(git -C "$t/repo" rev-parse HEAD)"); fi
    git -C "$t/repo" checkout -q main
done
make_gh_stub "$t/stub" "${rows[@]}"
out="$(cd "$t/repo" && FORGE_BATCH=20 GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
ncalls="$(grep -c . "$t/stub/calls.log")"
nserial="$(grep -c -v '^api graphql' "$t/stub/calls.log" || true)"
nland="$(printf '%s\n' "$out" | awk -F'\t' '$1=="LANDED-ELSEWHERE" && $6 ~ /^merged PR #/' | grep -c .)"
nlive="$(printf '%s\n' "$out" | awk -F'\t' '$1=="UNLANDED-LIVE"' | grep -c .)"
if [ "$ncalls" -eq 3 ] && [ "${nserial:-0}" -eq 0 ]; then pass "50 branches -> $ncalls batched gh call(s) (batch size 20), no serial pr list"; else fail "50 branches -> $ncalls calls, $nserial non-graphql"; fi
if [ "$nland" -eq 25 ] && [ "$nlive" -eq 25 ]; then pass "25 old merged branches LANDED-ELSEWHERE, 25 unmerged UNLANDED-LIVE"; else fail "classification -> landed=$nland live=$nlive"; fi
rm -rf "$t"

echo "== GitHub failure modes fail CLOSED: a branch only the forge could call landed stays UNLANDED-LIVE =="
t="$(tmpdir)" || exit 1; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9450-fc"
commit_dated "$t/repo" 0 conflict.md "branch version"
tip9450="$(git -C "$t/repo" rev-parse HEAD)"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 conflict.md "different main version" "main: different"
make_gh_stub "$t/stub" "feat/${kp}-9450-fc:MERGED:450:$tip9450"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-9450-fc")"
if grepq "$row" '^LANDED-ELSEWHERE' && grepq "$row" -F 'merged PR #450'; then pass "control: healthy lookup -> LANDED-ELSEWHERE"; else fail "control -> $row"; fi
for mode in fail ratelimit partial truncated truncated-assoc garbage nulls empty; do
    printf '%s' "$mode" > "$t/stub/mode"
    out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"; rc=$?
    row="$(tsv_row "$out" "feat/${kp}-9450-fc")"
    if [ "$rc" -eq 0 ] && grepq "$row" -E '^(STALE|UNLANDED-LIVE)'; then pass "$mode -> forge unknown, never LANDED-ELSEWHERE"; else fail "$mode -> rc=$rc $row"; fi
    out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --health 2>&1)"; rc=$?
    if [ "$rc" -eq 1 ] && grepq "$out" -F 'SWEEP-ERROR (forge)'; then pass "$mode --health -> SWEEP-ERROR (forge), rc1"; else fail "$mode --health -> rc=$rc $out"; fi
done
rm -rf "$t"

echo "== odd branch names travel as variables, never inside the query text =="
t="$(tmpdir)" || exit 1; make_repo "$t/repo"
rows=()
# shellcheck disable=SC2016
names=("feat/x\"y'z" 'fix/a.b-c' 'feat/q"}){a}#' 'feat/$(>touch-pwned)')
i=0
for nm in "${names[@]}"; do
    i=$((i + 1))
    if ! git -C "$t/repo" checkout -q -b "$nm" main 2>/dev/null; then fail "git refused branch name $nm"; continue; fi
    commit_dated "$t/repo" 0 "o$i.md" "odd $i" "feat: odd $i"
    rows+=("$nm:MERGED:$((960 + i)):$(git -C "$t/repo" rev-parse HEAD)")
    git -C "$t/repo" checkout -q main
done
make_gh_stub "$t/stub" "${rows[@]}"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
nland="$(printf '%s\n' "$out" | awk -F'\t' '$1=="LANDED-ELSEWHERE" && $6 ~ /^merged PR #96/' | grep -c .)"
if [ "$nland" -eq 4 ]; then pass "4 odd-named branches resolved to their own merged PR"; else fail "odd names -> landed=$nland out=$out"; fi
leak=0
for nm in "${names[@]}"; do
    ! grep -qF -e "$nm" "$t/stub/query.log" || leak=1
done
if [ "$leak" -eq 0 ] && [ -s "$t/stub/query.log" ]; then pass "no branch name appears in the GraphQL query text"; else fail "a branch name leaked into the query"; fi
if grep -q -F -e "=feat/x\"y'z" "$t/stub/args.log" && grep -q -F -e '=feat/q"}){a}#' "$t/stub/args.log"; then pass "names passed verbatim as -f variables"; else fail "variables missing: $(cat "$t/stub/args.log")"; fi
if [ ! -e "$t/repo/touch-pwned" ]; then pass "no shell expansion of a name"; else fail "name was executed"; fi
rm -rf "$t"

echo "== the branch tip moves during the lookup: OPEN PR stays ACTIVE, a PR merged at the OLD tip is not landed =="
for state in OPEN MERGED; do
    t="$(tmpdir)" || exit 1; make_repo "$t/repo"
    git -C "$t/repo" checkout -q -b "feat/${kp}-9500-race"
    commit_dated "$t/repo" 0 race.md "branch v1" "feat: v1"
    tip1="$(git -C "$t/repo" rev-parse HEAD)"
    git -C "$t/repo" checkout -q main
    commit_dated "$t/repo" 0 race.md "main differs" "main: differs"
    make_gh_stub "$t/stub" "feat/${kp}-9500-race:$state:500:$tip1"
    cat > "$t/gh-race" <<EOF
#!/bin/sh
if [ ! -e "$t/moved" ]; then
    : > "$t/moved"
    git -C "$t/repo" worktree add -q "$t/side" "feat/${kp}-9500-race" >/dev/null 2>&1
    printf 'v2\n' > "$t/side/race2.md"; git -C "$t/side" add race2.md; git -C "$t/side" commit -qm 'feat: v2 during lookup'
fi
exec "$t/stub/gh" "\$@"
EOF
    chmod +x "$t/gh-race"
    out="$(cd "$t/repo" && GH_CMD="$t/gh-race" bash "$SCRIPT" --base main --tsv 2>&1)"
    row="$(tsv_row "$out" "feat/${kp}-9500-race")"
    if [ "$(git -C "$t/repo" rev-parse "feat/${kp}-9500-race")" = "$tip1" ]; then fail "$state race: the tip never moved"; fi
    if [ "$state" = OPEN ]; then
        if grepq "$row" -E '^ACTIVE' && grepq "$row" -F 'open PR #500'; then pass "tip moved + OPEN PR -> ACTIVE"; else fail "tip moved + OPEN PR -> $row"; fi
    else
        if grepq "$row" -E '^(STALE|UNLANDED-LIVE)'; then pass "tip moved + PR merged at the old tip -> not landed"; else fail "tip moved + MERGED at old tip -> $row"; fi
    fi
    git -C "$t/repo" worktree remove --force "$t/side" >/dev/null 2>&1 || true
    rm -rf "$t"
done

echo "== time budget: oldest first, PARTIAL when it ends; --health starts no classification =="
t="$(mktemp -d -t ul-budget.XXXXXX)" || { echo "FAIL: mktemp -d failed"; exit 1; }
make_repo "$t/repo"
git -C "$t/repo" checkout -q -b feat/a-newer main; commit_dated "$t/repo" 30 newer.md x
git -C "$t/repo" checkout -q -b feat/b-older main; commit_dated "$t/repo" 90 older.md y
git -C "$t/repo" checkout -q main
budget_run() { (cd "$t/repo" && env "UNLANDED_BUDGET_SECS=$1" bash "$SCRIPT" --no-forge --base main "${@:2}" 2>&1); }
out="$(budget_run 0 --tsv)"
if [ "$out" = "PARTIAL 0 2" ]; then pass "a spent budget -> PARTIAL 0 2 and no row"; else fail "spent budget -> $out"; fi
out="$(budget_run 0 --health)"
if [ "$out" = "SWEEP-ERROR (sweep) partial: looked at 0 of 2" ]; then pass "--health on a spent budget -> a partial SWEEP-ERROR, never empty"; else fail "health spent budget -> $out"; fi
out="$(budget_run 300 --tsv | cut -f2 | paste -sd, -)"
if [ "$out" = "feat/b-older,feat/a-newer" ]; then pass "within the budget -> oldest commit first, no PARTIAL"; else fail "budget order -> $out"; fi
mkdir -p "$t/bin"
real_git="$(command -v git)"
printf '#!/bin/sh\necho "$*" >> "%s"\nexec "%s" "$@"\n' "$t/git.log" "$real_git" > "$t/bin/git"; chmod +x "$t/bin/git"
out="$(cd "$t/repo" && PATH="$t/bin:$PATH" bash "$SCRIPT" --no-forge --base main --health 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ -s "$t/git.log" ] && ! grep -qE '^(diff|apply|log|merge-base) ' "$t/git.log"; then pass "--health asks for sound branches in one call: no merge-base, diff, apply or log"; else fail "health classifies -> rc=$rc $out"; fi
printf '%040d\n' 1 > "$t/repo/.git/refs/heads/feat/c-gone"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --health 2>/dev/null)"; rc=$?
if [ "$rc" -eq 1 ] && [ "$out" = "SWEEP-ERROR feat/c-gone its commit cannot be read — branch not classified" ]; then pass "--health names a branch whose commit is gone"; else fail "health on a gone commit -> rc=$rc $out"; fi
rm -f "$t/repo/.git/refs/heads/feat/c-gone"
git -C "$t/repo" checkout -q -b feat/d-notree main; commit_dated "$t/repo" 10 notree.md z
git -C "$t/repo" checkout -q main
tree="$(git -C "$t/repo" rev-parse 'feat/d-notree^{tree}')"
rm -f "$t/repo/.git/objects/${tree:0:2}/${tree:2}"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --health 2>/dev/null)"; rc=$?
if [ "$rc" -eq 1 ] && [ "$out" = "SWEEP-ERROR feat/d-notree its tree cannot be read — branch not classified" ]; then pass "--health names a branch whose tree is gone"; else fail "health on a gone tree -> rc=$rc $out"; fi
rm -rf "$t"

echo "== UNLANDED_REMEMBER: a later run compares only what changed and gives the same answers =="
t="$(tmpdir)" || exit 1
make_repo "$t/repo"
commit_dated "$t/repo" 90 shared.md one "chore: shared"
for b in kept moved; do
    git -C "$t/repo" checkout -q -b "feat/$b" main
    commit_dated "$t/repo" 50 "$b.md" "$b"
done
git -C "$t/repo" checkout -q -b "fix/${kp}-9300-part" main; commit_dated "$t/repo" 40 part.md part
git -C "$t/repo" checkout -q -b feat/landed main; commit_dated "$t/repo" 30 landed.md landed; commit_dated "$t/repo" 29 landed.md again
landed="$(git -C "$t/repo" rev-parse HEAD)"
git -C "$t/repo" branch feat/landed-earlier HEAD~1
git -C "$t/repo" checkout -q main
make_gh_stub "$t/stub" "feat/landed:MERGED:301:$landed"
mkdir -p "$t/bin" "$t/home"
real_git="$(command -v git)"
cat > "$t/bin/git" <<E
#!/bin/sh
echo "\$*" >> "$t/git.log"
if [ "\$1" = merge-tree ]; then tee -a "$t/merges.log" | "$real_git" "\$@"; exit; fi
exec "$real_git" "\$@"
E
chmod +x "$t/bin/git"
plain() { (cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main "$@" 2>&1); }
again() { : > "$t/git.log"; : > "$t/merges.log"; : > "$t/stub/calls.log"; : > "$t/stub/args.log"; (cd "$t/repo" && HOME="$t/home" PATH="$t/bin:$PATH" UNLANDED_REMEMBER=1 GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main "$@" 2>&1); }
compared() { git -C "$t/repo" for-each-ref --format='%(objectname) %(refname:lstrip=2)' refs/heads/ | awk 'FNR == NR { tip[$NF]; next } $1 in tip { print $2 }' "$t/merges.log" - | sort | paste -sd, -; }
want="$(plain --tsv)"
if [ "$(UNLANDED_BUDGET_SECS=0 again --tsv)" = 'PARTIAL 0 5' ]; then pass "remember: a spent budget says PARTIAL"; else fail "remember: spent budget"; fi
out="$(again --tsv)"
if [ "$out" = "$want" ] && [ "$(compared)" = "feat/kept,feat/moved,fix/${kp}-9300-part" ]; then pass "remember: the first whole run answers like a run without it"; else fail "remember first: $(compared) -> $out"; fi
out="$(again --tsv)"
if [ "$out" = "$want" ] && [ -z "$(compared)" ] && [ ! -s "$t/stub/args.log" ] && [ "$(grep -c . "$t/stub/calls.log")" = 1 ]; then pass "remember: the second run compares nothing and asks the forge only for news"; else fail "remember second: $(compared) calls $(grep -c . "$t/stub/calls.log") -> $out"; fi
commit_dated "$t/repo" 5 moved.md "other text on main" "chore: move"
out="$(again --tsv)"
if [ "$out" = "$(plain --tsv)" ] && [ "$out" != "$want" ] && [ "$(compared)" = feat/moved ]; then pass "remember: a file changed on the base -> only its branch is compared again"; else fail "remember moved: $(compared) -> $out"; fi
commit_dated "$t/repo" 4 unrelated.md x "fix: [${KP}-9300] part one"
out="$(again --tsv)"
if [ "$out" = "$(plain --tsv)" ] && [ "$(compared)" = "fix/${kp}-9300-part" ] && grepq "$(tsv_row "$out" "fix/${kp}-9300-part")" "partial: ${KP}-9300 on main"; then pass "remember: a commit for the ticket -> only its branch is compared again"; else fail "remember key: $(compared) -> $out"; fi
git -C "$t/repo" checkout -q feat/kept; commit_dated "$t/repo" 2 kept.md "more"; git -C "$t/repo" checkout -q main
out="$(again --tsv)"
if [ "$out" = "$(plain --tsv)" ] && [ "$(compared)" = feat/kept ]; then pass "remember: a new commit on a branch -> only that branch is compared again"; else fail "remember tip: $(compared) -> $out"; fi
searched() { sed -n 's/^.* log --topo-order .* \([0-9a-f]*\)\.\.[0-9a-f]*$/\1/p' "$t/git.log"; }
before="$(git -C "$t/repo" rev-parse main)"; commit_dated "$t/repo" 24 late.md one "chore: late"
git -C "$t/repo" checkout -q -b feat/late main; commit_dated "$t/repo" 23 late.md two; git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 22 late.md three "chore: late"
out="$(again --tsv)"; first="$(searched)"; seen="$(git -C "$t/repo" rev-parse main)"
commit_dated "$t/repo" 21 late.md one "chore: late"; commit_dated "$t/repo" 20 late.md two "chore: late"; commit_dated "$t/repo" 19 late.md four "chore: late"
out="$(again --tsv)"
if [ "$first" = "$before" ] && [ "$(searched)" = "$seen" ] && [ "$out" = "$(plain --tsv)" ] && grepq "$(tsv_row "$out" feat/late)" 'patch-id matches'; then pass "remember: only the new commits of the base are read, and a branch compared again finds its patch there"; else fail "remember search: $first then $(searched), want $before then $seen -> $out"; fi
seen="$(git -C "$t/repo" rev-parse main)"; commit_dated "$t/repo" 18 late.md five "chore: late"
out="$(again --tsv)"
if [ "$(searched)" = "$seen" ] && [ "$out" = "$(plain --tsv)" ] && grepq "$(tsv_row "$out" feat/late)" 'patch-id matches'; then pass "remember: a patch found earlier stays found"; else fail "remember found: $(searched), want $seen -> $out"; fi
git -C "$t/repo" checkout -q -b feat/pair main; commit_dated "$t/repo" 17 late.md six; commit_dated "$t/repo" 17 pair.md pair; git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 16 late.md seven "chore: late"; out="$(again --tsv)"
commit_dated "$t/repo" 15 late.md eight "chore: late"; out="$(again --tsv)"
if [ "$(compared)" = feat/late,feat/pair ] && [ "$out" = "$(plain --tsv)" ]; then pass "remember: two branches with one file in common are both compared again"; else fail "remember pair: $(compared) -> $out"; fi
jq -n --arg o "$(git -C "$t/repo" rev-parse feat/moved)" '[{headRefName:"feat/moved",number:302,state:"OPEN",headRefOid:$o,baseRefName:"main"}]' > "$t/stub/news.json"
out="$(again --tsv)"
if grepq "$(tsv_row "$out" feat/moved)" '^ACTIVE.*open PR #302'; then pass "remember: a pull request opened since the last run is seen"; else fail "remember news -> $out"; fi
known="$out"
out="$(again --health)"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass "remember: --health on sound branches stays silent"; else fail "remember health -> rc=$rc $out"; fi
echo fail > "$t/stub/mode"
out="$(again --health)"
if grepq "$out" '^SWEEP-ERROR (forge)'; then pass "remember: a forge that does not answer is still said"; else fail "remember forge outage -> $out"; fi
out="$(again --tsv)"; : > "$t/stub/mode"; out="$(again --tsv)"
if [ "$out" = "$known" ] && [ ! -s "$t/stub/args.log" ] && [ "$(grep -c . "$t/stub/calls.log")" = 1 ]; then pass "remember: a forge outage forgets nothing"; else fail "remember after outage: calls $(grep -c . "$t/stub/calls.log") -> $out"; fi
git -C "$t/repo" checkout -q -b feat/undone main; commit_dated "$t/repo" 16 undone.md text; undone="$(git -C "$t/repo" rev-parse HEAD)"
git -C "$t/repo" rm -q undone.md; git -C "$t/repo" commit -q -m "work: undone"; git -C "$t/repo" checkout -q main
out="$(again --tsv)"; first="$(tsv_row "$out" feat/undone | cut -f1)"
git -C "$t/repo" merge -q --ff-only "$undone"
out="$(again --tsv)"
if [ "$first" = LANDED-ELSEWHERE ] && [ "$(tsv_row "$out" feat/undone)" = "$(tsv_row "$(plain --tsv)" feat/undone)" ] && ! grepq "$(tsv_row "$out" feat/undone)" '^LANDED'; then pass "remember: a base that took a part of a branch -> the branch is compared again"; else fail "remember undone: $first -> $out"; fi
copy="$t/copy/scripts"; mkdir -p "$copy"; cp "$SCRIPT" "$copy/"; cp -R "$(dirname "$SCRIPT")/lib" "$(dirname "$SCRIPT")/doctor" "$copy/"
own="$SCRIPT"; SCRIPT="$copy/unlanded-work.sh"
again --tsv >/dev/null; again --tsv >/dev/null; before="$(compared)"
printf '\n' >> "$copy/doctor/history.mjs"
out="$(again --tsv)"
if [ -z "$before" ] && [ -n "$(compared)" ] && [ "$out" = "$(plain --tsv)" ]; then pass "remember: other code than the run before -> every branch is compared again"; else fail "remember code: $before then $(compared) -> $out"; fi
SCRIPT="$own"
git -C "$t/repo" checkout -q -b feat/behind main; commit_dated "$t/repo" 14 behind.md one; git -C "$t/repo" checkout -q --detach; commit_dated "$t/repo" 13 behind.md two
head="$(git -C "$t/repo" rev-parse HEAD)"; git -C "$t/repo" checkout -q main
jq -n --arg o "$head" '[{headRefName:"feat/behind",number:303,state:"MERGED",headRefOid:$o,baseRefName:"main"}]' > "$t/stub/news.json"
out="$(again --health)$(again --health)"
if [ -z "$out" ]; then pass "remember: a branch that lies inside its merged pull request is no alarm"; else fail "remember inside -> $out"; fi
git -C "$t/repo" branch feat/beside feat/behind
jq -n --arg o "$head" --arg p "$(git -C "$t/repo" rev-parse main~1)" '[{headRefName:"feat/behind",number:303,state:"MERGED",headRefOid:$o,baseRefName:"main"},{headRefName:"feat/beside",number:304,state:"MERGED",headRefOid:$p,baseRefName:"main"}]' > "$t/stub/news.json"
out="$(again --health)"
if [ "$out" = "LOST-COMMITS feat/beside pr#304 ahead=1" ]; then pass "remember: another branch on the same commit is judged by its own pull request"; else fail "remember beside -> $out"; fi
rm -rf "$t"

echo "== UNLANDED_REMEMBER: work that main undoes inside a merge commit is no longer called landed =="
t="$(tmpdir)" || exit 1
make_repo "$t/repo"; mkdir -p "$t/home"
git -C "$t/repo" checkout -q -b feat/undone-in-merge main; commit_dated "$t/repo" 50 x.md x
git -C "$t/repo" checkout -q main; commit_dated "$t/repo" 40 x.md x "chore: x"
git -C "$t/repo" checkout -q -b side main; commit_dated "$t/repo" 30 side.md side; git -C "$t/repo" checkout -q main
keep_run() { (cd "$t/repo" && HOME="$t/home" UNLANDED_REMEMBER=1 bash "$SCRIPT" --no-forge --base main --tsv 2>&1); }
first="$(tsv_row "$(keep_run)" feat/undone-in-merge | cut -f1)"
git -C "$t/repo" merge -q --no-ff --no-commit side; git -C "$t/repo" rm -qf x.md; git -C "$t/repo" commit -q -m "chore: side without x"
row="$(tsv_row "$(keep_run)" feat/undone-in-merge)"
if [ "$first" = LANDED-ELSEWHERE ] && [ -n "$row" ] && ! grepq "$row" '^LANDED'; then pass "remember: undone in a merge commit -> compared again, not landed"; else fail "undone in a merge commit: $first -> $row"; fi
rm -rf "$t"

echo "== one branch that git cannot merge: it says so, and every other branch keeps its row =="
t="$(tmpdir)" || exit 1
make_repo "$t/repo"; commit_dated "$t/repo" 90 both.md $'1\n2\n3\n4\n5' "chore: both"
for b in a-first b-broken c-after; do
    git -C "$t/repo" checkout -q -b "feat/$b" main; commit_dated "$t/repo" 50 both.md $'1\n2\n3\n4\n'"$b"
done
blob="$(git -C "$t/repo" rev-parse feat/b-broken:both.md)"
git -C "$t/repo" checkout -q main; commit_dated "$t/repo" 40 both.md $'main\n2\n3\n4\n5' "chore: both again"
rm -f "$t/repo/.git/objects/${blob:0:2}/${blob:2}"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
if [ "$(cut -f1,2 <<< "$out" | sort | tr '\t\n' ' ,')" = "UNLANDED-LIVE feat/a-first,UNLANDED-LIVE feat/b-broken,UNLANDED-LIVE feat/c-after," ] && grepq "$(tsv_row "$out" feat/b-broken)" -F 'git could not compare it'; then pass "a branch with a missing file object is named, the others are judged"; else fail "missing file object -> $out"; fi
rm -rf "$t"

echo "== a GitHub program whose child hangs is stopped at the time limit =="
t="$(tmpdir)" || exit 1
make_repo "$t/repo"; git -C "$t/repo" checkout -q -b "feat/e-😀x" main; commit_dated "$t/repo" 5 e.md e; git -C "$t/repo" checkout -q main; commit_dated "$t/repo" 4 e.md e "chore: e"
printf '#!/bin/sh\n(sleep 30; echo late > "%s") &\nwait\n' "$t/late" > "$t/gh"; chmod +x "$t/gh"
out="$(cd "$t/repo" && GH_CMD="$t/gh" UNLANDED_FORGE_TIMEOUT=1 bash "$SCRIPT" --base main 2>&1)"
if [ ! -e "$t/late" ] && grepq "$out" -F 'LANDED-ELSEWHERE=1'; then pass "a hanging GitHub child -> answered without it after the limit"; else fail "hanging GitHub child -> waited for it: $(ls "$t") $out"; fi
name="$(sed -n 's/^    git branch -D //p' <<< "$out")"
if [ "$(eval "printf '%s' $name")" = "feat/e-😀x" ]; then pass "the command to drop a branch survives a sign outside the alphabet"; else fail "odd name -> $name"; fi
rm -rf "$t"

echo "== --health cannot combine with --tsv/--class =="
bash "$SCRIPT" --health --tsv >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "--health --tsv -> rc2"; else fail "--health --tsv -> rc=$rc"; fi

echo "== squash-merged rebased branch whose file later changed on main -> STALE by patch-id =="
t="$(tmpdir)" || exit 1; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-7649-rename-bundle"
commit_dated "$t/repo" 50 rename.md "rename bundle content" "feat: rename bundle"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 40 other.md "unrelated main move" "chore: unrelated"
git -C "$t/repo" checkout -q -b "feat/${kp}-7649-rename-bundle-r2"
commit_dated "$t/repo" 35 rename.md "rename bundle content" "feat: rename bundle (rebased)"
commit_dated "$t/repo" 34 extra.md "extra file in r2" "chore: extra"
git -C "$t/repo" checkout -q main
git -C "$t/repo" merge -q --squash "feat/${kp}-7649-rename-bundle-r2" >/dev/null
git -C "$t/repo" commit -q -m "chore: land rename bundle (#3972)"
git -C "$t/repo" branch -q -D "feat/${kp}-7649-rename-bundle-r2"
commit_dated "$t/repo" 10 rename.md $'rename bundle content\nupdated later on main' "chore: follow-up edit"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-7649-rename-bundle")"
ev="$(printf '%s' "$row" | cut -f6)"
if grepq "$row" -E '^STALE'$'\t' && ! grepq "$row" '^LANDED-ELSEWHERE' && grepq "$ev" -F 'patch-id'; then
    pass "rebased squash-merged branch -> STALE with patch-id"
else
    fail "rebased squash-merged branch -> $row"
fi
rm -rf "$t"

echo "== rebased branch whose line edit survived an adjacent context edit on main -> STALE by patch-id =="
t="$(tmpdir)" || exit 1; make_repo "$t/repo"
commit_dated "$t/repo" 60 ctx.md $'ctx1\nold\nctx2' "chore: seed ctx.md"
git -C "$t/repo" checkout -q -b "feat/${kp}-7650-adjacent-survives"
commit_dated "$t/repo" 50 ctx.md $'ctx1\nnew\nctx2' "feat: update middle line"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 40 other.md "main move" "chore: move"
commit_dated "$t/repo" 35 ctx.md $'ctx1\nnew\nctx2' "chore: squash merge middle line"
commit_dated "$t/repo" 30 ctx.md $'ctx1-edited\nnew\nctx2' "chore: edit adjacent line only"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-7650-adjacent-survives")"
ev="$(printf '%s' "$row" | cut -f6)"
if grepq "$row" -E '^STALE'$'\t' && ! grepq "$row" '^LANDED-ELSEWHERE' && grepq "$ev" -F 'patch-id'; then
    pass "rebased branch whose landed line survived adjacent context edit -> STALE with patch-id"
else
    fail "adjacent context edit with surviving line -> $row"
fi
rm -rf "$t"

echo "== patch-id negative controls: partial, reverted, whitespace, reverted-with-conflict PR, merge resolution, hand-made undo + adjacent-context undo =="
t="$(tmpdir)" || exit 1; make_repo "$t/repo"
commit_dated "$t/repo" 60 adj.md $'ctx1\nold\nctx2' "chore: seed adj.md"

git -C "$t/repo" checkout -q -b "feat/${kp}-7651-partial"
commit_dated "$t/repo" 50 p1.md "part one" "feat: part one"
commit_dated "$t/repo" 49 p2.md "part two never landed" "feat: part two"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 40 p1.md "part one" "chore: land part one only"

git -C "$t/repo" checkout -q -b "feat/${kp}-7652-reverted"
commit_dated "$t/repo" 50 rev.md "reverted work" "feat: reverted work"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 40 rev.md "reverted work" "chore: land reverted work"
git -C "$t/repo" revert --no-edit HEAD >/dev/null

git -C "$t/repo" checkout -q -b "feat/${kp}-7653-reverted-pr-conflict"
commit_dated "$t/repo" 50 disc.md "precious work" "feat: precious"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 45 other2.md "move" "chore: move"
git -C "$t/repo" checkout -q -b "feat/${kp}-7653-reverted-pr-conflict-r2"
commit_dated "$t/repo" 40 disc.md "precious work" "feat: precious (rebased)"
head753="$(git -C "$t/repo" rev-parse HEAD)"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 35 disc.md "precious work" "chore: squash (#753)"
commit_dated "$t/repo" 34 disc.md "unrelated conflict replacement" "revert: undo #753 with conflict resolution"

git -C "$t/repo" checkout -q -b "feat/${kp}-7654-ws"
commit_dated "$t/repo" 50 ws.md "A B" "feat: spaced"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 40 ws.md "AB" "chore: unspaced"
commit_dated "$t/repo" 35 ws.md $'AB\nlater' "chore: later ws"

git -C "$t/repo" checkout -q -b "feat/${kp}-7655-merge"
commit_dated "$t/repo" 50 m1.md "ordinary" "feat: ordinary"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 45 README.md "main readme" "chore: main readme"
git -C "$t/repo" checkout -q "feat/${kp}-7655-merge"
git -C "$t/repo" merge -q --no-commit --no-ff main >/dev/null 2>&1 || fail "fixture merge failed"
printf 'hand-made conflict resolution\n' > "$t/repo/README.md"
git -C "$t/repo" add README.md
git -C "$t/repo" commit -q -m "merge main with custom resolution" || fail "fixture merge commit failed"
[ "$(git -C "$t/repo" rev-list --merges --count "main..feat/${kp}-7655-merge")" = "1" ] || fail "fixture branch has no merge commit"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 40 m1.md "ordinary" "chore: land ordinary"
commit_dated "$t/repo" 35 m1.md $'ordinary\nlater' "chore: edit ordinary"
commit_dated "$t/repo" 34 README.md "diverged readme" "chore: diverge readme"

git -C "$t/repo" checkout -q -b "feat/${kp}-7656-hand-undo"
commit_dated "$t/repo" 50 undo.md "work to undo" "feat: undo target"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 40 undo.md "work to undo" "chore: land undo target"
git -C "$t/repo" revert --no-commit HEAD >/dev/null
git -C "$t/repo" commit -q -m "chore: drop it without revert marker"
commit_dated "$t/repo" 30 undo.md "unrelated replacement" "chore: reuse undo.md"

git -C "$t/repo" checkout -q -b "feat/${kp}-7658-adj-undo"
commit_dated "$t/repo" 50 adj.md $'ctx1\nnew\nctx2' "feat: change middle line"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 40 adj.md $'ctx1\nnew\nctx2' "chore: land middle line"
commit_dated "$t/repo" 30 adj.md $'ctx1-edited\nold\nctx2' "chore: undo middle line and edit adjacent context"

git -C "$t/repo" checkout -q -b "feat/${kp}-7657-utf8"
commit_dated "$t/repo" 50 "café.md" "utf8 content" "feat: utf8 path"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 40 "café.md" "utf8 content" "chore: land utf8 path"
commit_dated "$t/repo" 30 "café.md" $'utf8 content\nlater' "chore: edit utf8 path"

make_gh_stub "$t/stub" "feat/${kp}-7653-reverted-pr-conflict-r2:MERGED:753:$head753"
out="$(cd "$t/repo" && GH_CMD="$t/stub/gh" bash "$SCRIPT" --base main --tsv 2>&1)"
r_part="$(tsv_row "$out" "feat/${kp}-7651-partial")"
r_rev="$(tsv_row "$out" "feat/${kp}-7652-reverted")"
r_disc="$(tsv_row "$out" "feat/${kp}-7653-reverted-pr-conflict")"
r_ws="$(tsv_row "$out" "feat/${kp}-7654-ws")"
r_mrg="$(tsv_row "$out" "feat/${kp}-7655-merge")"
r_undo="$(tsv_row "$out" "feat/${kp}-7656-hand-undo")"
r_adj="$(tsv_row "$out" "feat/${kp}-7658-adj-undo")"
r_utf8="$(tsv_row "$out" "feat/${kp}-7657-utf8")"
if grepq "$r_part" -E '^(UNLANDED-LIVE|STALE)' && ! grepq "$r_part" '^LANDED-ELSEWHERE'; then pass "control: partial landing stays unlanded/stale (no drop command)"; else fail "partial landing -> $r_part"; fi
if grepq "$r_rev" '^UNLANDED-LIVE'; then pass "control: reverted squash stays UNLANDED-LIVE"; else fail "reverted squash -> $r_rev"; fi
if grepq "$r_disc" -E '^(UNLANDED-LIVE|STALE)' && ! grepq "$r_disc" '^LANDED-ELSEWHERE'; then pass "control: reverted PR with conflict replacement stays unlanded/stale"; else fail "reverted PR conflict -> $r_disc"; fi
if grepq "$r_ws" -E '^(UNLANDED-LIVE|STALE)' && ! grepq "$r_ws" '^LANDED-ELSEWHERE'; then pass "control: whitespace difference A B vs AB is not LANDED-ELSEWHERE"; else fail "whitespace diff -> $r_ws"; fi
if grepq "$r_mrg" -E '^(UNLANDED-LIVE|STALE)' && ! grepq "$r_mrg" '^LANDED-ELSEWHERE'; then pass "control: branch with unlanded merge-conflict resolution stays unlanded/stale"; else fail "merge resolution -> $r_mrg"; fi
if grepq "$r_undo" -E '^(UNLANDED-LIVE|STALE)' && ! grepq "$r_undo" '^LANDED-ELSEWHERE'; then pass "control: hand-made undo without revert marker stays unlanded/stale"; else fail "hand-made undo -> $r_undo"; fi
if grepq "$r_adj" -E '^(UNLANDED-LIVE|STALE)' && ! grepq "$r_adj" '^LANDED-ELSEWHERE'; then pass "control: manual undo with adjacent context edit stays unlanded/stale"; else fail "adjacent context undo -> $r_adj"; fi
ev_utf8="$(printf '%s' "$r_utf8" | cut -f6)"
if grepq "$r_utf8" -E '^STALE'$'\t' && ! grepq "$r_utf8" '^LANDED-ELSEWHERE' && grepq "$ev_utf8" -F 'patch-id'; then pass "non-ASCII path café.md -> STALE with patch-id"; else fail "utf8 path -> $r_utf8"; fi
rm -rf "$t"

echo "== two equal commits, one landed -> present and never LANDED-ELSEWHERE =="
t="$(tmpdir)" || exit 1; make_repo "$t/repo"
base_dup=$'a\nb\nc\nd\ne\nf\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\na\nb\nc\nd\ne\nf'
c1_dup=$'a\nb\nc\nK\nd\ne\nf\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\na\nb\nc\nd\ne\nf'
c2_dup=$'a\nb\nc\nK\nd\ne\nf\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\na\nb\nc\nK\nd\ne\nf'
commit_dated "$t/repo" 60 dup.txt "$base_dup" "chore: seed dup.txt"
git -C "$t/repo" checkout -q -b "feat/${kp}-7661-two-equal"
commit_dated "$t/repo" 50 dup.txt "$c1_dup" "feat: add K to first block"
commit_dated "$t/repo" 45 dup.txt "$c2_dup" "feat: add K to second block"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 30 dup.txt "$c1_dup" "chore: land first block"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-7661-two-equal")"
if [ -n "$row" ] && ! grepq "$row" '^LANDED-ELSEWHERE'; then
    pass "two equal commits, one landed -> present and not LANDED-ELSEWHERE"
else
    fail "two equal commits, one landed -> $row"
fi
rm -rf "$t"

echo "== squash without a key -> STALE, AGED 0, patch-id in evidence =="
t="$(tmpdir)" || exit 1; make_repo "$t/repo"
commit_dated "$t/repo" 60 earlier.md "earlier ticket work" "fix: [${KP}-7662] earlier slice"
git -C "$t/repo" checkout -q -b "feat/${kp}-7662-squash-nokey"
commit_dated "$t/repo" 50 squash.md "squash without key content" "feat: add squash file"
git -C "$t/repo" checkout -q main
git -C "$t/repo" merge -q --squash "feat/${kp}-7662-squash-nokey" >/dev/null
ts_sq=$(( $(date +%s) - 30 * 3600 ))
GIT_AUTHOR_DATE="@$ts_sq +0000" GIT_COMMITTER_DATE="@$ts_sq +0000" git -C "$t/repo" commit -q -m "chore: land change without key"
commit_dated "$t/repo" 10 squash.md $'squash without key content\nlater edit on main' "chore: later edit"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-7662-squash-nokey")"
aged="$(printf '%s' "$row" | cut -f5)"
ev="$(printf '%s' "$row" | cut -f6)"
if grepq "$row" -E '^STALE'$'\t' && [ "$aged" = "0" ] && grepq "$ev" -F 'patch-id'; then
    pass "squash without a key -> STALE, AGED 0, patch-id in evidence"
else
    fail "squash without a key -> $row"
fi
rm -rf "$t"

echo "== branch conflicts with main, key on main landed only top change of file -> STALE, no delete command =="
t="$(tmpdir)" || exit 1; make_repo "$t/repo"
base_part="$(printf 'line%02d\n' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20)"
branch_part="$(printf '%s\n' "$base_part" | sed -e 's/^line02$/line02-top/' -e 's/^line19$/line19-branch/')"
main_top="$(printf '%s\n' "$base_part" | sed -e 's/^line02$/line02-top/')"
main_both="$(printf '%s\n' "$main_top" | sed -e 's/^line19$/line19-main/')"
commit_dated "$t/repo" 0 part.txt "$base_part" "chore: seed part.txt"
git -C "$t/repo" checkout -q -b "fix/${kp}-9121-partial-file"
commit_dated "$t/repo" 0 part.txt "$branch_part" "fix: update top and bottom"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 part.txt "$main_top" "fix: [${KP}-9121] take top change only"
commit_dated "$t/repo" 0 part.txt "$main_both" "chore: change bottom line another way"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
txt="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main 2>&1)"
row="$(tsv_row "$out" "fix/${kp}-9121-partial-file")"
if grepq "$row" -E '^STALE'$'\t' && ! grepq "$txt" -F "git branch -D fix/${kp}-9121-partial-file"; then
    pass "landed in part on same file with key on main -> STALE, no delete command"
else
    fail "landed in part -> row=$row"
fi
rm -rf "$t"

echo "== equal blocks: branch changes second block, main changes first -> not LANDED-ELSEWHERE, no delete command =="
t="$(tmpdir)" || exit 1; make_repo "$t/repo"
base_blk=$'a\nb\nc\nd\ne\nf\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\na\nb\nc\nd\ne\nf'
first_blk=$'a\nb\nc\nK\nd\ne\nf\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\na\nb\nc\nd\ne\nf'
second_blk=$'a\nb\nc\nd\ne\nf\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\na\nb\nc\nK\nd\ne\nf'
commit_dated "$t/repo" 0 blocks.txt "$base_blk" "chore: seed blocks.txt"
git -C "$t/repo" checkout -q -b "feat/${kp}-9122-equal-blocks"
commit_dated "$t/repo" 0 blocks.txt "$second_blk" "feat: add K to second block"
git -C "$t/repo" checkout -q main
commit_dated "$t/repo" 0 blocks.txt "$first_blk" "chore: add K to first block"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
txt="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-9122-equal-blocks")"
if [ -n "$row" ] && ! grepq "$row" '^LANDED-ELSEWHERE' && ! grepq "$txt" -F "git branch -D feat/${kp}-9122-equal-blocks"; then
    pass "equal blocks -> present, not LANDED-ELSEWHERE, no delete command"
else
    fail "equal blocks -> row=$row"
fi
rm -rf "$t"

echo "== main tree unreadable with delete-only branch -> not LANDED-ELSEWHERE, no delete command =="
t="$(tmpdir)" || exit 1; make_repo "$t/repo"
commit_dated "$t/repo" 0 dropme.md "still on main" "chore: add dropme.md"
git -C "$t/repo" checkout -q -b "fix/${kp}-9123-delete-only"
git -C "$t/repo" rm -q dropme.md
git -C "$t/repo" commit -q -m "chore: delete dropme.md"
git -C "$t/repo" checkout -q main
mkdir -p "$t/repo/sub"
commit_dated "$t/repo" 0 sub/extra.md "new folder file" "chore: add sub folder"
sub_oid="$(git -C "$t/repo" rev-parse main:sub)"
rm -f "$t/repo/.git/objects/${sub_oid:0:2}/${sub_oid:2}"
if GIT_INDEX_FILE="$t/check-idx" git -C "$t/repo" read-tree main >/dev/null 2>&1; then
    fail "main unreadable fixture: git read-tree main still succeeded"
fi
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
txt="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main 2>&1)"
row="$(tsv_row "$out" "fix/${kp}-9123-delete-only")"
if [ -n "$row" ] && ! grepq "$row" '^LANDED-ELSEWHERE' && ! grepq "$txt" -F "git branch -D fix/${kp}-9123-delete-only"; then
    pass "main tree unreadable -> present, not LANDED-ELSEWHERE, no delete command"
else
    fail "main tree unreadable -> row=$row"
fi
rm -rf "$t"

echo "== two-commit branch landed as one squash without key, main edits third file -> LANDED-ELSEWHERE, delete command =="
t="$(tmpdir)" || exit 1; make_repo "$t/repo"
git -C "$t/repo" checkout -q -b "feat/${kp}-9124-squash-landed"
commit_dated "$t/repo" 0 sq1.md "first squashed file" "feat: first file"
commit_dated "$t/repo" 0 sq2.md "second squashed file" "feat: second file"
git -C "$t/repo" checkout -q main
git -C "$t/repo" merge -q --squash "feat/${kp}-9124-squash-landed" >/dev/null
git -C "$t/repo" commit -q -m "chore: land both files"
commit_dated "$t/repo" 0 README.md "base changed on main" "chore: change third file"
out="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main --tsv 2>&1)"
txt="$(cd "$t/repo" && bash "$SCRIPT" --no-forge --base main 2>&1)"
row="$(tsv_row "$out" "feat/${kp}-9124-squash-landed")"
if grepq "$row" -E '^LANDED-ELSEWHERE'$'\t' && grepq "$txt" -F "git branch -D feat/${kp}-9124-squash-landed"; then
    pass "landed as squash without key -> LANDED-ELSEWHERE with delete command"
else
    fail "landed as squash -> row=$row"
fi
rm -rf "$t"

echo
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; else echo "$failures FAILURE(S)"; exit 1; fi
