#!/usr/bin/env python3
"""t3-start-check.py - may a T3 thread start in this existing worktree? Reads T3's database and git status, changes no data.

Usage: t3-start-check.py worktree --db <statev2.sqlite> --worktree <path> --session <id> --handover-root <dir> < first message
Exit: 0 goes on (a note on stdout, if there is one), 1 refused (the text on stdout), 3 the check has a fault (what to repair on stdout).
"""
import argparse
import json
import os
import re
import sqlite3
import stat
import sys
import time
import unicodedata
import urllib.parse

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'handover', 'chief-kit'))
import holds  # noqa: E402

STARTED = time.monotonic()
ANSWER_WITHIN = 4
AT_WORK = ('preparing', 'starting', 'running', 'waiting')
LATEST_WITH_TASKS = ('cancelled', 'completed', 'failed', 'interrupted')
REPLACES_LEAD = '> **Replaces:**'
MAX_NAMED = 8
FIELD = "CASE WHEN json_valid(payload_json) THEN json_extract(payload_json, '$.%s') END"
LINE_END_RE = re.compile(r'\r\n?|\n')
PART_RE = re.compile(r'[^\s,\x60\x00]+')
BRACE_LIST_RE = re.compile(r'(?<=[\w./-])\{[^{}\s]*,[^{}\s]*\}|\{[^{}\s]*,[^{}\s]*\}(?=[\w/-]|\.\w)')
QUOTES = '()<>"\'\u201c\u201d\u2018\u2019\u00ab\u00bb'
BRACKETS_RE = re.compile(r'\[([^\[\]]*)\]?|\{([^{}]*)\}?|([^\[{]*)[\]}]')
GLOB_RE = re.compile(r'[*?\[\]{}$\\]')
PLAIN_RE = re.compile(r'[\w.+/~-]+')


class Fault(Exception):
    pass


def parsed(raw):
    """A payload as a dict, None when it can't be read."""
    try:
        value = json.loads(raw)
    except (TypeError, ValueError):
        return None
    return value if isinstance(value, dict) else None


def work_state(con, thread_id, active):
    """True at work, False idle, None when a row that would tell can't be read. Counts as background_tasks in thread-list.sh."""
    runs = con.execute(
        "SELECT run_id, status, json_valid(payload_json), %s, %s FROM orchestration_v2_projection_runs "
        "WHERE thread_id = ? ORDER BY ordinal DESC" % (FIELD % 'queueHeld', FIELD % 'startedAt'), (thread_id,)).fetchall()
    if any(status in AT_WORK or (status == 'queued' and readable and not held) for _run, status, readable, held, _at in runs):
        return True
    known = all(row[2] for row in runs)
    latest_status = next((status for _run, status, readable, held, started in runs
                          if not (status == 'queued' and (held or not readable))
                          and not (status == 'cancelled' and readable and started is None)), None)
    counts = latest_status in LATEST_WITH_TASKS
    for (raw,) in con.execute(
            "SELECT payload_json FROM orchestration_v2_projection_provider_threads "
            "WHERE thread_id = ? AND (? IS NULL OR provider_thread_id = ?)", (thread_id, active, active)).fetchall():
        payload = parsed(raw)
        pending = (payload.get('pendingBackgroundTasks') or []) if payload is not None else None
        if not isinstance(pending, list):
            known = False
        elif counts and any(isinstance(task, dict) and task.get('taskId') for task in pending):
            return True
    if counts:
        rolled_back = {row[0] for row in runs if row[1] == 'rolled_back'}
        for run, kind, raw in con.execute(
                "SELECT run_id, type, payload_json FROM orchestration_v2_projection_turn_items "
                "WHERE thread_id = ? AND type IN ('command_execution', 'dynamic_tool', 'subagent') "
                "AND status IN ('pending', 'running', 'waiting')", (thread_id,)).fetchall():
            if run in rolled_back:
                continue
            if kind == 'dynamic_tool':
                payload = parsed(raw)
                if payload is None:
                    known = False
                    continue
                if isinstance(payload.get('input'), dict) and payload['input'].get('persistent') is True:
                    continue
            return True
    return False if known else None


