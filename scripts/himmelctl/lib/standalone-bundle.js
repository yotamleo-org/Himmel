'use strict';

const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');
const provLib = require('./provenance.js');

const BUNDLE_MARKER = 'himmel-standalone-uninstaller/1';

const BUNDLE_FILES_POSIX = [
  'scripts/uninstall.sh',
  'scripts/install/uninstall-manifest.tsv',
  'scripts/lib/provenance-read.sh',
  'scripts/lib/provenance-identity.sh',
  'scripts/lib/provenance.sh',
  'scripts/lib/canon-path.sh',
  'scripts/lib/config-audit.sh',
  'scripts/lib/env-copy-scope.cjs',
  'scripts/lib/load-dotenv.sh',
  'scripts/lib/qmd-bin.sh',
  'scripts/lib/qmd-bounded.sh',
  'scripts/lib/qmd-daemon-env.sh',
  'scripts/lib/unwire-statusline.sh',
  'scripts/lib/unwire-himmel-repo.sh',
  'scripts/lib/unwire-luna-vault.sh',
  'scripts/lib/unwire-handover-dir.sh',
  'scripts/lib/unwire-pretooluse-hooks.sh',
  'scripts/lib/wire-pretooluse-hooks.sh',
  'scripts/harnesses/codex.json',
  'scripts/lib/claude-config-dir.sh',
  'scripts/lib/settings-write.sh',
  'scripts/lib/unwire-hud-config.sh',
  'scripts/lib/unwire-user-claude-md.sh',
  'scripts/lib/unwire-hermes-guard.sh',
  'scripts/lib/station-facts-block.sh',
  'scripts/machine-setup/uninstall-plugins.sh',
  'docs/setup/settings-template.json',
  'docs/setup/user-scope-claude-md-template.md',
  'scripts/himmelctl/standalone.js',
  'scripts/himmelctl/lib/uninstall-wrapper.js',
  'scripts/himmelctl/lib/launcher.js',
  'scripts/himmelctl/lib/helpers.js',
  'scripts/himmelctl/lib/provenance.js',
  'VERSION',
];

function bundleDir() {
  return path.join(provLib.ledgerDir(), 'uninstall');
}

const HIMMELCTL_PREFIX = 'scripts/himmelctl/';
function destRel(rel) {
  return rel.startsWith(HIMMELCTL_PREFIX) ? rel.slice(HIMMELCTL_PREFIX.length) : rel;
}

function warn(msg) {
  console.error(`himmelctl: WARN: ${msg}`);
}

function readMarker(dir) {
  try {
    const raw = fs.readFileSync(path.join(dir, 'bundle.json'), 'utf8');
    return JSON.parse(raw);
  } catch (_e) {
    return null;
  }
}

function semverCompare(a, b) {
  const pa = String(a || '0.0.0').split('.').map((n) => parseInt(n, 10) || 0);
  const pb = String(b || '0.0.0').split('.').map((n) => parseInt(n, 10) || 0);
  for (let i = 0; i < 3; i++) {
    if (pa[i] !== pb[i]) return pa[i] < pb[i] ? -1 : 1;
  }
  return 0;
}

function readVersion(repoRoot) {
  try {
    return fs.readFileSync(path.join(repoRoot, 'VERSION'), 'utf8').replace(/[ \r\n]/g, '');
  } catch (_e) {
    return '';
  }
}

function gitHead(repoRoot) {
  const g = spawnSync('git', ['-C', repoRoot, 'rev-parse', 'HEAD'], { encoding: 'utf8' });
  return (!g.error && g.status === 0) ? g.stdout.trim() : null;
}

const STALE_SIBLING_MIN_AGE_MS = 5 * 60 * 1000;

function sweepStaleSiblings(parent, ownPid) {
  let entries;
  try {
    entries = fs.readdirSync(parent);
  } catch (_e) {
    return;
  }
  for (const name of entries) {
    const m = /^\.uninstall\.(tmp|old)-(\d+)$/.exec(name);
    if (!m || m[2] === String(ownPid)) continue;
    const full = path.join(parent, name);
    const meta = readMarker(full);
    if (!meta || meta.marker !== BUNDLE_MARKER) continue;
    try {
      const st = fs.statSync(full);
      if (Date.now() - st.mtimeMs < STALE_SIBLING_MIN_AGE_MS) continue;
    } catch (_e) {
      continue;
    }
    try {
      fs.rmSync(full, { recursive: true, force: true });
    } catch (e) {
      warn(`could not remove stale bundle sibling ${full} (${e.message})`);
    }
  }
}

