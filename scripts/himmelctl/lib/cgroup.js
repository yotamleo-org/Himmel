'use strict';

const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const STATION_STAGES = ['1a', '1b', '2', '3'];
const DEFAULT_VALUES = path.join(__dirname, '..', '..', 'station-ops', 'cgroup', 'values.json');
const SERVICE_PROPS = ['MainPID', 'NRestarts'];
const VERBS = ['print', 'capture', 'check', 'plan', 'record'];

const USAGE = `usage: himmelctl cgroup <print|capture|check> --stage <1a|1b|2|3> [--step <OP>] [--rollback]
  print    --stage <n> [--step <OP>]   print the station commands of a stage; refused
                                       without a VM rehearsal record of its current shape
  capture  --stage <n> --step <OP>     save the live values the step names
  check    --stage <n> --step <OP> [--rollback]
                                       PASS (exit 0) or FAIL <unit> <property> <want> <got> (exit 1);
                                       --rollback compares with the capture taken before the step
  harness-only verbs: plan --stage <n> --profile <vm|station> [--uid <n>]; record --stage <n> ...
  --class <name> is accepted and reserved; --show-from <file> reads systemctl show text from a file`;

function stateDir(env) {
  if (env.HIMMEL_CGROUP_STATE_DIR) return env.HIMMEL_CGROUP_STATE_DIR;
  return path.join(env.HOME || os.homedir(), '.himmel', 'state');
}

function captureDir(env) {
  return env.HIMMEL_CGROUP_CAPTURE_DIR || path.join(stateDir(env), 'cgroup-capture');
}

function recordFile(stage, env) {
  return path.join(stateDir(env), 'cgroup-rehearsal', `stage-${stage}.json`);
}

function loadValues(file, env) {
  const e = env || process.env;
  const f = file || e.HIMMEL_CGROUP_VALUES || DEFAULT_VALUES;
  return JSON.parse(fs.readFileSync(f, 'utf8'));
}

function canonical(v) {
  if (Array.isArray(v)) return v.map(canonical);
  if (v && typeof v === 'object') {
    const out = {};
    for (const k of Object.keys(v).sort()) out[k] = canonical(v[k]);
    return out;
  }
  return v;
}

function stageTemplate(values, stage) {
  const t = values.templates && Object.prototype.hasOwnProperty.call(values.templates, stage) ? values.templates[stage] : null;
  if (!t) throw new Error(`unknown stage ${stage}`);
  return t;
}

function pick(obj, keys) {
  const out = {};
  for (const k of keys) if (obj && obj[k] !== undefined) out[k] = obj[k];
  return out;
}

function shapeSha(stage, values) {
  const template = stageTemplate(values, stage);
  const ops = template.steps.map((s) => s.op);
  const payload = {
    stage,
    template,
    vm: pick(values.profiles.vm && values.profiles.vm.values, ops),
    station: pick(values.profiles.station && values.profiles.station.values, ops),
    station_uid: values.profiles.station ? values.profiles.station.uid : null,
  };
  return crypto.createHash('sha256').update(JSON.stringify(canonical(payload))).digest('hex');
}

function normalize(prop, value) {
  const m = /^(\d+)([KMGT])$/.exec(String(value));
  if (!m || !/^Memory/.test(prop)) return String(value);
  const unit = { K: 1024, M: 1024 ** 2, G: 1024 ** 3, T: 1024 ** 4 }[m[2]];
  return String(Number(m[1]) * unit);
}

function expandUid(s, uid) {
  return s.split('{uid}').join(String(uid));
}

