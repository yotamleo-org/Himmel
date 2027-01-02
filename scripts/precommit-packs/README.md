# Himmel adopter pre-commit packs

`run.sh --stage pre-commit|commit-msg|pre-push [--pack core,hygiene,shell,privacy] [-- hook args]`

Runs on macOS (Bash 3.2) and Linux. For native hooks, `adopt.sh` installs the pack
in `<hooks dir>/himmel-payload/packs/` (under the Git common directory when
`core.hooksPath` is set) and stamps `himmel-payload/VERSION`
(`packs=<VERSION>`, `source=<commit>`); `himmel-doctor` warns when an adopted repo trails.
With `core.hooksPath` set, it also copies the pack to `scripts/precommit-packs/`: commit
it with your hooks, so that other clones can run them.

## Packs

| Pack | Stage | Needs | Checks |
|---|---|---|---|
| `core` (default) | pre-commit | bash, git, gitleaks | `gitleaks git --pre-commit --staged --redact`, conflict markers (Markdown-safe), `core.hooksPath` sanity |
| `core` | commit-msg | bash | conventional commit (off with `CONVENTIONAL_COMMITS=0`, with `pull-requests` or when the project has its own commit rule); ticket id only when `ticketRequired` |
| `core` | pre-push | bash, git | refuse direct push, force-push and deletion on protected branches (less under pre-commit, see Git plumbing) |
| `hygiene` | pre-commit | git | staged blobs over the size limit (object database sizes, no `stat`), whitespace |
| `shell` | pre-commit | shellcheck | staged `.sh`/`.bash`; `--extended-analysis=false` only above 32 KiB or when configured |
| `privacy` | pre-commit | bash, git, perl (merge commits) | `scripts/guardrails/leak-classes.sh` (flags RFC-1918 addresses) |

With native hooks, Himmel's `commit-msg` gate runs before the pack and asks for a ticket (`#N`,
or a project key) once a tracker is chosen, whatever `ticketRequired` says; the environment variable
`TICKET_ID_REQUIRED=0` turns that off.

No python3 anywhere in `core`. `gitleaks` missing is a refusal with an install line. The
macOS GUI `PATH` is augmented with Homebrew, `/usr/local/bin`, `~/.local/bin` and the
directory in `gitleaks.path` (written by `adopt.sh` when gitleaks was found at install time).

## Configuration

Order: `--pack` flag, environment, `.himmel/config.json`, `.himmel/packs.conf`, default.
Pack names and protected branches are separated by commas or spaces.

| config.json key | packs.conf key | Environment | Default |
|---|---|---|---|
| `packs` | `packs` | `HIMMEL_PACKS` | `core` |
| `protectedBranches` | `protectedBranches` | `HIMMEL_PROTECTED_BRANCHES` | `main,master` (globs allowed) |
| `ticketRequired` | `ticket.required` | `HIMMEL_TICKET_REQUIRED` | `false` |
| `ticketPattern` | `ticket.pattern` | `HIMMEL_TICKET_PATTERN` | `[A-Z][A-Z0-9]*-[0-9]+` |
| `hygieneMaxKiB` | `hygiene.maxKiB` | `HIMMEL_HYGIENE_MAX_KIB` | `1024` |
| `extendedAnalysis` | `shell.extendedAnalysis` | `HIMMEL_SHELL_EXTENDED_ANALYSIS` | `true` |

`HIMMEL_HOOKSPATH_STRICT=1` turns the outside-the-repo `core.hooksPath` warning into a refusal.

Secret-scan config: `<repo>/.gitleaks.toml`, else `<repo>/.himmel/gitleaks.toml`, else
`gitleaks-default.toml` (built-in rules plus anchored 40/64-hex allowlist).
An old gitleaks, such as the 8.16.0 that Ubuntu 24.04 ships, ignores that allowlist and
refuses a bare commit id; a current release does not.

Known limit: a Markdown setext underline of exactly seven `=` reads as a conflict marker.

## Git plumbing

`GIT_INDEX_FILE` is preserved (and the working directory left alone when it is set), so
`git commit <file>` and `git commit -a` scan the right index. `commit-msg` takes the message
file as its first argument. `pre-push` checks each ref from standard input. Under the
pre-commit framework (`PRE_COMMIT=1`) it also builds a ref line from `PRE_COMMIT_REMOTE_BRANCH`,
`PRE_COMMIT_FROM_REF` and `PRE_COMMIT_TO_REF`. pre-commit names only the first ref of a push
that brings commits, and skips deletions. So under pre-commit a branch deletion, or a second ref
in the same push, is not checked: use the native hooks or branch protection on the server.

`HIMMEL_PACK_PATH_EXTRA` replaces the default PATH augmentation list (colon-separated; empty disables it). The suite uses it to hide gitleaks.
