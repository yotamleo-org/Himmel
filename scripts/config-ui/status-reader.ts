// Joins the seven local sources of the Status page. Each source keeps its last good read, so one that fails never blanks another.
import { existsSync, readFileSync } from "node:fs";
import { basename, join } from "node:path";
import { t3Nodes, t3StoreFile } from "./agui/fleet";
import { inHandoverRoot, openLedger, readPrs, repoSlug } from "./board";
import { runningVersion } from "./roadmap";
import { readDbFacts } from "./status-db";
import { createHistory } from "./status-history";
import { createMirror, readPromises } from "./status-jira";
import { buildStatus, NO_VERSION, ticketMore, type Facts } from "./status-model";
import type { Ask, Closed, Note, Src, SrcId, StatusModel, TicketMore } from "./status-types";
import { jiraMirrorDir } from "./tracker-sources";

type Env = Record<string, string | undefined>;
type ChainNotes = { keys?: Record<string, string>; changes?: Record<string, string[]> };
/** env is the server's own; senv adds the settings files to it. */
export type ReaderOpts = { env: Env; senv: () => Env; repo: string; now: () => number; redact: (s: string) => string };
export type StatusReader = {
  read(version?: string): Promise<StatusModel>; closed(version?: string): Promise<{ tag: string; tickets: Closed[] }>;
  ticket(key: string): Promise<TicketMore | null>; needs(): Promise<{ notes: Note[]; asks: Ask[] }>; chainNotes(): unknown;
};

const REUSE_MS = 5_000, HOUR = 3_600_000;
const turn = () => new Promise<void>((r) => setImmediate(r));
const PRIVATE_CHAIN = "specs/status/chain-w21.private.json";
const FLEET = join(import.meta.dir, "fleet.sh");
/** A read: its value, the time of its data, and why it is not complete. null value = the source is not on this machine. */
type Got<T> = { value: T | null; at?: string | null; reason?: string; state?: Src["state"] };

