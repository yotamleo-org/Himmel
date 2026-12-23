import { ctxFor } from '../commands/release.js';
import { intakeRelease } from '../commands/create.js';
import { isTestProject } from '../live-test-guard.js';
import { request } from './engine.js';
import { loadOrThrow } from './engine-core.js';

export interface ArrivalOptions {
  /** The writer name `mechanismOf` gave the journal row: `hand`, `create-rules`, `merge-stamp` and so on. */
  mechanism: string;
  /** The placing write's `--gate`, used only for the re-run line. */
  gate?: string;
  /** `chief_override: "<reason>"` when the placing write carried `--chief-override`; nothing else. */
  evidence?: Record<string, unknown>;
}

const NO_RELEASE = /^no release is declared/;
const pendingState = (state: string): boolean => state === 'open' || state.startsWith('claimed:');

const singleQuoted = (s: string): string => `'${s.replace(/'/g, `'\\''`)}'`;
const quoteWord = (s: string): string => (/^[\w.:/@%+=,-]+$/.test(s) ? s : singleQuoted(s));
const quoteReason = (s: string): string => (/^[\w .,:;/@#%+=-]*$/.test(s) ? JSON.stringify(s) : singleQuoted(s));

function rerunLine(key: string, v: string, o: ArrivalOptions): string {
  const override = o.evidence?.['chief_override'];
  let line = `jira fix-version ${quoteWord(key)} --add ${quoteWord(v)}`;
  if (o.gate) line += ` --gate ${quoteWord(o.gate)}`;
  if (typeof override === 'string') line += ` --chief-override ${quoteReason(override)}`;
  if (!o.gate && typeof override !== 'string') line += ` (add --gate <critical|regression|receipt|must:<ref>> if ${quoteWord(v)} is frozen)`;
  return line;
}

/**
 * File one placement INTAKE per version the command put on the key, so the next rm-run rules it as Jira shows it (door:placed).
 * Never throws: a failure comes back as an ARRIVAL-UNFILED line carrying the command that files it later.
 */
export function fileArrival(key: string, versions: string[], o: ArrivalOptions): string[] {
  const project = key.slice(0, key.lastIndexOf('-'));
  if (isTestProject(project)) return versions.map((v) => `ARRIVAL-LEFT-OUT ${key} ${v}: ${project} is the test project`);
  const unfiled = (v: string, why: string): string => `ARRIVAL-UNFILED ${key} ${v}: ${why.replace(/^release request: /, '')}; re-run: ${rerunLine(key, v, o)}`;
  let release: string;
  try {
    release = intakeRelease();
  } catch (e) {
    const why = (e as Error).message;
    return versions.map((v) => (NO_RELEASE.test(why) ? `ARRIVAL-LEFT-OUT ${key} ${v}: no release is declared` : unfiled(v, why)));
  }
  let declared: string[];
  let ctx: ReturnType<typeof ctxFor>;
  try {
    ctx = ctxFor(release);
    declared = loadOrThrow(ctx).decl.versions;
  } catch (e) {
    return versions.map((v) => unfiled(v, (e as Error).message));
  }
  return versions.map((v) => {
    if (!declared.includes(v)) return `ARRIVAL-LEFT-OUT ${key} ${v}: ${v} is in no declared release`;
    try {
      const r = request(ctx, {
        verb: 'INTAKE', key, from_v: null, to_v: v, from: 'arrive', why: `${o.mechanism} put ${key} in ${v}; the door records it`,
        evidence: { rule: 'placement', mechanism: o.mechanism, filed_at: ctx.now().toISOString(), ...o.evidence },
      });
      if (!pendingState(r.state)) return unfiled(v, `${r.req} is ${r.state}, not waiting`);
      return r.from === 'arrive'
        ? `ARRIVAL-QUEUED ${key} ${v} ${r.req}`
        : `ARRIVAL-PENDING ${key} ${v} ${r.req}: a waiting ${r.from} request covers it`;
    } catch (e) {
      return unfiled(v, (e as Error).message);
    }
  });
}

/** Files that put a Fix Version on a key and call `fileArrival(`. */
export const ARRIVAL_SITES: readonly string[] = [
  'scripts/jira/src/operations/create.ts',
  'scripts/jira/src/commands/versions.ts',
  'scripts/jira/src/commands/edit.ts',
];

/** Every other Fix Version writer file, with the reason it files nothing itself. */
export const NO_ARRIVAL: Readonly<Record<string, string>> = {
  'scripts/jira/src/release/arrive.ts': 'files a placement request only; it never writes a version, and its one write-shaped line is the re-run command it prints',
  'scripts/jira/src/commands/release.ts': 'rm-apply writes the ruling, which is the arrival; filing there would file a request for each ruling',
  'scripts/jira/src/commands/create.ts': 'create reaches the POST in operations/create.ts, whose last after-create step files the arrival',
  'scripts/jira/src/commands/version-freeze.ts': 'version-defer adds through the gated add in versions.ts, which files; the removal half files nothing (a follow-up owns removals)',
  'scripts/jira/src/commands/transition.ts': 'a stamp on a delivered key; repair lane 7 folds it, and a placed ruling there would pre-empt the fold',
  'scripts/handover/merge-on-green.sh': 'runs jira edit with the version flags, which files through edit.ts',
  'scripts/jira/sync-versions.mjs': 'runs the jira version-add command, which files through versions.ts',
  'scripts/handover/chief-kit/versionless-done.sh': 'runs jira edit with the add-version flag, which files through edit.ts',
  'scripts/cr/class-recurrence.sh': 'files tickets with --backlog and writes no Fix Version',
  'scripts/jira/src/mcp.ts': 'the create bridge runs jira create with a version flag, which files through operations/create.ts',
  'scripts/jira/src/commands/move.ts': 'move --to-project runs runCreate, which files through operations/create.ts',
  'scripts/jira/src/commands/slice.ts': 'a slice Sub-task copies its parent\'s existing Fix Versions and adds none; a Subtask is placed by no rule',
  'scripts/jira/src/commands/get.ts': 'reads a key\'s Fix Versions for display and writes none',
  'scripts/jira/src/commands/mirror.ts': 'copies Fix Versions into the mirror and writes none to Jira',
  'scripts/jira/src/commands/intake-gate.ts': 'checks a placement against a frozen version and writes none',
  'scripts/jira/src/release/rule-apply.ts': 'rm-apply applies a ruling, which is the arrival; filing there would file a request for each ruling',
};
