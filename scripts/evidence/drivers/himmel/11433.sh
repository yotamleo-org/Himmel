#!/usr/bin/env bash
# evidence: a worktree prune that starts while another one holds the repository's prune lock removes nothing and says it is skipped, and the same prune removes the tree once the lock is free.
# verify: fix
# mutate: scripts/worktree.sh::lib/flock.sh" || exit 2
set -u
# not-shown: the room check of a wave (test-gen-briefs.sh), the lock on each tree, --lock-wait, the prune inside `new`, and the perl fallback where flock (https://linux.die.net/man/1/flock) is missing.

repo="${EVIDENCE_REPO:-$PWD}"

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev11433.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
holder=""
trap 'if [ -n "$holder" ]; then : >"$tmp/release"; wait "$holder" 2>/dev/null; fi; rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd -P)"
main="$tmp/main"
mkdir -p "$tmp/home" "$tmp/handover" "$tmp/config"
export HOME="$tmp/home" HANDOVER_DIR="$tmp/handover" HIMMEL_CONFIG_DIR="$tmp/config"
export GIT_CONFIG_NOSYSTEM=1

git init -q "$main" || fail "the fixture repository could not be made"
git -C "$main" config user.email fixture
git -C "$main" config user.name fixture
git -C "$main" commit -q --allow-empty -m base || fail "the fixture commit failed"
git -C "$main" remote add origin https://github.com/owner/repo.git
wt="$main/.claude/worktrees/done"
git -C "$main" worktree add -q -b feat/done "$wt" || fail "the fixture worktree could not be added"
git -C "$wt" commit -q --allow-empty -m work || fail "the fixture work commit failed"
printf '# nwo=owner/repo\n# scope=all\nowner/repo\tfeat/done\tmerged\t%s\n# complete rows=1\n' \
    "$(git -C "$wt" rev-parse HEAD)" >"$tmp/prs"

# shellcheck disable=SC1091
. "$repo/scripts/lib/flock.sh" || fail "the lock helper could not be loaded"
(
    exec 5>"$main/.git/himmel-worktree-prune.lock"
    himmel_flock -n 5 || exit 1
    : >"$tmp/held"
    i=0
    while [ ! -e "$tmp/release" ] && [ "$i" -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
) &
holder=$!
n=0
while [ ! -e "$tmp/held" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
[ -e "$tmp/held" ] || fail "the fixture lock was never held"

prune() { (cd "$main" && bash "$repo/scripts/worktree.sh" prune --pr-cache "$tmp/prs" </dev/null 2>&1); }

echo "1. prune while the lock is held"
out="$(prune)" || fail "the prune beside a held lock did not exit 0"
printf '%s\n' "$out" | sed "s|$tmp|<tmp>|g"
[ -d "$wt" ] || fail "the prune beside a held lock removed the merged tree"
printf '%s\n' "$out" | grep -qF "another prune holds the lock — skipped" || fail "the prune beside a held lock did not say it was skipped"

: >"$tmp/release"
wait "$holder" 2>/dev/null
holder=""

echo "2. the same prune once the lock is free"
out="$(prune)" || fail "the prune with a free lock did not exit 0"
printf '%s\n' "$out" | sed "s|$tmp|<tmp>|g"
[ ! -d "$wt" ] || fail "the prune with a free lock kept the merged tree"

echo "EVIDENCE-CLAIM holds"