function planStep(step, profile, uid) {
  const user = step.scope === 'user';
  const sudo = step.scope === 'system' ? 'sudo ' : '';
  const sc = (rest) => `${sudo}systemctl ${user ? '--user ' : ''}${rest}`;
  const ctlDir = user ? '$HOME/.config/systemd/user.control' : '/etc/systemd/system.control';
  const units = step.units.map((u) => expandUid(u, uid));
  const props = {};
  for (const [u, p] of Object.entries((profile.values && profile.values[step.op]) || {})) props[expandUid(u, uid)] = p;
  const forward = [];
  const rollback = [];
  const changes = {};
  let files = [];
  let guard = '';
  if (step.kind === 'set-property') {
    const sets = [];
    for (const u of units) {
      if (!props[u]) throw new Error(`profile has no values for ${step.op} ${u}`);
      sets.push(sc(`set-property ${u} ${Object.entries(props[u]).map(([k, v]) => `${k}=${v}`).join(' ')}`));
      for (const k of Object.keys(props[u])) files.push(`${ctlDir}/${u}.d/50-${k}.conf`);
    }
    guard = files.map((f) => `test ! -e ${f}`).join(' && ');
    forward.push(`${guard} && ${sets.join(' && ')}`);
    for (const u of units) changes[u] = Object.keys(props[u]);
    rollback.push(`${sudo}rm -f ${files.join(' ')}`, sc('daemon-reload')); // t13b-ok: prints systemctl daemon-reload command; no daemon started
  } else if (step.kind === 'dropin') {
    const d = step.dropin;
    if (!d || /['%]/.test(d.content)) throw new Error(`${step.op}: dropin content must be set and free of ' and %`);
    files = [d.path];
    if (!Array.isArray(step.changes) || !step.changes.length) throw new Error(`${step.op}: a dropin step names the properties it changes`);
    guard = `test ! -e ${d.path}`;
    for (const u of units) changes[u] = step.changes;
    forward.push(`${guard} && printf '${d.content.replace(/\n/g, '\\n')}' | ${sudo}install -D -m 0644 /dev/stdin ${d.path}`, sc('daemon-reload')); // t13b-ok: prints systemctl daemon-reload command; no daemon started
    rollback.push(`${sudo}rm -f ${d.path}`, sc('daemon-reload')); // t13b-ok: prints systemctl daemon-reload command; no daemon started
  } else {
    throw new Error(`${step.op}: unknown kind ${step.kind}`);
  }
  const names = [];
  for (const u of units) for (const k of Object.keys(props[u] || {})) if (!names.includes(k)) names.push(k);
  const hasService = units.some((u) => u.endsWith('.service'));
  const show = `systemctl ${user ? '--user ' : ''}show ${units.join(' ')} -p Id${names.concat(hasService ? SERVICE_PROPS : []).map((n) => ` -p ${n}`).join('')}`;
  return { op: step.op, kind: step.kind, scope: step.scope, sudo: sudo !== '', units, props, changes, guard, forward, rollback, files, show };
}

function plan(stage, opts) {
  const o = opts || {};
  const values = o.values || loadValues();
  const template = stageTemplate(values, stage);
  const name = o.profile || 'station';
  const profile = values.profiles[name];
  if (!profile) throw new Error(`unknown profile ${name}`);
  const uid = o.uid !== undefined && o.uid !== null ? o.uid : profile.uid;
  if (!/^\d+$/.test(String(uid))) throw new Error(`profile ${name} needs --uid`);
  return {
    stage,
    profile: name,
    uid: Number(uid),
    shape_sha: shapeSha(stage, values),
    standins: template.standins || [],
    requires: template.requires || null,
    steps: template.steps.map((s) => planStep(s, profile, uid)),
  };
}

function parseShow(text) {
  const out = {};
  for (const block of String(text).split(/\n\s*\n/)) {
    const props = {};
    for (const line of block.split('\n')) {
      const i = line.indexOf('=');
      if (i > 0) props[line.slice(0, i)] = line.slice(i + 1);
    }
    if (props.Id !== undefined) {
      const id = props.Id;
      delete props.Id;
      out[id] = props;
    }
  }
  return out;
}

function readUnits(o) {
  let text;
  if (o.showFrom) {
    text = fs.readFileSync(o.showFrom, 'utf8');
  } else {
    const args = (o.scope === 'user' ? ['--user'] : []).concat(['show'], o.units, ...['Id'].concat(o.props).map((p) => ['-p', p]));
    const r = spawnSync('systemctl', args, { encoding: 'utf8' });
    if (r.error || r.status !== 0) throw new Error(`systemctl ${args.join(' ')} failed: ${r.error ? r.error.message : r.stderr}`);
    text = r.stdout;
  }
  return parseShow(text);
}

function findStep(stage, step, opts) {
  const p = plan(stage, opts);
  const s = p.steps.find((x) => x.op === step);
  if (!s) throw new Error(`REFUSED: stage ${stage} has no step ${step}`);
  return s;
}

function stepProps(s) {
  const names = [];
  for (const u of s.units) for (const k of Object.keys(s.props[u] || {})) if (!names.includes(k)) names.push(k);
  return names;
}

function liveFor(s, showFrom) {
  const hasService = s.units.some((u) => u.endsWith('.service'));
  return readUnits({ scope: s.scope, units: s.units, props: stepProps(s).concat(hasService ? SERVICE_PROPS : []), showFrom });
}

function capturePath(stage, step, env) {
  return path.join(captureDir(env), `stage-${stage}-${step}.json`);
}

function capture(stage, step, o) {
  const s = findStep(stage, step, o);
  const live = liveFor(s, o.showFrom);
  for (const u of s.units) {
    if (!live[u]) throw new Error(`REFUSED: the show output has no block for ${u}`);
  }
  const units = {};
  for (const u of s.units) {
    const want = Object.keys(s.props[u] || {}).concat(u.endsWith('.service') ? SERVICE_PROPS : []);
    units[u] = {};
    for (const k of want) {
      if (live[u][k] === undefined) throw new Error(`REFUSED: the show output has no ${k} for ${u}`);
      units[u][k] = live[u][k];
    }
  }
  const file = capturePath(stage, step, o.env);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, `${JSON.stringify({ stage, step, captured_at: new Date().toISOString(), units }, null, 2)}\n`);
  return file;
}

function show(v) {
  return v === '' ? "''" : v;
}

function check(stage, step, o) {
  const s = findStep(stage, step, o);
  const file = capturePath(stage, step, o.env);
  const have = fs.existsSync(file);
  if (!have) return { code: 1, stdout: '', stderr: `REFUSED: no capture for stage ${stage} step ${step} (run himmelctl cgroup capture first)\n` };
  const cap = have ? JSON.parse(fs.readFileSync(file, 'utf8')).units : {};
  const live = liveFor(s, o.showFrom);
  const fails = [];
  const cmp = (unit, prop, want, got) => {
    if (want !== got) fails.push(`FAIL ${unit} ${prop} ${show(want)} ${show(got === undefined ? '<absent>' : got)}`);
  };
  const liveVal = (u, k) => (live[u] && live[u][k] !== undefined ? normalize(k, live[u][k]) : undefined);
  if (o.rollback) {
    for (const u of s.units) {
      for (const [k, v] of Object.entries(cap[u] || {})) cmp(u, k, normalize(k, v), liveVal(u, k));
    }
  } else {
    for (const u of s.units) {
      for (const [k, v] of Object.entries(s.props[u] || {})) cmp(u, k, normalize(k, v), liveVal(u, k));
      for (const k of s.changes[u] || []) {
        if (cap[u] && cap[u][k] !== undefined && normalize(k, cap[u][k]) === normalize(k, s.props[u][k])) {
          fails.push(`FAIL ${u} ${k} ${show(normalize(k, s.props[u][k]))} <already-set>`);
        }
      }
      if (u.endsWith('.service')) {
        for (const k of SERVICE_PROPS) if (cap[u] && cap[u][k] !== undefined) cmp(u, k, cap[u][k], liveVal(u, k));
      }
    }
  }
  if (fails.length) return { code: 1, stdout: `${fails.join('\n')}\n`, stderr: '' };
  return { code: 0, stdout: 'PASS\n', stderr: '' };
}

function validRecord(stage, values, env) {
  const file = recordFile(stage, env);
  let rec;
  try {
    rec = JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (_) {
    return false;
  }
  return rec.stage === stage && rec.shape_sha === shapeSha(stage, values) && rec.forward_ok === true && rec.rollback_ok === true
    && Array.isArray(rec.leftover_files) && rec.leftover_files.length === 0;
}

function renderBlocks(stage, p, only) {
  const steps = p.steps.filter((s) => !only || s.op === only);
  const lines = [`# stage ${stage}, shape ${p.shape_sha}`];
  const ctl = (verb, s, extra) => `himmelctl cgroup ${verb} --stage ${stage} --step ${s.op}${extra || ''}`;
  for (const s of steps) {
    lines.push('', `# ${s.op} (${s.sudo ? 'sudo' : 'no sudo'})`, ctl('capture', s), ...s.forward, s.show, ctl('check', s));
  }
  for (const s of steps.slice().reverse()) {
    lines.push('', `# rollback ${s.op}`, ...s.rollback, s.show, ctl('check', s, ' --rollback'));
  }
  return `${lines.join('\n')}\n`;
}

function print(stage, o) {
  const env = o.env || process.env;
  if (!STATION_STAGES.includes(stage)) return { code: 1, stdout: '', stderr: `REFUSED: not a station stage ${stage}\n` };
  const values = loadValues(undefined, env);
  const sha = shapeSha(stage, values);
  if (!validRecord(stage, values, env)) return { code: 1, stdout: '', stderr: `REFUSED: no VM rehearsal for stage ${stage} shape ${sha}\n` };
  const p = plan(stage, { profile: 'station', values });
  if (o.step && !p.steps.some((s) => s.op === o.step)) return { code: 1, stdout: '', stderr: `REFUSED: stage ${stage} has no step ${o.step}\n` };
  return { code: 0, stdout: renderBlocks(stage, p, o.step), stderr: '' };
}

function writeRecord(r, o) {
  const env = (o && o.env) || process.env;
  const values = (o && o.values) || loadValues(undefined, env);
  const template = stageTemplate(values, r.stage);
  if (!template.steps.length) throw new Error(`stage ${r.stage} has no steps: nothing to rehearse`);
  const sha = shapeSha(r.stage, values);
  if (r.shapeSha !== sha) throw new Error(`shape changed during the rehearsal (${r.shapeSha} != ${sha})`);
  if (!r.vm || !r.systemdVersion) throw new Error('vm and systemd version are required');
  if (r.forwardOk !== true) throw new Error('forward_ok is not true');
  if (r.rollbackOk !== true) throw new Error('rollback_ok is not true');
  if (!Array.isArray(r.leftoverFiles) || r.leftoverFiles.length) throw new Error(`leftover files: ${(r.leftoverFiles || []).join(' ')}`);
  const rec = {
    stage: r.stage,
    shape_sha: sha,
    vm: r.vm,
    systemd_version: String(r.systemdVersion),
    forward_ok: true,
    rollback_ok: true,
    leftover_files: [],
    profile: 'vm',
    rehearsed_at: new Date().toISOString(),
  };
  for (const k of ['kernel', 'archUnavailable', 'probe', 'cronie']) if (r[k] !== undefined) rec[k.replace('archUnavailable', 'arch_unavailable')] = r[k];
  const file = recordFile(r.stage, env);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, `${JSON.stringify(rec, null, 2)}\n`);
  fs.renameSync(tmp, file);
  return file;
}

function clearRecord(stage, env) {
  fs.rmSync(recordFile(stage, env), { force: true });
}

function parseKeyValues(file) {
  const out = {};
  for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
    const i = line.indexOf('=');
    if (i > 0) out[line.slice(0, i)] = line.slice(i + 1);
  }
  return out;
}

const VALUE_FLAGS = ['--stage', '--step', '--class', '--show-from', '--profile', '--uid', '--vm', '--shape-sha', '--systemd-version',
  '--forward-ok', '--rollback-ok', '--leftover-file', '--probe-file'];
const BOOL_FLAGS = ['--rollback', '--clear', '--help', '-h'];

function parseFlags(argv) {
  const f = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (BOOL_FLAGS.includes(a)) {
      f[a] = true;
    } else if (VALUE_FLAGS.includes(a)) {
      if (argv[i + 1] === undefined) throw new Error(`${a} needs a value`);
      f[a] = argv[++i];
    } else {
      throw new Error(`unknown argument: ${a}`);
    }
  }
  return f;
}

