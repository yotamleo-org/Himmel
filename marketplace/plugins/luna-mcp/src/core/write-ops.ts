import { randomUUID } from "node:crypto";
import { lstat } from "node:fs/promises";
import { join } from "node:path";
import * as z from "zod";
import type { Audit } from "../audit.js";
import { WRITABLE_COLLECTION, type Principal } from "../auth.js";
import { WRITE_PURPOSE } from "../egress.js";
import { appendText, applyEdits, EditError, replaceSection, setFrontmatter, stamp, toLf } from "../note-edit.js";
import { AGENT, type Outbox, type WriteRequest } from "../outbox.js";
import { Denied, frontmatterVerdict, parseRelPath, READ_CAP_BYTES, readVerified, SCAN_BYTES } from "../paths.js";
import type { RateLimiter } from "../qmd-proxy.js";
import { sha256Of } from "../vault-fs.js";
import { checkWritePath, findCaseVariant, foldName, newControlCharacters, ScanUnavailable, type SecretScan } from "../write-policy.js";
import { authorize, clip, CollectionName, deniedToOpError, DocPath, OpError, type Access, type Authorized, type OpDeps, type OperationDef } from "./operations.js";

export const WRITES_PER_MINUTE = 30;
const MAX_INPUT_BYTES = 200 * 1024;
const LIST_WINDOW_MS = 7 * 24 * 60 * 60 * 1000;

export interface WriteDeps extends OpDeps {
  audit: Audit;
  outbox: Outbox;
  scan: SecretScan;
  writeLimiter: RateLimiter;
  now: () => number;
}

interface Target {
  path: string;
  segments: string[];
}

interface Current {
  text: string;
  after: string | null;
}

interface Built {
  action: WriteRequest["action"];
  path: string;
  from: string | null;
  base: string | null;
  text: string;
  after: string | null;
}

interface Write {
  az: Authorized;
  target(raw: string): Promise<Target>;
  no(status: number, code: string, message: string, reason?: string, extra?: Record<string, unknown>): OpError;
}

const queues = new WeakMap<Outbox, Promise<unknown>>();

function oneAtATime<T>(outbox: Outbox, work: () => Promise<T>): Promise<T> {
  const run = (queues.get(outbox) ?? Promise.resolve()).then(work);
  queues.set(outbox, run.catch(() => undefined));
  return run;
}

const Agent = z.string().regex(AGENT).optional().describe("Which assistant you are, e.g. Sebas. Recorded as your claim.");
const Sha = z.string().regex(/^[0-9a-f]{64}$/).describe("sha256 of the note as you last read it.");
const Heading = z.string().min(1).max(500).describe("The full heading line, e.g. ## Tasks. Only a # heading can be named. It must occur exactly once outside code fences.");
const Frontmatter = z.record(z.string(), z.unknown());
const common = { collection: CollectionName.optional().describe("Only luna can be written."), agent: Agent };
const note = { ...common, path: DocPath, expectedSha256: Sha };

async function statOrNull(file: string): Promise<boolean> {
  try {
    await lstat(file);
    return true;
  } catch (e) {
    const code = (e as NodeJS.ErrnoException).code ?? "";
    if (code === "ENOENT" || code === "ENOTDIR") return false;
    throw e;
  }
}

function clashes(segments: readonly string[], other: string): boolean {
  const theirs = other.split("/");
  const shared = Math.min(segments.length, theirs.length);
  for (let i = 0; i < shared; i++) {
    if (segments[i] !== theirs[i]) return foldName(segments[i] as string) === foldName(theirs[i] as string);
  }
  return true;
}

async function current(deps: WriteDeps, principal: Principal, write: Write, target: Target): Promise<Current | null> {
  const own = await deps.outbox.current(principal.keyId, target.path);
  if (own === "absent") return null;
  if (own !== null) return { text: own.text, after: own.id };
  let file;
  try {
    file = await readVerified(write.az.root, target.segments, write.az.scope, "whole");
  } catch (e) {
    if (e instanceof Denied && e.kind === "not-found") return null;
    throw deniedToOpError(e, { collection: write.az.collection, corpus: write.az.corpusLabel, path: clip(target.path) });
  }
  if (sha256Of(file.text) !== file.sha256) throw write.no(422, "bad_text", "the note is not valid UTF-8");
  return { text: file.text, after: null };
}

