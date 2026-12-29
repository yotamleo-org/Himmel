#!/usr/bin/env bash
# evidence: GET /api/agui/fleet answers without edges and answers 304 to its own ETag while nothing has changed, and the edges route GET /api/agui/fleet-edges no longer exists
# not-shown: a fleet with live sessions, the Fleet page in a browser, CPU use of the server under real traffic, and macOS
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
const home = join(root, "home"), handovers = join(root, "handovers");
for (const d of [join(home, ".claude", "sessions"), handovers]) mkdirSync(d, { recursive: true });
const script = join(root, "fleet.sh");
writeFileSync(script, `#!/bin/sh\necho '{"census":"ok","sessions":[]}'\n`);
chmodSync(script, 0o755);

const load = (p: string) => import(pathToFileURL(resolve(p)).href);
const { startServer } = await load("scripts/config-ui/server.ts");

const token = "e".repeat(64);
const env = { PATH: process.env.PATH, NODE_ENV: "test", HOME: home, HANDOVER_DIR: handovers,
  CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: resolve("scripts/config-ui/tests/stub-himmelctl.js") };
const s = startServer({ onIdle: () => {}, port: 0, token, root, fleetScript: script, fleetTtlMs: 0, fleetMaxAgeMs: 0, env });
const get = (path: string, etag?: string) => fetch(`http://127.0.0.1:${s.port}${path}`, { headers: { "X-Himmel-Token": token, ...(etag ? { "If-None-Match": etag } : {}) } });

const problems: string[] = [];
const first = await get("/api/agui/fleet");
const firstText = await first.text();
const rowsTag = first.headers.get("etag") ?? "";
console.log(`fleet rows, first poll: ${first.status}, ${firstText.length} bytes, carries edges: ${firstText.includes('"edges"')}`);
if (firstText.includes('"edges"')) problems.push("the fleet rows still carry the edges");

const again = await get("/api/agui/fleet", rowsTag);
console.log(`fleet rows, sent the earlier ETag: ${again.status}`);
if (again.status !== 304) problems.push(`an unchanged poll answered ${again.status} for the fleet rows, not 304`);

const edges = await get("/api/agui/fleet-edges");
const edgesText = (await edges.text()).slice(0, 40);
console.log(`edges route: ${edges.status} ${edgesText}`);
if (edges.status !== 400 || edgesText !== "bad run id") problems.push(`the edges route answered ${edges.status}, not as a missing route`);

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
