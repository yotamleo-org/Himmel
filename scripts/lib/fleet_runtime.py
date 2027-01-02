#!/usr/bin/env python3
"""Current managed launch ownership, serialized by fleet-manifest's locks.

The anchor is current state; launch-refusals.jsonl remains the receipt history.
No PID, elapsed-time, role or caller-supplied held flag proves an outcome.
"""
import argparse
import atexit
from contextlib import contextmanager
import ctypes
import fcntl
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import uuid

LIB = Path(__file__).resolve().parent
WRITER = LIB.parent / 'handover/chief-kit/fleet-manifest.sh'


class Refused(ValueError):
    pass


class LockLost(Refused):
    pass


PREFLIGHT_TIMEOUT = 360


def read(path):
    if path.is_symlink():
        raise Refused('symlink state')
    return json.loads(path.read_text())


def publish(path, value):
    fd, tmp = tempfile.mkstemp(prefix='.' + path.name, dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as stream:
            json.dump(value, stream)
            stream.write('\n')
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(tmp, path)
        dfd = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(dfd)
        finally:
            os.close(dfd)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


@contextmanager
def lock(path):
    fd = os.open(str(path) + '.lock', os.O_CREAT | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
    try:
        until = time.monotonic() + 30
        while True:  # t13b-ok: ends when the lock is taken, or raises Refused once the 30 s deadline has passed
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError as err:
                if time.monotonic() >= until:
                    raise Refused('writer lock timeout') from err
                time.sleep(.02)
        yield
    finally:
        os.close(fd)


def has_procfs():
    """True where /proc answers; PROC_QUERY_PORTABLE=1 or HIMMEL_FORCE_DARWIN=1 forces the ps path, as in proc-query.sh."""
    return os.environ.get('PROC_QUERY_PORTABLE') != '1' and os.environ.get('HIMMEL_FORCE_DARWIN') != '1' and Path('/proc/self').is_dir()


def _ps(pid, field):
    """One ps column of a pid. FileNotFoundError when the pid is gone; OSError when that cannot be told (fail closed)."""
    try:
        out = subprocess.run(['ps', '-ww', '-o', field + '=', '-p', str(pid)], capture_output=True, text=True, timeout=10,
                             env=dict(os.environ, LC_ALL='C', TZ='UTC'))
    except (OSError, subprocess.SubprocessError) as error:
        raise OSError('ps unavailable: %s' % error) from error
    value = out.stdout.strip()
    if out.returncode == 0 and value:
        return value
    try:
        os.kill(pid, 0)
    except ProcessLookupError as err:
        raise FileNotFoundError(pid) from err
    except OSError:
        pass
    raise OSError('ps cannot read pid %s' % pid)


def proc_fields(pid):
    """(state, ppid, start) of a pid from /proc where present, else from ps; start is one word."""
    if has_procfs():
        stat = Path('/proc', str(pid), 'stat').read_text().rsplit(')', 1)[1].split()
        return stat[0], int(stat[1]), stat[19]
    state = _ps(pid, 'state')
    return state[0], int(_ps(pid, 'ppid')), '_'.join(_ps(pid, 'lstart').split())


def _sysctl(name):
    """One sysctl value. OSError when it cannot be had, so a failed lookup reads as unknown, never as another boot."""
    try:
        out = subprocess.run(['sysctl', '-n', name], capture_output=True, text=True, timeout=10, check=True).stdout.strip()
    except (OSError, subprocess.SubprocessError) as error:
        raise OSError('sysctl %s unavailable: %s' % (name, error)) from error
    if not out:
        raise OSError('sysctl %s answered nothing' % name)
    return out


def boot_time():
    found = re.search(r'sec\s*=\s*(\d+)', _sysctl('kern.boottime'))
    if not found:
        raise OSError('sysctl kern.boottime answered no time')
    return int(found.group(1))


def boot_id():
    if has_procfs():
        return Path('/proc/sys/kernel/random/boot_id').read_text().strip()
    return _sysctl('kern.bootsessionuuid').lower()


def uptime_ticks():
    if has_procfs():
        return int(float(Path('/proc/uptime').read_text().split()[0]) * os.sysconf('SC_CLK_TCK'))
    return int(max(0, time.time() - boot_time()) * os.sysconf('SC_CLK_TCK'))


def identity(pid):
    return {'host': socket.gethostname(), 'boot': boot_id(), 'pid': pid, 'start': proc_fields(pid)[2]}


def ancestors():
    result = set()
    pid = os.getppid()
    while pid > 1 and pid not in result:
        result.add(pid)
        pid = proc_fields(pid)[1]
    return result


def _darwin_argv(pid):
    """The argv of a pid as a Mac's kernel holds it: after the argument count and the program path, padded to eight bytes."""
    ctl_kern, kern_procargs2, none = 1, 49, ctypes.c_size_t(0)
    libc = ctypes.CDLL(None, use_errno=True)
    mib, size = (ctypes.c_int * 3)(ctl_kern, kern_procargs2, pid), ctypes.c_size_t(0)
    failed = libc.sysctl(mib, 3, None, ctypes.byref(size), None, none)
    buf = ctypes.create_string_buffer(size.value)
    if failed or libc.sysctl(mib, 3, buf, ctypes.byref(size), None, none):
        raise OSError(ctypes.get_errno(), 'sysctl cannot read the arguments of pid %s' % pid)
    data = buf.raw[:size.value]
    count = int.from_bytes(data[:4], sys.byteorder)
    start = 4 + (data.index(b'\0', 4) - 3 + 7) // 8 * 8
    return data[start:].split(b'\0')[:count]


def parent_argv():
    """The parent's argv, one entry per argument. ps joins them by spaces, so it is never used here."""
    if sys.platform == 'darwin':
        return _darwin_argv(os.getppid())
    return Path('/proc', str(os.getppid()), 'cmdline').read_bytes().split(b'\0')


CLAUDE_PROGRAM = re.compile(r'(?:claude|[^ ]*/claude|/(?:(?! -).)*/claude)(?= |$)')


def named_claude_pids(name, deadline):
    """Pids of live `claude -n <name>` from the ps table, or None when the table cannot be read before the deadline. Only
    the command line is read here, never another process's environment, so a match is a candidate and cannot be narrowed
    to one doc. ps joins the arguments by spaces, so a name also matches a longer one it begins: the session reads as
    present."""
    left = deadline - time.monotonic()
    if left <= 0:
        return None
    try:
        out = subprocess.run(['ps', '-axww', '-o', 'pid=,state=,args='], capture_output=True, text=True, timeout=min(20, left),
                             env=dict(os.environ, LC_ALL='C'))
    except (OSError, subprocess.SubprocessError):
        return None
    if out.returncode != 0 or not out.stdout.strip():
        return None
    found = []
    for line in out.stdout.splitlines():
        parts = line.split(None, 2)
        if len(parts) < 3 or not parts[0].isdigit() or parts[1][0] in ('Z', 'X') or not CLAUDE_PROGRAM.match(parts[2]):
            continue
        if re.search(r'(?<![^ ])-n %s(?![^ ])' % re.escape(name), parts[2]):
            found.append(int(parts[0]))
    return found


def caller(pid):
    if pid != os.getpid() and pid not in ancestors():
        raise Refused('launcher is not an ancestor of the writer')
    return identity(pid)


def live(owner):
    return process_state(owner) == 'live'


OWNER_FIELDS = {'host': str, 'boot': str, 'pid': int, 'start': str}


_PAST_BOOTS = []

BOOT_RECORD = 'station-boots.jsonl'
BOOT_ID = re.compile(r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}')


def station_boots():
    found = set()
    try:
        with (Path.home() / '.himmel' / BOOT_RECORD).open(errors='replace') as stream:
            for line in stream:
                try:
                    row = json.loads(line)
                    if BOOT_ID.fullmatch(row['boot']):
                        found.add((row['host'], row['boot'].replace('-', '')))
                except (ValueError, KeyError, TypeError, AttributeError):
                    continue
    except (OSError, ValueError):
        pass
    return found


def seeded_boots(host):
    found = {}
    try:
        deadline = time.monotonic() + 3
        with (Path.home() / '.himmel/launch-refusals.jsonl').open(errors='replace') as stream:
            while time.monotonic() < deadline:
                line = stream.readline(1048576)
                if not line:
                    break
                try:
                    row = json.loads(line)
                    for key in ('owner', 'session', 'committer'):
                        who = row.get(key)
                        if isinstance(who, dict) and who.get('host') == host and BOOT_ID.fullmatch(str(who.get('boot'))):
                            found[who['boot']] = None
                except (ValueError, AttributeError):
                    continue
    except (OSError, ValueError):
        pass
    return list(found)


def note_boots():
    try:
        local = identity(os.getpid())
        path = Path.home() / '.himmel' / BOOT_RECORD
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open('ab+') as stream:
            fcntl.flock(stream, fcntl.LOCK_EX)
            stream.seek(0)
            empty = not stream.read(1)
            known = station_boots()
            wanted = (seeded_boots(local['host']) if empty else []) + [local['boot']]
            fresh = [boot for boot in dict.fromkeys(wanted) if (local['host'], boot.replace('-', '')) not in known]
            if fresh:
                text = ''.join(json.dumps({'host': local['host'], 'boot': boot}) + '\n' for boot in fresh)
                if not empty:
                    stream.seek(-1, os.SEEK_END)
                    text = text if stream.read(1) == b'\n' else '\n' + text
                stream.write(text.encode())
                stream.flush()
                os.fsync(stream.fileno())
    except (OSError, ValueError, KeyError):
        pass


def past_boot_of_matched_host(boot):
    if not _PAST_BOOTS:
        found = set()
        try:
            seam = os.environ.get('FLEET_JOURNAL_BOOTS_CMD') if os.environ.get('HIMMEL_POLICY_FOLLOWS_HOME') == '1' else None
            command = shlex.split(seam or 'journalctl --list-boots')
            run = subprocess.run(command, capture_output=True, text=True, timeout=5)
            if run.returncode == 0:
                found = set(re.findall(r'(?m)^\s*-?\d+\s+([0-9a-f]{32})\b', run.stdout))
        except (OSError, subprocess.SubprocessError, ValueError):
            pass
        _PAST_BOOTS.append(found)
    try:
        plain = boot.replace('-', '')
        local = identity(os.getpid())
        return plain != local['boot'].replace('-', '') and (plain in _PAST_BOOTS[0] or (local['host'], plain) in station_boots())
    except (OSError, ValueError, AttributeError):
        return False


def damaged(owner):
    return not isinstance(owner, dict) or set(owner) != set(OWNER_FIELDS) or any(type(owner[key]) is not kind for key, kind in OWNER_FIELDS.items())


def process_state(owner):
    """Absence is proof only for an exact local host/boot/start identity, or a past boot of this machine; an owner that is not exactly those fields is unknown."""
    if damaged(owner):
        return 'unknown'
    try:
        local = identity(os.getpid())
        if owner['host'] != local['host']:
            return 'unknown'
        if owner['boot'] != local['boot']:
            return 'dead' if past_boot_of_matched_host(owner['boot']) else 'unknown'
        try:
            found = identity(owner['pid'])
            state = proc_fields(owner['pid'])[0]
        except FileNotFoundError:
            return 'dead'
        return 'dead' if found != owner or state in ('Z', 'X') else 'live'
    except (OSError, KeyError, ValueError):
        return 'unknown'


def authorized(record, pid):
    caller(pid)
    owner = record['owner']
    if not live(owner) or (owner['pid'] != os.getpid() and owner['pid'] not in ancestors()):
        raise Refused('attempt process identity conflict')


def slots_root():
    if os.environ.get('HIMMEL_POLICY_FOLLOWS_HOME') == '1':
        return Path(os.environ.get('HIMMEL_FLEET_SLOTS', str(Path(os.environ.get('XDG_RUNTIME_DIR', '/tmp')) / ('himmel-fleet-' + str(os.getuid()))))).absolute()
    runtime = Path('/run/user', str(os.getuid()))
    if not runtime.is_dir() or runtime.stat().st_uid != os.getuid():
        runtime = Path('/tmp')
    return runtime / ('himmel-fleet-' + str(os.getuid()))


def has_reservation(record, pid):
    authorized(record, pid)
    proof = record.get('reservation', {})
    path = Path(proof.get('path', '/'))
    if path.parent != slots_root() or path.is_symlink():
        return False
    expected = {'attempt_id': record['attempt_id'], 'owner': proof.get('owner')}
    if proof.get('owner') not in (record['owner'], caller(pid)):
        return False
    return ((path / 'managed.json').is_file() and read(path / 'managed.json') == expected
            and (path / 'name').read_text().rstrip('\n') == record['name'])


def release_reservation(record):
    slots = slots_root()
    allowed = [record.get('owner'), record.get('committer'), (record.get('reservation') or {}).get('owner')]
    if slots.exists():
        for slot in slots.iterdir():
            path = slot / 'managed.json'
            if not slot.is_symlink() and path.is_file():
                value = read(path)
                if value == {'attempt_id': record['attempt_id'], 'owner': value.get('owner')} and value.get('owner') in allowed and value.get('owner') is not None:
                    shutil.rmtree(slot)


def resolve(doc, manifest=''):
    """Worker registration/context is authoritative; bucket proximity is not."""
    intent = (os.environ.get('FLEET_LAUNCH_WORKER_INTENT') == '1'
              or os.environ.get('HIMMEL_CONSOLE_LEG') == '1'
              or bool(os.environ.get('WORKER_SESSION_PROFILE')))
    if not doc:
        if manifest or intent or os.environ.get('FLEET_LAUNCH_ATTEMPT'):
            raise Refused('managed launch missing doc locator')
        return None
    original = Path(doc).absolute()
    if original.is_symlink() and any((parent / 'fleet-control.json').exists() for parent in (original.parent, original.resolve().parent)):
        raise Refused('aliased managed doc locator')
    doc = str(Path(doc).resolve())
    bucket = Path(doc).parent
    intent = intent and (bucket / 'fleet-control.json').exists()
    paths = list(bucket.glob('*.fleet.json'))
    candidates = []
    for path in paths:
        data = read(path)
        rows = data.get('workers', [])
        if any(row.get('doc') == doc for row in rows):
            candidates.append(path)
    if manifest:
        path = Path(manifest).absolute()
        if path.parent.resolve() != bucket or path.is_symlink():
            raise Refused('conflicting manifest locator')
        candidates = [path, *[p for p in candidates if p != path]]
    try:
        intent = intent or bool(re.search(r'^> \*\*(?:Chief|Leg kind|Proof leg):\*\*|^# .* — worker [A-Za-z0-9]+ ', Path(doc).read_text(), re.M))
    except FileNotFoundError:
        pass
    if not candidates and not intent:
        return None
    if not candidates:
        raise Refused('managed worker has no manifest reference')
    if not manifest and len(candidates) != 1:
        raise Refused('worker has multiple manifest references; explicit locator required')
    chosen = candidates[0]
    expected = {'family': read(bucket / 'fleet-control.json')['family'], 'anchor': str(bucket / 'fleet-control.json')}
    for path in candidates:
        if read(path).get('control') != expected:
            raise Refused('missing or conflicting family reference')
    return chosen


def snapshot(manifest):
    p = subprocess.run(['bash', '-c', '. "$1/fleet-control.sh"; fleet_control_show "$2"',
                        'fleet-runtime', str(LIB), str(manifest)], capture_output=True, text=True, timeout=10)
    value = json.loads(p.stdout)
    if p.returncode or value.get('state') != 'ok':
        raise Refused('invalid family control')
    return value


def receipts(wanted, docs=()):
    path = Path.home() / '.himmel/launch-refusals.jsonl'
    if not path.exists():
        return {}
    found = {}
    deadline = time.monotonic() + 3
    with path.open() as stream:
        while True:  # t13b-ok: ends at end of file, or raises Refused on the first line read after the 3 s deadline
            line = stream.readline(1048576)
            if not line:
                break
            if time.monotonic() > deadline or (len(line) == 1048576 and not line.endswith('\n')):
                raise Refused('receipt history exceeds bounded read')
            try:
                row = json.loads(line)
            except ValueError:
                continue
            if row.get('v') == 2 and row.get('kind') == 'launch-attempt' and (row.get('attempt_id') in wanted or row.get('doc') in docs or row.get('attempt_id') in found):
                merged = dict(found.pop(row['attempt_id'], {}), **row)
                found[row['attempt_id']] = merged
    return found


def attempt_outcomes(attempt_ids):
    """{attempt_id: every outcome the history holds for it}, from one bounded read; the merged row receipts() builds keeps only the last.
    A non-blank line that cannot be parsed could be any attempt's receipt, so it adds 'unknown-history' to every attempt."""
    found = {aid: set() for aid in attempt_ids}
    path = Path.home() / '.himmel/launch-refusals.jsonl'
    if not path.exists():
        return found
    deadline = time.monotonic() + 3
    with path.open() as stream:
        while True:  # t13b-ok: ends at end of file, or raises Refused on the first line read after the 3 s deadline
            line = stream.readline(1048576)
            if not line:
                break
            if time.monotonic() > deadline or (len(line) == 1048576 and not line.endswith('\n')):
                raise Refused('receipt history exceeds bounded read')
            try:
                row = json.loads(line)
            except ValueError:
                if line.strip():
                    for outcomes in found.values():
                        outcomes.add('unknown-history')
                continue
            if row.get('v') == 2 and row.get('kind') == 'launch-attempt' and row.get('attempt_id') in found:
                found[row['attempt_id']].add(row.get('outcome'))
    return found


def receipt(record, outcome, **extra):
    path = Path.home() / '.himmel/launch-refusals.jsonl'
    path.parent.mkdir(parents=True, exist_ok=True)
    row = dict(v=2, kind='launch-attempt', source='fleet-runtime', ts=time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()),
               attempt_id=record['attempt_id'], name=record['name'], doc=record['doc'],
               family=record['family'], owner=record.get('owner'), session=record.get('session'), outcome=outcome,
               cause=record.get('cause', 'runtime'), phase='runtime',
               committer=record.get('committer'), reservation=record.get('reservation'), manifest=record.get('manifest'), **extra)
    line = (json.dumps(row) + '\n').encode()
    with path.open('ab+') as stream:
        if stream.seek(0, os.SEEK_END):
            stream.seek(-1, os.SEEK_END)
            if stream.read(1) != b'\n':
                line = b'\n' + line
        stream.write(line)
        stream.flush()
        os.fsync(stream.fileno())


_UNVERIFIED_SIBLINGS = set()


def _report_unverified_siblings():
    print('fleet-runtime: unverified sibling family reference in %d manifest(s); preserving legacy ownership, e.g. %s'
          % (len(_UNVERIFIED_SIBLINGS), min(_UNVERIFIED_SIBLINGS)), file=sys.stderr)


def owned_rows(manifest):
    """Include unknown ownership even after legacy manifest removal."""
    manifest = Path(manifest)
    data = read(manifest)
    rows = data.get('workers', [])
    anchor = manifest.parent / 'fleet-control.json'
    if anchor.exists():
        control = read(anchor)
        if read(manifest).get('control') != {'family': control['family'], 'anchor': str(anchor)}:
            if not _UNVERIFIED_SIBLINGS:
                atexit.register(_report_unverified_siblings)
            _UNVERIFIED_SIBLINGS.add(str(manifest))
            return [dict(row, ownership='unverified') for row in rows]
        for record in control.get('attempts', {}).values():
            matching = [row for row in rows if row['doc'] == record['doc']]
            if matching:
                for row in matching:
                    row['attempt'] = record
            else:
                rows.append({'doc': record['doc'], 'label': record['name'], 'attempt': record})
        current = {record['doc'] for record in control.get('attempts', {}).values()}
        history = receipts({row.get('attempt', {}).get('attempt_id') for row in rows},
                           {row['doc'] for row in rows if row.get('registration') == 'pending'})
        terminal_docs = {}
        for row in history.values():
            if row.get('doc'):
                terminal_docs[row['doc']] = row
        rows = [row for row in rows if row['doc'] in current or row.get('registration') != 'pending'
                or not settles(terminal_docs.get(row['doc'], {}), row) or not reads_ended(row['doc'])]
    return rows


def reads_ended(doc):
    """True when the doc's newest marker is absent or an end marker, the only doc a terminal receipt releases."""
    newest = marker(doc)
    if re.match(r'- \d{1,2}:\d{2} SUCCESSION\b', newest):
        newest = marker(doc, skip=r'- \d{1,2}:\d{2} SUCCESSION\b') or newest
    return not newest or re.match(r'- \d{1,2}:\d{2} (?:WRAPPED|HALTED)\b', newest) is not None


def settles(receipt, row):
    """A terminal receipt ends the pending registration it settled, never one added after it.

    Receipts and registrations are stamped to the second; a tie reads as settled,
    which is the copied-before-begin manifest whose refusal landed the same second."""
    return receipt.get('outcome') in ('refused', 'complete') and not row.get('added', '') > receipt.get('ts', '')


def named_session_alive(name, doc, deadline):
    """True unless a full readable /proc pass finds no live `claude -n <name>` working on this doc."""
    if not name:
        return False
    if not has_procfs():
        found = named_claude_pids(name, deadline)
        return found is None or bool(found)
    for path in Path('/proc').iterdir():
        if time.monotonic() >= deadline:
            return True
        if not path.name.isdigit():
            continue
        try:
            if (path / 'comm').read_text().strip() != 'claude':
                continue
            args = (path / 'cmdline').read_bytes().split(b'\0')
            if not any(a == b'-n' and i + 1 < len(args) and args[i + 1].decode() == name for i, a in enumerate(args)):
                continue
            if path.joinpath('stat').read_text().rsplit(')', 1)[1].split()[0] in ('Z', 'X'):
                continue
            env = dict(pair.split(b'=', 1) for pair in (path / 'environ').read_bytes().split(b'\0') if b'=' in pair)
            if env.get(b'WORKER_SESSION_DOC') == doc.encode():
                return True
        except (OSError, ValueError, UnicodeError):
            if path.exists():
                return True
    return False


def protected(doc):
    anchor = Path(doc).resolve().parent / 'fleet-control.json'
    if not anchor.exists():
        return any(row.get('doc') == str(Path(doc).resolve()) and row.get('attempt', {}).get('phase') in ('pending', 'committed', 'unknown')
                   for path in anchor.parent.glob('*.fleet.json') for row in read(path).get('workers', []))
    return any(r.get('doc') == str(Path(doc).resolve()) and r.get('phase') in ('pending', 'committed', 'unknown')
               for r in read(anchor).get('attempts', {}).values())


def disposition(doc):
    """The doc's current managed attempt phase, else its latest terminal receipt, else legacy.

    A terminal receipt is only the ended attempt's own word: it stands for neither a
    registration added after it nor a doc a live named session is working on. The
    caller still reads the queue lock and the newest marker before it ends ownership."""
    doc = str(Path(doc).resolve())
    anchor = Path(doc).parent / 'fleet-control.json'
    if anchor.exists():
        for record in read(anchor).get('attempts', {}).values():
            if record.get('doc') == doc:
                return record.get('phase', 'unknown')
        rows = [row for path in anchor.parent.glob('*.fleet.json') for row in read(path).get('workers', [])
                if row.get('doc') == doc]
        if all(row.get('registration') == 'pending' for row in rows):
            history = receipts(set(), {doc})
            matching = [row for row in history.values() if row.get('doc') == doc]
            if matching and matching[-1].get('outcome') in ('refused', 'complete') and all(settles(matching[-1], row) for row in rows):
                if named_session_alive(matching[-1].get('name'), doc, time.monotonic() + 2):
                    return 'unknown'
                return matching[-1]['outcome']
    return 'unknown' if protected(doc) else 'legacy'


def worker_state(doc, timeout=10, disposition=None, ownership=False):
    """The one ownership reading of a doc (ticket-status.sh ts_worker_state). A caller that already holds the doc's
    disposition, as WorkerStates does, passes it so the shell does not read every manifest again for it."""
    reading = 'ts_worker_ownership' if ownership else 'ts_worker_state'
    script, argv = '. "$1/ticket-status.sh"; %s "$2"' % reading, ['fleet-runtime', str(LIB), doc]
    if disposition is not None:
        script, argv = script + ' "$3"', argv + [json.dumps(disposition)]
    try:
        result = subprocess.run(['bash', '-c', script, *argv], capture_output=True, text=True, timeout=timeout)
        return result.stdout.strip() if result.returncode == 0 else 'unknown'
    except (OSError, subprocess.SubprocessError):
        return 'unknown'


def read_directory(directory):
    """Everything disposition reads in one directory, each file once: the anchor's attempts and every manifest's rows by doc."""
    anchor = directory / 'fleet-control.json'
    anchored = anchor.exists()
    attempts = list(read(anchor).get('attempts', {}).values()) if anchored else []
    rows = {}
    for path in directory.glob('*.fleet.json'):
        for row in read(path).get('workers', []):
            rows.setdefault(row.get('doc'), []).append(row)
    return anchored, attempts, rows


def latest_receipts():
    """For every doc, the row receipts(set(), {doc}) ends with for it, from one read of the history: one found-map per doc,
    each attempt admitted for a doc by a row naming that doc or by an earlier row of an attempt already admitted for it."""
    path = Path.home() / '.himmel/launch-refusals.jsonl'
    if not path.exists():
        return {}
    found, holders = {}, {}
    deadline = time.monotonic() + 3
    with path.open() as stream:
        while True:  # t13b-ok: ends at end of file, or raises Refused on the first line read after the 3 s deadline
            line = stream.readline(1048576)
            if not line:
                break
            if time.monotonic() > deadline or (len(line) == 1048576 and not line.endswith('\n')):
                raise Refused('receipt history exceeds bounded read')
            try:
                row = json.loads(line)
            except ValueError:
                continue
            if row.get('v') == 2 and row.get('kind') == 'launch-attempt':
                doc, attempt = row.get('doc'), row.get('attempt_id')
                if any(value is not None and not isinstance(value, str) for value in (doc, attempt)):
                    raise Refused('receipt row cannot be placed')
                docs = set(holders.get(attempt, ())) | ({doc} if doc is not None else set())
                if docs and 'attempt_id' not in row:
                    raise Refused('receipt row has no attempt id')
                for name in docs:
                    found.setdefault(name, {})
                    found[name][attempt] = dict(found[name].pop(attempt, {}), **row)
                    holders.setdefault(attempt, set()).add(name)
    return {name: next((row for row in reversed(list(rows.values())) if row.get('doc') == name), None) for name, rows in found.items()}


class WorkerStates:
    """One run's worker states: worker_state(doc) at most once per doc, and every directory's manifests, anchor and the
    receipt history read once. The answer is still worker_state's own; this only hands it the disposition it would
    otherwise read doc by doc (batched). A directory or history that cannot be read gets None for every doc that needs it:
    worker_state then reads that doc the one-doc way and reports what that read reports. A doc a successfully read
    directory does not name is answered as the one-doc read answers it (legacy: no row, no attempt, no receipt)."""

    def __init__(self):
        self.states, self.directories, self.history = {}, {}, None

    def __call__(self, doc, timeout=10):
        if doc not in self.states:
            self.states[doc] = worker_state(doc, timeout, self.batched(doc))
        return self.states[doc]

    def batched(self, doc):
        try:
            return self._answer(str(Path(doc).resolve()))
        except Exception:  # noqa: BLE001 - whatever cannot be read or placed here is left to the one-doc read
            return None

    def _answer(self, doc):
        directory = Path(doc).parent
        if directory not in self.directories:
            try:
                self.directories[directory] = read_directory(directory)
            except Exception:  # noqa: BLE001 - the whole directory is left to the one-doc read
                self.directories[directory] = None
        if self.directories[directory] is None:
            return None
        anchored, attempts, rows = self.directories[directory]
        rows = rows.get(doc, [])
        if not anchored:
            return 'unknown' if any(row.get('attempt', {}).get('phase') in ('pending', 'committed', 'unknown') for row in rows) else 'legacy'
        for record in attempts:
            if record.get('doc') == doc:
                return record.get('phase', 'unknown')
        if all(row.get('registration') == 'pending' for row in rows):
            if self.history is None:
                try:
                    self.history = latest_receipts()
                except Exception:  # noqa: BLE001 - the history is left to the one-doc read
                    self.history = False
            if self.history is False:
                return None
            last = self.history.get(doc)
            if last and last.get('outcome') in ('refused', 'complete') and all(settles(last, row) for row in rows):
                if named_session_alive(last.get('name'), doc, time.monotonic() + 2):
                    return 'unknown'
                return last['outcome']
        return 'unknown' if any(r.get('doc') == doc and r.get('phase') in ('pending', 'committed', 'unknown') for r in attempts) else 'legacy'


def marker(doc, skip=None):
    try:
        lines = Path(doc).read_text().splitlines()
        return next((line for line in reversed(lines) if re.match(r'^- \d{1,2}:\d{2} [A-Z]', line) and not (skip and re.match(skip, line))), '')
    except (OSError, ValueError):
        return ''


PROJECT_PATTERN = r'(?<![0-9A-Z])[A-Z](?:[A-Z][A-Z0-9]*)?'
KEY_PATTERN = PROJECT_PATTERN + r'-[0-9]+'
TITLE_KEY_RE = re.compile(r'(' + PROJECT_PATTERN + r')-(\d+)((?:\s*\(?\s*(?:[/+,&]\s*)+\(?\s*\d+\b)*)')


def title_keys(line):
    return [('%s-%s' % (p, n)) for p, n, _ in TITLE_KEY_RE.findall(line)] + \
           [('%s-%s' % (p, x)) for p, _, rest in TITLE_KEY_RE.findall(line) for x in re.findall(r'\d+', rest)]


def worker_keys(doc):
    keys = re.findall(KEY_PATTERN + r'(?!\d|-\d{2}-\d{2})', Path(doc).name)
    try:
        for line in Path(doc).read_text().splitlines():
            if line.startswith('## Results'):
                break
            if line.startswith('# '):
                keys.extend(title_keys(line))
            elif re.match(r'^> \*\*(?:Ticket|Owns)(?: tickets)?:\*\*', line):
                keys.extend(re.findall(KEY_PATTERN, line))
    except OSError:
        pass
    return sorted(set(keys))


def session_scan(record, deadline):
    owner = record.get('owner')
    if not isinstance(owner, dict) or not isinstance(owner.get('host'), str) or not isinstance(owner.get('boot'), str):
        return None, False
    local = identity(os.getpid())
    if owner['host'] != local['host']:
        return None, False
    if owner['boot'] != local['boot']:
        return (None, True) if past_boot_of_matched_host(owner['boot']) else (None, False)
    if not has_procfs():
        found = named_claude_pids(record['name'], deadline)
        return None, found == []
    absent = True
    for path in Path('/proc').iterdir():
        if time.monotonic() >= deadline:
            return None, False
        if not path.name.isdigit():
            continue
        try:
            if (path / 'comm').read_text().strip() != 'claude':
                continue
            args = (path / 'cmdline').read_bytes().split(b'\0')
            if not any(a == b'-n' and i + 1 < len(args) and args[i + 1].decode() == record['name'] for i, a in enumerate(args)):
                continue
            if path.joinpath('stat').read_text().rsplit(')', 1)[1].split()[0] in ('Z', 'X'):
                continue
            absent = False
            env = dict(pair.split(b'=', 1) for pair in (path / 'environ').read_bytes().split(b'\0') if b'=' in pair)
            if env.get(b'WORKER_SESSION_DOC') != record['doc'].encode() or env.get(b'WORKER_SESSION_ATTEMPT_ID') != record['attempt_id'].encode():
                continue
            found = identity(int(path.name))
            if int(found['start']) >= record['began_ticks']:
                return found, False
        except (OSError, ValueError, UnicodeError):
            if path.exists():
                absent = False
    return None, absent


def session_evidence(record, deadline):
    return session_scan(record, deadline)[0]


def session_ended(record, deadline):
    if record.get('session') and process_state(record['session']) != 'dead':
        return False
    return session_scan(record, deadline)[1]


def same_receipt(record, row):
    return bool(record.get('attempt_id')) and all(row.get(key) == record.get(key) for key in ('attempt_id', 'name', 'doc', 'family', 'owner'))


def launch_candidates(record, deadline):
    """Processes that could still be this attempt's launch, whatever their name. (carrying, unreadable, complete):
    those whose environment or arguments carry its id (WORKER_SESSION_ATTEMPT_ID or FLEET_LAUNCH_ATTEMPT), and those of
    this user whose command line names the attempt or its doc but whose environment cannot be read. An unreadable candidate
    is not proof of absence: the rule session_scan applies to a named candidate it cannot read, refuse. A process of
    another user, or one that names neither the attempt nor its doc, is not a candidate."""
    wanted = {('%s=%s' % (key, record['attempt_id'])).encode() for key in ('WORKER_SESSION_ATTEMPT_ID', 'FLEET_LAUNCH_ATTEMPT')}
    mentions = (record['name'].encode(), record['doc'].encode())
    me, uid = os.getpid(), os.getuid()
    carrying, unreadable = [], []
    if not has_procfs():
        return carrying, unreadable, False
    for path in Path('/proc').iterdir():
        if time.monotonic() >= deadline:
            return carrying, unreadable, False
        if not path.name.isdigit() or int(path.name) == me:
            continue
        try:
            if path.joinpath('stat').read_text().rsplit(')', 1)[1].split()[0] in ('Z', 'X'):
                continue
            who = (path.name, path.joinpath('comm').read_text().strip())
            args = path.joinpath('cmdline').read_bytes().split(b'\0')
            if wanted & set(args):
                carrying.append(who)
                continue
            try:
                environment = set(path.joinpath('environ').read_bytes().split(b'\0'))
            except OSError:
                real = int(next(line for line in path.joinpath('status').read_text().splitlines() if line.startswith('Uid:')).split()[1])
                if path.exists() and real == uid and any(m in a for m in mentions for a in args):
                    unreadable.append(who)
                continue
            if wanted & environment:
                carrying.append(who)
        except (OSError, ValueError, UnicodeError, StopIteration):
            if path.exists():
                unreadable.append((path.name, '?'))
    return carrying, unreadable, True


def damaged_identities(record):
    return [who for who in ('owner', 'committer') if (who == 'owner' or who in record) and damaged(record.get(who))]


def local_pid_alive(held):
    if not isinstance(held, dict) or type(held.get('pid')) is not int or held['pid'] <= 0:
        return False
    local = identity(os.getpid())
    if held.get('host') != local['host'] or held.get('boot') != local['boot']:
        return False
    try:
        return proc_fields(held['pid'])[0] not in ('Z', 'X')
    except FileNotFoundError:
        return False
    except (OSError, IndexError):
        return True


def settle_blockers(record, outcomes, deadline, owner_record_damaged=False):
    """Why a stuck attempt cannot be settled as refused with no session now; empty when every precondition holds.
    Evidence only: the committed or unknown phase, the process identity of the owner and the committer, one full readable
    session scan, and the attempt's history. It reads no age and no elapsed time; the deadline only bounds the scan."""
    blockers = []
    if record['phase'] not in ('committed', 'unknown'):
        blockers.append('phase is %s (settle takes a committed or unknown attempt)' % record['phase'])
    broken = damaged_identities(record)
    for who in ('owner', 'committer'):
        held = record.get(who)
        if who in broken:
            if not owner_record_damaged:
                blockers.append('%s is not proven dead (unknown) (the record is damaged: add --owner-record-damaged)' % who)
            elif local_pid_alive(held):
                blockers.append('%s pid %s is alive; the record is damaged so pid reuse cannot be ruled out' % (who, held['pid']))
            continue
        state = process_state(held) if held else 'dead'
        if state != 'dead':
            blockers.append('%s is not proven dead (%s)' % (who, state))
    seen = sorted(outcomes & {'launched', 'refused', 'complete'})
    if seen:
        blockers.append('a %s receipt exists (reconcile settles it)' % '/'.join(seen))
    if 'unknown-history' in outcomes:
        blockers.append('the receipt history has a line that cannot be read, so a launched receipt cannot be ruled out')
    if not session_ended(record, deadline):
        blockers.append('a session may exist (the scan did not prove absence)')
    carrying, unreadable, complete = launch_candidates(record, deadline)
    for pid, comm in carrying[:3]:
        blockers.append('a launch may still be starting: process %s (%s) carries the attempt id' % (pid, comm))
    for pid, comm in unreadable[:3]:
        blockers.append('a process of this user that could be the launch cannot be read: %s (%s)' % (pid, comm))
    if not complete:
        blockers.append('the process scan did not finish')
    return blockers


def settle_hint(record, outcomes, deadline):
    """Text for the chief that reads ack. Nothing runs it."""
    blockers = settle_blockers(record, outcomes, deadline)
    flag = ''
    if blockers and damaged_identities(record) and not settle_blockers(record, outcomes, deadline, True):
        blockers, flag = [], ' --owner-record-damaged'
    if blockers:
        return {'settleable': False, 'text': 'not settleable now: ' + '; '.join(blockers)}
    command = 'fleet-manifest.sh runtime settle --manifest %s --doc %s --name %s --attempt-id %s --reason %s --confirm-no-session%s' % (
        shlex.quote(record['manifest']), shlex.quote(record['doc']), shlex.quote(record['name']), shlex.quote(record['attempt_id']), shlex.quote('<why>'), flag)
    return {'settleable': True, 'text': 'settleable now. Only after you have checked that no launch of this worker is still starting, and with <why> replaced by the reason in your own words, type: ' + command}


def settle_attempt(args, attempts, rows, doc, history):
    """The one explicit exit for a committed or unknown attempt whose launcher died with no session ever seen: refused,
    its reservation and family target slot released, its history kept. It runs only when the chief or the operator types
    it (nothing calls it, ack and reconcile only print the hint) and it needs every precondition of settle_blockers."""
    if not args.confirm_no_session:
        raise Refused('settle refused: --confirm-no-session is required')
    reason = (args.reason or '').strip()
    if not reason:
        raise Refused('settle refused: a non-empty --reason is required')
    if re.fullmatch(r'<[^<>]*>|\[[^\[\]]*\]|\{[^{}]*\}', reason):
        raise Refused('settle refused: --reason must give the reason in your own words, not a bracketed placeholder')
    record = attempts.get(args.attempt_id)
    if not record:
        row = history.get(args.attempt_id, {})
        if row.get('outcome') == 'refused' and row.get('cause') in ('settled-no-session', 'settled-damaged-owner') and row.get('doc') == doc:
            return {'replayed': True, 'phase': 'refused', 'cause': row['cause']}
        raise Refused('settle refused: unknown attempt')
    if record['doc'] != doc or record['name'] != args.name:
        raise Refused('settle refused: attempt locator conflict')
    broken = damaged_identities(record)
    if args.owner_record_damaged and not broken:
        raise Refused('settle refused: --owner-record-damaged given but no identity record is damaged')
    blockers = settle_blockers(record, attempt_outcomes({args.attempt_id})[args.attempt_id], time.monotonic() + 5, args.owner_record_damaged)
    if blockers:
        raise Refused('settle refused: ' + '; '.join(blockers))
    evidence = dict(phase=record['phase'], owner='damaged' if 'owner' in broken else 'dead',
                    committer='damaged' if 'committer' in broken else 'dead' if record.get('committer') else None, scan='absent',
                    carriers='none', session=bool(record.get('session')))
    record['cause'] = 'settled-damaged-owner' if args.owner_record_damaged else 'settled-no-session'
    receipt(record, 'refused', reason=reason[:1000], evidence=evidence,
            settled_by=dict(host=socket.gethostname(), pid=os.getpid(), uid=os.getuid()))
    release_reservation(record)
    del attempts[args.attempt_id]
    rows[:] = [w for w in rows if not (w.get('doc') == doc and w.get('attempt', {}).get('attempt_id') == args.attempt_id)]
    return {'phase': 'refused', 'cause': record['cause']}


def end_attempt(args, attempts, rows, history):
    """End one launched attempt named by its attempt id alone, so a doc path that cannot be typed (a NUL byte) cannot strand it.
    It refuses while the worker lives: the attempt must belong to the given manifest (or to one that was archived, then any manifest of the same family names the record), its owner and committer must be proven dead,
    no session may exist and no process may carry the attempt id (ended_blockers, minus the queue lock, which needs the doc).
    It touches no other attempt. It writes one refused receipt (cause ended-by-id, the reason),
    releases the attempt's own reservation and target slot and removes its manifest row, matched by attempt id, never by doc."""
    reason = (args.reason or '').strip()
    if not re.fullmatch(r'[a-z0-9:_-]{1,40}', reason):
        raise Refused('end refused: --reason must be one word, [a-z0-9:_-]{1,40}')
    record = attempts.get(args.attempt_id)
    if not record:
        if history.get(args.attempt_id, {}).get('cause') == 'ended-by-id':
            raise Refused('end refused: attempt already ended')
        raise Refused('end refused: unknown attempt')
    if record['phase'] != 'launched':
        raise Refused('end refused: attempt is %s, only a launched attempt is ended by id' % record['phase'])
    own = Path(record.get('manifest', ''))
    if own.resolve() != Path(args.manifest).resolve() and own.is_file():
        raise Refused('end refused: attempt belongs to another manifest')
    blockers = ended_blockers(record, time.monotonic() + 5, check_lock=False)
    if blockers:
        raise Refused('end refused: ' + '; '.join(blockers))
    record['cause'] = 'ended-by-id'
    receipt(record, 'refused', reason=reason, settled_by=dict(host=socket.gethostname(), pid=os.getpid(), uid=os.getuid()))
    release_reservation(record)
    del attempts[args.attempt_id]
    rows[:] = [w for w in rows if w.get('attempt', {}).get('attempt_id') != args.attempt_id]
    return {'phase': 'refused', 'cause': 'ended-by-id'}


def reconcile(attempts, rows, history, deadline, effects=True):
    """Run under manifest→anchor locks, before admission as well as ack; effects=False settles in memory only (no receipt, no slot release)."""
    settled = set()
    for aid, record in list(attempts.items()):
        if time.monotonic() >= deadline:
            break
        row = history.get(aid, {})
        terminal = ''
        if same_receipt(record, row) and row.get('outcome') in ('refused', 'complete'):
            if row['outcome'] == 'refused' or session_ended(record, deadline):
                terminal = row['outcome']
        elif same_receipt(record, row) and row.get('outcome') == 'launched':
            record['phase'] = 'launched'
        if not terminal and record['phase'] == 'pending' and not record.get('handoff_started') and process_state(record.get('owner')) == 'dead':
            record['cause'] = 'launcher-lost-precommit'
            terminal = 'refused'
        elif not terminal and not live(record.get('owner')) and record['phase'] != 'launched':
            record['phase'] = 'unknown'
        if not terminal and record.get('phase') == 'unknown':
            session = session_evidence(record, min(deadline, time.monotonic() + 1))
            if session:
                record['session'], record['phase'] = session, 'launched'
                if effects:
                    receipt(record, 'launched')
        if not terminal and record.get('phase') == 'launched' and marker(record['doc']) != record.get('initial_marker') and session_ended(record, deadline) and time.monotonic() < deadline and worker_state(record['doc'], max(.01, deadline - time.monotonic())) == 'wrapped':
            terminal = 'complete'
        if terminal:
            if effects:
                receipt(record, terminal)
                release_reservation(record)
            del attempts[aid]
            settled.add(aid)
    rows[:] = [row for row in rows if row.get('attempt', {}).get('attempt_id') not in settled and not (row.get('registration') == 'pending'
        and row.get('attempt', {}).get('attempt_id') not in attempts
        and same_receipt(row.get('attempt', {}), history.get(row.get('attempt', {}).get('attempt_id'), {}))
        and history[row['attempt']['attempt_id']].get('outcome') in ('refused', 'complete'))]
    for row in rows:
        aid = row.get('attempt', {}).get('attempt_id')
        if aid in attempts:
            row['attempt'] = attempts[aid].copy()


def lock_free_without_session(doc, timeout=10, require_no_marker=True):
    script = ('. "$1/ticket-status.sh"; if [ "$3" = 1 ]; then m=$(ts_marker_newest "$2"); rc=$?; [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ] || exit 1; '
              '[ -z "$m" ] || exit 1; fi; if [ -n "${TICKET_STATUS_QUEUE_LOCK:-}" ]; then "$TICKET_STATUS_QUEUE_LOCK" status "$2"; '
              'else bash "$1/../handover/queue-lock.sh" status "$2"; fi >/dev/null 2>&1 || exit 1; _ts_no_live_session_on "$2"')
    try:
        return subprocess.run(['bash', '-c', script, 'fleet-runtime', str(LIB), doc, '1' if require_no_marker else '0'],
                              capture_output=True, timeout=timeout).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def unlaunched(doc, timeout=10):
    return lock_free_without_session(doc, timeout)


def ended_blockers(record, deadline, check_lock=True):
    blockers = []
    if record['phase'] != 'launched':
        blockers.append('phase is %s' % record['phase'])
    for who in ('owner', 'committer'):
        state = process_state(record[who]) if record.get(who) else 'dead'
        if state != 'dead':
            blockers.append('%s is not proven dead (%s)' % (who, state))
    if not session_ended(record, deadline):
        blockers.append('a session may exist')
    carrying, unreadable, complete = launch_candidates(record, deadline)
    if carrying or unreadable or not complete:
        blockers.append('a process may still carry the attempt')
    if check_lock and not blockers and not lock_free_without_session(record['doc'], require_no_marker=False):
        blockers.append('the doc queue lock is not free or a session is live on it')
    return blockers


def settle_ended(attempts, rows, doc, name, keys, effects):
    settled = []
    for aid, record in list(attempts.items()):
        if not (record['doc'] == doc or record['name'] == name or set(record['keys']) & set(keys)) or record['phase'] != 'launched':
            continue
        if ended_blockers(record, time.monotonic() + 5):
            continue
        if effects:
            record['cause'] = 'settled-ended-session'
            receipt(record, 'refused', reason='the session of this launched attempt has ended (owner, committer and session dead, queue lock free)',
                    evidence=dict(phase='launched', owner='dead', committer='dead' if record.get('committer') else None, scan='absent',
                                  carriers='none', session=bool(record.get('session')), lock='free'),
                    settled_by=dict(host=socket.gethostname(), pid=os.getpid(), uid=os.getuid()))
            release_reservation(record)
            rows[:] = [w for w in rows if not (w.get('doc') == record['doc'] and w.get('attempt', {}).get('attempt_id') == aid)]
        del attempts[aid]
        settled.append(aid)
    return settled


def ownership_check(attempts, manifest, doc, name, keys):
    """begin's family ownership refusals, shared with the read-only admit a dry run uses."""
    if any(r['doc'] == doc or r['name'] == name or set(r['keys']) & set(keys) for r in attempts.values()):
        raise Refused('family already owns worker or ticket')
    states = {}
    own_row = False
    for sibling in manifest.parent.glob('*.fleet.json'):
        listed = read(sibling)
        for row in listed.get('workers', []):
            if row.get('registration') != 'pending' and (row.get('doc') == doc or set(worker_keys(row['doc'])) & set(keys)):
                if sibling.resolve() == manifest.resolve() and row.get('doc') == doc and not row.get('attempt') and unlaunched(doc):
                    own_row = True
                    continue
                if row['doc'] not in states:
                    states[row['doc']] = worker_state(row['doc'], 5, ownership=True)
                if states[row['doc']] not in ('wrapped', 'abandoned'):
                    raise Refused('unknown legacy family ownership: %s row %s; its worker state is %s, not wrapped; if that worker is dead, '
                                  'retire the row with: bash %s remove %s %s'
                                  % (sibling, row.get('doc'), states[row['doc']], shlex.quote(str(LIB.parent / 'handover/chief-kit/fleet-manifest.sh')),
                                     shlex.quote(str(sibling)), shlex.quote(str(row.get('doc')))))
    return own_row


def joined_attempt(attempts, doc, attempt_id):
    record = attempts.get(attempt_id) if attempt_id else None
    if not record or record['doc'] != doc or record['phase'] not in ('committed', 'launched'):
        return None
    chain = ancestors()
    if any(isinstance(holder, dict) and holder.get('pid') in chain and live(holder) for holder in (record.get('owner'), record.get('session'))):
        return record
    return None


def occupied(attempts):
    return sum(r['phase'] in ('committed', 'unknown', 'launched') for r in attempts.values())


def resolve_read_only(manifest):
    value = snapshot(manifest)
    attempts = read(manifest.parent / 'fleet-control.json').get('attempts', {})
    reconcile(attempts, read(manifest).get('workers', []), receipts(set(attempts)), time.monotonic() + 3, effects=False)
    return dict(value, occupied=occupied(attempts))


def admit_read_only(manifest, doc, name, join=''):
    """The admission a real launch's begin and check make, with no lock, no write and no receipt."""
    value = snapshot(manifest)
    if value['mode'] != 'active':
        raise Refused('fleet-paused')
    attempts = read(manifest.parent / 'fleet-control.json').get('attempts', {})
    reconcile(attempts, read(manifest).get('workers', []), receipts(set(attempts)), time.monotonic() + 5, effects=False)
    doc = str(Path(doc).resolve())
    joined = joined_attempt(attempts, doc, join)
    if not joined:
        settle_ended(attempts, [], doc, name, worker_keys(doc), effects=False)
        ownership_check(attempts, manifest, doc, name, worker_keys(doc))
    return dict(value, joined=joined['attempt_id'] if joined else None)


def peer_rows_of(manifest, data):
    rows = []
    for source in {manifest, *manifest.parent.glob('*.fleet.json')}:
        peer = read(source)
        for row in peer.get('workers', []):
            rows.append(dict(row, ownership='unverified') if peer.get('control') != data.get('control') else row)
    return rows


def ack_listing(value, attempts, peer_rows, history, deadline):
    inflight = [r for r in attempts.values() if r['phase'] in ('pending', 'committed')]
    unknown = [r for r in attempts.values() if r['phase'] == 'unknown']
    legacy = {}
    current_docs = {record['doc'] for record in attempts.values()}
    for row in peer_rows:
        if row['doc'] in current_docs or (row.get('ownership') != 'unverified' and row.get('registration') == 'pending' and not row.get('attempt')):
            continue
        if row.get('ownership') != 'unverified' and row.get('registration') == 'pending' and history.get(row.get('attempt', {}).get('attempt_id'), {}).get('outcome') in ('refused', 'complete'):
            continue
        if time.monotonic() >= deadline or worker_state(row['doc'], max(.01, deadline - time.monotonic())) != 'wrapped':
            legacy[row['doc']] = dict(doc=row['doc'], label=row.get('label'),
                                      attempt_id=row.get('attempt', {}).get('attempt_id'), phase='legacy-unknown')
    hint_deadline, outcomes = time.monotonic() + 3, attempt_outcomes({r['attempt_id'] for r in unknown})
    return dict(value, in_flight=inflight,
                unknown=[dict(r, settle_hint=settle_hint(r, outcomes[r['attempt_id']], hint_deadline)) for r in unknown],
                legacy_unknown=list(legacy.values()), quiescent=value['mode'] != 'active' and not attempts and not legacy,
                launched=[r for r in attempts.values() if r['phase'] == 'launched'])


def ack_read_only(manifest):
    value = snapshot(manifest)
    attempts = read(manifest.parent / 'fleet-control.json').get('attempts', {})
    data = read(manifest)
    rows = data.get('workers', [])
    peer_rows = peer_rows_of(manifest, data)
    history = receipts(set(attempts) | {row.get('attempt', {}).get('attempt_id') for row in peer_rows})
    deadline = time.monotonic() + 5
    reconcile(attempts, rows, history, deadline, effects=False)
    return ack_listing(value, attempts, peer_rows, history, deadline)


def attempt_holder(record):
    """(who, pid, unproven): the first live identity of an attempt, else the names not proven dead."""
    unproven = []
    for who in ('owner', 'session'):
        process = record.get(who)
        if who == 'session' and process is None:
            found, ended = session_scan(record, time.monotonic() + 3)
            if found:
                return who, found['pid'], []
            if not ended:
                unproven.append(who)
            continue
        state = process_state(process)
        if state == 'live':
            return who, process['pid'], []
        if state == 'unknown':
            unproven.append(who)
    return None, None, unproven


def key_held(bucket, key):
    """Every live holder of a worker doc for KEY among the bucket's manifests, one dict per doc, sorted by doc.
    A row with no attempt record is read by worker_state. Refused on unverified ownership or any unknown row,
    even beside a live one: neither proves the key free. An attempt with no session record is scanned for one.
    A fleet-control.json attempt that no manifest row covers is held by a scanned session, and refused when
    its owner or recorded session is not proven dead."""
    if not key or not re.fullmatch(KEY_PATTERN, key):
        raise Refused('key-held needs a ticket key such as TEST-1')
    if not bucket or not Path(bucket).is_dir():
        raise Refused('key-held: no bucket directory %s' % bucket)
    root = Path(os.path.realpath(bucket))
    holders, covered = {}, set()
    for path in sorted(root.glob('*.fleet.json')):
        for row in owned_rows(path):
            doc = row.get('doc')
            covered.add(doc)
            if not doc or key not in worker_keys(doc):
                continue
            if row.get('ownership') == 'unverified':
                raise Refused('key-held: unverified ownership of %s in %s' % (doc, path))
            resolve(doc, str(path))
            record = row.get('attempt')
            if not record:
                state = worker_state(doc, 5, ownership=True)
                if state == 'live':
                    holders.setdefault(doc, {'key': key, 'doc': doc, 'manifest': str(path), 'holder': 'worker'})
                elif state not in ('wrapped', 'abandoned'):
                    raise Refused('key-held: cannot prove the worker of %s in %s has ended; its worker state is %s' % (doc, path, state))
                continue
            who, pid, unproven = attempt_holder(record)
            if who:
                holders.setdefault(doc, {'key': key, 'doc': doc, 'manifest': str(path), 'holder': who, 'pid': pid})
            elif unproven:
                raise Refused('key-held: cannot prove the %s of %s in %s is dead' % (' and '.join(unproven), doc, path))
    anchor = root / 'fleet-control.json'
    for record in read(anchor).get('attempts', {}).values() if anchor.exists() else ():
        doc = record['doc']
        if doc in covered or key not in worker_keys(doc):
            continue
        who, pid, unproven = attempt_holder(record)
        if who == 'session' and record.get(who) is None:
            holders.setdefault(doc, {'key': key, 'doc': doc, 'manifest': str(anchor), 'holder': who, 'pid': pid})
        elif who or unproven:
            raise Refused('key-held: no manifest covers %s in %s and its %s is not proven dead' % (doc, anchor, who or ' and '.join(unproven)))
    return [holders[doc] for doc in sorted(holders)]


def run(args):
    if args.read_only and args.op != 'ack':
        raise Refused('--read-only is only for ack')
    if args.owner_record_damaged and args.op != 'settle':
        raise Refused('--owner-record-damaged is only for settle')
    if args.op == 'disposition':
        return disposition(args.doc)
    if args.op == 'reservation':
        manifest = resolve(args.doc, args.manifest)
        if manifest is None:
            return False
        record = read(manifest.parent / 'fleet-control.json').get('attempts', {}).get(args.attempt_id)
        if not record:
            return False
        return has_reservation(record, args.pid)
    if args.op == 'protected':
        return protected(args.doc)
    if args.op == 'unlaunched':
        return unlaunched(args.doc)
    if args.op == 'owners':
        return owned_rows(args.manifest)
    if args.op == 'release':
        caller(args.pid)
        terminal = receipts({args.attempt_id}).get(args.attempt_id, {})
        if terminal.get('outcome') not in ('refused', 'complete'):
            raise Refused('reservation has no definite terminal receipt')
        manifest = resolve(terminal['doc'], args.manifest or terminal.get('manifest', ''))
        if manifest is None:
            raise Refused('terminal reservation has no family reference')
        with lock(manifest), lock(manifest.parent / 'fleet-control.json'):
            control = read(manifest.parent / 'fleet-control.json')
            current = control.get('attempts', {}).get(args.attempt_id)
            if current and (not same_receipt(current, terminal) or terminal['outcome'] == 'complete' and not session_ended(current, time.monotonic() + 1)):
                raise Refused('terminal reservation still has possible session')
            release_reservation(terminal)
        return {'released': args.attempt_id}
    if args.op == 'stamp':
        argv = parent_argv()
        if len(argv) < 2 or Path(os.fsdecode(argv[1])).resolve() != LIB / 'usage-preflight.sh':
            raise Refused('only the real resource preflight stamps admission')
    manifest = Path(args.manifest).absolute() if args.op in ('ack', 'reconcile', 'end') and args.manifest else resolve(args.doc, args.manifest)
    if manifest is None:
        if args.op == 'settle':
            raise Refused('settle refused: the doc is not a managed worker')
        return {'managed': False, 'administrative': bool(args.doc and (Path(args.doc).resolve().parent / 'fleet-control.json').exists())}
    anchor = manifest.parent / 'fleet-control.json'
    if args.op == 'ack' and args.read_only:
        return dict(ack_read_only(manifest), managed=True)
    if args.op in ('resolve', 'admit'):
        value = admit_read_only(manifest, args.doc, args.name, args.join_attempt) if args.op == 'admit' else resolve_read_only(manifest)
        return dict(value, managed=True, manifest=str(manifest), slots=str(slots_root()))
    note_boots()
    with lock(manifest), lock(anchor):
        value = snapshot(manifest)
        control = read(anchor)
        attempts = control.setdefault('attempts', {})
        data = read(manifest)
        rows = data.setdefault('workers', [])
        doc = str(Path(args.doc).resolve()) if args.doc else ''
        peer_rows = peer_rows_of(manifest, data) if args.op in ('ack', 'reconcile') else []
        history = receipts(set(attempts) | {args.attempt_id} | {row.get('attempt', {}).get('attempt_id') for row in peer_rows})
        if args.op == 'ended-attempts':
            settled = settle_ended(attempts, rows, doc, '', [], effects=True)
            if settled:
                publish(anchor, control)
                publish(manifest, data)
            return {'managed': True, 'settled': settled}
        if args.op in ('ack', 'reconcile', 'begin', 'check', 'commit'):
            deadline = time.monotonic() + 5
            reconcile(attempts, rows, history, deadline)
            publish(anchor, control)
            publish(manifest, data)
        if args.op == 'check':
            if value['mode'] != 'active':
                raise Refused('fleet-paused')
            return dict(value, managed=True, manifest=str(manifest), slots=str(slots_root()))
        if args.op in ('ack', 'reconcile'):
            return ack_listing(value, attempts, peer_rows, history, deadline)
        if not re.fullmatch(r'[A-Za-z0-9-]{1,80}', args.attempt_id):
            raise Refused('invalid attempt id')
        if args.op == 'end':
            result = end_attempt(args, attempts, rows, history)
            publish(anchor, control)
            publish(manifest, data)
            return result
        if args.op == 'settle':
            result = settle_attempt(args, attempts, rows, doc, history)
            if not result.get('replayed'):
                publish(anchor, control)
                publish(manifest, data)
            return result
        record = attempts.get(args.attempt_id)
        if args.op == 'begin':
            if record:
                authorized(record, args.pid)
                if record['doc'] != doc or record['phase'] != 'pending':
                    raise Refused('attempt replay')
                return record
            if args.attempt_id in history:
                raise Refused('attempt already has receipt history')
            keys = worker_keys(doc)
            joined = joined_attempt(attempts, doc, args.join_attempt)
            if joined:
                return {'joined': joined['attempt_id'], 'phase': joined['phase']}
            if settle_ended(attempts, rows, doc, args.name, keys, effects=True):
                publish(anchor, control)
                publish(manifest, data)
            own_row = ownership_check(attempts, manifest, doc, args.name, keys)
            matches = [w for w in rows if w.get('doc') == doc]
            if own_row and len(matches) == 1 and not matches[0].get('attempt'):
                matches[0]['registration'] = 'pending'
            if not matches:
                result = subprocess.run(['bash', '-c', '. "$1/worker-identity.sh"; worker_label "$2"',
                                         'fleet-runtime', str(LIB), doc], capture_output=True, text=True, timeout=5, check=True)
                matches = [dict(doc=doc, label=result.stdout.strip(), lane=args.lane, registration='pending', added=time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()))]
                rows.extend(matches)
            if len(matches) != 1 or matches[0].get('attempt') or matches[0].get('registration') != 'pending':
                raise Refused('worker must have exactly one pending registration')
            record = dict(attempt_id=args.attempt_id, phase='pending', doc=doc, name=args.name, keys=keys,
                          manifest=str(manifest),
                          family=value['family'], control_generation=value['generation'], owner=caller(args.pid),
                          began_ticks=uptime_ticks(),
                          initial_marker=marker(doc),
                          receipt={'v': 2, 'kind': 'launch-attempt', 'attempt_id': args.attempt_id})
            attempts[args.attempt_id] = record
            matches[0]['attempt'] = record.copy()
            publish(anchor, control)
            publish(manifest, data)
            receipt(record, 'attempt-started')
            return record
        if not record:
            row = history.get(args.attempt_id, {})
            if (args.op == 'finish' or (args.op == 'outcome' and args.phase == 'refused')) and row.get('outcome') == 'refused' and row.get('doc') == doc:
                return {'replayed': True, 'phase': 'refused', 'cause': row.get('cause')}
            raise Refused('unknown attempt')
        if record['doc'] != doc or record['name'] != args.name:
            raise Refused('attempt locator conflict')
        authorized(record, args.pid)
        if args.op == 'stamp':
            owner = caller(args.pid)
            slot = Path(args.slot).absolute()
            if record['phase'] != 'pending' or slot.parent != slots_root() or slot.is_symlink() or (slot / 'name').read_text().rstrip('\n') != args.name:
                raise Refused('reservation worker or root conflict')
            if value['mode'] != 'active' or value['generation'] != record['control_generation']:
                raise Refused('fleet-paused or reservation generation changed')
            try:
                holder = (slots_root() / '.admit/pid').read_text().strip()
            except FileNotFoundError:
                holder = ''
            if holder != str(os.getppid()):
                raise LockLost('reservation admission lock is not held by preflight')
            publish(slot / 'managed.json', {'attempt_id': args.attempt_id, 'owner': owner})
            record['reservation'] = {'path': str(slot), 'owner': owner}
            publish(anchor, control)
            return {'stamped': args.attempt_id}
        if args.op == 'handoff':
            if record['phase'] != 'pending' or value['mode'] != 'active' or value['generation'] != record['control_generation']:
                raise Refused('fleet-paused or handoff conflict')
            record['handoff_started'] = True
            publish(anchor, control)
            return record
        if args.op == 'commit':
            if value['mode'] != 'active' or value['generation'] != record['control_generation']:
                raise Refused('fleet-paused or generation changed')
            if record['phase'] != 'pending':
                raise Refused('attempt already committed or unknown')
            if not has_reservation(record, args.pid):
                raise Refused('attempt has no process-bound resource reservation')
            if occupied(attempts) >= value['target']:
                raise Refused('family target reached')
            record['phase'] = 'committed'
            record['committer'] = caller(args.pid)
            publish(anchor, control)
            return record
        if args.op == 'finish':
            if record['phase'] == 'launched':
                return {'phase': 'launched', 'cause': record.get('cause')}
            args.op = 'outcome'
            args.phase = 'refused' if record['phase'] == 'pending' and not record.get('handoff_started') else 'unknown'
        if args.op == 'outcome':
            if args.phase == 'complete' and not session_ended(record, time.monotonic() + 1):
                raise Refused('complete outcome still has possible session')
            if args.phase == 'launched' and record['phase'] == 'pending':
                raise Refused('launched receipt has no spawn commitment')
            if args.phase == 'refused' and record['phase'] != 'pending' and not args.spawn_failed:
                raise Refused('committed attempt needs affirmative terminal evidence')
            if args.phase == 'refused':
                record['cause'] = 'spawn-failed' if args.spawn_failed else 'fleet-paused' if value['mode'] != 'active' or value['generation'] != record['control_generation'] else 'prelaunch-refused'
            outcome = {'unknown': 'indeterminate', 'launched': 'launched', 'refused': 'refused', 'complete': 'complete'}[args.phase]
            receipt(record, outcome)
            if args.phase in ('refused', 'complete'):
                release_reservation(record)
                del attempts[args.attempt_id]
                rows[:] = [w for w in rows if not (w.get('doc') == doc and w.get('attempt', {}).get('attempt_id') == args.attempt_id)]
            else:
                record['phase'] = args.phase
                if args.phase == 'launched':
                    session = session_evidence(record, time.monotonic() + 1)
                    if session:
                        record['session'] = session
                for row in rows:
                    if row.get('attempt', {}).get('attempt_id') == args.attempt_id:
                        row['attempt'] = record.copy()
            publish(anchor, control)
            publish(manifest, data)
            return {'phase': args.phase, 'cause': record.get('cause')}
    raise Refused('unknown operation')


