---
name: add-model
description: Add, re-pin or retire a model in himmel's registries, price table, lanes and docs. Use when onboarding a new model.
---

# add-model — onboard or retire a model

Run in a himmel worktree, under a ticket. One PR per onboarding.

## 0. Verify before editing

From the vendor's own pages, record each with its URL and the date read:

- exact model id, and the id each serving surface takes (API, Antigravity, Codex, OpenRouter);
- list price per million tokens: input, output, cache read, cache write 5m and 1h, any
  prompt-size tier, any dated price change;
- the effort or thinking levels it accepts, its default, and the levels it rejects;
- context window, maximum output, knowledge cutoff, prompting guide.

Read the vendor's migration guide for the new version in full, beside the pricing and
capabilities pages, and list every breaking change it names in the ticket.

Then check the surface that will serve it actually lists it (`/lanes`, the lane's model
picker or CLI). Never guess an id or a price. An unpublished price is `"priced": false`.
Ask the operator which tier, lane and default it takes unless the ticket already says.

### Migration guide and breaking API audit

Check every site that builds a request body against the guide before any lane routes to
the new model:

- `scripts/claude-openrouter`: the default `CLAUDE_CODE_EXTRA_BODY` and its checks on a
  caller-set body;
- `scripts/verify/openrouter-host-proxy.mjs`: the slim request shape;
- `scripts/verify/llm-health.mjs` and `scripts/verify/llm-health-budget.mjs`: thinking
  settings and output caps.

Anthropic's 5.6 migration guides for Opus and Sonnet broke these; check each again for the
next model:

- Thinking: only `{"type": "adaptive"}` is accepted. `enabled` with `budget_tokens`,
  `disabled` and `between_tools` return HTTP 400. A route that forces thinking off on a
  small output cap needs a redesign, not a swapped type.
- `temperature`, `top_p` and `top_k`, a forced `tool_choice` (`any` or a named tool) and an
  assistant prefill each return HTTP 400.
- `max_tokens`: thinking counts toward it, so a tight cap can return an empty answer. A
  batch item above 128,000 fails. Compaction needs at least 16,000 (64,000 at `xhigh` or `max`).
- The default effort dropped from `high` to `medium`; a request that omits effort runs a
  level lower. Set effort explicitly where the old default mattered.
- Timeouts: output arrives in larger pieces, up to 30 seconds apart, and thinking
  summaries arrive only after reasoning ends. Raise idle timeouts in any client that waits
  for text.
- Account affinity: thinking blocks work only in the account that produced them. Replay a
  conversation through its original account and keep its history append-only; an edited
  earlier turn fails the prefix check with HTTP 400.
- Replies: read content blocks by `type`. A reply can open with `thinking` blocks or carry
  no `text` block.
- Account preconditions, such as the 30-day data retention the Opus guide requires, are
  operator checks, not code.

Record each site as fixed, refused (exits before a paid request, naming the field),
latent (pinned to an older model; name it in the ticket) or not applicable. Fix every
live break in the same PR, or before the PR that makes the model a default.

Find every mention of the model it joins or replaces before editing:
`git grep -n '<neighbour-id>'`, then the display name as prose writes it. Tests and fixtures pin ids.

## 1. Model list — `scripts/models/`

- `supported-models.json`: a `models[]` row (`id`, `family`, `line`, `version`, `status`;
  optional `lanes`, `provider_slugs`, `context_window`, `priced`, `rank`). Bump `updated`.
  A model the OpenRouter lane serves needs `provider_slugs.openrouter` and
  `context_window`, or `scripts/claude-openrouter` refuses its slug. One `current`
  model per line, and no `selectable` one may carry a higher version than it.
- A new line needs `lines{}` `<prefix>:<name>` with a `rank` (0-100; the `bands` give its
  class). `null` with a `why` means unranked. Without a line row it cannot be routed.
- `family_defaults.<family>` moves only when the ticket makes it the default. The target
  must be `current` and not lane-restricted.
- `frontier.json`: benchmark points, only with a source and a retrieved date, and
  `vendor_sourced` set honestly.

## 2. Prices

- `scripts/lanes/lib/model-prices.tsv`: the one price table. First prefix match wins, so a
  longer id goes above a shorter one it starts with. Read its header: add the source and
  date there, and fill columns 8-12 only for a model an API lane dispatches.
- `scripts/lanes/lib/cache-read-weights.tsv`: a row when cache read is not 0.1x input.

## 3. Lanes and routing — `scripts/lanes/`

- `lanes.json`: a `models[]` row on each serving lane: `id`, `model_class`, `class_efforts`,
  `chains`, `efforts`, `evidence` (and `quota` where the lane's rows carry one). Order is
  preference between lines; within one line the router takes the `current` model first. A model that takes no seat has `model_class: "none"`. Judge seats
  (`judge_effort_classes`, `judge_evidence`) need a decision; never copy them over.
- `routing-table.json`: change rows only on a decision. It holds no model names: `opus`, `sonnet`,
  `haiku` and `fable` follow `family_defaults`.
- Then regenerate the table between the `class-table` markers in
  `docs/internals/lane-calibration.md`: `node scripts/lanes/resolve.mjs --class-table`.

## 4. Launchers and pins

Scripts ask the list for the current model of a family:
`node scripts/lib/supported-models.cjs resolve --model opus`, with `--provider openrouter` for
the OpenRouter name. A script that must keep a fixed id stands in
`scripts/models/fixed-model-names.tsv` with the reason; `scripts/models/test-fixed-model-names.sh`
fails on any other. Look through that list: it holds the per-model effort rules in
`scripts/api-lane/openai-api.mjs`, for example.

In `scripts/handover/critics.json` the two Claude rows name `opus` and follow the list on main.
The other rows are pinned. Leave those unless the ticket names them: published review metrics
were measured on them.

When a launcher's default body changes, update the test row that prints it (for example
the `--print-env` rows in `scripts/test-claude-openrouter.sh`) in the same PR.

