#!/usr/bin/env bash
# verify: fix
# evidence: worktree.sh prune keeps a merged worktree that a T3 thread neither settled nor archived has, or that holds ignored files somebody may need, and still removes a merged worktree with neither.
# mutate: scripts/lib/worktree-inuse.sh::if _worktree_holds "$real" "$path"; then WORKTREE_KEEP_REASON="owned by T3 thread $tid"; return 0; fi
set -u
# not-shown: the live T3 database and the real GitHub PR list, replaced by a made-up database and a stub gh (https://cli.github.com/manual/gh_api)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
[ -f "$ROOT/scripts/worktree.sh" ] || fail "no worktree.sh at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13521.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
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
printf '.claude/\nsecret-notes/\n' >> "$repo/.git/info/exclude"

cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
args="$*"
if grep -q "auth status" <<<"$args"; then exit 0; fi
if grep -q "repo view" <<<"$args"; then echo "owner/repo"; exit 0; fi
if grep -q "api --paginate repos/owner/repo/pulls" <<<"$args"; then
    for b in feat/notes feat/owned feat/free; do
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
mk notes
mk owned
mk free
mkdir -p "$repo/.claude/worktrees/notes/secret-notes"
printf 'n\n' > "$repo/.claude/worktrees/notes/secret-notes/n.txt"
name=statev2.sqlite
db="$w/t3ud/$name"
held="$repo/.claude/worktrees/owned"
python3 -I - "$db" "$held" <<'PY' || fail "made-up T3 database"
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-idle',NULL,NULL,?)", (json.dumps({"worktreePath": sys.argv[2]}),))
con.commit()
PY

echo "1. worktree.sh prune over a scratch repo: three merged trees (ignored notes, an idle thread's, nobody's)"
(cd "$repo" && PATH="$w/bin:$PATH" bash "$ROOT/scripts/worktree.sh" prune </dev/null >/dev/null 2>&1)
state() { if [ -d "$repo/.claude/worktrees/$1" ]; then echo "   $1: kept"; else echo "   $1: pruned"; fi; }
state notes; state owned; state free

[ -f "$repo/.claude/worktrees/notes/secret-notes/n.txt" ] || fail "ignored notes were removed with their worktree"
[ -d "$repo/.claude/worktrees/owned" ] || fail "an idle thread's worktree was removed"
[ ! -d "$repo/.claude/worktrees/free" ] || fail "a merged worktree with no thread and no ignored files was kept"
echo "EVIDENCE-CLAIM holds"
