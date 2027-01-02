"""worktree.sh copies: removes finished clones of this repository from scratch folders.

usage: scratch-copies.py --main <repo> [--apply] [--min-days N] [--time-budget SECS] <scratch folder>...

Only a whole clone goes; every file beside it stays. First its commits go to refs/himmel-prune-backup/copies/ of the
main repository, and its changed, new and ignored files to <scratch folder>/himmel-kept/, compared after the copy.
A clone with a doubt stays. Without --apply it only lists.
Exit: 0 done, 1 a removal failed, 2 cannot run.
"""
import argparse
import json
import os
import re
import shutil
import signal
import stat
import subprocess
import sys
import time

BUILT = {'node_modules', '__pycache__', '.pytest_cache', '.ruff_cache', '.mypy_cache', '.venv', 'dist', 'build', '.vitest', '.tokensave'}
SECRET = re.compile(r'^\.env|secret|token|credential|\.(pem|key|p12)$', re.I)
KEY_FILE = re.compile(r'^\.env|\.(pem|key|p12)(\.|$)|^(credentials?|secrets?|tokens?)(\.|$)', re.I)
NUMBER = re.compile(r'(?<!\d)\d{4,5}(?!\d)')
SCRATCH = re.compile(r'(^|[/_])(tmp|scratch)(\.noindex)?(/|$)')
BACKUP = 'refs/himmel-prune-backup/copies/'
KEPT = 'himmel-kept'
KEEP_MOST = 100_000_000
DEPTH = 8
ENV = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
ENV.update(GIT_OPTIONAL_LOCKS='0', GIT_NO_LAZY_FETCH='1')
QUIET = [x for c in ('core.fsmonitor=false', 'core.hooksPath=/dev/null', 'maintenance.auto=false', 'gc.auto=0') for x in ('-c', c)]


class Keep(Exception):
    pass


def git(where, *args, text=None):
    r = subprocess.run(['git', *QUIET, '-C', where, *args], input=text, capture_output=True, env=ENV, encoding='utf-8', errors='surrogateescape')
    if r.returncode:
        raise Keep('git %s failed in %s' % (args[0], where))
    return r.stdout


def lines(items):
    return ''.join(i + '\n' for i in sorted(items))


def walk(top):
    def stop(e):
        raise e
    return os.walk(top, onerror=stop)


def find_clones(root):
    clones, linked = [], []
    for top, subs, files in os.walk(root):
        dot = os.path.join(top, '.git')
        if '.git' in subs or '.git' in files:
            (clones if os.path.isdir(dot) and not os.path.islink(dot) else linked).append(top)
            subs[:] = []
        elif os.path.relpath(top, root).count('/') + 1 >= DEPTH:
            subs[:] = []
        else:
            subs[:] = [s for s in subs if s != 'node_modules' and not (top == root and s == KEPT)]
    return clones, linked


def lenders(repos):
    lent = set()
    for c in repos:
        try:
            with open(os.path.join(c, '.git/objects/info/alternates'), errors='surrogateescape') as f:
                lent |= {os.path.realpath(os.path.join(c, '.git/objects', line.strip())) for line in f if line.strip()}
        except (FileNotFoundError, NotADirectoryError):
            pass
        except PermissionError:
            no_folder_in_it = os.lstat(c).st_nlink == 2
            if os.path.lexists(os.path.join(c, '.git')) or not no_folder_in_it:
                raise
    return lent


def open_files():
    found = set()
    if sys.platform == 'darwin':
        r = subprocess.run(['lsof', '-Fpn', '-p', str(os.getpid()), '-u', str(os.getuid())], capture_output=True, encoding='utf-8', errors='surrogateescape')
        if 'p%d\n' % os.getpid() in r.stdout:
            found = {line[1:] for line in r.stdout.split('\n') if line.startswith('n/')}
    else:
        for pid in filter(str.isdigit, os.listdir('/proc')):
            links = ['/proc/%s/cwd' % pid]
            try:
                links += ['/proc/%s/fd/%s' % (pid, n) for n in os.listdir('/proc/%s/fd' % pid)]
            except OSError:
                pass
            for link in links:
                try:
                    found.add(os.readlink(link))
                except OSError:
                    pass
    if not found:
        raise Keep('cannot tell which programs use it')
    return found


