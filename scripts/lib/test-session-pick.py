#!/usr/bin/env python3
# Promise: without this suite a count could open a recorded session that worked in a private folder, or one in doubt.
"""Rows for session_pick.py, all with made-up sessions in a made-up home.

Every row stands beside a neighbour that is taken. The files that must stay closed have mode 000, and an audit hook records every open and
every folder listing, so a look inside any session fails its row.
"""
import contextlib
import glob
import io
import os
import re
import resource
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import types
import unittest
from datetime import datetime
from unittest import mock

for variable in [n for n in os.environ if n.startswith('GIT_')]:
    del os.environ[variable]

import session_pick as pick

HERE = os.path.dirname(os.path.abspath(__file__))
K = 'himmel'
DAYS = ['2026-12-10', '2026-12-11']
PLAIN = '{"type":"user","message":{"role":"user","content":"a made-up line"}}\n'
GIT_ENV = {'PATH': os.environ['PATH'], 'GIT_CONFIG_GLOBAL': os.devnull, 'GIT_CONFIG_NOSYSTEM': '1', 'GIT_AUTHOR_NAME': 'fixture',
           'GIT_AUTHOR_EMAIL': 'fixture', 'GIT_COMMITTER_NAME': 'fixture', 'GIT_COMMITTER_EMAIL': 'fixture'}
WATCH = {'on': False, 'seen': [], 'refused': set()}
BASE = None


def audit(event, args):
    if not WATCH['on'] or event not in ('open', 'os.scandir', 'os.listdir') or not isinstance(args[0], (str, bytes, os.PathLike)):
        return
    path = os.path.normpath(os.fsdecode(args[0]))
    WATCH['seen'].append((event, path))
    if path in WATCH['refused']:
        raise PermissionError(13, 'refused by the test')


sys.addaudithook(audit)


def setUpModule():
    global BASE
    folder = tempfile.TemporaryDirectory(prefix='session-pick-')
    unittest.addModuleCleanup(folder.cleanup)
    BASE = os.path.realpath(folder.name)
    if pick.SALUS.search(BASE):
        raise RuntimeError('the scratch folder has a private word in its own path, set TMPDIR to another one')


def at(text):
    return int(datetime.fromisoformat(text).timestamp())


def code(path):
    return ''.join(c if c.isascii() and c.isalnum() else '-' for c in path)


def git(folder, *args):
    subprocess.run(['git', '-C', folder, *args], env=GIT_ENV, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)


def write(path, text=''):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'wb') as f:
        f.write(text if isinstance(text, bytes) else text.encode())
    return path


def repository(path):
    os.makedirs(path)
    git(path, 'init', '-q')
    git(path, 'commit', '-q', '--allow-empty', '-m', 'start')
    return path


class World:
    """A made-up home with the project, its two folders of worktrees, a ticket copy, one foreign mark and one session that is taken."""

    def __init__(self, base):
        self.home = os.path.join(base, 'home')
        self.main = repository(os.path.join(self.home, 'Documents', 'github', K))
        self.t3 = os.path.join(self.home, '.t3', 'worktrees', K)
        self.inner = os.path.join(self.main, '.claude', 'worktrees')
        self.records = os.path.join(self.home, '.claude', 'projects')
        self.marks = os.path.join(self.home, '.himmel', 'phi-taint')
        self.tickets = os.path.join(self.home, '.himmel', 'state', 'jira-mirror', K.upper())
        self.elsewhere = os.path.join(self.home, 'elsewhere')
        for folder in (self.t3, self.inner, self.records, self.marks, self.tickets, self.elsewhere):
            os.makedirs(folder)
        self.names = write(os.path.join(self.home, '.claude', 'himmel-leak-denylist.txt'), '# made up\n\nstation-one\n')
        self.count, self.labels, self.taken, self.tops, self.dates = 0, {}, {}, set(), {}
        self.mark(self.new_id())
        self.ticket(100, 'a plain ticket')
        self.place = self.worktree(f'{K}-100-good')
        self.neighbour = self.session(self.place, 'neighbour', taken=True)

    def new_id(self):
        self.count += 1
        return f'{self.count:08x}-0000-4000-8000-{self.count:012x}'

    def mark(self, name):
        return write(os.path.join(self.marks, name))

    def ticket(self, number, text):
        return write(os.path.join(self.tickets, f'{K.upper()}-{number}.md'), text)

    def list_root(self, config, name, root):
        path = os.path.join(self.home, '.config', *config, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'a') as f:
            f.write(f'# made up\n{root}\n')

    def worktree(self, name, root=None, main=None):
        path = os.path.join(root or self.t3, name)
        git(main or self.main, 'worktree', 'add', '-q', '--detach', path)
        return path

    def session(self, place, label, taken=False, listed=True, sid=None, main=True, helpers=('agent-1.jsonl',)):
        """Records of a session begun in place. Returns (id, files). listed: its record folder may be walked."""
        top = os.path.join(self.records, code(place))
        sid = sid or self.new_id()
        files = [os.path.join(top, f'{sid}.jsonl')] if main else []
        files += [os.path.join(top, sid, 'subagents', name) for name in helpers]
        for path in files:
            write(path, PLAIN)
            os.chmod(path, 0o600 if taken else 0)
        self.labels[sid] = label
        if taken:
            self.taken.setdefault(sid, []).extend(files)
        if listed:
            self.tops.add(top)
        return sid, files

    def left_out(self, name, root=None):
        """An existing worktree of which only the file names of its records may be read."""
        place = self.worktree(name, root)
        self.session(place, name, listed=False)
        return place

    def times(self, paths):
        out = {}
        for path in paths:
            dates = self.dates.get(path, (at('2026-12-10T12:00'), at('2026-12-10T12:30')))
            if dates:
                out[path] = (*dates, os.lstat(path).st_size)
        return out


