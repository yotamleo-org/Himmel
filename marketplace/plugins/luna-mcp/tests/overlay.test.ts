// # Promise: qmd_search finds a clip newer than the index watermark and reports its enrichment_state, without duplicating QMD hits.
import assert from "node:assert/strict";
import { writeFile } from "node:fs/promises";
import { join } from "node:path";
import { describe, it } from "node:test";
import { clipStateOf } from "../src/enrichment.js";
import { makeWorld, put, qmdHit, scratch } from "./helpers.js";

const clip = (extra: string, body: string): string => `---\ntitle: "Fresh clip"\nsource: "https://example.com/a"\n${extra}---\n${body}\n`;
const RICH = "## Summary\nA captured paragraph about overlaywidgets that is long enough to count as real text.";

async function withState(t: Parameters<typeof scratch>[0], watermarkTs: string | null): Promise<void> {
  const dir = await scratch(t);
  if (watermarkTs !== null) await writeFile(join(dir, "qmd-luna-watermark.json"), JSON.stringify({ schema: 1, watermark_ts: watermarkTs }));
  const prev = process.env["LUNA_STATE_DIR"];
  process.env["LUNA_STATE_DIR"] = dir;
  t.after(() => {
    if (prev === undefined) delete process.env["LUNA_STATE_DIR"];
    else process.env["LUNA_STATE_DIR"] = prev;
  });
}

describe("clipStateOf", () => {
  it("maps the legacy flags and the explicit state", () => {
    assert.deepEqual(clipStateOf(clip("needs_thread: true\n", RICH)), { enrichment_state: "text_ready", pending_stages: ["thread"] });
    assert.deepEqual(clipStateOf(clip("x_media_pending: true\n", RICH)).pending_stages, ["media"]);
    assert.equal(clipStateOf(clip("", RICH)).enrichment_state, "enriched");
    assert.equal(clipStateOf(clip("", "## Summary\n")).enrichment_state, "stub");
    assert.equal(clipStateOf(clip("enrichment_state: text_ready\npending_stages: [thread, odd_stage]\n", RICH)).pending_stages.join(), "thread,odd_stage");
    assert.equal(clipStateOf(clip("needs_thread: true\nattempt_count: 5\n", RICH)).enrichment_state, "degraded_terminal");
    assert.equal(clipStateOf(clip("enrichment_state: enriched\nneeds_thread: true\n", RICH)).enrichment_state, "text_ready");
  });

  it("reads a block-style pending_stages list", () => {
    const state = clipStateOf(clip("pending_stages:\n  - media\n  - thread\ntitle2: x\n", RICH));
    assert.deepEqual(state, { enrichment_state: "text_ready", pending_stages: ["media", "thread"] });
    assert.deepEqual(clipStateOf(clip("pending_stages:\n- media\n", RICH)).pending_stages, ["media"]);
  });
});

describe("qmd_search watermark overlay", () => {
  it("surfaces a clip newer than the watermark that QMD has not indexed, labelled with its state", async (t) => {
    const world = await makeWorld(t);
    const { token } = await world.mint();
    await withState(t, new Date(Date.now() - 3_600_000).toISOString());
    await put(world.fx.roots.get("luna") as string, "Clippings/fresh-stub.md", clip("", "## Summary\n"));
    await put(world.fx.roots.get("luna") as string, "Clippings/fresh-rich.md", clip("needs_thread: true\n", RICH));
    world.qmd.reply([]);
    const res = await world.ops("qmd_search", { searches: [{ type: "lex", query: "overlaywidgets" }], collections: ["luna"] }, token);
    assert.equal(res.status, 200);
    const hits = res.body.result.hits;
    assert.equal(hits.length, 1);
    assert.equal(hits[0].path, "Clippings/fresh-rich.md");
    assert.equal(hits[0].source, "overlay");
    assert.equal(hits[0].enrichment_state, "text_ready");
    assert.deepEqual(hits[0].pending_stages, ["thread"]);
  });

  it("does not return a note older than the watermark, and never double-lists a QMD hit", async (t) => {
    const world = await makeWorld(t);
    const { token } = await world.mint();
    await withState(t, new Date(Date.now() + 3_600_000).toISOString());
    await put(world.fx.roots.get("luna") as string, "Clippings/old.md", clip("", RICH));
    world.qmd.reply([qmdHit("luna", "Clippings/old.md")]);
    const res = await world.ops("qmd_search", { searches: [{ type: "lex", query: "overlaywidgets" }], collections: ["luna"] }, token);
    const hits = res.body.result.hits;
    assert.equal(hits.length, 1);
    assert.equal(hits[0].source, undefined);
    assert.equal(hits[0].enrichment_state, "enriched");
  });

  it("keeps the merged list within the requested limit, overlay first", async (t) => {
    const world = await makeWorld(t);
    const { token } = await world.mint();
    await withState(t, new Date(Date.now() - 3_600_000).toISOString());
    const luna = world.fx.roots.get("luna") as string;
    await put(luna, "Clippings/o1.md", clip("", RICH));
    await put(luna, "Clippings/o2.md", clip("", RICH));
    world.qmd.reply([qmdHit("luna", "docs/guide.md"), qmdHit("luna", "docs/deep/nested.md")]);
    const res = await world.ops("qmd_search", { searches: [{ type: "lex", query: "overlaywidgets" }], collections: ["luna"], limit: 2 }, token);
    const hits = res.body.result.hits;
    assert.equal(hits.length, 2);
    assert.deepEqual(hits.map((h: { source?: string }) => h.source), ["overlay", "overlay"]);
  });

  it("does not relabel a lower-ranked QMD hit that QMD returned beyond the limit", async (t) => {
    const world = await makeWorld(t);
    const { token } = await world.mint();
    await withState(t, new Date(Date.now() - 3_600_000).toISOString());
    const luna = world.fx.roots.get("luna") as string;
    await put(luna, "Clippings/indexed.md", clip("", RICH));
    world.qmd.reply([qmdHit("luna", "docs/guide.md"), qmdHit("luna", "Clippings/indexed.md")]);
    const res = await world.ops("qmd_search", { searches: [{ type: "lex", query: "overlaywidgets" }], collections: ["luna"], limit: 1 }, token);
    assert.deepEqual(res.body.result.hits.map((h: { path: string; source?: string }) => [h.path, h.source]), [["docs/guide.md", undefined]]);
  });

  it("falls back to the last 24 hours when no watermark file exists", async (t) => {
    const world = await makeWorld(t);
    const { token } = await world.mint();
    await withState(t, null);
    await put(world.fx.roots.get("luna") as string, "Clippings/new.md", clip("", RICH));
    await put(world.fx.roots.get("luna") as string, "Clippings/ancient.md", clip("", RICH), Date.now() - 3 * 86_400_000);
    world.qmd.reply([]);
    const res = await world.ops("qmd_search", { searches: [{ type: "lex", query: "overlaywidgets" }], collections: ["luna"] }, token);
    assert.deepEqual(res.body.result.hits.map((h: { path: string }) => h.path), ["Clippings/new.md"]);
  });
});
