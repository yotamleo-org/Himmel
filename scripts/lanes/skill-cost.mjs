// scripts/lanes/skill-cost.mjs
// measure the UNCAPPED skill-routing listing. Claude
// Code applies its context-dependent cap later; `/context` remains the only
// authority for the post-cap figure.
// Exit codes: 0 = complete scan, 2 = usage/runtime error, 3 = scan completed
// but one or more paths were skipped (EACCES/EPERM/ELOOP) - the totals are
// understated; see `skipped` in --json or the table's `skipped` column.
import { execFileSync } from 'node:child_process';
import {
  existsSync,
  readdirSync,
  readFileSync,
  realpathSync,
  statSync,
} from 'node:fs';
import { fileURLToPath } from 'node:url';
import { homedir } from 'node:os';
import {
  basename,
  dirname,
  extname,
  join,
  resolve,
  sep,
} from 'node:path';
function isMain(importMetaUrl) {
  try {
    return process.argv[1] && realpathSync(fileURLToPath(importMetaUrl)) === realpathSync(process.argv[1]);
  } catch {
    return false;
  }
}

const ROUTING_TEXT_CAP = 1536;
const CHARS_PER_TOKEN = 3.54;
const PLUGIN_SCAN_MAX_DEPTH = 6;
const PLUGIN_SKILLS_SCOPE = 'plugin-skills';
const SCOPES = [
  PLUGIN_SKILLS_SCOPE,
  'project-commands',
  'project-skills',
  'user-commands',
  'user-skills',
];
const UNCAPPED_CAVEAT = 'UNCAPPED listing size; `/context` is the only authority for the post-cap figure.';

const compareText = (a, b) => (a < b ? -1 : a > b ? 1 : 0);

const IGNORABLE_FS_ERROR_CODES = new Set(['ENOENT', 'ENOTDIR', 'EACCES', 'EPERM', 'ELOOP']);
const isIgnorableFsError = (error) => IGNORABLE_FS_ERROR_CODES.has(error?.code);
const SURFACED_SKIP_CODES = new Set(['EACCES', 'EPERM', 'ELOOP']);
const isSurfacedSkip = (error) => SURFACED_SKIP_CODES.has(error?.code);

function directoryEntries(path, scope, skipped) {
  try {
    return readdirSync(path, { withFileTypes: true });
  } catch (error) {
    if (isIgnorableFsError(error)) {
      if (isSurfacedSkip(error)) skipped.push({ path: resolve(path), code: error.code, scope });
      return [];
    }
    throw error;
  }
}

function statThroughLink(path, scope, skipped, options) {
  try {
    return statSync(path, options);
  } catch (error) {
    if (isIgnorableFsError(error)) {
      if (isSurfacedSkip(error)) skipped.push({ path: resolve(path), code: error.code, scope });
      return null;
    }
    throw error;
  }
}

function isDirectoryEntry(entry, path, scope, skipped) {
  if (entry.isDirectory()) return true;
  return entry.isSymbolicLink() && statThroughLink(path, scope, skipped)?.isDirectory() === true;
}

function isFileEntry(entry, path, scope, skipped) {
  if (entry.isFile()) return true;
  return entry.isSymbolicLink() && statThroughLink(path, scope, skipped)?.isFile() === true;
}

function decodeScalar(value) {
  const trimmed = value.trim();
  if (trimmed.length >= 2 && trimmed.startsWith('"') && trimmed.endsWith('"')) {
    try {
      return JSON.parse(trimmed);
    } catch {
      return trimmed.slice(1, -1);
    }
  }
  if (trimmed.length >= 2 && trimmed.startsWith("'") && trimmed.endsWith("'")) {
    return trimmed.slice(1, -1).replaceAll("''", "'");
  }
  return trimmed;
}

