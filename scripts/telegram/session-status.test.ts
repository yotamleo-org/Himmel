// scripts/telegram/session-status.test.ts
// Hermetic: no real network send (sendAlert is injected, same pattern as
// luna-sync-alert.test.ts's checkLunaSync tests), no real token file read,
// main()'s I/O path is never exercised here.
import { expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  isSalusRepo,
  composeSessionEndStatus,
  composeNotificationStatus,
  runSessionEndStatus,
  runNotificationStatus,
  refusedHere,
} from "./session-status";

// --- (a) status composition -------------------------------------------------

test("composeSessionEndStatus: includes repo, branch, summary, and mergepub line", () => {
  const text = composeSessionEndStatus({
    repoName: "himmel",
    branch: "feat/himmel-1250-telegram-status",
    reason: "other",
    lastAssistant: "Implemented the outbound status hooks.",
    mergepubLine: "/mergepub 1358 abc1234",
  });
  expect(text).toContain("himmel");
  expect(text).toContain("feat/himmel-1250-telegram-status");
  expect(text).toContain("Implemented the outbound status hooks.");
  expect(text).toContain("/mergepub 1358 abc1234");
});

test("composeSessionEndStatus: omits empty summary/mergepub lines cleanly (concise, no blank lines)", () => {
  const text = composeSessionEndStatus({ repoName: "himmel", branch: "main" });
  expect(text).toContain("himmel");
  expect(text.split("\n").length).toBe(1);
});

test("composeNotificationStatus: includes repo, type, and message", () => {
  const text = composeNotificationStatus({
    repoName: "himmel",
    notificationType: "permission_prompt",
    message: "Bash(rm -rf tmp) needs approval",
  });
  expect(text).toContain("himmel");
  expect(text).toContain("permission_prompt");
  expect(text).toContain("Bash(rm -rf tmp) needs approval");
});

test("long content goes whole, with no cut mark: the monitor sender splits it into parts", () => {
  const long = "x".repeat(5000) + " the end";
  const text = composeSessionEndStatus({ repoName: "himmel", lastAssistant: long, mergepubLine: "/mergepub " + "y".repeat(300) });
  expect(text).toContain(long);
  expect(text).toContain("y".repeat(300));
  expect(text).not.toContain("…");
  const note = composeNotificationStatus({ repoName: "himmel", message: "z".repeat(900) });
  expect(note).toContain("z".repeat(900));
});

test("refusedHere: the off switch and a fixture with no bridge root refuse; a set bridge root under a fixture goes on", () => {
  const r = mkdtempSync(join(tmpdir(), "session-status-"));
  expect(refusedHere({ HIMMEL_SESSION_STATUS: "0" }, r)).toBe("HIMMEL_SESSION_STATUS=0");
  expect(refusedHere({ HIMMEL_TEST_FIXTURE: "1" }, r)).toBe("a test fixture with no BRIDGE_ROOT");
  expect(refusedHere({ HIMMEL_TEST_FIXTURE: "1", BRIDGE_ROOT: r }, r)).toBeNull();
});

test("refusedHere: no monitoring chat, or a legacy TELEGRAM_GROUP_CHAT_ID set empty, refuses", () => {
  const r = mkdtempSync(join(tmpdir(), "session-status-"));
  const fx = { HIMMEL_TEST_FIXTURE: "1", BRIDGE_ROOT: r };
  expect(refusedHere(fx, r, "")).toContain("no monitoring chat");
  expect(refusedHere(fx, r, "-100")).toBeNull();
  expect(refusedHere({ ...fx, TELEGRAM_GROUP_CHAT_ID: "" }, r, "-100")).toContain("set empty");
  expect(refusedHere({ ...fx, TELEGRAM_GROUP_CHAT_ID: "-5" }, r, "-100")).toBeNull();
});

