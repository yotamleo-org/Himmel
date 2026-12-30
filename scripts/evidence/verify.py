#!/usr/bin/env python3
"""verify.py - the one verifier of PR evidence.

  python3 -I verify.py --head <40hex> --base <40hex> (--title-file F | --keys "K ...") --names F
                       --profile collect|prepublish|rehearsal|ready [--deadline-at N] [--anchor DIR]
                       [--proof-dir DIR] [--report FILE]
  python3 -I verify.py --decide --head H --base B (--title-file F | --keys "K ...") [--proof-dir DIR]
  python3 -I verify.py --explain-policy --class C --touched yes|no --headers LIST [--deletions-only]
  python3 -I verify.py --gate-mode --anchor DIR
  python3 -I verify.py --replay --head H --base B (--title-file F | --keys "K ...") --names F

Run it with the repository as the working directory. --anchor is the trusted checkout that holds the
toolchain (scripts/evidence/record.sh and the rest) and defaults to the checkout that holds this file.
--base is the merge base. --names is a git diff --name-status -M -z file from the merge base to the head.
Stdout: one line per key, "evidence <KEY> pass|fail|unread|skip|not-required <receipt_id|-> <reason>".
Exit: 0 pass or not-required, 1 fail, 3 unread, 4 skip no-sandbox, 2 usage.
"""
import argparse
import concurrent.futures
import fcntl
import hashlib
import json
import os
import random
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

LABEL = 'himmel-evidence-receipt-v1'
KEY_RE = re.compile(r'\b[A-Z][A-Z0-9]+-[1-9][0-9]*\b')
SIDE_TIMEOUT = 300
READY_SIDE_TIMEOUT = 60
SCHEMA = 1
DRIVER_CLASSES = ('fix', 'feature', 'refactor', 'data')
MUTATE_TEXT_CUTOFF = ''
CODE_FILE = re.compile(r'\.(sh|py|mjs|cjs|js|ts|tsx|jsx)$')
DATA_FILE = re.compile(r'\.(json|jsonc|yml|yaml|toml|tsv|csv|ini|cfg|conf)$')
BARE_WORDS = frozenset(['', 'fi', 'done', 'esac', 'then', 'else', 'else:', 'finally:', 'except:', 'do', '{', '}', '(', ')', ';;'])

REFUSAL_FAIL = frozenset([
    'side-read', 'driver-header', 'driver-secret-path', 'nul-byte', 'text-shape',
    'allow-marker', 'provider-key', 'private-key', 'jwt', 'auth-header', 'url-credential',
    'secret-query', 'secret-assignment', 'identity', 'high-entropy', 'secret-in-raw-output',
    'header-invalid', 'mutate-invalid', 'no-claim', 'flow-missing', 'claim-mismatch', 'exit-mismatch',
    'driver-missing', 'output-cap', 'control-sequence', 'too-many-frames',
])
REFUSAL_UNREAD = frozenset([
    'timeout', 'tool-missing', 'trace-unavailable', 'no-sandbox-available', 'scratch-unavailable',
    'toolchain-not-main', 'checkout-failed', 'script-error', 'scanner-error', 'platform:',
    'timing-mismatch', 'budget',
])
SECRET_WORDS = REFUSAL_FAIL - frozenset([
    'header-invalid', 'mutate-invalid', 'no-claim', 'flow-missing', 'claim-mismatch', 'exit-mismatch',
    'driver-missing', 'output-cap', 'control-sequence', 'too-many-frames'])


def classify_word(word):
    if word in REFUSAL_UNREAD:
        return 'unread', word
    if word in REFUSAL_FAIL:
        return 'fail', word
    return 'fail', 'unknown-' + word


def blob_sha(data):
    return hashlib.sha1(b'blob %d\0' % len(data) + data).hexdigest()


def file_blob(path):
    try:
        with open(path, 'rb') as f:
            return blob_sha(f.read())
    except OSError:
        return None


def sha256(data):
    if isinstance(data, str):
        data = data.encode('utf-8', 'surrogateescape')
    return hashlib.sha256(data).hexdigest()


def canon(obj):
    return json.dumps(obj, sort_keys=True, separators=(',', ':'), ensure_ascii=True)


def run(argv, **kw):
    kw.setdefault('stdin', subprocess.DEVNULL)
    return subprocess.run(argv, capture_output=True, **kw)


def parse_mutate(value):
    k = None
    m = re.fullmatch(r'(.*)::\+([0-9]+)', value, re.S)
    if m:
        value, k = m.group(1), m.group(2)
        if not re.fullmatch(r'[1-9][0-9]?', k) or int(k) > 30:
            return None
    m = re.match(r'[A-Za-z0-9_./-]+', value)
    if not m:
        return None
    path, rest = m.group(0), value[m.end():]
    if path.startswith('/') or '..' in path.split('/'):
        return None
    if rest.startswith('::'):
        text = rest[2:]
        if not text or '\t' in text:
            return None
        return ('text', path, text)
    n = re.fullmatch(r':([1-9][0-9]*)', rest)
    if n and k is None:
        return ('line', path, n.group(1))
    return None


def git(*argv):
    r = run(['git', *argv])
    if r.returncode != 0:
        return None
    return r.stdout.decode('utf-8', 'surrogateescape').rstrip('\n')


def git_blob(rev, path):
    return git('rev-parse', '-q', '--verify', '%s:%s' % (rev, path))


def dedupe(items):
    seen, out = set(), []
    for i in items:
        if i not in seen:
            seen.add(i)
            out.append(i)
    return out


def usage(msg):
    sys.stderr.write('verify.py: %s\n' % msg)
    sys.exit(2)


class Unreadable(Exception):
    def __init__(self, word):
        Exception.__init__(self, word)
        self.word = word


def policy_verdict(cls, touched, headers, deletions_only=False):
    if not touched:
        return None
    if 'verify' not in headers:
        return 'touched driver has no # verify:'
    if cls in ('fix', 'feature', 'refactor') and deletions_only:
        return 'touched %s driver has a # mutate: on a deletions-only change' % cls if 'mutate' in headers else None
    if cls in ('fix', 'feature', 'refactor') and 'mutate' not in headers: return 'touched %s driver has no # mutate:' % cls
    return None


def parse_headers(text):
    return set(h for h in re.split(r'[,\s]+', text or '') if h and h not in ('-', 'none'))


def explain_policy(args):
    if args.profile or args.replay or args.decide or args.gate_mode:
        usage('--explain-policy cannot be combined with another mode')
    if not args.cls or args.touched not in ('yes', 'no') or args.headers is None:
        usage('--explain-policy needs --class, --touched yes|no and --headers')
    bad = policy_verdict(args.cls, args.touched == 'yes', parse_headers(args.headers), args.deletions_only)
    if bad:
        print('fail: ' + bad)
        return 1
    print('pass')
    return 0


