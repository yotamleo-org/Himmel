// test-x-thread-backfill.mjs: a checked post with no author continuation leaves
// the thread queue; a check that proves nothing does not.
// Run: node test-x-thread-backfill.mjs (needs no network).
import assert from "node:assert";
import { spawnSync } from "node:child_process";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { renderThreadSection } from "./fxtwitter-enrich.mjs";

const TOOL = join(dirname(fileURLToPath(import.meta.url)), "x-thread-backfill.mjs");
const root = mkdtempSync(join(tmpdir(), "x-thread-backfill-"));
const URL_81 = ["https:", "", "x.com", "solo", "status", "81"].join("/");
const LINK = ["https:", "", "example.com", "code"].join("/");

const clipText = (extra, held = "") => `---
source: ${URL_81}
processed: true
needs_thread: true
${extra}---
## The Idea
only post

${held}
## Source
${URL_81}
`;
const post = (id, who, text) => ({ id, author: { screen_name: who }, text });
const alone = { code: 200, thread: [post("81", "solo", "only post")] };

function run(name, { extra = "", answer = alone, scrapling = null, apply = true, held = "" }) {
  const vault = join(root, name);
  mkdirSync(join(vault, "Clippings"), { recursive: true });
  const clip = join(vault, "Clippings", "a.md");
  writeFileSync(clip, clipText(extra, held));
  const fixture = join(vault, "thread.json");
  writeFileSync(fixture, JSON.stringify(answer));
  const env = { ...process.env, FXT_THREAD_FIXTURE: fixture, LUNA_STATE_DIR: join(vault, "state") };
  delete env.FXT_FIXTURE;
  delete env.FXT_THREAD_FIXTURE_DIR;
  delete env.FXT_SCRAPLING_FIXTURE;
  if (scrapling) {
    env.FXT_SCRAPLING_FIXTURE = join(vault, "scrapling.json");
    writeFileSync(env.FXT_SCRAPLING_FIXTURE, JSON.stringify(scrapling));
  }
  const r = spawnSync(process.execPath, [TOOL, "--vault", vault, ...(apply ? ["--apply"] : [])], { env, encoding: "utf-8" });
  assert.strictEqual(r.status, 0, `${name}: exit ${r.status}: ${r.stderr}`);
  return { text: readFileSync(clip, "utf-8"), out: r.stdout };
}

let pass = 0;
const test = (name, fn) => { fn(); pass++; console.log(`ok - ${name}`); };

