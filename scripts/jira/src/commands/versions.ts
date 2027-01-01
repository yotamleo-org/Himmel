import type { Command } from 'commander';
import type { Leave } from '../release/leave.js';

export const INTAKE_GATES = 'critical|regression|must:<decision-ref>|receipt';

export const VERSION_COMMANDS = [
  {
    name: 'versions',
    spec: 'versions',
    description: 'List project versions (name, released, releaseDate)',
    hasOptions: true,
  },
  {
    name: 'version-create',
    spec: 'version-create <name>',
    description: 'Create a project version',
    hasOptions: true,
  },
  {
    name: 'version-edit',
    spec: 'version-edit <name>',
    description: 'Edit an existing project version (name, start date, release date, description)',
    hasOptions: true,
  },
  {
    name: 'version-release',
    spec: 'version-release <name>',
    description: 'Mark an existing project version released',
    hasOptions: true,
  },
  {
    name: 'version-archive',
    spec: 'version-archive <name>',
    description: 'Archive a project version (refused while issues carry it, unless --force)',
    hasOptions: true,
  },
  {
    name: 'version-move',
    spec: 'version-move <name>',
    description: 'Reposition a project version in the release list (after another version, or First/Last)',
    hasOptions: true,
  },
  {
    name: 'fix-version',
    spec: 'fix-version <key>',
    description: 'Add or remove one fixVersion on an issue (multi-valued; other versions untouched)',
    hasOptions: true,
  },
  {
    name: 'affects-version',
    spec: 'affects-version <key>',
    description: 'Add or remove one affectsVersion on an issue (multi-valued; `current` = earliest unreleased version)',
    hasOptions: true,
  },
] as const;

interface JiraVersion {
  id: string;
  name: string;
  description?: string;
  self?: string;
  released?: boolean;
  archived?: boolean;
  releaseDate?: string;
}

/**
 * The default fixVersion for a new Bug: the earliest version, in
 * the project's sequence order, that is neither released nor archived.
 */
export function earliestUnreleased(
  versions: Array<{ name: string; released?: boolean; archived?: boolean }>,
): string | undefined {
  return versions.find((v) => !v.released && !v.archived)?.name;
}

export interface VersionCreateOptions {
  description?: string;
  startDate?: string;
  releaseDate?: string;
  released?: boolean;
}

export type VersionEditOptions = Pick<VersionCreateOptions, 'description' | 'startDate' | 'releaseDate'> & {
  name?: string;
};

const SEMVER_VERSION = /^v\d+\.\d+\.\d+(-[0-9A-Za-z][0-9A-Za-z.-]*)?$/;

export function checkVersionName(name: string): string {
  const trimmed = name.trim();
  if (!trimmed) throw new Error('version name must not be blank');
  if (!SEMVER_VERSION.test(trimmed)) {
    throw new Error(`version name "${trimmed}" is not semver (expected vX.Y.Z or vX.Y.Z-pre.N)`);
  }
  return trimmed;
}

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;

/** YYYY-MM-DD that is also a real calendar day (2026-02-30 is refused here, not by Jira). */
export function checkDate(d: string, flag: string): string {
  const real = ISO_DATE.test(d) && !Number.isNaN(Date.parse(d)) && new Date(d).toISOString().startsWith(d);
  if (!real) throw new Error(`${flag} must be YYYY-MM-DD (got "${d}")`);
  return d;
}

export function buildVersionCreateBody(
  project: string,
  name: string,
  opts: VersionCreateOptions,
): Record<string, unknown> {
  const body: Record<string, unknown> = { name: checkVersionName(name), project };
  Object.assign(body, datedFields(opts));
  if (opts.released !== undefined) body.released = opts.released;
  return body;
}

function datedFields(opts: VersionEditOptions): Record<string, unknown> {
  const body: Record<string, unknown> = {};
  if (opts.description !== undefined) body.description = opts.description;
  if (opts.startDate !== undefined) body.startDate = checkDate(opts.startDate, '--start-date');
  if (opts.releaseDate !== undefined) body.releaseDate = checkDate(opts.releaseDate, '--release-date');
  return body;
}