def first_message(con, thread_id):
    row = con.execute(
        "SELECT %s FROM orchestration_v2_projection_messages WHERE thread_id = ? AND role = 'user' "
        "ORDER BY created_at, message_id LIMIT 1" % (FIELD % 'text'), (thread_id,)).fetchone()
    return row[0] if row and isinstance(row[0], str) else ''


def caller_threads(con, session):
    if not session:
        return []
    return [row[0] for row in con.execute(
        "SELECT thread_id FROM orchestration_v2_projection_threads WHERE deleted_at IS NULL AND active_provider_thread_id IN "
        "(SELECT provider_thread_id FROM orchestration_v2_projection_provider_threads WHERE %s = ?)"
        % (FIELD % 'nativeThreadRef.nativeId'), (session,))]


def threads_in(con, same):
    found = {}
    for thread_id, updated, archived, raw in con.execute(
            "SELECT thread_id, updated_at, archived_at, payload_json FROM orchestration_v2_projection_threads "
            "WHERE deleted_at IS NULL AND %s IS NOT NULL" % (FIELD % 'worktreePath')).fetchall():
        payload = parsed(raw)
        if payload is None or not same(payload.get('worktreePath')):
            continue
        override, lineage = payload.get('settledOverride'), payload.get('lineage')
        found[thread_id] = {
            'id': thread_id, 'updated': updated or '', 'archived': archived is not None,
            'settled': override == 'settled' or (override is None and bool(payload.get('settledAt'))),
            'parent': lineage.get('parentThreadId') if isinstance(lineage, dict) else None,
            'active': payload.get('activeProviderThreadId')}
    return found


def top_of(threads, thread_id):
    """The worker a thread belongs to: a thread whose parent is among the threads belongs to that parent."""
    top, seen = thread_id, {thread_id}
    while threads[top]['parent'] in threads and threads[top]['parent'] not in seen:
        top = threads[top]['parent']
        seen.add(top)
    return top


def workers_of(con, threads, own):
    """The workers without the caller's own, each with the state of itself and its helpers (as work_state gives it) and
    the helpers whose files count: those at work, for an idle worker those neither settled nor archived."""
    workers = {}
    for thread_id, thread in threads.items():
        top = top_of(threads, thread_id)
        if top in own:
            continue
        worker = workers.setdefault(top, dict(threads[top], at_work=False, helpers=[]))
        state = False if thread['archived'] else work_state(con, thread_id, thread['active'])
        if thread_id != top:
            worker['helpers'].append(dict(thread, at_work=state))
        if state is None:
            worker['unread'] = thread
        worker['at_work'] = True if True in (state, worker['at_work']) else None if None in (state, worker['at_work']) else False
    for worker in workers.values():
        worker['finished'] = worker['at_work'] is False and (worker['archived'] or worker['settled'])
        worker['helpers'] = [] if worker['finished'] else [
            dict(h, message=first_message(con, h['id'])) for h in worker['helpers']
            if (h['at_work'] if worker['at_work'] else not (h['archived'] or h['settled']))]
        worker['message'] = '' if worker['finished'] else first_message(con, worker['id'])
    return list(workers.values())


def read_state(db, session, same):
    """(is the caller in the worktree, the workers there without the caller's own)."""
    try:
        if not stat.S_ISREG(os.lstat(db).st_mode):
            raise ValueError('not a regular file')
        con = sqlite3.connect('file:%s?mode=ro' % urllib.parse.quote(os.path.abspath(db)), uri=True, timeout=2)
        con.text_factory = lambda raw: raw.decode('utf-8', 'replace')
        try:
            con.execute('PRAGMA query_only=ON')
            threads = threads_in(con, same)
            own = {top_of(threads, i) for i in caller_threads(con, session) if i in threads}
            return bool(own), workers_of(con, threads, own)
        finally:
            con.close()
    except (OSError, sqlite3.Error, ValueError, TypeError, AttributeError) as err:
        raise Fault("T3's database can't be read: %s" % db) from err


