import { test, expect } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import * as R from "../public/render.js";
import * as C from "../public/setup.js";
import { DOCS_PATHS, DOCS_URL, navLinks } from "../public/nav.js";
import { buildTable, resolveAction } from "../actions";
// @ts-ignore plain ES module, no types
import { slugOf } from "../../../site/src/plugins/remark-docs.mjs";

const GROUPS = ["Plugins", "Models and tools for handed-out work", "Auto-ship steps", "Scheduled jobs", "Commit rules", "Session switches", "Your install answers"];
const toggle = (id: string, action: string, target: string, health = "ok", state = "present") => ({
  id, source: "item", group: "core", title: id, health,
  declared: { where: "w", desired: "required", profile: "all" }, installed: { state, detail: `detail-${id}` },
  fires: { state: "unverified", evidence: null, at: null }, fix: { remedy: "", owner: "user" },
  probedAt: "2026-10-04T14:02:00Z", control: { class: "toggle", action, target, consent: "plain" }, sensitive: false,
});
const feed = {
  schema: "himmel-config-feed/1", generatedAt: "2026-10-04T14:02:00Z", target: { scope: "user", path: "/x" },
  rows: [
    toggle("plugin:himmel-guard@himmel", "plugin.enable", "himmel-guard@himmel", "off", "absent"),
    toggle("lane:codex", "config.lanes", "codex"),
    toggle("initiative:prcheck", "config.initiative", "prcheck", "ok", "present"),
    toggle("initiative:pr", "config.initiative", "pr", "off", "absent"),
    toggle("qmd-cadence", "cadence.disarm", "qmd"),
    toggle("pipeline-cadence", "cadence.arm", "pipeline", "off", "absent"),
  ],
  summary: { total: 6, ok: 4, warn: 0, fail: 0, off: 2, info: 0 },
};
const html: string = R.render(feed, { open: new Set(), bundles: {}, filt: { health: null, kind: null, q: "" } });
const settings = html.slice(html.indexOf('<section id="settings"'), html.indexOf("</section>", html.indexOf('<section id="settings"')));
const rows = settings.split('<div class="setrow">').slice(1);

test("the page is titled Settings and its groups come in the frame-10 order", () => {
  expect(settings).toContain('<h2 id="h-settings">Settings</h2>');
  expect([...settings.matchAll(/<h3 id="sg-[a-z-]+">([^<]+)<\/h3>/g)].map((m) => m[1])).toEqual(GROUPS);
});

test("every group is drawn even when the feed offers it no switch, so the order never moves", () => {
  const bare: string = R.render({ ...feed, rows: [] }, { open: new Set(), bundles: {}, filt: { health: null, kind: null, q: "" } });
  expect([...bare.matchAll(/<h3 id="sg-[a-z-]+">([^<]+)<\/h3>/g)].map((m) => m[1])).toEqual(GROUPS);
});

test("every row shows its command, when it takes effect, and a Learn more link into the docs site", () => {
  expect(rows.length).toBeGreaterThanOrEqual(12);
  for (const r of rows) {
    expect(r, r.slice(0, 120)).toMatch(/data-act="copy"[^>]*data-cmd="[^"]+"|<code>~\/\.himmel\/config.json<\/code>/);
    expect(r).not.toContain("<pre><code>");
    expect(r, r.slice(0, 120)).toContain("takes effect: ");
    expect(r, r.slice(0, 120)).toMatch(new RegExp(`<a class="learn" href="${DOCS_URL}[a-z/-]*" target="_blank" rel="noopener">Learn more</a>`));
  }
});

test("each Learn more path is a docs-site route: listed in DOCS_PATHS and built from an allowlisted page", () => {
  const routes = new Set(readFileSync(join(import.meta.dir, "../../../site/allowlist.txt"), "utf8").split("\n")
    .filter((l) => l.trim() && !l.startsWith("#")).map((l) => "/" + slugOf(l.trim()) + "/"));
  const paths = [...new Set([...settings.matchAll(new RegExp(`href="${DOCS_URL}([a-z/-]*)"`, "g"))].map((m) => "/" + m[1]))];
  expect(paths.length).toBeGreaterThanOrEqual(6);
  for (const p of paths) {
    expect(DOCS_PATHS, p).toContain(p);
    expect(routes.has(p), p).toBe(true);
  }
});

