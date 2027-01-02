# Send the operator a file on Telegram

Specs and plans to approve go as HTML (Markdown is hard to read on a phone); any other
file (report, log, PDF, image) up to 50 MB goes as it is.

**A text reply is short.** The operator reads `chief-route.ts reply` on a phone: one idea per message,
plain words, the ask on its own last line. Several short replies beat one long one. A reply over 3000
characters is never cut: it goes as several messages in order, each opening `(1/3)`, `(2/3)`, `(3/3)`,
split at a paragraph, then a line, then a sentence break. Needing the split usually means the reply is
too long: say less, or send the detail as a file.

**A report of an action says the action.** A reply that reports something you ran says it in plain
words first, then `Ran:` and the command as plain text, cut at 120 characters, with no secret, no
backtick and no `$`. Example: `Stopped the stale waiter (pid 4242). Ran: stopped pid 4242 with TERM`. The command's
words raise the chance the classifier refuses the reply; the approval card then shows a `Does:` line
that reads the reply, so the operator can tell what it only sends; that line fits the whole reading, its routing words included, to 100
escaped characters and ends `…` when it is cut, while the 120-character cut above is the reported command's. A command a PreToolUse guard
refuses is written in words after `Ran:` (a forced kill by signal number reads `stop with signal
KILL on 4242`): a reply that holds such a shape is denied by the destructive-command guard before
the classifier runs, makes no card, and is rewritten in words and sent again. `guard-chief-kill.sh` refuses the
word `kill` anywhere in a chief's Bash command, a reply argument included, so write the action in words without it.