export function readSkillFrontmatter(markdown) {
  const frontmatter = markdown.match(/^﻿?---[ \t]*\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)/)?.[1];
  const fields = { name: '', description: '', whenToUse: '', disableModelInvocation: false };
  if (frontmatter === undefined) return fields;

  const lines = frontmatter.split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    if (/^disable-model-invocation\s*:\s*["']?true["']?\s*$/.test(lines[i])) {
      fields.disableModelInvocation = true;
      continue;
    }
    const match = lines[i].match(/^(name|description|when_to_use)\s*:\s*(.*)$/);
    if (!match) continue;

    const [, yamlKey, first] = match;
    const parts = [];
    if (!/^[>|][+-]?$/.test(first.trim()) && first.trim()) parts.push(first.trim());

    while (i + 1 < lines.length) {
      const next = lines[i + 1];
      if (next.trim() === '') {
        i++;
        continue;
      }
      if (!/^[ \t]+/.test(next)) break;
      parts.push(next.trim());
      i++;
    }

    const key = yamlKey === 'when_to_use' ? 'whenToUse' : yamlKey;
    fields[key] = decodeScalar(parts.join(' ').replace(/\s+/g, ' ').trim());
  }
  return fields;
}

export function makeEntry(scope, markdownPath, fallbackName, symlinked, skipped) {
  let buf;
  try {
    buf = readFileSync(markdownPath);
  } catch (error) {
    if (isIgnorableFsError(error)) {
      skipped.push({ path: resolve(markdownPath), code: error.code, scope });
      return null;
    }
    throw error;
  }
  const markdown = buf.toString('utf8');
  const frontmatter = readSkillFrontmatter(markdown);
  const name = frontmatter.name || fallbackName;
  const routingText = `${frontmatter.description} ${frontmatter.whenToUse}`;
  const countedRoutingChars = Math.min(routingText.length, ROUTING_TEXT_CAP);
  return {
    scope,
    name,
    description: frontmatter.description,
    whenToUse: frontmatter.whenToUse,
    modelInvocable: !frontmatter.disableModelInvocation,
    chars: name.length + 2 + routingText.length,
    routingChars: routingText.length,
    countedRoutingChars,
    truncated: routingText.length > ROUTING_TEXT_CAP,
    bodyBytes: buf.length,
    symlinked,
    path: resolve(markdownPath),
  };
}

function scanSkillDirectory(root, scope, skipped) {
  const entries = [];
  for (const entry of directoryEntries(root, scope, skipped)) {
    const entryPath = join(root, entry.name);
    if (!isDirectoryEntry(entry, entryPath, scope, skipped)) continue;
    const skillMd = join(entryPath, 'SKILL.md');
    if (statThroughLink(skillMd, scope, skipped)?.isFile() !== true) continue;
    const skillEntry = makeEntry(scope, skillMd, entry.name, entry.isSymbolicLink(), skipped);
    if (skillEntry) entries.push(skillEntry);
  }
  return entries;
}

function scanCommands(root, scope, skipped) {
  const entries = [];
  for (const entry of directoryEntries(root, scope, skipped)) {
    if (extname(entry.name).toLowerCase() !== '.md') continue;
    const entryPath = join(root, entry.name);
    if (!isFileEntry(entry, entryPath, scope, skipped)) continue;
    const commandEntry = makeEntry(scope, entryPath, basename(entry.name, extname(entry.name)), entry.isSymbolicLink(), skipped);
    if (commandEntry) entries.push(commandEntry);
  }
  return entries;
}

function findPluginSkillDirectories(root, skipped) {
  const skillDirectories = [];
  const visited = new Set();

  function walk(path, depth) {
    const pathStat = statThroughLink(path, PLUGIN_SKILLS_SCOPE, skipped, { bigint: true });
    if (!pathStat?.isDirectory()) return;
    const identity = `${pathStat.dev}:${pathStat.ino}`;
    if (visited.has(identity)) return;
    visited.add(identity);

    for (const entry of directoryEntries(path, PLUGIN_SKILLS_SCOPE, skipped)) {
      if (entry.name.startsWith('temp_git_')) continue;
      const entryPath = join(path, entry.name);
      if (!isDirectoryEntry(entry, entryPath, PLUGIN_SKILLS_SCOPE, skipped)) continue;
      if (entry.name === 'skills') {
        skillDirectories.push(entryPath);
        continue;
      }
      if (depth < PLUGIN_SCAN_MAX_DEPTH) walk(entryPath, depth + 1);
    }
  }

  walk(root, 0);
  return skillDirectories;
}

