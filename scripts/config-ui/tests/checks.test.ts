// GET /api/checks and the Checks page.
// Promise: a check is shown as on only where it really runs, and "it stopped nothing" is said only where stops are recorded.
import { afterEach, expect, test } from "bun:test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { type Checks, readChecks } from "../checks";
import { renderChecks } from "../public/checks.js";
import { startServer } from "../server";

const TOKEN = "t".repeat(64), NOW = Date.parse("2026-12-31T12:00:00Z");
const undo: (() => void)[] = [];
afterEach(() => { while (undo.length) undo.pop()!(); });
function user() {
  const root = mkdtempSync(join(realpathSync(tmpdir()), "checks-")), home = join(root, "home"), shop = join(home, "shop");
  undo.push(() => rmSync(root, { recursive: true, force: true }));
  const put = (file: string, text: string) => { mkdirSync(dirname(file), { recursive: true }); writeFileSync(file, text); };
  mkdirSync(shop, { recursive: true });
  execFileSync("git", ["init", "-q", shop], { env: Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith("GIT_"))) });
  const env = { PATH: process.env.PATH, HOME: home };
  const plugins = (list: Record<string, string[]>) => {
    for (const [name, commands] of Object.entries(list)) put(join(home, "plugins", name, "hooks/hooks.json"), JSON.stringify(starts(...commands)));
    put(join(home, ".claude/plugins/installed_plugins.json"), JSON.stringify({ plugins: Object.fromEntries(Object.keys(list).map((n) => [`${n}@himmel`, [{ installPath: join(home, "plugins", n) }]])) }));
    put(join(home, ".claude/settings.json"), JSON.stringify({ enabledPlugins: Object.fromEntries(Object.keys(list).map((n) => [`${n}@himmel`, true])) }));
  };
  return { home, shop, env, put, plugins, read: () => readChecks(env, shop, NOW) };
}
const at = (m: Checks, id: string) => m.checks.find((c) => c.id === id)!;
const starts = (...commands: string[]) => ({ hooks: { PreToolUse: [{ matcher: "Bash", hooks: commands.map((command) => ({ type: "command", command })) }] } });
/** The ways the real lists start a check: in the recorded chain, by the plugin himmel-guard, alone, and only with a file of the project (several at once, which leaves no record). */
const RUN = 'node "${CLAUDE_PLUGIN_ROOT}/hooks/run-hook-with-bash.js"';
const chain = (script: string) => `${RUN} --chain --entry-timeout-s=180 "/opt/himmel/scripts/hooks/${script}"`;
const guard = (script: string) => `bash "\${CLAUDE_PLUGIN_ROOT}/hooks/translate-tool-call.sh" --himmel-skip "\${CLAUDE_PLUGIN_ROOT}/hooks/${script}"`;
const alone = (script: string) => `${RUN} "\${CLAUDE_PLUGIN_ROOT}/hooks/${script}"`;
const optional = (...scripts: string[]) => `${RUN} --chain --entry-timeout-s=400 --each ${scripts.map((s) => `--himmel-scope --optional "$CLAUDE_PROJECT_DIR/scripts/hooks/${s}"`).join(" ")}`;
const hook = (script: string) => JSON.stringify(starts(chain(script)));

test("in a project without Himmel every check is off with its reason, and nothing is counted", async () => {
  const m = await user().read();
  expect(m.checks.filter((c) => c.on !== false || !c.why)).toEqual([]);
  expect(m.checks.filter((c) => c.stopped)).toEqual([]);
  expect([at(m, "servers-not-torn-down").why, at(m, "no-secret-in-commit").why]).toEqual(["It comes with the plugin himmel-guard@himmel, which is not switched on.", "The commit checks of Himmel are not installed in this project."]);
  expect(at(m, "no-git-stash")).toBeUndefined();
});

test("a check that the agent starts is on, and its refusals are counted, not its own faults", async () => {
  const u = user(), row = (ts: string, member: string, outcome: string, reason: string) => JSON.stringify({ ts, members: [{ member, outcome, reason, denyLine: "x" }] });
  u.put(join(u.shop, ".claude/settings.json"), hook("block-read-secrets.sh"));
  u.put(join(u.shop, ".claude/logs/hook-runs.jsonl"), [row("2026-12-01T10:00:00Z", "other.sh", "allow", ""), row("2026-12-02T10:00:00Z", "block-read-secrets.sh", "deny", "RULE"), row("2026-12-03T10:00:00Z", "block-read-secrets.sh", "deny", "RULE"), row("2026-12-04T10:00:00Z", "block-read-secrets.sh", "deny", "INTEGRITY")].join("\n") + "\n");
  const m = await u.read();
  expect([at(m, "secrets-not-read").on, at(m, "secrets-not-read").stopped, m.since]).toEqual([true, { times: 2, last: "2026-12-03T10:00:00Z" }, "2026-12-01T10:00:00Z"]);
  expect([at(m, "no-edit-on-main").on, at(m, "no-secret-in-commit").stopped, at(m, "harmless-run").stopped]).toEqual([false, null, null]);
});

