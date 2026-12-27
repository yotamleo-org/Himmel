#!/usr/bin/env bash
# verify: fix
# evidence: On a made-up repository the importer shows an idle unmerged tip in the Status page's Dropped work section. The piece stays after the checkout goes away and moves to main with its exact commit as proof.
# tools: bun
# mutate: scripts/state/worktree-audit.mjs::found.set(head
# not-shown: live worktrees or T3 threads, browser rendering, the hourly clock, automatic retirement, recovery and restoration. Git creates the scratch checkout (https://git-scm.com/docs/git-worktree). Bun runs the Status model (https://bun.com/docs/runtime).
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
cd "${EVIDENCE_REPO:-.}" || setup "no checkout"
. scripts/lib/prim.sh || setup "no prim.sh"
w="$(tmpdir)" || setup "no scratch directory"
w="$(cd "$w" && pwd -P)" || setup "no scratch path"
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR T3CODE_HOME T3_USERDATA
export GIT_AUTHOR_DATE=2020-01-01T00:00:00Z GIT_COMMITTER_DATE=2020-01-01T00:00:00Z
mkdir "$HOME" "$w/lists" || setup "no scratch home"
printf '{}\n' >"$w/lists/work-import.json"
printf '# nwo=example/project\n# scope=all\n# complete rows=0\n' >"$w/prs"
git init -q -b main "$w/repo" || setup "cannot start repo"
git -C "$w/repo" config user.name worker
git -C "$w/repo" config user.email worker@example.invalid
git -C "$w/repo" remote add origin https://github.com/example/project.git || setup "cannot name remote"
git -C "$w/repo" commit --allow-empty -qm start || setup "cannot commit"
git -C "$w/repo" update-ref refs/remotes/origin/main HEAD || setup "no origin/main"
git -C "$w/repo" worktree add -q -b fix/unclaimed "$w/linked" main || setup "cannot link checkout"
git -C "$w/linked" commit --allow-empty -qm lost || setup "cannot make tip"
tip="$(git -C "$w/linked" rev-parse HEAD)" || setup "cannot read tip"
touch -t 202001010000 "$w/linked" "$w/linked/.git" || setup "cannot age checkout"
node scripts/state/himmel-state.mjs enable >/dev/null || setup "no scratch database"
show() {
    node scripts/state/import-work.mjs "$w/lists" "$w/repo" "$w/prs" || fail "inventory failed"
    page="$(bun -e '
      import { readDbFacts } from "./scripts/config-ui/status-db.ts";
      import { workOf } from "./scripts/config-ui/status-work.ts";
      const work = workOf(readDbFacts(process.env).rows, [], s => s, Date.now());
      for (const p of work?.audit?.pieces ?? []) console.log([p.id, p.state, p.note].filter(Boolean).join(" "));
    ')" || fail "cannot read the Status model"
    echo "Dropped work: ${page:-empty}"
    [ "$page" = "worktrees#$tip $1" ] || fail "expected $tip at $1"
}
show nobody
git -C "$w/repo" worktree remove "$w/linked" || setup "cannot retire the scratch checkout"
show nobody
git -C "$w/repo" update-ref refs/remotes/origin/main "$tip" || setup "cannot advance main"
show "main commit $tip"
echo "EVIDENCE-CLAIM holds"
