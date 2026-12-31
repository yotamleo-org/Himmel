#!/usr/bin/env python3
"""real-use.py - a review round and a judge start only when the change's packet names a real use of
the feature at this head and a run line for every test file the change adds or alters. The real use
is no help call and no test suite, its log shows the quoted effect, and a waiver is a fixed word.
Every packet judged leaves one row in ~/.himmel/state/real-use.jsonl; a ledger that cannot be written
is noted and never changes the verdict. At 1000000 bytes the ledger is renamed to .1, one generation.

  real-use.py --head <40 hex> [--packet <file>] [--branch <name>]     run inside the reviewed repo

The packet is ~/himmel_tmp/review-packets/<branch>.md, outside the worktree, because the clean-up keeps a merged
worktree that holds a handwritten file. review-packet.md in the root of the branch's worktree still counts while that
file is missing. --packet names another one.
Exit: 0 go on; 1 refused; 2 usage.
"""
import argparse
import hashlib
import json
import os
import re
import shlex
import socket
import subprocess
import sys
import time

PACKET = 'review-packet.md'
PACKETS = '~/himmel_tmp/review-packets'
MARKER = 'scripts/cr/real-use.py'
FIXED_WAIVERS = ('tests-only', 'text-only', 'after-merge')
WORD = '(?:%s)' % '|'.join(FIXED_WAIVERS)
FIXED_NONE = re.compile(r'^\s*(?:[-*]\s*)?none\s*,\s*because\s+(%s(?:\s*(?:,|\+|\band\b)\s*%s)*)'
                        r'(?=`?\s*(?:$|[:;,(]|(?-i:[A-Z][A-Z0-9]+-[1-9])))' % (WORD, WORD), re.I)
TICKET = re.compile(r'\b[A-Z][A-Z0-9]+-[1-9]\d*\b')
HELP = re.compile(r'(?<!\S)--help(?![\w-])|(?<!\S)-h(?=`?$|\s+-)')
WAIVER_COVERS = {'text-only': re.compile(r'\.(md|txt|png|jpe?g|gif|svg)$'),
                 'tests-only': re.compile(r'(^|/)(testdata|fixtures|tests?)/|(^|/)(test[-_][^/]*|[^/]*(_test\.go|\.test\.\w+))$')}
SUITE_RUNNER = re.compile(r'^(?:(?:python3?\s+(?:-I\s+)?-m\s+)?(?:pytest|unittest)|node\s+--test|(?:bun|go|npm|pnpm)\s+(?:run\s+)?test|(?:npx\s+)?vitest)(?![\w-])')
SCRIPT = re.compile(r'^(?:(?:\w+=\S*|nice(?:\s+-n\s*\d+)?)\s+)*(?:(?:bash|sh|node|bun|python3?)(?:\s+-\w+)*\s+)?(\S+)')
SET_UP = {'cd', 'pushd', 'export', 'set', 'echo', 'printf'}
SETTINGS = re.compile(r'(?:activate|env|rc)(?:\.\w+)?$')
READERS = {'tail', 'head', 'tee', 'grep', 'cat'}
GIT_LOG = re.compile(r'^commit [0-9a-f]{12,40}(?: \(.*\))?\s*$')
HASH = re.compile(r'\b[0-9a-f]{12,40}\b')
TEST_FILE = re.compile(r'(^test-.*\.(sh|py|js|mjs|cjs)$)|(^test_.*\.(py|sh)$)|(_test\.go$)|(\.test\.(ts|tsx|js|mjs|cjs)$)')
HEADER = re.compile(r'^\s*(#+\s*)?(test runs|real use)\b\s*(:)?\s*(.*)$', re.I)
FIELD = re.compile(r'^\s*(?:[-*]\s*)?(machine|command|log|run|head|effect|seen)\s*:\s*(.*)$', re.I)
NONE = re.compile(r'^\s*(?:[-*]\s*)?none\s*,\s*because\s+\w', re.I)
FORM = """Write %s:
    ## test runs
    - <test file> <green|red> <log sum>           (or: none, because <reason>)
    ## real use
    machine: a rented or separate test machine
    command: <what a person or the system starts>
    log: <full path of a log that contains the head>
    effect: <one sentence>
    seen: <10+ characters copied from the log that show the effect>
    (or: real use: none, because <tests-only|text-only, or both> or <after-merge TICKET-KEY>)
A help call or a test suite is not a real use: start the feature itself."""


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


