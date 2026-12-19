'use strict';
const { lstatSync, readFileSync } = require('node:fs');
const { dirname, join, resolve } = require('node:path');

const CHAIN_LAUNCHERS = Object.freeze({
  Bash: 'chain-pre-bash.sh',
  PowerShell: 'chain-pre-powershell.sh',
  'Read|Grep': 'chain-pre-read.sh',
  'Edit|Write|MultiEdit|NotebookEdit': 'chain-pre-edit.sh',
});
const LAUNCHER_COMMAND_RE = /^command -p sh "\$CLAUDE_PROJECT_DIR\/scripts\/hooks\/(chain-[A-Za-z0-9._-]+\.sh)"$/;
const RUN_NODE = '$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh';

function wrapWithFallback(argsSuffix) {
  const target = '$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js';
  return `if [ -f "${RUN_NODE}" ]; then command -p sh "${RUN_NODE}" "${target}"${argsSuffix}; else node "${target}"${argsSuffix}; fi`;
}

function launcherSuffixScripts(rest) {
  let m = rest.match(/^"\$CLAUDE_PROJECT_DIR\/scripts\/hooks\/([A-Za-z0-9._-]+\.sh)"$/);
  if (m) return { scripts: [m[1]], declaredS: null };
  m = rest.match(/^--chain (?:--lifecycle |--entry-timeout-s=([1-9][0-9]*) )?((?:"\$CLAUDE_PROJECT_DIR\/scripts\/hooks\/[A-Za-z0-9._-]+\.sh" )*"\$CLAUDE_PROJECT_DIR\/scripts\/hooks\/[A-Za-z0-9._-]+\.sh")$/);
  if (m) {
    const scripts = [...m[2].matchAll(/scripts\/hooks\/([A-Za-z0-9._-]+\.sh)/g)].map((x) => x[1]);
    return { scripts, declaredS: m[1] === undefined ? null : Number(m[1]) };
  }
  return null;
}

function renderLauncher(name, suffix) {
  const parsed = launcherSuffixScripts(suffix);
  if (!parsed || !suffix.startsWith('--chain ')) throw new Error(`cannot render ${name}: not a --chain member list`);
  const flags = suffix.slice(0, suffix.indexOf(' "$CLAUDE_PROJECT_DIR/'));
  const matcher = Object.keys(CHAIN_LAUNCHERS).find((m) => CHAIN_LAUNCHERS[m] === name);
  const members = parsed.scripts.map((s) => `  "$h/${s}"`).join(' \\\n');
  return '#!/bin/sh\n'
    + `# ${name}: the PreToolUse ${JSON.stringify(matcher)} hook chain. The wired command only names this\n`
    + '# file, so a refusal shows the guard\'s reason, not every member path.\n'
    + '# wire-hook-bash.mjs checks this file against EXPECTED_SCRIPT_ORDER; edit both together.\n'
    + 'h="$CLAUDE_PROJECT_DIR/scripts/hooks"\n'
    + `set -- ${flags} \\\n${members}\n`
    + 'if [ -f "$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh" ]; then\n'
    + '  command -p sh "$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh" "$h/run-hook-with-bash.js" "$@"\n'
    + 'else\n'
    + '  node "$h/run-hook-with-bash.js" "$@"\n'
    + 'fi\n';
}

function readLauncher(name, hooksDir) {
  try {
    const path = join(hooksDir, name);
    if (!lstatSync(path).isFile()) return { reason: 'is not a regular file' };
    return { text: readFileSync(path, 'utf8') };
  } catch {
    return { reason: `is not readable in ${hooksDir}` };
  }
}

function launcherSuffix(name, hooksDir, read = readLauncher) {
  const { text, reason } = read(name, hooksDir);
  if (!text) return { reason: reason || 'has no contents' };
  const m = text.match(/\nset -- ([^\n]*) \\\n((?: {2}"\$h\/[A-Za-z0-9._-]+\.sh"(?: \\)?\n)+)/);
  if (!m) return { reason: 'has no set -- member list' };
  const members = [...m[2].matchAll(/"\$h\/([A-Za-z0-9._-]+\.sh)"/g)].map((x) => x[1]);
  const suffix = `${m[1]} ${members.map((s) => `"$CLAUDE_PROJECT_DIR/scripts/hooks/${s}"`).join(' ')}`;
  if (!/^--chain(?: --entry-timeout-s=[1-9][0-9]*)?$/.test(m[1])) return { reason: 'has a member list outside the --chain grammar' };
  if (renderLauncher(name, suffix) !== text) return { reason: 'differs from the form wire-hook-bash.mjs renders' };
  return { suffix };
}

function expandLaunchers(settings, hooksDir, read) {
  let expanded = false;
  const groups = settings?.hooks?.PreToolUse;
  for (const group of Array.isArray(groups) ? groups : []) {
    for (const hook of Array.isArray(group?.hooks) ? group.hooks : []) {
      if (typeof hook?.command !== 'string') continue;
      const match = hook.command.match(LAUNCHER_COMMAND_RE);
      if (!match) continue;
      const name = match[1];
      if (CHAIN_LAUNCHERS[group.matcher] !== name) throw new Error(`${name} is not the launcher for ${group.matcher}`);
      const { suffix, reason } = launcherSuffix(name, hooksDir, read);
      if (reason) throw new Error(`${name} ${reason}`);
      hook.command = wrapWithFallback(` ${suffix}`);
      expanded = true;
    }
  }
  return expanded;
}

function expandSettingsText(text, hooksDir) {
  const settings = JSON.parse(text);
  return expandLaunchers(settings, hooksDir) ? JSON.stringify(settings, null, 2) + '\n' : text;
}

function readExpandedSettings(path) {
  return expandSettingsText(readFileSync(path, 'utf8'), resolve(dirname(path), '..', 'scripts', 'hooks'));
}

module.exports = {
  CHAIN_LAUNCHERS, LAUNCHER_COMMAND_RE, renderLauncher, launcherSuffix, launcherSuffixScripts,
  wrapWithFallback, expandLaunchers, expandSettingsText, readExpandedSettings,
};

if (require.main === module) {
  try {
    process.stdout.write(readExpandedSettings(process.argv[2]));
  } catch (error) {
    process.stderr.write(`Cannot read project hooks: ${error.message}\n`);
    process.exitCode = 1;
  }
}
