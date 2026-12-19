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
verifier = anchor / 'evidence/verify.py'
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


def verify_all(scratch, keys, names, proof_dir):
    runs = scratch / 'runs'
    runs.mkdir(mode=0o700)
    detail = scratch / 'verify.json'
    cmd = ['python3', '-I', verifier, '--head', report['head'], '--base', report['merge_base'], '--keys', ' '.join(keys),
           '--title-file', args.title_file, '--names', names, '--profile', 'rehearsal', '--anchor', anchor.parent,
           '--proof-dir', proof_dir, '--report', detail]
    result = sp.run(cmd, cwd=anchor.parent, capture_output=True, env=dict(os.environ, EVIDENCE_RUN_DIR=str(runs)))
    sys.stderr.buffer.write(result.stderr)
    if result.returncode not in (0, 1, 3, 4) or not detail.is_file():
        fail('tool', 'verify.py')
    return json.loads(detail.read_bytes())


def fold(key, ticket, entry):
    verdict = entry['verdict']
    reason = '; '.join(entry.get('reasons') or [])
    sides = entry.get('sides') or {}
    ticket['driver'] = entry.get('driver')
    for name, label in (('before', 'before'), ('after1', 'after'), ('mutant', 'mutant')):
        side = sides.get(name)
        if side and side.get('exit') is not None:
            ticket[label] = dict(exit=side['exit'], claim=side['expect'])
    if verdict == 'skip':
        fail('tool', f'{key} no-sandbox')
    if verdict != 'pass':
        category = entry.get('category') or 'tool'
        if verdict == 'unread':
            category = 'tool'
        fail(category if category in remedy else 'tool', f'{key} {reason}')
    ticket['opened_hash'] = entry.get('opened_hash')
    ticket['control'] = 'passed' if 'mutant' in sides else 'absent'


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
        proof_dir = args.proof_dir or mirror_dir(anchor)
        tickets = evidence_decisions(anchor, keys, paths, proof_dir)
        report['tickets'] = tickets
        names = scratch / 'names'
        names.write_bytes(sp.check_output(['git', 'diff', '--name-status', '-M', '-z', merge, head], cwd=anchor.parent))
    except (OSError, ValueError, TypeError, KeyError, sp.SubprocessError):
        fail('policy')
    report['tools'] = {p.name: git('hash-object', '--no-filters', '--', p)
                       for p in (scanner, recorder, verifier, anchor / 'evidence/required.sh')}
    if args.diagnose:
        print('rehearsal: --diagnose is retired, run record.sh by hand against the failing side', file=sys.stderr)
    if not any(t['decision'] == 'required' for t in tickets.values()):
        return
    entries = verify_all(scratch, keys, names, proof_dir)
    for key, ticket in tickets.items():
        if ticket['decision'] == 'required':
            fold(key, ticket, entries[key])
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
