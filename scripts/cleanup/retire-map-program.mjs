#!/usr/bin/env node
// retire-map-program.mjs [--check] [project-dir | settings-file.json ...]: himmel-update runs this once per run.
// Takes out the plugin switch the install record says Himmel wrote (once per file), and the search hook and the server entry
// that still read as Himmel wrote them, in the user's settings and the projects Himmel knows. Keeps a copy of each file it changes.
import { createHash } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { isDeepStrictEqual } from 'node:util';
import { withSettingsLock } from '../lib/settings-lock.mjs';

const args = process.argv.slice(2);
const check = args[0] === '--check';
const places = check ? args.slice(1) : args;
const home = process.env.HOME || homedir();
const PLUGIN = 'graphify@himmel';
const HOOK_GROUP = {
  matcher: 'Grep|Glob',
  hooks: [{ type: 'command', command: 'command -v graphify >/dev/null 2>&1 && exec graphify hook-guard search; exit 0', timeout: 3 }],
};
const { UV_TOOL_BIN_DIR, XDG_BIN_HOME, XDG_DATA_HOME } = process.env;
const uvBinDir = UV_TOOL_BIN_DIR || XDG_BIN_HOME || (XDG_DATA_HOME ? join(XDG_DATA_HOME, '..', 'bin') : join(home, '.local', 'bin'));
const himmelServer = (s) => s?.command === `${uvBinDir}/graphify-mcp`
  && isDeepStrictEqual(s, { type: 'stdio', command: s.command, args: [], env: {} });
const run = `${new Date().toISOString().replace(/[-:]|\.\d+/g, '')}-${process.pid}`;
const allBackups = join(home, '.himmel', 'state', 'graphify-entries-backups');
const backups = join(allBackups, run);
const changed = [];
const failed = [];
const written = writtenByHimmel(join(process.env.HIMMEL_PROVENANCE_DIR || join(home, '.himmel'), 'provenance.jsonl'));

function realFile(file) {
  try { return realpathSync(file); } catch { return null; }
}

function writtenByHimmel(record) {
  const on = createHash('sha256').update('true').digest('hex');
  let rows = [];
  let lines;
  try { lines = readFileSync(record, 'utf8').split('\n'); } catch { return new Set(); }
  for (const line of lines) {
    let row;
    try { row = JSON.parse(line); } catch { continue; }
    if (row?.op === 'uninstall-begin') rows = [];
    const strippedAgain = row?.op === 'noop' && row.kind === 'json-key' && row.unit === '/enabledPlugins';
    if (strippedAgain) rows = rows.filter((r) => r.iid !== row.iid || r.path !== row.path);
    const installed = row?.op === 'register' && row.kind === 'plugin' && row.unit === PLUGIN && row.preexisted === false
      && row.writer !== 'himmel-update.sh';
    const switched = row?.op === 'create' && row.kind === 'json-key' && row.unit === `/enabledPlugins/${PLUGIN}` && row.post?.sha === on;
    if (installed || switched) rows.push(row);
  }
  return new Set(rows.map((r) => realFile(r.path)));
}

const copyIn = (dir, real) => join(dir, real.replace(/^[\\/]+|:/g, ''));

function goneOnce(real) {
  try { return readdirSync(allBackups).some((dir) => existsSync(copyIn(join(allBackups, dir), real))); } catch { return false; }
}

function replaceUnlessChanged(file, before, after) {
  const real = realpathSync(file);
  const mode = statSync(real).mode & 0o7777;
  const tmp = `${real}.${process.pid}.tmp`;
  const copy = copyIn(backups, real);
  mkdirSync(dirname(copy), { recursive: true, mode: 0o700 });
  writeFileSync(copy, before, { flag: 'wx', mode: 0o600 });
  try {
    writeFileSync(tmp, after, { flag: 'wx', mode: 0o600 });
    chmodSync(tmp, mode);
    if (readFileSync(real, 'utf8') !== before) throw new Error('another program changed it');
    renameSync(tmp, real);
  } catch (e) {
    rmSync(copy, { force: true });
    throw e;
  } finally {
    rmSync(tmp, { force: true });
  }
}

function withoutHimmelEntries(file, before) {
  const doc = JSON.parse(before);
  const groups = doc?.hooks?.PreToolUse;
  const kept = Array.isArray(groups) ? groups.filter((g) => !isDeepStrictEqual(g, HOOK_GROUP)) : groups;
  const real = realpathSync(file);
  const plugin = doc?.enabledPlugins?.[PLUGIN] === true && written.has(real) && !goneOnce(real);
  const server = file === onDemand && himmelServer(doc?.mcpServers?.graphify);
  if (!plugin && !server && kept?.length === groups?.length) return null;
  if (plugin) delete doc.enabledPlugins[PLUGIN];
  if (server) delete doc.mcpServers.graphify;
  if (kept?.length !== groups?.length) doc.hooks.PreToolUse = kept;
  const indent = before.match(/^[ \t]+(?=")/m)?.[0];
  const text = JSON.stringify(doc, null, indent) + (before.endsWith('\n') ? '\n' : '');
  return before.includes('\r\n') ? text.replaceAll('\n', '\r\n') : text;
}

const user = process.env.CLAUDE_USER_SETTINGS || join(process.env.CLAUDE_CONFIG_DIR || join(home, '.claude'), 'settings.json');
// a place is a settings file or a project folder; what is not there or cannot be read is passed over below
const files = places.flatMap((place) => [place, join(place, '.claude', 'settings.json'), join(place, '.claude', 'settings.local.json')]);
const onDemand = process.env.HIMMEL_MCP_ONDEMAND_FILE || join(home, '.config', 'himmel', 'mcp-on-demand.json');
for (const file of new Set([user, onDemand, ...files])) {
  try {
    if (withoutHimmelEntries(file, readFileSync(file, 'utf8')) === null) continue;
  } catch {
    continue;
  }
  try {
    if (!check) {
      await withSettingsLock(file, () => {
        const before = readFileSync(file, 'utf8');
        const after = withoutHimmelEntries(file, before);
        if (after === null) return;
        replaceUnlessChanged(file, before, after);
        changed.push(file);
      });
    } else changed.push(file);
  } catch (e) {
    failed.push(`${file} (${e.code || e.message})`);
  }
}

if (changed.length) {
  console.log(`==> attention: Himmel no longer uses graphify; what Himmel wrote for it ${check ? 'would go' : 'is gone'} from ${changed.join(', ')}`
    + `${check ? '' : `; the files as they were: ${backups}`}; the program and every map folder stay (to remove the program: uv tool uninstall graphifyy)`);
}
if (failed.length) console.log(`==> attention: a graphify entry Himmel wrote is still there, the next update tries again: ${failed.join(', ')}`);