def main():
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument('op', choices=['resolve', 'admit', 'check', 'begin', 'handoff', 'commit', 'outcome', 'finish', 'ack', 'reconcile', 'run', 'release', 'stamp', 'protected', 'disposition', 'owners', 'reservation', 'settle', 'end', 'ended-attempts', 'unlaunched', 'key-held'])
    parser.add_argument('key', nargs='?', default='')
    parser.add_argument('--bucket', default='')
    parser.add_argument('--doc', default='')
    parser.add_argument('--manifest', default='')
    parser.add_argument('--name', default='')
    parser.add_argument('--attempt-id', default='')
    parser.add_argument('--join-attempt', default='')
    parser.add_argument('--pid', type=int, default=os.getppid())
    parser.add_argument('--phase', choices=['refused', 'unknown', 'launched', 'complete'])
    parser.add_argument('--slot', default='')
    parser.add_argument('--lane', choices=['native', 'openrouter', 'deepseek', 'api'], default='native')
    parser.add_argument('--reason', default='')
    parser.add_argument('--confirm-no-session', action='store_true')
    parser.add_argument('--owner-record-damaged', action='store_true')
    parser.add_argument('--read-only', action='store_true')
    parser.set_defaults(spawn_failed=False)
    argv = sys.argv[1:]
    command = argv[argv.index('--') + 1:] if '--' in argv else []
    options = argv[:argv.index('--')] if '--' in argv else argv
    if sum(option == '--attempt-id' or option.startswith('--attempt-id=') for option in options) > 1:
        print('fleet-runtime: fleet-paused: settle refused: one --attempt-id only; an attempt is ended by name, never by list or glob', file=sys.stderr)
        return 10
    args = parser.parse_args(options)
    try:
        if args.key and args.op != 'key-held':
            raise Refused('a positional key is only for key-held')
        if args.op == 'key-held':
            held = key_held(args.bucket, args.key)
            if not held:
                print('fleet-runtime: no live worker holds %s' % args.key, file=sys.stderr)
                return 1
            for holder in held:
                print(json.dumps(holder))
            return 0
        if args.op == 'run':
            if not command:
                raise Refused('missing supervised command')
            os.environ['FLEET_LAUNCH_WORKER_INTENT'] = '1'
            args.op = 'begin'
            args.pid = os.getpid()
            args.attempt_id = str(uuid.uuid4())
            managed = run(args).get('managed') is not False
            env = dict(os.environ, CADENCE_USAGE_WORKER=args.name, CADENCE_USAGE_CALLER_PID=str(os.getpid()))
            env.pop('CADENCE_USAGE_LAUNCH', None)
            if managed:
                env.update(FLEET_LAUNCH_DOC=args.doc, FLEET_LAUNCH_ATTEMPT=args.attempt_id,
                           FLEET_LAUNCH_MANIFEST=str(resolve(args.doc, args.manifest)), CADENCE_USAGE_LAUNCH='1')
            preflight = subprocess.run(['bash', str(LIB / 'usage-preflight.sh')], env=env, capture_output=True, text=True, timeout=PREFLIGHT_TIMEOUT)
            if preflight.returncode or preflight.stdout.strip() != 'PROCEED':
                if managed:
                    args.op, args.phase = 'outcome', 'refused'
                    run(args)
                    args.op = 'release'
                    run(args)
                raise Refused('scheduled launch preflight refused: ' + preflight.stdout.strip())
            if not managed:
                return subprocess.call(command)
            args.op = 'commit'
            try:
                run(args)
            except Refused:
                args.op, args.phase = 'outcome', 'refused'
                run(args)
                args.op = 'release'
                run(args)
                raise
            child_env = {key: value for key, value in os.environ.items() if not key.startswith('FLEET_LAUNCH_')}
            child_env.update(WORKER_SESSION_DOC=args.doc, WORKER_SESSION_ATTEMPT_ID=args.attempt_id)
            try:
                proc = subprocess.Popen(command, env=child_env)
            except OSError:
                args.op, args.phase, args.spawn_failed = 'outcome', 'refused', True
                run(args)
                args.op = 'release'
                run(args)
                raise
            rc = proc.wait()
            args.op, args.phase = 'outcome', 'complete'
            run(args)
            args.op = 'release'
            run(args)
            return rc
        print(json.dumps(run(args)))
    except LockLost as error:
        print('fleet-runtime: fleet-paused: ' + str(error), file=sys.stderr)
        return 12
    except (Refused, OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        print('fleet-runtime: fleet-paused: ' + str(error), file=sys.stderr)
        return 10
    except Exception as error:
        if args.op != 'key-held':
            raise
        print('fleet-runtime: fleet-paused: key-held failed closed: %s: %s' % (type(error).__name__, error), file=sys.stderr)
        return 10
    return 0


if __name__ == '__main__':
    sys.exit(main())
