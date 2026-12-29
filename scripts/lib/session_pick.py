#!/usr/bin/env python3
# standalone-cli: operator — before a count over recorded sessions, to list the ones it may open
"""Which recorded sessions may a count open? Decides it from names, folders, marks and dates, and opens no session itself.

A session that worked in a private (salus) folder stays out, and so does every session about which one of the checks is in doubt.
A name is private when it holds salus or phi, or a name from the list that the leak scan reads (HIMMEL_LEAK_DENYLIST, else
~/.claude/himmel-leak-denylist.txt, one name per line). Without that list, or with an empty one, no session may be opened.
The checks, in this order:
  1. The name of the record folder. It belongs to a worktree of the project, is no link, names nothing private, and is shorter than the CUT
     characters at which Claude Code cuts it. A ticket number in it must be in the local ticket copy, and that ticket must name nothing private.
  2. The folder itself. It is a worktree of the main checkout that exists now, no link, and neither marked nor listed as private
     (salus_marked.py and worker_ledger.py, both, because each knows a list or a marker that the other one doesn't).
  3. The file names. <id>.jsonl is a session, <id>/subagents/**.jsonl are its helpers. A link or an unclear name leaves the session out.
  4. The marks that the hook phi-read-mark.sh sets, one file per session id. A helper counts with its session.
  5. The dates of all its files together. The first of them was made on FIRST_DAY or later and before the counted days end. The latest
     change came when these days began or later. So a session that began before these days and was last changed after them is in, also when
     no line comes from them: count by the dates of the lines. On FIRST_DAY every new session surely ran with that hook, so no caller can
     go below it.
A folder that is left out by 1 or 2 is counted, and only the file names in it are read. A session is left out whole when its id stands
anywhere in a name there, at the top level or one level below. When a folder of records cannot be listed, no session may be opened.

Two things cannot be seen from outside: a session that was copied from a marked one has no mark of its own, and a session begun in a/b has the
same coded name as a worktree called a-b.

The caller names the use. There is one, and no default:
  numbers   the run puts out numbers only, never words from the sessions. The main checkout is in only on request.

Python:   taken, left = select('numbers', ['2026-12-20', '2026-12-22']); print(report(taken, left))
          Each entry of taken is [session id, [its files, the main record first], bytes]. The days count from the first to the last one.
          Call still_ok(session id, files) directly before you open a session: it reads the marks again.
Command:  python3 -I scripts/lib/session_pick.py --use numbers --from DAY --to DAY [--main-checkout] [--files OUT]
          Prints the report, which holds numbers only. --files writes the paths of the files that may be opened, one per line, into a new
          file that only you can read. Beside it a file <OUT>.<random letters> can stay behind when it cannot be deleted.
          A session that is marked, or whose file is gone or became a link, while the list is written ends the run without a list:
          run it again. Another plain file with the same name is not noticed.
          Exit 0, or 2 when no session may be opened at all: the reason stands on stderr.
"""
import argparse
import contextlib
import importlib.util
import os
import re
import stat
import subprocess
import sys
import tempfile
import time
from collections import Counter
from datetime import date, datetime, timedelta

FIRST_DAY = '2026-11-30'
CHECKOUT = 'himmel'
USES = ('numbers',)
UUID = re.compile(r'[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}')
MARK = re.compile(r'[A-Za-z0-9-]{1,64}')
SALUS = re.compile(r'salus|(?<![a-z])phi(?![a-z])', re.I)
CUT = 200
LINK = ''
SCRIPTS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

FOLDERS = {'salus-name': 'name says private',
           'other-folder': 'not a worktree of the project',
           'main': 'main checkout, not asked for',
           'cut-name': 'name cut or a link, so unclear',
           'ticket': 'ticket names something private or is not in the local copy',
           'number': 'the same for another number that may be a ticket',
           'gone': 'does not exist now, or a link',
           'foreign': 'exists, but is no worktree of the main checkout',
           'rooted': 'marked or listed as private',
           'holds': 'a listed private folder lies inside'}
