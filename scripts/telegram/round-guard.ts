// scripts/telegram/round-guard.ts. The symptom-brief loop breaker.
//
// Live incident (2026-08-04): one ticket burned FOUR CR review rounds across
// four overnight workers without landing. Every round's dispatch brief described
// the PREVIOUS round's defect; nobody ever wrote down the invariant all four
// defects shared (what identity a CR certificate is keyed to). The orchestrator
// holds the full history and kept handing the symptom forward; the worker lane
// inherits nothing and can only fix what the brief names. Nothing in the system
// noticed "this ticket is on round N" and forced a change of approach, so per
// CLAUDE.md's structural>instructional doctrine this guard makes the dispatch
// REFUSE, rather than adding more handover prose.
//
// Mechanism: the CR ledger (<git-common-dir>/cr-critic-scores.jsonl) already
// records review evidence per branch. The counter follows the TICKET's
// trailing sequence of heads with blocking critic findings across every branch
// that carries the ticket key; a clean response resets that sequence. The
// budget is keyed on the ticket, not the branch or the panel, so a respawned
// panel on a fresh branch (or an anonymous dispatch) cannot reset it. Two-stage escalation (see the threshold constants below for the
// operator decision + evidence): at ROUND_WARN_THRESHOLD consecutive blocking
// reviews the dispatch is refused unless the brief carries a substantive
// `INVARIANT:` section, the property every prior round's defect violated,
// which the whole fix must preserve; at
// ROUND_ESCALATE_THRESHOLD the CHEAP LANE ITSELF is refused. The permitted
// paths are a judgment-tier lane given the abstraction as the task, or an
// explicit recorded operator override (--rounds-override). The guard cannot
// check an invariant is TRUE; it forces the escalation step all four
// rounds skipped.
//
// FAIL-OPEN by design: no ticket key extractable, no ledger, unreadable ledger,
// malformed lines, all pass. This is a workflow guard against an expensive
// loop, not a security gate; blocking every dispatch on a fresh clone (no
// ledger) or a keyless exploratory brief would be a worse failure than the one
// it prevents. The refusal itself is self-serviceable (add the section and
// re-dispatch), so there is no bypass env var to leak into automation.
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";

export const ROUND_WARN_THRESHOLD = 2;
export const ROUND_ESCALATE_THRESHOLD = 3;

export const ROUNDS_OVERRIDE_MIN_CHARS = 20;

export const INVARIANT_MIN_CHARS = 40;

export function extractTicketKey(branch: string | undefined, name: string | undefined, task: string): string | undefined {
  for (const s of [branch, name]) {
    const m = s?.match(/(?:^|[^a-zA-Z0-9])([a-zA-Z][a-zA-Z0-9]*-[0-9]+)(?![a-zA-Z0-9])/);
    if (m) return m[1].toUpperCase();
  }
  const m = task.match(/(?:^|[^A-Za-z0-9])([A-Z][A-Z0-9]*-[0-9]+)(?![A-Za-z0-9])/);
  return m ? m[1].toUpperCase() : undefined;
}

