---
key: "HIMMEL-9487"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["operator-directed","phase:sliced","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T03:33:56.321+0100"
updated: "2026-11-14T11:15:15.436+0100"
resolution: "Done"
resolved: "2026-11-11T02:58:07.350+0100"
sector: "Visibility"
links:
  blocks: []
  blocked_by: ["HIMMEL-9786"]
  relates: ["relates to HIMMEL-9551","relates to HIMMEL-9656","relates to HIMMEL-9786","relates to HIMMEL-9815"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9487.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9487: Visibility: public text says what users need, with internal notes kept internal

## Description

Impact
Our public text shows users internal history they cannot use. The Configure page heads a card "No role map: decision 525 default" (scripts/config-ui/public/setup.js:298). A user does not know what decision 525 is and does not care. It reads as leaked internal notes.
What
An audit of all public text, then a fix: users read what a thing does and what to do next. Internal rulings, decision numbers, ticket keys and worker labels stay in internal notes (luna, the state repo, or an ADR).
Why
OPERATOR 2026-11-07, decision 756: "this shouldn't be in public ui, audit our public text this sits in the internal notes in luna/local repo. or ADR. in this case sounds weird to have it inside the ui the user doesn't care."
Plan
1. List what counts as public: config UI pages and server messages, himmelctl output, install and setup output, README, docs/ pages meant for users, plugin and skill descriptions shown to users. Say what is excluded and why, such as code comments and internal docs for agents.
2. Find internal references with a script: decision numbers, HIMMEL keys, N-labels, chief session names, internal jargon. Read the hits and give each a verdict: rewrite, move to internal notes, or keep with a reason.
3. Rewrite in plain words, in batches that can merge alone. Move any rationale worth keeping to the state repo or an ADR, so nothing is lost.
4. Add a check that fails when a decision number or ticket key appears in user-visible UI strings, with a RED control, so this does not come back.
DoD
- A report lists every hit with its verdict and counts by surface.
- The Configure page card no longer names decision 525, and its test asserts the new text.
- The check fails on a planted string and passes on the fixed tree.
- Rationale moved out of public text is findable in internal notes.
Proof
Paste the scan's command and counts, the planted control, before and after text for each surface, and a screenshot of the Configure card.
Agent detail
Start: scripts/config-ui/public/setup.js (7 lines cite a decision), scripts/config-ui/tests/setup-multi-accounts.test.ts:21. Audit and docs work runs on Opus at high effort, with the docs reviewer at READY. Internal specs and decision records go to the state repo, not himmel docs/. Coordinate with HIMMEL-9485, which holds app.js, login files and setup.ts. Never run a bare bun test under config-ui against the real keyring.

## Comments

### Yotam Leopold — 2026-11-07T03:34:54.922+0100

[release-ruling R-v1.1.3-3093] RULING R-v1.1.3-3093 Q-v1.1.3-3194 INTAKE HIMMEL-9487 add backlog→v1.1.3 ADMIT current sector=Visibility — receipt: Operator ruling: HIMMEL-9487 is added from backlog to v1.1.3 under O-v1.1.3-0312 (decision 756), whose key, op and versions cover this request exactly. This newer, key-specific record takes the ticket past the older O-v1.1.3-0067 stop for this key only. In it the operator says the UI text "No role map: decision 525 default" should not be in the public UI and asks for an audit of public text, with internal notes kept in luna, the local repo or an ADR. The ticket is a Medium task in To Do with no fixVersion. The placement rests on that record alone, as the evidence is empty. This ruling places the ticket only and does not rule on the audit's scope. No ruling or baseline in this input is in effect for this key and version, so this supersedes nothing.
Authority: operator O-v1.1.3-0312. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-07T03:45:02.645+0100

WORKER N5811 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress

### Yotam Leopold — 2026-11-07T04:03:19.373+0100

First slice open: PR 4881 (configure card and the check). The ticket stays In Progress; the other surfaces follow as later slices.
Report: specs/audits/HIMMEL-9487-public-text-audit-2026-11-07.md in the state repo: every hit with a verdict, counts by surface, what is excluded and why, and the scan script as its appendix.
Scan: python3 -I public-text-scan.py hits.tsv, from a checkout root.
| Surface | Files | Hits before | Hits after | |---|---|---|---| | ui-pages | 26 | 25 | 15 (all the preview replay fixture, keep) | | ui-server | 43 | 0 | 0 | | himmelctl | 37 | 13 | 13 | | install-setup | 16 | 2 | 2 | | readme | 5 | 0 | 0 | | changelog | 1 | 1208 | 1208 | | docs-user | 61 | 525 | 525 | | plugin-skill | 182 | 79 | 79 | | scripts-other (beyond the Plan's list) | 1197 | 455 | 455 | | total | 1568 | 2307 | 2297 |
Verdicts: 296 rewrite (10 done in PR 4881), 26 move to internal notes, 1985 keep. CHANGELOG, the rename record and the ticket keys in scripts/handover and scripts/eval were ruled by class, not read one by one.
Planted control: (decision 756) added to a setup.js string → the check fails with public/setup.js: decision 756. Removed → 2 pass, 0 fail. Before the fix it failed on 9 hits in setup.js.
Card, before: No role map: decision 525 default Card, after: No roles set: the defaults apply. Only the himmel graph pass uses auto, on any configured account. The judge runs on the subscription. A run that names A, B or C is not affected. To let an account serve a role, use Edit roles.
The full before and after table is in the PR body.
Screenshot: attached, configure-card-stub-keyring.png: stub keyring, not the live service, through the Playwright e2e harness.
Next slices the report suggests: the decision 525 stderr lines (scripts/lib/api-roles.mjs, scripts/api-lane/claude-api.sh); himmelctl gaps printing keys; himmel-doctor.sh messages; plugin descriptions; the docs pages.
To resolve before those docs slices: decision 449 is recorded as "vm hermetic", while the docs cite it for the Luna graph tasks being off by default. Decisions 99 and 223 were not found in the decisions directory by one grep and one qmd query, so trace or restate them before dropping the citation.

### Yotam Leopold — 2026-11-07T05:20:41.949+0100

PR #4881 (yotamleo-org/Himmel) merged @ 0ae92fc2d8fde32978a4a4a710bd23b9ad485269 as a partial merge; the ticket is not complete. Remaining: README, docs and CLI text slices from the audit report, on HIMMEL-9487

### Yotam Leopold — 2026-11-07T05:21:09.108+0100

PR 4881 merged as cfaa343d3e1b00b5004ff3a7f2efea644fb60288: the Configure card and the public-text check. This ticket is not complete: the README, docs and CLI text slices from the audit report remain.

### Yotam Leopold — 2026-11-07T07:48:04.633+0100

PR #4894 (yotamleo-org/Himmel) merged @ 58393d9f8743cbea260df221603ee33cea525f73 as a partial merge; the ticket is not complete. Remaining: README, docs, CLI and plugin text slices from the audit report, on HIMMEL-9487.

### Yotam Leopold — 2026-11-07T07:48:23.940+0100

Slice 2 merged: PR 4894, merge commit 32567df5493f3a5fef762dfe9a069cb6567793e6. The role-map invalid and entry-ignored lines in scripts/lib/api-roles.mjs and the policy-refusal line in scripts/api-lane/claude-api.sh now say what happens and what to do next, with their pins updated.
For the docs slice: docs/internals/api-lane.md line 161 still reads "A role with no entry stays on decision 525 too." Reword it in plain words there. This ticket stays open for the README, docs, CLI and plugin text slices.

### Yotam Leopold — 2026-11-07T12:28:05.766+0100

PR #4907 (yotamleo-org/Himmel) merged @ 8263deff2ce93829d9c0b2937102769150692a2a as a partial merge; the ticket is not complete. Remaining: plugin descriptions, himmel-doctor text, the other docs pages and the planted-string guard, on HIMMEL-9487.

### Yotam Leopold — 2026-11-07T12:28:29.916+0100

Slice 3 merged: PR 4907, merge commit 6e87c2b2154f000b6071ad920c6c28a5f6efda92.
- docs/internals/api-lane.md: the decision 525, 526 and 664 citations are gone (two headings, the role-map bullets, line 161 included); the text says what the default does. 8 lines with a decision number before, 0 after.
- himmelctl gaps: the reference-only rows print their label without the ticket key (12 printed keys before, 0 after); the key stays in tbd-delta.json and in --json. test-wizard-gaps.sh pins the new text, RED then GREEN.
- README.md: no internal reference found; no change.
Rationale moved out of the page: specs/audits/HIMMEL-9487-slice-3-moved-rationale-2026-11-07.md in the state repo.
The ticket stays In Progress. Remaining: plugin descriptions, himmel-doctor text, the other docs pages and the planted-string guard.

### Yotam Leopold — 2026-11-07T14:05:24.474+0100

PR #4913 (yotamleo-org/Himmel) merged @ e73d4cd707e208010f726943265d052778906841 as a partial merge; the ticket is not complete. Remaining: HIMMEL-9487 stays open for the plugin descriptions (worker N5077, next slice), the docs/commands-catalog.md and docs/tooling-catalog.md hits (held by PR 4891), and any CLI text slices, plus the carried items listed under ## Remaining above.

### Yotam Leopold — 2026-11-07T14:06:03.429+0100

Slice 4 merged: PR 4913, merge commit 8a3d20748e3af7eb82e8b61df1efa57eb5639ca1.
- 11 docs pages no longer cite decision numbers, dated operator rulings or RETASK in prose. Each rule is still stated in plain words.
- Rationale moved out of the pages: specs/audits/HIMMEL-9487-slice-4-moved-rationale-2026-11-07.md in the state repo.
The ticket stays open. Remaining: plugin descriptions (next slice), the docs/commands-catalog.md and docs/tooling-catalog.md hits (held by PR 4891), and any CLI text slices. Also carried from this slice:
- glossary.md lines 89 and 91-92 need wording fixes.
- RETASK still appears in prose at glossary.md lines 163 and 393 and at commands-catalog.md line 150.
- The operator-decision-pending heading in new-machine.md is still to rename.
- operator-conventions.md line 214 needs editing, together with its ALLOW row in the dropped-terms test.

### Yotam Leopold — 2026-11-07T15:49:15.612+0100

PR #4916 (yotamleo-org/Himmel) merged @ 2b52b5ec793f8bc30da0bec4614dc26a1b5d3d3c as a partial merge; the ticket is not complete. Remaining: himmel-ops plugin.json description (after PR 4905), luna template marketplace description (after PR 4859), himmel-doctor.sh printed text and its guard row (after PR 4761), the other docs pages, and the tbd-delta and ui.md moves, on HIMMEL-9487.

### Yotam Leopold — 2026-11-07T15:49:51.605+0100

PR #4916 squash-merged to main as b91ae459b7dc5f648bdc6b6ae896e0b9f0b43b92. Plugin descriptions in marketplace.json, himmel-guard and qmd no longer carry ticket keys or ruling notes, and scripts/config-ui/tests/public-text.test.ts now fails when a decision number, ticket key or worker label returns to any tracked marketplace.json or plugin.json description. The ticket stays In Progress for the remainder listed above.

### Yotam Leopold — 2026-11-07T17:38:10.252+0100

Slice 5 (worker N5114), step 1: the audit scan re-run on origin/main 2377a6bae, before any slice-5 edit.
Command: python3 -I public-text-scan.py hits-before.tsv from a checkout root (the audit's Appendix script).
Totals: docs-user 455 hits (audit base: 525), all surfaces 2155.
docs-user hits per file:
| File | Hits | Slice 5 | |---|---|---| | docs/migration/renamed-identifiers.md | 340 | keep (dated migration record) | | docs/tooling-catalog.md | 37 | excluded (held by PR 4891) | | docs/glossary.md | 29 | in scope (24 ticket keys, 5 RETASK) | | docs/setup/operator-profile-tbd-delta.md | 15 | excluded (the move is the chief's call) | | docs/ui.md | 13 | in scope (rewrite ledger moves out) | | docs/third-party-licenses.md | 9 | keep (licence provenance rows) | | docs/commands-catalog.md | 7 | excluded (held by PR 4891) | | docs/telegram-bridge.md | 2 | keep (N-label names the bot command's argument) | | docs/setup/new-machine.md | 1 | in scope (operator decision pending heading) | | docs/token-economy.md | 1 | in scope (its anchor link) | | docs/operator-conventions.md | 1 | excluded (ALLOW row in the dropped-terms test) |
Every other page in this slice's write list (architecture, cadences, configuration, contributing, daily-loop, himmel-bus, jira-projects, jarvis-subsystems, launchers, license-audit, system-design, luna/*, setup/cli-proxy-lane, cloud-environment, install, updating) has 0 hits: earlier slices cleaned them.

### Yotam Leopold — 2026-11-07T17:50:09.079+0100

Slice 5 (worker N5114): PR 4928 is open at 8a80f0da4. These are the after-counts from the same scan.
| File | Before | After | |---|---|---| | docs/glossary.md | 29 | 4 (3 RETASK on the rows that define the keyword; line 446 pinned in the ALLOW list of the dropped-terms test) | | docs/ui.md | 13 | 0 | | docs-user total | 455 | 417 | | all surfaces | 2155 | 2117 |
- The doc-rewrite ledger in docs/ui.md and every dropped key are now in specs/audits/HIMMEL-9487-slice-5-moved-rationale-2026-11-07.md in the state repo.
- Decisions 99 and 223 are traced, not restated. 99 is the version-convergence policy approval: HIMMEL-3411-N3063 handover, line 22; its P2 is the intake gate. 223 is the claudex default of gpt-6.1-sol at xhigh: console-decisions-2026-10-25.md:1.
- Review round 1 found two stale claims on reworded lines, both now fixed. The HIMMEL-8150 fleet-cap mismatch is resolved, and the ci:go release has shipped.
- Still open: new-machine.md:1543 together with its two links, because tooling-catalog.md is held by PR 4891. Also the glossary line 446 and operator-conventions.md:214 lines, which need their ALLOW rows edited too. The other pages that PR 4891 holds, and the tbd-delta move, also remain.

### Yotam Leopold — 2026-11-07T18:55:49.384+0100

PR #4931 (yotamleo-org/Himmel) merged @ 26dbfa1693a21f87ad096eedccf2282b780b823e as a partial merge; the ticket is not complete. Remaining: HIMMEL-9487 stays open for: the new-machine.md "operator decision pending" heading with its token-economy.md and tooling-catalog.md links; operator-conventions.md:214 together with its ALLOW row in test-docs-dropped-terms.sh; the docs/tooling-catalog.md and docs/commands-catalog.md hits, held by PR 4891 (including commands-catalog.md "Owner of the rewrite: HIMMEL-7213"); the dead PARKED-BANK row at test-docs-dropped-terms.sh:532, which can no longer fire; the operator-profile-tbd-delta.md and tbd-delta.json move; the himmel-doctor.sh printed text (PR 4761); the himmel-ops plugin.json description; and the luna template description (PR 4859).

### Yotam Leopold — 2026-11-07T18:56:37.894+0100

Slice 5 merged: PR 4931, squash commit 6ed36a776998ab6b960b365057e426dd15576df6 (it replaces the closed PRs 4928 and 4930).
- docs/glossary.md: 29 hits before, 3 after. All 3 are the defining RETASK rows, kept on purpose.
- docs/ui.md: 13 hits before, 0 after. The entry-page table now shows only page and audience; its owner keys and the rewrite ledger moved to specs/audits/HIMMEL-9487-slice-5-moved-rationale-2026-11-07.md in the state repo.
- docs-user total: 455 before, 416 after.
- The overlap-map row in the glossary lost its key, and its pinned copy in test-docs-dropped-terms.sh changed with it.
- test-ui-doc-actions.sh now checks the audience only.
- Gate bug found on the way: HIMMEL-9551. It is proposed for v1.1.3 and its intake request is queued.
The ticket stays In Progress. What remains is the Remaining line in the merge comment above.

### Yotam Leopold — 2026-11-07T22:35:26.434+0100

PR #4941 (yotamleo-org/Himmel) merged @ 3952dea9ff6567ef74ba1b55f2782bb51838d4e6 as a partial merge; the ticket is not complete. Remaining: HIMMEL-9487 stays open for: the docs/tooling-catalog.md hits, including the line-59 security-guidance anchor, and the docs/commands-catalog.md hits (N5150, HIMMEL-9228); the operator-profile-tbd-delta.md and tbd-delta.json move; the himmel-doctor.sh printed text (PR 4761); and the luna template marketplace description (PR 4859).

### Yotam Leopold — 2026-11-07T22:35:55.383+0100

Slice 6 merged: PR #4941, squash merge commit caabcfa01bdf335eba8bb765d8043090a245c98c on main. The ticket stays open for the items on the Remaining line above.

### Yotam Leopold — 2026-11-08T04:02:53.772+0100

PR #4959 (yotamleo-org/Himmel) merged @ 2cb358a870366d6a883b23e585018f835c45add7 as a partial merge; the ticket is not complete. Remaining: HIMMEL-9487 stays open for: the docs/tooling-catalog.md hits, including the line-59 security-guidance anchor, and the docs/commands-catalog.md hits (N5150, HIMMEL-9228); the operator-profile-tbd-delta.md and tbd-delta.json move; the himmel-doctor.sh printed text (PR 4761); and the luna template marketplace description (PR 4859).

### Yotam Leopold — 2026-11-08T10:47:00.792+0100

PR #4994 (yotamleo-org/Himmel) merged @ 5a5a87c31c8a62985184b7031cfd06b2b3eac10f as a partial merge; the ticket is not complete. Remaining: HIMMEL-9487 stays open for: the operator-profile-tbd-delta.md and tbd-delta.json move; the himmel-doctor.sh printed text (PR 4761); and the luna template marketplace description (PR 4859).

### Yotam Leopold — 2026-11-08T10:47:39.347+0100

PR #4994 squash-merged to main as 140e0df1a7963e89dc7d715ce54c5928b05d52cf (worker N5279). The two catalogs now carry no decision numbers, dated rulings or RETASK in prose (audit scan: 26 catalog hits to 0). The moved rationale is in the state bucket at specs/audits/HIMMEL-9487-slice-8-moved-rationale-2026-11-08.md. PR #4994 replaces #4984, which was closed: its review marker could not clear after a lane switch, and that gate gap is filed as HIMMEL-9656.

### Yotam Leopold — 2026-11-08T14:25:27.120+0100

PR #5016 (yotamleo-org/Himmel) merged @ b119cbd2d864c7462f5414236ca8825d09bbf6c6 as a partial merge; the ticket is not complete. Remaining: HIMMEL-9487 stays open for: the himmel-doctor.sh printed text (PR 4761); and the luna template marketplace description (PR 4859).

### Yotam Leopold — 2026-11-08T14:26:01.468+0100

Slice 9 merged: PR #5016, merge commit dd618382f87258c405b8e991f694573c7a0624ff (partial merge, ticket stays In Progress).
- docs/setup/operator-profile-tbd-delta.md and scripts/himmelctl/tbd-delta.json carry no ticket keys. Each of the 12 rows has a plain-word state (covered by the wizard, planned, not planned), and himmelctl gaps prints that state with no key. Public-text scan on the two files: 27 hits before, 0 after.
- The row-to-ticket mapping moved to the state repo: specs/audits/HIMMEL-9487-slice-9-moved-rationale-2026-11-08.md.
- The two ticket-ref allow rows for these files are deleted; the lint passes on both files and fails on a planted key.
- Remaining: the himmel-doctor.sh printed text (PR 4761) and the luna template marketplace description (PR 4859).
