#!/usr/bin/env bash
# evidence: a bus message between two peers that are not fleet rows leaves GET /api/agui/fleet answering 304 to its earlier ETag with a body that carries no edges, while GET /api/agui/fleet-edges serves the edges under their own ETag and answers a new body once an edge changes
# not-shown: the live station bus store, the Fleet page in a browser, CPU use of the server under real traffic, and macOS
# tools: bun
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-12654.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/check.ts" <<'TS'
import { chmodSync, mkdirSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const root = process.argv[2];
const home = join(root, "home"), handovers = join(root, "handovers"), state = join(root, "state");
for (const d of [join(home, ".claude", "sessions"), handovers]) mkdirSync(d, { recursive: true });
const script = join(root, "fleet.sh");
writeFileSync(script, `#!/bin/sh\necho '{"census":"ok","sessions":[]}'\n`);
chmodSync(script, 0o755);

const load = (p: string) => import(pathToFileURL(resolve(p)).href);
const { busRoot, append } = await load("marketplace/plugins/himmel-bus/lib/store.mjs");
const { startServer } = await load("scripts/config-ui/server.ts");

const bus = await busRoot({ stateHome: state });
const t0 = Date.now() - 60_000;
let n = 0;
const send = (from: string, to: string) => append(bus, to, { t: t0 + ++n, b: "x", c: 0, i: `M${n}`, f: from, r: to, kind: "data" });
for (let i = 0; i < 300; i++) await send(`peer-${i}`, `peer-${i + 1}`);

const token = "e".repeat(64);
const env = { PATH: process.env.PATH, HOME: home, HANDOVER_DIR: handovers, XDG_STATE_HOME: state, HIMMEL_FLEET_BUS_WAIT_MS: "5000",
  CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: resolve("scripts/config-ui/tests/stub-himmelctl.js"), HIMMEL_SECRETS_KEYRING: "off" };
const s = startServer({ onIdle: () => {}, port: 0, token, root, fleetScript: script, fleetTtlMs: 0, fleetMaxAgeMs: 0, env });
const get = (path: string, etag?: string) => fetch(`http://127.0.0.1:${s.port}${path}`, { headers: { "X-Himmel-Token": token, ...(etag ? { "If-None-Match": etag } : {}) } });
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

const problems: string[] = [];
const first = await get("/api/agui/fleet");
const firstText = await first.text();
const rowsTag = first.headers.get("etag") ?? "";
console.log(`fleet rows, first poll: ${first.status}, ${firstText.length} bytes, carries edges: ${firstText.includes('"edges"')}`);
if (firstText.includes('"edges"')) problems.push("the fleet rows still carry the edges");

await sleep(20);
await send("peer-0", "peer-1");
const again = await get("/api/agui/fleet", rowsTag);
console.log(`fleet rows after one more bus message, sent the earlier ETag: ${again.status}`);
if (again.status !== 304) problems.push(`an edge-only change answered ${again.status} for the fleet rows, not 304`);

const edges = await get("/api/agui/fleet-edges");
const edgesText = await edges.text();
const edgesTag = edges.headers.get("etag") ?? "";
console.log(`edges, first poll: ${edges.status}, ${edgesText.length} bytes`);
if (edges.status !== 200 || !edgesText.includes('"peer-0"')) problems.push(`the edges route answered ${edges.status} without the edges`);

const steady = await get("/api/agui/fleet-edges", edgesTag);
console.log(`edges, second poll with its ETag: ${steady.status}`);
if (steady.status !== 304) problems.push(`an unchanged edges poll answered ${steady.status}, not 304`);

await sleep(20);
await send("peer-0", "peer-1");
const changed = await get("/api/agui/fleet-edges", edgesTag);
console.log(`edges after one more bus message: ${changed.status}`);
if (changed.status !== 200) problems.push(`a changed edge answered ${changed.status} for the edges, not 200`);

s.stop();
if (problems.length) { console.log(`PROBLEMS: ${problems.join("; ")}`); process.exit(1); }
process.exit(0);
TS

out="$(bun "$w/check.ts" "$w" 2>&1)"
rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || fail "$(printf '%s\n' "$out" | grep '^PROBLEMS:' | head -1 | cut -c1-200 || true)${out:+ (exit $rc)}"
echo "EVIDENCE-CLAIM holds"
exit 0
