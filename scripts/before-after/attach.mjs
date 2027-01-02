#!/usr/bin/env node
import { spawnSync } from 'node:child_process';
import { copyFileSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { basename, join } from 'node:path';

const USAGE = `usage: node scripts/before-after/attach.mjs <pull request number> <ticket> [folder of the recording]

Puts a recording made with \`before-after run\` on the pull request, and on the Jira ticket too when
\`himmelctl config set jira.attachProof on\` was said.`;

const { envOrConf } = createRequire(import.meta.url)('../himmelctl/lib/behaviour-config.js');
const [pr, ticket, folder = 'before-after-out'] = process.argv.slice(2);
if (!/^[1-9][0-9]*$/.test(pr ?? '') || !/^[A-Z][A-Z0-9]+-[0-9]+$/.test(ticket ?? '')) {
  console.error(USAGE);
  process.exit(2);
}

function run(program, args) {
  const { status, error } = spawnSync(program, args, { stdio: 'inherit' });
  if (error) console.error(`attach: ${program} cannot run: ${error.message}`);
  if (status !== 0) process.exit(1);
}

function scanWholeFiles(copies) {
  run('gitleaks', ['dir', '--no-banner', '--redact', '--log-level', 'error', copies]);
}

function namedBySide(copies) {
  return JSON.parse(readFileSync(join(folder, 'record.json'), 'utf8')).items.map(({ file, side }) => {
    const copy = join(copies, `${side === 'both' ? 'before-after' : side}-${basename(file)}`);
    copyFileSync(join(folder, file), copy);
    return copy;
  });
}

run('before-after', ['attach', '--pr', pr, '--out', folder]);

if (!['on', '1', 'true'].includes(envOrConf('JIRA_ATTACH_PROOF').trim().toLowerCase())) {
  console.log(`${ticket} gets no copy: jira.attachProof is off.`);
} else {
  const copies = mkdtempSync(join(tmpdir(), 'attach-'));
  process.on('exit', () => rmSync(copies, { recursive: true, force: true }));
  const files = namedBySide(copies);
  scanWholeFiles(copies);
  const jira = process.env.HIMMELCTL_JIRA_CLI || join(import.meta.dirname, '../jira/dist/index.js');
  run(process.execPath, [jira, 'attach', ticket, ...files]);
}
