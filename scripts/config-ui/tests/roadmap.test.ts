// What waits for the chief or the user, read from the ticket copy, the specs, the chief's page, the holds and the round ledger,
// and the rule that sorts a ticket's status into open, done or dropped.
import { test, expect, afterEach } from "bun:test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { readOwed } from "../board";
import { bucketOf } from "../roadmap";
const KP = "HIMMEL";
const PFX_H = "HIMMEL";

const K = (n: number) => "HIMMEL-" + n;
const ROUTE = resolve(import.meta.dir, "../../telegram/chief-route.ts");
const route = (args: string[], env: Record<string, string> = {}) => execFileSync(process.execPath, [ROUTE, ...args], { encoding: "utf8", stdio: "pipe", env: { ...process.env, ...env } });
const seedSpecs = (specs: string) => route(["round-seed", "--all", specs]);

const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const issue = (n: number, status: string, cat: string, fv: string[], title: string, labels: string[] = [], body = "", res: string | null = null) =>
  ["---", `key: "HIMMEL-${n}"`, `type: "Story"`, `status: ${JSON.stringify(status)}`, `statusCategory: ${JSON.stringify(cat)}`,
    `priority: "Medium"`, `labels: ${JSON.stringify(labels)}`, `fixVersions: ${JSON.stringify(fv)}`, `parent: null`,
    `created: "2026-10-01T00:00:00.000+0000"`, `updated: "2026-10-0${Math.min(n, 9)}T10:00:00.000+0000"`, `resolution: ${JSON.stringify(res)}`,
    "links:", "  blocks: []", "  blocked_by: []", "  relates: []", "---", "", `# HIMMEL-${n}: ${title}`, "", "## Description", "", "x", "",
    "## Comments", "", body || "_(none)_", ""].join("\n");

function station() {
  const d = mkdtempSync(join(tmpdir(), "roadmap-"));
  cleanups.push(() => rmSync(d, { recursive: true, force: true }));
  const mirror = join(d, "jira-mirror", "HIMMEL");
  mkdirSync(mirror, { recursive: true });
  const put = (n: number, s: string) => writeFileSync(join(mirror, `HIMMEL-${n}.md`), s);
  put(1, issue(1, "In Progress", "In Progress", ["v1.1.2"], "Roadmap in the ui"));
  put(2, issue(2, "In Progress", "In Progress", ["v1.1.2"], "Orphaned work"));
  put(3, issue(3, "Done", "Done", ["v1.1.1"], "Shipped thing"));
  put(4, issue(4, "To Do", "To Do", ["v1.1.1"], "Left behind"));
  put(5, issue(5, "To Do", "To Do", ["v1.1.2"], "Resumed work"));
  put(6, issue(6, "To Do", "To Do", ["v1.1.3"], "Roadmap in the UI!"));
  put(7, issue(7, "In Review", "In Progress", ["v1.1.2"], "Ready work", [], "### bot — 2026-10-08\n\n[worker-sync] N3 READY: PR #9\n"));
  writeFileSync(join(d, "jira-mirror", "HIMMEL.versions.tsv"), "v1.1.1\ttrue\t2026-10-01\nv1.1.2\tfalse\t\nv1.1.3\tfalse\t\n");
  return { d, mirror };
}

test("a Closed, a wont do and a Done with a non-shipping resolution are wont, not done", () => {
  const of = (sn: string, cat: string, res: string) => bucketOf({ sn, cat, res });
  expect([of("Closed", "Done", "Done"), of("wont do", "Done", ""), of("Done", "Done", "Wont Do"), of("Done", "Done", "Duplicate"), of("Resolved", "To Do", "Duplicate")]).toEqual(["wont", "wont", "wont", "wont", "wont"]);
  expect([of("Done", "Done", "Fixed"), of("Done", "Done", "")]).toEqual(["done", "done"]);
  const rows = JSON.parse(readFileSync(resolve(import.meta.dir, "../../handover/chief-kit/fixtures/t1-views.json"), "utf8")).statuses;
  expect(rows.map((r: { status: string; category: string }) => of(r.status, r.category, ""))).toEqual(rows.map((r: { bucket: string }) => r.bucket));
});

