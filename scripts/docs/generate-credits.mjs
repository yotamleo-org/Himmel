#!/usr/bin/env node
// Generate docs/credits.md offline; --check refuses a missing or stale page.
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

function isGitIgnored(root, relPath) {
  if (!fs.existsSync(path.join(root, '.git'))) return false;
  const env = { ...process.env };
  for (const key of ['GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE', 'GIT_COMMON_DIR']) delete env[key];
  const res = spawnSync('git', ['check-ignore', '-q', '--', relPath], { cwd: root, env, stdio: 'ignore' });
  return res.status === 0;
}

function attribution(text) {
  const section = text.match(/<!-- credits-metadata:start -->([\s\S]*?)<!-- credits-metadata:end -->/);
  if (!section) throw new Error('missing credits metadata in scripts/docs/licence-records.md');
  const records = new Map();
  for (const line of section[1].trim().split('\n')) {
    if (!line.startsWith('|')) continue;
    const cells = line.split('|').slice(1, -1).map(cell => cell.trim());
    if (cells[0] === 'Item' || /^-+$/.test(cells[0])) continue;
    if (cells.length !== 5 || !/^(plugin|fork|skill):.+/.test(cells[0])) {
      throw new Error(`malformed credits metadata row: ${line}`);
    }
    const [key, source, author, license, pin] = cells.map(cell => cell === '—' ? '' : cell);
    if (records.has(key)) throw new Error(`duplicate credits metadata: ${key}`);
    records.set(key, { source, author, license, pin });
  }
  return records;
}

function isHttps(value) {
  if (!value.startsWith('https://')) return false;
  try {
    new URL(value);
    return true;
  } catch {
    return false;
  }
}

function passages(text, root) {
  const section = text.match(/<!-- credits-passages:start -->([\s\S]*?)<!-- credits-passages:end -->/);
  if (!section) throw new Error('missing credits passages in scripts/docs/licence-records.md');
  const rows = [];
  for (const line of section[1].trim().split('\n')) {
    if (!line.trim()) continue;
    if (!line.startsWith('|')) throw new Error(`malformed credits passage row: ${line}`);
    const cells = line.split('|').slice(1, -1).map(cell => cell.trim());
    if (cells[0] === 'What' || /^-+$/.test(cells[0])) continue;
    if (cells.length !== 6) throw new Error(`malformed credits passage row: ${line}`);
    const [what, source, author, license, how, where] = cells;
    for (const [value, field] of [[what, 'what'], [author, 'author'], [license, 'licence'], [where, 'where']]) required(value, what, field);
    if (!isHttps(source)) throw new Error(`${what}: source must be an HTTPS URL`);
    if (how !== 'vendored' && how !== 'inspired by') throw new Error(`${what}: how used must be vendored or inspired by`);
    if (!fs.statSync(path.join(root, where), { throwIfNoEntry: false })?.isFile()) throw new Error(`${what}: ${where} does not exist as a file`);
    rows.push({ what, source, author, license, how, where });
  }
  return rows;
}

function required(value, name, field) {
  if (typeof value !== 'string' || !value.trim()) throw new Error(`${name}: missing ${field}`);
  return value;
}

