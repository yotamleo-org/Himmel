# Release notes shape

Release notes answer four questions for someone who installs himmel, in this
order, then fold everything else into one line. `docs/release/<tag>-notes.md`
is what the release workflow publishes; `git log` is the per-commit record for
anyone who wants the churn. `CHANGELOG.md` is generated
(`scripts/gen-changelog.sh`) as described under "Generated sections" below.

The changelog says what changed, the documentation says how it is.

## Sections

Every notes file has exactly these `##` sections, in this order. An empty one
reads `Nothing.`

1. **What you can now do**: a capability that did not exist before.
2. **What changed that you will notice**: behaviour you would see without
   being told, including fixes you would have hit.
3. **What you must do on update**: a command to run, a config key to set, a
   migration. Give the exact command.
4. **Known issues**: what is broken or unfinished, with the workaround.
5. **Internal**: one line with a count. Nothing else.

## User-visible versus internal

A change is user-visible if an adopter can see it from outside the repo: a
command, flag, config key, skill, UI, doc or default changed, or a bug they
could hit is gone. Everything else is internal: guards and hooks, chief-kit
and worker mechanics, review gates, CI and test tooling, lint baselines, refactors,
dependency pins.

User sections are written in plain words and contain no ticket key
(`ABC-123`, in any case) and no PR number (`#123`); both belong in `git log`. The
internal line gives a count, not a list.

## The release note in a pull request

What a change does for a user is written once, in the `## Release note` block of
its pull request. One line per item, kind first: `new`, `changed`, `update` and
`known` map to sections 1 to 4.

Three good ones:

```text
## Release note
- changed: On a new computer, Himmel's safety checks for Antigravity now run only inside Himmel projects. If you want them everywhere, you can switch them on in the installer. A computer that already has them keeps them.
- changed: If you use Antigravity with more than one account, updates used to miss the extra accounts. Now every update refreshes the safety checks in each account that already has them. You don't need to do anything. If Himmel can't read one of your Antigravity settings files, it leaves the file alone and tells you which one.
```

```text
## Release note
- new: The run page shows a live board, so you can see what is running without reloading.
```

```text
## Release note
- update: Run `himmel update` once. Your settings stay as they are.
```

A line is for the user. It names no script, no option such as `--force`, no
ticket or pull request number, and none of our own words (hook, guard, gate,
lane, chief).

A pull request that changes a file an adopter gets (see "User-visible versus
internal") needs the block, or `none, internal: <why>` under the heading, with a
reason of three words or more. The
`pr-policy-gate` check holds this for pull requests opened after it reached
`main`, and names the word and the line when a line is not plain.

## Producing and checking a release's notes

```
gh pr list --state merged --limit 2000 --search 'merged:>=<prev-tag-date>' --json number,title,body > prs.json
bash scripts/release/gen-release-notes.sh --prs prs.json --version vX.Y.Z > docs/release/vX.Y.Z-notes.md
bash scripts/release/gen-release-notes.sh --check docs/release/vX.Y.Z-notes.md
```

Edit the generated file for wording, then keep `--check` green: it fails on a
missing or reordered section, a ticket key or PR number in a user section, or
an Internal section that is not one line. The release workflow publishes
`docs/release/<tag>-notes.md` when it exists.

## Generated sections

`bash scripts/gen-changelog.sh` regenerates `CHANGELOG.md` in place;
`--check` writes nothing and exits 1 when the committed file is stale.

`[Unreleased]` holds the release note lines of every change merged since the last
tag, newest first, under the headings of sections 1 to 4. It reads them from the
merge commit's message, which carries the pull request's text. Changes without a
listed line are counted in one closing sentence. The morning report opens or
refreshes a pull request when a line is missing from the committed file.

A tagged release whose notes pass `gen-release-notes.sh --check` gets those notes
as its section. An older tag without such notes, and a repository with no tag
yet, are built from commit subjects:


- **Added** and **Fixed** hold only `feat` and `fix` commits whose scope is a
  user-facing area (config UI, Jira, Telegram, Graphify, search, himmelctl,
  update, doctor, Obsidian triage, release, setup, Codex). They are grouped
  under one `####` heading per area, alphabetical, newest first inside an area.
- Each bullet is a bold headline. When the PR's `## User summary` reached the
  commit body, its first one or two sentences follow the headline; a headline
  that fails the jargon check takes its first sentence from that summary
  instead.
- **Under the hood** counts everything else: other scopes, `chore`, `docs`,
  `test` and `refactor` commits, and any headline that still fails the jargon
  check. Areas with 20 or more changes get a line; the rest are one
  "Everything else" line.
- A subject with no scope has no area to map, so it keeps the older
  Added, Fixed and Other buckets. An unscoped `feat`, `fix` or
  non-conventional subject that fails the jargon check goes to Under the hood,
  and so does every unscoped `chore`, `docs`, `refactor`, `test`, `ci`,
  `build`, `perf` or `style` subject. A breaking one (`chore!:`) stays under
  Other unless it fails the jargon check.
- The wording of each line is bounded by the commit subject. A subject that
  states no user benefit gives a headline that states none; the `## User
  summary` is how a commit adds one.

The jargon check is deterministic and rejects a script path, a file name, a
`--flag`, a commit prefix, a ticket id, a PR number, a hook or guard name, a
hook event name such as `pre-commit` or `PreToolUse`, a
three-part hyphenated identifier, a snake_case name or an ALL_CAPS name with an underscore, a check or
slice id such as `C80`, and the vocabulary of the internal workflow (chief,
worker, dispatch, ledger and similar). It over-rejects on purpose: a rejected
bullet moves to Under the hood, never into a user section.
