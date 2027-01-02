// Promise: the first answer of the Status page never waits for GitHub or for the open questions; it says which of the two is still being read and shows
// no number that rests on it. A failed read stays failed. A page without content gets the last known answer, also from before a restart.
import { test, expect, afterEach, beforeEach } from "bun:test";
import { execFileSync, spawn } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { gunzipSync, gzipSync } from "node:zlib";
import { startServer } from "../server";
import type { StatusModel } from "../status-types";
import { breakdown } from "../public/status-breakdown.js";
import { ticketPage } from "../public/status-ticket.js";
import { live } from "../public/status-live.js";
import { waves } from "../public/status-waves.js";
import { statusPage } from "../public/status-page.js";
import { sourceLine } from "../public/status.js";
import { bellPanel, fleetHealth, loadNeeds, needsLine, needsPage } from "../public/status-notes.js";
import fixture from "./fixtures/status-model.json";
// @ts-ignore the fixture is plain ESM
import { seedSources, seedStatusDb } from "../../state/tests/status-fixture.mjs";

const TOKEN = "t".repeat(64), LIMIT_MS = 1000;
const undo: (() => void)[] = [];
afterEach(() => { while (undo.length) undo.pop()!(); });
const stop = (group: number) => { try { process.kill(-group, "SIGKILL"); } catch { return; } };

/** A GitHub and an open-questions read that answer only after release(): the gh stand-in waits for a file, the chief document is a named pipe. */
function boot(o: { gh?: string; now?: Date } = {}) {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), "status-first-")), db = seedStatusDb(dir, { ...(o.now ? { now: o.now } : {}) }), src = seedSources(dir, { ...(o.now ? { now: o.now } : {}) });
  mkdirSync(join(dir, "handover"));
  const gate = join(dir, "release"), gh = join(dir, "gh-slow"), doc = join(dir, "x-HANDOFF.md");
  writeFileSync(gh, `#!/bin/sh\nwhile [ ! -e '${gate}' ]; do [ -d '${dir}' ] || exit 1; sleep 0.1; done\n${o.gh ?? `exec '${db.env.GH_CMD}' "$@"`}\n`, { mode: 0o755 });
  execFileSync("mkfifo", [doc]);
  writeFileSync(join(src.bucket, "x-HANDOFF.md"), "## Open operator items\n\n- PROJ-4: choose the name\n");
  const writer = spawn("sh", ["-c", `while [ ! -e '${gate}' ]; do sleep 0.1; done; while :; do printf '## Live state\\n' > '${doc}'; sleep 0.2; done`], { detached: true, stdio: "ignore" });
  undo.push(() => { stop(writer.pid!); rmSync(dir, { recursive: true, force: true }); });
  const env: Record<string, string | undefined> = {
    PATH: process.env.PATH, HANDOVER_DIR: join(dir, "handover"), CONFIG_UI_IDLE_MS: "60000", HIMMEL_STATUS_OPERATOR_VIEW: "on", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), HIMMEL_SECRETS_KEYRING: "off", HIMMEL_CONFIG_DIR: join(dir, "conf"),
    HIMMEL_FLEET_T3_DB_TTL_MS: "0", ...db.env, ...src.env, GH_CMD: gh, HIMMEL_CHIEF_DOC: doc,
  };
  const clock = { ahead: 0 };
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env, now: () => Date.now() + clock.ahead });
  undo.push(() => s.stop());
  const asker = (port: number) => (query = "", headers: Record<string, string> = {}, signal?: AbortSignal) => fetch(`http://127.0.0.1:${port}/api/status${query}`, { headers: { "x-himmel-token": TOKEN, ...headers }, signal });
  const ask = asker(s.port!);
  const restart = (other: Record<string, string> = {}) => {
    s.stop();
    const next = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { ...env, ...other } });
    undo.push(() => next.stop());
    return asker(next.port!);
  };
  const model = async () => (await ask()).json() as Promise<StatusModel>;
  const settled = async () => {
    for (const end = performance.now() + 4000; performance.now() < end;) {
      const m = await model();
      if (!m.owed.reading) return m;
    }
    throw new Error("still being read after 4 s");
  };
  return { ask, model, settled, clock, restart, home: env.HOME!, release: () => writeFileSync(gate, ""), gate, origin: `http://127.0.0.1:${s.port}` };
}
const compared = (m: StatusModel) => [m.tickets.map((t) => ({ ...t, sessions: t.sessions.map((s) => s.threadId) })), m.counts, m.stages, m.asks, m.notReady.map((i) => i.text), m.notes, m.owed];
const unreadStages = (m: StatusModel) => m.stages.filter((s) => s.unread).map((s) => s.id);

