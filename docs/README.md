# himmel docs

Map of the main pages under `docs/`. New here? Start at **[getting-started.md](getting-started.md)**.

## Start here

- [why-himmel.md](why-himmel.md) — the case for the harness: the five failure modes it exists for, the evidence, and what it costs you.
- [adoption-trail.html](adoption-trail.html) — the adoption trail's main page, opened in a browser: what himmel is, what it installs and where, and how to undo it. [adoption-trail-levels.html](adoption-trail-levels.html) is the trail itself, a practice climb and then each level with what it turns on, what it changes and how to turn it off; [adoption-trail-questions.html](adoption-trail-questions.html) holds the questions and the words it uses. Public URL: https://yotamleo-org.github.io/Himmel/adoption-trail.html ([how the site is published](#publishing-these-docs-github-pages))
- [system-design.md](system-design.md) — the narrative design document: goals, the parts, one ticket's flow from file to merge, the trust and safety model, and the trade-offs behind the key decisions.
- [architecture.md](architecture.md) — five diagrams: the enforcement layers, the handover system, the chief and its workers, how the Jira CLI plugs in, the metrics pipeline.
- [getting-started.md](getting-started.md) — first steps in five phases: paste one prompt, choose, see a check refuse, make a first change with a cross-family code review, go on.
- [daily-loop.md](daily-loop.md) — one full loop (worktree → PR → merge → clean → handover), with every hook and gate explained where it fires.
- [configuration.md](configuration.md) — the canonical configuration + control-surface reference: the chains (mermaid), every gate classified HARD / auth-gated / warn-only, every knob by surface, and the off-switches. Pairs with [.env.example](../.env.example), the per-key flag map.
- [ui.md](ui.md) — the UI surfaces: the `himmelctl ui` config UI, the chief's board, and the roadmap tracker; what each is, how to start it, where it opens.
- [evals/README.md](evals/README.md) — what the review panel catches, how often it is right, and what caching saves (generated); with [evals/review-panel.md](evals/review-panel.md), [evals/reader.md](evals/reader.md) (how many planted faults one reader finds) and [evals/user-reports.md](evals/user-reports.md).

## Guides

- [guide/how-a-change-ships.html](guide/how-a-change-ships.html) — how a change moves from plan to merge, and the checks at each step.
- [guide/installer-journey.html](guide/installer-journey.html) — every installer question, what you see, and what each answer changes.
- [guide/loops-and-graphs.html](guide/loops-and-graphs.html) — how himmel's loops run, what its graphs show, and what each setting changes.
- [guide/lead-and-worker.md](guide/lead-and-worker.md) — one agent leads, others work: how to start, with any agent in T3 Code.
- [guide/quality-gate.md](guide/quality-gate.md) — your project's own lint, tests and secret scan for each change, and how to set them up.
- [guide/second-model-review.md](guide/second-model-review.md) — what reviews a change, what a finding can stop, and how to answer one.

## Setup

- [setup/new-machine.md](setup/new-machine.md) — fresh-machine setup: required tools + per-platform (Linux / macOS) install.
- [setup/remote-setup.md](setup/remote-setup.md) — set up the remote pieces from one page, one part at a time: the main bot, and the optional sudo bot.
- [setup/install.md](setup/install.md) — install himmel into an existing repo with `himmelctl`: scopes, install profiles, and the adaptation checklist.
- [setup/migrating.md](setup/migrating.md) — converge an older himmel install (old `adopt.sh`, hand-wired, or a pre-`himmelctl` station) onto the current installer.
- [setup/update.md](setup/update.md) — bring himmel up to date: the clone first, then the copies in each project.
- [setup/uninstall.md](setup/uninstall.md) — remove himmel from your computer: the commands, what stays, and how to remove the rest.
- [setup/updating.md](setup/updating.md) — update the harness (`/himmel-ops:himmel-update`) and upgrade luna vaults (`/luna-upgrade`); also points to the symmetric `scripts/uninstall.sh` teardown.
- [setup/global-claude-md.md](setup/global-claude-md.md) — Claude Code global config (`~/.claude/`).
- [setup/vms.md](setup/vms.md) — the machines himmel runs on (stations), the test VMs, and the registry that lists the VMs.
- [setup/profiles/README.md](setup/profiles/README.md) — the install profiles and the shipped `*.install-profile.json` files.
- [setup/footprint.md](setup/footprint.md) — every file, hook and setting a starter install writes, and what `uninstall` does with it.
- [setup/vm-mode.md](setup/vm-mode.md) — `vm.mode`: how "VM proof first" is satisfied.
- [setup/user-scope-claude-md-template.md](setup/user-scope-claude-md-template.md) — the optional Claude, Codex and Gemini working principles you copy into your own rule file.