def latest(workers):
    return max(workers, key=lambda w: (w['updated'], w['id']))


def git_answer(worktree, env, args, ok=(0,)):
    left = max(1, ANSWER_WITHIN - (time.monotonic() - STARTED))
    res = holds.run_bounded(['git', '--no-optional-locks', '-c', 'core.fsmonitor=false', '-C', worktree] + args, left, env=env)
    if res is None or res[0] not in ok:
        raise Fault('git status gives no answer in %s' % worktree)
    return res[1]


def without_repository_filters(worktree, env):
    """env with every filter emptied that the repository's own git config names, so comparing a file starts none."""
    fields = git_answer(worktree, env, ['config', '--show-scope', '-z', '--name-only', '--get-regexp', r'^filter\.'],
                        ok=(0, 1)).split('\0')
    names = sorted({key[len('filter.'):key.rindex('.')] for scope, key in zip(fields[::2], fields[1::2])
                    if scope in ('local', 'worktree') and key.count('.') > 1})
    pairs = [('filter.%s.%s' % (name, var), value)
             for name in names for var, value in (('clean', ''), ('process', ''), ('required', 'false'))]
    out = dict(env, GIT_CONFIG_COUNT=str(len(pairs)))
    for i, (key, value) in enumerate(pairs):
        out['GIT_CONFIG_KEY_%d' % i], out['GIT_CONFIG_VALUE_%d' % i] = key, value
    return out


def has_uncommitted(worktree):
    env = {k: v for k, v in os.environ.items() if k not in holds.GIT_SCRUB}
    return bool(git_answer(worktree, without_repository_filters(worktree, env),
                           ['status', '--porcelain', '--untracked-files=normal', '--ignore-submodules=dirty']).strip())


def brief_text(message, root):
    """The text of the one brief under the handover root that the message names and that has a Writes line, else ''."""
    if not root:
        return ''
    root = root.rstrip('/')
    real_root = os.path.realpath(root)
    named = re.compile(r'(?<![\w./~-])(?:%s/|/)[^\s`\'"<>|]*?\.md(?![\w/-])(?!\.\w)' % re.escape(root))
    found = {}
    for m in named.finditer(message):
        path = os.path.realpath(m.group(0))
        if not covers(real_root, path) or not os.path.isfile(path):
            continue
        try:
            with open(path, encoding='utf-8', errors='replace') as f:
                text = f.read()
        except OSError:
            return ''
        if holds.has_writes(text):
            found[path] = text
    return found.popitem()[1] if len(found) == 1 else ''


def covers(folder, path):
    return path == folder or path.startswith(folder.rstrip('/') + '/')


def spelling_on(worktree):
    """How paths compare on the worktree's disk: without case and Unicode form when the disk ignores case, else as written."""
    try:
        if os.path.samefile(os.path.join(worktree, '.git'), os.path.join(worktree, '.GIT')):
            return lambda path: unicodedata.normalize('NFC', unicodedata.normalize('NFC', path).casefold())
    except OSError:
        pass  # swallow-ok: no .git under a second spelling means that the disk keeps case apart
    return str


def place(path, worktree, spell):
    full = os.path.realpath(os.path.join(worktree, os.path.expanduser(path)))
    if spell(full) == spell(worktree):
        return worktree
    if not covers(spell(worktree), spell(full)):
        return full
    inside = '/'.join(full.split('/')[len(worktree.split('/')):])
    return os.path.realpath(os.path.join(worktree, holds.canon(inside, worktree)))


def bare(part):
    """A part of a Writes line without the brackets, quotes and final marks around it."""
    before = None
    while part != before:
        before = part
        part = part.strip(QUOTES).rstrip(',;:')
        m = BRACKETS_RE.fullmatch(part)
        if m:
            part = next(g for g in m.groups() if g is not None)
        if not re.search(r'(?:^|/)\.\.?$', part):
            part = part.rstrip('.')
    return part