def default_anchor():
    return os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def gate_mode(args):
    anchor = os.path.abspath(args.anchor or default_anchor())
    ev = os.path.join(anchor, 'scripts', 'evidence')
    try:
        with open(os.path.join(ev, 'precritic-mode'), 'rb') as f:
            want = f.read().decode('utf-8', 'replace').strip()
    except OSError:
        want = 'observe'
    if want != 'enforce':
        print('observe')
        return 0
    why = None
    try:
        with open(os.path.join(ev, 'precritic-report.json'), 'rb') as f:
            report = json.loads(f.read())
        rubric = os.path.join(anchor, 'scripts', 'cr', 'perspectives', 'evidence-claim.md')
        if not isinstance(report, dict) or report.get('acceptance') != 'pass':
            why = 'no passing precritic-report.json'
        elif report.get('verify_blob') != file_blob(os.path.join(ev, 'verify.py')):
            why = 'stale verify_blob'
        elif report.get('rubric_blob') != file_blob(rubric):
            why = 'stale rubric_blob'
    except (OSError, ValueError):
        why = 'no passing precritic-report.json'
    if why:
        sys.stderr.write('precritic-mode: enforce refused (%s) - running observe\n' % why)
        print('observe')
        return 0
    print('enforce')
    return 0


def title_type(title):
    first = (title or '').split('\n', 1)[0].lstrip()
    if first.startswith('Revert "'):
        return 'revert'
    return re.split(r'[(!:]', first, maxsplit=1)[0].lower()


def fits(cls, ttype):
    if ttype is None or cls in ('data', 'macos-only', 'vm-only') or cls.startswith('operator:'):
        return True
    if ttype == 'fix':
        return cls == 'fix'
    if ttype == 'feat':
        return cls in ('feature', 'fix')
    if ttype in ('refactor', 'perf'):
        return cls == 'refactor'
    return cls in ('fix', 'refactor')


def code_line(path, text):
    body = re.sub(r'\s', '', text)
    if path.endswith(('.sh', '.py')):
        body = body.split('#', 1)[0]
    elif body.startswith('//'):
        body = ''
    return body not in BARE_WORDS


def without_block_comments(lines):
    out, start, backtick_seen = list(lines), None, False
    for i, text in enumerate(lines):
        rest = text.strip()
        if start is None and not backtick_seen and rest.startswith('/*'):
            start, rest = i, rest[2:]
        if start is not None:
            ended = '*/' in rest
            out[i] = rest.split('*/', 1)[1] if ended else ''
            start = None if ended else start
        if start is None:
            backtick_seen = backtick_seen or '`' in out[i]
    return out if start is None else out[:start] + lines[start:]


def new_code(base, head, old, path):
    r = run(['git', 'cat-file', 'blob', '%s:%s' % (head, path)])
    lines = r.stdout.decode('utf-8', 'surrogateescape').split('\n')
    added = range(len(lines))
    if r.returncode == 0 and old is not None:
        r = run(['git', 'diff', '-U0', '--inter-hunk-context=0', '--no-color', '--no-ext-diff', '--no-textconv', '%s:%s' % (base, old), '%s:%s' % (head, path)])
        hunks = re.findall(rb'^@@ -\S+ \+(\d+)(?:,(\d+))? @@', r.stdout, re.M)
        added = [int(first) - 1 + i for first, count in hunks for i in range(int(count or 1))]
    if r.returncode != 0:
        raise Unreadable('decision-unreadable')
    if not path.endswith(('.sh', '.py')):
        lines = without_block_comments(lines)
    return any(code_line(path, lines[i]) for i in added)


def not_shown_paths(driver):
    lines = driver.decode('utf-8', 'surrogateescape').split('\n')
    may_hide_later_lines = any('<' in x for x in lines if x.startswith(('# evidence:', '# not-shown:')))
    if may_hide_later_lines:
        return set()
    found = (re.fullmatch(r'# not-shown: ([!-~]+)(?: [ -~]*)?', x) for x in lines)
    return {m.group(1) for m in found if m}


def read_names(path):
    try:
        with open(path, 'rb') as f:
            raw = f.read()
    except OSError:
        raise Unreadable('names-unreadable')
    parts = raw.split(b'\0')
    if parts and parts[-1] == b'':
        parts.pop()
    elif raw:
        raise Unreadable('names-truncated')
    sets = dict(present=[], deleted=[], added=[], modified=[], allpaths=[], source={})
    i = 0
    while i < len(parts):
        st = parts[i].decode('utf-8', 'surrogateescape')
        i += 1
        need = 2 if st[:1] in ('R', 'C') else 1
        if i + need > len(parts):
            raise Unreadable('names-truncated')
        a = parts[i].decode('utf-8', 'surrogateescape')
        b = parts[i + 1].decode('utf-8', 'surrogateescape') if need == 2 else ''
        i += need
        if '\n' in a or '\n' in b:
            raise Unreadable('names-newline-in-path')
        c = st[:1]
        if c == 'A':
            sets['present'].append(a)
            sets['added'].append(a)
            sets['allpaths'].append(a)
        elif c in ('M', 'T'):
            sets['present'].append(a)
            sets['modified'].append(a)
            sets['allpaths'].append(a)
            sets['source'][a] = a
        elif c == 'D':
            sets['deleted'].append(a)
            sets['allpaths'].append(a)
        elif c in ('R', 'C'):
            sets['present'].append(b)
            sets['added'].append(b)
            sets['allpaths'].append(b)
            sets['source'][b] = a
            if c == 'R':
                if st != 'R100':
                    sets['modified'].append(a)
                sets['deleted'].append(a)
                sets['allpaths'].append(a)
        else:
            raise Unreadable('names-truncated')
    return sets


def detail_of(cls, mutant):
    if cls == 'data':
        return 'after holds x2'
    if cls == 'refactor':
        return 'before holds, after holds x2' + (', mutant fails' if mutant else '')
    if cls in ('fix', 'feature'):
        return 'before fails, after holds x2' + (', mutant fails' if mutant else '')
    return ''


def side_label(name):
    return 'after' if name.startswith('after') else ('mutant' if name.startswith('mutant') else name)


class Side(object):
    def __init__(self, name, expect):
        self.name = name
        self.expect = expect
        self.verdict = 'ok'
        self.reason = None
        self.refusal = None
        self.claim = None
        self.exit = None
        self.tsha = None
        self.opened = None
        self.deferred = False
        self.cached = False
        self.dir = None
        self.opened_sha = None
        self.transcript = ''

    def entry(self):
        return dict(expect=self.expect, claim=self.claim, exit=self.exit, transcript_sha256=self.tsha,
                    cached=self.cached, refusal=self.refusal)


