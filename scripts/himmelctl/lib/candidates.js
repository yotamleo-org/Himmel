// The one enumerator of known projects (candidates), and the given-scopes findings the doctor prints.
//   node candidates.js list
//   node candidates.js findings <himmel root> <cwd>     one {sev,msg,remedy} JSON object per line
'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { primaryCheckoutRoot, resolveBash } = require('./helpers.js');
const stateLib = require('./state.js');

function readJsonFile(file, warn) {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (e) {
    if (e.code !== 'ENOENT' && warn) warn(`cannot read ${file}: ${e.message}`);
    return null;
  }
}

function candidates({ env = process.env, warn } = {}) {
  const home = env.HOME || os.homedir();
  const registry = readJsonFile(env.HANDOVER_REGISTRY || path.join(home, '.claude', 'handover', 'registry.json'), warn);
  const claudeJson = readJsonFile(env.WORKSPACE_TRUST_CONFIG || path.join(home, '.claude.json'), warn);
  const raw = [
    ...Object.values((registry && registry.repos) || {}).map((r) => r && r.path),
    ...Object.keys((claudeJson && claudeJson.projects) || {}),
  ];
  const out = new Set();
  for (const p of raw) {
    if (typeof p !== 'string' || p === '' || !fs.existsSync(p) || !fs.statSync(p).isDirectory()) continue;
    const primary = primaryCheckoutRoot(p);
    if (fs.existsSync(path.join(primary, '.git'))) out.add(fs.realpathSync(primary));
  }
  return [...out].sort();
}

function findings({ root, cwd }) {
  const installEngine = require('./install-engine.js');
  const { launchGuardVerdict } = require('./status-report.js');
  const rows = [];
  const add = (sev, msg, remedy = '') => rows.push({ sev, msg, remedy });
  const manifest = JSON.parse(fs.readFileSync(path.join(root, 'scripts', 'install', 'manifest.json'), 'utf8'));
  const itemIds = manifest.items
    .filter((it) => (it.unwire && it.unwire.type === 'wire') || (it.probe && it.probe.type === 'mcp-registered'))
    .map((it) => it.id);

  const listed = stateLib.listTargets();
  const listedPaths = new Set(listed.map((e) => e.path));
  add('INFO', listed.length ? `given project(s): ${listed.map((e) => e.path).join(', ')}` : 'no given projects');
  for (const e of listed) {
    if (!fs.existsSync(e.path)) {
      add('FAIL', `given project folder is gone: ${e.path}`, `himmelctl projects remove ${e.path}`);
      continue;
    }
    const guard = launchGuardVerdict(e.path);
    if (guard !== 'guarded') add('FAIL', `launch-guard refuses given project ${e.path}: ${guard.replace(/^refused:/, '')}`);
    const check = spawnSync(resolveBash(), [path.join(root, 'scripts', 'lib', 'station-env.sh'), 'check',
      path.join(e.path, '.claude', 'settings.local.json')], { encoding: 'utf8' });
    if (check.status !== 0) {
      add('WARN', `${e.path}: ${(check.stderr || '').trim() || `station-env.sh check exited ${check.status}`}`,
        `bash ${path.join(root, 'scripts', 'adopt.sh')} --scope project --target ${e.path}`);
    }
  }

  for (const dir of candidates({ warn: (m) => add('WARN', m) })) {
    if (listedPaths.has(dir)) continue;
    let wired;
    try {
      wired = installEngine.runUnwire({ repoRoot: root, itemIds, projectPath: dir }, { list: true });
    } catch (e) {
      add('WARN', `cannot read what is wired in ${dir}: ${e.message}`);
      continue;
    }
    const station = wired.filter((r) => r.station);
    if (station.length) {
      const where = [...new Set(station.map((r) => r.where))];
      const onlyRef = where.every((w) => !path.isAbsolute(w));
      add('WARN', onlyRef
        ? `unlisted project ${dir}: its default branch still carries old station items, so the removal has not merged (${where.join(', ')})`
        : `unlisted project ${dir} carries old station items (${where.join(', ')})`,
      `adopt it at project scope, or run himmelctl projects remove ${dir} and merge its change`);
    } else if (wired.length) {
      add('INFO', `unlisted project ${dir} carries only himmel's committed hook chain`);
    }
  }

  const here = fs.existsSync(cwd) ? fs.realpathSync(primaryCheckoutRoot(cwd)) : cwd;
  if (!listedPaths.has(here)) add('INFO', `not a given scope: ${here}`);
  return rows;
}

module.exports = { candidates, findings };

if (require.main === module) {
  const [verb, root, cwd] = process.argv.slice(2);
  if (verb === 'list') {
    console.log(candidates().join('\n'));
  } else if (verb === 'findings' && root && cwd) {
    for (const r of findings({ root, cwd })) console.log(JSON.stringify(r));
  } else {
    console.error('usage: candidates.js list | findings <himmel root> <cwd>');
    process.exitCode = 2;
  }
}
