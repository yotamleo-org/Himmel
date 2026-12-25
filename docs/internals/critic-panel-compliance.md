# Critic panel: compliance and operator rulings

This page holds the operator's rulings on the reviewer panel that
`scripts/cr/critics.json` follows. They used to sit in that file's `_compliance`
field. `critics.json` is copied into every adopter's repository, so the rulings
live here instead. Run `bash scripts/one-shot/no-operator-literals.sh` to check
the copied files for those rulings.

## Subscription lanes

Panel and router lanes default to per-token keys. A subscription lane is
otherwise launcher-only: the provider's terms restrict it to officially
supported tools.

**GLM exception (operator-authorized 2026-07-17).** The existing Z.ai
Coding-Plan key may back a `glm` critic row. The operator accepted the terms
trade-off to drop codex as the panel's single point of failure. Scope: this key
and this one read-only critic row only. Do not generalize it to other
subscription lanes or to router or implementation dispatch without a fresh
operator decision.

**Retired 2026-08-18.** The exception is no longer exercised: the GLM
subscription was cancelled and the `glm` row removed from the panel. The
authorization itself is not revoked. Re-adding the row is how it resumes,
together with a Z.ai key load in `critic-panel.sh` (the panel no longer loads
one). Consequence: outside review-family mode (see the K=2 pair below; there
`gemini-api` also reviews when codex wrote the change or is out) the only
cross-model critic is codex, restoring the single point of failure this
exception was accepted to avoid. A codex outage still blocks a
`CR_REQUIRE_CROSS_MODEL` gate.

## Claude floor (operator decisions 1084 and 1085)

There is no standing claude panel row. The review order is codex (hard), then
CodeRabbit (best effort), then the top-level `claude_floor` field, which is
never a panel member. `critic-panel.sh` runs it as one Claude critic only when:

- a codex member ran out (avail reason `quota-5h` or `quota-long`), or
- no non-Claude member answered and one failed for a lasting reason (auth, not
  installed or another error exit), or
- the panel has no non-Claude member.

A timeout, rate limit or panel deadline never runs it. It runs on provider
`claude-subscription` (the officially supported claude binary, `claude -p`,
read-only, behind bank-preflight and the native-auth pin; the API lane is
eval-only), and sends a loud alert to Telegram and the chief every time it runs.
It does not extend the GLM exception or any other subscription lane to a
third-party tool.

An adopter may re-add a `claude` row in `critics.local.json` (provider
`claude-api` or `claude-subscription`): it then runs as a panel member as
configured, and the floor stays off. The gate treats the literal slug `claude`
as claude, never as cross-model evidence, so neither the floor nor an overlay
row satisfies `CR_REQUIRE_CROSS_MODEL`. Outside review-family mode a
codex-exhausted head still holds on the hard codex row.

## Effort

`critic-first-pass.sh` reads `effort` (none, minimal, low, medium, high, xhigh,
max or ultra) for every dispatched row. A hermes-path row (codex or an overlay
row) with a model and no effort is refused (exit 2), never left to the launch
path. A claude row keeps its own order: its effort, else the floor's, else
medium. Each completed run records the effort it used on its ledger score row.
The codex row runs at high (operator, 2026-11-29).

## Modes and rows

Every row has a `mode`:

- `hard`: must pass at the head; anything else holds the merge.
- `best-effort`: only an open finding holds.
- `advisory`: open critic findings print a NOTE until precision reaches
  `advisory_precision_floor`, then the row is hard.

Evals-page precision: coderabbit-outside 55.0 %. It applies only to
outside-diff body findings, never to unresolved review threads. `required: true`
keeps a row in the set even when it is absent on this machine. The `coderabbit`
row is the CodeRabbit GitHub app, read from its commit status and review
threads, never dispatched by the panel. A repo with no hard reviewer must say so
with top-level `"review": "no_code_review"`; [configuration](../configuration.md)
has the table.

## Standby

The standby slot ships one row, `gemini-api` (provider `gemini-api`, the Gemini
API launcher, with a per-call `max_budget_usd` and an `origin_nwo` that confines
it to the himmel repository). As a standby it runs only when every hard member
is out (in the pair it runs beside them). Adding another reviewer requires
operator approval.

## K=2 pair (decision 1997)

In review-family mode (`CR_IMPL_FAMILY_SINCE` set), a head whose diff touches
the blast scope (`pair_scope`) needs two reviewers from two non-author
families. `gemini-api` also takes the `pair` role and keeps
`standby_reserve_usd` out of pair spend (R1a). `claude-pair`, a subscription row
with the `pair` role only, is the second reviewer when no other family can be
(R1b).
