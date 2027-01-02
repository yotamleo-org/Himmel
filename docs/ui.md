# The himmel UI surfaces

Audience: newcomer who has installed himmel, and contributor.

himmel has no hosted UI. Three surfaces exist, all local, and each is started by a
command you run yourself. Only the config UI can change anything on your machine. Configure switches show a dry-run and ask
for a confirm, and a typed value is saved on request. The other two surfaces only display. If a user asks "the himmel UI",
they almost always mean the first one.

| Surface | What it is | Start it | Needs |
|---|---|---|---|
| Config UI | One local web app. Its top bar has three areas: Status, Configuration (Configure, Checks, Agent setup) and Telemetry (Fleet, Tool health, Cost, Health, Judges); Fleet, Tool health and Cost show only when their data is on this machine. Plus the AG-UI run view | `node scripts/himmelctl/bin.js ui` | `bun`, a terminal outside Claude |
| Chief board | The Fleet page: the fleet, each worker's phase, what needs the chief. `board.mjs` writes only its json, `<chief doc>.board.json` | `node scripts/himmelctl/bin.js ui`, then the Fleet page | a running himmel chief |
| Roadmap tracker | One generated HTML page: release panels and a kanban by version | `python3 scripts/handover/chief-kit/tracker.py --plan-dir <dir> --out <file>` | `python3`, the Jira mirror |

## The config UI (`himmelctl ui`)

Serves on `127.0.0.1` only (loopback), behind a per-launch token. It reads the
same data as `himmelctl report --json`. Health, Tool health, Fleet and the
inventory only display. What can change something is on Configure;
the table after the switches maps every action to its route. A switch shows its
dry-run first, then, once confirmed, runs the `himmelctl` command printed under it and writes:

| Switch | What it writes | Takes effect |
|---|---|---|
| Plugin set, a plugin | the plugin's enabled state at user scope, through `himmelctl profile`, which runs `claude plugin enable` or `disable` | the next Claude Code session (Claude Code only) |
| Models and tools for handed-out work | the local lane overlay `lanes.local.json`, through `himmelctl config set lanes.<id>` | next time work is handed to a lane |
| Auto-ship steps | `HIMMEL_INITIATIVE` in `~/.himmel/himmel.conf` (or `himmel.conf.local` when that file sets the key), through `himmelctl config set initiative.<step>` | the next Claude Code or Codex session |
| Scheduled jobs | the job's crontab entry, through its `*-cadence.sh arm` or `disarm` | at the next scheduled run |
| Tickets and commits (Configure, Project settings tile) | `.himmel/project.conf` of the chosen project, or the setting for all projects, through `himmelctl config set` or `reset` in its folder; only names and values from the settings list are taken | your next commit |
| Luna (Configure, Project settings tile) | the connection of the chosen project to its notes vault, through `himmelctl vault connect` or `disconnect` in its folder; in a vault you already have, only in the folder `Himmel` | the next session in that project |
| Links and clips (Configure, Project settings tile) | `.clip-settings.json` and `.clip-templates/<kind>.md` in your vault, through `himmelctl config set` or `reset` | your next clip |
| Folders: handover notes and the luna vault (Configure, Project scope tile) | `HANDOVER_DIR` and `LUNA_VAULT_PATH` in `~/.himmel/himmel.conf`, through `himmelctl config set handover.root` or `luna.vaultPath`; an absolute path with no `.` or `..` part, quote, `#`, `$`, backslash or control character | the next command or session that reads it |
| Worker limit (Configure, Project scope tile) | The row is read-only. It shows the current and default limits. To change the limit, edit `~/.himmel/config.json` `.policy.HIMMEL_FLEET_CAP`; a legacy `.env` line still applies until that key is set, and a value exported in the shell that launches a worker is ignored | the next worker launch |
| VM mode (Configure, Project scope tile) | the `vm` section of the himmel config file in `~/.himmel`: `local`, `remote` (ssh target, port, identity) or `none`; validated before the write | the next VM proof run |
| Review gate (Configure, Review tile) | the per-machine overlay `critics.local.json` only, through `POST /api/review-gate`: each reviewer's `mode`, `required` and on/off (`drop`). The shared `scripts/handover/critics.json` is never written | the next review round |

The Review gate card lists the reviewers in the order they run, says in plain words what `hard`, `best-effort` and `advisory`
mean, marks the recommended value, and states the ruled rate-limit behaviour: with CodeRabbit on best-effort (the default), rate limited or absent is a
note and the gate continues, it never waits; a reviewer set to `hard` holds the merge when it is rate limited or unavailable. The timeout, parallelism, tier and profile settings
(`CRITIC_TIMEOUT_SECS`, `CRITIC_PARALLEL`, `CRITIC_PANEL_TIERS`, `CR_PROFILE`, `CR_REQUIRE_CROSS_MODEL`,
`CR_FLOOR_FALLBACK`) appear under **Timeouts and tiers**. Each row gives the current value,
the default and where to change it.

