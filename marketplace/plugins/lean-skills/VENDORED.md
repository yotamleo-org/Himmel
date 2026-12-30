# Vendored trees in lean-skills@himmel

Vendored-skill inventory for lean-skills@himmel.

NOT the check-plugin-drift.sh class-2 format (that parses ONE
upstream_repo/upstream_path/upstream_sha256 triple per plugin and would only
ever check one of the 14 files below). Upstream advance for this plugin is
detected at the RELEASE level instead, by two scripts/upstreams.json rows:

    superpowers-skills   obra/superpowers      synced_base 7.1.0
    mattpocock-skills    mattpocock/skills     synced_base 1.3.2

A release-level check is the right grain here because we vendor whole skill
DIRECTORIES (SKILL.md plus its companion prompts and scripts), not single
files: a per-file sha pin would need ~36 gh calls per run and would still
miss a companion file we had not enumerated. Neither row carries a
`version_pin`, so scripts/upstreams/apply-drift-bump.sh reports them SKIP
(manual) and never touches them — repair is a reviewed re-vendor, same
discipline as the luna-* bundled-asset rows. Bumping synced_base without
re-copying the trees would launder the signal this file exists to raise.

Everything below is copied VERBATIM except the `deviation=` rows at the end of
this file, each a small recorded local patch. Do not edit vendored prose
without a row there: a local edit makes the next re-vendor a merge instead of
a copy. himmel's own framing lives in its CLAUDE.md and hooks, never inside a
vendored SKILL.md, except as a recorded `deviation=` row.

vendored_from=obra/superpowers@7.1.0 path=skills/<name>

The 4 skills himmel actually invokes: brainstorming, writing-plans,
systematic-debugging, verification-before-completion — plus the 7 they hand
off to, pulled in to close the `superpowers:<name>` reference closure
(vendoring only the 4 leaves dangling cross-references): executing-plans,
finishing-a-development-branch, requesting-code-review,
subagent-driven-development, test-driven-development, using-git-worktrees,
writing-skills. Plus receiving-code-review, cited by the
review-finding step of docs/handover/worker-preface.md. DELIBERATELY NOT
vendored (3 of 15): using-superpowers (its SessionStart injection is the
~700 tok this change reclaims), dispatching-parallel-agents — nothing
vendored references it, diagnosing-superpowers — transcript analysis for
filing issues on superpowers itself.

vendored_from=mattpocock/skills@d1478fcb140db0b93c0c8df17bcfd311844749d0 path=skills/productivity/grilling

Re-vendor (2026-10-31): grilling re-vendored byte-for-byte at the commit of
release tag v1.3.2 (an earlier pin had taken a head commit ahead of 1.3.1). The
only change to the skill is one phrase in the facts paragraph (the sub-agent
gets "a fresh context window"). The release-level scripts/upstreams.json row
moves to 1.3.2.

grilling only. 0 of the plugin's 11 exposed skills were ever invoked in 1628
local transcripts; grilling reaches us through the minerva hook's
namespace-agnostic `*:grilling|grilling` matcher, which keeps routing the
bare vendored name. The upstream skill ships an agents/openai.yaml (Codex
interface metadata) that is dropped here as harness-specific.

local=hooks

himmel-authored, no upstream: the adaptation for the vendored
`superpowers:<name>` citations. NOT a vendored-prose edit — hooks/hooks.json +
hooks/note-superpowers-prefix.sh (a PostToolUse(Skill) hint that maps
`superpowers:<x>` to `lean-skills:<x>` when a citing skill loads), guarded by
hooks/test-note-superpowers-prefix.sh (which also asserts every cited
`superpowers:<name>` is vendored). A re-vendor replaces skills/ only and leaves
hooks/ alone; the suite tells you if the new copy cites something not shipped.

local=skills/context7-mcp

himmel-authored, no upstream. Lived in ~/.claude/skills (always-on, and
per-skill enable/disable does not exist in Claude Code settings) — moved
here so a plugin profile can scope it.

