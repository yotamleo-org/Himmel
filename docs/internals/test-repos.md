# Test repositories for the builder verification loop

The builder loop pushes, branches and syncs. It does that against a disposable
test repository, never against production (`yotamleo-org/Himmel`).
`scripts/testing/repo-harness.sh` owns both the targets and the refusal.

## Local private repo

```bash
bash scripts/testing/repo-harness.sh init-local <dir>    # bare repo, main + seed commit, tag himmel-test-seed
bash scripts/testing/repo-harness.sh reset-local <dir>   # back to the seed commit; drops every other branch and tag
```

`init-local` writes the sentinel `.himmel-test-repo` into `<dir>`. `reset-local`
and a repeat `init-local` refuse (exit 2) any directory without it, and
`init-local` refuses a non-empty unmarked directory and any path inside the
primary checkout. Clone `<dir>` to push, branch and sync freely; the seed
commit has a fixed date, so a reset restores the same SHA.

## GitHub test repo

Configure one target. Order: the argument, `HIMMEL_TEST_GITHUB_REPO`, then
`~/.himmel/test-repos.json`:

```json
{ "github_repo": "yotamleo-org/himmel-test-sandbox", "allowlist": [], "local_repo": "<dir>" }
```

```bash
bash scripts/testing/repo-harness.sh validate-target [url-or-slug]   # prints owner/repo, or refuses
bash scripts/testing/repo-harness.sh status                          # validates, then prints both targets
```

A target passes only when its repo name contains `test` or `sandbox`, or its
slug is in `allowlist`. Nothing configured is a refusal (fail closed).

## Production refusal

`validate-target` and `status` exit 2 with `REFUSED` on stderr for every
spelling of the production repo: `yotamleo-org/Himmel`, `yotamleo/Himmel`, any
case, https or ssh form, `.git` suffix, credentials, query, fragment, trailing
slashes. A repo named just `himmel`, an empty or malformed slug, and any local
path are refused too. An `allowlist` entry never lifts the production refusal.

## One-time operator setup

Create a private GitHub repository named like `himmel-test-sandbox` under the
operator's account or org, give the builder's credential push rights to it
only, then record it in `~/.himmel/test-repos.json` or
`HIMMEL_TEST_GITHUB_REPO`. Check with `repo-harness.sh status`.

Suite: `scripts/testing/test-test-repo.sh`.