## Daily use & reference

- [state-recovery.md](state-recovery.md) — recover the state database through migration 004.
- [glossary.md](glossary.md) — the one definition site for the handover vocabulary: the words for sessions that run other sessions and hand work on, such as chief, worker and judge.
- [commands-catalog.md](commands-catalog.md) — every project-local slash command.
- [tooling-catalog.md](tooling-catalog.md) — every tool, script, and plugin in active use.
- [profiles.md](profiles.md) — profiles explained: which ready-made kind of session fits which job, how to start one, and what you can change.
- [profiles-catalog.md](profiles-catalog.md) — every install, launch, agent, route and Antigravity profile, with its launch line. Browse it with `scripts/lanes/profiles.sh`; regenerate it with `scripts/docs/gen-profiles-catalog.sh`.
- [profiles-matrix.md](profiles-matrix.md) — which launch profile runs on Antigravity and Codex, and why; generated by `scripts/lanes/profile-matrix.mjs --write`.
- [skill-scan.md](skill-scan.md) — run a SkillSpector security scan on your project skills with `himmelctl skill-scan`.
- [config-settings.md](config-settings.md) — every setting of `himmelctl config`: what it does, its values, its default and where it is stored; its tables are made by `scripts/docs/gen-config-settings-page.mjs`.
- [himmelctl.md](himmelctl.md) — the everyday `himmelctl` commands, such as install, status, update and uninstall, with their exit codes.
- [troubleshooting.md](troubleshooting.md) — something is wrong: three steps, then the messages himmel can show, why they appear, and what to do.
- [cadences.md](cadences.md) — every recurring job you can schedule: what it does, when the wizard offers it, how to schedule it, read its status and remove it.
- [launchers.md](launchers.md) — the `claude-openrouter` and `claude-deepseek` launchers, their gates and exit codes.
- [jarvis-subsystems.md](jarvis-subsystems.md) — adopter usage map of the optional agentic-OS subsystems (the web pages, a chief with its workers, the usage gauge, the status line).
- [operator-conventions.md](operator-conventions.md) — durable operator working-habits.
- [contributing.md](contributing.md) — the contribution workflow.
- [token-economy.md](token-economy.md) — per-boundary token-optimizer policy: who owns which token cost and where it's paid.

## How enforcement works (internals)

- [what-holds-for-your-agent.md](what-holds-for-your-agent.md) — which checks hold in your own project with Claude, Codex, Gemini and Grok; its table is made by `scripts/docs/gen-checks-pages.mjs`.
- [every-guardrail.md](every-guardrail.md) — one card per guardrail: what it does, an example, what to do when it stops you, and how to switch it; its table and cards are made by `scripts/docs/gen-checks-pages.mjs`.
- [internals/enforcement.md](internals/enforcement.md) — every hook, the pre-commit/pre-push gates, the guardrail matrix, and Claude-invocation billing.
- [internals/handover-system.md](internals/handover-system.md) — the full cross-session handover system + user-slug resolution.
- [internals/jira-plugin.md](internals/jira-plugin.md) — the local Jira CLI ↔ Atlassian MCP op mapping.
- [internals/stuck-playbook.md](internals/stuck-playbook.md) — guardrail-recovery escape hatches.
- [handover/afk-mode.md](handover/afk-mode.md) — the unattended AFK shift (11 phases, attestation, block criteria).
- [handover/running-a-chief.md](handover/running-a-chief.md) — starting and handing over a chief with `/chief new|next`; the chief + worker-brief templates.
- [team.md](team.md) — Meet the team: one card per role (chief, workers, reviewers, judge, release manager), generated from the role definitions.
- [internals/context-architecture.md](internals/context-architecture.md) — the lean-surface doctrine: where knowledge lives (layering model, the nesting trap, memory-as-map).
- [internals/harness-compat.md](internals/harness-compat.md) — running himmel under Codex / other harnesses: the compatibility matrix + per-feature port/guard/accept decisions.
- [internals/page-design.md](internals/page-design.md) — how a page that explains something looks: layout, type, colours, boxes and lines, with an example page to copy.
- [internals/environment-gotchas.md](internals/environment-gotchas.md) — git-worktree / scheduler / Bash-tool / content-filter environment traps.
- [internals/egress-matrix.md](internals/egress-matrix.md) — the data-egress policy (owned corpus × provider × purpose) enforced by `scripts/guardrails/egress-matrix.json`.
- [internals/lesson-audit.md](internals/lesson-audit.md) · [internals/lesson-provenance.md](internals/lesson-provenance.md) — the self-evolving lessons-loop precision gate + provenance schema.
- [internals/claude-md-detail.md](internals/claude-md-detail.md) — the full wording of every rule root `CLAUDE.md` carries condensed.
- [internals/code-comments.md](internals/code-comments.md) — code comments and accepted ceilings.
- [internals/lane-calibration.md](internals/lane-calibration.md) — lane tiers, effort and cost.
- [internals/retask-channel.md](internals/retask-channel.md) — how a running subagent gets new instructions it can trust.

