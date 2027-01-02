"""Says in one go which worktrees a fleet prune keeps without a closer look.

usage: worktree-lookahead.py <primary worktree> <owner/repo> <main ref or empty> <orphan secs> <superseded secs> <merged idle hours or empty> <scratch root or empty> <T3 worktree folder>...
stdin: the pull request rows (repo, branch, state, head), a line with a single dot, then per worktree: number, path, branch, head, locked (tab separated).
stdout: number, why it stays (outside, fresh, quiet, unpushed, t3), state of its pull request. A worktree without a line needs the closer look.
"""
import os
import subprocess
import sys
import time

DAY = 86400
primary, repo, main_ref, orphan_secs, superseded_secs, merged_hours, scratch, *t3_folders = sys.argv[1:]
orphan_secs, superseded_secs = int(orphan_secs), int(superseded_secs)
merged_secs = int(merged_hours) * 3600 if merged_hours else None
now = int(time.time())


def git(*args):
    return subprocess.run(['git', '-C', primary, *args], stdout=subprocess.PIPE, text=True, check=True).stdout.splitlines()


def refs(under_name):
    rows = (line.split(' ', 1) for line in git('for-each-ref', '--format=%(objectname) %(refname)', under_name))
    return {name[len(under_name):]: sha for sha, name in rows}


def t3_roots():
    roots = []
    for top in t3_folders:
        if os.path.isdir(top):
            roots += [os.path.realpath(top)] + [os.path.realpath(e.path) for e in os.scandir(top) if e.is_symlink()]
    return roots


def under(path, root):
    return path == root or path.startswith(root.rstrip('/') + '/')


def last_entry(log):
    with open(log, 'rb') as f:
        f.seek(max(0, os.path.getsize(log) - 65536))
        rows = f.read().splitlines()
    words = rows[-1].split(b'\t')[0].split() if rows else []
    return int(words[-2]) if len(words) > 1 and words[-2].isdigit() else None


def changed(path):
    try:
        return int(os.stat(path).st_mtime)
    except FileNotFoundError:
        return 0


def ages(wt):
    """Seconds since any git activity, and since its HEAD moved."""
    with open(os.path.join(wt, '.git')) as f:
        folder = os.path.join(wt, f.read().split('gitdir: ', 1)[1].rstrip('\n'))
    head, log = changed(folder + '/HEAD'), changed(folder + '/logs/HEAD')
    entry = last_entry(folder + '/logs/HEAD') if log else None
    newest = max(changed(wt), changed(folder + '/index'), head, log if entry is None else min(log, entry))
    return now - newest, now - max(head, log)


def verdict(path, branch, head, state, exact):
    real = os.path.realpath(path)
    if exact:
        return 'fresh' if merged_secs is not None and ages(path)[0] < merged_secs else None
    saved = head in on_main or (branch and pushed.get(branch) == head)
    if '/.t3/worktrees/' in path or any(under(real, r) for r in roots):
        return 't3' if branch and (state == 'open' or not saved or ages(path)[0] < orphan_secs) else None
    if path.startswith(primary + '/.claude/worktrees/'):
        if not branch:
            return None
        if state != 'open' and not saved:
            return 'unpushed'
        idle, head_age = ages(path)
        return 'quiet' if state == 'open' or (idle < orphan_secs and head_age < superseded_secs) else None
    if merged_secs is not None and scratch and under(real, scratch) and saved and ages(path)[0] >= max(DAY, merged_secs):
        return None
    return 'outside'


rows = iter(sys.stdin.read().split('\n'))
pulls = {}
for row in rows:
    if row == '.':
        break
    cells = row.split('\t')
    if len(cells) == 4 and cells[0].lower() == repo.lower():
        pulls.setdefault(cells[1], []).append(cells[2:])
tips, pushed = refs('refs/heads/'), refs('refs/remotes/origin/')
on_main = set(git('rev-list', main_ref)) if main_ref else set()
roots = t3_roots()
for row in rows:
    cells = row.split('\t')
    if len(cells) != 5:
        continue
    number, path, branch, head, locked = cells
    if locked == '1' or path == primary or not head or (branch and tips.get(branch) != head):
        continue
    of = pulls.get(branch, []) if branch else []
    states = {s for s, _ in of}
    state = next((s for s in ('open', 'merged', 'closed') if s in states), 'none')
    exact = state == 'merged' and ['merged', head] in of
    try:
        why = verdict(path, branch, head, state, exact)
    except (OSError, IndexError, ValueError):
        continue
    if why:
        print('%s\t%s\t%s' % (number, why, state))
