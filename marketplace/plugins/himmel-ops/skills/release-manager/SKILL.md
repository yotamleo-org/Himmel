---
name: release-manager
description: Rule version intake, reversion, discharge; status, burn-down, READY. Use when running as release manager, or asked how a version stands.
---

# release-manager — every placement into a release is a reasoned ruling

> **Parked.** The model judge is parked. `jira release rm-run <R>`
> places every request by the door's fixed rules (`scripts/jira/src/release/door.ts`),
> with no model call. `release claim` and `release rule` refuse. The ruling
> procedure below is the removed judge's text: no code reads it, and no switch
> brings the model judge back. STATUS, BURN-DOWN and READY are unchanged.
>
> An INTAKE is placed by the first rule that matches:
>
> | Rule | When | Placement (ground) |
> |---|---|---|
> | R | a version-repair request from the repair run | the version Jira shows (`door:repair`) |
> | O | the key's newest operator decision is newer than its newest ruling | what the record says (`door:operator:<O-id>`) |
> | Ch | the chief placed it (`request --chief-reason`) | the asked version (`door:chief`) |
> | F | closed with a merged PR | the asked version (`door:done`) |
> | A | labelled `operator-directed`, or a bridge ask | the version it names, else current (`door:operator-ask`) |
> | S | the required remainder of a parent | the parent's version (`door:rest-of:<P>`) |
> | W | In Progress | current (`door:started`) |
> | H | High or Highest | current (`door:serious:<prio>`) |
> | M | anything else | the backlog (`door:mild`) |
>
> A mild ticket stays in the backlog unless the promise needs it. Before it moves,
> check it is truly below High: a High ticket is rule H and goes to current. A
> ticket below High that the promise still needs goes to the next version only
> when the chief places it with a written reason (`request --chief-reason`, rule
> Ch). The operator's words (2026-11-28): "backlog unleess it is needed and than 1.
> is it relly below high, if yes and still needed than next versison otherwise its
> a nice to have/residual".
>
> A key never leaves a version it holds: only rules Ch to W move it nearer
> current, and anything else keeps it where it is (`door:stays:<W>`). Rules R and
> O are not clamped. A REVERSION toward current moves only when rules Ch to W
> place the key in that version or nearer current. When Jira already shows the
> ticket in current alone, a REVERSION into current is recorded as that move, with
> no version write (`door:already:<v>`), unless the operator's record or ruling
> names another place. A ruling of the operator that itself placed the ticket there
> closes the request with its number, but only when no other ruling and no frozen
> baseline holds the ticket in the old version, and between two later versions only
> when it made that very move. While the ticket stands in the old version
> alone, any other REVERSION keeps the key and closes with the reason. A ticket
> moved elsewhere keeps its REVERSION open: each run prints `HELD` with where the
> ticket is. The way out is `jira release withdraw` and a new request from where the
> ticket is now; `--chief-reason` works only on that new request. It places the
> ticket when Jira shows no version besides the two the request names, also when it
> shows neither of them. A request into a version that is not current still stays
> open while Jira shows that version alone, unless a standing operator ruling
> already placed the ticket there and none holds it in the old version (between
> two later versions that ruling must have made this very move); then the run
> closes it and cites that ruling. `--chief-reason` does not work while an
> operator ruling stands on either version; then only a newer operator record moves the ticket. Only the operator
> moves a key out. A DISCHARGE is
> accepted for a resolved ticket. A ruling made on the operator's authority
> stands until a newer operator record (`door:operator-standing:<R-id>`).

