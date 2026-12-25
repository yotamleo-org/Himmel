import { mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { SECTORS } from './sector.js';

/**
 * The user's sector areas. The built-in SECTORS are only a recommendation: until the user edits the
 * list, readers see those defaults; the first edit stores the whole list under jira.sectorAreas in
 * ~/.himmel/config.json, and from then on that list is the one every reader sees.
 */

const MAX_NAME = 60;

function configPath(): string {
  return join(process.env.HOME || homedir(), '.himmel', 'config.json');
}

type Config = { jira?: { sectorAreas?: unknown } & Record<string, unknown> } & Record<string, unknown>;

function readConfig(): Config {
  const path = configPath();
  let text: string;
  try {
    text = readFileSync(path, 'utf8');
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === 'ENOENT') return {};
    throw new Error(`${path} is unreadable: ${(e as Error).message}`);
  }
  let cfg: unknown;
  try {
    cfg = JSON.parse(text);
  } catch (e) {
    throw new Error(`${path} is not valid JSON, so the areas cannot be read or changed: ${(e as Error).message}`);
  }
  if (cfg === null || typeof cfg !== 'object' || Array.isArray(cfg)) throw new Error(`${path} must hold a JSON object`);
  return cfg as Config;
}

export type AreasState = { areas: string[]; customised: boolean };

export function areasState(): AreasState {
  const v = readConfig().jira?.sectorAreas;
  if (v === undefined) return { areas: [...SECTORS], customised: false };
  if (!Array.isArray(v) || v.length === 0 || v.some((a) => typeof a !== 'string' || a.trim() === '')) {
    throw new Error(`${configPath()}: jira.sectorAreas must be a non-empty array of area names`);
  }
  return { areas: v as string[], customised: true };
}

/** The areas to offer: the user's list when customised, else the recommended defaults. */
export function effectiveAreas(): string[] {
  return areasState().areas;
}

function save(areas: string[]): void {
  const cfg = readConfig();
  cfg.jira = { ...(cfg.jira ?? {}), sectorAreas: areas };
  const path = configPath();
  mkdirSync(dirname(path), { recursive: true });
  const tmp = `${path}.${process.pid}.tmp`;
  writeFileSync(tmp, `${JSON.stringify(cfg, null, 2)}\n`);
  renameSync(tmp, path);
}

function cleanName(raw: string): string {
  const name = raw.trim().replace(/\s+/g, ' ');
  if (name === '') throw new Error('an area name cannot be blank');
  if (name.includes(',')) throw new Error(`an area name cannot contain a comma: '${name}'`);
  if (name.length > MAX_NAME) throw new Error(`an area name is at most ${MAX_NAME} characters`);
  return name;
}

const same = (a: string, b: string): boolean => a.toLowerCase() === b.toLowerCase();

function indexOfArea(areas: readonly string[], name: string): number {
  const i = areas.findIndex((a) => same(a, name.trim()));
  if (i < 0) throw new Error(`no area '${name.trim()}'. Current areas: ${areas.join(', ')}`);
  return i;
}

export function addArea(raw: string): string[] {
  const name = cleanName(raw);
  const { areas } = areasState();
  if (areas.some((a) => same(a, name))) throw new Error(`area '${name}' already exists`);
  const next = [...areas, name];
  save(next);
  return next;
}

export function removeArea(raw: string): string[] {
  const { areas } = areasState();
  const i = indexOfArea(areas, raw);
  if (areas.length === 1) {
    throw new Error(`'${areas[i]}' is the last area. To stop using sectors run \`jira sector setup --opt-out\` instead.`);
  }
  const next = areas.filter((_, j) => j !== i);
  save(next);
  return next;
}

export function renameArea(from: string, raw: string): string[] {
  const to = cleanName(raw);
  const { areas } = areasState();
  const i = indexOfArea(areas, from);
  if (areas.some((a, j) => j !== i && same(a, to))) throw new Error(`area '${to}' already exists`);
  const next = areas.map((a, j) => (j === i ? to : a));
  save(next);
  return next;
}
