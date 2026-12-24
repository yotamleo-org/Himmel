'use strict';

const { spawnSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const SH = path.join(__dirname, 'config-audit.sh');

function relayNote(stderr) {
  for (const line of String(stderr || '').split('\n')) {
    if (line.startsWith('config-audit: .env left out ')) process.stderr.write(line + '\n');
  }
}

function run(args, script) {
  if (!fs.existsSync(SH)) return '';
  const r = spawnSync('bash', [SH, ...args, '--script', script, '--pid', String(process.pid)],
    { encoding: 'utf8', timeout: 30000, stdio: ['ignore', 'pipe', 'pipe'] });
  if (r.status !== 0) {
    process.stderr.write(`config-audit: WARN: ${args[0]} for ${args[args.length > 2 ? 2 : 1]} failed\n`);
    return '';
  }
  relayNote(r.stderr);
  return (r.stdout || '').trim();
}

const pre = (file, script) => run(['pre', file], script);
const post = (id, file, action, script) => { run(['post', id || '', file, action], script); };

function strict(file, args) {
  if (!fs.existsSync(SH)) throw new Error(`config-audit: ${SH} is missing`);
  const r = spawnSync('bash', [SH, ...args, '--pid', String(process.pid)], {
    encoding: 'utf8', timeout: 30000, stdio: ['ignore', 'pipe', 'pipe'],
    env: {
      ...process.env,
      HIMMEL_CONFIG_DIR: path.dirname(file),
      PATH: [process.env.PATH, path.dirname(process.execPath), '/usr/bin', '/bin'].filter(Boolean).join(path.delimiter),
    },
  });
  if (r.status !== 0) {
    const why = r.status === 75 ? 'another writer holds the lock' : (r.stderr || '').trim();
    throw new Error(`config-audit: ${args[0]} failed for ${file}: ${why}`);
  }
  relayNote(r.stderr);
  return (r.stdout || '').trim();
}

const lock = (file) => { strict(file, ['lock', file]); };
const unlock = (file) => { strict(file, ['unlock', file]); };

function preStrict(file, script) {
  const id = strict(file, ['pre', file, '--script', script]);
  if (!id) throw new Error(`config-audit: no backup id for ${file}`);
  return id;
}

function postStrict(file, script, id, action = 'write') {
  try {
    strict(file, ['post', id, file, action, '--script', script]);
    return { ok: true, reason: '' };
  } catch (e) {
    return { ok: false, reason: e.message };
  }
}

module.exports = { pre, post, lock, unlock, preStrict, postStrict };
