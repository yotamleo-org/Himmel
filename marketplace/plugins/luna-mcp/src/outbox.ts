import { mkdir, open, readdir, readFile, rename, rm } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import * as z from "zod";
import { KEY_ID } from "./auth.js";

export const MAX_OUTBOX_BYTES = 50 * 2 * 512 * 1024;
export const AGENT = /^[A-Za-z0-9 _-]{1,32}$/;
export const REQUEST_FILE = /^\d{20}-[0-9a-f-]{36}\.json$/;

export const WriteRequestSchema = z.strictObject({
  v: z.literal([1, 2]),
  seq: z.number().int().nonnegative(),
  id: z.uuid(),
  keyId: z.string().regex(KEY_ID),
  agent: z.string().regex(AGENT).nullable(),
  action: z.enum(["create", "change", "move"]),
  path: z.string().min(1),
  from: z.string().min(1).nullable(),
  base: z.string().nullable(),
  result: z.string(),
  after: z.uuid().nullable(),
  at: z.string(),
});

export type WriteRequest = z.infer<typeof WriteRequestSchema>;

export type WriteState = "waiting" | "held" | "landed" | "conflict" | "refused" | "rejected";

const StateRowSchema = z.object({
  id: z.string(),
  keyId: z.string(),
  seq: z.number(),
  path: z.string(),
  from: z.string().nullable(),
  after: z.string().nullable(),
  state: z.enum(["waiting", "held", "landed", "conflict", "refused", "rejected"]),
  reason: z.string().nullable(),
  at: z.string(),
});

export const StateFileSchema = z.object({ v: z.literal(1), rows: z.array(StateRowSchema) });

export type StateRow = z.infer<typeof StateRowSchema>;

export interface LiveNote {
  path: string;
  text: string;
  id: string;
  state: WriteState;
  at: string;
}

export interface View {
  notes: Map<string, LiveNote>;
  gone: Map<string, string>;
}

export interface Outbox {
  put(r: Omit<WriteRequest, "v" | "seq" | "at">): Promise<WriteRequest>;
  hasRoom(r: Omit<WriteRequest, "v" | "seq" | "at">): Promise<boolean>;
  view(keyId: string): Promise<View>;
  current(keyId: string, path: string): Promise<LiveNote | "absent" | null>;
  live(keyId: string): Promise<LiveNote[]>;
  states(keyId: string): Promise<StateRow[]>;
}

const DEAD: ReadonlySet<WriteState> = new Set(["conflict", "refused", "rejected"]);

export const requestFileName = (r: WriteRequest): string => `${String(r.seq).padStart(20, "0")}-${r.id}.json`;

const missing = (e: unknown): boolean => (e as NodeJS.ErrnoException).code === "ENOENT";

const stateHome = (env: NodeJS.ProcessEnv): string => env["XDG_STATE_HOME"] || join(env["HOME"] || homedir(), ".local", "state");
const dataHome = (env: NodeJS.ProcessEnv): string => env["XDG_DATA_HOME"] || join(env["HOME"] || homedir(), ".local", "share");

export const defaultOutboxDir = (env: NodeJS.ProcessEnv): string => env["LUNA_MCP_OUTBOX_DIR"] || join(stateHome(env), "himmel", "luna-mcp-outbox");
export const defaultLandDir = (env: NodeJS.ProcessEnv): string => env["LUNA_LAND_DIR"] || join(dataHome(env), "himmel-luna-land");

export function createOutbox(dir: string, stateFile: string, now: () => number, maxBytes = MAX_OUTBOX_BYTES): Outbox {
  let last = 0;

  async function requests(): Promise<WriteRequest[]> {
    let names: string[];
    try {
      names = await readdir(dir);
    } catch (e) {
      if (missing(e)) return [];
      throw e;
    }
    const found: WriteRequest[] = [];
    for (const name of names.filter((n) => REQUEST_FILE.test(n)).sort()) {
      let text: string;
      try {
        text = await readFile(join(dir, name), "utf8");
      } catch (e) {
        if (missing(e)) continue;
        throw e;
      }
      found.push(WriteRequestSchema.parse(JSON.parse(text)));
    }
    return found;
  }

  async function rows(): Promise<StateRow[]> {
    let text: string;
    try {
      text = await readFile(stateFile, "utf8");
    } catch (e) {
      if (missing(e)) return [];
      throw e;
    }
    return StateFileSchema.parse(JSON.parse(text)).rows;
  }

  async function view(keyId: string): Promise<View> {
    const queued = await requests();
    const byId = new Map((await rows()).map((r) => [r.id, r]));
    const dead = new Set([...byId.values()].filter((r) => DEAD.has(r.state)).map((r) => r.id));
    for (const link of [...byId.values(), ...queued].sort((a, b) => a.seq - b.seq)) {
      if (link.after !== null && dead.has(link.after)) dead.add(link.id);
    }
    const notes = new Map<string, LiveNote>();
    const gone = new Map<string, string>();
    for (const r of queued) {
      const state = byId.get(r.id)?.state ?? "waiting";
      if (r.keyId !== keyId || dead.has(r.id) || (state !== "waiting" && state !== "held")) continue;
      if (r.from !== null) {
        notes.delete(r.from);
        gone.set(r.from, r.id);
      }
      gone.delete(r.path);
      notes.set(r.path, { path: r.path, text: r.result, id: r.id, state, at: r.at });
    }
    return { notes, gone };
  }

  return {
    async hasRoom(input) {
      const ended = new Set((await rows()).filter((r) => r.state !== "waiting" && r.state !== "held").map((r) => r.id));
      let bytes = Buffer.byteLength(JSON.stringify(input));
      for (const r of await requests()) if (!ended.has(r.id)) bytes += Buffer.byteLength(JSON.stringify(r));
      return bytes <= maxBytes;
    },
    async put(input) {
      const seen = [...(await requests()), ...(await rows())].reduce((max, r) => Math.max(max, r.seq), last);
      const at = now();
      const seq = Math.max(at * 1000, seen + 1);
      last = seq;
      const request = WriteRequestSchema.parse({ v: 2, seq, ...input, at: new Date(at).toISOString() });
      await mkdir(dir, { recursive: true, mode: 0o700 });
      const temp = join(dir, `.tmp-${request.id}`);
      try {
        const handle = await open(temp, "wx", 0o600);
        try {
          await handle.writeFile(JSON.stringify(request));
          await handle.sync();
        } finally {
          await handle.close();
        }
        await rename(temp, join(dir, requestFileName(request)));
        const folder = await open(dir, "r");
        try {
          await folder.sync();
        } finally {
          await folder.close();
        }
      } finally {
        await rm(temp, { force: true });
      }
      return request;
    },
    view,
    async current(keyId, path) {
      const { notes, gone } = await view(keyId);
      return notes.get(path) ?? (gone.has(path) ? "absent" : null);
    },
    async live(keyId) {
      return [...(await view(keyId)).notes.values()];
    },
    async states(keyId) {
      const queued = await requests();
      const known = await rows();
      const ids = new Set(known.map((r) => r.id));
      const unrecorded = queued
        .filter((r) => !ids.has(r.id))
        .map((r): StateRow => ({ id: r.id, keyId: r.keyId, seq: r.seq, path: r.path, from: r.from, after: r.after, state: "waiting", reason: null, at: r.at }));
      return [...known, ...unrecorded].filter((r) => r.keyId === keyId).sort((a, b) => a.seq - b.seq);
    },
  };
}
