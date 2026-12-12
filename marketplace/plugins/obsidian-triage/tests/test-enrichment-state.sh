#!/usr/bin/env bash
# Promise: a clip reports the right enrichment_state from legacy flags or explicit fields, and the overlay shows notes newer than the watermark.
# Tests for enrichment-state.mjs: every legacy-flag mapping, explicit-state precedence, terminal rules, writer fields, watermark overlay.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d "${TMPDIR:?}/enrichment-state.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
export LIBDIR="$here/../tools/lib"

cat > "$tmp/t.mjs" <<'JS'
import { pathToFileURL } from "node:url";
import { mkdirSync, writeFileSync, utimesSync } from "node:fs";
import { join } from "node:path";
const E = await import(pathToFileURL(process.env.LIBDIR + "/enrichment-state.mjs"));
const L = await import(pathToFileURL(process.env.LIBDIR + "/clip-lookup.mjs"));
let bad = 0;
const eq = (name, got, want) => {
  const g = JSON.stringify(got), w = JSON.stringify(want);
  if (g !== w) { console.error(`FAIL ${name}: got ${g} want ${w}`); bad++; } else console.log(`ok ${name}`);
};
const d = (fm, o) => E.deriveEnrichmentState(fm, o);

eq("needs_thread -> text_ready+thread", [d({ needs_thread: "true" }).enrichment_state, d({ needs_thread: "true" }).pending_stages], ["text_ready", ["thread"]]);
eq("x_media_pending -> media", d({ x_media_pending: "true" }).pending_stages, ["media"]);
eq("ig_media_pending -> media", d({ ig_media_pending: "true" }).pending_stages, ["media"]);
eq("evidence_pending -> evidence", d({ evidence_pending: "true" }).pending_stages, ["evidence"]);
eq("slides marker only via opt", [d({}, { slidesPendingDigest: true }).pending_stages, d({}).pending_stages], [["visual_digest"], []]);
eq("flag false is not pending", d({ needs_thread: "false", x_media_pending: "false" }).pending_stages, []);
eq("enrichment_status partial -> text_ready", d({ enrichment_status: "partial" }).enrichment_state, "text_ready");
eq("no flags, rich body -> enriched", d({}, { thin: false }).enrichment_state, "enriched");
eq("thin body -> stub", d({}, { thin: true }).enrichment_state, "stub");
eq("thin body with flags -> stub", d({ needs_thread: "true" }, { thin: true }).enrichment_state, "stub");
eq("thread_not_captured stays retry", d({ needs_thread: "true", last_error: "thread_not_captured", attempt_count: "2" }).enrichment_state, "text_ready");
eq("5 attempts -> terminal", [d({ needs_thread: "true", attempt_count: "5" }).enrichment_state, d({ needs_thread: "true", attempt_count: "5" }).terminal_reason], ["degraded_terminal", "attempts_exhausted"]);
eq("http_404 -> terminal source_gone", [d({ x_media_pending: "true", last_error: "http_404" }).enrichment_state, d({ x_media_pending: "true", last_error: "http_404" }).terminal_reason], ["degraded_terminal", "source_gone"]);
eq("terminal has no pending stages", d({ needs_thread: "true", attempt_count: "9" }).pending_stages, []);
eq("explicit state wins", d({ enrichment_state: "text_ready" }, { thin: false }).enrichment_state, "text_ready");
eq("explicit terminal keeps reason", [d({ enrichment_state: "degraded_terminal", terminal_reason: "deleted" }).terminal_reason], ["deleted"]);
eq("explicit enriched with pending is not enriched", d({ enrichment_state: "enriched", pending_stages: "[thread]" }).enrichment_state, "text_ready");
eq("unknown stages preserved", d({ enrichment_state: "text_ready", pending_stages: "[thread, quantum_digest]" }).pending_stages, ["thread", "quantum_digest"]);
eq("legacy + explicit stages merge", d({ pending_stages: "[transcript]", needs_thread: "true" }).pending_stages, ["transcript", "thread"]);
eq("bogus explicit ignored", d({ enrichment_state: "weird" }, { thin: true }).enrichment_state, "stub");

const f = E.enrichmentFields({ enrichment_state: "text_ready", pending_stages: ["thread"], attempt_count: 1, last_error: "x" }, "2026-12-12T10:00:00Z", { ingested_at: "2026-12-01T00:00:00Z" });
eq("writer fields", f, { enrichment_state: "text_ready", pending_stages: "[thread]", attempt_count: "1", last_error: "x", state_updated_at: "2026-12-12T10:00:00Z", ingested_at: "2026-12-01T00:00:00Z" });
const g = E.enrichmentFields({ enrichment_state: "enriched", pending_stages: ["thread"] }, "2026-12-12T10:00:00Z");
eq("enriched clears stages, stamps enriched_at", [g.pending_stages, g.enriched_at, g.ingested_at], ["[]", "2026-12-12T10:00:00Z", "2026-12-12T10:00:00Z"]);
let threw = false; try { E.enrichmentFields({ enrichment_state: "nope" }, "t"); } catch { threw = true; }
eq("writer rejects unknown state", threw, true);

const root = process.env.TMPV;
mkdirSync(join(root, ".obsidian"), { recursive: true });
mkdirSync(join(root, "Clippings"), { recursive: true });
const note = (name, fm, body, mtimeSec) => {
  const p = join(root, "Clippings", name);
  writeFileSync(p, `---\ntitle: "${name}"\nsource: "https://example.com/${name}"\n${fm}---\n${body}\n`);
  utimesSync(p, mtimeSec, mtimeSec);
};
const now = Math.floor(Date.now() / 1000);
note("old.md", "", "## Summary\nfine old text here", now - 3600);
note("fresh-stub.md", "", "## Summary\n", now);
note("fresh-rich.md", "needs_thread: true\n", "## Summary\nA real captured paragraph about widgets.", now);
const wm = new Date((now - 60) * 1000).toISOString();
const r = L.scanNewerThanWatermark(root, { watermarkTs: wm });
eq("overlay returns only newer notes", r.hits.map((h) => h.path.split("/").pop()).sort(), ["fresh-rich.md", "fresh-stub.md"]);
eq("overlay labels stub honestly", r.hits.find((h) => h.path.endsWith("fresh-stub.md")).enrichment_state, "stub");
eq("overlay labels text_ready", r.hits.find((h) => h.path.endsWith("fresh-rich.md")).enrichment_state, "text_ready");
eq("overlay term filter", L.scanNewerThanWatermark(root, { watermarkTs: wm, terms: ["widgets"] }).hits.length, 1);
eq("overlay bounded", L.scanNewerThanWatermark(root, { watermarkTs: wm, maxFiles: 1 }).truncated, true);
const hit = L.findHarvestedClipForUrl(root, "https://example.com/fresh-stub.md");
eq("url lookup carries state", [hit.enrichment_state, hit.enriched], ["stub", false]);

const sd = join(root, "state");
const env = { LUNA_STATE_DIR: sd };
eq("watermark absent -> null", E.readWatermark(env), null);
eq("enqueue ok", E.enqueueDirtyPath("/v/a.md", env), true);
eq("enqueue rejects newline", E.enqueueDirtyPath("/v/a\nb.md", env), false);
writeFileSync(join(sd, "qmd-luna-watermark.json"), JSON.stringify({ schema: 1, watermark_ts: wm }));
eq("watermark read", E.readWatermark(env).watermark_ts, wm);
process.exit(bad ? 1 : 0);
JS

TMPV="$tmp/vault" node "$tmp/t.mjs" || exit 1
echo "ALL PASS"
