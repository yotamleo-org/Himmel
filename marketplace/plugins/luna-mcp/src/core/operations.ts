import * as z from "zod";
import { canWrite, COLLECTION_NAME, WRITABLE_COLLECTION, type Principal } from "../auth.js";
import { PURPOSE, type Egress, type Purpose } from "../egress.js";
import type { Outbox, View } from "../outbox.js";
import { checkSegments, decodeQmdUri, isVaultCollection, Denied, parseRelPath, type PolicyScope } from "../paths.js";
import { QmdUnavailable, verifyHits, type QmdProxy, type QmdRawHit, type RateLimiter, type SearchHit } from "../qmd-proxy.js";
import { listDir, overlayDocs, readDoc, recentDocs, sha256Of, type DocResult } from "../vault-fs.js";
import { readWatermarkMs } from "../enrichment.js";
import { SALUS } from "../indexes.js";

export interface Access {
  collection: string | null;
  corpus: string | null;
  path: string | null;
  verdict: "allow" | "deny";
  reason: string | null;
}

export interface OpOutcome {
  data: unknown;
  accesses: Access[];
}

export interface OpDeps {
  roots: ReadonlyMap<string, string>;
  egress: Egress;
  qmd: QmdProxy;
  isolated: ReadonlyMap<string, QmdProxy>;
  limiter: RateLimiter;
  env?: NodeJS.ProcessEnv;
  outbox: Outbox;
}

export class OpError extends Error {
  readonly status: number;
  readonly code: string;
  readonly access: Partial<Access>;
  readonly extra: Record<string, unknown>;
  constructor(status: number, code: string, message: string, access: Partial<Access> = {}, extra: Record<string, unknown> = {}) {
    super(message);
    this.status = status;
    this.code = code;
    this.access = access;
    this.extra = extra;
  }
}

export interface OperationDef {
  name: string;
  aliases: readonly string[];
  description: string;
  input: z.ZodObject;
  grant?: "write";
  run(deps: OpDeps, principal: Principal, args: unknown, signal?: AbortSignal, reqId?: string): Promise<OpOutcome>;
}

const MULTI_READ_CAP_BYTES = 1024 * 1024;
const RECENT_WALK_BUDGET = 50_000;
const SEARCH_OVERFETCH_CAP = 50;
const OVERLAY_LIMIT = 10;
const OVERLAY_WALK_BUDGET = 20_000;
const OVERLAY_FALLBACK_MS = 24 * 60 * 60 * 1000;
const OVERLAY_DIR = "Clippings";

export const CollectionName = z.string().regex(COLLECTION_NAME);
const PATH_HINT = "Path is relative to the collection root, e.g. 30-Resources/note.md (no leading /, no ..).";
export const DocPath = z.string().min(1).max(1024).describe(PATH_HINT);

function defineOp<S extends z.ZodObject>(def: {
  name: string;
  aliases?: readonly string[];
  description: string;
  input: S;
  run: (deps: OpDeps, principal: Principal, args: z.output<S>, signal?: AbortSignal) => Promise<OpOutcome>;
}): OperationDef {
  return {
    name: def.name,
    aliases: def.aliases ?? [],
    description: def.description,
    input: def.input,
    run: (deps, principal, args, signal) => def.run(deps, principal, args as z.output<S>, signal),
  };
}

const usableOf = (deps: OpDeps, principal: Principal): string[] => principal.allowedCollections.filter((c) => c !== SALUS || deps.isolated.has(c));
const defaultOf = (usable: readonly string[]): string | undefined => usable.find((c) => c !== SALUS) ?? usable[0];
const unique = <T>(items: readonly T[]): T[] => [...new Set(items)];
export const clip = (s: string): string => s.slice(0, 512);

function collectionOrDefault(deps: OpDeps, principal: Principal, collection: string | undefined, path: string | null): string {
  const chosen = collection ?? defaultOf(usableOf(deps, principal));
  if (chosen === undefined) throw new OpError(403, "collection_forbidden", "no collection is permitted for this key", { path, reason: "collection-not-allowed" });
  return chosen;
}

