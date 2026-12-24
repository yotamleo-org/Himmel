# Package-onboarding playbook

> Sibling of [`rubric.md`](rubric.md) and
> [`lane-adoption-playbook.md`](lane-adoption-playbook.md). The rubric decides
> whether a community skill, plugin or package is worth adopting. This playbook
> is the concrete path an adopted one takes through the repo: every file that
> names it, in order, and the check that proves each file is right. A model lane
> is a different object; use the lane playbook for that.

## When to use it

A community skill, plugin or package passed the rubric's goal and trust-posture
steps and the verdict is ADOPT or PILOT-MEASURE. If the verdict is REJECT, stop
at step 3: write the ADR and wire nothing.

The worked example is `archify`, a root-skill diagram package
wired the way `diagram-design@himmel` is. To find every touchpoint of a
reference package, run `git grep -n "<reference-name>" marketplace/ scripts/ docs/`
and mirror each hit.

## The path

Work in a worktree. Every step ends in a green check; do not move on past a red
one.

### 1. Goal and trust tier

Write the rubric's three goal lines (problem, outcome, outcome-per-session KPI)
and pick the trust-posture tier by blast radius
([`rubric.md` §1–2](rubric.md)). A package that ships scripts, spawns a
browser or phones home is `source-read-mandatory`.

### 2. Source inspection

Clone into a scratch directory, never into the repo or a live config path.

1. Record the exact 40-hex commit SHA (`git rev-parse HEAD`). Never pin a
   floating branch or a tag as the only identity. Check the commit is older
   than the 72-hour release-age buffer before pinning it; a younger pin needs a
   recorded operator waiver.
2. Read the license files and the package's own `NOTICE`. A dual or changed
   licence is recorded verbatim in step 4. An unlicensed or non-redistributable
   package is a REJECT.
3. Map the shape: a plugin manifest at the root, a root skill, or a skill in a
   subdirectory. This decides the marketplace `source` form in step 4.
4. List the runtime surface: scripts, hooks, network calls, child processes,
   environment variables, and any import that escapes the packaged directory
   (a packaged subdirectory must be self-contained).
5. Run the `INJECTION_PATTERNS` scan from
   `marketplace/plugins/obsidian-triage/tools/harvest-clip-body-batch.py`
   (`scan_injection`) over every text file, then read each hit. A hit in a test
   fixture that tests the package's own defences is benign; a hit in a SKILL.md,
   command or script is a REJECT until explained.
6. Read the skill, prompt and script files by hand. The scan is a floor, not the
   audit.

### 3. ADR and registry row

Record the decision in the handover state repo, never in himmel `docs/`:
`specs/adr/adr-<tool>.md`, plus the registry row that stops re-evaluation. The
ADR names the goal, the SHA, the licence, the scan result, the runtime surface,
the verdict and the follow-up measurement.

### 4. Marketplace pin and attribution

- `marketplace/.claude-plugin/marketplace.json`: one entry pinned by the full
  40-hex `sha`, with an explicit HTTPS `.git` url. A package that is a
  subdirectory of a repo uses `source: "git-subdir"` with `path`. A root-skill
  package sets `strict: false` and `skills: ["./"]`. Put the licence and
  provenance in `description`, and record the outbound-network behaviour if any.
- `scripts/docs/licence-records.md`: one `plugin:<name>` row in the credits
  metadata table. Then run `node scripts/docs/generate-credits.mjs` to rebuild
  `docs/credits.md`. Do not hand-edit the generated page.

### 5. Settings template

`docs/setup/settings-template.json`: add `<name>@himmel: false` under
`enabledPlugins` and a `neededBy` entry saying which profile reaches it. A new
package is installed but disabled by default; a profile turns it on.

### 6. Claude profiles

- `scripts/lanes/plugin-profiles.json`: add the id to the plugin catalog list
  and to the profiles that enable it. A package whose shape is unproven stays
  in add-on profiles (`design-diagram`, `creative`) and out of the `design`
  core. If a profile's `_comment` or its test pins a plugin count, change both.
- `scripts/lanes/role-requires.mjs`: add the id to each profile row that
  enables it.
- Fixtures in `scripts/lanes/tests/fixtures/`: `golden-profiles.json` and
  `profile-manifests.json`.
- `scripts/lanes/tests/plugin-profiles.test.mjs`: the mirrored role table and
  any pinned plugin counts.

### 7. Feed bundles

`scripts/himmelctl/lib/feed-bundles.json` lists `plugin:<name>@himmel`, and the
adopt fixture
`scripts/himmelctl/test/fixtures/adopt-shared-file-clean/main-adopt-all.settings.json`
carries the disabled entry. `scripts/vm/fixtures/test-over-install-settings-real.json`
mirrors it for the over-install test.

### 8. Antigravity and Codex profiles

`scripts/t3/antigravity-profiles.json` caps a profile at 22 skills. Count
before adding: a profile at 22 of 22 takes a new skill only by swapping one
out, which is an operator call, so default to Claude-only and note the swap in
the ADR. A Claude-only package that a capped profile would inherit through
`fromProfiles` goes in that profile's `excludePlugins`. If it fits, add the skill name to `skillAllow` and update the table in
`docs/internals/t3-antigravity-profiles.md`. Codex mirrors are described in
`docs/internals/codex-profiles.md`.

### 9. Regenerate catalogs

```bash
bash scripts/docs/gen-profiles-catalog.sh          # then --check
bash scripts/docs/gen-tooling-catalog.sh           # then --check
```

`docs/profiles-catalog.md` and `docs/tooling-catalog.md` are generated; never
edit them by hand.

### 10. Verify and smoke-test

Run each suite alone through `bash scripts/quiet-run.sh suite -- <suite>`:
`scripts/lanes/tests/plugin-profiles.test.mjs`, `scripts/lanes/test-profile-settings.sh`,
`scripts/t3/test-antigravity-profiles.sh`, `scripts/test-check-tooling-catalog.sh`,
`scripts/docs/test-generate-credits.sh`, the two `--check` generators, and
`shellcheck` on every changed shell file. `bash scripts/cr/impacted-suites.sh`
lists the rest.

Then a sandbox smoke test: install the pinned entry into a scratch config
directory from a throwaway worktree and confirm the skill loads. Anything that
runs external code runs there, not in a live session.

For a behaviour change, add the Check 25 evidence driver
`scripts/evidence/drivers/himmel/<ticket>.sh`. Its header carries a
`# mutate: <path>:<line>` line whose removal still parses and breaks the claim;
`scripts/evidence/test-mutate-targets.sh` verifies the target.

## Decision ends

| Verdict | What lands |
|---|---|
| ADOPT / PILOT-MEASURE | Steps 4–10 in one PR; ADR in the state repo |
| REJECT | ADR text only; no repo wiring |