export function pluginCacheOf(path) {
  const parts = resolve(path).split(sep);
  for (let i = 0; i + 4 < parts.length; i++) {
    if (parts[i] === 'plugins' && parts[i + 1] === 'cache') return { marketplace: parts[i + 2], plugin: parts[i + 3], version: parts[i + 4] };
  }
  return null;
}

export function installApplies(install, cwd) {
  return install?.scope === 'user' || Boolean(cwd && install?.projectPath === cwd);
}

export function runtimeNamesOf(configDir, cwd) {
  const out = new Map();
  try {
    const doc = JSON.parse(readFileSync(join(configDir, 'plugins', 'installed_plugins.json'), 'utf8'));
    for (const [id, installs] of Object.entries(doc.plugins ?? {})) {
      for (const i of Array.isArray(installs) ? installs : []) {
        if (!installApplies(i, cwd) || typeof i?.installPath !== 'string') continue;
        try {
          const name = JSON.parse(readFileSync(join(i.installPath, '.claude-plugin', 'plugin.json'), 'utf8'))?.name;
          if (typeof name === 'string' && name) { out.set(id, name); break; }
        } catch {}
      }
    }
  } catch {}
  return out;
}

export function scanCommandTrees(configDir, skipped = []) {
  const root = join(resolve(configDir), 'skills');
  let trees;
  try {
    trees = readdirSync(root, { withFileTypes: true });
  } catch {
    return null;
  }
  const entries = [];
  for (const tree of trees) {
    for (const e of scanCommands(join(root, tree.name, 'commands'), 'skills-dir-commands', skipped)) entries.push({ ...e, tree: tree.name });
  }
  return entries;
}

function readJson(path) {
  try {
    return JSON.parse(readFileSync(path, 'utf8'));
  } catch {
    return null;
  }
}

function enabledInstalls(configDir, cwd) {
  const enabled = new Set();
  for (const path of [join(configDir, 'settings.json'), join(cwd, '.claude', 'settings.json')]) {
    for (const [id, on] of Object.entries(readJson(path)?.enabledPlugins ?? {})) {
      if (on === true) enabled.add(id);
      else if (on === false) enabled.delete(id);
    }
  }
  const installs = [];
  for (const [id, list] of Object.entries(readJson(join(configDir, 'plugins', 'installed_plugins.json'))?.plugins ?? {})) {
    if (!enabled.has(id)) continue;
    const install = (Array.isArray(list) ? list : []).find((i) => installApplies(i, cwd) && typeof i?.installPath === 'string');
    if (install) installs.push({ name: id.split('@')[0], path: install.installPath });
  }
  return installs;
}

function scanInstalledPlugin(path, name, skipped) {
  const entries = [
    ...scanSkillDirectory(join(path, 'skills'), PLUGIN_SKILLS_SCOPE, skipped),
    ...scanCommands(join(path, 'commands'), 'plugin-commands', skipped),
  ];
  const rootSkill = join(path, 'SKILL.md');
  if (statThroughLink(rootSkill, PLUGIN_SKILLS_SCOPE, skipped)?.isFile() === true) {
    const entry = makeEntry(PLUGIN_SKILLS_SCOPE, rootSkill, name, false, skipped);
    if (entry) entries.push(entry);
  }
  return entries;
}

