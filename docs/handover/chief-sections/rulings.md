# Chief section — Rulings, pushback and HOLD-ASK

Read on demand from [`../running-a-chief.md`](../running-a-chief.md): read when an operator ruling, a scope change or a denied write arrives. Moved verbatim from the runbook; links rewritten for this directory.

## Rulings

A worker that hits something it cannot decide reports to the chief, not to the
operator. The chief verifies the finding itself, then answers.

**The chief rules for the proper fix at the smallest size.** A doc page or code
comment that describes today's behaviour is not a constraint, so the fix lands at
the cause and the text changes in the same PR. The fix adds no gate, abstraction
or option the ticket does not need. When the proper fix is outside the worker's
scope, the chief files a ticket for it, never accepts a silent workaround. Each
ruling states its reason. A ruling that would change or set aside a `CLAUDE.md`
rule, relax a guard or move scope goes to the operator, and so does a ruling the
chief is unsure belongs in that set; the chief may ask its judge one question to
test its reasoning, never to clear a ruling that belongs to the operator.

Re-tasking a running worker goes through the **RETASK channel**: each dispatch
carries a fresh nonce, and a genuine revision is a direct message quoting it.
Expanding or redirecting a worker needs the token; narrowing it or halting it does
not. That asymmetry is deliberate, so a halt can never be argued away. Full
threat model and the verbatim block:
[`../internals/retask-channel.md`](../../internals/retask-channel.md).

**A ruling that widens what a worker may do is refused by the worker's own auto-mode
classifier**, for example an extra push, or SKIP verdicts in place of a suite
that a guard blocked. The refusal is correct: a chief ruling is not user
consent. Narrow the ask instead (run each suite on its own, with no runner
flags), or do the step from the chief, for example push the worker's verified
head yourself and then tell it to continue.

**Address `inbox-send.sh` by the worker's real session name**, the `-n` it was
launched with (see its launch log). That name may lack the doc's date suffix.
A ruling sent to the wrong name raises no error. Pass `--doc <worker doc>` too: no program
brings the file into a session, the worker reads its document, and only a narrowing or a halt
counts there ([`claudex-inbox.md`](claudex-inbox.md)).

**A PR parked at the round-3 review cap gets one more review round from the chief,
never from the worker**. Run
`scripts/handover/chief-kit/grant-round.sh <pr> <new-head> <qid>`. It grants
only on a signed judge record for that exact head, a PR that has reached the
cap, a head that is still the PR's live head, and a qid no earlier grant
consumed; one record buys one round. A worker or a relay is refused (exit 3). A
judge's NO-GO on a head that follows the reviewed one by a test-only or
comment-only commit is written with
`write-verdict.sh ... --bind-reviewed <reviewed-sha>`: the verdict
keeps naming the judged head and carries a signed `reviewed-head:` line, and any
other delta is refused with nothing written.

**An oversized brief or PR is yours to rule; no count refuses work.** `/pr-check` exit 8 is the
round cap, not a size check: take it to a judge, and split the PR only when you or the judge decide to.
(An exit 8 with a `real-use:` line is neither: the builder writes the note at the path it names and starts again.)
`gen-briefs.py` writes every brief. One whose Writes project past the hard file band
(`scripts/ci/pr-size-bands.tsv`), past the soft band on a trust path, that cannot be projected, or that
carries `"bulk": "mechanical"` also writes an `estimate` or `bulk` `SIZE-ESCALATE` row to
`<handover root>/.locks/size-escalate.tsv`. `worker-pr-open.sh` measures the real diff on every run,
puts one `pr-size:` line in the PR body, and past the hard or CodeRabbit band writes a `real` row,
whatever the brief projected. Each new row wakes you as `WAKE size rows=<n>`, once per kind, key, worker,
band and branch. Read each row and rule: **split** the ticket or PR (the default), or **keep it whole**
by signing the reason with `size-override.sh record <KEY> <label> --files <n> --reason "<why a split is
worse>"`; gen-briefs then accepts that worker's brief for that exact file count, however often you re-run
it, and writes no row for it; a change to the Writes list that moves the count needs a new record. Only
the chief signs it: a worker or relay is refused (exit 3), and an unsigned or hand-written row is not
read. Every case is yours, a trust-path brief, one past 300 files and one past 1500 declared lines
(`record --lines`) included; nothing goes to the operator. A PR past 300 files opens and CodeRabbit skips
it, and `gh pr diff` fails on it with HTTP 406, so a judge of one that stays whole reads its files through
the paginated files API.

### Pushback on a scope change

When the operator changes scope, pivots or adds an ask while work is running, answer before you agree. The answer has three parts, in plain words:

- `Cost:` what stops, what slips, what grows.
- `Split:` what to ship as is and what to file as a new ticket ("ship this as is and file the rest" is a valid answer).
- `Disagree:` one line, only when you disagree; write it even when you then go along.