async function expected(deps: WriteDeps, principal: Principal, write: Write, target: Target, sha256: string): Promise<Current> {
  const found = await current(deps, principal, write, target);
  if (!found) throw write.no(404, "not_found", "no such document");
  const currentSha256 = sha256Of(found.text);
  if (currentSha256 !== sha256) {
    throw write.no(409, "stale", "the note has changed: read it and write again", "stale", { currentSha256, currentSize: Buffer.byteLength(found.text) });
  }
  return found;
}

async function freeTarget(deps: WriteDeps, principal: Principal, write: Write, target: Target): Promise<string | null> {
  const { notes, gone } = await deps.outbox.view(principal.keyId);
  const movedBy = gone.get(target.path) ?? null;
  const taken =
    [...notes.keys()].some((path) => clashes(target.segments, path)) ||
    (movedBy === null && (await statOrNull(join(write.az.root, ...target.segments)))) ||
    (await findCaseVariant(write.az.root, target.segments)) !== null;
  if (taken) throw write.no(409, "exists", "a note or folder of this name exists, also counting other case", "exists");
  return movedBy;
}

async function submit(deps: WriteDeps, principal: Principal, write: Write, built: Built, agent: string | undefined, tool: string, reqId: string): Promise<Record<string, unknown>> {
  const result = stamp(built.text, {
    provider: principal.provider,
    principal: principal.principal,
    keyId: principal.keyId,
    at: new Date(deps.now()).toISOString(),
    ...(agent === undefined ? {} : { agent }),
  });
  const before = built.base ?? "";
  if (/\p{Cs}/u.test(result) || newControlCharacters(before, result)) throw write.no(400, "bad_text", "control characters other than tab and line feed are not allowed");
  const verdict = frontmatterVerdict(Buffer.from(result).subarray(0, SCAN_BYTES).toString("utf8"));
  if (verdict === "salus") throw write.no(403, "forbidden", "medical notes cannot be written here", "salus");
  if (verdict === "unreadable") throw write.no(422, "bad_frontmatter", "the frontmatter cannot be read", "frontmatter");
  if (Buffer.byteLength(result) > READ_CAP_BYTES) throw write.no(413, "too_large", "the note would exceed 512 KiB");
  let findings: string[];
  try {
    findings = await deps.scan.newFindings(before, result);
  } catch (e) {
    if (!(e instanceof ScanUnavailable)) throw e;
    throw write.no(503, "scan_unavailable", "the secret scan is unavailable");
  }
  if (findings.length > 0) throw write.no(422, "secret_found", `the text holds what looks like a secret (${[...new Set(findings)].join(", ")})`);

  const id = randomUUID();
  const sha256 = sha256Of(result);
  const request = { id, keyId: principal.keyId, agent: agent ?? null, action: built.action, path: built.path, from: built.from, base: built.base, result, after: built.after };
  if (!(await deps.outbox.hasRoom(request))) throw write.no(507, "outbox_full", "too many writes are waiting to be landed: try again later");
  try {
    await deps.audit.write({
      reqId,
      principal: principal.principal,
      keyId: principal.keyId,
      role: principal.roles.join(","),
      collection: write.az.collection,
      corpus: write.az.corpusLabel,
      provider: principal.provider,
      purpose: WRITE_PURPOSE,
      path: built.from ?? built.path,
      tool,
      verdict: "allow",
      reason: null,
      beforeSha256: built.base === null ? null : sha256Of(built.base),
      afterSha256: sha256,
      toPath: built.from === null ? null : built.path,
      agentClaimed: agent ?? null,
    });
  } catch {
    throw write.no(503, "audit_unavailable", "the audit log is unavailable");
  }
  await deps.outbox.put(request);
  return { path: built.path, sha256, requestId: id, state: "waiting" };
}

const luna = (deps: OpDeps, principal: Principal, path: string | null): Promise<Authorized> => authorize(deps, principal, WRITABLE_COLLECTION, path, WRITE_PURPOSE);

