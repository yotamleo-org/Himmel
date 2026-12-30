import { execFile } from "node:child_process";
import { mkdir, mkdtemp, realpath, rm, writeFile } from "node:fs/promises";
import { join, resolve } from "node:path";
import { decodeUtf8, toLf } from "../note-edit.js";
import type { WriteRequest, WriteState } from "../outbox.js";
import { foldName } from "../write-policy.js";
import type { Blobs, Landed } from "./record.js";

export const LANDING_REF = "refs/heads/landing";
const TRAILER = "Luna-Write";
const GIT_BUFFER_BYTES = 64 * 1024 * 1024;
const COMMITTER = { GIT_COMMITTER_NAME: "luna-land", GIT_COMMITTER_EMAIL: "luna-land@localhost" };
const AUTHOR_EMAIL = "luna-mcp@localhost";

export class LandFault extends Error {}

export interface GitResult {
  code: number;
  out: string;
}

export function gitEnv(extra: NodeJS.ProcessEnv = {}): NodeJS.ProcessEnv {
  const clean = Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith("GIT_")));
  return { ...clean, GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1", ...COMMITTER, ...extra };
}

interface RunOptions {
  input?: string;
  env?: NodeJS.ProcessEnv;
}

export function git(args: readonly string[], options: RunOptions = {}): Promise<GitResult> {
  return new Promise((done, fail) => {
    const child = execFile("git", [...args], { env: gitEnv(options.env), maxBuffer: GIT_BUFFER_BYTES, encoding: "utf8" }, (error, stdout) => {
      if (error === null) done({ code: 0, out: stdout });
      else if (typeof error.code === "number") done({ code: error.code, out: stdout });
      else fail(new LandFault("git did not run"));
    });
    child.stdin?.on("error", () => undefined);
    child.stdin?.end(options.input ?? "");
  });
}

async function must(args: readonly string[], options: RunOptions = {}): Promise<string> {
  const result = await git(args, options);
  if (result.code !== 0) throw new LandFault(`git ${args.find((a) => !a.startsWith("-") && !a.startsWith("/")) ?? ""} failed`);
  return result.out;
}

function blobBytes(repo: string, sha: string): Promise<Buffer> {
  return new Promise((done, fail) => {
    execFile("git", ["-C", repo, "cat-file", "blob", sha], { env: gitEnv(), maxBuffer: GIT_BUFFER_BYTES, encoding: "buffer" }, (error, stdout) => {
      if (error === null) done(stdout);
      else fail(new LandFault("git cat-file failed"));
    });
  });
}

export interface LandRepo {
  dir: string;
  path: string;
  vault: string;
  main(): Promise<string>;
}

export async function openLandRepo(dir: string, vault: string): Promise<LandRepo> {
  const path = join(dir, "repo.git");
  await mkdir(dir, { recursive: true, mode: 0o700 });
  await rm(join(path, "config.lock"), { force: true });
  await must(["init", "-q", "--bare", "--initial-branch=main", path]);
  await must(["-C", path, "config", "core.hooksPath", "/dev/null"]);
  await must(["-C", path, "config", "commit.gpgsign", "false"]);
  const common = resolve(vault, (await must(["-C", vault, "rev-parse", "--git-common-dir"])).trim());
  await writeFile(join(path, "objects", "info", "alternates"), `${await realpath(join(common, "objects"))}\n`);
  return {
    dir,
    path,
    vault,
    main: async () => (await must(["-C", vault, "rev-parse", "--verify", "refs/heads/main^{commit}"])).trim(),
  };
}

interface Entry {
  mode: string;
  sha: string;
}

type Kind = "file" | "dir" | "other" | "none";

class Tree {
  readonly overlay = new Map<string, string | null>();
  readonly #listed = new Map<string, Map<string, Entry>>();
  readonly #repo: LandRepo;
  readonly #base: string;
  constructor(repo: LandRepo, base: string) {
    this.#repo = repo;
    this.#base = base;
  }

