// sse.ts — stream a Claude Code session journal as AG-UI events over SSE.
//
// resolveJournal(home, run): <run> must be a lowercase session UUID; it names
// exactly one projects/<slug>/<run>.jsonl under ~/.claude, ~/.claude-codex, or
// a config root discovered by the live census. Its realpath stays under that
// projects directory's realpath (a symlinked file or project directory that
// leaves it does not count). A custom root's projects directory must also stay
// inside the real config directory. The path is only ever joined from readdir
// names and the validated UUID.
// journalStream re-checks the opened fd against that realpath, so a swap after the check is not served.
//
// journalStream(path, ...): reads the file from the start through the journal
// mapper, then polls for appends every pollMs. It also follows the session's
// subagent transcripts (<session>/subagents/agent-<id>.jsonl),
// merging their lines with the journal's in timestamp order, so the page can
// show which agent did what. It ends when the client cancels, when no run is
// open and no file has grown for idleMs, or at maxMs. A comment line every HEARTBEAT_MS keeps Bun's idleTimeout from
// cutting a quiet stream. The wire format is hand-encoded and identical to
// @ag-ui/encoder's EventEncoder (`data: <json>\n\n`); config-ui takes no
// dependency for it.
//
// With a busRoot the stream also carries the himmel-bus messages the run's own session (its journal's
// agent-name) sent or received, read through the one collector (busEvents), never another session's.

import { constants, existsSync } from "node:fs";
import { open, readdir, realpath, stat, type FileHandle } from "node:fs/promises";
import { isAbsolute, join, normalize, sep } from "node:path";
import { busEvents } from "../../../marketplace/plugins/himmel-bus/lib/agui.mjs";
import { createJournalMapper } from "./journal-mapper.ts";
import { laneOfJournal } from "./lane.ts";
import { byTime, stampLines, subagentFiles, type Line } from "./journal-merge.ts";
import type { AguiEvent } from "./events.ts";

export const RUN_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const CHUNK = 256 * 1024;
const HEARTBEAT_MS = 15_000;

const extraRoots = new Set<string>();
export async function registerConfigRoot(dir: string): Promise<void> {
  if (!isAbsolute(dir) || dir.split(sep).includes("..") || normalize(dir) !== dir) return;
  try {
    const config = await realpath(dir), projects = await realpath(join(dir, "projects"));
    if (!projects.startsWith(join(config, sep)) || !(await stat(projects)).isDirectory()) return;
  } catch { return; }
  extraRoots.add(dir);
  if (extraRoots.size > 32) extraRoots.delete(extraRoots.values().next().value!);
}
export const configRoots = (): string[] => [...extraRoots];

export type Resolved = { path: string } | { status: 400 | 404 | 409 };

export async function resolveJournal(home: string, run: string): Promise<Resolved> {
  if (!RUN_ID.test(run)) return { status: 400 };
  const found: string[] = [];
  const defaults = [join(home, ".claude"), join(home, ".claude-codex")];
  for (const config of [...defaults, ...configRoots()]) {
    let root: string, slugs: string[];
    try {
      root = await realpath(join(config, "projects"));
      if (!defaults.includes(config) && !root.startsWith(join(await realpath(config), sep))) continue;
      slugs = await readdir(root);
    } catch { continue; }
    for (const slug of slugs) {
      let real: string;
      try { real = await realpath(join(root, slug, `${run}.jsonl`)); } catch { continue; }
      if (!real.startsWith(root + sep)) continue;
      try { if (!(await stat(real)).isFile()) continue; } catch { continue; }
      if (!found.includes(real)) found.push(real);
    }
  }
  if (found.length === 0) return { status: 404 };
  if (found.length > 1) return { status: 409 };
  return { path: found[0] };
}

export const busRootOf = (env: Record<string, string | undefined>, home: string) =>
  join(env.XDG_STATE_HOME && isAbsolute(env.XDG_STATE_HOME) ? env.XDG_STATE_HOME : join(home, ".local", "state"), "himmel", "bus");

export type StreamOpts = {
  threadId: string; pollMs: number; idleMs: number; maxMs: number; busRoot?: string;
  redact: (value: unknown) => unknown; onClose: () => void;
};

