'use strict';

const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const readline = require('readline');
const { spawnSync } = require('child_process');
const { pathToFileURL } = require('url');
const { cacheDir, optInFlags, resolveBash, inClaudeSession, shellQuote } = require('./helpers.js');
const stateLib = require('./state.js');
const installEngine = require('./install-engine.js');
const repoFacts = require('./repo-facts.js');
const provLib = require('./provenance.js');
const { candidates } = require('./candidates.js');

const USAGE = 'usage: himmelctl migrate-scopes --dry-run | --adopt <path>... | --remove [--yes] | --undo';
const SIX_ITEMS = ['wiring-pretooluse', 'wiring-statusline', 'claude-plugins-pluginSet', 'himmel-ops-plugin', 'graphify-mcp', 'station-env-keys'];
const STATION_CONF_PATHS = { HIMMEL_REPO: 'himmel.repo', LUNA_VAULT_PATH: 'luna.vaultPath', HANDOVER_DIR: 'handover.root' };
const OPERATOR_KEYS = ['ARMAUTOMERGE', 'CR_PROFILE', 'HIMMEL_INITIATIVE', 'HIMMEL_WHERE_ARE_WE'];
const SHARED = path.join('.claude', 'settings.json');
const LOCAL = path.join('.claude', 'settings.local.json');

const home = () => process.env.HOME || os.homedir();
const userSettingsFile = () => path.join(process.env.CLAUDE_CONFIG_DIR || path.join(home(), '.claude'), 'settings.json');
const claudeJsonFile = () => path.join(process.env.CLAUDE_CONFIG_DIR || home(), '.claude.json');
const undoFile = () => path.join(cacheDir(), 'migrate-scopes-undo.json');
const real = (p) => { try { return fs.realpathSync(p); } catch (_e) { return path.resolve(p); } };
const isObj = (v) => Boolean(v) && typeof v === 'object' && !Array.isArray(v);

function readText(file) {
  try {
    return fs.readFileSync(file, 'utf8');
  } catch (e) {
    if (e.code === 'ENOENT' || e.code === 'ENOTDIR') return null;
    throw e;
  }
}

function jsonOf(text, where) {
  if (text === null || text.trim() === '') return null;
  let v;
  try {
    v = JSON.parse(text);
  } catch (_e) {
    throw new Error(`${where} is not valid JSON`);
  }
  if (!isObj(v)) throw new Error(`${where} is not a JSON object`);
  return v;
}

const jsonFile = (file) => jsonOf(readText(file), file) || {};

