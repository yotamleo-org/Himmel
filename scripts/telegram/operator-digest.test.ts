// Promise: two feed runs and a handover cannot turn one chief digest into repeated operator messages.
import { expect, test } from "bun:test";
import { appendFileSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { flushOutboxes } from "./poller";

test("the active chief batches ready steps once across feed restarts and handover", async () => {
  const d = mkdtempSync(join(tmpdir(), "digest-"));
  try {
    const ledger = join(d, "owed.jsonl");
    const add = (data: object) => appendFileSync(ledger, JSON.stringify(data) + "\n");
    const step = (id: string, todo: string, chief = "current") => add({
      op: "add", id, chief, key: "ACME-" + id.slice(1), kind: "step", actor: "operator", text: "Question",
      action: "next-step", next_action: todo, capability: "own-account", due: "2026-03-01",
    });
    const target = (threadId: string) => writeFileSync(join(d, "chief-target.json"), JSON.stringify({
      v: 1, chiefs: { current: { state: "active", primary: true, threadId } },
    }));
    const access = join(d, "access.json");
    writeFileSync(access, JSON.stringify({ allowFrom: ["555"] }));
    const run = () => {
      const result = Bun.spawnSync([process.execPath, "--no-env-file", join(import.meta.dir, "operator-digest.ts"), d], {
        env: { HOME: d, PATH: process.env.PATH, BRIDGE_ROOT: d, CP_STATE_DIR: d, TELEGRAM_ACCESS_PATH: access, HIMMEL_CONFIG_DIR: d, HIMMEL_JIRA_MIRROR: d },
      });
      if (result.exitCode) throw new Error(result.stderr.toString());
    };
    const seen: [number, string][] = [];
    const flush = () => flushOutboxes(d, async (chat, text) => { seen.push([chat, text]); return seen.length; });
    step("o1", "Choose a date");
    step("o2", "Approve access");
    step("o3", "Worker request", "worker");
    step("o4", "");
    step("o5", "Already closed");
    add({ op: "close", ref: "o5" });
    step("o9", "Already resolved");
    writeFileSync(join(d, "ACME-9.md"), '---\nkey: "ACME-9"\nstatus: "Done"\nstatusCategory: "Done"\n---\n');
    for (const id of ["o6", "o7"]) add({ op: "add", id, actor: "operator", action: "notify", event: "operator-digest", source_id: "o1", kind: "ruling" });
    run();
    await flush();
    expect(seen).toHaveLength(0);
    target("11111111-1111-4111-8111-111111111111");
    run();
    run();
    await flush();
    target("22222222-2222-4222-8222-222222222222");
    run();
    run();
    await flush();
    expect(seen).toEqual([[555, "Needs you\n1. Choose a date\n2. Approve access"]]);
    step("o8", "Choose a time");
    run();
    await flush();
    expect(seen.at(1)).toEqual([555, "Needs you\n1. Choose a time"]);
    step("o10", "long question ".repeat(300));
    run();
    run();
    await flush();
    expect(seen.slice(2)).toEqual([[555, "Needs you\nSee Needs you on Status for 1 more."]]);
  } finally { rmSync(d, { recursive: true, force: true }); }
});
