import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { constants } from "node:fs";
import { mkdir, open, readdir, readFile, rename, rm } from "node:fs/promises";
import { join } from "node:path";
import { KEY_ID } from "../auth.js";
import { REQUEST_FILE, requestFileName, StateFileSchema, WriteRequestSchema, type StateRow, type WriteRequest, type WriteState } from "../outbox.js";
import { foldName } from "../write-policy.js";

export const MAX_REQUEST_BYTES = 4 * 1024 * 1024;
export const HISTORY_MS = 24 * 60 * 60 * 1000;
const ROW_MS = 7 * HISTORY_MS;
const REJECTED_MS = 30 * HISTORY_MS;
const LOCK_WAIT_SECONDS = 10;

export type Blobs = Record<string, string | null>;

export interface Landed {
  requestId: string;
  at: number;
  path: string;
  from: string | null;
  before: string | null;
  after: string;
  yes: boolean;
}

export interface Group {
  id: string;
  requestIds: string[];
  reasons: string[];
}

export interface Yes {
  groupId: string;
  requestIds: string[];
  blobs: Blobs;
  hash: string;
}

export type AlertKind = "waiting" | "group";

export interface LandRecord {
  live(): WriteRequest[];
  row(id: string): StateRow | undefined;
  states(): ReadonlyMap<string, WriteState>;
  takeIn(outboxDir: string): Promise<void>;
  setState(id: string, state: WriteState, reason: string | null): void;
  groups(): Group[];
  setShown(yes: Yes): void;
  shown(groupId: string): Yes | null;
  approve(yes: Yes): void;
  yeses(): Yes[];
  dropYes(groupId: string): void;
  pending(): readonly Landed[];
  setPlaced(writes: readonly Landed[]): void;
  recordLanded(ids: ReadonlySet<string>): void;
  history(): readonly Landed[];
  ended(): string[];
  closed(): string[];
  alertDue(kind: AlertKind, id: string): boolean;
  markAlerted(kind: AlertKind, id: string): void;
  save(): Promise<void>;
}

interface Kept {
  v: 1;
  history: Landed[];
  yeses: Yes[];
  shown: Yes[];
  placed: Landed[];
  alerts: string[];
  rejected: Record<string, number>;
}

const sha256 = (text: string): string => createHash("sha256").update(text).digest("hex");

export function yesHash(requestIds: readonly string[], blobs: Blobs): string {
  const texts = Object.keys(blobs)
    .sort()
    .map((path) => {
      const text = blobs[path] ?? null;
      return [path, text === null ? null : sha256(text)];
    });
  return sha256(JSON.stringify([requestIds, texts]));
}

export const isLive = (state: WriteState): boolean => state === "waiting" || state === "held";

const missing = (e: unknown): boolean => (e as NodeJS.ErrnoException).code === "ENOENT";

async function namesIn(dir: string): Promise<string[]> {
  try {
    return await readdir(dir);
  } catch (e) {
    if (missing(e)) return [];
    throw e;
  }
}

async function textOrNull(file: string): Promise<string | null> {
  try {
    return await readFile(file, "utf8");
  } catch (e) {
    if (missing(e)) return null;
    throw e;
  }
}

export async function replaceFile(file: string, data: string | Buffer): Promise<void> {
  const temp = `${file}.tmp`;
  await rm(temp, { force: true });
  const handle = await open(temp, "wx", 0o600);
  try {
    await handle.writeFile(data);
    await handle.sync();
  } finally {
    await handle.close();
  }
  await rename(temp, file);
}

async function regularFile(file: string): Promise<Buffer | string> {
  let handle;
  try {
    handle = await open(file, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === "ELOOP") return "the request is not a regular file";
    throw e;
  }
  try {
    const st = await handle.stat();
    if (!st.isFile()) return "the request is not a regular file";
    if (st.size > MAX_REQUEST_BYTES) return "the request is too large";
    return await handle.readFile();
  } finally {
    await handle.close();
  }
}

function parsed(bytes: Buffer): unknown {
  try {
    return JSON.parse(bytes.toString("utf8"));
  } catch {
    return undefined;
  }
}