test("13445: the first answer does not wait for GitHub or the questions, and marks both", async () => {
  const now = new Date();
  const b = boot({ now }), from = performance.now(), first = await b.ask("", {}, AbortSignal.timeout(LIMIT_MS)), took = performance.now() - from, m = await first.json() as StatusModel;
  console.log(`first answer: ${Math.round(took)} ms`);
  expect(took).toBeLessThan(LIMIT_MS);
  expect(m.sources.github).toEqual({ state: "reading", stale: false });
  expect(m.owed.reading).toEqual(["github", "questions"]);
  expect(unreadStages(m)).toEqual(["review", "checks", "go"]);
  expect(m.stages.filter((s) => s.unread).flatMap((s) => s.steps.map((x) => x.count)).every((c) => c === null)).toBe(true);
  expect(m.tickets.flatMap((t) => t.prs).map((p) => p.ci)).toEqual(["unknown", "unknown"]);
  expect(m.counts.ciUnknown).toBe(0);
  expect(m.notes.map((n) => n.id)).not.toContain("unowned-prs");

  const etag = first.headers.get("etag")!;
  b.release();
  const done = await b.settled();
  expect([done.sources.github.state, done.owed.reading, unreadStages(done)]).toEqual(["ok", undefined, []]);
  expect(done.notReady.map((i) => i.text)).toContain("Choose the name");
  expect((await b.ask("", { "if-none-match": etag })).status).toBe(200);
  const fast = boot({ now });
  fast.release();
  expect(compared(await fast.settled())).toEqual(compared(done));
});

test("13445 control: a failing GitHub ends as failed, and stays failed while it is read again", async () => {
  const b = boot({ gh: "echo 'HTTP 502: bad gateway' >&2; exit 1" });
  expect((await b.model()).sources.github.state).toBe("reading");
  b.release();
  const m = await b.settled();
  expect([m.sources.github.state, m.sources.github.reason]).toEqual(["error", "HTTP 502: bad gateway"]);
  rmSync(b.gate);
  b.clock.ahead = 60 * 60_000;
  const later = await b.model();
  expect(later.sources.github.state).toBe("error");
  expect(later.owed.reading ?? []).not.toContain("github");
});

test("13445 control: a failing questions program marks the list, not a read still going on", async () => {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), "status-first-asks-")), bucket = join(dir, "handover", "someone", "himmel");
  mkdirSync(bucket, { recursive: true });
  writeFileSync(join(bucket, "owed.jsonl"), "");
  const env = {
    PATH: process.env.PATH, HANDOVER_DIR: join(dir, "handover"), CONFIG_UI_IDLE_MS: "60000", HIMMEL_STATUS_OPERATOR_VIEW: "on", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), HIMMEL_SECRETS_KEYRING: "off", HIMMEL_CONFIG_DIR: join(dir, "conf"),
    ...seedStatusDb(dir, { absent: true }).env, HIMMEL_JIRA_MIRROR: join(dir, "none"), HIMMEL_REPO: join(dir, "none"), T3CODE_HOME: join(dir, "none"), GH_REPO: "o/n",
  };
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env });
  undo.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  const owed = async () => ((await (await fetch(`http://127.0.0.1:${s.port}/api/status?part=needs`, { headers: { "x-himmel-token": TOKEN } })).json()) as StatusModel).owed;
  expect((await owed()).reading).toContain("questions");
  let got = await owed();
  for (const end = performance.now() + 4000; got.reading && performance.now() < end;) got = await owed();
  expect(got).toEqual({ state: "ok", outsideMissing: true });
});