class Verifier(object):
    def __init__(self, args):
        self.a = args
        self.anchor = os.path.abspath(args.anchor or default_anchor())
        self.record = os.path.join(self.anchor, 'scripts', 'evidence', 'record.sh')
        self.required = os.path.join(self.anchor, 'scripts', 'evidence', 'required.sh')
        self.scanner = os.path.join(self.anchor, 'scripts', 'evidence', 'secret-scan.mjs')
        self.profile = 'replay' if args.replay else args.profile
        self.pgids = set()
        self.scratch = None
        self.common = None
        self.uname = None
        self.paths = None
        self.ttype = None
        self.tsv = None
        self.driver_blob = {}
        self.mirrorless = set()
        signal.signal(signal.SIGTERM, self.on_signal)
        signal.signal(signal.SIGINT, self.on_signal)
        signal.signal(signal.SIGHUP, self.on_signal)

    def on_signal(self, *_):
        self.kill_groups()
        sys.exit(143)

    def kill_groups(self):
        for g in list(self.pgids):
            try:
                os.killpg(g, signal.SIGKILL)
            except OSError:
                pass

    def scratch_dir(self):
        if self.scratch is None:
            self.scratch = tempfile.mkdtemp(prefix='verify.')
        return self.scratch

    def cleanup(self):
        self.kill_groups()
        if self.scratch:
            shutil.rmtree(self.scratch, ignore_errors=True)

    def platform(self):
        if self.uname is None:
            r = run(['uname', '-s'])
            self.uname = r.stdout.decode().strip() if r.returncode == 0 else ''
        return self.uname

    def backend(self):
        p = self.platform()
        if p == 'Linux':
            return 'linux', 'bwrap'
        profile = os.path.join(self.anchor, 'scripts', 'evidence', 'macos-sandbox.sb')
        if p == 'Darwin' and os.path.isfile(profile):
            return 'darwin', 'sandbox-exec'
        return None, None

    def toolchain(self):
        own = file_blob(os.path.join(self.anchor, 'scripts', 'evidence', 'verify.py')) or file_blob(os.path.abspath(__file__))
        pinned = ('scripts/evidence/required.sh', 'scripts/evidence/secret-scan.mjs', 'scripts/evidence/render.mjs',
                  'scripts/evidence/opened-trace.py', 'scripts/evidence/mutate-resolve.awk', 'scripts/verify/paths.tsv', 'scripts/handover/chief-kit/redact.mjs',
                  'scripts/guardrails/leak-classes.sh', 'scripts/lib/session-lane.sh', 'scripts/lib/himmel-tmp.sh', '.gitleaks.toml')
        return dict(record_blob=file_blob(self.record), verify_blob=own,
                    pinned=dict((p, file_blob(os.path.join(self.anchor, p))) for p in pinned))

    def mac(self, text):
        gate = os.path.join(self.anchor, 'scripts', 'lib', 'go-gate.sh')
        if not os.path.isfile(gate):
            return None
        try:
            r = run(['bash', '-c', '. "$1" && go_msg_mac "$2" "$3"', 'bash', gate, LABEL, text], timeout=60)
        except (OSError, subprocess.SubprocessError):
            return None
        out = r.stdout.decode('utf-8', 'replace').strip().splitlines()
        last = out[-1].strip() if out else ''
        return last if r.returncode == 0 and re.fullmatch(r'[0-9a-f]{64}', last) else None

    def ui_judge_cleared(self):
        gate = os.path.join(self.anchor, 'scripts', 'lib', 'go-gate.sh')
        top = git('rev-parse', '--show-toplevel')
        if not top or not os.path.isfile(gate) or not re.fullmatch(r'[0-9a-f]{40}', self.a.head or ''):
            return False
        try:
            r = run(['bash', '-c', UI_JUDGE_SH, 'bash', gate, top, self.a.head, self.anchor], timeout=60)
        except (OSError, subprocess.SubprocessError):
            return False
        return r.returncode == 0 and r.stdout.decode('utf-8', 'replace').strip().splitlines()[-1:] == ['ui-judged']

    def store(self, name):
        if self.common is None:
            self.common = git('rev-parse', '--path-format=absolute', '--git-common-dir')
        if not self.common:
            raise Unreadable('scratch-unavailable')
        d = os.path.join(self.common, 'evidence', name)
        try:
            os.makedirs(d, exist_ok=True)
        except OSError:
            raise Unreadable('scratch-unavailable')
        return d

    def class_match(self, want, path):
        if self.tsv is None:
            self.tsv = []
            try:
                with open(os.path.join(self.anchor, 'scripts', 'verify', 'paths.tsv'), encoding='utf-8') as f:
                    for line in f:
                        c, _, ere = line.rstrip('\n').partition('\t')
                        if ere:
                            try:
                                self.tsv.append((c, re.compile(ere)))
                            except re.error:
                                pass
            except OSError:
                pass
        return any(c == want and rx.search(path) for c, rx in self.tsv)

    def runtime_of(self, paths):
        paths = sorted(set(p for p in paths if p))
        if not paths:
            return []
        r = run(['bash', self.required, 'runtime', *paths])
        if r.returncode != 0:
            raise Unreadable('required-runtime')
        return [x for x in r.stdout.decode('utf-8', 'surrogateescape').split('\n') if x]

    def mirror_file(self, key):
        d = self.a.proof_dir or os.environ.get('HIMMEL_JIRA_MIRROR') or os.path.join(
            os.path.expanduser('~'), '.himmel', 'state', 'jira-mirror', key.split('-')[0])
        return os.path.join(d, key + '.md')

    def proof_of(self, key):
        mirror = self.mirror_file(key)
        if not os.path.isfile(mirror):
            raise Unreadable('mirror-unreadable')
        cli = os.path.join(self.anchor, 'marketplace', 'plugins', 'himmel-ops', 'scripts', 'ticket-policy-cli.mjs')
        r = run(['node', cli, '--draft', mirror, '--sections', 'Proof'], cwd=self.anchor)
        if r.returncode != 0:
            raise Unreadable('mirror-unreadable')
        try:
            section = json.loads(r.stdout)['Proof']
        except (ValueError, KeyError, TypeError):
            raise Unreadable('mirror-unreadable')
        if not isinstance(section, str):
            raise Unreadable('mirror-unreadable')
        return (section.rstrip('\n') + '\n').encode('utf-8')

    def decide(self, key, changed):
        if not changed or any((not p.strip()) or re.search(r'[\x00-\x1f]', p) for p in changed):
            raise Unreadable('decision-unreadable')
        body = ('\n'.join(changed) + '\n').encode('utf-8', 'surrogateescape')
        try:
            proof = self.proof_of(key)
        except Unreadable as e:
            if e.word != 'mirror-unreadable' or self.profile != 'ready' or self.a.proof_dir:
                raise
            self.mirrorless.add(key)
            return 'required', 'required', sha256(b'mirror-absent\0' + body)
        with tempfile.TemporaryDirectory(dir=self.scratch_dir()) as w:
            pf, cf = os.path.join(w, 'proof'), os.path.join(w, 'changed')
            with open(pf, 'wb') as f:
                f.write(proof)
            with open(cf, 'wb') as f:
                f.write(body)
            r = run(['bash', self.required, 'decide', '--proof', pf, '--changed', cf])
        if r.returncode != 0:
            raise Unreadable('decision-unreadable')
        answer = r.stdout.decode('utf-8', 'replace').rstrip('\n')
        ih = sha256(proof + b'\0' + body)
        if answer == 'evidence: required':
            return 'required', 'required', ih
        m = re.fullmatch(r'evidence: not required \((exempt|opt-out): .+\)', answer)
        if m:
            return ('opt-out' if m.group(1) == 'opt-out' else 'not-required'), answer, ih
        raise Unreadable('decision-unreadable')

    def read_signed(self, path):
        try:
            with open(path, 'rb') as f:
                obj = json.loads(f.read())
        except (OSError, ValueError):
            return None
        if not isinstance(obj, dict) or not isinstance(obj.get('mac'), str):
            return None
        body = dict(obj)
        mac = body.pop('mac')
        want = self.mac(canon(body))
        return obj if want is not None and want == mac else None

    def write_atomic(self, directory, name, obj):
        body = dict(obj)
        body.pop('mac', None)
        obj['mac'] = self.mac(canon(body))
        if obj['mac'] is None and obj.get('kind') == 'before-cache':
            return
        fd = os.open(directory, os.O_RDONLY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            tmp = tempfile.NamedTemporaryFile(dir=directory, prefix='.tmp-', delete=False, mode='w')
            try:
                tmp.write(json.dumps(obj, sort_keys=True, indent=1) + '\n')
                tmp.close()
                os.replace(tmp.name, os.path.join(directory, name))
            except OSError:
                tmp.close()
                try:
                    os.unlink(tmp.name)
                except OSError:
                    pass
        finally:
            os.close(fd)

    def find_receipt(self, rid, key_fields, tool, input_hash):
        try:
            rdir = self.store('receipts')
        except Unreadable:
            return None
        rec = self.read_signed(os.path.join(rdir, rid + '.json'))
        if rec is None or rec.get('schema') != SCHEMA or rec.get('receipt_id') != rid:
            return None
        if rec.get('verdict') not in ('pass', 'fail'):
            return None
        if rec.get('key') != key_fields or rec.get('toolchain') != tool or rec.get('decision_input_sha256') != input_hash:
            return None
        return rec

    def side_timeout(self):
        t = READY_SIDE_TIMEOUT if self.profile == 'ready' else SIDE_TIMEOUT
        if self.a.deadline_at is not None:
            t = min(t, self.a.deadline_at - int(time.time()) - 50)
        return t

    def record_side(self, key, name, expect, ref, mutate, out, timeout, label_side):
        head, base = self.a.head, self.a.base
        side = Side(name, expect)
        side.dir = out
        cmd = ['bash', self.record, '--mode', 'verify', '--ticket', key, '--side', label_side, '--ref', ref,
               '--driver-ref', head, '--expect', expect, '--out', out]
        if mutate:
            cmd += ['--base', base, '--mutate', mutate]
        env = dict(os.environ, EVIDENCE_TIMEOUT=str(timeout))
        d = os.path.dirname(out)
        try:
            with open(os.path.join(d, 'stdout'), 'wb') as so, open(os.path.join(d, 'stderr'), 'wb') as se:
                p = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=so, stderr=se, env=env, start_new_session=True)
                self.pgids.add(p.pid)
                try:
                    rc = p.wait(timeout=timeout + 20)
                except subprocess.TimeoutExpired:
                    try:
                        os.killpg(p.pid, signal.SIGKILL)
                    except OSError:
                        pass
                    p.wait()
                    side.verdict, side.reason, side.refusal = 'unread', 'timeout', 'timeout'
                    return side
                finally:
                    self.pgids.discard(p.pid)
        except OSError:
            side.verdict, side.reason = 'unread', 'script-error'
            return side
        word = None
        try:
            with open(os.path.join(d, 'stderr'), 'rb') as f:
                for line in f.read().decode('utf-8', 'replace').splitlines():
                    m = re.match(r'EVIDENCE-REFUSED (\S+)', line)
                    if m:
                        word = m.group(1)
                        break
        except OSError:
            pass
        if rc == 0:
            return self.read_side(side, key, ref, label_side)
        if word:
            side.refusal = word
            side.verdict, side.reason = classify_word(word)
        elif rc == 1:
            side.refusal = 'claim-mismatch'
            side.verdict, side.reason = 'fail', 'claim-mismatch'
        elif rc == 2:
            side.verdict, side.reason = 'fail', 'unknown-norefusal'
        else:
            side.verdict, side.reason = 'unread', 'script-error'
        return side

    def read_side(self, side, key, ref, label_side):
        out = side.dir
        try:
            with open(os.path.join(out, 'side.json'), 'rb') as f:
                data = json.loads(f.read())
        except (OSError, ValueError):
            data = None
        ok = (isinstance(data, dict) and data.get('mode') == 'verify' and data.get('side') == label_side
              and data.get('ref') == ref and data.get('test') is False and type(data.get('exit')) is int
              and isinstance(data.get('claim'), str) and data.get('sandbox') in ('bwrap', 'sandbox-exec')
              and data.get('driver_blob') == self.driver_blob.get(key))
        if not ok:
            side.verdict, side.reason = 'unread', 'side-invalid'
            return side
        claim = data['claim']
        if data['exit'] != int(side.expect == 'fails') or not (
                claim == side.expect or (side.expect == 'fails' and re.fullmatch(r'fails: .+', claim))):
            side.refusal = 'claim-mismatch'
            side.verdict, side.reason = 'fail', 'claim-mismatch'
            return side
        side.claim, side.exit = claim, data['exit']
        try:
            with open(os.path.join(out, 'transcript.txt'), 'rb') as f:
                tr = f.read()
        except OSError:
            side.verdict, side.reason = 'unread', 'side-invalid'
            return side
        side.transcript = tr.decode('utf-8', 'replace')
        side.tsha = sha256(tr)
        opened_path = os.path.join(out, 'opened.txt')
        if os.path.isfile(opened_path):
            with open(opened_path, 'rb') as f:
                raw = f.read()
            if data.get('opened_sha256') != sha256(raw):
                side.verdict, side.reason, side.refusal = 'unread', 'trace-unavailable', 'trace-unavailable'
                return side
            side.opened = set(raw.decode('utf-8', 'surrogateescape').splitlines())
            side.opened_sha = sha256(raw)
        elif data.get('platform') == 'darwin' and data.get('trace') == 'deferred-linux':
            side.deferred = True
        else:
            side.verdict, side.reason, side.refusal = 'unread', 'trace-unavailable', 'trace-unavailable'
            return side
        files = [os.path.join(out, n) for n in ('transcript.txt', 'final.txt') if os.path.isfile(os.path.join(out, n))]
        fdir = os.path.join(out, 'frames')
        if os.path.isdir(fdir):
            files += sorted(os.path.join(fdir, n) for n in os.listdir(fdir) if n.endswith('.txt'))
        r = run(['node', self.scanner, '--', *files])
        if r.returncode == 1:
            side.refusal = 'secret-in-raw-output'
            side.verdict, side.reason = 'fail', 'secret-in-raw-output'
        elif r.returncode != 0:
            side.verdict, side.reason, side.refusal = 'unread', 'scanner-error', 'scanner-error'
        return side

    def cache_dir(self, mbtree, blob):
        tc = self.toolchain()
        k = sha256('\0'.join([mbtree, blob, tc['record_blob'] or '', tc['verify_blob'] or '', canon(tc['pinned'])]))
        return os.path.join(self.store('before-cache'), k)

    def cache_read(self, mbtree, blob, expect):
        try:
            d = self.cache_dir(mbtree, blob)
        except Unreadable:
            return None
        ent = self.read_signed(os.path.join(d, 'entry.json'))
        if not ent or ent.get('kind') != 'before-cache' or ent.get('expect') != expect:
            return None
        side = Side('before', expect)
        side.cached = True
        side.claim, side.exit, side.tsha = ent['claim'], ent['exit'], ent['transcript_sha256']
        side.opened = set(ent.get('opened') or [])
        side.opened_sha = ent.get('opened_sha256')
        side.transcript = ' '.join(ent.get('hex_tokens') or [])
        return side

    def cache_write(self, mbtree, blob, side):
        if side.verdict != 'ok' or side.opened is None or not side.opened_sha:
            return
        ent = dict(kind='before-cache', expect=side.expect, claim=side.claim, exit=side.exit, transcript_sha256=side.tsha,
                   opened=sorted(side.opened), opened_sha256=side.opened_sha,
                   hex_tokens=sorted(set(re.findall(r'[0-9a-f]{12,}', side.transcript))))
        if len(canon(ent)) > 100000:
            return
        try:
            d = self.cache_dir(mbtree, blob)
            os.makedirs(d, exist_ok=True)
            self.write_atomic(d, 'entry.json', ent)
        except (OSError, Unreadable):
            pass

    def reach(self, cls, sides, not_shown=frozenset()):
        p = self.paths
        before = sides.get('before')
        live = [sides[n] for n in ('after1', 'after2') if n in sides and sides[n].opened is not None]
        has_before = before is not None and before.opened is not None

        def hit(paths, s):
            return any(x in s.opened for x in paths)
        for f in p['runtime_added']:
            if not re.search(r'\.(sh|py|mjs|js|ts|tsx|jsx)$', f) or self.class_match('darwin', f) or not live:
                continue
            if not any(f in s.opened for s in live):
                return 'added file %s was never opened by the After run' % f
        if cls != 'data' and live:
            if not p['runtime_present']:
                if has_before and not hit(p['runtime_deleted'], before):
                    return 'base never reached the deleted code'
            elif not hit(p['runtime_present'], live[0]):
                return 'the After run opened none of the changed runtime files'
        if cls == 'fix' and p['runtime_modified'] and has_before and not hit(p['runtime_modified'], before):
            return 'base never reached the changed code'
        if cls == 'data' and live:
            if not p['runtime_present']:
                return 'a deletions-only data PR leaves the After run nothing to read'
            for f in p['runtime_present']:
                if not any(f in s.opened for s in live):
                    return 'data file %s was never opened by the After run' % f
        if cls == 'refactor':
            for label, paths, ran in (('Before', p['runtime_modified'] + p['runtime_deleted'], [before] if has_before else []),
                                      ('After', p['runtime_present'], live)):
                for f in paths if ran else []:
                    if not all(f in s.opened for s in ran) and not (DATA_FILE.search(f) and f in not_shown):
                        return 'changed file %s was not opened by the %s run' % (f, label)
        return None

    def checks(self, cls, sides, not_shown):
        head, base = self.a.head, self.a.base
        a1, a2, b = sides.get('after1'), sides.get('after2'), sides.get('before')
        if a1 and a2 and a1.tsha != a2.tsha:
            return 'nondeterministic: the two After transcripts differ'
        if cls == 'refactor' and b and a1 and b.tsha != a1.tsha:
            return 'nondeterministic: Before and After transcripts differ'
        for s in sides.values():
            if not s.name.startswith('mutant') and any(h in s.transcript for h in (head, base, head[:12], base[:12])):
                return 'observable names a commit'
        return self.reach(cls, sides, not_shown)

    def verify_key(self, key, ctx):
        res = dict(key=key, verdict='unread', reasons=[], receipt='-', category='tool', cls=None, decision=None,
                   input_hash=None, driver=None, sides={}, detail='')
        head, base = self.a.head, self.a.base
        path = 'scripts/evidence/drivers/%s/%s.sh' % (key.split('-')[0].lower(), key.split('-', 1)[1])
        replay = self.profile == 'replay'
        ih = ''
        if not replay:
            try:
                decision, reason, ih = self.decide(key, ctx['changed'])
            except Unreadable as e:
                res.update(reasons=[e.word], category='policy')
                return res
            res['decision'], res['input_hash'] = decision, ih
            if decision != 'required':
                res.update(verdict='not-required', reasons=[reason], category=None)
                return res
        plat, sandbox = self.backend()
        if plat is None:
            res.update(verdict='skip', reasons=['no-sandbox'], category=None)
            return res
        blob = git_blob(head, path)
        if not blob:
            res.update(verdict='fail', reasons=['missing-evidence'], category='missing-evidence')
            return res
        res['driver'] = blob
        self.driver_blob[key] = blob
        mbtree = ctx['mbtree']
        rid = sha256('%s\0%s\0%s\0%s' % (head, blob, mbtree, key))
        keyf = dict(head_sha=head, driver_blob=blob, merge_base_tree=mbtree)
        tool = self.toolchain()
        old = None
        if self.profile in ('collect', 'prepublish', 'ready'):
            old = self.find_receipt(rid, keyf, tool, ih)
        spot = self.profile == 'ready'
        if old is not None and (not spot or (old.get('verdict') == 'pass' and (old.get('trace') or {}).get('status') == 'ok')):
            res['cls'] = old.get('class')
            if not fits(old.get('class') or 'fix', self.ttype):
                res.update(verdict='fail', reasons=['class %s does not fit title type %s' % (old.get('class'), self.ttype)], category='claim')
                return res
            if not spot or self.spot_check(key, old) is None:
                return self.from_receipt(res, old, rid)
            res['mismatch'] = True
        return self.fresh_key(key, ctx, res, path, blob, rid, keyf, tool, ih, plat, sandbox)

    def from_receipt(self, res, rec, rid):
        sides = rec.get('sides') or {}
        res.update(receipt=rid, verdict=rec['verdict'], reasons=list(rec.get('reasons') or []), cls=rec.get('class'),
                   sides=sides, detail=detail_of(rec.get('class'), 'mutant' in sides),
                   category='claim' if rec['verdict'] == 'fail' else 'tool', reused=True,
                   opened_sha=(rec.get('trace') or {}).get('opened_sha256'))
        return res

    def read_header(self, dfile):
        r = run(['bash', self.record, '--print-header', dfile])
        if r.returncode != 0:
            m = re.search(r'EVIDENCE-REFUSED (\S+)', r.stderr.decode('utf-8', 'replace'))
            return None, (m.group(1) if m else 'header-invalid')
        hdr = {}
        for line in r.stdout.decode('utf-8', 'replace').rstrip('\n').split('\n'):
            k, _, v = line.partition('\t')
            if k != 'mutate':
                hdr[k] = v
            elif v:
                hdr.setdefault(k, []).append(v)
        return hdr, None

    def fresh_key(self, key, ctx, res, path, blob, rid, keyf, tool, ih, plat, sandbox):
        head, base = self.a.head, self.a.base
        replay = self.profile == 'replay'
        dwork = os.path.join(self.scratch_dir(), key)
        os.makedirs(dwork, mode=0o700, exist_ok=True)
        dfile = os.path.join(dwork, 'driver.sh')
        r = run(['git', 'cat-file', 'blob', blob])
        if r.returncode != 0:
            res.update(verdict='unread', reasons=['driver-missing'])
            return res
        with open(dfile, 'wb') as f:
            f.write(r.stdout)
        sc = run(['node', self.scanner, '--driver', '--', dfile])
        if sc.returncode == 1:
            first = sc.stdout.decode('utf-8', 'replace').split('\n', 1)[0].split(' ', 1)[0]
            v, why = classify_word(first)
            res.update(verdict=v, reasons=[why], category='static')
            return res
        if sc.returncode != 0:
            res.update(verdict='unread', reasons=['scanner-error'])
            return res
        hdr, bad = self.read_header(dfile)
        if hdr is None:
            v, why = classify_word(bad)
            res.update(verdict=v, reasons=[why], category='control')
            return res
        cls = hdr.get('verify') or ''
        muts = hdr.get('mutate') or []
        present = self.paths['runtime_present']
        all_deleted = not present
        touched = False
        if replay:
            cls = cls or 'fix'
        else:
            touched = git_blob(base, path) != blob
            headers = set(k for k in ('verify', 'mutate') if hdr.get(k))
            cls = cls or ('' if touched else 'fix')
            res['cls'] = cls or None
            bad = policy_verdict(cls, touched, headers, all_deleted)
            if bad:
                res.update(verdict='fail', reasons=[bad], category='control')
                return res
            if cls not in DRIVER_CLASSES:
                if cls in ('macos-only', 'vm-only') or cls.startswith('operator:'):
                    res.update(verdict='unread', reasons=['waiver-not-judged %s' % cls])
                else:
                    res.update(verdict='fail', reasons=['header-invalid verify (%s)' % cls], category='control')
                return res
            if not fits(cls, self.ttype):
                res.update(verdict='fail', reasons=['class %s does not fit title type %s' % (cls, self.ttype)], category='claim')
                return res
            if ctx['ui_path'] and not self.ui_judge_cleared():
                res.update(verdict='unread', reasons=['ui-not-judged'])
                return res
            if cls == 'data' and not ctx['all_data']:
                res.update(verdict='fail', reasons=['data needs data files only'], category='claim')
                return res
        res['cls'] = cls
        need_mutant = bool(muts) and cls in ('fix', 'feature', 'refactor') and not all_deleted
        targets = []
        for mut in muts if need_mutant else []:
            parsed = parse_mutate(mut)
            if not parsed:
                res.update(verdict='fail', reasons=['mutate-invalid'], category='control')
                return res
            if parsed[1] not in present:
                res.update(verdict='fail', reasons=['mutate-invalid (%s is not a changed runtime file)' % parsed[1]], category='control')
                return res
            targets.append(parsed[1])
            if parsed[0] == 'line' and touched:
                hint = 'name the target by text: %s::<text>' % parsed[1]
                if MUTATE_TEXT_CUTOFF and run(['git', 'merge-base', '--is-ancestor', MUTATE_TEXT_CUTOFF, base]).returncode == 0:
                    res.update(verdict='fail', reasons=['mutate-invalid (a touched driver names its target by text: %s::<text>)' % parsed[1]], category='control')
                    return res
                sys.stderr.write('WARN mutate-line-form-deprecated %s (%s)\n' % (path, hint))
        if cls == 'refactor':
            for f in present:
                if CODE_FILE.search(f) and not f.endswith('.d.ts') and f not in targets:
                    try:
                        wanted = new_code(base, head, self.paths['source'].get(f), f)
                    except Unreadable as e:
                        res.update(verdict='unread', reasons=[e.word])
                        return res
                    if wanted:
                        res.update(verdict='fail', reasons=['changed code file %s has no # mutate: target' % f], category='control')
                        return res
        timeout = self.side_timeout()
        if timeout < 20:
            res.update(verdict='unread', reasons=['budget'])
            return res
        names = ['after1', 'after2'] if cls == 'data' else ['before', 'after1', 'after2']
        mutants = dict(('mutant%d' % (i + 1) if i else 'mutant', m) for i, m in enumerate(muts if need_mutant else []))
        names.extend(mutants)
        before_expect = 'holds' if cls == 'refactor' else 'fails'
        results = {}
        if 'before' in names and self.profile in ('collect', 'prepublish'):
            hit = self.cache_read(ctx['mbtree'], blob, before_expect)
            if hit is not None:
                results['before'] = hit
        todo = [n for n in names if n not in results]
        for n in todo:
            os.makedirs(os.path.join(dwork, n), mode=0o700, exist_ok=True)

        def one(n):
            exp = 'holds' if n.startswith('after') else (before_expect if n == 'before' else 'fails')
            return self.record_side(key, n, exp, base if n == 'before' else head, mutants.get(n),
                                    os.path.join(dwork, n, 'out'), timeout, side_label(n))
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            futs = dict((n, pool.submit(one, n)) for n in todo)
            for n in todo:
                results[n] = futs[n].result()
        fails, unreads = [], []
        for n in names:
            s = results[n]
            if s.verdict != 'ok':
                sys.stderr.write('verify.py: %s %s: %s %s\n' % (key, n, s.verdict, s.reason))
                (fails if s.verdict == 'fail' else unreads).append(s.reason)
        res['sides'] = dict((n, results[n].entry()) for n in names)
        if 'before' in todo:
            self.cache_write(ctx['mbtree'], blob, results['before'])
        why = None
        if not fails and not unreads:
            why = self.checks(cls, results, not_shown_paths(r.stdout))
        if fails:
            cat = 'claim'
            if any(f in SECRET_WORDS for f in fails):
                cat = 'secret-output'
            elif (any(s.verdict == 'fail' for n, s in results.items() if n in mutants)
                  and not any(s.verdict == 'fail' for n, s in results.items() if n not in mutants)
                  or any(f in ('mutate-invalid', 'header-invalid') for f in fails)):
                cat = 'control'
            res.update(verdict='fail', reasons=dedupe(fails), category=cat)
        elif unreads:
            res.update(verdict='unread', reasons=dedupe(unreads), category='tool')
        elif why:
            res.update(verdict='fail', reasons=[why], category='claim')
        else:
            res.update(verdict='pass', reasons=[], category=None)
        res['detail'] = detail_of(cls, need_mutant)
        deferred = any(s.deferred for s in results.values())
        first_after = results.get('after1')
        res['opened_sha'] = first_after.opened_sha if first_after is not None else None
        if res.get('mismatch'):
            res['detail'] = (res['detail'][:-1] + '; receipt-mismatch)') if res['detail'].endswith(')') else (res['detail'] + ' (receipt-mismatch)')
        if not replay and res['verdict'] in ('pass', 'fail'):
            reasons = list(res['reasons']) + (['receipt-mismatch'] if res.get('mismatch') else [])
            rec = dict(schema=SCHEMA, receipt_id=rid, key=keyf, toolchain=tool, decision_input_sha256=ih, ticket=key,
                       driver_path=path, touched=touched, grandfathered=not touched, decision='required',
                       platform=plat, sandbox=sandbox, profile=self.profile, sides=res['sides'],
                       trace=dict(status='deferred-linux' if deferred else 'ok', opened_sha256=res['opened_sha']),
                       verdict=res['verdict'], reasons=reasons,
                       recorded_at=time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()))
            rec['class'] = cls
            try:
                self.write_atomic(self.store('receipts'), rid + '.json', rec)
                res['receipt'] = rid
            except (Unreadable, OSError):
                res['receipt'] = '-'
        return res

    def spot_check(self, key, rec):
        cls = rec.get('class')
        rs = rec.get('sides') or {}
        if cls == 'data':
            picks = ['after1']
        elif cls == 'refactor':
            picks = ['before', 'after1']
        else:
            others = [n for n in ('after1', 'after2', 'mutant') if n in rs]
            if 'before' not in rs or not others:
                return 'receipt-incomplete'
            picks = ['before', random.SystemRandom().choice(others)]
        if any(n not in rs for n in picks):
            return 'receipt-incomplete'
        head, base = self.a.head, self.a.base
        blob = rec['key']['driver_blob']
        self.driver_blob[key] = blob
        driver = run(['git', 'cat-file', 'blob', blob]).stdout
        mut = None
        if 'mutant' in picks:
            dfile = os.path.join(self.scratch_dir(), key + '-driver.sh')
            with open(dfile, 'wb') as f:
                f.write(driver)
            hdr, _ = self.read_header(dfile)
            mut = ((hdr or {}).get('mutate') or [None])[0]
            if not mut:
                return 'receipt-incomplete'
        timeout = self.side_timeout()
        if timeout < 20:
            return 'budget'
        dwork = os.path.join(self.scratch_dir(), key + '-spot')
        os.makedirs(dwork, mode=0o700, exist_ok=True)
        ran = {}

        def one(n):
            os.makedirs(os.path.join(dwork, n), mode=0o700, exist_ok=True)
            return self.record_side(key, n, rs[n]['expect'], base if n == 'before' else head, mut if n == 'mutant' else None,
                                    os.path.join(dwork, n, 'out'), timeout, side_label(n))
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            futs = dict((n, pool.submit(one, n)) for n in picks)
            for n in picks:
                ran[n] = futs[n].result()
        for n in picks:
            s, want = ran[n], rs[n]
            if s.verdict != 'ok' or s.claim != want.get('claim') or s.exit != want.get('exit'):
                return 'receipt-mismatch'
            if (n.startswith('after') or (cls == 'refactor' and n == 'before')) and s.tsha != want.get('transcript_sha256'):
                return 'receipt-mismatch'
        if self.reach(cls, ran, not_shown_paths(driver)):
            return 'receipt-mismatch'
        return None


