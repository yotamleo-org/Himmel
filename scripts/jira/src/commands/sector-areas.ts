import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { SECTORS } from './sector.js';

/**
 * The user's sector areas. The built-in SECTORS are only a recommendation: until the user edits the
 * list, readers see those defaults; the first edit stores the whole list under jira.sectorAreas in
 * ~/.himmel/config.json, and from then on that list is the one every reader sees.
 */

const MAX_NAME = 60;

const load = createRequire(import.meta.url);
const settings = () => load('../../../himmelctl/lib/luna-config.js') as { update: (change: (doc: Config) => void, opts: { reason: string; file: string }) => unknown };
const shellQuote = (value: string) => (load('../../../himmelctl/lib/helpers.js') as { shellQuote: (value: string) => string }).shellQuote(value);

function configPath(): string {
  return join(process.env.HOME || homedir(), '.himmel', 'config.json');
}

type Config = { jira?: { sectorAreas?: unknown } & Record<string, unknown> } & Record<string, unknown>;

const isObject = (v: unknown): boolean => v !== null && typeof v === 'object' && !Array.isArray(v);
export const tidyName = (raw: string): string => raw.trim().replace(/\s+/g, ' ');
const same = (a: string, b: string): boolean => a.toLowerCase() === b.toLowerCase();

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
  if (!isObject(cfg)) throw new Error(`${path} must hold a JSON object`);
  return checked(cfg as Config);
}

function checked(cfg: Config): Config {
  if (cfg.jira !== undefined && !isObject(cfg.jira)) throw new Error(`${configPath()}: "jira" must be a JSON object`);
  return cfg;
}

export type AreasState = { areas: string[]; customised: boolean };

export function areasState(): AreasState {
  return areasOf(readConfig());
}

function areasOf(cfg: Config): AreasState {
  const v = cfg.jira?.sectorAreas;
  if (v === undefined) return { areas: [...SECTORS], customised: false };
  if (!Array.isArray(v) || v.length === 0 || v.some((a) => typeof a !== 'string' || a.trim() === '')) {
    throw new Error(`${configPath()}: jira.sectorAreas must be a non-empty array of area names`);
  }
  const names = (v as string[]).map(tidyName);
  return { areas: names.filter((a, i) => names.findIndex((b) => same(a, b)) === i), customised: true };
}

/** The areas to offer: the user's list when customised, else the recommended defaults. */
export function effectiveAreas(): string[] {
  return areasState().areas;
}

function edit(command: string, change: (areas: string[]) => string[]): string[] {
  readConfig();
  let next: string[] = [];
  try {
    settings().update((doc) => {
      next = change(areasOf(checked(doc)).areas);
      doc.jira = { ...doc.jira, sectorAreas: next };
    }, { reason: 'jira sector areas', file: configPath() });
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code !== 'EOPERATOR') throw e;
    throw new Error(`Only you can change the area list, an agent cannot. Run this yourself in your own terminal: ${command}\n(${(e as Error).message})`);
  }
  return next;
}

function cleanName(raw: string): string {
  const name = tidyName(raw);
  if (name === '') throw new Error('an area name cannot be blank');
  if (name.includes(',')) throw new Error(`an area name cannot contain a comma: '${name}'`);
  if (name.length > MAX_NAME) throw new Error(`an area name is at most ${MAX_NAME} characters`);
  return name;
}

function indexOfArea(areas: readonly string[], raw: string): number {
  const name = tidyName(raw);
  const i = areas.findIndex((a) => same(a, name));
  if (i < 0) throw new Error(`no area '${name}'. Current areas: ${areas.join(', ')}`);
  return i;
}

export function addArea(raw: string): string[] {
  const name = cleanName(raw);
  return edit(`jira sector areas add ${shellQuote(name)}`, (areas) => {
    if (areas.some((a) => same(a, name))) throw new Error(`area '${name}' already exists`);
    return [...areas, name];
  });
}

export function removeArea(raw: string): string[] {
  return edit(`jira sector areas remove ${shellQuote(tidyName(raw))}`, (areas) => {
    const i = indexOfArea(areas, raw);
    if (areas.length === 1) {
      throw new Error(`'${areas[i]}' is the last area. To stop using sectors run \`jira sector setup --opt-out\` instead.`);
    }
    return areas.filter((_, j) => j !== i);
  });
}

export function renameArea(from: string, raw: string): string[] {
  const to = cleanName(raw);
  return edit(`jira sector areas rename ${shellQuote(tidyName(from))} ${shellQuote(to)}`, (areas) => {
    const i = indexOfArea(areas, from);
    if (areas.some((a, j) => j !== i && same(a, to))) throw new Error(`area '${to}' already exists`);
    return areas.map((a, j) => (j === i ? to : a));
  });
}
