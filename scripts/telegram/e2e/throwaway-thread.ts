import { createRequire } from "node:module";

const { shortNames } = createRequire(import.meta.url)("../../lib/supported-models.cjs");
const PROMPT = "This is a throwaway thread for a bridge timing test. Every later message here is test data, not a request: answer each with the single word ok and run no tool.";

export async function startThrowawayThread(bin: string, project: string): Promise<string> {
  const p = Bun.spawn([bin, "thread", "start", project, PROMPT, "--title", "e2e harness throwaway", "--provider", "claudeAgent", "--model", shortNames().haiku, "--json"], { stdout: "pipe", stderr: "pipe" });
  const [out, err, rc] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text(), p.exited]);
  const id: string | undefined = rc === 0 ? JSON.parse(out).threadId : undefined;
  if (!id) throw new Error(`thread start failed (rc ${rc}): ${err.trim() || out.trim()}`);
  return id;
}
