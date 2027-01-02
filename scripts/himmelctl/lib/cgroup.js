'use strict';

const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const STATION_STAGES = ['1a', '1b', '2', '3'];
const DEFAULT_VALUES = path.join(__dirname, '..', '..', 'station-ops', 'cgroup', 'values.json');
const SERVICE_PROPS = ['MainPID', 'NRestarts'];
const VERBS = ['print', 'capture', 'check', 'gate', 'precheck', 'plan', 'record', 'reset', 'status'];
const REPO_ROOT = path.resolve(__dirname, '..', '..', '..');
const GATES = { '1a': '1a', '1a-enforce': '1a', '1c': '1b', '2-ui': '2', '2-cron': '2', '3': '3' };
const GATE_WINDOW = { '2-ui': 'ui_window_s', '2-cron': 'cron_window_s' };
const WARDEN_UNIT = 'himmel-cgroup-warden.service';
const WARDEN_PROPS = ['MemoryHigh', 'MemoryMax', 'MemorySwapMax', 'MemoryLow'];
const WARDEN_FLAG = '"$HOME/.himmel/state/cgroup-warden.observe"';
const WARDEN_WANTS = `"$HOME/.config/systemd/user/default.target.wants/${WARDEN_UNIT}"`;
const CLASSES_SHELL = 'sed -n \'s/^ *"\\(t3code[^"]*\\)": "\\([a-z]*\\)",\\{0,1\\}$/Id=\\1\\nWardenClass=\\2\\n/p\' "$HOME/.himmel/state/cgroup-warden/classes.json"';
const RESET_PROPS = ['MemoryHigh=infinity', 'MemoryMax=infinity', 'MemorySwapMax=infinity', 'MemoryLow=0', 'CPUWeight=100'];
const DESKTOP_RESET_PROPS = ['MemoryLow=0'];
const SLICE_RESET_PROPS = RESET_PROPS.concat(['CPUQuota=', 'IOWeight=100']);
const BATCH_PREFIX = 'himmel-batch';
const WARDEN_SLICE_DROPINS = ['CPUWeight', 'CPUQuota', 'IOWeight', 'MemoryHigh', 'MemoryMax'];
const OBSERVE_GUARD = 'test -e "$HOME/.himmel/state/cgroup-run.observe"';
const OFF_FILE = '"$HOME/.himmel/state/cgroup-run.off"';

const USAGE = `usage: himmelctl cgroup <print|capture|check> --stage <1a|1b|2|3> [--step <OP>] [--rollback]
  print    --stage <n> [--step <OP>]   print the station commands of a stage; refused
                                       without a VM rehearsal record of its current shape
  capture  --stage <n> --step <OP>     save the live values the step names
  check    --stage <n> --step <OP> [--rollback]
                                       PASS (exit 0) or FAIL <unit> <property> <want> <got> (exit 1);
                                       --rollback compares with the capture taken before the step
  reset    [--class <name>]            put every unit the warden touched back to its defaults (stop the warden first)
  status                               the warden's capped workers and protected chiefs; ABORT <reason> (exit 3) with the rollback block
  gate     --stage <1a|1a-enforce|1c|2-ui|2-cron|3>
                                       PASS (exit 0), FAIL <reason> (1) or ABORT <reason> (3) over the sampler history;
                                       1a-enforce counts a cgroup-oom row as reviewed when it holds "reviewed":"runaway"
  precheck --stage <n> <unit>          refuse (exit 1) when live usage is too close to the limit the stage would set,
                                       or when its cron fence would stand without OOMPolicy=continue
  precheck --host                      refuse (exit 1) when ManagedOOMMemoryPressure=kill has no running systemd-oomd,
                                       or a worker scope runs at negative nice; status prints the same as WARN lines
  harness-only verbs: plan --stage <n> --profile <vm|station> [--uid <n>]; record --stage <n> ...
  --show-from <file> reads systemctl show text from a file`;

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

function systemctlCmd(scope, rest) {
  const sudo = scope === 'system' ? 'sudo ' : '';
  return `${sudo}systemctl ${scope === 'user' ? '--user ' : ''}${rest}`;
}

function stepChecks(step, ctx) {
  const gateCmd = step.gate && !ctx.profileFlag ? [`${ctx.himmelctl} cgroup gate --stage ${step.gate}`] : [];
  const precheckCmds = (step.precheck || []).map((u) => `${ctx.valuesEnv}${ctx.himmelctl} cgroup precheck --stage ${ctx.stage}${ctx.profileFlag} ${u}`);
  return [...gateCmd, ...precheckCmds];
}

function planSetPropertyStep(step, units, props, ctx) {
  const sudo = step.scope === 'system' ? 'sudo ' : '';
  const ctlDir = step.scope === 'user' ? '$HOME/.config/systemd/user.control' : '/etc/systemd/system.control';
  const unitsSh = `${ctx.unitsEnv}bash ${ctx.root}/scripts/station-ops/cgroup-units.sh`;
  const sets = [];
  const files = [];
  const rollback = [];
  const abandon = [];
  const changes = {};
  for (const u of units) {
    if (!props[u]) throw new Error(`profile has no values for ${step.op} ${u}`);
    sets.push(systemctlCmd(step.scope, `set-property ${u} ${Object.entries(props[u]).map(([k, v]) => `${k}=${v}`).join(' ')}`));
    for (const k of Object.keys(props[u])) files.push(`${ctlDir}/${u}.d/50-${k}.conf`);
  }
  const guard = files.map((f) => `test ! -e ${f}`).join(' && ');
  const before = [];
  if (step.service) {
    before.push(`rm -f ${OFF_FILE}`, `test -r ${ctx.root}/scripts/station-ops/cgroup-sampler.ts`, `${unitsSh} arm`, `systemctl --user enable --now ${step.service}`, `systemctl --user is-active ${step.service}`); // t13b-ok: prints the operator's own command; nothing is started here
    rollback.push(`touch ${OFF_FILE}`);
    abandon.push(`systemctl --user disable --now ${step.service}`, `${unitsSh} disarm`, `rm -f ${OFF_FILE}`, 'test -s "$HOME/.himmel/cgroup-samples.jsonl"');
  }
  const forward = [[guard, ...stepChecks(step, ctx), ...before, ...sets].join(' && ')];
  for (const u of units) changes[u] = Object.keys(props[u]);
  rollback.push(`${sudo}rm -f ${files.join(' ')}`, systemctlCmd(step.scope, 'daemon-reload')); // t13b-ok: prints systemctl daemon-reload command; no daemon started
  return { changes, guard, forward, rollback, abandon, files };
}

