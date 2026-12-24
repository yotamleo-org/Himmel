# Slash Commands Catalog

Audience: contributor, and an adopter looking for the command that does a job; the first two sections below say which commands reach an adopted repo.

## Find a command by task

**Reach** says where the command exists. **Checkout** means a clone of himmel
itself. **Adopted repo** means a repo the installer wired (a `starter` install
with the `lean` plugin set, see [setup/install.md](setup/install.md)).

| Task | Command | Reach |
|---|---|---|
| Start a branch in its own worktree | `/worktree` | Checkout. Adopted repo: `bash scripts/worktree.sh new <branch>` |
| Remove worktrees whose PR merged | `/clean` | Checkout. Adopted repo: `bash scripts/clean.sh` |
| Review a branch before opening its PR | `/pr-check` | Checkout. Adopted repo: the `himmel-ops:pr-check` skill |
| Wait for CI and review threads on a PR | `/check-ci` | Checkout. Adopted repo: `bash scripts/check-ci.sh <pr>` |
| See how each reviewer is scoring, and tune them | `/cr-scores`, `/cr-tune`, `/cr-learnings-refresh` | Adopted repo (copied in by the install) and checkout |
| Say where cross-session notes live | `/handover-setup` | Plugin `handover`, in the `lean` set |
| Resume a tracked handover item | `/handover-resume` | Checkout, and an adopted repo (copied in by the install) |
| Recover a scheduled-launch session | `/handover-resume-armed` | Checkout only |
| Run the session-end consolidation sweep | `/handover-flush` | Checkout only |
| Run a chief that dispatches workers | `/chief` | Plugin `himmel-ops`, in the `lean` set |
| Check the harness for known problems | `/himmel-doctor` | Plugin `himmel-ops`, in the `lean` set |
| Update himmel and its vault | `/himmel-ops:himmel-update`, `/himmel-ops:himmel-update-all` | Plugin `himmel-ops`, in the `lean` set |
| Turn an idea into a reviewed spec and plan | `/minerva` | Plugin `himmel-ops`, in the `lean` set |
| Hand N work items to the right model lane | `/fanout`, `/cloud-route` | Plugin `himmel-ops`, in the `lean` set |
| Run unattended multi-ticket shifts | `/afk-shift` | Checkout, and an adopted repo (copied in by the install) |
| Work with the luna vault and its clip pipeline | `/luna-*`, `/harvest-clips` and the other clip stages | Checkout only; the clip stages come from the `obsidian-triage` plugin, which is not in the base plugin set |

## Which commands reach an adopted repo

An adopted repo gets three kinds of command, and everything else in this
catalog needs a checkout.

1. **Copied in by the install:** `/cr-scores`, `/cr-tune`,
   `/cr-learnings-refresh`, `/handover-resume`, `/morning-report`, `/afk-shift`
   and `/stop` (the `.claude/commands/` files listed in
   `PORTABLE_FILES` in [`scripts/adopt.sh`](../scripts/adopt.sh)).
