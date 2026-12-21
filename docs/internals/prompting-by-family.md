# Prompting by model family (Playbook C)

One page holds the per-family prompting contract. Per-model detail and benchmark
evidence stay in `docs/internals/lane-calibration.md`. The first-pass critic
implements the contract: `family_for_model()` in `scripts/cr/critic-first-pass.sh`
maps a model id to `claude`, `gpt`, `gemini`, `grok` or `open`, and each family
gets its own prompt scaffold. `composer*` is Cursor's own model, not Grok, so it
stays on the `open` scaffold.

## The contract

| Family | Matches | Scaffold rule |
|---|---|---|
| Claude | `*claude*`, `*anthropic*` | Wrap the parts in XML tags. Keep the prefix (rules, format) byte-stable and put the variable diff last, so the prompt cache holds. End with one `IMPORTANT:` line on the exact output format. |
| GPT | `gpt-6*`, `gpt-5*`, `gpt-4*`, `o1`, `o3`, `codex` (not `gpt-oss`) | Put the task in the developer message. Say the instructions are exhaustive and consistent, and never add a default that contradicts a later rule. Ask for only the format content. |
| Gemini | `*gemini*` | Use one delimiter kind. Put context first and the question last. State outright that zero findings is a valid answer, so it does not pad with style nits. Ask it to say when evidence is missing rather than guess. Do not ask for step-by-step reasoning. Gemini 4 caches implicitly (free) on prompts of 4,096 tokens or more, so keep the fixed part at the top and identical each call. |
| Grok / Grok Build | `*grok*` | Use short numbered imperatives. Make the last steps a citation check: re-check every `file:line` cite against the diff, or a supplied-context line the change breaks, and drop a finding whose cite cannot be confirmed. |
| Open | everything else, including `gpt-oss` and `composer*` | Rigid `FORMAT` framing, reproduce the headings exactly, output nothing else. |

Rules that hold for every family: cite `file:line` from a diff hunk, or from a `[context]` line the change
breaks; the validator drops a finding whose cite is neither; a charter file replaces
the intro of every family.

## Option matrix by `(providerInstanceId, model.id)`

A T3 launch sets effort options per provider instance and model. The option
names differ, and a wrong name is refused or ignored, so read this table before a
launch.

| `providerInstanceId` / driver | `model.id` | Option | Notes |
|---|---|---|---|
| `cursor` (Grok Build, display name `Grok Build`, `grok-build`) | `grok-build` | `reasoning_effort` | The T3 driver id stays `cursor`. |
| `cursor` | Claude models offered by Cursor | unverified | Not confirmed in the repo; read the model's options in T3 before a launch. |
| `cursor` | `composer-2.5` | `fastMode: false` | Set it explicitly. |
| `cursor` | `default` (Auto) | none | Refuse it: Auto picks its own model and cannot be routed. |
| `grok` (native) | Grok models | `reasoningEffort` | |
| `codex` (native) | GPT models | `reasoningEffort` | |
| `antigravity` | Gemini 4 models | `thought_level` | Carbon and Neon reject `minimal`. |

## Where each rule is tested

`scripts/cr/test-critic-first-pass.sh` checks the family mapping and each scaffold
through `--print-prompt`. `scripts/evidence/drivers/himmel/11092.sh` proves the
Gemini and Grok scaffolds exist and the other families are unchanged.
