const path = require('node:path');
const root = path.resolve(__dirname, '../../../..');
const { sourcedClosure } = require(path.join(root, 'scripts/hooks/hook-integrity.js'));
const files = require('node:child_process').execFileSync('git', ['ls-files', '-z', '--', '*.sh'], {
  cwd: root, encoding: 'utf8',
});
for (const rel of files.split('\0').filter(Boolean)) {
  const file = path.join(root, rel);
  try {
    const { libs, unresolved } = sourcedClosure(file, root);
    console.log(JSON.stringify({ root, file, libs, unresolved, error: false }));
  } catch {
    console.log(JSON.stringify({ root, file, libs: [], unresolved: [], error: true }));
  }
}
