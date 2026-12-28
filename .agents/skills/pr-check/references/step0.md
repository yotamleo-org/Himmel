# pr-check reference: step 0

Part of `../SKILL.md`, moved here word for word. "Above", "below" and a step
number refer to places in `SKILL.md` and its reference files.

## Command paths in each lane

The drift exception in `../SKILL.md` applies here. Even when the two paths
match, keep the absolute spelling if `scripts/cr/` differs from the anchor.

**Himmel-lane spelling — drop the absolute prefix.** The
`"<himmel_dir>/scripts/..."` form the blocks below show is the canonical,
adopter-safe spelling. When step 0's printed `himmel_dir=` equals `repo=` (the
himmel lane), drop the `"<himmel_dir>/` prefix and its closing quote and run the
cwd-relative literal `bash scripts/cr/<script>.sh <literal args>` instead: the
Claude twin's worker allow rules match only that relative text, and keeping the
twins in one spelling avoids a lane-dependent runbook. When they differ (the
adopter lane) keep the absolute spelling — a relative path there would run the
REVIEWED repo's scripts. `scripts/lanes/tests/plugin-profiles.test.mjs` pins
the Claude twin's calls against the `worker-impl` rules.

## Why the fence is one bare call

**Why the fence is now ONE bare call, not an inline `if`/`else`.** The one-fence
compound below (kept for history) already satisfied the worktree-isolation
guard, but it was still the single highest-rate classifier-denial shape on
this runbook: a worker's `gateAllow` literal matches a
whole SIMPLE command, and the permission matcher splits a compound on its
shell separators before matching, so no exact-literal rule for the whole
`if...fi` string ever fired reliably. `scripts/cr/pr-check-step0.sh` moves
that entire `if`/`else` INSIDE a file, so step 0 is now one bare, unwrapped,
anchor-prefixed literal:

See “The step 0 fence” in `../SKILL.md` for the exact command.

A standalone SIMPLE command, no `if`, no `;`, no pipe, spelling the
PERSISTENT uppercase `$HIMMEL_REPO` with the double quote spanning the WHOLE
path. It needs no entry in the guard's `TARGETS`: the guard's
`himmel_anchor_prefix` exemption already skips a
lone, unwrapped `"$HIMMEL_REPO/`-prefixed operand entirely, because
`$HIMMEL_REPO` is anchor-controlled, never branch-controlled. **The literal's
TEXT shape alone is not what makes this safe**: an
unset or empty `HIMMEL_REPO` at the guard's own runtime would let this call
resolve to a root-relative path (the empty-`HIMMEL_REPO` hazard below).
The guard additionally checks its own actual `HIMMEL_REPO` value (non-empty,
absolute, containing `scripts/cr/pr-check-step0.sh`) before honouring the
exemption, denying with a remedy otherwise — this fence is safe because the
guard verifies that, not merely because of how the literal is spelled.
`pr-check-step0.sh` itself does exactly what the old fence did:
`printenv HIMMEL_REPO | grep .` (empty stays refused, see below), then
`exec`s `"$himmel_repo/scripts/cr/pr-check-context.sh"`, or prints the same
remedy and exits 2. Being a script file, none of the Bash-tool refusal
shapes below apply to what it contains.

*(History — the one-fence compound this superseded, kept as prose so it is
never re-extracted as code: `if himmel_repo=$(printenv HIMMEL_REPO | grep
.); then bash "$himmel_repo/scripts/cr/pr-check-context.sh"; else echo
"pr-check: HIMMEL_REPO is unset or empty — cannot locate himmel from a
trusted source outside the repo under review; adopt/setup wires it into
settings.json env, or export it non-empty in your launching shell, then
re-run" >&2; exit 2; fi`)*

No `[ ]` test on any substituted value, no bare `$HIMMEL_REPO`/`${HIMMEL_REPO`
expansion, and the double quote spans the WHOLE path
(`"$himmel_repo/scripts/..."`, never `"$himmel_repo"/scripts/...`). The
`| grep .` piped into the assignment does not change what the guard sees: the
fence still branches only on the ASSIGNMENT's own exit status — no `[ ]` test
on the captured value — so the worktree-isolation guard accepts this shape
exactly as it accepted the bare form (probed directly in an
EnterWorktree-isolated session).

## A refused fence

