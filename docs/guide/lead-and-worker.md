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

## Good to know

- The lead asks an agent of another model family to read a change when you have
  one. With a single family it says so.
- It pushes, opens a pull request or merges only when you or the rules of your
  project say so.
- Which checks stop an agent before it acts differs from agent to agent: see
  [Install](../setup/install.md).