test("a check of a plugin is on when the plugin is switched on, and not known when the settings cannot be read", async () => {
  const u = user(), dir = join(u.home, "plugin");
  u.put(join(dir, "hooks/hooks.json"), hook("block-destructive-commands.sh"));
  u.put(join(u.home, ".claude/plugins/installed_plugins.json"), JSON.stringify({ plugins: { "himmel-guard@himmel": [{ installPath: dir }] } }));
  expect(at(await u.read(), "nothing-destroyed").on).toBe(false);
  u.put(join(u.home, ".claude/settings.json"), JSON.stringify({ enabledPlugins: { "himmel-guard@himmel": true } }));
  expect(at(await u.read(), "nothing-destroyed").on).toBe(true);
  u.put(join(u.home, ".claude/settings.json"), "{ half");
  expect(at(await u.read(), "nothing-destroyed").on).toBeNull();
});

test("a start that needs a file the project does not have is no check, and a start outside the recorded chain is never counted as zero", async () => {
  const u = user();
  u.put(join(u.shop, ".claude/logs/hook-runs.jsonl"), `${JSON.stringify({ ts: "2026-12-01T10:00:00Z", members: [] })}\n`);
  u.plugins({ "himmel-ops": [optional("block-docker-privesc.sh", "block-infra-destroy.sh"), optional("record-hook-integrity.sh"), alone("block-token-shaped-web-query.sh")] });
  let m = await u.read();
  expect([at(m, "servers-not-torn-down").on, at(m, "fingerprint"), at(m, "no-key-in-web-search").on, at(m, "no-key-in-web-search").stopped]).toEqual([false, undefined as never, true, null]);
  expect(at(m, "no-key-in-web-search").switchOff).toContain("himmel-ops@himmel");
  u.put(join(u.shop, "scripts/hooks/block-infra-destroy.sh"), "");
  m = await u.read();
  expect([at(m, "servers-not-torn-down").on, at(m, "servers-not-torn-down").stopped]).toEqual([true, null]);
  u.plugins({ "himmel-guard": [guard("block-destructive-commands.sh")] });
  m = await u.read();
  expect([at(m, "nothing-destroyed").on, at(m, "nothing-destroyed").stopped]).toEqual([true, null]);
});

test("a check that the settings of the agent switch off is off", async () => {
  const u = user(), set = async (extra: object) => { u.put(join(u.shop, ".claude/settings.json"), JSON.stringify({ ...starts(chain("block-edit-on-main.sh"), chain("block-unresolved-cr-merge.sh")), ...extra })); const m = await u.read(); return [at(m, "no-edit-on-main"), at(m, "no-open-findings")]; };
  expect((await set({})).map((c) => c!.on)).toEqual([true, true]);
  const one = await set({ env: { EDIT_ON_MAIN_OK: "1", CR_MERGE_GATE_OK: "1" } });
  expect(one.map((c) => c!.on)).toEqual([false, true]);
  expect([one[0]!.why, one[0]!.switchOff]).toEqual(["It is switched off in the settings of the agent (EDIT_ON_MAIN_OK).", "Start the agent with EDIT_ON_MAIN_OK=1. It is off until you close that session."]);
  expect((await set({ disableAllHooks: true })).map((c) => c!.on)).toEqual([false, false]);
  u.put(join(u.shop, ".claude/settings.local.json"), JSON.stringify({ disableAllHooks: false }));
  expect((await set({ disableAllHooks: true })).map((c) => c!.on)).toEqual([true, true]);
});

test("the check on commands that destroy is off when the user's settings say so", async () => {
  const u = user(), on = async (value?: unknown) => { u.put(join(u.home, ".himmel/config.json"), JSON.stringify(value === undefined ? {} : { policy: { destructive_check: value } })); return at(await u.read(), "nothing-destroyed"); };
  u.put(join(u.shop, ".claude/settings.json"), JSON.stringify(starts(chain("block-destructive-commands.sh"))));
  expect([(await on()).on, (await on("on")).on, (await on("off")).on]).toEqual([true, true, false]);
  expect((await on("off")).why).toBe("It is switched off in your settings.");
  expect((await on()).switchOff).toContain("himmelctl config set policy.destructive_check off");
});

