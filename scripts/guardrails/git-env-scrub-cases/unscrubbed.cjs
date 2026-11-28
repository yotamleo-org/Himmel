const { execFileSync } = require('node:child_process');

exports.status = function status(repoRoot) {
  return execFileSync('git', ['-C', repoRoot, 'status'], { encoding: 'utf8' });
};
