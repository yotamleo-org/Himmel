'use strict';
const os = require('node:os');
const path = require('node:path');

if (process.env.FAKE_ACCOUNT_HOME) {
  const real = os.userInfo;
  os.userInfo = (opts) => ({ ...real(opts), homedir: process.env.FAKE_ACCOUNT_HOME });
  require('node:module').syncBuiltinESMExports();
}

if (process.env.PROBE_OUT && process.argv.includes('ui')) {
  const lib = path.join(__dirname, '..', '..');
  require('node:fs').writeFileSync(process.env.PROBE_OUT, JSON.stringify({
    config: require(path.join(lib, 'himmelctl', 'lib', 'luna-config.js')).configPath(),
    policy: require(path.join(lib, 'lib', 'policy-home.cjs')).policyConfigPath(),
  }));
}