def packet_paths(head, branch):
    """The packet to read and the place to write it."""
    rc, out = git('worktree', 'list', '--porcelain')
    trees = []
    for block in out.split('\n\n') if rc == 0 else []:
        trees.append(dict(line.partition(' ')[::2] for line in block.split('\n')))
    own = [t for t in trees if branch and t.get('branch') == 'refs/heads/' + branch] \
        or sorted((t for t in trees if t.get('HEAD') == head), key=lambda t: 'branch' not in t)
    old = os.path.join(own[0]['worktree'] if own else git('rev-parse', '--show-toplevel')[1], PACKET)
    name = branch or (own[0].get('branch', '') if own else '').replace('refs/heads/', '', 1)
    if not name:
        return old, old
    new = os.path.join(os.path.expanduser(PACKETS), name + '.md')
    return (old if os.path.exists(old) and not os.path.exists(new) else new), new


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


def branch_names(head, branch):
    rc, out = git('for-each-ref', '--points-at', head, '--format=%(refname) %(refname:short)', 'refs/heads', 'refs/remotes')
    return sorted({n.lower() for n in (out.split() if rc == 0 else []) + [branch or ''] if n}, key=len, reverse=True)


def only_names_head(seen, head, branches):
    rest = re.sub(r'[0-9a-f]{7,40}', lambda m: '' if head.startswith(m.group(0)) else m.group(0), seen.lower())
    if rest == seen.lower():
        return False
    for name in branches:
        rest = re.sub(r'(?<![\w./-])%s(?![\w/-])' % re.escape(name), ' ', rest)
    return not re.sub(r'\b(?:head|commit|sha|branch|ref|run|checkout|checked|out|switched|detached|from|to|of|on|at|in|for|the|is)\b|[\W_]+', '', rest)


def beside_head(seen, head):
    rest = re.sub(r'[0-9a-f]{7,40}', lambda m: '' if head.startswith(m.group(0)) else m.group(0), seen.lower())
    return re.sub(r'\b(?:head|commit|sha|sum)\b|[\s:=]+', '', rest)


def only_before_head(seen, body, head):
    named = body.lower().find(head[:12])
    return named >= 0 and bool(re.search(r'[0-9a-f]{40}', body[:named].lower())) \
        and seen not in body[body.rfind('\n', 0, named) + 1:]


def only_after_head(seen, body, head):
    """The effect stands only in the run of another head: below a line shaped like the first one that names this head, with another hash."""
    shape, current, found, after_bare = None, True, False, False
    for line in body.splitlines():
        m = HASH.search(line.lower())
        words = re.sub(r'[\d\W]+', ' ', line[:m.start()].lower()).strip() if m else ''
        bare = bool(m) and line.strip().lower() == m.group(0)
        opens = m and not GIT_LOG.match(line) and (words or bare and not after_bare)
        after_bare = bare
        if opens and head.startswith(m.group(0)):
            shape = words if shape is None else shape
            current = current or words == shape
        elif opens and words == shape:
            current = False
        if seen in line:
            if current:
                return False
            found = True
    return found


def holds_substance(commit):
    rc, body = git('cat-file', 'blob', '%s:%s' % (commit, MARKER))
    return rc == 0 and 'FIXED_WAIVERS' in body