const gitOut = (dir, args) => {
  const r = spawnSync('git', ['-C', dir, ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
  return r.status === 0 ? r.stdout : null;
};

function bashLib(root, script, args) {
  return spawnSync(resolveBash(), [path.join(root, 'scripts', 'lib', script), ...args],
    { encoding: 'utf8', env: { ...process.env, HIMMEL_REPO: root } });
}

function bashLibOut(root, script, args) {
  const r = bashLib(root, script, args);
  if (r.status !== 0) throw new Error(`${script} ${args.join(' ')} exited ${r.status}: ${(r.stderr || '').trim()}`);
  return r.stdout;
}

function loadContext(root) {
  const manifest = JSON.parse(fs.readFileSync(path.join(root, 'scripts', 'install', 'manifest.json'), 'utf8'));
  const keys = JSON.parse(bashLibOut(root, 'seed-worktree-local.sh', ['--print-keys']));
  const template = JSON.parse(fs.readFileSync(path.join(root, 'docs', 'setup', 'settings-template.json'), 'utf8'));
  return {
    root,
    manifest,
    unwireIds: manifest.items
      .filter((it) => (it.unwire && it.unwire.type === 'wire') || (it.probe && it.probe.type === 'mcp-registered'))
      .map((it) => it.id),
    floor: Object.entries(template.enabledPlugins || {}).filter(([k, v]) => v === true && k.endsWith('@himmel')).map(([k]) => k),
    pointerIds: [...new Set(manifest.items
      .filter((it) => it.unwire && it.unwire.type === 'settings-strip')
      .flatMap((it) => it.unwire.keys)
      .filter((k) => k.startsWith('/enabledPlugins/'))
      .map((k) => k.slice('/enabledPlugins/'.length)))],
    slPat: new RegExp(keys.statusLine),
    stationKeys: bashLibOut(root, 'station-env.sh', ['keys']).trim().split(/\s+/),
  };
}

function userRows(ctx, ids) {
  return installEngine.runUnwire({ repoRoot: ctx.root, itemIds: ids, userFile: userSettingsFile() }, { list: true });
}

function replacementsNeeded(ctx, rows) {
  const enabled = jsonFile(userSettingsFile()).enabledPlugins;
  return {
    ids: ctx.pointerIds.filter((id) => isObj(enabled) && enabled[id] === true),
    statusLine: rows.some((r) => r.kind === 'statusLine'),
    marketplace: rows.some((r) => r.kind === 'marketplace' && r.key === 'himmel'),
  };
}

const isFolder = (p) => { try { return fs.statSync(p).isDirectory(); } catch (_e) { return false; } };
const isHimmelTree = (dir) => fs.existsSync(path.join(dir, 'scripts', 'hooks', 'wire-hook-bash.mjs'));

function himmelTreeVerdict(ctx, dir, ref) {
  const r = bashLib(ctx.root, 'launch-guard-check.sh', ['--himmel-tree-verdict', dir, ...(ref ? ['--ref', ref] : [])]);
  return r.status === 0 ? null : (r.stdout || r.stderr || `exit ${r.status}`).trim();
}

const hasDirectoryMarketplace = (doc) => {
  const mkt = doc && doc.extraKnownMarketplaces && doc.extraKnownMarketplaces.himmel;
  return Boolean(mkt && mkt.source && mkt.source.source === 'directory');
};

function localFileProblems(ctx, need, dir) {
  const out = [];
  const shared = jsonFile(path.join(dir, SHARED));
  const local = jsonFile(path.join(dir, LOCAL));
  const enabled = { ...(isObj(shared.enabledPlugins) ? shared.enabledPlugins : {}), ...(isObj(local.enabledPlugins) ? local.enabledPlugins : {}) };
  for (const id of need.ids) if (enabled[id] !== true) out.push(`plugin ${id} is not enabled`);
  if (need.statusLine && !(local.statusLine && ctx.slPat.test(local.statusLine.command || ''))) out.push('no himmel statusLine in the local file');
  if (need.marketplace) {
    if (!hasDirectoryMarketplace(local)) {
      out.push('no himmel marketplace entry in the local file');
    } else {
      const to = local.extraKnownMarketplaces.himmel.source.path;
      if (!to || !isFolder(path.resolve(dir, to))) out.push('the himmel marketplace entry in the local file points to a missing folder');
    }
  }
  const off = local.disableAllHooks !== undefined ? local.disableAllHooks : shared.disableAllHooks;
  if (off === true) out.push('hooks are disabled (disableAllHooks)');
  const check = bashLib(ctx.root, 'station-env.sh', ['check', path.join(dir, LOCAL)]);
  if (check.status !== 0) out.push((check.stderr || '').trim() || `station-env.sh check exited ${check.status}`);
  return out;
}

function missingPlugins(doc, ids) {
  const enabled = doc && isObj(doc.enabledPlugins) ? doc.enabledPlugins : {};
  return ids.filter((id) => enabled[id] !== true).map((id) => `the committed file does not enable ${id}`);
}

function stationRows(ctx, primary, refs) {
  return installEngine.runUnwire({ repoRoot: ctx.root, itemIds: ctx.unwireIds, projectPath: primary, refs, worktrees: [] }, { list: true })
    .filter((row) => row.station && row.kind !== 'marketplace');
}

function treeProblems(ctx, need, dir, himmel) {
  const out = [];
  const file = path.join(dir, SHARED);
  if (himmel) {
    const why = himmelTreeVerdict(ctx, dir);
    if (why) out.push(why);
    out.push(...missingPlugins(jsonFile(file), [...new Set([...ctx.floor, ...need.ids])]));
  } else {
    const r = spawnSync(process.execPath, [path.join(ctx.root, 'scripts', 'lib', 'launch-guard-p.mjs'), ctx.root, file, '--adopted', dir],
      { encoding: 'utf8', env: { ...process.env, HIMMEL_REPO: ctx.root } });
    if (r.status !== 0) out.push((r.stderr || '').trim() || `launch-guard-p exited ${r.status}`);
    for (const row of stationRows(ctx, dir, []).filter((x) => x.where === file)) {
      out.push(`old station item in the committed file: ${row.kind} ${row.key}`);
    }
    if (hasDirectoryMarketplace(jsonFile(file))) out.push('old station item in the committed file: marketplace himmel');
  }
  out.push(...localFileProblems(ctx, need, dir));
  return out;
}

const chainSpecs = (ctx) => JSON.parse(bashLibOut(ctx.root, 'wire-pretooluse-hooks.sh', ['--print-chain', '$CLAUDE_PROJECT_DIR']));

async function chainProblems(ctx, doc) {
  const chain = chainSpecs(ctx);
  const { matcherMatches } = await import(pathToFileURL(path.join(ctx.root, 'scripts', 'hooks', 'bench-hook-stack.mjs')).href);
  const groups = doc && doc.hooks && Array.isArray(doc.hooks.PreToolUse) ? doc.hooks.PreToolUse.filter(isObj) : [];
  for (const spec of chain) {
    const re = new RegExp(spec.pat);
    const mine = groups.flatMap((g) => (Array.isArray(g.hooks) ? g.hooks : [])
      .filter((h) => h && typeof h.command === 'string' && re.test(h.command))
      .map((h) => ({ matcher: g.matcher, command: h.command })));
    if (!mine.length || mine.some((e) => e.command !== spec.cmd)) return ['the committed hook chain is not the adopted one'];
    if (spec.stanza.matcher.split('|').some((tool) => !mine.some((e) => matcherMatches(e.matcher, tool)))) {
      return [`the committed matcher for ${spec.name} is too narrow`];
    }
  }
  return [];
}

async function defaultBranchProblems(ctx, need, primary, himmel) {
  const ref = repoFacts.defaultBranchRef(primary);
  const where = `${ref}:${SHARED}`;
  const doc = jsonOf(gitOut(primary, ['show', where]), where);
  const off = doc && doc.disableAllHooks === true ? ['hooks are disabled (disableAllHooks)'] : [];
  if (himmel) {
    const why = himmelTreeVerdict(ctx, primary, ref);
    return [...off, ...(why ? [why] : []), ...missingPlugins(doc, [...new Set([...ctx.floor, ...need.ids])])];
  }
  const out = [...off, ...await chainProblems(ctx, doc)];
  for (const { name } of chainSpecs(ctx)) {
    const script = `scripts/hooks/${name}.sh`;
    if (!/^100(644|755) /.test(gitOut(primary, ['ls-tree', ref, '--', script]) || '')) out.push(`the committed tree lacks ${script}`);
  }
  for (const row of stationRows(ctx, primary, [ref]).filter((x) => x.where.startsWith(`${ref}:`))) {
    out.push(`old station item: ${row.kind} ${row.key}`);
  }
  if (hasDirectoryMarketplace(doc)) out.push('old station item: marketplace himmel');
  return [...out, ...missingPlugins(doc, need.ids)];
}

function worktreesOf(primary) {
  return repoFacts.worktrees(primary).filter((w) => real(w) !== real(primary) && fs.existsSync(w));
}

async function readBack(ctx, need) {
  const out = [];
  for (const { path: primary } of stateLib.listTargets()) {
    if (!fs.existsSync(primary)) {
      out.push(`listed project folder is gone: ${primary} (himmelctl projects remove ${primary})`);
      continue;
    }
    try {
      const himmel = isHimmelTree(primary);
      for (const dir of [primary, ...worktreesOf(primary)]) {
        const label = dir === primary ? primary : `worktree ${dir}`;
        for (const p of treeProblems(ctx, need, dir, himmel)) out.push(`${label}: ${p}`);
      }
      for (const p of await defaultBranchProblems(ctx, need, primary, himmel)) out.push(`default branch of ${primary}: ${p}`);
    } catch (e) {
      out.push(`${primary}: ${e.message}`);
    }
  }
  return out;
}

function userEnv() {
  const env = jsonFile(userSettingsFile()).env;
  return isObj(env) ? env : {};
}

function unresolvedKeys(ctx) {
  const env = userEnv();
  const set = ctx.stationKeys.filter((k) => typeof env[k] === 'string' && env[k] !== '');
  if (!set.length) return [];
  const script = 'lib="$1"; shift; . "$lib"; load_dotenv --no-env "$@"; for k in "$@"; do [ -z "${!k:-}" ] || echo "$k"; done';
  const r = spawnSync(resolveBash(), ['-c', script, '_', path.join(ctx.root, 'scripts', 'lib', 'load-dotenv.sh'), ...set], { encoding: 'utf8' });
  if (r.status !== 0) throw new Error(`cannot read himmel.conf: ${(r.stderr || '').trim()}`);
  const resolved = new Set(r.stdout.split('\n'));
  return set.filter((k) => !resolved.has(k)).map((k) => ({ key: k, value: env[k] }));
}

function defaultRefOf(dir, warn) {
  try {
    return [repoFacts.defaultBranchRef(dir)];
  } catch (_e) {
    try {
      const ref = repoFacts.localDefaultBranchRef(dir);
      warn(`could not fetch ${dir}; judging its local ${ref}`);
      return [ref];
    } catch (_e2) {
      const head = (gitOut(dir, ['symbolic-ref', '--short', '-q', 'HEAD']) || '').trim();
      const name = ['main', 'master', head].find((n) => n && gitOut(dir, ['rev-parse', '--verify', '-q', `refs/heads/${n}`]) !== null);
      return name ? [`refs/heads/${name}`] : [];
    }
  }
}

function unlisted(ctx, warn) {
  const listed = new Set(stateLib.listTargets().map((e) => e.path));
  const out = [];
  for (const dir of candidates({ warn })) {
    if (listed.has(dir)) continue;
    try {
      const refs = defaultRefOf(dir, warn);
      const rows = installEngine.runUnwire({ repoRoot: ctx.root, itemIds: ctx.unwireIds, projectPath: dir, refs, warn }, { list: true })
        .filter((r) => r.kind !== 'marketplace');
      const where = new Set(rows.filter((r) => r.station).map((r) => r.where));
      let trees = [];
      try { trees = worktreesOf(dir); } catch (_e) { trees = []; }
      for (const tree of [dir, ...trees]) {
        for (const rel of [SHARED, LOCAL]) {
          const file = path.join(tree, rel);
          if (hasDirectoryMarketplace(jsonOf(readText(file), file))) where.add(file);
        }
      }
      for (const ref of refs) {
        const at = `${ref}:${SHARED}`;
        if (hasDirectoryMarketplace(jsonOf(gitOut(dir, ['show', at]), at))) where.add(at);
      }
      out.push({ dir, station: [...where], chainOnly: where.size === 0 && rows.length > 0 });
    } catch (e) {
      out.push({ dir, station: [`unreadable: ${e.message}`], chainOnly: false });
    }
  }
  return out;
}

const unlistedFix = (dir) => [`himmelctl migrate-scopes --adopt ${shellQuote(dir)}`, `himmelctl projects remove ${shellQuote(dir)}`];

async function dryRun(ctx) {
  const rows = userRows(ctx);
  const need = replacementsNeeded(ctx, rows);
  const warn = (m) => console.log(`WARN ${m}`);
  console.log('Candidates:');
  for (const dir of candidates({ warn })) console.log(`  ${dir}`);
  const listed = stateLib.listTargets().map((e) => e.path);
  const replacement = {
    env: 'the env copy in each listed local file, from himmel.conf',
    hook: 'the committed chain and the local file',
    statusLine: 'the local statusLine',
    marketplace: 'the local marketplace entry',
    plugin: 'the committed floor ids',
    mcp: 'on-demand MCP registration; the CLI stays',
  };
  console.log('User entries --remove would unwire, and their replacement:');
  if (!rows.length) console.log('  none');
  for (const r of rows) {
    console.log(`  ${r.item}: ${r.kind} ${r.key} -> ${replacement[r.kind]}; loses it: ${listed.length ? listed.join(', ') : 'no listed project'}`);
  }
  const others = unlisted(ctx, warn);
  for (const u of others.filter((x) => x.station.length)) {
    console.log(`Unlisted project with station items: ${u.dir} (${u.station.join(', ')})`);
    for (const cmd of unlistedFix(u.dir)) console.log(`  ${cmd}`);
  }
  for (const u of others.filter((x) => x.chainOnly)) console.log(`INFO ${u.dir} carries only himmel's committed hook chain`);
  const problems = await readBack(ctx, need);
  console.log('Read-back of the listed projects:');
  if (!problems.length) console.log('  passes');
  for (const p of problems) console.log(`  ${p}`);
  for (const { key, value } of unresolvedKeys(ctx)) {
    console.log(`Set in the user env, empty in himmel.conf: himmelctl config set ${STATION_CONF_PATHS[key]} ${shellQuote(value)}`);
  }
  const env = userEnv();
  for (const k of OPERATOR_KEYS) {
    if (typeof env[k] !== 'string') continue;
    if (k === 'ARMAUTOMERGE') {
      console.log(`Yours to move: mkdir -p ~/.himmel && f=~/.himmel/config.json && { [ -f "$f" ] || echo {} > "$f"; } && jq --arg v ${shellQuote(env[k])} '.policy.ARMAUTOMERGE = $v' "$f" > "$f.tmp" && mv "$f.tmp" "$f"`);
    } else {
      console.log(`Yours to move: printf '%s\\n' ${shellQuote(`${k}=${env[k]}`)} >> ~/.himmel/himmel.conf`);
    }
  }
  for (const file of [path.join(home(), '.claude', 'CLAUDE.md'), path.join(home(), '.codex', 'AGENTS.md')]) {
    if ((readText(file) || '').includes('HIMMEL:working-principles')) {
      console.log(`Working-principles block stays; to remove it: bash ${shellQuote(path.join(ctx.root, 'scripts', 'lib', 'unwire-user-claude-md.sh'))} ${shellQuote(file)}`);
    }
  }
  return 0;
}

function adopt(ctx, paths, answers) {
  const optIns = optInFlags(answers, { repoRoot: ctx.root, scope: 'project' });
  for (const p of paths) {
    const r = spawnSync(resolveBash(), [path.join(ctx.root, 'scripts', 'adopt.sh'), '--scope', 'project', '--target', path.resolve(p), ...optIns], { stdio: 'inherit' });
    if (r.status !== 0) {
      console.error(`himmelctl: migrate-scopes: adopt failed for ${p} (exit ${r.status})`);
      return 1;
    }
  }
  return 0;
}

function writeAtomic(file, text, mode) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.migrate.${crypto.randomBytes(6).toString('hex')}`;
  fs.writeFileSync(tmp, text, { flag: 'wx', mode });
  fs.chmodSync(tmp, mode);
  fs.renameSync(tmp, file);
}

const modeOf = (file, fallback) => { try { return fs.statSync(file).mode & 0o7777; } catch (_e) { return fallback; } };

function graphifyEntry() {
  const servers = jsonFile(claudeJsonFile()).mcpServers;
  return isObj(servers) && servers.graphify !== undefined ? servers.graphify : null;
}

function record(file, pre) {
  try {
    const before = pre === null ? ['--pre-absent'] : ['--pre-text', pre, '--backup'];
    provLib.provRecord([pre === null ? 'create' : 'replace', 'file', file, ...before, '--post-file', file, '--scope', 'user', '--class', 'code']);
  } catch (e) {
    console.error(`himmelctl: WARN: provenance ledger not updated (${e.message})`);
  }
}

function ask(question) {
  const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
  return new Promise((resolve) => {
    rl.question(question, (a) => { resolve(a); rl.close(); });
    rl.once('close', () => resolve(''));
  });
}

const writeUndo = (snap) => writeAtomic(undoFile(), JSON.stringify(snap, null, 2) + '\n', 0o600);

const userRecord = () => stateLib.load().targets.user || null;
const sameRecord = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const changedSince = (snap, fileNow, recordNow) => (fileNow !== snap.userPost && fileNow !== snap.userPre)
  || (!sameRecord(recordNow, snap.targetPost) && !sameRecord(recordNow, snap.targetPre));

async function remove(ctx, { yes, answers }) {
  const state = stateLib.load();
  const targetPre = state.targets.user ? JSON.parse(JSON.stringify(state.targets.user)) : null;
  const target = stateLib.ensureTarget(state, ctx.manifest, { ...answers, scope: 'user' });
  const byId = new Map(ctx.manifest.items.map((it) => [it.id, it]));
  const recorded = Object.keys(target.items).filter((id) => byId.get(id) && byId.get(id).unwire);
  const rows = recorded.length ? userRows(ctx, recorded) : [];
  const need = replacementsNeeded(ctx, rows);

  const problems = await readBack(ctx, need);
  for (const { key } of unresolvedKeys(ctx)) {
    problems.push(`${key} is set in the user env and empty in himmel.conf: run himmelctl migrate-scopes --dry-run for the command`);
  }
  for (const u of unlisted(ctx, (m) => console.error(`himmelctl: WARN: ${m}`)).filter((x) => x.station.length)) {
    problems.push(`unlisted project ${u.dir} carries station items (${u.station.join(', ')}): ${unlistedFix(u.dir).join('  or  ')}`);
  }
  if (problems.length) {
    console.error('himmelctl: migrate-scopes --remove refused; nothing was changed:');
    for (const p of problems) console.error(`  ${p}`);
    return 1;
  }

  const wired = recorded.filter((id) => rows.some((r) => r.item === id));
  const marked = SIX_ITEMS.filter((id) => target.items[id]);
  if (!wired.length && marked.every((id) => stateLib.isMigratedOff(target.items[id]))) {
    console.log('himmelctl: nothing to remove; the user items are already off.');
    return 0;
  }
  console.log(`himmelctl: unwire from the user scope: ${wired.join(', ') || 'nothing wired'}; mark off: ${marked.join(', ')}`);
  if (!yes) {
    if (!process.stdin.isTTY) {
      console.error('himmelctl: non-interactive --remove requires --yes');
      return 2;
    }
    if (!/^\s*y/i.test(await ask('Proceed? [y/N] '))) {
      console.log('himmelctl: declined; nothing run.');
      return 0;
    }
  }

  const file = userSettingsFile();
  const userPre = readText(file);
  const old = readText(undoFile());
  let snap = old === null ? null : JSON.parse(old);
  if (snap && changedSince(snap, userPre, targetPre)) {
    writeAtomic(`${undoFile()}.prev`, old, 0o600);
    snap = null;
  }
  if (!snap) snap = { userFile: file, userPre, targetPre, graphify: null, at: new Date().toISOString() };
  snap.graphify = graphifyEntry() || snap.graphify;
  snap.userPost = userPre;
  snap.targetPost = targetPre;
  writeUndo(snap);
  for (const item of installEngine.reverseDependencyOrder(wired.map((id) => byId.get(id)))) {
    const spec = installEngine.unwireCommand(item, { repoRoot: ctx.root, scope: 'user', targetPath: ctx.root, env: process.env });
    const result = spec.unrunnable ? { ok: false, reason: spec.unrunnable } : installEngine.runUnwire(spec);
    snap.userPost = readText(file);
    writeUndo(snap);
    if (!result.ok) {
      console.error(`himmelctl: ${item.id}: unwire failed (${result.reason}); restore with: himmelctl migrate-scopes --undo`);
      return 1;
    }
  }
  const left = wired.length ? userRows(ctx, wired) : [];
  if (left.length) {
    console.error(`himmelctl: still wired after the unwire: ${left.map((r) => `${r.item} ${r.key}`).join(', ')}; restore with: himmelctl migrate-scopes --undo`);
    return 1;
  }
  const at = new Date().toISOString();
  const fresh = stateLib.load();
  const recordNow = fresh.targets.user || null;
  if (recordNow && !sameRecord(recordNow, targetPre)) {
    const pre = JSON.parse(JSON.stringify(recordNow));
    for (const id of marked) {
      const was = snap.targetPre && snap.targetPre.items[id];
      if (was) pre.items[id] = was;
      else delete pre.items[id];
    }
    snap.targetPre = pre;
  }
  const current = stateLib.ensureTarget(fresh, ctx.manifest, { ...answers, scope: 'user' });
  for (const id of marked) {
    const overrides = isObj(current.items[id].overrides) ? current.items[id].overrides : {};
    current.items[id] = { enabled: false, overrides: { ...overrides, migratedOff: overrides.migratedOff || at } };
  }
  stateLib.save(fresh);
  snap.userPost = readText(file);
  snap.targetPost = userRecord();
  writeUndo(snap);
  if (snap.userPost !== userPre) record(file, userPre);
  console.log('himmelctl: removed; undo with: himmelctl migrate-scopes --undo');
  return 0;
}

function undo() {
  const text = readText(undoFile());
  if (text === null) {
    console.error('himmelctl: migrate-scopes --undo: nothing to undo (no recorded pre-state)');
    return 1;
  }
  const snap = JSON.parse(text);
  const current = readText(snap.userFile);
  if (changedSince(snap, current, userRecord())) {
    console.error(`himmelctl: migrate-scopes --undo refused: ${snap.userFile} or the user-scope record changed since --remove, and restoring would drop that change.`);
    console.error(`  the pre-state is the userPre and targetPre fields of ${undoFile()}`);
    return 1;
  }
  if (current !== snap.userPre) {
    if (snap.userPre === null) fs.rmSync(snap.userFile, { force: true });
    else writeAtomic(snap.userFile, snap.userPre, modeOf(snap.userFile, 0o600));
    if (snap.userPre !== null) record(snap.userFile, current);
  }
  const state = stateLib.load();
  stateLib.restoreTarget(state, 'user', snap.targetPre);
  stateLib.save(state);
  if (snap.graphify !== null && graphifyEntry() === null) {
    const file = claudeJsonFile();
    const doc = jsonFile(file);
    doc.mcpServers = { ...(isObj(doc.mcpServers) ? doc.mcpServers : {}), graphify: snap.graphify };
    writeAtomic(file, JSON.stringify(doc, null, 2) + '\n', modeOf(file, 0o600));
  }
  fs.rmSync(undoFile(), { force: true });
  console.log('himmelctl: restored the user file and the user-scope record.');
  return 0;
}

function parse(argv) {
  const out = { mode: null, paths: [], yes: false };
  const setMode = (m) => {
    if (out.mode) throw new Error('give one of --dry-run, --adopt, --remove, --undo');
    out.mode = m;
  };
  for (const a of argv) {
    if (a === '--dry-run' || a === '-n') setMode('dry-run');
    else if (a === '--adopt' || a === '--remove' || a === '--undo') setMode(a.slice(2));
    else if (a === '--yes') out.yes = true;
    else if (!a.startsWith('-') && out.mode === 'adopt') out.paths.push(a);
    else throw new Error(`unknown argument: ${a}`);
  }
  if (!out.mode) throw new Error('no mode given');
  if (out.mode === 'adopt' && !out.paths.length) throw new Error('--adopt needs a path');
  if (out.yes && out.mode !== 'remove') throw new Error('--yes goes with --remove only');
  return out;
}

async function run(argv, { root, answers, session }) {
  let args;
  try {
    args = parse(argv);
  } catch (e) {
    console.error(`himmelctl: migrate-scopes: ${e.message}\n${USAGE}`);
    return 2;
  }
  if ((args.mode === 'remove' || args.mode === 'undo') && inClaudeSession()) {
    console.error(`himmelctl: migrate-scopes --${args.mode} is operator-only; refused inside a Claude session (CLAUDECODE / CLAUDE_CODE_* is set). Run it from your own terminal.`);
    return 2;
  }
  if (args.mode === 'undo') return session(undo);
  const ctx = loadContext(root);
  if (args.mode === 'dry-run') return dryRun(ctx);
  if (args.mode === 'adopt') return adopt(ctx, args.paths, answers());
  return session(() => remove(ctx, { yes: args.yes, answers: answers() }));
}

module.exports = { run };
