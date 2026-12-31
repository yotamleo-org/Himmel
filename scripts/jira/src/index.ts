#!/usr/bin/env node
import type { Command } from 'commander';

type Registrar = (program: Command) => void;
type Loader = () => Promise<Registrar>;

type CommandEntry = {
  name: string;
  spec: string;
  description: string;
  hasOptions: boolean;
  load?: Loader;
};

const VERSION = '1.0.0';

const loadLink: Loader = () => import('./commands/link.js').then((m) => m.registerLink);
const loadAttachments: Loader = () => import('./commands/attachments.js').then((m) => m.registerAttachments);
const loadWatchers: Loader = () => import('./commands/watchers.js').then((m) => m.registerWatchers);
const loadSprint: Loader = () => import('./commands/sprint.js').then((m) => m.registerSprint);
const loadVersionFreeze: Loader = () => import('./commands/version-freeze.js').then((m) => m.registerVersionFreeze);

const BEFORE_VERSIONS: readonly CommandEntry[] = [
  {
    name: 'get',
    spec: 'get <key...>',
    description:
      'Get a Jira issue (with description body by default); several keys print a length-framed batch, stopping at the first failure',
    hasOptions: true,
    load: () => import('./commands/get.js').then((m) => m.registerGet),
  },
  {
    name: 'create',
    spec: 'create',
    description: 'Create a Jira issue',
    hasOptions: true,
    load: () => import('./commands/create.js').then((m) => m.registerCreate),
  },
  {
    name: 'list',
    spec: 'list',
    description: 'List Jira issues',
    hasOptions: true,
    load: () => import('./commands/list.js').then((m) => m.registerList),
  },
  {
    name: 'transition',
    spec: 'transition <key> <status>',
    description: 'Transition a Jira issue to a new status',
    hasOptions: true,
    load: () => import('./commands/transition.js').then((m) => m.registerTransition),
  },
  {
    name: 'transitions',
    spec: 'transitions <key>',
    description: 'List available transitions for a Jira issue (id<TAB>name per line)',
    hasOptions: false,
    load: () => import('./commands/transitions.js').then((m) => m.registerTransitions),
  },
  {
    name: 'comment',
    spec: 'comment <key> [text]',
    description: 'Add a comment to a Jira issue, or replace one with --edit (text supports markdown)',
    hasOptions: true,
    load: () => import('./commands/comment.js').then((m) => m.registerComment),
  },
  {
    name: 'comments',
    spec: 'comments <key>',
    description: 'List comments on a Jira issue, oldest first (author, time, body as plain text)',
    hasOptions: true,
    load: () => import('./commands/comments.js').then((m) => m.registerComments),
  },
  {
    name: 'attach',
    spec: 'attach <key> <paths...>',
    description: 'Upload one or more files as attachments to an existing issue',
    hasOptions: false,
    load: () => import('./commands/attach.js').then((m) => m.registerAttach),
  },
  {
    name: 'edit',
    spec: 'edit <key>',
    description: 'Edit a Jira issue (priority, severity, title, description, parent, labels, and/or fix version)',
    hasOptions: true,
    load: () => import('./commands/edit.js').then((m) => m.registerEdit),
  },
  {
    name: 'edit-batch',
    spec: 'edit-batch',
    description:
      'Set the Sector field on many issues from a TSV file (columns: key, sector). Prints one result row per input row (key, sector, set|unchanged|failed[, reason]); a failed row never aborts the run (exit 1 at the end if any failed); re-running is idempotent',
    hasOptions: true,
    load: () => import('./commands/edit-batch.js').then((m) => m.registerEditBatch),
  },
  {
    name: 'sector',
    spec: 'sector',
    description:
      'Sector custom field: `sector setup` explains sectors, creates the field and its options, or opts out; `sector areas` edits the area list',
    hasOptions: false,
    load: () => import('./commands/sector-setup.js').then((m) => m.registerSector),
  },
  {
    name: 'move',
    spec: 'move <key>',
    description:
      'Move a Jira issue to another project (close source + create target with content). Encapsulates the close-and-recreate pattern Jira Cloud requires for cross-project moves.',
    hasOptions: true,
    load: () => import('./commands/move.js').then((m) => m.registerMove),
  },
  {
    name: 'projects',
    spec: 'projects',
    description: 'List Jira projects visible to the authenticated user',
    hasOptions: true,
    load: () => import('./commands/projects.js').then((m) => m.registerProjects),
  },
  {
    name: 'project-create',
    spec: 'project-create',
    description: 'Create a new Jira project (requires admin permissions)',
    hasOptions: true,
    load: () => import('./commands/project-create.js').then((m) => m.registerProjectCreate),
  },
  {
    name: 'link',
    spec: 'link <key> [otherKey]',
    description:
      'Create an issue link: `link A B [--type T]` (first key is the inward issue). Blocks is refused in the bare two-key form because it stores "A blocks B"; use `link A --blocks B` ("A blocks B") or `link A --blocked-by B` ("A is blocked by B").',
    hasOptions: true,
    load: loadLink,
  },
  {
    name: 'links',
    spec: 'links <key>',
    description: 'List issue links with canonical inward/outward direction',
    hasOptions: false,
    load: loadLink,
  },
  {
    name: 'unlink',
    spec: 'unlink <inwardKey> <outwardKey>',
    description: 'Delete exactly one directed issue link',
    hasOptions: true,
    load: loadLink,
  },
  {
    name: 'assign',
    spec: 'assign <key> <user>',
    description: 'Set the assignee (email or accountId; "-"/"unassigned" clears, "auto" = default)',
    hasOptions: false,
    load: () => import('./commands/assign.js').then((m) => m.registerAssign),
  },
  {
    name: 'attachments',
    spec: 'attachments <key>',
    description: 'List attachments on an issue',
    hasOptions: false,
    load: loadAttachments,
  },
  {
    name: 'download',
    spec: 'download <key> [attachmentId]',
    description: 'Download one attachment (by id) or --all from an issue',
    hasOptions: true,
    load: loadAttachments,
  },
  {
    name: 'worklog',
    spec: 'worklog',
    description: 'Worklog operations',
    hasOptions: false,
    load: () => import('./commands/worklog.js').then((m) => m.registerWorklog),
  },
  {
    name: 'watch',
    spec: 'watch <key> [user]',
    description: 'Add a watcher (default: yourself)',
    hasOptions: false,
    load: loadWatchers,
  },
  {
    name: 'unwatch',
    spec: 'unwatch <key> [user]',
    description: 'Remove a watcher (default: yourself)',
    hasOptions: false,
    load: loadWatchers,
  },
  {
    name: 'watchers',
    spec: 'watchers <key>',
    description: 'List watchers on an issue',
    hasOptions: false,
    load: loadWatchers,
  },
  {
    name: 'boards',
    spec: 'boards',
    description: 'List Agile boards (id, name, type)',
    hasOptions: false,
    load: loadSprint,
  },
  {
    name: 'sprints',
    spec: 'sprints',
    description: 'List sprints for a board',
    hasOptions: true,
    load: loadSprint,
  },
  {
    name: 'sprint',
    spec: 'sprint <key> <target>',
    description: 'Move an issue to a sprint id, or to the backlog',
    hasOptions: false,
    load: loadSprint,
  },
];

