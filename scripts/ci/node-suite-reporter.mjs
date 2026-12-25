// scripts/ci/node-suite-reporter.mjs — a node:test reporter that writes one JSON
// line per test:pass or test:fail event, for scripts/ci/js-suite-manifest.mjs:
//   {"file","name","nesting","fail","skip","todo","kind"}
// It fails the run when a test file did not report the end of its run, when no
// file reported its start, and when it cannot read an event.
//
//   node --test --test-reporter=./scripts/ci/node-suite-reporter.mjs \
//        --test-reporter-destination=<file> \
//        --test-reporter=spec --test-reporter-destination=stdout <globs>

import { resolve } from 'node:path';

function line(event) {
  if (!event || (event.type !== 'test:pass' && event.type !== 'test:fail')) return '';
  const d = event.data;
  if (!d || typeof d.file !== 'string') return '';
  return JSON.stringify({
    file: d.file,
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
  for await (const event of source) {
    const out = line(event);
    if (out) yield out;
    const d = event?.data;
    if (typeof d?.file !== 'string') continue;
    const file = resolve(d.file);
    if (event.type === 'test:summary') finished.add(file);
    if (event.type === 'test:enqueue' && d.nesting === 0 && resolve(d.name) === file) started.add(file);
  }
  if (started.size === 0) {
    process.exitCode = 1;
    console.error('node-suite-reporter: no test file reported its start');
  }
  for (const file of started) {
    if (finished.has(file)) continue;
    process.exitCode = 1;
    console.error(`node-suite-reporter: ${file} did not report the end of its run`);
  }
}