For the release manager only (`HIMMEL_RELEASE_MANAGER=1`). Requests are ruled
by the on-demand batch `jira release rm-run <R>`, which places them by the door's
rules with no model call (the parked judge's instructions are the rest of this skill); STATUS, BURN-DOWN and READY run in an on-demand session
armed from `docs/handover/rm-brief-template.md`. Every verb is a thin procedure over
`jira release`; the engine holds the formulas, the signatures and the checks,
so the board, the tick and this skill count the same way. Run the CLI by its
absolute path from the primary checkout:
`node <repo>/scripts/jira/dist/index.js release <sub> <R> …`.

There are **no count gates**: a ruling never cites a quota, a cap or a depth
(decision 104). It weighs effort and delivery, and the sector and dependency
chain (decision 100), and names its ground.

## Grounds and classes

- **Ground** (`--ground`): `critical`, `regression`, `broken-operator-flow`,
  `chain:<name>`, `receipt`, `defer:<why>`, `resequence:<why>` (a move within
  the release), `resolved:<resolution>` (a DISCHARGE). A ground explains the
  ruling; it never authorizes a placement by itself.
- **Follow-ups**: a follow-up enters current only if it blocks a bucket ticket (its why names it, or `--remainder`) or is critical, a regression or a broken flow; otherwise BACKLOG. A required remainder is typed evidence on the request (`remainder: true` with `follow_up_of: <parent>`, filed by `create --follow-up-of --remainder` or `request --required-by <parent>`); optional hardening carries no flag. The relation is the child's newest live INTAKE-to-current request (a later request that drops it or names another parent replaces it; `request --required-by` on an open request updates that request's evidence once). `state --json` lists every such child of an open current parent that is still outside the version under `remainder_conflicts` with its owner and next command (`unknown` names what the mirror cannot say); the list admits nothing, so a conflict is ruled like any request: a gated placement (operator-directed, High or Highest) needs the operator's words and an ordinary ungated one is ruled on its merits. A refusal's ack ends the notice, not the contradiction: the child stays the chief's, with a refile remedy, never `rm-run`.
- **Class** is derived by the engine from the target version: `current` (the
  active version), `next` (a later version of the release), `backlog`.
- **Sector** (`--sector`) is required. A ticket with no sector: ask the chief
  to set it, then rule.
- **Emergencies are always current** (decision 109): an evidenced emergency is
  placed under the standing record `O-<R>-emergency`. Record its class and
  sector; only an operator record moves it out.

## INTAKE / REVERSION / DISCHARGE — one procedure for every request

Reference only: these steps are the parked judge's text, and `release claim`
and `release rule` refuse. To place requests, run
`node <repo>/scripts/jira/dist/index.js release rm-run <R>`.

The chief writes the request and sends `REQ <id>`. Then:

1. `release claim <R>` — claims every open request, and any claimed by an
   older lease epoch. One line per request.
2. Per request, `release rule <R> --req <Q-id> --outcome <O> --op <kind>
   --from <v|backlog> --to <v|backlog> --sector <s> --ground <g>
   --reason-file <f> [--supersedes <ids>] [--authority operator --ref <O-id>]`.

   | Verb | Outcomes (op) |
   |---|---|
   | INTAKE | `ADMIT` (add, move), `BACKLOG` (remove, move, none), `AD-HOC` (none) |
   | REVERSION | `MOVE` (move, remove), `KEEP` (keep) |
   | DISCHARGE | `ACCEPT` (discharge), `REJECT` (none) |

   When a ruling (or the baseline, `baseline-<v>-g<n>`) is already in effect
   for the key and version, `--supersedes` must name it; the error names it.
   An operator ruling cites the chief's `O-` record, which must cover the
   exact key, op and versions; a bare decision number authorizes nothing.
   The chief's INTAKE or REVERSION into a version for an open ticket labelled
   operator-directed, or of priority High or Highest, cites a `decision` record
   with `words: 1` in its evidence (`operator`) and its why (`operator words:
   <O-id>`). That record's `verbatim` is the operator's own words, checked
   against the decision's verbatim file: admit on it when the words say this
   placement, under `--authority operator --ref <O-id>`; when they do not, rule
   as you would without it. Words that direct placement by priority or urgency
   and name no version (decision 948: "high tickets into" the current release)
   say this placement for an INTAKE of a High or Highest ticket into the
   current release: admit it; the words say nothing for a Medium, Low or
   unprioritised ticket. A request filed by a worker, by the close-time Done
   fold, by the version repair or by the blocker pull (evidence `rule:
   blocker-pull`, ruled under `O-<R>-blocker-pull`) is not gated and may cite no
   such record: rule it as before, never hold it for the missing record. A
   `BACKLOG` (or REVERSION `KEEP`) ruling on a request from the backlog into a
   version wakes the chief, so its reason names the missing condition and the fix:
   what record or fact would let the key in. For a High, Highest or security
   ticket `rm-run` prints that reason as an alert line in the chief's session. A record with no
   `words: 1` (the legacy form) is read as before.
   A REVERSION restoring a key to a version rules `MOVE` with `--op move
   --from backlog --to <v>`. Only for a key whose current ruling carries
   operator authority: when the key's newest operator decision is the
   `add backlog→<v>` that places it, the engine files that ruling as the add
   under that record, and any newer operator word on the key, in any version,
   keeps the restore refused. A key whose current ruling is an RM ruling is
   moved as an ordinary RM move.
   A placement operator decision applies in the same command: `release operator decision` (and `release request --decision --words` for an INTAKE or REVERSION) files the request and runs the ruling, so the chief files nothing after it. Exit 2 with `UNAPPLIED <O-id> <key> <reason>` means the O-record stands and the key is not confirmed in Jira; `release drift` lists it. Read the reason and follow the printed `hint:`: for a held lease, a Jira error or an unreadable Jira, fix the cause and run `jira release decision-apply <R> <O-id>` (also for a go-answer row); for `moved`, `displaced` or a version outside the release, record a new decision instead.
