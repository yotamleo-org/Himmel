#!/usr/bin/env python3
"""The launcher behind proof-launch.sh: a fired proof wake launches its read-only proof worker by code.

  proof_launch.py --bucket <b> --doc <chief doc> --workers-from <manifest>

One run, holding <b>/.proof-launch.lock (a second run exits 0):
  1. fetch the chief doc's repo, read proof_wake.fired, drop staged rows and rows an open validate-proof names, group by key;
  2. skip a key a live manifest worker holds; settle each key's earlier claims (a claim of a worker that ended with no
     validate-proof row is refired at attempt + 1, a refused or lost one retried, three attempts end in one
     proof-launch-failed notice);
  3. claim <state>/proof-launch/<KEY>-<sha12 of the bucket and the row ids>-<attempt>.json, linked into place whole, allocate a fresh N0dddd label,
     write {label, stem, doc, session} into the claim, build the entry, run gen-briefs.py (kind proof, proof_rows),
     run the launcher it wrote detached, run launch-confirm.sh, record launched | refused | lost.
Caps: PROOF_LAUNCH_MAX launches a run (2) and PROOF_LAUNCH_PER_HOUR an hour (6), the hourly count taken over every claim file
created in the last hour, archived ones included, whose outcome is launched or not yet set, taken and claimed under one lock
on the claim directory so runs for two buckets cannot both pass the cap.
Admission is headed-arm-worker.sh's own preflight; nothing here adds a copy of it.
Seams: PROOF_LAUNCH_STATE (the claim directory), PROOF_WAKE_NOW (the clock), PROOF_LAUNCH_KILL_AFTER=claim|gen-briefs|arm
(stop the run dead there, as a kill would), PROOF_LAUNCH_CONFIRM_SECS, PROOF_LAUNCH_WAIT (seconds to wait for the launcher).
Exit: 0 (also a second concurrent run), 2 usage.
"""
import argparse
import contextlib
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
LIB = HERE.parent.parent / 'lib'
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(LIB))
import proof_wake  # noqa: E402

YOUNG_SECONDS = 600
MAX_ATTEMPTS = 3
KEY_SHAPE = r'[A-Za-z][A-Za-z0-9]*-[0-9]+'
CLAIM_NAME = re.compile(r'^(' + KEY_SHAPE + r')-([0-9a-f]{12})-([0-9]+)\.json$')


def say(text):
    print(text, flush=True)


def bash_fn(script, *args, timeout=60):
    r = subprocess.run(['bash', '-c', script, '_', *args], capture_output=True, text=True, timeout=timeout)
    return r.stdout.strip() if r.returncode == 0 else ''


def doc_repo(doc):
    return bash_fn('. "$1/close-facts.sh" && doc_repo "$2"', str(HERE), doc)


def session_of(doc):
    ident = bash_fn('. "$1/worker-identity.sh" && worker_identity "$2"', str(LIB), doc)
    return ident.split('\t', 1)[1].split(',', 1)[0] if '\t' in ident else ''


def state_dir():
    seam = os.environ.get('PROOF_LAUNCH_STATE')
    return seam or bash_fn('. "$1/ticket-status.sh" && ts_state_dir', str(LIB)) + '/proof-launch'


def is_adapter(repo):
    from salus_marked import is_adapter as adapter
    return adapter(repo)


def env_int(name, default):
    value = os.environ.get(name, '')
    return int(value) if value.isdigit() and int(value) > 0 else default


def write_private(path, text):
    with os.fdopen(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), 'w') as stream:
        stream.write(text)


class Owed:
    def __init__(self, bucket):
        self.bucket = bucket

    def __call__(self, *args, metadata=None):
        p = subprocess.run(['bash', str(HERE / 'owe.sh'), *args, '--bucket', self.bucket], input=json.dumps(metadata) if metadata is not None else None,
                           text=True, capture_output=True)
        if p.returncode:
            raise ValueError('owe: ' + p.stderr.strip())
        return p.stdout.strip()

    def rows(self):
        return json.loads(self('list', '--all', '--json'))

    def notify(self, event, source, text, identity_parts):
        identity = hashlib.sha256(json.dumps([event, *identity_parts], separators=(',', ':')).encode()).hexdigest()
        return self('add', '--chief', 'chief', '--kind', 'ruling', '--text', text, '--identity', identity, '--metadata-stdin',
                    metadata=dict(actor='chief', action='notify', event=event, source_id=source, capability='notification delivery',
                                  wake='acknowledge delivery with owe close'))


