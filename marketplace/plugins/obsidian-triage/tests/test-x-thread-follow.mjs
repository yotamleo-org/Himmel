import { test as check } from "node:test";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import assert from "node:assert/strict";
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync, existsSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";

const root = mkdtempSync(join(process.env.HIMMEL_TEST_TMP || tmpdir(), "x-follow-"));
process.on("exit", () => rmSync(root, { recursive: true, force: true }));
const statusDir = join(root, "status");
const threadDir = join(root, "thread");
mkdirSync(statusDir);
mkdirSync(threadDir);
const commentDir = join(root, "comments");
mkdirSync(commentDir);
writeFileSync(join(root, "screener.py"), "import sys\nsys.exit(0)\n");
process.env.FXT_FIXTURE_DIR = statusDir;
process.env.FXT_THREAD_FIXTURE_DIR = threadDir;
process.env.FXT_CONVERSATION_FIXTURE_DIR = commentDir;
process.env.FXT_SCREENER = join(root, "screener.py");

const { processClip, followClip, rethreadClip, renderThreadSection, extractThreadPosts, FOLLOW_MAX_REQUESTS, FOLLOW_MAX_PARENTS, QUOTE_MAX_BYTES, COMMENTS_MAX_OTHERS } =
  await import("../tools/fxtwitter-enrich.mjs");

const post = (id, handle, text, extra = {}) => ({
  id: String(id), text, author: { screen_name: handle }, replies: 0, likes: 0, ...extra,
});
const replyTo = (id, handle) => ({ screen_name: handle, status: String(id) });
const putStatus = (t) => writeFileSync(join(statusDir, `${t.id}.json`), JSON.stringify({ code: 200, tweet: t }));
const putThread = (id, thread) => writeFileSync(join(threadDir, `${id}.json`), JSON.stringify({ code: 200, thread }));

const putComments = (id, replies) => writeFileSync(join(commentDir, `${id}.json`), JSON.stringify({ code: 200, replies }));

let n = 0;
function newVault(existing = []) {
  const v = join(root, `vault${++n}`);
  mkdirSync(join(v, "Clippings"), { recursive: true });
  for (const [id, name] of existing) {
    writeFileSync(join(v, "Clippings", `${name}.md`), `---\ntitle: "${name}"\nsource: "https://x.com/someone/status/${id}"\n---\n\nbody\n`);
  }
  return v;
}
function stub(vault, id, handle = "me") {
  const p = join(vault, "Clippings", `clip-${id}.md`);
  writeFileSync(p, `---\ntitle: "tweet from x.com/i/status/${id}"\nsource: https://x.com/${handle}/status/${id}\ntype: tweet\ntags: []\nclipped_via: telegram\n---\n\n# tweet from x.com/i/status/${id}\n\nhttps://x.com/${handle}/status/${id}\n\n## Source\n[x](x)\n`);
  return p;
}
const enrich = (clip, vault) => {
  process.env.FXT_FIXTURE = join(statusDir, clip.match(/clip-(\d+)\.md$/)[1] + ".json");
  return processClip(clip, vault, false, { skipRateLimit: true });
};
const read = (p) => readFileSync(p, "utf-8");


