// Promise: a save from the page that writes the wrong project, an unlisted name or nothing at all goes red here.
// Project settings: the page reads the real `himmelctl config list` of a project and saves through `config set` there.
import { test, expect, afterEach } from "bun:test";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { startServer } from "../server";
import { SettingsError, readChanges, reasonOf, type Page } from "../settings";
// @ts-ignore plain browser ES module, no types
import { choose, putBack, saveChanges, shown, typedForm, undoOf } from "../public/settings.js";
// @ts-ignore plain browser ES module, no types
import { newUi, renderSettings } from "../public/settings-page.js";

const TOKEN = "t".repeat(64);
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

function boot(origin = "https://github.com/someone/game.git", opts: Record<string, unknown> = {}) {
  const dir = mkdtempSync(join(tmpdir(), "settings-save-"));
  const home = join(dir, "home"), game = join(dir, "game");
  mkdirSync(home);
  execFileSync("git", ["init", "-q", game]);
  execFileSync("git", ["-C", game, "remote", "add", "origin", origin]);
  const env = { PATH: process.env.PATH, CONFIG_UI_IDLE_MS: "60000", HOME: home, HIMMEL_LUNA_CONFIG_PATH: join(home, ".himmel", "config.json"), HIMMEL_POLICY_FOLLOWS_HOME: "1", HIMMEL_SECRETS_KEYRING: "off" };
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: resolve(import.meta.dir, "../../.."), projectRoot: game, ...opts,
    env });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  const base = `http://127.0.0.1:${s.port}`;
  const ask = async (init?: RequestInit) => {
    const r = await fetch(base + "/api/settings", { ...init, headers: { "x-himmel-token": TOKEN, ...(init?.headers as Record<string, string>) } });
    return { status: r.status, j: (await r.json().catch(() => ({}))) as Record<string, any> };
  };
  const save = (body: unknown, from = base) => ask({ method: "POST", headers: { "content-type": "application/json", origin: from }, body: JSON.stringify(body) });
  const conf = () => { const f = join(game, ".himmel", "project.conf"); return existsSync(f) ? readFileSync(f, "utf8") : ""; };
  const history = async () => (await (await fetch(base + "/api/settings/history", { headers: { "x-himmel-token": TOKEN } })).json()).rows as Record<string, any>[];
  return { home, game, env, base, ask, save, conf, history };
}
const row = (j: Record<string, any>, path: string) => j.rows.find((r: any) => r.path === path);

test("the settings of a project come with their words and what holds while nobody chose", async () => {
  const h = boot();
  const first = (await h.ask()).j;
  expect(row(first, "commit.tracker").page.options.map((o: any) => o.label)).toEqual(["Jira", "GitHub issues", "A local list", "No tickets"]);
  expect(row(first, "commit.conventional").choice).toBeNull();
  expect(row(first, "commit.conventional").page.default).toBe("on");
  expect(row(first, "commit.ticketIdRequired").page.default).toBe("off");
});

test("Save writes the choices into that project, not into the computer's settings", async () => {
  const h = boot();
  const r = await h.save({ set: { "commit.conventional": "off", "commit.tracker": "github" } });
  expect(r.status).toBe(200);
  expect(r.j.results).toMatchObject([{ path: "commit.tracker", ok: true }, { path: "commit.conventional", ok: true }]);
  expect(row(r.j, "commit.tracker").choice).toBe("github");
  expect(row(r.j, "commit.ticketIdRequired").page.default).toBe("on");
  expect(row(r.j, "commit.conventional").choice).toBe("off");
  expect(h.conf()).toContain("TRACKER=github");
  expect(h.conf()).toContain("CONVENTIONAL_COMMITS=0");
  expect(existsSync(join(h.home, ".himmel", "himmel.conf"))).toBe(false);
});

test("a choice taken back is gone from the project", async () => {
  const h = boot();
  mkdirSync(join(h.game, ".himmel"));
  writeFileSync(join(h.game, ".himmel", "project.conf"), "CONVENTIONAL_COMMITS=0\n");
  const pulls = await h.save({ set: { "commit.conventional": "pull-requests" } });
  expect(row(pulls.j, "commit.conventional").choice).toBe("pull-requests");
  const undone = await h.save({ set: { "commit.conventional": null } });
  expect(row(undone.j, "commit.conventional").choice).toBeNull();
  expect(h.conf()).not.toContain("CONVENTIONAL_COMMITS");
});