**If this fence is refused with "runs bash in a plain command … cannot be
shown not to run git" anyway, the session is EnterWorktree-pinned** (a worker
launched before that fix, or one whose settings someone hand-edited
back in) — the fix and the interim are in `docs/internals/stuck-playbook.md`,
not a respelling of this fence.

## A set-but-empty `HIMMEL_REPO`

**A set-but-EMPTY `HIMMEL_REPO` now takes the same remedy branch as unset**
— the assignment is piped through `grep .`, which matches only a non-empty
line. `printenv HIMMEL_REPO` on a set-but-empty var still prints (an empty
line) and exits 0, but `grep .` on that empty line matches nothing and exits
1, so `himmel_repo=$(printenv HIMMEL_REPO | grep .)` itself fails and the
`if` takes the else branch — the same stderr message and `exit 2` an unset
var gets. **Do not "simplify" the `| grep .` back out.** Without it, the
`if` branch is taken with `himmel_repo=""`, and `bash
"$himmel_repo/scripts/cr/pr-check-context.sh"` collapses to `bash
"/scripts/cr/pr-check-context.sh"` — an absolute path with no leading
directory. A file planted there would execute AS THE TRUSTED ENTRY POINT,
ahead of every anchor/lane check that exists to refuse untrusted code — no
in-script defense can help, because the wrong script is what ran. (With
nothing at `/scripts/cr/...` the old form merely failed with `bash:
/scripts/cr/pr-check-context.sh: No such file or directory`, rc=127 — that was
documented at the time as "fail-closed," but it was only an accident of an
empty filesystem, not a property of the fence.)
`pr-check-context.sh` also carries its own defensive unset/empty check,
covering every OTHER entry path (a direct invocation, a test harness) this
fence-level guard does not gate. Remedy either way: adopt/setup wires
`HIMMEL_REPO` into `settings.json` `env`, or export it non-empty in the
launching shell, then re-run.

## The trusted-anchor entry point

**`pr-check-context.sh` IS the trusted-anchor entry point — the lane
comparison moved inside it, out of the fence.** It reads `HIMMEL_REPO` from
its OWN process environment (never re-derived from cwd or a file the repo
under review supplies — a crafted repo can contain its
own `scripts/cr/critic-panel.sh`, or bake any path into its own `pre-push`
hook), then compares the cwd's git-common-dir against `$HIMMEL_REPO/.git` by
inode (`test -ef`, so a trailing slash, symlink or slash style
cannot misclassify it) to resolve the same two lanes the old inline
fence used to: **himmel lane** (match) — `himmel_dir` keeps its own
`--show-toplevel`, deliberately not `$HIMMEL_REPO`, so a branch's `/pr-check`
runs THAT branch's `scripts/cr/` (resolving to the primary would make a
branch run `main`'s scripts); safe because the git-common-dir match already
proved the cwd is himmel. **adopter lane** (no match) — `himmel_dir` becomes
the anchor, never anything the reviewed repo supplied; a crafted repo's own
`critic-panel.sh` or self-pointing baked gate line is never run, and an
unarmed adopter has no marker, so step 0 prints `no_marker_review=yes` and step 1 reviews the branch against `origin/<base>`.
**refuse** (`HIMMEL_REPO` unset or empty) — no trusted source for himmel's
location, so STOP before any paid critic call rather than guess from the cwd.

**Branch self-review is not lost — it moved one level down, and it is now a
DELIBERATE, LOGGED decision instead of an automatic one.** On
the himmel lane only, when the branch's own diff touches a guarded path
(`scripts/cr/`, `scripts/lib/`, `scripts/guardrails/lib.sh`,
`scripts/check-ci.sh`, `scripts/handover/resolve-active-item.sh` or the rest
of `cr_guarded` in `pr-check-context.sh`) — the exact set is printed as `cr_diff_files=` in the stdout
contract below (the same diff the himmel-lane spelling above
runs, less `__pycache__/`) — `pr-check-context.sh` detects it,
appends a `delegation` row
to the CR ledger through the ANCHOR's own `scripts/cr/ledger-append.sh` (the
trusted side logs the call it is about to make — a failed ledger write does
not abort any more: it warns on stderr, declines to delegate, and falls back
`himmel_dir=` the anchor instead of delegating unlogged), prints a stderr
diagnostic naming the anchor, the delegate and the head SHA, then re-execs
the BRANCH's own copy of `pr-check-context.sh` with an anchor-identity
handshake — `PR_CHECK_ANCHOR_DELEGATED=<the delegating anchor's own resolved
path>`, not a bare `1` — set. **The branch never elects itself — the anchor
decides delegation happens and records it.** When the diff touches none
of the guarded paths, on the adopter lane, or once that handshake already verifies
against this run's own resolved anchor, the run does its own work directly.
A `git merge-base` that cannot be computed is an UNKNOWN diff, not a
known-non-touching one: never delegate on it, and fall back
`himmel_dir=` the anchor for the rest of the run too — the same fallback the
failed-ledger-write case takes.

