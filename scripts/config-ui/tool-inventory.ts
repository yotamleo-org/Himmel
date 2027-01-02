import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join } from "node:path";
import { answerServers, codexAndAntigravity, pluginServers, serverRows, type Entry, type ServerRow } from "./tool-servers";

type Env = Record<string, string | undefined>;
type State = "ok" | "absent" | "error";
type Read = { state: State; v?: any };
export type Source = { id: string; reads: string; state: State; reason?: string; found: Record<string, number> | null };
export type InvTool = { kind: string; source: string; name: string; configured_in?: string[]; loads_in_chief?: boolean; off_here?: boolean };
export type InvHook = { kind: "hook"; source: string; name: string; wired: [string, string][]; runs_twice: boolean; declared_dual?: true };
export type Cli = { name: string; path: string | null; version: string | null; state: State };
export type Inventory = { state: State; scanned_at: string; sources: Source[]; tools: InvTool[]; hooks: InvHook[]; clis: Cli[]; servers: ServerRow[] };
const asked = new WeakMap<Inventory, Entry[]>();
/** One start of a script by the agent. needs: a file of the project without which this start does nothing. recorded: what it stops is written down. */
export type Start = { name: string; source: string; needs?: string; recorded: boolean };
const started = new WeakMap<Inventory, { starts: Start[]; settings: Record<string, any>[] }>();
/** What the agent really starts, and its settings from the weakest to the strongest. */
export const startsOf = (inv: Inventory) => started.get(inv)!;

export const CLIS = ["rtk", "qmd", "gh", "bun", "node", "codex", "skillspector"];
const RUNNERS = new Set(["run-hook-with-bash.js", "run-node.sh", "translate-tool-call.sh", "ask-program.sh"]);
const SCRIPT = /^[\w.-]+\.(?:sh|bash|js|mjs|cjs|py|ts)$/;
const NAME = /^[\w.:-]{1,120}$/;
const SKIPS = /guardrail-skip-in-himmel|translate-tool-call\.sh"? --himmel-skip /;
const DECLARED_DUALS = new Set(["redirect-webfetch-walled-hosts.sh"]);

function readJson(file: string): Read {
  let text: string;
  try { text = readFileSync(file, "utf8"); } catch (e) { return { state: missing(e) ? "absent" : "error" }; }
  try { return { state: "ok", v: JSON.parse(text) }; } catch { return { state: "error" }; }
}
const isObj = (v: unknown): v is Record<string, any> => !!v && typeof v === "object" && !Array.isArray(v);
type Bad = { hit: boolean };
const missing = (e: any) => !!e && (e.code === "ENOENT" || e.code === "ENOTDIR");
const ls = (dir: string, bad: Bad) => { try { return readdirSync(dir).filter((n) => NAME.test(n)).sort(); } catch (e) { if (!missing(e)) bad.hit = true; return []; } };
const isFile = (file: string, bad: Bad) => { try { return statSync(file).isFile(); } catch (e) { if (!missing(e)) bad.hit = true; return false; } };
const stem = (n: string) => n.replace(/\.[^.]+$/, "");
const specOf = (v: unknown, k: string): unknown => (isObj(v) && isObj(v.mcpServers) ? v.mcpServers[k] : undefined);
const mcpKeys = (v: unknown) => isObj(v) && isObj(v.mcpServers) ? Object.keys(v.mcpServers).filter((k) => NAME.test(k)) : [];

