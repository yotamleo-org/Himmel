#!/usr/bin/env bash
# selector: tree-scan
# test-docs-dropped-terms.sh — user docs name only the models, platforms and lanes true today.
# Platform guard: bash 3.2+, git, grep, awk.
set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck disable=SC2016
PATTERN='Windows|\b(WSL|wsl)2?\b|PowerShell|powershell|\bpwsh\b|\.ps1\b|[Gg]it[- ]?[Bb]ash|\b(MSYS|msys)|%LOCALAPPDATA%|\$LOCALAPPDATA|schtasks|winget|cygwin|\b(GLM|glm|Z\.ai|zai-glm|kimi|Kimi|moonshot)\b|ox-alpha'

PENDING='
'

# shellcheck disable=SC2016
IFS= read -r -d '' ALLOW <<'EOF' || true
README.md	himmel runs on Linux and macOS. Windows (Git Bash or WSL) is not supported.
docs/evals/README.md	| `codex:gpt-5.6-sol` | 2026-09-04 to 2026-09-05 | **84.1%** | 76.2 to 89.7 | 74.2 to 91.7 | as of 2026-12-06, n = 113 ruled findings over 23 PRs |
docs/evals/README.md	| `codex:gpt-6-astra` | 2026-09-05 to 2026-09-23 | **89.3%** | 87.4 to 90.9 | 86.1 to 92.0 | as of 2026-12-06, n = 1,231 ruled findings over 285 PRs |
docs/evals/README.md	| `codex:gpt-6-sol` | 2026-09-23 to 2026-09-29 | **70.7%** | 67.0 to 74.1 | 64.8 to 76.2 | as of 2026-12-06, n = 627 ruled findings over 149 PRs |
docs/evals/review-panel.md	model re-pin of the same slug show up as a new critic (`codex:gpt-6-sol`,
docs/evals/review-panel.md	| `codex:gpt-5.6-sol` | 231 | 27 | 95 | 18 | 35 | 83 | 84.1% | 74.2–91.7 |
docs/evals/review-panel.md	| `codex:gpt-6-astra` | 2,435 | 362 | 1,099 | 132 | 697 | 507 | 89.3% | 86.1–92.0 |
docs/evals/review-panel.md	| `codex:gpt-6-sol` | 872 | 169 | 443 | 184 | 234 | 11 | 70.7% | 64.8–76.2 |
docs/evals/review-panel.md	window covers three re-pins of the `codex` slug: gpt-5.6-sol → gpt-6-astra,
docs/evals/review-panel.md	→ gpt-6-sol on 2026-09-23 (#1155), → gpt-6.1-sol on
docs/evals/review-panel.md	| | gpt-6-sol (09-23 → 09-29) | gpt-6.1-sol (09-29 → 10-06) |
docs/evals/review-panel.md	by 12 points, with intervals that do not overlap. gpt-6-sol also called one
docs/guide/installer-journey.html	<span class="d">  [ ] 2. add the vault's absolute path as a line in ~/.config/claude-glm/phi-roots</span>
docs/guide/installer-journey.html	<span class="d">  [ ] 3. add the relevant path(s)/pattern(s) to ~/.config/claude-glm/egress-denylist</span>
docs/guide/installer-journey.html	      term: function () { return [['d', '── PHI checklist — READ ONLY, himmelctl creates none of this ──────────────'], ['d', '  [ ] 1. drop a `.salus` marker file at the vault root (or an ancestor dir)'], ['d', '  [ ] 2. add the vault\'s absolute path as a line in ~/.config/claude-glm/phi-roots'], ['d', '  [ ] 3. add the relevant path(s)/pattern(s) to ~/.config/claude-glm/egress-denylist'], ['q', '? does this vault handle Protected Health Information (PHI)? [yes|no] (default: no)'], ['in', '> no']]; },
docs/handover/afk-mode.md	[Fable-5](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-fable-5)
docs/handover/afk-mode.md	counters context-budget anxiety (Fable 5 occasionally wraps up early when
docs/handover/afk-mode.md	written-deliverable padding (Opus 5 pads documents by default, and this
docs/handover/afk-mode.md	notification** (observed on Opus 4.8, community-measured, @PawelHuryn).
docs/handover/afk-mode.md	header contract before invoking it. A wrong repo slug, an MSYS-mangled
docs/handover/afk-mode.md	- **Effort tiering (Fable-5):** on Fable 5, `low` effort ≈ `xhigh` on prior models, which strengthens the raise-effort-before-tier rule of the Subagent delegation & escalation policy (root `CLAUDE.md`). For mechanical subagent work, raise effort before raising the model tier; reach for Opus-class only with a concrete reason. Default effort `high`; `max` is a re-verification tax (2-3× time for the same answer, community-measured); reserve it for capability-critical single calls, not pipeline phases.
docs/handover/chief-sections/waiter.md	    a closing `# pool=<rows>/<slack>` line, `,LOW` when the pool fills fewer slots than the slack, and `POOL-EMPTY` when it has nothing, followed by the next tier (tier-5 To Do items in rank order) as `NEXT-TIER` rows: then draft specs for the next priority items, or fill from the NEXT-TIER rows when the operator has ruled so); dispatch it with `gen-briefs.py`; both refuse Windows/WSL work per `chief-kit/platform-dropped.re` unless the ticket is labelled `windows-removal` / the worker sets `platform_removal` and its title says remove/drop/delete/retire/sweep/clean), or
docs/handover/running-a-chief.md	`[1m]` is appended to the model only for the 4.6 family (`claude-opus-4-6`,
docs/handover/running-a-chief.md	`claude-sonnet-4-6`); Opus 4.7+, Sonnet 5+, Haiku 5.5 and Fable run 1M natively
docs/handover/running-a-chief.md	and non-Anthropic ids (`gpt-*`, `glm-*`, anything with a `/`) never take it
docs/operator-conventions.md	- **Linux + macOS are Supported (Linux CI-gated per-PR, macOS on its own twice-weekly `os:macos` cadence workflow); Windows is not supported.**
docs/operator-conventions.md	  prompting guide flags that Fable 5.1 can write denser than Fable 5
docs/operator-conventions.md	qmd bun-install Windows hotfix (already a structural fix in
docs/why-himmel.md	  run, with each change attesting the platform it was tested on. Windows is
docs/internals/claude-md-detail.md	OpenAI (Codex lanes); never GLM** — a routing invariant distinct from salus PHI
docs/internals/claude-md-detail.md	`antigravity-gemini` ("Gemini Models") and Claude Opus and Sonnet 5.5 draw bank
docs/internals/claude-md-detail.md	Claude Opus and Sonnet 5.5 (Opus ranked on `impl`, `think` and `helper`, Sonnet on `impl` and `helper`, never as a judge,
docs/internals/egress-matrix.md	ad-hoc egress decisions (ollama-only → DeepSeek override → GLM-Clippings
docs/internals/egress-matrix.md	`~/.config/claude-glm/{phi-roots,egress-denylist}` list files
docs/internals/egress-matrix.md	(`scripts/telegram/phi-egress-guard.ts` — renamed from `glm-guard.ts` — and `scripts/hermes/assets/parity_guard.py`),
docs/internals/egress-matrix.md	MSYS-form paths (`/c/…` → `c:/…`) for its **lexical** root comparisons (the
docs/internals/egress-matrix.md	filesystem marker walks use the original path form) so Windows Git-Bash
docs/internals/egress-matrix.md	candidates and the Bash tool's always-MSYS `$PWD` match the drive-lettered
docs/internals/egress-matrix.md	| `phi-egress-guard.ts` (renamed from `glm-guard.ts`) | same `salus`/denylist row |
docs/internals/egress-matrix.md	  an unreadable claude-glm config dir, a base URL carrying credentials, and a
docs/internals/egress-matrix.md	- **Provider policy — retired vendors (DeepSeek, Alibaba, GLM, kimi).**
docs/internals/egress-matrix.md	  DeepSeek, Alibaba and the dropped GLM lane are de-listed for private-corpus
docs/internals/egress-matrix.md	  `handover-state × alibaba × inference` cell) and the four GLM cells that were
docs/internals/egress-matrix.md	  `HIMMEL_DEEPSEEK_INFERENCE_OK=1` stay conditional. GLM inference on
docs/internals/egress-matrix.md	  The kimi backend (`moonshot`) is different: the operator retired the backend
docs/internals/egress-matrix.md	  the GLM lane are de-listed** for vault/handover egress (explicit `deny`), and stay
docs/internals/egress-matrix.md	  `refresh-graph-map.sh`, not by this matrix). `graphify-fence.sh` maps `glm`/`zai`
docs/internals/egress-matrix.md	  and a Z.ai `ANTHROPIC_BASE_URL` to `zai-glm`, which the matrix denies on private
docs/internals/egress-matrix.md	  corpora (it stays allow on `himmel-code`), and has no kimi mapping, so `--backend kimi` hits the undeclared-literal-provider
docs/internals/enforcement.md	leftover Codex copy, which was costing a `pwsh`→`cmd`→`bash` spawn on every
docs/internals/enforcement.md	Fires on `Bash|PowerShell|mcp__.*`. Keyed on `HIMMEL_WORKER=1`, the
docs/internals/enforcement.md	- **Pin-dir class:** a Bash/PowerShell command whose text names
docs/internals/enforcement.md	**What drops is the node launches, not the Git Bash ones** — the members stay one
docs/internals/enforcement.md	shell each by design (no extra wrapper shell), so the per-Git-Bash pool cost is
docs/internals/enforcement.md	- **Matchers are disjoint** — `Bash`, `PowerShell`, `Read|Grep`, the Edit/Write
docs/internals/enforcement.md	(measured 2026-08-22: the 10-member Bash chain 2.1 s p95, the 5-member PowerShell
docs/internals/enforcement.md	shell is **dominated by Windows process-start and therefore by whatever else the
docs/internals/enforcement.md	same resolver the wired hooks use: on Windows a bare `bash` can be the WSL
docs/internals/enforcement.md	launcher or a 0-byte WindowsApps alias, which would time a different shell than
docs/internals/enforcement.md	this inventory over Windows PATH roulette (the WSL stub, the 0-byte Store
docs/internals/enforcement.md	  spelling falls through, as does a drive-letter payload `cwd`. Windows Git
docs/internals/enforcement.md	- **Windows Git Bash drive-letter paths.** The three
docs/internals/enforcement.md	  Linux-only tested — the cases simulate the spelling; Git Bash itself was not run.
docs/internals/enforcement.md	  literal name. So Windows Git Bash always gets a prompt.
docs/internals/enforcement.md	Bash/PowerShell payload whose command is missing or not a string.
docs/internals/enforcement.md	Fires on Edit/Write/MultiEdit/NotebookEdit, plus a textual Bash/PowerShell
docs/internals/enforcement.md	**The Bash/PowerShell arm is textual and blunt.** It does not parse commands. It fires when the
docs/internals/enforcement.md	PowerShell arm's; the Bash arm judges EVERY segment holding a
docs/internals/enforcement.md	(backslash-newline) is removed as a pair. The PowerShell arm deletes quotes
docs/internals/enforcement.md	a PowerShell read of the file piped or redirected onward (the Bash arm
docs/internals/enforcement.md	- a POSIX-mount spelling (`/c/Users/…`) of a Windows drive root.
docs/internals/enforcement.md	Fires on Bash/PowerShell/Read/Grep. Refuses any tool call that would
docs/internals/enforcement.md	outer clause and the recursed `bash -c` body; PowerShell's
docs/internals/enforcement.md	Fires on Bash/PowerShell. Shared floor with the Codex lane — ports the
docs/internals/enforcement.md	tool-permission config: recursive `rm` / Windows `del`/`erase`/`rd`/`rmdir`,
docs/internals/enforcement.md	spelling (`schtasks` mutating verbs, the PowerShell
docs/internals/enforcement.md	`Schedule.Service` COM object, while the read-only diagnostics `schtasks
docs/internals/enforcement.md	`pskill`/`kill -9`), system shutdown/reboot/logoff, Windows registry
docs/internals/enforcement.md	(`sudo`, `env`, `cmd /c`, `powershell`/`pwsh -c`) and an executable-path
docs/internals/enforcement.md	Fires on Bash/PowerShell. Every worktree of a checkout shares ONE `refs/stash`,
docs/internals/enforcement.md	CLOSED on missing `jq` or malformed JSON. PowerShell is unguarded.
docs/internals/enforcement.md	Fires on Bash/PowerShell. Refuses a tool call that registers an OS scheduler
docs/internals/enforcement.md	when the command BOTH (a) registers a job — `schtasks /create`,
docs/internals/enforcement.md	Why: a hand-rolled `schtasks /create … /tr <bat>` whose `.bat` is just
docs/internals/enforcement.md	scheduler's default cwd `C:\Windows\System32`, so the relaunch runs OUTSIDE the
docs/internals/enforcement.md	repo — a stray `~/.claude/projects/C--Windows-System32` project gets registered,
docs/internals/enforcement.md	split across two calls — write the `.bat` in call 1, `schtasks /create
docs/internals/enforcement.md	Fires on Bash/PowerShell. Denies a per-call env-prefixed invocation of a
docs/internals/enforcement.md	shell variables, PowerShell-native `$env:` syntax, `sudo`/`xargs`/`find
docs/internals/enforcement.md	Fires on Bash/PowerShell. Membership in the `docker` group is
docs/internals/enforcement.md	  (`.ssh .aws .gnupg .kube .docker .config`), and the Windows home tree
docs/internals/enforcement.md	project-local/allowed; Windows `\`→`/` with drive-colon-aware `-v` splitting;
docs/internals/enforcement.md	Fires on Bash/PowerShell. Blocks a `git commit` whose target branch has an
docs/internals/enforcement.md	Fires on Bash/PowerShell. Blocks a `gh pr merge` while the target PR has
docs/internals/enforcement.md	Fires on `Edit|Write|MultiEdit|NotebookEdit|Bash|PowerShell`, but only when
docs/internals/enforcement.md	exhaustive — the exact path is always in hand) plus the Bash/PowerShell
docs/internals/enforcement.md	(glued redirects, attached `-t`, PowerShell aliases) with no sign of
docs/internals/enforcement.md	interpreters/PowerShell readers like `Get-Content`/`Select-String`/...) is
docs/internals/enforcement.md	any PowerShell writer or its built-in alias, or a tool this fence has never
docs/internals/enforcement.md	flag (node/bun/deno `-e`/`--eval`, python `-c`, bash/sh `-c`, pwsh
docs/internals/enforcement.md	> arm (settings-chain entries are `Bash`/`PowerShell`-only), and a `--chain`
docs/internals/enforcement.md	  The hang armor (the Windows Store python stub was observed wedging
docs/internals/enforcement.md	rather than an unbounded call. The GNU part is load-bearing on Windows:
docs/internals/enforcement.md	`command -v timeout` also matches `C:\Windows\System32\timeout.exe`, which is a
docs/internals/enforcement.md	first — so a Windows-style spelling such as `scripts\hooks\x.sh` is still caught — and
docs/internals/enforcement.md	   locale set, `TZ`, the `XDG_*` base dirs), `BUN_INSTALL`, the `MSYS*` names and
docs/internals/enforcement.md	   list still carries the Windows set (`SYSTEMROOT`, `WINDIR`, `COMSPEC`,
docs/internals/enforcement.md	   enumerated empirically on Windows Git-Bash — every interpreter and every
docs/internals/enforcement.md	the gate-off path previously cost ~1.7s of process spawns on Windows Git Bash.
docs/internals/enforcement.md	cross-platform-sensitive path (`*.sh`, `*.bash`, `*.zsh`, PowerShell files,
docs/internals/enforcement.md	`pwsh`. Empty (`Platforms tested:`) and unrecognised
docs/internals/enforcement.md	**Bash-only.** There is no PowerShell execution path for
docs/internals/enforcement.md	(`'VAR': 1`, `VAR: '1'`) and PowerShell `$env:VAR = 1`, and only exactly `1` (not
docs/internals/enforcement.md	| A `Bash`/`PowerShell` command matching either (i) a keyword/substring hit — `refs/remotes/`, `remotes/origin/`, `symbolic-ref`, `remote set-head`, `remote set-url`, `remote add`, `remote remove`, `remote rm`, `remote rename`, `update-ref`, `insteadOf`, `remote.origin.url` — anywhere in the (lowercased) command text, or (ii) a command-position `git [global-flags] (fetch\|push\|pull)` shape carrying an explicit refspec whose **destination** writes remote-tracking space — `refs/remotes/…`, or an `<a>/<b>` shorthand whose `<a>` is a real remote/tracking namespace in this repo — regardless of which remote is named, and including via `git -C <dir>` | A native dispatched worker (`HIMMEL_WORKER=1`); a headed operator session never reaches `worker_lane` and is unaffected | Deny, rc=2 | `HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1` set in the **launching** shell (same bypass var as the pin-dir class — one escape hatch covers both hook-integrity fences; it is honoured only inside a linked worktree of the session's recorded repo and audited, so the primary checkout keeps both fences on) |
docs/internals/enforcement.md	**Both fences in the file are fixed, by ONE shared joiner.** The GLM-lane
docs/internals/enforcement.md	The GLM lane is currently **dropped**; that is recorded as a fact, and it is
docs/internals/enforcement.md	   and the GLM-lane shape matchers (round 5).
docs/internals/harness-compat.md	> **Platform tier:** Windows is dropped and its PowerShell twins are
docs/internals/harness-compat.md	> target bash (still bash 3.2-safe, for macOS). Windows
docs/internals/harness-compat.md	stubbed `claude`/`codex`/`pwsh` — it never spends a token.
docs/internals/harness-compat.md	  Windows-runner subsection below for the two traps that follow. A hook entry may
docs/internals/harness-compat.md	  carry `commandWindows` (alias `command_windows`) as a per-platform override.
docs/internals/harness-compat.md	#### Windows hook runner = `pwsh -Command` — the two traps
docs/internals/harness-compat.md	**Live finding (2026-08-21, codex-cli 0.149.0, native Windows, no WSL).** A
docs/internals/harness-compat.md	`pwsh.exe -NoProfile -Command "<hook command>"`. Two consequences:
docs/internals/harness-compat.md	1. **Bare `bash` = the WSL launcher.** PATH lookup from that pwsh resolves
docs/internals/harness-compat.md	   `bash` to `C:\Windows\System32\bash.exe` — the *machine* PATH lists System32
docs/internals/harness-compat.md	   after). With WSL wedged on the box (`wsl -l -v` itself hung) every bare-`bash`
docs/internals/harness-compat.md	   events). Codex kills the `pwsh` tree on timeout, but immediately spawns the
docs/internals/harness-compat.md	2. **A command that STARTS with a quoted path is a pwsh string expression.**
docs/internals/harness-compat.md	   leading `& ` (`& "C:\…\bash.exe" "…"`), or Codex's `commandWindows` field.
docs/internals/harness-compat.md	**Tooling (this ticket):** a Windows-only probe (removed with Windows)
docs/internals/harness-compat.md	**Empirical event / tool-name matrix (codex-cli 0.149.0, Windows, `codex exec`
docs/internals/harness-compat.md	command text is **PowerShell** (`Get-Content`, `Remove-Item`, …), so reader/
docs/internals/harness-compat.md	is itself a Codex compat alias (Claude-engine), which is why the `PowerShell`
docs/internals/harness-compat.md	runs hooks through Git Bash (`bash -c`) with `CLAUDE_PROJECT_DIR`/`CLAUDE_PLUGIN_ROOT`
docs/internals/harness-compat.md	himmel-ops / codex / qmd) on this Windows box: 51 replayed, **every one ≤1.0s**,
docs/internals/harness-compat.md	  stderr is forwarded, the chain always exits 0. It also resolves Git Bash
docs/internals/harness-compat.md	  itself, which a bare `bash` spawned by hermes on Windows would not (the
docs/internals/harness-compat.md	  `System32\bash.exe` WSL-stub trap).
docs/internals/harness-compat.md	  a pwsh→cmd→bash chain for a guaranteed `exit 0`. Now removed, and
docs/internals/harness-compat.md	  `bash -c "exit 0"` startup smoke test before the adapter — pwsh → cmd →
docs/internals/harness-compat.md	`pwsh → cmd.exe → Git Bash → adapter` stack **per hook entry**, so the nine
docs/internals/harness-compat.md	diagnostic batches peaked at 119–120 Git Bash processes). A `.codex/run-hook.sh`
docs/internals/harness-compat.md	over-declaration is both noise AND a hook killed mid-flight: on Windows the
docs/internals/harness-compat.md	- **execution:** Codex falls back to `$SHELL -lc` (Unix) when no shell is configured; on Windows (dropped) every hook was observed running as `pwsh -Command`, so see the
docs/internals/known-findings.md	   | `STALE row=N uses=U reason=<r> …` | delete the CodeRabbit learning. Reasons, first hit wins: `windows`, `glm`, `private-repo-propagation`, `file-gone` (the row's file is absent from `git ls-files`; rows from another repository, or with no repository, are skipped), `closed-deferral HIMMEL-n (<status>)` (it defers to a ticket now Done/Closed) |
docs/internals/known-findings.md	  shell/PowerShell twin drift (5). Those became the `fix` / `checklist` detectors; the
docs/internals/known-findings.md	  Retired open-weight critics (kimi, qwen, gptoss, laguna) disproved at 70-90 %
docs/internals/known-findings.md	  and are already off the panel; codex 23 %, codex-adv 6 %, glm 17 %,
docs/internals/lane-calibration.md	$2.50 above; Haiku 4.5 was $1 / $5), a tokenizer about 30 % heavier than 4.5, and
docs/internals/lane-calibration.md	| Haiku 4.5 low | 1/4 | $0.706 | 432 | 3.00 / 4.50 / 2.00 / 3.00 |
docs/internals/lane-calibration.md	Cost hypothesis ("about 75 % cheaper than Haiku 4.5"): measured **91 % cheaper**
docs/internals/lane-calibration.md	acceptance. Part of the gap is that Haiku 4.5 needed 14-20 tool calls on three
docs/internals/lane-calibration.md	**Known stale rows.** The `[1m]` suffix table below was measured on Haiku 4.5;
docs/internals/lane-calibration.md	`anthropic/claude-haiku-4.5` stays selectable via `OPENROUTER_HAIKU`. Haiku 4.5 retirement is "not sooner than 2026-10-15" (no notice yet).
docs/internals/lane-calibration.md	vs. ruled, and the gpt-5.5 conflict on three of the five); this table only
docs/internals/lane-calibration.md	· [GPT-6 and GPT-6.1 prompting guide](https://developers.openai.com/api/docs/guides/latest-model?model=gpt-6-astra#prompting-best-practices)
docs/internals/lane-calibration.md	  qwen3coder/gptoss/kimi were dropped for noise/errors) — that reversal wants
docs/internals/lane-calibration.md	to one default. Raise effort before raising model tier: Fable-5 `low` ≈
docs/internals/lane-calibration.md	Opus 5.5 at `medium` (its default; Opus 5 defaulted to `high`) matches or beats
docs/internals/lane-calibration.md	Opus 5 at `high` on coding and knowledge work, `low` comes close on several
docs/internals/lane-calibration.md	fleet, and carrying `xhigh` over from Opus 4.8/5 would buy longer, costlier
docs/internals/lane-calibration.md	| `claude-opus-5[1m]` | `claude-opus-5[1m]` | `Opus 5 (1M context)` | yes |
docs/internals/lane-calibration.md	| `opus[1m]` (alias) | `claude-opus-5[1m]` | `Opus 5 (1M context)` | yes |
docs/internals/lane-calibration.md	| `claude-opus-4-8[1m]` | `claude-opus-4-8[1m]` | `Opus 4.8 (1M context)` | yes |
docs/internals/lane-calibration.md	| `claude-haiku-4-5-20251001[1m]` | `claude-haiku-4-5-20251001[1m]` | `Haiku 4.5 (1M context)` | yes (4.5 only; 5.5 is natively 1M, unmeasured) |
docs/internals/lane-calibration.md	| `haiku[1m]` (alias) | `claude-haiku-4-5-20251001[1m]` | `Haiku 4.5 (1M context)` | yes |
docs/internals/lane-calibration.md	| `claude-sonnet-5[1m]` | `claude-sonnet-5[1m]` | `Sonnet 5` | passed through (Sonnet 5 is natively 1M here) |
docs/internals/lane-calibration.md	| `sonnet[1m]` (alias) | `claude-sonnet-5[1m]` | `Sonnet 5` | passed through |
docs/internals/lane-calibration.md	context window and no beta header. The Sonnet 5 rows above have **not** been
docs/internals/lane-calibration.md	| `--model claude-opus-5` (plain) | 1000000 |
docs/internals/lane-calibration.md	| `--model claude-sonnet-5` (plain) | 1000000 |
docs/internals/lane-calibration.md	| `--model claude-opus-5 --autocompact 200000` | 1000000 |
docs/internals/lane-calibration.md	A live session launched with a plain `--model claude-opus-5` ninety seconds
docs/internals/lane-calibration.md	`anthropic/claude-haiku-4.5`, which logs `unrecognized_model` with
docs/internals/lesson-provenance.md	Bash/PowerShell `command` surface, which as of **round 4** uses an
docs/internals/lesson-provenance.md	redirects, attached `-t` flags, PowerShell built-in aliases — and each
docs/internals/retask-channel.md	codex/hermes lanes: OpenAI's GPT-6 Astra guide ("Initiative and Follow-Through")
docs/internals/retask-channel.md	completion", while pvncher's *Rethinking skills and prompts for GPT-6 Astra*
docs/internals/script-runtime-practices.md	| Here-strings / growing content in MSYS bash (historical: Windows is unsupported) | Temp file or case-membership once content can exceed ~64 KiB, never a herestring. | A herestring ≥ 64 KiB wedges MSYS bash forever. |
docs/internals/script-runtime-practices.md	## 2. What it costs — MSYS spawn economics
docs/internals/script-runtime-practices.md	> Historical: measured on the Windows MSYS host, which is no longer supported.
docs/internals/stuck-playbook.md	never-delivering stdin pipe (the arm-resume/schtasks shape). The silent no-op —
docs/internals/testing.md	`ubuntu-latest` (the required, gating worker on every push/PR). Windows is
docs/internals/testing.md	nightly and no manual dispatch of `ci.yml` runs a Windows or macOS shard. Running the
docs/internals/testing.md	macOS is verified by the cadence above (Windows is dropped); nothing else
docs/internals/validation-gates.md	   critics made more trouble than they were worth — gptoss+kimi were
docs/internals/worker-spawn-matrix.md	- `scripts/telegram/phi-egress-guard.ts` (renamed from `glm-guard.ts`)
docs/internals/worker-spawn-matrix.md	| **Hermes one-shot via `scripts/hermes/invoke.sh` / `dispatch-trusted.sh`** | `invoke.sh` runs in caller's current directory; no worktree creation. Isolation depends on caller creating/choosing a worktree first. | `invoke.sh` uses Hermes with default `todo` toolset unless `--toolsets` opts in. `dispatch-trusted.sh` sets `HERMES_EXTERNAL_WRITES_OK=1` and defaults to `--profile himmel_agent`; `parity_guard.py` remains the fence and fail-closes external writes unless the engine is trusted. | **Yes — LIVE-PROVEN** (2026-07-07 session 11): `invoke.sh --model qwen3-coder-plus` routed to the Alibaba provider (model self-identified) while the unflagged default stayed `gpt-5.5`/openai-codex — two providers from two dispatches on the same surface. Failure mode is loud, not silent: an alias that does not resolve (observed: `qwen-flash`) falls through to the DEFAULT provider, which rejects the unknown model name with HTTP 400. `--profile` selects profile; `--toolsets` selects toolsets. | Optional `--log <path>` tees stdout/stderr. Hermes owns its normal session store; exact one-shot transcript path was not verified in repo files. | `dispatch-trusted.sh` allows trusted-engine external writes through `parity_guard.py`; push/PR still require operator authorization by higher-level policy. GLM/z.ai signals override the opt-in and are refused. | One-shot uses `-z` / yolo-style auto-approval in `invoke.sh`; therefore the default toolset is intentionally `todo` to avoid unattended terminal/browser/fs access unless a caller opts in. | Exit code is Hermes' return code, UNLESS the watchdog fires: `invoke.sh` wall-clock timeboxes (`HERMES_INVOKE_TIMEOUT`, default 1800s) and kills the process tree (rc 124), and separately aborts early (rc 125) on `PARITY_GUARD_DENY_ESCALATE_N` (default 3) identical `parity_guard` denies in a row — a DENY is not terminal to hermes upstream. Optional log file. |
docs/internals/worker-spawn-matrix.md	write (`pwsh Set-Content`) went through — the fix for such gaps is structural
docs/internals/enforcement.md	> **Platform tier:** Windows is dropped: no Windows host is
docs/internals/enforcement.md	> supported or tested. A Windows, PowerShell or Git Bash note below describes
docs/internals/enforcement.md	`fedora`, `arch`, `wsl`, `posix`, `gitbash`, `git-bash`, `powershell`,
docs/internals/lane-calibration.md	| `hermes-oneshot` — hermes one-shot dispatch | impl | invoke.sh wall-clock timebox (default 1800s) + Nth-identical-deny abort | 900000 — re-confirmed on ox-alpha (2026-08-22: 300K/600K/900K probes all accepted); previously operator-verified inside hermes v0.20.2 (2026.8.16), upstream commit `bab7be3c` (2026-08-17), superseding 350000 (hermes-agent commit 522997543, 2026-08-16) | none (dashboard-omitted) | calibrated — live-proven spawn path; see [the hermes default](#the-hermes-himmel_agent-default-and-the-ox-alpha-record) |
docs/internals/lane-calibration.md	## The hermes `himmel_agent` default and the ox-alpha record
docs/internals/lane-calibration.md	when the temporary ox-alpha trial ended. Hermes-routed critics do not ride the
docs/internals/lane-calibration.md	From 2026-08-22 the default was `stealth/ox-alpha` (provider `nous`,
docs/internals/lane-calibration.md	it was `gpt-5.6-sol`. Per the lane-adoption rule (profile + tailor per lane; a
docs/internals/lane-calibration.md	codex-tuned 240s budget once starved the GLM lane), it was measured rather than
docs/internals/lane-calibration.md	describe ox-alpha, not `gpt-6.1-sol`.
docs/internals/lane-calibration.md	  900000 stays the declared operating window on that basis, unchanged — it was already an operator ruling/measurement before ox-alpha, and these probes establish ACCEPTANCE at that size, not a verified usable window.
docs/internals/lane-calibration.md	- **Expired.** ox-alpha's trial ended on 2026-10-04 and the profile default
docs/internals/lane-calibration.md	  this repo pins ox-alpha by name, which is deliberate.
docs/internals/lane-calibration.md	| `glm` — GLM lane | impl | — | — | — | removed: dropped, registry row and dispatcher deleted |
docs/setup/footprint.md	| The personal or medical vault you declare, so local guards keep it away from cloud backends | `~/.config/claude-glm/phi-roots` | user | himmel | Not removed yet: uninstall leaves these lines in place | `phi-roots` |
docs/setup/install.md	> **Windows is not supported**. himmel runs on Linux and macOS.
docs/setup/install.md	      { "matcher": "Bash|PowerShell|Read|Grep",
docs/setup/new-machine.md	| **Not supported** | Windows, WSL included | Dropped. |
docs/setup/new-machine.md	in `~/.config/claude-glm/phi-roots` (the harness-wide PHI config directory; the
docs/setup/new-machine.md	name outlived the GLM lane).
docs/tool-adoption/lane-adoption-playbook.md	example this playbook generalizes: each axis below is a knob GLM's rollout tripped over,
docs/tool-adoption/lane-adoption-playbook.md	*config/code knob* the measurement feeds. Where the axis has GLM evidence
docs/tool-adoption/lane-adoption-playbook.md	**GLM evidence:** `glm-5.2[1m]` measured **~205s / 23KB** response on a real
docs/tool-adoption/lane-adoption-playbook.md	GLM (`CHANGELOG.md`: "raise CRITIC_TIMEOUT_SECS default 150
docs/tool-adoption/lane-adoption-playbook.md	real and grounded (`scripts/cr/critic-panel.sh`), but the GLM
docs/tool-adoption/lane-adoption-playbook.md	  Codex (GPT-5.5)"* — and the installer's own profile description literally
docs/tool-adoption/lane-adoption-playbook.md	  reads *"himmel's main-tier orchestrator (Codex/GPT-5.5)"*
docs/tool-adoption/lane-adoption-playbook.md	**GLM evidence:** a frontier lane dispatched under `himmel-agent.SOUL.md`
docs/tool-adoption/lane-adoption-playbook.md	**GLM evidence:** `*glm*` falls into the `open` family bucket (alongside
docs/tool-adoption/lane-adoption-playbook.md	qwen/kimi/deepseek/mistral/llama) — rigid format-obedience scaffolding, the
docs/tool-adoption/lane-adoption-playbook.md	GLM worker, Codex worker). Its verdict: "the Hermes one-shot lane has the
docs/tool-adoption/lane-adoption-playbook.md	clearest model/toolset selector... the GLM worker has the clearest worker
docs/tool-adoption/lane-adoption-playbook.md	   `zai-glm`): add nothing to `providers`. Reusing it means the new lane
docs/tool-adoption/lane-adoption-playbook.md	   note — see the `zai-glm` / `openai-codex` rows for the shape), then
docs/tool-adoption/lane-adoption-playbook.md	**GLM evidence — a full ratify-then-reverse cycle.** `zai-glm` was declared
docs/tool-adoption/lane-adoption-playbook.md	`zai-glm` × `extraction` was `allow+log`, ratified 2026-07-17
docs/tool-adoption/lane-adoption-playbook.md	the `why` field, and `handover-state` × `zai-glm` × `inference` was
docs/tool-adoption/lane-adoption-playbook.md	**GLM evidence:** `lanes.json`'s `$readiness-note` records the live operator
docs/tool-adoption/lane-adoption-playbook.md	needed. The GLM onboarding (the GLM lane was later removed) is the worked
docs/tool-adoption/lane-adoption-playbook.md	ruling (2026-08-07): **glm gated at 10 consecutive passes** (the lane has since been removed; down since the
docs/tooling-catalog.md	leftover of the dropped Windows support and is never read. A cadence copied between stations leaves a dormant,
docs/tooling-catalog.md	dropped Windows support, never fires on Linux or macOS) and `default_vault` (honors `LUNA_VAULT_PATH` first — the path
docs/tooling-catalog.md	<a id="claude-glm"></a>
docs/tooling-catalog.md	  `--backend kimi` (moonshot) is retired — there is no kimi backend — so it fails closed on luna corpora as an unclassified provider).
docs/tooling-catalog.md	  subscription) — the original credential gate (kimi ->
docs/tooling-catalog.md	  `MOONSHOT_API_KEY`) no longer applies now that kimi is retired, though the
docs/tooling-catalog.md	- `scripts/cr/critic-panel.sh` + `scripts/cr/critics.json` — NIM critic panel (roster defined in `critics.json`). **`critics.json`'s `panel` holds two rows — `codex`/`gpt-6.2-sol` (tier `paid`, mode `hard`, required) and `coderabbit` (the GitHub app, `best-effort`, never dispatched by the panel) — and NO free critics; a separate `claude_floor` entry (`claude`/`claude-opus-5-6`, effort `medium`) runs only when codex is exhausted.** The free lane was **removed deliberately** — it made more trouble than it was worth: gptoss + kimi dropped 2026-07-03 (their 12%/13% ledger agreed-rate was noise), and the surviving qwen3coder anchor kept erroring rc=1. Paid-by-default is the intended posture, not drift. So `/pr-check` **auto-runs the PAID codex anchor by default** (~2min, bounded by the 240 s per-member timeout): an unset `CR_PROFILE` **AND** unset `CRITIC_PANEL_TIERS` resolve to tier filter `free` (`CRITIC_PANEL_TIERS` is the low-level override, honored ONLY when `CR_PROFILE` is unset), which matches zero rows, so the panel falls back to the paid anchor — **spending the OpenAI subscription usage budget on any default run that actually runs the panel** — skipped, and therefore free, on an empty diff or `CR_PROFILE=none` (an accepted cost). Note this fallback also bypasses the triviality gate, which only fires when `paid` is already IN the tier filter. `CR_PROFILE=none` = instant claude-only (skip panel). `CR_PROFILE=thorough` = adds the `thorough` tier (currently EMPTY — kept for future heavier critics). `CR_PROFILE=paid` / `free,paid` = the paid codex critic. Any other value is the tier filter verbatim. **`CR_PROFILE` is authoritative:** `/pr-check` loads it from `.env` and the panel derives its tiers from it directly — it wins over the low-level `CRITIC_PANEL_TIERS` override (honored only when `CR_PROFILE` is unset). This closed a drift where a run hand-scoped the panel to free-only and silently dropped the paid critic. Retired the gemini-only CR lane. Per-member hang protection via `CRITIC_TIMEOUT_SECS` — default **240 s**, which is ALSO the fallback when the supplied value is non-numeric or ≤0 (the panel warns and uses 240 rather than failing). It was raised from 150 s after codex + qwen3coder were seen clipping at 150 s. It needs the `timeout` binary, but does not *require* it: when `timeout` is absent the panel prints "per-member hang protection disabled" and runs each member **unbounded**.
docs/tooling-catalog.md	<a id="claude-glm-scriptsclaude-glm"></a>
docs/tooling-catalog.md	<a id="spawn-glm"></a>
docs/tooling-catalog.md	<a id="spawn-glm-scriptstelegramspawn-glmts"></a>
docs/internals/lane-parity.md	`block-worker-write-fence.sh` is not one of the six deny-guards above. Its GLM
docs/internals/lane-parity.md	**GLM-engine write-fence vs the retired GLM tail of `scripts/hooks/block-worker-write-fence.sh`.**
docs/internals/lane-parity.md	the retired GLM tail of `block-worker-write-fence.sh`. So an MCP tool call invokes the guard and is
docs/internals/lane-parity.md	| `block-rogue-claude-schedule` | `TERMINAL_DESTRUCTIVE` blocks `schtasks` (and `taskkill`/`shutdown`/`reg`/`shutdown`), the scheduler-mutation class that arms a rogue `claude` schedule. The claude-CLI-specific System32-cwd anti-trap is a launch-path check with no hermes analog -- hermes does not arm the `claude` CLI. | `present` (scheduler vector fenced; the System32-cwd trap is `n/a-for-runtime`) |
docs/internals/lane-parity.md	| write-authority / external-write-fence (cross-lane dimension) | The engine-gated write-fence landed: `terminal_external_write_reason` refuses `git push` (plain, not just `--force`), git remote-URL / `config ...url` rewrite, `gh` PR-mutations (carve-out: `gh issue *` + `gh pr view/diff/checks/status/list` + `gh run view/list/watch`), and network CLIs (`curl`/`wget`/`iwr`/`irm`). `_external_writes_allowed()` is fail-closed: refused unless `HERMES_EXTERNAL_WRITES_OK=1` AND no `api.z.ai` / `HERMES_ENGINE=glm*` untrusted signal. Proved by `test-parity-guard.sh` (push / remote-url / `gh pr create` / `curl` refused; carve-outs + trust opt-in allowed; z.ai + `HERMES_ENGINE=glm` override the opt-in). | `present` |
docs/internals/lane-parity.md	> dormancy status for impl lanes (hermes-oneshot and codex-exec are dormant; the GLM lane was removed) lives in `scripts/lanes/lanes.json` /
docs/internals/lane-parity.md	**GLM (removed).** The GLM lane was reachable by three paths, each proven
docs/internals/lane-parity.md	| hermes-main (DEFAULT; engine gpt-6.1-sol; GLM removed) | `parity_guard` push/PR fence -- `tested:scripts/hermes/test-parity-guard.sh` (write-fence; the CC hook does NOT fire under hermes, parity_guard is the sole fence). The other deny-guards are enforced by parity_guard too (all `present`). |
docs/internals/lane-parity.md	| hermes-main (DEFAULT; engine gpt-6.1-sol; GLM removed) | `AGENTS.md (loaded)` (`tested:scripts/hermes/test-agents-reach.sh`) | `tested:scripts/hermes/test-parity-guard.sh` | `asserted-only` | `asserted-only` | `gate-owned` |
docs/internals/lane-parity.md	- **hermes-main (DEFAULT; engine gpt-6.1-sol; GLM removed).** himmel's CC
docs/internals/lane-parity.md	engines (gpt-6.1-sol + GLM, removed as a lane but still fenced) the `himmel_agent` profile is pointed
docs/configuration.md	dormant lane's opt-in). The GLM lane was removed, registry row included
docs/evals/README.md	| `codex:gpt-6.1-sol` | 2026-09-29 to 2026-11-26 | **80.3%** | 79.5 to 81.2 | 79.0 to 81.6 | as of 2026-12-06, n = 7,972 ruled findings over 2,465 PRs |
docs/evals/README.md	| How far can the lane-quality judge be trusted? (arms `gpt-6.1-sol`) | **kappa 0.00**: graders agreed on 5 of 7 runs, model-graded (no human label) by Anthropic and Google, tie-breaker DeepSeek sided with grader 1 in 0 and grader 2 in 2 of 2 disagreements; the stored judge flipped its verdict on 3 of 7 runs judged twice | no interval | as of 2026-10-27, n = 7 runs |
docs/evals/review-panel.md	## Before and after: the gpt-6.1-sol re-pin
docs/evals/review-panel.md	| `codex:gpt-6.1-sol` | 10,963 | 2,763 | 6,405 | 1,567 | 2,940 | 51 | 80.3% | 79.0–81.6 |
docs/evals/review-panel.md	`codex:gpt-6.1-sol`). A slug with no responding model on record stays bare
docs/evals/review-panel.md	gpt-6.1-sol also *misses* more, is not visible here at all; it is what the
docs/handover/afk-mode.md	harness. The Fable 5.1 version was declined because it lacked that line (see
docs/hermes-runbook.md	| **`himmel_agent` main tier** | A full-control orchestrator (Codex / gpt-6.1-sol) carrying `parity_guard`. It does real engineering / research / vault work. | **Alpha - guard parity now tests green; still treat as experimental until more live mileage.** |
docs/hermes-runbook.md	  main-tier orchestrator (Codex / gpt-6.1-sol): a generalist that does real
docs/hermes-runbook.md	  only** (Codex / gpt-6.1-sol) with **no free fallback** (`fallback_providers: []`).
docs/hermes-runbook.md	The live route is Codex via the `openai-codex` provider, today `gpt-6.1-sol` for
docs/hermes-runbook.md	print(get_model_context_length('gpt-6.1-sol', provider='openai-codex',
docs/internals/lane-calibration.md	already present at `high`. At `low` its scores sat close to Fable 5.1 at higher
docs/internals/lane-calibration.md	`claude-fable-5-1`.
docs/internals/lane-calibration.md	| `claude-fable-5-1[1m]` | `claude-fable-5-1` | `Fable 5.1` | **no — silently stripped** |
docs/internals/lane-calibration.md	`claude-fable-5-1`. Fable 5.2's `[1m]` handling and its plain-launch
docs/internals/lane-calibration.md	  Claude subscription, changing effort mid-session keeps the cache (Fable 5.1 needs
docs/internals/lane-calibration.md	| codex gpt-6.1-sol | 14/14 | not priceable (see below) | 11.8 | 112 | 10 | 4.43 / 4.86 / 3.71 / 4.00 |
docs/internals/lane-calibration.md	| `fable[1m]` (alias) | `claude-fable-5-1` | `Fable 5.1` | **no — silently stripped** |
docs/internals/lane-calibration.md	Fable 5.1 and Anthropic's Fable 5.1 prompting guide's instruction to re-run
docs/internals/lane-calibration.md	`gpt-6.1-sol` (provider `openai-codex`) again since 2026-10-04,
docs/internals/lane-calibration.md	  `gpt-6.1-sol` slug, so its `cost_usd` ($0.14-$0.96 per run) is not a bill. The
docs/internals/lane-calibration.md	`gpt-6.2-sol`, or set `models.gpt`, to use Sol. Use the same brief structure for GPT-6.1 and
docs/internals/lane-calibration.md	### Lane-fit eval: Haiku 5.5 vs Sonnet 5.5 vs codex gpt-6.1-sol (2026-10-08)
docs/internals/lane-calibration.md	| `--model claude-fable-5-1` (plain) | 1000000 |
docs/internals/lane-calibration.md	  moved back to `gpt-6.1-sol`; the numbers above expired with it. Nothing in
docs/internals/lane-calibration.md	  on Fable 5.1 and later, Opus 5.5, Sonnet 5.5 and Haiku 5.5 with an API key or a
docs/internals/lane-calibration.md	over a level tuned on Fable 5.1. The `fable` lane's sweep is still open; see
docs/internals/lane-calibration.md	plain-launch table below were measured on Fable 5.1. Fable 5.2's rows are
docs/internals/lane-calibration.md	Pro, Max or Ultra plan a saved `claude-fable-5-1` setting moves to the alias on
docs/internals/lane-calibration.md	row. Fable 5.1 stays available as a legacy model.
docs/internals/lane-calibration.md	than carry over a level tuned on Fable 5.1 or Opus 5.5. Most of the gain is
docs/internals/lane-parity.md	| deny-guard | codex-direct | antigravity-t3 | hermes-main (gpt-6.1-sol) |
docs/internals/prompt-cache.md	  not independently verified here): on Fable 5.1, Opus 5.5, Sonnet 5.5 and
docs/internals/safeguard-false-positives.md	above come from the Fable 5.1 guide. The Fable 5.2 guide does not repeat them
docs/internals/safeguard-false-positives.md	Lean-invoke reference: three named mitigations, from Anthropic's Fable 5.1
docs/internals/usage-records.md	A model with no price row is never priced as another model: a `gpt-6.1-sol` call is
docs/operator-conventions.md	- **Name "mannered prose" as an anti-pattern.** Anthropic's Fable 5.1
docs/setup/new-machine.md	first run of that version moves a saved `"claude-fable-5-1"` to the `fable` alias.
docs/setup/new-machine.md	| provider auth | Merge/verify the providers your lanes need in `~/.hermes/auth.json` (e.g. the `openai-codex` provider for gpt-6.1-sol one-shots) | A fresh login may create fewer providers than your primary machine has. |
docs/tool-adoption/rubric.md	Claude tier, a GPT release such as GPT-6.1 Sol) can flip it: a terse-output
docs/tooling-catalog.md	| Codex T3 thread (`codex-t3`) | T3 Code thread with the Codex provider and GPT-6.2 Sol or Astra; GPT-6.1 and GPT-6 models remain selectable; guarded `.codex/hooks.json` surface; no headless dispatch block |
docs/internals/lane-calibration.md	| codex-t3 | gpt-6.1-sol | ticket 4940 |
docs/internals/lane-calibration.md	| codex-t3 | gpt-6-astra | ticket 4940 |
docs/internals/lane-calibration.md	| codex-t3 | gpt-6-sol | ticket 4940 |
docs/internals/api-lane.md	[OpenAI GPT-6.2 migration guide](https://developers.openai.com/api/docs/guides/latest-model?model=gpt-6.2-astra#migration-quickstart)
docs/internals/lane-calibration.md	| `codex-t3` — Codex T3 thread | t3-thread | `gpt-6.2-sol` (`standard` medium/high, `deep` high/xhigh), `gpt-6.2-astra` and `gpt-6.3-astra` (`top`), `gpt-6.1-terra` (UI/browser `standard`), `gpt-6-luna` (`leaf` low/medium), explicit per-thread `reasoningEffort` | unverified/varies | codex, weekly subscription | guarded T3 thread (`guard-t3-route`); no headless dispatch recipe |
docs/internals/lane-calibration.md	[GPT-6.2 prompting guide](https://developers.openai.com/api/docs/guides/latest-model?model=gpt-6.2-astra#prompting-best-practices)
docs/internals/lane-calibration.md	| top | openai-codex | codex-t3 | gpt-6.2-astra | impl, think, chief, helper | medium, high, xhigh | docs/internals/lane-calibration.md#prompting-gpt-62-sol-and-astra |
docs/evals/README.md	| `claude:claude-opus-5-5` | 2026-10-19 to 2026-12-03 | **57.7%** | 52.7 to 62.6 | 47.1 to 67.8 | as of 2026-12-06, n = 376 ruled findings over 60 PRs |
docs/evals/review-panel.md	| `claude:claude-opus-5-5` | 779 | 95 | 217 | 159 | 390 | 13 | 57.7% | 47.1–67.8 |
docs/evals/review-panel.md	| `claude-opus-5-5` | 17 | 7 | 4 | 0 | 13 | 0 | 100.0% | 100.0–100.0 |
docs/handover/afk-mode.md	[Opus-5.5](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-opus-5-5)
docs/handover/running-a-chief.md	at all. `--autocompact` and the Opus 5.5 id need Claude Code 2.1.280 or
docs/internals/enforcement.md	default (Opus 5.5 high measured ~2.7x cheaper per verdict, $8.23 vs $21.94,
docs/internals/enforcement.md	| `antigravity-third-party` | `Claude and GPT models` | `claude-opus-5-5`, `claude-sonnet-5-5` |
docs/internals/environment-gotchas.md	read some other models' thinking blocks — Opus 5.5 can't read Fable blocks,
docs/internals/lane-calibration.md	($8 / $40, Google Cloud only for now). Opus 5.5 stays selectable on Antigravity, which serves only that Opus today,
docs/internals/lane-calibration.md	2026-11-11; Fable 5.1 was $10 / $50). That is twice the Opus 5.6 rate for
docs/internals/lane-calibration.md	and at writing copy, and slightly worse to talk to than Opus 5.5: read tone-sensitive output before it ships.
docs/internals/lane-calibration.md	and test several levels, `low` included, because a level does not think as much as it does on Opus 5.5.
docs/internals/lane-calibration.md	Antigravity on 2026-12-01. Claude Opus 5.5 and Claude Sonnet 5.5 draw the "Claude and GPT
docs/internals/lane-calibration.md	| Benchmark | Carbon / Opus 5.5 | Neon / Opus 5.5 | Hydrogen / Sonnet 5.5 | Argon / Sonnet 5.5 / Opus 5.5 |
docs/internals/lane-calibration.md	`claude-opus-5-6`. The rows above were measured on Opus 5 and have **not** been
docs/internals/lane-calibration.md	cost per task (measured on Opus 5.5, not re-run for Opus 5.6). A Fable worker still needs a `> **Tier:** fable — <category>:
docs/internals/lane-calibration.md	| [`gemini-4-carbon`](https://aistudio.google.com/docs/whats-new-gemini-4-carbon) | `deep` (`medium`, `high`), `top` (`high`) | Holds. Level with or ahead of Opus 5.5 on 4 of 6. Behind on FrontierCode and Arena WebDev | low, **medium**, high |
docs/internals/lane-calibration.md	| [`gemini-4-neon`](https://aistudio.google.com/docs/whats-new-gemini-4-neon) | `standard` (`medium`, `high`), `deep` (`high`, `xhigh`) | Holds overall. Level with or ahead of Opus 5.5 on 4 of 6. Behind on Arena WebDev, where it also trails Sonnet 5.5, and slightly behind on FrontierCode | low, medium, **high**, xhigh |
docs/internals/lane-calibration.md	`high` scored 45.3 % against 45.5 % for Opus 5.5 at `max`, for about half the
docs/internals/lane-calibration.md	Opus 5.5, Anthropic reports 56 % on FrontierCode 2.0 at `medium` against 31 % for Opus 5.5, at a lower cost per rollout.
docs/internals/lane-calibration.md	| deep | anthropic | opus | claude-opus-5-5 | impl, think, chief, helper, api, one-shot | low, medium, high, xhigh | docs/internals/lane-calibration.md#tier-semantics |
docs/internals/lane-calibration.md	or Opus 5.5 (Terminal-Bench 4.0: 39 % Haiku 5.5, 71 % Sonnet 5.5).
docs/internals/lane-calibration.md	[Prompting Claude Opus 5.5](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-opus-5-5#calibrate-effort)
docs/internals/lane-calibration.md	read, $5 for a 5-minute write and $8 for a 1-hour write: the Opus 5.5 rate
docs/internals/lane-calibration.md	- **Writing.** It writes more concisely than Opus 5.5 and is rarely too terse for detailed work such as a legal review;
docs/internals/prompt-cache.md	0.05× of base input on Opus 5.6, Opus 5.5, Sonnet 5.6 and Sonnet 5.5, 0.025× on Fable 5.2 and Fable 5.1, 0.1× on
docs/internals/prompt-cache.md	  on Opus 5.6, Opus 5.5, Sonnet 5.6 and Sonnet 5.5, 1.225 `P` on Fable, 1.15 `P` on Haiku 5.5); on
docs/internals/prompt-cache.md	  Sonnet 5.5, Sonnet 5.6, Opus 5.5 and Opus 5.6). The `custom_id`
docs/setup/updating.md	  (2.1.280, the first release with Opus 5.5 and `--autocompact`; one constant in
docs/evals/README.md	| How far can the lane-quality judge be trusted? (arms `claude-haiku-5-5`, `claude-sonnet-5-5`) | **kappa 0.35**: graders agreed on 11 of 17 runs, model-graded (no human label) by OpenAI and Google, tie-breaker DeepSeek sided with grader 1 in 1 and grader 2 in 5 of 6 disagreements; the stored judge flipped its verdict on 2 of 17 runs judged twice | no interval | as of 2026-10-27, n = 17 runs |
docs/evals/review-panel.md	| `claude-sonnet-5-5` | 12 | 5 | 3 | 0 | 9 | 0 | 100.0% | — |
docs/internals/lane-calibration.md	  are one group; Claude Opus and Sonnet 5.5 are the other.
docs/internals/lane-calibration.md	**2026-09-28:** the Sonnet tier moved to `claude-sonnet-5-5`
docs/internals/lane-calibration.md	- **Haiku 5.5 is about 15x cheaper than Sonnet 5.5** ($0.19 against $2.98) at
docs/internals/lane-calibration.md	`claude-sonnet-5-5` stays selectable and stays ranked `standard` behind it, so earlier signed verdicts and fixtures
docs/internals/lane-calibration.md	on this task set (0.064 vs 0.706), and 15x cheaper than Sonnet 5.5 at the same
docs/internals/lane-calibration.md	volume classification/extraction/routing is Haiku; agentic coding is Sonnet 5.5
docs/internals/lane-calibration.md	| Sonnet 5.5 medium | 4/4 | $0.955 | 241 | 4.25 / 5.00 / 4.25 / 4.75 |
docs/internals/lane-calibration.md	| Sonnet 5.5 | 14/14 | $2.98 | 7.2 | 49 | 9 | 4.43 / 4.86 / 3.86 / 4.29 |
docs/internals/lane-calibration.md	| Sonnet 5.5 | Keeps open-ended and multi-file work | fewest turns, best scope discipline; no pass-rate edge on this set |
docs/internals/lane-calibration.md	| standard | anthropic | sonnet | claude-sonnet-5-5 | impl, think, chief, helper, api, one-shot | low, medium, high, xhigh | docs/internals/lane-calibration.md#tier-semantics |
docs/internals/lane-calibration.md	| standard | google-antigravity | antigravity-t3 | claude-sonnet-5-5 (scoped) | impl, helper | medium, high | decision 2123 |
docs/internals/lane-calibration.md	| deep | google-antigravity | antigravity-t3 | claude-opus-5-5 (scoped) | impl, think, helper | medium, high | decision 2123 |
docs/internals/lane-calibration.md	| `antigravity-t3` — Antigravity T3 thread | t3-thread | `thought_level` low/medium/high/xhigh maps 1:1 to himmel effort; xhigh only on Neon and Helium | unverified/varies | two pools, each with a 5-hour and a weekly bucket: every Gemini model draws bank `antigravity-gemini`, Claude Opus and Sonnet 5.5 draw bank `antigravity-third-party`; the lane preflight refuses a dispatch onto an empty pool (see [Quota](#gemini-4-on-the-t3-antigravity-lane)) | `gemini-4-carbon` (`deep` medium/high, `top` high), `gemini-4-neon` (`standard` medium/high, `deep` high/xhigh), `gemini-helium` (`leaf` low/medium, scoped `standard` medium/high/xhigh), `claude-opus-5-5` (`deep` medium/high) and `claude-sonnet-5-5` (`standard` medium/high), both never as a judge, per Decision 2123; Gemini tiers per Decisions 1328 and 2156, benchmark citations in [Gemini 4 on the T3 Antigravity lane](#gemini-4-on-the-t3-antigravity-lane); standalone Argon and 3.8-flash retired from consumer Antigravity/T3 on 2026-12-01; google-antigravity gets the anthropic verdict on himmel-code, handover-state and luna for every purpose (operator ruling 2026-11-28, widening Decision 1259); salus stays inference only |
docs/internals/lane-calibration.md	`--exclude-family` excludes by the model's vendor family, so `claude-opus-5-5` on this
docs/internals/lane-calibration.md	`antigravity-t3` with `claude-opus-5-5`, and work for Sonnet at the same efforts with
docs/internals/lane-calibration.md	`claude-sonnet-5-5`. Work that needs `xhigh` or `max` effort, a tool that only Claude
docs/internals/token-economy-bench.md	`BENCH_MODEL=claude-sonnet-5-5`, N = 3 (not 5, to keep the draw small), arms are
EOF
ALLOW="${ALLOW%$'\n'}"

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok - $*"; }
bad() { fail=$((fail + 1)); echo "not ok - $*"; }

for sample in 'runs on Windows' 'under WSL2' 'the GLM lane' 'stealth/ox-alpha' 'under wsl' 'use powershell' 'in git-bash'; do
  grep -q -E "$PATTERN" <<< "$sample" || bad "pattern misses its own sample '$sample'"
done
for sample in 'a Linux host' 'two usage windows'; do
  if grep -q -E "$PATTERN" <<< "$sample"; then
    bad "pattern flags the current term '$sample'"
  fi
done

# shellcheck source=../lib/current-models.sh
. "$ROOT/scripts/lib/current-models.sh" || { echo "not ok - cannot source current-models.sh"; exit 1; }
for sample in 'pinned gpt-5.5' 'gpt-6-sol' 'claude-haiku-4-5' 'Opus 4.8' 'a Fable 5 parent'; do
  [ -n "$(printf '%s\n' "$sample" | current_models_stale)" ] || bad "model check misses its own sample '$sample'"
done
current_ids="$(current_models_ids)" || { echo "not ok - the registries name no current model"; exit 1; }
for sample in $current_ids 'a Linux host'; do
  [ -z "$(printf '%s\n' "$sample" | current_models_stale)" ] || bad "model check flags the current term '$sample'"
done

in_list() { grep -q -x -F "$1" <<< "$2"; }

tmp=$(mktemp -d -t docs-dropped-terms.XXXXXX) || exit 1
trap 'rm -rf "$tmp"' EXIT

printf '%s\n' '{"version":1,"updated":"2026-12-01","family_defaults":{"gpt":"gpt-6.2-sol"},"models":[{"id":"gpt-6.2-sol","family":"gpt","line":"gpt:sol","version":"6.2","status":"current"}]}' > "$tmp/sm.json" || exit 1
repin_scan() { printf 'pinned gpt-6.2-sol\n' | SUPPORTED_MODELS_FILE="$tmp/sm.json" current_models_stale; }
if repin_out=$(repin_scan) && [ -z "$repin_out" ]; then ok "before a re-pin the pinned id is current"; else bad "before a re-pin the pinned id is flagged or the scan failed"; fi
jq '.family_defaults.gpt = "gpt-6.3-sol" | .models[0] |= (.id = "gpt-6.3-sol" | .version = "6.3")' "$tmp/sm.json" > "$tmp/repin.json" && mv "$tmp/repin.json" "$tmp/sm.json" || exit 1
if repin_out=$(repin_scan) && [ -n "$repin_out" ]; then ok "a re-pinned registry makes gpt-6.2-sol stale"; else bad "a re-pinned registry leaves gpt-6.2-sol current or the scan failed"; fi
selectable_ids="$(jq -r '.models[] | select(.status == "selectable") | .id' "$ROOT/scripts/models/supported-models.json")" \
  || { echo "not ok - cannot read the selectable model ids"; exit 1; }
model_hits() {
  local root=$1
  shift
  (cd "$root" && current_models_stale "$@") > "$tmp/stale-raw" || return 2
  : > "$tmp/facts"
  if [ -f "$root/docs/internals/lane-calibration.md" ]; then
    awk '{ sub(/\r$/, "") }
         $0 == "<!-- lane-facts:start -->" { s++; from = NR }
         $0 == "<!-- lane-facts:end -->" { e++; to = NR }
         END { if (s == 1 && e == 1 && from < to) print from, to }' \
      "$root/docs/internals/lane-calibration.md" > "$tmp/facts" || return 2
  fi
  SELECTABLE="$selectable_ids" awk -F '\t' -v span="$(cat "$tmp/facts")" '
    BEGIN { split(span, at, " "); n = split(ENVIRON["SELECTABLE"], id, "\n"); for (i = 1; i <= n; i++) ok[id[i]] = 1 }
    !($1 == "docs/internals/lane-calibration.md" && $2 > at[1] + 0 && $2 < at[2] + 0 && ($3 in ok))' "$tmp/stale-raw"
}

pattern_hits() { grep -h -E "$PATTERN" "$1/$2" | awk -v f="$2" '{ print f "\t" $0 }'; }

guide=docs/internals/lane-calibration.md
sel="$(grep -Ex "$(current_models_family_regex)" <<< "$selectable_ids" | head -n 1)"
[ -n "$sel" ] || bad "no selectable model id to test the lane facts exemption with"
facts_case() {
  local want=$1 name=$2 page=$3 out
  shift 3
  rm -rf "$tmp/fx"
  mkdir -p "$tmp/fx/docs/internals" || exit 1
  printf '%s\n' "$@" > "$tmp/fx/$page" || exit 1
  if ! out=$(model_hits "$tmp/fx" "$page"); then bad "$name: the scan failed"; return; fi
  out+=$(pattern_hits "$tmp/fx" "$page")
  [ -z "$out" ] || out=refused
  if [ "${out:-allowed}" = "$want" ]; then ok "$name"; else bad "$name: ${out:-allowed}, expected $want"; fi
}
open='<!-- lane-facts:start -->'
close='<!-- lane-facts:end -->'
facts_case allowed "a selectable id between the lane facts markers passes" "$guide" "$open" "| $sel |" "$close"
facts_case allowed "markers with CRLF endings still count" "$guide" "$open"$'\r' "| $sel |"$'\r' "$close"$'\r'
facts_case refused "a selectable id after CRLF markers is refused" "$guide" "$open"$'\r' "$close"$'\r' "$sel"$'\r'
facts_case refused "a selectable id in another page is refused" docs/internals/other.md "$open" "| $sel |" "$close"
facts_case refused "a selectable id before the markers is refused" "$guide" "$sel" "$open" "$close"
facts_case refused "a selectable id after the markers is refused" "$guide" "$open" "$close" "$sel"
facts_case refused "an id that is not selectable is refused inside the markers" "$guide" "$open" "claude-haiku-4-5" "$close"
facts_case refused "a selectable id with no markers is refused" "$guide" "$sel"
facts_case refused "a doubled start marker allows nothing" "$guide" "$open" "$open" "$sel" "$close"
facts_case refused "a doubled end marker allows nothing" "$guide" "$open" "$sel" "$close" "$close"
facts_case refused "an unclosed marker allows nothing" "$guide" "$open" "$sel"
facts_case refused "reversed markers allow nothing" "$guide" "$close" "$sel" "$open"
facts_case refused "a dropped platform is refused inside the markers" "$guide" "$open" "| $sel | Windows |" "$close"
facts_case refused "a dropped lane is refused inside the markers" "$guide" "$open" "| $sel | GLM |" "$close"
printf '%s\n' "$ALLOW" | grep -v '^$' > "$tmp/allow"

git -C "$ROOT" ls-files docs README.md site | grep -v '^docs/internals/' | grep -E '\.(md|mdx|html|astro)$' > "$tmp/user"
(cd "$ROOT" && xargs grep -ohE 'internals/[A-Za-z0-9_./-]+\.md' < "$tmp/user") \
  | sed 's#.*internals/#docs/internals/#' | sort -u > "$tmp/linked"
cat "$tmp/user" "$tmp/linked" > "$tmp/scope"
git -C "$ROOT" ls-files 'docs/internals/*.md' '*CLAUDE.md' 'marketplace/*/skills/*' 'marketplace/*/agents/*' > "$tmp/extra" \
  || bad "git ls-files failed: the model scan would fall back to the old scope"
cat "$tmp/extra" "$tmp/scope" | grep -E '\.(md|mdx|html|astro)$' | sort -u > "$tmp/model-scope"
: > "$tmp/hits"
: > "$tmp/pages"
while IFS= read -r page; do
  case $page in docs/release/* | docs/migration/renamed-identifiers.md) continue ;; esac
  [ -f "$ROOT/$page" ] || continue
  echo "$page" >> "$tmp/pages"
  grep -x -F -q "$page" "$tmp/scope" || continue
  pattern_hits "$ROOT" "$page" >> "$tmp/hits"
done < <(sort -u "$tmp/model-scope")
pages_arr=()
while IFS= read -r page; do pages_arr+=("$page"); done < "$tmp/pages"
model_hits "$ROOT" "${pages_arr[@]}" > "$tmp/stale-models" \
  || bad "the stale-model scan could not run: the model list or a page is unreadable"
awk -F '\t' '{ line = substr($0, length($1) + length($2) + length($3) + 4); print $1 "\t" line }' "$tmp/stale-models" | sort -u >> "$tmp/hits"

match_allow() {
  awk -F '\t' -v found="$3" -v stale="$4" '
    function norm(f, s) {
      if (f == "docs/evals/README.md") {
        gsub(/\037/, "\037\037", s)
        gsub(/as of [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/, "as of \037D", s)
      }
      return s
    }
    NR == FNR { file[NR] = $1; raw[NR] = substr($0, length($1) + 2); text[NR] = norm($1, raw[NR]); n = NR; next }
    {
      line = norm($1, substr($0, length($1) + 2)); covered = 0
      for (i = 1; i <= n; i++)
        if (file[i] == $1 && line == text[i]) { covered = 1; used[i] = 1 }
      if (!covered) print > found
    }
    END { for (i = 1; i <= n; i++) if (!(i in used)) print file[i] "\t" raw[i] > stale }
  ' "$1" "$2"
  touch "$3" "$4"
}

mkdir "$tmp/allow-fx"
printf 'docs/evals/README.md\t| codex:gpt-6-sol | **70.7%%** | as of 2026-12-06, n = 627 |\n' > "$tmp/allow-fx/a1"
printf 'docs/evals/README.md\t| codex:gpt-6-sol | **70.7%%** | as of 2027-01-15, n = 627 |\n' > "$tmp/allow-fx/h1"
match_allow "$tmp/allow-fx/a1" "$tmp/allow-fx/h1" "$tmp/allow-fx/f1" "$tmp/allow-fx/s1"
if [ ! -s "$tmp/allow-fx/f1" ] && [ ! -s "$tmp/allow-fx/s1" ]; then ok "match_allow ignores an as-of date refresh on docs/evals/README.md"
else bad "match_allow rejects a date-only refresh on docs/evals/README.md"; fi

printf 'docs/evals/README.md\t| codex:gpt-6-sol | **70.7%%** | as of 2027-01-15, n = 999 |\n' > "$tmp/allow-fx/h2"
match_allow "$tmp/allow-fx/a1" "$tmp/allow-fx/h2" "$tmp/allow-fx/f2" "$tmp/allow-fx/s2"
if [ -s "$tmp/allow-fx/f2" ] && [ -s "$tmp/allow-fx/s2" ]; then ok "match_allow still flags a non-date change on docs/evals/README.md"
else bad "match_allow missed a non-date change on docs/evals/README.md"; fi

printf 'docs/evals/review-panel.md\t| codex:gpt-6-sol | as of 2026-12-06 |\n' > "$tmp/allow-fx/a3"
printf 'docs/evals/review-panel.md\t| codex:gpt-6-sol | as of 2027-01-15 |\n' > "$tmp/allow-fx/h3"
match_allow "$tmp/allow-fx/a3" "$tmp/allow-fx/h3" "$tmp/allow-fx/f3" "$tmp/allow-fx/s3"
if [ -s "$tmp/allow-fx/f3" ] && [ -s "$tmp/allow-fx/s3" ]; then ok "match_allow keeps exact date matching outside docs/evals/README.md"
else bad "match_allow loosened date matching outside docs/evals/README.md"; fi

printf 'docs/evals/README.md\t| codex:gpt-6-sol | **70.7%%** | as of tomorrow, n = 627 |\n' > "$tmp/allow-fx/h4"
match_allow "$tmp/allow-fx/a1" "$tmp/allow-fx/h4" "$tmp/allow-fx/f4" "$tmp/allow-fx/s4"
if [ -s "$tmp/allow-fx/f4" ] && [ -s "$tmp/allow-fx/s4" ]; then ok "match_allow rejects non-date text after as-of on docs/evals/README.md"
else bad "match_allow accepted non-date text after as-of on docs/evals/README.md"; fi

printf 'docs/evals/README.md\t| codex:gpt-6-sol | **70.7%%** | as of <date>, n = 627 |\n' > "$tmp/allow-fx/h5"
match_allow "$tmp/allow-fx/a1" "$tmp/allow-fx/h5" "$tmp/allow-fx/f5" "$tmp/allow-fx/s5"
if [ -s "$tmp/allow-fx/f5" ] && [ -s "$tmp/allow-fx/s5" ]; then ok "match_allow rejects literal as of <date> placeholder on docs/evals/README.md"
else bad "match_allow accepted literal as of <date> placeholder on docs/evals/README.md"; fi

match_allow "$tmp/allow" "$tmp/hits" "$tmp/found" "$tmp/stale"

while IFS= read -r page; do
  found=$(awk -F '\t' -v p="$page" '$1 == p' "$tmp/found")
  if in_list "$page" "$PENDING"; then
    [ -n "$found" ] || bad "$page is clean now: remove it from PENDING"
  elif [ -n "$found" ]; then
    printf '%s\n' "$found"
    bad "$page names a dropped platform or lane, or an old model (listed above); model list: scripts/models/supported-models.json; updates: scripts/models/README.md#updating-the-supported-model-list"
  else
    ok "$page"
  fi
done < "$tmp/pages"

if [ -s "$tmp/stale" ]; then
  cat "$tmp/stale"
  bad "ALLOW entries no line carries any more (listed above): drop or update them"
fi
for page in $PENDING; do
  in_list "$page" "$(cat "$tmp/model-scope")" || bad "PENDING names $page, which is out of scope"
done

PWSH_CALL=$'(^|[^A-Za-z0-9_.-])["\']?(pwsh|powershell)(\\.exe)?["\']?[[:space:]]+(-[A-Za-z]+([[:space:]]|$)|[^[:space:]]*\\.ps1)|(spawn|spawnSync|exec|execSync|execFile|execFileSync)\\([[:space:]]*.(pwsh|powershell)(\\.exe)?.[,)]'
PWSH_ALLOW='scripts/cr/test-cr-guarded-closure.sh
scripts/docs/test-docs-dropped-terms.sh
scripts/hermes/test-parity-guard.sh
scripts/hooks/test-block-bare-qmd-query.sh
scripts/hooks/test-block-destructive-commands-a.sh
scripts/hooks/test-block-edit-live-settings.sh
scripts/handover/test-merge-on-green.sh'

pwsh_calls() {
  while IFS= read -r f; do
    hits=$(grep -n -i -E "$PWSH_CALL" "$1/$f" 2> /dev/null)
    [ $? -le 1 ] || echo "$f:0:unreadable or matcher error"
    [ -z "$hits" ] || printf '%s\n' "$hits" | grep -v -E '^[0-9]+:[[:space:]]*(#|//)' | sed "s#^#$f:#"
  done
}

mkdir "$tmp/fx"
printf '#!/usr/bin/env bash\npwsh -File ./install.ps1\n/usr/bin/pwsh -File x\n"pwsh" -File x\npwsh install.ps1\npwsh -NoLogo -File x.ps1\n' > "$tmp/fx/launch.sh"
printf "spawn('powershell.exe', ['-File', 'x.ps1']);\n" > "$tmp/fx/launch.mjs"
printf '# pwsh -File old.ps1\nPowerShell is dropped.\n' > "$tmp/fx/clean.sh"
fx_hits=$(printf '%s\n' launch.sh launch.mjs clean.sh missing.sh | pwsh_calls "$tmp/fx")
case $fx_hits in *launch.sh:2:*) ok "no-pwsh-invocation flags a launcher running pwsh -File" ;; *) bad "no-pwsh-invocation misses pwsh -File in a launcher" ;; esac
case $fx_hits in *launch.sh:3:*launch.sh:4:*launch.sh:5:*launch.sh:6:*) ok "no-pwsh-invocation flags a pathed, a quoted, a script-argument and a flag-first pwsh call" ;; *) bad "no-pwsh-invocation misses a pathed, quoted, script-argument or flag-first pwsh call" ;; esac
case $fx_hits in *missing.sh:0:*) ok "no-pwsh-invocation fails on a file it cannot read" ;; *) bad "no-pwsh-invocation passes a file it cannot read" ;; esac
case $fx_hits in *launch.mjs:1:*) ok "no-pwsh-invocation flags a spawn of powershell" ;; *) bad "no-pwsh-invocation misses a spawn of powershell" ;; esac
case $fx_hits in *clean.sh*) bad "no-pwsh-invocation flags a comment or prose mention" ;; *) ok "no-pwsh-invocation ignores comments and prose" ;; esac

git -C "$ROOT" ls-files '*.sh' '*.js' '*.mjs' '*.cjs' '*.ts' > "$tmp/tracked" || : > "$tmp/tracked"
grep -v -x -F "$PWSH_ALLOW" "$tmp/tracked" > "$tmp/launchers"
pwsh_found=$(pwsh_calls "$ROOT" < "$tmp/launchers")
if [ ! -s "$tmp/launchers" ]; then
  bad "no tracked launcher list: git ls-files failed or found nothing"
elif [ -n "$pwsh_found" ]; then
  printf '%s\n' "$pwsh_found"
  bad "a tracked launcher calls pwsh or powershell (listed above)"
else
  ok "no tracked launcher calls pwsh or powershell"
fi
while IFS= read -r f; do
  [ -n "$(printf '%s\n' "$f" | pwsh_calls "$ROOT")" ] || bad "PWSH_ALLOW names $f, which carries no pwsh call: remove it"
done <<< "$PWSH_ALLOW"

RENAMED="$ROOT/docs/migration/renamed-identifiers.md"
kept=$(awk '/^## Kept names/ { on = 1; next } /^## / { on = 0 } on' "$RENAMED")
[ -n "$kept" ] || bad "renamed-identifiers.md has no Kept names section"
kept_missing=""
# shellcheck disable=SC2016
for tok in $(grep -o -E '`(/|himmel-ops:)[a-z][a-z0-9-]*`' <<< "$kept" | tr -d '`' | sort -u); do
  name=${tok#/}; name=${name#himmel-ops:}
  found=""
  for p in "$ROOT/.claude/commands/$name.md" "$ROOT/.claude/skills/$name" "$ROOT"/marketplace/plugins/*/commands/"$name.md" "$ROOT"/marketplace/plugins/*/skills/"$name"; do
    [ -e "$p" ] && found=1
  done
  [ -n "$found" ] || kept_missing="$kept_missing $tok"
done
if [ -n "$kept_missing" ]; then bad "the kept-names table names commands or skills with no file:$kept_missing"
else ok "every command and skill the kept-names table names exists"; fi
if grep -q 'check-old-terms' "$RENAMED"; then bad "renamed-identifiers.md names the deleted check-old-terms lint"
else ok "renamed-identifiers.md names no deleted lint"; fi
if [ ! -r "$ROOT/docs/internals/rename-procedure.md" ]; then bad "rename-procedure.md is missing or unreadable"
elif grep -qE 'check-old-terms|old-terms-baseline' "$ROOT/docs/internals/rename-procedure.md"; then bad "rename-procedure.md still names the deleted check-old-terms lint or baseline"
else ok "rename-procedure.md names no deleted check-old-terms lint or baseline"; fi
for gone_old_terms in scripts/docs/check-old-terms.sh scripts/docs/test-check-old-terms.sh scripts/docs/old-terms-baseline.tsv; do
  if [ -e "$ROOT/$gone_old_terms" ]; then bad "deleted check-old-terms artifact still exists: $gone_old_terms"
  else ok "deleted check-old-terms artifact absent: $gone_old_terms"; fi
done
if grep -q 'PARKED-BANK' "$ROOT/docs/handover/worker-preface.md"; then bad "the worker preface teaches the old PARKED-BANK marker"
else ok "the worker preface teaches PARKED-USAGE"; fi
if grep '^| \*\*Status marker\*\*' "$ROOT/docs/glossary.md" | grep -q 'PARKED-BANK'; then bad "the glossary Status marker row lists PARKED-BANK"
else ok "the glossary Status marker row lists PARKED-USAGE"; fi
update_hits=$(cd "$ROOT" && grep -n -i -H 'ponytail' \
  marketplace/plugins/himmel-ops/commands/himmel-update.md marketplace/plugins/himmel-ops/commands/himmel-update-all.md 2>&1)
if [ -n "$update_hits" ]; then printf '%s\n' "$update_hits"; bad "the himmel-update command pages name the retired ponytail marker or a page is missing (listed above)"
else ok "the himmel-update command pages name the ceilings ledger, not the retired marker"; fi
minerva_hits=$(cd "$ROOT" && grep -n -i -H 'ponytail' marketplace/plugins/himmel-ops/skills/minerva/SKILL.md \
  marketplace/plugins/himmel-ops/skills/minerva/panel-charter.md marketplace/plugins/himmel-ops/skills/minerva/plan-charter.md 2>&1)
if [ -n "$minerva_hits" ]; then printf '%s\n' "$minerva_hits"; bad "the minerva skill or a charter names the retired ponytail marker or a file is missing (listed above)"
else ok "the minerva skill and its charters name the ceilings ledger, not the retired marker"; fi

bad_marketplace_add() {
  while IFS= read -r f; do
    awk -v f="$f" '
      /fails/ { next }
      {
        s = $0
        while (match(s, /marketplace add[ \t]+/)) {
          s = substr(s, RSTART + RLENGTH); tok = s
          sub(/^[`"\x27(]+/, "", tok); sub(/[ \t`"\x27)].*$/, "", tok)
          low = tolower(tok)
          if (low ~ /(^|\/)yotamleo(-org)?\/himmel(\.git)?$/ || (tok ~ /^(\/|~\/|\.\/|\.\.\/)/ && tok !~ /\/marketplace\/?$/))
            { print f ":" NR ":" $0; break }
        }
      }' "$1/$f" 2> /dev/null
  done
}

mkdir "$tmp/ma"
# shellcheck disable=SC2016
printf '%s\n' '/plugin marketplace add yotamleo-org/Himmel' 'run `claude plugin marketplace add yotamleo/himmel` now' \
  'marketplace add https://github.com/yotamleo-org/Himmel' 'marketplace add ~/src/himmel' > "$tmp/ma/bad.md"
# shellcheck disable=SC2016
printf '%s\n' '/plugin marketplace add /path/to/Himmel/marketplace' 'claude plugin marketplace add kepano/obsidian-skills' \
  '(`codex plugin marketplace add` / `codex plugin add`)' \
  '(`/plugin marketplace add yotamleo-org/Himmel`) fails with "Marketplace file not found"' > "$tmp/ma/good.md"
ma_hits=$(printf '%s\n' bad.md good.md | bad_marketplace_add "$tmp/ma")
for n in 1 2 3 4; do
  case $ma_hits in *"bad.md:$n:"*) ok "marketplace-add check flags bad.md line $n" ;; *) bad "marketplace-add check misses bad.md line $n" ;; esac
done
case $ma_hits in *good.md*) bad "marketplace-add check flags a form that resolves or an explanation" ;; *) ok "marketplace-add check passes the working forms and the explanation" ;; esac

git -C "$ROOT" ls-files '*.md' '*.mdx' '*.html' '*.astro' > "$tmp/ma-pages" || : > "$tmp/ma-pages"
ma_found=$(bad_marketplace_add "$ROOT" < "$tmp/ma-pages")
if [ ! -s "$tmp/ma-pages" ]; then
  bad "no tracked page list for the marketplace-add check: git ls-files failed or found nothing"
else
  if [ -n "$ma_found" ]; then
    printf '%s\n' "$ma_found"
    bad "a page tells the reader to run marketplace add on a form that fails (listed above): the manifest lives in marketplace/, so register <clone>/marketplace"
  else
    ok "no page names a marketplace add that fails for this repo"
  fi
fi

echo "# pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