try {
  test("a dry run writes nothing", () => {
    const { text, out } = run("dry", { apply: false });
    assert.strictEqual(text, clipText(""));
    assert.match(out, /^thread flags to clear: 1$/m);
  });
  const down = { code: 500 };
  for (const [name, opts] of [
    ["a failed fetch", { answer: down, scrapling: { status: "error" } }],
    ["a Scrapling-only page", { answer: down, scrapling: { status: "ok", posts: [post("81", "solo", "only post")] } }],
    ["an answer without the clipped post", { answer: { code: 200, thread: [post("82", "bob", "other")] } }],
  ]) {
    test(`${name} keeps needs_thread`, () => {
      const { text } = run(name.replace(/\W+/g, "-"), opts);
      assert.strictEqual(text, clipText(""));
    });
  }
  test("a single post clears needs_thread and leaves the body alone", () => {
    const { text, out } = run("single", {});
    assert.ok(!/^needs_thread:/m.test(text), text);
    assert.strictEqual(text.split("\n---\n")[1], clipText("").split("\n---\n")[1]);
    assert.match(out, /^thread flags cleared: 1$/m);
  });
  test("the thread stage, the retry stamp and the partial status go with it", () => {
    const { text } = run("stamped", { extra: "x_media_pending: true\npending_stages: [thread, media]\nenrichment_status: partial\nlast_error: thread_not_captured\n" });
    assert.ok(!/^needs_thread:|^last_error:/m.test(text), text);
    assert.match(text, /^pending_stages: \[media\]$/m);
    assert.match(text, /^enrichment_status: ok$/m);
  });
  test("a stranger's link reply is kept and is not a continuation", () => {
    const answer = { code: 200, thread: [...alone.thread, post("82", "bob", `code: ${LINK}`)] };
    const { text } = run("stranger", { answer });
    assert.ok(text.includes(LINK) && !/^needs_thread:/m.test(text), text);
  });
  test("a clip holding a fuller thread than the answer is cleared too", () => {
    const held = renderThreadSection([{ id: "81", handle: "solo", mine: true, text: "only post" }, { id: "83", handle: "solo", mine: true, text: "the continuation" }]);
    const { text } = run("fuller", { answer: { code: 200, thread: [...alone.thread, post("82", "bob", `code: ${LINK}`)] }, held });
    assert.ok(!/^needs_thread:/m.test(text) && text.includes("the continuation") && !text.includes(LINK), text);
  });
  const queueRun = (name, clips, { answer = alone, scrapling = { status: "error" }, extra = [] } = {}) => {
    const vault = join(root, name);
    mkdirSync(join(vault, "Clippings"), { recursive: true });
    for (const [file, fm] of Object.entries(clips)) {
      writeFileSync(join(vault, "Clippings", `${file}.md`), clipText(fm));
    }
    writeFileSync(join(vault, "thread.json"), JSON.stringify(answer));
    writeFileSync(join(vault, "scrapling.json"), JSON.stringify(scrapling));
    const env = { ...process.env, FXT_THREAD_FIXTURE: join(vault, "thread.json"), FXT_SCRAPLING_FIXTURE: join(vault, "scrapling.json"), LUNA_STATE_DIR: join(vault, "state") };
    delete env.FXT_FIXTURE;
    delete env.FXT_THREAD_FIXTURE_DIR;
    const sweep = () => spawnSync(process.execPath, [TOOL, "--vault", vault, "--apply", "--needs-thread", ...extra], { env, encoding: "utf-8" });
    const read = (file) => readFileSync(join(vault, "Clippings", `${file}.md`), "utf-8");
    return { sweep, read };
  };

  test("--needs-thread takes only flagged clips, the oldest first, within the limit", () => {
    const q = queueRun("order", { a: "date_clipped: 2026-11-01\n", b: "date_clipped: 2026-01-01\n" }, { extra: ["--limit", "1"] });
    writeFileSync(join(root, "order", "Clippings", "c.md"), clipText("").replace("needs_thread: true\n", ""));
    const r = q.sweep();
    assert.match(r.stdout, /^Clippings\/b\.md\tno-new-text\t0$/m);
    assert.match(r.stdout, /^summary: seen=1 .* waiting=2 not-started=0$/m);
  });
  test("a deleted post goes terminal with a reason and leaves the queue", () => {
    const q = queueRun("deleted", { a: "" }, { answer: { code: 404 } });
    assert.match(q.sweep().stdout, / terminal=1 /);
    assert.match(q.read("a"), /^enrichment_state: degraded_terminal$/m);
    assert.match(q.read("a"), /^terminal_reason: source_gone$/m);
    assert.match(q.sweep().stdout, /^summary: seen=0 .* waiting=0 /m);
  });
  test("a post the Scrapling page still shows is not ended as deleted", () => {
    const q = queueRun("shown", { a: "" }, { answer: { code: 404 }, scrapling: { status: "ok", posts: [post("81", "solo", "only post")] } });
    q.sweep();
    assert.ok(!/degraded_terminal/.test(q.read("a")), q.read("a"));
    assert.match(q.read("a"), /^needs_thread: true$/m);
    assert.match(q.read("a"), /^thread_tries: 1$/m);
    q.sweep();
    q.sweep();
    assert.match(q.read("a"), /^terminal_reason: thread_unreadable$/m);
  });
  test("a network failure never counts as a try", () => {
    const q = queueRun("network", { a: "" }, { answer: { code: 500 } });
    for (let i = 0; i < 4; i++) q.sweep();
    assert.ok(!/^thread_tries:|degraded_terminal/m.test(q.read("a")), q.read("a"));
    assert.match(q.read("a"), /^needs_thread: true$/m);
    assert.match(q.read("a"), /^thread_checked_at: /m);
  });
  test("a thread the endpoint keeps answering without goes terminal on the third try", () => {
    const q = queueRun("unreadable", { a: "" }, { answer: { code: 401 } });
    q.sweep();
    q.sweep();
    assert.ok(!/degraded_terminal/.test(q.read("a")), q.read("a"));
    q.sweep();
    assert.match(q.read("a"), /^thread_tries: 3$/m);
    assert.match(q.read("a"), /^terminal_reason: thread_unreadable$/m);
  });
  test("--resume-after is refused together with --needs-thread, whose order is by age", () => {
    const q = queueRun("resume", { a: "date_clipped: 2026-11-01\n", b: "date_clipped: 2026-01-01\n" }, { extra: ["--resume-after", "Clippings/b.md"] });
    const r = q.sweep();
    assert.equal(r.status, 1, r.stdout);
    assert.match(r.stderr, /--resume-after/);
    assert.match(q.read("a"), /^needs_thread: true$/m);
  });
  test("an unreadable clip fails the queue sweep instead of vanishing from it", () => {
    if (process.getuid?.() === 0) return;
    const q = queueRun("locked", { a: "", b: "" });
    chmodSync(join(root, "locked", "Clippings", "b.md"), 0o000);
    const r = q.sweep();
    assert.equal(r.status, 3, r.stdout);
    assert.match(r.stderr, /b\.md/);
    assert.match(r.stdout, /^summary: seen=1 /m);
  });
  test("a plain sweep cut by its budget says how many clips it did not start", () => {
    const vault = join(root, "budget");
    mkdirSync(join(vault, "Clippings"), { recursive: true });
    for (const f of ["a", "b", "c"]) writeFileSync(join(vault, "Clippings", `${f}.md`), clipText(""));
    writeFileSync(join(vault, "thread.json"), JSON.stringify(alone));
    const clock = join(vault, "clock.mjs");
    writeFileSync(clock, "let t = 0; Date.now = () => (t += 600);\n");
    const env = { ...process.env, FXT_THREAD_FIXTURE: join(vault, "thread.json"), LUNA_STATE_DIR: join(vault, "state") };
    delete env.FXT_FIXTURE;
    delete env.FXT_THREAD_FIXTURE_DIR;
    const r = spawnSync(process.execPath, ["--import", pathToFileURL(clock).href, TOOL, "--vault", vault, "--budget-s", "1"], { env, encoding: "utf-8" });
    assert.match(r.stdout, /^summary: .* not-started=[1-3]$/m, r.stdout + r.stderr);
  });
  test("a flag with a trailing comment is still swept", () => {
    const q = queueRun("commented", {});
    const clip = join(root, "commented", "Clippings", "a.md");
    writeFileSync(clip, clipText("").replace("needs_thread: true\n", "needs_thread: true # clipped mid-thread\n"));
    const r = q.sweep();
    assert.match(r.stdout, /^summary: seen=1 /m, r.stdout + r.stderr);
  });
  test("the queue sweep counts reading the vault against its budget", () => {
    const vault = join(root, "slow");
    mkdirSync(join(vault, "Clippings"), { recursive: true });
    for (const f of ["a", "b"]) writeFileSync(join(vault, "Clippings", `${f}.md`), clipText(""));
    writeFileSync(join(vault, "thread.json"), JSON.stringify(alone));
    const clock = join(vault, "clock.mjs");
    writeFileSync(clock, `import fs from "node:fs";
import { syncBuiltinESMExports } from "node:module";
let t = 0;
Date.now = () => t;
const real = fs.readFileSync;
fs.readFileSync = (p, ...rest) => { if (String(p).endsWith(".md")) t += 600; return real(p, ...rest); };
syncBuiltinESMExports();
`);
    const env = { ...process.env, FXT_THREAD_FIXTURE: join(vault, "thread.json"), LUNA_STATE_DIR: join(vault, "state") };
    delete env.FXT_FIXTURE;
    delete env.FXT_THREAD_FIXTURE_DIR;
    const r = spawnSync(process.execPath, ["--import", pathToFileURL(clock).href, TOOL, "--vault", vault, "--apply", "--needs-thread", "--budget-s", "1"], { env, encoding: "utf-8" });
    assert.match(r.stdout, /^summary: seen=0 .* not-started=2$/m, r.stdout + r.stderr);
  });
  console.log(`test-x-thread-backfill: ${pass} pass`);
} finally {
  rmSync(root, { recursive: true, force: true });
}