class Claims:
    """<state>/proof-launch/<KEY>-<sha12>-<attempt>.json, and archive/ for the claims of closed rows. A claim keeps its creation time."""

    def __init__(self, directory):
        self.dir = Path(directory)
        (self.dir / 'archive').mkdir(parents=True, exist_ok=True)
        (self.dir / 'entries').mkdir(exist_ok=True)

    def load(self, archived=None):
        out = []
        for where, flag in ((self.dir, False), (self.dir / 'archive', True)):
            if archived is not None and archived != flag:
                continue
            for path in sorted(where.glob('*.json')):
                m = CLAIM_NAME.match(path.name)
                if not m:
                    continue
                try:
                    data = json.loads(path.read_text())
                except (OSError, ValueError):
                    continue
                out.append(dict(data, _path=path, _key=m[1], _hash=m[2], _attempt=int(m[3]), _archived=flag))
        return out

    def create(self, key, digest, attempt, data):
        path = self.dir / ('%s-%s-%d.json' % (key, digest, attempt))
        tmp = path.with_name(path.name + '.new%d' % os.getpid())
        write_private(tmp, json.dumps(data))
        try:
            os.link(tmp, path)
        finally:
            tmp.unlink()
        return path

    def save(self, claim, **fields):
        claim.update(fields)
        data = {k: v for k, v in claim.items() if not k.startswith('_')}
        tmp = claim['_path'].with_name(claim['_path'].name + '.tmp')
        tmp.unlink(missing_ok=True)
        write_private(tmp, json.dumps(data))
        os.replace(tmp, claim['_path'])

    def archive(self, claim):
        target = self.dir / 'archive' / claim['_path'].name
        os.replace(claim['_path'], target)
        claim['_path'], claim['_archived'] = target, True


def manifest_docs(manifest):
    out = subprocess.run(['bash', str(HERE / 'fleet-manifest.sh'), 'list', manifest], capture_output=True, text=True)
    return [line for line in out.stdout.splitlines() if line.strip()] if out.returncode == 0 else []


def manifest_labels(manifest):
    try:
        return {w.get('label') for w in json.load(open(manifest)).get('workers', []) if isinstance(w, dict)}
    except (OSError, ValueError, AttributeError):
        return set()