def under(place, paths):
    return any(p == place or p.startswith(place + '/') for p in paths)


def newest(top):
    last, size = 0, 0
    shared = os.path.join(top, '.git/objects')
    for d, subs, files in walk(top):
        for n in files + subs + ['.']:
            st = os.lstat(os.path.join(d, n))
            last = max(last, st.st_mtime, 0 if under(shared, [d]) or d == top and n == '.' else st.st_ctime)
            size += st.st_blocks * 512 if stat.S_ISREG(st.st_mode) and st.st_nlink == 1 else 0
    return last, size


def open_pulls(main):
    r = subprocess.run(['gh', 'pr', 'list', '--state', 'open', '--limit', '1000', '--json', 'headRefName,headRefOid'], cwd=main, capture_output=True, text=True, env=ENV)
    rows = json.loads(r.stdout) if r.returncode == 0 else None
    if rows is None or len(rows) >= 1000:
        raise Keep('the open pull requests cannot be read')
    return {n for row in rows for n in NUMBER.findall(row['headRefName'])}, {row['headRefOid'] for row in rows}


def owned_folders():
    lib = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'worktree-inuse.sh')
    r = subprocess.run(['bash', '-c', '. "$1" && _worktree_load_owners && [ "$WORKTREE_OWNERS_STATE" != unreadable ] && printf "%s\\n" "$WORKTREE_OWNERS"', '_', lib],
                       capture_output=True, env=ENV, encoding='utf-8', errors='surrogateescape')
    if r.returncode:
        raise Keep('the T3 threads cannot be read')
    return {line.split('\t', 1)[1] for line in r.stdout.split('\n') if '\t' in line}


def linked_trees(clone):
    try:
        return [os.path.join(clone, '.git/worktrees', n) for n in os.listdir(os.path.join(clone, '.git/worktrees'))]
    except FileNotFoundError:
        return []


def linked_alive(clone):
    for tree in linked_trees(clone):
        with open(os.path.join(tree, 'gitdir')) as f:
            if os.path.lexists(f.read().strip()):
                return True
    return False


def only_commits(repo, shas):
    rows = git(repo, 'cat-file', '--batch-check=%(objectname) %(objecttype)', text=lines(shas)).splitlines()
    return {row.split()[0] for row in rows if row.endswith(' commit')}


def commits_of(clone):
    shas = set(git(clone, 'for-each-ref', '--format=%(objectname) %(*objectname)').split())
    for tree in [os.path.join(clone, '.git')] + linked_trees(clone):
        logs = [os.path.join(d, f) for d, _, files in os.walk(os.path.join(tree, 'logs')) for f in files]
        for path in [os.path.join(tree, 'HEAD')] + logs:
            with open(path, errors='surrogateescape') as f:
                shas |= set(re.findall(r'^(?:[0-9a-f]{40} )?([0-9a-f]{40})\b', f.read(), re.M))
    return only_commits(clone, shas)


def missing_in(main, shas):
    known = only_commits(main, shas)
    loose = set(git(main, 'rev-list', '--stdin', '--not', '--exclude=refs/checkpoints/*', '--all', text=lines(known)).split()) if known else set()
    return (shas - known) | (known & loose)


def own_files(clone):
    out = [row[2:] for row in git(clone, 'ls-files', '-v', '-z').split('\0') if row and row[0] != 'H']
    for name in os.listdir(os.path.join(clone, '.git')):
        if name.startswith('himmel'):
            out += [os.path.relpath(os.path.join(d, f), clone) for d, _, files in os.walk(os.path.join(clone, '.git', name)) for f in files]
    for row in git(clone, 'status', '--porcelain', '-z', '--no-renames', '--untracked-files=all', '--ignored').split('\0'):
        state, path = row[:2], row[3:]
        if path.endswith('/'):
            raise Keep('another repository lies in it: %s' % path)
        if not row or state == '!!' and any(p in BUILT for p in path.split('/')):
            continue
        if state[0] not in ' ?!D' and state[1] != ' ':
            raise Keep('it has staged changes that differ from its files')
        out.append(path)
    out = sorted({p for p in out if os.path.lexists(os.path.join(clone, p))})
    tracked = set(git(clone, 'ls-tree', '-r', '-z', '--name-only', 'HEAD').split('\0'))
    size = 0
    for path in out:
        st = os.lstat(os.path.join(clone, path))
        size += st.st_size
        if (KEY_FILE if path in tracked else SECRET).search(os.path.basename(path)):
            raise Keep('a file with a secret-looking name lies in it')
        if not (stat.S_ISREG(st.st_mode) or stat.S_ISLNK(st.st_mode)):
            raise Keep('%s is no plain file' % path)
    if size > KEEP_MOST:
        raise Keep('it has %d MB of its own files' % (size / 1e6))
    return out


