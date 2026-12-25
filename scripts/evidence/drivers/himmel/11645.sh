#!/usr/bin/env bash
# verify: feature
# evidence: worktree.sh prune removes a merged T3 thread worktree and a stale-locked worktree whose merged PR head is its exact tip, and keeps a stale-locked worktree whose PR head differs.
# mutate: scripts/worktree.sh::mv "$LOCK_FILE" "$LOCK_CLAIM" 2>/dev/null || return 1
set -u
# not-shown: the live GitHub PR list and the real ~/.t3/worktrees, replaced by a scratch repo and a stub gh (https://cli.github.com/manual/gh_api)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
[ -f "$ROOT/scripts/worktree.sh" ] || fail "no worktree.sh at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-11645.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME" "$w/bin"
unset T3_USERDATA T3CODE_HOME
mkdir -p "$HOME/.t3/userdata" || fail "made-up T3 folder"
python3 -I - "$HOME/.t3/userdata/statev2.sqlite" <<'PY' || fail "made-up T3 table"
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
con.commit()
PY

repo="$w/repo"
git init -q --initial-branch=main "$repo" || fail "git init"
git -C "$repo" config user.email ev
git -C "$repo" config user.name t
git -C "$repo" config maintenance.auto false
printf 'base\n' > "$repo/README"
git -C "$repo" add README
git -C "$repo" commit -q -m base
git -C "$repo" remote add origin https://github.com/owner/repo.git
git -C "$repo" update-ref refs/remotes/origin/main main

cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
args="$*"
if grep -q "auth status" <<<"$args"; then exit 0; fi
if grep -q "repo view" <<<"$args"; then echo "owner/repo"; exit 0; fi
if grep -q "api --paginate repos/owner/repo/pulls" <<<"$args"; then
    for b in feat/t3-merged feat/lock-exact feat/lock-moved; do
        tip=$(git rev-parse "refs/heads/$b") || continue
        [ "$b" != feat/lock-moved ] || tip=0000000000000000000000000000000000000001
        printf 'owner/repo\t%s\tmerged\t%s\n' "$b" "$tip"
    done
fi
exit 0
STUB
chmod +x "$w/bin/gh"

mk() {
    mkdir -p "$(dirname "$1")"
    git -C "$repo" worktree add -q "$1" -b "$2" || fail "worktree add $2"
    printf 'x\n' > "$1/work.txt"
    git -C "$1" add work.txt
    git -C "$1" commit -q -m "work $2"
}
t3="$w/.t3/worktrees/proj/t3-merged"
exact="$w/wt-lock-exact"
moved="$w/wt-lock-moved"
mk "$t3" feat/t3-merged
mk "$exact" feat/lock-exact
mk "$moved" feat/lock-moved
git -C "$repo" worktree lock "$exact" || fail "lock $exact"
git -C "$repo" worktree lock "$moved" || fail "lock $moved"

echo "1. worktree.sh prune over a scratch repo: one merged T3 tree, two stale-locked trees"
(cd "$repo" && PATH="$w/bin:$PATH" bash "$ROOT/scripts/worktree.sh" prune </dev/null >/dev/null 2>&1)
state() { if [ -d "$2" ]; then echo "   $1: kept"; else echo "   $1: pruned"; fi; }
state t3 "$t3"; state exact "$exact"; state moved "$moved"

[ ! -d "$t3" ] || fail "the merged T3 thread worktree was skipped"
[ ! -d "$exact" ] || fail "the stale-locked worktree with a merged PR at its exact head was skipped"
[ -d "$moved" ] || fail "a stale-locked worktree whose PR head differs was removed"
echo "EVIDENCE-CLAIM holds"
