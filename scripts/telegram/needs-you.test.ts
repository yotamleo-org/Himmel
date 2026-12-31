// Promise: a point is written once, sent once and closed without touching the rest of the list
import { expect, test } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { needRows } from "../state/import-work.mjs";
import { addPoint, closePoint, parse, refusal, sentAlone } from "./needs-you";

const LIST = "# Title\n\nIntro.\n\n## Questions\n1. **First?** More.\n   and more\n6a. Desk step.\n\n## Later\n9. Later one.\n\n## Done\n- 29 Dec 07:21 (point 12) Old. Answer: yes\n";
const standing = (body: string) => parse(body).points.map((p) => p.no);

test("add takes the next free number and the view reads the point", () => {
  const { body, no } = addPoint(LIST, "May I go on?");
  expect(no).toBe(13);
  expect(standing(body)).toEqual(["1", "6a", "13", "9"]);
  expect(needRows(body).map((r: { data: { no: string } }) => r.data.no)).toEqual(["1", "6a", "13", "9"]);
});

test("close moves the point under Done with the answer", () => {
  const body = closePoint(LIST, "1", "yes", new Date(2026, 11, 29, 8, 5));
  expect(standing(body)).toEqual(["6a", "9"]);
  expect(body).toContain("## Done\n- 29 Dec 08:05 (point 1) **First?** More. and more Answer: yes\n");
  expect(() => closePoint(body, "1", "yes", new Date())).toThrow();
});

test("an unindented note after a blank line is not part of the point", () => {
  const body = closePoint("## Questions\n1. Buy it?\n\nKeep this note.\n\n## Done\n", "1", "yes", new Date());
  expect(body).toContain("## Questions\n\nKeep this note.");
});

test("a lettered point can be named", () => {
  expect(refusal("Needs you A: buy it?", ["A"])).toBeNull();
});

test("a reply is refused only when what is for the operator names no standing point", () => {
  const no = ["1", "6a"];
  for (const reply of ["Shall I go on?", "Needs you: approve it", "Needs you 4: approve it", "1. Needs you: approve\nsee point 1"]) expect(refusal(reply, no)).not.toBeNull();
  for (const reply of ["All merged.", "Needs you 1: approve it", "Shall I go on? (point 6a)", "Needs you: nothing", "> why?\n```\nwhy?\n```\nDone."]) expect(refusal(reply, no)).toBeNull();
});

test("a chief whose questions are put on the list for it may write them once, in its reply", () => {
  for (const reply of ["Needs you: approve it", "Done.\n\n1. Needs you: may I go on?\nReply yes?\n\n```\nrun it?\n```"]) {
    expect(refusal(reply, ["1"], true)).toBeNull();
    expect(refusal(reply, ["1"])).not.toBeNull();
  }
  for (const reply of ["Shall I go on?", "Needs you: approve it\n\nShall I also go on?", "Needs you 4: approve it"]) expect(refusal(reply, ["1"], true)).not.toBeNull();
});

test("a question counts as sent only under its own number and with its own words", () => {
  const dir = mkdtempSync(join(tmpdir(), "needs-you-"));
  try {
    mkdirSync(join(dir, "consoles"));
    const long = "May agents read this folder and that one ".repeat(12);
    const sent = [["7", "**Use port 8080?** It is free."], ["8", "Close ACME-1234 and look at docs/notes.md?"], ["9", long]];
    writeFileSync(join(dir, "consoles/needs-you-sent.jsonl"), "broken\n" + sent.map(([no, text]) => JSON.stringify({ no, text }) + "\n").join(""));
    const rows = needRows(`## Now\n${sent.map(([no, text]) => `${no}. ${text}`).join("\n")}\n`) as { data: { no: string; text: string } }[];
    const was = sentAlone(dir);
    expect(rows.map((r) => was(r.data.no, r.data.text))).toEqual([true, true, true]);
    for (const [no, title] of [["7", "Use port 80?"], ["7", "Buy a printer?"], ["8", "Use port 8080?"], ["7", ""]]) expect(was(no, title)).toBe(false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("the command writes, sends the same text once and closes", () => {
  const dir = mkdtempSync(join(tmpdir(), "needs-you-"));
  try {
    writeFileSync(join(dir, "work-import.json"), '{"needs":"list.md"}');
    writeFileSync(join(dir, "list.md"), "## Questions\n\n## Done\n");
    const route = join(dir, "route.sh");
    writeFileSync(route, `#!/bin/sh\nprintf '%s|' "$@" >> "${join(dir, "sent")}"\necho escalate\n`);
    chmodSync(route, 0o755);
    const run = (...args: string[]) => Bun.spawnSync([process.execPath, join(import.meta.dir, "needs-you.ts"), ...args], { env: { ...process.env, NEEDS_YOU_DIR: dir, NEEDS_YOU_ROUTE: route, BRIDGE_ROOT: dir } });
    writeFileSync(route, "#!/bin/sh\nexit 1\n");
    expect(run("add", "Go on?").exitCode).toBe(1);
    expect(standing(readFileSync(join(dir, "list.md"), "utf8"))).toEqual([]);
    expect(sentAlone(dir)("1", "Go on?")).toBe(false);
    writeFileSync(route, `#!/bin/sh\nprintf '%s|' "$@" >> "${join(dir, "sent")}"\necho escalate\n`);
    expect(run("add", "Go on?").exitCode).toBe(0);
    expect(readFileSync(join(dir, "sent"), "utf8")).toBe("reply|--kind|chief-ask|operator|Needs you 1: Go on?|");
    expect(sentAlone(dir)("1", "Go on?")).toBe(true);
    expect(run("close", "1", "yes").exitCode).toBe(0);
    expect(standing(readFileSync(join(dir, "list.md"), "utf8"))).toEqual([]);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
