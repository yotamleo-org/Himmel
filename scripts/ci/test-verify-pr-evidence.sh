#!/usr/bin/env bash
# Promise: only scanned, sandboxed evidence for these exact inputs can pass rehearsal.
set -Euo pipefail
trap 'exit 1' ERR
export JIRA_PROJECT_KEY=HIMMEL GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$root/scripts/lib/himmel-tmp.sh"
d=$(himmel_tmp_mkdir rehearsal-test) || exit 1
trap 'rm -rf "$d"' EXIT
export HIMMEL_TMP_ROOT=$d
python3 -I - "$root" "$d" <<'PY'
from concurrent.futures import ThreadPoolExecutor
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess as sp
import sys

root, work = map(Path, sys.argv[1:])
repo = work / 'anchor'
repo.mkdir()
os.chdir(repo)
for pattern in ('scripts/ci/verify-pr-evidence.sh', 'scripts/evidence/required.sh',
                'scripts/evidence/secret-scan.mjs', 'scripts/lib/dev-receipt.sh',
                'scripts/lib/himmel-tmp.sh', 'scripts/lib/go-gate.sh', 'scripts/evidence/verify.py',
                'scripts/verify/paths.tsv', 'marketplace/plugins/himmel-ops/scripts/ticket-policy*.mjs'):
    for path in root.glob(pattern):
        target = path.relative_to(root)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, target)
tool = Path('scripts/ci/verify-pr-evidence.sh')
shim = work / 'shim'
shim.mkdir()
(shim / 'uname').write_text('#!/bin/sh\necho Linux\n')
(shim / 'bwrap').write_text('#!/bin/sh\nexit 0\n')
if not shutil.which('flock'):
    (shim / 'flock').write_text('#!/usr/bin/env python3\nimport fcntl, sys\na = sys.argv[1:]\nwhile a and a[0].startswith("-"):\n    a = a[2:] if a[0] == "-w" else a[1:]\nfcntl.flock(int(a[0]), fcntl.LOCK_EX)\n')
if os.uname().sysname != 'Linux':
    (shim / 'stat').write_text('#!/bin/sh\nif [ "$1" = -f ] && [ "$2" = -c ] && [ "$3" = %T ]; then echo apfs; exit 0; fi\nexec /usr/bin/stat "$@"\n')
for f in shim.iterdir():
    f.chmod(0o755)
os.environ['PATH'] = str(shim) + os.pathsep + os.environ['PATH']
home = work / 'home'
(home / '.config/himmel').mkdir(parents=True)
(home / '.config/himmel/go-hmac.key').write_text(os.urandom(32).hex() + '\n')
os.environ['HOME'] = str(home)
os.environ['REAL_RECORD'] = str(root / 'scripts/evidence/record.sh')
record = Path('scripts/evidence/record.sh')
log = work / 'calls'
os.environ['CALL_LOG'] = str(log)
scans = work / 'scans'
record.write_text(r"""set -eu
if [ "$1" = --print-header ]; then exec bash "$REAL_RECORD" "$@"; fi
python3 -I - "$@" <<'STUB'
import hashlib,json,os,subprocess,sys
from pathlib import Path
args = sys.argv[1:]
opts = dict(zip(args[::2], args[1::2]))
out = Path(opts['--out'])
assert out.parent.stat().st_mode & 0o777 == 0o700
with open(os.environ['CALL_LOG'],'a') as f:
    print(json.dumps(args), file=f)
side = opts['--side']
case = os.environ.get('CASE')
def refuse(reason):
    print('EVIDENCE-REFUSED', reason, file=sys.stderr)
    sys.exit(2)
if case == 'sandbox': refuse('no-sandbox-available')
if case == 'raw': refuse('secret-in-raw-output')
if side == 'after' and case == 'no-claim': refuse('no-claim')
if side == 'after' and case in ('mismatch','retry-error'):
    if opts['--expect'] == 'holds': refuse('claim-mismatch')
    if case == 'retry-error': refuse('no-sandbox-available')
if side == 'mutant' and case == 'held': refuse('claim-mismatch')
(out / 'frames').mkdir(parents=True, exist_ok=True)
for path in ('transcript.txt','final.txt','frames/00001.txt'):
    (out / path).write_text('sk' + '-' + 'a'*24 if case == path else 'safe')
opened = b'' if case == 'empty' else os.environ.get('OPENED', 'feature.sh').encode() + b'\n'
(out / 'opened.txt').write_bytes(opened)
claim = opts['--expect']
driver = 'scripts/evidence/drivers/himmel/' + opts['--ticket'].split('-')[1] + '.sh'
blob = subprocess.check_output(['git','rev-parse',opts['--driver-ref']+':'+driver],text=True).strip()
data = dict(mode='verify', sandbox='bwrap', test=False, side=side, ref=opts['--ref'], driver_blob=blob,
            opened_sha256=hashlib.sha256(opened).hexdigest(), driver_path=driver, size='160x45',
            exit=9 if case == 'exit' else int(claim == 'fails'),
            claim='holds' if case == 'claim' or claim == 'holds' else 'fails: missing')
(out / 'side.json').write_text(json.dumps(data))
STUB
""")
with Path('scripts/evidence/secret-scan.mjs').open('a') as f:
    f.write("\nimport {appendFileSync} from 'node:fs'; if(process.argv.includes('--driver')) appendFileSync('../scans','1');\n")

