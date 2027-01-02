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

export function listFolders(env: Env, asked: string | null): { at: string; up: string | null; folders: Folder[] } | { error: string } {
  const home = realpathSync(env.HOME || homedir());
  let at: string;
  try { at = realpathSync(resolve(home, (asked || home).replace(/^~(?=\/|$)/, home))); } catch { return { error: "There is no such folder." }; }
  if (at !== home && !at.startsWith(home + sep)) return { error: "Only folders in your home folder are listed. Type the path of another one." };
  let entries;
  try { entries = inside(at); } catch { return { error: "This folder cannot be read." }; }
  const folders = entries.filter((e) => e.isDirectory()).map((e) => ({ name: e.name, path: join(at, e.name), ...notesIn(join(at, e.name)) }));
  return { at, up: at === home ? null : dirname(at), folders: folders.sort((a, b) => a.name.localeCompare(b.name)) };
}