export interface Authorized {
  collection: string;
  root: string;
  corpora: string[];
  corpusLabel: string;
  scope: PolicyScope;
}

export async function authorize(deps: OpDeps, principal: Principal, collection: string, path: string | null, purpose: Purpose = PURPOSE): Promise<Authorized> {
  const shown = path === null ? null : clip(path);
  if (!usableOf(deps, principal).includes(collection)) {
    throw new OpError(403, "collection_forbidden", "collection not permitted for this key", { collection, path: shown, reason: "collection-not-allowed" });
  }
  const root = deps.roots.get(collection);
  if (root === undefined) {
    throw new OpError(403, "egress_denied", "collection is not available", { collection, path: shown, reason: `no-root:${collection}` });
  }
  const decision = await deps.egress.check(collection, principal.provider, purpose);
  if (!decision.allow) {
    throw new OpError(403, "egress_denied", "egress policy denies this collection", {
      collection,
      corpus: decision.corpora.join(",") || null,
      path: shown,
      reason: decision.reason ?? "egress-denied",
    });
  }
  const isolated = deps.isolated.has(collection);
  if (!isolated && decision.corpora.includes(SALUS)) {
    throw new OpError(403, "egress_denied", "egress policy denies this collection", { collection, corpus: decision.corpora.join(","), path: shown, reason: "salus-shared-index" });
  }
  return {
    collection,
    root,
    corpora: decision.corpora,
    corpusLabel: decision.corpora.join(","),
    scope: {
      vault: isVaultCollection(collection, decision.corpora),
      roles: principal.roles,
      allowHandoversRead: principal.allowHandoversRead,
      salusIndex: isolated && decision.corpora.every((c) => c === SALUS),
    },
  };
}

const RELATIVE_HINT = "pass a path relative to the collection root";

function forbiddenMessage(kind: string, path: string | null | undefined): string {
  switch (kind) {
    case "bad-path":
      return path?.startsWith("/")
        ? `absolute paths are not allowed; ${RELATIVE_HINT}`
        : `path is not valid; ${RELATIVE_HINT}, without .. or control characters`;
    case "bad-uri":
      return `path is not valid; ${RELATIVE_HINT}`;
    case "dot-segment":
      return "dot-folders are not readable";
    case "kernel":
    case "role-path":
      return "this folder is not readable with this key";
    default:
      return "only markdown notes are readable";
  }
}

export function deniedToOpError(e: unknown, access: Partial<Access>): OpError {
  if (!(e instanceof Denied)) throw e;
  switch (e.kind) {
    case "bad-path":
    case "bad-uri":
    case "dot-segment":
    case "kernel":
    case "role-path":
    case "not-markdown":
      return new OpError(403, "forbidden", forbiddenMessage(e.kind, access.path), { ...access, reason: e.kind });
    case "template-owned":
      return new OpError(403, "forbidden", "this file belongs to the vault's template: ask the owner or a local session", { ...access, reason: e.kind });
    case "not-a-folder":
      return new OpError(403, "forbidden", "a part of the path is not a folder", { ...access, reason: e.kind });
    case "new-top-folder":
      return new OpError(403, "forbidden", "a new top folder is not allowed", { ...access, reason: e.kind });
    case "too-large":
      return new OpError(413, "too_large", "document exceeds the read cap", { ...access, reason: e.kind });
    default:
      return new OpError(404, "not_found", "no such document", { ...access, reason: e.kind });
  }
}

const allow = (a: Authorized, path: string | null): Access => ({ collection: a.collection, corpus: a.corpusLabel, path, verdict: "allow", reason: null });

const ownView = async (deps: OpDeps, principal: Principal, collection: string): Promise<View | undefined> =>
  collection === WRITABLE_COLLECTION && canWrite(principal, collection) ? deps.outbox.view(principal.keyId) : undefined;

