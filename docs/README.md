# himmel docs

Map of the `docs/` tree. New here? Start at **[getting-started.md](getting-started.md)**.

## Start here

- [why-himmel.md](why-himmel.md) — the case for the harness: the five failure modes it exists for, the evidence, and what it costs you.
- [adoption-trail.html](adoption-trail.html) — the adoption trail's main page, opened in a browser: what himmel is, what it installs and where, and how to undo it. [adoption-trail-levels.html](adoption-trail-levels.html) is the trail itself, a practice climb and then each level with what it turns on, what it changes and how to turn it off; [adoption-trail-questions.html](adoption-trail-questions.html) holds the questions and the words it uses. Public URL: https://yotamleo-org.github.io/Himmel/adoption-trail.html ([how the site is published](#publishing-these-docs-github-pages))
- [system-design.md](system-design.md) — the narrative design document: goals, the parts, one ticket's flow from file to merge, the trust and safety model, and the trade-offs behind the key decisions.
- [architecture.md](architecture.md) — five diagrams: the enforcement layers, the handover system, the fleet/chief model, the Jira seam, the observability chain.
- [getting-started.md](getting-started.md) — clone to your first PR-gated loop in ~15 minutes.
- [daily-loop.md](daily-loop.md) — one full loop (worktree → PR → merge → clean → handover), with every hook and gate explained where it fires.
- [configuration.md](configuration.md) — the canonical configuration + control-surface reference: the chains (mermaid), every gate classified HARD / auth-gated / warn-only, every knob by surface, and the off-switches. Pairs with [.env.example](../.env.example), the per-key flag map.
- [ui.md](ui.md) — the UI surfaces: the `himmelctl ui` config UI, the chief's board, and the roadmap tracker; what each is, how to start it, where it opens.
- [evals/README.md](evals/README.md) — what the review panel catches, how often it is right, and what caching saves (generated); with [evals/review-panel.md](evals/review-panel.md), [evals/prompt-cache.md](evals/prompt-cache.md) and [evals/user-reports.md](evals/user-reports.md).

## Guides

- [guide/how-a-change-ships.html](guide/how-a-change-ships.html) — how a change moves from plan to merge, and the checks at each step.
- [guide/dev-graph.html](guide/dev-graph.html) — the development graph: chief, workers, judges, gates and the decisions between them.
- [guide/installer-journey.html](guide/installer-journey.html) — every installer question, what you see, and what each answer changes.
- [guide/loops-and-graphs.html](guide/loops-and-graphs.html) — how himmel's loops run, what its graphs show, and what each setting changes.
- [guide/second-model-review.md](guide/second-model-review.md) — what reviews a change, what a finding can stop, and how to answer one.

## Setup

- [setup/new-machine.md](setup/new-machine.md) — fresh-machine setup: required tools + per-platform (Linux / macOS) install.
- [setup/remote-setup.md](setup/remote-setup.md) — set up the remote pieces from one page, one helper command per part: the main bot now, away launches, the sudo bot and bot-to-bot later.
- [setup/install.md](setup/install.md) — install himmel into an existing repo with `himmelctl`: scopes, install profiles, and the adaptation checklist.
- [setup/migrating.md](setup/migrating.md) — converge an older himmel install (old `adopt.sh`, hand-wired, or a pre-`himmelctl` station) onto the current installer.
- [setup/updating.md](setup/updating.md) — update the harness (`/himmel-ops:himmel-update`) and upgrade luna vaults (`/luna-upgrade`); also points to the symmetric `scripts/uninstall.sh` teardown.
- [setup/global-claude-md.md](setup/global-claude-md.md) — Claude Code global config (`~/.claude/`).
- [setup/vms.md](setup/vms.md) — VM-based dev machines for cross-platform testing.
- [setup/rtk-md.md](setup/rtk-md.md) — the rtk token-cost proxy.
- [setup/profiles/README.md](setup/profiles/README.md) — the install profiles and the shipped `*.install-profile.json` files.
- [setup/footprint.md](setup/footprint.md) — every file, hook and setting a starter install writes, and what `uninstall` does with it.
- [setup/vm-mode.md](setup/vm-mode.md) — `vm.mode`: how "VM proof first" is satisfied.
- [setup/cloud-environment.md](setup/cloud-environment.md) — from nothing to a working `claude --cloud` session.
- [setup/operator-profile-tbd-delta.md](setup/operator-profile-tbd-delta.md) — what the operator's reference machine runs beyond a fresh install.
- [setup/user-scope-claude-md-template.md](setup/user-scope-claude-md-template.md) — the working-principles block `adopt.sh` appends to `~/.claude/CLAUDE.md`.

## Daily use & reference