const runMain = (event: string, env: Record<string, string>) => {
  const r = mkdtempSync(join(tmpdir(), "session-status-"));
  const access = join(r, "access.json");
  writeFileSync(access, JSON.stringify({ allowFrom: ["7"] }));
  const bridgeEnv = join(r, "bridge.env");
  writeFileSync(bridgeEnv, "TELEGRAM_MONITOR_CHAT_ID=-1009\n");
  const base: Record<string, string | undefined> = { ...process.env };
  for (const k of ["HIMMEL_SESSION_STATUS", "TELEGRAM_GROUP_CHAT_ID", "TELEGRAM_MONITOR_CHAT_ID"]) delete base[k];
  const p = Bun.spawnSync(["bun", join(import.meta.dir, "session-status.ts"), event], {
    env: { ...base, BRIDGE_ROOT: r, HIMMEL_TEST_FIXTURE: "1", TELEGRAM_ACCESS_PATH: access, HIMMEL_CONFIG_DIR: r, HIMMEL_JIRA_MIRROR: join(r, "mirror", "x"), TELEGRAM_ENV: bridgeEnv, ...env },
    stdout: "pipe", stderr: "pipe",
  });
  const f = join(r, "monitor", "outbox.jsonl");
  return { spool: existsSync(f) ? readFileSync(f, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l)) : [], dm: existsSync(join(r, "sessions", "__chat__", "outbox.jsonl")), err: p.stderr.toString() };
};

test("main: a session end and a notification go whole to the alerts spool as monitor kinds, never to the DM", () => {
  const long = "w ".repeat(3000) + "end";
  const end = runMain("sessionend", { TG_REPO_NAME: "himmel", TG_BRANCH: "main", TG_LAST_ASSISTANT: long });
  expect(end.spool.map((x) => x.kind)).toEqual(["session-end"]);
  expect(end.spool[0].text).toContain(long);
  expect(end.dm).toBe(false);
  const note = runMain("notification", { TG_REPO_NAME: "himmel", TG_NOTIFICATION_TYPE: "permission_prompt", TG_MESSAGE: "Bash needs approval" });
  expect(note.spool.map((x) => [x.kind, x.text])).toEqual([["session-notification", "🔔 himmel: permission_prompt — Bash needs approval"]]);
});

test("main: HIMMEL_SESSION_STATUS=0 and a missing operator chat queue nothing", () => {
  const off = runMain("sessionend", { TG_REPO_NAME: "himmel", HIMMEL_SESSION_STATUS: "0" });
  expect(off.spool).toEqual([]);
  expect(off.err).toContain("HIMMEL_SESSION_STATUS=0");
  const none = runMain("sessionend", { TG_REPO_NAME: "himmel", TELEGRAM_ACCESS_PATH: "/nonexistent/access.json" });
  expect(none.spool).toEqual([]);
  expect(none.dm).toBe(false);
});

test("main: with no monitoring chat anywhere, or a legacy group id set empty, nothing is queued", () => {
  const noEnvFile = join(mkdtempSync(join(tmpdir(), "session-status-")), "absent.env");
  const unconfigured = runMain("sessionend", { TG_REPO_NAME: "himmel", TELEGRAM_ENV: noEnvFile });
  expect(unconfigured.spool).toEqual([]);
  expect(unconfigured.err).toContain("no monitoring chat");
  const procOnly = runMain("sessionend", { TG_REPO_NAME: "himmel", TELEGRAM_ENV: noEnvFile, TELEGRAM_MONITOR_CHAT_ID: "-1009" });
  expect(procOnly.spool).toEqual([]);
  expect(procOnly.err).toContain("no monitoring chat");
  const emptied = runMain("notification", { TG_REPO_NAME: "himmel", TELEGRAM_GROUP_CHAT_ID: "" });
  expect(emptied.spool).toEqual([]);
  expect(emptied.err).toContain("set empty");
});

// --- (b) graceful silent no-op when access.json names no operator chat -----

