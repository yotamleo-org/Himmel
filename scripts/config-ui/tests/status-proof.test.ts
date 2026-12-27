// Tests: scripts/config-ui/status-jira.ts
// Promise: the Status page says where a ticket's proof runs, as the ticket's description records it.
import { test, expect } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { proofLine } from "../public/status-ticket.js";
import { createMirror } from "../status-jira";

const file = (n: number, description: string[], comments: string[] = []) =>
  ["---", `key: "PROJ-${n}"`, `type: "Task"`, `status: "To Do"`, `statusCategory: "To Do"`, "labels: []", "fixVersions: []", "---", "", `# PROJ-${n}: a title`, "",
    "## Description", "", ...description, "", "## Comments", "", ...comments, ""].join("\n");

test("13101: the proof target and the model need are read from the description only, and worded for the ticket page", async () => {
  const d = mkdtempSync(join(tmpdir(), "status-proof-"));
  try {
    writeFileSync(join(d, "PROJ-1.md"), file(1, ["Body", "", "needs_model_call: yes", "", "proof_target: microvm"]));
    writeFileSync(join(d, "PROJ-2.md"), file(2, ["Body"], ["proof_target: full_vm"]));
    writeFileSync(join(d, "PROJ-3.md"), file(3, ["## Comments on implementation", "", "needs_model_call: no"]));
    writeFileSync(join(d, "PROJ-4.md"), file(4, ["An example:", "", "```", "proof_target: container", "needs_model_call: yes", "```", "", "proof_target: microvm", "", "needs_model_call: no"]));
    const { issues } = await createMirror(d, "PROJ").read();
    expect(issues.get("PROJ-4")!.proof).toEqual({ target: "microvm", model: false });
    expect(issues.get("PROJ-1")!.proof).toEqual({ target: "microvm", model: true });
    expect(issues.get("PROJ-2")!.proof).toBeUndefined();
    expect(issues.get("PROJ-3")!.proof).toEqual({ target: "sandbox", model: false });
    expect(proofLine({ proof: issues.get("PROJ-1")!.proof })).toBe("Proof runs in: microvm · needs a model call");
    expect(proofLine({ proof: issues.get("PROJ-3")!.proof })).toBe("Proof runs in: sandbox · no model call");
    expect(proofLine({})).toBe("");
  } finally { rmSync(d, { recursive: true, force: true }); }
});