- [glossary.md](glossary.md) — the one definition site for the handover vocabulary: chief, judge, relay, worker, dependency chain, parallel wave, arming, manual override.
- [commands-catalog.md](commands-catalog.md) — every project-local slash command.
- [tooling-catalog.md](tooling-catalog.md) — every tool, script, and plugin in active use.
- [himmelctl.md](himmelctl.md) — every `himmelctl` verb (install, status, ensure, update, uninstall, scope, profile, config, deps, gaps, trust, approve/deny, report, ui, `--version --all`) with its exit codes.
- [troubleshooting.md](troubleshooting.md) — each message a starter install can show, why it appears, and the fix.
- [cadences.md](cadences.md) — every recurring job you can arm: what it does, when the wizard offers it, how to arm, status and disarm it.
- [launchers.md](launchers.md) — the `claude-codex`, `claude-openrouter` and `claude-deepseek` launchers, their gates and exit codes.
- [himmel-bus.md](himmel-bus.md) — **early.** The local session-to-session message bus: CLI, MCP tools, identity, delivery guarantees.
- [jarvis-subsystems.md](jarvis-subsystems.md) — adopter usage map of the optional agentic-OS subsystems (the surface, the fleet, quota-gauge, statusline).
- [operator-conventions.md](operator-conventions.md) — durable operator working-habits.
- [contributing.md](contributing.md) — the contribution workflow.
- [token-economy.md](token-economy.md) — per-boundary token-optimizer policy: who owns which token cost and where it's paid.

## How enforcement works (internals)

- [internals/enforcement.md](internals/enforcement.md) — every hook, the pre-commit/pre-push gates, the guardrail matrix, and Claude-invocation billing.
- [internals/handover-system.md](internals/handover-system.md) — the full cross-session handover system + user-slug resolution.
- [internals/jira-plugin.md](internals/jira-plugin.md) — the local Jira CLI ↔ Atlassian MCP op mapping.
- [internals/stuck-playbook.md](internals/stuck-playbook.md) — guardrail-recovery escape hatches.
- [handover/afk-mode.md](handover/afk-mode.md) — the unattended overnight pipeline (11 phases, attestation, block criteria).
- [handover/running-a-chief.md](handover/running-a-chief.md) — starting and handing over a chief with `/chief new|next`; the chief + worker-brief templates.
- [team.md](team.md) — Meet the team: one card per role (chief, workers, reviewers, judge, release manager), generated from the role definitions.
- [internals/context-architecture.md](internals/context-architecture.md) — the lean-surface doctrine: where knowledge lives (layering model, the nesting trap, memory-as-map).
- [internals/harness-compat.md](internals/harness-compat.md) — running himmel under Codex / other harnesses: the compatibility matrix + per-feature port/guard/accept decisions.
- [internals/environment-gotchas.md](internals/environment-gotchas.md) — git-worktree / scheduler / Bash-tool / content-filter environment traps.
- [internals/egress-matrix.md](internals/egress-matrix.md) — the data-egress policy (owned corpus × provider × purpose) enforced by `scripts/guardrails/egress-matrix.json`.
- [internals/lesson-audit.md](internals/lesson-audit.md) · [internals/lesson-provenance.md](internals/lesson-provenance.md) — the self-evolving lessons-loop precision gate + provenance schema.
- [internals/claude-md-detail.md](internals/claude-md-detail.md) — the full wording of every rule root `CLAUDE.md` carries condensed.
- [internals/code-comments.md](internals/code-comments.md) — code comments and accepted ceilings.
- [internals/lane-calibration.md](internals/lane-calibration.md) — lane tiers, effort and cost.
- [internals/retask-channel.md](internals/retask-channel.md) — the RETASK channel: authenticated re-tasking of live subagents.

## Orchestration & lanes

- [orchestration-patterns.md](orchestration-patterns.md) — coordination doctrine for fan-outs, verify loops, and overnight shifts.
- [internals/ci-orchestrator.md](internals/ci-orchestrator.md) — the queue/scheduling layer over himmel's scarce CI compute.
- [internals/ci-image.md](internals/ci-image.md) — the prebuilt GHCR CI tooling image: contents, build, how ci.yml uses it.
- [internals/ci-merge-flow.md](internals/ci-merge-flow.md) — the CI and merge flow: no update-branch, a red main, quarantine, when a branch merges main in.
- [internals/lane-parity.md](internals/lane-parity.md) — the living compatibility index across delegation lanes.
- [internals/validation-gates.md](internals/validation-gates.md) — placement doctrine for validation/quality gates across workflows.
- [internals/worker-spawn-matrix.md](internals/worker-spawn-matrix.md) — native Hermes subagents vs. external lane workers.

## Integrations

