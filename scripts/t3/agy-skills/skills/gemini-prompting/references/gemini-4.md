# Gemini 4 prompt design

Give the agent an outcome it can verify. Identify the authoritative files or
records, what it may change, and what counts as completion. For example, an
invoice extraction task can specify the source documents, the output fields,
how to represent a missing amount, and a check that each total matches its
line items. Validate structured output in the application that consumes it.

## Choose effort for the task

Start with the effort assigned by the caller. When tuning a difficult task,
compare the results against the same acceptance check. Carbon supports low,
medium and high, with medium as the API default. Neon and Helium also support
xhigh and default to high. For Helium, try a bounded extraction or planned edit before assigning
a larger job. Tool access and role eligibility come from the host.

[Google’s Carbon guide](https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/guides/gemini-4-carbon) · [Google’s Neon guide](https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/guides/gemini-4-neon) · [Google’s Helium model page](https://aistudio.google.com/docs/models/gemini-helium)

## Reuse a long prompt

When many requests use the same material, keep stable instructions, schemas
and shared reference text first. Put the changing record, question or timestamp
after that prefix. For instance, send the same extraction schema and product
catalogue before each new invoice. Keep file and tool-definition ordering
consistent between requests.

On Google’s hosted Carbon, Neon and Helium models, shared prefixes of at least
4,096 tokens qualify for implicit caching. Each model has its own cache:
warming a prefix on Carbon does not warm it on Helium. A request can still
hit an existing prefix on the destination model. Compare cached input tokens
in the usage metadata on repeated calls to the same model. Keep short tasks
short. A CLI or T3 session may expose different telemetry.

[Google Cloud cache overview](https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/context-cache/context-cache-overview) · [Worked multi-model example](https://medium.com/google-cloud/a-practical-guide-to-prompt-caching-in-gemini-4-6c9137118052)

## Prompting styles by model

Match prompt granularity to the Gemini tier instead of reusing one template across all three:

- **Gemini 4 Carbon (`gemini-4-carbon`) — architectural goals and invariants.** Carbon spends
  deep thinking budget exploring hypotheses and checking edge cases before answering. Avoid
  step-by-step procedural hand-holding; state the systemic goal, hard invariants, security
  boundaries, and verifiable acceptance checks. Best for async, high-complexity audits,
  long-horizon refactors, and escalation when Neon at `high` or `xhigh` gets stuck. Do not set a
  word or page count: [Google says](https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/guides/gemini-4-carbon)
  Carbon does not follow length targets. Name the content instead.
  > *Worked brief:* "Audit `scripts/hooks/guard-t3-route.sh` for bypasses against our lane policy in `scripts/lanes/route.mjs` and `scripts/lanes/lanes.json`. Invariant: no child launch may downgrade class or bypass effort floors. Return concrete exploit inputs, line citations, and minimal patches with a failing test for each."
- **Gemini 4 Neon (`gemini-4-neon`) — modular decomposition and orchestration.** Neon balances
  reasoning depth and throughput, making it ideal for multi-file coding, heavy multimodal/data
  synthesis, and orchestrator-worker slicing. Break large jobs into logical modules with explicit
  interfaces and acceptance criteria. Keep `high` by default; step down to `low` or `medium` on
  rigid extraction pipelines to avoid overthinking; use `xhigh` for deep multi-file engineering.
  > *Worked brief:* "Break the profile wiring in `scripts/t3/antigravity-profiles.json` and `antigravity-profiles.sh` into (1) schema validation, (2) completeness check, and (3) regression fixtures. Keep worker/chief error wording unchanged and verify with `test-antigravity-profiles.sh`."
- **Gemini Helium (`gemini-helium`) — fast coding and subagent work.** Helium succeeds Gemini 4
  Hydrogen as the fast tier, the Gemini peer of Claude Haiku and GPT Luna: routine edits, parallel
  subagents and targeted extractions. Give exact file paths, the concrete symptom or target
  symbol, the expected change, the command that proves it and a strict output shape. Ask it to
  change only the lines the task needs and to batch independent tool calls.
  > *Worked brief:* "In `scripts/t3/antigravity-profiles.sh`, in the `--check` jq filter that builds `$wanted`, <the one change and the symptom it fixes>. Change no other line. Run `bash scripts/t3/test-antigravity-profiles.sh` and quote the pass/fail line."

### Helium thinking levels

| `thought_level` | Use it for |
|---|---|
| `low` | classification, extraction, a short review pass, a one-line edit |
| `medium` | a specified edit list or a bounded implementation; Google reports over 40% fewer output tokens than Hydrogen at medium |
| `high` (T3 default) | multi-file coding, debugging with a reproduction |
| `xhigh` | hard multi-step work and parallel subagents; the published SWE-sweep score is at this level |

A higher level can spend more tokens; step down while the acceptance check still passes. The API
also accepts `minimal` on Helium for latency-sensitive routing; T3 offers `low` to `xhigh` only.
Google publishes 18.9% on SWE-sweep in the Antigravity CLI harness (at xhigh) and 1,755 on Arena
Code WebDev ([announcement](https://blog.google/innovation-and-ai/models-and-research/gemini-models/introducing-gemini-helium/)).
These are vendor figures, so keep open-ended autonomous `build` work on Neon or Carbon.

## Multimodal files, sampling and context limits

- **Native document and media inputs:** Gemini reads PDF, audio, video, and Office/OpenDocument
  files (`.docx`, `.pptx`, `.xlsx`, `.odt`, `.odp`, `.ods`) directly when passed via `read_file`
  or host multimodal inputs; avoid lossy text pre-conversion unless downstream tools require plain
  text.
- **Sampling parameters:** Do not set `temperature`, `top_p`, or `top_k`; omit them so the model's
  reasoning defaults stay intact. Do not pass `minimal` thinking level to Carbon or Neon (rejected).
- **Output budget:** thinking and the answer share one output budget. Never set a small output
  cap; to cut cost, lower `thought_level` (`thinking_level` in the Python SDK, `thinkingLevel` in
  REST JSON). Google says to raise any cap under 32K to at least 32,768.
- **Tool calls:** declare tools natively. Structured outputs constrain only the JSON of a normal
  response; they do not make it a tool call. A system prompt
  that asks for raw-text JSON tool calls can return `MALFORMED_FUNCTION_CALL`.
- **Context windows:** Hosted Gemini 4 and Helium models support a 1M unified context window (input +
  thinking + output), whereas Neon in Antigravity runs with up to a 512K window. Give today's date
  for time-sensitive tasks (knowledge cutoff March 2026 per the
  [Neon](https://deepmind.google/models/model-cards/gemini-4-neon/) and
  [Helium](https://deepmind.google/models/model-cards/gemini-helium/) model cards).

## Examples for further reading

PrompTessor publishes separate worked prompts for [Carbon](https://promptessor.com/blog/gemini-4-carbon-prompting-guide) and [Neon](https://promptessor.com/blog/gemini-4-neon-prompting-guide).