export function buildFixVersionBody(
  op: 'add' | 'remove',
  name: string,
): { update: { fixVersions: Array<Record<string, { name: string }>> } } {
  return { update: { fixVersions: [{ [op]: { name } }] } };
}

export function buildAffectsVersionBody(
  op: 'add' | 'remove',
  name: string,
): { update: { versions: Array<Record<string, { name: string }>> } } {
  return { update: { versions: [{ [op]: { name } }] } };
}

export async function fetchVersions(project: string): Promise<JiraVersion[]> {
  const { request } = await import('../client.js');
  return request<JiraVersion[]>('GET', `/project/${encodeURIComponent(project)}/versions`);
}

export async function listVersions(project: string): Promise<string[]> {
  const versions = await fetchVersions(project);
  return versions.map((v) => `${v.name}\t${v.released ? 'true' : 'false'}\t${v.releaseDate ?? ''}\t${v.archived ? 'true' : 'false'}`);
}

export async function createVersion(
  project: string,
  name: string,
  opts: VersionCreateOptions,
): Promise<string> {
  const { request } = await import('../client.js');
  const created = await request<JiraVersion>(
    'POST',
    '/version',
    buildVersionCreateBody(project, name, opts),
  );
  return `Created version ${created.name} (id ${created.id})`;
}

export async function releaseVersion(
  project: string,
  name: string,
  date?: string,
): Promise<string> {
  const body: Record<string, unknown> = { released: true };
  if (date !== undefined) body.releaseDate = checkDate(date, '--date');
  const found = (await fetchVersions(project)).find((v) => v.name === name);
  if (!found) throw new Error(`no version named "${name}" in project ${project}`);
  const { request } = await import('../client.js');
  await request('PUT', `/version/${found.id}`, body);
  return `Released version ${name}`;
}

export interface VersionArchiveOptions {
  unarchive?: boolean;
  force?: boolean;
}

export async function archiveVersion(
  project: string,
  name: string,
  opts: VersionArchiveOptions,
): Promise<string> {
  const found = (await fetchVersions(project)).find((v) => v.name === name);
  if (!found) throw new Error(`no version named "${name}" in project ${project}`);
  const { request } = await import('../client.js');
  const archived = !opts.unarchive;
  if (archived && !opts.force) {
    const counts = await request<{ issuesFixedCount?: number; issuesAffectedCount?: number }>(
      'GET',
      `/version/${found.id}/relatedIssueCounts`,
    );
    const fixed = counts.issuesFixedCount ?? 0;
    const affected = counts.issuesAffectedCount ?? 0;
    if (fixed + affected > 0) {
      throw new Error(
        `version "${name}" still has ${fixed} fix-version and ${affected} affects-version issues; pass --force to archive it anyway`,
      );
    }
  }
  await request('PUT', `/version/${found.id}`, { archived });
  return `${archived ? 'Archived' : 'Unarchived'} version ${name}`;
}

export async function editVersion(
  project: string,
  name: string,
  opts: VersionEditOptions,
): Promise<string> {
  const body = datedFields(opts);
  if (opts.name !== undefined) body.name = checkVersionName(opts.name);
  if (Object.keys(body).length === 0) {
    throw new Error('version-edit: nothing to edit (pass --name, --start-date, --release-date or --description)');
  }
  const found = (await fetchVersions(project)).find((v) => v.name === name);
  if (!found) throw new Error(`no version named "${name}" in project ${project}`);
  const { request } = await import('../client.js');
  await request('PUT', `/version/${found.id}`, body);
  return `Edited version ${name}`;
}

export interface VersionMoveOptions {
  after?: string;
  position?: string;
}

const MOVE_POSITIONS = ['First', 'Last'];

