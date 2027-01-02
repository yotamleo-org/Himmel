# luna: your second brain

A second brain that fills itself, then connects itself. luna is a folder
of plain markdown notes on your disk, kept in git and readable in
Obsidian. Your agents write notes into it and search it.

- **Decisions outlive the session.** What was decided, and why, stays
  findable long after the session that decided it has ended.
- **Less explaining twice.** An agent can start from your notes instead of
  asking you again or rediscovering it with a dozen searches.
- **Yours, in plain files.** Markdown in git, on your disk. No tool
  holds it.

## Fill your vault, then find things in it

luna runs one loop: capture, ingest, link, recall.

1. **Capture.** Once a project is
   [connected to your vault](../setup/install.md#a-notes-vault-for-this-project-optional),
   each of its sessions gets a note, whichever agent did the work: what it
   did, what it decided, what comes next. In T3 Code, and for Codex, Gemini
   and Grok Build in a terminal,
   [a job](end-session-wiki.md#sessions-in-t3-code-and-in-a-terminal) writes
   it; for Claude Code in a terminal the
   [end-session hook](end-session-wiki.md) does. You do nothing. To
   add the sessions you ran before luna, run `/luna-backfill --dry-run`
   to see how many there are, then `/luna-backfill`. A backfill can
   cost many tokens, so run a large one in batches.
2. **Ingest.** `/luna-ingest <github-url>` saves a GitHub repo or
   issue as a structured note. Add `--dry-run` to see the note before it is
   written. Pages you clip in the browser or send from Telegram land in
   the inbox, and the [clip pipeline](compounding.md) files them as
   notes too.
3. **Link.** Once the [clip pipeline](compounding.md) is scheduled,
   triage adds related notes to each new clip, and synthesis writes pages
   about themes that repeat across clips. The vault-lint skill reports
   notes that no other note links to and links that point nowhere. It
   changes no note.
4. **Recall.** qmd searches the vault by words and by meaning, and
   re-indexes it every day. Claude Code calls it as a tool; any other agent
   can run it as a command.

## What a note holds, and how to keep a session out

A session note says what the session did, what it decided, which files it
touched and what comes next. It is scanned for secrets before it is written. A
model rewrites it only when your shell is set up for
[paid API calls](end-session-wiki.md#crystallization-llm-upgrade).

- **Choose the vault.** Each project can have its own:
  [A notes vault for this project](../setup/install.md#a-notes-vault-for-this-project-optional).
- **No notes for one project.** Write `{"enabled": false}` into
  `.claude/end-session-wiki.json` in the project.
- **No note for one session.** Start it with `CLAUDE_END_SESSION_WIKI=0 claude`
  in a terminal.
- **No notes at all.** Write `CLAUDE_END_SESSION_WIKI=0` into
  `~/.himmel/himmel.conf`. Notes that are already there stay.
- **No note appeared?** [What to look at](../troubleshooting.md#no-session-note-appears).

Every switch is in [End-session notes in detail](end-session-wiki.md).

## See how your notes connect

<img src="star-map.svg" alt="A star map of a 50-note sample vault: five named clusters (Release, CI, Accounts, User profile, Search) joined in a chain by linking notes" width="100%">

The star map of a 50-note sample vault. Each dot is a note and each line
a link between two notes.
Notes that link to each other a lot form one coloured cluster, and the
five clusters with a map note carry its name: Release, CI, Accounts,
User profile and Search. Two smaller clusters have no map note yet. The
single dot in the lower left is a note with no links yet.

## Ask your notes a question

```bash
qmd query "what did we decide about caching the user profile?" -c luna
```

`-c luna` limits the search to the vault. On the sample vault it
returns five notes, best first:

1. Decision: 5-minute profile cache (100 %)
2. PR 212: clear the cache on rename (62 %)
3. Session: stale name after rename (54 %)
4. Map: User profile (50 %)
5. Lesson: clear a cache where the data is written (49 %)

The session note never says "cache": qmd found it by its meaning, a
name that stayed on the page after a rename. Each result comes with its
path and the lines that matched; `qmd get <file>` opens the whole note.
You rarely type this yourself, because an agent can run the same search when
it needs your notes.

## Where luna works

Pick the `luna` profile when you [install himmel](../setup/install.md).
It adds the vault folders, the session-note hook and the qmd index to
your project. The scheduled jobs run only from a himmel clone today: the
clip pipeline with its vault-lint run, and the re-index. Bringing them to
your project is planned.

The vault archive has two halves: `40-Archive/personal/` holds station,
hardware and life records, and `40-Archive/himmel/` holds himmel project
records.

## For maintainers

### himmel/docs/luna/

Reference docs for himmel features that touch the Luna Obsidian vault.

Per the docs-placement rule in `CLAUDE.md` (reference docs go in the
owning repo's `docs/`; vault content stays in luna): user-facing
reference docs (guides, runbooks, architecture) for luna-touching
features in this repo live here. Personal-state work artifacts
(handovers, decision logs, journal entries) live in `<state-repo>`.

The star map, `site/public/luna/star-map.svg`, is drawn from a sample
vault of invented notes, never a real one. It ships with the docs site
only, so this file on GitHub shows its alt text and the caption.
`scripts/docs/test-luna-page.sh` checks every command on
this page against its skill's frontmatter and `qmd --help`.

### Contents

- [`end-session-wiki.md`](end-session-wiki.md): who writes a
  session note, every switch, and how the vault is chosen.
- [`end-session-wiki-schema.md`](end-session-wiki-schema.md):
  on-disk schema for session notes the hook writes.
- [`compounding.md`](compounding.md): what fills the vault by itself and
  what you start: the clip pipeline, old sessions, the agent's memory.
- [`pr-lane-guard.md`](pr-lane-guard.md): the luna PR-lane isolation
  guard and its `SKIP=pr-lane-isolation` bypass.

### Keeping noisy folders out of search

`scripts/luna/luna-index-hygiene.sh --ignores-only` adds search-ignore
lines for `sessions/**`, `handovers/**/archive/**`,
`handovers/**/verdicts/**` and `handovers/**/*critic*-r{1,2,3,4,5,6,7,8,9}*.md` (the
review rounds of a design) to the luna
collection's ignore list. It is a station choice, not the install
default. It adds only the lines that are missing, leaves the ones you
have in place, prints each line it adds, and never touches the
collection's membership settings. Without `--apply` it only previews;
`--apply` writes, and for the `luna` collection it needs the QMD
maintenance fence like any other write. The script refuses your live qmd
config unless `LUNA_HYGIENE_LIVE=1` is set. Edit the `IGNORES_ONLY_PATTERNS` list at
the top of the script to change the four patterns.

### Where things go

| Artifact | Lives in |
|---|---|
| Luna-touching reference docs for himmel | `himmel/docs/luna/` (here) |
| Luna repo's own reference docs | `luna/docs/` |
| Vault-template reference docs (OSS-bootstrap-ready) | `himmel/templates/luna-second-brain/docs/` |
| Plugin specs | `marketplace/plugins/<plugin>/README.md` |
| Handovers / work logs / decision journals | `<state-repo>/handovers/<USER_SLUG>/<repo-bucket>/` |
| Luna vault content (clips, human notes) | luna vault itself (unchanged) |
