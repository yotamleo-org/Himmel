#!/usr/bin/env node
import { randomUUID } from "node:crypto";
import { realpathSync } from "node:fs";
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import type { AddressInfo } from "node:net";
import { fileURLToPath } from "node:url";
import { createMcpHandler, McpServer, type AuthInfo } from "@modelcontextprotocol/server";
import manifest from "../.claude-plugin/plugin.json" with { type: "json" };
import { createAudit, defaultAuditFile, type Audit, type AuditInput } from "./audit.js";
import { bearerGate, canWrite, checkHostAndOrigin, defaultKeysFile, KeyStore, principalFrom, WRITABLE_COLLECTION, type AuthTrace, type Principal } from "./auth.js";
import { dispatch, fail, type DispatchResult } from "./core/dispatch.js";
import { OPERATIONS } from "./core/operations.js";
import { WRITE_OPERATIONS, WRITES_PER_MINUTE } from "./core/write-ops.js";
import { createOutbox, type Outbox } from "./outbox.js";
import { createSecretScan, type SecretScan } from "./write-policy.js";
import { createEgress, PURPOSE, type Egress } from "./egress.js";
import { createQmdProxy, RateLimiter, type QmdProxy } from "./qmd-proxy.js";
import { isolatedCollections, loadNamedIndexes } from "./indexes.js";
import { loadRoots } from "./vault-fs.js";
import { join } from "node:path";
import { homedir } from "node:os";

export interface AppDeps {
  publicUrl: URL;
  keys: KeyStore;
  audit: Audit;
  egress: Egress;
  qmd: QmdProxy;
  isolated?: ReadonlyMap<string, QmdProxy>;
  roots: ReadonlyMap<string, string>;
  limiter: RateLimiter;
  newReqId: () => string;
  version: string;
  outbox: Outbox;
  scan: SecretScan;
  writeLimiter: RateLimiter;
  now: () => number;
}

export interface App {
  fetch(req: Request): Promise<Response>;
  close(): Promise<void>;
}

export interface Config {
  himmelRepo: string;
  publicUrl: URL;
  keysFile: string;
  auditFile: string;
  qmdUrl: string;
  qmdTokenFile: string;
  host: string;
  port: number;
  searchPerMinute: number;
  searchTimeoutMs: number;
  outboxDir: string;
  landDir: string;
}

export class ConfigError extends Error {}

const MCP_PATH = "/luna/mcp";
const HEALTH_PATH = "/luna/health";
const OPS_PREFIX = "/luna/v1/ops/";
const OP_NAME = /^[A-Za-z0-9_]{1,64}$/;
const SAFE_TOOL = /^[a-z_]{1,32}$/;
const TOOL_LABEL = /^[A-Za-z0-9_/.-]{1,64}$/;
const MAX_BODY_BYTES = 256 * 1024;
const MAX_WRITE_BODY_BYTES = 1024 * 1024;
const LOOPBACK_HOSTS = new Set(["127.0.0.1", "::1", "localhost"]);

const json = (status: number, body: unknown, extra: Record<string, string> = {}): Response =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store", ...extra } });

const fromDispatch = (r: DispatchResult): Response => json(r.status, r.body);

async function readLimited(req: Request, max: number): Promise<string | null> {
  const declared = Number(req.headers.get("content-length"));
  if (Number.isFinite(declared) && declared > max) return null;
  if (!req.body) return "";
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > max) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  return Buffer.concat(chunks).toString("utf8");
}

interface McpTracker {
  dispatched: number;
}

interface Outcome {
  verdict: "allow" | "deny";
  reason: string | null;
}

function eventData(text: string): string[] {
  const events: string[] = [];
  let lines: string[] = [];
  for (const line of text.split(/\r\n|\r|\n/)) {
    if (line === "") {
      if (lines.length > 0) events.push(lines.join("\n"));
      lines = [];
    } else if (line.startsWith("data:")) {
      lines.push(line.slice(5).replace(/^ /, ""));
    }
  }
  if (lines.length > 0) events.push(lines.join("\n"));
  return events;
}