- [jira-projects.md](jira-projects.md) — Jira project setup + conventions.
- [telegram-bridge.md](telegram-bridge.md) · [internals/telegram-bridge.md](internals/telegram-bridge.md) — the Telegram bridge.
- [hermes-runbook.md](hermes-runbook.md) — the hermes CR-critic lane and the alpha `himmel_agent` main tier.
- [luna/README.md](luna/README.md) — the luna companion second-brain vault guides (incl. [end-session-wiki](luna/end-session-wiki.md) + its [schema](luna/end-session-wiki-schema.md), [pr-lane-guard](luna/pr-lane-guard.md), [compounding](luna/compounding.md), [google-health-connector-setup](luna/google-health-connector-setup.md)).

## Setup (continued)

- [setup/cli-proxy-lane.md](setup/cli-proxy-lane.md) — the `cc-codex` CLIProxyAPI lane per-host bring-up checksheet.
- [setup/codex.md](setup/codex.md) — running himmel under OpenAI Codex (`codex-cli`): step-by-step setup.

## Process, security & audits

- [security-review.md](security-review.md) — the security-review playbook.
- [security/npm-policy.md](security/npm-policy.md) · [security/python-policy.md](security/python-policy.md) — supply-chain hygiene policy.
- [tool-adoption/rubric.md](tool-adoption/rubric.md) — the decision method every community-tool eval runs through.
- [tool-adoption/registry.md](tool-adoption/registry.md) — every evaluated tool, recorded.
- [tool-adoption/telemetry.md](tool-adoption/telemetry.md) — adoption-outcome telemetry for the registry.
- [tool-adoption/lane-adoption-playbook.md](tool-adoption/lane-adoption-playbook.md) — how a model lane is adopted (the rubric's sibling for lanes).
- [tool-adoption/per-profile-tool-evals.md](tool-adoption/per-profile-tool-evals.md) — reading tool usage per launch profile.
- [tool-adoption/humanizer.md](tool-adoption/humanizer.md) · [tool-adoption/pstack-integration.md](tool-adoption/pstack-integration.md) · [tool-adoption/pstack-principles-digest.md](tool-adoption/pstack-principles-digest.md) — single-tool evals and integration maps.
- [release/versioning-scheme.md](release/versioning-scheme.md) · [release/changelog-shape.md](release/changelog-shape.md) · [release/follow-up-triage.md](release/follow-up-triage.md) · [release/version-review.md](release/version-review.md) — how versions are named, noted, triaged and reviewed; per-release notes are `release/v<X.Y.Z>-notes.md`.
- [migration/renamed-identifiers.md](migration/renamed-identifiers.md) — old and new names from the identifier rename, while the old names remain in use.
- [license-audit.md](license-audit.md) — the license audit.
- [third-party-licenses.md](third-party-licenses.md) — the third-party license audit of direct npm dependencies.
- [credits.md](credits.md) — sources, authors, licences and pins for shipped plugins, skill families and registered forks.

## Publishing these docs (GitHub Pages)

The public repo serves a built docs site at `https://yotamleo-org.github.io/Himmel/`
(sidebar, search, readable pages). Raw files stay at their old paths, for
example `/Himmel/setup/install.md` and `/Himmel/setup/settings-template.json`,
and `/Himmel/adoption-trail.html` is unchanged.

- **Source.** `site/` is the Starlight workspace and `docs/` is its content.
  `.github/workflows/pages.yml` runs `npm ci` and `npm run build` in `site/`,
  uploads `site/dist` and deploys it. It runs once a day (cron `17 3 * * *`,
  03:17 UTC) and on demand with `gh workflow run pages.yml`; a push that
  changes `docs/**` does not redeploy, so the change goes live at the next
  daily run or on the manual command. `site/allowlist.txt` lists the pages and
  `site/astro.config.mjs` holds the sidebar; a page in `docs/` that is on
  neither list is not on the site. `docs/.nojekyll` stays so a plain static
  serve of `docs/` matches the raw files.
- **Preview locally.** `bash scripts/docs-site/serve.sh` builds the site and
  serves it at `http://127.0.0.1:4321/Himmel/`. The raw files alone:
  `python3 -m http.server 8000 --directory docs`.
- **Check before you merge.** `bash scripts/docs-site/test-site-build.sh`
  builds the site and checks titles, links (a broken link fails the build),
  search and the raw files. `bash scripts/docs/test-adoption-trail.sh`
  resolves every link on the trail page and pins the claims that have drifted
  before (cadence count, lanes menu, plugin provenance) to the tree.
- **Check after.** Once the `Pages` run succeeds,
  `curl -s https://yotamleo-org.github.io/Himmel/adoption-trail.html | cmp - docs/adoption-trail.html`
  prints nothing when the live page matches your checkout.

## Historical / working records (not a navigation target)

`patches/` (dated point-fix logs) holds dated, single-purpose artifacts kept
for provenance rather than day-to-day reference. Browse the directory rather
than looking for an index here.

---

Working as an LLM in this repo? The machine-readable map is [`../llms.txt`](../llms.txt).
