#!/usr/bin/env node
// scripts/lib/gen-secrets-doc.mjs — externalization Stage 1
// (design A14/A15).
//
// .env.example's generated secrets block (bounded by the BEGIN/END markers
// below) is rendered straight from scripts/himmelctl/lib/secrets-manifest.json
// — the SAME manifest the wizard's secrets step reads. One source, two
// consumers: editing the manifest and re-running `write` is the only
// supported way to change either. Modeled on scripts/lib/gen-commands-
// catalog.mjs's three-verb shape — see that file for the
// CI/pre-commit staged-vs-working-tree rationale this one reuses verbatim.
//
// Usage:
//   node scripts/lib/gen-secrets-doc.mjs check   # CI: exit 1 on drift
//   node scripts/lib/gen-secrets-doc.mjs write   # regenerate in place
//   node scripts/lib/gen-secrets-doc.mjs check --staged  # pre-commit: STAGED blobs
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { isMain } from './is-main.mjs';

export const BEGIN_MARKER = '# === GENERATED: secrets manifest (scripts/lib/gen-secrets-doc.mjs -- DO NOT HAND-EDIT; source: scripts/himmelctl/lib/secrets-manifest.json) -- BEGIN ===';
export const END_MARKER = '# === GENERATED: secrets manifest -- END ===';

const REQUIRED_FIELDS = ['name', 'storage', 'obtain', 'probe', 'required', 'feature'];

export const FEATURE_IDS = ['core', 'vault', 'cadence', 'bridge', 'whisper', 'lane:codex', 'lane:hermes'];

export function validateManifestShape(secrets) {
  const problems = [];
  const seen = new Set();
  for (const s of secrets) {
    const label = (s && s.name) || '(unnamed)';
    for (const field of REQUIRED_FIELDS) {
      if (!s || typeof s[field] !== 'string' || s[field].trim() === '') {
        problems.push(`secret ${label}: missing/empty field "${field}"`);
      }
    }
    if (s && s.name) {
      if (seen.has(s.name)) problems.push(`duplicate secret name: ${s.name}`);
      seen.add(s.name);
    }
    if (s && s.required && s.required !== 'required' && s.required !== 'optional') {
      problems.push(`secret ${label}: "required" must be "required" or "optional", got "${s.required}"`);
    }
    if (s && s.feature && FEATURE_IDS.indexOf(s.feature) === -1) {
      problems.push(`secret ${label}: "feature" must be one of ${FEATURE_IDS.join('|')}, got "${s.feature}"`);
    }
  }
  return problems;
}

const FEATURE_SECTION_LABELS = {
  core: 'core -- always applies, every profile',
  vault: 'luna vault sources (asked when vault!=none; skip if you answered vault=none)',
  cadence: 'luna cadences (asked when vault!=none; skip if no cadence is armed)',
  bridge: 'telegram bridge (asked when vault!=none; skip if you declined it)',
  whisper: 'voice transcription / whisper (needs the telegram bridge enabled; skip if you declined it)',
  'lane:codex': 'codex lane (opt-in; skip unless you selected codex)',
  'lane:hermes': 'hermes lane (opt-in; skip unless you selected hermes)',
};

export function renderSecretsBlock(secrets) {
  const lines = [BEGIN_MARKER];
  const byName = (a, b) => a.name.localeCompare(b.name);
  const emitGroup = (label, group) => {
    if (group.length === 0) return;
    lines.push(`# -- ${label} --`);
    for (const s of [...group].sort(byName)) {
      lines.push(`# ${s.name} (${s.required}) -- probe: ${s.probe}`);
      lines.push(`#   storage: ${s.storage}`);
      lines.push(`#   obtain:  ${s.obtain}`);
    }
  };
  for (const feature of FEATURE_IDS) {
    emitGroup(FEATURE_SECTION_LABELS[feature] || feature, secrets.filter((s) => s.feature === feature));
  }
  emitGroup('other', secrets.filter((s) => FEATURE_IDS.indexOf(s.feature) === -1));
  lines.push(END_MARKER);
  return lines.join('\n');
}