test("a project that is not on GitHub is told why it cannot choose GitHub issues", async () => {
  const h = boot("https://example.invalid/game.git");
  const github = row((await h.ask()).j, "commit.tracker").page.options.find((o: any) => o.value === "github");
  expect(github.blocked).toContain("on GitHub");
});

test("a project without tickets cannot ask for a ticket in each commit", async () => {
  const h = boot();
  const none = await h.save({ set: { "commit.tracker": "none" } });
  expect(row(none.j, "commit.ticketIdRequired").page.options.find((o: any) => o.value === "on").blocked).toContain("no ticket to name");
  const before = h.conf();
  const r = await h.save({ set: { "commit.ticketIdRequired": "on" } });
  expect(r.j.results).toMatchObject([{ path: "commit.ticketIdRequired", ok: false, error: expect.stringContaining("needs a tracker") }]);
  expect(h.conf()).toBe(before);
});

test("a choice that cannot be saved does not hold up the other one", async () => {
  const h = boot("https://example.invalid/game.git");
  const r = await h.save({ set: { "commit.tracker": "github", "commit.conventional": "off" } });
  expect(r.j.results[0]).toMatchObject({ path: "commit.tracker", ok: false, error: expect.stringContaining("on GitHub") });
  expect(r.j.results[1]).toMatchObject({ path: "commit.conventional", ok: true });
  expect(h.conf()).not.toContain("TRACKER");
});

test("only names and values of the list are saved, only for a known project, and not for another page", async () => {
  const h = boot();
  expect((await h.save({ set: { "policy.ARMAUTOMERGE": "true" } })).status).toBe(400);
  expect((await h.save({ set: { "commit.conventional": "off", "commit.tracker": "--json" } })).status).toBe(400);
  expect((await h.save({ set: {} })).status).toBe(400);
  expect((await h.save({ project: "../other", set: { "commit.conventional": "off" } })).status).toBe(404);
  const body = JSON.stringify({ set: { "commit.conventional": "off" } });
  for (const headers of [{ origin: "https://example.invalid", "x-himmel-token": TOKEN }, { origin: h.base }]) {
    const r = await fetch(h.base + "/api/settings", { method: "POST", headers: { "content-type": "application/json", ...headers }, body });
    expect([401, 403]).toContain(r.status);
  }
  expect(h.conf()).toBe("");
});

test("a page that runs as a service saves only after the login", async () => {
  const h = boot(undefined, { noIdle: true });
  const r = await h.save({ set: { "commit.conventional": "off" } });
  expect([401, 403]).toContain(r.status);
  expect(h.conf()).toBe("");
});

test("a save stands in the history as a change from the page, and is put back in its own project", async () => {
  const h = boot();
  await h.save({ set: { "commit.conventional": "off" } });
  const [line] = await h.history();
  expect(line).toMatchObject({ path: "commit.conventional", layer: "project", project: realpathSync(h.game), source: "page", from: null, to: "0", title: "Conventional Commits", toLabel: "Off", canPutBack: true, projectName: (await h.ask()).j.current });
  const r = await h.save({ putBack: [line.id] });
  expect(r.j.results).toEqual([{ project: null, path: line.id, ok: true }]);
  expect(h.conf()).not.toContain("CONVENTIONAL_COMMITS");
  expect((await h.history()).map((l) => [l.from, l.to])).toEqual([["0", null], [null, "0"]]);
  expect((await h.save({ putBack: ["--json"] })).status).toBe(400);
});

test("one Save holds changes for all projects and for one, and each place knows what the other says", async () => {
  const h = boot();
  const name = (await h.ask()).j.current, all = { project: null, path: "commit.conventional", value: "off" };
  const r = await h.save({ project: "*", changes: [all, { ...all, project: name, value: "on" }, { project: name, path: "commit.tracker", value: "local" }] });
  expect(r.j.results.map((x: any) => [x.project, x.path, x.ok])).toEqual([[null, "commit.conventional", true], [name, "commit.tracker", true], [name, "commit.conventional", true]]);
  expect(r.j).toMatchObject({ project: null, own: { [name]: expect.arrayContaining(["commit.tracker", "commit.conventional"]) } });
  expect(row(r.j, "commit.conventional").choice).toBe("off");
  expect(row(r.j, "commit.tracker").choice).toBeNull();
  expect(readFileSync(join(h.home, ".himmel", "himmel.conf"), "utf8")).toContain("CONVENTIONAL_COMMITS=0");
  expect(h.conf()).toContain("CONVENTIONAL_COMMITS=1");
});

