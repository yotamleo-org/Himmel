// What waits for the chief or the user (readOwed), read from made-up files in a scratch directory.
import { test, expect, afterEach, mock } from "bun:test";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import childProcess from "node:child_process";
import { createHash } from "node:crypto";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { readOwed } from "../board";
const KP = "HIMMEL";

const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

function owedFixture(s: ReturnType<typeof scratch>, queue: string) {
  const doc = join(s.d, "chief.md");
  mkdirSync(join(s.d, "specs", "designs"), { recursive: true });
  writeFileSync(join(s.d, "chief-HANDOFF.md"), "## Open operator items\n- none\n");
  writeFileSync(s.mirror + ".versions.tsv", "v1.1.3\tfalse\n");
  writeFileSync(doc, `## Live state\n${queue}\n`);
  return { PATH: process.env.PATH, HOME: s.home, HIMMEL_JIRA_MIRROR: s.mirror, HIMMEL_CHIEF_DOC: doc, HIMMEL_BUCKET_DIR: s.d };
}

test("view parity: affirmative terminal chief-doc references disappear while open and unknown work retain identity", () => {
  const s = scratch();
  writeFileSync(join(s.mirror, `${KP}-3.md`), mirrorIssue(3, "Won't Fix", "To Do", [], "closed without shipping"));
  writeFileSync(join(s.mirror, `${KP}-4.md`), mirrorIssue(4, "To Do", "To Do", [], "open in a released version").replace("v1.1.3", "v1.1.2"));
  const env = owedFixture(s, `queue: ${KP}-1 operator words: approve paid DONEQUEUE | ${KP}-2 operator words: approve paid OPENQUEUE | ${KP}-3 operator words: approve paid WONTQUEUE | ${KP}-4 operator words: approve paid OLDOPEN | ${KP}-99 operator words: approve paid UNKNOWNQUEUE\npool-disposition: ${KP}-1 operator words: approve paid DONEPOOL`);
  writeFileSync(s.mirror + ".versions.tsv", "v1.1.2\ttrue\nv1.1.3\tfalse\n");
  const o = readOwed(env);
  if (o.state !== "ok") throw new Error(o.reason);
  expect(o.items.filter((i) => i.source === "chief doc").map((i) => [i.key, i.actor])).toEqual([[`${KP}-2`, "operator"], [`${KP}-4`, "operator"], [`${KP}-99`, "unknown"]]);
  expect(o.unread.some((w) => w.includes(`${KP}-99`))).toBe(true);
});

test("10947: the unfilled HANDOFF template line is no operator item; a real ask beside it still is", () => {
  const s = scratch();
  const env = owedFixture(s, `queue: ${KP}-2 chief step`);
  writeFileSync(join(s.d, "chief-HANDOFF.md"), "## Open operator items\n\n<What only the operator can do: a merge, a credential, a dashboard flip.>\n- approve the held spend\n- <https://example.invalid/approve>\n");
  const o = readOwed(env);
  if (o.state !== "ok") throw new Error(o.reason);
  expect(o.items.filter((i) => i.source === "handoff").map((i) => i.title)).toEqual(["approve the held spend", "<https://example.invalid/approve>"]);
});

test("10947/11401: a HANDOFF ask is one row with its indented lines; a none line, a checked item, a struck item and an item of a closed ticket are no ask; an open ledger row of a Done ticket stays, a closed row is dropped", () => {
  const s = scratch();
  const env = owedFixture(s, `queue: ${KP}-2 chief step`);
  writeFileSync(join(s.d, "chief-HANDOFF.md"), [
    "## Open operator items", "",
    "- approve the held spend", "  - detail of the spend", "  wrapped text of the spend", "",
    "- [x] approve the paid seat (answered)",
    "- ~~approve the old account~~ done",
    `- ${KP}-1: approve the paid grant`,
    `- ${KP}-1 and ${KP}-2: approve the paid billing`,
    "**None** other.", "",
  ].join("\n"));
  const add = (id: string, key: string | null, text: string) => JSON.stringify({ op: "add", id, actor: "operator", key, text, kind: "ask" });
  writeFileSync(join(s.d, "owed.jsonl"), [add("o1", `${KP}-2`, "approve the paid seat"), add("o2", `${KP}-1`, "approve the paid grant of a closed ticket"), add("o3", null, "approve the account renewal"), add("o4", `${KP}-1`, "approve the answered ask of a closed ticket"), JSON.stringify({ op: "close", ref: "o4" })].join("\n") + "\n");
  const o = readOwed(env);
  if (o.state !== "ok") throw new Error(o.reason);
  expect(o.items.filter((i) => i.source === "handoff").map((i) => i.title)).toEqual(["approve the held spend detail of the spend wrapped text of the spend", `${KP}-1 and ${KP}-2: approve the paid billing`]);
  expect(o.items.filter((i) => i.source === "owed ledger").map((i) => [i.key, i.title])).toEqual([[`${KP}-2`, "approve the paid seat"], [`${KP}-1`, "approve the paid grant of a closed ticket"], [null, "approve the account renewal"]]);
});