async function readWithOwn(deps: OpDeps, principal: Principal, az: Authorized, rawPath: string): Promise<DocResult> {
  const own = await ownView(deps, principal, az.collection);
  if (own) {
    const segments = parseRelPath(rawPath);
    checkSegments(segments, az.scope);
    const path = segments.join("/");
    const note = own.notes.get(path);
    if (note) {
      return { collection: az.collection, path, content: note.text, sha256: sha256Of(note.text), size: Buffer.byteLength(note.text), mtime: note.at, state: note.state };
    }
    if (own.gone.has(path)) throw new Denied("not-found");
  }
  return readDoc(az.root, az.collection, rawPath, az.scope);
}

const listCollections = defineOp({
  name: "list_collections",
  description: "List the collections this key may search and read. Other collections are never revealed.",
  input: z.object({}),
  run: async (deps, principal) => {
    const collections = usableOf(deps, principal);
    return {
      data: { collections, default: defaultOf(collections) ?? null },
      accesses: [{ collection: collections.join(",") || null, corpus: null, path: null, verdict: "allow", reason: null }],
    };
  },
});

interface AuthorizedSearch {
  effective: Authorized[];
  skipped: string[];
  names: string[];
  denyAccess: { collection: string; corpus: string };
}

async function authorizeSearchCollections(deps: OpDeps, principal: Principal, requestedCollections: string[] | undefined): Promise<AuthorizedSearch> {
  const usable = usableOf(deps, principal);
  const requested = unique(requestedCollections ?? usable.filter((c) => !deps.isolated.has(c)));
  const aloneOnly = usable.find((c) => deps.isolated.has(c));
  if (requested.length === 0 && aloneOnly !== undefined) {
    throw new OpError(400, "isolated_collection", `${aloneOnly} is searched on its own: send collections: ["${aloneOnly}"]`, { collection: aloneOnly, reason: "isolated-default" });
  }
  const skipped = requested.filter((c) => !usable.includes(c));
  const effective: Authorized[] = [];
  let firstReason: string | null = null;
  for (const collection of requested.filter((c) => usable.includes(c))) {
    try {
      effective.push(await authorize(deps, principal, collection, null));
    } catch (e) {
      if (!(e instanceof OpError)) throw e;
      skipped.push(collection);
      firstReason ??= e.access.reason ?? e.code;
    }
  }
  if (effective.length === 0) {
    const none = skipped.every((c) => !usable.includes(c));
    throw new OpError(403, none ? "collection_forbidden" : "egress_denied", "no requested collection is available to this key", {
      collection: skipped.join(",") || null,
      reason: none ? "collection-not-allowed" : (firstReason ?? "egress-denied"),
    });
  }
  const names = effective.map((a) => a.collection);
  const corpus = unique(effective.flatMap((a) => a.corpora)).join(",");
  const denyAccess = { collection: names.join(","), corpus };
  const isolatedName = names.find((c) => deps.isolated.has(c));
  if (isolatedName !== undefined && names.length > 1) {
    throw new OpError(400, "isolated_collection", `${isolatedName} is searched on its own: send collections: ["${isolatedName}"]`, { ...denyAccess, reason: "isolated-mixed" });
  }
  return { effective, skipped, names, denyAccess };
}

async function collectOverlayHits(
  effective: Authorized[],
  raw: QmdRawHit[],
  hits: SearchHit[],
  sinceMs: number,
  terms: string[],
): Promise<{ overlay: SearchHit[]; overlayTruncated: boolean }> {
  const known = new Set(hits.map((h) => `${h.collection}/${h.path}`));
  for (const r of raw) {
    try {
      const { collection, segments } = decodeQmdUri(r.file);
      known.add(`${collection}/${segments.join("/")}`);
    } catch (e) {
      if (!(e instanceof Denied)) throw e;
    }
  }
  const overlay: SearchHit[] = [];
  let overlayTruncated = false;
  for (const a of effective.filter((e) => e.scope.vault)) {
    try {
      const { docs, truncated } = await overlayDocs(a.root, a.scope, sinceMs, terms, {
        limit: OVERLAY_LIMIT,
        maxVisited: OVERLAY_WALK_BUDGET,
        dir: OVERLAY_DIR,
        skip: new Set([...known].filter((k) => k.startsWith(`${a.collection}/`)).map((k) => k.slice(a.collection.length + 1))),
      });
      overlayTruncated ||= truncated;
      for (const d of docs) {
        overlay.push({ collection: a.collection, path: d.path, title: d.title, score: null, line: d.line, snippet: d.snippet, ...d.state, source: "overlay" });
      }
    } catch (e) {
      if (!(e instanceof Denied)) throw e;
    }
  }
  return { overlay, overlayTruncated };
}

