---
description: Publish the live graphify graph to graph-data.
disable-model-invocation: true
argument-hint: "[--dry-run] [--base <branch>] [--no-fetch]"
---

Publishes this station's live graph to the **graph-data** branch, where adopters
fetch it instead of paying for their own semantic pass. A repo that does not
track `graphify-out/graph.json` (himmel itself, the steady state) runs
`scripts/graphify/graph-cadence.sh` and exits with its code. With no `--semantic`
the cadence makes **no model call**: when the live graph in `graphify-out/` is
newer than the graph-data tip and carries a semantic layer (a
`semantic-manifest.json` with at least one stamped file), it is scanned by
`publish-graph-channel.sh` (gitleaks and a host-path check) and pushed. A paused
semantic step therefore cannot leave the branch behind a graph that is already
built. When the branch is current, or the live graph has no semantic layer, the
run is a skip and nothing is pushed.

`--dry-run` prints the exact command it would run (`bash <graph-cadence.sh>`) and
exits 0 without running it.

The PR flow below applies **only to a repo that still tracks
`graphify-out/graph.json`**: it publishes a locally-refreshed
`graphify-out/graph.json` (+ `GRAPH_REPORT.md`) by opening or refreshing a PR. It
refuses cleanly when there is nothing newer than the shipped (committed) graph,
and refuses if the working tree has uncommitted changes outside the two graph
paths. The PR is machine-generated and never gets a CodeRabbit App review: do not
post a review-trigger comment on it and do not park on the CR gate. `check-ci.sh`
classifies the PR from its diff shape (every changed path is a tracked
`graphify-out/` artifact) and treats the absent App review as expected;
checks-green and unresolved-thread gating still apply.

Run:

```bash
bash scripts/graphify/graph-publish.sh $ARGUMENTS
```

Common invocations:
- `/graph-publish` — publish the live graph to graph-data (tracked-graph repo: open or refresh its PR).
- `/graph-publish --dry-run` — preview what would happen without running anything.
- `/graph-publish --base develop` — tracked-graph repo only: target a non-default base branch.

On the tracked-graph path `--dry-run` implies `--no-fetch` (no git/gh calls at all, network included).
