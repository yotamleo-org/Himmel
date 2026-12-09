// scripts/ci-orchestrator/src/cli.ts
// The CLI command surface (state | tick | daemon | measure); runCli is pure over an injected IO object, so `state` on an empty ledger prints `{}`.
// `tick`, `daemon` and `measure` report the unconfigured-wiring boundary rather than firing fake work (`measure` belongs to the unbuilt P0 harness).
import { readState, type JobState } from "./ledger.js";

export type CliIo = {
  out: (s: string) => void;
  err: (s: string) => void;
  env: Record<string, string | undefined>;
  ledgerPath?: string;
};

const USAGE = "usage: ci-orchestrator <state|tick|daemon|measure>";

export async function runCli(argv: string[], io: CliIo): Promise<number> {
  const cmd = argv[0];
  switch (cmd) {
    case "state": {
      const state = readState(io.env, io.ledgerPath);
      const obj: Record<string, JobState> = {};
      for (const [id, js] of state) obj[id] = js;
      io.out(JSON.stringify(obj));
      return 0;
    }
    case "tick":
    case "daemon":
      io.err(
        `ci-orchestrator ${cmd}: requires production lane + discovery wiring ` +
          `(HIMMEL_CI_* env + registered adapters). See docs/internals/ci-orchestrator.md. ` +
          `Not configured in this environment.`,
      );
      return 2;
    case "measure":
      io.err(
        "ci-orchestrator measure: the baseline measurement is a P0 deliverable " +
          "(baseline shell harness) and is not built yet. See docs/internals/ci-orchestrator.md.",
      );
      return 2;
    default:
      io.err(cmd ? `ci-orchestrator: unknown command '${cmd}'\n${USAGE}` : USAGE);
      return 1;
  }
}
