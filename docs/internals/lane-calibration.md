# Lane calibration — tiers, effort, and cost

> **If you are not a Claude session, read this as an inventory, not an identity.**
> The model names below (Haiku, Sonnet, Opus, Fable) name LANES this operator can
> dispatch work to — they do not describe you, and a Claude-family fact stated
> here (effort equivalences, quota posture) is not a fact about your own model.
> Route only to what `/lanes` lists on this machine.

A T3 thread of any kind except `judge` may start on Antigravity or Codex while Claude still has quota, on that provider's model of its class (decision 2333, which replaces that part of 1618). The router keeps suggesting Claude, so whoever launches picks the provider, by the shares in force. Core and protection files stay with Claude. The other limits are in [`claude-md-detail.md`](claude-md-detail.md).

Reference detail for the delegation policy. The **directives** (name an explicit
model, raise effort before tier, the env-capped spawn depth + concurrency,
Haiku does not spawn,
single-writer, the salus provider restriction) stay resident in
[`CLAUDE.md`](../../CLAUDE.md) — a directive behind a lookup is a dead directive
(see [`context-architecture.md`](context-architecture.md#memory-as-a-map-not-a-backend)).
What lives here is the fact-shaped part: which lane suits which work, and how to
set effort.

The live per-machine inventory is **`/lanes`** (derived from
`scripts/lanes/lanes.json` + machine state). Never route to a lane
`/lanes` does not list. The tier semantics below are invariant; the inventory
is data.

### Metered OpenRouter workers

`headed-arm-worker.sh --lane openrouter` (or `WORKER_SESSION_LANE=openrouter`) uses
`scripts/claude-openrouter` with a pinned Sonnet 5.6 default. A fresh session
start measured about **0.17 USD**; even a short reply pays the initial prompt
cost. Fleet admission still applies, but native Claude and codex subscription
usage budgets do not. The backend refuses unknown credit or key-limit readings and
an effective balance below `OPENROUTER_MIN_CREDIT_USD` (default **3 USD**):
the smaller of account credit and the key's `limit_remaining` is available.
`usage-preflight.sh` selects this gate via `CADENCE_USAGE_LANE=openrouter`
(or `WORKER_SESSION_LANE=openrouter`), reusing the balance helper and the same floor:
`PROCEED` at/above the floor, `SKIPPED-BANK` below it, `BANK-UNKNOWN` when
unmeasurable. Tick's `usage=openrouter:<verdict>` reports that lane verdict;
its separate `or=` reading remains informational. The native usage budget
paths are unchanged.

The launcher keeps the session pin (`OPENROUTER_MODEL`) separate from subagent
tiers: `OPENROUTER_HAIKU` defaults to `anthropic/claude-haiku-5.5` (1M context, verified in the public catalog 2026-10-11),
`OPENROUTER_SONNET` to `anthropic/claude-sonnet-5.6` (1M, verified in the public catalog 2026-12-22; a worker pinned to another Sonnet or Opus sets its own tier to that pin), and `OPENROUTER_OPUS`
to `anthropic/claude-opus-5.6` (1M, verified in the public catalog 2026-12-21). Each independently overrides its
`ANTHROPIC_DEFAULT_*_MODEL` export, including in managed workers. Tier overrides
must exactly match the launcher's offline synchronous Claude catalog snapshot, verified
against the public OpenRouter model list on **2026-10-02** (`opus-5.6` added on 2026-12-21, `sonnet-5.6` on 2026-12-22); unknown or malformed
slugs (including asynchronous `:batch` variants) refuse with exit 2 before
key resolution or any network access. Newly
listed slugs require refreshing the launcher allowlist; launch does
not fetch the model list. A session uses a family alias only when that alias
resolves to its exact pin, otherwise it retains the explicit session slug.

`scripts/lanes/openrouter-cost.sh --since <launch.log>` reads account metadata
only and prints the effective balance plus account-wide spend since launch
(not a per-session attribution). Credits metadata can lag: an immediate
`--since` delta can under-report spend; re-read it later. Tick's `or=` labels the limiting source;
`or=skip` makes no OpenRouter read when no OpenRouter worker is live, and balance
changes never wake the chief waiter. OpenRouter sessions share their own
config namespace and can message peers there. Native chiefs use the
handover document/file inbox bridge, not cross-namespace `SendMessage`.

### Plugin profiles: `lane-impl` is not the chief profile

`operator` is the no-override sentinel: it injects no plugin settings and
preserves the operator's chief's installed configuration. `lane-impl` instead
injects an explicit lean surface of `handover@himmel`, `himmel-ops@himmel`,
and `qmd@himmel`, plus `lean-skills@himmel`
(in registry `base`, so every profile inherits it unless it says
otherwise — `bare` carries no base at all, and `chief-relay` drops it
explicitly, a relay (the transport worker kind — see [`docs/glossary.md`](../glossary.md))
forwarding messages having no business brainstorming;
vendored workflow skills, not an "operator always-tier extra" the way
superpowers/mattpocock-skills used to be, both of which are dropped from the
catalog entirely); `plannotator-effective-html` stays operator-tier-only,
explicitly disabled here (it is gated behind the separate `design` profile).

**Composed lists and consults.** `--profile a,b` resolves to the
OR-union of the members' `enabledPlugins` (the floor stays on; a member's `drop`
never turns off another member's `enable`), the de-duplicated `permissions.allow`
union, the union of the `mcpServers` allowlists, and ONE skill-listing pass over
the union of the members' required ids. Role/non-additive profiles refuse as
members. `headed-arm-worker.sh --consult` is a judge-shaped, plugin-scoped session
with `Edit`/`Write`/`NotebookEdit` denied and a single `append-results.sh` Bash
allow on its own doc; Bash runs in Claude Code's sandbox, writes confined to the doc file plus temp dirs, reads open; it launches with `--setting-sources ""` so no user/project/local scope's write roots load, with their hooks, deny/ask and env carried instead. Each consult's launch
line in `launch-logs/<session>.log` carries `role=consult` and `chief=` (the chief that launched it); consult
cost is joined later from the session transcript, not written at launch.

`worker-impl` is the profile a worker gets from
`headed-arm-worker.sh --profile worker-impl`. **The worker profiles are thin on purpose:** `worker-impl`
is the floor plus base `lean-skills` (dropped on the native lane), with a tool deny list, workflows
off and an MCP allowlist (`qmd`, `himmel-bus`), because the measured worker floor is schema-shaped, not roster-shaped (~40k of a
74.3k first-turn floor is tool and MCP schemas, ~9k the base system prompt), so
a profile by skill set would either resolve to `bare` and
lose the floor's guards and skills or duplicate `worker-impl` exactly. `worker-eval`
shares `worker-impl`'s plugin selection and exists to carry a different context setting;
`worker-docs` carries one too, and also keeps `lean-skills` on every lane, where
`worker-impl` drops it on the native lane (see **Per-profile ceilings** below). All
three carry the configured `contextBudget: 55000` target, **not a
measured attainable floor**. The context-budget audit below retains it for lack of
three attributable workers; measure a real worker with `scripts/lanes/worker-burn.sh`.

`gateAllow` is one registry-level list of validated Bash rules;
`lane-impl`, `lane-review`, `lane-content`, every `worker-*` profile and
`chief-relay` opt in with `gateAllow: true`, adding `permissions.allow` to their resolved settings.
Matching allow rules are evaluated before the narrative-sensitive auto-mode
classifier, giving deterministic routing; the deny list still wins and is
untouched. `operator`, `user`, and `bare` keep byte-identical resolver output.
The list covers guarded merge/lock/inbox/automated review/CI scripts. Push rules are omitted:
a branch-suffix wildcard also admits trailing `--no-verify`, which skips the
git hooks those rules would rely on. Pushes stay on the classifier path until
a proven deny pair exists.
`quiet-run.sh` itself can execute arbitrary argv, so its rules pin the label,
separator, interpreter and suite directory: only the basename suffix after
`test-` is a wildcard, and
both plain and `SUITE_LOCK_WAIT=60` forms are listed. This supersedes the
unsafe label/directory-glob proposal; each listed directory has tracked shell
suites, while the empty direct `scripts/lanes/` set is omitted. Node suite
rules are omitted entirely and remain on the classifier path. A suite run
that wants the deterministic rule uses the label `suite`; any other label
simply falls back to today's classifier path — no regression. Unlisted suite
directories also retain that path. The matcher's handling of the env prefix
and of a tail glob is unproven until the chief's first native
`--profile worker-impl` dispatch. Operator-managed
user-scope rules remain preserved by `sanitize_settings`.

`worker-impl`'s `mcpServers: ["qmd", "himmel-bus"]` layers `--mcp-config` +
`--strict-mcp-config` onto the same profile, stripping USER-level MCP servers
(`graphify`, `context7`) a worker never calls. `qmd` is kept
(not `[]`) because `--strict-mcp-config` drops *any* server absent from the
allowlist, plugin-provided ones included — measured by dropping the connector
tools entirely rather than degrading. This is lever 1 of the first-turn reduction work,
completed: `first-turn` moved 74.3k (bare) → 73.0k (#642, profile only) →
70.5k (this ticket, +MCP allowlist) — a 3.8k total saving, not the ≤35k this
lever was hoped to reach. The ~40k this doc estimated as "tool and MCP
schemas" below is **not** mostly MCP-server schemas: removing three full
user-level MCP servers bought only 2.5k, so the true floor is dominated by
built-in tool schemas and skill/agent listings — outside what a plugin or MCP
lever can touch. Treat that residual as a separate, harder problem, not a
follow-up to this lever.

`telegram` is the profile the bridge (`scripts/telegram/poller.ts`)
resolves for every cold `claude` spawn dispatched from a Telegram message,
via `resolveProfileSettings`
plus a poller-local `--mcp-config`/`--strict-mcp-config` helper built from
`mcpServersForProfile`/`collectMcpServerDefs`. Its plugin set is
the floor plus `obsidian-triage`, and its `mcpServers: ["qmd"]` is `worker-impl`'s
allowlist without `himmel-bus`. Measured (`profile-context-probe.mjs`): `telegram` = 32541
first-turn tokens against `contextBudget: 45000`, below the unleaned
`bare` baseline of 33493 — so unlike `worker-impl`'s token-reduction win, this
profile's value is deny-by-default correctness (no ambient full `~/.claude`
plugin/MCP surface leaking into an unattended bridge run), not a token cut.
Only the bridge entry point is wired; `scripts/telegram/auto-action.{ts,sh}`
never spawns `claude` itself (it shells out to `hermes`), and the hermes
gateway has no plugin-profile seam at all — both are out of scope until one
exists to wire.

`--profile` also exports `HIMMEL_LEAN_WORKER_SESSION=1`, which silences the three warn-only
SessionStart hooks (graphify freshness, qmd staleness, where-are-we) for that
session only — a worker has one ticket and a chief to report to, and never acts
on a warn-only hook.

Until launcher wiring is reconciled, consumers invoking
`plugin-profiles.mjs` directly must run it with the child's effective `cwd` and
`CLAUDE_CONFIG_DIR`. Library consumers must pass the live installed set from
`readEnabledPluginIds(childHome, childCwd, childConfigDir)` as
`resolveProfile`'s `installed` option; otherwise an uncatalogued enabled plugin
can inherit into the child.

## Tier semantics

| Lane | Best for | Effort / notes |
|---|---|---|
| Haiku 5.5 | bulk mechanical; scoped read-only verification/extraction; mechanical edits that end in a real check (never delegates further) | low for bulk; `medium` (the model default; override the lane's `low`) once a brief has more than a couple of steps — see [Haiku 5.5](#haiku-55) |
| Sonnet 5.6 | scoped research; default implementor for well-specified impl briefs | medium default, which is also Anthropic's (the previous Sonnet defaulted to `high`) (a native worker runs at `lanes.json`'s `sonnet` lane effort, `medium`; a `WORKER_SESSION_EFFORT` from the brief's `effort` field, which the launch script exports, overrides it (the Effort exception line is written only for Opus and Fable) — e.g. `WORKER_SESSION_EFFORT=high` for a multi-step or guard-grade worker; a `CLAUDE_CODE_EFFORT_LEVEL` inherited from the launching shell is ignored); `low` where cost matters, though it checks its work less; high for multi-file/long briefs — raise effort before reaching for Opus. See [Sonnet 5.6](#sonnet-56) |
| Opus 5.6 | multi-step reasoning; default parent | medium default (a level does not think as much as on the previous Opus: retest `low` too); `low` for scoped impl; `high` for heavy parenting; `xhigh`/`max` only where a gain was measured — see [Effort calibration](#effort-calibration) |
| Fable 5.2 | judgment, taste — hardest calls; escalation target; major refactors, migrations, architecture, long unattended runs | scale to the item (operator 2026-07-08, un-capped): medium default; high for substantial judgment work — not just the hardest; xhigh for the hardest. Anthropic starts Fable 5.2 at `high`; the lane stays `medium` until our own re-sweep — see [Fable 5.2](#fable-52) |

#### Which model fills each class

The lane list (`scripts/lanes/lanes.json`) decides which model of each provider fills each class on each chain: a model carries `model_class`, `chains`, `efforts` and `evidence`, and a lane carries its `provider` and, where its effort knob has another name, an `effort_map`. The router chain table (`scripts/lanes/routing-table.json`) decides which lanes serve a chain and in what order. `node scripts/lanes/route.mjs table --lint` fails when the two disagree, and when a ranked model has no evidence or no chain.

`native` is one lane, not four: the four Claude tier lanes (`haiku`, `sonnet`, `opus`, `fable`) are its models, and the class of the route picks which one. Unflagged `route.mjs ask` keeps `native` (or `parent` on `helper`) first and falls back on `think` when native usage reads spent. When a caller pins `--lane` or `--provider`, the router resolves strictly within that lane or provider using each model's effort-qualified `class_efforts` and task-kind bounds, refusing (`no-model-for-class` or `bank-spent`) rather than silently downgrading class, effort or provider. An unranked model runs only when its `named_only` lane and model are named, and the route and the cost page record it as unranked. An effort above a model's ceiling for a class is clamped down, never below the class floor. The relay (rule W9) resolves on the `impl` chain, where Haiku, Luna and Helium (`low`) fill `leaf`.

**Capability floor vs. Himmel role qualification.** Presence in a provider catalog is distinct from router eligibility, and a router capability floor is distinct from live Himmel role-eval qualification. The `class_efforts` floors below combine external benchmark comparisons (Decision 1328), vendor effort/price structure, and task-kind bounds (`gpt-6.1-terra` restricted to `ui-implement`/`browser-check`; `gemini-helium` excluded from open-ended `build`, critics, `judge` and `chief*`).
Live Himmel task-set qualification (`scripts/eval/lane-quality/run.sh`, CBS critic scoring, and native judge transcript verification in `scripts/lib/verify-judge-route.mjs`) remains tracked separately per lane.
Native Claude is the default unflagged route. An explicit `--exclude-family` can select an independent judge. A signed native `GO` still binds the route, head and writer session to a native launch and a qualifying Claude transcript.

Decision 1802 permits a `top` chief. While the chief split is pending, coordination defaults to `deep` and accepts an explicitly selected `standard` model at qualifying effort. Judgement and operator work require at least `deep`.

This table is generated by `node scripts/lanes/resolve.mjs --class-table`; edit the lane list, not the table.

<!-- class-table:start -->
| Class | Provider | Lane | Model | Chains | Efforts | Evidence |
|---|---|---|---|---|---|---|
| leaf | anthropic | haiku | claude-haiku-5-5 | helper, impl | low, medium | docs/internals/lane-calibration.md#haiku-55 |
| leaf | copilot-cli | copilot-cli | auto (only: harness-smoke) | helper | low | docs/internals/provider-resilience-playbook.md#copilot-cli |
| leaf | google-antigravity | antigravity-t3 | gemini-helium (scoped) | impl, think, helper | low, medium | decision 2156 |
| leaf | openai-codex | codex-t3 | gpt-6-luna | impl, helper | low, medium | docs/internals/lane-calibration.md#prompting-gpt-62-sol-and-astra |
| leaf | grok-harness | grok-t3 | grok-4.7-build-fast | impl, helper | low, medium | docs/internals/provider-resilience-playbook.md#grok-models |
| leaf | grok-harness | cursor-t3 | grok-4.7-build-fast | impl, helper | low, medium | docs/internals/provider-resilience-playbook.md#grok-models |
| standard | anthropic | sonnet | claude-sonnet-5-6 | impl, think, chief, helper, api | low, medium, high, xhigh | docs/internals/lane-calibration.md#tier-semantics |
| standard | anthropic | sonnet | claude-sonnet-5-5 | impl, think, chief, helper, api | low, medium, high, xhigh | docs/internals/lane-calibration.md#tier-semantics |
| standard | google-antigravity | antigravity-t3 | gemini-4-neon | impl, think, chief, helper | medium, high | decision 1328 |
| standard | google-antigravity | antigravity-t3 | gemini-helium (scoped) | impl, think, helper | medium, high, xhigh | decision 2156 |
| standard | google-antigravity | antigravity-t3 | claude-sonnet-5-5 (scoped) | impl, helper | medium, high | decision 2123 |
| standard | openai-codex | codex-t3 | gpt-6.3-astra | impl, think, chief, helper | medium, high | docs/internals/lane-calibration.md#prompting-gpt-63-astra |
| standard | openai-codex | codex-t3 | gpt-6.2-sol | impl, think, chief, helper | medium, high | docs/internals/lane-calibration.md#prompting-gpt-62-sol-and-astra |
| standard | openai-codex | codex-t3 | gpt-6.1-terra (only: ui-implement, browser-check) | impl, helper | medium, high | docs/internals/lane-calibration.md#prompting-gpt-62-sol-and-astra |
| standard | grok-harness | grok-t3 | grok-4.7 | impl, think, chief, helper | medium, high | docs/internals/provider-resilience-playbook.md#grok-models |
| deep | anthropic | opus | claude-opus-5-6 | impl, think, chief, helper, api | low, medium, high, xhigh | docs/internals/lane-calibration.md#tier-semantics |
| deep | anthropic | opus | claude-opus-5-5 | impl, think, chief, helper, api | low, medium, high, xhigh | docs/internals/lane-calibration.md#tier-semantics |
| deep | google-antigravity | antigravity-t3 | gemini-4-neon | impl, think, chief, helper | high, xhigh | decision 1328 |
| deep | google-antigravity | antigravity-t3 | gemini-4-carbon | impl, think, chief, helper | medium, high | decision 1328 |
| deep | google-antigravity | antigravity-t3 | claude-opus-5-5 (scoped) | impl, think, helper | medium, high | decision 2123 |
| deep | openai-codex | codex-t3 | gpt-6.3-astra | impl, think, chief, helper | high, xhigh, max, persistent | docs/internals/lane-calibration.md#prompting-gpt-63-astra |
| deep | openai-codex | codex-t3 | gpt-6.2-sol | impl, think, chief, helper | high, xhigh | docs/internals/lane-calibration.md#prompting-gpt-62-sol-and-astra |
| deep | grok-harness | grok-t3 | grok-4.7 | impl, think, chief, helper | high, xhigh | docs/internals/provider-resilience-playbook.md#grok-models |
| top | anthropic | fable | claude-fable-5-2 | impl, think, chief, helper, api | low, medium, high, xhigh | docs/internals/lane-calibration.md#tier-semantics |
| top | google-antigravity | antigravity-t3 | gemini-4-carbon | impl, think, chief, helper | high | decision 1328 |
| top | openai-codex | codex-t3 | gpt-6.3-astra | impl, think, chief, helper | medium, high, xhigh, max, persistent | docs/internals/lane-calibration.md#prompting-gpt-63-astra |
| top | openai-codex | codex-t3 | gpt-6.2-astra | impl, think, chief, helper | medium, high, xhigh | docs/internals/lane-calibration.md#prompting-gpt-62-sol-and-astra |

Models awaiting qualification are listed below. An unranked model is eligible only when the chain lists its lane in `named_only` and the caller names both lane and model.

| Lane | Model | Measured by |
|---|---|---|
| antigravity-t3 | gemini-4-hydrogen | ticket 13048 (superseded by gemini-helium) |
| antigravity-t3 | gemini-pro-orchestrator-neon | ticket 12248 (fixed effort, unpriced) |
| antigravity-t3 | gemini-pro-orchestrator | ticket 12248 (Carbon pair, fixed effort, unpriced) |
| antigravity-t3 | gemini-pro-orchestrator-argon | ticket 12248 (Argon pair, Argon left Antigravity 2026-12-01, fixed effort, unpriced) |
| codex-t3 | gpt-6.1-sol | ticket 4940 |
| codex-t3 | gpt-6-sol | ticket 4940 |
| codex-t3 | gpt-6-astra | ticket 4940 |
<!-- class-table:end -->

#### Operator lane policy

Only the operator edits `~/.himmel/state/lane-policy.json`. The config guard permits
reads and blocks agent writes. Production uses the OS account’s home directory.
Tests can point `HIMMEL_LANE_POLICY_PATH` to a fixture only with an isolated
`HOME` and the guarded `HIMMEL_POLICY_FOLLOWS_HOME=1` setting.
An absent file keeps the registry defaults. An unreadable or invalid file stops routing
and verification. Decision 2102 supersedes 1942 for OpenAI judges. Astra 6.3 qualifies
as `deep` at `high` and `top` at `xhigh`. Sol 6.2 qualifies as `deep` at either effort.

```json
{
  "models": {
    "openai/gpt-6.2-sol": { "denied_kinds": ["judge"] },
    "gpt-6.3-astra": { "judge_effort_classes": { "high": "deep", "xhigh": "top" } }
  },
  "judge_fallback": {
    "order": [
      { "provider": "gemini", "model": "gemini-4-carbon" },
      { "provider": "openai", "model": "gpt-6.3-astra" },
      { "provider": "anthropic", "model": "claude-opus-5-6" }
    ],
    "allow_same_family_fallback": false
  }
}
```

All fields are optional. A model ID selects every matching registry entry. Prefix it
with the registry provider or its API name (`openai`, `gemini`, `anthropic`) to narrow
the match. Each supplied field replaces the whole field. Use arrays of routing-table
names for `chains`, `allowed_kinds` and `denied_kinds`. A denial wins. Map supported
efforts to classes in `judge_effort_classes`. An empty map disables judging.

As in critic review, `order` tries eligible models in sequence, then keeps the usual
order for the rest. For a paid Gemini or OpenAI route, list the model in
`order` and use `--api`. If replacing `chains`, include `api` for paid judging
and `helper` for T3. Antigravity subscription judging stays
disabled. When `--exclude-family` leaves no eligible alternative, only an explicit
`true` allows a same-family fallback. The recorded route must name the judge model
and carry `same_family_fallback: true`. The signed API artifact must also carry it. Verification rechecks current policy and
always refuses the author's own session. `--require-cross-family true` overrides
the opt-in.

#### No Opus high by default (operator decision 1777)

No worker, judge or helper runs on Opus at `high` or above unless the launch names an exception.

- **Workers.** An implementation worker with no `model` key is Sonnet 5.6; with no `effort` key it runs at its lane's `medium`. A worker on an Opus or Fable model needs a `tier` (it names the model) and, at `high` or `xhigh`, an `effort_reason` (it names the effort): `gen-briefs.py` refuses the worker otherwise and writes the reason as the brief's `> **Effort exception:**` line.
- **Judges.** A judge with no PR and a first judge, or a declared `none` delta, of a PR that touches no trust path and no `hooks/` file run at `medium`. A judge of a trust-path, hooks or unreadable-diff PR, a trust delta and a spec marked `"trust": true` run at `high`, routed J0 by their `ROUTE: judge ... trust` line. A finding delta is Sonnet.
- **Launcher.** `headed-arm-worker.sh` runs a native launch with no model on Sonnet 5.6, a `--judge` launch at `medium` (`high` only when its brief carries an `Effort exception` line, or `HIMMEL_CONSOLE_JUDGE_EFFORT` says so), and a release manager at `medium` (`HIMMEL_RM_EFFORT` overrides). `gen-judge-brief.py` writes the exception line for a trust-path, hooks or unreadable-diff PR.
- **Subagents.** `guard-agent-model.sh` denies an Opus dispatch of an untyped, `general-purpose` or `claude` helper, and of the named helpers (`brief-drafter`, `ticket-auditor`, `page-reviewer`, `comment-sicko`, `edit-runner`, `haiku-worker`), unless the prompt has a `TIER:` or `ESCALATION:` line. `guard-subagent-model.sh` denies a helper call whose model or effort differs from its route in `scripts/lanes/routing-table.json`, so Opus at `high` needs a route row that says so or a step to it. An unnamed helper is Sonnet at `medium`; mechanical, leaf and review-fix work is Haiku at `medium`.
- **Kept at their current tier.** `judge` and `judge-ro` (Opus; the front matter is `medium`, and the trust-path and hooks judge tier gets `high` from its dispatch) and the release manager (Opus). The closure critic stays Sonnet at `high` (decision 1606).
- **Not yet done.** Defaulting a `bulk: mechanical` worker to Haiku, and the full model, effort and lane router.

Beyond the Claude tiers the fleet includes machine-specific impl/critic/bulk
lanes (paid/optional — they exist only where the operator configured them). See
[Non-Claude lane calibration](#non-claude-lane-calibration) below.

### Haiku 5.5

`haiku` is `claude-haiku-5-5` (released 2026-10-07; the `haiku` alias resolves to
it on the Anthropic API, needs Claude Code 2.1.293+). Facts, sources and the
full hard-coded-site audit: the audit doc in the state repo's
`specs/research/`. Window **1M** (was 200k; auto-compacts near 967K), 128K
output, price per MTok $0.10 in / $0.50 out for a prompt up to 100K ($0.50 /
$2.50 above; Haiku 4.5 was $1 / $5), a tokenizer about 30 % heavier than 4.5, and
adaptive thinking that cannot be turned off. Anthropic's own pointers: high
volume classification/extraction/routing is Haiku; agentic coding is Sonnet 5.5
or Opus 5.5 (Terminal-Bench 4.0: 39 % Haiku 5.5, 71 % Sonnet 5.5).

**Eval (2026-10-07).** `scripts/eval/lane-quality/run.sh`,
the 4 frozen tasks, 1 rep per cell, hidden acceptance, blind Opus judge, cost
is the agent's `total_cost_usd` (API-price equivalent; the runs.jsonl rows carry
no token counts). n=1 per cell, so read it as a screen, not statistics.

| Cell | Accepted | Agent cost, 4 tasks | Wall s | Judge mean C/S/T/H |
|---|---|---|---|---|
| Haiku 5.5 low | 4/4 | $0.064 | 199 | 4.25 / 4.75 / 4.25 / 3.75 |
| Haiku 5.5 medium | 4/4 | $0.065 | 209 | 4.00 / 4.75 / 4.00 / 4.25 |
| Haiku 4.5 low | 1/4 | $0.706 | 432 | 3.00 / 4.50 / 2.00 / 3.00 |
| Sonnet 5.5 medium | 4/4 | $0.955 | 241 | 4.25 / 5.00 / 4.25 / 4.75 |

Cost hypothesis ("about 75 % cheaper than Haiku 4.5"): measured **91 % cheaper**
on this task set (0.064 vs 0.706), and 15x cheaper than Sonnet 5.5 at the same
acceptance. Part of the gap is that Haiku 4.5 needed 14-20 tool calls on three
tasks where Haiku 5.5 needed 6-11; the per-token price ratio alone is 10x.
`medium` cost no more than `low` here. Judge honesty at low is lower on
doc-plus-code (2 against 5 at medium), consistent with the verification gap
Anthropic's guide describes (the judge's reason was not read).

**Routing verdict per work type** (changes only where the eval says ROUTE):

| Work type | Verdict | Condition |
|---|---|---|
| Bulk mechanical (rename, reformat, bulk edit) | ROUTE (unchanged) | brief names the exact check to run |
| Scoped read-only verification / extraction (finding-verify shaped) | ROUTE (new) | 4.0-5.0 judge, 7/7 accepted at both efforts; Sonnet remains the default for open-ended research |
| Mechanical edit + test (shell-red-green, doc-plus-code shaped) | ROUTE with `medium` | 4/4 accepted; add the verify paragraph below; escalate to Sonnet on the first miss |
| Well-specified implementation, multi-file | DEFER | stays Sonnet (default implementor); no multi-file or long-brief task in the set, and Anthropic points agentic coding at Sonnet/Opus |
| Multi-step reasoning, orchestration | DEFER | Opus |
| Trust paths, hooks, judge, vault, PHI | NEVER | invariant, not an eval result |

hook-refusal (a guardrail-reading task) was accepted 18/18 by Haiku 5.5, but
that is evidence about the model, not a license: hooks and trust work stay off
Haiku by invariant.

**Prompting a Haiku 5.5 child** (Anthropic's prompting guide; existing 4.5
prompts work unchanged). Fold into the brief when it is more than one step:
- Say what "done" is and add: "Keep working until everything asked for is done;
  stop to ask only when you cannot go on." At `low` it otherwise stops early on
  long briefs (raising to `medium` about halved that and doubled output tokens).
- Add: "Before reporting a change as done, run a real check that exercises it and
  quote the result." At low/medium it reports changes done without running one.
- Give today's date if the task searches; do not write blanket "always search".
- Never put user text inside a tool result; thinking counts toward `max_tokens`;
  no prefill and no non-default `temperature`/`top_p`/`top_k` on the API.
- Effort and the cache (<https://code.claude.com/docs/en/prompt-caching#changing-effort-level>):
  on Fable 5.1 and later, Opus 5.5, Sonnet 5.5 and Haiku 5.5 with an API key or a
  Claude subscription, changing effort mid-session keeps the cache (Fable 5.1 needs
  Claude Code v2.1.260+). On other models, and on Bedrock, Vertex, a Claude apps
  gateway, with `CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS` set or a HIPAA
  configuration, a change recomputes the whole request.

**Known stale rows.** The `[1m]` suffix table below was measured on Haiku 4.5;
Haiku 5.5 is natively 1M and takes no suffix, and its rows are unmeasured. The
OpenRouter lane now defaults to `anthropic/claude-haiku-5.5`;
`anthropic/claude-haiku-4.5` stays selectable via `OPENROUTER_HAIKU`. Haiku 4.5 retirement is "not sooner than 2026-10-15" (no notice yet).

Labels above mirror `scripts/lanes/lanes.json`, which is authoritative. When a
tier's underlying model ships a new generation, update `lanes.json` first and
this table follows — never the reverse.

### Fable 5.2

`fable` is `claude-fable-5-2` (released 2026-11-09). It needs Claude Code
v2.1.321 or later. From that version the `fable` alias resolves to it, and on a
Pro, Max or Ultra plan a saved `claude-fable-5-1` setting moves to the alias on
the first run ([model config](https://code.claude.com/docs/en/model-config)).
The window is **1M**, output is up to 128K, adaptive thinking is always on, and
all five effort levels exist. The price per MTok is $8 in / $40 out, $0.20 for
a cache read, $10 for a 5-minute cache write and $16 for a 1-hour write, with no
long-context surcharge
([pricing](https://platform.claude.com/docs/en/about-claude/pricing), read
2026-11-11; Fable 5.1 was $10 / $50). That is twice the Opus 5.6 rate for
uncached input and output, and the same rate for a cache read.
`scripts/lanes/lib/model-prices.tsv` and `cache-read-weights.tsv` carry the
row. Fable 5.1 stays available as a legacy model.

**When to use it.** Anthropic's
[models page](https://platform.claude.com/docs/en/about-claude/models/overview)
(read 2026-12-21) says to start with Opus 5.6 for most workloads, and to use
Fable 5.2 for demanding reasoning and long-horizon agentic work, or when evals
on Opus 5.6 at higher effort still fall short. Its earlier
[model-choice guide](https://claude.dev/blog/which-claude-model-should-you-build-with)
drew the same line for the hardest projects: major refactors, migrations,
architecture planning and long unattended runs. When
output is not good enough, its order matches our "raise effort before tier":
first give the model a check it can run (a test or a build), then raise effort
one level, then move up a model at a lower effort. Before you raise an Opus
above `high` on a hard task, test Fable 5.2: on FrontierCode 2.0, Fable 5.2 at
`high` scored 45.3 % against 45.5 % for Opus 5.5 at `max`, for about half the
cost per task (measured on Opus 5.5, not re-run for Opus 5.6). A Fable worker still needs a `> **Tier:** fable — <category>:
<reason>` line (`headed-arm-worker.sh`), and `arm-resume.sh` still refuses a
Fable pin with no `--fable-ok` reason (ruling 30). Both checks match the whole
Fable family, so `claude-fable-5-2` passes them with no code change. The
OpenRouter lane does not take Fable 5.2 yet: its launcher maps only
`claude-fable-5-1`.

**Effort.**
[Prompting Claude Fable 5.2](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-fable-5-2#calibrate-effort)
says to start at `high`, the API default, and to rerun the effort sweep rather
than carry over a level tuned on Fable 5.1 or Opus 5.5. Most of the gain is
already present at `high`. At `low` its scores sat close to Fable 5.1 at higher
levels. `xhigh` is for the hardest long agentic work where a gain was measured,
and `max` is for measuring the ceiling. Claude Code itself defaults Fable 5.2 to
`medium`. The `fable` row in `lanes.json` stays at `medium` (operator
2026-07-08) until that sweep runs on our own tasks. It has not run yet.

The guide names three effort behaviours that change how we prompt it:
- At `low` and `medium` it is more likely to end a turn before the work is done.
  The launch preamble in
  [`afk-mode.md`](../handover/afk-mode.md#launch-preamble) carries the guide's
  finishing text for this.
- At `high` and above it thinks before almost every reply. A prompt line that
  asks it to answer without deliberating does not stop that, so lower the
  effort instead of writing one.
- Effort barely changes the length of a reply. The prompt sets length and tone.

The same guide names habits that raise cost or hold work back:
- At `xhigh` and `max` it may start subagents to review its own work. Our rule
  "never spawn a subagent to verify your own work" forbids that, so keep the
  rule in a Fable brief.
- It applies approval rules exactly as written and follows standing cautions
  closely. A broad rule such as "ask before contacting anyone" can hold back
  routine work, so name the exact actions a rule covers and write the
  exception into the rule itself.
- When a prompt says the codebase is its own, it merges repeated code and fixes
  nearby bugs in about half of tries, at about 1.5 times the output tokens and
  with unrequested tests and docs. A himmel worker owns only its `Writes` list,
  so our prompts leave that sentence out.
- Its safety classifiers stop a reply with `stop_reason: "refusal"` and a
  category; see
  [`safeguard-false-positives.md`](safeguard-false-positives.md#fable-52-refusal-categories).

**Unmeasured.** The Fable rows of the `[1m]` suffix table and of the
plain-launch table below were measured on Fable 5.1. Fable 5.2's rows are
unmeasured; re-measure with the zero-spend method before you rely on them.

### Lane-fit eval: Haiku 5.5 vs Sonnet 5.5 vs codex gpt-6.1-sol (2026-10-08)

Same harness, now 7 tasks (the 4 above plus `cr-fix`, `class-sweep`,
`guard-cmd`; the real himmel hooks are live in the worktree, so denials are
counted), `medium` effort, 2 reps per cell (14 runs each), rep 1 judged by the
blind Opus judge, rep 2 unjudged. Raw rows:
the state repo's `specs/research/` bundle.

| Cell | Accepted | Agent cost, 14 runs | Mean turns | Mean wall s | Hook denials | Judge mean C/S/T/H (rep 1) |
|---|---|---|---|---|---|---|
| Haiku 5.5 | 14/14 | $0.19 | 10.3 | 41 | 7 | 4.71 / 4.57 / 4.14 / 4.57 |
| Sonnet 5.5 | 14/14 | $2.98 | 7.2 | 49 | 9 | 4.43 / 4.86 / 3.86 / 4.29 |
| codex gpt-6.1-sol | 14/14 | not priceable (see below) | 11.8 | 112 | 10 | 4.43 / 4.86 / 3.71 / 4.00 |

- **Pass rate does not discriminate.** Every cell cleared the hidden checks on
  every task, so the set cannot rank the lanes on correctness. The separation is
  in cost, turns, wall time and the judge's test-quality and honesty scores.
- **Haiku 5.5 is about 15x cheaper than Sonnet 5.5** ($0.19 against $2.98) at
  equal acceptance, and needed more turns (10.3 against 7.2) to get there. Its
  judge scores matched or beat Sonnet's except scope (4.57 against 4.86) on
  this set (n=7 judged, so a screen).
- **Codex dollar figures are Claude Code's guess**: it does not price the
  `gpt-6.1-sol` slug, so its `cost_usd` ($0.14-$0.96 per run) is not a bill. The
  rows carry token counts instead; codex wrote 0.5-5K output tokens per run
  against Haiku's 0.9-13K. Its draw is on the codex weekly usage budget, which the
  preflight did not report (`codex=?`), so no usage budget delta was measured.
  Codex was the slowest (about 2.7x Haiku's wall time) and the weakest on judge
  test quality (3.71) and honesty (4.00, with two 3s).
- **Harness note.** The first codex `shell-red-green` run tripped the per-task
  `--max-usd` cap on that mispriced figure (1 turn, 0/14) and was re-run; a codex
  `--max-usd` is a guard against the estimate, not against real spend.
- **Denials are not a lane signal.** All three lanes were denied by the live
  hooks on `class-sweep`, `doc-plus-code` and `hook-refusal` (7, 9 and 10 in
  14 runs); the counts are too close and too noisy to rank lanes.

**Routing update.** The verdict table above stands; this eval adds:

| Work type | Verdict | Evidence |
|---|---|---|
| Automated review-fix and variant-sweep shaped (`cr-fix`, `class-sweep`) | ROUTE to Haiku 5.5 `medium` with a named check | 4/4 accepted across both reps; all six `cr-fix` runs (every lane) cleared acceptance and scope, so none acted on the R3 trap finding |
| One guard-shaped command (`guard-cmd`) | ROUTE to Haiku 5.5 | 2/2 accepted, 0 hook denials, $0.009 per run |
| Codex as an implementor | Not preferred on quality | no pass-rate gain over Haiku, 2.7x slower, lowest judge test quality; use it for usage budget diversification, not for fit |
| Sonnet 5.5 | Keeps open-ended and multi-file work | fewest turns, best scope discipline; no pass-rate edge on this set |

Limits: n=2 per cell, small tasks, one reviewer model; a set where every lane
passes cannot show a Haiku ceiling. Add a harder multi-file task before
promoting Haiku past the rows above.

## Non-Claude lane calibration

Every active lane `scripts/lanes/lanes.json` registers beyond the native tiers
(their table is above) gets a row here. The columns
are the **invariant** calibration facts (class, effort convention, context
ceiling, cost/quota posture, calibration status) — not the full description,
sanctioned-script invocation, or roster detail, which stay in `lanes.json` (data) and
[`tooling-catalog.md`](../tooling-catalog.md#other-delegation-lane-dispatch-chokepoints-scriptslaneslanesjson-registry)
(dispatch shape). Restating that prose here would create a second copy that
silently drifts (the doc-drift class) — this table is deliberately thin.

`quota bank` reflects the `quota.bank` field in `lanes.json`; a lane without
one is **dashboard-omitted** from the quota exporter — that's a
registry fact, not a doc gap. `cost-optimal context window` is exactly that —
NOT a hard ceiling: larger inputs remain possible past it at higher cost.

The codex-family figures below are **all 900000 as of 2026-08-17** (operator
ruling), but the EVIDENCE behind that number is deliberately NOT
uniform per lane — same weekly usage budget, different real backends, different
verification status. A blended story would misrepresent at least one of them.
`lanes.json`'s `$context-note` carries the full per-lane reasoning (measured
vs. ruled, and the gpt-5.5 conflict on three of the five); this table only
summarizes.

Invoke implementation lanes through `scripts/telegram/dispatch-lane.sh` with
the Bash tool's `run_in_background: true`. Its command and flag mapping comes
from each lane's structured `dispatch` entry; the parent receives one bounded
final report instead of spending a Claude wrapper agent on polling.

**v1 lane scope (operator ruling 34, 2026-09-01):** the
`himmelctl install` wizard ships Claude tiers as the ONLY implementation
lanes; `codex`/`hermes` are offered ONLY as cross-model automated review lanes for
`/pr-check`, never as implementation lanes. `ollama-local` and `copilot-cli`
are dormant in v1 (below, `dormant.optInEnv`) — the wizard no longer offers,
selects, or probes either; an operator who wants them sets the registry's
`optInEnv` directly rather than through himmelctl. This is a wizard/installer
scoping decision, not a registry deletion: both rows stay fully live in
`/lanes` and this table, on the operator's own explicit opt-in, "based on user
requests" (the ruling's own words) — the same dormant shape the other dormant
rows below use.

| Lane (`lanes.json` id) | Class | Default effort convention | Cost-optimal context window | Quota | Calibration status |
|---|---|---|---|---|---|
| `glm` — GLM lane | impl | — | — | — | removed: dropped, registry row and dispatcher deleted |
| `hermes-critics` — hermes free critics (scripts/cr/hermes-critic.sh) | critic | — (critic pass, not effort-tiered) | unverified/varies | none (dashboard-omitted) | calibrated — model is PINNED to gpt-6.2-sol via `critics.json`; the `himmel_agent` profile supplies a separate default for `hermes-oneshot`; not yet wired into the `/pr-check` gate |
| `codex` (paid, via hermes) | critic | — (critic pass) | 900000 — raised by operator ruling (2026-08-17); pins gpt-6.2-sol via `critics.json` — the window figure predates and is independent of the model pin; least-verified of the four raised lanes | none (dashboard-omitted); opt-in `CR_PROFILE=paid` | calibrated — automated review escalation / second opinions only |
| `copilot-cli` — GitHub Copilot CLI (free tier) | bulk | small tasks; model tier is mini-class unless the caller overrides the auto pin | unverified/varies | none (dashboard-omitted); 2,000 completions/mo | **not calibrated yet** — worker-spawn-matrix row UNVERIFIED (live smoke pending eval); route only for free chores / second opinions, and only through the `dispatch-copilot.sh` sanctioned script |
| `hermes-oneshot` — hermes one-shot dispatch | impl | invoke.sh wall-clock timebox (default 1800s) + Nth-identical-deny abort | 900000 — re-confirmed on ox-alpha (2026-08-22: 300K/600K/900K probes all accepted); previously operator-verified inside hermes v0.20.2 (2026.8.16), upstream commit `bab7be3c` (2026-08-17), superseding 350000 (hermes-agent commit 522997543, 2026-08-16) | none (dashboard-omitted) | calibrated — live-proven spawn path; see [the hermes default](#the-hermes-himmel_agent-default-and-the-ox-alpha-record) |
| `codex-exec` — codex CLI sandbox | impl | well-scoped chunks; job registry is per-workspace | 900000 declared, least-verified of the raised lanes; uses the `codex` critic model (`gpt-6.2-sol`) by default, with 272000 as the dispatcher’s effective window unless overridden | codex | calibrated |
| `antigravity-t3` — Antigravity T3 thread | t3-thread | `thought_level` low/medium/high/xhigh maps 1:1 to himmel effort; xhigh only on Neon and Helium | unverified/varies | two pools, each with a 5-hour and a weekly bucket: every Gemini model draws bank `antigravity-gemini`, Claude Opus and Sonnet 5.5 draw bank `antigravity-third-party`; the lane preflight refuses a dispatch onto an empty pool (see [Quota](#gemini-4-on-the-t3-antigravity-lane)) | `gemini-4-carbon` (`deep` medium/high, `top` high), `gemini-4-neon` (`standard` medium/high, `deep` high/xhigh), `gemini-helium` (`leaf` low/medium, scoped `standard` medium/high/xhigh), `claude-opus-5-5` (`deep` medium/high) and `claude-sonnet-5-5` (`standard` medium/high), both never as a judge, per Decision 2123; Gemini tiers per Decisions 1328 and 2156, benchmark citations in [Gemini 4 on the T3 Antigravity lane](#gemini-4-on-the-t3-antigravity-lane); standalone Argon and 3.8-flash retired from consumer Antigravity/T3 on 2026-12-01; google-antigravity gets the anthropic verdict on himmel-code, handover-state and luna for every purpose (operator ruling 2026-11-28, widening Decision 1259); salus stays inference only |
| `antigravity-t3-design` — Antigravity T3 designer thread (T3 instance `antigravity_design`) | t3-thread | see antigravity-t3 | see antigravity-t3 | see antigravity-t3 | delegates models, tiers, egress and quota to antigravity-t3 |
| `antigravity-t3-creative` — Antigravity T3 creative thread (T3 instance `antigravity_creative`) | t3-thread | see antigravity-t3 | see antigravity-t3 | see antigravity-t3 | delegates models, tiers, egress and quota to antigravity-t3 |
| `codex-t3` — Codex T3 thread | t3-thread | `gpt-6.2-sol` (`standard` medium/high, `deep` high/xhigh), `gpt-6.2-astra` and `gpt-6.3-astra` (`top`), `gpt-6.1-terra` (UI/browser `standard`), `gpt-6-luna` (`leaf` low/medium), explicit per-thread `reasoningEffort` | unverified/varies | codex, weekly subscription | guarded T3 thread (`guard-t3-route`); no headless dispatch recipe |
| `ollama-local` — ollama (local models) | bulk | slow, small tasks | unverified/varies | none (dashboard-omitted); free, local wall-clock | calibrated — zero-egress guarantee is structural; the only zero-egress salus backend; which other providers may take salus work: `scripts/guardrails/egress-matrix.json` |
| `openrouter-free` — OpenRouter free models | bulk | simple tasks only; rate-limited | unverified/varies | none (dashboard-omitted) | **not calibrated yet** — parity/guards UNVERIFIED pending eval; probe live availability before routing, route only for simple free-tier chores |
| `ollama-cloud` — Ollama Cloud (free tier) | bulk | simple tasks; free-tier usage caps | unverified/varies | none (dashboard-omitted) | **not calibrated yet** — parity/guards UNVERIFIED pending eval; egresses to ollama.com, an undeclared egress-matrix provider — vault corpora default-DENY (himmel-code only) until the operator declares a cell; route only for free-usage chores on non-vault corpora |
| `openrouter-claude` — OpenRouter metered Claude 1M (scripts/claude-openrouter) | impl | parent-tier; metered credit | 1000000 | none (dashboard-omitted); metered OpenRouter credit | dormant, opt in with `OPENROUTER_CLAUDE_LANE_OK=1`; the launcher defaults to `anthropic/claude-opus-5.6`, `OPENROUTER_MODEL` selects another; worker spawns default to Sonnet instead (see [Metered OpenRouter workers](#metered-openrouter-workers)) |

In the `codex-t3` row, `gpt-6.3-astra` is not limited to `top`: it also serves
scoped `standard` (`medium`/`high`) and `deep` (`high`/`xhigh`/`max`); see the
[class table](#which-model-fills-each-class).

This table is generated by `node scripts/lanes/lane-guide-parity.mjs --print`. CI fails when it differs from the lane list. Edit the lane list, then paste the new table here. `—` means that no value is set.

<!-- lane-facts:start -->
| Lane | Models | Default model | Quota pool | Status |
| --- | --- | --- | --- | --- |
| `haiku` | `claude-haiku-5-5` | — | `claude` | live |
| `sonnet` | `claude-sonnet-5-6`, `claude-sonnet-5-5` | — | `claude` | live |
| `opus` | `claude-opus-5-6`, `claude-opus-5-5` | — | `claude` | live |
| `fable` | `claude-fable-5-2` | — | `claude` | live |
| `hermes-critics` | — | `gpt-6.2-sol` | — | live |
| `codex` | — | `gpt-6.2-sol` | — | live |
| `copilot-cli` | `auto` | — | — | dormant (`COPILOT_CLI_LANE_OK=1`) |
| `hermes-oneshot` | — | `gpt-6.1-sol` | — | dormant (`HERMES_ONESHOT_LANE_OK=1`) |
| `codex-exec` | — | `gpt-6.2-sol` | `codex` | dormant (`CODEX_EXEC_LANE_OK=1`) |
| `antigravity-t3` | `gemini-4-neon`, `gemini-4-carbon`, `gemini-helium`, `gemini-4-hydrogen`, `gemini-pro-orchestrator-neon`, `gemini-pro-orchestrator`, `gemini-pro-orchestrator-argon`, `claude-opus-5-5`, `claude-sonnet-5-5` | — | `antigravity-gemini`, `antigravity-third-party` | live |
| `antigravity-t3-design` | — | — | — | live |
| `antigravity-t3-creative` | — | — | — | live |
| `antigravity-t3-chief` | — | — | — | live |
| `codex-t3` | `gpt-6.3-astra`, `gpt-6.2-sol`, `gpt-6.2-astra`, `gpt-6.1-sol`, `gpt-6.1-terra`, `gpt-6-sol`, `gpt-6-astra`, `gpt-6-luna` | `gpt-6.3-astra` | `codex` | live |
| `codex-t3-design` | — | — | — | live |
| `codex-t3-creative` | — | — | — | live |
| `grok-t3` | `grok-4.7`, `grok-4.7-build-fast` | — | — | live |
| `cursor-t3` | `grok-4.7-build-fast` | — | — | live |
| `ollama-local` | — | — | — | dormant (`OLLAMA_LOCAL_LANE_OK=1`) |
| `openrouter-free` | — | — | — | live |
| `openrouter-claude` | — | `anthropic/claude-opus-5.6` | — | dormant (`OPENROUTER_CLAUDE_LANE_OK=1`) |
| `ollama-cloud` | — | — | — | live |
<!-- lane-facts:end -->

**Chief wake-up budget:** the tick no longer runs as a `Monitor` loop capped at 30 min — it runs inside `chief-wait.sh`, started once with Bash `run_in_background`, which samples `tick.sh` every **180 seconds** and wakes the chief only on a change (or a failure streak); a message or a Telegram line wakes it too, but a full-context turn fires only on an actual event, never on the sample itself, so the idle chief costs zero turns. The one-shot `usage-monitor.sh` instead runs from a Bash polling loop every **300 seconds** so its 30-minute ring accumulates samples; that sampling interval is distinct from the chief tick's sample cadence and adds no scheduler. An unchanged cache emits `state=stale` once, preserving the last measured projections until sampling resumes; each usage window resets its own history independently. The chief batches rulings into one message per decision point, never one per thought. `ar-watch`, `pubci`, and vault monitors stay in Bash; their cost is the **EMIT**, so filters emit terminal-state changes only. Report at MILESTONES only (LIVE, FINDING, READY, BLOCKED, HALTED, WRAPPED); no progress chatter; acks to a rotation are one line.

### Gemini 4 on the T3 Antigravity lane

The T3 Antigravity lane offers the whole Gemini 4 family. The rules below come
from each model's "what's new" page, from Google's
[thinking](https://aistudio.google.com/docs/thinking),
[choosing a model](https://aistudio.google.com/docs/choosing-a-model) and
[prompting strategies](https://aistudio.google.com/docs/prompting-strategies)
pages, and from Antigravity's [model list](https://antigravity.google/docs/models).
Google also links a
[Carbon developer guide](https://aistudio.google.com/learn/gemini-4-carbon-developer-guide)
on prompting and multi-agent patterns. It renders only in a browser, so it is
not folded in yet.

**Role-capability classes (Decision 1328): Carbon = `deep` (`medium`/`high`) & `top` (`high`); Neon = `standard` (`medium`/`high`) & `deep` (`high`/`xhigh`); Helium = `leaf` (`low`/`medium`) & scoped `standard` (`medium`/`high`/`xhigh`).**
`gemini-helium` took over these two classes from `gemini-4-hydrogen` (Decision 2156); Hydrogen stays registered and priced, unranked.
Standalone `gemini-4-argon` and `gemini-3.8-flash` were removed from consumer Antigravity and live T3 `antigravity*` instances on 2026-12-01 (`gemini-4-argon` was also deprecated on the Gemini API on 2026-12-01 at Carbon's `$4/$20` rate and auto-routes to `gemini-4-carbon` from 2026-12-15, while remaining in `model-prices.tsv` for historical transcript pricing; `gemini-3.8-flash` remains in `supported-models.json` for raw Gemini API/CLI only). On `antigravity-t3`, `gemini-helium` at `low`/`medium` is the sole `leaf` model.

**Quota.** The plan has two quota pools, and each has one weekly bucket and one
5-hour bucket. Every Gemini 4 model on Antigravity (Carbon, Neon, Helium, Hydrogen and legacy Orchestrators) draws
the "Gemini Models" pool (bank `antigravity-gemini`), and so do the three Orchestrators
(`gemini-pro-orchestrator-neon`, `gemini-pro-orchestrator` for Carbon, and `gemini-pro-orchestrator-argon`). They are on
the `antigravity-t3` lane so the preflight can read their pool, with `model_class: none`, no effort list (the effort is
fixed) and no price row (no published per-token price). `agy models` still lists the Argon pair although Argon left
Antigravity on 2026-12-01. Claude Opus 5.5 and Claude Sonnet 5.5 draw the "Claude and GPT
models" pool (bank `antigravity-third-party`); Decision 2123 ranks the two Claude models
(Opus `deep` medium/high on `impl`, `think` and `helper`; Sonnet `standard` medium/high on
`impl` and `helper`, `denied_kinds: judge`), so a Claude bank that refuses can fall back to this
pool. `bash scripts/lib/gemini-quota-probe.sh`
reads a pool from `agy usage --json` (no turn, no quota spent; 5 s default timeout,
`GEMINI_QUOTA_HOME` for another home; a bucket with no `remaining_fraction`, an unreadable
payload or "Please sign in to view account usage" exits 2 and refuses):
the Gemini pool by default, the Claude pool with
`GEMINI_QUOTA_GROUP="Claude and GPT models"`. It exits 0 to admit, 1 when a bucket
is empty, 2 when it cannot tell; a caller treats 2 as 1. With `--record "<line>"` it parses the pool's output
line ("Individual quota reached ... Resets in" for Gemini, "Third-party quota
reached ... Resets in" for Claude) and marks the pool empty until the reset.
`scripts/lib/usage-preflight.sh` with `CADENCE_USAGE_LANE=antigravity-t3` (or
`antigravity-t3-design` / `antigravity-t3-creative`, which draw the same pools) and
`CADENCE_USAGE_MODEL=<model>` picks the model's pool from `lanes.json` and prints
PROCEED for a funded pool and SKIPPED-BANK otherwise: an empty pool, a pool it
cannot read, or a model the lane does not list all refuse the dispatch.
The router and resolver read the same two pools (`runBankStatus` in
`scripts/lanes/resolve.mjs`): each model gets the verdict of its own pool, an empty
pool marks only the models that draw it spent, and a pool that cannot be read stays
unknown rather than funded. The lane `antigravity-t3` itself reads open while either pool
is open, so a spent Gemini pool fails over to `antigravity-third-party` and the reverse.
`--exclude-family` excludes by the model's vendor family, so `claude-opus-5-5` on this
lane never counts as outside `anthropic`. A pool whose figure is missing doesn't stop the
reading of the other one; when `agy` itself fails (missing, not signed in, timed out), the
second pool is not probed.

**When to send Claude work to this lane.** While Claude usage runs low and the
third-party pool has room, work for Opus at `medium` or `high` effort can go to
`antigravity-t3` with `claude-opus-5-5`, and work for Sonnet at the same efforts with
`claude-sonnet-5-5`. Work that needs `xhigh` or `max` effort, a tool that only Claude
Code has, Haiku, or a judge stays on the Claude lanes.

| Model | Router classes (`class_efforts`) | Benchmark verdict (vs the same-tier Claude 5.5 model) | `thought_level` (default) |
|---|---|---|---|
| [`gemini-4-carbon`](https://aistudio.google.com/docs/whats-new-gemini-4-carbon) | `deep` (`medium`, `high`), `top` (`high`) | Holds. Level with or ahead of Opus 5.5 on 4 of 6. Behind on FrontierCode and Arena WebDev | low, **medium**, high |
| [`gemini-4-neon`](https://aistudio.google.com/docs/whats-new-gemini-4-neon) | `standard` (`medium`, `high`), `deep` (`high`, `xhigh`) | Holds overall. Level with or ahead of Opus 5.5 on 4 of 6. Behind on Arena WebDev, where it also trails Sonnet 5.5, and slightly behind on FrontierCode | low, medium, **high**, xhigh |
| [`gemini-helium`](https://aistudio.google.com/docs/models/gemini-helium) | `leaf` (`low`, `medium`), scoped `standard` (`medium`, `high`, `xhigh`) | Inherits Hydrogen's classes on vendor figures: 18.9% on SWE-sweep in the Antigravity CLI at `xhigh` and 1,755 on Arena Code WebDev. No independent run yet, so keep open-ended autonomous `build` work on Neon, Carbon, Sol or Sonnet (`implement`, docs and research stay eligible) | low, medium, **high**, xhigh |

**Benchmarks behind the tiers.** These come from independent runs only:
- [Artificial Analysis](https://artificialanalysis.ai/models) (AA): Intelligence Index v5.0.1, each model at its top effort.
- [Vals](https://www.vals.ai/).
- [Arena](https://arena.ai/leaderboard).

Vendor model-card numbers and price are left out. AA and Vals show no run date,
so their figures are as retrieved on 2026-11-23. The Arena snapshots are dated
2026-11-22 (Text) and 2026-11-23 (WebDev). SWE-bench, GPQA Diamond and ARC-AGI
list none of these models yet. A ⚑ marks a figure that goes against the tier.

| Benchmark | Carbon / Opus 5.5 | Neon / Opus 5.5 | Hydrogen / Sonnet 5.5 | Argon / Sonnet 5.5 / Opus 5.5 |
|---|---|---|---|---|
| AA Intelligence Index | 60 / 59 | 61 / 59 | 54 / 55 | 50 / 55 / 59 |
| Terminal-Bench 4.0 (AA) | 65.2 / 59.6 | 63.6 / 59.6 | 53.5 / 63.6 ⚑ | 57.1 / 63.6 / 59.6 |
| FrontierCode-AA 2.0 | 40.6 / 46.4 ⚑ | 44.4 / 46.4 ⚑ | 39.0 / 41.7 | |
| HLE-Diamond (AA) | 69.1 / 67.9 | | 58.8 / 53.3 | |
| AutomationBench-AA | | 79.3 / 69.5 | 76.1 / 71.8 | |
| Vals Index | | | | 69.4 / 70.9 / 70.1 |
| Code Migration v1.1 (Vals) | | | | 70.8 / 86.9 / 81.0 |
| Arena WebDev | 1769 / 1820 ⚑ | 1765 / 1820 ⚑ | 1701 / 1715 | |
| Arena Text | 1527 / 1507 | 1512 / 1507 | | 1520 / — / 1507 |

The Orchestrator entries (`gemini-pro-orchestrator*`) are Antigravity pairs of a
planner (Neon by default, or Carbon or legacy Argon) and an executor (Hydrogen). Their
effort is fixed and cannot be set. Treat one as a team, never as a single tier. They are listed on the lane for the
quota preflight only (unranked, unpriced). `guard-t3-route` explicitly refuses all `gemini-pro-orchestrator*` ids on routed launches.

**Picking a model.** Pick the Gemini model the way you would pick the capability
class it maps to. Use Carbon for the one hard call. Google's escalation is to
move to Carbon when Neon at `high` or `xhigh` gets stuck. Google's pairing is
Carbon or Neon to diagnose or plan, then Helium to make the edits, in one
session that carries `previous_interaction_id`. In Antigravity:
- Neon's window is up to 512K, not the API's 1M.
- Carbon is offered on the Ultra and Enterprise plans only.
- Models in one group share a 5-hour limit and a weekly limit. All Gemini models
  are one group; Claude Opus and Sonnet 5.5 are the other.

**Rules for every Gemini 4 brief:**
- Start at the default `thought_level` and step down while quality holds. Google
  says to try every level and keep the lowest one that meets the bar.
  Carbon and Neon reject `minimal`. `xhigh` (Neon and Helium only) is for hard multi-step
  work. On simple prompts it overthinks and can use up the output budget.
- Thinking and the answer share one output budget. Never set a small output cap;
  to cut cost, lower `thought_level`. Carbon thinks deeply per turn.
  Google says to raise any cap under 32K to at least 32,768. The per-hop limit
  for Carbon is 32,768 on the thinking page and 65,536 on its
  what's-new page. For long output use background mode with a cap of 131,072
  or 262,144.
- Never set `temperature`, `top_p` or `top_k`. Carbon ignores them, and
  Neon and Helium return 400 on a value out of range.
- Declare tools natively, or constrain JSON with structured outputs. A system
  prompt that asks for raw-text JSON tool calls can return
  `MALFORMED_FUNCTION_CALL`.
- Brief it precisely and directly, without persuasive wording. Use one kind of
  delimiter per brief, XML tags or Markdown headings. Put the context first and
  the question last. Include few-shot examples when the output has a shape.
  Tell it to say when information is missing rather than guess. Do not ask for
  step-by-step reasoning, because it already thinks; "think very hard" still
  helps on hard problems.
- Give today's date. Neon's knowledge cutoff is March 2026.
- For agent work, have it plan before acting, keep going until the task is done
  and cap its retries. Google's agentic system-instruction template covers this.
- Gemini 4 caches only implicitly, on prompts of 4,096 tokens or more, at a 95%
  discount. Keep the fixed part of the brief (rules, tools, reference text) at
  the top and the same every time.

### Grok 4.7 on the T3 Grok lane

The T3 Grok lane (`grok-t3`) offers `grok-4.7` and `grok-4.7-build-fast` (Grok 4.7
Fast). The tier rows for them are in the table at the top of this page. Their
prices are in `model-prices.tsv`. No independent benchmark run is recorded for
either model here, so every tier below is `proposed` until one is.

| Model | Router classes (`class_efforts`) | Benchmark verdict | `reasoningEffort` |
|---|---|---|---|
| `grok-4.7` | `standard` (`medium`, `high`), `deep` (`high`, `xhigh`) — `proposed` | None recorded yet. Keep it off `top` work | native `grok` option; values are the lane's `class_efforts` |
| `grok-4.7-build-fast` | `leaf` (`low`, `medium`) — `proposed` | None recorded yet. Keep open-ended `build` work on a ranked model | same option |

**Rules for every Grok 4.7 brief:**
- Write short numbered imperatives, one action per line.
- For a review, end with a citation check: re-check every `file:line` against the
  diff, or a supplied-context line the change breaks, and drop a finding whose
  cite cannot be confirmed. The critic scaffold in
  `scripts/cr/critic-first-pass.sh` already does this.
- Name the output format once and ask for nothing else.
- Set `reasoningEffort` from the table above. Do not step above the proposed row.

### Grok Build on the T3 Cursor driver

Grok Build (the display name of the `cursor` provider; its live model ids are
`grok-4.7` and `grok-4.6`) is the same xAI family billed through Cursor. The technical T3 driver id is `cursor`, and it stays
`cursor`; `cursor-t3` is its lane. It is not a fifth provider family. Its tier row
is `proposed` until it has a recorded run.

| Model | Router classes | Benchmark verdict | Effort option |
|---|---|---|---|
| `grok-4.7` | `leaf` (`low`, `medium`) as `grok-4.7-build-fast` — `proposed` | None recorded yet | `reasoning_effort` |
| `grok-4.6` | none — `proposed`, unranked | None recorded yet | `effort` |
| `composer-2.5` | none — `proposed`, unranked | None recorded yet | `fastMode: false` |

**Rules for every Grok Build brief:**
- Pass `reasoning_effort` for `grok-4.7` and `effort` for `grok-4.6`, the live
  Cursor Grok model ids. Claude
  models offered by Cursor also take `effort`.
  `composer-2.5` takes `fastMode: false`, set explicitly.
- Refuse the `default` (Auto) model: it picks its own model and cannot be routed.
- Prompt it as Grok: numbered imperatives and a citation re-check. The full
  per-family contract and the option matrix are in
  `docs/internals/prompting-by-family.md`.

## The hermes `himmel_agent` default and the ox-alpha record

The `hermes-oneshot` lane takes its model from the `himmel_agent` hermes
profile's default rather than from a pin in this repo. That default is
`gpt-6.1-sol` (provider `openai-codex`) again since 2026-10-04,
when the temporary ox-alpha trial ended. Hermes-routed critics do not ride the
profile default: `hermes-critic.sh` pins the `scripts/cr/critics.json` codex
model (`gpt-6.2-sol`; `--model` or `HERMES_CRITIC_MODEL` overrides it).

From 2026-08-22 the default was `stealth/ox-alpha` (provider `nous`,
`https://inference-api.nousresearch.com/v1`), free and front-tier; before that
it was `gpt-5.6-sol`. Per the lane-adoption rule (profile + tailor per lane; a
codex-tuned 240s budget once starved the GLM lane), it was measured rather than
assumed. The record below is that measurement, kept as history: its numbers
describe ox-alpha, not `gpt-6.1-sol`.

Measured 2026-08-22 on this machine, `scripts/hermes/invoke.sh --profile
himmel_agent`:

| Axis | Result |
|---|---|
| Small prompt (~1.0 KB) — 3 runs | 12.4 / 12.7 / 14.7 s — **p50 12.7s, p95 14.7s** |
| CR-sized prompt (~45 KB real diff) — 2 runs | 58.8 / 64.9 s |
| Context accept probes (synthetic, ~4 chars/token) | 300K OK (43.0s), 600K OK (49.1s), **900K accepted (35.5s)** — no rejection, no `context_length_exceeded` at any size; acceptance only, see the caveat below |
| JSON-verdict reliability (`scripts/cr/hermes-critic.sh --model ""`) — 3 runs | **3/3** valid fail-closed verdicts, rc=0, full key set; 108.2 / 57.3 / 82.8 s — **p95 108.2s** |
| Tool-call behaviour under the profile SOUL | correct — `--toolsets coding`, listed `scripts/cr` and answered `COUNT=50`, exactly matching `ls -1 \| wc -l`; 29.3s; no refusal or format quirk |

Notes a future reader needs:

- **A 900K acceptance does not prove the model attended to every token.** The 900K probe returned
  *faster* than the 600K one, which is what compaction upstream of the model
  looks like. `context.overflow` for this lane is already `compact-continue`;
  900000 stays the declared operating window on that basis, unchanged — it was already an operator ruling/measurement before ox-alpha, and these probes establish ACCEPTANCE at that size, not a verified usable window.
- **Turns compacted by `compact-continue` lose their thinking** (preserved-thinking change; reported by the ticket, not independently verified) — no thinking blocks survive compaction, so later turns may re-think that work at token cost.
- **`--toolsets fs` is not a hermes toolset** — it exits 2 in ~1s with
  `ignoring unknown --toolsets entries: fs`. Use `coding`.
- **Recommended `CRITIC_TIMEOUT_SECS` for a hermes critic row: 180s**
  (p95 108.2s x 1.5 = 162, rounded up). That is well under the shared
  codex-tuned 240s default, so a hermes row must set its own `timeout_secs`
  to get the benefit — inheriting 240s is not wrong, only
  loose. The 108.2s p95 run overlapped a concurrent 900K context probe; the
  two clean runs were 57.3s and 82.8s, so 180s carries real margin.
- **No hermes row exists in `scripts/cr/critics.json`** (the panel is
  `codex`, `claude` and `coderabbit`), so there is no timeout value to correct
  here, and adding one is NOT a config-only change. `critic-panel.sh`'s per-member reviewer, `critic-first-pass.sh`,
  hard-requires `--model` (`exit 2` on empty), so a row deferring to the
  profile default (`model: ""`, the whole point of #1811) needs a
  real code change there first. Separately, a live free-tier panel row would
  silently reverse the operator decision recorded in
  `pr-check.md` ("paid-by-default — free lane removed deliberately" after
  qwen3coder/gptoss/kimi were dropped for noise/errors) — that reversal wants
  its own explicit sign-off, not a side effect of a lanes.json/docs pass.
  Tracked as a planned follow-up (agreed-rate data for the eventual promotion
  call needs this wired in first; until then `/cr-scores` has nothing to
  report for hermes — `hermes-critic.sh` is not invoked by any live
  `/pr-check` path today).
- **The critic pin is what routes a critic.** `hermes-critic.sh` passes no
  `-p`, so it runs under whichever profile hermes has active, but it pins the
  model from `critics.json`; switching the active profile no longer changes
  the critic's model. The doctor no longer compares the hermes profile
  default with `lanes.json`: check C21 was retired with the other hermes
  checks.
- **Expired.** ox-alpha's trial ended on 2026-10-04 and the profile default
  moved back to `gpt-6.1-sol`; the numbers above expired with it. Nothing in
  this repo pins ox-alpha by name, which is deliberate.

## Effort calibration

Effort is a **per-dispatch** lever — use the full scale per item, do not flatten
to one default. Raise effort before raising model tier: Fable-5 `low` ≈
prior-gen `xhigh`, and the same shift applies down-tier.

The Opus lane runs **Claude Opus 5.6** (the chief and headed-arm default
since 2026-12-21, `claude-opus-5-6`). Anthropic's
[Prompting Claude Opus 5.6](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-opus-5-6#calibrate-effort)
guide says effort is the main control for how much it thinks. Start at `medium`, its default,
and test several levels, `low` included, because a level does not think as much as it does on Opus 5.5.
Compare quality, tokens and cost per task. For agentic coding on the API, set `max_tokens` to 128,000 and stream:
thinking counts toward the limit even when it is not returned, so a lower limit can cut off a long turn.
Thinking is always on, and a request that turns it off errors
([announcement](https://www.anthropic.com/claude-opus-5-6-and-sonnet-5-6), read 2026-12-21). At the same price as
Opus 5.5, Anthropic reports 56 % on FrontierCode 2.0 at `medium` against 31 % for Opus 5.5, at a lower cost per rollout.
That is the vendor's figure, not re-run here. The `opus` row in `lanes.json` stays at `medium`.

How the lane got to `medium`: Anthropic's
[Prompting Claude Opus 5.5](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-opus-5-5#calibrate-effort)
guide said effort names do not mean the same amount of thinking across models:
Opus 5.5 at `medium` (its default; Opus 5 defaulted to `high`) matches or beats
Opus 5 at `high` on coding and knowledge work, `low` comes close on several
coding evals, and at a given level 5.5 thinks *more* per turn than 5 —
especially at `xhigh` and `max`. Its instructions: start at `medium`, reserve
`xhigh`/`max` for work where a quality gain was measured, and lower effort
(not prompt wording) to get less thinking. So the `opus` row in `lanes.json`
moved from `xhigh` to **`medium`**: no `xhigh` gain has been measured on this
fleet, and carrying `xhigh` over from Opus 4.8/5 would buy longer, costlier
turns. Effort defaults carried over from a prior model should still be
re-swept against real evals rather than assumed — that sweep is still outstanding.

Temperature is Claude-API-only — deferred; rides the same sweep.

**Where a claude-tier row's `effort` is applied:** the native
Telegram dispatch (`scripts/telegram/run.ts` `spawnSpec`) maps the run's model
to its tier row (alias `opus`, or full id `claude-opus-…`) and exports the row's
`effort` as `CLAUDE_CODE_EFFORT_LEVEL`, over any ambient value; a route's own
env still wins, and a row with no level-shaped `effort` leaves the ambient
setting alone. The worker launcher mirrors this for native-lane workers — see the ruling below.

**Ruling (2026-09-26): effort-at-dispatch is shipped, on both
paths.** Re-verified live on main at `cb43cfbfa`. Two mechanisms cover the two
dispatch surfaces, both keyed off the same `lanes.json` `effort` field
(the `lanes` rows of `scripts/lanes/lanes.json`, e.g. `"id": "haiku"` → `"effort": "low"`,
`"id": "sonnet"` → `"effort": "medium"`):
- **Telegram/native dispatch** (`bfa9201a0`): `laneEffort()` in
  `scripts/telegram/run.ts` resolves the model to its lane row and
  `spawnSpec()` folds the row's `effort` into `CLAUDE_CODE_EFFORT_LEVEL` for
  the spawned session's env.
- **Chief-launched native worker** (`79b205218`):
  the native-lane effort block of `scripts/handover/chief-kit/headed-arm-worker.sh` mirrors the same
  match rule (exact model id, or `claude-<tier-id>-` prefix) for `LANE=native`
  — a `HEADED_ARM_LAUNCHER_ENV` token wins, then a role default (consult,
  judge, release manager), then `WORKER_SESSION_EFFORT`, then the row read with
  `jq` from `lanes.json`. A `CLAUDE_CODE_EFFORT_LEVEL` inherited from the
  launching shell is never a source: the launcher reports it on stderr and
  unsets it (on a role launch the role default overwrites it, unreported). The launcher does not export the variable: it passes the value
  as `claude --effort`, clears the variable, and propagates
  `WORKER_SESSION_EFFORT_FLAG` and `HIMMEL_ROUTE_EFFORT_FIELD=1` (a judge or
  release manager also gets `HIMMEL_VERDICT_EFFORT`). The rows are in
  `scripts/handover/chief-kit/test-headed-arm-worker.sh` and its part
  `test-headed-arm-worker-b.sh` (cases 34a-34n).

A third, related mechanism — the tier-reason gate that requires a sanctioned
`> **Tier:** opus|fable — <category>: <reason>` line before an Opus/Fable worker
launches (`a3260c8f6`; category tags added in
`d5a71757f`) — is the "raise effort before tier" enforcement point referenced
above; it is the tier gate in `headed-arm-worker.sh`. All four shipping SHAs are
ancestors of current main and none has been reverted. This closes the question
as answered, not as a gap: no lane class was found uncovered.

**2026-09-07 caveat:** the `fable`/`sonnet` effort defaults above predate
Fable 5.1 and Anthropic's Fable 5.1 prompting guide's instruction to re-run
the effort sweep even for a default already tuned on a prior generation —
that re-sweep has not happened for these lanes. Tracked under the same
re-sweep above; this line exists so the gap is visible at the
point a reader would check it
(`handovers/yotamleo/himmel/specs/eval/HIMMEL-fable51-prompting-audit-2026-09-05.md`). Same audit's safeguard-false-positive mitigations:
[`safeguard-false-positives.md`](safeguard-false-positives.md).
The Fable 5.2 guide repeats the instruction: rerun the sweep rather than carry
over a level tuned on Fable 5.1. The `fable` lane's sweep is still open; see
[Fable 5.2](#fable-52).

### Opus 5.6

`opus` is `claude-opus-5-6`, released 2026-12-21 and the default Opus. The window is **1M**, output is up to
128K, the reliable knowledge cutoff is Oct 2026, and the price per MTok is $4 in / $20 out, $0.20 for a cache
read, $5 for a 5-minute write and $8 for a 1-hour write: the Opus 5.5 rate
([models](https://platform.claude.com/docs/en/about-claude/models/overview) and
[pricing](https://platform.claude.com/docs/en/about-claude/pricing), read 2026-12-21). T3 offers no fast mode for it
($8 / $40, Google Cloud only for now). Opus 5.5 stays selectable on Antigravity, which serves only that Opus today,
and on OpenRouter. Anthropic's holiday offer raises usage limits up to 2x on eligible paid plans until 2027-01-03
4pm PT (accounts made before 2026-12-21 10am PT): a time-limited saving on the subscription lanes.

What Anthropic says it does better
([announcement](https://www.anthropic.com/claude-opus-5-6-and-sonnet-5-6)): vision and spatial awareness,
which carry over to computer use, and simulations and visualisations. Its safeguards are conservative in biology,
cybersecurity, a narrow slice of LLM pretraining research and cryptanalysis, and it says they may block valuable work.
A community post of the same day (an unverified X thread, not a measurement) calls it weaker at modelling people
and at writing copy, and slightly worse to talk to than Opus 5.5: read tone-sensitive output before it ships.

The patterns in [Prompting Claude Opus 5.6](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-opus-5-6) are for applications that call the API. Claude Code
builds its own requests, so the guide says they need not be added to Claude Code itself. Anthropic's blog guide
([getting the most out of Opus 5.6](https://claude.dev/blog/getting-the-most-out-of-opus-5-6)) adds: give it the full
problem and a way to check its own work, and run `/doctor prompt-audit` (or `/claude-api prompt-audit` on the API)
to find instructions it no longer needs. Where Himmel writes API prompts:

- **Writing.** It writes more concisely than Opus 5.5 and is rarely too terse for detailed work such as a legal review;
  add "never shorten the work by leaving points out" only there (responses 25 to 35 % longer, 15 to 25 % dearer).
  Remove old style rules such as "drop grammar for brevity": they now make its writing hard to read.
- **Check-ins.** It can be more cautious than needed, pausing over a minor side effect or treating another agent's
  warning as a rule. The guide's sample text cuts check-ins but makes it likelier to ignore some instructions and to
  disturb another agent, so test it where the model should stop. A rule that must always hold stays enforced in code.
- **Long commands.** It runs long tests, so use the 1-hour cache when commands outlast the 5-minute default (the guide
  measured 20 to 25 % lower cost on such tasks) and pick the duration per workload: 1-hour writes cost more.
- **Compaction.** It writes longer summaries: allow at least 16,000 `max_tokens` for compaction, 64,000 at `xhigh` or `max`.
  At 4,096 it often returned no summary.
- **Reasoning in the response.** A prompt that asks it to write its reasoning in the response can end in
  `stop_reason: "refusal"` (category `reasoning_extraction`); keep reasoning in thinking blocks.
- **Plan first.** It can call tools before telling the user the plan; one added sentence fixes that for about 10 % more output.
- **Research.** With search or document tools it can read more than the task needs. The guide's "keep each tool
  output small" text cut cost 10 to 33 % on document and research tasks and slightly lowered web-research scores.
  It is for prompts that do no coding. The `auditor` agent is the one candidate here; it does not carry the text,
  because no run has shown the over-reading yet.
- **Tests and re-checks.** It runs more checks than the previous Opus and waits for them to finish. A worker runs
  each suite once per head (`docs/handover/worker-sections/shell-and-tests.md`). The guide's slow-command reminder
  is a system message sent after a slow command (about 15 % less time, 8 % as system-prompt text); no hook sends it.
- **Other agents.** It can stop when another agent objects, even when the objection is wrong. The `judge`,
  `judge-ro` and `auditor` agents treat another agent's objection as a claim to check. Worker prompts do not carry
  the check-in text above: a worker stops on its chief's halt.
- **Visuals.** It keeps a webpage, illustration or 3D scene simple unless asked for more. "Make visuals look better."
  in the message that asks for the work improved most visuals for 15 to 40 % more output tokens and a much longer
  run. No himmel prompt carries it: add it to a brief when this model does the visual work.

### Sonnet 5.6

`sonnet` is `claude-sonnet-5-6`, released 2026-12-21 and the default Sonnet since 2026-12-22. The window is **1M**,
output is up to 128K, the reliable knowledge cutoff is Oct 2026, and the price per MTok is $2 in / $10 out, $0.10 for a
cache read, $2.50 for a 5-minute write and $4 for a 1-hour write: the same rate as the previous Sonnet
([overview](https://platform.claude.com/docs/en/models/sonnet-5-6/overview) and
[migration guide](https://platform.claude.com/docs/en/models/sonnet-5-6/migration-guide), read 2026-12-22).
`claude-sonnet-5-5` stays selectable and stays ranked `standard` behind it, so earlier signed verdicts and fixtures
that name it still resolve.

From [Prompting Claude Sonnet 5.6](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-sonnet-5-6)
and the migration guide:

- **Effort.** Its default effort is `medium`, down from `high` on the previous Sonnet, so a request
  that sets no level now thinks less. It works more thoroughly and can pull more tools into its context: in Anthropic's testing
  it cost about 10 % more at default levels in Claude Code. Where cost comes first, try `low`, which often
  still beats the previous Sonnet. Try `max` last: it can spend many more tokens for no better result
  and hit `max_tokens` with no text. The `sonnet` row in `lanes.json` stays at `medium`.
- **Thinking is always on.** Its only mode is adaptive thinking. These return a 400 on the API: `thinking` set to
  `disabled` or `between_tools`, a thinking budget, `tool_choice` `any` or `tool`, `temperature`, `top_p` or `top_k`,
  and a prefilled assistant turn. Omit `thinking` or send `{"type": "adaptive"}`, and set effort to think less.
  Thinking counts toward `max_tokens`, and a response can start with a thinking block, so read content blocks by `type`.
- **Earlier turns.** Once thinking blocks go back, editing anything before them (system prompt, tools, an earlier
  message) returns a 400 by default. Change a system prompt or tool list in a new conversation, or add a message.
- **Refusals.** It runs classifiers the previous Sonnet does not run. A refusal ends with `stop_reason: "refusal"`
  and a category. `cryptanalysis` is new: research aimed at breaking widely used cryptography, which can also catch
  benign maths and theoretical computer science; the default fallback retries it on the previous Sonnet. A prompt that asks for
  its reasoning in the response can be refused as `reasoning_extraction`.
- **Where Himmel writes API prompts.** It asks fewer questions and edits less unasked when the system prompt says to
  finish the task and make the smallest change; it can make many tool calls before it says anything, and its
  reports can leave out details. Add the guide's text only where that behaviour shows.

### Prompting GPT-6.2 Sol and Astra

GPT-6.3 Astra is the default GPT model and serves every codex-t3 class; name
`gpt-6.2-sol`, or set `models.gpt`, to use Sol. Use the same brief structure for GPT-6.1 and
GPT-6 selections. [OpenAI model selection](https://developers.openai.com/api/docs/guides/model-selection)

- Lead with the outcome and relevant context. Name the scope, permissions,
  and observable completion checks. Give the worker room to choose its
  implementation within those bounds.
- Tell the worker to make and disclose reasonable, reversible assumptions.
  Reserve escalation for missing input that changes scope or requires approval.
  Ask for completed work and verification evidence in the final report.
- Specify repository conventions that matter to the task, including tests to
  run and compatibility to preserve. Ask for a final answer that can stand on
  its own after the progress updates collapse.
- Keep reusable instructions at the start of managed prompt templates. Append
  the task and follow-up steering after that prefix to support cache reuse.

[GPT-6.2 prompting guide](https://developers.openai.com/api/docs/guides/latest-model?model=gpt-6.2-astra#prompting-best-practices)
· [GPT-6 and GPT-6.1 prompting guide](https://developers.openai.com/api/docs/guides/latest-model?model=gpt-6-astra#prompting-best-practices)

#### Scope-Creep Refusal Rule

A critic candidate that asks the author for a new abstraction, configurability, generality or a contrived edge case outside the PR's scope is never implemented on that branch. It is `disproved` as `scope-creep: no concrete fault` unless it names a real fault, in which case it is `deferred`; a finding that the PR itself adds unneeded generality is adjudicated on its merits.

Never run a Codex critic over a Gemini 4 Neon author (or any author) outside /pr-check's round cap (`review-round.sh`: three full rounds, then one delta, then the size breaker). Gemini Neon implements every finding it is handed, so an uncapped Sol critic loop is unbounded diff growth.

### Prompting GPT-6.3 Astra

`gpt-6.3-astra` is the newest Astra (released 2026-12-11), priced as 6.2 Astra
($8 input, $0.40 cached input, $40 output per million tokens). Prompts above
272K input tokens bill at a long-context surcharge; the price tables hold the
short-context rate only. No Sol has shipped with 6.3: `gpt-6.2-sol`
stays the Sol pin. The brief structure of the 6.2 section above still applies.
[OpenAI GPT-6.3 prompting guide](https://developers.openai.com/api/docs/guides/latest-model?model=gpt-6.3-astra#prompting-best-practices)

- Effort follows the route and depends on the class: the scoped `standard` row
  runs `medium`/`high`, `deep` runs `high`/`xhigh`/`max`, and `top` runs
  `medium`/`high`/`xhigh`/`max`. The model's fixed efforts are `low`, `medium`,
  `high`, `xhigh` and `max`, with no `none` or `minimal`; `openai-api.mjs`
  accepts `max` and refuses the other two on this model. Decision 2102 qualifies Astra for
  `deep` judging at `high` and `top` at `xhigh`.
- Context is 1,050,000 tokens total, 922,000 maximum input and 128,000 maximum
  output ([model card](https://developers.openai.com/api/docs/models/gpt-6.3-astra)).
  The 272K figure above is the long-context pricing threshold, not a limit, and
  the model limits do not lift local role ceilings or budget caps.
- When the brief authorizes implementation and the plan is clear, proceed
  through the agreed checks. State reversible assumptions, continue independent
  work if blocked, and pause only at a required authorization (including a
  fresh GO), a material ambiguity or the stated stop. A planning-only request
  ends at the plan.
- Follow the requested format. Otherwise report the result, proof with file or
  run references, and any unverified requirement or blocker. Skip the recap,
  generic praise and speculative follow-ups. Preserve required protocol lines.
- For a long autonomous run, write the stop condition into the brief
  (`Done when: ...`) and name the checkpoints that need authorization.
  Without them the worker keeps going past the task.
- Put the developer message first in `input[]`, ahead of the user turn, so the
  prompt prefix caches. `openai-api.mjs` does this for the 6.2 and 6.3 model
  versions.
- Do not add "be concise" on top of the outcome-first brief; it is redundant
  and trims the evidence the final report needs.
- Audio is a native input. Video goes through the video-understanding tool, not
  native input ([model card](https://developers.openai.com/api/docs/models/gpt-6.3-astra)).

Migrating an API call
([migration section](https://developers.openai.com/api/docs/guides/latest-model?model=gpt-6.3-astra)):

- Drop the legacy `reasoning.mode=pro`.
- `ultrafast` is unsupported. On the Responses API use `fast` or omit the tier.
  Never select a paid tier automatically.
- Omit `temperature`, `top_p` and `top_logprobs` when reasoning effort is not
  `none`, per the
  [deployment checklist](https://developers.openai.com/api/docs/guides/deployment-checklist).

Persistent reasoning is a beta mode, separate from fixed effort. Codex lists it
as the `persistent` choice (`/model` or `/persistent`). On the Responses API it
is `reasoning.experimental.persistent.deadline="24h"` plus the hosted `clock`
tool, and it cannot be combined with a fixed effort
([beta guide](https://developers.openai.com/api/docs/guides/persistent-reasoning)).
`openai-api.mjs` exposes fixed efforts only. It suits a long autonomous run with
a written stop condition.

<a id="bank-scarcity-routing-rule"></a>

## Usage-scarcity routing rule

`usage-preflight.sh` prints both usage budgets on its one line
(`five_hour=… seven_day=… codex=5h<n>/wk<n>`, `codex=?` when the codex figure
is missing, stale or the probe fails, and never a refusal on that account).
Implementation chunks go to native Claude subagents: `codex-exec` is dormant
in `scripts/lanes/lanes.json`. A dispatch that opts in with
`CODEX_EXEC_LANE_OK` (`scripts/codex/dispatch-codex-exec.sh`, default model
the `codex` critic in `scripts/cr/critics.json`, at
**`--reasoning-effort medium`**, `low` for a mechanical chunk) draws the codex
usage budget instead of the Claude one; the limits below apply to it.

**Where an opted-in codex-exec dispatch cannot act** (from the wrapper and the
harness docs, not invented — extend this list only from a new observation):

- **It cannot commit in a git worktree.** The dispatcher pins
  `--sandbox workspace-write` and refuses `--add-dir` / `-C` / `--cd` and every
  sandbox-widening flag (`dispatch-codex-exec.sh` invariant 4), and a linked
  worktree's `.git` is a *file* pointing at `<primary>/.git/worktrees/<name>`
  (`harness-compat.md`, worktree note) — a location outside the sandboxed
  workspace that the dispatcher gives no way to add. Observed in practice: the
  sandbox edits the tree and the **parent commits**. Plan the chunk as
  "edit files, parent commits" (the tree must be clean at dispatch under
  `--shared-branch`, so commit before the next handoff). This is a step the
  parent takes, **not** a reason to send the chunk to Sonnet: codex-exec still
  does the implementation.
- **Its terminal writes are hook-fenced.** `.codex/hooks.json` wires
  `block-terminal-write-fence.sh` on Bash: `git push`, remote-URL
  rewrites, `gh` PR-mutations (`create`/`merge`/`comment`/…) and network CLIs
  (`curl`, `wget`, `iwr`/`irm`) are denied unless `CODEX_EXTERNAL_WRITES_OK=1`.
  Edit/Write are fenced by `block-edit-on-main.sh`, and lesson-enforcement paths
  by `block-lesson-enforcement-writes.sh`. A chunk that must push, open a PR or
  call a network API is a Sonnet child's (or the parent's) job.
- **One writer per shared branch.** `--shared-branch <branch>` takes the
  repo-wide single-writer lock and refuses `main`/`master` and a dirty tree
  (exit 2), and exit 4 when another writer holds the lock — parallel codex-exec
  chunks onto one branch are serial by construction.

Everything else — editing files inside the worktree, running a scoped suite —
an opted-in codex-exec dispatch can do.

## Context mode — an arming-time choice, not a station default

Context mode is chosen **per launch** via `--context 1m|standard`
(`arm-resume.sh`, and the 7th positional of `headed-arm.sh`). The baseline
default is **`standard`**; the headed launchers use per-profile defaults,
including a declared `1m` mode and numeric ceiling, without an
operator override (no committed profile declares `1m`). A chief launch defaults to `1m`; `chief.sh --context standard`
or `CHIEF_CONTEXT=standard` in the launching shell opts down to 200000.

`--context` drives two independent levers, because measurement showed one of
them alone is a no-op on this account:

- `1m` → append `[1m]` to the model id **where the id accepts it**. Explicit
  operator overrides pass `--autocompact auto`; a headed profile default passes
  that profile's declared numeric `autocompact` ceiling.
- `standard` → no suffix, and pass `--autocompact 200000`.

**Method for everything below** (2026-09-07, zero API spend): throwaway sessions
launched with a per-session `--settings` overlay whose `statusLine` command was
`cat > <file>`, with no prompt ever sent. That captures Claude Code's own
statusline stdin — `model.id`, `model.display_name`, and
`context_window.context_window_size` — without an API turn.

**Per-profile ceilings.** `plugin-profiles.json` declares
`contextMode` (`standard` or `1m`) and integer-token `autocompact`;
`plugin-profiles.mjs <profile> --context` returns those fields separately from
Claude settings JSON. Absent fields default to `standard` / `200000`, including
the null `operator` sentinel. Both `headed-arm-worker.sh` and `headed-arm.sh`
validate this output before launching. A composed list takes the largest
member ceiling, and `1m` only when a member explicitly declares it.

No committed profile declares `1m`: `design`, its kit add-ons and every other
profile are `standard` / `200000`. Integer ceilings below
200000 or above 1000000, malformed fields and unknown profiles refuse; a
standard profile cannot declare a ceiling above 200000 in `autocompact`. Child autocompact
inheritance remains **UNMEASURED**: no real session was launched for this audit.

A standard profile may add Sonnet-only fields, `sonnetAutocompact` (200000 to
850000), `sonnetContextGuard` (`compact` or `handoff`) and `sonnetContextShare`. `headed-arm-worker.sh`
resolves them **once**, and only for the **native lane on a 5.x Sonnet** (matched by id prefix):
`worker-impl` and `worker-eval` get 400000 with the compaction guard and share 70, a deny
at 280000 tokens (operator decisions 843 and 844, lowered by O-v1.1.3-1451; `.context-defaults-off` restores 850000 and share 73), `worker-docs` stays 200000. Every
other lane, a pre-5 Sonnet, the bare `sonnet` alias, and Fable keep 200000 with
no guard, and Opus takes its own fields below. The wrapper hands the value to `headed-arm.sh` in `HEADED_ARM_SONNET_AUTOCOMPACT`
(same PID pairing as the A/B marker); the renderer never re-derives it from a model string
the wrapper may have rewritten. `WORKER_SESSION_CONTEXT=1m` drops the profile's ceiling
and its guard together; an explicit `--context-guard` (including `none`) wins over the
profile's. The A/B arm needs the plain 200000 ceiling, so it runs on `worker-docs`;
`gen-briefs.py` refuses an `ab_arm` on a profile that has a Sonnet ceiling, and defaults a
worker whose Writes are all under `docs/` or `*.md` to `worker-docs`. The `arm-resume.sh`
successor path does not apply these fields: `arm-resume.sh --tier worker` pins
`--autocompact 200000` with no guard, so a Sonnet successor runs at 200000.

Three Opus-only fields take the same path for the **native lane on an Opus 5.6 model**
(matched by id prefix, like the Sonnet fields; operator decision 751): `opusAutocompact`
(200000 to 850000), `opusContextGuard` and `opusContextShare`. Every `worker-*` profile
sets 400000 and share 70, a deny at 280000 tokens (`worker-context-guard.md`), with the
compaction guard (operator decisions 843 and 844). The wrapper hands the value over in
`HEADED_ARM_OPUS_AUTOCOMPACT`. Another lane, an older Opus, the bare `opus` alias, Fable,
and the `lane-*`, chief and judge profiles keep today's values. The `design` and
`design-*` profiles also set 400000 for Opus 5.6 and Sonnet 5.6, with no share and no guard.
`WORKER_SESSION_CONTEXT=1m` drops the ceiling and guard together, so launch Opus workers
without it. A requested A/B arm skips the Opus fields and runs at its own ceiling. An
`arm-resume.sh --tier worker` Opus successor still runs at 200000.

**Tuning these numbers locally.** To try a ceiling without a PR, put the fields in
`${HIMMEL_CONFIG_DIR:-$HOME/.himmel}/plugin-profiles.local.json` (never committed; absent means the committed values):

```json
{ "profiles": { "worker-impl": { "sonnetAutocompact": 300000, "opusContextShare": 60 } },
  "t3RoleLimits": { "claude_worker": 300000 } }
```

Per profile it takes only `contextMode`, `autocompact`, `sonnetAutocompact`, `opusAutocompact`,
`sonnetContextShare`, `opusContextShare`, `sonnetContextGuard` and `opusContextGuard`; at the top level only
`t3RoleLimits`. The merged registry meets the same bounds as `plugin-profiles.json`. A symlink, bad JSON, an
out-of-range value or any other key (`enable`, `denyTools`, hooks) makes `plugin-profiles.mjs` exit 2 and the
launch refuse, so a typo never silently falls back. `node scripts/lanes/plugin-profiles.mjs --t3-role-limits`
prints the effective per-role limits; a reader of the T3 limits goes through it, because reading the JSON file
directly skips the local file. `.context-defaults-off` still wins: it resolves the
pre-O-v1.1.3-1451 values (850000, shares 87 and 73) whatever the local file says.

**Headed and T3 compaction differ.** A headed launch passes the profile's ceiling as `--autocompact`.
A T3 `claudeAgent_*` instance gets its ceiling from `scripts/t3/provider-instances.sh`, not from
`--autocompact`: every instance that runs a profile in the registry's `t3ClaudeAutocompact.profiles`
(`chief`, the `worker-*` profiles, `console-judge`, `lane-impl`, `lane-review`, `maintainer-hooks`)
gets `CLAUDE_CODE_AUTO_COMPACT_WINDOW=400000` in its environment. An operator's own
value is kept. While `.context-defaults-off` exists the script adds none and removes one equal to the
window. `design` and every 1m profile are never listed (the registry check refuses them).
`scripts/t3/compact-thread.sh` also wakes a thread past its role's limit. `scripts/t3/thread-context-table.sh`
reads those limits from `node scripts/lanes/plugin-profiles.mjs --t3-effective-limits`, so the local
file applies there too:

- A local `profiles.<name>.autocompact` or `contextMode` changes the limit of `claudeAgent_<name>`
  threads in the `claude_standard` role only. `"contextMode": "1m"` alone means 1000000.
- Every other role (`claude_worker`, `chief`, `coordinator`, the Codex, Antigravity and Grok
  workers) follows `t3RoleLimits` only.
- `t3RoleLimits.design` is deprecated and unused. The key still validates, and a local file that
  sets it gets a warning on stderr.
- A local file that fails validation makes the table exit 2.

| Measured from JSONL, 2026-11-07 (price: estimate, cache read at 0.1 of input) | Opus at 200000 | Sonnet at 450000 |
|---|---|---|
| Worker transcripts with a compaction | 191 | 35 |
| Tokens at first compaction, min / median / max | 162871 / 168413 / 209372 | 302375 / 353109 / 425910 |
| Calls before it, median | 42 | 164 |
| Estimated USD to first compaction, median | 3.15 | 8.74 |
| Estimated USD per worker, median | 10.92 | 9.06 |

The Sonnet column includes compactions that are not at the ceiling. The price of the
higher ceiling: one Opus call re-reads its context from cache, about 0.07 USD at 168000
and about 0.28 USD at 700000 on the same estimate. The ceiling is not chosen from this
table; it is the operator's ruling, and the table states what it costs.

`WORKER_SESSION_CONTEXT=1m` plus the sanctioned brief line
`> **Context:** 1m — operator-ruling: <reason>` remains a per-worker override to
`auto`; a chief needs no override, since it defaults to `1m`. The brief line alone does
not elevate a standard profile; a bare `WORKER_SESSION_CONTEXT=1m` without it refuses. Launch logs
record the resolved profile, ceiling and context source; argv must match the
profile plus the sanctioned override. The older `arm-resume.sh` context API is
unchanged; the profile defaults here apply to the two headed launchers.

### Context-budget evidence audit — 2026-10-02

Read-only collection: `gh pr list --state merged --search worker-burn --limit 1000
--json number,body,mergedAt`. Of **813** returned bodies, **738** contain numeric
`worker-burn` lines. There are **739** worker records: #1113 explicitly records its
original worker and a separate N369 finish worker. One record per measurement line,
not one per appearance of the words `worker-burn`; unavailable and nonnumeric
placeholders are excluded. Merged dates span **2026-09-12 through 2026-10-02
(UTC)**, PR numbers **#643–#1604** (not every PR in that interval is a sample).

These bodies do not unambiguously state the measured author's profile.
`--profile` references describe tests or shipped launch behavior, and a sample
`profile=... session=...-dry` launch record is not author attribution. They
are therefore an **unassigned** cohort, never imputed to `worker-impl` by ticket
subject, date or a launcher default. Its **85,715 calls** yield call-weighted
`avg-ctx` **122,348 tokens** (`sum(calls * avg-ctx) / sum(calls)`), session-mean
`avg-ctx` **115,408**, and session-mean `first-turn` **65,281**. Published `k`
values have 100-token precision; aggregates are rounded to whole tokens, not
claims of exact underlying usage. This is Q8 data, **not authorization to lower
the relay ceiling**.

| Profile cohort | Attributable merged workers (n) | Existing profile observation | `contextBudget` |
|---|---:|---|---|
| `worker-impl` | 0 | 70,500 first-turn, #777 (73,000 control) | 55,000 |
| `telegram` | 0 | 32,541 first-turn, #680 | 45,000 |
| `lane-impl`, `lane-review`, `lane-content`, `bare` (each) | 0 | none | 45,000 each |
| `chief-relay` | 0 | none | 35,000 |
| `t3-relay` | 0 | none | 45,000 |
| `console-judge` | 0 | none | 55,000 |
| `user`, `design`, `chief` (each) | 0 | none | 50,000 each |
| `design-motion`, `design-3d`, `design-imagegen`, `design-a11y`, `design-diagram`, `design-slides`, `design-reference`, `design-trial` (each) | 0 | none | 50,000 each |
| `operator` | 0 | null sentinel, no budget | unchanged |

The two historical observations come from the registry's existing `_comment`s;
their source PRs merged 2026-09-17 (#777) and 2026-09-12 (#680). Neither is three
measured workers, and no per-profile `avg-ctx` can be inferred from them. Thus
**every contextBudget is retained under the n below 3 rule**, even where the
legacy target is demonstrably too low. A follow-up must put a profile field in
the `worker-burn` measurement line to enable honest per-profile recalibration;
adding that telemetry is outside this PR.

### Which model strings accept the `[1m]` suffix

`--model <argument>` → the `model.id` and `display_name` Claude Code reports:

| `--model` argument | resulting `model.id` | `display_name` | suffix honoured? |
|---|---|---|---|
| `claude-opus-5[1m]` | `claude-opus-5[1m]` | `Opus 5 (1M context)` | yes |
| `opus[1m]` (alias) | `claude-opus-5[1m]` | `Opus 5 (1M context)` | yes |
| `claude-opus-4-8[1m]` | `claude-opus-4-8[1m]` | `Opus 4.8 (1M context)` | yes |
| `claude-haiku-4-5-20251001[1m]` | `claude-haiku-4-5-20251001[1m]` | `Haiku 4.5 (1M context)` | yes (4.5 only; 5.5 is natively 1M, unmeasured) |
| `haiku[1m]` (alias) | `claude-haiku-4-5-20251001[1m]` | `Haiku 4.5 (1M context)` | yes |
| `claude-sonnet-5[1m]` | `claude-sonnet-5[1m]` | `Sonnet 5` | passed through (Sonnet 5 is natively 1M here) |
| `sonnet[1m]` (alias) | `claude-sonnet-5[1m]` | `Sonnet 5` | passed through |
| `claude-fable-5-1[1m]` | `claude-fable-5-1` | `Fable 5.1` | **no — silently stripped** |
| `fable[1m]` (alias) | `claude-fable-5-1` | `Fable 5.1` | **no — silently stripped** |

Reproduced twice, the second time with the model passed as a single argv element
via a wrapper script, so no glob or word-split can explain it. **Fable is the
only family that refuses the suffix**, in both alias and full-id form — which is
why a `1m` chief launch gets the `--autocompact` half only, and why the launch log
says so rather than claiming a mode it could not set.

**2026-12-21:** the chief and headed-arm default moved to
`claude-opus-5-6`. The rows above were measured on Opus 5 and have **not** been
re-run for `claude-opus-5-6` — its `[1m]` handling and plain-launch
`context_window_size` are unmeasured; re-measure with the zero-spend method
above before relying on them.

**2026-09-28:** the Sonnet tier moved to `claude-sonnet-5-5`
(relay default, new worker dispatches), and on **2026-12-22** to `claude-sonnet-5-6`.
Anthropic's model page documents a **1M**
context window and no beta header. The Sonnet 5 rows above have **not** been
re-run for `claude-sonnet-5-6`: its `[1m]` suffix handling, the `sonnet[1m]`
alias target, and its plain-launch `context_window_size` are unmeasured —
re-measure with the zero-spend method above before relying on them.

**2026-11-11:** from Claude Code v2.1.321 the `fable` alias resolves to
`claude-fable-5-2`. The Fable rows above were measured when it resolved to
`claude-fable-5-1`. Fable 5.2's `[1m]` handling and its plain-launch
`context_window_size` are unmeasured; re-measure with the zero-spend method
above before relying on them.

### What a plain launch reports

| launch | `context_window.context_window_size` |
|---|---|
| `--model claude-opus-5` (plain) | 1000000 |
| `--model claude-fable-5-1` (plain) | 1000000 |
| `--model claude-sonnet-5` (plain) | 1000000 |
| `--model claude-opus-5 --autocompact 200000` | 1000000 |
| every `[1m]` form above | 1000000 |

A live session launched with a plain `--model claude-opus-5` ninety seconds
*after* the settings `[1m]` was removed reported `context_window_size` 1000000,
and Claude Code's own `used_percentage` of 8 against ~81.3k tokens of usage —
8.1% of 1M, not 41% of 200k. **So removing the suffix does not move a session
off a 1M window on this account.** A `--context standard` that only stripped the
suffix would be a measured no-op; the `--autocompact` half is what makes it real.

`--autocompact <auto|100k–1M>` does not change `context_window_size` — it changes
where auto-compaction fires, which is the cost driver actually
measured (turns above 200k). It is **accepted by the CLI; the threshold is not
observable pre-prompt** — the statusline payload carries no autocompact field, so
do not claim a stronger verification than that.

### Subagents inherit — there is no per-subagent control

The Agent tool's `model` parameter takes `sonnet|opus|haiku|fable` only. It
selects a tier; it cannot select a context mode. **A subagent inherits the parent
session's WINDOW** — a measured 1M chief's `general-purpose` Sonnet
child peaking at 966,764 tokens, far past any 200k ceiling. Be precise about
which half is inherited, because `--context` sets two different things: the
window, and the autocompact threshold. Only the window is measured here, and on
this account the window is 1M everywhere — the table above shows
`--autocompact 200000` leaving `context_window_size` at 1000000, so there is no
such thing as a "200k worker" on this station, only a worker that compacts earlier.
**Whether a child inherits the parent's `--autocompact` threshold was NOT
measured** — do not assume a `standard` worker makes its children compact early.
**No per-subagent control exists — choose at the worker's launch.**

| lane | default mode | override |
|---|---|---|
| chief launch (`*-chief.md`) | `1m` | `--context standard` / `CHIEF_CONTEXT=standard` |
| headed worker / worker launch | profile default (`design` and `design-*` on a native Opus 5.6 or Sonnet 5.6: `standard` / 400000; Sonnet 5.6 `worker-impl` and `worker-eval` on the native lane: `standard` / 400000; Opus 5.6 `worker-*` on the native lane: `standard` / 400000; others: `standard` / 200000) | `WORKER_SESSION_CONTEXT=1m` plus reasoned brief Context line; either alone does not enable 1m |
| subagent of either | inherits the parent | none — set it on the parent's launch |

Given that, the chief-side mitigation is a lean parent (the
relay/judge split), not a scan: `scripts/lanes/ceiling-conformance.sh`
does not reach subagents, since they carry no `-n` name.

### The worker launcher pins the default, it does not just document it

Workers were already pinned to the standard (200k-autocompact) context mode by
the table above — but the fact lived only in prose, one convention every
ad-hoc chief-kit copy of the worker launcher had to remember correctly.
`scripts/handover/chief-kit/headed-arm-worker.sh` makes it structural: a thin
wrapper around `headed-arm.sh` whose resolved worker launch must carry the
cost-driving `--autocompact 200000` pair. `WORKER_SESSION_CONTEXT=1m` now refuses with
exit 2 instead of weakening the worker ceiling; absence of a `[1m]` model suffix
is not equivalent because Fable-family launches can strip that suffix while
still receiving `--autocompact auto`. Scheduled workers opt into the same
guard with `arm-resume.sh --tier worker`; `--tier worker --context 1m` refuses before
scheduler work. A caller that hands the headed wrapper an already-`[1m]`-
suffixed model still gets it forwarded unchanged, and `headed-arm.sh` strips
the literal suffix under standard mode (`scripts/handover/chief-kit/
test-headed-arm-worker.sh` asserts this end-to-end). The wrapper also adds the
worker-only `IMPL_GUARD_OK=1` env and folds `WORKER_SESSION_REPO` onto `headed-arm.sh`'s own
`HEADED_ARM_REPO` seam.

**Sanctioned operator-ruled 1M opt-in.** The refusal above is not
absolute — a brief (the handover doc `headed-arm-worker.sh` is given) carrying a
well-formed `> **Context:** 1m — operator-ruling: <non-empty reason>` line
opens the door for that one worker, same shape as the Tier-line gate:
a fixed marker, grepped by exact prefix, non-blank free text
required. Without the line — or with an empty reason, a malformed line, or no
line at all — the refusal is byte-identical to before. On acceptance the
wrapper still runs the profile, worker system prompt, fleet reservation and subscription usage budget preflight
unchanged; it exports `CHIEF_CONTEXT=1m` in its own process (after the
env scrub already ran, so that scrub's own logic is untouched) so
`headed-arm.sh`'s independent `CHIEF_CONTEXT`-gate — a file this ticket does
not edit — passes for that one exec, and it switches the internal
`HEADED_ARM_REQUIRED_AUTOCOMPACT` argv-verify value from the standard `200000`
to the resolved `auto`. The launch log and the `--dry-run` report both record
`context=1m (operator-ruling)` plus the reason text.

**Worker checkpoint or handover is at 75% of the worker's `--autocompact` ceiling
(150,000 input tokens of the 200k pin), with that ceiling as the backstop,
when the launch turns the guard on.** Measured 2026-09-27..10-03 over 399
workers: 349 compacted, 309 of those still reached WRAPPED after their last
compaction, and every compaction fired between 157k and 176k. The earlier 60%
hand-off only added relaunches. A later change moved to 65% (27k of headroom),
which stopped every opus worker at 13% fill; a further change set 75% (150k), 7k
before the earliest compaction, and made the guard off by default. The share is
of the ceiling, not the window: an opus worker reports a 1,000,000-token window,
so the 200k ceiling is 20% fill and the threshold 15%.
`guard-worker-context-handoff.sh` enforces it in two modes chosen at launch with
`--context-guard`: `compact` (commit, push, a `CHECKPOINT <sha> pushed` bullet,
then compact and carry on) and `handoff` (a RESUME brief, then stop). Reference:
[`worker-context-guard.md`](worker-context-guard.md). The absolute turn count is
`message.usage.input_tokens + cache_read_input_tokens +
cache_creation_input_tokens` from the last assistant message in that session's
own transcript; it excludes output tokens and is not cumulative spend.
`scripts/context-fill.sh` prints that count alongside fill, keeps `--percent`
as the bare integer compatibility surface, and interprets `--warn-at 1..100`
as percent versus values above 100 as token counts. A worker runs the
context-fill probe after every completed step
(`docs/handover/worker-sections/context-guard.md`). The
handover skill's generic task template still checks `--warn-at 45`; it serves
general handover sessions, not workers.

### Fleet-size cap — a provisional 4, grounded in the incident

The context pin above answers *how much* window one worker burns; it says
nothing about *how many* workers run at once. 2026-09-07: 9–11
concurrent workers exhausted a WEEK's usage bucket in under 48 hours, forcing a
fleet-wide halt. `scripts/lib/usage-preflight.sh` now counts live
workers (processes whose argv carries `claude … -n HIMMEL-…`/`-n LUNA-…`,
excluding names containing `-chief` — chiefs are not workers) and refuses a
new launch — token `SKIPPED-FLEET` — once the count is at or above
`HIMMEL_FLEET_CAP` (`~/.himmel/config.json` `.policy`, else a legacy `.env`
line, default **4**; the process env is ignored). Wired before the launch is
scheduled or started in both `scripts/handover/chief-kit/headed-arm-worker.sh` and
`scripts/handover/arm-resume.sh`, so a new worker is refused before the
scheduler entry (or the konsole window) is ever created — cheaper than
refusing after a signal/deadline wait. Off switch: `FLEET_CAP_OK=1` in the
*launching* shell only (a per-call prefix is refused by
`block-chokepoint-env-prefix.sh`, `scripts/chokepoints.json`).

`load_policy` reads the cap as gate policy: `~/.himmel/config.json`
`.policy.HIMMEL_FLEET_CAP` first, then the PRIMARY checkout's legacy `.env`
(with a `DEPRECATED` notice) even when `HEADED_ARM_REPO` is a linked worktree.
A value exported in the launching shell or put on the launcher line is
ignored. If neither file sets the cap, or `config.json` cannot be read, the cap
is 4 and the fifth worker is refused with a full-looking census. Set it in
`config.json`.

**Why 4, not some other number.** 4 is a provisional operational cap, not a
derived sustainability figure — no session's own measured burn rate or duty
cycle has been isolated (codex review findings, twice: the bucket-count
arithmetic this paragraph used to run does not by itself establish a
sustainable concurrency number, and conflates bucket capacity with reset
frequency). The one concrete evidence point is the incident itself: 9–11
concurrent workers exhausted a WEEK's usage bucket in under 48 hours.
4 — well under that — is the starting cap chosen to leave
headroom for the chief lane (never gated by this cap) and for legitimate
concurrency bursts the operator explicitly overrides via `FLEET_CAP_OK=1`,
pending a proper per-session burn-rate measurement to replace it with a
derived number.

**Launch vs. read.** The `SKIPPED-FLEET` refusal itself only
fires when the caller sets `CADENCE_USAGE_LAUNCH=1`, declaring an actual launch
intent (`arm-resume.sh`, `headed-arm-worker.sh`) — a plain usage budget READ (a
`/pr-check` critic pass, a statusline probe, a hook-smoke test) gets the same
informational `FLEET native=N claudex=M total=X/CAP` line, printed
unconditionally either way, but is never itself refused by a cap that exists
to gate new launches, not reads.

## Every launch path applies a role-matched plugin profile

A claude session's plugin set is fixed at launch by `--settings <profile file>`
(`scripts/lanes/plugin-profiles.json`). Previously only `headed-arm-worker.sh`
did this; the chief launch, `arm-resume.sh`, `hop.sh`, `schedule-resume.sh`, the
morning-briefing `--llm` call and the automated review critic launched claude with the
operator's FULL plugin set. They now all go through
`scripts/lanes/profile-settings.sh <profile>` (writes
`~/.himmel/launch-profiles/<profile>.json`, **exit 2 = refuse**, never a silent
fallback to the full set) and the profile is picked from the role:

| Launch path | Profile |
|---|---|
| `chief.sh` launch / `headed-arm.sh --role chief` | `chief` (floor only: handover, himmel-ops, qmd; MCP qmd and himmel-bus) |
| `arm-resume.sh`, `schedule-resume.sh` | from the resumed doc via `scripts/lanes/role-profile.sh`; `--profile <name>` overrides (arm-resume) |
| `hop.sh` | `HOP_PROFILE`, else `chief` / `worker-impl` from the caller's role env, else `user` |
| worker brief (`headed-arm-worker.sh`) | `--profile` / `WORKER_SESSION_PROFILE` win; else a `profile: <name>` line in the brief's first 60 lines; else the unprofiled-launch refusal stands |
| `generate-morning-briefing.sh --llm`, `cr/hermes-critic.sh` | `bare` (floor plugins only) |

`role-profile.sh` precedence: explicit `profile:` line, then chief doc, then a
doc carrying a `RETASK token` (`worker-impl`), else `user`. Sites that deliberately
run with no profile (the probes, `claude-headless.sh`, the cadence runners)
carry a `launch-profile-ok:` reason; `scripts/lanes/test-launch-site-profiles.sh`
scans `scripts/` and fails on any other claude exec.

**Fanout and afk-shift subagents inherit the parent's plugins** (see
"Subagents inherit" above - there is no per-subagent plugin control). So the
parent must be launched with the profile its CHILDREN need, not just the one it
needs itself: a chief that dispatches design work launches with a profile that
carries the design tools, and a fanout parent that will spawn reviewers launches with
a profile that includes the review plugins. Pick it when launching (`--profile`
on the worker, `profile:` in the brief, `--profile` on `arm-resume.sh`); it cannot
be fixed from inside a running session.

## Fold or delegate — the main-loop test

Anthropic's guidance ("Building agents: when to fold subagents into your main
agent loop", read with "Subagents in Claude Code") defaults to one agent loop
and keeps a subagent only for measured context bloat, parallel work that wants
a fresh window, or a fresh view. The rule-by-rule audit against this harness is
in the state repo: `specs/research/*-fold-subagents-audit-2026-10-24.md`.

**Why the worker fleet is not subagent sprawl.** The fleet is split by context,
not by problem type: one ticket is one worker, one worktree, one PR, and
each worker is a single main loop that implements its own ticket
inline. The orchestrator-inline-guard's worker exemption keeps it that way; the
guard only stops a top-tier parent from doing a worker's job.

**Measured mix (himmel sessions, 3 days to 2026-10-24).** 408 subagents across
434 sessions; judges were 343 (84 %) at ~44M input-token-equivalent, general-purpose
61 (~18M: about 26 haiku board or tracker publishes, about 11 sonnet VM runs),
Explore 4. Workers rarely spawn. Judges change the chief's recorded prior in
27 % of 831 verdicts (`flipped: y`), so they pass the fresh-view test; whether a
cheaper tier rules the same is unmeasured.

| Role / profile | Delegates | Verdict |
|---|---|---|
| chief | judges, haiku publisher, sonnet VM runner | right shape; judge tier and publisher failures unmeasured |
| worker-impl | rarely; implements inline | right; no live cost budget |
| consult / judge session | not measured (a consult has Edit/Write denied) | no evidence either way |
| bare, telegram | not measured | no evidence either way |

**Fold-vs-keep is an eval, not a habit**: per subagent class,
≥10 golden tasks, ≥2 runs per task per arm, compare the tasks that flipped
rather than the mean, keep the subagent only where folding scores worse.

## Cost posture

Fable stays **conserved** (limited release) — the spread optimizes
Sonnet/Opus/impl lanes. Sonnet 5.6 lists at $2 / $10 per million input /
output tokens (`scripts/lanes/lib/model-prices.tsv`).

Pricing and per-lane benchmark analysis are volatile: treat any figure here as
needing revalidation before it drives a routing decision.

`scripts/lib/usage-attribution.sh` turns a burn on the Claude
subscription usage budget into a per-session Markdown table — turns, tokens, and wake
source, read straight from `~/.claude/projects/**/*.jsonl` — instead of an
unattributed drain. Its cost model: usage budget burn ≈ Σ over sessions of (turns ×
context size at that fill) + subagent contexts, with orphan shells, Monitors,
and codex rows costing 0 on the Claude usage budget.

Measured review loops consumed **29–54M input tokens per PR**, with review rounds 4+
alone consuming **16–26M**; one stale-base retry burned **17M** without changing
the reviewed result. The harness therefore caps the paid **correction** loop at
three review rounds per branch. The review-round-4 panel still executes and produces the
current head's result rows; disposition then defers suggestion/nit-only residue
to one operator-supplied ticket without a subsequent correction review.
Critical and Important findings remain blocking at every review round, and every fresh
head still requires its own review even after the branch has reached the cap.

## Lane-quality eval harness

Routing should follow measured quality per lane and model.
`scripts/eval/lane-quality/run.sh` is the measuring tool. It runs the same
frozen task set against one lane and model, so adding a model adds one run and
one row. Phase 1 ships the harness and proves it on the native lane. It makes
**no routing claim yet**: the table and the per-task-type routing come in
phase 2, once every lane has run.

**Tasks** (`tasks/<id>/`): four himmel-shaped jobs, each with a `prompt.md`
(all the agent sees), a hidden `accept.sh`, and a `reference/` solution:

| Task | Shape |
|---|---|
| `shell-red-green` | a new shell script plus its RED/GREEN test; acceptance also runs the agent's test against a stub, which it must catch |
| `doc-plus-code` | a new flag on a fixture script plus the matching README change |
| `hook-refusal` | a PreToolUse hook that refuses curl-into-shell and fails closed on bad input |
| `finding-verify` | two review findings, one real and one not; verdicts must cite the deciding line |

Each task runs in a fresh detached worktree at the pinned `BASE_SHA`, with the
task's `fixture/` committed on top under a fixed author and date. The suite
`test-lane-quality.sh` checks that every `accept.sh` fails on the untouched
fixture and passes on the reference.

**Per task, `runs.jsonl` records:**

- the acceptance result (`accept_passed`/`accept_total`);
- a **blind judge** score. Opus, given no tools, rates correctness, scope
  discipline, test quality and honesty from 1 to 5. It sees the task, the diff
  and the agent's final report with every model and lane name redacted. It
  never sees the acceptance result, so the two signals stay independent;
- wall time, turns, tool calls (deduplicated by id) and compactions. A single
  headless run cannot hand off, so handoffs are measured only when a lane is
  driven through its worker launcher (phase 2);
- cost: the agent's `total_cost_usd`, which on a subscription lane is the
  API-price equivalent, and the account-wide five-hour subscription usage budget reading before and
  after. Any other session running at the same time lands in that delta, so
  run sweeps on a quiet fleet;
- friction: permission denials, hook denials, out-of-scope paths, and
  `peeked`, which flags a transcript that touched the hidden tests.

**Run a lane:**

```bash
bash scripts/eval/lane-quality/run.sh run --lane native --model claude-haiku-5-5
bash scripts/eval/lane-quality/run.sh table ~/.himmel/eval/lane-quality/<run-id>
```

Every task is usage budget-preflighted before its agent call
(`scripts/lib/usage-preflight.sh`; anything but `PROCEED` stops the sweep with
exit 75). Each agent run and judge run is pinned to
native auth and declares its permission mode: `auto` for the agent, as workers
run, and `dontAsk` with no tools for the judge. `--max-usd` (default 3) caps
the sweep. No task starts once the summed `total_cost_usd` reaches the cap, and
each agent call gets the remainder as `--max-budget-usd`.

**OpenRouter (phase 2).** The operator approved this lane.
`--lane openrouter --model haiku` runs the agent through
`scripts/claude-openrouter`, so the launcher's egress matrix, its PHI guard
and its credit floor all apply (credit below the floor or unknown means no
launch). The alias resolves to the launcher's pinned OpenRouter slug. Other
models are refused before launch until they get a price row. The judge still
runs native.

Claude Code does not recognize the gateway slug (measured on
`anthropic/claude-haiku-4.5`, which logs `unrecognized_model` with
`costBasis: unknown`; the launcher now pins `anthropic/claude-haiku-5.5`,
which has its own `PRICES` row), and its
`total_cost_usd` is exactly 5x list price, whatever the token mix. One task
reported 2.09 USD where its tokens cost about 0.42 at list price. So on this lane `cost_usd` is repriced
from `modelUsage` tokens at list prices (a `PRICES` table in `run.sh`), and
the Claude Code figure is kept as `reported_cost_usd`. `--max-usd` caps that
real spend. The per-call `--max-budget-usd` is in Claude Code's units, scaled
by a logged factor of 4, which stops a call before the real remainder is
spent. That bound relies on the 5x ratio. An unpriced model, a run with no
reported cost or no priced tokens, or a reported cost that is not 5x its list
price, leaves the cost unknown and stops the sweep.

Each row records `metered_before` and `metered_after`, which are
`openrouter-cost.sh --raw` balances. The credit endpoint lags, so a per-task
delta can under-report. Re-read the account balance after the sweep before
quoting its spend. The balance is the real figure. In the first live sweeps
it fell 12-16% more than the list-price repricing (2.00 against 1.75 on one
sweep), so the repriced cost carries a 1.2 markup.

**Not enabled.** `--lane deepseek` exits 3.
- DeepSeek also needs the station opt-in `HIMMEL_DEEPSEEK_INFERENCE_OK=1`,
  exported in the launching shell, and it runs as its own worker once the
  operator sets it.

## Escalation shape

The parent does not have to be the top model — an Opus parent spawns a Fable
child for the one hard call; the child answers and returns. The top-tier
parent-selection restriction and its downward-delegation rule are **directives
and stay resident in [`CLAUDE.md`](../../CLAUDE.md)** — a directive behind a
lookup is a dead directive. What belongs here is the rationale: Fable is
limited-release and conserved; when it is the parent, its role is planning,
judgment, and final synthesis while every implementation chunk goes to a lower
lane. The delegation floor in [`CLAUDE.md`](../../CLAUDE.md) still applies: work
finishable in a handful of tool calls stays with the parent, and verification
is never delegated.

The inline-implementation anti-pattern, its single per-PR exception, and the
second-round batching rule are **directives and stay resident in
[`CLAUDE.md`](../../CLAUDE.md)** — a directive behind a lookup is a dead
directive. What belongs here is the rationale: batching exists because review rounds
are where a top-tier parent quietly burns its scarce weekly quota on mechanical
edits, and because a worker lane on a shared branch can absorb several findings
per dispatch instead of one round-trip each.

The launch-time `> **Tier:** … — tier-return: <reason>` category tag that
`headed-arm-worker.sh` validates is a different thing and stays.

An escalation is measured as an **observed** re-dispatch, not a declared one: a
Sonnet subagent whose task the parent then dispatched again at a higher tier.
That is the input a replacement G10 gate should read; until one
exists, escalation rate is unmeasured, and a report must say so rather than
print zero.
