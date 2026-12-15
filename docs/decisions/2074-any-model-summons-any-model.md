# Decision 2074: any model can summon any model with a stated reason

## Context

Decision 1618 (rule 8, with the effort binding of rule 6) made each helper match its route, enforced by `guard-subagent-model` and `guard-t3-route`. A rigid table and a closed model registry blocked legitimate choices across families, and blocked newly released models.

## Decision

- One extensible tier ladder across families, kept as data.
- The route table recommends a (model, effort) pair from the per-effort cost and quality frontier.
- A dispatch on any other model or effort, in any family and at any tier, passes with a one-line `REASON:` that is logged. Only a deviation with no reason is refused.
- Unregistered models pass with a reason and a warning.
- There is no leaf rule.
- On model choice, only budget and bank caps (spent-bank state included) and content egress stay hard. A reason never lifts them. Egress is whatever the egress matrix answers, unchanged by this decision. OpenAI, Google and Anthropic are fully trusted for content (operator ruling 2026-12-12).
- The per-file single-writer barrier is removed, with its trust-path first-write grant. The `.single-writer` opt-out stays, and a worker cannot write it.
- One worktree per agent stays the default, and a chief may pair agents through a chief-owned, HMAC-signed pair record.
- The trust process for core items is unchanged: the hook-edit fence and maintainer profile, hook-integrity, `block-edit-live-settings`, the `ci-trust-paths` gates, gate 4f and `blast-scope`, `CR_REQUIRE_CROSS_MODEL`, the main-checkout fence, merge-on-green and the ship gate.
- Raising effort on one model is not a tier change.
- Vendor benchmark numbers may seed the frontier, labelled `vendor_sourced`. Independent data wins.

## Consequences

- The route check stays, as a recommendation and a log.
- Decisions 1606, 1613 R6 and 1294 become recommendations, no longer guards.
- Decision 1328's tier placements move to the ladder.
- Decision 1618 rules 2-7 stand as table data. The "match the route" half of rule 8 and the pending-class Tier line (rule 1's interim) are superseded.
- The route-check evaluation data becomes frontier data.
- The route check's pass mark becomes "no deviation without a reason; deviations reviewed".
- Agent sessions other than a `chief.sh` chief can no longer create, modify, rename or remove a file named `.single-writer` in any directory; the operator writes it by hand. This covers more than workers: the operator's own interactive Claude and Codex sessions and every adopter session lose the old "touch it" path. The marker's name is compared case-insensitively.
