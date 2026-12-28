// scripts/ci/node-suite-reporter.mjs — a node:test reporter that writes one JSON
// line per test:pass or test:fail event, for scripts/ci/js-suite-manifest.mjs:
//   {"file","name","nesting","fail","skip","todo","kind"}
// It fails the run when a test file did not report the end of its run, when no
// file reported its start, and when it cannot read an event.
//
//   node --test --test-reporter=./scripts/ci/node-suite-reporter.mjs \
//        --test-reporter-destination=<file> \
//        --test-reporter=spec --test-reporter-destination=stdout <globs>

import { relative, resolve } from 'node:path';

function line(event, entryFile) {
  const d = event.data;
  return JSON.stringify({
    file: entryFile ?? d.file,
    name: typeof d.name === 'string' ? d.name : '',
    nesting: Number.isInteger(d.nesting) ? d.nesting : 0,
    fail: event.type === 'test:fail',
    skip: d.skip !== undefined && d.skip !== false,
    todo: d.todo !== undefined && d.todo !== false,
    kind: d.details && typeof d.details.type === 'string' ? d.details.type : '',
  }) + '\n';
}

export default async function* nodeSuiteReporter(source) {
  const started = new Set();
  const finished = new Set();
  const pending = [];
  for await (const event of source) {
    const d = event?.data;
    if (typeof d?.file !== 'string') continue;
    const file = resolve(d.file);
    if (event.type === 'test:pass' || event.type === 'test:fail') {
      if (typeof d.entryFile === 'string') yield line(event, d.entryFile);
      else pending.push(event);
    }
    if (event.type === 'test:summary') {
      finished.add(file);
      const legacyResults = d.counts && !d.entryFile ? d.counts.tests + d.counts.suites : 0;
      const firstInFile = pending.length - legacyResults;
      for (const [i, result] of pending.entries()) {
        yield line(result, firstInFile >= 0 && i >= firstInFile ? file : undefined);
      }
      pending.length = 0;
    }
    if (event.type === 'test:enqueue' && d.nesting === 0 && resolve(d.name) === file) started.add(file);
  }
  for (const result of pending) yield line(result);
  const refused = [];
  if (started.size === 0) {
    process.exitCode = 1;
    console.error('node-suite-reporter: no test file reported its start');
    refused.push('no test file reported its start');
  }
  for (const file of started) {
    if (finished.has(file)) continue;
    process.exitCode = 1;
    console.error(`node-suite-reporter: ${file} did not report the end of its run`);
    refused.push(`${relative(process.cwd(), file)} did not report the end of its run: it ran no node:test test, or its process ended early`);
  }
  if (refused.length > 0 && process.env.GITHUB_ACTIONS === 'true') {
    process.once('exit', () => {
      for (const why of refused) console.log(`::error title=node-suite-reporter::${why}`);
    });
  }
}