SESSIONS = {'no-id': 'unclear file name',
            'elsewhere': 'also has records in a left-out folder',
            'link': 'a link among its files',
            'no-main': 'main record not found',
            'marked': 'marked as private',
            'date': 'unclear date',
            'before': f'begun before {FIRST_DAY}',
            'other-days': 'nothing from the counted days',
            'late': 'marked or changed during the run'}


class Stop(Exception):
    """No session may be opened. The message is safe to print."""


def marks(folder):
    try:
        found = {name for name in os.listdir(folder) if MARK.fullmatch(name)}
    except OSError:
        raise Stop('the folder of marks is missing or cannot be read') from None
    if not found:
        raise Stop('the folder of marks is empty')
    return found


def midnight(day):
    return datetime.combine(day, datetime.min.time()).timestamp()


def span(days):
    """Start of the first and end of the last counted day."""
    try:
        parsed = sorted(date.fromisoformat(d) for d in days)
        clear = parsed and [d.isoformat() for d in parsed] == sorted(days)
    except (TypeError, ValueError):
        clear = False
    if not clear:
        raise Stop('a day is not written as YYYY-MM-DD')
    if parsed[0] < date.fromisoformat(FIRST_DAY):
        raise Stop(f'no day before {FIRST_DAY} can be counted')
    return midnight(parsed[0]), midnight(parsed[-1] + timedelta(days=1))


def coded(path):
    """The name of the record folder that Claude Code makes for a session begun in path."""
    return re.sub(r'[^A-Za-z0-9]', '-', path)