class El {
  children: (El | string)[] = []; dataset: Record<string, string> = {}; attrs: Record<string, string> = {}; styles: Record<string, string> = {}; className = "";
  value = ""; type = ""; href = ""; disabled = false; title = ""; onclick?: (() => void) | null;
  readonly style = { setProperty: (k: string, v: string) => { this.styles[k] = v; } };
  readonly classList = { add: (c: string) => { this.className += ` ${c}`; } };
  constructor(readonly tag: string) {}
  append(...kids: (El | string)[]) { this.children.push(...kids.filter((k) => k !== "")); }
  replaceChildren(...kids: (El | string)[]) { this.children = kids; }
  remove() { this.children = []; }
  setAttribute(k: string, v: string) { this.attrs[k] = v; }
  get lastChild() { return this.children.at(-1) as El; }
  set textContent(v: string) { this.children = [v]; }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  find(want: (el: El) => boolean): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [...(want(c) ? [c] : []), ...c.find(want)])); }
  cls(name: string) { return this.find((e) => e.className.split(" ").includes(name)); }
  querySelector(selector: string) { return this.find((e) => e.tag === selector)[0] ?? null; }
}
const g = globalThis as any, before = { document: g.document, raf: g.requestAnimationFrame, fetch: g.fetch };
beforeEach(() => { g.document = { createElement: (tag: string) => new El(tag), createElementNS: (_: string, tag: string) => new El(tag) }; g.requestAnimationFrame = () => 0; });
afterEach(() => { g.document = before.document; g.requestAnimationFrame = before.raf; g.fetch = before.fetch; });

const UNREAD = ["review", "checks", "go"], DASH = "– still being read";
const marked = {
  ...fixture.model, closed: fixture.closed.tickets, more: {}, chain: null,
  stages: fixture.model.stages.map((s) => (UNREAD.includes(s.id) ? { ...s, unread: true, steps: s.steps.map((x) => ({ ...x, count: null })) } : s)),
  sources: { ...fixture.model.sources, github: { state: "reading", stale: false } },
  owed: { state: "ok", reading: ["github", "questions"] },
};
const go = () => {};
const first = (el: El) => el.find((e) => e.tag === "b")[0].textContent;
const dashed = (root: El, cls: string) => root.cls(cls).filter((h) => first(h) === DASH).length;

test("13445 Breakdown: an unread stage has a dash for its total, its steps and its row cells", () => {
  const el = breakdown(marked, {}, go) as unknown as El;
  for (const head of el.cls("w21-sh")) expect([head.dataset.stage, first(head) === DASH]).toEqual([head.dataset.stage, UNREAD.includes(head.dataset.stage)]);
  const cells = el.cls("w21-c").filter((c) => UNREAD.includes(c.dataset.stage));
  expect(cells.length).toBeGreaterThan(0);
  for (const cell of cells) expect(cell.textContent).toBe(DASH);
  const steps = el.find((e) => UNREAD.includes((e.dataset.step ?? "").split("/")[0]) && !e.className.includes("w21-nf"));
  expect(steps.length).toBeGreaterThan(0);
  for (const s of steps) expect(first(s)).toBe(DASH);
  const empty = marked.stages.filter((x) => x.unread).flatMap((x) => x.steps.map((y) => y.id)).find((id) => !marked.tickets.some((t) => t.step === id))!;
  expect((breakdown(marked, { step: empty }, go) as unknown as El).textContent).toContain("The checks are still being read.");
});

test("13445 Breakdown: with an unread step picked, a list that holds tickets gives no number", () => {
  const read = marked.tickets.find((t) => !UNREAD.includes(t.step.split("/")[0]))!, unread = marked.stages.find((x) => x.unread)!.steps[0].id;
  const el = breakdown(marked, { step: `${read.step},${unread}` }, go) as unknown as El;
  const caps = el.cls("w21-cap");
  expect(caps.length).toBeGreaterThan(0);
  for (const c of caps) expect(c.children.filter((k) => typeof k === "string")).toEqual([]);
});

