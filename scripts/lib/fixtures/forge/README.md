# forge contract fixtures

Replayed by `scripts/lib/test-forge-contract.sh` through the `GH_CMD`
stub. No test here talks to a network.

## github/

Recorded 2026-10-12 with read-only `gh` calls against the public repo
`yotamleo/Himmel`, then scrubbed to the fields the backend requests:

| file | recorded with |
|---|---|
| `repo-view.json` | `gh repo view yotamleo/Himmel --json nameWithOwner,defaultBranchRef` |
| `pr-list-open.json` | `gh pr list -R yotamleo/Himmel --state open --json number` (one row kept) |
| `pr-view.json` | `gh pr view 2464 -R yotamleo/Himmel --json number,headRefOid,baseRefName,title,state` |
| `pr-checks.json` | `gh pr checks 2464 -R yotamleo/Himmel --json bucket,name` (first four rows kept) |