test("T1 responsibility: board and tracker fixtures keep chief work out of the operator count", async () => {
  const fixture = JSON.parse(readFileSync(resolve(import.meta.dir, "../../handover/chief-kit/fixtures/t1-views.json"), "utf8").replaceAll("@@KP@@", KP));
  const s = station(), bucket = join(s.d, "bucket"), designs = join(bucket, "specs", "designs"), state = join(s.d, "tick");
  mkdirSync(designs, { recursive: true }); mkdirSync(state);
  const doc = join(bucket, "chief.md"), handoff = join(bucket, "chief-HANDOFF.md");
  for (const row of fixture.specs) {
    writeFileSync(join(designs, `${row.key}-fixture.md`), `# spec\n${row.marker}\n`);
    writeFileSync(join(designs, `${row.key}-fixture.md.critic-spec-r1.md`), "SPEC CLEAN\n");
  }
  seedSpecs(join(bucket, "specs"));
  writeFileSync(handoff, "## Open operator items\n- <placeholder>\n");
  const lines = fixture.holds.map((r: any) => `${r.key} hold fixture`);
  writeFileSync(doc, `## Live state\nqueue: ${fixture.queue.map((r: any) => `${r.key} ${r.text}`).join(" | ")}\n${lines.map((l: string) => `pool-disposition: ${l}`).join("\n")}\n`);
  const { createHash } = await import("node:crypto");
  writeFileSync(join(state, "pool-holds-chief.json"), JSON.stringify({ rows: fixture.holds.map((r: any, i: number) => ({ ...r, verb: "hold", line: createHash("sha256").update(lines[i]).digest("hex").slice(0, 12) })) }));
  const env = { PATH: process.env.PATH, HOME: s.d, HIMMEL_JIRA_MIRROR: s.mirror, HIMMEL_BUCKET_DIR: bucket, HIMMEL_CHIEF_DOC: doc, TICK_STATE_DIR: state };
  const o = readOwed(env);
  if (o.state !== "ok") throw new Error(o.reason);
  for (const [source, rows] of [["unsigned spec", fixture.specs], ["chief doc", fixture.queue], ["pool hold", fixture.holds]] as const) {
    expect(o.items.filter((i) => i.source === source).map((i) => [i.key, i.actor])).toEqual(rows.map((r: any) => [r.key, r.actor]));
  }
  expect(o.items.filter((i) => i.source === "handoff")).toEqual([]);
  writeFileSync(join(designs, `${KP}-7-fixture.md`), Buffer.from([0xff]));
  const unread = readOwed(env);
  expect(unread.state === "ok" && unread.items.find((i) => i.source === "unsigned spec" && i.key === `${KP}-7`)?.actor).toBe("unknown");
  expect(unread.state === "ok" && unread.skipped).toContain(`${KP}-7-fixture.md`);
  writeFileSync(handoff, `## Open operator items\n- ${KP}-2 "approve the held spend"\n`);
  const decisions = join(bucket, "specs", "decisions"); mkdirSync(decisions, { recursive: true });
  writeFileSync(join(decisions, "verbatim-decision-1.txt"), `${K(2)}: "approve the held spend"\n`);
  utimesSync(handoff, 1000, 1000);
  const answered = readOwed(env);
  expect(answered.state === "ok" && answered.items.find((i) => i.source === "handoff")?.actor).toBe("chief");
});

function owedBucket() {
  const s = station();
  const bucket = join(s.d, "ho", "u", "himmel"), specs = join(bucket, "specs"), designs = join(specs, "designs");
  mkdirSync(designs, { recursive: true }); mkdirSync(join(specs, "decisions")); mkdirSync(join(bucket, "release", "v1.1.2"), { recursive: true });
  writeFileSync(join(designs, `${KP}-1-seat.md.critic-spec-r2.md`), "# round 2\n\n- **o1** (minor; operator-critical: spend-grant) the step buys a paid seat\n\nSPEC CLEAN\n");
  seedSpecs(specs);
  const env: Record<string, string> = { PATH: process.env.PATH!, HOME: s.d, HIMMEL_JIRA_MIRROR: s.mirror, HANDOVER_DIR: join(s.d, "ho"), HIMMEL_BUCKET_DIR: bucket, JIRA_PROJECT_KEY: "HIMMEL" };
  return { s, bucket, specs, env };
}