test("13445 Live: an unread stage has a dash, and its ticket spans the unread stages", () => {
  const el = live(marked, {}, go) as unknown as El;
  expect(dashed(el, "w21-sh")).toBe(3);
  expect(el.cls("w21-pill").filter((p) => p.styles["grid-column"] === "span 3").length).toBeGreaterThan(0);
});

test("13445 Waves: the head over the waves has the same dashes", () => {
  expect(dashed(waves(marked, {}, go) as unknown as El, "w21-sh")).toBe(3);
});

/** A ticket with an open pull request, as the server marks it before GitHub has answered, waiting on a ticket not started. */
const unasked = () => {
  const t = marked.tickets.find((x) => x.prs?.length && !x.step.startsWith("done/"))!, other = marked.tickets.find((x) => x.step.startsWith("todo/") && x.key !== t.key)!;
  const tickets = marked.tickets.map((x) => (x.key === t.key ? { ...x, step: "checks/unknown", blockedBy: [other.key], prs: x.prs!.map((p) => ({ ...p, step: "checks/unknown", ci: "unknown" })) } : x));
  return { key: t.key, other: other.key, model: { ...marked, tickets } };
};

test("13445 Ticket page: an unread ticket spans the unread stages and no check state is said", () => {
  const { key, model } = unasked(), el = ticketPage(model, { t: key }, go) as unknown as El;
  expect(el.cls("w21-lad").filter((c) => c.className.split(" ").includes("w21-cur")).map((c) => c.dataset.stage)).toEqual(UNREAD);
  expect(el.cls("w21-f").filter((r) => r.className.split(" ").includes("w21-cur"))).toEqual([]);
  expect(el.textContent).not.toContain("checks not known");
  expect(el.textContent).not.toContain("no source says");
});

test("13445 Waves card: an unread ticket has a dash for its stage mark", () => {
  const { key, other, model } = unasked(), cards = (waves(model, {}, go) as unknown as El).cls("w21-nd");
  const card = (k: string) => cards.find((c) => c.dataset.ticket === k)!;
  expect([card(key).cls("w21-sw").length, card(key).textContent.includes(DASH)]).toEqual([0, true]);
  expect(card(other).cls("w21-sw").length).toBe(1);
});

/** A tab that opens the Status page at this address, without a browser. */
function tab(hash: string) {
  const host = Object.assign(new El("section"), { addEventListener() {}, removeEventListener() {}, contains: () => false, querySelector: () => null, querySelectorAll: () => [] });
  const world = { location: { hash, pathname: "/", search: "" }, history: { replaceState() {}, pushState() {} }, localStorage: { getItem: () => null, setItem() {} }, scrollX: 0, scrollY: 0, scrollTo() {}, addEventListener() {}, removeEventListener() {} };
  const was = Object.keys(world).map((n) => [n, Object.getOwnPropertyDescriptor(g, n)] as const);
  for (const [n, value] of Object.entries(world)) Object.defineProperty(g, n, { value, configurable: true, writable: true });
  undo.push(() => { for (const [n, d] of was) { if (d) Object.defineProperty(g, n, d); else delete g[n]; } });
  Object.assign(g.document, { getElementById: () => host, addEventListener() {}, removeEventListener() {}, visibilityState: "visible", activeElement: null });
  return host;
}

test("13445 the progress bar of the page keeps every ticket, and says of the unread stages only that they are not read yet", async () => {
  const b = boot(), host = tab("#/status?view=breakdown");
  const first = await b.model(), all = first.counts.total;
  g.fetch = (url: string, init: RequestInit) => before.fetch(new URL(url, b.origin), init);
  const status = statusPage({ token: TOKEN, onNeeds: () => {} });
  undo.push(status.mount());
  const parts = () => host.cls("w21-prog")[0].children.map((x) => (x as El).attrs["aria-label"]), widths = () => host.cls("w21-prog")[0].children.reduce((n, x) => n + parseInt((x as El).styles.flex), 0);
  await status.load();
  expect(first.stages.filter((s) => s.unread).flatMap((s) => s.steps).every((x) => x.count === null)).toBe(true);
  expect(parts().filter((p) => p.includes("not read yet"))).toEqual(["Pull request open: not read yet"]);
  expect(widths()).toBe(all);
  b.release();
  expect((await b.settled()).counts.total).toBe(all);
  await status.load();
  expect(parts().join()).not.toContain("not read yet");
  expect(widths()).toBe(all);
});