**A mixed answer is read back before you act on it.** When an operator reply opens with yes or no but
then argues the other way ("Yes we should verify as part of completion of the work", meant as no), or
carries a `?`, the `WAKE telegram` block prints a `READ-BACK-OWED rb=<n> ask=<id> reply="…"` line right
after it (`reply-readback.sh`, run by `inbox-follow.sh`). Do not sign, GO or record a ruling on that
ask yet. Send one line that says how you read it ("I read that as no: the rule stays High bugs
only — right?") with `chief-route.ts reply`, then record the operator's answer with the command the
line prints: `bash scripts/handover/chief-kit/reply-readback.sh confirm <inbox> <n> --words "<their
words>"`. `reply-readback.sh open <inbox>` lists what is still owed; `check <inbox>` exits 3 while any
mark is open. `rulings-in-force.sh record` runs `reply-readback.sh gate` and exits 3 the same way, on
the inbox named by `--inbox`, else `HIMMEL_CHIEF_INBOX`, else `consoles/$CHIEF_NAME.md` in the bridge root.

Read on demand from `chief-template.md` step 11 (Telegram inbox). Run from the repo root:

```
bun scripts/telegram/chief-route.ts send-file <chat_id> <path> ["<caption>"]
```

- A `.md` or `.markdown` path is rendered to a standalone HTML page first (raw HTML in the
  source is shown as text; the page blocks scripts).
- The file is COPIED into `<bridge root>/outgoing/<id>/` and one `document_path` line is
  queued in the chat's outbox; the poller uploads it with `sendDocument`. The poller ships
  only a regular, non-symlink file whose real path is inside `outgoing/`, so a path elsewhere
  is refused and the chat is told. A group session's outbox never sends a file.
- A missing path, a directory or a file over 50 MB is refused with a clear error and a
  non-zero exit; nothing is queued.
- **A spec or plan page is checked before it queues (a sign ask; see "Read send and sign ask" below)**. A file under
  `specs/{design,designs,spec,plan,plans}/` or `specs/HIMMEL-<n>/`, or one a plan critic file names, is a
  signature page. It is refused, naming the verdict file and queueing nothing, unless its highest-round
  `<spec>.critic-spec-r<n>.md` AND `<spec>.critic-plan-r<n>.md` each end in `SPEC CLEAN` / `PLAN CLEAN`
  and carry a `CONTENT-SHA256 <sha> <relative path>` line whose file still hashes to that sha (a spec or
  plan edited after the critic read it fails). The plan critic may sit beside the spec, or beside the plan
  as `<same name>.critic-plan-r<n>.md` in a `plan`/`plans` folder of the same `specs/` root (the higher
  round wins; the same round in two folders needs both clean); the latest plan critic of ANY spec that
  seals the page must also be clean, or the send is refused naming it; a plan in `plans/` that has a same-named spec in a
  `design`/`designs`/`spec` folder with spec critic files is governed by that spec. A `<stem>.html`
  sign page beside a `<stem>.md` is governed by the `.md`'s critics first: it goes only when the `.md`'s
  latest spec critic is clean and also sealed that `.html`. A companion page `<stem>.<suffix>.html` (an
  executive brief or another summary) beside a `<stem>.md` and with no critic file of its own is governed by
  the `.md`'s seal, clean or capped as above, and needs one more record: its latest page critic
  `<page>.critic-page-r<n>.md` beside it ends `PAGE CLEAN` and seals the page's exact bytes. Seal it with
  `critic-seal.sh <page>.critic-page-r<n>.md <page> <sha256 the critic quoted>`; a page seal adds no
  ledger row. The refusal names which record is missing, the parent's seal or the page critic, and the
  caption adds `PAGE CLEAN r<n>`. A folder that cannot be listed refuses the
  send, naming the folder. The latest critic file of each kind, clean or not, must also pass
  `bun scripts/telegram/chief-route.ts ledger-verify <verdict file>`: its return is a sealed round of its ticket in
  the round ledger (`specs/ledgers/spec-rounds/<KEY>.jsonl`), it is that kind's latest round, and each
  `CONTENT-SHA256` line matches the ledger's seal rows, so an unsealed or hand-sealed return does not send. A page
  whose latest critic ended `SPEC FINDINGS <n>` is refused until the ticket's round of that kind is 5 or more **in the
  ledger**; from then a sealed `FINDINGS` page goes, with the block opening it: the round count, how many critics did
  not end clean, "Rule, don't just sign", each such return verbatim, and every open operator-critical finding of the
  ticket. An `.html` page is its sealed bytes with the block after `<body>`; a page with no `<body>` is refused.
  Rounds are counted per ticket, spec and plan apart, from the ledger and never from file names, so a renamed spec,
  a new file or a deleted critic file changes nothing. `critic-seal.sh` applies the cap when it seals:

  | Round of a kind | Sealed when |
  |---|---|
  | 1 to 5 | always, as a full round |
  | 6 | round 5 of either kind left a blocking finding (major, unrated, `reopens` or `regression`), or a `round-critical` record without `--restores` (a finding ruling or a `--closure --finding <list>` round, the route when a ruling ordered the bytes changed after a minors-only round 5) opens it; it is a closure check, run by the minerva skill's Closure round recipe (`closure-pack <KEY> <spec\|plan> --writer`, `closure-writer`, `closure-critic`, `--after-check`); a writer edit over the budget is refused and restored with `closure-pack --restore` |
  | 7 and on | only a `round-critical` record opens it: under standing decision 1418 the chief writes the verbatim-decision file itself (it names the ticket, quotes the operator's words of 1418 and gives the chief's own reason; decision 1419 is the worked example), then runs `round-critical <KEY> --decision <d> --quote "<operator words>" --closure --finding <list>` (or `--finding <id>` without `--closure` for an operator-critical finding); the chief never skips the file; the round runs from the same Closure round recipe, and round 8 and on are the chief's call under standing decision 1656, recorded in a decision file that quotes it |

  At every round past the cap, `--closure --finding <list>` names every finding of the opened kinds' latest returns,
  of every severity, kind-qualified (`spec:F40,spec:F41,plan:P31`); a bare id, an omitted or unknown one, or a bare
  `--closure` over a non-empty set is refused with the list to type, and nothing is written. `closure-pack` ends with
  `## findings the round must answer`: each finding's sealed block and a `NAMED-CHECK <id> <token>` line. Whatever
  record opened the round, its seal refuses a return that does not answer each one exactly once with
  `NAMED-FIXED <id> <token>` or `NAMED-OPEN <id> <token> -> <new id>` (a finding heading of that return); the capped
  carry never carries a `<new id>`, so it signs only with its `R<n>-`/`P<n>-` ruling line. `round-status --json` adds
  `changed_since_seal`, the sealed files whose bytes changed since their seal.

  The cap was 3 before decision 1420. A ledger row sealed or recorded under that cap (a closure round 4 or 5, a record
  opening one) still reads.

  A record opens a round only for the kind or kinds whose next round it is: a finding ruling or an unscoped `--closure`
  opens round N for each kind whose next round is N (both kinds when spec and plan are level), a `round-override` for the
  kinds of the findings it names, a `round-extension` for the kinds it names. A kind that lags the writer round gets its
  round with `round-critical ... --closure --round <spec|plan>:<n>`; when the targets of a bare `--closure` sit at two
  different rounds the verb refuses and names each `--round`. A `round-reset` is refused, and read as invalid, on a
  decision any earlier record already spent. The refusal text of a lagging kind ends with the `--closure --round` line to type.

  The four records run only from the chief (`HIMMEL_CONSOLE=1`), each with `--specs <bucket>/specs` like
  `closure-pack` and `round-status`, and each is checked again on every read: `round-override <KEY> --findings <id,...> --why "<line>" --chief <session> --decision <d> --quote "<operator words>"`, once per ticket, ever, naming
  open blocking ids, with the same decision file and quote as `round-critical` (a call without them is refused; an old ledger row without them still reads); `round-reclass <KEY> --round <spec|plan>:<n> --why "<line>" --chief <session>`, once per closure round, which re-classes a closure round stored before a classifier fix towards blocking and is refused once a `reset`, `critical`, `override` or `extension` record, or a later round or re-class of the same critic, follows that round; `round-critical <KEY> --finding <id> --decision <d> --quote "<operator words>" [--no-round]`, the
  operator's ruling on an operator-critical finding, which closes it and, without `--no-round`, also opens one
  further writer round; `round-critical <KEY> --decision <d> --quote "<operator words>" --closure --finding <list> [--round <spec|plan>:<n>]`,
  the operator's yes to one more round when no finding is operator-critical, which opens the next refused round as a
  closure check, for the kinds whose next round it is (`--round` names the one refused target to open, and is required when
  the targets sit at different rounds; refused when that round needs no record, and once per decision: a decision any record already used is refused); and `round-reset <KEY> --decision <d> --quote "<operator words>"`, the operator's order to
  start over, once per ticket. The decision file `specs/decisions/verbatim-decision-<d>-*.txt` must name the ticket
  and hold the quote. A quote under 20 characters counts only as the operator's answer to a Question block, written with
  `bun <himmel>/scripts/handover/chief-kit/ask-question.ts ask` and answered with `bun <himmel>/scripts/handover/chief-kit/ask-question.ts answer`.
  In such a file only the answer paragraph is the operator's words. **Never pick `<d>` by hand** (a chief and a T3 thread did, on one station, and gave two rulings one
  number): take it with `bash <himmel>/scripts/handover/chief-kit/rulings-in-force.sh next-id --bucket <bucket>`, which
  reserves the next free number under a lock, notes the time and prints it, then write the file with that number and `record` it.
  Take the number after the round it answers: `round-critical`, `round-reset`, `round-extension` and `round-override` refuse one taken before it, or not taken with `next-id`;
  `record` refuses a number whose file or ledger row sits at another path. A `round-critical ... --restores` record, for a reverses-ruling finding whose fix restores a
  ruling on record, needs neither the key in the decision file nor a fresh file: the finding must say it reverses
  that decision, the quote must be in the file byte for byte, and the finding's kind's next round, which opens by
  itself, checks it. A `<spec>.operator-round-r<n>.md` file no longer counts. A judge round is neither counted nor
  limited. **Adopter stations:** after `himmel-update` brings the round ledger, run
  `bun scripts/telegram/chief-route.ts round-seed --all <bucket>/specs` once for every bucket on that station, and
  add `*.jsonl.lock` (that pattern only, never the ledger) to each bucket's ignore list. Until a bucket is seeded,
  every seal there is refused. The Telegram caption opens with the verdict lines
  read from those files (your own caption follows), and a rendered page opens with them too. A critic
  return is sealed, once per file the critic read, with
  `bash scripts/handover/critic-seal.sh <verdict file> <file it read> <sha the critic quoted>`
  (the return itself must quote that sha); a verdict with no such line is refused until it is. Minerva seals its own
  returns: after each critic round it runs that command once per file under review, so a spec it wrote a page for
  goes with no hand seal, and a spec it wrote no page for (a build `core-check` answers `NOT-CORE`) goes as its `.md`.
  The hand command stays for any other page and for a return in flight when this landed. Reports, logs and audits under no such path send
  as before.
