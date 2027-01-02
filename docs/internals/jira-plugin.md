# Jira plugin ↔ MCP mapping — reference

> Extracted from `CLAUDE.md` (state-not-prompt slimming).
> The rule ("prefer the local Jira CLI over Atlassian MCP") stays in
> CLAUDE.md and is enforced structurally by the
> `block-backend-tier.sh` PreToolUse hook + the `mcp-plugin-refs`
> pre-commit gate (see `docs/internals/enforcement.md`). This file is the
> per-operation lookup table.
>
> Routing: `scripts/backends.json` gives jira the chain `["cli"]`. Himmel
> Jira work is CLI-only, and `block-backend-tier.sh` has an explicit Jira
> branch for it (see "CLI-only routing" below). Confluence keeps
> `chain: [cli, api, mcp]`.

For Jira ops in this repo, use the local CLI at
`scripts/jira/dist/index.js`. The Atlassian MCP server
(`mcp__plugin_atlassian_atlassian__*`) is denied for Jira, reads included.

Details: `jira release sign-check --help` (`scripts/jira/src/commands/release.ts`).

`release operator spec <release>` accepts optional `--source-root <path>` when
source citations refer to work in an unmerged branch. The physical directory
must be primary or a currently registered live linked worktree sharing primary's
Git common directory. Validation uses the unchanged minerva scripts from primary,
the verified source root as the trace lint's cwd, and the spec's repository
(normally the state repo) as the alternate citation root. Omitting the option
keeps primary as the citation root. The lint also looks in the spec's own repository
and beside its `specs` folder by itself, so a run during review and the one at
signing accept the same citations.

Explicit roots add canonical `source_root` and `source_head` fields to the signed
spec record. Git registration, physical identity and HEAD are checked around
validation and again under the append lock; a changed root or HEAD refuses the
record. Operator fencing and spec, plan and verdict hash checks still apply.
These fields describe validation provenance, not authority over future source
code or a claim that every working file is committed. Existing records without
the fields retain their normal interpretation.

**Live-proof allowance** (`scripts/jira/src/release/allowance.ts`): a version's
paid-proof spend allowance is a signed `allowance` row in a release's
`operator.jsonl`, with `allowance-top-up` rows adding to it.

- `release operator allowance <release> --version <v> --usd <n> --proof <KEY>...
  --decision <n> --words <text>` appends the row. It refuses, exit 2, on macOS, in
  any process with a Claude Code ancestor or `CLAUDECODE=1` in its env (run it from a
  terminal no Claude session started), and for a version the release does not
  declare. `--usd` is positive, with at most 6 decimals. Each `--proof` is a ticket key.
