# pr-check reference: step 4

Part of `../SKILL.md`, moved here word for word. "Above", "below" and a step
number refer to places in `SKILL.md` and its reference files. The commands to
run stay in `SKILL.md`.

## Items 1 and 2: parse the panel output

1. Parse `# Critic Panel Review (M/N critics responded)` from `$panel_out` and
   retain `M/N` as `$panel_coverage`. Treat a missing or malformed header as a
   ledger failure. Parse each terminal `panel-availability:` line from
   `$panel_avail_lines`:
   - The critic slug is token 2.
   - `ok` and `unavailable` are recorded unchanged.
   - `fallback(<model>)` means `ok` because that critic responded through its
     fallback model.
   - Ignore intermediate `fallback-failed(...)` / fallback-chain diagnostics;
     the same slug later has one terminal `fallback(...)` or `unavailable` line.
   - The panel rows must account for all `N` critics and exactly `M` responding
     rows (`ok` or `fallback(...)`). A mismatch is a ledger failure; never guess
     which critic is missing.

2. Normalize every blocking candidate into the panel bullet contract before
   writing it: `- [<slug>-N]: <issue> [<file>:<line>]`. This includes every
   bullet under the panel's `## Critical Issues` / `## Important Issues`.
   Map the section/severity to `crit` / `imp`, extract the slug from the
   ID, and use verdict `agreed` (the Codex subset has no adjudication pass). If a
   blocking candidate cannot be parsed, that is a ledger failure — do not omit
   it and do not clear.

## Verdicts only, single-quoted placeholders, every severity

   **The producers already wrote the finding rows — you record only the VERDICT.**
   `critic-panel.sh` has always self-written every panel finding
   through `ledger-append.sh --batch-file`. The rows for
   `[<slug>-N]` therefore already exist at
   this head, carrying the reviewer's own file, line and text — written by the
   process that received them, never retyped. The old form of this step pasted
   `--file '<file>' --line '<line>'` into a fence; a critic's title or path
   legitimately contains an apostrophe, which closes the surrounding quote and
   hands the rest to the shell. Recording only a verdict removes the last
   reviewer-authored byte from this fence: an id and a closed-vocabulary word.

   **Substituted placeholders are SINGLE-quoted.** `<slug>` is a
   value YOU paste into the command text — it comes from a reviewer-supplied
   finding ID, so the shell PARSES it, and double quotes do not help: `$(…)`,
   backticks and `${…}` all still execute inside `"…"`. Only single quotes make
   it inert, which is what reviewer-authored text requires.
   `<branch>` is single-quoted for the same reason (a git ref may carry shell
   metacharacters); `<head>` (the 40-char SHA step 0 printed) and the fixed word
   sets `<crit|imp>` / `<ok|unavailable>` stay unquoted — they are constrained by
   their grammar, not by trust.
   **Apostrophe caveat:** a single-quoted string cannot contain a literal `'`,
   and a reviewer-supplied slug can carry one — substitute it as `'\''` (close,
   escaped quote, reopen), or REFUSE the step and say why. A refused step is
   recoverable; an injected one is not.

   **Amend every cross-model finding the producers wrote — Critical, Important
   AND Suggestion — not only the blocking candidates.** `clear-review-marker.sh`
   gate 4b refuses with `reason=unadjudicated-findings` on ANY finding carrying
   an empty verdict, with no carve-out for `sug`. The producers self-write all
   three severities, so a Suggestion row left unamended keeps its empty verdict
   and the marker cannot clear — on an otherwise clean review. Only the BLOCKING
   COUNT excludes `sug` (step 4); the disposition requirement does not. The
   Claude twin's step 4.5 loop already covers all three, and this is the loop
   that has to match it.

## After an amend: disproved, deferred, refused

   A `disproved` verdict additionally carries `--set reason_code=<scope-creep|by-design|pre-existing|wrong|duplicate|dismissed-unverified>`
   (without one the append exits 2).
   A `deferred` verdict additionally carries its ticket, its follow-up class and
   the reason the gate reads: `--set verdict=deferred --set deferred_to=HIMMEL-<n>
   --set fu_class=<escape|hardening|polish> --set 'reason=<why out of scope>'
   --set reason_code=<scope-creep|pre-existing|duplicate|polish|post-cap>`
   (without a class or a code the append exits 2). `--set reason=` is a different field from the `--reason`
   above — the gate reads the finding's `reason`, `--reason` only records why
   the ledger row changed.
   A `disproved` verdict on a finding whose text names a shell or platform
   (dash, bash, zsh, busybox, macOS, git-bash, ...) is refused with the generic
   `--reason` alone: it needs your OWN measurement, written yourself, naming
   each such shell with a version — `--set 'reason=measured on <shell>
   <version>: <what it showed>'`. Run the check on the real binary; the
   refusal prints this form.

   **An `amend` refusal is a real signal — never fall back to `finding`.** It
   exits non-zero when no matching row exists at that head, which means the
   producer's self-write did not happen (an unpinned producer run, or a failed
   ledger write). The row you are adjudicating is genuinely absent, so treat it
   as any other failed append: retain the marker and fix the cause. Re-appending
   it as a `finding` would recreate the retyping surface this step removes.