test("a project goes back to what counts for all, and a value only one person has there counts as its own", async () => {
  const h = boot();
  for (const [at, file, value] of [[h.home, "himmel.conf", 0], [h.game, "project.conf", 1]] as const) {
    mkdirSync(join(at, ".himmel"), { recursive: true });
    writeFileSync(join(at, ".himmel", file), `CONVENTIONAL_COMMITS=${value}\n`);
  }
  const before = (await h.ask()).j, name = before.current;
  expect(before.own[name]).toContain("commit.conventional");
  const back = (await h.save({ project: name, changes: [{ project: name, path: "commit.conventional", value: null }] })).j;
  expect(row(back, "commit.conventional")).toMatchObject({ choice: "off", common: "off", perProject: true, layer: "himmel.conf" });
  expect(back.own[name]).not.toContain("commit.conventional");
  writeFileSync(join(h.game, ".himmel", "project.conf.local"), "CONVENTIONAL_COMMITS=1\n");
  expect((await h.ask()).j.own[name]).toContain("commit.conventional");
});

test("a Save with one change that is not offered writes none of them", async () => {
  const h = boot();
  const fine = { project: null, path: "commit.conventional", value: "off" };
  for (const wrong of [{ ...fine, path: "policy.ARMAUTOMERGE" }, { ...fine, value: "perhaps" }, { ...fine, project: 7 }, null]) expect((await h.save({ changes: [fine, wrong] })).status).toBe(400);
  expect((await h.save({ changes: [fine, { ...fine, project: "../other" }] })).status).toBe(404);
  expect((await h.save({ changes: [] })).status).toBe(400);
  expect(existsSync(join(h.home, ".himmel", "himmel.conf"))).toBe(false);
});

test("GitHub issues for the whole computer is put back from a project on GitHub", async () => {
  const h = boot();
  for (const value of ["github", "jira"]) execFileSync("node", [resolve(import.meta.dir, "../../himmelctl/bin.js"), "config", "set", "commit.tracker", value, "--layer", "computer"], { cwd: h.game, env: h.env });
  const [line] = await h.history();
  expect(line).toMatchObject({ layer: "computer", from: "github", to: "jira" });
  expect((await h.save({ putBack: [line.id] })).j.results).toEqual([{ project: null, path: line.id, ok: true }]);
  expect(readFileSync(join(h.home, ".himmel", "himmel.conf"), "utf8")).toContain("TRACKER=github");
});

test("a folder without git has no value of its own, and a change for it is not written for all projects", async () => {
  const h = boot();
  rmSync(join(h.game, ".git"), { recursive: true });
  const now = (await h.ask()).j;
  expect(row(now, "commit.conventional").perProject).toBe(false);
  const r = await h.save({ changes: [{ project: now.current, path: "commit.conventional", value: "off" }] });
  expect([r.status, r.j.error]).toEqual([400, expect.stringContaining("for all projects")]);
  expect(existsSync(join(h.home, ".himmel", "himmel.conf"))).toBe(false);
});

const big: Page = { path: "a.b", section: "S", item: "I", title: "Search?", options: [{ value: "off", label: "Off" }, { value: "local", label: "Here", ask: "Downloads about 3 GB." }] };
const folder: Page = { path: "a.c", section: "S", item: "I", title: "Folder", input: "folder" };

test("a choice with a question is saved only after the answer, a folder only as a whole path", () => {
  expect(() => readChanges({ set: { "a.b": "local" } }, "ctl", [big])).toThrow("Downloads about 3 GB.");
  expect(readChanges({ set: { "a.b": "local" }, yes: ["a.b"] }, "ctl", [big])[0].argv).toEqual(["node", "ctl", "config", "set", "a.b", "local", "--yes"]);
  expect(readChanges({ set: { "a.b": null } }, "ctl", [big])[0].argv).toEqual(["node", "ctl", "config", "reset", "a.b"]);
  expect(() => readChanges({ set: { "a.c": "Notes" } }, "ctl", [folder])).toThrow(SettingsError);
  expect(readChanges({ set: { "a.c": "/home/me/Notes" } }, "ctl", [folder])[0].value).toBe("/home/me/Notes");
});