- `release allowance-status --version <v> --json` is read-only. It reads every
  declared release's chain and prints `{state, usd, proofs, base_id, topups,
  anchor, root, bucket, seam_moved}`. `state` is `absent`, `valid` or
  `unreadable`: a key that does not load or a row that does not verify gives
  `unreadable` with a `why`, and so does a release with a row for the version
  whose `release.json` does not verify or does not declare that version, or a row
  with no date. The last `allowance` row is the base; top-ups after it
  add to `usd` and their `proof` joins `proofs`. `anchor` counts every allowance row of
  the version and names the last. `seam_moved` is true when
  `HIMMEL_RELEASE_STATE_DIR` or `HIMMEL_RELEASE_KEY_DIR` is set, when `HOME` is not the
  passwd home, or when the release root differs from the one the passwd home's config
  resolves.

**Why:**
- The CLI is one shell call with the schema in `--help` — fewer
  input/output tokens than MCP, which fetches a verbose JSON schema
  per tool and returns full Jira response payloads.
- Dogfoods the code we ship.
- `transition` takes a status NAME (e.g. `Done`), avoiding the
  two-call MCP pattern (`getTransitionsForJiraIssue` to look up the
  numeric transition ID, then `transitionJiraIssue` with that ID).

**Mapping (CLI call ↔ the Atlassian MCP method it replaces, which is denied):**

| Op          | Plugin                                                                      | MCP                                                              |
|-------------|-----------------------------------------------------------------------------|------------------------------------------------------------------|
| Get         | `node scripts/jira/dist/index.js get HIMMEL-N` (default includes a `Description by:` line right below the heading, with everybody who wrote or changed the description, then the description body as markdown that `edit --desc-file` reads back, a `Labels:` line when the issue has any, and a `Fix versions:` line when it has any; add `--short` for header-only; `get <key...>` with two or more keys prints one batch line `\x1Ebatch`, then per key a header `\x1E<KEY> <byte length>` and exactly that many bytes of what `get <KEY>` prints, stops at the first failed key (its stderr line, exit 1), and refuses `--json` and `--short`) | `getJiraIssue`                                                   |
| List/search | `... list --jql "..."`; `... list --label <l>` filters by label (composed into the built JQL, `--jql` still wins); `... list --labels` appends each issue's labels as a trailing comma-separated column (off by default — on by default would break fixed-column consumers of the TSV output) | `searchJiraIssuesUsingJql`                                       |
| Create      | `... create --type Story --title ... --desc ... [--labels a,b] [--fix-version v1.0.0] [--affects-version v1.0.0\|current]` (project auto-loaded from `.env`; pass `--project FOO` only to override per-call; `--labels` comma-separated; `--fix-version` validated against the project's versions — a Bug without it needs a placement: `--proposed-version <v>`, `--backlog --proposed-version backlog --why <why>`, `--gate critical\|regression` or `--priority Highest` (see "Bug placement" below); `--affects-version` is validated the same way and `current` resolves to the earliest unreleased version at call time; `--size <XS..XL range>` reads the top of the range: L or above adds the `spec-required` label and prints `spec-required:` on stderr, M prints an advisory `MINERVA-SUGGEST` line after `Created <KEY>` and adds no label, smaller or no `--size` changes nothing, and an inverted or unknown size such as `L..M` or `XXL` is refused with nothing filed; `core-check` reads `spec-required` like `core`, printing `CORE <KEY> label spec-required`, or `label core` when both labels are on) | `createJiraIssue`                                                |
| Readiness   | A Bug, Task or Story filed into the station's own project (the `JIRA_PROJECT_KEY` written in `himmel.conf.local`, `himmel.conf` or the CLI checkout's `.env`, never the environment) is first judged by the dispatcher (`next-dispatchable.sh --why-ticket <P>-0`, on the text the mirror will hold). A ticket that names no file is filed all the same; a `Writes: <repo path>` line in Agent detail is read when present and never required. A filing into the declared current version gated `no-proof`, `prose-dependency` or `blocker-no-version` is filed with the label `needs-readiness`. A check that does not answer within 30 s warns and files. `release apply` of an INTAKE add into current runs the same check after its lock, adds the label and at most one `readiness-check:` comment, and never changes the ruling | (none) |
| Edit        | `... edit HIMMEL-N --append-section <file>` adds the markdown in the file to the end of the description and sends the nodes that are already there back as Jira returned them; use it to add to a ticket (mutually exclusive with `--desc`, `--description` and `--desc-file`). `... edit HIMMEL-N --title ... --desc ... [--labels a,b]` (`--labels` is FULL-REPLACE: the set becomes the complete label list — no MCP `editJiraIssue` fallback needed for labels) or `... edit HIMMEL-N --add-labels a,b` (APPENDS without reading/replacing the existing set, via Jira's atomic `update` operation; mutually exclusive with `--labels`) or `... edit HIMMEL-N --remove-labels a` (DROPS the named labels; mutually exclusive with `--labels`; with `--add-labels` both go in one atomic `update`, removes first, and a label named in both is refused before any request, so `--remove-labels residual --add-labels remainder` relabels in one call and a label another writer adds meanwhile survives); a label change that would make a ticket hold both `remainder` and a label matching `(^\|-)residual(-\|$)` (`--residual-of` included) is refused before the PUT (`<KEY> is a remainder of its parent, not a review residual; nothing changed` when the ticket is already a remainder); a ticket that already holds both is left to the edit that removes one; `... edit HIMMEL-N --fix-version v1.0.0` (FULL-REPLACE) or `--add-fix-version v1.0.0` (APPENDS via the same atomic `update` operation; mutually exclusive with `--fix-version`) — both validated against the project's versions, failing non-zero and naming the project on an unknown version name; into a frozen version either needs `--gate critical\|regression\|must:<ref>\|receipt` (or `--chief-override "<reason>"`) and appends the admissions ledger row (see Intake gate); `... edit HIMMEL-N --affects-version v1.0.0\|current` sets affectsVersion (FULL-REPLACE, same validation, read back after the PUT). An edit touching description, labels, parent or sector is refused before the PUT when it adds a ticket-standard error the ticket did not have; gaps it already had print as warnings; an unreadable ticket is refused; `... edit HIMMEL-N --phase design\|ready\|build\|sliced\|last-step\|none` swaps the one `phase:*` label in a single atomic update and reads back exactly `phase:<p>` (none: no phase label), exit 1 otherwise; `--phase` is mutually exclusive with `--labels`, `--remove-labels` and an `--add-labels` value holding a `phase:` label, and `--phase waiting` (retired: a wait is a `ticket-hold.sh` hold) or an unknown name exits 2 before any request; every create and edit route refuses a label set with two phase labels (an Epic or Subtask only warns, as for every ticket-standard finding). An edit that raises a backlog Bug to High or above, adds `security` to one, or drops the version of a High or security Bug into the backlog (`--residual-of`) is refused unless `--decision <n> --words "<text>"` names the operator decision. | `editJiraIssue`                                                  |
| Chief miss  | `bash scripts/handover/chief-kit/file-chief-miss.sh --kind wake\|relay\|go\|unowned <create args>` files a ticket about a miss of the chief's own (a missed wake, a missed relay, a missed GO, work nobody owned) through `create`, appends the label `chief-miss` to the caller's `--labels`, and comments `chief-miss kind: <kind>` on the new key. A missing or unknown kind exits 2 and files nothing. A `create --type Bug` from a chief session (`HIMMEL_CONSOLE=1`) is refused unless it carries `chief-miss` or `--not-chief-miss`; any other session or type is unchanged. `chief-miss` is a generic label beside `standalone`, `operator-directed` and `residual` (it adds no topic term to the duplicate-topic search, and the home rule still needs a parent or `standalone`). The operator counts misses with `list --jql "labels = chief-miss"`; label an older one with `edit <KEY> --add-labels chief-miss` | (none) |
| Comment     | `... comment HIMMEL-N "text"` / `... comment HIMMEL-N --edit <commentId> "text"` (replace a comment's body, PUT) | `addCommentToJiraIssue` / `addOrEditJiraIssueComment`            |
| Comments    | `... comments HIMMEL-N [--last N]` (read path; author/created/body oldest-first, ADF rendered to plain text) | (none — MCP has no comment read) |
| History     | `... history HIMMEL-N [--field <name>] [--json]` (the changelog, oldest first, one `<created>  <author>  <field>: <from> → <to>` line per changed field; `--json` prints the raw entries and ignores `--field`; `--field` keeps one field, e.g. `status` or `Fix Version`) | (none — MCP has no changelog read) |
| Attach      | `... attach HIMMEL-N file.png`                                              | (none — MCP has no attach)                                       |
| Transition  | `... transition HIMMEL-N Done` (the status is always read back; a failed read-back is reported as unconfirmed; a versionless Done close into a frozen release that never ruled the key in files the INTAKE itself with the merged PR as evidence and prints the request id, or, with no merged PR, writes no version and prints the `jira release request` line to run; exit 0 moved, 1 refused or failed, 3 closed but left with no fixVersion: a key deferred out of a frozen version, or a frozen close with no merged PR, `FAIL` on stderr; `merge-on-green.sh` counts 3 as moved and files a Done-fold request; every close into a Done-category status (Done, Closed, wont do, …) then removes the ticket's `phase:*` label, or prints `WARN <KEY> closed with phase:<p> still on it (<why>)` on stderr, with the exit codes unchanged). A `wont do`, `wont fix` or `Closed` close of a ticket not yet in a done category is refused with exit 4, with the records printed, when the ticket has an operator keep record (a verified operator-ledger row naming the key, or a comment citing an `O-v…` id), unless `--ruling <ref>` names a one-ticket disposition ref labelled `wontdo`, `wontfix` or `closed` that `rulings-in-force.sh find --ticket` prints in force, dated on or after the newest keep record; any source that is present but unreadable refuses, with or without a ruling, while a release this station holds no key for is not read at all; `--ruling` on any other close or on a done ticket, or a ref of another shape, exits 2; `--dry-run` (those three closes only) runs the checks and writes nothing. A close as `wont do`, `wont fix`, `Closed`, cancelled, duplicate or rejected (by the transition's name or the status it lands in) is also refused with exit 4 while an open proof row in the owed ledger, or a mirror ticket's `deferred -> KEY`, still points at the ticket (`close_target_guard` in `close-facts.sh`; the refusal lists each `LOST-DEFERRAL <source> -> <KEY> (<status>)`; the mirror is `TICK_TRACKER_MIRROR_DIR`, or `~/.himmel/state/jira-mirror/<PROJECT>` when it is unset or empty); `--rehome-to <KEY>` (another ticket) or `--operator-waive "<reason>"` (not both) lets the close through and prints the lines with where they went or why; a Done close is never guarded by it, and either flag on any other close exits 2. A `Runs: <what>` declaration requires `Called by:` and `Real run:` in the description or comments before Done. Put each answer on the same line, the next line of the same block or in a code block immediately below it. A placeholder such as `pending`, or a `Real run:` that says there was none, such as `not run yet`, leaves the ticket open. Missing evidence or unreadable comments needed to verify it give exit 4. `Runs: no`, `none`, `nothing` and `n/a` opt out. A script path alone or an unreadable description only produces a note. The source close of a `move` is not checked. A `Done` close of an open ticket the operator marked keep (a `keep` ledger row, or a comment citing its id) passes when a merged pull request names the ticket in its title; else it needs `--done-by <proof>` (a pull request merged into main, a commit on main, a file on main or in the state repo, or a newer ticket), which is checked and written on the ticket, and without it the close is refused with exit 4. The source close of a `move` is not asked this either. | `getTransitionsForJiraIssue` + `transitionJiraIssue` (two calls) |
| Transitions | `... transitions HIMMEL-N` (id<TAB>name per available transition) | `getTransitionsForJiraIssue`                                  |
| Move        | `... move HIMMEL-N --to-project LUNA [--type Story] [--parent <epic>\|--labels standalone] [--sector S] [--fix-version v\|--proposed-version v\|--backlog --proposed-version backlog --why W\|--gate G] [--priority P] [--target-status S] [--ruling <ref>] [--operator-waive <reason>] [--dry-run]` (a `--target-status` that drops scope on a kept source is refused before the create, exit 4, unless `--ruling <ref>` clears it as on Transition; a `--target-status` that closes the source as wont do, wont fix, Closed, cancelled, duplicate or rejected is refused before the create, exit 4, while an open proof row or a `deferred -> <source>` still points at the source, unless `--operator-waive "<reason>"` lets it through: a move files a new key the pointers do not follow, so there is no `--rehome-to` here; `--dry-run` runs this check too, `--operator-waive` on any other `--target-status` exits 2, and the close at the end does not guard a second time; the target is filed through the shared create, its checks run before either project is touched, `--dry-run` runs them too; the source epic and version are never copied; the source priority is carried unless `--priority` is given; `--backlog` on a High or security source Bug needs `--decision` and `--words`; then copy comments and close the source with a read-back). | (none — Jira Cloud REST API has no direct project-change endpoint) |
| Projects    | `... projects` / `... project-create ...`                                   | `getVisibleJiraProjects` / no equivalent for create              |
| Live test   | `... live-test --json [--candidate KEY] [--require] [--mark own=KEY]` (a live-test worker runs `--mark own=<KEY>` first and then `--require` before writing, stopping if either refuses; `--mark` records the live-test mark for the calling session, which can only narrow it and is never taken back, and refuses with no session id or absolute config dir; `--require` exits 1 in a session without a readable mark; prints `context`, `own_keys`, `test_project` and `problem`: the station's `JIRA_TEST_PROJECT` read from `himmel.conf.local` then `himmel.conf`, or `--candidate` validated instead; a work project or a bad key gives `test_project: null` with the reason. The doctor's C96 row, gen-briefs and `himmelctl config set jira.testProject` call it) | (none) |
| Link        | `... link HIMMEL-A HIMMEL-B` (Relates, the default; case-insensitive `--type`, validated against the live type list). Blocks is explicit: `link A --blocks B` (A blocks B) and `link A --blocked-by B` (A is blocked by B); the bare two-key form is refused for Blocks, because the first key is the blocker (`link A B --type Blocks` stores "A blocks B") and callers often expect the reverse; the explicit flags state the direction. The output prints the stored relation (`Linked: A blocks B`), matching `links` and the Jira UI. `scripts/jira/audit-blocks-links.mjs` is a read-only TSV audit of open-ticket Blocks links with proposed flips | `createIssueLink` (+ `getIssueLinkTypes` for the type list) |
| Links       | `... links HIMMEL-N` (lists id, type, canonical `inward=` / `outward=` keys, and the relation from the queried issue) | `getJiraIssue` with the `issuelinks` field |
| Unlink      | `... unlink HIMMEL-INWARD HIMMEL-OUTWARD [--type Relates]` (resolves the REST id from the directed pair and refuses ambiguous matches) | (none — use `DELETE /rest/api/3/issueLink/{id}`) |
| Assign      | `... assign HIMMEL-N <email\|accountId>` (`-`/`unassigned` clears, `auto` = default assignee; email → accountId via `/user/search`) | `editJiraIssue` (assignee field) |
| Attachments | `... attachments HIMMEL-N` (list) / `... download HIMMEL-N [id] [--all] [--out dir]` | (none — MCP has no attachment download) |
| Worklog     | `... worklog add HIMMEL-N --time 1h [--comment ...]` / `... worklog list HIMMEL-N` | `addWorklogToJiraIssue` (no list) |
| Watchers    | `... watch HIMMEL-N [user]` / `... unwatch HIMMEL-N [user]` / `... watchers HIMMEL-N` | (none) |
| Sprint      | `... boards` / `... sprints [--board N]` / `... sprint HIMMEL-N <sprintId\|backlog>` (Agile API `/rest/agile/1.0`; `JIRA_BOARD_ID` default) | (none — MCP has no Agile-board ops) |
| Sector      | `... edit HIMMEL-N --sector "Ship loop"` (single-select custom field named by `jira.sectorField` in `~/.himmel/config.json`, opt-in via `... sector setup`; case-insensitive against the live option list, unknown option refused, value read back after the PUT) / `... edit-batch --file <tsv>` (columns `key`, `sector`; prints one `key<TAB>sector<TAB>set\|unchanged\|failed[<TAB>reason]` row per input row; a failed row never aborts, exit 1 if any failed; re-running is idempotent). `get` prints a `Sector:` line. | (none) |
| Versions    | `... versions` / `... version-create <name> [--start-date YYYY-MM-DD] [--release-date YYYY-MM-DD] [--released] [--description ...]` / `... version-edit <name> [--name <new>] [--start-date] [--release-date] [--description]` (`--name` renames in place; `version-create` and `--name` refuse a non-semver name - only `vX.Y.Z` or `vX.Y.Z-pre.N`) / `... version-release <name> [--date YYYY-MM-DD]` / `... version-archive <name> [--unarchive] [--force]` (REST `PUT /version/{id}` `archived`, refused while `relatedIssueCounts` shows issues unless `--force`; MCP twin `manageJiraProjectVersion` action=archive) / `... version-move <name> --after <name>\|--position First\|Last` (REST `POST /version/{id}/move`) / `... affects-version HIMMEL-N --add\|--remove <name\|current>` (the `update.versions` add/remove verbs, same validation; `current` = earliest unreleased version) / `... fix-version HIMMEL-N --add\|--remove <name> [--gate G] [--chief-override R]` (REST `/project/{key}/versions`, `/version`, and the issue `update.fixVersions` add/remove verbs, so other versions on the ticket are untouched) | `manageJiraProjectVersion` action=archive for `version-archive`; no other version op has an MCP twin |
| Freeze      | `... version-freeze <name> [--at YYYY-MM-DD] [--keys-file <path>] [--dry-run]` (writes `frozen: <date>` and `frozen-keys: A,B` into the version description and labels the set `scope-<name>`; the set is the version's open tickets, or the `--keys-file` list (one key per line, `#` comments) for a freeze that happened before the tool; refused on an already-frozen version) / `... version-ready <name> [--sha <40-hex>] [--out <path>] [--chief-override <row-id> "<reason>"]...` (prints the checks before a cut as tab-separated `PASS`/`FAIL` rows: `frozen-set` on an unfrozen version no open member, on a frozen one every frozen key Done or deferred from this version (label `deferred` plus a deferral ledger row for it) and every key in the version but not in the frozen list either carrying an admission ledger row or Done (a Done key with no row is a Done-fold; any other without a row is a leak and fails the row), `no-blocker-bug` no open Highest- or High-priority, or `critical`/`blocker`/`v1-blocker`-labelled, Bug in the version, `station-adhoc` no open ticket labelled `station-adhoc` in the version, `main-ci` the newest run, by run number, of each workflow and event green at `--sha <40-hex, lowercase>` (else at main's head), `done-fold` every Done frozen key still carries the version (it passes on an unfrozen version and says it checks nothing), `promise-proof` every sentence of `<bucket>/specs/versions/<name>-promise.tsv` is `shown_true` with a proof that is not blank or a placeholder (a missing or malformed record fails), `owed-steps` no open `owe.sh list` row keyed to a member of the version, notify rows aside (a missing `owed.jsonl` fails); then `frozen-open`, `admitted-after-freeze` and `done-folded` counts, one `admitted<TAB><key><TAB><reason>[<TAB><by>]` line per ruled admission, and every ledger override/deferral; exit 1 when a row FAILs after overrides, else 0; it gates on no count and prints no roll date; `--out <path>` needs `--sha`, refuses `--chief-override`, and also writes the rows, then `sha=`, `at=` (advisory, nothing reads it) and a last `exit=` line, the file READY row 3 reads) / `... version-admit <KEY> --version <name> --reason "<why>" --by <rm-session>` (records a release-manager admission as an `rm-admit` ledger row) / `... version-defer <KEY> --version <name> --reason "<why>" [--to <version>]` (with `--to`, first adds that version through the intake gate, so a refused target leaves the ticket where it was; then removes the source version, read back, and takes the target off again if the source stays on; then labels `deferred` and records the deferral). `--chief-override` is per row and repeatable, each overridden row gets its own ledger row; it and `version-admit` and `version-defer` need `HIMMEL_CONSOLE=1` (the same marker as `create --chief-override`) and a non-blank reason; every row lands in the admissions ledger (`$HANDOVER_DIR/admissions-ledger.jsonl`, `HIMMEL_ADMISSIONS_LEDGER` overrides) | (none) |
| Mirror      | `... mirror [--full] [--status [--json]] [--repair] [--qmd] [--root DIR]` (read-only Jira → one `<KEY>.md` per issue under `~/.himmel/state/jira-mirror/<PROJECT>/`, first run full backfill, later runs `updated >=` cursor; a live key with no local file is fetched by key (at most 50 a run) before the run decides it is incomplete; an incomplete cursor records `repair: incremental\|full`, and only `full` forces the next run to be a full backfill; `--qmd` registers/re-embeds the `jira-himmel` qmd collection, non-fatal; `--status` prints mirror age, no network, and `--status --json` prints the cursor state (`complete` yes/no/none, `repair`, `lastSync`, `project`, `next`, `repairable`); `--repair` runs one incremental repair when the cursor says one is due and never a full backfill (it prints `repair: <reason>` and exits 3 when it cannot, 0 when none is needed); a failed or short key listing deletes nothing. Where a mirror exists, every write through the CLI (create, edit, transition, comment, link, unlink, fix version, attach) re-gets the written ticket(s) and rewrites their files at once, within 10 s, without moving the cursor; a failed refresh warns on stderr and leaves the write's result alone. Writes made elsewhere arrive with the station pulse's `jira_copy` step, every 15 minutes) | (none) |
| Roadmap     | `... roadmap fields [--json]` / `... roadmap set HIMMEL-N [--readiness 0-4] [--theme T] [--goals G1,G3] [--impact 1-5] [--alignment N] [--effort XS\|S\|M\|L\|XL [--guard]] [--audit-date D] [--audit-evidence URL] [--close-candidate yes\|no] [--no-roi]` / `... roadmap get HIMMEL-N` (prints `declared readiness N (source jira); evidence <state>`, the state one of declared, linked, verified, stale or unknown; verified only from a passing spec check, never from a score or a URL) / `... roadmap export --out F.json` / `... roadmap sync-sprints [--board N] [--dry-run]` (`--theme` is the retired Theme field: it is always refused, naming `edit --sector`; the config-ui Roadmap and Kanban group by Sector (the mirror's `sector:` line, the old `theme-*` label as the fallback, "no sector" for neither) and a card's select writes the Sector with `edit --sector`, never a theme label; fields resolved by name, ROI = impact × alignment × confidence ÷ effort recomputed after every set; `sync-sprints` gives each dated unreleased fixVersion a same-named sprint carrying its dates and moves its open issues in — an issue on several dated versions goes to the earliest-releasing one — and `--dry-run` exits 1 on drift) | (none) |
| Rank        | `... rank HIMMEL-N --before\|--after HIMMEL-M` / `... rank --file order.txt` (Agile `PUT /issue/rank`, the file ranks top-down in chunks of 50) | (none) |
| Resolution  | `... resolution HIMMEL-N` (re-runs the current status's self-transition so the workflow post-function sets or clears the resolution — resolution is not on the edit screen) | (none) |
| Release     | `... release state <R> [--json]` (exit 3 when not OK; `state` and `release drift` also list stranded dependencies, an open ticket in a version that waits, by `Blocks` link or recorded remainder, on one in a later or no version, with its chunk; report only, `drift`'s exit code ignores them) / `... release request <R> --verb INTAKE\|REVERSION\|DISCHARGE --key K --to <v\|backlog> --why ...` (refuses a placeholder why, an INTAKE for a closed key outside the release unless `--evidence '{"pr":N}'` names its merged PR, and a REVERSION/DISCHARGE from a version the mirror does not hold the key in) / `... release withdraw <R> --req Q --reason ... [--by O-id]` (retires a pending request; `--by` names the operator decision row covering its key; an operator decision also withdraws the pending requests it contradicts) / `... release rm-run <R>` (rules every request by the door's rules; `release claim` and `release rule` are parked and refuse) / `... release apply <R> <R-id>` (fixVersions write, readback, receipt comment; idempotent) / `... release lease acquire\|release <R>` / `... release operator bridge-words <R> [--max N] [--dry-run]` (records the operator's checked Telegram line on each ticket the bridge filed; exit 3 on any refusal) / `... release operator declare\|freeze\|decision\|takeover <R> ...` (refused inside a spawned worker, the release manager or a Telegram bridge session, or any process they started: the fence reads its markers from each ancestor's start-up env and refuses until the poller has written `host-ns`; see `operatorFence` in `enforcement.md`). Signed, hash-chained state under `$HANDOVER_DIR/<user>/<repo>/release/<R>/`; the release manager's verbs: `himmel-ops:release-manager` | MCP tool `release` (`sub` = state, request, claim, rule, apply, lease-acquire, lease-release; the operator verbs are CLI-only) |

**Mirror count check.** `JIRA_PROJECT_KEY=HIMMEL bash scripts/handover/chief-kit/version-counts-check.sh [<version>...]`
prints, per unreleased version, the open count from `jira list --jql` beside the same count read from
the mirror, and a `residual-regex` pair (a label matching `(^|-)residual(-|$)`, the board and tick rule)
shown beside it, never as a version size. Run it before quoting a per-version size. The verdict is on
open only: exit 0 SAME, 1 DIFF, 2 bad input or an unreadable source. It is read-only.

**CLI-only routing.** `block-backend-tier.sh` denies every Atlassian MCP
method whose name says Jira, or that its verb map names, reads included, and
an `execute*` wrapper around one. The denial message depends on the verb:

- a mapped verb the CLI has: it prints the absolute CLI replacement
  (`node <primary>/scripts/jira/dist/index.js <verb> ...`);
- an unmapped verb, or one the CLI lacks (custom-field discovery,
  `lookupJiraAccountId`): it prints "unsupported, extend the CLI". There is no
  MCP or raw-REST fallback; add the verb;
- a CLI that is not built, or cannot list its verbs: it denies with the build
  command, never failing open.

The verb check introspects the CLI (`node …/index.js --list-commands`)
against a small verb→MCP-method map, so it tracks this table. `MCP_JIRA_OK=1`
(or `MCP_ALL_OK=1`) in the launching shell is the bypass for a genuine
carve-out. Confluence is unchanged: it has a sibling CLI (see below) and keeps
its `cli, api, mcp` chain.

**The `jira mcp` bridge.** `node scripts/jira/dist/index.js mcp` serves an MCP
server for external clients. It is a thin bridge over the CLI, not a second
implementation: each tool (`get`, `create`, `list`, `transition`,
`transitions`, `comment`, `attach`, `edit`, `projects`, `project-create`,
`roadmap-set`, `roadmap-get`, `rank`, `release`) runs one fixed CLI verb as a
child process with an argument array (`scripts/jira/src/mcp-cli.ts`, no
shell, credentials only in the child's environment). The bridge makes no Jira
call and holds no rule of its own, so it has no independent write: an MCP call
is refused, PARTIAL or confirmed exactly as the same CLI call. A nonzero CLI
exit becomes an MCP error carrying the CLI's stderr; a success returns the
CLI's stdout plus its warnings. The `create` tool carries the placement fields
the CLI needs (`parent`, `labels`, `sector`, `fixVersion`, `proposedVersion`,
`backlog`, `why`, `gate`, `priority`). A CLI that is not built refuses before
anything is sent. Himmel's own agents use the CLI directly.

**Write outcomes.** Every CLI write ends in one of four classes:

- **Refused before writes.** A check failed and nothing was written: no issue,
  comment, link or ledger row. `create` and `move` run every
  check (body against the final labels, title, sector, home, placement,
  version gates, INTAKE preflight) before the first write; `edit` checks the
  edited result before its PUT. `create --check` runs those checks and the
  read-only lookups they need, then exits 0 (would file) or 1 (would be refused)
  with no write request and no ledger row.
- **PARTIAL.** Jira holds the ticket, but a later step failed. The message
  names the key and the steps still owed
  (`PARTIAL: Created <KEY> but <step> failed ...; still owed: ...`). Finish
  those by hand; do not re-run `create`.
- **OUTCOME UNKNOWN.** The create request was sent but its answer was lost.
  The ticket may exist. Search for its title before filing again; `create` is
  never retried.
- **Confirmed.** The write landed and was read back: `Created <KEY>` for a
  create, the status for a transition, the field for an edit.

Boundaries: the guarantee covers writes made through this CLI (and so through
the bridge). A direct Jira UI or REST writer, and a concurrent external edit
between a check and its write, are outside it. A read-back detects a change
that did not land; it does not prevent one.

Details: `projectKey()` in `scripts/jira/src/client.ts` (no fallback key) and `scripts/setup.sh --help` (`--with-jira`, step 0.4).

**Do NOT pass `--project` or export `JIRA_*`, from any cwd.** The CLI loads
its `.env` at startup from its own install path (the checkout that holds
`scripts/jira/dist`), never from the cwd; a worktree install, which has no
`.env` of its own, falls back to the primary checkout and then to
`HIMMEL_REPO`. The values go into `process.env` (never clobbering an
already-set var). So `JIRA_BASE_URL / JIRA_EMAIL / JIRA_API_TOKEN /
JIRA_PROJECT_KEY / JIRA_CLOUD_ID` are all picked up automatically — `node
<himmel>/scripts/jira/dist/index.js list` works with an empty shell
environment, from the himmel checkout or any other repo.
A `JIRA_PROJECT_KEY` *unset in your shell* is irrelevant and is **not**
the cause of a `projectKey()` error; check the repo-root `.env` instead.
Only pass `--project FOO` for a one-off call against a different project.

**A project can have a Jira of its own.** When `.himmel/project.conf.local` or `.himmel/project.conf`
of the project names `JIRA_BASE_URL` or `JIRA_EMAIL`, address, email and key all come from that
project, never from the settings of the computer. The key is saved for the project on the keys page,
in one entry with the host of the address (`<host> <key>`), and goes only to that host: when the file names another
address later, nothing is sent until a key is saved for it. With one of the three missing the
command stops and says which. `jira config` in the project's folder shows what it uses. The
environment goes first only when it has address, email and key together. A shell script that loads
its settings with `load_dotenv` gets the address and the email of such a project, but no Jira key:
only the jira command uses it.

## Optional deterministic ticket-body normalization

Before `create --desc-file`, ticket-standard offers a local punctuation pass,
not a model rewrite. No model or plugin is invoked; a skipped pass never blocks
filing. Keep `draft.md`, generate a separate candidate, and only check that
candidate if normalization exits successfully:

```bash
python3 -I marketplace/plugins/himmel-ops/scripts/humanizer-facts.py --normalize draft.md normalized.md
bash marketplace/plugins/himmel-ops/scripts/ticket-standard-check.sh --type Task --sector "Ship loop" --draft draft.md --rewrite normalized.md
```

Leading bold/code labels get a colon instead of a spaced em/en dash; other
spaced dashes become commas and curly quotes become straight. Banned words are
advisory warnings only, never substitutions. No claims or connectives are added.
If a protected literal would change, normalization refuses and writes nothing;
use the original. The checker also falls back to `draft.md` when a candidate is
unreadable or unsafe, or Python is unavailable. Only file `normalized.md` after
normalization succeeds, `humanizer: accepted` and `ok:`; otherwise file the passing
original. The original is never modified. Literal checks preserve ticket keys,
numbers, file names, inline code, fenced/indented code and bare command lines.
Mark other commands as code. Changed counts, including additions, are refused,
but meaning still needs diff review. Record skipped/kept/dropped passages in the
filing note, not in the ticket's plain block.

## Gotchas

**The site URL has one source: the CLI.** `jira config` prints every Jira setting
(`JIRA_BASE_URL`, project key, email, token) with where it came from; email and token show
only as set or not set plus the source kind. `get`, `edit`, `transition` and `move` print a
`browse: <site>/browse/<KEY>` line. Never read `.env` or call the Atlassian MCP to find it.

**Under a live test a write leaves only for the test project.** A live-test worker first runs
`live-test --mark own=<KEY>` and then `live-test --require` before writing, stopping if either
refuses. A CLI process in a marked session, carrying `HIMMEL_JIRA_LIVE_TEST`, or running under a
claude launched with it (a live-test brief), has every
Jira write checked before it is sent (a loopback or `.invalid` Jira is never checked): it must go
to the station's own Jira and target only `JIRA_TEST_PROJECT`, or the brief's
own tickets on an issue-scoped route. Anything else fails with `jira: live-test write refused:`
and nothing is posted: no valid test project configured (fix: `himmelctl config set
jira.testProject <KEY>`), another Jira instance, a route the guard cannot tie to one project, or
a target in another project. Reads are never refused. Unmarked sessions are not checked.

**`transition <key> <numeric-id>` is a vacuous success.** `transitions <key>`
lists numeric IDs for reading, not for passing back to `transition` — `transition`
takes the status **name** as its positional arg (`transition HIMMEL-N Done`).
Passing the numeric ID back can print a plausible-looking path (e.g.
`- In Progress` / `- Done`) and still leave the ticket in its original status.
Always pass the NAME, and always re-`get` the ticket afterward to verify the
status actually changed — the printed path is not the artifact.

<!-- mem:0331f73f49e9 -->
**`--desc-file`/`--comment-file` bodies are markdown, and Jira wiki markup
corrupts them.** These flags are parsed as markdown → ADF. Writing Jira wiki
markup (`h2.`, `||header||`, `{code}`, `{{mono}}`) does not render — the
tokens come through literally and tables collapse to one unreadable line.
An underscore inside a word (`HIMMEL_REPO`) stays; `_word_` and `*word*` on
their own are italic, and a backslash (`\_`, `\*`) keeps the character. Use
`##`, fenced code blocks, and backtick every identifier. `edit --desc-file`
repairs a corrupted body in place.

**What survives `get`, then `edit --desc-file`.** Headings, paragraphs, flat
lists, code blocks, inline code, bold, italic and links come back the same.
Markdown bodies have no form for the rest, so a nested list becomes flat, a
table, panel or mention becomes plain text, a line break inside a paragraph
becomes a space, a paragraph that is only a section name (`Proof:`) becomes that
heading, and a rule or image is lost. To add to a ticket, use
`edit --append-section <file>`, which leaves the existing body alone.

**Ticket shape: a plain block, a Plan, a DoD, a Proof, then Agent detail.** Every
ticket body carries seven headed sections: three short ones anyone can read
without knowing the code, a Plan, a DoD, a Proof, and one section for the agent
doing the work (the lint checks that all seven are present and non-empty, and that
Plan and DoD each hold a real list line, not their order):

The operator rarely reads a ticket, so its first line is the one he would: plain
words, no keys, no "nothing needed from you". Every section after it is for the agent
and stays in full; one sentence is enough only when it is clear on its own
(`docs/internals/operator-voice.md`, rule 10).

```markdown
## Impact
<one plain line: what changes for him, and why it matters; then who notices, and what they see today: no file paths>

## What
<what we change, in one or two sentences>

## Why
<why it is worth doing now>

## Plan
1. <one to five bounded steps, each naming the surface it touches>

## DoD
- <one to five checkable results: a test, a command and its output, a doc section, a Jira state>

## Proof
<the named evidence that shows it works>

## Agent detail
<the repo paths it writes, on a line that starts with Writes; then contract, suites>
```

- **Impact / What / Why:** the plain block.
- **Plan:** one to five bounded steps, each naming the surface it touches. A
  spike's plan starts with "Investigate", and its DoD is a written finding.
- **DoD:** one to five checkable results, each observable: a test that fails
  before and passes after, a command and its expected output, a doc section that
  exists, or a Jira state. "Works", "fixed" or "better" alone does not count.
- **Proof:** the named evidence, per kind: an end-to-end run or a POC for a
  feature, a RED row plus a negative control for a guard, the check that would
  have caught it for hygiene.
- **Agent detail:** the repo paths the work writes, on a line that starts with `Writes:` when known (`Writes: none (no code)` when it writes no code; a ticket whose text names no file is still filed and listed with an unknown scope), then contract and suites.

A follow-up ticket (from a review, a deferral or a worker) names its source PR or
ticket in Why, and its DoD must differ from the parent's.

One ticket policy enforces it in code:
`marketplace/plugins/himmel-ops/scripts/ticket-policy.mjs`, run by both
`ticket-standard-check.sh` (through `ticket-policy-cli.mjs`) and the Jira CLI
(`scripts/jira/src/plain-block.ts` wraps it). A body missing any of the seven
headings, or with one empty, is refused with the missing names and this
template. The rules:

- A section is a `## ` heading matched by its words (or an ADF heading node for
  `--adf-file`). A bare line that is exactly a section name is that heading (Jira renders heading nodes back that way, and markdownToAdf writes such a line as a heading); a bold line is never a heading.
- Plan and DoD each need at least one bullet or numbered line that is not a
  placeholder. TODO, TBD, TBC, N/A, none, an ellipsis, `?` and a line that is
  only an `<angle hint>` never count, so the printed skeleton never files as is.
- Fenced code never makes a heading, a list item, a `Metric:` line or an
  `Edges:` line.
- A `Bug` carries one line in `## Proof`, outside code:
  `Repro: reproduced — <command and observed failure>` or
  `Repro: unverified — <why>` (a hyphen also separates). `create` refuses a Bug
  without it, and two different verdicts are refused. `unverified` adds the label
  `needs-repro`. `edit` never asks an existing Bug for the line.
- A ticket labelled `ci`, `guard`, `guardrail`, `stability` or `flake` (or a
  `ci-`/`guard-` variant) needs a `Metric:` line. `create` checks the labels it
  will actually write, so an added label counts.
- A Plan naming two or more ticket keys, prior-art keys included, needs
  `Edges: <A> blocks <B> (hard|soft)` or `Edges: none`. A heading-style or
  next-line Edges counts; an ellipsis value does not.

Explicit exemptions: an `Epic` and a `Subtask` only **warn** (on stderr) and
are filed anyway; a body-less create of any other type is refused like a body
without the block. `edit` that touches the description, labels, parent or
sector may not add a new violation (see "Write outcomes" above), so a legacy
ticket can be repaired one piece at a time.

Writing rules, adopted from the roadmap pipeline's plain-language ruling
(frame §18, luna vault): write for someone who has never read the
code; prefer "the merge check can pass even when a test never ran" over a
script-and-exit-code phrasing; no rubric terms or internal jargon without a
gloss; say plainly when a ticket is internal-only ("Internal: ..."); keep the
ticket's own facts and invent no impact. The roadmap tracker reads the
`Impact` section as a card's impact line (`tracker.py`), falling back to the
older stage-1 explain sidecar when a ticket has none.

**Ticket title: system tickets name their sector, user-facing tickets are a plain sentence.**
A title is one of two kinds:

- **System:** `<Sector>: <the result>`, for example `Ship loop: merge waits for the
  signed GO`. The sector is one of the Sector field's values (Fleet orchestration,
  Ship loop, Safety & enforcement, Cost & efficiency, Visibility, Quality & proof,
  Deployment, Knowledge & steering, Planning & tracking).
- **User-facing:** a short plain sentence of what the user can now do, for example
  `See which tickets are system work`.

Neither kind carries a commit prefix (`feat(x):`), a ticket id, or an internal name
(a `--flag`, a `field_name`, a file path, backticked code), and a title stays at most
90 characters. A system title needs a result after the sector, and a capitalised
`Name:` opening that is not one of the Sector options is flagged. `create` checks this for a Task, Story or Bug and **warns** with the
template on stderr (the MCP tool appends the warning to its reply); it never
refuses, and an Epic or Subtask is not checked. The check is `titleVerdict` in
`scripts/jira/src/plain-block.ts`. Existing titles are retitled in batches
the chief approves, with `edit --title`, never in bulk without that approval.

**Set priority at filing.** `create --priority <name>` sets the Jira
priority field (a Highest Bug is also placed in the active version), and
`edit <key> --priority <name>` changes it later. A priority stated only in
the body text leaves the field empty and the ticket unsorted in any priority
view.

**A bare literal `JIRA_PROJECT_KEY=<KEY>` env-prefix is the ONE approvable
non-locale prefix.** `JIRA_PROJECT_KEY=HIMMEL node <repo-root>/scripts/jira/dist/index.js
comment HIMMEL-N --comment-file f.md` auto-approves exactly like the bare form;
`--project <KEY>` remains the plain way to target another project. The innocuous
locale/timezone prefixes (`LANG`, `LANGUAGE`, `LC_*`, `TZ`) stay approvable beside
it. Any OTHER
`VAR=value` prefix (or a quoted / `$VAR` / `$(…)` key) makes the permission
matcher bail, and `block-jira-compound-write` refuses it, naming the prefix.

**A worktree lacks `dist/` — invoke by absolute path from the primary
checkout.** `scripts/jira/dist/index.js` is an untracked build artifact that
only exists in the primary checkout. Running the CLI relative from a
worktree fails `MODULE_NOT_FOUND` and can silently fail a `create`. Always
invoke `node <repo-root>/scripts/jira/dist/index.js <op>` by absolute path,
never the global `jira` shim.

## Versions mirror the GitHub release tags

Jira's version field (`fixVersions`, multi-valued) mirrors the GitHub release
tags: one Jira version per published tag, same name (`v0.3.0-pre.6`), released,
dated with the release date, a pre-release noted in the description. On top of
that, **`v1.0.0` = Linux GA** is a hand-made, unreleased version whose scope is
the reconciled v1 milestone ticket list — *in addition to* any tag version a
ticket carries.

**Adding a release's version (part of cutting a release).** After the tag and
its GitHub release are published, from the primary checkout (`dist/` built):

```bash
node scripts/jira/sync-versions.mjs --dry-run --project HIMMEL   # report only
node scripts/jira/sync-versions.mjs --apply --project HIMMEL     # write
```

The sync is idempotent: it creates the missing versions, then for every merged
PR it takes the **first** tag containing the PR's merge commit and adds that
version to every `[HIMMEL-N]` key in the PR title (a PR in no tag is left
alone). It needs `gh`, the tags in the local clone (`git fetch --tags`) and a
built `dist/`; it prints counts plus any key a PR cites that Jira lacks. Only
tag versions (and `v1.0.0` under `--v1-keys`) are ever created or released.

**v1.0.0 scope.** `--v1-keys <file>` (one key per line, `#` comments allowed)
creates `v1.0.0` if missing and adds it to those tickets. It is add-only: a
ticket dropped from the list keeps `v1.0.0` until you remove it by hand. The
list is a file, not code, because the v1 definition has moved before. New
v1-scoped work outside a sync run, or dropping a ticket from v1:
`node <repo-root>/scripts/jira/dist/index.js fix-version HIMMEL-N --add v1.0.0`
(`--remove` to drop it).

The sync reads reachability from the tags of the clone it runs in, so it must
run from a clone of the repo whose releases it lists (`--repo` must match), and
`--apply` refuses when a tag is missing locally (`git fetch --tags`). The tag of
a hidden (draft) release counts too: without it, its PRs would move to the next
visible version.

**Ticket home.** `create` refuses a Task, Story or
Bug with neither `--parent <epic>` nor `--labels standalone`, and, when Sector is
configured, with no `--sector` (matched case-insensitively against the field's
live option list); the refusal names the missing field, the valid options and
the opt-out. An Epic or Subtask only warns. The MCP `create` takes the same
`sector` argument. The check is `homeVerdict` in `scripts/jira/src/plain-block.ts`.
Rollout: the rule goes live on a station when `himmel-update` rebuilds
`scripts/jira/dist`; until then a stale `dist/` still files without a Sector.

Details: `titleSector` in `scripts/jira/src/plain-block.ts`, `sectorForCreate` in `scripts/jira/src/commands/create.ts`, and `scripts/jira/empty-sector-check.sh` (read-only list of open tickets with an empty Sector).

**Sector is opt-in.** The field is a custom Jira field, so its id
is config, not code: `jira.sectorField` in `~/.himmel/config.json` (the
`JIRA_SECTOR_FIELD` env var overrides it). Absent or `none` means no
Sector check and no Sector field sent (a stray `--sector` on `create` warns and
is ignored; `edit --sector` and `edit-batch` refuse). Set, the options come live
from the field's contexts (`GET /field/<id>/context`, then `.../option`; cached
five minutes), not from a list in code. Once you have changed your area list
(`jira sector areas`), that list is what `create`, `edit` and the title check accept, and
the status page's Sector picker offers; Jira still refuses a value the field does not list. `jira sector setup [--dry-run] [--yes]
[--sectors "A,B,C"]` explains what a sector is, proposes your area list (nine defaults until you change it with `jira sector areas list|add|remove|rename`), creates
the single-select field with its options, adds it to the default screen and
prints the `jira.sectorField` config.json snippet (it never writes the file;
config.json writes are operator-only); `--opt-out` prints the `none` snippet. With no
Sector configured the release manager's prompt allows a null sector, a ruling without one carries
`sector=none` and applies; `release rule --sector` (and the MCP `sector`) is optional unless a field
is configured. Configured, a ruling
without a sector is refused (`REFUSED <req>: release rule: a ruling without a sector refuses`, the request
is closed and a re-filed one gets a new id) and the door gets the same refusal when `rm-run` applies a sectorless ruling (`rule-apply.ts`), so `rm-run` prints
`REFUSED`; the parked model judge instead HOLDs a sectorless request (nothing is ruled: a
version-repair request is set aside as held, any other request stays claimed). A missing config.json or an absent
`jira.sectorField` means sectors are off; malformed JSON or a non-string value throws instead. Code:
`scripts/jira/src/commands/sector.ts` (config + options) and `sector-setup.ts`.

**Placement at filing.** `create` places a Bug, Task or Story with no explicit placement by the four rules, through
`placeByRules` (`scripts/jira/src/release/filing-rules.ts`, the function the door calls too), and writes the version in the
create POST: an operator ask (the `operator-directed` label, the bridge pointer, or the operator's verified `--decision` and
`--words`) goes to the version it names, else current; a `--remainder` follow-up goes to its parent's declared version;
High and Highest go to current; anything else goes to the backlog (the status Backlog, no INTAKE). In a frozen current a
filer-set label (`red-main`, `regression`, `update-item`, `user-facing` on a Bug), `--gate critical|regression` and an ordinary
follow-up of a current parent only propose: the ticket is filed with no version, the label `proposed-<current>` and an INTAKE
whose evidence carries the `rules:*` ground, and the chief or the operator's words place it. On a `--residual-of` a gate or
label only proposes, frozen or not. `--proposed-version <v>` names a version only for an operator ask; on any other ticket it
places nothing and create says so on stderr. Every placement prints `jira: placed <KEY> in <v|backlog> by <ground> (<reason>)`.
Create's own explicit placements skip the rules: `--backlog` (with `--proposed-version backlog` and `--why`; the status
Backlog only), `--fix-version` with its gate or chief override, `--gate must:<ref>` and `--gate receipt` (the earliest
unreleased version, an admissions row with no kind), `--blocks`/`--split-from` inheritance, a Done parent in an unfrozen
current (`create-followup`) and a test project. `--proposed-version` cannot be combined with `--fix-version` or `--gate`,
applies to a Bug, Task or Story only, and a named version must exist and be unreleased.
A follow-up carries one of two labels: `--follow-up-of <key> --remainder` stamps `remainder` (the parent's own unfinished
ask, which the parent cannot close without), and `--follow-up-of` without `--remainder` or `--residual-of` stamps
`residual` (a review extra beyond the parent's ask). A filing whose labels would hold `remainder` and a label matching
`(^|-)residual(-|$)` (for example `--labels remainder` without `--remainder`, or `--remainder --labels residual-depth-1`)
is refused before any Jira call.
Everything refuses before the POST: a release declaration that cannot be read or several that name the project; a declared
current that differs from Jira's earliest unreleased version; a ledger and a Jira `frozen:` line that disagree; a
`--follow-up-of` parent that cannot be read; an operator ask naming an undeclared version; operator words that fail
`operatorFence` or `decisionWords`; an admissions ledger that cannot take the `filed` row. A project no declaration names
runs the rules on Jira alone (current is the earliest unreleased version, frozen is its `frozen:` line); there are no
words, no `filed` row, and a proposal is refused naming `--fix-version --chief-override` and `--gate must:<ref>`.
After the POST the write order is the operator record (words given: op `add` into the version, `none` for the backlog),
then the `filed` admissions row that cites it, then the links; a failed step leaves the later ones named in `PARTIAL`. The
journal writer is `create-rules`, `machine: false`, so a lost record is held for the chief and never re-admitted. An
operator ask filed with `--backlog` needs `--decision` and `--words`, as a High or security ticket does.
`--follow-up-of <KEY>` reads the parent's status, fixVersions and priority first. A Done parent in the current, unfrozen
version files the follow-up into it at the parent's priority (the caller's `--priority` wins), linked with `relates`
(`create-followup`); any other open or closed parent in the current version makes the follow-up a proposal whose why
states only facts (parent, status, version).
A proposal is the only filing that queues an INTAKE: it is refused before the POST when no release can take it (a
placeholder why, the state unreadable), and an INTAKE that fails after the POST leaves the key on stdout, says
`PARTIAL: Created <KEY> but INTAKE not queued` and exits 1. The release root comes from the CLI's own checkout, never the
caller's cwd. `edit`'s depth-2 drop only warns, and says so when no release is declared.
No count of what a version holds refuses, labels, redirects or displaces a filing, and no resident is moved out to make
room for it.
`next-dispatchable.sh` counts the open versionless operator-directed, High+ Bug, `scope-<version>`, `proposed-<earliest version>`
and worker-held tickets (a key in Backlog, or in To Do with the legacy label, is left out) and prints `# pool=<n>/<top>,INTAKE:<m>` (never a bare LOW) with a
`# intake <m> for <version>: <keys>` line; the waiter's WAKE text names them and the INTAKE command.
`create --priority <name>` sets the Jira priority. There is no date cutoff (the v1 bug freeze was removed) and the release gate is the `v1-blocker` label and priority.

**Override and admissions ledger.** `create --fix-version <v>
--chief-override "<reason>"` is honoured only with `HIMMEL_CONSOLE=1` set, a
non-empty reason and a ledger that can take an append (`HANDOVER_DIR`, or
`HIMMEL_ADMISSIONS_LEDGER`); any miss, including an unwritable ledger, refuses
before the ticket is filed. After
the create it appends one JSON row `{ts, version, key, gate|kind, actor, reason}`
(`kind: "override"`) to `$HANDOVER_DIR/admissions-ledger.jsonl`. The marker is
spoofable by any same-uid caller (a known ceiling; the upgrade path is the release manager's signed state). Code:
`scripts/jira/src/commands/admissions-ledger.ts` (among its exports
`appendAdmission(row)`, `readAdmissions(version?)` and the preflight
`assertAdmissionsWritable()`).

**Intake gate for a frozen version.** A version whose description
has a line `frozen: <date>` takes no new ticket without a reason. `create` checks
the version the ticket will land in, whether from `--fix-version`, a Highest or
`--gate` Bug's default, or a `--residual-of` class route of a project no declared release names, and
refuses unless `--gate critical|regression|must:<decision-ref>|receipt` is given
(`must:` needs a non-empty ref). The refusal comes before the ticket is filed, and
a gated filing also needs a ledger that can take an append. After the create it
appends the row `{ts, version, key, gate, actor}` to the admissions ledger.
`--chief-override "<reason>"` (rules above) admits past the gate and writes its
override row instead. A version without the `frozen:` line behaves as before and
writes no row; `--backlog` files a Bug with no version, so it needs no gate. The
gate reason is recorded, not verified (a known ceiling; the upgrade path is the release manager's signed state).
`edit --fix-version` and `edit --add-fix-version` run the same check with the same
`--gate` and `--chief-override` flags: the refusal lands before the PUT, and the
gate or override row is appended after the edit reads back.
`jira fix-version --add` runs the same check, with the same `--gate` and
`--chief-override` flags. Code:
`scripts/jira/src/commands/intake-gate.ts` (`frozenDate`, `assertIntakeGate`,
`checkIntakeGate`, `checkConsoleOverride`).

**Who is the chief.** A Claude thread in T3 is the chief when it is registered and active for this repository in `chief-target.json`: `scripts/jira/src/release/chief-thread.ts` proves it from the process tree and T3's database, and `HIMMEL_CONSOLE=1` counts for nothing there, nor in a Codex thread. Everywhere else the variable marks the chief, and so it does on a system without `/proc` (macOS), where no thread can be proven. This covers `--chief-reason`, `--chief-override`, `version-defer` and `version-admit`.

The chief admits a fix to a broken chief or operator flow itself, without the release manager. When the release manager rules an INTAKE `ADMIT`, `release apply` appends the `rm-admit` ledger row (`by` is the lease owner session, once per ruling), so the board counts it like a chief admission.

**No count cap on `rm-run`.** `jira release rm-run <R>` rules every waiting request in one run, however many tickets it moves: the door (`scripts/jira/src/release/door.ts`) places each one by fixed rules, with no model call. A key with more than one waiting request gets one ruling per run, and the rest wait for the next run. `--ruling` and `--chief-override` are gone (unknown options), and a run writes no `kind: "override"` row. The chief places one ticket with `jira release request <R> ... --chief-reason "<reason>"` (`HIMMEL_CONSOLE=1`, never under a chief-spawned worker). The next `rm-run` rules it by the chief's rule, never later than a version the key already holds. A single `release apply`, `fix-version` and `edit-batch` are unchanged. Code: `rmRun` in `scripts/jira/src/release/rm-run.ts`, re-exported by `engine.ts`.

## Confluence CLI

A sibling binary `scripts/jira/dist/confluence.js` (same package, same
`.env` auth) covers routine Confluence ops. It is registered as the
`confluence` service in `scripts/backends.json` (same Atlassian MCP prefix
as jira, `chain: [cli, api, mcp]`), so `block-backend-tier.sh` hard-blocks
the equivalent Confluence MCP tools — the routing hook evaluates BOTH
atlassian-prefixed services and blocks on whichever has the mapped verb
(Jira/Confluence method suffixes are disjoint).

**API surface:** Confluence Cloud REST **v2** (`/wiki/api/v2`) is the
default; two ops have no v2 equivalent and stay on **v1**
(`/wiki/rest/api`): **CQL search** and **attachment upload**.

**Auth:** a *scoped* Jira API token returns `401` against
Confluence (`/wiki`) — same gotcha as the bitbucket CLI. The confluence CLI
uses `CONFLUENCE_API_TOKEN` when it is set, from the keyring too, with
`CONFLUENCE_EMAIL` or else `JIRA_EMAIL` (point it at a Confluence-capable,
i.e. scopeless/full-account, Atlassian token); otherwise it falls back to `JIRA_EMAIL` / `JIRA_API_TOKEN` (which
works only if that token covers Confluence too).

| Op            | Plugin (`node scripts/jira/dist/confluence.js …`)                    | MCP                                  |
|---------------|----------------------------------------------------------------------|--------------------------------------|
| Get page      | `page get <id>` (renders body ADF→text)                              | `getConfluencePage`                  |
| Create page   | `page create --space KEY --title ... --body-file f [--parent id]`    | `createConfluencePage`               |
| Update page   | `page update <id> [--title ...] [--body-file f]` (auto version-bump) | `updateConfluencePage`               |
| Delete page   | `page delete <id>`                                                    | (none)                               |
| Search        | `search --cql "..." [--limit N]` (v1)                                | `searchConfluenceUsingCql`           |
| Spaces        | `spaces [--limit N]`                                                  | `getConfluenceSpaces`                |
| Comments      | `comments <pageId>` (list) / `comment <pageId> "text" [--body-file f]` (add footer)  | `getConfluencePageFooterComments` / `createConfluenceFooterComment` |
| Attachments   | `attachments <pageId>` (list) / `attach <pageId> file...` (upload, v1) / `download <pageId> [id] [--all] [--out dir]` | (none) |

The verb↔MCP-method rows above mirror `_CONFLUENCE_VERB_METHOD_MAP` in
`block-backend-tier.sh` — keep them in sync.

## Mutation breadcrumbs

Every ticket-workflow mutating verb (`transition`, `comment`, `create`, `move`,
`edit`, `assign`, `worklog`, `link`, `unlink`, `sprint`, `fix-version`) writes a breadcrumb file under
`~/.claude/jira-breadcrumbs/` immediately after its request **resolves** — not
gated on the command's exit code, so a mutation that landed before a later
non-fatal failure (e.g. an attachment upload) still leaves a breadcrumb.

The file is keyed by **repo + branch**, not session id: the standalone CLI
process (spawned via the Bash tool) never receives the Claude `session_id`, so
the writer (`scripts/jira/src/breadcrumb.ts`) and the SessionEnd hook reader
(`scripts/lib/jira-breadcrumb.sh` ← `scripts/hooks/jira-nudge-on-end.sh`) agree
on a `repo-key` (basename of `git remote get-url origin`, `.git` stripped —
stable across worktrees) and let the hook match on `epoch >= session-start`.
The path + token sanitization (`[^A-Za-z0-9._-]` → `-`) MUST stay byte-identical
between the TS writer and the bash reader. The nudge hook consumes these to
decide whether a ticket-scoped session already synced Jira (warn-only, default
OFF).
