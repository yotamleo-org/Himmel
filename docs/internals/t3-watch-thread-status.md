# What a T3 thread shows while its PR checks run

`watch_pull_request` tells the thread to end its turn. T3 then watches the PR itself. Between that turn-end and the
moment the checks finish, the thread reads as finished (idle, no running work) even though a required check can
still fail. A red CI check found in that window reaches the thread only if T3 wakes it; nothing in the thread itself
shows it is still owed a result.

What this means for himmel sessions:

- A thread that looks idle after `watch_pull_request` is not "green". Read the checks (`pull_request_read`, or
  `gh pr checks`) before reporting a PR as done.
- Do not rely on the watch to catch what a local gate can. Run the same gate locally before the push. The
  literal-tmp-path lint now runs at `pre-push` (`.pre-commit-config.yaml`, id `no-tmp-literal`) with the CI range.
- For a chief's worker the step between opening the PR and READY does not use `watch_pull_request`
  (see `t3-tool-call-rules.md`); the worker reports READY after its own checks pass.

T3-side follow-up (not changed here): show a distinct "checks pending" state on a watched thread between turn-end
and checks-finished, and wake the thread, or surface a banner, when a watched check ends red.
