import { expect, test } from "bun:test";
import { appendFileSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createStatusReader } from "../status-reader";

test("13824: two askers inside one stamp share one build, and a changed source builds again", async () => {
  const dir = mkdtempSync(join(tmpdir(), "status-shared-"));
  try {
    const bucket = join(dir, "bucket"), ledger = join(bucket, "owed.jsonl");
    mkdirSync(bucket);
    const row = (id: string) => JSON.stringify({ op: "add", id, actor: "operator", key: "PROJ-1", text: "look" }) + "\n";
    appendFileSync(ledger, row("o1"));
    const env = { HOME: dir, HIMMEL_STATUS_OPERATOR_VIEW: "on", HIMMEL_BUCKET_DIR: bucket, HIMMEL_JIRA_MIRROR: join(dir, "jira"), HIMMEL_STATE_DIR: join(dir, "state") };
    let now = 1_000_000;
    const reader = createStatusReader({ env, senv: () => env, repo: dir, now: () => now, redact: (s) => s });
    while ((await reader.needs()).owed.reading) await new Promise<void>((r) => setImmediate(r));
    let one = await reader.needs(), two = await reader.needs();
    while (two.asks !== one.asks) {
      await new Promise<void>((r) => setImmediate(r));
      one = two;
      two = await reader.needs();
    }
    now += 1_000;
    expect((await reader.needs()).asks).toBe(one.asks);
    appendFileSync(ledger, row("o2"));
    expect((await reader.needs()).asks).not.toBe(one.asks);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("while an answer is built, and for ten times as long after it, a source that changes all the time starts no second build", async () => {
  const dir = mkdtempSync(join(tmpdir(), "status-shared-"));
  try {
    const bucket = join(dir, "bucket"), ledger = join(bucket, "owed.jsonl");
    mkdirSync(bucket);
    let n = 0, now = 1_000_000;
    const change = () => appendFileSync(ledger, JSON.stringify({ op: "add", id: `o${++n}`, actor: "operator", key: "PROJ-1", text: "look" }) + "\n");
    change();
    const env = { HOME: dir, HIMMEL_STATUS_OPERATOR_VIEW: "on", HIMMEL_BUCKET_DIR: bucket, HIMMEL_JIRA_MIRROR: join(dir, "jira"), HIMMEL_STATE_DIR: join(dir, "state") };
    const reader = createStatusReader({ env, senv: () => env, repo: dir, now: () => now, redact: (s) => s });
    while ((await reader.needs()).owed.reading) await new Promise<void>((r) => setImmediate(r));
    change();
    const first = reader.read();
    change();
    const second = reader.read();
    now += 3_000;
    const built = await first;
    expect(await second).toBe(built);
    change();
    now += 29_900;
    expect(await reader.read()).toBe(built);
    now += 200;
    expect(await reader.read()).not.toBe(built);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("13824: a source that cannot be looked at does not fail the answer", async () => {
  const dir = mkdtempSync(join(tmpdir(), "status-shared-"));
  try {
    const mirror = join(dir, "jira"), cursor = join(mirror, ".cursor.json");
    mkdirSync(mirror);
    symlinkSync(cursor, cursor);
    const env = { HOME: dir, HIMMEL_STATUS_OPERATOR_VIEW: "on", HIMMEL_JIRA_MIRROR: mirror, HIMMEL_STATE_DIR: join(dir, "state") };
    const reader = createStatusReader({ env, senv: () => env, repo: dir, now: () => 1_000_000, redact: (s) => s });
    expect((await reader.needs()).asks).toEqual([]);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("13824: a GitHub read that finishes ends the shared build", async () => {
  const dir = mkdtempSync(join(tmpdir(), "status-shared-"));
  try {
    const gh = join(dir, "gh");
    writeFileSync(gh, "#!/bin/sh\necho '[]'\n", { mode: 0o755 });
    const env = { PATH: process.env.PATH, HOME: dir, GH_REPO: "o/n", GH_CMD: gh, HIMMEL_JIRA_MIRROR: join(dir, "jira"), HIMMEL_STATE_DIR: join(dir, "state") };
    let now = 1_000_000;
    const reader = createStatusReader({ env, senv: () => env, repo: dir, now: () => now, redact: (s) => s });
    while ((await reader.read()).sources.github.state === "reading") await new Promise<void>((r) => setImmediate(r));
    now += 61_000;
    const old = await reader.read();
    let next = old;
    while (next === old) { await new Promise<void>((r) => setImmediate(r)); next = await reader.read(); }
    expect(next.sources.github.state).toBe("ok");
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
