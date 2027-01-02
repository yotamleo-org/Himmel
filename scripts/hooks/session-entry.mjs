// Usage: node session-entry.mjs <hook script>... < <hook input>
// One hook entry for several scripts: looks first, without starting anything, and starts only the scripts that have work.
import { spawn } from "node:child_process";
import { closeSync, fstatSync, openSync, readdirSync, readFileSync, readSync, statSync } from "node:fs";
import { userInfo } from "node:os";
import { basename, dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const hooks = dirname(fileURLToPath(import.meta.url));
const env = process.env;
const WINDOW = 8 * 1024 * 1024 + 65536;
const ASK = /^[ \t]*(?:(?:\d+[.)]|[-*•])[ \t]*)?Needs you:/m;

const input = readFileSync(0, "utf8");
let call = {}, unreadable = false;
try { call = JSON.parse(input) ?? {}; } catch { unreadable = true; }
const reply = typeof call.last_assistant_message === "string" ? call.last_assistant_message : "";

function part(file, fromEnd, most) {
  const fd = openSync(file, "r");
  try {
    const { size } = fstatSync(fd);
    const bytes = Buffer.alloc(Math.min(size, most));
    return bytes.toString("utf8", 0, readSync(fd, bytes, 0, bytes.length, fromEnd ? size - bytes.length : 0));
  } finally {
    closeSync(fd);
  }
}

function queueLock() {
  if (!env.XDG_RUNTIME_DIR) return true;
  try { return readdirSync(join(env.XDG_RUNTIME_DIR, "himmel-queue-lock")).length > 0; } catch { return false; }
}

function mainCheckout() {
  try { return statSync(join(env.CLAUDE_PROJECT_DIR, ".git")).isDirectory(); } catch { return false; }
}

function chiefInT3() {
  if (env.NEEDS_YOU_CHIEF_PROBE) return true;
  if (!env.T3CODE_THREAD_ID) return false;
  try {
    const { chiefs } = JSON.parse(readFileSync(join(userInfo().homedir, ".himmel/state/cp/chief-target.json"), "utf8"));
    return Object.values(chiefs).some((chief) => chief?.threadId === env.T3CODE_THREAD_ID);
  } catch {
    return false;
  }
}

function telegramLine() {
  let text;
  try { text = part(call.transcript_path, true, WINDOW); } catch { return false; }
  if (text.includes("WAKE telegram") || text.includes("[telegram from=")) return true;
  const files = new Set([...text.matchAll(/<output-file>([^<]*)<\/output-file>/g)].map((found) => found[1]));
  return [...files].some((file) => {
    try { return part(file, false, 64).startsWith("WAKE telegram"); } catch { return false; }
  });
}

const hasWork = {
  "stop-chief-idle-guard.sh": () => call.stop_hook_active !== true && queueLock(),
  "stop-chief-ask-mirror.sh": () => ASK.test(reply) && (Boolean(env.T3CODE_THREAD_ID) || queueLock()),
  "stop-chief-telegram-reply.sh": () => call.stop_hook_active !== true && env.HIMMEL_CONSOLE_LEG !== "1"
    && (mainCheckout() || Boolean(env.HIMMEL_CONSOLE_DOC))
    && ((/needs you|\?/i.test(reply) && chiefInT3()) || telegramLine()),
};

function run(script) {
  return new Promise((done) => {
    const child = spawn("/bin/sh", [join(hooks, "../lib/run-node.sh"), join(hooks, "run-hook-with-bash.js"), script], { stdio: ["pipe", "pipe", "inherit"] });
    let out = "";
    child.stdout.on("data", (chunk) => { out += chunk; });
    child.stdin.on("error", () => {});
    child.on("error", (e) => { console.error(`session-entry: ${basename(script)} did not start: ${e.message}`); done({ out, code: 1 }); });
    child.on("close", (code) => done({ out: out.trim(), code: code ?? 1 }));
    child.stdin.end(input);
  });
}

const due = process.argv.slice(2).filter((script) => unreadable || (hasWork[basename(script)]?.() ?? true));
const ran = await Promise.all(due.map(run));
const said = ran.map((r) => r.out).filter(Boolean);
const answers = said.map((s) => { try { return JSON.parse(s); } catch { return { systemMessage: s }; } });
const reasons = answers.filter((a) => a.decision === "block").map((a) => a.reason);
const notices = answers.map((a) => a.systemMessage).filter(Boolean);
if (said.length > 1) {
  console.log(JSON.stringify({
    ...(reasons.length && { decision: "block", reason: reasons.join(" ALSO: ") }),
    ...(notices.length && { systemMessage: notices.join("\n") }),
  }));
} else if (said.length) console.log(said[0]);
const codes = ran.map((r) => r.code);
process.exitCode = codes.includes(2) ? 2 : reasons.length ? 0 : Math.max(0, ...codes);