class Case(unittest.TestCase):
    number = 0

    def setUp(self):
        Case.number += 1
        self.w = World(os.path.join(BASE, str(Case.number)))
        WATCH.update(on=False, seen=[], refused=set())

    @contextlib.contextmanager
    def watched(self):
        env = {k: v for k, v in os.environ.items() if k not in ('CLAUDE_GLM_CONFIG_DIR', 'HIMMEL_LEAK_DENYLIST')}
        env['HOME'] = self.w.home
        with mock.patch.dict(os.environ, env, clear=True), mock.patch.object(pick, 'times', self.w.times):
            WATCH.update(on=True, seen=[])
            try:
                yield
            finally:
                WATCH['on'] = False

    def lock(self, path):
        """Unreadable by its mode, and for a run as root also by the audit hook."""
        mode = stat.S_IMODE(os.lstat(path).st_mode)
        self.addCleanup(os.chmod, path, mode)
        os.chmod(path, 0)
        WATCH['refused'].add(os.path.normpath(path))

    def closed(self):
        """No record was opened at all, and a left-out folder was read for its file names only."""
        inside = self.w.records + os.sep
        for event, path in WATCH['seen']:
            self.assertFalse(event == 'open' and (path + os.sep).startswith((inside, self.w.elsewhere + os.sep)), 'a record was opened')
            if path.startswith(inside):
                top = inside + path[len(inside):].split(os.sep)[0]
                self.assertTrue(top in self.w.tops or top in (path, os.path.dirname(path)), 'more than the names of a left-out folder were read')

    def pick(self, use='numbers', days=DAYS, **options):
        with self.watched():
            return pick.select(use, days, **options)

    def check(self, folders=None, sessions=None, **options):
        taken, left = self.pick(**options)
        self.closed()
        self.assertEqual(sorted(self.w.labels[sid] for sid, _, _ in taken), sorted(self.w.labels[sid] for sid in self.w.taken))
        self.assertEqual({k: n for k, n in left['folders'].items() if n}, folders or {})
        self.assertEqual({k: n for k, n in left['sessions'].items() if n}, sessions or {})
        for sid, files, size in taken:
            self.assertEqual(sorted(files), sorted(self.w.taken[sid]))
            self.assertEqual(os.path.basename(files[0]), f'{sid}.jsonl')
            self.assertEqual(size, sum(os.lstat(path).st_size for path in files))
        return taken, left

    def stops(self, *args, **options):
        """No session, and nothing under the records was even listed."""
        with self.assertRaises(pick.Stop):
            self.pick(*args, **options)
        self.assertEqual([path for _, path in WATCH['seen'] if path.startswith(self.w.records + os.sep)], [])

    def command(self, *args, folders=True):
        """(exit code, stdout, stderr) of the command, run in this process."""
        if folders:
            w = self.w
            args += ('--records', w.records, '--main', w.main, '--worktrees', w.t3, '--worktrees', w.inner, '--marks', w.marks, '--tickets', w.tickets)
        out, err = io.StringIO(), io.StringIO()
        with self.watched(), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = pick.main(list(args))
        return rc, out.getvalue(), err.getvalue()


