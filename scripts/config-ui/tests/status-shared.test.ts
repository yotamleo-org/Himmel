import { expect, test } from "bun:test";
import { appendFileSync, mkdirSync, mkdtempSync, rmSync } from "node:fs";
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
    const env = { HOME: dir, HIMMEL_BUCKET_DIR: bucket, HIMMEL_JIRA_MIRROR: join(dir, "jira"), HIMMEL_STATE_DIR: join(dir, "state") };
    let now = 1_000_000;
    const reader = createStatusReader({ env, senv: () => env, repo: dir, now: () => now, redact: (s) => s });
    while ((await reader.needs()).owed.reading) await new Promise<void>((r) => setImmediate(r));
    const one = await reader.needs(), two = await reader.needs();
    expect(two.asks).toBe(one.asks);
    now += 1_000;
    expect((await reader.needs()).asks).toBe(one.asks);
    appendFileSync(ledger, row("o2"));
    expect((await reader.needs()).asks).not.toBe(one.asks);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