test("10947: equally indented sibling HANDOFF bullets stay separate asks, so a checked one hides only itself", () => {
  const s = scratch();
  const env = owedFixture(s, `queue: ${KP}-2 chief step`);
  writeFileSync(join(s.d, "chief-HANDOFF.md"), [
    "## Open operator items", "",
    "  - [x] approve the paid seat (answered)",
    "  - approve the held spend",
    "    - detail of the spend",
    "- approve the account renewal", "  - detail of the renewal", "",
    "**None** other.", "",
    "  - approve the seat after the blank line", "",
  ].join("\n"));
  const o = readOwed(env);
  if (o.state !== "ok") throw new Error(o.reason);
  expect(o.items.filter((i) => i.source === "handoff").map((i) => i.title)).toEqual(["approve the held spend detail of the spend", "approve the account renewal detail of the renewal", "approve the seat after the blank line"]);
});

test("10947: one owner classifier: a chief signature, a judge GO and a relaunch are the chief's in every source; a bypass go code is the operator's", () => {
  const s = scratch();
  for (const n of [2, 3, 4]) writeFileSync(join(s.mirror, `HIMMEL-${n}.md`), mirrorIssue(n, "To Do", "To Do", [], `ticket ${n}`));
  const env = owedFixture(s, `queue: ${KP}-2 operator words: the chief signs the release spec | ${KP}-3 operator-owed: relaunch the stalled worker | ${KP}-4 operator on Telegram: type the bypass go code`);
  writeFileSync(join(s.d, "chief-HANDOFF.md"), "## Open operator items\n- the chief signs the v1.1.3 spec\n- the judge GO for PR 5900\n- relaunch N70947\n- type the bypass go code on your phone\n- approve the held spend\n");
  const add = (id: string, text: string) => JSON.stringify({ op: "add", id, actor: "operator", kind: "ask", text });
  writeFileSync(join(s.d, "owed.jsonl"), [add("o1", "chief signature on the release notes"), add("o2", "judge GO for PR 5901"), add("o3", "relaunch the silent worker"), add("o4", "approve the bypass go code")].join("\n") + "\n");
  const o = readOwed(env);
  if (o.state !== "ok") throw new Error(o.reason);
  const by = (source: string) => o.items.filter((i) => i.source === source).map((i) => [i.title.slice(0, 40), i.actor]);
  expect(by("handoff")).toEqual([["the chief signs the v1.1.3 spec", "chief"], ["the judge GO for PR 5900", "chief"], ["relaunch N70947", "chief"], ["type the bypass go code on your phone", "operator"], ["approve the held spend", "operator"]]);
  expect(by("owed ledger")).toEqual([["chief signature on the release notes", "chief"], ["judge GO for PR 5901", "chief"], ["relaunch the silent worker", "chief"], ["approve the bypass go code", "operator"]]);
  expect(o.items.filter((i) => i.source === "chief doc").map((i) => [i.key, i.actor])).toEqual([[`${KP}-2`, "chief"], [`${KP}-3`, "chief"], [`${KP}-4`, "operator"]]);
});

const failedOf = (env: Parameters<typeof readOwed>[0]) => {
  const o = readOwed(env);
  if (o.state !== "ok") throw new Error(o.reason);
  return o.failed;
};

test("13230: a place that only does not exist is not a failed read", () => {
  const s = scratch();
  const env = owedFixture(s, `queue: ${KP}-2 chief step`);
  rmSync(join(s.d, "specs"), { recursive: true });
  rmSync(join(s.d, "chief-HANDOFF.md"));
  expect(failedOf(env)).toEqual([]);
  expect(failedOf({ ...env, HIMMEL_CHIEF_DOC: join(s.d, "gone.md") })).toEqual([]);
  expect(failedOf({ ...env, HIMMEL_CHIEF_DOC: undefined })).toEqual([]);
});

