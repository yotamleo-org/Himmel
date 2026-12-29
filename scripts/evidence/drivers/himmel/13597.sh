#!/usr/bin/env bash
# verify: fix
# evidence: worktree.sh prune removes a finished worktree that holds only installed packages and an empty .done marker, keeps one with a file somebody wrote and names the file, keeps one a process works in, and removes a clean detached one.
# mutate: scripts/lib/worktree-inuse.sh::.done*|.new) [ -f
set -u
# not-shown: the live T3 database and the real GitHub PR list, replaced by a made-up database and a stub gh (https://cli.github.com/manual/gh_api)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
[ -f "$ROOT/scripts/worktree.sh" ] || fail "no worktree.sh at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13597.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
holder=""
trap '[ -z "$holder" ] || kill "$holder" 2>/dev/null; rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch path"
export HOME="$w/home" T3_USERDATA="$w/t3ud"
mkdir -p "$HOME" "$w/bin" "$T3_USERDATA"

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
mkdir -p "$repo/.git/info"
printf '.claude/\nnode_modules/\n' >> "$repo/.git/info/exclude"

cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
args="$*"
if grep -q "auth status" <<<"$args"; then exit 0; fi
if grep -q "repo view" <<<"$args"; then echo "owner/repo"; exit 0; fi
if grep -q "api --paginate repos/owner/repo/pulls" <<<"$args"; then
    for b in feat/packages feat/unsaved feat/inuse; do
        tip=$(git rev-parse "refs/heads/$b") || continue
        printf 'owner/repo\t%s\tmerged\t%s\n' "$b" "$tip"
    done
fi
exit 0
STUB
chmod +x "$w/bin/gh"

mk() {
    git -C "$repo" worktree add -q "$repo/.claude/worktrees/$1" -b "feat/$1" || fail "worktree add $1"
    printf '%s\n' "$1" > "$repo/.claude/worktrees/$1/$1.txt"
    git -C "$repo/.claude/worktrees/$1" add "$1.txt"
    git -C "$repo/.claude/worktrees/$1" commit -q -m "work $1"
}
mk packages
mk unsaved
mk inuse
git -C "$repo" worktree add -q --detach "$repo/.claude/worktrees/detached" main || fail "worktree add detached"
mkdir -p "$repo/.claude/worktrees/packages/node_modules/lib"
printf 'x\n' > "$repo/.claude/worktrees/packages/node_modules/lib/index.js"
: > "$repo/.claude/worktrees/packages/.done"
printf 'my draft\n' > "$repo/.claude/worktrees/unsaved/.pr-body.txt"
(cd "$repo/.claude/worktrees/inuse" && exec sleep 120) &
holder=$!
name=statev2.sqlite
python3 -I - "$w/t3ud/$name" <<'PY' || fail "made-up T3 database"
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
con.commit()
PY

echo "1. worktree.sh prune over a scratch repo: packages and an empty marker,a hand-written file, a process inside, detached"
out=$(cd "$repo" && PATH="$w/bin:$PATH" WORKTREE_ORPHAN_HOURS=0 bash "$ROOT/scripts/worktree.sh" prune </dev/null 2>&1) || fail "prune itself failed"
state() { if [ -d "$repo/.claude/worktrees/$1" ]; then echo "   $1: kept"; else echo "   $1: pruned"; fi; }
state packages; state unsaved; state inuse; state detached
printf '%s\n' "$out" | grep -F 'feat/unsaved has' | sed "s|$w/||g"
printf '%s\n' "$out" | grep -F 'T3 threads'
grep -F 'feat/inuse' <<<"$out" | grep -F 'live process' >/dev/null || fail "the worktree in use was not kept for its process" # pipefail-ok: this script sets no pipefail

[ ! -d "$repo/.claude/worktrees/packages" ] || fail "a finished worktree with only packages was kept"
[ -f "$repo/.claude/worktrees/unsaved/.pr-body.txt" ] || fail "a hand-written file was removed with its worktree"
named=$(grep -F 'feat/unsaved has' <<<"$out")
grep -qF '.pr-body.txt' <<<"$named" || fail "the kept file is not named"
[ -d "$repo/.claude/worktrees/inuse" ] || fail "a worktree in use was removed"
[ ! -d "$repo/.claude/worktrees/detached" ] || fail "a clean detached worktree was kept"
echo "EVIDENCE-CLAIM holds"
