#!/usr/bin/env bash
# evidence: ready-check --target judges the named repository (from any directory inside it) instead of HIMMEL_REPO, and refuses a target outside a git work tree or given twice.
# not-shown: real GitHub (gh is a stub), the full READY run and item 16 ledger reads (only --outside is driven), macOS
# mutate: scripts/handover/chief-kit/ready-check.sh::[ -z "$TARGET" ] || { usage; echo "ready-check: --target is given once" >&2; exit 2; }
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
root="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12999.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w" GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GH_REPO

for r in himmel other; do
    git init -q "$w/$r" || setup "no $r repository"
    git -C "$w/$r" remote add origin "https://github.com/fixture/$r.git" || setup "no $r origin"
    echo "fixture/$r" > "$w/$r/.slug"
done
mkdir -p "$w/other/sub" "$w/nowhere" || setup "no fixture directories"

cat > "$w/gh" <<'STUB'
#!/usr/bin/env bash
head=$(printf '1%.0s' {1..40})
case "$1 $2" in
    "repo view") slug=$(cat .slug 2>/dev/null) || exit 1; echo "$slug main" ;;
    "api repos/"*) echo "$head" ;;
    "api graphql")
        repo=""
        for a in "$@"; do case "$a" in r=*) repo="${a#r=}" ;; esac; done
        case "$repo" in
            himmel) fork=false type=Bot ;;
            other) fork=true type=User ;;
            *) exit 1 ;;
        esac
        jq -n --arg h "$head" --arg t "$type" --argjson f "$fork" '{data:{repository:{p7:{
            number:7, headRefOid:$h, mergeStateStatus:"CLEAN", body:"", state:"OPEN", isCrossRepository:$f,
            author:{__typename:$t, login:"someone"},
            commits:{nodes:[{commit:{oid:$h, messageHeadline:"x", messageBody:"", parents:{totalCount:1}}}], pageInfo:{hasNextPage:false}},
            reviewThreads:{nodes:[], pageInfo:{hasNextPage:false}},
            statusCheckRollup:null}}}}' ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$w/gh"
export GH_CMD="$w/gh" HIMMEL_REPO="$w/himmel"

check_dir="$root/scripts/handover/chief-kit"
run() {
    local cwd="$1" cache
    shift
    cache="$(mktemp -d "$w/cache.XXXXXX")" || setup "no cache directory" # prim-ok: inside the driver's own scratch directory
    out="$(cd "$cwd" && GH_PR_SNAPSHOT_CACHE_DIR="$cache" bash "$check_dir/ready-check.sh" "$@" 2>&1)"
    rc=$?
}

run "$w/nowhere" --outside 7
[ "$rc:$out" = "0:outside-pr: no" ] || fail "without --target, HIMMEL_REPO's PR was not judged (exit $rc)"
echo "no --target: judges HIMMEL_REPO: $out"

run "$w/nowhere" --target "$w/other/sub" --outside 7
[ "$rc:$out" = "0:outside-pr: yes" ] || fail "--target did not judge the named repository (exit $rc)"
echo "--target <other repo>/sub: judges the other repo: $out"

run "$w/himmel" --target "$w/nowhere" --outside 7
[ "$rc" = 2 ] || fail "a target outside a git work tree was not refused (exit $rc)"
case "$out" in *"is not inside a git work tree; nothing was judged"*) ;; *) fail "the refusal did not say why" ;; esac
echo "--target outside a work tree: refused, exit 2"

run "$w/nowhere" --target "$w/other" --target "$w/himmel" --outside 7
[ "$rc" = 2 ] || fail "a repeated --target was not refused (exit $rc)"
case "$out" in *"--target is given once"*) ;; *) fail "the repeat refusal did not say why" ;; esac
echo "--target given twice: refused, exit 2"

echo "EVIDENCE-CLAIM holds"
