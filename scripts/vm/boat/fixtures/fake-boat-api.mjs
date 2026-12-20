#!/usr/bin/env node
// fake-boat-api.mjs — stateful loopback stand-in for https://boat.dev/api/v1.
// Usage: fake-boat-api.mjs <dir>. Reads <dir>/fake.json before every request, writes the
// account state back to it, appends one line per request to <dir>/requests.jsonl, and
// writes its port to <dir>/fake.port. Secrets are compared by sha256 and never recorded.
import http from "node:http";
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";

const dir = process.argv[2];
const file = (n) => path.join(dir, n);
const sha = (s) => crypto.createHash("sha256").update(s).digest("hex");
const load = () => JSON.parse(fs.readFileSync(file("fake.json"), "utf8"));
const save = (s) => {
  fs.writeFileSync(file("fake.json.tmp"), JSON.stringify(s));
  fs.renameSync(file("fake.json.tmp"), file("fake.json"));
};

const readBody = async (req) => {
  const chunks = [];
  for await (const c of req) chunks.push(c);
  return Buffer.concat(chunks).toString("utf8");
};

function route(s, method, url, headers, body) {
  const p = url.pathname.replace(/^\/api\/v1/, "");
  const reply = (status, obj, extra) => ({ status, obj, extra });
  const sandbox = (id) => (s.sandboxes || []).find((b) => b.id === id && !b.deleted);
  let m;
  if (method === "GET" && p === "/me") return reply(200, { ok: true, type: "user.info", user: { id: s.account_id } });
  if (method === "GET" && p === "/limits") return reply(200, { ok: true, type: "limits.info", ...s.limits });
  if (method === "GET" && p === "/sandboxes") {
    const all = (s.sandboxes || []).filter((b) => !b.deleted);
    const size = s.page_size || 100;
    const start = Number(url.searchParams.get("cursor") || 0);
    const items = all.slice(start, start + size);
    const hasMore = start + size < all.length;
    return reply(200, { ok: true, type: "sandbox.list", sandboxes: items, pageInfo: { hasMore, nextCursor: hasMore ? String(start + size) : null, limit: size } });
  }
  const started = (b) => (p === "/sandboxes"
    ? { ok: true, type: "sandbox.created", status: "provisioning", ttlSeconds: b.ttlSeconds, sandbox: b }
    : { ok: true, type: "sandbox.forking", id: b.id, status: "forking", sandbox: b });
  if (method === "POST" && (p === "/sandboxes" || /^\/sandboxes\/[^/]+\/fork$/.test(p))) {
    const source = p === "/sandboxes" ? null : sandbox(p.split("/")[2]);
    if (p !== "/sandboxes" && !source) return reply(404, { error: { code: "not_found" } });
    const req = JSON.parse(body);
    const idem = headers["idempotency-key"] || "";
    s.idempotency ||= {};
    if (s.idempotency[idem]) {
      if (s.idempotency[idem].sha !== sha(body)) return reply(409, { error: { code: "idempotency_key_reused" } });
      return reply(202, started(sandbox(s.idempotency[idem].id) || { id: s.idempotency[idem].id }));
    }
    s.seq = (s.seq || 0) + 1;
    const box = {
      id: "sbx_" + String(s.seq).padStart(6, "0"),
      state: "ready",
      type: req.type,
      labels: req.labels,
      ttlSeconds: req.ttlSeconds,
      environment: source ? source.environment : req.environment,
      environmentId: s.environment_id,
      environmentVersion: s.environment_version,
      holdsCreatorLogins: req.noEnv !== true,
      createdByApiKey: { id: s.key_id },
      ...(s.create_overrides || {}),
    };
    (s.sandboxes ||= []).push(box);
    s.idempotency[idem] = { sha: sha(body), id: box.id };
    return reply(202, started(box));
  }
  if ((m = /^\/sandboxes\/([^/]+)$/.exec(p))) {
    const box = sandbox(m[1]);
    if (!box) return reply(404, { error: { code: "not_found" } });
    if (method === "GET") return reply(200, { ok: true, type: "sandbox.info", sandbox: box });
    if (method === "DELETE") {
      if (headers["x-ascii-confirm-delete"] !== box.id) return reply(409, { error: { code: "confirm_required" } });
      box.deleted = true;
      s.operations ||= {};
      const op = "bdop_" + sha(box.id).slice(0, 32);
      s.operations[op] = { id: op, kind: "sandbox", targetId: box.id, reason: "explicit", status: s.delete_status || "completed" };
      return reply(202, { ok: true, type: "deletion.operation", operation: s.operations[op] });
    }
  }
  if (method === "GET" && (m = /^\/deletion-operations\/([^/]+)$/.exec(p))) {
    const op = (s.operations || {})[m[1]];
    return op ? reply(200, { ok: true, type: "deletion.operation", operation: op }) : reply(404, { error: { code: "not_found" } });
  }
  if (method === "GET" && (m = /^\/sandboxes\/([^/]+)\/usage$/.exec(p))) {
    const u = (s.usage || {})[m[1]];
    return u ? reply(200, { ok: true, type: "sandbox.usage", sandboxId: m[1], ...u }) : reply(404, { error: { code: "not_found" } });
  }
  if (method === "POST" && /^\/sandboxes\/[^/]+\/stop$/.test(p)) return reply(202, { ok: true, type: "sandbox.stopping", id: p.split("/")[2], status: "archiving", operation: { id: "stop_000001", status: "pending" } });
  if (method === "GET" && (m = /^\/sandboxes\/([^/]+)\/stops\/[^/]+$/.exec(p))) {
    const box = sandbox(m[1]);
    const status = s.stop_status || "completed";
    if (box && status === "completed") Object.assign(box, { state: "archived", snapshotAvailable: true });
    return reply(200, { ok: true, type: "stop.status", id: m[1], stop: { id: "stop_000001", status } });
  }
  return reply(404, { error: { code: "not_found" } });
}

