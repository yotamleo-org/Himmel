'use strict';

const path = require('path');

const TIME_FLAG_BY_SCHEDULE = {
  fetchHealth: '--fetch-health-time',
  harvest: '--harvest-time',
  synthesize: '--synth-time',
  health: '--health-time',
};
const SCHEDULE_ORDER = ['fetchHealth', 'harvest', 'synthesize', 'health'];

const MODEL_FLAG_BY_WORKER = {
  harvest: '--harvest-model',
  synthesize: '--synth-model',
  health: '--health-model',
};
const MODEL_ORDER = ['harvest', 'synthesize', 'health'];

const DAY_CAPABLE_SCHEDULE = 'health';

function pipelineCadenceScriptPath(repoRoot) {
  return path.join(repoRoot, 'scripts', 'luna', 'pipeline-cadence.sh');
}

function buildArmFlags({ cadence, vaultPath, force, dryRun } = {}) {
  if (!cadence || typeof cadence !== 'object') {
    throw new Error('cadence-emit: cadence object is required');
  }
  const schedules = cadence.schedules || {};
  const models = cadence.models || {};
  const flags = [];

  for (const key of SCHEDULE_ORDER) {
    const sched = schedules[key];
    if (!sched || !sched.time) continue;
    if (sched.day && key !== DAY_CAPABLE_SCHEDULE) {
      throw new Error(
        `cadence-emit: schedule '${key}' carries a day (${sched.day}) but pipeline-cadence.sh has no `
        + `--${key}-day flag — only '${DAY_CAPABLE_SCHEDULE}' accepts a day (--health-day); `
        + '--synth-day was removed and there is no --harvest-day/--fetch-health-day',
      );
    }
    flags.push(TIME_FLAG_BY_SCHEDULE[key], sched.time);
  }

  const healthSched = schedules[DAY_CAPABLE_SCHEDULE];
  if (healthSched && healthSched.time) {
    flags.push('--health-day', healthSched.day || 'DAILY');
  }

  for (const key of MODEL_ORDER) {
    if (models[key]) flags.push(MODEL_FLAG_BY_WORKER[key], models[key]);
  }

  if (vaultPath) flags.push('--vault', vaultPath);
  if (force) flags.push('--force');
  if (dryRun) flags.push('--dry-run');
  return flags;
}

module.exports = {
  buildArmFlags,
  pipelineCadenceScriptPath,
  TIME_FLAG_BY_SCHEDULE,
  MODEL_FLAG_BY_WORKER,
  DAY_CAPABLE_SCHEDULE,
};