export function outcomeOf(status: number, contentType: string, body: ArrayBuffer): Outcome {
  if (status < 200 || status >= 300) return { verdict: "deny", reason: `mcp-status-${status}` };
  const text = Buffer.from(body).toString("utf8").trim();
  const payloads = contentType.includes("event-stream") ? eventData(text) : [text];
  for (const payload of payloads.filter((p) => p.trim() !== "")) {
    let parsed: unknown;
    try {
      parsed = JSON.parse(payload);
    } catch {
      return { verdict: "deny", reason: "mcp-unreadable" };
    }
    if ((Array.isArray(parsed) ? parsed : [parsed]).some((m) => isRecord(m) && isRecord(m["error"]))) return { verdict: "deny", reason: "mcp-error" };
  }
  return { verdict: "allow", reason: null };
}

const isRecord = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);
const contentTypeOf = (req: Request): string => (req.headers.get("content-type") ?? "").split(";")[0]?.trim().toLowerCase() ?? "";
const auditDown = (): Response => json(503, { ok: false, error: { code: "audit_unavailable", message: "the audit log is unavailable" } });

export function createApp(deps: AppDeps): App {
  const row = (principal: Principal | undefined, reqId: string, tool: string, verdict: "allow" | "deny", reason: string | null): AuditInput => ({
    reqId,
    principal: principal?.principal ?? null,
    keyId: principal?.keyId ?? null,
    role: principal?.roles.join(",") ?? null,
    collection: null,
    corpus: null,
    provider: principal?.provider ?? null,
    purpose: PURPOSE,
    path: null,
    tool,
    verdict,
    reason,
  });

  const auditDeny = async (principal: Principal | undefined, reqId: string, tool: string, reason: string): Promise<void> => {
    try {
      await deps.audit.write(row(principal, reqId, tool, "deny", reason));
    } catch {
      process.stderr.write("luna-mcp: audit write failed for a refused request\n");
    }
  };

  const refuse = async (principal: Principal, reqId: string, tool: string, status: number, code: string, message: string, reason: string): Promise<Response> => {
    await auditDeny(principal, reqId, tool, reason);
    return json(status, { ok: false, error: { code, message } });
  };

  const dispatchDeps = { roots: deps.roots, egress: deps.egress, qmd: deps.qmd, isolated: deps.isolated ?? new Map<string, QmdProxy>(), limiter: deps.limiter, audit: deps.audit, outbox: deps.outbox, scan: deps.scan, writeLimiter: deps.writeLimiter, now: deps.now };
  const bodyLimit = (principal: Principal): number => (canWrite(principal, WRITABLE_COLLECTION) ? MAX_WRITE_BODY_BYTES : MAX_BODY_BYTES);

  const factory = ({ authInfo }: { authInfo?: AuthInfo }): McpServer => {
    const principal: Principal | null = authInfo ? principalFrom(authInfo) : null;
    const tracker = authInfo?.extra?.["tracker"] as McpTracker | undefined;
    const server = new McpServer({ name: "luna-mcp", version: deps.version });
    const writes = principal && canWrite(principal, WRITABLE_COLLECTION) ? WRITE_OPERATIONS : [];
    for (const op of [...OPERATIONS, ...writes]) {
      for (const name of [op.name, ...op.aliases]) {
        server.registerTool(name, { description: op.description, inputSchema: op.input }, async (args: unknown) => {
          if (tracker) tracker.dispatched++;
          const result = principal ? await dispatch(dispatchDeps, principal, name, args, deps.newReqId()) : fail(401, "unauthorized", "no verified principal");
          const text = result.body.ok ? JSON.stringify(result.body.result) : JSON.stringify({ error: result.body.error });
          return { content: [{ type: "text" as const, text }], ...(result.body.ok ? {} : { isError: true }) };
        });
      }
    }
    return server;
  };
  const mcp = createMcpHandler(factory, { maxRequestBodySize: MAX_WRITE_BODY_BYTES });

  async function authenticate(req: Request, reqId: string, tool: string): Promise<{ info: AuthInfo } | { refusal: Response }> {
    const trace: AuthTrace = {};
    const out = await bearerGate(deps.keys, deps.publicUrl, trace)(req);
    if (out instanceof Response) {
      await auditDeny(trace.principal, reqId, tool, trace.reason ?? "auth");
      return { refusal: out };
    }
    return { info: out };
  }

  async function handleMcp(req: Request, reqId: string, info: AuthInfo): Promise<Response> {
    const principal = principalFrom(info);
    if (contentTypeOf(req) !== "application/json") return refuse(principal, reqId, "mcp", 415, "unsupported_media_type", "send application/json", "unsupported-media-type");
    const text = await readLimited(req, bodyLimit(principal));
    if (text === null) return refuse(principal, reqId, "mcp", 413, "payload_too_large", "request body too large", "payload-too-large");
    let message: unknown;
    try {
      message = JSON.parse(text);
    } catch {
      return refuse(principal, reqId, "mcp", 400, "invalid_json", "body is not valid JSON", "invalid-json");
    }
    if (Array.isArray(message)) return refuse(principal, reqId, "mcp", 400, "batch_unsupported", "JSON-RPC batches are not accepted", "batch-unsupported");
    const method = isRecord(message) ? message["method"] : undefined;
    if (!isRecord(message) || typeof method !== "string") return refuse(principal, reqId, "mcp", 400, "invalid_request", "not a JSON-RPC request", "invalid-request");

    if (method === "subscriptions/listen") return refuse(principal, reqId, "subscriptions/listen", 400, "listen_unsupported", "subscriptions are not offered", "listen-unsupported");

    const tracker: McpTracker = { dispatched: 0 };
    const res = await mcp.fetch(req, { authInfo: { ...info, extra: { ...info.extra, tracker } }, parsedBody: message });
    const body = await res.arrayBuffer();
    const settled = new Response(body, { status: res.status, headers: res.headers });
    let tool: string;
    let outcome: Outcome;
    if (method === "tools/call") {
      if (tracker.dispatched > 0) return settled;
      const params = message["params"];
      tool = isRecord(params) && typeof params["name"] === "string" && SAFE_TOOL.test(params["name"]) ? params["name"] : "invalid";
      outcome = { verdict: "deny", reason: "mcp-rejected" };
    } else {
      tool = TOOL_LABEL.test(method) ? method : "invalid";
      outcome = outcomeOf(res.status, res.headers.get("content-type") ?? "", body);
    }
    try {
      await deps.audit.write(row(principal, reqId, tool, outcome.verdict, outcome.reason));
    } catch {
      process.stderr.write("luna-mcp: audit write failed, MCP answer withheld\n");
      return auditDown();
    }
    return settled;
  }

  async function handle(req: Request): Promise<Response> {
    const reqId = deps.newReqId();
    const url = new URL(req.url);
    const path = url.pathname;
    const isOps = path.startsWith(OPS_PREFIX);
    const opName = isOps ? path.slice(OPS_PREFIX.length) : "";

    const bad = checkHostAndOrigin(req, deps.publicUrl);
    if (bad) {
      await auditDeny(undefined, reqId, "http", bad);
      return json(403, { ok: false, error: { code: "forbidden_origin", message: `${bad} not allowed` } });
    }

    if (path === HEALTH_PATH) {
      if (req.method !== "GET") return json(405, { ok: false, error: { code: "method_not_allowed", message: "use GET" } }, { allow: "GET" });
      const up = await deps.qmd.health();
      return json(200, { status: up ? "ok" : "degraded", qmd: up ? "up" : "down" });
    }

    if (path === MCP_PATH) {
      if (req.method !== "POST") return json(405, { ok: false, error: { code: "method_not_allowed", message: "use POST" } }, { allow: "POST" });
      const auth = await authenticate(req, reqId, "mcp");
      if ("refusal" in auth) return auth.refusal;
      return handleMcp(req, reqId, auth.info);
    }

    if (isOps && OP_NAME.test(opName)) {
      if (req.method !== "POST") return json(405, { ok: false, error: { code: "method_not_allowed", message: "use POST" } }, { allow: "POST" });
      const tool = SAFE_TOOL.test(opName) ? opName : "invalid";
      const auth = await authenticate(req, reqId, tool);
      if ("refusal" in auth) return auth.refusal;
      const principal = principalFrom(auth.info);
      if (contentTypeOf(req) !== "application/json") return refuse(principal, reqId, tool, 415, "unsupported_media_type", "send application/json", "unsupported-media-type");
      const text = await readLimited(req, bodyLimit(principal));
      if (text === null) return refuse(principal, reqId, tool, 413, "payload_too_large", "request body too large", "payload-too-large");
      let args: unknown;
      try {
        args = text === "" ? {} : JSON.parse(text);
      } catch {
        return refuse(principal, reqId, tool, 400, "invalid_json", "body is not valid JSON", "invalid-json");
      }
      return fromDispatch(await dispatch(dispatchDeps, principal, opName, args, reqId, req.signal));
    }

    return json(404, { ok: false, error: { code: "not_found", message: "no such route" } });
  }

  return {
    async fetch(req) {
      try {
        return await handle(req);
      } catch (e) {
        process.stderr.write(`luna-mcp: request failed: ${e instanceof Error ? e.name : "error"}\n`);
        return json(500, { ok: false, error: { code: "internal_error", message: "internal error" } });
      }
    },
    close: () => mcp.close(),
  };
}

