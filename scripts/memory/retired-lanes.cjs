#!/usr/bin/env node
// retired-lanes.cjs <repo> <ref>: one row a lane, state<TAB>id<TAB>needs the word "lane" (1) or not (0)<TAB>opt-in variable.
// State L: a row the lane registry had in an earlier version and no longer has. State O: a row marked dormant.
'use strict';

const { execFileSync } = require('node:child_process');

const REGISTRY = 'scripts/lanes/lanes.json';
const { REPO_RELATIVE_PATH: MODELS } = require('../lib/supported-models.cjs');
const [repo, ref] = process.argv.slice(2);
const git = (args, input) => execFileSync('git', ['-C', repo, ...args], { input, maxBuffer: 1 << 28 });

function blobs(specs) {
  const buf = git(['cat-file', '--batch'], specs.map((s) => `${s}\n`).join(''));
  const out = [];
  for (let at = 0; at < buf.length;) {
    const eol = buf.indexOf(10, at);
    const [, type, size] = buf.toString('utf8', at, eol).split(' ');
    at = eol + 1;
    if (type !== 'blob') {
      out.push(null);
      continue;
    }
    out.push(buf.toString('utf8', at, at + Number(size)));
    at += Number(size) + 1;
  }
  return out;
}

let broken = false;
function lanesOf(text) {
  try {
    return JSON.parse(text).lanes.filter((l) => /^[a-z0-9][a-z0-9-]*$/.test(l.id));
  } catch {
    broken = true;
    return [];
  }
}

const [current, models] = blobs([`${ref}:${REGISTRY}`, `${ref}:${MODELS}`]);
const unchecked = (why) => process.stderr.write(`memory-truth: removed lanes were not fully checked: ${why}\n`);
const shallow = () => git(['rev-parse', '--is-shallow-repository']).toString().trim() === 'true';
if (current === null) {
  if (shallow()) unchecked(`the history of ${repo} is shallow`);
  else if (git(['log', '-1', '--format=%H', ref, '--', REGISTRY]).length) unchecked(`${REGISTRY} is gone at ${ref}`);
} else {
  const live = JSON.parse(current).lanes;
  const liveIds = new Set(live.map((l) => l.id));
  const families = new Set((models ? JSON.parse(models).models : []).map((m) => m.family));
  const versions = git(['log', '--format=%H', ref, '--', REGISTRY]).toString().split('\n').filter(Boolean);
  const removed = new Set(blobs(versions.map((v) => `${v}:${REGISTRY}`)).filter((b) => b !== null).flatMap(lanesOf).map((l) => l.id).filter((id) => !liveIds.has(id)));
  if (shallow()) unchecked(`the history of ${repo} is shallow`);
  else if (broken) unchecked(`an earlier version of ${REGISTRY} cannot be read`);
  const row = (state, id, env = '') => `${[state, id, families.has(id) ? 1 : 0, env].join('\t')}\n`;
  process.stdout.write([
    ...[...removed].map((id) => row('L', id)),
    ...live.filter((l) => l.dormant).map((l) => row('O', l.id, l.dormant.optInEnv)),
  ].join(''));
}