def is_full_stop(scope, m):
    """Is the part at m, bare a single dot, the end of a sentence and not the worktree itself."""
    raw = m.group(0).rstrip(',;:')
    after_tick = scope[max(m.start() - 1, 0):m.start()] == '`' and scope[m.end():m.end() + 1] != '`'
    return (len(raw) > 1 and raw.endswith('.')) or (raw.startswith('.') and after_tick)


def names_in(part, worktree):
    """The files and folders one bare part of a Writes line stands for, None when it is no path."""
    def is_path(name):
        return '/' in name or '.' in name or os.path.lexists(os.path.join(worktree, name))

    glob = GLOB_RE.search(part)
    if glob:
        return [part[:part.rfind('/', 0, glob.start()) + 1] or './']
    if not is_path(part):
        return None
    runs = [run.strip('+-') for run in PLAIN_RE.findall(part)]
    return [part] + [run for run in runs if run and run != part and is_path(run)]


def files_named(message, root, worktree, spell):
    """(places, word) of a first message or of its one brief. places: [] when it changes nothing, None when it names none.
    word: the first part of a Writes line that is no path, else ''."""
    lines = LINE_END_RE.split(message if holds.has_writes(message) else brief_text(message, root))
    places, word, nothing = [], '', []
    for i, line in enumerate(lines):
        if not line.startswith(holds.WRITES_LEAD):
            continue
        scope = holds.block(lines, i)[len(holds.WRITES_LEAD):]
        nothing.append(scope.strip() in ('none named', 'none named.'))
        if nothing[-1]:
            continue
        scope = BRACE_LIST_RE.sub('*', scope)
        for m in PART_RE.finditer(scope):
            part = bare(m.group(0))
            if (not part and '..' not in m.group(0)) or (part == '.' and is_full_stop(scope, m)):
                continue
            names = names_in(part, worktree) if part else None
            if names is None:
                word = word or part or m.group(0)
            for name in names or []:
                at = place(name, worktree, spell)
                if at not in places:
                    places.append(at)
    return places or ([] if nothing and all(nothing) else None), word


def files_of(worker, root, worktree, spell):
    """(places, word, whose line holds the word) of a worker and its helpers. A helper without a line adds nothing."""
    places, word = files_named(worker['message'], root, worktree, spell)
    whose = 'that worker'
    for helper in worker['helpers']:
        more, helper_word = files_named(helper['message'], root, worktree, spell)
        if places is not None:
            places = places + (more or [])
        if helper_word and not word:
            word, whose = helper_word, 'its helper %s' % worker_name(helper)
    return places, word, whose


def shared_files(mine, theirs, worktree, spell):
    out = []
    for m in mine:
        for t in theirs:
            hit = m if covers(spell(t), spell(m)) else t if covers(spell(m), spell(t)) else None
            if hit is None:
                continue
            name = 'the whole worktree' if hit == worktree else os.path.relpath(hit, worktree) if covers(worktree, hit) else hit
            if name not in out:
                out.append(name)
    return out


def visible(text):
    shown = ''.join(' ' if unicodedata.category(c) in ('Cc', 'Cf', 'Zl', 'Zp') else c for c in text)
    return re.sub(r'\s+', ' ', shown).strip()[:120]


def worker_name(thread):
    return 'thread %s' % thread['id']


def replaced(message):
    return [l[len(REPLACES_LEAD):].strip().strip('`') for l in message.splitlines() if l.startswith(REPLACES_LEAD)]


def conflict(mine, word, theirs, their_word, whose, worktree, spell):
    """(what stands against the start, the way out: correct, add, wait or apart), ('', '') when the files are apart."""
    if word:
        return 'The Writes line of this start holds "%s", which is no file or folder here.' % visible(word), 'correct'
    if mine is None:
        return 'This start names no files.', 'add'
    if their_word:
        return 'The Writes line of %s holds "%s", which is no file or folder here.' % (whose, visible(their_word)), 'wait'
    if theirs is None:
        return 'That worker names no files.', 'wait'
    names = shared_files(mine, theirs, worktree, spell)
    if not names:
        return '', ''
    more = ' and %d more' % (len(names) - MAX_NAMED) if len(names) > MAX_NAMED else ''
    return 'Both name: %s%s.' % (', '.join(visible(n) for n in names[:MAX_NAMED]), more), 'apart'


