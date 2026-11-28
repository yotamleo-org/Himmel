// scripts/telegram/session-status.ts. Outbound
// Telegram session status.
//
// Composes a status line for two Claude Code hook events, SessionEnd ("this
// session concluded") and Notification (permission prompt / idle-wait /
// AskUserQuestion), and hands it to the bridge router as a monitor kind
// (session-end, session-notification), so it lands in the alerts chat. The text
// goes whole: the monitor sender splits a long line into parts.
//
// Salus/PHI guard: a repo whose name matches /salus/i NEVER has session content
// included, only a generic, content-free line that does not name the repo. The
// calling bash hooks also short-circuit BEFORE extracting any transcript content
// for a salus repo, so this check is defense-in-depth, not the only guard.
//
// Silent no-op: with no operator chat in access.json (the bridge is not set up),
// runSessionEndStatus/runNotificationStatus return "skip-no-chat" WITHOUT calling
// sendAlert. Nothing is sent unless the monitoring chat is configured
// (TELEGRAM_MONITOR_CHAT_ID in the environment or the bridge env file).
// HIMMEL_SESSION_STATUS=0, or a TELEGRAM_GROUP_CHAT_ID set empty, turns both hooks off. A test fixture
// (HIMMEL_TEST_FIXTURE=1 with no BRIDGE_ROOT) and a test on the station
// (test-run-guard exit 77) never queue a line.
//
// Pure, injectable core functions (unit-testable, no network/env/fs access) + a
// thin main() that does the real I/O.

import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

export function isSalusRepo(repoName: string | undefined): boolean {
  return /salus/i.test(repoName ?? "");
}

export function composeSessionEndStatus(input: {
  repoName: string;
  branch?: string;
  reason?: string;
  lastAssistant?: string;
  mergepubLine?: string;
}): string {
  const { repoName, branch, reason } = input;
  if (isSalusRepo(repoName)) {
    return "🏁 a session in a medical-vault repo ended — content redacted";
  }
  const lines = [`🏁 ${repoName}${branch ? ` (${branch})` : ""} session ended${reason && reason !== "other" ? ` — ${reason}` : ""}`];
  const summary = (input.lastAssistant ?? "").trim();
  if (summary) lines.push(summary);
  const mergepub = (input.mergepubLine ?? "").trim();
  if (mergepub) lines.push(mergepub);
  return lines.join("\n");
}

export function composeNotificationStatus(input: {
  repoName: string;
  notificationType?: string;
  message?: string;
}): string {
  const { repoName, notificationType } = input;
  if (isSalusRepo(repoName)) {
    return `🔔 a medical-vault repo: ${notificationType || "notification"} — content redacted`;
  }
  const msg = (input.message ?? "").trim();
  return `🔔 ${repoName}: ${notificationType || "notification"}${msg ? ` — ${msg}` : ""}`;
}

export type SendFn = (text: string) => Promise<boolean>;
export type StatusOutcome = "sent" | "skip-no-chat" | "undelivered";

export async function runSessionEndStatus(opts: {
  chatId: number | null;
  repoName: string;
  branch?: string;
  reason?: string;
  lastAssistant?: string;
  mergepubLine?: string;
  sendAlert: SendFn;
  log?: (msg: string) => void;
}): Promise<StatusOutcome> {
  const log = opts.log ?? ((m: string) => console.error(m));
  if (opts.chatId === null) {
    log("telegram-session-status: no operator chat in access.json — silent no-op");
    return "skip-no-chat";
  }
  const text = composeSessionEndStatus(opts);
  const delivered = await opts.sendAlert(text);
  return delivered ? "sent" : "undelivered";
}

export async function runNotificationStatus(opts: {
  chatId: number | null;
  repoName: string;
  notificationType?: string;
  message?: string;
  sendAlert: SendFn;
  log?: (msg: string) => void;
}): Promise<StatusOutcome> {
  const log = opts.log ?? ((m: string) => console.error(m));
  if (opts.chatId === null) {
    log("telegram-session-status: no operator chat in access.json — silent no-op");
    return "skip-no-chat";
  }
  const text = composeNotificationStatus(opts);
  const delivered = await opts.sendAlert(text);
  return delivered ? "sent" : "undelivered";
}

// ── real I/O (main-only; never exercised by tests) ──────────────────────────

export function refusedHere(env: Record<string, string | undefined>, root: string, monitorChat?: string): string | null {
  if (env.HIMMEL_SESSION_STATUS === "0") return "HIMMEL_SESSION_STATUS=0";
  if (env.TELEGRAM_GROUP_CHAT_ID === "") return "TELEGRAM_GROUP_CHAT_ID is set empty";
  if (monitorChat !== undefined && !monitorChat.trim()) return "no monitoring chat is configured (TELEGRAM_MONITOR_CHAT_ID)";
  if (env.HIMMEL_TEST_FIXTURE === "1" && !env.BRIDGE_ROOT) return "a test fixture with no BRIDGE_ROOT";
  const guard = spawnSync("bash", [join(import.meta.dir, "..", "lib", "test-run-guard"), "check", "--quiet", "session-status", root], { stdio: "ignore" });
  return guard.status === 77 ? "a test on the station" : null;
}

async function monitorChatId(env: Record<string, string | undefined>): Promise<string> {
  if (env.TELEGRAM_MONITOR_CHAT_ID !== undefined) return env.TELEGRAM_MONITOR_CHAT_ID;
  try {
    const { parseBridgeEnv } = await import("./poller");
    const file = env.TELEGRAM_ENV ?? join(homedir(), ".claude", "channels", "telegram", ".env");
    return parseBridgeEnv(readFileSync(file, "utf8")).TELEGRAM_MONITOR_CHAT_ID ?? "";
  } catch { return ""; }
}

async function main(): Promise<void> {
  const env = process.env;
  const eventType = process.argv[2] === "notification" ? "notification" : "sessionend";
  const { defaultRoot } = await import("./bus");
  const refused = refusedHere(env, defaultRoot(), await monitorChatId(env));
  if (refused) { console.error(`telegram-session-status: not sent (${refused})`); return; }
  const { loadAccess, operatorChatId } = await import("./gate");
  const { routeReply } = await import("./chief-route");
  const chatId = operatorChatId(await loadAccess());
  const repoName = env.TG_REPO_NAME || "unknown-repo";
  const kind = eventType === "notification" ? "session-notification" : "session-end";

  const sendAlert: SendFn = async (text) => {
    if (chatId === null) return false;
    return (await routeReply(defaultRoot(), chatId, text, { kind, dest: "operator" })).cls !== "silent";
  };

  const result =
    eventType === "notification"
      ? await runNotificationStatus({
          chatId,
          repoName,
          notificationType: env.TG_NOTIFICATION_TYPE,
          message: env.TG_MESSAGE,
          sendAlert,
        })
      : await runSessionEndStatus({
          chatId,
          repoName,
          branch: env.TG_BRANCH,
          reason: env.TG_REASON,
          lastAssistant: env.TG_LAST_ASSISTANT,
          mergepubLine: env.TG_MERGEPUB_LINE,
          sendAlert,
        });

  if (result === "undelivered") console.error(`telegram-session-status: ${eventType} status not queued`);
}

if (import.meta.main) {
  main().catch((e) => { console.error(`telegram-session-status: fatal: ${e instanceof Error ? e.message : String(e)}`); });
}
