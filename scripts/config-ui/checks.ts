// The Checks page: what each check of Himmel gives the user, whether it runs in this project, and how often it stopped something.
import { execFile } from "node:child_process";
import { existsSync, readFileSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { himmelTree } from "./projects";
import { lastRows } from "./status-start";
import { type Start, scanToolInventory, startsOf } from "./tool-inventory";

type Env = Record<string, string | undefined>;
type Source = { kind: string; path: string; hook?: string };
type Switch = { kind: "env"; keys: string[] } | { kind: "plugin"; key: string } | { kind: "config"; key: string; value?: string };
type Listed = {
  id: string; name: string; gives: string; example: string; whenStopped: string; whenOff: string; limits?: string | null; switch: Switch | null; group: string;
  stops: boolean; audience: "everybody" | "maintainers"; members: string[]; sources: Source[];
};
/** on = null: it could not be read. stopped = null: what it stops here is not written down. switchOff: how to switch it off. */
export type Check = Pick<Listed, "id" | "name" | "gives" | "example" | "whenStopped" | "whenOff" | "limits" | "group" | "stops"> & { switchOff: string; on: boolean | null; why?: string; stopped: { times: number; last: string | null } | null };
export type Checks = { groups: { id: string; name: string }[]; checks: Check[]; since: string | null };

const LIST = join(import.meta.dir, "..", "guardrails", "checks.json");
const read = (file: string): string | null => { try { return readFileSync(file, "utf8"); } catch (e) { if (["ENOENT", "ENOTDIR"].includes((e as NodeJS.ErrnoException).code ?? "")) return null; throw e; } };

type State = { on: boolean | null; why?: string };

/** A folder that Git names for this project, or null outside a repository. */
function gitDir(repo: string, ...ask: string[]): Promise<string | null> {
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith("GIT_")));
  return new Promise((done) => execFile("git", ["-C", repo, "rev-parse", "--path-format=absolute", ...ask], { env, timeout: 5000 }, (err, out) => done(err ? null : String(out).trim())));
}

/** The text of the Git hooks that run in this project. */
async function gitHooks(repo: string): Promise<string> {
  const dir = await gitDir(repo, "--git-path", "hooks");
  return dir ? ["pre-commit", "commit-msg", "pre-push"].map((h) => read(join(dir, h)) ?? "").join("\n") : "";
}

/** The packs of commit checks this project chose, read where the packs themselves read them. */
function packsOf(env: Env, repo: string): string[] {
  const list = (v: unknown) => (Array.isArray(v) ? v.map(String) : typeof v === "string" ? v.split(/[\s,]+/) : []).filter(Boolean);
  if (list(env.HIMMEL_PACKS).length) return list(env.HIMMEL_PACKS);
  const own = list(JSON.parse(read(join(repo, ".himmel", "config.json")) ?? "{}").packs);
  const conf = [...(read(join(repo, ".himmel", "packs.conf")) ?? "").matchAll(/^\s*packs\s*=\s*(.*)$/gm)].at(-1)?.[1];
  return own.length ? own : list(conf).length ? list(conf) : ["core"];
}

