'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { resolveBash } = require('./helpers.js');
const { policyConfigPath } = require('../../lib/policy-home.cjs');
const data = require('./switches.json');

const USAGE = 'usage: himmelctl switches [--json] | switches off <id> --reason <text> | switches on <id> [--yes]';
const CRON_LINE = /^\s*(@(reboot|yearly|annually|monthly|weekly|daily|midnight|hourly)|[0-9*~][0-9*/,~-]*(\s+[0-9A-Za-z*/,~-]+){4})\s+\S/;
const QMD_OFF = { id: 'qmd-daemon', file: '.himmel/state/qmd-daemon.off', off: 'rm ~/.himmel/state/qmd-daemon.off', on: 'touch ~/.himmel/state/qmd-daemon.off' }; // t13b-ok: lists the qmd off flag only, starts nothing
const PAUSES = [
  { mark: /^#paused (\d{4}-\d{2}-\d{2}) ([^#]*)# (.*)$/s, read: (m) => ({ since: m[1], reason: m[2], line: m[3] }) },
  { mark: /^\s*#2520# ?(.*)$/s, read: (m) => ({ line: m[1], reason: '#2520#', operator: true }) },
  { mark: /^#codemap-per-merge# ?(.*)$/s, read: (m) => ({ line: m[1], reason: '#codemap-per-merge#' }) },
  { mark: /^\s*#\s*(.*)$/s, read: (m) => (jobTag(m[1]) ? { line: m[1], reason: '#' } : null) },
];

function home() {
  return process.env.HOME;
}

function jobTag(line) {
  const m = /#\s*(HIMMEL-[A-Za-z0-9_-]+)\s*$/.exec(line);
  return m && m[1];
}

function parseLine(raw) {
  for (const p of PAUSES) {
    const m = p.mark.exec(raw);
    if (!m) continue;
    const paused = p.read(m);
    return paused && CRON_LINE.test(paused.line) ? { paused: true, ...paused } : null;
  }
  return CRON_LINE.test(raw) ? { paused: false, line: raw } : null;
}

function short(text) {
  return crypto.createHash('sha256').update(text, 'latin1').digest('hex').slice(0, 8);
}

function cronJobs(lines) {
  const jobs = lines.map((raw, index) => {
    const job = parseLine(raw);
    return job && { ...job, index, tag: jobTag(job.line) };
  }).filter(Boolean);
  for (const job of jobs) {
    const twin = jobs.some((other) => other !== job && other.tag === job.tag);
    job.id = !job.tag ? `cron:line-${short(job.line)}` : `cron:${job.tag}${twin ? `:${short(job.line)}` : ''}`;
  }
  const seen = new Map();
  for (const job of jobs) {
    const copy = (seen.get(job.id) || 0) + 1;
    seen.set(job.id, copy);
    if (copy > 1) job.id = `${job.id}:${copy}`;
  }
  return jobs;
}

function readCrontab() {
  const r = spawnSync('crontab', ['-l'], { env: { ...process.env, LC_ALL: 'C' }, encoding: 'latin1', timeout: 30000 });
  if (r.status === 0) return r.stdout;
  if (!r.error && /no crontab/.test(r.stderr)) return '';
  throw new Error(`cannot read the crontab: ${r.error ? r.error.message : r.stderr.trim()}`);
}

function fromLatin1(text) {
  return Buffer.from(text, 'latin1').toString('utf8');
}

function cronRows() {
  return cronJobs(readCrontab().split('\n')).map((job) => {
    const free = data.freeJobs.includes(job.tag);
    let back = `himmelctl switches ${job.paused ? 'on' : 'off'} ${job.id}${job.paused ? (free ? '' : ' --yes') : ' --reason <text>'}`;
    if (job.operator) back = "operator: crontab -e, then remove the leading '#2520# ' from the line";
    return {
      id: job.id,
      state: job.paused ? 'off' : 'on',
      since: job.since || null,
      reason: job.reason ? fromLatin1(job.reason) : null,
      owner: job.operator ? 'operator' : 'chief',
      where: `crontab line ${job.index + 1}`,
      back,
      paid: !free,
      flip: 'cron',
    };
  });
}

function fileState(file) {
  try {
    const stat = fs.statSync(file);
    return { since: stat.mtime.toISOString().slice(0, 10), text: stat.isFile() ? fs.readFileSync(file, 'utf8').trim() : '' };
  } catch (e) {
    if (e.code === 'ENOENT') return null;
    throw e;
  }
}

function listed(id, state, where, back, since = null) {
  return { id, state, since, reason: null, owner: 'operator', where, back };
}

function quote(text) {
  return `'${text.replace(/'/g, "'\\''")}'`;
}

function stopRows(root) {
  const rows = [...data.stopFiles, QMD_OFF].map((stop) => {
    const file = path.join(home(), stop.file);
    const present = fileState(file);
    const command = (present ? stop.off : stop.on).replace('<root>', () => quote(root));
    return listed(stop.id, present ? 'off' : 'on', file, command, present && present.since);
  });
  const dir = path.join(home(), '.himmel', 'state', 'cp');
  let stops = [];
  try {
    stops = fs.readdirSync(dir).filter((name) => name.startsWith('off.') && name !== 'off.line-pass' && name !== 'off.wake-threads').sort();
  } catch (e) {
    if (e.code !== 'ENOENT') throw e;
  }
  const tool = `bash ${quote(path.join(root, 'scripts', 'handover', 'stop.sh'))}`;
  for (const name of stops) {
    const file = path.join(dir, name);
    const stop = fileState(file);
    const scope = /^off\.(?:(merge)|pr-(\d+))$/.exec(name);
    const tracked = scope && stop?.text.startsWith('stop.sh v1\n');
    const back = tracked ? `${tool} off ${scope[1] || `pr ${scope[2]}`}` : `rm ${quote(file)}`;
    const row = listed(`merge-stop:${name.slice(4)}`, 'off', file, back, stop?.since);
    if (tracked) row.reason = 'set with stop.sh; its status verb says by whom and why';
    rows.push(row);
  }
  if (stops.length === 0) rows.push(listed('merge-stops', 'on', dir, `mkdir -p ${quote(dir)} && touch ${quote(path.join(dir, 'off.merge'))}`));
  return rows;
}

function hotRows() {
  const hot = data.hotSwitch;
  const script = path.join(home(), hot.script);
  if (!fs.existsSync(script)) return [];
  let loaded = '';
  try {
    loaded = JSON.parse(fs.readFileSync(path.join(home(), '.claude', 'plugins', 'known_marketplaces.json'), 'utf8')).himmel.installLocation;
  } catch (_e) {
    return [listed(hot.id, 'unreadable', script, `bash ${quote(script)} status`)];
  }
  const on = String(loaded).endsWith(hot.loadedFrom);
  return [listed(hot.id, on ? 'on' : 'off', script, `bash ${quote(script)} ${on ? 'off' : 'on'}`)];
}

function onlyEnforces(guard) {
  return guard.allowedModes.every((mode) => mode === 'enforce');
}

function modeIsRead(guard) {
  return Object.keys(guard.group).length > 0 || Object.hasOwn(data.modeReaders, guard.legacyKey);
}

function olderSetting(root, key) {
  const lib = path.join(root, 'scripts', 'lib', 'workflow-guards.sh');
  return spawnSync(resolveBash(), ['-c', '. "$1" && _wg_config_lookup "$2"', 'switches', lib, key],
    { encoding: 'utf8', timeout: 30000 }).stdout === '1';
}

function modeReader(root) {
  const read = new Map();
  const ask = (...words) => {
    const r = spawnSync(process.execPath, [path.join(root, 'scripts', 'lib', 'policy.mjs'), ...words],
      { cwd: root, encoding: 'utf8', timeout: 30000 });
    return r.status === 0 ? r.stdout.trim() : null;
  };
  return ({ id, legacyKey }) => {
    if (!read.has(id)) {
      const mode = JSON.parse(ask('explain', 'guard', id, olderSetting(root, legacyKey) ? '1' : '0'));
      const raised = mode && mode.layer !== 'error' && mode.value !== 'off' ? ask('raised', id) : 'off';
      read.set(id, mode && raised && { ...mode, raised: raised !== 'off' });
    }
    return read.get(id);
  };
}

function ownCommand(config) {
  const account = path.dirname(path.dirname(config));
  const real = (dir) => { try { return fs.realpathSync(dir); } catch { return path.resolve(dir); } };
  const words = [
    ...(process.env.HIMMEL_LUNA_CONFIG_PATH ? ['-u HIMMEL_LUNA_CONFIG_PATH'] : []),
    ...(home() && real(home()) !== real(account) ? [`HOME=${quote(account)}`] : []),
  ];
  return words.length ? `env ${words.join(' ')} himmelctl` : 'himmelctl';
}

function guardRow(guard, { root, config, modeOf, registry }) {
  const id = `guard:${guard.id}`;
  const where = `${config} policy.guards`;
  if (onlyEnforces(guard)) return listed(id, 'on', where, 'this check only enforces; there is nothing to switch');
  const sharers = registry.filter((g) => g.id === guard.id || (guard.legacyKey && g.legacyKey === guard.legacyKey))
    .map((g) => ({ id: g.id, mode: modeOf(g) }));
  if (sharers.some((g) => !g.mode)) return listed(id, 'unreadable', where, 'himmelctl config list policy');
  if (sharers.some((g) => g.mode.layer === 'error')) return listed(id, 'on', where, 'the settings could not be read, so this check enforces; see what is wrong: himmelctl config list policy');
  const value = ['enforce', 'warn', 'off'].find((mode) => sharers.some((g) => g.mode.value === mode));
  const raised = sharers.filter((g) => g.mode.raised).map((g) => `policy.guards.${g.id}`);
  const change = value === 'off' ? [`${guard.id} enforce`] : sharers.filter((g) => g.mode.value !== 'off').map((g) => `${g.id} off`);
  const back = raised.length
    ? `${raised.join(', ')} raised in ${path.join(root, '.himmel', 'project.conf')}; change it there first`
    : `from your own terminal: ${change.map((words) => `${ownCommand(config)} config set policy.guards.${words}`).join(' && ')}`;
  const others = sharers.filter((g) => g.id !== guard.id).map((g) => g.id);
  const shared = others.length ? ` (one switch with ${others.join(', ')}; the strictest value applies to all)` : '';
  return listed(id, value === 'enforce' ? 'on' : value, where + shared, back);
}

function policyRows(root) {
  const config = policyConfigPath();
  let policy;
  try {
    if (!fs.statSync(config).isFile()) return [listed('policy', 'unreadable', config, `this is no regular file; look at it: ls -l ${quote(config)}`)];
    policy = JSON.parse(fs.readFileSync(config, 'utf8')).policy || {};
  } catch (e) {
    if (e.code !== 'ENOENT') return [listed('policy', 'unreadable', config, 'himmelctl config list policy')];
    policy = {};
  }
  const registry = JSON.parse(fs.readFileSync(path.join(root, 'scripts', 'guardrails', 'guards.json'), 'utf8')).guards;
  const modeOf = modeReader(root);
  const rows = registry.filter((guard) => guard.tier === 'workflow' && (onlyEnforces(guard) || modeIsRead(guard)))
    .map((guard) => guardRow(guard, { root, config, modeOf, registry }));
  const walk = (prefix, value) => {
    if (value && typeof value === 'object' && !Array.isArray(value)) {
      for (const [key, child] of Object.entries(value)) walk(`${prefix}.${key}`, child);
      return;
    }
    const name = prefix.slice(1);
    rows.push(listed(`policy:${name}`, typeof value === 'string' ? value : JSON.stringify(value), config,
      `from your own terminal: ${ownCommand(config)} config reset policy.${name}`));
  };
  walk('', Object.fromEntries(Object.entries(policy).filter(([key]) => key !== 'guards')));
  return rows;
}

function flippableRows() {
  let cron;
  let error = null;
  try {
    cron = cronRows();
  } catch (e) {
    error = e.message;
    cron = [{ id: 'cron', state: 'unreadable', since: null, reason: error, owner: 'operator', where: 'crontab', back: 'crontab -l' }];
  }
  return { error, rows: cron };
}

function listedRows(root) {
  return [...stopRows(root), ...hotRows(), ...policyRows(root)];
}

function today() {
  const now = new Date();
  return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
}

function keepCopy(table) {
  const dir = path.join(home(), '.himmel', 'state', 'switches');
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const file = path.join(dir, `crontab.${new Date().toISOString().replace(/[:.]/g, '-')}-${process.pid}.bak`);
  fs.writeFileSync(file, table, { encoding: 'latin1', flag: 'wx', mode: 0o600 });
  return file;
}

function flipCron(verb, id, reason) {
  const table = readCrontab();
  const lines = table.split('\n');
  const job = cronJobs(lines).find((j) => j.id === id);
  if (!job) throw new Error(`${id} changed while waiting for the lock; nothing written`);
  if (job.paused === (verb === 'off') || (verb === 'on' && job.operator)) throw new Error(`${id} changed while waiting for the lock; nothing written`);
  lines[job.index] = verb === 'on' ? job.line : `#paused ${today()} ${Buffer.from(reason, 'utf8').toString('latin1')}# ${lines[job.index]}`;
  const copy = keepCopy(table);
  if (readCrontab() !== table) throw new Error('the crontab changed meanwhile; nothing written');
  const r = spawnSync('crontab', ['-'], { input: Buffer.from(lines.join('\n'), 'latin1'), encoding: 'utf8', timeout: 30000 });
  if (r.status !== 0) throw new Error(`crontab install failed, the old table is in ${copy}: ${r.error ? r.error.message : r.stderr.trim()}`);
}

function flipCronLocked(verb, id, reason) {
  const lock = process.env.HIMMEL_CRONTAB_LOCK || path.join(home(), '.himmel', 'state', 'crontab.lock');
  fs.mkdirSync(path.dirname(lock), { recursive: true });
  const prim = path.join(__dirname, '..', '..', 'lib', 'prim.sh');
  const r = spawnSync(resolveBash(), ['-c', '. "$1" && shift && with_lock "$@"', 'switches', prim, lock,
    process.execPath, __filename, '--locked', verb, id, reason], { stdio: 'inherit' });
  return r.status === 0 ? 0 : 1;
}

function print(rows) {
  for (const row of rows) {
    console.log([row.id, row.state, row.owner, row.since || '-', row.reason || '-'].join('\t'));
    console.log(`\twhere: ${row.where}`);
    console.log(`\tback: ${row.back}`);
  }
}

function fail(code, message) {
  console.error(`himmelctl: switches: ${message}`);
  return code;
}

function parse(argv) {
  const out = { words: [], json: false, yes: false, reason: null };
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--json') out.json = true;
    else if (argv[i] === '--yes') out.yes = true;
    else if (argv[i] === '--reason') out.reason = argv[++i] ?? '';
    else if (argv[i].startsWith('-')) return null;
    else out.words.push(argv[i]);
  }
  return out;
}

function run(argv, { root }) {
  const args = parse(argv);
  if (!args) return fail(2, USAGE);
  const [verb, id] = args.words;
  if (verb === undefined) {
    if (args.yes || args.reason !== null) return fail(2, USAGE);
    const { rows: flippable, error } = flippableRows();
    const rows = [...flippable, ...listedRows(root)];
    const shown = rows.map(({ paid, flip, ...row }) => row);
    if (args.json) console.log(JSON.stringify(shown, null, 2));
    else print(shown);
    return error ? fail(1, error) : 0;
  }
  if ((verb !== 'on' && verb !== 'off') || args.words.length !== 2 || args.json) return fail(2, USAGE);
  if (verb === 'off' && (args.yes || !args.reason || !args.reason.trim() || /[#\r\n]/.test(args.reason))) {
    return fail(2, 'off needs --reason <text>, one line without #');
  }
  if (verb === 'on' && args.reason !== null) return fail(2, USAGE);
  const { rows, error } = flippableRows();
  const row = rows.find((r) => r.id === id) || listedRows(root).find((r) => r.id === id);
  if (!row) return error && id.startsWith('cron:') ? fail(1, error) : fail(2, `unknown switch '${id}' (see himmelctl switches)`);
  if (!row.flip) return fail(3, `${id} is only listed here; this command never changes it. ${row.back}`);
  if (row.state === verb) {
    console.log(`${id} is already ${verb}`);
    return 0;
  }
  if (verb === 'on' && row.owner === 'operator') return fail(3, `${id} was paused by the operator. ${row.back}`);
  if (verb === 'on' && row.paid && !args.yes) return fail(3, `${id} spends money; add --yes to switch it on`);
  if (flipCronLocked(verb, id, args.reason || '') !== 0) return 1;
  console.log(`${id} is now ${verb}`);
  return 0;
}

module.exports = { run };

if (require.main === module && process.argv[2] === '--locked') {
  try {
    flipCron(process.argv[3], process.argv[4], process.argv[5]);
  } catch (e) {
    process.exitCode = fail(1, e.message);
  }
}