export function regenerateEnvExample(envExampleText, secrets, mode) {
  const lines = envExampleText.split(/\r?\n/);
  const beginIdx = lines.indexOf(BEGIN_MARKER);
  const endIdx = lines.indexOf(END_MARKER);
  if (beginIdx === -1 || endIdx === -1 || endIdx < beginIdx) {
    throw new Error('gen-secrets-doc: BEGIN/END markers not found in .env.example (or END before BEGIN) -- the generated region was removed or hand-edited; restore the marker pair before running write');
  }
  const wantBlock = renderSecretsBlock(secrets).split('\n');
  const haveBlock = lines.slice(beginIdx, endIdx + 1);
  const changed = haveBlock.join('\n') !== wantBlock.join('\n');
  if (mode === 'check') {
    return { violations: changed ? [{ have: haveBlock.join('\n'), want: wantBlock.join('\n') }] : [], changed };
  }
  const out = [...lines.slice(0, beginIdx), ...wantBlock, ...lines.slice(endIdx + 1)];
  return { text: out.join('\n'), changed, violations: [] };
}

export function loadManifestSecrets(manifestText, manifestLabel) {
  const parsed = JSON.parse(manifestText);
  const secrets = parsed && parsed.secrets;
  if (!Array.isArray(secrets) || secrets.length === 0) {
    throw new Error(`gen-secrets-doc: ${manifestLabel} has a missing, null, non-array, or empty "secrets" key -- refusing to generate or accept an empty secrets block`);
  }
  return secrets;
}

export function loadProbeIds(probesJsText) {
  const body = probesJsText.match(/const PROBES = \{([\s\S]*?)\n\};/);
  if (!body) throw new Error('gen-secrets-doc: could not locate the PROBES dispatch map in probes.js');
  const ids = new Set();
  const re = /^\s*(?:'([^']+)'|([A-Za-z_$][\w$]*))\s*:/gm;
  let m;
  while ((m = re.exec(body[1])) !== null) {
    ids.add(m[1] || m[2]);
  }
  return ids;
}

export function main(mode, staged, overrides = {}) {
  const root = overrides.root || resolve(join(fileURLToPath(import.meta.url), '..', '..', '..'));
  const manifestPath = overrides.manifestPath || join(root, 'scripts/himmelctl/lib/secrets-manifest.json');
  const envExamplePath = overrides.envExamplePath || join(root, '.env.example');

  const manifestText = staged
    ? execFileSync('git', ['show', ':scripts/himmelctl/lib/secrets-manifest.json'], { cwd: root, encoding: 'utf8' })
    : readFileSync(manifestPath, 'utf8');
  const envExampleText = staged
    ? execFileSync('git', ['show', ':.env.example'], { cwd: root, encoding: 'utf8' })
    : readFileSync(envExamplePath, 'utf8');

  const manifestLabel = staged ? `${manifestPath} (staged)` : manifestPath;
  let secrets;
  try {
    secrets = loadManifestSecrets(manifestText, manifestLabel);
  } catch (e) {
    console.error(e.message);
    return 1;
  }
  const shapeProblems = validateManifestShape(secrets);
  if (shapeProblems.length > 0) {
    for (const p of shapeProblems) console.error(`gen-secrets-doc: ${p}`);
    return 1;
  }

  const { violations, changed, text } = regenerateEnvExample(envExampleText, secrets, mode);

  if (mode === 'check') {
    if (violations.length === 0) return 0;
    console.error('gen-secrets-doc: .env.example\'s generated secrets block is stale relative to scripts/himmelctl/lib/secrets-manifest.json.');
    console.error('Run: node scripts/lib/gen-secrets-doc.mjs write');
    return 1;
  }
  if (changed) writeFileSync(envExamplePath, text);
  return 0;
}

if (isMain(import.meta.url)) {
  const args = process.argv.slice(2);
  const staged = args.includes('--staged');
  const mode = args.find((a) => a === 'check' || a === 'write');
  if (!mode) {
    console.error('usage: node scripts/lib/gen-secrets-doc.mjs <check|write> [--staged]');
    process.exitCode = 2;
  } else if (staged && mode !== 'check') {
    console.error('gen-secrets-doc: --staged is only valid with check (write always regenerates the working tree)');
    process.exitCode = 2;
  } else {
    process.exitCode = main(mode, staged);
  }
}