def same(a, b):
    if os.path.islink(a) or os.path.islink(b):
        return os.path.islink(a) and os.path.islink(b) and os.readlink(a) == os.readlink(b)
    with open(a, 'rb') as x, open(b, 'rb') as y:
        while True:
            p, q = x.read(1 << 20), y.read(1 << 20)
            if p != q:
                return False
            if not p:
                return True


def address(repo):
    try:
        url = git(repo, 'config', '--get', 'remote.origin.url').strip()
    except Keep:
        return None
    return '/'.join(re.split('[/:]', re.sub(r'(\.git)?/*$', '', url.lower()))[-2:])


def ours(main, roots, clone):
    if address(clone) == address(main) is not None:
        return True
    return bool(roots & set(git(clone, 'rev-list', '--max-parents=0', '--all').split()))


def doubt(a, root, clone, pulls, owned, limit):
    numbers, heads = pulls
    if clone.endswith('.going'):
        raise Keep('a clean-up was stopped while it was moved aside')
    if under(clone, owned) or any(clone.startswith(o + '/') for o in owned if o.startswith(root + '/')):
        raise Keep('an open T3 thread owns it')
    if numbers & set(NUMBER.findall(clone)):
        raise Keep('an open pull request has its ticket number')
    if heads & set(git(clone, 'rev-list', 'HEAD', '--branches').split()):
        raise Keep('an open pull request has its commit')
    if os.path.lexists(os.path.join(clone, '.git/modules')):
        raise Keep('another repository lies in it: a submodule')
    if linked_alive(clone):
        raise Keep('other work folders belong to it')
    last, size = newest(clone)
    if last > limit:
        raise Keep('changed in the last %g days' % a.min_days)
    if under(clone, open_files()):
        raise Keep('a program uses it')
    return size


def judge(a, root, clone, lent, pulls, owned, limit):
    if os.path.realpath(os.path.join(clone, '.git/objects')) in lent:
        raise Keep('another clone borrows its history')
    size = doubt(a, root, clone, pulls, owned, limit)
    have = commits_of(clone)
    shas = missing_in(a.main, have)
    if shas and git(clone, 'rev-parse', '--is-shallow-repository').strip() != 'false':
        raise Keep('its history is cut off, so its commits cannot be kept')
    names = git(clone, 'log', '-m', '--name-only', '--no-renames', '--format=', '-z', '--stdin', text=lines(shas | {'^' + s for s in have - shas})) if shas else ''
    if any(KEY_FILE.search(os.path.basename(n.strip('\n'))) for n in names.split('\0')):
        raise Keep('a file with a secret-looking name lies in its commits')
    return size, shas, own_files(clone)