class Folders(Case):
    def test_neighbours_alone(self):
        w = self.w
        w.session(w.worktree('without-a-number'), 'no number needed for numbers', taken=True)
        w.session(w.worktree(f'{K}-100-inner', w.inner), 'worktree in the other folder', taken=True)
        w.session(w.place, 'deep helper', taken=True, helpers=('agent-1.jsonl', 'more/deeper/agent-2.jsonl'))
        self.check()

    def test_name_says_private(self):
        for name in ('fix-salus-x', 'Salus', 'a-phi-b', 'x_PHI', 'phi2'):
            self.w.left_out(name)
        for name in ('graphics-work', 'philosophy-notes'):
            self.w.session(self.w.worktree(name), name, taken=True)
        self.check({'salus-name': 5})

    def test_listed_name_in_a_folder_name(self):
        for name in ('Station-One-notes', 'station_one'):
            self.w.left_out(name)
        self.w.session(self.w.worktree('station-two'), 'a name that is not on the list', taken=True)
        self.check({'salus-name': 2})

    def test_listed_name_as_a_record_folder_writes_it(self):
        w = self.w
        write(w.names, 'made_up.host\n')
        w.session(os.path.join(w.t3, f'{K}-100-made_up.host'), 'removed folder with a listed name', listed=False)
        self.check({'salus-name': 1})

    def test_listed_name_without_latin_letters(self):
        w = self.w
        write(w.names, 'мед\n')
        w.ticket(108, '| a | b |\n|---|---|\n')
        w.ticket(109, 'see мед')
        w.session(w.worktree(f'{K}-108-table'), 'ticket with a table', taken=True)
        w.left_out(f'{K}-109-listed')
        self.check({'ticket': 1})

    def test_listed_name_in_a_ticket(self):
        w = self.w
        w.ticket(106, 'see Station-One')
        w.ticket(107, 'see station-two')
        w.left_out(f'{K}-106-listed')
        w.session(w.worktree(f'{K}-107-unlisted'), 'ticket with a name that is not on the list', taken=True)
        self.check({'ticket': 1})

    def test_other_folder(self):
        w = self.w
        w.session(os.path.join(w.home, 'Documents', 'luna'), 'another project', listed=False)
        w.session(w.main + '-other', 'repository beside the main checkout', listed=False)
        beside = os.path.join(w.t3 + '-other', 'x')
        os.makedirs(beside)
        w.worktree('other-x')
        w.session(beside, 'neighbour of the worktree folder with the same coded name', listed=False)
        self.check({'other-folder': 3})

    def test_cut_name_or_link(self):
        w = self.w
        cut = 'a' * (200 - len(code(w.t3 + '/')))
        w.left_out(cut)
        w.session(w.worktree(cut[1:]), 'one character shorter', taken=True)
        linked = w.worktree('records-are-a-link')
        hidden = os.path.join(w.elsewhere, 'records')
        write(os.path.join(hidden, w.new_id() + '.jsonl'), PLAIN)
        os.symlink(hidden, os.path.join(w.records, code(linked)))
        self.check({'cut-name': 2})

    def test_ticket(self):
        w = self.w
        w.ticket(101, 'Labels: salus')
        w.ticket(102, 'salus notes')
        w.ticket(103, 'It holds PHI.')
        w.ticket(105, b'\xff\xfe not a text')
        w.ticket(2001, 'about Salus')
        w.ticket(2002, 'a plain ticket')
        tickets = [f'{K}-101-label', f'{K}-102-text', f'{K}-103-word', f'{K}-104-not-in-the-copy', f'{K}-105-unreadable', f'{K}-100-{K}-101-two', '2001-begins']
        numbers = [f'{K}-100-and-2001', f'{K}101-glued', f'{K}-101b', '2026-12-15-date']
        for name in tickets + numbers:
            w.left_out(name)
        for name in (f'{K}-100-and-2002', '2002-begins'):
            w.session(w.worktree(name), name, taken=True)
        self.check({'ticket': len(tickets), 'number': len(numbers)})

    def test_unlisted(self):
        w = self.w
        place = w.worktree('cannot-be-listed')
        w.session(place, 'cannot be listed')
        self.lock(os.path.join(w.records, code(place)))
        with self.assertRaises(pick.Stop):
            self.pick()

    def test_left_out_folder_that_cannot_be_listed(self):
        w = self.w
        place = w.left_out('cannot-be-listed-salus')
        self.lock(os.path.join(w.records, code(place)))
        with self.assertRaises(pick.Stop):
            self.pick()

    def test_records_in_a_left_out_folder_too(self):
        w = self.w
        sid, _ = w.session(w.place, 'also in a private folder')
        w.session(w.worktree('fix-salus-x'), 'private part', listed=False, sid=sid)
        other, _ = w.session(w.place, 'a helper in another project')
        w.session(os.path.join(w.home, 'Documents', 'luna'), 'helper elsewhere', listed=False, sid=other, main=False)
        self.check({'salus-name': 1, 'other-folder': 1}, {'elsewhere': 2})

    def test_a_left_out_folder_names_it_in_another_form(self):
        w = self.w
        for number, form in enumerate(('{}.jsonl.gz', '{}.jsonl.bak', '{upper}.jsonl', 'copies/{}.jsonl')):
            sid, _ = w.session(w.place, form, sid=f'abcdef0{number}-0000-4000-8000-000000000000')
            other = w.worktree(f'private-{number}-salus', w.t3)
            write(os.path.join(w.records, code(other), form.format(sid, upper=sid.upper())), PLAIN)
        self.check({'salus-name': 4}, {'elsewhere': 4})

    def test_a_linked_folder_of_a_left_out_folder_names_it(self):
        w = self.w
        sid, _ = w.session(w.place, 'also behind a link')
        other = w.worktree('private-linked-salus', w.t3)
        kept = os.path.join(w.elsewhere, 'kept')
        write(os.path.join(kept, f'{sid}.jsonl'), PLAIN)
        os.makedirs(os.path.join(w.records, code(other)))
        os.symlink(kept, os.path.join(w.records, code(other), 'copies'))
        self.check({'salus-name': 1}, {'elsewhere': 1})

    def test_id_folder_that_cannot_be_listed(self):
        w = self.w
        sid, _ = w.session(w.place, 'helpers cannot be listed')
        self.lock(os.path.join(w.records, code(w.place), sid))
        with self.assertRaises(pick.Stop):
            self.pick()

    def test_gone(self):
        w = self.w
        removed = w.left_out(f'{K}-100-removed')
        git(w.main, 'worktree', 'remove', '--force', removed)
        w.session(os.path.join(w.place, 'scripts'), 'begun inside a worktree', listed=False)
        plain = os.path.join(w.t3, 'no-git-folder')
        os.makedirs(plain)
        w.session(plain, 'no worktree', listed=False)
        foreign = w.worktree('of-another-repository', main=repository(os.path.join(w.home, 'other')))
        w.session(foreign, 'worktree of another repository', listed=False)
        link = os.path.join(w.t3, 'a-link')
        os.symlink(w.worktree('target', w.elsewhere), link)
        w.session(link, 'worktree folder is a link', listed=False)
        self.check({'gone': 3, 'foreign': 2})

    def test_copy_of_a_worktree_folder(self):
        w = self.w
        copy = os.path.join(w.t3, f'{K}-100-copy')
        shutil.copytree(w.place, copy)
        w.session(copy, 'copy of a worktree folder', listed=False)
        relative = w.worktree(f'{K}-100-relative')
        admin = os.path.join(w.main, '.git', 'worktrees', f'{K}-100-relative')
        write(os.path.join(admin, 'gitdir'), os.path.relpath(os.path.join(relative, '.git'), admin) + '\n')
        w.session(relative, 'worktree that git names with a relative path', taken=True)
        self.check({'foreign': 1})

    def test_git_data_that_is_a_link(self):
        w = self.w
        for name, at_admin in ((f'{K}-100-dot', False), (f'{K}-100-back', True)):
            place = w.worktree(name)
            data = os.path.join(w.main, '.git', 'worktrees', name, 'gitdir') if at_admin else os.path.join(place, '.git')
            moved = os.path.join(w.elsewhere, f'{name}-data')
            os.rename(data, moved)
            os.symlink(moved, data)
            w.session(place, name, listed=False)
        self.check({'foreign': 2})

    def test_no_git_data_is_read_for_a_left_out_folder(self):
        w = self.w
        marked = w.left_out('marked-one')
        write(os.path.join(marked, '.salus'))
        area = os.path.join(w.elsewhere, 'listed-area')
        w.list_root(('himmel', 'phi'), 'phi-roots', area)
        target = w.worktree('below', area)
        link = os.path.join(w.t3, 'link-in')
        os.symlink(target, link)
        w.session(link, 'link into a listed folder', listed=False)
        other = repository(os.path.join(w.elsewhere, 'other-repo'))
        foreign = os.path.join(w.t3, 'points-away')
        write(os.path.join(foreign, '.git'), f'gitdir: {other}/.git\n')
        w.session(foreign, 'pointer elsewhere', listed=False)
        started, run = [], pick.subprocess.run

        def seen(args, *more, **options):
            started.append(args)
            return run(args, *more, **options)

        with mock.patch.object(pick.subprocess, 'run', seen):
            self.check({'rooted': 2, 'foreign': 1})
        left_out = {os.path.realpath(folder) for folder in (marked, target, foreign)}
        self.assertEqual([args for args in started if args[:2] == ['git', '-C'] and os.path.realpath(args[2]) in left_out], [])
        kept = {os.path.join(folder, '.git') for folder in (marked, link, target)}
        self.assertEqual([path for event, path in WATCH['seen'] if event == 'open' and path in kept], [])

    def test_main_checkout_with_a_cut_name(self):
        w = self.w
        w.session(w.main, 'main checkout', listed=False)
        with mock.patch.object(pick, 'CUT', len(code(w.main))):
            _, left = self.pick(main_checkout=True)
        self.closed()
        self.assertGreaterEqual(left['folders']['cut-name'], 1)

    def test_marked_or_listed(self):
        w = self.w
        write(os.path.join(w.left_out('has-the-marker'), '.salus'))
        write(os.path.join(w.left_out('has-the-profile-marker'), '.salus-profile'))
        w.list_root(('himmel', 'phi'), 'phi-roots', w.left_out('listed-for-the-ledger-check-only'))
        w.list_root(('claude-codex',), 'phi-roots', w.left_out('listed-for-the-other-check-only'))
        w.list_root(('himmel', 'phi'), 'egress-denylist', os.path.join(w.left_out('holds-a-listed-folder'), 'deep'))
        private = os.path.join(w.elsewhere, 'private')
        write(os.path.join(private, '.salus'))
        link = os.path.join(w.t3, 'link-to-a-private-folder')
        os.symlink(private, link)
        w.session(link, 'link to a private folder', listed=False)
        named = os.path.join(w.elsewhere, 'my-salus-notes')
        os.makedirs(named)
        link = os.path.join(w.t3, 'link-to-a-private-name')
        os.symlink(named, link)
        w.session(link, 'link to a folder whose name says private', listed=False)
        area = os.path.join(w.elsewhere, 'listed-area')
        w.list_root(('himmel', 'phi'), 'phi-roots', area)
        link = os.path.join(w.t3, 'link-into-a-listed-folder')
        os.symlink(w.worktree('below', area), link)
        w.session(link, 'link into a listed folder', listed=False)
        self.check({'rooted': 7, 'holds': 1})

    def test_two_folders_with_the_same_coded_name(self):
        w = self.w
        write(os.path.join(w.worktree('a_b'), '.salus'))
        w.left_out('a-b')
        w.worktree('c_d')
        w.session(w.worktree('c-d'), 'both are plain', taken=True)
        self.check({'rooted': 1})

    def test_main_checkout(self):
        w = self.w
        w.session(w.main, 'main checkout', listed=False)
        _, left = self.check({'main': 1})
        self.assertIn('main checkout: out', pick.report([], left))

    def test_main_checkout_on_request(self):
        w = self.w
        w.session(w.main, 'main checkout', taken=True)
        _, left = self.check(main_checkout=True)
        self.assertIn('main checkout: in, as asked', pick.report([], left))

    def test_listed_folder_inside_the_main_checkout(self):
        w = self.w
        w.list_root(('himmel', 'phi'), 'phi-roots', os.path.join(w.main, 'own-notes'))
        w.session(w.main, 'main checkout', listed=False)
        w.session(w.worktree(f'{K}-100-inner', w.inner), 'worktree in the main checkout', taken=True)
        self.check({'main': 1})
        self.check({'holds': 1}, main_checkout=True)
        self.lock(write(os.path.join(w.home, '.config', 'claude-codex', 'phi-roots')))
        self.stops()