export async function openRecord(dir: string, now: () => number): Promise<LandRecord> {
  const store = join(dir, "store");
  const stateFile = join(dir, "states.json");
  const recordFile = join(dir, "record.json");

  const stateText = await textOrNull(stateFile);
  const rows = new Map<string, StateRow>((stateText === null ? [] : StateFileSchema.parse(JSON.parse(stateText)).rows).map((r) => [r.id, r]));
  const keptText = await textOrNull(recordFile);
  const kept: Kept = keptText === null ? { v: 1, history: [], yeses: [], shown: [], placed: [], alerts: [], rejected: {} } : (JSON.parse(keptText) as Kept);
  const requests = new Map<string, WriteRequest>();
  const incoming = new Map<string, Buffer>();
  let inOutbox: Set<string> | null = null;
  const closed = new Set<string>();

  const nameOf = (row: StateRow): string => requestFileName(row as unknown as WriteRequest);

  function setState(id: string, state: WriteState, reason: string | null): void {
    const row = rows.get(id);
    if (!row) return;
    if (isLive(row.state) && !isLive(state)) closed.add(id);
    row.state = state;
    row.reason = reason;
    if (state === "rejected") kept.rejected[nameOf(row)] = now();
  }

  const done = new Set(kept.history.map((w) => w.requestId));
  for (const row of rows.values()) {
    if (isLive(row.state) && done.has(row.id)) setState(row.id, "landed", null);
    if (!isLive(row.state)) continue;
    const text = await textOrNull(join(store, nameOf(row)));
    const request = text === null ? undefined : WriteRequestSchema.safeParse(JSON.parse(text)).data;
    if (request) requests.set(row.id, request);
    else setState(row.id, "refused", "the stored request is gone");
  }

  const live = (): WriteRequest[] =>
    [...requests.values()].filter((r) => isLive((rows.get(r.id) as StateRow).state)).sort((a, b) => a.seq - b.seq);

  function groups(): Group[] {
    const held = live().filter((r) => rows.get(r.id)?.state === "held");
    let found: { requests: WriteRequest[]; paths: Set<string> }[] = [];
    for (const r of held) {
      const paths = new Set([r.path, ...(r.from === null ? [] : [r.from])].map(foldName));
      const joined = found.filter((g) => [...paths].some((p) => g.paths.has(p)));
      const merged = { requests: [...joined.flatMap((g) => g.requests), r].sort((a, b) => a.seq - b.seq), paths: new Set([...joined.flatMap((g) => [...g.paths]), ...paths]) };
      found = [...found.filter((g) => !joined.includes(g)), merged];
    }
    return found
      .sort((a, b) => (a.requests[0] as WriteRequest).seq - (b.requests[0] as WriteRequest).seq)
      .map((g) => ({
        id: (g.requests[0] as WriteRequest).id,
        requestIds: g.requests.map((r) => r.id),
        reasons: [...new Set(g.requests.map((r) => rows.get(r.id)?.reason ?? "held"))],
      }));
  }

  function dropYes(groupId: string): void {
    kept.yeses = kept.yeses.filter((y) => y.groupId !== groupId);
    kept.shown = kept.shown.filter((y) => y.groupId !== groupId);
    kept.alerts = kept.alerts.filter((a) => a !== `group:${groupId}`);
  }

  function refuse(name: string, content: unknown, reason: string): void {
    const seen = (typeof content === "object" && content !== null ? content : {}) as Record<string, unknown>;
    const text = (value: unknown): string | null => (typeof value === "string" ? value : null);
    const keyId = text(seen["keyId"]);
    const id = name.slice(21, -5);
    closed.add(id);
    rows.set(id, {
      id,
      keyId: keyId !== null && KEY_ID.test(keyId) ? keyId : "",
      seq: Number(name.slice(0, 20)),
      path: text(seen["path"]) ?? "",
      from: text(seen["from"]),
      after: null,
      state: "refused",
      reason,
      at: new Date(now()).toISOString(),
    });
  }

  return {
    live,
    row: (id) => rows.get(id),
    states: () => new Map([...rows.values()].map((r) => [r.id, r.state])),

    async takeIn(outboxDir) {
      const names = (await namesIn(outboxDir)).filter((n) => REQUEST_FILE.test(n)).sort();
      inOutbox = new Set(names.map((n) => n.slice(21, -5)));
      for (const name of names) {
        const id = name.slice(21, -5);
        if (rows.has(id)) continue;
        let bytes: Buffer | string;
        try {
          bytes = await regularFile(join(outboxDir, name));
        } catch (e) {
          if (missing(e)) continue;
          throw e;
        }
        if (typeof bytes === "string") {
          refuse(name, undefined, bytes);
          continue;
        }
        const content = parsed(bytes);
        const request = WriteRequestSchema.safeParse(content).data;
        if (!request || requestFileName(request) !== name) {
          refuse(name, content, "the request is malformed");
          continue;
        }
        requests.set(id, request);
        incoming.set(name, bytes);
        rows.set(id, { id, keyId: request.keyId, seq: request.seq, path: request.path, from: request.from, after: request.after, state: "waiting", reason: null, at: request.at });
      }
    },

    setState,
    groups,
    setShown(yes) {
      kept.shown = [...kept.shown.filter((y) => y.groupId !== yes.groupId), yes];
    },
    shown: (groupId) => kept.shown.find((y) => y.groupId === groupId) ?? null,
    approve(yes) {
      const group = groups().find((g) => g.id === yes.groupId);
      for (const id of group?.requestIds ?? []) if (!yes.requestIds.includes(id)) setState(id, "waiting", "waits for the approved writes before it");
      kept.yeses = [...kept.yeses.filter((y) => y.groupId !== yes.groupId), yes];
    },
    yeses: () => [...kept.yeses],
    dropYes,
    pending: () => kept.placed,
    setPlaced(writes) {
      kept.placed = [...writes];
    },
    recordLanded(ids) {
      for (const write of kept.placed) {
        if (!ids.has(write.requestId)) continue;
        kept.history.push({ ...write, at: now() });
        setState(write.requestId, "landed", null);
      }
      kept.placed = [];
      for (const yes of kept.yeses) {
        if (yes.requestIds.every((id) => !isLive(rows.get(id)?.state ?? "landed"))) dropYes(yes.groupId);
      }
    },
    history: () => kept.history.filter((w) => w.at > now() - HISTORY_MS),
    ended: () => [...rows.values()].filter((r) => !isLive(r.state)).map((r) => r.id),
    closed: () => [...closed],
    alertDue: (kind, id) => !kept.alerts.includes(`${kind}:${id}`),
    markAlerted(kind, id) {
      kept.alerts.push(`${kind}:${id}`);
    },

    async save() {
      await mkdir(store, { recursive: true, mode: 0o700 });
      for (const [name, bytes] of incoming) await replaceFile(join(store, name), bytes);
      incoming.clear();
      if (inOutbox !== null) {
        const needed = new Set(live().map((r) => r.after));
        for (const row of [...rows.values()]) {
          if (isLive(row.state) || needed.has(row.id) || inOutbox.has(row.id)) continue;
          if (Date.parse(row.at) < now() - ROW_MS) rows.delete(row.id);
        }
      }
      for (const [name, at] of Object.entries(kept.rejected)) if (at < now() - REJECTED_MS) delete kept.rejected[name];
      kept.history = kept.history.filter((w) => w.at > now() - HISTORY_MS);
      kept.alerts = kept.alerts.filter((a) => rows.has(a.slice(a.indexOf(":") + 1)));
      await replaceFile(recordFile, JSON.stringify(kept));
      await replaceFile(stateFile, JSON.stringify({ v: 1, rows: [...rows.values()].sort((a, b) => a.seq - b.seq) }));
      const texts = new Set([...live().map(requestFileName), ...Object.keys(kept.rejected)]);
      for (const name of await namesIn(store)) if (!texts.has(name)) await rm(join(store, name), { force: true });
    },
  };
}

export class LockBusy extends Error {}

export async function withLandLock<T>(dir: string, fn: () => Promise<T>, waitSeconds = LOCK_WAIT_SECONDS): Promise<T> {
  await mkdir(dir, { recursive: true, mode: 0o700 });
  const holder = spawn("flock", ["-w", String(waitSeconds), join(dir, "lock"), "cat"], { stdio: ["pipe", "pipe", "inherit"] });
  const gone = new Promise<void>((resolve) => {
    holder.once("close", () => resolve());
    holder.once("error", () => resolve());
  });
  holder.stdin.on("error", () => undefined);
  const held = new Promise<boolean>((resolve) => {
    holder.stdout.once("data", () => resolve(true));
    void gone.then(() => resolve(false));
  });
  holder.stdin.write("held\n");
  if (!(await held)) throw new LockBusy("another luna-land command holds the lock");
  try {
    return await fn();
  } finally {
    holder.stdin.end();
    await gone;
  }
}