function positiveInt(env: NodeJS.ProcessEnv, name: string, fallback: number, min: number, max: number): number {
  const raw = env[name];
  if (raw === undefined || raw === "") return fallback;
  const n = Number(raw);
  if (!/^\d+$/.test(raw) || n < min || n > max) throw new ConfigError(`${name} must be an integer from ${min} to ${max}`);
  return n;
}

export function loadConfig(env: NodeJS.ProcessEnv): Config {
  const himmelRepo = env["HIMMEL_REPO"];
  if (!himmelRepo) throw new ConfigError("HIMMEL_REPO is required");
  const rawPublic = env["LUNA_MCP_PUBLIC_URL"];
  if (!rawPublic) throw new ConfigError("LUNA_MCP_PUBLIC_URL is required");
  let publicUrl: URL;
  try {
    publicUrl = new URL(rawPublic);
  } catch {
    throw new ConfigError("LUNA_MCP_PUBLIC_URL is not a URL");
  }
  if (publicUrl.protocol !== "https:" || publicUrl.pathname !== MCP_PATH || publicUrl.search !== "" || publicUrl.hash !== "") {
    throw new ConfigError(`LUNA_MCP_PUBLIC_URL must be an https URL ending in ${MCP_PATH}`);
  }
  const host = env["LUNA_MCP_HOST"] || "127.0.0.1";
  if (!LOOPBACK_HOSTS.has(host)) throw new ConfigError("LUNA_MCP_HOST must be a loopback address");
  const qmdUrl = env["QMD_URL"] || "http://localhost:8181";
  let qmdParsed: URL;
  try {
    qmdParsed = new URL(qmdUrl);
  } catch {
    throw new ConfigError("QMD_URL is not a URL");
  }
  if (qmdParsed.protocol !== "http:" && qmdParsed.protocol !== "https:") throw new ConfigError("QMD_URL must be http or https");
  const configHome = env["XDG_CONFIG_HOME"] || join(env["HOME"] || homedir(), ".config");
  return {
    himmelRepo,
    publicUrl,
    keysFile: env["LUNA_MCP_KEYS_FILE"] || defaultKeysFile(env),
    auditFile: env["LUNA_MCP_AUDIT_FILE"] || defaultAuditFile(env),
    qmdUrl,
    qmdTokenFile: env["QMD_HTTP_TOKEN_FILE"] || join(configHome, "qmd", "http-token"),
    host,
    port: positiveInt(env, "LUNA_MCP_PORT", 8190, 0, 65535),
    searchPerMinute: positiveInt(env, "LUNA_MCP_SEARCH_RATE_PER_MIN", 10, 1, 600),
    searchTimeoutMs: positiveInt(env, "LUNA_MCP_SEARCH_TIMEOUT_MS", 45000, 100, 120000),
    outboxDir: env["LUNA_MCP_OUTBOX_DIR"] || join(env["XDG_STATE_HOME"] || join(env["HOME"] || homedir(), ".local", "state"), "himmel", "luna-mcp-outbox"),
    landDir: env["LUNA_LAND_DIR"] || join(env["XDG_DATA_HOME"] || join(env["HOME"] || homedir(), ".local", "share"), "himmel-luna-land"),
  };
}

