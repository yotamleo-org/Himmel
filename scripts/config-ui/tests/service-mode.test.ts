// Service mode (`server.ts --service`): a token that survives restarts, no idle exit, and the board read from the
// JSON file the chief writes beside its doc. Real server processes; the feed is the stub himmelctl.
import { test, expect, afterEach, beforeAll } from "bun:test";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readlinkSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { buildAguiIfMissing, rebuildAguiIfStale, startServer } from "../server";

const SERVER = join(import.meta.dir, "..", "server.ts");
const STUB = join(import.meta.dir, "stub-himmelctl.js");
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const cleanups: (() => void)[] = [];
beforeAll(() => rebuildAguiIfStale(() => {}), 120_000);
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

function tmp() {
  const dir = mkdtempSync(join(tmpdir(), "agui-service-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

const spawnServer = (home: string, flags: string[], extra: Record<string, string> = {}) =>
  Bun.spawn(["bun", SERVER, ...flags, "--port", "0"], {
    env: { ...process.env, HOME: home, CONFIG_UI_HIMMELCTL: STUB, ...extra }, stdout: "pipe", stderr: "pipe",
  });
const spawnService = (home: string, extra: Record<string, string> = {}) => spawnServer(home, ["--service"], extra);

async function readUrlLine(stream: ReadableStream<Uint8Array>, deadlineMs = 10_000) {
  const reader = stream.getReader();
  const dec = new TextDecoder();
  const end = Date.now() + deadlineMs;
  let buf = "";
  try {
    while (!buf.includes("\n")) {
      const left = end - Date.now();
      if (left <= 0) break;
      const r = await Promise.race([reader.read(), sleep(left).then(() => null)]);
      if (!r || r.done) break;
      buf += dec.decode(r.value, { stream: true });
    }
  } finally {
    reader.releaseLock();
  }
  return buf.split("\n")[0].trim();
}

async function launch(home: string, extra: Record<string, string> = {}) {
  const p = spawnService(home, extra);
  cleanups.push(() => p.kill());
  const line = await readUrlLine(p.stdout);
  const m = /^(http:\/\/127\.0\.0\.1:\d+)\//.exec(line);
  expect(m !== null).toBe(true);
  return { p, base: m![1], token: readFileSync(join(home, ".himmel", "state", "ui-token"), "utf8").trim() };
}

test("readUrlLine: a URL line split across stdout chunks is read whole", async () => {
  const line = `http://127.0.0.1:41873/agui/#t=${"0123456789abcdef".repeat(4)}\n`;
  const enc = new TextEncoder();
  const stream = new ReadableStream<Uint8Array>({
    async start(c) {
      c.enqueue(enc.encode(line.slice(0, 20)));
      await sleep(20);
      c.enqueue(enc.encode(line.slice(20)));
    },
  });
  expect(await readUrlLine(stream)).toBe(line.trim());
});

test("rebuildAguiIfStale: a node_modules left half-installed is installed again before the build", () => {
  const dir = tmp();
  const web = join(dir, "web");
  mkdirSync(join(web, "node_modules"), { recursive: true });
  mkdirSync(join(web, "src"));
  const bin = join(dir, "bin");
  mkdirSync(bin);
  const calls = join(dir, "calls");
  writeFileSync(join(bin, "bun"), `#!/bin/sh\necho "$*" >> ${JSON.stringify(calls)}\n`, { mode: 0o755 });
  const path = process.env.PATH;
  process.env.PATH = `${bin}:${path}`;
  try { rebuildAguiIfStale(() => {}, join(web, "dist"), web); } finally { process.env.PATH = path; }
  expect(readFileSync(calls, "utf8").split("\n").filter(Boolean)).toEqual(["install --frozen-lockfile", "run build"]);
});

function staleBuild(buildFailures: number) {
  const dir = tmp();
  const web = join(dir, "web");
  mkdirSync(join(web, "src"), { recursive: true });
  const bin = join(dir, "bin");
  mkdirSync(bin);
  const calls = join(dir, "calls");
  const builds = join(dir, "builds");
  const shim = [
    "#!/bin/sh",
    `echo "$*" >> ${JSON.stringify(calls)}`,
    `[ "$1" = run ] || exit 0`,
    `echo x >> ${JSON.stringify(builds)}`,
    `[ "$(wc -l < ${JSON.stringify(builds)})" -le ${buildFailures} ] && exit 1`,
    "exit 0",
    "",
  ].join("\n");
  writeFileSync(join(bin, "bun"), shim, { mode: 0o755 });
  const path = process.env.PATH;
  process.env.PATH = `${bin}:${path}`;
  let threw: unknown = null;
  try { rebuildAguiIfStale(() => {}, join(web, "dist"), web); } catch (e) { threw = e; } finally { process.env.PATH = path; }
  return { threw, calls: readFileSync(calls, "utf8").split("\n").filter(Boolean) };
}

test("rebuildAguiIfStale: a failed build is retried once after a forced reinstall", () => {
  const r = staleBuild(1);
  expect(r.threw).toBeNull();
  expect(r.calls).toEqual(["install --frozen-lockfile", "run build", "install --force --frozen-lockfile", "run build"]);
});

test("rebuildAguiIfStale: a build that fails after the forced reinstall throws, with no further retry", () => {
  const r = staleBuild(2);
  expect(r.threw).not.toBeNull();
  expect(r.calls).toEqual(["install --frozen-lockfile", "run build", "install --force --frozen-lockfile", "run build"]);
});

function firstUse(opts: { body: string; before?: (dist: string) => void }) {
  const dir = tmp();
  const web = join(dir, "web");
  const dist = join(web, "dist");
  mkdirSync(join(web, "src"), { recursive: true });
  opts.before?.(dist);
  const bin = join(dir, "bin");
  mkdirSync(bin);
  const calls = join(dir, "calls");
  writeFileSync(join(bin, "bun"), `#!/bin/sh\necho "$*" >> ${JSON.stringify(calls)}\n[ "$1" = run ] || exit 0\n${opts.body}\n`, { mode: 0o755 });
  const logs: string[] = [];
  const path = process.env.PATH;
  process.env.PATH = `${bin}:${path}`;
  let threw: unknown = null;
  try { buildAguiIfMissing((m) => logs.push(m), dist, web); } catch (e) { threw = e; } finally { process.env.PATH = path; }
  return { dist, logs, calls, threw };
}
const PAGE = "<!doctype html><title>page</title>";

test("first_use_failure_returns_and_removes_no_page: a failed build returns, names the step, and leaves no half-built dist", () => {
  const r = firstUse({ body: `mkdir -p dist; echo '${PAGE}' > dist/index.html; exit 1` });
  expect(r.threw).toBeNull();
  expect(r.logs.some((l) => /bun run build/.test(l))).toBe(true);
  expect(existsSync(r.dist)).toBe(false);
});

test("first_use_failure_cleanup_never_throws: a dist that cannot be removed does not stop the start", () => {
  const r = firstUse({ body: `mkdir -p dist; echo '${PAGE}' > dist/index.html; chmod 555 .; exit 1` });
  chmodSync(join(r.dist, ".."), 0o755);
  expect(r.threw).toBeNull();
  expect(r.logs.some((l) => /bun run build/.test(l))).toBe(true);
});

test("first_use_failure_keeps_older_build: a failed build leaves an older page that was already in dist", () => {
  const r = firstUse({ body: "exit 1", before: (d) => { mkdirSync(d, { recursive: true }); writeFileSync(join(d, "index.html"), "OLD"); } });
  expect(r.threw).toBeNull();
  expect(readFileSync(join(r.dist, "index.html"), "utf8")).toBe("OLD");
});

test("first_use_failure_keeps_finished_build: a build another start finished meanwhile survives this one's failure", () => {
  const r = firstUse({ body: `mkdir -p dist; echo '${PAGE}' > dist/index.html; echo '[]' > dist/.agui-sources; exit 1` });
  expect(r.threw).toBeNull();
  expect(existsSync(join(r.dist, "index.html"))).toBe(true);
  expect(existsSync(join(r.dist, ".agui-sources"))).toBe(true);
});

test("first_use_failure_keeps_existing_file_at_dist: a failed build never deletes a pre-existing file or symlink at dist", () => {
  const r = firstUse({ body: "exit 1", before: (d) => { writeFileSync(d, "KEEP ME"); } });
  expect(r.threw).toBeNull();
  expect(existsSync(r.dist)).toBe(true);
  expect(readFileSync(r.dist, "utf8")).toBe("KEEP ME");
  const d2 = tmp();
  const target = join(d2, "outside");
  writeFileSync(target, "TARGET");
  const r2 = firstUse({ body: "exit 1", before: (d) => { symlinkSync(target, d); } });
  expect(r2.threw).toBeNull();
  expect(existsSync(r2.dist)).toBe(true);
  expect(readFileSync(target, "utf8")).toBe("TARGET");
  const missingTarget = join(d2, "missing-target");
  const r3 = firstUse({ body: "exit 1", before: (d) => { symlinkSync(missingTarget, d); } });
  expect(r3.threw).toBeNull();
  expect(readlinkSync(r3.dist)).toBe(missingTarget);
});

test("first_use_probe_error_stops_without_running_build: a non-ENOENT error inspecting dist stops instead of treating dist as absent", () => {
  const dir = tmp();
  const web = join(dir, "web");
  const dist = join(web, "x".repeat(300));
  mkdirSync(join(web, "src"), { recursive: true });
  const bin = join(dir, "bin");
  mkdirSync(bin);
  const calls = join(dir, "calls");
  writeFileSync(join(bin, "bun"), `#!/bin/sh\necho "$*" >> ${JSON.stringify(calls)}\nexit 1\n`, { mode: 0o755 });
  const logs: string[] = [];
  const path = process.env.PATH;
  process.env.PATH = `${bin}:${path}`;
  let threw: unknown = null;
  try { buildAguiIfMissing((m) => logs.push(m), dist, web); } catch (e) { threw = e; } finally { process.env.PATH = path; }
  expect(threw).toBeNull();
  expect(existsSync(calls)).toBe(false);
  expect(logs.some((l) => /ENAMETOOLONG|name too long/i.test(l))).toBe(true);
});

test("first_use_symlink_to_unbuilt_dir_builds: a dist symlink pointing to an unbuilt writable directory builds and cleans only new files on failure", () => {
  const realDir = join(tmp(), "real-dist");
  mkdirSync(realDir, { recursive: true });
  const r = firstUse({
    body: `printf '%s\\n' '${PAGE}' > dist/index.html; printf '[]\\n' > dist/.agui-sources`,
    before: (d) => { symlinkSync(realDir, d); },
  });
  expect(r.threw).toBeNull();
  expect(existsSync(r.calls)).toBe(true);
  expect(readlinkSync(r.dist)).toBe(realDir);
  expect(readFileSync(join(realDir, "index.html"), "utf8")).toContain("<title>page</title>");

  const failDir = join(tmp(), "fail-dist");
  mkdirSync(failDir, { recursive: true });
  writeFileSync(join(failDir, "keep.txt"), "KEEP");
  const r2 = firstUse({
    body: "echo partial > dist/partial.js; exit 1",
    before: (d) => { symlinkSync(failDir, d); },
  });
  expect(r2.threw).toBeNull();
  expect(readlinkSync(r2.dist)).toBe(failDir);
  expect(readFileSync(join(failDir, "keep.txt"), "utf8")).toBe("KEEP");
  expect(existsSync(join(failDir, "partial.js"))).toBe(false);
});

test("first_use_dangling_index_clears_stale_marker: a dangling index.html symlink does not count as an existing page", () => {
  const r = firstUse({
    body: "exit 1",
    before: (d) => {
      mkdirSync(d, { recursive: true });
      writeFileSync(join(d, ".agui-sources"), "[]");
      symlinkSync(join(d, "missing.html"), join(d, "index.html"));
    },
  });
  expect(r.threw).toBeNull();
  expect(existsSync(r.calls)).toBe(true);
  expect(existsSync(join(r.dist, ".agui-sources"))).toBe(false);
});

test("first_use_transient_lstat_error_preserves_existing_dist: a transient EIO during lstat stops and never deletes an existing dist", () => {
  const dir = tmp();
  const web = join(dir, "web");
  const dist = join(web, "dist");
  mkdirSync(join(web, "src"), { recursive: true });
  mkdirSync(dist, { recursive: true });
  writeFileSync(join(dist, "keep.txt"), "KEEP");
  const bin = join(dir, "bin");
  mkdirSync(bin);
  const calls = join(dir, "calls");
  writeFileSync(join(bin, "bun"), `#!/bin/sh\necho "$*" >> ${JSON.stringify(calls)}\nexit 1\n`, { mode: 0o755 });
  const logs: string[] = [];
  const path = process.env.PATH;
  process.env.PATH = `${bin}:${path}`;
  const failIo = () => { throw Object.assign(new Error("EIO: transient i/o error"), { code: "EIO" }); };
  let threw: unknown = null;
  try { buildAguiIfMissing((m) => logs.push(m), dist, web, failIo); } catch (e) { threw = e; } finally { process.env.PATH = path; }
  expect(threw).toBeNull();
  expect(existsSync(calls)).toBe(false);
  expect(readFileSync(join(dist, "keep.txt"), "utf8")).toBe("KEEP");
  expect(logs.some((l) => /EIO/.test(l))).toBe(true);
});

test("first_use_marker_present_skips_build: dist/.agui-sources and dist/index.html mean built, so bun never runs", () => {
  const r = firstUse({ body: "exit 1", before: (d) => { mkdirSync(d, { recursive: true }); writeFileSync(join(d, ".agui-sources"), "[]"); writeFileSync(join(d, "index.html"), PAGE); } });
  expect(r.threw).toBeNull();
  expect(existsSync(r.calls)).toBe(false);
  expect(r.logs).toEqual([]);
});

test("first_use_marker_without_page_rebuilds: a leftover .agui-sources with no index.html rebuilds on next foreground launch", () => {
  const r = firstUse({
    body: `mkdir -p dist; printf '%s\\n' '${PAGE}' > dist/index.html; printf '[]\\n' > dist/.agui-sources`,
    before: (d) => { mkdirSync(d, { recursive: true }); writeFileSync(join(d, ".agui-sources"), "[]"); },
  });
  expect(r.threw).toBeNull();
  expect(existsSync(r.calls)).toBe(true);
  expect(existsSync(join(r.dist, "index.html"))).toBe(true);
  expect(readFileSync(join(r.dist, "index.html"), "utf8")).toContain("<title>page</title>");
});

test("first_use_read_only_prefix_skips_build_and_names_cause: a read-only install prefix logs the cause and never runs bun", () => {
  const dir = tmp();
  const web = join(dir, "web");
  const dist = join(web, "dist");
  mkdirSync(join(web, "src"), { recursive: true });
  chmodSync(web, 0o555);
  cleanups.push(() => chmodSync(web, 0o755));
  const bin = join(dir, "bin");
  mkdirSync(bin);
  const calls = join(dir, "calls");
  writeFileSync(join(bin, "bun"), `#!/bin/sh\necho "$*" >> ${JSON.stringify(calls)}\nexit 1\n`, { mode: 0o755 });
  const logs: string[] = [];
  const path = process.env.PATH;
  process.env.PATH = `${bin}:${path}`;
  let threw: unknown = null;
  try { buildAguiIfMissing((m) => logs.push(m), dist, web); } catch (e) { threw = e; } finally { process.env.PATH = path; }
  expect(threw).toBeNull();
  expect(existsSync(calls)).toBe(false);
  expect(logs.some((l) => /read-only/i.test(l))).toBe(true);
  expect(logs.every((l) => !/bun run build/.test(l))).toBe(true);
});

function spawnAguiFn(fnName: "buildAguiIfMissing" | "rebuildAguiIfStale", dist: string, web: string, bin: string, extra: Record<string, string> = {}) {
  const code = `import { ${fnName} } from ${JSON.stringify(SERVER)}; ${fnName}((m) => console.error(m), ${JSON.stringify(dist)}, ${JSON.stringify(web)});`;
  return Bun.spawn([process.execPath, "-e", code], {
    env: { ...process.env, PATH: `${bin}:${process.env.PATH}`, ...extra },
    stdout: "pipe", stderr: "pipe",
  });
}

test("first_use_concurrent_launches_build_once: two launches against an empty dist build once and serve /agui/", async () => {
  const dir = tmp();
  const web = join(dir, "web");
  const dist = join(web, "dist");
  mkdirSync(join(web, "src"), { recursive: true });
  writeFileSync(join(web, "index.html"), PAGE);
  const bin = join(dir, "bin");
  mkdirSync(bin);
  const builds = join(dir, "builds");
  writeFileSync(join(bin, "bun"), [
    "#!/bin/sh",
    '[ "$1" = run ] || exit 0',
    `echo "$$" >> ${JSON.stringify(builds)}`,
    "sleep 0.3",
    "mkdir -p dist",
    `printf '%s\\n' '${PAGE}' > dist/index.html`,
    "printf '[]\\n' > dist/.agui-sources",
    "",
  ].join("\n"), { mode: 0o755 });
  const a = spawnAguiFn("buildAguiIfMissing", dist, web, bin);
  const b = spawnAguiFn("buildAguiIfMissing", dist, web, bin);
  expect(await Promise.all([a.exited, b.exited])).toEqual([0, 0]);
  const ran = readFileSync(builds, "utf8").trim().split("\n").filter(Boolean);
  expect(ran).toHaveLength(1);
  const s = startServer({ onIdle: () => {}, port: 0, token: "t".repeat(64), aguiDist: dist, aguiWeb: web, env: { PATH: process.env.PATH, HOME: dir, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000" } });
  cleanups.push(() => s.stop());
  const r = await fetch(`http://127.0.0.1:${s.port}/agui/`);
  expect(r.status).toBe(200);
  expect(await r.text()).toContain("<title>page</title>");
});

const RACE_STUB = [
  "#!/bin/sh",
  '[ "$1" = run ] || exit 0',
  'if [ "$FIRST_BUILD_ROLE" = winner ]; then',
  "  sleep 0.15",
  "  mkdir -p dist",
  "  printf '%s\\n' '<!doctype html><title>WINNER</title>' > dist/index.html",
  "  sleep 0.35",
  "  printf '[]\\n' > dist/.agui-sources",
  "  exit 0",
  "fi",
  "sleep 0.25",
  "exit 1",
  "",
].join("\n");

test("first_use_failed_launch_keeps_other_dist: a failed build in one launch leaves the other launch's dist intact", async () => {
  const dir = tmp();
  const web = join(dir, "web");
  const dist = join(web, "dist");
  mkdirSync(join(web, "src"), { recursive: true });
  const bin = join(dir, "bin");
  mkdirSync(bin);
  writeFileSync(join(bin, "bun"), RACE_STUB, { mode: 0o755 });
  const winner = spawnAguiFn("buildAguiIfMissing", dist, web, bin, { FIRST_BUILD_ROLE: "winner" });
  const loser = spawnAguiFn("buildAguiIfMissing", dist, web, bin, { FIRST_BUILD_ROLE: "loser" });
  expect(await Promise.all([winner.exited, loser.exited])).toEqual([0, 0]);
  expect(existsSync(join(dist, "index.html"))).toBe(true);
  expect(readFileSync(join(dist, "index.html"), "utf8")).toContain("WINNER");
  expect(existsSync(join(dist, ".agui-sources"))).toBe(true);
});

test("service_rebuild_concurrent_with_first_use_keeps_built_page: a --service rebuild racing a failing first-use launch keeps a served page", async () => {
  const dir = tmp();
  const web = join(dir, "web");
  const dist = join(web, "dist");
  mkdirSync(join(web, "src"), { recursive: true });
  writeFileSync(join(web, "index.html"), PAGE);
  const bin = join(dir, "bin");
  mkdirSync(bin);
  writeFileSync(join(bin, "bun"), RACE_STUB, { mode: 0o755 });
  const svc = spawnAguiFn("rebuildAguiIfStale", dist, web, bin, { FIRST_BUILD_ROLE: "winner" });
  const fg = spawnAguiFn("buildAguiIfMissing", dist, web, bin, { FIRST_BUILD_ROLE: "loser" });
  expect(await Promise.all([svc.exited, fg.exited])).toEqual([0, 0]);
  expect(existsSync(join(dist, "index.html"))).toBe(true);
  expect(readFileSync(join(dist, "index.html"), "utf8")).toContain("WINNER");
  const s = startServer({ onIdle: () => {}, port: 0, token: "t".repeat(64), aguiDist: dist, aguiWeb: web, env: { PATH: process.env.PATH, HOME: dir, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000" } });
  cleanups.push(() => s.stop());
  const r = await fetch(`http://127.0.0.1:${s.port}/agui/`);
  expect(r.status).toBe(200);
  expect(await r.text()).toContain("WINNER");
});

test("first_use_agui_flag_failed_build_shows_missing_page: --agui with a failed build lands on the missing-page text, not config", async () => {
  const dir = tmp();
  const home = join(dir, "home");
  const web = join(dir, "web");
  mkdirSync(join(web, "src"), { recursive: true });
  mkdirSync(home, { recursive: true });
  const bin = join(dir, "bin");
  mkdirSync(bin);
  writeFileSync(join(bin, "bun"), "#!/bin/sh\nexit 1\n", { mode: 0o755 });
  const p = Bun.spawn([process.execPath, SERVER, "--build-if-missing", "--agui", "--port", "0"], {
    env: { ...process.env, HOME: home, PATH: `${bin}:${process.env.PATH}`, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_AGUI_WEB: web },
    stdout: "pipe", stderr: "pipe",
  });
  cleanups.push(() => p.kill());
  const line = await readUrlLine(p.stdout);
  expect(line).toMatch(/^http:\/\/127\.0\.0\.1:\d+\/agui\/#t=[0-9a-f]{64}$/);
  const base = line.split("/agui/")[0];
  const r = await fetch(`${base}/agui/`);
  expect(r.status).toBe(404);
  const html = await r.text();
  expect(html).toContain("The AG-UI page is not built");
  expect(html).toContain("bun run build");
  p.kill();
  await p.exited;
});

test("service: two starts on one token file serve the same token, and the file is mode 600", async () => {
  const home = tmp();
  const a = await launch(home);
  expect((await fetch(`${a.base}/api/feed`, { headers: { "X-Himmel-Token": a.token } })).status).toBe(200);
  a.p.kill(); await a.p.exited;
  const b = await launch(home);
  expect(b.token === a.token).toBe(true);
  const file = join(home, ".himmel", "state", "ui-token");
  expect(statSync(file).mode & 0o777).toBe(0o600);
  expect((await fetch(`${b.base}/api/feed`, { headers: { "X-Himmel-Token": a.token } })).status).toBe(200);
  expect((await fetch(`${b.base}/api/feed`)).status).toBe(401);
});

test("service: a start writes neither the token nor any 64-character hex value to stdout or stderr", async () => {
  const home = tmp();
  const p = spawnService(home);
  cleanups.push(() => p.kill());
  const [first, whole] = p.stdout.tee();
  const out = new Response(whole).text();
  const err = new Response(p.stderr).text();
  const base = /^http:\/\/127\.0\.0\.1:\d+/.exec(await readUrlLine(first))?.[0] ?? "";
  expect(base !== "").toBe(true);
  const token = readFileSync(join(home, ".himmel", "state", "ui-token"), "utf8").trim();
  expect((await fetch(`${base}/api/feed`, { headers: { "X-Himmel-Token": token } })).status).toBe(200);
  p.kill(); await p.exited;
  const seen = [await out, await err].map((text) => ({
    token: text.split(token).length - 1,
    hex: text.match(/[0-9a-f]{64}/gi)?.length ?? 0,
  }));
  expect(seen).toEqual([{ token: 0, hex: 0 }, { token: 0, hex: 0 }]);
});

test("without --service a start still prints a link holding a 64-character token", async () => {
  const p = spawnServer(tmp(), []);
  cleanups.push(() => p.kill());
  expect(/^http:\/\/127\.0\.0\.1:\d+\/#t=[0-9a-f]{64}&page=(?:status|config)$/.test(await readUrlLine(p.stdout))).toBe(true);
});

test("service: a token file that is group-readable or a symlink is refused, and the server does not start", async () => {
  const home = tmp();
  const dir = join(home, ".himmel", "state");
  mkdirSync(dir, { recursive: true });
  const file = join(dir, "ui-token");
  writeFileSync(file, "a".repeat(64) + "\n");
  chmodSync(file, 0o644);
  const loose = spawnService(home);
  expect(await loose.exited).not.toBe(0);
  expect(await new Response(loose.stderr).text()).toMatch(/mode 600/);
  rmSync(file);
  writeFileSync(join(home, "real"), "b".repeat(64) + "\n", { mode: 0o600 });
  symlinkSync(join(home, "real"), file);
  const link = spawnService(home);
  expect(await link.exited).not.toBe(0);
  expect(await new Response(link.stderr).text()).toMatch(/symlink/);
});

test("service: the idle window never shuts the server down", async () => {
  const { p } = await launch(tmp(), { CONFIG_UI_IDLE_MS: "300" });
  expect(await Promise.race([p.exited, sleep(1200).then(() => "alive")])).toBe("alive");
});

const CHIEF = "HIMMEL-nextleg-2026-10-16BF-roadmap-chief";
test("board: the JSON beside the console doc is served, and a rewrite reaches the next GET", async () => {
  const dir = tmp();
  const handovers = join(dir, "handovers");
  const bucket = join(handovers, "op", "himmel");
  mkdirSync(bucket, { recursive: true });
  writeFileSync(join(bucket, `${CHIEF}.md`), "# console\n");
  const token = "t".repeat(64);
  const s = startServer({ onIdle: () => {}, port: 0, token, env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000", HANDOVER_DIR: handovers, HOME: dir } });
  cleanups.push(() => s.stop());
  const get = () => fetch(`http://127.0.0.1:${s.port}/api/agui/board?console=${CHIEF}`, { headers: { "X-Himmel-Token": token } });
  const file = join(bucket, `${CHIEF}.board.json`);
  writeFileSync(file, JSON.stringify({ schema: "himmel.board/1", console: { name: "one" }, note: "RETASK BF-N2392-ff831841" }));
  const first = await get();
  expect(first.status).toBe(200);
  const one = await first.json();
  expect(one.console.name).toBe("one");
  expect(JSON.stringify(one)).not.toContain("BF-N2392-ff831841");
  writeFileSync(file, JSON.stringify({ schema: "himmel.board/1", console: { name: "two" } }));
  expect((await (await get()).json()).console.name).toBe("two");
});