def emit(res):
    v = res['verdict']
    if v == 'pass':
        reason = '%s (%s)' % (res.get('cls'), res.get('detail'))
    elif v == 'skip':
        reason = 'no-sandbox'
    else:
        reason = '; '.join(res['reasons'])
    print('evidence %s %s %s %s' % (res['key'], v, res.get('receipt') or '-', reason.replace('\n', ' ')))


def parse_keys(args):
    title = None
    if args.title_file:
        try:
            with open(args.title_file, encoding='utf-8', errors='replace') as f:
                title = f.read()
        except OSError:
            usage('--title-file is unreadable')
    if args.keys is not None:
        keys = args.keys.split()
    elif title is not None:
        keys = sorted(set(KEY_RE.findall(title)))
    else:
        usage('need --title-file or --keys')
    if not keys:
        usage('no ticket key')
    for k in keys:
        if not re.fullmatch(r'[A-Z][A-Z0-9]*-[0-9]+', k):
            usage('bad ticket key %r' % k)
    return keys, title


def changed_paths(args):
    r = run(['git', 'diff', '--name-only', '--no-renames', '-z', args.base, args.head])
    if r.returncode != 0:
        raise Unreadable('decision-unreadable')
    parts = r.stdout.split(b'\0')
    if parts and parts[-1] == b'':
        parts.pop()
    return [p.decode('utf-8', 'surrogateescape') for p in parts]


