#!/usr/bin/env node
'use strict';

const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

function accountHome() {
  const [major, minor] = String(process.versions.bun || '').split('.').map(Number);
  if (major === 1 && minor < 5) {
    try {
      const uid = String(process.getuid());
      const row = fs.readFileSync('/etc/passwd', 'utf8').split('\n').map((l) => l.split(':')).find((f) => f[2] === uid);
      if (row && row[5]) return row[5];
    } catch {}
  }
  return os.userInfo().homedir;
}

function policyHome() {
  if (process.env.HIMMEL_POLICY_FOLLOWS_HOME === '1') {
    const gate = spawnSync('bash', [path.join(__dirname, 'config-seam-gate.sh')], { stdio: 'ignore' });
    if (gate.status === 0 && process.env.HOME) return process.env.HOME;
    process.stderr.write('policy-home: WARN: HIMMEL_POLICY_FOLLOWS_HOME refused; using the account home\n');
  }
  const home = accountHome();
  if (!home) throw new Error('missing policy home');
  return home;
}

function policyConfigPath() {
  return path.join(policyHome(), '.himmel', 'config.json');
}

module.exports = { accountHome, policyHome, policyConfigPath };

if (require.main === module) {
  if (process.argv[2] !== 'path') {
    process.stderr.write('usage: policy-home.cjs path\n');
    process.exit(2);
  }
  process.stdout.write(`${policyConfigPath()}\n`);
}
