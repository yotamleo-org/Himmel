#!/usr/bin/env bash
# evidence: At most four commits of one repository run their commit checks at once, across worktrees; a fifth waits for a free place and then runs its checks too.
# verify: fix
# mutate: scripts/hooks/commit-slot.sh::flock -n 9 || rc=$?
# not-shown: macOS, a station without flock, how much processor time this saves, and the line in the hook of an existing checkout, which only the next setup run adds (https://man7.org/linux/man-pages/man1/flock.1.html).
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
work="$(mktemp -d "${TMPDIR:?}/ev-14124-slots.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
pids=()
# shellcheck disable=SC2329
cleanup() {
    : >"$work/go"
    [ "${#pids[@]}" -eq 0 ] || wait "${pids[@]}" 2>/dev/null
    rm -rf "$work"
}
trap cleanup EXIT

unset HIMMEL_COMMIT_SLOT
for var in $(git rev-parse --local-env-vars); do unset "$var"; done
export GIT_AUTHOR_NAME=ev GIT_AUTHOR_EMAIL=ev@example.invalid GIT_COMMITTER_NAME=ev GIT_COMMITTER_EMAIL=ev@example.invalid

repo="$work/repo"
git init -q "$repo" || fail "no fixture repository"
mkdir -p "$repo/scripts/hooks" "$repo/scripts/lib" "$work/running"
for f in scripts/hooks/commit-slot.sh scripts/lib/git-clean.sh; do
    [ ! -f "$root/$f" ] || cp "$root/$f" "$repo/$f" || fail "cannot copy $f"
done
echo base >"$repo/base"
git -C "$repo" add -A || fail "cannot stage the fixture"
git -C "$repo" -c core.hooksPath=/dev/null commit -qm base || fail "no first commit"
git -C "$repo" config core.hooksPath "$repo/.git/hooks" || fail "no hooks path"

mkdir -p "$repo/.git/hooks"
cat >"$repo/.git/hooks/pre-commit" <<HOOK
#!/usr/bin/env bash
: >"$work/running/\$\$"
t=0
while [ ! -e "$work/go" ] && [ "\$t" -lt 900 ]; do sleep 0.2; t=\$((t + 1)); done
HOOK
chmod +x "$repo/.git/hooks/pre-commit"
if grep -q 'scripts/hooks/install-commit-slots\.sh"; then$' "$root/scripts/setup.sh"; then
    (cd "$repo" && bash "$root/scripts/hooks/install-commit-slots.sh") || fail "the slot line was not added"
fi

for n in 1 2 3 4 5; do
    git -C "$repo" worktree add -q "$work/wt$n" -b "b$n" || fail "no worktree $n"
done
for n in 1 2 3 4 5; do
    git -C "$work/wt$n" commit -q --allow-empty -m "c$n" >"$work/c$n.log" 2>&1 &
    pids+=("$!")
done

running() { find "$work/running" -type f | wc -l; }
t=0
while [ "$(running)" -lt 4 ] && [ "$t" -lt 300 ]; do sleep 0.2; t=$((t + 1)); done
[ "$(running)" -ge 4 ] || fail "fewer than four commits reached their checks"
t=0
while [ "$(running)" -lt 5 ] && [ "$t" -lt 100 ]; do sleep 0.2; t=$((t + 1)); done
at_once=$(running)
echo "commits running their checks at once, of 5 started: $at_once"

: >"$work/go"
bad=0
for i in 0 1 2 3 4; do
    wait "${pids[$i]}" || { bad=1; sed 's/^/   /' "$work/c$((i + 1)).log"; }
done
pids=()
echo "commits whose checks ran, after all finished: $(running)"

[ "$at_once" -le 4 ] || fail "$at_once commits ran their checks at once"
[ "$bad" -eq 0 ] || fail "a commit failed"
[ "$(running)" -eq 5 ] || fail "not every commit ran its checks"
echo "EVIDENCE-CLAIM holds"
