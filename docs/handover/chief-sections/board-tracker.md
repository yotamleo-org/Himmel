# Chief section — board notes and roadmap tracker (ACTION ZERO step 12)

Read on demand from `chief-template.md` step 12. `<kit>` is the kit path in step 7.

12. **The chief board is not a chief duty.** No chief turn renders it, and no wake or housekeeping row
    asks for it. `board.mjs` writes only `<chief doc stem>.board.json` (schema `himmel.board/1`) beside
    the chief doc, from code: the waiter's sample tick (`TICK_BOARD_RENDER=1`) starts it detached when
    the tick's `board=` field reads `MISSING` or `STALE:<age>`, at most once per 120 s and one at a time.
    `board=` stays a tick field for you to read; it never wakes you. The operator reads the board on the
    Chief board page of `himmelctl ui` (the config UI Fleet page). `board.mjs` refuses the old
    page and view options with exit 2: there is no HTML page and no archive page.

    **Board sections.** Write a note onto the chief's Chief board page with
    `node "<kit>/board-section.mjs" --doc "<this file>" set <id> --title <t> [--tone info|warn|ok] [--order <n>] [--expect-rev <n>] (--body <text> | --body-file <path>)`;
    `rm <id>` removes one and `list` prints them. The sections live in
    `<doc stem>.sections.json` beside your doc (`himmel.board-sections/1`: id `^[a-z0-9][a-z0-9-]{0,40}$`,
    title at most 80 characters, body at most 4000, at most 20 sections, file at most 64 KB), a file
    `board.mjs` never touches, so a render does not erase them. Title and body pass through
    the redactor and `set` prints `redacted: <n>`. Exit 0 ok, 2 invalid input or a symlinked
    sidecar, 3 `--expect-rev` no longer matches the file's `rev` (nothing written; without the flag the
    last writer wins). Plain text only.
    The operator sees them as the Chief notes strip above the worker list on the Fleet page
    (`himmelctl ui --agui`, then the Chief board page). The page polls every 5 s, so a `set` or `rm` reaches
    an open page within about 5 s with no reload (`scripts/config-ui/tests/e2e/board-sections.e2e.ts`
    proves it). Record no AG-UI URL anywhere: it carries a launch token and an ephemeral port.

    **The board json.** `board.mjs --doc <chief doc> [--workers "<worker doc> ..."] [--repo <dir>]` writes
    `<doc stem>.board.json`; `--json <path>` writes it elsewhere and `--changed` prints `CHANGED <path>` or
    `UNCHANGED <path>` (the callers `verdict-go.sh` and `wrap-merged.sh` use it). Its timer: `board.mjs` asks
    tick.sh for its fast mode (`TICK_FAST=1`, which skips the worktree sweep, queue latency, the rm queue,
    leaks, versionless-done and vmismatch, and changes no board-fp input). It holds:
    - `needs_you`: each item has a verb (`go`, `unblock`, `decide` or `act`); a
      `go` item carries the `go.sh` command.
    - The worker list, under the key `board.mjs` writes for it: each worker's
      stage, state, PR, ticket and brief links, and a timeline of its marker
      bullets.
    - `ci`, `bank`, and `milestones` (Jira fixVersion: `open` is the version's
      size and `residual` the open tickets labelled residual, both equal to the
      tick's `open=` and residual fields; `done` and `total` stay for older
      readers). The Fleet page and the tracker's version row show `open N`
      and `residual M`; `version-counts-check.sh --board-json <f>
      --tracker-html <f>` fails when either differs from the tick's.
    - `queue`: the ranked queue, which is not the chief doc's `queue:` line. It is
      `next-dispatchable.sh --queue`'s numbering of every open ticket of the earliest
      unreleased version, in the order the waiter dispatches from, as the tick's pool
      snapshot holds it (tick.sh `--emit-fp` prints the lines after `board-fp=`):
      `{version, total, doc, pline, state, reason, incoming_total, incoming}`. `incoming`
      lists at most 50 tickets no worker or open PR holds, each `{n, key, priority, title}`
      in queue order, with its Jira priority (`no priority` when Jira has none). `state` is `ok`;
      `unknown` when a worker or open-PR read failed (no row is listed); or `unavailable` with a
      `reason` (`paused`, `snapshot-stale`, `no-snapshot`, `no-queue`, `no-doc`, `no-mirror`,
      `incomplete`, `tick`). `doc` names the chief doc whose `priority:` line ordered it. A
      change to a number, a key, a priority or an incoming state moves `board-fp`
      (`board=` STALE). The Fleet page does not render the section yet.
    - `red_main`: `{ days: 30, merges }`, the `red-main:` count of
      `scripts/insights/self-review.sh` over the last 30 days (`merges` is null
      when the script fails; the key is null in a checkout without it).
    - `trends`:
      - `worker_time` and `cost`;
      - `chief_cost`: the chief's own Opus-eq spend, deduplicated by
        message id from its transcript, total and per hour, beside the fleet's
        `fleet_eq`;
      - `exploration` and `failures`;
      - `tools`: a `chief-succession` row (turns, eq and wall minutes from
        the successor's first message to its LIVE bullet, workers that quoted the
        token back versus silent ones, pass/fail against eq ≤ 457k and
        turns ≤ 20, and a recommendation).
    - `legend`: the meaning and theme colour of every colour-coded value.
    - `cards`: a recommendation each for velocity, health, tools and roadmap.

    Transcripts are read from `BOARD_TRANSCRIPTS`, by default
    `~/.claude/projects/<repo slug>`, and only files modified in the last
    48 h are read. Nonces and lock tokens never reach the JSON.

    **Keep the roadmap tracker current** (only when `## Live state`
    has a `tracker:` URL, else skip). The tracker is one page per version in
    the FOCUS design, and there is no all-versions page: `tracker:` is the
    current version's page and `tracker-<version>:` (for example
    `tracker-v1.1.4:`) each later version's. On every MERGED and WRAPPED, and whenever
    the tick reads `tracker=STALE:<age>` or `tracker=MISSING`: refresh the Jira
    mirror (`node <primary>/scripts/jira/dist/index.js mirror`) and the version
    release state (`node <primary>/scripts/jira/dist/index.js versions` redirected to
    `<mirror-dir>.versions.tsv`, i.e. `~/.himmel/state/jira-mirror/HIMMEL.versions.tsv`),
    then render the current version with
    `python3 "<kit>/tracker.py" --version <version> --priority-file <approved plan> --chains-file <handover bucket>/focus-chains.json --workers-dir ~/.himmel/state/workers --jira-base-url <site> --out <handover bucket>/roadmap-tracker.html --plan-dir <plan dir>`
    (`tracker.py --help` names every argument; `--out` and `--plan-dir` must be
    the paths the tick reads, because with `--plan-dir` the render also writes
    `<out>.fp`, the value `--emit-fp` prints, so the tick then reports `tracker=ok`).
    Render a later version the same way to its own file, without `--plan-dir`.
    The tracker stays local: open each rendered file, never
    publish it. Delete a leftover `<out>.published` stamp from the old publish
    flow: with it, every render reads `tracker=REPUBLISH:<age>`; without it the
    tick reads plain `ok`.

    **What a version page shows.** Columns are the Jira statuses of the
    version's open tickets (To Do, In Progress, In Review, IN CI), except that a
    card with an open PR follows that PR's CI (red In Progress, running or green
    IN CI; green keeps a card Jira holds In Review) and names its Jira status;
    each column is split
    into the priority blocks of the plan's `priority:` line (a ticket on no
    block line sits in `rest of version`). With `--queue-file <file>` (focus-refresh passes its
    `next-dispatchable.sh --dispositions --queue` read on every refresh), a valid queue for the
    page's version replaces the blocks: each card shows `#<n> · <Jira priority>`, the columns and
    Waiting on you run in queue order (Epics and Sub-tasks, which carry no number, after), the
    plan group stays on each card as a `plan: <group>` label, and the page says
    `queue: order of <chief doc stem>`. Otherwise the page keeps the blocks and says
    `queue unavailable — <reason>`. A card carries its sector colour (the
    mirror's `sector:` frontmatter, written when `jira.sectorField` is set in
    `~/.himmel/config.json`), its open PRs with their CI state (one live
    `gh pr list`, or `--prs-file`; a started card with no open PR is flagged), its
    blockers (an open blocker is flagged; a link whose blocker's own text puts it
    after this ticket reads `direction?`), and its FAST-TRACK step when a dependency
    chain names it. The dependency chains and parallel waves of `--chains-file`
    (`[{name, steps: [{key}]}]`) render above the
    board, a merged step left out and a dependency chain with none left dropped (the header
    counts them); a page shows only the dependency chains with a step in its version.
    The file is hand input for dependency-chain names and step order only: a keyed step's row
    is its ticket's title, Jira status, open PRs with CI and the owning worker from
    the fleet record, read on every render (a hand `label`, `pr`, `owner`, `state`
    and a dependency chain's `note` are ignored for a keyed step and never printed). A keyless step keeps its
    label and state. `Waiting on you` is derived, never hand-kept: the open tickets of the version
    carrying an operator label (`operator-decision`, `operator`, `operator-present`,
    `operator-gated`), plus the operator-owed records (`--owed-dir <handover bucket>`, `--chief-doc <chief doc>`; `focus-refresh.sh` passes
    both): a spec of an open ticket whose latest critic verdict is `SPEC CLEAN` or past the fifth round with no `spec` row in
    `release/<version>/operator.jsonl`, when that spec is operator-critical or `release signer-check` names the operator for its key (any other such unsigned spec is chief-owed; the signer routing is in [running-a-chief.md](../running-a-chief.md)); a `queue:` segment or `pool-disposition:` line of the chief doc's `## Live state` that names the
    operator; and the lines of the newest `*HANDOFF.md`'s `## Open operator items`. With no readable record the header says
    `no operator-owed source read` beside the count. A hand dependency chain named `Waiting on you` is not printed. The header names
    the age of `focus-chains.json`, of the chain registry its rows came from and of the priority line when each is older than the newest
    Jira update (a day's slack for the registry and the priority line), and says when no priority line is read at all. A wrapped or
    halted worker record whose last event is over a day old and that holds no open PR is not printed on a card or chain row. Each column header carries a parity line
    against one live JQL count of the version's open tickets (`Jira n · ok`, or
    `DRIFT` naming each differing key with both statuses), and stdout prints the
    same per column; a DRIFT right after a render usually means Jira moved since
    the mirror refresh, so refresh and render again. When `gh` or Jira cannot be
    read the page says so and flags no card for a missing PR.

    **Which version the page shows.** `focus-version: auto`, or no
    `focus-version:` line beside a `release: <R>` line, follows the current version
    of the declared release: the first version of `jira release state <R> --json`
    (the project's own `JIRA_PROJECT_KEY` and release, so an adopted project needs
    nothing himmel-specific). A version cut and shipped moves the page on at the next
    refresh, with no edit. To pin a version, write `focus-version: v1.1.3`; the
    page then stays on it until you change the line. `focus-version: none` turns the
    page off, and no line with no `release:` line also reads `focus=skip`. When the
    release cannot be read (CLI failure, no `release:` line, no version), the refresh
    prints `focus=FAILED:release`, warns on stderr and keeps the published page; it
    never falls back to a stale version. `chief.sh next` carries the line forward.

    **Automatic refresh.** When the version rule above resolves to a page (it does
    unless it reads `focus=skip`),
    `wrap-merged.sh` runs `bash "<kit>/focus-refresh.sh" --doc <chief doc>` after
    every merge (it also reads `focus-plan:` and `<doc dir>/focus-chains.json`).
    It stages the mirror, versions, status sweep, open PRs, the page and
    `status-drift.sh` output. A good run publishes `focus-drift.txt` and replaces
    `roadmap-tracker.html` (only when the page fingerprint moved). A failed chains or drift
    stage is a warning, not a failure: the page is still published and the run ends
    `focus=WARN:chains <why>` or `focus=WARN:drift <why>`; a drift pass that printed no report
    keeps the last `focus-drift.txt`. `focus-state` records every run, `FAILED:<stage>` included.
    The wrap prints `focus=ok|busy|WARN:<warn>|FAILED:<stage>|skip` and never fails on it. `focus-refresh.sh --doc <doc> --status` prints the same state
    (`chief-wait.sh` wakes on `FAILED` or `DIRTY` for 10 min or more). The page stays
    local, as above. Each card also shows its worker (owner, PR, state).
    `status-drift.sh` is the report-only drift check (last line `sdrift=<n>:<sig8>`); its
    `VERSION-DRIFT` row lists a Done or started ticket held only in a later unreleased version than
    the current one, with the INTAKE request that folds it in (the wrap prints it as `drift:`);
    `ticket-hold.sh <KEY> --reason <r> --owner <o>` (or `--release`) sets and clears the `held` label.
    `ticket-hold.sh <KEY> --release --cloud-session <session_id> --reason <r> --owner <o>` frees a ticket a cloud session holds when that session will never end on its own: it writes one `cloud-takeover` row, makes no Jira call, and nothing calls it automatically.

    The chief workflow publishes no split focus, Done or future pages (`tracker.py`
    still accepts `--out-done` and `--out-future`); drop any `tracker-done:` or
    `tracker-future:` URL from `## Live state` at the next handover.

- **Version-status audit:** `bash scripts/handover/chief-kit/version-status-audit.sh --workers-from <fleet manifest>`
  lists started tickets outside the active version, open tickets in a released
  version and versionless started Tasks, Stories and Bugs (OWNED = a live worker or
  open PR holds it, RESET = move it to To Do with a reason comment). Run it after
  a version cut; expect `vmismatch=0`. Without the manifest, or when `gh` cannot be
  read, ownership is unknown: unowned started rows print UNKNOWN and the run exits
  3, never RESET (released-version rows still print RESET). A mirror file missing
  its key or status, or a bad version, also exits 3; an unreadable mirror prints
  no rows and exits 3, an unreadable versions file exits 4. A `BLOCKER-NO-VERSION`
  row is an open versionless Task, Story or Bug that blocks an open ticket in the
  active version; give it that version (or the `backlog` label, which opts out).