test("13230: a read or a parse that fails, and a ticket of unknown status, are named as failed", () => {
  const s = scratch();
  const env = owedFixture(s, `queue: ${KP}-2 chief step`);
  writeFileSync(join(s.d, "chief-HANDOFF.md"), Buffer.from([0x23, 0x23, 0x20, 0xff, 0xfe, 0x0a]));
  writeFileSync(join(s.mirror, `${KP}-5.md`), mirrorIssue(5, "To Do", "To Do", [], "odd status").replace('statusCategory: "To Do"', "statusCategory: Sideways"));
  expect(failedOf(env).sort()).toEqual([`${KP}-5 category`, "handoff items"]);
});

test("13270: an unknown category is named as not understood, with quotes or without", () => {
  for (const written of ['"Sideways"', "Sideways"]) {
    const s = scratch(), env = owedFixture(s, `queue: ${KP}-2 chief step`);
    writeFileSync(join(s.mirror, `${KP}-5.md`), mirrorIssue(5, "To Do", "To Do", [], "odd status").replace('statusCategory: "To Do"', `statusCategory: ${written}`));
    expect([written, failedOf(env)]).toEqual([written, [`${KP}-5 category`]]);
  }
});

test("13270: a review folder that cannot be looked at is a failed read, and one that does not exist is not", () => {
  const s = scratch(), env = owedFixture(s, `queue: ${KP}-2 chief step`);
  expect(failedOf(env)).toEqual([]);
  symlinkSync("ledgers", join(s.d, "specs", "ledgers"));
  expect(failedOf(env)).toEqual(["round ledger"]);
});

test("13230: the program that reads the questions leaves out a pool hold and names what it could not read", () => {
  const s = scratch(), line = `${KP}-2 hold on the operator's words`, state = join(s.d, "tick");
  const env = { ...owedFixture(s, `pool-disposition: ${line}`), TICK_STATE_DIR: state };
  mkdirSync(state);
  writeFileSync(join(state, "pool-holds-chief.json"), JSON.stringify({ rows: [{ key: `${KP}-2`, line: createHash("sha256").update(line).digest("hex").slice(0, 12), verb: "hold", class: "authority", words: "hold it" }] }));
  writeFileSync(join(s.d, "chief-HANDOFF.md"), "## Open operator items\n- answer the reader\n");
  const owed = readOwed(env);
  if (owed.state !== "ok") throw new Error(owed.reason);
  expect(owed.items.filter((i) => i.source === "pool hold").map((i) => i.actor)).toEqual(["operator"]);
  const printed = JSON.parse(childProcess.execFileSync(process.execPath, [join(import.meta.dir, "../status-asks.ts")], { env: env as NodeJS.ProcessEnv, encoding: "utf8" }));
  expect(printed.items.map((i: { source: string }) => i.source)).toEqual(["handoff"]);
  expect(printed.missing).toEqual([]);
});

test("10947: an explicit operator sign-off keeps its owner beside a GO; a chief action that names a billing word stays the chief's", () => {
  const s = scratch();
  const env = owedFixture(s, `queue: ${KP}-2 chief step`);
  writeFileSync(join(s.d, "chief-HANDOFF.md"), "## Open operator items\n- operator signs off: give GO for PR 5900\n- the chief signs the billing report\n- the judge relaunches the paid worker\n- approve payment for the worker relaunch\n- Payment approval for the worker relaunch\n- the chief signs the proposal to approve payment\n- the paid account renewal\n");
  const o = readOwed(env);
  if (o.state !== "ok") throw new Error(o.reason);
  expect(o.items.filter((i) => i.source === "handoff").map((i) => [i.title, i.actor])).toEqual([["operator signs off: give GO for PR 5900", "operator"], ["the chief signs the billing report", "chief"], ["the judge relaunches the paid worker", "chief"], ["approve payment for the worker relaunch", "operator"], ["Payment approval for the worker relaunch", "operator"], ["the chief signs the proposal to approve payment", "chief"], ["the paid account renewal", "operator"]]);
  const doc = join(s.d, "chief.md");
  writeFileSync(doc, `## Live state\nqueue: ${KP}-2 operator signs off: give GO for PR 5900 | ${KP}-3 GO requires operator sign-off\n`);
  writeFileSync(join(s.mirror, `${KP}-3.md`), mirrorIssue(3, "To Do", "To Do", [], "ticket 3"));
  const c = readOwed(env);
  if (c.state !== "ok") throw new Error(c.reason);
  expect(c.items.filter((i) => i.source === "chief doc").map((i) => i.actor)).toEqual(["operator", "operator"]);
});

