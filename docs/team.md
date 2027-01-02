# Meet the team

Audience: anyone reading a shift board or a morning report who wants to know who made a decision, on which model, and what that role may do.

You work with one Claude session in your project. When you hand himmel a list of tickets, a few more roles join it. Each card below is built by `scripts/docs/gen-team-page.sh` from the files that define the role, and quotes them; a word in square brackets replaces an older name. Open a card to read it.

<details>
<summary>The chief</summary>

- **Its job:** “The operator's chief of staff: a persistent, operator-facing session that owns the shift.”
- **Model tier:** Claude Opus 5.6
- **What it may do:** “It holds the queue lock on its own document.” “It dispatches workers, watches the fleet, answers their questions and brings you only the calls that need you, and does no implementation itself.”
- **What it never does:** “The chief writes no code itself.”
- **Where it runs:** “you ship from and always run in the himmel clone”
- **Defined in:** `docs/handover/chief-template.md`, `docs/glossary.md`, `docs/internals/lane-calibration.md`, `docs/handover/running-a-chief.md`

</details>

<details>
<summary>Workers</summary>

- **Its job:** “You are a worker: one ticket, one worktree, one PR, dispatched by a chief session.”
- **Model tier:** Sonnet 5.6, default implementor for well-specified impl briefs
- **What it may do:** “You own the change until it is on main.” “A worker has kinds: an implementing worker (implements and ships), a relay, and a judge session.”
- **What it never does:** “Nobody pushes to main.” “Never call `AskUserQuestion`.”
- **Where it runs:** “T3 threads with their own worktrees and PRs”
- **Defined in:** `docs/handover/worker-preface.md`, `docs/handover/worker-preface-native.md`, `docs/handover/worker-preface-claudex.md`, `docs/handover/worker-preface-openrouter.md`, `docs/internals/lane-calibration.md`, `AGENTS.md`, `docs/glossary.md`, `docs/handover/running-a-chief.md`

</details>

<details>
<summary>The reviewers</summary>

- **Its job:** “Every change is reviewed twice before its pull request opens.”
- **Model tier:** The review is a real cross-check when the reader and the judge come from another model family than the one that wrote the change, for example GPT through Codex on a change that Claude wrote.
- **What it may do:** “A reader looks for faults in the change.” “The review is over when both answer `none` on the same commit.”
- **What it never does:** “Neither of them wrote the change, and both only read.”
- **Where it runs:** “The install copies in the merge gate's reviewer check and the reviewer list, and `/himmel-ops:pr-check` from the `himmel-ops` plugin reviews the branch you are on.” “The `/pr-check` command ships with the himmel checkout, not your project.”
- **Defined in:** `docs/guide/second-model-review.md`, `.claude/agents/reader.md`

</details>

<details>
<summary>The judge</summary>

- **Its job:** “Says whether a change does what its ticket asks and whether its proof shows it.”
- **Model tier:** opus
- **What it may do:** “Your job: you read, you verify, you write one verdict, and you stop.”
- **What it never does:** “You do not implement, you do not open or push a PR, and you do not merge.”
- **Where it runs:** “a read-only session of its own, for example a T3 Code thread on another model family” “an in-process child”
- **Defined in:** `.claude/agents/judge.md`, `.claude/agents/judge-ro.md`, `docs/handover/judge-preface.md`, `docs/glossary.md`

</details>

<details>
<summary>The release manager</summary>

- **Its job:** “Your job: you rule every placement that touches the release R, report its burn-down and tag readiness, and advise the chief on idle workers.”
- **Model tier:** The release manager makes no model call: the model judge is removed and the door places every request.
- **What it may do:** “The release manager keeps STATUS, BURN-DOWN and READY.”
- **What it never does:** “You do not implement, open or push a PR, merge, review a PR, or transition a ticket.”
- **Where it runs:** “No release-manager session waits between batches: each `rm-run` takes the lease as its own run record under `release/<R>/rm-runs/` and releases it, and a held lease refuses a second batch.”
- **Defined in:** `docs/handover/rm-preface.md`, `docs/handover/chief-sections/release-manager.md`

</details>

Not on the team: `.claude/agents/auditor.md` is a chief helper agent: it runs read-only audit and research for the chief; it holds no seat in a shift; `.claude/agents/brief-drafter.md` is a chief helper agent: it drafts briefs and workers.json for the chief; it holds no seat in a shift; `.claude/agents/closure-critic.md` is a chief helper agent: it red-teams one spec or plan for a closure round; it holds no seat in a shift; `.claude/agents/closure-writer.md` is a chief helper agent: it applies one closure round's findings to a spec or plan in place; it holds no seat in a shift; `.claude/agents/comment-sicko.md` is a tool agent: any session may spawn it to delete comments; it holds no seat in a shift; `.claude/agents/edit-runner.md` is a chief helper agent: it applies an edit list for the chief; it holds no seat in a shift; `.claude/agents/haiku-worker.md` is a tool agent: any session dispatches it for Haiku leaf work that cannot spawn; it holds no seat in a shift; `.claude/agents/page-reviewer.md` is a chief helper agent: it reviews one docs page for the chief; it holds no seat in a shift; `.claude/agents/ticket-auditor.md` is a chief helper agent: it audits tickets for the chief; it holds no seat in a shift; `docs/handover/consult-preface.md` is a one-question helper the chief starts when a worker needs a skill its profile lacks; it answers that worker's question and stops, so it is part of the worker's ask, not a seat.