const ID_FIELDS = new Set(["type", "threadId", "runId", "messageId", "toolCallId", "parentMessageId", "toolCallName", "role", "timestamp", "failure"]);
const AGENT_FIELDS = new Set(["agent", "subagent"]);
const FREE_AGENT_FIELDS = ["name", "model", "kind"];
const redactAgent = (a: unknown, redact: (value: unknown) => unknown) => {
  if (!a || typeof a !== "object" || (a as { id?: unknown }).id === "main") return a;
  const out: Record<string, unknown> = { ...(a as Record<string, unknown>) };
  for (const k of FREE_AGENT_FIELDS) if (k in out) out[k] = redact(out[k]);
  return out;
};
export function redactPayload(e: AguiEvent, redact: (value: unknown) => unknown): AguiEvent {
  return Object.fromEntries(Object.entries(e).map(([k, v]) =>
    [k, ID_FIELDS.has(k) ? v : AGENT_FIELDS.has(k) ? redactAgent(v, redact) : redact(v)])) as AguiEvent;
}

type Source = { path: string; fh?: FileHandle; offset: number; size: number; tail: string; utf8: TextDecoder; last: { ts: number }; backwards?: true };

const PROC_FD = existsSync("/proc/self/fd");
async function openVerified(path: string): Promise<FileHandle> {
  const h = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW);
  try {
    if (PROC_FD && (await realpath(`/proc/self/fd/${h.fd}`)) !== path) throw new Error("journal moved outside its validated path");
  } catch (e) { await h.close(); throw e; }
  return h;
}

