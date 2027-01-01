'use strict';

const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { resolveBash } = require('./helpers.js');

const FOLDER = 'Himmel';
const MARKER = '.himmel';
const lib = path.join(__dirname, '..', '..', 'lib');

const isDir = (p) => Boolean(fs.statSync(p, { throwIfNoEntry: false })?.isDirectory());

function knownVaults({ home = os.homedir(), platform = process.platform, env = process.env } = {}) {
  const list = platform === 'darwin'
    ? path.join(home, 'Library', 'Application Support', 'obsidian', 'obsidian.json')
    : path.join(env.XDG_CONFIG_HOME || path.join(home, '.config'), 'obsidian', 'obsidian.json');
  let vaults;
  try { vaults = Object.values(JSON.parse(fs.readFileSync(list, 'utf8')).vaults); } catch { return []; }
  return vaults
    .filter((v) => v && typeof v.path === 'string' && isDir(v.path))
    .sort((a, b) => (b.ts || 0) - (a.ts || 0))
    .map((v) => ({ name: path.basename(v.path), path: v.path }));
}

function isStampedLunaVault(vaultPath) {
  const stampFile = path.join(vaultPath, '.vault-template.json');
  let raw;
  try {
    raw = fs.readFileSync(stampFile, 'utf8');
  } catch (_e) {
    return false;
  }
  try {
    const obj = JSON.parse(raw);
    return Boolean(obj) && obj.template === 'luna-second-brain';
  } catch (_e) {
    return false;
  }
}

function ownFolder(vault, name = FOLDER) {
  if (!path.isAbsolute(vault) || !isDir(vault)) return { error: `there is no folder ${vault}` };
  if (!/^[^./\\\p{Cc}][^/\\\p{Cc}]*$/u.test(name)) return { error: `"${name}" cannot be the name of a folder` };
  if (isStampedLunaVault(vault)) return { folder: vault, state: 'template' };
  const folder = path.join(vault, name);
  if (!fs.lstatSync(folder, { throwIfNoEntry: false })) return { folder, state: 'new' };
  if (isDir(folder) && fs.existsSync(path.join(folder, MARKER))) return { folder, state: 'ours' };
  return { folder, state: 'taken', error: `${folder} is there already and is not Himmel's. Nothing was written. Choose another folder name` };
}

const projectSettings = (project) => path.join(project, '.claude', 'settings.local.json');

function connectedFolder(project) {
  let folder;
  try { folder = JSON.parse(fs.readFileSync(projectSettings(project), 'utf8')).env.LUNA_VAULT_PATH; } catch { return null; }
  return typeof folder === 'string' ? folder : null;
}

const script = (name, args) => spawnSync(resolveBash(), [path.join(lib, name), ...args], { stdio: 'inherit' }).status === 0;

function connect(project, vault, name) {
  const own = ownFolder(vault, name);
  if (own.error) return own;
  if (own.state === 'new') {
    fs.mkdirSync(own.folder);
    fs.writeFileSync(path.join(own.folder, MARKER), '');
  }
  if (!script('wire-luna-vault.sh', [projectSettings(project), own.folder])) return { error: `the project ${project} could not be connected` };
  return own;
}

function disconnect(project) {
  const folder = connectedFolder(project);
  if (!folder) return { folder: null };
  const settings = projectSettings(project);
  if (!script('unwire-pretooluse-hooks.sh', ['--sessionend', settings]) || !script('unwire-luna-vault.sh', [settings])) {
    return { error: `the project ${project} could not be disconnected` };
  }
  return { folder };
}

function searchName(vault) {
  const slug = path.basename(vault).toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '') || 'notes';
  return `${slug}-${crypto.createHash('sha256').update(vault).digest('hex').slice(0, 6)}`;
}

function addToSearch(vault) {
  return spawnSync(resolveBash(), ['-c', '. "$1" && qmd_register_collection "$2" "$3"', 'vault-search', path.join(lib, 'qmd-bin.sh'), vault, searchName(vault)],
    { stdio: 'inherit' }).status === 0;
}

module.exports = { isStampedLunaVault, knownVaults, ownFolder, connect, disconnect, connectedFolder, searchName, addToSearch };