- **Read send and sign ask.** The check above is the **sign ask**: it applies only to
  `send-file --sign <chat_id> <path>`, and a refusal there
  stands. A send **without `--sign`** is for reading: a page that passes the check goes as above, with its verdicts
  in the caption; a `.md` or `.html` spec or plan page that does not pass (its name opens with a ticket key, or a critic file,
  a `spec-source` marker or a plan critic governs it) goes marked **DRAFT, not for signing**, in the caption and at the top of the
  page; any other file under `specs/` (a report, log, PDF, image, or a `.md`/`.html` with no ticket key and no critic) goes as it is, unmarked.
  A DRAFT copy never replaces a signing send: ask for a signature only with `--sign`, after the critics pass. `--sign` and
  `--by-request` cannot be combined. A companion page (above) sent for reading without its page critic goes DRAFT; with both
  records it goes with its verdicts.
- **The operator asked to see a page that has not passed: the by-request form.** Run
  `bun scripts/telegram/chief-route.ts send-file --by-request "<the operator's request, in words>" <chat_id> <path> ["<caption>"]`.
  It skips the critic check and sends the `.md` or `.html` page marked **NOT PASSED. Not for signature.** at the top of the page,
  with the request quoted there, and the caption opens `NOT PASSED - not for signature (sent on request)`. An empty request is
  refused, a file that is not a `.md` or `.html` page is refused, and nothing queues. The words "Not for signature" stay in the
  sent bytes, so that copy can never pass the signature check: when the critics pass, send the page again with `--sign` instead.
  Use it only when the operator asked; a page that merely is not ready yet is not a reason (decisions 725 and 729).
