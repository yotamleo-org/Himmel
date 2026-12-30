# pr-check reference: review floor and invocation

Part of `../SKILL.md`, moved here word for word. "Above", "below" and a step
number refer to places in `SKILL.md` and its reference files.

## Review floor: the interactive path

- interactive `/pr-check` (a Claude session is present) → the **Claude
  self-review** backstop is the floor: fail-OPEN on lane ABSENCE, fail-CLOSED on
  an attempted-but-failed lane, distinct from `SKIP_CR`. **Opt-in raise
  (`CR_REQUIRE_CROSS_MODEL=1`):** a setup that wants cross-model
  coverage *required* makes the Claude-alone floor insufficient — `clear-review-marker.sh`
  gate 3b then also requires ≥1 **non-Claude** `avail … ok` at the SHA — unless
  `CR_FLOOR_FALLBACK=claude-only` and a provenance-valid claude-floor row is
  present. That escape is not a gate-3b pass: a
  `claude-floor` row never counts as a non-Claude responder, and under this
  opt-in the clearing record states its basis — `CLEARED … via=cross-model
  non_claude=<n>` vs `CLEARED … via=claude-floor same_model=1 context_free=1
  exhausted=<lanes>`, with the CR-clean line naming the same-model floor in
  words — so `clear-cr-marker.log` distinguishes the two per clear. Default off
  keeps the adopter-portable Claude-alone floor and an untagged `CLEARED` line.

## Step 0: arming a foreign repo

GitHub-hosted repos only. Arm a foreign repo once by running
`bash scripts/cr/install-cr-gate.sh --target <path>` **from himmel's primary
checkout** — the one command that must not go through `$himmel_dir`:
`install-cr-gate.sh` bakes that path into the adopter's `pre-push` hook at
install time, and `$himmel_dir` is a worktree during normal feature work, so the
adopter's gate would break the day that worktree is pruned (see
`docs/internals/enforcement.md`, "Arming a repo").

## Step 0: the deleted adopter lane

**The old adopter lane was `/pr-check <repo-path>`, DELETED.** It pasted the
path into the fence as literal text (the harness pastes the argument in, not
a shell variable) and then `cd`'d there — a path with an apostrophe or `$(…)`
broke the quoting (no in-fence escape can fire before the shell parses pasted
text), and the `cd` could not outlive its own fence, so every later step
resolved against himmel's git-common-dir while reporting the target's branch.
To review another repo: start a session whose cwd IS that
repo and run a bare `/pr-check`; step 0 below resolves the himmel scripts from the
`HIMMEL_REPO` anchor, never from a file the reviewed repo supplies. Both
defects are then structurally absent — no substituted path, no `cd`.

## Step 0: the argument guard does not cover Codex

**The argument guard does not cover Codex — do not read the Claude
runbook's "refused" wording as applying here.** That guard is
`scripts/hooks/block-pr-check-args.sh`, a **`UserPromptExpansion`** hook, and
that is a Claude Code harness event wired through `.claude/settings.json`.
`.codex/hooks.json` supports only `PreToolUse`, `PostToolUse`, `SessionStart`,
`SessionEnd` and `Stop` — **there is no prompt-stage event in the Codex lane at
all**, so there is nothing for that hook to attach to here. Closing this lane's
half needs either a Codex-side prompt-stage event that does not exist today, or
a different mechanism entirely; it is deliberately not claimed as done.

Why the gap is not closed with prose in this file: an earlier fix tried twice
in-prompt (a fence reading the harness's argument variable, then a prose
sentinel carrying the same value) and both were rejected on review, because
anything that lets the runbook OBSERVE the argument has already brought the
untrusted value inside the boundary it is defending. This paragraph cannot even
NAME that variable — check (vi) of `scripts/cr/test-pr-check-pair.sh` forbids
the token anywhere in either twin, prose included, because the harness
substitutes it before the runbook is read.