@contextlib.contextmanager
def state_lock(directory):
    fd = os.open(str(Path(directory) / '.cap.lock'), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def live_workers(manifest, refused=()):
    """(the manifest docs that are not wrapped, the ticket keys they hold), read as next-dispatchable.sh reads them.
    A doc whose launch this launcher saw refused never bound an attempt, so its pending row holds no worker."""
    import fleet_runtime
    states = fleet_runtime.WorkerStates()
    docs, keys = set(), set()
    for doc in manifest_docs(manifest):
        if states(doc) != 'wrapped' and os.path.realpath(doc) not in refused:
            docs.add(os.path.realpath(doc))
            keys.update(fleet_runtime.worker_keys(doc))
    return docs, keys


def handover_path(*args):
    """A path inside a bucket from handover-path.sh, the one place that names the sub-folders."""
    r = subprocess.run(['bash', str(HERE.parent.parent / 'lib' / 'handover-path.sh')] + list(args), capture_output=True, text=True)
    if r.returncode != 0 or not r.stdout.strip():
        raise RuntimeError('handover-path.sh %s failed: %s' % (args[0], r.stderr.strip() or 'rc=%d' % r.returncode))
    return r.stdout.rstrip('\n')


def allocate_label(bucket, manifest, claims):
    used = {c.get('label') for c in claims} | manifest_labels(manifest)
    folders = [Path(bucket), Path(handover_path('subdir', bucket, 'launch'))] + list(Path(handover_path('subdir', bucket, 'archive')).glob('*'))
    used |= {p.name[len('launch-'):-len('.sh')] for folder in folders for p in folder.glob('launch-N*.sh')}
    for n in range(10000):
        label = 'N0%04d' % n
        if label not in used:
            return label
    raise RuntimeError('no free N0dddd label')


def resolve_lost(claim, claims):
    """A claim with no recorded outcome: did its arm happen? fleet_runtime's receipts by doc, then the named session, decide."""
    import fleet_runtime
    try:
        history = [r for r in fleet_runtime.receipts(set(), [claim['doc']]).values() if r.get('doc') == claim['doc']]
        outcomes = set().union(*fleet_runtime.attempt_outcomes({r['attempt_id'] for r in history}).values())
        alive = fleet_runtime.named_session_alive(claim.get('session'), claim['doc'], time.monotonic() + 2)
    except Exception as exc:  # noqa: BLE001 - an unreadable history is "unknown", which is never a licence to arm twice
        say('proof-launch: cannot read the launch history of %s (%s); holding the claim' % (claim['doc'], exc))
        return 'wait'
    if alive or outcomes - {'refused', None}:
        claims.save(claim, outcome='launched', reason='found in the launch history')
        return 'wait'
    claims.save(claim, outcome='refused' if history else 'lost', reason='no arm was recorded for the doc')
    return 'retry'


def settle(claim, claims, now, live_docs, bound):
    outcome = claim.get('outcome')
    if outcome is None:
        if now - claim['created'] < YOUNG_SECONDS:
            return 'wait'
        return resolve_lost(claim, claims)
    if outcome == 'launched' and not claim.get('ended'):
        if os.path.realpath(claim['doc']) in live_docs or set(claim['rows']) & bound:
            return 'wait'
        claims.save(claim, ended=True, reason='the worker ended with no validate-proof row binding the rows')
    return 'retry'


def build_entry(key, label, rows, bucket, day, merged):
    ids = ' '.join(r['id'] for r in rows)
    evidence = '%s/specs/audits/%s-%s-proof-%s.md' % (bucket, key, label, day)
    return {'kind': 'proof', 'label': label, 'keys': [key], 'slug': 'proof-wake', 'branch': 'chore/%s-proof-wake-%s' % (key.lower(), label.lower()),
            'title': 'run the woken proof for %s' % key,
            'desc': 'Run each owed proof row read-only and write the evidence: %s' % '; '.join('%s: %s' % (r['id'], r['text']) for r in rows),
            'why': 'proof wake %s fired for %s' % ('/'.join(sorted({r['kind'] for r in rows})), ids),
            'prior': '%s%s' % (key, ' and its merged PRs ' + merged if merged else ''),
            'scope': 'run each row read-only, write evidence', 'scope_short': 'read-only woken proof, one evidence file',
            'writes': evidence, 'model': 'claude-sonnet-5-6', 'effort': 'medium', 'profile': 'worker-docs', 'completes': 'no',
            'proof_rows': [{'id': r['id'], 'text': r['text']} for r in rows]}


def arm(claims, claim, key, rows, ctx):
    bucket, repo, work = ctx['bucket'], ctx['repo'], ctx['work']
    entry = claims.dir / 'entries' / claim['_path'].name
    entry.write_text(json.dumps([build_entry(key, claim['label'], rows, bucket, ctx['day'], ctx['merged'].get(key, ''))]))
    argv = ['python3', str(HERE / 'gen-briefs.py'), str(entry), '--chief', ctx['chief'], '--repo', repo, '--bucket', bucket, '--base', ctx['base'],
            '--handover-root', ctx['hroot'], '--manifest', ctx['manifest'], '--work-dir', work, '--date', ctx['day']]
    gen = subprocess.run(argv, capture_output=True, text=True)
    if gen.returncode != 0 or not os.path.exists(claim['doc']):
        claims.save(claim, outcome='refused', reason=('gen-briefs: ' + ((gen.stdout + gen.stderr).strip().splitlines() or ['no output'])[-1])[:300])
        return 'refused'
    if os.environ.get('PROOF_LAUNCH_KILL_AFTER') == 'gen-briefs':
        os._exit(137)
    launcher = handover_path('launcher', bucket, claim['label'])
    started = int(proof_wake.now_epoch())
    os.makedirs(work, exist_ok=True)
    with open(os.path.join(work, claim['stem'] + '.proof-launch.out'), 'w') as out:
        proc = subprocess.Popen(['bash', launcher], stdout=out, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, start_new_session=True)
        try:
            rc = proc.wait(timeout=env_int('PROOF_LAUNCH_WAIT', 90))
        except subprocess.TimeoutExpired:
            rc = None
    if os.environ.get('PROOF_LAUNCH_KILL_AFTER') == 'arm':
        os._exit(137)
    kit = repo if not is_adapter(repo) else str(HERE.parent.parent.parent)
    confirm = subprocess.run(['bash', kit + '/scripts/handover/chief-kit/launch-confirm.sh', '--since', str(started), '--chief', 'chief', '--secs',
                              str(env_int('PROOF_LAUNCH_CONFIRM_SECS', 240)), claim['session'], os.path.join(work, claim['stem'] + '.log')],
                             capture_output=True, text=True)
    if confirm.returncode == 0:
        claims.save(claim, outcome='launched', reason=(confirm.stdout.strip().splitlines() or [''])[-1][:300])
        return 'launched'
    if rc is None:
        claims.save(claim, reason='the launcher was still running after the wait; its receipts settle the claim')
        return 'lost'
    if rc != 0:
        claims.save(claim, outcome='refused', reason='the launcher exited %s' % rc)
        return 'refused'
    claims.save(claim, outcome='lost', reason=((confirm.stderr or confirm.stdout).strip().splitlines() or ['unconfirmed'])[-1][:300])
    return 'lost'


def run(opt):
    bucket = os.path.realpath(opt.bucket)
    lock = os.open(os.path.join(bucket, '.proof-launch.lock'), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return 0
    repo = doc_repo(opt.doc)
    if not repo:
        say('PROOF-LAUNCH-SKIP no repo resolves for %s' % opt.doc)
        return 0
    # git-env-ok: both git calls here run with every GIT_* name dropped (proof_wake.GIT_CLEAN_ENV)
    try:
        fetch = subprocess.run(['git', '-C', repo, 'fetch', '--quiet', 'origin', 'main'], capture_output=True, timeout=60, env=proof_wake.GIT_CLEAN_ENV).returncode
    except (OSError, subprocess.TimeoutExpired):
        fetch = 1
    if fetch != 0:
        say('PROOF-LAUNCH-SKIP %s could not fetch origin/main' % repo)
        return 0
    base = subprocess.run(['git', '-C', repo, 'rev-parse', 'origin/main'], capture_output=True, text=True, env=proof_wake.GIT_CLEAN_ENV).stdout.strip()
    if not re.fullmatch(r'[0-9a-f]{40}', base):
        say('PROOF-LAUNCH-SKIP %s has no origin/main' % repo)
        return 0
    now = int(proof_wake.now_epoch())
    owe = Owed(bucket)
    rows = owe.rows()
    groups, failed = proof_wake.fired(rows, repo, now)
    for row_id, why in failed:
        say('read-failed %s: %s' % (row_id, why))
    claims = Claims(state_dir())
    open_ids = {r['id'] for r in rows if not r['closed']}
    bound = {ref for r in rows if r.get('action') == 'validate-proof' for ref in r.get('owed_refs', [])}
    for claim in claims.load(archived=False):
        if claim.get('bucket') == bucket and not set(claim['rows']) & open_ids:
            claims.archive(claim)
    held = proof_wake.validation_hold(rows)
    refused_docs = {os.path.realpath(c['doc']) for c in claims.load(archived=False) if c.get('bucket') == bucket and c.get('outcome') == 'refused'}
    live_docs, live_keys = live_workers(opt.workers_from, refused_docs)
    merged = {}
    for r in rows:
        if r.get('source_pr') is not None and r.get('key'):
            merged.setdefault(r['key'], []).append('#%s' % r['source_pr'])
    ctx = dict(bucket=bucket, repo=repo, base=base, chief=session_of(opt.doc), hroot=bash_fn('. "$1/handover-path.sh" && handover_root', str(LIB)),
               manifest=opt.workers_from, work=str(claims.dir / 'work'), day=str(proof_wake.today_of(now)),
               merged={k: ' '.join(sorted(set(v))) for k, v in merged.items()})
    cap_run, cap_hour = env_int('PROOF_LAUNCH_MAX', 2), env_int('PROOF_LAUNCH_PER_HOUR', 6)
    launches = 0
    for group in groups:
        key = group['key']
        if not re.fullmatch(KEY_SHAPE, str(key)):
            say('PROOF-LAUNCH-SKIP %r is not a ticket key; its rows are never launched' % (key,))
            continue
        todo = sorted((r for r in group['rows'] if not r['staged'] and r['id'] not in held), key=lambda r: int(r['id'][1:]))
        if not todo or key in live_keys:
            continue
        digest = hashlib.sha256('\n'.join([bucket] + [r['id'] for r in todo]).encode()).hexdigest()[:12]
        mine = [c for c in claims.load() if c['_key'] == key and c.get('bucket') == bucket]
        earlier = sorted((c for c in mine if c['_hash'] == digest), key=lambda c: c['_attempt'])
        others = [c for c in mine if c['_hash'] != digest and not c['_archived']]
        if any(settle(c, claims, now, live_docs, bound) == 'wait' for c in others):
            continue
        if earlier and settle(earlier[-1], claims, now, live_docs, bound) == 'wait':
            continue
        if len(earlier) >= MAX_ATTEMPTS:
            owe.notify('proof-launch-failed', todo[0]['id'], '%s: the proof launch for %s failed %d times (last: %s); no further attempt until the row set changes'
                       % (key, ' '.join(r['id'] for r in todo), len(earlier), earlier[-1].get('reason', '')), [key, digest])
            continue
        with state_lock(claims.dir):
            stamp = int(proof_wake.now_epoch())
            hour = sum(1 for c in claims.load() if stamp - c['created'] <= 3600 and c.get('outcome') in (None, 'launched'))
            if launches >= cap_run or hour >= cap_hour:
                continue
            label = allocate_label(bucket, opt.workers_from, claims.load())
            stem = '%s-%s-proof-wake-%s' % (key, label, ctx['day'])
            data = dict(bucket=bucket, key=key, rows=[r['id'] for r in todo], attempt=len(earlier) + 1, created=stamp, label=label, stem=stem,
                        doc=os.path.join(bucket, stem + '.md'), session=stem, outcome=None)
            path = claims.create(key, digest, len(earlier) + 1, data)
        claim = dict(data, _path=path, _key=key, _hash=digest, _attempt=len(earlier) + 1, _archived=False)
        if os.environ.get('PROOF_LAUNCH_KILL_AFTER') == 'claim':
            os._exit(137)
        launches += 1
        os.makedirs(os.path.join(bucket, 'specs', 'audits'), exist_ok=True)
        outcome = arm(claims, claim, key, todo, ctx)
        say('DUTY-RAN proof-launch %s %s rows=%s rc=%d' % (key, label, ','.join(r['id'] for r in todo), 0 if outcome == 'launched' else 1))
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--bucket', required=True)
    parser.add_argument('--doc', required=True)
    parser.add_argument('--workers-from', required=True)
    opt = parser.parse_args(argv)
    if not os.path.isdir(opt.bucket) or not os.path.isfile(opt.doc):
        print('proof-launch: --bucket must be a directory and --doc a file', file=sys.stderr)
        return 2
    return run(opt)


if __name__ == '__main__':
    sys.exit(main())
