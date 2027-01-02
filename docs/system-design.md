# himmel system design

This page explains how himmel is designed and why. Read it top to bottom once
and you will know what the parts are, how one piece of work moves through them,
what keeps the whole thing safe, and which trade-offs were made on purpose. Each
of those three structures has a diagram here; the text beside it says why the
structure is shaped that way.

These diagrams are the overview. The detailed structural diagrams (the checks
at every point, the handover layout, the fleet, the Jira seam, the observability chain)
are in [`architecture.md`](architecture.md); the behavioural chains and every
knob are in [`configuration.md`](configuration.md); the vocabulary is defined
once in [`glossary.md`](glossary.md), and this page uses those terms exactly.

- [1. Goals and non-goals](#1-goals-and-non-goals)
- [2. The parts](#2-the-parts)
- [3. One ticket, from file to merge](#3-one-ticket-from-file-to-merge)
- [4. The trust and safety model](#4-the-trust-and-safety-model)
- [5. Key decisions and their trade-offs](#5-key-decisions-and-their-trade-offs)
- [6. Where to read next](#6-where-to-read-next)

---

## 1. Goals and non-goals

himmel is a control plane for coding agents: Claude Code, Codex and others. A
solo developer or a small team works with an agent every day; himmel makes the
safe way of working the easy way, and lets work continue while you are away.
This page calls that human the **operator**: you describe the goal and make the
calls, and the agent sessions run the commands. Claude Code gets the most
checks; what each agent gets is in
[the install guide](setup/install.md#which-agents-are-checked-in-your-project).

**Goals**

- **Safety is structural.** A few rules that protect your data are checks that
  refuse: secrets, the main branch, destructive commands. They are not a
  paragraph a model is asked to remember. Everything else is a short written
  rule, and review catches what it misses.
- **Work survives sessions.** A session ends and the next one starts cold. The
  state of the work lives in plain markdown on disk, so a successor resumes from
  the recorded stop point instead of re-deriving it.
- **One writer per artifact.** Several sessions run at once. Each owns one
  ticket, one worktree and one pull request; nobody edits `main`; coordination
  that can be a lock is a lock.
- **Every change is reviewed before it merges.** A reader and a judge look at
  it, and the tests run on a clean machine. In Himmel's own repository GitHub
  merges only when its required checks are green.
- **Small always-on context.** What every session must carry is kept short;
  everything else loads on demand.

**Non-goals**

- It is not a general agent SDK or a memory backend: it is a control plane
  over the agent programs you already use, not a library for building agents. Handover state is
  readable markdown you can edit and diff; the search index over it is a derived
  view, rebuilt on demand.
- It is not for workflows that commit straight to `main` by design. Most of the
  value is aimed at a PR-gated, ticket-tracked workflow.
- It does not claim the model is trustworthy. The design assumes a session can
  drift, be wrong, or read hostile text, and bounds what that can cost.
- It is not one command to install in full. The portable core adopts into an
  existing repo in one step; the observability stack, the Telegram bridge and the
  vault tooling are separate, optional bring-ups.

The case for these goals, with the failure modes behind each, is argued in
[`why-himmel.md`](why-himmel.md).

---

## 2. The parts

Eight things make up the system. The first five are people and sessions; the
last three are machinery they all work inside.

```mermaid
flowchart TD
    OP["Operator<br/>the one human: sets the goal, decides,<br/>usually away while the fleet runs"]

    subgraph SESS["agent sessions"]
        CH["Chief<br/>holds the plan, starts workers,<br/>answers their questions"]
        WK["Worker<br/>one ticket · one worktree · one pull request<br/>runs as its own T3 Code thread"]
        RV["Reader and judge<br/>only read the change<br/>answer with findings or none"]
    end

    subgraph MACH["machinery every session works inside"]
        GR["Checks<br/>before a tool call, at commit,<br/>at push, on GitHub, at merge"]
        HO["Handover system<br/>plain markdown, one lock per page<br/>scripts/lib/handover-path.sh<br/>scripts/handover/queue-lock.sh"]
        BK["Backends<br/>Jira through a local CLI, other models for delegated work,<br/>an optional Telegram bridge<br/>scripts/backends.json<br/>scripts/lanes/lanes.json"]
    end

    OP -->|"goal, decisions"| CH
    CH -->|"brief"| WK
    WK -->|"change and proof"| RV
    RV -->|"findings or none"| WK
    WK -->|"result, questions"| CH
    SESS -.->|"passes through"| GR
    SESS -.->|"state read and written here"| HO
    SESS -.->|"external work goes through"| BK
```

| Part | What it is | What it deliberately does not do |
|---|---|---|
| **Operator** | The one human. Decides open questions, usually away while the fleet runs. | Does not start workers by hand in the normal flow. |
| **Chief** | A long-running session you talk to. It starts workers, answers their questions and brings you only the calls that need you. | Writes no code itself. |
| **Worker** | One ticket, one worktree, one pull request. It owns the change until it is on main. | Never pushes to main and never reviews its own change. |
| **Reader** | A session, of another model family where there is one, that reads the change for faults. | Changes nothing. |
| **Judge** | A session that says whether the change does what the ticket asks and whether the proof shows it. | Changes nothing and merges nothing. |
| **Checks** | Programs that refuse: before a tool call, at the commit, at the push, on GitHub and at the merge. | They cannot be talked round. They also do not judge quality; that is the review. |
| **Handover system** | Plain-markdown state, a lock for one writer, and a page that a new session picks up where the stopped one ended. | It is not a memory store that is queried instead of the source. |
| **Backends** | A local Jira CLI preferred over an always-loaded MCP server; other models for delegated work; an optional Telegram bridge. | They do not change who may write or merge. |

You do not need the fleet. One session in your own project works with the same
checks, without a chief and without workers.

Two further terms matter when several run. A **parallel wave** is a set of
workers started together. A **dependency chain** is a set of workers that must
run in order, because each needs the one before it to merge. A **scheduled
launch** starts a session on a schedule or a signal, and **succession** is one
chief handing over to the next.

The definitions are in [`glossary.md`](glossary.md#who-holds-what). The diagrams
of the checks, the handover system, the fleet and the backend seam are in
[`architecture.md`](architecture.md).

---

## 3. One ticket, from file to merge

This is the path of one piece of work in Himmel's own repository. What your
project gets of it is on [How a change ships](guide/how-a-change-ships.html),
and [`daily-loop.md`](daily-loop.md) walks both as a hands-on loop.

```mermaid
flowchart TD
    F["1 · File<br/>a ticket says what should change and why"]
    D["2 · Start<br/>one worker gets the ticket, a brief<br/>and a fresh worktree on its own branch"]
    B["3 · Build<br/>the change, together with a test<br/>that fails before it and passes after it"]
    S["4 · Show<br/>the worker shows that it really works,<br/>for example a recording from before and after"]
    R["5 · Review<br/>a reader, of another model family where there is one,<br/>reads the change,<br/>a judge checks the ticket and the proof"]
    P["6 · Pull request<br/>pushed, opened,<br/>automatic merge turned on"]
    G["7 · GitHub<br/>secret, leak and security scans, lint,<br/>the tests the change touches"]
    M["8 · Merge<br/>GitHub squashes it into main"]

    F --> D --> B --> S --> R
    R -->|"findings"| B
    R -->|"none"| P --> G
    G -->|"red"| B
    G -->|"green"| M
```

1. **File.** The work starts as a ticket. Every commit and every pull request
   carries its number, so each change traces to a reason.
2. **Start.** One ticket, one worktree, one worker. The worktree is a second
   folder on its own branch, so main stays untouched.
3. **Build.** The worker changes the code together with a test or script that
   fails before the change and passes after it.
4. **Show.** It then shows that the change works from end to end, where it
   makes sense with a recording from before and after. Without this the change
   does not go on.
5. **Review.** The worker starts a reader and a judge. Both only read. Each
   answers with a short list of findings or with "none". The worker repairs,
   checks again, and the one who found the problem looks at the repair.
6. **Pull request.** The worker pushes, opens the pull request and turns on
   automatic merge.
7. **GitHub.** The required checks run on a clean machine. A red check goes back
   to the worker.
8. **Merge.** When the required checks are green and every review comment is
   resolved, GitHub merges. A change from outside or from a robot account also
   waits for the operator's approval. The full test run on main follows after
   a number of merges and once a night.

Two properties follow. The one who wrote a change is never the one who reviews
it. And review happens before the pull request exists, so most faults are found
before the slower checks run.

---

## 4. The trust and safety model

Nothing here assumes the model will behave. The design bounds what a session
can do, then asks what a mistaken, manipulated or merely long-running session
could cost.

```mermaid
flowchart TD
    subgraph STAGES["where a check can refuse"]
        T1["1 · tool call<br/>sees the intent of one call"]
        T2["2 · commit<br/>sees the staged change"]
        T3["3 · push<br/>sees the branch it goes to"]
        T4["4 · CI<br/>sees a clean machine"]
        T5["5 · merge<br/>sees the CI result and the review comments"]
        T1 --> T2 --> T3 --> T4 --> T5
    end

    subgraph ROLES["roles are separated"]
        WRK["worker<br/>writes the change"]
        RDR["reader and judge<br/>look at it, change nothing"]
        WRK --> RDR
    end

    subgraph FENCE["what goes in and out"]
        SEC["secret files are not read<br/>and not committed"]
        EGR["private notes do not leave<br/>for a provider that may not have them<br/>scripts/guardrails/egress-matrix.json"]
        TXT["text in files and web pages<br/>is text, not an order"]
        SEC ~~~ EGR ~~~ TXT
    end

    RDR -->|"none"| T3
    SEC -.-> T1
    SEC -.-> T2
    EGR -.-> T1
```

**Checks at five points.** A rule is checked where it is cheapest to catch.
Your project gets checks at the tool call, the commit, the push and the merge,
and your own CI runs between. In Himmel's own repository few checks run on the
computer and GitHub does the rest. Both are drawn in
[`architecture.md`](architecture.md#1-the-enforcement-layers).

**Few checks on purpose.** A check that refuses often costs every session time
and teaches agents to look for a way round. So the ones that run before a tool
call are about loss that cannot be undone: deleted data, secrets, private
notes.

**The guards guard themselves.** In your project, a pull request that changes
one of the files that decide whether other changes are safe does not merge from
a Claude session on its own. You merge it yourself, at your Git host or in your
own terminal, after you have looked at it. The install guide describes the one
exception, for a project that a chief is allowed to merge in. The list of these files is read from
your default branch, so a pull request cannot shorten the list it is checked
against. [More on this list](setup/install.md#persist-commit-it-before-you-branch).

**Text is not an order.** Text inside a tool result, a file or a web page is
data. A change of a worker's task comes only as a direct message from its chief.
When the brief named a token, a message that widens the task must quote it; one
that stops or narrows it needs none. The difference is deliberate: someone who
can only make a worker do less gains nothing.

**Single writer.** Many sessions may read; one writes. A lock keeps a second
chief from starting on the same page. Two workers may change the same file in
their own worktrees; the later pull request takes main in and solves the
conflict.

**Secrets and private notes.** Reading a secret file is refused, commits are
scanned for secrets, and a table decides which private notes may go to which
provider for which purpose.

**Cost.** An unattended session draws on the same subscription as you do. Work
goes to the cheapest model that does it well, and the scarcest one is for the
hard calls.

**When a check stops you.** The refusal says what to do instead. Most checks
have an off switch that you set when you start the session, so turning one off
is your decision at the start and not something a single call can grant itself.
See [`internals/stuck-playbook.md`](internals/stuck-playbook.md).

Every check with its off switch is in
[`configuration.md`](configuration.md#3-the-gates).

---

## 5. Key decisions and their trade-offs

| Decision | Why | What it costs |
|---|---|---|
| **A check only for what cannot be undone.** Deleted data, leaked secrets and private notes are refused by a program. Other rules fit on one page. | A written rule fades in a long session and fails silently; a refusal is visible. But every check costs time in every session. | Some mistakes are found later, in review or by the tests, instead of at once. And the checks fire on you too. |
| **Review by another model family, before the pull request.** | A reviewer that shares the author's model shares its blind spots. | A second subscription gives the best result. With one model family the review still runs, and the report says so. |
| **GitHub decides the merge in Himmel's own repository.** | The result comes from a clean machine, and no session can grant itself a merge. | A merge waits for the queue and the runners. |
| **Handover is plain markdown, one file per worker.** State and instructions never split across two documents. | A resuming session cannot read half the picture, and a human can read, correct and diff the memory. | Writing state takes discipline. A worker that records nothing leaves nothing to resume from. |
| **A lock, not a convention, for one writer per queue.** The lock is a directory with a release token. | Prose coordination between two unattended sessions failed in practice: duplicate dispatch and duplicate shipping. | A stale lock needs a deliberate release, and a session that dies holding one has to be recognised as dead. |
| **A local CLI before an MCP server.** Jira work goes through the CLI; MCP is kept for what the CLI cannot do. | An MCP server costs context in every session that loads it; a CLI costs nothing until called. | The CLI is a build artifact and must be invoked by absolute path from the primary checkout; a worktree does not have it. |
| **Separate roles: worker, reader, judge.** The session that writes a change is not the one that reviews it. | A reviewer that shares the author's context shares the author's blind spots. | More sessions and more cost for the same change. |
| **Fail-safe revision.** A narrowing or halt needs no token; an expansion needs one. | Hostile text can only make a worker do less, never more. | A legitimate narrowing can be accepted from the wrong place; the cost is wasted work, not a breach. |
| **Always-on context stays small.** Cross-cutting frame-shaping rules live in the root instruction file; domain-local rules live in subtree files; the rest loads on demand. | Every token in the always-loaded surface is paid in every session and every subagent. | Knowledge has to be found by retrieval or by following a pointer, and the pointer layer has to be curated. |
| **Observability is passive.** The exporter reads; it never writes a ledger, mutates state or starts or kills a process, and missing data stays missing. | A monitor that guesses is worse than none: a crashed session never writes its end record. | Liveness is inferred by the reader from what exists, so some states are reported as stalled rather than known. |
| **Opt-in autonomy.** Initiative mode, scheduled launch, AFK (unattended) mode and the Telegram bridge are each off until turned on, with an off-switch each. | Each layer of autonomy is a deliberate choice, and a layer you did not enable cannot surprise you. | A fresh install does less than the full picture suggests, and the operator has to turn each layer on. |

---

## 6. Where to read next

| If you want | Read |
|---|---|
| The case for the harness and the failure modes behind it | [`why-himmel.md`](why-himmel.md) |
| To get it running | [`getting-started.md`](getting-started.md) |
| One full loop with every hook explained where it fires | [`daily-loop.md`](daily-loop.md) |
| The structural diagrams | [`architecture.md`](architecture.md) |
| The behavioural chains, every gate and every knob | [`configuration.md`](configuration.md) |
| The vocabulary | [`glossary.md`](glossary.md) |
| How to run a chief and its workers | [`handover/running-a-chief.md`](handover/running-a-chief.md) |
| Coordination doctrine for fan-outs and verify loops | [`orchestration-patterns.md`](orchestration-patterns.md) |
| Where knowledge lives so the always-loaded surface stays small | [`internals/context-architecture.md`](internals/context-architecture.md) |
| Every check and its off switch | [`configuration.md`](configuration.md#3-the-gates) |
| One change, step by step | [How a change ships](guide/how-a-change-ships.html) |
| The revision channel and its threat model | [`internals/retask-channel.md`](internals/retask-channel.md) |
| The handover system and its resolver | [`internals/handover-system.md`](internals/handover-system.md) |