You never refuse a ruling and never stall: after the three parts, do what he rules. A status question or a reply that changes no scope needs none of this. Record each pushback in your doc as `Pushback: <date> <the ask> | <cost> | <split> | <his answer>`, so the rate can be read later. `scripts/lint/check-chief-scope-pushback.sh <ask-file> <reply-file>` flags a reply to a scope change with no `Cost:` or no `Split:` line; `chief-route.ts reply --kind chief-reply` runs it on the operator's messages since your last reply and prints the finding on stderr (the reply is still sent, so send the missing lines after it).

### A denied write: HOLD-ASK and the write barrier

`check-write-hold.sh` denies a worker's write onto a file another live worker holds in
the same working tree (separate worktrees may overlap). A write onto a free file outside the worker's `Writes` passes: it is
claimed, recorded, and named on the PR's `outside-writes:` line for review. In a
repo that carries `scripts/ci/ci-trust-paths.txt`, a free trust path is the
exception: its first write is denied until a grant. The deny prints your grant
command for a trust path, and says only the operator grants a settings file or CI
workflow. The
register is `holds.py`, under `~/.himmel/state/holds`.

**`HOLD-ASK <path> <key>`** is a worker telling you the deny stopped it: `<key>` wants
`<path>`, and the deny named the holder. Rule it. To let the worker through, run the
one grant command, then tell the worker:

```bash
python3 -I <primary>/scripts/handover/chief-kit/holds.py grant --key <key> --repo <primary> <path>
```

A grant lets one key write one file; it widens no scope and no tool permission. A
`RULING <nonce> grant=<Gn>` from a worker's `Grants` block runs with this command.

**The route depends on the path**; `holds.py grant-route --repo <primary> <path>` prints it:

| route | paths | who grants |
|---|---|---|
| `any` | everything else | you, with the command above |
| `chief` | anything `scripts/ci/ci-trust-paths.txt` lists | you, adding `--chief-doc <your doc>` with your own queue lock held here; or the operator in a real terminal, typing the path back |
| `operator` | settings and `.github/` | the operator only, in a real terminal, typing the path back |

A worker sends no `HOLD-ASK` on the last two routes. The deny itself is the ask: it is
logged, shows as the third count of `hreg=` on your tick, and either wakes you once as
`WAKE hold-ask` with the command (route `chief`) or pages the operator with it under the same
`HOLD-ASK` name (route `operator`) (`chief-sections/monitors.md`). Every route has two other exits: wait for the holder's
release, or an operator launch with `WRITE_HOLD_OK=1`. A trust-path PR still needs its
trust judge, whoever granted the write.

**Crossed trust-file holders.** Two workers each hold a trust file the other needs, so
both are denied and neither finishes on its own. Stamp one grant (or ask the operator on
the `operator` route), or stop one worker: its rows die once its lock is free and the
15-minute grace has passed, unless its open PR or an unwrapped RESUME doc of its key under
24 hours old keeps them alive. An operator launch with `WRITE_HOLD_OK=1` is the last exit.

**A crashed holder whose lock stays held blocks its files until the heartbeat passes the
6-hour TTL (21600 s) and the owner is proven dead.** An owner never proven dead reads plain
`STALE` and keeps blocking until someone acts. Freeing the lock is not always enough: an
open PR, or an unwrapped RESUME doc of the key under 24 hours old, keeps the row alive with
no lock. The exits:

- a grant, by the route above;
- once past the TTL, `queue-lock.sh status --sweep --reap-dead [<root>]`, which releases only `STALE-DEAD` locks;
- `QUEUE_LOCK_FORCE_RELEASE=1 bash scripts/handover/queue-lock.sh release <doc>`;
- an operator launch with `WRITE_HOLD_OK=1`.

No hook denies that force release by name. `auto-approve-safe-bash.sh` deliberately
never approves it, and the `queue-lock.sh` allow rule does not match the env prefix, so
it reaches the normal permission decision: a prompt or the classifier. Whether the
classifier allows it from a chief session has not been tested; if it is denied, send
the operator the line.

**`holds.py off --reason <text>`** writes the `OFF` sentinel and folds the barrier for
the live fleet at once; a worker is refused. `holds.py on --workers-from <fleet.json>
--repo <repo>` removes the sentinel and backfills, because workers launched while it was
off hold no rows. `WRITE_HOLD_OK=1` covers new launches only, and a `.single-writer`
marker opts one repo out. That marker alone does not stop a chief starting in the repo. A chief is refused at launch (exit 18) in a repo that carries `.single-writer` and also has a `.vault-template.json`, or an `.obsidian/` directory, or a non-empty `HANDOVER_DIR` that is or sits inside the repo (a `HANDOVER_DIR` that does not resolve refuses too; an empty one skips that test).

**Backfill at cutover.** `holds.py backfill --manifest <fleet.json> --repo <primary>`
seeds every manifest worker that has not `WRAPPED`. A worker it cannot seed holds no
rows until it does, so read each `backfill: <label> <result>` line.