const qmdSearch = defineOp({
  name: "qmd_search",
  aliases: ["luna_search"],
  description:
    "Search the indexed collections with typed sub-queries (lex = keywords, vec = meaning, hyde = a hypothetical answer). Results carry collection, path, title, score, line and a snippet taken from the file itself. Send a medical or health query only through a connector set up for medical notes, never through a general notes connector.",
  input: z.object({
    searches: z.array(z.object({ type: z.enum(["lex", "vec", "hyde"]), query: z.string().min(1).max(1000) })).min(1).max(5),
    collections: z.array(CollectionName).min(1).max(20).optional(),
    limit: z.number().int().min(1).max(25).default(10),
    minScore: z.number().min(0).max(1).optional(),
  }),
  run: async (deps, principal, args, signal) => {
    const { effective, skipped, names, denyAccess } = await authorizeSearchCollections(deps, principal, args.collections);
    if (!deps.limiter.take(principal.keyId)) {
      throw new OpError(429, "rate_limited", "search rate limit reached", { ...denyAccess, reason: "rate-limit" });
    }
    const sinceMs = (await readWatermarkMs(deps.env ?? process.env)) ?? Date.now() - OVERLAY_FALLBACK_MS;
    let raw;
    try {
      raw = await (deps.isolated.get(names[0] as string) ?? deps.qmd).search(
        { searches: args.searches, collections: names, limit: Math.min(args.limit * 2, SEARCH_OVERFETCH_CAP), minScore: args.minScore },
        signal,
      );
    } catch (e) {
      if (!(e instanceof QmdUnavailable)) throw e;
      const timeout = e.kind === "timeout";
      throw new OpError(timeout ? 504 : 503, timeout ? "qmd_timeout" : "qmd_unavailable", "search backend is unavailable", { ...denyAccess, reason: `qmd-${e.kind}` });
    }
    const terms = unique(args.searches.flatMap((s) => s.query.split(/[^\p{L}\p{N}_-]+/u))).slice(0, 12);
    const { hits } = await verifyHits(raw, {
      collections: new Map(effective.map((a) => [a.collection, { root: a.root, scope: a.scope }])),
      terms,
      limit: args.limit,
    });
    const { overlay, overlayTruncated } = await collectOverlayHits(effective, raw, hits, sinceMs, terms);
    const merged = [...overlay, ...hits].slice(0, args.limit);
    return {
      data: { collections: names, skipped, hits: merged, overlay_truncated: overlayTruncated },
      accesses: [{ ...denyAccess, path: null, verdict: "allow", reason: skipped.length > 0 ? `skipped:${skipped.join(",")}` : null }],
    };
  },
});

const readDocOp = defineOp({
  name: "read_doc",
  aliases: ["luna_read_note"],
  description: "Read one markdown note by collection and path. Returns content, sha256, size and mtime. Capped at 512 KiB. " + PATH_HINT,
  input: z.object({ collection: CollectionName.optional(), path: DocPath }),
  run: async (deps, principal, args) => {
    const collection = collectionOrDefault(deps, principal, args.collection, args.path);
    const az = await authorize(deps, principal, collection, args.path);
    try {
      const doc = await readWithOwn(deps, principal, az, args.path);
      return { data: doc, accesses: [allow(az, doc.path)] };
    } catch (e) {
      throw deniedToOpError(e, { collection, corpus: az.corpusLabel, path: clip(args.path) });
    }
  },
});

