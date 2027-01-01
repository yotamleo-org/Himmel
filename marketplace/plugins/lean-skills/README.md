# lean-skills — vendored subset of the skills himmel actually invokes

## Why this plugin exists

Measured over 1628 local Claude transcripts, three always-on
plugins carried ~2.2k tokens of skill/agent listing into EVERY session for
skills himmel barely invokes: `superpowers` (14 skills + a SessionStart
injection, 4 invocations ever), `plannotator-effective-html` (6 skills, 1
invocation), `mattpocock-skills` (11 skills, ZERO invocations). Per-skill
enable/disable does not exist in Claude Code settings — plugin membership is
the ONLY lever that scopes a skill to a profile. So the fix is: vendor the
skills we actually use into one himmel plugin, and stop enabling the fat
upstream plugins. `superpowers@claude-plugins-official` and
`mattpocock-skills@claude-plugins-official` are dropped from
`scripts/lanes/plugin-profiles.json`'s `catalog` entirely; `lean-skills@himmel`
is in `base`, so a non-`bare` lane/chief profile inherits it unless the catalog drops it
(the `chief` profile does; the list is in `docs/tooling-catalog.md`).
`plannotator-effective-html@himmel` is a separate case — see
[Not vendored: plannotator-effective-html](#not-vendored-plannotator-effective-html)
below.

## What is vendored, and from where

| Source | Skills vendored | Count |
|--------|-----------------|-------|
| [`obra/superpowers`](https://github.com/obra/superpowers) @ 7.1.0 | `brainstorming`, `writing-plans`, `systematic-debugging`, `verification-before-completion` (the 4 himmel invokes) plus `executing-plans`, `finishing-a-development-branch`, `requesting-code-review`, `subagent-driven-development`, `test-driven-development`, `using-git-worktrees`, `writing-skills` (the 7 they hand off to), plus `receiving-code-review` (cited by the worker preface's review-finding step) | 12 of 15 |
| [`mattpocock/skills`](https://github.com/mattpocock/skills/tree/558baad362af1352fb24c7998d758ba15ed8d581/skills/productivity/grilling) @ `558baad362` | `grilling` | 1 of 11 |
| himmel-authored, no upstream | `context7-mcp` (moved here from `~/.claude/skills` — always-on before per-skill toggling existed, so a plugin profile can scope it) | — |

14 skill directories total, replacing 26 (15 + 11) across the two upstream
plugins. Full per-source detail (including the upstream license each skill
inherits) lives in [`VENDORED.md`](VENDORED.md) — read that file before
touching anything under `skills/`.

## Why 12 of superpowers' 15, not the 4 himmel actually invokes

Vendoring only the 4 invoked skills would leave dangling
`superpowers:<name>` cross-references: `brainstorming` hands off to
`writing-plans`, which hands off to `subagent-driven-development` or
`executing-plans`, which hand off to `requesting-code-review` and
`finishing-a-development-branch`, and so on. 11 of the 12 vendored skills are
the **reference closure** of the 4 himmel invokes — every skill one of those 4
can hand off to, transitively. The twelfth, `receiving-code-review`, is not
reached through that chain; the worker preface cites it for review findings.
Vendoring fewer breaks the handoff chain
mid-flow; vendoring more (all 15) would re-import the cost this ticket exists
to cut.

**Deliberately NOT vendored (3 of 15):**

- `using-superpowers` — its SessionStart injection is the majority of the
  ~700 tok/session this change reclaims. It exists to bootstrap discovery of
  the other 14 skills at the start of every conversation; lean-skills doesn't
  need a bootstrap injection because its skills are discovered the normal
  Claude Code way (skill-name matching against the request).
- `dispatching-parallel-agents` — nothing vendored here references it; it
  is not in the reference closure of the 4 invoked skills.
- `diagnosing-superpowers` (new in v7) — transcript analysis for filing
  issues on superpowers itself; nothing vendored references it.

### Not vendored: plannotator-effective-html

`plannotator-effective-html@himmel` (the HTML design/UI artifact kit: 6
skills) is **not** part of this plugin and is **not** vendored anywhere. It
stays its own plugin, gated behind the `design` profile in
`scripts/lanes/plugin-profiles.json` instead of riding the ALWAYS tier —
measured 1 invocation in 1628 transcripts against ~630 tok/session cost, so
design/UI work opts in per-dispatch (`--profile design` or the operator's own
`/profile enable`) rather than every session paying for it.

### Looked at, not vendored: `wayfinder` and `to-spec`

Both are mattpocock/skills skills, read as design references for
`himmel-ops:minerva`. Neither is copied, and both expect a tracker set up by
the upstream setup skill.

- `wayfinder` plans work larger than one session as a map of decision tickets.
  Worth borrowing later: only a question that can be stated precisely becomes a
  ticket, the rest is listed as not yet specified.
- `to-spec` writes a spec from the conversation without an interview. Worth
  borrowing later: agree on the fewest, highest test seams before the spec is
  written. It has no critic stage, so it does not replace a Minerva stage.

## Prose is copied VERBATIM — never edit it locally

Copy upstream files from the pinned revision and apply only the changes
that `VENDORED.md` lists under `deviation=`.
**Do not locally edit vendored prose** — not to fix a typo, not to adapt a
reference, not for any reason. A local edit turns the next re-vendor from a
straight copy into a manual merge, and the divergence is invisible until
someone diffs it by hand. himmel's own framing (why we vendor, what we
excluded, the duplicate-plugin rule) belongs in this README, in
`VENDORED.md`, and in himmel's `CLAUDE.md`/hooks — never inside a vendored
`SKILL.md`.

If a vendored skill needs to behave differently under himmel, the fix is a
hook or a CLAUDE.md rule that layers on top (see `inject-minerva-critic.sh`'s
namespace-agnostic `grilling` routing for a worked example), not an edit to
the copied file.

### Fork delta: the ROUTE lines

A himmel session routes a helper call by the `ROUTE:` line its prompt opens with, so the
dispatch templates carry that line. The implementer prompt opens `ROUTE: implement`; the task
reviewer, re-review and code reviewer prompts open `ROUTE: review`; the builder check
opens `ROUTE: critic-spec`. The model advice in `subagent-driven-development`,
`executing-plans` and `writing-plans` names the model and effort the route gives in a
himmel session. Each file is a recorded `deviation=` row in
`VENDORED.md`; a re-vendor must redo them.

### Known limitation: vendored prose still cites `superpowers:<name>`

Several vendored `SKILL.md` files hand off to sibling skills using the
upstream plugin's own qualified name, e.g. `superpowers:test-driven-development`
(`executing-plans/SKILL.md`, `subagent-driven-development/SKILL.md`,
`systematic-debugging/SKILL.md`, `writing-skills/SKILL.md`). Those
`superpowers:` references cannot resolve in a `lean-skills`-only install —
`superpowers@claude-plugins-official` is exactly what this plugin replaces.

This is a **namespace-prefix mismatch, not a missing capability**: every
skill any of those references cites is vendored here, under the same
directory name, just as `lean-skills:<name>` instead of
`superpowers:<name>`; the bare `<name>` resolves too. Per the VERBATIM rule
above, the cited files are not locally edited to fix this, and an upstream
rename is not an option (obra/superpowers correctly names itself
`superpowers:`).

**Mitigation (himmel-owned, outside the vendored tree):**
`hooks/note-superpowers-prefix.sh`, a `PostToolUse(Skill)` hook wired by
`hooks/hooks.json`. When a lean-skills skill whose files cite `superpowers:`
loads, it adds one line of context — `superpowers:<x>` means
`lean-skills:<x>`. It reads the citing skills from the tree (no hard-coded
list, so a re-vendor cannot drift it) and is advisory and fail-open; set
`LEAN_SKILLS_PREFIX_HINT_DISABLE=1` in the launching shell to switch it off.

Why a hint on load and not a rewrite of the failing call: Claude Code rejects
`Unknown skill: superpowers:<x>` at validation time, before hooks run — neither
`PreToolUse` nor `PostToolUseFailure` fires for it (hooks docs), so the call
cannot be intercepted or remapped. Verified live (one headless haiku session
with temp settings and a stub logging hook): `PostToolUse` fires for
`lean-skills:systematic-debugging`.

`hooks/test-note-superpowers-prefix.sh` also asserts the closure — every
`superpowers:<name>` the vendored tree cites has a `skills/<name>/SKILL.md`
here — so a re-vendor that starts citing an unvendored skill fails the suite.

Not covered: `executing-plans/SKILL.md` also points at
`../using-superpowers/references/` (per-platform tool refs), which is not
vendored and has no lean-skills equivalent; that path just does not exist here.

### Known limitation: `brainstorming`'s server reports its own version as `unknown`

`brainstorming/scripts/server.cjs`'s `readSuperpowersVersion()` looks for a
manifest at `package.json` or `.codex-plugin/plugin.json` relative to the
skill root. Neither exists here — this plugin ships
`.claude-plugin/plugin.json` instead — so the function always returns
`'unknown'`, and a telemetry-enabled session shows "Superpowers vunknown".
Cosmetic only (no functional impact). Per the VERBATIM rule above, the
vendored script is not locally edited to fix this; the fix waits for upstream and a re-vendor.

## Re-vendor procedure

1. Check for a new `obra/superpowers` release or changes to
   `skills/productivity/grilling` on `mattpocock/skills` main.
2. Re-copy the relevant skill directories verbatim from the reviewed revision
   into `marketplace/plugins/lean-skills/skills/`, preserving the same
   subset rules above (the reference closure for superpowers; `grilling`
   only for mattpocock/skills). Restore the deviations in `VENDORED.md`,
   including the `ROUTE: research` instruction in grilling.
3. Update `VENDORED.md`'s `vendored_from=<repo>@<version>` lines to the new
   version. For grilling, also move the commit in the `mattpocock-skills` `ref`
   line at the top of `VENDORED.md` and in the grilling link in this README.
4. In the same commit, update the superpowers release in `scripts/upstreams.json`
   or the `mattpocock-skills` ref in `scripts/plugin-upstreams.json` as appropriate.
   If the grilling revision includes a newer mattpocock/skills release, also move
   that row's `synced_base` in `scripts/upstreams.json`.
5. Skim the diff for anything that changes what himmel's own hooks reference
   by name (e.g. a skill rename) — `inject-minerva-critic.sh`'s `grilling`
   matcher and `himmel-ops:minerva`'s SKILL.md both name vendored skills.
6. Check the release and commit references as described below.

## How drift is detected

`bash scripts/check-plugin-drift.sh` checks both repositories for new
release tags against the baselines in `scripts/upstreams.json`. It also compares
the `mattpocock-skills` ref in `scripts/plugin-upstreams.json` with the upstream
default branch, so changes between tags are reported.

```text
superpowers-skills   obra/superpowers      synced_base 7.1.0
mattpocock-skills     mattpocock/skills     synced_base 1.3.2
```

Neither row carries a `version_pin`, so `scripts/upstreams/apply-drift-bump.sh`
leaves both updates for manual review.

When that ref is behind, review the changes under
`skills/productivity/grilling`. Move the pin only when the vendored copy
matches that revision apart from the recorded deviations.

## The duplicate rule: if an adopter re-enables the upstream plugin

lean-skills is only a win while `superpowers@claude-plugins-official` and
`mattpocock-skills@claude-plugins-official` stay disabled. If an adopter
enables one of them ALONGSIDE `lean-skills@himmel`, both copies of the
overlapping skills get listed every session — worse than either arrangement
alone, and the two same-named skills drift apart as upstream moves while
himmel's copy stays frozen at `synced_base`.

**Resolution rule: the upstream plugin wins.** It's the live source, kept
current by upstream; himmel's vendored copy is a frozen release snapshot.
Prefer disabling the vendored skills (or the whole upstream plugin) rather
than trying to reconcile two copies.

This is enforced by a detector, not just documented:
`scripts/lanes/vendored-skill-dupes.mjs` (`--json` for machine output; exit
0 no overlap, 10 overlap found, 2 an unreadable settings layer) walks the
effective-enabled plugin set across every `.claude/settings.json` /
`settings.local.json` layer and reports which vendored skills collide with
which enabled upstream plugin. `himmel-doctor`'s `C37-vendored-skill-dupes`
check runs it advisory-only (WARN on overlap, never FAIL) as part of a normal
`bash scripts/himmel-doctor.sh` pass.

## Files

- `.claude-plugin/plugin.json` — plugin manifest (name: `lean-skills`).
- `skills/` — the 14 vendored skill directories, copied verbatim bar the
  `deviation=` lines in `VENDORED.md` (see table above). Never edit these by
  hand.
- `VENDORED.md` — the machine-readable-ish inventory: which skill came from
  which upstream release, and why the 3 superpowers skills and the 10
  mattpocock/skills skills were left out.
- `LICENSE.superpowers`, `LICENSE.mattpocock-skills` — upstream licenses,
  carried forward per source.
- `README.md` — this file.

## License

`LICENSE.superpowers` and `LICENSE.mattpocock-skills` carry the respective
upstream licenses forward for the skills sourced from each. `context7-mcp`
is himmel-authored (MIT, matching this plugin's own `plugin.json`). See
`VENDORED.md` for the per-skill upstream attribution.