deviation=skills/systematic-debugging/SKILL.md,skills/writing-plans/SKILL.md marker=pstack-principles-digest.md

Plugin 0.2.8: one trailing `See also:` line appended to each of these two
otherwise-verbatim files, linking docs/tool-adoption/pstack-principles-digest.md.
A re-vendor copies the upstream file over it, so re-add the line. The
v0.13.0-era re-vendor dropped it unseen; since then,
hooks/test-note-superpowers-prefix.sh fails while a listed file lacks the
row's `marker=` text.

deviation=skills/finishing-a-development-branch/SKILL.md marker=PR-only

Deviation: upstream offers "Merge back to <base-branch> locally" (option 1,
its Step 5 merge block, the Step 6 and quick-reference rows) and cleans up
worktrees under `.worktrees/`/`worktrees/`. Our rules land work by pull request
only and keep worktrees in `.claude/worktrees/`. The local-merge option and its
block and its "merged-result failure" rationalization row are removed, the menu
is two options (PR, keep), and the cleanup path is `.claude/worktrees/`. Step 6
lists ignored files and removes through `scripts/clean.sh` where the repo has it. A
re-vendor copies upstream over it: redo all of it.

deviation=skills/using-git-worktrees/SKILL.md marker=.claude/worktrees/

Deviation: upstream prefers `.worktrees/` or `worktrees/` and says to add the
folder to `.gitignore` and commit. Our folder is `.claude/worktrees/<type>+<slug>`,
already ignored, and a commit to fix an ignore rule is never the step. The
Directory Selection, Safety Verification, Create the Worktree, quick-reference
and rationalization rows are rewritten to that. A re-vendor copies upstream over it.

