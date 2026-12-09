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
`claude-codex` guards the workspace instead: a PHI-marked workspace has no
override, and `--force` (here and on `claude-openrouter`) overrides only the
workspace egress denylist.

## Status at a glance

| Launcher | Backend | Status |
|---|---|---|
| `scripts/claude-codex` | Codex subscription through a local CLIProxyAPI proxy | Supported; runs the live `claudex` lane |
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
| 3 | Egress, PHI-marker or workspace-guard refusal (also: `node` missing, so the matrix cannot be consulted; for `claude-codex`, a refused flag or setting such as `--bare`, a backend `env` override, or a proxy URL that is not loopback) |
| 4 | Config-directory seed failed (`claude-codex` also: `~/.claude/settings.json` is missing) |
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

## `claude-codex`

Runs Claude Code on the Codex subscription through a local CLIProxyAPI proxy
(default `http://127.0.0.1:8317`, override with `CODEX_PROXY_BASE_URL`).
Per-host bring-up: [setup/cli-proxy-lane.md](setup/cli-proxy-lane.md); full
reference: the `claude-codex` section of [tooling-catalog.md](tooling-catalog.md).

`claude-codex` is the launcher behind `claudex`, a live implementation lane in
`scripts/lanes/lanes.json`: no opt-in variable is needed to dispatch it. A
worker reaches it with `headed-arm-worker.sh --lane claudex`; a one-off
dispatch with `dispatch-lane.sh --lane claudex`, which accepts the lane once 5
consecutive verified passes exist in the flow-runs ledger. Lane routing,
effort, the readiness gate and the `CLAUDEX_LANE_OK` marker:
[internals/lane-calibration.md](internals/lane-calibration.md#claudex-worker--implementor-default-operating-model).

The model, proxy URL and context-window defaults are in the env table of the
[catalog section](tooling-catalog.md#claude-codex). Two settings are described only here:

- `CLAUDE_CODE_EFFORT_LEVEL` defaults to `xhigh`, the effort sent to the Codex
  model; a per-dispatch export or `spawn-claudex --effort` overrides it.
- `spawn-claudex --context-tier 272k|353k|900k` sets the compaction window
  (`CODEX_CONTEXT_WINDOW`) per dispatch and always overrides an ambient value;
  unstated means 272k, the cheapest. `dispatch-codex-exec.sh` takes the same
  flag with the same rule, `/lanes` shows the default and the enum on each of
  those lanes, and the tier used is recorded as `context_tier` in the session
  `meta.json`.

Select Astra for a direct launch with
`CODEX_MODEL=gpt-6.2-astra bash scripts/claude-codex`. Set `CODEX_MODEL`
to `gpt-6.1-sol` or another supported GPT-6 model to run an earlier version.
For Telegram workers, pass the same model ID with `--model`.
[Prompting GPT-6.2 Sol and Astra](internals/lane-calibration.md#prompting-gpt-62-sol-and-astra)

## `claude-openrouter`

Runs Claude Code on OpenRouter's native Anthropic-compatible endpoint with a
1M-context Claude tier. Two gates the other launchers do not have:

1. **Egress matrix.** It refuses until you declare an explicit `openrouter`
   provider and cell in `scripts/guardrails/egress-matrix.json`. Reaching a
   Claude model through OpenRouter is not covered by the `anthropic` cell.
2. **Credit floor.** It checks the remaining OpenRouter balance and refuses
   (exit 5) below `OPENROUTER_MIN_CREDIT_USD` (default `3`) or when the balance
   is unknown. An unknown balance is reported loudly, never silently allowed.

Key: `OPENROUTER_API_KEY`.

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
