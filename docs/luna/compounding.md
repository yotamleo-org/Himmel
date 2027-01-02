# How notes build on each other

Three things fill a vault: a note for each session, the clips you save, and what
your agent keeps in its own memory. This page says what happens by itself, what
you start, and how to bring in old sessions. What luna is stands in
[luna: your second brain](README.md).

## What comes in by itself, and what does not

A session note is a **summary**. It does not hold every finding of the session:
those reach the vault only when you ask for it.

| How | What | Who starts it |
|---|---|---|
| By itself | a note for each session, in `sessions/` ([details](end-session-wiki.md)) | nobody, once a vault is connected |
| On a schedule | clips become notes, and a weekly look at the vault's health | `/pipeline-cadence arm`, once |
| By hand | a finding or a decision of a conversation | ask the agent to file it by the rules in the vault's `_CLAUDE.md` |
| By hand | a GitHub repo, issue or pull request | `/luna-ingest <url>` |
| By hand | a message, link or forward from Telegram | `/telegram-clip` |
| By hand | research that names its sources | `/notebooklm` |
| By hand | sessions from before the vault | `/luna-backfill` |
| By hand | the agent's own memory | [the pass below](#a-second-loop-auto-memory--vault) |

## The clip pipeline

It reads `Clippings/` only, never `sessions/`. Each step can run again without
harm.

| Step | What it does | Command |
|---|---|---|
| Triage | sums up and tags each clip, puts its tasks into the daily note, and names clips worth a note of their own | `/triage-clips` |
| Synthesize | looks for themes across clips and writes proposals to `Clippings/_synthesis/`. It never changes the order of the vault | `/synthesize-clips` |
| Archive | moves finished clips to `Clippings/_done/<YYYY-MM>/` and repairs the links to them | `/archive-clips` |

`/pipeline-cadence arm` puts these into your computer's scheduler: a look for new
clips without a model, then harvest and triage, synthesize and archive, and the
health run. Each job that calls a model names a cheap one of its own, so it
never uses your default. `/pipeline-cadence arm --dry-run` shows the jobs first, and
`/pipeline-cadence status` shows when each ran last.

## Seed your vault with historical sessions

`/luna-backfill` writes a note for each Claude Code session from before the
vault, in the same form, with `source: claude-backfill`.

1. `/luna-backfill --dry-run` counts the sessions of this project.
2. `/luna-backfill` writes the notes. `--all` takes every project.
3. To find them at once, run `qmd update` and `qmd embed`. To link them, run
   `scripts/sessions-reindex.sh`.

It uses no model. Only `--reheal` and `--recrystallize` do, one call for each note:
count with `--dry-run` first. `--limit` caps `--recrystallize` only. All flags:
[`/luna-backfill`](../../.claude/commands/luna-backfill.md).

## A second loop: auto-memory → vault

Claude Code keeps a memory for each project, in
`~/.claude/projects/<project-slug>/memory/`: an index, `MEMORY.md`, that is loaded
into every session, and one file for each fact. It grows by itself. An index that
is too long costs tokens every time, and in the end nobody reads it. So move the
lasting part out when it nears its limit:

1. **Pick** what stays useful from each file, such as a trap or a decision. Leave
   out states, dates and pull request numbers. Work that is still open gets a
   ticket or a file first.
2. **Put it where it is found.** What is true only for you goes into a note under
   `30-Resources/Tech/` in the vault. What is true for everybody who uses himmel
   goes into himmel's docs through a pull request. The skill
   `himmel-ops:memory-compound` has the whole table.
3. **Shorten the index** to one line that points there.

Keep this order: first the note, then `qmd update` and `qmd embed`, then look
whether the search finds it, and only then delete the old file. So nothing is
lost. This is work by hand, because somebody has to judge what lasts.