test("a toggle keeps its action and target, and still opens a dry-run plan", () => {
  for (const [action, target] of [["cadence.arm", "pipeline"], ["cadence.disarm", "qmd"], ["config.lanes", "codex"], ["plugin.enable", "himmel-guard@himmel"]]) {
    expect(settings, `${action} ${target}`).toMatch(new RegExp(`<button[^>]*data-act="plan"[^>]*data-action="${action}"[^>]*data-target="${target}"`));
  }
  expect(settings).toMatch(/data-action="config.initiative" data-target="prcheck" data-value="off"/);
  expect(settings).toMatch(/data-action="config.initiative" data-target="pr" data-value="on"/);
});

test("the plugin set row offers lean and full through profile.set, the action the table already has", () => {
  for (const t of ["lean", "full"]) expect(settings).toMatch(new RegExp(`data-act="plan"[^>]*data-action="profile.set" data-target="${t}"`));
});

test("the plugin set row shows every open preview, so clicking full while lean is open never leaves lean's confirm on screen alone", () => {
  const plan = (target: string) => ({ stage: "plan", command: `himmelctl profile ${target}`, output: `would set ${target}`, effect: "the next Claude Code session (Claude Code only)", typed: "", consent: { kind: "typed", expect: target } });
  const html = R.renderSettings(feed, { plans: { "settings|profile-set-lean": plan("lean"), "settings|profile-set-full": plan("full") } });
  expect(html).toContain("would set lean");
  expect(html).toContain("would set full");
  expect(html).toContain('data-k="settings|profile-set-full"');
});

test("Commit rules and Session switches are display-only; their home is ~/.himmel/himmel.conf, not the shell profile", () => {
  const g = (id: string) => settings.split('<div class="setgroup">').find((s) => s.includes(`id="sg-${id}"`))!;
  const commit = g("commit-rules"), session = g("session-switches");
  expect(commit).toContain("~/.himmel/himmel.conf");
  expect(commit).toContain("TICKET_ID_REQUIRED=0");
  expect(commit).not.toMatch(/shell profile/i);
  for (const part of [commit, session]) expect(part).not.toContain('data-act="plan"');
  expect(session).toContain("EDIT_ON_MAIN_OK=1 claude");
});

const ctx = { root: "/r", cadenceRoot: "/h", himmelctl: "/h/scripts/himmelctl/bin.js", plugins: ["p@himmel"], lanes: ["codex"] };
const table = buildTable(ctx);

test("settingsCommand spells exactly the argv the server runs, for every action in the table", () => {
  const cases: [string, string, string | undefined][] = [
    ["plugin.enable", "p@himmel", undefined], ["plugin.disable", "p@himmel", undefined],
    ["profile.set", "lean", undefined], ["profile.set", "full", undefined],
    ["config.lanes", "codex", "on"], ["config.lanes", "codex", "off"],
    ["config.initiative", "prcheck", "on"], ["config.initiative", "prcheck", "off"],
    ["config.commitRules", "tracker", "jira"], ["config.commitRules", "ticket-id-required", "off"],
    ["config.tracker", "team-mode", "on"], ["config.tracker", "team-mode", "off"],
    ["config.paths", "handover-root", "/srv/state/handovers"], ["config.paths", "luna-vault", "/srv/My Vault"],
    ...["pipeline", "qmd", "doctor"].flatMap((t) => [["cadence.arm", t, undefined], ["cadence.disarm", t, undefined]] as [string, string, undefined][]),
  ];
  expect(new Set(cases.map((c) => c[0]))).toEqual(new Set(table.keys()));
  for (const [action, target, value] of cases) {
    const want = R.shellLine(resolveAction(table, action, target, value).argv);
    expect(R.settingsCommand({ action, target }, "/h", value), `${action} ${target} ${value}`).toBe(want);
  }
});

test("a lane row prints one command for on and one for off, never an on|off a shell would read as a pipe", () => {
  const html = R.renderSettings(feed, { plans: {} });
  expect(html).not.toContain("on|off");
  for (const value of ["on", "off"]) expect(html).toContain(`data-cmd="node ~/himmel/scripts/himmelctl/bin.js config set lanes.codex ${value}"`);
});

test("settingsEffect has plain words for every action in the table", () => {
  for (const action of table.keys()) expect(R.settingsEffect(action), action).toMatch(/\S/);
});

test("the rail names the page Configure and keeps its #/config route", () => {
  const l = navLinks({ here: "console", current: "config" }).find((x) => x.id === "config")!;
  expect(l).toMatchObject({ label: "Configure", href: "#/config", current: true });
});