Configure is one page with six group tiles: Project settings, Secrets, Review, Tracker, Project scope and Remote setup. Remote setup is a read-only checklist of the main bot, away launches with their end date and the sudo approval bot: each row shows its live state and the command to run next, and no token or secret is ever shown. One tile is open at a time and
the open one rides the address (`#/config?tile=tracker`). Under the tile row, a Check this install strip runs the doctor
(see below); it hides while a tile is open and shows again when the tile closes. The old Settings and Setup pages are gone: `#/setup` lands here with the Secrets
tile open, and the install hand-off link below still works. Triage and the inventory moved to the Health page (What is broken, Every item checked).
**Project settings** opens a page of its own: the settings in a list at the left, one of them at the right, with an example that
follows what you choose. At the head of the list you pick whom a change is for: **All projects**, or one project that gets its own
value. **Same as all projects again** takes that own value away. Nothing is written until you press **Save**; the button beside it
lists every change with its old and new value, and each can be discarded. Leaving with changes asks first. **History** shows what was
saved, in the browser or by a command, and **Put back** brings an old value back as a new change. The **search** above the list (key `/`) looks through all
these pages at once: names, texts, values and the names in `himmel.conf`. It forgives small typing mistakes; the `.*` button makes it take a
regular expression. **All other settings** leads back to
the tiles. The list comes from `himmelctl config list`, so a new setting shows up there by itself.
**Luna** stands on top of that list: which notes vault the project uses, what agents may read in it, and whether session notes,
the search, team notes and the weekly check are on. Each project is connected on its own, so pick the project first.
Enter your Jira details on the Secrets tile under **Jira · where tickets live**.

The Secrets tile starts with an Account step. On a fresh install it creates the login the always-on UI asks
for: a user name and a password of at least 8 characters, kept only as a hash. It does this once, from an
ad-hoc `himmelctl ui` or the UI `himmelctl install` starts. The always-on service cannot create it, and a
login that is already set changes only with `--set-login` in your own terminal, T3 Code's included. A login file the page
cannot read (a symlink, not mode 600, or malformed) is left as it is, and the page sends you to
`--set-login` too.

The Secrets tile lets you save or remove a file-stored secret (a password field; the value goes to the
secret store only and is never shown, logged or returned). The always-on service saves one only after
you log in at `/login`; an ad-hoc `himmelctl ui` needs no login. Each secret form shows an example value under it (a shape, never a working value).

The Review tile also has a CodeRabbit step. It says what CodeRabbit is, that it is an optional add-on (himmel
works without it), and the steps to install the GitHub App on the repo and switch on the gates
(`git config --local himmel.coderabbit true`). The installed check runs `gh pr list` over the last 10 PRs and looks
for a `CodeRabbit` check: seen is `installed`; not seen is `not detected` (a new install, a repo with no PRs or skipped
reviews look the same); no `gh`, no sign-in or no remote is `not checked`. Both of those show a manual confirm. The check only reads; it never installs or switches anything on.

On the Project scope tile, open **Folders: handover notes and the luna vault**. The **Handover root** and
**luna vault path** fields are prefilled from
`~/.himmel/himmel.conf` (or marked `not set yet`). Select **preview** to see a dry run before you
confirm. The vault path must be a folder that exists. **Source code host** shows the detected host
(GitHub, local git with no host, or none). To change it, set `FORGE` or `git config himmel.forge`
in the terminal. **Plugin set** and **Auto-ship steps** are on this tile.
**Models and tools for handed-out work** is on the Review tile.

