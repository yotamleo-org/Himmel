#!/usr/bin/env bash
# Run from the trusted anchor. --scan-only FILE checks saved bytes without Git.
# --base B --head H --title-file FILE [--out DIR] [--proof-dir MIRROR]
# [--ticket KEY] [--diagnose]. A pending control is never a passing receipt.

evidence_policy_library() {
cat <<'PY'
def mirror_dir(anchor):
    return Path(sp.check_output(['bash', '-c', '. "$1" && jira_mirror_dir', 'mirror',
                                 anchor / 'lib/jira-project.sh'], cwd=anchor.parent, text=True).strip()).absolute()


def proof_section(anchor, draft):
    cli = anchor.parent / 'marketplace/plugins/himmel-ops/scripts/ticket-policy-cli.mjs'
    section = json.loads(sp.check_output(['node', cli, '--draft', draft.absolute(), '--sections', 'Proof'],
                                         cwd=anchor.parent, stderr=sp.DEVNULL))['Proof']
    if not isinstance(section, str):
        raise ValueError('policy: unreadable Proof section')
    return section.rstrip('\n') + '\n'


def evidence_decisions(anchor, keys, paths, mirror):
    if not paths or any(not p.strip() or re.search(r'[\x00-\x1f]', p) for p in paths):
        raise ValueError('unknown changed paths')
    decisions = {}
    with tempfile.TemporaryDirectory() as work:
        changed, proof = Path(work) / 'changed', Path(work) / 'proof'
        changed.write_text('\n'.join(paths) + '\n')
        for key in keys:
            draft = mirror / (key + '.md')
            if not draft.is_file():
                raise ValueError(f'policy: restore the ticket mirror for {key}')
            proof.write_text(proof_section(anchor, draft))
            result = sp.run(['bash', anchor / 'evidence/required.sh', 'decide', '--proof', proof,
                             '--changed', changed], cwd=anchor.parent, capture_output=True, check=True)
            answer = result.stdout.decode().rstrip('\n')
            if answer == 'evidence: required':
                decision, reason = 'required', 'opt-out refused' if result.stderr else 'required'
            elif re.fullmatch(r'evidence: not required \((exempt|opt-out): .+\)', answer):
                decision, reason = 'not-required', answer.split('(', 1)[1][:-1]
            else:
                raise ValueError('policy: unknown evidence decision')
            decisions[key] = dict(decision=decision, reason=reason,
                                  input_hash=digest(proof.read_bytes() + b'\0' + changed.read_bytes()))
    return decisions
PY
}

if [ "${BASH_SOURCE[0]}" != "$0" ]; then return 0; fi
set -uo pipefail
umask 077
verify_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 2
if [ "$#" = 2 ] && [ "$1" = --scan-only ]; then
    exec node "$verify_dir/../evidence/secret-scan.mjs" --driver -- "$2"
