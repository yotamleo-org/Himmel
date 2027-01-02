#!/usr/bin/env node
// Writes the marked blocks of docs/config-settings.md from the tables `himmelctl config` uses: its help text, RESET_KEYS, PLAIN_KEYS, config-keys.json, the config.json schema and guards.json.
// Usage: node scripts/docs/gen-config-settings-page.mjs [--check] [--root <dir>]; exit 0 written or fresh, 1 stale or not usable.
import { spawnSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const PAGE = 'docs/config-settings.md';
const fail = (why) => {
  console.error(`gen-config-settings-page: ${why}`);
  process.exit(1);
};

const args = process.argv.slice(2);
const at = args.indexOf('--root');
const root = at < 0 ? resolve(dirname(fileURLToPath(import.meta.url)), '../..') : resolve(args[at + 1]);
const bin = join(root, 'scripts/himmelctl/bin.js');
const require = createRequire(bin);
const ctl = require('./bin.js');
const lib = require('./lib/luna-config.js');
const { layersOf } = require('./lib/behaviour-config.js');
const { keys: confKeys } = require('./lib/config-keys.json');
const registry = require('../guardrails/guards.json');
const sections = lib.sections();

const cell = (text) => String(text).replace(/</g, '&lt;').replace(/\|/g, '\\|');
const code = (text) => '`' + String(text).replace(/\|/g, '\\|') + '`';
const codes = (list) => list.map(code).join(', ');
const table = (head, rows) => [head, head.map(() => '---'), ...rows].map((r) => `| ${r.join(' | ')} |`).concat('');
const himmelctl = (...words) => spawnSync(process.execPath, [bin, ...words], { encoding: 'utf8' });

function usage() {
  const help = himmelctl('--help').stdout;
  const commands = [...help.matchAll(/^ +(config (?:list|get|set|reset)\b.*)$/gm)].map((m) => `himmelctl ${m[1]}`);
  const exits = /config list \[[\s\S]*?\bExit: ([\s\S]*?)\n +the switches below/.exec(help);
  const rows = (exits?.[1] ?? '').replace(/\s+/g, ' ').split(', ').map((e) => /^(\d+) (.+)$/.exec(e));
  if (commands.length !== 4 || rows.includes(null)) fail('the help text of himmelctl names its config commands or exit codes in another form');
  return ['```bash', ...commands, '```', '', ...table(['Exit code', 'Meaning'], rows.map((r) => [r[1], cell(r[2])]))];
}

function valuesNamedInRefusal(path) {
  const answer = (value) => himmelctl('config', 'set', path, value, '--dry-run').stderr.trim();
  const said = /(?:must be|takes|refused: not) (.+?)(?: \(got '\?'.*\))?$/.exec(answer('?'));
  if (!said) fail(`himmelctl config set ${path} does not say which values it takes`);
  const folder = answer('/nonexistent/folder').endsWith('is not a directory') ? '; the folder must exist' : '';
  return cell(said[1].replace(/'([a-z-]+)'/g, '`$1`').replace(/\((\^.+\$)\)/, '(`$1`)') + folder);
}

const NAMES = { initiative: () => ctl.INITIATIVE_WORKERS, lanes: ctl.knownLaneIds, 'hooks.plugin': ctl.hookPluginNames };
const STORES = {
  initiative: '`HIMMEL_INITIATIVE`',
  lanes: '`scripts/lanes/lanes.local.json` in the Himmel checkout',
  'hooks.plugin': "Claude Code's own plugin settings",
};

const inProject = (key) => (layersOf(key).includes('project') ? 'yes' : 'no');

function behaviour() {
  const rows = [];
  const names = [];
  for (const section of sections.filter((s) => s.kind === 'behaviour')) {
    const own = Object.keys(ctl.RESET_KEYS).filter((p) => p === section.path || p.startsWith(`${section.path}.`));
    for (const path of own) {
      const key = ctl.RESET_KEYS[path];
      const what = confKeys.find((k) => k.name === key)?.explanation ?? section.explanation;
      rows.push([code(path), cell(what), valuesNamedInRefusal(path), code(key), inProject(key)]);
    }
    const list = NAMES[section.path]?.();
    if (list) {
      const family = `${section.path}.<name>`;
      rows.push([code(family), cell(section.explanation), valuesNamedInRefusal(`${section.path}.${list[0]}`), STORES[section.path], 'no']);
      names.push(`- ${code(family)}: ${codes(list)}`);
    } else if (own.length === 0) fail(`no setting is known for ${section.path}`);
  }
  return [...table(['Setting', 'What it does', 'Values', 'Stored as', 'In a project'], rows), 'The names:', '', ...names];
}

function otherLines() {
  return table(['Setting', 'What it does', 'In a project'],
    [...ctl.PLAIN_KEYS.values()].map((k) => [code(k.name), cell(k.explanation), inProject(k.name)]));
}

function clips() {
  const { pages } = sections.find((s) => s.kind === 'clips');
  return table(['Setting', 'What it does', 'Values', 'Stored as'], pages.map((p) => [code(p.path), cell(p.explanation),
    p.options ? codes(p.options.map((o) => o.value)) : 'text, up to 3000 characters from the page',
    p.options ? '`.clip-settings.json` in your vault' : `\`.clip-templates/${p.path.split('.').at(-1)}.md\` in your vault`]));
}

const JSON_FLAG = 'with `--json`';
const TYPES = {
  string: () => 'text',
  stringOrNull: () => 'text or `null`',
  boolean: () => '`on` or `off`',
  exact: (s) => `only ${code(s.value)}`,
  int: (s) => `a whole number${s.min === undefined ? '' : ` from ${s.min} to ${s.max}`}`,
  hours: () => 'a number of hours above 0, up to 24',
  time: () => 'a local time, `HH:MM`',
  enum: (s, path) => codes(s.values ?? vmModes(path)),
  httpsUrl: () => 'an `https` address',
  taintScope: () => `\`off\`, \`all\`, or a list of projects ${JSON_FLAG}`,
  stringArray: () => `a list of texts ${JSON_FLAG}`,
  salusBlocklist: () => `a list of names ${JSON_FLAG}`,
  cuts: () => `a list of two times, the earlier one first, ${JSON_FLAG}`,
  graphChoices: () => `an object ${JSON_FLAG}`,
  record: (s, path) => `an object ${JSON_FLAG}, or one entry as ${code(`${path}.<name>`)}`,
  map: (s, path) => `an object of lists ${JSON_FLAG}, or one list as ${code(`${path}.<name>`)}`,
  free: () => `a list ${JSON_FLAG}`,
};

function vmModes(path) {
  const said = path === 'vm.mode' && /one of \[(.+?)\]/.exec(lib.validateVm({ mode: null })[0]);
  return said ? said[1].split(', ') : fail(`the values of ${path} are not known`);
}

function leaves(node, keys = []) {
  if (!node.fields) return [{ path: keys.join('.'), node }];
  return Object.entries(node.fields).flatMap(([k, n]) => leaves(n, [...keys, k]));
}

function preset(path) {
  if (path.startsWith('luna.cadence.models.')) return "the model Himmel's routing picks";
  const value = path.split('.').reduce((v, k) => v?.[k], lib.defaultConfig());
  if (value === undefined) return 'not set';
  if (typeof value === 'boolean') return value ? '`on`' : '`off`';
  return code(value);
}

function configJson(isProtected) {
  const rows = [];
  const grouped = new Set();
  const row = (path, ...rest) => {
    if (lib.isProtectedPath(path) === isProtected) rows.push([code(path), ...rest]);
  };
  for (const { path, node } of leaves(lib.pathSpec([]))) {
    if (node.type === 'registry' || ctl.RESET_KEYS[path]) continue;
    if (!TYPES[node.type]) fail(`${path} has a type this program has no words for: ${node.type}`);
    const [over] = sections.filter((s) => s.kind !== 'behaviour' && (path === s.path || path.startsWith(`${s.path}.`)))
      .sort((a, b) => b.path.length - a.path.length);
    if (over && over.path !== path && !grouped.has(over.path)) {
      grouped.add(over.path);
      const more = lib.pathSpec(over.path.split('.')).open ? `, or one entry as ${code(`${over.path}.<name>`)}` : '';
      row(over.path, cell(over.explanation), `an object ${JSON_FLAG}${more}`, 'see its parts');
    }
    const part = over ? `Part of ${code(over.path)}.` : 'Himmel does not describe it yet.';
    row(path, over?.path === path ? cell(over.explanation) : part, TYPES[node.type](node, path), preset(path));
    for (const s of sections.filter((entry) => entry.path.startsWith(`${path}.`))) {
      row(s.path, cell(s.explanation), s.confirm ? 'text; `config set` asks you first' : 'text', 'not set');
    }
  }
  return table(['Setting', 'What it does', 'Values', 'Default'], rows);
}

function policyValues() {
  const known = [
    ...confKeys.filter((k) => k.class === 'policy').map((k) => [`policy.${k.name}`, `${k.explanation} ${k.effect.split(' Operator-only:')[0]}`]),
    ...sections.filter((s) => s.kind === 'upperScalars' && s.path !== 'policy').map((s) => [s.path, s.explanation]),
  ];
  return table(['Setting', 'What it does'], known.map(([path, what]) => [code(path), cell(what)]));
}

function guards() {
  const workflow = registry.guards.filter((g) => g.tier === 'workflow');
  const open = workflow.filter((g) => g.allowedModes.length > 1);
  const fixed = workflow.filter((g) => g.allowedModes.length === 1);
  const name = (g) => `policy.guards.${g.id}`;
  return [
    ...table(['Setting', 'Values', 'Default', 'Older switch, `on` or `off`'], open.map((g) => [
      code(name(g)),
      codes(g.allowedModes),
      code(g.defaultMode),
      g.legacyKey ? code(`policy.workflowGuards.${g.legacyKey}`) : 'none; nothing reads the mode today',
    ])),
    `These take one value only, so there is nothing to change: ${codes(fixed.map(name))}.`,
    '',
    'All other guards always enforce. `config list` counts them and does not list them.',
  ];
}

function limits() {
  const numbers = (s) => `a whole number ${s.max ? `from ${s.zeroDisables ? 0 : 1} to ${s.max}` : `of ${s.zeroDisables ? 0 : 1} or more`}`;
  return table(['Setting', 'Values', 'Default', 'What is read today'],
    Object.entries(registry.limits).map(([name, s]) => [code(`policy.limits.${name}`), numbers(s), code(s.default), code(s.knob)]));
}

function features() {
  const names = ctl.featureNames().map((n) => `features.${n}`);
  return [names.length ? `\`on\` or \`off\`, protected: ${codes(names)}.` : 'Himmel has no feature switch of this kind today, so there is no name to set.'];
}

const BLOCKS = {
  usage,
  behaviour,
  lines: otherLines,
  clips,
  open: () => configJson(false),
  protected: () => configJson(true),
  policy: policyValues,
  guards,
  limits,
  features,
};

const page = readFileSync(join(root, PAGE), 'utf8');
let made = page;
for (const [name, make] of Object.entries(BLOCKS)) {
  const start = `<!-- config-${name}:start -->`;
  const end = `<!-- config-${name}:end -->`;
  const [before, rest, ...more] = made.split(start);
  const [, after, ...extra] = (rest ?? '').split(end);
  if (after === undefined || more.length || extra.length) fail(`${PAGE} needs one ${start} and after it one ${end}`);
  made = `${before}${start}\n\n${make().join('\n').trimEnd()}\n\n${end}${after}`;
}
if (made !== page) {
  if (args.includes('--check')) fail(`${PAGE} is not what himmelctl config knows; run: node scripts/docs/gen-config-settings-page.mjs`);
  writeFileSync(join(root, PAGE), made);
}
