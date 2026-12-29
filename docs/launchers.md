# Launchers and lanes

A **launcher** is a thin script that starts Claude Code against a different
inference backend. Each one exports the Anthropic-compatible endpoint and key
for the child `claude` only, seeds its own config directory so it never touches
your normal `~/.claude`, and fails closed on a missing key, an egress refusal
or a low balance. Launchers live in `scripts/`; the delegation registry that
decides which lane a task goes to is `scripts/lanes/lanes.json` (inspect it with
`/lanes`).

Egress is governed by one policy file, `scripts/guardrails/egress-matrix.json`,
which `claude-openrouter` and `claude-deepseek` consult with no override.
`--force` on `claude-openrouter` overrides only the launcher's refusal of a
workspace on the egress denylist. The session still starts, but the read fence
refuses its fenced tool calls into that workspace, and a PHI-marked workspace
has no override.
The Codex lane no longer has a launcher: run Codex through the Codex CLI or T3
Code (decision 2033).

## Status at a glance

| Launcher | Backend | Status |
|---|---|---|
| `scripts/claude-openrouter` | OpenRouter, metered | Available, **not health-checked** |
| `scripts/claude-deepseek` | DeepSeek's Anthropic-compatible endpoint, metered | Available, **not health-checked** |

"Not health-checked" means the launcher is in the repo and works as described
below, but no scheduled canary currently proves it end to end. Treat a failure
as possible and check the provider before relying on it.

## Common exit codes

The launchers share a convention:

| Exit | Meaning |
|---|---|
| 2 | Missing API key, or `claude` / a required dependency not on `PATH` |
| 3 | Egress, PHI-marker or workspace-guard refusal (also: `node` missing, so the matrix cannot be consulted) |
| 4 | Config-directory seed failed |
| 5 | Remaining credit or balance below the floor, or unknown (OpenRouter, DeepSeek) |

Every launcher is `bash` 3.2-safe. Keys come from the process environment
first, then the primary checkout's `.env`; never put them in `settings.json`.

## Prompt targets

Some prompts are written for one model version. `scripts/models/prompt-targets.json`
records that version for each of them, and these launchers compare it with the
model they are about to run:

- `scripts/handover/chief-kit/headed-arm-worker.sh`: the worker preface and the
  lane preface
- `scripts/handover/arm-resume.sh`: the Launch preamble of `docs/handover/afk-mode.md`
- `scripts/cr/claude-floor-review.sh`: the floor reviewer's prompt
- `scripts/eval/retrieval-eval/answer-ab.py`: the worker preface, in its session arms

The comparison is within one model family and has three outcomes:

| Launched model | Result |
|---|---|
| Older than the version the prompt was written for | Refused |
| That version, up to the newest guide the prompt was checked against | Launches, nothing printed |
| Newer than that guide | Launches with one `prompt-target: note:` line |

A model of another family, or a prompt with no record, launches with nothing
printed. An alias such as `opus` is compared as the id in the `alias` table of
`scripts/lanes/routing-table.json`; the launch still passes the alias. A launch
whose model names no version prints a note that nothing was compared. A record
that cannot be read refuses the launch.

A refusal names both versions:

```text
prompt-target: refused: docs/handover/afk-mode.md is written for Fable 5.2 and this launch runs <model id> (<its version>). Launch claude-fable-5-2, or start the launching shell with PROMPT_TARGET_OK=1 to run it anyway.
```

| Launcher | Exit code of a refusal |
|---|---|
| `headed-arm-worker.sh` | 2 |
| `arm-resume.sh` | 25 |
| `claude-floor-review.sh` | 3, nothing spent |
| `answer-ab.py` | 2, before the first call |

**Off switch.** Set `PROMPT_TARGET_OK=1` in the shell that starts the session. The
launch then goes ahead and prints what would have been refused. The three shell
launchers refuse a value that a running session set for itself, and an interactive
session they start does not inherit it. `answer-ab.py` has no such guard: for one run,
set it on that command line.

To see a prompt's record, run `bash scripts/lib/prompt-target.sh read <file>`. It prints
one line per family: the family, the version the prompt was written for, and
the newest guide it was checked against. The record's schema and how a guide
change updates it are in `scripts/models/README.md`.

## `claude-openrouter`

Runs Claude Code on OpenRouter's native Anthropic-compatible endpoint with a
1M-context Claude tier. Three gates the other launchers do not have:

1. **Egress matrix.** It refuses until you declare an explicit `openrouter`
   provider and cell in `scripts/guardrails/egress-matrix.json`. Reaching a
   Claude model through OpenRouter is not covered by the `anthropic` cell.