A station also holds copies of the model name that no commit changes. On a model change:

- the generated timed jobs (`~/.claude/*-cadence/*.sh`) carry the model name: renew them,
  because a job keeps running the old model until it is regenerated or edited;
- look at the live model policy (`~/.himmel/state/lane-policy.json`), its
  `judge_fallback.order` first. Only the operator edits it: ask.

## 5. Prompting guidance, instruction files and skills

- Gemini: `scripts/t3/agy-skills/skills/gemini-prompting/` (`SKILL.md`, `references/`).
  GPT: `scripts/codex/profile-skills/skills/gpt-prompting/` (`SKILL.md`, `references/`). Claude and GPT: the
  model's section in `docs/internals/lane-calibration.md`.
- `docs/internals/prompting-by-family.md`: the per-model note that brief writers read.
- `scripts/models/wording-sites.json`: re-check every site of the affected family against
  the new guide, and add a row per new behaviour claim.
- `scripts/models/prompt-targets.json`: `checked` (and `tuned_for` if text changed). See
  `scripts/models/README.md`.
- `docs/internals/t3-antigravity-profiles.md` and `docs/internals/lane-parity.md`: only where they name
  the model or lane.

A new prompting guide changes how the files every session loads should read. Audit them
against it, fix what the guide shows going wrong, and leave the rest.

### Claude instruction files

For a Claude model: the root `CLAUDE.md`, every subtree `CLAUDE.md`
(`git ls-files '*CLAUDE.md'`), `docs/internals/claude-md-detail.md` and
`templates/luna-second-brain/_CLAUDE.md`.

### Shared and non-Claude instruction files

The root and subtree `AGENTS.md` and `GEMINI.md` files, with the `gpt-prompting` and
`gemini-prompting` skills. Audit them for the family whose guide changed; a Claude-only
lesson does not belong in a file another family reads.

### Skills, agents and commands

`marketplace/plugins/*/skills/*/SKILL.md`, `.agents/skills/*/SKILL.md`,
`.claude/agents/*.md` and `.claude/commands/*.md`, vendored ones included. Look for:

- trigger language that fires a skill more often than it should;
- capitals or `<HARD-GATE>`-style emphasis, which newer models over-apply;
- hard-coded model names that contradict `scripts/lanes/route.mjs`;
- requests to "explain your reasoning" or show thinking, which trip the
  `reasoning_extraction` safeguard: ask for findings and the evidence behind them instead;
- style rules that tell the model to drop grammar or articles;
- API flags or parameters the migration guide deprecates;
- byte budgets in `limits/soft.tsv` (for example `docs/handover/worker-preface.md`): a
  rewrite must stay within them.

## 6. Retiring a superseded model

- Still selectable: `status: "selectable"`; add `lanes` if only some surfaces keep it.
- Gone everywhere: delete the `supported-models.json` row and its `lanes.json` rows, after
  `family_defaults`, `fixed-model-names.tsv` files and `critics.json` no longer name it. A line left
  with no model goes too.
- A station's `~/.himmel/state/lane-policy.json` that names a removed model makes every
  route on that station fail. Only the operator edits that file: ask first.
- A new default that should judge needs its place in that file's `judge_fallback.order`.
  Name the change in the PR body so the operator updates each station.
- Keep its `model-prices.tsv` row: old transcripts are still priced by it. Note the
  retirement date and what the vendor routes it to in the header.
- A new `current` id makes the older one stale in docs: `scripts/docs/test-docs-dropped-terms.sh`
  lists each line. Update them; its `ALLOW` list is for lines that must keep the old id.

## 7. Verify

Run every one; the change is not done until all pass. Fixtures that pinned the old
default are updated to the new one, never loosened.

```bash
bash scripts/models/test-supported-models.sh
bash scripts/models/test-ladder.sh
bash scripts/models/test-wording-sites.sh
bash scripts/models/test-prompt-targets.sh
bash scripts/lib/test-supported-models.sh
bash scripts/lib/test-current-models.sh
node --test scripts/lanes/tests/model-map.test.mjs scripts/lanes/tests/model-price.test.mjs scripts/lanes/tests/resolve.test.mjs scripts/lanes/tests/route.test.mjs
node scripts/lanes/route.mjs table --lint
node scripts/lanes/route.mjs table --check-resilience
bash scripts/t3/test-t3-guard-conformance.sh
bash scripts/handover/chief-kit/test-judge-ladder.sh
bash scripts/docs/test-docs-dropped-terms.sh
bash scripts/docs/check-doc-terms.sh
```

Then run `bash scripts/cr/impacted-suites.sh` and run every suite it prints.

Keep `wording-sites.json`, `prompt-targets.json`, the `ALLOW` list in
`test-docs-dropped-terms.sh` and the plugin version in step: a change under
`marketplace/plugins/<name>/` bumps that plugin's `plugin.json` version.
After the merge, run `scripts/t3/antigravity-profiles.sh --apply` from the primary checkout
when an Antigravity skill changed.
