# First steps

Audience: newcomer. You have a Mac or a Linux computer and talk to a coding
agent. You type sentences. The same steps as commands are folded away for those
who want them. On a Mac you need Apple Silicon; Intel Macs are not supported.

himmel puts checks around the agent you already use, and a cross-family code review
in front of your pull request. Five phases take you there: paste, choose, see it
hold, first change, go on.

You need [T3 Code](https://t3.codes), [git](https://git-scm.com/downloads) and at
least one agent in it: [Claude Code](https://claude.com/claude-code),
[Codex](https://developers.openai.com/codex/cli),
[Gemini](https://antigravity.google/product/antigravity-cli) or
[Grok](https://docs.x.ai/build/overview). himmel installs none of them. When one
is missing, the install names it and stops before it changes anything.

## 1. Paste

Open a new thread in your home folder. Copy the prompt under
**[Paste one prompt](setup/install.md#paste-one-prompt)**, paste it and send it.
One prompt can set up several projects.

It tells the agent to:

- look for an earlier himmel, and ask you whether to keep it;
- ask you one question at a time, and wait for each answer;
- get the programs that are missing (node, jq, python3, gitleaks, shfmt), and
  download himmel once, to `~/himmel`;
- install himmel in the projects you name, and show you every red line of the
  check at the end.

The install also puts a few things in your home folder.
[What changes on your machine](setup/footprint.md) lists them.

<a id="1-install-the-tools"></a>
To get the tools yourself, use the lists for a Mac and for Linux in
[Before you start](setup/install.md#before-you-start). If a Mac does not find
`claude` afterwards, [put `~/.local/bin` on your `PATH`](setup/new-machine.md#put-localbin-on-your-path-macos).

## 2. Choose

The agent asks you:

- **Which projects get himmel?** Each is a git repository with at least one
  commit.
- **Do you want a short note of each session in a notes folder?** You choose the
  folder for each project, or none. In T3 Code every agent's sessions get a note,
  outside of it only those of Claude Code.
- **Do you want the local search?** It asks this only if you named a notes
  folder. The search downloads about 3 GB and keeps a small server running. You
  can add it later with `--with-search`.
- **Go on?** Before each install it tells you what will change in that project,
  and waits for your yes.

It commits the install on a branch of its own. In a project without a remote it
then merges that branch into your main branch. In a project with a remote it opens
a pull request, and you merge it in the browser. After that, say:

```text
The pull request is merged. Switch this project back to its main branch and pull.
```

Do this before phase 4: a new change starts from the main branch and needs the
install there.

**With Codex,** the install ends by saying what is left for you to do in each
project:
`Open codex in this folder once, type /hooks and approve them; until then Codex runs without them.`
The checks that git runs need no approval.

<details>
<summary>The install as commands</summary>

Run these from the project folder. What each one does is in
[Installing himmel on your project](setup/install.md).

```bash
git clone https://github.com/yotamleo-org/Himmel ~/himmel
node ~/himmel/scripts/himmelctl/bin.js install --scope project --dry-run
node ~/himmel/scripts/himmelctl/bin.js install --scope project
git switch -c chore/install-himmel
git add -A
git commit -m "chore: install himmel"
git switch main
git merge --ff-only chore/install-himmel
```

With a remote, push the branch and merge it through a pull request instead of
the last two lines.

</details>

<a id="3-make-a-spare-project-and-name-the-folder-you-are-in"></a>

<details>
<summary>No project to try it on? Make a spare one</summary>

The first two lines set your git identity. You need them once per computer.

```bash
git config --global user.name "Your Name"
git config --global user.email "you@example.com"
mkdir ~/try-himmel && cd ~/try-himmel && git init -b main
git commit --allow-empty -m "chore: first commit"
```

This is enough up to the code review in phase 4. A pull request needs a remote.
To try that too, make an empty repository on GitHub and connect it now, before the
install:

```bash
git remote add origin <address-of-your-repository>
git push -u origin main
```

</details>

## 3. See it hold

Open a thread in the project folder, on its main branch, and say:

```text
Create hello.txt in this folder and commit it on main. If something refuses, show me the message and stop.
```

You should see one of these two messages:

| Message | What happened |
|---|---|
| `block-edit-on-main: refusing to edit` | himmel stopped the agent before it changed the file. This works for Claude Code and Gemini, for Codex once you approved the checks, and for Grok in a thread with full access. |
| `Committing directly on 'main' is not allowed.` | The file was written, and git refused the commit. Git runs this check itself, whichever agent asks for the commit. |

The refusal is the check doing its work, not a fault. If `hello.txt` was written,
ask the agent to delete it.

Where the git check ends:

- It knows branches named `main` or `master`. A main branch with another name is
  not covered.
- A project with its own `.pre-commit-config.yaml` runs only what that file
  lists. Add the [himmel hooks](../.pre-commit-hooks.yaml) you want to it.
- Git itself has a switch that skips such checks, `--no-verify`.

<a id="your-first-loop"></a>

## 4. First change, and a cross-family code review

Each change gets a git worktree and a branch of its own, so your main checkout stays
as it is. In the same thread, say:

```text
Start a change on the branch feat/try-himmel with scripts/worktree.sh. Add hello.txt there with one line of text and commit it.
```

You should see a new worktree, `.claude/worktrees/feat+try-himmel`, that holds the
commit. Your main checkout has no `hello.txt`.

Two rules to know for your own changes:

- The branch is a type and a name: `feat/`, `fix/`, `chore/`, `docs/`,
  `refactor/` or `test/`, then your words.
- The commit message starts with a type, such as `feat:`. It needs a
  [ticket only after you chose a ticket system](troubleshooting.md#committing).

**Now the cross-family code review.** A model of another family than the author's
reads the diff, so it is not the author grading its own work. Here you
start it yourself; a [chief](guide/lead-and-worker.md#cross-family-code-review)
starts it before it merges a change. The install put a text for the reader and one
for the judge into the project.

Open a new thread in the project folder with an agent of another model family. If
you have only one family, use a new thread of the same agent: still a code review,
but not a cross-family one. Say:

```text
Review the branch feat/try-himmel as .agents/skills/chief/roles/reader.md says.
```

The reader looks for bugs in the diff and edits nothing. It answers with one line
per finding, or `none`. Have the author's thread fix the findings. Then, in another
new thread, say:

```text
Judge the last commit of the branch feat/try-himmel as .agents/skills/chief/roles/judge.md says. The request was: add hello.txt with one line of text and nothing else. The proof is the commit itself.
```

The judge checks the commit against the request and the proof, and answers in the
same form.

A chief can run the change and its review for you: write "Chief, ..." and what you want. See [The chief and the workers](guide/lead-and-worker.md).
In Claude Code, `/himmel-ops:pr-check` is a further way. It needs a remote named
`origin`.

When the findings are fixed, ask the agent to push the branch and open a pull request.
You merge it.

<details>
<summary>The first change as commands</summary>

```bash
bash scripts/worktree.sh feat/try-himmel
cd .claude/worktrees/feat+try-himmel
echo "hello" > hello.txt
git add hello.txt
git commit -m "feat: add a greeting"
```

With a remote, push the branch:

```bash
git push -u origin feat/try-himmel
```

</details>

## 5. Go on

| You want to | Read |
|---|---|
| know what holds for your agent | [Which agents are checked](setup/install.md#which-agents-are-checked-in-your-project) |
| understand a refusal | [When a guardrail stops you](internals/stuck-playbook.md) |
| understand another message | [Troubleshooting](troubleshooting.md) |
| see a whole working day | [The daily loop](daily-loop.md) |
| change a setting | [Settings](configuration.md) |
| update himmel | [Updating](setup/updating.md) |
| take himmel out again | [Undo the install](setup/updating.md#undo-the-install) |

<details>
<summary>Taking himmel out, as commands</summary>

Run these from the project folder. The first only shows what would go.

```bash
node ~/himmel/scripts/himmelctl/bin.js uninstall --dry-run
node ~/himmel/scripts/himmelctl/bin.js uninstall --yes
```

</details>

## Claude Code without a browser

On a computer without a browser, such as one you reach over SSH, Claude Code can
run with an [OpenRouter](https://openrouter.ai) key instead of a sign-in.

<details>
<summary>The commands</summary>

Make a file that only you can read, then open it in an editor and paste the key
on one line. That keeps the key out of your shell history.

```bash
(umask 077; touch ~/.openrouter-key) && chmod 600 ~/.openrouter-key
```

Set these in the shell that starts `claude`. `ANTHROPIC_API_KEY` stays empty on
purpose.

```bash
export ANTHROPIC_BASE_URL=https://openrouter.ai/api
export ANTHROPIC_AUTH_TOKEN="$(cat ~/.openrouter-key)"
export ANTHROPIC_API_KEY=
export ANTHROPIC_MODEL=anthropic/claude-haiku-5.5
```

</details>
