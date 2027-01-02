#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/status-reader.ts::      ...(first ? [] : [null]),
# tools: bun
# evidence: GET /api/status, served by the real config UI server (Bun, https://bun.com/docs/api/http), answers within one second while GitHub and the open-questions program are still being read, says which of the two, and a failing GitHub still ends as failed
# not-shown: the page drawn in a browser (the Playwright journey in scripts/config-ui/tests/e2e/status.e2e.ts, https://playwright.dev), a live GitHub and the time of the first look on a station
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-13445.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
: > "$w/writers"
cleanup() {
  local p
  while read -r p; do kill -KILL -- "-$p" 2>/dev/null; done < "$w/writers"
  rm -rf "$w"
}
trap cleanup EXIT

cat > "$w/check.ts" <<'TS'
import { execFileSync, spawn } from "node:child_process";
import { appendFileSync, mkdirSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const root = process.argv[2], load = (p: string) => import(pathToFileURL(resolve(p)).href);
const { startServer } = await load("scripts/config-ui/server.ts");
const { seedSources, seedStatusDb } = await load("scripts/state/tests/status-fixture.mjs");
const verdict = (name: string, ok: boolean, detail: string) => { console.log(`${ok ? "ok  " : "BAD "} ${name}: ${detail}`); if (!ok) process.exitCode = 1; return ok; };

async function server(name: string, fails: boolean) {
  const dir = join(root, name), gate = join(dir, "release");
  mkdirSync(join(dir, "handover"), { recursive: true });
  const db = seedStatusDb(dir, {}), src = seedSources(dir), gh = join(dir, "gh-slow"), doc = join(dir, "x-HANDOFF.md");
  writeFileSync(gh, `#!/bin/sh\nwhile [ ! -e '${gate}' ]; do [ -d '${dir}' ] || exit 1; sleep 0.1; done\n${fails ? "echo 'HTTP 502: bad gateway' >&2; exit 1" : `exec '${db.env.GH_CMD}' "$@"`}\n`, { mode: 0o755 });
  execFileSync("mkfifo", [doc]);
  const writer = spawn("sh", ["-c", `while [ ! -e '${gate}' ]; do [ -p '${doc}' ] || exit; sleep 0.1; done; while [ -p '${doc}' ]; do printf '## Live state\\n' > '${doc}'; sleep 0.2; done`], { detached: true, stdio: "ignore" });
  appendFileSync(join(root, "writers"), `${writer.pid}\n`);
  writer.unref();
  const env = { PATH: process.env.PATH, HANDOVER_DIR: join(dir, "handover"), CONFIG_UI_IDLE_MS: "60000", HIMMEL_STATUS_OPERATOR_VIEW: "on", CONFIG_UI_HIMMELCTL: resolve("scripts/config-ui/tests/stub-himmelctl.js"),
    NODE_ENV: "test", HOME: dir, HIMMEL_CONFIG_DIR: join(dir, "conf"), HIMMEL_FLEET_T3_DB_TTL_MS: "0", ...db.env, ...src.env, GH_CMD: gh, HIMMEL_CHIEF_DOC: doc };
  const s = startServer({ onIdle: () => {}, port: 0, token: "e".repeat(64), env });
  const get = async (ms: number) => {
    const r = await fetch(`http://127.0.0.1:${s.port}/api/status`, { headers: { "x-himmel-token": "e".repeat(64) }, signal: AbortSignal.timeout(ms) }).catch(() => null);
    return r ? await r.json() as any : null;
  };
  const settled = async () => {
    for (const end = performance.now() + 30_000; performance.now() < end; await Bun.sleep(100)) {
      const m = await get(30_000);
      if (m && !m.owed.reading) return m;
    }
    return null;
  };
  return { get, settled, release: () => writeFileSync(gate, ""), stop: () => s.stop() };
}

const slow = await server("slow", false);
const first = await slow.get(1000);
if (verdict("the first answer comes within one second while both are still unread", !!first, first ? "answered" : "no answer within 1 s")) {
  verdict("it names the two parts being read", JSON.stringify(first.owed.reading) === '["github","questions"]', JSON.stringify(first.owed.reading ?? null));
  verdict("it shows no check state", first.tickets.flatMap((t: any) => t.prs).every((p: any) => p.ci === "unknown"), "every open pull request is unknown");
  slow.release();
  const done = await slow.settled();
  verdict("both arrive and the mark goes", done?.sources.github.state === "ok" && !done.stages.some((s: any) => s.unread), done?.sources.github.state ?? "still being read");
  const bad = await server("bad", true);
  await bad.get(1000);
  bad.release();
  const failed = await bad.settled();
  verdict("a failing GitHub ends as failed", failed?.sources.github.state === "error", `${failed?.sources.github.state}: ${failed?.sources.github.reason}`);
  bad.stop();
}
slow.release();
slow.stop();
process.exit(process.exitCode ?? 0);
TS

bun "$w/check.ts" "$w" || fail "the first answer of the Status page is not quick and marked"
echo "EVIDENCE-CLAIM holds"
