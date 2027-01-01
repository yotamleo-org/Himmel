// The Checks page: what each check of Himmel gives the user, whether it runs in this project, and how often it stopped something.
import { execFile } from "node:child_process";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { lastRows } from "./status-start";
import { scanToolInventory } from "./tool-inventory";

type Env = Record<string, string | undefined>;
type Source = { kind: string; path: string; hook?: string };
type Switch = { kind: "env"; keys: string[] } | { kind: "plugin"; key: string } | { kind: "config"; key: string; value?: string };
type Listed = {
  id: string; name: string; gives: string; example: string; whenStopped: string; whenOff: string; switch: Switch | null; group: string;
  stops: boolean; audience: "everybody" | "maintainers"; members: string[]; sources: Source[];
};
/** on = null: it could not be read. stopped = null: this kind of check leaves no record. */
export type Check = Pick<Listed, "id" | "name" | "gives" | "example" | "whenStopped" | "whenOff" | "group" | "stops"> & { on: boolean | null; why?: string; stopped: { times: number; last: string | null } | null };
export type Checks = { groups: { id: string; name: string }[]; checks: Check[]; since: string | null };

const LIST = join(import.meta.dir, "..", "guardrails", "checks.json");
const read = (file: string): string | null => { try { return readFileSync(file, "utf8"); } catch (e) { if (["ENOENT", "ENOTDIR"].includes((e as NodeJS.ErrnoException).code ?? "")) return null; throw e; } };

/** The text of the Git hooks that run in this project. */
function gitHooks(repo: string): Promise<string> {
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith("GIT_")));
  return new Promise((done) => execFile("git", ["-C", repo, "rev-parse", "--path-format=absolute", "--git-path", "hooks"], { env, timeout: 5000 }, (err, out) => {
    done(err ? "" : ["pre-commit", "commit-msg", "pre-push"].map((h) => read(join(String(out).trim(), h)) ?? "").join("\n"));
  }));
}

/** The packs of commit checks this project chose, read where the packs themselves read them. */
function packsOf(env: Env, repo: string): string[] {
  const list = (v: unknown) => (Array.isArray(v) ? v.map(String) : typeof v === "string" ? v.split(/[\s,]+/) : []).filter(Boolean);
  const conf = /^\s*packs\s*=\s*(.*)$/m.exec(read(join(repo, ".himmel", "packs.conf")) ?? "")?.[1];
  for (const v of [env.HIMMEL_PACKS, JSON.parse(read(join(repo, ".himmel", "config.json")) ?? "{}").packs, conf]) if (list(v).length) return list(v);
  return ["core"];
}

async function commitCheck(c: Listed, env: Env, repo: string): Promise<{ on: boolean; why?: string }> {
  const hooks = await gitHooks(repo);
  if (hooks.includes("packs/run.sh")) {
    const pack = c.switch?.kind === "config" && c.switch.key === "packs" ? c.switch.value! : "core";
    if (!c.sources.some((s) => s.path.endsWith("precommit-packs/run.sh"))) return { on: false };
    return packsOf(env, repo).includes(pack) ? { on: true } : { on: false, why: `The pack "${pack}" of the commit checks is not chosen for this project.` };
  }
  const config = /pre-commit/.test(hooks) ? read(join(repo, ".pre-commit-config.yaml")) ?? "" : "";
  const named = c.sources.some((s) => (s.hook ? new RegExp(`\\bid: ${s.hook}\\s*$`, "m").test(config) : config.includes(s.path)));
  return named ? { on: true } : { on: false, why: "The commit checks of Himmel are not installed in this project." };
}

export async function readChecks(env: Env, repo: string, now: number): Promise<Checks> {
  const { groups, checks } = JSON.parse(readFileSync(LIST, "utf8")) as { groups: Checks["groups"]; checks: Listed[] };
  const inventory = scanToolInventory({ ...env, HIMMEL_REPO: repo }, now, { clis: false }), wired = new Set(inventory.hooks.map((h) => h.name));
  const blind = inventory.sources.some((s) => s.state === "error" && (s.id.startsWith("hooks-") || s.id.startsWith("plugin")));
  const rows = lastRows(join(repo, ".claude", "logs", "hook-runs.jsonl"));
  const denials = (rows ?? []).flatMap((r) => (Array.isArray(r.members) ? r.members : []).filter((m) => m?.outcome === "deny" && m.reason === "RULE").map((m) => ({ member: String(m.member), at: String(r.ts ?? "") })));
  const stateOf = async (c: Listed): Promise<{ on: boolean | null; why?: string }> => {
    try {
      if (!c.members.length) return await commitCheck(c, env, repo);
      if (c.members.some((m) => wired.has(m))) {
        const scope = c.switch?.kind === "config" && c.switch.key === "policy.peer_taint_scope" ? JSON.parse(read(join(env.HOME || homedir(), ".himmel", "config.json")) ?? "{}").policy?.peer_taint_scope : undefined;
        return scope === "off" ? { on: false, why: "It is switched off in your settings." } : { on: true };
      }
      if (blind) return { on: null, why: "The settings of the agent could not be read." };
      return { on: false, why: c.switch?.kind === "plugin" ? `It comes with the plugin ${c.switch.key}, which is not switched on.` : "No agent in this project is connected to it." };
    } catch { return { on: null, why: "Its settings could not be read." }; }
  };
  const all = await Promise.all(checks.map(async (c): Promise<Check & { audience: Listed["audience"] }> => {
    const { id, name, gives, example, whenStopped, whenOff, group, stops, audience } = c, mine = denials.filter((d) => c.members.includes(d.member));
    return { id, name, gives, example, whenStopped, whenOff, group, stops, audience, ...await stateOf(c),
      stopped: rows && c.members.length && stops ? { times: mine.length, last: mine.map((d) => d.at).sort().at(-1) ?? null } : null };
  }));
  const shown = all.filter((c) => c.audience === "everybody" || c.on).map(({ audience: _, ...c }) => c);
  return { groups: groups.filter((g) => shown.some((c) => c.group === g.id)), checks: shown, since: rows?.length ? String(rows[0].ts ?? "") || null : null };
}
