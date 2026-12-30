#!/usr/bin/env bash
# Hermetic test for option B: clean-garden.sh's fleet-wide prune
# skips a merged worktree whose worker still holds a FRESH
# scripts/handover/queue-lock.sh lock on its own handover doc (resume_cwd:
# frontmatter naming that worktree). Temp git repo + real worktrees + a fake
# handover root + real queue-lock.sh locks. Pattern follows
# scripts/test-clean-only.sh.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLEAN_GARDEN="$SCRIPT_DIR/worktree.sh"
QUEUE_LOCK="$SCRIPT_DIR/handover/queue-lock.sh"

PASS=0
FAIL=0
TMP_ROOT=""

# shellcheck disable=SC2317,SC2329  # invoked indirectly via `trap cleanup EXIT`
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

bad() { echo "  FATAL SETUP: $1" >&2; exit 1; }
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }
expect() {
    local label="$1" out="$2"; shift 2
    if "$@"; then pass "$label"; else fail "$label" "$out"; fi
}
is_dir() { [ -d "$1" ]; }
is_gone() { [ ! -d "$1" ]; }
rc_of() { printf '%s\n' "$1" | sed -n 's/^rc=//p' | tail -1; }
rc_is() { [ "$(rc_of "$1")" = "$2" ]; }
rc_nonzero() { [ "$(rc_of "$1")" != "0" ]; }

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/himmel-clean-fresh-lock.XXXXXX")
[ -d "$TMP_ROOT" ] || { echo "setup: mktemp -d failed" >&2; exit 1; }
# shellcheck source=scripts/lib/canon-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/canon-path.sh"
# shellcheck source=scripts/lib/testlib-fixture-root-guard.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/testlib-fixture-root-guard.sh"
CANON_ROOT=$(canon_path "$TMP_ROOT") || { echo "setup: canon_path failed" >&2; exit 1; }
TMP_ROOT="$CANON_ROOT"
export HOME="$TMP_ROOT/home" TMPDIR="$TMP_ROOT/tmp" HIMMEL_WORKTREE_LOG_DIR="$TMP_ROOT/worktree-logs"
mkdir -p "$HOME" "$TMPDIR" || { echo "setup: cannot make the fixture home" >&2; exit 1; }
unset T3CODE_HOME T3_USERDATA CLAUDE_CONFIG_DIR HIMMEL_INSTALLED_PLUGINS_JSON
cd "$TMP_ROOT" || exit 1

REPO="$TMP_ROOT/repo"
git init -q --initial-branch=main "$REPO" 2>/dev/null || {
    git init -q "$REPO"
    git -C "$REPO" symbolic-ref HEAD refs/heads/main || true
}
git -C "$REPO" config user.email t@test.com
git -C "$REPO" config user.name t
git -C "$REPO" config maintenance.auto false
printf 'base\n' > "$REPO/README"
git -C "$REPO" add README
git -C "$REPO" commit -q -m "base"
git -C "$REPO" branch -m main 2>/dev/null || true
git -C "$REPO" remote add origin https://github.com/owner/repo.git
git -C "$REPO" update-ref refs/remotes/origin/main main

STUB_DIR="$TMP_ROOT/bin"
mkdir -p "$STUB_DIR"
cat > "$STUB_DIR/gql.sh" <<'GQL'
#!/usr/bin/env bash
rows="$(git for-each-ref --format='%(refname:short) %(objectname)' refs/heads/feat \
    | jq -Rn '[inputs | split(" ") | {headRefName: .[0], number: 1, state: "MERGED", headRefOid: .[1], baseRefName: "main"}]')"
names=""; oids=""; q=""
while [ $# -gt 0 ]; do
    case "$1" in
        -f) case "$2" in
                n[0-9]*=*) names="$names$2"$'\n' ;;
                o[0-9]*=*) oids="$oids$2"$'\n' ;;
                query=*) q="${2#query=}" ;;
            esac; shift 2 ;;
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
gql_validate "$names" "$oids" "$q" || exit 1
jq -n --argjson r "$rows" --arg names "$names" --arg oids "$oids" '
    ($names | split("\n") | map(select(length > 0) | capture("^n(?<k>[0-9]+)=(?<v>.*)$"))) as $n
    | ($oids | split("\n") | map(select(length > 0) | capture("^o(?<k>[0-9]+)=(?<v>.*)$"))) as $o
    | {data: {repository: ([$n[] | . as $x
          | ($o | map(select(.k == $x.k))[0].v) as $sha
          | {key: "b\($x.k)", value: {pageInfo: {hasNextPage: false}, nodes: [$r[] | select(.headRefName == $x.v)]}},
            {key: "t\($x.k)", value: {associatedPullRequests: {pageInfo: {hasNextPage: false}, nodes: [$r[] | select(.headRefOid == $sha)]}}}] | from_entries)}}'