def stages(command):
    """The commands of a shell line, each as (its words, whether it reads a pipe). None when the quoting does not close."""
    lexer = shlex.shlex(command, posix=True, punctuation_chars=True)
    lexer.whitespace_split, lexer.commenters = True, ''
    found, words, piped, target = [], [], False, False
    try:
        for token in lexer:
            if not re.fullmatch(r'[();<>|&]+', token):
                if not target:
                    words.append(token)
                target = False
            elif '(' not in token and ('<' in token or '>' in token):
                if words and words[-1].isdigit():
                    words.pop()
                target = True
            else:
                found.append((words, piped))
                words, piped, target = [], token in ('|', '|&'), False
    except ValueError:
        return None
    return found + [(words, piped)]


def started(command):
    """The commands a shell line starts, without set-up and without readers of another command's output."""
    parts = stages(command)
    if parts is None:
        return [command]
    found = []
    for words, piped in parts:
        while words and (words[0] in ('env', 'time', 'nice', 'timeout', '{', '}') or re.match(r'\w+=', words[0])):
            if '$(' in words[0] or '`' in words[0]:
                break
            wrapper, words = words[0], words[1:]
            while wrapper in ('env', 'time', 'nice', 'timeout') and words and re.match(r'-|\d+[smhd]?$', words[0]):
                words = words[1:]
        if not words:
            continue
        name, at = os.path.basename(words[0]), 1
        if name in ('bash', 'sh', 'zsh', 'dash'):
            while at < len(words) - 1 and words[at].startswith('-') and not re.match(r'-\w*c', words[at]):
                at += 2 if words[at].endswith('o') else 1
            if at < len(words) - 1 and re.match(r'-\w*c', words[at]):
                found += started(words[at + 1])
                continue
        settings = words[0] in ('source', '.') and SETTINGS.search(words[min(1, len(words) - 1)])
        if (name in SET_UP or settings or piped and name in READERS) and not any('$(' in w or '`' in w for w in words):
            continue
        found.append(' '.join(words))
    return found


def is_suite(command):
    if runs_suite(command):
        return True
    commands = started(command.strip('` '))
    return bool(commands) and all(runs_suite(c) for c in commands)


def runs_suite(command):
    command = re.sub(r'^(?:(?:env|nice(?:\s+-n\s*\d+)?|\w+=\S*)\s+)+', '', command.strip('` '))
    if SUITE_RUNNER.match(command):
        return True
    m = SCRIPT.match(command)
    return bool(m and TEST_FILE.search(os.path.basename(m.group(1).strip('`,;'))))


def command_faults(commands):
    faults = []
    for command in commands:
        if HELP.search(command):
            faults.append('real use: "command: %s" is a help call: start the feature itself' % command)
        elif is_suite(command):
            faults.append('real use: "command: %s" runs a test suite: start the feature itself' % command)
    return faults


def real_use_faults(lines, head, packet, substance, branches=()):
    if lines is None:
        return ['there is no "real use" section']
    if any(NONE.match(line) for line in lines):
        if substance and not any(FIXED_NONE.match(line) for line in lines):
            return ['real use: "none, because" takes one of: %s' % ', '.join(FIXED_WAIVERS)]
        return []
    fields, commands = {}, []
    for line in lines:
        m = FIELD.match(line)
        if m and m.group(2).strip('` '):
            fields[m.group(1).lower()] = m.group(2).strip('` ')
            if m.group(1).lower() == 'command':
                commands.append(m.group(2).strip('` '))
    faults = ['real use: no "%s:"' % k for k in ('machine', 'command', 'effect') if k not in fields]
    seen = fields.get('seen', '')
    if substance:
        faults += command_faults(commands)
        if len(seen) < 10 or len(beside_head(seen, head)) < 10 or only_names_head(seen, head, branches):
            faults.append('real use: no "seen:" line with 10+ characters of the log that show the effect')
            seen = ''
    run = fields.get('run', '')
    log = fields.get('log') or (run if '/' in run and '://' not in run else '')
    if log:
        path = os.path.join(os.path.dirname(packet), os.path.expanduser(log))
        if substance and os.path.realpath(path) == os.path.realpath(packet):
            return faults + ['real use: the packet cannot be its own log']
        try:
            with open(path, encoding='utf-8', errors='replace') as f:
                body = f.read()
        except OSError:
            body = ''
        if not body:
            faults.append('real use: the log %s is missing or empty' % log)
        elif not names_head(body, head):
            faults.append('real use: the log %s does not name the head %s' % (log, head[:12]))
        if substance and seen and seen not in body:
            faults.append('real use: the log %s does not show "seen: %s"' % (log, seen))
        elif substance and seen and only_before_head(seen, body, head):
            faults.append('real use: in the log %s "seen: %s" stands only before this head is named, '
                          'after another one' % (log, seen))
        elif substance and seen and only_after_head(seen, body, head):
            faults.append('real use: in the log %s "seen: %s" stands only in a later run of another head' % (log, seen))
    elif substance:
        faults.append('real use: no "log:" to find the effect in')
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


