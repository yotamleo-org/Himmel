# What the reviewers said, tied to the version

`scripts/station-ops/read-result.py` writes down what the reviewers of a pull request said about exactly its current
version. Nobody's word is passed on by hand: the command reads the reviewer's own last answer and model from T3 Code's
record. It only reads from GitHub and writes nothing there.

```bash
python3 scripts/station-ops/read-result.py <pr> reader <thread>      # judge and guard the same way
python3 scripts/station-ops/read-result.py <pr> reader accepted      # a point the chief accepted
python3 scripts/station-ops/read-result.py <pr> join <old version>   # after a pure join with main
```

## The record

`~/.himmel/state/reviews/<full version>`, one file per version, so a new version has none. Each answer is one line
with three fields and a tab between them; for the same reviewer the last line counts.

```text
reader	claude-fable-5-2	none; lines 25 at first reading, 40 now; round 2
judge	claude-sonnet-5-6	none; lines 40 at first reading, 40 now; round 1
guard reader	the chief	accepted at scripts/example.sh:12
```

The numbers only show that a change grows; they refuse nothing.

## When a line is written

The last answer of the thread ends with the line `<full version> reader: none` (or `judge`, `guard reader`), and the
version is GitHub's current one. Nothing is written when the answer names findings or another version, when the model
that read also wrote a part of the change (the `Co-Authored-By` lines), or when the pull request is not open or does
not go to main.

- **Read and judged:** after each line the command says whether reader and judge are there, and for a path of main's
  `scripts/ci/ci-trust-paths.txt` the guard reader too. A change of 300 files or more always needs the guard reader,
  because GitHub names no more.
- **A point the chief accepted** instead of a repair: the registered chief writes the line
  `<full version> reader accepted: <file>:<line>` in the chief's own thread. The file has to be one of the change.
- **A join with main** makes a new version of the same change. The answers go over when every new commit is a join with
  main exactly as Git makes it, and the change against main has the same patch sum. Otherwise the reviewer looks again.

This stops mistakes, not somebody who writes the file by hand.

## What they found, and what came of it

`scripts/eval/review-record.py` keeps each look of a reader, judge or guard reader with its findings. Builders and
reviewers do nothing for it: it reads the last answer of each look from T3 Code's record, by key, and only in threads of
this project. The daily run of `scripts/eval/stability-scorecard.sh` does the update.

```bash
python3 scripts/eval/review-record.py update      # what is new since the last run
python3 scripts/eval/review-record.py show        # counts per role and model
python3 scripts/eval/review-record.py sample 40 --model <name> > sample.json   # findings of one model
python3 scripts/eval/review-record.py grade sample.json                        # the same file with the grades
```

| What came of a finding | When |
|---|---|
| repaired | the next commit that was read changed the place it names, or within three lines of it, and nobody who read that commit says the same of it (half of the words) |
| not repaired | a newer commit was read and the place is as it was, or the same is said of it again |
| no place | a list line does not begin with a file and line: a finding or only a note, so it is counted apart |
| unknown | no newer commit was read, or a commit is not on this computer |

"Repaired" means that the builder changed the place, not that the finding was right. To know that, a model of another
family grades a sample: it reads each finding at its commit and adds `"right": true` or `"right": false`. `show` then
prints beside the count how many were right, and how often "repaired" and the grade agree. The record, `~/.himmel/state/review-record.jsonl`, holds private text and stays on the computer; only counts
go out.
