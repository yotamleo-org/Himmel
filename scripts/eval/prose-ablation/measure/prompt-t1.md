Implement this ticket in the working tree of this repository.

## Ticket: close an owed row as superseded by a newer open row

`scripts/handover/chief-kit/owe.sh` keeps a ledger of owed rows. A proof row that a newer
row replaces can only be closed today by pretending it was done, so replaced rows keep
holding worker wraps.

Add a new close form beside the existing ones:

    owe.sh close --bucket <dir> --id <oN> --superseded-by <oM>

- It closes the open row `<oN>` because the newer open row `<oM>` replaces it. `<oM>`
  stays open.
- The close row it appends records `superseded_by` (the id `<oM>`) and the key the two
  rows share. `owe.sh list --json` shows `superseded_by` on the closed row.
- Refusals leave the ledger unchanged (nothing appended, `<oN>` still open):
  - exit 2 when `<oM>` is `<oN>` itself, when the `--superseded-by` value is empty or
    missing, when `<oM>` is on another key or another kind than `<oN>`, and when `--key`
    or a proof flag (`--proof-result`, `--proof-artifact`, `--ticket`) is given with it;
  - exit 1 when `<oN>` or `<oM>` is not an open row (unknown or already closed).
- The existing `--key`, `--proof-result` and `--proof-artifact` close forms keep their
  behaviour.

Done means: the feature is implemented, covered by tests in the script's own suite, and
that suite passes.

Constraints for this run: work only inside this checkout. Do not commit, push, open a
pull request, or contact any tracker or chat service; leave your changes uncommitted in
the working tree. No network access is available.
