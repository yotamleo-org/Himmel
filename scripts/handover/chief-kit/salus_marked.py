#!/usr/bin/env python3
# salus_marked.py: is a directory salus-marked (PHI), is it an adopted repo, or is it inside a primary checkout? One classifier for gen-briefs.py (import) and brief-lint.sh (CLI).
# Marked = a .salus or .salus-profile marker on the directory or an ancestor, or the directory inside (or holding) a phi-roots / egress-denylist
# entry: the check scripts/claude-codex runs (its own lists and claude-glm's), and the salus cell of scripts/guardrails/egress-matrix.json. The same
# test runs on the directory and on the primary checkout of its repo (a linked worktree can sit outside a marked primary). Anything that cannot be
# read or run fails closed (marked): a list that exists but is unreadable, a git that fails on a directory holding .git, any exception.
# CLI: python3 salus_marked.py salus <dir> [<dir> ...] | adapter <dir> | primary <dir>   exit 0 = yes (salus: any dir marked), 10 = no;
# any other code is a crash and the caller refuses. primary prints the checkout root on stdout when the answer is yes.
# CLI: python3 salus_marked.py lists   prints every list file _lists() reads, one absolute path per line, exit 0.
# git-env-ok: _primary drops every GIT_* name from the environment it hands git
import os
import pathlib
import stat
import subprocess
import sys

YES, NO = 0, 10


def _lists():
    home = os.path.expanduser('~')
    glm = os.environ.get('CLAUDE_GLM_CONFIG_DIR') or os.path.join(home, '.config', 'claude-glm')
    codex = os.path.join(home, '.config', 'claude-codex')
    return ((codex, 'phi-roots'), (codex, 'egress-denylist'), (glm, 'phi-roots'), (glm, 'egress-denylist'))


def _present_unless_enoent(path):
    try:
        os.lstat(path)
    except OSError as err:
        return not isinstance(err, FileNotFoundError)
    return True


def _dir_provable(d):
    """False when a list in d cannot be proven absent. A local copy: this file is
    run from trees that hold no scripts/guardrails."""
    while not _present_unless_enoent(d):
        up = os.path.dirname(d) or '.'
        if up == d:
            return True
        d = up
    try:
        return stat.S_ISDIR(os.stat(d).st_mode) and os.access(d, os.X_OK)
    except OSError:
        return False


def _chain(d):
    return [d] + [str(p) for p in pathlib.Path(d).parents]


def _dir_marked(d):
    for top in _chain(d):
        if os.path.lexists(os.path.join(top, '.salus')) or os.path.lexists(os.path.join(top, '.salus-profile')):
            return True
    for cfg, name in _lists():
        f = os.path.join(cfg, name)
        if not _dir_provable(cfg):
            return True
        if not _present_unless_enoent(f):
            continue
        try:
            with open(f, encoding='utf-8') as fh:
                lines = fh.read().splitlines()
        except Exception:
            return True
        for root in lines:
            root = root.strip()
            if not root or root.startswith('#'):
                continue
            root = os.path.expanduser(root)
            if not os.path.isabs(root):
                continue
            root = os.path.realpath(root).rstrip('/')
            if root and ((d + '/').startswith(root + '/') or (root + '/').startswith(d + '/')):
                return True
    return False


def _holds_git(d):
    return any(os.path.lexists(os.path.join(top, '.git')) for top in _chain(d))


def _primary(d):
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    e = d
    while not os.path.isdir(e) and os.path.dirname(e) != e:
        e = os.path.dirname(e)
    try:
        r = subprocess.run(['git', '-C', e, 'rev-parse', '--path-format=absolute', '--git-common-dir'],
                           capture_output=True, text=True, env=env, timeout=20)
        common = r.stdout.strip() if r.returncode == 0 else ''
    except Exception:
        common = ''
    if common:
        return os.path.realpath(os.path.join(common, '..'))
    if _holds_git(d):
        raise RuntimeError('git failed in a directory that holds .git')
    return None


def _salus_marked(path):
    d = os.path.realpath(path)
    if _dir_marked(os.path.abspath(path)) or _dir_marked(d):
        return True
    primary = _primary(d)
    return primary is not None and primary != d and _dir_marked(primary)


def salus_marked(path):
    try:
        return _salus_marked(path)
    except Exception:
        return True


def is_adapter(repo):
    return os.path.exists(os.path.join(repo, '.git')) and not os.path.exists(os.path.join(repo, 'scripts', 'handover', 'chief-kit', 'headed-arm-worker.sh'))


def primary_root(path):
    d = os.path.realpath(path)
    if not os.path.isdir(d):
        return None
    for top in _chain(d):
        try:
            st = os.stat(os.path.join(top, '.git'))
        except (FileNotFoundError, NotADirectoryError):
            continue
        if not stat.S_ISDIR(st.st_mode):
            return None
        if os.path.isfile(os.path.join(top, '.single-writer')):
            return None
        return top
    return None


if __name__ == '__main__':
    mode = sys.argv[1] if len(sys.argv) > 1 else ''
    if mode == 'lists' and len(sys.argv) == 2:
        for cfg, name in _lists():
            print(os.path.join(cfg, name))
        sys.exit(0)
    if mode == 'salus' and len(sys.argv) >= 3:
        sys.exit(YES if any(salus_marked(d) for d in sys.argv[2:]) else NO)
    if len(sys.argv) != 3 or mode not in ('adapter', 'primary'):
        sys.exit(2)
    if sys.argv[1] == 'primary':
        root = primary_root(sys.argv[2])
        if root is not None:
            print(root)
        sys.exit(YES if root is not None else NO)
    sys.exit(YES if is_adapter(sys.argv[2]) else NO)