def remove(a, root, clone, seen, limit):
    size, shas, files = seen
    day, rel = time.strftime('%Y-%m-%d'), os.path.relpath(clone, root)
    to = os.path.join(root, KEPT, day, rel)
    if any(os.path.realpath(p) != p for p in (to, os.path.join(root, KEPT, 'list.tsv'))):
        raise Keep('a link lies in %s' % KEPT)
    if os.path.lexists(to):
        raise Keep('there is already a folder %s' % to)
    if shas:
        git(a.main, 'fetch', '-q', '--no-tags', '--no-prune', '--no-write-fetch-head', '--stdin', clone, text=''.join('%s:%s%s\n' % (s, BACKUP, s) for s in sorted(shas)))
    if missing_in(a.main, shas):
        raise Keep('its commits could not be kept')
    os.makedirs(os.path.join(root, KEPT), mode=0o700, exist_ok=True)
    for path in files:
        os.makedirs(os.path.dirname(os.path.join(to, path)), exist_ok=True)
        shutil.copy2(os.path.join(clone, path), os.path.join(to, path), follow_symlinks=False)
    gone = [row[3:] for row in git(clone, 'status', '--porcelain', '-z', '--no-renames', '--untracked-files=no').split('\0') if 'D' in row[:2]]
    if missing_in(a.main, commits_of(clone)) or own_files(clone) != files or not all(same(os.path.join(clone, f), os.path.join(to, f)) for f in files):
        raise Keep('it changed during the clean-up')
    pulls = open_pulls(a.main)
    doubt(a, root, clone, pulls, owned_folders(), limit)
    with open(os.path.join(root, KEPT, 'list.tsv'), 'a', errors='surrogateescape') as o:
        for what in ['commit ' + s for s in sorted(shas)] + ['file ' + f for f in files] + ['note: deleted there ' + f for f in gone]:
            o.write('%s\t%s\tkept %s\n' % (day, rel, what.replace('\n', '?')))
        o.flush()
        aside = clone + '.going'
        if os.path.lexists(aside):
            raise Keep('%s is in the way' % aside)
        objects = os.path.realpath(os.path.join(clone, '.git/objects'))
        try:
            os.rename(clone, aside)
            near = [os.path.join(root, n) for n in os.listdir(root)] + (sum(find_clones(os.path.join(root, rel.split('/')[0])), []) if '/' in rel else [])
            if objects in lenders(near):
                raise Keep('another clone borrows its history')
            if newest(aside)[0] > limit or under(aside, open_files()):
                raise Keep('it changed during the clean-up')
        except BaseException:
            if not os.path.lexists(clone):
                os.rename(aside, clone)
            raise
        shutil.rmtree(aside)
        o.write('%s\t%s\tremoved, %d MB\n' % (day, rel, size / 1e6))


def clean(a):
    start = time.time()
    owned = owned_folders()
    found, others = [], [a.main]
    for root in a.roots:
        clones, linked = find_clones(root)
        found += [(root, c) for c in sorted(clones)]
        others += linked
    lent = lenders([c for _, c in found] + others)
    roots = set(git(a.main, 'rev-list', '--max-parents=0', '--all').split())
    pulls = open_pulls(a.main)
    limit = start - a.min_days * 86400
    gone = kept = failed = freed = 0
    for root, clone in found:
        if a.time_budget and time.time() - start > a.time_budget:
            print('STOP copies: the time is used up; the rest waits for the next run')
            break
        try:
            if not ours(a.main, roots, clone):
                continue
            seen = judge(a, root, clone, lent, pulls, owned, limit)
            if a.apply:
                remove(a, root, clone, seen, limit)
        except (Keep, OSError) as e:
            broken = a.apply and not os.path.lexists(clone)
            print('%s %s: %s' % ('FAILED' if broken else 'KEEP', clone, e), flush=True)
            failed, kept = failed + broken, kept + (not broken)
            continue
        size, shas, files = seen
        print('%s %s (%.0f MB; to keep: %d commits, %d files)' % ('REMOVED' if a.apply else 'WOULD REMOVE', clone, size / 1e6, len(shas), len(files)), flush=True)
        gone, freed = gone + 1, freed + size
    print('copies: %d %s, %d stay, %d failed, %.1f GB' % (gone, 'removed' if a.apply else 'would go', kept, failed, freed / 1e9))
    return 1 if failed else 0


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--main', required=True)
    p.add_argument('--apply', action='store_true')
    p.add_argument('--min-days', type=float, default=2)
    p.add_argument('--time-budget', type=float, default=0)
    p.add_argument('roots', nargs='+')
    a = p.parse_args()
    for s in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(s, lambda n, _: sys.exit(128 + n))
    a.main = os.path.realpath(a.main)
    a.roots = sorted({os.path.realpath(r) for r in a.roots})
    home = os.path.realpath(os.path.expanduser('~'))
    try:
        for root in a.roots:
            if not os.path.isdir(root) or not SCRATCH.search(root[len(home):] if under(home, [root]) else root) or any((p + '/').startswith(root.rstrip('/') + '/') for p in (os.path.expanduser('~'), a.main)):
                raise Keep('%s is no scratch folder' % root)
        return clean(a)
    except (Keep, OSError, ValueError) as e:
        print('ERR copies: %s' % e, file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
