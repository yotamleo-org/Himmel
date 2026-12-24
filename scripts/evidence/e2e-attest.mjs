#!/usr/bin/env node
// standalone-cli: ci — e2e-attest.mjs <report.json> <head sha> <run id> <run attempt> > e2e-attest.json
import { readFileSync, realpathSync } from "node:fs";
import { relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export function attest(report, root, head, runId, runAttempt) {
  const tests = [];
  const walk = (suite, titles) => {
    for (const spec of suite.specs ?? []) {
      const path = relative(root, resolve(report.config.rootDir, spec.file));
      if (path.startsWith("..")) throw new Error(`spec outside the workspace: ${path}`);
      for (const t of spec.tests) {
        tests.push({
          spec: path,
          title: [...titles, spec.title].join(" > "),
          expected_status: t.expectedStatus,
          statuses: t.results.map((r) => r.status),
        });
      }
    }
    for (const child of suite.suites ?? []) walk(child, [...titles, child.title]);
  };
  for (const file of report.suites) walk(file, []);
  return { schema: 3, head_sha: head, run_id: runId, run_attempt: runAttempt, tests };
}

export function passes(attestation, spec, title) {
  const found = attestation.tests.filter((t) => t.spec === spec && t.title === title);
  return found.length === 1 && found[0].expected_status === "passed"
    && found[0].statuses.length === 1 && found[0].statuses[0] === "passed";
}

function main(args) {
  const [file, head, runId, runAttempt] = args;
  if (args.length !== 4 || !/^[0-9a-f]{40}$/.test(head) || !/^[1-9][0-9]*$/.test(runId) || !/^[1-9][0-9]*$/.test(runAttempt)) {
    throw new Error("usage: e2e-attest.mjs <report.json> <head sha> <run id> <run attempt>");
  }
  const root = process.env.GITHUB_WORKSPACE || process.cwd();
  const report = JSON.parse(readFileSync(file, "utf8"));
  process.stdout.write(`${JSON.stringify(attest(report, root, head, Number(runId), Number(runAttempt)))}\n`);
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    main(process.argv.slice(2));
  } catch (e) {
    process.stderr.write(`e2e-attest: ${e.message}\n`);
    process.exit(2);
  }
}
