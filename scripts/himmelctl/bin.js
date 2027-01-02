#!/usr/bin/env node
'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const readline = require('readline');
const { spawnSync } = require('child_process');
const { withProfileLock } = require('./lib/profile-lock.js');
const { himmelIdentity, cacheDir, profileForVault, optInFlags, which, onlyMacStandIns, displayPath, shellQuote, nodeScriptCmd, resolveBash, primaryCheckoutRoot, inClaudeSession } = require('./lib/helpers.js');
const launcherLib = require('./lib/launcher.js');
const uninstallWrapperLib = require('./lib/uninstall-wrapper.js');
const standaloneBundleLib = require('./lib/standalone-bundle.js');
const tarballUpdateLib = require('./lib/tarball-update.js');
const stateLib = require('./lib/state.js');
const statusReportLib = require('./lib/status-report.js');
const { expandHome } = statusReportLib;
const installEngineLib = require('./lib/install-engine.js');
const repoFactsLib = require('./lib/repo-facts.js');
const probesLib = require('./lib/probes.js');
const depsEngineLib = require('./lib/deps-engine.js');
const adopterProfileLib = require('./lib/adopter-profile.js');
const contributorProfileLib = require('./lib/contributor-profile.js');
const lunaConfigLib = require('./lib/luna-config.js');
const vaultsLib = require('./lib/vaults.js');
const { isStampedLunaVault } = vaultsLib;
const clipConfigLib = require('./lib/clip-config.js');
const bridgePersistenceLib = require('./lib/bridge-persistence.js');
const uiServiceLib = require('./lib/ui-service.js');
const cadenceEmitLib = require('./lib/cadence-emit.js');
const SECRETS_MANIFEST = require('./lib/secrets-manifest.json');
const RETIRED_SETUP_KEYS = ['PERPLEXITY_API_KEY', 'XAI_API_KEY'];
const secretStoreLib = require('./lib/secret-store.js');
const secretPromptLib = require('./lib/secret-prompt.js');
const CADENCE_REGISTRY = require('./lib/cadence-registry.json').cadences;
const RETIRED_CADENCE_IDS = ['codex-sweep', 'repo-sync', 'graphmap'];

const provLib = require('./lib/provenance.js');
const behaviourConfigLib = require('./lib/behaviour-config.js');
const settingsHistoryLib = require('./lib/settings-history.js');
let provStep = '';

function provWarn(e) {
  console.error(`himmelctl: WARN: provenance ledger not updated (${e && e.message ? e.message : e})`);
}

function provOpen(args) {
  try {
    provLib.provBegin(['--writer', 'himmelctl', '--target', process.cwd(), '--root', process.env.HIMMELCTL_REPO_ROOT || himmelRealRoot(),
      ...(args && args.dryRun ? ['--dry-run'] : []), '--', ...process.argv.slice(2)]);
  } catch (e) { provWarn(e); }
}

function provClose(rc) {
  try {
    provLib.provEnd(rc === 0 ? 'ok' : 'failed', rc === 0 ? '' : provStep);
  } catch (e) { provWarn(e); }
  provStep = '';
}

async function provSession(fn) {
  let rc;
  try {
    rc = await fn();
    return rc;
  } finally {
    provClose(rc);
  }
}

function prov(recArgs) {
  try {
    const dry = provLib.provRecord(recArgs);
    if (dry) console.log(dry);
  } catch (e) { provWarn(e); }
}

function provBefore(p, spec) {
  let pre;
  try {
    pre = fs.existsSync(p)
      ? { op: 'replace', flags: ['--pre-text', fs.readFileSync(p, 'utf8'), ...(spec.cls === 'keep' ? [] : ['--backup'])] }
      : { op: 'create', flags: ['--pre-absent'] };
  } catch (e) {
    provWarn(e);
    return () => {};
  }
  return () => prov([pre.op, spec.kind || 'file', p, ...pre.flags, '--post-file', p,
    '--scope', spec.scope, '--class', spec.cls, ...(spec.row ? ['--row', spec.row] : [])]);
}

const GIT_SOURCE = process.platform === 'darwin' ? 'xcode-select --install' : 'https://git-scm.com/downloads';
const HARD_GATE_TOOLS = ['bash', 'git', 'jq', 'python3'];
const NEW_INSTALL_TOOLS = ['jq', 'python3', 'gitleaks', 'shfmt'];

const USAGE = `usage: himmelctl <command> [options]

commands:
  migrate-scopes --dry-run | --adopt <path>... | --remove [--yes] | --undo
                          move this station from user-scope wiring to given
                          projects; --remove and --undo are operator-only
  install                install himmel into this project or your user scope
  uninstall [--dry-run|-n] [--yes] [--scope project | --purge-state]
                          offboard himmel from this machine (thin wrapper)
                          --scope project takes it out of the current project
                          only: other projects and himmel itself stay;
                          --dry-run lists every path, plugin, hook and settings
                          key it would remove and touches nothing;
                          default removes himmel's CODE only — operator STATE
                          (telegram pairing, bridge state) and the search tool
                          stay; --purge-state removes STATE, may ask about the tool
                          uninstall exit codes: 0 = torn down,
                          2 = refused (non-interactive without --yes) or
                          incomplete teardown (a required step could not run),
                          3 = declined by the operator or teardown refused
                          a wet run against a non-fixture HOME,
                          any other non-zero code = the teardown script's own rc.
  update                  update this himmel checkout — thin wrapper around
                          scripts/himmel-update.sh (same engine as
                          /himmel-ops:himmel-update): full dependency-chain check/update
                          with per-item status + abort-on-first-failure. A
                          release-tarball install in the versioned layout
                          (<base>/<version>/ + <base>/current) instead
                          downloads, verifies and extracts the latest release
                          into a new version dir, then swaps current.
                          Options: -v/-vv/-vvv/--verbose (full step output;
                          the default shows changes, warnings, errors and
                          the status table), --no-color, --no-sudo; the
                          full transcript is always logged to
                          ~/.himmel/logs/himmel-update-<timestamp>.log
  --version [--all]       print the himmel version, git describe string and
                          commit; --all also prints one line per updatable
                          component (himmel checkout, plugins, jira CLI, qmd,
                          luna template, node/npm/bun)
                          with installed vs available — read-only; exit 1 when
                          any is behind, 3 when none is but one is unknown
  profile              inspect/toggle the two-tier plugin profile — thin
                          wrapper around scripts/machine-setup/plugin-profile.sh
                          (same engine as /profile):
                            profile list [--json]
                            profile lean | profile full
                            profile enable <spec> | profile disable <spec>
                          <spec> is plugin@marketplace, or a bare name when
                          unambiguous; --dry-run prints the plugin-toggle
                          commands instead of running them
  cgroup <print|capture|check> --stage <1a|1b|2|3> [--step <OP>] [--rollback]
                          cgroup memory steps of a station stage: print shows a
                          stage's commands only when a VM rehearsal record of
                          its current shape exists; capture saves the live
                          values a step names; check compares them (PASS, or
                          FAIL <unit> <property> <want> <got>, exit 1);
                          check --rollback compares with the capture taken
                          before the step. --class is reserved.
  skill-scan [--stage2] [--report-dir <dir>] [<path>...]
                          SkillSpector scan of every skill directory under each
                          path (default: here). Stage 1 static + OSV by default;
                          --stage2 adds the AI review via an API key only.
                          exit 0 clean, 1 findings, 2 not scanned, 4 blocked
  ticket new|get|status|comment|list
                          the tickets of the project you stand in, the same for
                          Jira, GitHub issues and the local list; 'ticket' alone
                          explains each
  minerva start|check|show what a ticket needs first, asked before the first
                          line of code; 'minerva' alone explains each
  t3-compact vacuum       Linux: compact the T3 database through T3's own offline
                          doctor, after a holder probe and a cold backup
  t3-compact plan         write a plan of long-settled childless threads, print its sha
                          (needs a T3 CLI with thread delete)
  t3-compact apply --plan <file> --confirm <sha>
                          refuses every plan: the usage store it needs is removed
  t3-update-compare --clone <dir> <old tag> <new tag>
                          what two T3 Code builds differ in, where himmel
                          depends on them. exit 0 nothing gone, 1 something is,
                          2 could not compare
  status                 read-only severity diff of installed vs desired items;
                          run from the adopted project's root for project scope,
                          or from the himmel checkout for user scope
  projects [--json] [--guard]
                          list the projects himmel was given (adopted at project
                          scope): path, items wired and their state, adoption
                          time; --guard adds launch-guard's verdict
  projects remove <path>  operator-only: unwire a given project's station items,
                          strip its local files, drop it from the list
  vault list [<folder>] [--json]
                          the notes vaults on this computer: what Obsidian knows,
                          ~/Notes, the connected one, and <folder>
  vault connect [<vault>] [--read <folder>]... [--no-sessions] [--team] [--pull]
                [--also <project>]... [--weekly-check] [--with-search]
                [--name <folder> | --bare] [--dry-run] [--json]
                          <vault> is a folder, or the address of a git repository
                          that is not here yet (it is put in ~/Notes); without
                          one, a new folder ~/Notes is made with himmel's structure
                          (inbox, projects, areas, resources, archive, journal,
                          maps, templates); --bare: without it. Session notes go into
                          one folder of himmel's own there (default: Himmel) and
                          nothing else is changed. In a git repository with a
                          remote they stay in ~/Notes/Himmel, unless --team.
                          --read: a folder agents may read, as often as needed;
                          --also: another project in the vault whose notes they
                          may read too;
                          --pull: get the team's newest notes when a session
                          starts; --no-sessions: only look up; --with-search:
                          agents search these folders by meaning, on this computer;
                          --weekly-check: once a week, when a session starts, a
                          report of links that lead nowhere and notes nothing
                          links to, written into himmel's own folder;
                          --json: the last line says what changes, or what is
                          connected now
  vault disconnect        takes the connection out of this project; the vault
                          stays as it is, with the notes written so far
  ensure                  converge this target toward its desired manifest state:
                          installs/wires whatever status reports red/degraded.
                          By default this is CONVERGE-ONLY —
                          unwiring/disabling a removable item that's no longer
                          desired is a separate, higher-risk consent gated
                          behind --prune (never bundled into the same Y/n as a
                          converge); run from the same location the
                          corresponding install was run from, same as status
  approve <id>            answer an AFK request from an SSH shell: asks for the
                          4-character nonce from the notice and the 6-digit code
                          (stdin or a masked prompt), and sends them to the root
                          afk-sudo helper; runs only as the config's operator_user
                          approve status <id>   print the request's state
  deny <id>               deny a pending AFK request, same identity rule
  config                  prints the link to the UI Configure page, where himmel
                          capabilities (initiative steps, delegation lanes, opt-in
                          hooks) are toggled without hand-editing files; scripts use:
                            config help   every choice, its values and what it does
                            config list [<prefix>] [--json]
                            config get <path>
                            config set <path> <value> [--json] [--layer <l>] [--dry-run]
                            config reset <path> [--yes] [--layer <l>] [--dry-run]
                          every setting of himmel.conf is a path by its own
                            name, such as CR_PROFILE; config list shows
                            them and says what each one does
                          --layer says where such a setting stands: computer
                            (himmel.conf), local (himmel.conf.local, never
                            shared), project (.himmel/project.conf, shared
                            with the project) or project-local (the same with
                            .local at the end: you, in this project, never
                            shared); the last two take a few settings only.
                            Without it: where the value stands on this
                            computer now, else computer; never a project's file
                          config.json paths (policy.*, features.*,
                            reports.*, ...) are listed by config list; a
                            protected one is set only from your own terminal,
                            T3 Code's included.
                            Exit: 0 done, 1 write failed, 2 bad path or value,
                            3 operator-only refusal or your own no,
                            4 written but unaudited
                          the switches below take on|off:
                          get/set paths: initiative.<step>, lanes.<id>
                          commit.tracker <jira|github|local|none>,
                            commit.ticketIdRequired <on|off>,
                            commit.conventional <on|pull-requests|off>: the commit rules.
                            Run in the folder of a project they count for that
                            project only (its .himmel/project.conf), elsewhere
                            for the whole computer (~/.himmel/himmel.conf)
                          minerva.gate <on|off>: ask for "minerva start" before
                            the first line of code; counts where the commit
                            rules count
                          set-only: handover.root <dir> (HANDOVER_DIR, created
                            if missing), luna.vaultPath <dir> (LUNA_VAULT_PATH,
                            an existing directory), himmel.repo <dir>
                            (HIMMEL_REPO, an existing directory); an absolute path, written
                            to ~/.himmel/himmel.conf
                          set-only: hooks.plugin.<name> (runs claude plugin
                            enable/disable). hooks.improveOnSubmit is a
                            launching-shell env var, not settable here; config
                            get does not report hook state (rc 2)
  scope                   switch the install's scope, or read it:
                          'scope get' / 'scope status' print the current scope;
                          'scope set <project|user>' re-projects the install to
                          the target scope — wires the target scope AND unwires
                          the old scope (interactive confirm; --yes skips it;
                          --dry-run prints the plan); refuses to leave any item
                          wired in BOTH scopes (fail-closed) — a refusal that
                          made ZERO mutation exits 3, distinct
                          from exit 1/2 for a real error or a usage/consent
                          problem; the fail-closed pre-flight runs BEFORE the
                          --dry-run check, so --dry-run predicting THAT refusal
                          also exits 3, not 0
  switches [--json]       the on/off switches: state, since, reason, owner, where it
                          lives and the way back. 'switches off <id> --reason
                          <text>' and 'switches on <id> [--yes]' flip existing
                          cron jobs only; everything else is listed with the
                          operator's command.
                          Exit: 0 done, 1 failed, 2 unknown id or bad usage,
                          3 refused
  trust on|off|status     wire, unwire, or report the trust shadow ledger's hook
                          entries in this project's .claude/settings.json
                          Idempotent, and 'off' removes only
                          what it added — the recorder's whole claim is that
                          adding it and removing it are both zero behaviour
                          change. (Exactly byte-for-byte for any file with
                          existing hooks; an event array that was EMPTY and then
                          wired into normalizes to absent, which is invisible to
                          every consumer.) Hooks take effect on the next matching
                          event — no restart needed.
                          Confirm with
                          ${nodeScriptCmd(path.join(himmelRoot(), 'scripts/trust/shadow-ledger.mjs'))} report
                          (an absolute path, so it runs from any directory):
                          it must show non-zero rows AND a PROVEN collection
                          line. "It is wired" is a different claim from "it is
                          recording", and both are different from "the rate can
                          be trusted"
  bridge disable [--dry-run]
                          turn the Telegram bridge off: the exact reverse of
                          'bridge enable'. Stops and removes the persistence (the
                          systemd user unit on Linux, the LaunchAgent on macOS),
                          then sets bridge.enabled=false in ~/.himmel/config.json.
                          Safe to repeat. Leaves linger, the pairing/.env and
                          bridge state alone (uninstall --purge-state removes
                          state). Prints one JSON line {ok, actions, detail}
  bridge enable [--dry-run]
                          turn the Telegram bridge on without the install wizard:
                          sets bridge.enabled in ~/.himmel/config.json (written
                          only when it is not already true) and installs
                          persistence (a systemd user unit + linger on Linux, a
                          LaunchAgent on macOS). Prints one JSON line
                          {ok, actions, detail}; exit 0 when ok
  deps status             read-only version/presence check of the declared
                          toolchain (scripts/install/deps.json)
  deps ensure             install MISSING declared toolchain deps via their
                          per-OS recipe
  deps upgrade            bump present declared toolchain deps toward latest;
                          qmd's model pull (~2.1 GB) is gated behind a prompt
                          or --with-models
  report [--items <id,..>] [--deep] --json
                          read-only config feed (himmel-config-feed/1): every
                          item, doctor check, cadence, plugin, lane, initiative
                          worker, bypass flag and secret as one row grammar, for
                          the config UI. --items re-probes only those row ids.
                          Secrets show presence, never values. --deep adds the
                          wiring layers: pre-commit ids, Claude hooks, git
                          hooks and CI workflows (fires reads unverified).
  ui [--port N]           config UI on 127.0.0.1 (needs bun): serves the
                          report feed as one page and prints a URL carrying a
                          per-launch token. By default the page CAN WRITE your
                          config (login, setup, review gate, report settings,
                          VM and roadmap writes); --read-only refuses every
                          non-GET request with 403 and shows a read-only banner.
                          The OPERATOR runs this from a
                          terminal; agents must not (refused under a Claude
                          session env unless --allow-agent-session), except a
                          plain --read-only start (no --port, --agui or
                          --service): it serves this checkout on a free port.
                          Runs in the foreground,
                          Ctrl-C or 30 min idle exits. Prints ONE URL: Status,
                          or Configure while no project is set up yet.
                          --agui alone prints the fleet page of every live
                          session.
                          --agui [<session-id>|latest] prints the AG-UI run page
                          URL for that session instead (latest: the newest
                          ~/.claude/projects transcript); with no id, the fleet
                          page itself
                          --look <view> --to <file.png> takes a picture of one
                          view of the always-on page; <view> is what stands after
                          #/ in its address, such as 'status?view=workflow'. It
                          uses a sign-in that may only look and ends with the
                          picture. Agents may run it. Off until the operator sets
                          features.ui_look to on
                          --service install|uninstall|status|url runs it as an
                          always-on systemd user unit (himmel-ui.service) on a fixed
                          port with a stable token; url prints the bookmarkable URL
  gaps                    read-only report: what does THIS setup not get from
                          the reference machine? Diffs the saved install
                          profile against a reference profile (default
                          docs/setup/profiles/operator.install-profile.json)
                          and prints four groups — answered off/none (your
                          own choice, not a gap), not recorded (predates this
                          question, not a choice), reference-only (no wizard
                          question can produce it yet, ticketed), and present
                          but unverified (recorded, but gaps is a static diff
                          not a live probe — run 'himmelctl status' to
                          confirm). A REPORT, not a gate: exits 0 whenever the
                          report was produced, even when gaps exist.

options:
  --from-profile <path>  install: run non-interactively from a saved profile cache;
                          gaps: read the profile from here instead of the cache
  --ask-all              install: on a new computer, ask every question; without
                          it only the real choices are asked and the rest is
                          left at its default and listed at the end
  --default-scope <s>    install question default: project|user (answer remains confirmable)
  --scope <s>            install: non-interactive install (no wizard) from the shipped
                          docs/setup/profiles/adopter-<s>.install-profile.json
                          (project|user); combined with --from-profile, overrides that
                          profile's own scope instead. The lane flags below may be
                          added to --scope (not to --from-profile)
  --contribute           install: layer the contributor-dev setup.sh
                          primitive on top of the install (pre-commit gates,
                          .himmel-dev marker, doc-guard wiring, Jira CLI
                          builds, shell-test toolchain probes). Never a question —
                          set only via this flag. Requires a himmel checkout.
  --lanes <csv>          install: v1 accepts only 'none'
                          here — Claude tiers are the only implementation lanes;
                          codex is CR-only and reachable ONLY via
                          --with-codex or the interactive prompt,
                          never this flag (one door, not two). 'none' skips the
                          lanes question and selects nothing.
  --with-search          install: also set up local search (qmd); downloads about 3 GB
                          and keeps a small server running
  --without-search       install: take an earlier choice of local search back
  --with-codex           install: additionally select the codex lane (opt-in)
                          Selecting a lane records the choice, probes it, and on an
                          applied install persists a resolver allowlist.
                          Selected lanes still have to pass their real probes; the
                          allowlist only suppresses non-selected optional lanes.
                          It does NOT install a lane CLI or force a lane present.
  --dry-run, -n          print the derived plan/actions without executing
                          (uninstall: runs the executor in dry-run, touching nothing)
  --purge-state          uninstall: ALSO remove operator state (telegram pairing,
                          bridge state); without it only himmel's code is removed
  --items <a,b>          status/ensure: scope the run to these item ids (comma list)
  --json                 status/deps status/gaps: emit stable machine-readable JSON instead of text
  --profile <p>          ensure: reconcile the target to this profile first (core|luna|all)
  --preset <name>        gaps: compare against docs/setup/profiles/<name>.install-profile.json
                          instead of the default 'operator' reference (same
                          name-safety rules as a saved profile name)
  --yes                  ensure/deps ensure/deps upgrade: skip the confirmation
  --prune                ensure: opt-in to the DISABLE phase (converge-only by
                          default; disabling enabled-but-no-longer-desired items
                          is a separate, higher-risk consent)
  --no-network           ensure: run ONLY items whose manifest entry declares a
                          no-network path (local file wiring); refuse, with a
                          reason, every item that could fetch, build, install
                          or reindex. Not valid with --prune
  --write-tracked        ensure: allow writing a settings file that git tracks
                          (without it ensure refuses, naming the items and the
                          file, so a repo's committed settings are never
                          changed unasked)
  --with-models          deps upgrade: pull qmd's embedding/rerank models
                          (~2.1 GB) non-interactively, without the prompt
  -h, --help             show this help`;

const ALLOWED_OPTIONS = {
  install: ['fromProfile', 'defaultScope', 'scope', 'contribute', 'dryRun', 'lanes', 'withCodex', 'withSearch', 'withoutSearch', 'askAll'],
  uninstall: ['dryRun', 'yes', 'purgeState', 'scope'],
  update: ['dryRun', 'verbose', 'noColor', 'noSudo'],
  status: ['items', 'json'],
  report: ['items', 'json', 'deep'],
  ui: ['port', 'allowAgentSession', 'readOnly', 'agui', 'service', 'look', 'to', 'dryRun'],
  projects: ['json', 'guard'],
  ensure: ['items', 'profile', 'yes', 'dryRun', 'prune', 'noNetwork', 'writeTracked'],
  scope: ['yes', 'dryRun'],
  bridge: ['dryRun'],
  gaps: ['fromProfile', 'preset', 'json'],
  vault: ['json', 'withSearch', 'dryRun'],
};
const DEPS_VERB_ALLOWED_OPTIONS = {
  status: ['json'],
  ensure: ['dryRun', 'yes'],
  upgrade: ['dryRun', 'yes', 'withModels'],
};
const OPTION_FLAGS = {
  fromProfile: '--from-profile', defaultScope: '--default-scope', scope: '--scope', contribute: '--contribute', dryRun: '--dry-run',
  items: '--items', json: '--json', profile: '--profile', yes: '--yes', askAll: '--ask-all',
  withModels: '--with-models',
  lanes: '--lanes', withCodex: '--with-codex', withSearch: '--with-search', withoutSearch: '--without-search',
  prune: '--prune',
  noNetwork: '--no-network',
  deep: '--deep',
  guard: '--guard',
  writeTracked: '--write-tracked',
  preset: '--preset',
  purgeState: '--purge-state',
  port: '--port',
  allowAgentSession: '--allow-agent-session',
  readOnly: '--read-only',
  agui: '--agui',
  service: '--service',
  look: '--look',
  to: '--to',
  verbose: '--verbose',
  noColor: '--no-color',
  noSudo: '--no-sudo',
};
const RETIRED_ITEM_IDS = ['hermes-checkout', 'hermes-lanes'];

const OPTION_DEFAULTS = {
  fromProfile: null, defaultScope: null, scope: null, contribute: false, dryRun: false, items: null, json: false, profile: null, yes: false,
  withModels: false, withSearch: false, withoutSearch: false,
  lanes: null, withCodex: false,
  prune: false,
  writeTracked: false,
  preset: null,
  purgeState: false,
  port: null,
  allowAgentSession: false,
  readOnly: false,
  agui: null,
  service: null,
  look: null,
  to: null,
  project: null,
  verbose: false,
  noColor: false,
  noSudo: false,
  noNetwork: false,
  deep: false,
  guard: false,
};
const AGUI_RUN_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

const VAULT_SWITCHES = { '--team': 'team', '--pull': 'pull', '--no-sessions': 'noSessions', '--weekly-check': 'weeklyCheck', '--bare': 'bare' };
const VAULT_VALUES = { '--name': 'a folder name', '--read': 'a folder inside the vault', '--also': 'the name of a project in the vault' };

function takeProjectsWord(args, a) {
  if (args.projectsVerb === null && a === 'remove') args.projectsVerb = a;
  else if (args.projectsVerb === 'remove' && args.projectsPath === null && !a.startsWith('-')) args.projectsPath = a;
  else return false;
  return true;
}

function takeVaultWord(args, a) {
  if (VAULT_SWITCHES[a]) args[VAULT_SWITCHES[a]] = true;
  else if (a.startsWith('-')) return false;
  else if (args.vaultVerb === null) args.vaultVerb = a;
  else if (['connect', 'list'].includes(args.vaultVerb) && args.vaultPath === null) args.vaultPath = a;
  else return false;
  return true;
}

function takeVaultValue(args, flag, value) {
  if (value === undefined || value.startsWith('-')) {
    console.error(`himmelctl: ${flag} requires ${VAULT_VALUES[flag]}`);
    process.exit(2);
  }
  if (flag === '--name') args.name = value;
  else args[flag.slice(2)].push(value);
}

function parseArgs(argv) {
  const args = {
    subcommand: null,
    fromProfile: null,
    defaultScope: null,
    scope: null,
    contribute: false,
    dryRun: false,
    items: null,
    json: false,
    profile: null,
    yes: false,
    scopeVerb: null,
    projectsVerb: null,
    guard: false,
    projectsPath: null,
    vaultVerb: null,
    vaultPath: null,
    name: null,
    trustVerb: null,
    bridgeVerb: null,
    targetScope: null,
    depsVerb: null,
    afkVerb: null,
    afkId: null,
    withModels: false,
    withSearch: false,
    read: [],
    team: false,
    pull: false,
    noSessions: false,
    weeklyCheck: false,
    bare: false,
    also: [],
    withoutSearch: false,
    lanes: null,
    withCodex: false,
    prune: false,
    noNetwork: false,
    deep: false,
    writeTracked: false,
    preset: null,
    purgeState: false,
    port: null,
    allowAgentSession: false,
    readOnly: false,
    agui: null,
    service: null,
    look: null,
    to: null,
    project: null,
    verbose: false,
    noColor: false,
    noSudo: false,
  };
  const setSubcommand = (name) => {
    if (args.subcommand !== null) {
      console.error(`himmelctl: multiple subcommands given ('${args.subcommand}' and '${name}')`);
      console.error("Run 'himmelctl --help' for usage.");
      process.exitCode = 2;
      return false;
    }
    args.subcommand = name;
    return true;
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    switch (a) {
      case 'install':
        if (!setSubcommand('install')) return args;
        break;
      case 'uninstall':
        if (!setSubcommand('uninstall')) return args;
        break;
      case 'update':
        if (!setSubcommand('update')) return args;
        break;
      case 'status':
        if (args.subcommand === 'scope') {
          if (args.scopeVerb !== null) {
            console.error(`himmelctl: scope takes exactly one verb (set|get|status) — saw '${args.scopeVerb}' and 'status'`);
            console.error("Run 'himmelctl --help' for usage.");
            process.exitCode = 2;
            return args;
          }
          args.scopeVerb = 'status';
          break;
        }
        if (args.subcommand === 'trust') {
          if (args.trustVerb !== null) {
            console.error(`himmelctl: trust takes exactly one verb (on|off|status) — saw '${args.trustVerb}' and 'status'`);
            console.error("Run 'himmelctl --help' for usage.");
            process.exitCode = 2;
            return args;
          }
          args.trustVerb = 'status';
          break;
        }
        if (!setSubcommand('status')) return args;
        break;
      case 'ensure':
      case 'gaps':
      case 'report':
      case 'ui':
      case 'projects':
      case 'vault':
        if (!setSubcommand(a)) return args;
        break;
      case '--port': {
        const raw = argv[++i];
        if (raw === undefined || !/^\d+$/.test(raw) || Number(raw) > 65535) {
          console.error('himmelctl: --port requires a port number 0-65535');
          process.exitCode = 2;
          return args;
        }
        args.port = Number(raw);
        break;
      }
      case '--service': {
        const v = argv[++i];
        if (!['install', 'uninstall', 'status', 'url'].includes(v)) {
          console.error('himmelctl: --service requires install, uninstall, status or url');
          process.exitCode = 2;
          return args;
        }
        args.service = v;
        break;
      }
      case '--look':
      case '--to': {
        const v = argv[++i];
        if (!v || v.startsWith('-')) {
          console.error(`himmelctl: ${a} requires a value`);
          process.exitCode = 2;
          return args;
        }
        args[a.slice(2)] = v;
        break;
      }
      case '--agui': {
        const next = argv[i + 1];
        args.agui = next !== undefined && (next === 'latest' || AGUI_RUN_ID.test(next)) ? argv[++i] : 'fleet';
        break;
      }
      case 'scope':
        if (!setSubcommand('scope')) return args;
        break;
      case 'trust':
        if (!setSubcommand('trust')) return args;
        break;
      case 'bridge':
        if (!setSubcommand('bridge')) return args;
        break;
      case 'enable':
      case 'disable':
        if (args.subcommand !== 'bridge') {
          console.error(`himmelctl: unknown argument: ${a}`);
          console.error("Run 'himmelctl --help' for usage.");
          process.exitCode = 2;
          return args;
        }
        if (args.bridgeVerb !== null) {
          console.error("himmelctl: bridge takes exactly one verb (enable|disable)");
          console.error("Run 'himmelctl --help' for usage.");
          process.exitCode = 2;
          return args;
        }
        args.bridgeVerb = a;
        break;
      case 'on':
      case 'off':
        if (args.subcommand !== 'trust') {
          console.error(`himmelctl: unknown argument: ${a}`);
          console.error("Run 'himmelctl --help' for usage.");
          process.exitCode = 2;
          return args;
        }
        if (args.trustVerb !== null) {
          console.error(`himmelctl: trust takes exactly one verb (on|off|status) — saw '${args.trustVerb}' and '${a}'`);
          console.error("Run 'himmelctl --help' for usage.");
          process.exitCode = 2;
          return args;
        }
        args.trustVerb = a;
        break;
      case 'set':
      case 'get':
        if (args.subcommand !== 'scope') {
          console.error(`himmelctl: unknown argument: ${a}`);
          console.error("Run 'himmelctl --help' for usage.");
          process.exitCode = 2;
          return args;
        }
        if (args.scopeVerb !== null) {
          console.error(`himmelctl: scope takes exactly one verb (set|get|status) — saw '${args.scopeVerb}' and '${a}'`);
          console.error("Run 'himmelctl --help' for usage.");
          process.exitCode = 2;
          return args;
        }
        args.scopeVerb = a;
        break;
      case 'project':
      case 'user':
        if (args.subcommand !== 'scope' || args.scopeVerb !== 'set') {
          console.error(`himmelctl: '${a}' is only valid as 'himmelctl scope set <project|user>'`);
          console.error("Run 'himmelctl --help' for usage.");
          process.exitCode = 2;
          return args;
        }
        if (args.targetScope !== null) {
          console.error(`himmelctl: scope set takes exactly one target (project|user) — saw '${args.targetScope}' and '${a}'`);
          console.error("Run 'himmelctl --help' for usage.");
          process.exitCode = 2;
          return args;
        }
        args.targetScope = a;
        break;
      case 'approve': {
        if (!setSubcommand('approve')) return args;
        const next = argv[++i];
        args.afkVerb = next === 'status' ? 'status' : 'approve';
        args.afkId = next === 'status' ? argv[++i] : next;
        break;
      }
      case 'deny':
        if (!setSubcommand('deny')) return args;
        args.afkVerb = 'deny';
        args.afkId = argv[++i];
        break;
      case 'deps': {
        if (!setSubcommand('deps')) return args;
        const verb = argv[++i];
        if (verb === undefined || ['status', 'ensure', 'upgrade'].indexOf(verb) === -1) {
          console.error("himmelctl: 'deps' requires a verb: status|ensure|upgrade");
          console.error("Run 'himmelctl --help' for usage.");
          process.exitCode = 2;
          return args;
        }
        args.depsVerb = verb;
        break;
      }
      case '--with-models':
        args.withModels = true;
        break;
      case '--items': {
        const raw = argv[++i];
        if (raw === undefined) {
          console.error('himmelctl: --items requires a comma-separated id list');
          process.exitCode = 2;
          return args;
        }
        args.items = raw.split(',').map((s) => s.trim()).filter(Boolean);
        if (args.items.length === 0) {
          console.error('himmelctl: --items requires at least one non-empty id');
          process.exitCode = 2;
          return args;
        }
        args.items = args.items.filter((id) => RETIRED_ITEM_IDS.indexOf(id) === -1);
        if (args.items.length === 0) args.retiredOnly = true;
        break;
      }
      case '--guard':
        args.guard = true;
        break;
      case '--json':
        args.json = true;
        break;
      case '--deep':
        args.deep = true;
        break;
      case '--allow-agent-session':
        args.allowAgentSession = true;
        break;
      case '--read-only':
        args.readOnly = true;
        break;
      case '--from-profile':
        args.fromProfile = argv[++i];
        if (args.fromProfile === undefined) {
          console.error('himmelctl: --from-profile requires a path argument');
          process.exitCode = 2;
          return args;
        }
        break;
      case '--default-scope':
        args.defaultScope = argv[++i];
        if (['project', 'user'].indexOf(args.defaultScope) === -1) {
          console.error(`himmelctl: --default-scope must be one of project|user (got ${args.defaultScope})`);
          process.exitCode = 2;
          return args;
        }
        break;
      case '--scope':
        args.scope = argv[++i];
        if (['project', 'user'].indexOf(args.scope) === -1) {
          console.error(`himmelctl: --scope must be one of project|user (got ${args.scope})`);
          process.exitCode = 2;
          return args;
        }
        break;
      case '--contribute':
        args.contribute = true;
        break;
      case '--lanes': {
        const v = argv[++i];
        if (v === undefined) {
          console.error(`himmelctl: --lanes requires a value (${adopterProfileLib.SELECTABLE_LANE_IDS.join('|')}, comma-separated, or 'none')`);
          process.exitCode = 2;
          return args;
        }
        const parsed = adopterProfileLib.parseLaneList(v);
        if (!parsed.ok) {
          console.error(`himmelctl: --lanes: ${parsed.error}`);
          process.exitCode = 2;
          return args;
        }
        args.lanes = parsed.lanes;
        break;
      }
      case '--with-search':
        args.withSearch = true;
        break;
      case '--without-search':
        args.withoutSearch = true;
        break;
      case '--with-codex':
        args.withCodex = true;
        break;
      case '--with-hermes':
        break;
      case '--dry-run':
      case '-n':
        args.dryRun = true;
        break;
      case '--purge-state':
        args.purgeState = true;
        break;
      case '-v':
      case '-vv':
      case '-vvv':
      case '--verbose':
        args.verbose = true;
        break;
      case '--no-color':
        args.noColor = true;
        break;
      case '--no-sudo':
        args.noSudo = true;
        break;
      case '--profile':
        args.profile = argv[++i];
        if (args.profile === undefined) {
          console.error('himmelctl: --profile requires a value (core|luna|all)');
          process.exitCode = 2;
          return args;
        }
        if (['core', 'luna', 'all'].indexOf(args.profile) === -1) {
          console.error(`himmelctl: --profile must be one of core|luna|all (got ${args.profile})`);
          process.exitCode = 2;
          return args;
        }
        break;
      case '--ask-all':
        args.askAll = true;
        break;
      case '--yes':
        args.yes = true;
        break;
      case '--prune':
        args.prune = true;
        break;
      case '--no-network':
        args.noNetwork = true;
        break;
      case '--write-tracked':
        args.writeTracked = true;
        break;
      case '--preset':
        args.preset = argv[++i];
        if (args.preset === undefined) {
          console.error('himmelctl: --preset requires a name (resolves to docs/setup/profiles/<name>.install-profile.json)');
          process.exitCode = 2;
          return args;
        }
        break;
      default:
        if ({ projects: takeProjectsWord, vault: takeVaultWord }[args.subcommand]?.(args, a)) break;
        if (args.subcommand === 'vault' && VAULT_VALUES[a]) {
          takeVaultValue(args, a, argv[++i]);
          break;
        }
        console.error(`himmelctl: unknown argument: ${a}`);
        console.error("Run 'himmelctl --help' for usage.");
        process.exitCode = 2;
        return args;
    }
  }
  if (args.subcommand !== null) {
    const isDeps = args.subcommand === 'deps';
    const allowed = isDeps ? (DEPS_VERB_ALLOWED_OPTIONS[args.depsVerb] || []) : (ALLOWED_OPTIONS[args.subcommand] || []);
    const label = isDeps ? `deps ${args.depsVerb}` : args.subcommand;
    for (const key of Object.keys(OPTION_DEFAULTS)) {
      if (allowed.indexOf(key) !== -1) continue;
      if (args[key] !== OPTION_DEFAULTS[key]) {
        console.error(`himmelctl: ${OPTION_FLAGS[key]} is not valid with '${label}'`);
        console.error("Run 'himmelctl --help' for usage.");
        process.exitCode = 2;
        return args;
      }
    }
    if (args.subcommand === 'install' && (args.fromProfile !== null || args.scope !== null)) {
      for (const key of args.fromProfile !== null ? ['lanes', 'withCodex'] : []) {
        if (args[key] !== OPTION_DEFAULTS[key]) {
          console.error(`himmelctl: ${OPTION_FLAGS[key]} cannot be combined with --from-profile`);
          console.error('  (the profile already carries its lane selection — edit the profile, or drop --from-profile)');
          process.exitCode = 2;
          return args;
        }
      }
      if (args.contribute !== OPTION_DEFAULTS.contribute) {
        const combinedWith = args.fromProfile !== null ? '--from-profile' : '--scope';
        console.error(`himmelctl: ${OPTION_FLAGS.contribute} cannot be combined with ${combinedWith}`);
        console.error(`  (the profile already carries its devOverlay answer — edit the profile, or drop ${combinedWith})`);
        process.exitCode = 2;
        return args;
      }
    }
  }
  return args;
}

function himmelRoot() {
  if (himmelRoot.cached === undefined) {
    const real = himmelRealRoot();
    const layout = tarballUpdateLib.versionedLayout(real);
    himmelRoot.cached = layout ? layout.current : real;
  }
  return himmelRoot.cached;
}

function himmelRealRoot() {
  return path.resolve(__dirname, '..', '..');
}

function repoRoot() {
  return process.env.HIMMELCTL_REPO_ROOT || himmelRoot();
}

function hardGateCheck() {
  const missing = HARD_GATE_TOOLS.filter((t) => !which(t));
  if (!which('npm') && !which('bun')) missing.push('npm');
  return missing;
}

function runPreflight(answers) {
  const script = path.join(__dirname, '..', 'preflight-adopter.sh');
  const noVault = Boolean(answers && answers.vault && answers.vault.mode === 'none' && !answers.devOverlay);
  const argv = [script].concat(noVault ? ['--no-vault'] : []);
  const r = spawnSync(resolveBash(), argv, { stdio: 'inherit' });
  return { ran: !r.error, rc: r.status };
}

function printRemediation() {
  const doc = path.join(himmelRoot(), 'docs', 'setup', 'new-machine.md');
  console.error(`  see ${doc} (Required environment)`);
}

function isInteractive(args) {
  if (args.dryRun || args.scope) return false;
  const v = process.env.HIMMELCTL_INTERACTIVE;
  if (v === '1') return true;
  if (v === '0') return false;
  return Boolean(process.stdin.isTTY);
}

function missingWithLine(missing) {
  const darwin = process.platform === 'darwin';
  const names = missing.map((t) => (darwin && t === 'npm' ? 'node' : t)).join(' ');
  let line = `sudo apt-get install -y ${names}`;
  if (darwin) line = `${which('brew') ? '' : 'Homebrew from https://brew.sh, then '}brew install ${names}`;
  else if (!which('apt-get')) line = 'with the package manager of your computer';
  return `${names} (${line})`;
}

const PROFILE_PRESETS = {
  starter: { vaultMode: 'none', handoverMode: 'inline', alwaysOn: 'no', cadenceIds: [], bridge: 'off' },
  luna: { vaultMode: 'default-template', handoverMode: 'inline', alwaysOn: 'no', cadenceIds: ['t3-notes'], bridge: 'off' },
  operator: { vaultMode: 'existing', handoverMode: 'external', alwaysOn: 'yes', cadenceIds: ['pipeline', 'qmd', 't3-notes'], bridge: 'on' },
  custom: { vaultMode: 'none', handoverMode: 'inline', alwaysOn: 'no', cadenceIds: [], bridge: 'off' },
};

const PROFILE_HELP = {
  starter: 'guardrails, git gates and worktrees for this project',
  luna: 'starter + the second-brain surface, nothing else (vault/qmd/cadences/PHI/bridge questions); every profile is asked about secrets',
  operator: 'the maintainer machine as a consumable profile (seeds defaults ONLY; lanes and every has-it-or-not feature are still asked, each lane line saying what it needs, e.g. "codex — requires the codex CLI + its own login; skip if you don\'t have it")',
  custom: 'walk every question from scratch, no seeding',
};

const SCOPE_HELP = {
  project: "this install's config lives inside this repo's own .claude/ — wire it again separately for another project",
  user: "this install's config lives at ~/.claude/ — applies once, to every project you open",
};

const VAULT_HELP = {
  none: 'skip companion vault setup and the Telegram bridge',
  'default-template': 'scaffold a fresh vault from templates/luna-second-brain',
  existing: 'connect the Obsidian vault you already have; himmel adds one folder named Himmel and leaves your notes as they are (a vault made from the himmel template is upgraded in place)',
};

const HANDOVER_REGISTER_HELP = {
  yes: 'registers this repo in ~/.claude/handover/registry.json and seeds the state dir (same flow as /handover register)',
  no: 'leave the registry alone; run /handover-setup later',
};
const HANDOVER_HELP = {
  inline: "no-op — handover state stays in this repo's own handovers/ (adopt.sh/setup.sh default)",
  external: 'persists HANDOVER_DIR to an external state repo you point at next',
};

const ALWAYS_ON_HELP = {
  yes: 'print the unattended-run setup note and doc links (himmelctl runs no OS hardening steps; see docs/setup/new-machine.md#4c-scheduler-backend and docs/handover/afk-mode.md)',
  no: 'skip the unattended-run note and print a one-line pointer instead',
};

const TRACKERS = ['jira', 'github', 'local', 'none'];
const CLIP_PAGES = require('./lib/config-keys.json').sections.find((s) => s.kind === 'clips').pages;
const PAGE_SETTINGS = new Map([...require('./lib/config-keys.json').keys.filter((k) => k.page).map((k) => k.page), ...CLIP_PAGES].map((page) => [page.path, page]));
const TRACKER_OPTIONS = PAGE_SETTINGS.get('commit.tracker').options;
const TRACKER_LABELS = Object.fromEntries(TRACKER_OPTIONS.map((o) => [o.value, o.label]));
const TRACKER_HELP = Object.fromEntries(TRACKER_OPTIONS.map((o) => [o.value, o.help]));

const CONVENTIONAL_TEXT = `  Commits and pull request titles follow Conventional Commits, like "fix: the player no longer falls through the floor":
  the common standard, so the history stays clear and release notes can be made from it.
  Only for pull requests: himmelctl config set commit.conventional pull-requests
  Switch it off: himmelctl config set commit.conventional off`;

const TICKET_REQUIRED_HELP = {
  yes: 'the commit-msg gate refuses a commit that names no ticket',
  no: 'a commit may omit the ticket ID',
};

const NOT_ON_GITHUB = 'GitHub issues need a project whose address is on GitHub; run this in the folder of that project, or choose another ticket system';

function projectMode(verb, env = {}, flags = []) {
  const r = spawnSync(process.execPath, [path.join(__dirname, '..', 'lib', 'project-mode.mjs'), verb, ...flags],
    { cwd: projectTargetDir(), env: { ...process.env, ...env }, encoding: 'utf8' });
  return r.status === 0 ? r.stdout.trim() : '';
}

function commitProjectConf() {
  return projectTargetIsHimmelCheckout() ? null : behaviourConfigLib.layerFile('project');
}

function projectOnGithub() {
  return commitProjectConf() !== null && projectMode('forge', {}, ['--for-guard']) === 'github';
}

function commitRulesPath() {
  return commitProjectConf() || behaviourConfigLib.confPath();
}

const listPrefixEnv = (prefix) => (prefix ? { GIT_CONFIG_COUNT: '1', GIT_CONFIG_KEY_0: 'himmel.trackerPrefix', GIT_CONFIG_VALUE_0: prefix } : {});

function commitRulesEntries(cr) {
  const entries = [['TRACKER', cr.tracker]];
  const inherited = (key) => commitProjectConf() !== null && readConfigVar(key).value !== '';
  if (cr.tracker !== 'none') {
    entries.push(['TICKET_ID_REQUIRED', cr.ticketIdRequired ? '1' : '0']);
    const pattern = cr.ticketIdPattern
      || (inherited('TICKET_ID_PATTERN') ? projectMode('pattern', { TRACKER: cr.tracker, TICKET_ID_PATTERN: '', ...listPrefixEnv(newListPrefix(cr)) }) : '');
    if (pattern) entries.push(['TICKET_ID_PATTERN', pattern]);
  } else if (inherited('TICKET_ID_REQUIRED')) entries.push(['TICKET_ID_REQUIRED', '0']);
  return entries;
}

function commitRulesPatternCompiles(p) {
  const r = spawnSync('grep', ['-Eq', '-e', p], { stdio: 'ignore', timeout: 10000 });
  return !r.error && (r.status === 0 || r.status === 1);
}

function commitRulesPatternOk(p) {
  return typeof p === 'string' && p.trim() !== '' && !/[\r\n\0]/.test(p) && commitRulesPatternCompiles(p);
}

function newListPrefix(cr) {
  const project = commitProjectConf();
  if (!project || cr.tracker !== 'local') return '';
  const set = spawnSync('git', ['config', '--get', 'himmel.trackerPrefix'], { cwd: projectTargetDir(), encoding: 'utf8' });
  if (set.status === 0) return '';
  const listed = spawnSync(resolveBash(), [path.join(__dirname, '..', 'ticket.sh'), 'list'], { cwd: projectTargetDir(), env: { ...process.env, TRACKER: 'local' }, encoding: 'utf8' });
  if (listed.status === 0 && listed.stdout.trim() !== '') return '';
  return path.basename(path.dirname(path.dirname(project))).toUpperCase().replace(/[^A-Z0-9]/g, '').replace(/^[0-9]+/, '').slice(0, 8);
}

function previewCommitRules(answers) {
  if (!answers.commitRules) return;
  const kv = commitRulesEntries(answers.commitRules).map(([k, v]) => `${k}=${v}`).join(', ');
  console.log(`himmelctl: would write ${kv} to ${commitRulesPath()}`);
  const prefix = newListPrefix(answers.commitRules);
  if (prefix) console.log(`himmelctl: would name the tickets ${prefix}-1, ${prefix}-2 and so on`);
}

function applyCommitRulesStep(answers) {
  if (!answers.commitRules) return { rc: 0 };
  const gate = commitProjectConf() ? require('./lib/operator-gate.js').check() : { ok: true };
  if (!gate.ok) {
    console.error(`himmelctl: the ticket system and the commit rules of a project are operator-only, so they were not written: ${gate.reasons.join('; ')}`);
    console.error(`  run it in your own terminal, in the folder of the project: himmelctl config set commit.tracker ${answers.commitRules.tracker}`);
    return { rc: 3 };
  }
  if (answers.commitRules.tracker === 'github' && !projectOnGithub()) {
    console.error(`himmelctl: ${NOT_ON_GITHUB}`);
    return { rc: 1 };
  }
  const file = commitRulesPath();
  const entries = commitRulesEntries(answers.commitRules);
  const prefix = newListPrefix(answers.commitRules);
  if (prefix) {
    const r = spawnSync('git', ['config', 'himmel.trackerPrefix', prefix], { cwd: projectTargetDir(), encoding: 'utf8' });
    if (r.status !== 0) {
      console.error(`himmelctl: could not save the short name of the tickets: ${(r.stderr || '').trim()}`);
      return { rc: 1 };
    }
    console.log(`himmelctl: the tickets are named ${prefix}-1, ${prefix}-2 and so on`);
  }
  try {
    const omitted = ['TRACKER', 'TICKET_ID_REQUIRED', 'TICKET_ID_PATTERN'].filter((k) => !entries.some(([ek]) => ek === k));
    const project = commitProjectConf();
    const byFile = new Map([[file, project ? entries : []]]);
    if (!project) {
      for (const e of entries) {
        const target = behaviourConfigLib.writeTarget(e[0]);
        byFile.set(target, [...(byFile.get(target) || []), e]);
      }
      const local = behaviourConfigLib.confLocalPath();
      if (!byFile.has(local) && fs.existsSync(local)) byFile.set(local, []);
      const env = envFilePath();
      if (omitted.some((k) => behaviourConfigLib.layersSetting(k, env).includes(env))) byFile.set(env, []);
    }
    for (const [target, list] of byFile) behaviourConfigLib.upsertConfEntries(target, list, omitted);
  } catch (e) {
    console.error(`himmelctl: could not write commit rules to ${file}: ${e.message}`);
    return { rc: 1 };
  }
  console.log(`himmelctl: wrote ${entries.map(([k]) => k).join(', ')} to ${file}`);
  return { rc: 0 };
}

async function askTicketPattern(ask) {
  for (;;) {
    const p = await askPath(ask, "? ticket ID pattern (regex; blank = the commit gate's own default)\n> ", '');
    if (p === '' || commitRulesPatternOk(p)) return p;
    console.error("  ! the pattern must be one line and a regex the commit gate (grep -E) accepts; try again, or leave it blank for the default");
  }
}

async function askCommitRules(ask, other = ask) {
  const trackerDefault = (process.env.JIRA_PROJECT_KEY || '').trim() === '' ? 'none' : 'jira';
  const offered = TRACKERS.filter((t) => t !== 'github' || projectOnGithub());
  const tracker = await askNumberedEnum(other, 'Where are the tickets of this project?', offered, trackerDefault, TRACKER_HELP, TRACKER_LABELS);
  const cr = { tracker: tracker };
  const own = projectMode('commit-rule');
  console.log(own ? `  This project has its own commit rule (${own}). Himmel keeps it.` : CONVENTIONAL_TEXT);
  console.log(`  Another ticket system later: himmelctl config set commit.tracker <${TRACKERS.join('|')}>`);
  if (tracker !== 'none') {
    cr.ticketIdRequired = (await askNumberedEnum(other, 'ticket ID required', ['yes', 'no'], 'yes', TICKET_REQUIRED_HELP)) === 'yes';
    const pattern = tracker === 'github' ? '' : await askTicketPattern(other);
    if (pattern) cr.ticketIdPattern = pattern;
  }
  const kv = commitRulesEntries(cr).map(([k, v]) => `${k}=${v}`).join(', ');
  const ans = await askEnum(ask, `? write these commit rules to ${commitRulesPath()} now (${kv}; consented, --dry-run shows it) [yes|no] (default: no)\n> `, ['yes', 'no'], 'no');
  return ans === 'yes' ? cr : undefined;
}

const SECRETS_WALK_HELP = {
  run: 'show each secret status, then keep / set / skip it; a typed value goes to the 0600 store, never the answers file',
  skip: 'skip the walk-through',
};

const BRIDGE_HELP = {
  off: 'no telegram bridge configured',
  on: 'configure telegram voice/text ingestion (optional persistence)',
};

function serialize(answers) {
  return JSON.stringify(answers, null, 2);
}

function buildAnswers(profile, devOverlay, scope, vaultMode, vaultPath, handoverMode, handoverPath, pluginSet, lanes, alwaysOn, luna, secretsWalk, bridge, cadences, vm) {
  return {
    schemaVersion: 2,
    profile: profile,
    devOverlay: Boolean(devOverlay),
    scope: scope,
    vault: { mode: vaultMode, path: vaultPath },
    handover: { mode: handoverMode, path: handoverPath },
    pluginSet: pluginSet,
    lanes: lanes || [],
    lanesMeaningful: lanes !== undefined ? true : undefined,
    alwaysOn: alwaysOn,
    luna: luna,
    secretsWalk: secretsWalk,
    bridge: bridge,
    cadences: cadences,
    vm: vm,
  };
}

function defaultBridgeSectionAnswer() {
  return { enabled: false, installPersistence: false };
}

function shouldPrompt(args) {
  if (args.fromProfile || args.scope) return false;
  const v = process.env.HIMMELCTL_INTERACTIVE;
  if (v === '1') return true;
  if (v === '0') return false;
  return Boolean(process.stdin.isTTY);
}

function makeAsk(rl) {
  const buffered = [];
  let pending = null;
  let closed = false;
  rl.on('line', (line) => {
    if (pending) { const cb = pending; pending = null; cb(line); }
    else buffered.push(line);
  });
  rl.on('close', () => {
    closed = true;
    if (pending) { const cb = pending; pending = null; cb(''); }
  });
  return function ask(q) {
    process.stdout.write(q);
    if (closed) return Promise.resolve('');
    if (buffered.length > 0) {
      const line = buffered.shift();
      if (!process.stdout.isTTY) process.stdout.write('\n');
      return Promise.resolve(line);
    }
    return new Promise((resolve) => {
      pending = (line) => {
        if (!process.stdout.isTTY) process.stdout.write('\n');
        resolve(line);
      };
    });
  };
}

async function askEnum(ask, prompt, opts, defaultVal) {
  for (;;) {
    const ans = await ask(prompt);
    const t = (ans || '').trim();
    if (t === '') return defaultVal;
    if (opts.indexOf(t) !== -1) return t;
  }
}

async function askNumberedEnum(ask, title, opts, defaultVal, helpMap, labels) {
  const menu = opts.map((o, i) => `  ${i + 1}) ${labels ? labels[o] : o}${o === defaultVal ? ' (recommended — press Enter)' : ''}${helpMap && helpMap[o] ? ` — ${helpMap[o]}` : ''}`).join('\n');
  const prompt = `? ${title}${labels ? '' : ` [${opts.join('|')}] (default: ${defaultVal})`}\n${menu}\n> `;
  for (;;) {
    const ans = await ask(prompt);
    const t = (ans || '').trim();
    if (t === '') return defaultVal;
    if (opts.indexOf(t) !== -1) return t;
    const named = labels && opts.find((o) => labels[o].toLowerCase() === t.toLowerCase());
    if (named) return named;
    if (/^[0-9]+$/.test(t)) {
      const idx = Number(t) - 1;
      if (idx >= 0 && idx < opts.length) return opts[idx];
    }
  }
}

const UNREAD_LIST = "Obsidian's list of vaults could not be read, so some may be missing. Name the folder yourself.";

async function askOwnVault(ask) {
  const listed = vaultsLib.knownVaults();
  if (!listed) console.log(UNREAD_LIST);
  const known = (listed || []).map((v) => v.path);
  if (known.length > 0) console.log(`Obsidian knows these vaults:\n${known.map((v) => `  ${v}`).join('\n')}`);
  const first = known[0] || '~/Documents/luna';
  return askPath(ask, `? vault path (default: ${first})\n> `, first);
}

async function askPath(ask, prompt, defaultVal) {
  const ans = await ask(prompt);
  const t = (ans || '').trim();
  return t === '' ? defaultVal : t;
}

function phiVaultPathBadByte(v) {
  if (v.indexOf('\n') !== -1) return { name: 'a line feed (LF)', reason: "would split phi-roots' line-delimited storage into a bogus extra entry" };
  if (v.indexOf('\r') !== -1) return { name: 'a carriage return (CR)', reason: 'corrupts the stored path, and the next phi-roots merge splits it into a bogus extra entry' };
  if (v.indexOf('\0') !== -1) return { name: 'a NUL byte', reason: 'is never valid in a path and truncates it in any consumer that reads through a NUL-terminated API' };
  return null;
}

function isValidPhiVaultPathAnswer(v) {
  return typeof v === 'string' && v.trim() !== '' && phiVaultPathBadByte(v) === null && (v.charAt(0) === '~' || path.isAbsolute(v));
}

async function askLanes(ask, defaultLanes) {
  const ids = adopterProfileLib.ALL_LANE_IDS;
  const opts = ids.join(',');
  const menu = ids.map((id, i) => `  ${i + 1}) ${id}${defaultLanes.indexOf(id) !== -1 ? ' (recommended)' : ''} — ${adopterProfileLib.LANE_HELP[id]}`).join('\n');
  const prompt = `? lanes [${opts}|none] (default: ${defaultLanes.join(',') || 'none'})\n${menu}\n  (Enter accepts the recommended default; comma-separate multiple numbers)\n> `;
  for (const line of adopterProfileLib.laneCrossModelDisclosureLines()) console.log(line);
  for (;;) {
    const ans = await ask(prompt);
    const t = (ans || '').trim();
    if (t === '') return defaultLanes.slice();
    const translated = t === 'none' ? t : t.split(',').map((tok) => {
      const s = tok.trim();
      const n = /^[0-9]+$/.test(s) ? Number(s) : NaN;
      return Number.isInteger(n) && n >= 1 && n <= ids.length ? ids[n - 1] : s;
    }).join(',');
    const parsed = adopterProfileLib.parseLaneList(translated, { allowOptIn: true });
    if (parsed.ok) return parsed.lanes;
    console.error(`  ! ${parsed.error}`);
  }
}

function offeredCadenceRows(vaultMode, registry) {
  return (registry || CADENCE_REGISTRY).filter((r) => {
    if (r.needs_git && !fs.existsSync(path.join(repoRoot(), '.git'))) return false;
    if (r.requires === 'vault') return vaultMode !== 'none';
    if (typeof r.requires === 'string' && r.requires.indexOf('env:') === 0) {
      return readEnvVarFile(r.requires.slice(4)) !== '';
    }
    return true;
  });
}

const vmProofAcked = new Set();

function vmProofRoute(doc, vmAnswer) {
  let cfg = lunaConfigLib.configReadPath();
  let tmp;
  try {
    if (doc && vmAnswer !== undefined) {
      const probe = JSON.parse(JSON.stringify(doc));
      if (applyVmAnswer(probe, vmAnswer)) {
        tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'himmelctl-vm-'));
        cfg = path.join(tmp, 'config.json');
        fs.writeFileSync(cfg, JSON.stringify(probe));
      }
    }
    const r = spawnSync(resolveBash(), [path.join(repoRoot(), 'scripts', 'lib', 'vm-mode.sh'), 'route'],
      { encoding: 'utf8', env: Object.assign({}, process.env, { HIMMEL_VM_MODE_CONFIG: cfg }) });
    return { rc: r.status === 0 || r.status === 1 ? r.status : 2 };
  } catch (_e) {
    return { rc: 2 };
  } finally {
    if (tmp) fs.rmSync(tmp, { recursive: true, force: true });
  }
}

function vmProofNote(row, route) {
  if (route.rc === 0) return '';
  if (route.rc === 1) return `needs VM proof first — vm.mode=none: arm only with an operator ack after a rollback point; disarm: bash ${row.script} disarm`;
  return 'vm.mode config error — fix ~/.himmel/config.json';
}

async function askCadences(ask, vaultMode, defaultIds, vmAnswer, doc, hideIds) {
  const rows = offeredCadenceRows(vaultMode).filter((r) => (hideIds || []).indexOf(r.id) === -1);
  const ids = rows.map((r) => r.id);
  const route = rows.some((r) => r.vm_proof) ? vmProofRoute(doc, vmAnswer) : { rc: 0 };
  const blocked = (id) => rows.some((r) => r.id === id && r.vm_proof) && route.rc !== 0;
  const defaults = (defaultIds || []).filter((id) => ids.indexOf(id) !== -1 && !blocked(id));
  const opts = ids.join(',');
  const menu = rows.map((r, i) => `  ${i + 1}) ${r.id}${defaults.indexOf(r.id) !== -1 ? ' (recommended)' : ''} — ${r.description}${r.vm_proof && route.rc !== 0 ? ` — ${vmProofNote(r, route)}` : ''}`).join('\n');
  const prompt = `? cadences — recurring scheduled jobs to arm now [${opts}|none] (default: ${defaults.join(',') || 'none'})\n${menu}\n  (Enter accepts the recommended defaults; comma-separate multiple numbers)\n> `;
  for (;;) {
    const ans = await ask(prompt);
    const t = (ans || '').trim();
    let selected;
    if (t === '') {
      selected = defaults.slice();
    } else if (t === 'none') {
      selected = [];
    } else {
      const bad = [];
      selected = [];
      for (const tok of t.split(',').map((s) => s.trim()).filter((s) => s !== '')) {
        const n = /^[0-9]+$/.test(tok) ? Number(tok) : NaN;
        const id = Number.isInteger(n) && n >= 1 && n <= ids.length ? ids[n - 1] : tok;
        if (ids.indexOf(id) === -1) { bad.push(tok); continue; }
        if (selected.indexOf(id) === -1) selected.push(id);
      }
      if (bad.length > 0) {
        console.error(`  ! unknown cadence(s): ${bad.join(', ')} — choose from ${opts}, or 'none'`);
        continue;
      }
    }
    if (route.rc === 2 && selected.some(blocked)) {
      console.error(`  ! ${selected.filter(blocked).join(', ')}: vm.mode config error — fix ~/.himmel/config.json, then re-run (it cannot be armed until the vm.mode config resolves)`);
      continue;
    }
    const cadences = {};
    for (const id of ids) cadences[id] = selected.indexOf(id) !== -1 ? 'armed' : 'off';
    for (const id of selected) if (blocked(id)) vmProofAcked.add(id);
    return cadences;
  }
}

const VM_HELP = {
  local: 'the local test VM (ssh localhost:2222) — the default',
  remote: 'a VM you reach over ssh (asks for user@host, port, identity)',
  none: 'no VM available — VM-proof steps need an operator ack + rollback point',
};

async function askVm(ask, existing) {
  const cur = existing || { mode: 'local' };
  const mode = await askNumberedEnum(ask, 'vm.mode — where VM-proof steps run', ['local', 'remote', 'none'], cur.mode || 'local', VM_HELP);
  if (mode !== 'remote') return { mode: mode };
  const prev = cur.mode === 'remote' && cur.remote ? cur.remote : {};
  const askField = async (field, prompt, dflt) => {
    for (;;) {
      const v = await askPath(ask, prompt, dflt);
      const errs = lunaConfigLib.validateVm({ mode: 'remote', remote: { ssh: 'x', [field]: v } }).filter((e) => e.startsWith(`vm.remote.${field}`));
      if (errs.length === 0) return v;
      console.error(`  ! ${errs[0]}`);
    }
  };
  const ssh = (await askField('ssh', `? vm.remote.ssh (user@host)${prev.ssh ? ` (default: ${prev.ssh})` : ''}\n> `, prev.ssh || '')).trim();
  const port = Number(await askField('port', `? vm.remote.port (default: ${prev.port || 22})\n> `, String(prev.port || 22)));
  const identity = await askField('identity', `? vm.remote.identity (default: ${prev.identity || '~/.ssh/id_ed25519'})\n> `, prev.identity || '~/.ssh/id_ed25519');
  return { mode: 'remote', remote: { ssh: ssh, port: port, identity: identity } };
}

async function askPhiVault(ask) {
  const phiVaultAns = await askEnum(ask, "? do you keep a personal/medical vault this machine's agents must never send to cloud backends? [yes|no] (default: no)\n> ", ['yes', 'no'], 'no');
  let phiVaultPath;
  let createSalusMarker;
  if (phiVaultAns === 'yes') {
    let p;
    for (;;) {
      p = await askPath(ask, '? personal/medical vault path\n> ', '');
      if (p.trim() === '' || isValidPhiVaultPathAnswer(p)) break;
      const badByte = phiVaultPathBadByte(p);
      if (badByte) {
        console.error(`  ! that path contains ${badByte.name}, which ${badByte.reason} — remove it and try again, or leave it blank to skip`);
      } else {
        console.error(`  ! '${p}' is not absolute (or '~'-prefixed) — a relative path can never match the PHI guards' absolute-path comparison; try again, or leave it blank to skip`);
      }
    }
    if (p.trim() !== '') {
      phiVaultPath = p;
      const salusAns = await askEnum(ask, `? create the .salus marker at ${p} now (marks this vault PHI to every local guard that checks it; consented, --dry-run shows it) [yes|no] (default: no)\n> `, ['yes', 'no'], 'no');
      createSalusMarker = salusAns === 'yes';
    }
  }
  return { phiVaultPath, createSalusMarker };
}

function existingUserScope() {
  const r = spawnSync(resolveBash(), [path.join(__dirname, '..', 'lib', 'user-scope-install.sh')], { stdio: 'ignore' });
  return r.status !== 1;
}

const USER_SCOPE_REFUSAL = 'himmelctl: user scope is only for a computer that already has himmel installed for every project. A new install is per project: run `install --scope project` from your project.';

function questionLabel(q) {
  return q.replace(/^\? /, '').split(/\n| \[| \(|: | \u2014 /)[0].trim();
}

async function askQuestions(defaultScope, laneOpts, devOverlay, dryRun, short) {
  const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: false });
  const ask = makeAsk(rl);
  const defaulted = [];
  const other = short ? async (q) => { defaulted.push(questionLabel(q)); return ''; } : ask;

  const profileOpts = devOverlay ? ['starter', 'luna', 'operator', 'custom'] : ['starter', 'luna', 'custom'];
  const profile = await askNumberedEnum(ask, 'profile', profileOpts, 'starter', PROFILE_HELP);
  const preset = PROFILE_PRESETS[profile];

  const scopeDefault = defaultScope || 'project';
  const scope = existingUserScope()
    ? await askNumberedEnum(ask, 'scope', ['project', 'user'], scopeDefault, SCOPE_HELP)
    : 'project';

  const vaultMode = await askNumberedEnum(ask, 'vault', ['none', 'default-template', 'existing'], preset.vaultMode, VAULT_HELP);
  const hasVault = vaultMode !== 'none';
  let vaultPath = '';
  if (hasVault) {
    vaultPath = vaultMode === 'existing' ? await askOwnVault(ask) : await askPath(other, '? vault path (default: ~/Documents/luna)\n> ', '~/Documents/luna');
  }

  const handoverMode = await askNumberedEnum(other, 'handover', ['inline', 'external'], preset.handoverMode, HANDOVER_HELP);
  let handoverPath = '';
  let handoverRegister = '';
  if (handoverMode === 'external') {
    const hd = process.env.HANDOVER_DIR || readConfigVar('HANDOVER_DIR').value || '~/.claude/handover-state';
    handoverPath = await askPath(other, `? handover path (default: ${hd})\n> `, hd);
    if (!handoverRegistered()) {
      handoverRegister = await askNumberedEnum(other, 'handover register', ['yes', 'no'], 'yes', HANDOVER_REGISTER_HELP);
    }
  }

  const pluginSet = 'lean';

  const opts = laneOpts || {};
  const base = opts.lanes !== null && opts.lanes !== undefined
    ? opts.lanes
    : await askLanes(other, adopterProfileLib.DEFAULT_LANE_IDS);
  const lanes = adopterProfileLib.applyOptIns(base, opts);
  const ao = await askNumberedEnum(other, 'always-on machine (unattended/scheduled runs)', ['yes', 'no'], preset.alwaysOn, ALWAYS_ON_HELP);
  const alwaysOn = ao === 'yes';

  let cadences;
  let disarmCadence = false;
  let vm;
  let existingDoc;
  const hideCadenceIds = profile === 'starter'
    ? CADENCE_REGISTRY.filter((r) => r.requires === 'none' && r.id !== 'doctor').map((r) => r.id)
    : [];
  const offeredRows = offeredCadenceRows(vaultMode).filter((r) => hideCadenceIds.indexOf(r.id) === -1);
  if (offeredRows.length > 0) {
    if (offeredRows.some((r) => r.vm_proof)) {
      try { existingDoc = lunaConfigLib.inspect().doc; } catch (_e) { existingDoc = undefined; }
      vm = await askVm(other, existingDoc && existingDoc.vm);
    }
    cadences = await askCadences(other, vaultMode, preset.cadenceIds.filter((id) => id !== 't3-notes' || which('crontab')), vm, existingDoc, hideCadenceIds);
    const declinedIds = Object.keys(cadences).filter((id) => cadences[id] === 'off');
    if (declinedIds.length > 0) {
      const disarmAns = await askEnum(other, `? disarm any existing cadence jobs now for: ${declinedIds.join(', ')} (each unit's own disarm subcommand; consented, --dry-run shows it) [yes|no] (default: no)\n> `, ['yes', 'no'], 'no');
      disarmCadence = disarmAns === 'yes';
    }
  }

  let luna;
  let secretsWalk;
  let bridge;
  let phiDeclared;
  if (hasVault) {
    for (const line of adopterProfileLib.phiChecklistLines()) console.log(line);
    const phiAns = await askEnum(ask, '? does this vault handle Protected Health Information (PHI)? [yes|no] (default: no)\n> ', ['yes', 'no'], 'no');
    phiDeclared = phiAns === 'yes';
  }

  const phi = await askPhiVault(ask);
  if (hasVault) {
    luna = { cadenceEnabled: cadences.pipeline === 'armed', phiDeclared, disarmCadence, ...phi };

    const bridgeAns = await askNumberedEnum(other, 'configure the telegram bridge (voice/text ingestion)?', ['off', 'on'], preset.bridge, BRIDGE_HELP);
    if (bridgeAns === 'on') {
      const persistArtifact = adopterProfileLib.bridgePersistenceArtifact();
      let installPersistence = false;
      if (persistArtifact) {
        const persistAns = await askEnum(other, `? install bridge persistence now (${persistArtifact}; consented, --dry-run shows it) [yes|no] (default: no)\n> `, ['yes', 'no'], 'no');
        installPersistence = persistAns === 'yes';
      } else {
        console.log(`himmelctl: bridge persistence has no installer for platform '${process.platform}' — skipping the consent prompt; install/enable it manually (see docs/setup)`);
      }
      bridge = { enabled: true, installPersistence: installPersistence };
    } else {
      bridge = defaultBridgeSectionAnswer();
    }
  } else {
    if (disarmCadence || phi.phiVaultPath) luna = Object.assign({ disarmCadence: disarmCadence }, phi);
  }

  secretsWalk = await askNumberedEnum(ask, 'walk through secrets now (status, then keep/set/skip per secret with a masked prompt; the answers file records status only)', ['run', 'skip'], 'skip', SECRETS_WALK_HELP);

  const commitRules = await askCommitRules(ask, other);
  const behaviourConfig = await adopterProfileLib.askBehaviourConfig(other, {
    log: short ? () => {} : undefined,
    handledKeys: ['TRACKER', 'TICKET_ID_REQUIRED', 'TICKET_ID_PATTERN', 'CONVENTIONAL_COMMITS', ...(handoverMode === 'external' ? ['HANDOVER_DIR'] : [])],
  });

  const answers = buildAnswers(profile, devOverlay, scope, vaultMode, vaultPath, handoverMode, handoverPath, pluginSet, lanes, alwaysOn, luna, secretsWalk, bridge, cadences, vm);
  if (secretsWalk === 'run' && !dryRun) {
    const statuses = await collectSecrets(ask, answers);
    if (statuses) answers.secrets = statuses; else answers.secretsWalk = 'skip';
  }
  const guardPlugin = scope === 'project'
    && await askEnum(ask, '? enable himmel-guard (recommended): the standalone safety-guard plugin, in this project\'s .claude/settings.local.json only [yes|no] (default: no)\n> ', ['yes', 'no'], 'no') === 'yes';
  if (profile === 'starter') {
    answers.qmd = false;
  }
  rl.close();
  if (handoverRegister) answers.handover.register = handoverRegister;
  if (commitRules) answers.commitRules = commitRules;
  if (guardPlugin) answers.guardPlugin = true;
  answers.behaviourConfig = behaviourConfig;
  return { answers: answers, defaulted: defaulted };
}

function defaultAnswers(defaultScope, laneOpts, devOverlay) {
  const opts = laneOpts || {};
  const lanes = adopterProfileLib.applyOptIns(
    (opts.lanes !== null && opts.lanes !== undefined) ? opts.lanes : adopterProfileLib.DEFAULT_LANE_IDS,
    opts,
  );
  const answers = buildAnswers('starter', devOverlay, defaultScope || 'project', 'none', '', 'inline', '', 'lean', lanes, false);
  answers.qmd = false;
  return answers;
}

function cachePath() {
  return path.join(cacheDir(), 'install-profile.json');
}

function writeCache(answers) {
  fs.mkdirSync(cacheDir(), { recursive: true });
  withProfileLock(cachePath(), () => {
    const recorded = provBefore(cachePath(), { scope: 'user', cls: 'code', row: 'himmelctl-cache' });
    fs.writeFileSync(cachePath(), serialize(answers) + '\n');
    recorded();
  });
}

function profileError(p, msg) {
  console.error(`himmelctl: invalid profile ${p}: ${msg}`);
  process.exit(2);
}

function requiresSearch(profile) {
  return profile === 'operator' || profile === 'luna';
}

function checkVaultPlace(p, vault) {
  if (vault.mode !== 'none' && (typeof vault.path !== 'string' || vault.path === '')) {
    profileError(p, `field 'vault.path' is required when vault.mode=${vault.mode}`);
  }
  if (vault.folder !== undefined && typeof vault.folder !== 'string') {
    profileError(p, "field 'vault.folder' must be a string when present");
  }
}

function loadProfile(p, persist = false) {
  const raw = fs.readFileSync(p, 'utf8');
  let obj;
  try {
    obj = JSON.parse(raw);
  } catch (_e) {
    throw new Error(`profile is not valid JSON: ${p}`);
  }
  if (!obj || typeof obj !== 'object' || Array.isArray(obj)) {
    throw new Error(`profile is not a JSON object: ${p}`);
  }
  const checkEnum = (field, value, allowed) => {
    if (allowed.indexOf(value) === -1) {
      profileError(p, `field '${field}' must be one of ${allowed.join('|')} (got ${JSON.stringify(value)})`);
    }
  };
  const isV2 = obj.schemaVersion === 2;
  if (obj.schemaVersion !== undefined && !isV2) {
    profileError(p, `field 'schemaVersion' must be 2 (or absent for a legacy v1 profile) (got ${JSON.stringify(obj.schemaVersion)})`);
  }
  if (isV2) {
    checkEnum('profile', obj.profile, ['starter', 'luna', 'operator', 'custom']);
    if (typeof obj.devOverlay !== 'boolean') {
      profileError(p, `field 'devOverlay' must be a boolean (got ${JSON.stringify(obj.devOverlay)})`);
    }
  } else {
    checkEnum('role', obj.role, ['adopter', 'contributor']);
  }
  checkEnum('scope', obj.scope, ['project', 'user']);
  checkEnum('pluginSet', obj.pluginSet, isV2 ? ['lean'] : ['lean', 'full']);
  if (!obj.vault || typeof obj.vault !== 'object' || Array.isArray(obj.vault)) {
    profileError(p, "field 'vault' must be an object");
  }
  checkEnum('vault.mode', obj.vault.mode, ['none', 'default-template', 'existing']);
  checkVaultPlace(p, obj.vault);
  if (!obj.handover || typeof obj.handover !== 'object' || Array.isArray(obj.handover)) {
    profileError(p, "field 'handover' must be an object");
  }
  checkEnum('handover.mode', obj.handover.mode, ['inline', 'external']);
  if (obj.handover.mode === 'external' && (typeof obj.handover.path !== 'string' || obj.handover.path === '')) {
    profileError(p, "field 'handover.path' is required when handover.mode=external");
  }
  if (obj.handover.register !== undefined) checkEnum('handover.register', obj.handover.register, ['yes', 'no']);
  if (obj.guardPlugin !== undefined && typeof obj.guardPlugin !== 'boolean') {
    profileError(p, `field 'guardPlugin' must be a boolean (got ${JSON.stringify(obj.guardPlugin)})`);
  }
  if (obj.qmd !== undefined && typeof obj.qmd !== 'boolean') {
    profileError(p, `field 'qmd' must be a boolean (got ${JSON.stringify(obj.qmd)})`);
  }
  if (isV2 && obj.qmd === false && requiresSearch(obj.profile)) {
    profileError(p, `field 'qmd' cannot be false for the ${obj.profile} profile`);
  }
  if (obj.commitRules !== undefined) {
    const cr = obj.commitRules;
    if (!cr || typeof cr !== 'object' || Array.isArray(cr)) profileError(p, "field 'commitRules' must be an object");
    checkEnum('commitRules.tracker', cr.tracker, TRACKERS);
    if (cr.tracker !== 'none' && typeof cr.ticketIdRequired !== 'boolean') {
      profileError(p, `field 'commitRules.ticketIdRequired' must be a boolean (got ${JSON.stringify(cr.ticketIdRequired)})`);
    }
    if (cr.ticketIdPattern !== undefined && !commitRulesPatternOk(cr.ticketIdPattern)) {
      profileError(p, "field 'commitRules.ticketIdPattern' must be a non-blank single line that the commit gate (grep -E) accepts");
    }
  }
  if (!Array.isArray(obj.lanes)) {
    profileError(p, `field 'lanes' must be an array (got ${JSON.stringify(obj.lanes)})`);
  }
  if (obj.behaviourConfig !== undefined) {
    try { adopterProfileLib.validateBehaviourConfig(obj.behaviourConfig); } catch (e) { profileError(p, e.message); }
  }
  const retired = obj.lanes.filter((l) => adopterProfileLib.RETIRED_LANE_IDS.indexOf(l) !== -1);
  if (retired.length > 0) {
    obj.lanes = obj.lanes.filter((l) => retired.indexOf(l) === -1);
    if (obj.lanes.every((l) => adopterProfileLib.DORMANT_LANE_HINTS[l])) obj.lanesMeaningful = true;
  }
  const droppedDormantLanes = [];
  for (const l of obj.lanes) {
    if (adopterProfileLib.ALL_LANE_IDS.indexOf(l) !== -1) continue;
    if (adopterProfileLib.DORMANT_LANE_HINTS[l]) {
      droppedDormantLanes.push(l);
      continue;
    }
    profileError(p, `field 'lanes' contains unknown lane ${JSON.stringify(l)} (known: ${adopterProfileLib.ALL_LANE_IDS.join(', ')})`);
  }
  if (droppedDormantLanes.length > 0) {
    obj.lanes = obj.lanes.filter((l) => adopterProfileLib.ALL_LANE_IDS.indexOf(l) !== -1);
    for (const l of droppedDormantLanes) {
      const env = adopterProfileLib.DORMANT_LANE_HINTS[l].optInEnv;
      console.log(`himmelctl: profile names lane '${l}', which is dormant in v1 — dropped from this run. It is not installed or probed; opt in directly with ${env}=1 (scripts/lanes/lanes.json) if you still want it.`);
    }
  }
  if (obj.lanesMeaningful !== undefined && obj.lanesMeaningful !== true) {
    profileError(p, `field 'lanesMeaningful' must be true when present (got ${JSON.stringify(obj.lanesMeaningful)}) — the only accepted spelling of "no lanes" is "lanes": [] with "lanesMeaningful": true ('--lanes none' is a CLI flag, not a profile value)`);
  }
  if (isV2 && obj.lanes.length === 0 && obj.lanesMeaningful !== true && droppedDormantLanes.length === 0) {
    profileError(p, "v2 profile has lanes:[] without lanesMeaningful=true; the accepted spelling of an explicit empty allowlist is \"lanes\": [] with \"lanesMeaningful\": true ('--lanes none' is the CLI flag for this, not a profile value) — or re-run the installer and reconfirm lane selection");
  }
  if (!isV2 && obj.role === 'adopter' && obj.lanes.length === 0 && obj.lanesMeaningful !== true && droppedDormantLanes.length === 0) {
    profileError(p, "legacy profile has lanes:[] without lanesMeaningful=true; the accepted spelling of an explicit empty allowlist is \"lanes\": [] with \"lanesMeaningful\": true ('--lanes none' is the CLI flag for this, not a profile value) — or re-run the installer and reconfirm lane selection");
  }
  if (obj.alwaysOn !== undefined && typeof obj.alwaysOn !== 'boolean') {
    profileError(p, `field 'alwaysOn' must be a boolean when present (got ${JSON.stringify(obj.alwaysOn)})`);
  }
  if (obj.luna !== undefined) {
    if (!obj.luna || typeof obj.luna !== 'object' || Array.isArray(obj.luna)) {
      profileError(p, "field 'luna' must be an object when present");
    }
    if (obj.luna.cadenceEnabled !== undefined && typeof obj.luna.cadenceEnabled !== 'boolean') {
      profileError(p, `field 'luna.cadenceEnabled' must be a boolean (got ${JSON.stringify(obj.luna.cadenceEnabled)})`);
    }
    if (obj.luna.phiDeclared !== undefined && typeof obj.luna.phiDeclared !== 'boolean') {
      profileError(p, `field 'luna.phiDeclared' must be a boolean (got ${JSON.stringify(obj.luna.phiDeclared)})`);
    }
    if (obj.luna.disarmCadence !== undefined && typeof obj.luna.disarmCadence !== 'boolean') {
      profileError(p, `field 'luna.disarmCadence' must be a boolean (got ${JSON.stringify(obj.luna.disarmCadence)})`);
    }
    if (obj.luna.phiVaultPath !== undefined) {
      if (typeof obj.luna.phiVaultPath !== 'string') {
        profileError(p, `field 'luna.phiVaultPath' must be a string (got ${JSON.stringify(obj.luna.phiVaultPath)})`);
      }
      const v = obj.luna.phiVaultPath;
      if (!isValidPhiVaultPathAnswer(v)) {
        const badByte = phiVaultPathBadByte(v);
        profileError(p, badByte
          ? `field 'luna.phiVaultPath' contains ${badByte.name}, which ${badByte.reason} (got ${JSON.stringify(v)})`
          : `field 'luna.phiVaultPath' must be a non-blank absolute path (or '~'-prefixed) (got ${JSON.stringify(v)})`);
      }
    }
    if (obj.luna.createSalusMarker !== undefined && typeof obj.luna.createSalusMarker !== 'boolean') {
      profileError(p, `field 'luna.createSalusMarker' must be a boolean (got ${JSON.stringify(obj.luna.createSalusMarker)})`);
    }
    if (obj.luna.createSalusMarker === true && !obj.luna.phiVaultPath) {
      profileError(p, "field 'luna.createSalusMarker' is true but 'luna.phiVaultPath' is absent — a marker request needs a declared vault path to create it at");
    }
  }
  if (obj.secretsWalk !== undefined) {
    checkEnum('secretsWalk', obj.secretsWalk, ['run', 'skip']);
  }
  if (obj.secrets !== undefined) {
    if (!obj.secrets || typeof obj.secrets !== 'object' || Array.isArray(obj.secrets)) {
      profileError(p, "field 'secrets' must be an object of secret name to status");
    }
    for (const k of Object.keys(obj.secrets)) {
      if (!SECRETS_MANIFEST.secrets.some((e) => e.name === k) && !RETIRED_SETUP_KEYS.includes(k) && !require('./lib/secret-store.js').CONFIG_SETTINGS.some((e) => e.name === k)) {
        profileError(p, `field 'secrets' names an unknown secret '${k}'`);
      }
      if (SECRET_STATUSES.indexOf(obj.secrets[k]) === -1) {
        profileError(p, `field 'secrets.${k}' must be one of ${SECRET_STATUSES.join('|')} (the answers file never carries a value)`);
      }
    }
  }
  if (obj.channel !== undefined) {
    checkEnum('channel', obj.channel, ['stable', 'pre']);
  }
  if (obj.bridge !== undefined) {
    if (!obj.bridge || typeof obj.bridge !== 'object' || Array.isArray(obj.bridge)) {
      profileError(p, "field 'bridge' must be an object when present");
    }
    if (typeof obj.bridge.enabled !== 'boolean') {
      profileError(p, `field 'bridge.enabled' must be a boolean (got ${JSON.stringify(obj.bridge.enabled)})`);
    }
    if (obj.bridge.enabled && typeof obj.bridge.installPersistence !== 'boolean') {
      profileError(p, `field 'bridge.installPersistence' must be a boolean (got ${JSON.stringify(obj.bridge.installPersistence)})`);
    }
    if (obj.bridge.envPath !== undefined && typeof obj.bridge.envPath !== 'string') {
      profileError(p, `field 'bridge.envPath' must be a string (got ${JSON.stringify(obj.bridge.envPath)})`);
    }
    if (obj.bridge.whisperCli !== undefined && typeof obj.bridge.whisperCli !== 'string') {
      profileError(p, `field 'bridge.whisperCli' must be a string (got ${JSON.stringify(obj.bridge.whisperCli)})`);
    }
    if (obj.bridge.whisperModel !== undefined && typeof obj.bridge.whisperModel !== 'string') {
      profileError(p, `field 'bridge.whisperModel' must be a string (got ${JSON.stringify(obj.bridge.whisperModel)})`);
    }
    if (obj.bridge.installPersistence !== undefined && typeof obj.bridge.installPersistence !== 'boolean') {
      profileError(p, `field 'bridge.installPersistence' must be a boolean (got ${JSON.stringify(obj.bridge.installPersistence)})`);
    }
  }
  const droppedRetired = [];
  if (obj.cadences !== undefined) {
    if (!obj.cadences || typeof obj.cadences !== 'object' || Array.isArray(obj.cadences)) {
      profileError(p, "field 'cadences' must be an object when present");
    }
    if (Object.keys(obj.cadences).length === 0) {
      profileError(p, "field 'cadences' must not be an empty object — omit the section entirely when no cadence was asked");
    }
    const knownIds = CADENCE_REGISTRY.map((r) => r.id);
    for (const id of Object.keys(obj.cadences)) {
      if (RETIRED_CADENCE_IDS.indexOf(id) !== -1) {
        console.error(`himmelctl: profile ${p}: dropping retired cadence '${id}' (no longer shipped)`);
        droppedRetired.push(id);
        delete obj.cadences[id];
        continue;
      }
      if (knownIds.indexOf(id) === -1) {
        profileError(p, `field 'cadences' contains unknown cadence id ${JSON.stringify(id)} (known: ${knownIds.join(', ')})`);
      }
      if (obj.cadences[id] !== 'armed' && obj.cadences[id] !== 'off') {
        profileError(p, `field 'cadences.${id}' must be 'armed' or 'off' (got ${JSON.stringify(obj.cadences[id])})`);
      }
    }
    for (const row of CADENCE_REGISTRY) {
      if (row.requires === 'vault' && obj.cadences[row.id] === 'armed' && obj.vault.mode === 'none') {
        profileError(p, `field 'cadences.${row.id}' is 'armed' but requires a vault (vault.mode is 'none')`);
      }
    }
    if (Object.keys(obj.cadences).length === 0) delete obj.cadences;
  }
  if (obj.vm !== undefined) {
    const vmErrors = lunaConfigLib.validateVm(obj.vm);
    if (vmErrors.length > 0) profileError(p, `field 'vm' is invalid: ${vmErrors.join('; ')}`);
  }
  if (!isV2) {
    obj.schemaVersion = 2;
    obj.profile = 'custom';
    obj.devOverlay = obj.role === 'contributor';
    delete obj.role;
  }
  if (persist && droppedRetired.length > 0) dropRetiredFromProfileFile(p, raw, droppedRetired);
  return obj;
}

function dropRetiredFromProfileFile(p, raw, ids) {
  const tmp = `${p}.${process.pid}.tmp`;
  try {
    withProfileLock(p, () => {
      if (fs.lstatSync(p).isSymbolicLink()) throw new Error('the profile is a symlink');
      const orig = JSON.parse(raw);
      for (const id of ids) delete orig.cadences[id];
      if (Object.keys(orig.cadences).length === 0) delete orig.cadences;
      const mode = fs.statSync(p).mode & 0o777;
      fs.writeFileSync(tmp, serialize(orig) + '\n', { mode, flag: 'wx' });
      fs.chmodSync(tmp, mode);
      if (fs.readFileSync(p, 'utf8') !== raw) throw new Error('the profile changed while it was read');
      fs.renameSync(tmp, p);
    });
  } catch (e) {
    try { fs.unlinkSync(tmp); } catch (_e) { }
    console.error(`himmelctl: profile ${p}: could not drop the retired cadence from the file (${e.message}); the notice will repeat`);
  }
}

function profilesDir() {
  return process.env.HIMMELCTL_PROFILES_DIR || path.join(os.homedir(), '.himmel', 'profiles');
}

function isValidProfileName(name) {
  if (typeof name !== 'string') return false;
  const trimmed = name.trim();
  if (!trimmed || trimmed !== name) return false;
  if (trimmed.includes('/') || trimmed.includes('\\')) return false;
  if (trimmed === '.' || trimmed === '..') return false;
  if (trimmed.startsWith('.')) return false;
  if (path.isAbsolute(trimmed)) return false;
  return true;
}

function askLineSafe(prompt) {
  return new Promise((resolve) => {
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: false });
    let answered = false;
    rl.question(prompt, (ans) => {
      answered = true;
      rl.close();
      resolve(ans || '');
    });
    rl.on('close', () => {
      if (!answered) resolve('');
    });
  });
}

async function offerSaveProfile(answers) {
  const name = await askLineSafe(
    'himmelctl: save this install profile for reuse elsewhere? Enter a name to save (or press Enter to skip): ',
  );
  if (!name) return;
  if (!isValidProfileName(name)) {
    console.warn(`himmelctl: invalid profile name ${JSON.stringify(name)} (no path separators, no '..', not absolute, no leading '.') — not saved.`);
    return;
  }
  const dir = profilesDir();
  const dest = path.join(dir, `${name}.install-profile.json`);
  const bytes = serialize(answers) + '\n';
  try {
    fs.mkdirSync(dir, { recursive: true });
  } catch (e) {
    console.warn(`himmelctl: could not save profile: ${e.message}`);
    return;
  }

  let destExists = true;
  try {
    fs.lstatSync(dest);
  } catch (e) {
    if (e.code !== 'ENOENT') {
      console.warn(`himmelctl: could not save profile: ${e.message}`);
      return;
    }
    destExists = false;
  }

  if (destExists) {
    const ans = await askLineSafe(`himmelctl: ${name}.install-profile.json already exists — overwrite? [y/N] `);
    if (!/^\s*y/i.test(ans)) {
      console.log('himmelctl: not overwriting; profile not saved.');
      return;
    }
    try {
      if (fs.lstatSync(dest).isSymbolicLink()) {
        console.warn(`himmelctl: ${dest} is a symlink — refusing to write through it; profile not saved.`);
        return;
      }
    } catch (e) {
      console.warn(`himmelctl: could not save profile: ${e.message}`);
      return;
    }
  }

  const tmpDest = path.join(dir, `.${name}.install-profile.json.${process.pid}-${Date.now()}-${Math.random().toString(36).slice(2)}.tmp`);
  let tmpCreated = false;
  const recorded = provBefore(dest, { scope: 'user', cls: 'keep' });
  try {
    fs.writeFileSync(tmpDest, bytes, { flag: 'wx' });
    tmpCreated = true;
    fs.renameSync(tmpDest, dest);
    tmpCreated = false;
    recorded();
    console.log(`himmelctl: saved profile to ${dest}`);
  } catch (e) {
    console.warn(`himmelctl: could not save profile: ${e.message}`);
  } finally {
    if (tmpCreated) {
      try {
        fs.unlinkSync(tmpDest);
      } catch (_e) {
      }
    }
  }
}

function settingsPathForScope(scope) {
  if (scope === 'user') return path.join(process.env.HOME || os.homedir(), '.claude', 'settings.json');
  return path.join(process.cwd(), '.claude', 'settings.json');
}

function insideGitWorkTree(dir) {
  for (let d = dir; ; d = path.dirname(d)) {
    if (fs.existsSync(path.join(d, '.git'))) return true;
    if (path.dirname(d) === d) return false;
  }
}

function settingsTrackedState(file) {
  let dir = path.dirname(file);
  while (!fs.existsSync(dir) && path.dirname(dir) !== dir) dir = path.dirname(dir);
  const r = spawnSync('git', ['-C', dir, 'ls-files', '--error-unmatch', '--', file], { encoding: 'utf8' });
  if (r.error) return r.error.code === 'ENOENT' && !insideGitWorkTree(dir) ? 'untracked' : 'unknown';
  if (r.status === 0) return 'tracked';
  if (r.status === 1) return 'untracked';
  return /not a git repository/i.test(r.stderr || '') ? 'untracked' : 'unknown';
}

function writesScopeSettings(item) {
  const d = item.install || item.unwire;
  if (!d) return false;
  return d.type === 'adopt' || d.type === 'plugins' || d.type === 'wire';
}

function settingsFileForWriter(scope) {
  return settingsPathForScope(scope);
}

function trackedSettingsRefusal(scope, writerIds, args) {
  if (writerIds.length === 0 || args.writeTracked) return null;
  for (const file of new Set(writerIds.map((id) => settingsFileForWriter(scope)))) {
    const state = settingsTrackedState(file);
    if (state === 'untracked') continue;
    const why = state === 'tracked'
      ? `refusing to modify the git-tracked settings file ${file}`
      : `cannot tell whether ${file} is tracked by git (git ls-files failed), so refusing to modify it`;
    const ids = writerIds.filter((id) => settingsFileForWriter(scope) === file);
    return `himmelctl: ${why}\n  item(s) that would write it: ${ids.join(', ')}\n  re-run with --write-tracked to allow the change, then review it with git diff`;
  }
  return null;
}

function warnTrackedSettingsModified(scope, writerIds) {
  for (const file of new Set(writerIds.map((id) => settingsFileForWriter(scope)))) {
    if (settingsTrackedState(file) !== 'tracked') continue;
    let dir = path.dirname(file);
    while (!fs.existsSync(dir) && path.dirname(dir) !== dir) dir = path.dirname(dir);
    const r = spawnSync('git', ['-C', dir, 'status', '--porcelain', '--untracked-files=no', '--', file], { encoding: 'utf8' });
    if (r.status === 0 && (r.stdout || '').trim() !== '') {
      console.error(`himmelctl: WARNING: the tracked settings file ${file} is now modified in git — review it with git diff before committing`);
    }
  }
}

function settingsTargetsWritable(answers) {
  const targets = [settingsPathForScope(answers.scope)];
  for (const target of targets.filter((p, i, all) => all.indexOf(p) === i)) {
    let probe = target;
    while (!fs.existsSync(probe)) {
      const parent = path.dirname(probe);
      if (parent === probe) break;
      probe = parent;
    }
    try {
      if (probe === target && !fs.statSync(probe).isFile()) throw new Error('target is not a regular file');
      if (probe !== target && !fs.statSync(probe).isDirectory()) throw new Error('parent is not a directory');
      fs.accessSync(probe, fs.constants.W_OK);
    } catch (e) {
      const code = e && e.code ? ` (${e.code})` : '';
      console.error(`himmelctl: target settings.json is not writable: ${target}${code}`);
      return false;
    }
  }
  return true;
}

function deriveExistingVaultPlan(answers) {
  const root = repoRoot();
  const scriptsDir = path.join(root, 'scripts');
  const vaultPath = expandHome(answers.vault.path);
  const settings = settingsPathForScope(answers.scope);
  const wire = answers.scope === 'user'
    ? [{ argv: [resolveBash(), path.join(scriptsDir, 'lib', 'wire-luna-vault.sh'), settings, vaultPath] }]
    : [
      { argv: [process.execPath, path.join(scriptsDir, 'himmelctl', 'bin.js'), 'config', 'set', 'luna.vaultPath', vaultPath] },
      { argv: [resolveBash(), path.join(scriptsDir, 'lib', 'station-env.sh'), 'write', ...(((answers.handover && answers.handover.mode) || 'inline') === 'inline' ? ['--except', 'HANDOVER_DIR'] : []), path.join(path.dirname(settings), 'settings.local.json')] },
      { argv: [resolveBash(), path.join(scriptsDir, 'lib', 'wire-pretooluse-hooks.sh'), '--sessionend', path.join(path.dirname(settings), 'settings.local.json'), root, '0'] },
    ];
  return {
    wire,
    apply: { argv: [resolveBash(), path.join(scriptsDir, 'luna-upgrade-all.sh'), 'apply', '--vault', vaultPath] },
  };
}

function deriveCommand(answers) {
  const scriptsDir = path.join(repoRoot(), 'scripts');
  const argv = [resolveBash(), path.join(scriptsDir, 'adopt.sh')];
  const profile = profileForVault(answers);
  argv.push('--profile', profile, '--scope', answers.scope || 'project');
  if (profile === 'all' && answers.vault && answers.vault.path) {
    argv.push('--luna-target', expandHome(answers.vault.path));
    argv.push('--handover-mode', (answers.handover && answers.handover.mode) || 'inline');
  }
  argv.push(...optInFlags(answers));
  return { argv };
}

function deriveOverlayCommand() {
  const scriptsDir = path.join(repoRoot(), 'scripts');
  return { argv: [resolveBash(), path.join(scriptsDir, 'setup.sh')] };
}

function contributeOverlayFilename() {
  return 'setup.sh';
}

function contributeCheckoutOk() {
  const scriptsDir = path.join(repoRoot(), 'scripts');
  return fs.existsSync(path.join(scriptsDir, contributeOverlayFilename()));
}

function projectTargetDir() {
  return path.resolve(process.cwd());
}

function realpathOrSelf(p) {
  try {
    return fs.realpathSync(p);
  } catch {
    return path.resolve(p);
  }
}

function gitCommonDir(dir) {
  const r = spawnSync('git', ['-C', dir, 'rev-parse', '--git-common-dir'], { encoding: 'utf8' });
  if (r.error || r.status !== 0) return null;
  const out = (r.stdout || '').trim();
  if (!out) return null;
  return realpathOrSelf(path.resolve(dir, out));
}

function projectTargetIsHimmelCheckout() {
  const target = realpathOrSelf(projectTargetDir());
  const clone = realpathOrSelf(repoRoot());
  if (target === clone) return true;
  if (target.startsWith(clone + path.sep)) return true;
  const targetGit = gitCommonDir(target);
  const cloneGit = gitCommonDir(clone);
  return Boolean(targetGit) && Boolean(cloneGit) && targetGit === cloneGit;
}

function usesLegacyUserSettings(answers) {
  return answers.scope === 'project' && projectTargetIsHimmelCheckout() && existingUserScope();
}

function displayCommand(cmd) {
  return cmd.argv.map(shellQuote).join(' ');
}

function printUninstallFooter() {
  const bundleDir = standaloneBundleLib.bundleDir();
  let bundleOk = false;
  try {
    const meta = JSON.parse(fs.readFileSync(path.join(bundleDir, 'bundle.json'), 'utf8'));
    bundleOk = meta && meta.marker === standaloneBundleLib.BUNDLE_MARKER;
  } catch (_e) { }
  if (bundleOk) {
    console.log(`To uninstall later: ${nodeScriptCmd(path.join(himmelRoot(), 'scripts', 'himmelctl', 'bin.js'))} uninstall (if you delete ${primaryCheckoutRoot(repoRoot())} first, the fallback still works: ${nodeScriptCmd(path.join(bundleDir, 'standalone.js'))} uninstall)`);
  } else {
    console.log(`To uninstall later: ${nodeScriptCmd(path.join(himmelRoot(), 'scripts', 'himmelctl', 'bin.js'))} uninstall`);
  }
}

function runSpawn(cmd, opts = {}) {
  const spawnOpts = { stdio: 'inherit' };
  if (opts.env) spawnOpts.env = opts.env;
  const r = spawnSync(cmd.argv[0], cmd.argv.slice(1), spawnOpts);
  if (r.error) {
    console.error(`himmelctl: failed to launch ${cmd.argv[0]}: ${r.error.message}`);
    return 1;
  }
  return typeof r.status === 'number' ? r.status : 1;
}

function writeHandoverDir(p, args = {}) {
  const target = path.resolve(expandHome(p));
  try {
    fs.mkdirSync(target, { recursive: true });
  } catch (e) {
    console.error(`himmelctl: failed to create handover dir ${target}: ${e.message}`);
    return false;
  }
  let confFile;
  try {
    [confFile] = confTargets('HANDOVER_DIR', args);
  } catch (e) {
    console.error(`himmelctl: failed to write HANDOVER_DIR to ${behaviourConfigLib.confPath()}: ${e.message}`);
    return false;
  }
  const recorded = provBefore(confFile, { scope: 'user', cls: 'keep' });
  try {
    behaviourConfigLib.upsertConfEntries(confFile, [['HANDOVER_DIR', target]]);
  } catch (e) {
    console.error(`himmelctl: failed to write HANDOVER_DIR to ${confFile}: ${e.message}`);
    return false;
  }
  recorded();
  console.log(`HANDOVER_DIR -> ${target} (written to ${confFile})`);
  return true;
}

function applyAnchorStep(answers, dryRun) {
  if ((answers.scope || 'project') !== 'project' || behaviourConfigLib.readConfigVar('HIMMEL_REPO').value) return true;
  const here = repoRoot();
  const primary = fs.existsSync(path.join(here, '.git')) ? primaryCheckoutRoot(here) : here;
  const root = fs.existsSync(path.join(primary, '.git')) ? primary : here;
  if (!behaviourConfigLib.confPathOk(root)) {
    console.error(`himmelctl: WARN: HIMMEL_REPO not recorded: ${root} is not a path himmel.conf can hold; set it with: himmelctl config set himmel.repo <dir>`);
    return true;
  }
  if (dryRun) {
    console.log(`DRY: HIMMEL_REPO -> ${root} (would write to ${behaviourConfigLib.writeTarget('HIMMEL_REPO')})`);
    return true;
  }
  let confFile;
  try {
    confFile = behaviourConfigLib.writeTarget('HIMMEL_REPO');
    const recorded = provBefore(confFile, { scope: 'user', cls: 'keep' });
    behaviourConfigLib.upsertConfEntries(confFile, [['HIMMEL_REPO', root]]);
    recorded();
  } catch (e) {
    console.error(`himmelctl: failed to write HIMMEL_REPO to ${confFile || behaviourConfigLib.confPath()}: ${e.message}`);
    return false;
  }
  console.log(`HIMMEL_REPO -> ${root} (written to ${confFile})`);
  return true;
}

function registerStateScript() {
  return path.join(repoRoot(), 'scripts', 'handover', 'register-state.sh');
}

function handoverRegistered() {
  const script = registerStateScript();
  if (!fs.existsSync(script)) return true;
  const r = spawnSync(resolveBash(), [script, '--check', '--repo-path', repoRoot()], { encoding: 'utf8' });
  return r.status === 0;
}

function registerHandoverState(p) {
  const target = expandHome(p);
  const script = registerStateScript();
  const r = spawnSync(resolveBash(), [script, '--repo-path', repoRoot(), '--state-host', target, '--init-if-empty'], { encoding: 'utf8' });
  if (r.error || r.status !== 0) {
    const detail = (r.stderr || (r.error && r.error.message) || '').trim();
    console.error(`himmelctl: failed to register handover state via ${script}${detail ? `: ${detail}` : ''}`);
    return false;
  }
  console.log(`handover state registered (${(r.stdout || '').trim()})`);
  return true;
}

let fullPluginEnableCache = null;
function fullPluginEnable() {
  if (fullPluginEnableCache !== null) return fullPluginEnableCache;
  const dataPath = path.join(repoRoot(), 'scripts', 'machine-setup', 'full-plugin-enable.json');
  const data = JSON.parse(fs.readFileSync(dataPath, 'utf8'));
  if (!Array.isArray(data.plugins)) throw new Error(`invalid full plugin data: ${dataPath}`);
  fullPluginEnableCache = data.plugins;
  return fullPluginEnableCache;
}

function askConfirmSafe(prompt, eofValue = 'n') {
  return new Promise((resolve) => {
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: false });
    let answered = false;
    rl.question(prompt, (ans) => {
      answered = true;
      rl.close();
      resolve(ans || '');
    });
    rl.on('close', () => {
      if (!answered) resolve(eofValue);
    });
  });
}

function previewHandoverAndPlugins(answers) {
  if (answers.handover && answers.handover.mode === 'external') {
    console.log(`DRY: HANDOVER_DIR -> ${path.resolve(expandHome(answers.handover.path))} (would write to ${behaviourConfigLib.confPath()})`);
    if (answers.handover.register === 'yes') console.log(`DRY: would register handover state for ${repoRoot()} via scripts/handover/register-state.sh`);
  }
}

function bridgeEnvProbeCtx() {
  const envPath = expandHome(process.env.TELEGRAM_ENV || '~/.claude/channels/telegram/.env');
  const base = path.basename(envPath);
  return { dir: path.dirname(envPath), base: base, file: `./${base}` };
}

function runBridgeReadinessProbes() {
  const safe = (label, item, ctx) => {
    try {
      return probesLib.runProbe(item, ctx);
    } catch (e) {
      return { actual: 'degraded', detail: `${label} probe threw: ${e && e.message ? e.message : e}` };
    }
  };
  const platform = process.platform;
  const baseEnv = process.env;

  const whisperReady = safe('cmd:whisper_ready',
    { probe: { type: 'cmd:whisper_ready' } },
    { repoRoot: repoRoot(), targetPath: repoRoot(), scope: 'project', platform: platform, env: baseEnv });

  const pythonInterpreter = safe('cmd:python_interpreter',
    { probe: { type: 'cmd:python_interpreter' } },
    { repoRoot: repoRoot(), targetPath: repoRoot(), scope: 'project', platform: platform, env: baseEnv });

  const envInfo = bridgeEnvProbeCtx();
  const jiraNudgeEnvPath = path.join(repoRoot(), '.env');
  const bridgeEnvPath = path.join(envInfo.dir, envInfo.base);
  let distinctTokens;
  if (normalizePathForCompare(bridgeEnvPath) === normalizePathForCompare(jiraNudgeEnvPath)) {
    distinctTokens = {
      actual: 'degraded',
      detail: `the bridge .env file (${bridgeEnvPath}) resolves to the SAME file as the repo-root .env (${jiraNudgeEnvPath}) — not applicable: there is only one file to compare, so distinct-tokens cannot tell the bridge and the HIMMEL_JIRA_NUDGE relay apart. Point TELEGRAM_ENV at its own file.`,
    };
  } else {
    distinctTokens = safe('distinct-tokens', {
      probe: {
        type: 'distinct-tokens',
        envFileA: envInfo.file, tokenKeyA: 'TELEGRAM_BOT_TOKEN',
        envFileB: '.env', tokenKeyB: 'TELEGRAM_BOT_TOKEN',
      },
    }, { repoRoot: repoRoot(), targetPath: envInfo.dir, scope: 'project', platform: platform, env: baseEnv });
  }

  return { whisperReady, pythonInterpreter, distinctTokens };
}

function normalizePathForCompare(p) {
  return path.resolve(p);
}

function probeOneSecret(entry) {
  try {
    if (entry.probe === 'cmd:telegram_getme') {
      const envInfo = bridgeEnvProbeCtx();
      const r = probesLib.runProbe(
        { probe: { type: 'cmd:telegram_getme', envFile: envInfo.file, tokenKey: 'TELEGRAM_BOT_TOKEN', apiModule: 'scripts/telegram/telegram-api.ts' } },
        { repoRoot: repoRoot(), targetPath: envInfo.dir, scope: 'project', env: process.env },
      );
      if (r.actual === 'present') return { status: 'configured', detail: r.detail };
      if (r.actual === 'degraded') return { status: 'degraded', detail: r.detail };
      return { status: 'unconfigured', detail: r.detail };
    }
    if (entry.probe === 'cmd:whisper_ready') {
      const r = probesLib.runProbe(
        { probe: { type: 'cmd:whisper_ready' } },
        { repoRoot: repoRoot(), targetPath: repoRoot(), scope: 'project', platform: process.platform, env: process.env },
      );
      if (r.actual === 'present') return { status: 'configured', detail: r.detail };
      if (r.actual === 'degraded') return { status: 'degraded', detail: r.detail };
      return { status: 'unconfigured', detail: r.detail };
    }
    if (entry.probe === 'luna-sources' && Array.isArray(entry.sources) && entry.sources.length > 0) {
      const r = probesLib.runProbe(
        { probe: { type: 'luna-sources', script: 'scripts/luna/fetch-health.py', sources: entry.sources } },
        { repoRoot: repoRoot(), targetPath: repoRoot(), scope: 'project', platform: process.platform, env: process.env },
      );
      if (r.actual === 'present') return { status: 'configured', detail: r.detail };
      if (r.actual === 'absent') return { status: 'unconfigured', detail: r.detail };
      return { status: 'degraded', detail: r.detail };
    }
  } catch (e) {
    return { status: 'error', detail: `probe threw: ${e && e.message ? e.message : e}` };
  }
  return { status: 'unconfigured', detail: 'not actively probed by the wizard — see the obtain instructions above' };
}

const SECRET_STATUSES = ['set', 'kept', 'skipped', 'card'];

function gitCheckIgnore(file) {
  return spawnSync('git', ['check-ignore', '-q', file], { cwd: path.dirname(file) }).status === 0;
}

async function collectSecrets(ask, answers) {
  if (inClaudeSession()) {
    console.error('himmelctl: secrets step refused: running inside Claude Code, where a typed secret would pass through the model session; run himmelctl from a plain terminal');
    return null;
  }
  const ctx = {
    home: process.env.HOME || os.homedir(),
    himmelRoot: repoRoot(),
    projectRoot: projectTargetDir(),
    env: process.env,
    gitCheckIgnore,
  };
  const tty = Boolean(process.stdin.isTTY && process.stdin.setRawMode);
  const { scoped, skipped } = scopeSecretsByFeature(answers);
  const line = scopedOutLine(skipped);
  if (line) console.log(line);
  const statuses = {};
  for (const entry of scoped) {
    if (entry.collect !== 'file') { statuses[entry.name] = 'card'; continue; }
    const d = secretStoreLib.detect(entry.name, ctx);
    let label = 'not set';
    if (d.status === 'placeholder') label = 'placeholder';
    else if (d.status === 'set') label = d.source === 'live-env' ? 'set in your shell only' : 'set (from ' + (d.source === 'store' ? entry.store : d.source) + ')';
    console.log(`  ${entry.name} [${entry.required}] — ${label}`);
    const isSet = d.status === 'set';
    const choice = await askEnum(ask, `? ${entry.name} [${isSet ? 'keep|set|skip' : 'set|skip'}] (default: ${isSet ? 'keep' : 'skip'})\n> `, isSet ? ['keep', 'set', 'skip'] : ['set', 'skip'], isSet ? 'keep' : 'skip');
    if (choice === 'keep') { statuses[entry.name] = 'kept'; continue; }
    statuses[entry.name] = 'skipped';
    if (choice !== 'set') continue;
    for (;;) {
      const prompt = `? ${entry.name} value (input hidden; blank to skip)\n> `;
      const value = tty ? await secretPromptLib.readMasked(prompt) : (await ask(prompt)).trim();
      if (value === '') break;
      const v = secretStoreLib.validate(entry.name, value);
      if (!v.ok) { console.error(`  ! that value failed the "${v.rule}" check; try again, or leave it blank to skip`); continue; }
      try {
        const r = secretStoreLib.write(entry.name, value, ctx);
        console.log(`  written to ${displayPath(r.path)}${r.tightened ? ' (mode tightened to 0600)' : ''}`);
        statuses[entry.name] = 'set';
      } catch (e) {
        console.error(`  ! not written: ${e && e.message ? e.message : 'store refused'}`);
      }
      break;
    }
  }
  return statuses;
}

function scopeSecretsByFeature(answers) {
  const configNames = new Set(require(path.join(__dirname, 'lib', SECRETS_MANIFEST.configKeys)).keys.filter(r => r.class === 'config' && !r.envOnly).map(r => r.name));
  const secrets = SECRETS_MANIFEST.secrets.filter(entry => entry.store === 'model-file' || !configNames.has(entry.name));
  const activeFeatures = adopterProfileLib.resolveActiveFeatures(answers);
  if (activeFeatures === null) {
    return { scoped: secrets, skipped: [] };
  }
  const scoped = [];
  const skipped = [];
  for (const entry of secrets) {
    (activeFeatures.has(entry.feature) ? scoped : skipped).push(entry);
  }
  return { scoped, skipped };
}

function scopedOutLine(skipped) {
  if (skipped.length === 0) return null;
  const features = Array.from(new Set(skipped.map((s) => s.feature))).sort();
  return `  (scoped out ${skipped.length} secret(s) for feature(s) not selected in this profile: ${features.join(', ')} — skip these unless you opt in later)`;
}

function runSecretsWalk(answers) {
  const results = [];
  const { scoped, skipped } = scopeSecretsByFeature(answers);
  const line = scopedOutLine(skipped);
  if (line) console.log(line);
  for (const entry of scoped) {
    console.log(`  ${entry.name} [${entry.required}]`);
    console.log(`    storage: ${entry.storage}`);
    console.log(`    obtain:  ${entry.obtain}`);
    const r = probeOneSecret(entry);
    console.log(`    probe:   ${r.status} — ${r.detail}`);
    results.push({ name: entry.name, status: r.status, detail: r.detail, obtain: entry.obtain });
  }
  return results;
}

function lunaSectionSupplied(answers) {
  return Boolean(answers.luna) && typeof answers.luna.phiDeclared === 'boolean';
}
function bridgeSectionSupplied(answers) {
  return answers.bridge !== undefined && answers.bridge !== null;
}

function cadenceArmFlags(id, { doc, vaultPath }) {
  if (id === 'pipeline') return cadenceEmitLib.buildArmFlags({ cadence: doc.luna.cadence, vaultPath: vaultPath });
  return [];
}

function applyVmAnswer(doc, vm) {
  const mode = vm.mode || 'local';
  const eff = (v) => {
    const m = (v && v.mode) || 'local';
    const r = (v && v.remote) || {};
    return JSON.stringify(m === 'remote'
      ? { m: m, ssh: String(r.ssh || '').trim(), port: Number(r.port === undefined ? 22 : r.port), identity: r.identity || '~/.ssh/id_ed25519' }
      : { m: m });
  };
  if (eff(doc.vm) === eff(vm)) return false;
  doc.vm = Object.assign({}, doc.vm, { mode: mode });
  if (mode === 'remote') {
    doc.vm.remote = Object.assign({}, doc.vm.remote, { ssh: String(vm.remote.ssh).trim() });
    if (vm.remote.port !== undefined) doc.vm.remote.port = Number(vm.remote.port);
    else delete doc.vm.remote.port;
    if (vm.remote.identity !== undefined) doc.vm.remote.identity = vm.remote.identity;
    else delete doc.vm.remote.identity;
  }
  return true;
}

function vmProofRefusals(dispositions, doc, vmAnswer) {
  const refused = {};
  const armed = CADENCE_REGISTRY.filter((r) => r.vm_proof && dispositions[r.id] === 'armed');
  if (armed.length === 0) return refused;
  const route = vmProofRoute(doc, vmAnswer);
  if (route.rc === 0) return refused;
  const rows = route.rc === 1 ? armed.filter((r) => !vmProofAcked.has(r.id)) : armed;
  for (const r of rows) {
    refused[r.id] = route.rc === 1
      ? `himmelctl: REFUSED: cadence '${r.id}' wants VM proof first and vm.mode=none — NOT armed non-interactively; arm it only with an operator ack after a rollback point (bash ${r.script} arm), or set vm.mode in ~/.himmel/config.json`
      : `himmelctl: REFUSED: cadence '${r.id}' wants VM proof first and the vm.mode config is invalid — vm.mode config error: fix ~/.himmel/config.json; NOT armed`;
  }
  return refused;
}

function cadenceScriptPath(id) {
  const row = CADENCE_REGISTRY.find((r) => r.id === id);
  return path.join(repoRoot(), row.script);
}

function lunaConfigLoadFailureWarning(e) {
  return `himmelctl: WARN: could not read ~/.himmel/config.json (${e.message}) — luna cadence/secrets/bridge sections skipped`;
}

function lunaConfigUnknownKeysWarning(unknown) {
  return `himmelctl: WARN: ~/.himmel/config.json carries key(s) himmelctl does not manage: ${unknown.join(', ')} — kept untouched`;
}

function lunaConfigMigrationLines(filled, doc, supplied) {
  return filled.map(({ path: p, value }) => {
    const now = p.split('.').reduce((o, k) => (o === undefined || o === null ? undefined : o[k]), doc);
    const answered = supplied.has(p);
    return `himmelctl: migrated ~/.himmel/config.json: ${p} = ${JSON.stringify(answered ? now : value)} (${answered ? 'wizard answer' : 'default'})`;
  });
}

function phiRootsPath() {
  const dir = process.env.CLAUDE_GLM_CONFIG_DIR || path.join(process.env.HOME || os.homedir(), '.config', 'claude-glm');
  return path.join(dir, 'phi-roots');
}

function mergePhiRoot(root) {
  const file = phiRootsPath();
  const normPath = (s) => {
    const stripped = s.replace(/\/+$/, '');
    return stripped === '' ? s : stripped;
  };
  let lines = [];
  try {
    lines = fs.readFileSync(file, 'utf8').split(/\r\n|\r|\n/);
    if (lines.length && lines[lines.length - 1] === '') lines.pop();
  } catch (e) {
    if (e.code !== 'ENOENT') {
      throw new Error(`could not read ${file}: ${e.message}`);
    }
    lines = [];
  }
  const already = lines.some((l) => normPath(l) === normPath(root));
  if (already) {
    return { file: file, added: false };
  }
  lines.push(root);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  let mode = null;
  try {
    mode = fs.statSync(file).mode;
  } catch (e) {
    mode = null;
  }
  const tmp = path.join(path.dirname(file), `.${path.basename(file)}.${process.pid}.tmp`);
  try {
    fs.writeFileSync(tmp, lines.join('\n') + '\n', { mode: 0o600 });
    if (mode !== null) fs.chmodSync(tmp, mode);
    fs.renameSync(tmp, file);
  } catch (e) {
    try { fs.unlinkSync(tmp); } catch (_e) { }
    throw e;
  }
  prov(['append', 'line', file, '--unit', root, '--post-text', root, '--scope', 'user', '--class', 'state',
    '--field', `file_created=${mode === null}`]);
  return { file: file, added: true };
}

function bridgeProbesHealthy(bridgeProbes) {
  return ['whisperReady', 'pythonInterpreter', 'distinctTokens'].every((k) => {
    const r = bridgeProbes && bridgeProbes[k];
    return Boolean(r) && r.actual === 'present';
  });
}

function currentOsUser() {
  try {
    return os.userInfo().username;
  } catch (_e) {
    return process.env.USER || '';
  }
}

function attemptBridgePersistence({ dryRun }) {
  const platform = bridgePlatform();
  if (platform === 'darwin') {
    return bridgePersistenceLib.installLaunchAgent({ repoRoot: repoRoot(), dryRun: dryRun });
  }
  if (platform === 'linux') {
    const unit = bridgePersistenceLib.installSystemdUnit({ repoRoot: repoRoot(), dryRun: dryRun });
    if (!unit.ok) return unit;
    const user = currentOsUser();
    const linger = bridgePersistenceLib.enableLinger({ user: user, dryRun: dryRun });
    if (linger.ok) {
      return { ok: true, actions: unit.actions.concat(linger.actions), detail: `${unit.detail}; ${linger.detail}` };
    }
    return {
      ok: false,
      partial: true,
      actions: unit.actions.concat(linger.actions),
      detail: `unit installed and RUNNING (${unit.detail}); linger NOT enabled — ${linger.detail}. The bridge will stop at the next logout. Remediation: loginctl enable-linger ${user || '<user>'}`,
    };
  }
  return { ok: false, actions: [], detail: `bridge persistence has no installer for platform '${platform}' — install/enable it manually (see docs/setup)` };
}

function bridgePlatform() {
  return process.env.HIMMELCTL_PLATFORM || process.platform;
}

function bridgeEnable({ dryRun }) {
  let cfg;
  try {
    cfg = lunaConfigLib.inspect();
  } catch (e) {
    return { ok: false, actions: [], detail: `cannot read ~/.himmel/config.json: ${e && e.message ? e.message : e}` };
  }
  const actions = [];
  if (!cfg.doc.bridge.enabled) {
    actions.push('write bridge.enabled=true to ~/.himmel/config.json');
    if (!dryRun) {
      cfg.doc.bridge.enabled = true;
      try {
        lunaConfigLib.save(cfg.doc);
      } catch (e) {
        return { ok: false, actions: [], detail: `could not save ~/.himmel/config.json (${e && e.message ? e.message : e}); persistence was NOT installed` };
      }
    }
  }
  let persistence;
  try {
    persistence = attemptBridgePersistence({ dryRun: dryRun });
  } catch (e) {
    persistence = { ok: false, actions: [], detail: `bridge persistence attempt threw: ${e && e.message ? e.message : e}` };
  }
  const result = { ok: persistence.ok, actions: actions.concat(persistence.actions || []), detail: persistence.detail };
  if (persistence.partial) result.partial = true;
  return result;
}

function removeBridgePersistence({ dryRun }) {
  const platform = bridgePlatform();
  if (platform === 'darwin') return bridgePersistenceLib.uninstallLaunchAgent({ dryRun: dryRun });
  if (platform === 'linux') return bridgePersistenceLib.uninstallSystemdUnit({ dryRun: dryRun });
  return { ok: false, actions: [], detail: `bridge persistence has no installer for platform '${platform}' — nothing for himmelctl to remove` };
}

function bridgeDisable({ dryRun }) {
  let persistence;
  try {
    persistence = removeBridgePersistence({ dryRun: dryRun });
  } catch (e) {
    persistence = { ok: false, actions: [], detail: `bridge persistence removal threw: ${e && e.message ? e.message : e}` };
  }
  if (!persistence.ok) return persistence;
  let cfg;
  try {
    cfg = lunaConfigLib.inspect();
  } catch (e) {
    return { ok: false, actions: persistence.actions || [], detail: `${persistence.detail}; cannot read ~/.himmel/config.json (${e && e.message ? e.message : e}) — bridge.enabled was not cleared` };
  }
  const actions = (persistence.actions || []).slice();
  if (cfg.doc.bridge.enabled) {
    actions.push('write bridge.enabled=false to ~/.himmel/config.json');
    if (!dryRun) {
      cfg.doc.bridge.enabled = false;
      try {
        lunaConfigLib.save(cfg.doc);
      } catch (e) {
        return { ok: false, actions: persistence.actions || [], detail: `${persistence.detail}; could not save ~/.himmel/config.json (${e && e.message ? e.message : e}) — bridge.enabled is still true` };
      }
    }
  }
  return { ok: true, actions, detail: persistence.detail };
}

function cmdBridge(args) {
  const result = args.bridgeVerb === 'disable' ? bridgeDisable({ dryRun: args.dryRun }) : bridgeEnable({ dryRun: args.dryRun });
  console.log(JSON.stringify(result));
  return result.ok ? 0 : 1;
}

function previewLunaSections(answers) {
  try {
    const lunaSupplied = lunaSectionSupplied(answers);
    const bridgeSupplied = bridgeSectionSupplied(answers);
    const luna = answers.luna || {};
    const secretsWalk = answers.secretsWalk || 'skip';
    const bridge = answers.bridge || {};
    let doc;
    let cfg;
    try {
      cfg = lunaConfigLib.inspect();
      doc = cfg.doc;
    } catch (e) {
      console.error(lunaConfigLoadFailureWarning(e));
      return { configLoadFailed: true };
    }
    if (cfg.unknown.length > 0) console.log(`DRY: ${lunaConfigUnknownKeysWarning(cfg.unknown)}`);
    if (cfg.filled.length > 0) {
      console.log(`DRY: ~/.himmel/config.json would be migrated (backed up first): ${cfg.filled.length} missing field(s) filled — ${cfg.filled.map((f) => f.path).join(', ')}`);
    }
    const vaultPath = (answers.vault && answers.vault.mode !== 'none' && answers.vault.path)
      ? expandHome(answers.vault.path)
      : doc.luna.vaultPath;
    if (answers.vault && answers.vault.mode !== 'none' && answers.vault.path) {
      console.log(`DRY: luna.vaultPath -> ${vaultPath} (~/.himmel/config.json)`);
    }
    if (lunaSupplied) {
      console.log(`DRY: luna.phi.declared -> ${Boolean(luna.phiDeclared)} (~/.himmel/config.json)`);
    } else {
      console.log('DRY: profile omits the PHI declaration — luna.phi.declared would be left untouched on disk');
    }
    if (luna.phiVaultPath) {
      const phiVaultAbs = expandHome(luna.phiVaultPath);
      console.log(`DRY: phi-roots -> append ${phiVaultAbs} (${phiRootsPath()})`);
      if (luna.createSalusMarker) {
        console.log(`DRY: .salus marker -> ${path.join(phiVaultAbs, '.salus')} (created only if the vault path exists at apply time)`);
      }
    }
    if (answers.vm !== undefined && applyVmAnswer(JSON.parse(JSON.stringify(doc)), answers.vm)) {
      console.log(`DRY: vm.mode -> ${answers.vm.mode} (~/.himmel/config.json)`);
    }
    const dispositions = adopterProfileLib.resolveCadenceDispositions(answers);
    if (dispositions.pipeline !== undefined) {
      console.log(`DRY: luna.cadence.enabled -> ${dispositions.pipeline === 'armed'} (~/.himmel/config.json)`);
    } else {
      console.log('DRY: no cadence answer this run — luna.cadence.enabled would be left untouched on disk');
    }
    const vmProofRefused = vmProofRefusals(dispositions, doc, answers.vm);
    for (const row of CADENCE_REGISTRY) {
      const disp = dispositions[row.id];
      if (disp === 'armed' && vmProofRefused[row.id]) {
        console.log(`DRY: ${row.id} cadence arm — WOULD BE REFUSED: ${vmProofRefused[row.id].replace(/^himmelctl: REFUSED: /, '')}`);
      } else if (disp === 'armed') {
        try {
          const flags = cadenceArmFlags(row.id, { doc: doc, vaultPath: vaultPath });
          console.log(`DRY: bash ${cadenceScriptPath(row.id)} arm${flags.length ? ` ${flags.join(' ')}` : ''}`);
        } catch (e) {
          console.log(`DRY: ${row.id} cadence arm — WOULD FAIL: ${e.message}`);
        }
      } else if (disp === 'off' && luna.disarmCadence) {
        console.log(`DRY: bash ${cadenceScriptPath(row.id)} disarm`);
      }
    }
    if (secretsWalk === 'run') {
      const { scoped, skipped } = scopeSecretsByFeature(answers);
      console.log(`DRY: secrets walk — would show the instruction card + probe for ${scoped.length} secret(s)`);
      const line = scopedOutLine(skipped);
      if (line) console.log(`DRY:${line}`);
    }
    if (!bridgeSupplied) {
      console.log('DRY: profile carries no bridge section — bridge.* would be left untouched on disk');
    } else if (bridge.enabled) {
      console.log('DRY: bridge config -> enabled=true (~/.himmel/config.json)');
      console.log('DRY: bridge readiness probes (cmd:whisper_ready, cmd:python_interpreter, distinct-tokens) — would run; a failed probe skips arm/enable, never aborts the install');
      if (bridge.installPersistence) {
        const r = attemptBridgePersistence({ dryRun: true });
        for (const a of r.actions) console.log(`DRY: ${a}`);
        console.log('DRY: bridge persistence/arm would run ONLY if the readiness probes above are green at apply time');
      }
    }
  } catch (e) {
    console.error(`himmelctl: WARN: luna/secrets/bridge dry-run preview failed (${e && e.message ? e.message : e}) — preview skipped, this is informational only`);
  }
}

function applyLunaSectionsStep(answers) {
  const lunaSupplied = lunaSectionSupplied(answers);
  const bridgeSupplied = bridgeSectionSupplied(answers);
  const luna = answers.luna || {};
  const secretsWalk = answers.secretsWalk || 'skip';
  const bridge = answers.bridge || {};
  const result = { rc: 0 };

  let doc;
  let cfg;
  try {
    cfg = lunaConfigLib.inspect();
    doc = cfg.doc;
  } catch (e) {
    console.error(lunaConfigLoadFailureWarning(e));
    result.rc = 1;
    result.configLoadFailed = true;
    return result;
  }
  const originalDocJson = JSON.stringify(doc);
  const supplied = new Set();
  if (cfg.unknown.length > 0) console.error(lunaConfigUnknownKeysWarning(cfg.unknown));

  if (answers.vault && answers.vault.mode !== 'none' && answers.vault.path) {
    doc.luna.vaultPath = expandHome(answers.vault.path);
    supplied.add('luna.vaultPath');
  }
  if (lunaSupplied) {
    doc.luna.phi.declared = Boolean(luna.phiDeclared);
    supplied.add('luna.phi.declared');
  } else {
    console.log('himmelctl: profile omits the PHI declaration — luna.phi.declared left untouched on disk');
  }
  if (luna.phiVaultPath) {
    const phiVaultAbs = expandHome(luna.phiVaultPath);
    let merged;
    try {
      merged = mergePhiRoot(phiVaultAbs);
    } catch (e) {
      console.error(`himmelctl: WARN: could not update phi-roots for ${phiVaultAbs}: ${e.message} — PHI root NOT recorded; existing entries left untouched`);
      result.rc = 1;
      merged = null;
    }
    if (merged) {
      console.log(`himmelctl: ${merged.added ? 'added' : 'already present'} ${phiVaultAbs} in ${merged.file}`);
      if (luna.createSalusMarker) {
        if (fs.existsSync(phiVaultAbs)) {
          const markerPath = path.join(phiVaultAbs, '.salus');
          try {
            fs.writeFileSync(markerPath, '', { flag: 'wx' });
            prov(['create', 'file', markerPath, '--pre-absent', '--post-file', markerPath, '--scope', 'user', '--class', 'keep']);
            console.log(`himmelctl: created ${markerPath}`);
          } catch (e) {
            if (e.code === 'EEXIST') {
              console.log(`himmelctl: .salus marker already present at ${markerPath} — left untouched`);
            } else {
              console.error(`himmelctl: WARN: could not create .salus marker at ${phiVaultAbs}: ${e.message}`);
              result.rc = 1;
            }
          }
        } else {
          console.log(`himmelctl: vault path ${phiVaultAbs} does not exist yet — .salus marker NOT created; create it manually once the vault exists (the phi-roots declaration above is recorded regardless)`);
        }
      }
    }
  }
  const dispositions = adopterProfileLib.resolveCadenceDispositions(answers);
  if (dispositions.pipeline !== undefined) {
    doc.luna.cadence.enabled = dispositions.pipeline === 'armed';
    supplied.add('luna.cadence.enabled');
  } else {
    console.log('himmelctl: no cadence answer this run — luna.cadence.enabled left untouched on disk');
  }
  if (bridgeSupplied) {
    doc.bridge.enabled = Boolean(bridge.enabled);
    supplied.add('bridge.enabled');
  } else {
    console.log('himmelctl: profile carries no bridge section — bridge.* left untouched on disk');
  }
  const vmChanged = answers.vm !== undefined && applyVmAnswer(doc, answers.vm);
  if (vmChanged) supplied.add('vm.mode');

  const migrating = cfg.filled.length > 0;
  const docChanged = migrating || JSON.stringify(doc) !== originalDocJson;
  let configSaveOk = true;
  if (!docChanged) {
    console.log('himmelctl: ~/.himmel/config.json unchanged — nothing to write');
  } else {
    try {
      lunaConfigLib.save(doc, { fill: migrating });
      if (migrating) for (const line of lunaConfigMigrationLines(cfg.filled, doc, supplied)) console.log(line);
      console.log('himmelctl: wrote ~/.himmel/config.json (luna.vaultPath'
        + (dispositions.pipeline !== undefined ? ', luna.cadence.enabled' : '')
        + (lunaSupplied ? ', luna.phi.declared' : '')
        + (bridgeSupplied ? ', bridge.*' : '')
        + (vmChanged ? ', vm.*' : '') + ')');
    } catch (e) {
      console.error(`himmelctl: WARN: failed to save ~/.himmel/config.json: ${e.message}`);
      console.error('himmelctl: WARN: skipping luna cadence arm/disarm and bridge persistence install — refusing to mutate machine state that the config document could not record');
      configSaveOk = false;
      result.rc = 1;
    }
  }
  result.configSaveOk = configSaveOk;

  if (configSaveOk) {
    const vmProofRefused = vmProofRefusals(dispositions);
    for (const row of CADENCE_REGISTRY) {
      const disp = dispositions[row.id];
      if (disp === 'armed' && vmProofRefused[row.id]) {
        console.error(vmProofRefused[row.id]);
        result.cadenceResults = result.cadenceResults || {};
        result.cadenceResults[row.id] = { ran: false, rc: 1, argvDisplay: 'refused: vm.mode has no VM proof route' };
        result.rc = 1;
      } else if (disp === 'armed') {
        try {
          const flags = cadenceArmFlags(row.id, { doc: doc, vaultPath: doc.luna.vaultPath });
          const argv = [resolveBash(), cadenceScriptPath(row.id), 'arm'].concat(flags);
          const cmd = { argv: argv };
          const armRc = runSpawn(cmd);
          result.cadenceResults = result.cadenceResults || {};
          result.cadenceResults[row.id] = { ran: true, rc: armRc, alreadyArmed: armRc === 3, argvDisplay: displayCommand(cmd) };
          if (armRc !== 0 && armRc !== 3) result.rc = 1;
        } catch (e) {
          console.error(`himmelctl: WARN: ${row.id} cadence arm failed: ${e.message}`);
          result.cadenceResults = result.cadenceResults || {};
          result.cadenceResults[row.id] = { ran: false, rc: 1, argvDisplay: e.message };
          result.rc = 1;
        }
      } else if (disp === 'off' && luna.disarmCadence) {
        try {
          const argv = [resolveBash(), cadenceScriptPath(row.id), 'disarm'];
          const cmd = { argv: argv };
          const disarmRc = runSpawn(cmd);
          result.cadenceDisarmResults = result.cadenceDisarmResults || {};
          result.cadenceDisarmResults[row.id] = { ran: true, rc: disarmRc, argvDisplay: displayCommand(cmd) };
          if (disarmRc !== 0) result.rc = 1;
        } catch (e) {
          console.error(`himmelctl: WARN: ${row.id} cadence disarm failed: ${e.message}`);
          result.cadenceDisarmResults = result.cadenceDisarmResults || {};
          result.cadenceDisarmResults[row.id] = { ran: false, rc: 1, argvDisplay: e.message };
          result.rc = 1;
        }
      }
    }
  }

  if (secretsWalk === 'run') {
    console.log('');
    console.log('── secrets walk (instruction card + probe; himmelctl never harvests the value) ──');
    result.secretsWalkResults = runSecretsWalk(answers);
  }

  if (bridgeSupplied && bridge.enabled) {
    result.bridgeProbes = runBridgeReadinessProbes();
    if (bridge.installPersistence) {
      if (!configSaveOk) {
        result.bridgePersistence = {
          ok: false,
          skipped: true,
          actions: [],
          detail: 'skipped — the config save above failed; refusing to install persistence for a bridge config that was never recorded (fix the save error, then re-run install)',
        };
      } else if (bridgeProbesHealthy(result.bridgeProbes)) {
        try {
          result.bridgePersistence = attemptBridgePersistence({ dryRun: false });
        } catch (e) {
          result.bridgePersistence = { ok: false, actions: [], detail: `bridge persistence attempt threw: ${e && e.message ? e.message : e}` };
        }
        if (!result.bridgePersistence.ok) result.rc = 1;
      } else {
        result.bridgePersistence = {
          ok: false,
          skipped: true,
          actions: [],
          detail: 'skipped — one or more bridge readiness probes (whisper/python/distinct-tokens) is not green; see the probe rows above. Persistence/arm was NOT attempted (A17: a failed probe blocks arming, never the whole install).',
        };
      }
    }
  }

  return result;
}

async function printContributorProfile(answers, derived, dryRun) {
  if (!answers.devOverlay) return;
  let report;
  try {
    report = await contributorProfileLib.buildReport({
      repoRoot: repoRoot(),
      env: process.env,
      platform: process.platform,
    });
  } catch (e) {
    let detail;
    try {
      detail = `${e?.message ?? String(e)}`;
    } catch (_e) {
      detail = 'unformattable error';
    }
    console.error(`himmelctl: WARN: contributor dev profile unavailable (${detail}) — profile report skipped; install is unaffected`);
    return;
  }
  for (const line of contributorProfileLib.reportLines(report, { dryRun, derived })) {
    console.log(line);
  }
}

function commitOnMainState(answers, dryRun) {
  if ((answers.scope || 'project') !== 'project') return null;
  const target = projectTargetDir();
  if (!fs.existsSync(path.join(target, '.git'))) return null;
  const b = spawnSync('git', ['symbolic-ref', '--short', '-q', 'HEAD'], { cwd: target, encoding: 'utf8' });
  const branch = b.status === 0 ? b.stdout.trim() : '';
  if (branch !== 'main' && branch !== 'master') return null;
  const q = (s) => `'${s.replace(/'/g, `'\\''`)}'`;
  const command = `bash ${q(path.join(repoRoot(), 'scripts', 'adopt.sh'))} --scope project --target ${q(target)} ${optInFlags(answers, { repoRoot: repoRoot(), scope: 'project' }).map((f) => `${f} `).join('')}--commit-install`;
  if (dryRun) return { branch, command, committed: false };
  const st = spawnSync('git', ['status', '--porcelain', '--', '.claude/settings.json', '.gitignore', 'scripts'], { cwd: target, encoding: 'utf8' });
  return { branch, command, committed: st.status === 0 && st.stdout.trim() === '' };
}

function sessionEndHookOnDisk(scope) {
  const shared = settingsPathForScope(scope);
  if (scope === 'user') return adopterProfileLib.sessionEndHookState([shared]);
  return adopterProfileLib.sessionEndHookState(
    [path.join(path.dirname(shared), 'settings.local.json'), shared],
    { inherited: [settingsPathForScope('user')], projectDir: process.cwd() },
  );
}

function gitGateHooksState() {
  const target = process.cwd();
  if (!fs.existsSync(path.join(target, '.git'))) return { applicable: false };
  const r = spawnSync('git', ['rev-parse', '--git-path', 'hooks'], { cwd: target, encoding: 'utf8' });
  if (r.error || r.status !== 0 || !r.stdout) {
    return { applicable: true, verified: false, reason: 'git rev-parse --git-path hooks failed' };
  }
  const hooksDir = path.resolve(target, r.stdout.trim());
  const wanted = ['pre-commit', 'commit-msg', 'pre-push'];
  const missing = wanted.filter((h) => !gitWouldRunHook(path.join(hooksDir, h)));
  return { applicable: true, verified: true, placed: missing.length === 0, missing: missing };
}

function gitWouldRunHook(hookPath) {
  let st;
  try {
    st = fs.statSync(hookPath);
  } catch (_e) {
    return false;
  }
  if (!st.isFile()) return false;
  return (st.mode & 0o111) !== 0;
}

function userSlugState() {
  const script = path.join(repoRoot(), 'scripts', 'setup', 'check-user-slug.sh');
  if (!fs.existsSync(script)) {
    return { applicable: true, verified: false, reason: 'scripts/setup/check-user-slug.sh not found' };
  }
  const r = spawnSync(resolveBash(), [script, '--dotenv-root', repoRoot()], { cwd: repoRoot(), encoding: 'utf8' });
  if (r.error || (r.status !== 0 && r.status !== 3)) {
    const why = r.error ? r.error.message : `exited rc=${r.status}`;
    return { applicable: true, verified: false, reason: `check-user-slug.sh ${why}` };
  }
  return { applicable: true, verified: true, resolved: r.status === 0 };
}

function applyWorkspaceTrust() {
  const target = process.cwd();
  const dir = target;
  const script = path.join(repoRoot(), 'scripts', 'lib', 'ensure-workspace-trust.sh');
  if (!fs.existsSync(script)) {
    return { applied: false, dir: dir, reason: 'scripts/lib/ensure-workspace-trust.sh not found' };
  }
  const trustCfg = process.env.WORKSPACE_TRUST_CONFIG || path.join(process.env.HOME || os.homedir(), '.claude.json');
  let preexisted = false;
  let preKnown = true;
  let parentCreated = true;
  try {
    const cfg = JSON.parse(fs.readFileSync(trustCfg, 'utf8'));
    preexisted = Boolean(cfg && cfg.projects && cfg.projects[dir] && cfg.projects[dir].hasTrustDialogAccepted === true);
    parentCreated = !(cfg && cfg.projects && Object.prototype.hasOwnProperty.call(cfg.projects, dir));
  } catch (e) {
    if (!(e && e.code === 'ENOENT')) preKnown = false;
  }
  const r = spawnSync(resolveBash(), [script, dir], { encoding: 'utf8' });
  if (r.error || r.status !== 0) {
    const why = r.error ? r.error.message : (r.stderr || `exited rc=${r.status}`).trim();
    return { applied: false, dir: dir, reason: why };
  }
  if (preKnown) prov([preexisted ? 'noop' : 'create', 'json-key', trustCfg,
    '--unit', `/projects/${dir.replace(/~/g, '~0').replace(/\//g, '~1')}/hasTrustDialogAccepted`,
    ...(preexisted ? ['--pre-json', 'true'] : ['--pre-absent']), '--post-json', 'true',
    '--scope', 'user', '--class', 'code', '--row', 'workspace-trust', '--field', `preexisted=${preexisted}`,
    '--field', `parent_created=${parentCreated}`]);
  return { applied: true, dir: dir };
}

const connectedHere = (answers, dryRun) => !dryRun && answers.scope !== 'user' && vaultsLib.connectedFolder(projectTargetDir());

async function printAdopterEpilogue(answers, derived, dryRun, pluginResult, vaultScaffolded, lunaResult) {
  const laneProbe = await adopterProfileLib.loadLaneProbe(repoRoot(), process.env);
  const ctx = { repoRoot: repoRoot(), env: process.env, platform: process.platform, laneProbe: laneProbe };
  const rows = adopterProfileLib.probeSelection(answers.lanes || [], ctx);

  console.log('');
  console.log('── delegation lanes (PROBED — himmelctl does not install lane CLIs in v1) ──');
  for (const row of rows) {
    if (!row.selected) {
      const why = row.optIn ? `not selected (opt in with --with-${row.id})` : 'not selected';
      console.log(`  .  ${row.id.padEnd(9)} ${why}`);
    } else if (row.state === 'present' && row.setupState === 'ready') {
      console.log(`  ok ${row.id.padEnd(9)} ready — ${row.detail}; ${row.setupDetail}`);
    } else if (row.state === 'present') {
      const why = row.setupState === 'incomplete' ? `setup INCOMPLETE — ${row.setupDetail}` : 'setup not verified';
      console.log(`  ~  ${row.id.padEnd(9)} binary present — ${row.detail}; ${why}`);
    } else if (row.state === 'disabled') {
      console.log(`  -- ${row.id.padEnd(9)} DISABLED — ${row.detail}`);
    } else if (row.state === 'misconfigured') {
      console.log(`  XX ${row.id.padEnd(9)} MISCONFIGURED — ${row.detail}`);
    } else if (row.state === 'absent') {
      console.log(`  !! ${row.id.padEnd(9)} MISSING — ${row.detail}`);
    } else {
      console.log(`  ?? ${row.id.padEnd(9)} UNKNOWN — ${row.detail}`);
    }
  }

  const alwaysOnSupplied = answers.alwaysOn !== undefined && answers.alwaysOn !== null;
  const hardening = !alwaysOnSupplied
    ? adopterProfileLib.hardeningNotAskedLines()
    : answers.alwaysOn
      ? adopterProfileLib.hardeningChecklistLines(process.platform)
      : adopterProfileLib.hardeningPointerLines();
  for (const line of hardening) console.log(line);

  const lr = lunaResult || {};
  const summary = adopterProfileLib.buildSummary(answers, rows, {
    derived: derived,
    dryRun: Boolean(dryRun),
    pluginFailures: pluginResult ? pluginResult.failed : null,
    vaultScaffolded: vaultScaffolded !== false,
    connectedVault: connectedHere(answers, dryRun),
    pluginTotal: pluginResult ? pluginResult.total : 0,
    vaultPath: answers.vault && answers.vault.path ? expandHome(answers.vault.path) : '',
    handoverPath: answers.handover && answers.handover.path ? expandHome(answers.handover.path) : '',
    cadenceResults: lr.cadenceResults,
    cadenceDisarmResults: lr.cadenceDisarmResults,
    secretsWalkResults: lr.secretsWalkResults,
    bridgeProbes: lr.bridgeProbes,
    bridgePersistence: lr.bridgePersistence,
    configSaveOk: lr.configSaveOk,
    configLoadFailed: lr.configLoadFailed,
    gitHooks: dryRun ? null : gitGateHooksState(),
    userSlug: (dryRun || !answers.devOverlay) ? null : userSlugState(),
    workspaceTrust: !which('claude') ? undefined : dryRun ? null : applyWorkspaceTrust(),
    sessionEndHook: dryRun ? null : sessionEndHookOnDisk(answers.scope),
    commitOnMain: commitOnMainState(answers, dryRun),
  });
  for (const line of adopterProfileLib.summaryLines(summary)) console.log(line);
}

function applyHandoverStep(answers) {
  if (answers.handover && answers.handover.mode === 'external') {
    if (!writeHandoverDir(answers.handover.path)) return false;
    if (answers.handover.register === 'yes') return registerHandoverState(answers.handover.path);
  }
  return true;
}

function lanesAnswerNeverAsked(answers) {
  return answers.lanes === undefined || (answers.lanes.length === 0 && answers.lanesMeaningful !== true);
}

async function preflightLaneProfileStep(answers) {
  if (lanesAnswerNeverAsked(answers)) return true;
  try {
    await adopterProfileLib.preflightProfileLaneAllowlist(repoRoot());
    return true;
  } catch (e) {
    console.error(`himmelctl: lane profile preflight failed: ${e && e.message ? e.message : e}`);
    return false;
  }
}

async function applyLaneProfileStep(answers) {
  const noUndo = () => {};
  if (lanesAnswerNeverAsked(answers)) {
    console.log('lane profile: lanes never answered on this legacy profile — no allowlist written; re-run the installer to select lanes');
    return noUndo;
  }
  try {
    const { file: laneAllowlistFile, scope: laneAllowlistScope } = adopterProfileLib.resolveLaneAllowlistFile(repoRoot());
    const recorded = provBefore(laneAllowlistFile, { scope: laneAllowlistScope, cls: 'keep' });
    const { ids, preservedLegacyGlobal, file, prior, writer } = await adopterProfileLib.persistProfileLaneAllowlist(answers.lanes || [], repoRoot());
    recorded();
    console.log(`lane profile: allowlisted ${ids.length > 0 ? ids.join(', ') : '(none)'}; unselected adopter-profile lanes are suppressed-by-profile`);
    if (preservedLegacyGlobal) console.log('lane profile: preserved legacy global allowlist semantics');
    return () => {
      try {
        adopterProfileLib.restoreProfileLaneAllowlist(file, prior, writer);
        console.error('himmelctl: install did not complete — restored the previous lane profile allowlist');
      } catch (e) {
        console.error(`himmelctl: could not restore the previous lane profile allowlist at ${file}: ${e && e.message ? e.message : e}`);
      }
    };
  } catch (e) {
    console.error(`himmelctl: could not persist the lane profile allowlist: ${e && e.message ? e.message : e}`);
    return null;
  }
}

function offerRetiredPluginRemoval(root = repoRoot(), flags = []) {
  const script = path.join(root, 'scripts', 'machine-setup', 'remove-retired-plugin.sh');
  if (!fs.existsSync(script)) return;
  spawnSync(resolveBash(), [script, ...flags], { stdio: 'inherit' });
}

function placeFastProgram() {
  const root = repoRoot();
  const git = fs.statSync(path.join(root, '.git'), { throwIfNoEntry: false });
  if (!git || !git.isDirectory()) return;
  const r = spawnSync(resolveBash(), ['-p', path.join(root, 'scripts', 'himmel', 'phase-program.sh'), 'fetch'], { stdio: 'ignore' });
  if (r.status === 0) console.log('himmelctl: fetched the fast program for the safety checks into ~/.himmel/phase');
}

function applyPluginStep(answers) {
  if (answers.pluginSet === 'full') offerRetiredPluginRemoval();
  return { rc: 0, failed: [], total: 0 };
}

function vaultPreview({ plan: p, search }) {
  const lines = [];
  if (p.clone) lines.push(`${p.clone} is put in ${p.vault}, with your own git sign-in.`);
  if (p.sessions) lines.push(`session notes of this project go into ${p.folder}.`);
  else lines.push('no session notes are written.');
  if (p.shared) lines.push(p.team ? 'Everybody who has the repository can read them once they are pushed.' : 'The repository is shared, so they stay on this computer.');
  if (p.structure) lines.push(`${p.vault} is made with Himmel's structure: inbox, projects, areas, resources, archive, journal, maps and templates.`);
  else lines.push(`Nothing else in ${p.vault} is changed.`);
  if (p.read.length > 0) lines.push(`Agents in this project may read there: ${p.read.join(', ')}.`);
  if (p.also.length > 0) lines.push(`They may also read the notes of ${p.also.join(', ')}.`);
  if (p.pull) lines.push(`When a session starts, git pull gets the newest notes, only if that needs no merge.`);
  if (p.weekly) lines.push('Once a week, when a session starts, Himmel writes a report of links that lead nowhere and notes nothing links to into its own folder.');
  if (search) lines.push('The local search reads these folders and the session notes, and nothing else. The first time it loads its models, about 3 GB.');
  return `notes vault: ${lines.join(' ')}`;
}

function connectOwnVault(choice, project) {
  const { plan, source, name, search } = choice;
  const r = vaultsLib.connect(project, plan);
  if (r.error) {
    console.error(`himmelctl: ${r.error}.`);
    choice.error = r.error;
    return 1;
  }
  console.log(`himmelctl: connected ${r.folder}. To undo it, in this project: himmelctl vault disconnect`);
  if (search && !vaultsLib.addToSearch(plan, r)) {
    const again = ['himmelctl', 'vault', 'connect', shellQuote(source), ...plan.read.flatMap((f) => ['--read', shellQuote(f)]), ...(plan.team ? ['--team'] : []), ...(plan.pull ? ['--pull'] : []), ...(plan.sessions ? [] : ['--no-sessions']), ...plan.also.flatMap((a) => ['--also', shellQuote(a)]), ...(plan.weekly ? ['--weekly-check'] : []), ...(name ? ['--name', shellQuote(name)] : []), '--with-search'];
    console.error(`himmelctl: the local search does not hold these notes yet. Try again in this project: ${again.join(' ')}`);
    return 1;
  }
  return 0;
}

function planOwnVault(answers, source) {
  const name = answers.vault.folder;
  const plan = vaultsLib.plan(source, { name });
  const refused = answers.scope === 'user' ? 'a vault of your own is connected to one project: install with --scope project' : plan.error;
  if (refused) {
    console.error(`himmelctl: ${refused}.`);
    return null;
  }
  const own = { plan, source, name, search: answers.qmd === true };
  answers.vault = { mode: 'none', path: '' };
  console.log(vaultPreview(own));
  return own;
}

async function runPlan(answers, args) {
  const vaultExisting = Boolean(answers.vault && answers.vault.mode === 'existing');
  let existingVaultPlan = null;
  let ownVault = null;

  if (vaultExisting) {
    process.stdout.write(serialize(answers) + '\n');
    const vaultPath = expandHome(answers.vault.path);
    if (isStampedLunaVault(vaultPath)) {
      existingVaultPlan = deriveExistingVaultPlan(answers);
    } else {
      ownVault = planOwnVault(answers, vaultPath);
      if (!ownVault) return Number(!args.dryRun);
    }
  }

  let vaultScaffolded = true;
  if (answers.vault && answers.vault.mode === 'default-template' && answers.vault.path) {
    const dest = expandHome(answers.vault.path);
    if (fs.existsSync(dest)) {
      if (!isStampedLunaVault(dest)) {
        console.error(`himmelctl: refusing to adopt ${dest} as a luna vault — it already exists and carries no luna-second-brain stamp (.vault-template.json).`);
        console.error('  adopt.sh would SKIP the template copy and silently treat this directory as your vault.');
        console.error('  Move/remove it, pick another --luna-target, or answer vault=existing if it really is a luna vault.');
        return args.dryRun ? 0 : 1;
      }
      vaultScaffolded = false;
      console.log(`note: ${dest} is an existing stamped luna vault — adopt.sh will skip the template copy.`);
    }
  }

  const cmd = deriveCommand(answers);
  if (!vaultExisting) process.stdout.write(serialize(answers) + '\n');
  console.log(`derived: ${displayCommand(cmd)}`);
  if (existingVaultPlan) {
    for (const step of existingVaultPlan.wire) console.log(`derived: ${displayCommand(step)}`);
    console.log(`derived: ${displayCommand(existingVaultPlan.apply)}`);
  }
  const overlayCmd = answers.devOverlay ? deriveOverlayCommand() : null;
  if (overlayCmd) console.log(`derived (dev overlay): ${displayCommand(overlayCmd)}`);

  if (args.dryRun) {
    const dryRunRc = runSpawn({ argv: [...cmd.argv, '--dry-run'] });
    if (dryRunRc !== 0) {
      console.error(`himmelctl: adopt.sh --dry-run exited ${dryRunRc}; preview incomplete`);
      return dryRunRc;
    }
    try { adopterProfileLib.applyBehaviourConfig(answers.behaviourConfig || {}, { envFile: envFilePath(), dryRun: true }); }
    catch (e) { if (!e.recoverable) throw e; console.error(`himmelctl: ${e.message}`); return 1; }
    previewHandoverAndPlugins(answers);
    applyAnchorStep(answers, true);
    const lunaPreview = previewLunaSections(answers);
    previewCommitRules(answers);
    applyHimmelctlPathShim(args);
    await printContributorProfile(answers, overlayCmd ? displayCommand(overlayCmd) : undefined, args.dryRun);
    await printAdopterEpilogue(answers, displayCommand(cmd), args.dryRun, null, vaultScaffolded, lunaPreview);
    return 0;
  }

  if (isInteractive(args)) {
    const ans = await askConfirmSafe('Proceed? [Y/n] ');
    if (/^\s*n/i.test(ans)) {
      console.log('himmelctl: declined; nothing run.');
      args.declined = true;
      return 0;
    }
  }

  provStep = 'preflight';
  if (!await preflightLaneProfileStep(answers)) return 1;
  if (!settingsTargetsWritable(answers)) return 1;

  provOpen(args);
  provStep = 'behaviour-config';
  try { adopterProfileLib.applyBehaviourConfig(answers.behaviourConfig || {}, { envFile: envFilePath() }); }
  catch (e) { if (!e.recoverable) throw e; console.error(`himmelctl: ${e.message}`); return 1; }
  provStep = 'handover';
  if (!applyHandoverStep(answers)) return 1;
  provStep = 'anchor';
  if (!applyAnchorStep(answers, false)) return 1;

  if (answers.vault && answers.vault.mode === 'default-template' && answers.vault.path) {
    const dest = expandHome(answers.vault.path);
    const existsNow = fs.existsSync(dest);
    if (existsNow && !isStampedLunaVault(dest)) {
      console.error(`himmelctl: ${dest} appeared (or changed) since the preflight check and is not a luna vault — aborting before adopt.sh runs.`);
      if (answers.handover && answers.handover.mode === 'external') {
        console.error('  The handover wiring was already applied (applyHandoverStep persisted HANDOVER_DIR to himmel.conf) — review or remove that entry if you re-run with a different vault path.');
      }
      return 1;
    }
    if (existsNow !== !vaultScaffolded) {
      console.log(`note: ${dest} ${existsNow ? 'now exists' : 'no longer exists'} — adopt.sh will ${existsNow ? 'skip' : 'perform'} the template copy.`);
    }
    vaultScaffolded = !existsNow;
  }

  const signals = holdSignalsDuringInstall();
  let undoLaneProfile = () => {};
  let installed = false;
  let shimOk = false;
  const interrupted = async () => {
    await new Promise((resolve) => setTimeout(resolve, 20));
    if (!signals.received()) return false;
    console.error(`himmelctl: install interrupted by ${signals.received()} — restoring the previous lane profile allowlist`);
    return true;
  };
  try {
    provStep = 'lane-profile';
    const undo = await applyLaneProfileStep(answers);
    if (!undo) return 1;
    undoLaneProfile = undo;
    if (await interrupted()) return 130;
    provStep = 'adopt';
    const rc = runSpawn(cmd);
    shimOk = applyHimmelctlPathShim(args);
    ensureBusStateDirs();
    if (rc !== 0) {
      if (shimOk) console.error('himmelctl: install failed (see above), but the himmelctl launcher is on PATH — resolve the error, then run `himmelctl install` again.');
      return rc;
    }
    if (await interrupted()) return 130;
    if (existingVaultPlan) {
      provStep = 'wire';
      for (const step of existingVaultPlan.wire) {
        const wireRc = runSpawn(step);
        if (wireRc !== 0) return wireRc;
      }
      if (await interrupted()) return 130;
      provStep = 'apply';
      const applyRc = runSpawn(existingVaultPlan.apply);
      if (applyRc !== 0) return applyRc;
      if (await interrupted()) return 130;
    }
    const last = [['vault', ownVault, () => connectOwnVault(ownVault, projectTargetDir())], ['overlay', overlayCmd, () => runSpawn(overlayCmd)]];
    for (const [step, , go] of last.filter(([, wanted]) => wanted)) {
      provStep = step;
      const stepRc = go();
      if (stepRc !== 0) return stepRc;
    }
    if (await interrupted()) return 130;
    installed = true;
  } finally {
    if (!installed) undoLaneProfile();
    signals.release();
  }
  if ((answers.scope || 'project') === 'project' && !args.dryRun) recordGivenProject(projectTargetDir());

  const pluginResult = applyPluginStep(answers);
  const lunaResult = applyLunaSectionsStep(answers);
  const commitRulesResult = applyCommitRulesStep(answers);
  placeFastProgram();
  await printContributorProfile(answers, overlayCmd ? displayCommand(overlayCmd) : undefined, args.dryRun);
  await printAdopterEpilogue(answers, displayCommand(cmd), args.dryRun, pluginResult, vaultScaffolded, lunaResult);
  printUninstallFooter();
  const finalRc = pluginResult.rc || lunaResult.rc || commitRulesResult.rc || (shimOk ? 0 : 1);
  if (finalRc !== 0) provStep = pluginResult.rc ? 'plugins' : lunaResult.rc ? 'luna' : commitRulesResult.rc ? 'commit-rules' : 'shim';
  return finalRc;
}

function holdSignalsDuringInstall() {
  const sigs = ['SIGINT', 'SIGTERM', 'SIGHUP'];
  let received = null;
  const hold = (sig) => { if (!received) received = sig; };
  for (const sig of sigs) process.on(sig, hold);
  return {
    release: () => { for (const sig of sigs) process.removeListener(sig, hold); },
    received: () => received,
  };
}

function uiHandoffEnabled() {
  const v = process.env.HIMMELCTL_UI_HANDOFF;
  if (v === '1') return true;
  if (v === '0') return false;
  return Boolean(process.stdout.isTTY);
}

function browserReachable() {
  if (process.env.SSH_CONNECTION || process.env.SSH_TTY) return false;
  return process.platform !== 'linux' || Boolean(process.env.DISPLAY || process.env.WAYLAND_DISPLAY);
}

async function installUiHandoff(answers) {
  const label = 'Finish setup in the UI';
  if (inClaudeSession()) {
    console.log(`${label}: run \`himmelctl ui\` from your own terminal; it prints the Setup link.`);
    return;
  }
  const browser = browserReachable();
  if (browser && uiServiceLib.status().ok) {
    const svc = uiServiceLib.url('setup');
    if (svc.ok) {
      console.log(`${label}: ${svc.lines[0]}`);
      const serverTs = path.join(himmelRoot(), 'scripts', 'config-ui', 'server.ts');
      console.log(`That always-on UI saves a secret after you log in at /login (set the login with \`bun ${serverTs} --set-login <user>\`); \`himmelctl ui\` opens one that needs no login.`);
      return;
    }
  }
  const running = browser ? await uiServiceLib.adhocLink() : null;
  if (running) {
    console.log(`${label}: ${running}`);
    return;
  }
  if (browser && which('bun')) {
    const r = await uiServiceLib.startAdhoc({ repoRoot: repoRoot() });
    if (r.ok) {
      console.log(`${label}: ${r.lines[0]}`);
      console.log('Open it in your browser. It stops after 30 minutes idle; `himmelctl install` prints the same link while it runs.');
      return;
    }
    console.error(`himmelctl: could not start the UI (${r.lines[0]}); entering secrets in the terminal instead.`);
  } else {
    console.log('No browser reachable from here (or bun is missing); entering secrets in the terminal instead. Later, `himmelctl ui` opens the Setup page.');
  }
  if (answers.secretsWalk === 'run') return;
  const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: false });
  try { await collectSecrets(makeAsk(rl), answers); } finally { rl.close(); }
}

function claudeVersionOk() {
  const lib = path.join(__dirname, '..', 'lib', 'claude-version.sh');
  const r = spawnSync(resolveBash(), ['-c', '. "$1" && chain_floor_install_gate "himmelctl install" 0', 'bash', lib], { stdio: 'inherit' });
  return r.status === 0;
}

function t3CodeThere() {
  if (which('t3')) return true;
  if (process.env.T3CODE_HOME) return fs.existsSync(process.env.T3CODE_HOME);
  return fs.existsSync(path.join(os.homedir(), '.t3')) || ['/Applications', path.join(os.homedir(), 'Applications')]
    .filter((dir) => fs.existsSync(dir)).some((dir) => fs.readdirSync(dir).some((name) => /^T3 Code.*\.app$/.test(name)));
}

function stopsHere(args) {
  return !args.dryRun || onlyMacStandIns();
}

async function cmdInstall(args) {
  if (args.withSearch && args.withoutSearch) {
    console.error('himmelctl: --with-search and --without-search exclude each other');
    return 2;
  }
  if (!args.dryRun && which('bash') && !claudeVersionOk()) return 1;
  const existing = existingUserScope();
  let installedBefore = existing && (Boolean(which('jq')) || fs.existsSync(cachePath()));
  try { installedBefore = installedBefore || stateLib.listTargets({ forDir: process.cwd() }).length > 0; } catch (_e) { }
  if (!installedBefore) {
    const absent = [
      [t3CodeThere(), 'T3 Code (https://t3.codes)'],
      [which('git'), `git (${GIT_SOURCE})`],
      [['claude', 'codex', 'agy', 'gemini', 'grok'].some((bin) => which(bin)), 'an agent: Claude Code (https://claude.com/claude-code), Codex (https://developers.openai.com/codex/cli), Gemini (https://antigravity.google/product/antigravity-cli) or Grok (https://docs.x.ai/build/overview)'],
    ].filter(([there]) => !there).map(([, name]) => name);
    const tools = NEW_INSTALL_TOOLS.filter((t) => !which(t));
    if (!which('npm') && !which('bun')) tools.push('npm');
    if (tools.length > 0) absent.push(missingWithLine(tools));
    if (absent.length > 0) {
      console.error(`himmelctl: Himmel needs T3 Code, git, at least one agent and a few programs. Nothing was installed. Install ${absent.join(', and ')}; then open a new terminal and run the same command again.`);
      if (stopsHere(args)) return 1;
    }
  }
  let profileAnswers = null;
  if (args.fromProfile) {
    profileAnswers = loadProfile(args.fromProfile, !args.dryRun);
    if (args.scope) profileAnswers.scope = args.scope;
  } else if (args.scope) {
    profileAnswers = loadProfile(path.join(__dirname, '..', '..', 'docs', 'setup', 'profiles', `adopter-${args.scope}.install-profile.json`), false);
    profileAnswers.lanes = adopterProfileLib.applyOptIns(
      args.lanes !== null ? args.lanes : profileAnswers.lanes,
      { withCodex: args.withCodex },
    );
  }

  if (args.contribute && !contributeCheckoutOk()) {
    console.error(`himmelctl: --contribute requires a himmel checkout — scripts/${contributeOverlayFilename()} not found under ${repoRoot()}`);
    return 1;
  }

  if (!existing) {
    if (args.scope === 'user' || (profileAnswers && profileAnswers.scope === 'user')) {
      console.error(USER_SCOPE_REFUSAL);
      return 2;
    }
    args.defaultScope = null;
  }

  const missing = hardGateCheck();
  runPreflight(profileAnswers);
  if (missing.length > 0) {
    console.error(`ERROR: missing required tools: ${missingWithLine(missing)}`);
    printRemediation();
    if (stopsHere(args)) return 1;
  } else {
    console.log('preflight OK');
  }

  const laneOpts = { lanes: args.lanes, withCodex: args.withCodex };
  let answers;
  let short = false;
  let defaulted = [];
  if (profileAnswers) {
    answers = profileAnswers;
  } else if (shouldPrompt(args)) {
    short = !args.askAll && !fs.existsSync(cachePath()) && !existingUserScope();
    ({ answers, defaulted } = await askQuestions(args.defaultScope, laneOpts, args.contribute, args.dryRun, short));
  } else if (args.dryRun) {
    answers = defaultAnswers(args.defaultScope, laneOpts, args.contribute);
  } else {
    console.error('himmelctl: non-interactive install requires --from-profile <path>');
    console.error('  (or set HIMMELCTL_INTERACTIVE=1 to answer prompts interactively)');
    return 1;
  }
  if (args.withSearch) {
    answers.qmd = true;
  } else if (args.withoutSearch) {
    if (requiresSearch(answers.profile)) {
      console.error('himmelctl: --without-search conflicts with a profile that requires local search');
      return 2;
    }
    answers.qmd = false;
  } else if (!args.fromProfile && answers.qmd === false && fs.existsSync(cachePath())) {
    let prior;
    try {
      prior = JSON.parse(fs.readFileSync(cachePath(), 'utf8'));
    } catch (e) {
      profileError(cachePath(), e instanceof SyntaxError ? 'profile is not valid JSON' : e.message);
    }
    if (!prior || typeof prior !== 'object' || Array.isArray(prior)
        || (prior.qmd !== undefined && typeof prior.qmd !== 'boolean')) {
      profileError(cachePath(), 'cannot determine the previous search choice');
    }
    if (prior.qmd === undefined) delete answers.qmd;
    else answers.qmd = prior.qmd;
  }
  if ((answers.scope || 'project') === 'project' && projectTargetIsHimmelCheckout()) {
    console.error(`himmelctl: --scope project is not valid inside the himmel checkout (${displayPath(projectTargetDir())})`);
    console.error('  its .claude/settings.json is the SOURCE this installer generates from, never a target.');
    const setupCmd = displayCommand(deriveOverlayCommand());
    const binCmd = shellQuote(displayPath(path.join(repoRoot(), 'scripts', 'himmelctl', 'bin.js')));
    console.error(existing
      ? `  use: ${setupCmd}   (contributor gates), then: node ${binCmd} install --scope user`
      : `  go to your own project first: cd <your-project>, then: node ${binCmd} install --scope project`);
    return 1;
  }

  if (!args.dryRun) {
    const isNewAdopter = !fs.existsSync(cachePath());
    if (answers.channel === undefined) {
      if (isNewAdopter) {
        answers.channel = 'pre';
      } else {
        try {
          const prior = JSON.parse(fs.readFileSync(cachePath(), 'utf8'));
          if (['stable', 'pre'].includes(prior.channel)) answers.channel = prior.channel;
        } catch {
        }
      }
    }
    provOpen(args);
  }

  if (answers.devOverlay && !contributeCheckoutOk()) {
    console.error(`himmelctl: --contribute requires a himmel checkout — scripts/${contributeOverlayFilename()} not found under ${repoRoot()}`);
    return 1;
  }

  const rc = await runPlan(answers, args);
  if (rc === 0 && !args.dryRun && !args.declined) writeCache(answers);
  if (rc === 0 && !args.dryRun && !short && shouldPrompt(args)) {
    await offerSaveProfile(answers);
  }
  if (rc === 0 && !args.dryRun && !args.declined && uiHandoffEnabled()) {
    try {
      await installUiHandoff(answers);
    } catch (e) {
      console.error(`himmelctl: WARN: UI handoff failed (${e && e.message ? e.message : e}); the install is unaffected. Run \`himmelctl ui\` to open the Setup page.`);
    }
  }
  if (rc === 0 && !args.declined && defaulted.length > 0) {
    const bin = shellQuote(displayPath(path.join(repoRoot(), 'scripts', 'himmelctl', 'bin.js')));
    console.log(`himmelctl: not asked, left at the default (${defaulted.length}): ${defaulted.join(', ')}`);
    console.log(`  to be asked all of them: node ${bin} install --ask-all`);
  }
  if (rc === 0 && !args.declined && !args.withoutSearch && answers.qmd === false) {
    console.log('himmelctl: local search is not set up. It downloads about 3 GB and keeps a small server running.');
    console.log('  to add it: run the same install command again with --with-search');
  }
  return rc;
}

async function cmdInstallAndLook(args) {
  const rc = await cmdInstall(args);
  if (rc === 0 && !args.dryRun && !args.declined && JSON.parse(fs.readFileSync(cachePath(), 'utf8')).scope !== 'user') {
    const main = require('./lib/main-branch.js').look(process.cwd());
    if (main && main.notice) console.log(`himmelctl: ${main.notice}`);
  }
  return rc;
}

function partitionOffboard(manifest) {
  const unwireItems = [];
  const adviseItems = [];
  const keepItems = [];
  for (const item of manifest.items) {
    const offboard = item.offboard || 'unwire';
    if (offboard === 'advise') adviseItems.push(item);
    else if (offboard === 'keep') keepItems.push(item);
    else unwireItems.push(item);
  }
  return { unwireItems, adviseItems, keepItems };
}

function qmdOffboardLocation() {
  let resolved;
  try {
    const file = process.env.HIMMEL_UNINSTALL_MANIFEST
      || path.join(repoRoot(), 'scripts', 'install', 'uninstall-manifest.tsv');
    const row = fs.readFileSync(file, 'utf8').split(/\r?\n/)
      .find((line) => line && !line.startsWith('#') && line.split('\t')[2] === 'qmd');
    if (!row) return null;
    resolved = expandHome(row.split('\t')[5].replace('{HOME}', '~'));
  } catch (e) {
    return null;
  }
  let top;
  try {
    top = fs.lstatSync(resolved);
  } catch (e) {
    return { path: resolved, size: e.code === 'ENOENT' ? 'absent' : 'size unknown' };
  }
  const QMD_WALK_ENTRY_BOUND = 5000;
  let entriesVisited = 0;
  const walk = (p, st) => {
    if (st.isSymbolicLink()) return 0;
    if (st.isFile()) return st.size;
    if (!st.isDirectory()) return 0;
    let total = 0;
    const dir = fs.opendirSync(p);
    try {
      let entry;
      while ((entry = dir.readSync()) !== null) {
        if (++entriesVisited > QMD_WALK_ENTRY_BOUND) throw new Error('qmd size walk exceeded entry bound');
        const child = path.join(p, entry.name);
        total += walk(child, fs.lstatSync(child));
      }
    } finally {
      dir.closeSync();
    }
    return total;
  };
  try {
    const bytes = walk(resolved, top);
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    let n = bytes, u = 0;
    while (n >= 1024 && u < units.length - 1) { n /= 1024; u++; }
    return { path: resolved, size: `${u === 0 ? n : n.toFixed(1)} ${units[u]}` };
  } catch (e) {
    return { path: resolved, size: 'size unknown' };
  }
}

function printOffboardPlan(unwireItems, adviseItems, keepItems) {
  const hasQmdTool = [...unwireItems, ...adviseItems, ...keepItems].some((i) => i.id === 'qmd-binary');
  const qmdLoc = hasQmdTool ? qmdOffboardLocation() : null;
  const qmdTool = `qmd-binary${qmdLoc ? ` (${qmdLoc.path}, ${qmdLoc.size})` : ''} [stays, unless --purge-state asks and you say yes]`;
  const withLoc = (id) => (id === 'qmd-binary' ? qmdTool : id);
  console.log(`himmel-owned wiring & repo-local artifacts (${unwireItems.length}) — uninstall.sh removes himmel's machine-level wiring (settings.json hooks/statusline, working-principles rule-file blocks, hud config, scheduled jobs, plugins, git hooks, telegram bridge); artifacts in this list that live in the himmel clone go away when the clone is deleted, but what adopt copied into a project-scope adopter's own repo (scripts/) and Claude's workspace-trust entry STAY until you remove them — uninstall.sh lists them under "NOT touched": ${unwireItems.map((i) => withLoc(i.id)).join(', ')}`);
  console.log("Shared tools himmel installed or requires (NOT removed — remove any you don't use elsewhere):");
  console.log(`  ${adviseItems.map((i) => withLoc(i.id)).join(', ')}`);
  console.log(`left untouched (your data): ${keepItems.map((i) => withLoc(i.id)).join(', ')}`);
}

function checkUninstallCompleteness(unwireItems) {
  const convergeable = unwireItems.filter((item) => item.unwire && !NO_STATE_PROBE_ITEMS.has(item.id));
  const root = repoRoot();
  const isHimmelOwnCheckout = sameFsEntry(primaryCheckoutRoot(root), primaryCheckoutRoot(himmelRoot()));
  const residue = [];
  for (const item of convergeable) {
    const scopes = item.scopes && item.scopes.length > 0 ? item.scopes : ['user'];
    for (const scope of scopes) {
      if (scope === 'project' && isHimmelOwnCheckout) continue;
      const ctx = { repoRoot: root, targetPath: root, scope, env: process.env, scopeFileOnly: true, ignoreProjectLayer: true };
      try {
        const probe = probesLib.runProbe(item, ctx);
        if (probe.actual !== 'absent') residue.push(`${item.id} (${probe.actual}, ${scope})`);
      } catch (e) {
        console.error(`himmelctl: WARN: completeness probe for ${item.id} (${scope}) errored (${e.message}) — skipping`);
      }
    }
  }
  if (residue.length > 0) {
    console.error(`himmelctl: WARN: ${residue.length} himmel-owned item(s) still present after uninstall: ${residue.join(', ')}`);
  }
}

function uninstallManifestClasses(ids) {
  try {
    const file = process.env.HIMMEL_UNINSTALL_MANIFEST
      || path.join(repoRoot(), 'scripts', 'install', 'uninstall-manifest.tsv');
    const classes = {};
    for (const line of fs.readFileSync(file, 'utf8').split(/\r?\n/)) {
      if (!line || line.startsWith('#')) continue;
      const cols = line.split('\t');
      if (ids.includes(cols[0])) classes[cols[0]] = cols[1];
    }
    return ids.every((id) => classes[id]) ? classes : null;
  } catch (e) {
    return null;
  }
}

function operatorStateBanner(purgeState) {
  const shipped = purgeState
    ? '  --purge-state: operator state (telegram pairing, bridge state) is REMOVED too.'
    : '  operator state (telegram pairing, bridge state) is KEPT — pass --purge-state to remove it.';
  const rows = [['telegram-channel', 'telegram pairing'], ['telegram-bridge', 'bridge state']];
  const classes = uninstallManifestClasses(rows.map((r) => r[0]));
  if (!classes) return ['  operator state (telegram pairing, bridge state): see the plan uninstall.sh prints next (uninstall manifest unreadable).'];
  if (rows.every((r) => classes[r[0]] === 'state')) return [shipped];
  return ['  operator state, per manifest class:', ...rows.map(([id, label]) => {
    const cls = classes[id];
    const verdict = cls === 'code' ? 'REMOVED (manifest class code)'
      : cls !== 'state' ? `KEPT (manifest class ${cls})`
        : purgeState ? 'REMOVED (--purge-state)' : 'KEPT (manifest class state; --purge-state removes it)';
    return `    ${label} (${id}): ${verdict}`;
  })];
}

async function cmdUninstallProject(args) {
  if (args.scope !== 'project' || args.purgeState) {
    console.error('himmelctl: uninstall takes --scope project alone; without --scope it takes himmel off this computer.');
    return 2;
  }
  if (projectTargetIsHimmelCheckout()) {
    console.error('himmelctl: this is the himmel checkout, not a project: go to the project first (cd <your-project>).');
    return 2;
  }
  const dir = projectTargetDir();
  const header = () => {
    console.log(`himmelctl: this takes himmel out of one project: ${dir}`);
    console.log('  Your other projects and himmel itself stay. Your own files and settings stay.');
  };
  const afterRun = (rc) => {
    if (rc !== 0) return;
    const left = stateLib.forgetProject(dir);
    if (left.length === 0) spawnSync(resolveBash(), [cadenceScriptPath('t3-notes'), 'disarm'], { stdio: 'inherit' });
    console.log(left.length > 0
      ? `himmelctl: himmel is out of ${dir}. It is still in: ${left.join(', ')}`
      : `himmelctl: himmel is out of ${dir}, and no other project is on its list. To take it off this computer too: himmelctl uninstall`);
    console.log('  Commit the result in this project.');
  };
  return uninstallWrapperLib.runUninstallWrapper(args, { bashPath: resolveBash(), repoRoot: repoRoot(), header, afterRun });
}

async function cmdUninstall(args) {
  if (args.scope) return cmdUninstallProject(args);
  let offboard = null;
  const header = (purgeState) => {
    console.log('himmelctl: this will offboard himmel from this machine —');
    console.log('  plugins, scheduled jobs, git hooks, and settings.json wiring.');
    for (const line of operatorStateBanner(purgeState)) console.log(line);
    try {
      const manifest = loadManifest();
      offboard = partitionOffboard(manifest);
      printOffboardPlan(offboard.unwireItems, offboard.adviseItems, offboard.keepItems);
    } catch (e) {
      console.error(`himmelctl: WARN: could not read manifest.json (${e.message}) — skipping offboard plan/completeness check`);
    }
  };
  const afterRun = () => {
    if (offboard) checkUninstallCompleteness(offboard.unwireItems);
  };
  return uninstallWrapperLib.runUninstallWrapper(args, { bashPath: resolveBash(), repoRoot: repoRoot(), header, afterRun });
}

function pathContainsDir(dir) {
  const raw = process.env.PATH || '';
  const key = (p) => path.resolve(String(p).replace(/^"|"$/g, ''));
  const wanted = key(dir);
  return raw.split(path.delimiter).some((entry) => entry && key(entry) === wanted);
}

function printHimmelctlPathInstruction(binDir) {
  if (pathContainsDir(binDir)) return;
  const quoted = `'${binDir.replace(/'/g, "'\\''")}'`;
  console.log(`himmelctl: ${binDir} is not on PATH; add this line to your shell profile, then open a new shell: export PATH=${quoted}:"$PATH"`);
}

function sameFsEntry(a, b) {
  try {
    const sa = fs.statSync(a, { bigint: true });
    const sb = fs.statSync(b, { bigint: true });
    const ino = BigInt(sa.ino);
    return ino !== 0n && BigInt(sa.dev) === BigInt(sb.dev) && ino === BigInt(sb.ino);
  } catch (_e) {
    return false;
  }
}

function ensureBusStateDirs() {
  const xdg = process.env.XDG_STATE_HOME;
  const stateHome = xdg && path.isAbsolute(xdg) ? xdg : path.join(os.homedir(), '.local', 'state');
  try { fs.mkdirSync(path.dirname(stateHome), { recursive: true }); } catch (_e) { return; }
  for (const dir of [stateHome, path.join(stateHome, 'himmel')]) {
    if (fs.existsSync(dir)) continue;
    try {
      fs.mkdirSync(dir, { mode: 0o700 });
      fs.chmodSync(dir, 0o700);
    } catch (_e) {
      return;
    }
  }
}

function applyHimmelctlPathShim(args) {
  const binDir = launcherLib.himmelctlBinDir();
  const repoRootPath = primaryCheckoutRoot(repoRoot());
  const target = path.join(repoRootPath, 'scripts', 'himmelctl', 'bin.js');
  const fallback = path.join(standaloneBundleLib.bundleDir(), 'standalone.js');
  if (args.dryRun) {
    console.log(`DRY: himmelctl launcher -> ${target} (would write to ${binDir})`);
    console.log(`DRY: standalone uninstaller -> ${standaloneBundleLib.bundleDir()}`);
    prov(['create', 'shim', path.join(binDir, 'himmelctl'), '--scope', 'user', '--class', 'code', '--dry-run']);
    printHimmelctlPathInstruction(binDir);
    return true;
  }

  standaloneBundleLib.writeStandaloneBundle(repoRootPath);

  try {
    fs.mkdirSync(binDir, { recursive: true });
    const jsBody = `'use strict';\n// ${launcherLib.SHIM_MARKER}\nconst fs = require('fs');\nconst t = ${JSON.stringify(target)};\nconst f = ${JSON.stringify(fallback)};\nconst e = fs.existsSync(t) ? t : fs.existsSync(f) ? f : t;\nconst { status } = require('child_process').spawnSync(process.execPath, [e, ...process.argv.slice(2)], { stdio: 'inherit' });\nprocess.exit(status === null ? 1 : status);\n`;
    if (!launcherLib.writeMarkedLauncher(path.join(binDir, 'himmelctl.js'), jsBody)) return false;
    const launcher = path.join(binDir, 'himmelctl');
    const shBody = `#!/usr/bin/env sh\n# ${launcherLib.SHIM_MARKER}\nexec node "$(dirname "$0")/himmelctl.js" "$@"\n`;
    if (!launcherLib.writeMarkedLauncher(launcher, shBody, 0o755)) return false;
    launcherLib.writeMarkedLauncher(path.join(binDir, 'himmel'), shBody, 0o755);
    const secrets = path.join(repoRootPath, 'scripts', 'lib', 'himmel-secrets').replace(/'/g, "'\\''");
    launcherLib.writeMarkedLauncher(path.join(binDir, 'himmel-secrets'), `#!/usr/bin/env sh\n# ${launcherLib.SHIM_MARKER}\nexec bash '${secrets}' "$@"\n`, 0o755);
  } catch (e) {
    console.error(`himmelctl: failed to write PATH launcher in ${binDir}: ${e.message}`);
    return false;
  }

  console.log(`himmelctl: launcher -> ${target} (written to ${binDir})`);
  printHimmelctlPathInstruction(binDir);
  return true;
}

function deriveUpdateCommand(args) {
  const script = path.join(repoRoot(), 'scripts', 'himmel-update.sh');
  const flags = [];
  if (args && args.verbose) flags.push('-vvv');
  if (args && args.noColor) flags.push('--no-color');
  if (args && args.noSudo) flags.push('--no-sudo');
  return { argv: [resolveBash(), script, ...flags] };
}

async function cmdUpdate(args) {
  const layout = tarballUpdateLib.versionedLayout(repoRoot());
  if (layout) return cmdUpdateVersioned(args, layout);
  const cmd = deriveUpdateCommand(args);
  console.log(`derived: ${displayCommand(cmd)}`);
  if (args.dryRun) {
    applyHimmelctlPathShim(args);
    return 0;
  }
  provOpen(args);
  provStep = 'update';
  const rc = runSpawn(cmd);
  if (rc !== 0) return rc;
  if (!applyHimmelctlPathShim(args)) {
    console.error('himmelctl: WARN: update succeeded, but the PATH launcher could not be written (see above); the update is complete — the launcher is best-effort');
  }
  return 0;
}

async function cmdUpdateVersioned(args, layout) {
  console.log(`derived: versioned tarball update of ${layout.base} (current -> ${path.basename(layout.dir)}): release lookup, download, sha256 verify, extract into a new version dir, swap current`);
  if (args.dryRun) {
    applyHimmelctlPathShim(args);
    return 0;
  }
  provOpen(args);
  provStep = 'update';
  const rc = tarballUpdateLib.updateVersioned(layout, {
    bash: resolveBash(),
    releaseCheck: path.join(repoRoot(), 'scripts', 'lib', 'release-check.sh'),
    log: (m) => console.log(m),
    err: (m) => console.error(m),
  });
  if (rc !== 0) return rc;
  const hookRotator = path.join(layout.current, 'scripts', 'observability', 'hook-log-rotate.mjs');
  if (fs.existsSync(hookRotator)) {
    let projects = [];
    try { projects = stateLib.listTargets().map((r) => r.path).filter(Boolean); } catch (_e) { }
    const rot = spawnSync(process.execPath, [hookRotator, layout.current, ...projects], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
    if (rot.error || rot.status !== 0) {
      const msg = (rot.stderr || rot.error?.message || `exit ${rot.status}`).split('\n')[0];
      console.error(`himmelctl: WARN: hook log rotation failed (non-fatal): ${msg}`);
    }
  }
  offerRetiredPluginRemoval(layout.current, ['--obsidian-only']);
  if (!applyHimmelctlPathShim(args)) {
    console.error('himmelctl: WARN: update succeeded, but the PATH launcher could not be written (see above); the update is complete — the launcher is best-effort');
  }
  return 0;
}

function cmdProfile(argvRest) {
  const script = path.join(repoRoot(), 'scripts', 'machine-setup', 'plugin-profile.sh');
  return runSpawn({ argv: [resolveBash(), script, ...argvRest] });
}

function loadManifest() {
  return JSON.parse(fs.readFileSync(path.join(repoRoot(), 'scripts', 'install', 'manifest.json'), 'utf8'));
}

async function cmdStatus(args) {
  const manifest = loadManifest();

  const profilePath = cachePath();
  if (!fs.existsSync(profilePath)) {
    console.error('himmelctl: no himmelctl install profile found — run himmelctl install first');
    return 2;
  }
  const cachedAnswers = loadProfile(profilePath);
  const legacyUserSettings = usesLegacyUserSettings(cachedAnswers);

  if (args.items) {
    const known = new Set(manifest.items.map((i) => i.id));
    for (const id of args.items) {
      if (!known.has(id)) {
        console.error(`himmelctl: unknown --items id: ${id}`);
        return 2;
      }
    }
  }

  const scope = cachedAnswers.scope;
  const baseTargetPath = scope === 'user' ? repoRoot() : path.resolve(process.cwd());

  const here = path.resolve(process.cwd());
  const givenHere = stateLib.listTargets({ forDir: here }).length > 0;
  const fromClone = scope === 'project' && !legacyUserSettings && !cachedAnswers.devOverlay && !givenHere && projectTargetIsHimmelCheckout();
  const installs = fromClone ? stateLib.listTargets() : [];
  const emptyClone = fromClone && !args.items && !stateLib.load().targets[stateLib.targetKeyForScope(scope, here)];

  const report = installs.length > 0 || emptyClone
    ? statusReportLib.installedProjectsReport({ manifest, answers: cachedAnswers, itemIds: args.items, projects: installs })
    : statusReportLib.statusReport({ manifest, scope, targetPath: baseTargetPath, answers: cachedAnswers, itemIds: args.items, legacyUserSettings });
  report.givenScope = givenHere;

  if (args.json) {
    process.stdout.write(JSON.stringify(report) + '\n');
    return 0;
  }

  const groupOrder = { red: 0, degraded: 1, green: 2, 'n/a': 3 };
  const printed = report.items.slice().sort((a, b) => {
    const byGroup = groupOrder[a.severity] - groupOrder[b.severity];
    return byGroup !== 0 ? byGroup : (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);
  });
  for (const r of printed) console.log(`${r.severity}  ${r.id}  ${r.project ? `${r.project}: ` : ''}${r.detail}`);
  for (const gone of report.gone || []) console.log(`not checked: the recorded project ${gone} is gone`);
  if (!report.givenScope) console.log(`not a given scope: ${here}`);
  const notSetUp = report.items.filter((r) => r.desired === true && r.severity === 'n/a').length;
  console.log(`${report.summary.red} red, ${report.summary.degraded} degraded, ${report.summary.green} green, ${report.summary.na} n/a${notSetUp > 0 ? ` (${notSetUp} of them desired but not set up: see the n/a rows above)` : ''}`);
  printOrphanedBundleInfo();
  return 0;
}

function cmdReport(args) {
  if (!args.json) {
    console.error('himmelctl: report requires --json');
    return 2;
  }
  const configFeed = require('./lib/config-feed.js');
  const manifest = loadManifest();
  const profilePath = cachePath();
  const answers = fs.existsSync(profilePath) ? loadProfile(profilePath) : null;
  const scope = answers ? answers.scope : 'user';
  const targetPath = scope === 'user' ? repoRoot() : path.resolve(process.cwd());
  const feed = configFeed.buildFeed({ manifest, scope, targetPath, answers, items: args.items, deep: args.deep === true });
  process.stdout.write(JSON.stringify(feed) + '\n');
  return 0;
}

function latestSessionId(projects) {
  let best = null, bestMs = -1;
  let slugs = [];
  try { slugs = fs.readdirSync(projects, { withFileTypes: true }).filter((d) => d.isDirectory()); } catch { return null; }
  for (const slug of slugs) {
    let names = [];
    try { names = fs.readdirSync(path.join(projects, slug.name)); } catch { continue; }
    for (const name of names) {
      const id = name.slice(0, -'.jsonl'.length);
      if (!name.endsWith('.jsonl') || !AGUI_RUN_ID.test(id)) continue;
      let st;
      try { st = fs.statSync(path.join(projects, slug.name, name)); } catch { continue; }
      if (st.isFile() && st.mtimeMs > bestMs) { best = id; bestMs = st.mtimeMs; }
    }
  }
  return best;
}

const GIVEN_ITEM_IDS = ['wiring-pretooluse', 'wiring-statusline', 'claude-plugins-pluginSet', 'himmel-ops-plugin', 'pre-commit-hooks'];

function recordGivenProject(dir) {
  let manifest;
  try {
    manifest = loadManifest();
  } catch (e) {
    console.error(`himmelctl: WARN: not listed as a given project: cannot read the manifest (${e.message})`);
    return;
  }
  const items = [];
  for (const id of GIVEN_ITEM_IDS) {
    const item = manifest.items.find((i) => i.id === id);
    if (!item) continue;
    if (item.install?.type === 'plugins' && which('claude')) {
      items.push(id);
      continue;
    }
    try {
      const probe = probesLib.runProbe(item, { repoRoot: repoRoot(), targetPath: dir, scope: 'project', env: process.env, scopeFileOnly: true });
      if (probe.actual !== 'absent') items.push(id);
    } catch (e) {
      console.error(`himmelctl: WARN: given-list probe for ${id} errored (${e.message}); not recorded`);
    }
  }
  let r;
  try {
    r = stateLib.addTarget(dir, { items });
  } catch (e) {
    r = { ok: false, error: e.message };
  }
  if (r.ok) {
    console.log(`himmelctl: listed ${r.key} as a given project (${items.join(', ') || 'no items'})`);
  } else {
    console.error(`himmelctl: WARN: not listed as a given project: ${r.error}`);
  }
}

const REPO_CONTENT_ITEMS = new Set(['pre-commit-hooks', 'claude-plugins-pluginSet', 'himmel-ops-plugin']);
const STATION_LEVEL_ITEMS = new Set(['graphify-mcp']);
const NO_STATE_PROBE_ITEMS = new Set(['station-env-keys']);

function runScript(rel, scriptArgs) {
  return installEngineLib.runUnwire({ cmd: 'bash', args: [path.join(repoRoot(), 'scripts', 'lib', rel), ...scriptArgs] });
}

function cmdProjectsRemove(args) {
  if (inClaudeSession()) {
    console.error('himmelctl: projects remove is operator-only; refused inside a Claude session (CLAUDECODE / CLAUDE_CODE_* is set). Run it from your own terminal.');
    return 2;
  }
  if (!args.projectsPath) {
    console.error('himmelctl: usage: himmelctl projects remove <path>');
    return 2;
  }
  const dir = path.resolve(args.projectsPath);
  const entry = stateLib.listTargets({ forDir: dir })[0] || null;
  if (!fs.existsSync(dir)) {
    if (!entry) {
      console.error(`himmelctl: not a given project: ${dir}`);
      return 1;
    }
    const gone = stateLib.removeTarget(dir);
    if (!gone.ok) { console.error(`himmelctl: ${gone.error}`); return 1; }
    console.log(`himmelctl: ${dir} no longer exists; dropped it from the given projects.`);
    return 0;
  }
  const primary = entry ? entry.path : fs.realpathSync(primaryCheckoutRoot(dir));
  const recorded = entry ? entry.items : null;
  const byId = new Map(loadManifest().items.map((it) => [it.id, it]));
  const blocked = (recorded || []).filter((id) => {
    if (REPO_CONTENT_ITEMS.has(id) || STATION_LEVEL_ITEMS.has(id)) return false;
    const item = byId.get(id);
    return !(item && installEngineLib.unwireRunnable(item.unwire));
  });
  if (blocked.length > 0) {
    console.error(`himmelctl: cannot remove ${primary}: the following recorded item(s) are not repo content and have no runnable unwire, so removing would leave them wired:`);
    for (const id of blocked) console.error(`  - ${id}`);
    console.error('Handle each manually, then re-run. Nothing was changed.');
    return 3;
  }
  for (const p of [path.join(primary, '.claude'), path.join(primary, '.claude', 'settings.json')]) {
    if (fs.lstatSync(p, { throwIfNoEntry: false })?.isSymbolicLink()) {
      console.error(`himmelctl: ${p} is a symlink; nothing is written through it. Nothing was changed.`);
      return 1;
    }
  }
  try {
    repoFactsLib.defaultBranchRef(primary);
  } catch (e) {
    console.error(`himmelctl: WARN: ${e.message}`);
  }
  let found;
  try {
    found = installEngineLib.runUnwire({
      repoRoot: repoRoot(), itemIds: recorded, projectPath: primary, warn: (m) => console.error(`himmelctl: WARN: ${m}`),
    }, { list: true });
  } catch (e) {
    console.error(`himmelctl: cannot read what is wired in ${primary}: ${e.message}`);
    return 1;
  }
  if (!entry && !found.some((r) => r.station)) {
    console.error(`himmelctl: not a given project, and it carries no station items: ${primary}`);
    return 1;
  }
  const shared = path.join(primary, '.claude', 'settings.json');
  const inShared = (kind) => found.filter((r) => r.where === shared && r.kind === kind);
  const wired = (id) => found.some((r) => r.item === id && r.where.startsWith(primary + path.sep));
  const unwired = [];
  const skipped = [];
  const hookRows = inShared('hook').filter((r) => recorded || r.station);
  const chainRows = hookRows.filter((r) => r.key !== 'end-session-wiki');
  if (chainRows.length > 0) {
    if (!runScript('unwire-pretooluse-hooks.sh', [shared, '0', '--chain']).ok) {
      console.error(`himmelctl: unwiring the hook chain in ${shared} failed; nothing else was changed.`);
      return 1;
    }
    unwired.push('wiring-pretooluse (the hook chain in the shared file)');
  } else if (recorded && recorded.includes('wiring-pretooluse') && !wired('wiring-pretooluse')) {
    skipped.push('wiring-pretooluse');
  }
  if (hookRows.some((r) => r.key === 'end-session-wiki')) {
    if (!runScript('unwire-pretooluse-hooks.sh', ['--sessionend', shared]).ok) {
      console.error(`himmelctl: unwiring the SessionEnd hook in ${shared} failed; the project stays listed (the hook chain may already be unwired; re-run to retry).`);
      return 1;
    }
    unwired.push('wiring-pretooluse (the SessionEnd hook in the shared file)');
  }
  if (inShared('statusLine').length > 0) {
    if (!runScript('unwire-statusline.sh', [shared]).ok) {
      console.error(`himmelctl: unwiring the statusLine in ${shared} failed; the project stays listed (the hook chain may already be unwired; re-run to retry).`);
      return 1;
    }
    unwired.push('wiring-statusline (the statusLine in the shared file)');
  } else if (recorded && recorded.includes('wiring-statusline') && !wired('wiring-statusline')) {
    skipped.push('wiring-statusline');
  }
  if (!runScript('seed-worktree-local.sh', ['--strip', primary]).ok) {
    console.error(`himmelctl: stripping ${primary}/.claude/settings.local.json failed; the project stays listed.`);
    return 1;
  }
  let trees = [];
  try {
    trees = repoFactsLib.worktrees(primary).filter((w) => w !== primary);
  } catch (_e) {
    console.error(`himmelctl: WARN: cannot list the worktrees of ${primary}; their local files were not stripped`);
  }
  const notStripped = [];
  for (const wt of trees) {
    if (!runScript('seed-worktree-local.sh', ['--strip', wt]).ok) {
      notStripped.push(wt);
      console.error(`himmelctl: WARN: could not strip ${wt}/.claude/settings.local.json`);
    }
  }
  if (entry) {
    const dropped = stateLib.removeTarget(primary);
    if (!dropped.ok) { console.error(`himmelctl: ${dropped.error}`); return 1; }
  }
  console.log(`himmelctl: removed ${primary}${entry ? ' from the given projects' : ' (it was not listed)'}.`);
  for (const u of unwired) console.log(`  unwired: ${u}`);
  const stripped = trees.length - notStripped.length;
  console.log(`  stripped the local file of ${primary}${stripped ? ` and ${stripped} worktree(s)` : ''}; permission grants kept.`);
  for (const wt of notStripped) console.log(`  NOT stripped: ${wt} (strip it by hand: bash scripts/lib/seed-worktree-local.sh --strip ${wt})`);
  for (const r of found.filter((x) => x.kind === 'env' && x.where === shared)) {
    console.log(`  left in the shared file: env.${r.key}; clearing it needs that repo's PR.`);
  }
  for (const id of skipped) console.log(`  skipped: ${id} is recorded but not wired in ${primary}.`);
  for (const id of (recorded || []).filter((x) => REPO_CONTENT_ITEMS.has(x) || STATION_LEVEL_ITEMS.has(x))) {
    console.log(`  left in place: ${id}${STATION_LEVEL_ITEMS.has(id) ? ' (a station-level on-demand registration, not a project file)' : ' (repo content)'}`);
  }
  const tracked = spawnSync('git', ['-C', primary, 'ls-files', '--', '.claude/commands'], { encoding: 'utf8' });
  const files = tracked.status === 0 ? tracked.stdout.split('\n').filter(Boolean) : [];
  console.log(`  committed himmel files left (${files.length} under .claude/commands, plus the adopted scripts and the floor ids in .claude/settings.json):`);
  for (const f of files) console.log(`    ${f}`);
  const oldTrees = trees.filter((wt) => found.some((r) => r.station && r.where === path.join(wt, '.claude', 'settings.json')));
  for (const wt of oldTrees) console.log(`  worktree ${wt}: its committed file still holds old station items; rebase it onto the merged removal, or remove it.`);
  for (const r of found.filter((x) => x.station && /^[^/]+\/[^:]+:/.test(x.where))) {
    console.log(`  ${r.where.split(':')[0]} still carries ${r.kind} ${r.key}; clearing it needs that repo's PR.`);
  }
  console.log("  the shared-file change (the removed chain) needs that repo's PR.");
  return 0;
}

function cmdProjects(args) {
  if (args.projectsVerb === 'remove') return cmdProjectsRemove(args);
  const manifest = loadManifest();
  const answers = fs.existsSync(cachePath()) ? loadProfile(cachePath()) : {};
  const rows = stateLib.listTargets().map((r) => {
    const out = { ...r, rows: statusReportLib.projectRows({ manifest, projectPath: r.path, itemIds: r.items.filter((id) => !STATION_LEVEL_ITEMS.has(id)), answers }) };
    if (args.guard) out.guard = statusReportLib.launchGuardVerdict(r.path);
    return out;
  });
  if (args.json) {
    process.stdout.write(JSON.stringify({ projects: rows }, null, 2) + '\n');
    return 0;
  }
  if (rows.length === 0) {
    console.log('no given projects (adopt one at project scope: himmelctl install --scope project)');
    return 0;
  }
  for (const r of rows) {
    console.log(`${r.path}${r.nwo ? `  (${r.nwo})` : ''}`);
    console.log(`  items: ${r.items.join(', ') || '-'}${r.adoptedAt ? `  adopted ${r.adoptedAt}` : ''}`);
    for (const i of r.rows) console.log(`    ${i.id}  ${i.actual}  ${i.detail}`);
    if (r.guard) console.log(`  guard: ${r.guard}`);
  }
  return 0;
}

function cmdVault(args) {
  const project = projectTargetDir();
  const tell = (rc, result) => {
    if (args.json) console.log(JSON.stringify(result));
    return rc;
  };
  if (args.vaultVerb === 'list') {
    const found = vaultsLib.survey(project, args.vaultPath && expandHome(args.vaultPath));
    if (found.error) {
      console.error(`himmelctl: ${found.error}.`);
      return tell(1, found);
    }
    const lines = [...(found.unread ? [UNREAD_LIST] : []), ...found.vaults.map((v) => `${v.name}  ${v.path}`)];
    if (!args.json) for (const line of lines) console.log(line);
    if (!args.json && found.vaults.length === 0) console.log('No vault was found on this computer. Name the folder yourself: himmelctl vault connect <folder>');
    return tell(0, found);
  }
  if (args.vaultVerb === 'disconnect') {
    if (args.dryRun) {
      console.log(`would disconnect: ${vaultsLib.connectedFolder(project) || 'nothing, no vault is connected'}`);
      return tell(0, { connected: vaultsLib.connection(project) });
    }
    provOpen(args);
    const r = vaultsLib.disconnect(project);
    if (r.error) console.error(`himmelctl: ${r.error}.`);
    else console.log(r.folder ? `himmelctl: disconnected. ${r.folder} stays as it is.` : 'himmelctl: no vault is connected to this project.');
    return r.error ? tell(1, { error: r.error }) : tell(0, { connected: null });
  }
  if (args.vaultVerb !== 'connect') {
    console.error('himmelctl: usage: himmelctl vault list [<folder>] | connect [<vault>] [--read <folder>]... [--no-sessions] [--team] [--pull] [--also <project>]... [--weekly-check] [--with-search] [--name <folder> | --bare] | disconnect');
    return 2;
  }
  if (stateLib.listTargets({ forDir: project }).length === 0) {
    console.error(`himmelctl: himmel is not installed in ${project}. Go to the folder of your project first.`);
    return tell(2, { error: `Himmel is not installed in ${project}` });
  }
  const source = args.vaultPath ? expandHome(args.vaultPath) : '';
  const name = args.name || undefined;
  const plan = vaultsLib.plan(source, { name, read: args.read, team: args.team, pull: args.pull, sessions: !args.noSessions, weekly: args.weeklyCheck, bare: args.bare, also: args.also });
  if (plan.error) {
    console.error(`himmelctl: ${plan.error}${plan.state === 'taken' ? ' with --name <folder>' : ''}.`);
    return tell(1, { error: plan.error });
  }
  const choice = { plan, source, name, search: args.withSearch };
  console.log(vaultPreview(choice));
  if (plan.sessions && which('crontab')) console.log('A job in your crontab writes the session notes every five minutes, once for all projects.');
  if (args.dryRun) return tell(0, vaultsLib.preview(project, plan, args.withSearch));
  provOpen(args);
  const rc = connectOwnVault(choice, project);
  const job = plan.sessions && vaultsLib.connectedFolder(project) && which('crontab');
  if (job && spawnSync(resolveBash(), [cadenceScriptPath('t3-notes'), 'arm', '--force'], { stdio: 'inherit' }).status !== 0) {
    console.error('himmelctl: WARN: the vault is connected, but the job that writes the session notes could not be switched on.');
  }
  const connected = vaultsLib.connection(project);
  if (rc === 0) return tell(0, { connected });
  return tell(rc, { connected, error: connected ? 'the vault is connected, but the search does not hold the notes yet' : choice.error });
}

function cmdUiLook(args) {
  const port = uiServiceLib.installedPort();
  if (!args.look || !args.to || args.port !== null || args.agui || args.service || args.readOnly) {
    console.error("himmelctl: ui: a picture needs --look <view> and --to <file.png>, and nothing else, such as: himmelctl ui --look 'status?view=workflow' --to workflow.png");
    return 2;
  }
  if (port === null || !which('bun')) {
    console.error(`himmelctl: ui: ${port === null ? 'the always-on page is not installed (himmelctl ui --service install)' : 'bun is required (https://bun.sh)'}`);
    return 1;
  }
  const r = spawnSync('bun', [path.join(repoRoot(), 'scripts', 'config-ui', 'look.ts'), String(port), args.look, args.to], { stdio: 'inherit' });
  return r.status === null ? 1 : r.status;
}

function cmdUi(args) {
  if (args.look || args.to) return cmdUiLook(args);
  if (args.service && args.readOnly) {
    console.error('himmelctl: ui: --read-only does not apply to --service: the installed unit would start the server without it. Run `himmelctl ui --read-only` in the foreground.');
    return 2;
  }
  const agentReadOnly = args.readOnly && !args.service && !args.agui && args.port === null;
  if (!args.allowAgentSession && !agentReadOnly && inClaudeSession()) {
    console.error('himmelctl: ui: operator-only; refused inside a Claude session (CLAUDECODE / CLAUDE_CODE_* is set). Only a plain `ui --read-only` (no --port, --agui or --service) starts here. Run it from your own terminal, or pass --allow-agent-session to override.');
    return 2;
  }
  if (args.service) {
    const r = args.service === 'install' ? uiServiceLib.install({ repoRoot: repoRoot(), port: args.port, dryRun: args.dryRun })
      : args.service === 'uninstall' ? uiServiceLib.uninstall({ dryRun: args.dryRun }) : uiServiceLib[args.service]();
    for (const l of r.lines) (r.ok ? console.log : console.error)(r.ok ? l : `himmelctl: ui: ${l}`);
    return r.ok ? 0 : 1;
  }
  const server = path.join(repoRoot(), 'scripts', 'config-ui', 'server.ts');
  if (!fs.existsSync(server)) {
    console.error(`himmelctl: ui: ${displayPath(server)} not found (needs a himmel checkout)`);
    return 1;
  }
  if (!which('bun')) {
    console.error('himmelctl: ui: bun is required (https://bun.sh)');
    return 1;
  }
  let run = args.agui;
  if (run === 'latest') {
    run = latestSessionId(path.join(process.env.HOME || os.homedir(), '.claude', 'projects'));
    if (run === null) {
      console.error('himmelctl: ui: --agui latest: no session transcript under ~/.claude/projects');
      return 1;
    }
  }
  const agui = run === 'fleet' ? ['--agui'] : run ? ['--agui', run] : [];
  const serverArgs = [server, '--port', String(args.port === null ? 0 : args.port), ...(args.readOnly ? ['--read-only'] : ['--build-if-missing']), ...agui];
  return new Promise((resolve) => {
    const child = require('child_process').spawn('bun', serverArgs, { stdio: 'inherit' });
    for (const sig of ['SIGTERM', 'SIGINT', 'SIGHUP']) process.on(sig, () => child.kill(sig));
    child.on('error', (e) => { console.error(`himmelctl: ui: ${e.message}`); resolve(1); });
    child.on('exit', (code, sig) => resolve(sig ? 0 : code === null ? 1 : code));
  });
}

function printOrphanedBundleInfo() {
  try {
    const meta = JSON.parse(fs.readFileSync(path.join(standaloneBundleLib.bundleDir(), 'bundle.json'), 'utf8'));
    if (meta.marker === standaloneBundleLib.BUNDLE_MARKER && meta.himmel_root && !fs.existsSync(meta.himmel_root)) {
      console.log(`INFO  standalone-uninstaller  clone gone (${meta.himmel_root}); undo with: ${nodeScriptCmd(path.join(standaloneBundleLib.bundleDir(), 'standalone.js'))} uninstall --purge-state`);
    }
  } catch (_e) { }
}

const TBD_DELTA = require('./tbd-delta.json').entries;

function getPath(obj, p) {
  return p.split('.').reduce((o, k) => (o && typeof o === 'object' ? o[k] : undefined), obj);
}

const GAPS_FIELDS = [
  { path: 'devOverlay', label: 'contributor dev overlay (--contribute)', isOff: (v) => v !== true },
  { path: 'alwaysOn', label: 'always-on initiative', isOff: (v) => v !== true },
  { path: 'vault.mode', label: 'vault', isOff: (v) => v === 'none' || v === undefined },
  { path: 'handover.mode', label: 'external handover', isOff: (v) => v !== 'external' },
  { path: 'bridge.enabled', label: 'telegram bridge', isOff: (v) => v !== true },
  { path: 'secretsWalk', label: 'secrets walk', isOff: (v) => v !== 'run' },
  { path: 'luna.cadenceEnabled', label: 'luna pipeline cadence (legacy toggle)', isOff: (v) => v !== true },
  { path: 'luna.phiDeclared', label: 'PHI vault declaration', isOff: (v) => v !== true },
];

function diffProfiles(thisProfile, reference) {
  const choices = [];
  const unverified = [];
  const notRecorded = [];

  for (const f of GAPS_FIELDS) {
    const refVal = getPath(reference, f.path);
    if (refVal === undefined || f.isOff(refVal)) continue;
    const thisVal = getPath(thisProfile, f.path);
    if (thisVal === undefined) {
      notRecorded.push({ field: f.path, label: f.label, referenceValue: refVal });
    } else if (f.isOff(thisVal)) {
      choices.push({ field: f.path, label: f.label, thisValue: thisVal, referenceValue: refVal });
    } else {
      unverified.push({ field: f.path, label: f.label, value: thisVal });
    }
  }

  for (const row of CADENCE_REGISTRY) {
    const refVal = reference.cadences && reference.cadences[row.id];
    if (refVal !== 'armed') continue;
    const label = `cadence: ${row.id}`;
    const thisValRaw = thisProfile.cadences && thisProfile.cadences[row.id];
    if (thisValRaw === undefined) {
      notRecorded.push({ field: `cadences.${row.id}`, label, referenceValue: refVal });
      continue;
    }
    if (thisValRaw === 'armed') {
      unverified.push({ field: `cadences.${row.id}`, label, value: thisValRaw });
    } else {
      choices.push({ field: `cadences.${row.id}`, label, thisValue: thisValRaw, referenceValue: refVal });
    }
  }

  const refLanes = new Set(reference.lanes || []);
  const thisLanes = new Set(thisProfile.lanes || []);
  const lanesNeverAsked = lanesAnswerNeverAsked(thisProfile);
  for (const laneId of adopterProfileLib.ALL_LANE_IDS) {
    if (!refLanes.has(laneId)) continue;
    const label = `lane: ${laneId}`;
    if (thisLanes.has(laneId)) {
      unverified.push({ field: `lanes.${laneId}`, label, value: true });
    } else if (lanesNeverAsked) {
      notRecorded.push({ field: `lanes.${laneId}`, label, referenceValue: true });
    } else {
      choices.push({ field: `lanes.${laneId}`, label, thisValue: false, referenceValue: true });
    }
  }

  return { choices, unverified, notRecorded };
}

function referenceOnlyList() {
  return Object.keys(TBD_DELTA)
    .sort((a, b) => Number(a) - Number(b))
    .map((row) => ({
      row: Number(row), label: TBD_DELTA[row].label, state: TBD_DELTA[row].state, paths: TBD_DELTA[row].paths,
    }));
}

async function cmdGaps(args) {
  const profilePath = args.fromProfile || cachePath();
  if (!fs.existsSync(profilePath)) {
    console.error('himmelctl: no himmelctl install profile found — run himmelctl install first');
    return 2;
  }
  const thisProfile = loadProfile(profilePath);

  let referencePath;
  if (args.preset !== null) {
    if (!isValidProfileName(args.preset)) {
      console.error(`himmelctl: invalid --preset name ${JSON.stringify(args.preset)} (no path separators, no '..', not absolute, no leading '.')`);
      return 2;
    }
    referencePath = path.join(repoRoot(), 'docs', 'setup', 'profiles', `${args.preset}.install-profile.json`);
  } else {
    referencePath = path.join(repoRoot(), 'docs', 'setup', 'profiles', 'operator.install-profile.json');
  }
  if (!fs.existsSync(referencePath)) {
    console.error(`himmelctl: reference profile not found: ${referencePath}`);
    return 2;
  }
  const reference = loadProfile(referencePath);

  const { choices, unverified, notRecorded } = diffProfiles(thisProfile, reference);
  const isOperatorReference = args.preset === null || args.preset === 'operator';
  const referenceOnly = isOperatorReference ? referenceOnlyList() : [];

  if (args.json) {
    process.stdout.write(JSON.stringify({
      thisProfile: profilePath, reference: referencePath, choices, notRecorded,
      referenceOnly, referenceOnlyOmitted: !isOperatorReference, unverified,
    }) + '\n');
    return 0;
  }

  console.log(`himmelctl gaps: comparing ${profilePath}`);
  console.log(`                against  ${referencePath}`);
  console.log('');
  console.log('Answered off/none — your own choice, not a gap:');
  if (choices.length === 0) {
    console.log('  (none)');
  } else {
    for (const c of choices) console.log(`  - ${c.label}: this=${JSON.stringify(c.thisValue)} reference=${JSON.stringify(c.referenceValue)}`);
  }
  console.log('');
  console.log('Not recorded in this profile — predates this question, not a choice:');
  if (notRecorded.length === 0) {
    console.log('  (none)');
  } else {
    for (const n of notRecorded) console.log(`  - ${n.label} (reference=${JSON.stringify(n.referenceValue)})`);
  }
  console.log('');
  console.log('Reference-only — the operator machine runs these; each says whether the wizard covers it:');
  if (!isOperatorReference) {
    console.log(`  (omitted — these rows are the operator machine's own delta capture, not measured against --preset ${args.preset})`);
  } else if (referenceOnly.length === 0) {
    console.log('  (none)');
  } else {
    for (const r of referenceOnly) console.log(`  - ${r.label} (${r.state})`);
  }
  console.log('');
  console.log("Present but unverified — recorded in the profile; run 'himmelctl status' to confirm still wired:");
  if (unverified.length === 0) {
    console.log('  (none)');
  } else {
    for (const u of unverified) console.log(`  - ${u.label}`);
  }
  return 0;
}

function describeDisableAction(item, ctx) {
  if (item.removable === 'per-item' && item.unwire) {
    const spec = installEngineLib.unwireCommand(item, ctx);
    if (spec.unrunnable) return `disabling has no automated unwire path (${spec.unrunnable}) — manual`;
    const cmd = [spec.cmd, ...spec.args].map(shellQuote).join(' ');
    return `disabling would run: ${cmd}`;
  }
  return "disabling is not automated for this item (removable:full-offboard-only — no per-item unwire); "
    + "the run will STOP and ask you to run 'himmelctl uninstall' yourself";
}

function describeDisableCandidate(item, probe, ctx, recordedProfile, resolvedCategory, profileMtime) {
  const action = describeDisableAction(item, ctx);
  const when = profileMtime || 'unknown time';
  const recordedLabel = recordedProfile || 'none (v1 record — no profile field)';
  return `${item.id}: recorded install-profile says profile=${recordedLabel} scope=${ctx.scope} `
    + `(recorded ${when} in install-profile.json; resolves to manifest category '${resolvedCategory}'); `
    + `live state says ${probe.actual} (${probe.detail}); ${action}`;
}

async function cmdEnsure(args) {
  if (args.noNetwork && args.prune) {
    console.error('himmelctl: --prune is not valid with --no-network (a disable pass is not a local-only converge)');
    return 2;
  }
  const manifest = loadManifest();

  const profilePath = cachePath();
  if (!fs.existsSync(profilePath)) {
    console.error('himmelctl: no himmelctl install profile found — run himmelctl install first');
    return 2;
  }
  const cachedAnswers = loadProfile(profilePath, !args.dryRun);
  if (usesLegacyUserSettings(cachedAnswers)) cachedAnswers.scope = 'user';
  let profileMtime;
  try {
    profileMtime = fs.statSync(profilePath).mtime.toISOString();
  } catch (_e) {
    profileMtime = 'unknown time';
  }

  if (args.items) {
    const known = new Set(manifest.items.map((i) => i.id));
    for (const id of args.items) {
      if (!known.has(id)) {
        console.error(`himmelctl: unknown --items id: ${id}`);
        return 2;
      }
    }
  }

  const scope = cachedAnswers.scope;
  const targetKey = stateLib.targetKeyForScope(scope);
  const baseTargetPath = scope === 'user' ? repoRoot() : path.resolve(process.cwd());

  const state = stateLib.load();
  const retiredDropped = stateLib.dropRetiredItems(state);
  for (const id of retiredDropped) {
    console.log(`himmelctl: retired item ${id} dropped from the recorded state (himmel no longer offers a machine-wide guardrail install; a user-level guardrail block already wired stays as it is)`);
  }
  const existedBefore = Boolean(state.targets[targetKey]);
  const itemCountBefore = existedBefore ? Object.keys(state.targets[targetKey].items).length : 0;
  let target = stateLib.ensureTarget(state, manifest, cachedAnswers);
  let stateChanged = !existedBefore || retiredDropped.length > 0 || Object.keys(target.items).length !== itemCountBefore;

  const additive = (args.profile || args.items)
    ? { changed: false, added: [] }
    : stateLib.additiveReconcile(target, manifest, cachedAnswers);
  if (args.items && !args.profile) {
    for (const id of args.items) {
      const entry = target.items[id];
      const item = manifest.items.find((i) => i.id === id);
      if (entry && !entry.enabled && item && stateLib.recordedDesired(target, entry, item, cachedAnswers)) {
        entry.enabled = true;
      }
    }
  }
  if (additive.changed) {
    stateChanged = true;
    console.log(`himmelctl: recorded install-profile enables ${additive.added.length} item(s) this target hadn't turned on: ${additive.added.join(', ')} (persisting; this never disables anything)`);
  }

  if (args.profile) {
    target = stateLib.reconcileTarget(state, manifest, cachedAnswers, { profile: args.profile, scope });
    stateChanged = true;
  }

  const byId = new Map(manifest.items.map((i) => [i.id, i]));
  const pre = statusReportLib.statusReport({
    manifest, scope, targetPath: baseTargetPath, answers: cachedAnswers, itemIds: args.items, namedByUser: args.items, state,
  });

  const towardEnabled = [];
  const hints = [];
  for (const r of pre.items) {
    const item = byId.get(r.id);
    if (!item || !r.desired || (r.severity !== 'red' && r.severity !== 'degraded')) continue;
    const install = item.install;
    if (install && installEngineLib.RUNNABLE_INSTALL_TYPES.indexOf(install.type) !== -1) {
      towardEnabled.push(item);
    } else {
      hints.push(item.id);
    }
  }

  const refused = [];
  if (args.noNetwork) {
    const refusedIds = new Set();
    for (let changed = true; changed;) {
      changed = false;
      for (const item of towardEnabled) {
        if (refusedIds.has(item.id)) continue;
        let why = null;
        if (!item.noNetwork || item.noNetwork.path !== 'install') {
          why = `no no-network path declared in scripts/install/manifest.json (install.type '${item.install.type}' may fetch, build, install or reindex)`;
        } else {
          const blocker = (item.deps || []).find((d) => refusedIds.has(d));
          if (blocker) why = `its prerequisite ${blocker} is refused under --no-network`;
        }
        if (why) {
          refusedIds.add(item.id);
          refused.push({ id: item.id, why });
          changed = true;
        }
      }
    }
    for (let i = towardEnabled.length - 1; i >= 0; i--) {
      if (refusedIds.has(towardEnabled[i].id)) towardEnabled.splice(i, 1);
    }
    for (const r of refused) console.log(`himmelctl: --no-network: refusing ${r.id} — ${r.why}`);
  }

  const towardDisabled = [];
  const towardDisabledProbes = new Map();
  const desiredIds = new Set(pre.items.filter((r) => r.desired).map((r) => r.id));
  for (const item of manifest.items) {
    if (!item.removable || NO_STATE_PROBE_ITEMS.has(item.id) || !item.scopes.includes(scope) || desiredIds.has(item.id)) continue;
    if (args.items && args.items.indexOf(item.id) === -1) continue;
    const ctx = { repoRoot: repoRoot(), targetPath: baseTargetPath, scope, env: process.env, scopeFileOnly: true };
    const probe = probesLib.runProbe(item, ctx);
    if (probe.actual !== 'absent' && !probe.ownStatusLine) {
      towardDisabled.push(item);
      towardDisabledProbes.set(item.id, probe);
    }
  }

  const fullById = args.items
    ? new Map(statusReportLib.statusReport({
        manifest, scope, targetPath: baseTargetPath, answers: cachedAnswers, state,
      }).items.map((r) => [r.id, r]))
    : new Map(pre.items.map((r) => [r.id, r]));

  if (args.items) {
    const towardEnabledIds = new Set(towardEnabled.map((i) => i.id));
    for (const item of towardEnabled) {
      const visited = new Set();
      const stack = [...(item.deps || [])];
      let missingDepId = null;
      while (stack.length > 0) {
        const depId = stack.pop();
        if (visited.has(depId)) continue;
        visited.add(depId);
        if (towardEnabledIds.has(depId)) continue;
        const depStatus = fullById.get(depId);
        if (!depStatus || !depStatus.desired) continue;
        if (depStatus.severity === 'red' || depStatus.severity === 'degraded') {
          missingDepId = depId;
          break;
        }
        const depNode = byId.get(depId);
        if (depNode && depNode.deps) {
          for (const d of depNode.deps) stack.push(d);
        }
      }
      if (missingDepId === null) continue;
      const depStatus = fullById.get(missingDepId);
      const depItem = byId.get(missingDepId);
      const depRunnable = Boolean(depItem && depItem.install
        && installEngineLib.RUNNABLE_INSTALL_TYPES.indexOf(depItem.install.type) !== -1);
      if (!depRunnable) {
        console.error(`himmelctl: --items ${item.id} requires prerequisite ${missingDepId} (also ${depStatus.severity}), but ${missingDepId} has no automated install path (hint-only) — converge it manually first, then re-run`);
      } else {
        const corrected = [missingDepId, ...args.items].join(',');
        console.error(`himmelctl: --items ${item.id} requires prerequisite ${missingDepId} (also ${depStatus.severity}) — add it: --items ${corrected}`);
      }
      return 2;
    }
  }

  const UNDER_RECORDED_LIVE_THRESHOLD = 3;
  const presentDisableCandidates = towardDisabled.filter((i) => {
    const p = towardDisabledProbes.get(i.id);
    if (!p || p.actual !== 'present') return false;
    return !stateLib.hasDeliberateOverride(target.items[i.id]);
  });
  const recordLooksUnderRecorded = !args.profile && presentDisableCandidates.length >= UNDER_RECORDED_LIVE_THRESHOLD;
  const doPrune = args.prune && towardDisabled.length > 0 && !recordLooksUnderRecorded;
  let pruneConfirmed = doPrune;
  let pruneRejected = false;

  if (towardDisabled.length > 0) {
    const evidenceCtx = { repoRoot: repoRoot(), targetPath: baseTargetPath, scope, env: process.env };
    if (recordLooksUnderRecorded) {
      console.log(`himmelctl: ${presentDisableCandidates.length} item(s) this target's recorded install-profile does not declare are live and working right now — that looks UNDER-RECORDED, not a genuine bulk decommission (a non-hermetic test suite run can overwrite real state). NOT offering to disable them.`);
      console.log("himmelctl: fix the record instead — re-run 'himmelctl install --from-profile <path>' or the wizard for real (the wizard offers to save your current profile first), then re-run 'himmelctl ensure'. Or, if this IS a deliberate downgrade, re-run with an explicit --profile <core|luna|all> — that re-declares your intent for this target and skips this guard (still behind its own --prune confirm).");
    } else if (!args.prune) {
      console.log(`himmelctl: ${towardDisabled.length} item(s) are enabled but no longer desired for this target (converge-only by default — not disabling; re-run with --prune to review):`);
    } else {
      console.log(`himmelctl: --prune: ${towardDisabled.length} item(s) are enabled but no longer desired for this target:`);
    }
    for (const item of towardDisabled) {
      const probe = towardDisabledProbes.get(item.id);
      console.log(`  ${describeDisableCandidate(item, probe, evidenceCtx, cachedAnswers.profile, target.profile, profileMtime)}`);
    }
  }

  const disabledIds = new Set(doPrune ? towardDisabled.map((i) => i.id) : []);
  const dependentsOf = new Map();
  for (const item of manifest.items) {
    if (!item.scopes.includes(scope)) continue;
    for (const depId of item.deps || []) {
      if (!dependentsOf.has(depId)) dependentsOf.set(depId, []);
      dependentsOf.get(depId).push(item.id);
    }
  }
  const presenceCache = new Map();
  for (const it of towardDisabled) presenceCache.set(it.id, true);
  const isPresent = (id) => {
    if (presenceCache.has(id)) return presenceCache.get(id);
    const node = byId.get(id);
    if (!node) { presenceCache.set(id, false); return false; }
    const ctx = { repoRoot: repoRoot(), targetPath: baseTargetPath, scope, env: process.env };
    const present = probesLib.runProbe(node, ctx).actual !== 'absent';
    presenceCache.set(id, present);
    return present;
  };
  const pruneHazards = [];
  for (const disabledId of disabledIds) {
    const visited = new Set([disabledId]);
    const stack = (dependentsOf.get(disabledId) || []).map((dependentId) => ({
      id: dependentId, path: [disabledId, dependentId],
    }));
    while (stack.length > 0) {
      const entry = stack.pop();
      const dependentId = entry.id;
      if (visited.has(dependentId)) continue;
      visited.add(dependentId);
      if (disabledIds.has(dependentId)) continue;
      const dependentStatus = fullById.get(dependentId);
      if (dependentStatus && dependentStatus.desired) {
        const chain = entry.path.slice().reverse().join(' -> ');
        const chainNote = entry.path.length > 2 ? ` (transitive chain: ${chain})` : '';
        pruneHazards.push(`would disable ${disabledId}, but ${dependentId} (still desired) depends on it${chainNote} — reconcile ${dependentId} toward undesired too (e.g. via --profile) so both unwire together (reverse-dependency order unwinds ${dependentId} first), or drop ${disabledId} from this run`);
        continue;
      }
      if (!isPresent(dependentId)) continue;
      for (const subId of dependentsOf.get(dependentId) || []) {
        stack.push({ id: subId, path: [...entry.path, subId] });
      }
    }
  }
  if (pruneHazards.length > 0) {
    for (const msg of pruneHazards) console.error(`himmelctl: ${msg}`);
    pruneConfirmed = false;
    pruneRejected = true;
    if (towardEnabled.length === 0) return 2;
  }

  if (hints.length > 0) {
    console.log(`himmelctl: ${hints.length} item(s) need manual convergence (no automated install path yet): ${hints.join(', ')}`);
  }

  if (towardEnabled.length === 0 && !pruneConfirmed) {
    if (stateChanged && !args.dryRun && !args.items) stateLib.save(state);
    if (refused.length > 0) return 1;
    console.log(hints.length > 0
      ? 'himmelctl: nothing can be converged automatically — manual convergence is still required.'
      : 'himmelctl: nothing to converge — already at the desired state.');
    return 0;
  }

  if (!args.yes && !args.dryRun && !isInteractive(args)) {
    console.error('himmelctl: non-interactive ensure requires --yes');
    return 2;
  }

  if (towardEnabled.length > 0 && !args.yes) {
    console.log(`himmelctl: about to converge ${towardEnabled.length} item(s): ${towardEnabled.map((i) => i.id).join(', ')}`);
    if (!args.dryRun && isInteractive(args)) {
      const ans = await askConfirmSafe('Proceed? [Y/n] ');
      if (/^\s*n/i.test(ans)) {
        console.log(pruneConfirmed
          ? 'himmelctl: declined; nothing run (the pending --prune disable pass is skipped too).'
          : 'himmelctl: declined; nothing run.');
        return 0;
      }
    }
  }
  if (pruneConfirmed && !args.yes) {
    console.log(`himmelctl: --prune: about to disable ${towardDisabled.length} item(s): ${towardDisabled.map((i) => i.id).join(', ')} (see the per-item evidence above)`);
    if (!args.dryRun && isInteractive(args)) {
      const ans = await askConfirmSafe('Proceed with disabling? [Y/n] ');
      if (/^\s*n/i.test(ans)) {
        console.log('himmelctl: declined disabling; converge (if any) still proceeds.');
        pruneConfirmed = false;
      }
    }
  }

  const keptKeys = new Set(manifest.items
    .filter((i) => (fullById.get(i.id) || {}).desired && i.unwire && i.unwire.type === 'settings-strip')
    .flatMap((i) => i.unwire.keys));
  if ([...keptKeys].some((k) => k.endsWith('@himmel'))) keptKeys.add('/extraKnownMarketplaces/himmel');
  const pruneWritesSettings = (i) => i.removable === 'per-item' && i.unwire && (writesScopeSettings({ unwire: i.unwire })
    || (scope === 'user' && i.unwire.type === 'settings-strip' && i.unwire.keys.some((k) => !keptKeys.has(k))));
  const trackedWriterIds = towardEnabled.filter(writesScopeSettings)
    .concat(pruneConfirmed ? towardDisabled.filter(pruneWritesSettings) : [])
    .map((i) => i.id);
  if (!args.dryRun) {
    const refusal = trackedSettingsRefusal(scope, trackedWriterIds, args);
    if (refusal) {
      console.error(refusal);
      return 2;
    }
  }

  provOpen(args);
  provStep = 'ensure';
  if (stateChanged && !args.dryRun && !args.items) stateLib.save(state);

  const disableErrors = [];
  const disabled = [];
  let disableAborted = false;
  for (const item of installEngineLib.reverseDependencyOrder(pruneConfirmed ? towardDisabled : [])) {
    if (item.removable === 'per-item' && item.unwire) {
      const unwire = item.unwire.type === 'settings-strip'
        ? { ...item.unwire, keys: item.unwire.keys.filter((k) => !keptKeys.has(k)) }
        : item.unwire;
      const spec = installEngineLib.unwireCommand({ ...item, unwire }, { repoRoot: repoRoot(), scope, targetPath: baseTargetPath, env: process.env });
      if (spec.unrunnable) {
        disableErrors.push(`${item.id}: ${spec.unrunnable}`);
        if (args.dryRun) continue;
        disableAborted = true;
        break;
      }
      if (args.dryRun) {
        console.log(`DRY: unwire ${item.id}`);
        continue;
      }
      const result = installEngineLib.runUnwire(spec);
      if (!result.ok) {
        disableErrors.push(`${item.id}: unwire failed (${result.reason})`);
        disableAborted = true;
        break;
      }
      const reprobeCtx = { repoRoot: repoRoot(), targetPath: baseTargetPath, scope, env: process.env, scopeFileOnly: true };
      const reprobe = probesLib.runProbe(item, reprobeCtx);
      if (item.unwire.type === 'wire' && reprobe.actual !== 'absent') {
        disableErrors.push(`${item.id}: unwire ran but the resource is still ${reprobe.actual} (expected absent)`);
        disableAborted = true;
        break;
      }
      disabled.push({ id: item.id });
    } else {
      const probeCtx = { repoRoot: repoRoot(), targetPath: baseTargetPath, scope, env: process.env };
      const probe = probesLib.runProbe(item, probeCtx);
      if (probe.actual === 'present') {
        disableErrors.push(`${item.id}: removable:full-offboard-only — run 'himmelctl uninstall' to remove it`);
        if (args.dryRun) continue;
        disableAborted = true;
        break;
      }
      if (probe.actual === 'degraded') {
        console.log(`himmelctl: ${item.id} is removable:full-offboard-only and currently degraded (${probe.detail}) — nothing to converge here; run 'himmelctl uninstall' if you want it fully removed.`);
        continue;
      }
      disabled.push({ id: item.id });
    }
  }

  let failed = [];
  const previewErrors = [];
  if (towardEnabled.length > 0 && !disableAborted) {
    const plan = installEngineLib.planInstall(towardEnabled, {
      repoRoot: repoRoot(), scope, profile: target.profile, targetPath: baseTargetPath, env: process.env,
      vaultPath: expandHome(cachedAnswers.vault && cachedAnswers.vault.path), answers: cachedAnswers,
    });
    if (args.dryRun) {
      for (const p of plan) {
        if (p.unrunnable) {
          previewErrors.push(`${p.id}: ${p.unrunnable}`);
          console.log(`DRY: ${p.id}: ${p.unrunnable}`);
          continue;
        }
        console.log(`DRY: ${p.cmd} ${p.args.join(' ')}`);
      }
    } else {
      const result = installEngineLib.runInstall(plan, { dryRun: false });
      failed = result.failed;
    }
  }
  if (!args.dryRun && trackedWriterIds.length > 0) warnTrackedSettingsModified(scope, trackedWriterIds);

  if (args.dryRun) {
    for (const e of disableErrors) console.log(`DRY: ${e}`);
    return (disableErrors.length > 0 || previewErrors.length > 0 || pruneRejected || refused.length > 0) ? 1 : 0;
  }

  if (disableAborted) {
    for (const e of disableErrors) console.error(`himmelctl: ${e}`);
    return 1;
  }

  const post = statusReportLib.statusReport({
    manifest, scope, targetPath: baseTargetPath, answers: cachedAnswers, itemIds: args.items, namedByUser: args.items, state,
  });
  const stillNotConverged = post.items.filter((r) => {
    const item = byId.get(r.id);
    if (!item || !r.desired || (r.severity !== 'red' && r.severity !== 'degraded')) return false;
    return Boolean(item.install) && installEngineLib.RUNNABLE_INSTALL_TYPES.indexOf(item.install.type) !== -1;
  });

  if (args.items && failed.length > 0) {
    const stillIds = new Set(stillNotConverged.map((r) => r.id));
    const benign = failed.filter((f) => !stillIds.has(f.id));
    for (const f of benign) {
      console.error(`himmelctl: warning: ${f.id}'s installer reported a failure (${f.reason}) but ${f.id} post-checks green — treating as converged`);
    }
    failed = failed.filter((f) => stillIds.has(f.id));
  }
  if (stillNotConverged.length > 0 || disableErrors.length > 0 || failed.length > 0 || pruneRejected || refused.length > 0) {
    if (stillNotConverged.length > 0) {
      console.error(`himmelctl: ${stillNotConverged.length} item(s) still not converged: ${stillNotConverged.map((r) => r.id).join(', ')}`);
    }
    if (refused.length > 0 && stillNotConverged.length === 0) {
      console.error(`himmelctl: --no-network refused ${refused.length} item(s), see above.`);
    }
    if (failed.length > 0) {
      console.error(`himmelctl: ${failed.length} install(s) failed: ${failed.map((f) => `${f.id} (${f.reason})`).join(', ')}`);
    }
    for (const e of disableErrors) console.error(`himmelctl: ${e}`);
    if (pruneRejected) {
      console.error('himmelctl: the --prune disable pass was rejected (see the dependency hazard above); converge was not blocked by it.');
    }
    return 1;
  }
  const convergedCount = towardEnabled.length + disabled.length;
  console.log(`himmelctl: ensure complete (${convergedCount} converged).`);
  if (!args.yes && isInteractive(args)) {
    await offerSaveProfile(cachedAnswers);
  }
  return 0;
}

function cmdScopeGet() {
  const profilePath = cachePath();
  if (!fs.existsSync(profilePath)) {
    console.error('himmelctl: no himmelctl install profile found — run himmelctl install first');
    return 2;
  }
  const cachedAnswers = loadProfile(profilePath);
  console.log(cachedAnswers.scope);
  return 0;
}

async function retireSurvivingUserRecord(args, manifest) {
  console.log("himmelctl: the recorded scope is 'project' but a user-scope record survives (an interrupted scope switch, or an earlier user-scope install) — it still authorizes user-scope writes.");
  const ctx = { repoRoot: repoRoot(), targetPath: repoRoot(), scope: 'user', env: process.env };
  const wiredAtUser = () => manifest.items.filter((item) => item.scopes.includes('user') && item.unwire && item.unwire.type === 'wire'
    && probesLib.runProbe(item, ctx).actual !== 'absent').map((item) => item.id);
  let wired = wiredAtUser();
  if (wired.length === 0 && !args.yes && !args.dryRun) {
    if (!isInteractive(args)) {
      console.error('himmelctl: non-interactive scope switch requires --yes');
      return 2;
    }
    if (/^\s*n/i.test(await askConfirmSafe('Retire it? [Y/n] '))) {
      console.log('himmelctl: declined; nothing run.');
      return 0;
    }
    wired = wiredAtUser();
  }
  if (wired.length > 0) {
    console.error(`himmelctl: the record is kept: still wired at user scope: ${wired.join(', ')}. To move them, run 'himmelctl scope set user', then 'himmelctl scope set project'.`);
    return 1;
  }
  if (args.dryRun) {
    console.log("DRY: retire the 'user' state record");
    return 0;
  }
  stateLib.deleteTarget('user');
  if ((stateLib.load().targets || {}).user) {
    console.error("himmelctl: the user-scope record is still present — the switch to 'project' is NOT complete.");
    return 1;
  }
  console.log("himmelctl: retired the user-scope record; run 'himmelctl ensure' to converge this project.");
  return 0;
}

async function cmdScopeSet(args) {
  const manifest = loadManifest();

  const profilePath = cachePath();
  if (!fs.existsSync(profilePath)) {
    console.error('himmelctl: no himmelctl install profile found — run himmelctl install first');
    return 2;
  }
  const cachedAnswers = loadProfile(profilePath);

  const oldScope = cachedAnswers.scope;
  const newScope = args.targetScope;
  if (oldScope === newScope) {
    const userRecord = (stateLib.load().targets || {}).user;
    if (newScope === 'project' && userRecord && !stateLib.hasMigratedOff(userRecord)) return retireSurvivingUserRecord(args, manifest);
    console.log(`himmelctl: current scope is already '${oldScope}' — nothing to switch.`);
    return 0;
  }

  const oldBaseTargetPath = oldScope === 'user' ? repoRoot() : path.resolve(process.cwd());
  const newBaseTargetPath = newScope === 'user' ? repoRoot() : path.resolve(process.cwd());
  const oldTargetKey = stateLib.targetKeyForScope(oldScope);
  const newTargetKey = stateLib.targetKeyForScope(newScope);

  const state = stateLib.load();

  if (newScope === 'user' && !existingUserScope()) {
    console.error(USER_SCOPE_REFUSAL);
    return 2;
  }

  if (oldScope === 'project' && !state.targets[oldTargetKey]) {
    console.error(`himmelctl: current directory is not the recorded project install (${oldTargetKey}) — run 'himmelctl scope set ${newScope}' from the adopted project's root (the same location as install/status/ensure).`);
    return 2;
  }

  const failClosed = [];
  for (const item of manifest.items) {
    if (!item.scopes.includes(oldScope) || !item.scopes.includes(newScope)) continue;
    if (installEngineLib.unwireRunnable(item.unwire, oldScope)) continue;
    const recorded = state.targets[oldTargetKey] && state.targets[oldTargetKey].items;
    if (recorded && stateLib.isMigratedOff(recorded[item.id])) continue;
    const ctx = { repoRoot: repoRoot(), targetPath: oldBaseTargetPath, scope: oldScope, env: process.env };
    const probe = probesLib.runProbe(item, ctx);
    if (probe.actual !== 'absent') failClosed.push(item.id);
  }
  if (failClosed.length > 0) {
    console.error(`himmelctl: cannot switch scope '${oldScope}' -> '${newScope}': the following item(s) are wired in the old scope '${oldScope}' and have no mechanical unwire path, so switching would leave them wired in BOTH scopes:`);
    for (const id of failClosed) console.error(`  - ${id}`);
    console.error("Handle each manually (or via 'himmelctl uninstall'), or wait for the per-item unwire extension.");
    return 3;
  }

  const targetProfile = profileForVault(cachedAnswers);
  const oldEntry = state.targets[oldTargetKey];
  stateLib.carryMigratedOff(state, oldEntry, newTargetKey);
  const newEntry = stateLib.reconcileTarget(state, manifest, cachedAnswers, { profile: targetProfile, scope: newScope });
  if (oldEntry && oldEntry.items) {
    for (const item of manifest.items) {
      if (!item.scopes.includes(oldScope) || !item.scopes.includes(newScope)) continue;
      const oldItem = oldEntry.items[item.id];
      if (oldItem && oldItem.overrides && typeof oldItem.overrides === 'object' && !Array.isArray(oldItem.overrides)) {
        newEntry.items[item.id].overrides = oldItem.overrides;
      }
    }
  }

  const pre = statusReportLib.statusReport({
    manifest, scope: newScope, targetPath: newBaseTargetPath, answers: cachedAnswers, state,
  });
  const byId = new Map(manifest.items.map((i) => [i.id, i]));
  const wireItems = [];
  const hints = [];
  for (const r of pre.items) {
    const item = byId.get(r.id);
    if (!item || !r.desired || (r.severity !== 'red' && r.severity !== 'degraded')) continue;
    const install = item.install;
    if (install && installEngineLib.RUNNABLE_INSTALL_TYPES.indexOf(install.type) !== -1) {
      wireItems.push(item);
    } else {
      hints.push(item.id);
    }
  }

  const unwireItems = [];
  for (const item of manifest.items) {
    if (!item.scopes.includes(oldScope)) continue;
    if (!installEngineLib.unwireRunnable(item.unwire, oldScope)) continue;
    if (stateLib.isMigratedOff(newEntry.items[item.id])) continue;
    const ctx = { repoRoot: repoRoot(), targetPath: oldBaseTargetPath, scope: oldScope, env: process.env };
    const probe = probesLib.runProbe(item, ctx);
    if (probe.actual !== 'absent') unwireItems.push(item);
  }

  const stripsAfterWire = (item) => item.unwire.type === 'settings-strip' && item.scopes.includes(newScope);
  const setInTarget = (item) => probesLib.runProbe(item, {
    repoRoot: repoRoot(), targetPath: newBaseTargetPath, scope: newScope, env: process.env, ignoreUserLayer: true,
  }).actual === 'present';
  const desiredInTarget = new Set(pre.items.filter((r) => r.desired).map((r) => r.id));
  for (const item of unwireItems) {
    if (!stripsAfterWire(item) || !desiredInTarget.has(item.id) || wireItems.includes(item)) continue;
    if (item.install && installEngineLib.RUNNABLE_INSTALL_TYPES.indexOf(item.install.type) !== -1 && !setInTarget(item)) wireItems.push(item);
  }

  if (hints.length > 0) {
    console.log(`himmelctl: ${hints.length} item(s) need manual convergence in the target scope (no automated install path yet): ${hints.join(', ')}`);
  }

  if (!args.yes && !args.dryRun && !isInteractive(args)) {
    console.error('himmelctl: non-interactive scope switch requires --yes');
    return 2;
  }

  if (!args.yes) {
    const parts = [];
    if (wireItems.length > 0) parts.push(`wire ${wireItems.length} item(s) into '${newScope}': ${wireItems.map((i) => i.id).join(', ')}`);
    if (unwireItems.length > 0) parts.push(`unwire ${unwireItems.length} item(s) from '${oldScope}': ${unwireItems.map((i) => i.id).join(', ')}`);
    const tag = parts.length > 0 ? ` (${parts.join('; ')})` : '';
    console.log(`himmelctl: about to switch scope '${oldScope}' -> '${newScope}'${tag}`);
    if (!args.dryRun && isInteractive(args)) {
      const ans = await askConfirmSafe('Proceed? [Y/n] ');
      if (/^\s*n/i.test(ans)) {
        console.log('himmelctl: declined; nothing run.');
        return 0;
      }
    }
  }

  const wirePlan = wireItems.length > 0
    ? installEngineLib.planInstall(wireItems, {
        repoRoot: repoRoot(), scope: newScope, profile: targetProfile, targetPath: newBaseTargetPath, env: process.env,
        vaultPath: expandHome(cachedAnswers.vault && cachedAnswers.vault.path), answers: cachedAnswers,
      })
    : [];

  if (args.dryRun) {
    for (const item of installEngineLib.reverseDependencyOrder(unwireItems)) {
      console.log(`DRY: unwire ${item.id} (from ${oldScope})`);
    }
    for (const p of wirePlan) {
      if (p.unrunnable) { console.log(`DRY: ${p.id}: ${p.unrunnable}`); continue; }
      console.log(`DRY: ${p.cmd} ${p.args.join(' ')}`);
    }
    console.log(`DRY: re-key state '${oldTargetKey}' -> '${newTargetKey}'`);
    return 0;
  }

  const wirePlanErrors = wirePlan.filter((p) => p.unrunnable);
  if (wirePlanErrors.length > 0) {
    for (const p of wirePlanErrors) console.error(`himmelctl: ${p.id}: ${p.unrunnable}`);
    console.error(`himmelctl: scope switch aborted — the target scope '${newScope}' has ${wirePlanErrors.length} unrunnable item(s); old scope '${oldScope}' was NOT touched.`);
    return 3;
  }

  provOpen(args);
  provStep = 'scope-set';

  const unwireOne = (item) => {
    const spec = installEngineLib.unwireCommand(item, { repoRoot: repoRoot(), scope: oldScope, targetPath: oldBaseTargetPath, env: process.env });
    if (spec.unrunnable) return `${item.id}: ${spec.unrunnable}`;
    const result = installEngineLib.runUnwire(spec);
    if (!result.ok) return `${item.id}: unwire failed (${result.reason})`;
    const reprobeCtx = { repoRoot: repoRoot(), targetPath: oldBaseTargetPath, scope: oldScope, env: process.env };
    const reprobe = probesLib.runProbe(item, reprobeCtx);
    if (item.unwire.type === 'wire' && reprobe.actual !== 'absent') {
      return `${item.id}: unwire ran but the resource is still ${reprobe.actual} in ${oldScope} (expected absent)`;
    }
    return null;
  };

  const ordered = installEngineLib.reverseDependencyOrder(unwireItems);
  for (const item of ordered.filter((i) => !stripsAfterWire(i))) {
    const error = unwireOne(item);
    if (!error) continue;
    console.error(`himmelctl: ${error}`);
    console.error(`himmelctl: scope switch aborted — old scope '${oldScope}' teardown did not converge; the new scope was NOT wired and the recorded scope was NOT changed. Re-run 'himmelctl scope set ${newScope}' to retry (idempotent).`);
    return 1;
  }

  let failed = [];
  let kept = 0;
  if (wireItems.length > 0) {
    const result = installEngineLib.runInstall(wirePlan, { dryRun: false });
    failed = result.failed;
  }

  const post = statusReportLib.statusReport({
    manifest, scope: newScope, targetPath: newBaseTargetPath, answers: cachedAnswers, state,
  });
  const stillNotConverged = post.items.filter((r) => {
    const item = byId.get(r.id);
    if (!item || !r.desired || (r.severity !== 'red' && r.severity !== 'degraded')) return false;
    return Boolean(item.install) && installEngineLib.RUNNABLE_INSTALL_TYPES.indexOf(item.install.type) !== -1;
  });
  if (stillNotConverged.length > 0 || failed.length > 0) {
    if (stillNotConverged.length > 0) {
      console.error(`himmelctl: ${stillNotConverged.length} target-scope item(s) still not converged: ${stillNotConverged.map((r) => r.id).join(', ')}`);
    }
    if (failed.length > 0) {
      console.error(`himmelctl: ${failed.length} install(s) failed: ${failed.map((f) => `${f.id} (${f.reason})`).join(', ')}`);
    }
    console.error(`himmelctl: scope switch incomplete — old scope '${oldScope}' unwired, but the new scope '${newScope}' did not fully converge, and the recorded scope was NOT changed. Re-run 'himmelctl scope set ${newScope}' to retry (idempotent).`);
    return 1;
  }

  for (const item of ordered.filter(stripsAfterWire)) {
    if (!setInTarget(item)) {
      console.log(`himmelctl: keeping ${item.id}'s '${oldScope}' settings entries — '${newScope}' does not have the set configured itself.`);
      kept += 1;
      continue;
    }
    const error = unwireOne(item);
    if (!error) continue;
    console.error(`himmelctl: ${error}`);
    console.error(`himmelctl: scope switch incomplete — '${newScope}' is wired but '${oldScope}' teardown did not converge, and the recorded scope was NOT changed. Re-run 'himmelctl scope set ${newScope}' to retry (idempotent).`);
    return 1;
  }

  writeCache(Object.assign({}, cachedAnswers, { scope: newScope }));
  stateLib.save(state);
  stateLib.deleteTarget(oldTargetKey);

  console.log(`himmelctl: scope switched '${oldScope}' -> '${newScope}' (${wireItems.length} wired, ${unwireItems.length - kept} unwired).`);
  return 0;
}

async function cmdScope(args) {
  if (args.scopeVerb === null) {
    console.error("himmelctl: scope requires a verb: set|get|status");
    console.error("Run 'himmelctl --help' for usage.");
    return 2;
  }
  if (args.scopeVerb === 'get' || args.scopeVerb === 'status') {
    return cmdScopeGet();
  }
  if (args.targetScope === null) {
    console.error("himmelctl: scope set requires a target: project|user");
    console.error("Run 'himmelctl --help' for usage.");
    return 2;
  }
  return provSession(() => cmdScopeSet(args));
}

function trustTargetDir() {
  if (process.env.CLAUDE_PROJECT_DIR) return process.env.CLAUDE_PROJECT_DIR;
  const t = spawnSync(resolveBash(), ['-c', 'git rev-parse --show-toplevel'], { encoding: 'utf8' });
  const top = (!t.error && t.status === 0 && t.stdout) ? t.stdout.trim() : '';
  return top || process.cwd();
}

async function cmdTrust(args) {
  if (args.trustVerb === null) {
    console.error('himmelctl: trust requires a verb: on|off|status');
    console.error("Run 'himmelctl --help' for usage.");
    return 2;
  }
  const script = path.join(repoRoot(), 'scripts', 'trust', 'wire-trust-hooks.mjs');
  if (!fs.existsSync(script)) {
    console.error(`himmelctl: trust wiring script not found at ${script}`);
    return 1;
  }
  const settingsPath = path.join(trustTargetDir(), '.claude', 'settings.json');
  if (!fs.existsSync(settingsPath)) {
    console.error(`himmelctl: no .claude/settings.json at ${settingsPath}`);
    console.error('  trust configures the project you are standing in — cd to that project,');
    console.error('  or set CLAUDE_PROJECT_DIR to name it explicitly.');
    return 1;
  }
  console.log(`himmelctl trust: target ${settingsPath}`);
  const flags = [...{ on: [], off: ['--off'], status: ['--check'] }[args.trustVerb], settingsPath];
  const r = spawnSync(process.execPath, [script, ...flags], { stdio: 'inherit' });
  if (r.error) {
    console.error(`himmelctl: could not run the trust wiring script: ${r.error.message}`);
    return 1;
  }
  return typeof r.status === 'number' ? r.status : 1;
}

const INITIATIVE_WORKERS = ['execute', 'prcheck', 'pr', 'ticket', 'merge', 'public', 'handover'];
const INITIATIVE_OFF = 'off';

function hookPluginNames() {
  return fullPluginEnable().map((p) => p.spec.split('@')[0]);
}

function envFilePath() {
  return path.join(repoRoot(), '.env');
}

function readEnvVarFile(key) {
  let raw;
  try {
    raw = fs.readFileSync(envFilePath(), 'utf8');
  } catch (e) {
    if (e && e.code === 'ENOENT') return '';
    throw e;
  }
  return probesLib.parseDotEnv(raw)[key] || '';
}

function toggleToken(csv, token, on) {
  const set = new Set(String(csv || '').split(',').map((s) => s.trim()).filter((s) => s && s !== INITIATIVE_OFF));
  if (on) set.add(token); else set.delete(token);
  return [...set].join(',');
}

function readConfigVar(key) {
  return behaviourConfigLib.readConfigVar(key, envFilePath());
}

function writeConfigVar(key, value, args, targets) {
  for (const target of targets || [behaviourConfigLib.confPath()]) {
    if (args.dryRun) {
      console.log(`DRY: ${key}=${value} (would write to ${target})`);
      continue;
    }
    try {
      if (args.layer === 'project-local') behaviourConfigLib.keepOwnConfOut(target);
      behaviourConfigLib.upsertConfEntries(target, [[key, value]]);
    } catch (e) {
      console.error(`himmelctl: failed to write ${key} to ${target}: ${e.message}`);
      return false;
    }
    console.log(`${key} -> ${value || '(empty)'} (written to ${target})`);
  }
  return true;
}

function confTargets(key, args) {
  return [args.layer ? behaviourConfigLib.layerFile(args.layer) : behaviourConfigLib.writeTarget(key)];
}

function cmdConfigSetInitiative(worker, onOff, args) {
  if (INITIATIVE_WORKERS.indexOf(worker) === -1) {
    console.error(`himmelctl: unknown initiative step '${worker}' (known: ${INITIATIVE_WORKERS.join(', ')})`);
    return 2;
  }
  const current = readConfigVar('HIMMEL_INITIATIVE').value;
  const next = toggleToken(current, worker, onOff === 'on');
  if (next !== '' || args.layer) return writeConfigVar('HIMMEL_INITIATIVE', next || INITIATIVE_OFF, args, confTargets('HIMMEL_INITIATIVE', args)) ? 0 : 1;
  const layers = behaviourConfigLib.layersSetting('HIMMEL_INITIATIVE', envFilePath());
  const profile = behaviourConfigLib.profileLayer('HIMMEL_INITIATIVE');
  if (profile && layers.includes(profile)) {
    return writeConfigVar('HIMMEL_INITIATIVE', INITIATIVE_OFF, args, [behaviourConfigLib.confLocalPath()]) ? 0 : 1;
  }
  return writeConfigVar('HIMMEL_INITIATIVE', '', args, layers.length ? layers : undefined) ? 0 : 1;
}

function cmdConfigGetInitiative(worker) {
  const { value: current, file } = readConfigVar('HIMMEL_INITIATIVE');
  const activeSet = new Set(current.split(',').map((s) => s.trim()).filter(Boolean));
  if (worker) {
    if (INITIATIVE_WORKERS.indexOf(worker) === -1) {
      console.error(`himmelctl: unknown initiative step '${worker}' (known: ${INITIATIVE_WORKERS.join(', ')})`);
      return 2;
    }
    console.log(`initiative.${worker}: ${activeSet.has(worker) ? 'on' : 'off'}`);
    return 0;
  }
  console.log(`HIMMEL_INITIATIVE=${current || '(unset)'} (from ${file})`);
  const active = INITIATIVE_WORKERS.filter((l) => activeSet.has(l));
  console.log(`active workers: ${active.length > 0 ? active.join(', ') : '(none)'}`);
  return 0;
}

const RETIRED_REGISTRY_LANE_IDS = ['hermes-oneshot', 'hermes-critics'];
function withoutRetiredLanes(local) {
  const keep = (id) => RETIRED_REGISTRY_LANE_IDS.indexOf(id) === -1;
  const out = { ...local, lanes: local.lanes.filter((l) => keep(l && l.id)) };
  for (const key of ['profileAllowlist', 'profileAllowlistScope']) {
    if (Array.isArray(out[key])) out[key] = out[key].filter(keep);
  }
  if (!keep(out.defaultImplLane)) delete out.defaultImplLane;
  return out;
}
function lanesBasePath() {
  return path.join(repoRoot(), 'scripts', 'lanes', 'lanes.json');
}
function lanesLocalPath() {
  return path.join(repoRoot(), 'scripts', 'lanes', 'lanes.local.json');
}
function readLanesBase() {
  try {
    const base = JSON.parse(fs.readFileSync(lanesBasePath(), 'utf8'));
    return base && typeof base === 'object' && Array.isArray(base.lanes) ? base : null;
  } catch (_e) {
    return null;
  }
}
function knownLaneIds() {
  const base = readLanesBase();
  return base
    ? base.lanes.map((l) => l && l.id).filter((id) => typeof id === 'string' && id !== '')
    : null;
}
function readLanesLocal() {
  let raw;
  try {
    raw = fs.readFileSync(lanesLocalPath(), 'utf8');
  } catch (e) {
    if (e && e.code === 'ENOENT') return { lanes: [] };
    throw e;
  }
  const parsed = JSON.parse(raw);
  if (!parsed || typeof parsed !== 'object' || !Array.isArray(parsed.lanes)) {
    throw new Error(`malformed lanes overlay ${lanesLocalPath()} — expected an object with a "lanes" array`);
  }
  return parsed;
}

function laneProfileState(base, local, laneId) {
  if (!Array.isArray(local.profileAllowlist)) return 'no adopter profile allowlist';
  if (!base) return 'unknown (base lane registry is missing or unreadable)';
  const lane = base.lanes.find((l) => l && l.id === laneId);
  if (!lane) return 'unknown (lane absent from base registry)';
  if (lane.class === 'claude-tier') return 'not constrained (Claude tier)';
  const scope = Array.isArray(local.profileAllowlistScope) ? local.profileAllowlistScope : null;
  const { isProfileManaged } = require('../lanes/profile-managed.cjs');
  const managed = isProfileManaged(lane);
  if (scope && scope.indexOf(laneId) === -1 && !managed) return 'not constrained by adopter profile';
  return local.profileAllowlist.indexOf(laneId) === -1
    ? 'suppressed-by-profile'
    : 'allowlisted by adopter profile';
}

function laneChoice(laneId) {
  const lane = readLanesLocal().lanes.find((l) => l && l.id === laneId);
  return { always: 'on', never: 'off' }[lane?.probe?.kind] ?? null;
}

function cmdConfigSetLane(laneId, onOff, args) {
  if (RETIRED_REGISTRY_LANE_IDS.indexOf(laneId) !== -1) return 0;
  const known = knownLaneIds();
  if (known === null) {
    console.error(`himmelctl: cannot validate lane id — base lane registry ${lanesBasePath()} is missing or unreadable`);
    return 2;
  }
  if (known.indexOf(laneId) === -1) {
    console.error(`himmelctl: unknown lane id '${laneId}' (known: ${known.join(', ') || '(none)'})`);
    return 2;
  }
  const probeKind = onOff === 'on' ? 'always' : 'never';
  const target = lanesLocalPath();
  const before = laneChoice(laneId);
  if (args.dryRun) {
    console.log(`DRY: lane '${laneId}' -> probe.kind=${probeKind} (would write to ${target})`);
    return 0;
  }
  const script = path.join(repoRoot(), 'scripts', 'lanes', 'set-lane-override.mjs');
  const r = spawnSync(process.execPath, [script, laneId, probeKind, '--file', target], { encoding: 'utf8' });
  if (r.error || r.status !== 0) {
    const detail = (r.stderr || (r.error && r.error.message) || '').trim();
    console.error(`himmelctl: failed to write lane override via ${script}${detail ? `: ${detail}` : ''}`);
    return 1;
  }
  const profileNote = (r.stdout || '').includes('added to profileAllowlist')
    ? '; added to adopter profile allowlist'
    : '';
  console.log(`lane '${laneId}' -> probe.kind=${probeKind}${profileNote} (written to ${target})`);
  settingsHistoryLib.record([{ name: `lanes.${laneId}`, layer: 'lanes', from: before, to: onOff }]);
  return 0;
}

function cmdConfigGetLane(laneId) {
  if (RETIRED_REGISTRY_LANE_IDS.indexOf(laneId) !== -1) return 0;
  const target = lanesLocalPath();
  const base = readLanesBase();
  if (!laneId) {
    console.log(`lanes overlay: ${target}`);
    if (!fs.existsSync(target)) {
      console.log('  (no overrides — scripts/lanes/lanes.json applies as-is)');
      console.log('profile suppression: no adopter profile allowlist');
      return 0;
    }
    const local = readLanesLocal();
    console.log(JSON.stringify(withoutRetiredLanes(local), null, 2));
    if (!base) {
      console.log('profile suppression: unknown (base lane registry is missing or unreadable)');
      return 0;
    }
    const suppressed = base.lanes
      .filter((lane) => lane && laneProfileState(base, local, lane.id) === 'suppressed-by-profile')
      .map((lane) => lane.id);
    console.log(`profile policy suppresses when base probes pass: ${suppressed.length > 0 ? suppressed.join(', ') : '(none)'}`);
    return 0;
  }
  const local = readLanesLocal();
  const override = (local.lanes || []).find((l) => l && l.id === laneId);
  const profileState = laneProfileState(base, local, laneId);
  console.log(override
    ? `lane '${laneId}': override probe.kind=${override.probe && override.probe.kind}`
    : `lane '${laneId}': no override (falls back to the base probe in scripts/lanes/lanes.json)`);
  console.log(`lane '${laneId}' profile: ${profileState === 'suppressed-by-profile'
    ? 'suppressed-by-profile when its base probe passes'
    : profileState}`);
  return 0;
}

function cmdConfigSetHook(hookPath, onOff, args) {
  if (hookPath.length === 1 && hookPath[0] === 'improveOnSubmit') {
    console.error('himmelctl: hooks.improveOnSubmit is not settable via config — '
      + 'IMPROVE_ON_SUBMIT is a launching-shell-only env var that no file himmelctl '
      + 'writes can activate.');
    console.error(onOff === 'on'
      ? '  To enable: export IMPROVE_ON_SUBMIT=1 in the shell that launches claude, then restart the session.'
      : '  To disable: unset IMPROVE_ON_SUBMIT in the launching shell, then restart the session.');
    return 2;
  }
  if (hookPath.length === 2 && hookPath[0] === 'plugin') {
    const name = hookPath[1];
    if (hookPluginNames().indexOf(name) === -1) {
      console.error(`himmelctl: unknown plugin '${name}' (known: ${hookPluginNames().join(', ')})`);
      return 2;
    }
    const verb = onOff === 'on' ? 'enable' : 'disable';
    const line = `claude plugin ${verb} ${name}`;
    if (args.dryRun) {
      console.log(`DRY: ${line}`);
      return 0;
    }
    console.log(`himmelctl: ${line}`);
    const r = spawnSync(resolveBash(), ['-c', line], { stdio: 'inherit' });
    if (r.error) {
      console.error(`himmelctl: failed to launch: ${r.error.message}`);
      return 1;
    }
    if (r.status !== 0) {
      console.error(`himmelctl: command exited ${r.status}: ${line}`);
      return 1;
    }
    return 0;
  }
  console.error(`himmelctl: unknown hook path: hooks.${hookPath.join('.')}`);
  return 2;
}

function cmdConfigGet(pathParts) {
  const [ns, ...rest] = pathParts;
  if (ns === 'initiative') {
    if (rest.length > 1) {
      console.error(`himmelctl: config get: over-qualified path 'initiative.${rest.join('.')}' — expected 'initiative' or 'initiative.<step>'`);
      return 2;
    }
    if (rest.length === 1 && INITIATIVE_WORKERS.indexOf(rest[0]) === -1) {
      console.error(`himmelctl: config get: unknown initiative step '${rest[0]}' (known: ${INITIATIVE_WORKERS.join(', ')})`);
      return 2;
    }
    return cmdConfigGetInitiative(rest[0]);
  }
  if (ns === 'lanes') {
    if (rest.length > 1) {
      console.error(`himmelctl: config get: over-qualified path 'lanes.${rest.join('.')}' — expected 'lanes' or 'lanes.<id>'`);
      return 2;
    }
    if (rest.length === 1) {
      const known = knownLaneIds();
      if (known === null) {
        console.error(`himmelctl: cannot validate lane id — base lane registry ${lanesBasePath()} is missing or unreadable`);
        return 2;
      }
      if (known.indexOf(rest[0]) === -1) {
        console.error(`himmelctl: unknown lane id '${rest[0]}' (known: ${known.join(', ') || '(none)'})`);
        return 2;
      }
    }
    return cmdConfigGetLane(rest[0]);
  }
  if (pathParts.join('.') === 'tracker.teamMode') {
    const v = readConfigVar(TEAM_MODE_KEY).value.trim().toLowerCase();
    console.log(['on', '1', 'true'].includes(v) ? 'on' : 'off');
    return 0;
  }
  if (pathParts.join('.') === 'status.operatorView') {
    const v = readConfigVar(OPERATOR_VIEW_KEY).value.trim().toLowerCase();
    console.log(['on', '1', 'true'].includes(v) ? 'on' : 'off');
    return 0;
  }
  if (ns === 'hooks') {
    if (rest.length === 2 && rest[0] === 'plugin' && hookPluginNames().indexOf(rest[1]) === -1) {
      console.error(`himmelctl: config get: unknown plugin '${rest[1]}' (known: ${hookPluginNames().join(', ')})`);
      return 2;
    }
    const validShape = rest.length === 0
      || (rest.length === 1 && rest[0] === 'improveOnSubmit')
      || (rest.length === 2 && rest[0] === 'plugin');
    if (!validShape) {
      console.error(`himmelctl: config get: unknown hook path 'hooks.${rest.join('.')}' — expected 'hooks', 'hooks.improveOnSubmit', or 'hooks.plugin.<name>'`);
      return 2;
    }
    console.error('himmelctl: config get does not report hook state — hooks are not a readable config value.');
    console.error('  hooks.improveOnSubmit: launching-shell env var — check IMPROVE_ON_SUBMIT in the shell that launches claude.');
    console.error(`  hooks.plugin.<name>: claude-owned — run 'claude plugin list' for actual enabled state (known: ${hookPluginNames().join(', ')}).`);
    return 2;
  }
  console.error(`himmelctl: unknown config path: ${pathParts.join('.')}`);
  return 2;
}

const COMMIT_NAMES = new Map([['tracker', 'TRACKER'], ['ticketIdRequired', 'TICKET_ID_REQUIRED'], ['conventional', 'CONVENTIONAL_COMMITS']]);

function commitRulesNow(args) {
  const kv = {};
  for (const k of ['TRACKER', 'TICKET_ID_REQUIRED', 'TICKET_ID_PATTERN']) {
    const v = (args.layer ? confValue(k) : readConfigVar(k)).value;
    if (v) kv[k] = v;
  }
  return {
    tracker: kv.TRACKER || ((process.env.JIRA_PROJECT_KEY || '').trim() === '' ? 'none' : 'jira'),
    ticketIdRequired: kv.TICKET_ID_REQUIRED !== '0',
    ...(commitRulesPatternOk(kv.TICKET_ID_PATTERN) ? { ticketIdPattern: kv.TICKET_ID_PATTERN } : {}),
  };
}

function withTracker(cr, value) {
  const next = { ...cr, tracker: value };
  if (value !== cr.tracker && commitProjectConf()) {
    delete next.ticketIdPattern;
    if (cr.tracker === 'none') next.ticketIdRequired = true;
  }
  return next;
}

function commitValueProblem(key, value) {
  if (key === 'conventional') return ['on', 'pull-requests', 'off'].includes(value) ? '' : `value must be 'on', 'pull-requests' or 'off' (got '${value}')`;
  if (key !== 'tracker') return value === 'on' || value === 'off' ? '' : `value must be 'on' or 'off' (got '${value}')`;
  if (!TRACKERS.includes(value)) return `commit.tracker must be 'jira', 'github', 'local' or 'none' (got '${value}')`;
  return value === 'github' && !projectOnGithub() ? NOT_ON_GITHUB : '';
}

function cmdConfigSetCommit(rest, value, args) {
  const key = rest.join('.');
  const name = COMMIT_NAMES.get(key);
  if (!name) {
    console.error(`himmelctl: config set: unknown path 'commit.${key}'`);
    return 2;
  }
  const problem = commitValueProblem(key, value);
  if (problem) {
    console.error(`himmelctl: config set: ${problem}`);
    return 2;
  }
  const writeOne = () => (writeConfigVar(name, { on: '1', off: '0' }[value] || value, args, confTargets(name, args)) ? 0 : 1);
  if (key === 'conventional') return writeOne();
  let now;
  try { now = commitRulesNow(args); } catch (e) {
    console.error(`himmelctl: config set: could not read ${e.path || commitRulesPath()}: ${e.message}`);
    return 1;
  }
  if (key === 'ticketIdRequired' && now.tracker === 'none') {
    if (value === 'off') return writeOne();
    console.error("himmelctl: config set: commit.ticketIdRequired needs a tracker; set commit.tracker to 'jira', 'github' or 'local' first");
    return 2;
  }
  if (args.layer && !(args.layer === 'project' && commitProjectConf())) return writeOne();
  const commitRules = key === 'tracker' ? withTracker(now, value) : { ...now, ticketIdRequired: value === 'on' };
  if (args.dryRun) { previewCommitRules({ commitRules }); return 0; }
  return applyCommitRulesStep({ commitRules }).rc;
}

const CONFIG_PATH_KEYS = { 'handover.root': 'HANDOVER_DIR', 'luna.vaultPath': 'LUNA_VAULT_PATH', 'himmel.repo': 'HIMMEL_REPO' };
function cmdConfigSetPath(name, value, args) {
  const key = CONFIG_PATH_KEYS[name];
  if (!behaviourConfigLib.confPathOk(value)) {
    console.error(`himmelctl: config set: ${name} must be an absolute path with no '.' or '..' part, quote, '#', '$', backslash or control character`);
    return 2;
  }
  if (key === 'LUNA_VAULT_PATH' || key === 'HIMMEL_REPO') {
    let isDir = false;
    try { isDir = fs.statSync(value).isDirectory(); } catch (_e) { }
    if (!isDir) {
      console.error(`himmelctl: config set: ${name} ${value} is not a directory`);
      return 2;
    }
  }
  if (key === 'HANDOVER_DIR' && !args.dryRun) return writeHandoverDir(value, args) ? 0 : 1;
  return writeConfigVar(key, value, args, confTargets(key, args)) ? 0 : 1;
}

const TEAM_MODE_KEY = 'HIMMEL_TRACKER_TEAM_MODE';
const MINERVA_GATE_PATH = 'minerva.gate';
const MINERVA_GATE_KEY = 'HIMMEL_MINERVA_GATE';
const OPERATOR_VIEW_KEY = 'HIMMEL_STATUS_OPERATOR_VIEW';

const TEST_PROJECT_KEY = 'JIRA_TEST_PROJECT';
function jiraLiveTest(candidate) {
  const cli = process.env.HIMMELCTL_JIRA_CLI || path.join(repoRoot(), 'scripts', 'jira', 'dist', 'index.js');
  const cannot = `himmelctl: config set: the jira live-test verb cannot run (${cli}); build it with: npm --prefix scripts/jira run build`;
  if (!fs.existsSync(cli)) return { error: cannot };
  const r = spawnSync(process.execPath, [cli, 'live-test', '--json', ...(candidate === undefined ? [] : ['--candidate', candidate])], { encoding: 'utf8' });
  if (r.error || r.status !== 0) return { error: cannot };
  try {
    const out = JSON.parse(r.stdout);
    return { testProject: out.test_project || null, problem: out.problem || null };
  } catch (_e) {
    return { error: cannot };
  }
}

function cmdConfigSetTestProject(value, args) {
  if (!/^[A-Z][A-Z0-9]+$/.test(value)) {
    console.error(`himmelctl: config set: jira.testProject ${JSON.stringify(value)} refused: not a Jira project key (^[A-Z][A-Z0-9]+$)`);
    return 2;
  }
  const asked = jiraLiveTest(value);
  if (asked.error) { console.error(asked.error); return 2; }
  if (asked.testProject !== value) {
    console.error(`himmelctl: config set: jira.testProject ${value} refused: ${asked.problem || 'the live-test verb did not accept it'}`);
    return 2;
  }
  if (!writeConfigVar(TEST_PROJECT_KEY, value, args, confTargets(TEST_PROJECT_KEY, args))) return 1;
  if (args.dryRun) return 0;
  const now = jiraLiveTest();
  if (now.error) { console.error(now.error); return 1; }
  if (now.testProject !== value) {
    console.error(`himmelctl: config set: jira.testProject ${value} was written but does not resolve: ${now.problem || `the verb reads ${now.testProject}`}`);
    return 1;
  }
  return 0;
}

function cmdConfigSet(pathParts, value, args) {
  if (pathParts[0] === 'commit') return cmdConfigSetCommit(pathParts.slice(1), value, args);
  if (Object.prototype.hasOwnProperty.call(CONFIG_PATH_KEYS, pathParts.join('.'))) return cmdConfigSetPath(pathParts.join('.'), value, args);
  if (pathParts.join('.') === 'jira.testProject') return cmdConfigSetTestProject(value, args);
  if (value !== 'on' && value !== 'off') {
    console.error(`himmelctl: config set: value must be 'on' or 'off' (got '${value}')`);
    return 2;
  }
  const [ns, ...rest] = pathParts;
  if (pathParts.join('.') === 'tracker.teamMode') return writeConfigVar(TEAM_MODE_KEY, value, args, confTargets(TEAM_MODE_KEY, args)) ? 0 : 1;
  if (pathParts.join('.') === 'status.operatorView') return writeConfigVar(OPERATOR_VIEW_KEY, value, args, confTargets(OPERATOR_VIEW_KEY, args)) ? 0 : 1;
  if (pathParts.join('.') === MINERVA_GATE_PATH) return writeConfigVar(MINERVA_GATE_KEY, value, args, confTargets(MINERVA_GATE_KEY, args)) ? 0 : 1;
  if (ns === 'initiative' && rest.length === 1) return cmdConfigSetInitiative(rest[0], value, args);
  if (ns === 'lanes' && rest.length === 1) return cmdConfigSetLane(rest[0], value, args);
  if (ns === 'hooks' && rest.length >= 1) return cmdConfigSetHook(rest, value, args);
  console.error(`himmelctl: config set: unknown path '${pathParts.join('.')}'`);
  return 2;
}

const COMMIT_KEYS = ['TRACKER', 'TICKET_ID_REQUIRED', 'CONVENTIONAL_COMMITS'];
const CONF_GET_KEYS = { ...CONFIG_PATH_KEYS, 'jira.testProject': 'JIRA_TEST_PROJECT', 'commit.tracker': 'TRACKER', 'commit.ticketIdRequired': 'TICKET_ID_REQUIRED', 'commit.conventional': 'CONVENTIONAL_COMMITS', [MINERVA_GATE_PATH]: MINERVA_GATE_KEY };
const RESET_KEYS = { ...CONF_GET_KEYS, 'tracker.teamMode': 'HIMMEL_TRACKER_TEAM_MODE', 'status.operatorView': 'HIMMEL_STATUS_OPERATOR_VIEW', initiative: 'HIMMEL_INITIATIVE' };
const CONF_KEYS = new Map(require('./lib/config-keys.json').keys.filter((k) => k.class === 'config' && !k.envOnly).map((k) => [k.name, k]));
const PLAIN_KEYS = new Map([...CONF_KEYS].filter(([name]) => !Object.values(RESET_KEYS).includes(name)));
const confFacts = (key) => ({ key, explanation: CONF_KEYS.get(key).explanation, layers: behaviourConfigLib.layersOf(key) });

function confKeyOf(keys) {
  const dotted = keys.join('.');
  if (PLAIN_KEYS.has(dotted)) return dotted;
  return RESET_KEYS[keys[0] === 'initiative' ? 'initiative' : dotted];
}

function refuseConfWrite(verb, keys, args) {
  const dotted = keys.join('.');
  const key = confKeyOf(keys);
  const plain = PLAIN_KEYS.has(dotted);
  if (args.layer) {
    const allowed = key ? behaviourConfigLib.layersOf(key) : [];
    if (!allowed.includes(args.layer)) {
      console.error(`himmelctl: config ${verb}: ${dotted} ${key ? `can stand in: ${allowed.join(', ')}` : 'has one place only; leave --layer out'}`);
      return 2;
    }
    const file = behaviourConfigLib.layerFile(args.layer);
    if (!file) {
      console.error(`himmelctl: config ${verb}: --layer ${args.layer} needs a git project; run it in the project's folder`);
      return 2;
    }
    const problem = args.layer === 'project-local' && verb === 'set' && behaviourConfigLib.ownConfProblem(file);
    if (problem) {
      console.error(`himmelctl: config set: ${file} is not read: ${problem}`);
      return 2;
    }
  }
  const project = (args.layer || '').startsWith('project');
  if (args.dryRun || !(plain || project)) return 0;
  const gate = require('./lib/operator-gate.js').check();
  if (gate.ok) return 0;
  console.error(`himmelctl: config ${verb}: ${dotted}${plain ? '' : ' for a project'} is operator-only: ${gate.reasons.join('; ')}`);
  return 3;
}

function cmdConfigSetPlain(key, value, args) {
  if (!behaviourConfigLib.valueFits(key, value)) {
    console.error(`himmelctl: config set: ${key} needs one line of text that himmel.conf can hold: no quotes around it, no blank at an end, no ' #' in it; to clear it use 'himmelctl config reset ${key}'`);
    return 2;
  }
  return writeConfigVar(key, value, args, confTargets(key, args)) ? 0 : 1;
}

const REGISTRY_PREFIXES = { guard: 'policy.guards', limit: 'policy.limits', feature: 'features' };

function isBehaviourPath(keys) {
  const dotted = keys.join('.');
  return ['initiative', 'lanes', 'commit', 'hooks'].includes(keys[0])
    || Object.prototype.hasOwnProperty.call(CONFIG_PATH_KEYS, dotted)
    || dotted === 'tracker.teamMode' || dotted === 'status.operatorView' || dotted === 'jira.testProject' || dotted === MINERVA_GATE_PATH;
}

const PATH_OF = new Map(Object.entries(RESET_KEYS).map(([name, key]) => [key, name]));

function configKeys(text) {
  return (PATH_OF.get(text) || text).split('.');
}

const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const { dig, setLeaf, dropLeaf } = lunaConfigLib;
const shown = (value) => (value === undefined || value === '' ? '(unset)' : typeof value === 'string' && !value.includes('\n') ? value : JSON.stringify(value));

const isClipPath = (dotted) => CLIP_PAGES.some((page) => page.path === dotted);
const NO_VAULT = 'No vault is set. Choose one first.';

function clipVault() {
  const vault = confValue('LUNA_VAULT_PATH').value;
  return vault && fs.existsSync(vault) ? vault : null;
}

async function withClips(verb, dotted, run) {
  const vault = clipVault();
  if (!vault) {
    console.error(`himmelctl: config ${verb}: ${NO_VAULT} himmelctl config set luna.vaultPath <folder>`);
    return 2;
  }
  try {
    console.log(await run(vault));
    return 0;
  } catch (e) {
    console.error(`himmelctl: config ${verb}: ${e.message}`);
    return 2;
  }
}

async function changeClip(vault, name, dryRun, write) {
  const from = (await clipConfigLib.own(vault, name)) || null;
  const file = await write();
  if (!dryRun) settingsHistoryLib.record([{ name, layer: 'vault', vault, from, to: await clipConfigLib.own(vault, name) }]);
  return file;
}

async function clipRow(name) {
  const vault = clipVault();
  if (!vault) return { value: null, layer: 'default', blocked: NO_VAULT };
  try {
    return await clipConfigLib.read(vault, name);
  } catch (e) {
    return { value: null, layer: 'vault', blocked: `${e.message}. Repair the file first.` };
  }
}

function clipPage(name, got) {
  const page = PAGE_SETTINGS.get(name);
  const options = page.options && page.options.map((o) => (got.blocked ? { ...o, blocked: got.blocked } : o));
  return { page: { ...page, ...(options ? { options } : {}), ...(got.default ? { default: got.default } : {}), ...(got.from ? { from: got.from } : {}), ...(got.broken ? { broken: got.broken } : {}), ...(got.blocked && !options ? { blocked: got.blocked } : {}) }, choice: got.value };
}

async function addClips(match, add, json) {
  for (const { path: name, explanation } of CLIP_PAGES.filter((page) => match(page.path))) {
    const got = await clipRow(name);
    add(name, got.value, got.layer, { explanation, ...(json ? clipPage(name, got) : { blocked: got.blocked ?? got.broken }) });
  }
}

function guardRegistry() {
  return JSON.parse(fs.readFileSync(path.join(repoRoot(), 'scripts', 'guardrails', 'guards.json'), 'utf8'));
}

function featureNames() {
  return fs.readFileSync(path.join(repoRoot(), 'scripts', 'lib', 'flags.tsv'), 'utf8').split('\n')
    .map((line) => line.split('\t')).filter((cols) => cols.length === 6 && cols[4] === 'operator').map((cols) => cols[0]);
}

function policyModule() {
  return import(require('url').pathToFileURL(path.join(repoRoot(), 'scripts', 'lib', 'policy.mjs')).href);
}

function warnMovedHome() {
  const passwd = os.userInfo().homedir;
  const home = process.env.HOME;
  if (!home || path.resolve(home) === path.resolve(passwd)) return;
  console.error(`himmelctl: WARN: HOME (${home}) is not your passwd home (${passwd}); config.json is ${lunaConfigLib.configReadPath()}`);
}

function inspectConfig() {
  try {
    return lunaConfigLib.inspectFull();
  } catch (e) {
    console.error(`himmelctl: config: ${e.message}`);
    return null;
  }
}

function confValue(key, which) {
  const got = behaviourConfigLib.explain(key, envFilePath(), undefined, which);
  return { value: got.value, layer: got.layer };
}

async function registryTarget(keys) {
  const dotted = keys.join('.');
  if (keys.length === 3 && dotted.startsWith('policy.guards.')) return { kind: 'guard', name: keys[2], known: guardRegistry().guards.some((g) => g.id === keys[2]) };
  if (keys.length > 2 && dotted.startsWith('policy.limits.')) {
    const name = keys.slice(2).join('.');
    return Object.prototype.hasOwnProperty.call(guardRegistry().limits, name) ? { kind: 'limit', name, known: true } : null;
  }
  if (keys.length === 2 && keys[0] === 'features') return { kind: 'feature', name: keys[1], known: featureNames().includes(keys[1]) };
  return null;
}

async function cmdConfigGetPath(keys) {
  const dotted = keys.join('.');
  if (Object.prototype.hasOwnProperty.call(CONF_GET_KEYS, dotted) || PLAIN_KEYS.has(dotted)) {
    warnMovedHome();
    const got = confValue(confKeyOf(keys));
    console.log(`${dotted}: ${shown(got.value)} (layer: ${got.layer})`);
    return 0;
  }
  if (isClipPath(dotted)) {
    return withClips('get', dotted, async (vault) => {
      const got = await clipConfigLib.read(vault, dotted);
      return `${dotted}: ${shown(got.value ?? undefined)} (layer: ${got.layer})${got.broken ? `\n    ${got.broken}` : ''}`;
    });
  }
  if (isBehaviourPath(keys)) return cmdConfigGet(keys);
  const target = await registryTarget(keys);
  if (!lunaConfigLib.pathSpec(keys) || (target && !target.known)) {
    console.error(`himmelctl: unknown config path: ${dotted}`);
    return 2;
  }
  warnMovedHome();
  let got;
  if (target) {
    got = (await policyModule()).explain(target.kind, target.name);
  } else {
    const inspected = inspectConfig();
    if (!inspected) return 1;
    got = { value: dig(inspected.doc, keys), layer: dig(inspected.raw, keys) === undefined ? 'default' : 'config.json' };
  }
  console.log(`${dotted}: ${shown(got.value)} (layer: ${got.layer})`);
  return 0;
}

function printConfigRow(row) {
  const guard = row.tier ? ` tier=${row.tier} mustRun=${row.mustRun}` : '';
  console.log(`${row.path}: ${shown(row.value === null ? undefined : row.value)} (layer: ${row.layer})${guard}${row.protected || row.operatorOnly ? ' [operator-only]' : ''}`);
  if (row.explanation) console.log(`    ${row.explanation}`);
  if (row.blocked) console.log(`    ${row.blocked}`);
}

function unsetMeans(name) {
  if (name === 'commit.conventional') return projectMode('commit-rule') ? 'off' : 'on';
  if (name === MINERVA_GATE_PATH) return 'on';
  if (name !== 'commit.ticketIdRequired') return null;
  const chosen = Object.fromEntries(['TRACKER', 'JIRA_PROJECT_KEY', 'TICKET_ID_PATTERN'].map((key) => [key, confValue(key).value || '']));
  return projectMode('required', { ...chosen, TICKET_ID_REQUIRED: '' }) === '1' ? 'on' : 'off';
}

function choiceOf(name, value) {
  const onOff = (PAGE_SETTINGS.get(name)?.options || []).some((o) => o.value === 'on');
  return (onOff && { 1: 'on', 0: 'off' }[value]) || value || null;
}

function pageOf(name, value) {
  const page = PAGE_SETTINGS.get(name);
  if (!page) return {};
  const key = RESET_KEYS[name];
  const blocked = {};
  if (name === 'commit.tracker' && !projectOnGithub()) blocked.github = 'This project\'s address is not on GitHub.';
  if (name === 'commit.ticketIdRequired' && confValue('TRACKER').value === 'none') blocked.on = 'There is no ticket to name. Choose where the tickets are first.';
  const unset = unsetMeans(name);
  const options = page.options && page.options.map((o) => (blocked[o.value] ? { ...o, blocked: blocked[o.value] } : o));
  return { page: { ...page, ...(options ? { options } : {}), ...(unset ? { default: unset } : {}) }, choice: choiceOf(name, value),
    ...(behaviourConfigLib.layersOf(key).includes('project') ? { perProject: true, common: choiceOf(name, confValue(key, { own: false }).value) } : {}) };
}


async function cmdConfigList(prefix, args) {
  const keys = prefix ? configKeys(prefix) : [];
  const want = keys.join('.');
  const match = (p) => !want || p === want || p.startsWith(`${want}.`);
  warnMovedHome();
  const inspected = inspectConfig();
  if (!inspected) return 1;
  const rows = [];
  const add = (p, value, layer, extra) => rows.push({ path: p, value: value === undefined ? null : value, layer, protected: lunaConfigLib.isProtectedPath(p), ...extra });
  const fromDoc = (p) => add(p, dig(inspected.doc, p.split('.')), dig(inspected.raw, p.split('.')) === undefined ? 'default' : 'config.json');

  const registry = guardRegistry();
  const workflow = registry.guards.filter((g) => g.tier === 'workflow');
  const registered = [
    ...workflow.map((g) => ({ path: `${REGISTRY_PREFIXES.guard}.${g.id}`, kind: 'guard', name: g.id, extra: { tier: g.tier, mustRun: g.mustRun } })),
    ...Object.keys(registry.limits).map((name) => ({ path: `${REGISTRY_PREFIXES.limit}.${name}`, kind: 'limit', name })),
    ...featureNames().map((name) => ({ path: `${REGISTRY_PREFIXES.feature}.${name}`, kind: 'feature', name })),
  ].filter((entry) => match(entry.path));
  if (registered.length > 0) {
    const found = (await policyModule()).explainAll(registered);
    registered.forEach((entry, i) => add(entry.path, found[i].value, found[i].layer, entry.extra));
  }
  const hardGuards = !want || match(REGISTRY_PREFIXES.guard) || want === REGISTRY_PREFIXES.guard
    ? registry.guards.length - workflow.length : 0;

  for (const section of lunaConfigLib.sections().filter((s) => s.kind !== 'clips')) {
    if (section.kind === 'registry') continue;
    if (section.kind === 'upperScalars') {
      const scalars = isObject(inspected.doc.policy) ? inspected.doc.policy : {};
      for (const key of Object.keys(scalars)) if (/^[A-Z][A-Z0-9_]*$/.test(key) && match(`policy.${key}`)) fromDoc(`policy.${key}`);
      continue;
    }
    if (section.kind === 'behaviour' && section.path === 'lanes') {
      if (!match('lanes') && !want.startsWith('lanes.')) continue;
      let overrides;
      try {
        overrides = readLanesLocal().lanes.filter((l) => l && l.id && l.probe && l.probe.kind);
      } catch (e) {
        console.error(`himmelctl: config list: ${e.message}`);
        return 1;
      }
      if (overrides.length === 0 && match('lanes')) add('lanes', null, 'default');
      for (const lane of overrides.filter((l) => match(`lanes.${l.id}`))) {
        const kind = lane.probe.kind;
        add(`lanes.${lane.id}`, kind === 'always' ? 'on' : kind === 'never' ? 'off' : kind, path.basename(lanesLocalPath()));
      }
      continue;
    }
    if (section.kind === 'behaviour') {
      const names = section.path === 'commit' ? ['commit.tracker', 'commit.ticketIdRequired', 'commit.conventional'] : [section.path];
      for (const name of names.filter(match)) {
        const key = RESET_KEYS[name];
        const got = key ? confValue(key) : { value: null, layer: 'external' };
        add(name, got.value, got.layer, { ...(key && confFacts(key)), ...(args.json ? pageOf(name, got.value) : {}) });
      }
      continue;
    }
    if (match(section.path)) fromDoc(section.path);
  }
  await addClips(match, add, args.json);
  for (const name of [...PLAIN_KEYS.keys()].filter(match)) {
    const got = confValue(name);
    add(name, got.value, got.layer, { protected: false, operatorOnly: true, ...confFacts(name) });
  }
  if (rows.length === 0 && want) {
    if (!lunaConfigLib.pathSpec(keys)) {
      console.error(`himmelctl: config list: unknown path '${want}'`);
      return 2;
    }
    fromDoc(want);
  }

  const invalid = [...inspected.errors.map((message) => ({ path: message.slice(0, message.indexOf(': ')).replace(/^\$\./, ''), reason: message.slice(message.indexOf(': ') + 2) })), ...inspected.invalid];
  if (args.json) {
    process.stdout.write(`${JSON.stringify({ rows, hardGuards, invalid, unknown: inspected.unknown })}\n`);
    return 0;
  }
  rows.forEach(printConfigRow);
  if (hardGuards) console.log(`hard guards: ${hardGuards} (always enforce; not listed)`);
  for (const entry of invalid) console.log(`invalid: ${entry.path}: ${entry.reason}`);
  for (const entry of inspected.unknown) console.log(`unknown key: ${entry}`);
  return 0;
}

function parseConfigValue(keys, spec, text, asJson) {
  const dotted = keys.join('.');
  const bad = (expected) => ({ error: `${dotted} ${expected} (got '${text}')` });
  if (asJson) {
    try { return { value: JSON.parse(text) }; } catch (_e) { return bad('needs valid JSON'); }
  }
  let type = spec.type;
  if (type === 'registry') {
    const depth = keys[0] === 'features' ? 1 : 2;
    if (keys.length <= depth) return bad('needs --json');
    type = dotted.startsWith('policy.guards.') ? 'string' : dotted.startsWith('policy.limits.') ? 'int' : 'boolean';
  }
  const integer = /^-?\d+$/.test(text) && Number.isSafeInteger(Number(text));
  if (type === 'boolean') {
    if (text === 'on' || text === 'true') return { value: true };
    if (text === 'off' || text === 'false') return { value: false };
    return bad('must be on, off, true or false');
  }
  if (type === 'int' || type === 'exact') return integer ? { value: Number(text) } : bad('must be a whole number');
  if (type === 'hours') return text.trim() !== '' && Number.isFinite(Number(text)) ? { value: Number(text) } : bad('must be a number');
  if (type === 'stringOrNull') return { value: text === 'null' ? null : text };
  if (type === 'free') {
    if (text === 'true' || text === 'false') return { value: text === 'true' };
    return { value: integer ? Number(text) : text };
  }
  if (['object', 'vm', 'record', 'map', 'graphChoices', 'stringArray', 'salusBlocklist', 'cuts'].includes(type)) return bad('needs --json');
  return { value: text };
}

async function writeConfigDoc(verb, dotted, mutator, args, done) {
  const exitFor = (e) => {
    console.error(`himmelctl: config ${verb}: ${e.message}`);
    return e.code === 'EINVALID_CONFIG' ? 2 : e.code === 'EOPERATOR' ? 3 : 1;
  };
  let changed;
  try {
    ({ changed } = lunaConfigLib.preview(mutator));
  } catch (e) {
    return exitFor(e);
  }
  const toConfirm = verb === 'set' ? lunaConfigLib.sections().filter((entry) => entry.confirm && changed.some((leaf) => `${leaf}.`.startsWith(`${entry.path}.`))) : [];
  for (const entry of toConfirm) console.log(`${entry.path}: ${entry.explanation}`);
  if (args.dryRun) {
    console.log(`DRY: ${done} (would write to ${lunaConfigLib.configReadPath()})`);
    return 0;
  }
  if (lunaConfigLib.isProtectedPath(dotted)) {
    const gate = require('./lib/operator-gate.js').check({ requireTty: true });
    if (!gate.ok) {
      console.error(`himmelctl: config ${verb}: ${dotted} is operator-only: ${gate.reasons.join('; ')}`);
      console.error("  run it in your own terminal (T3 Code's counts too), not through a session or a ! prefix.");
      return 3;
    }
  }
  if (toConfirm.length > 0 && !/^y(es)?$/i.test((await askLineSafe(`${done}? [y/N] `)).trim())) {
    console.error(`himmelctl: config ${verb}: not confirmed, nothing written`);
    return 3;
  }
  let result;
  try {
    result = lunaConfigLib.update(mutator, { reason: `himmelctl config ${verb}` });
  } catch (e) {
    return exitFor(e);
  }
  console.log(result.changed.length > 0 ? `${done} (written to ${lunaConfigLib.configPath()})` : `${dotted} unchanged`);
  const unaudited = result.backupId && !result.audited && result.changed.some((leaf) => lunaConfigLib.isProtectedPath(leaf));
  return unaudited ? 4 : 0;
}

function cmdConfigSetAny(keys, text, args) {
  const dotted = keys.join('.');
  const refused = refuseConfWrite('set', keys, args);
  if (refused) return refused;
  if (PLAIN_KEYS.has(dotted)) return cmdConfigSetPlain(dotted, text, args);
  if (dotted === 'initiative') {
    const strange = text === INITIATIVE_OFF ? [] : text.split(',').filter((step) => !INITIATIVE_WORKERS.includes(step));
    if (strange.length) {
      console.error(`himmelctl: config set: HIMMEL_INITIATIVE takes '${INITIATIVE_OFF}' or steps with commas between them (got '${text}'; known: ${INITIATIVE_WORKERS.join(', ')})`);
      return 2;
    }
    return writeConfigVar('HIMMEL_INITIATIVE', text, args, confTargets('HIMMEL_INITIATIVE', args)) ? 0 : 1;
  }
  if (args.json && (isBehaviourPath(keys) || isClipPath(dotted))) {
    console.error(`himmelctl: config set: --json does not apply to ${dotted}`);
    return 2;
  }
  if (isBehaviourPath(keys)) return cmdConfigSet(keys, text, args);
  if (isClipPath(dotted)) {
    return withClips('set', dotted, async (vault) => {
      const file = await changeClip(vault, dotted, args.dryRun, () => clipConfigLib.set(vault, dotted, text, args));
      return `${args.dryRun ? 'DRY: ' : ''}${dotted} -> ${shown(text)} (${args.dryRun ? 'would write' : 'written'} to ${file})`;
    });
  }
  const spec = lunaConfigLib.pathSpec(keys);
  if (!spec) {
    console.error(`himmelctl: config set: unknown path '${dotted}'`);
    return 2;
  }
  const parsed = parseConfigValue(keys, spec, text, args.json);
  if (parsed.error) {
    console.error(`himmelctl: config set: ${parsed.error}`);
    return 2;
  }
  return writeConfigDoc('set', dotted, (doc) => { setLeaf(doc, keys, parsed.value); }, args, `${dotted} -> ${shown(parsed.value)}`);
}

function cmdConfigReset(keys, args) {
  const dotted = keys.join('.');
  const refused = refuseConfWrite('reset', keys, args);
  if (refused) return refused;
  if (Object.prototype.hasOwnProperty.call(RESET_KEYS, dotted) || PLAIN_KEYS.has(dotted)) {
    const key = confKeyOf(keys);
    const targets = args.layer
      ? confTargets(key, args).filter((file) => behaviourConfigLib.sets(file, key))
      : behaviourConfigLib.layersSetting(key, envFilePath());
    if (targets.length === 0) console.log(`${dotted} is not set${args.layer === 'project' ? ' in this project' : ''}`);
    for (const target of targets) {
      if (args.dryRun) {
        console.log(`DRY: remove ${key} (would write to ${target})`);
        continue;
      }
      try {
        behaviourConfigLib.upsertConfEntries(target, [], key === 'TRACKER' && args.layer === 'project' ? [key, 'TICKET_ID_PATTERN'] : [key]);
      } catch (e) {
        console.error(`himmelctl: config reset: could not remove ${key} from ${target}: ${e.message}`);
        return 1;
      }
      console.log(`${key} removed (written to ${target})`);
    }
    return 0;
  }
  if (isClipPath(dotted)) {
    return withClips('reset', dotted, async (vault) => {
      if ((await clipConfigLib.own(vault, dotted)) === null) return `${dotted} is not set`;
      if (args.dryRun) return `DRY: remove ${dotted}`;
      return `${dotted} removed (from ${await changeClip(vault, dotted, false, () => clipConfigLib.reset(vault, dotted))})`;
    });
  }
  if (isBehaviourPath(keys)) {
    console.error(`himmelctl: config reset: ${dotted} has no reset; use 'himmelctl config set'`);
    return 2;
  }
  if (!lunaConfigLib.pathSpec(keys)) {
    console.error(`himmelctl: config reset: unknown path '${dotted}'`);
    return 2;
  }
  const inspected = inspectConfig();
  if (!inspected) return 1;
  const current = dig(inspected.raw, keys);
  if (current === undefined) {
    console.log(`${dotted} is not set`);
    return 0;
  }
  if (isObject(current) && Object.keys(current).length > 0) {
    for (const leaf of lunaConfigLib.changedLeaves(current, {})) console.log(`  ${dotted}.${leaf}`);
    if (!args.yes && !args.dryRun) {
      console.error(`himmelctl: config reset: ${dotted} has the settings listed above; pass --yes to remove them`);
      return 2;
    }
  }
  return writeConfigDoc('reset', dotted, (doc) => { dropLeaf(doc, keys); }, args, `${dotted} removed`);
}

async function printChoices(withOptions) {
  let section = '';
  for (const [name, page] of PAGE_SETTINGS) {
    if (page.section !== section) {
      section = page.section;
      console.log(`\n${section}, ${isClipPath(name) ? 'for every project that uses your vault' : 'for the project in this folder'}`);
    }
    printConfigRow({ path: name, ...(isClipPath(name) ? { ...await clipRow(name), explanation: page.explanation } : { ...confValue(CONF_GET_KEYS[name]), ...confFacts(CONF_GET_KEYS[name]) }) });
    for (const o of withOptions ? page.options || [] : []) console.log(`      ${o.value}: ${o.label}. ${o.help}`);
  }
}

async function cmdConfigHelp() {
  console.log(`himmelctl config list [<prefix>]        every setting, its value and where the value comes from
himmelctl config get <name>             one setting
himmelctl config set <name> <value>     change it
himmelctl config reset <name>           back to what Himmel comes with
himmelctl config history                what was changed, when, and from where
himmelctl config put-back <id>          write the old value of one line of the history again, after a question`);
  await printChoices(true);
  return 0;
}

async function cmdConfigHandoff() {
  const r = uiServiceLib.url('config');
  if (r.ok) {
    console.log(`Configure himmel in the UI: ${r.lines[0]}`);
  } else {
    console.log('Configure himmel in the UI. Open it with `himmelctl ui` (prints the link), or keep it running with `himmelctl ui --service install`.');
  }
  console.log('Scripts can still use `himmelctl config list|get|set|reset`; they read and write the same settings the UI shows.');
  console.log('What each choice means: `himmelctl config help`');
  await printChoices();
  return 0;
}

function putBackProblem(line, name, vault = clipVault()) {
  if (line.secret) return 'a key or password is never written down, so the old one is not here; save it again';
  if (line.tooLong) return 'the old value was too long to be written down';
  if (line.project && !fs.existsSync(line.project)) return `the project ${line.project} is not there any more`;
  if (line.layer === 'lanes') return line.from ? '' : 'a lane has no reset; switch it on or off';
  if (line.layer === 'vault' && isClipPath(name)) return line.vault === vault ? '' : `it belongs to the vault ${line.vault}, which is not the one that is set now`;
  const known = line.layer === 'config' ? line.name !== 'version' && lunaConfigLib.pathSpec(line.keys) : behaviourConfigLib.LAYERS.includes(line.layer) && confKeyOf(name.split('.'));
  return known ? '' : 'Himmel does not offer this setting any more';
}

function historyRows() {
  const vault = clipVault();
  return settingsHistoryLib.read().map((line) => {
    const name = PATH_OF.get(line.name) || line.name;
    const { title, section, item, options = [], input } = PAGE_SETTINGS.get(name) || {};
    const label = (value) => input === 'lines' ? (value ? 'Your own' : undefined) : options.find((o) => o.value === choiceOf(name, value))?.label;
    const { keys, ts, ...facts } = line;
    return { ...facts, time: ts, path: name, title, section, item, fromLabel: label(line.from), toLabel: label(line.to),
      protected: line.layer === 'config' && lunaConfigLib.isProtectedPath(line.name), canPutBack: putBackProblem(line, name, vault) === '' };
  });
}

function cmdConfigHistory(args) {
  const rows = historyRows();
  if (args.json) {
    process.stdout.write(`${JSON.stringify({ rows })}\n`);
    return 0;
  }
  if (rows.length === 0) console.log('No setting was changed since Himmel keeps this history.');
  for (const row of rows) {
    const change = row.secret || (row.tooLong ? 'changed (too long to show)' : `${shown(row.from ?? undefined)} -> ${shown(row.to ?? undefined)}`);
    const where = { project: `project ${row.project}`, 'project-local': `only you, in the project ${row.project}`, key: 'key or password', vault: 'your vault' }[row.layer] || 'this computer';
    console.log(`${row.id}  ${new Date(row.time).toLocaleString('sv-SE')}  ${row.path}: ${change}  (${where}, ${row.source === 'page' ? 'from the page' : 'himmelctl config'})`);
  }
  return 0;
}

async function cmdConfigPutBack(id, { yes, dryRun }) {
  const line = settingsHistoryLib.read().find((l) => l.id === id);
  const name = line && (PATH_OF.get(line.name) || line.name);
  const problem = line ? putBackProblem(line, name) : "the history has no line with this id; see 'himmelctl config history'";
  if (problem) {
    console.error(`himmelctl: config put-back: ${problem}`);
    return 2;
  }
  console.log(`${name} goes back to ${line.wasDefault ? 'its default' : shown(line.from ?? undefined)}, ${line.project ? `for the project ${line.project}${line.layer === 'project' ? '' : ', only for you'}` : line.layer === 'vault' ? 'in your vault' : 'for this computer'}`);
  if (dryRun) return 0;
  if (!yes && !/^y(es)?$/i.test((await askLineSafe('Write it? [y/N] ')).trim())) {
    console.error('himmelctl: config put-back: not confirmed, nothing written');
    return 3;
  }
  if (line.layer === 'config') {
    return line.wasDefault
      ? writeConfigDoc('reset', name, (doc) => { dropLeaf(doc, line.keys); }, {}, `${name} removed`)
      : writeConfigDoc('set', name, (doc) => { setLeaf(doc, line.keys, line.from); }, {}, `${name} -> ${shown(line.from)}`);
  }
  if (line.project) process.chdir(line.project);
  const args = ['lanes', 'vault'].includes(line.layer) ? {} : { layer: line.layer };
  return line.from === null ? cmdConfigReset(name.split('.'), args) : cmdConfigSetAny(name.split('.'), choiceOf(name, line.from), args);
}

function commitLayer(keys, args) {
  return args.layer === undefined && [...COMMIT_KEYS, MINERVA_GATE_KEY].includes(confKeyOf(keys)) && commitProjectConf() ? { ...args, layer: 'project' } : args;
}

async function cmdConfig(argv) {
  const args = { dryRun: false, json: false, yes: false };
  const positional = [];
  const flags = { list: ['--json'], history: ['--json'], 'put-back': ['--yes'], set: ['--json', '--layer'], reset: ['--yes', '--layer'] };
  const seen = [];
  const words = [...argv];
  while (words.length) {
    const a = words.shift();
    if (a === '--dry-run') { args.dryRun = true; continue; }
    if (a === '--layer') args.layer = words.shift() || '';
    if (/^--(?!-)\S*$/.test(a)) { seen.push(a); continue; }
    positional.push(a);
  }
  const action = positional[0];
  const stray = seen.find((a) => !(flags[action] || []).includes(a));
  if (stray !== undefined) {
    console.error(`himmelctl: config: unknown argument: ${stray}`);
    return 2;
  }
  if (args.layer !== undefined && !behaviourConfigLib.LAYERS.includes(args.layer)) {
    console.error(`himmelctl: config: --layer must be one of: ${behaviourConfigLib.LAYERS.join(', ')}`);
    return 2;
  }
  args.json = seen.includes('--json');
  args.yes = seen.includes('--yes');
  if (positional.length === 0) return cmdConfigHandoff();
  if (action === 'help') return cmdConfigHelp();
  if (action === 'history' && positional.length === 1) return cmdConfigHistory(args);
  if (action === 'put-back' && positional.length === 2) return cmdConfigPutBack(positional[1], args);
  if (action === 'list') {
    if (positional.length > 2) {
      console.error('himmelctl: config list takes at most one <prefix>');
      return 2;
    }
    return cmdConfigList(positional[1], args);
  }
  if (action === 'get') {
    if (positional.length !== 2) {
      console.error('himmelctl: config get requires exactly one <path>');
      return 2;
    }
    return cmdConfigGetPath(configKeys(positional[1]));
  }
  if (action === 'set') {
    if (positional.length !== 3) {
      console.error('himmelctl: config set requires exactly <path> <value>');
      return 2;
    }
    const keys = configKeys(positional[1]);
    return cmdConfigSetAny(keys, positional[2], commitLayer(keys, args));
  }
  if (action === 'reset') {
    if (positional.length !== 2) {
      console.error('himmelctl: config reset requires exactly one <path>');
      return 2;
    }
    const keys = configKeys(positional[1]);
    return cmdConfigReset(keys, commitLayer(keys, args));
  }
  console.error(`himmelctl: config: unknown action '${action}' (expected 'help', 'list', 'get', 'set', 'reset', 'history' or 'put-back <id>')`);
  return 2;
}

function loadDeps() {
  return depsEngineLib.loadDeps(repoRoot());
}

async function cmdDepsStatus(args) {
  const deps = loadDeps();
  const ctx = { repoRoot: repoRoot(), platform: process.platform };
  const results = deps.map((d) => depsEngineLib.depStatus(d, ctx));

  if (args.json) {
    process.stdout.write(JSON.stringify({ deps: results }) + '\n');
    return 0;
  }

  const groupOrder = { red: 0, degraded: 1, green: 2 };
  const printed = results.slice().sort((a, b) => {
    const byGroup = groupOrder[a.severity] - groupOrder[b.severity];
    return byGroup !== 0 ? byGroup : (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);
  });
  for (const r of printed) console.log(`${r.severity}  ${r.id}  ${r.detail}`);
  const red = results.filter((r) => r.severity === 'red').length;
  const degraded = results.filter((r) => r.severity === 'degraded').length;
  const green = results.filter((r) => r.severity === 'green').length;
  console.log(`${red} red, ${degraded} degraded, ${green} green`);
  return 0;
}

function augmentPathForRun(homeDir, originalPath) {
  const userInstallDirs = [path.join(homeDir, '.bun', 'bin'), path.join(homeDir, '.local', 'bin')];
  const originalPathDirs = (originalPath || '').split(path.delimiter);
  const dirsToAdd = userInstallDirs.filter((d) => !originalPathDirs.includes(d));
  if (dirsToAdd.length === 0) return { path: originalPath, dirsToAdd };
  const newPath = originalPath
    ? `${dirsToAdd.join(path.delimiter)}${path.delimiter}${originalPath}`
    : dirsToAdd.join(path.delimiter);
  return { path: newPath, dirsToAdd };
}

async function cmdDepsEnsure(args) {
  const deps = loadDeps();
  const ctx = { repoRoot: repoRoot(), platform: process.platform };

  const originalPath = process.env.PATH || '';
  const { path: augmentedPath, dirsToAdd } = augmentPathForRun(os.homedir(), originalPath);
  if (dirsToAdd.length > 0) {
    process.env.PATH = augmentedPath;
    console.log(`himmelctl: PATH for this run also includes ${dirsToAdd.join(', ')}`);
  }

  const byId = new Map(deps.map((d) => [d.id, d]));
  const results = deps.map((d) => depsEngineLib.depStatus(d, ctx));
  const missing = results.filter((r) => r.severity === 'red');

  if (missing.length === 0) {
    console.log('himmelctl: nothing to converge — every declared dep is present.');
    return 0;
  }

  const plan = missing.map((r) => depsEngineLib.buildDepEntry(byId.get(r.id), ctx));

  if (args.dryRun) {
    for (const p of plan) {
      console.log(p.unrunnable ? `DRY: ${p.id}: ${p.unrunnable}` : `DRY: ${p.cmd} ${p.args.join(' ')}`);
    }
    return plan.some((p) => p.unrunnable) ? 1 : 0;
  }

  console.log(`himmelctl: about to install ${missing.length} dep(s): ${missing.map((r) => r.id).join(', ')}`);
  if (!args.yes) {
    if (!isInteractive(args)) {
      console.error('himmelctl: non-interactive deps ensure requires --yes');
      return 2;
    }
    const ans = await askConfirmSafe('Proceed? [Y/n] ');
    if (/^\s*n/i.test(ans)) {
      console.log('himmelctl: declined; nothing run.');
      return 0;
    }
  }

  const { ran, failed } = installEngineLib.runInstall(plan, { dryRun: false });

  const osKeyForCtx = ctx.platform === 'darwin' ? 'macos' : 'linux';
  const origCtx = { repoRoot: ctx.repoRoot, platform: ctx.platform, env: Object.assign({}, process.env, { PATH: originalPath }) };
  const verified = [];
  for (const r of ran) {
    const dep = byId.get(r.id);
    const recheck = dep && depsEngineLib.depStatus(dep, ctx);
    if (!recheck || recheck.severity === 'red') {
      const recipe = dep && dep.install && dep.install[osKeyForCtx];
      const reason = recipe && recipe.manager === 'ensure-tools'
        ? 'not present after its install recipe ran — see the ensure-tools lines above'
        : 'installed but still not found on PATH';
      failed.push({ id: r.id, type: r.type, reason });
      continue;
    }
    verified.push(r);
    if (dep && !dep.resolver && dirsToAdd.length > 0) {
      const origRecheck = depsEngineLib.depStatus(dep, origCtx);
      if (!origRecheck.present) {
        const resolved = which(dep.cmd, ctx.env || process.env);
        const dir = resolved ? path.dirname(resolved) : dirsToAdd[0];
        console.log(`himmelctl: ${r.id}: installed to ${dir} — not on your PATH; add ${dir} to your shell rc`);
      }
    }
  }

  for (const f of failed) console.error(`himmelctl: ${f.id}: ${f.reason}`);
  console.log(`himmelctl: deps ensure complete (${verified.length} installed, ${failed.length} failed).`);
  return failed.length > 0 ? 1 : 0;
}

async function cmdDepsUpgrade(args) {
  const deps = loadDeps();
  const ctx = { repoRoot: repoRoot(), platform: process.platform };
  const byId = new Map(deps.map((d) => [d.id, d]));
  const results = deps.map((d) => depsEngineLib.depStatus(d, ctx));
  const present = results.filter((r) => r.severity !== 'red');
  let hadFailure = false;

  if (present.length === 0) {
    console.log('himmelctl: nothing to upgrade — no declared deps are present.');
  } else {
    const plan = present.map((r) => depsEngineLib.buildDepEntry(byId.get(r.id), ctx, { upgrade: true }));

    if (args.dryRun) {
      for (const p of plan) {
        console.log(p.unrunnable ? `DRY: ${p.id}: ${p.unrunnable}` : `DRY: ${p.cmd} ${p.args.join(' ')}`);
      }
      if (plan.some((p) => p.unrunnable)) hadFailure = true;
    } else {
      console.log(`himmelctl: about to upgrade ${present.length} dep(s): ${present.map((r) => r.id).join(', ')}`);
      if (!args.yes) {
        if (!isInteractive(args)) {
          console.error('himmelctl: non-interactive deps upgrade requires --yes');
          return 2;
        }
        const ans = await askConfirmSafe('Proceed? [Y/n] ');
        if (/^\s*n/i.test(ans)) {
          console.log('himmelctl: declined; nothing run.');
          return 0;
        }
      }
      const { ran, failed } = installEngineLib.runInstall(plan, { dryRun: false });
      for (const f of failed) console.error(`himmelctl: ${f.id}: ${f.reason}`);
      console.log(`himmelctl: deps upgrade complete (${ran.length} upgraded, ${failed.length} failed).`);
      if (failed.length > 0) hadFailure = true;
    }
  }

  if (byId.has('qmd')) {
    const qmdNowPresent = args.dryRun
      ? present.some((r) => r.id === 'qmd')
      : depsEngineLib.depStatus(byId.get('qmd'), ctx).present;
    if (qmdNowPresent) {
      let pullModels = args.withModels;
      if (!args.withModels) {
        if (args.dryRun) {
          console.log('DRY: prompt to pull qmd embedding/rerank models (~2.1 GB) — pass --with-models to opt in non-interactively');
        } else if (!isInteractive(args)) {
          console.log('himmelctl: skipping qmd model pull (non-interactive; pass --with-models to opt in)');
        } else {
          const ans = await askConfirmSafe('Pull qmd embedding/rerank models now? (~2.1 GB download) [y/N] ');
          pullModels = /^\s*y/i.test(ans);
        }
      }
      if (pullModels && !args.dryRun) {
        const entry = depsEngineLib.qmdPullModelsEntry(byId.get('qmd'), ctx);
        const result = installEngineLib.runInstall([entry], { dryRun: false });
        if (result.failed.length > 0) {
          console.error(`himmelctl: qmd model pull failed: ${result.failed[0].reason}`);
          return 1;
        }
      } else if (pullModels && args.dryRun) {
        console.log('DRY: qmd pull (downloads ~2.1 GB of embedding/rerank models)');
      }
    }
  }

  return hadFailure ? 1 : 0;
}

async function cmdDeps(args) {
  if (args.depsVerb === 'status') return cmdDepsStatus(args);
  if (args.depsVerb === 'ensure') return cmdDepsEnsure(args);
  return cmdDepsUpgrade(args);
}

const SCRIPT_VERBS = { ticket: 'ticket.sh', minerva: path.join('minerva', 'minerva.sh'), 't3-update-compare': path.join('t3', 't3-update-compare.sh') };

async function main() {
  const argv = process.argv.slice(2);
  if (argv.length === 0 || argv.indexOf('-h') !== -1 || argv.indexOf('--help') !== -1) {
    console.log(USAGE);
    return 0;
  }
  if (process.platform !== 'linux' && process.platform !== 'darwin') {
    console.error('himmelctl: this system is not supported; use Linux or macOS.');
    return 1;
  }
  if (argv.indexOf('--version') !== -1) {
    const root = repoRoot();
    const { version, describe, commit } = himmelIdentity(root);
    console.log(`himmel ${version}`);
    console.log(`describe: ${describe}`);
    console.log(`commit: ${commit}`);
    if (argv.indexOf('--all') === -1) return 0;
    const script = path.join(root, 'scripts', 'himmel-update.sh');
    return runSpawn({ argv: [resolveBash(), script, '--versions'] });
  }
  let ci = 0;
  while (argv[ci] === '--dry-run') ci++;
  if (argv[ci] === 'config') {
    return await cmdConfig(argv.slice(0, ci).concat(argv.slice(ci + 1)));
  }
  if (argv[0] === 'profile') {
    return cmdProfile(argv.slice(1));
  }
  if (argv[0] === 'switches') {
    return require('./lib/switches.js').run(argv.slice(1), { root: primaryCheckoutRoot(repoRoot()) });
  }
  if (argv[0] === 'migrate-scopes') {
    return require('./lib/migrate-scopes.js').run(argv.slice(1), {
      root: repoRoot(),
      answers: () => (fs.existsSync(cachePath()) ? loadProfile(cachePath()) : {}),
      session: (fn) => provSession(() => { provOpen({}); provStep = 'migrate-scopes'; return fn(); }),
    });
  }
  if (argv[0] === 'cgroup') {
    return require('./lib/cgroup.js').run(argv.slice(1));
  }
  if (argv[0] === 'skill-scan') {
    return require('./lib/skill-scan.js').runSkillScan(argv.slice(1), { repoRoot: repoRoot() });
  }
  if (Object.hasOwn(SCRIPT_VERBS, argv[0])) {
    return runSpawn({ argv: [resolveBash(), path.join(repoRoot(), 'scripts', SCRIPT_VERBS[argv[0]]), ...argv.slice(1)] });
  }
  if (argv[0] === 't3-compact') {
    return require('./lib/t3-compact.js').run(argv.slice(1));
  }
  const args = parseArgs(argv);
  if (typeof process.exitCode === 'number') return undefined;
  if (args.retiredOnly && !(args.subcommand === 'status' && args.json)) return 0;
  if (args.subcommand === null) {
    console.log(USAGE);
    return 0;
  }
  if (args.subcommand === 'install') {
    return await provSession(() => cmdInstallAndLook(args));
  }
  if (args.subcommand === 'uninstall') {
    return await cmdUninstall(args);
  }
  if (args.subcommand === 'update') {
    return await provSession(() => cmdUpdate(args));
  }
  if (args.subcommand === 'status') {
    return await cmdStatus(args);
  }
  if (args.subcommand === 'ensure') {
    return await provSession(() => cmdEnsure(args));
  }
  if (args.subcommand === 'gaps') {
    return await cmdGaps(args);
  }
  if (args.subcommand === 'report') {
    return cmdReport(args);
  }
  if (args.subcommand === 'ui') {
    return await cmdUi(args);
  }
  if (['projects', 'vault'].includes(args.subcommand)) {
    return await { projects: () => cmdProjects(args), vault: () => provSession(() => cmdVault(args)) }[args.subcommand]();
  }
  if (args.subcommand === 'scope') {
    return await cmdScope(args);
  }
  if (args.subcommand === 'trust') {
    return await cmdTrust(args);
  }
  if (args.subcommand === 'bridge') {
    if (args.bridgeVerb !== 'enable' && args.bridgeVerb !== 'disable') {
      console.error("himmelctl: 'bridge' requires a verb: enable|disable");
      console.error("Run 'himmelctl --help' for usage.");
      return 2;
    }
    return await provSession(() => cmdBridge(args));
  }
  if (args.subcommand === 'deps') {
    return await cmdDeps(args);
  }
  if (args.subcommand === 'approve' || args.subcommand === 'deny') {
    return await require('./lib/afk-approve').runAfkApprove({ verb: args.afkVerb, id: args.afkId });
  }
  console.error(`himmelctl: unknown command: ${args.subcommand}`);
  return 2;
}

if (require.main === module) {
  main()
    .then((code) => {
      if (typeof code === 'number') process.exitCode = code;
    })
    .catch((err) => {
      console.error(`himmelctl: ${err && err.message ? err.message : err}`);
      process.exit(1);
    });
}

module.exports = { installUiHandoff, augmentPathForRun, gitGateHooksState, userSlugState, applyWorkspaceTrust, offeredCadenceRows, askCadences, askVm, applyVmAnswer, sameFsEntry, writeCache, INITIATIVE_WORKERS, RESET_KEYS, PLAIN_KEYS, hookPluginNames, knownLaneIds, featureNames };