def waiver_faults(lines, base, head):
    waivers = [(m.group(1), line) for m, line in ((FIXED_NONE.match(line), line) for line in lines or []) if m]
    words = sorted({w.lower() for text, _ in waivers for w in re.findall(WORD, text, re.I)})
    if not words:
        return []
    if 'after-merge' in words:
        if any(TICKET.search(line) for text, line in waivers if 'after-merge' in text.lower()):
            return []
        return ['real use: "after-merge" needs the ticket key under which the real use is owed']
    rc, names = git('diff', '--name-only', '--no-renames', base, head)
    other = [n for n in names.split('\n') if rc != 0 or not any(WAIVER_COVERS[w].search(n) for w in words)]
    if other:
        return ['real use: "%s" does not cover %s: start the feature itself' % ('", "'.join(words), other[0])]
    return []


def record(head, branch, text, lines, faults):
    waived = [line for line in lines or [] if NONE.match(line)]
    fixed = [m.group(1).lower() for m in map(FIXED_NONE.match, waived) if m]
    row = {'v': 1, 'host': socket.gethostname(), 'source': 'real-use', 'kind': 'packet', 'head': head,'branch': branch or '', 'packet': hashlib.sha256(text.encode()).hexdigest(),
           'verdict': 'refused' if faults else 'accepted', 'waived': bool(waived),
           'waiver': fixed[0] if fixed else '', 'faults': faults}
    path = os.path.join(os.path.expanduser('~'), '.himmel', 'state', 'real-use.jsonl')
    same = ('head', 'packet', 'verdict')
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        if os.path.exists(path) and os.path.getsize(path) >= 1000000:
            os.replace(path, path + '.1')
        with open(path, 'a+', encoding='utf-8', opener=lambda p, flags: os.open(p, flags, 0o600)) as f:
            f.seek(0)
            if any(all('"%s": "%s"' % (k, row[k]) in old for k in same) for old in f):
                return
            f.write(json.dumps(dict(ts=time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()), **row)) + '\n')
    except OSError as e:
        note('no ledger row written: %s' % e)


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
    path, target = (a.packet, a.packet) if a.packet else packet_paths(head, a.branch)
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            text = f.read()
    except OSError:
        text = ''
    found = sections(text)
    substance = git('cat-file', '-e', first + '^')[0] == 0 and holds_substance(first + '^')
    faults = real_use_faults(found.get('real use'), head, os.path.abspath(path), substance,
                             branch_names(head, a.branch)) \
        + test_run_faults(found.get('test runs'), tests)
    if substance:
        faults += waiver_faults(found.get('real use'), base, head)
    record(head, a.branch, text, found.get('real use'), faults)
    if not faults:
        return 0
    note('REFUSED at %s, no review round and no judge:' % head[:12])
    for fault in faults:
        print('  ' + fault, file=sys.stderr)
    print(FORM % target, file=sys.stderr)
    return 1


if __name__ == '__main__':
    sys.exit(main())
