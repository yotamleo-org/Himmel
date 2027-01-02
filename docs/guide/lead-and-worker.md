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
| | a model name | this model first, then the default order |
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
