// scripts/lanes/tests/lib/resolve-bash.mjs — test helper
// On Windows a bare `bash` can be the WSL launcher, which cannot read C:/ paths, so this picks a real Git Bash.
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const { resolveBash } = require(join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..', 'hooks', 'run-hook-with-bash.js'));

export const BASH_BIN = resolveBash() || 'bash';