export function scanSkillCosts(options = {}) {
  const cwd = resolve(options.cwd ?? process.cwd());
  const configDir = resolve(options.configDir ?? join(homedir(), '.claude'));
  const skipped = [];
  const entries = [
    ...scanSkillDirectory(join(configDir, 'skills'), 'user-skills', skipped),
    ...scanCommands(join(configDir, 'commands'), 'user-commands', skipped),
    ...scanSkillDirectory(join(cwd, '.claude', 'skills'), 'project-skills', skipped),
    ...scanCommands(join(cwd, '.claude', 'commands'), 'project-commands', skipped),
  ];
  if (options.installed) {
    for (const { name, path } of enabledInstalls(configDir, cwd)) entries.push(...scanInstalledPlugin(path, name, skipped));
  } else {
    for (const skillsDir of findPluginSkillDirectories(join(configDir, 'plugins'), skipped)) {
      entries.push(...scanSkillDirectory(skillsDir, PLUGIN_SKILLS_SCOPE, skipped));
    }
  }

  return {
    entries: entries.sort((a, b) => (
      compareText(a.scope, b.scope)
      || compareText(a.name, b.name)
      || compareText(a.path, b.path)
    )),
    skipped,
  };
}

export function scanRepoListing(repoRoot) {
  const root = resolve(repoRoot);
  const tracked = execFileSync('git', ['-C', root, 'ls-files', '-z'], {
    encoding: 'utf8',
    maxBuffer: 1 << 28,
    env: (() => {
      const {
        GIT_DIR, GIT_WORK_TREE, GIT_COMMON_DIR, GIT_INDEX_FILE,
        GIT_OBJECT_DIRECTORY, GIT_ALTERNATE_OBJECT_DIRECTORIES, GIT_PREFIX,
        GIT_IMPLICIT_WORK_TREE, GIT_GRAFT_FILE, GIT_REPLACE_REF_BASE,
        GIT_SHALLOW_FILE, GIT_CONFIG, GIT_CONFIG_PARAMETERS, GIT_CONFIG_COUNT,
        ...rest
      } = process.env;
      return rest;
    })(),
  })
    .split('\0')
    .filter((file) => file && existsSync(join(root, file)));
  const skipped = [];
  const listed = (files, scope, fallback, prefix = '') => {
    let chars = 0;
    let count = 0;
    for (const file of files) {
      const entry = makeEntry(scope, join(root, file), fallback(file), false, skipped);
      if (entry?.modelInvocable) {
        chars += entry.chars + prefix.length;
        count++;
      }
    }
    return { chars, count, found: files.length };
  };
  const dirName = (file) => basename(dirname(file));
  const commandName = (file) => basename(file, extname(file));
  const commands = listed(tracked.filter((file) => /^\.claude\/commands\/[^/]+\.md$/.test(file)), 'project-commands', commandName);
  const skills = listed(tracked.filter((file) => /^\.claude\/skills\/[^/]+\/SKILL\.md$/.test(file)), 'project-skills', dirName);
  const readTracked = (path) => (existsSync(path) ? JSON.parse(readFileSync(path, 'utf8')) : null);
  const marketplace = readTracked(join(root, 'marketplace', '.claude-plugin', 'marketplace.json')) ?? {};
  const enabled = Object.entries(readTracked(join(root, '.claude', 'settings.json'))?.enabledPlugins ?? {})
    .filter(([id, on]) => on === true && id.split('@')[1] === marketplace.name)
    .map(([id]) => id);
  const plugins = { chars: 0, entries: 0 };
  const unmeasured = [];
  for (const id of enabled) {
    const name = id.split('@')[0];
    const source = (marketplace.plugins ?? []).find((plugin) => plugin.name === name)?.source;
    if (typeof source !== 'string') {
      unmeasured.push(`unmeasured: ${id} (upstream source)`);
      continue;
    }
    const base = `marketplace/${source.replace(/^\.\//, '')}`;
    const under = (pattern) => tracked.filter((file) => file.startsWith(`${base}/`) && pattern.test(file.slice(base.length + 1)));
    const parts = [
      listed(under(/^skills\/[^/]+\/SKILL\.md$/), PLUGIN_SKILLS_SCOPE, dirName, `${name}:`),
      listed(under(/^SKILL\.md$/), PLUGIN_SKILLS_SCOPE, () => name, `${name}:`),
      listed(under(/^commands\/[^/]+\.md$/), 'plugin-commands', commandName, `${name}:`),
    ];
    if (parts.every((part) => part.found === 0)) unmeasured.push(`unmeasured: ${id} (no tracked listing entry)`);
    for (const part of parts) {
      plugins.chars += part.chars;
      plugins.entries += part.count;
    }
  }
  if (skipped.length > 0) throw new Error(`cannot read ${skipped.map((skip) => skip.path).join(', ')}`);
  return {
    project: { chars: commands.chars + skills.chars, entries: commands.count + skills.count },
    plugins,
    unmeasured,
  };
}