fi
# shellcheck source=scripts/lib/dev-receipt.sh
. "$verify_dir/../lib/dev-receipt.sh" || exit 2
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$verify_dir/../lib/himmel-tmp.sh" || exit 2
disk=$(himmel_tmp_root) || { echo 'tool: select disk scratch for rehearsal' >&2; exit 2; }
{
dev_receipt_library
evidence_policy_library
cat <<'PY'
import argparse
import re
import subprocess as sp
import sys
import time

anchor = Path(sys.argv[1]).resolve()
disk = Path(sys.argv[2])
parser = argparse.ArgumentParser(prog='verify-pr-evidence.sh', allow_abbrev=False)
parser.add_argument('--base', required=True)
parser.add_argument('--head', required=True)
parser.add_argument('--title-file', required=True, type=Path)
parser.add_argument('--ticket')
parser.add_argument('--proof-dir', type=Path)
parser.add_argument('--out', type=Path)
parser.add_argument('--diagnose', action='store_true')
args = parser.parse_args(sys.argv[3:])
scanner = anchor / 'evidence/secret-scan.mjs'
recorder = anchor / 'evidence/record.sh'
started = time.monotonic()
report = dict(rehearsal=True, status='failed', tickets={})
remedy = {
    'policy': 'check the title, target and ticket Proof mirror',
    'missing-evidence': 'commit the required driver at the proposed head',
    'static': 'fix the driver and repeat --scan-only',
    'tool': 'restore pinned tools, disk scratch, sandbox and opened-file tracing',
    'secret-output': 'remove sensitive output from the demonstration',
    'claim': 'check the final claim and driver exit',
    'control': 'check the negative control and its # mutate: path:line header',
}


def fail(category, detail=''):
    report.setdefault('category', category)
    report.setdefault('first_failure_ms', elapsed())
    print(f'{category} {detail}: {remedy[category]}', file=sys.stderr)
    raise SystemExit(1)


def elapsed():
    return round((time.monotonic() - started) * 1000)


def git(*argv):
    return sp.check_output(['git', *argv], cwd=anchor.parent, stderr=sp.DEVNULL).decode().rstrip('\n')


def scan(files, driver=False):
    result = sp.run(['node', scanner, *(['--driver'] if driver else []), '--', *files], capture_output=True)
    if result.returncode == 1:
        hit = re.match(rb'([a-z0-9-]+) .*?:(\d+)\n', result.stdout)
        detail = f'{hit[1].decode()} line {hit[2].decode()}' if hit else ''
        fail('static' if driver else 'secret-output', detail)
    if result.returncode:
        fail('tool', 'scanner-error')


def record(key, ticket, work, side, mutation=None):
    diagnostic = side == 'diag'
    label = 'after' if diagnostic else side
    ref = report['base'] if side == 'before' else report['head']
    expect = 'holds' if side == 'after' else 'fails'
    out = work / side
    out.mkdir(mode=0o700)
    cmd = ['bash', recorder, '--mode', 'verify', '--ticket', key, '--side', label, '--ref', ref,
           '--driver-ref', report['head'], '--expect', expect, '--out', out]
    if mutation:
        cmd += ['--base', report['merge_base'], '--mutate', mutation]
    result = sp.run(cmd, cwd=anchor.parent, capture_output=True,
                    env=dict(os.environ, EVIDENCE_RUN_DIR=str(work), EVIDENCE_TIMEOUT='300'))
    mismatch = 'control' if side == 'mutant' else 'claim'
    if result.returncode:
        refusal = re.search(rb'^EVIDENCE-REFUSED ([a-z0-9-]+)', result.stderr, re.M)
        code = refusal[1].decode() if refusal else 'recorder-error'
        ticket[side] = dict(refusal=code, recorder_exit=result.returncode)
        if side == 'after' and code == 'claim-mismatch' and args.diagnose:
            report.update(category='claim', first_failure_ms=elapsed())
            print('claim after claim-mismatch: running diagnostic', file=sys.stderr)
            record(key, ticket, work, 'diag')
        if code == 'secret-in-raw-output':
            fail('secret-output', side)
        if code in ('mutate-invalid', 'header-invalid'):
            fail('control', side)
        if code in ('claim-mismatch', 'no-claim', 'exit-mismatch'):
            fail(mismatch, f'{side} {code}')
        fail('tool', f'{side} {code}')
    data = json.loads((out / 'side.json').read_bytes())
    if (data['mode'] != 'verify' or data['sandbox'] != 'bwrap' or data['test'] is not False
            or data['side'] != label or data['ref'] != ref or data['driver_blob'] != ticket['driver']):
        fail('tool', side)
    frames = sorted((out / 'frames').glob('*.txt'))
    if not frames:
        fail('tool', 'missing frames')
    scan([out / 'transcript.txt', out / 'final.txt', *frames])
    claim = data['claim']
    if (type(data['exit']) is not int or data['exit'] != int(expect == 'fails')
            or not (claim == expect or (expect == 'fails' and re.fullmatch(r'fails: .+', claim)))):
        fail(mismatch, side)
    ticket[side] = dict(exit=data['exit'], claim=expect)
    if side == 'after':
        opened = (out / 'opened.txt').read_bytes()
        if not opened.strip() or digest(opened) != data['opened_sha256']:
            fail('tool', 'empty or inconsistent opened trace')
        ticket['opened_hash'] = digest(opened)
    if diagnostic:
        # Keep only scanned diagnostic text in private storage. Never echo guest bytes.
        with tempfile.NamedTemporaryFile(dir=output, prefix='diagnostic-', delete=False) as f:
            f.write((out / 'transcript.txt').read_bytes())
            print('diagnostic transcript', f.name, file=sys.stderr)


def rehearse(scratch):
    try:
        base, head = [git('rev-parse', '--verify', '--end-of-options', ref + '^{commit}')
                      for ref in (args.base, args.head)]
        merge = git('merge-base', '--all', base, head)
        if not all(re.fullmatch('[a-f0-9]{40}', ref) for ref in (base, merge, head)):
            fail('policy')
        report.update(repo=git('rev-parse', '--path-format=absolute', '--git-common-dir'),
                      base=base, head=head, merge_base=merge)
        paths = git('diff', '--name-only', '--no-renames', '-z', merge, head).split('\0')[:-1]
        keys = sorted(set(re.findall(r'\b[A-Z][A-Z0-9]+-[1-9][0-9]*\b', args.title_file.read_text())))
        if not keys or (args.ticket and keys != [args.ticket]):
            fail('policy')
        tickets = evidence_decisions(anchor, keys, paths, args.proof_dir or mirror_dir(anchor))
        report['tickets'] = tickets
    except (OSError, ValueError, TypeError, KeyError, sp.SubprocessError):
        fail('policy')
    report['tools'] = {p.name: git('hash-object', '--no-filters', '--', p)
                       for p in (scanner, recorder, anchor / 'evidence/required.sh')}
    drivers = {}
    for key, ticket in tickets.items():
        if ticket['decision'] != 'required':
            continue
        project, number = key.lower().split('-')
        path = f'scripts/evidence/drivers/{project}/{number}.sh'
        entry = git('ls-tree', head, '--', path)
        if not entry.startswith(('100644 blob ', '100755 blob ')):
            fail('missing-evidence', key)
        blob = ticket['driver'] = entry.split()[2]
        if blob in drivers:
            continue
        driver = scratch / blob
        driver.write_bytes(sp.check_output(['git', 'cat-file', 'blob', blob], cwd=anchor.parent))
        scan([driver], True)
        headers = re.findall(r'^# mutate:([^\n]*)', driver.read_text(), re.M)
        if headers and (len(headers) != 1 or not re.fullmatch(r'.+:[1-9][0-9]*', headers[0].strip())):
            fail('control', key)
        drivers[blob] = headers[0].strip() if headers else None

    for key, ticket in tickets.items():
        if ticket['decision'] != 'required':
            continue
        work = scratch / key
        work.mkdir(mode=0o700)
        record(key, ticket, work, 'before')
        record(key, ticket, work, 'after')
        mutation = drivers[ticket['driver']]
        if mutation:
            record(key, ticket, work, 'mutant', mutation)
            ticket['control'] = 'passed'
        else:
            ticket['control'] = 'absent'
    if any(t.get('control') == 'absent' for t in tickets.values()):
        report['status'] = 'pending'
        fail('control', 'absent')


try:
    disk.mkdir(mode=0o700, parents=True, exist_ok=True)
    output = args.out or Path(tempfile.mkdtemp(dir=disk, prefix='rehearsal-'))
    output.mkdir(mode=0o700, exist_ok=True)
    private(output, True)
    lock = os.open(output, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit('tool: rehearsal output is busy, choose another directory')
    path = output / 'receipt.json'
    path.unlink(missing_ok=True)
    try:
        with tempfile.TemporaryDirectory(dir=disk, prefix='sides-') as scratch:
            rehearse(Path(scratch))
        report['status'] = 'passed'
    except (OSError, ValueError, TypeError, KeyError, sp.SubprocessError):
        fail('tool')
    finally:
        report['elapsed_ms'] = elapsed()
        with tempfile.NamedTemporaryFile(dir=output, delete=False) as f:
            f.write(encode(report) + b'\n')
        os.replace(f.name, path)
        print('rehearsal', report['status'], path)
except (OSError, ValueError):
    sys.exit('tool: check private disk scratch and output permissions')
PY
} | python3 -I - "$verify_dir/.." "$disk" "$@"