const rows = [{ path: "a.b", layer: "default", protected: false, choice: null, page: { ...big, default: "off" } }, { path: "a.c", layer: "himmel.conf", protected: false, choice: "/a", page: folder }];

const yes: any = { path: "a.d", layer: "default", protected: false, choice: null, perProject: true, page: { path: "a.d", section: "S", item: "Titles", title: "Titles?", options: [{ value: "on", label: "On" }, { value: "off", label: "Off" }], default: "on" } };
const mine: any = { ...yes, layer: "project.conf", choice: "off", common: null };

test("a choice is one change, and one that brings back what is saved is none", () => {
  const off = choose([], yes, null, "off", "Titles");
  expect(off).toMatchObject([{ project: null, path: "a.d", value: "off", back: null, from: "On", to: "Off" }]);
  expect(choose(off, yes, null, "on", "Titles")).toEqual([]);
});

test("a project follows all projects until it has its own value, also one that waits for Save", () => {
  const here = { ...yes, common: null }, all = choose([], yes, null, "off", "Titles");
  expect(shown(here, "game", [])).toEqual({ value: "on", common: "on", own: false });
  expect(shown(here, "game", all)).toEqual({ value: "off", common: "off", own: false });
  expect(shown(mine, "game", [])).toEqual({ value: "off", common: "on", own: true });
  expect(choose([], mine, "game", "on", "Titles")).toMatchObject([{ project: "game", value: null, back: "off", to: "As for all projects" }]);
  expect(choose(all, here, "game", "on", "Titles").at(-1)).toMatchObject({ project: "game", value: "on", back: null });
});

test("an old value of the history waits as a change and goes out by its id", async () => {
  const line = { id: "0123456789ab", path: "a.d", item: "Titles", projectName: "game", from: "1", fromLabel: "On", to: "0", toLabel: "Off" };
  const back = putBack([], line, mine, "game");
  expect(back).toMatchObject([{ id: line.id, project: "game", value: "on", from: "Off", to: "On" }]);
  expect(putBack([], { ...line, to: "1", toLabel: "On" }, mine, "game")[0].from).toBe("Off");
  expect(putBack([], { ...line, projectName: undefined }, mine, "game")[0].from).toBe("On");
  expect(putBack([], line, yes, null)[0].from).toBeUndefined();
  let sent: any;
  const r = await saveChanges(async (_: string, body: any) => { sent = body; return { ok: true, j: { results: [{ project: null, path: line.id, ok: true }], rows: [] } }; }, { project: "game", rows: [mine] }, back);
  expect(sent).toMatchObject({ project: "game", changes: [], putBack: [line.id] });
  expect(r).toMatchObject({ left: [], undo: null, error: "" });
});

test("after a Save only what was not saved waits on, and the saved ones can be undone in their own place", async () => {
  const other = { ...yes, path: "a.e", page: { ...yes.page, path: "a.e" } };
  const model = { project: null, rows: [yes, other] }, changes = choose(choose([], yes, null, "off", "Titles"), other, null, "off", "Titles");
  const answer = { results: [{ project: null, path: "a.d", ok: true }, { project: null, path: "a.e", ok: false, error: "no room" }], rows: [{ ...yes, layer: "himmel.conf", choice: "off" }, other] };
  const r = await saveChanges(async () => ({ ok: true, j: answer }), model, changes);
  expect(r.left.map((c: any) => c.path)).toEqual(["a.e"]);
  expect(r.error).toBe("no room");
  expect(r.undo).toEqual([{ project: null, path: "a.d", value: null }]);
});

test("the page draws any setting of the list, and no text of a setting or a project becomes markup", () => {
  const model = { project: null, projects: ["<b>x</b>"], own: { "<b>x</b>": ["a.d"] }, rows: [yes, { ...rows[0], perProject: true }] };
  const html = renderSettings(model, { ...newUi(), section: "titles", state: "failed", say: "no <b>room</b>" });
  expect(html).toContain("All projects except &lt;b&gt;x&lt;/b&gt;");
  expect(html).toContain("No &lt;b&gt;room&lt;/b&gt;");
  expect(html).not.toMatch(/<b>(x|room)/);
  expect(html).toContain('<input class="input" type="radio" name="a.d" data-setting="a.d" value="on" checked>');
});