function localExceptions(root) {
  const text = readFileSync(join(root, 'VENDORED.md'), 'utf8');
  return [...text.matchAll(/^local=(\S+)/gm)].map((m) => resolve(join(root, m[1])));
}

export function vendoredRoot(filePath, repoRoot = resolve(process.cwd())) {
  const file = resolve(filePath);
  let dir = dirname(file);
  for (;;) {
    if (existsSync(join(dir, 'VENDORED.md'))) {
      const local = localExceptions(dir);
      if (local.some((p) => file === p || file.startsWith(p + sep))) return null;
      return dir;
    }
    if (dir === repoRoot) return null;
    const parent = dirname(dir);
    if (parent === dir) return null;
    dir = parent;
  }
}

export const WHEN_TAG = /(^|[.;:!?)—–]\s+)Use (when|for|to|before|after|if|on|whenever)( [^ .;:!?]+){2}/;

const isCodexMirror = (file) => resolve(file).split(sep).join('/').includes('/.agents/skills/');
const isCommandFile = (file) => basename(dirname(resolve(file))) === 'commands';

export function lintDescriptions(files, { manualMax, modelMax = 250 }) {
  const offenders = [];
  for (const file of files) {
    const fm = readSkillFrontmatter(readFileSync(file, 'utf8'));
    const flat = fm.disableModelInvocation || isCodexMirror(file) || isCommandFile(file);
    const cap = flat ? manualMax : modelMax;
    const length = fm.description.length;
    const untagged = !flat && !WHEN_TAG.test(fm.description);
    if (length <= cap && !untagged) continue;
    const root = vendoredRoot(file);
    if (root) {
      process.stderr.write(`skill-cost: skipping ${file}: vendored per ${join(root, 'VENDORED.md')}\n`);
      continue;
    }
    offenders.push({ file, length, cap, overCap: length > cap, untagged });
  }
  return offenders;
}