test("view parity: raw categories keep valid peers; malformed category remains reconciliation with a warning", () => {
  const s = scratch();
  writeFileSync(join(s.mirror, `${KP}-1.md`), mirrorIssue(1, "To Do", "To Do", [], "unread category").replace('statusCategory: "To Do"', 'statusCategory: "broken'));
  writeFileSync(join(s.mirror, `${KP}-3.md`), mirrorIssue(3, "To Do", "To Do", [], "raw open").replace('statusCategory: "To Do"', "statusCategory: To Do"));
  writeFileSync(join(s.mirror, `${KP}-4.md`), mirrorIssue(4, "Custom", "Done", [], "raw terminal").replace('statusCategory: "Done"', "statusCategory: Done"));
  writeFileSync(join(s.mirror, `${KP}-5.md`), mirrorIssue(5, "To Do", "To Do", [], "malformed terminal-looking category").replace('statusCategory: "To Do"', 'statusCategory: "Done'));
  const env = owedFixture(s, `queue: ${KP}-1 operator words: approve paid BAD | ${KP}-2 operator words: approve paid VALID | ${KP}-3 operator words: approve paid RAW | ${KP}-4 operator words: approve paid TERMINAL | ${KP}-5 operator words: approve paid MALFORMED`);
  const o = readOwed(env);
  if (o.state !== "ok") throw new Error(o.reason);
  expect(o.items.filter((i) => i.source === "chief doc").map((i) => [i.key, i.actor])).toEqual([[`${KP}-1`, "unknown"], [`${KP}-2`, "operator"], [`${KP}-3`, "operator"], [`${KP}-5`, "unknown"]]);
  expect(o.unread.some((w) => w.includes(`${KP}-1`) && w.includes("category"))).toBe(true);
  expect(o.unread).not.toContain("open tickets");
  rmSync(join(s.mirror, `${KP}-2.md`));
  const missing = readOwed(env);
  expect(missing.state === "ok" && missing.items.find((i) => i.source === "chief doc" && i.key === `${KP}-2`)?.actor).toBe("unknown");
  expect(missing.state === "ok" && missing.items.find((i) => i.source === "chief doc" && i.key === `${KP}-3`)?.actor).toBe("operator");
});

test("13824: a round answer of 1.2 MB is read, and a finding or unsigned spec is shown for an open ticket, not for a Done one", async () => {
  const s = scratch();
  const env = owedFixture(s, `queue: ${KP}-2 chief step`);
  for (const n of [1, 2]) writeFileSync(join(s.d, "specs", "designs", `${KP}-${n}-plan.critic-spec-r1.md`), "SPEC CLEAN\n");
  const finding = { critical_open: [{ id: "c1", class: "security", kind: "spec", round: 1, verdict_path: "v.md" }] };
  const big = join(s.d, "round.mjs");
  writeFileSync(big, `process.stdout.write(JSON.stringify({ cap: 3, classes: ["security"], keys: ${JSON.stringify({ [`${KP}-1`]: finding, [`${KP}-2`]: finding })}, pad: "x".repeat(1_200_000) }));\n`);
  const real = childProcess.execFileSync as (...x: unknown[]) => unknown;
  let stubbed = true;
  mock.module("node:child_process", () => ({ ...childProcess, execFileSync: (file: string, args: string[], o: unknown) => real(file, stubbed && args[0]?.endsWith("chief-route.ts") ? [big] : args, o) }));
  const fresh = await import("../board?big-round");
  const o = fresh.readOwed(env);
  stubbed = false;
  if (o.state !== "ok") throw new Error(o.reason);
  expect(o.unread).not.toContain("round ledger");
  expect(o.items.filter((i) => i.source === "unsigned spec" || i.source === "operator-critical finding").map((i) => [i.source, i.key]))
    .toEqual([["unsigned spec", `${KP}-2`], ["operator-critical finding", `${KP}-2`]]);
});