test("a project that cannot have a value of its own shows what counts for all and offers no change", () => {
  const html = renderSettings({ project: "clone", projects: ["clone"], own: {}, rows: [{ ...yes, perProject: false }] }, { ...newUi(), view: "clone", section: "titles" });
  expect(html).toContain("clone cannot have settings of its own.");
  expect(html.match(/type="radio"[^>]*disabled/g)).toHaveLength(2);
});

test("a value only one person has in a project is shown as theirs, and the page does not change it", () => {
  const row = { ...yes, perProject: true, layer: "project.conf.local", choice: "off", common: "on" };
  expect(shown(row, "game", [])).toEqual({ value: "off", common: "on", own: true, person: true });
  const html = renderSettings({ project: "game", projects: ["game"], own: {}, rows: [row] }, { ...newUi(), view: "game", section: "titles" });
  expect(html).toContain("Only for you in game");
  expect(html).not.toContain("Same as all projects again");
  expect(html.match(/<input class="input" type="radio"[^>]*>/g)!.every((i) => i.includes(" disabled"))).toBe(true);
});

test("Undo brings back the own value, and does not write down one that came from elsewhere", () => {
  const ok = [{ path: "a.b", ok: true }, { path: "a.c", ok: true }];
  expect(undoOf(rows, [{ ...rows[0], layer: "project.conf" }, { ...rows[1], choice: "/b" }], ok)).toEqual({ "a.b": null, "a.c": "/a" });
  expect(undoOf(rows, [{ ...rows[1], layer: "project.conf", choice: "/b" }], [ok[1]])).toEqual({ "a.c": null });
  expect(undoOf(rows, [{ ...rows[1], layer: "default", choice: null }], [ok[1]])).toEqual({ "a.c": "/a" });
});

for (const [start, pick, layer, tracker, must] of [["", "local", "default", null, null], ["TRACKER=jira\nTICKET_ID_REQUIRED=0\n", "none", "project.conf", "jira", "off"]]) {
  test(`Undo of the ticket system ${pick} also brings back whether a commit must name a ticket`, async () => {
    const h = boot();
    mkdirSync(join(h.game, ".himmel"));
    writeFileSync(join(h.game, ".himmel", "project.conf"), start);
    const before = [{ path: "commit.tracker", choice: tracker, layer }, { path: "commit.ticketIdRequired", choice: must, layer }];
    const saved = (await h.save({ set: { "commit.tracker": pick } })).j;
    expect(saved.results).toMatchObject([{ path: "commit.tracker", ok: true }]);
    const back = (await h.save({ set: undoOf(before, saved.rows, saved.results) })).j;
    expect(back.results.every((r: any) => r.ok)).toBe(true);
    for (const was of before) expect(row(back, was.path)).toMatchObject(was);
  });
}

test("a command that failed is answered with its reason, not with a warning that stands before it", () => {
  const stderr = "himmelctl: WARN: HOME (/a) is not your passwd home (/b)\nhimmelctl: config list: lanes.local.json cannot be read\n";
  expect(reasonOf({ rc: 1, stdout: "", stderr, timedOut: false } as any)).toContain("lanes.local.json cannot be read");
});

