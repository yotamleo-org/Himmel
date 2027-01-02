# The merge service

A small service for the chief's own computer. It merges the finished changes that the chief hands in, as soon as
GitHub is green. Linux with systemd only. No installer and no update turns it on.

## Turn it on and off

```bash
bash scripts/station-ops/merge-green.sh arm
bash scripts/station-ops/merge-green.sh disarm
journalctl --user -u himmel-merge-green     # what it did
```

`arm` writes a user service and a timer that run the main checkout's program. One start is one round, and the next
one comes 4 minutes after the last one ended, so two rounds never overlap. After a restart the timer starts by itself,
before anybody signs in when lingering is on (`loginctl enable-linger`; `arm` says when it is off).

## With GitHub's merge queue

Off unless the file `~/.himmel/state/merge-green/github-queue` exists. Only for a repository whose main goes through a
merge queue. Then the service puts a finished change into that queue instead of merging it, and looks each round:

- **Merged** by the queue: done.
- **Put out by red checks:** handed back with the names of the red jobs and the address of the run.
- **Put out by a clash:** handed back with the request to join main. Nothing else asks for a join.
- **A hold, a new version or another reason to hand it back:** it leaves the queue first, also when somebody else put
  it in. When that fails, the next round tries again.
- **A check of the change turns red while it waits in the queue:** it leaves the queue and comes back.

Without the file, a change to a main that has a merge queue comes back with that reason, and nothing is put in.

## Hand a change in

```bash
bash scripts/station-ops/merge-green.sh add <pr> <full version>
bash scripts/station-ops/merge-green.sh add <pr> <full version> <reader model> <judge model> [<guard reader model>]
```

Without names it takes them from the record of that version, `~/.himmel/state/reviews/<full version>`: one line per
answer, with the reviewer, the model and what was said, a tab between them.

`add` refuses when GitHub has another version, when the change clashes with main, when it makes the sums in
`core/internal/guards/ported.sha256` worse than on main, or when it touches a path of `scripts/ci/ci-trust-paths.txt`
and no guard reader is named. Otherwise it writes the note:

```text
<full version>
reader <model>: none
judge <model>: none
guard reader <model>: none
```

The builder waits for the end with `merge-green.sh wait <pr>`: it says "is on main", or "came back" with the reason.
For a red check it also says whether that is the change's own fault or main's, and goes on waiting when it is only
main's: [whose red is it](whose-red.md).

## The folder `~/.himmel/state/merge-green/`

| Name | What it is |
|---|---|
| `<pr>` | A handed-in change |
| `done/`, `back/` | Merged; handed back, with the reason in the last line |
| `github-queue` | The switch for GitHub's merge queue |
| `queued/` | What the service put into that queue: the version and the time |
| `holds` | Numbers that never merge, one per line. Without this file nothing merges |
| `only` | While it holds numbers, just those merge and the others wait |
| `last-round` | Its time is the end of the last good round |
| `told-stuck` | The chief was told that the service stands still |

## When it merges

All of this at exactly the noted version: the change is open and goes to main, no check is red or running, `tests` (or
`ci-gate`) and `lint` passed, no review asks for changes, the reader and judge lines are there, and for a protected
path, or 300 changed files and more (GitHub lists no more), the guard reader line too. The checks and the changed files
are read by the version itself, not by the number of the pull request.

Right before the merge, or before the change goes into GitHub's queue, the service asks once for open points of
CodeRabbit (`scripts/cr/coderabbit-green.mjs open`). A point that is neither repaired nor answered hands the change
back with its address. Points that come later are not waited for.

- **Handed back**, with one line in `~/.himmel/state/chief-inbox.tsv` that wakes nobody (the builder waits with
  `wait`): a missing line, a red check, a new version, an open point of CodeRabbit, a hold, a clash, another base, a
  refusal from GitHub.
- **Tried again in the next round:** a check still runs, GitHub does not answer, or GitHub says "not mergeable" or
  "rate limit".
- **Said once, in a line that wakes the chief, until a round ends well again:** a round that failed or took over
  10 minutes, and a GitHub that did not answer fully for 15 minutes.
