#!/usr/bin/env python3
"""Record/check a proof handoff through owe.sh; never transition a ticket.

The producer contract permits free-form Markdown tables and prose. Observations
below are deliberately conservative: raw artifact hashes and rows, never coverage
inferred from MET counts. The existing Jira CLI supplies explicit chief outcomes.
"""
import argparse
import datetime
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
KIT = HERE / 'chief-kit'
sys.path.insert(0, str(HERE.parent / 'lib'))
sys.path.insert(0, str(KIT))
sys.path.insert(0, str(HERE))
from status_marker import parse as status_marker_parse
from proof_wake import is_proof_row

KEY = r'[A-Z][A-Z0-9]+-\d+'
UNMET = r'(?:NOT\s+MET|OWED|SKIP\w*|ERRORS?|FAIL\w*)'
NOT_DUE = r'(?:PENDING|WAITING|TBD|AWAITING|BLOCKED|NOT[\s-]+YET[\s-]+DUE|NOT[\s-]+RUN)(?![A-Za-z0-9])'
UNMET_CELL = re.compile(r'\|\s*' + UNMET + r'\b[^|]*\|', re.I)
UNMET_MARKED_CELL = re.compile(r'\s*[*_`]+' + UNMET + r'(?:\b|_+(?![A-Za-z0-9]))', re.I)
UNMET_ITEM = re.compile(r'^\s*(?:[-*+]|\d+[.)])\s+[*_`]*' + UNMET + r'(?:\b|_+(?![A-Za-z0-9]))', re.I)
ITEM_TEXT = re.compile(r'^\s*(?:[-*+]|\d+[.)])\s+(.*)$')
WHOLE = r'(?:\b|_+(?![A-Za-z0-9]))'
JOINED = r'(?!-[A-Za-z0-9])'
MET_ITEM = re.compile(r'^\s*(?:[-*+]|\d+[.)])\s+[*_`]*MET' + WHOLE + JOINED, re.I)
UNMET_STATUS = re.compile(r':[\s*_`]*(?:NOT\s+MET|OWED|SKIP(?:PED|S)?|ERRORS?|FAIL(?:ED|S|URE|ING)?' + JOINED + r')' + WHOLE, re.I)
NOT_DUE_CELL = re.compile(r'^[\s*_`]*' + NOT_DUE, re.I)
NOT_DUE_ITEM = re.compile(r'^\s*(?:[-*+]|\d+[.)])\s+[*_`]*' + NOT_DUE, re.I)
MET_STATUS = re.compile(r'[\s*_`]*MET[\s*_`]*', re.I)
PROOF_WORD = re.compile(r'^[\s*_`]*(?:MET|PASS(?:ED)?|' + UNMET + r'|' + NOT_DUE + r')(?![A-Za-z0-9])', re.I)
STATUS_HEADER = re.compile(r'\b(?:result|status|verdict|outcome|state)\b', re.I)
SECTIONS = {'Impact', 'What', 'Why', 'Plan', 'DoD', 'Proof', 'Agent detail'}
MAX_FILE_BYTES = 8 * 1024 * 1024
OWE_METADATA_MAX_BYTES = 1024 * 1024


def is_separator(line):
    stripped = line.strip()
    return '|' in stripped and re.fullmatch(r'\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)*\|?', stripped) is not None


def row_cells(line):
    stripped = line.strip()
    if stripped.startswith('|'):
        stripped = stripped[1:]
    if stripped.endswith('|') and not stripped.endswith('\\|'):
        stripped = stripped[:-1]
    return re.split(r'(?<!\\)\|', stripped)


def has_unmet_rows(text):
    lines = text.splitlines()
    expected, status, proof, width = set(), set(), set(), 0
    for index, line in enumerate(lines):
        item = ITEM_TEXT.match(line)
        if UNMET_ITEM.search(line) or NOT_DUE_ITEM.search(line) or (item and not MET_ITEM.match(line) and UNMET_STATUS.search(item[1])):
            return True
        header = index + 1 < len(lines) and re.search(r'(?<!\\)\|', line) and is_separator(lines[index + 1]) and not is_separator(line)
        if not (line.strip().startswith('|') or header or (width and re.search(r'(?<!\\)\|', line))):
            expected, status, proof, width = set(), set(), set(), 0
            continue
        cells = row_cells(line)
        if header:
            expected = {i for i, cell in enumerate(cells) if cell.strip().lower() == 'expected'}
            status = {i for i, cell in enumerate(cells) if i not in expected and STATUS_HEADER.search(cell)}
            width = len(cells)
            body = []
            for later in lines[index + 2:]:
                if not re.search(r'(?<!\\)\|', later):
                    break
                if len(row_cells(later)) == width and not is_separator(later):
                    body.append(row_cells(later))
            proof = {i for i in status if any(PROOF_WORD.match(cells_of[i]) for cells_of in body)}
            continue
        if is_separator(line):
            continue
        if expected and len(cells) == width:
            if any(re.match(r'\s*' + UNMET + r'\b', cell, re.I)
                   for i, cell in enumerate(cells) if i not in expected):
                return True
        elif UNMET_CELL.search('|' + '|'.join(cells) + '|'):
            return True
        if not status and any(UNMET_MARKED_CELL.match(cell) for i, cell in enumerate(cells) if i not in expected or len(cells) != width):
            return True
        if status and len(cells) == width:
            if any(not MET_STATUS.fullmatch(cells[i]) for i in proof):
                return True
        elif any(NOT_DUE_CELL.match(cell) for i, cell in enumerate(cells) if i not in expected):
            return True
    return False


