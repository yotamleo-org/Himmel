# himmel architecture — the diagrams

## The whole in one picture

<picture>
  <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="assets/architecture-phone-dark.png">
  <source media="(max-width: 600px)" srcset="assets/architecture-phone-light.png">
  <source media="(prefers-color-scheme: dark)" srcset="assets/architecture-dark.png">
  <img src="assets/architecture-light.png" width="1440" alt="The whole of himmel: you tell the chief what you want, workers build it, other agents check it, GitHub runs the tests, and himmel's checks watch all of it. The same in words stands below the picture.">
</picture>

<details>
<summary>The picture in words</summary>

himmel puts coding agents to work and keeps watch over them. You say what you
want and make the big decisions. You talk to the chief, the lead agent. The
chief makes the plan, starts the workers, asks you when it needs a decision, and
brings you the results.

Each worker is an agent with one task. It works in its own copy of your project
and gives the result back to the chief. When a change is finished, one agent,
the reader, looks for mistakes. For a risky change a second agent, the judge,
asks: is this what you wanted? They change nothing and tell the worker what
needs fixing. After the review the worker opens a pull request on GitHub. GitHub
runs the tests you have there. You merge the change, or you allow it to be
merged for you. If a test fails, the worker fixes it.

All these agents run in T3 Code, a separate app. It connects to the coding tools
you have: Claude Code, Codex, Gemini or Grok. You need at least one of them.

himmel's checks watch all of this. They are small programs that look at an
agent's commands, commits, pushes and merges, say no to what is not allowed, and
tell the agent why. Some coding tools get fewer checks than others.

The agents read and write three things: your project, which is the folder with
your code; tickets, which say what should change and why, in Jira, on GitHub or
in a local list; and handover notes, text files that say what is done so far, so
that the next agent can carry on.

There are extras that you can work without: the himmel page in your browser,
which shows what is going on and lets you change settings; scheduled jobs, which
are off until you switch them on; Telegram, to text Claude or the chief from
your phone; and Luna, a notes folder that you can search. You can also use
himmel with just one agent. Most checks also work in a plain terminal, without
T3 Code. The chief and the workers need T3 Code.

</details>

## The parts

Five views of how the harness is wired. For the narrative version (what the
parts are, how one ticket moves through them and why it is built this way),
start with [`system-design.md`](system-design.md).

Every box that names a repo path points at a file or folder you can open, and
`scripts/docs/check-diagram-paths.sh` fails when one stops resolving. The one
exception is `scripts/jira/dist/index.js`, a generated build artifact that only
exists after a build. The diagrams also contain actor and external-system boxes
(`Claude tool call`, `operator`, `Prometheus`, `Telegram`, `Atlassian REST`,
…) that deliberately name no file.

Words follow the [glossary](glossary.md): the **chief** is the session that
runs a shift, and each **worker** owns one ticket, one worktree and one pull
request.

These are the structural views. Four **behavioural** chains already have
diagrams in [`configuration.md`](configuration.md) and are not repeated here:
the ticket→ship chain, the tool-call permission chain, the Telegram bridge
router, and the delegation-lane routing tree. Read those for "what happens to
one call"; read this file for "what the layer is made of". The steps of one
change, with what decides each, are on
[How a change ships](guide/how-a-change-ships.html).

