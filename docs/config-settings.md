# Every setting of `himmelctl config`

This page lists every setting that `himmelctl config` can read or change: its
name, what it does, the values it takes and where it is stored. How they work
together is on [Settings & configuration](configuration.md).

<!-- The parts between two marks are made from the tables himmelctl uses. Do not edit them here; run: node scripts/docs/gen-config-settings-page.mjs -->

## Settings here, keys in the keyring

- **Settings** live in two files in your home folder: `~/.himmel/himmel.conf`
  for how Himmel behaves, and `~/.himmel/config.json` for the policy of its
  gates and the rest. A project can also carry `.himmel/project.conf`, which
  everybody who works on it shares. The settings for clips live in your vault.
- **Keys and tokens never go into these files.** They go into the keyring of
  your system: the login Keychain on a Mac, the Secret Service on Linux. From
  your Himmel checkout, `scripts/lib/himmel-secrets put JIRA_API_TOKEN` asks for
  the value without showing it and stores it there.
- No setting on this page is meant for a key. `himmelctl config` does not notice
  when you type one, and would store it as plain text.
- Some programs still read their keys from the `.env` file of the checkout.
  [Settings & configuration](configuration.md#env-consumer-boundaries) says
  which keys each program loads from a file.

## List, read, set and reset

<!-- config-usage:start -->

```bash
himmelctl config list [<prefix>] [--json]
himmelctl config get <path>
himmelctl config set <path> <value> [--json] [--layer <l>] [--dry-run]
himmelctl config reset <path> [--yes] [--layer <l>] [--dry-run]
```

| Exit code | Meaning |
| --- | --- |
| 0 | done |
| 1 | write failed |
| 2 | bad path or value |
| 3 | operator-only refusal or your own no |
| 4 | written but unaudited |

<!-- config-usage:end -->

`--layer` says where a setting of `himmel.conf` is written:

- `computer`: `~/.himmel/himmel.conf`.
- `local`: `~/.himmel/himmel.conf.local`, never shared. It wins over `computer`.
- `project`: `.himmel/project.conf` of the project you are in. It wins over both,
  and only the settings marked below can stand there.
- `project-local`: `.himmel/project.conf.local` beside it, for you in this
  project and never shared. It wins over the other three and takes the settings a
  project can hold, and your Luna vault path.

Without `--layer` the value goes where it stands on this computer now, else to
`computer`, never to a file of the project. The `commit.*` settings are the exception: in the folder of a project
they are set and cleared for that project.

`config list` also says where each value comes from. `--dry-run` shows what would
be written and changes nothing. `--json` in `config set` takes the value as JSON,
which lists and objects need. `config reset` removes your value, so the default
counts again. `himmelctl config` alone prints the link to the settings page of the
[local dashboard](ui.md).

## Settings in himmel.conf

Each is one line in `himmel.conf`, under the name in the column "Stored as"; that
name works as a path too. Lanes and plugins are kept elsewhere, as the same column
says. A setting nobody has set has no value, and the program that reads it uses its
own. You or an agent can change them; only you can for a project, so with
`--layer project`, and `commit.*` in the folder of a project.

`config get` reads all of them except the plugins. `config reset` works for all
except a single step, a lane or a plugin: there, set `on` or `off`.

<!-- config-behaviour:start -->

| Setting | What it does | Values | Stored as | In a project |
| --- | --- | --- | --- | --- |
| `initiative` | Comma-separated workflow steps to perform proactively. | `off` or steps with commas between them | `HIMMEL_INITIATIVE` | no |
| `initiative.<name>` | Workflow steps performed proactively. | `on` or `off` | `HIMMEL_INITIATIVE` | no |
| `lanes.<name>` | Lane switches. | `on` or `off` | `scripts/lanes/lanes.local.json` in the Himmel checkout | no |
| `commit.tracker` | Where the tickets are: jira, github (the GitHub issues of this project), local (a local list) or none. | `jira`, `github`, `local` or `none` | `TRACKER` | yes |
| `commit.ticketIdRequired` | on (1): a commit must name a ticket. off (0): it may leave it out. Unset means on once a ticket system is chosen. | `on` or `off` | `TICKET_ID_REQUIRED` | yes |
| `commit.conventional` | on (1): commit and pull request titles start with words like fix: or feat: (Conventional Commits). pull-requests: only the titles of pull requests do. off (0): any title is fine. On by default means: when nobody chose, and the project has no commit rule of its own. A choice for the whole computer counts for new projects too. | `on`, `pull-requests` or `off` | `CONVENTIONAL_COMMITS` | yes |
| `hooks.plugin.<name>` | Plugin hook switches. | `on` or `off` | Claude Code's own plugin settings | no |
| `handover.root` | Directory holding task handover state. | an absolute path with no '.' or '..' part, quote, '#', '$', backslash or control character | `HANDOVER_DIR` | no |
| `luna.vaultPath` | Absolute path of your luna vault. | an absolute path with no '.' or '..' part, quote, '#', '$', backslash or control character; the folder must exist | `LUNA_VAULT_PATH` | no |
| `himmel.repo` | Absolute path of the himmel checkout. | an absolute path with no '.' or '..' part, quote, '#', '$', backslash or control character; the folder must exist | `HIMMEL_REPO` | no |
| `minerva.gate` | Minerva, before the first line of code: on or off (default on). | `on` or `off` | `HIMMEL_MINERVA_GATE` | yes |
| `tracker.teamMode` | Team mode for the tracker board: on or off (default off). | `on` or `off` | `HIMMEL_TRACKER_TEAM_MODE` | no |
| `status.operatorView` | Operator view of the Status page: on or off (default off). | `on` or `off` | `HIMMEL_STATUS_OPERATOR_VIEW` | no |
| `jira.testProject` | The one Jira project the live tests may write to, such as HTEST. | a Jira project key (`^[A-Z][A-Z0-9]+$`) | `JIRA_TEST_PROJECT` | no |

The names:

- `initiative.<name>`: `execute`, `prcheck`, `pr`, `ticket`, `merge`, `public`, `handover`
- `lanes.<name>`: `haiku`, `sonnet`, `opus`, `fable`, `codex`, `copilot-cli`, `codex-exec`, `antigravity-t3`, `antigravity-t3-design`, `antigravity-t3-creative`, `antigravity-t3-chief`, `codex-t3`, `codex-t3-design`, `codex-t3-creative`, `grok-t3`, `cursor-t3`, `ollama-local`, `openrouter-free`, `openrouter-claude`, `ollama-cloud`
- `hooks.plugin.<name>`: `github`, `feature-dev`, `plugin-dev`, `code-review`, `ralph-loop`, `pyright-lsp`, `agent-sdk-dev`, `claude-code-setup`, `code-simplifier`, `commit-commands`, `playground`, `skill-creator`

<!-- config-behaviour:end -->

### The other lines of himmel.conf

Their path is their name in the file. Each takes one line of text. Only you can
change them: `config set` and `config reset` refuse in an agent's session, with exit
code 3.

<!-- config-lines:start -->

| Setting | What it does | In a project |
| --- | --- | --- |
| `USER_SLUG` | Your stable operator identifier. | no |
| `LUNA_VAULT_AUTOCOMMIT` | Local-only luna vault auto-commit switch (1 = on). | no |
| `HIMMEL_DOC_FRESHNESS` | Documentation freshness check switch. | yes |
| `HIMMEL_INITIATIVE_AFK` | Initiative mode for unattended sessions. | no |
| `HIMMEL_AFK` | Away-from-keyboard workflow switch. | no |
| `HIMMEL_WHERE_ARE_WE` | Session position reminder switch. | no |
| `HIMMEL_WHERE_ARE_WE_STALE_HOURS` | Hours before a context reminder is stale. | no |
| `HIMMEL_WORKTREE_NUDGE` | Worktree reminder switch. | no |
| `HIMMEL_UPDATE_AUTOSTASH` | Automatic named stash during an update. | no |
| `CR_PROFILE` | Comma-separated code-review panel selection. | yes |
| `CR_CLAUDE_AGENTS` | Claude reviewer agents for the review panel. | yes |
| `TICKET_ID_PATTERN` | Regular expression matching a ticket ID. | yes |
| `TICKET_ID_EXEMPT_AUTHORS` | Authors exempt from the ticket-ID check. | yes |
| `HIMMEL_MINERVA_QUESTIONS` | Minerva: changes to the questions before the first line of code, as name=what or name=what: words, separated by semicolons. | yes |
| `HIMMEL_MINERVA_LINES` | Minerva: two numbers of new lines, from which a ticket is large and from which a risky one needs a plan (default 200 50). | yes |
| `JIRA_EMAIL` | Atlassian account email paired with your Jira token. | yes |
| `JIRA_PROJECTS` | Jira projects this installation works with. | yes |
| `JIRA_PROJECT_KEY` | Default Jira project prefix, such as ABC. | yes |
| `JIRA_CLOUD_ID` | Atlassian cloud site identifier. | no |
| `GCP_CI_PROJECT_ID` | Google Cloud project used for CI. | no |
| `SNYK_ORG_ID` | Snyk organization identifier. | no |
| `FLEET_ASSIGNEES` | Jira accounts that count as your own agents, besides the account of the Jira token: account ids with commas between them. | no |
| `SNYK_ORG_SLUG` | Human-readable Snyk organization slug. | no |
| `VERCEL_TEAM_ID` | Vercel team identifier. | no |
| `VERCEL_USER_ID` | Vercel account identifier. | no |
| `ANTHROPIC_API_ORG_ID_A` | Anthropic organization identifier for account A. | no |
| `ANTHROPIC_API_ORG_ID_B` | Anthropic organization identifier for account B. | no |
| `ANTHROPIC_API_ORG_ID_C` | Anthropic organization identifier for account C. | no |
| `ANTHROPIC_API_ORG_ID_D` | Anthropic organization identifier for account D. | no |
| `CLAUDE_HUD_ALLOW_EXTRA_CMD` | Allow the HUD extra-command segment. | no |
| `HIMMEL_WHERE_ARE_WE_ROLLUP_TTL` | Lifetime of the cached session-position rollup. | no |
| `HIMMEL_WHERE_ARE_WE_SEG_TIMEOUT` | Timeout for a session-position segment. | no |
| `HIMMEL_JIRA_NUDGE` | Jira task reminder switch. | no |
| `CR_APP` | Code-review application selection. | no |
| `CR_PUBLIC_REPO` | Public repository used by review tooling. | no |
| `CLAUDE_END_SESSION_WIKI` | End-of-session wiki switch. | no |
| `SKILL_INDEX_DIR` | Directory holding the skill index. | no |
| `JIRA_BASE_URL` | Your Atlassian site URL. | yes |
| `TELEGRAM_CHAT_ID` | Telegram chat that receives notifications. | no |
| `TELEGRAM_GROUP_CHAT_ID` | Telegram group that receives group notifications. | no |
| `TELEGRAM_ALERTS_CHAT_ID` | Telegram group for security and station alerts: a negative Telegram group id; anything else goes to your DM. | no |
| `TELEGRAM_STATUS_CHAT_ID` | Telegram group for status reports: a negative Telegram group id; anything else goes to your DM. | no |
| `WHISPER_MODEL` | Full path of the Whisper model file. | no |

<!-- config-lines:end -->

## Settings in your vault

These belong to the vault, so they count for every project that uses it. They need a
vault: set `luna.vaultPath` first. A file that is a link is never changed.

<!-- config-clips:start -->

| Setting | What it does | Values | Stored as |
| --- | --- | --- | --- |
| `clips.all` | on: pages and posts become notes in the vault. off: nothing new is saved or fetched. | `on`, `off` | `.clip-settings.json` in your vault |
| `clips.browser` | on: Himmel completes what the browser saved. off: it leaves those notes as they are. | `on`, `off` | `.clip-settings.json` in your vault |
| `clips.telegram` | on: a link sent to the Telegram bot becomes a note. off: the bot says that it did not save it. | `on`, `off` | `.clip-settings.json` in your vault |
| `clips.x` | on: posts on X are saved and read. off: neither. | `on`, `off` | `.clip-settings.json` in your vault |
| `clips.reddit` | on: posts on Reddit are saved and read. off: neither. | `on`, `off` | `.clip-settings.json` in your vault |
| `clips.repos` | on: code projects are saved and looked up. off: neither. | `on`, `off` | `.clip-settings.json` in your vault |
| `clips.form.page` | Your own form for the note of a page that the Telegram bot saves. Unset means Himmel's own form. | text, up to 3000 characters from the page | `.clip-templates/page.md` in your vault |
| `clips.form.x` | Your own form for the note of a post on X that the Telegram bot saves. Unset means Himmel's own form. | text, up to 3000 characters from the page | `.clip-templates/x.md` in your vault |
| `clips.form.reddit` | Your own form for the note of a post on Reddit that the Telegram bot saves. Unset means Himmel's own form. | text, up to 3000 characters from the page | `.clip-templates/reddit.md` in your vault |
| `clips.form.repos` | Your own form for the note of a code project on GitHub that the Telegram bot saves. Unset means Himmel's own form. | text, up to 3000 characters from the page | `.clip-templates/repos.md` in your vault |

<!-- config-clips:end -->

## Settings in config.json

They are stored in `~/.himmel/config.json`, under the name in the first column. A
name above these, such as `luna.cadence`, takes the whole group as JSON. "Not set"
means the file holds no value and the program that reads it uses its own.

### You or an agent can change these

Nothing reads `reports` today.

<!-- config-open:start -->

| Setting | What it does | Values | Default |
| --- | --- | --- | --- |
| `vm.mode` | Where test VMs run: local, remote or none. | `local`, `remote`, `none` | not set |
| `luna` | Luna vault path, cadence schedule and PHI declaration. | an object with `--json` | see its parts |
| `luna.cadence.enabled` | Part of `luna`. | `on` or `off` | `off` |
| `luna.cadence.schedules.fetchHealth.time` | Part of `luna`. | a local time, `HH:MM` | `01:30` |
| `luna.cadence.schedules.fetchHealth.day` | Part of `luna`. | `MON`, `TUE`, `WED`, `THU`, `FRI`, `SAT`, `SUN` | not set |
| `luna.cadence.schedules.harvest.time` | Part of `luna`. | a local time, `HH:MM` | `02:00` |
| `luna.cadence.schedules.harvest.day` | Part of `luna`. | `MON`, `TUE`, `WED`, `THU`, `FRI`, `SAT`, `SUN` | not set |
| `luna.cadence.schedules.synthesize.time` | Part of `luna`. | a local time, `HH:MM` | `03:00` |
| `luna.cadence.schedules.synthesize.day` | Part of `luna`. | `MON`, `TUE`, `WED`, `THU`, `FRI`, `SAT`, `SUN` | not set |
| `luna.cadence.schedules.health.time` | Part of `luna`. | a local time, `HH:MM` | `04:00` |
| `luna.cadence.schedules.health.day` | Part of `luna`. | `MON`, `TUE`, `WED`, `THU`, `FRI`, `SAT`, `SUN` | `SUN` |
| `luna.cadence.models.harvest` | Part of `luna`. | text | the model Himmel's routing picks |
| `luna.cadence.models.synthesize` | Part of `luna`. | text | the model Himmel's routing picks |
| `luna.cadence.models.health` | Part of `luna`. | text | the model Himmel's routing picks |
| `luna.phi.declared` | Part of `luna`. | `on` or `off` | `off` |
| `bridge.enabled` | Whether the Telegram bridge is enabled. | `on` or `off` | `off` |
| `jira.sectorField` | Jira custom field that holds the sector. | text | not set |
| `station.heal` | Whether the station pulse may heal a station that is behind: on (default) or off. | `on`, `off` | not set |
| `reports` | Report day zone and shift cut rule. | an object with `--json` | see its parts |
| `reports.report_day` | Part of `reports`. | `local`, `utc` | not set |
| `reports.shift_idle_min` | Part of `reports`. | a whole number from 1 to 1440 | not set |
| `reports.shift_cuts` | Part of `reports`. | a list of two times, the earlier one first, with `--json` | not set |
| `reports.shift_min_run_h` | Part of `reports`. | a number of hours above 0, up to 24 | not set |

<!-- config-open:end -->

### Only from your own terminal

These are protected. `config set` and `config reset` refuse them with exit code 3
when an agent runs them, and also behind a `!` in an agent's chat. The terminal in
T3 Code that you open and type in yourself counts as your own.
`egress.firecrawl_base_url` goes before `FIRECRAWL_BASE_URL`.

<!-- config-protected:start -->

| Setting | What it does | Values | Default |
| --- | --- | --- | --- |
| `version` | Schema version of config.json. | only `1` | `1` |
| `vm.pool` | Clone pool: source VM, baseline snapshot, clone name prefix and how many clones. | an object with `--json` | see its parts |
| `vm.pool.source` | Part of `vm.pool`. | text | not set |
| `vm.pool.snapshot` | Part of `vm.pool`. | text | not set |
| `vm.pool.prefix` | Part of `vm.pool`. | text | not set |
| `vm.pool.max` | Part of `vm.pool`. | a whole number | not set |
| `vm.registry` | Extra test VMs, by name, with their OS and SSH port. | an object with `--json`, or one entry as `vm.registry.<name>` | not set |
| `vm.places` | Where tests may run, in order: local-vm, ssh, google, boat or instabox. Not set keeps each program's own setting; an empty list rents nothing. | a list with `--json` | not set |
| `vm.rentedMac` | Rented Macs at InstaBox: your own Mac image and the most minutes in 24 hours. Not set rents no Mac. | an object with `--json` | see its parts |
| `vm.rentedMac.snapshot` | Part of `vm.rentedMac`. | text | not set |
| `vm.rentedMac.minutesPerDay` | Part of `vm.rentedMac`. | a whole number | not set |
| `vm.remote` | SSH target, port and key of the remote VM host. | an object with `--json` | see its parts |
| `vm.remote.ssh` | Part of `vm.remote`. | text | not set |
| `vm.remote.port` | Part of `vm.remote`. | a whole number | not set |
| `vm.remote.identity` | Part of `vm.remote`. | text | not set |
| `bridge.envPath` | Left over from an older install. Nothing reads it. | text | not set |
| `bridge.whisper` | Left over from an older install. Nothing reads it. | an object with `--json` | see its parts |
| `bridge.whisper.cli` | Part of `bridge.whisper`. | text or `null` | not set |
| `bridge.whisper.model` | Part of `bridge.whisper`. | text | not set |
| `bridge.whisper.modelPath` | Part of `bridge.whisper`. | text | not set |
| `jira.sectorAreas` | Your own list of areas, once you change the recommended ones. | a list of texts with `--json` | not set |
| `policy.peer_taint_scope` | Which sessions the peer-taint gate binds. | `off`, `all`, or a list of projects with `--json` | not set |
| `t3` | T3 Code instance settings. | an object with `--json`, or one entry as `t3.<name>` | see its parts |
| `t3.instance_allowlist` | Part of `t3`. | a list of texts with `--json` | not set |
| `t3.instance_narrow` | Part of `t3`. | a list of texts with `--json` | not set |
| `egress` | Egress consents and endpoints. | an object with `--json` | see its parts |
| `egress.google_private_corpora_ok` | Part of `egress`. | `on` or `off` | not set |
| `egress.openrouter_salus_blocked` | Model vendors, or full vendor/model names, that never see salus content through OpenRouter. Empty by default. | a list of names with `--json` | not set |
| `egress.firecrawl_base_url` | Part of `egress`. | an `https` address | not set |
| `egress.x_api_posts_per_month` | Part of `egress`. | a whole number from 1 to 10000 | not set |
| `graphify` | Consents and repos the graphify egress fence reads. | an object with `--json` | see its parts |
| `graphify.salus_ollama_cloud_ok` | Part of `graphify`. | `on` or `off` | not set |
| `graphify.semantic_api_ok` | Part of `graphify`. | `on` or `off` | not set |
| `graphify.choices` | Part of `graphify`. | an object with `--json` | not set |
| `telegram` | Telegram chats and routing. | an object with `--json`, or one entry as `telegram.<name>` | not set |
| `telegram.bots` | Further Telegram bots beside your first one. Each has a name, a key and a list of people of its own. Whoever may write to a bot can have it read the files on this computer, so switch on only bots whose people you trust. | text; `config set` asks you first | not set |
| `telegram.project` | The one project your private chat with the Telegram bot reads, as a full path. The bot itself only reads. Commands this project starts by itself in Claude Code (hooks) run here too, and its environment settings count, without a further question. Pick only a project you trust. | text; `config set` asks you first | not set |
| `keys.store` | Where your keys live: keyring (this computer, the default) or 1password. With a vault, this computer's keyring keeps a copy that programs read. | `keyring`, `1password` | not set |
| `api_lane` | Station owner's API spend grants. | an object with `--json` | see its parts |
| `api_lane.judge_subscription_fallback_ok` | Part of `api_lane`. | `on` or `off` | not set |
| `models` | Preferred model per family. | an object with `--json` | see its parts |
| `models.gpt` | Part of `models`. | text | not set |
| `lane_grants` | Capabilities granted to each lane. | an object of lists with `--json`, or one list as `lane_grants.<name>` | not set |
| `lane_grants_origin` | Repository the lane grants are pinned to. | text | not set |
| `lane_grants_hosts` | Network host lists per lane. | an object with `--json`, or one entry as `lane_grants_hosts.<name>` | not set |

<!-- config-protected:end -->

## Policy of the gates

Protected too, and stored under `policy` in `~/.himmel/config.json`. By default none
is set. Each takes one text or number. Any name in capital letters is accepted
after `policy.`, so check the spelling. These are the ones Himmel describes:

<!-- config-policy:start -->

| Setting | What it does |
| --- | --- |
| `policy.CR_IMPL_FAMILY_SINCE` | UTC cutover date for cross-family review. A YYYY-MM-DD date enables family review for stamped branches and branches cut on or after that date. |
| `policy.CR_REQUIRE_CROSS_MODEL` | Require a non-Claude reviewer. A true value refuses a Claude-only review panel. |
| `policy.CR_FLOOR_FALLBACK` | Fallback when cross-model review cannot run. claude-only permits the Claude-only fallback. |
| `policy.ARMAUTOMERGE` | Default automatic-merge arming switch. A true value arms automatic merging, still subject to every merge gate. |
| `policy.ENV_MIGRATION_CONSENT` | Operator consent for an unattended .env migration. A true value lets himmel-update finish scripts/setup/migrate-env.sh with no terminal prompt; the backup, verify and remove steps still apply. |
| `policy.HIMMEL_FLEET_CAP` | How many workers may run at once. A whole number; a new arm is refused once the fleet reaches it, and 4 applies when unset. |
| `policy.FUNDED_MAX_PCT_CODEX` | Used percent at which the Codex bank counts as spent, 1 to 100 (default 100). |

<!-- config-policy:end -->

### Modes of the guards

Also protected. `enforce` refuses the step, `warn` lets it pass with a message,
`off` does nothing. A guard with an older switch follows that switch until you set
its mode. Some of these guards are not started by anything today:
[Workflow-guard switches](configuration.md#workflow-guard-switches) says which.
What the guards do for you is on [Every guardrail](every-guardrail.md).

<!-- config-guards:start -->

| Setting | Values | Default | Older switch, `on` or `off` |
| --- | --- | --- | --- |
| `policy.guards.block-subagent-park` | `enforce`, `warn`, `off` | `off` | `policy.workflowGuards.subagent_park` |
| `policy.guards.guard-chief-dispatch` | `enforce`, `warn`, `off` | `off` | `policy.workflowGuards.chief_dispatch` |
| `policy.guards.guard-worker-wakeup` | `enforce`, `warn`, `off` | `off` | `policy.workflowGuards.worker_wakeup` |
| `policy.guards.agy-native-orchestration` | `enforce`, `warn`, `off` | `off` | `policy.workflowGuards.antigravity_orchestration` |
| `policy.guards.rogue-schedule` | `enforce`, `warn`, `off` | `off` | `policy.workflowGuards.antigravity_orchestration` |
| `policy.guards.agy-manage-task-input` | `enforce`, `warn`, `off` | `off` | `policy.workflowGuards.antigravity_orchestration` |
| `policy.guards.agy-subagent-registry` | `enforce`, `warn`, `off` | `off` | `policy.workflowGuards.antigravity_orchestration` |
| `policy.guards.agy-subagent-type` | `enforce`, `warn`, `off` | `off` | `policy.workflowGuards.antigravity_orchestration` |
| `policy.guards.leaf-non-delegation` | `enforce`, `warn`, `off` | `enforce` | none; nothing reads the mode today |
| `policy.guards.route-discipline` | `enforce`, `warn`, `off` | `enforce` | none; nothing reads the mode today |
| `policy.guards.pull_request_create` | `enforce`, `warn`, `off` | `enforce` | none; nothing reads the mode today |
| `policy.guards.pull_request_review` | `enforce`, `warn`, `off` | `enforce` | none; nothing reads the mode today |
| `policy.guards.t3-non-fresh-bound-interval` | `enforce`, `warn`, `off` | `enforce` | none; nothing reads the mode today |
| `policy.guards.worktree-ceiling` | `enforce`, `warn`, `off` | `off` | `policy.workflowGuards.worktree_ceiling` |
| `policy.guards.implementor-lane-steering` | `enforce`, `warn`, `off` | `off` | `policy.workflowGuards.implementor_lane_steering` |
| `policy.guards.rogue-codex-exec` | `enforce`, `warn`, `off` | `off` | `policy.workflowGuards.rogue_codex_exec` |

These take one value only, so there is nothing to change: `policy.guards.block-edit-on-main`, `policy.guards.block-git-stash`, `policy.guards.block-whole-disk-search`, `policy.guards.check-write-hold`, `policy.guards.guard-worker-context-handoff`, `policy.guards.read-clamp`, `policy.guards.redirect-webfetch-walled-hosts`, `policy.guards.stop-chief-ask-mirror`, `policy.guards.stop-chief-idle-guard`, `policy.guards.stop-chief-telegram-reply`.

All other guards always enforce. `config list` counts them and does not list them.

<!-- config-guards:end -->

### Limits

Also protected. `config set` stores these numbers, but no program uses them yet.
The last column has the name that is read today;
[Settings & configuration](configuration.md) explains most of them.

<!-- config-limits:start -->

| Setting | Values | Default | What is read today |
| --- | --- | --- | --- |
| `policy.limits.worktreeCeiling` | a whole number of 0 or more | `100` | `HIMMEL_WORKTREE_CEILING` |
| `policy.limits.worktreeAlarm` | a whole number of 0 or more | `70` | `HIMMEL_WORKTREE_ALARM` |
| `policy.limits.fleetCap` | a whole number of 1 or more | `4` | `HIMMEL_FLEET_CAP` |
| `policy.limits.dispatchMaxConcurrent` | a whole number of 1 or more | `3` | `HIMMEL_DISPATCH_MAX_CONCURRENT` |
| `policy.limits.subagentCaps.spawnDepth` | a whole number of 1 or more | `2` | `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH` |
| `policy.limits.subagentCaps.maxConcurrent` | a whole number of 1 or more | `20` | `CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS` |
| `policy.limits.readClampLines` | a whole number of 1 or more | `2000` | `HIMMEL_READ_CLAMP_LINES` |
| `policy.limits.criticTimeout` | a whole number of 1 or more | `240` | `CRITIC_TIMEOUT_SECS` |
| `policy.limits.afk.limit` | a whole number of 1 or more | `5` | `AFK_LIMIT` |

<!-- config-limits:end -->

### Feature switches

<!-- config-features:start -->

Himmel has no feature switch of this kind today, so there is no name to set.

<!-- config-features:end -->
