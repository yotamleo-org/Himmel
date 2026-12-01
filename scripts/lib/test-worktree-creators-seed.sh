#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-worktree-creators-seed.sh - given scopes, slice S2b-2: every file under scripts/ that adds a
# git worktree is in exactly one class below, and every seeded one calls seed-worktree-local.sh.
# An early finder, not the guard: a worktree without the trio fails launch-guard. Prompt text
# outside scripts/ is not linted.
set -uo pipefail

W=$(cd "$(dirname "$0")/../.." && pwd) || exit 1
fails=0
pass() { echo "ok - $1"; }
fail() { echo "FAIL - $1"; fails=$((fails+1)); }

CLASSES='
seeded scripts/_new-worktree.sh
seeded scripts/handover/chief-kit/series-next.sh
seeded scripts/handover/chief-kit/shepherd.sh
seeded scripts/telegram/dispatch-lane.sh
seeded scripts/telegram/spawn-claudex.ts
seeded scripts/eval/lane-quality/run.sh
seeded scripts/eval/graphify-ab/run.sh
no-session scripts/ci/knockout-gate.sh
no-session scripts/graphify/graph-cadence.sh
no-session scripts/eval/guard-corpus/diff
no-session scripts/eval/lane-quality/prune-history.sh
no-session scripts/eval/sandbox-poc/probe.sh
no-session scripts/eval/worktree-latency-curve.sh
no-session scripts/hermes/parity-measure.py
no-session scripts/eval/review-panel/run.sh
remote scripts/lanes/cloud-route.mjs
text-only scripts/worktree.sh
text-only scripts/ci/run-shell-tests.sh
text-only scripts/handover/merge-on-green.sh
text-only scripts/himmelctl/bin.js
text-only scripts/hooks/block-write-into-main-checkout.sh
text-only scripts/hooks/check-hookspath.sh
text-only scripts/hooks/check-worktree-isolation.sh
text-only scripts/hooks/install-main-ref-transaction.sh
text-only scripts/lib/shared-branch-lock.sh
text-only scripts/telegram/spawn-common.ts
fixture scripts/telegram/fixture-repo.ts
'

lint() {
  local root="$1" classes="$2" hits f class bad=0 code
  hits=$(git -C "$root" grep -lE 'git( -C [^ ]+)? worktree add|["'"'"']worktree["'"'"'], *["'"'"']add["'"'"']' -- scripts \
    ':(exclude,glob)**/test-*' ':(exclude,glob)**/*.test.*' ':(exclude,glob)**/tests/**' \
    ':(exclude,glob)**/fixtures/**' ':(exclude,glob)**/lib-test-*') || { echo "no creator found: the search is broken"; return 1; }
  while IFS= read -r f; do
    class=$(printf '%s\n' "$classes" | awk -v f="$f" '$2 == f { print $1 }')
    case "$class" in
      '') echo "unclassed: $f"; bad=1 ;;
      seeded)
        code=$(grep -vE '^[[:space:]]*(#|//)' "$root/$f")
        case "$f" in
          *.ts) [ "$(printf '%s\n' "$code" | grep -c 'seedWorktreeLocal(absCwd, worktree)')" -gt 0 ] && printf '%s\n' "$code" | grep -qF '"seed-worktree-local.sh"' ;;
          *) printf '%s\n' "$code" | grep -qE '(bash|^[[:space:]]*) .*seed-worktree-local\.sh' ;;
        esac || { echo "seeded but no seed call: $f"; bad=1; } ;;
      *' '*|*$'\n'*) echo "classed twice: $f"; bad=1 ;;
    esac
  done <<<"$hits"
  while read -r class f; do
    [ -n "$f" ] || continue
    [ "$(printf '%s\n' "$hits" | grep -cxF "$f")" = 1 ] || { echo "classed $class but no longer a hit: $f"; bad=1; }
  done <<<"$classes"
  return "$bad"
}

out=$(lint "$W" "$CLASSES") && pass "every worktree creator is classed and every seeded one calls the seed script" \
  || fail "the tree: $out"
echo "classified list:"; printf '%s' "$CLASSES" | grep .

work=$(mktemp -d "${TMPDIR:-/tmp}/wt-lint.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
git init -q "$work"; mkdir -p "$work/scripts"
# shellcheck disable=SC2016  # fixture text, written literally
printf 'git worktree add "$wt"\n# bash seed-worktree-local.sh "$p" "$wt"\n' > "$work/scripts/a.sh"
printf 'g(["worktree", "add", worktree]);\n// seedWorktreeLocal(absCwd, worktree) "seed-worktree-local.sh"\n' > "$work/scripts/b.ts"
git -C "$work" add -A
fx=$(printf 'seeded scripts/a.sh\nseeded scripts/b.ts')
out=$(lint "$work" "$fx"); rc=$?
for f in a.sh b.ts; do
  case "$rc:$out" in
    1:*"seeded but no seed call: scripts/$f"*) pass "control: a creator $f without the seed call fails" ;;
    *) fail "control: $f without the seed call was not refused (rc=$rc $out)" ;;
  esac
done
# shellcheck disable=SC2016  # fixture text, written literally
printf 'git worktree add "$wt"\nbash "$HERE/seed-worktree-local.sh" "$p" "$wt"\n' > "$work/scripts/a.sh"
printf 'g(["worktree", "add", worktree]);\nBun.spawnSync(["bash", "seed-worktree-local.sh"]); seedWorktreeLocal(absCwd, worktree);\n' > "$work/scripts/b.ts"
out=$(lint "$work" "$fx") && pass "control: the same fixtures with the call pass" || fail "control: fixtures with the call: $out"
printf 'git worktree add x\n' > "$work/scripts/c.sh"; git -C "$work" add -A
out=$(lint "$work" "$fx"); case "$out" in *"unclassed: scripts/c.sh"*) pass "control: a new unclassed creator fails" ;; *) fail "control: unclassed ($out)" ;; esac

echo "fails=$fails"
[ "$fails" = 0 ]
