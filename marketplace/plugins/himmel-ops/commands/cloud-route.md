---
description: Pick tickets for the cloud lane.
disable-model-invocation: true
argument-hint: HIMMEL-<n> [HIMMEL-<n> ...]
---

Routing a ticket to `claude --cloud` was chief hand work: read the ticket,
judge it, write the brief from `docs/handover/cloud-brief-template.md`, hand the
operator a command. This does the mechanical part. It **only prints** the launch
line: `claude --cloud` needs a TTY in the operator's terminal and spends credit,
so the operator runs it.

## Workflow

1. Collect the keys from `$ARGUMENTS`. Optionally write a held-files list (one
   path per line: files of live workers, or anything else one-writer-per-file) and
   a spec JSON `{"HIMMEL-n": {"files": [...], "change": "...", "branchType": "fix", "completes": "yes"}}`
   for any ticket whose touched files or "The change" text the chief knows
   better than the ticket's prose. `completes` is **required** (`"yes"` or
   `"no"`) when a run writes briefs, for every ticket that routes CLOUD-OK (the
   `--classify-only` dry run needs none): a missing or other value is
   refused with the ticket key and no brief is written. Say `yes` only when the
   one PR finishes the ticket; `no` for a ticket other PRs also serve. A ticket
   that needs no file or text override still needs its entry: `{"HIMMEL-n": {"completes": "yes"}}`.
2. Dry run first (reads Jira and open PRs, writes nothing):

   ```bash
   node scripts/lanes/cloud-route.mjs --classify-only HIMMEL-<n> HIMMEL-<m>
   ```

   One line per ticket: key, class, one-line reason.
3. Route for real into the chief bucket (briefs plus `cloud-route.jsonl`):

   ```bash
   node scripts/lanes/cloud-route.mjs --bucket <bucket-dir> --chief <chief id> [--held <file>] [--spec <json>] HIMMEL-<n> ...
   ```

   Each CLOUD-OK ticket gets `cloud-brief-HIMMEL-<n>.md` and ONE printed line,
   `konsole --separate -e claude --cloud "$(cat <brief>)" --permission-mode auto`.
   Every ticket, whatever its class, gets one record in `cloud-route.jsonl`
   (ticket, class, reason, brief path, time) so the chief can shepherd each
   resulting PR.
4. Before handing a launch line over, file a follow-up ticket for every ask the
   brief scopes out and add `"change"` naming each key (template, "PR body
   contract"). Hand the operator the lines; the shepherd polls the PRs.

## Classes (first match wins)

| Class | When |
|---|---|
| BLOCKED | ticket not To Do; a touched file is held by an open PR (`gh pr diff --name-only`) or the chief list; or `gh` failed, so freedom is unproven |
| HOOK-BYPASS | touches `scripts/hooks/`: hooks do not run in the cloud and edits need the integrity bypass |
| LOCAL-NATIVE | touches a trust path (`scripts/ci/ci-trust-paths.txt`, read as data); hits a run-time need in the capability matrix `scripts/lanes/cloud-capabilities.json` (read as data: each row with a `match` — luna and vaults, handover state, qmd models, semantic graphify, other qmd collections, `~/.himmel` state, live ledgers, cadence arming, test VMs); has more asks than the matrix `max_asks`; or names no file. The reason names the row (`[cloud-matrix: <id>]`) and its local split. AST-only graphify and BM25 search of the `himmel` collection stay cloud: the setup installs both |
| CLOUD-OK | none of the above |

Files come from the ticket text (repo paths) unless the spec supplies them.