export function countReviewedRounds(ledgerLines: string[], ticketKey: string): { rounds: number; heads: string[] } {
  type LedgerRecord = {
    kind?: string; branch?: unknown; head?: unknown; target_head?: unknown;
    status?: unknown; finding_id?: unknown; severity?: unknown; verdict?: unknown;
    artifact?: unknown; perspective?: unknown; deferred_to?: unknown; reason?: unknown;
    set?: unknown;
  };
  const records: LedgerRecord[] = [];
  for (const line of ledgerLines) {
    try { records.push(JSON.parse(line)); } catch { }
  }

  const SEP = String.fromCharCode(31);
  const headGroup = (value: unknown): string | undefined => {
    const head = String(value ?? "").trim().toLowerCase();
    return /^[0-9a-f]{7,40}$/.test(head) ? head.slice(0, 7) : undefined;
  };
  const sameHead = (x: unknown, y: unknown): boolean => {
    const a = String(x ?? "").trim().toLowerCase();
    const b = String(y ?? "").trim().toLowerCase();
    if (!/^[0-9a-f]{7,40}$/.test(a) || !/^[0-9a-f]{7,40}$/.test(b)) return false;
    return a.startsWith(b) || b.startsWith(a);
  };
  const identityKey = (o: LedgerRecord): string =>
    [String(o.finding_id ?? ""), String(o.artifact || "diff"), String(o.perspective || "off")].join(SEP);
  const amendBuckets = new Map<string, { seq: number; target: unknown; set: Record<string, unknown> }[]>();
  let amendSeq = 0;
  for (const record of records) {
    if (record.kind !== "amend" || !record.set || typeof record.set !== "object") continue;
    const seq = amendSeq++;
    const h = headGroup(record.target_head);
    if (!h) continue;
    const bucketKey = identityKey(record) + SEP + h;
    const bucket = amendBuckets.get(bucketKey) ?? [];
    bucket.push({ seq, target: record.target_head, set: record.set as Record<string, unknown> });
    amendBuckets.set(bucketKey, bucket);
  }

  const esc = ticketKey.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const ticketBranch = new RegExp(`(?:^|[^a-zA-Z0-9])${esc}(?![a-zA-Z0-9])`, "i");
  const cycles = new Map<string, { head: string; order: number; responded: boolean; blocking: boolean }>();
  for (let order = 0; order < records.length; order++) {
    const raw = records[order];
    if (raw.kind !== "avail" && raw.kind !== "finding") continue;
    let record = raw;
    if (raw.kind === "finding") {
      const key = identityKey(raw);
      let after = -1;
      const cursors = new Map<string, number>();
      for (;;) {
        const h = headGroup(record.head);
        const bucketKey = key + SEP + h;
        const bucket = h ? amendBuckets.get(bucketKey) : undefined;
        if (!bucket) break;
        let i = cursors.get(bucketKey) ?? 0;
        while (i < bucket.length && !(bucket[i].seq > after && sameHead(bucket[i].target, record.head))) i++;
        if (i === bucket.length) break;
        const amend = bucket[i];
        record = { ...record, ...amend.set };
        after = amend.seq;
        cursors.set(bucketKey, i + 1);
      }
    }
    const branch = String(record.branch ?? "");
    if (!ticketBranch.test(branch)) continue;
    const head = headGroup(record.head);
    if (!head) continue;
    const cycleKey = branch + SEP + head;
    const cycle = cycles.get(cycleKey) ?? { head, order, responded: false, blocking: false };
    if (record.kind === "avail") {
      if (record.status === "ok") {
        if (!cycle.responded) cycle.order = order;
        cycle.responded = true;
      }
    } else {
      if (!cycle.responded) cycle.order = order;
      cycle.responded = true;
      const ticket = typeof record.deferred_to === "string" ? record.deferred_to.trim() : "";
      const why = typeof record.reason === "string" ? record.reason.trim() : "";
      const deferred = record.verdict === "deferred" && /^[A-Z][A-Z0-9]*-[0-9]+$/.test(ticket) && why;
      if ((record.severity === "crit" || record.severity === "imp") && record.verdict !== "disproved" && !deferred) {
        cycle.blocking = true;
      }
    }
    cycles.set(cycleKey, cycle);
  }

  const reviewed = [...cycles.values()].filter((cycle) => cycle.responded).sort((a, b) => a.order - b.order);
  let start = reviewed.length;
  while (start > 0 && reviewed[start - 1].blocking) start--;
  const failed = reviewed.slice(start);
  return { rounds: failed.length, heads: failed.map((cycle) => cycle.head) };
}

export function hasSubstantiveInvariant(task: string): boolean {
  const lines = task.split(/\r?\n/);
  const start = lines.findIndex((line) => /^INVARIANT:[ \t]*$/.test(line));
  if (start < 0) return false;
  const body: string[] = [];
  for (const line of lines.slice(start + 1)) {
    if (/^[A-Z][A-Z0-9 _/-]{2,}:[ \t]*(?:.*)?$/.test(line)) break;
    body.push(line);
  }
  const content = body.join(" ").replace(/\s+/g, " ").trim();
  if (/^<.*>$/.test(content)) return false;
  return content.length >= INVARIANT_MIN_CHARS;
}

export function readCrLedgerLines(cwd: string): string[] {
  try {
    const r = Bun.spawnSync(["git", "-C", cwd, "rev-parse", "--path-format=absolute", "--git-common-dir"], { stdout: "pipe", stderr: "pipe" });
    if (r.exitCode !== 0) return [];
    const ledger = join(r.stdout.toString().trim(), "cr-critic-scores.jsonl");
    if (!existsSync(ledger)) return [];
    return readFileSync(ledger, "utf8").split("\n").filter(Boolean);
  } catch {
    return [];
  }
}