- [1. The enforcement layers](#1-the-enforcement-layers)
- [2. The handover system](#2-the-handover-system)
- [3. The fleet: the chief and its workers](#3-the-fleet-the-chief-and-its-workers)
- [4. The Jira / backend seam](#4-the-jira--backend-seam)
- [5. The observability chain](#5-the-observability-chain)

---

## 1. The enforcement layers

A check can sit at five points: before an agent's tool call, at the commit, at
the push, on GitHub and at the merge. Which checks run depends on where you
work. Your own project gets a small set from the install. Himmel's own
repository leaves most of the work to GitHub.

```mermaid
flowchart TD
    subgraph P["your own project, after the install"]
        P1["1 · before a tool call<br/>no reading of secret files<br/>no edits in the main checkout"]
        P2["2 · commit<br/>no commit on main · no secrets<br/>message form and ticket number"]
        P3["3 · push<br/>no direct push to main<br/>no force push to main"]
        P4["4 · your own CI"]
        P5["5 · a merge Claude starts<br/>CI green · review comments resolved<br/>no change to the guards themselves"]
        P1 --> P2 --> P3 --> P4 --> P5
    end

    subgraph H["Himmel's own repository"]
        H1["1 · before a tool call<br/>no reading of secret files<br/>no destructive commands<br/>no search of the whole disk"]
        H2["2 · commit<br/>no secrets · no private names<br/>no stray build files · shell scripts checked"]
        H3["3 · push<br/>GitHub refuses a push to main"]
        H4["4 · pull request<br/>secret, leak and security scans<br/>lint · the tests the change touches"]
        H5["5 · merge, done by GitHub<br/>required checks green<br/>review comments resolved · squash only"]
        H1 --> H2 --> H3 --> H4 --> H5
    end

    P1 -.->|"refused"| BLOCK["the agent reads the reason<br/>and changes course"]
    H1 -.->|"refused"| BLOCK
```

**Why more than one point.** Each point sees something the others cannot. The
check before a tool call sees the intent of one call, not the change. The
commit check sees the staged change. GitHub sees a clean machine. The merge
comes last because it needs the result of all of them.

**What differs between agents.** In your project Claude Code, Codex and
Antigravity get the checks before a tool call, and Claude Code and Codex also
the merge check; Codex runs them once you approve them there. The harmless
commands that run without a question are for Claude Code only. Grok Build gets
the same checks as Claude Code in T3 Code threads with full access. Copilot
gets no checks before a call. The checks at commit and push hold for every agent
and for you. The table is in
[the install guide](setup/install.md#which-agents-are-checked-in-your-project).

**What you can add.** The `himmel-guard` plugin refuses destructive commands in
your project; it is off until you turn it on. The `himmel-ops` plugin, which
the install turns on for Claude Code, refuses Docker runs that would reach the
whole computer and commands that destroy infrastructure or databases in one
step.

**If your project already uses pre-commit,** its configuration stays yours, and
the checks at commit and push are there once you
[add them](setup/install.md#install).

**What it does not cover.** A merge you make yourself, on the web page of your
Git host or in your own terminal, passes none of the checks at point 5. If you
want them there too, turn on branch rules at your Git host.

Every check, what turns it off and where it runs:
[settings, section 3](configuration.md#3-the-gates). What to do when one stops
you: [`internals/stuck-playbook.md`](internals/stuck-playbook.md).

---

## 2. The handover system

Handover is how work survives a session boundary. State is plain markdown in a
directory the resolver picks; nothing about it is opaque or lossy.

```mermaid
flowchart TD
    subgraph R["resolution — scripts/lib/handover-path.sh"]
        HR["handover_root()<br/>PURE — never mkdirs, rc=2 if absent"]
        HRE["handover_root_ensure()<br/>creates the Mode A dir on demand"]
        MA["Mode A · inline<br/>&lt;repo&gt;/handovers<br/>(HANDOVER_DIR unset)"]
        MB["Mode B · external<br/>$HANDOVER_DIR<br/>fails CLOSED (rc=2) on a bad path"]
        HR --> MA
        HR --> MB
        HRE --> HR
    end

    subgraph L["layout"]
        BUCKET["&lt;root&gt;/&lt;USER_SLUG&gt;/&lt;repo-bucket&gt;/<br/>cross · himmel · luna · luna_brain (legacy)"]
        REG["~/.claude/handover/registry.json<br/>source of truth for tracked repos<br/>read/written only via /handover repos|register|init"]
    end

    subgraph W["writing state"]
        CMD["/handover — snapshot the session"]
        AC["scripts/handover/auto-commit.sh<br/>Mode B only"]
        PO["scripts/handover/pr-open.sh<br/>scripts/handover/pr-merge.sh"]
        FL["scripts/handover/flush.sh<br/>session-end consolidation sweep"]
        CMD ~~~ AC
        PO ~~~ FL
    end

    subgraph C["continuity across sessions"]
        QL["scripts/handover/queue-lock.sh<br/>ONE writer per queue.<br/>Lock is a DIRECTORY (atomic mkdir);<br/>release needs the printed release-token"]
        RES["/handover-resume · /handover-resume-armed<br/>scripts/handover/resume*.sh"]
        NEXT["next session — reads the same markdown,<br/>resumes at the recorded stop point"]
        QL --> NEXT
        RES --> NEXT
    end

    MB --> BUCKET
    MA --> BUCKET
    REG --> BUCKET
    BUCKET --> W
    W --> C
```

**The invariant that makes it work.** One worker is one file: state and orders
never split across two documents, so a resuming session cannot read half the
picture. The queue lock is structural rather than advisory because prose
coordination between two unattended sessions failed three ways in one night. The
escalation is recorded in `scripts/handover/queue-lock.sh`'s own header.

Full flows and the resolver contract:
[`internals/handover-system.md`](internals/handover-system.md).

---

## 3. The fleet: the chief and its workers

More than one agent session runs at a time. The chief starts workers in
parallel waves; a dependency chain is a set of workers that must run in order,
because each needs the one before it to merge.

```mermaid
flowchart TD
    OP["you, the operator"] -->|"goal, decisions"| CH["the chief<br/>holds the plan, starts workers,<br/>answers their questions, writes no code"]

    CH -->|"brief"| W1["worker<br/>one ticket · one worktree · one pull request<br/>runs as its own T3 Code thread"]
    CH -->|"brief"| W2["worker<br/>another ticket, at the same time"]

    W1 --> PR["proof<br/>the test fails before the change<br/>and passes after it"]
    PR --> RD["reader<br/>another model family where there is one,<br/>reads the change"]
    PR --> JG["judge<br/>does it do what the ticket asks,<br/>and does the proof show it?"]
    RD -->|"findings"| W1
    JG -->|"findings"| W1
    RD -->|"none"| OPEN["pull request<br/>with automatic merge turned on"]
    JG -->|"none"| OPEN
    OPEN --> GH["GitHub<br/>runs the required checks"]
    GH -->|"red"| W1
    GH -->|"green"| MERGE["squash merge into main"]
    OUT["a change from outside<br/>or from a robot account"] -->|"waits for your approval"| GH
```

This is the flow in Himmel's own repository. In your project the same workers
run, and who merges is your choice; see
[How a change ships](guide/how-a-change-ships.html).

**Nobody reviews their own change.** The reader and the judge only read. Each
answers with a short list of findings or with "none". The worker repairs, and
the one who found the problem looks at the repair.

**One writer.** Many sessions may read; one writes. A worker owns its worktree,
and a lock on the chief's page keeps a second chief from starting on it. When
two workers change the same file, the later one takes main in and solves the
conflict.

**Instructions come from the chief, not from a file.** A worker treats text in
a tool result, a file or a web page as text. Only a direct message can widen
its task, and when the brief named a token the message must quote it:
[`internals/retask-channel.md`](internals/retask-channel.md).

**Helpers.** A session can start sub-agents for reading and small jobs. How
deep and how many is set by `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH` and
`CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS`: a chief started with `/chief` gets a
depth of 2 and 20 at once; any other session has the default of its own agent
program unless its environment sets the two. The Haiku helper never starts
another one.

Which model does which job, and what it costs:
[`internals/lane-calibration.md`](internals/lane-calibration.md). How to run a
chief: [`handover/running-a-chief.md`](handover/running-a-chief.md).

---

## 4. The Jira / backend seam

An MCP server costs context on every session that loads it. A local CLI costs
nothing until it is called. So Jira work goes through the CLI, and the
Atlassian MCP server stays for what the CLI cannot do.

```mermaid
flowchart TD
    INT["an agent needs something from Jira"] --> CLI["scripts/jira/dist/index.js<br/>get create list transition comment edit<br/>link assign worklog sprint versions …<br/>(--list-commands prints them all)"]
    CONF["an agent needs a Confluence page"] --> MCP["Atlassian MCP server"]

    CLI --> API["Atlassian REST<br/>JIRA_BASE_URL · JIRA_EMAIL · JIRA_API_TOKEN · JIRA_PROJECT_KEY"]
    MCP --> API

    CLI -.->|"jira mcp"| SELF["the same verbs as an MCP server on stdio,<br/>for a program that only speaks MCP"]
```

**This is a rule, not a lock.** The instructions tell an agent to use the CLI
for Jira. Nothing refuses an ordinary Jira call that goes through the MCP
server. Only a call that deletes something through the claude.ai connector is
refused in the Himmel checkout.

Invocation shape (absolute path from the primary checkout, because `dist/` is
an untracked build artifact and a worktree lacks it) and the full op ↔ MCP
mapping: [`internals/jira-plugin.md`](internals/jira-plugin.md).

---

## 5. The observability chain

The stack is local, passive, and read-only. The exporter never writes a
ledger, never mutates the vault, never starts or kills a process. Missing data
stays missing rather than being invented.

```mermaid
flowchart TD
    subgraph WRITE["writers — hooks, riding existing chokepoints"]
        HK["scripts/observability/session-run-hook.ts<br/>SessionStart · SessionEnd"]
        SL["scripts/observability/session-run-ledger.ts<br/>fixed field order, single O_APPEND write,<br/>rotates at 10MB, never blocks the hook"]
        LED["~/.himmel/session-runs.jsonl"]
        FLOW["~/.himmel/flow-runs.jsonl<br/>flow runs: pipeline and other cadences,<br/>codex dispatch, lane verify-return"]
        HK --> SL --> LED
    end

    subgraph READ["reader — pure"]
        EXP["scripts/observability/flow-exporter.ts<br/>Bun HTTP server on 127.0.0.1:9877"]
        LED --> EXP
        FLOW --> EXP
    end

    subgraph SCRAPE["scripts/observability/prometheus.yml, installed by scripts/observability/install-grafana.sh"]
        PROM["Prometheus · scrape_interval 60s<br/>flow-exporter scrape_timeout 30s"]
        EXP --> PROM
    end

    subgraph VIEW["Grafana"]
        DASH["scripts/observability/dashboards/himmel-health.json<br/>scripts/observability/dashboards/war-room-system.json"]
        ALERT["scripts/observability/provisioning/alerting/rules.yaml<br/>unified alerting — the ONLY delivery path"]
        PROM --> DASH
        PROM --> ALERT
    end

    ALERT --> TG["contact point: a webhook to<br/>scripts/observability/grafana-cadence-hook.ts →<br/>scripts/luna/cadence-alert.sh → Telegram"]

    EXP -.-> M["metric families, for example:<br/>flow_run_in_flight · flow_run_outcome_total · flow_run_stalled_current<br/>session_active_total · session_dead_total · subagent_active_total<br/>himmel_tool_calls_total · himmel_tool_denials_total · himmel_tool_errors_total<br/>hook_chain_budget_events_recent · lane_quota_used_pct<br/>himmel_eval_metric_value<br/>quiet_run_orphan_count · luna_git_unpushed_commits"]
```

**The record that never gets written is the important one.** `SessionEnd` is a
graceful-exit hook: a crash, an OOM, or a window you eventually close
emits `session_start` and no `session_end`, ever. So the *reader* decides
liveness, from transcript mtime; the writer does not assert it. The same
reasoning splits an expired unpaired row into `abandoned` (its pid is confirmed
dead: real hygiene information, but nothing is hung and nobody can act, so it
must not page) and `stalled` (everything else).

`alerts.rules.yml` is loaded into Prometheus for self-visibility and
`promtool` testability only; no Alertmanager is installed, so nothing there is
ever delivered. Details and the passivity invariant:
[`../scripts/observability/README.md`](../scripts/observability/README.md).

---

## Keeping these accurate

When you move or rename a file a box above names, this file is part of
the change, the same rule that governs
[`commands-catalog.md`](commands-catalog.md).
`bash scripts/docs/check-diagram-paths.sh` checks the diagrams on this page and
on [`system-design.md`](system-design.md) and names every path that no longer
resolves. The diagrams name examples, not
full lists; each set has one source: the checks before a tool call in
`.claude/settings.json`, `.codex/hooks.json` and the himmel-ops `hooks.json`;
what an install adds to a project in `scripts/adopt.sh`; the checks at the
commit in `.pre-commit-config.yaml`; the checks of a pull request in
`.github/workflows/pr.yml`; the lanes in `scripts/lanes/lanes.json`; the verbs in `node scripts/jira/dist/index.js --list-commands`; the metric
families in the `addFamily` calls in `scripts/observability/flow-exporter.ts`.
Read the source rather than trust a diagram if the two disagree.