class Sessions(Case):
    def test_unclear_file_name_or_link(self):
        w = self.w
        top = os.path.join(w.records, code(w.place))
        target = write(os.path.join(w.elsewhere, 'record.jsonl'), PLAIN)
        hidden = os.path.join(w.elsewhere, 'helpers')
        write(os.path.join(hidden, 'subagents', 'agent-1.jsonl'), PLAIN)
        write(os.path.join(top, 'agent-77.jsonl'), PLAIN)
        os.symlink(target, os.path.join(top, w.new_id() + '.jsonl'))
        os.makedirs(os.path.join(top, w.new_id() + '.jsonl'))
        sid, _ = w.session(w.place, 'subagents is a link', helpers=())
        os.makedirs(os.path.join(top, sid))
        os.symlink(os.path.join(hidden, 'subagents'), os.path.join(top, sid, 'subagents'))
        sid, _ = w.session(w.place, 'folder of the session is a link', helpers=())
        os.symlink(hidden, os.path.join(top, sid))
        sid, _ = w.session(w.place, 'one helper is a link')
        os.symlink(target, os.path.join(top, sid, 'subagents', 'agent-2.jsonl'))
        sid, _ = w.session(w.place, 'a folder of helpers is a link')
        os.symlink(hidden, os.path.join(top, sid, 'subagents', 'more'))
        self.check(sessions={'no-id': 2, 'link': 5})

    def test_main_record_missing(self):
        w = self.w
        w.session(w.place, 'only a helper', main=False)
        second = w.worktree('second')
        sid, _ = w.session(w.place, 'one of two folders has no main record')
        w.session(second, 'one of two folders has no main record', sid=sid, main=False)
        sid, _ = w.session(w.place, 'main record in both folders', taken=True)
        w.session(second, 'main record in both folders', sid=sid, taken=True)
        self.check(sessions={'no-main': 2})

    def test_marked(self):
        sid, _ = self.w.session(self.w.place, 'marked')
        self.w.mark(sid)
        self.check(sessions={'marked': 1})

    def test_unclear_date(self):
        w, noon = self.w, at('2026-12-10T12:00')
        w.dates[w.session(w.place, 'main record without a date')[1][0]] = None
        w.dates[w.session(w.place, 'helper without a date')[1][1]] = None
        w.dates[w.session(w.place, 'changed before it was made')[1][0]] = (noon, noon - 1)
        w.dates[w.session(w.place, 'changed in the future')[1][0]] = (noon, int(time.time()) + 3600)
        w.dates[w.session(w.place, 'changed in the second it was made', taken=True)[1][0]] = (noon, noon)
        self.check(sessions={'date': 4})

    def test_begun_too_early(self):
        w, late = self.w, at('2026-12-10T12:00')
        w.dates[w.session(w.place, 'begun a second too early')[1][0]] = (at('2026-11-30T00:00') - 1, late)
        w.dates[w.session(w.place, 'one old helper')[1][1]] = (at('2026-11-29T12:00'), at('2026-11-29T13:00'))
        w.dates[w.session(w.place, 'begun on the first day', taken=True)[1][0]] = (at('2026-11-30T00:00'), late)
        self.check(sessions={'before': 2})

    def test_other_days(self):
        w = self.w
        first, after = at('2026-12-10T00:00'), at('2026-12-12T00:00')

        def dated(label, made, changed, taken=False):
            for path in w.session(w.place, label, taken=taken)[1]:
                w.dates[path] = (made, changed)

        dated('begun after the last day', after, after + 60)
        dated('last changed before the first day', first - 3600, first - 1)
        dated('last changed on the first day', first - 3600, first, taken=True)
        dated('begun at the end of the last day', after - 1, after + 60, taken=True)
        dated('begun before the first day and changed after the last one', first - 3600, after + 60, taken=True)
        self.check(sessions={'other-days': 2})