2. **Credit floor.** It checks the remaining OpenRouter balance and refuses
   (exit 5) below `OPENROUTER_MIN_CREDIT_USD` (default `3`) or when the balance
   is unknown. An unknown balance is reported loudly, never silently allowed.

3. **Read fence.** Every launch seeds `scripts/guardrails/openrouter-read-fence.sh`
   as a `PreToolUse` command in `~/.claude-openrouter/settings.json`. It refuses
   reads and edits of `.salus` and PHI paths, egress-denylisted paths and a
   private Luna vault (only `<vault>/handovers` is readable). A recursive `Grep`
   or `Glob` is refused when its search root, or the cwd when no path is given,
   would reach a `.salus` workspace, a vault known by its `.obsidian` marker or a
   denylisted root. An `.obsidian` directory that git tracks directly under
   `templates/<name>` or inside a `fixtures` or `vault-fixture` directory is not a
   vault marker, in any git repository, as long as no untracked or ignored file and
   no submodule sits beside it. The check skips
   `.git` and `node_modules`, and refuses a tree it cannot scan in time: search a
   narrower path. The seed lock is held across a
   mirror reseed and the fence injection, so no launch sees a mirror without the
   fence and concurrent launches do not overwrite each other's settings edits.

Key: `OPENROUTER_API_KEY`.

### Choosing a model

`OPENROUTER_MODEL` (and the haiku, sonnet and opus tier variables) accept a
`<vendor>/<slug>` listed in `scripts/models/supported-models.json`
(`provider_slugs.openrouter`, with its `context_window`) or in the `openrouter.models`
list of `~/.himmel/config.json` (`{ "slug": "...", "context_window": N }`).
Anything else, and every `:batch` or other suffixed slug, is refused (exit 2).
The launcher tells Claude Code the model's window: the smallest
`context_window` among the chosen slugs. It sets no compaction size. The thinking extra-body is sent only when every tier is an Anthropic
model.

### Blocking models for salus

`egress.openrouter_salus_blocked` in `~/.himmel/config.json` lists the models
that never see salus content through OpenRouter. It is empty by default. An entry
is a vendor (`deepseek`, matching the part before the `/`) or a full model name
(`qwen/qwen3-max`, which also covers its variants such as `qwen/qwen3-max:nitro`);
case does not matter. While the list holds any entry, two kinds of name refuse for
salus because the model behind them is not known: OpenRouter's own routers
(`openrouter/auto`), and a floating alias (`~qwen/...`) of a vendor with a listed
model.

```sh
himmelctl config set egress.openrouter_salus_blocked --json '["deepseek", "qwen/qwen3-max"]'
```

The launcher, the qmd gate (embed, rerank and query expansion) and the Hermes
gate read the list for salus content only: other collections, and models that run
on this machine, are not affected. A list that cannot be read or that holds a
malformed entry refuses. The list only narrows: whether salus may use OpenRouter
at all is still decided by the egress matrix, which denies it today.

## `claude-deepseek`

Runs Claude Code against DeepSeek's Anthropic-compatible endpoint
(`https://api.deepseek.com/anthropic`).

| Item | Detail |
|---|---|
| Key | `DEEPSEEK_API_KEY` (shell env, else the primary `.env`) |
| Station opt-in | `HIMMEL_DEEPSEEK_INFERENCE_OK=1` in the **process environment**; `.env` supplies only the key, never the opt-in |
| Egress | Checked against the matrix; a refusal exits 3, with no override |
| Balance floor | Refuses (exit 5) below `DEEPSEEK_MIN_BALANCE_USD` (default `3`) or when the balance cannot be read. Session cost is the balance delta from the start snapshot printed at launch |
| `--seed-only` | Seed the lane config directory and exit 0 before the balance probe and launch |
| `--reseed` | Rebuild the seeded config directory |

## Not a lane: `himmel-run`

`scripts/himmel-run` is a token-discipline runner for the `himmel-jira` and
`himmel-gh` plugin CLIs. It is not an inference backend and has no launcher
behaviour.

## See also

- [setup/codex.md](setup/codex.md): running himmel under `codex-cli` itself.
- [hermes-runbook.md](hermes-runbook.md): the hermes CR-critic lane and the alpha `himmel_agent` main tier.
- [orchestration-patterns.md](orchestration-patterns.md): which work goes to which lane.
- [configuration.md](configuration.md): every knob and off-switch.
