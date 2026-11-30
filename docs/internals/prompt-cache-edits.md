# Prompt-cache edits: which edits break a running session's cache

Question (operator, decision 1805): does editing `settings.json`, a `CLAUDE.md` or a
memory file while sessions run throw away their prompt cache and cause a cost burst?
This page holds **slice 1: a read-only look at the station's own
session transcripts**. The controlled per-edit runs on a test VM (ticket Plan step 1)
are the next slice; the last section lists what they must confirm. The cache model and
the earlier audit are in [`prompt-cache.md`](prompt-cache.md).

## Method

- **Data.** Every session transcript under `~/.claude/projects` modified in the 72 hours
  to 2026-11-30 15:31 (UTC+1): 3,263 files, 180,690 assistant turns parsed (rows
  deduplicated by message id). Files are picked by modification time at scan time (a file
  last written after the scan is not read), then only turns stamped inside the 72 hours
  are counted: 178,650 of them have
  `cache_creation_input_tokens > 0`, and those are the turns in the table below. Numbers are the
  `usage` fields as written; nothing is estimated. Nothing was edited and no session was
  run: the scan read transcripts only, at low I/O priority.
- **Classes** (the thresholds of `scripts/eval/cache-probe.sh`, plus a 20,000-token
  floor on the previous read). A turn is a *rewrite*
  when its `cache_read` is under half the previous turn's, it created more than it read,
  and the previous read was at least 20,000, **and** it is not explained by a compaction
  (a `compact_boundary` row between the two turns, or the context shrank over 25 %) or by
  the idle gap reaching the session's TTL (3600 s from the session's first 1-hour write on, with earlier gaps judged at 300 s,
  else 300 s). Other classes: `first` (a session's first turn), `normal` (append growth).
- **Edit times** come from file mtimes (memory folder, user and project files), the
  primary checkout's pull log, and git commit times. A "live session" is any transcript
  with a turn inside the window; it is **not** proof the session loaded the edited file.

## Fleet totals, 72 hours

Turns in the window with `cache_creation_input_tokens > 0` (178,650):

| Class | Turns | cache_creation tokens |
|---|---|---|
| normal | 175,157 | 383,857,413 |
| first turn | 3,220 | 52,298,429 |
| rewrite (unexplained) | 59 | 19,899,827 |
| ttl expiry | 79 | 11,571,950 |
| compaction | 135 | 7,084,395 |

Unexplained rewrites are 4.2 % of all cache written, and **none falls on 2026-11-30**.
Hourly cache written on 11-30 runs 2.4 M to 16.1 M tokens, all `normal` growth (the
16.1 M hour at 02:00 is 35 sessions appending, no rewrite). The 11-30 weekly-bank rise
(42 to 46 percent in one hour) has no rewrite the detector flags in these transcripts (it can miss a partial
invalidation or a collapse that created no tokens; see Limits).

## Result 1: fleet-wide spikes (the station-transcript check)

The 59 rewriting turns sit in **three clusters** (8 + 36 + 15), each a burst of many sessions within about five
minutes (A and B also have late wakes; C has none; times UTC+1); no five-minute bucket outside them holds more
than two.

| Cluster | Onset | Rewriting turns | Tokens written | Edit-side event found |
|---|---|---|---|---|
| A | 11-27 23:21:57 to 23:23:00, and 2 late wakes at 23:30:35 and 23:33:05 | 6 in the burst plus the 2 late wakes (8 in all, 7 sessions) | 3.50 M | none found: no memory, `CLAUDE.md` or settings write; account skills/plugins sync folders last written 23:18:06 and 23:19:19 (3 min 51 s and 2 min 38 s before onset); a signed-in account or organization change row in 6 sessions at onset |
| B | 11-28 06:36:44 to 06:41:55, and 2 more late wakes at 06:56 and 07:13 | 34 in the burst (about 30 sessions, 7 of them subagents) plus the 2 late wakes (36 in all) | 10.90 M in the burst plus 1.03 M (11.93 M in all) | none found: last memory write 06:31:04; skills sync folder written 06:36:27; an account or organization change row in 20 sessions from 06:36 |
| C | 11-29 00:15:04 to 00:19:27 | 15 | 4.47 M | none found: first memory write of that night 00:20; skills sync folder written 00:14:38; an account or organization change row in 16 sessions from 00:14 |

What the rewrites have in common:

- **The static head mostly stayed warm.** Most rewriting turns still read a small head
  (7,341 to 29,693 tokens, one value per session profile; a few read 0) and wrote 35 k to
  930 k. That is consistent with a break early in the prefix (the tools block is the
  likeliest place, but these totals do not locate it) and is not a TTL expiry of the whole
  prefix or a new session; an expiry of a later part is not ruled out.
- **A signed-in account or organization change precedes it (first candidate).** A
  session writes the system row "Remote Control disconnected — signed-in claude.ai
  account or organization changed on this machine". Over the 72 hours there are **42 such
  rows in 42 sessions, all inside the three clusters, counting the minute or two before
  each onset (6 at A, 20 at B, 16 at C; C's start at 00:14, ahead of its 00:15:04 first
  rewrite) and none anywhere else**. Of the 35 of those sessions with a later turn, **31 rewrote on their
  first turn after the row** (16 within 60 s, 15 later after an idle gap), 3 kept and 1
  was a TTL expiry. 23 of the 50 unexplained main-session rewrites have the row in the 90 s
  before them; the same test on 20,000 sampled `normal` turns finds it before 22 (0.11 %); that
  baseline is unmatched, since only Remote Control sessions can write the row.
  The row exists only in sessions that had Remote Control on, so the change may have hit
  more sessions than it shows. What changed the account or organization is not shown.
- **A tool-list change also precedes some (second candidate).** In the cluster-B session
  read turn by turn (`be6b49b1`), a `deferred_tools_delta` removed the five `qmd` MCP
  tools and an `mcp_instructions_delta` removed the `qmd` server at 06:36:32, and the next
  turn (06:36:36) kept its cache after the delta was recorded (not shown to be across a
  verified tool-list change): it read 703,964 and created 1,138. The account row
  follows at 06:36:40, and the collapse (read 7,341, created 698,941) comes at 06:36:54,
  after it. That kept turn does not clear the delta: the transcript does not show whether
  its request carried the changed tool list, and the VM slice's load check settles it. The delta
  precedes the account row by 8 s and the collapse follows both; the row is written when
  the disconnect is noticed, so which change came first is not shown, and the delta may be
  a consequence of the account change.
  Across the 72 hours, 23 of the 50 main-session rewrites have a tool-list delta in the
  240 s before them, 20 with removed tool names; the base rate of a delta before an
  ordinary turn is 14.9 % (a fixed-seed random sample of 20,000 `normal` turns of main
  sessions, almost all of the deltas additions). Crossed with the account row: 11 have both,
  12 the account row only, 12 the tool delta only (9 with removals, 3 additions only), and
  15 neither.
- **Not sufficient on its own.** Of 83 removal deltas whose next turn could be judged, 70
  were followed by a kept cache and 13 by a rewrite, so a recorded removal delta does not
  by itself predict a rewrite; a removal of a tool the session never loaded may not reach
  the prefix at all.
- **Not the binary.** The Claude Code binary did not change in the window (2.1.332
  linked since 11-25).
- **The synced skills/plugins rounds line up but are not sufficient.** Clusters B and C
  begin 17 s and 26 s after the account sync wrote its manifest. The round written at
  2026-11-30 15:32:58 fell after the 15:31 cutoff: a separate scan of the last three
  hours (to 15:36) found 15 live sessions and **0** rewrites after it, over a window of
  only about three minutes: that shows none in that interval, and does not settle the
  longer lags of the clusters.

Conclusion for step 2: three real fleet-wide rewrite spikes in 72 hours, 19.9 M tokens
in the clusters, **none attributable to a `settings.json`, `CLAUDE.md` or memory edit** (cluster B follows
the 06:00 memory burst by 5.7 minutes and is confounded with it); the
best-matched **hypothesis** is a change of the signed-in account or organization on the
machine: its rows fall inside all three clusters and nowhere else (42 rows), and it is
followed by a rewrite in 31 of 35 sessions. The skills sync also precedes all three
onsets, but is not sufficient (see above); a tool-list change is
second and may be a consequence of it. Neither is a proven cause: 35 of the 50
main-session rewrites carry the account row or a tool-list delta, 15 carry neither, and
the 9 subagent rewrites were not joined. Correlated, not yet reproduced. The earlier
audit row on an account switch (`prompt-cache.md` row 11, unverified) is the claim this
would support.

## Result 2: the table of edit kinds

Each row is a natural experiment: an edit that happened while sessions were live, and the
rewrites among those sessions in the 15 to 35 minutes after it. "Live" counts every
session with a turn in the window (an upper bound on the sessions that loaded the file).

| Edit kind | Edit observed | Live sessions after | Rewrites | Reading |
|---|---|---|---|---|
| memory file (not the index) | 11-28 01:14:21, one file | 41 | 0 | no rewrite seen |
| memory file | 11-28 03:13:48, one file | 42 | 0 | no rewrite seen |
| memory files | 11-28 06:00 to 06:31, 13 files | 65, counted only to 06:36:00 | 0 until 06:36:00; cluster B starts at 06:36:44, 5.7 min after the last write | **not cleared** for the last 5.7 min: a tool-list change precedes cluster B (not shown to come from the writes), see Result 1 |
| memory files | 11-29 00:35 to 00:45, 151 files | 23 | 0 | no rewrite seen |
| memory files | 11-29 01:25 to 01:35, about 650 files | 36 | 0 | no rewrite seen |
| memory index `MEMORY.md` | 11-29 06:18:13 | 24 | 0 | no rewrite seen |
| user `CLAUDE.md` | 11-28 04:29:49 | 58 | 0 | no rewrite seen |
| user `settings.json` | 11-30 14:41:39 | 16 | 0 | no rewrite seen |
| remote (managed) settings sync | 11-30 10:59:58 | 20 | 0 | no rewrite seen |
| root `CLAUDE.md` in the primary checkout | pulls 11-30 06:54:34 and 10:50:56 | 3 and 2 (cwd = primary) | 0 | no rewrite seen, thin |
| project `.claude/settings.json` in the primary | pulls after commits 11-29 21:48 and 11-30 01:36 | 2 and 2 (cwd = primary) | 0 | no rewrite seen, thin |
| hook scripts | at least 60 primary pulls 11-30 03:58 to 15:24 | 166 across the day | 0 | no rewrite seen (indirect: hook text never enters the prompt) |
| nested `CLAUDE.md` | commit 11-29 20:21 (hooks folder) | no session shown to load it | n/a | **unmeasured** |
| local settings (`settings.local.json`) | no edit seen | n/a | n/a | **unmeasured** |
| a tool-list change mid-session (for example an MCP server dropping its tools) | clusters A, B, C | n/a (no live-session count: see the cluster table) | 59 rewriting turns in the three clusters; a tool-list change precedes 23 of the 50 main-session ones | **associated with rewrites (not reproduced)**, second candidate, see Result 1 |
| a signed-in account or organization change on the machine | clusters A, B, C | 35 sessions with a row and a later turn | 31 first-turn rewrites after the row | **associated with rewrites (not reproduced)**, first candidate, see Result 1 |

"No rewrite seen" means no turn met the detector's criteria (a read under half the
previous turn's, more created than read, a previous read of at least 20,000): a partial
invalidation that keeps at least half of the previous read, or a collapse the criteria
exclude, is not flagged (see Limits). Each memory row's window
runs from its first edit to 15 to 35 minutes after its last, cut at 06:36:00 for the
06:00 row (44 s before cluster B began); the hook-script row is one
all-day aggregate (03:58 to 15:31), not a per-edit window.

The memory rows are the strongest: four non-index memory events (about 800 file
writes, two of them single-file edits, up to 42 sessions live) with no rewrite in any window. The 06:00 burst is **confounded**, because cluster B
starts 5.7 minutes after its last write, and counts as no evidence either way. The rows resting on 2 or 3 sessions say
only that nothing was seen.

The earlier estimate of "one extra cache write of about 4 k tokens per session started
after an index edit" (`prompt-cache.md` audit row 9) is **not** re-measured here:
a new session's first turn is not separable from a normal start in these transcripts.

## Proposed cache-safe forms (named, not built)

Two events are associated with a rewrite in these data (neither shown yet to cause it).
Proposals, in the order to try:

1. **Treat a signed-in account or organization change as a fleet-wide cache event.**
   Make it only at a session boundary (a fleet pause, a compaction, a hand-over), never
   while sessions run, and batch every such change into one; first find what on the
   machine changes the account (a login, a token refresh, an account lane switch).
2. **Hold the `qmd` daemon still while sessions run.** Restart or replace it only at a
   session boundary; batch every daemon restart into one. Lower rank: the one session
   read turn by turn kept its cache on the turn after the delta, which is not shown to
   carry the changed list.
3. **Reconnect with the same tool list.** A reconnect that re-announces the identical
   tools should leave the prefix unchanged; test it before relying on it.
4. **Keep the MCP tools out of the cached prefix.** Load them through the deferred route
   only for roles that use them, so a server dropping does not move the block every
   session carries. First verify that deferral keeps both the tool definitions and the
   MCP instructions out of the shared prefix; the worked example already holds a
   `deferred_tools_delta`.

For the edit kinds where no rewrite was seen (every row above except the two events,
the 06:00 memory burst, nested `CLAUDE.md` and local settings), no cache-safe
form is proposed yet; the last three are not observed negatives and stay open until the
VM slice.

## What the VM slice must confirm

Per edit kind, one session with a verified warm cache before the edit (a probe turn that
reads the whole prefix) and the edit and the next turn inside the cache TTL, so an
expiry is ruled out as the explanation for a miss; one edit, one turn, read
`cache_read_input_tokens` and `cache_creation_input_tokens` from that turn, and prove the
session picked the edit up (a transcript event shows the reload, or a fresh marker in
the edited text reaches the turn with no file-read tool in reach, so the model cannot
have read the file itself); a turn that never loaded the edit proves nothing. Each kind at
least twice with a no-edit control between: user, project and local settings, the remote
managed-settings sync, root and
nested `CLAUDE.md`, memory index and file, a hook script (for a hook, prove out of band
that the edited hook ran; a marker put in the prompt would change the input the trial
holds constant). Plus the mechanisms found
here, in this order: (a) a signed-in account or organization change mid-session (sign in
to a different account on the guest, with a warm session across it; needs two logins);
(b) disconnect and reconnect an MCP server mid-session, first with the same tool list
as the control, then with fewer tools (the tool list alone changes), then, as a third
trial, the MCP instructions alone, so a miss is credited to the right change; (c) rewrite the synced skills manifest. `cache-probe.sh
invalidation --event` is the reader.

## Limits

- Transcripts hold the sessions that happened to be live; edit times are not controlled
  and the load of an edited file by a given session is not shown.
- Of the 50 main-session rewrites, 23 have the account row and 23 a tool-list delta,
  35 either one and 15 neither (the row counted within 90 s before the turn, the delta
  within 240 s, so "neither" means none in those windows, not that no event occurred);
  the 9 subagent rewrites were not joined. The account
  rows are the 42 transcript lines that start "Remote Control disconnected"; two other
  lines that merely quote the phrase (a subagent hand-back, a relayed message) were
  dropped.
- The detector flags a large drop in cache read (under half the previous turn's), not a
  proven full-prefix rewrite: the rewrites above kept up to 29,693 tokens of head. A
  partial invalidation that retains more than half of the read, even with a large new
  write, reads as kept, as in `prompt-cache.md` Limits.
- A turn that created nothing, or whose previous read was under 20,000 tokens, cannot be
  counted as a rewrite under this method even if its read collapsed.
- The 14.9 % base rate is over all `normal` turns of main sessions, not only turns the
  detector could have flagged (previous read at least 20,000); read it as unmatched. It
  covers mostly additions, and no removal-only baseline was computed.
- The TTL cutoff switches from 300 s to 3600 s at a session's first 1-hour write and stays
  there, so a shorter-lived part of the prefix expiring can sit among the unexplained
  rewrites.
- The scan covers 72 hours. A sync folder keeps only its last write, so a later write can
  erase an earlier mtime even inside the window: the sync times above are each folder's
  last write, read from current mtimes, not rounds recovered from retained history.
- Subagent transcripts are counted; their short names can collide in the session count.