function cell(value) {
  return value.replace(/&/g, '&amp;').replace(/\|/g, '&#124;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/[\r\n]/g, ' ');
}

function table(rows, fork = false) {
  const header = '| Name | Source | Author | Licence | Pin / tracking |' + (fork ? ' Role |' : '');
  const divider = '|---|---|---|---|---|' + (fork ? '---|' : '');
  return [header, divider, ...rows.sort((a, b) => a.name < b.name ? -1 : a.name > b.name ? 1 : 0).map(row => {
    const values = [row.name, row.source, row.author, row.license, row.pin];
    if (fork) values.push(row.role);
    return '| ' + values.map(cell).join(' | ') + ' |';
  })].join('\n');
}

function passageTable(rows) {
  return ['| What | Source | Author | Licence | How used | Where |', '|---|---|---|---|---|---|',
    ...rows.sort((a, b) => a.what < b.what ? -1 : a.what > b.what ? 1 : 0).map(row =>
      '| ' + [row.what, row.source, row.author, row.license, row.how, row.where].map(cell).join(' | ') + ' |')].join('\n');
}

function generate(root) {
  const read = file => fs.readFileSync(path.join(root, file), 'utf8');
  const plugins = JSON.parse(read('marketplace/.claude-plugin/marketplace.json')).plugins;
  const forks = JSON.parse(read('scripts/guardrails/himmel-adapters.json'));
  const records = attribution(read('scripts/docs/licence-records.md'));
  const borrowed = passages(read('scripts/docs/licence-records.md'), root);
  const seen = new Set();
  function take(key) {
    if (seen.has(key)) throw new Error(`duplicate inventory item: ${key}`);
    seen.add(key);
    return records.get(key) || {};
  }
  function complete(row) {
    for (const field of ['name', 'source', 'author', 'license', 'pin']) required(row[field], row.name, field);
    if (!isHttps(row.source)) throw new Error(`${row.name}: source must be an HTTPS URL`);
    return row;
  }
  const pluginRows = plugins.map(plugin => {
    const extra = take(`plugin:${plugin.name}`);
    const remote = typeof plugin.source === 'object' && plugin.source !== null ? plugin.source : null;
    return complete({
      name: plugin.name,
      source: (remote?.url || extra.source || '').replace(/\.git$/, ''),
      author: extra.author || plugin.author?.name,
      license: plugin.license || extra.license,
      pin: remote ? (remote.sha || remote.ref || 'Not pinned in marketplace') : (extra.pin || 'In-tree'),
    });
  });
  const forkRows = forks.filter(fork => fork.upstream !== null).map(fork => {
    const extra = take(`fork:${fork.nwo}`);
    const pin = fork.pin_site ? `branch ${fork.himmel_branch}; [pin site](../${fork.pin_site})` : `branch ${fork.himmel_branch}; no pin site registered`;
    return complete({
      name: fork.nwo,
      source: `https://github.com/${required(fork.upstream, fork.nwo, 'upstream')}`,
      author: extra.author || fork.upstream.split('/')[0],
      license: extra.license,
      pin,
      role: required(fork.role, fork.nwo, 'role'),
    });
  });
  const skills = [];
  for (const [key, extra] of records) {
    if (key.startsWith('skill:')) skills.push(complete({ name: key.slice(6), ...extra }));
    else if (!seen.has(key)) throw new Error(`unused credits metadata: ${key}`);
  }
  const standaloneRoot = path.join(root, '.claude/skills');
  const creditedSkills = new Set(skills.flatMap(row => row.name.split(' + ')));
  if (fs.existsSync(standaloneRoot)) {
    for (const entry of fs.readdirSync(standaloneRoot, { withFileTypes: true })) {
      if (entry.isDirectory() && fs.existsSync(path.join(standaloneRoot, entry.name, 'SKILL.md')) && !creditedSkills.has(entry.name)) {
        if (isGitIgnored(root, path.posix.join('.claude/skills', entry.name, 'SKILL.md'))) continue;
        throw new Error(`missing credits metadata: skill:${entry.name}`);
      }
    }
  }
  return `# Credits

himmel builds on the work of the authors and communities below. Thank you.
This inventory includes opt-in plugins, not just the active plugin profile.
The fork registry also includes dormant and contribution-only repositories;
the role column distinguishes those from runtime dependencies.

<!-- Generated by scripts/docs/generate-credits.mjs. Do not edit by hand. -->

## Plugins and their skill families

One row per entry in [the marketplace manifest](../marketplace/.claude-plugin/marketplace.json).
A plugin row credits its bundled skill family; it is not a claim that every
skill is enabled. Remote pins come directly from the manifest. In-tree
vendoring records name the upstream pins and carried deviations.
How used: installed from the pin, or vendored in-tree where the pin links a vendoring record.

${table(pluginRows)}

## Standalone skill families

These are the skills outside marketplace plugins, recorded in
\`scripts/docs/licence-records.md\`.
How used: vendored, or fetched from the pin into a Gemini profile of T3 Code.

${table(skills)}

## Forks

One row per entry in [the fork adapter registry](../scripts/guardrails/himmel-adapters.json).
The name identifies our fork; Source links to its upstream. Tracking branches
are mutable, not immutable pins. Where registered, the pin-site link is the
source of truth for the shipped revision; no pin is invented for dormant forks.

${table(forkRows, true)}

## Inspired by and borrowed passages

Text or ideas from elsewhere inside a skill, command, document or script himmel
wrote. \`vendored\` means the file runs a vendored copy; \`inspired by\` means himmel wrote its own text from
the idea, at most repeating a short phrase or format string. \`Not established\` means the licence could not be established: it
grants no permission to copy, and nothing was copied.

${passageTable(borrowed)}

## Licences and regeneration

This is an attribution index, not a relicensing or compatibility verdict.
An unknown or undeclared licence grants no permission to copy that source.
Mixed and source-available terms remain visible rather than being labelled MIT.
Retained licence texts are in \`scripts/docs/licence-records.md\`; the notices shipped
with himmel are in \`THIRD-PARTY-NOTICES.md\`.

Generate from the checked-in sources (Node.js, no network):

\`\`\`bash
node scripts/docs/generate-credits.mjs
node scripts/docs/generate-credits.mjs --check
\`\`\`

When adding a plugin or fork, record any missing attribution fields in the
credits metadata table in \`scripts/docs/licence-records.md\`, then regenerate.
The check rejects missing rows, changed pins, missing licence metadata,
uncredited standalone directories under \`.claude/skills\`, passage rows with an unknown use, a non-HTTPS source or a missing file, and unused plugin/fork metadata. \`scripts/docs/test-generate-credits.sh\` runs it
against this tree as well as missing-row fixtures in CI.
`;
}

try {
  const { values } = parseArgs({ options: {
    root: { type: 'string', default: fileURLToPath(new URL('../../', import.meta.url)) },
    check: { type: 'boolean', default: false },
  } });
  const root = path.resolve(values.root);
  const expected = generate(root);
  const output = path.join(root, 'docs/credits.md');
  if (values.check) {
    if (!fs.existsSync(output) || fs.readFileSync(output, 'utf8') !== expected) {
      throw new Error('docs/credits.md is missing or stale; run node scripts/docs/generate-credits.mjs');
    }
    console.log('credits: current; every shipped plugin and registered fork has a row');
  } else {
    fs.writeFileSync(output, expected);
    console.log('credits: generated docs/credits.md');
  }
} catch (error) {
  console.error(`credits: ${error.message}`);
  process.exitCode = 1;
}
