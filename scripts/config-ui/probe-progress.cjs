'use strict';
const cp = require('child_process');
const Module = require('module');
const path = require('path');

const PREFIX = 'himmel-probe ';
let steps = null;
let cur = -1;
let cadences = [];

function emit(k) {
  cur = k;
  process.stderr.write(PREFIX + JSON.stringify({ i: k + 1, n: steps.length, source: steps[k] }) + '\n');
}

function begin(feed) {
  cadences = feed.CADENCES.map((c) => c.name);
  steps = ['install items', 'doctor checks', ...cadences.map((c) => `${c} cadence`), 'plugin profile', 'lanes, initiative steps, flags and secrets'];
  emit(0);
}

const load = Module._load;
Module._load = function (...a) {
  const m = load.apply(this, a);
  if (!steps && m && Array.isArray(m.CADENCES) && typeof m.buildFeed === 'function') begin(m);
  return m;
};

function stepOf(args) {
  if (!Array.isArray(args) || args.length < 2) return -1;
  const base = path.basename(String(args[0]));
  if (args[1] === '--json' && args[2] === '--no-color') return 1;
  const m = /^(.+)-cadence\.sh$/.exec(base);
  if (m && args[1] === 'status' && cadences.includes(m[1])) return 2 + cadences.indexOf(m[1]);
  if (base === 'plugin-profile.sh' && args[1] === 'list') return steps.length - 2;
  return -1;
}

const spawnSync = cp.spawnSync;
cp.spawnSync = function (file, args, ...rest) {
  if (steps) {
    const k = stepOf(args);
    if (k > cur && (k === 1 || cur >= 1)) emit(k);
  }
  const r = spawnSync.call(this, file, args, ...rest);
  if (steps && cur === steps.length - 2) emit(steps.length - 1);
  return r;
};
