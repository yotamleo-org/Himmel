# The chief and the workers

Audience: anyone who works in T3 Code on a project that has Himmel.

A chief talks with you, splits a job and hands the parts to other agents, the workers.
Each worker makes its change in a folder and a branch of its own. Another agent reads
the change before you get it. Any agent in T3 Code can be the chief or a worker:
Claude, Codex, Cursor, Gemini or Grok.

## Start

Open a new thread in your project in T3 Code, choose the agent and the model you
like, and write:

> Chief, I want: (say what you want done)

Or type `/chief` and choose it from the menu. The first answer starts with "I'm the
chief and I assume command." The chief then says how it splits the job, starts the
workers and comes back with finished changes. "Stop being the chief" ends it.

Without the word, one agent does the work alone. No thread becomes a chief by itself,
and another agent cannot make it one.

## What a worker is told and what it can do

You pick no role and no profile. For each worker the chief writes who it is, what it
should do and which tools it needs for exactly this task. It starts from five short
texts, which you can read and change: `builder`, `reader`, `judge`, `helper` and
`designer`.

A worker is a thread of its own in the list of T3 Code, and you can write to it. To
look something up the chief uses a helper inside its own thread, which you can only read.

In our tries a Claude chief made such a thread for every worker. A Codex chief used the
helpers of T3 Code instead, each with a branch of its own: then the last line of this
table holds. Choose Claude as the chief when the limits matter to you.

How firmly the tools are limited depends on the agent of the worker:

| Worker | What is missing for it | What is only asked of it |
|---|---|---|
| Claude | every tool the chief did not name. Only the tool to wait for a running test comes with a shell. A reader has no shell and no way to change a file | |
| Codex, in a project it trusts | the web search, unless the task needs it, and agents of its own | that a reader changes nothing |
| Cursor, Grok | the shell, writing and the web, each unless the task needs it, and tool servers for one without a shell. The agent still sees the tool and is refused | |
| Gemini | nothing | everything |
| a helper in the chief's own thread | nothing, it has the chief's tools | everything |

Codex reads the settings of a folder only when you trust the project. Open
`codex` in it once and say yes; until then nothing is missing for a Codex worker.

A limit helps an agent to stay on its task. It is no lock: a worker with a shell could
change the file that sets its tools. What stops an agent from harm are the checks of
Himmel, and they work for every worker as for any other agent: see
[Install](../setup/install.md).

## While you are away

The chief also works through your tickets when you are not there. Write before you go, in
the same way to every agent:

> Work through my open tickets while I am away.

It shows you once which tickets it takes and asks what it can foresee. After
your yes it needs nothing more from you. Each ticket gets its own worker, its own
branch and a second agent that reads the change. A ticket that needs your
decision is put aside and the others go on. At the end there is one report, with
the decisions that wait for you at the top.

- A large or risky ticket gets a short plan first, which a second model reads
  before anything is built. Small ones start at once
  ([how](../configuration.md#minerva-before-the-first-line-of-code)).
- It works with Jira, GitHub issues and the local ticket list, whichever your
  project uses.
- It merges only when you said so or the rules of your project do. Otherwise
  each finished change waits for you as a pull request or a branch.
- Choose a strong model for it. In our tries Claude Sonnet 5.6 and GPT-6.2 Sol
  waited for the yes; the smaller GPT-6.1 Terra started without it.
- Your computer has to stay on and T3 Code has to keep running.
- Say "stop" in the thread, and it starts no new ticket.

## What the install puts into your project

| File | What it is for |
|---|---|
| `chief/SKILL.md` | how the chief splits the job, starts the workers and checks what comes back |
| `chief/roles/builder.md` | does one task on its own branch and shows that it works |
| `chief/roles/reader.md` | reads a finished change for faults |
| `chief/roles/judge.md` | says whether the change does what was asked |
| `chief/roles/helper.md` | finds one thing out |
| `chief/roles/designer.md` | designs what a user sees, as a picture or a page |
| `scripts/worker-folder.sh` | makes the folder of a worker and limits its tools |

The texts are in `.claude/skills` and `.agents/skills` of the project, because the
agents look in different places. Nothing goes into your home folder and nothing into
the menu of T3 Code except `chief`. A file of your own with one of these names stays,
and the install says so. Uninstalling Himmel takes them out again. The older skills
`lead`, `worker`, `reader` and `judge` go with the next install; one that you changed
stays.

## Cross-family code review

Before an agent merges a change, a model of another family reviews the diff
once: Claude's work goes to GPT, Grok or Gemini, and theirs to Claude. Models
of one family tend to miss the same faults. Findings are fixed, and the same
reviewer looks at the fix. The review is on by default and uses quota of the
reviewing agent. You configure it per project with `git config --local`:

| Setting | Value | What happens |
|---|---|---|
| `himmel.codeReview` | `cross-family` (default) | another family if one is installed and has quota, otherwise the same family, and the report says so |
| | `cross-family-only` | no fallback: if no other family can review, the agent says so at once and does not merge |
| | a measured model | this model first, then the default order. `code-review.sh models` lists them; another name is refused |
| | `off` | no code review |
| `himmel.codeReviewJudge` | `auto` (default) | for a large or risky change a second agent also checks the change against the request |
| | `always`, `never` | for every change, or for none |
| `himmel.coderabbit` | `true` | open CodeRabbit findings block the merge; a missing CodeRabbit review does not |
| `himmel.coderabbitRequired` | `true` | with the line above: the merge waits for CodeRabbit |

```bash
git config --local himmel.codeReview cross-family-only
```

**A reviewer of your own.** Any other model works through a file of yours: an agent file of
Claude Code (`.md`), one of Codex (`.toml`) or a skill (`SKILL.md`).

```bash
bash scripts/handover/code-review.sh own .claude/agents/strict.md claude-opus-5-6 reader
bash scripts/handover/code-review.sh own off
```

Put `-` in place of the model to take the one in the file, and `judge` in place of `reader` to
have it check the change against the request. Himmel uses only the text and the model of the
file, not its tools, servers, hooks or rights, and never changes or copies it. The reviewer
works in a folder of its own. Its answer counts only when a program can read it and the commit
and the files are as before. A change that edits the reviewer's own file goes to the next model
of the list, and so does one when the file is gone. Is it of the same family as the writer, the
report says so; under `cross-family-only` it does not count.

A merge by an agent without a recorded review goes on, with a note that names what is
missing. Only `cross-family-only` makes it wait for the review.

Large or risky: it changes or deletes stored data, touches sign-in, rights,
money or secrets, changes how the project is tested or released, or reaches
into more than one part of the project.

An update of Himmel can change the default order of models. Your own settings
stay. `CR_REQUIRE_CROSS_MODEL` on this computer still counts and means
`cross-family-only`.

## Good to know

- The chief asks an agent of another model family to read a change when you have
  one. With a single family it says so.
- It pushes, opens a pull request or merges only when you or the rules of your
  project say so.
- Which checks stop an agent before it acts differs from agent to agent: see
  [Install](../setup/install.md).
