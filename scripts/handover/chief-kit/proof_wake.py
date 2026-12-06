#!/usr/bin/env python3
"""The one owner of "is this owed row a proof row", the wake grammar and the wrap decision.

  proof_wake.py is-proof-row                      stdin: one ledger row as JSON; exit 0 a proof row, 1 not
  proof_wake.py check --bucket <b> --doc <worker doc> --spool <f> --repo <owner/name> (--pr <n> --merge-sha <sha> --merge-ts <iso>)...
                      [--bullet-text <f>] [--pull --label <l>] [--backstop]
      the wrap decision for the merged PRs of a worker doc: exit 0 every proof row the merges own has run, has a live wake of a
      kind in WAKE_KINDS (not now), or is staged for an outside actor, and every proof owed line of their bodies has its row;
      12 something blocks (BLOCKING lines on stderr); 13 an input or gh could not be read
  proof_wake.py pull --bucket <b> --key <KEY> --pr <n> --label <l> --spool <f> [--chief <c>] [--rebuild-from-body --repo <owner/name>]
      drains the spooled owed rows of that ticket and merge into the bucket's ledger (each with its source_pr, and the
      source_label of the pull), after rebuilding, with --rebuild-from-body, any proof owed line of the PR body that has
      no row; prints the ids it added; exit 0, or 13 when an input is missing or gh cannot be read
  proof_wake.py proof-row-ids                     stdin: `owe.sh list --json`; prints the id of each open proof row, one per line
  proof_wake.py rewake-plan --ledger <owed.jsonl> --id <oN> --wake <kind[:arg]> --reason <text> --now <epoch>
                            [--since-sha <sha> --since-ts <iso>] [--expect-text-sha <sha>]
      prints the new id, then the ledger lines `owe.sh rewake` appends (the add, then the close; none on a replay
      that already finished); exit 0 planned, 1 the old row is unknown or already settled, 2 refused

  proof_wake.py sweep --bucket <b> --repo <dir> (--dry-run | --apply <tsv>)
      the one-time sweep of the legacy open proof rows. --dry-run prints one TSV row per open proof row, no header:
      id, key, disposition (now | wake | staged | unparsed), arg (date:<d> on wake, the need on staged), reason, text-sha.
      --apply runs one `owe.sh rewake --expect-text-sha` per now or wake row (a wake row also gets --since-sha origin/main and
      --since-ts of the apply); a row that changed or settled since the TSV is skipped; exit 0, 2 a malformed TSV, 13 an input unread, or an owe.sh rewake that exited 3 or more (1 and 2 are skips)

A proof row is `kind: proof` with no `action`, or `kind: step` with `actor: proof`. Every other surface
(owe.sh close, owed-events.py, proof-validate.py, wrap-subtree-check.sh) asks this module.
"""
import argparse
import datetime
import shlex
import time
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys

HERE = Path(__file__).resolve().parent
LIB = HERE.parent.parent / 'lib'
WAKE_KINDS = ('date', 'merged', 'merges', 'run', 'load')
ALL_KINDS = ('now', 'date', 'merged', 'merges', 'run', 'load')
ARG_FORMS = {'date': (r'\d{4}-\d{2}-\d{2}', 'a YYYY-MM-DD date'), 'merged': (r'[A-Za-z][A-Za-z0-9]*-[0-9]+', 'a ticket key'),
             'merges': (r'[1-9][0-9]*', 'a count of 1 or more'), 'load': (r'[1-9][0-9]*', 'a load level of 1 or more'),
             'run': (r'[A-Za-z0-9][A-Za-z0-9._-]*\.ya?ml', 'a workflow file name under .github/workflows/')}
