# Chief section — Live state entry format and optional fields

Read on demand from `chief-template.md` `## Live state`. Moved verbatim from the template, whose two-line preamble points here.

> **Authority-bearing state — not a summary.** Per-worker RETASK nonces, lock
> release tokens, the held queue and the last GO live HERE, on disk, not only
> in this context window: `SessionStart:compact` re-injects
> exactly this section after an autocompact (when it and `## Compact instructions` together are over 9,000 bytes, it names the lines to read instead), and `<kit>/tick.sh` flags
> `livestate=DRIFT:<worker>[,…]` when it disagrees with the worker locks actually
> held (and `livestate=MALFORMED:<worker>[,…]` for a malformed entry, below). Update this section on every dispatch, ruling, wrap and GO — not only
> at handover; `chief.sh next` seeds its `workers:` block, `queue:`, `last GO:` and
> `acked:` into the successor's own Live state (the HANDOFF holds only
> the pointer `Live state: seeded into <successor doc>`, never a nonce), so a
> stale line here is a stale line there too, and the successor's
> `action-zero.sh --render-workers` keeps the seeded nonces. **Only the open workers
> and the last GO are seeded:** a `workers:` span whose label is no longer in the fleet
> manifest (`fleet-manifest.sh remove` at the wrap), the shift prose on that line
> and the `prior …` chain after the first GO stay behind. `next` appends them
> byte for byte, under a dated header, to `specs/history/chief-live-state-<your doc stem>.md`
> in the successor's bucket (earlier content in that file stays) and the HANDOFF names
> it (a HANDOFF that already existed is left unchanged and may not: the path is always
> `<successor bucket>/specs/history/chief-live-state-<predecessor doc stem>.md`). The `workers:` block
> is seeded whole in three cases: no readable manifest, a manifest row with no label, or a block
> holding no worker span. If the history write fails, `workers:` and `last GO:` are both seeded
> whole (a warning names the file). `last GO:` is otherwise always cut to the last GO. A malformed span of an open
> worker is kept, so the tick reads MALFORMED. Every `pool-disposition:` line of the Live state is seeded after
`workers:`, wherever it sat, except one whose key is Done or whose `wake=pr:<n>` PR is merged or `wake=done:<KEY>`
key is Done: `next` names each on stderr and appends it to the same history file (an unreadable Jira mirror or
merged-PR list, or a failed history write, keeps the line). A line whose every
> target is gone (each PR it names closed or merged, each project key Done) counts as unresolved until it is rewritten, unless the
> ticket is owned, held or blocked, and a dated PR fact written in a line is a target. A line whose open
> parent ticket merged a slice since the line was written (after its `@<sha>` or its newest `(<LL> <MM-DD>)`
> stamp) counts as unresolved `changed` the same way (`pool-changed=`): re-read it and add a timed stamp,
> `(<LL> <MM-DD> <HH:MM>Z re-read)`, dropping any `@<sha>` the line carries. A timed stamp never expires;
> an `@<sha>` starts the `TICK_POOL_MAX_MERGES` (30-merge) expiry, so a line cleared with one reads stale
> again within hours whatever its parent does. Keep your own Live
> state that lean: the tick prints `ACTION livestate-over-budget=<bytes>/<limit>`
> past `LIVESTATE_BUDGET_BYTES` (default 12000). A per-worker detail line
> past the `workers:` block is not seeded: put what the successor needs in the
> HANDOFF's judgement notes. A worker's nonce is
> updated **only after** that worker's quote-back (of the fresh nonce, when one
> was issued): until then the line still names the predecessor's. A relay may hand out no fresh token,
> so a worker can stay on the predecessor's nonce for good and be fully
> authenticated; the tick tells that apart from a worker that never accepted
> (`nonces=RELAYED:<worker>` needs the worker's own `SUCCESSION accepted` bullet,
> else `UNCONFIRMED:<worker>`). `chief.sh next` gives a live worker with no span, or a well-formed
> `NONCE-UNKNOWN` span, the nonce `@record` when `worker-token.sh gen <doc>` reads `state=ok`: its token
> lives in the token record, and `go-batch.sh`, `auto-go.sh` and `relay-batch.sh` read it from there
> (`worker-token.sh current <doc>`). `@record` is no token and never quoted. A worker with no usable record
> gets its brief's RETASK token instead (only a worker whose doc records no `SUCCESSION accepted`);
> any other span is never replaced.
>
> **A held PR names a trigger and a resume doc.** A HELD entry is a `|` segment of the `queue:`
> line, before any `||`, that holds the word `HELD` or `HOLD`, its PR (`#<n>`) or ticket key, one
> trigger and the resume doc: `#5699 HELD wake=pr:5700 resume=/abs/N1-RESUME.md`. The trigger is
> `wake=pr:<n>` (PR `<n>` merged or closed), `wake=done:<KEY>` (the ticket Done in the Jira mirror) or
> `wake=file:<absolute path>` (a decision file present). Only such an entry owns its PR:
> `orphan-pr-check.sh` and the tick's `unowned-prs=` read a HELD entry with no trigger or no
> resume doc as unowned. An entry holds only the PRs and keys written before its hold word: a blocker
> named after it (`#5699 HELD waits on 5700 ...`) or in a `wake=`/`resume=` token stays unowned. Until the trigger fires the
> entry is quiet; once it fires the tick lists it in `relaunch=` and the waiter wakes
> `WAKE relaunch-owed <PR> <resume doc>`. `chief.sh next` drops such an entry once its PR is merged or
> closed. A HELD entry without a trigger and a resume doc, and any segment with no hold word, is seeded as before.
>
> **Every nonce and lock token is a single backtick span, one per worker, with no
> trailing punctuation inside or directly after the span** — bare
> token-shaped text stalls the vault's gitleaks pre-commit scanners. Format:
> `` `<worker>:<nonce>:<lock-token>:<pid>` ``. Anything comparing these values
> strips backticks before comparing.
>
> **`<worker>` is the worker's label, `N<k>`** (`N191` for
> `<KEY>-N191-scorecard-discovery-…`) — the same label
> `tick.sh` prints in `workers=`. A label may contain letters, digits, `_`, `.`
> and `-`, so a full doc stem also parses.
>
> **Prose is permitted on the `workers:` line, and the tick reads it as prose**. Only a backtick span of exactly four non-empty colon-separated
> fields under a label is an entry. A span with whitespace, no colon, or a first
> field that is not a worker label (`` `workers:` ``, `` `procs:2` ``,
> `` `livestate=DRIFT:N192` ``, `` `N191` ``) is ignored, so a note may quote
> tick fields and name workers freely. **A span that looks like an entry but is not
> one** — a label (`N<k>` or a worker doc stem) with a colon and not four non-empty
> fields (`` `N191:<nonce>:<lock-token>` ``, a trailing or doubled colon) — is
> never dropped: the tick reads `livestate=MALFORMED:<label>[,…]` (by label
> only; the span carries a nonce and a lock token), and any real drift on the
> same line follows as `;DRIFT:<worker>[,…]`. Fix the span, or if it was meant as
> prose, drop the colon. A label that is neither `N<k>` nor a worker doc stem is
> treated as prose even when malformed, so a truncated entry under such a label
> reads as absent (`DRIFT`) rather than `MALFORMED`.
>
> **Write the `workers:` line by script, not by hand:** `action-zero.sh --render-workers`
> renders only before the chief takes its own lock (ACTION ZERO); a chief that
> already holds its lock re-renders with `live-state.sh <this doc>`. Either rebuilds
> it from the fleet manifest, with lock tokens read from the held locks and the
> nonces kept.
>
> **The `workers:` block may wrap**. The tick reads the whole block:
> every line that starts with `workers:`, plus the lines wrapped directly under it,
> up to the first blank line or the next `field:` line (`queue:`, `last GO:`,
> `acked:` — any line starting with a word and a colon) or the first list-marker
> line (`- `, `* `, `+ `, `1. `, or a line starting `>` or `#`). A span anywhere
> in that block is an entry, judged exactly as above. **A span past the block's
> end is not an entry** — a per-worker detail bullet may quote a span freely — so a
> held worker named only there reads `DRIFT`. Put every worker's span in the block;
> **the blank line before the per-worker detail is load-bearing**: a wrapped line
> never starts with a list marker, so a marker ends the block, but prose
> written straight under `workers:` without one is read as part of it.
> `board:` is a legacy line no chief turn writes any more (the board is the config UI Chief board page);
> `chief.sh next` still carries it to your successor with the rest of this section.
> `tracker:` is the roadmap-tracker page's local path; `none` (the
> default) turns the tick's `tracker=` field off (`skip`), and `chief.sh next`
> carries the path too. An optional `tracker-plan: <dir>` line overrides the plan
> directory (default `<handover bucket>/specs/plan/<project key>-3882`).
> `epics: <KEY>=<total>[, <KEY>=<total>]` (the total is yours; the board counts
> merged PRs citing `[<KEY>]`) and `decisions: <first?>; <second?>` (open
> operator decisions) are optional and render on the board; `none` shows none.
> `versions: <v>[, <v>]` (e.g. `v1.0.0, v1.0.1`; omit the line for none) adds one
> `Release <v>` panel per Jira fixVersion: done/total (Done, Closed and Resolved
> count as done) plus the open tickets labelled `v1-blocker`. It costs one Jira CLI
> call per version per render; a failing or missing CLI reads `unavailable` and the
> render still succeeds. The counts fold into `board.mjs --changed`, not into the
> tick's `board=` (tick.sh never sees Jira).
> `release: <R>` (a declared release, `chief-sections/release-manager.md`) adds
> a `Release manager <R>` panel from one `jira release state <R> --json` call: M4
> burn-down per version, the leaks and the M1 trend for the last 7 days; a failing
> CLI reads `unavailable`. `new` and `next` seed a missing release line from the
> unique declaration in the primary repo's canonical release root, not `--bucket`;
> an explicit line (including `release: none`) wins. With multiple declarations,
> choose a release explicitly. The tick reports `rm-queue=off` for declared but
> unusable wiring/state; an unreadable doc or explicit none still elides it.
> `rm: <session> <doc> epoch=<n>` names the live RM.
> `focus-version: <v>|auto|none` picks the FOCUS tracker page's version
> (`chief-sections/board-tracker.md`): `auto`, or no line beside `release: <R>`,
> follows R's current version.
> `chief.sh next` copies `epics:`, `decisions:`, `priority:`, `versions:`,
> `tracker-plan:`, `release:`, `rm:`, `focus-version:` and `focus-plan:` verbatim into the successor's own Live state. It refuses to
> hand over when your `decisions:` or `priority:` line is missing or a
> placeholder while your predecessor's was real (`decisions:` also when shorter),
> unless a Results bullet carries `DECISIONS-DROP: <reason>` or
> `PRIORITY-DROP: <reason>` (or `PRIORITY-PRUNE: <keys>`).
> **Prune closed keys** (tick prints `pool-closed=<closed>/<total>` when the Jira mirror
> reads any key on your `priority:` line closed): `bash scripts/handover/chief-kit/priority-prune.sh --doc <your doc>`
> prints the line without them, the rest in order; with an operator OK run it with
> `--apply` and log `PRIORITY-PRUNE: <the dropped keys it names>` in Results. The script and
> `next-dispatchable.sh` read this line by the same rules: change them together.
> **Bound `decisions:`** (tick prints `ACTION decisions-over-budget=<bytes>/<limit>`
> past `DECISIONS_BUDGET_BYTES`, default 4000, and `ACTION handoff-over-budget` when
> your HANDOFF is past `HANDOFF_BUDGET_BYTES`, default 6000): copy each superseded
> `(N) …` ruling **verbatim**, number included, into
> `specs/decisions/chief-decisions-<date>.md` in the bucket, then keep only the
> active rulings plus that path on the line, e.g. `decisions:
> specs/decisions/chief-decisions-2026-10-20.md holds #1-#60; active: (61) …`.
> `next` accepts the shorter line only when it names at least one decisions file
> and every numbered entry of your predecessor's line, and of any decisions file
> that line names, is found verbatim in your line or the files it names; a missing
> file, a changed word or words appended to an entry read `DECISIONS-DROP`. Once your predecessor's line names
> a decisions file, `next` runs this check whatever your line's length. An entry
> runs from its `(N) ` to the next `(N) ` or the end of its line, so a heading in a
> decisions file is fine; text before the first `(N) ` is not checked, so number
> every ruling. Name every older decisions file on the line, or copy its entries
> into today's.
> The chief board's `Open operator decisions` panel reads the `(N) ` entries
> of every decisions file the line names, plus any written on the line itself.
>
> **One-time migration to the decisions file.** The first chief that hands
> over after `next` started seeding, if its `decisions:` line
> still carries the rulings inline:
>
> 1. Append each numbered ruling verbatim, number included, to the bucket's
>    `specs/decisions/chief-decisions-<date>.md`, one
>    `append-results.sh <that file> "(N) <ruling>"` per ruling (a new file
>    needs its `## Results` heading line first; the script refuses without one).
> 2. Set the line to `decisions: specs/decisions/chief-decisions-<date>.md
>    (latest #<n>)`, `<n>` the highest number, naming any older decisions file
>    too.
> 3. Run `chief.sh next` as usual: the check above finds every predecessor
>    entry in the file and passes the shorter line with no `DECISIONS-DROP`.
>
> **Rulings in force.** Before you write any decision file, take its number with
> `bash <kit>/rulings-in-force.sh next-id --bucket <bucket>`, never by hand, so two
> sessions never take one number. When you record a numbered ruling, and when one is superseded or done, also run
> `rulings-in-force.sh record --bucket <bucket> --id <N> --status <in-force|superseded-by <M>|done>`
> (the first row of a ruling also takes `--date`, a one-line `--line` and `--path` to its
> verbatim file). A ruling retires an earlier one only through its `replaces` field
> (`record --id <M> --replaces <N>`) or a `superseded-by <M>` status, never through its wording.
> A one-ticket approval takes no number: `rulings-in-force.sh dispose new --bucket <bucket>
> --key <KEY> --label <label> --words-file <file>` writes its file and prints its ref, and
> `dispose --bucket <bucket> --ref <ref> --line <one line>` records it and posts it on the
> ticket. When a number is still owed, see the station standing rule on one-ticket approvals
> (decision 1605, `specs/standing-rules.md`). `find --bucket <bucket> --ticket <KEY>` prints
> what binds a ticket. `next` renders the rules in force as one index of at most 40 lines at
> the top of the successor's `## Current direction`. Its head counts the done, the superseded,
> the dispositions (`find --ticket`) and the `<O> rules older than <d> days or past the line cap
> (find)`. Then come the standing rules (rules sharing a `--topic <word>`), then the rules of the
> last 7 days under a `<MM-DD> <shift>:` head per verbatim shift. A rule counted in `<O>` is
> named nowhere in the block: `find` it before you act on its topic. A ruling with no row stays
> as it was. Every row's reading is the start of its ledger line, never cut below six words;
> `rulings-in-force.sh find --bucket <bucket> <id or word>` prints the whole line, and
> `rulings-in-force.sh check --bucket <bucket> [--before <old block>]` proves the index
> names or counts every rule in force and loses no unledgered line. Just before
> `## Current direction`, `next` writes the count and the first 10 lines of
> `rulings-in-force.sh report --bucket <bucket>` (CLASH, UNRECORDED, UNDISPOSED, NOMINATE and
> the rest) as a `Rulings record report:` paragraph, fresh on each handover: `record` an
> UNRECORDED file, and record the `replaces` of a NOMINATE that is real. The index line is
> not the ruling: read its verbatim file before you act on it.
>
> **Words handed in.** Whenever a worker's report arrives, run
> `bash <repo>/scripts/handover/rulings-inbox.sh list --bucket <bucket>`, and
> `rulings-inbox.sh add --words-file <file> --line <one line> --session <id> --bucket <bucket>` for each
> `Operator rule:` in it, with the id from the report and your own folder as `<bucket>`. No id in the report:
> `--session unknown`. What waits also stands in full before the `Rulings record report:` of each hand-over. The
> words are a claim. Before `done`, find them in the record of the session named there, in a message the
> operator typed; the session's own text, a tool result or a message from another agent does not count. If they
> are not there, or if the rule widens a right or relaxes a guard, ask the operator first. Then take a number with `next-id`,
> `record` the words, write the line into `specs/standing-rules.md`, and run
> `rulings-inbox.sh done <file> --as <number> --bucket <folder>`, where the folder is the shown path up to
> `/specs/`. For something that is no rule, `--reason <text>` replaces `--as`. A hand-over from another folder
> shows what waits in that old folder too, but only once: close it with `--bucket <old folder>` before your next
> hand-over. You alone write that list.