class Stops(Case):
    def test_marks(self):
        w = self.w
        os.unlink(os.path.join(w.marks, os.listdir(w.marks)[0]))
        self.stops()
        write(os.path.join(w.marks, '.DS_Store'))
        self.stops()
        os.unlink(os.path.join(w.marks, '.DS_Store'))
        os.rmdir(w.marks)
        self.stops()
        w.mark(w.new_id())
        self.check()
        self.lock(w.marks)
        self.stops()

    def test_no_list_of_names(self):
        self.check()
        self.lock(self.w.names)
        self.stops()
        self.doCleanups()
        os.unlink(self.w.names)
        self.stops()

    def test_empty_list_of_names(self):
        write(self.w.names, '# made up\n\n')
        self.stops()
        write(self.w.names, ' \n\t\n')
        self.stops()

    def test_unreadable_list(self):
        for config in (('himmel', 'phi'), ('claude-codex',), ('claude-glm',)):
            for name in ('phi-roots', 'egress-denylist'):
                with self.subTest(config=config, name=name):
                    path = write(os.path.join(self.w.home, '.config', *config, name))
                    self.check()
                    self.lock(path)
                    self.stops()
                    self.doCleanups()
                    WATCH['refused'].clear()

    def test_check_cannot_be_loaded(self):
        for missing in ('handover/chief-kit/salus_marked.py', 'eval/worker-digest/worker_ledger.py'):
            real = pick.load

            def load(path, missing=missing):
                return real(path + '.missing' if path == missing else path)

            with self.subTest(missing=missing), mock.patch.object(pick, 'load', load):
                self.stops()

    def test_main_worktrees_folder_is_a_link(self):
        data = os.path.join(self.w.main, '.git', 'worktrees')
        moved = os.path.join(self.w.home, 'worktrees-data')
        os.rename(data, moved)
        os.symlink(moved, data)
        self.stops()

    def test_main_checkout_counts_as_private(self):
        marker = write(os.path.join(self.w.main, '.salus'))
        self.stops()
        os.rename(marker, marker + '-profile')
        self.stops()
        os.unlink(marker + '-profile')
        self.check()
        link = os.path.join(self.w.home, 'my-salus-project')
        os.symlink(self.w.main, link)
        self.stops(main=link)
        self.w.list_root(('himmel', 'phi'), 'phi-roots', os.path.join(self.w.home, 'Documents'))
        self.stops()

    def test_days(self):
        for days in (['2026-11-29', '2026-12-10'], ['2026-12-10', '2026-11-29'], ['2026-12-1'], ['20261210'], ['10.12.2026'], ['2026-12-32'], [''], [], '2026-12-10'):
            with self.subTest(days=days):
                self.stops(days=days)
        self.check(days=['2026-12-10'])

    def test_use(self):
        for use in (None, '', 'all', 'Numbers', 'text'):
            with self.subTest(use=use):
                self.stops(use)

    def test_folders_that_cannot_be_read(self):
        self.stops(records=os.path.join(self.w.home, 'missing'))
        self.lock(self.w.t3)
        self.stops()