test("the check on foreign text is on only where foreign agents can write and the setting names the project", async () => {
  const u = user(), on = async (scope?: unknown) => { u.put(join(u.home, ".himmel/config.json"), JSON.stringify(scope === undefined ? {} : { policy: { peer_taint_scope: scope } })); return at(await u.read(), "foreign-text").on; };
  u.plugins({ "himmel-ops": [alone("peer-taint-gate.sh")] });
  expect(await on("all")).toBe(false);
  mkdirSync(join(u.home, ".himmel/peer-bridge"), { recursive: true });
  expect([await on(), await on("off"), await on(["himmel"]), await on([join(u.home, "other")])]).toEqual([false, false, false, false]);
  expect([await on("all"), await on(["himmel", u.shop])]).toEqual([true, true]);
  u.put(join(u.home, ".himmel/config.json"), "{ half");
  expect(at(await u.read(), "foreign-text").on).toBe(true);
});

test("the commit checks are on with Himmel's Git hook, each pack only when it is chosen", async () => {
  const u = user(), ids = ["no-secret-in-commit", "main-is-safe", "no-private-traces", "shell-faults"], on = async () => { const m = await u.read(); return ids.map((id) => at(m, id).on); };
  u.put(join(u.shop, ".git/hooks/pre-commit"), 'pack="$hook_dir/himmel-payload/packs/run.sh"\n');
  expect(await on()).toEqual([true, true, false, false]);
  u.put(join(u.shop, ".himmel/packs.conf"), "packs = core\npacks = core, shell\n");
  expect(await on()).toEqual([true, true, false, true]);
  u.put(join(u.shop, ".himmel/config.json"), JSON.stringify({ packs: ["core", "privacy"] }));
  expect(await on()).toEqual([true, true, true, false]);
  u.put(join(u.shop, ".himmel/config.json"), "{ half");
  expect(await on()).toEqual([null, null, null, null]);
});

test("a project with the pre-commit tool has the checks its list names", async () => {
  const u = user();
  u.put(join(u.shop, ".git/hooks/pre-commit"), "exec pre-commit hook-impl\n");
  u.put(join(u.shop, ".pre-commit-config.yaml"), "repos:\n  - repo: local\n    hooks:\n      - id: gitleaks\n      # - id: shellcheck\n");
  const m = await u.read();
  expect([at(m, "no-secret-in-commit").on, at(m, "shell-faults").on]).toEqual([true, false]);
});

test("the address needs the token, only reads, and answers for the project the page was started in", async () => {
  const u = user();
  u.put(join(u.shop, ".claude/settings.json"), hook("block-read-secrets.sh"));
  const s = startServer({ onIdle: () => {}, token: TOKEN, projectRoot: u.shop, env: { ...u.env, CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), HIMMEL_SECRETS_KEYRING: "off" } } as Parameters<typeof startServer>[0]);
  undo.push(() => s.stop());
  const ask = (token: string, method = "GET") => fetch(`http://127.0.0.1:${s.port}/api/checks`, { method, headers: { "x-himmel-token": token } });
  expect([(await ask("no")).status, (await ask(TOKEN, "POST")).status]).toEqual([401, 405]);
  expect(at(await (await ask(TOKEN)).json() as Checks, "secrets-not-read").on).toBe(true);
});

test("the page says on, off and not known, and never a zero where nothing is recorded", () => {
  const check = (id: string, x: object) => ({ id, name: `<b>${id}</b>`, gives: "g", example: "e", whenStopped: "s", whenOff: "o", switchOff: "turn <it>", group: "work", stops: true, on: true, stopped: null, ...x });
  const html = renderChecks({ since: "2026-12-01T10:00:00Z", groups: [{ id: "work", name: "Your work" }], checks: [
    check("a", { stopped: { times: 0, last: null } }), check("b", { limits: "not that" }), check("c", { on: null, why: "unread" }), check("d", { on: false, stopped: { times: 2, last: "2026-12-03T10:00:00Z" } }), check("e", { stops: false }),
  ] }, { open: new Set(["d"]) });
  const part = (id: string) => html.split("<details").find((p: string) => p.includes(`data-check="${id}"`))!;
  expect(part("a")).toContain("It stopped nothing since 1 Dec.");
  expect(part("b")).toContain("is not recorded");
  expect(part("b")).toMatch(/What it does not do<\/dt><dd>not that.*To switch it off<\/dt><dd>turn &lt;it&gt;/);
  expect(part("a")).not.toContain("What it does not do");
  expect(part("c")).toContain("not known");
  expect(part("d")).toMatch(/ open>.*It stopped something 2 times since 1 Dec, last on 3 Dec\./);
  expect(part("e")).toContain("It never stops anything.");
  expect(html).not.toContain("<b>a</b>");
  expect(html).toContain("3 of 5 are on");
  expect(renderChecks(null)).toContain("loading");
  expect(renderChecks(null, { err: true })).toContain("could not be read");
});
