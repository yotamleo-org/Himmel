# Provider resilience playbook

How the fleet keeps working when one model provider (vendor family) is rate-limited,
out of quota or gone. The router is `scripts/lanes/route.mjs`;
the lane inventory is `scripts/lanes/lanes.json`; the chains are in
`scripts/lanes/routing-table.json`.

## How failover works

- Four vendor families serve the chains: Anthropic (native Claude), Google
  (`antigravity-t3`), OpenAI (`codex-t3`) and xAI (`grok-t3`, plus `cursor-t3`, which is
  Grok Build billed through Cursor and is the same family, never a fifth).
- Each chain lists its lanes in order. `impl`, `think`, `chief` and `helper` take
  `native` (or `parent`) first, then `antigravity-t3`, `codex-t3`, `grok-t3`. A
  non-native lane is a fallback: it takes work only when the native bank is spent or the
  native provider is cooling.
- The `chief` chain resolves to `claude-opus-5-6`, then `gemini-4-carbon`, then
  `gpt-6.2-sol`, then `grok-4.7`.
- Within the eligible lanes, a lane with an open bank comes before a spent one.
- `copilot-cli` is never a fallback. It is dormant and takes only the `harness-smoke` kind, by name.

### Cooldown file

`~/.himmel/state/provider-health.json` (override: `HIMMEL_PROVIDER_HEALTH`):

```json
{ "providers": { "anthropic": { "cooldown_until": "2026-12-08T12:30:00Z", "reason": "rate-limit" } } }
```

- Provider keys are the lane `provider` values: `anthropic`, `openai-codex`,
  `google-antigravity`, `grok-harness`.
- While `cooldown_until` is in the future, every lane of that provider reads as down with
  a spent bank, and the chains move to the next family.
- A cooldown of `anthropic` because one Claude account reached its limit also gets
  `"account": "<hash>"`, the output of
  `bash -c '. scripts/lib/usage-cache-identity.sh && current_account_hash'`. It ends when
  Claude is signed in to another account. Leave the field out when the provider itself fails.
- A past or unparseable `cooldown_until` is ignored. A missing, unreadable or malformed
  file reads as every provider healthy (fail-safe: a broken file never blocks routing).

### Resilience gate

```bash
node scripts/lanes/route.mjs table --check-resilience
```

Exits 0 when removing any single provider leaves at least two vendor families on each
capability class of the `impl` chain (`leaf`, `standard`, `deep`, `top`), each class of
the `chief` chain, and each CR slot (`cr-critic`, `cr-judge`). Exits 1 and names the slot
and the provider otherwise. The slots are declared in the `resilience` block of
`routing-table.json`. Run it after any change to a chain, a lane or a model's class.

## Playbook A: a provider fails during a parallel wave

### A1. Temporary cooldown failover

1. Write the cooldown: add the provider to `provider-health.json` with a
   `cooldown_until` no more than a few hours ahead. Do not edit `lanes.json`.
2. Classify the corpus of the work first (never label private work `himmel-code`), then ask
   the router again with that class
   (`node scripts/lanes/route.mjs ask --kind <kind> --class <class>`). Without `--class`
   the egress matrix denies every non-native lane. New launches
   land on the next family. Work already running on the failed provider is not moved.
3. When the TTL passes, routing returns to the provider with no further step. To lift
   it early, delete the provider's entry.

### A2. Chief T3 replacement during a parallel wave

1. Write the cooldown for the provider the chief runs on.
2. Classify the corpus, then ask `--kind chief --class <class>`. The answer names the
   replacement lane and model (for Anthropic down: `antigravity-t3` with `gemini-4-carbon`).
3. Hand the parallel wave over with `/handover`, then start the replacement chief thread on the
   dedicated `antigravity_chief` instance (`antigravity-t3-chief`) with the returned
   model; a chief on the general Antigravity instance fails verification with
   `chief-instance`. Keep the ticket, branch, worktree and review owed in the record.
4. Keep the old chief open until the dedicated instance accepts the handover, then close
   it. One chief per parallel wave.

### A3. Permanent de-listing after 30 minutes

A provider still failing 30 minutes after its cooldown was written is out, not slow.

1. Remove its lanes from the `lanes` array of `lanes.json` and from every chain in
   `routing-table.json`, in one commit.
2. Run `node scripts/lanes/route.mjs table --check-resilience` and
   `node scripts/lanes/route.mjs table --lint`. If either fails, the gap is the next
   family to add before the de-listing can land.
3. Regenerate the class table in `docs/internals/lane-calibration.md`
   (`node scripts/lanes/resolve.mjs --class-table`).
4. Ship by the usual PR. Re-adding the provider later is the same change reversed.

## Playbook B: model and price update checklist

Run these seven steps when a vendor ships, renames or reprices a model.

1. Add or change the model in the lane's `models` array in `lanes.json`, with its
   `model_class`, `class_efforts`, `chains`, `efforts` and an `evidence` pointer. A model
   not yet measured gets `model_class: "none"` and a `measured_by` ticket.
2. Add its price rows to `scripts/lanes/lib/model-prices.tsv` with the source URL in the
   header comment, and run `node --test scripts/lanes/tests/model-price.test.mjs`.
   Also add the model, and any family default, to `scripts/models/supported-models.json`
   (`"priced": false` when it has no price row), then run
   `bash scripts/models/test-supported-models.sh`; a lane model missing from that catalog
   fails the suite and a Claudex launch fails its supported-model check.
3. Keep a model order that puts the preferred model first for a chain, or set
   `prefer_chains` on the model (as `gemini-4-carbon` does for `chief`).
4. Check the chain: the model's lane must be in the `lanes` list of every chain the model
   names, with `native-spent` as its fallback.
5. Run `node scripts/lanes/route.mjs table --lint` and `... table --check-resilience`.
6. Regenerate the class table in `docs/internals/lane-calibration.md` with
   `node scripts/lanes/resolve.mjs --class-table`.
7. Run `node --test scripts/lanes/tests/`, then ship by PR with the ticket id.

## Grok models

`grok-4.7` fills `deep` (and `standard`) on `grok-t3` for `impl`, `think`, `chief` and
`helper`. `grok-4.7-build-fast` fills `leaf` on `grok-t3` and `cursor-t3`. Prices are in
`model-prices.tsv`. `grok-t3` has no bank reading, so a live route returns it only once a
reading exists; a missing reading is `unknown`, never `open`. Its egress provider is
`grok-harness` in `scripts/guardrails/egress-matrix.json`.

## copilot-cli

`copilot-cli` carries one model, `auto`, allowed only for kind `harness-smoke`. Every
other kind finds no model there, and the lane stays dormant until `COPILOT_CLI_LANE_OK`
is set.