const sec = (name: string, collect = "file", status = "not-set") => ({ name, feature: "feature", required: "", collect, example: "", status });
const setupData = {
  account: { status: "set", user: "me", setLogin: "himmelctl ui set-login" },
  secrets: [sec("TELEGRAM_BOT_TOKEN"), sec("TELEGRAM_MONITOR_BOT_TOKEN"), sec("TELEGRAM_MONITOR_CHAT_ID"),
    sec("JIRA_BASE_URL"), sec("JIRA_EMAIL"), sec("JIRA_API_TOKEN"), sec("JIRA_PROJECT_KEY"),
    ...["FIRECRAWL_API_KEY", "FIRECRAWL_BASE_URL", "WHISPER_MODEL", "GEMINI_API_KEY"].map((n) => sec(n, "probe"))],
  commit: { tracker: "jira", ticketIdRequired: true },
  choices: { paths: [{ target: "handover-root", key: "HANDOVER_DIR", value: "/srv/h", fallback: "d" }, { target: "luna-vault", key: "LUNA_VAULT_PATH", value: null, fallback: "none" }], forge: { value: "github", error: null } },
  coderabbit: { installed: "installed", armed: true, requirement: "optional", what: "reviews PRs", steps: ["step one"], manual: "" },
};
const reviewGate = { data: { reviewers: [{ slug: "claude", order: 1, provider: "anthropic", mode: "hard", required: true, hasModel: false, hasEffort: false, recommended: null }], dropped: [], efforts: [], env: [], overlay: "~/.claude/himmel/critics.local.json", rateLimit: "rate-limit-sentence" } };
const cfgState = { open: new Set(), bundles: {}, filt: {}, plans: {}, reviewGate, fleetCap: { data: { cap: 3, min: 1, max: 50, default: 3, source: "file", fileValue: 3, envFile: ".env" } }, vm: { data: { mode: "local" } } };
const cfg = (tile: string | null, over: Record<string, unknown> = {}): string => {
  const { feed: f = feed, ...rest } = over;
  return C.renderConfigure(f, { tile, setup: setupData, state: cfgState, msgs: {}, verify: null, ...rest });
};
const panel = (html: string) => html.slice(html.indexOf('<div class="cpanel"'));

test("Configure draws five group tiles in order, and only the picked one is open", () => {
  const html = cfg("review");
  expect([...html.matchAll(/data-act="tile" data-tile="([a-z]+)"/g)].map((m) => m[1])).toEqual(["secrets", "review", "tracker", "scope", "remote"]);
  expect(html.match(/aria-expanded="true"/g)).toHaveLength(1);
  expect(html).toMatch(/data-tile="review"[^>]*aria-expanded="true"|aria-expanded="true"[^>]*data-tile="review"/);
  expect(cfg(null)).not.toContain('class="cpanel"');
});

test("the Check this install strip sits under the tile row, runs the old Verify, and hides while a tile is open", () => {
  const html = cfg(null);
  const [tiles, chk] = ["class=\"tiles\"", "class=\"chk\""].map((s) => html.indexOf(s));
  expect(tiles).toBeGreaterThan(-1);
  expect(chk).toBeGreaterThan(tiles);
  expect(html).toContain("Check this install");
  expect(html).toContain('data-act="setup-verify"');
  expect(cfg(null, { verify: { state: "done", ok: 2, info: 0, warn: 1, fail: 1, findings: [{ sev: "FAIL", id: "C65-git-hooks", msg: "m", remedy: "r" }] } })).toMatch(/1 fail[\s\S]*0 warn[\s\S]*setup checks/);
  for (const t of ["secrets", "review", "tracker", "scope", "remote"]) {
    expect(cfg(t)).not.toContain('class="chk"');
    expect(cfg(t)).not.toContain("Check this install");
  }
});

test("a Jira value already saved can still be removed when the tracker is Local or None", () => {
  const stored = { ...setupData, commit: { tracker: "local", ticketIdRequired: true }, secrets: setupData.secrets.map((s) => (s.name === "JIRA_API_TOKEN" ? { ...s, status: "set" } : s)) };
  const p = panel(cfg("secrets", { setup: stored }));
  expect([...p.matchAll(/data-setup-form data-name="(JIRA_[A-Z_]+)"/g)].map((m) => m[1])).toEqual(["JIRA_API_TOKEN"]);
  expect(p).toContain('data-act="setup-remove" data-name="JIRA_API_TOKEN"');
});

