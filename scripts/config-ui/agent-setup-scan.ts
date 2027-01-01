import { createRequire } from "node:module";
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
// @ts-ignore plain CommonJS module shared with the doctor, no types
import * as shared from "../lib/user-scope-filter.cjs";
import { decide } from "../lanes/route.mjs";

const { shortNames } = createRequire(import.meta.url)("../lib/supported-models.cjs");
type Env = Record<string, string | undefined>;
type State = "ok" | "absent" | "error";
export type Verdict = "approved" | "unapproved" | "no-list";
export type Row = { harness: string; scope: "user"; source: string; kind: string; item: string; verdict: Verdict; fix: string };
export type Source = { harness: string; path: string; state: State };
export type AgentSetup = { state: State; scanned_at: string; reason?: string; sources: Source[]; rows: Row[]; catalog: ReturnType<typeof roleCatalog> };

const MAX_ITEM = 300;
const MAX_LISTED = 60;
const NAME = /^[\w.@:+-]{1,120}$/;
const MODEL = /^[\w.@:+/-][\w.@:+/ -]{0,119}$/;
const FIX: Record<string, string> = {
  allow: "Remove this rule from that settings.json, or add it to scripts/lib/approved-user-scope.json in a PR if it is meant to stay.",
  env: "Remove this variable from the env block of that settings.json.",
  hook: "Remove this hook from that settings.json, or add its script to scripts/lib/approved-user-scope.json in a PR if it is meant to stay.",
  skill: "Remove this skill from that skills directory, or add it to scripts/lib/approved-user-scope.json in a PR if it is meant to stay.",
};
const PROFILES = [".claude-openrouter", ".claude-deepseek", ".claude-graphify"];

const missing = (e: any) => !!e && (e.code === "ENOENT" || e.code === "ENOTDIR");
const text = (s: string) => String(shared.redact(s)).slice(0, MAX_ITEM);

function readText(file: string): { state: State; v?: string } {
  try { return { state: "ok", v: readFileSync(file, "utf8") }; } catch (e) { return { state: missing(e) ? "absent" : "error" }; }
}
function readJson(file: string): { state: State; v?: any } {
  const r = readText(file);
  if (r.state !== "ok") return r;
  try { return { state: "ok", v: JSON.parse(r.v!) }; } catch { return { state: "error" }; }
}
function list(dir: string, keep: (name: string, full: string) => boolean): { state: State; names: string[] } {
  try { return { state: "ok", names: readdirSync(dir).filter((n) => NAME.test(n) && keep(n, join(dir, n))).sort() }; } catch (e) { return { state: missing(e) ? "absent" : "error", names: [] }; }
}
const isObj = (v: unknown): v is Record<string, any> => !!v && typeof v === "object" && !Array.isArray(v);
const isDir = (p: string) => { try { return statSync(p).isDirectory(); } catch { return false; } };
const isFile = (p: string) => { try { return statSync(p).isFile(); } catch { return false; } };

function roleCatalog(repo: string) {
  const load = (file: string) => readJson(join(repo, "scripts", "lanes", file)).v;
  const table = load("routing-table.json");
  const registry = load("lanes.json");
  const definitions = load("plugin-profiles.json")?.profiles;
  if (!Array.isArray(table?.rows) || !Array.isArray(registry?.lanes) || !isObj(definitions)) return null;
  const id = (v: unknown, pattern = NAME) => typeof v === "string" && pattern.test(v) ? text(v) : "";
  try {
    const alias = shortNames();
    const profiles = Object.entries(definitions).map(([name, p]) => ({
      name: id(name), inherited: p === null,
      probeOnly: p?.readiness === true,
      readOnly: ["Write", "Edit", "NotebookEdit"].every((tool) => p?.disallowedTools?.includes(tool)),
      gate: p?.gateAllow === true, chief: p?.chiefAllow === true, vm: p?.vmLaunch === true,
      workflowsDisabled: p?.disableWorkflows === true,
      denied: [...new Set([p?.denyTools, p?.disallowedTools].flatMap((list) => Array.isArray(list) ? list.map((tool) => id(tool)) : []))].filter(Boolean),
    })).filter((p) => p.name);
    const routes = [...table.rows, ...(table.site_rows ?? [])].flatMap((row: any) => row.refusal ? [] : row.kinds.map((kind: string) => {
      const isolatedRule = { ...row, when: undefined };
      const result = decide({ ...table, alias, rows: [isolatedRule] }, { lanes: null, trust: "no" }, { kind }, registry);
      const instances = table.claude_instances?.[kind];
      return {
        rule: id(row.id), kind: id(kind), agent: id(result.agent_type), model: id(result.model, MODEL),
        effort: id(result.effort), review: id(result.review),
        profiles: instances === undefined ? null : instances
          .map((instance: unknown) => typeof instance === "string" && id(/^claudeAgent_([a-z0-9-]+)$/.exec(instance)?.[1]))
          .filter(Boolean),
      };
    }));
    return { profiles, routes };
  } catch {
    return null;
  }
}

