# Prompting by model family (Playbook C)

One page holds the per-family prompting contract. Per-model detail and benchmark
evidence stay in `docs/internals/lane-calibration.md`. The first-pass critic
implements the contract: `family_for_model()` in `scripts/cr/critic-first-pass.sh`
maps a model id to `claude`, `gpt`, `gemini`, `grok` or `open`, and each family
gets its own prompt scaffold. `composer*` is Cursor's own model, not Grok, so it
stays on the `open` scaffold.

## Writing a brief

Before you write a brief for a thread, helper or critic, read the guide of the
model that will read it.

| Family | Guide | Per model |
|---|---|---|
| GPT and Codex | [`gpt-prompting`](../../scripts/codex/profile-skills/skills/gpt-prompting/SKILL.md) | [GPT models](../../scripts/codex/profile-skills/skills/gpt-prompting/references/gpt-models.md) |
| Gemini | [`gemini-prompting`](../../scripts/t3/agy-skills/skills/gemini-prompting/SKILL.md) | [Gemini 4 and Helium](../../scripts/t3/agy-skills/skills/gemini-prompting/references/gemini-4.md) |
| Claude | [Claude models](#claude-models) below | same section |
| Grok | notes in [`lane-calibration.md`](lane-calibration.md) | same page |
| Open (`gpt-oss`, `composer*`, others) | the Open row of the contract below | none |

Antigravity profiles and the Codex `design` and `creative` profiles carry their
family's skill. A plain `codex` thread reads the file, as `AGENTS.md` asks.

### Claude models

Anthropic's pages, read on 2026-12-27. For every model
([best practices](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/claude-prompting-best-practices)):
be explicit about what you want and say why; "change this" and "suggest changes" are
different requests. Never ask the model to write out its own thinking in the reply: the
request can be refused. A short reason for a finding or a verdict is fine to ask for.

| Model | Put in the brief | Source |
|---|---|---|
| Opus 5.6 | The whole problem and a way to check its own work. Do not tell it to drop grammar for brevity. For visual work, ask it to make the visuals look better. It reads another agent's warning as a rule more readily: say what is a thing to check and what is a rule. | [Opus 5.6](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-opus-5-6) |
| Sonnet 5.6 | Finish the whole task, the smallest change that does it, and ask only before a risky step. Name what the report holds: every change, what failed, what was assumed and what was not read or tested. | [Sonnet 5.6](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-sonnet-5-6) |
| Haiku 5.5 | Keep working until done and checked, then stop: no extras. Run a real check of a code change, not a syntax check, or say which one did not run. | [Haiku 5.5](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-haiku-5-5) |
| Fable 5.2 | Whose code it is and how far the change may go: an owner consolidates and changes more. At `low` or `medium`, say not to stop while work is owed. Name the exact actions that need approval, not a broad class. | [Fable 5.2](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-fable-5-2) |

## The contract

| Family | Matches | Scaffold rule |
|---|---|---|
| Claude | `*claude*`, `*anthropic*` | Wrap the parts in XML tags. Keep the prefix (rules, format) byte-stable and put the variable diff last, so the prompt cache holds. End with one `IMPORTANT:` line on the exact output format. |
| GPT | `gpt-6*`, `gpt-5*`, `gpt-4*`, `o1`, `o3`, `codex` (not `gpt-oss`) | Put standing rules in the developer message and the task in the user message. Say the instructions are exhaustive and consistent, and never add a default that contradicts a later rule. Ask for only the format content. |
| Gemini | `*gemini*` | Use one delimiter kind. Put context first and the question last. State outright that zero findings is a valid answer, so it does not pad with style nits. Ask it to say when evidence is missing rather than guess. Do not ask for step-by-step reasoning. Gemini 4 caches implicitly (free) on prompts of 4,096 tokens or more, so keep the fixed part at the top and identical each call. |
| Grok / Grok Build | `*grok*` | Use short numbered imperatives. Make the last steps a citation check: re-check every `file:line` cite against the diff, or a supplied-context line the change breaks, and drop a finding whose cite cannot be confirmed. |
| Open | everything else, including `gpt-oss` and `composer*` | Rigid `FORMAT` framing, reproduce the headings exactly, output nothing else. |

Rules that hold for every family: cite `file:line` from a diff hunk, or from a `[context]` line the change
breaks; the validator drops a finding whose cite is neither; a charter file replaces
the intro of every family.

The contract table is the advice for brief writers. The critic differs in three places: GPT gets one user
prompt, not a developer message, Claude's `IMPORTANT:` line stands before the diff, and Gemini is also
asked for minor findings, as Suggestions.

## Option matrix by `(providerInstanceId, model.id)`

A T3 launch sets effort options per provider instance and model. The option
names differ, and a wrong name is refused or ignored, so read this table before a
launch.

| `providerInstanceId` / driver | `model.id` | Option | Notes |
|---|---|---|---|
| `cursor` (display name `Grok Build`) | `grok-4.7` | `reasoning_effort` | The T3 driver id stays `cursor`. |
| `cursor` | `grok-4.6` | `effort` | |
| `cursor` | Claude models offered by Cursor | `effort` | Not `reasoning_effort`. |
| `cursor` | `composer-2.5` | `fastMode: false` | Set it explicitly. |
| `cursor` | `default` (Auto) | none | Refuse it: Auto picks its own model and cannot be routed. |
| `grok` (native) | Grok models | `reasoningEffort` | |
| `codex` (native) | GPT models | `reasoningEffort` | |
| `antigravity` | Gemini 4 models | `thought_level` | Carbon and Neon reject `minimal`. |

## Where each rule is tested

`scripts/cr/test-critic-first-pass.sh` checks the family mapping and each scaffold
through `--print-prompt`. `scripts/evidence/drivers/himmel/11092.sh` proves the
Gemini and Grok scaffolds exist and the other families are unchanged.