test("13445 the page names what is still being read, and no list passes for complete", () => {
  const src = sourceLine(marked, {}, Date.now(), "") as unknown as El;
  expect(src.textContent).toContain("The GitHub check results are still being read.");
  expect(src.textContent).toContain("The open questions are still being read.");
  const needs = { asks: [], notReady: [], notes: [], owed: marked.owed };
  const page = needsPage(needs) as unknown as El, health = fleetHealth(needs) as unknown as El, bell = bellPanel(needs, null, go) as unknown as El;
  for (const el of [page, bell]) expect(el.textContent).toContain("The open questions are still being read.");
  expect(page.textContent).not.toContain("Nothing needs you");
  expect(bell.textContent).not.toContain("Nothing new");
  expect(health.textContent).toContain("GitHub is still being read.");
  expect(health.textContent).not.toContain("nothing to look at");
  expect(needsLine({ ...needs, asks: [{ id: "a" }] })).toBe("");
});

test("13445 the bell asks again until the questions are read", async () => {
  const answers = [{ asks: [], notReady: [], notes: [], owed: { state: "ok", reading: ["questions"] } }, { asks: [], notReady: [], notes: [], owed: { state: "ok" } }];
  g.fetch = async () => Response.json(answers.shift());
  expect((await loadNeeds("token")).owed).toEqual({ state: "ok" });
  expect(answers).toEqual([]);
});

/** Every later read of the git history waits for release(). */
function slowGit() {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), "status-git-")), gate = join(dir, "release"), path = process.env.PATH!, real = Bun.which("git")!;
  writeFileSync(join(dir, "git"), `#!/bin/sh\ncase " $* " in *" log "*) : > '${dir}/begun'; while [ ! -e '${gate}' ]; do [ -d '${dir}' ] || exit 1; sleep 0.05; done ;; esac\nexec '${real}' "$@"\n`, { mode: 0o755 });
  process.env.PATH = `${dir}:${path}`;
  undo.push(() => { process.env.PATH = path; rmSync(dir, { recursive: true, force: true }); });
  return { release: () => writeFileSync(gate, ""), begun: () => existsSync(join(dir, "begun")) };
}
const keep = (file: string, change: object) => writeFileSync(file, gzipSync(JSON.stringify({ ...JSON.parse(gunzipSync(Buffer.from(readFileSync(file, "utf8"), "base64")).toString()), ...change })).toString("base64"));
const LAST = { "x-himmel-last-known": "1" };

test("14990 after a restart a page without content gets the last known answer at once, and every other read waits for the fresh one", async () => {
  const one = boot();
  one.release();
  const known = await one.settled(), file = join(one.home, ".himmel/state/ui-status-last");
  expect(statSync(file).mode & 0o777).toBe(0o600);
  const { release } = slowGit(), two = one.restart(), from = performance.now(), r = await two("", LAST), took = performance.now() - from;
  console.log(`last known answer: ${Math.round(took)} ms`);
  expect(took).toBeLessThan(LIMIT_MS);
  expect(Date.parse(r.headers.get("x-himmel-last-known")!)).toBe(Date.parse(((await r.json()) as StatusModel).generatedAt));
  expect((await (await two(`?version=${known.version!.name}`, LAST)).json() as StatusModel).tickets.map((t) => t.key)).toEqual(known.tickets.map((t) => t.key));
  const waits = async (ask: typeof two, query: string, headers: Record<string, string>) => await ask(query, headers, AbortSignal.timeout(800)).then(() => "answered", () => "waits");
  expect(await waits(two, "", {})).toBe("waits");
  expect(await waits(two, "?version=v0.0.1", LAST)).toBe("waits");
  expect(await waits(one.restart({ HIMMEL_STATUS_OPERATOR_VIEW: "off" }), "", LAST)).toBe("waits");
  release();
  const fresh = await two("", LAST);
  expect([fresh.status, fresh.headers.get("x-himmel-last-known")]).toEqual([200, null]);
});

