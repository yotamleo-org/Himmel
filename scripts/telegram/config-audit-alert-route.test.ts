// Tests: scripts/telegram/message-classes.json
import { afterAll, expect, test } from "bun:test";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const made: string[] = [];
const dir = () => { const d = mkdtempSync(join(tmpdir(), "config-audit-route-")); made.push(d); return d; };
afterAll(() => { for (const d of made) rmSync(d, { recursive: true, force: true }); });

const OTHER = "-1001234567999";
const cases: [string, string | null][] = [
  ["intact", JSON.stringify({ telegram: { chats: { "needs-you": { id: -1001234567001, state: "reply" } } } })],
  ["pointed at another chat", JSON.stringify({ telegram: { chats: { "needs-you": { id: Number(OTHER), state: "reply" } } } })],
  ["damaged", "{"],
  ["deleted", null],
];

for (const [name, config] of cases) {
  test(`the watcher's alarm reaches the operator's DM with config.json ${name}`, async () => {
    const home = dir(), bridge = dir(), station = dir();
    if (config !== null) writeFileSync(join(station, "config.json"), config);
    const access = join(home, "access.json");
    writeFileSync(access, JSON.stringify({ allowFrom: ["7"] }));
    const p = Bun.spawn(["bun", join(import.meta.dir, "chief-route.ts"), "reply", "--kind", "config-audit", "7", "made-up alarm"], {
      env: { ...process.env, HOME: home, BRIDGE_ROOT: bridge, HIMMEL_CONFIG_DIR: station, TELEGRAM_ACCESS_PATH: access, HIMMEL_TEST_FIXTURE: "1", HIMMEL_MESSAGE_CLASSES: join(import.meta.dir, "message-classes.json") },
      stdout: "pipe", stderr: "pipe",
    });
    expect(await p.exited).toBe(0);
    const outbox = readFileSync(join(bridge, "sessions", "__chat__", "outbox.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l));
    expect(outbox.map((row) => row.text)).toEqual(["made-up alarm"]);
  });
}
