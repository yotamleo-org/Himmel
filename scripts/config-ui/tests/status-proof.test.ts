// Tests: scripts/config-ui/status-jira.ts
// Promise: the Status page says where a ticket's proof runs, as the ticket's description records it.
import { test, expect } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { proofLine } from "../public/status-ticket.js";
import { createMirror } from "../status-jira";
import { renderIssue } from "../../jira/src/commands/mirror";

const file = (n: number, description: string[], comments: string[] = []) =>
  ["---", `key: "PROJ-${n}"`, `type: "Task"`, `status: "To Do"`, `statusCategory: "To Do"`, "labels: []", "fixVersions: []", "---", "", `# PROJ-${n}: a title`, "",
    "## Description", "", ...description, "", "## Comments", "", ...comments, ""].join("\n");

test("the ticket page uses the Jira paragraphs even when the mirror flattens a code example", async () => {
  const d = mkdtempSync(join(tmpdir(), "status-proof-"));
  const block = (type: string, text: string) => ({ type, content: [{ type: "text", text }] });
  const example = block("codeBlock", "proof_target: container\nneeds_model_call: yes");
  const real = [block("paragraph", "proof_target: microvm"), block("paragraph", "needs_model_call: no")];
  try {
    const write = (key: string, content: ReturnType<typeof block>[]) => {
      const md = renderIssue({ key, fields: { summary: "Proof", description: { type: "doc", content } } }, []);
      writeFileSync(join(d, `${key}.md`), md);
    };
    write("PROJ-1", [example, ...real]);
    write("PROJ-2", [example]);
    write("PROJ-3", real);
    write("PROJ-4", [example, block("paragraph", "proof_target: sandbox")]);
    write("PROJ-5", [example, block("paragraph", "needs_model_call: yes")]);
    const { issues } = await createMirror(d, "PROJ").read();
    const line = (key: string) => proofLine({ proof: issues.get(key)!.proof });
    expect(line("PROJ-1")).toBe("Proof runs in: microvm · no model call");
    expect(line("PROJ-2")).toBe("");
    expect(line("PROJ-3")).toBe(line("PROJ-1"));
    expect(issues.get("PROJ-4")!.proof).toEqual({ target: "sandbox", model: null });
    expect(issues.get("PROJ-5")!.proof).toEqual({ target: "sandbox", model: true });
  } finally { rmSync(d, { recursive: true, force: true }); }
});

test("a proof target the description gets wrong is not shown as a sandbox one", async () => {
  const d = mkdtempSync(join(tmpdir(), "status-proof-")), was = process.env.JIRA_SECTOR_FIELD;
  process.env.JIRA_SECTOR_FIELD = " ";
  try {
    const paragraph = (text: string) => ({ type: "paragraph", content: [{ type: "text", text }] });
    const write = (key: string, lines: string[]) => writeFileSync(join(d, `${key}.md`),
      renderIssue({ key, fields: { summary: "Proof", description: { type: "doc", content: lines.map(paragraph) } } }, []));
    write("PROJ-1", ["proof_target: vm"]);
    write("PROJ-2", ["proof_target: vm", "needs_model_call: yes"]);
    const { issues } = await createMirror(d, "PROJ").read();
    expect(issues.get("PROJ-1")!.proof).toBeUndefined();
    expect(issues.get("PROJ-2")!.proof).toBeUndefined();
  } finally {
    if (was === undefined) delete process.env.JIRA_SECTOR_FIELD; else process.env.JIRA_SECTOR_FIELD = was;
    rmSync(d, { recursive: true, force: true });
  }
});

test("13101: the proof target and the model need are read from the description only, and worded for the ticket page", async () => {
  const d = mkdtempSync(join(tmpdir(), "status-proof-"));
  try {
    writeFileSync(join(d, "PROJ-1.md"), file(1, ["Body", "", "needs_model_call: yes", "", "proof_target: microvm"]));
    writeFileSync(join(d, "PROJ-2.md"), file(2, ["Body"], ["proof_target: full_vm"]));
    writeFileSync(join(d, "PROJ-3.md"), file(3, ["## Comments on implementation", "", "needs_model_call: no"]));
    const { issues } = await createMirror(d, "PROJ").read();
    expect(issues.get("PROJ-1")!.proof).toEqual({ target: "microvm", model: true });
    expect(issues.get("PROJ-2")!.proof).toBeUndefined();
    expect(issues.get("PROJ-3")!.proof).toEqual({ target: "sandbox", model: false });
    expect(proofLine({ proof: issues.get("PROJ-1")!.proof })).toBe("Proof runs in: microvm · needs a model call");
    expect(proofLine({ proof: issues.get("PROJ-3")!.proof })).toBe("Proof runs in: sandbox · no model call");
    expect(proofLine({})).toBe("");
  } finally { rmSync(d, { recursive: true, force: true }); }
});