const AFTER_VERSIONS: readonly CommandEntry[] = [
  {
    name: 'version-freeze',
    spec: 'version-freeze <name>',
    description: 'Freeze a version: write frozen: <date> and the key list into its description, label the set scope-<name>',
    hasOptions: true,
    load: loadVersionFreeze,
  },
  {
    name: 'version-ready',
    spec: 'version-ready <name>',
    description: 'Print the checks before a cut as PASS/FAIL rows and exit 1 when a row FAILs; --out writes the file READY row 3 reads',
    hasOptions: true,
    load: loadVersionFreeze,
  },
  {
    name: 'version-admit',
    spec: 'version-admit <key>',
    description: 'Chief only: record that the release manager admitted a ticket into a frozen version, with a reason, in the admissions ledger',
    hasOptions: true,
    load: loadVersionFreeze,
  },
  {
    name: 'version-defer',
    spec: 'version-defer <key>',
    description: 'Chief only: defer a frozen ticket (remove the fixVersion, label deferred) and record the reason in the admissions ledger',
    hasOptions: true,
    load: loadVersionFreeze,
  },
  {
    name: 'mirror',
    spec: 'mirror',
    description: 'Mirror Jira issues to markdown files (full backfill, then incremental) for qmd retrieval; read-only against Jira',
    hasOptions: true,
    load: () => import('./commands/mirror.js').then((m) => m.registerMirror),
  },
  {
    name: 'roadmap',
    spec: 'roadmap',
    description: 'Roadmap fields, ranking inputs, export and sprint sync',
    hasOptions: false,
    load: () => import('./commands/roadmap.js').then((m) => m.registerRoadmap),
  },
  {
    name: 'rank',
    spec: 'rank [key]',
    description: 'Rank an issue before/after another, or rank a file of keys top-down',
    hasOptions: true,
    load: () => import('./commands/rank.js').then((m) => m.registerRank),
  },
  {
    name: 'resolution',
    spec: 'resolution <key>',
    description: "Set or clear an issue's resolution to match its status (self-transition; workflow post-function)",
    hasOptions: false,
    load: () => import('./commands/resolution.js').then((m) => m.registerResolution),
  },
  {
    name: 'release',
    spec: 'release',
    description: 'Release ledger: placement rulings, lease and burn-down state',
    hasOptions: false,
    load: () => import('./commands/release.js').then((m) => m.registerRelease),
  },
  {
    name: 'history',
    spec: 'history <key>',
    description: 'Print an issue changelog: who changed which field, from what to what, oldest first',
    hasOptions: true,
    load: () => import('./commands/history.js').then((m) => m.registerHistory),
  },
  {
    name: 'live-test',
    spec: 'live-test',
    description: 'Print the live-test context and the configured Jira test project; --mark records this session first',
    hasOptions: true,
    load: () => import('./commands/live-test.js').then((m) => m.registerLiveTest),
  },
  {
    name: 'config',
    spec: 'config',
    description: 'Print every Jira setting and the file or layer it came from (read only; the email and token only as set or not set)',
    hasOptions: false,
    load: () => import('./commands/config.js').then((m) => m.registerConfig),
  },
  {
    name: 'slice',
    spec: 'slice',
    description: 'Track ticket slices (T1, S2, R6a) as Jira Sub-tasks',
    hasOptions: false,
    load: () => import('./commands/slice.js').then((m) => m.registerSlice),
  },
  {
    name: 'mcp',
    spec: 'mcp',
    description: 'Run an MCP server (stdio) exposing the jira verbs as MCP tools',
    hasOptions: false,
  },
];