function recordFromFlags(f, env) {
  const probe = f['--probe-file'] ? parseKeyValues(f['--probe-file']) : {};
  const cronie = {};
  const plain = {};
  for (const [k, v] of Object.entries(probe)) {
    if (k.startsWith('cronie_')) cronie[k.slice(7)] = v;
    else plain[k] = v;
  }
  const leftover = f['--leftover-file'] ? fs.readFileSync(f['--leftover-file'], 'utf8').split('\n').filter(Boolean) : [];
  const r = {
    stage: f['--stage'],
    shapeSha: f['--shape-sha'],
    vm: f['--vm'],
    systemdVersion: f['--systemd-version'],
    forwardOk: f['--forward-ok'] === 'true',
    rollbackOk: f['--rollback-ok'] === 'true',
    leftoverFiles: leftover,
    probe: plain,
    kernel: plain.kernel,
    archUnavailable: plain.os_id !== undefined && plain.os_id !== 'arch',
  };
  if (Object.keys(cronie).length) r.cronie = cronie;
  return writeRecord(r, { env });
}

function run(argv, env) {
  const e = env || process.env;
  const emit = (r) => {
    if (r.stdout) process.stdout.write(r.stdout);
    if (r.stderr) process.stderr.write(r.stderr);
    return r.code;
  };
  const verb = argv[0];
  if (verb === '--help' || verb === '-h') {
    process.stdout.write(`${USAGE}\n`);
    return 0;
  }
  if (!VERBS.includes(verb)) {
    process.stderr.write(`${USAGE}\n`);
    return 2;
  }
  let f;
  try {
    f = parseFlags(argv.slice(1));
  } catch (err) {
    process.stderr.write(`himmelctl cgroup: ${err.message}\n${USAGE}\n`);
    return 2;
  }
  const stage = f['--stage'];
  if (!stage) {
    process.stderr.write(`himmelctl cgroup ${verb}: --stage is required\n`);
    return 2;
  }
  const needStep = verb === 'capture' || verb === 'check';
  if (needStep && !f['--step']) {
    process.stderr.write(`himmelctl cgroup ${verb}: --step is required\n`);
    return 2;
  }
  const refused = (err) => {
    const m = String(err.message);
    process.stderr.write(m.startsWith('REFUSED:') ? `${m}\n` : `REFUSED: ${m}\n`);
    return 1;
  };
  const o = { env: e, showFrom: f['--show-from'], profile: f['--profile'], uid: f['--uid'], rollback: Boolean(f['--rollback']) };
  try {
    if (verb === 'print') return emit(print(stage, { env: e, step: f['--step'] }));
    if (verb === 'capture') {
      capture(stage, f['--step'], o);
      process.stdout.write(`captured stage ${stage} step ${f['--step']}\n`);
      return 0;
    }
    if (verb === 'check') return emit(check(stage, f['--step'], o));
    if (verb === 'plan') {
      process.stdout.write(`${JSON.stringify(plan(stage, { profile: o.profile, uid: o.uid, values: loadValues(undefined, e) }), null, 2)}\n`);
      return 0;
    }
    if (f['--clear']) {
      stageTemplate(loadValues(undefined, e), stage);
      clearRecord(stage, e);
      return 0;
    }
    process.stdout.write(`${recordFromFlags(f, e)}\n`);
    return 0;
  } catch (err) {
    return refused(err);
  }
}

module.exports = {
  STATION_STAGES, USAGE, loadValues, shapeSha, normalize, plan, parseShow, readUnits, capture, check, print, writeRecord, clearRecord, run,
};
