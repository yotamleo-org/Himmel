/**
 * clip-queue.mjs: what every clip writer does after it changed a note. It
 * stamps the enrichment state fields (enrichment-state.mjs holds the contract)
 * and queues the note for the Tier-1 fast index. Never throws: a failed stamp
 * or enqueue must not fail the write that already happened.
 *
 * Stamping rules:
 *   - thread/media/evidence stages follow the legacy flags, so a cleared flag
 *     clears its stage; other stages are left to their owners.
 *   - a note nothing has processed yet is never "enriched".
 *   - enriched_at is never written here: the enrichers read it as "skip me".
 *   - retry fields already on the note stay as their writer put them.
 *   - a note that is not valid UTF-8 is queued but not rewritten.
 *   - editors take no lock: a save that lands between the last compare and the
 *     rename is lost.
 */
import { closeSync, fchmodSync, openSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { isThinClipBody } from "./clip-lookup.mjs";
import { deriveEnrichmentState, enqueueDirtyPath, enrichmentFields, legacyStages } from "./enrichment-state.mjs";
import { fmList, fmScalar, frontmatterBounds, stripCR } from "./frontmatter.mjs";

const FLAG_STAGES = ["thread", "media", "evidence"];
const PROCESSED_MARKERS = ["harvested_at", "enriched_at", "media_enriched_at"];

function upsert(lines, key, value, eol) {
  const close = frontmatterBounds(lines).close;
  let i = 1;
  while (i < close && !lines[i].startsWith(`${key}:`)) i++;
  if (i === close) {
    if (value !== null) lines.splice(close, 0, `${key}: ${value}${eol}`);
    return;
  }
  let end = i + 1;
  for (let j = end; j < close && /^(?:\s|$|- |#)/.test(lines[j]); j++) {
    if (!/^\s*(?:#|$)/.test(lines[j])) end = j + 1;
  }
  lines.splice(i, end - i, ...(value === null ? [] : [`${key}: ${value}${eol}`]));
}

/** `text` with its state fields brought up to date; unchanged when they already are. */
export function stampState(text, now) {
  const lines = text.split("\n");
  const b = frontmatterBounds(lines);
  if (!b) return text;
  const fm = {};
  for (let i = 1; i < b.close; i++) {
    const m = stripCR(lines[i]).match(/^([A-Za-z_][\w-]*):/);
    if (m) fm[m[1]] = fmScalar(lines, b.close, m[1]);
  }
  const listed = lines.slice(0, b.close).filter((l) => !/^\s*#/.test(l));
  const had = fmList(listed, listed.length, "pending_stages");
  const stages = had.filter((s) => !FLAG_STAGES.includes(s));
  for (const s of legacyStages(fm)) if (!stages.includes(s)) stages.push(s);

  const next = { ...fm, pending_stages: stages };
  if (next.enrichment_state !== "degraded_terminal") delete next.enrichment_state;
  const body = lines.slice(b.close + 1).join("\n");
  const derived = deriveEnrichmentState(next, { thin: isThinClipBody(body, fm.type, fm.source) });
  if (derived.enrichment_state === "enriched" && !PROCESSED_MARKERS.some((k) => fm[k])) {
    derived.enrichment_state = "text_ready";
  }

  const fields = enrichmentFields(derived, now, fm);
  if (fm.enrichment_state === fields.enrichment_state && `[${had.join(", ")}]` === fields.pending_stages && fm.ingested_at) {
    return text;
  }
  const eol = lines[0].endsWith("\r") ? "\r" : "";
  for (const k of ["enrichment_state", "pending_stages", "state_updated_at", "ingested_at"]) {
    upsert(lines, k, fields[k], eol);
  }
  upsert(lines, "terminal_reason", fields.terminal_reason ?? null, eol);
  return lines.join("\n");
}

/** Put `out` in place of `path`, unless the note no longer holds `raw`. */
export function replaceIfUnchanged(path, raw, out) {
  const tmp = `${path}.state-tmp-${process.pid}`;
  const fd = openSync(tmp, "wx", 0o600);
  try {
    writeFileSync(fd, out, "utf8");
    fchmodSync(fd, statSync(path).mode & 0o7777);
    if (!readFileSync(path).equals(raw)) return false;
    renameSync(tmp, path);
    return true;
  } finally {
    closeSync(fd);
    rmSync(tmp, { force: true });
  }
}

export function queueClipNote(notePath, { env = process.env, stamp = true } = {}) {
  const path = resolve(notePath);
  if (stamp) {
    try {
      const raw = readFileSync(path);
      const text = raw.toString("utf8");
      const out = Buffer.from(text, "utf8").equals(raw) ? stampState(text, new Date().toISOString().replace(/\.\d+Z$/, "Z")) : text;
      if (out !== text && !replaceIfUnchanged(path, raw, out)) {
        process.stderr.write(`clip-queue: WARN state not stamped on ${path}: the note changed meanwhile\n`);
      }
    } catch (e) {
      process.stderr.write(`clip-queue: WARN state not stamped on ${path}: ${e.code || e.message}\n`);
    }
  }
  if (!enqueueDirtyPath(path, env)) {
    process.stderr.write(`clip-queue: WARN not queued for the fast index: ${path}\n`);
  }
}

function read(path) {
  try { return readFileSync(path, "utf8"); } catch { return null; }
}

/** Run a writer on one note; stamp and queue it only if its content changed. */
export async function trackClipWrite(notePath, write, { dryRun = false } = {}) {
  if (dryRun) return write();
  const before = read(notePath);
  try {
    return await write();
  } finally {
    const after = read(notePath);
    if (after !== null && after !== before) queueClipNote(notePath);
  }
}
