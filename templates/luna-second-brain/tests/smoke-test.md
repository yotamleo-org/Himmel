# Smoke test — luna-brain skeleton

Manual smoke test for the v1 luna-brain skeleton bootstrap.

## What's covered automatically

Run every hook in `.pre-commit-config.yaml` against the whole tree:

```bash
pre-commit run --all-files
```

Expected output: every hook prints `Passed` (or `Skipped` for a hook that
has no matching files).

## Manual fresh-clone smoke test

The template is a skeleton inside the himmel repo, and `setup.sh` initialises
its own git repository, so run it from a copy outside any git checkout. The
hook installer refuses a copy nested inside an enclosing repository:

```bash
work="$(mktemp -d)" && cd "$work" &&
gh repo clone yotamleo-org/Himmel himmel-src &&  # leak-allow: hostname smoke-test doc's clone command for this project's public repo
cp -r himmel-src/templates/luna-second-brain luna-brain-smoke &&
cd luna-brain-smoke &&
bash scripts/setup.sh
```

Expected (all six steps green; `[0/6]` prints because the copy is not yet a git
repository, and its commit line becomes a warning if no git identity is set):

```
[0/6] Initialized git repo (main) + committed scaffold; created .single-writer marker.
==> luna-brain setup

[1/6] Verifying foundational tools on PATH...
  All foundational tools present.
  uv/pipx available for pre-commit install.

[2/6] Resolving USER_SLUG...

[3/6] Installing pre-commit...
  pre-commit already on PATH — skipping install   # or fresh install line
[4/6] Installing git hooks (pre-commit, pre-push, commit-msg)...
[INFO] Installing environment ...   # first run only, pre-commit fetching its hooks
installed: <abs path>/.git/hooks/pre-commit, <abs path>/.git/hooks/commit-msg (stash-free)
pre-commit installed at .git/hooks/pre-push
[5/6] Checking .env...
  Created .env from .env.example — edit if you want to override defaults.
[6/6] Handover root + vault sanity...
  Handover mode: <A or B>  root: <root>
  Vault PARA dirs present.

Setup complete.
```

Step 2 prints nothing when the slug resolves; if it does not, the output ends
with a `STILL MANUAL: USER_SLUG did not resolve` block.

## Plugin install smoke (operator-driven, post-setup)

From inside Claude Code, after `setup.sh` completes:

```
claude plugin marketplace add kepano/obsidian-skills
claude plugin install obsidian@obsidian-skills
```

(`obsidian` is Steph Ango's skill pack, installed from its own upstream
marketplace; `claude-obsidian` ships via the himmel marketplace.)

Verify `claude plugin list` shows it installed. Run an obsidian skill
(e.g. the `obsidian-markdown` skill) to confirm one demo skill
operates end-to-end.

## Worktree isolation smoke

`setup.sh` marks the vault single-writer (`.single-writer`), and the
`worktree-isolation` hook lets a single-writer vault commit on `main`. To see
the hook refuse a commit on main, run this in the throwaway copy from the
fresh-clone test above (it holds nothing but the scaffold) and move the marker
aside first:

```bash
git switch main &&
mv .single-writer .git/single-writer.bak &&
echo "test" >> README.md &&
git add README.md &&
git commit -m "test: should fail"
# Expected: "ERROR: Committing directly on 'main' is not allowed."
```

Then restore the copy. If the commit went through, the hook is not refusing:
use `HEAD~1` instead of `HEAD`.

```bash
git reset --hard HEAD
mv .git/single-writer.bak .single-writer
```

## Tested on

| Platform | Date       | Notes                                                        |
|----------|------------|--------------------------------------------------------------|
| Linux    | 2026-12-09 | `setup.sh` completed; `pre-commit run --all-files` all Passed. |
