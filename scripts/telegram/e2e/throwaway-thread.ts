const PROMPT = "This is a throwaway thread for a bridge timing test. Every later message here is test data, not a request: answer each with the single word ok and run no tool.";

export async function startThrowawayThread(bin: string, project: string): Promise<string> {
  const p = Bun.spawn([bin, "thread", "start", project, PROMPT, "--title", "e2e harness throwaway", "--provider", "claudeAgent", "--model", "claude-haiku-5-5", "--json"], { stdout: "pipe", stderr: "pipe" });
  const [out, err, rc] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text(), p.exited]);
  const id = rc === 0 ? /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/.exec(out)?.[0] : undefined;
  if (!id) throw new Error(`thread start failed (rc ${rc}): ${err.trim() || out.trim()}`);
  return id;
}