def git(*args):
    return sp.check_output(['git', *args], text=True).strip()

def commit():
    git('add', '.')
    git('commit', '-qm', 'change')
    return git('rev-parse', 'HEAD')

git('init', '-qb', 'main')
git('config', 'user.name', 'test')
git('config', 'user.email', 'test@example.org')
feature = Path('feature.sh')
feature.write_text('old')
merge = commit()
feature.write_text('base')
base = commit()
git('update-ref', 'refs/remotes/origin/main', base)
git('switch', '-qc', 'topic', merge)
key = os.environ['JIRA_PROJECT_KEY'] + '-42'
proof = work / (key + '.md')
title = work / 'title'
title.write_text('feat: [' + key + '] evidence')
out = work / 'out'
receipt = out / 'receipt.json'
proof.write_text('## Proof\nCheck it\n')

def run(category=None, case='', extra=(), out=out, log=log):
    log.write_text('')
    head = git('rev-parse', 'HEAD')
    p = sp.run(['bash', tool, '--base', base[:12], '--head', head[:12], '--title-file', title,
                '--proof-dir', work, '--out', out, *extra], capture_output=True, text=True,
               env=dict(os.environ, CASE=case, CALL_LOG=str(log)))
    assert p.returncode == (0 if not category else 1), (category, case, p)
    receipt = out / 'receipt.json'
    data = json.loads(receipt.read_bytes())
    assert data.get('category') == category and data['elapsed_ms'] >= 0, (case, data)
    if not category:
        assert set(data['tools']) == {'secret-scan.mjs', 'record.sh', 'verify.py', 'required.sh'}
        assert all(len(value) == 40 for value in data['tools'].values())
    if category: assert 0 <= data['first_failure_ms'] <= data['elapsed_ms']
    assert data['rehearsal'] and (data['base'], data['merge_base'], data['head']) == (base, merge, head)
    assert data['status'] == ('failed' if category else 'passed')
    assert 'himmel:evidence-' not in receipt.read_text()
    if category:
        assert category in p.stderr, p
    assert '--no-sandbox' not in log.read_text() and '--test-gh' not in log.read_text()
    print('ok', case or category or 'pass', flush=True)
    return data['tickets'].get(key, {})

def calls(log=log):
    return [json.loads(row) for row in log.read_text().splitlines()]

Path('docs').mkdir()
Path('docs/note').touch()
commit()
assert run()['decision'] == 'not-required' and not calls()
git('mv', 'feature.sh', 'docs/feature.sh')
commit()
run('missing-evidence')
assert not calls()
proof.write_text('## Proof\nEvidence: none (class: host-tool; paths: feature.sh) — needs host service\n')
assert run()['decision'] == 'not-required' and not calls()
proof.unlink()
run('policy')
proof.write_text('## Proof\nEvidence: before-after\n')
policy = Path('scripts/evidence/required.sh')
original = policy.read_bytes()
policy.write_text('echo unknown')
run('policy')
policy.write_bytes(original)
git('mv', 'docs/feature.sh', 'feature.sh')
feature.write_text('new')
driver = Path('scripts/evidence/drivers/himmel/42.sh')
driver.parent.mkdir(parents=True)
clean = '# evidence: feature\n# not-shown: production\n# verify: fix\n'
mutation = '# mutate: feature.sh:1\n'
dirty = clean + mutation + 'cat /.' + 'env\n'
for contents, rc in ((clean, 0), (dirty, 1)):
    driver.write_text(contents)
    assert sp.run(['bash', tool, '--scan-only', driver]).returncode == rc
commit()
run('static')
assert not calls()
verifier = Path('scripts/evidence/verify.py')
source = verifier.read_text()
assert "'--driver', '--', dfile" in source
verifier.write_text(source.replace("'--driver', '--', dfile", "'--', dfile"))
try:
    run('static')
except AssertionError:
    assert calls()