## Orchestration & lanes

- [orchestration-patterns.md](orchestration-patterns.md) — coordination doctrine for fan-outs, verify loops, and AFK shifts.
- [internals/ci-image.md](internals/ci-image.md) — the prebuilt GHCR CI tooling image: contents, build, how ci.yml uses it.
- [internals/ci-merge-flow.md](internals/ci-merge-flow.md) — the CI and merge flow: no update-branch, a red main, quarantine, when a branch merges main in.
- [internals/lane-parity.md](internals/lane-parity.md) — the living compatibility index across delegation lanes.
- [internals/validation-gates.md](internals/validation-gates.md) — placement doctrine for validation/quality gates across workflows.
- [internals/worker-spawn-matrix.md](internals/worker-spawn-matrix.md) — how each external lane worker is started, fenced and supervised.

## Integrations

- [telegram-bridge.md](telegram-bridge.md) · [internals/telegram-bridge.md](internals/telegram-bridge.md) — the Telegram bridge.
- [luna/README.md](luna/README.md) — the luna companion second-brain vault guides (incl. [end-session-wiki](luna/end-session-wiki.md) + its [schema](luna/end-session-wiki-schema.md), [pr-lane-guard](luna/pr-lane-guard.md), [compounding](luna/compounding.md), [google-health-connector-setup](luna/google-health-connector-setup.md)).

## Setup (continued)

- [setup/codex.md](setup/codex.md) — running himmel under OpenAI Codex (`codex-cli`): step-by-step setup.

## Process, security & audits

- [security-review.md](security-review.md) — the security-review playbook.
- [security/npm-policy.md](security/npm-policy.md) · [security/python-policy.md](security/python-policy.md) — supply-chain hygiene policy.
- [tool-adoption/rubric.md](tool-adoption/rubric.md) — the decision method every community-tool eval runs through.
- [tool-adoption/lane-adoption-playbook.md](tool-adoption/lane-adoption-playbook.md) — how a model lane is adopted (the rubric's sibling for lanes).
- [tool-adoption/package-onboarding-playbook.md](tool-adoption/package-onboarding-playbook.md) — the repo path an adopted skill, plugin or package takes (pin, profiles, catalogs, checks).
- [tool-adoption/pstack-integration.md](tool-adoption/pstack-integration.md) · [tool-adoption/pstack-principles-digest.md](tool-adoption/pstack-principles-digest.md) — integration maps.
- [release/versioning-scheme.md](release/versioning-scheme.md) · [release/changelog-shape.md](release/changelog-shape.md) · [release/follow-up-triage.md](release/follow-up-triage.md) · [release/version-review.md](release/version-review.md) — how versions are named, noted, triaged and reviewed; per-release notes are `release/v<X.Y.Z>-notes.md`.
- [migration/renamed-identifiers.md](migration/renamed-identifiers.md) — old and new names from the identifier rename, while the old names remain in use.
- [credits.md](credits.md) — sources, authors, licences and pins for shipped plugins, skill families and registered forks.

## Publishing these docs (GitHub Pages)

The public repo serves a built docs site at `https://yotamleo-org.github.io/Himmel/`
(sidebar, search, readable pages). Raw files stay at their old paths, for
example `/Himmel/setup/install.md` and `/Himmel/setup/settings-template.json`,
and `/Himmel/adoption-trail.html` is unchanged.

- **Source.** `site/` is the Starlight workspace and `docs/` is its content.
  `.github/workflows/pages.yml` builds and deploys it once a day (03:17 UTC)
  and on demand with `gh workflow run pages.yml`; a push that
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

---

Working as an LLM in this repo? The machine-readable map is [`../llms.txt`](../llms.txt).
