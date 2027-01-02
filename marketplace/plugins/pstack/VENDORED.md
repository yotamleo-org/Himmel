# Vendored files in pstack@himmel

Inventory for pstack@himmel (re-pin and full formal-skill vendor
and re-vendor; 72 h release-age gate waived
for pstack only by operator decision 1083). Source: `cursor/plugins`, path
`pstack/`, pinned at `0b46ec399d55f2829e88822998f53b84944837d3` (pstack 0.15.46), MIT,
(c) 2026 Lauren Tan. Never installed from the `michael-denyer/pstack-claude`
fork or as the whole `cursor-plugins` pstack plugin.

Every `SKILL.md` adds one HTML-comment line below its frontmatter naming source,
sha and deviations. All thirteen retain upstream's `disable-model-invocation: true`.
Reframe is absent at the original pin; its file alone is pinned at
`ee0b0d82edfc0b352f78943a4703b7866d0f98e6` (same MIT license). Its source
directory contains only SKILL.md. The per-file pin in vendor-hashes.json
overrides the default pin without re-vendoring the unrelated statechart tree.
The new statechart tree is included in full, including scripts, references,
upstream tests and fixtures. Java/TLC are optional prerequisites: once the
runtime revision is validated, routine trusted checks may run on the station host
for a small finite model bounded by `timeout`, and isolation (a VM)
is for an unvalidated or changed runtime, untrusted executable views, and
destructive real-code replay. himmel's `scripts/machine-setup/setup-statechart.sh`
owns installation and the skill stays check-only. No profile activation is part
of this plugin update.

## Inventory and every deviation

Paths below are relative to this directory; upstream paths are relative to
`cursor/plugins` at the pin. The header addition above applies to every skill.

