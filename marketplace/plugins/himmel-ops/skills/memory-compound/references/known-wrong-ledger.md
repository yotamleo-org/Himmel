# The correction ledger (`known-wrong`)

`scripts/memory/check-memory-truth.sh` reads every readable `*.tsv`
in `~/.himmel/state/memory-corrections/` (override: `MEMORY_TRUTH_LEDGER`; an
unreadable file is skipped with one stderr line, the exit code unchanged) and reports
any note line that again holds a line the ledger records as wrong.

A ledger file is tab separated. Line 1 is a header. Each later line is one
correction, with seven columns: note, line, verdict, action, old text, evidence,
new text.

A row counts only when:

- `action` is `applied`;
- the old text is at least 25 characters;
- the new text does not hold the old text.

Matching:

- An old text holding ` ... ` is abbreviated: a note line matches when it holds
  every piece in order. Any other old text matches a line that holds it.
- Runs of spaces fold to one before comparing.
- Every note the check opens is searched, not only the note the row names. A note
  named like a secret is counted, never opened. An `Incident YYYY-MM-DD:` paragraph
  is skipped, like for the other kinds.

Output is `known-wrong <note>:<line> <ledger file>:<row>`. `<row>` is the line
number in the ledger file, so the header is row 1. The check never prints note or
ledger text. A finding gives exit 1, like the other kinds.

A row without exactly seven columns is skipped and counted in the summary line. With
no ledger folder or no usable row the kind is off: one stderr line says so, and the
exit code is unchanged.