export function scanAgentSetup(env: Env, now: number): AgentSetup {
  const scanned_at = new Date(now).toISOString();
  const home = env.HOME ?? homedir();
  const repo = env.HIMMEL_REPO || process.cwd();
  const catalog = roleCatalog(repo);
  if (!home) return { state: "absent", scanned_at, reason: "HOME is not set, so no user scope can be read", sources: [], rows: [], catalog };
  const label = (p: string) => text(p.startsWith(home + "/") ? "~" + p.slice(home.length) : p);
  const sources: Source[] = [], rows: Row[] = [];
  const source = (harness: string, path: string, state: State) => sources.push({ harness, path: label(path), state });
  const noList = (harness: string, path: string, kind: string, names: string[]) => {
    for (const item of names.slice(0, MAX_LISTED)) rows.push({ harness, scope: "user", source: label(path), kind, item: text(item), verdict: "no-list", fix: "" });
  };

  const profiles = [{ dir: join(home, ".claude"), full: true }, ...PROFILES.map((p) => ({ dir: join(home, p), full: false }))];
  const addClaude = (items: [string, string, boolean][], from: string) => {
    for (const [kind, item, approved] of items) rows.push({ harness: "Claude Code", scope: "user", source: label(from), kind, item: text(item), verdict: approved ? "approved" : "unapproved", fix: approved ? "" : FIX[kind] });
  };
  for (const { dir, full } of profiles) {
    const file = join(dir, "settings.json"), s = readJson(file);
    if (s.state === "absent" && !full) continue;
    let state: State = s.state;
    if (s.state === "ok") {
      if (isObj(s.v)) addClaude(shared.scan(s.v, repo, full ? {} : { noHooks: true }), file);
      else state = "error";
    }
    source(full ? "Claude Code" : "Claude Code lane profile", file, state);
    if (!full) continue;
    const skills = join(dir, "skills");
    if (isDir(skills)) {
      try { addClaude(shared.scan({}, repo, { skillsDir: skills }), skills); source("Claude Code skills", skills, "ok"); } catch { source("Claude Code skills", skills, "error"); }
    } else source("Claude Code skills", skills, existsSync(skills) ? "error" : "absent");
  }

  const codex = join(env.CODEX_HOME || join(home, ".codex"), "config.toml"), c = readText(codex);
  source("Codex", codex, c.state);
  if (c.state === "ok") noList("Codex", codex, "mcp", [...new Set([...c.v!.matchAll(/^\s*\[mcp_servers\.["']?([\w.@:+-]+?)["']?(?:\.[\w-]+)?\]\s*(?:#.*)?$/gm)].map((m) => m[1]))].filter((n) => NAME.test(n)));

  const gemini = join(home, ".gemini", "settings.json"), g = readJson(gemini);
  source("Gemini", gemini, g.state);
  if (g.state === "ok" && isObj(g.v?.mcpServers)) noList("Gemini", gemini, "mcp", Object.keys(g.v.mcpServers).filter((n) => NAME.test(n)).sort());

  const agy = join(home, ".gemini", "antigravity", "mcp_config.json"), a = readJson(agy);
  source("Antigravity", agy, a.state);
  if (a.state === "ok" && isObj(a.v?.mcpServers)) noList("Antigravity", agy, "mcp", Object.keys(a.v.mcpServers).filter((n) => NAME.test(n)).sort());

  const t3 = join(env.T3CODE_HOME || join(home, ".t3"), "userdata", "providers"), p = list(t3, (_n, full) => isDir(full));
  source("T3", t3, p.state);
  noList("T3", t3, "provider", p.names);

  const units = join(home, ".config", "systemd", "user"), u = list(units, (n, full) => /\.(service|timer|path|socket)$/.test(n) && isFile(full));
  source("systemd user units", units, u.state);
  noList("systemd user units", units, "unit", u.names);

  const state: State = sources.some((s) => s.state === "ok") ? "ok" : sources.some((s) => s.state === "error") ? "error" : "absent";
  return { state, scanned_at, sources, rows, catalog };
}