const PATHS = /(?:~|(?<![\w.:/])\/(?:home|Users|root|tmp|var|run|mnt|media|opt|etc|usr|private))(?:\/[^\s"'`,;:)\]]*)+|(?<![\w/])[\w.-]+(?:\/[\w.-]+)+\.(?:md|jsonl?|tsv|sh|txt)\b|(?<![\w/])[\w.-]+\.(?:md|jsonl)\b/g;
export const noPaths = (s: string) => s.replace(PATHS, "(file)");

class Source<T> {
  private good: T | null = null; private at: string | null = null; private state: Src["state"] = "absent"; private reason?: string;
  constructor(private limit: number | null, private o: ReaderOpts) {}
  async read(get: () => Got<T> | Promise<Got<T>>): Promise<T | null> {
    try {
      const got = await get();
      this.good = got.value;
      this.at = got.at === undefined ? (got.value === null ? null : new Date(this.o.now()).toISOString()) : got.at;
      this.state = got.state ?? (got.value === null ? "absent" : "ok");
      this.reason = got.reason;
    } catch (e) {
      this.state = "error";
      this.reason = noPaths(this.o.redact(String((e as Error)?.message ?? e))).slice(0, 200);
    }
    return this.good;
  }
  src(): Src {
    const old = this.limit !== null && this.state !== "absent" && (this.at === null || this.o.now() - Date.parse(this.at) > this.limit);
    return { state: this.state, ...(this.reason ? { reason: this.reason } : {}), ...(this.at ? { at: this.at } : {}), stale: old };
  }
}

export function createStatusReader(o: ReaderOpts): StatusReader {
  const jira = new Source<Facts["jira"] & {}>(HOUR, o), db = new Source<Facts["db"] & {}>(HOUR, o), git = new Source<Facts["git"] & {}>(24 * HOUR, o);
  const t3 = new Source<Facts["t3"] & {}>(null, o), workers = new Source<Facts["workers"] & {}>(null, o), owed = new Source<Facts["owed"] & {}>(null, o);
  const promises = new Map<string, Source<Facts["promises"] & {}>>();
  const kept = new Map<string, { at: number; value: unknown }>();
  const reuse = <T>(key: string, get: () => T): T => {
    const hit = kept.get(key), t = o.now();
    if (hit && Math.abs(t - hit.at) < REUSE_MS) return hit.value as T;
    const value = get();
    kept.set(key, { at: t, value });
    if (value instanceof Promise) value.catch(() => kept.delete(key));
    return value;
  };
  const settings = () => reuse("settings", () => { const env = o.senv(); return { env, slug: repoSlug(env) ?? null }; });
  let mirror: { id: string; read: ReturnType<typeof createMirror>["read"] } | null = null;
  let history: { id: string; read: ReturnType<typeof createHistory>["read"] } | null = null;
  const bucketWith = (env: Env, name: string): string | null => {
    const file = env.HIMMEL_BUCKET_DIR ? join(env.HIMMEL_BUCKET_DIR, name) : inHandoverRoot(env, name);
    return file && existsSync(file) ? file.slice(0, -name.length) : null;
  };

  async function readJira(env: Env): Promise<Got<Facts["jira"] & {}>> {
    const dir = jiraMirrorDir(env), project = env.JIRA_PROJECT_KEY || basename(dir), id = `${dir}\0${project}`;
    if (mirror?.id !== id) mirror = { id, read: createMirror(dir, project, o.redact).read };
    const { issues, lastSync, bad } = await reuse(`jira\0${id}`, mirror.read);
    if (!issues.size) return { value: null, reason: "there is no local Jira copy on this machine" };
    const { current, list } = runningVersion(dir, project, issues.values());
    return { value: { issues, versions: list, current }, at: lastSync, ...(bad ? { reason: `${bad} ${bad === 1 ? "file" : "files"} of the copy could not be read` } : {}) };
  }
  async function readGit(env: Env): Promise<Got<Facts["git"] & {}>> {
    const project = env.JIRA_PROJECT_KEY || basename(jiraMirrorDir(env)), id = `${o.repo}\0${project}`;
    if (history?.id !== id) history = { id, read: createHistory(o.repo, project).read };
    const h = await history.read();
    return h ? { value: h.of, at: h.fetchedAt } : { value: null, reason: "there is no fetched main branch to read" };
  }
  function readDb(): Got<Facts["db"] & {}> {
    try {
      const facts = readDbFacts(o.env);
      return { value: facts, at: facts.lastIngest, ...(facts.enabled ? {} : { state: "disabled" as const, reason: "the state database is switched off, so this is the last recorded data" }) };
    } catch (e) {
      if ((e as { code?: string }).code === "bad-call" && /no database/.test(String((e as Error).message))) return { value: null, reason: "there is no state database on this machine yet" };
      throw e;
    }
  }
  function readT3(): Got<Facts["t3"] & {}> {
    const store = t3StoreFile(o.env);
    if (!store || !existsSync(store)) return { value: null, reason: "there is no T3 session store on this machine" };
    const nodes = t3Nodes({ script: FLEET, env: { T3_SEND_PROJECT: o.repo, ...o.env } }, o.redact);
    if (!nodes) throw new Error("the T3 session store cannot be read");
    return { value: nodes };
  }
  function readWorkers(env: Env): Got<Facts["workers"] & {}> {
    const r = reuse("workers", () => readPrs(env));
    return r.state === "ok" ? { value: r.prs, ...(r.unread.length ? { reason: `${r.unread.length} worker records could not be read` } : {}) } : { value: null, reason: "there are no worker records on this machine" };
  }
  function readOwed(env: Env): Got<Facts["owed"] & {}> {
    const bucket = bucketWith(env, "owed.jsonl");
    if (!bucket) return { value: null, reason: "there is no owed ledger on this machine" };
    return { value: openLedger(bucket).map((r) => ({ ...r, id: noPaths(o.redact(r.id)), text: noPaths(o.redact(String(r.text ?? r.id))) })) };
  }
  function readPromised(env: Env, version: string): Got<Facts["promises"] & {}> {
    const name = `specs/versions/${version}-promise.tsv`, bucket = /^[\w.-]+$/.test(version) ? bucketWith(env, name) : null;
    const read = bucket && readPromises(bucket, version);
    return read ? { value: { of: read.of, list: read.list.map((p) => ({ ...p, part: o.redact(p.part), text: o.redact(p.text) })) } } : { value: null, reason: "this version has no promise file on this machine" };
  }

  async function facts(asked?: string): Promise<{ f: Facts; version: string | null }> {
    const { env, slug } = settings();
    const [j, g] = await Promise.all([jira.read(() => readJira(env)), git.read(() => readGit(env))]);
    const d = await db.read(readDb);
    await turn();
    const s = await t3.read(readT3);
    await turn();
    const w = await workers.read(() => readWorkers(env)), l = await owed.read(() => readOwed(env));
    await turn();
    const version = j ? asked ?? j.current ?? NO_VERSION : null;
    let promised = promises.get(version ?? "");
    if (!promised) promised = new Source<Facts["promises"] & {}>(null, o);
    const p = await promised.read(() => readPromised(env, version ?? ""));
    if (version === null || version === NO_VERSION || j!.versions.some((v) => v.n === version)) promises.set(version ?? "", promised);
    const sources: Record<SrcId, Src> = { jira: jira.src(), db: db.src(), git: git.src(), t3: t3.src(), workers: workers.src(), promises: promised.src(), owed: owed.src() };
    return { f: { jira: j, db: d, git: g, t3: s, workers: w, promises: p, owed: l, planned: planned(), sources, slug }, version };
  }
  const chainNotes = (): ChainNotes | null => {
    const bucket = bucketWith(settings().env, PRIVATE_CHAIN);
    return bucket ? JSON.parse(readFileSync(join(bucket, PRIVATE_CHAIN), "utf8")) : null;
  };
  const planned = (): string[] => reuse("planned", () => {
    try { const n = chainNotes(); return [...new Set([...Object.values(n?.keys ?? {}), ...Object.values(n?.changes ?? {}).flat()])]; } catch { return []; }
  });
  const build = async (asked?: string) => { const { f, version } = await facts(asked); return buildStatus(f, version, o.now()); };
  return {
    read: async (version) => (await build(version)).model,
    closed: async (version) => (await build(version)).closed,
    ticket: async (key) => ticketMore((await facts()).f, key),
    needs: async () => { const { notes, asks } = (await build()).model; return { notes, asks }; },
    chainNotes,
  };
}