GQL
cat > "$STUB_DIR/gh" <<'STUB'
#!/usr/bin/env bash
# pipefail-ok: this stub has its own shebang and never sets pipefail itself,
# so each `if echo … | grep -q …` below checks only grep's exit status (the
# pipeline's last command) — an earlier change does not reach a shell that never
# opted into pipefail.
args="$*"
if grep -q "auth status" <<<"$args"; then exit 0; fi
if grep -q "repo view" <<<"$args"; then echo "owner/repo"; exit 0; fi
if grep -q "api graphql" <<<"$args"; then
    exec bash "$(dirname "$0")/gql.sh" "$@"
fi
if grep -q "api --paginate repos/owner/repo/pulls" <<<"$args"; then
    while IFS=' ' read -r branch sha; do
        printf 'owner/repo\t%s\tmerged\t%s\n' "$branch" "$sha"
    done < <(git for-each-ref --format='%(refname:short) %(objectname)' refs/heads/feat)
    exit 0
fi
if grep -q "pr list" <<<"$args"; then
    git for-each-ref --format='%(refname:short) %(objectname)' refs/heads/feat \
        | jq -Rn '[inputs | split(" ") | {headRefName: .[0], number: 1, state: "MERGED", headRefOid: .[1], baseRefName: "main"}]'
    exit 0
fi
if grep -q -- <<<"$args" "--state merged"; then echo "1"; exit 0; fi
if grep -q -- <<<"$args" "--state open"; then exit 0; fi
exit 0
STUB
chmod +x "$STUB_DIR/gh"

mk_wt() {
    local name="$1" branch="$2"
    local path="$TMP_ROOT/$name"
    git -C "$REPO" worktree add -q "$path" -b "$branch" >/dev/null 2>&1 \
        || bad "mk_wt($name): git worktree add failed"
    [ -d "$path" ] || bad "mk_wt($name): worktree dir missing after add"
    local wt_list
    wt_list=$(git -C "$REPO" worktree list | grep -F "$path")
    [ -n "$wt_list" ] \
        || bad "mk_wt($name): worktree not registered in git worktree list"
    echo "$path"
}

HANDOVER_ROOT="$TMP_ROOT/handover-root"
mkdir -p "$HANDOVER_ROOT"

mk_doc() {
    local name="$1" cwd="$2" doc="$HANDOVER_ROOT/$1"
    cat > "$doc" <<EOF
---
resume_cwd: $cwd
template_version: 3
---

# fixture doc
EOF
    printf '%s' "$doc"
}

lock_fresh() {
    HANDOVER_DIR="$HANDOVER_ROOT" bash "$QUEUE_LOCK" acquire "$1" "fixture-fresh-$$" >/dev/null 2>&1 \
        || bad "lock_fresh($1): queue-lock acquire failed"
}

lock_stale() {
    local doc="$1"
    HANDOVER_DIR="$HANDOVER_ROOT" bash "$QUEUE_LOCK" acquire "$doc" "fixture-stale-$$" >/dev/null 2>&1 \
        || bad "lock_stale($doc): queue-lock acquire failed"
    local slug lockdir
    slug=$(printf '%s' "${doc#"$HANDOVER_ROOT"/}" | sed 's/\.md$//; s#/#__#g' | tr -c 'A-Za-z0-9_-' '-')
    lockdir="$HANDOVER_ROOT/.locks/queue/$slug.lock"
    [ -d "$lockdir" ] || bad "lock_stale($doc): lock dir missing after acquire"
    printf '{"session":"fixture-stale-%s","host":"h","handover":"%s","started":"2020-01-01T00:00:00Z","heartbeat":"2020-01-01T00:00:00Z"}\n' "$$" "$doc" \
        > "$lockdir/owner.json" \
        || bad "lock_stale($doc): owner.json backdate write failed"
    grep -q '"heartbeat":"2020-01-01T00:00:00Z"' "$lockdir/owner.json" \
        || bad "lock_stale($doc): owner.json backdate did not persist"
}

