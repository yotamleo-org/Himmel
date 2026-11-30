# Visibility: restructure adoption trail into core plus independent tracks

Impact
Adopters immediately see that they can turn on cross-model PR review, spend guards, or parallel fleets right after installing the core guards, without assuming they first need an Obsidian vault or a Telegram bot.
What
Restructure the adoption trail (site/src/trail/levels.json and the generated docs/adoption-trail*.html pages) away from a linear 0-to-7 "Base camp / The climb" ladder into a Guarded Core plus independent opt-in tracks, removing the misleading placement of Second brain (Level 2) and Telegram Reach (Level 3) ahead of Review depth (Level 4) and Spend & context (Level 5).
Why
Today site/src/trail/levels.json presents eight numbered steps (0 Install, 1 Guardrails, 2 Second brain, 3 Reach, 4 Review depth, 5 Spend & context, 6 Always-on, 7 Command a fleet) framed with a mountaineering metaphor ("Base camp" and "The climb") that clashes with himmel's control-plane identity. Worse, the prerequisites inside levels.json already prove the steps are not linear (Level 4 only needs Level 1, Level 5 only needs Level 0, and Level 7 needs neither Level 2 nor Level 3), yet the numbering implies an adopter must adopt Obsidian and Telegram before getting second-model review or fleet orchestration.
Plan
1. Audit site/src/trail/levels.json, site/src/trail/render.mjs, site/src/trail/page.html, and scripts/docs/test-adoption-trail.sh to map every consumer of band IDs and level numbers (0..7).
2. Design the modular layout: Guarded Core (install, status, update, worktree/secret/destructive guards, git gates) plus independent opt-in tracks (Cross-model review, Autonomous shifts & spend protection, Parallel fleet, and Optional second brain & mobile), keeping explicit prerequisites per track.
3. Update site/src/trail/levels.json, site/src/trail/render.mjs, and README.md links/copy, then regenerate docs/adoption-trail*.html via node site/src/trail/render.mjs.
4. Update and run scripts/docs/test-adoption-trail.sh and the Starlight site build/route checks to confirm zero broken anchors or schema regressions.
DoD
- site/src/trail/levels.json and generated docs/adoption-trail*.html group capabilities as Guarded Core plus independent opt-in tracks rather than forcing Second brain and Telegram ahead of Review depth and Spend & context.
- Every track states its real prerequisites accurately (cross-model review and fleet tracks show no dependency on Obsidian or Telegram).
- node site/src/trail/render.mjs regenerates clean HTML with no diff drift, and scripts/docs/test-adoption-trail.sh passes.
Proof
Regenerated docs/adoption-trail.html rendered and checked visually plus passing output from bash scripts/docs/test-adoption-trail.sh and the site build check.
Agent detail
- Primary files: site/src/trail/levels.json, site/src/trail/render.mjs, site/src/trail/page.html, site/src/trail/trail.css, docs/adoption-trail.html, docs/adoption-trail-levels.html, scripts/docs/test-adoption-trail.sh, README.md.
- Preserve all component status badges (shipped, beta, roadmap), cadence registry checks, and plugin catalog pins asserted by scripts/docs/test-adoption-trail.sh.
- Edges: none.

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `scripts/docs/test-adoption-trail.sh`

The checks it must pass include:

- `scripts/docs/test-adoption-trail.sh`: the trail data file exists and lists tracks and modules
- `scripts/docs/test-adoption-trail.sh`: Command a fleet uses the glossary's words for a work session
- `scripts/docs/test-adoption-trail.sh`: the module edges have no cycle, follow the order inside each track, and no other track needs Second brain
- `scripts/docs/test-adoption-trail.sh`: control: the old 0-to-7 ladder is reported (review after reach, spend after review)
- `scripts/docs/test-adoption-trail.sh`: control: a cycle and a fleet edge to reach are each reported
- `scripts/docs/test-adoption-trail.sh`: every track header's Needs line and data-needs equal what its modules' edges reach
- `scripts/docs/test-adoption-trail.sh`: control: a header whose Needs text names one track fewer than its edges is reported
- `scripts/docs/test-adoption-trail.sh`: every old #lvl-N anchor lands on its module's summary, and the main page forwards old and new ids
- `scripts/docs/test-adoption-trail.sh`: control: a lvl-4 anchor outside its card is reported
- `scripts/docs/test-adoption-trail.sh`: control: a swapped legacy_n (install and guardrails) and a dropped one (review) are each reported
- `scripts/docs/test-adoption-trail.sh`: no Base camp, climb or level frame in the trail pages, the trail script or the data file
- `scripts/docs/test-adoption-trail.sh`: control: a practice climb, a Level 3 label and a script string naming a level are each reported

Run the tests you touch before you finish. Report what you changed and what you checked.
