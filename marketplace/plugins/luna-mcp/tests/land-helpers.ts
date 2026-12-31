import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { chmod, mkdir, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import type { TestContext } from "node:test";
import { gitEnv } from "../src/land/build.js";
import { stamp } from "../src/note-edit.js";
import type { WriteRequest } from "../src/outbox.js";
import { createSecretScan } from "../src/write-policy.js";
import { put, scratch, withScanConfig } from "./helpers.js";

export const KEY = "key-one";

export interface Vault {
  base: string;
  root: string;
  remote: string;
  land: string;
  git(...args: string[]): string;
  put(path: string, text: string): Promise<void>;
  commit(path: string, text: string): Promise<void>;
  read(path: string): Promise<string>;
}

export async function makeVault(t: TestContext, notes: Record<string, string> = {}): Promise<Vault> {
  const base = await scratch(t);
  const root = join(base, "vault");
  const remote = join(base, "remote.git");
  const env = gitEnv({ GIT_AUTHOR_NAME: "local", GIT_AUTHOR_EMAIL: "local@localhost", GIT_COMMITTER_NAME: "local", GIT_COMMITTER_EMAIL: "local@localhost" });
  const git = (...args: string[]): string => execFileSync("git", ["-C", root, ...args], { env, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
  await mkdir(root);
  execFileSync("git", ["init", "-q", "--bare", "-b", "main", remote], { env });
  git("init", "-q", "-b", "main");
  git("remote", "add", "origin", remote);
  await withScanConfig(root);
  await put(root, ".gitignore", "ignored.md\n");
  for (const [path, text] of Object.entries(notes)) await put(root, path, text);
  git("add", "-A");
  git("commit", "-q", "-m", "seed");
  git("push", "-q", "-u", "origin", "main");
  return {
    base,
    root,
    remote,
    land: join(base, "land"),
    git,
    put: (path, text) => put(root, path, text),
    commit: async (path, text) => {
      await put(root, path, text);
      git("add", "-A");
      git("commit", "-q", "-m", `edit ${path}`);
    },
    read: (path) => readFile(join(root, path), "utf8"),
  };
}

/** A PATH whose git may write no file over 32 KiB while it merges, as on a full disk. */
export async function fullDiskPath(v: Vault): Promise<string> {
  const bin = join(v.base, "full-disk");
  const real = execFileSync("sh", ["-c", "command -v git"], { encoding: "utf8" }).trim();
  await mkdir(bin);
  await writeFile(join(bin, "git"), `#!/bin/sh\n[ "$1" != merge ] || ulimit -f 64\nexec '${real}' "$@"\n`);
  await chmod(join(bin, "git"), 0o755);
  return `${bin}:${process.env["PATH"] as string}`;
}

export const scanOf = (v: Vault) => createSecretScan(join(v.root, ".gitleaks.toml"));

export const stamped = (text: string, keyId: string = KEY, agent?: string): string =>
  stamp(text, { provider: "xai-grokbot", principal: "grokbot", keyId, at: "2026-12-29T00:00:00.000Z", ...(agent === undefined ? {} : { agent }) });

let seq = 0;

export function request(over: Partial<WriteRequest> & { result: string }): WriteRequest {
  seq++;
  return {
    v: 2,
    seq,
    id: randomUUID(),
    keyId: KEY,
    agent: null,
    action: "change",
    path: "a.md",
    from: null,
    base: null,
    after: null,
    at: new Date().toISOString(),
    ...over,
  };
}
