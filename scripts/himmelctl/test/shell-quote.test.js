// Promise: a value printed for the operator to paste reaches the command as one literal word.
'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { spawnSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { shellQuote, resolveBash } = require('../lib/helpers.js');

for (const value of ['x;cmd', '$(id)', '`id`', 'a&b|c>d', 'a b', "a'b", '', '~/x', 'a=b', '*', 'line\nbreak']) {
  test(`${JSON.stringify(value)} round-trips through bash as one word`, () => {
    const throwawayCwd = fs.mkdtempSync(path.join(os.tmpdir(), 'shell-quote-'));
    const r = spawnSync(resolveBash(), ['-c', `set -- ${shellQuote(value)}; printf '%s:%s' "$#" "$1"`], { cwd: throwawayCwd, encoding: 'utf8' });
    fs.rmSync(throwawayCwd, { recursive: true, force: true });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.stdout, `1:${value}`);
  });
}

test('a plain path is printed bare', () => {
  assert.equal(shellQuote('/srv/my-repo/a.b_c@d:e+f'), '/srv/my-repo/a.b_c@d:e+f');
});