test("X16-10 a decision that only names the ticket never answers a handoff item with no quoted ask; one carrying the quoted ask still does", async () => {
  const { bucket, specs, env } = owedBucket();
  const handoff = join(bucket, "x-HANDOFF.md");
  const handoffRow = () => { const o = readOwed(env); if (o.state !== "ok") throw new Error(o.reason); return o.items.filter((i) => i.source === "handoff").map((i) => [i.actor, i.act]); };
  const decide = (name: string, text: string) => writeFileSync(join(specs, "decisions", name), text);
  writeFileSync(handoff, `# handoff\n\n## Open operator items\n- ${KP}-42: approve the paid grant\n`);
  const old = (Date.now() - 3600_000) / 1000; utimesSync(handoff, old, old);
  expect(handoffRow()).toEqual([["operator", "answer the open item"]]);
  decide("verbatim-decision-777-release.txt", `Operator: put ${KP}-42 into v1.2.0. Nothing else about it.\n`);
  expect(handoffRow()).toEqual([["operator", "answer the open item"]]);
  writeFileSync(handoff, `# handoff\n\n## Open operator items\n- ${KP}-42: "approve the paid grant"\n`); utimesSync(handoff, old, old);
  expect(handoffRow()).toEqual([["operator", "answer the open item"]]);
  decide("verbatim-decision-778-answer.txt", `Operator on ${KP}-42: approve the paid grant, go.\n`);
  expect(handoffRow()).toEqual([["chief", "the chief records the operator answer"]]);
  decide("verbatim-decision-778-answer.txt", `Operator on ${KP}-420: approve the paid grant, go.\n`);
  expect(handoffRow()).toEqual([["operator", "answer the open item"]]);
});

test("X16-11 a malformed status category reads unknown on the spec and finding rows too, as on the chief-doc row", async () => {
  const { s, env } = owedBucket();
  const doc = join(s.d, "chief.md");
  writeFileSync(doc, `## Live state\nqueue: ${KP}-1 operator words: approve paid SEAT\n`);
  const env2 = { ...env, HIMMEL_CHIEF_DOC: doc };
  const rowsOf = () => { const o = readOwed(env2); if (o.state !== "ok") throw new Error(o.reason); return o.items.filter((i) => i.key === `${KP}-1`).map((i) => [i.source, i.actor]).sort(); };
  expect(rowsOf()).toEqual([["chief doc", "operator"], ["operator-critical finding", "operator"], ["unsigned spec", "chief"]]);
  const f = join(s.mirror, `${KP}-1.md`);
  writeFileSync(f, readFileSync(f, "utf8").replace('statusCategory: "In Progress"', 'statusCategory: "broken'));
  expect(rowsOf()).toEqual([["chief doc", "unknown"], ["operator-critical finding", "unknown"], ["unsigned spec", "unknown"]]);
});

test("T1 readOwed: affirmative terminal status/category suppresses obsolete spec obligations", async () => {
  const s = station(), bucket = join(s.d, "bucket"), designs = join(bucket, "specs", "designs");
  mkdirSync(designs, { recursive: true });
  const rows = JSON.parse(readFileSync(resolve(import.meta.dir, "../../handover/chief-kit/fixtures/t1-views.json"), "utf8")).statuses;
  for (const name of readdirSync(s.mirror)) if (name.endsWith(".md")) rmSync(join(s.mirror, name));
  for (const [i, row] of rows.entries()) {
    writeFileSync(join(s.mirror, `HIMMEL-${i + 1}.md`), `---\nkey: "HIMMEL-${i + 1}"\nstatus: ${JSON.stringify(row.status)}\nstatusCategory: ${JSON.stringify(row.category)}\nfixVersions: ["v1.1.2"]\nlabels: []\n---\n# HIMMEL-${i + 1}: status fixture\n`);
    writeFileSync(join(designs, `HIMMEL-${i + 1}.md.critic-spec-r1.md`), "SPEC CLEAN\n");
  }
  seedSpecs(join(bucket, "specs"));
  const o = readOwed({ PATH: process.env.PATH, HOME: s.d, HIMMEL_JIRA_MIRROR: s.mirror, HIMMEL_BUCKET_DIR: bucket });
  if (o.state !== "ok") throw new Error(o.reason);
  expect(o.items.map((i) => i.key)).toEqual([`${KP}-1`, `${KP}-15`, `${KP}-16`, `${KP}-17`]);
});