# git-env-ok: GIT_CHILD_ENV drops the repository-redirecting GIT_* variables for the git child
GIT_SCRUB = ('GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE', 'GIT_OBJECT_DIRECTORY', 'GIT_ALTERNATE_OBJECT_DIRECTORIES',
             'GIT_PREFIX', 'GIT_IMPLICIT_WORK_TREE', 'GIT_GRAFT_FILE', 'GIT_REPLACE_REF_BASE', 'GIT_SHALLOW_FILE', 'GIT_CONFIG',
             'GIT_CONFIG_PARAMETERS', 'GIT_CONFIG_COUNT')
GIT_CHILD_ENV = {k: v for k, v in os.environ.items() if k not in GIT_SCRUB}
SUBSTANTIVE_FAIL = re.compile(r'\b(?:FAIL(?:ED|S|URE)?|NOT\s+MET)\b', re.I)
SAMPLE_WAIT = re.compile(r'INSUFFICIENT-\w+', re.I)


def substantive_fail(texts):
    for text in texts:
        kept = '\n'.join(line for line in text.splitlines() if not SAMPLE_WAIT.search(line))
        if SUBSTANTIVE_FAIL.search(kept) and has_unmet_rows(kept):
            return True
    return False


def fix_commit_after(key, epoch):
    repo = os.environ.get('PROOF_MAIN_REPO') or str(HERE)
    ref = os.environ.get('PROOF_MAIN_REF') or 'origin/main'
    result = subprocess.run(['git', '-C', repo, 'log', ref, '--fixed-strings', '--grep', '[' + key + ']', '--format=%ct'],
                            capture_output=True, text=True, env=GIT_CHILD_ENV)
    if result.returncode:
        raise ValueError('cannot read the commits of %s to tell whether %s has new code: %s' % (ref, key, result.stderr.strip()))
    return any(int(stamp) > epoch for stamp in result.stdout.split())


PR_REPO = 'yotamleo-org/Himmel'  # env-literal-ok: the canonical slug, read the way next-dispatchable.sh reads it


def live_remainder(key):
    """What the ticket's merged partial pull requests still leave undone, as their bodies on GitHub say.

    The partial PRs come from the status log (TICKET_STATUS_STATE_DIR, else ~/.himmel/state) through merge-rows-effective.py, a
    completing merge row clearing the earlier ones; each body is read with `gh pr view` through NEXT_DISPATCH_GH_CMD, else ND_GH_READ, else
    scripts/lib/gh-read.sh when that file beside the kit is an executable file, else plain `gh`. The helper reads on the read token and retries a
    refused read on the main token; next-dispatchable.sh exports GH_READ_NO_MAIN_FALLBACK=1 for its own reads through the helper, which stops that
    retry on a rate limit, and this function does not set it. A helper that is present and fails leaves the body unreadable; there is no retry on plain `gh`.
    A `warn:` line of the log helper makes the read unreadable when its final ` key=<KEY>` token names this key (any case) or when it has no
    such token; a warning that names another ticket's key does not count.
    The grammar and the newest-PR-wins rule are pr_remainder.py's own, and so is the path pattern a unit naming a file
    is code by (holds.py's FILE_RE, the copy of the dispatcher's own). The whole read has one budget (PROOF_REMAINDER_BUDGET_SECS,
    default 90 s), under the 100 s the Jira CLI waits for the validator; what it cannot finish is unreadable, never nothing.
    Returns (blocking, unreadable): what stops a CLOSE (open code work, an owed chief or operator line, a body that records no
    remainder) and what could not be read."""
    state = os.environ.get('TICKET_STATUS_STATE_DIR')
    if not state:
        home = os.environ.get('HOME')
        if not home:
            try:
                home = str(Path.home())
            except RuntimeError:
                return [], ['status log unreadable (HOME is unset and no home directory could be resolved)']
        state = os.path.join(home, '.himmel', 'state')
    log = os.path.join(state, 'status-events.jsonl')
    budget = float(os.environ.get('PROOF_REMAINDER_BUDGET_SECS') or '90')
    deadline = time.monotonic() + budget
    try:
        from pr_remainder import live_answers, pr_remainder_units
        spec = importlib.util.spec_from_file_location('holds', KIT / 'holds.py')
        holds = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(holds)
    except Exception as exc:
        return [], ['pr_remainder.py or holds.py (%s)' % exc]
    prs = []
    try:
        open(log).close()
        eff = subprocess.run([sys.executable, '-I', str(HERE.parent / 'lib' / 'merge-rows-effective.py'), log], capture_output=True, text=True,
                             timeout=max(1, min(120, deadline - time.monotonic())))
        if eff.returncode:
            raise OSError(eff.stderr.strip() or 'merge-rows-effective failed')
        warned = []
        for line in eff.stderr.splitlines():
            if 'warn:' not in line:
                continue
            named = re.search(r' key=(\S+)$', line.strip())
            if named is None or named.group(1).upper() == key.upper():
                warned.append(line.strip())
        if warned:
            raise OSError('the log helper warned: ' + '; '.join(warned))
        for line in eff.stdout.splitlines():
            try:
                r = json.loads(line)
            except ValueError:
                if line.strip() and key.upper() in line.upper():
                    raise OSError('a line that names %s is not JSON' % key)
                continue
            if not isinstance(r, dict) or r.get('event') != 'merge' or r.get('contract') not in ('yes', 'no') or str(r.get('key', '')).upper() != key.upper():
                continue
            if r['contract'] == 'yes':
                prs = []
            elif not str(r.get('pr', '')).isdigit():
                raise OSError('merge row for %s has no PR number' % key)
            elif str(r['pr']) not in prs:
                prs.append(str(r['pr']))
    except FileNotFoundError:
        return [], []
    except subprocess.TimeoutExpired:
        return [], ['status log %s unreadable (the log helper ran past the read budget)' % log]
    except (OSError, subprocess.SubprocessError) as exc:
        return [], ['status log %s unreadable (%s)' % (log, getattr(exc, 'strerror', None) or exc)]
    read_helper = HERE.parent / 'lib' / 'gh-read.sh'
    gh = os.environ.get('NEXT_DISPATCH_GH_CMD') or os.environ.get('ND_GH_READ') or (str(read_helper) if read_helper.is_file() and os.access(read_helper, os.X_OK) else 'gh')
    answers, unreadable = [], []
    for pr in prs:
        left = deadline - time.monotonic()
        if left < 1:
            unreadable.append('PR #%s body unreadable (the %g s read budget is spent)' % (pr, budget))
            continue
        try:
            body = subprocess.run([gh, 'pr', 'view', pr, '--repo', PR_REPO, '--json', 'body', '--jq', '.body'],
                                  capture_output=True, timeout=min(60, left), check=True).stdout.decode('utf-8', 'replace')
            answers.append(dict(pr_remainder_units(body, [key]), pr=pr))
        except subprocess.TimeoutExpired:
            unreadable.append('PR #%s body unreadable (gh ran past the read budget)' % pr)
        except (OSError, subprocess.SubprocessError, ValueError, TypeError) as exc:
            unreadable.append('PR #%s body unreadable (%s)' % (pr, 'gh exit %s' % exc.returncode if isinstance(exc, subprocess.CalledProcessError) else exc))
    if unreadable:
        return [], unreadable
    blocking = []
    for answer in live_answers(answers):
        if answer['kind'] == 'none':
            blocking.append('PR #%s records no remainder' % answer['pr'])
        elif answer['kind'] == 'remaining' and (not answer['nowrite'] or holds.FILE_RE.search(answer['text'])):
            blocking.append('PR #%s Remaining: %s' % (answer['pr'], answer['text'][:300]))
        blocking.extend('PR #%s %s' % (answer['pr'], line['text'][:300]) for line in answer['owed_lines'] if line['who'] in ('chief', 'operator'))
    return blocking, []