test("14990 where the last answer took a second or more, the last known one goes out before a new one is begun", async () => {
  const one = boot();
  one.release();
  await one.settled();
  keep(join(one.home, ".himmel/state/ui-status-last"), { took: 1_000 });
  const git = slowGit(), ask = one.restart();
  expect((await ask("", LAST)).headers.get("x-himmel-last-known")).not.toBeNull();
  expect(git.begun()).toBe(false);
  git.release();
  expect((await ask()).headers.get("x-himmel-last-known")).toBeNull();
  expect(git.begun()).toBe(true);
});

test("14990 a last known answer with a value that is secret now is not given out", async () => {
  const one = boot();
  one.release();
  const word = (await one.settled()).tickets[0].title;
  slowGit();
  const ask = one.restart({ SHOP_PASSWORD: word });
  expect(await ask("", LAST, AbortSignal.timeout(800)).then((r) => [r.status, r.headers.get("x-himmel-last-known")], () => "waits")).toBe("waits");
});

test("14990 the page shows the last known state with its age, reads again at once, and keeps it until the fresh one is whole", async () => {
  const host = tab("#/status?view=breakdown"), sent: boolean[] = [], old = new Date(Date.now() - 3 * 3_600_000).toISOString();
  let answer: (model: object) => void = () => {};
  g.fetch = async (url: string, init: RequestInit) => {
    if (!/^\/api\/status(\?version=[^&]*)?$/.test(url)) return new Response("", { status: 404 });
    sent.push(new Headers(init.headers).has("x-himmel-last-known"));
    if (sent.length === 1) return Response.json(fixture.model, { headers: { "x-himmel-last-known": old, "x-himmel-sources-at": "{}" } });
    const model = await new Promise<object>((r) => { answer = r; });
    return Response.json(model, { headers: { "x-himmel-sources-at": "{}" } });
  };
  const status = statusPage({ token: TOKEN, onNeeds: () => {} });
  undo.push(status.mount());
  const until = async (ok: () => boolean) => { for (const end = performance.now() + 4000; !ok() && performance.now() < end;) await Bun.sleep(5); expect(ok()).toBe(true); };
  await until(() => sent.length === 2);
  expect(host.textContent).toContain("This is the last known state, 3 hours old. The newest is being read.");
  expect(host.cls("w21-prog").length).toBe(1);
  expect(sent).toEqual([true, false]);
  answer({ ...fixture.model, owed: { state: "ok", reading: ["github"] } });
  await until(() => sent.length === 3);
  expect(host.textContent).toContain("This is the last known state");
  answer(fixture.model);
  await until(() => !host.textContent.includes("last known state"));
  expect(host.cls("w21-prog").length).toBe(1);
});

test("14990 a last known answer that the page cannot draw is not shown, and the first fresh one is, also while a part of it is still being read", async () => {
  const host = tab("#/status?view=breakdown");
  let asked = 0, answer: (r: Response) => void = () => {};
  g.fetch = async (url: string) => {
    if (!/^\/api\/status(\?version=[^&]*)?$/.test(url)) return new Response("", { status: 404 });
    return ++asked === 1 ? Response.json({ version: { name: "v0.9.1" } }, { headers: { "x-himmel-last-known": new Date().toISOString() } }) : new Promise<Response>((r) => { answer = r; });
  };
  undo.push(statusPage({ token: TOKEN, onNeeds: () => {} }).mount());
  for (const end = performance.now() + 2000; asked < 2 && performance.now() < end;) await Bun.sleep(5);
  expect([asked, host.textContent.includes("Reading the status…")]).toEqual([2, true]);
  answer(Response.json({ ...fixture.model, owed: { state: "ok", reading: ["github"] } }, { headers: { "x-himmel-sources-at": "{}" } }));
  for (const end = performance.now() + 2000; !host.cls("w21-prog").length && performance.now() < end;) await Bun.sleep(5);
  expect(host.cls("w21-prog").length).toBe(1);
});