run_clean() {
    frg_check "$TMP_ROOT" "$REPO" || return 1
    (
        export PATH="${STUB_DIR}:${PATH}"
        export HANDOVER_DIR="$HANDOVER_ROOT"
        cd "$REPO" || exit 1
        set +e
        out=$(bash "$CLEAN_GARDEN" prune "$@" 2>&1)
        rc=$?
        printf '%s\nrc=%s\n' "$out" "$rc"
    )
}

WT_FRESH=$(mk_wt wt-fresh feat/fresh) || exit 1
WT_STALE=$(mk_wt wt-stale feat/stale) || exit 1
WT_FREE=$(mk_wt wt-free feat/free) || exit 1
WT_ONLY=$(mk_wt wt-only feat/only) || exit 1
WT_QUOTED_DQ=$(mk_wt wt-quoted-dq feat/quoted-dq) || exit 1
WT_QUOTED_SQ=$(mk_wt wt-quoted-sq feat/quoted-sq) || exit 1

DOC_FRESH=$(mk_doc doc-fresh.md "$WT_FRESH")
DOC_STALE=$(mk_doc doc-stale.md "$WT_STALE")
DOC_ONLY=$(mk_doc doc-only.md "$WT_ONLY")
mk_doc doc-free.md "$WT_FREE" >/dev/null
DOC_QUOTED_DQ=$(mk_doc doc-quoted-dq.md "\"$WT_QUOTED_DQ\"")
DOC_QUOTED_SQ=$(mk_doc doc-quoted-sq.md "'$WT_QUOTED_SQ'")

lock_fresh "$DOC_FRESH"
lock_stale "$DOC_STALE"
lock_fresh "$DOC_ONLY"
lock_fresh "$DOC_QUOTED_DQ"
lock_fresh "$DOC_QUOTED_SQ"

echo "CASE 1: FRESH lock blocks the fleet-wide sweep"
out=$(run_clean --prune-only)
expect "1: FRESH-locked worktree survives" "$out" is_dir "$WT_FRESH"
expect "1: reason names the worker doc" "$out" grepq "$out" "FRESH queue lock"
expect "1: reason line cites the doc path" "$out" grepq "$out" -F "$DOC_FRESH"

echo "CASE 1Q: FRESH lock survives a quoted resume_cwd: value"
expect "1q: double-quoted resume_cwd survives" "$out" is_dir "$WT_QUOTED_DQ"
expect "1q: double-quoted reason cites the doc path" "$out" grepq "$out" -F "$DOC_QUOTED_DQ"
expect "1q: single-quoted resume_cwd survives" "$out" is_dir "$WT_QUOTED_SQ"
expect "1q: single-quoted reason cites the doc path" "$out" grepq "$out" -F "$DOC_QUOTED_SQ"

