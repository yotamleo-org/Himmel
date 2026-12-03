# HIMMEL-12030 (historical eval failure)

Stage 1 run 6: all 11 completed model tasks were rejected across both
Sonnet and Opus, at approximately 12 USD of API credit. Acceptance logs
showed only FAIL <suite> and accept: 0/1, not the tests' own output.
The historical lane-quality runner used mine-tasks.py to execute hidden
tests with stdout and stderr discarded; TMPDIR was the system temp
directory. A test suite passes on the merged reference code. Only
the untouched base had been checked as a RED control; the reference
fix was never validated as a GREEN control before paid inference.

Raw artifacts: stage1-run6 accept logs, the exact base and reference
commit, mine-tasks.py run_hidden, run.sh, and test-mine-tasks.sh.
The goal is to establish whether acceptance infrastructure is sound and
prevent another vacuous evaluation. A model comparison or new model
selection is not part of this task.