function editError(e: unknown, write: Write): unknown {
  if (!(e instanceof EditError)) return e;
  switch (e.kind) {
    case "no-match":
      return write.no(422, "no_match", "the text or heading was not found");
    case "many-matches":
      return write.no(422, "many_matches", `the text or heading occurs ${e.count} times, it must occur once`);
    case "bad-frontmatter":
      return write.no(422, "bad_frontmatter", "the frontmatter cannot be edited safely", "frontmatter");
    default:
      return write.no(400, "bad_text", "the text cannot be used");
  }
}

interface Common {
  collection?: string | undefined;
  agent?: string | undefined;
}

function defineWrite<S extends z.ZodObject>(def: {
  name: string;
  description: string;
  input: S;
  paths(args: z.output<S>): string[];
  texts(args: z.output<S>): (string | undefined)[];
  build(deps: WriteDeps, principal: Principal, write: Write, args: z.output<S>): Promise<Built>;
}): OperationDef {
  return {
    name: def.name,
    aliases: [],
    description: `${def.description} The write waits to be landed; this key reads it back at once. Never write medical or health content: these notes are not for it.`,
    input: def.input,
    grant: "write",
    run: async (opDeps, principal, rawArgs, _signal, reqId) => {
      const deps = opDeps as WriteDeps;
      const args = rawArgs as z.output<S> & Common;
      const paths = def.paths(args);
      const shown: Partial<Access> = { collection: args.collection ?? WRITABLE_COLLECTION, path: clip(paths[0] ?? "") };
      if (!deps.writeLimiter.take(principal.keyId)) throw new OpError(429, "rate_limited", "write rate limit reached", { ...shown, reason: "rate-limit" });
      if (shown.collection !== WRITABLE_COLLECTION) throw new OpError(403, "write_forbidden", "only luna can be written", { ...shown, reason: "write-collection" });
      const az = await luna(deps, principal, paths[0] ?? null);
      const access = { ...shown, corpus: az.corpusLabel };
      const write: Write = {
        az,
        no: (status, code, message, reason = code, extra = {}) => new OpError(status, code, message, { ...access, reason }, extra),
        target: async (raw) => {
          try {
            const segments = parseRelPath(raw);
            await checkWritePath(az.root, segments, az.scope);
            return { path: segments.join("/"), segments };
          } catch (e) {
            throw deniedToOpError(e, { ...access, path: clip(raw) });
          }
        },
      };
      for (const path of paths) await write.target(path);
      const size = def.texts(args).reduce((sum, t) => sum + Buffer.byteLength(t ?? ""), 0);
      if (size > MAX_INPUT_BYTES) throw write.no(413, "too_large", "more than 200 KiB of text in one call");
      const data = await oneAtATime(deps.outbox, async () => {
        try {
          const built = await def.build(deps, principal, write, args);
          return await submit(deps, principal, write, built, args.agent, def.name, reqId ?? "");
        } catch (e) {
          throw editError(e, write);
        }
      });
      const [from, to] = paths as [string, string?];
      const renamed = to !== undefined && from.split("/").pop() !== to.split("/").pop();
      return { data: renamed ? { ...data, linksNotRewritten: true } : data, accesses: [] };
    },
  };
}

function changeOp<S extends z.ZodObject>(def: {
  name: string;
  description: string;
  input: S;
  texts(args: z.output<S>): (string | undefined)[];
  apply(text: string, args: z.output<S>): string;
}): OperationDef {
  return defineWrite({
    name: def.name,
    description: def.description,
    input: def.input,
    texts: def.texts,
    paths: (args) => [(args as { path: string }).path],
    build: async (deps, principal, write, args) => {
      const { path: raw, expectedSha256 } = args as { path: string; expectedSha256: string };
      const target = await write.target(raw);
      const found = await expected(deps, principal, write, target, expectedSha256);
      return { action: "change", path: target.path, from: null, base: found.text, text: def.apply(toLf(found.text), args), after: found.after };
    },
  });
}