test("readOwed: reads the unsigned specs, the newest chief doc's lines naming the operator and the newest HANDOFF's open items; an unreadable source is named, none readable is absent", async () => {
  const s = station();
  const bucket = join(s.d, "ho", "u", "himmel");
  const designs = join(bucket, "specs", "designs"), rel = join(bucket, "release", "v1.1.2");
  mkdirSync(designs, { recursive: true }); mkdirSync(rel, { recursive: true });
  const critic = (name: string, n: number, last: string) => writeFileSync(join(designs, `${name}.critic-spec-r${n}.md`), `# round ${n}\n\nnotes\n\n${last}\n`);
  critic(`${PFX_H}-1-clean-unsigned.md`, 1, "SPEC CLEAN");
  critic(`${PFX_H}-2-signed.md`, 1, "SPEC CLEAN");
  critic(`${PFX_H}-5-still-in-review`, 1, "SPEC FINDINGS 2");
  critic(`${KP}-7-capped`, 5, "SPEC FINDINGS 1");
  critic(`${PFX_H}-3-shipped.md`, 1, "SPEC CLEAN");
  critic(`${PFX_H}-5-signed-bare`, 1, "SPEC CLEAN");
  seedSpecs(join(bucket, "specs"));
  symlinkSync(designs, join(bucket, "designs-link"));
  writeFileSync(join(rel, "operator.jsonl"), `${JSON.stringify({ kind: "spec", keys: [K(2)], spec_path: `${designs}/../designs/${KP}-2-signed` })}\nnot json\n${JSON.stringify({ kind: "spec", spec_path: join(bucket, "designs-link", `${KP}-5-signed-bare.md`) })}\n`);
  writeFileSync(join(bucket, "HIMMEL-nextleg-2026-11-08VE-roadmap-chief.md"),
    `# VE\n\n## Live state\n\nworkers: x\nqueue: ${KP}-5 merge waits for operator sign-off | ${KP}-9 runs by itself || was: ${KP}-7 waited for operator sign-off\npool-disposition: ${KP}-4 parked until the operator words arrive\n\n## Current direction\n`);
  writeFileSync(join(bucket, "HIMMEL-nextleg-2026-11-08VE-roadmap-chief-HANDOFF.md"), "# h\n\n## Open operator items\n\n- 9271: run the apply at the station\n- none\n\n## Next\n");
  mkdirSync(join(s.d, ".himmel", "state"), { recursive: true });
  writeFileSync(join(s.d, ".himmel", "state", "pool-holds-HIMMEL-nextleg-2026-11-08VE-roadmap-chief.json"), JSON.stringify({ mode: "on", rows: [], prs: {} }));
  const env = { PATH: process.env.PATH, HOME: s.d, HIMMEL_JIRA_MIRROR: s.mirror, HANDOVER_DIR: join(s.d, "ho"), JIRA_PROJECT_KEY: "HIMMEL" };
  const o = readOwed(env);
  if (o.state !== "ok") throw new Error(o.reason);
  expect(o.unread).toEqual([]);
  expect(o.items.filter((i) => i.source === "unsigned spec").map((i) => [i.key, i.title])).toEqual([[K(1), "Roadmap in the ui"], [K(7), "Ready work"]]);
  expect(o.items.find((i) => i.key === K(1))!.ctx).toContain("latest critic round 1 reads SPEC CLEAN");
  expect(o.items.find((i) => i.key === K(7))!.ctx).toContain("latest critic round 5 reads SPEC FINDINGS 1");
  const chief = o.items.filter((i) => i.source === "chief doc");
  expect(chief.map((i) => i.key)).toEqual([K(5), K(4)]);
  expect(chief[0].title).toBe("Resumed work");
  expect(o.items.filter((i) => i.source === "handoff").map((i) => i.title)).toEqual(["9271: run the apply at the station"]);
  rmSync(join(bucket, "HIMMEL-nextleg-2026-11-08VE-roadmap-chief-HANDOFF.md"));
  const part = readOwed(env);
  expect(part.state === "ok" && part.unread).toEqual(["handoff items"]);
  mkdirSync(join(designs, `${KP}-9-broken.critic-spec-r1.md`));
  writeFileSync(join(designs, `${KP}-8-empty.critic-spec-r1.md`), "");
  writeFileSync(join(designs, `${PFX_H}-6-binary.critic-spec-r1.md`), Buffer.from([0x53, 0xff, 0xfe, 0x0a]));
  const broken = readOwed(env);
  expect(broken.state === "ok" && broken.unread).toEqual(["handoff items"]);
  expect(broken.state === "ok" && broken.skipped).toEqual([`${KP}-6-binary.critic-spec-r1.md`, `${KP}-8-empty.critic-spec-r1.md`, `${KP}-9-broken.critic-spec-r1.md`]);
  expect(broken.state === "ok" && broken.items.filter((i) => i.source === "unsigned spec").map((i) => i.key)).toEqual([K(1), K(7)]);
  rmSync(join(designs, `${KP}-9-broken.critic-spec-r1.md`), { recursive: true });
  rmSync(join(designs, `${KP}-8-empty.critic-spec-r1.md`));
  rmSync(join(designs, `${KP}-6-binary.critic-spec-r1.md`));
  rmSync(join(rel, "operator.jsonl"));
  const fresh = readOwed(env);
  expect(fresh.state === "ok" && fresh.unread).toEqual(["handoff items"]);
  expect(fresh.state === "ok" && fresh.items.filter((i) => i.source === "unsigned spec").map((i) => i.key)).toEqual([K(1), K(2), K(5), K(7)]);
  const none = readOwed({ ...env, HANDOVER_DIR: join(s.d, "no-ho") });
  expect(none.state).toBe("absent");
});