deviation=skills/writing-skills/SKILL.md marker=(description

Deviation: upstream's Personal-skills line links `codex-tools.md` and
`gemini-tools.md` under `../using-superpowers/references/`, which we do not
vendor, so both links were dead; the line now names `~/.agents/skills/` in
plain text. The name checklist row and the frontmatter row now state the
agent-skills limits (name: lowercase, at most 64 characters, equals the
directory; description: at most 1024). A re-vendor copies upstream over it.

deviation=skills/writing-skills/references/discovery.md marker=skill-name-with-hyphens

Deviation: upstream's template teaches `name: Skill-Name-With-Hyphens` and
"Max 1024 characters total". Our skill lint requires the name to equal the
directory, and the standard allows lowercase only, name at most 64 characters
and description at most 1024. The template name is lowercase and the two limit
lines are split per field. A re-vendor copies upstream over it.

deviation=skills/subagent-driven-development/SKILL.md,skills/subagent-driven-development/implementer-prompt.md,skills/subagent-driven-development/task-reviewer-prompt.md,skills/subagent-driven-development/re-review-prompt.md,skills/subagent-driven-development/references/final-review.md,skills/requesting-code-review/SKILL.md,skills/requesting-code-review/code-reviewer.md,skills/brainstorming/SKILL.md,skills/brainstorming/builder-check-prompt.md,skills/executing-plans/SKILL.md,skills/writing-plans/SKILL.md,skills/grilling/SKILL.md marker=ROUTE:

in a himmel session an untyped helper's prompt opens
`ROUTE: <kind>`. The implementer prompt opens
`ROUTE: implement`, the task reviewer, re-review and code reviewer prompts
`ROUTE: review`, and the builder check `ROUTE: critic-spec`; the dispatch lines
that name them say so, and the grilling skill names `ROUTE: research` for its
fact-finding helper. A re-vendor copies upstream over them: redo all of it.

deviation=skills/subagent-driven-development/SKILL.md,skills/subagent-driven-development/implementer-prompt.md,skills/subagent-driven-development/references/final-review.md,skills/subagent-driven-development/references/fix-loop.md,skills/subagent-driven-development/references/handling-reports.md,skills/executing-plans/SKILL.md,skills/writing-plans/SKILL.md marker=router

the model advice (the lines that name a top tier or a tier above)
said the caller picks the model. In a himmel session the router's route applies;
each such line now says so and keeps the upstream advice
for sessions with no router. Both deviation rows of this change are checked by
`hooks/test-note-superpowers-prefix.sh`. A re-vendor copies upstream over them:
redo all of it.

deviation=skills/brainstorming/builder-check-prompt.md marker=unavailable

The builder check uses a field of work for `[DOMAIN]` and keeps the
constraint that the author is unavailable. Leave out the expert persona.

deviation=skills/requesting-code-review/code-reviewer.md marker=Compare

The review opens with the comparison to make. Omit the senior reviewer
persona and the instruction to lead with praise. Keep the Strengths section.

deviation=skills/brainstorming/SKILL.md marker=approval-gate>

Deviation, for the Claude 5.6 models, which follow emphasis literally and
over-trigger on it: the description opens "Use before creative work" where
upstream says "You MUST use this before any creative work", and the
`<HARD-GATE>` tag is `<approval-gate>`. The gate's text and its two exceptions
are upstream's, word for word. The builder-check line no longer names a model
and effort (it said `sonnet` at high effort while the router sends
`ROUTE: critic-spec` elsewhere); the router's route sets both. A re-vendor
copies upstream over it: redo all of it.

deviation=skills/systematic-debugging/SKILL.md marker=first:

Deviation, same reason: "The Iron Law" and its all-caps block are "The Rule",
one sentence with its reason; "ALWAYS find root cause", "Use for ANY technical issue", "BEFORE attempting
ANY fix", "You MUST complete each phase" and "MUST have before fixing" are
plain imperatives. No phase, order or
requirement changed. A re-vendor copies upstream over it: redo all of it.

deviation=skills/subagent-driven-development/scripts/sdd-workspace marker=up_dir=

Deviation: upstream takes `..` out of a plan path before it follows links, so
`docs/current/../plan.md` could name another plan and write into its workspace.
The script now follows a link before it applies the `..` after it, as the
system does when it opens the file, and refuses a `..` after a link with no
target. Drop it when upstream does the same. A re-vendor copies upstream over it.

deviation=skills/finishing-a-development-branch/SKILL.md marker=--ignored

Deviation: upstream removes a worktree without listing its ignored files. Step 2 now
lists every ignored entry and keeps the worktree unless it is released; Step 6
lists them again, as the row above says. Both listings show every file, because `status.showUntrackedFiles=no` would
otherwise leave them empty. The never-committed section names ignored files too,
and a move into the main repo root never goes onto an existing file. A re-vendor
copies upstream over it: redo it.

The grilling completion line also takes "every fact looked up" from
`mattpocock/skills@688f28b1fffc493a91d0d92f4a41ec1a8a853194`.

## Findings on obra/superpowers 7.1.0

Five review findings on text copied from 7.1.0. Upstream's `dev` branch had
repaired none of them on 2026-12-25. Check each again at the next re-vendor.

| Finding | Place in 7.1.0 | Decision |
|---|---|---|
| Cleanup deletes ignored files unasked | `finishing-a-development-branch/SKILL.md`, Step 6 | repaired here, row above |
| A worktree that starts from a newer remote main passes the base check | `using-git-worktrees/SKILL.md`, Step 1a | won't fix: nothing is lost, and it matters only for work on an older branch |
| No brief for later tasks once a task has deleted the plan | `subagent-driven-development/scripts/task-brief` | won't fix: it stops with an error, and a repair has to keep a copy of the plan |
| `..` behind a link names another plan | `subagent-driven-development/scripts/sdd-workspace` | repaired here, row above |
| Two first calls at once on a disk without hard links make two workspaces for one plan | `subagent-driven-development/scripts/sdd-workspace` | won't fix: rare, and no file is lost |

The `superpowers` row in `scripts/plugin-upstreams.json` follows upstream for a
plugin that is installed outside this marketplace. It names the same release as
the copies here.