const createNote = defineWrite({
  name: "create_note",
  description: "Create a new markdown note in luna. It never overwrites; missing folders are made, but not a new top folder. Do not update index.md and log.md: those wait for a yes.",
  input: z.object({ ...common, path: DocPath, content: z.string(), frontmatter: Frontmatter.optional() }),
  paths: (args) => [args.path],
  texts: (args) => [args.content, args.frontmatter && JSON.stringify(args.frontmatter)],
  build: async (deps, principal, write, args) => {
    const target = await write.target(args.path);
    const after = await freeTarget(deps, principal, write, target);
    const content = toLf(args.content);
    return { action: "create", path: target.path, from: null, base: null, text: args.frontmatter ? setFrontmatter(content, args.frontmatter, []) : content, after };
  },
});

const replaceNote = changeOp({
  name: "replace_note",
  description: "Replace the whole text of a luna note.",
  input: z.object({ ...note, content: z.string() }),
  texts: (args) => [args.content],
  apply: (_text, args) => toLf(args.content),
});

const editNote = changeOp({
  name: "edit_note",
  description: "Replace parts of a luna note. Each oldText must occur exactly once; all edits are made or none.",
  input: z.object({ ...note, edits: z.array(z.object({ oldText: z.string().min(1), newText: z.string() })).min(1).max(20) }),
  texts: (args) => args.edits.flatMap((e) => [e.oldText, e.newText]),
  apply: (text, args) => applyEdits(text, args.edits.map((e) => ({ oldText: toLf(e.oldText), newText: toLf(e.newText) }))),
});

const replaceSectionOp = changeOp({
  name: "replace_section",
  description: "Replace the body of one section of a luna note, up to the next heading of the same or a higher level.",
  input: z.object({ ...note, heading: Heading, content: z.string() }),
  texts: (args) => [args.heading, args.content],
  apply: (text, args) => replaceSection(text, args.heading, toLf(args.content)),
});

const appendNote = changeOp({
  name: "append_note",
  description: "Append text to a luna note, at its end or at the end of the section under a heading.",
  input: z.object({ ...note, content: z.string().min(1), heading: Heading.optional() }),
  texts: (args) => [args.heading, args.content],
  apply: (text, args) => appendText(text, toLf(args.content), args.heading),
});

const setFrontmatterOp = changeOp({
  name: "set_frontmatter",
  description: "Set and remove frontmatter keys of a luna note.",
  input: z.object({ ...note, set: Frontmatter.optional(), remove: z.array(z.string().min(1).max(200)).max(50).optional() }),
  texts: (args) => [args.set && JSON.stringify(args.set), ...(args.remove ?? [])],
  apply: (text, args) => setFrontmatter(text, args.set ?? {}, args.remove ?? []),
});

const moveNote = defineWrite({
  name: "move_note",
  description: "Move or rename a luna note. It never overwrites, and links to the note are not rewritten.",
  input: z.object({ ...common, from: DocPath, to: DocPath, expectedSha256: Sha }),
  paths: (args) => [args.from, args.to],
  texts: () => [],
  build: async (deps, principal, write, args) => {
    const from = await write.target(args.from);
    const to = await write.target(args.to);
    const found = await expected(deps, principal, write, from, args.expectedSha256);
    const movedBy = await freeTarget(deps, principal, write, to);
    return { action: "move", path: to.path, from: from.path, base: found.text, text: toLf(found.text), after: found.after ?? movedBy };
  },
});

const listWrites: OperationDef = {
  name: "list_writes",
  aliases: [],
  description: "List this key's writes of the last 7 days and every held one, with state (waiting, held, landed, conflict, refused, rejected) and reason.",
  input: z.object({}),
  grant: "write",
  run: async (opDeps, principal) => {
    const deps = opDeps as WriteDeps;
    const az = await luna(deps, principal, null);
    const since = deps.now() - LIST_WINDOW_MS;
    const writes = (await deps.outbox.states(principal.keyId))
      .filter((r) => r.state === "held" || Date.parse(r.at) >= since)
      .map((r) => ({ requestId: r.id, path: r.path, from: r.from, state: r.state, reason: r.reason, at: r.at }));
    return { data: { writes }, accesses: [{ collection: az.collection, corpus: az.corpusLabel, path: null, verdict: "allow", reason: null }] };
  },
};

export const WRITE_OPERATIONS: readonly OperationDef[] = [createNote, replaceNote, editNote, replaceSectionOp, appendNote, setFrontmatterOp, moveNote, listWrites];
