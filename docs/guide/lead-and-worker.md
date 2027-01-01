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

## Who reviews a change

Before an agent merges a change, a second agent reads its difference once and
looks for faults. If something has to be repaired, it looks at the repair too.
This is on from the start. You choose per project:

| Setting | Value | What happens |
|---|---|---|
| `himmel.secondReviewer` | not set, or `himmel` | Himmel chooses: another model family if you have one, otherwise the same, and the agent says so |
| | `other-family` | only another family; if none can read, the agent tells you at once what is missing |
| | a model name | this model first, then Himmel's choice |
| | `off` | no second agent |
| `himmel.reviewers` | not set | for a large or risky change a judge also checks that it does what was asked |
| | `1` or `2` | never a judge, or always one |
| `himmel.coderabbit` | `true` | CodeRabbit's open findings must be answered; if it does not come, the merge goes on |
| `himmel.coderabbitRequired` | `true` | with the line above: the merge waits for CodeRabbit |

Set one with `git config --local`, for example:

```bash
git config --local himmel.secondReviewer other-family
```

Large or risky means: it changes or deletes stored data, touches sign-in,
rights, money or secrets, changes how the project is tested or released, or
reaches into more than one part of the project.

An update of Himmel can change which models it chooses. Your own choice stays,
also one you made with an older setting.

## Good to know

- The lead asks an agent of another model family to read a change when you have
  one. With a single family it says so.
- It pushes, opens a pull request or merges only when you or the rules of your
  project say so.
- Which checks stop an agent before it acts differs from agent to agent: see
  [Install](../setup/install.md).