test("readOwed: the tick's pool-holds file adds the Blocked-on-you rows of the give-up lines, one per key; a missing file is named in unread", async () => {
  const s = station();
  const bucket = join(s.d, "ho", "u", "himmel"), state = join(s.d, "tick-state"), stem = "HIMMEL-nextleg-2026-11-15GD-roadmap-chief";
  mkdirSync(join(bucket, "specs", "designs"), { recursive: true }); mkdirSync(state, { recursive: true });
  seedSpecs(join(bucket, "specs"));
  writeFileSync(join(state, `pool-holds-${stem}.json`), readFileSync(resolve(import.meta.dir, "../../handover/chief-kit/fixtures/pool-holds-golden.json"), "utf8").replaceAll("@@KP@@", KP));
  const gdDoc = (one: string) => writeFileSync(join(bucket, `${stem}.md`), `# GD\n\n## Live state\n\n${[`${K(1)} ${one}`, `${K(2)} park operator words: hold it`,
    `${K(3)} hold on the merge wake=pr:4999`, `${K(4)} hold on the other merge wake=pr:4998`, `${K(5)} park until then wake=date:2026-11-18`,
    `${K(6)} question operator words: still asked`].map((l) => `pool-disposition: ${l}\n`).join("")}\n## Next\n`);
  gdDoc("question one more round authority=O-v1.1.3-0001");
  const env = { PATH: process.env.PATH, HOME: s.d, HIMMEL_JIRA_MIRROR: s.mirror, HANDOVER_DIR: join(s.d, "ho"), JIRA_PROJECT_KEY: "HIMMEL", TICK_STATE_DIR: state };
  const o = readOwed(env);
  if (o.state !== "ok") throw new Error(o.reason);
  const held = o.items.filter((i) => i.source === "pool hold");
  const of = (n: number) => held.find((i) => i.key === K(n));
  expect(of(2)!.ctx).toBe("park since 3 chief generations, with no operator words and no live holder");
  expect(of(2)!.act).toBe("record the operator's words (O- record) or a live wake (pr:, done: with a live owner), or dispatch it");
  expect(of(1)!.ctx).toBe('question on the operator\'s words: "Approved one more round"');
  expect(of(1)!.act).toBe("none, unless the words do not say this");
  expect(of(3)!.ctx).toBe("hold on wake=pr:4999 for 7 days");
  expect(of(3)!.act).toBe("re-decide: dispatch it, or record the operator's words");
  expect(of(4)).toBeUndefined();
  expect(of(5)!.ctx).toBe("park since 1 chief generations, with no operator words and no live holder");
  expect(of(5)!.act).toBe("record the operator's words (O- record) or a live wake (pr:, done: with a live owner), or dispatch it");
  const chief = o.items.filter((i) => i.source === "chief doc");
  expect(chief.map((i) => i.key)).toEqual([K(6)]);
  expect(o.unread).toEqual(["handoff items"]);
  gdDoc("question one more round, reworded authority=O-v1.1.3-0001");
  const moved = readOwed(env);
  expect(moved.state === "ok" && moved.items.find((i) => i.source === "pool hold" && i.key === K(1))!.ctx).toBe("question (unchecked: the line changed since the holds run)");
  gdDoc("question one more round authority=O-v1.1.3-0001");
  const old = (Date.now() - 31 * 60 * 1000) / 1000;
  utimesSync(join(state, `pool-holds-${stem}.json`), old, old);
  const aged = readOwed(env);
  expect(aged.state === "ok" && aged.unread).toEqual(["handoff items", "pool holds"]);
  writeFileSync(join(state, `pool-holds-${stem}.json`), JSON.stringify({ rows: {} }));
  const bad = readOwed(env);
  expect(bad.state === "ok" && bad.unread).toEqual(["handoff items", "pool holds"]);
  rmSync(join(state, `pool-holds-${stem}.json`));
  const gone = readOwed(env);
  expect(gone.state === "ok" && gone.unread).toEqual(["handoff items", "pool holds"]);
  expect(gone.state === "ok" && gone.items.filter((i) => i.source === "chief doc").map((i) => i.key)).toEqual([K(2), K(6)]);
});

