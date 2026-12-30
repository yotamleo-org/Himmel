import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";

export const ENRICHMENT_STATES = ["stub", "text_ready", "enriched", "degraded_terminal"] as const;
export type EnrichmentState = (typeof ENRICHMENT_STATES)[number];

export interface ClipState {
  enrichment_state: EnrichmentState;
  pending_stages: string[];
}

const MIN_BODY_CHARS = 40;
const MAX_ATTEMPTS = 5;
const DEAD = /^(?:http[_ ]?(?:404|410|403[_ -]?deleted)|deleted|removed|gone|post_deleted|not_found)\b/i;
const unquote = (s: string): string => s.trim().replace(/^(["'])(.*)\1$/, "$2").trim();
const truthy = (v: string | undefined): boolean => v !== undefined && /^true$/i.test(v.trim());

function splitNote(text: string): { fm: Map<string, string>; body: string } {
  const lines = text.replace(/^﻿/, "").split(/\r?\n/);
  const fm = new Map<string, string>();
  if (lines[0]?.trimEnd() !== "---") return { fm, body: lines.join("\n") };
  let listKey: string | null = null;
  for (let i = 1; i < lines.length; i++) {
    const line = lines[i] ?? "";
    if (line.trimEnd() === "---") return { fm, body: lines.slice(i + 1).join("\n") };
    const item = /^\s*-\s+(.*)$/s.exec(line);
    if (item && listKey !== null) {
      const prev = fm.get(listKey) || "[]";
      fm.set(listKey, `${prev.slice(0, -1)}${prev === "[]" ? "" : ","}${unquote(item[1] as string)}]`);
      continue;
    }
    const m = /^([A-Za-z0-9_]+):\s*(.*)$/s.exec(line);
    listKey = null;
    if (m) {
      const value = unquote(m[2] as string);
      fm.set(m[1] as string, value);
      if (value === "") listKey = m[1] as string;
    }
  }
  return { fm, body: "" };
}

function stagesOf(fm: Map<string, string>): string[] {
  const out: string[] = [];
  const raw = (fm.get("pending_stages") ?? "").replace(/^\[|\]$/g, "");
  for (const s of raw.split(",")) {
    const n = unquote(s);
    if (n && !out.includes(n)) out.push(n);
  }
  const legacy: [string, string][] = [["needs_thread", "thread"], ["x_media_pending", "media"], ["ig_media_pending", "media"], ["evidence_pending", "evidence"]];
  for (const [key, stage] of legacy) if (truthy(fm.get(key)) && !out.includes(stage)) out.push(stage);
  return out;
}

export function clipStateOf(text: string): ClipState {
  const { fm, body } = splitNote(text);
  const stages = stagesOf(fm);
  const explicit = fm.get("enrichment_state") ?? "";
  const attempts = Number.parseInt(fm.get("attempt_count") ?? "0", 10) || 0;
  const terminal =
    explicit === "degraded_terminal" ||
    (stages.length > 0 && (DEAD.test(fm.get("last_error") ?? "") || attempts >= MAX_ATTEMPTS));
  if (terminal) return { enrichment_state: "degraded_terminal", pending_stages: [] };
  const content = body
    .split("\n")
    .filter((l) => l.trim() !== "" && !/^#{1,6}\s/.test(l.trim()) && !/^<!--.*-->$/.test(l.trim()) && !/^\*\(.*\)\*$/.test(l.trim()))
    .join("")
    .trim();
  const thin = content.length < MIN_BODY_CHARS;
  let state: EnrichmentState;
  if ((ENRICHMENT_STATES as readonly string[]).includes(explicit)) state = explicit as EnrichmentState;
  else if (thin) state = "stub";
  else if (stages.length > 0 || fm.get("enrichment_status") === "partial") state = "text_ready";
  else state = "enriched";
  if (state === "enriched" && stages.length > 0) state = "text_ready";
  if (state === "enriched" && thin) state = "stub";
  return { enrichment_state: state, pending_stages: stages };
}

export function lunaStateDir(env: NodeJS.ProcessEnv): string {
  if (env["LUNA_STATE_DIR"]) return env["LUNA_STATE_DIR"];
  return join(env["XDG_STATE_HOME"] || join(env["HOME"] || homedir(), ".local", "state"), "luna");
}

export async function readWatermarkMs(env: NodeJS.ProcessEnv): Promise<number | null> {
  try {
    const w = JSON.parse(await readFile(join(lunaStateDir(env), "qmd-luna-watermark.json"), "utf8")) as { watermark_ts?: unknown };
    const ms = typeof w.watermark_ts === "string" ? Date.parse(w.watermark_ts) : Number.NaN;
    return Number.isFinite(ms) ? ms : null;
  } catch {
    return null;
  }
}
