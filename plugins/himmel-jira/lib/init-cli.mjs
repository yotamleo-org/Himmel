#!/usr/bin/env node
import { readFileSync } from 'node:fs';
import { ensureEnvKeys, writeCredentials, runInit, loadEnvIntoProcess, resolveProjects } from './init-flow.mjs';
import { envFilePath } from './jira-fetch.mjs';

const args = Object.fromEntries(process.argv.slice(2).map((a, i, arr) => {
  if (a.startsWith('--')) {
    const next = arr[i + 1];
    return next && !next.startsWith('--') ? [a.slice(2), next] : [a.slice(2), true];
  }
  return null;
}).filter(Boolean));

if (args.check) {
  const envFile = envFilePath(args['env-path']);
  const missing = ensureEnvKeys(envFile, ['JIRA_EMAIL', 'JIRA_API_TOKEN', 'JIRA_BASE_URL']);
  if (missing.length) {
    console.log(`needs-prompt: ${missing.join(' ')}`);
    process.exit(0);
  }
  console.log('env-ok');
  process.exit(0);
}

if (args['write-env']) {
  const envFile = envFilePath(args['env-path']);
  const kvs = {};
  if (args.email) kvs.JIRA_EMAIL = args.email;
  if (args['token-stdin'] && args.token !== undefined) {
    console.error('--token and --token-stdin are mutually exclusive: use --token-stdin');
    process.exit(2);
  }
  if (args['token-stdin']) {
    const token = readFileSync(0, 'utf8').replace(/\r?\n$/, '');
    if (!token) {
      console.error('--token-stdin: stdin was empty, no token to store');
      process.exit(1);
    }
    kvs.JIRA_API_TOKEN = token;
  } else if (args.token) {
    console.error('--token puts the token on the command line; --token-stdin is preferred');
    kvs.JIRA_API_TOKEN = args.token;
  }
  if (args['base-url']) kvs.JIRA_BASE_URL = args['base-url'];
  if (Object.keys(kvs).length === 0) {
    console.error('--write-env requires at least --email, --token-stdin, or --base-url');
    process.exit(2);
  }
  const res = writeCredentials(envFile, kvs);
  if (res.keyring.length) console.log(`keyring-written: ${res.keyring.join(' ')}`);
  if (res.env.length) console.log('env-written');
  process.exit(0);
}

if (args.discover) {
  const envFile = envFilePath(args['env-path']);
  loadEnvIntoProcess(envFile);
  const projects = resolveProjects({ rawArg: args.projects, env: process.env });
  if (!projects.length) {
    console.error('no project configured: set JIRA_PROJECT_KEY (or JIRA_PROJECTS=A,B for several) in ~/.himmel/himmel.conf or your .env, then re-run');
    process.exit(2);
  }
  try {
    const res = await runInit({ envOverride: args['env-path'], projects });
    if (res.needsPrompt) {
      console.error(`init: still missing ${res.missing.join(' ')}; add to ${res.envFile} or with --write-env, then re-run`);
      process.exit(1);
    }
    console.log(res.summary);
    process.exit(0);
  } catch (e) {
    console.error(`init: ${e.message}`);
    process.exit(1);
  }
}

console.error('usage: init-cli.mjs --check | --write-env --email E --token-stdin [--base-url U] | --discover [--projects P,Q]');
process.exit(2);