def way_out(ways, uncommitted, first_id):
    who = 'that worker has' if len(ways) == 1 else 'these workers have'
    own_line = {'add': 'Add a line "> **Writes:** <files>" to the first message of this start.',
                'correct': 'Correct the Writes line of this start: only files and folders, a new folder with a final "/".'}.get(ways[0], '')
    if uncommitted:
        commit = 'Or commit' if own_line else 'Commit'
        take_over = '%s those changes, or take them over with this line in the first message:\n%s %s' % (commit, REPLACES_LEAD, first_id)
        return '\n'.join(filter(None, [own_line, take_over]))
    if own_line:
        return own_line
    if 'wait' in ways:
        return 'Wait until %s finished, or start in a new worktree.' % who
    return 'Name files that are apart, wait until %s finished, or start in a new worktree.' % who


def judge_worktree(a, message):
    """(exit code, text) for a start in a.worktree."""
    worktree = os.path.realpath(a.worktree)
    known = {}

    def same(path):
        if not isinstance(path, str) or not path or '\0' in path:
            return False
        if path not in known:
            try:
                known[path] = os.path.samefile(path, worktree)
            except OSError:
                known[path] = os.path.realpath(path) == worktree
        return known[path]

    caller_is_here, workers = read_state(a.db, a.session, same)
    others = [w for w in workers if w['at_work']]
    unknown = [w for w in workers if 'unread' in w]
    uncommitted = False
    if not others and not unknown:
        if caller_is_here or not workers or not has_uncommitted(worktree):
            return 0, ''
        idle = [w for w in workers if not w['finished']]
        if not idle:
            return 0, 'This worktree holds uncommitted changes, last used by %s.' % worker_name(latest(workers))
        others, uncommitted = [latest(idle)], True
        if others[0]['id'] in replaced(message):
            return 0, ''
    spell = spelling_on(worktree)
    mine, word = files_named(message, a.handover_root, worktree, spell)
    if mine == [] and not word:
        return 0, ''
    lines, ways = [], []
    for w in others:
        theirs, their_word, whose = files_of(w, a.handover_root, worktree, spell)
        why, way = conflict(mine, word, theirs, their_word, whose, worktree, spell)
        if why:
            state = 'left uncommitted changes in this worktree' if uncommitted else 'is at work in this worktree'
            lines.append('%s %s. %s' % (worker_name(w), state, why))
            ways.append(way)
    if lines:
        return 1, '\n'.join(lines + [way_out(ways, uncommitted, others[0]['id'])])
    if unknown:
        raise Fault("the state of %s can't be read in T3's database" % worker_name(unknown[0]['unread']))
    return 0, ''


def main():
    ap = argparse.ArgumentParser(prog='t3-start-check.py', description=__doc__.split('\n')[0])
    sub = ap.add_subparsers(dest='check', required=True)
    sp = sub.add_parser('worktree', help='may a thread start in this existing worktree')
    for option in ('--db', '--worktree', '--session', '--handover-root'):
        sp.add_argument(option, required=True)
    a = ap.parse_args()
    sys.stdin.reconfigure(encoding='utf-8', errors='replace')
    sys.stdout.reconfigure(encoding='utf-8', errors='replace')
    try:
        code, text = judge_worktree(a, sys.stdin.read())
    except Fault as e:
        code, text = 3, 'worktree check: %s' % e
    except Exception as e:
        code, text = 3, 'worktree check: scripts/lib/t3-start-check.py stopped with %s' % type(e).__name__
    if text:
        print(text)
    return code


if __name__ == '__main__':
    sys.exit(main())
