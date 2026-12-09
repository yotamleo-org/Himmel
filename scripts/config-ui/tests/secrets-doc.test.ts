// Promise: docs/internals/secrets.md keeps the out-of-band intake and no-chat rules an agent must follow.
import { test, expect } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const doc = readFileSync(join(import.meta.dir, "..", "..", "..", "docs", "internals", "secrets.md"), "utf8");

test("names the out-of-band intake routes and the no-chat rule", () => {
  expect(doc).toContain("request_secret");
  expect(doc).toContain("himmel-secrets put");
  expect(doc).toMatch(/never[^\n]*(chat|prompt)[^\n]*Telegram/i);
});

test("documents the slot-name rules, op:// references and verify", () => {
  expect(doc).toContain("op://");
  expect(doc).toContain("HIMMEL_SECRETS_OP=on");
  expect(doc).toContain("himmel-secrets verify");
  expect(doc).toMatch(/exit 2/);
  expect(doc).toMatch(/`timeout \d+`/);
});

test("documents the config UI's redacted contract and partial-save rule", () => {
  expect(doc).toContain("{ stored: true }");
  expect(doc).toMatch(/partial save/i);
});