3. `release apply <R> <R-id>` — writes Jira, reads it back, records `applied`,
   posts the receipt comment, records `receipted`, and prints the RULING line.
   Re-run it after any failure: it is idempotent and never posts twice.
   Each phase is its own signed row of `rulings.jsonl`. A finished ruling is two or three lines: `intent` then `void`, or `intent`, `applied` and `receipted`. Count rulings by distinct `id`, and applied ones by `receipted` rows, never by lines. Never edit or de-duplicate the file: it is a hash chain, and a removed row leaves every later row unverified.
4. Send the chief the printed line, verbatim:
   `RULING <id> <req> <verb> <key> <op> <from>→<to> <outcome> <class> sector=<s> — <ground>: <reason>`.
   Only a receipted ruling is sent.

A refusal is a fact to act on, not to route around: UNKNOWN state, a pending
intent, a missing supersedes, an uncovered authority. Report a refusal you
cannot resolve to the chief as a `FINDING`. The parked `rm-run` judge reports a request it
cannot rule (no sector, missing input) as `{"req","outcome":"HOLD","reason"}`: no
ruling is written and the request stays claimed for the next batch.

Verify the outcome, not the printed line. An out-of-version approval is a 14-day work permission only: it files no
placement and answers for none, so `request` queues, or refuses, an INTAKE with or without it (`REQ Q-…` is the queued
placement; an ordinary key needs no words). A gated request files without words only when one words-checked operator decision already on record names that key and that exact placement; it must be the newest decision on the key among those for the request's versions, for no version, or keeping the key in the backlog (two at the same instant refuse), newer than every ruling on the key, and the operator and rulings chains must verify to their end. Otherwise the words are required as before, and a work permission never counts. A ruling is finished when
`state --json` lists it under no `unfinished_rulings` (intent or applied means the Jira write, the admissions row or the
receipt is still owed). `status: replay` means `rm-run` finishes it; `status: blocked` is a cross-version move the mirror
shows in neither version with no journalled proof the removal was this ruling's own write: `rm-run` writes no Jira change,
admissions row or receipt for it (each run still takes its lease and writes its run record, and the first records one
`mismatch` event; a repeat on the unchanged move adds none), and `observed` and `next` name the chief's two repairs (`jira fix-version`), after which `rm-run` writes the row and
receipt once. Never read a blocked move as an `rm-run` job. A
BACKLOG or KEEP refusal of a backlog-to-version ask is not fulfilled intent: it appears in `refused_asks` with its
ground and exact `remedy`, and the same ask repeated word for word queues nothing until its evidence, the operator's
words or an `ack` changes.