const multiRead = defineOp({
  name: "multi_read",
  description: "Read up to 10 notes in one call, 1 MiB in total. Each entry succeeds or fails on its own. " + PATH_HINT,
  input: z.object({ entries: z.array(z.object({ collection: CollectionName.optional(), path: DocPath })).min(1).max(10) }),
  run: async (deps, principal, args) => {
    let total = 0;
    const results: unknown[] = [];
    const accesses: Access[] = [];
    for (const entry of args.entries) {
      let collection: string | undefined = entry.collection;
      let az: Authorized | undefined;
      try {
        collection = collectionOrDefault(deps, principal, entry.collection, entry.path);
        az = await authorize(deps, principal, collection, entry.path);
        let doc: DocResult;
        try {
          doc = await readWithOwn(deps, principal, az, entry.path);
        } catch (e) {
          throw deniedToOpError(e, { collection, corpus: az.corpusLabel, path: clip(entry.path) });
        }
        if (total + doc.size > MULTI_READ_CAP_BYTES) {
          throw new OpError(413, "aggregate_cap", "aggregate read cap reached", { collection, corpus: az.corpusLabel, path: doc.path, reason: "aggregate-cap" });
        }
        total += doc.size;
        results.push({ ok: true, ...doc });
        accesses.push(allow(az, doc.path));
      } catch (e) {
        if (!(e instanceof OpError)) throw e;
        results.push({ ok: false, collection: collection ?? null, path: entry.path, error: { status: e.status, code: e.code, message: e.message } });
        accesses.push({
          collection: e.access.collection ?? collection ?? null,
          corpus: e.access.corpus ?? az?.corpusLabel ?? null,
          path: e.access.path ?? clip(entry.path),
          verdict: "deny",
          reason: e.access.reason ?? e.code,
        });
      }
    }
    return { data: { results }, accesses };
  },
});

const listDirOp = defineOp({
  name: "list_dir",
  description: "List one directory of a collection, paginated. Pass the returned nextCursor to continue. Dir is relative to the collection root, e.g. 30-Resources (no leading /, no ..); omit it for the root.",
  input: z.object({
    collection: CollectionName.optional(),
    dir: z.string().max(1024).optional().describe("Directory relative to the collection root, e.g. 30-Resources (no leading /, no ..)."),
    cursor: z.string().regex(/^[A-Za-z0-9_-]{1,512}$/).optional(),
    limit: z.number().int().min(1).max(100).default(50),
  }),
  run: async (deps, principal, args) => {
    const collection = collectionOrDefault(deps, principal, args.collection, args.dir ?? "");
    const az = await authorize(deps, principal, collection, args.dir ?? "");
    try {
      const page = await listDir(az.root, args.dir, az.scope, { cursor: args.cursor, limit: args.limit }, undefined, await ownView(deps, principal, collection));
      return { data: { collection, ...page }, accesses: [allow(az, page.dir)] };
    } catch (e) {
      throw deniedToOpError(e, { collection, corpus: az.corpusLabel, path: clip(args.dir ?? "") });
    }
  },
});

const recentDocsOp = defineOp({
  name: "recent_docs",
  description: "List the most recently modified markdown notes of a collection, newest first. Returned paths are relative to the collection root; pass them unchanged to read_doc (no leading /, no ..).",
  input: z.object({ collection: CollectionName.optional(), limit: z.number().int().min(1).max(50).default(20) }),
  run: async (deps, principal, args) => {
    const collection = collectionOrDefault(deps, principal, args.collection, null);
    const az = await authorize(deps, principal, collection, null);
    try {
      const out = await recentDocs(az.root, az.scope, args.limit, RECENT_WALK_BUDGET);
      return { data: { collection, ...out }, accesses: [allow(az, null)] };
    } catch (e) {
      throw deniedToOpError(e, { collection, corpus: az.corpusLabel });
    }
  },
});

export const OPERATIONS: readonly OperationDef[] = [listCollections, qmdSearch, readDocOp, multiRead, listDirOp, recentDocsOp];

export function findOperation(name: string): OperationDef | undefined {
  return OPERATIONS.find((op) => op.name === name || op.aliases.includes(name));
}
