// Promise: a child that holds a guard's output does not turn its refusal into a pass in the chain
// selector: names run-hook-with-bash.js run-node.sh himmel-scope.sh hook-integrity.js resolve-node.sh hooks.json settings.json
import { test } from 'node:test';
import { EXITS, exitTable } from './fixtures/bash-guard-chain-testlib.mjs';

for (const [exit] of EXITS.filter(([end]) => end.includes('child'))) {
  test(`table: whoever refuses alone refuses in the chain, for Claude Code and for Codex: ${exit}`, () => exitTable(exit));
}