| path | upstream path | deviation beyond the header |
|---|---|---|
| `skills/*/SKILL.md` (nine other skills) | `pstack/skills/*/SKILL.md` | the provenance header line drops the himmel ticket key that preceded `Deviations:` |
| `skills/arena/SKILL.md` | `pstack/skills/arena/SKILL.md` | runners and judge come from `scripts/lanes/route.mjs` instead of fixed model names; the judge is from a family without a candidate where one can be started; references to unshipped skills replaced by standalone sentences; no `/tmp` path; task, facts and definition of done are the same for every candidate, the wrapper around them is fitted to the model |
| `skills/correct/SKILL.md` | `pstack/skills/correct/SKILL.md` | description narrowed to explicit or adjudicated use; existing known-findings class and prior real evidence for review routing; ticket/worktree scope; proof on historical ordinary mistake and valid control (benign defensive invariant for security); exceptions use approved ceilings ledger; retire catalog entry only after structural CI/local proof, no direct agent instruction table edits |
| `skills/reframe/SKILL.md` | `pstack/skills/reframe/SKILL.md` | added paragraph: respect the canonical glossary and leave materially different goal choices to the operator; intake produces a draft, not a ticket write or implementation |
| `skills/sharpen/SKILL.md` | `pstack/skills/sharpen/SKILL.md` | added paragraph preserving approved scope, proposing rather than running experiments during refinement, keeping product choices with the operator and stopping once the draft has methods and proof |
| `skills/blast-radius/SKILL.md` | `pstack/skills/blast-radius/SKILL.md` | references to how, why, arena and unslop replaced by standalone sentences; the arena alternative names himmel-ops:fanout |
| `skills/create-verification-skill/SKILL.md` | `pstack/skills/create-verification-skill/SKILL.md` | `.cursor/skills/` paths are `.claude/skills/` |
| `skills/create-verification-skill/references/**` | `pstack/skills/create-verification-skill/references/**` | `feature-map-example/search.md` Proof bullet reruns the title-match query before capturing; every other reference file verbatim |
| `skills/maintain-verification-skill/SKILL.md` | `pstack/skills/maintain-verification-skill/SKILL.md` | `.cursor/skills/` path is `.claude/skills/` |
| `skills/benchmark-checklist/SKILL.md` | `pstack/skills/benchmark-checklist/SKILL.md` | none |
| `skills/principle-explain-the-number/SKILL.md` | `pstack/skills/principle-explain-the-number/SKILL.md` | none (upstream dropped the link to unshipped `principle-prove-it-works` at the new pin) |
| `skills/in-your-own-words/SKILL.md` | `pstack/skills/in-your-own-words/SKILL.md` | none |
| `skills/create-formal-verification-skill/**` | `pstack/skills/create-formal-verification-skill/**` | none; the statechart link now resolves locally |
| `skills/maintain-formal-verification-skill/**` | `pstack/skills/maintain-formal-verification-skill/**` | SKILL.md permits mutation probes only in a disposable copy, discarded afterward; never mutate the user's product working tree without their request |
| `skills/statechart/SKILL.md` | `pstack/skills/statechart/SKILL.md` | replaces first-run mise installation with absolute JAVA/TLA2TOOLS prerequisites that himmel's `setup-statechart.sh` provisions (the skill never installs them); station host allowed for a small finite model bounded by `timeout`; missing prerequisites stop the check; trusted view stays in scratch; defect unconfirmed until real-code replay; all-hold evidence only for bounded code-as-written models, never a model with real race windows closed; names the seven color classes, as upstream does since `eb55343a`; vendored SKILL.md sha256 `6ee64cc67c2fabbc6a9303291190c6a7e1bf3aed757f2f2e85b009db4cce55a0` (after the himmel edit; upstream sha unchanged in vendor-hashes.json) |
| `skills/statechart/references/render.md` | `pstack/skills/statechart/references/render.md` | drops the pele@1.9.0 installation; use existing docs-site Pele 1.13.0, or report rendering blocked; upstream API options, colors and CSS retained (audit U5) |
| `skills/statechart/scripts/run.ts` | `pstack/skills/statechart/scripts/run.ts` | removes mise discovery/install and its installer-only helper (upstream moved `killGroup` to `kill.ts`, which stays verbatim); requires absolute JAVA/TLA2TOOLS paths, executable Java and the pinned tla2tools 1.7.4 jar SHA-256 before any Java process; missing/invalid prerequisites throw and name himmel's setup command, CLI exits 2; no download/install fallback |
| `skills/statechart/scripts/statechart.ts` | `pstack/skills/statechart/scripts/statechart.ts` | bytes verbatim; executable bit set to satisfy the repository's shebang check |
| `skills/statechart/scripts/package-lock.json` | none (himmel-generated) | generated by the normal `check-npm-licenses.sh` pre-push fallback and refreshed with `npm install --package-lock-only --ignore-scripts`; pins test-only fast-check 4.5.3 and pure-rand 7.0.1 for npm audit/CI, with no runtime dependencies or installed dev packages |
| `skills/statechart/scripts/test/corpus/*/graph.dot` (33 cases below) | matching `pstack/skills/statechart/scripts/test/corpus/*/graph.dot` | one missing final newline added by the repository's end-of-file fixer; no other byte changes |
| `skills/statechart/scripts/test/cli.test.ts` | `pstack/skills/statechart/scripts/test/cli.test.ts` | replay cases (including upstream's new Windows-line-ends replay cases) inherit an absolute, SHA-256-verified TLA2TOOLS jar or skip with a reason; missing-Java expectation reflects the pre-spawn executable check; launcher-only runtime-discovery cases remain unconditional; the TLC signal test waits for a non-empty PID file; the signal test retries the scan if a draft disappears while listing files; no runtime validation bypass |
| `skills/statechart/scripts/test/render.test.ts` | `pstack/skills/statechart/scripts/test/render.test.ts` | the npm cache is a `mkdtemp` directory under the OS temp dir and each npm child gets a temp `HOME`, `USERPROFILE`, `XDG_CACHE_HOME`, `npm_config_cache` and `npm_config_userconfig` with every inherited `npm_config_*` variable dropped, all removed in an `after` hook, so the test never writes the operator's `~/.cache` or reads their npm config; the change was kept as a local delta, not sent upstream |
| `skills/statechart/scripts/worker.ts` | `pstack/skills/statechart/scripts/worker.ts` | on Node, a `--view` file is imported by a one-line module with a top-level await, so Node evaluates it on the asynchronous path; from Node 26.14.0 the synchronous path writes a source line to stderr when a view throws a value that is not an object; Bun, Deno and a path that is not a file import it directly |
| remaining `skills/statechart/scripts/**` | matching `pstack/skills/statechart/scripts/**` | none, including executable shell entry point, package/tsconfig, other tests and remaining fixtures |
| `docs/harness/claude-code.md` | `pstack/docs/harness/claude-code.md` | one himmel paragraph above `## Tools`: the `ROUTE:` line and the model and effort rules of a himmel session; the example slugs name no model version; otherwise verbatim (reference only; no setup-pstack, HOME write, model-rule installation or authority override) |
| `LICENSE` | `pstack/LICENSE` | none (verbatim) |

`vendor-hashes.json` is the complete per-file inventory: **427 upstream-derived
files**, each with its upstream and vendored SHA-256 and executable bits, plus
**one himmel-generated lockfile** with its local hash, `origin: himmel-generated`
and null upstream fields (428 entries total). Byte comparison at the respective pins found
**374 verbatim files** and **53 byte differences**: the thirteen provenance-bearing
skill files (including the disposable-copy mutation clarification), the seven
additional deviating reference/runtime/test files, and 33 final newlines.
There is one additional mode-only difference (`statechart.ts`). Existing body
adaptations are included in those thirteen skill-file differences.

The newline-only corpus cases (each path ends in `/graph.dot`) are:
`Counter`, `CounterAction`, `CounterDeadlock`, `CounterFan`, `CounterGuard`,
`CounterInitPast`, `CounterInitPastHolds`, `CounterInstance`, `CounterJump`,
`CounterLoop`, `CounterOrder`, `CounterRules`, `CounterStart`, `CounterStop`,
`CounterTie`, `CounterTieInGraph`, `CounterView`, `DieHard`, `FirstRule`,
`HiddenClock`, `Login`, `LoginGuarded`, `LoginParallel`, `MediaPlayer`,
`MediaPlayerFixed`, `MediaPlayerProps`, `PickWorker`, `Shadow`, `SpacedNames`,
`TwoPhase`, `TwoPhaseFixed`, `TypeGuard`, `UserNoDeadlock`. The old
seven were compared before re-copying: only `principle-explain-the-number` has
new upstream content; its change is not mislabeled as a local deviation.

The manifest, README, plugin manifest, drift/prerequisite test and this document
are himmel-owned. The plugin version is 0.1.14; the version increases with each
plugin change. The plugin remains a local subset, with no upstream hooks,
agents, autonomous skills, runtime npm packages or whole-plugin install. The
upstream harness map is informational: himmel's chief, lane, model and tool
contracts always win.

## What upstream changed since the pin

Read on 2 January 2027 at `6806285baa693aa11896f68bdb1b9d12d54ff779`. Nothing changed in the TLA+ half of the
statechart tool. Left out on purpose:

- `4d5593ed` adds Lean 4 proofs to `statechart`: about 90 files and a Lean toolchain that the tool installs by
  itself. Nothing here is written in Lean. `statechart.ts`, `worker.ts` and `pipeline.test.ts` changed only for it.
- `eb55343a` shortens the skill text. Only the names of the color classes were new; they are taken over.

## Verification and re-sync

The dependency boundary is deliberate: the vendored runtime runs trusted local
TLA+ specs and optional trusted JS views, spawns Java, and writes staged output
only to a new/empty output directory. The upstream worker/janitor process-group
cleanup remains unchanged (now in `janitor.ts` and `kill.ts`, both verbatim).
Hermes `skills_guard` v16 (`source=community`) scans
the three added skills: both formal skills are safe; statechart is caution
(34 medium hits and one high). The high hit is the zero-width joiner in the
woman-technologist emoji test fixture (`scripts/test/labels.ts:163`), verified
as test data rather than an instruction. No critical hits were reported. Do not execute a model or view obtained from an
untrusted archive. Once the runtime revision is validated, routine trusted checks
may run on the station host for a small finite model, with the
prerequisites `setup-statechart.sh` verifies; a VM is for an unvalidated or
changed runtime, untrusted executable views, and destructive real-code replay.
The station prerequisite tests import the runtime without installing
or invoking Java; the formal-skill vendor has explicit operator approval for that execution.

TLC 1.7.4 SHA-256 (same pin as upstream):
`936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88`.
Node 22.18–22.x or 23.6+, Bun 1.1.5+, or Deno 2+ runs the TypeScript entry point.
`fast-check` 4.5.3 is an upstream test-only dependency, not installed by vendoring.
The manifest-coverage gate excludes only `skills/statechart/scripts/` from
Dependabot ownership, following the pinned claude-hud precedent: this upstream
manifest changes only with a reviewed re-vendor, not an independent bot bump.
The adjacent non-vendored package negative control remains subject to coverage;
production npm audit and the complete hash inventory still apply.

The upstream CLI replay tests use the same absolute, hash-verified TLA2TOOLS jar
prerequisite; without it, replay cases report an explicit skip instead of
failing before their fake Java wrapper starts. Launcher runtime-discovery cases
still run without a jar. CI checks both absent and invalid-jar skips and proves
no replay process starts. The valid-jar replay corpus has not been run for this
adaptation; a skip is not evidence that the replay corpus passes.

Run the local drift/profile/prerequisite check with:

```sh
bash scripts/quiet-run.sh suite -- node --test scripts/lanes/tests/pstack-plugin.test.mjs
```

For re-sync: read the pinned upstream license and execution/IO surfaces first;
copy the inventory above from an immutable commit; byte-compare every file;
run the full SkillSpector scan over each skill directory of the new copy (a
required step: Stage 2, the AI review, included, never the Stage 1-only
`ollama` read-through); update the complete hash inventory, sha here and every skill header, plugin
metadata/marketplace description, `scripts/docs/licence-records.md`, integration and
registry rows, and `scripts/lanes/tests/pstack-plugin.test.mjs`. Keep each local
deviation explicit. Do not change the separate unslop/no-comments/technical-writing
pins as part of a pstack-plugin-only re-sync. Do not add the fork's hooks,
`poteto-mode`, `setup-pstack`, `shipping`, `autopilot-*`, `orchestrate` or
`autonomous-run`.

The full scan runs through the one wrapper, in the throwaway sandbox or test VM
where SkillSpector is installed (never on the station host), with the provider
and its key exported in the launching shell (never read from `.env`):

```sh
export SKILLSPECTOR_PROVIDER=nv_build   # key NVIDIA_INFERENCE_KEY; or anthropic with ANTHROPIC_API_KEY
bash marketplace/plugins/obsidian-triage/tools/skillspector-scan.sh <skill-dir> <report.json>
```

rc 0 is the pass. A missing key is a refusal (rc 2) and a Stage 2 that did not
run is rc 3; neither clears the skill. rc 4 means a HIGH or CRITICAL finding
survived Stage 2 and the re-sync stops: the report is stored, read each
flagged `file:line` the wrapper printed, write its `fingerprint=` value into
`<report.json>.ack`, one per line, and run the wrapper again until it returns
rc 0. A finding that is real stops the re-vendor instead.