export async function moveVersion(
  project: string,
  name: string,
  opts: VersionMoveOptions,
): Promise<string> {
  if ((opts.after === undefined) === (opts.position === undefined)) {
    throw new Error('version-move needs exactly one of --after <name> or --position First|Last');
  }
  if (opts.position !== undefined && !MOVE_POSITIONS.includes(opts.position)) {
    throw new Error(`--position must be one of ${MOVE_POSITIONS.join('|')} (got "${opts.position}")`);
  }
  const versions = await fetchVersions(project);
  const find = (n: string) => {
    const v = versions.find((x) => x.name === n);
    if (!v) throw new Error(`no version named "${n}" in project ${project}`);
    return v;
  };
  const moving = find(name);
  const { request } = await import('../client.js');
  if (opts.after !== undefined) {
    const anchor = find(opts.after);
    if (!anchor.self) throw new Error(`version "${opts.after}" has no self URL in the Jira response`);
    await request('POST', `/version/${moving.id}/move`, { after: anchor.self });
    return `Moved version ${name} after ${opts.after}`;
  }
  await request('POST', `/version/${moving.id}/move`, { position: opts.position });
  return `Moved version ${name} to ${opts.position}`;
}

export async function assertVersionExists(project: string, name: string): Promise<void> {
  const found = (await fetchVersions(project)).some((v) => v.name === name);
  if (!found) throw new Error(`no version named "${name}" in project ${project}`);
}

export async function resolveAffectsVersion(project: string, name: string): Promise<string> {
  if (name !== 'current') {
    await assertVersionExists(project, name);
    return name;
  }
  const version = earliestUnreleased(await fetchVersions(project));
  if (!version) throw new Error(`no unreleased version in project ${project} for "current"`);
  return version;
}

export function projectFromKey(key: string): string {
  const idx = key.lastIndexOf('-');
  if (idx <= 0) throw new Error(`"${key}" is not a valid issue key (expected PROJECT-NUMBER)`);
  return key.slice(0, idx);
}

export function versionReadBackError(key: string, version: string, err: unknown): Error {
  const cause = err instanceof Error ? err.message : String(err);
  return new Error(
    `PUT applied for ${key} (${version}) but the read-back failed: ${cause}; check with get before retrying`,
  );
}

async function verifyVersionField(
  key: string,
  field: 'fixVersions' | 'versions',
  label: string,
  op: 'add' | 'remove',
  name: string,
): Promise<void> {
  const { request } = await import('../client.js');
  const scoped = field === 'fixVersions' && op === 'add';
  let got: { fields?: Record<string, unknown> };
  try {
    got = await request<{ fields?: Record<string, unknown> }>('GET', `/issue/${key}?fields=${field}`);
  } catch (e) {
    if (scoped) throw versionReadBackError(key, name, e);
    throw e;
  }
  const raw = got?.fields?.[field];
  if (!Array.isArray(raw)) {
    if (scoped) throw versionReadBackError(key, name, new Error(`read-back returned no ${field} list`));
    throw new Error(`${label} ${key}: ${field} was not changed — the read-back returned no ${field} list to check.`);
  }
  const names = (raw as Array<{ name?: string }>).map((v) => v.name ?? '');
  if (names.includes(name) !== (op === 'add')) {
    throw new Error(
      `${label} ${key}: ${field} was not changed — requested ${op} '${name}' but the issue ` +
        `still reads '${names.join(', ') || 'none'}' after the PUT.`,
    );
  }
}

export async function setFixVersion(
  key: string,
  op: 'add' | 'remove',
  name: string,
  writer?: string,
  leave?: Leave,
): Promise<string> {
  const { request } = await import('../client.js');
  const body = buildFixVersionBody(op, name);
  if (leave) await request('PUT', `/issue/${key}`, body, writer, { leave });
  else await request('PUT', `/issue/${key}`, body, ...(writer === undefined ? [] : [writer]));
  await verifyVersionField(key, 'fixVersions', 'Fix-version', op, name);
  return `${key} fixVersion ${op === 'add' ? '+' : '-'}${name}`;
}

/**
 * `fix-version --add`: a frozen target needs --gate or a chief override, and
 * the ledger row lands once the read-back proves the version is on the issue.
 */
