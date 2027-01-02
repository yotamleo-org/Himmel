/**
 * enrichment-state.mjs: the enrichment state contract for Luna clips.
 * Pure: frontmatter in, derived state out. Files are the memory; the QMD
 * index never stores state.
 *
 * Frontmatter new writers set (see enrichmentFields):
 *   enrichment_state: stub | text_ready | enriched | degraded_terminal
 *   pending_stages:   [thread, media, ...]  open set, unknown names kept
 *   terminal_reason, attempt_count, next_retry_at, last_error,
 *   state_updated_at, ingested_at (set once), enriched_at (state enriched)
 *
 * Read-compat for old notes (deriveEnrichmentState; notes are not rewritten):
 *   needs_thread: true -> pending thread
 *   x_media_pending / ig_media_pending: true -> pending media
 *   evidence_pending: true -> pending evidence
 *   enrichment_status: partial -> text_ready
 *   last_error thread_not_captured stays a retry, never terminal on age
 *   The slides-pending-digest marker lives in the body, where a scan gives
 *   false positives, so it is read only when the caller passes
 *   opts.slidesPendingDigest (visual_digest).
 *
 * Shared file shapes (luna-mcp, clip-lookup, himmel doctor read these).
 * State dir: $LUNA_STATE_DIR, else ${XDG_STATE_HOME:-~/.local/state}/luna.
 *   qmd-dirty-paths.queue    one absolute note path per line, append-only;
 *                            the Tier-1 runner takes it by atomic rename
 *   qmd-luna-watermark.json  {
 *     schema: 1,
 *     watermark_ts: ISO, start of the last successful Tier-1 update; notes
 *                   with mtime after it may not be searchable yet,
 *     last_run_ts: ISO, end of the last Tier-1 run of any outcome,
 *     last_run_status: "ok" | "failed", last_run_rc: int,
 *     queued_paths: int, newer_paths: int,
 *     tier2_backlog: int | null, tier2_last_run_ts: ISO | null,
 *     tier2_max_docs: int, the per-run cap and not a measured count,
 *     tier2_covers: the watermark_ts for which nothing is left to embed, else ""
 *   }
 */
import { appendFileSync, mkdirSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

export const STATES = Object.freeze(["stub", "text_ready", "enriched", "degraded_terminal"]);
export const MAX_ATTEMPTS = 5;
export const TIER2_MAX_DOCS = 50;

const DETERMINISTIC_DEAD = /^(?:http[_ ]?(?:404|410|403[_ -]?deleted)|deleted|removed|gone|post_deleted|not_found)\b/i;

export function lunaStateDir(env = process.env) {
  if (env.LUNA_STATE_DIR) return env.LUNA_STATE_DIR;
  return join(env.XDG_STATE_HOME || join(homedir(), ".local", "state"), "luna");
}
export const queuePath = (env) => join(lunaStateDir(env), "qmd-dirty-paths.queue");
export const watermarkPath = (env) => join(lunaStateDir(env), "qmd-luna-watermark.json");

export function enqueueDirtyPath(notePath, env = process.env) {
  try {
    if (!notePath || /[\r\n]/.test(notePath)) return false;
    mkdirSync(lunaStateDir(env), { recursive: true });
    appendFileSync(queuePath(env), notePath + "\n");
    return true;
  } catch { return false; }
}

export function readWatermark(env = process.env) {
  try {
    const w = JSON.parse(readFileSync(watermarkPath(env), "utf8"));
    return Number.isFinite(Date.parse(w.watermark_ts)) ? w : null;
  } catch { return null; }
}

const truthy = (v) => v === true || (typeof v === "string" && /^true$/i.test(v.trim()));

export function parseStages(v) {
  let items = [];
  if (Array.isArray(v)) items = v;
  else if (typeof v === "string") {
    const t = v.trim().replace(/^\[|\]$/g, "");
    items = t === "" ? [] : t.split(",");
  }
  const out = [];
  for (const s of items) {
    const n = String(s).trim().replace(/^["']|["']$/g, "").trim();
    if (n && !out.includes(n)) out.push(n);
  }
  return out;
}

const int = (v) => {
  const n = Number.parseInt(String(v ?? ""), 10);
  return Number.isFinite(n) && n >= 0 ? n : 0;
};

export function legacyStages(fm, opts = {}) {
  const out = [];
  if (truthy(fm.needs_thread)) out.push("thread");
  if (truthy(fm.x_media_pending) || truthy(fm.ig_media_pending)) out.push("media");
  if (truthy(fm.evidence_pending)) out.push("evidence");
  if (opts.slidesPendingDigest === true) out.push("visual_digest");
  return out;
}

export function deriveEnrichmentState(fm = {}, opts = {}) {
  const attempts = int(fm.attempt_count);
  const lastError = String(fm.last_error ?? "").trim();
  const explicit = String(fm.enrichment_state ?? "").trim();
  const hasExplicit = STATES.includes(explicit);

  const stages = [...parseStages(fm.pending_stages)];
  for (const s of legacyStages(fm, opts)) if (!stages.includes(s)) stages.push(s);

  const base = {
    pending_stages: stages,
    terminal_reason: null,
    attempt_count: attempts,
    next_retry_at: fm.next_retry_at ? String(fm.next_retry_at) : null,
    last_error: lastError || null,
    state_updated_at: fm.state_updated_at ? String(fm.state_updated_at) : null,
    ingested_at: fm.ingested_at ? String(fm.ingested_at) : null,
    enriched_at: fm.enriched_at ? String(fm.enriched_at) : null,
    source: hasExplicit ? "explicit" : "legacy",
  };

  if (explicit === "degraded_terminal") {
    return { ...base, enrichment_state: "degraded_terminal", pending_stages: [], terminal_reason: String(fm.terminal_reason || "unspecified") };
  }
  if (stages.length > 0 && DETERMINISTIC_DEAD.test(lastError)) {
    return { ...base, enrichment_state: "degraded_terminal", pending_stages: [], terminal_reason: "source_gone" };
  }
  if (stages.length > 0 && attempts >= MAX_ATTEMPTS) {
    return { ...base, enrichment_state: "degraded_terminal", pending_stages: [], terminal_reason: "attempts_exhausted" };
  }

  let state;
  if (hasExplicit) state = explicit;
  else if (opts.thin === true) state = "stub";
  else if (stages.length > 0 || String(fm.enrichment_status ?? "").trim() === "partial") state = "text_ready";
  else state = "enriched";

  if (state === "enriched" && stages.length > 0) state = "text_ready";
  if (state === "enriched" && opts.thin === true) state = "stub";
  return { ...base, enrichment_state: state };
}

export function enrichmentFields(next, now, prev = {}) {
  const state = next.enrichment_state;
  if (!STATES.includes(state)) throw new Error(`enrichment_state must be one of ${STATES.join(", ")}`);
  const stages = state === "enriched" || state === "degraded_terminal" ? [] : parseStages(next.pending_stages);
  const f = { enrichment_state: state, pending_stages: `[${stages.join(", ")}]` };
  if (state === "degraded_terminal") f.terminal_reason = next.terminal_reason || "unspecified";
  if (next.attempt_count) f.attempt_count = String(int(next.attempt_count));
  if (next.next_retry_at) f.next_retry_at = String(next.next_retry_at);
  if (next.last_error) f.last_error = String(next.last_error);
  f.state_updated_at = now;
  f.ingested_at = prev.ingested_at || next.ingested_at || now;
  if (state === "enriched") f.enriched_at = next.enriched_at || now;
  return f;
}