def decide_cmd(args):
    keys, _ = parse_keys(args)
    v = Verifier(args)
    rc = 0
    try:
        try:
            changed = changed_paths(args)
        except Unreadable as e:
            for k in keys:
                print('decision %s unreadable %s' % (k, e.word))
            return 3
        for k in keys:
            try:
                d, reason, _ = v.decide(k, changed)
                print('decision %s %s %s' % (k, d, reason))
            except Unreadable as e:
                print('decision %s unreadable %s' % (k, e.word))
                rc = 3
    finally:
        v.cleanup()
    return rc


def finish(args, results):
    for r in results:
        emit(r)
    if args.report:
        rep = {}
        for r in results:
            rep[r['key']] = dict(verdict=r['verdict'], reasons=r.get('reasons'), receipt=r.get('receipt'), category=r.get('category'),
                                 cls=r.get('cls'), decision=r.get('decision'), input_hash=r.get('input_hash'), driver=r.get('driver'),
                                 sides=r.get('sides'), opened_hash=r.get('opened_sha'))
        with open(args.report, 'w') as f:
            f.write(json.dumps(rep, sort_keys=True) + '\n')
    verdicts = [r['verdict'] for r in results]
    if 'fail' in verdicts:
        return 1
    if 'unread' in verdicts:
        return 3
    if 'skip' in verdicts:
        return 4
    return 0


