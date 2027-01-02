// Promise: a point is written once, sent once and closed without touching the rest of the list
import { expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { needRows } from "../state/import-work.mjs";
import { addPoint, answeredBefore, closePoint, mirroredAsks, notePath, oldAnswers, parse, refusal } from "./needs-you";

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

const ANSWERED = `## Questions

## Done
- 1 Jan 19:16 (point 70) Please turn off auto top-up in your Rentbox account (billing page). It could charge your card later. Answer: No action, it is a spending cap
- 1 Jan 18:16 (point 63) Rentbox can charge 5 cents for a machine start beyond the 900 your plan includes. May extra starts be refused? Answer: yes
- 1 Jan 17:00 (point 61) Should the check against deleting folders and servers be on by default for a new user? Answer: replaced by the next number: a repair comes first
- 1 Jan 16:40 (point 59) Should the drawings of the old start page be removed from the website now? Answer: Replaced: one question for all pages comes later
- 1 Jan 16:30 (point 58) May the two drawings of the workflow page be built with the new text? Answer: replaced by 62 (a shorter page)
- 1 Jan 16:20 (point 57) May two spreadsheet exports skip the signature check this week? Answer: No exceptions; replaced by the better check
- 31 Dec 21:10 (point 60) May the clean-up on the Mac remove 944 old work folders of finished threads? Answer: yes
- 31 Dec 20:34: the bigger plan is active.
`;
const RULINGS = [
  { id: 7, date: "2026-12-30", line: "Night builds of the phone app stay switched off until the signing certificate is renewed", status: "in-force" },
  { id: 8, date: "2026-12-30", line: "Weekly report mails about broken links go to the editor list", status: "done" },
].map((r) => JSON.stringify(r)).join("\n");
const earlier = (text: string) => answeredBefore(text, oldAnswers(ANSWERED, RULINGS)).map((a) => a.text);

test("a question answered before is found in other words, with its date", () => {
  const again = earlier('Switch off the automatic top-up in the Rentbox account ("auto top-up" in the billing settings at Rentbox). Nothing was charged so far.');
  expect(again[0]).toStartWith("1 Jan 19:16 (point 70)");
  expect(again[0]).toEndWith("Answer: No action, it is a spending cap");
  expect(again.length).toBeLessThanOrEqual(3);
  expect(earlier("May the night builds of the phone app be switched on, or wait for the signing certificate?")).toEqual([`2026-12-30 (decision 7) ${JSON.parse(RULINGS.split("\n")[0]).line}`]);
});

test("an entry that was merely replaced is no answer", () => {
  expect(oldAnswers(ANSWERED, "").map((a) => /point (\d+)/.exec(a.text)?.[1])).toEqual(["70", "63", "57", "60", undefined]);
});

test("an ordinary question is not held back by old answers", () => {
  for (const text of [
    "May the drawings of the old start page be removed from the website?",
    "Should the check against deleting folders and servers be on by default for a new user?",
    "Should weekly report mails about broken links go to the editor list?",
    "Please look at the new start page: is the text right?",
    "Update the desktop app on the Mac: click the update button and confirm.",
    "Who are the first users? My advice: people with a Mac.",
    "May we build the two drawings of the workflow page with the new text?",
    "One click at GitHub: open the change of the robot and press Approve.",
    "Second reviewer for a new user: on or off at the start?",
    "Rentbox has used all of today's included starts. Shall the proofs wait until tomorrow?",
  ]) expect(earlier(text)).toEqual([]);
});

test("the questions a reply holds are read without their commands", () => {
  expect(mirroredAsks("Done.\n1. Needs you: may I go on?\nReply yes.\n\n```\nNeeds you: no\n```\nNeeds you: buy it?")).toEqual(["may I go on? Reply yes.", "buy it?"]);
});

test("the command stops an answered question and adds it with what is new", () => {
  const root = mkdtempSync(join(tmpdir(), "needs-you-"));
  try {
    const dir = join(root, "status"), sent = join(root, "sent");
    mkdirSync(dir);
    mkdirSync(join(root, "decisions"));
    writeFileSync(join(root, "decisions", "rulings-in-force.jsonl"), RULINGS);
    writeFileSync(join(dir, "work-import.json"), '{"needs":"list.md"}');
    writeFileSync(join(dir, "list.md"), ANSWERED);
    const route = join(root, "route.sh");
    writeFileSync(route, `#!/bin/sh\necho "$5" >> "${sent}"\necho escalate\n`);
    chmodSync(route, 0o755);
    const run = (...args: string[]) => Bun.spawnSync([process.execPath, join(import.meta.dir, "needs-you.ts"), ...args], { env: { ...process.env, NEEDS_YOU_DIR: dir, NEEDS_YOU_ROUTE: route, BRIDGE_ROOT: root } });
    const text = "Switch off the automatic top-up in the Rentbox account?";
    const stopped = run("add", text);
    expect(stopped.exitCode).toBe(3);
    expect(stopped.stderr.toString()).toContain("1 Jan 19:16 (point 70)");
    expect(stopped.stderr.toString()).toContain("--new-since");
    expect(existsSync(sent)).toBe(false);
    expect(readFileSync(join(dir, "list.md"), "utf8")).toBe(ANSWERED);
    mkdirSync(join(root, "consoles"));
    writeFileSync(join(root, "consoles", "live-chief.json"), '{"thread":"00000000-0000-4000-8000-000000000001","name":"made-up","project":"rentbox","checkout":"/made/up/rentbox"}');
    const both = Bun.spawnSync([process.execPath, join(import.meta.dir, "needs-you.ts"), "check"], { stdin: Buffer.from(`Needs you: ${text}\n\nShall I also go on?`), env: { ...process.env, NEEDS_YOU_DIR: dir, BRIDGE_ROOT: root, T3_SEND_PROJECT: "/made/up/rentbox", T3CODE_THREAD_ID: "00000000-0000-4000-8000-000000000001" } }).stdout.toString();
    expect(both).toContain("names no point standing");
    expect(both).toContain("1 Jan 19:16 (point 70)");
    expect(run("add", text, "--new-since", "").exitCode).toBe(2);
    expect(run("add", text, "--new-since", "a charge came today").exitCode).toBe(0);
    expect(readFileSync(sent, "utf8")).toBe(`Needs you 71: ${text} New since your last answer: a charge came today\n`);
  } finally {
    rmSync(root, { recursive: true, force: true });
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
    expect(existsSync(notePath(dir))).toBe(false);
    writeFileSync(route, `#!/bin/sh\nprintf '%s|' "$@" >> "${join(dir, "sent")}"\necho escalate\n`);
    expect(run("add", "Go on?").exitCode).toBe(0);
    expect(readFileSync(join(dir, "sent"), "utf8")).toBe("reply|--kind|chief-ask|operator|Needs you 1: Go on?|");
    expect(JSON.parse(readFileSync(notePath(dir), "utf8"))).toEqual({ no: "1", text: "Go on?", at: expect.any(Number) });
    expect(run("close", "1", "yes").exitCode).toBe(0);
    expect(standing(readFileSync(join(dir, "list.md"), "utf8"))).toEqual([]);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
