import { accessSync, constants, existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { isAbsolute, join, resolve, sep } from "node:path";

type Env = Record<string, string | undefined>;
type State = "ok" | "absent" | "error";
export type Agent = "Claude Code" | "Codex" | "Antigravity";
export type Origin = "own settings" | "plugin" | "profile" | "project";
export type Entry = { name: string; agent: Agent; from: Origin; on: boolean; spec?: unknown; plugin?: string; why?: string };
export type Answer = { state: "yes" | "no" | "off" | "unchecked"; reason?: string };
export type ServerRow = { name: string; agents: { agent: Agent; from: Origin[]; on: boolean }[]; call_names: string[]; answers: Answer };
type Found = { id: string; reads: string; state: State; found: Record<string, number> | null; reason?: string };

const NAME = /^[\w.:-]{1,120}$/;
const AGENTS: Agent[] = ["Claude Code", "Codex", "Antigravity"];
const WAIT_MS = 2000;
const HELLO = JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "himmel-config-ui", version: "1" } } });

const isObj = (v: unknown): v is Record<string, any> => !!v && typeof v === "object" && !Array.isArray(v);
const missing = (e: any) => !!e && (e.code === "ENOENT" || e.code === "ENOTDIR");
const named = (v: unknown): [string, unknown][] => (isObj(v) ? Object.entries(v).filter(([k]) => NAME.test(k)) : []);

function parsed(file: string, parse: (text: string) => unknown): { state: State; v?: any } {
  let text: string;
  try { text = readFileSync(file, "utf8"); } catch (e) { return { state: missing(e) ? "absent" : "error" }; }
  if (!text.trim()) return { state: "ok", v: {} };
  try { return { state: "ok", v: parse(text) }; } catch { return { state: "error" }; }
}
const toml = (file: string) => parsed(file, (t) => (Bun as any).TOML.parse(t));
const json = (file: string) => parsed(file, (t) => JSON.parse(t));

function newest(dir: string): string | null {
  try {
    const v = readdirSync(dir).filter((n) => statSync(join(dir, n)).isDirectory()).sort((a, b) => a.localeCompare(b, "en", { numeric: true }));
    return v.length ? join(dir, v[v.length - 1]) : null;
  } catch { return null; }
}

function merged(a: unknown, b: unknown): Record<string, any> {
  const out: Record<string, any> = { ...(isObj(a) ? a : {}) };
  for (const [k, v] of Object.entries(isObj(b) ? b : {})) out[k] = isObj(v) && isObj(out[k]) ? merged(out[k], v) : v;
  return out;
}

export function pluginServers(dir: string, kind: ".claude-plugin" | ".codex-plugin"): { servers: Map<string, unknown>; bad: boolean } {
  const servers = new Map<string, unknown>();
  const take = (map: unknown) => { for (const [k, s] of named(map)) if (isObj(s) && !servers.has(k)) servers.set(k, s); };
  const listIn = (v: unknown) => (isObj(v) ? (v.mcpServers ?? v.mcp_servers) : undefined);
  const manifest = json(join(dir, kind, "plugin.json"));
  const at = manifest.v?.mcpServers;
  if (isObj(at)) take(at);
  const file = resolve(dir, typeof at === "string" ? at : ".mcp.json");
  const listed = file.startsWith(resolve(dir) + sep) ? json(file) : { state: "error" as State, v: undefined };
  if (listed.state === "ok") take(listIn(listed.v) ?? listed.v);
  return { servers, bad: manifest.state === "error" || listed.state === "error" };
}

function codexConfigServers(own: { state: State; v?: any }, project: { state: State; v?: any }, trusted: boolean): { entries: Entry[]; sources: Found[] } {
  const entries: Entry[] = [], sources: Found[] = [];
  const user = new Map(named(own.v?.mcp_servers)), local = new Map(named(project.v?.mcp_servers));
  for (const name of new Set([...user.keys(), ...local.keys()])) {
    const spec = merged(user.get(name), trusted ? local.get(name) : undefined);
    if (user.has(name)) entries.push({ name, agent: "Codex", from: "own settings", on: spec.enabled !== false, spec });
    if (local.has(name)) entries.push(trusted ? { name, agent: "Codex", from: "project", on: spec.enabled !== false, spec } : { name, agent: "Codex", from: "project", on: false, why: "not loaded: Codex does not trust the project" });
  }
  sources.push({ id: "mcp-codex", reads: "~/.codex/config.toml → mcp_servers names", state: own.state, found: own.state === "ok" ? { servers: user.size } : null });
  sources.push({ id: "mcp-codex-project", reads: "$HIMMEL_REPO/.codex/config.toml → mcp_servers names", state: project.state, found: project.state === "ok" ? { servers: local.size } : null });
  return { entries, sources };
}