tok_dq=$(HANDOVER_DIR="$HANDOVER_ROOT" bash "$QUEUE_LOCK" status "$DOC_QUOTED_DQ" 2>/dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p')
HANDOVER_DIR="$HANDOVER_ROOT" bash "$QUEUE_LOCK" release "$DOC_QUOTED_DQ" "$tok_dq" >/dev/null 2>&1
tok_sq=$(HANDOVER_DIR="$HANDOVER_ROOT" bash "$QUEUE_LOCK" status "$DOC_QUOTED_SQ" 2>/dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p')
HANDOVER_DIR="$HANDOVER_ROOT" bash "$QUEUE_LOCK" release "$DOC_QUOTED_SQ" "$tok_sq" >/dev/null 2>&1
run_clean --prune-only >/dev/null

echo "CONTROL: STALE lock is pruned as before"
expect "2: STALE-locked worktree pruned" "$out" is_gone "$WT_STALE"

echo "CONTROL: free (unlocked) worktree is pruned as before"
expect "3: unlocked worktree pruned" "$out" is_gone "$WT_FREE"

echo "CASE 4: --only on a FRESH-locked worktree"
out=$(run_clean --only "$WT_ONLY")
expect "4: rc nonzero" "$out" rc_nonzero "$out"
expect "4: worktree kept" "$out" is_dir "$WT_ONLY"
expect "4: same FRESH-lock reason" "$out" grepq "$out" "FRESH queue lock"

echo "CASE 4B: --only --pr-cache on a FRESH-locked worktree"
PC_FILE="$TMP_ROOT/pc-only.txt"
printf '# nwo=owner/repo\n# scope=branch feat/only\nowner/repo\tfeat/only\tmerged\t%s\n# complete rows=1\n' \
    "$(git -C "$WT_ONLY" rev-parse HEAD)" > "$PC_FILE"
out=$(run_clean --only "$WT_ONLY" --pr-cache "$PC_FILE")
expect "4b: rc nonzero with a cache file" "$out" rc_nonzero "$out"
expect "4b: worktree kept with a cache file" "$out" is_dir "$WT_ONLY"
expect "4b: same FRESH-lock reason with a cache file" "$out" grepq "$out" "FRESH queue lock"

echo "CASE 5: released lock, sweep prunes"
tok=$(HANDOVER_DIR="$HANDOVER_ROOT" bash "$QUEUE_LOCK" status "$DOC_FRESH" 2>/dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p')
HANDOVER_DIR="$HANDOVER_ROOT" bash "$QUEUE_LOCK" release "$DOC_FRESH" "$tok" >/dev/null 2>&1
out=$(run_clean --prune-only)
expect "5: previously FRESH-locked worktree pruned once released" "$out" is_gone "$WT_FRESH"

echo "CASE 6: --health output unchanged"
tok_only=$(HANDOVER_DIR="$HANDOVER_ROOT" bash "$QUEUE_LOCK" status "$DOC_ONLY" 2>/dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p')
HANDOVER_DIR="$HANDOVER_ROOT" bash "$QUEUE_LOCK" release "$DOC_ONLY" "$tok_only" >/dev/null 2>&1
out=$(run_clean --only "$WT_ONLY" --pr-cache "$PC_FILE")
expect "4b control: the released worktree prunes with the same cache file" "$out" is_gone "$WT_ONLY"
run_clean --prune-only >/dev/null
out=$(run_clean --health)
expect "6: --health rc=0 (no alarms) once every FRESH-lock skip resolves" "$out" rc_is "$out" 0

echo "CASE 7: --dry-run never lists a held merged tree as would-prune"
WT_R4=$(mk_wt wt-r4 feat/r4) || exit 1
DOC_R4=$(mk_doc doc-r4.md "$WT_R4")
lock_fresh "$DOC_R4"
out=$(run_clean --dry-run --prune-only)
expect "11433d R4: the FRESH-locked tree is not planned for prune" "$out" test "$(grep -c -F "would prune feat/r4" <<<"$out")" = 0
expect "11433d R4: it is counted as skipped" "$out" grepq "$out" -F "0 pruned, 0 partial, 1 skipped, 0 failed"
expect "11433d R4: the dry run names the FRESH lock" "$out" grepq "$out" "FRESH queue lock"
expect "11433d R4: the tree is untouched" "$out" is_dir "$WT_R4"
tok_r4=$(HANDOVER_DIR="$HANDOVER_ROOT" bash "$QUEUE_LOCK" status "$DOC_R4" 2>/dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p')
HANDOVER_DIR="$HANDOVER_ROOT" bash "$QUEUE_LOCK" release "$DOC_R4" "$tok_r4" >/dev/null 2>&1
out=$(run_clean --dry-run --prune-only)
expect "11433d R4 control: once released, the dry run plans it" "$out" grepq "$out" -F "would prune feat/r4"
run_clean --prune-only >/dev/null

if [ -d /proc/self ]; then
    WT_R4B=$(mk_wt wt-r4b feat/r4b) || exit 1
    ( cd "$WT_R4B" && exec sleep 60 ) &
    R4B_PID=$!
    sleep 0.3
    out=$(run_clean --dry-run --prune-only)
    expect "11433d2 R4b: a tree with a live process is not planned for prune" "$out" test "$(grep -c -F "would prune feat/r4b" <<<"$out")" = 0
    expect "11433d2 R4b: it is counted as skipped" "$out" grepq "$out" -F "0 pruned, 0 partial, 1 skipped, 0 failed"
    kill "$R4B_PID" 2>/dev/null || true
    wait "$R4B_PID" 2>/dev/null || true
    out=$(run_clean --dry-run --prune-only)
    expect "11433d2 R4b control: with no process the dry run plans it" "$out" grepq "$out" -F "would prune feat/r4b"
else
    echo "  SKIP: 11433d2 R4b: no /proc on this platform"
fi

echo
echo "test-clean-fresh-lock: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
