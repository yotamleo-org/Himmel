'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { resolveBash } = require('./helpers');

const WRAPPER_REL = ['marketplace', 'plugins', 'obsidian-triage', 'tools', 'skillspector-scan.sh'];
const SKIP_DIRS = new Set(['.git', 'node_modules']);
const MAX_DEPTH = 6;
const STAGE2_PROVIDERS = ['nv_build', 'anthropic'];

const USAGE = `usage: himmelctl skill-scan [--stage2] [--report-dir <dir>] [<path>...]

Scan every skill directory (one holding a SKILL.md) under each <path>, default
the current directory, with the pinned NVIDIA SkillSpector.
  Stage 1 (default): static scan, no model call. Its one network call checks
    lockfile dependencies against api.osv.dev.
  --stage2: adds the AI review. Needs SKILLSPECTOR_PROVIDER=nv_build with
    NVIDIA_INFERENCE_KEY, or SKILLSPECTOR_PROVIDER=anthropic with
    ANTHROPIC_API_KEY, exported in the launching shell. A subscription
    provider (claude_cli) is refused.
Reports go to --report-dir (default ~/.himmel/skill-scan/<timestamp>).
exit: 0 scanned, no findings; 1 findings; 2 not scanned or refused;
      4 Stage 2 HIGH finding not acknowledged`;

function parse(argv) {
  const o = { stage2: false, reportDir: null, paths: [], help: false };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--stage2') o.stage2 = true;
    else if (a === '-h' || a === '--help') o.help = true;
    else if (a === '--report-dir') {
      const v = argv[++i];
      if (!v || v.startsWith('-')) return { error: '--report-dir requires a directory' };
      o.reportDir = v;
    } else if (a.startsWith('-')) return { error: `unknown option: ${a}` };
    else o.paths.push(a);
  }
  return o;
}

function findSkills(root, unreadable) {
  const out = [];
  const walk = (dir, depth) => {
    if (fs.existsSync(path.join(dir, 'SKILL.md'))) { out.push(dir); return; }
    if (depth >= MAX_DEPTH) return;
    let ents;
    try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch (e) { if (unreadable) unreadable.push(dir); return; }
    for (const e of ents) {
      if (e.isDirectory() && !e.isSymbolicLink() && !SKIP_DIRS.has(e.name)) walk(path.join(dir, e.name), depth + 1);
    }
  };
  walk(root, 0);
  return out;
}

function issueCount(report) {
  try {
    const r = JSON.parse(fs.readFileSync(report, 'utf8'));
    return Array.isArray(r.issues) ? r.issues.length : null;
  } catch (e) { return null; }
}

function runSkillScan(argv, opts) {
  const o = parse(argv);
  if (o.error) {
    console.error(`himmelctl skill-scan: ${o.error}`);
    console.error(USAGE);
    return 2;
  }
  if (o.help) { console.log(USAGE); return 0; }

  const childEnv = Object.assign({}, process.env);
  if (o.stage2) {
    if (!STAGE2_PROVIDERS.includes(childEnv.SKILLSPECTOR_PROVIDER || '')) {
      console.error(`himmelctl skill-scan: refused: not scanned. --stage2 needs SKILLSPECTOR_PROVIDER=nv_build or anthropic with its API key exported (got '${childEnv.SKILLSPECTOR_PROVIDER || ''}'); a subscription provider such as claude_cli is never used.`);
      return 2;
    }
  } else {
    childEnv.SKILLSPECTOR_PROVIDER = 'ollama';
  }

  const wrapper = path.join(opts.repoRoot, ...WRAPPER_REL);
  if (!fs.existsSync(wrapper)) {
    console.error(`himmelctl skill-scan: not scanned: scan wrapper missing at ${wrapper}`);
    return 2;
  }

  const roots = (o.paths.length ? o.paths : [process.cwd()]).map((p) => path.resolve(p));
  const stamp = new Date().toISOString().replace(/[:.]/g, '-');
  const reportDir = path.resolve(o.reportDir || path.join(os.homedir(), '.himmel', 'skill-scan', stamp));
  fs.mkdirSync(reportDir, { recursive: true, mode: 0o700 });
  fs.chmodSync(reportDir, 0o700);

  const t = { findings: 0, blocked: 0, notScanned: 0 };
  let n = 0;
  for (const root of roots) {
    if (!fs.existsSync(root) || !fs.statSync(root).isDirectory()) {
      console.log(`${root}: not scanned (not a directory)`);
      t.notScanned++;
      continue;
    }
    const unreadable = [];
    const skills = findSkills(root, unreadable);
    for (const d of unreadable) {
      console.log(`  not scanned ${d}: folder could not be read`);
      t.notScanned++;
    }
    if (skills.length === 0) {
      if (unreadable.length) continue;
      console.log(`${root}: not scanned (no skill directory with a SKILL.md found)`);
      t.notScanned++;
      continue;
    }
    const c = { clean: 0, findings: 0, blocked: 0, notScanned: 0 };
    for (const dir of skills) {
      const report = path.join(reportDir, `${String(++n).padStart(3, '0')}-${path.basename(dir)}.json`);
      const r = spawnSync(resolveBash(), [wrapper, dir, report], { env: childEnv, encoding: 'utf8' });
      if (r.status === 0 || r.status === 4) {
        const count = issueCount(report);
        if (r.status === 4) {
          c.blocked++;
          console.error(`  BLOCKED ${dir}: a Stage 2 HIGH finding is unacknowledged; read the flagged line in ${report}, record its fingerprint in ${report}.ack, scan again`);
        } else if (count === null) c.notScanned++;
        else if (count > 0) c.findings++;
        else c.clean++;
      } else {
        c.notScanned++;
        const why = (r.stderr || '').split('\n').find((l) => l.startsWith('skillspector-scan: '));
        console.log(`  not scanned ${dir}: ${why ? why.replace(/^skillspector-scan: /, '') : `rc ${r.status}`}`);
      }
    }
    console.log(`${root}: ${skills.length} skill(s): ${c.clean} clean, ${c.findings} with findings, ${c.blocked} blocked, ${c.notScanned} not scanned`);
    t.findings += c.findings;
    t.blocked += c.blocked;
    t.notScanned += c.notScanned;
  }
  console.log(`reports: ${reportDir}`);
  if (t.notScanned > 0) {
    console.log(`NOT SCANNED: ${t.notScanned} target(s) were not scanned; this is not a clean result.`);
    return 2;
  }
  if (t.blocked > 0) return 4;
  if (t.findings > 0) {
    console.log(`FINDINGS: ${t.findings} skill(s) with findings; read each flagged line in the reports before adopting or using.`);
    return 1;
  }
  console.log(`clean: Stage ${o.stage2 ? '1 + 2' : '1'} found nothing`);
  return 0;
}

module.exports = { runSkillScan, findSkills, USAGE };