  async #entries(dir: string): Promise<Map<string, Entry>> {
    let found = this.#listed.get(dir);
    if (found) return found;
    found = new Map();
    const under = dir === "" ? "" : `${dir}/`;
    const out = await must(["--literal-pathspecs", "-C", this.#repo.path, "ls-tree", "-z", this.#base, ...(under === "" ? [] : ["--", under])]);
    for (const line of out.split("\0").filter(Boolean)) {
      const tab = line.indexOf("\t");
      const [mode, , sha] = line.slice(0, tab).split(" ") as [string, string, string];
      found.set(line.slice(tab + 1 + under.length), { mode, sha });
    }
    this.#listed.set(dir, found);
    return found;
  }

  async kind(segments: readonly string[]): Promise<Kind> {
    const path = segments.join("/");
    const over = this.overlay.get(path);
    if (over !== undefined) return over === null ? "none" : "file";
    if ([...this.overlay].some(([p, text]) => text !== null && p.startsWith(`${path}/`))) return "dir";
    const entry = (await this.#entries(segments.slice(0, -1).join("/"))).get(segments[segments.length - 1] as string);
    if (!entry) return "none";
    if (entry.mode === "040000") return "dir";
    return entry.mode === "100644" ? "file" : "other";
  }

  async names(prefix: readonly string[]): Promise<Set<string>> {
    const dir = prefix.join("/");
    const found = new Set((await this.#entries(dir)).keys());
    const under = dir === "" ? "" : `${dir}/`;
    for (const [path, text] of this.overlay) {
      if (!path.startsWith(under)) continue;
      const [name, ...rest] = path.slice(under.length).split("/") as [string, ...string[]];
      if (text !== null) found.add(name);
      else if (rest.length === 0) found.delete(name);
    }
    return found;
  }

  async text(segments: readonly string[]): Promise<string | null> {
    const over = this.overlay.get(segments.join("/"));
    if (typeof over === "string") return over;
    const entry = (await this.#entries(segments.slice(0, -1).join("/"))).get(segments[segments.length - 1] as string) as Entry;
    const bytes = await blobBytes(this.#repo.path, entry.sha);
    try {
      return decodeUtf8(bytes);
    } catch {
      return null;
    }
  }
}

export interface Item {
  request: WriteRequest;
  mode: "go" | "approved" | "wait" | "held";
  reason: string | null;
}

export type Judge = (item: Item, before: string | null, after: string) => Promise<{ state: "held" | "refused"; reason: string } | null>;

export interface Landing {
  commit: string | null;
  base: string;
  placed: Landed[];
  ended: Map<string, { state: WriteState; reason: string }>;
  waits: Map<string, string>;
  blobs: Blobs;
}

type Applied = { ok: true; before: string | null; after: string } | { ok: false; state: "conflict" | "refused"; reason: string };

const conflict = (reason: string): Applied => ({ ok: false, state: "conflict", reason });
const notAFolder: Applied = { ok: false, state: "refused", reason: "a part of the path is not a folder" };

async function fileAt(tree: Tree, path: string): Promise<{ ok: true; text: string } | Applied> {
  const segments = path.split("/");
  for (let i = 1; i < segments.length; i++) {
    const kind = await tree.kind(segments.slice(0, i));
    if (kind === "file" || kind === "other") return notAFolder;
  }
  const kind = await tree.kind(segments);
  if (kind === "other") return { ok: false, state: "refused", reason: "the path is not a plain note" };
  if (kind !== "file") return conflict("the note is gone from the vault");
  const text = await tree.text(segments);
  return text === null ? conflict("the note in the vault is not valid text") : { ok: true, text };
}

async function blocked(tree: Tree, path: string): Promise<Applied | null> {
  const segments = path.split("/");
  for (let i = 0; i < segments.length; i++) {
    const prefix = segments.slice(0, i);
    const names = await tree.names(prefix);
    const name = segments[i] as string;
    if (!names.has(name)) {
      if ([...names].some((n) => foldName(n) === foldName(name))) return conflict("a name that differs only in case exists");
      return null;
    }
    const kind = await tree.kind([...prefix, name]);
    if (i === segments.length - 1) return kind === "none" ? null : conflict("the target already exists");
    if (kind === "file" || kind === "other") return notAFolder;
    if (kind === "none") return null;
  }
  return null;
}

async function merge(repo: LandRepo, scratch: string, base: string, cur: string, result: string): Promise<string | null> {
  const files = ["cur", "base", "result"].map((n) => join(scratch, n));
  const texts = [cur, base, result];
  for (let i = 0; i < files.length; i++) await writeFile(files[i] as string, texts[i] as string);
  const merged = await git(["--git-dir", repo.path, "merge-file", "-p", ...files]);
  if (merged.code === 0) return merged.out;
  if (merged.code > 0 && merged.code < 128) return null;
  throw new LandFault("git merge-file failed");
}

async function apply(repo: LandRepo, tree: Tree, scratch: string, r: WriteRequest): Promise<Applied> {
  if (r.action === "create") return (await blocked(tree, r.path)) ?? { ok: true, before: null, after: r.result };
  const source = await fileAt(tree, r.from ?? r.path);
  if (!("text" in source)) return source;
  const cur = toLf(source.text);
  const base = toLf(r.base ?? "");
  if (r.action === "move") {
    if (cur !== base) return conflict("the note changed in the vault");
    return (await blocked(tree, r.path)) ?? { ok: true, before: source.text, after: r.result };
  }
  if (cur === base) return { ok: true, before: source.text, after: r.result };
  const after = await merge(repo, scratch, base, cur, r.result);
  return after === null ? conflict("the note changed in the vault") : { ok: true, before: source.text, after };
}

const authorOf = (agent: string | null): string => (agent === null ? "Grok via luna-mcp" : `Grok (${agent}) via luna-mcp`);

async function commitAll(repo: LandRepo, scratch: string, base: string, placed: readonly { request: WriteRequest; after: string }[]): Promise<string> {
  const env = { GIT_INDEX_FILE: join(scratch, "index") };
  const run = (args: string[], input?: string, more: NodeJS.ProcessEnv = {}): Promise<string> => must(["-C", repo.path, ...args], { env: { ...env, ...more }, ...(input === undefined ? {} : { input }) });
  await run(["read-tree", base]);
  let tip = base;
  for (const { request, after } of placed) {
    const blob = (await run(["hash-object", "-w", "--stdin"], after)).trim();
    const gone = request.from === null ? "" : `0 ${"0".repeat(blob.length)}\t${request.from}\0`;
    await run(["update-index", "-z", "--index-info"], `${gone}100644 ${blob}\t${request.path}\0`);
    const tree = (await run(["write-tree"])).trim();
    const message = `luna-mcp: ${request.action} a note\n\n${TRAILER}: ${request.id}\nLuna-Key: ${request.keyId}\n`;
    tip = (await run(["commit-tree", tree, "-p", tip, "-F", "-"], message, { GIT_AUTHOR_NAME: authorOf(request.agent), GIT_AUTHOR_EMAIL: AUTHOR_EMAIL })).trim();
  }
  const tree = (await run(["rev-parse", `${tip}^{tree}`])).trim();
  const merged = (await run(["commit-tree", tree, "-p", base, "-p", tip, "-F", "-"], `land: ${placed.length} notes from Grok\n`, { GIT_AUTHOR_NAME: authorOf(null), GIT_AUTHOR_EMAIL: AUTHOR_EMAIL })).trim();
  await run(["update-ref", LANDING_REF, merged]);
  return merged;
}

interface Block {
  id: string;
  held: boolean;
  approved: boolean;
}

const pathsOf = (r: WriteRequest): string[] => (r.from === null ? [r.path] : [r.path, r.from]);

const DEAD: ReadonlySet<WriteState> = new Set(["conflict", "refused", "rejected"]);

export async function buildLanding(repo: LandRepo, queue: readonly Item[], states: ReadonlyMap<string, WriteState>, newJudge: () => Judge, pinned?: string): Promise<Landing> {
  const base = pinned ?? (await repo.main());
  const tree = new Tree(repo, base);
  const judge = newJudge();
  const landing: Landing = { commit: null, base, placed: [], ended: new Map(), waits: new Map(), blobs: {} };
  const dead = new Set([...states].filter(([, state]) => DEAD.has(state)).map(([id]) => id));
  const blocks = new Map<string, Block[]>();
  const placed: { request: WriteRequest; after: string }[] = [];
  const block = (r: WriteRequest, held: boolean, approved = false): void => {
    for (const path of pathsOf(r)) blocks.set(foldName(path), [...(blocks.get(foldName(path)) ?? []), { id: r.id, held, approved }]);
  };
  const end = (r: WriteRequest, state: WriteState, reason: string): void => {
    landing.ended.set(r.id, { state, reason });
    if (DEAD.has(state)) dead.add(r.id);
    else block(r, true);
  };
  const scratch = await mkdtemp(join(repo.dir, "build-"));
  try {
    for (const item of queue) {
      const r = item.request;
      if (r.after !== null && dead.has(r.after)) {
        end(r, "conflict", "built on a write that did not land");
        continue;
      }
      const inTheWay = pathsOf(r)
        .flatMap((path) => blocks.get(foldName(path)) ?? [])
        .filter((b) => !(b.approved && item.mode === "approved"));
      const first = inTheWay.find((b) => b.held) ?? inTheWay[0];
      if (first) {
        if (first.held && item.mode !== "approved") {
          end(r, "held", `follows ${first.id}`);
        } else {
          landing.waits.set(r.id, `waits for ${first.id}`);
          block(r, first.held);
        }
        continue;
      }
      if (item.mode === "wait" || item.mode === "held") {
        if (item.mode === "wait") landing.waits.set(r.id, item.reason ?? "waits for the next run");
        block(r, states.get(r.id) === "held");
        continue;
      }
      const applied = await apply(repo, tree, scratch, r);
      if (!applied.ok) {
        end(r, applied.state, applied.reason);
        continue;
      }
      const verdict = await judge(item, applied.before, applied.after);
      if (verdict) {
        end(r, verdict.state, verdict.reason);
        continue;
      }
      if (r.from !== null) {
        tree.overlay.set(r.from, null);
        landing.blobs[r.from] = null;
      }
      tree.overlay.set(r.path, applied.after);
      landing.blobs[r.path] = applied.after;
      placed.push({ request: r, after: applied.after });
      landing.placed.push({ requestId: r.id, at: Date.parse(r.at), path: r.path, from: r.from, before: applied.before, after: applied.after, yes: item.mode === "approved" });
      if (item.mode === "approved") block(r, false, true);
    }
    if (placed.length > 0) landing.commit = await commitAll(repo, scratch, base, placed);
  } finally {
    await rm(scratch, { recursive: true, force: true });
  }
  return landing;
}

export async function checkLanding(repo: LandRepo, landing: Landing, requests: readonly WriteRequest[]): Promise<string[]> {
  if (landing.commit === null) return [];
  const out = await must(["-C", repo.path, "diff-tree", "-r", "-z", "--no-renames", landing.base, landing.commit]);
  const fields = out.split("\0").filter(Boolean);
  const failed = new Set<string>();
  for (let i = 0; i + 1 < fields.length; i += 2) {
    const [, newMode, , , status] = (fields[i] as string).split(" ") as [string, string, string, string, string];
    const path = fields[i + 1] as string;
    const claiming = requests.filter((r) => r.path === path || r.from === path);
    const plain = /\.md$/i.test(path) && (status === "D" ? claiming.some((r) => r.from === path) : newMode === "100644");
    if (claiming.length === 0) throw new LandFault("the landing changes a path that no request names");
    if (!plain) for (const r of claiming) failed.add(r.id);
  }
  return [...failed];
}

export async function landedIds(repo: LandRepo): Promise<Set<string>> {
  const out = await must(["-C", repo.path, "log", `--grep=^${TRAILER}: `, `--format=%(trailers:key=${TRAILER},valueonly)`, await repo.main()]);
  return new Set(out.split("\n").filter(Boolean));
}