- **Make a spec's sign page with the shared generator, then run the critic.** Generate first:
  `python3 -I scripts/telegram/spec-page-gen.py <spec.md> <out.html>` prints two lines, the sha256 of the
  md it read and of the page it wrote. The critic reads the md AND the page and quotes both shas; seal
  both, one `critic-seal.sh` run per file (the spec critic file, the md, its sha; then the same file, the
  page, its sha); then `send-file --sign` the `.html`. The page names its spec in a `spec-source` meta tag (the
  md's absolute path), so `send-file --sign` applies the spec's critic check to a copy in any folder under any
  name, and refuses it when the critic's seals do not include the page's own bytes; a send without `--sign` goes marked DRAFT instead. The generator leaves
  the front matter status out and refuses, naming the line and writing nothing, an md body line that
  starts with `Status:` or says "not for signature": the draft state lives in the missing critic seal.
  The page draws the spec's `svg` fence under `## Diagrams` as a figure and carries send-file's own CSP meta; a
  spec with no such fence, or with one the generator will not draw (a script, an event, a `style` attribute or a
  link out of the figure), is refused, naming the line, and nothing is written. A spec already in a round when this
  landed gets its diagram in that round's fix when its page is regenerated; a spec at its cap keeps its sealed
  page untouched.
  Edit the spec after that and the md, the page and the critic all start over. A hand-built page with no
  marker, outside the folders above, still reads as a report.
- The check covers `send-file` only. A file the bridge chat copies into `outgoing/` and queues itself is
  not checked. Limit: a hand-built `.html` there carries no link to its spec; lifting it takes
  a follow-up that starts with a ruling on how to tell a report from a spec page; the PR names its ticket.
- A queued line that carries both `text` and `document_path` sends the text, then the file.
- The bridge never receives your path on its own: you run `send-file`; the operator's receipt
  is the proof (quote it in the ticket).

## Restart a hung bridge

Run `bash scripts/handover/chief-kit/restart-telegram-bridge.sh` with no argument. It restarts `telegram-bridge.service` only, waits up to 10 s for `active` and prints one `OK` or `FAIL` line (exit 0 only when active). Any argument is refused with exit 2; never pass a unit name.

## Inbox routing

Moved from ACTION ZERO step 11. `/chief` or `chief:<project>` reaches the newest chief, who owns it, asking older ones by message. The bridge appends only to an existing inbox, so the waiter makes it first. A Stop hook stops the turn once when a Telegram line got no `reply`.
