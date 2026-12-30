# scripts/state (the state database)

Loads only when working in this subtree.

Two small models describe how rows are taken and answered, and how reads of GitHub are
written. A change to `writeRow` in `db.mjs`, `changeRow` in `reducers.mjs`, the read window in
`ingest.mjs` or `observe.sh` updates the model in the same pull request and adds one line to
the trial table: [`model/README.md`](model/README.md). It is a trial, not a gate: nothing waits for it.