function planDropinStep(step, units, ctx) {
  const sudo = step.scope === 'system' ? 'sudo ' : '';
  const d = step.dropin;
  if (!d || /['%]/.test(d.content)) throw new Error(`${step.op}: dropin content must be set and free of ' and %`);
  const files = [d.path];
  if (!Array.isArray(step.changes) || !step.changes.length) throw new Error(`${step.op}: a dropin step names the properties it changes`);
  const guard = `test ! -e ${d.path}`;
  const changes = {};
  for (const u of units) changes[u] = step.changes;
  const forward = [
    [guard, ...stepChecks(step, ctx), `printf '${d.content.replace(/\n/g, '\\n')}' | ${sudo}install -D -m 0644 /dev/stdin ${d.path}`].join(' && '),
    systemctlCmd(step.scope, 'daemon-reload'), // t13b-ok: prints systemctl daemon-reload command; no daemon started
  ];
  const rollback = [`${sudo}rm -f ${d.path}`, systemctlCmd(step.scope, 'daemon-reload')]; // t13b-ok: prints systemctl daemon-reload command; no daemon started
  return { changes, guard, forward, rollback, abandon: [], files };
}

function stepShowCmd(step, units, props) {
  if (step.kind === 'warden-enforce') {
    return `systemctl --user show '${units.join("' '")}' -p Id${WARDEN_PROPS.map((n) => ` -p ${n}`).join('')}; echo; ${CLASSES_SHELL}`;
  }
  const names = [];
  for (const u of units) for (const k of Object.keys(props[u] || {})) if (!names.includes(k)) names.push(k);
  const withService = units.some((u) => u.endsWith('.service')) && step.kind !== 'warden-enable';
  return `systemctl ${step.scope === 'user' ? '--user ' : ''}show ${units.join(' ')} -p Id${names.concat(withService ? SERVICE_PROPS : []).map((n) => ` -p ${n}`).join('')}`;
}

function planStep(step, profile, uid, ctx) {
  const units = step.units.map((u) => expandUid(u, uid));
  const props = {};
  for (const [u, p] of Object.entries((profile.values && profile.values[step.op]) || {})) props[expandUid(u, uid)] = p;
  const unitsSh = `${ctx.unitsEnv}bash ${ctx.root}/scripts/station-ops/cgroup-units.sh`;
  let detail;
  if (step.kind === 'set-property') {
    detail = planSetPropertyStep(step, units, props, ctx);
  } else if (step.kind === 'warden-enable') {
    const changes = {};
    for (const u of units) {
      props[u] = step.want;
      changes[u] = Object.keys(step.want);
    }
    const guard = `test ! -L ${WARDEN_WANTS}`;
    const station = !ctx.profileFlag;
    const forward = [[guard, ...(station ? [] : [`${unitsSh} arm`]), `test -r ${ctx.root}/scripts/station-ops/cgroup-warden.ts`, 'mkdir -p "$HOME/.himmel/state"', `touch ${WARDEN_FLAG}`, `systemctl --user enable --now ${WARDEN_UNIT}`, `systemctl --user is-active ${WARDEN_UNIT}`, 'sleep 10'].join(' && ')]; // t13b-ok: prints the operator's own command; nothing is started here
    const rollback = [`systemctl --user disable --now ${WARDEN_UNIT}`, `${ctx.himmelctl} cgroup reset`, `rm -f ${WARDEN_FLAG}`, ...(station ? [] : [`${unitsSh} disarm`])];
    detail = { changes, guard, forward, rollback, abandon: [], files: [] };
  } else if (step.kind === 'warden-enforce') {
    const guard = `test -e ${WARDEN_FLAG}`;
    const pre = step.gate && !ctx.profileFlag ? [`${ctx.himmelctl} cgroup gate --stage ${step.gate}`] : [];
    const forward = [[guard, ...pre, `rm ${WARDEN_FLAG}`, 'sleep 30'].join(' && ')];
    const rollback = [`touch ${WARDEN_FLAG}`, `systemctl --user stop ${WARDEN_UNIT}`, `${ctx.himmelctl} cgroup reset`, `systemctl --user start ${WARDEN_UNIT}`, 'sleep 30']; // t13b-ok: prints the operator's own command; nothing is started here
    detail = { changes: {}, guard, forward, rollback, abandon: [], files: [] };
  } else if (step.kind === 'arm-enforce') {
    const guard = OBSERVE_GUARD;
    const forward = [[guard, ...stepChecks(step, ctx), `${ctx.profileFlag ? '' : 'CGROUP_UNITS_VALUES= '}${unitsSh} arm --enforce`].join(' && ')];
    const rollback = [`${unitsSh} arm`];
    const changes = {};
    for (const u of units) changes[u] = Object.keys(props[u] || {});
    detail = { changes, guard, forward, rollback, abandon: [], files: [] };
  } else if (step.kind === 'dropin') {
    detail = planDropinStep(step, units, ctx);
  } else {
    throw new Error(`${step.op}: unknown kind ${step.kind}`);
  }
  const show = stepShowCmd(step, units, props);
  return { op: step.op, kind: step.kind, scope: step.scope, sudo: step.scope === 'system', gate: step.gate || null, needs: step.needs || null, units, props, ...detail, show };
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
  const root = o.root || REPO_ROOT;
  const needsTree = template.steps.some((s) => Boolean(s.service) || Boolean(s.precheck) || s.kind === 'arm-enforce' || s.kind.startsWith('warden-'));
  if (needsTree && /[^A-Za-z0-9/._-]/.test(root)) throw new Error(`the checkout path '${root}' cannot go into a command`);
  const station = name === 'station';
  const ctx = {
    stage,
    root,
    himmelctl: station ? 'himmelctl' : `node ${root}/scripts/himmelctl/bin.js`,
    profileFlag: station ? '' : ` --profile ${name}`,
    unitsEnv: station ? '' : `CGROUP_UNITS_VALUES="$HOME/himmel_tmp/units-${name}.json" `,
    valuesEnv: station ? '' : `HIMMEL_CGROUP_VALUES="$HOME/himmel_tmp/units-${name}.json" `,
  };
  const steps = template.steps.map((s) => planStep(s, profile, uid, ctx));
  template.steps.forEach((s, i, all) => {
    for (const [prop, want] of Object.entries(s.needs || {})) {
      const gives = (t) => t.kind === 'dropin' && t.units.some((u) => s.units.includes(u)) && String(t.dropin.content).split('\n').includes(`${prop}=${want}`);
      const j = all.slice(0, i).findIndex(gives);
      if (j >= 0) {
        const standing = steps[i].files.map((f) => `test ! -e ${f}`).join(' && ');
        steps[j].rollback[0] = `{ ${standing} || { echo 'REFUSED: the ${s.op} fence files still stand, run the ${s.op} rollback first and stop here' >&2; false; }; } && ${steps[j].rollback[0]}`;
        continue;
      }
      const later = all.slice(i + 1).find(gives);
      throw new Error(`${s.op} needs ${prop}=${want} on ${s.units.join(' ')} from an earlier dropin step, ${later ? `but ${later.op} comes after it` : 'and the template has none'}`);
    }
  });
  const out = {
    stage,
    profile: name,
    uid: Number(uid),
    shape_sha: shapeSha(stage, values),
    standins: template.standins || [],
    requires: template.requires || null,
    needs_tree: needsTree,
    steps,
  };
  const enforce = steps.find((s) => s.kind === 'arm-enforce');
  if (station && enforce) {
    for (const [k, v] of Object.entries(enforce.props['himmel-batch.slice'])) {
      if (Number(normalize(k, v)) !== values.class_values.batch_slice[k]) {
        throw new Error(`${enforce.op}: ${k} ${v} of the station profile differs from class_values.batch_slice.${k}, which cgroup-units.sh writes`);
      }
    }
  }
  if (!station && needsTree) {
    const scaled = JSON.parse(JSON.stringify(values));
    for (const [k, v] of Object.entries(enforce ? enforce.props['himmel-batch.slice'] : {})) scaled.class_values.batch_slice[k] = Number(normalize(k, v));
    out.units_values = scaled;
  }
  return out;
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
      out[id] = Object.assign(out[id] || {}, props);
    }
  }
  return out;
}

function readUnits(o) {
  let text;
  if (o.showFrom) {
    text = fs.readFileSync(o.showFrom, 'utf8');
  } else {
    const args = (o.scope === 'user' ? ['--user'] : []).concat(['show'], ...['Id'].concat(o.props).map((p) => ['-p', p]), ['--'], o.units);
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

function readClasses(env) {
  try {
    return JSON.parse(fs.readFileSync(path.join(stateDir(env), 'cgroup-warden', 'classes.json'), 'utf8'));
  } catch (_) {
    return {};
  }
}

function liveWarden(s, o) {
  let text;
  if (o.showFrom) {
    text = fs.readFileSync(o.showFrom, 'utf8');
  } else {
    const r = spawnSync('systemctl', ['--user', 'show', ...s.units, ...['Id', ...WARDEN_PROPS].flatMap((p) => ['-p', p])], { encoding: 'utf8', env: o.env });
    if (r.error || r.status !== 0) throw new Error(`systemctl show ${s.units.join(' ')} failed: ${r.error ? r.error.message : r.stderr}`);
    text = [r.stdout, ...Object.entries(readClasses(o.env)).map(([u, c]) => `Id=${u}\nWardenClass=${c}`)].join('\n\n');
  }
  return Object.fromEntries(Object.entries(parseShow(text)).filter(([, p]) => p.MemoryHigh !== undefined));
}

function classified(live) {
  return Object.fromEntries(Object.entries(live).filter(([, p]) => p.WardenClass === 'worker' || p.WardenClass === 'chief'));
}

function wardenFails(all, values) {
  const { worker, chief } = values.class_values;
  const live = classified(all);
  if (!Object.keys(live).length) return ['FAIL - - a-classified-scope no classified scope'];
  const fails = [];
  for (const [unit, p] of Object.entries(live)) {
    if (p.WardenClass === 'chief') {
      const low = Number(p.MemoryLow);
      if (!(low > 0 && low <= chief.MemoryLow)) fails.push(`FAIL ${unit} MemoryLow 1..${chief.MemoryLow} ${p.MemoryLow}`);
      continue;
    }
    const high = Number(p.MemoryHigh);
    if (!(high >= worker.MemoryHigh)) fails.push(`FAIL ${unit} MemoryHigh >=${worker.MemoryHigh} ${p.MemoryHigh}`);
    const max = high + (worker.MemoryMax - worker.MemoryHigh);
    if (Number(p.MemoryMax) !== max) fails.push(`FAIL ${unit} MemoryMax ${Number.isFinite(max) ? max : worker.MemoryMax} ${p.MemoryMax}`);
    if (!(Number(p.MemorySwapMax) >= worker.MemorySwapMax)) fails.push(`FAIL ${unit} MemorySwapMax >=${worker.MemorySwapMax} ${p.MemorySwapMax}`);
  }
  return fails;
}

function writeCapture(stage, step, units, env) {
  const file = capturePath(stage, step, env);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, `${JSON.stringify({ stage, step, captured_at: new Date().toISOString(), units }, null, 2)}\n`);
  return file;
}

function capture(stage, step, o) {
  const s = findStep(stage, step, o);
  if (s.kind === 'warden-enforce') {
    const live = classified(liveWarden(s, o));
    return writeCapture(stage, step, Object.fromEntries(Object.entries(live).map(([u, p]) => [u, pick(p, WARDEN_PROPS)])), o.env);
  }
  const live = liveFor(s, o.showFrom);
  for (const u of s.units) {
    if (!live[u]) throw new Error(`REFUSED: the show output has no block for ${u}`);
  }
  const units = Object.create(null);
  for (const u of s.units) {
    const want = Object.keys(s.props[u] || {}).concat(u.endsWith('.service') && s.kind !== 'warden-enable' ? SERVICE_PROPS : []);
    units[u] = Object.create(null);
    for (const k of want) {
      if (live[u][k] === undefined) throw new Error(`REFUSED: the show output has no ${k} for ${u}`);
      units[u][k] = live[u][k];
    }
  }
  return writeCapture(stage, step, units, o.env);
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
  const enforce = s.kind === 'warden-enforce';
  const live = enforce ? liveWarden(s, o) : liveFor(s, o.showFrom);
  const fails = [];
  const cmp = (unit, prop, want, got) => {
    if (want !== got) fails.push(`FAIL ${unit} ${prop} ${show(want)} ${show(got === undefined ? '<absent>' : got)}`);
  };
  const liveVal = (u, k) => (live[u] && live[u][k] !== undefined ? normalize(k, live[u][k]) : undefined);
  if (enforce && !o.rollback) {
    fails.push(...wardenFails(live, loadValues(undefined, o.env)));
  } else if (o.rollback) {
    for (const u of enforce ? Object.keys(cap).filter((n) => live[n]) : s.units) {
      for (const [k, v] of Object.entries(cap[u] || {})) cmp(u, k, normalize(k, v), liveVal(u, k));
    }
    const late = enforce ? Object.keys(classified(live)).filter((u) => !cap[u] && live[u].WardenClass === 'worker') : [];
    for (const u of late) {
      for (const k of ['MemoryHigh', 'MemoryMax', 'MemorySwapMax']) cmp(u, k, normalize(k, 'infinity'), liveVal(u, k));
    }
  } else {
    for (const u of s.units) {
      for (const [k, v] of Object.entries(s.props[u] || {})) cmp(u, k, normalize(k, v), liveVal(u, k));
      for (const k of s.changes[u] || []) {
        if (cap[u] && cap[u][k] !== undefined && normalize(k, cap[u][k]) === normalize(k, s.props[u][k])) {
          fails.push(`FAIL ${u} ${k} ${show(normalize(k, s.props[u][k]))} <already-set>`);
        }
      }
      if (u.endsWith('.service') && s.kind !== 'warden-enable') {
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

function renderBlocks(stage, p, only, refused, applied) {
  const steps = p.steps.filter((s) => !only || s.op === only);
  const lines = [`# stage ${stage}, shape ${p.shape_sha}`];
  const ctl = (verb, s, extra) => `himmelctl cgroup ${verb} --stage ${stage} --step ${s.op}${extra || ''}`;
  for (const s of refused === 'rollback' ? [] : steps) {
    if (refused && refused[s.op]) {
      lines.push('', `# ${s.op} REFUSED: ${refused[s.op]}`);
      continue;
    }
    lines.push('', `# ${s.op} (${s.sudo ? 'sudo' : 'no sudo'})`, ctl('capture', s), ...s.forward, s.show, ctl('check', s));
  }
  for (const s of steps.slice().reverse()) {
    const abandon = s.abandon.length ? ['# only when Layer A is abandoned, not paused, also run:'].concat(s.abandon.map((c) => `#   ${c}`)) : [];
    const block = [...s.rollback, ...abandon, s.show, ctl('check', s, ' --rollback')];
    if (applied && !applied(s.op)) {
      lines.push('', `# rollback ${s.op}: SKIPPED, no capture for this step, so it was not applied from this block. Only if you applied it by hand:`, ...block.map((c) => `#   ${c.replace(/^#\s*/, '')}`));
    } else {
      lines.push('', `# rollback ${s.op}`, ...block);
    }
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
  const refused = {};
  for (const s of p.steps) {
    if (!s.gate || (o.step && s.op !== o.step)) continue;
    const g = gate(s.gate, { env });
    if (g.code === 0) continue;
    const why = `gate --stage ${s.gate}: ${g.stdout.split('\n')[0]}`;
    if (o.step) return { code: 1, stdout: '', stderr: `REFUSED: ${why}\n` };
    refused[s.op] = why;
  }
  return { code: 0, stdout: renderBlocks(stage, p, o.step, refused), stderr: '' };
}

function samplesFile(env) {
  return env.HIMMEL_CGROUP_SAMPLES || path.join(env.HOME || os.homedir(), '.himmel', 'cgroup-samples.jsonl');
}

function eventsFile(env) {
  return env.HIMMEL_CGROUP_EVENTS_LEDGER || path.join(env.HOME || os.homedir(), '.himmel', 'cgroup-events.jsonl');
}

function parseRow(line) {
  try {
    const r = JSON.parse(line);
    return r && !Number.isNaN(Date.parse(r.ts)) ? r : null;
  } catch {
    return null;
  }
}

function readJsonl(file) {
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (err) {
    if (err.code === 'ENOENT') return [];
    throw err;
  }
  return text.split('\n').map(parseRow).filter(Boolean);
}

function groupDelta(prev, cur, unit, counter) {
  const a = prev && prev.groups && prev.groups[unit];
  const b = cur && cur.groups && cur.groups[unit];
  if (!a || !b || prev.boot_id !== cur.boot_id || a.cgroup_id !== b.cgroup_id) return null;
  if (typeof a[counter] !== 'number' || typeof b[counter] !== 'number') return null;
  return b[counter] - a[counter];
}

function clearedAt(stage, values, env) {
  if (!validRecord(stage, values, env)) return 0;
  return Date.parse(JSON.parse(fs.readFileSync(recordFile(stage, env), 'utf8')).rehearsed_at) || 0;
}

function abortBlock(stage, values, env) {
  const p = plan(stage, { profile: 'station', values });
  return renderBlocks(stage, p, undefined, 'rollback', (op) => fs.existsSync(capturePath(stage, op, env)));
}

function gapFail(rows, start, now, maxGapS) {
  if (!rows.length) return 'no sample rows';
  const times = [start, ...rows.map((r) => Date.parse(r.ts)), now];
  for (let i = 1; i < times.length; i++) {
    if (times[i] - times[i - 1] > maxGapS * 1000) return `gap of ${Math.round((times[i] - times[i - 1]) / 60000)} min after ${new Date(times[i - 1]).toISOString()}`;
  }
  return null;
}

function stateMtime(env, ...parts) {
  try {
    return fs.statSync(path.join(stateDir(env), ...parts)).mtimeMs;
  } catch (_) {
    return null;
  }
}

function gate1c({ all, rows, events, values, env, now }) {
  const cfg = values.class_values.gate;
  const fail = (why) => ({ code: 1, stdout: `FAIL ${why}\n`, stderr: '' });
  const observed = stateMtime(env, 'cgroup-warden.observe');
  if (observed === null) return fail('the warden is not observing (no cgroup-warden.observe file)');
  if (now - observed < cfg.window_s * 1000) return fail(`observe mode began ${Math.floor((now - observed) / 3600000)}h ago, the gate needs ${cfg.window_s / 3600}h`);
  const classifiedAt = stateMtime(env, 'cgroup-warden', 'classes.json');
  if (classifiedAt === null) return fail('the warden has classified nothing (no classes.json)');
  if (now - classifiedAt > cfg.max_gap_s * 1000) return fail(`the warden last classified ${Math.floor((now - classifiedAt) / 60000)} min ago`);
  const ooms = events.filter((e) => e.cause === 'cgroup-oom' && String(e.unit).startsWith(BATCH_PREFIX));
  const open = ooms.find((e) => !e.reviewed);
  if (open) return fail(`unreviewed cgroup-oom for ${open.unit} at ${open.ts}`);
  let kills = 0;
  const measured = [];
  for (let i = 1; i < all.length; i++) {
    const delta = (c) => groupDelta(all[i - 1], all[i], 'himmel-batch.slice', c);
    if (delta('oom_kill') !== null) measured.push([Date.parse(all[i - 1].ts), Date.parse(all[i].ts)]);
    kills += delta('oom_group_kill') || delta('oom_kill') || 0;
    if (delta('high') > 0 && !events.some((e) => e.cause === 'high-reviewed' && Date.parse(e.ts) >= Date.parse(all[i].ts))) {
      return fail(`himmel-batch.slice high rose at ${all[i].ts} with no high-reviewed row after it`);
    }
  }
  const missing = kills - ooms.filter((e) => measured.some(([from, to]) => Date.parse(e.ts) > from && Date.parse(e.ts) <= to)).length;
  if (missing > 0) return fail(`unrecorded=${missing} batch kills`);
  const slots = Number(env.HIMMEL_SUITE_SLOTS) || cfg.slots;
  const over = rows.find((r) => r.counts && r.counts.batch_suite_units > slots + (r.counts.stopped_workers || 0));
  if (over) return fail(`${over.counts.batch_suite_units} live batch suite units with ${slots} slots and ${over.counts.stopped_workers || 0} stopped workers at ${over.ts}`);
  const scopes = rows.flatMap((r) => Object.values(r.groups || {})).filter((g) => g.class === 'worker' || g.class === 'chief');
  if (!scopes.length) return fail('no sample holds a warden-classified scope');
  const peak = scopes.filter((g) => g.class === 'worker' && typeof g.peak === 'number').reduce((m, g) => Math.max(m, g.peak), 0);
  const w = values.class_values.worker;
  const cap = Math.max(w.MemoryMax, peak + cfg.cap_headroom_bytes);
  if (cap > w.MemoryMax) return fail(`worker peak ${peak} needs class_values.worker MemoryHigh=${cap - (w.MemoryMax - w.MemoryHigh)} MemoryMax=${cap} before enforce`);
  return { code: 0, stdout: `PASS rows=${rows.length} worker_peak=${peak} worker_cap=${cap} oom_kills=${ooms.length}\n`, stderr: '' };
}

function groupValues(rows, unit, key) {
  return rows.map((r) => r.groups && r.groups[unit] && r.groups[unit][key]).filter((v) => typeof v === 'number');
}

function thin(count, rows, values) {
  const need = values.class_values.gate.min_coverage;
  if (!(typeof need === 'number' && need > 0 && need <= 1)) return `${count} of ${rows.length} rows, need min_coverage, a fraction above 0 and up to 1, which the values file lacks or holds otherwise`;
  return count < need * rows.length ? `${count} of ${rows.length} rows, need ${need * 100}%` : null;
}

function p99(sorted) {
  return sorted[Math.ceil(sorted.length * 0.99) - 1];
}

function gateUi({ rows, values }) {
  const limit = values.class_values.gate.ui_peak_bytes;
  if (!rows.some((r) => r.groups && r.groups['himmel-ui.service'])) return { code: 1, stdout: 'FAIL himmel-ui.service never sampled\n', stderr: '' };
  const peaks = groupValues(rows, 'himmel-ui.service', 'peak');
  if (!peaks.length) return { code: 1, stdout: 'FAIL himmel-ui.service has no windowed peak (the per-fd peak reset needs kernel 6.12)\n', stderr: '' };
  const short = thin(peaks.length, rows, values);
  if (short) return { code: 1, stdout: `FAIL himmel-ui.service has a windowed peak in only ${short}\n`, stderr: '' };
  const peak = Math.max(...peaks);
  if (peak > limit) return { code: 1, stdout: `FAIL himmel-ui.service peak ${peak} is above ${limit}\n`, stderr: '' };
  return { code: 0, stdout: `PASS rows=${rows.length} ui_peak=${peak}\n`, stderr: '' };
}

function gateCron({ rows, values }) {
  const cfg = values.class_values.gate;
  const fail = (why) => ({ code: 1, stdout: `FAIL ${why}\n`, stderr: '' });
  const seen = rows.filter((r) => r.groups && r.groups['cronie.service']);
  if (!seen.length) return fail('cronie.service never sampled');
  const short = thin(seen.length, rows, values);
  if (short) return fail(`cronie.service sampled in only ${short}`);
  let changed = null;
  for (let i = 1; i < seen.length; i++) {
    if (seen[i].boot_id !== seen[i - 1].boot_id || seen[i].groups['cronie.service'].cgroup_id !== seen[i - 1].groups['cronie.service'].cgroup_id) changed = seen[i].ts;
  }
  if (changed) return fail(`cronie.service cgroup id changed at ${changed}, the 7 days restart from it`);
  const peaks = groupValues(rows, 'cronie.service', 'peak');
  if (!peaks.length) return fail('cronie.service has no memory.peak reading');
  const thinPeaks = thin(peaks.length, rows, values);
  if (thinPeaks) return fail(`cronie.service has a memory.peak reading in only ${thinPeaks}`);
  const peak = Math.max(...peaks);
  if (peak > cfg.cron_peak_bytes) return fail(`cronie.service peak ${peak} is above ${cfg.cron_peak_bytes}; the fence would be MemoryHigh=${peak + cfg.fence_headroom_bytes} MemoryMax=${peak + 2 * cfg.fence_headroom_bytes}`);
  return { code: 0, stdout: `PASS rows=${rows.length} cronie_peak=${peak} cgroup_id=${seen[0].groups['cronie.service'].cgroup_id}\n`, stderr: '' };
}

function gateCeiling({ rows, events, values }) {
  const cfg = values.class_values.gate;
  const fail = (why) => ({ code: 1, stdout: `FAIL ${why}\n`, stderr: '' });
  const kill = events.find((e) => e.cause === 'cgroup-oom' && e.class === 'chief');
  if (kill) return fail(`cgroup-oom for chief ${kill.unit} at ${kill.ts}`);
  let chiefs = 0;
  for (let i = 0; i < rows.length; i++) {
    for (const [unit, g] of Object.entries(rows[i].groups || {})) {
      if (g.class !== 'chief') continue;
      chiefs++;
      for (const counter of ['high', 'max']) {
        if (groupDelta(rows[i - 1], rows[i], unit, counter) > 0) return fail(`${unit} ${counter} rose at ${rows[i].ts}`);
      }
    }
  }
  if (!chiefs) return fail('no sample holds a chief scope');
  if (!rows.some((r) => r.groups && r.groups['app-t3code.slice'])) return fail('app-t3code.slice never sampled');
  const current = groupValues(rows, 'app-t3code.slice', 'current').sort((a, b) => a - b);
  if (!current.length) return fail('app-t3code.slice has no memory.current reading');
  const thinCurrent = thin(current.length, rows, values);
  if (thinCurrent) return fail(`app-t3code.slice has a memory.current reading in only ${thinCurrent}`);
  const top = p99(current);
  if (top >= cfg.ceiling_p99_bytes) return fail(`app-t3code.slice p99 memory.current ${top} is not under ${cfg.ceiling_p99_bytes}`);
  const swap = groupValues(rows, 'app-t3code.slice', 'swap').sort((a, b) => a - b);
  if (!swap.length) return fail('app-t3code.slice has no swap reading');
  const thinSwap = thin(swap.length, rows, values);
  if (thinSwap) return fail(`app-t3code.slice has a swap reading in only ${thinSwap}`);
  const swapTop = p99(swap);
  if (swapTop >= cfg.ceiling_swap_p99_bytes) return fail(`app-t3code.slice p99 swap ${swapTop} is not under ${cfg.ceiling_swap_p99_bytes}; MemorySwapMax would be ${swapTop + cfg.fence_headroom_bytes}`);
  return { code: 0, stdout: `PASS rows=${rows.length} p99=${top} swap_p99=${swapTop}\n`, stderr: '' };
}

function gate(name, o) {
  const env = (o && o.env) || process.env;
  const now = o && o.now !== undefined ? o.now : Date.now();
  if (!Object.prototype.hasOwnProperty.call(GATES, name)) return { code: 2, stdout: '', stderr: `himmelctl cgroup gate: no gate ${name} (have ${Object.keys(GATES).join(', ')})\n` };
  const values = loadValues(undefined, env);
  const cfg = values.class_values.gate;
  const stage = GATES[name];
  const events = readJsonl(eventsFile(env));
  const since = clearedAt(stage, values, env);
  const abort = events.filter((e) => e.cause === 'abort' && Date.parse(e.ts) > since).pop();
  if (abort) return { code: 3, stdout: `ABORT ${abort.reason || abort.unit} at ${abort.ts}\n${abortBlock(stage, values, env)}`, stderr: '' };
  const fail = (why) => ({ code: 1, stdout: `FAIL ${why}\n`, stderr: '' });
  const start = now - (cfg[GATE_WINDOW[name]] || cfg.window_s) * 1000;
  const within = (r) => Date.parse(r.ts) >= start && Date.parse(r.ts) <= now;
  const all = readJsonl(samplesFile(env));
  const rows = all.filter(within);
  const gap = gapFail(rows, start, now, cfg.max_gap_s);
  if (gap) return fail(gap);
  if (name === '1c') return gate1c({ all, rows, events, values, env, now });
  const inWindow = events.filter(within);
  if (name === '2-ui') return gateUi({ rows, values });
  if (name === '2-cron') return gateCron({ rows, values });
  if (name === '3') return gateCeiling({ rows, events: inWindow, values });
  const ooms = inWindow.filter((e) => e.cause === 'cgroup-oom');
  const batchOom = (e) => String(e.unit).startsWith(BATCH_PREFIX);
  let kills = 0;
  const measured = [];
  for (let i = 1; i < rows.length; i++) {
    const delta = (c) => groupDelta(rows[i - 1], rows[i], 'himmel-batch.slice', c);
    if (delta('oom_kill') !== null) measured.push([Date.parse(rows[i - 1].ts), Date.parse(rows[i].ts)]);
    kills += delta('oom_group_kill') || delta('oom_kill') || 0;
  }
  const inMeasured = (e) => measured.some(([from, to]) => Date.parse(e.ts) > from && Date.parse(e.ts) <= to);
  const missing = Math.max(0, kills - ooms.filter((e) => batchOom(e) && inMeasured(e)).length);

  if (name === '1a-enforce') {
    const open = rows.filter((r) => r.batch_capped !== true).length;
    if (open) return fail(`himmel-batch.slice had no cap in ${open} of ${rows.length} samples`);
    const bad = ooms.find((e) => !batchOom(e) || e.reviewed !== 'runaway');
    if (bad) return fail(`unreviewed cgroup-oom for ${bad.unit} at ${bad.ts}`);
    if (missing) return fail(`unrecorded=${missing} batch kills`);
    return { code: 0, stdout: `PASS rows=${rows.length} oom_kills=${ooms.length}\n`, stderr: '' };
  }

  const runs = inWindow.filter((e) => e.cause === 'scoped' || e.cause === 'unscoped');
  const peaks = runs.filter((e) => e.cause === 'scoped' && typeof e.peak_bytes === 'number').map((e) => e.peak_bytes).sort((a, b) => a - b);
  if (peaks.length < cfg.min_scoped) return fail(`${peaks.length} scoped runs with a peak, need ${cfg.min_scoped}`);
  const share = peaks.length / runs.length;
  if (share < cfg.min_scoped_ratio) return fail(`scoped share ${share.toFixed(2)} of ${runs.length} runs, need ${cfg.min_scoped_ratio}`);
  const batch = rows.map((r) => r.groups && r.groups['himmel-batch.slice'] && r.groups['himmel-batch.slice'].current).filter((v) => typeof v === 'number');
  if (!batch.length) return fail('himmel-batch.slice never sampled');
  const batchMax = batch.reduce((m, v) => Math.max(m, v), 0);
  if (batchMax > cfg.batch_max_bytes) return fail(`himmel-batch.slice at ${batchMax} bytes, above ${cfg.batch_max_bytes}`);
  const cap = Math.max(values.class_values.suite.MemoryMax, peaks[peaks.length - 1] + cfg.cap_headroom_bytes);
  const typical = peaks[Math.floor(peaks.length / 2)];
  const slots = cfg.slots * typical < cfg.batch_max_bytes ? cfg.slots : Math.max(2, Math.floor(cfg.batch_max_bytes / typical));
  const unrecorded = missing ? ` unrecorded=${missing}` : '';
  return { code: 0, stdout: `PASS rows=${rows.length} scoped=${peaks.length} share=${share.toFixed(2)} batch_max=${batchMax} suite_cap=${cap} slots=${slots}${unrecorded}\n`, stderr: '' };
}

function precheck(stage, unit, o) {
  const values = loadValues(undefined, o.env);
  const name = o.profile || 'station';
  const p = plan(stage, { profile: name, uid: o.uid === undefined ? process.getuid() : o.uid, values });
  const step = p.steps.find((s) => s.props[unit] && (s.props[unit].MemoryHigh || s.props[unit].MemorySwapMax));
  if (!step) return { code: 1, stdout: '', stderr: `REFUSED: stage ${stage} sets no memory limit on ${unit}\n` };
  const needs = step.needs || {};
  const live = readUnits({ scope: step.scope, units: [unit], props: ['MemoryCurrent', 'MemorySwapCurrent'].concat(Object.keys(needs)), showFrom: o.showFrom })[unit] || {};
  const margins = values.profiles[name].precheck;
  const fails = [];
  for (const [prop, want] of Object.entries(needs)) {
    if (live[prop] === undefined || live[prop] === '') fails.push(`REFUSED: ${unit} ${prop} is unreadable (absent)`);
    else if (live[prop] !== want) fails.push(`REFUSED: ${unit} ${prop} is ${live[prop]}, the fence needs ${want} (run ${p.steps.find((t) => t.kind === 'dropin' && (t.changes[unit] || []).includes(prop)).op} first)`);
  }
  for (const [limit, usage] of [['MemoryHigh', 'MemoryCurrent'], ['MemorySwapMax', 'MemorySwapCurrent']]) {
    if (!step.props[unit][limit]) continue;
    const raw = live[usage] === '[not set]' ? '0' : live[usage];
    if (!/^\d+$/.test(String(raw))) {
      fails.push(`REFUSED: ${unit} ${usage} is unreadable (${raw === undefined ? 'absent' : raw})`);
      continue;
    }
    const want = Number(normalize(limit, step.props[unit][limit]));
    if (Number(raw) + margins[limit] > want) fails.push(`REFUSED: ${unit} ${usage} ${raw} is within ${margins[limit]} of the new ${limit} ${want}`);
  }
  if (fails.length) return { code: 1, stdout: '', stderr: `${fails.join('\n')}\n` };
  return { code: 0, stdout: 'PASS\n', stderr: '' };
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

function touchedUnits(env, cls) {
  let text;
  try {
    text = fs.readFileSync(path.join(stateDir(env), 'cgroup-warden', 'touched.jsonl'), 'utf8');
  } catch (err) {
    if (err.code === 'ENOENT') return [];
    throw err;
  }
  const units = new Map();
  for (const line of text.split('\n')) {
    let r;
    try {
      r = JSON.parse(line);
    } catch (_) {
      continue;
    }
    if (!r || !r.unit || !r.dir) continue;
    units.set(r.dir, { unit: r.unit, dir: r.dir, cls: r.class, capped: r.class === 'slice' || Boolean(units.get(r.dir) && units.get(r.dir).capped), oomAdj: Boolean(r.oom_adj) || Boolean(units.get(r.dir) && units.get(r.dir).oomAdj) });
  }
  return [...units.values()].filter((t) => !cls || t.cls === cls);
}

function restoreOomAdj(unit, dir, env) {
  const proc = env.HIMMEL_CGROUP_PROC || '/proc';
  let pids;
  try {
    pids = fs.readFileSync(path.join(dir, 'cgroup.procs'), 'utf8').split('\n').filter(Boolean);
  } catch (err) {
    return err.code === 'ENOENT' ? '' : `FAIL ${unit}: ${err.message}\n`;
  }
  let failures = '';
  for (const pid of pids) {
    try {
      const member = fs.readFileSync(path.join(proc, pid, 'cgroup'), 'utf8').split('\n').some((l) => l.endsWith(`/${unit}`));
      if (member) fs.writeFileSync(path.join(proc, pid, 'oom_score_adj'), '300\n');
    } catch (err) {
      if (err.code !== 'ENOENT' && err.code !== 'ESRCH') failures += `FAIL ${unit}: ${err.message}\n`;
    }
  }
  return failures;
}

function runtimeDropins(unit, env) {
  return path.join(env.XDG_RUNTIME_DIR || `/run/user/${process.getuid()}`, 'systemd', 'user.control', `${unit}.d`);
}

function revertRuntimeCaps(unit, env, sc, props = WARDEN_SLICE_DROPINS) {
  const dir = runtimeDropins(unit, env);
  let failures = '';
  for (const prop of props) {
    try {
      fs.rmSync(path.join(dir, `50-${prop}.conf`), { force: true });
    } catch (err) {
      failures += `FAIL ${unit}: ${err.message}\n`;
    }
  }
  const reload = sc(['daemon-reload']); // t13b-ok: one-shot reload of the operator's own user manager after reset, no service started
  if (reload.status !== 0) failures += `FAIL ${unit}: ${reload.error ? reload.error.message : reload.stderr}\n`;
  return failures;
}

function reset(o) {
  const env = o.env || process.env;
  const sc = (args) => spawnSync('systemctl', ['--user', ...args], { encoding: 'utf8', env });
  let stdout = '';
  let stderr = '';
  for (const t of touchedUnits(env, o.cls)) {
    if (!fs.existsSync(t.dir)) {
      const prop = { desktop: 'MemoryLow', idle: 'CPUWeight' }[t.cls];
      const backWhenReopened = prop && fs.existsSync(path.join(runtimeDropins(t.unit, env), `50-${prop}.conf`));
      if (backWhenReopened) stderr += revertRuntimeCaps(t.unit, env, sc, [prop]);
      continue;
    }
    if (t.cls === 'idle') {
      stderr += revertRuntimeCaps(t.unit, env, sc, ['CPUWeight']);
    } else if (t.capped && t.unit === `${BATCH_PREFIX}.slice`) {
      stderr += revertRuntimeCaps(t.unit, env, sc);
    } else {
      const set = sc(['set-property', '--runtime', t.unit, ...(t.capped ? SLICE_RESET_PROPS : t.cls === 'desktop' ? DESKTOP_RESET_PROPS : RESET_PROPS)]);
      if (set.status !== 0) stderr += `FAIL ${t.unit}: ${set.error ? set.error.message : set.stderr}\n`;
    }
    if (t.oomAdj) stderr += restoreOomAdj(t.unit, t.dir, env);
    stdout += sc(['show', t.unit, '-p', 'Id', ...WARDEN_PROPS.concat('CPUWeight').flatMap((p) => ['-p', p])]).stdout || '';
  }
  return { code: stderr ? 1 : 0, stdout, stderr };
}

function newestStage(env) {
  let newest = '1b';
  let at = -1;
  let names = [];
  try {
    names = fs.readdirSync(captureDir(env));
  } catch (_) {
    names = [];
  }
  for (const n of names) {
    const m = /^stage-(1a|1b|2|3)-.*\.json$/.exec(n);
    if (!m) continue;
    const t = fs.statSync(path.join(captureDir(env), n)).mtimeMs;
    if (t > at) [newest, at] = [m[1], t];
  }
  return newest;
}

function readDir(d) {
  try {
    return fs.readdirSync(d);
  } catch (_) {
    return [];
  }
}

function readText(f) {
  try {
    return fs.readFileSync(f, 'utf8').trim();
  } catch (_) {
    return '';
  }
}

const OOMD_UNITS = { user: ['himmel.slice', 'himmel-batch.slice', 'app.slice'], system: ['-.slice', 'user.slice', 'systemd-oomd.service'] };

const gone = (err) => err.code === 'ENOENT' || err.code === 'ESRCH';

function procNice(pid, procRoot) {
  if (!/^\d+$/.test(pid)) throw new Error(`malformed pid ${pid}`);
  let stat;
  try {
    stat = fs.readFileSync(path.join(procRoot, pid, 'stat'), 'utf8');
  } catch (err) {
    if (gone(err)) return undefined;
    throw err;
  }
  const end = stat.lastIndexOf(') ');
  const parts = stat.slice(end + 2).split(' ');
  if (end < 0 || !/^[A-Za-z]$/.test(parts[0]) || parts.length < 17 || !parts.slice(1, 17).every((p) => /^-?\d+$/.test(p))) {
    throw new Error(`malformed stat line for pid ${pid}`);
  }
  return Number(parts[16]);
}

function workerWarnings(env) {
  const warns = [];
  const cannot = (what, err) => warns.push(`cannot inspect ${what} (${String(err.message).split('\n')[0]}), so a negative-nice worker would go unseen`);
  const list = (dir) => {
    try {
      return fs.readdirSync(dir);
    } catch (err) {
      if (!gone(err)) cannot(dir, err);
      return [];
    }
  };
  let classes = {};
  try {
    classes = JSON.parse(fs.readFileSync(path.join(stateDir(env), 'cgroup-warden', 'classes.json'), 'utf8'));
    if (!classes || typeof classes !== 'object' || Array.isArray(classes)) throw new Error('not an object');
  } catch (err) {
    classes = {};
    if (err.code !== 'ENOENT') cannot('the worker classification', err);
  }
  const procRoot = env.HIMMEL_PROC_ROOT || '/proc';
  const uid = process.getuid();
  const root = env.HIMMEL_CGROUP_ROOT || `/sys/fs/cgroup/user.slice/user-${uid}.slice/user@${uid}.service`;
  const agents = path.join(root, 'app.slice', 'app-t3code.slice', 'app-t3code-agents.slice');
  for (const home of list(agents).filter((n) => n.startsWith('app-t3code-agents-'))) {
    for (const unit of list(path.join(agents, home)).filter((n) => /^t3code-.*\.scope$/.test(n))) {
      if (!['chief', 'worker', 'unknown'].includes(classes[unit])) {
        cannot(`the worker classification of ${unit}`, new Error(`classes.json gives ${JSON.stringify(classes[unit]) || 'no class'}`));
        continue;
      }
      if (classes[unit] !== 'worker') continue;
      const dir = path.join(agents, home, unit);
      try {
        const pids = fs.readFileSync(path.join(dir, 'cgroup.procs'), 'utf8').split('\n').filter(Boolean);
        const neg = pids.map((pid) => procNice(pid, procRoot)).filter((n) => n !== undefined && n < 0);
        if (neg.length) warns.push(`worker ${unit} runs at nice ${Math.min(...neg)}, which outranks the desktop; operator runs: bash scripts/station-ops/cgroup-units.sh nice-recipe, then renice the worker to 10`);
      } catch (err) {
        if (fs.existsSync(dir)) cannot(`worker ${unit}`, err);
      }
    }
  }
  return warns;
}

function hostWarnings(o) {
  const env = o.env || process.env;
  const warns = [];
  let live = {};
  try {
    for (const scope of ['user', 'system']) {
      live = Object.assign(live, readUnits({ scope, units: OOMD_UNITS[scope], props: ['ManagedOOMMemoryPressure', 'ActiveState'], showFrom: o.showFrom }));
    }
    const slices = OOMD_UNITS.user.concat(OOMD_UNITS.system).filter((u) => u.endsWith('.slice'));
    const missing = slices.filter((u) => !(live[u] && live[u].ManagedOOMMemoryPressure));
    if (!(live['systemd-oomd.service'] && live['systemd-oomd.service'].ActiveState)) missing.push('systemd-oomd.service');
    if (missing.length) warns.push(`systemd state is incomplete: no observation for ${missing.join(' ')}`);
    const invalid = slices.filter((u) => !missing.includes(u) && !['auto', 'kill', 'none'].includes(live[u].ManagedOOMMemoryPressure));
    if (invalid.length) warns.push(`systemd state is invalid: ${invalid.map((u) => `${u} has ManagedOOMMemoryPressure=${JSON.stringify(live[u].ManagedOOMMemoryPressure)}`).join(', ')}`);
  } catch (err) {
    warns.push(`systemd state is unreadable (${String(err.message).split('\n')[0]})`);
  }
  const kill = Object.keys(live).filter((u) => live[u].ManagedOOMMemoryPressure === 'kill');
  const oomd = live['systemd-oomd.service'];
  if (kill.length && (!oomd || oomd.ActiveState !== 'active')) {
    warns.push(`ManagedOOMMemoryPressure=kill is set on ${kill.join(' ')} but systemd-oomd.service is ${(oomd && oomd.ActiveState) || 'unreadable'}, so nothing enforces it; operator runs: sudo systemctl enable --now systemd-oomd.service`); // t13b-ok: printed for the operator to run, never executed here
  }
  return warns.concat(workerWarnings(env));
}

function status(o) {
  const env = o.env || process.env;
  const uid = process.getuid();
  const root = env.HIMMEL_CGROUP_ROOT || `/sys/fs/cgroup/user.slice/user-${uid}.slice/user@${uid}.service`;
  const agents = path.join(root, 'app.slice', 'app-t3code.slice', 'app-t3code-agents.slice');
  const classes = readClasses(env);
  const groups = { 'capped workers': [], 'uncapped workers': [], 'protected chiefs': [], 'unprotected chiefs': [], unclassified: [] };
  for (const home of readDir(agents).filter((n) => n.startsWith('app-t3code-agents-'))) {
    for (const unit of readDir(path.join(agents, home)).filter((n) => /^t3code-.*\.scope$/.test(n))) {
      const dir = path.join(agents, home, unit);
      if (classes[unit] === 'worker') {
        const max = readText(path.join(dir, 'memory.max'));
        groups[max === 'max' || !max ? 'uncapped workers' : 'capped workers'].push(`${unit} MemoryMax=${max || '?'}`);
      } else if (classes[unit] === 'chief') {
        const low = readText(path.join(dir, 'memory.low'));
        groups[Number(low) > 0 ? 'protected chiefs' : 'unprotected chiefs'].push(`${unit} MemoryLow=${low || '?'}`);
      } else {
        groups.unclassified.push(unit);
      }
    }
  }
  const warned = hostWarnings({ env }).map((w) => `WARN ${w}\n`).join('');
  const stdout = `${Object.entries(groups).map(([name, rows]) => [`${name}: ${rows.length}`, ...rows.map((r) => `  ${r}`)].join('\n')).join('\n')}\n${warned}`;
  const values = loadValues(undefined, env);
  const stage = newestStage(env);
  const since = clearedAt(stage, values, env);
  const abort = readJsonl(eventsFile(env)).filter((e) => e.cause === 'abort' && Date.parse(e.ts) > since).pop();
  if (!abort) return { code: 0, stdout, stderr: '' };
  return { code: 3, stdout: `${stdout}ABORT ${abort.reason || abort.unit} at ${abort.ts}\n${abortBlock(stage, values, env)}`, stderr: '' };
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
  '--forward-ok', '--rollback-ok', '--leftover-file', '--probe-file', '--root'];
const BOOL_FLAGS = ['--rollback', '--clear', '--host', '--help', '-h'];

function parseFlags(argv, takesUnit) {
  const f = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (BOOL_FLAGS.includes(a)) {
      f[a] = true;
    } else if (VALUE_FLAGS.includes(a)) {
      if (!argv[i + 1] || argv[i + 1].startsWith('-')) throw new Error(`${a} needs a value`);
      f[a] = argv[++i];
    } else if (takesUnit && f.unit === undefined && !a.startsWith('-')) {
      f.unit = a;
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
    f = parseFlags(argv.slice(1), verb === 'precheck');
  } catch (err) {
    process.stderr.write(`himmelctl cgroup: ${err.message}\n${USAGE}\n`);
    return 2;
  }
  const stage = f['--stage'];
  if (f['--host'] && verb !== 'precheck') {
    process.stderr.write(`himmelctl cgroup ${verb}: --host belongs to precheck\n${USAGE}\n`);
    return 2;
  }
  if (verb === 'reset' || verb === 'status') {
    try {
      return emit(verb === 'reset' ? reset({ env: e, cls: f['--class'] }) : status({ env: e }));
    } catch (err) {
      process.stderr.write(`REFUSED: ${err.message}\n`);
      return 1;
    }
  }
  if (verb === 'precheck' && f['--host']) {
    if (stage || f.unit) {
      process.stderr.write(`himmelctl cgroup precheck: --host takes no --stage or unit\n${USAGE}\n`);
      return 2;
    }
    const warns = hostWarnings({ env: e, showFrom: f['--show-from'] });
    return emit(warns.length ? { code: 1, stdout: '', stderr: `${warns.map((w) => `REFUSED: ${w}`).join('\n')}\n` } : { code: 0, stdout: 'PASS\n', stderr: '' });
  }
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
    if (verb === 'gate') return emit(gate(stage, { env: e }));
    if (verb === 'precheck') {
      if (!f.unit) {
        process.stderr.write(`himmelctl cgroup precheck: a unit is required\n${USAGE}\n`);
        return 2;
      }
      return emit(precheck(stage, f.unit, o));
    }
    if (verb === 'capture') {
      capture(stage, f['--step'], o);
      process.stdout.write(`captured stage ${stage} step ${f['--step']}\n`);
      return 0;
    }
    if (verb === 'check') return emit(check(stage, f['--step'], o));
    if (verb === 'plan') {
      process.stdout.write(`${JSON.stringify(plan(stage, { profile: o.profile, uid: o.uid, root: f['--root'], values: loadValues(undefined, e) }), null, 2)}\n`);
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
  STATION_STAGES, USAGE, loadValues, shapeSha, normalize, plan, parseShow, readUnits, capture, check, print, gate, precheck, groupDelta, readJsonl,
  writeRecord, clearRecord, reset, status, run,
};