export async function addFixVersionGated(
  key: string,
  name: string,
  o: { gate?: string; chiefOverride?: string },
): Promise<string> {
  const { assertIntakeGate, checkConsoleOverride, checkIntakeGate, chiefOverrideOf } = await import('./intake-gate.js');
  const { placeBacklog } = await import('../backlog.js');
  const { appendAdmission } = await import('./admissions-ledger.js');
  const { fileArrival } = await import('../release/arrive.js');
  const { mechanismOf } = await import('../release/version-writes.js');
  if (o.gate !== undefined) assertIntakeGate(o.gate);
  const override = chiefOverrideOf(o);
  const overrideReason = override === undefined ? undefined : checkConsoleOverride(override);
  const admission = await checkIntakeGate(projectFromKey(key), [{ name }], {
    gate: o.gate,
    override: overrideReason !== undefined,
  });
  await placeBacklog(key, 'To Do', false);
  const line = await setFixVersion(key, 'add', name);
  try {
    if (overrideReason !== undefined) appendAdmission({ version: name, key, kind: 'override', reason: overrideReason });
    if (admission) appendAdmission({ ...admission, key });
  } catch (e) {
    console.error(`${line} but writing the admissions ledger row failed: ${(e as Error).message}`);
    process.exit(1);
  }
  for (const l of fileArrival(key, [name], {
    mechanism: mechanismOf(undefined),
    ...(o.gate !== undefined ? { gate: o.gate } : {}),
    ...(overrideReason !== undefined ? { evidence: { chief_override: overrideReason } } : {}),
  })) console.error(l.startsWith('ARRIVAL-UNFILED') ? `WARN: ${l}` : l);
  await placeBacklog(key, 'To Do');
  return line;
}

export async function setAffectsVersion(
  key: string,
  op: 'add' | 'remove',
  name: string,
): Promise<string> {
  const version = await resolveAffectsVersion(projectFromKey(key), name);
  const { request } = await import('../client.js');
  await request('PUT', `/issue/${key}`, buildAffectsVersionBody(op, version));
  await verifyVersionField(key, 'versions', 'Affects-version', op, version);
  return `${key} affectsVersion ${op === 'add' ? '+' : '-'}${version}`;
}

async function resolveProject(project?: string): Promise<string> {
  if (project !== undefined) return project;
  const { projectKey } = await import('../client.js');
  return projectKey();
}

