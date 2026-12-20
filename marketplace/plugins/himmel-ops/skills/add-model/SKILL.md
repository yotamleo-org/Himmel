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

Then check the surface that will serve it actually lists it (`/lanes`, the lane's model
picker or CLI). Never guess an id or a price. An unpublished price is `"priced": false`.
Ask the operator which tier, lane and default it takes unless the ticket already says.

Find every mention of the model it joins or replaces before editing:
`git grep -n '<neighbour-id>'`, then the display name as prose writes it. Tests and fixtures pin ids.

## 1. Model list — `scripts/models/`

- `supported-models.json`: a `models[]` row (`id`, `family`, `line`, `version`, `status`;
  optional `lanes`, `provider_slugs`, `priced`, `rank`). Bump `updated`. One `current`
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
  preference. A model that takes no seat has `model_class: "none"`. Judge seats
  (`judge_effort_classes`, `judge_evidence`) need a decision; never copy them over.
- `routing-table.json`: `alias` re-points the Claude family names. Change rows only on a decision.
- Then regenerate the table between the `class-table` markers in
  `docs/internals/lane-calibration.md`: `node scripts/lanes/resolve.mjs --class-table`.

## 4. Launchers and pins

These hard-code ids. Change each one the new model serves:

- `scripts/claude-openrouter` (defaults and allow-list) and the `OR_MODEL` map in
  `scripts/handover/chief-kit/headed-arm-worker.sh`;
- the Claude worker defaults in `headed-arm-worker.sh`, `scripts/handover/headed-arm.sh`
  and `scripts/handover/chief-kit/judge-desk.sh`;
- per-model effort rules in `scripts/api-lane/openai-api.mjs`, and the probe model in
  `scripts/api-lane/claude-api.sh`.

`scripts/cr/critics.json` pins the review critics. Leave it unless the ticket names it:
published review metrics were measured on those pins.

## 5. Prompting guidance and docs

- Gemini: `scripts/t3/agy-skills/skills/gemini-prompting/` (`SKILL.md`, `references/`).
  GPT and Claude: the model's section in `docs/internals/lane-calibration.md`.
- `scripts/models/wording-sites.json`: re-check every site of the affected family against
  the new guide, and add a row per new behaviour claim.
- `scripts/models/prompt-targets.json`: `checked` (and `tuned_for` if text changed). See
  `scripts/models/README.md`.
- `docs/internals/t3-antigravity-profiles.md` and `docs/internals/lane-parity.md`: only where they name
  the model or lane.

## 6. Retiring a superseded model

- Still selectable: `status: "selectable"`; add `lanes` if only some surfaces keep it.
- Gone everywhere: delete the `supported-models.json` row and its `lanes.json` rows, after
  `family_defaults`, `alias`, launchers and `critics.json` no longer name it. A line left
  with no model goes too.
- A station's `~/.himmel/state/lane-policy.json` that names a removed model makes every
  route on that station fail. Only the operator edits that file: ask first.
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
bash scripts/hooks/test-guard-t3-route.sh
bash scripts/t3/test-t3-guard-conformance.sh
bash scripts/handover/chief-kit/test-judge-ladder.sh
bash scripts/docs/test-docs-dropped-terms.sh
bash scripts/docs/check-doc-terms.sh
```

Then run `bash scripts/cr/impacted-suites.sh` and run every suite it prints.

A change under `marketplace/plugins/<name>/` bumps that plugin's `plugin.json` version.
After the merge, run `scripts/t3/antigravity-profiles.sh --apply` from the primary checkout
when an Antigravity skill changed.