def regular_bytes(path):
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_CLOEXEC)
    try:
        before = os.fstat(fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size > MAX_FILE_BYTES:
            raise ValueError('nonregular or oversize proof input')
        chunks = []
        size = 0
        while size <= MAX_FILE_BYTES:
            chunk = os.read(fd, min(65536, MAX_FILE_BYTES + 1 - size))
            if not chunk:
                break
            chunks.append(chunk)
            size += len(chunk)
        after = os.fstat(fd)
        named = os.stat(path, follow_symlinks=False)
        def fingerprint(value):
            return (value.st_dev, value.st_ino, value.st_mode, value.st_size, value.st_mtime_ns, value.st_ctime_ns)
        if size != before.st_size or size > MAX_FILE_BYTES or fingerprint(before) != fingerprint(after) or fingerprint(after) != fingerprint(named):
            raise ValueError('proof input changed during read')
        return b''.join(chunks)
    finally:
        os.close(fd)


def digest(value):
    return hashlib.sha256(json.dumps(value, ensure_ascii=False, separators=(',', ':')).encode()).hexdigest()


def read_text(path):
    return regular_bytes(path).decode('utf-8').replace('\r\n', '\n')


def requirements(path):
    return requirement_text(read_text(path))


def requirement_text(text):
    found = requirement_sections(text)
    return digest([[n, ''.join(found[n])] for n in ('DoD', 'Proof')])


def requirement_body(text):
    """The DoD and Proof text the digest covers, for checking that a citation names a real requirement."""
    found = requirement_sections(text)
    return ''.join(''.join(found[n]) for n in ('DoD', 'Proof'))


def requirement_sections(text):
    text = text.replace('\r\n', '\n')
    match = re.search(r'^## Description\n', text, re.M)
    if not match:
        raise ValueError('no description')
    found = {}
    current = None
    fence = ''
    for line in text[match.end():].splitlines(keepends=True):
        fm = re.match(r'^ {0,3}(`{3,}|~{3,})(.*)', line)
        if fence:
            if current:
                found[current].append(line)
            if fm and fm[1][0] == fence[0] and len(fm[1]) >= len(fence) and not fm[2].strip():
                fence = ''
            continue
        if fm:
            fence = fm[1]
        if not fence and re.match(r'^## (?:Comments|History)\b', line):
            break
        name = re.sub(r'^ {0,3}#{1,6}\s+', '', line.rstrip('\n'))
        name = name.strip().strip('*_').rstrip(':').strip()
        if not fence and name in SECTIONS:
            current = name if name in ('DoD', 'Proof') else None
            if current:
                if current in found:
                    raise ValueError('duplicate requirement section')
                found[current] = []
        elif current:
            found[current].append(line)
    if fence or any(not ''.join(found.get(n, [])).strip() for n in ('DoD', 'Proof')):
        raise ValueError('missing/malformed requirement sections')
    return found


def decision(opt):
    """Check immutable inputs, not semantic coverage or permission.

    The authorized Jira CLI supplies its fresh description/status read. A chief's
    coverage judgement remains explicit data; this helper has no Jira write path.
    """
    rows = json.loads(owe(['list', '--bucket', opt.bucket, '--all', '--json']))
    row = next((r for r in rows if r['id'] == (opt.check or opt.settle)), None)
    if not row or row.get('action') != 'validate-proof':
        raise ValueError('not a proof-validation action')
    raw = regular_bytes(opt.decision)
    verdict = json.loads(raw)
    if verdict.get('identity') != row.get('identity') or verdict.get('verdict') not in ('CLOSE', 'KEEP'):
        raise ValueError('decision identity/verdict mismatch')
    close = verdict['verdict'] == 'CLOSE'
    decision_hash = hashlib.sha256(raw).hexdigest()
    if opt.decision_hash and opt.decision_hash != decision_hash:
        raise ValueError('decision changed since the check (checked %s, now %s); run the check again' % (opt.decision_hash[:12], decision_hash[:12]))
    if row['closed']:
        owe(['close-confirm', '--bucket', opt.bucket, '--id', row['id']])
        print(json.dumps({'id': row['id'], 'closed': True}))
        return
    if not opt.current_stdin:
        raise ValueError('fresh current description/status input required')
    current = json.loads(sys.stdin.buffer.read(MAX_FILE_BYTES + 1))
    if current.get('key') != row['key']:
        raise ValueError('current ticket identity mismatch')
    if not isinstance(current.get('mirror', current.get('description')), str):
        raise ValueError('current description unreadable')
    if not close and opt.settle and current.get('status') == 'Done' and current.get('category') == 'done':
        raise ValueError('a KEEP never settles on a Done ticket; the ticket is Done now, so run the check again')
    rationale = verdict.get('rationale')
    if isinstance(rationale, str):
        outcome = dict(identity=row['identity'], decision_hash=decision_hash, verdict=verdict['verdict'], status=current.get('status', ''),
                       version_pending=bool(current.get('unstamped')), rationale=rationale, decision_json=raw.decode('utf-8'))
        if len(json.dumps({'outcome': outcome}).encode()) > OWE_METADATA_MAX_BYTES:
            raise ValueError('decision outcome exceeds the 1 MiB ledger limit; shorten the rationale')
    try:
        current_digest = requirement_text(current['mirror'] if 'mirror' in current else '## Description\n' + current['description'])
    except ValueError:
        if close or row.get('requirements_digest'):
            raise
        current_digest = None
    if current_digest != row.get('requirements_digest'):
        actual_done = current.get('status') == 'Done' and current.get('category') == 'done'
        existing = next((r for r in rows if r.get('action') == 'requirements-reconciliation' and r.get('source_id') == row['id'] and not r['closed']), None)
        if close and opt.settle and not opt.dry_run and actual_done and current_digest is not None:
            closed_owner = next((r for r in rows if r.get('action') == 'requirements-reconciliation' and r.get('source_id') == row['id'] and r['closed']
                                 and r.get('requirements_digest') == current_digest), None)
            if closed_owner:
                raise ValueError('requirements-reconciliation %s is already closed and the DoD/Proof still differ from the validated text; '
                                 'record a new pending validation' % closed_owner['id'])
            metadata = dict(actor='chief', capability='requirement reconciliation', action='requirements-reconciliation', source_id=row['id'],
                            due=datetime.datetime.now(datetime.timezone.utc).date().isoformat(), wake='requirements reconciled',
                            actual_status=current.get('status', ''), original_requirements_digest=row['requirements_digest'], requirements_digest=current_digest)
            text = ('Reconcile requirements: %s is Done but its DoD/Proof changed after validation %s (validated %s, now %s); decide whether to reopen, '
                    'accept the new text or file a follow-up, then record a new pending validation' % (row['key'], row['id'], row['requirements_digest'][:12], current_digest[:12]))
            owe(['add', '--bucket', opt.bucket, '--chief', row['chief'], '--kind', 'step', '--key', row['key'], '--text', text,
                 '--identity', digest([row['identity'], row['requirements_digest'], current_digest, 'requirements-reconciliation']), '--metadata-stdin'],
                json.dumps(metadata))
            made = next((r for r in json.loads(owe(['list', '--bucket', opt.bucket, '--all', '--json'])) if r.get('action') == 'requirements-reconciliation'
                         and r.get('source_id') == row['id'] and r.get('requirements_digest') == current_digest), None)
            print(json.dumps({'id': row['id'], 'closed': False, 'reconciliation': made['id'] if made else None, 'status': current.get('status')}))
            return
        raise ValueError('requirements changed; record new pending validation' +
                         (' (requirements-reconciliation %s already owns it)' % existing['id'] if existing else ''))
    artifacts = row.get('evidence_records') or [{'path': row['evidence_path'], 'sha256': row.get('evidence_hash')}]
    evidence = []
    for artifact in artifacts:
        try:
            data = regular_bytes(artifact['path'])
        except (OSError, ValueError):
            if close or artifact.get('sha256'):
                raise
            continue
        if hashlib.sha256(data).hexdigest() != artifact.get('sha256'):
            raise ValueError('evidence changed/unbound; record new pending validation')
        evidence.append(data.decode('utf-8', errors='strict' if close else 'replace'))
    rationale = verdict.get('rationale')
    if not isinstance(rationale, str) or not rationale.strip():
        raise ValueError('explicit chief rationale required')
    if close:
        unresolved = set(row.get('issues', [])) - {'positive-controls-unvalidated', 'candidate-ancestry-unvalidated', 'coverage-unvalidated'}
        if row.get('binding') != 'matched' or row.get('recommendation') != 'CLOSE' or unresolved:
            raise ValueError('unbound/unresolved proof; KEEP/reconciliation required')
        if any(v['omitted'] or v['truncated_chars'] for v in row.get('observation_counts', {}).values()):
            raise ValueError('truncated observations require reconciliation')
        if any(has_unmet_rows(text) for text in evidence):
            raise ValueError('unmet/skipped/error proof row')
        remainder, unreadable = live_remainder(row['key'])
        rows = json.loads(owe(['list', '--bucket', opt.bucket, '--all', '--json']))
        done_settle = opt.settle and not opt.dry_run and current.get('status') == 'Done' and current.get('category') == 'done'
        if unreadable and not done_settle:
            raise ValueError('live pull-request remainder unreadable: ' + '; '.join(unreadable) + '; the CLOSE is refused until it can be read')
        open_steps = [r for r in rows if not r['closed'] and str(r.get('key', '')).upper() == row['key'].upper() and r['id'] != row['id'] and r['kind'] == 'step'
                      and r.get('actor') != 'proof' and r.get('action') not in ('requirements-reconciliation', 'version-reconciliation')]
        mine = [r for r in open_steps if r.get('capability') == 'remainder reconciliation' and r.get('source_id') == row['id']]
        foreign = [r for r in open_steps if r not in mine]

        def steps_message(steps):
            return ('open code/chief step ' + '; '.join('%s (%s: %s)' % (r['id'], r.get('actor') or 'no actor', r['text'][:160]) for r in steps) +
                    ' remains open; if it is finished, close it with `' + '` or `'.join('bash %s close --bucket %s --id %s --key %s' % (KIT / 'owe.sh', opt.bucket, r['id'], row['key']) for r in steps) +
                    '`; if work really remains, record a KEEP decision instead')

        if remainder or foreign or unreadable:
            names = ['could not read: ' + u for u in unreadable] + remainder + ['open step %s (%s: %s)' % (r['id'], r.get('actor') or 'no actor', r['text'][:160]) for r in foreign]
            if done_settle:
                metadata = dict(actor='chief', capability='remainder reconciliation', action='next-step', source_id=row['id'], wake='remainder reconciled',
                                due=datetime.datetime.now(datetime.timezone.utc).date().isoformat(), actual_status=current.get('status', ''))
                earlier = [r['id'] for r in rows if r['closed'] and r.get('capability') == 'remainder reconciliation' and r.get('source_id') == row['id']]
                text = re.sub(r'[\x00-\x1f]+', ' ', ('Earlier reconciliation step %s %s closed with the blockers still open. ' % (', '.join(earlier), 'was' if len(earlier) == 1 else 'were') if earlier else '') +
                              'Reconcile close: %s is Done but %s still blocks the CLOSE; validation %s stays pending. The live pull-request remainder is the authority: what is named '
                              'here is as it stood when this step was written. Clear it first (build or finish it, close what is finished, '
                              'or edit the pull request to the truth), then close this step, then record the decision again; if it will not be cleared, reopen the ticket '
                              'or record a KEEP' % (row['key'], '; '.join(names), row['id']))
                try:
                    made = owe(['add', '--bucket', opt.bucket, '--chief', row['chief'], '--kind', 'step', '--key', row['key'], '--text', text,
                                '--identity', digest([row['identity'], 'close-reconciliation', earlier]), '--metadata-stdin'], json.dumps(metadata))
                    owned = made in {r['id'] for r in json.loads(owe(['list', '--bucket', opt.bucket, '--json']))}
                except RuntimeError as exc:
                    raise ValueError('could not write the reconciliation step (%s): %s' % (exc, '; '.join(names)))
                if not owned:
                    raise ValueError('the reconciliation step %s is already closed and the CLOSE is still blocked by: %s' % (made, '; '.join(names)))
                print(json.dumps({'id': row['id'], 'closed': False, 'reconciliation': made, 'status': current.get('status'), 'remainder': names}))
                return
            raise ValueError('; '.join(([('live pull-request remainder blocks the CLOSE: ' + '; '.join(remainder) + '; KEEP required')] if remainder else []) +
                                       ([steps_message(foreign)] if foreign else [])))
        if mine:
            raise ValueError(steps_message(mine))
        current_requirements = ' '.join(requirement_body(current['mirror'] if 'mirror' in current else '## Description\n' + current['description']).lower().split())
        for field in ('coverage', 'controls'):
            citations = verdict.get(field)
            if not isinstance(citations, list) or not citations:
                raise ValueError('explicit obligation/control evidence required')
            for citation in citations:
                if (isinstance(citation, dict) and isinstance(citation.get('obligation'), str) and citation['obligation'].strip()
                        and ' '.join(citation['obligation'].lower().split()) not in current_requirements):
                    raise ValueError('decision citation names no current DoD/Proof requirement')
                if not isinstance(citation, dict) or not citation.get('obligation') or not isinstance(citation.get('evidence'), str) or not citation['evidence'].strip() or not any(citation['evidence'] in text for text in evidence):
                    raise ValueError('decision citation is not in recorded evidence')
        if not isinstance(verdict.get('ancestry'), str) or not verdict['ancestry'].strip():
            raise ValueError('explicit main/station/candidate ancestry judgement required')
    else:
        nxt = verdict.get('next', {})
        if nxt.get('actor') != 'proof':
            datetime.date.fromisoformat(nxt.get('due', ''))
        if nxt.get('actor') not in ('proof', 'worker', 'chief', 'operator') or any(not isinstance(nxt.get(f), str) or not nxt[f].strip() or '\n' in nxt[f] for f in ('text', 'capability', 'wake')):
            raise ValueError('KEEP needs exact action, capable actor and wake')
        if nxt['actor'] == 'proof' and substantive_fail(evidence) and not fix_commit_after(row['key'], int(row['epoch'])):
            raise ValueError('the proof failed and no commit citing [%s] has landed on main since: KEEP needs actor worker or chief (a code fix, or a reopen), not another proof run' % row['key'])
    if opt.check:
        print(json.dumps({'id': row['id'], 'identity': row['identity'], 'decision_hash': decision_hash,
                          'requirements_digest': current_digest, 'verdict': verdict['verdict'], 'semantic_coverage': 'chief-owned'}))
        return
    if close and (current.get('status') != 'Done' or current.get('category') != 'done'):
        raise ValueError('Done readback unconfirmed; validation remains pending')
    if not close or current.get('unstamped'):
        nxt = verdict['next'] if not close else dict(actor='chief', capability='version placement',
              text='Reconcile version placement: ' + str(current['unstamped']), due=datetime.datetime.now(datetime.timezone.utc).date().isoformat(), wake='version placement confirmed')
        metadata = {k: nxt[k] for k in ('actor', 'capability', 'wake')}
        if nxt['actor'] != 'proof':
            metadata['due'] = nxt['due']
        metadata['source_id'] = row['id']
        metadata['action'] = 'next-step' if not close else 'version-reconciliation'
        metadata['decision_hash'] = decision_hash
        replaced = [r for r in rows if r['id'] in row.get('owed_refs', []) and r.get('source_pr') is not None]
        if not close and replaced:
            metadata['source_pr'] = min(replaced, key=lambda r: int(r['id'][1:]))['source_pr']
        owe(['add', '--bucket', opt.bucket, '--chief', row['chief'], '--kind', 'step', '--key', row['key'],
             '--text', nxt['text'], '--identity', digest([row['identity'], decision_hash, metadata['action']]),
             '--metadata-stdin'], json.dumps(metadata))
    for old in rows:
        if old['id'] in row.get('owed_refs', []) and not old['closed'] and old.get('key') == row['key'] and is_proof_row(old):
            owe(['close', '--bucket', opt.bucket, '--id', old['id'], '--key', 'validated:' + row['id']])
    owe(['close', '--bucket', opt.bucket, '--id', row['id'], '--key', row['key'], '--metadata-stdin'], json.dumps({'outcome': outcome}))
    print(json.dumps({'id': row['id'], 'closed': True, 'outcome': outcome}))


def owe(args, metadata=None):
    command = ['bash', os.environ.get('PROOF_OWE_BIN', str(KIT / 'owe.sh')), *args]
    result = subprocess.run(command, input=metadata, text=True, capture_output=True)
    if result.returncode:
        raise RuntimeError('owed writer/read failed: ' + result.stderr.strip())
    return result.stdout.strip()


def shas(text):
    return [{'basis': basis, 'sha': sha} for basis, sha in sorted(set(
        re.findall(r'\b(main|station)=([0-9a-f]{7,40})(?![0-9a-f])', text)))]


def bounded_observations(meta):
    counts = {}
    for field, limit in [('proof_rows', 64), ('issues', 32), ('executed_shas', 64), ('required_shas', 64)]:
        values = meta.get(field, [])
        if field == 'issues':
            values = sorted(values, key=lambda value: value.startswith('malformed-row:'))
        kept = values[:limit]
        chars = 0
        if field in ('proof_rows', 'issues'):
            chars = sum(max(0, len(value) - 512) for value in kept)
            kept = [value[:512] for value in kept]
        counts[field] = dict(total=len(values), omitted=len(values) - len(kept), truncated_chars=chars)
        meta[field] = kept
    for field in ('next_action', 'wake'):
        if field in meta:
            size = len(meta[field])
            meta[field] = meta[field][:1024]
            counts[field] = dict(total=size, omitted=max(0, size - 1024), truncated_chars=max(0, size - 1024))
    meta['observation_counts'] = counts


def record(opt):
    message = sys.stdin.read() if opt.message_stdin else ''
    doc = opt.doc
    source = ''
    if doc:
        source = read_text(doc)
    if not doc and opt.label:
        rows = json.loads(owe(['list', '--bucket', opt.bucket, '--all', '--json']))
        stored = [r for r in rows if r.get('action') == 'validate-proof' and r.get('source_label') == opt.label]
        docs = {r.get('source_doc') for r in stored if r.get('source_doc')}
        if len(docs) > 1:
            raise ValueError('ambiguous proof replay source')
        if docs:
            doc = docs.pop()
            try:
                source = read_text(doc)
            except (OSError, UnicodeError):
                pass
        if not source.strip():
            frozen = {}
            for r in stored:
                if r.get('key') and r.get('original_requirements_digest'):
                    frozen.setdefault(r['key'], set()).add(r['original_requirements_digest'])
            source = ''.join('requirements-sha256 %s=%s\n' % (k, next(iter(v))) for k, v in sorted(frozen.items()) if len(v) == 1)
            scoped = {ref for r in stored for ref in r.get('scoped_rows', [])}
            if scoped:
                source += 'proof-rows: %s\n' % ' '.join(sorted(scoped, key=lambda ref: int(ref[1:])))
    result_lines = []
    in_results = False
    for line in source.splitlines():
        if line.startswith('## '):
            in_results = bool(re.match(r'^## (?:Results|Chief Rulings|Console Rulings)\b', line))
        elif in_results:
            result_lines.append(line)
    if not any(line.startswith('## Results') for line in source.splitlines()):
        result_lines = source.splitlines()
    markers = [line for line in result_lines if status_marker_parse(line)]
    tail = markers[-1] if markers else ''
    header = re.findall(r'^> \*\*Proof leg:\*\* (.+)$', source, re.M)
    proof = bool(re.search(r'^(?:- (?:\d{1,2}:\d{2}[ \t]+)?)?(?:(?:N\d+[a-z]*|' + KEY + r')[ \t]+)*(?:\*\*)?WRAPPED\b[^\n]*\bproof\s+' + KEY,
                           tail + '\n' + message, re.I | re.M)
                 or header)
    if not proof:
        return
    origin = opt.label
    if not origin and doc:
        m = re.search(r'-(?:leg)?(N\d+[a-z]*)(?:-|\.)', Path(doc).name)
        origin = m[1] if m else str(Path(doc).resolve())
    declaration = tail + '\n' + message
    groups = re.findall(r'\bproof\s+((?:' + KEY + r'[ ,]*)+)', declaration, re.I)
    keys = sorted(set(re.findall(KEY, ' '.join(groups + header))))
    if not keys:
        keys = sorted(set(re.findall(KEY, Path(doc).name if doc else '')))
    if not keys:
        raise ValueError('recognized proof has no ticket identity')
    paths = []
    for m in re.finditer(r'\bevidence=(?:`([^`]+)`|"([^"]+)"|([^\s]+))', declaration):
        path = next(x for x in m.groups() if x is not None).rstrip('.,;')
        if path not in paths:
            paths.append(path)
    if not paths:
        paths = re.findall(r'[^\s`<>]*specs/audits/[^\s`<>]+\.md', source)
        paths = list(dict.fromkeys(paths))
    prior = json.loads(owe(['list', '--bucket', opt.bucket, '--all', '--json'])) if not opt.dry_run else []
    launched = re.search(r'^proof-rows: (o[1-9][0-9]*(?:[ ,]+o[1-9][0-9]*)*)[ \t]*$',
                         re.split(r'^## (?:Results|Chief Rulings|Console Rulings)\b', source, maxsplit=1, flags=re.M)[0], re.M)
    bound = set(re.findall(r'o[1-9][0-9]*', launched[1])) if launched else None
    for key in keys:
        unbound = [p for p in paths if not any(k in Path(p).name for k in keys)]
        attributed = [p for p in paths if key in Path(p).name]
        candidates = attributed + unbound or paths or ['']
        unvalidated = (bool(paths) and not attributed and not unbound) or (len(keys) > 1 and bool(attributed) and bool(unbound))
        observations = []
        for path in candidates:
            issues = ['positive-controls-unvalidated', 'candidate-ancestry-unvalidated', 'coverage-unvalidated']
            if unvalidated:
                issues.append('artifact-attribution-unvalidated')
            meta = {'actor': 'chief', 'action': 'validate-proof', 'validation': 'pending',
                    'source_doc': str(Path(doc).resolve()) if doc else '', 'source_label': origin,
                    'evidence_path': path, 'binding': 'unknown', 'issues': issues,
                    'owed_refs': [r['id'] for r in prior if not r['closed'] and r.get('key') == key and is_proof_row(r)
                                  and (bound is None or r['id'] in bound)]}
            if bound is not None:
                meta['scoped_rows'] = sorted(bound, key=lambda ref: int(ref[1:]))
            artifact = ''
            try:
                raw = regular_bytes(path) if path else None
                if raw is None:
                    raise ValueError('missing evidence path')
                meta['evidence_hash'] = hashlib.sha256(raw).hexdigest()
                artifact = raw.decode('utf-8')
            except (OSError, UnicodeError, ValueError, MemoryError):
                issues.append('evidence-unreadable')
            mirror = Path(opt.mirror or os.environ.get('PROOF_MIRROR_DIR') or
                          Path.home() / '.himmel/state/jira-mirror' / key.split('-')[0])
            try:
                meta['requirements_digest'] = requirements(mirror / (key + '.md'))
            except (OSError, UnicodeError, ValueError, MemoryError):
                issues.append('requirements-unreadable')
            stamp_re = r'^requirements-sha256 ' + re.escape(key) + r'=([0-9a-f]{64})\s*$'
            brief = re.split(r'^## (?:Results|Chief Rulings|Console Rulings)\b', source, maxsplit=1, flags=re.M)[0]
            frozen = re.findall(stamp_re, brief, re.M)
            claimed = re.findall(stamp_re, artifact + '\n' + source[len(brief):], re.M)
            if len(set(frozen)) == 1 and not set(claimed) - set(frozen):
                meta['original_requirements_digest'] = frozen[0]
                if meta.get('requirements_digest'):
                    meta['binding'] = 'matched' if frozen[0] == meta['requirements_digest'] else 'mismatch'
            elif frozen:
                issues.append('requirements-stamp-conflict')
            elif claimed:
                issues.append('requirements-stamp-untrusted')
            if meta['binding'] != 'matched':
                issues.append('requirements-unbound' if meta['binding'] == 'unknown' else 'requirements-changed')
            verdicts = re.findall(r'^VERDICT (CLOSE|KEEP)\b', artifact, re.M)
            declared = re.findall(r'\bverdict=(CLOSE|KEEP)\b', declaration)
            meta['recommendation'] = verdicts[-1] if verdicts else declared[-1] if declared else 'unknown'
            if verdicts and declared and verdicts[-1] != declared[-1]:
                issues.append('recommendation-disagrees-with-tail')
            if not verdicts:
                issues.append('recommendation-unreadable')
            meta['proof_rows'] = [line for line in artifact.splitlines() if
                                  re.search(r'\b(?:MET|OWED|NOT MET|SKIP\w*|ERRORS?|FAIL\w*)\b', line, re.I)]
            if not meta['proof_rows']:
                issues.append('proof-rows-unreadable')
            for line in artifact.splitlines():
                if line.startswith('|') and line.count('|') < 4:
                    issues.append('malformed-row: ' + line)
            meta['executed_shas'] = shas('\n'.join(line for line in artifact.splitlines() if not line.startswith('required-sha ')))
            meta['required_shas'] = shas('\n'.join(re.findall(r'^required-sha (.*)$', artifact + '\n' + source, re.M)))
            if not meta['executed_shas']:
                issues.append('sha-unbound')
            elif any(len(s['sha']) != 40 for s in meta['executed_shas']):
                issues.append('sha-abbreviated')
            for field in ('next_action', 'wake'):
                values = re.findall(r'^' + field.replace('_', '-') + r': (.+)$', artifact + '\n' + tail, re.M)
                if values:
                    meta[field] = values[-1]
            identity = digest(['validate-proof', key, meta.get('evidence_hash') or
                               ['unreadable', meta['source_doc'] or origin, path, meta['recommendation']], meta.get('requirements_digest'),
                               meta.get('original_requirements_digest')] + ([meta['scoped_rows']] if 'scoped_rows' in meta else []))
            observations.append((identity, meta))
        identity, meta = observations[0]
        if len(observations) > 1:
            identity = digest(['validate-proof', key, sorted(i for i, _ in observations)])
            records = []
            for _, observed in observations:
                records.append({'path': observed['evidence_path'], **(
                    {'sha256': observed['evidence_hash']} if 'evidence_hash' in observed else {})})
            meta = dict(meta, evidence_records=records)
            meta.pop('evidence_hash', None)
            meta['issues'] = sorted(set(i for _, m in observations for i in m['issues']))
            meta['proof_rows'] = [m['evidence_path'] + ': ' + row for _, m in observations for row in m['proof_rows']]
            for field in ('executed_shas', 'required_shas'):
                meta[field] = [{'basis': b, 'sha': s} for b, s in sorted(set(
                    (r['basis'], r['sha']) for _, m in observations for r in m[field]))]
            for field in ('recommendation', 'binding'):
                if len({m[field] for _, m in observations}) > 1:
                    meta[field] = 'unknown'
                    meta['issues'].append(field + '-conflict')
                    meta['issues'].extend(field + ': ' + m['evidence_path'] + ' ' + m[field] for _, m in observations)
            for field in ('next_action', 'wake'):
                values = list(dict.fromkeys(m[field] for _, m in observations if field in m))
                if values:
                    meta[field] = '\n'.join(values)
        bounded_observations(meta)
        if not opt.dry_run:
            if meta['recommendation'] != 'CLOSE':
                print('PROOF-NOT-RECORDED ' + key + ' recommendation=' + meta['recommendation'])
                continue
            action = owe(['add', '--bucket', opt.bucket, '--chief', 'chief', '--kind', 'proof',
                          '--key', key, '--text', 'Validate proof ' + key + ': recommendation=' + meta['recommendation'] + '; pending chief validation/reconciliation',
                          '--identity', identity, '--metadata-stdin'], metadata=json.dumps(meta))
            print('PROOF-RECORDED ' + key + ' ' + action)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bucket', required=True)
    parser.add_argument('--doc')
    parser.add_argument('--label', default='')
    parser.add_argument('--message-stdin', action='store_true')
    parser.add_argument('--mirror')
    parser.add_argument('--dry-run', action='store_true')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--check', metavar='OWED_ID')
    mode.add_argument('--settle', metavar='OWED_ID')
    parser.add_argument('--decision')
    parser.add_argument('--decision-hash', help='the decision_hash the check returned; a settle refuses when the decision file no longer hashes to it')
    parser.add_argument('--current-stdin', action='store_true')
    opt = parser.parse_args()
    if (opt.check or opt.settle) and (not opt.decision or not opt.current_stdin or opt.dry_run or opt.doc or opt.message_stdin):
        parser.error('decision modes require --decision and --current-stdin; do not combine with recorder/dry-run arguments')
    if opt.decision_hash is not None and (not opt.settle or not re.fullmatch(r'[0-9a-f]{64}', opt.decision_hash)):
        parser.error('--decision-hash is a full sha256 and goes with --settle')
    try:
        if opt.check or opt.settle:
            decision(opt)
        else:
            record(opt)
    except (OSError, ValueError, RuntimeError, MemoryError, UnicodeError) as exc:
        print('proof-handoff: ' + str(exc), file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