function wirings(hooks: unknown) {
  const out: { event: string; matcher: string; scripts: string[]; skips: boolean; recorded: boolean; needs: Map<string, string> }[] = [];
  if (!isObj(hooks)) return out;
  for (const [event, groups] of Object.entries(hooks)) {
    if (!Array.isArray(groups)) continue;
    for (const g of groups) for (const h of isObj(g) && Array.isArray(g.hooks) ? g.hooks : []) {
      if (!isObj(h) || typeof h.command !== "string") continue;
      const scripts = [...new Set(h.command.split(/[\s"'`;|&()]+/).map((t: string) => basename(t)).filter((b: string) => SCRIPT.test(b) && !RUNNERS.has(b)))] as string[];
      out.push({ event, matcher: typeof g.matcher === "string" && g.matcher ? g.matcher : "*", scripts, skips: SKIPS.test(h.command), recorded: /\s--chain\s/.test(h.command) && !/\s--each\s/.test(h.command),
        needs: new Map([...h.command.matchAll(/--optional\s+["']?\$\{?CLAUDE_PROJECT_DIR\}?\/([^\s"']+)/g)].map((m) => [basename(m[1]!), m[1]!])) });
    }
  }
  return out;
}

function cliRow(name: string, env: Env, home: string): Cli {
  const path = Bun.which(name, { PATH: env.PATH ?? "" });
  if (!path) return { name, path: null, version: null, state: "absent" };
  const shown = path.startsWith(home + "/") ? "~" + path.slice(home.length) : path;
  try {
    const r = Bun.spawnSync([path, "--version"], { env: { PATH: env.PATH ?? "", HOME: home }, stdin: "ignore", stdout: "pipe", stderr: "ignore", timeout: 5000 });
    const line = r.exitCode === 0 ? r.stdout.toString().split("\n")[0].trim() : "";
    const version = line.replace(new RegExp(`^${name}\\b`, "i"), "").replace(/^\s*version\b/i, "").trim().slice(0, 60);
    return version ? { name, path: shown, version, state: "ok" } : { name, path: shown, version: null, state: "error" };
  } catch { return { name, path: shown, version: null, state: "error" }; }
}

export function scanToolInventory(env: Env, now: number, { clis: probe = true }: { clis?: boolean } = {}): Inventory {
  const home = env.HOME || homedir(), repo = env.HIMMEL_REPO || process.cwd(), claude = join(home, ".claude");
  const sources: Source[] = [], tools: InvTool[] = [], hookRows = new Map<string, InvHook>(), skipping = new Map<string, boolean>();
  const source = (id: string, reads: string, state: State, found: Record<string, number> | null, reason?: string) =>
    sources.push({ id, reads, state, ...(reason ? { reason } : {}), found: state === "ok" ? found : null });
  const starts: (Start & { skips: boolean })[] = [];
  const addHooks = (src: string, list: ReturnType<typeof wirings>) => {
    for (const w of list) for (const name of w.scripts) {
      const key = `${src}\0${name}`, row = hookRows.get(key) || { kind: "hook" as const, source: src, name, wired: [], runs_twice: false };
      if (!row.wired.some(([e, m]) => e === w.event && m === w.matcher)) row.wired.push([w.event, w.matcher]);
      hookRows.set(key, row);
      starts.push({ name, source: src, needs: w.needs.get(name), recorded: w.recorded, skips: w.skips });
      skipping.set(key, (skipping.get(key) ?? true) && w.skips);
    }
  };

  const settings: Record<string, Read> = { project: readJson(join(repo, ".claude", "settings.json")), user: readJson(join(claude, "settings.json")), local: readJson(join(repo, ".claude", "settings.local.json")) };
  const reads: Record<string, string> = { project: "$HIMMEL_REPO/.claude/settings.json → .hooks", user: "~/.claude/settings.json → .hooks", local: "$HIMMEL_REPO/.claude/settings.local.json → .hooks" };
  for (const scope of ["project", "user", "local"]) {
    const s = settings[scope], list = s.state === "ok" ? wirings(s.v?.hooks) : [];
    if (s.state === "ok") addHooks(scope, list);
    source(`hooks-${scope}`, reads[scope], s.state,
      { wirings: list.length, scripts: new Set(list.flatMap((w) => w.scripts)).size });
  }

  const installed = readJson(join(claude, "plugins", "installed_plugins.json"));
  const enabled: Record<string, boolean> = {};
  for (const scope of ["user", "project", "local"]) { const e = settings[scope].v?.enabledPlugins; if (isObj(e)) for (const [id, on] of Object.entries(e)) enabled[id] = on === true; }
  const plugins = installed.state === "ok" && isObj(installed.v?.plugins) ? installed.v.plugins : {};
  const ids = Object.keys(plugins).filter((id) => /^[\w.-]+@[\w.-]+$/.test(id)).sort();
  const pathOf = (id: string) => { const e = Array.isArray(plugins[id]) ? plugins[id].filter((x: any) => isObj(x) && typeof x.installPath === "string") : []; return e.length ? e[e.length - 1].installPath as string : null; };
  const on = ids.filter((id) => enabled[id] && pathOf(id));
  source("plugins", "~/.claude/plugins/installed_plugins.json · user, project and local settings → .enabledPlugins", installed.state, { on: on.length, installed: ids.length });
  const items = { skills: 0, commands: 0, agents: 0, hook_wirings: 0 }, pluginMcp = new Map<string, string>();
  let offMcp = 0;
  const entries: Entry[] = [];
  const itemsBad: Bad = { hit: false }, mcpBad: Bad = { hit: false };
  for (const id of ids) {
    const dir = pathOf(id);
    if (!dir) continue;
    const read = pluginServers(dir, ".claude-plugin");
    if (read.bad) mcpBad.hit = true;
    const servers = new Set(read.servers.keys());
    for (const [name, spec] of read.servers) entries.push({ name, agent: "Claude Code", from: "plugin", on: on.includes(id), plugin: id.split("@")[0], spec });
    if (!on.includes(id)) { offMcp += servers.size; continue; }
    const plugin = id.split("@")[0];
    const skills = [...ls(join(dir, "skills"), itemsBad).filter((n) => isFile(join(dir, "skills", n, "SKILL.md"), itemsBad)), ...(isFile(join(dir, "SKILL.md"), itemsBad) ? [plugin] : [])];
    for (const n of new Set(skills)) { tools.push({ kind: "skill", source: id, name: `${plugin}:${n}` }); items.skills++; }
    for (const n of ls(join(dir, "commands"), itemsBad).filter((n) => n.endsWith(".md"))) { tools.push({ kind: "cmd", source: id, name: `${plugin}:${stem(n)}` }); items.commands++; }
    for (const n of ls(join(dir, "agents"), itemsBad).filter((n) => n.endsWith(".md"))) { tools.push({ kind: "agent", source: id, name: `${plugin}:${stem(n)}` }); items.agents++; }
    const hooks = readJson(join(dir, "hooks", "hooks.json")), list = hooks.state === "ok" ? wirings(hooks.v?.hooks) : [];
    if (hooks.state === "error") itemsBad.hit = true;
    addHooks(id, list); items.hook_wirings += list.length;
    for (const s of servers) if (!pluginMcp.has(s)) pluginMcp.set(s, id);
  }
  source("plugin-items", "<installPath>/skills/*/SKILL.md · commands/*.md · agents/*.md · hooks/hooks.json", installed.state === "ok" && itemsBad.hit ? "error" : installed.state, items);

  const local = (root: string, src: string, skillDirs: string[], withWorkflows: boolean, bad: Bad) => {
    const skills = new Set(skillDirs.flatMap((d) => ls(d, bad).filter((n) => isFile(join(d, n, "SKILL.md"), bad))));
    const commands = ls(join(root, "commands"), bad).filter((n) => n.endsWith(".md")).map(stem), agents = ls(join(root, "agents"), bad).filter((n) => n.endsWith(".md")).map(stem);
    const workflows = withWorkflows ? ls(join(root, "workflows"), bad).filter((n) => isFile(join(root, "workflows", n), bad)).map(stem) : [];
    for (const n of skills) tools.push({ kind: "skill", source: src, name: n });
    for (const n of commands) tools.push({ kind: "cmd", source: src, name: n });
    for (const n of agents) tools.push({ kind: "agent", source: src, name: n });
    for (const n of workflows) tools.push({ kind: "wf", source: src, name: n });
    return { skills: skills.size, commands: commands.length, agents: agents.length, ...(withWorkflows ? { workflows: workflows.length } : {}) };
  };
  const projectDir = join(repo, ".claude"), projectBad: Bad = { hit: false }, userBad: Bad = { hit: false };
  const projectFound = existsSync(projectDir) ? local(projectDir, "project", [join(projectDir, "skills")], true, projectBad) : null;
  source("project-claude", "$HIMMEL_REPO/.claude/skills/*/SKILL.md · commands/*.md · agents/*.md · workflows/*", !projectFound ? "absent" : projectBad.hit ? "error" : "ok", projectFound);
  const synced = ls(join(claude, "skills", "synced"), userBad).map((b) => join(claude, "skills", "synced", b));
  const userFound = existsSync(claude) ? local(claude, "user", [join(claude, "skills"), ...synced], false, userBad) : null;
  source("user-claude", "~/.claude/skills/synced/<bucket>/<name>/SKILL.md · ~/.claude/skills/*/SKILL.md · commands/*.md · agents/*.md", !userFound ? "absent" : userBad.hit ? "error" : "ok", userFound);

  const configured = new Map<string, Set<string>>();
  const note = (server: string, src: string) => { const s = configured.get(server) || new Set(); s.add(src); configured.set(server, s); };
  const user = readJson(join(home, ".claude.json"));
  const userServers = user.state === "ok" ? mcpKeys(user.v) : [];
  const disabled = new Set<string>(user.state === "ok" && isObj(user.v.projects) && isObj(user.v.projects[repo]) && Array.isArray(user.v.projects[repo].disabledMcpServers)
    ? user.v.projects[repo].disabledMcpServers.filter((k: unknown) => typeof k === "string") : []);
  for (const k of userServers) note(k, "mcp-user");
  const here = user.state === "ok" && isObj(user.v.projects) && isObj(user.v.projects[repo]) ? user.v.projects[repo] : {};
  for (const k of userServers) entries.push({ name: k, agent: "Claude Code", from: "own settings", on: !disabled.has(k), spec: specOf(user.v, k) });
  for (const k of mcpKeys(here)) entries.push({ name: k, agent: "Claude Code", from: "project", on: !disabled.has(k), spec: specOf(here, k) });
  source("mcp-user", "~/.claude.json → .mcpServers keys · .projects[$HIMMEL_REPO].disabledMcpServers", user.state, { servers: userServers.length, off_here: userServers.filter((k) => disabled.has(k)).length });
  const profileBad: Bad = { hit: false }, profileRoot = join(home, ".himmel", "launch-profiles"), profileDirs = ls(profileRoot, profileBad).filter((n) => n.startsWith("mcp-"));
  let profileState: State = profileDirs.length ? "ok" : "absent";
  const profileServers = new Set<string>(), chiefServers = new Set<string>();
  for (const d of profileDirs) for (const f of ls(join(profileRoot, d), profileBad).filter((n) => n.endsWith(".mcp.json"))) {
    const r = readJson(join(profileRoot, d, f));
    if (r.state === "error") profileState = "error";
    for (const k of mcpKeys(r.v)) {
      profileServers.add(k); if (f === "chief.mcp.json") chiefServers.add(k);
      entries.push({ name: k, agent: "Claude Code", from: "profile", on: !disabled.has(k), spec: specOf(r.v, k) });
    }
  }
  if (profileBad.hit) profileState = "error";
  if (profileState === "ok") for (const k of profileServers) note(k, "mcp-profiles");
  source("mcp-profiles", "~/.himmel/launch-profiles/mcp-*/<profile>.mcp.json → .mcpServers keys", profileState, { servers: profileServers.size, profiles: profileDirs.length });
  const project = readJson(join(repo, ".mcp.json")), projectServers = project.state === "ok" ? mcpKeys(project.v) : [];
  for (const k of projectServers) note(k, "mcp-project");
  const projectOff = new Set<unknown>([here, ...Object.values(settings).map((s) => s.v)].flatMap((v) => (isObj(v) && Array.isArray(v.disabledMcpjsonServers) ? v.disabledMcpjsonServers : [])));
  const approvals = [here, ...Object.values(settings).map((s) => s.v)].filter(isObj);
  const all = [settings.local, settings.project, settings.user].map((s) => s.v).concat(here).find((v) => isObj(v) && typeof v.enableAllProjectMcpServers === "boolean")?.enableAllProjectMcpServers === true;
  const approved = (k: string) => all || approvals.some((v) => Array.isArray(v.enabledMcpjsonServers) && v.enabledMcpjsonServers.includes(k));
  const projects = user.state === "ok" && isObj(user.v.projects) ? user.v.projects : {};
  let trusted = false;
  for (let dir = repo; !trusted; dir = dirname(dir)) {
    trusted = isObj(projects[dir]) && projects[dir].hasTrustDialogAccepted === true;
    if (dir === dirname(dir)) break;
  }
  for (const k of projectServers) {
    const off = projectOff.has(k) || disabled.has(k), waiting = off ? null : !trusted ? "not loaded: Claude Code does not trust the project" : approved(k) ? null : "not loaded: waiting for approval";
    entries.push({ name: k, agent: "Claude Code", from: "project", on: !off && !waiting, spec: specOf(project.v, k), ...(waiting ? { why: waiting } : {}) });
  }
  source("mcp-project", "$HIMMEL_REPO/.mcp.json", project.state, { servers: projectServers.length });
  for (const k of pluginMcp.keys()) note(k, "mcp-plugins");
  source("mcp-plugins", "<installPath>/.mcp.json · .claude-plugin/plugin.json → .mcpServers keys", installed.state === "ok" && mcpBad.hit ? "error" : installed.state, { on: pluginMcp.size, off: offMcp });
  for (const [server, from] of [...configured].sort(([a], [b]) => a.localeCompare(b))) {
    const list = ["mcp-user", "mcp-profiles", "mcp-project", "mcp-plugins"].filter((s) => from.has(s));
    tools.push({ kind: "mcp", source: list.some((s) => s !== "mcp-plugins") ? "mcp-config" : pluginMcp.get(server)!, name: server,
      configured_in: list, loads_in_chief: chiefServers.has(server), off_here: disabled.has(server) });
  }
  for (const e of entries) if (e.plugin && disabled.has(`plugin:${e.plugin}:${e.name}`)) e.on = false;
  const others = codexAndAntigravity(env, home, repo);
  entries.push(...others.entries);
  for (const s of others.sources) source(s.id, s.reads, s.state, s.found, s.reason);
  source("mcp-runtime", "a live session's tool list (mcp__<server>__*)", "absent", null, "source unknown: read from recorded calls");
  source("core", "a recorded session's tool, skill and agent lists", "absent", null, "needs a session record");

  const clis = probe ? CLIS.map((name) => cliRow(name, env, home)) : [];
  source("clis", "command -v <cli> · <cli> --version (5 s timeout)", clis.some((c) => c.state !== "absent") ? "ok" : "absent",
    { found: clis.filter((c) => c.state !== "absent").length, missing: clis.filter((c) => c.state === "absent").length });
  const db = join(home, ".local", "share", "rtk", "history.db");
  let bytes = 0, dbState: State = "ok";
  try { bytes = statSync(db).size; } catch (e) { dbState = missing(e) ? "absent" : "error"; }
  source("rtk-history", "~/.local/share/rtk/history.db, opened read-only", dbState, { bytes });

  const hooks = [...hookRows.values()], inProject = new Set(hooks.filter((h) => h.source === "project").map((h) => h.name));
  const counts = (h: InvHook) => !(skipping.get(`${h.source}\0${h.name}`) && inProject.has(h.name));
  for (const h of hooks) {
    const peer = hooks.some((x) => x.name === h.name && x.source !== h.source && counts(x));
    const pair = hooks.filter((x) => x.name === h.name && counts(x)).every((x) => x.source === "project" || x.source.startsWith("himmel-ops@"));
    if (DECLARED_DUALS.has(h.name) && peer && pair) h.declared_dual = true;
    else h.runs_twice = counts(h) && peer;
  }
  const state: State = sources.some((s) => s.state === "ok") ? "ok" : sources.some((s) => s.state === "error") ? "error" : "absent";
  const inv: Inventory = { state, scanned_at: new Date(now).toISOString(), sources, tools, hooks: hooks.sort((a, b) => a.source.localeCompare(b.source) || a.name.localeCompare(b.name)), clis, servers: serverRows(entries) };
  asked.set(inv, entries);
  started.set(inv, { starts: starts.filter((s) => !(s.skips && inProject.has(s.name))), settings: ["user", "project", "local"].map((scope) => settings[scope]!.v).filter(isObj) });
  return inv;
}

export function eligibleFromInventory(inv: Inventory): Record<string, string[]> | null {
  const sources = inv.sources.filter((s) => s.id.startsWith("hooks-"));
  if (!sources.some((s) => s.state === "ok") || sources.some((s) => s.state === "error")) return null;
  const out: Record<string, string[]> = {};
  for (const h of inv.hooks) {
    if (!h.name.endsWith(".sh")) continue;
    const name = h.name.slice(0, -3), matchers = h.wired.filter(([event]) => event === "PreToolUse" || event === "PermissionRequest").map(([, matcher]) => matcher);
    if (matchers.length) out[name] = [...new Set([...(out[name] || []), ...matchers])];
  }
  return out;
}

const cache = new Map<string, Inventory>();
export function readToolInventory(env: Env, now: number, rescan = false): Inventory {
  const key = `${env.HOME || homedir()}\0${env.HIMMEL_REPO || process.cwd()}`;
  if (rescan || !cache.has(key)) cache.set(key, scanToolInventory(env, now));
  return cache.get(key)!;
}

export async function answeredInventory(env: Env, now: number, rescan = false): Promise<Inventory> {
  const inv = readToolInventory(env, now, rescan);
  const live = scanToolInventory(env, now, { clis: false });
  const sources = live.sources.map((s) => (s.id === "clis" ? inv.sources.find((x) => x.id === "clis") ?? s : s));
  return { ...live, sources, scanned_at: inv.scanned_at, clis: inv.clis, servers: await answerServers(live.servers, asked.get(live) ?? [], env, env.HOME || homedir()) };
}