async function commitCheck(c: Listed, env: Env, repo: string): Promise<State> {
  const hooks = await gitHooks(repo);
  if (hooks.includes("packs/run.sh")) {
    const pack = c.switch?.kind === "config" && c.switch.key === "packs" ? c.switch.value! : "core";
    if (!c.sources.some((s) => s.path.endsWith("precommit-packs/run.sh"))) return { on: false };
    return packsOf(env, repo).includes(pack) ? { on: true } : { on: false, why: `The pack "${pack}" of the commit checks is not chosen for this project.` };
  }
  const config = /pre-commit/.test(hooks) ? (read(join(repo, ".pre-commit-config.yaml")) ?? "").replace(/^\s*#.*$/gm, "") : "";
  const named = c.sources.some((s) => (s.hook ? new RegExp(`\\bid: ${s.hook}\\s*$`, "m").test(config) : config.includes(s.path)));
  return named ? { on: true } : { on: false, why: "The commit checks of Himmel are not installed in this project." };
}

/** The check on foreign text works only where foreign agents can write, and only in the projects its setting names (scripts/hooks/peer-taint-gate.sh, in_scope). */
async function foreignText(env: Env, repo: string): Promise<State> {
  const home = env.HOME || homedir();
  if (![".himmel", ".config/himmel"].some((d) => existsSync(join(home, d, "peer-bridge")))) return { on: false, why: "It starts to work once agents of somebody else can send messages to this computer." };
  let scope: unknown;
  try { scope = JSON.parse(read(join(home, ".himmel", "config.json")) ?? "{}").policy?.peer_taint_scope ?? ["himmel"]; } catch { return { on: true }; }
  if (scope === "off") return { on: false, why: "It is switched off in your settings." };
  if (!Array.isArray(scope)) return { on: true };
  const place = async (dir: string) => { const d = await gitDir(dir, "--git-common-dir") ?? dir; return existsSync(d) ? realpathSync(d) : d; };
  const here = await place(repo);
  for (const s of scope) if (s === "himmel" ? himmelTree(repo) : await place(String(s)) === here) return { on: true };
  return { on: false, why: "It works in the projects that policy.peer_taint_scope names in your settings, and this is not one of them." };
}

/** The user's own switch of the check on commands that destroy (scripts/hooks/block-destructive-commands.sh). */
function destructiveCheck(env: Env): State {
  let set: unknown;
  try { set = JSON.parse(read(join(env.HOME || homedir(), ".himmel", "config.json")) ?? "{}").policy?.destructive_check; } catch { return { on: true }; }
  return set === "off" ? { on: false, why: "It is switched off in your settings." } : { on: true };
}

function switchOff(c: Listed, runs: Start[]): string {
  const s = c.switch, plugins = [...new Set(runs.map((r) => r.source).filter((p) => p.includes("@")))];
  if (!s) return "It has no switch of its own.";
  if (s.kind === "env") return `Start the agent with ${s.keys.map((k) => `${k}=1`).join(" ")}. It is off until you close that session.`;
  if (s.kind === "plugin") return `Switch off the plugin ${(plugins.length ? plugins : [s.key]).join(" and ")} in the settings of the agent. The other checks of that plugin go with it.`;
  if (s.key === "packs") return `Take "${s.value}" out of the packs in .himmel/config.json or .himmel/packs.conf of your project.`;
  if (s.key === "protectedBranches") return "Name the branches to protect under protectedBranches in .himmel/config.json of your project. A branch you do not name is not protected.";
  if (s.key === "policy.destructive_check") return `Run himmelctl config set ${s.key} off in your own terminal. It is off for every project on this computer.`;
  return `Set ${s.key} to "off" in .himmel/config.json of your home folder.`;
}

export async function readChecks(env: Env, repo: string, now: number): Promise<Checks> {
  const { groups, checks } = JSON.parse(readFileSync(LIST, "utf8")) as { groups: Checks["groups"]; checks: Listed[] };
  const inventory = scanToolInventory({ ...env, HIMMEL_REPO: repo }, now, { clis: false }), { starts, settings } = startsOf(inventory);
  const noHooks = settings.map((s) => s.disableAllHooks).filter((v) => v !== undefined).at(-1) === true;
  const agentEnv: Record<string, unknown> = Object.assign({}, ...settings.map((s) => s.env));
  const runsOf = (c: Listed) => starts.filter((s) => c.members.includes(s.name) && (!s.needs || existsSync(join(repo, s.needs))));
  const blind = inventory.sources.some((s) => s.state === "error" && (s.id.startsWith("hooks-") || s.id.startsWith("plugin")));
  const rows = lastRows(join(repo, ".claude", "logs", "hook-runs.jsonl"));
  const denials = (rows ?? []).flatMap((r) => (Array.isArray(r.members) ? r.members : []).filter((m) => m?.outcome === "deny" && m.reason === "RULE").map((m) => ({ member: String(m.member), at: String(r.ts ?? "") })));
  const stateOf = async (c: Listed, runs: Start[]): Promise<State> => {
    try {
      if (!c.members.length) return await commitCheck(c, env, repo);
      if (runs.length) {
        if (noHooks) return { on: false, why: "All checks of the agent are switched off in its settings (disableAllHooks)." };
        if (c.switch?.kind === "env" && c.switch.keys.every((k) => String(agentEnv[k]) === "1")) return { on: false, why: `It is switched off in the settings of the agent (${c.switch.keys.join(", ")}).` };
        if (c.switch?.kind === "config" && c.switch.key === "policy.destructive_check") return destructiveCheck(env);
        return c.switch?.kind === "config" && c.switch.key === "policy.peer_taint_scope" ? await foreignText(env, repo) : { on: true };
      }
      if (blind) return { on: null, why: "The settings of the agent could not be read." };
      return { on: false, why: c.switch?.kind === "plugin" ? `It comes with the plugin ${c.switch.key}, which is not switched on.` : "No agent in this project is connected to it." };
    } catch { return { on: null, why: "Its settings could not be read." }; }
  };
  const all = await Promise.all(checks.map(async (c): Promise<Check & { audience: Listed["audience"] }> => {
    const { id, name, gives, example, whenStopped, whenOff, limits, group, stops, audience } = c, runs = runsOf(c), mine = denials.filter((d) => c.members.includes(d.member));
    return { id, name, gives, example, whenStopped, whenOff, limits, group, stops, audience, switchOff: switchOff(c, runs), ...await stateOf(c, runs),
      stopped: rows && stops && (runs.length ? runs.every((r) => r.recorded) : mine.length > 0) ? { times: mine.length, last: mine.map((d) => d.at).sort().at(-1) ?? null } : null };
  }));
  const shown = all.filter((c) => c.audience === "everybody" || c.on).map(({ audience: _, ...c }) => c);
  return { groups: groups.filter((g) => shown.some((c) => c.group === g.id)), checks: shown, since: rows?.length ? String(rows[0].ts ?? "") || null : null };
}