test("readOwed: the round, the classes and the open operator-critical findings come from the round ledger; a ledger that cannot be read skips the specs", async () => {
  const s = station();
  const bucket = join(s.d, "ho", "u", "himmel"), specs = join(bucket, "specs"), designs = join(specs, "designs");
  mkdirSync(designs, { recursive: true }); mkdirSync(join(specs, "decisions")); mkdirSync(join(bucket, "release", "v1.1.2"), { recursive: true });
  const critic = (name: string, n: number, body: string, last: string) => writeFileSync(join(designs, `${name}.critic-spec-r${n}.md`), `# round ${n}\n\n${body}\n\n${last}\n`);
  critic(`${KP}-1-seat.md`, 2, "- **o1** (minor; operator-critical: spend-grant) the step buys a paid seat", "SPEC FINDINGS 1");
  critic(`${KP}-2-sec.md`, 1, "- **s1** (minor; operator-critical: security) the page names a scanner", "SPEC FINDINGS 1");
  critic(`${KP}-5-moved.md`, 1, "notes", "SPEC FINDINGS 4");
  critic(`${KP}-5-moved.md`, 5, "notes", "SPEC FINDINGS 2");
  seedSpecs(specs);
  rmSync(join(designs, `${KP}-5-moved.md.critic-spec-r5.md`));
  const env = { PATH: process.env.PATH, HOME: s.d, HIMMEL_JIRA_MIRROR: s.mirror, HANDOVER_DIR: join(s.d, "ho"), HIMMEL_BUCKET_DIR: bucket, JIRA_PROJECT_KEY: "HIMMEL" };
  const o = readOwed(env);
  if (o.state !== "ok") throw new Error(o.reason);
  const critical = o.items.filter((i) => i.source === "operator-critical finding");
  expect(critical.map((i) => [i.key, i.title])).toEqual([[K(1), "Roadmap in the ui"]]);
  expect(critical[0].ctx).toContain("o1 (spend-grant)");
  expect(o.items.filter((i) => i.key === K(2))).toEqual([]);
  expect(o.items.filter((i) => i.source === "unsigned spec").map((i) => [i.key, i.ctx])).toEqual([[K(5), `${KP}-5-moved.md: latest critic round 5 reads SPEC FINDINGS 4, no spec row in operator.jsonl`]]);
  writeFileSync(join(specs, "decisions", "verbatim-decision-901-seat.txt"), `Operator, on ${K(1)}: sign it as it stands, the paid seat is approved.\n`);
  writeFileSync(join(specs, "decisions", "rulings-in-force.jsonl"), `${JSON.stringify({ id: 901, reserved: true, taken: Date.now() + 1000 })}\n`);
  route(["round-critical", K(1), "--finding", "o1", "--decision", "901", "--quote", "sign it as it stands, the paid seat is approved", "--no-round", "--specs", specs], { HIMMEL_CONSOLE: "1" });
  const ruled = readOwed(env);
  expect(ruled.state === "ok" && ruled.items.filter((i) => i.source === "operator-critical finding")).toEqual([]);
  renameSync(join(specs, "ledgers"), join(specs, "ledgers.gone"));
  const gone = readOwed(env);
  expect(gone.state === "ok" && gone.unread).toContain("round ledger");
  expect(gone.state === "ok" && gone.skipped).toEqual([`${KP}-1-seat.md.critic-spec-r2.md`, `${KP}-2-sec.md.critic-spec-r1.md`, `${KP}-5-moved.md.critic-spec-r1.md`]);
  expect(gone.state === "ok" && gone.items.filter((i) => i.source === "unsigned spec" || i.source === "operator-critical finding")).toEqual([]);
});

