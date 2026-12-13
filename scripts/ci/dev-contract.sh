#!/usr/bin/env bash
# Run from a clean outgoing checkout, invoking this file by trusted anchor path.
# --base origin/main --head <sha> --title-file FILE --body-file FILE
# [--ticket-file MIRROR] [--verify]. Fetch the target ref before running.
set -uo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd -P) || exit 2
# shellcheck source=scripts/lib/dev-receipt.sh
. "$here/../lib/dev-receipt.sh" || exit 2
{
dev_receipt_library
cat <<'PY'
import argparse
import re
import shutil
import signal
import subprocess as sp
import sys

anchor = Path(sys.argv[1]).resolve()
parser = argparse.ArgumentParser(prog='dev-contract.sh', allow_abbrev=False)
parser.add_argument('--base', required=True)
parser.add_argument('--head', required=True)
parser.add_argument('--title-file', required=True, type=Path)
parser.add_argument('--body-file', required=True, type=Path)
parser.add_argument('--ticket-file', type=Path)
parser.add_argument('--verify', action='store_true')
args = parser.parse_args(sys.argv[2:])
closure = 'cr/test-cr-guarded-closure.sh'
portability = 'hooks/run-hook-with-bash.test.mjs'
billing = 'ci/test-billed-optin.sh'
evidence = 'ci/verify-pr-evidence.sh'
registration = 'verify/t3-registration.mjs'
trees = ('scripts/telegram/', 'scripts/himmelctl/', 'scripts/hooks/',
         'scripts/lanes/', 'marketplace/plugins/')
ranges = ['ci/check-host-file-read-sinks.sh', 'ci/check-test-ratchet.sh',
          'lint/check-no-tmp-literal.sh']
metadata = 'ci/check-pr-body-local.sh'
remainder = 'lib/pr_remainder.py'


def git(*argv, cwd=None):
    return sp.check_output(['git', *argv], cwd=cwd).decode().rstrip('\n')


def select(paths, ticket):
    # The anchor decides exemptions. Only D2 may accept a runtime opt-out
    # after checking the actual ticket mirror for every key.
    with tempfile.TemporaryDirectory() as work:
        changed = Path(work) / 'changed'
        changed.write_text('\n'.join(paths) + '\n')
        proof = Path(work) / 'proof'
        proof.write_bytes(ticket)
        decision = sp.check_output(['bash', anchor / 'evidence/required.sh', 'decide',
                                    '--proof', proof, '--changed', changed], timeout=30)

    policy = (anchor / 'cr/pr-check-context.sh').read_text()
    guarded = re.search(r'^cr_guarded="([^"]+)"$', policy, re.M)
    if not guarded:
        raise ValueError('unknown guarded scope, restore anchor policy')
    guards = guarded[1].split() + ['.agents/skills/pr-check/SKILL.md', '.claude/commands/pr-check.md']
    suites = set()
    if decision == b'evidence: required\n' or decision.startswith(b'evidence: not required (opt-out:'):
        suites.add(evidence)
    elif not decision.startswith(b'evidence: not required (exempt:'):
        raise ValueError('unknown evidence scope, check anchor policy')
    for path in paths:
        if any(path == g or path.startswith(g + '/') for g in guards):
            suites.add(closure)
        if path.startswith(trees):
            suites.add(portability)
        if path.endswith(('.sh', '.js', '.mjs', '.ts', '.py')):
            suites.add(billing)
        if re.search(r'(^|/)(package(-lock)?\.json|bun\.lockb?|requirements.*\.txt|Dockerfile|'
                     r'dependabot\.yml|bunfig\.toml|\.npmrc|uv\.toml)$|^\.github/|'
                     r'^scripts/(ci/.*(manifest-coverage|install-locks|lockfile)|machine-setup/installer-pins)', path):
            suites.update(['ci/test-check-manifest-coverage.sh', 'ci/test-check-ci-install-locks.sh'])
        if path.startswith(('scripts/evidence/', 'scripts/ci/verify-pr-evidence.')):
            suites.add(evidence)
        if path.startswith(('scripts/t3/provider-instances', 'scripts/codex/codex-profiles',
                            'scripts/verify/t3-registration', 'scripts/lanes/lanes.json')):
            suites.add(registration)
    return sorted(suites), decision == b'evidence: required\n'


def validate_checkout():
    if Path(git('rev-parse', '--show-toplevel')) != Path.cwd() or anchor.is_relative_to(Path.cwd()):
        raise ValueError('run at outgoing repo root using an external trusted anchor')
    head = git('rev-parse', 'HEAD')
    if args.head != head:
        raise ValueError('supply the full checked-out HEAD')
    return head


def snapshot():
    head = validate_checkout()
    if git('status', '--porcelain', '--untracked-files=all'):
        raise ValueError('commit or remove local changes for a clean outgoing head')
    branch = git('symbolic-ref', 'HEAD')
    ref = git('rev-parse', '--symbolic-full-name', '--verify', '--end-of-options', args.base)
    if not ref.startswith(('refs/remotes/', 'refs/heads/')):
        raise ValueError('unknown target, fetch and supply a branch ref')
    base = git('rev-parse', '--verify', ref + '^{commit}')
    merge = git('merge-base', '--all', base, head)
    paths = git('diff', '--name-only', '--no-renames', '-z', merge, head).split('\0')[:-1]
    if not paths or '\n' in merge or any(re.search(r'[\x00-\x1f]', p) for p in paths):
        raise ValueError('empty or unknown scope, check the target and changed paths')
    files = {'title': args.title_file, 'body': args.body_file}
    if args.ticket_file:
        files['ticket'] = args.ticket_file
    content = {k: p.read_bytes() for k, p in files.items()}
    slow, needs_proof = select(paths, content.get('ticket', b''))
    required = [metadata, remainder, *ranges, *slow]
    tools = required + ['ci/dev-contract.sh', 'lib/dev-receipt.sh', 'lib/pr_user_summary.py',
                        'lib/check-pr-title.sh', 'lib/ticket-id-internal.sh', 'hooks/check-commit-msg.sh',
                        'lib/review-default-base.sh', 'lib/attest-trailers.sh', 'lib/load-dotenv.sh',
                        'lib/project-mode.sh']
    policy = ['lint/no-tmp-literal-allow.tsv', 'cr/pr-check-context.sh']
    policy.append('evidence/required.sh')
    if portability in slow:
        tools.extend(str(p.relative_to(anchor)) for folder in ('hooks', 'lib')
                     for p in (anchor / folder).rglob('*') if p.suffix in ('.js', '.mjs', '.cjs') and p.is_file())
    for name in slow:
        if name.startswith('ci/test-check-'):
            tools.append(name.replace('test-', ''))
            tools.extend(str(p.relative_to(anchor)) for p in (anchor / 'ci' / (Path(name).stem + '-fixtures')).glob('*'))
    keys = sorted(set(re.findall(r'\b[A-Z][A-Z0-9]+-[1-9]\d*\b', content['title'].decode())))
    if not keys:
        raise ValueError('include a ticket key in the PR title')
    drivers = {p: git('rev-parse', head + ':' + p) for p in
               git('ls-tree', '-r', '--name-only', head, '--', 'scripts/evidence/drivers').splitlines()
               if Path(p).stem in {key.split('-')[1] for key in keys}}
    inputs = dict(repo=git('rev-parse', '--path-format=absolute', '--git-common-dir'),
                  destination=digest(git('remote', '-v').encode()), branch=branch, ref=ref,
                  B=base, M=merge, H=head, tree=git('rev-parse', 'HEAD^{tree}'),
                  metadata={k: digest(v) for k, v in content.items()}, keys=keys, drivers=drivers,
                  proof=digest(content.get('ticket', b'') + b'\0' + content['body']),
                  tools={s: digest((anchor / s).read_bytes()) if (anchor / s).is_file() else None for s in tools},
                  policy={s: digest((anchor / s).read_bytes()) for s in policy},
                  triggers=slow, required=required, needs_proof=needs_proof)
    return inputs, content


def run(name, argv, seconds, cwd, stdin=b''):
    proc = sp.Popen(argv, cwd=cwd, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.STDOUT,
                    start_new_session=True)
    try:
        out = proc.communicate(stdin, timeout=seconds)[0]
    except (TimeoutError, sp.TimeoutExpired):
        os.killpg(proc.pid, signal.SIGKILL)
        proc.wait()
        raise ValueError(f'{name} timeout, rerun the mandatory check')
    if name == portability:
        rows = out.splitlines()
        ignored = rb'^ok [0-9]+ - .* # SKIP test name does not match pattern$'
        filtered = [line for line in rows if re.fullmatch(ignored, line)]
        summary = re.search(rb'^# skipped (\d+)$', out, re.M)
        if summary and int(summary[1]) != len(filtered):
            raise ValueError('skipped Bash portability case, rerun the mandatory test')
        out = b'\n'.join(line for line in rows if not line.startswith(b'# skipped ') and line not in filtered)
        if re.search(rb'(?im)^\s*(?:not )?ok .*#\s*(?:skip|todo)\b', out):
            raise ValueError('skipped Bash portability case, rerun the mandatory test')
    if proc.returncode or re.search(rb'(?im)^\s*(?:\[?(?:skip(?:ped)?|deferred|pending|timeout|timed out)\b|# (?:skipped|todo) [1-9])', out):
        print(out.decode(errors='replace')[-3000:], file=sys.stderr)
        raise ValueError(f'{name} failed (exit {proc.returncode}), fix and rerun')
    if name == portability and not re.search(rb'^ok [0-9]+ - no covered call site spawns[^#\n]*$', out, re.M):
        raise ValueError('missing Bash portability result, check the anchor test name')
    if name == closure and not re.search(rb'test-cr-guarded-closure: [1-9]\d* passed, fail=0', out):
        raise ValueError('missing closure result, rerun the guarded closure test')
    if name == billing and b'test-billed-optin: all passed' not in out:
        raise ValueError('missing billing result, rerun the billed opt-in test')
    if name.startswith('ci/test-check-') and not re.search(rb'^(ALL PASS|all cases passed)$', out, re.M):
        raise ValueError(f'missing result for {name}, rerun the dependency fixtures')
    return out, dict(exit=proc.returncode, status='passed', output=digest(out))


def checks(inputs, content, tmp):
    head = inputs['H']
    view = tmp / 'view'
    # check-pr-body-local resolves origin/HEAD. Give it a private ref namespace.
    git('clone', '-q', '--shared', '--no-checkout', '.', str(view))
    git('update-ref', '--no-deref', 'HEAD', head, cwd=view)
    git('update-ref', 'refs/remotes/origin/contract', inputs['B'], cwd=view)
    git('symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/contract', cwd=view)
    for key, data in content.items():
        (tmp / key).write_bytes(data)
    completed = {}
    missing = [s for s, value in inputs['tools'].items() if value is None]
    for name in inputs['required']:
        cmd = ['bash', anchor / name]
        cwd, stdin = view, b''
        slow = name in inputs['triggers']
        if name == metadata:
            cmd += [tmp / 'title', tmp / 'body']
            if 'ticket' in content:
                cmd += ['--ticket-file', tmp / 'ticket']
        elif name == remainder:
            cmd = ['python3', '-I', anchor / name, '--full-units', ','.join(inputs['keys'])]
            stdin = content['body']
        elif name in ranges:
            cmd += ['--range', inputs['M']]
        else:
            signal.alarm(0)
            if missing:
                raise ValueError('pending mandatory checks: ' + ', '.join(missing) + ' — install in trusted anchor')
            print('slow mandatory:', name, flush=True)
            cmd, cwd = suite(name, inputs, tmp, view)
        seconds = {registration: 120, evidence: 1200}.get(name, 300) if slow else 30
        out, row = run(name, cmd, seconds, cwd, stdin)
        if name == remainder:
            answer = json.loads(out)['answer']
            if answer['kind'] not in ('none', 'handed-off', 'owed') or answer['chief_invalid']:
                raise ValueError('unresolved remainder, complete it or defer to a different ticket')
        if name in (registration, evidence):
            row['producer'] = producer(name, inputs, tmp)
        completed[name] = dict(row, head=head)
        print('completed', name, head, flush=True)
    return completed


def suite(name, inputs, tmp, view):
    # D2 and T1 receive fixed arguments and a fresh output directory. Neither
    # caller-provided records nor a pre-existing branch manifest are accepted.
    if name in (registration, evidence):
        repo = tmp / 'outgoing'
        if not repo.exists():
            git('clone', '--shared', '--no-checkout', '-q', '.', str(repo))
            git('checkout', '-q', '--detach', inputs['H'], cwd=repo)
        output = tmp / Path(name).stem
        output.mkdir()
        (output / 'home').mkdir()
        if not shutil.which('bwrap'):
            raise ValueError('pending rehearsal, install bubblewrap and enable Linux namespaces')
        sandbox = ['bwrap', '--die-with-parent', '--unshare-all', '--new-session', '--clearenv',
                   '--setenv', 'PATH', '/tools:/usr/bin:/bin', '--setenv', 'HOME', '/out/home',
                   '--setenv', 'TMPDIR', '/out',
                   '--proc', '/proc', '--dev', '/dev']
        for system in ('/usr', '/bin', '/lib', '/lib64', '/etc/ld.so.cache'):
            if Path(system).exists():
                sandbox += ['--ro-bind', system, system]
        node = shutil.which('node')
        if not node:
            raise ValueError('pending rehearsal, install Node on PATH')
        sandbox += ['--ro-bind', Path(node).resolve(), '/tools/node',
                    '--ro-bind', anchor, '/anchor/scripts', '--ro-bind', repo, '/repo',
                    '--chdir', '/repo', '--bind', output, '/out']
        for line in git('count-objects', '-v', cwd=repo).splitlines():
            if line.startswith('alternate: '):
                objects = line[len('alternate: '):]
                if not Path(objects).is_absolute():
                    raise ValueError('unknown alternate object path, check Git storage')
                sandbox += ['--ro-bind', objects, objects]
        tool = '/anchor/scripts/' + name
        if name == registration:
            cmd = ['node', tool, '--required']
        else:
            for field in ('title', 'body'):
                sandbox += ['--ro-bind', tmp / field, '/' + field,
                            '--setenv', 'DEV_CONTRACT_' + field.upper() + '_FILE', '/' + field]
            cmd = ['bash', tool, '--base', inputs['B']]
        return [*sandbox, '--', *cmd, '--head', inputs['H'], '--out', '/out'], tmp
    if not (tmp / 'checked-out').exists():
        git('reset', '--hard', inputs['H'], cwd=view)
        for path in view.rglob('*'):
            if path.is_symlink():
                path.unlink()
        (tmp / 'checked-out').touch()
    if name == portability:
        # The Node suite imports executable helpers beside itself. Keep those
        # trusted and present H's JS/TS as data under a covered scan directory.
        scan = tmp / 'scan/scripts'
        for folder in ('hooks', 'lib'):
            shutil.copytree(anchor / folder, scan / folder, symlinks=True)
        for path in git('ls-files', '-z', '--', *trees, cwd=view).split('\0'):
            if not re.search(r'\.[cm]?[jt]s$', path) or not (view / path).is_file():
                continue
            dst = scan / 'telegram' / path
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(view / path, dst)
        return ['node', '--test-reporter=tap', '--test-name-pattern=^no covered call site spawns', scan / name], scan
    target = view / 'scripts' / name
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(anchor / name, target)
    if name.startswith('ci/test-check-'):
        lint = name.replace('test-', '')
        shutil.copyfile(anchor / lint, view / 'scripts' / lint)
        fixtures = target.with_name(target.stem + '-fixtures')
        if fixtures.exists():
            shutil.rmtree(fixtures)
        shutil.copytree(anchor / 'ci' / fixtures.name, fixtures)
    return ['bash', target], view


def producer(name, inputs, tmp):
    # receipt.json v1: both include head/status. T1 reports IDs and negative
    # restart. D2 binds each ticket decision and recorder claims to this range.
    path = tmp / Path(name).stem / 'receipt.json'
    if (path.parent.is_symlink() or path.is_symlink() or not path.is_file()
            or path.stat().st_nlink != 1 or path.stat().st_size > 65536):
        raise ValueError(f'pending {name}, emit a bounded receipt.json')
    data = json.loads(path.read_bytes())
    valid = data['head'] == inputs['H'] and data['status'] == 'passed'
    if name == registration:
        valid &= (data['negative_restart'] is True and sorted(data['ids']) == ['codex_creative', 'codex_design']
                  and all(re.fullmatch('[a-f0-9]{64}', data[k]) for k in ('build_hash', 'settings_hash')))
    else:
        valid &= (data['rehearsal'] is True and data['base'] == inputs['B'] and
                  data['merge_base'] == inputs['M'] and sorted(data['tickets']) == inputs['keys'])
        for key, ticket in data['tickets'].items():
            valid &= bool(re.fullmatch('[a-f0-9]{64}', ticket['input_hash']))
            if ticket['decision'] == 'not-required':
                valid &= not inputs['needs_proof'] and len(inputs['keys']) == 1
            else:
                project, number = key.lower().split('-')
                driver = f'scripts/evidence/drivers/{project}/{number}.sh'
                valid &= (ticket['decision'] == 'required' and driver in inputs['drivers']
                          and ticket['driver'] == inputs['drivers'][driver]
                          and ticket['before'] == {'exit': 1, 'claim': 'fails'}
                          and ticket['after'] == {'exit': 0, 'claim': 'holds'}
                          and ticket['mutant'] == {'exit': 1, 'claim': 'fails'}
                          and bool(re.fullmatch('[a-f0-9]{64}', ticket['opened_hash'])))
    if not valid:
        raise ValueError(f'invalid {name} proof, rerun the producer')
    return data


def main():
    def timeout(*_):
        raise TimeoutError('fast checks exceeded 30s, rerun the contract')

    signal.signal(signal.SIGALRM, timeout)
    signal.alarm(30)
    validate_checkout()
    receipt = Receipt(Path(git('rev-parse', '--absolute-git-dir')), not args.verify)
    inputs, content = snapshot()
    print('required:', *inputs['required'], flush=True)
    if any(value is None for name, value in inputs['tools'].items() if name not in inputs['triggers']):
        raise ValueError('pending mandatory checks: ' + ', '.join(s for s, value in inputs['tools'].items() if value is None))
    if args.verify and any(v is None for v in inputs['tools'].values()):
        raise ValueError('pending mandatory tools, restore trusted anchor')
    if not args.verify:
        with tempfile.TemporaryDirectory() as work:
            completed = checks(inputs, content, Path(work))
        if inputs['triggers']:
            signal.alarm(30)
        if snapshot()[0] != inputs:
            raise ValueError('inputs changed during checks, rerun')
        receipt.issue(inputs, completed)
    receipt.verify(inputs)
    print('verified', receipt.path)


try:
    main()
except (OSError, ValueError, TypeError, KeyError, sp.SubprocessError) as err:
    sys.exit(f'dev-contract: {err} — check scope and inputs, then rerun')
PY
} | python3 -I - "$here/.." "$@"
