## 6. File

- Push to the EXISTING fork (`git remote add fork <fork-url>` — skip this if
  the depth-rule recovery above already added it, or `git remote add fork`
  errors "remote fork already exists"; `git fetch fork`; `git push -u fork
  <branch>`); open cross-fork PRs: `gh pr create --repo <upstream> --head
  <fork-owner>:<branch> --title "<title>" --body-file <path>` (body via file,
  never inline; `--title` is required — `gh pr create` errors non-interactively
  without it). `--head <user>:<branch>` takes the fork's OWNER login, not an
  organization — it does not accept an organization as `<user>`.
- File issue-form items: `gh issue create --repo <upstream> --title "<title>"
  --body-file <path>` (same body-via-file rule as PRs). Give a literal `--repo`
  and a literal `--title` with real keywords: the create is refused without a
  fresh `new` record from the §1 helper that shares a keyword with that title, and without a fresh reproduction
  witness (`--witness`) for the same repo and ticket.
  Advisory-form items are
  NOT filed here — step 3 only drafts the advisory and hands the operator the
  submit command.
- **Impact-first body, user-facing prose** (this template, in order):
  1. What a USER of the project experiences (the symptom) — first sentence.
  2. Why it matters (impact) — second sentence.
  3. Repro (exact command / minimal steps).
  4. Evidence: upstream HEAD sha + `src/file:line`.
  5. The fix (for PRs: what changed and the test added; mirror existing
     in-repo patterns and say so).
  A reader must understand what is wrong and why from the first two
  sentences. Follow the upstream repo's PR-body sections where CONTRIBUTING
  defines them. Frame respectfully around the repo's own CI reality (e.g.
  "widens what runs on Windows"), never "you don't test X".
