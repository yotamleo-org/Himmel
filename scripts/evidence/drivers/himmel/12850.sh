#!/usr/bin/env bash
# evidence: the local CodeRabbit adapter deletes a coderabbit-local branch left behind by a dead run, and keeps a live run's branch, a worktree's branch and every other branch
# verify: fix
# mutate: scripts/cr/coderabbit-local.mjs::try { reapOrphanBranches(root); } catch (e) { warn('orphan branches', e); }
set -u
# not-shown: a live CodeRabbit CLI review (https://docs.coderabbit.ai/cli/reference.md), a real failed branch deletion (the fixture plants the branch it would leave) and macOS

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
tree="$PWD"
adapter="$tree/scripts/cr/coderabbit-local.mjs"
[ -f "$adapter" ] || fail "no local CLI adapter"
w="$(mktemp -d "${TMPDIR:?}/ev-12850.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@localhost GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@localhost
repo="$w/repo"
git init -q -b main "$repo" || fail "fixture repo"
git -C "$repo" config core.hooksPath /dev/null || fail "fixture config"
echo one > "$repo/a.txt"
{ git -C "$repo" add . && git -C "$repo" commit -qm base && git -C "$repo" checkout -qb feat; } || fail "fixture base"
echo two > "$repo/a.txt"
git -C "$repo" commit -qam change || fail "fixture change"

cat > "$w/coderabbit" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = usage ]; then
    echo '{"type":"status","phase":"usage","includedReviews":{"state":"available","remaining":5,"limit":10}}'
    exit 0
fi
echo '{"type":"complete","status":"review_completed","findings":0}'
exit 0
STUB
chmod +x "$w/coderabbit" || fail "fixture stub"

sleep 0 & dead=$!
wait "$dead"
kill -0 "$dead" 2>/dev/null && fail "the fixture pid is still alive"

orphan="coderabbit-local/0123456789ab-$dead-1"
kept=("coderabbit-local/0123456789ab-$$-1" coderabbit-local/unrelated "coderabbit-local/0123456789ab-$dead-1.bak" "other/0123456789ab-$dead-1")
inuse="coderabbit-local/0123456789ab-$dead-2"
for b in "$orphan" "${kept[@]}"; do git -C "$repo" branch "$b" || fail "fixture branch $b"; done
git -C "$repo" worktree add -q -b "$inuse" "$w/elsewhere" || fail "fixture worktree"

cat > "$w/drive.mjs" <<'JS'
const { run } = await import(process.argv[2]);
const [cwd, cli, stateDir] = process.argv.slice(3);
const out = run({ cwd, base: 'main', cli, stateDir, classify: () => 'himmel-code' });
console.log(out.outcome);
JS
outcome=$(node "$w/drive.mjs" "$adapter" "$repo" "$w/coderabbit" "$w/state") || fail "the adapter run exited nonzero"
echo "review outcome: $outcome"
[ "$outcome" = completed ] || fail "the review did not complete"

has() { git -C "$repo" show-ref --verify --quiet "refs/heads/$1"; }
bad=""
if has "$orphan"; then echo "orphaned dead-PID branch: still present"; bad="$bad [orphan kept]"; else echo "orphaned dead-PID branch: deleted"; fi
for b in "${kept[@]}" "$inuse" main feat; do
    if has "$b"; then echo "$b: kept"; else echo "$b: DELETED"; bad="$bad [$b deleted]"; fi
done
[ -f "$w/elsewhere/a.txt" ] || bad="$bad [worktree damaged]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