test("the Jira rows read Site, Email, API token, Project key whatever order the server sent", () => {
  const byName = (n: string) => setupData.secrets.find((s) => s.name === n)!;
  const shuffled = { ...setupData, secrets: [byName("JIRA_API_TOKEN"), byName("JIRA_PROJECT_KEY"), byName("JIRA_EMAIL"), byName("JIRA_BASE_URL")] };
  const p = panel(cfg("secrets", { setup: shuffled }));
  expect([...p.matchAll(/data-setup-form data-name="([A-Z_]+)"/g)].map((m) => m[1])).toEqual(["JIRA_BASE_URL", "JIRA_EMAIL", "JIRA_API_TOKEN", "JIRA_PROJECT_KEY"]);
});

test("a secret that is not set is plain grey, also the one its own feature needs; one the chosen tracker needs, or that is no real value, is yellow", () => {
  const [first] = setupData.secrets, tone = (s: object) => /class="st (\w+)"/.exec(panel(cfg("secrets", { setup: { ...setupData, secrets: [{ ...first, name: "TELEGRAM_BOT_TOKEN", ...s }] } })))?.[1];
  expect(tone({ status: "not-set", required: "optional" })).toBe("off");
  expect(tone({ status: "not-set", required: "required" })).toBe("off");
  expect(tone({ name: "JIRA_API_TOKEN", status: "not-set", required: "optional" })).toBe("warn");
  expect(tone({ status: "placeholder", required: "optional" })).toBe("warn");
  expect(tone({ status: "set", required: "optional" })).toBe("ok");
});

test("a secret row keeps save and remove in one actions box so every input ends on the same edge", () => {
  const stored = { ...setupData, secrets: setupData.secrets.map((s) => (s.name === "TELEGRAM_BOT_TOKEN" ? { ...s, status: "set" } : s)) };
  const forms = [...panel(cfg("secrets", { setup: stored })).matchAll(/<form class="sform" data-setup-form[\s\S]*?<\/form>/g)].map((m) => m[0]);
  expect(forms.length).toBe(7);
  for (const f of forms) expect(f).toMatch(/<span class="acts">(<button class="btn"[^>]*data-act="reveal"[^>]*>show<\/button>)?<button class="btn primary" type="submit">save<\/button>(<button class="btn"[^>]*>remove<\/button>)?<\/span><\/form>/);
  expect(forms.filter((f) => f.includes("remove")).length).toBe(1);
});

test("the Secrets tile says in plain grey that Telegram is not connected, and whether a login exists; the Review tile names who must pass", () => {
  const html = cfg(null);
  expect(html).toContain('<span class="m">Telegram not connected</span>');
  expect(html).toContain("0 of 7 set · login set");
  expect(cfg(null, { setup: { ...setupData, secrets: setupData.secrets.map((s) => (s.name === "TELEGRAM_BOT_TOKEN" ? { ...s, status: "set" } : s)) } })).not.toContain("Telegram not connected");
  expect(html).toContain("Claude must pass");
});

test("the Secrets tile has the account, 7 saveable entries (Jira last) and the terminal-only ones read-only, and no 0600 anywhere", () => {
  const html = cfg("secrets"), p = panel(html);
  expect(p).toContain("me");
  expect([...p.matchAll(/data-setup-form data-name="([A-Z_]+)"/g)].map((m) => m[1])).toEqual(["TELEGRAM_BOT_TOKEN", "TELEGRAM_MONITOR_BOT_TOKEN", "TELEGRAM_MONITOR_CHAT_ID", "JIRA_BASE_URL", "JIRA_EMAIL", "JIRA_API_TOKEN", "JIRA_PROJECT_KEY"]);
  for (const n of ["FIRECRAWL_API_KEY", "FIRECRAWL_BASE_URL", "WHISPER_MODEL", "GEMINI_API_KEY"]) expect(p).toContain(n);
  expect(html).not.toContain("0600");
});

test("the Review tile has the reviewers with CodeRabbit folded in, the lanes and the save", () => {
  const p = panel(cfg("review"));
  expect(p).toContain('data-slug="claude"');
  expect(p).toContain("CodeRabbit");
  expect(p).toContain('data-act="review-gate-save"');
  expect(p).toContain('data-action="config.lanes"');
  expect(p).toContain("rate-limit-sentence");
  expect(p).toContain("critics.local.json");
});

