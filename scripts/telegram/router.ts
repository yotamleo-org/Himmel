// Pure-code inbound router for the telegram bridge v2.
// Classifies a raw message string into control | dispatch | followup | chat.
// No side effects, no I/O, table-driven matching only.
//
// SECURITY: ticket keys must validate ^[A-Z][A-Z0-9]+-[0-9]+$. A bad key in
// "work on <X>" / "stop <X>" falls through to chat (never dispatch/control),
// so attacker-controlled text can never reach a ticket path.
const KEY = /^[A-Z][A-Z0-9]+-[0-9]+$/;
export const isTicketKey = (s: string): boolean => KEY.test(s);

export type Route =
  | { kind: "control"; verb: "status" | "sessions" }
  | { kind: "control"; verb: "stop"; ticket: string }
  | { kind: "dispatch"; ticket: string }
  | { kind: "followup"; ticket: string; text: string }
  | { kind: "auto"; op: "arm-resume"; arg: string; time: string }
  | { kind: "auto"; op: "merge-public"; arg: string; time: string }
  | { kind: "auto"; op: "restart"; arg: string; time: string }
  | { kind: "auto"; op: "launch-bypass-worker" | "cr-grant-delta"; arg: string; time: string }
  | { kind: "auto"; op: "station-status" | "revert-main" | "repin-hooks" | "launch-worker" | "cr-reset" | "close-wrapped" | "relaunch-chief" | "restart-bridge" | "allow-rule" | "confirm"; arg: string; time: string }
  | { kind: "console"; name: string; text: string }
  | { kind: "consoles" }
  | { kind: "fleet"; verb: "status" | "workers" | "go?" | "push" | "halt"; worker?: string }
  | { kind: "fleet-malformed" }
  | { kind: "approve"; pr: number; prefix: string }
  | { kind: "lockdown" }
  | { kind: "chat"; text: string };

const ARM = /^\/arm\s+(\S+)(?:\s+(?:at\s+((?:[01][0-9]|2[0-3]):[0-5][0-9])|(auto|smart)))?$/;

const MERGEPUB = /^\/mergepub\s+#?(\d{1,6})\s+([0-9a-f]{12,40})$/i;

const RESTART = /^\/restart(?:\s+(full))?$/i;

const CONSOLE_VERB = /^\/(chiefs?)(?:@([A-Za-z0-9_]+))?(?=\s|$)/i;

const APPROVE = /^approve\s+#?([1-9][0-9]{0,5})\s+([0-9a-f]{1,40})$/i;

const FLEET_VERB = /^\/(lockdown|fleet|workers|legs|halt|go|push)(?:@([A-Za-z0-9_]+))?(?![A-Za-z0-9_@])/i;

export type BrakeClaim =
  | { kind: "brake"; text: string; tagged: boolean }
  | { kind: "kill"; reason: string; tagged: boolean }
  | { kind: "kill-confirm"; code: string; tagged: boolean }
  | { kind: "resume"; receipt: string; tagged: boolean }
  | { kind: "resume-confirm"; code: string; tagged: boolean }
  | { kind: "brake-malformed"; verb: "brake" | "kill" | "resume"; confirm: boolean; tagged: boolean };

const BRAKE_VERB = /^\/(brake|kill|resume)(?:@([A-Za-z0-9_]+))?(?=\s|$)/i;
const BRAKE_MODEL_TAG = /^model:\s*\S+\s+/i;
const BRAKE_CODE = /^[0-9a-f]{8}$/;
const BRAKE_RECEIPT = /^brk-[0-9]+-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{4}$/;

export function brakeClaim(text: string, botUsername?: string | null): BrakeClaim | null {
  let t = text.trim();
  const tag = BRAKE_MODEL_TAG.exec(t);
  const tagged = tag !== null;
  if (tag) t = t.slice(tag[0].length);
  const m = BRAKE_VERB.exec(t);
  if (!m) return null;
  const verb = m[1].toLowerCase() as "brake" | "kill" | "resume";
  if (m[2] && botUsername && m[2].toLowerCase() !== botUsername.toLowerCase()) return null;
  const rest = t.slice(m[0].length).trim();
  const malformed = (confirm: boolean): BrakeClaim => ({ kind: "brake-malformed", verb, confirm, tagged });
  if (m[2] && !botUsername) return malformed(false);
  if (verb === "brake") return { kind: "brake", text: rest, tagged };
  const words = rest.split(/\s+/).filter((w) => w !== "");
  const isConfirm = words[0]?.toLowerCase() === "confirm";
  if (isConfirm) {
    if (words.length !== 2 || !BRAKE_CODE.test(words[1])) return malformed(true);
    return { kind: verb === "kill" ? "kill-confirm" : "resume-confirm", code: words[1], tagged };
  }
  if (verb === "kill") return { kind: "kill", reason: rest, tagged };
  if (words.length !== 1 || !BRAKE_RECEIPT.test(words[0])) return malformed(false);
  return { kind: "resume", receipt: words[0], tagged };
}