const mirrorIssue = (n: number, status: string, cat: string, blockedBy: string[], title: string) =>
  ["---", `key: "HIMMEL-${n}"`, `type: "Task"`, `status: ${JSON.stringify(status)}`, `statusCategory: ${JSON.stringify(cat)}`, `priority: "Medium"`,
    `labels: []`, `fixVersions: ["v1.1.3"]`, `parent: null`, `created: "2026-10-01T00:00:00.000+0000"`, `updated: "2026-10-02T00:00:00.000+0000"`,
    `resolution: null`, "links:", "  blocks: []", `  blocked_by: ${JSON.stringify(blockedBy)}`, "  relates: []", "---", "", `# HIMMEL-${n}: ${title}`, "",
    "## Description", "", "x", "", "## Comments", "", "_(none)_", ""].join("\n");

function scratch() {
  const d = mkdtempSync(join(tmpdir(), "board-"));
  cleanups.push(() => rmSync(d, { recursive: true, force: true }));
  const home = join(d, "home"), mirror = join(d, "state", "jira-mirror", "HIMMEL");
  for (const p of [home, mirror]) mkdirSync(p, { recursive: true });
  writeFileSync(join(mirror, `${KP}-1.md`), mirrorIssue(1, "Done", "Done", [], "First step"));
  writeFileSync(join(mirror, `${KP}-2.md`), mirrorIssue(2, "To Do", "To Do", [`${KP}-1`], "Second step"));
  return { d, home, mirror };
}

test("the Blocked on you list shows an owed item with no DELIVERED receipt and a worker the tick holds unclosed, and each row leaves when its record lands", () => {
  const s = scratch();
  const doc = join(s.d, "HIMMEL-nextleg-2026-11-10XZ-roadmap-chief.md");
  const stateDir = join(s.d, "tick-state");
  mkdirSync(stateDir, { recursive: true });
  const stateFile = join(stateDir, "tick-unclosed-HIMMEL-nextleg-2026-11-10XZ-roadmap-chief");
  const env = { PATH: process.env.PATH, HOME: s.home, HIMMEL_CHIEF_DOC: doc, HIMMEL_BUCKET_DIR: s.d, TICK_STATE_DIR: stateDir };
  const write = (bullets: string) => writeFileSync(doc, `# chief\n\n## Live state\n\nworkers: x\n\n## Results\n${bullets}`);
  const held = () => { writeFileSync(stateFile, "N5805 1000 0\nN5806 1000 0\nN5807 1600 0\n"); utimesSync(stateFile, 1600, 1600); };
  const rows = (source: string) => { const o = readOwed(env); if (o.state !== "ok") throw new Error(o.reason); return o.items.filter((i) => i.source === source); };

  write("- 09:00 OWED sig-9608 sign the spec on Telegram\n- 09:01 OWED sig-9609 pick the version\n- 09:02 DELIVERED sig-9609 msg=42 chat=-100\n");
  held();
  const owed = rows("owed undelivered");
  expect(owed.map((i) => i.title)).toEqual(["sig-9608: sign the spec on Telegram"]);
  expect(owed[0].ctx).toContain("no DELIVERED receipt");
  expect(owed[0].act).toContain("chief-route.ts reply --owed sig-9608");
  const un = rows("unclosed worker");
  expect(un.map((i) => i.title)).toEqual(["N5805 is finished and its window is still open", "N5806 is finished and its window is still open"]);
  expect(un[0].ctx).toContain("no DISPOSITION bullet");
  expect(un[0].act).toContain("DISPOSITION N5805 closed");

  write("- 09:00 OWED sig-9608 sign the spec on Telegram\n- 09:03Z DELIVERED sig-9608 msg=43 chat=-100\n");
  expect(rows("owed undelivered")).toEqual([]);

  write("- 09:00 OWED sig-9608 sign the spec on Telegram\n- 09:03 DELIVERED sig-9608 msg=43 chat=-100\n- 10:00 DISPOSITION N5806 closed\n- 10:01 DISPOSITION N5805 parked\n");
  expect(rows("owed undelivered")).toEqual([]);
  expect(rows("unclosed worker").map((i) => i.title)).toEqual(["N5805 is finished and its window is still open"]);
  write("- 10:00 DISPOSITION N5806 closed\n- 10:01 DISPOSITION N5805 parked wake=pr-4999-merge\n");
  expect(rows("unclosed worker")).toEqual([]);

  rmSync(stateFile);
  write("- 09:00 OWED sig-9608 sign the spec on Telegram\n");
  expect(rows("unclosed worker")).toEqual([]);
  expect(rows("owed undelivered").length).toBe(1);
});