## Each block is a separate process

**This is now a measured property of the harness, not a precaution.**
The carry-forward-as-a-literal rule was written
defensively — "a value assigned in one block *need not* survive" — because it
could not establish how Codex sequences blocks, and deliberately refused to
assert one in prose. It has since been settled empirically: a two-block probe
skill run through `codex exec` assigned a canary in block 1 and read back an
**empty string** in block 2, with negative controls proving the probe would
have detected either answer. Codex runs each block as a **separate process**.
So a `$var` crossing a block boundary here is not a latent risk — it is
already broken, and every value a later step needs must reach the TRANSCRIPT
in the block that computes it. `scripts/cr/test-pr-check-pair.sh` check (ii)
REJECTS the `"$himmel_dir/scripts/..."` spelling outright rather than
accepting it as a legitimate alternative.

## What step 0 did and prints

**The step-0 fence above already ran `pr-check-context.sh` — every lane,
exactly once, no `cd` before it. Do not call it again here; carry its printed
literals forward.** A delegating re-exec REPLACES the anchor's own process
(`exec`, not a second concurrent run), so only the run that actually produced
the printed context above also performed its side effects — the two
verdict-scratch resets (truncating `cr-prior-blocking/<branch>`
and `cr-aggregate-verdicts/<branch>`), described in the Claude runbook's step
0 — this lane never writes to them itself, but a stale verdict left by a
PRIOR run (Claude or Codex; the git-common-dir is shared) could otherwise leak
into the Claude runbook's step-4 cross-check and orphan reconciliation. Both the printed context and
the resets already happened, in that one call.

It prints one `pr-check-context: <key>=<value>` line per datum. Read the
`branch=`, `head=` and `marker=` lines off that output and carry each as the
substituted literal `<branch>` / `<head>` / `<marker>` into the later blocks
— do not sed them into a shell variable here (a variable assigned in this
block need not survive into a later one). Take the WHOLE remainder after
`<key>=` — a branch may legitimately contain `=` (e.g. `wip/branch=2`), and
the marker path under it. The printed `head=` is also the input pin:
carrying it as a literal is the point — a fresh `git rev-parse HEAD` in a
later block would be the drift the pin exists to catch. It also prints
`anchor_lane=<himmel|adopter>`, `delegated=<yes|no>`,
`no_marker_review=<yes|no>` (yes on the adopter lane when no marker exists;
step 1 reads it) and
`cr_diff_files=<comma-joined, sorted, deduped set this run decided on
— the merge-base diff of committed history plus
working-tree/untracked changes under the guarded paths (scripts/cr/,
scripts/lib/, scripts/guardrails/lib.sh, scripts/check-ci.sh,
scripts/handover/resolve-active-item.sh and the rest of cr_guarded in
pr-check-context.sh); empty when the diff proved clean or could not be
computed>` — informational only (nothing downstream substitutes any of them),
and not the same field as `lane=` below, which is the marker's own 3rd field
and means something unrelated.

## The `lane=` line

It also prints `lane=` — the marker's 3rd field, the CR lane, read INSIDE the
script against a real shell variable rather than substituted into a fence
(the marker path embeds the branch name, which is
repo-controlled, so a `'` in a branch name could otherwise break out of a
substituted `'<marker>'`). `lane=` is only ever read, never substituted into
a later block — see step 2.

## Everything after step 0 is cwd-relative

Everything after this is cwd-relative on purpose: marker, ledger, base ref and
clear all resolve from this directory's `git rev-parse --git-common-dir`. No
fence `cd`s, so this holds unconditionally in every lane — including the
adopter lane, which used to `cd` in step 0 only and leave every later step
resolving against himmel's own git-common-dir (now structurally
dissolved rather than documented).