WINDOW_DAYS = 14
MAX_ATTEMPT = 3
COPIED = ('kind', 'key', 'text', 'actor', 'action', 'wake', 'source_label', 'source_pr', 'capability', 'chief')
ISO_TS = re.compile(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$')
SHA40 = re.compile(r'^[0-9a-f]{40}$')
DAY = re.compile(r'^\d{4}-\d{2}-\d{2}$')


class Refused(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def is_proof_row(row):
    kind = row.get('kind')
    return (kind == 'proof' and not row.get('action')) or (kind == 'step' and row.get('actor') == 'proof')


def iso(epoch):
    return datetime.datetime.fromtimestamp(epoch, datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def parse_day(text):
    if not DAY.match(text):
        raise ValueError(text)
    return datetime.date.fromisoformat(text)


def validate_wake(wake):
    if not isinstance(wake, dict):
        return 'proof_wake is not an object'
    kind = wake.get('kind')
    if kind not in ALL_KINDS:
        return 'proof_wake kind %r is not one of %s' % (kind, ', '.join(ALL_KINDS))
    if not isinstance(wake.get('reason'), str) or not wake['reason'].strip():
        return 'proof_wake needs a reason'
    if not isinstance(wake.get('attempt'), int) or isinstance(wake['attempt'], bool) or not 1 <= wake['attempt'] <= MAX_ATTEMPT:
        return 'proof_wake attempt is 1 to %d' % MAX_ATTEMPT
    if not isinstance(wake.get('origin_ts'), str) or not ISO_TS.match(wake['origin_ts']):
        return 'proof_wake origin_ts is a UTC ISO time'
    if kind != 'now':
        since = wake.get('since')
        if not (isinstance(since, dict) and isinstance(since.get('sha'), str) and SHA40.match(since['sha'])
                and isinstance(since.get('ts'), str) and ISO_TS.match(since['ts'])):
            return 'proof_wake since needs a 40-hex sha and a UTC ISO time'
        if not isinstance(wake.get('expires'), str) or not DAY.match(wake['expires']):
            return 'proof_wake expires is a YYYY-MM-DD date'
    if kind != 'now' and not arg_ok(kind, wake.get('arg')):
        return 'proof_wake %s arg is %s' % (kind, ARG_FORMS[kind][1])
    return None


def arg_ok(kind, arg):
    return isinstance(arg, str) and re.fullmatch(ARG_FORMS[kind][0], arg) is not None


def _owner(row, label):
    if row.get('source_pr') is not None:
        return ('pr', row['source_pr'])
    m = re.fullmatch(r'complete the accepted PR #(\d+) remainder', str(row.get('wake', '')))
    if m:
        return ('pr', int(m.group(1)))
    if label and row.get('source_label') == label:
        return ('label', label)
    return None


def replaced_ids(rows):
    return {r['rewake_of'] for r in rows if r.get('rewake_of') and is_proof_row(r) and isinstance(r.get('proof_wake'), dict)}


LEDGER_PREFIX = re.compile(r'^[A-Za-z][A-Za-z0-9]*-[0-9]+ PR #[0-9]+: ')


def holds_line(row_text, line):
    return row_text == line or LEDGER_PREFIX.sub('', row_text, count=1) == line


def owned(rows, pr, label=None):
    proof = [r for r in rows if is_proof_row(r)]
    replaced = replaced_ids(rows)
    mine = []
    for row in proof:
        owner = _owner(row, label)
        if owner and (owner == ('pr', pr) or owner[0] == 'label') and row['id'] not in replaced:
            mine.append(row)
    have ={r['id'] for r in mine}
    grew = True
    while grew:
        grew = False
        for row in proof:
            if row['id'] in have:
                continue
            woken = isinstance(row.get('proof_wake'), dict)
            if any(r.get('superseded_by') == row['id'] or (woken and row.get('rewake_of') == r['id']) for r in mine):
                have.add(row['id'])
                mine.append(row)
                grew = True
    return [r for r in mine if r['id'] not in replaced]


class GhUnreadable(Exception):
    pass


_SPENT = [0.0]


def bounded(cmd, timeout, stdin=None, env=None, cwd=None):
    """Run cmd for at most timeout seconds; PROOF_WAKE_BUDGET caps the seconds all such reads of one process may spend together."""
    try:
        left = max(0.0, float(os.environ['PROOF_WAKE_BUDGET']) - _SPENT[0])
    except (KeyError, ValueError):
        left = None
    if left is not None:
        if left <= 0:
            raise GhUnreadable('the read budget of this pass is spent: %s' % ' '.join(cmd[:4]))
        timeout = min(timeout, left)
    began = time.monotonic()
    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE if stdin is not None else subprocess.DEVNULL, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True, start_new_session=True, env=env, cwd=cwd)
    try:
        out, _ = proc.communicate(stdin, timeout=timeout)
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, signal.SIGKILL)
        proc.communicate()
        raise GhUnreadable('timed out after %ss: %s' % (timeout, ' '.join(cmd[:4]))) from None
    finally:
        _SPENT[0] += time.monotonic() - began
    return proc.returncode, out


def gh_bound():
    value = os.environ.get('PROOF_WAKE_GH_TIMEOUT', '30')
    m = re.fullmatch(r'([0-9]+(?:\.[0-9]+)?)s?', value)
    return float(m.group(1)) if m and float(m.group(1)) > 0 else 30.0


def pr_body(repo, pr):
    gh = os.environ.get('PROOF_WAKE_GH') or str(LIB / 'gh-read.sh')
    try:
        rc, out = bounded([gh, 'pr', 'view', str(pr), '--repo', repo, '--json', 'body', '-q', '.body'], gh_bound(),
                          env={**os.environ, 'GH_READ_QUIET': '1'})
    except OSError as exc:
        raise GhUnreadable(str(exc)) from None
    if rc != 0:
        raise GhUnreadable('gh could not read PR #%s of %s' % (pr, repo))
    return out


def proof_owed_lines(body, key):
    rc, out = bounded(['python3', '-I', str(LIB / 'pr_remainder.py'), '--owed-lines', key], gh_bound(), stdin=body)
    if rc != 0:
        raise GhUnreadable('pr_remainder.py could not read the PR body')
    lines = [l.split('\t', 3) for l in out.split('\n') if l.strip()]
    return [f for f in lines if len(f) == 4 and f[0] == 'proof']


def load_events():
    spec = importlib.util.spec_from_file_location('owed_events', HERE / 'owed-events.py')
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def handover_root():
    r = subprocess.run(['bash', '-c', '. "$1" && handover_root', '_', str(LIB / 'handover-path.sh')], capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else ''


def make_owe(bucket):
    def owe(*args, metadata=None):
        p = subprocess.run(['bash', str(HERE / 'owe.sh'), *args, '--bucket', bucket],
                           input=json.dumps(metadata) if metadata is not None else None, text=True, capture_output=True)
        if p.returncode:
            raise ValueError('owe: ' + p.stderr.strip())
        return p.stdout.strip()
    return owe


class Unreadable(Exception):
    pass


def pull(bucket, key, pr, label, spool, chief='', rebuild=False, repo=''):
    project = key.split('-')[0] if re.fullmatch(r'[A-Za-z][A-Za-z0-9]*-[0-9]+', key or '') else ''
    root = handover_root()
    if not (spool and project and label and root and bucket and os.path.isdir(bucket)):
        raise Unreadable('pull needs a spool, a ticket key, a label, a handover root and a bucket')
    real_bucket, real_root = os.path.realpath(bucket), os.path.realpath(root)
    if os.path.commonpath([real_bucket, real_root]) != real_root:
        raise Unreadable('the bucket %s is outside the handover root %s' % (bucket, root))
    chief = chief or 'worker:' + label
    events = load_events()
    owe = make_owe(bucket)
    before = {r['id'] for r in json.loads(owe('list', '--all', '--json'))}
    if rebuild:
        if not repo:
            raise Unreadable('--rebuild-from-body needs --repo')
        try:
            lines = proof_owed_lines(pr_body(repo, pr), key)
        except GhUnreadable as exc:
            raise Unreadable(str(exc)) from None
        have = [r['text'] for r in owned(json.loads(owe('list', '--all', '--json')), pr, label)]
        missing = [f for f in lines if not any(holds_line(text, f[3]) for text in have)]
        if missing:
            rc, _ = bounded(['python3', '-I', str(HERE / 'owed-events.py'), 'spool', '--spool', spool, '--key', key, '--pr', str(pr),
                             '--repo', repo], 30, stdin=''.join('\t'.join(f) + '\n' for f in missing))
            if rc != 0:
                raise Unreadable('the spool %s could not be written' % spool)
    bad = events.drain(owe, bucket, spool, project, chief, root, key=key, pr=pr, label=label)
    if bad:
        raise Unreadable('the spool %s holds a record that could not be read or claimed' % spool)
    after = json.loads(owe('list', '--all', '--json'))
    have_identity = {r.get('identity') for r in after}
    try:
        data = open(spool, 'rb').read() if os.path.exists(spool) else b''
    except OSError as exc:
        raise Unreadable(str(exc)) from None
    for _, line in events.spool_lines(data):
        row = events.spool_row(line) if line.strip() else None
        if row and row['kind'] == 'owed' and row['key'] == key and row['pr'] == pr and row['identity'] not in have_identity:
            raise Unreadable('the spooled owed line %s of PR #%s could not be added to the ledger' % (row['identity'][:12], pr))
    return [r['id'] for r in after if r['id'] not in before]


def validation_hold(rows):
    return {ref for r in rows if r.get('action') == 'validate-proof' and not r.get('closed') for ref in r.get('owed_refs', [])}


def worker_label(doc):
    r = subprocess.run(['bash', '-c', '. "$1" && worker_label "$2"', '_', str(LIB / 'worker-identity.sh'), doc], capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else ''


def chief_of(doc_text):
    m = re.search(r'your chief is \*\*`?([A-Za-z0-9._-]+)`?\*\*', doc_text)
    return m.group(1) if m else ''


def now_epoch():
    try:
        return int(os.environ['PROOF_WAKE_NOW'])
    except (KeyError, ValueError):
        return int(time.time())


NOTICE_EVENTS = ('proof-wake-expired', 'proof-launch-failed')
LAUNCH_FAILED_IDS = re.compile(r'the proof launch for ((?:o[1-9][0-9]*(?: |(?= failed)))+) failed')


def noticed_ids(rows):
    ids = set()
    for row in rows:
        if row.get('action') != 'notify' or row.get('event') not in NOTICE_EVENTS:
            continue
        ids.add(row.get('source_id'))
        if row['event'] == 'proof-launch-failed':
            m = LAUNCH_FAILED_IDS.search(row.get('text', ''))
            ids.update(m.group(1).split() if m else [])
    return ids


def row_passes(row, today, backstop, noticed=frozenset()):
    wake = row.get('proof_wake')
    if isinstance(wake, dict) and validate_wake(wake) is None:
        expired = bool(wake.get('expires')) and today > parse_day(wake['expires'])
        if wake['kind'] in WAKE_KINDS and not expired and wake['attempt'] <= MAX_ATTEMPT:
            return True
        if backstop and wake['kind'] == 'now' and wake['reason'].startswith('escaped the wrap gate'):
            return True
        if backstop and (expired or wake['attempt'] >= MAX_ATTEMPT) and row.get('id') in noticed:
            return True
    staging = load_staging()
    return any(who in ('operator', 'vm', 'mac') for _, who, _ in staging.needs_for_row(row.get('text', ''), ''))


def load_staging():
    spec = importlib.util.spec_from_file_location('proof_staging', HERE / 'proof_staging.py')
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def check(bucket, doc, prs, spool, repo, bullet_text='', pull_label='', backstop=False):
    label = worker_label(doc)
    if not re.fullmatch(r'N[0-9]+[a-z]*', label) or not prs:
        return 0, []
    m = re.match(r'[A-Za-z][A-Za-z0-9]*-[0-9]+', os.path.basename(doc))
    key = m.group(0) if m else ''
    if not (key and repo and spool and os.path.isdir(bucket)):
        return 13, ['check needs a worker doc named for its ticket, --repo, --spool and a bucket']
    today = datetime.datetime.fromtimestamp(now_epoch(), datetime.timezone.utc).date()
    try:
        doc_text = open(doc, encoding='utf-8', errors='replace').read()
    except OSError as exc:
        return 13, ['cannot read %s: %s' % (doc, exc)]
    out = []
    try:
        if pull_label:
            for pr, _, _ in prs:
                pull(bucket, key, pr, pull_label, spool, chief_of(doc_text), rebuild=True, repo=repo)
        owe = make_owe(bucket)
        rows = json.loads(owe('list', '--all', '--json'))
        merges = {pr: (sha, ts) for pr, sha, ts in prs}
        mine, seen = [], set()
        for pr, _, _ in prs:
            for row in owned(rows, pr, label):
                if row['id'] not in seen:
                    seen.add(row['id'])
                    mine.append(row)
        by_id = {r['id']: r for r in rows}
        mine_ids = set(seen)
        for row in mine:
            walked = {row['id']}
            while row.get('rewake_of') in by_id:
                row = by_id[row['rewake_of']]
                if row['id'] in walked:
                    raise Unreadable('the rewake_of chain of %s loops back to %s' % (mine[0]['id'], row['id']))
                walked.add(row['id'])
                mine_ids.add(row['id'])
        sha0, ts0 = prs[0][1], prs[0][2]
        noticed = noticed_ids(rows)
        for row in mine:
            if row.get('closed') or row_passes(row, today, backstop, noticed):
                continue
            sha, ts = merges.get(row.get('source_pr'), (sha0, ts0))
            out.append('BLOCKING %s %s %s' % (row['id'], row.get('key', ''), row.get('text', '')))
            out.append('  run it: owe.sh close --bucket %s --id %s --key %s --proof-result PASS|FAIL --proof-artifact <path|doc:line> --ticket %s'
                       % (shlex.quote(bucket), shlex.quote(row['id']), shlex.quote(key), shlex.quote(key)))
            out.append('  or name what it waits on: owe.sh rewake --bucket %s --id %s --wake date:%s --reason %s --since-sha %s --since-ts %s'
                       % (shlex.quote(bucket), shlex.quote(row['id']), today + datetime.timedelta(days=7), shlex.quote('why it cannot run now'),
                          shlex.quote(sha), shlex.quote(ts)))
        superseded = replaced_ids(rows)
        for row in rows:
            if is_proof_row(row) and not row.get('closed') and row['id'] not in seen and str(row.get('key', '')).upper() == key.upper() \
                    and row['id'] not in superseded:
                out.append('ALSO-OPEN %s %s %s' % (row['id'], row.get('key', ''), row.get('text', '')))
        for pr, _, _ in prs:
            have = [r.get('text', '') for r in owned(rows, pr, label)]
            for _, _, _, text in proof_owed_lines(pr_body(repo, pr), key):
                if not any(holds_line(t, text) for t in have):
                    out.append('BLOCKING owed line not in the ledger: %s' % text)
                    out.append('  rebuild it: proof_wake.py pull --rebuild-from-body --bucket %s --key %s --pr %s --label %s --repo %s --spool %s'
                               % (shlex.quote(bucket), key, pr, label, repo, shlex.quote(spool)))
        if not pull_label and os.path.exists(spool):
            events = load_events()
            ledger_identity = {r.get('identity') for r in rows}
            for _, line in events.spool_lines(open(spool, 'rb').read()):
                srow = events.spool_row(line) if line.strip() else None
                if line.strip() and srow is None:
                    raise Unreadable('the spool %s holds a record that could not be read' % spool)
                if srow and srow['kind'] == 'owed' and srow['key'] == key and srow['pr'] in merges and srow['identity'] not in ledger_identity:
                    out.append('BLOCKING spool:%s %s' % (srow['identity'][:12], srow['text']))
                    out.append('  pull it: proof_wake.py pull --bucket %s --key %s --pr %s --label %s --spool %s'
                               % (shlex.quote(bucket), key, srow['pr'], label, shlex.quote(spool)))
        if bullet_text:
            bullet = open(bullet_text, encoding='utf-8', errors='replace').read()
            for clause in re.split(r'(?i)owed[ \t]*(?:\u2192|->)', bullet)[1:]:
                if not set(re.findall(r'\bo[1-9][0-9]*\b', clause)) & mine_ids:
                    out.append('BLOCKING the bullet says owed with no owned row id: %s' % ' '.join(clause.split())[:80])
                    out.append('  write the owed proof as a ledger row: run it or owe.sh rewake, and name its id (o<n>) after owed')
    except (Unreadable, GhUnreadable, ValueError, OSError, KeyError) as exc:
        return 13, ['cannot read the state of the wrap: %s' % exc]
    return (12 if any(l.startswith('BLOCKING') for l in out) else 0), out


class ReadFailed(Exception):
    pass


def valid_wake(row):
    wake = row.get('proof_wake')
    return wake if isinstance(wake, dict) and validate_wake(wake) is None else None


def staged_needs(row):
    return [(name, who) for name, who, _ in load_staging().needs_for_row(row.get('text', ''), '') if who in ('operator', 'vm', 'mac')]


def open_proof_rows(rows):
    replaced = replaced_ids(rows)
    return [r for r in rows if is_proof_row(r) and not r.get('closed') and r['id'] not in replaced]


def launchable(row):
    return valid_wake(row) is not None or row.get('source_pr') is not None


# git-env-ok: every GIT_* name is dropped from the environment the child git gets
GIT_CLEAN_ENV = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}


def git_out(repo, *args):
    rc, out = bounded([os.environ.get('PROOF_WAKE_GIT', 'git'), '-C', repo, *args], gh_bound(), env=GIT_CLEAN_ENV)
    return rc, out


def first_parent_subjects(repo, since_sha):
    try:
        rc, out = git_out(repo, 'log', '--first-parent', '--format=%s', since_sha + '..origin/main')
    except (OSError, GhUnreadable) as exc:
        raise ReadFailed(str(exc)) from None
    if rc != 0:
        raise ReadFailed('git could not read %s..origin/main in %s' % (since_sha[:12], repo))
    return out.split('\n')


def run_fired(repo, workflow, since):
    gh = os.environ.get('PROOF_WAKE_GH') or str(LIB / 'gh-read.sh')
    try:
        rc, out = bounded([gh, 'run', 'list', '--workflow', workflow, '--branch', 'main', '--status', 'completed', '--created',
                           '>=' + since['ts'], '--json', 'createdAt,headSha,conclusion'], gh_bound(), env={**os.environ, 'GH_READ_QUIET': '1'}, cwd=repo)
        runs = json.loads(out) if rc == 0 else None
    except (OSError, GhUnreadable, ValueError) as exc:
        raise ReadFailed(str(exc)) from None
    if not isinstance(runs, list):
        raise ReadFailed('gh could not list the runs of %s' % workflow)
    for run in runs:
        head = run.get('headSha') if isinstance(run, dict) else None
        if not (isinstance(head, str) and SHA40.match(head)):
            continue
        try:
            rc = git_out(repo, 'merge-base', '--is-ancestor', since['sha'], head)[0]
        except (OSError, GhUnreadable) as exc:
            raise ReadFailed(str(exc)) from None
        if rc == 0:
            return True
    return False


def load_level():
    seam = os.environ.get('PROOF_WAKE_LOADAVG')
    try:
        return float(seam) if seam else os.getloadavg()[0]
    except (ValueError, OSError) as exc:
        raise ReadFailed('the load average could not be read: %s' % exc) from None


def wake_fired(wake, repo, today):
    kind, arg = wake['kind'], wake.get('arg', '')
    if kind == 'now':
        return True
    if kind == 'date':
        try:
            return today >= parse_day(arg)
        except ValueError:
            raise ReadFailed('the wake date %r is not a calendar day' % arg) from None
    if kind == 'load':
        return load_level() >= int(arg)
    if not repo:
        return False
    if kind == 'merged':
        return any('[%s]' % arg in subject for subject in first_parent_subjects(repo, wake['since']['sha']))
    if kind == 'merges':
        return sum(1 for subject in first_parent_subjects(repo, wake['since']['sha']) if re.search(r'\(#[0-9]+\)\s*$', subject)) >= int(arg)
    return run_fired(repo, arg, wake['since'])


def row_fired(row, repo, today):
    wake = valid_wake(row)
    if wake:
        return wake_fired(wake, repo, today)
    due = row.get('due', '')
    try:
        return row.get('source_pr') is not None and DAY.match(str(due)) is not None and today >= parse_day(due)
    except ValueError:
        raise ReadFailed('the due date %r is not a calendar day' % due) from None


def today_of(now):
    return datetime.datetime.fromtimestamp(now, datetime.timezone.utc).date()


def fired(rows, repo, now):
    """The launchable open proof rows whose wake fired, grouped by key, and the readers that failed: ([group], [(id, why)])."""
    today = today_of(now)
    by_key, failed = {}, []
    for row in open_proof_rows(rows):
        if not row.get('key') or not launchable(row):
            continue
        try:
            if not row_fired(row, repo, today):
                continue
        except ReadFailed as exc:
            failed.append((row['id'], str(exc)))
            continue
        wake = valid_wake(row)
        by_key.setdefault(row['key'], []).append({'id': row['id'], 'text': row.get('text', ''), 'kind': wake['kind'] if wake else 'date',
                                                  'staged': bool(staged_needs(row))})
    return [{'key': k, 'kind': ','.join(sorted({r['kind'] for r in v})), 'rows': v} for k, v in sorted(by_key.items())], failed


def expired(rows, now, fired_ids=()):
    """Open rows holding a wake that ran out of its window, was never fired and so far gave no launch."""
    today = today_of(now)
    out = []
    for row in open_proof_rows(rows):
        wake = valid_wake(row)
        if wake and wake['kind'] != 'now' and today > parse_day(wake['expires']) and row['id'] not in fired_ids:
            out.append(row)
    return out


def staged(rows):
    """[(row, need, who)] for each open proof row a staging need holds back from the launcher."""
    return [(row, name, who) for row in open_proof_rows(rows) for name, who in staged_needs(row)[:1]]


def settled_closes(closes, now):
    return [ref for ref, c in closes.items() if now - int(c.get('epoch', 0)) <= 86400 and not str(c.get('key', '')).startswith(('rewake:', 'validated:'))]


def unwoken(adds, closes, now):
    replaced = replaced_ids(adds)
    return sum(1 for r in adds if is_proof_row(r) and r['id'] not in closes and r['id'] not in replaced and r.get('source_pr') is not None
               and now - int(r.get('epoch', now)) > 86400 and valid_wake(r) is None and not staged_needs(r))


def escaped(adds, now):
    return sum(1 for r in adds if (valid_wake(r) or {}).get('kind') == 'now' and valid_wake(r)['reason'].startswith('escaped the wrap gate')
               and now - int(r.get('epoch', 0)) <= 86400)


def dated(adds, closes, now):
    sourced = {r['id']: r for r in adds if is_proof_row(r) and r.get('source_pr') is not None}
    woken = [r for r in sourced.values() if r.get('rewake_of') and valid_wake(r) and now - int(r.get('epoch', 0)) <= 86400]
    ran = [ref for ref in settled_closes(closes, now) if ref in sourced]
    return '%d/%d' % (sum(1 for r in woken if valid_wake(r)['kind'] == 'date'), len(woken) + len(ran))


def read_ledger(path):
    adds, closes = [], {}
    with open(path, encoding='utf-8') as stream:
        for line in stream:
            if not line.strip():
                continue
            row = json.loads(line)
            if row.get('op') == 'add':
                adds.append(row)
            elif row.get('op') == 'close':
                closes.setdefault(row['ref'], row)
    return adds, closes


def rewake_plan(adds, closes, old_id, wake, reason, now, since_sha='', since_ts='', expect_text_sha=''):
    kind, sep, arg = wake.partition(':')
    if kind not in ALL_KINDS:
        raise Refused(2, "rewake kind '%s' is not a wake kind (%s)" % (kind, ', '.join(ALL_KINDS)))
    if kind != 'now' and kind not in WAKE_KINDS:
        raise Refused(2, "rewake kind '%s' is not allowed yet (allowed: now, %s)" % (kind, ', '.join(WAKE_KINDS)))
    if kind == 'now' and (sep or arg):
        raise Refused(2, 'rewake now takes no arg')
    if kind != 'now' and not arg_ok(kind, arg):
        raise Refused(2, "rewake %s needs %s as its arg, not '%s'" % (kind, ARG_FORMS[kind][1], arg))
    if kind == 'date':
        try:
            wake_day = parse_day(arg)
        except ValueError:
            raise Refused(2, "rewake date needs a YYYY-MM-DD arg, not '%s'" % arg) from None
    if not reason.strip():
        raise Refused(2, 'rewake needs a non-empty --reason')
    old = next((r for r in adds if r['id'] == old_id), None)
    if old is None:
        raise Refused(1, "no row '%s'" % old_id)
    if not is_proof_row(old):
        raise Refused(2, "row %s is not a proof row; only a proof row has a wake" % old_id)
    identity = hashlib.sha256('\n'.join([old_id, kind, arg]).encode()).hexdigest()
    successors = [r for r in adds if r.get('rewake_of') == old_id and isinstance(r.get('proof_wake'), dict)]
    same = next((r for r in successors if r.get('identity') == identity), None)
    closed = closes.get(old_id)
    if same is not None:
        if closed is None:
            return same['id'], [json.dumps({'op': 'close', 'ref': old_id, 'ts': iso(now), 'epoch': now, 'chief': old.get('chief', ''),
                                            'key': 'rewake:' + same['id']}, ensure_ascii=False, separators=(',', ':'))]
        if closed.get('key') == 'rewake:' + same['id']:
            return same['id'], []
        raise Refused(1, 'row %s is already closed (%s); its rewake successor is %s' % (old_id, closed.get('key', ''), same['id']))
    if closed is not None:
        named = closed['key'][len('rewake:'):] if str(closed.get('key', '')).startswith('rewake:') else ''
        raise Refused(1, 'row %s is already closed%s' % (old_id, ' by a different rewake; its successor is ' + named if named else ''))
    if successors:
        raise Refused(1, 'row %s already has the rewake successor %s with another kind or arg; settle that row instead' % (old_id, successors[0]['id']))
    if expect_text_sha and hashlib.sha256(old['text'].encode()).hexdigest() != expect_text_sha:
        raise Refused(2, "the text of row %s changed since the expected sha" % old_id)
    prior = old.get('proof_wake') if isinstance(old.get('proof_wake'), dict) else {}
    attempt = int(prior.get('attempt', 0)) + 1
    if attempt > MAX_ATTEMPT:
        raise Refused(2, 'row %s is at rewake attempt %d: the most is %d' % (old_id, attempt - 1, MAX_ATTEMPT))
    since = prior.get('since')
    if not since and (since_sha or since_ts):
        try:
            datetime.datetime.strptime(since_ts, '%Y-%m-%dT%H:%M:%SZ')
            valid_since = bool(SHA40.match(since_sha)) and bool(ISO_TS.match(since_ts))
        except ValueError:
            valid_since = False
        if not valid_since:
            raise Refused(2, '--since-sha is a 40-hex sha and --since-ts a real UTC time (YYYY-MM-DDTHH:MM:SSZ)')
        since = {'sha': since_sha, 'ts': since_ts}
    if kind != 'now' and not since:
        raise Refused(2, 'rewake %s needs --since-sha and --since-ts on a first wake' % kind)
    origin_ts = prior.get('origin_ts') or iso(now)
    today = datetime.datetime.fromtimestamp(now, datetime.timezone.utc).date()
    new_wake = {'kind': kind, 'reason': reason, 'origin_ts': origin_ts, 'attempt': attempt}
    if kind == 'now':
        due = str(today)
    else:
        expires = parse_day(origin_ts[:10]) + datetime.timedelta(days=WINDOW_DAYS)
        if kind == 'date':
            if wake_day <= today:
                raise Refused(2, 'rewake date %s is in the past or today (today is %s)' % (arg, today))
            if wake_day > expires:
                raise Refused(2, 'rewake date %s is beyond the wake window (it ends %s, 14 days after the first wake)' % (arg, expires))
        elif expires < today:
            raise Refused(2, 'rewake %s: the wake window ended %s, 14 days after the first wake' % (kind, expires))
        new_wake.update(arg=arg, expires=str(expires))
        due = arg if kind == 'date' else str(expires)
    if since:
        new_wake['since'] = since
    problem = validate_wake(new_wake)
    if problem:
        raise Refused(2, problem)
    new_id = 'o%d' % (len(adds) + 1)
    row = {'op': 'add', 'id': new_id, 'ts': iso(now), 'epoch': now}
    row.update({f: old[f] for f in COPIED if f in old})
    row.update(identity=identity, proof_wake=new_wake, due=due, rewake_of=old_id)
    close = {'op': 'close', 'ref': old_id, 'ts': iso(now), 'epoch': now, 'chief': old.get('chief', ''), 'key': 'rewake:' + new_id}
    dump = lambda r: json.dumps(r, ensure_ascii=False, separators=(',', ':'))
    return new_id, [dump(row), dump(close)]


SWEEP_COLS = ('id', 'key', 'disposition', 'arg', 'reason', 'text-sha')
SWEEP_DISPOSITIONS = ('now', 'wake', 'staged', 'unparsed')
SPELLED = 'one|two|three|four|five|six|seven|eight|nine|ten|twelve'
WINDOW_WORD = re.compile(r'(?i)\b(?:next|nightly|weekly|consecutive|first dispatch|24 ?h)\b|\b(?:after|not before|once)\s+\d{4}-\d{2}-\d{2}\b'
                         r'|\b(?:\d+|%s)[\s-]+(?:\w+[\s-]+){0,2}(?:h|hours?|days?|weeks?|merges?|runs?)\b' % SPELLED)
EVENT_WORD = re.compile(r'(?i)\bnext\b')
BY_DAY = re.compile(r'\b(?:by|after|not before|once)\s+(\d{4}-\d{2}-\d{2})\b', re.I)
ANY_DAY = re.compile(r'\d{4}-\d{2}-\d{2}')
SWEEP_ID = re.compile(r'^o[1-9][0-9]*$')
SHA256 = re.compile(r'^[0-9a-f]{64}$')


def real_day(text):
    try:
        parse_day(text)
    except ValueError:
        return False
    return True


def one_line(text):
    return ' '.join(str(text).split())


def window_end(row):
    text = row.get('text', '')
    named = set(BY_DAY.findall(text)) if len(set(ANY_DAY.findall(text))) <= 1 else set()
    for day in (named if len(named) == 1 else [row.get('due', '')]):
        try:
            return parse_day(str(day))
        except ValueError:
            continue
    return None


def sweep_disposition(row, today):
    if not str(row.get('key') or '').strip():
        return 'unparsed', '', 'the row has no ticket key'
    if valid_wake(row):
        return 'unparsed', '', 'the row already holds a wake; the sweep never rewakes it'
    needs = staged_needs(row)
    if needs:
        return 'staged', needs[0][0], 'it needs %s' % needs[0][1]
    text = row.get('text', '')
    if not WINDOW_WORD.search(text):
        return 'now', '', 'its text names no wait'
    end = window_end(row)
    if end is not None and end <= today:
        return 'now', '', 'its window ended %s' % end
    if end is not None:
        if end - today <= datetime.timedelta(days=WINDOW_DAYS):
            return 'wake', 'date:%s' % end, 'its window runs to %s' % end
        return 'unparsed', '', 'its window ends %s, more than %d days out' % (end, WINDOW_DAYS)
    if len(set(ANY_DAY.findall(text))) > 1:
        return 'unparsed', '', 'it names several dates and no due'
    if EVENT_WORD.search(text):
        return 'now', '', 'it names an event that may already have happened'
    return 'unparsed', '', 'it names a wait with no end date'


def sweep_rows(rows, now):
    today = today_of(now)
    out = []
    for row in rows:
        if row.get('closed') or not is_proof_row(row):
            continue
        disposition, arg, reason = sweep_disposition(row, today)
        out.append((row['id'], one_line(row.get('key') or ''), disposition, arg, one_line(reason),
                    hashlib.sha256(row.get('text', '').encode()).hexdigest()))
    return out


class BadTsv(Exception):
    pass


def read_sweep_tsv(path):
    try:
        data = open(path, encoding='utf-8').read()
    except (OSError, UnicodeDecodeError) as exc:
        raise Unreadable('cannot read %s: %s' % (path, exc)) from None
    rows, seen = [], set()
    for n, line in enumerate(data.split('\n'), 1):
        if not line:
            continue
        fields = line.split('\t')
        if len(fields) != len(SWEEP_COLS):
            raise BadTsv('line %d has %d columns, not %d' % (n, len(fields), len(SWEEP_COLS)))
        row = dict(zip(SWEEP_COLS, fields))
        bad = None
        if not SWEEP_ID.match(row['id']) or row['id'] in seen:
            bad = 'the id %r is not a new oN' % row['id']
        elif row['disposition'] not in SWEEP_DISPOSITIONS:
            bad = 'the disposition %r is not one of %s' % (row['disposition'], ', '.join(SWEEP_DISPOSITIONS))
        elif not SHA256.match(row['text-sha']):
            bad = 'the text-sha is not 64 hex'
        elif row['disposition'] == 'wake' and not (row['arg'].startswith('date:') and arg_ok('date', row['arg'][5:])):
            bad = 'a wake row carries date:YYYY-MM-DD, not %r' % row['arg']
        elif row['disposition'] == 'wake' and not real_day(row['arg'][5:]):
            bad = 'the wake date %r is not a calendar day' % row['arg'][5:]
        elif row['disposition'] == 'now' and row['arg']:
            bad = 'a now row carries no arg'
        elif row['disposition'] in ('now', 'wake') and not row['reason'].strip():
            bad = 'a %s row needs a reason' % row['disposition']
        if bad:
            raise BadTsv('line %d: %s' % (n, bad))
        seen.add(row['id'])
        rows.append(row)
    return rows


def origin_main(repo):
    try:
        rc, out = git_out(repo, 'rev-parse', '--verify', '--quiet', 'origin/main^{commit}')
    except (OSError, GhUnreadable) as exc:
        raise Unreadable(str(exc)) from None
    sha = out.strip()
    if rc != 0 or not SHA40.match(sha):
        raise Unreadable('git could not resolve origin/main in %s' % repo)
    return sha


def sweep_apply(bucket, repo, rows, now):
    todo = [r for r in rows if r['disposition'] in ('now', 'wake')]
    since = ['--since-sha', origin_main(repo), '--since-ts', iso(now)] if any(r['disposition'] == 'wake' for r in todo) else []
    lines, done, skipped, failed = [], 0, 0, 0
    for row in todo:
        wake = 'now' if row['disposition'] == 'now' else row['arg']
        cmd = ['bash', str(HERE / 'owe.sh'), 'rewake', '--bucket', bucket, '--id', row['id'], '--wake', wake, '--reason', row['reason'],
               '--expect-text-sha', row['text-sha'], *(since if row['disposition'] == 'wake' else [])]
        proc = subprocess.run(cmd, capture_output=True, text=True)
        if proc.returncode == 0:
            done += 1
            lines.append('rewoken %s %s' % (row['id'], proc.stdout.strip()))
        elif proc.returncode in (1, 2):
            skipped += 1
            lines.append('skipped %s: %s' % (row['id'], one_line(proc.stderr)))
        else:
            failed += 1
            lines.append('failed %s rc=%d: %s' % (row['id'], proc.returncode, one_line(proc.stderr)))
    lines.append('summary rewoken=%d skipped=%d failed=%d untouched=%d' % (done, skipped, failed, len(rows) - len(todo)))
    return lines, failed


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='verb', required=True)
    sub.add_parser('is-proof-row')
    sub.add_parser('proof-row-ids')
    ck = sub.add_parser('check')
    ck.add_argument('--bucket', required=True)
    ck.add_argument('--doc', required=True)
    ck.add_argument('--spool', required=True)
    ck.add_argument('--repo', default='')
    ck.add_argument('--pr', action='append', type=int, default=[])
    ck.add_argument('--merge-sha', action='append', default=[])
    ck.add_argument('--merge-ts', action='append', default=[])
    ck.add_argument('--bullet-text', default='')
    ck.add_argument('--pull', action='store_true')
    ck.add_argument('--label', default='')
    ck.add_argument('--backstop', action='store_true')
    pl = sub.add_parser('pull')
    pl.add_argument('--bucket', required=True)
    pl.add_argument('--key', required=True)
    pl.add_argument('--pr', type=int, required=True)
    pl.add_argument('--label', required=True)
    pl.add_argument('--spool', required=True)
    pl.add_argument('--chief', default='')
    pl.add_argument('--rebuild-from-body', action='store_true')
    pl.add_argument('--repo', default='')
    fr = sub.add_parser('fired')
    fr.add_argument('--bucket', required=True)
    fr.add_argument('--repo', default='')
    fr.add_argument('--now', type=int)
    for verb in ('unwoken', 'escaped', 'dated'):
        cn = sub.add_parser(verb)
        cn.add_argument('--bucket', required=True)
        cn.add_argument('--now', type=int)
    sw = sub.add_parser('sweep')
    sw.add_argument('--bucket', required=True)
    sw.add_argument('--repo', required=True)
    mode = sw.add_mutually_exclusive_group(required=True)
    mode.add_argument('--dry-run', action='store_true')
    mode.add_argument('--apply', metavar='TSV')
    rw = sub.add_parser('rewake-plan')
    rw.add_argument('--ledger', required=True)
    rw.add_argument('--id', required=True)
    rw.add_argument('--wake', required=True)
    rw.add_argument('--reason', required=True)
    rw.add_argument('--now', type=int, required=True)
    rw.add_argument('--since-sha', default='')
    rw.add_argument('--since-ts', default='')
    rw.add_argument('--expect-text-sha', default='')
    opt = parser.parse_args(argv)
    if opt.verb == 'is-proof-row':
        try:
            row = json.load(sys.stdin)
        except ValueError:
            return 2
        answer = isinstance(row, dict) and is_proof_row(row)
        print('proof' if answer else 'not-proof')
        return 0 if answer else 1
    if opt.verb == 'proof-row-ids':
        try:
            rows = json.load(sys.stdin)
        except ValueError:
            return 2
        for row in rows:
            if isinstance(row, dict) and not row.get('closed') and is_proof_row(row):
                print(row['id'])
        return 0
    if opt.verb == 'check':
        if not (len(opt.pr) == len(opt.merge_sha) == len(opt.merge_ts)) or (opt.pull and not opt.label):
            print('proof_wake check: each --pr needs its --merge-sha and --merge-ts, and --pull needs --label', file=sys.stderr)
            return 13
        code, lines = check(opt.bucket, opt.doc, list(zip(opt.pr, opt.merge_sha, opt.merge_ts)), opt.spool, opt.repo,
                            opt.bullet_text, opt.label if opt.pull else '', opt.backstop)
        if lines:
            print('\n'.join(lines), file=sys.stderr)
        return code
    if opt.verb == 'pull':
        try:
            ids = pull(opt.bucket, opt.key, opt.pr, opt.label, opt.spool, opt.chief, opt.rebuild_from_body, opt.repo)
        except (Unreadable, GhUnreadable, ValueError, OSError) as exc:
            print('proof_wake pull: %s' % exc, file=sys.stderr)
            return 13
        if ids:
            print('\n'.join(ids))
        return 0
    if opt.verb == 'fired':
        try:
            groups, failed = fired(json.loads(make_owe(opt.bucket)('list', '--all', '--json')), opt.repo,
                                   opt.now if opt.now is not None else now_epoch())
        except (ValueError, OSError) as exc:
            print('proof_wake fired: %s' % exc, file=sys.stderr)
            return 13
        for row_id, why in failed:
            print('read-failed %s: %s' % (row_id, why), file=sys.stderr)
        print(json.dumps(groups))
        return 0
    if opt.verb in ('unwoken', 'escaped', 'dated'):
        now = opt.now if opt.now is not None else now_epoch()
        try:
            adds, closes = read_ledger(os.path.join(opt.bucket, 'owed.jsonl'))
        except FileNotFoundError:
            adds, closes = [], {}
        except (OSError, ValueError, KeyError) as exc:
            print('proof_wake %s: %s' % (opt.verb, exc), file=sys.stderr)
            return 13
        print({'unwoken': lambda: unwoken(adds, closes, now), 'escaped': lambda: escaped(adds, now), 'dated': lambda: dated(adds, closes, now)}[opt.verb]())
        return 0
    if opt.verb == 'sweep':
        try:
            if opt.apply is not None:
                lines, failed = sweep_apply(opt.bucket, opt.repo, read_sweep_tsv(opt.apply), now_epoch())
                print('\n'.join(lines))
                return 13 if failed else 0
            for row in sweep_rows(json.loads(make_owe(opt.bucket)('list', '--all', '--json')), now_epoch()):
                print('\t'.join(row))
        except BadTsv as exc:
            print('proof_wake sweep: %s' % exc, file=sys.stderr)
            return 2
        except (Unreadable, ValueError, OSError) as exc:
            print('proof_wake sweep: %s' % exc, file=sys.stderr)
            return 13
        return 0
    try:
        adds, closes = read_ledger(opt.ledger)
        new_id, lines = rewake_plan(adds, closes, opt.id, opt.wake, opt.reason, opt.now, opt.since_sha, opt.since_ts, opt.expect_text_sha)
    except Refused as exc:
        print('owe: ' + str(exc), file=sys.stderr)
        return exc.code
    except (OSError, ValueError, KeyError) as exc:
        print('owe: ledger unreadable: %s' % exc, file=sys.stderr)
        return 4
    print('\n'.join([new_id] + lines))
    return 0


if __name__ == '__main__':
    sys.exit(main())
