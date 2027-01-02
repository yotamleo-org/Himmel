# Lead agent and workers

Audience: anyone who works in T3 Code on a project that has Himmel.

A lead agent talks with you, splits a job and hands the parts to other agents,
the workers. Each worker makes its change in a folder and a branch of its own.
Another agent reads the change before you get it. Any agent in T3 Code can be
the lead or a worker: Claude, Codex, Gemini or Grok.

## Start

Open a new thread in your project in T3 Code, choose the agent and the model you
like, and write:

> You are the lead agent of this project. I want: (say what you want done)

The lead says how it splits the job, starts the workers and comes back with
finished changes. To give one job to one agent, write instead:

> You are a worker in this project. Your task: (say what you want done)

## While you are away

The lead also works through your tickets when you are not there. Write before you go, in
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

| Skill | What it is for |
|---|---|
| `lead` | splits the job, starts the workers, checks what comes back |
| `worker` | does one task on its own branch and shows that it works |
| `reader` | reads a finished change for faults |
| `judge` | says whether the change does what was asked |

They are text files in `.claude/skills` and `.agents/skills` of the project,
because the agents look in different places. Nothing goes into your home folder
and nothing into the menu of T3 Code. A skill of your own with one of these
names stays, and the install says so. Uninstalling Himmel takes them out again.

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

```bash
git config --local himmel.codeReview cross-family-only
```

CodeRabbit, the review app on GitHub, has its own setting, for all your projects or for one
(`--layer project`), which only you set: `himmelctl config set review.coderabbit <value>`.

| Value | What happens |
|---|---|
| `best-effort` (default) | an open CodeRabbit comment holds the merge; with none, or with its limit used up, the merge goes on |
| `wait` | the same, but the merge also waits for its answer |
| `off` | CodeRabbit is not read |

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

- The lead asks an agent of another model family to read a change when you have
  one. With a single family it says so.
- It pushes, opens a pull request or merges only when you or the rules of your
  project say so.
- Which checks stop an agent before it acts differs from agent to agent: see
  [Install](../setup/install.md).
