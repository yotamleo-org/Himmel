#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/server.ts::    if (isPrefixReadOnly(dist, web)) html = AGUI_MISSING_READONLY;
# tools: bun
# evidence: concurrent first-use AG-UI builds in scripts/config-ui/server.ts (Bun, https://bun.com/docs/api/http) build once under a shared lock, recover when .agui-sources lacks index.html, and report a read-only install prefix on both stderr and GET /agui/ without repeating the build step
# not-shown: real package-registry network fetches (https://bun.com/docs/cli/install) and systemd unit restarts (https://www.freedesktop.org/software/systemd/man/systemd.service.html)
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-9440.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
trap 'chmod -R u+rwx "$w" 2>/dev/null || true; rm -rf "$w"' EXIT

cat > "$w/check.ts" <<'TS'
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const root = process.argv[2];
const serverPath = resolve("scripts/config-ui/server.ts");
const { buildAguiIfMissing, startServer } = await import(pathToFileURL(serverPath).href);

const verdict = (name: string, ok: boolean, detail: string) => {
  console.log(`${ok ? "ok  " : "BAD "} ${name}: ${detail}`);
  if (!ok) process.exitCode = 1;
};

const cWeb = join(root, "concurrent", "web");
const cDist = join(cWeb, "dist");
const cBin = join(root, "concurrent", "bin");
const cBuilds = join(root, "concurrent", "builds");
mkdirSync(join(cWeb, "src"), { recursive: true });
mkdirSync(cBin, { recursive: true });
writeFileSync(join(cWeb, "index.html"), "<!doctype html><title>page</title>");
writeFileSync(join(cBin, "bun"), `#!/bin/sh\n[ "$1" = run ] || exit 0\necho "$$" >> ${JSON.stringify(cBuilds)}\nsleep 0.25\nmkdir -p dist\nprintf '<!doctype html><title>page</title>\\n' > dist/index.html\nprintf '[]\\n' > dist/.agui-sources\n`, { mode: 0o755 });
const runChild = () => Bun.spawn([process.execPath, "-e", `import { buildAguiIfMissing } from ${JSON.stringify(serverPath)}; buildAguiIfMissing(() => {}, ${JSON.stringify(cDist)}, ${JSON.stringify(cWeb)});`], {
  env: { ...process.env, PATH: `${cBin}:${process.env.PATH}` }, stdout: "pipe", stderr: "pipe",
});
const [rc1, rc2] = await Promise.all([runChild().exited, runChild().exited]);
const buildCount = existsSync(cBuilds) ? readFileSync(cBuilds, "utf8").trim().split("\n").filter(Boolean).length : 0;
verdict("concurrent launches build once", rc1 === 0 && rc2 === 0 && buildCount === 1, `rc=${rc1},${rc2} builds=${buildCount}`);

const mWeb = join(root, "marker", "web");
const mDist = join(mWeb, "dist");
mkdirSync(join(mWeb, "src"), { recursive: true });
mkdirSync(mDist, { recursive: true });
writeFileSync(join(mDist, ".agui-sources"), "[]");
const origPath = process.env.PATH;
process.env.PATH = `${cBin}:${origPath}`;
try { buildAguiIfMissing(() => {}, mDist, mWeb); } finally { process.env.PATH = origPath; }
verdict("leftover marker without index.html rebuilds", existsSync(join(mDist, "index.html")), String(existsSync(join(mDist, "index.html"))));

const roWeb = join(root, "readonly", "web");
const roDist = join(roWeb, "dist");
mkdirSync(join(roWeb, "src"), { recursive: true });
chmodSync(roWeb, 0o555);
const roLogs: string[] = [];
buildAguiIfMissing((m: string) => roLogs.push(m), roDist, roWeb);
verdict("read-only buildAguiIfMissing names prefix without build step", roLogs.some((l) => /read-only/i.test(l)) && roLogs.every((l) => !/bun run build/.test(l)), roLogs.join(" | "));

const s = startServer({
  onIdle: () => {},
  port: 0,
  token: "e".repeat(64),
  aguiDist: roDist,
  aguiWeb: roWeb,
  env: { PATH: process.env.PATH, HOME: root, CONFIG_UI_HIMMELCTL: resolve("scripts/config-ui/tests/stub-himmelctl.js"), CONFIG_UI_IDLE_MS: "60000" },
});
try {
  const r = await fetch(`http://127.0.0.1:${s.port}/agui/`);
  const html = await r.text();
  verdict("read-only GET /agui/ names read-only prefix without build step", r.status === 404 && /read-only/i.test(html) && !html.includes("bun run build"), `status=${r.status}`);
} finally {
  s.stop();
  chmodSync(roWeb, 0o755);
}
process.exit(process.exitCode ?? 0);
TS

bun "$w/check.ts" "$w" || fail "concurrent or read-only first-use agui build check failed"
echo "EVIDENCE-CLAIM holds"