else:
    raise AssertionError('pre-scan sabotage survived')
verifier.write_text(source)
driver.write_text(clean)
commit()
run('control', 'absent')
assert not calls()
driver.write_text(clean + mutation)
head = commit()
ticket = run(extra=['--ticket', key])
assert ticket['driver'] == git('rev-parse', 'HEAD:' + str(driver))
assert ticket['opened_hash'] == hashlib.sha256(b'feature.sh\n').hexdigest()
assert len(calls()) == 4 and len({c[c.index('--out')+1] for c in calls()}) == 4
assert sorted(c[c.index('--out')+1].split('/')[-2] for c in calls()) == ['after1', 'after2', 'before', 'mutant']
for argv in calls():
    label = Path(argv[argv.index('--out')+1]).parent.name
    side = 'after' if label.startswith('after') else label
    expected = 'holds' if side == 'after' else 'fails'
    if label == 'after1': assert ticket['after'] == dict(exit=0, claim='holds')
    if label != 'after1' and side != 'after': assert ticket[side] == dict(exit=1, claim='fails')
    out_path = argv[argv.index('--out')+1]
    assert argv == ['--mode','verify','--ticket',key,'--side',side,'--ref',merge if side == 'before' else head,
                    '--driver-ref',head,'--expect',expected,'--out',out_path] + (
                    ['--base',merge,'--mutate','feature.sh:1'] if side == 'mutant' else [])

# The failure matrix shares a fixed commit. Each verifier locks its own output.
def check_failure(pair):
    case, failure = pair
    folder = work / case.replace('/', '-')
    folder.mkdir()
    trace = folder / 'calls'
    run(failure, case, out=folder / 'out', log=trace)
    if case in ('sandbox', 'mismatch'): assert len(calls(trace)) == 4

failures = [('claim','claim'), ('exit','claim'), ('no-claim','claim'), ('held','control'),
            ('sandbox','tool'), ('empty','claim'), ('raw','secret-output'),
            ('transcript.txt','secret-output'), ('final.txt','secret-output'),
            ('frames/00001.txt','secret-output'), ('mismatch','claim')]
with ThreadPoolExecutor(max_workers=3) as pool:
    list(pool.map(check_failure, failures))
proof.write_text('## Proof\nDifferent check\n')
assert run()['input_hash'] != ticket['input_hash']
driver.write_text(clean + mutation + '# revision\n')
assert commit() != head and run()['driver'] != ticket['driver']
driver.with_name('43.sh').write_bytes(driver.read_bytes())
commit()
other = os.environ['JIRA_PROJECT_KEY'] + '-43'
title.write_text(f'feat: [{key}] [{other}] check both')
shutil.copyfile(proof, work / (other + '.md'))
scans.write_text('')
run()
assert scans.read_text() == '11' and len(calls()) == 8
def no_mutant_case(branch, ttype, header, edit, opened='feature.sh'):
    git('switch', '-qc', branch, base)
    title.write_text(ttype + ': [' + key + '] no mutant needed')
    edit()
    driver.parent.mkdir(parents=True, exist_ok=True)
    driver.write_text('# evidence: demo\n# not-shown: production\n# verify: ' + header + '\n')
    head = commit()
    log.write_text('')
    p = sp.run(['bash', tool, '--base', base, '--head', head, '--title-file', title,
                '--proof-dir', work, '--out', out], capture_output=True, text=True, env=dict(os.environ, CASE='', OPENED=opened))
    data = json.loads(receipt.read_bytes())
    assert p.returncode == 0 and data['status'] == 'passed', (branch, p.stderr, data)
    assert data['tickets'][key]['control'] == 'not-required' and 'mutant' not in data['tickets'][key], data
    assert not any('mutant' in c for c in calls()), calls()
    print('ok', branch, flush=True)

def edit_data():
    Path('conf').mkdir(exist_ok=True)
    Path('conf/data.json').write_text('{}')

no_mutant_case('data-driver', 'chore', 'data', edit_data, 'conf/data.json')
no_mutant_case('deletions-only-refactor', 'refactor', 'refactor', lambda: Path('feature.sh').unlink())
git('switch', '-q', 'topic')
old = receipt.read_bytes()
lock = os.open(out, os.O_DIRECTORY)
fcntl.flock(lock, fcntl.LOCK_EX)
busy = sp.run(['bash', tool, '--base', base, '--head', 'HEAD', '--title-file', title,
               '--proof-dir', work, '--out', out], capture_output=True)
assert busy.returncode and b'busy' in busy.stderr and receipt.read_bytes() == old
os.close(lock)
print('PASS evidence rehearsal')
PY
