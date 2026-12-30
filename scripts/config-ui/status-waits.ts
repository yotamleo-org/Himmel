import { existsSync, readdirSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { keyOf } from "./phase-stats";

type Env = Record<string, string | undefined>;
type Row = { key: string; branch?: string };
export type Read = { rows: Row[]; unread: boolean } | null;
export type Waits = { rounds: Read; blocked: Read; proofs: Read };

const LIMIT = 3;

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

function tipOf(common: string, branch: string): string | null {
  const ref = `refs/heads/${branch}`;
  if (existsSync(join(common, ref))) return readFileSync(join(common, ref), "utf8").trim();
  const packed = join(common, "packed-refs");
  if (!existsSync(packed)) return null;
  return readFileSync(packed, "utf8").split("\n").find((l) => l.endsWith(` ${ref}`))?.split(" ")[0] ?? null;
}

function passed(common: string, branch: string): boolean {
  const record = join(common, "cr-prepublish", branch);
  if (!existsSync(record)) return false;
  const tip = tipOf(common, branch);
  return tip === null || /^head (\S+)$/m.exec(readFileSync(record, "utf8"))?.[1] === tip;
}

function readRounds(common: string): Read {
  const dir = join(common, "cr-review-rounds");
  return scan(dir, ".round", true, (branch, text) => {
    const key = keyOf(branch), over = numberIn(text.trim()) < LIMIT || existsSync(join(dir, `${branch}.start.bak`)) || passed(common, branch);
    return key && !over ? { key, branch } : null;
  });
}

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

export function readWaits(env: Env, common: string | null): Waits {
  const state = join(env.HOME || homedir(), ".himmel", "state");
  return {
    rounds: common ? readRounds(common) : null,
    blocked: readBlocked(env.HIMMEL_DENIAL_ACK_DIR || join(state, "denial-acks")),
    proofs: readProofs(join(env.TICKET_STATUS_STATE_DIR || state, "proof-launch")),
  };
}
