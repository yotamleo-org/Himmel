# Review rounds: the chief's one-round grant

`review-round.sh` parks a branch at the round-3 cap. The cap exists so a worker
cannot buy itself rounds. The chief is not the author, so the chief grants one
more round with `scripts/handover/chief-kit/grant-round.sh`, on a signed
`write-verdict.sh` record. A worker or a relay caller is refused (exit 3).

## The PR form

```text
grant-round.sh <pr> <new-head> <qid> [--repo <owner/repo>]
```

It grants only when all of these hold:

- `verdicts/<qid>/` holds a signed record for `<new-head>` that names this PR
  (and this branch, when the record carries one);
- the PR is an open same-repo branch that has reached the cap and has `.head` state;
- `<new-head>` is the PR's live head, read again under the lock;
- the qid is unconsumed: no `*.verdicts` file names it, so one record buys one round;
- a round past 3 has a reason: a judge NO-GO, a record named `operator`, or a
  standing Critical or Important critic finding on the previous reviewed head.
  A judge GO on a clean head refuses (exit 16).

## The branch form: a capped branch with no PR yet

```text
grant-round.sh --branch <branch> <new-head> <qid>
```

The round grant needs an open PR, opening the PR needs the pending-review marker
cleared, and clearing the marker needs a review at the tip, which needs a round
past the cap. The branch form breaks that circle for a branch that has no PR.

It has the PR form's cap, `.head`, consumed-qid, round-past-3 policy, locks,
`.round` backup and audit line. It differs in four places:

- **The record** is a signed GO written with `write-verdict.sh <qid> GO <head>
  --branch <branch>` and no `--pr`. Its `branch:` line must name `<branch>`; a
  record that carries a `pr:` or `repo:` line is not a branch record and refuses
  (exit 4). A GO needs a standing finding on the previous head, or the
  `--judge operator` name, to buy a round past 3.
- **The tip**: the local branch and the pushed branch (`origin`, or
  `GRANT_ROUND_REMOTE`) must both equal `<new-head>`, and are read again under
  the lock. Any other head refuses with exit 15.
- **No open PR**: the branch's open same-repo PRs are listed with a time limit
  and again under the lock. A branch with an open PR is refused (exit 12: use the
  PR form) and a failed lookup is refused (exit 13), so a branch-only record never
  stands in for a PR-bound one. The limit is `GRANT_ROUND_NET_TIMEOUT` seconds
  (default 20) before `timeout` sends TERM, with 5 more before it kills; it also
  bounds the remote read. The form needs GNU `timeout` or `gtimeout` and refuses
  with exit 5 without one.
- **The audit line** carries `pr=none`.

It takes no `--repo`: the branch is this checkout's. The grant lowers `.round`
to 2, records the qid as consumed in `<branch>.verdicts`, and leaves `.head` and
`.free` alone.

The branch form's exit codes: 0 granted; 1 bad input (including `--repo`); 3 worker
or relay caller, or an unresolved verdict scope; 4 no qualifying signed record; 5
lock or state error, or no timeout binary; 12 not grantable (below the cap, no `.head` state, a branch name that
is not type/slug, a branch with an open PR); 13 the open-PR lookup failed; 14 qid
consumed; 15 head is not the tip, or the remote read failed or timed out; 16 policy.
