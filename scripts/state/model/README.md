# The models of the state database

A test checks the orders somebody thought of. A model checks every order of steps within small
bounds. Use this page when you change how a row is taken, given back or answered, or how a read of
GitHub is written to the database.

This is a trial. A pull request that changes `db.mjs`, `reducers.mjs`, `ingest.mjs`, `shadow.mjs` or this folder
runs it, as the check `formal models`. It is not a required check.

## What it holds

| Rule | In plain words | Model |
|---|---|---|
| `HolderKeeps` | While a claim runs, only its holder writes the row | `WorkList.tla` |
| `FirstAnswerStays` | The first answer stays, and a delivered row is closed | `WorkList.tla` |
| `NamedVersion` | A write that names the version it read lands on that version only | `WorkList.tla` |
| `ComesFree` | A claim whose time has run out can be taken by anybody | `WorkList.tla` |
| `NoStaleIngest` | An older read of GitHub never overwrites a newer one | `DbStateIngest.tla` |

Bounds: two agents and the delivery, one row, 4 writes, 2 steps of 20 minutes; for the reads, two
readers, two pull requests, 3 reads. A pass says nothing beyond that. Each model names in its
head the code it describes and what it leaves out. Left out of both: the order of work (rows of type
`line`), rows that only an importer writes, and a clock that is set back.

## The states of a row

![The states of a row on the list of work](WorkList.svg)

[`WorkList.mmd`](WorkList.mmd) is drawn from the model, not by hand. Look at it first: does the list
behave as you meant? Two steps that change no state are not drawn: a holder who takes the row again
gets 20 more minutes, and a delivery that fails is tried again.

## Run it

On a rented machine or a test machine, Linux, with Java 11 or later and `tla2tools.jar`
(`scripts/machine-setup/setup-statechart.sh --check` names both):

```bash
bash scripts/state/model/check.sh
```

For each fault in the table at the top of `check.mjs` it does three things:

1. It plants the fault in the model. The model must break the named rule and prints the shortest bad path.
2. It drives that path on the real code, in a database of its own. Every step must leave the row the model shows, and the code must stop the last one.
3. It plants the same fault in a copy of the real code and drives the path again. Now the code must let it through.

So a model that can no longer fail, or that no longer fits the code, ends red.

| You see | It means |
|---|---|
| `the model of the code as it is keeps every rule` is red | The change breaks a rule in some order. Follow the printed path in the code before you change anything |
| `the real code stops that path` is red | The code does something other than the model says. If the code is wrong, it is a real fault: report it with the path. If the code is right, the model is old: update it |
| `OLD - ...` `no longer holds ...` | The line the fault stands on has changed, and the real code still stops the path. Read the model against the code again and bring it in step in the same pull request. The check ends with 4, and `formal models` is red |
| `NO ANSWER - ...` | TLC or the drawing ended without a result: a crash, the time limit, a model that does not parse. Its output is printed below the line. The check ends with 3: not checked |
| `WorkList.mmd is the drawing of this model` is red | Copy the printed chart into `WorkList.mmd`, then draw `WorkList.svg` again, dark, as `marketplace/plugins/pstack/skills/statechart/references/render.md` says |

## When you change the database

Change the model in the same pull request, from the code and not from the result:

- One transaction in the code is one step in the model.
- A new refusal gets a rule and a fault in the table of `check.mjs`.
- Never weaken a rule to make it pass. A rule changes only when the promise changed on purpose; say so in the pull request.
- A change that touches none of the described code needs no new model. Say that in your line below.

## The trial

One line for each of the next 10 pull requests that change the database, written by whoever makes the
change. The answer is **clear** when the check ended green, or showed a fault that is confirmed on the
real code, and nobody had to help. A change that the models do not describe is clear when that can be
read from this page and the heads of the models. Everything else is **not clear**, with the reason.

8 of 10 clear: the pool of rented machines gets its models next. Fewer: the trial ends, the models go,
and only the chart stays.

| # | Pull request | What changed | Clear? | Why |
|---|---|---|---|---|
| 1 | #8963 | A query of what each branch waits for; the feed keeps the branch rows current | clear | Reads only, and writes branch rows through the pass the models do not describe, as their heads show |
| 2 | #9355 | The state feed writes pull rows and `writeRow` refuses `pull` | clear | Refused importer-written row type and GraphQL pull sync sit outside both models, as their heads say |