UI_JUDGE_SH = r'''
. "$1" && . "${1%/*}/handover-path.sh" || exit 2
root=$(go_resolve_root "$4") || exit 2
scope=$(go_verdict_scope "$2" "") || exit 2
cands=$(grep -rFl --include='*.md' -- "$3" "$root/$scope/verdicts" 2>/dev/null)
[ "$?" -le 1 ] || exit 1
cleared=0
while IFS= read -r f; do
    [ -n "$f" ] || continue
    q=${f%/*}; q=${q##*/}; n=${f##*/}; n=${n%.md}
    case "$q" in dsk[0-9]*|go-pr-*) continue ;; esac
    go_verdict_snapshot "$f" || exit 1
    snap=$GO_VERDICT_SNAP
    case "$(printf '%s\n' "$snap" | go_verdict_line /dev/stdin)" in
        '**NO-GO** for head `'"$3"'`'|'**NO-GO** for head `'"$3"'`.') exit 1 ;;
        '**GO** for head `'"$3"'`'|'**GO** for head `'"$3"'`.') ;;
        *) continue ;;
    esac
    go_verdict_mac_ok_text "$snap" "$scope" "$q" "$n" || continue
    printf '%s\n' "$snap" | grep -qE '^delta-(scope|from): ' && continue
    body=$(printf '%s\n' "$snap" | tr -d '\r' | awk '/^## Verdict[[:space:]]*$/ { p = 1; next } p')
    printf '%s\n' "$body" | grep -qx 'playwright-e2e: pass' || continue
    printf '%s\n' "$body" | grep -qx 'ui-visual-verified: yes' || continue
    cleared=1
done <<< "$cands"
[ "$cleared" = 1 ] || exit 1
echo ui-judged
'''

