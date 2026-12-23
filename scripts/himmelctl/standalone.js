#!/usr/bin/env node
'use strict';

const path = require('path');
const uninstallWrapperLib = require('./lib/uninstall-wrapper.js');
const helpersLib = require('./lib/helpers.js');

const bundleRoot = __dirname;

function ledgerHimmelRoot() {
  try {
    const provLib = require('./lib/provenance.js');
    const fs = require('fs');
    const lines = fs.readFileSync(provLib.ledgerPath(), 'utf8').trim().split('\n');
    for (let i = lines.length - 1; i >= 0; i--) {
      if (!lines[i]) continue;
      const row = JSON.parse(lines[i]);
      if (row.op === 'install-begin' && row.himmel_root) return row.himmel_root;
    }
  } catch (_e) { }
  return null;
}

function parseArgs(argv) {
  const args = { dryRun: false, purgeState: false, yes: false };
  for (const a of argv) {
    if (a === '--dry-run' || a === '-n') args.dryRun = true;
    else if (a === '--purge-state') args.purgeState = true;
    else if (a === '--yes' || a === '-y') args.yes = true;
    else return null;
  }
  return args;
}

function printCheckoutNotPresent(himmelRoot) {
  console.error(`himmel's checkout ${himmelRoot ? '`' + himmelRoot + '`' : '(unknown)'} is not present. Only \`himmelctl uninstall\` works without it.`);
  console.error('To use himmel again, clone it and run `node <clone>/scripts/himmelctl/bin.js ensure`, which re-points this launcher.');
}

async function main() {
  const [verb, ...rest] = process.argv.slice(2);
  const himmelRoot = ledgerHimmelRoot();

  if (verb !== 'uninstall') {
    printCheckoutNotPresent(himmelRoot);
    return 1;
  }

  const args = parseArgs(rest);
  if (!args) {
    printCheckoutNotPresent(himmelRoot);
    return 1;
  }

  const header = (purgeState) => {
    console.log(`himmelctl: standalone uninstaller (bundle ${bundleRoot}, himmel_root ${himmelRoot || '(not present)'})`);
    console.log('himmelctl: (offboard plan skipped: running without the clone)');
    void purgeState;
  };
  const afterRun = (rc) => {
    if (rc === 0 && !args.dryRun && !args.purgeState) {
      console.log(`himmelctl: to finish removing state, re-run: ${helpersLib.nodeScriptCmd(path.join(bundleRoot, 'standalone.js'))} uninstall --purge-state`);
    }
  };

  const rc = await uninstallWrapperLib.runUninstallWrapper(args, {
    bashPath: 'bash',
    repoRoot: bundleRoot,
    header,
    afterRun,
  });
  return rc;
}

if (require.main === module) {
  main().then((rc) => process.exit(rc)).catch((e) => {
    console.error(`himmelctl: standalone uninstaller failed: ${e.message}`);
    process.exit(1);
  });
}

module.exports = { main };