const BARE_POSITIONAL_RE = /\$[0-9]+(?!\w)/;
const FENCE_RE = /^(\s*)(`{3,}|~{3,})(.*)$/;

export function lintPositionalArgs(files) {
  const offenders = [];
  for (const file of files) {
    const content = readFileSync(file, 'utf8');
    let fenceChar = null;
    let fenceLen = 0;
    let fenceIndent = 0;
    const lines = content.split(/\r?\n/);
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const fenceMatch = line.match(FENCE_RE);
      if (fenceMatch) {
        const indent = fenceMatch[1].length;
        const marker = fenceMatch[2];
        const rest = fenceMatch[3];
        if (fenceChar === null) {
          fenceChar = marker[0];
          fenceLen = marker.length;
          fenceIndent = indent;
          continue;
        }
        if (marker[0] === fenceChar && marker.length >= fenceLen && indent <= fenceIndent && /^\s*$/.test(rest)) {
          fenceChar = null;
          fenceLen = 0;
          fenceIndent = 0;
          continue;
        }
      }
      if (fenceChar === null) continue;
      const match = line.match(BARE_POSITIONAL_RE);
      if (match) offenders.push({ file, line: i + 1, token: match[0], text: line.trim() });
    }
  }
  return offenders;
}

function emptyScope(scope) {
  return {
    scope,
    entries: 0,
    chars: 0,
    listedEntries: 0,
    listedChars: 0,
    estimatedTokens: 0,
    bodyBytes: 0,
    bodyKB: 0,
    symlinked: 0,
    truncated: 0,
    skipped: 0,
  };
}

export function summarizeSkillCosts(entries, skipped = []) {
  const byScope = new Map(SCOPES.map((scope) => [scope, emptyScope(scope)]));
  const total = emptyScope('TOTAL');

  for (const entry of entries) {
    if (!byScope.has(entry.scope)) byScope.set(entry.scope, emptyScope(entry.scope));
    const scope = byScope.get(entry.scope);
    for (const summary of [scope, total]) {
      summary.entries++;
      summary.chars += entry.chars;
      if (entry.modelInvocable) {
        summary.listedEntries++;
        summary.listedChars += entry.chars;
      }
      summary.bodyBytes += entry.bodyBytes;
      summary.symlinked += entry.symlinked ? 1 : 0;
      summary.truncated += entry.truncated ? 1 : 0;
    }
  }

  for (const skip of skipped) {
    if (!byScope.has(skip.scope)) byScope.set(skip.scope, emptyScope(skip.scope));
    const scope = byScope.get(skip.scope);
    scope.skipped++;
    total.skipped++;
  }

  for (const summary of [...byScope.values(), total]) {
    summary.estimatedTokens = summary.chars / CHARS_PER_TOKEN;
    summary.bodyKB = summary.bodyBytes / 1024;
  }

  return {
    measurement: 'uncapped',
    caveat: UNCAPPED_CAVEAT,
    scopes: [...byScope.values()].sort((a, b) => compareText(a.scope, b.scope)),
    total,
  };
}

function formatTable(summary) {
  const rows = [...summary.scopes, summary.total];
  const headers = ['scope', 'entries', 'uncapped chars', 'listed chars', `est. tokens (chars/${CHARS_PER_TOKEN})`, 'body KB', 'symlinked', 'truncated', 'skipped'];
  const values = rows.map((row) => [
    row.scope,
    String(row.entries),
    String(row.chars),
    String(row.listedChars),
    Number.isInteger(row.estimatedTokens) ? String(row.estimatedTokens) : row.estimatedTokens.toFixed(1),
    row.bodyKB.toFixed(1),
    String(row.symlinked),
    String(row.truncated),
    String(row.skipped),
  ]);
  const widths = headers.map((header, index) => Math.max(header.length, ...values.map((row) => row[index].length)));
  const line = (row) => row.map((value, index) => (
    index === 0 ? value.padEnd(widths[index]) : value.padStart(widths[index])
  )).join('  ');
  const lines = [
    'UNCAPPED skill listing cost',
    line(headers),
    line(widths.map((width) => '-'.repeat(width))),
    ...values.map(line),
    summary.caveat,
  ];
  if (summary.total.skipped > 0) {
    lines.push(`INCOMPLETE: ${summary.total.skipped} path(s) skipped due to filesystem errors; the totals above UNDERSTATE the real listing.`);
  }
  return lines.join('\n');
}

function parseCliArgs(argv) {
  const options = {};
  const files = [];
  let mode = 'table';
  let maxDesc;
  let modelMaxDesc = 250;
  let checkPositionalArgs = false;
  let allCached = false;
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--estimate' || arg === '--json') {
      if (mode !== 'table') throw new Error(`${arg} cannot be combined with --${mode}`);
      mode = arg.slice(2);
      continue;
    }
    if (arg === '--cwd' || arg === '--config-dir') {
      if (argv[i + 1] === undefined) throw new Error(`${arg} requires a value`);
      const key = arg === '--cwd' ? 'cwd' : 'configDir';
      options[key] = argv[++i];
      continue;
    }
    if (arg === '--max-desc') {
      if (argv[i + 1] === undefined) throw new Error('--max-desc requires a value');
      maxDesc = Number(argv[++i]);
      if (!Number.isInteger(maxDesc) || maxDesc <= 0) throw new Error('--max-desc requires a positive integer');
      continue;
    }
    if (arg === '--model-max-desc') {
      if (argv[i + 1] === undefined) throw new Error('--model-max-desc requires a value');
      modelMaxDesc = Number(argv[++i]);
      if (!Number.isInteger(modelMaxDesc) || modelMaxDesc <= 0) throw new Error('--model-max-desc requires a positive integer');
      continue;
    }
    if (arg === '--check-positional-args') {
      checkPositionalArgs = true;
      continue;
    }
    if (arg === '--all-cached') {
      allCached = true;
      continue;
    }
    if (arg.startsWith('-')) throw new Error(`unknown argument "${arg}"`);
    files.push(arg);
  }
  if (maxDesc === undefined && !checkPositionalArgs && files.length > 0) throw new Error(`unknown argument "${files[0]}"`);
  if (maxDesc !== undefined && mode !== 'table') throw new Error(`--max-desc cannot be combined with --${mode}`);
  if (checkPositionalArgs && mode !== 'table') throw new Error(`--check-positional-args cannot be combined with --${mode}`);
  if (checkPositionalArgs && maxDesc !== undefined) throw new Error('--check-positional-args cannot be combined with --max-desc');
  options.installed = !allCached;
  return { mode, options, maxDesc, modelMaxDesc, checkPositionalArgs, files };
}

function runCli(argv) {
  const { mode, options, maxDesc, modelMaxDesc, checkPositionalArgs, files } = parseCliArgs(argv);
  if (maxDesc !== undefined) {
    if (files.length === 0) throw new Error('--max-desc requires at least one file path');
    const offenders = lintDescriptions(files, { manualMax: maxDesc, modelMax: modelMaxDesc });
    if (offenders.length === 0) return;
    for (const { file, length, cap, overCap, untagged } of offenders) {
      if (overCap) process.stderr.write(`skill-cost: ${file}: description is ${length} chars (cap ${cap})\n`);
      if (untagged) process.stderr.write(`skill-cost: ${file}: no when clause: add a sentence starting "Use when", "Use for" or "Use to"\n`);
    }
    process.exit(1);
  }
  if (checkPositionalArgs) {
    if (files.length === 0) throw new Error('--check-positional-args requires at least one file path');
    const offenders = lintPositionalArgs(files);
    if (offenders.length === 0) return;
    for (const { file, line, token } of offenders) {
      process.stderr.write(`skill-cost: ${file}:${line}: bare ${token} inside a fenced block collides with Skill-tool arg substitution — use \${N} in bash or $(N) in awk\n`);
    }
    process.exit(1);
  }
  const { entries, skipped } = scanSkillCosts(options);
  const summary = summarizeSkillCosts(entries, skipped);
  if (mode === 'json') {
    process.stdout.write(JSON.stringify({ entries, skipped, summary }, null, 2) + '\n');
  } else if (mode === 'estimate') {
    process.stdout.write(`UNCAPPED total: ${summary.total.chars} chars (${summary.total.estimatedTokens} estimated tokens at chars/${CHARS_PER_TOKEN}); listed: ${summary.total.listedChars} chars over ${summary.total.listedEntries} model-invocable entries\n${summary.caveat}\n`);
    if (skipped.length > 0) {
      const skippedList = skipped.map((skip) => `  ${skip.path} (${skip.code})`).join('\n');
      process.stderr.write(`skill-cost: WARNING - ${skipped.length} path(s) skipped due to filesystem errors; this total is UNDERSTATED.\n${skippedList}\n`);
    }
  } else {
    process.stdout.write(formatTable(summary) + '\n');
  }
  if (skipped.length > 0) process.exitCode = 3;
}

if (isMain(import.meta.url)) {
  try {
    runCli(process.argv.slice(2));
  } catch (error) {
    process.stderr.write(`skill-cost: ${error?.message ?? error}\n`);
    process.exit(2);
  }
}
