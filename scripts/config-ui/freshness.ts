// freshness.ts — is the running Config UI bundle (and the Jira CLI) built from what HEAD holds?
// Read-only: compares the stamp himmel-update.sh --rebuild-stale writes with the committed tree. No network.
import { spawnSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

type Env = Record<string, string | undefined>;
export type Freshness = { state: "ok" | "absent"; reason?: string; stale: boolean; components: { id: string; stale: boolean; reason: string }[] };

const git = (root: string, args: string[], input?: string) => {
  const r = spawnSync("git", ["-C", root, ...args], { encoding: "utf8", input, timeout: 3000 });
  return r.status === 0 ? r.stdout.trim() : null;
};
const built = (state: string, id: string) => { try { return readFileSync(join(state, `${id}-built-tree`), "utf8").trim(); } catch { return ""; } };

export function readFreshness(root: string, env: Env): Freshness {
  if (!existsSync(join(root, ".git"))) return { state: "absent", reason: "not a git checkout", stale: false, components: [] };
  const state = join(env.HOME || homedir(), ".himmel", "state");
  const components: Freshness["components"] = [];
  const cui = git(root, ["rev-parse", "HEAD:scripts/config-ui"]);
  if (cui !== null && existsSync(join(root, "scripts/config-ui/agui-web/package.json"))) {
    const stale = existsSync(join(state, "config-ui-rebuild-pending")) || (existsSync(join(root, "scripts/config-ui/agui-web/dist")) && built(state, "config-ui") !== cui);
    components.push({ id: "config_ui", stale, reason: stale ? "the UI bundle was built from an older scripts/config-ui than HEAD" : "built from HEAD" });
  }
  const listing = git(root, ["ls-tree", "HEAD", "--", "scripts/jira/src", "scripts/jira/package.json", "scripts/jira/package-lock.json", "scripts/jira/tsconfig.json"]);
  if (listing && existsSync(join(root, "scripts/jira/package.json"))) {
    const stamp = git(root, ["hash-object", "--stdin"], listing + "\n");
    const stale = !existsSync(join(root, "scripts/jira/dist/index.js")) || built(state, "jira_cli") !== stamp;
    components.push({ id: "jira_cli", stale, reason: stale ? "the Jira CLI was built from older sources than HEAD" : "built from HEAD" });
  }
  return { state: "ok", stale: components.some((c) => c.stale), components };
}