await check("a reply keeps its parent from the thread answer in 2 requests", async () => {
  const v = newVault();
  putStatus(post(200, "me", "my answer", { replying_to: "alice", replying_to_status: "199" }));
  putThread(200, [post(199, "alice", "the question"), post(200, "me", "my answer", { replying_to: replyTo(199, "alice") })]);
  const clip = stub(v, 200);
  const res = await enrich(clip, v);
  assert.equal(res.glyph, "v", res.message);
  const t = read(clip);
  assert.match(t, /\n## In reply to\n<!-- fxtwitter parents -->\n\n\*\*@alice\*\* https:\/\/x\.com\/alice\/status\/199\n\n> the question/);
  assert.match(t, /^tweet_is_reply: true$/m);
  assert.match(t, /^tweet_reply_to: "?https:\/\/x\.com\/alice\/status\/199"?$/m);
  assert.doesNotMatch(t, /## Thread/);
  assert.equal(res.requests, 2);
});

await check("a deleted parent leaves a marker and the clip does not fail", async () => {
  const v = newVault();
  putStatus(post(210, "me", "reply to a gone post", { replying_to: "bob", replying_to_status: "209" }));
  const clip = stub(v, 210);
  const res = await enrich(clip, v);
  assert.equal(res.glyph, "v", res.message);
  assert.match(read(clip), /\*\*@bob\*\* https:\/\/x\.com\/bob\/status\/209\n\n_\(not available: fixture_err/);
});

await check("a passing fetch failure saves no marker, so a later follow fetches the parent", async () => {
  const v = newVault();
  putStatus(post(215, "me", "reply while the service is down", { replying_to: "bob", replying_to_status: "214" }));
  writeFileSync(join(statusDir, "214.json"), JSON.stringify({ code: 503 }));
  const clip = stub(v, 215);
  await enrich(clip, v);
  assert.doesNotMatch(read(clip), /## In reply to/);
  process.env.FXT_FIXTURE = join(statusDir, "215.json");
  const during = await followClip(clip, v, true, { skipRateLimit: true });
  assert.equal(during.kind, "fetch-failed", during.message);
  putStatus(post(214, "bob", "back again"));
  const later = await followClip(clip, v, true, { skipRateLimit: true });
  assert.equal(later.kind, "adds-text", later.message);
  assert.match(read(clip), /## In reply to[\s\S]*> back again/);
});

await check("a parent that is already a clip is a wikilink, not a copy", async () => {
  const v = newVault([["219", "Alice - the question"]]);
  putStatus(post(220, "me", "answer", { replying_to: "alice", replying_to_status: "219" }));
  putThread(220, [post(219, "alice", "SECRET-PARENT-TEXT"), post(220, "me", "answer")]);
  const clip = stub(v, 220);
  const res = await enrich(clip, v);
  const t = read(clip);
  assert.match(t, /Already clipped: \[\[Clippings\/Alice - the question\]\]/);
  assert.doesNotMatch(t, /SECRET-PARENT-TEXT/);
  assert.equal(res.requests, 2);
});

await check("a quote that is already a clip gets a wikilink", async () => {
  const v = newVault([["229", "Quoted clip"]]);
  putStatus(post(230, "me", "look at this", { quote: post(229, "carol", "quoted body", { url: "https://x.com/carol/status/229" }) }));
  const clip = stub(v, 230);
  const res = await enrich(clip, v);
  assert.equal(res.glyph, "v", res.message);
  assert.match(read(clip), /Already clipped: \[\[Clippings\/Quoted clip\]\]/);
  assert.doesNotMatch(read(clip), /quoted body/);
});

await check("a cycle stops and keeps the cyclic post once", async () => {
  const v = newVault();
  putStatus(post(240, "me", "a", { replying_to: "dan", replying_to_status: "241" }));
  putStatus(post(241, "dan", "b", { replying_to: "me", replying_to_status: "240" }));
  const clip = stub(v, 240);
  const res = await enrich(clip, v);
  assert.equal(res.glyph, "v", res.message);
  assert.equal((read(clip).match(/^> b$/gm) || []).length, 1);
  assert.ok(res.requests <= FOLLOW_MAX_REQUESTS);
});

await check("a long chain is cut at 3 parents and never passes 6 requests", async () => {
  const v = newVault();
  putStatus(post(300, "me", "deep reply", { replying_to: "u", replying_to_status: "299" }));
  for (let i = 299; i >= 280; i--) putStatus(post(i, "u", `ancestor ${i}`, { replying_to: "u", replying_to_status: String(i - 1) }));
  const clip = stub(v, 300);
  const res = await enrich(clip, v);
  assert.equal(res.glyph, "v", res.message);
  const t = read(clip);
  assert.equal((t.match(/^> ancestor /gm) || []).length, FOLLOW_MAX_PARENTS);
  assert.match(t, /^follow_truncated: true$/m);
  assert.ok(res.requests <= FOLLOW_MAX_REQUESTS, `requests ${res.requests}`);
});

await check("author links are followed at depth 1, other people's links are not", async () => {
  const v = newVault();
  const links = [310, 311, 312, 313, 314, 315, 316, 317].map((i) => `https://x.com/me/status/${i}`).join(" ");
  putStatus(post(309, "me", `own posts ${links} and https://x.com/eve/status/399`, { replies: 1 }));
  putThread(309, [post(309, "me", "x"), post(398, "eve", "see https://x.com/me/status/390 https://x.com/eve/status/399")]);
  for (let i = 310; i <= 317; i++) putStatus(post(i, "me", `earlier ${i}`));
  putStatus(post(390, "me", "NOT-FOLLOWED"));
  putStatus(post(399, "eve", "NOT-FOLLOWED-EITHER"));
  const clip = stub(v, 309);
  const res = await enrich(clip, v);
  assert.equal(res.glyph, "v", res.message);
  const t = read(clip);
  assert.match(t, /\n## Linked posts\n/);
  assert.match(t, /> earlier 310/);
  assert.doesNotMatch(t, /NOT-FOLLOWED/);
  assert.ok(res.requests <= FOLLOW_MAX_REQUESTS, `requests ${res.requests}`);
  assert.match(t, /^follow_truncated: true$/m);
});

await check("backfill dry run writes nothing and --apply fills In reply to once", async () => {
  const v = newVault();
  putStatus(post(400, "me", "answer", { replying_to: "alice", replying_to_status: "399" }));
  putThread(400, [post(399, "alice", "the question"), post(400, "me", "answer")]);
  const clip = join(v, "Clippings", "reply.md");
  writeFileSync(clip, `---\ntitle: "a reply"\nsource: "https://x.com/me/status/400"\nenriched_at: "2026-01-01"\n---\n\n# a reply\n\n## The Idea\n\nanswer\n\n## Source\n[x](x)\n`);
  const before = read(clip);
  const dry = await followClip(clip, v, false, { skipRateLimit: true });
  assert.equal(dry.kind, "adds-text");
  assert.equal(read(clip), before);
  const applied = await followClip(clip, v, true, { skipRateLimit: true });
  assert.equal(applied.kind, "adds-text", applied.message);
  assert.match(read(clip), /## In reply to[\s\S]*> the question[\s\S]*## Source/);
  const again = await followClip(clip, v, true, { skipRateLimit: true });
  assert.equal(again.kind, "no-new-text");
});

await check("backfill --follow finds an author link that only a thread post carries", async () => {
  const v = newVault();
  putStatus(post(410, "me", "start", { replies: 2 }));
  putThread(410, [post(410, "me", "start"), post(411, "me", "more at https://x.com/me/status/412")]);
  putStatus(post(412, "me", "THE-LINKED-POST"));
  const clip = join(v, "Clippings", "t.md");
  writeFileSync(clip, `---\ntitle: "t"\nsource: "https://x.com/me/status/410"\nenriched_at: "2026-01-01"\n---\n\n# t\n\n## The Idea\n\nstart\n\n## Source\n[x](x)\n`);
  const r = await followClip(clip, v, true, { skipRateLimit: true, links: true });
  assert.equal(r.kind, "adds-text", r.message);
  assert.match(read(clip), /## Linked posts[\s\S]*> THE-LINKED-POST/);
});

await check("a non-author post above the clipped post is a parent, not a reply with link", async () => {
  const t = extractThreadPosts([post(1, "alice", "see https://example.com/x"), post(2, "me", "mine")], "2", "me");
  assert.deepEqual(t.posts.map((p) => p.id), ["2"]);
});

await check("follow ignores nested links and foreign posts with budget left", async () => {
  const v = newVault();
  putStatus(post(420, "me", "https://x.com/me/status/421 https://x.com/eve/status/422", { replies: 1 }));
  putThread(420, [post(420, "me", "start"), post(424, "eve", "https://x.com/me/status/425")]);
  putStatus(post(421, "me", "earlier https://x.com/me/status/423"));
  const clip = stub(v, 420);
  const res = await enrich(clip, v);
  assert.match(read(clip), /> earlier/);
  assert.equal(res.requests, 3);
});

await check("existing clips count towards the forty-post limit", async () => {
  const ids = Array.from({ length: 41 }, (_, i) => String(i + 510));
  const v = newVault(ids.map((id) => [id, "existing " + id]));
  putStatus(post(509, "me", ids.map((id) => "https://x.com/me/status/" + id).join(" ")));
  const clip = stub(v, 509);
  await enrich(clip, v);
  assert.equal((read(clip).match(/Already clipped:/g) || []).length, 40);
  assert.match(read(clip), /^follow_truncated: true$/m);
});

await check("the byte limit includes non-ASCII text", async () => {
  const v = newVault();
  putStatus(post(560, "me", "https://x.com/me/status/561"));
  putStatus(post(561, "me", "雪".repeat(11000)));
  const clip = stub(v, 560);
  await enrich(clip, v);
  assert.doesNotMatch(read(clip), /雪/);
  assert.match(read(clip), /^follow_truncated: true$/m);
});

await check("backfill CLI previews parents and applies both sections once", async () => {
  const v = newVault();
  const clip = stub(v, 600);
  putStatus(post(600, "me", "https://x.com/me/status/602", { replying_to: "ada", replying_to_status: "601" }));
  putThread(600, [post(601, "ada", "which train?"), post(600, "me", "reply")]);
  putStatus(post(602, "me", "the express"));
  const cli = fileURLToPath(new URL("../tools/x-thread-backfill.mjs", import.meta.url));
  const run = (...args) => execFileSync(process.execPath, [cli, "--vault", v, ...args], { encoding: "utf8" });
  const before = read(clip);
  assert.match(run("--parents"), /adds-text=1/);
  assert.equal(read(clip), before);
  assert.match(run("--follow", "--apply"), /adds-text=1/);
  assert.match(read(clip), /## In reply to[\s\S]*which train\?[\s\S]*## Linked posts[\s\S]*the express/);
  assert.match(run("--follow", "--apply"), /no-new-text=1/);
});

const withScreener = async (code, fn) => {
  const file = join(root, `screener${++n}.py`);
  writeFileSync(file, code);
  const before = process.env.FXT_SCREENER;
  process.env.FXT_SCREENER = file;
  try { return await fn(); } finally { process.env.FXT_SCREENER = before; }
};

await check("backfill keeps a held linked post above the clip and saves the continuation", async () => {
  const v = newVault();
  const clip = stub(v, 700);
  const held = renderThreadSection([{ id: "699", handle: "eve", mine: false, text: "see https://example.com/x" }]);
  writeFileSync(clip, read(clip).replace("type: tweet\n", "type: tweet\nneeds_thread: true\n").replace("## Source", `${held}\n\n## Source`));
  putThread(700, [post(699, "eve", "see https://example.com/x"), post(700, "me", "the clipped post"), post(701, "me", "and the continuation")]);
  await rethreadClip(clip, v, true, { skipRateLimit: true });
  assert.match(read(clip), /> and the continuation/);
  assert.match(read(clip), /x\.com\/eve\/status\/699/);
});

await check("a flagged enrichment does not overwrite an edit saved during the screen", async () => {
  const v = newVault();
  putStatus(post(710, "me", "reply", { replying_to: "alice", replying_to_status: "709" }));
  putStatus(post(709, "alice", "question"));
  const clip = stub(v, 710);
  const res = await withScreener("import sys\nopen(sys.argv[-1], 'w').write('my own edit\\n')\nsys.exit(1)\n", () => enrich(clip, v));
  assert.equal(res.glyph, "x", res.message);
  assert.equal(read(clip), "my own edit\n");
});

await check("a flagged enrichment does not bring back a note moved during the screen", async () => {
  const v = newVault();
  putStatus(post(720, "me", "reply", { replying_to: "alice", replying_to_status: "719" }));
  putStatus(post(719, "alice", "question"));
  const clip = stub(v, 720);
  const res = await withScreener("import os, sys\nos.rename(sys.argv[-1], sys.argv[-1] + '.moved')\nsys.exit(1)\n", () => enrich(clip, v));
  assert.equal(res.glyph, "x", res.message);
  assert.equal(existsSync(clip), false);
});

await check("follow and then the normal run keep one copy of each section", async () => {
  const v = newVault();
  putStatus(post(730, "me", "https://x.com/me/status/732", { replying_to: "ada", replying_to_status: "731" }));
  putStatus(post(731, "ada", "which train?"));
  putStatus(post(732, "me", "the express"));
  const clip = stub(v, 730);
  await followClip(clip, v, true, { skipRateLimit: true });
  await enrich(clip, v);
  assert.equal((read(clip).match(/^## In reply to$/gm) || []).length, 1);
  assert.equal((read(clip).match(/^## Linked posts$/gm) || []).length, 1);
});

await check("an unusual line break in a parent stays quoted", async () => {
  const v = newVault();
  putStatus(post(740, "me", "reply", { replies: 1, replying_to: "ada", replying_to_status: "739" }));
  putThread(740, [post(739, "ada", "question\u2028## Source"), post(740, "me", "reply"), post(741, "me", "the continuation")]);
  const clip = stub(v, 740);
  const res = await enrich(clip, v);
  assert.equal(res.glyph, "v", res.message);
  assert.match(read(clip), /^> question\n> ## Source$/m);
  assert.match(read(clip), /> the continuation/);
  assert.doesNotMatch(read(clip), /\u2028/);
});

await check("a quoted thread is saved whole, and so is the thread quoted inside it", async () => {
  const v = newVault();
  const deepest = post(803, "eve", "THIRD-LEVEL");
  const inner = post(802, "dan", "inner one", { quote: deepest });
  putStatus(post(800, "me", "look", { quote: post(801, "carol", "outer one") }));
  putThread(801, [post(801, "carol", "outer one"), post(811, "carol", "outer two\n## Source", { quote: inner })]);
  putThread(802, [inner, post(812, "dan", "inner two")]);
  const clip = stub(v, 800);
  const res = await enrich(clip, v);
  assert.equal(res.glyph, "v", res.message);
  const t = read(clip);
  assert.match(t, /### Quoted tweet \(@carol\)[\s\S]*> outer one[\s\S]*> outer two\n> ## Source[\s\S]*### Quoted inside the quote \(@dan\)[\s\S]*> inner one[\s\S]*> inner two/);
  assert.match(t, /_\(stopped here: there is one more quoted post by @eve, not saved: https:\/\/x\.com\/eve\/status\/803\)_/);
  assert.doesNotMatch(t, /THIRD-LEVEL/);
});

await check("a quoted article is saved with its text, not only its title", async () => {
  const v = newVault();
  const article = { title: "How it works", preview_text: "short", content: { blocks: [{ type: "unstyled", text: "THE-FULL-ARTICLE", inlineStyleRanges: [], entityRanges: [] }], entityMap: [] } };
  putStatus(post(820, "me", "read this", { quote: post(821, "carol", "", { article: { title: "How it works", preview_text: "short" } }) }));
  putThread(821, [post(821, "carol", "", { article })]);
  const clip = stub(v, 820);
  await enrich(clip, v);
  assert.match(read(clip), /> \*\*How it works\*\*\n>\n> THE-FULL-ARTICLE/);
});

await check("a post quoted further down in the author's thread is saved too", async () => {
  const v = newVault();
  putStatus(post(830, "me", "start", { replies: 1 }));
  putThread(830, [post(830, "me", "start"), post(831, "me", "and this", { quote: post(832, "carol", "QUOTED-LATER") })]);
  putThread(832, [post(832, "carol", "QUOTED-LATER")]);
  const clip = stub(v, 830);
  await enrich(clip, v);
  assert.match(read(clip), /### Quoted tweet \(@carol\)\n\n> QUOTED-LATER/);
});

await check("a quoted thread that cannot be read keeps its post and says so", async () => {
  const v = newVault();
  putStatus(post(840, "me", "look", { quote: post(841, "carol", "only this") }));
  const clip = stub(v, 840);
  const res = await enrich(clip, v);
  assert.equal(res.glyph, "v", res.message);
  assert.match(read(clip), /> only this\n\n_\(only this post: its thread could not be read: /);
});

await check("a very long quote is cut with a word, and the next quote still has room", async () => {
  const v = newVault();
  putStatus(post(850, "me", "start", { replies: 1, quote: post(851, "carol", "long") }));
  putThread(850, [post(850, "me", "start"), post(852, "me", "more", { quote: post(853, "dan", "STILL-HERE") })]);
  putThread(851, [post(851, "carol", "x".repeat(QUOTE_MAX_BYTES + 10))]);
  putThread(853, [post(853, "dan", "STILL-HERE")]);
  const clip = stub(v, 850);
  await enrich(clip, v);
  assert.match(read(clip), /_\(cut here: the limit for quoted text is reached\)_[\s\S]*> STILL-HERE/);
});

await check("the author's comments follow what they answer, the best of others come by likes", async () => {
  const v = newVault();
  putStatus(post(860, "me", "my post", { replies: 40 }));
  putThread(860, [post(860, "me", "my post"), post(861, "me", "the thread goes on")]);
  putComments(860, [
    post(861, "me", "the thread goes on", { replying_to: replyTo(860, "me") }),
    post(862, "ann", "where is the code?\n## Source", { replying_to: replyTo(860, "me"), likes: 1 }),
    post(863, "me", "@ann here: https://example.com/code", { replying_to: replyTo(862, "ann") }),
    post(864, "bob", "@me", { replying_to: replyTo(860, "me"), likes: 99 }),
    ...Array.from({ length: 20 }, (_, i) => post(870 + i, "fan", `comment ${i}`, { replying_to: replyTo(860, "me"), likes: i })),
  ]);
  const clip = stub(v, 860);
  const res = await enrich(clip, v);
  assert.equal(res.glyph, "v", res.message);
  const t = read(clip);
  assert.match(t, /## Author's comments\n<!-- fxtwitter comments -->\n\n\*\*@ann\*\* https:\/\/x\.com\/ann\/status\/862\n\n> where is the code\?\n> ## Source\n\n\*\*@me\*\* \(author\) https:\/\/x\.com\/me\/status\/863\n\n> @ann here: https:\/\/example\.com\/code/);
  assert.match(t, /## Best comments\n<!-- fxtwitter comments -->\n\n\*\*@fan\*\* https:\/\/x\.com\/fan\/status\/889\n\n> comment 19\n/);
  assert.equal((t.match(/^\*\*@fan\*\*/gm) || []).length, COMMENTS_MAX_OTHERS);
  assert.equal((t.match(/the thread goes on/g) || []).length, 1);
  assert.match(t, /_\(17 of 40 comments stand here; the others were not saved\)_/);
});

await check("comments that cannot be read are named and the clip does not fail", async () => {
  const v = newVault();
  putStatus(post(900, "me", "my post", { replies: 7 }));
  putThread(900, [post(900, "me", "my post")]);
  writeFileSync(join(commentDir, "900.json"), JSON.stringify({ code: 500 }));
  const clip = stub(v, 900);
  const res = await enrich(clip, v);
  assert.equal(res.glyph, "v", res.message);
  assert.match(read(clip), /_\(7 comments stand below this post; they could not be read: api_500\)_/);
});

await check("a foreign comment that the screen flags marks the clip", async () => {
  const v = newVault();
  putStatus(post(910, "me", "my post", { replies: 1 }));
  putThread(910, [post(910, "me", "my post")]);
  putComments(910, [post(911, "eve", "BAD-COMMENT", { replying_to: replyTo(910, "me") })]);
  const clip = stub(v, 910);
  await withScreener("import sys\nbad = 'BAD-COMMENT' in open(sys.argv[-1]).read()\nprint('override' if bad else '')\nsys.exit(1 if bad else 0)\n", () => enrich(clip, v));
  assert.match(read(clip), /^harvest_flag: "?injection-suspect"?$/m);
});