export function journalStream(path: string, o: StreamOpts): ReadableStream<Uint8Array> {
  const mapper = createJournalMapper({ threadId: o.threadId, redact: o.redact, lane: laneOfJournal(path) === "native" ? undefined : laneOfJournal(path) });
  const enc = new TextEncoder();
  const started = Date.now();
  const src = (p: string): Source => ({ path: p, offset: 0, size: 0, tail: "", utf8: new TextDecoder(), last: { ts: -Infinity } });
  const main = src(path);
  const subs: Source[] = [];
  const known = new Set<string>([path]);
  let held: Line[] = [];
  let session: string | undefined;
  const mine = new Set<string>();
  const sent = new Set<string>();
  let order = 0, grewAt = started, beatAt = started, runOpen = false, closed = false;
  let timer: ReturnType<typeof setTimeout> | undefined, deadline: ReturnType<typeof setTimeout> | undefined, wake: (() => void) | undefined;
  const cleanup = () => {
    if (closed) return;
    closed = true;
    clearTimeout(timer);
    clearTimeout(deadline);
    wake?.();
    for (const s of [main, ...subs]) s.fh?.close().catch(() => {});
    o.onClose();
  };
  const frame = (events: AguiEvent[]) => {
    for (const e of events) {
      if (e.type === "RUN_STARTED") runOpen = true;
      else if (e.type === "RUN_FINISHED" || e.type === "RUN_ERROR") runOpen = false;
    }
    return enc.encode(events.map((e) => `data: ${JSON.stringify(redactPayload(e, o.redact))}\n\n`).join(""));
  };
  const end = (c: ReadableStreamDefaultController<Uint8Array>, tail: AguiEvent[] = []) => {
    if (tail.length) c.enqueue(frame(tail));
    cleanup();
    c.close();
  };
  const read = async (s: Source): Promise<Line[] | null> => {
    if (!s.fh) {
      const h = await openVerified(s.path);
      if (closed) { await h.close(); return []; }
      s.fh = h;
    }
    const size = (s.size = (await s.fh.stat()).size);
    if (size < s.offset) return null;
    if (size === s.offset) return [];
    const buf = Buffer.alloc(Math.min(CHUNK, size - s.offset));
    const { bytesRead } = await s.fh.read(buf, 0, buf.length, s.offset);
    s.offset += bytesRead;
    grewAt = Date.now();
    const parts = (s.tail + s.utf8.decode(buf.subarray(0, bytesRead), { stream: true })).split("\n");
    s.tail = parts.pop()!;
    return stampLines(parts, s.last, () => order++, () => {
      if (s.backwards) return;
      s.backwards = true;
      console.warn(`agui: a timestamp in ${s.path} goes backwards; its lines are released in file order`);
    });
  };
  const sniff = (lines: Line[]) => {
    for (const l of lines) {
      if (!l.text.includes('"agent-name"')) continue;
      try { const n = JSON.parse(l.text); if (n?.type === "agent-name" && typeof n.agentName === "string") {
        if (session !== n.agentName) { mine.clear(); sent.clear(); }
        session = n.agentName;
      } } catch { }
    }
  };
  const map = (lines: Line[]) => lines.sort(byTime).flatMap((l) => mapper.pushLine(l.text));
  type BusDelta = AguiEvent & { timestamp: number; delta: { path: string; value?: { f?: string; r?: string } }[] };
  let scanning = false, restUntil = 0, scanned: { name: string; at: number; batch: BusDelta[] } | undefined;
  let collected: { name: string; at: number } | undefined, fails = 0;
  const collect = () => {
    const root = o.busRoot, name = session;
    if (!root || !name || scanning || Date.now() < restUntil) return;
    scanning = true;
    const at = Date.now();
    void (async () => {
      let batch: BusDelta[] = [];
      try { for await (const e of busEvents(root, { since: 0 })) batch.push(e as BusDelta); fails = 0; } catch { batch = []; fails++; }
      scanned = { name, at: fails && fails < 3 ? 0 : at, batch };
      restUntil = Math.max(Date.now() * 2 - at, fails ? Date.now() + o.pollMs : 0);
      wake?.();
    })();
  };
  const busBehind = () => !!o.busRoot && !!session && (collected?.name !== session || collected.at < grewAt + o.idleMs);
  const busFor = (): AguiEvent[] => {
    if (!scanned) return [];
    const { name, at, batch } = scanned;
    scanned = undefined;
    scanning = false;
    if (name !== session) return [];
    collected = { name, at };
    const idOf = (e: BusDelta) => /^\/bus\/msgs\/([^/]+)/.exec(e.delta[0].path)?.[1] ?? "";
    for (const e of batch) {
      const d = e.delta[0];
      if (/^\/bus\/msgs\/[^/]+$/.test(d.path) && (d.value?.f === session || d.value?.r === session)) mine.add(idOf(e));
    }
    const fresh = batch.filter((e) => mine.has(idOf(e)) && !sent.has(`${e.delta[0].path}@${e.timestamp}`));
    for (const e of fresh) sent.add(`${e.delta[0].path}@${e.timestamp}`);
    if (fresh.length) grewAt = Date.now();
    return fresh;
  };
  return new ReadableStream<Uint8Array>({
    start(c) {
      deadline = setTimeout(() => {
        if (closed) return;
        cleanup();
        try { c.close(); } catch {}
      }, o.maxMs);
    },
    async pull(c) {
      try {
        while (!closed) {
          if (Date.now() - started >= o.maxMs) return end(c);
          for (const p of await subagentFiles(path, known)) { known.add(p); subs.push(src(p)); }
          const fromMain = await read(main);
          if (fromMain === null) return end(c);
          sniff(fromMain);
          held.push(...fromMain);
          for (const s of subs) {
            if (s.offset > s.size) continue;
            const lines = await read(s).catch(() => null);
            if (lines) held.push(...lines);
            else s.offset = s.size + 1;
          }
          const live = [main, ...subs].filter((s) => s.offset <= s.size);
          const behind = live.filter((s) => s.offset < s.size);
          const pending = live.filter((s) => s.offset < s.size || s.tail);
          const cut = pending.length ? Math.min(...pending.map((s) => s.last.ts)) : Infinity;
          const ready = held.filter((l) => l.ts <= cut);
          held = held.filter((l) => l.ts > cut);
          const events = [...map(ready), ...busFor()];
          if (events.length) { collect(); c.enqueue(frame(events)); return; }
          if (ready.length || behind.length) continue;
          if (!runOpen && !busBehind() && Date.now() - grewAt >= o.idleMs) {
            const rest = [main, ...subs].filter((s) => s.tail).map((s) => ({ text: s.tail, ts: s.last.ts, order: order++ }));
            for (const s of [main, ...subs]) s.tail = "";
            return end(c, [...map([...held, ...rest]), ...mapper.flush()]);
          }
          collect();
          if (Date.now() - beatAt >= HEARTBEAT_MS) { beatAt = Date.now(); c.enqueue(enc.encode(": keepalive\n\n")); return; }
          await new Promise<void>((r) => { wake = r; timer = setTimeout(r, o.pollMs); });
        }
      } catch (e) {
        if (closed) return;
        cleanup();
        c.error(e);
      }
    },
    cancel() { cleanup(); },
  });
}
