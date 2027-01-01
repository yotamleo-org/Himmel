import { chiefCall } from '../release/chief-thread.js';
import { appendFileSync, closeSync, existsSync, mkdirSync, openSync, readFileSync } from 'node:fs';
import { tmpdir, userInfo } from 'node:os';
import { dirname, isAbsolute, join, relative, resolve } from 'node:path';
import { handoverRoot } from '../handover-root.js';

export interface Admission {
  ts: string;
  version: string;
  key: string;
  gate?: string;
  kind?: 'override' | 'deferral' | 'rm-admit' | 'rm-remove' | 'filed';
  actor: string;
  reason?: string;
  /** On a `filed` row, the rules ground that placed the key (`rules:serious:High`). */
  ground?: string;
  /** On a `filed` row, the bridge pointer that filed the ticket, when there was one. */
  evidence?: unknown;
  /** The release-manager session that ruled an `rm-admit` row. */
  by?: string;
  /** The release ruling an `rm-admit` or `rm-remove` row records, so a replay of that ruling finds its row; on an `rm-run` override row, the decision ref that lifted the bulk cap. */
  ruling?: string;
}

export type AdmissionInput = Pick<Admission, 'version' | 'key' | 'gate' | 'kind' | 'reason' | 'by' | 'ruling' | 'ground' | 'evidence'>;

/** True when `path` resolves strictly inside the OS temp dir. */
export function underTmp(path: string): boolean {
  const rel = relative(tmpdir(), resolve(path));
  return rel !== '' && !rel.startsWith('..') && !isAbsolute(rel);
}

function admissionsLedgerPath(): string {
  const path = process.env['HIMMEL_ADMISSIONS_LEDGER'] || join(handoverRoot(), 'admissions-ledger.jsonl');
  if (process.env['VITEST'] && !underTmp(path)) {
    throw new Error(`admissions ledger: ${path} is outside the temp dir under vitest; set HIMMEL_ADMISSIONS_LEDGER`);
  }
  return path;
}

/** A proven chief thread is named by itself; otherwise the console's name, then the account. */
function actorName(): string {
  const { thread } = chiefCall();
  return thread ? `chief-thread ${thread}` : process.env['HIMMEL_CONSOLE_NAME'] || userInfo().username;
}

export function appendAdmission(row: AdmissionInput): Admission {
  const path = admissionsLedgerPath();
  const admission: Admission = {
    ts: new Date().toISOString(),
    ...row,
    actor: actorName(),
  };
  mkdirSync(dirname(path), { recursive: true });
  appendFileSync(path, JSON.stringify(admission) + '\n');
  return admission;
}

/** Throws unless the ledger can take an append, so a refusal lands before the ticket is filed. Writes no row. */
export function assertAdmissionsWritable(): void {
  const path = admissionsLedgerPath();
  mkdirSync(dirname(path), { recursive: true });
  closeSync(openSync(path, 'a'));
}

/** True when the ledger file exists; false means no ruling can be read, not that none was made. */
export function admissionsLedgerExists(): boolean {
  return existsSync(admissionsLedgerPath());
}

/** Every row, oldest first; with a version, only that version's rows. Throws when no ledger location is set. */
export function readAdmissions(version?: string): Admission[] {
  const path = admissionsLedgerPath();
  if (!existsSync(path)) return [];
  const rows = readFileSync(path, 'utf8')
    .split('\n')
    .filter((l) => l.trim())
    .map((l) => {
      const row: unknown = JSON.parse(l);
      if (row === null || typeof row !== 'object' || Array.isArray(row) || typeof (row as Admission).version !== 'string' || typeof (row as Admission).key !== 'string') {
        throw new Error(`admissions ledger: a row is not an admission: ${l.slice(0, 80)}`);
      }
      return row as Admission;
    });
  return version === undefined ? rows : rows.filter((r) => r.version === version);
}

/** Like readAdmissions, but a line that does not parse or is not an admission is skipped: a caller that only looks for its own row must not stop on someone else's bad line. */
export function readAdmissionsTolerant(version?: string): Admission[] {
  const path = admissionsLedgerPath();
  if (!existsSync(path)) return [];
  const rows: Admission[] = [];
  for (const l of readFileSync(path, 'utf8').split('\n')) {
    if (!l.trim()) continue;
    try {
      const row: unknown = JSON.parse(l);
      if (row !== null && typeof row === 'object' && !Array.isArray(row) && typeof (row as Admission).version === 'string' && typeof (row as Admission).key === 'string') rows.push(row as Admission);
    } catch {
    }
  }
  return version === undefined ? rows : rows.filter((r) => r.version === version);
}
