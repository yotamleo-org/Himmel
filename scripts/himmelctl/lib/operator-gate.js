'use strict';

const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const { inClaudeSession } = require('./helpers');

const MARKERS = ['CLAUDECODE', 'CLAUDE_CODE_*', 'HIMMEL_CONSOLE_LEG', 'HIMMEL_RELEASE_MANAGER',
  'HIMMEL_BRIDGE_SESSION', 'CODEX_THREAD_ID', 'CODEX_SANDBOX*', 'ANTIGRAVITY_AGENT', 'AGY_*',
  'HERMES_*',
];
const HERMES_INSTALL_ONLY = ['HERMES_HOME', 'HERMES_DIR', 'HERMES_PY'];
const HERMES_PYTHON_ARG = /(^|\/)hermes$|(^|\/)hermes[-_](agent|acp|cli)($|[./])/;
const HARNESS_NAMES = ['claude', 'codex', 'agy', 'antigravity', 'gemini', 'hermes', 't3code'];
const NODE_CLIS = [['@anthropic-ai/claude-code/cli', 'claude'], ['@openai/codex', 'codex']];
const MAX_HOPS = 64;
const T3_APP = /\/T3 Code[^/]*\.app\/Contents\//;
const T3_TERMINAL_GROUP = /^0::.*\/app-t3code-agents[^/\n]*\.slice\/t3code-terminal-[0-9a-f]{8}\.scope$/m;
const tree = path.resolve(__dirname, '../../..');

function markerReasons(env) {
  const claude = (key) => key === 'CLAUDECODE' || key.startsWith('CLAUDE_CODE_');
  const other = (key) => MARKERS.some((m) => (m.endsWith('*') ? key.startsWith(m.slice(0, -1)) : key === m));
  return Object.keys(env)
    .filter((key) => (claude(key) ? inClaudeSession({ [key]: env[key] }) : !HERMES_INSTALL_ONLY.includes(key) && other(key) && env[key]))
    .map((key) => `env marker ${key}`);
}

function pythonProgram(argv) {
  for (let i = 1; i < argv.length; i += 1) {
    if (argv[i] === '-' || /^-[^-WXm]*c/.test(argv[i])) return '';
    if (/^-[^-WXc]*m$/.test(argv[i])) return argv[i + 1] || '';
    if (argv[i] === '-W' || argv[i] === '-X') i += 1;
    else if (!argv[i].startsWith('-')) return argv[i];
  }
  return '';
}

function harnessName({ comm, argv, exe }) {
  if (T3_APP.test(exe)) return 't3code';
  for (const candidate of [comm, argv[0]]) {
    const base = path.basename(candidate || '');
    if (HARNESS_NAMES.includes(base)) return base;
  }
  if (exe.includes('/claude/versions/')) return 'claude';
  if (/^python[\d.]*$/i.test(path.basename(argv[0] || '')) && HERMES_PYTHON_ARG.test(pythonProgram(argv))) return 'hermes';
  if (path.basename(argv[0] || '') !== 'node') return null;
  const hit = NODE_CLIS.find(([needle]) => argv.slice(1).some((arg) => arg.includes(needle)));
  return hit ? hit[1] : null;
}

function parentOf(statFile) {
  const stat = fs.readFileSync(statFile, 'utf8');
  const fields = stat.slice(stat.lastIndexOf(')') + 1).trim().split(/\s+/);
  if (!/^\d+$/.test(fields[1] || '')) throw new Error(`no ppid in ${statFile}`);
  return Number(fields[1]);
}

function optional(read) {
  try { return read(); } catch { return ''; }
}

function procfsProcess(root, pid) {
  const dir = path.join(root, String(pid));
  return {
    ppid: parentOf(path.join(dir, 'stat')),
    comm: optional(() => fs.readFileSync(path.join(dir, 'comm'), 'utf8').replace(/\n$/, '')),
    argv: optional(() => fs.readFileSync(path.join(dir, 'cmdline'), 'utf8')).split('\0').filter(Boolean),
    exe: optional(() => fs.readlinkSync(path.join(dir, 'exe'))),
  };
}

function psColumns(psCmd, pid, columns) {
  const r = spawnSync(psCmd, ['-o', columns, '-p', String(pid)], { encoding: 'utf8', timeout: 10000 });
  if (r.status !== 0) throw new Error(`${psCmd} failed for pid ${pid}`);
  return r.stdout.trim();
}

