import { readdirSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

type Env = Record<string, string | undefined>;
type Row = { key: string; branch?: string };
export type Read = { rows: Row[]; unread: boolean } | null;
export type Waits = { proofs: Read };

function scan(dir: string, ending: string, deep: boolean, rowOf: (name: string, text: string) => Row | null): Read {
  let names: string[];
  try { names = readdirSync(dir, { recursive: deep }) as string[]; } catch (e) { return (e as NodeJS.ErrnoException).code === "ENOENT" ? null : { rows: [], unread: true }; }
  const out = { rows: [] as Row[], unread: false };
  for (const name of names.filter((n) => n.endsWith(ending))) {
    try {
      const row = rowOf(name.slice(0, -ending.length), readFileSync(join(dir, name), "utf8"));
      if (row) out.rows.push(row);
    } catch { out.unread = true; }
  }
  return out;
}

const readProofs = (dir: string): Read => scan(dir, ".json", false, (_name, text) => {
  const { key, outcome, ended } = JSON.parse(text);
  return typeof key === "string" && outcome === "launched" && !ended ? { key } : null;
});

export function readWaits(env: Env): Waits {
  const state = join(env.HOME || homedir(), ".himmel", "state");
  return {
    proofs: readProofs(join(env.TICKET_STATUS_STATE_DIR || state, "proof-launch")),
  };
}