const server = http.createServer(async (req, res) => {
  const body = await readBody(req);
  const url = new URL(req.url, "http://127.0.0.1");
  const s = load();
  const auth = req.headers.authorization || "";
  const rec = {
    method: req.method,
    path: url.pathname.replace(/^\/api\/v1/, "") + url.search,
    bearer_ok: auth.startsWith("Bearer ") && sha(auth.slice(7)) === s.key_sha256,
    org: req.headers["x-boat-org"] || null,
    content_type: req.headers["content-type"] || null,
    idempotency_key: req.headers["idempotency-key"] || null,
    confirm: req.headers["x-ascii-confirm-delete"] || null,
  };
  if (body) {
    try {
      const b = JSON.parse(body);
      rec.body = { keys: Object.keys(b).sort(), noEnv: b.noEnv ?? null, environment: b.environment ?? null, type: b.type ?? null, ttlSeconds: b.ttlSeconds ?? null, labels: b.labels ?? null };
    } catch (_) {
      rec.body = { unparsable: true };
    }
  }
  fs.appendFileSync(file("requests.jsonl"), JSON.stringify(rec) + "\n");
  let out;
  const hook = s.on_request;
  if (hook && req.method === hook.method && new RegExp(hook.path).test(rec.path)) fs.writeFileSync(hook.file, hook.content);
  const fault = (s.faults || []).find((f) => f.times !== 0 && f.method === req.method && new RegExp(f.path).test(rec.path));
  if (fault) {
    if (fault.times > 0) fault.times -= 1;
    out = { status: fault.status, obj: fault.body || {}, raw: fault.raw, extra: fault.headers };
  } else if (!rec.bearer_ok) out = { status: 401, obj: { error: { code: "unauthorized" } } };
  else out = route(s, req.method, url, req.headers, body);
  save(s);
  res.writeHead(out.status, { "content-type": "application/json", ...(out.extra || {}) });
  res.end(out.raw !== undefined ? out.raw : JSON.stringify(out.obj));
});
server.listen(0, "127.0.0.1", () => fs.writeFileSync(file("fake.port"), String(server.address().port)));
