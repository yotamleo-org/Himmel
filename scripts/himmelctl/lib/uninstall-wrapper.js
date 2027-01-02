'use strict';

const { spawnSync } = require('child_process');
const path = require('path');
const readline = require('readline');
const helpersLib = require('./helpers.js');
const launcherLib = require('./launcher.js');

function displayCommand(cmd) {
  return cmd.argv.map(helpersLib.shellQuote).join(' ');
}

function runSpawn(cmd, opts = {}) {
  const spawnOpts = { stdio: 'inherit' };
  if (opts.env) spawnOpts.env = opts.env;
  const r = spawnSync(cmd.argv[0], cmd.argv.slice(1), spawnOpts);
  if (r.error) {
    console.error(`himmelctl: failed to launch ${cmd.argv[0]}: ${r.error.message}`);
    return 1;
  }
  return typeof r.status === 'number' ? r.status : 1;
}

function askConfirmSafe(prompt, eofValue = 'n') {
  return new Promise((resolve) => {
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: false });
    let answered = false;
    rl.question(prompt, (ans) => {
      answered = true;
      rl.close();
      resolve(ans || '');
    });
    rl.on('close', () => {
      if (!answered) resolve(eofValue);
    });
  });
}

function deriveUninstallCommand(repoRoot, bashPath, args = {}) {
  const scriptsDir = path.join(repoRoot, 'scripts');
  const argv = [bashPath, path.join(scriptsDir, 'uninstall.sh'), args.dryRun ? '--dry-run' : '--yes'];
  if (args.scope === 'project') argv.push('--project');
  if (args.purgeState) argv.push('--purge-state');
  if (args.purgeState && !args.yes && !args.dryRun) argv.push('--ask-search-tool');
  return { argv };
}

async function runUninstallWrapper(args, { bashPath, repoRoot, header, afterRun }) {
  const cmd = deriveUninstallCommand(repoRoot, bashPath, args);
  header(args.purgeState);
  console.log(`derived: ${displayCommand(cmd)}`);

  if (args.dryRun) return runSpawn(cmd);

  if (!args.yes) {
    if (!process.stdin.isTTY || !process.stdout.isTTY) {
      console.error('himmelctl: ERROR: non-interactive run without --yes — aborting (fail-closed).');
      console.error('  Re-run with --yes to confirm, or --dry-run to preview.');
      return 2;
    }
    const EOF = '\u0000himmelctl-eof';
    const ans = await askConfirmSafe('Proceed? [y/N] ', EOF);
    if (ans === EOF) {
      console.error('himmelctl: ERROR: non-interactive run without --yes — aborting (fail-closed).');
      console.error('  Re-run with --yes to confirm, or --dry-run to preview.');
      return 2;
    }
    if (!/^\s*(y|yes)\s*$/i.test(ans)) {
      console.log('himmelctl: declined; nothing run.');
      return 3;
    }
  }
  const rc = runSpawn(cmd, { env: { ...process.env, HIMMEL_UNINSTALL_REAL_HOME: '1' } });
  if (args.scope === 'project') {
    afterRun(rc);
    return rc;
  }
  if (rc === 0) {
    launcherLib.removeHimmelctlLaunchers();
  } else {
    console.error(`himmelctl: WARN: uninstall teardown exited ${rc} — PATH launchers left in place; fix the failure and re-run \`himmelctl uninstall\`.`);
  }
  afterRun(rc);
  return rc;
}

module.exports = {
  deriveUninstallCommand,
  runUninstallWrapper,
};