test("readOwed: a finding whose restore check is owed puts no operator-critical row on the board; after RESTORE-BREAKS the row is back", async () => {
  const SEAL = resolve(import.meta.dir, "../../handover/critic-seal.sh");
  const hex = (text: string) => new Bun.CryptoHasher("sha256").update(text).digest("hex");
  const quote = "the park rm keeps its simple placement under the park root";
  const finding = "- **r1** (major; operator-critical: reverses-ruling) the spec moves the park rm. That reverses decision 1096 rule 1.";
  const s = station();
  const tree = (name: string, key: string) => {
    const bucket = join(s.d, name), specs = join(bucket, "specs"), spec = join(specs, "designs", `${key}-rev.md`);
    mkdirSync(join(specs, "designs"), { recursive: true }); mkdirSync(join(specs, "decisions")); mkdirSync(join(bucket, "release", "v1.1.2"), { recursive: true });
    seedSpecs(specs);
    writeFileSync(spec, `---\ntickets: ${key}\n---\n# rev\n`);
    writeFileSync(join(specs, "decisions", "verbatim-decision-1096-park.txt"), `Operator, on ${key}: ${quote}, rule 1.\n`);
    const sealRound = (n: number, verdict: string, ...lines: string[]) => {
      const sum = hex(readFileSync(spec, "utf8")); const v = `${spec}.critic-spec-r${n}.md`;
      writeFileSync(v, `critic return r${n} read ${sum}\n${lines.map((l) => `${l}\n`).join("")}${verdict}\n`);
      execFileSync("bash", [SEAL, v, spec, sum], { stdio: "pipe" });
    };
    sealRound(1, "SPEC CLEAN"); sealRound(2, "SPEC FINDINGS 1", finding);
    const env = { PATH: process.env.PATH, HOME: s.d, HIMMEL_JIRA_MIRROR: s.mirror, HANDOVER_DIR: join(s.d, "ho"), HIMMEL_BUCKET_DIR: bucket, JIRA_PROJECT_KEY: "HIMMEL" };
    const rows = () => { const o = readOwed(env); if (o.state !== "ok") throw new Error(o.reason); return o.items.filter((i) => i.source === "operator-critical finding").map((i) => [i.key, i.actor, i.ctx.includes("r1 (reverses-ruling)")]); };
    return { specs, spec, sealRound, rows };
  };
  const control = tree("bk-control", K(2));
  const controlLedger = join(control.specs, "ledgers", "spec-rounds", `${K(2)}.jsonl`);
  const r2 = readFileSync(controlLedger, "utf8").trim().split("\n").map((l) => JSON.parse(l)).find((x) => x.row === "round" && x.round === 2).return_sha;
  writeFileSync(controlLedger, `${JSON.stringify({ v: 1, ts: 1, key: K(2), row: "critical", restore: true, critic: "spec", epoch: 0, opens: 3, id: "r1", class: "reverses-ruling", decision: "1096", quote, decision_path: join(control.specs, "decisions", "verbatim-decision-1096-park.txt"), decision_sha: "0".repeat(64), return_sha: r2 })}\n`, { flag: "a" });
  expect(control.rows()).toEqual([[K(2), "operator", true]]);
  const t = tree("bk-restore", K(1));
  expect(t.rows()).toEqual([[K(1), "operator", true]]);
  route(["round-critical", K(1), "--finding", "r1", "--decision", "1096", "--quote", quote, "--restores", "--specs", t.specs], { HIMMEL_CONSOLE: "1" });
  expect(t.rows()).toEqual([]);
  const token = /^RESTORE-CHECK .* token ([0-9a-f]{12})$/m.exec(route(["round-status", K(1), "--specs", t.specs]))![1];
  t.sealRound(3, "SPEC CLEAN", `RESTORE-BREAKS r1 decision 1096 ${token}`);
  expect(t.rows()).toEqual([[K(1), "operator", true]]);
});
