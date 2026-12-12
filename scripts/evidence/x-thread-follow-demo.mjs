import { mkdirSync, mkdtempSync, copyFileSync, writeFileSync, readFileSync, readdirSync, rmSync } from "node:fs";
import { join, dirname, basename } from "node:path";
import { homedir } from "node:os";
import { spawnSync } from "node:child_process";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const repo = join(here, "..", "..");
const toolsDir = join(repo, "marketplace/plugins/obsidian-triage/tools");
const fixtures = join(here, "x-thread-follow-fixtures");
const realVault = process.env.REAL_VAULT || join(homedir(), "Documents", "luna");
const scratchRoot = process.env.SCRATCH_DIR || join(homedir(), "himmel_tmp", "x-thread-follow");
mkdirSync(scratchRoot, { recursive: true });
const work = mkdtempSync(join(scratchRoot, "demo-"));
const statusDir = join(work, "fx-status");
const threadDir = join(work, "fx-thread");
mkdirSync(statusDir);
mkdirSync(threadDir);
writeFileSync(join(work, "screener.py"), "import sys\nsys.exit(0)\n");
process.env.FXT_FIXTURE_DIR = statusDir;
process.env.FXT_THREAD_FIXTURE_DIR = threadDir;
process.env.FXT_SCREENER = join(work, "screener.py");

const basePath = join(toolsDir, ".fxtwitter-enrich.base.mjs");
const base = spawnSync("git", ["-C", repo, "show", "origin/main:marketplace/plugins/obsidian-triage/tools/fxtwitter-enrich.mjs"], { encoding: "utf-8", maxBuffer: 1 << 26 });
if (base.status !== 0) { console.error("cannot read base fxtwitter-enrich.mjs from origin/main"); process.exit(1); }
const fixtureExpr = '(process.env.FXT_FIXTURE_DIR ? join(process.env.FXT_FIXTURE_DIR, ((url.match(/(\\d+)$/) || [])[1] || "none") + ".json") : process.env.FXT_FIXTURE)';
const patched = base.stdout.replace(/process\.env\.FXT_FIXTURE(?![_A-Z])/g, fixtureExpr);
if (patched === base.stdout) { console.error("base patch did not apply; refusing to run against the live API"); process.exit(1); }
writeFileSync(basePath, patched);

for (const id of ["2120462021141434397", "2120298976419238016", "2058659843712696671"]) {
  copyFileSync(join(fixtures, `status-${id}.json`), join(statusDir, `${id}.json`));
  copyFileSync(join(fixtures, `thread-${id}.json`), join(threadDir, `${id}.json`));
}

const post = (id, handle, text, extra = {}) => ({ id: String(id), text, author: { screen_name: handle }, replies: 0, likes: 0, ...extra });
const putStatus = (t) => writeFileSync(join(statusDir, `${t.id}.json`), JSON.stringify({ code: 200, tweet: t }));

function findClip(sub, name) {
  const walk = (d) => readdirSync(d, { withFileTypes: true }).flatMap((e) => e.isDirectory() ? walk(join(d, e.name)) : e.name.includes(name) ? [join(d, e.name)] : []);
  return walk(join(realVault, "Clippings", sub))[0];
}
function scratchVault(label, realCopies) {
  const v = join(work, label);
  mkdirSync(join(v, "Clippings"), { recursive: true });
  for (const f of realCopies) copyFileSync(f, join(v, "Clippings", basename(f)));
  return v;
}
function stub(v, id, handle) {
  const p = join(v, "Clippings", `stub-${id}.md`);
  writeFileSync(p, `---\ntitle: "tweet from x.com/i/status/${id}"\nsource: https://x.com/${handle}/status/${id}\ntype: tweet\ntags: []\nclipped_via: telegram\n---\n\n# tweet from x.com/i/status/${id}\n\nhttps://x.com/${handle}/status/${id}\n\n## Source\n[x](x)\n`);
  return p;
}
const sections = (t) => t.split("\n").filter((l) => /^## |^tweet_is_reply|^tweet_reply_to|^follow_truncated|Already clipped|^\*\*@|^> /.test(l)).map((l) => `    ${l.slice(0, 90)}`).join("\n");

const before = await import(pathToFileURL(basePath).href);
const after = await import(pathToFileURL(join(toolsDir, "fxtwitter-enrich.mjs")).href);

async function run(title, label, copies, id, handle, extra) {
  console.log(`\n=== ${title}`);
  for (const [mode, mod] of [["BEFORE (origin/main)", before], ["AFTER (this branch)", after]]) {
    const v = scratchVault(`${label}-${mode.startsWith("B") ? "b" : "a"}`, copies);
    extra?.(v);
    const clip = stub(v, id, handle);
    const res = await mod.processClip(clip, v, false, { skipRateLimit: true });
    console.log(`  ${mode}: ${res.glyph === "v" ? "OK" : res.message}  requests=${res.requests ?? "n/a (not counted before)"}`);
    console.log(sections(readFileSync(clip, "utf-8")) || "    (no follow sections)");
  }
}

const parentClip = findClip("_evidence", "240463561");
const akshayClip = findClip("_done", "@akshay_pachaar – 2026-05-25T143758");
console.log(`Real clips copied (read-only source): ${[parentClip, akshayClip].map((p) => basename(p)).join(" | ")}`);

await run("reply clip (emilkowalski 2120462021141434397), parent guivilela is ALREADY a clip -> wikilink", "reply-clip", [parentClip], "2120462021141434397", "emilkowalski");
await run("reply clip, parent NOT in the vault -> ## In reply to copy, 0 extra walk requests", "reply-copy", [], "2120462021141434397", "emilkowalski");
await run("quote clip (DataChaz 2058659843712696671), quoted post is ALREADY a clip -> wikilink", "quote-clip", [akshayClip], "2058659843712696671", "DataChaz");

console.log("\n=== RED controls (synthetic fixtures; each must be cut, not crash)");
putStatus(post(500, "me", "deep reply", { replying_to: "u", replying_to_status: "499" }));
for (let i = 499; i >= 470; i--) putStatus(post(i, "u", `ancestor ${i}`, { replying_to: "u", replying_to_status: String(i - 1) }));
await run("RED cap: 30-deep reply chain -> 3 parents, follow_truncated, requests <= 6", "cap", [], "500", "me");
putStatus(post(600, "me", "a", { replying_to: "dan", replying_to_status: "601" }));
putStatus(post(601, "dan", "b", { replying_to: "me", replying_to_status: "600" }));
await run("RED cycle: 600 -> 601 -> 600 -> stops, the cyclic post appears once", "cycle", [], "600", "me");

console.log("\n=== ranked replies");
console.log("  none: the live probe showed /2/thread returns no non-author replies (6 statuses), so there is nothing to rank.");

rmSync(basePath, { force: true });
if (!process.env.KEEP_SCRATCH) rmSync(work, { recursive: true, force: true });