class SecondLook(Case):
    def still(self, *args, **options):
        with self.watched():
            return pick.still_ok(*args, **options)

    def test_nothing_changed_or_only_grown(self):
        sid, files = self.w.neighbour
        self.assertIs(self.still(sid, files), True)
        with open(files[1], 'a') as f:
            f.write(PLAIN)
        self.assertIs(self.still(sid, files), True)

    def test_mark_set_in_between(self):
        (sid, files, _), = self.check()[0]
        self.w.mark(sid)
        self.assertIs(self.still(sid, files), False)

    def test_marks_lost_in_between(self):
        for name in os.listdir(self.w.marks):
            os.unlink(os.path.join(self.w.marks, name))
        with self.assertRaises(pick.Stop):
            self.still(*self.w.neighbour)

    def test_files_changed_in_between(self):
        sid, files = self.w.neighbour
        self.assertIs(self.still(sid, []), False)
        self.assertIs(self.still(self.w.new_id(), files), False)
        self.assertIs(self.still('no-id', files), False)
        kept = write(os.path.join(self.w.elsewhere, 'kept.jsonl'), PLAIN)
        os.unlink(files[1])
        self.assertIs(self.still(sid, files), False)
        os.symlink(kept, files[1])
        self.assertIs(self.still(sid, files), False)

    def test_folder_became_a_link(self):
        sid, files = self.w.neighbour
        helpers = os.path.dirname(files[1])
        moved = os.path.join(self.w.elsewhere, 'moved')
        os.rename(helpers, moved)
        os.symlink(moved, helpers)
        self.assertIs(self.still(sid, files), False)

    def test_record_folder_became_a_link(self):
        sid, files = self.w.neighbour
        os.rename(self.w.records, self.w.records + '-moved')
        os.symlink(self.w.records + '-moved', self.w.records)
        self.assertIs(self.still(sid, files), False)
        os.unlink(self.w.records)
        os.rename(self.w.records + '-moved', self.w.records)
        self.assertIs(self.still(sid, files), True)
        top = os.path.dirname(files[0])
        moved = os.path.join(self.w.elsewhere, 'moved')
        os.rename(top, moved)
        os.symlink(moved, top)
        self.assertIs(self.still(sid, files), False)


    def test_record_root_became_a_link_to_a_copy(self):
        sid, files = self.w.neighbour
        copy = os.path.join(self.w.elsewhere, 'copy')
        shutil.copytree(self.w.records, copy)
        os.rename(self.w.records, self.w.records + '-moved')
        os.symlink(copy, self.w.records)
        self.assertIs(self.still(sid, files), False)


class Dates(unittest.TestCase):
    def setUp(self):
        self.path = write(os.path.join(BASE, 'dates', 'file name.jsonl'), 'abc')

    def test_this_computer(self):
        found = pick.times([self.path, self.path + '.missing'])
        self.assertNotIn(self.path + '.missing', found)
        if self.path in found:
            made, changed, size = found[self.path]
            self.assertLess(abs(time.time() - made), 600)
            self.assertLess(abs(time.time() - changed), 600)
            self.assertEqual(size, 3)

    def test_with_the_date_in_the_file_status(self):
        for made, want in ((7.9, {self.path: (7, 9, 3)}), (0, {})):
            status = types.SimpleNamespace(st_birthtime=made, st_mtime=9.5, st_size=3)
            with self.subTest(made=made), mock.patch.object(pick.os, 'lstat', lambda path, status=status: status):
                self.assertEqual(pick.times([self.path]), want)

    def test_with_the_date_from_the_stat_program(self):
        status = types.SimpleNamespace(st_mtime=9.5, st_size=3)
        for made, want in (('7', {self.path: (7, 9, 3)}), ('0', {}), ('-', {})):
            answer = types.SimpleNamespace(stdout=os.fsencode(f'{made} 9 3 {self.path}\0'))
            with self.subTest(made=made), mock.patch.object(pick.os, 'lstat', lambda path: status), \
                    mock.patch.object(pick.subprocess, 'run', lambda *a, answer=answer, **k: answer):
                self.assertEqual(pick.times([self.path]), want)