function toWebRequest(req: IncomingMessage, res: ServerResponse): Request {
  const headers = new Headers();
  for (const [name, value] of Object.entries(req.headers)) {
    if (value === undefined) continue;
    headers.set(name, Array.isArray(value) ? value.join(", ") : value);
  }
  const abort = new AbortController();
  res.on("close", () => {
    if (!res.writableFinished) abort.abort();
  });
  const method = req.method ?? "GET";
  const hasBody = method !== "GET" && method !== "HEAD";
  const host = headers.get("host") ?? "localhost";
  return new Request(`http://${host.replace(/[^A-Za-z0-9.:\-[\]]/g, "")}${req.url ?? "/"}`, {
    method,
    headers,
    signal: abort.signal,
    ...(hasBody ? { body: req as unknown as BodyInit, duplex: "half" } : {}),
  } as RequestInit);
}

async function writeWebResponse(out: Response, res: ServerResponse): Promise<void> {
  res.writeHead(out.status, Object.fromEntries(out.headers));
  if (!out.body) {
    res.end();
    return;
  }
  for await (const chunk of out.body as unknown as AsyncIterable<Uint8Array>) {
    if (!res.write(chunk)) await new Promise<void>((resolve) => res.once("drain", resolve));
  }
  res.end();
}

export async function startServer(env: NodeJS.ProcessEnv): Promise<{ port: number; host: string; close(): Promise<void> }> {
  const config = loadConfig(env);
  const roots = new Map(await loadRoots(env));
  const indexes = await loadNamedIndexes(env);
  const owners = isolatedCollections(indexes, roots.keys());
  const proxies = new Map(indexes.map((i) => [i.name, createQmdProxy({ url: i.url, tokenFile: i.tokenFile, timeoutMs: config.searchTimeoutMs })]));
  const isolated = new Map<string, QmdProxy>();
  for (const [collection, index] of owners) {
    roots.set(collection, index.roots.get(collection) as string);
    isolated.set(collection, proxies.get(index.name) as QmdProxy);
  }
  const app = createApp({
    publicUrl: config.publicUrl,
    keys: new KeyStore(config.keysFile, Date.now),
    audit: createAudit({ file: config.auditFile, now: Date.now }),
    egress: createEgress(config.himmelRepo),
    qmd: createQmdProxy({ url: config.qmdUrl, tokenFile: config.qmdTokenFile, timeoutMs: config.searchTimeoutMs }),
    isolated,
    roots,
    limiter: new RateLimiter(config.searchPerMinute, 60_000, Date.now),
    newReqId: randomUUID,
    version: manifest.version,
    outbox: createOutbox(config.outboxDir, join(config.landDir, "states.json"), Date.now),
    scan: createSecretScan(join(roots.get(WRITABLE_COLLECTION) ?? config.landDir, ".gitleaks.toml")),
    writeLimiter: new RateLimiter(WRITES_PER_MINUTE, 60_000, Date.now),
    now: Date.now,
  });
  const badRequest = (res: ServerResponse, message: string): void => {
    res.writeHead(400, { "content-type": "application/json" });
    res.end(JSON.stringify({ ok: false, error: { code: "bad_request", message } }));
  };
  const server = createServer((req, res) => {
    const target = req.url ?? "";
    if (!target.startsWith("/") || target.startsWith("//")) {
      badRequest(res, "bad request target");
      return;
    }
    let web: Request;
    try {
      web = toWebRequest(req, res);
    } catch {
      badRequest(res, "malformed request");
      return;
    }
    void app
      .fetch(web)
      .then((out) => writeWebResponse(out, res))
      .catch(() => {
        if (!res.headersSent) res.writeHead(500, { "content-type": "application/json" });
        res.end();
      });
  });
  server.headersTimeout = 10_000;
  server.requestTimeout = 30_000;
  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(config.port, config.host, resolve);
  });
  const port = (server.address() as AddressInfo).port;
  return {
    port,
    host: config.host,
    close: async () => {
      server.closeAllConnections();
      await new Promise<void>((resolve) => server.close(() => resolve()));
      await app.close();
    },
  };
}

function isMain(): boolean {
  try {
    return Boolean(process.argv[1]) && realpathSync(process.argv[1] as string) === realpathSync(fileURLToPath(import.meta.url));
  } catch {
    return false;
  }
}

if (isMain()) {
  startServer(process.env).then(
    (server) => {
      process.stderr.write(`luna-mcp: listening on ${server.host}:${server.port}\n`);
      const stop = (): void => {
        void server.close().finally(() => process.exit(0));
      };
      process.on("SIGTERM", stop);
      process.on("SIGINT", stop);
    },
    (e: unknown) => {
      process.stderr.write(`luna-mcp: cannot start: ${e instanceof Error ? e.message : "error"}\n`);
      process.exit(1);
    },
  );
}
