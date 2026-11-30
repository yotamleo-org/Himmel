// agent-setup-scan.ts — the read-only scan behind GET /api/agent-setup: how the machine's user-scope agent setup differs from
// scripts/lib/approved-user-scope.json. Claude Code settings and skills (and the lane profiles) are judged by the shared scanner
// (scripts/lib/user-scope-filter.cjs, the one the doctor's C122 runs); the other harnesses are listed with no verdict because
// himmel has no approved list for them. Nothing here writes, and every printed text goes through the shared redact().
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
// @ts-ignore plain CommonJS module shared with the doctor, no types
import * as shared from "../lib/user-scope-filter.cjs";

type Env = Record<string, string | undefined>;
type State = "ok" | "absent" | "error";
export type Verdict = "approved" | "unapproved" | "no-list";
export type Row = { harness: string; scope: "user"; source: string; kind: string; item: string; verdict: Verdict; fix: string };
export type Source = { harness: string; path: string; state: State };
export type AgentSetup = { state: State; scanned_at: string; reason?: string; sources: Source[]; rows: Row[] };

const MAX_ITEM = 300;
const MAX_LISTED = 60;
const NAME = /^[\w.@:+-]{1,120}$/;
const FIX: Record<string, string> = {
  allow: "Remove this rule from that settings.json, or add it to scripts/lib/approved-user-scope.json in a PR if it is meant to stay.",
  env: "Remove this variable from the env block of that settings.json.",
  hook: "Remove this hook from that settings.json, or add its script to scripts/lib/approved-user-scope.json in a PR if it is meant to stay.",
  skill: "Remove this skill from that skills directory, or add it to scripts/lib/approved-user-scope.json in a PR if it is meant to stay.",
};
const PROFILES = [".claude-codex", ".claude-openrouter", ".claude-deepseek", ".claude-graphify"];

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

export function scanAgentSetup(env: Env, now: number): AgentSetup {
  const scanned_at = new Date(now).toISOString();
  const home = env.HOME ?? homedir();
  if (!home) return { state: "absent", scanned_at, reason: "HOME is not set, so no user scope can be read", sources: [], rows: [] };
  const repo = env.HIMMEL_REPO || process.cwd();
  const label = (p: string) => (p.startsWith(home + "/") ? "~" + p.slice(home.length) : p);
  const sources: Source[] = [], rows: Row[] = [];
  const source = (harness: string, path: string, state: State) => sources.push({ harness, path: label(path), state });
  const noList = (harness: string, path: string, kind: string, names: string[]) => {
    for (const item of names.slice(0, MAX_LISTED)) rows.push({ harness, scope: "user", source: label(path), kind, item, verdict: "no-list", fix: "" });
  };

  const profiles = [{ dir: join(home, ".claude"), full: true }, ...PROFILES.map((p) => ({ dir: join(home, p), full: false }))];
  let claudeState: State = "absent";
  for (const { dir, full } of profiles) {
    const file = join(dir, "settings.json"), s = readJson(file);
    if (s.state === "absent" && !full) continue;
    const skills = join(dir, "skills");
    let state: State = s.state;
    if (s.state === "ok" && isObj(s.v)) {
      const items = shared.scan(s.v, repo, full ? { skillsDir: skills } : { noHooks: true }) as [string, string, boolean][];
      for (const [kind, item, approved] of items) rows.push({ harness: "Claude Code", scope: "user", source: label(kind === "skill" ? skills : file), kind, item: text(item), verdict: approved ? "approved" : "unapproved", fix: approved ? "" : FIX[kind] });
    } else if (s.state === "ok") state = "error";
    else if (s.state === "absent" && full) {
      const items = shared.scan({}, repo, { skillsDir: skills }) as [string, string, boolean][];
      for (const [kind, item, approved] of items) rows.push({ harness: "Claude Code", scope: "user", source: label(skills), kind, item: text(item), verdict: approved ? "approved" : "unapproved", fix: approved ? "" : FIX[kind] });
      state = existsSync(skills) ? "ok" : "absent";
    }
    if (state === "ok" || (state === "error" && claudeState === "absent")) claudeState = state;
    if (full || state !== "absent") source(full ? "Claude Code" : "Claude Code lane profile", file, state);
  }

  const codex = join(home, ".codex", "config.toml"), c = readText(codex);
  source("Codex", codex, c.state);
  if (c.state === "ok") noList("Codex", codex, "mcp", [...new Set([...c.v!.matchAll(/^\s*\[mcp_servers\.["']?([\w.@:+-]+?)["']?(?:\.[\w-]+)?\]\s*$/gm)].map((m) => m[1]))].filter((n) => NAME.test(n)));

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
  return { state, scanned_at, sources, rows };
}
