#!/usr/bin/env python3
"""real-use.py - a review round and a judge start only when the change's packet names a real use of
the feature at this head and a run line for every test file the change adds or alters. It judges
presence only: the sections are there, the log exists, the head is named.

  real-use.py --head <40 hex> [--packet <file>] [--branch <name>]     run inside the reviewed repo

The packet is review-packet.md in the root of the worktree that has the branch, or --packet.
Exit: 0 go on; 1 refused; 2 usage.
"""
import argparse
import os
import re
import subprocess
import sys

PACKET = 'review-packet.md'
MARKER = 'scripts/cr/real-use.py'
TEST_FILE = re.compile(r'(^test-.*\.(sh|py|js|mjs|cjs)$)|(^test_.*\.(py|sh)$)|(_test\.go$)|(\.test\.(ts|tsx|js|mjs|cjs)$)')
HEADER = re.compile(r'^\s*(#+\s*)?(test runs|real use)\b\s*(:)?\s*(.*)$', re.I)
FIELD = re.compile(r'^\s*(?:[-*]\s*)?(machine|command|log|run|head|effect)\s*:\s*(.*)$', re.I)
NONE = re.compile(r'^\s*(?:[-*]\s*)?none\s*,\s*because\s+\w', re.I)
FORM = """Write %s:
    ## test runs
    - <test file> <green|red> <log sum>           (or: none, because <reason>)
    ## real use
    machine: a rented or separate test machine
    command: <what a person or the system starts>
    log: <path of a log that contains the head>   (or run: <run id>, with head: <12+ hex>)
    effect: <one sentence>
    (or: real use: none, because <reason>)
A run that shows only test suites is not a real use: start the feature itself."""


GIT_REDIRECTS = ('GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE', 'GIT_OBJECT_DIRECTORY',
                 'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_PREFIX', 'GIT_IMPLICIT_WORK_TREE', 'GIT_GRAFT_FILE',
                 'GIT_REPLACE_REF_BASE', 'GIT_SHALLOW_FILE', 'GIT_CONFIG', 'GIT_CONFIG_PARAMETERS',
                 'GIT_CONFIG_COUNT')


def git(*args):
    env = {k: v for k, v in os.environ.items() if k not in GIT_REDIRECTS}
    r = subprocess.run(['git', '-c', 'core.quotePath=false'] + list(args), stdin=subprocess.DEVNULL,
                       stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, errors='replace',
                       timeout=60, env=env)
    return r.returncode, r.stdout.strip('\n')


def note(text):
    print('real-use: ' + text, file=sys.stderr)


def has_rule(commit):
    return git('cat-file', '-e', '%s:%s' % (commit, MARKER))[0] == 0


def merge_base(head):
    for ref in ('refs/remotes/origin/HEAD', 'refs/remotes/origin/main', 'refs/heads/main'):
        rc, out = git('merge-base', ref, head)
        if rc == 0:
            return out
    return None


def packet_path(head, branch):
    rc, out = git('worktree', 'list', '--porcelain')
    trees = []
    for block in out.split('\n\n') if rc == 0 else []:
        trees.append(dict(line.partition(' ')[::2] for line in block.split('\n')))
    for match in (lambda t: branch and t.get('branch') == 'refs/heads/' + branch, lambda t: t.get('HEAD') == head):
        for tree in trees:
            if match(tree):
                return os.path.join(tree['worktree'], PACKET)
    return os.path.join(git('rev-parse', '--show-toplevel')[1], PACKET)


def sections(text):
    found, current = {}, None
    for line in text.splitlines():
        m = HEADER.match(line)
        if m and (m.group(1) or m.group(3)):
            current = found.setdefault(m.group(2).lower(), [])
            current.append(m.group(4))
        elif line.startswith('#'):
            current = None
        elif current is not None:
            current.append(line)
    return found


def names_head(text, head):
    return any(head.startswith(h) for h in re.findall(r'[0-9a-f]{12,40}', text.lower()))