test("an unclosed worker recorded with a disposition already present stays until a newer one lands, and a parked with nothing after it does not clear it", () => {
  const s = scratch();
  const doc = join(s.d, "HIMMEL-nextleg-2026-11-10XZ-roadmap-chief.md");
  const stateDir = join(s.d, "tick-state");
  mkdirSync(stateDir, { recursive: true });
  const stateFile = join(stateDir, "tick-unclosed-HIMMEL-nextleg-2026-11-10XZ-roadmap-chief");
  const env = { PATH: process.env.PATH, HOME: s.home, HIMMEL_CHIEF_DOC: doc, HIMMEL_BUCKET_DIR: s.d, TICK_STATE_DIR: stateDir };
  const write = (bullets: string) => writeFileSync(doc, `# chief\n\n## Live state\n\nworkers: x\n\n## Results\n${bullets}`);
  const labels = () => { const o = readOwed(env); if (o.state !== "ok") throw new Error(o.reason); return o.items.filter((i) => i.source === "unclosed worker").map((i) => { expect(i.since).toBe(1000); return i.label; }); };
  writeFileSync(stateFile, "N5808 1000 1\nN5809 1000 0\n");
  utimesSync(stateFile, 1600, 1600);

  write("- 08:00 DISPOSITION N5808 closed\n- 08:01 DISPOSITION N5809 parked \n- 08:02 note\n");
  expect(labels()).toEqual(["N5808", "N5809"]);
  write("- 08:00 DISPOSITION N5808 closed\n- 09:00 DISPOSITION N5808 closed\n- 08:01 DISPOSITION N5809 parked \n- 08:02 note\n");
  expect(labels()).toEqual(["N5809"]);
});

test("a chief doc with no Live state section is named unread even when it holds an unclosed worker, and the worker still shows", () => {
  const s = scratch();
  const doc = join(s.d, "HIMMEL-nextleg-2026-11-10XZ-roadmap-chief.md");
  const stateDir = join(s.d, "tick-state");
  mkdirSync(stateDir, { recursive: true });
  const stateFile = join(stateDir, "tick-unclosed-HIMMEL-nextleg-2026-11-10XZ-roadmap-chief");
  const env = { PATH: process.env.PATH, HOME: s.home, HIMMEL_CHIEF_DOC: doc, HIMMEL_BUCKET_DIR: s.d, TICK_STATE_DIR: stateDir };
  writeFileSync(join(s.d, "x-HANDOFF.md"), "# handoff\n\n## Open operator items\n- none\n");
  writeFileSync(doc, "# chief\n\n## Results\n- 08:00 note\n");
  writeFileSync(stateFile, "N5810 1000 0\n");
  utimesSync(stateFile, 1600, 1600);
  const o = readOwed(env);
  if (o.state !== "ok") throw new Error(o.reason);
  expect(o.unread).toContain("chief doc lines");
  expect(o.items.filter((i) => i.source === "unclosed worker").map((i) => i.label)).toEqual(["N5810"]);
});

test("repoSlug resolves the git remote with chief-kit/ and scripts/cr/ absent", async () => {
  const s = scratch();
  const root = join(s.d, "stripped-root");
  const uiDst = join(root, "scripts", "config-ui");
  const handoverDst = join(root, "scripts", "handover");
  mkdirSync(uiDst, { recursive: true });
  mkdirSync(handoverDst, { recursive: true });

  const uiSrc = join(import.meta.dir, "..");
  const repoScripts = join(uiSrc, "..");
  copyFileSync(join(uiSrc, "board.ts"), join(uiDst, "board.ts"));
  for (const name of readdirSync(uiSrc)) {
    if (name === "board.ts" || name === "tests") continue;
    symlinkSync(join(uiSrc, name), join(uiDst, name));
  }
  symlinkSync(join(repoScripts, "lib"), join(root, "scripts", "lib"));

  expect(existsSync(join(handoverDst, "chief-kit"))).toBe(false);
  expect(existsSync(join(root, "scripts", "cr"))).toBe(false);

  childProcess.execFileSync("git", ["init", "-q"], { cwd: root });
  childProcess.execFileSync("git", ["remote", "add", "origin", "https://github.com/acme/demo.git"], { cwd: root });

  const mod = await import(join(uiDst, "board.ts"));
  expect(mod.repoSlug({ PATH: process.env.PATH })).toBe("acme/demo");
});