function writeStandaloneBundle(repoRoot) {
  const dir = bundleDir();
  const parent = path.dirname(dir);
  const files = BUNDLE_FILES_POSIX;

  let st = null;
  try {
    st = fs.lstatSync(dir);
  } catch (e) {
    if (e.code !== 'ENOENT') { warn(`cannot stat ${dir} (${e.message})`); return false; }
  }
  let oldMeta = null;
  if (st) {
    if (st.isSymbolicLink()) {
      warn(`refusing to write standalone uninstaller bundle: ${dir} is a symlink (remove it first if you want himmelctl to manage it)`);
      return false;
    }
    if (typeof process.getuid === 'function' && st.uid !== process.getuid()) {
      warn(`refusing to write standalone uninstaller bundle: ${dir} is not owned by the current user`);
      return false;
    }
    oldMeta = readMarker(dir);
    if (!oldMeta || oldMeta.marker !== BUNDLE_MARKER) {
      warn(`refusing to overwrite ${dir} (not a himmelctl-managed bundle — move it aside first)`);
      return false;
    }
  }

  const incomingVersion = readVersion(repoRoot);
  const incomingFormat = 1;
  if (oldMeta) {
    const oldFormat = oldMeta.bundle_format || 0;
    if (oldFormat > incomingFormat || (oldFormat === incomingFormat && semverCompare(oldMeta.version, incomingVersion) > 0)) {
      warn(`standalone uninstaller ${oldMeta.version} is newer than this checkout ${incomingVersion || '(unknown)'}; left in place`);
      try {
        provLib.provRecord(['noop', 'tree', dir, '--scope', 'user', '--class', 'state',
          '--row', 'standalone-uninstaller', '--post-file', path.join(dir, 'bundle.json')]);
      } catch (e) { warn(`provenance ledger not updated (${e.message})`); }
      return false;
    }
  }

  const stage = path.join(parent, `.uninstall.tmp-${process.pid}`);
  try {
    fs.rmSync(stage, { recursive: true, force: true });
    fs.mkdirSync(stage, { recursive: true, mode: 0o700 });
    fs.chmodSync(stage, 0o700);
    for (const rel of files) {
      const src = path.join(repoRoot, rel);
      const dest = path.join(stage, destRel(rel));
      fs.mkdirSync(path.dirname(dest), { recursive: true, mode: 0o700 });
      fs.copyFileSync(src, dest);
      fs.chmodSync(dest, 0o600);
    }
  } catch (e) {
    try { fs.rmSync(stage, { recursive: true, force: true }); } catch (_e) { }
    warn(`failed to stage standalone uninstaller bundle (${e.message})`);
    return false;
  }

  const meta = {
    marker: BUNDLE_MARKER,
    bundle_format: incomingFormat,
    version: incomingVersion,
    himmel_head: gitHead(repoRoot),
    himmel_root: repoRoot,
    platform: process.platform,
    files,
    written: new Date().toISOString(),
  };
  const bundleJsonPath = path.join(stage, 'bundle.json');
  try {
    fs.writeFileSync(bundleJsonPath, JSON.stringify(meta, null, 2) + '\n', { mode: 0o600 });
    fs.chmodSync(bundleJsonPath, 0o600);
  } catch (e) {
    try { fs.rmSync(stage, { recursive: true, force: true }); } catch (_e) { }
    warn(`failed to write bundle.json (${e.message})`);
    return false;
  }

  const oldDirBackup = path.join(parent, `.uninstall.old-${process.pid}`);
  let movedOldAside = false;
  try {
    if (st) { fs.renameSync(dir, oldDirBackup); movedOldAside = true; }
    fs.renameSync(stage, dir);
    if (st) fs.rmSync(oldDirBackup, { recursive: true, force: true });
  } catch (e) {
    if (movedOldAside) {
      try { fs.renameSync(oldDirBackup, dir); } catch (_e) { }
    }
    warn(`failed to install standalone uninstaller bundle (${e.message})`);
    return false;
  }
  sweepStaleSiblings(parent, process.pid);

  try {
    if (oldMeta) {
      provLib.provRecord(['replace', 'tree', dir, '--pre-text', JSON.stringify(oldMeta),
        '--post-file', bundleJsonPath.replace(stage, dir), '--scope', 'user', '--class', 'state',
        '--row', 'standalone-uninstaller']);
    } else {
      provLib.provRecord(['create', 'tree', dir, '--pre-absent',
        '--post-file', path.join(dir, 'bundle.json'), '--scope', 'user', '--class', 'state',
        '--row', 'standalone-uninstaller']);
    }
  } catch (e) { warn(`provenance ledger not updated (${e.message})`); }

  return true;
}

module.exports = {
  BUNDLE_MARKER,
  BUNDLE_FILES_POSIX,
  bundleDir,
  writeStandaloneBundle,
};
