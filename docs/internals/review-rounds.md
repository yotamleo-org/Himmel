# Review rounds: the chief's one-round grant

`review-round.sh` parks a branch at the round-3 cap. The cap exists so a worker
cannot buy itself rounds. The chief is not the author, so the chief grants one
more round with `scripts/handover/chief-kit/grant-round.sh`, on a signed
`write-verdict.sh` record. A worker or a relay caller is refused (exit 3).

## When to spend a round

**The priority rule applies to follow-up rounds.** Run the initial panel as
directed by `/pr-check` step 3.0. A follow-up round and a fix commit happen
only for a finding in the current priority: Critical or Important as you re-derive
it from likelihood and user impact (never the reviewer's label), or one in the
version's priority pool. Every other finding is deferred in the ledger, with
`review-round.sh defer` when `/pr-check` step 4.9 applies, with no new commit and
no new `/pr-check` round, and no round is granted for a Suggestion outside that
pool. Polish is fixed inside a commit the round already needs, or left in the
ledger without a ticket, and is never listed item by item in the PR body (a count
line is fine). One exception: below round 4, `defer` refuses (exit 2) on a change
that touches a CI trust path, so there the Suggestions are fixed in a round. Name
this rule in worker briefs.

- A post-cap delta needs no extra round when a signed judge GO rules on that exact
  head ([Past the cap](#past-the-cap)).
- A Critical or Important finding past the cap is never ignored: it needs a
  disposition before the GO ([`judge.md`](../handover/chief-sections/judge.md)).
- Before spending a paid row, rule in advance on each possible outcome of the next
  round, and put the round history on the ticket.

## Learn, do not grind

A finding every round is the baseline of an LLM review, not evidence that the code
is still bad. Before spending rounds, check the diff against the recorded lessons
and coding standards. When a finding is a known class, fix the standard, the critic
or the CodeRabbit config, not only this PR. Keep a loop going only for a finding that
the rule above sends to a round, and that is new or still reproduces. A finding class
that keeps recurring gets one restructure ticket that removes the class. Each residual
deferred after the cap gets one triage (a version or the backlog).

Signs that the rounds have converged:

- Round N+1 lands on the code path fixed in round N with a finding the rule above
  does not send to a round: stop, and defer. A finding it does send to a round,
  still reproducing after the fix, is not converged.
- Findings shift from "this line is wrong" to "specify this protocol": that is a
  design project. Bound the contract in the doc, file the ticket and resolve the
  threads as tracked. If the guarded failure is cheap and loud, prefer best effort
  plus a comment naming the ceiling.
- A re-raise of an already deferred finding is not new information.
- On a converged panel, defer when a push would discard a finished review. Fix when
  the push is free: inside a commit the round already needs.

## Past the cap

A chief's message alone does not let a worker clear the marker at a new head (exit
14, no critic responded). Either a signed judge GO rules on that exact head, or the
chief grants a round in the same turn (below) and the worker then runs one scoped
delta `/pr-check`. After the cap the default ruling is to ship the reviewed head and
defer the finding, unless the delta fixes a CI red. Which findings are still fixed
after the cap stands in step 6 of `/pr-check`
([`50-step5-decision.md`](../../scripts/cr/pr-check-ref/50-step5-decision.md)).

## Guard and hook PRs

When judges keep finding new escapes in one allowance that models shell semantics,
on the second NO-GO drop the allowance (keep the base deny) or invert it to an
exact-spelling allowlist, and file the relief as its own ticket. Accuracy in a
worker-facing doc (`worker-preface.md` and its sections) is never capped: a false
safety claim there is worse than the residual risk it describes.

## The PR form

Usage is in `scripts/handover/chief-kit/grant-round.sh --help`. A round is granted only to an open same-repository `type/slug` branch that has reached the cap, on a signed record for its live head or for the branch's local tip on top of it, once per record.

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
