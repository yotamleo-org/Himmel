#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/server.ts::  if (census !== "ok") return { status: 503, body: census === "degraded" ? "fleet census degraded" : "fleet census unavailable" };
# tools: bun
# evidence: GET /api/agui/<run> served by the real config UI server (Bun, https://bun.com/docs/api/http) answers 503 when the live fleet census is unavailable or degraded instead of 404 no such run, recovers to 200 when the census recovers, and returns 404 no such run on a confirmed miss
# not-shown: live station processes outside the synthetic proc tree and browser rendering of the run view (https://playwright.dev)
set -u
umask 077
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-8782.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
trap 'chmod -R u+rwx "$w" 2>/dev/null || true; rm -rf "$w"' EXIT

cat > "$w/check.ts" <<'TS'
import { chmodSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const root = process.argv[2];
const load = (p: string) => import(pathToFileURL(resolve(p)).href);
const { startServer } = await load("scripts/config-ui/server.ts");
const { customConfig, fleetFixture, FLEET } = await load("scripts/config-ui/tests/agui-fleet-fixture.ts");

const verdict = (name: string, ok: boolean, detail: string) => {
  console.log(`${ok ? "ok  " : "BAD "} ${name}: ${detail}`);
  if (!ok) process.exitCode = 1;
};

const fx = fleetFixture(join(root, "fleet"));
customConfig(fx);
const token = "e".repeat(64);
const s = startServer({
  onIdle: () => {},
  port: 0,
  token,
  env: { PATH: process.env.PATH, HIMMEL_SECRETS_KEYRING: "off", CONFIG_UI_HIMMELCTL: resolve("scripts/config-ui/tests/stub-himmelctl.js"), CONFIG_UI_IDLE_MS: "60000", ...fx.env },
});
const get = (run: string) => fetch(`http://127.0.0.1:${s.port}/api/agui/${run}`, { headers: { Accept: "text/event-stream", "X-Himmel-Token": token } });

try {
  const savedPgrep = readFileSync(fx.pgrep, "utf8");
  writeFileSync(fx.pgrep, "#!/bin/sh\nexit 2\n");
  chmodSync(fx.pgrep, 0o755);
  const unavail = await get(FLEET.worker.run);
  const unavailText = await unavail.text();
  verdict("unavailable census returns 503", unavail.status === 503 && unavailText.includes("census"), `${unavail.status} ${unavailText}`);

  writeFileSync(fx.pgrep, savedPgrep);
  chmodSync(fx.pgrep, 0o755);
  const cmdline = join(fx.dir, "proc", String(FLEET.worker.pid), "cmdline");
  chmodSync(cmdline, 0o000);
  const deg = await get(FLEET.worker.run);
  const degText = await deg.text();
  verdict("degraded census returns 503", deg.status === 503 && degText.includes("degraded"), `${deg.status} ${degText}`);

  chmodSync(cmdline, 0o644);
  const ok = await get(FLEET.worker.run);
  verdict("recovered census streams 200", ok.status === 200, String(ok.status));
  await ok.body?.cancel();

  const miss = await get("0b6e1c2a-3f4d-4e5f-8a9b-0c1d2e3f4a5d");
  const missText = await miss.text();
  verdict("confirmed miss stays 404 no such run", miss.status === 404 && missText === "no such run", `${miss.status} ${missText}`);
} finally {
  s.stop();
}
process.exit(process.exitCode ?? 0);
TS

bun "$w/check.ts" "$w" || fail "fleet census discovery failure was not distinguished from no such run"
echo "EVIDENCE-CLAIM holds"