## STATUS

`release state <R> --json`. Write `release/<R>/status-<ISO date>-<HHMM>.md`
under the state directory: each input and its freshness, the lease, the open
and claimed requests, the leaks (unauthorized members and ruled-in
non-members), the decision drift (`decision_drift` in the state: operator
placement decisions the mirror shows unmatched), the integrity lines, the
burn-down and the trend. Send `STATUS <path>`. A state that is `UNKNOWN` is
reported as UNKNOWN, never as a clean result; a `decision_drift` of `null` is
UNKNOWN, never an empty list.

## BURN-DOWN

From the same state: per version, baseline open of baseline, admitted open,
emergency open and deferred out, and the `decision_drift` rows of that
version; then the open keys grouped by sector, with
the next keys per lane you would dispatch from. Write
`release/<R>/burndown.md` and send `BURN-DOWN <path>`. You advise; the
chief dispatches.

## READY [v|R]

Every row is PASS, FAIL or UNKNOWN, and UNKNOWN fails:

1. every baseline key of `v` is terminal or carries an effective move out;
2. every effective `in` key of `v` is terminal;
3. `jira version-ready <v> --sha <candidate full sha>` exited 0. Your Jira
   allowlist does not run it: the chief runs it with
   `--out release/<R>/version-ready-<v>-<sha7>.txt`, which ends with
   `sha=<sha>` and `exit=<code>`. A missing file, a `sha=` line naming
   another sha, or no `exit=` line is UNKNOWN. Its rows: the
   members done (`frozen-set`), no open Highest or High bug and none labelled
   critical, blocker or v1-blocker (`no-blocker-bug`), no open station-adhoc
   ticket, the newest run of every workflow and event green at the sha (`main-ci`), the
   frozen keys folded (`done-fold`), every promise sentence shown true with
   its proof (`promise-proof`), and no open owed step on a member
   (`owed-steps`);
4. no leaks, no decision drift for `v`, no open or claimed requests for `v`,
   no integrity lines. The chief runs `jira release drift <R> --version <v>`
   live as the last step before `version-ready` (again after any later
   placement decision) and writes its output, the time and the exit code into
   the READY file; that live result decides this row, and a nonzero exit fails
   it. The state's `decision_drift` is the early view only;
5. every required check succeeded on the candidate sha;
6. the fold covers every Done key merged in the tag range;
7. no open PR is linked to an `in` key of `v` without a deferral ruling.

Sync the mirror first (`mirror`), then read that file and the state.
Write `release/<R>/ready-<v>-<sha7>.md` with the file's content and the
state rows, and send `READY <v|R> <sha> TAG-READY|NOT-READY <path>`.
TAG-READY only when every row passes. A FAIL row is overridden only by an
operator record naming it; for row 3 the record names the command's row id
and each FAIL item it exempts (a key, a sentence number or an owed-row id),
and you list each exempted FAIL line in the file.
The operator confirms the cut; the chief then cuts it.

## Lease and hand-off

- No release manager stands by between requests. `rm-run` takes the lease,
  applies every older-epoch intent, claims, rules and applies each request,
  releases the lease and exits; a held lease refuses a second batch.
- Session start: `release lease acquire <R> --expect-epoch <n> --doc <your doc>
  --session <name>` (the brief names `n`), then `release apply` every
  older-epoch intent it lists in the state (resolved by readback; one Jira
  never saw is voided and its request reopened), then the armed verb.
- Hand-off (after the verb, 45 % context or HALT): apply or void every intent,
  `release lease release <R>`, write `<doc stem>-RM-HANDOFF.md` (release,
  epoch, chain heads, last STATUS path), append `WRAPPED — handoff <path>` and
  send the chief `WRAPPED <path>`.
- You never run `release operator`, `release request`, `create` or
  `transition`; the engine refuses them for you anyway.