def real_use_faults(lines, head, folder):
    if lines is None:
        return ['there is no "real use" section']
    if any(NONE.match(line) for line in lines):
        return []
    fields = {}
    for line in lines:
        m = FIELD.match(line)
        if m and m.group(2).strip('` '):
            fields[m.group(1).lower()] = m.group(2).strip('` ')
    faults = ['real use: no "%s:"' % k for k in ('machine', 'command', 'effect') if k not in fields]
    run = fields.get('run', '')
    log = fields.get('log') or (run if '/' in run and '://' not in run else '')
    if log:
        path = os.path.join(folder, os.path.expanduser(log))
        try:
            with open(path, encoding='utf-8', errors='replace') as f:
                body = f.read()
        except OSError:
            body = ''
        if not body:
            faults.append('real use: the log %s is missing or empty' % log)
        elif not names_head(body, head):
            faults.append('real use: the log %s does not name the head %s' % (log, head[:12]))
    elif not run:
        faults.append('real use: no "log:" or "run:"')
    elif not names_head(fields.get('head', ''), head):
        faults.append('real use: a run id has no file to read, so "head:" must name %s' % head[:12])
    return faults


def test_run_faults(lines, tests):
    if not tests or any(NONE.match(line) for line in lines or []):
        return []
    faults = []
    bases = [os.path.basename(t) for t in tests]
    for test in tests:
        base = os.path.basename(test)
        want = r'(?<![\w./-])(?:\./)?%s' % re.escape(test) if bases.count(base) > 1 \
            else r'(?<![\w.-])%s' % re.escape(base)
        name = re.compile(want + r'(?![\w-])')
        if not any(name.search(line) and re.search(r'\b(green|red)\b', line, re.I)
                   and re.search(r'\b[0-9a-f]{8,64}\b', line) for line in lines or []):
            faults.append('test runs: no line with colour and log sum for %s' % test)
    return faults


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--head', required=True)
    ap.add_argument('--packet')
    ap.add_argument('--branch')
    a = ap.parse_args()
    head = a.head.lower()
    if not re.fullmatch(r'[0-9a-f]{40}', head):
        ap.error('--head is 40 hex')
    if git('cat-file', '-e', head + '^{commit}')[0] != 0:
        note('REFUSED: head %s is not in this checkout (git fetch origin), so no real use can be checked' % head[:12])
        return 1
    if not has_rule(head):
        return 0
    base = merge_base(head)
    if base is None:
        note('REFUSED at %s: no main branch to compare with (git fetch origin)' % head[:12])
        return 1
    rc, own = git('rev-list', '--reverse', '--first-parent', '%s..%s' % (base, head))
    if rc != 0 or not own:
        return 0
    first = own.split('\n')[0]
    if git('cat-file', '-e', first + '^')[0] == 0 and not has_rule(first + '^'):
        note('this branch was cut before the real-use rule; not held to it')
        return 0
    rc, names = git('diff', '--name-only', '--no-renames', '--diff-filter=AM', base, head)
    if rc != 0:
        note('REFUSED at %s: cannot read the change against main' % head[:12])
        return 1
    tests = [n for n in names.split('\n') if TEST_FILE.search(os.path.basename(n))
             and not re.search(r'(^|/)(testdata|fixtures)/', n)]
    path = a.packet or packet_path(head, a.branch)
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            text = f.read()
    except OSError:
        text = ''
    found = sections(text)
    faults = real_use_faults(found.get('real use'), head, os.path.dirname(os.path.abspath(path))) \
        + test_run_faults(found.get('test runs'), tests)
    if not faults:
        return 0
    note('REFUSED at %s, no review round and no judge:' % head[:12])
    for fault in faults:
        print('  ' + fault, file=sys.stderr)
    print(FORM % path, file=sys.stderr)
    return 1


if __name__ == '__main__':
    sys.exit(main())
