import { readdirSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve, sep } from "node:path";

type Env = Record<string, string | undefined>;
export type Folder = { name: string; path: string; notes: number; more: boolean };

const LOOK_AT = 3000;
const inside = (dir: string) => readdirSync(dir, { withFileTypes: true }).filter((e) => !e.name.startsWith("."));

function notesIn(dir: string): { notes: number; more: boolean } {
  let notes = 0, seen = 0;
  const open = [dir];
  while (open.length > 0) {
    const at = open.shift()!;
    let entries;
    try { entries = inside(at); } catch { continue; }
    for (const e of entries) {
      if (++seen > LOOK_AT) return { notes, more: true };
      if (e.isDirectory()) { if (e.name !== "node_modules") open.push(join(at, e.name)); }
      else if (e.isFile() && e.name.toLowerCase().endsWith(".md")) notes++;
    }
  }
  return { notes, more: false };
}

export function foldersIn(at: string): Folder[] {
  const folders = inside(at).filter((e) => e.isDirectory()).map((e) => ({ name: e.name, path: join(at, e.name), ...notesIn(join(at, e.name)) }));
  return folders.sort((a, b) => a.name.localeCompare(b.name));
}

export function listFolders(env: Env, asked: string | null): { at: string; up: string | null; folders: Folder[] } | { error: string } {
  const home = realpathSync(env.HOME || homedir());
  let at: string;
  try { at = realpathSync(resolve(home, (asked || home).replace(/^~(?=\/|$)/, home))); } catch { return { error: "There is no such folder." }; }
  if (at !== home && !at.startsWith(home + sep)) return { error: "This folder is outside your home folder. Connect it in the terminal: himmelctl vault connect <folder>" };
  try { return { at, up: at === home ? null : dirname(at), folders: foldersIn(at) }; } catch { return { error: "This folder cannot be read." }; }
}

export const withFolders = (vaults: { path: string }[]) => vaults.map((v) => {
  try { return { ...v, ...notesIn(v.path), folders: foldersIn(v.path) }; } catch { return { ...v, notes: 0, more: false, folders: [] }; }
});