class Command(Case):
    span = ('--from', DAYS[0], '--to', DAYS[1])

    def test_report_holds_numbers_only(self):
        w = self.w
        w.ticket(101, 'Labels: salus')
        w.left_out(f'{K}-101-label')
        w.left_out('secret-salus-name')
        sid, _ = w.session(w.place, 'marked')
        w.mark(sid)
        rc, out, err = self.command('--use', 'numbers', *self.span)
        self.assertEqual((rc, err), (0, ''))
        self.assertIn('use: numbers\nmain checkout: out\nsessions taken: 1\nsessions left out: 1\n', out)
        self.assertIn('  marked as private: 1\n', out)
        self.assertIn('folders left out, only their file names were read: 2\n', out)
        self.assertNotRegex(out, r'[/\\]|[0-9a-f]{8}-|(?i:secret|label|made-up|salus|himmel)')
        for line in out.splitlines()[2:]:
            self.assertRegex(line, r"^ *[a-zA-Z',\-0-9 ]+: [0-9]+$")
        rc, out, _ = self.command('--use', 'numbers', '--main-checkout', *self.span)
        self.assertEqual(rc, 0)
        self.assertIn('main checkout: in, as asked\n', out)

    def test_file_list(self):
        w = self.w
        sid, _ = w.session(w.place, 'marked')
        w.mark(sid)
        out = os.path.join(w.home, 'list.txt')
        self.assertEqual(self.command('--use', 'numbers', *self.span, '--files', out)[0], 0)
        self.assertEqual(stat.S_IMODE(os.stat(out).st_mode), 0o600)
        with open(out) as f:
            self.assertEqual(f.read(), ''.join(path + '\n' for path in w.neighbour[1]))
        before = os.stat(out)
        rc, text, err = self.command('--use', 'numbers', *self.span, '--files', out)
        self.assertEqual((rc, text), (2, ''))
        self.assertNotIn(w.home, err)
        self.assertEqual((os.stat(out).st_mtime_ns, os.stat(out).st_ino), (before.st_mtime_ns, before.st_ino))
        link = os.path.join(w.home, 'link.txt')
        os.symlink(os.path.join(w.home, 'nothing-there'), link)
        self.assertEqual(self.command('--use', 'numbers', *self.span, '--files', link)[0], 2)
        self.assertFalse(os.path.exists(link))

    def test_file_list_after_a_late_mark_or_change(self):
        w, real = self.w, pick.select
        for change in ('mark', 'link'):
            with self.subTest(change=change):
                sid, files = w.session(w.place, 'changed after the choice')
                out = os.path.join(w.home, f'{sid}.txt')

                def select(*args, sid=sid, files=files, change=change, **options):
                    answer = real(*args, **options)
                    if change == 'mark':
                        w.mark(sid)
                    else:
                        os.rename(files[1], os.path.join(w.elsewhere, 'moved.jsonl'))
                        os.symlink(os.path.join(w.elsewhere, 'moved.jsonl'), files[1])
                    return answer

                with mock.patch.object(pick, 'select', select):
                    rc, text, _ = self.command('--use', 'numbers', *self.span, '--files', out)
                self.assertEqual(rc, 0)
                with open(out) as f:
                    self.assertEqual(f.read(), ''.join(path + '\n' for path in w.neighbour[1]))
                self.assertIn('sessions taken: 1\n', text)
                self.assertIn('  marked or changed during the run: 1\n', text)

    def test_file_list_after_a_mark_while_it_is_written(self):
        w, fdopen = self.w, os.fdopen
        out = os.path.join(w.home, 'list.txt')

        @contextlib.contextmanager
        def marking(*args):
            with fdopen(*args) as f:
                yield f
            w.mark(w.neighbour[0])

        with mock.patch.object(pick.os, 'fdopen', marking):
            rc, text, err = self.command('--use', 'numbers', *self.span, '--files', out)
        self.assertEqual((rc, text), (2, ''))
        self.assertIn('while the list was written', err)
        self.assertEqual([name for name in os.listdir(w.home) if name.startswith('list.txt')], [])

    def test_file_list_after_a_mark_during_the_last_checks(self):
        w, choose, lstat = self.w, pick.select, os.lstat
        files = dict([w.neighbour, w.session(w.place, 'second', taken=True), w.session(w.place, 'third', taken=True)])
        out, chosen, checked = os.path.join(w.home, 'list.txt'), [], []

        def select(*args, **options):
            answer = choose(*args, **options)
            chosen.append(True)
            return answer

        def look(path, *args, **options):
            sid = next((sid for sid in files if chosen and sid in os.fsdecode(path)), None)
            if sid and sid not in checked:
                checked.append(sid)
                if len(checked) == 2:
                    w.mark(checked[0])
            return lstat(path, *args, **options)

        with mock.patch.object(pick, 'select', select), mock.patch.object(pick.os, 'lstat', look):
            rc, text, _ = self.command('--use', 'numbers', *self.span, '--files', out)
        self.assertEqual((rc, len(checked)), (0, 3))
        with open(out) as f:
            self.assertEqual(sorted(f.read().splitlines()), sorted(files[checked[1]] + files[checked[2]]))
        self.assertIn('sessions taken: 2\n', text)
        self.assertIn('  marked or changed during the run: 1\n', text)

    def test_file_list_replaced_when_the_write_fails(self):
        home, fdopen, unlink = self.w.home, os.fdopen, os.unlink
        for moment in ('write', 'unlink'):
            with self.subTest(moment=moment):
                out = os.path.join(home, f'{moment}.txt')

                def swap(now, out=out, moment=moment):
                    if now == moment:
                        os.replace(write(os.path.join(home, 'other'), 'of another process'), out)

                class Full:
                    def __init__(self, *args):
                        self.file = fdopen(*args)

                    def __enter__(self):
                        return self

                    def __exit__(self, *_):
                        self.file.close()

                    def fileno(self):
                        return self.file.fileno()

                    def write(self, _, swap=swap):
                        swap('write')
                        raise OSError(28, 'made up')

                def late(path, swap=swap):
                    swap('unlink')
                    unlink(path)

                with mock.patch.object(pick.os, 'fdopen', Full), mock.patch.object(pick.os, 'unlink', late):
                    rc, text, _ = self.command('--use', 'numbers', *self.span, '--files', out)
                self.assertEqual((rc, text), (2, ''))
                self.assertTrue(os.path.exists(out), 'the file of another process was deleted')
                with open(out) as f:
                    self.assertEqual(f.read(), 'of another process')

    def test_file_list_when_a_call_of_the_system_fails(self):
        out, before = os.path.join(self.w.home, 'list.txt'), sorted(os.listdir(self.w.home))
        for call in ('fstat', 'fdopen'):
            with self.subTest(call=call):
                with mock.patch.object(pick.os, call, side_effect=OSError(5, 'made up')):
                    rc = self.command('--use', 'numbers', *self.span, '--files', out)[0]
                stands = os.path.lexists(out)
                if stands:
                    os.unlink(out)
                self.assertEqual(stands, rc == 0, 'a list stands exactly when the command ends with 0')
                self.assertEqual(sorted(os.listdir(self.w.home)), before)

    def test_file_list_when_the_clean_up_fails(self):
        for full, link in ((True, os.link), (False, mock.Mock(side_effect=OSError(28, 'made up')))):
            with self.subTest(full=full):
                out = os.path.join(self.w.home, f'{full}.txt')
                with mock.patch.object(pick.os, 'unlink', side_effect=OSError(5, 'made up')), mock.patch.object(pick.os, 'link', link):
                    rc, _, err = self.command('--use', 'numbers', *self.span, '--files', out)
                self.assertEqual((rc, os.path.lexists(out)), (0, True) if full else (2, False))
                self.assertEqual('the list could not be written in full' in err, not full)

    def test_file_list_on_a_drive_without_second_names(self):
        out, before = os.path.join(self.w.home, 'list.txt'), sorted(os.listdir(self.w.home))
        with mock.patch.object(pick.os, 'link', side_effect=PermissionError(1, 'made up')):
            rc, text, _ = self.command('--use', 'numbers', *self.span, '--files', out)
        self.assertEqual((rc, text), (2, ''))
        self.assertEqual(sorted(os.listdir(self.w.home)), before)

    def test_file_list_whose_name_is_taken_during_the_choice(self):
        out, real = os.path.join(self.w.home, 'list.txt'), pick.select

        def select(*args, **options):
            write(out, 'of another process')
            return real(*args, **options)

        with mock.patch.object(pick, 'select', select):
            rc, text, _ = self.command('--use', 'numbers', *self.span, '--files', out)
        self.assertEqual((rc, text), (2, ''))
        with open(out) as f:
            self.assertEqual(f.read(), 'of another process')
        self.assertEqual([name for name in os.listdir(self.w.home) if name.startswith('list.txt')], ['list.txt'])

    def test_file_list_that_cannot_be_written_in_full(self):
        out = os.path.join(self.w.home, 'list.txt')
        soft, hard = resource.getrlimit(resource.RLIMIT_FSIZE)
        resource.setrlimit(resource.RLIMIT_FSIZE, (20, hard))
        try:
            rc, text, _ = self.command('--use', 'numbers', *self.span, '--files', out)
        finally:
            resource.setrlimit(resource.RLIMIT_FSIZE, (soft, hard))
        self.assertEqual((rc, text), (2, ''))
        self.assertFalse(os.path.lexists(out))
        self.assertEqual(self.command('--use', 'numbers', *self.span, '--files', out)[0], 0)

    def test_file_name_with_a_line_break(self):
        self.w.session(self.w.place, 'line break in a file name', taken=True, helpers=('agent\n1.jsonl',))
        out = os.path.join(self.w.home, 'list.txt')
        rc, text, _ = self.command('--use', 'numbers', *self.span, '--files', out)
        self.assertEqual((rc, text), (2, ''))
        self.assertFalse(os.path.lexists(out))

    def test_errors_give_exit_2_and_no_list(self):
        w = self.w
        out = os.path.join(w.home, 'list.txt')
        wrong = {'no use': self.span, 'unknown use': ('--use', 'secret-value', *self.span), 'use text': ('--use', 'text', *self.span),
                 'no days': ('--use', 'numbers'), 'days turned round': ('--use', 'numbers', '--from', DAYS[1], '--to', DAYS[0]),
                 'too early': ('--use', 'numbers', '--from', '2026-11-29', '--to', DAYS[1]),
                 'unknown option': ('--use', 'numbers', *self.span, '--secret-value'),
                 'short option': ('--use', 'numbers', *self.span, '--main-check')}
        for label, args in wrong.items():
            with self.subTest(label):
                rc, text, err = self.command(*args, '--files', out)
                self.assertEqual((rc, text), (2, ''))
                self.assertTrue(err.startswith('session_pick: no session: '))
                self.assertNotIn('secret-value', err)
                self.assertFalse(os.path.lexists(out))
        os.rename(w.marks, w.marks + '-moved')
        rc, text, err = self.command('--use', 'numbers', *self.span, '--files', out)
        self.assertEqual((rc, text), (2, ''))
        self.assertNotIn(w.home, err)
        self.assertFalse(os.path.lexists(out))

    def test_as_a_program(self):
        w = self.w
        cached = {name: os.stat(name).st_mtime_ns for name in self.caches()}
        args = [sys.executable, '-I', os.path.join(HERE, 'session_pick.py'), '--use', 'numbers', '--from', '2026-11-30', '--to', '2099-12-31']
        env = {'PATH': os.environ['PATH'], 'HOME': w.home}
        run = subprocess.run(args, env=env, capture_output=True, text=True)
        self.assertEqual((run.returncode, run.stderr), (0, ''))
        dated = len(pick.times(w.neighbour[1])) == 2
        self.assertIn(f'sessions taken: {int(dated)}\n', run.stdout)
        self.assertIn(f'  unclear date: {int(not dated)}\n', run.stdout)
        self.assertEqual({name: os.stat(name).st_mtime_ns for name in self.caches()}, cached)
        os.rename(w.marks, w.marks + '-moved')
        run = subprocess.run(args, env=env, capture_output=True, text=True)
        self.assertEqual((run.returncode, run.stdout), (2, ''))

    def test_evidence_driver_inside_a_git_call(self):
        other = repository(os.path.join(self.w.home, 'other'))
        head = ['git', '-C', other, 'rev-parse', 'HEAD']
        before = subprocess.check_output(head, env=GIT_ENV)
        env = {'PATH': os.environ['PATH'], 'HOME': self.w.home, 'GIT_DIR': os.path.join(other, '.git'), 'GIT_WORK_TREE': other}
        run = subprocess.run(['bash', 'scripts/evidence/drivers/himmel/13646.sh'], cwd=os.path.dirname(os.path.dirname(HERE)), env=env,
                             capture_output=True, text=True)
        self.assertEqual(subprocess.check_output(head, env=GIT_ENV), before)
        self.assertFalse(os.path.exists(os.path.join(other, '.git', 'worktrees')))
        dated = len(pick.times(self.w.neighbour[1])) == 2
        self.assertEqual(run.returncode, 0 if dated else 2, run.stderr)
        self.assertIn('folders left out, only their file names were read: 3\n', run.stdout)

    def caches(self):
        scripts = os.path.dirname(HERE)
        return [name for folder in ('handover/chief-kit', 'eval/worker-digest', 'eval/lib', 'guardrails')
                for name in glob.glob(os.path.join(scripts, folder, '__pycache__', '*.pyc'))]

    def test_no_path_of_one_computer_in_the_code(self):
        with open(os.path.join(HERE, 'session_pick.py'), encoding='utf-8') as f:
            self.assertIsNone(re.search(r'/(home|Users|Volumes)/', f.read()))


if __name__ == '__main__':
    unittest.main()
