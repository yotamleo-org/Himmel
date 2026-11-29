---
key: "HIMMEL-9688"
type: "Bug"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["operator-directed","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-09T01:09:19.366+0100"
updated: "2026-11-14T12:55:07.387+0100"
resolution: "Done"
resolved: "2026-11-14T12:55:06.729+0100"
sector: "Fleet orchestration"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9749","relates to HIMMEL-9750","relates to HIMMEL-9751","relates to HIMMEL-9795"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9688.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9688: Fleet orchestration: closing a worker window returns in a second, with no GitHub call per worker

## Description

Impact
Closing a finished worker's window takes minutes instead of a second. The chief waits on it at every wrap and every hand-over, and it holds up the hand-over itself (the wrap refuses while closes run). On 11-08 about 22:5x UTC the GitHub REST quota ran out (0 of 5,000) and every merge GO stopped for about 10 minutes; the window closes are the likely cause.
What
A close returns in about a second: kill the window, mark the worker closed. Deciding whether the worktree's branch is safe to delete uses local git and the worker doc, not the GitHub API, and the slow housekeeping (worktree prune, transcript digest, TMP_DIR reap) runs later in one batched sweep.
Why
Operator decision 865 (11-09, VZ console): "why defuq does it needs the github? yes ticket. we need to consider this and fix it as a full minerva in 1.1.3". Today each close runs gh api --paginate repos/yotamleo-org/Himmel/pulls?state=all (about 5,050 PRs, about 50 pages) to prove a squash-merged branch landed, serially per worker; 25 closes are about 1,250 REST calls. Squash commits on main already carry (#NNNN) and the worker doc records the PR number and merge sha, so the proof is local.
Plan
1. Minerva first (decision 865): spec and critic, then the chief signs; the build waits for it. Measure each step of one close (kill, reap, digest, prune) before designing.
2. Close path: kill the window and write the closed state only; return.
3. Merged-or-not proof from local state: git fetch once, then the PR number from the worker doc or the branch, checked against (#NNNN) subjects on origin/main; an open PR or unmerged commits keep the worktree, as today.
4. One batched sweep for prune, digest and reap: at most one GitHub list call per sweep, never per worker; runs in the background.
5. No change to what is safe to delete: unmerged work and open-PR worktrees are never pruned.
DoD
- A timing row shows close-wrapped-worker returns in under 3 seconds for a wrapped worker with a merged PR.
- A test shows the merged proof made from local git with no gh call (gh stubbed to fail), and an open-PR or unmerged worktree kept.
- A test shows a sweep of 10 workers makes at most one GitHub list call.
- The digest still lands for every closed worker, from the sweep.
Proof
The timing row before and after on the station, the stubbed-gh test rows at the PR head, and a gh call count for a 10-worker sweep.
Agent detail
Files: scripts/handover/chief-kit/close-wrapped-worker.sh and close-wrapped-workers.sh, scripts/worktree.sh (prune --only), the clean-garden prune, the digest and tmp-reap helpers, and their suites. Chief-kit and worktree code: core path, needs the minerva spec first.

## Comments
