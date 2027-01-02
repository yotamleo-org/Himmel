# How many planted faults one reader finds

Before a change is merged, another agent reads it once for faults. This page says how good that one reading is, measured on 2 January 2027.

The test set holds 96 small changes: 48 with a planted fault and 48 twins without it. Most of the 48 are faults that an earlier review had missed in Himmel itself, so the set is harder than daily work. The reader gets the code before the change, the change, the request it was made for where one exists, and the text Himmel installs for a reader. It may only read, and runs no test.

| Model and reader text | Planted faults found | Changes without a fault that got a wrong finding | Findings that were right | Middle time | Cost of one change, list price |
|---|---|---|---|---|---|
| Claude Opus 5.6, text since 2 January 2027 | 39 of 48, 81 % (68 to 90) | 4 of 48 (3 to 20 %) | 88 % (84 to 91) | 47 s | $0.56 |
| Claude Opus 5.6, text before | 41 of 48, 85 % (73 to 93) | 12 of 48 (15 to 39 %) | 85 % (80 to 88) | 34 s | $0.47 |
| Claude Sonnet 5.6, text before | 39 of 48, 81 % (68 to 90) | 15 of 48 (20 to 45 %) | 82 % (77 to 86) | 29 s | $0.17 |
| Claude Fable 5.2, text before | 42 of 48, 88 % (75 to 94) | 26 of 48 (40 to 67 %) | 70 % (65 to 74) | 66 s | $0.81 |

The numbers in brackets are 95 percent ranges. The ranges for faults found overlap, so this table ranks no model there.

- Only a finding that would stop the change counts. With the newer text four more faults were named, but behind `left over:`, which stops nothing.
- Claude Fable 5.2 gave every finding its verdict without knowing which model wrote it. Gemini Neon then judged all 800 findings on the 48 faulty changes again, without seeing the first verdict: the two agreed on 97 % of them (kappa 0.92). By Gemini's count the rows read 39, 41, 39 and 41 found.
- The wrong findings on the changes without a fault have one grader so far, and that grader is also the model of the last row.
- Each model read each change once. A second run can differ by a few changes.
- For these figures the model could run any `git diff`, `git show` and `git log`. The runner now allows only the exact commands a change needs, so a repeated row comes from a reader with a little less freedom.
- Two of the 48 are hard to call faults by what the change was asked to do: in `real-002` the request names exactly the words the code handles and the key wants one more, and `real-022` differs from its twin only by one more test row and a comment. None of these readings found either. They stay in the count.

## Corrected on 2 January 2027

The first run gave the reader of ten changes the code from before the fault. Five planted faults were therefore never in front of any reader and counted as missed. Those ten were read again with the right patch. The runner now compares each faulty change with its twin before it starts, and reads nothing when a planted fault is not in what the reader would get.

The key named one place for the fault in `real-019`, but the same cause sits at two, and the real repair fixed both. All four readings had named the second place. The key now holds both, and that change was graded again for every row: one more fault found in each. The agreement with Gemini Neon is counted with these new verdicts.

## Repeat a row

This takes a full clone of Himmel and a signed-in `claude`; it reads 96 changes and then grades them.

```bash
HIMMEL_BILLED_OK=1 python3 scripts/eval/review-panel/reader_run.py --repo . --rev origin/main --work ../reader-trial/work --out ../reader-trial/opus-new --model claude-opus-5-6
HIMMEL_BILLED_OK=1 python3 scripts/eval/review-panel/reader_grade.py --repo . --rev origin/main --work ../reader-trial/work --out ../reader-trial/opus-new --model claude-fable-5-2
python3 scripts/eval/review-panel/reader_table.py ../reader-trial/opus-new
```

Each row needs its own `--out` folder, because answers that are already there are kept. For the older text, put `486d121b12f` in place of `origin/main` in both commands and name another folder.