function codexPluginServers(codexHome: string, own: { state: State; v?: any }, project: { state: State; v?: any }, trusted: boolean): { entries: Entry[]; source: Found } {
  const entries: Entry[] = [];
  let on = 0, off = 0, bad = false;
  const userPlugins = isObj(own.v?.plugins) ? own.v.plugins : {}, localPlugins = trusted && isObj(project.v?.plugins) ? project.v.plugins : {};
  for (const id of new Set([...Object.keys(userPlugins), ...Object.keys(localPlugins)])) {
    const set = merged(userPlugins[id], localPlugins[id]);
    const m = /^([\w-][\w.-]*)@([\w-][\w.-]*)$/.exec(id);
    const dir = m && newest(join(codexHome, "plugins", "cache", m[2], m[1]));
    if (!m || !dir) continue;
    const read = pluginServers(dir, ".codex-plugin");
    bad ||= read.bad;
    for (const [name, spec] of read.servers) {
      const one = isObj(set.mcp_servers) ? set.mcp_servers[name] : undefined;
      const enabled = set.enabled !== false && (!isObj(one) || one.enabled !== false) && (spec as any).enabled !== false;
      entries.push({ name, agent: "Codex", from: "plugin", on: enabled, spec, plugin: m[1] });
      if (enabled) on++; else off++;
    }
  }
  const source: Found = { id: "mcp-codex-plugins", reads: "~/.codex/plugins/cache/<marketplace>/<plugin>/<version>/ → server names", state: own.state === "ok" && bad ? "error" : own.state, found: own.state === "ok" && !bad ? { on, off } : null };
  return { entries, source };
}

function antigravityServers(home: string): { entries: Entry[]; source: Found } {
  const entries: Entry[] = [];
  const files = [join(home, ".gemini", "config", "mcp_config.json"), join(home, ".gemini", "antigravity", "mcp_config.json")].map(json);
  const state: State = files.some((f) => f.state === "error") ? "error" : files.some((f) => f.state === "ok") ? "ok" : "absent";
  const seen = new Set<string>();
  for (const f of files) for (const [name, spec] of named(f.v?.mcpServers)) {
    if (seen.has(name)) continue;
    seen.add(name);
    entries.push({ name, agent: "Antigravity", from: "own settings", on: !isObj(spec) || (spec.disabled !== true && spec.enabled !== false), spec });
  }
  const source: Found = { id: "mcp-antigravity", reads: "~/.gemini/config/ and ~/.gemini/antigravity/ mcp_config.json → .mcpServers names", state, found: state === "ok" ? { servers: seen.size } : null,
    ...(state === "ok" && !seen.size ? { reason: "none" } : {}) };
  return { entries, source };
}

export function codexAndAntigravity(env: Env, home: string, repo: string): { entries: Entry[]; sources: Found[] } {
  const codexHome = env.CODEX_HOME || join(home, ".codex");
  const own = toml(join(codexHome, "config.toml")), project = toml(join(repo, ".codex", "config.toml"));
  const trusted = isObj(own.v?.projects) && isObj(own.v.projects[repo]) && own.v.projects[repo].trust_level === "trusted";
  const config = codexConfigServers(own, project, trusted);
  const plugins = codexPluginServers(codexHome, own, project, trusted);
  const antigravity = antigravityServers(home);
  return {
    entries: [...config.entries, ...plugins.entries, ...antigravity.entries],
    sources: [...config.sources, plugins.source, antigravity.source],
  };
}

export function serverRows(entries: Entry[]): ServerRow[] {
  const names = [...new Set(entries.map((e) => e.name))].sort((a, b) => a.localeCompare(b));
  return names.map((name) => {
    const mine = entries.filter((e) => e.name === name);
    const agents = AGENTS.filter((a) => mine.some((e) => e.agent === a)).map((agent) => {
      const list = mine.filter((e) => e.agent === agent);
      return { agent, from: [...new Set(list.map((e) => e.from))], on: list.some((e) => e.on) };
    });
    const call_names = [...new Set([name, ...mine.filter((e) => e.plugin).map((e) => `plugin_${e.plugin}_${name}`)])];
    const why = mine.every((e) => e.why === mine[0].why) ? mine[0].why : undefined;
    return { name, agents, call_names, answers: agents.some((a) => a.on) ? { state: "unchecked" } : { state: "off", reason: why ?? "switched off" } };
  });
}

function bare(url: string): string | null {
  try {
    const u = new URL(url);
    if (u.protocol !== "http:" && u.protocol !== "https:") return null;
    u.username = u.password = u.search = u.hash = "";
    return u.href;
  } catch { return null; }
}

function reply(text: string): "result" | "error" | null {
  for (const part of [text, ...text.split("\n").filter((l) => l.startsWith("data:")).map((l) => l.slice(5))]) {
    try {
      const m = JSON.parse(part);
      if (isObj(m) && m.jsonrpc === "2.0" && m.id === 1) return isObj(m.result) ? "result" : isObj(m.error) ? "error" : null;
    } catch {}
  }
  return null;
}

