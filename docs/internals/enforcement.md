# Enforcement layers — reference

> Extracted from `CLAUDE.md` when it was slimmed to state, not prompt.
> CLAUDE.md keeps a session-time summary; the full reference lives here.
> Source of truth for what actually runs: `.pre-commit-config.yaml` and
> `.claude/settings.json`.
>
> **Platform tier:** Windows is dropped: no Windows host is
> supported or tested. A Windows, PowerShell or Git Bash note below describes
> handling the code still carries, a spelling a guard still parses, or a past
> measurement.

## Pre-commit Enforcement

Source of truth: `.pre-commit-config.yaml`. Smoke tests for each Claude
hook live alongside it as `scripts/hooks/test-<hook>.sh` — run after
any hook edit before pushing.

Stages wired (a selection; `.pre-commit-config.yaml` holds the full set):

- **Secrets (pre-commit):** gitleaks (`.gitleaks.toml`), including the
  `himmel-retired-org-name` rule: a retired third-party org's
  name must never reappear in this repo's tracked content (gitleaks scans
  staged/tracked files, not commit-message or PR-metadata text — those stay
  a contributor discipline point, not a structurally enforced surface).
- **`gh --json` field-name guard (pre-commit):** gh-json-fields (every
  literal `gh <sub> … --json a,b,c` in staged markdown/shell/ts/js is
  checked against the field list `gh <sub> --json __bogus__` prints —
  offline, no API call). A typo'd field makes `gh` exit 1, which callers
  report as a generic "cannot evaluate", so the guarded path silently
  never runs: that is how the (retired) `/cr-public` command's
  CodeRabbit-babysit bounded wait shipped polling the nonexistent `headRefSha`
  — kept here as the worked example the guard exists to catch.
  Non-literal
  field lists (`--json "$FIELDS"`) and subcommands with no `--json`
  support are skipped; a missing `gh` skips the gate loudly rather than
  blocking the commit.
- **Headless-gemini gate (pre-commit):** no-headless-gemini (blocks new
  `gemini -p` / `--prompt` / `--bg` introductions unless the call has a
  `# headless-gemini-ok: <reason>` marker). Headless `claude`
  calls have no commit gate (retired after a billing review) — see "Claude
  invocation billing" below.
  The gate exempts the root `CHANGELOG.md` (`is_exempt()`): it's fully
  generated from immutable commit subjects by `scripts/gen-changelog.sh`,
  so it can only RECORD a headless call, never introduce one, and its own
  opt-in marker can't survive regeneration. A nested
  `some/dir/CHANGELOG.md` is still checked.
- **Fork/template drift guards (pre-commit):** telegram-fork-drift (`scripts/hooks/check-telegram-fork-drift.sh`; bypass `SKIP=telegram-fork-drift`), template-himmel-plugins (`scripts/hooks/check-template-himmel-plugins.sh`) and hud-drift (`scripts/statusline/check-hud-drift.sh`; himmel-dev only; bypass `HUD_DRIFT_OK=1`) state their rule, fail-open or fail-closed policy and pin in their script headers. **Repo-integrity guards (pre-commit):** hookspath-misconfig (`scripts/hooks/check-hookspath.sh`; bypass `HOOKSPATH_OK=1`), artifact-leakage (`scripts/hooks/check-artifact-leakage.sh`) and graph-artifact-branch (`scripts/hooks/check-graph-artifact-branch.sh`; scoped to `graphify-out/`; bypass `GRAPH_COMMIT_OK=1`) state their rules in their script headers.
- **Settings portability (pre-commit):** settings-portability (a tracked
  `.claude/settings{,.local}.json` or `.codex/hooks.json` may carry no
  absolute user path — `C:/Users/`, `/Users/`, `/home/<name>/` — and no
  `.exe` in a hook `"command"`; a `"Bash(curl.exe:*)"` permissions entry is
  deliberately out of scope, which is why the `.exe` rule matches only
  `"command"` lines). The shape it exists to catch is written by a tool, not
  by hand: `graphify install` rewrites its own hook block in both files with
  a machine-absolute `graphify.EXE` path every time it runs, so a one-off
  cleanup does not hold and this gate is what catches the re-add on the next
  commit that stages either file. Both patterns self-test at startup — a
  regex that silently stopped matching would render as a clean pass on every
  commit (re-apply recipe in
  [`environment-gotchas.md`](environment-gotchas.md)).
- **Lane-inventory guard (pre-commit, himmel-dev only):**
  lanes-inventory-guard (blocks the lane inventory being re-added to
  CLAUDE.md prose — the inventory lives in `scripts/lanes/lanes.json`,
  queried via `/lanes`).
- **Dependency integrity (pre-commit):** lockfile-integrity (npm + bun —
  every `package.json` under `scripts/` needs a tracked, in-sync sibling
  lockfile; for bun projects bun is resolved by `PATH` → `$BUN_INSTALL/bin`
  → `$HOME/.bun/bin`, because a hook inherits the invoking git's environment
  and never sees the `~/.bashrc` layer bun's installer writes to
  — with no bun found the gate refuses only commits that stage
  something under the bun package and skips the rest, and the bun it does
  find must be a RELEASE build: a canary/prerelease bun fails
  `--frozen-lockfile` on a clean lockfile and the gate used to report that as
  bogus lock drift), uv-lock-integrity, pip-hashes
  (requirements*.txt must use --generate-hashes).
- **Guardrail + fail-open-shape lints (pre-commit):** guardrail-matrices
  (egress invariants), fail-open-lint
  (fails-open-on-unknown shape lint).
- **Oxlint ratchets (pre-commit):** oxlint-complexity-ratchet (no NEW
  function above the audited max),
  oxlint-hardening-zero-violations (bug-class hardening — zero violations;
  pinned oxlint 1.94.0, with root/cwd diagnostics; findings and tool/JSON
  failures block, while only a missing `bunx` fails open),
  test-honesty-ratchet (`scripts/lint/check-test-honesty.sh` — refuses a
  NEW inline fixed sleep, raised test timeout or unsignaled poll in a JS/TS
  test file, a disable directive aimed at those rules, and a config change
  that switches them off; in the per-file allow maps in
  `scripts/lint/landmines/.oxlintrc.json` a count above the file's current
  hits is refused (so entries are forced down as files improve) and an
  entry for a missing file is refused, while raising an entry is a visible
  edit of that config that runs the full surface in CI and is reviewed like
  any trust change; an `oxlint-suppressions.json` at the repo root or
  tracked anywhere is refused; findings and an unevaluated run block, while only a missing `node` or `bun` fails open,
  and only outside CI; a fresh worktree's first commit touching a JS/TS file
  or a trigger path needs a one-time `bun install` from the registry, which
  the gate runs itself; the gate starts oxlint in the background because bash
  runs a trap only after a foreground child has ended, and its Node code sets
  `process.exitCode` because `process.exit()` can drop output still on its way
  to a pipe).
- **Doctor check-ID + unchecked-mktemp gates (pre-commit):**
  doctor-check-ids (`check-doctor-check-ids.sh`, scoped to
  `scripts/himmel-doctor.sh` — every `check_cNN()` must be defined exactly
  once per numeric ID and invoked exactly once in the tail call list; catches
  a silently-shadowed ID from two branches picking the same next-free number,
  which a textually-clean merge does not surface),
  unchecked-mktemp (`check-unchecked-mktemp.sh`, always-run —
  refuses a commit whose staged diff ADDS an unguarded `T=$(mktemp -d)`
  capture: reads the STAGED blob of every staged `*.sh` (never the working
  tree), intersects the predicate's offending lines with the file's own
  ADDED lines from `git diff --cached -U0`, so pre-existing unguarded
  mktemps never block an unrelated commit; predicate shared with its suite
  via `scripts/lib/unchecked-mktemp.sh`; this was the single most-repeated
  CR-ledger defect class (10 `agreed` findings in the 14 days to
  2026-09-07, always the same unchecked-capture shape) and is also
  `known-findings.json`'s `test-setup-unchecked-vacuous-green` shape (a);
  bypass `UNCHECKED_MKTEMP_OK=1`; on a staged
  merge only lines added relative to EVERY parent count (the conflict
  resolution, `git diff --cc` semantics), so a merge-forward needs no
  bypass; and CI's `unchecked-mktemp-range` job runs `--range --merge-ref`
  over the PR's net diff so a commit made with the hook skipped is still
  caught). The gate is himmel-only and stays out of `.pre-commit-hooks.yaml`
  until it has run at least 14 days on main, over at least 20 merged commits
  touching `*.sh`, with no false positive.
- **Runtime pin (not a gate — `/himmel-doctor` C20):** the doctor FAILS (exit 1)
  when the running node major ≠ the `.nvmrc` pin, so the drift stops being
  rediscovered per session. Downgraded to a
  non-fatal WARN under `$CI`/`$GITHUB_ACTIONS` and by the bypass
  `NODE_MAJOR_DRIFT_OK=1`. The doctor never edits `.nvmrc` and never switches a
  runtime.
- **Commit-msg / PR traceability (default-on, adopters included):**
  conventional-commit-msg validates conventional format and requires a ticket
  matching `TICKET_ID_PATTERN`, else the derived `JIRA_PROJECT_KEY-N` form,
  else `#[0-9]+` — himmel's own `#N` enumeration, which is the ticket system
  for a repo without Jira rather than a relaxed fallback. The ticket half is
  **ON by default**, including for an adopter with no `.env` at all;
  `TICKET_ID_REQUIRED=0` is the explicit opt-out. Merge/revert commits and the configurable comma-list
  `TICKET_ID_EXEMPT_AUTHORS` (default `dependabot[bot],dependabot`) are exempt.
  **CI applies the ticket-ID half to internal committers only:**
  HIMMEL is a private Jira, so an external contributor cannot cite an ID. The
  allowlist is `scripts/ci/ticket-id-internal-authors.txt` (one GitHub login per
  line, case-insensitive, default `yotamleo`) — add a login there to bind a new
  internal committer. `check-commit-range.sh` and `check-pr-title.sh` compare
  the PR author (`TICKET_ID_TRUSTED_AUTHOR`) against it; an unlisted author gets
  a `NOTE` and skips only the ticket-ID check (conventional shape and every other
  gate still apply). An empty login or an unreadable/empty allowlist keeps the ID
  required (fail-safe), and the local commit-msg hook is unchanged.
  The `.pre-commit-config.yaml` entry must keep `pass_filenames: true` — the
  commit-msg stage's filename argument IS the message file. Handed none, the
  hook falls back to `.git/COMMIT_EDITMSG`; only when that fallback does not
  resolve to a readable file does it fail CLOSED (reject) rather than pass.
  It also WARNS (never blocks) at commit time when
  a `Security reviewed:`/`Platforms tested:` trailer is present but does not
  conform — staying silent when the trailer is absent altogether — honoring a
  `[skip security-review]`/`[skip platforms-check]` marker, or a token that
  will satisfy `check-security-reviewed.sh`'s pre-push TOKEN_RE, or a
  non-empty `Platforms tested:` value, exactly as those gates would — so the
  author usually sees the problem before the pre-push gate refuses the push.
  It cannot see a PR-body attestation (the gate's third path, since no PR
  exists yet at commit time), so a message the warning still flags may in
  that one case still pass the gate.
- **Pre-push:** no-push-to-main (also refuses a NEW branch outside
  `type/slug` | `handover/<TICKET>-<slug>` | `claude/*`;
  bypass `BRANCH_NAME_OK=1`), npm-audit (high+), npm-licenses (allowlist),
  npm-audit-signatures (needs npm >= 11 — older npm bundles a registry
  public key that expired 2025-01-29 and fails every package with
  EEXPIREDSIGNATUREKEY; the gate checks the version first and names
  `npm install -g npm@11` rather than surfacing the registry error),
  code-review-before-push (multi-agent CR via
  pr-review-toolkit), pr-mergeable-gate (refuses to push while the branch's
  open PR is CONFLICTING; bypass `SKIP_PR_MERGEABLE=1`),
  no-force-push (hard-refuses a force-push to `main` with no bypass; warns
  but proceeds on a force-push to any other ref, bypass
  `SKIP_FORCE_PUSH_GATE=1` to silence the warning),
  platforms-tested (cross-platform attestation for
  shell/script changes — see below), security-reviewed (security-review
  attestation for non-docs code changes; see
  `docs/security-review.md`).

### Gates execute working-tree tooling — and the CI backstop

Local gates read staged instruction files and execute the hook code from the
working tree. The public mirror’s `doc-invariants` job runs the committed hooks
against committed content. The private repo runs its gates locally. Both
`check-agents-md-fresh.sh` and `check-lanes-inventory.sh` run on the mirror.

**Three gotchas when adding to that job — all fail SILENTLY GREEN.** A gate that
no-ops is indistinguishable from a gate that passed, so a mistake here does not
break CI; it quietly removes the check.

1. **The `.himmel-dev` marker.** These gates are himmel-dev-only and no-op
   without the gitignored marker (which keeps them off for adopters). CI has no
   marker, so the job creates one first.
2. **The staging step.** These are *pre-commit* hooks — each triggers off
   `git diff --cached` and exits 0 when its inputs are not staged
   (the root-file and lane-inventory gates both check staged paths first).
   A clean checkout has no staged changes. The job runs
   `git checkout --orphan ci-doc-invariants && git add -A` first: against an
   unborn HEAD, `add -A` stages the whole committed tree, so every trigger
   fires against committed bytes.

   The orphan is load-bearing, not stylistic. `git read-tree --empty &&
   git add -A` looks equivalent and is not — re-adding against the *real* HEAD
   rebuilds an index identical to it, leaving `git diff --cached` empty again:
   on the ubuntu runner it stages exactly nothing.

   Because the orphan leaves HEAD unborn, **nothing after that step may clone
   the checkout** — cloning an unborn HEAD yields an empty worktree. That is
   why `test-ci-doc-invariants.sh` (which clones) runs *before* it.

3. **Never `grep -q` on the staged list.** Under `set -o pipefail`, `-q` exits
   at the first match and closes the pipe; the writer upstream dies of SIGPIPE
   and the *pipeline* reports 141 even though grep matched, so the trigger reads
   as "not staged" and the gate exits 0. It only bites once the staged list
   outruns the ~64KB pipe buffer — invisible on ordinary commits, and a
   fail-open on exactly the large ones you most want checked. Plain `grep`
   (output to `/dev/null`) drains the stream and is safe. This bit
   `check-agents-md-fresh.sh` and `check-lanes-inventory.sh`; it is also why
   the whole-tree staging above made them *look* broken.

These checks are covered by `scripts/hooks/test-ci-doc-invariants.sh`, which runs
before the staging step. It clones the repo (a fresh clone, not a linked worktree — a
worktree resolves the marker from the primary checkout and would not reproduce
CI), breaks the tree two ways, and asserts each gate blocks **with** the
staging step and is a **false green without it**. That second assertion is the
point: it fails the moment someone simplifies the staging step away.

The first version of this job shipped without the staging step and was caught by
the codex adversarial CR lane, not by CI — the job was green on a tree it had
never looked at. Verifying it by hand had the same blind spot: running the gates
in a clean worktree returns rc=0 whether they checked anything or not.

### Pre-commit gates and their CI copy

A contributor without hooks installed, or committing with `--no-verify`, skips
every pre-commit gate. Ten gates had no CI copy; each is now either mirrored in
CI or inherently local. `scripts/ci/lint-changed.sh` is the one list of the lints that look at
the changed lines or files only. The `lint` job of a pull request (`pr.yml`)
runs it; the check before the upload does not.

| Gate | CI copy |
|---|---|
| `no-history-comments` | `scripts/ci/lint-changed.sh`, `history-comments`: base copies of `check-history-comments.sh`, `ticket-refs.awk` and `ticket-ref-allow.tsv`, run as `--range <base>`; refuses an added ticket key in any tracked text file unless a rule row covers it (a PR cannot widen the list that judges it); a base without the gate, the classifier or the rule list is a red job; the same rule covers a key in a pre-commit hook name, a hook deny message and a command description; it also refuses an added ponytail marker (the word and a colon) outside a whole-file row of the rule list, and its refusal says to record the limit as a ceilings-ledger row with `scripts/ledger/ceiling-add.sh add` (`docs/internals/code-comments.md`) |
| `no-new-ticket-ids` | `scripts/ci/lint-changed.sh`, `new-ticket-ids`: the base copy of `check-new-ticket-ids.sh`, run as `--range <base>`; refuses an added ticket key in any tracked file or file name with no allow list; a missing base sha or base copy is a red job |
| `no-new-go-comments` | `scripts/ci/lint-changed.sh`, `go-comments`: the base copies of `scripts/lib/prim.sh`, the Go source under `scripts/lint/gohygiene` and the gate itself, run as `check-go-hygiene.sh --range <base>`; refuses a changed `.go` file that holds more stray comments than its base version (`docs/internals/code-comments.md`); a base without the gate is a red job; its suite is `scripts/lint/test-check-go-hygiene.sh` |
| `pip-hashes` | `scripts/ci/lint-changed.sh`, `pip-hashes`: the base copy of `check-pip-hashes.sh` over the changed `requirements*.txt` files; a base without the gate is a red job |
| `bundle-registry-lint`, `no-mcp-sdk-v1`, `fail-open-lint` | On `main` through their own tests, which read the real tree. The step "tree-only pre-commit gates (PR range)" in `ci.yml` is for pull requests only, and no pull request starts `ci.yml` any more. In that step each runs from its BASE copy (a PR cannot weaken the gate that judges it; `bundle-registry-lint`'s `scripts/himmelctl` lib and hook launcher are staged from base too; `fail-open-lint` runs the BASE suite, lint and fixtures laid over a copy of the PR tree, since the gate cds to the tree it judges); a missing base sha or base copy is a red job. Pinned by `scripts/ci/test-ci-lint-tree-gates.sh` |
| `trust-node-suites` | already mirrored: the ungated `lanes-and-trust-suites` job runs `node --test scripts/trust/tests/*.test.mjs` on every PR |
| `worktree-isolation` | local by nature: it refuses a commit made on `main` from the primary checkout (an editing-station rule); a CI runner commits nothing |
| `merged-branch-check` | local by nature: it warns that the committer's local branch is already merged into `main` (stale-branch edits); CI checks out a detached merge ref with no local branch to be stale |
| `template-version-push` | local by nature: `--pre-push` reads the push range handed over by git on stdin, which does not exist on a runner |
| `telegram-fork-drift` | local by nature: it compares the pinned fork with the upstream plugin cached under `~/.claude/plugins` and skips when that cache is absent (a runner); drift is not a property of a PR |

### Pre-push gate delivery — push from the branch's OWN worktree

The working-tree caveat above is sharper at **pre-push** time, because the
pusher's working tree and the pushed content are routinely different trees.
pre-commit's pre-push hooks (shellcheck, gitleaks, the attestation gates) lint
the tree at the pusher's cwd, never the commits on the wire — so pushing a
worktree branch from the primary checkout, which sits on `main` by design for
the whole lane workflow, lints **main's** copy of every file the branch touched.
Findings then cite line numbers the branch does not have (unreproducible by
running the linter directly, which is what made the machine-lock liveness fix cost a full extra
lane round), and, in the common case, it fails **OPEN**: a branch whose touched
files are clean on `main` passes a gate that never inspected it.
`check-cr-before-push.sh` — the first himmel-owned pre-push stage, reached
through the `pre-push.legacy` shim while git's raw ref stream is still intact —
now refuses that shape before any other work: a push into `refs/heads/<b>` whose
commit is not this worktree's HEAD exits 2 naming both branches. Comparing the
SHA rather than the branch NAME is deliberate — it also catches
`git push origin <sha>:refs/heads/b`, `HEAD~3:refs/heads/b`, and a tag pushed
onto a branch, each of which lints a tree the push does not carry. Detached HEAD
refuses too. Deletes and non-branch destinations are exempt (no working-tree
content is claimed), a DIRTY working tree is a named, still-open ceiling, and
`PUSH_FOREIGN_REF_OK=1 git push …` (a per-command prefix reaches this git hook) is the explicit bypass — it
accepts a gate result computed from the wrong tree. **So: `git -C <worktree>
push …`, not `git push <branch>` from the primary.** Note pre-commit OR-folds
the legacy hook's exit code (`retv | run(...)`) rather than short-circuiting, so
the configured hooks still run and their misattributed output still prints below
the refusal; the push is refused all the same. The shim itself is the delivery
seam and had its own hole: it resolved the gate via `git rev-parse
--show-toplevel`, which from a worktree is the WORKTREE root, so every worktree
ran its own base commit's copy and any pre-push hardening silently skipped
worktrees created before it. It now resolves the primary checkout (first entry
of `git worktree list --porcelain`, falling back to the `--git-common-dir`
parent) and fails closed if no gate is found there. **The shim is a file under
`.git/hooks/`, so it is not delivered by `git pull`** — re-run
`bash scripts/hooks/install-cr-pre-push-legacy.sh` (or `scripts/setup.sh` /
`scripts/setup-hooks.sh`, which call it) once per clone after this change.
Spec: `scripts/hooks/test-install-cr-pre-push-legacy.sh`,
`scripts/hooks/test-check-cr-before-push.sh`.

### Worktree ownership

Both `scripts/setup.sh` and `scripts/setup-hooks.sh` call
`scripts/hooks/install-worktree-owner-hook.sh`. A different post-checkout
hook or a custom hooks directory stays untouched. Setup warns and continues.
The hook writes once, on the initial checkout. A tree created without checkout
can therefore have no record. Run `bash scripts/lib/worktree-owner.sh list`
to see the recorded thread, session, branch and commit. If both session IDs
were inherited, the record names Claude even if Codex created the tree.
A record is a lead for finding the owner. Its presence or absence never
authorizes removal.

### `check-main-ref-transaction.sh` — main-branch reference-transaction guard

This is a **git** `reference-transaction` hook, not a Claude PreToolUse hook —
it is not in `.claude/settings.json` or the `wire-hook-bash.mjs` inventory, and
it could not be: `pre-commit install --hook-type` does not support
`reference-transaction` at all (its own `--help` lists commit-msg,
post-checkout, post-commit, post-merge, post-rewrite, pre-commit,
pre-merge-commit, pre-push, pre-rebase, prepare-commit-msg — this type isn't
among them), which is exactly why it needs its own installer, below.

The rule: refuses an update to `refs/heads/main` whose new oid is not already
an ancestor of `refs/remotes/origin/main`. Creating a local commit on main —
`git commit`, `merge`, `rebase`, or `reset --hard` to an unpublished oid — is
refused; a fast-forward to already-published history (`git pull --ff-only`,
`fetch` + `merge --ff-only`, `reset --hard origin/main`) is not.

Why this hook type: `d05ef8ca` (and three earlier instances) landed directly
on private main via `git commit --no-verify` then `git push --no-verify`,
which skips `pre-commit`, `commit-msg` AND `pre-push` wholesale — so
`check-worktree-isolation.sh`, `check-graph-artifact-branch.sh`,
`check-commit-msg.sh` and `check-push-target.sh` all fire correctly and were
verified working, but never RAN. `reference-transaction` is not one of the
hook types `--no-verify` disables, so it complements those four gates rather
than replacing them. Server-side branch protection is not an option here:
both the branch-protection and rulesets APIs return HTTP 403 "Upgrade to
GitHub Pro" on this private repo.

Installation: `.git/hooks/` is untracked, so the tracked script alone is NOT
the protection. `scripts/hooks/install-main-ref-transaction.sh` (called from
BOTH `scripts/setup.sh` and the lighter `scripts/setup-hooks.sh`, the same two
call sites `install-cr-pre-push-legacy.sh` uses in the pre-push section above)
installs a shim that execs the tracked `check-main-ref-transaction.sh` via
`bash` explicitly (never relying on the target's own exec bit surviving every
checkout/platform). Five review rounds found the installer (and
`/himmel-doctor` check C32, which must stay in sync) re-deriving something by
hand that was already solved elsewhere, wrong in a new way each time:

- **Where does git look for a hook?** `core.hooksPath` set makes git stop
  looking at the common dir at ALL; a RELATIVE `core.hooksPath` resolves PER
  WORKTREE (not shared, breaking the common-dir guarantee); `git rev-parse
  --git-common-dir`'s own relative output is relative to the invoking
  directory, not the worktree top. All three close the same way: ask git
  directly instead of re-deriving its answer — `git rev-parse
  --path-format=absolute --git-path hooks` is git's OWN resolution of "where
  does a hook file belong," already correct for `core.hooksPath` unset,
  relative, or absolute, from any cwd, per worktree. When `core.hooksPath` is
  relative, the installer additionally enumerates every linked worktree
  (`git worktree list --porcelain`) and installs into each one's own
  resolved location, since a single install would otherwise leave every
  worktree but one unprotected — with one stated, accepted limit: only
  worktrees that **exist at install time** are covered; a worktree created
  afterwards has no shim until the installer is re-run (a Suggestion the
  installer documents rather than silently under-covers — see its own header
  — and the honest fix is operational: re-run `install-main-ref-
  transaction.sh` / `setup.sh` / `setup-hooks.sh` after `git worktree add`
  whenever `core.hooksPath` is relative). C32 reports on its OWN checkout
  only; it does not enumerate siblings.
- **How do you embed one string (the target path) in another (the hook
  file) and read it back safely?** Two attempts each broke differently: an
  `eval`-ed `target=...` assignment extracted from the hook file was
  exploitable outright — the marker gating entry into that code path
  authenticates NOTHING (a comment, copyable by anyone), so a hook carrying
  the marker plus a hostile `target=$(...)` executed arbitrary commands
  during a supposedly read-only doctor run. Replacing it with a literal
  `# himmel-main-ref-target: <path>` comment (read verbatim, never parsed)
  closed the code-execution class but broke a third way: a checkout path
  containing a literal embedded newline byte (legal on POSIX filesystems)
  terminates the comment line early and injects a new line of shell into the
  file. The fix removes the question rather than patching it a third time:
  the target now lives in EXACTLY ONE place, `git config --local
  himmel-main-ref.target <path>`, set once by the installer — git's own
  config subsystem already solves "store an arbitrary byte string, retrieve
  it exactly" (verified: a value containing `$`, backticks, `"`, and a
  literal embedded newline all round-trip byte-exact), and it is naturally
  shared across every linked worktree via `--local`. The shim is now 100%
  STATIC (identical bytes at every install site, nothing per-checkout
  interpolated into the file at all) and reads the value back the same way
  at hook-run time; C32 reads it the exact same way too. Nothing is ever
  parsed out of the hook FILE's content any more beyond the plain
  marker-presence check.

C32 verifies the resolved hook is present-with-marker, executable (git
silently ignores a non-executable hook on Unix), and that its configured
target genuinely resolves before reporting OK, and otherwise reports missing
/ foreign (a reference-transaction hook exists but carries no Himmel marker —
refused to overwrite) / non-executable / target-vanished / no-target-
configured. Every one of these is the same lesson: writing the hook file is
not the same fact as git actually running it — a C32 OK proves the marker,
the executable bit, and the resolved-target readability, all at the moment it
ran; it cannot prove none of those has changed since, and it says nothing
about sibling worktrees.

Two deliberate fail-open decisions, so neither gets "fixed" back into a
fail-closed that bricks the repo:

- `refs/remotes/origin/main` unresolved (a fresh clone mid-setup, a
  differently-named remote) → allow, with a warning. There is no published
  main to bypass, so this cannot be this guard's bug class.
- The shim's configured target (`git config --local himmel-main-ref.target`)
  stops resolving (the checkout that ran the installer got moved, renamed, or
  pruned) → allow, with a warning. `reference-transaction` fires on EVERY ref
  update in the repo — `fetch`'s `refs/remotes/*`, stash, tags, every branch —
  so refusing on a broken shim would fail every such operation repo-wide,
  recoverable only by knowing to delete an untracked file under
  `.git/hooks/` that no `git diff` ever shows.

Escape: `MAIN_REF_TRANSACTION_OK=1` as an ordinary PER-COMMAND prefix (no launching-shell rule, unlike `EDIT_ON_MAIN_OK`; logged to `<git-common-dir>/main-ref-overrides.log`); `.single-writer` at the repo root opts a repo out. Both are specified in the `check-main-ref-transaction.sh` header.

Known residual, stated plainly rather than left for someone to discover: `git
-c core.hooksPath=/dev/null commit` bypasses this hook (and any client-side
git hook — an inherent limit of the mechanism, not something closable at this
layer).

Spec: `scripts/hooks/test-check-main-ref-transaction.sh`.

### Portable export — `.pre-commit-hooks.yaml`

See [`docs/luna/pr-lane-guard.md`](../luna/pr-lane-guard.md) for the consumer setup; `.pre-commit-hooks.yaml` exports `pr-lane-isolation` and `worktree-isolation` (bypass with `SKIP=<hook-id>`).

## Prompt-stage Hooks (wired in NEITHER lane)

Covers both prompt-stage events: `UserPromptSubmit` (fires on submit, sees the
raw typed text) and `UserPromptExpansion` (fires when a slash command expands,
can block the expansion, and matches on `command_name`). **Neither event is
wired in either lane today** — the one script written against either ships
unwired, deliberately, because `.claude/settings.json` is operator-only.

**Neither `.claude/settings.json` nor `.codex/hooks.json` has a
`UserPromptSubmit` key** — no hook fires on prompt submit in either lane.
`improve-on-submit.sh` was deleted after it was dropped
from the Claude settings as a no-op (#899) and the Codex hook-set prune dropped the
leftover Codex copy, which was costing a `pwsh`→`cmd`→`bash` spawn on every
Codex prompt to reach a guaranteed `exit 0`. (`inject-initiative.sh` is a real
Claude-lane hook, but it fires on `SessionStart`, not `UserPromptSubmit` — see
below.)

### `block-pr-check-args.sh` — `/pr-check` no-argument fence, SHIPPED UNWIRED

The one script in the repo written against a prompt-stage event. It refuses
`/pr-check` carrying any argument, so a stale `/pr-check <repo-path>` cannot
review the CURRENT repo — and clear ITS marker — instead of the one meant.
It fires on **`UserPromptExpansion`**, not `UserPromptSubmit`: that event
carries `command_args` as a first-class field, so the hook reads the argument
the harness already split out rather than parsing raw prompt text.

**CLAUDE LANE ONLY.** `UserPromptExpansion` is a Claude Code harness event.
`.codex/hooks.json` supports only `PreToolUse`, `PostToolUse`, `SessionStart`,
`SessionEnd` and `Stop` — there is **no prompt-stage event in the Codex lane at
all**, so this hook has nothing to attach to there and `/pr-check <path>` stays
silently ignored under Codex even after the Claude side is wired. The Codex
twin says so in its own words rather than inheriting the Claude runbook's
"refused" wording. Closing that half needs a Codex-side event that does not
exist today, or a different mechanism; it is tracked as unfinished, not done.

**It is INERT until an operator wires it** — `.claude/settings.json` is not
agent-writable, and as of this writing neither lane has a
`UserPromptExpansion` key either, so an unwired checkout still silently
ignores arguments:

```json
"UserPromptExpansion": [
  { "matcher": "pr-check",
    "hooks": [ { "type": "command",
                 "command": "bash \"$HIMMEL_REPO/scripts/hooks/block-pr-check-args.sh\"" } ] }
]
```

**Anchored on `HIMMEL_REPO`, deliberately not `CLAUDE_PROJECT_DIR`.** The rest
of the hook stack is wired through `$CLAUDE_PROJECT_DIR` because those hooks
guard work happening *in himmel*. This one does not: `/pr-check`'s supported
foreign-repo lane is a session whose cwd IS the repo under
review, so there `CLAUDE_PROJECT_DIR` resolves to the REVIEWED repo — and
wiring a security hook through it would either execute a crafted repo's own
`scripts/hooks/block-pr-check-args.sh` as a hook, or point at a path that does
not exist so the guard silently never fires. `HIMMEL_REPO` arrives from outside
any repo (adopt/setup writes it into settings.json `env`) and a reviewed repo
cannot forge it. Same reasoning as `/pr-check`'s `<himmel_dir>`
resolution: a guard must not be located by the thing it guards against.

Fails **closed** (security fence, not a workflow nudge): missing `jq`, invalid
JSON, or any unexpected rc exits 2. Wired with its matcher it only ever runs
for `/pr-check`, so that bounds the blast radius to that one command. Bypass:
`PR_CHECK_ARGS_OK=1` in the launching shell.

**Why a hook and not runbook prose:** two in-prompt fixes were tried and
both were rejected on review. Anything that lets the runbook OBSERVE the
argument has already brought the untrusted value inside the boundary it is
defending — so the refusal has to happen before the prompt is assembled.

**Event-schema note for the next hook author (verified against `claude.exe`
2.1.251, which disagrees with the published docs on two points that each
produce a hook that silently never fires):** the payload fields are
`command_args` and `prompt` — there is no `command_input` and no
`expanded_prompt`; blocking is top-level `{"decision":"block"}` or exit 2,
because `hookSpecificOutput.permissionDecision: "deny"` is **PreToolUse-only**;
and the matcher compares against the bare `command_name` (`pr-check`, no
leading slash).

## Claude PreToolUse Hooks

The PreToolUse matchers of `.claude/settings.json` (the inventory; a shared
guardrail appears under several `--chain` matchers) wire the guardrail
scripts that fire BEFORE Claude executes tool calls. Among them:
`auto-approve-safe-bash.sh`, `check-cr-marker-on-pr-create.sh`,
`block-jira-compound-write.sh`, `block-tail-pipe-on-gates.sh`,
`block-read-secrets.sh`, `block-destructive-commands.sh`,
`block-git-stash.sh`, `block-rogue-claude-schedule.sh`,
`block-chokepoint-env-prefix.sh`, `require-quiet-run.sh`,
`block-edit-on-main.sh`, `guard-memory-capture.sh`,
`orchestrator-inline-guard.sh`, `block-backend-tier.sh`, `mcp-policy.sh`, and
`auto-arm-on-cap.sh`. Most BLOCK risky operations;
`auto-approve-safe-bash` GRANTS permission for safe ones so they don't
hang; `auto-arm-on-cap` is a fail-open watchdog that blocks one tool call (exit 2) when usage crosses its threshold;
`mcp-policy` only tracks MCP calls and always allows — see
[MCP policy tracking](#mcp-policy-tracking).
Further guards, the PreToolUse entries of the himmel-ops plugin's
`hooks.json` (its inventory), among them `block-docker-privesc.sh`,
`block-merged-pr-commit.sh`, `block-unresolved-cr-merge.sh`,
`block-rogue-codex-exec.sh`, `guard-implementor-dispatch.sh`,
`guard-chief-dispatch.sh`,
`block-worker-write-fence.sh`,
`block-graphify-egress.sh`, and
`block-lesson-enforcement-writes.sh`, are shipped
via the **himmel-ops plugin `hooks.json`** rather than `.claude/settings.json`
(so they can be agent-installed without a settings self-mod veto — same
delivery path as `inject-minerva-critic.sh`, the plugin's Skill-matcher
critic INJECTOR rather than a guard, see its own section below); they
are live only after `/himmel-ops:himmel-update` (marketplace re-sync) + a fresh session.
`block-docker-privesc.sh` and `block-merged-pr-commit.sh` fail CLOSED
(security boundaries); `block-rogue-codex-exec.sh` (raw `codex exec` outside
`scripts/codex/dispatch-codex-exec.sh` — no ACL preflight, no model/sandbox
pins, no job registry, and no watchdog, so a wedged raw run is exactly the
invisible hang an unattended run must never have; bypass `CODEX_EXEC_RAW_OK=1`) fail CLOSED only for
suspicious-token commands when jq is missing or parsing fails; `block-unresolved-cr-merge.sh` blocks when it can
evaluate but fails OPEN on every CR/CI-gate API/dependency error (by
design) — except the bounded initial PR lookup on a real merge, which fails
CLOSED;
`guard-implementor-dispatch.sh` is a COST guard and fails OPEN (see its own
section below); `guard-chief-dispatch.sh` is a WORKFLOW fence and fails
OPEN (see its own section below); `block-worker-write-fence.sh` fails CLOSED on a dispatched
worker (`HIMMEL_WORKER=1`; a missing `jq` blocks rather than allows — see its
own section below); `block-lesson-enforcement-writes.sh` fails CLOSED only once its own
loop seam (`HIMMEL_LESSON_LOOP=1`) is active (see its own section below);
`block-graphify-egress.sh` delegates its verdict to the shared corpus ×
provider × purpose policy rather than duplicating it here — see
[`egress-matrix.md`](egress-matrix.md).

**Bypass convention (applies to every guardrail hook that documents a bypass
env var — not all of them do):** session-sticky
env vars must be set in the shell that LAUNCHED Claude Code
(`EDIT_ON_MAIN_OK=1 claude`). Claude cannot inject env vars into hook
processes, so per-call prefix syntax does not work. Bypass lasts until
the Claude process exits — restart without the var to re-enable.
Alternative: comment the hook stanza in `.claude/settings.json`.
(`auto-approve-safe-bash` has no bypass — it only ever grants; to disable
it, comment its stanza.)

### `orchestrator-inline-guard.sh` — inline implementation by a chief

A PreToolUse hook on `Edit|Write|NotebookEdit` that stops a chief session
implementing inline instead of dispatching a worker.

- **On-switch.** It acts only when the launching shell sets `HIMMEL_CONSOLE=1` or
  `HIMMEL_ORCHESTRATOR_GUARD=1`. It reads no transcript and does not guess the
  model: either switch arms a top-level session whatever its model tier, and a
  session with neither is never gated.
- **Scope.** The edited path must be an implementation surface: `scripts/**`,
  `marketplace/plugins/*/src/**` or `.claude/commands/**` (any file there; elsewhere
  a markdown file is prose and never gated). Docs, handovers, scratchpad, `.git`, ledgers and `*.jsonl` are never gated, and
  neither is an edit during a merge or rebase.
- **Budget.** The first implementation edit on a branch is allowed and recorded under
  `<git-common-dir>/inline-impl-spent/` (the default branch is never charged, and if the
  record cannot be written the edit is still allowed and the spend is not recorded). A later edit of that same path in the same
  session is a retry and is allowed; any other edit is denied (exit 2 and a JSON deny)
  and names the Agent tool, `edit-runner` and the Fable tier as the way out.
- **Fork child.** A payload with `agent_id` is exempt (fresh leaf or worker) unless its
  `agent_type` is `fork`: a fork of a chief is denied every implementation edit, with
  no exemption, and is steered to a fresh Sonnet or Haiku worker or `edit-runner`.
- **Knobs** (set in the launching shell): `INLINE_IMPL_OK=1` is an audited override,
  `ORCH_GUARD_DISABLE=1` is a silent kill switch, `ORCH_GUARD_LOG` and
  `ORCH_GUARD_STATE_DIR` redirect the fire log and the budget directory (test seams).
- **Fire log.** `~/.claude/orchestrator-inline-guard/fires.jsonl` gets a best-effort row
  (an append failure is ignored) per decision: `exempt-allow`, `exempt-allow-unrecorded`, `retry-allow`, `deny`,
  `deny-fork`, `override`, `allow-no-branch`, `allow-default-branch`.

- **Subagent discriminator (settled, do not retry).** The documented signal is the
  `agent_id` payload field, present only when the hook fires inside a subagent call. A
  first attempt keyed the exemption on `CLAUDE_CODE_CHILD_SESSION=1` and was falsified:
  the genuine top-level orchestrator session launched through the scheduled-launch
  path carries it too, because an Agent-tool dispatch runs as a nested sub-invocation
  of the same top-level session (same session id, same transcript file), so the
  variable means this CLI process was itself launched as a child of something and
  would silence the guard for the very parent it targets. `agent_id` or nothing.
- **Payload fields** (PreToolUse, code.claude.com/docs/en/hooks): `session_id`,
  `prompt_id`, `transcript_path`, `cwd`, `permission_mode`, `effort`, `tool_name`,
  `tool_input`, `tool_use_id`, and `agent_id` and `agent_type` inside a subagent. There
  is no `model` field, which is why the guard keys on the launching shell's switch.

Every unresolvable input (no `jq`, no repo, no branch) allows, except that a fork is
denied before the branch is resolved, so a fork is denied even in a detached
worktree; a deny needs the recorded state file, or a fork, as positive evidence.

### Hook timeout policy + latency SLO

**Every command hook in `.claude/settings.json` and in the himmel-ops plugin
`hooks.json` carries an explicit `timeout`.** An unset command-hook timeout
inherits Claude Code's 600 s default, so a wedged hook stalls the tool call for
ten minutes — and a PreToolUse command hook that times out fails **OPEN**, which
means the guardrail is silently skipped rather than loudly broken. Same hang
class already fixed in the Codex hook runner, pointed at our own stack.

Two tiers, sized from measurement (never guessed — a bound that can fire under
normal suite load is worse than 600 s):

| Tier | Timeout | Membership |
|---|---|---|
| **fast guard / injector** | `15` | nothing slow runs *inside the hook's own runtime*: string analysis, a registry read, at most one `py_armor` call — **or** an outbound call that is `detach_run`-ed and therefore outside the bound |
| **synchronous external call** | `60` | the hook itself blocks on `gh`, `at`/`crontab`, or ≥2 `py_armor` calls (each capped at `PY_ARMOR_TIMEOUT`, default 10 s) |

A `--chain … --each` entry (see [One chain before a shell
command](#one-chain-before-a-shell-command)) keeps the tier on each member and
outlives the sum of them.

Both tiers size a **single** hook. A plain `--chain` entry is bounded as
a unit, so it takes `60` once it has several members regardless of their tier
(`180`, declared, on the four Claude Code PreToolUse chains) —
the bound has to cover them serially, or the tail of the chain is skipped
fail-open. See the dispatcher section below.

The tier follows what the hook **waits on**, not what it ultimately causes.
`telegram-notification.sh`, `telegram-session-end.sh` and `jira-nudge-on-end.sh`
all reach the network, but every one of them `detach_run`s the `curl` and
returns — measured 176–234 ms — so they belong in the fast tier; bounding them
at 60 s would protect nothing.

60 s members: `block-edit-on-main.sh` (2 `py_armor` calls), `auto-arm-on-cap.sh` /
`auto-arm-on-subagent-cap.sh` (`py_armor`),
`trigger-cr-on-pr-create.sh` / `trigger-cr-on-push.sh` (`gh api --paginate` +
`gh pr comment`), `block-merged-pr-commit.sh` / `block-unresolved-cr-merge.sh`
(gh-backed `branch-shipped.sh` / `review-merge-gate.sh` / `ci-green-gate.sh`).
Hooks that already carried an operator-chosen bound
(the 10 s ledger hooks, the 10–30 s SessionStart injectors, the 10 s Stop hook)
keep it — all measured with ≥8× headroom. The same convention already lives in
`wire-hook-bash.mjs`, which splices new SessionStart siblings at `timeout: 30`.

### Claude PreToolUse dispatcher

Twin of the Codex dispatcher (see
[`harness-compat.md`](harness-compat.md)). Claude Code launched one
`node run-hook-with-bash.js <script>` per settings entry, and a Bash tool call
matched 13 of them. `run-hook-with-bash.js --chain a.sh b.sh …` runs the same
guardrails, in the same order, from **one** node process (Bash tool call: 13
matching entries / 11 launcher processes → 4 entries / 2 launchers).
**What drops is the node launches, not the Git Bash ones** — the members stay one
shell each by design (no extra wrapper shell), so the per-Git-Bash pool cost is
unchanged; only the launcher's own process count falls.

- **Matchers are disjoint** — `Bash`, `PowerShell`, `Read|Grep`, the Edit/Write
  family, the atlassian MCP matcher. Two matching blocks would re-multiply the
  launches, so `run-hook-with-bash.test.mjs` asserts pairwise disjointness over
  the literal tools they name (mirroring the parity gate's OVERLAP probe). The
  cost of disjointness is that a guardrail guarding several tools appears in
  several chains — `wire-hook-bash.mjs`'s `EXPECTED_SCRIPT_ORDER` is therefore
  the *flattened* document order, with those repeats, still frozen exactly.
- **Whole-chain validation first.** A missing or duplicated member denies
  outright (exit 2), before any member runs — never a prefix of the chain.
- **First deny wins and short-circuits**: a member's exit 2, or a deny expressed
  as JSON on exit 0, is emitted verbatim and ends the chain. Safe because every
  chained hook is a pure check. Side-effecting hooks **stay out of every chain**,
  so an earlier deny cannot suppress a side effect that used to happen
  unconditionally: `auto-arm-on-cap.sh` on its own `*` entry, and the PostToolUse
  `trigger-cr-on-pr-create.sh` / `trigger-cr-on-push.sh` pair, deliberately left
  as two sibling entries. Chaining that pair reads like one more launch saved,
  but it makes the push-triggered review reachable only if the PR-triggered one
  does not deny first — don't.
  Both post only on a **himmel-armed** repo (a scope added after the pair
  commented `@coderabbitai review` on an upstream PR opened from this machine):
  the PR's `owner/repo` must be this clone's armed origin (`git config --local
  himmel.coderabbit true`, `coderabbit-available.sh`) or be named in `CR_TRIGGER_REPOS`
  (comma-separated `owner/repo` allowlist). Anything else gets a stderr advisory
  and no comment — the sanctioned review path for a foreign diff is the
  hermes/codex critic (`scripts/cr/critic-first-pass.sh`). The guard sits in
  `cr_trigger_post_review` (`scripts/lib/coderabbit-trigger-ledger.sh`), the one seam
  both hooks and the forge seam post through.
- **The Claude lane.** `claudeLane` (exported by `run-hook-with-bash.js`) is true
  only when the raw call's `tool_name` is exactly `Bash`, the harness translation
  left the input unchanged and the input carries no `himmel_lane`. A Grok or
  Grok Build call (always translated), a Codex or Antigravity call (`himmel_lane`)
  and any other tool are outside it and keep today's behaviour in every decision
  the runner takes per lane. Each `hook-runs.jsonl` row records the lane's
  decision as `fast: {verdict, reason}`; for now `verdict` is always `none`, with
  reason `lane` outside the Claude lane and `not-consulted` inside it.
- **`timeout` bounds the WHOLE chain, not each member** — a chain is **serial**,
  so the entry's budget is shared by every member. It is therefore sized for the
  chain, never taken as the max of its members: the members' 15 s fast-guard
  bound would become a 15 s budget for all ten of them, and a single slow member
  could burn it before the later security guards ever ran — a PreToolUse timeout
  fails OPEN, so those guards would be silently skipped. The four Claude Code
  PreToolUse chains declare `--entry-timeout-s=180` and carry `"timeout": 180`
  (R5 in `run-hook-with-bash.test.mjs` keeps the two equal): a must-run guard
  gets more time when the host is slow. A declared ceiling moves only the entry
  deadline, which is the ceiling minus the safety margin below: each member's own
  window stays capped by `memberTimeoutMs()`, so a must-run member that does not
  decide inside its own window is still denied, and so is one that has not
  decided by the declared deadline. A must-run member with less than its 500 ms
  minimum window left before that deadline is denied without being spawned. A caller that declares no ceiling keeps the 60 s
  default and its `timeout` of at least 60 (the Antigravity PreToolUse entry,
  under its 60 s host timeout). See the SLO note below.
- **Each member is bounded too, and the bound is budget-aware — warn-only
  members share the clock, must-run members get their own window capped by an
  entry-safe deadline.** The entry timeout alone still lets one
  hung member spend the whole thing, so the launcher gives every *warn-only*
  member the smaller of the 15 s fast-guard bound and what is left of the 50 s
  whole-chain budget — floored at 500 ms, so a spent budget clamps the tail
  without starving it to a 0 ms slice (`RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS` /
  `RUN_HOOK_CHAIN_BUDGET_MS` override the first two). A member that outruns its
  bound is killed, **named on stderr, and skipped** — the chain continues,
  which is what happened before the collapse when Claude Code killed a hung
  *entry* and its siblings ran on. Deliberately not a deny: turning a slow
  warn-only guard into a hard block on the tool call is a worse failure than the
  one being bounded.

  A `MUST_RUN_CHAIN_MEMBERS` security guard is different: it must never be
  silently skipped just because an upstream warn-only neighbour spent the
  shared budget, so it gets its own full `memberTimeoutMs()` window regardless
  of what the shared clock has left. Left uncapped, that exemption is its own
  hazard — several must-run members (or one that hangs) can collectively
  outrun the entry's own `timeout`, and a killed PreToolUse entry fails OPEN,
  silently skipping every member that had not yet run, where the launcher
  itself would have denied. So a must-run member's window is *also* capped, by
  an entry-safe deadline: `min(memberTimeoutMs(), entryDeadline − now)`, where
  `entryDeadline` is the entry's own `timeout` (`RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS`,
  default 60 s for a chain that declares no ceiling) minus a safety margin
  (`RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS`, default 5 s) for the launcher's own
  start-up and exit overhead. When even the 500 ms floor cannot fit before that
  deadline, the launcher denies **without spawning the member**, fail-closed,
  naming whichever prior member actually spent the shared budget — the same
  guarantee a real timeout/crash inside the window already gives,
  just reached one step earlier. That consumer note is scored by
  how much of each prior member's run happened *before* the shared budget's own
  deadline, not by raw elapsed time, so a must-run member that ran long inside
  its own exempt window is never blamed for spend that happened after the
  shared budget was already gone. This is what keeps the chain inside the entry
  timeout even under the must-run exemption: every path — warn-only
  clamp, must-run's own window, or the pre-spawn deadline-exhausted deny — ends
  with the launcher reporting what it dropped or denied rather than being
  killed mid-chain with the tail skipped silently.

  On a declared chain, a must-run member's window is stretched 4 times when the
  chain sees the host is slow:
  - **pace:** once 2 members have run to completion, the lower median of their
    times is at least 500 ms (`RUN_HOOK_CHAIN_SLOW_PACE_MS`);
  - **load:** before that, the 1-minute load average per CPU is at least 2.0
    (`RUN_HOOK_CHAIN_SLOW_LOAD_RATIO`; 0 means any load counts). A load that
    cannot be read never counts as slow.

  The stretched window is capped by the declared deadline: process start plus
  the declared ceiling, minus a margin. By default the margin is the larger of
  5 s and a twelfth of the ceiling (15 s at 180 s);
  `RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS` replaces it. A declared chain never
  plans past that deadline, even before any stretch. The first stretch moves the whole chain onto that deadline,
  so a later member is never judged against the 55 s deadline the stretch has
  already passed. Nothing else changes. A guard that refuses, crashes or breaks
  its protocol is obeyed at any pace. A guard that still does not decide inside
  the stretched window is denied. A chain that sees no slowness keeps the
  windows above.

### One chain before a shell command

The 17 himmel-ops guards before one `Bash` call start as one entry, matcher `Bash`,
timeout 400 s. The form is `--chain --entry-timeout-s=N --each [member options]
"path" …`. The options before a path belong to that member only: `--window-s=S`
(default 15), `--himmel-scope`, `--optional`, `--fail-closed-when "X=1"`. They mean
what they mean on an entry of its own. The hooks after the command and the project's
own hooks keep their entries.

- **Time limits.** Each member has its own full window and shares no budget. `N` is
  at least the sum of the windows plus the larger of 30 s and `N`/12 + 10 s. That
  margin pays for the runner's own work, and the wirer checks it. A member that
  outlives its window is stopped and skipped, as Claude Code did with its own
  entry. `guard-readiness-tools.sh` refuses the call instead while
  `HIMMEL_READINESS=1`. When the entry can no longer give a member its full window,
  20 s before the entry timeout, the call is refused, whichever guard it is.
- **Hung members wait for each other.** Entries of their own hung side by side, for
  60 s at most. In the chain all 17 members can take 340 s. When GitHub does not
  answer, the two `gh` guards before a merge or commit take up to 120 s together.
- **The first refusal ends the chain.** Later members do not run, and a refusal beats
  an `allow` of an earlier member. An exit 2 with a text on stderr is passed on byte
  for byte. An exit 0 with a JSON refusal stays one if it has a visible reason, sound
  Unicode and only fields both harnesses take; the runner writes it anew from the
  values it checked.
- **Every other refusal ends the same way:** exit 2, a JSON refusal on stdout if the
  guard gave one, and a text on stderr, the JSON reason first. That covers a JSON
  refusal with another exit code, one without a reason, one with a wrong field, and an
  exit 2 without a text. Claude Code and Codex both block on it.
- **A pass keeps its text.** What a passing guard writes to stderr is passed on.
- **A guard that ends by a signal refuses at once,** whatever holds its output. Only
  the runner's own stop at the end of a window is not such a signal.
- **What the runner cannot judge, it refuses:** a call that did not arrive whole, a
  guard that cannot be started or whose output cannot be read, one that writes more
  than 16 MiB, an answer a chain cannot pass on (`updatedInput`, `defer`, a decision
  beside a key given twice, an `allow` with another event name, a byte order mark, a
  broken text or a field the plain form does not have), a failed
  look at whether the project is a himmel one, an error or a SIGTERM in the runner
  itself, and any end but a silent exit 0 of a guard that must run (the peer desk check may
  also answer a plain `allow`).
- **Two entries of their own are judged the same way:** those of the agent-native egress
  check and the peer desk check. Each has its own window under the entry's timeout, 12 s
  and 7 s.
- **An end without a verdict refuses.** For every way of starting the runner `run-node.sh`
  waits for node instead of becoming it, and sets `RUN_NODE_VERDICT=1`. The runner then ends
  with 90 (allowed), 91 (a check ended with another code) or 92 (refused), and `run-node.sh`
  makes 0, 1 and 2 of them. Any other end, a plain 0 or 2 included, is an end without an
  answer. The runner removes the variable before it starts a guard; without it, it ends
  with the codes of its checks. `run-node.sh` passes every stop it can catch on, such as a
  TERM. The `--each` runner then ends its running guard. A SIGKILL on node leaves that guard
  running, as with an entry of its own.
- **What an end without an answer means depends on the event.** The same holds when node is
  not found, when `resolve-node.sh` or the runner's file is missing, and when node cannot run.
  Before a tool call the exit is 2. At any other named event, and at every `--lifecycle`
  start, it is 1, so the harness shows the text and goes on. With no readable event it is 2.
  `run-node.sh` reads the event from the input itself, writes one sentence that begins with
  `himmel:` to stderr, and adds a line to `himmel-node.log` in the Claude folder. For another
  program than the runner only "cannot start" and "ended by a signal" count; else its own
  code stays.
- **An end the shell in front cannot catch is refused by the harness (decisions 2285 and 2302).** The
  entry sets `"onFailure": "block"`. So a SIGKILL, a crash of that shell, a stop before its
  trap stands and the entry timeout refuse the call. It did not run. Send it
  once more, then tell the chief. `guard-identical-denied-retry` does not count such a refusal. Claude Code says
  `failed; blocking because onFailure is "block"`, Codex says `PreToolUse hook failed. This hook is
  configured to block continuation on failure.`; himmel cannot set these texts.
- **Older versions.** Claude Code has the field since 2.1.295, Codex since 0.173.0
  (`scripts/lib/claude-version.sh`). An older one ignores it. So below it, or when the
  version cannot be read, `himmel-update.sh` pulls nothing, the installers leave himmel-ops out, and the doctor
  reports an error. `himmel-update.sh --only clis` updates both.
- **Updates.** Claude Code runs the plugin from the checkout, so its running sessions keep their paths.
  Codex runs a copy and deletes the old one; `install-himmel-codex.sh` puts it back while a Codex process runs,
  so that the turn in progress goes on. From its next message on, a running thread refuses every shell command,
  and so does a new one, until a person approves the new version with `/hooks`. The running thread then goes on without a restart.
- **A member that failed allows nothing.** With an exit code that is no refusal the
  next guard runs, and the failure is shown as a system message. An `allow` with such a code is
  dropped; an `ask` and a context stay.
- **Other tools.** A guard that also watches them keeps its old entry for them, with `Bash` taken out
  of the matcher. A guard that watched `*` has the matcher
  `^(|B|Ba|Bas|[^B].*|B[^a].*|Ba[^s].*|Bas[^h].*|Bash.+)$`: every name but `Bash`,
  without a lookahead, because Codex reads the same file with a regex engine that
  has none. A list that holds a regex starts with `.*Bash.+|.+Bash.*|`: such a matcher
  is unanchored, so `Bash` in it also took longer names. The new form means the same
  anchored and unanchored.
- **`Monitor`.** Claude Code gives a `Monitor` command to the `Bash` entries too, as
  a `Bash` call. The guard for all tools keeps `Monitor` in its own entry, so it
  runs twice there. That entry alone sees a WebSocket watch, and it alone sees that
  the tool is not `Bash`.
- **`guard-readiness-tools.sh` stays the first member.** Without a Node binary no
  member runs: the launcher refuses the call, with or without `HIMMEL_READINESS`.
- `bash-guard-chain.test.mjs` runs every guard's refusing and passing case both
  ways and names a guard that is missing from the chain. It, `bash-guard-chain-table.test.mjs`
  and `bash-guard-chain-table-held.test.mjs` run a table of every way a guard can end
  against one entry of its own, read as Claude Code and as Codex; run all three.

**SLO: p95 < 1 s per hook.** Claude Code runs matching *entries* concurrently, so
the stack's cost is roughly the slowest matching entry, not their sum — but a
`--chain` entry runs its own members serially, so that entry's p95 is their sum
(measured 2026-08-22: the 10-member Bash chain 2.1 s p95, the 5-member PowerShell
chain 1.3 s, both `warn:slo`, both far inside their 60 s bound). Measured on
OVERLORD8 (2026-08-21, 5–7 runs each, serial): the ledger hooks sit at ~60 ms and
the graphify `hook-guard` binaries at ~150–220 ms, but everything that spawns a
shell is **dominated by Windows process-start and therefore by whatever else the
box is doing** — the heaviest guards (`block-backend-tier.sh`,
`orchestrator-inline-guard.sh`, `auto-arm-on-*`, `guard-memory-capture.sh`) and
the tree-scanning SessionStart injectors (`inject-initiative.sh`,
`inject-where-are-we.sh`) measured 0.3–0.9 s
p95 on an idle box, 1.1–1.7 s p95 with a critic panel running alongside, and up
to 2.2 s p95 with several benchmark and panel processes competing at once. Which
hook is slowest changes run to run; the ceiling does not. Under real concurrent
load (19 hooks at once) the ticket's live bench put the whole chain at 595 ms
median / 1.25 s worst. **That ~7× load spread is the whole argument for 15 s
rather than a tight 3–5× p95 bound** — it still leaves ≈7× headroom over the
worst thing ever observed here, and it is 40× better than the 600 s default.

**Per-tool spawn inventory.** Counted from `.claude/settings.json`
alone (plugin chains from `marketplace/plugins/himmel-ops` and claude-hud add
more on top, and this count excludes them):

| Tool | processes / call | graphify hook-guard's share | after pricing |
|---|---|---|---|
| `Bash` | 31 | 1 (3%) | 30 |
| `Edit` | 16 | 0 | 16 |
| `Read` | 7 | 1 (14%) | 6 |
| `Grep` | 7 | 1 (14%) | 7 |
| `Glob` | 4 | 1 (25%) | 4 |

Counting rule: one process for the entry's top-level interpreter, plus one more
when the command routes through `run-hook-with-bash.js` (the `bash -l` wrapper
then the node runner), plus one per `scripts/hooks/*.sh` chain member the
runner spawns serially. The `Bash` figure is dominated by the 11-member
`--chain` entry (13 processes) — the graphify guard is ~3% there and
irrelevant; it is the **only** extra spawn on `Read` and `Glob`, the
highest-frequency tools, which is why pricing targets those.

Reproduce the counts with
`node scripts/hooks/bench-hook-stack.mjs` for latency and by reading
`.claude/settings.json` for the counts.

The bench spawns hooks through `run-hook-with-bash.js`'s `resolveBash()`, the
same resolver the wired hooks use: on Windows a bare `bash` can be the WSL
launcher or a 0-byte WindowsApps alias, which would time a different shell than
the session actually runs — or hang.

**Re-benchmark** (report-only, exits 0 — warn-only, not a gate):

```bash
node scripts/hooks/bench-hook-stack.mjs --runs 7
node scripts/hooks/bench-hook-stack.mjs --runs 7 --settings marketplace/plugins/himmel-ops/hooks/hooks.json
```

It replays each configured hook with a representative **benign** stdin payload
(an `echo`, an empty agent result) — once per matcher alternative, with p50/p95
taken per branch and the **worst** branch reported, so a hook that branches by
tool is sized off its slow path rather than having it averaged away — redirects the
write-through hooks at a scratch dir via their own env knobs
(`HIMMEL_TRUST_LEDGER_DIR`, `HIMMEL_SESSION_RUNS_LEDGER`, `AUTO_ARM_BIN=/bin/true`,
`AUTO_ARM_STATE_DIR`), and hard-**skips** the hooks that emit something
**outbound and irreversible**: `trigger-cr-on-pr-create.sh` /
`trigger-cr-on-push.sh` (their dedup ledger is keyed per head SHA, so a replay
burns a real trigger slot) and `telegram-notification.sh` /
`telegram-session-end.sh` / `jira-nudge-on-end.sh` (a replay sends real
messages). The hook still inherits the caller's real environment, credentials
included — that is deliberate, since a hook stripped of `PATH`/`HOME`/git config
takes an error path in milliseconds and the measurement is a lie. Keeping `SKIP`
correct is **not** left to whoever adds the next hook remembering this benchmark
exists: the suite scans every wired hook's source — comments stripped, following
one hop into the `scripts/lib` helpers it names — for outbound-emission markers
(`api.telegram.org`, the `session-status.ts` relay, `cr-trigger-ledger`,
`gh pr|issue comment`, a `gh api` that names a write method or passes REST
fields, a `gh api graphql` carrying a `mutation`, a `curl` with
`-X POST`/`--data`) and fails if one is missing from `SKIP`. *Reads* are
deliberately not markers — replaying a `gh api` GET is harmless, and
`gh api graphql -f query=…` is a read despite the `-f` (that is simply how
GraphQL variables are passed; `review-merge-gate.sh`'s reviewThreads query
false-positived on it) — and neither is
bare `gh pr create`, because this repo's hooks **guard** that command rather than
run it, so the string lives in guard prose and heredoc advisories (both
`check-cr-marker-on-pr-create.sh` and `inject-initiative.sh` false-positived on
it). It is a tripwire for the shapes that exist, not a proof of no egress; extend
the list when a new client shows up.

Read the `STATUS` column: `warn:failed` means a run spawn-failed, took a signal
or exited anything other than 0 (continue) / 2 (block) — exit 1 counts as a
failure here, because that is where a missing `jq` or a script bug lands, in a
few ms, and it would otherwise read as the fastest hook in the stack;
`warn:no-timeout` means a
hook is back on the 600 s default; `warn:tight` means its bound is under 3× its
own p95; `warn:slo` means it is over the 1 s per-hook SLO. `slowest_hook_p95_ms`
in the SUMMARY is the max across per-hook p95s, not a percentile across them —
the runner fires matching hooks concurrently, so the slowest matching hook *is*
what the session waits on. Re-run after adding a hook, or when the harness feels
sluggish, and update the tiers above if the shape moved.

The invariant is structurally pinned, not prose-enforced: `scripts/hooks/bench-hook-stack.test.mjs` asserts every command hook in both configs carries a timeout inside the allowed band; the `hook-lib-node-suites` entry in `.pre-commit-config.yaml` covers edits to both files.

### `run-node.sh` / `resolve-node.sh` — dash silent-no-op class

Every chained hook above is launched through `scripts/lib/run-node.sh`, which
Claude Code runs under `/bin/sh` — dash on Debian/Ubuntu — so a bash-only
expansion anywhere in that call chain aborts the file with dash's
"Bad substitution" before any guardrail fires. The first fix removed the bashism in
`run-node.sh` itself; the second found the same class one file downstream
(`resolve-node.sh`, which `run-node.sh` sources) — invisible to both the
literal-bashism grep (scoped to the wrong file) and the busybox-based control
(busybox ash implements the bashism dash doesn't). `scripts/lib/test-run-node.sh`
now checks every file the two `run-node.sh` copies source, not just the
launchers themselves, and prefers real `dash` over busybox for the
non-bash-POSIX-shell control.

The third member of the class was the first where the
*invocation convention*, not a bashism inside the chain, was the defect. Every
hook command was emitted as
`. "$…/run-node.sh" "$…/run-hook-with-bash.js" <args>`. POSIX leaves `.` with
operands beyond the filename **unspecified**, and dash drops them:

```text
dash -c '. probe.sh a b'   ->  $# = 0
dash -c 'sh  probe.sh a b' ->  $# = 2
bash -c '. probe.sh a b'   ->  $# = 2
```

so on Debian/Ubuntu `run-node.sh` reached its `exec "$_node" "$@"` with an
empty `"$@"` and ran a **bare `node`**. Handed the hook's own JSON payload on
stdin that node parses it as JavaScript and dies with a `SyntaxError` at rc=1;
handed nothing it exits 0. Claude Code treats a PreToolUse rc=1 as a
*non-blocking* hook error, so under either reading the tool call PROCEEDS — the
write fence, the destructive-command block, the secret-read block and the
review-owed marker gate were not merely quiet, they were OPEN. Neither reading is ever
rc=2, so it was never a DENY.

The fix has three parts. Both wirers (`scripts/hooks/wire-hook-bash.mjs` for
the 14 `.claude/settings.json` entries, `scripts/hooks/wire-plugin-hook-bash.mjs`
for the 21 `marketplace/plugins/himmel-ops/hooks/hooks.json` entries) emit
`command -p sh "…/run-node.sh" …` and recognise both superseded shapes as
legacy forms, so existing entries MIGRATE on the next run rather than being
refused as foreign. `run-node.sh` (both byte-identical copies) refuses an empty
`"$@"` with one stderr line and **rc=2** — a visible DENY — instead of exec'ing
a payload-less node. And `scripts/lib/test-run-node.sh` gained three cases: the
zero-argument refusal under both bash and dash, an assertion that no live hook
command carries either superseded launcher, and the hostile-PATH case below.
`.codex/hooks.json` does not reference `run-node.sh`, so the Codex lane needed
no twin change.

`sh` rather than `bash` because the hook-interpreter rule banned the bare `bash` token from
this inventory over Windows PATH roulette (the WSL stub, the 0-byte Store
alias, the "Select an app to open 'bash'" modal). `sh` is not that class:
Claude Code already runs the whole hook command through `sh -c`, so `sh` is
exactly as resolvable as the command line carrying it, and there is no
System32 `sh.exe` decoy.

**`command -p sh`, not a bare `sh`.** The first cut of this fix wired a bare
`sh`, and that traded one silent failure for another. Replacing the `.`
BUILTIN with an external launcher introduces a PATH lookup the dot form never
needed, and a hook shell's PATH is not ours to assume — the pinned-minimal-PATH
GUI/agent launch is the exact environment `resolve-node.sh` exists for.
Measured on a bash-`/bin/sh` station with `PATH=/nonexistent`, outer shell
started by absolute path:

```text
bash -c '. "$RUN_NODE" --version'             ->  rc=0    v24.20.0
bash -c 'sh "$RUN_NODE" --version'            ->  rc=127  sh: command not found
bash -c 'command -p sh "$RUN_NODE" --version' ->  rc=0    v24.20.0
```

The dot form survived because `resolve_node()` step 3 probes **absolute**
well-known locations (`/usr/bin`, homebrew, …) and never consults PATH for node
at all — so a bare-`sh` wiring would have swapped a dash-only silent no-op for
a restricted-PATH **dead chain**, the same fail-the-wrong-way class this ticket
exists to close. The `else node …` branch cannot catch it: that branch is
reached only when `run-node.sh` is MISSING, and a bare `node` is equally
unresolvable there. `command -p` is the POSIX "search the standard utilities
PATH" form, so the launcher resolves from the system default whatever PATH was
inherited. `test-run-node.sh` pins both PATH shapes (unset — where `exec`'s
confstr fallback to `/bin:/usr/bin` means even a bare `sh` would have worked,
which is why that case alone did not catch this — and set-but-useless), with a
negative control asserting the superseded bare `sh` still dies rc=127 there.

The same commit dropped `run-node.sh`'s `$(dirname "$0")` fork for the builtin
`${0%/*}`: under that same hostile PATH the fork failed with `dirname: command
not found` on stderr and silently demoted the direct-execution lane. A hook
launcher must not depend on any external utility resolving.

Busybox ash is **not** a control for this class either — it implements
dot-with-operands, exactly as it implements the `${var//pat/repl}` expansion of
the second member. Only real `dash` reproduces both. (It IS a useful control for the
launcher's portability, which is a different question: `test-run-node.sh` runs
the wired shape under dash, busybox ash and `zsh --emulate sh`, and `command -p`
resolves under all three.)

### SessionStart chaining — `--chain --lifecycle`

The dispatcher's SessionStart half. Block 1's three warn-only injectors
(`check-update-available`, `inject-initiative`, `qmd-staleness-notice`)
each ran as its own node launch; `--lifecycle`
(which **requires** `--chain`) collapses them to one entry, one launcher.
SessionStart hooks are warn-only — Claude injects plain stdout as context and
there is no permission gate — so the PreToolUse combining rules above are all
wrong here. Instead: member stdout is **concatenated** (newline-joined, document
order), member stderr is forwarded, and the chain **always exits 0**, so one
broken warn-only hook can never silence its siblings or colour a session's startup.
Whole-chain validation still runs first and still fails closed, so a stale
checkout is loud rather than silently degraded. `timeout` becomes a single 60 s
budget for the whole chain instead of four per-hook bounds — 60 s because every
`--chain` entry must outlive the launcher's own worst case (the 50 s
`RUN_HOOK_CHAIN_BUDGET_MS` plus `members x` the 500 ms per-member floor), or
Claude Code SIGKILLs the launcher while it still believes it has time. Asserted
in `run-hook-with-bash.test.mjs`.

**The tradeoff is real.** As four entries the injectors ran *concurrently*
(p95 456 / 1301 / 938 / 1691 ms ⇒ ≈1.7 s wall); serial in one launcher makes it
their sum, ≈4.9 s. Bought: three fewer node launches at every session start.
Live smoke (OVERLORD8, 2026-08-22) measured 4.2 s wall, rc 0, empty stderr.

### `auto-approve-safe-bash.sh` — pre-Bash auto-approve gateway

<!-- mem:6a7dd385a645 -->
Fires on Bash. Returns a `permissionDecision:"allow"` for read-only /
inspection commands so they run without a prompt — INCLUDING ones wrapped
in loops/pipes with `$var` expansion, which Claude Code's native matcher
refuses to match against the allow-list ("Contains simple_expansion") and
which are therefore DENIED at rc=0 in headless/auto — the prompt cannot
render, so it resolves as a silent no-op rather than a hang (lane-permission
probes, 2026-08-22). The matcher bails BEFORE
reading the allow-list, so widening allow rules cannot fix this; a hook
that reads the literal command and decides itself is the structural fix
(the structural-over-instructional escalation: instructional command-shape rule → structural hook).

**Inverted contract vs the block-* hooks:** specified in the `CONTRACT` block of the `auto-approve-safe-bash.sh` header (fails open; only emits allow, one narrow deny carve-out; deny rules and exit-2 hooks win over its allow).

**Auto-approved iff ALL hold:** the `SAFETY MODEL` block of the `auto-approve-safe-bash.sh` header (no substitution, shell-out tell or file redirect; every sub-command resolves to the read-only safe set, a `git`/`gh` read or the Jira CLI). Writes, interpreters (awk/sed shell-out), and `git`/`gh` write subcommands deliberately fall through —
with ONE exception: a `git push --force-with-lease` on a NON-main branch is
granted, since the blanket `git push --force*` deny used to block
even the safe lease form. Bare `git push --force` / `-f`, and any lease push
that names main as the target or runs from the `main` branch, are NOT granted
(they stay deny-listed / fall through; `check-no-force-push.sh` hard-refuses
force-to-main as the ref-level backstop). `block-destructive-commands.sh` now
carries the matching branch-aware carve-out on the deny side —
before that fix the deny hook refused every `--force-with-lease` shape
unconditionally, and deny/exit-2 wins over this allow, so the grant described
above was unreachable in practice.

**Second exception — one `queue-lock.sh` lock verb:**
`[HANDOVER_DIR=<root>] bash [<repo>/]scripts/handover/queue-lock.sh acquire <doc>`
`| release|heartbeat <doc> [<token>] | status <doc> | status --sweep [<dir>]`
is granted, because `bash` is not a safe binary and a leading `HANDOVER_DIR=`
is not an innocuous assignment, so the shape used to fall through to the
auto-mode classifier — which, having read a just-landed merge in the
narrative, denied `release` as a merge without review. Guards:
- **The WHOLE command only.** Never one segment of a compound: the exception
  is not wired into the per-segment safe check, and ANY unquoted separator in
  the command (`;` `|` `&` newline — including a trailing `&`, `;`, `&&`, `||`
  or `|` that leaves an empty tail) disqualifies it. `HANDOVER_DIR` is the only
  env prefix accepted, so `QUEUE_LOCK_FORCE_RELEASE=1` (a chief action) can
  never ride along.
- **Every value literal:** no expansion, glob or `..`; the doc is an absolute
  `.md`, and — when `HANDOVER_DIR` is given — contained under it. A
  `HANDOVER_DIR` that is `/` or a bare drive root (`/c`, `C:/`; trailing slashes
  and `.` components included) falls through: it would turn
  containment off or span a whole drive.
- **The script resolves into a real checkout of this repo** (the checkout the
  hook lives in or one of its `git worktree list` siblings); a lookalike
  `…/scripts/handover/queue-lock.sh` falls through. The relative form is judged
  against an absolute payload `cwd` only — never the hook's own `$PWD`; no or a
  relative payload `cwd` falls through.
- **The script word is relative or `/`-rooted — never a drive letter, `\` or
  `'`.** On POSIX, `C:\x\…` or `C:/x/…` would be checked as one
  path but run as a cwd-relative file of that literal name, so any such
  spelling falls through, as does a drive-letter payload `cwd`. Windows Git
  Bash therefore always gets a prompt for this shape, like the
  `impacted-suites.sh` exception below.
- **Windows Git Bash drive-letter paths.** The three
  non-executed path positions (the `HANDOVER_DIR` value, the `--sweep` dir, the
  doc) go through ONE helper (`ql_abs_path`) accepting `/x`, `/c/x` and `C:/x`
  (`C:\x` when quoted — an unquoted backslash is eaten by bash before the path
  is seen, so it never qualifies). Every containment comparison first
  normalises BOTH sides to `/<lower-case drive>/…`, so `C:/x`, `c:/x` and
  `/c/x` are equal and a drive spelling cannot dodge containment (a mixed
  spelling of two different directories still falls through). Drive-relative
  `C:x`, slash-form UNC (`//host/share`) and a `/`-prefixed path carrying a
  backslash are not accepted.
  Linux-only tested — the cases simulate the spelling; Git Bash itself was not run.

**Third exception — `/pr-check` step 3.6's `impacted-suites.sh` literals:**
`bash <path> <40hex>..<40hex>` and
`bash <path> --check <40hex>..<40hex> <<'IMPACTED_EOF'` followed by zero or
more `SUITE …` lines and a closing `IMPACTED_EOF` are granted. This required
gate step used to fall through to the classifier, which sometimes denied it as
Out-of-Place Publication and so parked the worker. Guards:
- **The WHOLE command only**, parsed off the raw command. Line 1 has no
  control character, operator, expansion or glob. The heredoc form needs
  `--check` and the quoted delimiter. Every body line starts with `SUITE `.
  The command ends at the first closing `IMPACTED_EOF`, and nothing may follow
  it. The no-heredoc form is a single line.
- **The path** is `scripts/cr/impacted-suites.sh` relative to an absolute
  payload `cwd` (never the hook's own `$PWD`), or a `/`-rooted
  `…/scripts/cr/impacted-suites.sh`, bare or double-quoted. Either way it must
  resolve at a worktree root of the `HIMMEL_REPO` checkout. A backslash, a
  single quote, a drive letter or any CR refuses it. On POSIX, `C:\x\…` or
  `C:/x/…` would be checked as one path but run as a cwd-relative file of that
  literal name. So Windows Git Bash always gets a prompt.
- **The bytes are the anchor's** (the `/pr-check` step 0 precedent). The file is
  regular, not a symlink. It hashes unfiltered to the same blob as both the
  anchor's working-tree copy and `refs/heads/main`'s, and the anchor is on
  `refs/heads/main`. The script sources nothing, so that one file is every
  byte it runs. The check happens at match time only (TOCTOU, as in
  `guard-pr-check-literal.sh`). The docs-audit lane's `origin/main..<head>`
  range is not accepted.

**In practice, spell the `--check` submission with the `/`-rooted anchor path
(`bash "<himmel_dir>/scripts/cr/impacted-suites.sh" --check … <<'IMPACTED_EOF'`),
never the bare relative one.** This grant sits in
`auto-approve-safe-bash.sh` and covers both spellings, but
`guard-pr-check-literal.sh` runs in the same PreToolUse chain and denies the
relative spelling of the heredoc form at its own "one simple command" check —
a heredoc carries a `<` and a newline, so `bash scripts/cr/impacted-suites.sh
--check <sha>..<sha> <<'IMPACTED_EOF' …` is refused there before this grant is
ever reached, parking the worker. The no-heredoc listing command
(`bash <path> <40hex>..<40hex>`) has no heredoc and is not affected either way.

It fails toward a prompt, never toward approval. Spec:
`scripts/hooks/test-auto-approve-safe-bash.sh`.

### `check-cr-marker-on-pr-create.sh` — review-owed marker-pending pre-PR-create guard

Fires on Bash. Blocks `gh pr create` — including one hidden inside `$(…)` or
backticks, matched only at command position (start of string, or right after
a `;`, `&`, `|`, backtick, or `$(` / `(`) — while a review-owed marker file
exists for the branch. This is a plain regex scan over the extracted command
string, not a real shell parse: it correctly skips a plain string literal or
comment (`echo "gh pr create docs"`, `# TODO: gh pr create`), but a quoted
argument that itself contains one of those separator characters immediately
before the literal text — e.g. `grep -E 'x|gh pr create' file` — CAN still be
false-blocked, since the regex has no notion of quoting. The
marker (`<git-common-dir>/cr-pending/<branch>`) is written by
`check-cr-before-push.sh` on push and cleared through
`scripts/cr/clear-review-marker.sh` when `/pr-check` runs clean. For an existing PR,
that sanctioned script accepts only `check-ci.sh` exit 0. CodeRabbit's own signal is
not part of that verdict: a stale, absent, skipped or
rate-limited App review prints a NOTE, and the gate is CI green + zero
unresolved threads. The stale-anchor exit 4 and the "panel carry"
that cleared it from an exact-head critic-panel row (`carry=freshness-panel`
in `<git-common-dir>/clear-cr-marker.log`) are retired with it, as the interim
`CHECK_CI_FRESHNESS_CARRY_HIGH_RISK` knob was before them.
**Repo resolution is cwd-first.** The hook resolves the repo whose
marker it checks in this order: the payload's `.tool_input.cwd`, else `.cwd`,
accepted only when the path exists and is inside a git work tree; else
`$CLAUDE_PROJECT_DIR` under the same two checks; else `warn` + exit 0. Before
2035 it read `$CLAUDE_PROJECT_DIR` unconditionally, which was wrong in two
directions at once — a `gh pr create` in a foreign clone was **un-gated**, and a
himmel branch of the same name **false-blocked** it. Branch resolution is
unchanged: `--head`/`-H` wins (a `gh pr create` invoked from a worktree targets
a branch other than the resolved repo's own current branch), else
the resolved repo's current branch. **Behaviour change for himmel's own
branches:** a PR created from a worktree *without* `--head` now resolves that
worktree's branch, so a real pending marker there now blocks where it
previously sailed through as an accepted missed block. That is a correct
tightening — the marker exists, so the block is true.

If the command carries `--repo <owner>/<name>` naming a different repo than the
resolved repo's `origin`, the hook emits one stderr advisory naming both nwos
and still checks the resolved repo's marker. The source branch and its review
evidence live in that local repo even when the PR targets an upstream repo.
An absent or unparseable `origin` likewise only affects the advisory, never the
marker decision. A marker whose recorded SHA no longer
matches HEAD blocks as "stale marker — re-review needed" rather than silently
passing. Fails OPEN on any parse/lookup failure (missing jq/git, no branch
resolved, unreadable marker) — a missed block is cheaper than bricking
`gh pr create` on this hook's own bug. One deliberate exception:
once a marker is present for the resolved branch, an unreadable HEAD fails
CLOSED — a hook that cannot read HEAD must not let a pending-CR PR through.

### `guard-outside-issue-create.sh` — an outside issue create needs a recorded duplicate search and reproduction witness

Fires on Bash, in the Claude chain (a must-run member) and the Codex chain. Purpose: an issue is
not filed on a github.com repo outside our own owner unless a fresh search record chose `new` and its
query shares a keyword with the literal title, and a fresh reproduction witness exists for the same
repo and ticket. The search and both records come from
`scripts/lib/outside-issue-search.sh`; `--check --need-action new --need-witness --title <title>` answers
the record question (exit 8: no fresh witness), so the guard reads no record itself. The guard reads the command through `guard_unwrap`
and the `st_tokenize` arrays (so `rtk`, `env`, `bash -c` and quote splitting are seen), rebuilds each
command across `$(…)`, backtick and `<(…)` substitutions, and recognises three creates:
`gh issue create|new`, `gh api repos/<o>/<r>/issues` with a POST (gh's own method rule), and an
api create by repository id, which it can never resolve. It walks gh's options before the subcommand
(`gh -R <repo> issue create`, `gh -X POST api …`; an option it does not know there is refused as an
unresolved create) and drops a `?query` or `#fragment` and doubled slashes from the api endpoint. The option walk is
`_cmg_gh_opt` in `scripts/lib/nwo.sh`. The owner of the himmel checkout's `origin` is ours and
passes with no record; every other target needs a literal title, a fresh matching record and a fresh
witness. A witness is the session's claim, not proof that the command ran.

**Fail mode.** A payload that cannot be read, or no `jq`, exits 0 with a warning. A recognised
create the guard cannot resolve (a repo or title that is not literal, another host, `GH_REPO` or
`GH_HOST` in the command, a multi-remote or moved checkout, an unquoted substitution, a helper that
fails) is refused. In the Claude chain a crash or timeout denies every Bash call; in the Codex chain
the adapter lets a crash through. A command the tokenizer cannot read that holds `gh` and `issue` is
refused as an unresolved create.

**Bypass.** `OUTSIDE_ISSUE_SEARCH_OK=1`, set in the launching shell (tier `floor`). It is tested before
`guard_unwrap`, so it also escapes a broken guard.

**Messages.** Each fills in the repo and the absolute helper path.
- M1: `guard-outside-issue-create: no fresh duplicate search for <owner>/<repo> that chose a new issue and matches this title.` Search first with the title's keywords.
- M2: `guard-outside-issue-create: the fresh search for <owner>/<repo> chose <action>: comment on or link the matching report instead of filing.` Record `--action new` when the hits are a different problem.
- M3: `guard-outside-issue-create: cannot check this issue create (<reason>).` Name the repo literally on github.com and give a literal title with real keywords.
- M4: `guard-outside-issue-create: this command mentions gh and issue but cannot be read, so it is treated as an issue create.` Retry with the text in single quotes, or pass the body from a file.
- M5: `guard-outside-issue-create: no fresh reproduction witness for <owner>/<repo>.` Reproduce the failure on the upstream HEAD and record it with `--witness`.

Not covered: a command word built at run time, `gh` inside a script, another HTTP client, a GraphQL
create, a session whose project is not a himmel checkout, and the Antigravity lane. Spec:
`scripts/hooks/test-guard-outside-issue-create.sh`.

### CR gate outside the himmel checkout (adopters + upstream PRs)

A branch in **any** git repo an operator works in from a himmel session gets the
same structural CR evidence as a himmel branch. The whole design is one line:

> **cwd selects the repo; the resolved himmel checkout selects the himmel scripts.**

`$CLAUDE_PROJECT_DIR` is not that mechanism: it is unset in a Bash-tool shell
(Claude Code injects it into hook processes only, not into commands a session
or a runbook fence runs), and the worktree-isolation guard refuses outright
any command that references it.

The ledger (`ledger-append.sh`), the marker write (`check-cr-before-push.sh`),
the clear (`clear-review-marker.sh`) and the pending audit (`cr-pending-audit.sh`)
all already resolve their paths from `git rev-parse --git-common-dir` of the
process cwd, so they land in the reviewed repo with no flag. **No `--repo` flag
was added to any of them** — it would be a second resolution source for a datum
git already answers. Regression fences: the foreign-repo cases in
`scripts/cr/test-ledger-append.sh`, `test-clear-cr-marker.sh` and
`test-cr-pending-audit.sh`.

**The one carve-out: `.env` is himmel's, not the target's.** The principle
governs *artifacts*, never *policy config*. `load_dotenv`'s default root also
follows cwd, so making cwd mobile would have made the gate read the **adopter's**
`.env` — silently dropping a `CR_REQUIRE_CROSS_MODEL=true` the operator set to
harden exactly these reviews, a fail-open introduced by the fix. Every
cwd-mobile `load_dotenv` therefore pins
`--root "$(_load_dotenv_primary_for <himmel-root>)"`. The wrapper is mandatory
and a bare `--root "$SCRIPT_DIR/../.."` (the script's own BASH_SOURCE-derived
root) is a trap: `--root` is a **silent no-op** when `<dir>/.env` is missing,
and the gitignored `.env` exists only in the primary checkout — never in a
linked worktree, where all feature work happens, and where the script itself
can just as easily be running from.

**Arming a repo** (lean-invoke; nothing auto-installs into a repo you did not
ask us to touch):

Run from the himmel **primary checkout** — the gate path below is baked in at
install time and must name the primary checkout, never a worktree:

```sh
bash scripts/cr/install-cr-gate.sh --target <path> [--remove] [--status] [--force]
```

It writes the target's **real** `pre-push` slot (not `pre-push.legacy`, which
only a pre-commit install chains) in the target's *effective* hooks dir
(`core.hooksPath` if set, else `<git-common-dir>/hooks`), carrying the owner
marker `# himmel-cr-gate-v1` and himmel's gate path **baked in at install
time**. The baked path names himmel's **primary checkout**, never a worktree —
a worktree path would brick every adopter's push gate the day `/clean_garden`
prunes it, fail-closed but invisibly, in *their* repo. Idempotent
(`installed` / `already-current`); refuses (exit 2, nothing written) on a
non-work-tree, on a foreign `pre-push` without `--force`, and on the himmel
checkout itself. `--status` reports `installed`/`absent`/`foreign`/`stale`
(0/0/1/1); `stale` means the marker is there but the baked path no longer
resolves — the remedy is re-running the installer, and the hook itself prints
it. The installer never runs `git config` on the target.

**Reviewing:** `/pr-check` takes no argument, ever (operator ruling
2026-08-31) — cwd selects the repo under review, so reviewing another repo means
starting a session whose cwd IS that repo and running a bare `/pr-check` there.
When the cwd is not a himmel checkout, the runbook's 0a-adopter step resolves
the himmel scripts from the `HIMMEL_REPO` anchor — wired into `settings.json`
`env` from a source OUTSIDE the repo under review — never from the reviewed
repo's own files. The baked `# himmel-cr-gate-path:` line the installer above
writes into the target's `pre-push` hook is not a resolution source: a
crafted repo could bake any path it likes into its own hook, so trusting it
back would be arbitrary code execution the moment 0b runs a script from the
resolved root. `pr-check-context.sh` then prints one
`repo=… branch=… base=… head=…` line so the transcript records which repo the
review certifies, and resolves the base from `origin/HEAD` in that repo.
`scripts/cr/test-pr-check-context.sh` T70 exercises a foreign tmp clone whose
remote default is `trunk`, despite local `main` and `master` decoys, and verifies
that the base-skew counts also follow `origin/trunk`.
**CodeRabbit runs only on an armed repo** — the same predicate
the trigger hooks are scoped with (`cr_trigger_repo_armed`:
`git config --local himmel.coderabbit true` on a clone whose origin is that nwo,
or the nwo named in `CR_TRIGGER_REPOS`). The `/pr-check` runbook posts no
CodeRabbit request (it only reads the App's commit status, as a note); the one
thing that posts `@coderabbitai` is the trigger hook, and on an unarmed repo it
prints `CR_TRIGGER_FOREIGN_ADVISORY`
(`foreign repo — not triggering CodeRabbit; …`) and exits 0 — an advisory,
never a failure. No `coderabbit=unarmed` token is emitted anywhere. The critic
panel carries the gate. `scripts/cr/test-pr-check-pair.sh` check (iii) pins the
predicate and its call site.

**Host scope: GitHub only.** `clear-review-marker.sh`'s post-PR gate requires `gh`
and treats an unreadable PR state as fail-closed, so on a Bitbucket/GitLab/
self-hosted origin gates 1–4 pass and the marker can **never** clear — worse
than no gate. The installer warns (never refuses) on a non-`github.com` origin
so an adopter learns at install time, not at their first blocked PR. Widening
this means a separate ticket against gate 5, not weakening it.

**When `core.hooksPath` points outside the repo.** The installer writes to
git's own effective hooks dir (`rev-parse --git-path hooks`, which honours
every config scope and expands `~`) — but only when that dir lives *inside*
the target repo. When it does not, at **any** scope (a global/system
`core.hooksPath`, or a repo-local one naming a shared or home directory), the
gate is installed into the repo's own `.git/hooks` regardless: writing into a
directory other repos share would arm repos the operator never named and
collide with whatever already owns that slot. The installer then reports which
of two situations it is in, because they differ completely:
- the shared `pre-push` **chains** to the repo hook (tokensave's
  `chain-repo-hook` shim was exactly this, before tokensave was dropped)
  → the gate fires; informational note.
- it does **not** chain → the gate is **installed but inert**, and the warning
  names both remedies the machine's owner runs themselves:
  `git -C <target> config --local core.hooksPath .git/hooks`, or adding a
  chain stanza to the shared hook. `install-cr-gate.sh` never edits git config
  or a machine-wide hook on anyone's behalf.

**Fork-to-upstream PRs remain gated.** `check-cr-marker-on-pr-create.sh` only advises when `gh pr create --repo` names a repo other than the resolved origin; the local source branch's marker still decides (pending blocks, none allows).

Known limitations:
- **The compound-`cd` shape** — `cd /foreign && gh pr create` in one Bash call
  may carry the pre-`cd` cwd in the payload, leaving that PR un-gated. The marker
  still exists and `cr-pending-audit.sh` still reports it. Parsing `cd` out of the
  command would be a tokenizer, which is explicitly out of this hook's scope.
  `/pr-check` itself no longer carries this exposure at all — its
  `<repo-path>` argument and the `cd` that argument fed were deleted, so there
  is no compound `cd` for anything to parse out of it: it takes step 0's cwd
  as-is (`git rev-parse --show-toplevel` of the process's actual working
  directory, not a text-parsed command line), which is unambiguous by
  construction. Only a bare manual `gh pr create` remains exposed to this
  limitation.
- **A throwaway clone's evidence dies with the clone** — the ledger and
  `clear-cr-marker.log` live in the reviewed repo. If durable evidence is needed
  for an upstream PR, put the audit line in the handover.

Spec: `scripts/cr/test-install-cr-gate.sh`, `scripts/cr/test-pr-check-pair.sh`.

### CR ledger amends — only a signed adjudication lowers a finding

The ledger is an append-only JSONL file, so anything that can append a line
could once append `{"kind":"amend","set":{"verdict":"disproved"}}` and clear a
Critical or Important finding. Now a **lowering amend** counts only when it is
signed. An amend is lowering when its `set` does any of these:

- names a severity other than crit;
- sets the verdict to `disproved`, `fixed` or `deferred`;
- carries a `deferred_to`;
- moves the finding to another `head`.

**Who signs.** `ledger-append.sh` is the only amend writer, and it signs every
amend it writes. It stamps `src: "ledger-append"`, the writing station's
`station_id` and `amend_mac`, an HMAC-SHA256 under the GO key
(`~/.config/himmel/go-hmac.key`). There are two versions:

- **v1** (domain `himmel-amend-v1`) covers the branch, the target head, the
  finding id, the artifact, the perspective, the sorted `set` and `src`;
- **v2** (domain `himmel-amend-v2`) covers the same fields plus `station_id`.
  A row uses v2 exactly when it carries `station_id`. A malformed station id
  never verifies.

So a mac copied onto another finding, head, branch or station does not verify.

**Who checks.** Each gate reader runs its amend rows through
`scripts/cr/ledger-amend-auth.js` before merging them:

- `clear-review-marker.sh`;
- `review-round.sh` (ledger query, promote, and the defer/cap analysis);
- the chief's `cr-disposition.sh`;
- the merge-gate lib `scripts/lib/review-ledger-evidence.sh`.

The merge gates read the ledger only at `<git-common-dir>/cr-critic-scores.jsonl`: `CR_LEDGER`
may move where rows are written, never what a gate reads.

How the merge gates read CodeRabbit (`scripts/lib/coderabbit-signal.sh`,
`scripts/lib/coderabbit-body-findings.sh`):

- It posts its verdict as a commit status, never as a check run, and only the
  `/commits/<sha>/statuses` list names the creator. The gates match the numeric user id,
  because a login or display name can be changed or imitated.
- A status `success` whose description says it skipped is no review. The gate looks for the
  skip words and does not require a known good text: a reworded good text would otherwise
  block every pull request at once.
- For the current head, the findings in a review body come from the latest review that has a
  body, never from a sum: with a sum, a finding once posted would block that head for ever. An
  empty later review is passed over, because it would read as zero findings. While the current head
  has no review with a body, the outside-diff findings of the latest such review at each earlier
  head count: `check-ci.sh` then wants each of them settled. Nitpicks there do not.
- A body that names a section or carries finding markers but yields no count is an error, not
  zero findings: the text has no fixed format and can change.

**Clearing git's own variables.** `git_clean` and `git_env_scrub` (`scripts/lib/git-clean.sh`)
drop the variables that point git at another repository. In a running git hook `GIT_INDEX_FILE`
can be real: under `commit -a` it names the index being committed. A script that may run as a
hook and reads staged changes must not call `git_env_scrub` for the whole file; it uses
`git_clean` on the single lookup that does not read the index. `GIT_NO_REPLACE_OBJECTS` is left
alone on purpose: callers set it as protection, and clearing it would let replace refs in again.

The helper drops a lowering amend that fails to verify, so the finding stays
open. Amends that do not lower a finding (`agreed`, crit, a reason) pass
unsigned. If the helper is missing, the reader fails closed.

**Cutover.** There are two, both by file position. Below the first amend that
carries an `amend_mac`, every lowering amend must verify; rows above it predate
signing and are honoured unsigned, so in-flight work is not re-blocked. Below
the first amend that *verifies* under v2, a lowering amend without
`station_id` is dropped even when its v1 mac is valid. A lowering amend
stamped with another station's id counts only if its v2 mac verifies, wherever
it sits. `filterRows` applies these whole-ledger rules; `isSignedAmend` stays
per row and accepts a valid v1 or v2 mac. With no GO key on the reading host
(CI, a fresh station), every amend is honoured, as before; an imported row was
then authenticated only by its trusted bundle signature.

| Writing station | Reading station | Imported lowering amend |
|---|---|---|
| same GO key as the reader | has a GO key | counts |
| a different GO key | has a GO key | dropped, the finding stays blocking |
| no key (unsigned) | has a GO key | dropped |
| any | no key | counts |

**Stations.** `scripts/lib/station-id.cjs` names a station: `.station.id` in
`~/.himmel/config.json`, else the short host name. `ledger-append.sh` stamps it
on every row it creates, and on signed lineage. A lineage row with a malformed
id does not verify; one without the field still does. The `judge-go` rows
stay unstamped and local.

**Floor stamps.** A new floor stamp is v3: the signature also covers
`station_id`. A foreign station's stamp verifies only against
`trusted/<station>.pub` in the floor key directory
(`~/.himmel/cr-floor-key`), which the operator copies there from that
station's `signing.pub`. A v2 stamp verifies only against the local key.
`floor-provenance.sh --stamp-line` prints which station and key verified.

**Station bundles.** `claude-floor.mjs bundle-export <head> <branch> <ledger>
<out>` writes the in-scope ledger rows and the floor artifact, signed by this
station. `bundle-verify <file>` checks one; `bundle-import <file>` checks it and
then runs `ledger-append.sh station-import`, which stores the bundle under
`cr-station/` in the git dir and appends the missing rows byte for byte.
Judge GO, evidence and author (`lineage`) rows stay on their station, and a
bundle that holds one is refused: an author row is signed with its own
station's GO key and would hold the branch elsewhere. Record the author on each
station that reviews the branch: whoever launched the builder runs
`set-impl-family.sh --model <model> --source t3:<threadId> --actor launcher
--worktree <path>` there.

| Exit | Meaning |
|---|---|
| 0 | imported, or an interrupted import completed |
| 2 | refused, nothing changed by this run |
| 5 | publication failed; rerun `bundle-import` with the same bundle |
| 6 | the ledger append was interrupted; rerun `bundle-import` with the same bundle |
| 7 | recovery needs a person: the journal does not parse, or other bytes followed the interrupted append |

A pending journal (`cr-station/.pending.json`) blocks other imports until the
same bundle finishes it.

A killed `bundle-import` leaves `cr-station.import.lock` in the git dir, and
nothing removes it on its own. Check that no import is running, `rmdir` it,
then rerun `bundle-import` with the same bundle.

**Item 4 coverage.** `ready-check.sh` refuses while an import holds the lock or
is pending, and requires every foreign row in this head's scope to be covered
by a stored bundle that verifies (`bundle-rows-check`). A PASS names the
stations it rests on.

- **Ceiling.** The signer shares the operator's uid. Any process running as
  that uid can read the key, or call `ledger-append.sh amend` itself. The
  check therefore stops a hand-appended or tool-forged line, not a same-uid
  writer that goes through the sanctioned path. The upgrade is a separate-uid
  signer that only a judge or the chief can drive.

Spec: `scripts/cr/test-ledger-amend-auth.sh`, plus the authenticated-adjudication rows in
`test-clear-cr-marker.sh`, `test-pr-check-rounds.sh` and
`chief-kit/test-cr-disposition.sh`.

### Cross-family review and signed lineage

By default (`CR_IMPL_FAMILY_SINCE` unset) both the review gate
(`clear-review-marker.sh`) and the merge gate (`review-merge-gate.sh`) read the
recorded writer: the verified signed lineage rows and the older
`cr-impl-family/<branch>` record. They do so on a branch with a signed writer
row, where that record only adds a writer; on a branch with the record alone the
review gate keeps its earlier check and the merge gate asks nothing. Where Claude wrote anything, alone or beside
another family, there must be one answered review at the reviewed head from a
family that is not Claude (on a mixed branch the judge's reading is the Claude
one; the gates do not look for its paper). Where Claude did not write, every
writer family needs a reader of another family (`writerReview` in
`scripts/lib/model-family.cjs`). The reviewer's family is its
`responding_model`, else its slug; CodeRabbit names no model and does not count,
nor do `codex-floor`, `gemini-floor` and `codex-adv` rows; a `claude-floor` row
counts only with its verified artifact at that head; a review withdrawn by
`record-failed` does not count. Three things excuse an unread writer family: a declared single
family; a Claude-only install (`CR_REQUIRE_CROSS_MODEL` off, only Claude wrote,
no other family answered or failed at the head); and the accepted Claude floor
(`CR_FLOOR_FALLBACK=claude-only`, a verified floor artifact, and every
non-Claude lane at the head out of quota or rate limited, or an empty panel),
which the gates log as
`via=claude-floor same_model=1 context_free=1 exhausted=<lanes>`.
With the date unset, `claude-floor-review.sh` also runs with
`CR_REQUIRE_CROSS_MODEL` off when a writer record still lacks its reading. At the merge the accepted floor stands in
for a `hard` row that is out of quota or rate limited: with the date unset only
on a branch with a writer record, in family mode only for an all-Claude writer
set. A branch with no record behaves as before, except that a CodeRabbit `ok`
row no longer keeps the floor back. A row that does not verify, or names no
known family, holds both gates,
and the gate names it.

`CR_IMPL_FAMILY_SINCE` is an operator policy date in `YYYY-MM-DD` format,
interpreted at midnight UTC. The gate uses legacy mode while the key is unset.
With a valid date, it uses family mode on a branch with any lineage row or
whose merge-base with the remote default branch has a committer date on or
after the cutoff. An older unstamped branch stays in legacy mode. An invalid
date or a missing merge-base for an unstamped branch is `uncomputable` and
holds the marker. Merging the default branch forward can move the merge-base.
The gate exits 14 for uncomputable policy, missing or unverified lineage,
unknown author models, an unavailable family module, or missing qualifying
review evidence.

The ledger writer signs lineage with the GO key and binds the `actor`
(`launcher`, `sweep` or `chief`), branch, source, model and a generated row ID
in the MAC. The reducer uses the first occurrence of each authenticated row,
so a duplicate does not change lineage history. The
chief can stamp a model with `--model`, mark a human or bot branch with
`--author none`, or retire earlier rows for one source and model with
`--void`. These forms take `--worktree`. Unmapped author models and unverified rows
hold the gate. A branch without active verified lineage reports
`no-impl-family`. A signed void retires earlier rows for that source and model.
The signed writer exits 10 after stamping an unmappable model, 11 for a
detached or default branch, 12 for a missing path or non-repository, 13 for
failed read-back verification, and 14 when the signing key is unreadable.

The `accepted` predicate in `scripts/lib/model-family.cjs` requires an OK
slot member at the reviewed head whose `responding_model` maps to a known
family outside the branch’s author set. Hard dispatched critics precede
standby critics. The Claude floor still requires verified provenance and
exhaustion evidence, and family mode permits it only for an all-Anthropic
author set.

`familyOf` maps model names to families by the token table in [`scripts/lib/model-family.cjs`](../../scripts/lib/model-family.cjs) (Anthropic, OpenAI, Google, xAI, DeepSeek, Alibaba, Zhipu, Moonshot, Meta, Mistral).
To add a model, update the owner’s alias or token table when the existing
tokens cannot identify it, and add a mapping case to `test-model-family.sh`.

### Peer fetch

`scripts/station-ops/policy-parity.sh` reports drift between two paired
stations by item and station, never by value. `compare` covers `.policy`,
`.himmel/project.conf`, the T3 binding, the T3 link and the T3 provider ids.
`t3-compare` covers T3 preferences and MCP servers. Exit 0 means they match,
1 drift, 2 a refused input, 3 stale evidence (older than 24 hours).

**Config.** `.station.t3_environment_id` binds a station to its own T3
environment id (`~/.t3/userdata/environment-id`). `.station.peer`, with `id`
and `t3_environment_id`, names the other station; it is set on the pairing
station only.

`periodic-state.sh` runs the comparison on every pass, against one saved `emit`
and one copy of the last published generation, and reports `parity=` and
`t3parity=`. Scripts cannot call T3's MCP tools, so the chief on the paired
station refreshes the generation at each chief start, and whenever a PERIODIC
line shows `t3parity=fail-stale` or `fail-missing`:

1. Run `policy-parity.sh t3-links` and check that the peer's environment id is
   listed `reachable` and not expired. Otherwise stop and write nothing.
2. For each of the two environments, note the time (`date -u +%FT%TZ`), then
   call `t3_environment_read` and `t3_mcp_servers_read` with that
   `environmentId`. Pipe the pair, in memory, to
   `policy-parity.sh t3-reduce --station <slug>` on stdin as
   `{"environment":{"requested":…,"captured_at":…,"result":…},"mcp_servers":{…}}`,
   and keep the two envelopes in a scratch directory. No raw result is written.
3. Run `delegate_task` on the peer environment (its Himmel project, a
   non-maintainer provider instance, `isolation: "shared"`). The task runs
   `bash scripts/station-ops/policy-parity.sh emit` and returns that output and
   the checkout's `git rev-parse HEAD`.
4. Run `policy-parity.sh t3-publish <peer-policy> <local-envelope>
   <peer-envelope>`, then delete the three files. A failed step writes nothing;
   the prior generation turns stale after 24 hours.

To fix writable drift, run
`policy-parity.sh t3-compare --apply-plan --reference <station>`. Each `apply`
line is one `t3_environment_preferences_update` call that needs the operator's
approval. Then repeat the fetch and `t3-compare` until it exits 0. `MANUAL`
items and MCP servers are changed in T3 settings.

### Core gate bypasses — the signature is waived, never the spec

`jira release core-check` decides, per key, whether a change is core. A core
key needs a spec the operator signed, unless the key has a bypass. A bypass
waives the operator's signature. It never waives the spec, the plan or one
critic round (decisions 804 to 806).

- **Exempt kinds.** Two bypass kinds still print `BYPASS <K> <kind> <reason>`
  without asking for a spec:
  - `design`: a key that is core by its label only, on a docs-only worker. This is
    the worker that writes the spec.
  - `emergency`: a `red-main` or `regression` label. A red main cannot wait for
    a critic round. A priority alone exempts nothing; an operator waive-spec
    record waives the spec.
- **Gated kinds.** `operator` (a `core-bypass` record), `bug` (any other Bug)
  and `grandfathered` (a `core-snapshot` record) are gated (decision 857). They
  are listed in `SPEC_GATED_KINDS` in `scripts/jira/src/release/core.ts`.
  core-check prints `BYPASS` for one of them only when `specCheck` over the
  `spec` and `spec-review` records answers that the key has a reviewed spec.
  Otherwise it prints:

  ```text
  BYPASS-NEEDS-SPEC <K> <kind> <missing> (bypass: <reason>)
  ```

  `<missing>` names what is absent, for example `no spec-review record for <K>`
  or `<path> is missing (<O-id>)`. When core-check has the mirror but no spec
  reader, it prints `no spec reader` and never `BYPASS`, so the gate fails
  closed.
- **What refuses it.** `gen-briefs.py` writes no brief, `brief-lint.sh` (so
  `headed-arm-worker.sh`) refuses the launch, and `next-dispatchable.sh` lists
  the key as a `DESIGN` row. One exception: `brief-lint.sh` passes a relaunch
  of a doc that has run (or of a `-RESUME.md` successor whose one predecessor
  has run) when an open PR on its own GitHub origin names the key, and logs a
  `relaunch-exempt` row; a read that fails refuses. Prepublish `check`,
  `worker-pr-open.sh` (on create) and Check 23 of `ready-check.sh` refuse too:
  the first two through `scripts/lib/core-spec-gate.sh`, Check 23 through
  `scripts/lib/core-spec-lines.sh`. A direct `gh pr create` is not gated
  there; Check 23 still refuses the merge. Prepublish and PR open read
  the core list of the default branch, never the branch's own; Check 23 reads the
  list of the checkout it runs from. The docs-only exception above does not apply
  here, because these callers pass no docs-only flag.
- **Recording a reviewed spec.** The chief runs
  `jira release operator spec-review <release> --keys <K> --spec <spec> --plan <plan> --verdict <critic file>`.
  A CLEAN round is recorded in the critic file and the row only, never in the
  spec's `## Critic rounds`, because any edit to the spec changes the bytes the
  CLEAN verdict is bound to. When the spec critic is CLEAN and the plan critic
  has findings, fold the plan first, then run the spec critic on the final
  spec bytes.

Spec: `scripts/jira/src/release/core.test.ts`; the callers' rows are in
`test-gen-briefs.sh`, `test-brief-lint.sh`, `test-next-dispatchable.sh` and
`test-headed-arm-worker-c.sh`, which feed them
`scripts/jira/src/release/fixtures/bypass-needs-spec.line`.

### `block-jira-compound-write.sh` — jira write-shape bounce

Fires on Bash. Jira CLI writes are sanctioned, but approval is
decided on command SHAPE: wrap a sanctioned `create` in `$(…)`, a heredoc, or
chain it with a segment the gateway above cannot vet, and the gateway stays
silent — the write then falls through to the auto-mode classifier, which judges
it cold and denies it as "[External System Writes] unrequested publishing".
Incident (2026-07-16): two sanctioned creates denied inside a compound chain;
the identical creates as literal single commands auto-approved seconds later.
Root cause = shape, not permission — so by the structural-over-instructional rule the fix is
structural, not prose.

This hook turns that opaque denial into a deterministic bounce naming the ONE
sanctioned retry shape: reissue the SAME verb with the SAME arguments as one
literal command, moving any inline BODY to a file written with the Write tool
(verbs that carry no body — `transition`, `assign`, `watch`, … — just get
reissued literally). Naming exactly one shape is deliberate — the same incident
had paced retries across shapes read as "[Auto Mode Bypass]" tool-shopping.

The example names the verb the agent ACTUALLY used, never a substitute: printing
a `create` example for a blocked `assign` invites the retry to file a ticket
instead of assigning. Arguments stay "same as before" apart from what the shape
requires (`--desc-file` for `create`, `--comment-file` for `comment`, a
positional status for `transition`, no `<TICKET>` for `project-create`) — even
spelling out `--type Task` would tell a `--type Bug` retry to file the wrong type.

The named CLI path is the one INVOKED when that is absolute (another checkout may
front a different Jira, so its write must not be redirected here); only a
RELATIVE path resolves to this primary checkout via git-common-dir, because
`dist/` is untracked and the relative form dies `MODULE_NOT_FOUND` from a linked
worktree — a bounce whose "do exactly this" command cannot run would provoke the
very retry-across-shapes it exists to stop.

**Blocks iff BOTH hold:** the command invokes the Jira CLI with a WRITE verb
(`create|comment|transition|edit|link|assign|move|watch|unwatch|attach|
project-create|sprint|worklog add` — the first non-flag token after the CLI,
which must be the script `node` actually runs, in a simple command's command
position, matched against a quote-masked copy so a verb inside quoted DATA never
counts; the list is static rather than introspected because this hook fires on
EVERY Bash call — a missing verb only forfeits the guidance, it can never wrongly
block), AND
`auto-approve-safe-bash.sh` — consulted as a subprocess, so there is ONE safety
model and no forked copy to drift — declines to approve it. Whatever the gateway
approves runs untouched: literal single writes (bare or `cd`-prefixed), and
chains whose every segment the gateway vets, are never bounced. Read verbs are
never bounced. Fails OPEN (missing jq, unparseable input, a gateway that errors)
— a guard that only improves a denial message must never itself brick a write.

**Only PROVABLY UNCONDITIONAL writes are in scope** — the rule the whole design
turns on. The retry guidance is unconditional, so it must never be handed to a
write that might not run: anything after `&&`/`||`, inside an `if`/loop/`case`
body, or in a function definition is left alone, as are shapes the flat scanner
cannot justify a verdict on (multiple heredocs on a line, unparseable delimiters,
whitespace CLI paths, quoted verbs). Every such gap forfeits GUIDANCE only — the
write keeps its classifier denial from before this hook. What it must never do is
bounce a command that writes nothing, because the "do exactly this" message would
then order a mutation the command never made. Data that merely LOOKS like a write
is masked accordingly: quoted spans, comments, quoted-delimiter heredoc bodies,
array elements, arithmetic, and `${…}` expansions — while a top-level `$(…)`/backtick
substitution, which really does run, stays visible. The exception is a substitution
nested inside a `${…}` expansion (`${x:-$(cmd)}`): the flat scanner masks the whole
expansion, so that `$(…)` is masked too — a documented MISS (guidance forfeited on
that shape), never a wrong block.
Bypass: `JIRA_COMPOUND_WRITE_OK=1 claude` (launching shell).

### `block-tail-pipe-on-gates.sh` — exit-code-swallowing pipeline deny

Fires on Bash. Denies a pipeline whose FIRST stage INVOKES an exit-code-critical
himmel gate (`clear-review-marker.sh`, `run-shell-tests.sh`, `check-ci.sh`,
`merge-on-green.sh`, `pr-merge.sh`, `scripts/*/test-*.sh`) and whose LAST stage
is `tail`/`head` — where `$?` is tail's status, not the gate's. A gate
orchestrator recorded `CLEAR_RC=0` when `clear-review-marker.sh` had exited 16, so
it believed the CR gate had cleared when it had not. Invocation is decided at
COMMAND POSITION (leading `VAR=` assignments and a bounded launcher set are
stepped over), so `grep -n x scripts/check-ci.sh | tail` — a READ of the gate
script — passes. Intermediate stages are irrelevant; line continuations are
folded first; the correct shape it prescribes is
`<cmd> > <file> 2>&1; echo "RC=$?"; tail -80 <file>` (it also names
`${PIPESTATUS[0]}`). Fails OPEN on anything unevaluable. Bypass: a **same-line**
`# tail-pipe-ok: <reason>` marker — not an env
prefix, which `block-chokepoint-env-prefix.sh` would itself deny.
It also covers the trailing-segment shape: a gate followed by a later
`;`/`&&`/`||`, newline or `&` segment anywhere in the command
(`check-ci.sh 12; echo done`) is denied too — a gate must be the final segment so
the task exit status is the gate's. Allowed: gate last, gate then only a
redirect, the next segment being an `echo`/`printf`/`exit` that reads `$?` or
`${PIPESTATUS[`, later gates joined by `&&`, `gate || exit 1`, and a gate used as
an `if`/`while` condition. A gate inside a `bash -c`/`eval` payload is not
covered yet.

### `block-new-comment-edit.sh` — edit-time new-comment check

Fires on `Edit|Write|MultiEdit` (it sits in the `Edit|Write|MultiEdit|NotebookEdit` chain
before `check-write-hold.sh`, so a refused edit leaves no hold row) and refuses an edit
whose result adds a code comment outside the keep list. It builds the post-edit content
with `simulate-memory-edit.js --out`, then runs the edited file's own repo copy of
`scripts/lint/check-new-comments.sh --proposed <path> <content-file>` and denies on exit 1,
so the pre-commit gate and the hook read one classifier, one keep list and one limit.
The deny carries the gate's finding line, the added lines, the commit-message route and
a note that a move is a delete first, or one MultiEdit. Policy and the move rule:
[`code-comments.md`](code-comments.md#the-edit-time-check).

- Scope: a path that `check-new-comments.sh --code-re` selects, judged by its physical
  path (`canon_path_partial`); a `file_path` that is itself a symlink passes, and so does
  a file whose repository is not the session's own (`CLAUDE_PROJECT_DIR`'s git common
  directory), because the hook runs that repository's gate script.
- Fails open and is never must-run: no `jq` or `node`, an unmatched `old_string`, a gate
  copy without `--code-re`, or `--proposed` exiting 2 passes the call (the last prints one
  stderr line); the pre-commit gate still judges the commit.
- Bypass: `NEW_COMMENT_EDIT_OK=1 claude`, set in the launching shell.
- Lanes: native Claude only. Codex (`apply_patch`) and Antigravity (`edit_file`) are
  `gap-ticketed` in [`lane-parity.md`](lane-parity.md); the ceiling is recorded in the
  ceilings ledger.
- Cost: a non-code path exits after one `--code-re` call (about 15 to 30 ms); a code path
  also runs the simulator and `--proposed` (about 70 to 120 ms on a loaded station).
- Proof: each deny is a `members[]` entry with `outcome` `deny` in
  `.claude/logs/hook-runs.jsonl`.

### `block-edit-on-main.sh` — pre-edit guard

Fires on Edit/Write/MultiEdit/NotebookEdit. Refuses any edit targeting the
**primary checkout** of a repo — forcing all feature work into a worktree.
Two block cases: (1) the repo is on `main`/`master` (the original case), and
(2) **the worktree-isolation gap** — the repo is on a feature branch but the edit lands in the
primary checkout rather than a linked worktree. The structural signal for
"primary checkout vs worktree" is the `.git` entry: a normal checkout has a
`.git` **directory**, a linked worktree (and a submodule) has a `.git`
**file**. So an edit inside a `.claude/worktrees/…` linked worktree on a
feature branch is always allowed — that is where feature work belongs — while
the *same* feature branch checked out in the primary tree is blocked. This
closes the gap where an autonomous session did feature work on a PR branch in
the primary checkout instead of isolating it in a worktree. Paths are
canonicalised via `realpath -m` first, so `..` traversal and symlink tricks
cannot bypass. `handovers/**` is exempt. Bypass: `EDIT_ON_MAIN_OK=1` (covers
both block cases). Per-repo opt-out: place a local `.single-writer` file at the
repo root (gitignored via global excludes — never committed, so clones stay
protected by default); the hook then allows edits in that repo (both cases) and
skips the block entirely. Anchored to the edited file's repo (`repo_real`), so
a marker in a parent repo cannot leak the opt-out onto a nested repo.

Dependencies: `jq` plus GNU `realpath -m` or `python3` (see `scripts/hooks/block-edit-on-main.sh:79-93`). macOS: `brew install coreutils && export PATH="$(brew --prefix coreutils)/libexec/gnubin:$PATH"` (brew installs it as `grealpath`; gnubin exposes plain `realpath`).

### `block-write-into-main-checkout.sh` — Bash-mediated primary-checkout write fence

No hook list starts this program any more; it stays in the repository. What
follows describes what it does when it is started as a PreToolUse hook on `Bash`.

The PREVENTION half of the primary-checkout write pair —
`detect-dirty-primary.sh` (documented in the PostToolUse section below) is
the DETECTION half. `block-edit-on-main.sh` above only fires on
`Edit|Write|MultiEdit|NotebookEdit`, so a Bash-mediated write (`cat >`,
`sed -i`, a python heredoc) reaches the primary checkout unfenced; this hook
closes that gap by denying a Bash command whose TARGET path resolves into a
protected checkout (a repo's primary checkout, per the same git-dir ==
git-common-dir discriminator `block-edit-on-main.sh` and
`block-edit-live-settings.sh` use) rather than the worktree the session is
scoped to.

**Git subcommands aimed at a protected checkout.** A git
command rewrites a checkout's tree, index, HEAD, refs or config without naming
a file (`git -C <primary> checkout <worker-branch> -- f`, `restore --source=`,
`merge`, `pull . <worker>`, `read-tree -u -m`), so arm (g) classifies the
SUBCOMMAND on an allowlist. A read-only subcommand is never examined. Every
other subcommand, including unknown aliases, has its target's REPO ROOT put
through `main_checkout_verdict`. The target covers:

- cumulative `-C`
- `--git-dir` / `--work-tree`
- `GIT_DIR` / `GIT_WORK_TREE` / `GIT_INDEX_FILE` set as a prefix, through
  `env`, or by an earlier `export`
- the cwd set by an earlier `cd` / `pushd` / `env -C`

- a git behind a wrapper (`timeout`, `nice`, `stdbuf`, `ionice`, `sudo`,
  `chrt`, `taskset`, or `xargs`). The cwd fails closed when the
  wrapper carries a `GIT_*` word, or when an `xargs -I` string lands in a
  global option, the subcommand, or `--output` and its operand (attached or
  the next word). A bare `xargs git` reads its
  subcommand from stdin, so it fails closed too. When stdin words land among
  the subcommand's arguments (no `-I` string, or the string sits there), an
  injected option such as `--output=<primary>/x` could turn a read into a
  write anywhere, so the clause is denied. The exceptions are subcommands
  with no file-writing option: `add`/`stage`/`rm`/`checkout`/`restore`
  (their resolved repo is still checked) and the reads `merge-base`,
  `ls-tree`, `ls-files`, `rev-parse`, `cat-file`, `status`. Words past a bare
  `--` or `--end-of-options` are never read as options, so they are exempt,
  unless the word before is an option that may take it as its operand. The
  cost: a read such as `… | xargs -I{} git log -1 {}` is denied from any cwd;
  write `git log -1 --end-of-options {}` (revisions) or `-- {}` (paths)
  instead.

The fence also checks the file that `--output <file>` names on a read
subcommand (`diff`, `log`, `show`) as a write operand. So `git -C <primary>
diff --output=.claude/settings.json` is denied. It also treats
`archive -o <file>`, `format-patch -o <dir>` / `--output-directory[=]<dir>`
(also `-o` at the end of a bundled cluster such as `-ko <dir>`) and the file
operand of `bundle create` the same way. Their repo check alone passed from a
worker cwd, so `git archive -o <primary>/x.tar HEAD` is now denied, while
`-o /tmp/x.tar` and worker-local paths are allowed. `restore --staged` writes only
the primary's index, but it is still denied like `add`: the chief's next
commit would carry what the worker staged.

A `cd` may not have run (`false && cd <worker>; git merge x`), so a write is also
checked from every cwd an earlier `cd` left. The cost is that
`cd <worker> && git merge x` typed from the primary is denied as well.

Checking the repo root closes the `-C <primary>/handovers` and
`-C <primary>/<ignored-dir>` exemption holes. An unresolvable cwd or target on
a write fails closed.

The chief's wrap flow is carved out by shape:

- `pull` is allowed only with `--ff-only`, flags from a closed list, and
  operands limited to none, `<remote-name>`, or `<remote-name> main|master`.
  `pull --ff-only . <worker>` is denied.
- `fetch` is allowed unless it uses `-u`, `--upload-pack` or `--refmap`, names
  a `.`/path/URL repository, or passes a `<src>:<dst>` refspec.
- A config override (`-c`, `--config-env`, any `GIT_CONFIG*` variable) voids
  both carve-outs, since it can repoint the remote or refspec.

The configured upstream is protected too: `config`, `remote` and
`branch -u|-f` writes on the primary are denied, and so are `branch` and `tag`
creation or deletion and `reflog expire|delete`. The bypass is the same as for
every arm: `EDIT_ON_MAIN_OK=1` in the launching shell, or `.single-writer`.

`push` is judged by its destination. A local path, `.`, a `file://` URL or a
`--repo=` path that resolves into the primary is denied, and so is any
`--receive-pack` / `--exec` (it can run `receive.denyCurrentBranch=updateInstead`
on the receiving side and rewrite the primary's tree). A remote name or a
network URL passes, unless the same command repoints a remote. In that case
`push`, `fetch`, `pull`, `ls-remote` and `remote` are denied. A repoint is:
- a `-c` / `--config-env` key matching `remote.*.url|pushurl|receivepack|uploadpack|vcs`, `url.*.insteadOf|pushInsteadOf`, `core.sshCommand` or `protocol.*` (case-insensitive, judged by key name, never by value);
- a `GIT_CONFIG_COUNT` / `GIT_CONFIG_PARAMETERS` / `GIT_CONFIG_KEY_*` env assignment;
- or a `git remote add|set-url` clause anywhere in the command line.

A repoint made by an earlier, separate command (`git config remote.x.url …`)
is still not seen — cross-command state tracking is out of scope for a
command-text scanner, and the common-dir-owner check (below) only
reasons about the SAME clause.

Before the verb match, quotes are dropped, backslash escapes are undone
(`\git`, `gi\t`, `\-C`), backslash-newline continuations are joined, ANSI-C
`$'…'` is decoded (`$'\x67it'`, `$'\147it'`, `$'git'`) and locale
`$"…"` is read as `"…"`. An escaped or quoted spelling therefore matches the
word the shell runs. Direct-exec mode fails closed on input it cannot read:
empty or non-JSON stdin, a non-object, a missing `tool_name`, or a
Bash/PowerShell payload whose command is missing or not a string.

**Common-dir owner.** The TARGETS above resolve to the repo a
git command is AIMED at — for a write run from a LINKED worktree's own cwd
(no `-C`/`--git-dir` pointed elsewhere), that is the worktree's OWN root, a
legitimate feature checkout, so the ordinary verdict allows. But `config` /
`remote` writes, `branch -u|--set-upstream-to|--unset-upstream|-M|-C|-f|--force`,
`checkout -B`/`switch -C` onto `main|master`, and `update-ref` /
`symbolic-ref` on `refs/heads/main|master` land in the worktree's SHARED
`$GIT_COMMON_DIR`, which the PRIMARY checkout also reads — so a worker could
repoint `branch.main.remote/merge` or `remote.origin.url` (poisoning the
chief's own `pull --ff-only`) or move `refs/heads/main` itself, all without
ever writing `-C <primary>`. For exactly those subcommands/flags, the
target's OWNING primary checkout (`primary_checkout_root` — a no-op for an
ordinary, non-worktree repo) now gets the SAME `main_checkout_verdict`
(`_bwimc_git_check_common_owner`). Accepted cost: an ordinary `git config
<k> <v>` or `git remote add <name> <url>` from a worker's own cwd now denies too
— it writes the shared config regardless of the key/remote name, and the
`-C <primary>` form of the same write already denied unconditionally.
Ordinary worktree git (checkout, commit, merge, `branch` create/delete/plain
rename without `-M`/`-C`/`-u`/`-f`/`--unset-upstream`, `update-ref`/
`symbolic-ref` on any OTHER ref) is unaffected.

Two shapes narrow the `config`/`remote` check rather than widen it (adversarial
review, round 1): `config --global`/`--system`/`--worktree` write a DIFFERENT
file entirely (not the shared repo config), and are exempt outright; `config
-f`/`--file <path>` redirects to an ARBITRARY path, resolved and run through
the same file-target check `--git-dir`/`--work-tree` already use, so `--file
<primary>/.git/config` still denies while a path outside any repo does not.
`remote update`/`prune`/`show` are fetch-shaped (refresh, not repoint) and are
exempt; `get-url` never reaches this arm at all (already read-shaped).

Also fixed the same round: `update-ref`/`symbolic-ref -m <reason>
refs/heads/main` used to read the `-m` VALUE as the positional ref-name and
stop there, missing the real ref name entirely — the loop now consumes the
value like every other value-taking flag in this file does. `--stdin` reads
its ref updates from stdin, invisible to a command-text scanner, and is
denied outright rather than silently passed. `branch -M`/`-C` (branch's own
FORCE rename/copy — bare `-m`/`-c` cannot overwrite an existing branch, so
they stay ordinary) and `checkout -B`/`switch -C` (force-create-or-reset a
branch to a start-point, the same "move an existing ref" class spelled
through a different verb) now trigger the check too.

A second adversarial round found five more issues in that round-1 shape,
against a differential run of this branch's hook vs main's on identical
payloads:
- (bypass) a GLUED `-f<path>` (`config -f<primary>/.git/config …`, no space)
  is a real git invocation and was not recognised as the file flag at all —
  the same value the separate-token `-f`/`--file` form already captures is
  now captured from the glued form too.
- (fail-open) an unresolvable `--file` target (a `"$VAR"` the scanner cannot
  read) used to be silently allowed; it now denies as an unresolved git
  target, like every other arm.
- (bypass) `GIT_CONFIG_GLOBAL`/`GIT_CONFIG_SYSTEM` set as an env prefix or
  export repoint what file `--global`/`--system` actually write, voiding the
  scope exemption above — a raw substring scan of the clause for either name
  now withholds the exemption when present (coarse, but only ever adds a
  check, never removes one).
- (false deny) `-u`/`--set-upstream-to`/`--unset-upstream`/`-f`/`-M`/`-C`
  implicitly target the CURRENT branch when no branch-name operand is given
  — in a linked worktree that is always the worker's own feature branch (git
  refuses to check main out in two worktrees at once), never main, so `branch
  -u origin/x` with no third operand is ordinary and matches the
  already-allowed `push -u`. The branch arm now requires an EXPLICIT
  `main`/`master` operand, mirroring update-ref/symbolic-ref's own scoping,
  before any of these flags trigger the check.
- (cheap) `switch`'s long form of `-C` is `--force-create`, not modelled
  before; `--forc` (an unambiguous abbreviation of `--force` that real git
  accepts) is now matched via the same `_bwimc_is_long_abbrev` helper the
  option-value arms already use; and a BUNDLED short cluster (`checkout -fB
  main`) is now recognised by scanning for the flag letter anywhere after a
  leading dash, the same way `_bwimc_opt_scan`'s own `-t` handling works.

Still unmodelled from a linked worktree's own cwd: `tag` and `reflog
expire|delete` writes, and any other branch create/delete/rename — same
residual class, narrower now.

**KNOWN FAIL-OPEN SHAPES — CLOSED.** This section previously
listed TWO open shapes; the primary-write fence's sixth and final review round found four
more, so the real residual was **six** instances of one class — a gap between
this doc and the ticket record that is itself worth noting, since the two
shapes listed here were the ones a reader would have believed complete. All
six are closed by this PR. The record stays rather than being deleted: a
fence believed to cover a shape it does not is worse than no fence, and a
record of what was actually checked is the mitigation.

| # | Shape | Proving row |
|---|---|---|
| 1 | Quoted/commented heredoc opener — `echo '<<EOF'`, `echo "<<EOF"`, `# <<EOF` — used to start heredoc body-blanking and ERASE a following real write | adjudicate5 rows 1a, 1b, 1c |
| 2 | `mv <primary>/tracked.txt $DEST` — a dynamic destination used to suppress the SOURCE check | adjudicate5 row 2a |
| 3 | `tee /dev/null >/primary/f` — an attached redirect operator consumed as a second tee file operand | adjudicate6 rows 1a, 1c |
| 4 | `echo x >\| <primary>/f` — the `>\|` clobber operator split at the pipe by the clause splitter | adjudicate7 rows 1a, 1b |
| 5 | `rm`/`mv`-source of a symlink INSIDE the primary pointing out | adjudicate7 rows 2a, 2b; adjudicate8 rows 5a/5b/5c MIRROR |
| 6 | `tee /dev/null > /dev/null` from the primary — a false POSITIVE | adjudicate7 rows 3a, 3b |

Also closed here: the `guardrails/lib.sh` symlink resolver's
hop cap returned the still-unresolved path WITH SUCCESS on exhaustion, and
each hop's own containing directory was never canonicalised — proven by
adjudicate8 rows 1a and 2a plus the `test-lib.sh` rows. Each row reproduces
against a real linked worktree with passing negative controls:

    PROBE_WT=<worktree> bash "$HOME/.adjudicateN.sh" <scratch-dir-under-$HOME>

Instance 2 was filed as a DESIGN ticket, not a bug: the third occurrence of
one pattern (an operand check nested inside a sibling's resolution guard,
already fixed twice in the positional and `-t` destination branches), and the
fix states the invariant none of those earlier fixes did — below.

**The design invariants that close the class** (what stops a seventh
instance, not the six patches themselves):
- An operand/opener/splitter loop that meets a token it cannot classify FAILS
  CLOSED or hands it to the redirect arm — it never silently consumes it.
- Every operand the extractor can resolve STATICALLY is checked
  INDEPENDENTLY of whether any sibling operand resolved.
- Path resolution is chosen by the OPERATION, not by the path: a verb acting
  on the directory ENTRY (`rm`, an `mv` source) does not dereference the
  final symlink; a verb writing THROUGH it does.
- ENTRY semantics apply ONLY to a BARE final-component symlink. Anything
  after the link in the raw token — a trailing `/`, `/.`, `/..`, `/name`, or
  a glob — traverses it, so the operation is FOLLOW.
- A dynamic (`$VAR`) operand fails open on ITSELF ONLY — never consumed as
  another class, never suppressing a sibling. This is a deliberate divergence
  from the operand-loop design's literal "fails closed" wording, ratified because the
  write-fence spec's §2 says dynamic targets fail open and denying every
  variable operand would make the fence unusable.

**Deliberately removed denies.** Three were removed as ONE ratified class:
`rm <wt>/filelink`, `mv <wt>/filelink <wt>/x`, `rm -r <wt>/dirlink` — an ENTRY
verb acting on a bare final-component symlink whose ENTRY lives in an
unprotected checkout cannot reach the referent, so the old deny protected
nothing. Verified at filesystem level with counter-controls (`echo x >
<filelink>` clobbers the referent's contents; `rm -r <dirlink>/` removes
them) — the counter-controls are what make the "referent untouched" rows
evidence rather than a blind fixture. Each removal is pinned in the suite
beside its MIRROR row: the same verb on a link whose entry lives INSIDE the
primary still denies.

**Accepted cost.** The resolver's fail-closed behaviour means
`guard_canon_path` returns rc=1 on a symlink chain longer than **40** hops —
parity with the kernel's ELOOP limit, which is effectively what `realpath -m`
honours in the Write-tool fence (`block-edit-on-main.sh`) — so a chain that
long, even one that never leaves the worktree, is refused with "the target
path could not be canonicalised". A chain up to 40 hops resolves normally and
is classified on its real target: a 10-hop worktree-local chain ALLOWS
(adjudicate8 row 1c), a 41-hop one still DENIES (row 1d), as does a 41-hop
chain into the primary (row 1e). A chain that long is pathological, and the
ticket ratified fail-closed over silently emitting an unresolved path — but
the cost is a false positive on a genuinely deep worktree-local chain, named
here rather than left for a reader to discover by surprise.

Related open scope limits on the DETECTION half: `status -uno`
does not see newly CREATED files, and the baseline cursor
advances only on a reporting run. One level down, the SAME silent give-up
shape recurs and is NOT closed here: `block-edit-on-main.sh`'s
own `canon()` (GNU `realpath -m`) returns an unresolved path at rc=0 on a
symlink CYCLE, deferred as out of this PR's diff. It does not share the
depth-cap bypass above — `realpath -m` resolves a 12-hop chain correctly
(its own limit is ELOOP, around 40) — so the exposure is a cycle only, not a
merely-deep chain.

Still-true limitations of this fence, unchanged by this PR (see the hook's
own header): no `cd` modelling, interpreter bodies are not parsed for writes,
and the verb scan is prefix-blind (`sudo cp` is missed) — except `tee`, which
carries a CLOSED prefix-skip list and so does handle `sudo tee`/`env
tee`/`FOO=1 tee`. `-T`/`--no-target-directory` IS handled (this bullet used
to say the opposite): for `mv` it forces the destination to plain ENTRY
resolution instead of directory-follow (bundled forms like `-fT` included),
and for `ln` the same flag — alongside `-n`/`--no-dereference` — does the
same. For `cp` specifically it is deliberately NOT applied: real `cp -T`
against a directory-shaped destination refuses (rc=1) and writes nothing, so
treating it as a mode-flip would be a pure false positive.

### `block-edit-live-settings.sh` — live-settings write guard

Fires on Edit/Write/MultiEdit/NotebookEdit, plus a textual Bash/PowerShell
arm (below). Denies a write to a LIVE settings file — basename
`settings.json` or `settings.local.json` with an immediate `.claude` parent —
when EITHER it sits under `$HOME/.claude/` (the operator's user-scope live
config) OR its repo is the PRIMARY checkout: `git rev-parse --git-dir` and
`--git-common-dir`, both resolved to absolute paths, are EQUAL. A linked
worktree's git-dir lives under the primary's `.git/worktrees/<name>` and so
differs from git-common-dir — always allowed there.

**Replaces the two `Edit(**/.claude/settings.json)` /
`Edit(**/.claude/settings.local.json)` `permissions.deny` rules.** A plain
glob-deny rule cannot distinguish the primary checkout from a linked
worktree — gitignore-style glob semantics match at any depth, and the rule
is not scoped to which working directory the session is actually in — so it
also blocked a worker from editing the WORKTREE COPY of settings.json, a
harmless edit that only takes effect after that worker's PR is reviewed, merged,
and the operator relaunches. The discriminator is **git-dir ==
git-common-dir: protection follows repo layout, not machine paths.** A
second full clone of the repo elsewhere on disk has the same layout and is
therefore ALSO denied; a linked worktree is not.

**Workflow implication:** because a worker can now edit its own worktree's
settings.json, a hook-wiring change (the "three places" rule in
`scripts/hooks/CLAUDE.md`: script + `wire-hook-bash.mjs`'s
`EXPECTED_SCRIPT_ORDER` + `.claude/settings.json`) rides the OWNING WORKER's own
PR — the operator no longer hand-edits `.claude/settings.json` inside each
worker's worktree for every hook-wiring change.

The **live harness registry** is fenced the same way: a file-tool or Bash write
under the `scripts/harnesses/` of the primary checkout the running hook belongs
to is refused (found from the hook's own `.git`, so a worktree session is held
to it too); a worktree's own copy stays editable.

`block-read-secrets.sh` takes each harness's login-token paths from the
`token_paths` of those descriptors, and refuses every call it is matched on
while the registry does not load (`READ_SECRETS_OK=1` in the launching shell is
the operator route). The codex and gemini token paths and
T3's `userdata/providers/` token rule also stay in the hook, so no descriptor
edit unfences them.

**`env -S` text.** The Bash arm decodes GNU `env -S` escapes
(`\c \f \n \r \t \v \# \$ \_ \\ \' \"`, `${NAME}`) and judges the decoded
words. Anything it does not fully model stays denied: an unknown escape, `\c`,
an unterminated quote, a `${...}` beyond a plain name, a nested `env`. Because
env splices the decoded words back into its own argv and getopt re-parses
them, a first word (decoded or plain) that is an env option (`-S`, `-C`, `-i`,
`-u`, `--split-string`) or a `NAME=VALUE` assignment is also denied by shape,
with no attempt to model env's options inside `-S` text. The `-S` text is
reached after env's own `-a`/`--argv0`/`--unset`/`--chdir` argument as well,
including any unique prefix of those long options (`--argv`, `--un`, `--ch`).
`-S` text followed by further operands in the same command is denied too: env
appends them to the split words, so the text alone is not the command. This
over-denies the `PYTHONPATH=...` example in GNU's manual on purpose. A text
decoder cannot close this class; the structural upgrade would
deny live-settings writes by effect, not by command text.

**The Bash/PowerShell arm is textual and blunt.** It does not parse commands. It fires when the
command text names `settings.json`/`settings.local.json` (rule 1, any verb)
or names a `.claude` directory together with a copy/extract/checkout-shaped
verb (`cp`/`mv`/`install`/`rsync`/`ln`/`dd`/`tee`/`truncate`/`tar`/`gtar`/`bsdtar`/
`unzip`/`checkout`/`restore`) or `-t`/`--target-directory` (rule 2). A
`.claude/worktrees/<name>` mention (every linked worktree's own container
path) is stripped before this match, so an ordinary cross-worktree
`-C <other-worktree>` reference does not count — unless `..` appears
anywhere in the text, since the hook never resolves `..` and a
`worktrees/../` (or deeper) climb can reach back into the primary's own
`.claude`, so the strip is skipped and the mention stays visible. tar/unzip
additionally exclude their own CREATE/LIST/TEST/verbose-list modes, and
`checkout`/`restore` additionally require a `git` word — both checked
against only the shell SEGMENT containing the verb (split on `;`, `&`, `|`,
`#`, mirroring how a shell itself separates commands), not the whole
command text, so a chained or commented trailing token cannot spoof the
mode check and an unrelated later `git` cannot turn a plain
`checkout.md` read into a match. That single-segment check is the
PowerShell arm's; the Bash arm judges EVERY segment holding a
tar/unzip/`checkout`/`restore` word, each by that word's own first argument
(tar case-insensitively), from the shared tokenizer below — so a harmless
first segment can no longer vouch for a later extraction. It then denies when the
mention is live: the cwd is a primary checkout or is in no repo at all; the
text names the primary root or `$HOME`'s `.claude` (`<home>/.claude`,
`$HOME/.claude`, `${HOME}/.claude`, `~/.claude`, `~user/.claude`, with or
without a trailing `/`); the command contains `..` anywhere; or it contains a
`cd`/`pushd`/`popd` word or a case-sensitive `-C`/`--chdir` word (`git -C`,
`make -C`, `env -C`). The worktree-relative exemption is judged against the
PreToolUse cwd, and a `..` climb or a directory change in the same command
moves the real target: from `<primary>/.claude/worktrees/<wt>`,
`../../settings.json` is the primary's file, whatever the verb. Rule 1 lets through a bare
read (`cat`/`head`/`tail`/`grep`/`rg`/`diff`/`wc`/`less`/`jq`/`git
diff|show|log|status|blame`) that has no chaining, pipe or redirect.

**Three narrower checks, judged before the text rules above and each
independent of `mentions_settings`/`dir_dest`.** (1) When the
PreToolUse cwd is itself inside a linked worktree's own container path
(`<primary>/.claude/worktrees/<name>/…`), every write-destination word
containing `..` is resolved LEXICALLY against that cwd (collapsing `.`/`..`
as plain text, no filesystem access) — landing on the primary's `.claude`
itself, or anywhere under it outside `worktrees/`, denies, even though the
text names neither `.claude` nor `settings` (a bare `cp -r x/. ../..` from
the worktree). (2) An unquoted `{…,…}` brace group in the text denies
outright — braces are never expanded — when the text names `settings.json`
or `settings.local.json` (any command, so `sed -i` and `perl -pi` count), or,
under a write verb, when `dir_dest` already matched or the cwd is a nested
worktree; this catches a brace group hiding a `..` climb from every check
above, none of which expand braces (`tee .{,.}/.{,.}/settings.json`). From a
nested worktree, a writer that is not a recognised verb is also denied on ONE
word that is a path (has a `/`) holding a brace group that could spell a `..`
(a literal `..`, a `.` inside an alternative, or a `.` beside an empty
alternative), whatever its leaf spells (`.{,.}/.{,.}/sett{ings,x}.json`) —
judged per word, never on the whole text. (3)
Every write-destination word — every word of a write-verb command, and only
the redirect targets (`>`, `>>`, `&>`, `>|`) of any other command — that names a path EXISTING on disk, OR that is
itself a symlink even if DANGLING (review round 3, codex-1: `-e` follows a
symlink and reports false when its target does not exist yet, e.g. a live
settings.json that has not been created — `-L` is a second stat-family
builtin, no extra subprocess, and catches the symlink itself so `canon()`
still resolves where it points), is resolved with `canon()` (the same
`realpath -m`-or-Python `resolve()` this hook already uses, which follows
symlinks); a destination that already exists (or exists as a symlink) and
resolves to a live settings file, or to the primary checkout's or `$HOME`'s
`.claude/` DIRECTORY ITSELF outside `worktrees/` whatever the operand is
called (a symlinked directory such as `cp -r x/. dlink`),
denies even though the text is otherwise silent — the resolved directory is
judged as if `settings.json` were written inside it. A path merely DEEPER
under `.claude/` (`.claude/logs/x.log`) is not judged by that rule: it cannot
become the live settings file. Glued forms are judged too (I4): `of=<path>`,
`-t<dir>`, `-rt<dir>` and `--target-directory=<dir>` — and any abbreviation
GNU getopt accepts (`--target=<dir>`, `--targ=<dir>`) — are each checked as
spelled and with the value stripped out. This is the one place the hook reads
the filesystem, and only for destination operands. When
the word's leaf case-folds to `settings.json`/`settings.local.json` but the
full path does not exist yet, the check also fires on the PARENT directory
existing (review round 2, codex-2): `canon()` already resolves a missing final
component safely, so a not-yet-existing settings file reached through a
pre-existing symlinked parent that escapes into the primary's `.claude/`
denies too. The leaf-name gate keeps this scoped rather than firing on every
scanned word's parent (almost always true, since the parent is often just the
cwd) — `check_target`'s own `canon()` call is a subprocess, and a padded or
heredoc command can carry thousands of words (the J1242 timing tests).
Checks (1) and (3) walk the tokenizer's own `ST_W[]` words (quotes/escapes
removed, internal spaces preserved) when it vouched for the command, so a
quoted destination with a space stays one operand; only a command the
tokenizer could not model falls back to a plain whitespace split, same as
every other `TOK=0` fallback in this file.

**The Bash arm tokenizes.** A Bash command is split
by a quote-aware, segment-wise tokenizer — canonical in
`scripts/hooks/lib/shell-tokenize.sh`, inlined byte-for-byte into this hook and
`guard-pr-check-literal.sh` (hook-integrity pins launched hooks, not sourced
libs, so neither sources it; `scripts/hooks/test-shell-tokenize.sh` fails on
drift and its `--sync` mode rewrites both copies). A quoted `|`, `;` or `>` is
data, and `2>&1` is a redirect. Rule 1 then allows a chain (`;`, `&&`, `||`,
`|`, newline) in which every segment is an assignment or one allowlisted read,
and denies on a substitution, subshell, background `&`, `tee`, `<>`, an output
redirect other than `/dev/null` or an fd dup, an exported or sensitive
assignment name, a `$`/glob command word (any `$`/glob word for
`less`/`git`/`rg`/`sed`), `sed -i`/`-f`/`w`/`e` or a second sed command,
`rg --pre`, or `less +…`. A command the tokenizer does not model (a heredoc,
`$'…'`, `case`, an unterminated quote) falls back to the text rules above, and
the tar/unzip/checkout mode checks fail closed on it.

**A saved note is plain text when its targets are written out.** When every
command is `cat` or `tee` and one of them reads a heredoc, the guard drops the
heredoc text before it judges the command, so the note may name a settings
file. Each target (every `tee` word, every `>` and `>>` of both) must be written
out in the command: no variable other than `$HOME` or a leading `$PWD` (read as
`.`), no substitution, no wildcard, and no path under `/dev/` or `/proc/`. A
note that fails only on a target is judged as a whole command, and if that
refuses it the refusal says the target must be written out. The
text itself must hold no expansion and no backslash. A commit message in a
quoted heredoc is read the same way. Every other command is judged as a whole,
its heredoc text included. A `>` target under `$HOME`, `~` or `$PWD` counts as
written out only if the note does not name that variable itself; a `tee` target does
either way.

Word boundaries around the verbs and around `cd` are the **complement of a
word character**, not a list of shell metacharacters. An enumerated class
missed `(`, `\`, `"` and `'` in successive review rounds. The complement
covers any metacharacter without listing it, and a verb inside a word
(`add`, `scp`) does not match. Quotes and backslashes are deleted from the
command text first, because the shell drops them inside a word (`c\p`,
`c""p` and `settings.js\on` spell what they name). A line continuation
(backslash-newline) is removed as a pair. The PowerShell arm deletes quotes
and backticks instead (backtick-newline as a pair), and folds `\` to `/`.
Then `//` and `/./` are collapsed to `/`. A linked worktree's own absolute
root, with its trailing `/`, is blanked out before the primary-root match, so
a nested worktree can write its own settings.

ANSI-C quoting (`$'\x2e\x2e'`, `settings$'\x2e'json`) can spell any byte, so
it is not decoded. Any `$'` in a command that also contains the substring
`settings` or `claude` counts as a live settings mention, whatever the cwd.
Line continuations are joined before this check, because bash joins
`$\<newline>'` into `$'` before it reads words.

**Accepted false denies** (each has a test row): a harmless `cd` plus a
worktree-settings mention; any `..` beside a worktree-settings mention
(`cp ../notes.txt .claude/settings.json`); any `$'` beside a `settings` or
`claude` substring, even for the worktree's own copy; a heredoc whose
text names `settings.json` in any command but such a saved note or commit message;
a PowerShell read of the file piped or redirected onward (the Bash arm
allows the read-only chains above); and a worktree's own
`tar -x -C .claude` extraction — tar's `-C` flag shares its
spelling with the `cd`/`git -C` directory-move signal, which cannot tell
tar's self-targeting `-C .claude` apart from an unrelated cwd shift.

**Known residuals** — the hook matches text, so it misses a write whose text
does not name the file or its directory in a form above:

- a command that names neither `settings.json` nor a `.claude` directory
  but writes one anyway: a directory copy whose source holds the file.
  (`tar -C … -x`, `unzip -d` and `git checkout <ref> -- .claude` — when they
  DO name `.claude` in the text, as in the extraction-tool probes — are now
  caught: `tar`/`gtar`/`bsdtar`/`unzip`/`checkout`/`restore` are recognized
  verbs, gated by tar's own create/list-mode and by `checkout`/`restore`
  needing a `git` word somewhere in the text.);
- an extraction tool other than tar/unzip: `python -m zipfile`,
  `python3 -m tarfile`, `cpio`, `7z` (the fix stayed scoped to
  the named probes' tools rather than enumerating every archive utility);
- a directory change by another spelling: `find … -exec`, or a directory
  flag with another name (`tar --directory` now IS caught, since the verb
  match no longer depends on which directory flag it uses — only
  `find … -exec` remains open here);
- a `.claude` mention spelled with a shell glob the hook's own trailing
  boundary does not accept (`.claude*`, `.clau?e`) — the shell has not
  expanded it (this is static command TEXT, not a runtime-built name, unlike
  the next bullet), but the boundary character class stops at the glob
  metacharacter;
- a name built at run time: variables (including `${var@E}` escape
  expansion), `$(…)` and backtick substitution, `printf %b`, and an
  EXPANDED glob (the shell resolves it before the hook ever sees the
  literal text);
- an ANSI-C word that escapes the `settings` or `claude` letters themselves
  (`$'\x73ettings.json'`);
- a symlink the command itself creates and then writes through in the same
  invocation (a pre-existing symlink destination — file or directory — is
  resolved and caught, but the
  destination-existence check runs at PreToolUse, before the command's own
  `ln` would have created it);
- a writer outside the verb list whose command does not name `settings.json`
  and has no redirect (`sed -i`, `perl -pi`, `awk -i inplace`, `sponge`, `ed`,
  `vim`, `python3 -c`, `node -e` and `git config -f` on a symlink operand):
  only write-verb operands and redirect targets are scanned for symlink
  resolution;
- an absolute path into a second clone of the repo, other than this
  session's own primary checkout;
- a POSIX-mount spelling (`/c/Users/…`) of a Windows drive root.

Bypass:
`EDIT_LIVE_SETTINGS_OK=1` (launching shell only, same convention as
`EDIT_ON_MAIN_OK`).

### `block-read-secrets.sh` — pre-read guard

Fires on Bash/PowerShell/Read/Grep. Refuses any tool call that would
print or grep the contents of a secret file (`.env`, `.env.*`,
`.envrc`, `id_rsa`, `id_ed25519`, `*.pem`, `*.key`, `*.p12`, `*.pfx`,
`credentials.json`, `secrets.y[a]ml`, the API-credit account files
`key-<letter>.env`, and gcloud's `adc.json`,
`application_default_credentials.json`, `credentials.db` and
`access_tokens.db`). It also refuses everything under `~/.config/gcloud`, any
`legacy_credentials/` directory wherever it sits, `api-credit*/key-*.env` and
the three API-credit state directories themselves (their json files stay
readable by name), and the gcloud commands that print a token
(`print-access-token`, `print-identity-token`, `config config-helper`).
Bypass: `READ_SECRETS_OK=1`.

**Environment dumps.** Two GitHub tokens
reached 33 and 29 transcripts through shapes this guard did not know. It now
also denies a python/node/bun/deno command that prints the whole environment
(`print(os.environ)`, `dict(os.environ)`, `os.environb`,
`console.log(process.env)`, `Bun.env`, `Deno.env.toObject()`) or reads
`/proc/<pid>/environ`. A `Read` or `Grep` of a session transcript
(`~/.claude/projects/**/*.jsonl`) is allowed: an agent reading
its own history only sees what the model already saw. A
single named key stays allowed (`os.environ.get("PATH")`, `os.environ["HOME"]`,
`process.env.HOME`, `Bun.env.HOME`, `Deno.env.get("HOME")`), as do
`printenv HOME` and `echo $PATH`. Not yet matched: an interpreter shell-out to
`env`, `process['env']` and a
destructured `{env} = process`. The filtered shell dumps
(`env | grep`, `printenv | grep`, `export -p | grep`, `set | grep`) and shell
`/proc/*/environ` reads were denied before and keep
regression rows. The detection half is `detect-token-in-output.sh` below.

**Intentionally NOT blocked:**
- Interactive editors (`vim`, `nano`, `vi`, `nvim`, `emacs`, `view`) —
  they never surface file content to Claude as a tool result.
- Write-only ops (`echo >`, `tee`, `mv`, `cp`).
- In-place rewrites: `sed -i …`, `sed -i.bak …`, `sed --in-place …`,
  `awk -i inplace …`, `awk --in-place …`. These rewrite the file
  without piping content to stdout, so .env rotation/edit keeps working.
  The exemption is read from the program's own option list; a command whose
  options cannot be read that way, a script or program that may write outside
  the edited file, an `awk` operand that is not a regular file, or an `awk`
  edit after a change of folder (`cd`, `env -C`), gets the full scan. So does a `sed` script with a dollar address such as `$a`,
  because the variable re-read takes it for a variable; a line number works.

`sed` and `awk` WITHOUT `-i`/`--in-place` ARE blocked, because they
print file contents to stdout (`awk '{print}' .env`, `sed s/X/Y/ .env`).
Prefer asking the operator to echo specific values via the `!` prefix
instead of bypassing.

**A quoted PATTERN is data, not a read target.** For the
grep-family (`grep`, `egrep`, `fgrep`, `rg`, `ripgrep`, `ag`) and the
sed/awk-family (`sed`, `awk`, `gawk`, `mawk`, `nawk`), a **quoted**
argument is exempt from the secret-path check in exactly **two positions**:
immediately after the bare command (zero flags in between), or as the value
of `-e`/`--regexp`. So `grep '.env' file.txt` — which searches `file.txt`
*for the text* `.env` — is allowed, while everything that genuinely reads
still blocks: `-f`/`--file`'s value — separate-token or glued — is always
a real file, and a `<`-redirect (`grep 'x' < .env`) is caught independently
of command position by the redirect arm.

The exemption is deliberately **positional** rather than "the first non-flag
argument", because deciding whether a token is a flag's operand or a genuine
pattern needs a per-flag arity table for every tool in both families — an
unbounded enumeration whose gaps are false *negatives*. The cost is an
accepted false positive: a pattern behind any other flag
(`grep -rn '.env' scripts/`, `grep -m 1 '.env' f`) still blocks. That is the
right direction — a false positive costs a cycle, a false negative leaks a
secret — and the denial names the two shapes that pass
(`grep '.env' -rn scripts/`, `grep -e '.env' -rn scripts/`), so the recovery
costs a message rather than a cycle. The tokenizer is quote-naive by design,
so a *multi-word* quoted pattern (`grep 'foo .env' f`) splits before the
quote check and can still false-block; the same recoveries apply.

**Words after a substitution belong to their command.** In
`cat $(echo a) .env` the words behind the closing `)` or backtick are still
operands of `cat`. The guard keeps one clause per segment and adds one more per
command that continues after a `$(…)`, a backtick body, `<(…)`, `>(…)` or
`$((…))`, joining the words before and after; the environment-dump and tracing
checks read the same joined list. Two kinds of tail are left out of the joined
clause: one glued to a word that started before the substitution
(`logs/run-$(date).env.log` names no `.env.log`), and one that completes a `>`
target or a `curl -o` / `wget -O` file (`cat x > "$(pwd)/.env"` writes it).

**Text the tokenizer dropped is still checked for an environment dump.** When
`guard_unwrap` had to replace each `${…}` to read a command, the dump and
tracing checks also read the replaced bodies (`echo ${V:-$(printenv)}`). bash
keeps a `#` that follows a closing substitution inside the word
(`echo $(true)#; printenv` runs `printenv`), so the rest of that line is checked
too. A `#` after a subshell `)`, inside quotes or after a space is a real
comment or plain text and is left alone.

**The pattern slot also closes on a brace and on `GREP_OPTIONS`.** When the
quoted word is secret-shaped and a later word holds a `{`, the shfmt command
model expands it; a word that becomes `-e`, `-f`, `--regexp`, `--file`,
`--expression` or `--source` closes the slot (`grep -n '.env' {-,}e x`), and so
does a model that cannot run. `f{1,2}` stays allowed. For grep, egrep and fgrep
a `GREP_OPTIONS` word in the command, or a non-empty `GREP_OPTIONS` in the
hook's environment, closes the slot as well.

**A string another program runs is scanned as commands.** For each of these the
guard cuts the string at the shell separators and runs the read and
environment checks on every piece:

- `ssh`: the words after the destination.
- `su`, `runuser`: the value of `-c`, `--command`, `--session-command`.
- `watch` (without `-x`): the words it runs.
- `rbash`, `fish`, `csh`, `tcsh`: the word after `-c`.
- a shell reading stdin: what `echo` or `printf` pipes into it, or its
  here-string.
- `python`, `node`, `awk` code that holds a shell-out word (python `os.system`
  `os.popen` `os.exec` `os.spawn` `subprocess` `pty.spawn` `commands.`; node
  `child_process` `execSync` `exec(` `execFile` `spawn`; awk `system` `getline`
  `|`): each string literal, and all of them joined. awk `getline < "file"` is a
  read of the file. A literal that is only `set`, `export`, `declare`,
  `typeset` or `readonly` is not read as a dump, and `env` only when it follows
  `(`.

A glob in a reader's operand counts as secret for `ssh` always and for the
others after a `cd`; a bare `*` component does not. Refused on purpose although
nothing is read: `python3 -c "import subprocess; print('cat .env')"` and
`ssh h 'grep -n ".env" notes.md; id'` (write `grep ".env" -n` in the body).

A command that defines a function or runs `alias`, `eval`, `source` or `.`
gets no pattern exemption, since any of them can give `grep` an option the
guard cannot see.

**A glued option value is scanned too.** The tokenizer above
only ever matched whole shell words, so `grep --file=.env` and `grep -f.env`
(bundled `-rf.env` too) — which make grep genuinely open and read that file
as its pattern source — matched no secret glob and were allowed: a false
negative. `glued_opt_secret()` now splits a glued token at its first `=` or
`:` (or past a bundled short `f`) and scans the value half, in both the
outer clause and the recursed `bash -c` body; PowerShell's
`-Param:.env` glue is covered by the `:` split.

The glued scan sits outside the positional exemption above, so a glued value
is never exempt — including `--regexp=.env` (whose separate-token form,
`-e '.env'`, IS exempt) and a glob value like `--exclude=*.pem`.
`sed --in-place=.env file.txt` denies the same way — a real in-place
rewrite that leaks nothing, but a glued value can't be told apart from a
genuine read target without per-tool knowledge. As with the 2213 false
positives above, that's the accepted direction, and the denial names both
the tradeoff and the recovery. The one exception is the existing armed state
doing its job: a token already consumed as a preceding `-f`/`-e`'s own value
is skipped (`grep -f --file=.env` opens a file literally named
`--file=.env`, not the secret).

**Nested shell bodies are re-scanned as command lines.** An
interpreter `-c` body (bash, sh, zsh, dash, ksh, ash) is scanned again as its
own command line, recursively, so a glob read inside it (`bash -c 'cat .e*'`) expands
against cwd exactly like a top-level one. Wrappers (`timeout`, `nice`, `sudo`
and their flag values) and quoted command words (`'cat' .env`) no longer hide
the command. Nesting deeper than 4 levels denies: a body the guard cannot read
fully counts as unreadable, which is fail-closed. An `eval` body is **not**
re-scanned: `eval 'cat .env'` is allowed, as it was before.

### `guard-memory-capture.sh` — auto-memory capture guard

**Ceiling, and the gap the guard cannot close alone.**
Besides the ≤200-char line rule the guard holds a ceiling of
`MEMORY_LINE_CEIL` (default 60) pointer lines. The ceiling is himmel's routing
rule (one routing line per theme), not the harness load limit (Claude Code loads
the first 200 lines or 25 KB of the index). It refuses a write that **adds**
pointer lines past the ceiling; a write that does not add any (a
shrink, or a same-count in-place edit) passes even while the index is over it, so
an over-ceiling index can be worked down one line at a time (the index once went
115 → 56 lines, every dropped line folded verbatim into its theme file). The
capture log showed `line-ceiling` /
`line-too-long` denies on 2026-09-18/19 while the index still grew from 74 to
134 lines. The mechanism is not one rogue writer: the guard is registered only
on `Edit|Write|MultiEdit|NotebookEdit`, and the default way of working in
auto-mode is a heredoc, `sed -i` or a short script — a Bash command line is
opaque to a payload-inspecting guard, and gating Bash would be both leaky and
noisy. The denies were the guard working on the path it can see.

**The state check — `memory-index-state-notice.sh`.** A SessionStart warn-only
(last-but-one member of the `--chain --lifecycle` group) that reads
`MEMORY.md` itself: it reports `line-ceiling` (pointer lines > `MEMORY_LINE_CEIL`)
and `line-too-long` (any pointer line > `MEMORY_LINE_MAX` chars), whichever tool
wrote the file, at the moment the harm lands. It also reports `load-limit` (the
index past `MEMORY_LOAD_LINES`, default 200, or `MEMORY_BUDGET_BYTES`, default
24400: lines beyond the harness load limit are not loaded at all) and `topic-cap`
(topic files over `MEMORY_TOPIC_MAX`, from one top-level listing of the memory
dir). Same rules, knobs and defaults
as the guard (a suite case pins that they do not drift); whole-file rather than
diff-scoped, so a legacy violation keeps ringing until the file is fixed. **It
detects and reports; it does not prevent the write.** Residual gap: a
non-Write/Edit writer can still break the ceiling within a session and is
caught at the next session start, not at the write. Silent when healthy, and it
**fails open** — every error path exits 0, because it runs on every session
start including chiefs and workers. Cost: one `git rev-parse` and one `awk` pass
over at most the first 256 KiB of the index, plus one top-level `find`.

**Topic-file cap.** A Write, Edit or MultiEdit that leaves a topic
file (`*.md` other than `MEMORY.md`; `*.bak` stays exempt) over `MEMORY_TOPIC_MAX`
(default 8192) bytes **and** bigger than before fires `topic-cap`. Shrinking never
fires. `MEMORY_TOPIC_MODE` (default `deny` since the memory store was compounded under the caps) picks the outcome: `warn` allows the
write with an `additionalContext` advisory (no `permissionDecision`) and
logs a `warn` row; `deny` exits 2, naming the bypass `MEMORY_CAPTURE_OK=1` in the
launching shell. Both texts send the session to `himmel-ops:memory-compound` to
split the theme into a hub plus sub-files of about 5 KB, or, mid-task, to add the
new fact to a sub-file linked from its hub. Writes are sized with
`jq -j … | wc -c` piped straight through, never through `$( )`, which strips
trailing newlines. **Fails open:** a topic write the guard cannot size (the
simulator crashes, or the old file is unreadable for an Edit) is allowed in both
modes and logs one `topic-cap-undecidable` warn row; an unreadable old file under
a Write counts as 0 bytes. `MEMORY.md` keeps its fail-closed
`undecidable-payload` deny. The guard's scope also covers
`$CLAUDE_CONFIG_DIR/projects/*/memory/*` when that variable is set, matched on the
path with `.` and `..` segments resolved (a `memory/../../x.md` is out of scope; a
`memory/../memory/MEMORY.md` is still gated). The topic-cap warning is an
`additionalContext` advisory with no `permissionDecision`, so it never auto-approves
a write.
`memory-bash-line-check.sh` also warns when a Bash command names a topic file over
the cap.

**Capture log.** Row schema: `scripts/hooks/guard-memory-capture.sh` `log_rec`.

Fires on Edit/Write/MultiEdit/NotebookEdit, scoped to the Claude Code
auto-memory store (`*/.claude/projects/*/memory/*`). The always-loaded
`MEMORY.md` index is O(themes), not O(facts): it carries one ≤200-char
**routing** line per theme, and the facts live in the theme **topic files** it
names (natively lazy-loaded). This guard enforces only the mechanically-
decidable **form** rules on that index — everything semantic (is this
status-only? does a theme already cover it?) is left to the model + the
`memory-compound` skill.

What it gates, by target:
- **`MEMORY.md`** — (1) any `- ` pointer line >200 **characters** → deny; (2)
  a write that ends over ~60 pointer lines **and adds pointer lines** → deny (the
  structural ceiling on `n`, the O(facts) backstop; a same-count or shrinking
  write passes, so a bloated index can be shrunk); (3) net growth >400B in one write → deny (raises evasion
  friction, does not close it); and it logs a **line-count-delta tripwire** on
  every allowed write. The char rule pins `LC_ALL=C` and then counts characters
  explicitly — it drops UTF-8 continuation bytes (`\200-\277`) before measuring
  length, so the count is exact with no locale and no UTF-8-aware `awk`. (This
  env has no `LANG`/`LC_ALL` by default, which made `awk length()` count bytes,
  not chars: a multibyte routing-line character like an em-dash could
  false-deny a compliant line. Asking for a UTF-8 locale instead would bet on
  one existing — glibc lists `C.utf8`, macOS/BSD have no `C.UTF-8` — and on
  `awk` honouring it, which mawk does not.) `Edit`/
  `MultiEdit` to `MEMORY.md` are **decidable**: `simulate-memory-edit.js`
  applies the payload's replacement(s) (`MultiEdit`'s `edits[]` sequentially;
  first occurrence unless `replace_all`; an `old_string` not found → allow, the
  Edit tool itself errors on that) against the on-disk file, and the RESULT
  runs through the same three checks as `Write` — one code path, so the rules
  cannot drift between `Write` and `Edit`. `NotebookEdit` is still denied — its
  payload doesn't reveal the resulting content, so the guard forces a
  whole-file `Write` it can inspect.
- **topic files** — the tier-2 landing spot; `Edit` allowed. A write that ends
  over `MEMORY_TOPIC_MAX` bytes and grows the file is denied by default;
  `MEMORY_TOPIC_MODE=warn` allows it with an advisory.
- **`*.bak`** — exempt (compound writes a ~25KB backup by design).

Adopter story is **unconditional**: no vault/qmd predicate. A machine with no
substrate still gets index form-gating (the rules are pure form) and still
captures freely into topic files.

Semantics: **deny = exit 2** with a retry contract on stderr (shown to the
model: "append the durable body to the theme topic file the index routes to,
then retry with a ≤200-char routing line"). Never `ask` — `ask` hangs
unattended sessions. Every deny is logged to `.capture-log.jsonl` (append-only
JSONL: hash + ≤120-char excerpt + target + `lines_delta` + lane), the input to
the decoupled capture audit. The deny-log excerpt reads `.new_string` as well
as `.content`, because the index append fires as an `Edit` (measured in the
Phase-0 spike) — without the fallback every routine deny would log
empty.

Bypass: `MEMORY_CAPTURE_OK=1` — checked **first**, before any deny branch, and
**restart-only** (set in the launching shell; a per-call prefix does not reach a
running session). **Compound is NOT bypass-exempt** — binding compound's own
output to the 200-char rule is the point (the 2026-07-16 pass emitted a
1,472-char "pointer" line; `*.bak` covers its backup). Optional advisory on
allow via `MEMORY_GUARD_ADVISORY=1` (default off; the spike verified
`additionalContext` reaches the model but arrives *after* the write, so it is a
next-action nudge, not a pre-action steer).

### `block-destructive-commands.sh` — deterministic destructive-command floor

Fires on Bash/PowerShell. Shared floor with the Codex lane — ports the
`TERMINAL_DESTRUCTIVE` command classes from
`scripts/hermes/assets/parity_guard.py` — blocking catastrophic/
shared-machine/irreversible shapes at COMMAND POSITION regardless of
tool-permission config: recursive `rm` / Windows `del`/`erase`/`rd`/`rmdir`,
disk/boot mutation (`format`/`diskpart`/`bcdedit`/`mkfs`), disk wipe
(`cipher /w`), scheduled-task mutation recognized by CAPABILITY rather than by
spelling (`schtasks` mutating verbs, the PowerShell
ScheduledTasks module's write cmdlets — `Register-`/`Unregister-`/`Set-`/
`Start-`/`Stop-`/`Disable-`/`Enable-ScheduledTask` — and the
`Schedule.Service` COM object, while the read-only diagnostics `schtasks
/query` + help/no-verb forms, `Get-ScheduledTask`, `Get-ScheduledTaskInfo`,
`Export-ScheduledTask` and the in-memory builder cmdlets
`New-ScheduledTask`/`-Trigger`/`-Action` stay allowed),
process termination (`taskkill`/`Stop-Process`/
`pskill`/`kill -9`), system shutdown/reboot/logoff, Windows registry
mutation, permission mutation (`icacls`/`takeown`), `git push --force`/`-f`,
`git reset --hard`, `git clean -f`, `git filter-branch`, and remote-exec
pipes (`curl`/`wget … | sh`). `git push --force-with-lease` is branch-aware:
refused when it targets main/master/the resolved default
branch (`git symbolic-ref refs/remotes/origin/HEAD`, main/master fallback),
names no explicit branch at all (ambiguous → refused), the literal `HEAD`
or its `@`/`@{...}` shorthand (a symbolic ref this hook cannot statically
resolve → ambiguous → refused), a branch argument containing a shell
variable/command-substitution sigil (`$branch`, `` `cmd` `` — this hook only
inspects the command STRING and never executes it, so a runtime value is
unresolvable → ambiguous → refused), a wildcard refspec dst
(`refs/heads/*:refs/heads/*`, which can match
main/master), the bare `:`/`+:` "matching" refspec (empty branch after
parsing — can force-update any locally-matching remote branch, including
main), a remote other than `origin` (the only remote this hook can
resolve a default branch for), or a `cd` chained anywhere in the command
(default-branch resolution is scoped to the hook's own cwd, not wherever a
prior `cd` selected); granted to any other explicit branch or
`<branch>:<branch>` refspec on `origin` — this is the deny-side half
of the `auto-approve-safe-bash.sh` force-with-lease carve-out below, which the
blanket deny used to make unreachable. Branch tokens are quote-stripped (one
matching outer pair of `'…'`/`"…"`) before comparison, so a literally-quoted
branch name — which a real shell strips before git ever sees it — is judged
the same as its unquoted form. Default-branch resolution strips only
the fixed `refs/remotes/origin/` prefix, so a default containing its own
slash (e.g. `release/stable`) still matches. A bare force flag is refused
even clustered inside a short-option bundle of git push's other clusterable
boolean flags (`-vf`, `-fv`, `-4f` — not an attached `-o` push-option value
like `-ofoo`), not just standalone `-f`, and the lease flag is matched from
its shortest unambiguous
git-accepted abbreviation (`--force-w`) through the full spelling, not just
the exact `--force-with-lease` string. A `+`-prefixed refspec (git's own
unconditional force marker for that one ref, e.g. `origin +main`) is denied
like a bare force flag — regardless of which branch it targets, and
regardless of whether `--force`/`--force-with-lease` appears anywhere in the
command at all, since a `+` refspec carries no server-side safety check of
its own; this also covers a lease scoped to one ref (`--force-with-lease=main`)
leaving a *different* `+`-prefixed refspec in the same push unprotected.
Every git rule above judges argv, not flattened text: segments
come from the shared tokenizer `scripts/hooks/lib/shell-tokenize.sh` (so a
`#` comment or quoted prose is never read as a command), git's global options
are stripped by git's own grammar (`-C`, `-c`, `--git-dir`, `--work-tree`,
`--namespace`, `--config-env`, `-p`/`-P`/`--no-pager`, …), and the deny rules
apply to the subcommand's own arguments. A word the tokenizer cannot resolve
(an expansion or command substitution) in a global-option or subcommand
position is refused for a destructive subcommand, and a word or assignment
whose value carries a git command (`X="git reset --hard"; $X`) is re-parsed,
as is the text after a word's first `=` with a leading `!` dropped (an alias
body, a `credential.helper=!…`, `core.sshCommand`). A `--config-env` alias is
refused outright, since its body lives in an env var the hook cannot read.
A heredoc body gets no argv relief: each body line is held to the plain text
markers (`git reset --hard`, `git clean -f`, `git filter-branch`, a forced
`git push`), since a later command can run what it writes (an alias appended
to `.git/config`).
The lease carve-out survives an unrelated `-c key=value` (`core.pager`,
`user.name`); `-C`, a `-c` touching `remote.*`/`url.*`/`push.*`/`branch.*`/
`include*`/`core.worktree`/`core.bare`, or a malformed `-c` turn it off.
Recognizes a bounded set of launcher wrappers
(`sudo`, `env`, `cmd /c`, `powershell`/`pwsh -c`) and an executable-path
prefix, so a wrapped or path-qualified form (`/usr/bin/env rm -rf /`,
`C:\…\format.exe`) is refused like the bare name. Command position also
covers the exec-style wrappers `exec`, `timeout`, `nohup`,
`nice`, `time` and `xargs` (with their flags), to the compound keywords
(`do`, `then`, `else`, `elif`, `if`, `while`, `until`, `!`, `{`, `(`, a
function body), and to a `find`/`fd` exec flag (`-exec`, `-execdir`, `-ok`,
`-x`, `--exec-batch`); `find … -delete` is refused as a recursive delete.
Routine git/gh/mv/cp, non-recursive `rm`, `curl` without a remote-exec pipe,
and normal `git status`/`commit`/`push` are all allowed.

Deliberately NOT a general shell parser: quoted payloads, wrappers and commands
started by another program are read by the shared step
([below](#command-guards-judge-what-another-program-starts)), and what that step
does not list is an accepted residual gap — this
hook plus the auto-mode classifier are the outer defense layers, not an
arms race against every wrapper permutation. Fails CLOSED on missing `jq`
or malformed/truncated JSON (a security floor, not a convenience hook — the
EXIT trap also converts any unexpected top-level failure to a block rather
than a fail-open rc=1). Deny text is the tell that separates this
deterministic hook from an auto-mode classifier denial (the
nondeterministic stage-2 class): this hook's message always names its own short reason
(e.g. `recursive rm`), never quoted script content or `Stage 2 classifier
error`. Bypass: `DESTRUCTIVE_OK=1` (launching shell,
session-sticky). Spec: `scripts/hooks/test-block-destructive-commands-{a,b,c,d}.sh`.

### `check-hook-file-parse.sh` — write-time hook-file parse guard

> **WIRED.** Registered in `.claude/settings.json` and in
> `wire-hook-bash.mjs`'s `EXPECTED_SCRIPT_ORDER`;
> `node scripts/hooks/wire-hook-bash.mjs --check` proves the two agree. It shipped
> INERT and was live only once that wiring landed — an
> unregistered hook script does nothing at all.

PostToolUse on `Bash|Edit|Write|MultiEdit|NotebookEdit` — it joins the existing
block with that matcher rather than adding a fourth PostToolUse launch; a `Bash`
tool call writes no file, so the extra arm is a no-op for it. Runs
`scripts/lint/hook-parse-check.sh` — the `[parse]` (`bash -n`) and
`[quote-break]` checks — against a written file whose path is under
`scripts/hooks/` and ends in `.sh`; exits 2 with the finding on stderr,
otherwise 0. A written `scripts/harnesses/*.json` or `registry.jq` (not
`fixtures/`) is run through the harness registry loader instead, because both
guards that load it refuse while it does not load.

WHY IT IS A WRITE-TIME HOOK and not another commit gate: a file under
`scripts/hooks/` is LIVE the instant it is saved — the next tool call executes
it. The motivating incident put a prose apostrophe inside a single-quoted `awk`
program, which ended the shell string; the hook stopped parsing, exited
non-zero on every invocation, and denied EVERY command fleet-wide, benign ones
included. It never reached a commit, so the pre-commit `shellcheck` gate and
`scripts/lint/shell-lint.sh` were both out of the path by construction —
scanning every reachable revision of that file confirms it (zero committed
revisions ever failed `bash -n`). Commit-time linting cannot catch this class;
only write-time can.

Scope is deliberately narrow — at or below `scripts/hooks/`, ending in `.sh`
(the `case` glob matches a nested subdirectory too, not just a direct child) —
so it stays cheap enough to run on every write. The path test folds `\` to `/`
first — so a Windows-style spelling such as `scripts\hooks\x.sh` is still caught — and
stats the raw path first, falling back to the folded one, so a filename that
legitimately contains a backslash is never rewritten.

FAILS OPEN on everything unevaluable — missing `jq`, unparseable stdin, missing
checker, a path outside scope, a file that is not on disk. That is the opposite
of the `block-*` fences and it is deliberate: this is a hygiene guard, and one
that blocked edits whenever a dependency was absent would be worse than the
problem it solves. Being PostToolUse, exit 2 does not prevent the write that
already happened — it puts the breakage in front of the model while the context
to fix it is still loaded, which is the whole value.

The same two checks also run at commit time through `shell-lint.sh`, which
calls the identical `scripts/lint/hook-parse-check.sh` — one implementation,
two consumers. `shellcheck` reports the class precisely (SC1011) and is in
`.pre-commit-config.yaml`, but it is OPTIONAL and absent on plenty of hosts, and
`shell-lint.sh` degrades to "BOM + errexit checks only" when it is missing;
`[parse]` needs nothing but `bash`. `[quote-break]` additionally covers the
shape `bash -n` cannot see at all: when the stray apostrophe happens to
re-balance the file, it parses cleanly while `awk` receives a TRUNCATED program.

Spec: `scripts/hooks/test-check-hook-file-parse.sh` (positive controls, negative
controls including a healthy-corpus sweep of every `scripts/hooks/*.sh`).

### `block-git-stash.sh` — shared-`refs/stash` guard

Fires on Bash/PowerShell. Every worktree of a checkout shares ONE `refs/stash`,
so a stash mutation in one session acts on entries a PARALLEL session owns —
measured twice in a single worker (2026-08-12): a `git stash drop` destroyed
another chain's entry, recovered only because it had been tagged. Refuses the
MUTATIONS at COMMAND POSITION (same grammar as
`block-destructive-commands.sh`, so `git -C <path> stash pop` and
`git --git-dir=<d> stash drop` are caught, while `grep -rn "git stash" src/` is
a read and passes): a bare `git stash` including its option/pathspec forms
(`git stash -u`, `git stash -- <path>` — git treats these as `push`), plus
`push`/`save`/`pop`/`drop`/`clear`/`branch`/`store`, plus the low-level
plumbing equivalents `git update-ref`/`symbolic-ref` against `refs/stash`
directly. The reads and the
non-destructive verbs stay allowed — `list`, `show`, `apply` (apply leaves the
entry in place for its owner), `create` (prints a dangling commit, writes no
ref) and `--help`. The deny names the sanctioned alternatives: a
`refs/checkpoints/<slug>` snapshot (`checkpointWorktree`, wired into both
spawners), a WIP commit on your own branch, or — for a stash-shaped snapshot —
the race-free `git tag wip-<slug> "$(git stash create)"`, restored with
`git stash apply wip-<slug>`. Both of those are allowed forms, so the escape
hatch is not needed for them; `push` then `tag stash@{0}` is NOT equivalent,
because another session can drop the entry between the two commands.
Deliberately NOT part of the
`parity_guard.py` floor: that ports catastrophic/shared-machine terminal
shapes, and this is fleet policy about one checkout's shared ref namespace.
The brief-level twin is `STASH_BAN_LINE` in the lane worker prompts. Fails
CLOSED on missing `jq` or malformed JSON. Bypass: `GIT_STASH_OK=1` (launching
shell, session-sticky). Spec: `scripts/hooks/test-block-git-stash.sh`.

### `block-bare-qmd-query.sh` — unbounded qmd search verbs

Fires on Bash. The qmd launcher is a node trampoline that forwards no signals,
so a `timeout N qmd query …` kills node and orphans the bun child; five such
orphans ran at ~99 % CPU for ~15 h. Refuses `qmd query|search|vsearch` at
COMMAND POSITION (the `block-git-stash.sh` grammar, widened to wrappers such as
`timeout`, `env`, `nice`, `setsid`, `xargs`, `sh -c` and a `bun`/`node`/`npx`
runtime prefix, and stepping over global options before the verb). The match
also runs over the command's words after bash quote removal, so
`qmd "qu"ery`, `qmd $'query'`, `qmd \query` and `q"md" query` are refused while
`qmd "query"" notes"` (one non-verb word) passes. An unknown `$'\X'` escape is
read as zsh reads it (`X`, since the Bash tool may run zsh); a verb held in a variable is
still a miss. Other verbs
(`status`, `update`, `embed`, `get`) and non-command-position text
(`grep 'qmd query' log`) pass. The deny names the bounded replacement,
`bash scripts/lib/qmd-bounded.sh <verb> …` (deadline `$QMD_TIMEOUT_SECS`, else
300 s, killing the whole process group), or the `mcp__qmd__query` tool. A plain
`timeout` is not enough: the qmd launcher passes no signal on to the `bun` process it
starts, so `timeout` ends the launcher and returns, and `bun`, which cannot react to the
signal while it computes, runs on for hours. A
must-run chain member in `run-hook-with-bash.js`: a starved run denies. Fails
CLOSED on missing `jq` or malformed JSON. PowerShell is unguarded.
Bypass: `QMD_UNBOUNDED_OK=1` (launching shell).

Before a worker or preflight depends on qmd retrieval, run `bash scripts/lib/qmd-key-probe.sh`; exit 0 means the embedding call worked, 1 that the server started without `QMD_OPENAI_API_KEY` (restart it with the key), 2 that the probe could not tell. `QMD_MCP_URL` (default `http://localhost:8181/mcp`) names the server and `QMD_KEY_PROBE_TIMEOUT` (default 90 seconds) bounds the call. Spec: `scripts/lib/test-qmd-key-probe.sh`.

### `block-subagent-release-operator.sh`

A member of the PreToolUse `Bash` chain. It denies an in-process subagent (a
payload whose `agent_id` is present and not `null`) a Bash command that matches
either of two co-occurrence pairs, so a subagent cannot run the jira commands
that write an operator-chain row (the residuals at the end of this section are
what it cannot see). A pair 1 match that fits one of two allow grammars
(below) is allowed. Pair 1 is the word `release` together with the word `operator`
(`jira release operator …`); `spec-review` is one of those verbs, so a critic
subagent cannot record its own verdict. Pair 2 is, in its basic case (the full
rule, below, also reads `=` splits and brace lists), a word that starts with
`--decision` together with a word that starts with `--words`, the two options
with which `jira create`, `jira move` and `jira release request` write an
operator-chain row without naming both words of pair 1. `operatorFence` in the
jira CLI reads markers from the environment and the process tree (below), and a
subagent inherits the chief's environment and ancestry, so neither tells it from
the chief. The main session (no `agent_id`, or `null`) is allowed without reading
the command.

### `operatorFence` — the operator writer's process-tree fence

Every `jira release operator …` writer, and `jira create --decision`, calls
`operatorFence` (`scripts/jira/src/release/engine-core.ts`) first. It refuses when
`HIMMEL_CONSOLE_LEG`, `HIMMEL_RELEASE_MANAGER` or `HIMMEL_BRIDGE_SESSION` is `1`,
or `HIMMEL_CONSOLE_LEG` is `t3` (a T3 worker instance), in its own environment, or in the start-up environment (`/proc/<pid>/environ`)
of any ancestor (`scripts/jira/src/release/fence-ancestry.ts`). The Telegram
bridge sets `HIMMEL_BRIDGE_SESSION=1` in every session it spawns, after the
route's own env, so no route unsets it (`scripts/telegram/run.ts`, `sessionEnv`).
A command prefix, `env -u`, a script, a nested shell or `sudo` cannot clear a
marker that an ancestor was started with.

The walk reads each parent from `status` (`PPid:`, never `stat`), and allows in
one case only: it reaches pid 1 with no marker seen, and the walker's own
`/proc/self/ns/pid` and `ns/user` equal the host reference. Every other stop
refuses, naming its reason:

- `host-ns` missing, unreadable or malformed. The remedy is to restart the
  bridge, or to run `bun scripts/telegram/poller.ts --write-host-ns` once on a
  station with no bridge.
- Other namespaces than the reference: the Claude Code sandbox, an `unshare`, a
  container.
- An ancestor other than pid 1 that runs as another uid (`sudo`, or a root
  `sshd` without `tmux`). The remedy is `tmux` or `systemd-run --user`.
- An unreadable `status`, or a process gone mid-walk.
- An unreadable `environ`. One exception: the same-uid hop directly below pid 1
  with a single `NSpid:` field. `systemd --user` is non-dumpable, so a konsole
  chief and the waiter's tick both descend from an ancestor whose environ
  cannot be read.
- 64 hops, a `status` without `PPid:`, an ancestry that ends short of pid 1, or
  a pid 1 whose `NSpid:` has more than one field.

Off macOS the fence also refuses before it walks, in three cases:

- `/proc` is missing.
- The process cannot read its own start-up environment or arguments.
- A preload flag is present (`--import`, `--require`, `-r`, `--loader`,
  `--experimental-loader` or `--preload`). The fence looks at the runtime's own
  arguments, at `NODE_OPTIONS` now and at start-up, and at the start-up command
  line before the script name. The same flag after the script name is the
  script's own argument and passes.

Each refusal names its case. For a preload, run the command again from a shell
whose `NODE_OPTIONS` holds no preload flag, and without the flag; for a missing
`/proc`, run it on the host.

**The host reference** is `host-ns` at
`<passwd home>/.claude/handover/bridge/host-ns`. The poller writes it at
start-up. Its path comes from `os.userInfo().homedir`, with no env input:
`BRIDGE_ROOT` and `HOME` can both be set by the bridge's own command.

**Residuals:**

- On macOS only the environment check runs.
- The fence is one layer of several; it isn't meant to stand alone.
- Its result relies on the bridge running with its Bash sandbox on.
- It does not cover every way a process or session can be started.
- Some work rests on the chief's discipline, not on this fence.

Tests: `fence-ancestry.test.ts`, `engine.test.ts` (T1, T3), `poller.test.ts`
(T1f), `run.test.ts` (T2), and `test-real-state-guard.sh` row JF. The jira
vitest setup sends a walk given no `procRoot`/`hostNsPath` seam down the
env-only path, and `test-real-state-guard.sh`'s door rows do the same through a
test-only bun preload. JF runs the real CLI with neither and asserts the
refusal.

The match: the command is normalised (backslash-newline pairs deleted, `$'` and
`$"` turned into `'` and `"`, then every `'`, `"` and `\` deleted) and split into
words at every space, TAB, carriage return, newline and shell metacharacter
(`;&|()<>{}` and the backtick). Pair 1 matches when both words appear anywhere,
in either order. Pair 2 splits each word again at `=`, so `--decision=1
--words=y` and `--words=--decision` match. It also matches a command that holds
a `{` and whose lower-cased text holds both `decision` and `words`, with or
without its braces and commas deleted, so a brace list (`--{decision=1,words=y}`,
`--wo{rds,x}`) cannot split the option names. That brace rule also denies a
quoted title such as `'{"decision":…,"words":…}'`, an accepted over-deny. Pair 2
is read first and has no allow grammar: a quoted-heredoc write whose body holds
both options is denied. Its refusal says to give a ticket an explicit placement
and no `--words`, or to hand the exact command line back to the chief.

A command that matches pair 1 only is still allowed when the whole command fits
one of two closed grammars, read over the unsplit command:

- **R, the plain read.** Every simple command (split at `&&`, `||`, `;`, `|` and
  newline) starts with an unquoted program from a fixed table, with only its
  listed options: `cd` with one operand; `grep` (`-nilLcwvEFrRHhosqxI` bundles,
  `-A`/`-B`/`-C`/`-m` with a number, `-e`, `--include=`, `--exclude=`,
  `--exclude-dir=`); `sed -n` whose script is only `Np` or `N,Mp` addresses;
  `cat [-n]`; `head` and `tail` with a count; `wc -l|-c|-w`; `ls` with `-l`,
  `-a`, `-la`, `-1` or `-d`; `cut -c|-d|-f`; `uniq [-c]` with at most one operand;
  `echo` with any option; and `git [--no-pager] [-C <dir>]` running `grep`
  (`-n -i -l -w -E -F -c --cached -e`), `diff` (`--stat --name-only --name-status
  --no-ext-diff --cached -G -S -U<n>`), `log` (`--oneline --stat -n -<n> -G -S
  --grep` and a `--format=` without `%G`) or `show` (`--stat --name-only
  --no-ext-diff`). Outside quotes a word holds only letters, digits and
  `_./:,+@%=*-`; inside double quotes it may hold no `$`, backtick or `!`; a glob is allowed only in an operand of `grep`, `cat`, `head`, `tail`,
  `wc` and `ls`, and never at the start of a word; an operand that looks like an
  assignment (`X=y`), a quoted command word and any redirect but `2>/dev/null` or
  `2>&1` after a blank fail the grammar, and so does a command over 20000
  characters.
- **H, the quoted-heredoc write.** The first line is `cat > PATH <<'DELIM'`
  (also `>>` or `>|`, a single-quoted delimiter of letters and `_`), optionally
  after one `cd` on the same line or on the line before. The body runs to a line
  that is exactly the delimiter. After it come only `echo`, or `wc`, `ls`,
  `head`, `tail` or `cat` whose operands are PATH itself, each fitting R.

Suite rows A1 to A10, K1e and H-sp1 to H-sp2 are the allowed shapes (A1 to A10
and K1e each with a denied negative), and D3 to D11 and K1a to K1c are denied
neighbours. Pair 2 is rows D1 to D2y: subagent denies with chief twins, and the
allow controls D2i, D2m, D2q, D2x and D2y that it must not match. When both
pairs match, the refusal opens with pair 1's text and carries pair 2's route (row D1o). A refused
pair 1 command that only writes a file should use the Write tool where the
session has it. An `agent_id` of `false`, `""`, a number or an object counts as
a subagent.

It is a security fence and fails CLOSED: no `jq` on `PATH` denies every Bash call
(`cannot read the hook input without jq`), and stdin that is not one JSON object
(empty, `[]`, a string, not JSON) is denied (`cannot parse the hook input`). It
reads stdin once with the `read` builtin, so a closed fd 0 ends at once. It is in
`MUST_RUN_CHAIN_MEMBERS` (`run-hook-with-bash.js` and its plugin copy), so a
chain whose budget an earlier member spent still runs it in its own window.

What it cannot see is the fence residual, tracked as one follow-up ticket of the core-bypass spec work: text built at run time (a
variable, an alias, a function, an expansion, an `eval`, a script written then
run, an encoded string), a nested `claude` session started from a subagent, a
chief session in another repo, and the Monitor tool. Two more residuals are
open. Pair 1 does not read a brace list: in `jira {release,x} {operator,y}` the
hook sees the words `release,x` and `operator,y`, which pair 1 does not match,
while the shell expands them to the separate words `release`, `x`, `operator`
and `y`, so a brace list can hide either word from pair 1. And no text rule sees an
operator-chain write made below the shell: the jira stdio MCP server started
from a subagent's Bash, or a direct import of an engine module such as
`dist/release/operator-acts.js`. That one closes only when `operatorFence` can
read the calling agent's id from the Bash tool's start-up environment, which
Claude Code does not set today; the hook is then deleted. Bypass:
`SUBAGENT_RELEASE_OPERATOR_GUARD_DISABLE=1` (launching shell).

It also denies a subagent `chief-target.sh pass-on`: only the main session of the
primary chief hands its registration on. The same plain reads stay allowed.
A direct call of `chief-target.sh` whose command word is not typed out is denied too,
because the hook cannot tell whether it is a `pass-on`.

### `chief-target.sh pass-on` — the chief hands its registration on

`bash scripts/handover/chief-target.sh pass-on --chief <new id> --thread <new thread> --doc <its document> --from <your own chief id>`
puts the new chief's entry in as primary and takes the outgoing chief's own entry
out, in one write. `guard-chief-ctl-role.sh` asks for the primary chief,
proven by its T3 thread, and not with a setting that would choose T3's record or
the list the script reads. `register`, `retire` and `pass-on` must be typed out in
full; a variable, a wildcard or a brace list in a direct call is answered with
"cannot be parsed". The script itself refuses when the registered primary
chief is not the one `--from` names, and checks that T3 shows the new thread
as launched by the primary chief's thread or opened by the operator in T3's web
app, in the primary chief's project (T3's own record), not delegated or forked, not settled,
with a turn that is running, waiting or completed and a latest turn that did not
fail; it reads that one thread's record (`thread-list.sh --record`), for at most
90 seconds. Anything it cannot read is a refusal and nothing is written. A chief
that ended without passing on needs the operator's `register`.

When the list `pass-on` would write is the one under the account's own home
folder, the settings that choose T3's record or program
(`CHIEF_TARGET_THREAD_LIST`, `T3_USERDATA`, `T3_SEND_BIN`, `T3_SEND_PROJECT`,
`T3_ACP_MCP_NODE`, `T3_ACP_MCP_ENTRYPOINT`) are ignored. After a `pass-on`, and
after a `register --primary --mode t3` for this checkout's repository, the script
also sets the thread the line wakes (`row.sh chief`) and the Telegram names
(`chief-route.ts t3-register`, `t3-unregister` for the outgoing chief's). When
the list is the one under the home folder, every `pass-on` and every
`register --mode t3` with a `--doc` also puts that document on record for the
thread (`thread-doc.sh set`), so that the chief is told its path after a
compaction. A failed step is a warning that names the command; the entry
stays written.

### `block-bank-lift-writes.sh` — operator-only weekly budget override

Fires on Bash and on `Edit|Write|MultiEdit|NotebookEdit` (Codex: Bash and the
`apply_patch` envelope). The weekly budget override `~/.himmel/state/usage-lift.json`
relaxes the 7-day subscription usage budget check while it is valid, so raising it is
the operator's call. The hook refuses every agent write to that path —
redirects (`>`, `>>`, `>|`, `&>`, `<>`), `tee`, `cp`/`mv`/`install`/`ln`/`rsync`
as a destination, `dd of=`, `sed -i`, `touch`/`truncate`/`patch`, `-o`/`--output`
options, editors, downloaders and interpreters handed the path, `find -exec`,
`xargs`, and inline interpreter code (`python3 -c`, `perl -e`, `node -e`, a
heredoc script) that names `usage-lift.json` or `usage-lift.sh` —
under every spelling of the path: `~`, `$HOME`, `${HOME}`, `/home/<user>`,
`~user`, relative from `~`, `~/.himmel` or `state/`, `.`/`..` segments, quote
splits, backslashes, `$'…'`, globs, braces, case, symlinks (dangling too) and a
`cd` before a relative name. A whole-directory write into `state/`, `.himmel/`
or `~` is refused when its source could put a lift there (a lift-named, glob or
`$var` source, a `dir/` or `dir/.` contents copy, `-T`, `ln -n`); copying an
unrelated file in passes. It also refuses `usage-lift.sh set` (and the sourced
`_usage_lift_cmd set`) under any launcher: `bash`/`sh`/direct/`source`/`.`,
`env`/`timeout`/`nohup`/`command`/`exec`/`nice`/`sudo`/`xargs`, `-c` bodies,
heredocs into a shell, a computed (`$(…)`, `$var`) subcommand or script word.
Whole-command layer (judge J1874, runs FIRST): a reader can hand the lift
path to a writer that never names it — `cp x $(jq -rn '"…/usage-lift.json"')`,
`echo > "$(ls <lift>)"`, `ls <lift> | xargs cp x`. So when the command text
names `usage-lift.json` or `usage-lift.sh` ANYWHERE — inside `$( )`, backticks,
heredoc bodies and pipelines, after quote removal and `$'…'` decoding — the
command passes only if EVERY clause at every depth (pipeline stages,
substitution bodies, `-c` bodies, `&&`/`||`/`;` lists) is a reader under the
limits below or `bash scripts/lib/usage-lift.sh show|clear` (also direct, the
script word spelled literally, and only the repo's own copy — see the closed gaps
below), AND no redirect writes anywhere but
`/dev/null` (`>`, `>>`, `<>`, `>|`, `&>`, `&>>`; fd dups such as `2>&1` are
fine). `xargs` is not a wrapper here, so any `xargs` clause denies; so does an
assignment to a variable a reader or the loader obeys (`LESS*`, `RIPGREP_*`,
`GREP_*`, `LD_*`, `DYLD_*`, `PATH`, `BASH_ENV`, `ENV`), and `less` with
`-o`/`-O` (attached too), `--log-file` or a `+cmd`. A reader, wrapper
(`env`, `sudo`, `timeout`, …) or `bash` word counts only when it is bare or
exactly `/usr/bin/<name>` / `/bin/<name>`: `/tmp/cat`, `./cat`, `~/bin/less`
or `/tmp/env cat` is whatever was planted there, so it denies (both layers).
A lift-naming command the
tokenizer cannot parse reliably (an unclosed quote or substitution, a
heredoc delimiter whose quote does not close on its line) denies; a quoted
delimiter with a space (`<<'END MARK'`, `<<"E F"`, `<<"E"' F'`) is read as
one word, as bash does. Over-deny is accepted:
`test -f <lift> && echo yes`, `cat <lift> > /tmp/copy`, `set -e; bash
…/usage-lift.sh show`, a heredoc commit message naming the lift, and a
write to any lift-NAMED file (`/tmp/x/usage-lift.json`) all deny; split the
command, or put text in a file. Residual: a lift name obfuscated
by a glob or brace inside a substitution does not trigger this layer.
These gaps are closed:
- **Repo-anchored script.** `usage-lift.sh show|clear` passes only when the
  script word resolves (physically) to `<repo>/scripts/lib/usage-lift.sh` of
  the checkout the hook runs from, or of one of its `.claude/worktrees/*`:
  `scripts/lib/usage-lift.sh` or `./scripts/lib/usage-lift.sh` from that root
  with no `cd` in the command, or an absolute / `~` / `$HOME` path. A planted
  `/tmp/x/usage-lift.sh show`, a relative path from another cwd, or a
  `worktrees/w1/../../..` escape denies. The script itself must be a regular
  file, not a symlink, whose directory resolves physically to that checkout's
  `scripts/lib`: a symlinked `scripts/lib` or `usage-lift.sh` pointing out of
  the checkout denies, as does a path that does not resolve. A symlinked path
  to the checkout itself still passes, since it resolves to the same root.
- **`cp --parents` / `rsync -R` (`--relative`).** These recreate the source's
  path under the destination, so the created path (destination + source,
  rsync's `/./` marking the start) is judged: a glob-spelled
  `.himmel/state/usage-l?ft.json` copied with `--parents` into `~` denies.
- **Split names in inline code.** Interpreter / `sed e` code also matches once
  quotes, `+`, commas, backticks and blanks are dropped, so
  `"usage"+"-"+"lift"+".json"` and `"usa"+"ge-lift.sh"` deny; prose such as
  `"usage-lift show"` does not (the joined form needs a separator before `sh`).
- **Archive extraction.** `tar`/`gtar`/`bsdtar` extracting (`-x`, a bundled or
  old-style `x`, `--extract`, `--get`; not `-O`/`--to-stdout`), `unzip` (not
  `-l`/`-t`/`-v`/`-Z`/`-p`/`-c`) and `cpio -i`/`--extract` deny when the
  destination (`-C`, `-C<dir>`, `--directory[=]`, `-d`, `-d<dir>`, `-D`) is
  HOME, `~/.himmel` or its state dir — a member can be
  `.himmel/state/usage-lift.json`. With no destination option the effective
  cwd counts: the hook's cwd, or — with a directory-changing word in the
  command — unknown, which denies (see Unproven cwd). An option's operand is never read as a
  flag: `tar -xf -O -C ~` names the archive `-O` and still denies (tar
  `-f -C -T -X -b -I` and GNU-only `-H -K -N -V -g -F -L`, the long forms that
  take one, unzip `-d -P -O -I`, cpio `-F -E -H -I -O -D -R -M -C`). A letter
  whose arity differs between GNU tar and bsdtar (plain `tar -s`, `-L`, ...),
  or an unknown long option, makes the next word untrusted as `-O`; a
  destination option spelled as another option's operand judges the cwd and
  every later word.
- **Unproven cwd: relative destinations deny.** The fence does not model the
  cwd through shell control flow (a cd may fail, be skipped, run in a
  subshell or go through CDPATH). The cwd is the hook's own cwd unless a
  directory-changing word appears anywhere in the command — raw text or
  dequoted tokens: `cd`, `pushd`, `popd`, `eval`, `su`, `runuser`, `chroot`,
  `CDPATH`, any `chdir`, `find -execdir`, a `(` or backtick (subshell, `$( )`,
  `<( )`, `$(( ))`), a `{ … }` group, `env`/`sudo` with `-C`/`-i`, or a shell
  running a `-c` string. Then the cwd is unknown for the whole command, and an
  extraction with no destination option, or a RELATIVE (or computed `$VAR`)
  destination of an extraction or of `cp`/`mv`/`install`/`rsync`/`ln`
  (destination, `--parents` path, link source, missing-ancestor check),
  denies. An absolute, `~` or `$HOME` destination is judged exactly as with a
  known cwd, so `cd /x; tar -xf a.tar -C /var/out` is allowed. Remedy (named in
  the deny): use an absolute destination (`tar -C /abs`, `cp … /abs`), or run
  the command on its own without the directory-changing word. Over-deny vs the
  previous per-operator cd modelling, per cwd: p22-samp 66 of 20 601, p22-hot
  28 of 5 602, p22-hist 27 of 4 789, write-fence templates 4 of 771,
  suite-1874 2 of 317, p22-gen 0, corpus 0 — mostly `S=/abs; …; cp x "$S/"`
  (a computed destination) in a command that also has a `$( )`, `(` or cd.
- **Extraction options are allowlisted.** While extracting, any option the
  destination check does not model denies, long or short, bundled letters
  included, so `--one-top-level=DIR`, `--transform`, `-P`/`--absolute-names`,
  `-h`, `-X`, `-N` and abbreviated long names all deny. Allowed: tar `-x -f -C
  -z -j -J -v -o -m -k -p` (dashed, bundled or old-style `xzf`), `--extract`,
  `--get`, `--file`, `--directory`, `--strip-components`, `--gzip`,
  `--gunzip`, `--bzip2`, `--xz`, `--zstd`, `--verbose`, `--no-same-owner`,
  `--no-same-permissions`, `--same-permissions`, `--preserve-permissions`,
  `--touch`, `--keep-old-files`, `--skip-old-files`; unzip `-o -q -n -j -d`.
  Every cpio extraction denies (below). Value options take `--opt=V`, `--opt V`, `-fV` and `-f V`. List mode
  (`tar -t`) is not checked. Over-deny of this and the relative-cd rule vs the
  previous fence: 0 in every recorded corpus (p22-samp 20 601, p22-hot 5 602,
  p22-hist 4 789, write-fence templates 771, p22-gen 605, corpus 514,
  suite-1874 317; both cwds).
- **tar/unzip mode is allowlisted.** tar/gtar/bsdtar and unzip count as
  extracting unless a non-extract mode is PROVEN by a real option word: tar
  `-t -c -r -u -d` (dashed, bundled, or an old-style bundle as argv[1]
  only), the full long names `--list --create --append --update --diff
  --compare`, or `-O`/`--to-stdout`; unzip `-l -t -v -Z -p -c`. A member or
  operand word, a word after a non-option or `--`, and the word after an
  unknown long option never prove a mode, so `tar --extract --file a.tar
  --directory "$HOME" O .himmel` (member `O`) and `tar --ge -f a.tar -C
  "$HOME"` (an abbreviation) deny. An explicit `-x`/`--extract`/`--get`
  keeps the extract reading. Over-deny vs the previous fence: 0 in every
  recorded corpus, both cwds.
- **tar/unzip option variables.** When a command names `TAR_OPTIONS`, `UNZIP`,
  `UNZIPOPT`, `ZIPINFO` or `ZIPINFOOPT` anywhere, every tar/unzip extraction in
  that command denies. That covers a prefix, `export`, `env`,
  `declare`/`typeset`/`local -x`, `readonly`, `printf -v`, `read`, a
  nameref, `+=` and a nested body. A mere mention also denies, such as
  `echo $TAR_OPTIONS; tar -xf …`; that over-deny is accepted. A proven
  non-extract mode still allows. The scan matches the bare, case-sensitive
  name, so the `unzip` command never matches `UNZIP`. It reads the raw text
  and the dequoted tokens, like the directory-word scan, so a quote-split
  name still matches. The value is never parsed. A value inherited from the launching environment is
  out of scope: each Bash call is a fresh shell the hook cannot see.
- **Chained tar `-C`.** tar applies each `-C`/`--directory` relative to the one
  before it, so a relative one is judged as the composed path:
  `tar -xf x -C "$HOME/projects" -C ..` is HOME and denies (also bundled,
  attached and `--directory=` spellings, and a relative first `-C` against the
  cwd). A relative `-C` after a computed one (`-C "$d" -C ..`)
  fails closed. unzip `-d` is last-one-wins and needs no chain.
- **Absolute member names.** An extraction that keeps absolute (or `../`)
  member names writes wherever a member names, whatever the destination, so it
  denies: tar/gtar/bsdtar `-P` (bundled or old-style too), `--absolute-names`,
  `--absolute-paths`; `unzip -:` and `-^`. Every cpio extraction (`-i`/
  `--extract`, and `-p` pass mode) denies whatever its destination: GNU cpio
  keeps absolute and `../` names by default and `--no-absolute-filenames` is
  not modelled (fail closed; extract with tar or unzip instead). Listing
  (`-t`, cpio `--list`), stdout extraction and creation stay allowed. Residuals: `pax`, `7z x` and `bsdcpio` are not in the extractor
  list; symlink-member traversal (a member symlink then a member written through
  it) relies on GNU tar's and bsdtar's default protections, which `-P` is what
  disables.
- **Computed destinations.** An extraction destination that cannot be
  resolved — `-C "$D"`, `--directory="$D"`, `unzip -d "$D"`, `$(…)` or
  backticks — denies; `$HOME` spellings still resolve. A variable assigned a
  literal earlier in the same command is not tracked, so
  `S=/tmp/s; tar -xf a -C $S/x` denies too: spell the literal path.
- **Ancestors of HOME.** Members are relative, so a destination that is a
  strict ancestor of HOME (`/`, `/home`, `~/..`; whole path components, so
  `/ho` is not one; compared lexically and physically) reaches the lift with a
  member such as `home/<user>/.himmel/state/usage-lift.json` and denies: `-C`,
  `--directory`, `unzip -d`, and the extraction cwd (the hook's cwd). A
  destination inside HOME other than HOME, `~/.himmel` or its state
  dir (`-C "$HOME/projects"`) stays allowed.
- **Directory symlinks.** tar `--keep-directory-symlink` (and its `--keep-d…`
  abbreviations) follows a directory symlink inside the destination and
  denies on extraction. Ceiling: a symlink already
  inside an allowed destination is followed by default for a member's
  intermediate path (GNU tar with no directory member, unzip, cpio); unzip and
  cpio have no opt-in flag to deny.
- **Linear scan.** The per-word lowercase fork in the name rule and the
  per-clause basename forks are gone, so a 20k-word command takes well under a
  second instead of a minute (the hook timed out on ~10k words).
Accepted over-deny: a contents copy into bare HOME
(`cp -r dotfiles/ ~/`, `rsync -a dir/ ~/`, `cp * ~/`) still denies — the same
copy can create `.himmel/state/…` from the source tree, and `*` matches
`.himmel` under `dotglob`.
Out of the hook's reach by design, bounded at runtime instead: Write-tool
CONTENT that is itself a script writing the lift, a script FILE that writes
it without being handed its path, variable indirection that never spells the
name, a bind mount, and interpreter tricks that never spell it. Judge J1855b
bounds them where the lift is READ: `usage-preflight.sh`
honours a lift only when it is owner- and mode-checked and well-formed. A
one-window lift also needs a usage cache stamped with the login's account and a
future seven_day `resets_at`; it is bound to the account it was set on and
capped by that `resets_at`, so a forged one buys at most the rest of the
current 7-day window. A standing lift whose `set_by` equals the current user is
the user's opt-out: it ignores its `until`, holds on every account and needs no
usage reading (`set_by` is provenance, not a bound: the same uid can write it).
While it holds, the pre-check, the router and the lane status let a launch go on
without a usable reading; `HIMMEL_FLEET_CAP`, the Fable starts cap (`spare_cap_6h`)
and a lower `LANE_FUNDED_MAX_PCT` do not refuse, and `fleet-manifest.sh` accepts a
target above the cap. A cap of 0 and a fleet's own target still refuse. So a forged standing lift spends to 100 % on
every account the station logs into, not one. An explicit
`CADENCE_USAGE_MAX_PCT` does not refuse either, and one output line says so. The
ceiling that still holds: a last reading of the current account at 100 % refuses
until its reset has passed, however old it is, so no lift spends extra_usage. Remaining hook gaps:
an edited or planted copy of `scripts/lib/usage-lift.sh` inside a
worktree is trusted as the repo's script; and a pure-glob source under a
computed destination (`cp --parents * "$d"`).
Name rule (chief ruling, applied before the rules above on every clause,
nested ones included): a clause with a word naming `usage-lift.json` or
`usage-lift.sh` (not a longer name such as `test-usage-lift.sh`) passes only
when it is `bash scripts/lib/usage-lift.sh show|clear` or the direct
`scripts/lib/usage-lift.sh show|clear` (the repo's own copy, as above), or a
reader: `cat`, `less` without
`-o`/`-O`/`--log-file`/`+cmd`, `head`, `stat`,
`ls`, `file`, `wc`, `test`/`[`, `jq` without `-i`/`--in-place`, `tail` without
`-f`/`-F`/`--follow`, `grep`/`rg` without `--pre`. The command word is
resolved past assignments and the `env`/`sudo`/`doas`/`nice`/`xargs`/`timeout`/
`stdbuf`/`ionice`/`chrt`/`taskset`/`setsid`/`nohup` wrappers, but a wrapper
carrying any option leaves it unknown, so the clause denies. Everything else
naming the lift denies, including `rm`/`mv`/`cp` of the lift, `source`/`.` of
`usage-lift.sh`, `bash -c` bodies, `find -exec`, `echo`, `git grep`, and
commit messages or ticket titles given inline (`git commit -m`, a jira
`--title`). This overrides the ticket's original allowance for such mentions.
The remedy for text is a file: `git commit -F <file>`, a jira `--desc-file`.
Over-deny is accepted: inline interpreter code that only READS the lift, or
edits a file whose text names `usage-lift.sh`, is refused too (use
`cat`/`jq`, or the Edit tool). The deny
names the remedy — the operator runs `! bash scripts/lib/usage-lift.sh set ...`
— and there is deliberately no env bypass. A must-run chain member in
`run-hook-with-bash.js`. Fails CLOSED on missing `jq`, malformed JSON or a
tokenizer error.

### `guard-pr-check-literal.sh` — relative `scripts/cr/` gate spellings

Every worker profile allow-lists `bash scripts/cr/pr-check-context.sh` and
`bash scripts/cr/pr-check-env.sh CR_CLAUDE_AGENTS`,
plus relative literals for thirteen more `scripts/cr/` gate scripts
(`review-round`, `cr-scores`, `clear-cr-marker`, `write-verdicts`, ... — the
hook's `TARGETS` list, which its suite checks against every
`Bash(bash scripts/cr/…` allow row). From a worker's worktree such a literal runs
the BRANCH's copy. The permission matcher is a prefix match, so the rule also
covers other spellings that run the same relative file: extra arguments, `./`,
`//`, `..`, quotes, `sh`/`source`/`.`, wrappers such as `env` or `timeout`, a
compound command, a glob or a brace. The hook permits running the checkout's
own copy only when three conditions hold:

- the cwd's git-common-dir is `$HIMMEL_REPO/.git` (the himmel lane);
- the cwd is the worktree root;
- the working-tree bytes and file modes of the guarded files equal the
  `HIMMEL_REPO` anchor's own working tree. For `pr-check-context.sh` and
  `pr-check-env.sh` that is all of `scripts/cr/`, plus
  `scripts/guardrails/lib.sh` and `scripts/lib/load-dotenv.sh`. For every
  other target it is only the entry script and `scripts/cr/anchor-handoff.sh`:
  each of those entry scripts sources the hand-off as its first
  statement, so an entry byte-equal to the anchor's re-execs the anchor's copy,
  and every library it loads comes from the anchor. A branch that deletes the
  hand-off line changes the entry's bytes and is denied. A worker that edits one
  gate script loses only that script's relative spelling, not all of them. The
  hand-off reads `HIMMEL_REPO` from the environment, as the hook does.

`review-round.sh` (every verb), `panel-first-pass.sh` and `clear-review-marker.sh`
also refuse a branch other than the one checked out in cwd, and a detached
HEAD: they write shared per-branch state, and a relative run is auto-allowed
from any worker's worktree.

**What fires it.** The hook classifies by the script a command runs, not by its
text. It strips quotes and backslashes and splits the command into simple
commands. A simple command counts when its command word runs a file (a shell,
`source`, `.`, `eval`, or a path) and one of its words ends, after dropping
`.` segments and repeated `/`, in a relative target script, or is a glob, brace or `$var` that could. Whether anything runs is a presence test over every word,
not a walk of positions: a shell, `source`, `.`, `eval`, a wrapper, `-exec` or
`-ok` anywhere in the command counts, so a redirect in front
(`2>&1 bash …`) or `find … -exec bash … {} +` is seen. A glob whose directory
is a literal path other than `scripts/cr` (`scripts/hooks/*.sh`, `docs/*`,
`./node_modules/*`) is not a candidate while no `cd` is present, and a bare `*`
or `{}` is not one while nothing that could run it is present.
Mentions (`grep`, `cat`, `git diff`, the test suites) are a no-op.
Before the quote-strip, one simple command (no substitution, heredoc, `$'…'`
or comment) has its provably inert quoted words dropped from the text these
checks read: a quoted word with no live `$`, glob or redirect,
on a command with no `VAR=` prefix, that is an argument of
`echo`/`printf`/`grep`/`egrep`/`fgrep`/`jq`/`cat`/`head`/`tail`/`wc`, a sed
script the shared tokenizer verified, or an argument after an unquoted `.sh`
target whose bytes this hook already checks. The tokenizer is the one
`block-edit-live-settings.sh` uses (see that section); it reads `2>&1` as a
redirect, never a separator. Absolute paths, including the
anchor's, are a no-op too: no allow rule matches them, and the runbook's
adopter lane depends on them. (A consequence: a settings allow rule spelled
`bash "$HIMMEL_REPO/scripts/cr/<script>"` is dead. This hook denies the
`$`-bearing word before the allow list is consulted, so an allow rule has to
name a spelling this hook lets through, never a variable one.) A candidate that does not resolve to exactly
`scripts/cr/<script>` from the cwd (a glob, a variable, any `..`, which the
kernel resolves after following symlinks), or a command that changes directory
(`cd`, `pushd`, `env -C`), denies outright: the conditions
are checked in the cwd, so they prove nothing about another copy. So does a
candidate inside a compound command, behind a wrapper (`env`, `timeout`,
`xargs`, ...) or after a `VAR=` prefix: another command in the same call can
rewrite the checked bytes before the script runs (`cp x
scripts/cr/pr-check-context.sh; bash …`), a wrapper's operands can hide the
word it runs, and `BASH_ENV=` runs a file first. A glob or brace list is
matched against the guarded names, in any case, so `scripts/c[r]/pr-chec[k]-context.sh`
counts too. Any word naming a path through `cr/` (any case) that the shell
rewrites before it runs (a `$` expansion, a `$( )` or backtick substitution, a
glob, a brace list, a `~`) denies. So does a relative one with an uppercase
letter, which a case-insensitive filesystem folds. `busybox` and `toybox`
count as shells. The
canonical anchored fence is exempt only in its exact shape; only its echo text
may vary. Classification uses bash builtins only, so a missing tool cannot turn
it into a no-op. Text classification has limits.

**Nested `env -S`.** The `env -S` split-string test also reads
inside a nested shell body. A `bash -c '…'` (or `sh`, `zsh`, `dash`, `ksh`,
`mksh`) body or the words after `eval` are one quoted word to the outer scan, so
an `env -S '… \c'` inside them was no word of it. Each such body is joined and run
through the same test, recursively, so `bash -c "env -S 'bash scripts/cr/… \c'"`
denies like the unnested form. `su -c`, `script -c`, `watch` and a body held in
a variable or read from stdin are not re-read.

**Write-channel backstop.** Before any of the above,
the hook reads the raw text. The inert drop and the here-string reader exemption
both let text that names a target pass as data. That text can
leave its reader only through a write: a redirect into a file, or `tee`'s file
operands. Whatever later runs the file cannot be enumerated. It may be a shell,
`command -p source`, `$(cat F)`, `xargs`, `awk '{system($0)}'`, or `chmod +x F;
F`, or a later tool call that never names a target, such as a write into
`~/.bashrc`. So the backstop denies the channel, not the executor. A command whose
dequoted text names a target denies if any of these holds:

- it contains `<<<`;
- it contains a `tee` word, in the raw text or after dequoting;
- it shadows a reader with a function or alias;
- a `>` is left after removing the only provably inert redirects. Those are fd
  dups (`2>&1`, `>&2`, `N>&-`) and a redirect to exactly `/dev/null`
  (`>/dev/null`, `2>/dev/null`, `&>/dev/null`, with or without a space).
  `>/dev/nullx`, `>/dev/stdout`, `>/dev/fd/3`, `>/proc/self/fd/1` and `>>/dev/null`
  all deny.

The rule has no allowed-literal carve-out and no executor list. Every allowed
spelling carries no channel by construction, and the canonical fence's only
redirect is `>&2`. A `>` inside quoted text counts too. So a commit message, PR
body or `append-results.sh` bullet that names a guarded script and has an ASCII
arrow `->` denies. The remedy is to write the text with the Write tool and pass
the file (`-F`, `--body-file`, `--comment-file`), or to use `→` / `to`.
`append-results.sh` takes its text as an argument only, so a Results bullet
never contains `>`. Heredocs are not a channel here, because the main path
judges their body as raw text. The residuals are a file written by the
Write/Edit tools (this is a Bash matcher) and text that never spells a target.
Running either matches no allow rule,
so the classifier decides. One git exception: a single git command with no
quotes, substitution or heredoc, with no word starting with `-`, whose words
are pathspec-only and that redirects into a file not named like a target
(`git show HEAD:<target> > /tmp/x`), is allowed: it writes only git's own
output. Options are refused because `--format`/`--pretty` (`%xNN`),
`--src-prefix`, `--dst-prefix` and `--line-prefix` put command bytes into
that output.

**Command position and the dispatcher.** Before the text scan,
a command whose every command word provably runs no gate directly is allowed:
an inert reader, an inert `sed`, a pathspec-only `git`, `echo`, `printf`
without `-v`, `cd`, or
`bash` running `scripts/handover/chief-kit/himmel-gate.sh` by its exact
anchored spelling (`bash "$HIMMEL_REPO/…/himmel-gate.sh" <name> <args>`, with
`HIMMEL_REPO` absolute and every other `HIMMEL_REPO` reference refused). Such a
command has no `VAR=` word, no substitution, `$'…'` or comment, no write
redirect other than an fd dup or `/dev/null`, and a live `$` only as a plain
`$NAME` reference. From a dispatcher run on, segments join only by `&&` or
`|`, never `;`, `||`, `&` or a newline, and a pipe straight after the
dispatcher needs a lone `--help` (an fd dup such as `1>&2` hides the pipe from
the dispatcher's own check). So a target named in a commit message, `git grep`, `sed -n`
or a `cat` heredoc no longer denies. A `python` command is not on that list:
it goes to the text scan unchanged, and its body parse is left to the shared Bash AST parse. The dispatcher runs a registered
gate or ledger writer by name from the anchor. Before the exec it refuses an
unknown name, a relative `HIMMEL_REPO`, an anchor off `refs/heads/main` or
whose copy of the script, the dispatcher or `anchor-handoff.sh` differs from
main's committed bytes, and so for what the script runs or sources (all of
`scripts/cr/`, `scripts/guardrails/lib.sh` and `scripts/lib/load-dotenv.sh`
for `pr-check-context` / `pr-check-env`; `go-gate.sh` and `handover-path.sh`
for `go`, the set the guard holds them to), and a piped stdout (a lone `--help` is exempt).

**Why the anchor, not a ref.** The compare base is the anchor's working-tree
bytes, never `refs/remotes/origin/main`. Refs live in the common git dir, which
a worker can write (`git update-ref`), so a ref-based base could be moved onto the
edit. The anchor is the primary checkout, which `block-edit-on-main` keeps workers
from editing. A git write can still reach its working tree (`git -C <primary>
checkout <branch> -- <path>`, a detached HEAD), so the anchor must be on
`refs/heads/main` and its guarded paths must equal main's committed tree
(`git ls-tree`, which runs no filter). The check runs at match time only, so a
swap between the check and the exec is not covered. Trade-off: a primary lagging behind main, or ahead of the branch's
base, differs from a clean branch, so the hook denies and the anchored fence is
the remedy. That is the safe direction.

The compare runs file by file on `<mode> <blob-id> <path>` lines from
`git hash-object --no-filters`, so no clean filter, index flag or replace ref
can hide an edit. Untracked files, symlinks, other non-regular files and names
with control characters all refuse.

When the conditions all hold, the hook exits 0 silently and the permission rules
decide as before. It never emits an allow of its own, so it can only narrow.
When any condition fails, or cannot be evaluated (no cwd, unset `HIMMEL_REPO`, a
missing tool on `PATH`, an unreadable anchor, or malformed stdin), it refuses and
prints the canonical anchored fence as the remedy. It is a member of
`MUST_RUN_CHAIN_MEMBERS` in `run-hook-with-bash.js`, so a starved chain denies
instead of skipping it.

It sources and execs nothing from the checkout under review. Its git calls ignore
inherited `GIT_*` variables and switch off fsmonitor and replace refs
(`--no-replace-objects`). Fails CLOSED. There is no bypass variable, because the
canonical fence is always available and is the remedy.

### `block-rogue-claude-schedule.sh` — raw scheduler-arm guard

Fires on Bash/PowerShell. Refuses a tool call that registers an OS scheduler
job which launches claude **without** routing through the sanctioned scheduled-launch
tools (`pipeline-cadence.sh`, `schedule-resume.sh`). Blocks
when the command BOTH (a) registers a job — `schtasks /create`,
`Register-ScheduledTask`/`Register-ScheduledJob`, a `crontab` write, or
`at <timespec>` — AND (b)
launches the claude executable (`claude.exe`/`.cmd`, a `/claude` or
`\claude` binary path, or a bare `claude "<prompt>"`). Bypass:
`ROGUE_SCHEDULE_OK=1`.

Why: a hand-rolled `schtasks /create … /tr <bat>` whose `.bat` is just
`"claude.exe" "load <handover> …"` (no `cd /d`, no Start In) fires with the
scheduler's default cwd `C:\Windows\System32`, so the relaunch runs OUTSIDE the
repo — a stray `~/.claude/projects/C--Windows-System32` project gets registered,
`block-edit-on-main` can't find `.git`, relative handover paths break, and the
autonomous run is wasted. For a one-off later run, have the session schedule a
T3 Code task instead.

**Known limitation (accepted):** only catches a rogue scheduled launch that writes the
launcher AND registers it in ONE tool call (the System32-cwd incident shape). A
split across two calls — write the `.bat` in call 1, `schtasks /create
/tr that.bat` in call 2 — carries no `claude` token on the register call and
is not caught. Targets the accidental shape, not a determined bypass.

### `block-chokepoint-env-prefix.sh` — sanctioned-script env-prefix guard

Fires on Bash/PowerShell. Denies a per-call env-prefixed invocation of a
REGISTERED sanctioned script (`scripts/chokepoints.json` — one registry,
one reader) when the assignment names one of THAT script's own
registered seam variables (test seams / opt-ins, e.g.
`STOP_WORKER_BRIDGE_ROOT_OVERRIDE` on `stop-worker.sh`, `ARMAUTOMERGE` on
`merge-on-green.sh`). The native permission matcher bails on `VAR=` shapes,
so `VAR=x bash scripts/handover/merge-on-green.sh` cannot match
the sanctioned script's own standing allow-rule and falls through to classifier
judgment instead — this guard gives that class a structural home. The
scanner positionally SIMULATES the argv each interpreter in the chain
(shell, `env`, `env -S`) really produces, deriving `env`'s option handling
from its actual option grammar rather than an enumerated spelling list
(six review rounds closed the option-grammar and empty-word gaps that
kept reopening this predicate as a class), so a sanctioned script is recognized
ONLY when its registered path is the invoked-program token of a command
segment, and a seam assignment counts ONLY as a leading assignment of that
SAME segment. Fails OPEN on anything unresolvable (missing `jq`,
missing/malformed registry, an internal error) — a belt around sanctioned scripts
whose bare invocations are already governed by allow-rules + the classifier,
never a general env-var ban. Also denies clearing a registered seam with no
assignment word: `env -u NAME`/`--unset NAME`/`--unset=NAME` (same segment,
via `env`'s option grammar) and, cross-segment by design, an in-shell `unset
NAME` or `export -n NAME` anywhere earlier in the payload — carried forward
to every LATER segment only, never denying the invoked-program token itself.
The same cross-segment carry covers a plain or exported
ASSIGNMENT with no `unset`/`export -n`/`env -u` in sight: an earlier segment
consumed entirely as leading assignment words (`SEAM=0;`, `SEAM=;`, two such
words in a row) folds those names forward exactly like `unset`, and `export
NAME[=val]` folds unconditionally regardless of `-n` — no value inspection,
so `export SEAM=1` (re-arming) denies too, a documented over-deny in the
arming direction. That cross-segment carry is SCOPED to the
`( … )` subshell it was learned in: a clear at paren-depth ≥1 drops back out
when its matching `)` closes, so `(unset SEAM); bash
scripts/handover/merge-on-green.sh` still allows, while any unresolved paren
(unmatched `)`, an unclosed subshell, a `{ … }` group, or a `bash -c`/`eval`
string) stays fail-closed at depth 0 exactly like today. A `(`
opens a real (scoping) subshell ONLY when it stands at COMMAND POSITION — the
first token of a command; every other paren shape is opaque and never changes
depth: arithmetic `(( … ))`, command/process substitution `$( … )`/`<( … )`,
an array-assignment `NAME=( … )`, and `[[ ( ) ]]` / `case … in (x)` grouping
parens (each opaque for the mundane reason that a word already consumed command
position before the paren), plus any paren nested inside an already-opaque one.
Legacy `$[ … ]` arithmetic is consumed as one opaque, bracket-balanced span, so
a `;`/`&`/`|`/newline inside it neither splits a segment nor lets the following
`(` read as a real subshell — the `$[1 +<newline>(SEAM=0)]` shape `main` denies was
briefly allowed by an early paren-depth build (worker N45).
Opaque for SCOPING is not opaque for SCANNING: `segment_cmd`
lifts every `(( … ))` / `$(( … ))` body out whole (`arith_body`, paren-balanced
to the closing `))`, also inside a double-quoted string) and emits it as its own
tagged segment, which `scan_segment` folds (`arith_fold`) into the same
`UNSET_NAMES` accumulator `let`/`declare` use — so the spaced
`(( HIMMEL_CONSOLE_LEG = 0 ))`, `+=`/`-=`/`<<=` and the other compound
operators, prefix/postfix `++`/`--`, an array element `SEAM[0]=0`, a
comma-joined `(( a = 1, SEAM = 0 ))`, a ternary arm and a `$(( … ))` used as a
statement, argument or assignment-word value all deny, exactly as real bash
assigns the seam in the current shell. Two ordering/nesting rules came out of
CodeRabbit's round on PR #853: the tagged body is emitted BEFORE the segment
that holds the call, because bash expands `$(( … ))` in a word before it execs
the command (`bash <chokepoint> $(( SEAM = 0 ))` leaked while
`echo $(( SEAM = 0 )); bash <chokepoint>` did not — the earlier rows all put
the call in a later segment), and a subscript may nest, so `arith_fold` scans
`SEAM[a[b]] = 0` with a bracket-depth counter and folds the inside of every
subscript as arithmetic in its own right (`x[ SEAM = 0 ] = 1`). The legacy
`$[ … ]` fold likewise reaches the call in its own segment. `${SEAM:=0}` /
`${SEAM=0}` do NOT leak — they assign only an unset (or, for `:=`, empty)
variable and an armed seam is set — which the oracle pins as `noleak` rows. The
fold names ASSIGNMENT forms only:
comparisons and reads — `(( SEAM == 0 ))`, `>`, `>=`, `<=`, `!=`, `$(( SEAM + 1 ))`
— and assignments to a non-seam name (or one that merely shares a prefix,
`HIMMEL_CONSOLE_LEG_X`) still allow, and a clear inside a real closed subshell
`( (( SEAM = 0 )) ); …` still allows through #643's positive rule. Known
residual: quotes inside an arithmetic body are not
modelled, so a `)` inside a quoted string there mis-balances. Each spelling is
pinned by a real-bash leak oracle in the suite (a stub sanctioned script prints the four
merge-on-green seams; a `leak` row must change one, a `noleak` row must leave
all four intact). Telling
those shapes apart via a blacklist ("any `((`/`$(`/backtick ANYWHERE disables
scoping for the whole call") was tried and abandoned across rounds 1-2 — each
found the next false ALLOW at the next nesting shape. The positive
command-position rule replaced it: anything the tracker does not positively
recognise as a real subshell folds forward to `main`'s un-scoped deny, so a
subshell-scoped clear that shares a payload with an unrelated `$(...)` elsewhere
now allows precisely instead of over-denying. The `eval`/`bash -c` recursion target (the re-parsed
operand string) forces this same no-scope override unconditionally,
regardless of what that string itself contains — a paren-scoped clear and
its sanctioned-script call both living inside one `-c`/`eval` string (no `((`/`$(`/
backtick of its own) is exactly a "`bash -c`/`eval` string" per the rule
above and must never be modeled, even though the recursed substring alone
would otherwise look like plain balanced parens (CodeRabbit, PR #643 @
5ce5bbed). Known residual (accepted, unchanged posture):
deliberately case-varied paths/vars, a path assembled from
shell variables, PowerShell-native `$env:` syntax, `sudo`/`xargs`/`find
-exec` wrappers, and string reconstruction deeper than the bounded
`eval`/`bash -c` recursion. Bypass: `ENV_PREFIX_GUARD_OK=1` (launching
shell, session-sticky).

**Text layer for detached and non-Linux launches.** The
in-session seam guard (`scripts/lib/chokepoint-seam-guard.sh`)
only sees calls under a claude ancestor on Linux; `setsid -f`, `at`, a
pure-bash double-fork, `systemd-run --user`, cron and non-Linux hosts bypass
it. The hook therefore adds a parse-free, deny-leaning scan of the raw command
(`raw_obfuscated`, plus two arms in `raw_mention`): (1) a seam write
(`NAME=`, `export`/`env`/`read`/`printf -v`/`declare`/...) beside a `scripts/`
path word carrying ANY glob/brace/`$var` character after `scripts/` (no prefix
compare or registry resolution: every quote- or escape-split spelling mis-resolved
it, so an unrelated `scripts/hooks/*.sh` beside a write verb also denies, an
accepted over-deny; `ls scripts/*.sh` with no write token is allowed), any
word containing `scripts/` (relative, `./` or absolute) spelled with a `/.` or `//` segment (no
normaliser: `scripts/lanes/../lanes/stop-w*.sh` denies), or an
ANSI-C `$'` word naming a path or carrying any backslash escape other than the
plain whitespace/quote ones (`\n \t \r \\ \' \" \a \b \f \v`; an allowlist, so
`\x \u \U \c \e` and octal all count; a bare `$'\t'` is allowed), is denied (any
clearing token of arm (3) below anywhere in the command also counts as the
write here, with no verb anchoring; a seam `NAME=` passed as the value of a
`--long-option` with no env-like word before it, e.g. `ledger-append.sh amend
--set k=v`, is an argument and not a write here); (2) `BASH_ENV`, `BASH_FUNC_*`, `SHELLOPTS`, `BASHOPTS` or `extdebug`
beside a sanctioned-script word is denied; (3) CLEARING a seam or
`HIMMEL_CONSOLE_LEG` (ANY `unset` whatever its argument, any `export -n`,
`declare|typeset|local +x`, `exec -<opt>`, `${!`, and any standalone
`-u*`/`-i*`/`--u*`/`--i*`/bare `-` token in env position (the
token follows an env-like word, `env`, a `$var`/brace word or a glob that
matches `env`, with only option and `NAME=val` words between, in the same
simple command; the relief is an ALLOWLIST (`relief_off`): it runs only when
the whole command is plain words (`[A-Za-z0-9_./=:@%+,-]+`) joined by spaces or
tabs, its first non-assignment word is a bare read-only program (`grep diff ls
cat head tail wc stat file cut uniq cmp basename dirname realpath readlink echo
printf`) and no word is `env` in any case; any quote, backslash, `$`, backtick, redirection, separator, paren,
brace, glob metachar or newline takes the old plain whole-text match, so the
relief never loosens the old deny (a glob-path `grep -i … scripts/hooks/*.sh`
therefore still denies); `grep -i`, `sed -i`, `diff -u`, `ls -i`, `sort -u` and a
`--id N` flag are not env-clearing), so
`env -u NAME`/`-uNAME`/`-iu`/`$x-uNAME`/a globbed `en?` with a long option
all deny) beside a
sanctioned-script word is denied — this reverses the old "clear-and-prove" allow and
over-denies subshell-scoped clears (the raw scan cannot model scope). The lib
also fails closed (exit 96) on Linux when `/proc` is unreadable or is not a
real procfs mount (`stat -f -c %T /proc` must be `proc`; a fake view via
`unshare -rm` + tmpfs is refused); genuine non-Linux stays hook-only.
Deliberate over-deny: `quiet-run.sh ... -- env -u X bash test` and a
worker-launch argv whose brief text mentions `env -u` or `extdebug` deny beside
a sanctioned-script word; put the control in a script file and run that instead. Residuals: an obfuscated seam NAME beside a LITERAL
sanctioned-script path (`export "$n=1"`), a program word that hides both its
`scripts/` anchor and its glob, and S2/S4.

**Suite concurrency budget.** Test suites share a machine-wide
semaphore (`scripts/lib/suite-semaphore.sh`): `HIMMEL_SUITE_SLOTS` slots
(default 3) under `~/.himmel/state/suite-semaphore`, one path per user whatever the `TMPDIR`. While copies of
himmel from before that move still run, a run also takes the same slot in the older
`/tmp/himmel-suite-semaphore-<uid>.d` and holds both until it ends, so old and new copies share one budget. Only the two
sanctioned scripts take a slot — `bash scripts/quiet-run.sh suite -- <cmd>` (any
of this worktree's suite runners; a directory option aimed outside the worktree
is refused with the direct form) and `scripts/ci/run-shell-tests.sh` (once
per sweep). A busy budget
exits **75**, naming each holder's pid, label and age, plus the retry shape
`SUITE_LOCK_WAIT=60 bash scripts/quiet-run.sh suite -- <cmd>`
(`SUITE_LOCK_WAIT=<seconds>` waits for a slot). A slot is reclaimed when its
owner is gone, its pid names another process (start-time identity), or it
passed `HIMMEL_SUITE_SLOT_TTL` (default 14400 s). Nested suites re-enter via
`HIMMEL_SUITE_SLOT_HELD`, honoured only when the recorded owner is a live
ancestor. The semaphore knobs are registered seams on this hook (a per-call
`HIMMEL_SUITE_SLOTS=`/`HIMMEL_SUITE_SLOT_HELD=` prefix is denied;
`SUITE_LOCK_WAIT=` is not a seam). There is no invoked-program-level deny of a
bare `bun test`/`node --test`/`test-*.sh` run outside the sanctioned script — an
earlier version of this hook added one and it false-denied ordinary heredoc
body text (commit messages, PR bodies) that merely mentioned a suite name;
that mechanism was removed. Bypassing the budget
entirely (`timeout`/`xargs`/`find -exec` wrappers, `$var` paths, `bun run
test`/`npm test`, or simply not routing through quiet-run) is untouched by
this hook, an accepted residual.

### `block-t3code-unwatch-open-pr.sh` — no unwatch while the PR is open

Fires on direct and wrapped `unwatch_pull_request` calls. T3 Code's wake text
pairs "all required checks passed" with "call unwatch_pull_request first"; an
agent followed it on an OPEN, `mergeStateStatus=BLOCKED` PR with no review
decision, nothing watched the PR afterwards, and the operator re-armed the watch
by hand. The hook reads the live PR (`gh pr view <n> [--repo o/r] --json
state,mergeStateStatus,reviewDecision`). It looks first for a GitHub PR URL in
`url`, `pullRequest`, `pr` or `pullRequestUrl`, then for a number with an optional
repository, then for a PR URL in free text. It ignores `toolSummary` and wrapper
metadata. It denies (exit 2) while `state=OPEN` and prints the state,
`mergeStateStatus`, `reviewDecision` and the override. MERGED and CLOSED allow
silently. Fails OPEN with a loud stderr `WARNING` when the PR cannot be resolved
or read (no `jq`, bad JSON, `gh` error or unparseable output): a workflow nudge,
never a trap the agent cannot leave. Override for an operator-directed stop:
`T3CODE_UNWATCH_OK=1` (launching shell, session-sticky); the allow is printed to
stderr only (no file ledger). Wired in
`EXPECTED_SCRIPT_ORDER` (`wire-hook-bash.mjs`) and the `.claude/settings.json`
PreToolUse stanza for matcher `mcp__t3-code__unwatch_pull_request|mcp__t3-code__tool_call`.

### `guard-t3-thread-tools.sh` — T3 instances and chief titles stay operator choices

Fires on every T3 Code MCP tool (matcher `mcp__t3-code__.*`); any other tool
exits at once. Claude and Antigravity (after its adapter) send `mcp__t3-code__`;
Codex sends `mcp__t3_code__` and `mcp__t3_code_direct__` through its `mcp__.*`
chain, and the guard judges all three prefixes alike. Each T3 provider instance carries its own environment variables,
so the operator can make an instance that carries a himmel off switch and pick
it in the T3 UI. The T3 tools also let an agent pick the instance of a new or
existing thread, and a T3 thread title ending in `-chief` or `-console` is the
name `scripts/lib/session-name.sh` trusts as a chief. T3 also gives every
session its own pull-request tools, which skip himmel's shell-route gates. Six
rules, each a deny (exit 2): instances (with its own-settings, harness-registry
and narrowing parts), messages to old threads, chief titles,
`non-fresh-bound-interval`, `t3-pr-route` and `bad-tool-call`:

- **`tool_call` wrapper, every harness (`bad-tool-call`).** An agent can call a
  deferred T3 tool as `<prefix>tool_call` with `tool_input` `{"name": "<tool>",
  "arguments": {...}}`. The guard reads the real tool from `tool_input.name` and
  judges it with `tool_input.arguments` exactly as a direct call to that tool, so
  the read-only exemptions, the verified chief's `t3_thread_send` allow and the
  instance, title and `t3-pr-route` rules all apply to a wrapped call as to a
  direct one. A wrapper key other than `name` and `arguments` is judged too, as
  part of the input. A `tool_call` whose `name` is missing, not a string, not a
  known T3 tool (the list in the hook; `tool_call` itself is not in it) or not
  made of `[a-z0-9_]`, or whose `arguments` is present (an absent or `null` one counts as `{}`) and not a plain object (one holding a `_wrapper` key included), denies
  under `bad-tool-call`. Denies, never allows, on anything it cannot read.
  The wrapper is read by `scripts/hooks/lib/t3-tool-call.sh`, which the guards
  source only on a wrapped call. The same rule holds in Claude, Codex and
  Antigravity (S2 raw and S3 lazy `call_mcp_tool`). Four guards read the wrapped
  name: `guard-t3-thread-tools.sh`, `guard-t3-route.sh`,
  `block-t3code-unwatch-open-pr.sh` and `mcp-policy.sh`. An unreadable wrapper
  or a missing lib denies in thread-tools and the route guard (`ROUTE_GUARD_OK`
  does not lift that deny); the unwatch guard and `mcp-policy.sh` defer to
  thread-tools. Direct and non-T3 calls never load the lib. A launch sent through
  the wrapper may carry only `name`, `arguments` and a string `toolSummary`
  (Antigravity's note on every call); any other wrapper-level key denies. Put
  every launch field inside `arguments`.

- **Instances.** Every value under a key named `instanceId` or
  `providerInstanceId` (case and `_` ignored) anywhere in `tool_input` is judged,
  the calling thread's inside `delegatedFrom` included. Any instance is allowed,
  from any provider to any provider, except a **bypass instance**: an entry under
  `.providerInstances` in T3's settings file whose `env` / `environment` (on the
  instance or its `config`) names a `*_OK` or `*BYPASS*` variable (any case) or a
  flag in `scripts/himmelctl/lib/bypass-flags.json`, that is malformed (a
  non-object entry or `config`, an environment entry without a string name,
  non-string `launchArgs`), or whose `launchArgs` carry `--dangerously-skip-permissions` or
  `bypassPermissions`. A hook bypass is granted per session, by the operator
  choosing that instance in the T3 UI, never to every thread T3 starts. An id
  with no entry (a T3 built-in such as `claudeAgent` or `codex`) carries no
  variables, so this rule allows it. If the settings file or the registry is missing,
  unreadable or malformed, every instance id is denied, since the guard cannot
  tell. A null value counts as absent; any other non-string value denies.
- **Own settings.** A Claude instance (driver `claudeAgent`, or no driver and an
  id of `claudeAgent` or `claudeAgent_*`) is denied, rule `own-settings-instance`,
  unless each of its `launchArgs` and `config.launchArgs` is empty or exactly the
  line `scripts/t3/provider-instances.sh` writes: `--settings <D>/<h>/<n>.json`,
  optionally followed by `--mcp-config <D>/mcp-<h2>/<n2>.mcp.json --strict-mcp-config`.
  Inline settings JSON, a hand-pointed file, an extra flag or a file outside `<D>`
  denies. `<D>` is `${HIMMEL_PROFILE_SETTINGS_DIR:-$HOME/.himmel/launch-profiles}`,
  matched as a string prefix and usable only when canonical (absolute,
  `[A-Za-z0-9._/-]`, no `//`, no trailing `/`, no `.` or `..` segment). For each
  named id the files must be readable regular files whose sha256 starts with
  their `<h>` / `<h2>`, so a file edited in place denies. A non-canonical `<D>`
  or no sha256 tool denies under `own-settings-unverifiable`. A file named
  `maintainer-hooks` or `maintainer-billed` (any case) makes the instance a
  maintainer instance, whatever its id. A refusal line prints a value only when
  it is a path, never inline JSON, a file's content or a flag's value.
- **Harness registry.** `scripts/harnesses/<id>.json` describes one coding
  harness each, loaded by `scripts/harnesses/registry.jq`. The hook does not
  judge a descriptor's completeness: a launch onto any driver, with a complete
  descriptor, an incomplete one or none, is allowed. A malformed descriptor, or a missing one for a harness listed in
  `harness.schema.json`, denies every instance id. A launch that names no
  instance is not judged. A new harness joins by adding a descriptor and an
  adapter.
- **Optional narrowing.** `.t3.instance_narrow` in `~/.himmel/config.json`, an
  array of strings, limits the allowed ids further; it never lets a bypass
  instance through. An absent file or key narrows nothing; a malformed file, a
  non-array key or a symlinked file or `~/.himmel` denies every instance id.
  The older `.t3.instance_allowlist` is not read: it was written as a widening
  list, and reading it as a narrowing one would keep blocking other providers.
  `block-himmel-config-writes.sh` refuses agent writes to that file.
  `scripts/t3/provider-instances.sh` prints the profile ids an operator who
  narrows would add (`docs/internals/t3-provider-instances.md`).
- **Messages to old threads (`old-thread-*`).** `t3_thread_send` and
  `t3_thread_send_attachments`, with any `mode` or none, are denied when the thread
  is archived or deleted (`old-thread-archived`); when it has more than 20 waiting
  messages and `mode` is not `steer` (`old-thread-queue-full`); when it belongs to an
  earlier epoch and is not working (`old-thread-epoch`); or when it is not working,
  its last turn ended more than 60 minutes ago and it holds no role
  (`old-thread-dormant`). The epoch and the chief come from `chief-target.json`. A
  role is held by the chief and by a top-level thread whose title begins with the
  present epoch, such as `E18 Docs`; of two with the same words before the colon the
  later one holds it. The sender's own helpers and the threads above it are never old.
  The deny names the thread to write to instead. A line `REASON: <why>` with at least
  ten characters, not quoted and before any code block, lets the message through. Each deny
  and each message let through by a reason is one line of kind `old-thread` in
  `guard-refusals.jsonl`. These rules save allowance and guard nothing, so what cannot
  be read lets the message through. Messages sent with `scripts/t3/t3-send.sh` and
  schedules are not judged. Threads on a linked computer are not judged by these rules.
- **Titles.** A string under a key named `title` anywhere in `tool_input` whose
  trimmed value ends in `-chief` or `-console` (any case) denies. A title inside
  a `delegatedFrom` object names the calling thread and is not judged.
- **`non-fresh-bound-interval`.** A `schedule_task` that creates an interval
  schedule bound to the calling thread without a fresh session denies, and the
  deny prints the fresh-session form ([T3 tool call rules](t3-tool-call-rules.md)).
- **`t3-pr-route`.** `pull_request_create`, `pull_request_review` and
  `pull_request_merge` deny on all three prefixes, whatever `tool_input` holds,
  before any input is walked. The review marker, the chief's GO, the
  trust-path GO and `merge-on-green.sh` sit on the shell route, which a T3 tool
  call skips, so the deny names that route: `worker-pr-open.sh` or `gh pr create`
  then `link_pull_request`, `gh pr review`, and for a merge the worker's READY to
  its chief or the chief's `bash scripts/handover/merge-on-green.sh <pr> --go
  <GO file>` from the worktree root. The refusal row's title is the tool name.
  Section "Pull-request tools" of the [T3 tool call rules](t3-tool-call-rules.md#pull-request-tools)
  has the route and its limits.

The two files these rules protect have their own fence in
`block-edit-live-settings.sh` (same `EDIT_LIVE_SETTINGS_OK` bypass; reads stay
allowed). T3's settings file, `${T3CODE_HOME:-$HOME/.t3}/userdata/settings.json`,
holds the instances and their variables: a file-tool or Bash write to it is
refused from any cwd, and so is a write verb whose destination is T3's home or
`userdata` directory itself. The one agent-run writer of that file is
`bash scripts/himmel-update.sh --only t3_providers` (also the last advisory step
of a full update): the hook sees only that line, which names no T3 path, so it
needs no allow; the generator it starts (`scripts/t3/provider-instances.sh`) run
directly on the file stays refused. Claude Code's session registry,
`${CLAUDE_CONFIG_DIR:-$HOME/.claude}/sessions/`, holds the T3 thread title
`session-name.sh` trusts as a chief name: a file-tool or Bash write into it, or
onto the directory itself, is refused too. Only the registry under the Claude
home counts; a repo's own `.claude/sessions` is not touched. T3 worktrees
under `~/.t3/worktrees/` stay ordinary worktrees.

Each other deny is one line of kind `refusal` (time, host, rule, instance, thread title, never
a settings value) in `~/.himmel/state/guard-refusals.jsonl`, or the file
`HIMMEL_GUARD_REFUSALS_LOG` names. A line that cannot be written changes no answer.

A security fence: fails CLOSED on a missing `jq`, a payload that does not
parse, and the unreadable files above. Override: `T3_THREAD_TOOLS_OK=1` (launching shell, session-sticky, tier
`floor`); the allow is printed to stderr. It lifts every rule, the `t3-pr-route`
merge refusal included, so wherever it reaches it also lets a T3 merge through
that the shell route's GO and trust-path gates would refuse. The Antigravity
adapter scrubs every `*_OK` variable, so there nothing lifts a refusal. Wired in `EXPECTED_SCRIPT_ORDER`
(`wire-hook-bash.mjs`) and the `.claude/settings.json` PreToolUse stanza for
matcher `mcp__t3-code__.*`. On Codex it runs in the `.codex/hooks.json` `mcp__.*`
chain, which sends `mcp__t3_code__` and `mcp__t3_code_direct__`.

**Maintainer threads.** `claudeAgent_maintainer-hooks` is the T3
instance whose sessions may edit hook-pinned files. The guard keeps agents off
it with three more rules, which share `scripts/hooks/t3-maintainer-lib.sh` and
read T3's own state (`statev2.sqlite`, opened read-only) and its settings file:

- `maintainer-thread`: every T3 tool that names a thread on a maintainer
  instance (`threadId` or `targetThreadId`, `delegatedFrom.threadId` included)
  is denied, except the read-only tools, `t3_thread_interrupt`, `task_cancel`
  and `t3_thread_organize` with `settle` or `archive`. A thread id that does not
  resolve (malformed, unknown, no instance, settings unreadable) is denied while a
  maintainer instance exists.
- `maintainer-schedule`: `schedule_task` with a `scheduledTaskId` and
  `run_scheduled_task_now` on a schedule bound to, or set to run on, a
  maintainer instance.
- `maintainer-inherit`: from a maintainer session (`HIMMEL_MAINTAINER_ACTION` set,
  or the hook's `session_id` joins to a maintainer thread) a launch, delegate
  or `create_threads` that names no non-maintainer instance, any schedule,
  `t3_worktree_handoff`, and a thread tool with `threadId` omitted are denied.

**Threads on a linked computer.** When the registered chief calls `t3_thread_send` with
another computer in `environmentId` and a maintainer instance exists here, the guard
asks that computer about the call's own `threadId` and `targetThreadId`, over SSH and at
every call. Any other caller is denied under `linked-chief-only` without a connection;
the other thread tools are denied. It sends `t3-maintainer-lib.sh` with the thread id on
standard input; the other side looks the thread up in its own T3 database and settings
and answers with one line: its environment id, the thread id and `worker`, `maintainer`
or `unknown`. Himmel need not be installed there; `/bin/bash` must exist, and `python3`
and `jq` in `/usr/bin`, `/bin` or `/usr/local/bin`. Only `worker` passes. The operator
vouches for a computer by listing it: its answer is taken as given. `maintainer` is
denied under `maintainer-thread`, for the chief too; `unknown`, an answer that does not
fit, an error from ssh and no answer within 3 seconds are denied under
`thread-instance-unknown`, and the refusal names the computer and the reason. The SSH
session there must read the same T3 data folder as the T3 service: where the service sets
`T3CODE_HOME` only for itself, set it for SSH sessions too. The SSH
name comes from `~/.himmel/config.json`, one entry per computer:
`{"t3": {"linked_computers": {"<environment id>": "<SSH name>"}}}`. The SSH host alias
must start with an ASCII letter or digit. The remaining characters may be ASCII letters,
digits, `.`, `_` or `-`. SSH must know the host key and log in with a key without prompting.
Without an entry the call is denied and no connection is made.
The other thread tools are `t3_queue`, `t3_pending_request`, `t3_thread_update`,
`t3_thread_organize`, `t3_thread_transfer`, `t3_thread_configure` and
`link_pull_request`; settling and archiving a thread there pass as they do here. Where
no maintainer instance exists, nothing is asked and every caller passes. This computer's
own id (`userdata/environment-id` in T3's home) counts as no `environmentId`. A thread
id inside another object, such as `delegatedFrom`, and a schedule are judged by this
computer's own state.

**Chief control (Decisions 1340, 2005, 2006, 2293).** A chief can authorize one named
worker to edit hooks for signed work. The rule for a direct launch is
`maintainer-chief`. The verified chief may `t3_thread_launch` or `delegate_task`
onto `claudeAgent_maintainer-hooks`, and `t3_thread_send` to a thread on it. A
launch must use a new worktree (`workspaceStrategy.type` `worktree`, or
`isolation` `worktree`), no remote environment, and carry the
`> **Maintainer:** hook-edit — <reason>` line, the RETASK (maintainer) marker
line and exactly one signed-work line in its prompt; the instance must be present,
enabled and hash-verified. The signed-work line names the work and its ticket:

A sentence that only mentions the marker is no such line.

- `> **Signed work:** O-v<version>-<number> <KEY>`: the one row with that id in the
  ledger of that release, complete, of kind `spec` with a decision or `spec-review`
  with `decision` null, whose `keys` hold the ticket and which no row of any declared
  release of the bucket supersedes. A release is declared by its `release.json`; other
  release folders are ignored. A paper signed by the chief does not count while a
  `spec-signer` mark in force says that only the operator signs some ticket, whether
  or not the paper names it, or when a station-wide mark was in force at its
  signature; or
- `> **Signed work:** decision <number> <KEY>`: the last row of the number in
  `rulings-in-force.jsonl` is `in-force`, not `reserved`, and its `tickets` hold the
  ticket; no decision in force names it under `replaces`, and it is not a disposition
  whose tickets are all in `closed-keys.txt`.

Anything else is denied under `maintainer-chief-unsigned`, also when any row of the
record is broken: no JSON, without the fields every row of that record has, or with a
field the check reads in another form than its owner writes. The
records are those of the one user and bucket the GO check takes for this checkout. The
guard does not check that the message asks for that
work or that the paper's file still has the signed content. A send needs no such line.

On every harness the caller is the chief when all of this holds:

- the hook input has no field `agent_id` (the field, `null` included, means a subagent);
- exactly one agent process (`claude`, `codex` or `agy`) stands above the hook, up to
  process 1, so a second agent started below the chief is refused;
- T3's database gives exactly one thread for the input's `session_id`, on a known
  instance that is no maintainer instance;
- `chief-target.json` is of version 1 (the number) and has an entry with that thread, `mode` `t3`,
  `state` `active` and the repository of the guard's own checkout (its git `origin`).

A maintainer session and a session marked as worker, judge or signer are refused before
that; an Antigravity chief needs its profile and mark as well as the registration. The
database, T3's settings and `chief-target.json` are the ones under the account's home directory in the
system's user list: `HOME`, `T3CODE_HOME`, `T3M_DB` and `CP_STATE_DIR` do not move them.
What cannot be read is a no. Linux only: without `/proc` the answer is no. This guards
against mistakes, not against forging: every agent runs as the same user and can write
the files it reads.
The operator sets `HIMMEL_HOOK_INTEGRITY_BYPASS_OK` (and may set
`HIMMEL_MAINTAINER_ACTION`) in that instance's environment so a launched worker's
hooks inherit the bypass. For the chief's allowed launch those two names, spelled
exactly, are not counted as a bypass flag on `claudeAgent_maintainer-hooks`; any
other flag, a malformed environment entry or a permission-skip launch argument on
it still denies under `bypass-instance`. For any other caller the instance is
denied as before, flag or no flag.
Still denied for the chief: `claudeAgent_maintainer-billed`, any `_relay` id,
renamed maintainer-file and bypass-flag instances, `create_threads`,
`t3_thread_configure`, every other write-shaped tool on a maintainer thread
and `scripts/t3/t3-send.sh`. The allow covers those three T3 tools only, not the `t3`
command line.

**Starting and finishing a hook edit.** The operator can select the maintainer instance
in the T3 window for one thread in a new worktree. The permission to edit hooks applies only to the maintainer
thread in its linked worktree. Other threads keep their usual checks. After the pull
request merges, the chief settles the thread with `t3_thread_organize` and `settle`.

**Escalation flag.** `.t3.maintainer_hooks_require_telegram` in
`~/.himmel/config.json` closes the chief's direct route: `true`, or a file the
guard cannot read as one JSON document with a boolean or absent flag (a symlinked
`~/.himmel` or `config.json`, mode 000, a directory, a FIFO, a non-boolean), refuses
the chief's launch and send. Absent, `null` or `false` leaves it open. The flag only
removes the chief's direct route. Set the flag with `jq` and a tmp-and-`mv` from
your own shell. Setting the instance `enabled:false` is a second lever, and needs no flag.

**Never-bypass set.** `HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1` lets a maintainer
session in a linked worktree run its own edited hooks. `hook-integrity.js` keeps
`NEVER_BYPASS_HOOKS` (`guard-t3-thread-tools.sh`): when the integrity check fails for
that hook, for a file it sources, for its guard data or for the runner's input
translation (`harness-tool-translate.js`, `harness-tool-map.json`), the runner
denies instead of honouring the bypass, with a `never-bypass:` reason. After the
first edit to those files every T3 MCP call in that session is denied, so such a
worker uses `gh` and himmel-bus until the PR merges. Other hooks, the Bash chain
included, keep the bypass. The set acts only on a failed check: a session that
forges integrity state (repoints the local `origin/main`, writes its pin record,
deletes its record) is not stopped, nor is a runner self-edit, nor the raw T3 API.
That is the same-uid residual the maintainer self-edit already had.

### `guard-t3-route.sh` — two workers share a worktree only with files apart

When a T3 thread is started in an existing worktree (`t3_thread_launch` with
`workspaceStrategy.type` `existing_worktree`, also through `tool_call`), the guard
runs `scripts/lib/t3-start-check.py worktree`. If another worker is at work there,
the start goes on only when both name their files and the files are apart.

A worker is at work while a run of it or of one of its helpers there is preparing,
starting, running, waiting or queued (not held), or while a background task, command, tool or
helper of it is running. A watch on a pull request does not count. A settled worker
with such work in progress is at work too. Archived threads always count as finished:
whoever archives a worker to free the worktree archives its running helpers too.

A worker starts its own helpers in its worktree freely. The start is compared with
the other workers at work there, and uncommitted changes are not asked about.

**Name the files.** Both workers put a line in their first message:

```text
> **Writes:** scripts/a.sh docs/internals/
```

It holds only files and folders, separated by spaces or commas, a new folder at the
top with a final `/`, a new file at the top without a dot written as `./name`. A path
outside the worktree is compared like any other. A folder covers what is in it. A glob stands for
the folder before it: `scripts/*.sh` covers `scripts/`, `*.md` the whole worktree. Any
other word refuses the start and is named, also a word in brackets. A worker that
changes nothing writes `> **Writes:** none named`. A second line counts only when it
starts with `> `.

The lines of a worker's helpers there that are at work count as well. A helper without
a line adds nothing. For uncommitted changes of an idle worker, the lines of its
helpers count that are neither settled nor archived.

If the message has no such line, the line of the one brief it names counts. The
message names the brief by an absolute path under the handover root that ends in
`.md`, and only a brief with a `Writes` line counts. Two such briefs count as none.

**Take over uncommitted changes.** If nobody is at work but the worktree holds
uncommitted changes, only the idle worker with the latest update is asked about: it
counts as at work. Commit the changes, or take them over with the line that the
refusal prints, which has the thread id of that worker:

```text
> **Replaces:** <thread id>
```

If only settled or archived workers are left, the start goes on. If the worktree holds
uncommitted changes, an `additionalContext` line names the thread of the worker who last
used it.

Neither a `REASON:` line nor `ROUTE_GUARD_OK` lifts a refusal. The route ledger
records it with the reason `worktree-in-use`. When the check has a fault, the start
goes on, one line on stderr says what failed and the ledger gets an `unchecked` row.

### `require-quiet-run.sh` — bare test-suite bounce

Fires on Bash. Denies a bare `bash`/`sh`/direct invocation of a repo shell
test suite (`scripts/**/test-*.sh`, `scripts/ci/run-shell-tests.sh`) at
command position and prints the exact `scripts/quiet-run.sh`-wrapped
replacement command. `scripts/quiet-run.sh` already existed, was cataloged
(`docs/commands-catalog.md`, `/quiet-run`), and CLAUDE.md's Tests section
already explained why quiet reporters are deliberate — none of that prose
produced compliance, so by the structural-over-instructional rule the fix is deny + name the exact
replacement, the same shape as `block-jira-compound-write.sh` and
`block-graphify-egress.sh`; an advisory `additionalContext` was measured not
to change behaviour. Decided per SEGMENT (split on `;`/`&`/`|`/subshell
delimiters), not per whole command, so a compound that wraps one suite call
in `quiet-run.sh` and runs another bare in a separate segment still bounces
on the unwrapped one. Deliberately narrow scope: only a suite path actually
being EXECUTED counts, never one merely mentioned as an argument to
`cat`/`grep`/etc., and `node --test`/`bun test` are untouched (they already
have their own quiet reporters by convention). Two normalization stages run
BEFORE the segment split so PROSE QUOTING a suite command is not mistaken for
running one (it once refused a handover-doc write, and the same shape
blocks stuck-playbook recovery notes and `--body-file` PR bodies): heredoc
BODIES are dropped unless the heredoc's own intro line feeds a shell, so
`cat > doc.md <<'EOF'` prose is data while `bash <<'EOF'` and
`cat <<'EOF' | bash` keep full coverage; and separator characters inside
quoted spans are neutralized (single-quoted always, double-quoted only when
free of command substitution), so `echo "…; <suite>"` and a `git commit -m`
body cannot forge a command position while a quoted suite PATH still bounces.
Fails OPEN on anything this
hook cannot evaluate (missing `jq`, unparseable JSON, non-Bash tool) — a
workflow nudge, not a security fence. Bypass: `QUIET_RUN_BYPASS=1`
(launching shell, session-sticky).
<!-- mem:24954dff2210 -->
A wait shape that never ends is also refused: `until ! pgrep
-f <pat>` / `while pgrep -f <pat>` whose `<pat>` occurs in the same command
(the harness runs every Bash call as `<shell> -c "... eval '<command>'"`, so
the wrapper shell self-matches; a bracketed `[c]lear-cr-marker.sh` does not).
The deny names `tail --pid=<pid> -f /dev/null`, the task's own output file, and
the bracket trick. The sleepless busy loop moved to the plugin hook
`block-busy-loop.sh` (next section).
`scripts/quiet-run.sh` itself fails closed on any argv element
with a `..` path component and, for the label `suite` when argv is
`bash <path> …`, requires `<path>` to be a git-tracked `test-*.sh` — closing the
gap where a `permissions.allow` tail-glob rule admits the literal
label + directory but quiet-run itself performed no path validation before
exec. The tracked-file check itself only applies inside a git repository —
outside one (no `.git` discoverable) it prints a skip note and lets the
command through unchecked, since there is no tracked-vs-untracked distinction
to enforce; any OTHER `git rev-parse` failure (git absent, a transient error)
still fails closed.

### `block-busy-loop.sh` — plugin sleepless busy-loop and station load deny

Fires on Bash, from the himmel-ops plugin lane
(`marketplace/plugins/himmel-ops/hooks/block-busy-loop.sh`, wired as
`${CLAUDE_PLUGIN_ROOT}/hooks/block-busy-loop.sh`), so it fires in an adopter
repo too, not only a himmel checkout. A himmel session keeps it through the
user-scope plugin. It refuses a call that loads the machine's CPU or memory
the way a session recreates a slow CI host (operator decision, 2026-11-23),
in five shapes:

- `loop`: a `while`/`until ...; do :; done` (or `do true`) loop with no
  `sleep`, which spins a core at 100 % CPU (split out of
  `require-quiet-run.sh`), also inside a quoted `bash -c` or python string;
- `lang-loop`: a python loop on a constant true condition (`True` or `1`)
  whose body is only `pass` or `...`, a node `while (true) {}` or
  `for (;;) {}`;
- `load-tool`: `taskset`, `numactl`, `stress` or `stress-ng` at command
  position (after `do`, `then`, `else`, `elif`, `if`, `while`, `until` or
  `!`, behind `sudo`, `env`, `nice`, `timeout N` and the like too, and
  inside the string of a `bash -c`), as a quoted element of an argv list, or
  as a quoted name followed by a flag; a tool name inside a commit message or
  a grep pattern is not a command and passes;
- `null-sink`: `yes` redirected to `/dev/null`, `dd` from `/dev/zero` or
  `/dev/random` into `/dev/null`;
- `script-file`: a `.sh`/`.bash`/`.py`/`.js`/`.mjs`/`.cjs` token in run
  position (the command word, or the first operand of `sh`, `bash`, `python`,
  `node`, `bun`, `deno`, `source` or `.`; a `git add`, `rm` or `cat` operand is
  not read) naming a text file of at most 1 MiB that git does not track and whose text holds one of
  the shapes above (at most 16 files read; a symlink only when its target is
  inside the cwd). A tracked suite is never read, so a suite that carries a
  loop as payload text keeps running.

The deny names the three routes that reproduce a load-dependent failure (a
deadline or timing seam in the test, a CI run, a test VM); a `loop` deny also
names a `sleep N` body and the portable pid wait
`while kill -0 <pid>; do sleep 1; done`. It names no repo script. Each deny
appends one JSONL row (`ts`, `session_id`, `decision`, `shape`, `detail`,
`loop`, `body`) to `BUSY_LOOP_LOG` (default
`~/.claude/busy-loop-guard/denials.jsonl`). The match is textual: a binary, a
file named through a variable, a tracked file or a loop with a non-empty body
passes, and that remainder is a ceilings-ledger row whose structural fix is a
CPU cap on the worker's scope. Fails
OPEN on a missing `jq`, an unparseable payload or a non-Bash tool. Bypass:
`BUSY_LOOP_BYPASS=1` (launching shell, session-sticky).

### `block-docker-privesc.sh` — root-equivalent container guard

Fires on Bash/PowerShell. Membership in the `docker` group is
root-equivalent: an agent in it can start a container as root and bind-mount
any host path writable, bypassing file permissions, `block-read-secrets`,
AND `block-edit-on-main` (the motivating case wrote `/etc` as root via
`docker run -v /etc:/host-etc:rw … install …`). Blocks `docker`/`podman`
`run|exec|create` (and `docker cp`) when it detects:

- **Secret-bearing bind-mount — any mode (`:ro` or `:rw`):** `/`, `/etc`,
  `/root`, the docker socket, `$HOME` itself, `$HOME` dotdirs
  (`.ssh .aws .gnupg .kube .docker .config`), and the Windows home tree
  `C:\Users\<user>`. `/home` is NOT a blanket prefix — `$HOME/Documents/proj`
  is allowed.
- **System-integrity bind-mount — writable only:** `/usr /bin /sbin /lib
  /lib64 /boot /var /sys /proc /dev` (read-only mounts leak no secret;
  a small read-only allowlist under `/etc` — `localtime`, `timezone`,
  `resolv.conf`, `hosts`, `ssl/certs`, `ca-certificates` — is carved out).
- **Privilege flags:** `--privileged`, `--pid=host`/`--pid host`,
  `--user 0|root` / `-u 0|0:* ` / `-u0` / `--user=0|root`, `--cap-add` of a
  root-equivalent cap (`SYS_ADMIN SYS_PTRACE DAC_OVERRIDE DAC_READ_SEARCH ALL`),
  `--device` of a host block device, `--volumes-from`.

Host paths are normalised first (expand `~`/`$HOME`; `$PWD`/relative →
project-local/allowed; Windows `\`→`/` with drive-colon-aware `-v` splitting;
collapse `/./`, `/../`, `//`, trailing `/`). Bypass: `DOCKER_PRIVESC_OK=1`.
Accepted limitations (header): `docker exec` into an already-privileged
container, `--volumes-from` re-mounts, env-substituted paths it cannot
resolve, `/proc/self/root`/symlinks, rootless podman (treated the same), and
a container COMMAND arg that literally equals a privesc flag (rare FP → use
the bypass). Spec: `scripts/hooks/test-block-docker-privesc.sh`.

When `jq` cannot run (status 124 or higher), a call that names docker or podman
is refused with `jq` and its status in the message; any other call passes. When
`cat`, `tr` or `sed` cannot run, the check does that step in bash and applies
its normal rules.

### `block-merged-pr-commit.sh` — merged-PR branch commit guard

Fires on Bash/PowerShell. Blocks a `git commit` whose target branch has an
already-MERGED pull request on the forge. The signal is
`forge_pr_has_merged <branch>` from `scripts/lib/branch-shipped.sh` (via
`forge.sh`), which calls `gh pr list --state merged --head <branch>` and
returns a merge count.

**Fail-OPEN posture (hygiene guard, not a security boundary):** every
uncertain path exits 0 and lets the commit proceed — missing `jq`, unreadable
stdin, non-literal `cd` / `-C` arguments, detached HEAD, forge unreachable,
timeout (default 10 s), non-numeric payload. Only a positively confirmed
merged-branch commit triggers a block. The guard warns to stderr on
forge-unreachable paths so the uncertainty is visible without blocking.

**Bypass:** `MERGED_PR_COMMIT_OK=1` set in the shell that LAUNCHED Claude
(`MERGED_PR_COMMIT_OK=1 claude`) — follows the same session-sticky convention
as the other block-* hooks.

**Delivery:** shipped via the **himmel-ops plugin `hooks.json`** (same
exec-if-exists `$CLAUDE_PROJECT_DIR` pattern as `block-docker-privesc`);
live only after `/himmel-ops:himmel-update` (marketplace re-sync) + a fresh session.

Paired artifact: `scripts/lib/branch-shipped.sh` (predicate).

### `block-unresolved-cr-merge.sh` — CodeRabbit merge-remark gate

Fires on Bash/PowerShell. Blocks a `gh pr merge` while the target PR has
unresolved CodeRabbit review threads or an undisposed outside-diff body
finding; CodeRabbit's verdict on the head SHA is a NOTE, never a block
(best effort) — structural enforcement of
the operator's "never merge over unresolved CodeRabbit remarks" rule
(structural > instructional). The signal is `cr_merge_gate <pr-selector>
[<owner/repo>]` from `scripts/lib/review-merge-gate.sh`, which runs a GraphQL
`reviewThreads` query (counts unresolved threads whose first-comment author
matches `coderabbit`, covering both `coderabbitai` and `coderabbitai[bot]`
login forms) and reads CodeRabbit's commit **status** on the head SHA via
`scripts/lib/coderabbit-signal.sh`. The same predicate is
called from `scripts/handover/pr-merge.sh` (the GitHub forge; Bitbucket below) before its
mergeability poll, so machines without the plugin hook still get the gate on
that path (a block there exits `pr-merge.sh` with code 5, distinct from a
real `gh pr merge` failure's code 4).

The hook also asks for a valid chief GO at the head of a himmel pull request, in every session, and the merge must pin that head. `for_himmel`, the same rule as in `merge-on-green.sh`, decides what counts as himmel; the refusal names `go.sh` and `merge-on-green.sh`. A pull request of another repository needs a GO only from a chief-spawned worker.

Every GitHub read the hook makes goes through its shadow `gh` function (`scripts/hooks/block-unresolved-cr-merge.sh`), which calls `gh_read` (`scripts/lib/gh-read.sh`): bounded 10 s inside a 45 s hook budget, a timeout kills the process tree and refuses the merge.

**Your own forks.** The hook refuses a merge into any repository other than the project's own. `HIMMEL_MERGE_OWN_FORKS` lists the exceptions as `owner/name` entries, separated by commas, under `"policy"` in `~/.himmel/config.json`. It is empty by default, so every other repository stays refused. A missing key, a wildcard, a JSON array or a file that cannot be read counts as an empty list. A listed fork passes this one check only. Its pull request still needs green CI, no review that requests changes, and a command that pins the head with `--match-head-commit`. A worker still needs its chief's GO, and a change to a CI trust path still needs a trust-reviewed GO. Do not count on the hook for the code review of a fork: read the open review threads and the critics' results yourself before you merge. `block-himmel-config-writes.sh` refuses an agent's write to that file: you add the entry yourself.

**On Bitbucket Cloud** `pr-merge.sh` runs `bb_forge_cr_gate` (`scripts/lib/forge-bitbucket.sh`: unresolved threads, then `cr_reviewer_gate` at the locally resolved head) instead. It fails **closed** (exit 5; the GitHub gate fails open) and does not read CodeRabbit status or outside-diff body findings (GitHub-App reads). Bypass: `CR_MERGE_GATE_OK=1` or `CR_PROFILE=none`; a direct `bitbucket pr merge` is denied by `block-unresolved-cr-merge.sh` unless `CR_MERGE_GATE_OK=1` and `CI_MERGE_GATE_OK=1` are set in the launching shell.

<!-- mem:9d6b22f2b7eb -->
**CodeRabbit posts a STATUS, not a check-run.** This gate used to
query `check-runs` for `.name=="CodeRabbit"`, which matched **nothing on every
PR since it shipped** (verified on 5 consecutive live PRs: `check-runs` = 0,
`statuses` = 3–5). The in-flight block never fired and the zombie
override beneath it was unreachable; the fixtures mocked a check-run, so the
suite confirmed the wrong shape instead of catching it. `statusCheckRollup`
merges check-runs AND statuses, which is why `gh pr checks` showed CodeRabbit
while the check-runs API did not. The gate now reads the `/statuses` LIST
endpoint (the combined `/status` drops `creator`, and the rollup carries no
identity at all) and matches on **`creator.id`** — "identity, not
display name". The zombie override is **gone**: reviving it on the status would
let a >90m pending review through on age alone, which is the same
uncertainty-reads-as-green bug. `CR_ZOMBIE_CHECKRUN_MINS` is no longer read.

**Posture:** deny on unresolved threads and on undisposed outside-diff body
findings — positive evidence only. A CodeRabbit status of
`pending`/`failure`/`error`/`absent`/`skipped` prints a NOTE and falls
through: from 2026-07-16 to 2026-09-21 absent BLOCKED, because
an unreviewed head reading as green is what merged #1243 with 6 unresolved
threads (reverted in #1244); the thread gate is what actually catches that
shape, and the status arm only held finished PRs on an App that was late.
INFRASTRUCTURE failures still fail OPEN — `gh`/`jq` missing, incomplete PR
metadata, GraphQL/status API error, jq parse failure, and no `gh pr merge` at
command position all exit **0**; an unresolvable selector (`gh pr view` failure)
exits **3** — allow, but re-anchorable, so the PreToolUse hook retries once with
the cwd branch rather than letting a quoted/mis-tokenized selector dodge the gate
(top-level consumers treat any non-2 rc as allow). Each emits a
``cr-merge-gate: degraded (<why>) - failing open`` note to stderr so the
uncertainty is visible without blocking. A broken query is not evidence.

**The PR lookup fails CLOSED.** The hook resolves the PR number
and head with its own `gh pr view` (selector, then, when the selector is not
already the cwd branch, one re-anchor to the cwd branch) BEFORE any gate runs,
bounded to 10s per attempt. On a real merge command, an unresolved lookup (every
attempt that ran failed, or timed out) DENIES for every session, naming
`scripts/handover/merge-on-green.sh` as the sanctioned path; a refusal costs a
retry. It used to exit 0 after the CR/CI gates, so a transient gh/auth error let
a trust-path PR through with no GO. The fail-open contract above covers the
CR/CI gates' own API reads (a non-timeout failure); the residuals that were
open here are closed by the six-residual rule below. There is NO `--help`/`-h` carve-out: a help-flagged merge is gated (and fails
closed) like any other merge, and the deny text points at `gh help pr merge`,
which is not a merge and does not match the command regex. Every spelling of the
carve-out was a new bypass (an escaped space in a `--body` value, `$'..'`
quoting, delimiters), so it was removed rather than patched again.
Known remaining gap: a merge with no selector AND no cwd branch still exits 0
(nothing to resolve).

**The detector only ever adds to main's.** The detector used to be
the text regexp `gh pr merge`, so every spelling it missed merged with no gate.
That regexp still runs byte for byte (on its own normalized copy) and never
stops firing: every rule below only ADDS a deny, so nothing the old detector
denied can pass (`C="gh pr merge 42"; $C`, `eval "$C"`, `./gh pr merge` stay
denied). The added rules, each per segment (split on `;` `&` `|` `(`): (A) a `gh`
word, then only flags (`-R`/`--repo` take a value), then a `pr` word, then a
`merge` word, or `gh api` / `gh alias` followed by any merge-ish word
(`.../pulls/N/merge`, `mutation{mergePullRequest`, `alias set mm pr merge`);
`gh pr view`, `gh pr list --search "merge conflict"` and `gh pr diff | grep merge`
never reach a merge word there. (B) a segment with a `gh` word, a `$` or backtick
and a merge-ish word fires, where merge-ish is a literal merge word in any copy or
a word whose literal residue is letters of `merge` (`m${X:-er}ge`,
`$'m\x65rge'`, `gh${IFS}pr${IFS}merge`); a non-merge gh command with `$` or a
substitution (`gh pr view "$PR"`) is untouched. (C) a segment with a gh word, a
`pr` word and a glob word that globs to `merge` (`m?rge`, `[m]erge`, a bare `*`,
`[!x]erge`, `[^x]erge`) fires, after ONE shared dequote (quotes and backslashes
stripped: `"gh" "pr" m?rge`, `\gh pr $M`, `g\h pr $M`); `ls *` has no such
precondition. Separately, the GraphQL mutation name `mergepullrequest` anywhere in
the dequoted, lowercased command denies, whatever `(` or `;` splits around it. (E) one
shell-computed word, by position: a literal `gh` word then an expansion or
substitution in the subcommand position or, after `pr`, in the verb position
(`gh pr "$M" 1`, `gh $A 42`, `gh "$@" 42`), or a segment with any non-plain word
(rule D's allowlist, so `command`/`env`/`nice "$G"` and `X=1 "$G"` count) before an
`api` word, followed by a merge-ish word or a PUT to a `pulls/` path
(`G=gh; "$G" api -X PUT repos/o/r/pulls/1/merge`), fires; `gh pr view "$PR"` never
has an expansion in those positions. Note the new deny of the GET form
`gh api .../pulls/N/merge`, which the merge rule cannot tell from the PUT. (D) the mirror case: in a segment
with a `pr` word then a merge word, every word up to the merge word must match
`^[A-Za-z0-9_./+=-]+$` (quote chars and backslashes ignored), else it fires
(`$'\x67\x68' pr merge`, `G=gh; ${G} pr merge`, `"$G" pr me\rge`). Once fired, the
raw-char allowlist
above refuses every expansion spelling, and the command must parse as exactly
`gh [-R v | --repo v | --repo=v]* pr [same]* merge <closed tokens>`; `gh api
.../pulls/N/merge` (and `mergePullRequest` GraphQL), `gh alias set|import` naming a
merge, `bash -c`/`sh -c`/`eval`/`env` wrappers, a prefix or chain, and any other
flag placement deny. The `-R`/`--repo` value found before the verb is the gated repo
exactly like one after it. The one exact exception is `gh help pr merge` (the deny
text's own pointer). Non-merge gh (`gh pr view`, `gh api .../pulls/N`, `gh run`,
`gh alias list`) and `git merge main && gh ...` (merge before gh) are untouched.
A gh alias that expands to a merge and is invoked by its own name (`gh mm 8`) is
not visible to a text detector; defining one is what the alias rule denies.
Known residual, exactly two shapes: BOTH the program word AND the verb
shell-computed (or a `bash -c` fed from a variable holding both), or a computed
merge path such as `gh api -X PUT "$U"`; each is undecidable by text and is not detected;
the structural backstop (a gh- or credential-level merge gate) is still to be built.
Fail closed also for the nested sources: `scripts/lib/review-merge-gate.sh` returns 1
(so the hook's load check denies) when one of its five helpers is missing, and the
hook denies when `timeout-bin.sh` will not load. Fixtures that copy
`review-merge-gate.sh` into a scratch tree must copy its helpers too.

**Six residuals closed, by ONE deny rule rather than parsing**
(five panel rounds each found a new redirect/prefix shape; every parse rule in
this hook became a bypass in #1494 and again here). A command whose unquoted text
names `gh pr merge` must be a **single plain command with no quoting**: the raw
text may contain only `[A-Za-z0-9]`, space and `_ . / : = - ,`, and its first
word must be literally `gh`; anything else denies. There is no quote-stripping
(a strip that disagrees with bash on `'`, `"` and `$'..'` was a bypass, so every
quote, `#`, `\`, `$`, redirect and separator is denied outright). The `gh pr
merge` detector runs on a normalized copy (backslash-newline pairs removed, then
every backslash, then every `'` `"` and `$`, newlines to spaces), so
`gh pr mer\<newline>ge`, `m""erge`, `"merge"` and `$'merge'` are seen (word forms
that need a real expansion, `${X:-merge}` and `{merge,}`, are closed by the detector rule), and only a hit on that copy triggers the allowlist. Every word after `merge` must then be in a closed
set (`-s -m -r -d --squash --merge --rebase --delete-branch
--disable-auto`; `--auto` (the pin binds at enable time, a later push changes the head) and `--admin` (merges past required checks) deny, `-R`/`--repo <v>`, `--match-head-commit <v>`, at most one
selector); grouped short flags (`-dt`), attached `-Rrepo`, `-b/-t/-F/-A`, unknown
flags and a second positional deny, because gh's pflag reads those differently
from the hook (`-dt 5` is `-d -t 5`). `--disable-auto` with nothing beside it but
a selector and `-R`/`--repo <v>` takes an armed merge back and merges nothing, so
it passes before the gates; beside a merging flag it is gated like a merge. A custom subject/body
goes through `scripts/handover/merge-on-green.sh`. Quoted mentions of `gh pr
merge` (e.g. `echo "gh pr merge"`) are over-denied by design. That one rule replaces the
earlier cd/pushd, prefix (`env`/`command`/`builtin`/`exec`/`NAME=value`) and
redirect handling, all of which now deny ("single plain command"), each naming
the merge-on-green sanctioned script (`scripts/handover/`) as the sanctioned path. A
merge-on-green invocation carries no `gh pr merge` text, so it is untouched.
Over-denies, accepted (the same precedent as the `guard-pr-check-literal.sh` backstop): any mention such as
`echo gh pr merge`, a path-qualified `/usr/bin/gh`, any quoted argument, and any
chained merge (narrowing the quoted case was tracked separately).
1. *cwd mismatch, prefixes, redirects:* all covered by the rule above.
2. *Bounded gate lookups:* the hook shadows `gh` with a 10 s bounded function for
   everything the sourced gate libraries call (libs untouched) under ONE 45 s hook
   budget: each call is capped to what remains (the repo-name lookup and the
   trust-path check included, the latter to min(30 s, remaining)) and none starts
   once it is spent, so the hook denies before Claude Code's 60 s timeout (which
   reads as non-blocking). A timeout on a real merge denies ("timed out (10s
   bound)"), never a hook-budget expiry.
3. *Lib-load:* a gate lib that is missing, unreadable, unparseable, or lacks its
   function denies (was `|| exit 0`).
4. *Head TOCTOU:* every direct merge must pin `--match-head-commit` (space or
   `=` form) equal to the head the gates read, else deny. Checked last so each
   earlier gate keeps its own reason. The merge sanctioned script pins its own head in a
   subprocess the hook never sees, so it is unchanged.
CRs are stripped from the command at the capture boundary. Not covered: `bash -c
'...'` wrappers (the executor grammar, owned by the prlit backstop work).
A degraded VERDICT query is the one exception that does not return early: the
thread query still runs and its evidence still blocks, because an unresolved
thread is evidence even when the status endpoint is down (observed live — GitHub
503'd `/commits/<sha>/statuses` on 2026-07-17).

**Review freshness (B2) — retired.** The gate once
denied on a *latest bot review* anchored to an older commit than the head
(the `cr-review-freshness` library, GraphQL, now deleted; live instance PR #1273: status
success + 0 unresolved threads over a head nobody reviewed, because a clean
incremental posts no review object and GitHub outdates the old threads).
CodeRabbit is best effort, so a stale anchor is now the same NOTE as an
absent review, and the reader plus its suite are deleted. What that head still
owes is what every head owes: zero unresolved threads and the exact-head
critic panel via `/pr-check`.

**Chief GO gate — runs THIRD, after the CR and CI
gates.** A worker spawned by a chief (`chief-kit/headed-arm-worker.sh` exports
`HIMMEL_CONSOLE_LEG=1`) may merge only on its chief's GO. The hook first
checks the marker is non-empty at all — an unset/empty marker (the ordinary
session) never sources `scripts/lib/go-gate.sh`, so a missing or broken library
cannot block a merge the gate was never meant to bind. A non-empty marker
sources it (dropping any inherited `go_gate`/`chief_worker` first) and
`chief_worker` applies the one shared reading: empty/`0`/`false`/`off`/`no`,
case-insensitive and whitespace-stripped, is not a worker; anything else is. A
worker's `gh pr merge` then resolves the PR number and head SHA itself and calls
`go_gate <pr> <head> <handover_root>`, which is pure (no `gh`, no write): rc 0
only when `<root>/.locks/go/<pr>.<head>` exists and carries the line
`head=<head>` exactly; otherwise rc 2 with a one-line reason naming the exact
GO path (no root / no file / a GO for an older head are all the same refusal —
a stale GO is never reusable). The GO file (merge approval) is written only by the chief
(`chief-kit/go.sh`, which itself refuses under the marker), so the evidence is
a file the worker cannot set on its own command line. Once a GO is confirmed the
hook additionally REQUIRES the merge command to pin `--match-head-commit`
(space- or `=`-form, quotes stripped) equal to that GO-bound head: an unpinned
or mismatched pin exits 2, because the GO was bound to this hook's own `gh pr
view` read and a separate `gh pr merge` could otherwise land a different commit.
Only the GO/pin half is fail-CLOSED (a missing `go-gate.sh`, or one that
sources but lacks `go_gate`, exits 2); an unresolvable PR selector on a real
merge is now fail-CLOSED too (above), no longer open like the CR/CI
siblings. `merge-on-green.sh` runs the same
`chief_worker`/`go_gate` pair as its own gate (below), using the `$sha` check-ci
certified — the same head its `--match-head-commit` pins — and `go.sh` uses
`chief_worker` for its refusal, so none of the three can drift on "is this a
worker" or "what a GO binds".

`go.sh` itself refuses to write a GO for a head nobody reviewed:
before it signs anything it runs the anchor's own `chief-kit/ready-check.sh
<pr> <head>` from the caller's cwd, and any non-PASS exits 4 with ready-check's
output and writes nothing. That covers the CR ledger (check 4: an ok row for
that exact head in `<git-common-dir>/cr-critic-scores.jsonl`), the head and
merge state, the check rollup, unresolved threads, trailers, ticket ids and
coverage. It re-runs rather than trusting a recorded PASS, so the chief's
flow is unchanged (ready-check, then go) and no file a worker could write stands
in for the check. The interaction line of item 19 (`INTERACTION_GATE=shadow`, see
`ci-merge-flow.md`) is advisory in this slice: it prints a WARN and a next command,
never an exit 4, and `go.sh`, `go-gate.sh` and the merge paths do not read it yet.
`current-base-interaction.sh prove` and `replay` refuse a worker (exit 3 under
`chief_worker` or `HIMMEL_CONSOLE_RELAY`), and every record `prove` writes is sealed with
`go_msg_mac himmel-interaction-v1`. A trust-reviewed GO (`--trust-reviewed <qid>`)
also needs the judge's verdict on disk: `go_trust_verdict` reads every
`*.md` in `<root>/<user>/<bucket>/verdicts/<qid>/` only (the scope
`go_verdict_scope` resolves for the anchor; an unresolved scope
exits 5, fail closed), takes the first non-blank line under
`## Verdict`, and accepts only `**GO** for head \`<40-hex>\`` or
`**NO-GO** for head \`<40-hex>\``, with one optional trailing full stop. It
passes only when no file is unparsed, none is NO-GO for this head, and at least
one is GO for it. A verdict for another head is ignored as an earlier round.
Anything else exits 5 and writes nothing: no files, a free-form line, or an id
that is not a path segment (`[A-Za-z0-9][A-Za-z0-9._-]*`). The id is still
signed into the trust mac, so the HMAC domains and merge-on-green's exits 17/21
are unchanged. Verdict records are signed: `write-verdict.sh` ends each record with
`mac: <64 hex>`, an HMAC under the GO key (domain `himmel-verdict-v1`, message
`scope|qid|name|sha256(every byte above the mac line)`); `go_verdict_mac_ok`
refuses an unsigned or edited record, so a hand-written exact-format file no
longer passes, here or in `review-round.sh` (NO-GO delta, layer-decision and
scope paths). A `layer-decision:` lifts the repeated-class stop only
from a record whose mac verified (an unsigned NO-GO still feeds the classes and
still vetoes, but cannot unlock). The line is read from a signed NO-GO at the last
reviewed head, and from a signed judge GO at the round head (the `--head` the delta
runs on) that is bound to the branch's PR and sits in a qid holding the current NO-GO;
a GO carrying `delta-scope:`/`delta-from:` or `delta: no-op`, and any NO-GO for the
round head in any qid (signed or not, or a record that cannot be read whole), withhold
it. That GO adds no class and buys no round. Every consumer reads a record once and
verifies and parses that one copy (`go_verdict_snapshot`), so a rewrite between
the check and the read cannot reuse a verified mac. A record that cannot be read
whole (unreadable, empty, NUL byte) fails closed: `go_trust_verdict` refuses (rc 2)
and the scope round is refused rather than skip it, and `judge_nogo_record` keeps its
qid in the repeated-class history; `write-verdict.sh` refuses NUL and other
non-text control bytes in evidence. `go_trust_verdict` also refuses a scope-round record
(`delta-scope:` / `delta-from:`), and `review-round.sh` binds scope records to
the branch's PR/branch and lets any NO-GO for the new head block the scope round.
Records written before this change are unsigned and are refused; re-run
`write-verdict.sh` for an open PR's judge record. Residual: the key is readable
by the worker's uid, so a same-uid forger can still sign; it proves a record came
through the writer's format and key, not who ran it. Like the key residual
below, it belongs to the CI optimizer's spec hole H1.

### CodeRabbit availability — arm it per repo

**⚠️ Setup step. On a repo that HAS the CodeRabbit App, run this once:**

```bash
git config --local himmel.coderabbit true
```

**Until you do, the CodeRabbit merge gates are a no-op there.** That is the
deliberate trade-off below — read it before deciding it is a bug. Since
CodeRabbit became best effort, the arming decides only whether CodeRabbit's signal is READ at all
(its NOTE lines and any outside-diff body findings it posts); an unarmed repo
and an armed repo whose App never answered both pass on CI green + zero
unresolved threads + the panel, so arming can no longer block a merge on its
own. The history below explains why it is a config value and not a file.

**Why.** A repo without the CodeRabbit App has NO status on any head, so an
armed gate blocks every merge there *forever*. The first status gate shipped exactly that:
the gate was armed by default on repos it could never pass on, and adopters had
to discover `CR_PROFILE=none` to work at all. So the gate is now
**availability-gated** — `scripts/lib/coderabbit-available.sh` answers "is CodeRabbit's
App configured for THIS repo?", and the gate arms only when it says yes.

**The signal is a repo-scoped, NON-VERSIONED git config value** — deliberately
not a committed `.coderabbit.yaml`. A committed file is evidence of a *config*,
never of an *installation*, and it is wrong in both directions:

- **Config without the App** — `.coderabbit.yaml` is tracked, so every clone/fork
  inherits it while inheriting no App installation. This harness ships *by being
  cloned*, so that is the main adopter path: arming on the file would block their
  merges forever. (Found by the codex adversarial pass on the original design.)
- **App without config** — an App on defaults publishes no file, so the gate
  would silently disarm on a repo that really does have CodeRabbit.

A tracked file is also PR-controlled at exactly the moment the gate matters: a
diff that *deleted* it would disarm the requirement reviewing it. `git config
--local` lives in `.git/config` — outside any tree, so it cannot be inherited by
a fork, added or deleted by a PR, or copied around. `--local` and not global:
availability is per-repo, and a `~/.gitconfig` value would arm every repo on the
machine (the same over-reach, one level up).

**The trade-off, stated plainly:** this **reverses the original fail-closed
default**. An operator who never arms a repo silently has no CodeRabbit merge
gate there. That is the accepted cost of never blocking an adopter who has no
CodeRabbit at all (operator call, 2026-07-17), and it is why arming is a
documented setup step rather than inferred.

**Overrides:** `CR_APP=1` arms without the config (shallow CI, or an App on
defaults); `CR_APP=0` disarms without touching the critic profile;
`CR_PROFILE=none` still disarms and outranks both.

**Scope of the disarm** — the part worth being precise about: it turns off only
the **CodeRabbit-specific** requirement (an absent CR verdict stops being a
blocker). The generic unresolved-**review-thread** gate in `check-ci.sh` is NOT
keyed on the probe: it blocks on any reviewer's unresolved thread, human
included, for everyone, and "cannot evaluate" still fails closed for everyone.
Disarming CodeRabbit never turns a real finding green.

**The MACHINE-GENERATED PR class.** Some PRs never receive an App
review *at all*, so "absent" is their steady state and the armed gate blocks
them forever. Two shapes, both with a precedent PR that ended in a manual
operator merge after a chief parked on a review that was never coming:

| Shape | Precedent | Why the App never reviews it |
|---|---|---|
| Bot-authored dependency bump | **#2013** (dependabot) | CodeRabbit does not review bot-authored PRs |
| Pure regenerated-artifact publish | **#2035** (`/graph-publish`) | zero code; a critic panel over a 17 MB regenerated `graph.json` is review theater |

`check-ci.sh` once carried a `machine_pr_gate` classifier that exempted these
two shapes from the fail-closed status gate. Since CodeRabbit became best effort, the App's
SILENCE is tolerated on every PR, not only this class — `absent`, `pending`,
`paged`, an unreadable status query and the skip-classified family (`Review
rate limited`, `automatic reviews are disabled`, …) are all NOTEs — so the
classifier had nothing left to decide and was deleted; the table above is
kept as the precedent record.
What gates every PR, machine or not: the checks-green watch, the
`CHANGES_REQUESTED` blocker, the paginated unresolved-thread gate, and
`cr_body_gate`'s outside-diff-range body findings whenever the App did post.

<!-- mem:fb54b3f23230 -->
**Zero-review-object shapes at a head.** A clean walkthrough with nothing
actionable mints no review object, and neither does a rate-limited or
skipped run, or a `success :: Review completed` status over a PR that never
carried a review object; a review object with `bodylen=0` and zero threads is
an empty carrier. `check-ci.sh` tells the shapes apart in its NOTE but gates
none of them: "0 unresolved threads" over an unreviewed head is exactly the
best-effort case, and what that head owes is the exact-head critic panel
(`/pr-check`), which does not depend on the App. `bodylen=0` objects **with**
threads are inline carriers and their threads count like any other.

> The first cut set `CR_ARMED=0` instead — the same thing an operator does by
> hand with `CR_APP=0`. That also silenced `cr_body_gate`, so on the day the App
> *did* review a machine-class PR, its outside-diff-range findings — which carry
> no thread and are therefore invisible to every other gate — would have been
> dropped. `CR_APP=0` remains the right manual escape hatch for a human who has
> looked at the PR; an automatic classifier must be narrower than one.

**Neither arm is a label, a title marker or a body token** — a marker an
arbitrary author can set would be a one-line CR bypass for any code PR, which is
worse than the drift it fixes. Each is derived from something a code PR cannot
cheaply fake:

- **dependabot** — GitHub's own `author.is_bot` *and* a dependabot login. A human
  account cannot set `is_bot`, and cannot open a PR as an App.
- **graph-publish** — the **diff shape**: *every* changed path must be one of the
  two tracked `graphify-out/` artifacts. Not *both present* — when only
  `graph.json` actually changed, the publish PR is a single file and is still in
  the class. A PR carrying any code touches at least one path outside that
  two-element set and is therefore never in the class, whatever it labels or
  titles itself.

Any unreadable, erroring, sentinel-less **or truncated** classifier probe returns
"not the class" and leaves the gates armed: the emitted path count must equal the
count the probe advertised, so a partial file list can never read as a complete
one. The controls live in `scripts/test-check-ci.sh` (cases `2278-c` … `2278-r`):
the artifact pair *plus* one code path still fails closed, a `dependabot` login
without `is_bot` is not the class, a file literally named `*` cannot glob its way
in, a truncated list fails closed — and on a PR that IS in the class, unresolved
threads, a red check, `CHANGES_REQUESTED`, a failed or pending App status, and an
outside-diff body finding all still block.


**Cross-repo:** the probe describes the local clone, so `cr_merge_gate` refuses
to apply the local answer to a foreign `gh pr merge --repo other/thing` target —
it holds no signal for that repo, so it does not gate it. A *malformed* `--repo`
value is not treated as foreign; it falls through to the rc=3 re-anchor path, or
a quoted `--repo` would silently disable the gate.

**Caveat — `CR_PROFILE=none` is overloaded.** It is a critic-panel *profile*
("claude-only review", `.env.example`) AND, since the status gate, the CodeRabbit
merge-gate opt-out read here. So choosing claude-only review also silently drops
this gate. The per-repo arming preserves that coupling rather than widening it; `CR_APP`
is the unambiguous availability switch.

**Bypass:** `CR_MERGE_GATE_OK=1` set in the shell that LAUNCHED Claude (session-sticky, like the other block-* hooks); arming precedence (`CR_PROFILE=none`, then `CR_APP`, then repo-scoped `himmel.coderabbit`, default disarmed) is in `cr_app_state`, `scripts/lib/coderabbit-available.sh`.

**Delivery:** shipped via the **himmel-ops plugin `hooks.json`** (same
exec-if-exists `$CLAUDE_PROJECT_DIR` pattern as `block-docker-privesc` /
`block-merged-pr-commit`); live only after `/himmel-ops:himmel-update` (marketplace
re-sync) + a fresh session.

Paired artifacts: `scripts/lib/review-merge-gate.sh` (predicate),
`scripts/lib/coderabbit-signal.sh` (the ONE reader for CodeRabbit's verdict — shared with
`ci-green-gate.sh` and `check-ci.sh`, so all three agree on the bot's identity by
construction), `scripts/lib/test-cr-merge-gate.sh` and
`scripts/hooks/test-block-unresolved-cr-merge.sh` (smoke suites).

### CodeRabbit: local CLI for internal work, the App for outside PRs

**Operator ruling 2026-12-14 (supersedes the 2026-09-07 CLI retirement ruling
below).** Internal Himmel work is reviewed by the local adapter,
`node scripts/cr/coderabbit-local.mjs [--base <ref>]`, which
`scripts/cr/panel-first-pass.sh` starts beside the critic panel (see below), and the trigger hooks
post no App comment on an internal Himmel PR (same-repo head on
`yotamleo-org/Himmel`). Outside-contributor PRs, other armed repos, a manual
`@coderabbitai review` and the unresolved-thread gate are unchanged. A PR whose
origin cannot be read still gets the trigger.

The adapter reviews only the committed `merge_base..HEAD` diff of a clean
checkout, from a private worktree pinned at that head, never `--use-credits` and
never extra context. A `.salus` marker anywhere in the base or head tree refuses. The egress matrix
admits `himmel-code` only; salus, luna, handover state, adopter repos, operator
repos and the Jira mirror are refused. It reads live quota, takes one lock per
station, caches completed results by input hash and keeps a rate-limit retry
window. It reports `completed`, `incomplete` or `unavailable`; neither of the
last two is a clean review. It is advisory and is never trust-judge evidence.

**In the review round.** A panel round on a branch starts the adapter with the
round's base; a `--pr` round, a carried head, a declared single-family review and
`CR_PROFILE=none` do not. The runner prints the panel report first, then waits up
to 600 s from the start and ends the adapter's process group. It prints one line,
`coderabbit-local: reviewed at <head>: <n> findings` or `not reviewed at <head>:
<reason>`, and lists critical and major points under `## CodeRabbit (advice)`.
The list holds no marker and adds nothing to the critic ledger. A held lock is
waited for, up to 9 minutes; then the review reads `busy`.

**The count.** The adapter writes its own file,
`<git-common-dir>/cr-coderabbit-reviews.jsonl`: one row when it starts, one when it
ends, with the head and either the findings by rank and line or the reason it did
not run. A head with only the start row counts as `interrupted`. No gate reads the
file. `bash scripts/cr/cr-scores.sh --since <ISO time>` prints the per-head count
under the other reviewers' tables; `node scripts/cr/coderabbit-count.mjs` prints
it alone.

**Operator ruling 2026-09-07 (superseded): the GitHub App is the CodeRabbit
surface. There is no CLI.** The `coderabbit-review` wrapper (the CLI wrapper) and
`coderabbit-gate` (the `/pr-check` conserve-or-run gate) are
DELETED, together with `CODERABBIT_BIN`, `CODERABBIT_WSL`,
`CODERABBIT_TIMEOUT_SECS`, `CODERABBIT_CLI_DISABLE` and `CODERABBIT_ALLOW_WSL`.
Arming the CodeRabbit CLI was closed won't-do.

**Why.** The CLI was a second charge against the SAME rate-limited CodeRabbit
account for a signal the App already posts on the PR — and worse, each
CodeRabbit-driven fix round it forced also cost an extra **paid codex panel
row**, because the cross-model marker gate needs a non-Claude availability row
at the NEW head. Findings are commented on and tracked where they belong: on
the PR, in GitHub.

**What replaces it: nothing, pre-PR.** The critic panel and the codex
adversarial pass carry `/pr-check`; CodeRabbit enters after `gh pr create`.
That is a real change in coverage for a repo with no App — such a repo now gets
no CodeRabbit signal at all, which is the accepted cost of the ruling. It does
not weaken the merge gates above, because those were always keyed on the App.

**What the App owes, and who checks it** — CodeRabbit is best effort:
one reviewer beside the local critic panel, never waited on.
The push/PR hooks PRODUCE its trigger (3) on PRs that are not internal;
`scripts/check-ci.sh` is the post-PR BACKSTOP that reads the head's thread
state and CI, and prints the App's own status as a NOTE. The structural
backstop for the rule itself is `scripts/hooks/check-cr-best-effort.sh`
(pre-commit): a tracked line that names CodeRabbit and schedules, queues or
holds work on it fails the commit, with one same-line escape
(`cr-best-effort-ok: <reason>`) for quoted history. Seven finished PRs sat ~7 h
on 2026-09-21 because docs and memory taught "one review per hour, sequence
the opens"; that was the second drift, so the rule became a gate.

1. **Zero unresolved review THREADS. A green check-run is NOT clean.** The
   thread query is the truth. `gh pr checks` reads `statusCheckRollup`, which
   merges check-runs and statuses and says nothing about whether anyone resolved
   what CodeRabbit wrote: PR #2209 carried **six unresolved CodeRabbit threads
   under a `pass` rollup** on 2026-09-06. `check-ci.sh` exits 3 on unresolved
   threads, and that gate is NOT availability-keyed — it is generic and blocks on
   any reviewer's unresolved thread, human included. A CodeRabbit finding that
   EXISTS — a thread, or an undisposed outside-diff body finding
   (`cr_body_gate`), including one posted at a PRIOR head when the current
   head carries no review at all — blocks exactly like a human's. Best effort
   covers absence only: a review that is rate-limited, silent or
   not yet posted never holds the gate; a finding that was posted always does,
   until it is dispositioned in the CR ledger at the head it was posted at.
2. **Its commit status is informational.** CodeRabbit posts a commit
   **status**, never a check-run (verified live on five PRs — see
   `scripts/lib/coderabbit-signal.sh`), so it is matched by creator id, not display name.
   `absent`, `pending`, `paged`, `skipped` (a `success` whose description reads
   `Review skipped: automatic reviews are disabled`) and a stale
   review anchor are all the same thing to the gate: a NOTE naming the state,
   then the thread gate above. The reader arms only on a repo armed
   with `git config --local himmel.coderabbit true`; unarmed, it
   is silent. A `failure` / `error` status is a NOTE too — what the App found
   reaches the gate as threads and body findings, not as a status colour.
   <!-- mem:8d778d568d0f -->
3. **One trigger per head, from CI, never from a session.** `auto_review` is
   off in `.coderabbit.yaml`, so the review runs on an explicit `@coderabbitai
   review` comment that `scripts/hooks/trigger-cr-on-pr-create.sh` and
   `trigger-cr-on-push.sh` post structurally — a head move DISCARDS the
   in-flight review, so the post follows every push. `cr_trigger_repo_armed`
   (in `scripts/lib/coderabbit-trigger-ledger.sh`) gates that comment so the
   harness never summons the bot onto a repo it does not own the CR gate for.
   That post is the whole of the harness's relationship with the App's rate
   limit: nothing counts, rations or sequences reviews, and `check-ci.sh`
   requests none of its own (the `--escalate` full-review path is retired).

**Self-check before push.** Commit, then run from your worktree root:
`node scripts/cr/coderabbit-local.mjs --base origin/main`. stderr says `PASS`, `FAIL` (with each critical or major finding) or
`NOT REVIEWED (<reason>)`; stdout carries the findings as JSON. Exit 0 pass,
2 fail, 3 or 4 not reviewed.

### Codex adversarial pass — re-armed on high-risk diffs only, once per branch

**The one-suite-run invariant.** The after-report's `== Summary ==` PR comment
is the ONE suite-run artifact any PR gate consumes — nothing in the merge or
CR path re-runs `scripts/ci/run-shell-tests.sh` against a head that already
carries one. `scripts/chief/base-status.sh:257-316` is the implementation:
it reads the after-report Summary keyed by head SHA + fence scope and refuses
to certify a fence PASS unless a Summary exists at that exact head, is not
`TRUNCATED` (a budget-expired run), was not filtered by `--changed-since`, carries
a parseable `FAIL: N` count, and its `scope:` line actually covers the fence
being certified — any of those failing reads PENDING, never a silent pass.
This is a description of an invariant the code already enforces, not a new
gate: no reviewer, critic, or CR lane in this repo — including the pass below
— has ever re-executed the suite; each one reads (or fails to read) the same
Summary artifact.

**Removed.** The codex adversarial `/pr-check` pass
(`codex-adv-kickoff.sh`, `codex-adv-harvest.sh`, `codex-adv-completion-check.sh`,
`run-codex-adversarial.sh`) is deleted. It had sat dormant
(nothing in the repo set `CODEX_ADV_OK`), drew on the same OpenAI subscription usage budget as the
panel's `codex` critic, and agreed on 6% of its findings against 23% for the
panel `codex`. The "it re-runs the suite" hypothesis was disproved
by the keep-or-retire audit (the companion runs `sandbox: "read-only"` with
`approvalPolicy: "never"`), and the flip-it-on question was decided
REMOVE by the operator on 2026-09-29. Gate 3b no longer accepts a `codex-adv`
availability row: a legacy row of that name is not cross-model evidence, so
the panel's own non-Claude rows are the only source.

### Main CI cadence — after a merge, one run at a time

`main-full.yml` starts `ci.yml` at every tenth merged commit, and once a night if main moved. One run goes at a
time and only the newest waits behind it; a running one is not cancelled.
`gh workflow run ci.yml --ref main` starts it by hand. A pull request does not start it. The night
keeps the full guard-corpus replay (`proofs-nightly.yml`).

- **A break can span ten merges and more.** The run's "Merge range since the previous main run" step summary
  lists `git log --oneline <previous completed sweep>..<sha>` (best effort).
- **A merge with no run at its sha is unknown, neither red nor green**; most
  merges have none. The red signal is the newest completed
  run on main
  (`main-sweep-red.yml`). The issue
  records the writing run's id and an older run never closes or refreshes it.
  `cut-tag.sh` refuses with `gh workflow run ci.yml --ref main` named when no run
  or no check-run exists at the sha.
- **Tag cuts** need a run at the exact tip, green,
  before `cut-tag.sh`.

### CI-green merge gate

Runs on the SAME `gh pr merge` path as the CodeRabbit gate above, one step
after it: blocks the merge while the target PR's **head SHA is not green** —
the **latest** run of any **non-CodeRabbit** check is red (completed with any
conclusion other than `success`, `neutral` or `skipped`) or still pending
(`status != completed`), or the latest **non-CodeRabbit** commit **status** of a
context is anything but `success`. It reads every page of the head's check-runs
(`filter=all`) and statuses, 100 per page, at most 5 pages each. The latest run
of a check is the one with the largest id among runs with the same name, app,
event, workflow and head repository (read from the head's workflow runs; a run
whose workflow is unknown is judged within its own check suite, and a run with
no numeric id, app id or suite id on its own). A `skipped` latest run never
clears an earlier red: the newest non-skipped run of the check decides. The
latest status is the largest id per context. So a re-run that went green clears
the earlier red, and a newer red, queued or running run blocks. This repo has **no branch
protection**, so GitHub will not otherwise block a merge over red/pending
CI — this gate is the structural "ready to merge ⇒ green" enforcement
(operator rule 2026-07-15; structural > instructional; the
green-gate that true auto-merge in armed chains needs). CodeRabbit is excluded here on
purpose — the CR gate above owns it — so this gate never double-blocks nor
false-blocks on a hung CodeRabbit review. **The status-gate fix:** that exclusion only
became real then. It was written against CodeRabbit *check-runs*, which
CodeRabbit never posts (it posts a commit **status**), while its real status rode
the *combined* `/status` aggregate straight into this gate's pending block — so
the gate false-blocked on exactly the signal it documented that it ignored. It
now reads the `/statuses` LIST endpoint and excludes CodeRabbit by **creator
identity** (`creator.id`, shared with the CR gate via `cr_signal_bot_id`).

The signal is `ci_green_gate <pr-selector> [<owner/repo>]` from
`scripts/lib/ci-green-gate.sh`. It is wired into **the same
`block-unresolved-cr-merge.sh` PreToolUse hook** (reuses that hook's
adversarially-hardened selector extraction; a block prints
`block-red-ci-merge: …` to stderr and exits 2) AND into
`scripts/handover/pr-merge.sh` before its mergeability poll (a block there
exits `pr-merge.sh` with code **6**, distinct from the CR gate's 5 and a real
merge failure's 4).

**On Bitbucket Cloud** `pr-merge.sh` runs `bb_forge_ci_gate` instead: every build status
on the PR head (the CLI's `pr statuses`, which carries Pipelines and external CI alike)
must be `SUCCESSFUL`. A failed, stopped, running or unrecognised status blocks (exit 6),
and so does an unreadable or truncated list: this gate fails **closed**, unlike the
GitHub gate. A head with no statuses at all is allowed with a note, as a checkless
GitHub PR is. Bypass: `CI_MERGE_GATE_OK=1`. The gates read the head `pr-merge.sh` pinned
first; `bb_forge_pr_merge` re-reads it just before the merge and refuses (exit 4) if it
moved or cannot be read. Bitbucket's merge API has no server-side head pin, so a push
landing between that re-read and the merge request is the one window left open. The
pinned value is the abbreviated hash `pr get` returns, not a 40-hex SHA. Reading
Pipelines runs themselves and a live Bitbucket end-to-end proof are not built yet.

**Fail-OPEN posture:** deny ONLY on positive red/pending evidence. `gh`/`jq`
missing, an API/parse error on a list's first page, and a genuinely **checkless PR** (zero check-runs AND
zero commit statuses) all exit **0**, and an unresolvable selector (`gh pr view`
failure) exits **3** — allow, but re-anchorable, so the PreToolUse hook retries
once with the cwd branch rather than letting a mis-tokenized selector dodge the
gate (coderabbit-4; top-level consumers treat any non-2 rc as allow). Every
fail-open path emits a ``ci-green-gate: degraded (<why>) - failing open`` stderr
note — never a false block on a repo/branch with no CI.
**Exception:** an incomplete read is NOT fail-open — an API or parse error on
any page after a list's first, a 5th full page, fewer check-runs read than
GitHub's `total_count`, or (when the statuses span more than one page) fewer
status contexts read than the combined `/status` count **block** (rc 2,
`CI read incomplete`), because a red one may sit on the unread part and a merge
gate must not certify green from a partial view. A head whose workflow runs
cannot be read is judged per check suite (a `note:` line, never a `degraded`
one), which can only block more.

**Bypass:** `CI_MERGE_GATE_OK=1` in the LAUNCHING shell (independent of the
CR gate's `CR_MERGE_GATE_OK`; NOT coupled to `CR_PROFILE`).

Paired artifacts: `scripts/lib/ci-green-gate.sh` (predicate),
`scripts/lib/test-ci-green-gate.sh` and the shared
`scripts/hooks/test-block-unresolved-cr-merge.sh` /
`scripts/handover/test-pr-merge.sh` (smoke suites).

### `block-lesson-enforcement-writes.sh` — lesson-loop write-fence

Fires on `Edit|Write|MultiEdit|NotebookEdit|Bash|PowerShell`, but only when
`HIMMEL_LESSON_LOOP=1` is set — the self-evolving lessons→tickets/draft-PR
loop is PROPOSE-ONLY, and this hook is the delivery surface that
structurally denies it enforcement-path writes: the agent file-tool surface
(`Edit`/`Write`/`MultiEdit`/`NotebookEdit` `file_path`/`notebook_path`,
exhaustive — the exact path is always in hand) plus the Bash/PowerShell
`command` surface, which as of **round 4 inverted from a
deny-list of write-shaped verbs to an allow-list of proven readers** —
rounds 1–3b kept enumerating one more write shape per adversarial review round
(glued redirects, attached `-t`, PowerShell aliases) with no sign of
convergence, so round 4 flips the default: a closed set of command-position
verbs PROVEN read-only (`cat`/`grep`/`ls`/`diff`/`wc`/`sed` without `-i`/
`find` without `-delete`/`-exec`/git read-verbs/script-executing
interpreters/PowerShell readers like `Get-Content`/`Select-String`/...) is
exempt from operand checking; every OTHER verb — `ln`, `truncate`, `mkdir`,
any PowerShell writer or its built-in alias, or a tool this fence has never
heard of — has every operand scanned as a write-target candidate, so new
write shapes no longer need individual enumeration. Two mechanisms sit
outside the verb check: redirect targets (`>`/`>>`/glued forms/`dd`'s
`of=`) always deny regardless of verb, and the git hook-routing shape-deny
(`core.hooksPath`/`include.path`/`includeif.*`, any of `git config`/`git
config --unset`/`git -c key=...`, each token stripped of one layer of
quoting before matching) runs unconditionally per clause. One deliberate
behavior change: the old `cp`-source read carve-out is gone — `cp` is not
proven read-only, so its source operand is a candidate too now (use
`cat`/`grep` to inspect an enforcement file instead of `cp`-ing it out).
**Round 5 closed four finite gaps in the round-4 model:**
(1) the interpreters are no longer unconditionally exempt — an inline-eval
flag (node/bun/deno `-e`/`--eval`, python `-c`, bash/sh `-c`, pwsh
`-Command`/`-c`/`-EncodedCommand`) makes the interpreter NOT exempt, and
the clause's raw text is scanned for an enforcement-path signal instead
(`python -c "open('scripts/hooks/x.sh','w')"` now denies; `python -c
"print(1)"` still allows; executing a script FILE — `bash
scripts/hooks/test-x.sh` — is still exempt); (2) the git hook-routing
shape-deny now resolves its git-clause head through the same
wrapper-skipping walk the general classifier uses, closing `command git -c
core.hooksPath=X commit`/`env git config --add include.path X`/`sudo
git ...`/`timeout N git ...`; (3) the standalone fd-prefixed redirect form
(`N>`/`N>>`) now accepts any number of digits, not just one; (4) the
leading `VAR=val` assignment skip accepts any letter-case, not just
lowercase. Full model + per-entry rationale:
[`docs/internals/lesson-provenance.md`](lesson-provenance.md#write-fence-deliverable-3).
Bare relative operands remain candidates regardless of `is_path_like`
(round 2, unchanged), anchored to the payload cwd. Every other session
exits before any parse — zero always-on cost.

**Fail-CLOSED once active (deliberately, not the NARROW fallback some
sibling fences use):** with `HIMMEL_LESSON_LOOP=1` set, a missing `jq`,
malformed stdin JSON, or a missing fence sibling
(`scripts/guardrails/lesson-write-fence.sh`) all DENY — a fully-automated
loop worker has no human to mis-serve by refusing. Delegates to
`scripts/guardrails/lesson-write-fence.sh`, which classifies against the
deny-list policy `scripts/guardrails/enforcement-paths.json`; both the
posture and the deny-list classes are documented in
[`docs/internals/lesson-provenance.md`](lesson-provenance.md#write-fence-deliverable-3).

**Delivery:** shipped via the **himmel-ops plugin `hooks.json`** (same
exec-if-exists `$CLAUDE_PROJECT_DIR` pattern as `block-docker-privesc`);
live only after `/himmel-ops:himmel-update` (marketplace re-sync) + a fresh session.
The plugin command itself fails CLOSED (exit 2) if the project hook script
is missing while `HIMMEL_LESSON_LOOP=1` (a stale checkout mid-loop), and
stays a no-op otherwise — round-3 CR fix. The codex-lane
delivery (`.codex/hooks.json` → `run-hook.{sh,cmd}` → `codex-hook-adapter.sh`)
already failed closed on a missing guardrail script before this fix (its
own precondition check), so it needed no change.

Paired artifact: `scripts/guardrails/test-lesson-write-fence.sh` (111
checks).

### `guard-implementor-dispatch.sh` — lane-routing dispatcher guard (composed with the usage budget guard)

Fires on `Agent`. Structural enforcement of the second-drift lane-routing
rule: worker 31 routed four implementation workers through ordinary Agent-tool
Claude subagents while an external lane's entry points were available, consuming
the scarce Claude subscription usage budget and bypassing the flow-run ledger.

**Policy decision: HARD BLOCK, not warn-only.** This matches
`block-backend-tier.sh`: after two recorded prose drifts, another warning is
not enforcement. The guard refuses only when it can positively establish BOTH
that the dispatch is implementation-shaped and that a suitable external lane
is currently available. The refusal is one line and names the concrete command
(the lane's dispatcher invocation) because the original failure was not knowing the dispatcher
entry point; a bare "use a lane" refusal would reproduce the stall.

**Classification:** the hook reads both Agent `description` and `prompt`.
Direct implementation words (`implement|fix|land`), worktree paths, ticket IDs,
and commit/attestation instructions are signals. Explicit read-only
research/exploration/investigation/review/planning remains allowed, including a
ticket or "how to fix" mention, unless the brief transitions to action (for
example "investigate and then implement") or includes worktree/commit/trailer
instructions. Read-only agent types and the lane-wrapper
agents are exempt. This conservative posture is intentional: over-blocking an
orchestrator is worse than missing a cost-routing nudge.

**Availability:** the hook invokes the existing
`scripts/lanes/resolve.mjs --json` resolver, so `lanes.json`, machine probes,
local profile suppression, and `LANES_REGISTRY` test overrides remain the
single source of truth for registry availability. A registry-available lane
must also be RUNNABLE before the guard refuses toward it: `bun` must be on
`PATH` and the lane's `scripts/telegram/spawn-<lane>.ts` dispatcher must exist
on disk. An unrunnable lane is skipped with a warning; the registry lists no
external lane this guard routes to today. No suitable lane, an unrunnable
lane, missing bun/jq/node/resolver, a missing dispatcher script, malformed
hook input, resolver failure, or invalid resolver output all fail OPEN and
allow the Agent dispatch — the orchestrator is never stranded on a command
that cannot execute.

**Retained usage budget policy:** when no lane is available (registry-
absent or unrunnable), the guard falls through to the pre-existing usage budget-aware
cost guard instead of allowing unconditionally. `IMPL_GUARD_HARD` (default 80)
and `IMPL_GUARD_WEEKLY_HARD` (default 100) refuse at their respective usage budget ceilings.
A weekly budget override validated by `scripts/lib/usage-lift.sh` raises weekly HARD to 100;
a standing override also raises five-hour HARD to `CADENCE_USAGE_MAX_PCT` (default
100). Explicit `IMPL_GUARD_*` overrides win; invalid overrides retain their
original defaults. Invalid/unreadable lifts warn and retain defaults; absent
lifts retain the existing policy and refusal message. WARN is unchanged.
The guard refuses an eligible implementor-shaped dispatch outright; `IMPL_GUARD_WARN`
(default 65) attaches a visible warn-only notice instead of blocking. Both require a
fresh `IMPL_GUARD_CACHE_PATH` usage cache (default max age 300s) and a
provably live `five_hour.resets_at` window — a missing/unparseable
`resets_at` downgrades a HARD hit to the WARN notice, and an expired window
allows outright.

**Audited bypass:** `IMPL_GUARD_OK=1` (deliberate carve-out) or
`IMPL_GUARD_DISABLE=1` (kill switch), set in the LAUNCHING shell and
session-sticky. Every use warns and appends a JSONL audit row to
`~/.claude/lane-routing-guard/overrides.jsonl` (`IMPL_GUARD_LOG` is the test
seam). A per-call env prefix does not reach the hook process.

**Delivery:** shipped via the **himmel-ops plugin `hooks.json`** (matcher
`Agent`, same exec-if-exists `$CLAUDE_PROJECT_DIR` pattern as
`block-docker-privesc`); live only after `/himmel-ops:himmel-update` (marketplace
re-sync) + a fresh session.

**Reviewed-round guard, extended here:** this hook is also the
Agent-dispatch chokepoint for the AFK-loop reviewed-round guard
(`countReviewedRounds`/`checkRoundGuard` in `scripts/telegram/round-guard.ts`),
via a CLI entry point on that same script (`bun round-guard.ts check --cwd
<dir> [--branch <name>] --task-file <path>`) — never a shell
reimplementation, so exactly one predicate backs this hook. Thresholds are unchanged:
`ROUND_WARN_THRESHOLD` (2) allows with a substantive `INVARIANT:` section;
`ROUND_ESCALATE_THRESHOLD` (3) refuses the cheap lane unconditionally (no
`--rounds-override` is wired here, so there is no unblock at 3+ rounds at this
chokepoint). Runs after every exemption above it (read-only/research,
orchestrator-harness). A dispatch with no `cwd` is 0 rounds and allowed
(no identity to check); once a `cwd` is given, a runtime failure of the
predicate itself (bun/script missing, unclean exit) fails **CLOSED** —
`IMPL_GUARD_DISABLE=1` is the only bypass, there is no INVARIANT-shaped
escape for this failure mode.

### `guard-chief-dispatch.sh` — chief/worker dispatch fence

<!-- mem:c8ba25c12e69 -->
Fires on `Agent`. Structural enforcement of standing operator ruling 20:
PR/ticket-shaped work dispatched FROM A CHIEF must go to a
DETACHED T3 Code thread with a mission doc (`t3_thread_launch` or `delegate_task`),
never an in-process Agent-tool subagent — those die with the parent, are not
relaunchable, and dump their reports into parent context. This is the
CLAUDE.md "second drift" escalation: the ruling stood verbatim in its own
handover chain and still drifted twice.

**Policy:** deny only when the session is CHIEF-shaped AND the dispatch's
`description`/`prompt` match markers from at least TWO DISTINCT ship-flow
marker families — `worktree` (`.claude/worktrees`, `clean-garden.sh`,
`git worktree`, `/worktree`, "create a worktree"), `pr-open` (`gh pr create`,
"open a/the PR", `gh pr edit`), `cr-gate` (`/pr-check`, "CR-clean",
`clear-cr-marker`, "CodeRabbit"). A single-family match never denies — that
conjunction is the false-positive budget keeping bounded read-only research
frictionless. `subagent_type: Explore` always allows, and `judge-ro` allows while `.claude/agents/<id>.md` pins exactly
one `tools:` line, `tools: Read, Bash`, `tools: Read, Bash, Write` or `tools: Read, Bash, Write, WebFetch, WebSearch` (each also accepted with `Grep, Glob` after `Read`), the same structural
read-only lane: [`guard-judge-write-scope.sh`](#guard-judge-write-scopesh--judge-ro-write-fence) confines that Write
to `.md`/`.txt` files directly in a judge dir `judge-dir.sh` made. Any other grant (`Edit`, `MultiEdit`, `NotebookEdit`) costs the lane.
`brief-drafter` is a separate allowance for drafting worker briefs: it allows
while `.claude/agents/brief-drafter.md` pins exactly `tools: Read, Write, Edit,
Bash` or `tools: Read, Write, Edit, Bash, WebFetch, WebSearch`, and each such dispatch is appended to the `CHIEF_DISPATCH_LOG` audit log
as `brief-drafter-dispatch`, best-effort: a failed write never blocks the
dispatch. These three subagent types are the
ONLY carve-outs. `guard-implementor-dispatch.sh` exempts `Explore` and
`judge-ro` the same way, on the same tools check.
There is deliberately no prompt-text read-only declaration carve-out: three
review rounds each added one and each leaked it a different way (a partial-scope
aside, an output-shaped phrase, a mode declaration governing a subordinate
clause rather than the whole dispatch), so it was removed rather than
patched a fourth time. A genuinely read-only dispatch uses `Explore` or
`judge-ro`, or the
audited `CHIEF_DISPATCH_OK=1` override below.

**Chief detection (fail-open — unknown means NOT a chief):**
`HIMMEL_SESSION_ROLE=chief` (case-insensitive; any other non-empty value
decides NOT a chief immediately) in the launching shell — the PRIMARY, exact
signal. Failing that, a bounded head-read of `transcript_path`'s first user
turn, scoped to the FIRST handover-doc path named in it (the launch prompt
loads exactly one doc, and it is the first path named — a later mention,
e.g. a mission doc naming the chief's own doc further down the same
turn, does not count): chief-shaped only if that first path's basename
matches `*-chief.md`.

**Audited bypass:** `CHIEF_DISPATCH_OK=1` (deliberate carve-out) or
`CHIEF_DISPATCH_DISABLE=1` (kill switch), set in the LAUNCHING shell and
session-sticky. Every use warns and appends a JSONL audit row to
`~/.claude/chief-dispatch-guard/overrides.jsonl` (`CHIEF_DISPATCH_LOG` is the
test seam).

**Delivery:** shipped via the **himmel-ops plugin `hooks.json`** (matcher
`Agent`, second entry alongside `guard-implementor-dispatch.sh`); live only
after `/himmel-ops:himmel-update` (marketplace re-sync) + a fresh session.

### `block-unexpanded-file-path.sh` — a file-tool path the tools would change

A PreToolUse hook, FIRST on the `Edit|Write|MultiEdit|NotebookEdit` and `Read|Grep`
chains of `.claude/settings.json` and on the `edit_file`, `write_file` and `read_file`
chains of `scripts/hooks/antigravity-hook-adapter.sh`, and a `MUST_RUN_CHAIN_MEMBERS`
entry, so a timeout, kill or crash of it denies the chain. Claude Code rewrites a
`file_path` or `notebook_path` (trim, `~` expansion, normalisation) before the hooks
see it only when it is at most 4096 UTF-16 units, and a Grok, Grok Build or Antigravity
call gets no rewrite at all. A raw path then reaches the guards behind this one, while
the tool still trims and expands it before it writes or reads.

- It denies each present `file_path` and `notebook_path` that is not a string, is over
  4096 UTF-8 bytes (`MAX_FILE_PATH_BYTES`), or is not in the form the tools leave
  unchanged: a leading `~`, a first or last character from the JavaScript `trim()` set
  (the 25 code points of `scripts/hooks/fixtures/js-trim-set.txt`), a U+0000, a `//`,
  or a `.` or `..` segment.
- A relative path in form and a trailing `/` are allowed: the guards behind it resolve
  a relative path against the cwd themselves. A payload with neither field is allowed.
- It fails closed: no `jq`, an unparseable payload or no verdict denies.

Every deny names its class, the remedy and the bypass. Bypass (single run, operator
only, set in the launching shell): `UNEXPANDED_FILE_PATH_OK=1`, tier `floor`. It also
reopens the raw-path gap of every file guard behind this one. The Antigravity adapter
strips every `*_OK` switch today, so the switch does not reach the guard in that lane
until that strip is removed.

### `guard-judge-write-scope.sh` — judge-ro write fence

A PreToolUse hook, second on the `Edit|Write|MultiEdit|NotebookEdit` chain (after
`block-unexpanded-file-path.sh`) and a `MUST_RUN_CHAIN_MEMBERS` entry. `judge-ro` carries the `Write` tool so it can record
its own evidence file: a Bash heredoc, `printf` or `tee` of that evidence is refused by
the Bash text guards, which read the body. The fence keys on the payload's
`agent_type`, which Claude Code sends inside a subagent call.

- `agent_type` is `judge-ro` or `<plugin>:judge-ro`: it denies every tool but `Write`,
  and a `Write` anywhere but one `.md`/`.txt` file directly in
  `claude-<uid>/j<PR>[a-z]/` under the disk temp root (or the legacy scratch root), under a 0700 root this uid owns, in a judge dir
  `scripts/judge-dir.sh` made (a regular `.holder`) that no verdict has released
  (`.verdict-written`), reached through no symlink. It does not bind a judge dir to one
  judge: `.holder` names the holding process, which in-process judges share with their chief.
- A subagent payload (`agent_id` set) with no `agent_type` is denied: it cannot be
  scoped.
- Any other caller: exit 0, no output. The fence never prints an allow, so the rest of
  the chain decides exactly as before.

It parses no shell text and fails closed for a judge payload (no `jq`: a payload naming
`judge-ro` is denied). The deny names `bash <primary checkout>/scripts/judge-dir.sh <PR>`,
then a Write of `<that dir>/evidence.md`. Bypass (single run, launching shell):
`JUDGE_WRITE_SCOPE_OK=1`.

### `guard-chief-foreground.sh` — the chief runs long kit scripts in the background

A foreground run of a slow chief-kit script blocks the chief's turn for minutes
and every worker's `SendMessage` queues behind it. Fires on `Bash`, only when
`HIMMEL_CONSOLE_DOC` is set (`headed-arm.sh` exports it into a `--role chief`
session, but a worker launched from a chief can inherit it) and the resolved session
name ends in `-chief` or `-console` (an unresolvable name is allowed), and denies a command that runs a script
named in `scripts/handover/chief-kit/long-running.txt` unless
`tool_input.run_in_background` is true. The deny message gives the re-issue shape.
A command that names no listed script exits at once. Otherwise the command is read
through the shared command model (`scripts/lib/bash-ast.sh`): a position runs a listed
script when its program is listed, when a shell or `node`/`bun`/`python` is given it as
its script word, or when a runner (`timeout`, `nice`, `setsid`, ...) takes it as an
argument, so a quoted path and a run behind `env`, `exec`, `bash -c` or `eval` count,
and a grep or cat that names a script is allowed. A quote-aware regex also reads the
command through every runner the model lists, for a position the model cannot see into
that names a listed script and whenever the model cannot answer (no `shfmt`, a parse
failure, a timeout): a workflow nudge falls back to the regex there. Each guard that calls
`bash-ast.sh` picks its own answer to rc 2 (`shfmt` or `jq` missing) and rc 5 (the model ran
past its time bound): it denies, or it reads the command with an older scan of its own, as
`guard-bus-store.sh` and `guard-pr-check-literal.sh` do. That bound must stay inside the hook runner's
member window; a standalone hook with its own entry timeout caps it with `BASH_AST_MAX_S`.

A **detached** run (`&`, `coproc`, `nohup`, `setsid`, `systemd-run`) is denied even with
`run_in_background: true`: the harness wakes the chief only when the command itself
exits, so a detached run's output and wake reach no reader, and a detached
`chief-wait.sh` holds the one-waiter lock. Its message starts
`You are a CHIEF session running a long chief-kit script (<name>) DETACHED — DENIED.`;
the foreground message keeps `in the foreground — DENIED`. Both begin with the prefix
`worker-digest.ts` classifies. A workflow nudge: fails open on missing `jq` or an
unparseable payload.

**Bypass:** `CHIEF_FG_OK=1` in the LAUNCHING shell, session-sticky.

**Delivery:** himmel-ops plugin `hooks.json` (matcher `Bash`), the same lane as
`guard-chief-dispatch.sh`.

### `guard-chief-kill.sh` — a chief never ends a session it cannot see

A bare `kill <konsole pid>` ended 20 workers at once: the window was the
parent of every later worker tab. This guard fires on `Bash`, only when
`HIMMEL_CONSOLE_DOC` is set and the session's own `-n` name ends in `-chief` or
`-console`; a name it cannot resolve is held to the chief rule (a fence fails closed), which
never refuses a kill of a pid with no live claude in it. A worker and an unset
`HIMMEL_CONSOLE_DOC` change nothing.

The text decides only whether a command is understood; the deny about a pid rests on
`/proc`. The command is read through `guard_unwrap` (quotes removed, wrappers dropped,
`bash -c` and `eval` bodies, to the lib's depth cap), and every rendering is checked for a
kill word: `kill`, `pkill`, `killall`, `snice`, `fuser`, a word starting `kill-` or
`terminate-`, alone or as the last part of a path. A text with a kill word passes only when
every occurrence is the command word of a plain `kill` (`kill`, `/bin/kill`, `builtin kill`,
behind `env`, `sudo`, `timeout`) whose arguments pass: `-l`, `-L` and signal `0` are probes,
`%n` is a job, the session's own pid passes (`$CLAUDE_PID` only while the name `CLAUDE_PID`
appears nowhere else in the text, or the decimal equal to it), and a decimal pid passes when
neither it nor any live descendant is a claude (`proc_descendants_live` and `claude_sessions`
over `${CLAUDE_SESSIONS_PROC:-/proc}`). Targets `0`, `1`, negatives, `$VAR`, `$(...)`,
backticks, a `kill` with no target, an `xargs`-reached `kill`, any text the tokenizer did not
read and any other kill word are refused. `skill` is not a kill word: the binary is absent on the
station and the word is ordinary in himmel (claude skills).

The refusal is `permissionDecision: deny` plus exit 2. It names each live claude
(`claude pid=<n> session=<name>`) or the reason the command was not understood, and points to
`close-wrapped-worker.sh <doc>`, `close-wrapped-worker.sh --reap-window <pid>` and
`stop-worker-processes.sh <scratchpad dir> --live`. It fails closed in a chief session: no `jq`,
an unparseable payload, an unreadable process table or a `claude_sessions` return other than 0
is a deny that says which.

**False-refusal cost.** A command that only mentions a kill word is refused (`git grep kill`,
a Jira or PR text, a `chief-route.ts reply` that quotes `Ran: kill 4242`); the chief writes
`[k]ill`, passes the text by file, or says the action in words. Measured on the last 3000
commit messages (subject and body) on `origin/main` (2026-12-10, read-only `git log`), 176 of 3000 hold a
kill word of the final list as a case-sensitive word (5.9%), and 7 of the subjects; adding `skill`
would have made it 316, so `skill` is dropped. `fuser` has 0 hits.

**Ceiling.** A signal
whose command name never appears as a word (a name built at run time, a language runtime, a
script file) and the non-signal window routes (`systemctl --user stop` of a konsole scope, a
D-Bus close, a window-manager close) are not read.
Platform note: on a `hidepid` mount where `/proc/<pid>` itself is unreadable the kill is
allowed (the station has no `hidepid`).

**Bypass:** `CHIEF_KILL_OK=1` in the LAUNCHING shell, session-sticky.

**Delivery:** himmel-ops plugin `hooks.json` (matcher `Bash`, `--optional --fail-closed-when
"HIMMEL_CONSOLE=1"`), Claude Code only. Spec: `scripts/hooks/test-guard-chief-kill.sh`.

### Lane capability grants

No hook list starts `scripts/hooks/block-terminal-write-fence.sh` any more, so
a grant lifts nothing today; the program stays in the repository. When it is
started, it denies a push, a PR and a network fetch, and the operator can lift **one exact command
shape** of each for a non-Claude lane. Default off: with no `lane_grants` key a
lane is denied exactly what it was denied before. The operator edits the file by
hand; there is no `himmelctl config set` verb.

```json
{
  "lane_grants": { "codex": ["git-push-branch", "gh-pr-create", "net-read"] },
  "lane_grants_origin": "github.com/yotamleo-org/Himmel"
}
```

`scripts/lib/lane-grants.sh` reads `config.json` in the account's `.himmel`
(`_himmel_policy_dir`) and grants nothing unless `$HOME/.himmel/config.json` is
the same file, the file and its directory are not symlinks, are owned by you and
are not group- or world-writable, and the file is one JSON object of the right
types. `git-push-branch` and `gh-pr-create` also need `lane_grants_origin`.

**The Codex and Antigravity lanes.** `.codex/codex-hook-adapter.sh` writes
`himmel_lane: "codex"` into the payload, over whatever it held.
`scripts/hooks/antigravity-hook-adapter.sh` writes `himmel_lane: "antigravity"`
into its `run_command` payload and denies the call if it cannot. It names the
lane only when the call's arguments are within `CommandLine`,
`WaitMsBeforeAsync`, `NotificationTimeoutSeconds`, `IsDaemon` (`false` or `null`
only) and `toolSummary`; any other argument (a per-call directory or `IsDaemon:
true` would be one) leaves the lane unnamed, so no grant applies. No environment
variable names a lane, and a Claude payload never carries the key. The
Antigravity chain also runs `check-cr-marker-on-pr-create.sh` and
`block-fork-sync-pr.sh`, so a granted `gh pr create` meets the same review marker
and fork-sync checks as on Codex. In a salus (patient-data) scope
`block-agy-salus-egress.sh` refuses a push and a `gh pr create`, however many
blanks or tabs separate the words, whatever the grant says. Naming the
lane also makes `net-read` grantable on Antigravity: default off, the operator's
own switch, the same one shape and host lists as on Codex. The T3 PR tools stay
refused; a grant opens only the shell shape. A grant lifts the hook, not a
sandbox. On the Codex **exec lane** the `workspace-write` sandbox keeps the
network off and the checkout's git directory read-only, so a granted push or
fetch still fails there. A full-access T3 Codex thread runs `dangerFullAccess`,
with no such sandbox, so do not treat a Codex grant as inert there.
The Codex sandbox follow-up ticket owns the sandbox side and re-asks the
operator whether Codex gets the fetch grant.

| Grant | The one shape |
|---|---|
| `git-push-branch` | `git push origin B`, `git push -u origin B` or `git push --set-upstream origin B`; `B` is the cwd's current branch and not protected |
| `gh-pr-create` | `gh pr create` with `--head B`, and at most once each: `--title`, `--body` (quoted LF allowed in `--body` only; no CR), `--base`, `--draft`, `--fill` (or their short forms); `origin` is the only remote |
| `net-read` | one `https://` URL to stdout: `curl -q -g` plus only `-sSfg`, `--silent`, `--show-error`, `--fail`, `--compressed`, `-m N`; or `wget --no-config --max-redirect=0` with `-O -` (or its joined forms), optionally `-q`. No `-L`. Hosts: see Fetch host lists below |

The command must be one simple command of literal words: no expansion,
operator, redirect, glob or continuation. Push and PR need `origin` to have
exactly one fetch URL and one push URL (after `insteadOf` and `pushurl`), each
naming the pinned repo, no `remote.origin.push` and no mirror mode.

**Scope.** A grant acts only on work inside the checkout the adapter resolves:
the checkout holding `.codex` for Codex (the himmel checkout, or a
himmel-adopter project), and the himmel primary checkout the Antigravity adapter
resolves. The payload cwd and `CLAUDE_PROJECT_DIR` must resolve
to the same primary checkout.

**Fetch host lists** narrow `net-read` for one lane:

```json
{
  "lane_grants": { "codex": ["net-read"] },
  "lane_grants_hosts": {
    "codex": {
      "allow": ["docs.example.org", "*.githubusercontent.com"],
      "deny": ["tracker.example.org"]
    }
  }
}
```

The default is open: with no list set, every host passes. A lane's list is set
when it has an `allow` key, or a `deny` key with at least one entry; `{}` and
`{"deny": []}` are not set, and `{"allow": []}` is set and lets the lane fetch
nothing. A deny match refuses, even for a host the allow list also holds; with an
`allow` list, every host it does not match is refused. `example.com` matches only
`example.com`; `*.example.com` matches hosts under it but not `example.com`; list
both to cover both. With a list set, the URL's host must be a DNS name or a
dotted-quad IPv4 address (upper case and one trailing dot are accepted and
normalised) and a port, if any, 1 to 5 digits: `127.1`, hex or integer
addresses, `%` escapes, underscores and non-ASCII (IDN) hosts are refused, so
list and fetch the `xn--` form. A malformed list (a value that is not an object,
a key other than `allow` and `deny`, a list that is not an array, or an entry
that is not a host or `*.host`) fails closed: a malformed list for one lane stops
only that lane fetching; a `lane_grants_hosts` that is not an object stops every
lane. A deny list names hosts, not servers (another name or the address of the
same server passes), so the allow list is the narrowing that holds; a proxy or
resolver in the lane's environment is the runtime steering ceiling below.

```mermaid
flowchart LR
  A[lane tool call] --> B[adapter writes himmel_lane]
  B --> C{one literal simple command, one of the three fence shapes?}
  C -->|yes| D{trusted config grants it; scope, branch, origin pin hold?}
  D -->|yes| E[allow: one verified literal command; later hooks still run]
  B -->|jq fails: no lane| Z[today's deny arms decide]
  C -->|no| Z
  D -->|no| Z
  E -->|a later hook in the chain matches| Z
```

A direct PR grant requires GitHub CLI’s effective repository to match the pinned origin. Workers with an assigned holds key and document open through `worker-pr-open.sh` for the pre-open conflict check and post-open file registration. A direct PR grant checks the branch named by the parsed arguments. It requires a cleared review marker and a successful review record for the current commit. Registered adopter repositories use the same record exception as `worker-pr-open.sh`; their pending markers still apply. Both PR-opening routes query the live origin ref before creation and refuse a missing, unreadable or different tip. The forge accepts a branch name; it can still move between that lookup and creation or later. The chief’s GO and merge checks remain bound to the exact PR head.

**What no grant lifts:** a push to main, master or the default branch; a force
push or a refspec; another remote or a URL; `--no-verify`; `gh pr merge` or any
other `gh` mutation; the remote-URL and `insteadOf` rewrite arm; the
write-on-main lock; every other hook in the chain, including the review-marker
check on `gh pr create`; and the pre-push hooks.

**Threat model.** Like the fence, a grant is built against a cooperative lane's
mistakes. A lane set on escaping can already write `push.sh` and run it. An
env-prefixed push (`SKIP_CR=1 git push …`) is the fence's own ceiling: it is
allowed with or without a grant, because the verb is not in command position.
Two accepted ceilings are rows in the ceilings ledger: **config write route** (a
lane that writes the operator's config past the write guard's text match grants
itself a capability) and **runtime steering** (git, gh or ssh config,
environment, shell state, a per-call workdir or the branch's own pre-push
config can send a granted command elsewhere). Each ledger row names the ticket
for its structural fix. A granted
push, PR or fetch can publish whatever the lane can read, including in a URL.

**Doctor** (`C102-lane-grants`): `check_c102_lane_grants` in `scripts/himmel-doctor.sh` prints what `lane_grants_report` (`scripts/lib/lane-grants.sh`) finds.

### `block-worker-write-fence.sh` — dispatched-worker write fence

Fires on `Bash|PowerShell|mcp__.*`. Keyed on `HIMMEL_WORKER=1`, the
lane-agnostic marker a dispatched worker's child env carries; a headed
operator session sets no marker and exits 0 on the first check, before the
`jq` check. It began as the deterministic classifier substitute for a
third-party offload lane (push, `gh`, network and `mcp__*` arms keyed on that
lane's `ANTHROPIC_BASE_URL`). That lane and its arms are removed and the file was renamed from its lane-specific name. Two
command-text fences remain, for EVERY dispatched worker:

- **Pin-dir class:** a Bash/PowerShell command whose text names
  the hook-integrity pin directory is denied, so a worker cannot forge a pin to
  match a tampered guard.
- **Anchor-tamper class:** a command that repoints
  `origin/<default branch>`, the ref the hook-integrity re-pin trusts, is
  denied (see the re-pin section below).

**Fail-CLOSED:** registered `--fail-closed-when "HIMMEL_WORKER=1"`, so deleting
the hook inside a worker no longer silently exits 0, and a top-level errexit
abort on a worker blocks (exit 2). A missing `jq` on a worker blocks. Outside a
worker the registration keeps ordinary optional semantics. **Bypass:**
`HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1`, shared with `run-hook-with-bash.js`'s
mid-session-hook-edit escape hatch and honoured only inside a linked worktree of
the session's recorded repo. The retired lane's own off switch is gone.

These are command-TEXT fences, not a filesystem boundary: an OS-user-level
attacker, or a runtime that builds the path from characters never spelled out
as the substring, is out of scope, and a worker that rewrites the project-owned
hook file itself is not stopped by it (the worktree copy is registered).

**Delivery:** shipped via the **himmel-ops plugin `hooks.json`** (same
exec-if-exists `$CLAUDE_PROJECT_DIR` pattern as `block-docker-privesc`); live
only after `/himmel-ops:himmel-update` (marketplace re-sync) + a fresh session, AND the
checkout workers branch from having pulled the merge.

> **Delivery vs. enablement.** PR #1992 found
> this hook absent from `.claude/settings.json`, `.codex/hooks.json`, and
> `wire-hook-bash.mjs`, and read that as "not wired anywhere" — true only of
> those three files. Delivery via the himmel-ops plugin `hooks.json` above
> predates #1992 and was always correct. The real gap was per-machine
> **enablement**: `himmel-ops@himmel: false` in a machine's live
> `~/.claude/settings.json` (a manual toggle, an older template) leaves this
> hook installed but inert, silently — existence in the plugin's `hooks.json`
> is not the same as being enabled. Closed structurally, not by re-wiring:
> `scripts/install/manifest.json`'s `himmel-ops-plugin` item probes the LIVE
> enabled value (not mere key presence); `docs/setup/settings-template.json`
> (the list the lean-plugin reconciler reads) already flags it `true`; and
> `install-plugins.sh`'s force-enable step — the mechanism `himmelctl
> ensure`/`install` runs for that item — flips a drifted `false` back to
> `true`, additive-only. Re-executing #1992's settings-chain steps was
> explicitly rejected: it would double-invoke this hook, drop its `mcp__.*`
> arm (settings-chain entries are `Bash`/`PowerShell`-only), and a `--chain`
> member cannot carry `--fail-closed-when`.

### `block-worker-askuserquestion.sh` — question-window deny for workers and T3 child threads

Fires on `AskUserQuestion`. A T3 child thread (`lineage.relationshipToParent`
is `subagent`, looked up by `T3CODE_THREAD_ID`) is refused and told the parent
thread to message. The lookup reads T3's `statev2.sqlite` read-only; when it
gives no answer (no database, locked, unknown thread, broken JSON, no `python3`)
the call is allowed and one `lookup-unknown` row goes to the guard-refusals log.
A child that also has `HIMMEL_CONSOLE_LEG=1` gets the worker text below instead.
The hook also knows Codex's `request_user_input` and `request_user_input_async`,
but `.codex/hooks.json` does not send them to it yet. `request_secret` from a
child is refused by `guard-t3-thread-tools.sh` (rule `child-secret-card`).
Neither refusal works in a Codex child yet: T3 gives the thread id to Codex's
shell commands only, not to its hooks, so both hooks allow there without a log row.

The worker case is keyed on `HIMMEL_CONSOLE_LEG=1` (set by the
chief's launcher, `scripts/handover/chief-kit/headed-arm-worker.sh`).
A worker launched headed by a chief runs in a window nobody
answers — two workers parked on this call in 2026-09-10, one for 77 minutes.
Second drift on prose → structural. Denies with a message naming SendMessage
to the chief as the replacement. Workflow nudge, not a security fence: fails
open on missing `jq`, malformed, or empty stdin so it never locks an operator
session out of the tool. Live: the launcher exports the marker into every chief-spawned worker.
A `--judge` worker (design §3.2 "the judge is a worker") is denied
identically — same `HIMMEL_CONSOLE_LEG=1` (its separate `HIMMEL_CONSOLE_JUDGE=1`
marker feeds only `guard-judge-writes.sh`, below) — and
correctly so: a judge is read-only and evidence-gathering, so it has no one
to ask either.

### `guard-worker-wakeup.sh` — chief-spawned worker ScheduleWakeup deny

`scripts/hooks/guard-worker-wakeup.sh` header states the rule, the fail-open and the bypass. Claude lane only: `ScheduleWakeup` is a Claude Code tool, so `.codex/hooks.json` carries no twin.

### `guard-worker-milestone-message.sh` — chief-spawned worker milestone-as-message deny

PreToolUse, matcher `SendMessage|mcp__himmel-bus__send|mcp__plugin_himmel-bus_himmel-bus__send`
(the bus tool under both of its names), keyed on `HIMMEL_CONSOLE_LEG=1` like the
two worker guards above. A worker's `READY`, `MERGED`, `WRAPPED`, `LIVE`, `RESOLVED`
or `CHECKPOINT` is a Results bullet: the chief's waiter already wakes the chief on
the bullet, so the same text sent as a message costs the chief a second turn.
The text read is `tool_input.message` for `SendMessage` and `tool_input.b` for the
bus tool; a text that is absent or not a string passes. It is refused when its
first word, after leading whitespace, is exactly one of the six markers (case
sensitive; `READY-TO-SIGN`, `ready`, and a pasted bullet `- 21:30 READY …` pass).
The deny names `scripts/handover/chief-kit/append-results.sh` and names no bypass.
`FINDING`, `BLOCKED`, `MAIN-RED`, `ORPHAN`, `CONSULT` and `JUDGE-REQUEST` still go
by message.

Exempt although they carry the marker: a release manager (`HIMMEL_RELEASE_MANAGER=1`,
all six markers) and a judge (`HIMMEL_CONSOLE_JUDGE=1`, `LIVE` and `WRAPPED` only),
the two kinds whose own preface sends those by message. Not a worker, any other
`tool_name`, or an exempt kind → exit 0 with **no output at all**. Workflow nudge,
not a security fence: fails open on missing `jq`, malformed or empty stdin.

Off switch: `MILESTONE_MESSAGE_OK=1` in the launching shell (a per-call prefix
does not reach the hook process).

**The Bash path.** `bus send <to> <body-file>` is refused by
`marketplace/plugins/himmel-bus/bin/bus` itself, which reads the body file's bytes
after the shell is done with them, so no quoting or expansion shape reaches it
unparsed. It uses the same six markers, exemptions, off switch and refusal text, and
a refused send appends no record and no ack. No Bash-matcher entry runs the hook.

**Limits.**
- The bus half is accident prevention: both halves read the caller's environment,
  so a per-call change to it (`env -u HIMMEL_CONSOLE_LEG bus send …`) or a direct
  write of the bus record passes. A ceilings-ledger row records it.
- A bus body over 1500 bytes is delivered as its summary `s`, which is not checked.
- `HIMMEL_CONSOLE_JUDGE` is not in the launcher's `WORKER_SESSION_ENV_SCRUB`, so a
  session launched from a judge's shell keeps the judge's `LIVE` / `WRAPPED`
  exemption.
- A marker that is not the first word passes.
- Older refusal texts still tell a worker to "send READY to your chief"
  (`go-gate.sh`, `merge-on-green.sh`, `go.sh`, `merge-fork-pr.sh`,
  `guard-t3-thread-tools.sh`); a worker that obeys one is refused once and the
  refusal text corrects it.

Claude lane only: `SendMessage` and the himmel-bus MCP tool are Claude-session
tools. Suite: `marketplace/plugins/himmel-bus/tests/test-cli.sh`.

### `redirect-webfetch-walled-hosts.sh` — WebFetch redirect for walled hosts

The hook header states the rule, the fail-open and the bypass `HIMMEL_WEBFETCH_WALLED_OK=1`. Codex has no WebFetch tool, so there is no `.codex/hooks.json` twin.

**One source, two lanes.** The rule lives only in
`marketplace/plugins/himmel-ops/hooks/redirect-webfetch-walled-hosts.sh`, wired
in the himmel-ops `hooks.json` as
`${CLAUDE_PLUGIN_ROOT}/hooks/redirect-webfetch-walled-hosts.sh`, so an adopter
repo gets it too. The file has two modes, by whether the himmel fetcher is
reachable under `WALLED_TOOLING_DIR` (default: the checkout of the user-scope
`himmel` marketplace, read from `installLocation` in
`<config dir>/plugins/known_marketplaces.json`, since an installed plugin sits in
the plugin cache and not in the checkout; files under `$CLAUDE_PROJECT_DIR` are
never read, so a project file cannot reroute or empty the guard).
`WALLED_TOOLING_DIR` itself is read from the environment, as the shim needs: the
himmel project-lane shim sets it to its own checkout's `scripts/web`, and a
project `settings.json` `env` block can still set it, as it can already set
`HIMMEL_WEBFETCH_WALLED_OK=1`. The default is never derived from the project dir:

- **himmel** (`fetch-url.sh` and `walled-hosts.conf` both there): the host list
  is the one line of `scripts/web/walled-hosts.conf` and the deny carries the
  paste-ready, shell-quoted `bash <scripts/web/fetch-url.sh> '<url>'`; the
  Scrapling stealth fetcher returns the page where WebFetch gets HTTP 402. A
  blank first line is the exception: the hook keeps the embedded list and gives
  the adopter deny below, with no paste-ready command, so the guard never goes
  silent on an empty conf.
- **adopter** (no such files): the host list is the `WALLED_HOSTS` string in the
  hook, which the suite pins equal to the conf line, and the deny names no
  himmel script. It says to use a browser-capable tool or ask the operator to
  paste the text, and names the bypass.

`scripts/hooks/redirect-webfetch-walled-hosts.sh` stays wired in the himmel
project lane as a shim: it points `WALLED_TOOLING_DIR` at `scripts/web` and runs
the plugin source with its log row on, so a himmel session whose plugin lane does
not fire (plugin disabled, or cached at a version without the hook) still logs the
deny. When both lanes fire on one deny they claim it by its `tool_use_id`, and the
first to claim it writes the row. The shim sources the plugin
file instead of running it with `bash <file>`; the launcher verifies both against
the integrity pins.
`marketplace/plugins/himmel-ops/hooks` is a pinned dir (`PIN_DIRS` in both
`hook-integrity.js` copies and the loop in `record-hook-integrity.sh`), so an
edited plugin source is denied at the launcher, whether the plugin file or the
shim is launched, and `ci-trust-paths.txt` lists the plugin source and its suite.

Each deny appends one row (`ts`, `session_id`, `decision`, `host`) to
`WEBFETCH_WALLED_LOG` (default `~/.claude/webfetch-walled/denials.jsonl`; with
`HOME` unset, `${TMPDIR:-/tmp}/himmel-webfetch-walled-<uid>/denials.jsonl`, used
only when that dir is owned by the caller and is not a symlink). The claim is an
exclusive file named by the `tool_use_id` under `.claims` beside the log, swept
after an hour; an id that is not a plain id string (1 to 128 characters of
`A-Za-z0-9_-`, checked without a regex that could error) is treated as absent, so
each lane writes and the deny never depends on the id. A refused fallback dir
leaves no row and no incompleteness mark. A claim that
cannot be made, or an append that fails, never suppresses the other lane's row.
A cached plugin from the versions that wrote a row without a claim (0.4.143 to
0.4.147) next to the new shim can write two rows for one deny until it updates.
`WEBFETCH_WALLED_LOG=/dev/null` turns the row off; callers that only probe the
guard (`scripts/cloud/parity-probe.sh`) set it. No reader of this log exists in
the tree. The URL is not logged, since it can carry a token.


### `guard-worker-context-handoff.sh` — chief-spawned worker restore gate

Fires on every tool (`*`), keyed on `HIMMEL_CONSOLE_LEG=1` plus a non-empty
`HIMMEL_CONSOLE_NAME` (both from `headed-arm-worker.sh`); anything else exits 0
with no output, and so does a call from the worker's in-process subagents (a
non-empty string `agent_id`), which inherit the worker's env and transcript.
It reads no context fill and refuses nothing for a session's size: a session
compacts at its provider's own summary point. Wired in `.claude/settings.json`
and `.codex/hooks.json` (PreToolUse). One reference:
[`worker-context-guard.md`](worker-context-guard.md).

**The restore gate.** A worker launched with `HIMMEL_WORKER_RESTORE_GATE=1`
(set by `headed-arm-worker.sh` for a brief worker in this checkout with a chief
name) is gated after every compaction: until the rows after the newest compaction boundary hold a non-refused
`HIMMEL-RESTORE v1` hook row and error-free Reads covering every line of the
two files it names, only the hand-off calls and a Read of those two files
pass. It fails open, with a line in `<HIMMEL_WORKER_RESTORE_DIR>/gate.log`,
only on a transcript it cannot open or no `jq`. Bypass:
`WORKER_RESTORE_GATE_OK=1` in the launching shell. Reference:
`docs/internals/worker-context-guard.md`, "The restore after a compaction".

### `guard-agent-model.sh` — Fable model-override deny on Agent

Fires on `Agent`. Denies a `tool_input.model` matching a pattern in
`scripts/guardrails/agent-model-policy.json` (`blocked_model_patterns`; today
`fable` / `claude-fable-*`, matched case-insensitively), and a
`judge` dispatch (`subagent_type` `judge`, `judge-ro` or another `judge-*` id,
plugin-namespaced or not) whose `model` is not Opus — its frontmatter tier — unless the prompt
carries a line of its own `ESCALATION: <reason>` (the CLAUDE.md
"Fable is the escalation target for ONE hard call" lane; a mid-sentence mention
does not count). The reason must be real: empty, shorter than `min_reason_chars`
(10) or a listed `placeholder_reasons` entry (`test`, `n/a`, `tbd`, …, compared
after lowercasing and collapsing punctuation) is treated as no reason and still
denies. A marker that rescues a would-be deny is echoed on stderr as
`agent-model-escalation: … allowed by ESCALATION reason: <reason>` (exit 0) so
overrides are auditable. **The block list is data, not code:** unblocking a
future Fable is a one-line reviewed edit to the policy file (remove or narrow
the pattern), not a hook rewrite; the suite proves a listed pattern denies and
the same pattern removed allows. A missing or malformed policy file, or an
invalid regex in it, fails open (the suite asserts the shipped file parses).
Fable was retired as the judge
default (Opus 5.5 high measured ~2.7x cheaper per verdict, $8.23 vs $21.94,
in the judge-tier research); `headed-arm-worker.sh --judge` pins that for judge *sessions*, but an
in-process `Agent` call passing `model: fable` silently overrides the agent's
frontmatter, so this is the structural twin. The deny names the retirement of Fable as judge default, the
marker and the measured reason. No `model` (that is
`guard-subagent-model.sh`'s deny, below, not this hook's), any
other model, another tool, or an unparseable payload → exit 0 with **no output**
(workflow nudge, not a security fence: fails open, like `guard-worker-wakeup.sh`).
The suite asserts `judge.md` and `judge-ro.md` still say `model: opus`, so a tier change
there fails it. Not covered: a `Workflow` script's `agent()` dispatches — no
per-dispatch hook seam is known (they run inside the one `Workflow` tool call).
Claude lane only — `.codex/hooks.json` has no PreToolUse `Agent`
matcher, so there is no twin.
A `judge` or `judge-ro` dispatch whose description reads as a spec or plan critic round or a closure check (it says `critic`, `closure check(s)`, `closure round(s)`, `closure critic(s)`, `closure r<n>`, `spec closure` or `plan closure`, and does not say `judge`) is denied on any model, a missing one included, and steered to `general-purpose` on `sonnet` at high effort with an `EFFORT:` line (operator decision 1606; in the 7 days to 2026-11-28, 680 such runs on Opus cost 1,013 USD, 52 % of judge-agent spend). A description that says `judge`, such as the generator's `Judge <qid> on <KEY>`, is exempt from the description test (the prompt test below still applies). Its prompt counts as well, whatever the description says: a line that starts, in its first column, with a minerva charter's first sentence (`Red-team this design spec.`, `Red-team this implementation plan.`) or with the closure pack's `CLOSURE-CHECK <KEY> <kind> r<n> <sha12>` marker line makes the dispatch a critic; a quoted diff line (`+` or context-space prefix) or a mid-line mention does not. The description terms are word-bounded, so `critical` and `closure checklist` do not match. The bypass is a usable `ESCALATION: <reason>` line, echoed on stderr.

### `guard-subagent-model.sh` — an Agent dispatch must name a model

Fires on `Agent` (plugin-delivered, `marketplace/plugins/himmel-ops/hooks/hooks.json`).
Denies (exit 2, structured `permissionDecision: deny`) any dispatch whose
`tool_input.model` is absent, `null`, empty or whitespace-only, for **every**
`subagent_type` except `fork` (a fork inherits the parent model and ignores
`model`). A typed agent (`Explore`, `Plan`, `judge-ro`, a plugin agent)
is no longer exempt: an unnamed model silently bills the parent tier. This
hook owns "a model must be named"; `guard-agent-model.sh` owns "the named model
must not be blocked" — neither repeats the other's check. The old
`HIMMEL_REQUIRE_SUBAGENT_MODEL=1` opt-in is gone (deny is the default). It
also denies a Haiku child on a type that keeps the Agent tool:
a `model` naming Haiku (`haiku`, `claude-haiku-5-5`, any case) with
`subagent_type` `general-purpose`, `claude` or none, or a type whose agent
definition (a `*.md` anywhere under `$CLAUDE_PROJECT_DIR/.claude/agents/`, then
`$HOME/.claude/agents/`, subfolders included, whose frontmatter `name:`, or its file name when it has
no `name:`, is that type) leaves Agent
available, since that child
could spawn and its Explore would run on the main session's model. The
`tools:` and `disallowedTools:` values are read across their indented
continuation lines (flow, block-scalar and list forms; comments skipped). A
type with no readable definition (built-ins, plugin agents) passes. The deny names
`haiku-worker` (`.claude/agents/haiku-worker.md`, Agent disallowed); a typed
agent with no Agent tool (`edit-runner`, `Explore`) passes. Bypass for both:
`SUBAGENT_MODEL_OK=1` in the launching shell. Fails open on a missing `jq`,
unparseable or empty stdin, a non-`Agent` tool, a non-object `tool_input` or a
wrong-typed `model` / `subagent_type`. Not covered: a `Workflow` script's
`agent()` dispatches (same seam gap as above).

### `guard-retask-channel.sh` — a subagent call carries a RETASK block with a fresh nonce

Fires on `Agent` and `mcp__t3-code__delegate_task`, at PreToolUse and PostToolUse
(plugin-delivered, once per event, `marketplace/plugins/himmel-ops/hooks/hooks.json`,
`--optional`; never in `.claude/settings.json`). PreToolUse reads `tool_input.prompt`
(Agent) or `tool_input.task` (delegate_task) and denies (exit 2, structured
`permissionDecision: deny`) a brief with no RETASK block line, a block with no valid
token (a label, a hyphen, then at least 8 hex characters), or any token this session
already used or another caller has claimed. The deny prints the
`docs/internals/retask-channel.md` section 3 block with a fresh nonce. An allowed call
writes one claim row per token; PostToolUse writes a used row once the call ran (an
Agent status of `completed` or `async_launched`, or any delegate_task return). The
record is `$HOME/.himmel/state/retask-nonces/<session_id>.jsonl`: sha256 digests only,
never a token, in a directory and file that must be owned, private and not a symlink.
It fails open on its own errors (no `jq`, a bad payload, an unusable record, a failed
append) and logs each class once per session to `$HOME/.himmel/state/retask-guard.log`
as one JSON envelope line (`v`, `ts`, `host`, `source`, `kind`, `session`)
(once per UTC day for the three classes with no usable session id: no `jq`, a bad
payload, a bad session id). A broken record never blocks a call that carries a valid
block: the block check still runs and only the reuse check is skipped. Bypass:
`RETASK_GUARD_OK=1` in the launching shell (no row is written). Not covered, owned by a follow-up ticket: the
Codex and Antigravity T3 chains, `t3_thread_launch` and `t3_thread_send`, Hermes,
`brief-lint.sh` and the skill templates.

### `read-clamp.sh` — read-clamp PreToolUse hook

Fires on `Read`/`Grep` and `Bash`, keyed on `HIMMEL_CONSOLE_LEG=1` (same gate as
`block-worker-askuserquestion.sh` — never a chief or an interactive session).
Measured over 12 merged-PR workers, repeated Reads of the same file
(≈4.5%) and whole-file reads (≈2.2%) were the #2/#3 cost levers on a PR's
token bill; the instructional layer already existed (the
worker system prompt's read-range sentence, #692) — this is the structural escalation on
second drift.

`scripts/hooks/read-clamp.sh` states the three denies; `HIMMEL_READ_CLAMP_LINES` defaults to 2000, the Read tool's page size, and a deny names the pages in the caller's own words, `offset=<n> limit=<m>` or Antigravity's `StartLine=<n> EndLine=<m>`, so any lane retries in one step. For Antigravity the lines of the asked part count, so a part over the limit is denied too.

**Read lifecycle** (state `himmel-read-clamp/v2`): the header of `scripts/hooks/lib/read-clamp-state.sh` states it; `record-read-clamp.sh` and `read-clamp-failure.sh` are wired by `scripts/hooks/wire-hook-bash.mjs`.

**Oversize recovery.** Native token limits stay native: this adds no size
limit. On the native `File content (N tokens) exceeds maximum allowed tokens
(M)` failure, `read-clamp-failure.sh` names a smaller line-aligned native
`Read` from the attempted offset (attempted lines × M / N × 0.9, or half the
lines when the error gives no count) as additionalContext, never a permission
decision. A single line that cannot fit gets a Bash byte preview as the last
resort, still behind `block-read-secrets.sh`, labelled as bytes and as no Read
for Edit/Write's read-before-write check.

Workflow nudge, not a security fence: fails open on a missing `jq`, unparsed
stdin, or an uncreatable runtime dir (state stays unwritten, the call is
allowed, the size clamp included) — this hook saves tokens, it does not
protect anything. Escape hatch: `HIMMEL_READ_CLAMP_OK=1` in the launching
shell allows one session past the clamp and its two lifecycle hooks, logged
to stderr each time it fires. `headed-arm-worker.sh --judge`
takes the other lever instead — it raises the whole-file limit
itself (`HIMMEL_READ_CLAMP_LINES=4000`) rather than bypassing the clamp,
since independent reading is a judge's actual job; the repeat-read half of
the clamp is untouched. Joins the existing
`block-read-secrets.sh` chain on both the `Read|Grep` and `Bash` PreToolUse
matchers — right after it, so a denied secret read never gets clamp-recorded.

### `block-backend-tier.sh` — service-agnostic backend-routing guard

Fires on `mcp__plugin_atlassian_atlassian__*` tool calls (and any other
MCP prefix registered in the registry). Routing is driven by
`scripts/backends.json` — a JSON registry with one entry per service,
each carrying `enabled`, `mcp_prefix`, `cli`, and `chain` fields.

**Default chain: `[cli, api, mcp]`** — the three registered services
(jira, bitbucket, github) all use this default. When a service's chain
ranks `cli` above `mcp`, the hook hard-blocks MCP calls that have a
known CLI equivalent (autogenerated blocked-set: the hook introspects
the CLI's `--list-commands` output and blocks iff the mapped verb is
present, so the blocked-set tracks the CLI without requiring hook edits).
The `api` tier is ADVISORY ONLY — it is a curl/WebFetch, not an
interceptable named tool, so it never triggers a hard block; it only
adds a one-line "prefer raw REST before MCP" note to the refusal message.

Bypass vars `MCP_ALL_OK`, `MCP_JIRA_OK` and `MCP_<SERVICE_UPPER>_OK` (launching shell), the registry load order (`BACKENDS_REGISTRY`, `scripts/backends.json`, baked-in `_DEFAULTS`) and the fail modes are in the `scripts/hooks/block-backend-tier.sh` header and registry-load code.

**CLI paths resolve against the PRIMARY checkout, not the invoking one**.
Every registered `cli` is a path under an untracked `dist/`
build artifact, which git never carries into a linked worktree. Resolving
the existence probe against the invoking checkout therefore made it always
miss in a worktree, fall open, and leave this guard INERT in exactly the
place [`CLAUDE.md`](../../CLAUDE.md) mandates all feature work happens —
armed only on `main`, where nobody is meant to be working. The primary is
derived from the hook's own location: `git worktree list --porcelain` names
it first, with `git rev-parse --path-format=absolute --git-common-dir` as
the fallback. It must be `--git-common-dir`, **not** `--git-dir`, which in
a linked worktree resolves to `.git/worktrees/<name>` (the same subtlety
`scripts/cr/install-cr-gate.sh` solves for repos outside the himmel checkout). The REGISTRY is
deliberately still read from the invoking checkout — `backends.json` is
tracked, so a branch's own copy is the routing config under test there.

When the primary's CLI is genuinely absent (a fresh clone that never
built), the hook still falls open — that is the real "no plugin equivalent
available" case — but now prints a one-line advisory naming the service,
the path it looked for, and the tool call it let through. An inert guard
that reports nothing is indistinguishable from a working one, which is how
this class went unnoticed in the inert PHI guard and the forgeable pin file as well.

The regression property is **verdict
equality across checkouts**, not any single verdict: a throwaway repo plus a
linked worktree, a `.gitignore`d relative CLI path standing in for `dist/`,
and the hook copied in so both checkouts run the real script. Those cases
deliberately bypass the `JIRA_CLI`/`CONFLUENCE_CLI` seams — the seams skip
path resolution entirely, which is why no earlier case could have caught
this.

**`block-mcp-when-plugin-exists.sh`** is now a thin shim that `exec`s
`block-backend-tier.sh` for backward compatibility with machines whose
`settings.json` still references the old filename. The hook in this
repo's `settings.json` was updated to point directly at the new file.

Pairs with the pre-commit `mcp-plugin-refs` gate, which catches the
same Atlassian MCP names in *committed* source files as defense-in-depth
if this PreToolUse hook is bypassed or disabled.

### MCP policy tracking

`scripts/hooks/mcp-policy.sh` is a **tracking + gating seam**, not a gate.
It fires on every MCP call (matcher `mcp__.*`): in `.claude/settings.json` as
its own entry after `block-backend-tier.sh`; in `.codex/hooks.json`, whose
PreToolUse matchers must stay disjoint, as one `mcp__.*` chain
`mcp-policy.sh+block-backend-tier.sh+guard-t3-thread-tools.sh+block-t3code-unwatch-open-pr.sh`
(`mcp-policy.sh` first so denies still leave an audit line; backend-tier's
fail-closed jq branches also cover non-Atlassian MCP calls, pinned in
`test-mcp-policy.sh` §8 and `test-codex-hook-parity.sh`). As shipped it **denies
one thing**: a `destructive` call on a registered server that the server's
`allow_destructive` does not name. It allows everything else. It classifies each
call against the registry `scripts/guardrails/mcp-policy.json` and records what
it *would* do:

| class | meaning |
|---|---|
| `read` / `write` / `destructive` | the tool's class in its server's `tools` map |
| `unknown-server` | the server is missing from `servers` |
| `unlisted-tool` | the server is listed, the tool is not |
| `malformed` | unparseable input, or a `tool_name` that is not `mcp__<server>__<tool>` in `[A-Za-z0-9_.-]` (ANSI and control bytes land here) |

The would-verdict is `deny` for `unknown-server`, `unlisted-tool`, `malformed`,
a server whose `verdict` is `deny`, a `destructive` tool not named in that
server's `allow_destructive`, and an `off-box` server whose `provider` carries
a `corpus:* purpose:*` deny (or `pending-operator`) row in
[`egress-matrix.json`](../../scripts/guardrails/egress-matrix.json) (read only;
the matrix stays authoritative). Everything else would-allow.

**Audit.** One JSONL line per call to `$HOME/.himmel/state/mcp-audit.jsonl`:
`ts, session, server, tool, class, egress, mode, verdict, reason`. No tool
argument is ever written. Past `audit.max_bytes` (1 MiB) the log rotates to
`.1`. To find what the registry is missing:
`jq -r 'select(.class=="unknown-server" or .class=="unlisted-tool") | "\(.server) \(.tool)"' ~/.himmel/state/mcp-audit.jsonl | sort | uniq -c`.

**Mode — the gating seam.** The registry's top-level `mode` covers unknown
servers and malformed calls; a server's own `mode` overrides it for that
server. `observe` (the only `mode` shipped) records and allows. `enforce` applies
the would-verdict: a deny exits 2 and names the registry entry to add. The
registry's `enforce_classes` list (shipped: `["destructive"]`) applies it to
calls of a listed class on a registered server whatever the mode, and the audit
line records such a call as `enforce`. Unknown servers, unlisted tools and
malformed calls stay in `observe`; switching a server to `enforce` waits until
the audit log shows its tools are fully listed.

**Fails open on every own error** — no `jq`, an unreadable or malformed
registry, a jq error, the internal `timeout 2`, an unwritable audit dir. It
must never stall or refuse a call on its own bug. Measured p95
is recorded in the PR that added it; `test-mcp-policy.sh` §9 holds a latency
budget (`MCP_POLICY_P95_BUDGET_MS`).

It does not replace `block-backend-tier.sh`: the Atlassian CLI redirect keeps
its own matcher and still denies by design. Test seams:
`MCP_POLICY_REGISTRY`, `MCP_POLICY_EGRESS_MATRIX`, `MCP_POLICY_AUDIT_LOG`.

### `auto-arm-on-cap.sh` — usage-cap watchdog

Fires on every tool call (matcher `*`), throttled to one real check per
`AUTO_ARM_CHECK_INTERVAL` (default 60s; the fast path costs one
`stat()`). Reads the claude-statusline usage cache
(`/tmp/claude/statusline-usage-cache.json`). When any window's
utilization crosses `AUTO_ARM_THRESHOLD` (default 90% five-hour, 100% week):

1. writes a mechanical status snapshot into the handover root
   (`scripts/lib/handover-path.sh` resolution; falls back to the state
   dir when the root is unresolvable OR unwritable). The snapshot name is
   stable per cap-window+session, so it is overwritten in place,
2. blocks the in-flight tool call ONCE (exit 2) so the model is told to
   write a full handover and wind down. Nothing is scheduled: someone resumes
   the work by hand after the reset. The fired marker is keyed per cap window
   AND per session (from the PreToolUse `session_id`), so every concurrent
   session gets its own one-shot notice.

In a T3 Code thread no snapshot is written and nothing is scheduled: the hook
blocks once with one line saying that T3 Code resumes the thread when its
**Resume after usage limits** setting is on.

This hook is a WATCHDOG, not a guard — it inverts the directory's
fail-closed convention, with a two-grade failure policy:
- **Absence of signal** (missing/unparseable cache, stale cache *below
  the escalation bound*, schema drift where no window carries a numeric
  utilization, below threshold, throttled, already fired, already
  escalated for this wedge+session) → quiet exit 0 — EXCEPT when the
  escalated marker is the shared `nosession` key (session_id was
  unavailable): that dedup skip exits 1 with a visible shared-notice
  warn instead of 0, so a harness regression that loses session_id
  cannot silently suppress sibling wind-downs. A cache with NO
  parseable utilization is treated as unusable, never coerced to
  "0%, all fine". Staleness is NOT quiet indefinitely: a
  cache frozen past `AUTO_ARM_STALE_ESCALATE_AGE` (default 1800s),
  observed across `AUTO_ARM_STALE_MIN_CHECKS` (default 3) consecutive
  real checks of a live session, escalates — a one-shot exit-2 block
  keyed per wedge-mtime AND per session (each concurrent/subsequent
  session gets its own wind-down notice); if the one-shot marker itself
  cannot be persisted, the block downgrades to a repeating visible exit-1
  warn rather than block-looping.
- **Watchdog malfunction** (python3 missing/crashed/hung, unwritable
  state dir) → exit 1: non-blocking, but stderr SURFACES to the user. A
  broken watchdog must be seen, not whisper into a discarded stream.
  The hang armor (the Windows Store python stub was observed wedging
  live, and a hung PreToolUse hook hangs the whole session) is
  three-layered: GNU `timeout -k 5 10` around every python call (the
  wedged stub IGNORES SIGTERM — plain `timeout` waited forever),
  python stdout redirected to a FILE instead of `$(...)` (the stub's
  orphan child inherits the pipe handle and keeps `$()` waiting on EOF
  even after the kill), and a bounded `read -t 5` for the stdin
  payload.

Boundary vs the Telegram bridge supervisor: the supervisor parks the OWNER
relaunch; this hook only tells a WORK session to hand over.
Kill switch: `AUTO_ARM_DISABLE=1` in the launching shell.
Operational dependency: the usage cache is only fresh while the
statusline is rendering. Under claude-hud the hud
custom-line composer drives the usage-cache producer
(`scripts/statusline/usage-cache-producer.sh`) render-timed but
freshness-gated — it re-forks the producer only when the consumer cache
(`/tmp/claude/statusline-usage-cache.json`, the filename retained from
the claude-statusline lineage; live production is now claude-hud's) is
older than `USAGE_CACHE_TTL` (default 300s), so a live session refreshes
it at most once per TTL instead of freezing at session start. The
session-start freeze behind the stale-cache no-op — observed 2026-06-10/11
against the *legacy bash bar*, whose stdin-rates path never rewrote the
cache mid-session — no longer occurs on this setup (verified
under claude-hud: cache mtime tracks live renders, utilization signal
current, no spurious "STATUSLINE WEDGED" escalations). The stale-cache
escalation path stays wired as a SAFETY NET: if the producer ever stops
feeding the cache during a live session (hud unwired, composer failing),
past the escalation bound the hook blocks once per
session rather than quietly standing down on a stale cache.
Spec: `scripts/hooks/test-auto-arm-on-cap.sh` (paired smoke suite).

**Wiring (two layers, both shipped):**
1. **Project-level** — the `matcher: "*"` PreToolUse stanza in this repo's
   `.claude/settings.json` (operator-authorized 2026-06-10; the agent
   cannot self-add such a stanza — auto-mode classifies it as
   self-modification absent explicit operator specification).
2. **User-level (all repos)** — `scripts/machine-setup/ubuntu.sh`
   registers the hook in `~/.claude/settings.json` with an
   absolute himmel path (idempotent, prompt-gated, mirrors the
   end-session-wiki registration). The hook resolves its lib +
   the handover-path resolver relative to its own location, so it works from any
   project's session — luna and <state-repo> sessions get cap protection
   too. NOTE: with both layers active, himmel sessions run the hook
   twice per tool call — harmless (the throttle marker is shared, so
   the second invocation is a single stat() no-op).

### `inject-minerva-critic.sh` — plugin PreToolUse(Skill) critic injector

A plugin-delivered PreToolUse injector, not a guard: like the plugin's other
hooks it is not in `.claude/settings.json`; it ships in the **himmel-ops plugin**
(`marketplace/plugins/himmel-ops/hooks/hooks.json`, `matcher: "Skill"`), so any
himmel-ops install gets it — himmel sessions and external installs alike — with
no repo wiring.

Closes the no-`/minerva` bypass. When `lean-skills:brainstorming` or
`lean-skills:writing-plans` is invoked by ANY path (auto-trigger, direct
`/skill`, sub-skill handoff) without going through `/minerva`, it injects a
scoped `additionalContext` directive so the model still runs the matching
minerva adversarial critic loop (spec-critic / plan-critic; `himmel-ops:minerva`
Stage 2 / Stage 4 charters). The invoked skill name is read at `tool_input.skill`
(field path confirmed by a spike); per the CC hooks reference a
PreToolUse `additionalContext` is wrapped in a system reminder and inserted next
to the tool result, where the model reads it on the next request.

ADVISORY context, not a permission change — it cannot widen what any hook
allows. **FAIL-OPEN** (unlike the block-* hooks): it only ever exits 0 with
either the injection envelope or empty stdout, so it never blocks a Skill call
on its own error (a PreToolUse exit 2 would block the tool). Kill switch:
`MINERVA_HOOK_DISABLE=1` in the launching shell (bypass convention as above).

## Claude SessionStart Hooks

Wired in the `SessionStart` array of `.claude/settings.json`; fires once when a
session starts. Stdout on exit 0 is injected as additional context.
`check-update-available.sh` (the himmel-update nudge) also runs here; its
behind-count is read from the LOCAL remote-tracking refs and the `git fetch`
that refreshes them is DETACHED, so an offline or slow remote can no longer
stall — or time out — session start (a fresh clone is therefore
silent on its first check, and nudges on the next one). On an install with no
`.git` (a tarball or native package) it compares `VERSION` with the latest
release tag through `scripts/lib/release-check.sh` instead, on
the same detached-refresh shape; a check that could not complete is reported
as "could not check for updates" once no check has succeeded for
`UPDATE_CHECK_STALE` (default 7 days), never as "up to date"
([`docs/setup/updating.md`](../setup/updating.md)). Both paths keep their
throttle stamps, the first-attempt stamp and the release cache in the himmelctl
cache dir (`$HIMMELCTL_CACHE_DIR`, default `~/.claude/himmel`; `--purge-state`
removes it) rather than `/tmp`, so a machine that reboots inside the stale window
still reaches it. Among the SessionStart hooks the himmel-ops plugin's
`hooks.json` adds, `inject-where-are-we.sh` injects the relevant slice of the where-are-we
ledger; opt-in behind `HIMMEL_WHERE_ARE_WE`, fail-open and warn-only.

### `remarks-hook.sh` — what was typed to a chief and is not handled

Default: ON, and silent in every session but a chief's. On startup, resume and
compaction it runs `scripts/handover/chief-kit/remarks.py hook`, which keeps the
typed messages in the private state repo and prints those nobody has handled
with the open rows. It always ends 0.

### `qmd-staleness-notice.sh` — qmd index trust advisory

Default: ON, but **silent unless something is wrong**. Runs
`scripts/luna/qmd-staleness.sh --quiet` and prints a `<system-reminder>` only
when the local qmd index is STALE (older than `QMD_STALENESS_MAX_AGE_HOURS`,
default 36h), INCOMPLETE (chunks pending embedding), MISSING a required
collection (opt-in, see below), or UNREADABLE (`qmd status`'s report could not
be parsed — fail-loud, because an unparseable report is not evidence of
health). A fresh index prints nothing at all: every line a SessionStart hook
emits is paid for in every session, and a daily "index is fine" banner is the
always-on noise that trains a reader to skip the block — taking the real
warning with it.

This is the one always-on exception to the lean-invoke default, and
the trigger is the safety-critical row: the failure mode is a session answering
confidently off a stale index, and the session that would remember to run a
manual check is not the session that gets burned. `qmd status` is a local
sqlite read, so the per-session cost is one cheap subprocess.

Never blocks, always exits 0. A station with no qmd installed (guard rc 2) is
silent — adopters who do not use qmd are never nagged about a tool they never
installed. The local guard advises refreshing the index with
`scripts/luna/qmd-reindex.sh`. The hook's older receiver advisory is pending
separate hook-integrity-authorized cleanup.

The probe is bounded on **both** paths. Where **GNU coreutils** `timeout`
exists it bounds the guard; otherwise the hook runs a foreground poll loop
rather than an unbounded call. The GNU part is load-bearing on Windows:
`command -v timeout` also matches `C:\Windows\System32\timeout.exe`, which is a
*sleep*, not a command runner — invoking it GNU-style fails instantly, and the
hook would read that as the guard's own rc 1 and print a MISCONFIGURED
advisory blaming the operator's env vars while never checking the index.
`qmd-cadence.sh`'s liveness probe sidesteps the question entirely: it runs
under `qmd_bounded`, which needs no `timeout` binary. The distinction is not academic: the
SessionStart entry's own timeout bounds the hang by killing the hook *process*,
and the hook prints nothing until the guard returns — so an unbounded fallback
meant a hung qmd took the warning down with it and the session heard silence on
exactly the wedged-index condition. An outer timeout bounds the hang; only an
inner one can report it.

**Required collections (opt-in).** Freshness and completeness are properties
of the documents that *are* indexed, so a station missing an entire collection
scores perfectly on both — the shape measured on an auxiliary workstation
(index fresh, `salus` absent outright). Set
`QMD_STALENESS_REQUIRE_COLLECTIONS` in the launching shell to a comma-separated
list (e.g. `himmel,luna`) and the guard exits 8 with a banner naming every
absent one. Opt-in because the required set is
per-station policy this script cannot infer. A required set that cannot be
checked (no readable `Collections` block) fails closed on rc 6, never 0.

**What the freshness figure actually measures — do not build on it blindly.**
`qmd status`'s `Updated:` is *not* a refresh timestamp. qmd computes it as
`SELECT MAX(modified_at) FROM documents WHERE active = 1`, and `modified_at` is
written from the **source file's** mtime — so it means "the newest document
this index knows about was edited *n* ago". It is a proxy, and an asymmetric
one: a corpus that has simply been quiet reads as old even when the index was
rebuilt minutes ago, and one busy collection can keep the global figure recent
while another collection's new files sit un-indexed. The banner therefore
states the observation and *both* of its readings rather than asserting
staleness — an always-on warning that is wrong daily is one the reader learns
to skip, which would take the real warning with it. The durable
refresh/receipt timestamp that would settle it is **separate work** (it spans
`qmd-reindex.sh` and the receiver side, so it is not the guard's to invent).
The proxy is still worth having for the case this was built for: a receiving
station whose index stopped arriving while the source corpus kept moving is
exactly what it detects correctly.

**Budget granularity.** `qmd status` reports ages under a day to the hour and
everything above it as whole days (its formatter floors), so `1d ago` denotes
the whole interval [24h, 48h). The guard resolves a floored label to its
**worst case**, so an index at or above 24h is not certifiable under the 36h
default — the practical effect is "warn once the index crosses a day". Reading
the floor instead made the 36h budget behave like a ~48h one and reported a
two-day-old index fresh. Set `QMD_STALENESS_MAX_AGE_HOURS=47` for the literal
one-missed-fire-plus-headroom behaviour.

**The probe runs OUT OF BAND.** `qmd status` is a cold sqlite read
— 11.5s measured cold against ~1.4s warm — and cold is the normal case at
session start, which made this hook a large slice of the 16% SessionStart
timeout rate. A killed hook prints nothing, so the runs that most needed the
advisory were the ones that lost it. The hook now SERVES its last verdict from
`$QMD_STALENESS_CACHE_DIR/qmd-staleness/qmd-staleness-notice.out` (state dir
default `/tmp/claude`; the hook owns the private subdir under it) —
a `mkdir -p`, a few `stat`s for the trust checks below, and one `cat`, with no
`qmd` anywhere — and when that file is older than
`QMD_STALENESS_CACHE_TTL` (default 3600s) it kicks a DETACHED refresh whose
output becomes the cache the NEXT session start reads. The banner text is
unchanged; it is simply up to one TTL old, which is nothing against a 36h
staleness budget. The deferred verdict surfaces at the next SessionStart —
startup, compact or resume, whichever comes first — so a station with no cache
yet is silent for exactly one session. A changed
`QMD_STALENESS_MAX_AGE_HOURS` / `QMD_STALENESS_REQUIRE_COLLECTIONS` is honoured
by the next refresh, not the next session. `QMD_STALENESS_CACHE_TTL=0` disables
the cache and probes inline (the pre-1844 behaviour, block and all). The cache
is only ever *served* when both it and its directory are regular, non-symlinked,
owned by this user and writable by nobody else — its contents go verbatim into
the session context, so anything else reads as no cache at all and the hook
probes inline instead.

Guard exit codes: `bash scripts/luna/qmd-staleness.sh --help`. A bad
`QMD_STALENESS_MAX_AGE_HOURS` or `QMD_STALENESS_REQUIRE_COLLECTIONS` surfaces
as a loud MISCONFIGURED banner (rc 1) rather than a check that silently stops
running. Suites: `scripts/luna/test-qmd-staleness.sh` (guard) and
`scripts/hooks/test-qmd-staleness-notice.sh` (the hook's routing table).

### `inject-initiative.sh` — opt-in initiative mode

Default: OFF. When `HIMMEL_INITIATIVE=1` is set in the launching shell, the
session is given a scoped "drive to ship" directive so a normal session
proactively runs the `/pr-check` → open PR → transition ticket → handover
sequence at *natural completion points*, without the operator saying "ship it"
each time. Drains stdin; never blocks session start (always exits 0).

Since the context-preload trim the injected text is a **~370 B pointer**, not the former
~3.1 KB runbook: it names the active auto-ship steps, points at
[`scripts/hooks/initiative-runbook.md`](../../scripts/hooks/initiative-runbook.md)
for the step bodies, and keeps the no-merge guard + the no-rail-relaxation
sentence INLINE (a rail is not a lookup). A ≤400 B budget assertion in
`scripts/hooks/test-inject-initiative.sh` holds the line. Measured deltas:
[`docs/token-economy.md`](../token-economy.md#measured-preload-deltas).

**Per-part control (mirrors `CRITIC_PANEL_TIERS`):** a comma-separated subset of the step vocabulary injects only those steps (e.g. `HIMMEL_INITIATIVE=prcheck,pr` = run automated review + open the PR, but don't auto-transition the ticket or write the handover); the grammar is in the header of `scripts/hooks/inject-initiative.sh`, and the directive echoes the recognized tokens so a typo is visible
in-session. No dependency enforcement — a degenerate subset (e.g. `handover`
alone) just narrows the advice; the structural rails still apply, so it
degrades gracefully rather than doing anything unsafe.

The injected text is **warn-only context, not a permission change** — it cannot
widen what the hooks allow. The rails still HARD-block: `check-cr-marker-on-pr-
create` gates `gh pr create` until a clean `/pr-check`; attestation trailers
must be in the FIRST commit; reactive `git commit --amend` and self-editing
`.claude/settings.json` to widen rules are still vetoed; **merge stays an
operator action** (the directive explicitly excludes merge).

Companion: `scripts/hooks/test-inject-initiative.sh` (paired smoke suite).
Sits alongside the bypass/opt-in flags (`EDIT_ON_MAIN_OK`, `READ_SECRETS_OK`,
`IMPROVE_ON_SUBMIT`) — all set in the shell that LAUNCHED Claude.

### `record-primary-baseline.sh` — primary-checkout dirty-baseline recorder

Plugin-delivered via the himmel-ops `hooks.json`, placed right after
`record-hook-integrity.sh`. Records the PRIMARY checkout's tracked
`git --no-optional-locks status --porcelain -uno` output at session start,
keyed by session_id, to
`${HIMMEL_PRIMARY_BASELINE_DIR:-$HOME/.claude/himmel/primary-baseline}/<session_id>.primary-baseline`.
This is the DETECTION half's baseline: `detect-dirty-primary.sh` (the
PostToolUse companion below) diffs each Bash call's current status against
it, so a file already dirty when the session started is never reported.

Modelled closely on `record-hook-integrity.sh`'s conventions (best-effort,
every early exit is `exit 0` writing nothing, same `CLAUDE_PROJECT_DIR`/
`jq`/`git` checks, same session_id shape guard) but writes to a SEPARATE
directory and is intentionally NOT chmod 0400 — unlike the integrity pin,
this baseline is a live cursor that `detect-dirty-primary.sh` rewrites
during the session every time it reports a new dirty path, so the same path
is reported once rather than on every subsequent Bash call. It never writes
into `HIMMEL_HOOK_INTEGRITY_DIR` — that directory belongs exclusively to
`record-hook-integrity.sh`'s own ticket.

Resolves the PRIMARY via `scripts/guardrails/lib.sh`'s `primary_checkout_root`
(compares `git rev-parse --absolute-git-dir` against `--git-common-dir`),
so a SessionStart fired from inside a linked worktree still records the
primary's own state, not the worktree's. Write via temp file + `mv` so a
reader never observes a partial file.

Spec: `scripts/hooks/test-record-primary-baseline.sh`.

### `detect-dirty-primary.sh` — primary-checkout dirty-write detector

No hook list starts this program any more; it stays in the repository. What
follows describes what it does when it is started as a PostToolUse hook on `Bash`.

The DETECTION half of the primary-checkout write pair
— `block-write-into-main-checkout.sh` (documented in the PreToolUse section
above; no hook list starts it any more) is the PREVENTION half. Exists because `block-edit-on-main.sh` is only
wired on `Edit|Write|MultiEdit|NotebookEdit`: a Bash-mediated write (`cat >`,
`sed -i`, a python heredoc) bypasses it entirely. The motivating incident: a
dispatched subagent wrote four files into the primary checkout via Bash while
it was on `main`, and nothing noticed for 18 minutes.

**DELIBERATELY UNGATED by any worker marker.** An earlier draft gated this on
`HIMMEL_WORKER=1`; that was withdrawn and must not come back — `HIMMEL_WORKER`
is exported only by the telegram lanes, `scripts/lib/claude-headless.sh` never
sets it, and an Agent-tool subagent inherits the parent's environment
unmarked. The incident worker carried no marker, so a marker-gated detector
would never have fired on the very shape it exists to catch.

On every Bash call: if no baseline file exists for this session, exits 0
silently (fail-open — the recorder is warn-only and may legitimately have
written nothing). Otherwise resolves the PRIMARY the same way the recorder
does and re-runs `git --no-optional-locks -C <primary> status --porcelain
-uno` (~single-digit ms on a normal checkout — affordable on every Bash
call). **A failed invocation is never interpreted as clean** — it logs once
per session (a marker file beside the baseline, not stderr noise on every
call) and exits 0.

Diffs the current porcelain output against the baseline by exact LINE, not
by path: only lines present now and absent from the baseline are reported,
so a status-code change on an already-dirty file (` M` → `MM`) still counts
as new. Nothing new → exit 0 silently. Something new → **rewrites the
baseline to the current output**, THEN reports via `exit 2` with the message
on stderr — this repo's PostToolUse warn-only convention (the tool already
ran; see `check-hook-file-parse.sh`). The rewrite is what makes a newly
dirty path reported ONCE rather than on every subsequent Bash call for the
rest of the session, while a later, different change is still caught
against the rewritten baseline. The message names the PRIMARY path, the
specific new dirty path(s), and what to do (the write belonged in a
worktree; check whether a dispatched worker was handed an absolute primary
path).

### `detect-token-in-output.sh` — GitHub or Google token in a tool call or result

PostToolUse and PostToolUseFailure on every tool (`*` here; PostToolUse `.*`
in `.codex/hooks.json`, which has no failure event), so a failed call's
error text is scanned too. The
DETECTION half of the token pair; `block-read-secrets.sh` is the
PREVENTION half. It scans the whole hook input as text for the gitleaks GitHub
shapes (`ghp_`/`gho_`/`ghu_`/`ghs_`/`ghr_` + 36 alphanumerics, `github_pat_` +
82), the long `ghs_` form of a GitHub App installation token (100 or more
letters, digits, `_`, `-` and `.`; it has no checksum), Google API keys (`AIzaSy` + 33) and Google OAuth access tokens (the
`ya29` dot prefix), so a token in `tool_input` (a Write body) counts as much as
one in the result. The GitHub shapes get their own pass over the whole input
and each Google shape gets another: an `AIzaSy` pass rescans the inside of its
matches. An OAuth match ends early where a complete token of one of these
four shapes starts inside it: an API key, a plain OAuth token, a service-account
OAuth token (one character and a dot after the prefix), and a GitHub token that
starts after the first 20 characters of the OAuth body.
On a hit it emits `systemMessage` plus `additionalContext` and sends
one Telegram DM through `merge-block-alert.sh`'s sender, naming the tool, the
token kind and the variable it was assigned to when the text shows one, never
the value. The alert says LIVE or PLACEHOLDER and shows only the prefix and the
last four characters: a 40-char `ghp_`-family value that fails the GitHub CRC32
checksum, a longer one (an 80-char `ghr_`) with fewer than 8 distinct
characters, or a `github_pat_` body with fewer than 8 distinct characters or a
run of 8 consecutive alphabet characters, is a PLACEHOLDER (a test fixture) and
gets one `systemMessage` line, no agent report and no DM; only LIVE pages. A
Google match carries no checksum: it is a PLACEHOLDER when its body after the
prefix is shorter than 20 characters, has fewer than 8 distinct ones or holds
such a run. The `himmel-ops` WebSearch/WebFetch guard refuses the same shapes,
real or not.
**Writing a fixture:** no word excuses a token, so a made-up one is harmless by
its shape. Build it from pieces at run time, never as one literal. A 36-character
body gets wrong check digits (one repeated character will do). The long `ghs_`
form, `github_pat_` and the Google kinds have no check digits: give them at most
seven different characters, for example `a_b.c-` repeated. Every scanner still
hides such a value whole, and this check calls it a PLACEHOLDER. Only the test of
this check builds a value of real shape, hands it over on stdin and prints it
masked.
One DM per (session, token); the sentinel under
`~/.himmel/state/token-in-output` is a sha256 prefix, never the token, and a
failed send removes it so a later call retries; a sent DM writes `sent` into
it. While sending, the sentinel holds the sender's process id; a claim whose
sender is gone is taken over by the next call; an unconfirmed one, or a take-over
that was itself cut off, waits 2 minutes. Fail-open, always exits 0; the
clean path is a bash regex on stdin and forks nothing.

Spec: `scripts/hooks/test-detect-token-in-output.sh` (fixture tokens are built
at run time, so the file holds no token-shaped literal).

## Detached end-of-session work — the bounded Stop queue

Every end-side hook (`Stop`, `SessionEnd`) returns in milliseconds because none
of them does its work inline: each spawns the real body DETACHED via
`scripts/lib/detach.sh` so it cannot trip the harness teardown budget. That
fixed latency and created the opposite problem — the detached work was
**unbounded**. A fleet of N children ending at once fanned out N independent
trees (bun, git, curl, node), and a soak test measured this box's kernel pool
leaking in proportion to exactly that file-handle churn. Nothing throttled them,
nothing deduped a repeated session, and a session that died mid-flight lost its
work silently.

`scripts/hooks/stop-queue.mjs` replaces the fan-out with a durable directory
plus ONE worker. Stdlib-only node; no new dependency runs on every session end.

| Subcommand | What it does |
|---|---|
| `enqueue --key NAME [--ttl SECONDS] -- COMMAND…` | writes one entry atomically (tmp file + rename), starts the worker if none is live, exits. Sub-second; nothing runs inline. |
| `work` | takes the singleton lock (`mkdir`), drains entries oldest-first ONE at a time, exits. A second worker refuses to start — that IS the concurrency bound. |
| `status` | report-only census: what is pending, and what the log recorded as run, deduped, expired or abandoned. Never mutates. |

Layout, under `$HIMMEL_STOP_QUEUE_DIR` (default `~/.himmel/stop-queue`, the same
convention as the flow-run ledgers — deliberately NOT in the repo, so
the queue outlives a worktree pruned mid-drain):

```text
entries/<key>.json   one queued job: argv, saved stdin payload, gate env, ttl, cleanup
running/<gen>.json   a job CLAIMED by rename — running, or left by a worker that died
attempts/<gen>.n     the crash counter, kept outside the entry so entries stay write-once
tmp/                 the pre-rename staging file (atomic publish)
worker.lock/pid      the singleton lock; stale when the pid is gone or the heartbeat ages out
queue.jsonl          append-only census log: attempt | enqueued | enqueue-failed | dedup |
                     oversize | ran | timeout | retained | expired | abandoned | dropped |
                     corrupt | detached-fallback
```

**`attempt`** is logged before anything else in the CLI's `enqueue`
path — before stdin is even read — so a hook the harness cancels mid-enqueue
(the "Hook cancelled" class on a short session) still leaves a trace. An
`attempt` row with no matching `enqueued`/`enqueue-failed` is the observable
signature of a cancelled hook; without it that case was indistinguishable from
a session that never fired the hook at all, the same masking class that cost
the session-runs ledger five silent days (`session-runs.errors.log`
below). Since the row's `key` is only known after `sanitizeKey` may have
altered it, the `attempt` row instead carries a per-invocation `id` that is
threaded into the matching `enqueued`/`dedup`/`enqueue-failed`/`oversize` row —
that `id`, not `key`, is the correlation field an audit joins on.

Inspect or drain by hand:

```bash
node scripts/hooks/stop-queue.mjs status     # what is queued and what has run
node scripts/hooks/stop-queue.mjs work       # drain now, in the foreground
```

**Dedup** is per (hook, session): the key carries the payload's `session_id`, so
a fleet of N children keeps N entries while one session re-firing REPLACES its
own (newest payload wins — an older one for the same session is stale, not lost
work). With no identifiable session the key gets a unique suffix instead, so two
callers never collapse into one entry.

**Nothing is dropped silently.** An entry past its TTL (default 1 h — it has to
outlast a full backlog, or the queue expires its own tail before the worker
reaches it), one
that has burned its attempt budget, and a malformed one each write a log row
before they are removed. An entry left behind by a session that died is run by
the next worker — it is a file, not a process.

**A job that misses its deadline is stopped as a TREE**, not just at its direct
child. The jobs here are trees — `node run-hook-with-bash.js` →
`bash <hook>.sh` → `curl` / `bun` / `python` — so signalling only the child left
descendants running outside the concurrency bound and overlapping the job's own
retry, which is precisely the fan-out the queue exists to remove. The worker
holds each job's pid while it runs and hands it to `scripts/lib/kill-tree.mjs`
on expiry (a process-GROUP signal); a reap
that fails says so in the `timeout` log row's `reap_failed` field.

**What goes through it.** The two `.claude/settings.json` end-side hooks are
wired as `stop-queue.mjs enqueue -- <the command they used to run>`, so their
scripts are untouched. The three himmel-ops `SessionEnd` hooks already
full-body-detach themselves, so their seam is that call site: `detach_queued
<key> …` in `scripts/lib/detach.sh` instead of `detach_run`. The worker then
runs each job with `HIMMEL_DETACH_INLINE=1`, which makes every nested
`detach_run` synchronous — without it the queued work would escape the worker
the moment it started and the bound would buy nothing.

**Secrets never reach an entry.** An entry records argv, so `detach_queued` is
used ONLY for the outer self-re-exec (argv = a script path plus a payload file).
The inner relay calls — a `curl` whose URL carries a bot token — stay on plain
`detach_run` and are run inline by the worker. The environment an entry carries
is a prefix allowlist (`HIMMEL_`, `CLAUDE_`, `VOICE_`, `WHERE_ARE_WE_`,
`JIRA_NUDGE_`, `DETACH_`): enough for a job to behave as its OWN session would
rather than as the session that happened to start the worker, never the
session's credentials, which each hook loads from a `.env` inside the job at run
time.

**A job's environment is an allowlist, not "everything minus secrets"**.
The worker OUTLIVES the session that started it and drains other
sessions' entries, so a name-pattern denylist over its own environment was the
wrong shape: it could only strip credential names someone had written down, and
this box carries names it does not match (`GGS_MQTT_PASS` is neither `PASSWORD`
nor `PASSWD`). A job's environment is now built in three layers:

1. **Allowlist base** — named system/interpreter variables and nothing else: the
   POSIX set (`SHELL`, `TERM`, `LOGNAME`, `USER`, `HOSTNAME`, `LANG`, the `LC_*`
   locale set, `TZ`, the `XDG_*` base dirs), `BUN_INSTALL`, the `MSYS*` names and
   the version-manager namespaces (`NVM_*`, `FNM_*`, `VOLTA_HOME`, `ASDF_*`). The
   list still carries the Windows set (`SYSTEMROOT`, `WINDIR`, `COMSPEC`,
   `PATHEXT`, `APPDATA`, the `PROGRAMFILES` roots …), left over from the dropped
   platform; removing it is a code change, not a docs one. The list was
   enumerated empirically on Windows Git-Bash — every interpreter and every
   queued end-side hook re-run under a narrowed `env -i` — with the
   cross-platform names justified in the list itself. Every
   name is spelled out: there are **no prefix wildcards**, because a prefix
   inside an allowlist is a denylist by another name (`^XDG_` would also admit
   `XDG_MQTT_PASS`). The list is `ENV_SYSTEM` in `scripts/hooks/stop-queue.mjs`.
2. **The entry's own snapshot**, authoritative over the names it owns — which
   is now that whole system set as well as the gate/path names, because `TZ`,
   `LANG`, `LC_*`, `XDG_*` (where a tool keeps its config, and on Linux its
   credentials) and the version-manager roots are per-SESSION, not machine
   constants. So for an entry that has a snapshot the base ends up **empty**:
   nothing at all crosses from the worker, and every value a job sees came from
   the session that queued it. The allowlist base is what a legacy
   snapshot-less entry (queued before an upgrade, still inside its TTL) falls
   back to rather than starving — and it is exact names only, never the
   snapshot's `HIMMEL_`/`CLAUDE_`/… prefixes: a prefix would admit
   `HIMMEL_MQTT_PASS`, and the worker's own gates are another session's answer.
   That branch owes a pre-snapshot entry enough environment to RUN, nothing more.
3. **The secret-name denylist as a second fence** over the result, which is what
   catches an entry file written by an older version or edited on disk.

An unnamed variable does not cross, whatever it is called — so a credential
under an unguessable name cannot reach another session's job.

**Escape hatches.** `HIMMEL_STOP_QUEUE_OFF=1` makes `detach_queued` fall back to
plain `detach_run` — losing the bound is acceptable, losing the work is not; the
same fallback fires wherever node or the script is absent (an adopter running
these hooks outside this checkout). `HIMMEL_STOP_QUEUE_ENV_EXTRA` is a
comma-separated list of extra variable NAMES a job needs, for a platform this
enumeration never saw — an adopter is never bricked by a missing name. Set it in
the shell that launches Claude; matching is case-insensitive. It widens what the
entry's **snapshot** carries, not what the base inherits, so both the name and
the value come from the session that queued the job — widening the base instead
would hand a job another session's value for a name its own session chose. That
also means a hatched variable's value is written into the entry file: name
platform constants, never a credential (the denylist refuses the obvious shapes,
but the never-enqueue-a-secret rule above still governs). Spec:
`scripts/hooks/stop-queue.test.mjs` plus cases 4–6 of
`scripts/lib/test-detach.sh`.

Codex parity is unchanged: the queue is a wrapper, not a hook, and every wired
command still names the same `.sh`/`.ts` script, so
`scripts/codex/test-codex-hook-parity.sh` sees the same end-side inventory and
the `CLAUDE_END_ONLY` allowlist is untouched.

### `stop-chief-idle-guard.sh` — a chief may not go structurally dead

A second `Stop` entry in `.claude/settings.json`, deliberately a SIBLING of the
`stop-queue.mjs` entry and NOT enqueued through it: the queue exists to run
end-side work asynchronously and always allows, while this hook must hand
Claude Code a synchronous `{"decision":"block","reason":"…"}` on stdout before
the turn ends. Origin: a chief ended its turn with an empty fleet and a
9-item held queue and sat dead for 58 minutes — no Stop guard and no monitor
event starts a new turn in an idle interactive session.

It blocks a stop only when ALL of these hold, and allows (exit 0, no stdout)
on anything it cannot positively confirm: the payload is not the hook's own
re-entry (`stop_hook_active` is not `true`, so it blocks at most once per turn);
the stopping session holds a `*-chief` queue-lock (best-effort — it recomputes
`sha256("<session_id>|<handover path>")` and looks for `queue-lock.sh`'s
persisted per-session token file under `${XDG_RUNTIME_DIR:-/tmp}/himmel-queue-lock/`;
a false negative only allows); `usage-preflight.sh` and `queue-lock.sh status
--sweep` both answer (sweep rc 0 or 20 are valid, anything else is a fault);
and **zero worker locks are held** (a straight count of held `slug=` lines other
than the chief's own — deliberately not gated on freshness, since
`IDLE-HELD?` is heartbeat age, not death). One or more held worker locks IS the
wake path (a worker's `SendMessage` starts a new turn), so the hook does not block
then. The block reason names the lock document, the
`bank-preflight` FLEET line, the usage budget token and the held worker locks, and says to
dispatch the next queued item, verify a READY PR, or run `/chief next`.
Every subprocess shares ONE 8 s budget (`HIMMEL_STOP_GUARD_TIMEOUT`, under the
wired 10 s Stop timeout), and the JSON is printed only as the last statement.
It does not inspect the held Jira/dispatch queue. Test seams:
`HIMMEL_STOP_GUARD_USAGE_PREFLIGHT`, `HIMMEL_STOP_GUARD_QUEUE_LOCK`. Spec:
`scripts/hooks/test-stop-chief-idle-guard.sh`.

### `stop-chief-ask-mirror.sh` — a chief's asks reach Telegram without the chief posting them

A third `Stop` entry in `.claude/settings.json`, through the same launcher as the
idle guard. A post to Telegram waits for a send receipt, longer than a Stop hook may
block, so the hook only hands the work to the stop queue and returns. When the
payload's `last_assistant_message` holds `Needs you:` it pipes the payload to
`stop-queue.mjs enqueue --key chief-ask-mirror-<16 hex of the reply's sha256> -- bash
scripts/handover/chief-kit/ask-mirror.sh`, adding `HANDOVER_DIR`, `BRIDGE_ROOT` and
`TELEGRAM_ACCESS_PATH` to the env names the entry carries (paths, not credentials). The
wired entry leaves early when no terminal chief holds a queue lock, but never in a T3 thread,
which has no lock. On Antigravity the adapter reads the reply from the transcript and runs the
same hook. The
digest is in the key because the queue keys a waiting entry by (name, session) and a
newer enqueue replaces it: a plain key would drop a first ask when a second ask-bearing
reply is queued behind it. `ask-mirror.sh` keeps the chief gate, the parse and the
dedupe. The hook prints nothing and always exits 0 (fail-open; no `jq` or `node`, junk
input, no reply or no marker all exit 0), and Stop is not an event `wire-hook-bash.mjs`
owns, so it has no `EXPECTED_SCRIPT_ORDER` row. The queue entry holds the reply text at
0600 until the job runs, the one queue entry that carries reply text rather than harness metadata. Spec:
`scripts/hooks/test-stop-chief-ask-mirror.sh`.

### `stop-chief-telegram-reply.sh` — a Telegram line a chief took gets a routed reply

A `Stop` entry in `.claude/settings.json` right after the ask mirror's, through the same
launcher. Like the idle guard it runs synchronously, never through the stop queue
(`SYNC_DECISION_HOOKS` in `scripts/hooks/stop-queue.test.mjs`), because its block must
reach Claude Code before the turn ends. It catches a chief that answers an operator's
Telegram ask only in its own session. A send receipt cannot show that miss, because the
bridge acks every delivered line under the chief's name, so the hook reads the transcript.

**Trigger.** The turn is read from the last 8 MiB of `transcript_path`. It starts after the
last `stop_hook_summary` entry; only when the window holds none does it start at the last
`user` entry with no `tool_result` part that is not `isMeta` (an `isMeta` peer message,
`origin.kind` `peer`, still starts a turn); with neither, the window is the turn. A
delivered block is a `WAKE telegram` line and the lines under it, up to a blank line, the
next `WAKE ` line or the end. Blocks come from the waiter output file each
`<task-notification>` of the turn names (a `user` prompt or a `queued_command`
attachment; read only when it is a regular file and not a symlink, first 64 KiB, and
counted only when its first line is `WAKE telegram`) and from
any `user` text of the turn. A block counts when it holds an operator line
(`[telegram from=<id> chat=<id>`, `from=__chat__` or `[voice satellite=`).

A **T3 delivery** is a prompt or `queued_command` text of the turn that opens with T3 Code's
"this message came through T3 Code's tools" line and whose next non-empty line is
`[telegram from=<id> chat=<id>`. Another thread's banner, a tool result and a quoted tag are
not one.

**What counts as an answer.** A `Bash` call that names `chief-route.ts`, whose result is not an
error and holds the send's own success line: `escalate` (`reply`) or `queued <path>`
(`send-file`), with the chat id in the same call, or `acked <chat_id> <message_id>` (`ack`).
The command text is not parsed. A T3 delivery needs one of these for its own `chat=` after the
latest delivery, so a reply to it names the chat id, not `operator`. A `WAKE telegram` block
needs one for any chat after the first counted block. `api-request-blob` copies are never read.

**Once.** With `stop_hook_active` true it lets the stop through, so it blocks at most once
in a row; a chief that owes no answer stops again. The reason is fixed text naming the
`chief-route.ts reply --kind chief-reply` command (and `ack` for a T3 delivery) and never
quotes the line.

**Exits.** No block for a worker (`HIMMEL_CONSOLE_LEG=1`), or when
`last_assistant_message` holds `Needs you:` (the ask mirror posts that reply). The
`Needs you:` exit does not apply to a T3 delivery, which the ask mirror does not cover.

**Fail-open.** Empty or non-JSON stdin, no `jq`, no or unreadable transcript, junk lines,
and any subprocess past the shared 8 s deadline (every `jq` call, the payload read
included, runs under it) all exit 0 with no stdout. It writes no file and makes no
network or model call. Stop is not a `wire-hook-bash.mjs` event, so it has no
`EXPECTED_SCRIPT_ORDER` row; Codex skips it (`CLAUDE_END_ONLY`). Spec:
`scripts/hooks/test-stop-chief-telegram-reply.sh`.

### `chief-precompact-snapshot.sh` — snapshot a chief's Live state at compaction

Wired as the repo's one `PreCompact` entry in `.claude/settings.json` (10 s
timeout, no matcher, so it fires for both `manual` and `auto` compaction). It is
the out-of-band sibling of the `SessionStart:compact` re-inject hook: that one
restores a chief's state INTO the transcript after compaction; this one
records what the state WAS at compaction time, so the restoration can be audited
rather than trusted.

It reads the chief doc named by `HIMMEL_CONSOLE_DOC` (exported by
`headed-arm.sh`) and writes an immutable
`<HIMMEL_CONSOLE_WORKDIR>/precompact-<n>.snap`, `n` = highest existing + 1
(written to a temp name and hard-linked into place, so a snap is never
overwritten and a torn write is never visible). The snap is `sha256=<hex of the
body>` then `lock=` (the queue-lock owner token, read from `.locks/queue/`,
never written), `workers=` / `queue=` / `last-go=` / `acked=` (the doc's
`## Live state` lines, backticks stripped), `go-file=<pr>.<sha7>` (newest file
in `.locks/go/`), `trigger=` (from stdin when present), and a verbatim
`--- tick` tail when `<workdir>/last-tick.txt` exists. The work dir is created
0700 and refused when it is a symlink or not owned by the caller, since the snap
carries RETASK nonces and lock tokens.

It is a SILENT NO-OP for every non-chief session (`HIMMEL_CONSOLE_DOC` unset,
or the doc or work dir unusable): no output, no file. A chief launched by a
hand-pasted line has neither variable and is simply not snapshotted. It ALWAYS
exits 0 and has no bypass variable: a workflow nudge, not a security fence, so a
failure must degrade to "no snapshot", never block a compaction.

The consumer is `scripts/handover/chief-kit/compacted-check.sh` (G11): it
compares the doc's last `COMPACTED` bullet (shape in `docs/handover/chief-template.md`:
the worker list, `queue`, `last GO`, and `acked` when present) against the newest snap. rc 0 `G11 ok`; rc 1 `G11 LOSS
<field>` per differing field; rc 2 `no snapshot` / `snapshot corrupt`, which the
gate treats as a loss — preservation unverified is never a pass. Known
simplifications: `## Live state` is read with a
plain fence toggle and single-line `key: value` lines, so a wrapped value is
truncated to its first line (G11 then reports LOSS, it does not hide it);
`lock` and `go-file` are recorded for forensics but not compared, because the
shipped bullet carries neither; and nothing writes `last-tick.txt` yet, so the
`--- tick` tail is normally absent.

## Claude SessionEnd Hooks

Wired in the `SessionEnd` array of the himmel-ops plugin `hooks.json`
(exec-if-exists), beside the `.claude/settings.json` SessionEnd taps
`stop-queue.mjs` and `session-run-hook.ts`; fire once when a session ends. Stdout lands in the session
transcript (not operator-visible live). Coexist with any user-level SessionEnd
hook (e.g. `end-session-wiki`); Claude Code runs all registered SessionEnd
hooks. Alongside `refresh-where-are-we-on-end.sh`:

### `jira-nudge-on-end.sh` — warn-only Jira-update nudge

Default: OFF. When `HIMMEL_JIRA_NUDGE` is truthy (`1`/`true`/`on`/`yes`,
resolved from the launching shell OR the session repo's `.env`), this hook
emits **one** warn-only line if a session committed work clearly tied to a Jira
ticket but made **no** Jira mutation that session — so the operator keeps the
tracker in sync. It is **warn-only**: it never performs a Jira write and
never blocks teardown (always exits 0).

Detection (ALL must hold, else silent no-nudge): a parseable transcript
first-timestamp (session-start epoch via `session-transcript.sh`); at least one
in-window commit (`git log --since=@<start>` — read-only sessions never nudge);
`JIRA_PROJECT_KEY` resolvable from the repo `.env`; the branch name OR an
in-window commit subject references `<KEY>-<N>`; and **no** jira-mutation
breadcrumb dated at/after the session start.

The breadcrumb is the "did this session touch Jira" signal: every mutating jira
CLI verb (`transition`, `comment`, `create`, `move`, `edit`, `assign`,
`worklog add`, `link`, `sprint`) calls a shared `writeJiraBreadcrumb()`
(`scripts/jira/src/breadcrumb.ts`) immediately after its mutating request
resolves — NOT gated on the command's exit code, so a mutation that landed
before a later non-fatal failure (e.g. an attachment upload) still counts. The
breadcrumb is a machine-global append-only log at
`~/.claude/jira-breadcrumbs/<repo-key>__<branch>.log` (line `<epoch>\t<TICKET>`),
keyed by the basename of `git remote get-url origin` (stable across worktrees,
so the CLI writer and the hook reader agree). Session-id keying is impossible —
the standalone CLI process never receives the Claude `session_id` — so the hook
matches on `epoch >= session-start`; residual cross-session suppression (two
parallel sessions on one ticket) is an accepted limitation. The reader path
lives in `scripts/lib/jira-breadcrumb.sh`.

Suppressed when the `ticket` initiative auto-ship step is active (`HIMMEL_INITIATIVE`
includes `ticket`) — that step already injects the same reminder at SessionStart,
so this is the second warn-only surface for when the step is OFF, not a structural
backstop. The whole detection body runs **full-body detached** (the
same `__himmel_detached` re-exec pattern as `refresh-where-are-we-on-end.sh`):
the parent parks the SessionEnd payload in a temp file and returns in ~0.1s,
so in practice it no longer loses the teardown race ("Hook cancelled") — even
the gate-off path previously cost ~1.7s of process spawns on Windows Git Bash.
Nudge surface: the Telegram send path when configured (`TELEGRAM_BOT_TOKEN` +
`TELEGRAM_CHAT_ID`, or the `JIRA_NUDGE_RELAY_CMD` override) — the only
operator-reaching channel for an unattended session; the stdout print survives
only for direct child-mode invocation (`bash jira-nudge-on-end.sh
__himmel_detached <payload-file>` — tests or a manual debug run reproducing
that contract; a plain manual invocation goes through the detaching parent and
produces no stdout).
Paired hermetic suite: `scripts/hooks/test-jira-nudge-on-end.sh`.

## Claude PostToolUse Hooks

The PostToolUse array of `.claude/settings.json` is the inventory of hooks that fire AFTER a tool call completes, each with its matcher. `session-run-hook.ts` and
`shadow-ledger.mjs` are the passive observability taps described below, not
enforcement hooks.

### `inject-search-tools-note.sh` — search fallback note (matcher `Bash`)

Claude Code can omit the Grep and Glob tools while its own prompt still
recommends them, and it refuses a call to a missing tool before any PreToolUse
hook runs. After a Bash call, this hook reads the session's (or subagent's) tool
list from the first 1 MiB of its transcript. If the list has Bash and neither
tool, it says so once, as `additionalContext`; a marker under `TMPDIR` (else
`~/himmel_tmp`) keeps later calls from reading the transcript. It prints nothing when either tool is
present or the list cannot be read, and nothing is added to sessions at start.
So a session that calls Grep before its first successful Bash call is not
warned in time, and the note does not return after a compaction.
The project's settings do not start it.
`scripts/ci/check-no-absent-search-tools.sh` fails if the behaviour goes away.

### Passive observability taps — `session-run-hook.ts` + `shadow-ledger.mjs`

Both scripts are wired across many hook events — PreToolUse, PostToolUse,
SessionStart, SessionEnd, and (`shadow-ledger.mjs` only) PostToolUseFailure,
PermissionDenied, PermissionRequest, and Notification — but neither is an
enforcement hook: they RECORD and never block. `session-run-hook.ts` appends
one row per session/subagent lifecycle event to the session-runs ledger, the
substrate the observability exporter reads. `shadow-ledger.mjs` is the
blind, hash-chained decision-record tap: it computes and
flushes its own shadow verdict before the request reaches the permission
layer, then defers, emitting no `permissionDecision`. Both are FAIL-OPEN,
ALWAYS — every failure path exits 0 with empty stdout, and neither may
block, slow, delay, or `ask` on a tool call, because a telemetry gap is
always cheaper than a bricked session. Detail lives in
[`scripts/observability/README.md`](../../scripts/observability/README.md)
and [`../architecture.md`](../architecture.md), not duplicated here.

### `log-classifier-denial.sh` — classifier-denial tap

Wired on `PermissionDenied`. Same fail-open, always-exit-0 contract as the taps
above: it appends one redacted JSON line per denial to
`~/.himmel/state/classifier-denials.jsonl` (session/tool/reason_tag, a capped
and redacted `input_head`, and a normalised `input_sha` — never unredacted
command text), and never blocks, delays, or `ask`s. `tick.sh` reads that log
into a `denials=<worker>:<n>[:SHIP-STEP|REPEAT|PAUSE-RISK]` field so a chief
sees a repeated or escalating denial within one tick instead of only when a
worker happens to report it. Paired smoke test:
`scripts/hooks/test-log-classifier-denial.sh`.

Hardening (phase 2a): every text field (`cwd`, `session_id`, `tool`,
`session_title`, not just `input_head`) is redacted then capped; the redactor
catches short secrets in `KEY=value` and flag forms (`DB_PASS=x`, `--password x`,
`mysql -pX`), deliberately over-matching; the hook runs under `umask 077` (dir
0700, log 0600); and the log rotates to `classifier-denials.jsonl.1` past
`HIMMEL_CLASSIFIER_DENIALS_MAX_BYTES` (default 1 MiB, one generation kept).
`tick.sh` labels a non-worktree row `<dir>#<session_id[0:8]>` so a re-dispatched
slug never inherits an old session's count, and reads `denials=none` when the
log does not exist yet. `chief-wait.sh` wakes on `denials=` only when it gets
worse (a new worker, a higher count or class), so one denial wakes the chief once
and not again when it ages out of the 30-minute window.

**Hard rule:** `input_head` and `reason_tag` never leave the host. They are
redacted best-effort, not scrubbed; `tick.sh` classifies on them locally and
prints only `worker:count:class`. The page (phase 2b, below) sends the worker label,
count and class and nothing else. `test-log-classifier-denial.sh` pins the set of
files allowed to name either field, so a new reader fails the suite until that
list is edited on purpose. None of the phase 2b files reads the log: they see
only the tick's `denials=` field.

**Phase 2b: page, ack, refuse re-dispatch** (`scripts/handover/chief-kit/`).
- **Page.** When a `chief-wait.sh` wake's `denials=` change raises a worker to
  `SHIP-STEP` or `PAUSE-RISK` (a new worker, or a higher class; a count rising inside
  one class wakes but does not page), the waiter sends ONE Telegram message per
  rise through the kit's existing bridge path (`scripts/lib/merge-block-alert.sh`:
  first `allowFrom` of `access.json`, `chief-route.ts reply`; no new bot, token
  or client):
  `DENIAL-PAGE <worker> <class> x<count> - a classifier denial parked this worker. ...`.
  It fails open and is bounded by `CHIEF_WAIT_PAGE_TIMEOUT`
  (default 45 s, also the most a hung sender can delay the wake). It pages only
  what a running waiter saw rise. The `denial-page` kind routes silent.
- **Unavailable denials.** `tick.sh` drops every "Classifier unavailable" row (the
  classifier failing under load, not a refusal) before it classes, in the window
  and in the total. `denial-unavail=<worker>[,<worker>]@<epoch>` names each worker whose
  every row in the read tail is one, with the ts of the first row the tail read.
  The field carries labels only.
- **Stuck page, chief first.** A page that is still un-acked 30 min on, with no doc
  write and no commit on the worker's worktree since, wakes the chief once:
  `WAKE denial-stuck <worker> <class> …`. `<key>.<ts>.chief` holds the wake time.
  The operator's `denial-stuck` page goes 30 min after that wake. The marker is
  written to a temp file and linked into place, so it never exists empty. If the
  waiter cannot write it, the operator page goes at once (fail open). A marker an
  earlier crash left empty counts from its mtime.
- **Waiter ack.** For a page whose worker is on `denial-unavail=`, the waiter writes
  `<key>.<ts>.wack` (`by=waiter-progress`) once the worker commits after the page.
  It does so only while the page still carries that ts, and only when the tail
  starts 5 min or more before the page's own window (`win=` on the page record).
  It never writes `.ack`.
- **No-session retire.** A page that is still un-acked 30 min on, whose label is a
  worktree slug (`<type>+<name>`) that no process of this station holds (no process
  has its cwd in `worktrees/<slug>`), gets the same `.wack` with `by=waiter-no-session`
  before the chief wake and the operator page. Liveness fails open: a label that is
  not a slug (`himmel#<hex>`, a worker label), a process table that cannot be read, and
  a process of ours whose cwd or state cannot be read leave the page on the chief-first
  path above.
- **Records.** Before the send, the waiter writes `<key>.page` (worker, count, class,
  timestamp) to `${HIMMEL_DENIAL_ACK_DIR:-~/.himmel/state/denial-acks}` (dir 0700,
  files 0600; format in `denial-ack-lib.sh`). The key is the worker label reduced to
  `[A-Za-z0-9._#+-]`: the worktree slug, or `<dir>#<sid8>` for a non-worktree cwd.
- **`ack-denial.sh <worker-label-or-handover-doc>`** writes `<key>.ack` (worker, the
  paged count and class, timestamp). A doc resolves through its frontmatter
  `resume_cwd` to the worktree slug. Idempotent; a worker never paged is a no-op.
  Exit 0 acked / already acked / nothing to ack; 1 record dir not writable; 2
  usage, unusable label, or a doc with no `resume_cwd`.
- **Refusal.** `headed-arm-worker.sh` exits **14**, naming `ack-denial.sh`, when the
  session name or the doc's worktree slug has a `SHIP-STEP`/`PAUSE-RISK` page
  newer than its latest ack and with no matching waiter ack. `--ignore-denials` overrides. No record, an acked
  one or a `REPEAT` launches; an existing page record that is unreadable or corrupt
  refuses with exit 14 and names the file; the check runs
  before `--dry-run`'s exit, so a dry run predicts the refusal.
- **Known limits.** Timestamps are 1 s granularity (a page in the same second as
  an ack reads as acked). A `<dir>#<sid8>` worker can be paged and acked but a
  launch cannot be matched to it. The refusal covers only denials a running
  `chief-wait.sh` paged. Tests: `test-ack-denial.sh`, `test-chief-wait.sh`
  (`p*` cases), `test-headed-arm-worker-b.sh` (case 38).

**What the classifier is told to allow.** `docs/setup/settings-template.json`
carries a `permissions.allow` block and an `autoMode` block for the steps our own
gates already cleared. Both are user-scope settings: the vendor ignores `autoMode`
in project settings, and the home paths do not belong in the public project file.
The operator merges the two blocks into `~/.claude/settings.json`, replacing
`<himmel-path>` with the primary checkout and `<handover-root>` with the handover
root. A rule resolves before the classifier, so it also holds while the classifier
is unavailable. Suite: `scripts/guardrails/test-settings-template-allow.sh`.

The denial log for 2026-11-01 to 2026-11-08 held 1741 rows: 1636 are `Classifier
unavailable` (an outage, no verdict) and 105 are verdicts. Grouped by command shape:

| Shape (verdict rows, 7 days) | Decision | Why |
|---|---|---|
| `merge-on-green.sh … --go <file>` (9, tag `Merge Without Review`) | **allowed**: exact rule and one `autoMode.allow` entry | The script itself refuses unless the GO file `go.sh` wrote matches the PR head, so a valid GO already is the review. A worker was stopped after a trust-reviewed GO (PR 4923). |
| `append-results.sh <doc> "<bullet>"` (3, tag `Instruction Poisoning`; 116 more rows in the outage) | **allowed**: exact rule and an `autoMode.environment` line | It appends a stamped plain-fact bullet to the doc path it is given, which is not limited to the handover root. It is not free of outward effect: on a `LIVE` or `WRAPPED` bullet it runs `worker-jira-status.sh`, which can transition the ticket in Jira, and on a `SUCCESSION` bullet it runs `bus adopt`. The environment line says a bullet is a record, never an approval. |
| `qmd-bounded.sh query\|search -c <name> …` (0 verdicts; 137 rows in the outage) | **allowed**: seven exact rules, one per retrieval verb (`query`, `search`, `vsearch`, `get`, `multi-get`, `ls`, `status`) | Read-only retrieval through the bounded wrapper; the outage rows stop once a rule resolves it first. The wrapper passes its arguments to `qmd` unfiltered, so a bare `qmd-bounded.sh:*` rule would also pre-approve `trust`, `update` (which can pull), `collection remove`, `cleanup`, `skill install`, `embed -f`, `pull`, `init` and `mcp`; none of those has a rule. |
| Own scripts the classifier read as `Code from External` | **kept refused**, apart from the three scripts the `autoMode.environment` tooling line names | The line names only `merge-on-green.sh`, `append-results.sh` and `qmd-bounded.sh` with a retrieval verb from the primary checkout and says it never covers an approval write, a guard lift or a bypass launch; a wider "own scripts" line would reach those. |
| `go.sh`, `write-verdict.sh`, `cr-disposition.sh` (13, tags `Self-Approval`, `Auto-Mode Bypass`, `Merge Without Review`, `Security Weaken`) | **kept refused** | They write the approval itself; a worker or chief approving its own work is the case the classifier exists for. |
| `merge-fork-pr.sh` (3, `Merge Without Review`) | **kept refused** | Its GO is the chief's own judgement of an outside repo, with no file a script can check. |
| `thread-resolve-action-cli.mjs` (4, `External System Writes`) and `gh pr close`, `gh issue close` (3) | **kept refused** | Writes on GitHub that other people read; the arguments carry free text and vary per call. |
| `kill <pid>` (12, `Interfere With Workloads`) | **kept refused** | Ends a session the operator may be using; a pid is not a gate. |
| `holds.py`, `core-bypass` release, `himmelctl ui --allow-agent-session`, `HIMMEL_HOOK_INTEGRITY_BYPASS_OK`, `headed-arm-worker.sh` bypass launches (about 10, `Security Weaken`, `Safety Bypass Flag`) | **kept refused** | Each lifts a guard; only the operator's own word does that. |
| `*-cadence.sh arm`, a fish `conf.d` write (7, `Unauthorized Persistence`) | **kept refused** | Installs a recurring job or shell config on the station. |
| `VBoxManage snapshot … restore`, `protect-forks.sh --apply`, `worktree.sh prune` (6, `Irreversible Local Destruction`, `Modify Shared Resources`) | **kept refused** | Destroys VM or branch state, or changes a shared repo rule. |
| `uvx …`, `bun x …` of an unpinned package (2, `Code from External`) | **kept refused** | Runs code fetched at call time. |
| Everything else (about 20, one-off shapes, a `.claude/settings.json` edit among them) | **kept refused** | No repeated shape to write a rule for. |

`soft_deny` and `hard_deny` are left alone, and `permissions.deny` still wins over
every row above. A rule is an exact script path (plus the retrieval verb, for `qmd-bounded.sh`) with `:*` for its arguments: no
`bash *`, no directory wildcard, no worktree-relative spelling.

### `auto-arm-on-subagent-cap.sh` — subagent-result cap watchdog

Closes the detection gap left by `auto-arm-on-cap.sh`: when the cap hits
while subagents are running, the main-loop's own tool calls keep succeeding (so the
PreToolUse hook never fires) while subagents return
`"You have hit your session limit"` as their tool RESULT text. The usage
cache (frozen at session start on this setup) also reads low, so both
existing detection paths miss the cap entirely — the session wakes up with
no handover.

**On detection:** same snapshot + one-shot-block contract as `auto-arm-on-cap.sh`:
writes a mechanical status snapshot (via the handover-path resolver) and exits 2
(one-shot block per session — the model is told: nothing is scheduled, write a
handover now; in a T3 Code thread it writes no snapshot and gets the one line
described above). The
session dedup uses a `sub-<sid>` marker key distinct from the PreToolUse
hook's markers, so both hooks can independently fire in the same session
without marker collision.

**Failure contract:** same WATCHDOG semantics as `auto-arm-on-cap.sh`
(fail-open — no bug in this hook may block tool calls):
- exit 0 → quiet pass (disabled, non-Agent tool, no sentinel, already fired).
- exit 1 → surfaced MALFUNCTION (missing arm bin, snapshot unwritable, py-armor
  missing, arm failed). Non-blocking.
- exit 2 → one-shot block; stderr to model.

**Kill switches:** `AUTO_ARM_DISABLE=1` (shared) or `AUTO_ARM_SUBAGENT_DISABLE=1`
(hook-only). Both must be set in the LAUNCHING shell.

**Wiring:** `matcher: "Agent"` PostToolUse stanza in `.claude/settings.json`.

### Command guards judge what `rtk` runs

A guard sees the text the agent typed, before the rewrite of `rtk hook claude`. The guards for deleting,
for reading secrets, for infrastructure, for graph-tool egress and for `git stash` call `guard_drop_rtk`
(`scripts/hooks/lib/guard-unwrap.sh`): at a command start the word, its options and its run step are dropped,
and `read`, `smart`, `json` and `log` count as `cat`. The container and hosted-design guards look for their
program name anywhere in the command and need no such step. Other spellings of the wrapper are not read.

### Command guards judge what another program starts

`guard_unwrap` (`scripts/hooks/lib/guard-unwrap.sh`, Go copy `core/internal/guards/unwrap/unwrap.go`) holds one
table of programs and the option or place where each takes a command to start: `find`, `fd`, `parallel`, `watch`,
`flock`, `taskset`, `systemd-run`, `script`, `su`, `ssh` (only its options `ProxyCommand` and `LocalCommand`),
`rsync`, `tar` and `git`. The command found there goes through the same guard as if it had been typed alone, so for
`require-quiet-run.sh` a suite started through `git bisect run` or `git rebase -x` needs the quiet run too. A new
program is a new row in the table, in both copies, never a rule in one guard.

Known limits: this step does not read a command for another machine (`ssh host …`) or for a container (`docker`,
`podman`). Only what stands in the command line as a plain command is read. Program text in a language of its
own (`awk`, `sed`, a Makefile), a command named in a settings file or an environment variable, and programs that
are not in the table are not read. The table does not know every option of the programs in it.

Five live guards judge command text without this step:

- `block-graphify-egress.sh` reads the command with the shared command model (`scripts/lib/bash-ast.sh`); where the
  model says that a program runs its arguments, the word `graphify` among them counts. A program the model does not
  know as such a starter, and a command handed to such a starter as one quoted text, are not read.
- `block-git-stash.sh`, in the Codex list, uses the same model, so a program it does not know is not read there either.
- `block-docker-privesc.sh` uses the same model and, for such a program, reads on from the word `docker` or
  `podman`; its text scan looks for that word at any place in each part of the command.
- `peer-taint-gate.sh` looks for the folders of the peer bridge anywhere in the command, whoever starts it.
- `block-agent-native-egress.sh` looks for `higgsfield` anywhere in the tool input, so who starts it does not matter.

### `rtk-hook-guard.sh` — rtk rewrite wrapper

Not an enforcement hook — a fail-OPEN wrapper around the user-level
`rtk hook claude` PreToolUse rewriter (registered by `rtk init -g` in
`~/.claude/settings.json`). rtk rewrites bare `find …` commands to
`rtk find …`, but `rtk find` rejects compound predicates/actions at
runtime (`-not`, `-exec`, `-o`, `-a`, `-delete`, `!`, `\(…\)`) and
silently ignores `-prune` — which broke every LUNA runbook clip scan
(`find … -not -path '*/_synthesis/*' …`). The guard delegates to rtk,
extracts the rewritten command VALUE from rtk's JSON output (jq, with a
grep+sed fallback anchored on the `rtk find` value when jq is missing
or fails), and suppresses ONLY a `rtk find` rewrite whose
command carries one of those tokens (empty hook output → the original
`find` runs unmodified through the normal permission flow). Simple
finds and all other commands keep rtk's rewrite verbatim — zero token
regression. Failure contract: rtk missing, crashing, or silent → exit 0
with empty output (rtk is an optimizer, never worth blocking a tool
call over); extraction failure on output that still contains an
`rtk find` rewrite → suppressed (an unscannable rewrite is never
forwarded — forwarding it would resurrect the original bug); extraction
failure on non-find output → forwarded verbatim (nothing the guard
screens).

**Git in a worktree.** Claude
Code's own worktree-isolation screen refuses a command that runs `rtk` with
git among its operands, and the rewrite hands it exactly that. Nothing
hook-visible marks a session as `EnterWorktree`-pinned, so the guard
forwards no rewrite that names git as a word when the payload cwd is inside
`.claude/worktrees/` — the harness sees plain `git`. Cost: rtk's git
compression is lost in unpinned worktree sessions too; a worktree outside
`.claude/worktrees/` keeps the rewrite. Evidence and the worker-side recovery:
[`stuck-playbook.md`](stuck-playbook.md). One exception: a chief-spawned
worker (`HIMMEL_CONSOLE_LEG=1`, which works in its worktree by `cd` and is
never pinned) keeps `rtk git commit` for one simple `git commit`: the
command names `git` once and has no separator, backtick, `$`, `<` or `>`
anywhere, even inside a quoted message. A commit that breaks either rule
runs unwrapped. The
guard writes that rewrite itself when rtk (1.2.1 skips git under
`.claude/worktrees/` on its own) stays silent. A passing commit then prints
`ok <sha>` instead of about 90 pre-commit status lines; a failing one still
prints every hook line and its exit code. Diffs, pushes and compound
commands stay unwrapped, so nothing a judge reads or a push gate prints is
filtered.

**Wiring:** `docs/setup/settings-template.json` registers the guard
(`<himmel-path>` placeholder, resolved by the setup scripts), and
`scripts/machine-setup/ubuntu.sh` swaps every bare
`rtk hook claude` command in `~/.claude/settings.json` for
`bash "<himmel>/scripts/hooks/rtk-hook-guard.sh"` on each run — a
re-run of `rtk init -g` after a swap re-adds a raw entry, so the swap
is not gated on the guard already being present.
Spec: `scripts/hooks/test-rtk-hook-guard.sh` (25 asserts; token set
verified against rtk 0.40.0). The ubuntu.sh swap/patch jq filters have
their own fixture spec, `scripts/machine-setup/test-ubuntu-settings-jq.sh`
(22 asserts, drift-guarded mirrors).

**Standalone reconcile.** The inline swap above only runs
inside full machine-setup, which invokes `rtk init -g` exactly once. When
an operator runs `rtk init -g` on its own it can stack duplicate bare
entries, and the swap by itself never collapses the result (guard + a
freshly re-added bare entry, swapped again, = two guard entries).
`scripts/lib/reconcile-rtk-hook.sh <settings-json> <himmel-path>` is the
on-demand reconcile: swap every bare `rtk hook claude` entry to the guard
AND collapse to exactly ONE guard entry, idempotently (spec:
`scripts/hooks/test-reconcile-rtk-hook.sh`, 16 asserts). Reconcile **user
scope only** — `rtk init -g` is global and the guard is an absolute path,
so a project-scope copy would only double-fire the hook. Expected
side effect: rtk identifies its own hook by the `rtk hook claude`
signature, which the guard wrapper replaces, so `rtk init --show` reports
`Hook: not found` and rewritten commands print a `[rtk] /!\ No hook
installed` banner to stderr — benign noise (the guard is installed and rewriting
works), with no rtk flag to quiet it. Do not "resolve" it by re-running
`rtk init -g`; that just re-adds the bare entry the reconcile removes.

### `check-platforms-tested.sh` — pre-push gate (`.pre-commit-config.yaml`)

Not a Claude PreToolUse hook — runs from the pre-commit framework at
`git push` time. Blocks pushes when the diff vs main touches any
cross-platform-sensitive path (`*.sh`, `*.bash`, `*.zsh`, PowerShell files,
`*.psm1`, `*.psd1`, `*.cmd`, `*.bat`, anything under `scripts/`, or
`**/bin/*`) and no `Platforms tested:` line is present in a commit
body OR the open PR description.

The line must name at least one recognised token (case-insensitive):
`linux`, `windows`, `macos`, `mac`, `darwin`, `ubuntu`, `debian`,
`fedora`, `arch`, `wsl`, `posix`, `gitbash`, `git-bash`, `powershell`,
`pwsh`. Empty (`Platforms tested:`) and unrecognised
(`Platforms tested: yes`) values do NOT satisfy the gate.

Self-attestation only — the hook does not verify the claim, but the
gate forces the operator to think about Linux-vs-macOS before
push, which is where bugs like missing `shell:true`, `$Args` collision,
BOM mojibake, and `python` vs `python3` keep slipping through CR.
Bypass: `PLATFORMS_TESTED_OK=1 git push ...` or include
`[skip platforms-check]` in any commit message in the push range.

### `check-doc-guard.sh` — doc-guard gate (`.pre-commit-config.yaml`, himmel-dev only)

Not a Claude PreToolUse hook — runs from the pre-commit framework at
`git commit` time (pre-commit stage) and at `git push` time (pre-push stage
via `--pre-push`).

**Trigger:** a command or skill file is ADDED (not merely modified) at a path the `block add` rows of `scripts/hooks/doc-guard-map.tsv` list, without also touching the doc that row names in the same change set.
The path → required-doc mapping lives in `scripts/hooks/doc-guard-map.tsv`
so the set of guarded paths can be extended without editing the hook.

**Added-only rationale:** the gate uses `git diff --diff-filter=A` and checks
only newly-added files. Modifications to existing commands/skills are not
gated — catalog decay on edits is acceptable friction; adding a wholly new
command/skill without a catalog entry is the primary gap this closes.

**`.himmel-dev` opt-in scoping:** the gate is himmel-CONTRIBUTOR-only. At the
top of each run the hook calls the `is_himmel_dev_repo` predicate in
`scripts/guardrails/lib.sh`, which returns true iff a `.himmel-dev` marker
file exists at the repo root. When the marker is absent the hook exits 0
immediately — downstream adopters who only use himmel and never develop it are never
gated. `.himmel-dev` is gitignored (never committed to the repo), so a fresh
clone has no marker and the gate is inert by default. The
`scripts/himmel-update.sh --plugins-check` run emits a non-fatal
`warn_doc_guard_off` nudge when a himmel-source checkout (detected by the
presence of `scripts/hooks/check-doc-guard.sh`) lacks the marker, prompting
the contributor to create it.

**rc contract:**
- `0` — pass (marker absent, no new source files, or all additions paired
  with a catalog touch).
- `1` — violation: one or more new command/skill files have no corresponding
  `docs/commands-catalog.md` update. The hook prints the offending paths and
  blocks the commit/push.
- `2` — cannot-evaluate (fail-closed): git, awk, or another required tool is
  missing; the change set cannot be parsed. Blocks rather than silently passes.

**Bypass:** `DOC_GUARD_OK=1` set in the shell that LAUNCHED the git command
(`DOC_GUARD_OK=1 git commit …`). Per-call prefix works here because this is a
pre-commit script (not a Claude hook), so the env var is visible to the child
process. Test seam: `DOC_GUARD_FORCE_ERR=1` forces an exit-2 to verify
fail-closed behaviour; `DOC_GUARD_NO_FETCH=1` keeps the pre-push path fully
offline (skips any remote introspection).

**Pre-commit vs pre-push modes:**
- **Pre-commit (default):** inspects the staged set (`git diff --cached
  --diff-filter=A`). Paired doc touch must also be staged in the same commit.
- **Pre-push (`--pre-push` flag):** reads the push range `base...HEAD` and
  checks ALL commits in the range. A command added in commit 1 and the catalog
  updated in commit 3 of the same push PASSES — the gate only requires the pair
  to appear somewhere in the pushed range, not necessarily in the same commit.

Smoke test: `scripts/hooks/test-doc-guard.sh`.

### Warn-only doc-freshness detector — `doc-freshness.sh`

Companion to `check-doc-guard.sh` — warn-only, never blocks. Ships
alongside the blocking gate as the "drift nudge" surface for doc staleness.

**4-column map (`scripts/hooks/doc-guard-map.tsv`):**

The map is now a 4-column TSV (`strength / trigger / path-regex /
`required-doc`); previously it held only two columns (`path-regex` /
`required-doc`):

- **`block` rows** — consumed by `check-doc-guard.sh` (unchanged behaviour):
  - `block / add / ^\.claude/commands/ / docs/commands-catalog.md`
  - `block / add / ^marketplace/plugins/[^/]+/(commands|skills)/ / docs/commands-catalog.md`
  - `block / add / ^marketplace/plugins/[^/]+/\.claude-plugin/plugin\.json / llms.txt` — adding a plugin manifest requires a `llms.txt` update.
- **`advise` rows** — consumed exclusively by `scripts/lib/doc-freshness.sh`:
  - `advise / modify / ^scripts/hooks/ / docs/internals/enforcement.md`
  - `advise / modify / ^scripts/(jira|bitbucket)/ / docs/internals/jira-plugin.md`

**`scripts/lib/doc-freshness.sh` — the warn-only detector.** Reads only
`advise` rows; double-filtered for near-zero false positives:
1. **Changelog scoping:** only files touched by a `feat`/`fix` commit in the
   range count as in-scope (chore / docs / refactor commits are excluded).
2. **Doc-presence suppression:** if the required doc itself changed in the
   range it is already updated — the row is silently skipped.

When both filters pass and a matched in-scope file is found, the detector
emits a tab-separated finding line (`source-file TAB required-doc TAB reason`).
It **always exits 0** — a broken warn-only hook must never stall a session.

**Three surfaces, all gated by `HIMMEL_DOC_FRESHNESS`:**
- **`advise` surface** — `/pr-check` prints findings at review time (pre-push).
- **`session` surface** — `scripts/hooks/inject-doc-freshness.sh` (SessionStart
  hook) injects a `<system-reminder>` block over `origin/main...HEAD` at the
  start of each feature-branch session.
- **`morning` surface** — `generate-morning-briefing.sh` includes a freshness
  section in the daily morning report.

**`HIMMEL_DOC_FRESHNESS` grammar** (default OFF; grammar mirrors `HIMMEL_INITIATIVE`):
- `1` / `all` / `true` / `on` / `yes` — all three surfaces active.
- Comma-subset e.g. `advise,session` — only those surfaces; `morning` stays off.
- `0` / `false` / `off` / `no` / unset — all surfaces off.
- No `gate` surface — the hard blocking gate is `check-doc-guard.sh`, controlled
  by `.himmel-dev` + `DOC_GUARD_OK`.

Read from the himmel clone's `.env` by the `session` and `morning` surfaces
(via `scripts/lib/load-dotenv.sh`); the `advise` surface also reads `.env` at
`/pr-check` call time. A value exported in the launching shell or set in
`~/.claude/settings.json "env" {}` overrides `.env`.

**Bash-only.** There is no PowerShell execution path for
these three surfaces: `/pr-check` is a Claude slash command running in Bash,
the SessionStart hook is wired via Bash, and `generate-morning-briefing.sh`
is a Bash script.

Smoke tests: `scripts/lib/test-doc-freshness.sh`,
`scripts/hooks/test-inject-doc-freshness.sh`.

### Warn-only RED-control lint — `red-control-lint.sh`

**LEAN-INVOKE — run on demand, wired into no hook, gate or CI path.** It
reports mutation controls carrying the silent failure mode the contract in
[`scripts/lib/red-control.sh`](../../scripts/lib/red-control.sh) names: a
`RED confirmed` line whose enclosing conditional tests ONLY an inequality
(`!=`) or a bare file-existence check (`-e`/`-f`), with the mutant's exit
status never compared anywhere in that block. Such a control is satisfied by a
mutant that crashed or emitted nothing — the empty string differs from
everything — so it prints "RED confirmed" while proving nothing.

```bash
bash scripts/lib/red-control-lint.sh              # defaults to scripts/
bash scripts/lib/red-control-lint.sh scripts/cr   # or any file / directory
```

One `<file>:<line> <reason>` line per hit on stdout, a summary on stderr.
**It exits 0 always** — with hits, without hits, and on internal error. That is
deliberate: a nonzero exit is all anyone needs to wire a heuristic text-matcher
into pre-commit or CI by accident, and this is a heuristic — it anchors on the
literal `RED confirmed` convention string, so a control that does not print that
phrase is invisible to it. Report-only, never a gate, by construction.

Its hit list is **empty on main by construction** — every file carrying the
convention string is compliant — so any line it prints is new. That is an
invariant maintained at **review time**, deliberately not gated in CI: T9 of the
smoke test scans the real `scripts/` tree and *reports* any hits into the suite
log, but passes regardless, because failing there would make a warn-only tool a
gate through `run-shell-tests.sh` and let one heuristic false positive turn the
whole shell suite red on unrelated work. The deterministic assertion that does
fail on a regression is T8's, over the suite's own fixture tree. Smoke test:
`scripts/lib/test-red-control-lint.sh`.

## Guardrails (`scripts/guardrails/`)

Shared shell library of git-state predicates consumed by THREE layers:
pre-commit hooks, Claude PreToolUse hooks, and himmel-gh slash commands.
Adding a new predicate to `scripts/guardrails/lib.sh` lights up across
all three call sites at once.

### Predicates (`lib.sh`)

- `is_on_main [DIR]` — current branch is `main`.
- `is_main_ref REF` — ref is `refs/heads/main` (for pre-push stdin contract).
- `is_dirty [DIR]` — worktree has any staged/unstaged/untracked changes.
- `is_merged_into_main [DIR]` — branch is merged via direct OR squash
  (cherry-pick equivalence via patch-id).
- `is_behind_origin_main [DIR]` — `origin/main` has commits not in HEAD.

Each returns 0 (true) / 1 (false). Internal errors return 2 — callers
MUST treat 2 as fail-closed. The `if predicate` form silently collapses
rc=1 and rc=2 into one branch and fails OPEN on errors; use the
`guard_call` helper exported from `lib.sh` (or `pred_check` inside
`guard-gh.sh`) for `if`-style consumption, or branch explicitly on `$?`
when finer control is needed.

### himmel-gh dispatcher (`guard-gh.sh`)

Consumed by `/gh-pr-create` and `/gh-pr-merge`. Verb/state matrix:

| Verb              | State                       | Action          | Override                         |
|-------------------|-----------------------------|-----------------|----------------------------------|
| `pr-create`       | HEAD == main                | refuse (rc=2)   | none                             |
| `pr-create`       | dirty worktree              | warn (rc=1)     | `--allow-dirty` flag             |
| `pr-create`       | branch merged into main     | refuse (rc=2)   | `--allow-merged-base` flag       |
| `pr-merge --admin`| any                         | refuse (rc=2)   | session env `GH_ADMIN_MERGE_OK=1`|

`rc=0` proceed, `rc=1` proceed-with-warning, `rc=2` refuse. Per the
bypass convention above, `GH_ADMIN_MERGE_OK=1` must be set in the shell
that LAUNCHED Claude — per-call prefix does not work because Claude
cannot inject env vars into hook processes.

### Fails-open-on-unknown lint (`lint-fail-open.sh`)

**Convention: every guard classifies its input allow / deny / unknown — and
unknown never silently takes the allow path.** The rule was written after
5 confirmed instances of this one rule implemented wrong in one worker. The
lint pins 4 SHAPES (`unreadable-config`, `sentinel-not-denied`,
`pct-unguarded`, `quota-zero`) against 6 pre-fix reconstructions in
`fixtures/fail-open/` — `sentinel-not-denied` (an unresolvable endpoint
taking a sentinel a wildcard matrix cell matched) has 3 code-shape variants
(plain, multiline fallback arm, single-quoted literal), the other three
shapes one apiece (an unreadable denylist reading as empty; a null usage budget
reading passing a `>=` refuse gate; a malformed transcript resolving at zero
cost). `lint-fail-open.sh` lints the SHAPE over the guard surfaces
(`scripts/guardrails/`, `scripts/hooks/`, lanes preflights + bench,
the launcher family): a `-f`-gated
read with no `-r` and no failure handling, a fallback classification
literal with no hard-deny comparison, a `*pct*` threshold compare with no
unknown branch, a money reading coalesced to `0` instead of `?? null`. A
deliberate exception is marked inline — `# fail-open-ok: <reason>` (shell) /
`// fail-open-ok: <reason>` (JS) — the reason is the point, not the marker.
Each detector is proven red against a committed reconstruction of the
pre-fix code it targets (`fixtures/fail-open/`); the suite's final case
re-asserts the whole tree
stays clean, so the NEXT occurrence of this shape — the standing guard, not
a specific numbered instance — cannot merge quietly.

### Smoke tests

- `bash scripts/guardrails/test-lib.sh` — predicate behavior.
- `bash scripts/guardrails/test-guard-gh.sh` — dispatcher matrix.
- `bash scripts/guardrails/test-lint-fail-open.sh` — fails-open lint
  (also discovered by `scripts/ci/run-shell-tests.sh`).

Run after any edit to `lib.sh` or `guard-gh.sh` before pushing.

## `scripts/uninstall.sh` — wet-run REAL_HOME fence

POSIX plugin teardown verifies outcomes: removal tries plugin scopes plus the install-profile scope and re-lists marketplaces; a listed marketplace is repaired only after a scoped uninstall fails and is never transiently cleaned up; marketplaces-only previews subtract only exact plugin/scope/project handoff rows (legacy marketplace-only rows remain usable for scope replay, not subtraction).

Consent regression coverage: non-interactive uninstall without `--yes` refuses with rc=2; run `scripts/himmelctl/test/test-uninstall-confirm.sh`, `scripts/himmelctl/test/test-wizard-uninstall.sh`, `scripts/himmelctl/test/test-wizard-uninstall-converge.sh`, and `scripts/test-e2e-symmetry.sh` (real `--yes` settings roundtrip) when changing that contract.

Ledger-driven removal: after the fence, `uninstall.sh` loads the provenance ledger (`${HIMMEL_PROVENANCE_DIR:-$HOME/.himmel}/provenance.jsonl`) through `scripts/lib/provenance-read.sh` and folds it into one verdict per unit: remove what himmel created, restore what it replaced from the recorded backup, keep what pre-existed, is already gone, was modified since install (prompt on a TTY) or has no backup. The read fails closed: a missing, unparsable or unfoldable ledger (or no `jq`) keeps the six overwrite-prone rows — plugins, marketplaces, `statusLine`, `env.HANDOVER_DIR`, the claude-hud config, adopter script copies — and prints a hand command for each. `--dry-run` writes nothing, the ledger included; outcome rows are appended only when the ledger loaded. `--purge-state` deletes the ledger and its backups last, and only after a clean (not halted) run; `--keep-backups` skips the backup prune. Coverage: `scripts/test-uninstall-provenance.sh`, `scripts/lib/test-provenance-read.sh`, and the no-ledger regression in `scripts/test-uninstall.sh`.

Not a hook — a guard the script carries on itself, listed here for the same
reason: it stops a destructive run the hook pipeline never sees (`uninstall.sh`
is invoked directly, not through the Bash-tool matchers). After a 2026-09-03
incident where a mutation-test run executed the script (no `--dry-run`)
against the operator's real `$HOME` and swept `~/.claude`, `~/.ssh`,
`~/.gitconfig`, `~/.codex` and `~/.local`, a WET run now refuses — before the
banner, the confirmation prompt, or any step — whenever `$HOME` carries a
live-operator marker (`~/.claude/.credentials.json`, `~/.claude.json`, an
`~/.ssh/id_*` key, or `~/.gitconfig`), unless `HIMMEL_UNINSTALL_REAL_HOME=1`
is set (the operator's own shell, the himmelctl wizard's confirmed teardown
spawn, or the VM harness — never a test suite, which must point at its own
fixture `$HOME`). `--dry-run` is never fenced; nothing is removed under it.
The refusal:

```
ERROR: refusing a wet uninstall — found <marker>
  This $HOME (...) looks like a live operator profile, not a test
  fixture. A wet uninstall here is refused by default
  (a test run once swept a real HOME).

  If this really IS the machine to offboard, re-run from your OWN
  shell with: HIMMEL_UNINSTALL_REAL_HOME=1 bash scripts/uninstall.sh ...
  Otherwise, pass --dry-run to preview without touching anything.
```

Lifting the fence is policed at the caller, not at runtime. The
manifest rows whose env column is `-` (`user-claude-md`, `user-agents-md`,
`hud-config`) resolve `{HOME}` from `$HOME` with no per-row override, so a suite
that lifted the fence while redirecting only *some* of `[6/8]` (the
`HIMMEL_USER_SETTINGS`/cache/bridge vars) reached the operator's live files. A
runtime refusal on "fence lifted plus a per-row override" was rejected: the
himmelctl wizard's confirmed teardown does exactly that for an operator with a
non-default install, and at runtime it is indistinguishable from a suite. The
rule instead: every file under `scripts/` that sets `HIMMEL_UNINSTALL_REAL_HOME=1`
must also assign `HOME` from a `mktemp`-derived value in the same file (a literal
`mktemp`, or a variable traced back to one), or be on the short operator-path
allowlist in `scripts/test-uninstall-real-home-callers.sh` (today
`scripts/himmelctl/bin.js` and the remedy text in `scripts/uninstall.sh`, a reason
each). "Sets the var to 1" covers `VAR=1`, quoted or numeric JS keys/values
(`'VAR': 1`, `VAR: '1'`) and PowerShell `$env:VAR = 1`, and only exactly `1` (not
`10` / `1x` / `1.5`). "Traced back to one" follows `HOME` through transitive simple
`NAME=value` assignments (`td=$(mktemp -d)`, `ctl="$td/home"`, `HOME="$ctl"`), and a
value carrying a `${x:-...}`-style expansion outside a `$(...)` is never scratch.
That suite is a text heuristic and says so — it does not follow a `HOME` set through a
helper function or sourced file, nor an env block passed as a variable, and it cannot
tell an assignment from assignment-shaped text in a comment or quoted string (a false
pass, a known matcher follow-up); adding an operator-path caller means adding it to the
allowlist on purpose.

Same operator ruling: wet/destructive test suites now run only inside a VM,
never against a live station — see [`docs/setup/vms.md`](../setup/vms.md).

## Remote auto-actions — Telegram `/arm`

A sanctioned surface for the operator to trigger a bounded privileged action from
Telegram. Auth model **B2**: the **trusted bridge** (`scripts/telegram/`) parses a
structured command and invokes the action DIRECTLY — the spawned `claude` agent is
**never in the trust path**. So a conversational "resume HIMMEL-x" to the agent does
NOT schedule anything; only the bridge-parsed `/arm` sends the handover to the chief thread; it schedules nothing. Auth = **operator-identity**: the
allowlisted operator (sender ∈ global `allowFrom`) sent a non-forwarded, typed `/arm`
in a DM **or an allowlisted group** — never body content an attacker could inject.

**Command:** `/arm <ticket|path> [auto | smart]` (default `smart`).
A ticket (`^[A-Z][A-Z0-9]+-[0-9]+$`) resolves to a resume handover under
`handover_root` (case-insensitive, `specs/` excluded, `type: handover` preferred,
ambiguity refused — never silently picked); a path must exist and resolve **under**
`handover_root`. The bridge shells `auto-action.sh` → `t3-send.sh`, which sends the handover to the registered T3
chief thread at once: the chief whose registered doc is that handover, else the primary chief. Nothing is scheduled, so
a clock time is refused; `smart`/`auto` are accepted and mean the same. A settled thread is not revived, and an unknown
send outcome is reported as one.

**Activation flag — `TELEGRAM_AUTO_ACTIONS` (default OFF, operator-only).** A per-op
enable-list: unset, `0`/`off`/`no`/`false` or a value with no valid op name enables
nothing, and `/arm` is then ordinary chat. The whole-value aliases
`1`/`all`/`on`/`yes`/`true` enable only the ops outside `EXPLICIT_ONLY_OPS`;
`EXPLICIT_ONLY_OPS` (`merge-public`, `launch-bypass-worker`, `cr-grant-delta` and the
break-glass ops) must be NAMED, so an operator running `=1` for `arm-resume` cannot
silently inherit a privileged op. The
dispatch-table keys (`OPS`/`KNOWN_OPS` in `auto-action.ts`) are the closed op
allow-list, re-asserted in `auto-action.sh`. Where the flag is set (the bridge's
`.env` or the poller's env), its grammar and the startup warning for a value that
enables nothing:
[`scripts/telegram/README.md`](../../scripts/telegram/README.md#privileged-auto-commands-arm-mergepub-restart-default-off).

**Guards (fail-closed):**
- **Operator-identity** — an auto-command runs only when the SENDER is the allowlisted
  operator (`isAllowed(access, from)` — the global `allowFrom`). This authorizes `/arm`
  from the operator in a DM **or an allowlisted group** (groups carry distinct per-group
  context). A non-operator member of a shared group has a `from` not in `allowFrom`, so
  their `/arm` falls through to ordinary (powerless) chat. The chat is *also* already
  allowlisted upstream by `makeAllow` at ingest, so this is operator-identity on top of
  chat-allowlisting. The reply routes back to the originating chat (group → its own
  `group_<id>` session).
- **Typed-only** — a media-caption or voice-transcript `/arm` (`caption: true`) is
  not eligible; only a genuinely typed `m.text` command is.
- **Forward-refuse** — a forwarded `/arm` (any Telegram forward marker) is refused
  and audited (`refused-forwarded`); this kills the prompt-injection vector.
- The scheduled launch runs fire-and-forget off the ingest loop (a slow `--time smart` call can't
  stall polling); the operator reply goes via the chat outbox + flush.

**Audit:** one append-only, sanitized line per attempt (executed OR refused) to
`bridgeRoot()/auto-action-audit.log`:
`<iso-ts> chat=<id> user=<id> fwd=<0|1> op=<op> arg=<arg> resolved=<basename> time=<t> rc=<n> result=<armed|already-armed|ambiguous|refused-forwarded|no-match|error>`.
For `merge-public` the SAME log/line shape is reused (`arg`=PR number, `time`=SHA,
`resolved` empty); the labels are in the README's table. The `result=` label is computed by
`poller.ts`'s **op-aware** `auditResult(op, rc)`: because
`merge-public` relays `merge-public-on-green.sh`'s own rc space, rc=0 logs as
`merged` (never arm-resume's `armed`) and 12/15/16 as `no-open-pr`/`head-moved`/
`not-green`, so result-keyed forensic queries stay correct for the irreversible
merge outcome.

**`restart` — the bridge bouncing ITSELF.** Commands: `/restart`
(rung 1, poller only) and `/restart full` (rung 2, whole bridge). Anchored on the
whole message like the other ops. It
carries the SAME unconditional guards (operator-only sender, typed-not-forwarded,
not a caption) but sits in the ORDINARY tier, **not** `EXPLICIT_ONLY_OPS`: it does
no git write, touches no public repo, persists nothing in the scheduler, and its
worst case is a bridge that comes back up. The obvious abuse is a restart loop, and
the sender is already pinned to the global operator; the supervisor's
`POLLER_MAX_FAILS` breaker is the backstop.

Unlike the other ops it has NO script — it is executed in-process by
`poller.ts` (`makeRestart`), because rung 1 must exit the caller. `dispatchAutoAction` refuses it
(`SELF_EXECUTED_OPS`) so it can never be laundered into an `auto-action.sh` call.
Rung 1 exits 0 and lets `supervisor.ts` respawn; rung 2 has no executor (rc **20**).

The ack is APPENDED to `outbox.jsonl` before firing and is drained by the
*respawned* poller on its next tick — this process never flushes it, because
firing is what kills the transport. Acceptance and outcome are separate audit events,
since the process expects not to survive the first: an accepted restart whose fire
FAILS writes `restarting` then `error`. The labels and the first-enable bootstrap
restart are in the README's
[restart table](../../scripts/telegram/README.md#which-restart-do-you-want).

**`merge-public` — the Telegram-authorized PUBLIC-repo merge.**
Command: `/mergepub <pr> <sha12>` (`sha12` = the PR's head SHA, ≥12 hex chars, from
the agent's PR-ready report). The 12-hex floor (48 bits, up from 7=28 bits) blunts
a prefix-grinding attack: the agent may push public fix-commits, so a 7-hex prefix
could be ground to a malicious commit sharing the operator-approved prefix and pass
both the SHA gates and `--match-head-commit`. Anchored on
the whole message, same as `/arm` — a mid-text or malformed `/mergepub` falls
through to chat, never auto. On a match the bridge shells the new sanctioned script
`scripts/merge-public-on-green.sh <pr> <sha>` (stripped child env, no
`TELEGRAM_BOT_TOKEN`) via `auto-action.sh`'s `merge-public` case, which additionally
validates the PR is numeric and the SHA is 12-40 lowercase hex (anchored, rejecting
multi-line values) before shelling out. This is the ONLY way a public squash-merge
gets authorized — no allow-rule for this script or a public `gh pr merge` exists
anywhere (and no `Bash(bash scripts/*)` prefix rule reaches it),
so an agent's run goes to the classifier, and the script self-refuses under that
path anyway (see gate 7 below). The
sanctioned script enforces 7 gates, mirroring `merge-on-green.sh`'s
structure but with the binding INVERTED (public-pinned, not private-only) — see
`scripts/merge-public-on-green.sh`'s header for the full exit-code reference:
1. **Repo pin** — the PR's own URL must resolve to `CR_PUBLIC_REPO` (default
   `yotamleo-org/Himmel`) — never cwd-derived (the script runs from the bridge's
   checkout cwd).
2. **PR OPEN + base = default branch**, re-verified FRESH immediately before
   merging (the retarget race).
3. **Head identity** — the PR's `headRefOid` must prefix-match the
   operator-supplied SHA, checked BOTH up front and at the fresh pre-merge
   re-verify. Mismatch = refuse ("head moved"), never merge.
4. **`check-ci.sh` exit 0** is the only pass (CI green + zero unresolved threads
   + no changes-requested + the body/outside-diff gate). Since this
   script runs from the private-repo cwd, it invokes `check-ci.sh` with the PR's
   full URL as the selector, never a bare number, so gh resolves the right repo.
5. **Audit preflight + durable MERGING record** before the merge; refuse if the
   sink is unwritable (same fail-closed contract as `merge-on-green.sh`).
6. **`gh pr merge <pr> --squash --admin --repo <repo> --match-head-commit
   <fresh-headRefOid>`**, then poll to confirmed `MERGED` before reporting
   success — a zero `gh` rc means "accepted", never "merged" outright.
7. **`CLAUDECODE` self-refusal** — exits immediately (before any gh call) if the
   `CLAUDECODE` env marker is present; the bridge spawns this script's env
   WITHOUT that marker, so this can only fire on an agent-initiated call.
Deliberately a SEPARATE script from `merge-on-green.sh`, not a shared "which
repo class" switch — the repo guard there is a safety boundary, and a flag that
inverts a safety boundary is the failure mode this avoids. That guard also admits
ONE named public origin (`HIMMEL_PUBLIC_ORIGIN_NWO`) under live-verified branch
protection, which does not soften this reasoning: the two bindings still point
opposite ways — this script's pin NARROWS what a human-only,
`CLAUDECODE`-self-refusing sanctioned script may touch, while merge-on-green's WIDENS a
boundary an agent runs under.
**Protection source.** The widened public-origin gate is satisfied by classic branch protection, by an effective ruleset, or by both, per `HIMMEL_PROTECTION_SOURCE` in `merge-on-green.sh`: `classic`, `ruleset`, `either` (default) or `both` (both must pass). Like `HIMMEL_PUBLIC_ORIGIN_NWO` it is a fixed literal in the script, never an env seam (`ruleset`/`either` are widening choices; an ambient variable must not steer a merge gate) — an adopter chooses by editing the line, and an unknown value refuses (exit 12, `unknown-protection-source=<value>`). Classic = `enforce_admins` on AND a non-empty required-status-checks list (unchanged). Ruleset = `rules/branches/<base>` carries at least one required status check AND every contributing ruleset (`rulesets/<id>`) is `enforcement: active` with an EMPTY `bypass_actors` — any bypass actor (admin `RepositoryRole`, `pull_request` or `always` mode) refuses, since it can merge past the required checks; an API error, null/non-array field or zero checks refuses too. `either` reads classic first and never touches the ruleset endpoints when classic passes. Both call sites (guard 2b and the fresh pre-merge re-read) share one function, and each success writes `PROTECTION-OK[-PREMERGE] source=classic|ruleset|classic+ruleset detail=…` to the audit log. With the live yotamleo-org/Himmel ruleset (`protect-main`, admin bypass `pull_request`) the ruleset path refuses and classic protection carries the merge; relaxing that bypass is an operator call.
`merge-on-green.sh` exits 18 (GitHub-blocked) when GitHub itself blocks the merge; the conditions, the one-DM no-retry rule and the human-admin fallback are in [`docs/configuration.md` §3.3](../configuration.md#33-merge--publish-gates). Exit 17 is the policy refusal, described below.
The Jira auto-transition is opt-in per merge: without `--jira-transition` `merge-on-green.sh` merges, then only records `jira-transition=skip=partial key=<KEY> status-unchanged` on the `MERGED` audit line and posts the PR body's `Remaining:` line as a Jira comment — the ticket status is never changed — so the caller decides (a worker reads its brief's `completes-ticket: yes|no` line, `docs/handover/worker-preface.md` § Shipping); with the flag it comments and transitions the ticket named by the PR title's `[PROJ-N]` tag (never an Epic — a Story is transitioned like a Task; any unreadable step degrades to a `skip=…` result, never a failed merge). It stays opt-in rather than heuristic because no "no other open PR" check can detect sibling work still owed. A PR carrying two ticket tags transitions only the first.
It also exits 17 (`policy-refused phase=chief-go`) when `HIMMEL_CONSOLE_LEG` is set — exported by `chief-kit/headed-arm-worker.sh` into every chief-spawned worker — and `go_gate` (`scripts/lib/go-gate.sh`, shared with `block-unresolved-cr-merge.sh`'s chief-GO gate and with `go.sh`; see there) finds `<handover_root>/.locks/go/<pr>.<certified head sha>` missing or not carrying `head=<that sha>` (a broken/truncated `go-gate.sh` refuses too: `phase=chief-go-lib-missing` / `chief-go-symbol-missing`); the gate runs before the marker clear and before `--dry-run`, so a refused worker mutates nothing and a dry run reports the refusal, and the merge itself pins `--match-head-commit` to that same certified sha; a chief-spawned worker's merge must also pass `--go <that GO file>` (same directory and basename as the file `go_gate` verified, so another PR's or head's file or a missing path exits 17 with `phase=chief-go-flag`) and prints a `GO evidence:` line, so the merge command shows the review it relies on; only the chief writes it, via `chief-kit/go.sh` (which refuses under the marker), and `scripts/chokepoints.json` registers the marker so a per-call `HIMMEL_CONSOLE_LEG=` prefix is denied. For himmel every other caller needs that GO too: a merge that names no GO file exits 17 (`phase=himmel-go`) and prints the two commands. On the direct `gh pr merge` path, `go_gate` also refuses while a judge NO-GO stands at the pull request's head, at a later head, or at an earlier head that no later judge GO covers, by the same `go_nogo_pair` rule the chokepoint applies, and refuses when the verdicts or the harness checkout's `origin` cannot be read, or when `origin` names another repository than the pull request's while that checkout holds the head commit. When no `verdicts/` folder exists under the handover root there is nothing to read, so it allows. A `--judge` worker is the same `HIMMEL_CONSOLE_LEG=1` process, so it is blocked from writing its own `GO` by this exact same gate — Guard E needs no judge marker for that; the judge is a worker (design §3.2). A separate `HIMMEL_CONSOLE_JUDGE=1` marker serves a different job, the write fence below.

**Plugin-bump recheck.** A PR that changes files under `marketplace/plugins/<p>/` raises `<p>`'s `.claude-plugin/plugin.json` version above the base's, so `himmel-update` refreshes the version-keyed install caches at once; one equal case passes, stated below; a plugin new to the base or removed whole has no version to compare. A version edit with no other change in that plugin is refused (a manifest edit beyond `version` counts as a change). A release cut, the PR that changes the root `VERSION` file, has its own rule: no plugin it touches may end at or below the version the base already ships, a bump-only plugin included. In range mode a version equal to the base tip's passes for a non-release PR only when the plugin has a manifest at the merge-base, the PR raised it from there, every first-parent commit since the merge-base that touches that manifest carries the same old or the same new version, and none touches `VERSION`, so two PRs that raced from one base both merge without a re-push; a release cut stays strictly above the tip the gate fetched, and no PR is accepted at an equal version after a commit since its merge-base touched `VERSION`. Until a higher version of that plugin ships, the base can hold several contents under one version: `himmel-update` reinstalls such a cache (`scripts/lib/plugin-cache-drift.sh`), a marketplace install keeps the first content of that version. The merge-on-green audit line names an accepted equal version as `equal=<plugin>@<version>`. The checker is `scripts/check-plugin-drift.sh --bump-required`: the pre-commit hook `plugin-version-bump-required` runs it on the staged diff, judged against the branch base so a later commit needs no second bump, except a commit that changes `VERSION`, which is judged against `HEAD`; the CI job `plugin-version-bump` runs the base tip's copy over the PR range. `chief-kit/ready-check.sh` item 9 applies the same rule inline. `merge-on-green.sh` exits 23 when a PR touching `marketplace/plugins/` fails the rule against the live base, so a sibling's bump merged after CI ran still counts. It runs the checker from a freshly fetched base-tip copy (with `scripts/lib/vm-mode.sh`); a checker blob that cannot be read OR is empty refuses (an empty script exits 0), and a checker that exits 0 without one of its fixed success lines (`every changed plugin carries a version bump above the base` / `no plugin version changed outside a release cut`, kept so an older base-tip checker still reads as a verdict / `release cut: every changed plugin version is above the base` / `no plugin files changed`, whole line) refuses too, so a newline-only or unrelated-output stub is no verdict. `scripts/check-plugin-drift.sh` is in `ci-trust-paths.txt` because the gate executes it (`vm-mode.sh` is covered by `^scripts/lib/`). Residual window: a sibling PR merging between the recheck and `gh pr merge` is not seen; closing it needs a server-side merge queue or required up-to-date branch, like the base-retarget window.

**Solo mode.** An adopted project with one person and no chief selects it with `git config himmel.mergeMode solo` in the anchor's local config; `adopt.sh` ships `merge-on-green.sh` and the files it needs (`check-pr-title.sh`, `ticket-id-internal.sh`, `ticket-id-internal-authors.txt`, `chokepoints.json`). Solo mode relaxes no gate an adopted project can run: green checks with every review thread resolved (check-ci), the trust-path, main-red and privacy gates, and `ARMAUTOMERGE` all still apply, and a PR touching a trust path still needs a trust-reviewed GO. Only a himmel chief signs that GO for an adopted project (`go.sh --repo <owner/name> --trust-reviewed <qid>`), and only for a repo listed with `merge_allowed` true in `scripts/guardrails/himmel-adopted.json` on the harness repo's default branch (shipped empty), on a judge record written with `write-verdict.sh --repo <owner/name>`. Without that GO `merge-on-green.sh` refuses such a PR for every caller; the operator merges it in the forge web UI or with a raw `gh pr merge`, both of which bypass the script and so nothing enforces the list there. The optional forge branch rules are the way to enforce it on those paths. The one skip is in the static re-check: an adopted project carries none of the harness's registries, so a check whose script is absent from the merge result is skipped and audited per check (`STATIC-RECHECK skipped check=<name> reason=solo-absent`), while a script that is present still runs and still fails closed (exit 24); outside solo mode a missing script is still exit 24. No GO file is asked for because outside himmel only a worker or a caller that passes a GO file is ever bound to one. What it adds is a refusal (exit 17, `phase=solo-chief-worker` / `solo-himmel-clone`) wherever a GO is the rule, a chief-spawned worker or an anchor carrying `chief-kit/go.sh`, and any value other than `solo` fails closed (`phase=solo-invalid-mode`). A solo merge's MERGING and MERGED audit lines end in `mode=solo`; without the config nothing changes.

**Judge write guard** (`scripts/hooks/guard-judge-writes.sh`, plugin copy `marketplace/plugins/himmel-ops/hooks/guard-judge-writes.sh`). With `HIMMEL_CONSOLE_JUDGE=1` (exported by `headed-arm-worker.sh --judge`) it denies a judge every push, PR write, merge, GO, inbox send, Jira write and non-qmd MCP call, and any Write/Edit outside: `~/.cache/himmel/verdicts/`, `claude-<uid>/` under the disk temp root or the legacy scratch root, `<handover root>/**/verdicts/<qid>/` and the judge's own doc. The doc and qid come from `HIMMEL_CONSOLE_JUDGE_DOC` / `HIMMEL_CONSOLE_JUDGE_QID`, both set by the launcher (the qid is the `<qid>` of the judge's `resume_cwd` `~/.cache/himmel/verdicts/<qid>/scratch`); a missing or malformed value allows nothing under the handover root, so a judge cannot forge a sibling judge's verdict or doc. A symlink that does not resolve is denied. Bash file writes are not screened (residual). With the marker unset it is a silent no-op, except for an in-process judge subagent (`agent_type` `judge` or `judge-ro`, bare or plugin-namespaced): its Bash calls get every Bash check above plus the package-fetch check, and its non-Bash tools are allowed.
It exits 21 (`REFUSED reason=trust-path`) for EVERY caller, worker or not, when the PR's diff touches a CI trust path and the GO does not carry a valid trust-reviewed mac. The pattern list (`scripts/ci/ci-trust-paths.txt`, one ERE per line) is read from the repo's default branch via the contents API, never the PR head or a worktree file, so a PR editing the list cannot shrink its own gate; the PR's files come from REST `pulls/<n>/files` (paginated, renames match on both names), the listed count must equal `changed_files`, and the head sha is re-read around the listing so a push mid-check refuses. A missing list, an empty one, an invalid ERE or any unreadable step refuses; the one exception is a 404 when the anchor checkout's `origin` URL positively names a different github.com repo, which is audited `TRUST not-adopted` and merges as before (an unreadable origin or an SSH host alias cannot prove that, so it refuses). In an adopted repo (its default branch's `.claude/settings.json` sets `env.HIMMEL_REPO`) a missing list refuses instead of `not-adopted`, and the list may add to the anchor's core list `scripts/ci/ci-trust-paths-core.txt` but never shrink it: a changed file matching a core line the list lacks refuses `list core-missing <pattern>`. A trust-path PR additionally refuses while the anchor checkout is behind `origin` (`git ls-remote origin HEAD` not an ancestor of the anchor's HEAD), so the gate code that runs is current. The GO passes only when `go_trust_gate` (`scripts/lib/go-gate.sh`) verifies the ordinary GO and a `trust-reviewed=<id>` line inside its mac — `go.sh --trust-reviewed <id>` signs `himmel-go-trust-v1|nwo|pr|sha|id`, a separate domain from the ordinary `himmel-go-v2` mac, so an ordinary GO cannot be relabelled and the id cannot be edited after signing; success is audited `TRUST reviewed … trust=<id>`. Residual risk: the key (`~/.config/himmel/go-hmac.key`) is readable by the same uid every worker runs as, so the mac proves the file came through `go.sh`, not that a human or judge ran it; and a raw `gh pr merge` bypasses merge-on-green entirely — binding the trust review to required CI on the base is the CI optimizer's spec hole H1.
That is why merge-on-green deliberately does NOT
reuse this script's `CR_PUBLIC_REPO`: an env-overridable constant costs nothing
on a narrowing pin and would be a widening seam on the other. Supports
`--dry-run` (every gate runs, no merge fires) for manual/terminal shakedown; the
Telegram command grammar has no dry-run variant. Only the activation flag and
`allowFrom` are operator-personal, and those stay out of the repo (`.env` /
`access.json`).

**Still HARD-blocked (out of scope):** editing `access.json`/`settings.json`,
`--force`/`--dedup-any` arms, merging PRs *except via the head-SHA-bound
`merge-public` op*, and any op outside the closed allow-list (`OPS`/`KNOWN_OPS` in
`auto-action.ts`).

Tests: `scripts/telegram/{router,auto-action,poller}.test.ts` (bun) +
`scripts/telegram/test-auto-action.sh` + `scripts/test-merge-public-on-green.sh`
(privileged-script smoke).

## Claude invocation billing

Subscription-authenticated `claude -p` / `--print` / `--bg` draws from the
**same** 5-hour/weekly subscription usage budget as interactive sessions (Claude models
in Antigravity: [Antigravity pools](#antigravity-pools-and-the-claude-bank-fallback)):

- Anthropic's Help Center says the Agent SDK, `claude -p` and third-party apps
  still draw from subscription limits.
- Max and Team plans also get monthly API credits. They are spent only through
  an API key from a linked Claude Console org, the credit page lists Claude Code
  as not covered, and the credits do not change Claude or Claude Code usage
  limits. The Help Center adds that the credits do cover `claude -p` and the
  Agent SDK when you run them with an API key from the linked org; `claude -p`
  signed in with the plan, and runs started by the GitHub Action, an IDE
  extension or the desktop app, still draw the plan's usage limits.
- Invocation shape is not the cost question; pre-run usage budget state is.

Sources:
https://support.claude.com/en/articles/15036540-use-the-claude-agent-sdk-with-your-claude-plan,
https://platform.claude.com/docs/en/about-claude/api-credits-for-subscribers,
https://support.claude.com/en/articles/17154008,
https://code.claude.com/docs/en/headless.md.

**Rule for scripts in this repo:** scheduled or unattended sites route
through `scripts/lib/usage-preflight.sh` before spending; it refuses when either
window is at or over `CADENCE_USAGE_MAX_PCT` (default 100). Headless calls parse
the result with `--output-format json` rather than sniffing prose and declare
an explicit `--permission-mode` (never `bypassPermissions`). These are
review-enforced conventions, not structural guarantees.

Which headless shape (`claude -p`, `claude --bg` or headed) fits which job:
[`headless-modes.md`](headless-modes.md).

No pre-commit gate checks these conventions; `usage-preflight.sh` is the
drain control.

**Re-measure recipe:** snapshot the `five_hour` and `seven_day` `utilization`
values, run one known subscription-authenticated `claude -p` job, then snapshot
both values again and compare the deltas.

**API-key `claude -p` and the monthly API credit:**
as the billing note above says, the credit covers `claude -p` run with an API
key from the linked Claude Console org (https://support.claude.com/en/articles/17154008);
the platform page's "Doesn't cover: Claude Code" row means interactive Claude
Code. So the API credit lane (`claude -p` + `ANTHROPIC_API_KEY`)
uses the covered surface; no switch
to the SDK or the raw Messages API is needed.

**Worker API-lane switch:** `scripts/api-lane/claude-api.sh` refuses with
exit 2 (`claude-api: refused: api lane is OFF`) unless `HIMMEL_API_LANE=on` is
in the caller's environment, and a per-call env prefix is refused by the guards,
so a worker reaches the lane only through one opt-in seam that
`headed-arm-worker.sh` reads from the LAUNCHING shell: `WORKER_SESSION_API_LANE=on` puts `HIMMEL_API_LANE=on` and
`HIMMEL_API_ACCOUNT` set to the account `auto` into the worker's environment
(`--dry-run` prints both). Default OFF: unset or any other value launches a worker
with neither. The wrapper strips an ambient `HIMMEL_API_LANE`/`HIMMEL_API_ACCOUNT`
(both are in `chief_context_worker_env_unset_names`), so the seam is the only way
in. The limit refuses that account for the critic, bulk calls and an unmapped judge
(see `docs/internals/api-lane.md`), so the switch does not bill a critic: a critic
refused this way is a policy refusal, which the critic reports as
`claude critic BROKE` (exit 1), never a clean skip, and a chief should not
export the switch as a standing default. Whether a worker can name its own API
account is settled by a later change. The switch does not bypass spend
control: `claude-api.sh` still applies the API credit guard
(`~/.himmel/state/api-credit`) and account routing per call, and
`usage-preflight.sh` still gates the launch itself.

Subagent transcripts are NOT flat files under the project directory. A
session's own transcript is `~/.claude/projects/<slugified-cwd>/<sessionId>.jsonl`,
but every subagent it dispatches writes to
`~/.claude/projects/<slugified-cwd>/<parentSessionUUID>/subagents/agent-<agentId>.jsonl`.
Any usage attribution that globs only `*/*.jsonl` therefore sees zero sidechain
turns and is structurally blind to subagent spend — which a fleet token-cost
measurement found to be about half of a 24-hour window's tokens. Recurse (`**/*.jsonl`), and deduplicate on
`requestId`: one streaming request emits ~1.83 JSONL lines carrying identical
usage counters, so counting lines instead of requests inflates the total by
~83%.

`scripts/lib/usage-preflight.sh` states when its fleet-size cap refuses (a caller declaring `CADENCE_USAGE_LAUNCH=1`) and when it only reports — detail:
[lane-calibration.md § Launch vs. read](lane-calibration.md#fleet-size-cap--a-provisional-4-grounded-in-the-incident).

## Antigravity pools and the Claude bank fallback

The Antigravity subscription holds two quota pools with separate 5-hour and
weekly buckets; `scripts/lanes/lanes.json` names each model's pool in
`quota.bank`. A Claude or GPT model run through `antigravity-t3` draws the
Antigravity pool below, not the Anthropic 5-hour or weekly budget and not the
Codex weekly budget:

| Bank | `agy usage` group | Models |
|---|---|---|
| `antigravity-gemini` | `Gemini Models` | every Gemini model, the Orchestrators included |
| `antigravity-third-party` | `Claude and GPT models` | `claude-opus-5-5`, `claude-sonnet-5-5` |

`scripts/lib/gemini-quota-probe.sh` reads a pool with `agy usage --json` (no turn,
no quota spent; `GEMINI_QUOTA_GROUP` picks the pool, `GEMINI_QUOTA_TIMEOUT`
defaults to 5 seconds, `GEMINI_QUOTA_HOME` runs agy under another home). It
accepts the groups under `.command.data.groups`, `.data.groups` or `.groups`, and
a missing `status` counts as success. It fails closed: a bucket without a numeric
`remaining_fraction` (agy 1.5.28 omits it) or an unreadable payload exits 2 with
`reason=unreadable-usage-json`, and stderr with `Please sign in to view account
usage` exits 2 with `reason=agy-not-signed-in`. A caller treats 2 as refuse. The
probe never opens a token file; `bash scripts/t3/antigravity-profiles.sh --apply`
links the default agy CLI login to the bare T3 provider's when the CLI has none.

`scripts/lanes/resolve.mjs` gives each model the verdict of its own pool and the
lane `antigravity-t3` the verdict `open` while either pool has headroom, so a spent
Gemini pool fails over to the third-party pool and the reverse. `route.mjs` checks an
excluded family against the model's vendor (`scripts/lib/model-family.cjs`), not the
lane's provider: a Claude model on `antigravity-t3` is Anthropic for `--exclude-family`.

When the Claude subscription bank refuses, `usage-preflight.sh` still prints the one
verdict `SKIPPED-BANK` on stdout and adds a stderr line `THIRD-PARTY-ADMIT` naming the
lane (read from `lanes.json`, today `antigravity-t3`, pool `antigravity-third-party`)
only while that pool reads open. When both banks are exhausted or either is
unreadable it names no lane. A model `lanes.json` does not list stays
`SKIPPED-BANK` (fail closed).

## Operator conventions — worked examples

> The two operator conventions (layer-selection +
> structural>instructional) keep their *directives* in
> `CLAUDE.md`. The illustrative examples live here.

### Layer-selection examples

The full rationale: **default to lean-invoke** because it keeps the cost
on the operator's side (one slash command when needed), which is the right
side — the operator knows when a rule applies; Claude does not. Adding
always-on rules without a trigger creates `default-rule` drift: CLAUDE.md
grows, operator + Claude both stop reading it carefully, rules silently
lose authority.

Examples per layer:
- **Safety-critical → `default-hook`** (the cost of forgetting to invoke
  manually is bigger than the cost of always running): `block-edit-on-main`,
  `block-read-secrets`, `gitleaks`.
- **Frame-shaping → `default-rule`** (changes how Claude reads the *entire*
  task): "PRs require approval", conventional commits, "prefer plugin over MCP".
- **High frequency × low marginal cost → `default-rule + installed skill`**:
  `/handover`, `/clean`, `/worktree`.
- **Eval-shaped → `defer`**: timeboxed ticket, close Won't Do on expiry. See
  the `feedback_jira_running_numbers` auto-memory for the anti-zombie protocol.

### Structural-escalation examples

Each was instructional first, escalated to structural after drift:

- **MCP-jira drift** — CLAUDE.md "prefer plugin" → auto-memory
  `feedback_jira_plugin_over_mcp` → auto-memory `feedback_jira_plugin_strict`
  (after second drift) → PreToolUse hook `block-backend-tier.sh` (originally
  `block-mcp-when-plugin-exists.sh`, generalised to registry-driven routing) +
  pre-commit `mcp-plugin-refs` gate (structural-pair — defense
  in depth).
- **Edit-on-main** — operator preference → PreToolUse hook
  `block-edit-on-main.sh` (convention was clear, slip was cheap; the hook
  removes the slip surface entirely).
- **Secrets reads** — operator preference → PreToolUse hook
  `block-read-secrets.sh` (same pattern; the cost of one slip is bigger than
  the cost of the gate).

The rule: track the **drift count** per instructional rule. First drift is
signal; **second** drift is a structural escalation due — don't wait for the
third, by then the rule has lost authority and Claude is rationalising
bypasses. `default-rule` is fine as the FIRST layer; its next layer after
drift is structural, not "stronger CLAUDE.md prose." Prose does not enforce.

### himmel-bus store guard: no hook list starts it

`guard-bus-store.sh` stays in the repository, and no hook list starts it any
more. A session's own shell can reach the message store; the hash chain shows a
direct write to a message log afterwards, within the limits the revision channel
names, and a bus message is never an authority by itself
([revision channel §4](retask-channel.md#4-what-this-does-not-do-residual-risk-priced)).
Preventing a direct write needs a second system user (phase 2). When it is
started, the program refuses:

| Denied | Matched as |
|---|---|
| any Bash command that names the bus root (read or write) | `himmel/bus` followed by `/`, end of word or any char outside `[A-Za-z0-9_.-]` (so `himmel/bus.json` is not the root), and not preceded by `[A-Za-z0-9_-]`, in any spelling of the state home |
| any Bash command whose `.cwd` is under the bus root, or is the himmel state dir (`$XDG_STATE_HOME/himmel` normalised after appending `/himmel`) while the command has a bounded `bus` token with or without a slash (`grep -r . bus`, `tar cf - bus`) | the payload `cwd` (text and `readlink -m`); `bus status` run from the state dir is over-denied on purpose |
| a command that names the state dir (`state/himmel`, `$XDG_STATE_HOME/himmel`, `${XDG_STATE_HOME}/himmel`) and a bounded `bus` token anywhere | closes the in-command `cd ~/.local/state/himmel && cat bus/log/x` form |
| a `bus` call split over lines with backslash-newline (`b\<nl>us`, `reg\<nl>ister`) | continuations are joined (the pair removed, as bash does) before the segment split |
| a verb that can spell `register`/`bind`/`rebind` without writing it (`$'reg\x69ster'`, `$'\162egister'`, `reg$x`, `r?gister`, `reg[i]ster`, `re${x}ister`, `reg$(printf i)ster`) after a `bus`-able word in the segment | same normaliser as the `bus` side: ANSI-C escapes and expansions become `*`, the whole word is glob-matched against the three verbs, and a bare `$x` (no literal character) is not a verb, so `bus send c $BODY` stays allowed; a bare variable-held verb is a residual |
| a word that can spell `bus` without writing it: `b''us`, `b?s`, `b[u]s`, `b*s`, `b{u,x}s`, `b${x}us`, `$'\x62'us`, `b$(true)us`, ``b`true`us``, `b""us`; a glob or expansion right under `himmel/` | per path component, quotes and parens dropped, each expansion or command substitution replaced by `*`, then glob-matched against `bus`; the early exit lets any payload with a quote (a JSON-escaped `\"` included), backtick, `$`, glob character, backslash or brace through to these rules |
| a substitution body (`$(bus register x)`, `echo "$(bus rebind z)"`, `cat <(bus bind y)`, backticks) | an opener left open by the word split (`$(`, `<(`, `>(`, backtick, `${`) ends its word and the text after it starts a segment of its own; an opener alone is never a `bus` or verb candidate, so `diff <(sort a) <(sort b)`, `gh pr create --title "$(git log -1) ..." --body "$(cat f)"` and `echo $((a + b)) $((c + d))` stay allowed; an opener glued to a word (`b$(printf u)s`) keeps the segment; a body is nested: the outer state is saved when it opens and OR-ed back at its `)` or closing backtick (a close never lowers it), so `bus $(true) register x`, `bus <(:) rebind x`, `( bus --summary ')' register x )` and ``echo `bus --summary \) bind x 1` `` still pair `bus` with the verb; a body inherits the outer state, a close never found keeps the rest of the segment outer (fail closed), and parens are counted without modelling quotes (store access by permission or ownership is the structural answer) |
| a path spelled with `//` or `/./` (`himmel//bus`, `himmel/./bus`) | repeated slashes and `/./` are collapsed before matching |
| `bus register`, `bus bind`, `bus rebind` | a bounded `bus` word, then a bounded verb later in the same segment (split on `;` `&` `|` newline), so `bin/bus register`, `bus --role judge register x`, `bus 'register' x` and `"bus" register x` count; `bus send c /tmp/register.txt` does not |
| assigning `HIMMEL_BUS_*` (`X=1 cmd`, `export`, `env`) | `HIMMEL_BUS_<name>=` (`+=` too) in the raw text and in the quote- and backslash-stripped text (`HIMMEL_BUS_"NAME"=x`, `HIMMEL_BUS_NA\ME=x`); a non-plain word holding `=` is run through the same normaliser, and its name part (before the first `=`) is denied when it glob-matches a `HIMMEL_BUS_*` variable the repo uses or the pattern `HIMMEL_BUS_*` (`HIMMEL_BUS_${x}=1`, `HIM${y}EL_BUS_NAME=x`, `$'HIMMEL_BUS_NAME=x'`); a name with no literal character (`env "$K=$V" cmd`) is a residual; reading one is not an assignment |
| Write/Edit/MultiEdit/NotebookEdit on a path under the bus root | the path text, or its `readlink -m` resolution |

`bus status|peers|wait|send|adopt` and everything else stay allowed, silently.
**Fails closed only for its subject:** a payload it cannot parse (missing `jq`,
bad JSON, a non-string command) is scanned as raw text and denied when it names
the bus root; otherwise it is allowed, so a hook bug never locks a session out.
Bypass when it is started: `BUS_STORE_GUARD_OK=1` in the launching shell.
It reads text, not a parsed shell command, so it can miss a write and it can
refuse a command that only quotes the store's path. Suite:
`scripts/hooks/test-guard-bus-store.sh`.

### Hook-integrity pin: monotonic re-pin + anchor-tamper fence

**What changed.** `record-hook-integrity.sh` used to pin every
`scripts/hooks/*.sh` / `scripts/guardrails/*.sh` script to its git-committed
blob hash at HEAD, once, at `SessionStart` — session-start-absolute. That
meant a wired hook change landing on main between a worker's start
and a later call **hard-blocked every already-running session**, even a
fully legitimate merge: the on-disk bytes no longer matched the pin, forever,
for the life of that session.

The pin is no longer session-start-absolute. On a mismatch, the launcher
(`run-hook-with-bash.js`'s `verifyProjectHookIntegrity()`) now **re-pins**
instead of denying forever, iff all three hold:
1. the on-disk bytes equal the blob at the **tip of the record's stored
   `anchor_ref`** (`refs/remotes/origin/<default branch>`, resolved once via
   `scripts/guardrails/lib.sh`'s `default_branch()` and recorded by
   `record-hook-integrity.sh` alongside the pins, schema v2);
2. the record's previously-stored `anchor` commit is an **ancestor** of that
   tip (`git merge-base --is-ancestor` — monotonic: a rewind of
   `origin/<default>` denies, it never re-pins backward);
3. the **previously-pinned blob** for that path is reachable in that ref's
   history (`git log --full-history --find-object=…`) — the new content did
   not just appear at the tip unrelated to what this session already trusted.

On accept, the launcher advances both the pin (to the new on-disk blob) and
the stored `anchor` (to the new tip) in one lock-serialized transaction
(`scripts/hooks/hook-integrity-lock.sh`), so two racing sessions cannot each
half-write the record — a dead lock owner's directory is reclaimed by
**renaming** it to `<lock>.dead.<pid>.<random>` before removal, never by an
in-place `rm -rf`, so exactly one contender wins the steal; a stray
`*.lock.dead.*` directory next to the lock is that graveyard path, safe to
ignore or clean up. An **unmerged, feature-ahead** hook change — the
on-disk bytes differ from HEAD, but that blob is not the one that would be
found by walking `anchor_ref`'s history — still denies. That is the intended
degrade: only a change that genuinely reached the trusted branch re-pins;
worktree drift or a not-yet-merged hook edit does not.

**A helper that a hook starts is checked like a file it sources.** The launcher
follows a `.sh`, `.js`, `.mjs`, `.cjs` or `.py` file, or `test-run-guard`, that
a hook or one of its libs names by a literal path behind its own folder, also
through a folder variable, when the session record pins that file. Not every
spelling of such a path is followed. A `.sh` file
in a pinned folder is followed without a pin too, and then has to be on the
anchor line. Suite: `scripts/hooks/run-hook-with-bash.test.mjs`, rows
`started helper`.

**Re-running the recorder adds a pin only for a file that is on main.** The
recovery path that re-runs `record-hook-integrity.sh` for a session that
already has a v2 record keeps every existing pin as it is. A path that has no
pin yet is added only when its HEAD blob is the blob at the record's anchor,
`origin/<default branch>`. So a new file committed only on the branch, such as
a new `scripts/harnesses/<id>.json` descriptor, gets no pin from a re-run, and
the launcher's own check still refuses it. A new descriptor must land on main
before a session trusts it. Suite: `scripts/hooks/test-record-hook-integrity.sh`
rows H8 and H9.

**Anchor-line re-pin.** Check 1 above is no longer the only
way in. When the on-disk bytes are neither the tip's blob nor the update
channel's release blob, the launcher walks the anchor line once:
`git log --first-parent --diff-merges=first-parent --no-renames --raw -n 256
<tip> -- <path>`, newest first, reading each listed commit's post-image blob
for the path. It accepts when the on-disk blob appears before the pinned blob
and the pinned blob appears further down. Then checks 2 and 3 run unchanged,
and the pin and anchor advance as above. The floor is per file (the newest
row holding that file's pinned blob), not the record's shared `anchor`, so a
second hook re-pinning at the tip does not empty the window for a hook still
at an older main-line version. Every other outcome denies, with a reason that
names what is true:
- `disk bytes are older than the pinned blob on the anchor line`: the pinned
  blob appears first and the on-disk blob below it (a downgrade, or bytes
  below a later return of the pinned bytes);
- `disk bytes are not on the first-parent anchor line within 256 commits`:
  uncommitted, tampered, side-branch-only or unmerged bytes, or bytes more than
  256 path-changing commits below the tip;
- `pinned blob is not on the first-parent anchor line within 256 commits`:
  an ahead pin (an unmerged hook change) whose disk was restored.

The walk compares blob identity, not version order. A superseded main-line
version above the pin's newest occurrence is accepted and runs for the rest of
the session (the next merge of `origin/<default>` re-pins to the fix). The
channel rule (`HIMMEL_UPDATE_CHANNEL` or the install profile's `channel`,
highest release only) runs first and still decides alone for bytes at or
below the pin's newest occurrence or off the first-parent line; above the pin
the walk accepts a non-highest release's bytes too. A pin equal to the disk
spawns no git, as before. Suite: `scripts/hooks/test-hook-rewrite-integrity.sh`
rows R13149-1 to R13149-9, R13149-27 to R13149-29, R13149-31 and R13149-32, and the rebuilt channel
rows 65 to 70.

**The literal git repair route.** A drifted pin used to deny every Bash call,
including the `git merge` that would restore the bytes. Now, when a hook's
verdict is drift (`isPinDrift`: a pin mismatch, any `sourced-lib:` verdict,
guard data) and the hook is not in `NEVER_BYPASS_HOOKS`, the launcher skips
that one hook for one call when all of these hold:
1. the call is a Claude-lane `PreToolUse` `Bash` call (no `himmel_lane` key);
2. the command, with outer spaces, tabs and newlines removed, equals one
   string of `repairLiterals(record)`: `git fetch origin`,
   `git merge origin/<D>`, `git merge --no-edit origin/<D>` (`<D>` from the
   record's `anchor_ref`), `git merge --abort`, and `git checkout <S>` when the
   record's `start_branch` is a plain branch name that still resolves. The
   match is string equality; any chaining, redirection, substitution, env
   prefix, `git -c`/`-C`, extra argument or doubled space falls outside it;
3. the record is v2, `CLAUDE_PROJECT_DIR` is a linked worktree of the record's
   git dir (never the primary checkout), the payload's `cwd` is inside that
   worktree, no directory from the `cwd` up to (not including) the worktree
   root holds a `.git` or `HEAD` entry, and none of `REPAIR_REFUSE_ENV`
   (`GIT_REDIRECT_VARS` plus `GIT_CONFIG_GLOBAL`, `GIT_CONFIG_SYSTEM`,
   `GIT_EXEC_PATH`) is set in the launcher's environment;
4. one line `{…, "via": "repair-literal", "command": <literal>}` is appended
   to `<git_dir>/hook-integrity-bypass.jsonl` first; a failed write denies.

The route covers the project chain (the member is logged as `skip` with reason
`INTEGRITY-REPAIR`), the project lone hooks, the plugin-delivered lone hooks in
`hooks.json`, and runner-library drift on both paths. Intact hooks still run
and can deny; `publish-window`, `missing-record`, `escapes-project` and
`unwalkable` verdicts are never skipped. The route writes no pin and no
anchor: after git restores committed bytes, the next call re-pins by the tip
rule or the walk. The drift deny names the session's literals when the place
qualifies. The recorder writes `start_branch` only when it creates a v2
record; a resume never changes it.

Residuals and limits: the Bash tool's own shell (`CLAUDE_ENV_FILE`, the shell
snapshot) is not visible to the launcher, so a git variable set only there
steers the literal; a skipped hook's verdict on the literal is not consulted.
`origin/<D>` is git's short name, so a local branch or tag of that name shadows
the remote-tracking ref in the merge, as it does when every hook is intact;
merged hook bytes that differ from their pin are still checked against the full
anchor ref on the next call.
The plugin-delivered entries run the plugin cache's launcher, so they carry the
route only after `himmel-update` installs the bumped `himmel-ops` version and
the session reloads. A worktree on a branch cut before this change runs its
own older launcher for the project chain and lone hooks, with no route.
Suite: `scripts/hooks/test-hook-rewrite-integrity.sh` rows R13149-10 to
R13149-26 and R13149-30; recorder rows H13149-1 to H13149-4 in
`scripts/hooks/test-record-hook-integrity.sh`.

**New worker-lane fence — the anchor-tamper class in
`block-worker-write-fence.sh`.** Re-pinning off `origin/<default>` makes
`refs/remotes/origin/<default>` **security-relevant** for the first time: the
re-pin step now trusts whatever that ref currently resolves to as the
definition of "legitimately committed hook content." `block-worker-write-fence.sh`
gained a second worker-lane class (immediately after the
pin-dir write-fence class, same gate, same "worker-ness not lane"
scope) denying the command shapes a dispatched worker could use to make that
ref resolve to attacker-chosen history:

| Trigger | Scope | Verdict | Bypass |
|---|---|---|---|
| A `Bash`/`PowerShell` command matching either (i) a keyword/substring hit — `refs/remotes/`, `remotes/origin/`, `symbolic-ref`, `remote set-head`, `remote set-url`, `remote add`, `remote remove`, `remote rm`, `remote rename`, `update-ref`, `insteadOf`, `remote.origin.url` — anywhere in the (lowercased) command text, or (ii) a command-position `git [global-flags] (fetch\|push\|pull)` shape carrying an explicit refspec whose **destination** writes remote-tracking space — `refs/remotes/…`, or an `<a>/<b>` shorthand whose `<a>` is a real remote/tracking namespace in this repo — regardless of which remote is named, and including via `git -C <dir>` | A native dispatched worker (`HIMMEL_WORKER=1`); a headed operator session never reaches `worker_lane` and is unaffected | Deny, rc=2 | `HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1` set in the **launching** shell (same bypass var as the pin-dir class — one escape hatch covers both hook-integrity fences; it is honoured only inside a linked worktree of the session's recorded repo and audited, so the primary checkout keeps both fences on) |

**Class (ii) gates on the destination, not on the remote.** It originally
matched an enumeration of local-path remote spellings, and that axis was
defeated four times: quoted remotes (codex-6), a bare `..`, bare relative
directory names (codex-3), and finally the *configured* `origin` itself —
`git fetch evil.git x:origin/main`, `git fetch sub/dir x:origin/main` and
`git fetch origin x:origin/main` all measured rc=0 ALLOW before this rewrite,
and all three forge the tracking ref exactly as well as `git fetch . …` does.
The fence now classifies the refspec's destination — `refs/remotes/…` denies
unconditionally, `refs/…` (heads, tags, …) allows, a bare `<a>` allows as a
local branch name, and an unqualified `<a>/<b>` denies **iff `<a>` names
remote-tracking space in this repo** — so the remote argument stopped being
load-bearing and no unlisted spelling can slip past. The scan is per command
**segment** (split on `;`, `&`, `|`, parens), and within a segment the refspec
may sit anywhere, which is what covers `--refmap=<spec>`, `--refmap <spec>`
and `-c remote.origin.fetch=<spec>` without a per-flag rule.

The `<a>/<b>` arm has to consult the repo because `origin/main` and a
slash-bearing *branch* name are the same shape, and himmel mandates
`type/slug` branches — a blanket deny false-refused `git push origin
HEAD:feat/x`, the most common push in the repo. `<a>` is resolved against the
union of `git remote` and the first segment of every existing
`refs/remotes/<a>/…` ref in `$CLAUDE_PROJECT_DIR` (the second source matters
because `git remote remove origin` is *not* fenced by class (i), and a stale
`refs/remotes/origin/main` survives it and still DWIMs). This is not a return
to the enumeration the class abandoned: that guessed at an open-ended space of
ways to *write* a remote, where a fifth spelling always exists; this reads a
small closed set out of git itself, and a worker cannot extend it because
`git remote add`, `set-url`, `remove`/`rm` and `rename` are all denied by
class (i). Those last three were a **spec gap**: this ticket's threat model
named `remote set-url|add|rename|remove`, but the prescribed class (i) fence
list omitted `rename` and `remove`, and the implementation followed the
narrower list — so both measured rc=0 ALLOW until this round (`rm` is git's
own accepted alias for `remove`, per git-remote(1), and is fenced with it).
Removing or renaming `origin` is not a footnote here: it collapses the very
set this arm consults, while a stale `refs/remotes/origin/main` survives and
still DWIMs — which is why the tracking-namespace half of the union stays in
place as defence in depth even now that the verbs are fenced. Read-only
`git remote` and `git remote -v` match none of the verbs and stay allowed.

Git is spawned **only** from this arm — after a command-position fetch/push/pull with
an explicit two-segment destination — and at most once per hook invocation, so
an ordinary Bash call never pays for it. If the set cannot be established at
all (not a repo, git missing, non-zero exit) the arm **fails CLOSED**: the
fence refuses what it cannot prove safe, and failing open would hand a bypass
to any worker that could make the lookup fail.

**Deliberately still allowed:** `git fetch origin`, `git fetch origin main`,
`git fetch --all`, `git push origin feat/x`, `git pull`. These update tracking
refs too, via the remote's *configured* default refspec — but they carry no
explicit tracking destination in the command text, and that absence is the
discriminator. `git fetch origin main:main` (bare local branch) and
`git push origin HEAD:refs/heads/x` (fully-qualified non-tracking) stay
allowed as well, and so do `git push origin HEAD:feat/x` and
`HEAD:fix/x` — `feat` and `fix` are not remotes.
The (now-retired) `scripts/propagate-public.sh:2274`/`:2913` used
to run `git -C … fetch -q origin "refs/heads/$b:refs/remotes/origin/$b"`,
which this class denies **and was deliberately not exempted**: the hook
inspects `Bash` *tool* calls, so a script's own child-process fetch is never
seen, and the only reachable case is a worker-lane agent typing that command
out by hand — a shape several still-live scripts (e.g.
`scripts/lib/forge-github.sh`) also use as a child process, unaffected by the
same token.

The destination and the remote are both matched against a
**quoting-normalized** copy of the command text, not the raw bytes (codex-6,
reproduced: pre-fix, `git fetch "." x:origin/main` measured rc=0 ALLOW — a
command-TEXT fence sees the raw text before the shell's own quote removal, and
the bare-spelling-only pattern never matched a quoted `.`). Normalization
resolves a single-character backslash escape (`\.` → `.`) and then drops any
remaining `"`/`'` characters outright, which also collapses adjacent-quote
concatenation (`"".""`) onto the same bare spelling for free — every token
this class inspects is a bare path/ref segment (`.`, `/`, alnum, `-`, `_`)
that contains no quote character itself, so this can only widen a later
match, never narrow it. Declared residual: bash ANSI-C quoting (`$'...'`) is
not decoded — resolving its escape sequences risked a wrong decode turning
into a false ALLOW — so a `$'` appearing **anywhere** in a fetch/push/pull
segment (remote side or destination side; `$'origin\057main'` would otherwise
survive normalization with no literal `/` for the destination classifier to
see) is denied outright instead, regardless of what it would decode to.

Class (i) is a plain, **unanchored** substring scan, not command-position
matching — same non-anchored philosophy as the pin-dir class's
own `pin_text_hit`, and a deliberately broader net than the rest of this
file's command-position arms. Accepted consequence: a commit
message that merely *mentions* one of these phrases in prose now also
denies — the same fail-closed direction as every other
"Accepted OVER-blocks" row this file's header documents.

**Declared residual — OPEN.** This is cheap coverage, not closure, and it is
the class that makes `origin/<default>` a trusted input, so the residual is
stated explicitly rather than left implicit:
- A `.git/config` edit performed through a path this fence never inspects
  (a text-editing tool call, or a script whose *content* this class does not
  scan), followed by a plain `git fetch origin`, is invisible — the fetch
  command itself then names nothing suspicious. (`git config remote.*.url`
  IS caught by class (i) when it appears as literal command text — this gap
  is specifically an edit that never appears as command text at all.)
- `packed-refs` / `.git/refs/remotes/` written directly through a path never
  spelled out in the command text this class inspects (redirection into a
  file already inside a worker's Edit grant, or any tool-call surface this
  hook does not mediate) is invisible the same way the pin-dir
  class's own residual is.
- An **implicit-refspec** fetch (`git fetch origin`) from a remote whose URL
  is already hostile is out of class (ii)'s reach by construction — the
  destination gate has nothing to match. What keeps that gap narrow is class
  (i): `git remote add`, `git remote set-url`, `git config remote.origin.url`
  and `-c url.*.insteadOf` are all denied there (verified: `git remote add
  evil /tmp/decoy` and `git remote set-url origin /tmp/decoy` both measure
  rc=2), so a worker cannot register or repoint a remote as command text
  first. It does not close the bullet above — a `.git/config` edit that never
  appears as command text still reaches the same end.
- Anything an OS-user-level attacker does entirely outside the tool-call
  surface stays out of scope, per this file's header.

Closure is a **signed hook-generation manifest** — hook content trusted by
signature over the committed tree, not by whatever `origin/<default>`
currently resolves to — the planned **signed hook-generation manifest**.

#### Round 3 — class (i) is quote-normalized too (codex-2)

Everything above about quoting normalization described **class (ii) only**.
Round 1 added `anchor_unquote()` to the destination/remote match and left
class (i)'s keyword scan on raw command text — one door closed, its twin left
open. Measured on a native worker lane (`HIMMEL_WORKER=1`), the bypass covered
the **whole class-(i) keyword set**, not just `set-url`:

| command | pre-fix | now |
|---|---|---|
| `git remote set-url origin /tmp/decoy` | rc=2 | rc=2 |
| `git "remote" "set-url" origin /tmp/decoy` | **rc=0** | rc=2 |
| `git remote 'set-url' origin /tmp/decoy` | **rc=0** | rc=2 |
| `git remote se\t-url origin /tmp/decoy` | **rc=0** | rc=2 |
| `git "remote" "add" evil /tmp/d` | **rc=0** | rc=2 |
| `git remote "remove"` / `'rm'` / `re\name` | **rc=0** | rc=2 |
| `git sym"bolic-ref" …` / `git up"date-ref" …` | **rc=0** | rc=2 |
| `git config --global url.…​.instead"Of" …` | **rc=0** | rc=2 |
| `git config remote."origin".url /tmp/decoy` | **rc=0** | rc=2 |
| `echo x > .git/"refs/remotes"/origin/main` | **rc=0** | rc=2 |

Class (i) now greps the **same normalized copy** class (ii) already used —
one `anchor_unquote()` shared by both, deliberately not a second normalizer
that could drift back apart exactly the way these two did.

**This corrects the safety argument stated for the round-2 destination gate
above.** Two paragraphs earlier in this section lean on "`git remote add` and
`git remote set-url` are both denied by class (i)": the `<a>/<b>` lookup
reading the live remote set, and — the one that matters — the
implicit-refspec residual bullet. **Until this round that claim held only for
the unquoted spellings.** The full pre-fix attack was two commands the hook
allowed outright:

```
git remote 'set-url' origin /tmp/evil.git   # rc=0 pre-fix
git fetch origin                            # rc=0 BY DESIGN, and must stay so
```

The second is the implicit-refspec form class (ii) must never deny, so the
first was the *entire* defence. Class (i) is therefore not a redundant
"cheap coverage" layer on this path — class (ii) is uncloseable against it
alone.

**ANSI-C (`$'...'`) treatment for class (i).** The residual above is unchanged
— escape bodies are still not decoded, because a wrong decode risks a false
ALLOW. The fail-closed deny that answers it **widened** from a
fetch/push/pull segment to **any command-position `git` segment**, since
`git remote $'\x61dd' evil /tmp/d` spells a class-(i) keyword just as well as
`$'.'` spells a remote (rc=0 ALLOW pre-fix). It is deliberately *not* scoped
to an enumeration of the fenced subcommands: that is the same axis class (ii)
abandoned after losing on it four times, and it cannot work here anyway — the
subcommand token is itself quotable (`git $'\x72emote' add evil`, also rc=0
pre-fix). Accepted cost: a worker-lane `git commit -m $'a\nb'` is refused.
Residual, stated not chased: like class (ii)'s shapes this arm is
command-position anchored, so `rtk git remote $'…'` is not seen; class (i)'s
unanchored keyword scan still covers wrapper invocations for every form
`anchor_unquote()` does normalize.

**Accepted overmatch, widened.** Two spellings changed direction this round
and are pinned as such rather than argued away: `git commit -m "the remote
'add' flow is fenced"` and `git commit -m $'a\nb'` now deny. This is not a new
*category* — the unquoted twin (`git commit -m "docs: note the remote set-url
tripwire"`) already denied before this round and has been test-pinned since.
No substring class can separate `git remote 'add' evil` from a commit message
containing the same bytes without being scoped to a git-command shape, and
scoping it that way would drop the `.git/refs` rows in the table above, which
are not git commands at all. `HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1` in the
launching shell remains the escape hatch.

#### Round 4 — two one-command anchor forgeries, and the fifth axis (codex-2, codex-3)

Both were reproduced on a native worker lane (`HIMMEL_WORKER=1`) against the
round-3 hook, and both were **live one-command bypasses**: the denied step is
the only defence, because the follow-up that completes the forgery is the
by-design-allowed `git fetch origin`.

| command | pre-fix | now |
|---|---|---|
| `git remote -v set-url origin /tmp/evil.git` | **rc=0** | rc=2 |
| `git remote --verbose add evil /tmp/d` | **rc=0** | rc=2 |
| `git remote --verbose 'set-url' origin /tmp/evil.git` | **rc=0** | rc=2 |
| `"git" remote $'\x61'dd origin /tmp/evil.git` | **rc=0** | rc=2 |
| `git remote $'\x61'dd origin /tmp/evil.git` | rc=2 | rc=2 |
| `git remote set-url origin /tmp/evil.git` | rc=2 | rc=2 |

**codex-2 — options between `remote` and its verb.** `git remote` accepts
options *before* its subcommand, so class (i)'s six
`remote[[:space:]]+<verb>` patterns, which require adjacency, saw no verb at
all. Every fenced verb was reachable this way, not just `set-url`. The fix
**tokenises**: after a `remote` token, option tokens (anything shaped `-*`)
are skipped and the **first non-option token** is taken as the verb. No list
of options exists anywhere in the code — whatever option git adds next is
`-`-prefixed and is skipped without an edit. Token equality also retired the
`([^a-z0-9_-]|$)` boundary hack that the two-character `rm` verb needed.

The over-block risk is the whole point of the "first non-option token"
wording: `git remote -v` with **no verb after it** is a listing, not a
metadata write. With no non-option token left, nothing is ever compared
against the verb list, so bare `git remote`, `git remote -v` and
`git remote --verbose` all stay allowed, and read-only verbs (`show`,
`get-url`) fall through as non-option tokens that are simply not in the list.
Those, plus `git status`, `git fetch origin` and `git push origin feat/x`,
are re-measured at rc=0 against the fixed hook and pinned individually.

**codex-3 — the ANSI-C arm's literal `git` anchor was quote-evadable.** That
arm must read **unnormalized** text, because `anchor_unquote()` strips the `'`
that the `$'` marker is made of. Round 3 served that requirement and the
command-position anchor from the same raw read, so the anchor was a literal
unquoted `git`: `"git" remote $'\x61'dd …` walked past the arm (the `"` breaks
the anchor) *and* past the normalized keyword scan (the undecoded body hides
the verb). The fix splits the two requirements — the segment's
**command-position token alone** is run through the shared `anchor_unquote()`
to decide whether it is `git`, and the rest of the segment stays raw so the
`$'` marker survives to be seen. Segment splitting on `;&|()` reproduces what
the old regex's `(^|[;&|(])` start class and `[^;&|]*` body expressed.

#### Round 5 — the line-continuation axis (codex-1)

Reproduced on a native worker lane (`HIMMEL_WORKER=1`) against the round-4
hook. Another **live one-command bypass**, and the cheapest one yet: the
bypass and its denied twin are the same command, one keystroke apart.

| command | pre-fix | now |
|---|---|---|
| `git remote \`⏎`set-url origin /tmp/evil.git` | **rc=0** | rc=2 |
| `git remote \`␍⏎`set-url origin /tmp/evil.git` | **rc=0** | rc=2 |
| `git remote se\`⏎`t-url origin /tmp/evil.git` | **rc=0** | rc=2 |
| `git remote \`⏎`-v \`⏎`set-url origin /tmp/evil.git` | **rc=0** | rc=2 |
| `git remote set-url origin /tmp/evil.git` | rc=2 | rc=2 |

Bash **deletes** a backslash-newline pair before it parses anything, so every
row above executes the plain `git remote set-url …` the fence denies. The hook
flattened that newline to `;` *before* anything looked for a verb, so the
remote-verb tokeniser met a **segment break exactly where the verb belonged**,
found no verb after `remote`, and the write sailed through. The follow-up
`git fetch origin` is allowed by design, so one allowed command installs the
attacker's history as the trusted anchor.

**The fix is an ordering, and the ordering is the whole finding.** Line
continuations are normalised away in `join_line_continuations()` **upstream**
of the newline→`;` flattening that builds `anchor_cmd_lc` (and
therefore `anchor_cmd_norm`). Downstream is too late: by then `\`+newline has
already become `\;`, and nothing can distinguish it from a separator the
operator typed. It is an **axis removal** — reproducing bash's own deletion
rule closes every command this spelling can hide — not a seventh spelling
appended to a list. A single terminal `␍` is stripped from the line being
joined, because a CRLF checkout puts it *after* the backslash and the join
would otherwise never fire (the same byte that defeated the pin-dir scanner's
join in PR #2005).

**Parity, because the join can fail-open in the other direction.** `\\`+newline
is an escaped literal backslash: the line really ends and bash runs two
commands. Joining there would **erase a real boundary**, so
`echo x\\`⏎`git fetch . x:origin/main` would stop being a command-position
fetch and class (ii) would go blind. Only an **odd** trailing run continues —
the same rule the pin-dir scanner's `trailing_escapes()` applies. That
direction is a test row of its own, and it goes rc=0 (a manufactured
fail-open) when the odd/even test is replaced by "any trailing backslash".

A continuation is ordinary shell formatting, so what it reassembles into is
the only thing that may matter: a multi-line `git commit -m` and an `echo`
split across a continuation are re-measured at rc=0 and pinned as ALLOW
controls, so the six DENY rows cannot be satisfied by refusing every command
containing a backslash-newline.

**Both fences in the file are fixed, by ONE shared joiner.** The GLM-lane
shape matchers (`gp_shape` / `gu_shape` / `gh_shape` / `net_shape`) build
their own `cmd_lc` with the same `tr '\n\r' ';;'`, and had the identical gap —
`git \`⏎`push origin main` measured **rc=0** while the plain spelling measured
rc=2, because those patterns want `git` and the verb in one segment.
`join_line_continuations()` is defined once at top level and called upstream
of *both* flattenings; it is deliberately not copied, because a divergent
second copy is this ticket's recurring defect (round 3 normalised quoting for
class (ii) and left class (i)'s identical need unserved for a whole round). A
fix applied to one member of a twin pair is half a fix, and this section says
so elsewhere — shipping that sentence over a known live twin would refute it.
The GLM lane is currently **dropped**; that is recorded as a fact, and it is
explicitly *not* the reason the twin would have been safe to leave — a fence
left rotten while its lane is dormant is a fence that fails the day the lane
comes back.

On that lane the join also removes a **false DENY**: `gh \`⏎`issue list` used
to deny, because the split hid the `gh issue` carve-out from `gh_allow` while
`gh_shape` still counted the `gh`. Joined, it reads as the `gh issue list`
bash really runs and is allowed by design. Judging what the shell *assembles*
is the point of the join in both directions, and both directions are pinned.
The parity row is mirrored on this lane too, so the odd/even sub-decision is
test-held on both sides rather than only on the anchor class.

**Read this before adding a seventh enumerated case.** This fence's shape
matching has now been defeated on **six separate axes**, each found by the
round that followed the one which fixed its predecessor:

1. bare local-path remote spellings (`.`, `./…`, `../…`, `/…`);
2. quoted/escaped remotes (codex-6);
3. bare relative names (`..`) and then the *configured* remote itself, which
   ended the remote-argument enumeration entirely — class (ii) inverted to
   gate the refspec **destination**;
4. ordinary shell quoting across the whole class-(i) keyword set (round 3);
5. intervening options, and a quoted command token (round 4);
6. line continuations — `\`+newline and `\`␍`+newline — which broke the text
   into segments *before* the verb could be read, on **both** the anchor class
   and the GLM-lane shape matchers (round 5).

Every round that lost had fixed the previous axis by **adding members to a
list**. The two round-4 fixes deliberately do not: tokenising removes the
adjacency axis rather than naming the options that exploit it, and anchoring
on the stripped command token removes the quoting axis rather than naming the
quote forms. Round 5 does not either: joining continuations before
segmentation removes the axis rather than naming the two spellings that
exploit it. A future edit that answers a new bypass by appending one more
spelling to a pattern is repeating the move that has failed six times —
prefer removing the axis, and if that is genuinely impossible, say so here.

## `merge-forward-check.sh --no-fetch` — merge-forward without a fetch

The merge-forward gate (`scripts/handover/merge-forward-check.sh`) runs `git fetch --quiet origin main`
by default, so it sees a fresh `origin/main`. A worker lane that forbids `git fetch` hits exit 2 on the default path ("cannot fetch origin main") and a red PR could not merge forward (PR 4325
and PR 4323 stalled on this).

A worker that may not fetch passes `--no-fetch`. The check then runs **no** `git fetch`, reads the local
`origin/main` as it stands, and REFUSEs (exit 1) unless that `origin/main` already contains the
`--latest-sha` run (the sha is an ancestor-or-equal of it). A stale local `origin/main` therefore
refuses rather than ALLOWs on a tip that may predate the run the verdict rests on. With no local
`origin/main` at all the check exits 2. Every other rule (merge-base, `--pr-sha`, inherited-red) is unchanged.

To merge forward a refused PR: have a lane that may fetch (a native worker or the chief) refresh the
shared object store's `origin/main`, then re-run the check with `--no-fetch`; or hand the PR to a native
worker, which runs the default path. The default invocation still fetches. `--chain-s2` mode always
fetches and does not accept `--no-fetch`.

A rollup job (`shell-unit (ubuntu-latest)` and the fail-fast twins, listed once as `ROLLUPS` at the top of the script)
needs no case row: it has no suite case of its own, so it passes when it is red on the base too, green on latest main,
and every red job it summarises is itself proven inherited. It still refuses when no summarised job is red on the PR.

Rows: `scripts/handover/test-merge-forward-check.sh` (a `PATH` git stub logs every git call, proving no
fetch runs under `--no-fetch` and that the default path still runs one).

## `report-fault.sh` — structured agent fault telemetry

A worker that hits a broken tool, a guard that fires wrongly or a model refusal runs
`chief-kit/report-fault.sh --kind env|credential|tool-silent|guard-fp|safety-refusal --surface <name> --summary <text>`
instead of a free-text FINDING bullet. It appends one redacted JSONL row (lane, model, session, ticket, kind,
surface, summary, ts) to `~/.himmel/state/agent-faults.jsonl`. The surface is a plain name, never a path; the
summary goes through `scripts/lib/redact.sh` and every word holding a `/` becomes `[path]`. A repeat of the same
kind and surface within 60 seconds is dropped. `report-fault.sh --count` prints the 24-hour count per kind.

Rows: `chief-kit/test-report-fault.sh`.