2. **Scripts with no slash command:** `scripts/worktree.sh`,
   `scripts/clean.sh` and `scripts/check-ci.sh` come with the install, but
   `/worktree`, `/clean` and `/check-ci` do not. The daily loop's
   [adopter route](daily-loop.md#adopter-route-your-own-repo) types the scripts.
3. **Plugin commands:** the plugins in the base set (`handover`, `himmel-ops`,
   `qmd`, `lean-skills`, per `scripts/lanes/plugin-profiles.json`)
   carry their own commands. `/handover-setup` comes from `handover`;
   `/chief`, `/cloud-route`, `/fanout`,
   `/himmel-doctor`, `/himmel-report`, `/himmel-ops:himmel-update`, `/himmel-ops:himmel-update-all`,
   `/memory-compound` and `/minerva` come from `himmel-ops`. Some of them act
   on the himmel download rather than on your project: `/himmel-ops:himmel-update`
   updates that download.

Project-local slash commands in `.claude/commands/` (auto-discovered by
Claude Code). Each row's **Description** column is machine-generated from the
**verbatim** `description:` frontmatter of that command file; the **Notes**
column is hand-written why/when context and is never checked against the
frontmatter.

Operator-invokable commands shipped by **vendored plugins** under
`marketplace/plugins/` are also listed (see the
[Clipper pipeline](#clipper-pipeline-obsidian-triage-plugin) section) —
their source is the plugin's `commands/<name>.md`, not `.claude/commands/`,
and their rows are paraphrased one-liners rather than verbatim frontmatter
(the plugin descriptions are multi-sentence).

> **Not listed: `marketplace/plugins/claude-hud/commands/`**.
> claude-hud is vendored as the statusline **renderer only** — wired as
> `node …/claude-hud/dist/index.js`, never installed as a plugin (not
> registered in himmel's top-level registry
> `marketplace/.claude-plugin/marketplace.json`; the vendored tree's own
> `.claude-plugin/*` files are inert upstream artifacts), so its upstream
> `/claude-hud:setup` / `/claude-hud:configure` commands are not invokable here. See
> [marketplace/plugins/claude-hud/VENDORED.md](../marketplace/plugins/claude-hud/VENDORED.md).

> **Not itemized: `marketplace/plugins/lean-skills/skills/`**.
> 14 vendored workflow skills (12 from `obra/superpowers`, including
> `receiving-code-review`, `grilling` from `mattpocock/skills`, plus himmel's
> own `context7-mcp`) invoked the normal
> Claude Code way — skill-name matching against the request — not via slash
> commands, and it ships no `commands/` directory at all. Itemizing all 14
> here would duplicate the inventory the plugin's own docs already own; see
> [marketplace/plugins/lean-skills/README.md](../marketplace/plugins/lean-skills/README.md)
> and its `VENDORED.md` instead. This carve-out covers every companion file
> under a vendored skill's own directory too (e.g. `executing-plans/scripts/`,
> `subagent-driven-development/scripts/` (its `sdd-repo` helper came with superpowers 7.0.2), `subagent-driven-development/references/` (superpowers 7.1.0 added `branch-guard.md`), `writing-skills/references/`, `brainstorming/builder-check-prompt.md`) — an upstream re-vendor
> can add or remove one without a catalog edit, since none of them are himmel
> slash commands.

> **Not itemized: `marketplace/plugins/pstack/skills/`**.
> Twelve vendored `cursor/plugins` pstack skills (pins in VENDORED.md), all `disable-model-invocation: true`
> (`/correct`, `/reframe`, `/sharpen`, `/blast-radius`, `/create-verification-skill`,
> `/maintain-verification-skill`, `/benchmark-checklist`,
> `principle-explain-the-number`, `/in-your-own-words`, `/statechart`,
> `/create-formal-verification-skill`, `/maintain-formal-verification-skill`):
> typed by the operator, no `commands/` directory, on in the interactive `user`
> profile only. Statechart includes its runtime and
> optional Java/TLC prerequisites; missing prerequisites stop the check. A himmel-generated
> lockfile pins its test-only npm dependencies for repository audit, not runtime installation. See
> [marketplace/plugins/pstack/README.md](../marketplace/plugins/pstack/README.md).

> **Not itemized: `marketplace/plugins/humanizer/skills/`**.
> One vendored `blader/humanizer` skill, `disable-model-invocation: true`
> (`/humanizer`): typed by the operator, no `commands/` directory, on in no
> profile. Its pattern catalog is in three `references/` files the skill reads on
> demand. See
> [marketplace/plugins/humanizer/README.md](../marketplace/plugins/humanizer/README.md).

> **Not itemized: `marketplace/plugins/shadcn-mcp/skills/`**.
> One himmel-owned skill, `motion-budget`: the design core's short animation
> duration and frequency note, model-invoked (no slash command). See
> [marketplace/plugins/shadcn-mcp/README.md](../marketplace/plugins/shadcn-mcp/README.md).

> **Keep this current.** When a ticket adds, renames, removes, or re-describes
> a command under `.claude/commands/`, the Description column is regenerated
> for you — run `node scripts/lib/gen-commands-catalog.mjs write` and commit
> the result in the same PR (add a new row + Notes cell by hand for a brand
> new command). CI's `doc-invariants` job runs
> `node scripts/lib/gen-commands-catalog.mjs check` and fails on any row whose
> Description has drifted from its frontmatter.

## Worktree lifecycle

| Command | Description | Notes |
|---|---|---|
| /worktree | Create a .claude/worktrees/ worktree. Use when starting work that must not touch main. |  |
| /clean | Prune merged-PR worktrees only. |  |
| /clean_garden | Prune merged worktrees, optionally make one. Use when worktrees pile up; --no-prune only adds. |  |

## PR / code review

| Command | Description | Notes |
|---|---|---|
| /pr-check | Local code review of a himmel branch (not CI). Use before opening or updating a PR. | Run the multi-agent CR review on the current branch and clear the pre-push marker on clean output. Its fenced awk/shell use `$(N)`/`${N}`, never a bare `$<digit>` — the Skill tool substitutes `$1`/`$2`/…/`$ARGUMENTS` throughout a command's whole body, args or not, and clobbers a bare positional/field ref; `command-positional-args` (pre-commit + CI) refuses a regression. |
| /check-ci | Watch PR CI until mergeable, or a workflow run. Use when waiting on PR checks or a --run. | Token-free PR merge-gate watcher — one process loops inside gh pr checks --watch --fail-fast, then verifies zero unresolved review threads and no changes-requested review, and returns a single exit code (0=green+resolved, 1=red, 2=cannot evaluate/no PR, 3=unresolved threads or changes requested, 5=a required check never reported or the required set is unreadable, 6=GitHub's merge state refuses (BLOCKED, BEHIND, DIRTY or DRAFT), 7=checks still pending at the deadline (only with `CHECK_CI_DISTINCT_DEADLINE=1`), 64=usage error — no gate ran), so merge-on-green costs ~zero tokens. |
| /cr-scores | Per-critic CR scorecard. Use when asked how the review critics are scoring. |  |
| /cr-tune | Draft CR critic tuning proposals. | Mine the CR ledger for disproved classes per critic and draft citation-backed tuning proposals (.coderabbit.yaml / critics.json) — proposals only, never auto-applied |
| /cr-learnings-refresh | Refresh CR findings from CodeRabbit learnings. |  |
| /claude-md-audit | Audit changed CLAUDE.md files (claude-md-improver rubric). Use before committing a CLAUDE.md edit. |  |
| /shell-lint | Lint staged shell before committing. Use when a commit changes a shell script. | Pre-emptive advisory shell lint — run shellcheck + UTF-8 BOM + errexit-leak checks on staged shell (or named files) BEFORE the commit attempt, so the loop fixes issues instead of bouncing off the pre-commit gate. |
| /backlog-reconcile | Close Jira tickets done by merged commits. Use when sweeping the backlog. | Lean-invoke wrapper over `scripts/jira/reconcile-backlog.mjs` (its pure-code classifier) — runs its default `--dry-run` mode, groups the CLOSE/RESCOPE candidates into the batched-close shape from the earlier close-sweep command (A shipped / D rescope partial; B superseded and C stale have no automated trigger in this engine and stay a manual call), and only re-invokes with `--apply --only <keys> --max-close <n> --hygiene-doc <path>` on the chief's explicit approval. Revives that command's surface, not its ~7-agent fan-out. |

## Handover

| Command | Description | Notes |
|---|---|---|
| /chief | Himmel checkout; start or hand over a chief. Use when asked to run or hand over a chief session. | A chief dispatches implementation workers as separate sessions, rules on their questions via the revision channel, gates merges with GO, and launches its successor at 45 % fill — it implements nothing itself. `new` writes the chief doc from the chief template and acquires the queue lock on it; `next` writes the successor stub + this session's HANDOFF skeleton. Distinct from /afk-shift (one session, in-process subagents, no lock or successor). Also shipped by the himmel-ops plugin so it runs from any repo (`--project`). |
| /handover-arm-resume | Schedule a timed claude relaunch on a handover. | Set the OS scheduler to relaunch claude at the given time with the given handover. Dedup-guarded. Direct at/crontab invoke. |
| /handover-commit | Commit *.md changes in an external handover root. |  |
| /handover-flush | Session-end sweep across handover/* branches. Use when ending a session with handover work open. |  |
| /handover-link | Show where handover state is read and written. Use when handover state looks missing or misrouted. |  |
| /handover-pr-open | Open or update the current handover branch's PR. |  |
| /handover-pr-merge | Squash-merge the current handover branch's PR. |  |
| /handover-resume | Resume a tracked handover item from its brief. | Chain-resume a tracked handover item to continue work — surfaces its cold-start (brief/context, latest session, open bugs, CR findings); no arg picks from active items; append `overnight` for AFK mode. Thin wrapper on the `handover:handover` skill's `handover-resume` op (the token-lean equivalent of "load <ID>"). Bare himmel-local command (mirrors /handover-resume-armed); adopters with only the plugin invoke the op via `/handover:handover-resume` or "load <ID>". Distinct from /handover-resume-armed (scheduled-launch session recovery). |
| /handover-resume-armed | Resume from the last armed session's stop point. Use when an armed session stopped and must continue. | Fast-resume from the last scheduled-launch session — surface its transcript + stop-point (the answered AskUserQuestion = the agreed continuation) with no manual JSONL archaeology. |
| /handover-setup (handover plugin) | First-time handover bootstrap — asks where handover state should live, persists it to .env as HANDOVER_DIR, then runs init (new) or register (existing). Use on a fresh machine/repo before /handover new-epic etc. Plugin-sourced (`marketplace/plugins/handover/commands/handover-setup.md`), not `.claude/commands/` — grouped here with its sibling handover commands for discoverability. |  |
| /morning-report | Generate today's Morning Report. | Generate the dated 🌅 Morning Report from live git/gh/jira/worktree state at ~zero Claude tokens (no-token default; opt-in --llm enriches TL;DR + Suggested order + theme-clustered Backlog). |

## Session / context

| Command | Description | Notes |
|---|---|---|
| /context-hop | Hop to a fresh session near context limit. | Mid-session jump to a fresh claude session when context window is approaching the soft budget. Sibling of /handover-arm-resume. |
| /retitle | Suggest a /rename name. Use when the session name no longer fits the work. | Infer a himmel-canonical session name (TICKET-ID + meaningful name) from the current branch and print a ready-to-paste built-in /rename line. |
| /afk-shift | AFK shift over Jira tickets. |  |
| /clip-relevance-weekly | "Weekly clip-relevance pass: propose at most five himmel changes from clips and failure records. Files nothing." | The runbook the weekly agent follows (`scripts/luna/clip-relevance-cadence.sh` fires it headless once scheduled, [cadences.md](cadences.md)); also runnable by hand. Reads the week's evidence clips and himmel's failure and review records through `clip-relevance-collect.py`, searches the repo and Jira for each candidate, writes one note to the state repo. Files no ticket. |
| /pipeline-cadence | Manage the cron cadence of the luna clip pipeline. | Schedule/inspect/remove the recurring clip-pipeline cadence (daily /harvest-clips + /triage-clips, daily /synthesize-clips + /archive-clips, daily vault-lint) via cron (Linux/macOS), interactive-claude shaped with per-worker --model pins. Dedup-guarded. |
| /profile | Toggle always-on vs on-demand plugins. |  |
| /drift-fix | Bump drifted upstream pins via a PR. Use when the drift cadence reports a pin behind upstream. | Resolve upstream fork-drift end-to-end — run the drift guard, mechanically bump every auto-bumpable pin, open a PR, and land it on main once approved. The payload of the nightly drift-fix cadence. Step 1A first runs `scripts/himmel-update.sh` to catch THIS MACHINE up to what already landed on main — the staleness kind no `BEHIND` row can show — and step 2B confirms (a read, not a re-sync) that step 1A's advisory sweep already repaired the `mkt:*` marketplace rows the runbook used to ignore. Both are machine-local, produce no repo diff, and never open a PR. |
| /fork-resync | Rebase a carried fork onto upstream. Use when a forked dependency falls behind its upstream. | Re-sync a carried FORK onto a newer upstream base — rebase the fork's additive delta and audit that it is still additive. An operator-run invocation may continue on to push the fork and move the pin; the nightly fork-resync cadence runs unattended and STOPS after the audit — it never pushes and never moves the pin. |
| /upstream-file | File a verified finding upstream. | The report-upstream half of the fork-maintenance loop (the converge-to-vendor half is /fork-resync, its sibling). The dupe gate (search issues AND PRs, open AND closed, plus security advisories) runs FIRST — before any drafting, cloning, or building — since a competing PR burns tokens and maintainer goodwill. Every finding resolves to one of four filing forms — **issue** (fix needs maintainer judgment), **PR** (unambiguous fix + test), a drafted **private security advisory** (the operator chooses the channel, advisory or public issue and PR, and decides whether to submit; never auto-picked), **documented skip** (already covered by the repo's own automation) — plus two no-file outcomes (**dupe**, **already fixed at HEAD**) — plus a roster row on the tracking ticket. A mechanical leak grep runs on every commit message, title, body, and advisory draft before any push/create call. |
| /end-session-wiki-setup | Pick the vault the end-session-wiki hook writes to. | Configure which Obsidian vault the end-session-wiki hook captures sessions into — writes env.LUNA_VAULT_PATH into ~/.claude/settings.json (global) or the .claude/end-session-wiki.json vault or vault_path key (this repo only). |
| /stop | Halt a running /afk-shift. |  |

## Prompt / discovery

| Command | Description | Notes |
|---|---|---|
| /skill-find | Find the right skill or agent. Use when unsure which skill or agent fits a task. |  |
| /luna-backfill | Backfill old Claude transcripts into luna; costly. | Backfill old Claude session transcripts into the luna vault as structured session notes. TOKEN-INTENSIVE — warns before running and recommends --dry-run first. |
| /luna-ingest (obsidian-triage) | Use when saving GitHub repos or issues, or bitbucket.org repos, issues or PRs, as structured luna notes. | Chain-following triage for a github repo URL. |
| /telegram-clip (obsidian-triage) | Save Telegram text, links or forwards as general luna clips. Use when filing a Telegram message as a clip; feeding records go to grow-feed-log. | File a Telegram message (text / bare URL / forward) as a harvest-ready Web-Clipper-shaped clip note in the luna vault's Clippings/. |
| /roadmap-clips (obsidian-triage) | Use when the operator wants a cross-source roadmap from the luna vault — writes a 60-Maps/ note. Proposals only. | Aggregate actionable items across the luna vault (daily action items, _deferred.md backlog, synthesis proposals, promotion candidates, component inventory), cluster into a sequenced roadmap mapped to tools, dedup candidate tickets against open Jira, and write a 60-Maps/ roadmap note. Proposals only. |
| /luna-upgrade (obsidian-triage) | Use when checking or upgrading one luna-second-brain vault to the current himmel template. | Content-preserving upgrade of an existing luna-second-brain vault to the current himmel template (dry-run → confirm → apply, or --check to just report whether an upgrade is available). |
| /luna-upgrade-all (obsidian-triage) | Upgrade many luna-second-brain vaults to the current himmel template, dry-run first, per-vault confirm. Use when several vaults need the update. | Multi-vault upgrade sweep — discover all luna-second-brain vaults, dry-run-first, per-vault operator-confirmed apply, backup/restore safety net, and conflict-brainstorm on _CLAUDE.md conflicts. |

## Clipper pipeline (obsidian-triage plugin)

Four-stage pipeline over the luna vault's `Clippings/` inbox
(HARVEST → TRIAGE → SYNTHESIZE → ARCHIVE). Plugin-provided
(`marketplace/plugins/obsidian-triage/commands/`); full spec in that
plugin's `README.md`. `/luna-ingest` (under Prompt / discovery above) is
the github-repo ingest skill these dispatch to.

| Command | Description | Notes |
|---|---|---|
| /harvest-clips | Stage 1 — autonomous HARVEST pass: mark unharvested clips (`harvested_at:`), dispatch github URLs to `luna-ingest`, clip-body for the rest. Idempotent. |  |
| /ig-media-enrich | IG media rung (after ig-embed): download reel/carousel media via Scrapling (cookieless), local faster-whisper transcript for reels, copy carousel slides into Clippings/_media/ + agent-read slide digest via the mechanical --apply-digest applier. Lean-invoke. |  |
| /x-media-enrich | X/Twitter media rung (parity with ig-media-enrich): for X clips referencing video.twimg.com / pbs.twimg.com media with no media_enriched_at, download the tweet's video/GIF/images via Scrapling (cookieless), local faster-whisper transcript, first-frame screenshot for soundless GIF-like videos, copy images into Clippings/_media/ + agent-read slide digest via --apply-digest. --include-done drives the historical backfill. Lean-invoke. |  |
| /triage-clips | Stage 2 — autonomous triage: summarize, infer tags, suggest Related Notes, extract action items → daily note, annotate promotion candidate, mark `processed: true`. Idempotent. |  |
| /synthesize-clips | Stage 3 — cross-clip synthesis: find recurring patterns across processed clips, write proposal pages to `Clippings/_synthesis/` (proposals only, never restructures). |  |
| /archive-clips | Stage 4 — graduate fully-chained clips (harvested ∧ processed ∧ in-synthesis) to `Clippings/_done/<YYYY-MM>/`, rewrite inbound links (literal, boundary-safe), dedup by canonical URL, (re)generate `Clippings/_deferred.md`. |  |
| /synthesize-stubs | SYNTHESIZE stub mode — the generative path that compounds the evidence pool into early `status: stub` subject pages. |  |
| /deepen-subject | github source fan-out on promotion — fills the `## References` scaffold of a `deepen_pending: true` Tech subject page from its linked github sources. |  |
| /contra | CONTRA passes: ghost-self — past-you (notes older than the `--min-age` duration, default 6m; age from frontmatter `date:`, daily notes falling back to the `YYYY-MM-DD.md` filename) reacting to current-you with verbatim-quote guard; --bridge — one forced cross-domain analogy (max one bridge/day). Appends to today's daily note `## Thinking`. Lean-invoke only. |  |

**One-time backfill (not a stage):** `/migrate-clip-lifecycle <vault> [--dry-run | --apply [--month YYYY-MM] | --rollback <manifest>]` (obsidian-triage) — deterministic, reversible, resumable engine (`tools/migrate-clip-lifecycle.mjs`) that migrates the historical top-level `processed: true` clips into `Clippings/_evidence/`, stamping `evidence_kind:` and rewriting every inbound wikilink across SIX literal boundary forms (3 plain + 3 `.md`-suffixed, the silent-dangle guard). Folder-keyed idempotent; byte-identical rollback via the manifest. Run ONCE behind a mandatory staging gate — not a recurring pipeline stage.

**Companion (not a stage):** `/read-link <url>` (obsidian-triage) — vault-first link reader: read an already-harvested clip for a URL before any live fetch; enrich a thin clip, else live-fetch (fxtwitter / WebFetch / luna-ingest) as the last resort. Never Grok. UX inspired by eugeniughelbur/obsidian-second-brain's `/x-read` (clean-room, no vendored fork).

<!-- mem:d87dfc8833af -->
**Companion (not a stage):** `/watch-youtube <url> [--visual]` (obsidian-triage) — on-demand cookieless YouTube watch/summarize: Scrapling metadata + yt-dlp transcript, optional ffmpeg scene frames (`-fps_mode vfr`); no external API key. Use it instead of the vault plugin's `/youtube`.

## Plugin skills & ops (himmel-ops, obsidian-triage)

Skills shipped by vendored plugins. Most trigger on a symptom or a slash
alias rather than a bare command; rows are paraphrased one-liners. Source
is the plugin's `skills/<name>/SKILL.md` (or `commands/<name>.md` where a
slash alias exists).

| Skill / command | What it does |
|---|---|
| /minerva (himmel-ops) | Idea to reviewed spec and plan: grill, brainstorm, critic, spec, plan. Use when asked to design, build or stress-test an idea before code. |
| /fanout (himmel-ops) | Fan out N work items to the lane the invariant routing policy calls for (judgement/destructive → Fable; multi-step reasoning → Opus; well-specified implementation → Sonnet by default, never a dormant lane; scoped research → Sonnet; bulk mechanical → Haiku, never spawns further). `scripts/lanes/fanout-plan.mjs` validates every item against the LIVE roster (`scripts/lanes/resolve.mjs --json`) and refuses — no plan emitted — an unknown type, an unavailable or dormant lane, a bulk item requesting further spawn, or a destructive/irreversible item routed below judgement. Shows the plan, confirms before dispatching, enforces the context/why/done-looks-like + revision (`RETASK`) block + attestation-trailer brief shape. |
| /cloud-route (himmel-ops) | Classify tickets CLOUD-OK / LOCAL-NATIVE / HOOK-BYPASS / BLOCKED from touched files vs the trust list and `scripts/hooks/`, run-time needs, ask count (more than 3 is not cloud) and held files (open PRs plus a chief list); writes `cloud-brief-HIMMEL-<n>.md` from `docs/handover/cloud-brief-template.md` for each CLOUD-OK ticket, prints one `konsole --separate -e claude --cloud` launch line per brief (never launches) and logs every verdict to `cloud-route.jsonl` in the bucket. `scripts/lanes/cloud-route.mjs`. |
| /himmel-ops:himmel-update (himmel-ops) | Update this himmel checkout — six-item dependency chain (pull, marketplace, jira CLI dist, qmd fork, hermes, luna template) with per-item status + abort-on-first-failure, plus best-effort advisory steps (codex plugin re-sync, statusLine re-wire, plugin gap report, plugin-set reconcile, cadence/guardrail drift checks) and the machine-local catch-up steps (graphify pin sync, installed-marketplaces re-sync, qmd daemon-restart notice). Those catch-up steps exist because a merged pin bump reaches the REPO but not the MACHINE, and that staleness is invisible to `check-plugin-drift.sh` (for a `mode: base` entry the guard reads `synced_base`, which the drift-bump script moved with the pin, never the installed artifact); `--only <item>` re-runs a single step without the full chain. `himmelctl update` runs the same engine. autoUpdate does NOT deliver the checkout (git pull) or the core hooks/slash-commands — it only re-syncs installed plugins from the on-disk dir. A configured LUNA_VAULT_PATH is already refreshed by step 6 of this chain; use /luna-upgrade only for an explicit Luna-only run, /himmel-ops:himmel-update-all to update himmel and the vault together, and /luna-upgrade-all for several vaults. |
| /himmel-ops:himmel-update-all (himmel-ops) | Update himmel and the luna vault together. Update BOTH himmel (/himmel-ops:himmel-update) and the luna vault (/luna-upgrade) in one shot; `--check` dry-runs both. |
| stuck-playbook (himmel-ops) | Load-on-trigger guardrail-recovery escape-hatches — fires on a denial/friction symptom (auto-mode Bash/Jira write denied, hung permission prompt, missing attestation trailer). Surfaces escape-hatches kept out of the always-on root CLAUDE.md. |
| vm (himmel-ops) | Lean-invoke VM lifecycle + e2e runbook — front door to the central VM-control SDK (`scripts/lib/vmsdk.py`); covers up/down/snapshot/restore/baseline/clone/provision/e2e verbs, the engine pass + skill pass probes, and the `sync_repo`/`install_plugin`/`drive_claude` SDK primitives. |
| /memory-compound (himmel-ops) | Use when memory nears the first 200 lines or 25 KB, whichever comes first — compound it into qmd notes |
| test-audit (repo skill) | Authoring gate plus audit for low-value or coupled tests; invoke when writing, changing, reviewing or sweeping tests. Source: `.claude/skills/test-audit/SKILL.md`. |
| /unslop (repo skill) | Cut AI tells from any writing. Typed by the operator (`disable-model-invocation: true`). Source: `.claude/skills/unslop/SKILL.md`. |
| /no-comments (repo skill) | Run the `comment-sicko` agent and fix its findings. Typed by the operator. Source: `.claude/skills/no-comments/SKILL.md`. |
| /technical-writing (repo skill) | The docs, PR and commit writing standard. Typed by the operator. Source: `.claude/skills/technical-writing/SKILL.md`. |
| /writing-for-agents (repo skill) | Write or tighten CLAUDE.md, memory and skills. Typed by the operator. Source: `.claude/skills/writing-for-agents/SKILL.md`. |
| qmd (qmd) | Search indexed local Markdown notes and documentation with QMD. Model-invoked; the `qmd` plugin is in the base set. |
| domain-modeling (domain-modeling) | Sharpen the project domain model when the discussion is about codebase terminology or edits `docs/glossary.md`. Model-invoked; enabled in the `design` profile. |
| higgsfield-prompting (higgsfield-prompting) | General and per-model Higgsfield CLI prompting guide (Seedance, Kling, MAGI-2, HappyWan/Wan, Cinema Studio/Soul, Nano Banana, Veo, Grok, FLUX, Seedream). Model-invoked; enabled in `design-imagegen` and loaded on Antigravity and Codex design/creative profiles. |
| add-model (himmel-ops) | Lean-invoke. Adds, re-pins or retires a model across the model list, price table, lanes, launchers, prompting guidance and docs, with the suites that verify it. |
| effort-assess (himmel-ops) | PILOT. Reference-class estimate for one ticket (median, sigma, mean, P80, P30..P70 band, alternatives) that refuses an estimate failing the DoD checklist, plus a version mode (Fenton-Wilkinson P80/P90 with a seeded Monte Carlo cross-check). All numbers in `effort-model.json`. |
| release-manager (himmel-ops) | For the release-manager session only. Rules every placement request into a release (INTAKE, REVERSION, DISCHARGE) through `jira release`, and writes STATUS, BURN-DOWN and READY reports. No count gates. |
| pr-check (himmel-ops) | Runs himmel's CR review on the current branch from an adopted repo's session, where the project command `/pr-check` is not loaded. Reads the runbook through `HIMMEL_REPO`; with no CR marker on the adopter lane it reviews against `origin/<base>`, and on the default branch step 0 still refuses. |
| ticket-standard (himmel-ops) | Lean-invoke. Checks a ticket draft for Impact, What, Why, Plan, DoD, Proof and Agent detail; a Task, Story or Bug that fails is refused and parked in an intake queue, Epic, Subtask and a missing Sector only warn. |
| docs-reviewer (himmel-ops) | Lean-invoke, opus medium. Reviews a docs PR or diff against the operator's own past docs remarks (the `remarks.tsv` table, verbatim quotes), lists the code changes each finding implies, and records a new remark as a candidate row, active after one confirmation. The judge runs it once at the READY head and holds the answer to 3 KB with `fit_answer.py`. `docs_remarks.py harvest` drafts candidate rows from recorded remarks; `scope` is the lint job's advisory step. |
| bus (himmel-bus) | Protocol card for himmel-bus messages: `send(to, b, re=n)` / `read(n)`, the `bus #n from <name>:` vs `bus #n data from <name>:` trust split, the 1500-byte ruling cap, and `bus wait` for holding. Bus wiring grants the MCP server and its tool permissions only; the skill itself loads when the himmel-bus@himmel plugin is enabled separately. |
| vault-lint (obsidian-triage) | Filesystem-only, report-only vault health lint — a single deterministic Python pass that converges on large PARA vaults (orphans, broken wikilinks, audit). Vault-agnostic. |
| luna-vitals-extract (obsidian-triage) | Backfill salus health series for one vault time-bucket — extracts (date, metric, value) tuples via the luna-vitals CLI + an LLM prose pass, writing one per-bucket review artifact. Single-writer; never writes 50-Vitals/ directly. |
| /grow-feed-log (obsidian-triage) | Record grow-tent feeding, watering or nutrient-label details from Telegram in the feeding log. Use when a message reports a feed, a watering or a nutrient label. |

The long skills above (`vm`, `memory-compound`, `luna-ingest`) keep a short core `SKILL.md` and load their detail on demand from a `references/` directory next to it (`obsidian-triage/references/luna-ingest/` for `luna-ingest`). The `memory-compound` references cover the inventory, propagation review, qmd gate, lost-line gate (restore conflicts and the explained-drops file), prompt-cache cost, monthly nudge, lesson provenance and the `known-wrong` correction-ledger format.

## Utility

| Command | Description | Notes |
|---|---|---|
| /quiet-run | Run a noisy command quietly. Use when a test or build floods the context with output. |  |
| /lanes | List the model lanes this machine can use; not live workers. Use when choosing a dispatch lane. | Print the delegation/critic/bulk lanes actually available on THIS machine (availability-aware, derived from scripts/lanes/lanes.json + machine state; the invariant delegation policy stays in CLAUDE.md). |
| /himmel-doctor (himmel-ops) | Diagnose common harness health problems (stale guardrail-hook node path, shadowed claude-obsidian, dirty single-writer luna vault, bitbucket-vs-gh, handover-registry gaps, PATH-fragile bare-interpreter MCP servers); severity-grouped report; `--fix` re-bakes the guardrail node wiring; `--file-issue` files ONE consolidated public GitHub issue. |  |
| /himmel-report (himmel-ops) | Report a wrong refusal or review point: a redacted issue draft (sent only on your yes) plus a local lesson. | Drafts for the himmel issue tracker, lessons in your own known-findings. Counts feed `friction.py` as user-reported over-deny; see `docs/evals/user-reports.md`. |
| /graph-publish | Publish the live graphify graph to graph-data. | Publish the station's live graphify graph to the graph-data branch by running graph-cadence.sh (no model call when the live graph is newer than the branch and carries a semantic layer); a repo that still tracks graphify-out/graph.json commits + opens/refreshes a PR instead. |
| /graph-refresh | Rebuild the luna or himmel graphify graph. | One-shot operator refresh of the luna and/or himmel graphify graphs — fires refresh-graph-map.sh per corpus serially with the cadence's argument sets. |
| /prose-audit | Find prose to turn into script calls. Use when a rule keeps drifting and may need a hook. | Find mechanical prose in commands and skills that should be a script call, ranked by candidate size for inspection — flags files over a size threshold with a high fenced-code ratio; the session judges only the flagged set. |
| /plugin-eval | Run `claude plugin eval` on one suite. | Runs exactly one eval suite for one plugin — never "all suites", never CI/cadence-wired. Usage-preflights via `scripts/plugin-eval-preflight.sh` and checks the `claude` version floor (2.1.269) before shelling out; resolves the narrowest per-suite `--allow-tools` grant (this subcommand has no `--permission-mode` flag). |
