# Decision 3125: the unused program that should choose models is gone

## Context

`controlplane/` was a second Go program beside `core/`. It should choose the account and the model for each new job from one live view of every limit, and reserve the limit so that two jobs cannot both take the last of it. Its twelve parts landed between 19 and 28 December 2026. The change that would have switched it on was never built: only tests started its two small commands, and its store existed on no computer.

## Decision

- The folder leaves the repository with its GitHub job, its entry in the merge queue, its weekly package updates, its tests and its recorded proofs.
- `core/`, the program that answers the checks, stays as it is.
- The scripts that look at the limits today stay. An unreadable usage is repaired there.

## Consequences

It can come back. Commit `943687f18d80715fb26147b9ed25a62c7b989f78` of main has all of it, under `controlplane/internal/`:

| Part | What it could do |
|---|---|
| `store/control` | the store, a SQLite file with 18 tables: approved accounts, limits, rules and a signed history that is checked before it is used |
| `sign` | the two steps with which a person confirms a change to that store |
| `quota` | add up what an account used and what is reserved, keep the limits over several time windows, reserve and give back, choose a permitted other account, forecast |
| `quota/probe` | read the usage of Claude, Codex, OpenRouter and Gemini and refuse an answer it cannot read |
| `quota/attrib` | show how much of the use came from Himmel and how much from elsewhere |
| `route` | the rules for a job: which model, which next one, admit, hand over, started, refused, give up; no model reviews its own work |
| `route/replay` | replay old decisions against the scripts of today and list the differences; the command `route-replay` |
| `auth`, `provider`, `keyring` | one sign-in for each provider plus API keys, their state, and the keys in the key store of Linux and macOS |
| `ledger` | write a log in lines of JSON, read its end, refuse a wrong line, and start a new file when it is full |
| `memory` | read, check and print memory notes and find the ones that should become a check; the command `memcore` |
| `memory/guardprompt` | write a prompt for such a check and hold it back when it holds a secret. Known fault: a real token with a certain test word in front passes |
| `ticket` | file at most one ticket for each such prompt |