export function classify(raw: string, botUsername?: string | null): Route {
  const t = raw.trim();
  const fv = t.match(FLEET_VERB);
  const fvVerb = fv ? fv[1].toLowerCase() : "";
  const fvAddressed = !fv || !fv[2] || (botUsername ? fv[2].toLowerCase() === botUsername.toLowerCase() : fvVerb === "halt" || fvVerb === "lockdown");
  if (fv && fvAddressed) {
    const verb = fvVerb;
    const rest = t.slice(fv[0].length);
    if (rest === "") {
      if (verb === "lockdown") return { kind: "lockdown" };
      if (verb === "fleet") return { kind: "fleet", verb: "status" };
      if (verb === "workers" || verb === "legs") return { kind: "fleet", verb: "workers" };
      if (verb === "halt") return { kind: "fleet", verb: "halt" };
    }
    const label = rest.match(/^ ([A-Za-z0-9_.-]{1,64})$/);
    if (label && !label[1].includes("..") && (verb === "go" || verb === "push" || verb === "halt")) return { kind: "fleet", verb: verb === "go" ? "go?" : verb, worker: label[1] };
    if (verb !== "lockdown") return { kind: "fleet-malformed" };
  }
  if (t === "status" || t === "sessions") return { kind: "control", verb: t as "status" | "sessions" };
  const stop = t.match(/^stop\s+(\S+)$/i);
  if (stop && KEY.test(stop[1])) return { kind: "control", verb: "stop", ticket: stop[1] };
  const disp = t.match(/^work on\s+(\S+)$/i);
  if (disp && KEY.test(disp[1])) return { kind: "dispatch", ticket: disp[1] };
  const arm = t.match(ARM);
  if (arm) return { kind: "auto", op: "arm-resume", arg: arm[1], time: arm[2] ?? arm[3] ?? "smart" };
  const mergepub = t.match(MERGEPUB);
  if (mergepub) return { kind: "auto", op: "merge-public", arg: mergepub[1], time: mergepub[2].toLowerCase() };
  const launch = t.match(/^\/launch-bypass-(?:worker|leg)\s+(\S+)\s+([A-Z][A-Z0-9_]+)$/);
  if (launch) return { kind: "auto", op: "launch-bypass-worker", arg: launch[1], time: launch[2] };
  const grant = t.match(/^\/cr-grant-delta\s+#?(\d{1,6})\s+([0-9a-f]{40})$/i);
  if (grant) return { kind: "auto", op: "cr-grant-delta", arg: grant[1], time: grant[2].toLowerCase() };
  if (/^\/(?:station-status|repin-hooks|restart-bridge)$/.test(t)) return { kind: "auto", op: t.slice(1) as "station-status", arg: "-", time: "-" };
  const pr = t.match(/^\/(revert-main|cr-reset)\s+#?(\d{1,6})$/);
  if (pr) return { kind: "auto", op: pr[1] as "revert-main" | "cr-reset", arg: pr[2], time: "-" };
  const worker = t.match(/^\/launch-(?:worker|leg)\s+(N\d+[a-z]*)(\s+--hook-bypass)?$/);
  if (worker) return { kind: "auto", op: "launch-worker", arg: worker[1], time: worker[2] ? "bypass" : "-" };
  const closeW = t.match(/^\/close-wrapped(?:\s+(N\d+[a-z]*))?$/);
  if (closeW) return { kind: "auto", op: "close-wrapped", arg: closeW[1] ?? "-", time: "-" };
  const relaunch = t.match(/^\/relaunch-(?:chief|console)(?:\s+([a-z0-9][a-z0-9-]{0,63}))?$/);
  if (relaunch) return { kind: "auto", op: "relaunch-chief", arg: relaunch[1] ?? "-", time: "-" };
  const allowRule = t.match(/^\/allow-rule\s+([a-z0-9][a-z0-9-]{0,63})$/);
  if (allowRule) return { kind: "auto", op: "allow-rule", arg: allowRule[1], time: "-" };
  const confirmCode = t.match(/^\/confirm\s+([0-9a-f]{8})$/);
  if (confirmCode) return { kind: "auto", op: "confirm", arg: confirmCode[1], time: "-" };
  const restart = t.match(RESTART);
  if (restart) return { kind: "auto", op: "restart", arg: restart[1] ? "full" : "poller", time: "-" };
  const approve = t.match(APPROVE);
  if (approve) return { kind: "approve", pr: Number(approve[1]), prefix: approve[2].toLowerCase() };
  const verb = t.match(CONSOLE_VERB);
  if (verb && (!verb[2] || !botUsername || verb[2].toLowerCase() === botUsername.toLowerCase())) {
    const rest = t.slice(verb[0].length);
    if (/^chiefs$/i.test(verb[1])) { if (rest === "") return { kind: "consoles" }; }
    else {
      const con = rest.match(/^\s+([A-Za-z0-9_.-]+)\s+([\s\S]+)$/);
      if (con) return { kind: "console", name: con[1], text: con[2] };
      const bare = rest.match(/^\s+([\s\S]+)$/);
      if (bare) return { kind: "console", name: "", text: bare[1] };
    }
  }
  const fu = t.match(/^([A-Z][A-Z0-9]+-[0-9]+):\s*([\s\S]+)$/);
  if (fu) return { kind: "followup", ticket: fu[1], text: fu[2] };
  return { kind: "chat", text: t };
}