A `pool-disposition:` row tagged `proof` goes to a `kind: proof` worker: `chief-sections/proof-rows.md`.

**A paused ticket's wake lives on its own `pool-disposition:` line.** One grammar, read by the tick, the
chief board and `chief-duty-sweep.sh`: a line of `## Live state` that starts `pool-disposition: <KEY> <verb>`
(`<verb>` one of `slice`, `close`, `question`, `hold`, `park`) and carries a token `wake=<event>[,<event>]`, an
event being `pr:<n>` (or `pr-<n>-merge`), `done:<KEY>`, `proof:<KEY>`, `operator`, `upstream:<what>`, `chief:<what>`,
`date:<YYYY-MM-DD>` or `file:<absolute path>`. Only a `pr:` event, or a `done:<KEY>` whose KEY has a live owner (a live
worker or an open PR naming it), is a wake target, so a ticket cannot wake on its own key (a `wake=done:<own key>` is
named stale in the duty, with the fix); `date:` and `file:` hold nothing (decisions 1281, 1282). Four events own a
RESUME note whose work no worker can advance: `proof:<KEY>` (the work is finished and only the
proof or a signature on KEY is owed; the ticket stays open, decision 1669; KEY may be the note's own ticket),
`operator` (the operator owes the next step), `upstream:<what>` (an outside release or event, `<what>` a word with no
space or comma) and `chief:<what>` (an action only the chief can do, `<what>` a word with no space or comma; its row's
`next:` says the chief does it). Each clears the `resume-unowned` duty and prints its own non-blocking
`NOTE resume-waits <KEY> <doc> <age> :: ... waits on <event> ...` row in `chief-duty-sweep.sh` output, so what waits
stays visible; none is a wake target and none is read from Jira (shape only). Prose on the `queue:` line is never read as a wake. An open RESUME doc
(an `open-resume-notes.sh` NOTE row) whose ticket has no live worker, no open PR and no such line is a
`DUTY resume-unowned <KEY> <doc> <age>`, and a `wake=done:<label>` that names a worker label instead of a ticket key
is named in that duty: stale when no fleet manifest holds the label. `chief.sh next` refuses with exit 13 while any
such duty is open and names each key; relaunch it, or write
`pool-disposition: <KEY> hold <what it waits on> wake=pr:<n>|done:<KEY>|proof:<KEY>|operator|upstream:<what>|chief:<what>`, then retry.

A per-version ruling outlives its chief in the readiness record. Write it with `scripts/handover/chief-kit/readiness.sh append <version> <KEY> a|b|c|d --evidence <text> [--blocker <KEY or decision>]` and read it with `readiness.sh read <version>`; rows land in `release/<version>/readiness.jsonl`. `tick.sh --pool-dispositions --doc` reads the record: the tick carries `blocked=<n> chief-sign=<n>[:<age>] rows-stale=<n>` after `chief-owed=`, and a live c or d row counts its key as disposed, except an invalid line, a held key, and a key carrying a CLOSE-OR-DISPATCH drift row whose readiness row names a bare decision number: those stay unresolved.