test("a clip source and a form of one's own are saved in the vault, stand in the history and are put back", async () => {
  const h = boot();
  const vault = join(h.home, "vault"), file = (name: string) => join(vault, name);
  mkdirSync(vault);
  mkdirSync(join(h.home, ".himmel"), { recursive: true });
  writeFileSync(join(h.home, ".himmel", "himmel.conf"), `LUNA_VAULT_PATH=${vault}\n`);
  const form = "---\n# {{title}}\n{{link}}", all = (path: string, value: string | null) => ({ project: null, path, value });
  const r = await h.save({ project: "*", changes: [all("clips.x", "off"), all("clips.form.x", form)] });
  expect(r.j.results).toEqual([{ project: null, path: "clips.x", ok: true }, { project: null, path: "clips.form.x", ok: true }]);
  expect(row(r.j, "clips.form.x").choice).toBe(form);
  expect(JSON.parse(readFileSync(file(".clip-settings.json"), "utf8"))).toEqual({ sources: { x: false } });
  const back = await h.save({ project: "*", changes: [all("clips.x", null), all("clips.form.x", null)] });
  expect(row(back.j, "clips.x").choice).toBeNull();
  expect([existsSync(file(".clip-templates/x.md")), row(back.j, "clips.form.x").page.default.includes("{{sent}}")]).toEqual([false, true]);
  const [gone] = await h.history();
  expect(gone).toMatchObject({ path: "clips.form.x", layer: "vault", source: "page", from: form, to: null, fromLabel: "Your own", canPutBack: true });
  expect(row((await h.save({ project: "*", putBack: [gone.id] })).j, "clips.form.x").choice).toBe(form);
  for (const word of ["--json", "-h"]) expect((await h.save({ changes: [all("clips.form.x", word)] })).status).toBe(400);
  const key = `ghp_${"a1B2".repeat(9)}`;
  await h.save({ project: "*", changes: [all("clips.form.x", `{{title}} ${key}`)] });
  expect(readFileSync(join(h.home, ".himmel", "state", "config-ui", "actions.jsonl"), "utf8")).not.toContain(key);
  const long = '"'.repeat(2990) + "{{title}}";
  await h.save({ project: "*", changes: [all("clips.form.reddit", long)] });
  await h.save({ project: "*", changes: [all("clips.form.reddit", null)] });
  expect((await h.history())[0]).toMatchObject({ path: "clips.form.reddit", from: long, canPutBack: true });
  rmSync(vault, { recursive: true });
  expect((await h.history()).filter((line: { layer: string }) => line.layer === "vault").some((line: { canPutBack: boolean }) => line.canPutBack)).toBe(false);
});

test("a form has a field with lines, and the list of changes says whose it is instead of printing it", () => {
  const page: Page = { path: "a.d", section: "S", item: "Form", title: "Form", input: "lines", default: "as it comes" };
  const himmel = { path: "a.d", layer: "default", protected: false, choice: null, page }, own = { ...himmel, layer: "vault", choice: "one\ntwo" };
  const draw = (r: unknown, ui = {}) => renderSettings({ project: null, projects: [], own: {}, rows: [r] }, { ...newUi(), section: "form", open: true, ...ui });
  expect(draw(himmel)).toContain("as it comes</textarea>");
  expect(draw(own)).toContain("one\ntwo</textarea>");
  expect(draw(own, { typed: { "a.d": "" }, changes: choose([], own, null, null, "Form") })).toContain(">\n</textarea>");
  const cleared = choose([], own, null, null, "Form").map((c: object) => ({ ...c, typed: "" }));
  expect(draw(own, { changes: cleared, state: "failed" })).toContain(">\n</textarea>");
  const wrong = draw({ ...own, page: { ...page, broken: "x.md: {{titel}} is not known" } });
  expect([wrong.includes(">\none\ntwo</textarea><p>Himmel cannot use this form: x.md: {{titel}} is not known"), wrong.includes("disabled>\n")]).toEqual([true, false]);
  const broken = draw({ ...himmel, page: { ...page, default: undefined, blocked: "x.md is empty. Repair the file first." } });
  expect([broken.includes(" disabled>\n</textarea><p>x.md is empty."), broken.includes("Not available")]).toEqual([true, true]);
  const first = choose([], himmel, null, typedForm(himmel, "<b>mine\n"), "Form");
  expect(first).toMatchObject([{ from: "Himmel's own", to: "Your own", value: "<b>mine\n" }]);
  expect(draw(himmel, { changes: first }).split("&lt;b&gt;mine").length).toBe(2);
  expect(choose([], own, null, typedForm(own, "one\nthree"), "Form")).toMatchObject([{ from: "Your own", to: "Changed" }]);
  expect(choose([], own, null, typedForm(own, " "), "Form")).toMatchObject([{ value: null, to: "Himmel's own" }]);
  expect([choose([], himmel, null, typedForm(himmel, "as it comes\n"), "Form"), choose([], own, null, typedForm(own, "one\ntwo\n"), "Form")]).toEqual([[], []]);
});
