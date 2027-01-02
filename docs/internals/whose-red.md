# Is a red change main's fault?

`scripts/station-ops/whose-red.py` reads the checks of all pull requests and of main. It says for each red change whether
main is broken or the change itself, and which merges can have broken main. It merges nothing and takes nothing back.
Nothing starts it by itself.

```bash
python3 scripts/station-ops/whose-red.py look       # read what ended since the last look, name main's open breaks
python3 scripts/station-ops/whose-red.py say <pr>   # the answer for one change
python3 scripts/station-ops/whose-red.py join       # join the changes whose red was only main's, once main is repaired
```

## When a failure is main's

Each failed test is judged alone. It is main's when all of this is true:

- The log shows lines that say what failed. A test that only says "red", or only counts its failures, cannot be compared.
- Main's own run, or a change that shares no commit with this one, failed the same test with at least the same lines.
- The test did not pass on a main between the two. One pass by one change does not count, because the change that
  repairs main passes before it is merged. On the very same main only main's own pass counts, because several changes
  can carry the repair.

Anything else is the change's own, and so is a change with one failed test of its own beside main's, or with a red check
of another workflow, whose log is not read. When in doubt the
builder looks, so a fault is not passed on to main.

A break has ended when main or two changes passed the test on a later main, or when the change that passed it was merged.

## Which merge broke main

The merges between the last main on which the test passed and the first on which it failed. The less often a test runs,
the more names stand there. `look` says for each name whether Git can take it out without a conflict, and prints the
command that prepares it (`scripts/handover/take-back.sh open <pr>`). Whether to take it back is for a person to say.

## Joining again

`join` looks only at changes that the [merge service](merge-service.md) handed back for red checks. When the red was only
main's and has ended, GitHub joins the change with main. The new version is handed in again with the same reviewers, but
only when Git shows that it is the reviewed version and main and nothing else. A change with another open or red check,
a clash or a newer version is left alone. With GitHub's own merge queue it does nothing.

What it read stays for a day in `~/.himmel/state/whose-red/`.
