// freshness.ts — is the running Config UI bundle (and the Jira CLI) built from what HEAD holds?
// Read-only: compares the stamp himmel-update.sh --rebuild-stale writes with the committed tree. No network.
import { execFile, execFileSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

type Env = Record<string, string | undefined>;
export type Freshness = { state: "ok" | "absent"; reason?: string; stale: boolean; components: { id: string; stale: boolean; reason: string }[] };

const gitEnv = (env: Env): Env => {
  const { GIT_DIR, GIT_WORK_TREE, GIT_INDEX_FILE, GIT_COMMON_DIR, ...clean } = { ...process.env, ...env };
  return clean;
};
const git = (root: string, env: Env, args: string[], input?: string) => new Promise<string | null>((done) => {
  const child = execFile("git", ["-C", root, ...args], { encoding: "utf8", env: gitEnv(env), timeout: 3000 }, (err, stdout) => done(err ? null : stdout.trim()));
  child.stdin?.on("error", () => {});
  child.stdin?.end(input);
});
const built = (state: string, id: string) => { try { return readFileSync(join(state, `${id}-built-tree`), "utf8").trim(); } catch { return ""; } };
const UNKNOWN = "HEAD could not be read";

/** Notes what the UI bundle was just built from. Only the main checkout has this note, as in himmel-update.sh. */
export function recordUiBuild(web: string, env: Env = process.env): void {
  const root = join(web, "../../..");
  if (!existsSync(join(root, ".git")) || join(root, "scripts/config-ui/agui-web") !== web) return;
  const ask = (...args: string[]) => execFileSync("git", ["-C", root, "rev-parse", ...args], { encoding: "utf8", env: gitEnv(env), timeout: 3000 }).trim();
  const [own, main, tree] = ask("--path-format=absolute", "--git-dir", "--git-common-dir", "HEAD:scripts/config-ui").split("\n");
  if (own !== main) return;
  const state = join(env.HOME || homedir(), ".himmel", "state");
  mkdirSync(state, { recursive: true });
  writeFileSync(join(state, "config-ui-built-tree"), `${tree}\n`);
}

export async function readFreshness(root: string, env: Env): Promise<Freshness> {
  if (!existsSync(join(root, ".git"))) return { state: "absent", reason: "not a git checkout", stale: false, components: [] };
  const state = join(env.HOME || homedir(), ".himmel", "state");
  const components: Freshness["components"] = [];
  const web = join(root, "scripts/config-ui/agui-web");
  if (existsSync(join(web, "package.json"))) {
    const cui = await git(root, env, ["rev-parse", "HEAD:scripts/config-ui"]);
    let stale = existsSync(join(state, "config-ui-rebuild-pending"));
    if (cui !== null && existsSync(join(web, "dist")) && built(state, "config-ui") !== cui) stale = true;
    components.push({ id: "config_ui", stale, reason: stale ? "the UI bundle was built from an older scripts/config-ui than HEAD" : cui === null ? UNKNOWN : "built from HEAD" });
  }
  const listing = await git(root, env, ["ls-tree", "HEAD", "--", "scripts/jira/src", "scripts/jira/package.json", "scripts/jira/package-lock.json", "scripts/jira/tsconfig.json"]);
  if (listing !== "" && existsSync(join(root, "scripts/jira/package.json"))) {
    const stamp = listing === null ? null : await git(root, env, ["hash-object", "--stdin"], listing + "\n");
    const there = existsSync(join(root, "scripts/jira/dist/index.js"));
    const stale = there && stamp !== null && built(state, "jira_cli") !== stamp;
    components.push({ id: "jira_cli", stale, reason: !there ? "never built here" : stale ? "the Jira CLI was built from older sources than HEAD" : stamp === null ? UNKNOWN : "built from HEAD" });
  }
  return { state: "ok", stale: components.some((c) => c.stale), components };
}
