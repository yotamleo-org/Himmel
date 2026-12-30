import { existsSync, readdirSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const keyOf = (branch: string) => { const m = /(?:^|\/)([a-z][a-z0-9]*)-(\d+)(?=-|$)/i.exec(branch); return m ? `${m[1].toUpperCase()}-${m[2]}` : null; };

type Env = Record<string, string | undefined>;
type Row = { key: string; branch?: string };
export type Read = { rows: Row[]; unread: boolean } | null;
export type Waits = { blocked: Read; proofs: Read };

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

const numberIn = (text: string) => { if (!/^\d+$/.test(text)) throw new Error("not a number"); return Number(text); };

function readBlocked(dir: string): Read {
  const field = (text: string, name: string) => new RegExp(`^${name}=(.*)$`, "m").exec(text)?.[1] ?? "";
  const time = (name: string) => (existsSync(join(dir, name)) ? Number(field(readFileSync(join(dir, name), "utf8"), "ts")) || 0 : 0);
  return scan(dir, ".page", false, (worker, text) => {
    const key = keyOf(worker.replaceAll("+", "/")), at = numberIn(field(text, "ts"));
    const answered = time(`${worker}.ack`) >= at || time(`${worker}.${at}.wack`) === at;
    return key && !answered && ["SHIP-STEP", "PAUSE-RISK"].includes(field(text, "class")) ? { key } : null;
  });
}

const readProofs = (dir: string): Read => scan(dir, ".json", false, (_name, text) => {
  const { key, outcome, ended } = JSON.parse(text);
  return typeof key === "string" && outcome === "launched" && !ended ? { key } : null;
});

export function readWaits(env: Env): Waits {
  const state = join(env.HOME || homedir(), ".himmel", "state");
  return {
    blocked: readBlocked(env.HIMMEL_DENIAL_ACK_DIR || join(state, "denial-acks")),
    proofs: readProofs(join(env.TICKET_STATUS_STATE_DIR || state, "proof-launch")),
  };
}