export function checkRoundGuard(
  lane: string,
  args: { task: string; branch?: string; name?: string; cwd: string; roundsOverride?: string },
  readLedger: (cwd: string) => string[] = readCrLedgerLines,
): { refusal?: string; note?: string } {
  const ticket = extractTicketKey(args.branch, args.name, args.task);
  if (!ticket) return {};
  const { rounds, heads } = countReviewedRounds(readLedger(args.cwd), ticket);
  if (rounds < ROUND_WARN_THRESHOLD) return {};
  const override = (args.roundsOverride ?? "").trim();
  if (override.length >= ROUNDS_OVERRIDE_MIN_CHARS) {
    return { note: `${lane}: round guard OVERRIDE: ${ticket} is on review round ${rounds + 1} (${rounds} consecutive blocking reviews) — cheap-lane dispatch proceeding on recorded operator authority: "${override}"` };
  }
  if (rounds >= ROUND_ESCALATE_THRESHOLD) {
    const permittedPaths = lane === "agent-dispatch"
      ? [
          `Permitted paths (this chokepoint has no --rounds-override — the flag is not wired here, and there is no way to re-dispatch through the Agent tool with it):`,
          `  (a) ESCALATE: stop dispatching this ticket's implementation through the Agent tool here and hand it to a judgment-tier lane instead (see /lanes) — give it the abstraction as the task: "state the invariant all ${rounds} rounds' defects violated, then fix to it," never the newest defect;`,
          `  (b) an operator-launched worker (e.g. via headed-arm-worker.sh) can still call spawn-glm/spawn-claudex directly with --rounds-override "<reason>" (>= ${ROUNDS_OVERRIDE_MIN_CHARS} chars) if another cheap round is genuinely justified — that path does not go through this hook.`,
        ]
      : [
          `Permitted paths:`,
          `  (a) ESCALATE: route this to a judgment-tier lane (see /lanes) with the abstraction as the task — "state the invariant all ${rounds} rounds' defects violated, then fix to it" — never the newest defect;`,
          `  (b) OPERATOR OVERRIDE: re-dispatch with --rounds-override "<why another cheap round is justified>" (>= ${ROUNDS_OVERRIDE_MIN_CHARS} chars${override ? `; the reason given was too short` : ""}). Appropriate for a purely mechanical batch of nit/sug fixes with no open crit/imp design question. The reason is recorded in the transcript.`,
        ];
    return {
      refusal: [
        `${lane}: REFUSED (round guard): ${ticket} already has ${rounds} consecutive blocking reviews on the ticket (heads: ${heads.join(", ")}) — buying another cheap-lane round is the failure mode itself, not a fix for it.`,
        `Evidence class: four rounds of competent workers with increasingly detailed briefs each fixed the symptom and exposed the next seam; what broke the loop was a JUDGMENT-TIER pass given the abstraction as the task. At this round the thing that must change is the model, not the brief.`,
        ...permittedPaths,
      ].join("\n"),
    };
  }
  if (hasSubstantiveInvariant(args.task)) {
    return { note: `${lane}: round guard: ${ticket} is on review round ${rounds + 1} (${rounds} consecutive blocking reviews in the CR ledger) — INVARIANT section present, dispatching. At ${ROUND_ESCALATE_THRESHOLD} consecutive blocking reviews a cheap-lane dispatch will be refused outright.` };
  }
  return {
    refusal: [
      `${lane}: REFUSED (round guard): ${ticket} already has ${rounds} consecutive blocking reviews on the ticket (heads: ${heads.join(", ")}) and this brief names no invariant.`,
      `A second failed review is the second drift (CLAUDE.md: escalate to structural on the second): each round's brief so far describes the previous defect, the worker fixes exactly that, and the next seam surfaces. Do NOT re-describe the newest defect.`,
      `Re-dispatch with a line-delimited section in the brief:`,
      `INVARIANT:`,
      `  <the single property every prior round's defect violated — what the fix must preserve, stated so a reviewer can check the WHOLE change against it (>= ${INVARIANT_MIN_CHARS} chars)>`,
      `FILES:`,
      `  <the files in scope; this next ALL-CAPS section header ends the invariant body>`,
      `Derive it from ALL prior rounds' findings (grep the CR ledger $(git rev-parse --git-common-dir)/cr-critic-scores.jsonl for ${ticket}), not from the last round alone. If you cannot state the invariant, the ticket needs a design pass or an escalation lane, not another worker round — and at ${ROUND_ESCALATE_THRESHOLD} consecutive blocking reviews this guard refuses a cheap-lane dispatch outright.`,
    ].join("\n"),
  };
}

if (import.meta.main) {
  const argv = process.argv.slice(2);
  if (argv[0] !== "check") {
    console.error("usage: round-guard.ts check --cwd <dir> [--branch <name>] --task-file <path> [--rounds-override <text>]");
    process.exit(2);
  }
  let cwd: string | undefined;
  let branch: string | undefined;
  let taskFile: string | undefined;
  let roundsOverride: string | undefined;
  for (let i = 1; i < argv.length; i++) {
    const flag = argv[i];
    if (flag === "--cwd") cwd = argv[++i];
    else if (flag === "--branch") branch = argv[++i];
    else if (flag === "--task-file") taskFile = argv[++i];
    else if (flag === "--rounds-override") roundsOverride = argv[++i];
  }
  if (!cwd || !taskFile) {
    console.error("round-guard.ts check: --cwd and --task-file are required");
    process.exit(2);
  }
  let task: string;
  try {
    task = readFileSync(taskFile, "utf8");
  } catch (err) {
    console.error(`round-guard.ts check: cannot read --task-file ${taskFile}: ${err instanceof Error ? err.message : String(err)}`);
    process.exit(2);
  }
  if (!branch) {
    try {
      const r = Bun.spawnSync(["git", "-C", cwd, "rev-parse", "--abbrev-ref", "HEAD"], { stdout: "pipe", stderr: "pipe" });
      if (r.exitCode === 0) {
        const detected = r.stdout.toString().trim();
        if (detected && detected !== "HEAD") branch = detected;
      }
    } catch { }
  }
  const result = checkRoundGuard("agent-dispatch", { task, branch, cwd, roundsOverride });
  if (result.refusal) {
    console.error(result.refusal);
    process.exit(2);
  }
  if (result.note) console.error(result.note);
  process.exit(0);
}