def load(path):
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location(os.path.basename(path)[:-len('.py')], os.path.join(SCRIPTS, path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def private_names():
    path = os.environ.get('HIMMEL_LEAK_DENYLIST') or home('.claude', 'himmel-leak-denylist.txt')
    try:
        with open(path, encoding='utf-8') as f:
            listed = [line.rstrip('\r\n') for line in f]
    except (OSError, UnicodeDecodeError):
        raise Stop('the list of private names is missing or cannot be read') from None
    listed = [name for name in listed if name.strip() and not name.startswith('#')]
    if not listed:
        raise Stop('the list of private names is empty')
    written = [coded(name) for name in listed if re.search('[A-Za-z0-9]', name)]
    return re.compile('|'.join([SALUS.pattern, *map(re.escape, listed + written)]), re.I)


def private_check(main, secret):
    """(why a folder is private, from names, markers and lists only, or None; salus_marked(), which also asks git)

    It needs both checks of the repository and every list they read. salus_marked() says yes to every folder when it cannot read one of its
    lists, so asking about the main checkout shows that too. A listed folder inside the main checkout leaves out only the main checkout when
    it stands in a list of ~/.config/himmel/phi. In a list that salus_marked() reads (claude-codex, claude-glm) it still stops the run,
    because salus_marked() then says yes to every worktree too.
    """
    try:
        module = load('handover/chief-kit/salus_marked.py')
        salus_marked, marked_or_listed = module.salus_marked, module._dir_marked
        ledger = load('eval/worker-digest/worker_ledger.py')
        read_roots, salus_rooted = ledger._roots, ledger.salus_rooted
    except Exception:
        raise Stop('a check for private folders cannot be loaded') from None
    try:
        roots = read_roots('phi-roots') + read_roots('egress-denylist')
    except Exception:
        raise Stop('a list of private folders cannot be read') from None

    def private(folder):
        real = os.path.realpath(folder).rstrip('/') + '/'
        if secret.search(folder) or secret.search(real) or salus_rooted(folder, roots) \
                or marked_or_listed(os.path.abspath(folder)) or marked_or_listed(os.path.realpath(folder)):
            return 'rooted'
        return 'holds' if any((root.rstrip('/') + '/').startswith(real) for root in roots) else None

    if private(main) == 'rooted' or linked_git(main) or salus_marked(main):
        raise Stop('the main checkout counts as private, or a list of private folders cannot be read')
    return private, salus_marked


def existing(worktrees):
    """({coded name: [folders]}, coded beginnings that belong to a neighbour of a worktree folder, worktree folders that don't exist)

    Two folders can have the same coded name, and a neighbour called <folder>-x gives names that begin like those of <folder>.
    """
    found, strangers, absent = {}, [], 0
    for root in worktrees:
        own, near = coded(root + '/'), os.path.dirname(root)
        try:
            with os.scandir(root) as it:
                for e in it:
                    if e.is_symlink() or e.is_dir():
                        found.setdefault(coded(e.path), []).append(e.path)
            beside = [coded(os.path.join(near, name) + '/') for name in os.listdir(near)]
        except FileNotFoundError:
            absent += 1
            continue
        except OSError:
            raise Stop('a folder of worktrees cannot be read') from None
        strangers += [c for c in beside if c.startswith(own) and c != own]
    return found, tuple(strangers), absent


def linked_git(folder):
    """Is a part of the folder's git data a link? Asked before git reads any of it, and only about a folder that no name, marker or list calls private."""
    dot = os.path.join(folder, '.git')
    if os.path.islink(dot):
        return True
    admin = dot
    if os.path.isfile(dot):
        try:
            with open(dot, encoding='utf-8') as f:
                pointer = re.fullmatch(r'gitdir: (.+)\n?', f.read(5000))
        except (OSError, UnicodeDecodeError):
            return False
        if not pointer:
            return False
        admin = os.path.join(folder, pointer[1])
    return any(os.path.islink(path) for path in [admin, *(os.path.join(admin, n) for n in ('HEAD', 'commondir', 'gitdir', 'worktrees'))])


def is_worktree(folder, main):
    """Is it a real folder that git keeps as a worktree of the main checkout? A copy is none: git's entry names the original."""
    dot = os.path.join(folder, '.git')
    if os.path.islink(folder) or os.path.islink(dot) or not os.path.isfile(dot):
        return False
    try:
        with open(dot, encoding='utf-8') as f:
            pointer = re.fullmatch(r'gitdir: (.+)\n?', f.read(5000))
        if not pointer:
            return False
        admin = os.path.realpath(os.path.join(folder, pointer[1]))
        named = os.path.join(admin, 'gitdir')
        if os.path.dirname(admin) != os.path.realpath(os.path.join(main, '.git', 'worktrees')) \
                or os.path.islink(named) or not os.path.isfile(named):
            return False
        with open(named, encoding='utf-8') as f:
            back = os.path.realpath(os.path.join(admin, os.path.dirname(f.read(5000))))
    except (OSError, UnicodeDecodeError):
        return False
    return back == os.path.realpath(folder)


def ticket_is_plain(number, tickets, known, secret):
    if number not in known:
        try:
            with open(os.path.join(tickets, f'{CHECKOUT.upper()}-{number}.md'), encoding='utf-8') as f:
                known[number] = not secret.search(f.read())
        except (OSError, UnicodeDecodeError):
            known[number] = False
    return known[number]


def name_reason(name, beginnings, strangers, tickets, known, secret):
    """Why the name of a record folder leaves it out, or None.

    A clear ticket number stands behind the project's name or at the very beginning. Every other number that may be a ticket is looked up
    too: one of 4 or 5 digits, and one that is written without the hyphen or runs into a word.
    """
    if secret.search(name):
        return 'salus-name'
    own = next((b for b in beginnings if name.startswith(b)), None)
    if not own or name.startswith(strangers):
        return 'other-folder'
    if len(name) >= CUT:
        return 'cut-name'
    rest = name[len(own):].lower()
    clear = re.findall(rf'(?<![a-z0-9]){CHECKOUT}-([0-9]+)(?![a-z0-9])', rest) + re.findall(r'^([0-9]{4,5})(?=-[a-z]|$)', rest)
    maybe = re.findall(rf'{CHECKOUT}-*([0-9]+)', rest) + re.findall(r'(?<![a-z0-9])([0-9]{4,5})(?![a-z0-9])', rest)
    for numbers, reason in ((clear, 'ticket'), (maybe, 'number')):
        if not all(ticket_is_plain(n, tickets, known, secret) for n in numbers):
            return reason
    return None


def place_reason(here, main, private, salus_marked):
    """Why the folders behind a name leave it out, or None. All of them have to be fine, because the name doesn't say which one it was."""
    why = {private(d) for d in here}
    if why - {None}:
        return 'rooted' if 'rooted' in why else 'holds'
    if not here or any(os.path.islink(d) or not os.path.isdir(d) for d in here):
        return 'gone'
    if not all(is_worktree(d, main) and not linked_git(d) for d in here):
        return 'foreign'
    return 'rooted' if any(salus_marked(d) for d in here) else None


def listing(folder):
    """[(session id or None, is it the main record, path)] of an allowed folder. LINK or None in place of a path leaves the session out.

    Looks only at the top level of the folder and into <id>/subagents.
    """
    out = []

    def helpers(sid, path):
        with os.scandir(path) as it:
            for e in it:
                if e.is_symlink():
                    out.append((sid, False, LINK))
                elif e.is_dir():
                    helpers(sid, e.path)
                elif e.name.endswith('.jsonl'):
                    out.append((sid, False, e.path if e.is_file() else None))

    with os.scandir(folder) as it:
        for e in it:
            if e.name.endswith('.jsonl'):
                sid = e.name[:-len('.jsonl')]
                path = LINK if e.is_symlink() else e.path if e.is_file() else None
                out.append((sid if UUID.fullmatch(sid) else None, True, path))
            elif UUID.fullmatch(e.name):
                sub = os.path.join(e.path, 'subagents')
                if e.is_symlink() or os.path.islink(sub):
                    out.append((e.name, False, LINK))
                    continue
                try:
                    os.lstat(sub)
                except (FileNotFoundError, NotADirectoryError):
                    continue
                helpers(e.name, sub)
    return out


def named(folder):
    """The session ids that stand anywhere in a name of a left-out folder, at its top level and one level below, in any case of letters."""
    with os.scandir(folder) as it:
        entries = list(it)
    names = [e.name for e in entries]
    for e in entries:
        if e.is_dir():
            names += os.listdir(e.path)
    return {found.group() for name in names for found in UUID.finditer(name.lower())}


def times(paths):
    """{path: (made, last changed, bytes)} from the file system. A file without a clear date of making is missing."""
    out, rest = {}, []
    for path in paths:
        try:
            st = os.lstat(path)
        except OSError:
            continue
        if not hasattr(st, 'st_birthtime'):
            rest.append(path)
        elif st.st_birthtime > 0:
            out[path] = int(st.st_birthtime), int(st.st_mtime), st.st_size
    for i in range(0, len(rest), 500):
        try:
            run = subprocess.run(['stat', '--printf=%W %Y %s %n\\0', '--', *rest[i:i + 500]], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        except OSError:
            break
        for row in os.fsdecode(run.stdout).split('\0')[:-1]:
            made, changed, size, path = row.split(' ', 3)
            if made.isdigit() and int(made) > 0:
                out[path] = int(made), int(changed), int(size)
    return out


def session_reason(sid, files, elsewhere, marked, known, start, end):
    """Why a session is left out, or None. One bad file leaves out the whole session. A file changed before it was made is a copy."""
    if sid in elsewhere:
        return 'elsewhere'
    if any(path == LINK for _, _, path in files):
        return 'link'
    if any(path is None for _, _, path in files):
        return 'no-id'
    if {folder for folder, _, _ in files} != {folder for folder, is_main, _ in files if is_main}:
        return 'no-main'
    if sid in marked:
        return 'marked'
    dates = [known.get(path) for _, _, path in files]
    if any(d is None or d[1] < d[0] or d[1] > time.time() + 60 for d in dates):
        return 'date'
    made = min(d[0] for d in dates)
    if made < midnight(date.fromisoformat(FIRST_DAY)):
        return 'before'
    if made >= end or max(d[1] for d in dates) < start:
        return 'other-days'
    return None


def home(*parts):
    return os.path.join(os.path.expanduser('~'), *parts)


def marks_place(folder):
    return folder or home('.himmel', 'phi-taint')


def select(use, days, *, records=None, main=None, worktrees=None, marks_folder=None, tickets=None, main_checkout=False):
    """([[session id, [files], bytes]], what was left out, for report()). Raises Stop when no session may be opened at all."""
    if use not in USES:
        raise Stop('the use must be named: numbers')
    start, end = span(days)
    records = os.path.realpath(records or home('.claude', 'projects'))
    main = os.path.abspath(main or home('Documents', 'github', CHECKOUT))
    worktrees = worktrees or (home('.t3', 'worktrees', os.path.basename(main)), os.path.join(main, '.claude', 'worktrees'))
    worktrees = [os.path.abspath(root) for root in ([worktrees] if isinstance(worktrees, str) else worktrees)]
    tickets = tickets or home('.himmel', 'state', 'jira-mirror', CHECKOUT.upper())
    marked = marks(marks_place(marks_folder))
    secret = private_names()
    private, salus_marked = private_check(main, secret)
    folders, strangers, absent = existing(worktrees)
    beginnings = [coded(root + '/') for root in worktrees]
    left = {'use': use, 'main_checkout': main_checkout, 'absent': absent, 'folders': Counter(), 'sessions': Counter()}
    plain, found, elsewhere = {}, {}, set()
    try:
        with os.scandir(records) as it:
            entries = sorted((e for e in it if e.is_symlink() or e.is_dir()), key=lambda e: e.name)
    except OSError:
        raise Stop('the folder of records is missing or cannot be read') from None
    for e in entries:
        if e.name == coded(main):
            reason = 'main' if not main_checkout else 'cut-name' if len(e.name) >= CUT \
                else 'gone' if os.path.islink(main) or not os.path.isdir(main) else private(main)
        else:
            reason = name_reason(e.name, beginnings, strangers, tickets, plain, secret)
        if not reason and e.is_symlink():
            reason = 'cut-name'
        if not reason and e.name != coded(main):
            reason = place_reason(folders.get(e.name, []), main, private, salus_marked)
        try:
            if reason:
                elsewhere |= named(e.path)
            else:
                rows = listing(e.path)
        except OSError:
            raise Stop('a folder of records cannot be listed, so no session can be checked') from None
        if reason:
            left['folders'][reason] += 1
            continue
        for sid, is_main, path in rows:
            if sid is None:
                left['sessions']['no-id'] += 1
            else:
                found.setdefault(sid, []).append((e.name, is_main, path))
    known = times([path for sid, files in found.items() if sid not in marked for _, _, path in files if path])
    taken = []
    for sid, files in found.items():
        reason = session_reason(sid, files, elsewhere, marked, known, start, end)
        if reason:
            left['sessions'][reason] += 1
        else:
            paths = [path for _, _, path in sorted(files, key=lambda f: not f[1])]
            taken.append([sid, paths, sum(known[path][2] for path in paths)])
    return taken, left


def own_files(session_id, files):
    """Are these files, now, plain files of this session?"""
    if not UUID.fullmatch(session_id) or not files:
        return False
    for path in files:
        try:
            status = os.lstat(path)
        except OSError:
            return False
        if f'/{session_id}' not in path or not stat.S_ISREG(status.st_mode) or os.path.realpath(path) != path:
            return False
    return True


def still_ok(session_id, files, marks_folder=None):
    """The second look, directly before a session is opened: are its files still files of its own, and is it still without a mark?

    Looks at the files first. Raises Stop when they are fine and the marks cannot be read any more. A change after this answer is not seen.
    """
    return own_files(session_id, files) and session_id not in marks(marks_place(marks_folder))


def report(taken, left):
    """Numbers only: no name, no path, no id and no text."""
    lines = [f"use: {left['use']}", f"main checkout: {'in, as asked' if left['main_checkout'] else 'out'}",
             f'sessions taken: {len(taken)}', f"sessions left out: {sum(left['sessions'].values())}"]
    lines += [f"  {text}: {left['sessions'][key]}" for key, text in SESSIONS.items()]
    lines += [f"folders left out, only their file names were read: {sum(left['folders'].values())}"]
    lines += [f"  {text}: {left['folders'][key]}" for key, text in FOLDERS.items()]
    lines += [f"folders of worktrees that don't exist here: {left['absent']}"]
    return '\n'.join(lines)


def write_new(out, taken, marks_folder):
    paths = [path for _, files, _ in taken for path in files]
    if any('\n' in path for path in paths):
        raise Stop('a path holds a line break, so the list would be unclear')
    try:
        fd, mine = tempfile.mkstemp(prefix=os.path.basename(out) + '.', dir=os.path.dirname(out) or '.')
    except OSError:
        raise Stop('the list cannot be written there') from None
    try:
        with os.fdopen(fd, 'wb') as f:
            f.write(b''.join(os.fsencode(path) + b'\n' for path in paths))
        if not all(own_files(*entry[:2]) for entry in taken) or marks(marks_folder) & {entry[0] for entry in taken}:
            raise Stop('a session was marked or changed while the list was written, run again')
        os.link(mine, out)
    except OSError:
        raise Stop('the list could not be written in full, its name is taken, or the drive gives no file a second name') from None
    finally:
        with contextlib.suppress(OSError):
            os.unlink(mine)


class Parser(argparse.ArgumentParser):
    """Its error says nothing of what was typed, because that may be a path."""

    def error(self, message):
        raise Stop('the options are unclear, see --help')


def main(argv=None):
    p = Parser(description='Says which recorded sessions a count may open. Prints numbers only.', allow_abbrev=False)
    p.add_argument('--use', required=True, choices=USES, help='what the run puts out')
    p.add_argument('--from', dest='first', required=True, metavar='DAY', help='first counted day, YYYY-MM-DD')
    p.add_argument('--to', dest='last', required=True, metavar='DAY', help='last counted day')
    p.add_argument('--main-checkout', action='store_true', help='take the main checkout in too')
    p.add_argument('--files', metavar='OUT', help='write the allowed file paths into this new file')
    p.add_argument('--records', metavar='DIR', help='folder of the recorded sessions')
    p.add_argument('--main', metavar='DIR', help='main checkout')
    p.add_argument('--worktrees', metavar='DIR', action='append', help='folder of worktrees; name each one')
    p.add_argument('--marks', metavar='DIR', help='folder of the marks')
    p.add_argument('--tickets', metavar='DIR', help='local ticket copy')
    try:
        a = p.parse_args(argv)
        if a.files and os.path.lexists(a.files):
            raise Stop('the file for the list exists already or cannot be written')
        days = [a.first, a.last]
        span(days)
        if a.first > a.last:
            raise Stop('--from is after --to')
        taken, left = select(a.use, days, records=a.records, main=a.main, worktrees=a.worktrees, marks_folder=a.marks,
                             tickets=a.tickets, main_checkout=a.main_checkout)
        if a.files:
            chosen = len(taken)
            taken = [entry for entry in taken if own_files(*entry[:2])]
            marked = marks(marks_place(a.marks))
            taken = [entry for entry in taken if entry[0] not in marked]
            left['sessions']['late'] += chosen - len(taken)
            write_new(a.files, taken, marks_place(a.marks))
    except Stop as e:
        print(f'session_pick: no session: {e}', file=sys.stderr)
        return 2
    except Exception as e:
        print(f'session_pick: no session: unexpected {type(e).__name__}', file=sys.stderr)
        return 2
    print(report(taken, left))
    return 0


if __name__ == '__main__':
    sys.exit(main())
