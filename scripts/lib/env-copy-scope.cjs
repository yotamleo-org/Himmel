'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');

function real(p) {
  const r = path.resolve(p);
  try { return fs.realpathSync(r); } catch { return path.dirname(r) === r ? r : path.join(real(path.dirname(r)), path.basename(r)); }
}

function under(p, root) {
  const rel = path.relative(root, p);
  return rel !== '' && rel !== '..' && !rel.startsWith('..' + path.sep) && !path.isAbsolute(rel);
}

function leftOut(envFile, backupDir, env = process.env) {
  if (!envFile || !fs.existsSync(envFile)) return false;
  const named = env.HIMMEL_CONFIG_AUDIT_ENV_FILE;
  if (named && real(named) === real(envFile)) return false;
  let account = '';
  try { account = os.userInfo().homedir; } catch {}
  const home = env.HOME || account;
  const inTemp = under(real(backupDir), real(os.tmpdir()));
  if (!inTemp && (!account || real(home) === real(account))) return false;
  return !home || !under(real(envFile), real(home));
}

function note(envFile) {
  const p = String(envFile).replace(/[\x00-\x1f\x7f]/g, '?');
  return `config-audit: .env left out of this backup (${p} is not under HOME). To include it, set HIMMEL_CONFIG_AUDIT_ENV_FILE=${p}`;
}

module.exports = { leftOut, note };

if (require.main === module) {
  const [envFile, backupDir] = process.argv.slice(2);
  if (!leftOut(envFile, backupDir)) process.exit(1);
  console.log(note(envFile));
}