const DIRECT_COMMANDS: readonly CommandEntry[] = [...BEFORE_VERSIONS, ...AFTER_VERSIONS];

async function allCommands(): Promise<readonly CommandEntry[]> {
  const { registerVersions, VERSION_COMMANDS } = await import('./commands/versions.js');
  const loadVersions: Loader = async () => registerVersions;
  return [
    ...BEFORE_VERSIONS,
    ...VERSION_COMMANDS.map((entry) => ({ ...entry, load: loadVersions })),
    ...AFTER_VERSIONS,
  ];
}

function targetCommandName(args: string[]): string | undefined {
  const i = args[0] === '--' ? 1 : 0;
  const first = args[i];
  if (!first || first.startsWith('-')) return undefined;
  if (first === 'help') {
    const second = args[i + 1];
    return second && !second.startsWith('-') ? second : undefined;
  }
  return first;
}

function registerMcp(program: Command): void {
  program
    .command('mcp')
    .description('Run an MCP server (stdio) exposing the jira verbs as MCP tools')
    .action(async () => {
      const { runMcpServer } = await import('./mcp.js');
      await runMcpServer();
    });
}

async function main(): Promise<void> {
  if (process.argv.includes('--list-commands')) {
    for (const entry of await allCommands()) {
      console.log(entry.name);
    }
    process.exit(0);
  }

  const args = process.argv.slice(2);
  if (args[0] === '-V' || args[0] === '--version') {
    console.log(VERSION);
    process.exit(0);
  }

  const { Command } = await import('commander');
  const program = new Command();

  program
    .name('jira')
    .version(VERSION)
    .enablePositionalOptions()
    .description('Jira CLI for himmel project');

  const target = targetCommandName(args);
  const direct = target ? DIRECT_COMMANDS.find((entry) => entry.name === target) : undefined;

  if (direct) {
    if (direct.load) {
      const register = await direct.load();
      register(program);
    } else {
      registerMcp(program);
    }
  } else {
    const commands = await allCommands();
    const matched = target ? commands.find((entry) => entry.name === target) : undefined;
    if (matched?.load) {
      const register = await matched.load();
      register(program);
    } else {
      for (const entry of commands) {
        const cmd = program.command(entry.spec).description(entry.description);
        if (entry.hasOptions) cmd.option('--_', '');
      }
    }
  }

  await program.parseAsync(process.argv);
}

main().catch(async (err: unknown) => {
  if (err instanceof Error && err.message === 'fetch failed') {
    const { formatNetworkError } = await import('./client.js');
    console.error(formatNetworkError(process.env.JIRA_BASE_URL, err));
  } else {
    console.error(err instanceof Error ? err.message : String(err));
  }
  process.exit(1);
});