async function read(r: Response, enough: (seen: string) => boolean): Promise<string> {
  const reader = r.body?.getReader();
  const text = new TextDecoder();
  let seen = "";
  while (reader && seen.length < 65536 && !enough(seen)) {
    const { done, value } = await reader.read();
    if (done) break;
    seen += text.decode(value, { stream: true });
  }
  reader?.cancel().catch(() => {});
  return seen;
}

function programFound(command: string, env: Env): boolean {
  if (!isAbsolute(command)) return !!Bun.which(command, { PATH: env.PATH ?? "" });
  try { accessSync(command, constants.X_OK); return statSync(command).isFile(); } catch { return false; }
}

async function ask(spec: unknown, env: Env): Promise<Answer> {
  const s = isObj(spec) ? spec : {};
  const url = [s.url, s.serverUrl, s.httpUrl].find((u) => typeof u === "string" && u);
  if (url) {
    const to = url.includes("${") ? null : bare(url);
    if (!to) return { state: "unchecked", reason: "its address cannot be read as it stands" };
    const stream = s.type === "sse";
    try {
      const r = await fetch(to, { method: stream ? "GET" : "POST", redirect: "manual", signal: AbortSignal.timeout(WAIT_MS), headers: { "Content-Type": "application/json", Accept: stream ? "text/event-stream" : "application/json, text/event-stream" }, ...(stream ? {} : { body: HELLO }) });
      if (r.ok && stream) {
        const opens = /^event:\s*endpoint\s*$/m;
        if (opens.test(await read(r, (seen) => opens.test(seen)))) return { state: "yes" };
      } else if (r.ok) {
        const got = reply(await read(r, (seen) => reply(seen) !== null));
        if (got === "result") return { state: "yes" };
        if (got === "error") return { state: "no", reason: "it answers with an error" };
      } else r.body?.cancel().catch(() => {});
      if (r.status === 401 || r.status === 403) return { state: "yes", reason: "it asks for a sign-in, which this check does not send" };
      if (r.status === 404) return { state: "no", reason: "nothing at its address (HTTP 404)" };
      if (r.status >= 500) return { state: "no", reason: `server error (HTTP ${r.status})` };
      return { state: "no", reason: `its reply is not a tool server's (HTTP ${r.status})` };
    } catch (e: any) {
      return { state: "no", reason: e?.name === "TimeoutError" ? `no reply within ${WAIT_MS / 1000} s` : "cannot connect" };
    }
  }
  const command = typeof s.command === "string" ? s.command : "";
  if (!command) return { state: "unchecked", reason: "its entry names no program or address" };
  if (command.includes("${") || (command.includes("/") && !isAbsolute(command))) return { state: "unchecked", reason: "its program path depends on the session" };
  return programFound(command, env)
    ? { state: "unchecked", reason: "starts with each session; its program is installed" }
    : { state: "no", reason: "its program is not found" };
}

export async function answerServers(rows: ServerRow[], entries: Entry[], env: Env, home: string): Promise<ServerRow[]> {
  const notesOff = env.QMD_DAEMON_DISABLED === "1" || existsSync(env.QMD_DAEMON_OFF_FLAG || join(home, ".himmel", "state", "qmd-daemon.off"));
  const notesBusy = existsSync(env.QMD_MAINTENANCE_MARKER || join(env.XDG_CACHE_HOME || join(home, ".cache"), "qmd", ".maintenance.lock.marker"));
  return Promise.all(rows.map(async (row) => {
    if (row.answers.state === "off") return row;
    if (row.name === "qmd" && notesOff) return { ...row, answers: { state: "off" as const, reason: "switched off for maintenance" } };
    const targets = new Map<string, { spec: unknown; agents: Set<Agent> }>();
    for (const e of entries) {
      if (e.name !== row.name || !e.on) continue;
      const s = isObj(e.spec) ? e.spec : {};
      const key = JSON.stringify([s.url, s.serverUrl, s.httpUrl, s.command, s.type === "sse"]);
      const t = targets.get(key) ?? { spec: e.spec, agents: new Set<Agent>() };
      t.agents.add(e.agent);
      targets.set(key, t);
    }
    const got = await Promise.all([...targets.values()].map(async (t) => ({ a: await ask(t.spec, env), agents: [...t.agents] })));
    const failed = got.find((g) => g.a.state === "no");
    const pick = failed ?? got.find((g) => g.a.state === "yes") ?? got.find((g) => g.a.reason) ?? got[0];
    let answers: Answer = pick ? pick.a : row.answers;
    if (failed && got.some((g) => g.a.state !== "no")) answers = { ...answers, reason: `${failed.agents.join(", ")}: ${answers.reason}` };
    if (answers.state === "no" && row.name === "qmd" && notesBusy) answers = { state: "off", reason: "maintenance is running" };
    return { ...row, answers };
  }));
}
