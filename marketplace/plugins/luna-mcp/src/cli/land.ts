#!/usr/bin/env node
import { realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { approveGroup, landDepsFromEnv, listGroups, rejectGroup, runOnce, showGroup } from "../land/run.js";

const USAGE = "usage: luna-land run [--dry-run] | list | show <id> | approve <id> <hash> | reject <id>";

export async function main(argv: readonly string[], env: NodeJS.ProcessEnv): Promise<number> {
  const [command, first, second] = argv;
  const shaped =
    (command === "run" && (argv.length === 1 || (argv.length === 2 && first === "--dry-run"))) ||
    (command === "list" && argv.length === 1) ||
    ((command === "show" || command === "reject") && argv.length === 2) ||
    (command === "approve" && argv.length === 3);
  if (!shaped) {
    process.stderr.write(`${USAGE}\n`);
    return 2;
  }
  const deps = await landDepsFromEnv(env);
  if (command === "run") {
    const report = await runOnce(deps, { dryRun: first === "--dry-run" });
    process.stdout.write(`${JSON.stringify(report)}\n`);
  } else if (command === "list") {
    process.stdout.write(`${await listGroups(deps)}\n`);
  } else if (command === "show") {
    process.stdout.write(`${await showGroup(deps, first as string)}\n`);
  } else if (command === "approve") {
    await approveGroup(deps, first as string, second as string);
    process.stdout.write("approved: the next run lands it\n");
  } else {
    await rejectGroup(deps, first as string);
    process.stdout.write("rejected\n");
  }
  return 0;
}

function isMain(): boolean {
  try {
    return Boolean(process.argv[1]) && realpathSync(process.argv[1] as string) === realpathSync(fileURLToPath(import.meta.url));
  } catch {
    return false;
  }
}

if (isMain()) {
  main(process.argv.slice(2), process.env).then(
    (code) => {
      process.exitCode = code;
    },
    (e: unknown) => {
      process.stderr.write(`luna-land: ${e instanceof Error ? e.message : "error"}\n`);
      process.exitCode = 1;
    },
  );
}