The Check this install strip (shown while no tile is open) runs the doctor (`scripts/himmel-doctor.sh --json`, its read-only
checks; never `--fix`) and shows the setup checks only (the `SETUP_CHECKS` list in `scripts/config-ui/public/setup.js`:
the install's prerequisites, hook and consent wiring, configuration files, tracker and keyring): a fail and warn count for that subset,
one row per setup warning or failure, its remedy, and an Open in Health link to that check's row. The findings outside
the list are counted on the strip too ("Not setup, so only on the Health page: 1 fail, 2 warn"), so a clean setup never
sits beside a failure you cannot see. The Health page lists every check, so a worktree or search-index warning shows
there and not in the rows here. The Git host check and the registry check only ever report information. The strip does not show
information rows, so they are not on the list. It takes a minute or two and stops at 200 seconds. Its answers are kept as the
last full run, so the Health page and the statusline show them too, and any secret value in a row is redacted before the page sees it. Press run again any time to re-check. It is `POST /api/setup/verify`, handled by `verifyDoctor` in `scripts/config-ui/setup.ts`.

In Project scope, open **Saved answers** to see **Your install answers**. These rows are read-only.

Every write below is a `POST` behind the per-launch token or a login session, a same-origin check and a JSON-only body.
This is the full set of `POST` routes, each mapped to the code that handles it:

| Action | Route | Handled in |
|---|---|---|
| Log in / log out (always-on service) | `/api/login`, `/api/logout` | `loginRoute` in `scripts/config-ui/server.ts` |
| Dry-run a switch, then run it after confirm | `/api/preview`, `/api/run` | `previewRoute` and `runRoute` in `scripts/config-ui/server.ts` |
| Save or undo the choices under **Project settings** | `/api/settings` | `settingsRoute` in `scripts/config-ui/server.ts` |
| Show what a step of the setup would do, then start it after the click | `/api/step/preview`, `/api/step/run` | `createSteps` in `scripts/config-ui/steps.ts` |
| Save or remove a file-stored secret | `/api/setup/secret` | `secretWrite` in `scripts/config-ui/setup.ts` |
| Create the UI login once (Account step) | `/api/setup/account` | `accountCreate` in `scripts/config-ui/setup.ts` |
| Select **run the checks** under **Check this install** | `/api/setup/verify` | `verifyDoctor` in `scripts/config-ui/setup.ts` |
| Set a chat id in Configure → Project scope → Telegram groups. Log in to save, then restart the bridge. | `/api/setup/telegram-group` | `telegramGroupWrite` in `scripts/config-ui/telegram-groups.ts` |
| Review gate reviewers | `/api/review-gate` | `scripts/config-ui/review-gate.ts` |
| Worker limit (read-only, writes return 405) | `/api/fleet-cap` | `writeCap` in `scripts/config-ui/fleet-cap.ts` |
| One protected setting of `~/.himmel/config.json`: the setting, its new value, the value the page showed and the page's password, in every request. Refused when the value changed meanwhile, or when an agent's session started the server. A setting marked `confirm` in `config-keys.json` answers 428 with its explanation first and is saved when the request comes again with `confirmed: true` | `/api/config/protected` | `scripts/config-ui/protected-config.ts` |
| Save or remove one key or password: its name, the new value (`null` removes it) and the page's password, in every request. The answer says whether a key is stored and where, and `done`: saved, replaced or removed, never the value. A name of your own works too, like `SHOP_STATS_KEY`: capital letters, digits and `_`, ending in `_KEY`, `_TOKEN`, `_SECRET` or `_PASSWORD`, and not one that Himmel or the sign-in of a known program uses. Your script gets it with `himmel-secrets exec --keys SHOP_STATS_KEY -- <command>`. With `project` (a name from the list of projects) a key of your own belongs to that project only: a command started in its folder gets it, before the key of the same name for all. `GET /api/keys?project=<name>` lists the key that counts there and says in `project` whether it is its own. The keys for Jira and Confluence can belong to a project too, once it names its own `JIRA_BASE_URL`: `site` then has to be the host of that address, the key is kept with it and is sent nowhere else. When the project's folder is gone, `lost` in `GET /api/keys` names the key and the folder; `folder` instead of `project`, with `null` as the value, removes it | `/api/config/key` | `keyWrite` in `scripts/config-ui/setup.ts` |
| Test one key: its service is asked a question that costs nothing, at most once a minute for each key. The result goes into `~/.himmel/state/config-ui/key-tests.json` without the key. `GET /api/keys` lists every key: what uses it, whether it is there, where it is kept and its last test | `/api/keys/test` | `scripts/config-ui/keys.ts` |
| Connect 1Password, or take what was changed there: the page's password, in every request. Save the vault's token first with `/api/config/key` as `HIMMEL_VAULT_TOKEN`; it goes only into the keyring. When keys would be copied there, replaced or copied here, the answer is 428 with their names, and it is done when the request comes again with `confirmed: true` | `/api/keys/connect` | `vaultConnect` in `scripts/config-ui/keys.ts` |
| VM mode | `/api/vm` | `scripts/config-ui/vm-config.ts` |
| Folder chooser | `/api/folders?at=<folder>` | `scripts/config-ui/folders.ts` |
| Role map for the API accounts (Configure, Secrets, Multi accounts) | `/api/api-roles` | `saveRoles` in `scripts/config-ui/api-roles-settings.ts` |

`node scripts/himmelctl/bin.js ui --help` lists the flags; [himmelctl.md](himmelctl.md) tabulates them.

- **Install hands off to the Configure page.** Run `himmelctl install` in your terminal
  first ([install.md](setup/install.md)); when it finishes it prints
  `Finish setup in the UI: http://127.0.0.1:<port>/#t=<token>&page=setup`. It reuses the always-on
  UI or an earlier install's UI when one is running, and otherwise starts a token-bound one that
  stops after 30 minutes idle and can save secrets. Configure edits an install that exists;
  it does not run one. With no browser (an SSH session, or Linux with no display) install asks for
  the secrets in the terminal instead.
- **Link forms.** `himmelctl config` prints the Configure link, `http://127.0.0.1:47391/#t=<token>&page=config`,
  when the always-on service is installed (47391 is the service's default port; `--port N` changes it),
  and otherwise says how to start the UI; it never opens a browser. An ad-hoc `himmelctl ui` picks a free
  port, so its link changes each launch. It opens Status, or Configure while no project is set up yet. Every printed link carries `#t=<token>`; without it a browser that is not signed in is refused.
- **Run it yourself, from a terminal outside Claude.** It refuses to start
  inside a Claude session, except the read-only start below; an agent cannot open the writable UI
  for you. The server runs in the foreground and exits on Ctrl-C or after 30 minutes idle.
- **One start an agent may make: `node scripts/himmelctl/bin.js ui --read-only`, run from the worktree root.** Inside a Claude session a plain
  `--read-only` start works with no override, so a worker can check a page it changed against its own
  worktree (the always-on service serves main's build, and the `himmelctl` on your PATH serves the checkout
  it is installed from; only the worktree's own `bin.js` serves the worktree). It serves GET and HEAD only,
  every other request gets 403, it builds nothing, and it binds `127.0.0.1` on a free port. A start with
  `--port`, `--agui` or `--service`, or without `--read-only`, is still refused there.
- **A picture of the running page, for an agent: `himmelctl ui --look 'status?view=workflow' --to workflow.png`.** The view is what
  stands after `#/` in the address. The command signs in by itself with a sign-in that may only look, and that
  sign-in ends with the picture, at the latest after five minutes. The server refuses every change with it, and every
  address that is not on its list: the conversations of the agents and the whole Fleet page are not on it. It sees the
  names of secrets, never their values, and it starts no check. Nothing secret stands in the command or in a log. It is off until the operator
  sets `himmelctl config set features.ui_look on` in their own terminal.
- **The token** rides the URL fragment (`#t=<hex>`), so it is never sent in a
  request line. Open the printed URL as is; a new launch means a new token. Every page takes the token
  out of the address bar at once and keeps it for the tab. The links between the pages hold none, so an address you copy
  or picture opens nothing for anybody else. A link opened in a new tab gets the token from another open tab of these pages,
  or from your login.
- **Always on.** `himmelctl ui --service install` installs `himmel-ui.service`, a systemd
  user unit that serves the same pages on a fixed `127.0.0.1` port (47391, or `--port N`)
  with no idle exit, restarts on failure and rebuilds `agui-web/dist` at start when its
  sources are newer. The token is a mode-600 file, `~/.himmel/state/ui-token`, created once,
  so the URL survives restarts. Setting a new password renews it and also ends the live
  views that are open, each at its next message, at most about 15 seconds later. So take the link again
  after that: `--service url` prints the bookmark, `status` and
  `uninstall` do what they say (uninstall also deletes the token file). The service's own
  output shows the address without the token; `--service url` prints the full link. It needs
  `HANDOVER_DIR` in the shell that runs `install`. The Chief board on the Fleet page is read from
  `<chief doc>.board.json`, which the waiter's sample tick has `board.mjs` rewrite beside the doc (no chief turn does), and
  reaches the page within about 5 s; with no such file the route answers HTTP 503 (no board file for this chief).
- **Top bar**: the same on every page and on the AG-UI run view. A click on an area opens its first
  page; the second row lists only the pages of the open area. Docs and the light theme switch are
  on every page. On the right, **Needs you** counts the items that are ready for you and opens them on
  the Status page, the bell counts those you have not marked as seen, and **View settings**
  holds the display choices of the Status page. A count reads `?` when the owed ledger cannot be
  read, never zero. The counts are read again every minute while the tab is visible.
- **Pages**: `#/config` (Configure: six group tiles, Project settings, Secrets, Review,
  Tracker, Project scope and Remote setup, one open at a time. Close the open tile to see **Check this install**.
  Review keeps its six read-only settings under **Timeouts and tiers**. Secrets starts with Account,
  which creates the UI login once on a fresh install. The tile shows
  which secrets are set, never their values; a file-stored secret can be saved or
  removed here; the always-on service saves one only after you log in at `/login`
  (set the login with `bun scripts/config-ui/server.ts --set-login <user>`), an ad-hoc `himmelctl ui` needs no login.
  Whether a commit must name a ticket stands under Project settings. In Project scope, use **preview** to see a dry run
  before changing **Handover root** or **luna vault path**. The old
  `#/setup` route lands on `#/config`, old `#/shift`
  links redirect to `#/status?view=live`, old `#/report` links to `#/status?view=now`, and old `#/soaks` links to `#/health`), `#/health` (one verdict:
  All clear / Needs a look / Act now, under four tiles, Checks, Usage, Scheduled jobs and Search; a tile
  opens its panel, one at a time, and Checks opens by itself only when something is wrong. The Checks panel holds
  What is broken and Every item checked as two tabs, the checks grouped by bundle; each failing row and each firing
  alert has one answer to who fixes it, and a chief row says **chief is on it** only while a chief session is live
  (**for the chief · none running** when none is). There is no Project mode card on Health. With the operator's view on, a Trends section with
  Velocity, Cost and Health cards from the weekly roll-up follows, see below; the page's project picker
  switches to another registered project or to **All my projects**, where the Shared problems (the machine, not a
  project) show once above each project worst first; a legacy Inventory stays below until its tests move), `#/toolhealth` (Tool health
  shows tool-call failure and denial rates by model and lane. On **Hook wiring**, measured runs cover agents
  with logs in this checkout, its worktrees and the T3 Code worktrees. The filters do not affect those runs),
  `#/agentsetup` (read-only: each user-scope item of your Claude Code setup with an
  approved or unapproved verdict and a suggested fix, the other harnesses listed as having no approved list,
  and a Roles & Profiles list of the role routes and profile permissions this checkout defines), `#/status` (the one page for work, see below; old addresses of the Board,
  `#/board`, `#/roadmap`, `#/roadmap/<version>` and `#/kanban`, open its Breakdown with the same version and ticket),
  `#/cost` (Recorded cost shows the day's list-price total by plan
  and any gaps, adding T3 Code usage to transcript costs and skipping Claude sessions already priced there.
  Cost by phase shows how the transcript costs break down. A phase row opens to its parts, each with its
  dollars, its share of the phase and a bar; every figure says whether it is counted (read from a ledger or
  the session's own usage), derived (a counted total split by the last tool a call read) or has no price
  yet, and a part no record splits says "not countable yet" and shows no number. Under it a **T3 Code**
  card groups the same day's usage, tokens and dollars **By provider**, **By vendor**, **By model and plan**
  and **By thread**. It reads T3 Code's own state database
  (`$T3CODE_HOME` or `~/.t3`, `userdata/statev2.sqlite`, opened read-only). The card shows the
  token counts T3 Code stores for each turn, priced from `scripts/lanes/lib/model-prices.tsv`, so there is
  no second collector and no second price list. A turn with no model or no price row shows its tokens
  and no dollars, a provider that reports no usage shows neither, usage T3 Code keeps for helpers apart
  is added and priced at the turn's own model, and days are this machine's local days. T3's Claude sessions write the transcripts the phase table already
  counts, so the Claude line shows tokens only, marked "in the phase table", and its dollars are not
  added a second time. A second line gives the full T3 total, which includes those Claude dollars, so
  don't add it to the phase table. With no T3 Code store the card is absent. The page only reads:
  `GET /api/cost`; with no usage records it says "no data yet"), `#/checks` (Checks: what each check
  of Himmel gives you, whether it is on in the project the page was started in, an example, what to do when it stops you, what it
  does not do, how to switch it off, and how often it stopped something where that is recorded. The words come from `scripts/guardrails/checks.json`; the page only reads:
  `GET /api/checks`), `#/judges` (Judges: for each pull request, or ticket where no pull request is known, the judge's newest
  answer in plain words, and for a judge paper its open points and whole text one tap away, read from the judge rows in himmel-state. Loading
  the page first reads judge sessions changed since the last load from the T3 Code store (sub-agent
  sessions whose title starts with `judge`): yes or no, model, time, the ticket when the title or the
  request names it and, for a `HIMMEL-` ticket, the pull request when the title does, never the
  answer's text. Yes or no is taken from how the answer opens, and a session that names no `HIMMEL-` ticket is
  counted in the numbers but has no card;
  one folded Numbers block counts yes and no by week, the reasons for a no, noes that became a yes on
  the same commit and the share by judge model, and adds a hand-read table of fault kinds when
  `~/.himmel/state/config-ui/judge-faults.json` holds one (`{"note": "...", "rows": [{"kind", "share", "catch"}]}`);
  until `himmel-state migrate` has run it says so. Apart from those rows the page only reads:
  `GET /api/judges` and `GET /api/judges/paper`), and **Fleet** at `/agui/`.
- **Fleet and run view (AG-UI).** `/agui/` lists every live Claude session
  with its ticket, PR and state; clicking one opens its run page: assistant
  text, tool-call cards, subagents, failures. The first `himmelctl ui` builds the page
  (it needs bun and takes about a minute); if that build fails, the
  other pages still work, and you can build this one by hand with
  `cd scripts/config-ui/agui-web && bun install && bun run build`.
- **The Chief board on the Fleet page.** Start `himmelctl ui` with `HANDOVER_DIR` set, open
  the address it prints, and then `/agui/#console=<chief doc name>` in the same browser. The page then shows the
  chief's board (the `board.mjs --json` output, served read-only and redacted at the
  token-gated `GET /api/agui/board?console=<name>`, read from the board JSON file beside the doc). **Fleet** tab: the chief's
  notes, verb-led rows for what needs the chief, the goal on each running row, and the incoming tickets with their place
  in the queue. **Trends** tab (`&tab=trends`): this chief's merged workers of today with the time each stage took, and
  where workers got stuck (failure classes, exploration before the first edit); each opens its table in
  the side drawer. What merged today, the open pull requests by check, what needs you and the step of each running
  ticket are on the Status page. Clicking a goal opens that worker's drill-in in the drawer (run header, six stages:
  dispatch, live, PR, ready, go, merged, with their times, transcript, the finding for the chief with its exact `go.sh` command). Keys: left
  and right move between stages, up and down between workers, Backspace goes back, Esc closes.
  Deep link: `&k=s.<worker>.<stage>`. `GET /api/agui/brief?worker=<doc name>` returns that
  worker's handover doc as redacted text. Both routes look a doc up by name under
  `HANDOVER_DIR`, never by a path from the request.
- **Weekly roll-up trends.** With the operator's view on (`status.operatorView`, see the Status page below), the
  Health page's Trends section and the top of the Fleet page's Trends tab show three cards: Velocity (merges), Cost (cost per ticket) and Health (red-main
  incidents). Each has a sparkline by finished week, the change against the previous week and
  the previous version, and one plain sentence such as "Faster than last week and costlier
  than last version". The server serves the roll-up read-only at `GET /api/rollup` from
  `~/.himmel/state/rollup/weekly.jsonl` (`WEEKLY_ROLLUP_FILE` overrides), written by
  `python3 scripts/eval/weekly-rollup.py write`; the browser recomputes nothing, and without
  the file the section says "no data yet".

- **How good are our reviewers?** With the operator's view on, the Reviewers tab of Tool health shows the reviewer page the weekly judge-accuracy
  cadence renders: how often the codex critic, CodeRabbit and the judges are right, with ranges, the
  five open evals questions and each change with its before and after. The server serves it read-only at
  `GET /api/reviewers`: by default it builds the report with `scripts/eval/review-page.py` from the eval and
  CodeRabbit ledgers, and with no evidence the section says "No reviewer evidence yet". With `REVIEW_PAGE_FILE` set it
  serves that file instead (`scripts/eval/judge-accuracy/judge-accuracy-cadence.sh` writes it, by default to
  `~/.himmel/state/review-page/review-page.md`); without the file the section says "No review page yet".

The Status page (`#/status`, first in the bar) shows one version at a time and writes nothing. It shows the project the
page was started in. The tickets come from where that project keeps them: the local Jira copy
(`~/.himmel/state/jira-mirror/<KEY>`), the issues on GitHub (read with `gh`; a milestone is a version, `Blocked by #2` in
the text is what an issue waits for, and a pull request belongs to the issue it closes) or the local list. Without a
setting a Jira copy comes first when the project's commits name its tickets, then a local list that has tickets, then GitHub. No setting of Himmel's own project is
needed: version, status and resolution names may be your own. The state database,
the T3 sessions and the worker records say which step an open ticket is in, and the fetched main branch names its
merged pull requests. The page of a Jira ticket lists under **Stages in Jira** who moved it from which stage to which and when; it is
asked from Jira each time the page of the ticket is opened. `gh` tells, at most once a minute, whether the checks of an open pull request pass and whether
it conflicts; without it the page says "CI not known" instead of a zero. The line under the heading gives the age of each source,
names the ones that are missing or old, and says when the server last answered. A list that people keep by hand, such as what the version promises, is not called old because nobody changed it. Status and
Fleet say so 30 seconds after the last answer of a server that is silent, with the time of that answer, and ask again. After a
pause, such as a hidden tab, the 30 seconds run from the first question.

Where the state database holds work rows, the page opens on **Now**: how much is done, runs, waits or has nobody, and what
needs you. Under that stand the alerts of the scheduled jobs that need you, one row per cause with how often and since when;
what ended within a day is folded. The alerts the chief has stand in Fleet health; a page without Fleet health lists them here too ([how alerts are told](cadences.md#when-a-cadence-fails)).

Then comes the open work **By phase**. On the left is what is stuck, by what holds it: a red check, a clash with main, a
hold, your approval, an answer or another change, or nobody has it. On the right is what is under way, by the phase it is
in: it is built and proven, its checks run, it is green, it waits to be merged. Every open pull request stands in exactly one group,
the longest wait first, with the time since it got there, or since it was opened where that is not known. A hold wins over
green checks; a red check or a clash stays in its own group and names the hold. A piece of work with an open pull request
has no row of its own: what it waits for stands on the row of that pull request. A group without rows is left out, and what could not be read is said.
Where changes are handed in to be merged, the green ones that nobody handed in are a group of their own. The page knows
them from the folder `merge-green` in the state folder: one file per pull request, named by its number, with the version
in its first line.

**In order** shows the same work in the order it is to be done, with its filters, its search and the pull requests on hold. Its lists are: work that nobody has, work that has an
owner and is not started, what makes the work itself faster, what runs, what waits, and what was merged today. Running
work whose owner has been silent for over three hours is marked and counted as stuck, and its list is sorted by place
first. What a row waits for, what comes next and its ticket are behind **More**. Each list says when its source was last
written, and says so plainly when that is long ago. An answer whose list is missing or was not read says that, not that
there is nothing. The rows come from the files that the state feed copies ([cadences.md](cadences.md)). When the feed
cannot read one of these files, or `work-import.json` that names them, the rows stay as they were and are marked with the
time of the first failed read. The page then says which of them could not be read (the list of open work, your own
list, the order of work or an audit), and gives no all-clear; for your own list the bell and Needs you say so too. The next good read clears the mark.
A point of your own list that holds something like a password or a key is left out; a point that gets one later
keeps its old text. The page then says how many points that concerns, never their text, and does not say that nothing waits for you. Without work
rows the page opens on Breakdown.

Where the state database keeps branch rows, **Breakdown** lists under the pull requests every branch that waits: what it
waits for, who has it, who does the next step and since when. Branches without an owner stand on top, the longest wait first.

Where an audit of unshipped work was read, **Now** ends with **Dropped work**: the pieces of the audit that were worth
something, by state: nobody on it, being worked on, has an owner and waits, part on main, on main, or let go. **All**
leaves the let-go pieces out. The pieces of one ticket count once; a ticket whose pieces have different states stands
under each of those states and once under **All**. **Live** and **Breakdown** have a **Dropped work** filter.
A piece gets its state only from the rows whose `piece` field names it as `<audit folder>#<first column>` (several are
joined by ` + `). A piece without such a row has nobody on it, and a name beside it changes nothing. It is **on main**
when its row is `done` and names a pull request or commit in `where`, `next`, `changed` or `waits`; **let go** when its
row is `letgo` and gives a reason; **part on main** when its row has `"main": "part"`. Of several rows an open one wins
over a closed one: while an open row names a piece, a closed row's `"main": "part"` does not count. The list has a search and filters. Each audit is named with the date its folder name starts with and how
long ago that was. While a piece has nobody on it, the answer about what is stuck does not say that every piece of work
has somebody.

Where the state database also holds the order of work, Now opens with that order in place of the three answers: the
goal, when the order last changed and why, what is in front, what was in front in the last two days and is now behind,
what is parked, and what needs you. The goal is one sentence, written with
`node scripts/state/lines.mjs heading "<sentence>" --by <who> --why <words>`; a new one replaces it.

In the ticket lists of Breakdown the column **Waiting on** has a word for each open ticket, and "Reason not known" for a held one with no recorded reason.
Names of steps and roles come from `scripts/lib/ui-names.json`; no page or report types one itself.

In Breakdown every row of the order of work says a state (in review, being built, waits, merged, part on main, part on main with the rest not found, let go or not
known), what it waits for, and how many of its tickets are on main. A row that is not known or let go says why: the source that
could not be read, or the reason it was let go. A merged ticket that is still open in Jira counts as on main unless something of it
is known to be open, and is not known while a source that would say so cannot be read; when nothing else is left, its row waits for the ticket to be closed.
The same list holds the dropped work that was not let go: a piece stands under the line that names its ticket, and the pieces on no line
of the chosen version follow under **Dropped work on no line**. A search or a ticket filter shows those in their own blocks again.

Four views draw the tickets: **Breakdown**
(promises or priorities against the steps, with filters), **Live** (what is worked on now, what waits and what is
next), **Waves** (open tickets ordered by what blocks them) and **Workflow** (how one change ships, step by step, with each
open pull request marked at the step where it stands; its steps come from one list that a test compares with the workflow files). Above its chart stand the **quality gates** between the code
and main: what each one checks, who does it, how long it takes, how often it fails and what waits there now. A number is shown only where
one is measured: the time from upload to merged comes from the state database, the time and the failures of the GitHub checks from the
newest pushes to pull requests that are at least an hour old, read every half hour. Lint and secret scan, and the proof, count what the check before an upload
(`scripts/cr/pr-check-prepublish.sh`) wrote into the state database in the last seven days; a check that got no answer counts neither way. Everything else says "no number yet". Where the database holds work rows, Live and Waves show them in the same form as tickets: a row
joins the ticket it names, any other row is an entry of its own, and the counts are rows plus the tickets on no row.
Waves draws what is tied to something else, with the card that holds back the most on top, and keeps three waiting cards
beside each blocker. **Show more** opens the rest and says how much it stands for. What is tied to nothing stands below
in groups by what it waits for. A click on a ticket opens its own page. When the stream bundle is built, its **Agents** block lists the agents working on it, and a click on a Claude
agent shows that agent's live stream there; the stream closes with the page or a hidden tab. A dash marks a step that nothing reports yet, and a
line under the heading gives the age of the Jira copy. The page does not wait for `gh` or for the open questions:
when neither has a recent answer it shows the rest, says which of the two is still being read, puts a dash on every
number that depends on it (with a step picked that is still being read, the groups of the list and **Show more** give no
count either), and asks again after two seconds.

Most people see the Status page without the part that is only for the operator of an install: no **Needs you** and no bell, no
promises, no owed proofs and no Fleet health. Health has no weekly
trends and Tool health no **Reviewers** tab then. The server leaves these out of its answer, and Breakdown starts from the epics and areas.
`himmelctl config set status.operatorView on` switches the operator's part on; not set means off.

**Needs you** (`#/status?view=needs`) shows your own list where the state database holds it: every point in its order,
with its number, under its heading, and each line to run with a **Copy** button. A line whose end is
missing, that has hidden characters or that holds a masked secret gets none, and says why. The bar counts only the points under a heading that
starts with "Now". Without that list it holds one card for each item that is ready for you: an operator row of the owed
ledger where the chief has written what you should do, why it has to be you and by when. A card can also name what
else is open on the same ticket. An item that is marked for you but is not ready is not counted. The bell lists the
ready items you have not marked as seen; **Mark as seen** removes one from the bell only, and it comes back if its
title, its step or its date changes or it becomes overdue. **Fleet health**, a closed line under the heading of the four views,
holds what is the chief's to act on, such as failing checks or an open pull request that no ticket, thread or bot
has, and the items that are not ready yet, each group with the reason. None of it is counted. Where a rented service
for test machines is set up, it also says what is left of its plan, how long that lasts at the average pace since the
plan renewed, and when it renews. When the ledger cannot
be read the page says so and keeps the last good cards.

Without tickets and without a state database, **Now** is the start view. It shows your projects, your last changes with
who read each one, what was stopped and why, and what you can set up next. Your changes are the commits with your own
Git address, the readers come from the review record of the project, and what was stopped from its log of hook runs. A
project without such a log says "Not recorded", not zero. Something you have not set up is offered there and is never
marked as a fault. With tickets the page opens on Breakdown, and the start view stays one click away under Now.

Full reference, endpoints and environment overrides:
[scripts/config-ui/README.md](../scripts/config-ui/README.md).

## The Chief board and roadmap tracker

Both belong to the himmel **chief**, the long-running session that
dispatches and watches workers ([glossary](glossary.md)). The tracker is a static HTML
file the chief renders from its own state; the board is the Fleet page above and has no HTML page.

- **Chief board** (`board.mjs`): fleet size against the cap, each worker's phase from
  LIVE to WRAPPED and what needs the chief. It writes only `<chief doc>.board.json`, from code, never by a
  chief turn; `--out` and `--view user` exit 2. `--changed` prints `CHANGED <path>` or
  `UNCHANGED <path>`.
- **Tracker** (`tracker.py`): release panels and a kanban by Jira version and
  theme. Run `node scripts/jira/dist/index.js mirror` first; without a mirror
  it has nothing to show. The Status page of the
  config UI shows the same tickets live.

Both are Linux-only chief tooling; an install without a chief does not
have them in use.

## Entry pages: audience

Who each of the nine user entry pages is written for.

| Page | Audience |
|---|---|
| `README.md` | newcomer |
| `docs/getting-started.md` | newcomer |
| `docs/setup/install.md` | newcomer |
| `docs/adoption-trail.html` | newcomer |
| `docs/daily-loop.md` | contributor |
| `docs/configuration.md` | contributor |
| `docs/commands-catalog.md` | contributor |
| `docs/setup/updating.md` | newcomer |
| `docs/ui.md` | newcomer and contributor |

## Keeping this page current

Adding a user-facing page or verb means updating this page, `llms.txt` and the
v1 release checklist step.
`bash scripts/docs/test-check-llms-links.sh` fails when a page id in
`scripts/config-ui/public/nav.js` is missing here.