test("runSessionEndStatus: chatId null -> skip-no-chat, sendAlert never called (silent no-op)", async () => {
  let called = false;
  const outcome = await runSessionEndStatus({
    chatId: null,
    repoName: "himmel",
    branch: "main",
    lastAssistant: "did stuff",
    sendAlert: async () => { called = true; return true; },
    log: () => {},
  });
  expect(outcome).toBe("skip-no-chat");
  expect(called).toBe(false);
});

test("runNotificationStatus: chatId null -> skip-no-chat, sendAlert never called (silent no-op)", async () => {
  let called = false;
  const outcome = await runNotificationStatus({
    chatId: null,
    repoName: "himmel",
    notificationType: "idle_prompt",
    message: "waiting on you",
    sendAlert: async () => { called = true; return true; },
    log: () => {},
  });
  expect(outcome).toBe("skip-no-chat");
  expect(called).toBe(false);
});

test("runSessionEndStatus: chatId present -> composes + sends, returns sent", async () => {
  const sent: string[] = [];
  const outcome = await runSessionEndStatus({
    chatId: 123,
    repoName: "himmel",
    branch: "main",
    lastAssistant: "did stuff",
    sendAlert: async (text) => { sent.push(text); return true; },
  });
  expect(outcome).toBe("sent");
  expect(sent).toHaveLength(1);
});

test("runSessionEndStatus: sendAlert failure (Telegram drop) -> undelivered, never throws", async () => {
  const outcome = await runSessionEndStatus({
    chatId: 123,
    repoName: "himmel",
    sendAlert: async () => false,
  });
  expect(outcome).toBe("undelivered");
});

// --- (c) PHI / salus exclusion ----------------------------------------------

test("isSalusRepo: matches salus (any case, as a substring) and does not match unrelated names", () => {
  expect(isSalusRepo("salus")).toBe(true);
  expect(isSalusRepo("Salus")).toBe(true);
  expect(isSalusRepo("my-SALUS-vault")).toBe(true);
  expect(isSalusRepo("himmel")).toBe(false);
  expect(isSalusRepo("luna")).toBe(false);
  expect(isSalusRepo(undefined)).toBe(false);
});

test("composeSessionEndStatus: salus repo NEVER includes the last-assistant text, even if passed in", () => {
  const phiLooking = "Patient reports elevated blood pressure, medication X 20mg.";
  const text = composeSessionEndStatus({
    repoName: "salus",
    branch: "main",
    lastAssistant: phiLooking,
    mergepubLine: "/mergepub 1 abc",
  });
  expect(text).not.toContain(phiLooking);
  expect(text).not.toContain("/mergepub");
  expect(text.toLowerCase()).toContain("redacted");
  expect(text.toLowerCase()).not.toContain("salus");
});

test("composeNotificationStatus: salus repo NEVER includes the notification message", () => {
  const phiLooking = "Confirm dosage change for patient record #4471?";
  const text = composeNotificationStatus({
    repoName: "salus-vault",
    notificationType: "permission_prompt",
    message: phiLooking,
  });
  expect(text).not.toContain(phiLooking);
  expect(text.toLowerCase()).toContain("redacted");
  expect(text.toLowerCase()).not.toContain("salus");
});

test("runSessionEndStatus: salus repo still sends a status (chat configured) but the delivered text is redacted", async () => {
  const phiLooking = "diagnosis: hypertension";
  const sent: string[] = [];
  const outcome = await runSessionEndStatus({
    chatId: 123,
    repoName: "salus",
    lastAssistant: phiLooking,
    sendAlert: async (text) => { sent.push(text); return true; },
  });
  expect(outcome).toBe("sent");
  expect(sent[0]).not.toContain(phiLooking);
});

test("runNotificationStatus: salus repo still sends a status but the delivered text is redacted", async () => {
  const phiLooking = "lab result flagged abnormal";
  const sent: string[] = [];
  const outcome = await runNotificationStatus({
    chatId: 123,
    repoName: "salus",
    notificationType: "permission_prompt",
    message: phiLooking,
    sendAlert: async (text) => { sent.push(text); return true; },
  });
  expect(outcome).toBe("sent");
  expect(sent[0]).not.toContain(phiLooking);
});