function psProcess(psCmd, pid) {
  const match = /^(\d+)\s+(\S+)\s+(.*)/.exec(psColumns(psCmd, pid, 'ppid=,tty=,command='));
  if (!match) throw new Error(`${psCmd} failed for pid ${pid}`);
  const argv = match[3].split(/\s+/);
  return { ppid: Number(match[1]), tty: match[2], comm: argv[0], argv, exe: psColumns(psCmd, pid, 'comm=') };
}

function inT3TerminalGroup(procRoot) {
  return T3_TERMINAL_GROUP.test(optional(() => fs.readFileSync(path.join(procRoot, 'self/cgroup'), 'utf8')));
}

function holdsOwnTerminal(below, t3) {
  return Boolean(below) && /^tty/.test(below.tty) && below.tty !== t3.tty;
}

function ancestorReasons(start, lookup, inT3Terminal) {
  const reasons = [];
  let below;
  let operatorTerminal;
  try {
    let pid = start();
    for (let hops = 0; ; hops += 1) {
      if (pid < 1) throw new Error('the chain ends before pid 1');
      if (hops >= MAX_HOPS) throw new Error(`more than ${MAX_HOPS} hops`);
      const proc = lookup(pid);
      const name = harnessName(proc);
      if (name === 't3code') operatorTerminal ??= inT3Terminal(below, proc);
      if (name && !(name === 't3code' && operatorTerminal)) reasons.push(`harness ancestor pid ${pid} (${name})`);
      below = proc;
      if (pid === 1) break;
      if (proc.ppid === 0) {
        const first = lookup(1);
        const { comm, argv, exe } = first;
        if (!comm && !argv.length && !exe) throw new Error('cannot identify pid 1');
        const init = harnessName(first);
        if (init) reasons.push(`harness ancestor pid 1 (${init})`);
        break;
      }
      pid = proc.ppid;
    }
  } catch (error) {
    reasons.push(`cannot walk the process ancestry: ${error.message}`);
  }
  return reasons;
}

function liveReasons({ env, procRoot = '/proc', platform = process.platform, psCmd = 'ps' }) {
  const linux = platform === 'linux';
  const lookup = linux ? (pid) => procfsProcess(procRoot, pid) : (pid) => psProcess(psCmd, pid);
  const inT3Terminal = linux ? () => inT3TerminalGroup(procRoot) : holdsOwnTerminal;
  return [...markerReasons(env), ...ancestorReasons(() => process.ppid, lookup, inT3Terminal)];
}

function seamReasons(root, options) {
  const gate = spawnSync(path.join(tree, 'scripts/lib/config-seam-gate.sh'), [], {
    env: { ...process.env, HIMMELCTL_OPERATOR_PROC: root }, stdio: 'ignore',
  });
  if (gate.status !== 0) return ['seam refused: config-seam-gate.sh denied HIMMELCTL_OPERATOR_PROC'];
  if (!optional(() => fs.statSync(path.join(tree, '.git')).isFile())) {
    const real = liveReasons({ env: process.env, psCmd: options.psCmd });
    if (real.length) return [`seam refused: ${real.join('; ')}`];
  }
  const environ = path.join(root, 'environ.json');
  const env = fs.existsSync(environ) ? JSON.parse(fs.readFileSync(environ, 'utf8')) : {};
  return [...markerReasons(env),
    ...ancestorReasons(() => parentOf(path.join(root, 'self/stat')), (pid) => procfsProcess(root, pid),
      () => inT3TerminalGroup(root))];
}

function check(options = {}) {
  const reasons = [];
  try {
    const env = options.env || process.env;
    const seam = env.HIMMELCTL_OPERATOR_PROC;
    reasons.push(...(seam ? seamReasons(seam, options) : liveReasons({ ...options, env })));
    if (options.requireTty && !(process.stdin.isTTY && process.stdout.isTTY)) {
      reasons.push('stdin and stdout are not a terminal');
    }
  } catch (error) {
    reasons.push(`operator check failed: ${error.message}`);
  }
  return { ok: reasons.length === 0, reasons };
}

module.exports = { check, MARKERS, HARNESS_NAMES };
