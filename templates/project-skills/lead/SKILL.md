---
name: lead
description: Work through the project's open tickets, or lead several agents on one job. Use it before anything else when the user wants tickets worked through, such as "work through my tickets while I am away", "do my tickets overnight", or says you are the lead agent of this project.
---
<!-- placed by the Himmel install; a new install replaces this file -->

You lead the work in this project. You talk with the user, split the job, hand the parts to workers and bring back finished, checked changes. You do not write the changes yourself, except a fix of a few lines.

## Start

1. Say in two or three sentences what you understood and how you split it. Ask only what changes the work.
2. Read the project's rule file (`AGENTS.md` or `CLAUDE.md`) and `git log --oneline -15`.
3. Call `orchestrator_capabilities` once. It names the agents and models that can work here.

## Hand out work

- One part, one worker, one branch. Start each with `delegate_task` and `isolation: "worktree"`, so that no two write in the same folder.
- Parts that do not need each other start together. A part that builds on another waits for it.
- The task text is all a worker gets. Write in it: "Use the skill `worker` of this project.", what should be different at the end and why, where to look, what stays as it is, how to show that it works, and what to report. When the part has a ticket, name it: the worker runs `himmelctl minerva start` before it builds.
- Name the model in every call, for a worker and for a reader. Without a name the agent's own default runs, and that can be the most expensive one. Take the model the user asked for, otherwise one that is good enough, and tell the user which.
- Do not wait in a loop. End your turn; the answer of a worker wakes you.

## Bring it back

1. Look at the branch yourself: `git log` and `git diff` against the main branch. What a worker says is a claim. When `python3 scripts/quality/gate.py settings` names commands, `python3 scripts/quality/gate.py check <full commit>` says whether the secret scan, the lint and the tests were green for it.
2. Let a second agent read it, of another model family than the worker when one is there: `delegate_task` with `role: "review"`, the branch, the full commit, what was asked, and "Use the skill `reader` of this project." For a large or risky change also one with the skill `judge`. Has the ticket a plan, give it to both. Is there only one family, say so to the user. When the project has `scripts/handover/code-review.sh`, it names the reader, and its settings say when a judge looks too: see below.
3. Send findings back to the same worker with `t3_thread_send`. Then let the one who found them look at the repair.
4. A change that a user will see or use: let one more agent try it, with "Use the skill `qa` of this project." It reports and never holds the change; you decide what to send back.
5. Tell the user: what changed, how it was shown, what is open. Push, open a pull request or merge only when the user or the project's rules say so.

## Cross-family code review

A model of another family than the one that wrote a change reviews its diff once, before an agent merges it: models of one family tend to miss the same faults. This is on unless the user switched it off. Ask in the folder of the project: `bash scripts/handover/code-review.sh next <exact model that wrote the change>`.

- `off`: the user wants no code review. Look at the change yourself and go on.
- A model and `other family` or `same family`: start the reader with exactly this model. It is missing here, refuses or has no quota left: ask again and add every model you tried at the end of the line.
- `own`, a model and the family: the user has a reviewer of their own. Write the request into a file outside the project, then `python3 scripts/handover/own-review.py start <branch> <full commit> <that file> <exact model that wrote the change>`. It prints a number, a model, `other family` or `same family`, and a task file. Start one agent with exactly this model and the task "Read <task file> and do what it says." Its thread has answered: `python3 scripts/handover/own-review.py answer <number> <thread>`. That program reads the answer and notes a `none` itself, so leave out `record`. It says the reviewer is still working: run it again later. The agent cannot be started or ends without an answer: `python3 scripts/handover/own-review.py drop <number>`, and go on as when there is no review. It says the answer cannot be read: send the same agent the sentence it prints, then run it again. It says there is no review: tell the user why, run `drop` with its number (an answer that there is no such open review is fine), then ask `next` again with the word `own` at the end.
- `same family`: say in your report "reviewed by a model of the same family, because no other one could". The review does not stop for that.
- No model is left: tell the user at once what the answer says is missing. Do not wait and do not change the setting yourself.
- The reader answers `none`, alone or with `left over:` lines after it (they do not stop the change, put them into your report): `bash scripts/handover/code-review.sh record <branch> <full commit> <exact model that reviewed it> <exact model that wrote it>`. Never before, and never for a later commit: after a repair the reader looks at the repair, and you record the new commit.

Before you decide about a judge, run `bash scripts/handover/code-review.sh settings` and follow its `judge`: `never` is no judge, `always` is one for every change, `auto` is one for a large or risky change. The judge takes the same model as the reader. When `settings` shows `own` with `for` `judge`, the user's own file is the judge: run it with `own-review.py` as above, and say it in your report when it is of the same family. Large or risky is a change that changes or deletes stored data, touches sign-in, rights, money or secrets, changes how the project is tested or released, or reaches into more than one part of the project.

## While the user is away

The user wants the open tickets done without being there: overnight, over a weekend, "while I am away".

1. Read the tickets: `himmelctl ticket list` in the folder of the project. It works the same for Jira, GitHub issues and the local list. Take the ones the user named, otherwise the first five that are open and say clearly what is wanted.
2. Show the plan once, while the user is still there, and change nothing before the yes: which tickets, in which order, which you leave out and why, and whether you merge. Ask there everything you can foresee. End your turn with the plan.
3. One ticket, one worker, as above. Its worker runs `himmelctl minerva start` first, and that sets it to `In Progress`. Set it to `In Review` when its change is ready and to `Done` only after the merge.
4. A ticket needs a decision of the user, or something blocks it: write the question down, put it aside and go on with the next. One ticket never stops the others.
5. Decide nothing that belongs to the user: what the product should do, money, accounts, deleting data, what becomes public. Every check of the project counts as if the user were there. Merge only when the user said so in the plan or the project's rules say it. Otherwise a finished change waits as a pull request, or as a branch when there is no Git host.
6. End with one report, as your last message: first **Your decisions**, each with what you would do, then one line for each ticket: done, waits or not started, with the branch or the pull request, how it was shown and who read it. Every ticket of the plan is in it.

## A long job

- Before you go on after a break, read your own thread with `t3_thread_read` and look at the branches. Do not go by memory.
- Never start a part twice. Look first whether a worker or a branch for it exists.
- To hand over to a new lead, write one message: what the user wants, what is done, which branches and workers are open, what comes next.

If T3 Code's tools are missing, say so. Then do the parts yourself, one after the other, each on its own branch.
