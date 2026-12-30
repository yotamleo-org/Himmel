import assert from "node:assert/strict";
import { execFile, execFileSync, spawn } from "node:child_process";
import { access, chmod, mkdir, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { describe, it, type TestContext } from "node:test";
import { fileURLToPath } from "node:url";
import { buildLanding, gitEnv, openLandRepo, type LandRepo } from "../src/land/build.js";
import { put, scratch } from "./helpers.js";
import { fullDiskPath, makeVault, request, stamped, type Vault } from "./land-helpers.js";

const merge = fileURLToPath(new URL("../../scripts/land-merge.sh", import.meta.url));
const failed = fileURLToPath(new URL("../../scripts/land-failed.sh", import.meta.url));

const exit = (file: string, args: string[], extra: NodeJS.ProcessEnv = {}): Promise<number> =>
  new Promise((done) => {
    execFile(file, args, { env: { ...process.env, NODE: process.execPath, ...extra }, timeout: 60_000 }, (error) => done(error === null ? 0 : typeof error.code === "number" ? error.code : -1));
  });

interface Rig {
  v: Vault;
  repo: LandRepo;
  commit: string;
  lock: string;
  run(extra?: NodeJS.ProcessEnv): Promise<number>;
  hook(body: string): Promise<void>;
}

async function rig(t: TestContext, created = "new.md", text = "new\n"): Promise<Rig> {
  const v = await makeVault(t, { "a.md": "one\n" });
  await v.commit("older.md", "x\n");
  const repo = await openLandRepo(v.land, v.root);
  const items = [request({ action: "create", path: created, result: stamped(text) }), request({ path: "a.md", base: "one\n", result: "two\n" })].map((r) => ({ request: r, mode: "go" as const, reason: null }));
  const commit = (await buildLanding(repo, items, new Map(), () => async () => null)).commit as string;
  return {
    v,
    repo,
    commit,
    lock: join(v.root, ".git", "vault-writer.lock"),
    run: (extra) => exit(merge, [v.root, repo.path, commit], extra),
    hook: async (body) => {
      const hooks = join(v.root, ".git", "hooks");
      await mkdir(hooks, { recursive: true });
      await writeFile(join(hooks, "post-merge"), `#!/bin/sh\n${body}\n`);
      await chmod(join(hooks, "post-merge"), 0o755);
      v.git("config", "core.hooksPath", hooks);
    },
  };
}

describe("land-merge.sh", () => {
  it("lands with 0", async (t) => {
    const r = await rig(t);
    assert.equal(await r.run(), 0);
    assert.equal(await r.v.read("a.md"), "two\n");
  });

  it("holds the writer lock while it merges and leaves it free for what the merge starts", async (t) => {
    const r = await rig(t);
    const seen = join(r.v.base, "seen");
    await r.hook(`flock -n '${r.lock}' true; echo $? >'${seen}'\n(sleep 8 >/dev/null 2>&1 </dev/null &)`);
    assert.equal(await r.run(), 0);
    assert.equal(await readFile(seen, "utf8"), "1\n");
    assert.equal(await exit("flock", ["-n", r.lock, "true"]), 0);
  });

  it("exits 2 on a bad call or a fault", async (t) => {
    const r = await rig(t);
    const { root, base } = r.v;
    assert.equal(await exit(merge, [root]), 2);
    assert.equal(await exit(merge, [join(base, "none"), r.repo.path, r.commit]), 2);
    assert.equal(await exit(merge, [await scratch(t), r.repo.path, r.commit]), 2);
    assert.equal(await exit(merge, [root, join(base, "none"), r.commit]), 2);
    assert.equal(await exit(merge, [root, r.repo.path, "0".repeat(40)]), 2);
    assert.equal(await r.run({ NODE: "false" }), 2);
    const blocked = await rig(t);
    await mkdir(blocked.lock);
    assert.equal(await blocked.run(), 2);
  });

  it("builds a test vault that takes no GIT_ variable of the caller", async (t) => {
    const callers = process.env["GIT_DIR"];
    process.env["GIT_DIR"] = join(await scratch(t), "elsewhere");
    try {
      const v = await makeVault(t);
      await access(join(v.root, ".git", "HEAD"));
    } finally {
      if (callers === undefined) delete process.env["GIT_DIR"];
      else process.env["GIT_DIR"] = callers;
    }
  });

  const listings: [string, string, string | null][] = [
    ["changed", '*" --name-only "*" --diff-filter=A "*) ;; *" --name-only "*) : >"$0.hit"; exit 1', "mine\n"],
    ["added", '*" --diff-filter=A "*) : >"$0.hit"; exit 1', null],
  ];
  for (const [name, fails, unsaved] of listings) {
    it(`exits 2 when git cannot list the ${name} paths`, async (t) => {
      const r = await rig(t);
      const bin = await scratch(t);
      const real = execFileSync("sh", ["-c", "command -v git"], { encoding: "utf8" }).trim();
      await writeFile(join(bin, "git"), `#!/bin/sh\ncase " $* " in ${fails} ;; esac\nexec '${real}' "$@"\n`);
      await chmod(join(bin, "git"), 0o755);
      if (unsaved !== null) await r.v.put("a.md", unsaved);
      const main = r.v.git("rev-parse", "main");
      assert.equal(await r.run({ PATH: `${bin}:${process.env["PATH"] as string}` }), 2);
      await access(join(bin, "git.hit"));
      assert.equal(r.v.git("rev-parse", "main"), main);
      assert.equal(await r.v.read("a.md"), unsaved ?? "one\n");
    });
  }

  it("leaves the vault's FETCH_HEAD alone", async (t) => {
    const r = await rig(t);
    const fetchHead = join(r.v.root, ".git", "FETCH_HEAD");
    await writeFile(fetchHead, "mine\n");
    assert.equal(await r.run(), 0);
    assert.equal(await readFile(fetchHead, "utf8"), "mine\n");
  });

  it("exits 0 on a landing that changes nothing", async (t) => {
    const r = await rig(t);
    const git = (...args: string[]): string => execFileSync("git", ["-C", r.repo.path, ...args], { env: gitEnv({ GIT_AUTHOR_NAME: "local", GIT_AUTHOR_EMAIL: "local@localhost" }), encoding: "utf8" }).trim();
    const main = await r.repo.main();
    const empty = git("commit-tree", `${main}^{tree}`, "-p", main, "-m", "empty");
    git("update-ref", "refs/heads/landing", empty);
    assert.equal(await exit(merge, [r.v.root, r.repo.path, empty]), 0);
    assert.equal(r.v.git("rev-parse", "main").trim(), empty);
  });

  it("exits 3 while another writer holds the lock", async (t) => {
    const r = await rig(t);
    const holder = spawn("flock", [r.lock, "cat"], { stdio: ["pipe", "pipe", "inherit"] });
    holder.stdin.write("held\n");
    await new Promise((done) => holder.stdout.once("data", done));
    try {
      assert.equal(await r.run(), 3);
    } finally {
      holder.stdin.end();
    }
  });

  const notNow: [string, (r: Rig) => unknown][] = [
    ["the vault is on another branch", (r) => r.v.git("checkout", "-q", "-b", "other")],
    ["a merge is under way", (r) => put(r.v.root, ".git/MERGE_HEAD", r.v.git("rev-parse", "HEAD"))],
    ["a landed note has unsaved changes", (r) => r.v.put("a.md", "mine\n")],
    ["a new name differs only in case", (r) => r.v.put("NEW.md", "mine\n")],
    ["a file is in the way of a new note", (r) => r.v.put("new.md", "mine\n")],
    ["main has moved", (r) => r.v.commit("other.md", "x\n")],
    ["main was set back", (r) => r.v.git("reset", "-q", "--hard", "HEAD~1")],
  ];
  for (const [name, prepare] of notNow) {
    it(`exits 3 when ${name}`, async (t) => {
      const r = await rig(t);
      await prepare(r);
      const main = r.v.git("rev-parse", "main");
      assert.equal(await r.run(), 3);
      assert.equal(r.v.git("rev-parse", "main"), main);
    });
  }

  it("exits 3 when a new name differs only in a long s", async (t) => {
    const r = await rig(t, "news.md");
    await r.v.put("new\u017f.md", "mine\n");
    assert.equal(await r.run(), 3);
  });

  it("exits 5 when the merge stops half way and leaves changed files", async (t) => {
    const r = await rig(t, "new.md", "x".repeat(200_000));
    const main = r.v.git("rev-parse", "main");
    assert.equal(await r.run({ PATH: await fullDiskPath(r.v) }), 5);
    assert.equal(r.v.git("rev-parse", "main"), main);
    assert.equal(await r.v.read("a.md"), "two\n");
  });

  it("exits 4 when main is not the landing afterwards", async (t) => {
    const r = await rig(t);
    await r.hook('git update-ref refs/heads/main "$(git rev-parse HEAD^1)"');
    assert.equal(await r.run(), 4);
  });
});

describe("land-failed.sh", () => {
  it("exits 0 once the alert is sent or was sent, and 1 when the program or the marker fails", async (t) => {
    const base = await scratch(t);
    const with_ = (land: string, alert: string): NodeJS.ProcessEnv => ({ LUNA_LAND_DIR: join(base, land), LUNA_LAND_ALERT_CMD: alert });
    await writeFile(join(base, "file"), "");
    assert.equal(await exit(failed, [], with_("land", "false")), 1);
    assert.equal(await exit(failed, [], with_("land", "true")), 0);
    assert.equal(await exit(failed, [], with_("land", "false")), 0);
    assert.equal(await exit(failed, [], with_("file/land", "true")), 1);
  });
});
