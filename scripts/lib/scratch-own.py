"""worktree.sh scratch: a session makes a work folder in the scratch place and removes it again when it has finished.

usage: scratch-own.py <scratch place> new <name>
       scratch-own.py <scratch place> done [--dry-run] <folder>

"new" puts a record in the folder: who made it, when, and where. "done" removes only a folder whose record names the
calling session, and refuses when it is in use, when that cannot be told, or when work in it exists nowhere else.
The folder is moved aside before the last check, nothing follows a link, and the record goes last, so a stopped
removal can be run again.
Exit: 0 done, 1 something is left, 2 refused, nothing removed.
"""
import os
import re
import shutil
import signal
import stat
import subprocess
import sys
import time

RECORD = '.himmel-owner'
ASIDE = '.going'
NAME = re.compile(r'[A-Za-z0-9_][A-Za-z0-9._-]*')
ID = re.compile(r'[A-Za-z0-9:._%-]{8,512}')
SESSIONS = (('thread', 'T3CODE_THREAD_ID'), ('claude', 'CLAUDE_CODE_SESSION_ID'), ('codex', 'CODEX_THREAD_ID'))
LIB = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'worktree-inuse.sh')
ENV = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
ENV.update(GIT_OPTIONAL_LOCKS='0', GIT_NO_LAZY_FETCH='1', GIT_TERMINAL_PROMPT='0', GH_PROMPT_DISABLED='1')
QUIET = [x for c in ('core.fsmonitor=false', 'core.hooksPath=/dev/null', 'maintenance.auto=false', 'gc.auto=0') for x in ('-c', c)]
STOPS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
FOLDER = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW


class Refused(Exception):
    pass


class Partly(Refused):
    pass


class Stopped(BaseException):
    pass


def run(args, **more):
    return subprocess.run(args, capture_output=True, env=ENV, encoding='utf-8', errors='surrogateescape', stdin=subprocess.DEVNULL, **more)


def git(where, *args):
    r = run(['git', *QUIET, '-C', where, *args])
    if r.returncode:
        raise Refused('git %s failed in %s: %s' % (args[0], where, r.stderr.strip()[:200]))
    return r.stdout


def caller():
    for kind, name in SESSIONS:
        value = os.environ.get(name, '')
        if value:
            if not ID.fullmatch(value):
                raise Refused('%s holds no usable id, so nobody can be put on record' % name)
            return '%s %s' % (kind, value)
    raise Refused('this agent gives its commands no session id (looked for %s), so nobody can be put on record'
                  % ', '.join(name for _, name in SESSIONS))


def same(a, b):
    return (a.st_dev, a.st_ino) == (b.st_dev, b.st_ino)


def inside(place, path):
    return path == place or path.startswith(place + '/')


def parts_of(alias, root, given):
    for place in (alias, root):
        if given.startswith(place + '/'):
            given = given[len(place) + 1:]
            break
    parts = (given[:-1] if given.endswith('/') else given).split('/')
    if given.startswith('/') or not all(NAME.fullmatch(p) for p in parts):
        raise Refused('%r is no folder below the scratch place %s (plain names only, no "..")' % (given, root))
    if any(part.endswith(ASIDE) for part in parts):
        raise Refused('a name that ends in %s belongs to a stopped removal' % ASIDE)
    return parts


def open_parent(root, parts):
    fd = os.open(root, FOLDER)
    for part in parts[:-1]:
        try:
            below = os.open(part, FOLDER, dir_fd=fd)
        except OSError as e:
            raise Refused('%s in the path is a link or no folder (%s)' % (part, e.strerror)) from e
        finally:
            os.close(fd)
        fd = below
    return fd


def look(name, parent):
    try:
        return os.lstat(name, dir_fd=parent)
    except FileNotFoundError:
        return None