export function registerVersions(program: Command): void {
  program
    .command('versions')
    .description('List project versions (name, released, releaseDate)')
    .option('--project <key>', 'Project key (default: JIRA_PROJECT_KEY env var)')
    .action(async (options: { project?: string }) => {
      for (const row of await listVersions(await resolveProject(options.project))) console.log(row);
    });

  program
    .command('version-create <name>')
    .description('Create a project version')
    .option('--project <key>', 'Project key (default: JIRA_PROJECT_KEY env var)')
    .option('--start-date <date>', 'Start date, YYYY-MM-DD')
    .option('--release-date <date>', 'Release date, YYYY-MM-DD')
    .option('--released', 'Mark the version released')
    .option('--description <text>', 'Version description')
    .action(
      async (
        name: string,
        options: {
          project?: string;
          startDate?: string;
          releaseDate?: string;
          released?: boolean;
          description?: string;
        },
      ) => {
        console.log(
          await createVersion(await resolveProject(options.project), name, {
            description: options.description,
            startDate: options.startDate,
            releaseDate: options.releaseDate,
            released: options.released,
          }),
        );
      },
    );

  program
    .command('version-edit <name>')
    .description('Edit an existing project version (name, start date, release date, description)')
    .option('--project <key>', 'Project key (default: JIRA_PROJECT_KEY env var)')
    .option('--name <name>', 'Rename the version (must be semver, vX.Y.Z)')
    .option('--start-date <date>', 'Start date, YYYY-MM-DD')
    .option('--release-date <date>', 'Release date, YYYY-MM-DD')
    .option('--description <text>', 'Version description')
    .action(async (name: string, options: VersionEditOptions & { project?: string }) => {
      console.log(
        await editVersion(await resolveProject(options.project), name, {
          name: options.name,
          description: options.description,
          startDate: options.startDate,
          releaseDate: options.releaseDate,
        }),
      );
    });

  program
    .command('version-release <name>')
    .description('Mark an existing project version released')
    .option('--project <key>', 'Project key (default: JIRA_PROJECT_KEY env var)')
    .option('--date <date>', 'Release date, YYYY-MM-DD')
    .action(async (name: string, options: { project?: string; date?: string }) => {
      console.log(await releaseVersion(await resolveProject(options.project), name, options.date));
    });

  program
    .command('version-archive <name>')
    .description('Archive a project version (refused while issues carry it, unless --force)')
    .option('--project <key>', 'Project key (default: JIRA_PROJECT_KEY env var)')
    .option('--unarchive', 'Restore an archived version instead')
    .option('--force', 'Archive even if issues still carry the version')
    .action(async (name: string, options: VersionArchiveOptions & { project?: string }) => {
      console.log(
        await archiveVersion(await resolveProject(options.project), name, {
          unarchive: options.unarchive,
          force: options.force,
        }),
      );
    });

  program
    .command('version-move <name>')
    .description('Reposition a project version in the release list (after another version, or First/Last)')
    .option('--project <key>', 'Project key (default: JIRA_PROJECT_KEY env var)')
    .option('--after <name>', 'Place directly after this version')
    .option('--position <pos>', 'First or Last')
    .action(async (name: string, options: VersionMoveOptions & { project?: string }) => {
      console.log(
        await moveVersion(await resolveProject(options.project), name, {
          after: options.after,
          position: options.position,
        }),
      );
    });

  program
    .command('fix-version <key>')
    .description('Add or remove one fixVersion on an issue (multi-valued; other versions untouched)')
    .option('--add <name>', 'Version name to add')
    .option('--remove <name>', 'Version name to remove')
    .option(
      '--gate <reason>',
      `With --add: required to move a ticket into a frozen version (${INTAKE_GATES}); recorded in the admissions ledger`,
    )
    .option(
      '--chief-override <reason>',
      'With --add, chief only: admit into a frozen version without a gate; the reason is recorded in the admissions ledger',
    )
    .option('--by <O-id>', 'The operator record the write carries out; a --remove out of an open declared version needs it (the key\'s newest decision, covering the removal)')
    .action(async (key: string, options: { add?: string; remove?: string; gate?: string; chiefOverride?: string; by?: string }) => {
      const { chiefOverrideOf } = await import('./intake-gate.js');
      const { writeJiraBreadcrumb } = await import('../breadcrumb.js');
      if ((options.add === undefined) === (options.remove === undefined)) {
        throw new Error('fix-version needs exactly one of --add <name> or --remove <name>');
      }
      if (options.add === undefined && (options.gate !== undefined || chiefOverrideOf(options) !== undefined)) {
        throw new Error('--gate and --chief-override go with --add');
      }
      console.log(
        options.add !== undefined
          ? await addFixVersionGated(key, options.add, options)
          : await setFixVersion(key, 'remove', options.remove as string, undefined, options.by === undefined ? undefined : { by: options.by }),
      );
      writeJiraBreadcrumb(key);
    });

  program
    .command('affects-version <key>')
    .description(
      'Add or remove one affectsVersion on an issue (multi-valued; `current` = earliest unreleased version)',
    )
    .option('--add <name>', 'Version name to add')
    .option('--remove <name>', 'Version name to remove')
    .action(async (key: string, options: { add?: string; remove?: string }) => {
      const { writeJiraBreadcrumb } = await import('../breadcrumb.js');
      if ((options.add === undefined) === (options.remove === undefined)) {
        throw new Error('affects-version needs exactly one of --add <name> or --remove <name>');
      }
      const op = options.add !== undefined ? 'add' : 'remove';
      console.log(await setAffectsVersion(key, op, (options.add ?? options.remove) as string));
      writeJiraBreadcrumb(key);
    });
}
