'use strict';

const { spawnSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const SH = path.join(__dirname, 'config-audit.sh');

function run(args, script) {
  if (!fs.existsSync(SH)) return '';
  const r = spawnSync('bash', [SH, ...args, '--script', script, '--pid', String(process.pid)],
    { encoding: 'utf8', timeout: 30000, stdio: ['ignore', 'pipe', 'pipe'] });
  if (r.status !== 0) {
    process.stderr.write(`config-audit: WARN: ${args[0]} for ${args[args.length > 2 ? 2 : 1]} failed\n`);
    return '';
  }
  return (r.stdout || '').trim();
}

const pre = (file, script) => run(['pre', file], script);
const post = (id, file, action, script) => { run(['post', id || '', file, action], script); };

module.exports = { pre, post };