def read_record(fd):
    try:
        at = os.open(RECORD, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    except OSError as e:
        raise Refused('nobody is on record as its maker') from e
    with open(at, encoding='utf-8', errors='surrogateescape') as f:
        if not stat.S_ISREG(os.fstat(at).st_mode):
            raise Refused('its record is no plain file')
        lines = [line.split(' ', 1) for line in f.read().splitlines() if ' ' in line]
    rows = dict(lines)
    rows['begun'] = {tree: head for head, _, tree in (row[1].partition(' ') for row in lines if row[0] == 'tree')}
    if not rows.get('made', '').isdigit() or 'path' not in rows or 'owner' not in rows:
        raise Refused('its record cannot be read')
    return rows


def add_to_record(fd, text):
    at = os.open(RECORD, os.O_WRONLY | os.O_APPEND | os.O_NOFOLLOW, dir_fd=fd)
    try:
        os.write(at, os.fsencode(text))
    finally:
        os.close(at)


def own_record(fd, path):
    rows, me = read_record(fd), caller()
    if rows['path'] != path:
        raise Refused('its record was written for another folder: %s' % rows['path'])
    if rows['owner'] != me:
        raise Refused('another session made it')
    return rows


class Seen:
    """What one walk found. Two equal prints mean that nothing in the folder changed between them."""

    def __init__(self, path, begun, rest=False):
        self.path, self.begun, self.rest = path, begun, rest
        self.files = self.folders = self.size = self.newest = 0
        self.trees, self.clones = [], []

    def print(self):
        return self.files, self.folders, self.size, self.newest

    def text(self):
        return '%.1f MB, %d files, %d folders' % (self.size / 1e6, self.files, self.folders)


def note_repository(seen, top, subs, files):
    dot = os.path.join(top, '.git')
    if seen.rest and '.git' not in files:
        return
    if os.path.islink(dot):
        raise Refused('%s is a link' % dot)
    if '.git' in files:
        with open(dot, errors='surrogateescape') as f:
            admin = os.path.join(top, f.readline().strip().replace('gitdir: ', '', 1))
        if seen.rest and os.path.isfile(os.path.join(admin, 'commondir')):
            raise Refused('a worktree was put into it afterwards: %s' % top)
        if not os.path.isdir(admin):
            if seen.rest or os.path.relpath(top, seen.path) in seen.begun:
                return
            raise Refused('the repository of %s cannot be found' % top)
        (seen.trees if os.path.isfile(os.path.join(admin, 'commondir')) else seen.clones).append(top)
    elif '.git' in subs:
        seen.clones.append(top)
    elif 'HEAD' in files and 'objects' in subs and 'refs' in subs and '.git' not in top.split('/'):
        seen.clones.append(top)


def nested_owner(top, files, me):
    if RECORD in files:
        fd = os.open(top, FOLDER)
        try:
            if read_record(fd)['owner'] != me:
                raise Refused('another session made %s' % top)
        finally:
            os.close(fd)


def walk(path, begun, rest=False):
    def stop(e):
        raise Refused('%s cannot be read' % e.filename)
    seen, me, device = Seen(path, begun, rest), caller(), os.lstat(path).st_dev
    for top, subs, files in os.walk(path, onerror=stop):
        for name in subs + files:
            st = os.lstat(os.path.join(top, name))
            if st.st_dev != device:
                raise Refused('%s lies on another disk' % os.path.join(top, name))
            if st.st_uid != os.getuid():
                raise Refused('%s belongs to another account' % os.path.join(top, name))
            is_folder = stat.S_ISDIR(st.st_mode)
            seen.folders += is_folder
            seen.files += not is_folder
            seen.size += st.st_blocks * 512
            seen.newest = max(seen.newest, st.st_ctime_ns)
        nested_owner(top, files, me)
        note_repository(seen, top, subs, files)
    return seen


def processes():
    r = run(['ps', '-A', '-ww', '-o', 'pid=', '-o', 'ppid=', '-o', 'uid=', '-o', 'stat=', '-o', 'etime=', '-o', 'args='])
    found = {}
    for line in r.stdout.split('\n'):
        row = line.split(None, 5)
        if len(row) < 5:
            continue
        clock = [int(n) for n in re.split('[-:]', row[4]) if n.isdigit()]
        age = sum(n * (1, 60, 3600, 86400)[i] for i, n in enumerate(reversed(clock)))
        found[int(row[0])] = (int(row[1]), int(row[2]), row[3], time.time() - age, row[5] if len(row) > 5 else '')
    if r.returncode or os.getpid() not in found:
        raise Refused('the running programs cannot be listed')
    return found


def held_linux(pids):
    held = {}
    for pid in pids:
        place = '/proc/%d/' % pid
        try:
            links = [place + 'cwd', place + 'exe'] + [place + 'fd/' + n for n in os.listdir(place + 'fd')]
            os.readlink(place + 'cwd')
        except OSError:
            continue
        held[pid] = set()
        for link in links:
            try:
                held[pid].add(os.readlink(link))
            except OSError:
                continue
    return held


def held_mac(pids):
    tool = shutil.which('lsof') or '/usr/sbin/lsof'
    try:
        out = run([tool, '-nP', '-w', '-Fpfn', '-a', '-u', str(os.getuid()), '-p', ','.join(map(str, pids))], timeout=120).stdout
    except (OSError, subprocess.TimeoutExpired) as e:
        raise Refused('lsof gives no answer, so nobody can tell who uses it') from e
    held, pid, known = {}, 0, set()
    for line in out.split('\n'):
        if line[:1] == 'p':
            pid = int(line[1:])
            held[pid] = set()
        elif line == 'fcwd':
            known.add(pid)
        elif line[:1] == 'n':
            held[pid].add(line[1:])
    return {p: paths for p, paths in held.items() if p in known}


def unseen(pids, held, made):
    """Programs of this account that nobody can look into, started after the folder was made and not by a login of root's."""
    now = processes()

    def login(pid):
        parent = now[pid][0]
        return parent > 1 and parent in now and now[parent][1] == 0
    return [p for p in pids if p not in held and p in now and 'Z' not in now[p][2] and now[p][3] >= made - 2 and not login(p)]


def check_free(places, made):
    listed = processes()
    parents, pid = set(), os.getpid()
    while pid in listed and pid not in parents:
        parents.add(pid)
        pid = listed[pid][0]
    named = re.compile('(?:%s)(?![A-Za-z0-9._-])' % '|'.join(re.escape(p) for p in places))
    for pid, row in listed.items():
        if pid not in parents and named.search(row[4]):
            raise Refused('program %d was started with its path: %s' % (pid, row[4][:120]))
    todo, held = [p for p, row in listed.items() if row[1] == os.getuid() and p != os.getpid()], {}
    for _ in range(3):
        held.update((held_mac if sys.platform == 'darwin' else held_linux)(todo))
        todo = unseen(todo, held, made)
        if not todo:
            break
    if todo:
        raise Refused('program %d (%s) cannot be looked into, so nobody can tell whether it uses the folder' % (todo[0], listed[todo[0]][4][:80]))
    for pid, paths in held.items():
        if any(inside(place, path) for place in places for path in paths):
            raise Refused('program %d uses it: %s%s' % (pid, listed[pid][4][:120], ' (this is your own shell, leave the folder first)' if pid in parents else ''))


def check_thread(call, path):
    r = run(['bash', '-c', '. "$1" && if "$2" "$3"; then printf "keep %s" "$WORKTREE_KEEP_REASON"; else printf free; fi', '_', LIB, call, path])
    if r.stdout != 'free' or r.returncode:
        raise Refused('%s: %s' % (path, r.stdout[5:] or 'its use cannot be told'))


def outside_remotes(repo, top):
    names = []
    for name in git(repo, 'remote').split():
        url = git(repo, 'remote', 'get-url', name).strip()
        url = url[7:] if url.startswith('file://') else url
        if ':' in url.split('/')[0] or not inside(top, os.path.realpath(os.path.join(repo, url))):
            names.append('--remotes=' + name)
    return names


def merged(repo, tip):
    try:
        r = run(['gh', 'api', 'repos/{owner}/{repo}/commits/%s/pulls' % tip, '--jq', 'any(.[]; .merged_at != null and .head.sha == "%s")' % tip], cwd=repo, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return r.returncode == 0 and r.stdout.strip() == 'true'


def check_pushed(repo, top, tips):
    known = outside_remotes(repo, top)
    for tip in sorted(tips):
        if git(repo, 'rev-list', '--max-count=1', tip, '--not', *known).strip() and not merged(repo, tip):
            raise Refused('%s has commits that are neither pushed nor merged (%s)' % (repo, tip[:12]))


def check_clean(repo):
    if git(repo, 'status', '--porcelain', '--untracked-files=all').strip():
        raise Refused('%s has uncommitted work' % repo)
    check_thread('worktree_keep_reason', repo)


def half_removed(tree, top, begun):
    """An earlier removal of this worktree, checked at this commit, was stopped: only files that git deleted are missing."""
    if begun.get(os.path.relpath(tree, top)) != git(tree, 'rev-parse', '--verify', 'HEAD').strip():
        return False
    rows = git(tree, 'status', '--porcelain', '--untracked-files=all').splitlines()
    return bool(rows) and all(row.startswith(' D ') for row in rows)


def remove_tree(fd, tree, folder, begun):
    check_tree(tree, folder.path, begun)
    main = git(tree, 'rev-parse', '--path-format=absolute', '--git-common-dir').strip()
    force = ['--force'] if half_removed(tree, folder.path, begun) else []
    name = os.path.relpath(tree, folder.path)
    if '\n' in name:
        raise Refused('the name of the worktree %r cannot be put on record' % tree)
    add_to_record(fd, 'tree %s %s\n' % (git(tree, 'rev-parse', '--verify', 'HEAD').strip(), name))
    check_free(folder.places, folder.made)
    if not folder.is_still(folder.name, fd) or os.path.realpath(tree) != tree:
        raise Refused('%s was exchanged a moment ago' % tree)
    folder.begun = True
    git(main, 'worktree', 'remove', *force, tree)


def check_tree(tree, top, begun):
    maker = os.path.join(git(tree, 'rev-parse', '--absolute-git-dir').strip(), 'himmel-owner')
    if os.path.isfile(maker):
        with open(maker, errors='surrogateescape') as f:
            rows = dict(line.split(' ', 1) for line in f.read(8192).splitlines() if ' ' in line)
        mine = {kind: '%s %s' % (kind, os.environ.get(name)) for kind, name in SESSIONS}
        thread, session = rows.get('thread', 'unknown'), rows.get('session', 'unknown')
        theirs = 'thread ' + thread if thread != 'unknown' else session
        if theirs != 'unknown' and theirs not in mine.values():
            raise Refused('another session made the worktree %s' % tree)
    if half_removed(tree, top, begun):
        check_thread('worktree_keep_reason', tree)
        return
    check_clean(tree)
    check_pushed(tree, top, {git(tree, 'rev-parse', '--verify', 'HEAD').strip()})


def check_clone(clone, top):
    bare = git(clone, 'rev-parse', '--is-bare-repository').strip() == 'true'
    for line in git(clone, 'worktree', 'list', '--porcelain').split('\n'):
        other = line[9:] if line.startswith('worktree ') else top
        if not inside(top, os.path.realpath(other)) and os.path.lexists(other):
            raise Refused('the worktree %s belongs to %s' % (other, clone))
    if not bare:
        check_clean(clone)
    tips = {row.split()[0] for row in git(clone, 'for-each-ref', '--format=%(objectname) %(refname)').splitlines() if not row.split()[1].startswith('refs/remotes/')}
    head = run(['git', *QUIET, '-C', clone, 'rev-parse', '-q', '--verify', 'HEAD']).stdout.strip()
    check_pushed(clone, top, tips | ({head} if head else set()))


def wipe(fd, device, left, keep=''):
    os.fchmod(fd, 0o700)
    for name in os.listdir(fd):
        if name == keep:
            continue
        try:
            st = os.lstat(name, dir_fd=fd)
            if not stat.S_ISDIR(st.st_mode):
                os.unlink(name, dir_fd=fd)
                continue
            below = os.open(name, FOLDER, dir_fd=fd)
            try:
                if os.fstat(below).st_dev != device:
                    raise OSError(0, 'lies on another disk')
                wipe(below, device, left)
            finally:
                os.close(below)
            os.rmdir(name, dir_fd=fd)
        except FileNotFoundError:
            continue
        except OSError as e:
            left.append('%s: %s' % (name, e.strerror))


class Folder:
    def __init__(self, alias, root, given):
        parts = parts_of(alias, root, given)
        self.name, self.aside = parts[-1], parts[-1] + ASIDE
        self.path = os.path.join(root, *parts)
        self.places = [os.path.join(place, *parts) + end for place in {alias, root} for end in ('', ASIDE)]
        self.parent = open_parent(root, parts)
        self.begun, self.made = False, 0

    def open(self, name):
        st = look(name, self.parent)
        if st is None:
            raise Refused('there is no folder %s' % self.path)
        if not stat.S_ISDIR(st.st_mode):
            raise Refused('%s is a link or no folder' % self.path)
        fd = os.open(name, FOLDER, dir_fd=self.parent)
        if not same(st, os.fstat(fd)):
            raise Refused('%s was exchanged a moment ago' % self.path)
        return fd

    def is_still(self, name, fd):
        st = look(name, self.parent)
        return st is not None and same(st, os.fstat(fd))

    def move(self, fd, old, new):
        if look(new, self.parent) is not None or not self.is_still(old, fd):
            raise Refused('%s or %s was exchanged or is in the way' % (old, new))
        os.rename(old, new, src_dir_fd=self.parent, dst_dir_fd=self.parent)
        if not self.is_still(new, fd):
            raise Refused('%s was exchanged a moment ago, nothing was deleted' % new)

    def remove(self, fd):
        """The folder stands aside and is checked. Everything goes but the record, then the record, then the folder."""
        if not self.is_still(self.aside, fd):
            raise Refused('%s was exchanged a moment ago' % self.aside)
        left = []
        wipe(fd, os.fstat(fd).st_dev, left, RECORD)
        if left or os.listdir(fd) != [RECORD]:
            print('LEFT %s%s: %s' % (self.path, ASIDE, '; '.join(left[:5]) or 'somebody wrote into it'), file=sys.stderr)
            print('Run the same command again when the cause is gone.', file=sys.stderr)
            return 1
        for s in STOPS:
            signal.signal(s, signal.SIG_IGN)
        os.unlink(RECORD, dir_fd=fd)
        if self.is_still(self.aside, fd):
            os.rmdir(self.aside, dir_fd=self.parent)
        print('REMOVED %s' % self.path)
        return 0


def finish(folder, dry):
    """An earlier removal was stopped. Returns None when the folder is whole again and needs all checks."""
    fd = folder.open(folder.aside)
    rows = own_record(fd, folder.path)
    if 'deleting' not in rows:
        if not dry:
            folder.move(fd, folder.aside, folder.name)
            return None
        print('WOULD REMOVE %s, a removal was stopped before it deleted anything' % folder.path)
        return 0
    rest = walk(folder.path + ASIDE, rows['begun'], rest=True)
    for path in (folder.path, folder.path + ASIDE):
        check_thread('worktree_owner_keeps', path)
    check_free(folder.places, int(rows['made']))
    print('%s the rest of %s: %s' % ('WOULD REMOVE' if dry else 'REMOVING', folder.path, rest.text()), flush=True)
    return 0 if dry else folder.remove(fd)


def check_all(folder, made, begun):
    seen = walk(folder.path, begun)
    check_free(folder.places, made)
    check_thread('worktree_owner_keeps', folder.path)
    for tree in seen.trees:
        check_tree(tree, folder.path, begun)
    for clone in seen.clones:
        check_clone(clone, folder.path)
    return seen


def done(folder, dry):
    if look(folder.aside, folder.parent) is not None:
        code = finish(folder, dry)
        if code is not None:
            return code
    fd = folder.open(folder.name)
    rows = own_record(fd, folder.path)
    made = folder.made = int(rows['made'])
    seen = check_all(folder, made, rows['begun'])
    print('%s %s: %s' % ('WOULD REMOVE' if dry else 'REMOVING', folder.path, seen.text()), flush=True)
    for kind, found in (('worktree', seen.trees), ('clone', seen.clones)):
        for path in found:
            print('  with the %s %s' % (kind, path), flush=True)
    if dry:
        return 0
    try:
        for tree in sorted(seen.trees, reverse=True):
            remove_tree(fd, tree, folder, rows['begun'])
        set_aside(fd, folder, made)
    except (Refused, OSError) as e:
        if folder.begun:
            raise Partly(e) from e
        raise
    return folder.remove(fd)


def set_aside(fd, folder, made):
    begun = own_record(fd, folder.path)['begun']
    before = check_all(folder, made, begun).print()
    folder.move(fd, folder.name, folder.aside)
    try:
        if walk(folder.path + ASIDE, begun).print() != before:
            raise Refused('it changed during the check')
        check_free(folder.places, made)
        add_to_record(fd, 'deleting %d\n' % time.time())
    except BaseException:
        folder.move(fd, folder.aside, folder.name)
        raise


def new(folder):
    owner = caller()
    if look(folder.aside, folder.parent) is not None:
        raise Refused('the removal of an older %s was stopped, finish it first with "done"' % folder.path)
    try:
        os.mkdir(folder.name, 0o700, dir_fd=folder.parent)
    except FileExistsError as e:
        raise Refused('%s is there already, and only its maker can be put on record' % folder.path) from e
    fd = os.open(folder.name, FOLDER, dir_fd=folder.parent)
    at = os.open(RECORD, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=fd)
    with open(at, 'w', encoding='utf-8', errors='surrogateescape') as f:
        f.write('made %d\npath %s\nowner %s\n' % (time.time(), folder.path, owner))
    print(folder.path)
    return 0


def stop(number, _):
    raise Stopped(number)


def main(args):
    usage = 'usage: worktree.sh scratch new <name> | scratch done [--dry-run] <folder>'
    alias, verb, rest = args[0], args[1] if len(args) > 1 else '', args[2:]
    dry = verb == 'done' and '--dry-run' in rest[:1]
    rest = rest[1:] if dry else rest
    if verb not in ('new', 'done') or len(rest) != 1 or rest[0].startswith('-'):
        print(usage, file=sys.stderr)
        return 2
    for s in STOPS:
        signal.signal(s, stop)
    folder = None
    try:
        caller()
        if verb == 'new':
            os.makedirs(alias, mode=0o700, exist_ok=True)
        folder = Folder(alias, os.path.realpath(alias), rest[0])
        return new(folder) if verb == 'new' else done(folder, dry)
    except Partly as e:
        print('LEFT %s: %s' % (folder.path, e), file=sys.stderr)
        print('Its worktrees are removed in part or in full. Run the same command again when the cause is gone.', file=sys.stderr)
        return 1
    except (Refused, OSError) as e:
        print('REFUSED %s: %s' % (rest[0], e), file=sys.stderr)
        return 2
    except Stopped as e:
        where = '' if folder is None else folder.path + (ASIDE if look(folder.aside, folder.parent) else '')
        begun = folder is not None and (folder.begun or where.endswith(ASIDE))
        print('STOPPED %s by signal %s: %s' % (rest[0], e, 'what is left stands in %s; run the same command again' % where if begun else
              'nothing was removed'), file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