test("the Review tile still shows CodeRabbit while the review gate is loading or failed to read", () => {
  for (const rg of [undefined, { error: "the read failed" }]) {
    const p = panel(cfg("review", { state: { ...cfgState, reviewGate: rg } }));
    expect(p).toContain("CodeRabbit");
    expect(p).not.toContain('data-act="review-gate-save"');
  }
});

test("the Review tile says matches our pick only while no reviewer is switched off", () => {
  const rec = { mode: "hard", required: true, enabled: true };
  const gate = (dropped: string[]) => ({ ...cfgState, reviewGate: { data: { ...reviewGate.data, reviewers: [{ ...reviewGate.data.reviewers[0], recommended: rec }], dropped } } });
  expect(cfg(null, { state: gate([]) })).toContain("matches our pick");
  expect(cfg(null, { state: gate(["coderabbit"]) })).not.toContain("matches our pick");
});

test("the Tracker tile has the tracker choice and commit rules in two columns, under one dry-run box, and points to the Secrets tab for the Jira values", () => {
  const p = panel(cfg("tracker", { state: { ...cfgState, plans: { "setup|tracker": { stage: "plan", command: "c1", output: "o1", effect: "e", typed: "", consent: { kind: "plain" } }, "setup|ticket-id-required": { stage: "plan", command: "c2", output: "o2", effect: "e", typed: "", consent: { kind: "plain" } } } } }));
  expect(p).not.toContain("data-setup-form");
  expect(p).toContain('href="#/config?tile=secrets"');
  expect(p).toContain('data-action="config.commitRules" data-target="tracker"');
  expect(p).toContain('data-action="config.commitRules" data-target="ticket-id-required"');
  expect(p.match(/class="col"/g)).toHaveLength(2);
  expect(p.match(/class="dryrun"/g)).toHaveLength(1);
  expect(p.indexOf('class="dryrun"')).toBeGreaterThan(p.lastIndexOf('class="col"'));
  expect(p).toContain("c1");
  expect(p).toContain("c2");
});

test("the Secrets tile hides the JIRA rows when the tracker is Local or None", () => {
  const local = { ...setupData, commit: { tracker: "local", ticketIdRequired: true } };
  expect(panel(cfg("secrets", { setup: local }))).not.toContain("JIRA_BASE_URL");
});

test("the Project scope tile has plugins, auto-ship, scheduled jobs, paths, forge, fleet cap and VM mode", () => {
  const p = panel(cfg("scope"));
  for (const s of ['id="sg-plugins"', 'id="sg-auto-ship"', 'id="sg-scheduled-jobs"', 'data-target="handover-root"', 'data-target="luna-vault"', "Source code host", 'data-fc="cap"', 'data-vm="mode"']) expect(p, s).toContain(s);
  expect(p).not.toContain('id="sg-review"');
});

test("Configure leaves Triage and Inventory out, and shows the loading note, not a crash, while the feed or setup is unread", () => {
  const html = cfg("scope");
  expect(html).not.toContain('id="triage"');
  expect(html).not.toContain('id="inventory"');
  expect(panel(cfg("scope", { feed: null }))).toMatch(/loading/);
  expect(cfg("secrets", { setup: null })).toMatch(/loading/);
});

test("the Secrets tile lists the required entry first, whatever order the server sent", () => {
  const secrets = setupData.secrets.map((s) => (s.name === "TELEGRAM_BOT_TOKEN" ? { ...s, required: "required" } : s.name.startsWith("TELEGRAM_MONITOR") ? { ...s, required: "optional" } : s));
  const p = panel(cfg("secrets", { setup: { ...setupData, secrets: [...secrets.filter((s) => s.name !== "TELEGRAM_BOT_TOKEN"), secrets.find((s) => s.name === "TELEGRAM_BOT_TOKEN")!] } }));
  expect([...p.matchAll(/data-setup-form data-name="([A-Z_]+)"/g)].map((m) => m[1])[0]).toBe("TELEGRAM_BOT_TOKEN");
});

test("a plugin change says it is for Claude Code only, in the preview and in its row", () => {
  for (const [action, target] of [["plugin.enable", "p@himmel"], ["plugin.disable", "p@himmel"], ["profile.set", "lean"]]) {
    expect(resolveAction(table, action, target).effect, action).toBe("the next Claude Code session (Claude Code only)");
    expect(R.settingsEffect(action), action).toBe("the next Claude Code session (Claude Code only)");
  }
});

test("the preview of every action names the same moment as its row", () => {
  for (const [action, spec] of table) expect(spec.effect, action).toBe(R.settingsEffect(action));
});