BACKEND_UI_MODULE = re.compile(r'^scripts/config-ui/(tool-inventory|layers)\.ts$')
DELETED_STYLESHEET = 'templates/luna-second-brain/optional/plugins/github-sync/styles.css'
DELETED_STYLESHEET_WHY = ('decision 2826: no picture for the deletion of this one stylesheet, this once; '
                          'in general the answer is no, so nobody quotes this for another file')


def asks_for_a_picture(v, path, deleted):
    if path == DELETED_STYLESHEET and path in deleted:
        sys.stderr.write('verify.py: %s: %s\n' % (path, DELETED_STYLESHEET_WHY))
        return False
    return v.class_match('ui', path) and not v.class_match('non-ui', path) and not BACKEND_UI_MODULE.search(path)


def run_cmd(args):
    keys, title = parse_keys(args)
    if not args.names:
        usage('--names is required')
    v = Verifier(args)
    v.ttype = title_type(title) if title is not None else None
    try:
        try:
            sets = read_names(args.names)
            allp = sorted(set(sets['allpaths']))
            v.paths = dict(
                runtime_present=v.runtime_of(sets['present']), runtime_added=v.runtime_of(sets['added']),
                runtime_deleted=v.runtime_of(sets['deleted']), runtime_modified=v.runtime_of(sets['modified']),
                source=sets['source'])
            runtime_all = v.runtime_of(allp)
        except Unreadable as e:
            return finish(args, [dict(key=k, verdict='unread', reasons=[e.word], receipt='-', category='tool', sides={}) for k in keys])
        mbtree = git('rev-parse', '--verify', '-q', args.base + '^{tree}')
        if not mbtree:
            return finish(args, [dict(key=k, verdict='unread', reasons=['merge-base'], receipt='-', category='tool', sides={}) for k in keys])
        ui_path = any(asks_for_a_picture(v, p, v.paths['runtime_deleted']) for p in runtime_all)
        ctx = dict(changed=allp, mbtree=mbtree,
                   all_data=all(re.search(r'\.(json|tsv|csv|toml|yml|yaml|conf)$', p) for p in runtime_all),
                   ui_path=ui_path)
        results = [v.verify_key(k, ctx) for k in keys]
        judged = [r for r in results if r['verdict'] in ('pass', 'fail', 'unread') and r['reasons'] != ['missing-evidence']]
        if judged:
            for r in results:
                if r['key'] in v.mirrorless and r['verdict'] == 'fail' and r['reasons'] == ['missing-evidence']:
                    r.update(verdict='not-required', reasons=['no mirror and no driver for this key'], category=None)
        return finish(args, results)
    finally:
        v.cleanup()


