## 4. Build (PR items only)

- Fork precondition first: verify the fork exists (`gh repo view <fork>`) or
  create it (`gh repo fork <upstream> --clone=false`) before cloning.
- Toolchain preconditions first: verify the repo's build/test tools exist
  (`bun`/`node`/`make`/python — read its CI + CONTRIBUTING) before cloning.
- Fresh clone, **full depth** (never `--depth 1` — a shallow clone breaks the
  CR pre-push gate later, see below); branch cut from **current upstream
  default branch** — never from the fork's own drifted main. Two PRs → two
  independent clones (no shared-worktree resets; each branch provably cut
  from clean main).
- **Build in a linked worktree of the clone, never in the clone itself**:
  the clone is a primary checkout, so the first edit inside it
  is refused by `block-edit-on-main` (worktree-isolation shape). Cut a linked
  worktree and edit there instead: `git -C <clone-path> checkout --detach
  origin/<default>` (a fresh clone starts on a local `<default>` branch, not
  detached — do this first so the claim below holds), then `git -C
  <clone-path> worktree add <clone-path>-wt-<slug> -b <branch>
  origin/<default>`. The clone itself now sits detached at
  `origin/<default>`; the worktree
  (`<clone-path>-wt-<slug>`) is the cwd for every edit and for the separate
  `/pr-check` session below. The clone's own `.single-writer` opt-out does
  **not** fix this — `block-write-into-main-checkout` refuses to create that
  file in the clone too (a known limit of that hook); don't try it.
- **Depth rule:** if you're starting from an existing `--depth 1` clone,
  `git remote add fork <fork-url>` (step 6's remote, added here early — a
  bare `git fetch fork` with no `fork` remote configured fails before the
  gate even runs), then `git fetch --unshallow origin`, then `git fetch fork`
  BEFORE step 6's push. A shallow clone shares no history with the fork, so
  the CR pre-push gate refuses twice: first `no tracking ref
  refs/remotes/fork/main for pushed remote 'fork'` (its own remedy: `git
  fetch fork`), then `cannot compute diff vs refs/remotes/fork/main (<sha>)
  … no merge base` (remedy: unshallow origin, re-fetch fork, retry the push
  once — no `SKIP_CR`, no `--no-verify`). Recognise both texts verbatim.
  Cloning full depth up front avoids the merge-base failure, but not the
  missing-tracking-ref one — that one only goes away once `fork` is added
  and fetched, which step 6 does before its first push regardless of clone
  depth.
- **Never cherry-pick a fork/vendored commit** — not even `-n`. Hand-apply the
  hunks and author a fresh commit message in the upstream repo's own style.
  Fork commits carry internal ticket IDs and internal diff context; a
  cherry-pick is a leak vector and often lands on moved code anyway.
- **Public commit trailers carry no PRIVATE-session metadata** — never a
  `Claude-Session:` trailer (a link to a private session) and never a
  "Generated with Claude Code" footer. `Co-Authored-By` is still fine, and so
  is any trailer the upstream itself requires (e.g. `Signed-off-by` for a
  DCO repo) alongside it. Attribution yes, private identifier no; a
  third-party public repo is exactly where an internal session link must not
  go. This overrides the default commit-trailer convention, which is scoped
  to our own repos.
- **Baseline before change:** run the repo's OWN gates (its lint + test
  scripts, from its `package.json`/`Makefile`/CI — not assumed equivalents) on
  the clean clone first (a read-only run — no edits — so this is the one
  explicit exception to "never build in the clone itself" above; it needs no
  worktree), redirected (never piped through `tee` — that makes
  `$?` tee's exit code and can mask a failing gate): `bash
  "<primary-checkout>/scripts/upstream/run-target-tests.sh" --cwd <dir> --
  <gate-cmd> > <scratchpad>/<name>.log 2>&1; rc=$?`, writing the log to the
  scratchpad, NEVER into the clone (release tooling and CI reject dirty
  trees). A non-zero baseline `rc` must be recorded and compared against the
  post-change `rc` — never masked. After the change, run the same gates the
  same way (`--cwd` = the linked worktree). **Parity rule: no test that
  passed on baseline fails after; added tests are listed explicitly.**
- **Every gate/test run goes through `run-target-tests.sh` — never the bare
  command**. It runs the command under a throwaway
  `HERMES_HOME` (removed afterwards), scrubs every inherited `HERMES_*`
  variable, and REFUSES (rc=2, loud) if that home would land in the live one
  (`$HERMES_HOME` or `~/.hermes`). A bare pytest from a hermes clone once
  inherited the live `HERMES_HOME` and wrote a stale `gateway_state.json`
  into the live install. `--cwd` replaces `cd` (the wrapper changes directory
  itself). rc=2 is also the wrapper's usage/refusal status — read its
  stderr before trusting an rc=2 as the target's own. The isolation is the
  script's job; do not re-describe it in a hand-typed `env` prefix.
- Regenerate any hash/manifest artifacts with the repo's own tooling if it has
  them; run the same commands its CI runs.
- Arm himmel's own CR gate on the throwaway clone once:
  `bash "<primary-checkout>/scripts/handover/install-cr-gate.sh" --target
  '<clone-path>'` — the primary checkout, NEVER a worktree; this arming
  command names the clone by path, so it runs from wherever the session
  currently sits. Then review it: `/pr-check` takes no argument, ever
  (operator ruling 2026-08-31) — cwd alone selects the repo
  under review, and no `cd` can stand in for that, so the review is NOT a
  continuation of the session that just built and armed the clone. Start a
  **separate session whose cwd IS `<clone-path>-wt-<slug>`** (the linked
  worktree, never the detached clone — `/pr-check` selects the repo, branch
  and `HEAD` from its own session cwd, and the clone itself has no branch
  checked out) and run a bare `/pr-check` there; its 0a-adopter step
  resolves the himmel scripts from
  the gate just armed above. This is in addition to the adversarial review
  on security fixes (step 3), not instead of it.
