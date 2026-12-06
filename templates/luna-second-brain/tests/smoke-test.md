# Smoke test — luna-brain skeleton

Manual smoke test for the v1 luna-brain skeleton bootstrap.

## What's covered automatically

The pre-commit framework runs the full hook suite on every push:

```bash
pre-commit run --all-files
```

Expected output: every hook prints `Passed` (or `Skipped` for hooks
that have no files to check, e.g. `check-json` when nothing has
changed).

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
installed: <abs path>/.git/hooks/pre-commit, <abs path>/.git/hooks/commit-msg (stash-free)
pre-commit installed at .git/hooks/pre-push
[5/6] Checking .env...
  Created .env from .env.example — edit if you want to override defaults.
[6/6] Handover root + vault sanity...
  Handover mode: A  root: <root>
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

Verify the pre-commit `worktree-isolation` hook refuses commits on
main:

```bash
git switch main
echo "test" >> README.md
git add README.md
git commit -m "test: should fail"
# Expected: "ERROR: Committing directly on 'main' is not allowed."
git checkout -- README.md  # undo
```

## Force-push refusal smoke (pre-push, optional)

```bash
git switch -c test-force-push
git push -u origin test-force-push
git commit --amend -m "rewritten"
git push --force-with-lease   # warns + proceeds (non-main)
git push --force-with-lease origin main   # ERROR: blocked
git branch -D test-force-push
git push origin --delete test-force-push
```

## Tested on

| Platform        | Date       | Notes                                        |
|-----------------|------------|----------------------------------------------|
| Windows Git Bash| 2026-05-26 | All 6 steps green. Pre-commit suite clean.   |