def build_parser():
    p = argparse.ArgumentParser(prog='verify.py', allow_abbrev=False)
    for name in ('head', 'base', 'title-file', 'keys', 'names', 'anchor', 'proof-dir', 'report', 'class', 'touched', 'headers'):
        p.add_argument('--' + name, dest=name.replace('-', '_') if name != 'class' else 'cls')
    p.add_argument('--profile', choices=['collect', 'prepublish', 'rehearsal', 'ready'])
    p.add_argument('--deadline-at', type=int)
    for name in ('decide', 'explain-policy', 'gate-mode', 'replay', 'deletions-only'):
        p.add_argument('--' + name, action='store_true')
    return p


def main(argv):
    args = build_parser().parse_args(argv)
    if args.explain_policy:
        return explain_policy(args)
    if args.replay and args.profile:
        usage('--replay is eval-only and is refused under --profile')
    if args.gate_mode:
        if not args.anchor:
            usage('--gate-mode needs --anchor')
        return gate_mode(args)
    for n in ('head', 'base'):
        if not re.fullmatch(r'[0-9a-f]{40}', getattr(args, n) or ''):
            usage('--%s needs 40 hex' % n)
    if args.decide:
        return decide_cmd(args)
    if not args.profile and not args.replay:
        usage('need --profile')
    return run_cmd(args)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
