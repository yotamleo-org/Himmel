"""Readers of a ticket's ask already delivered on main: under another key, or by a commit that cites another key.

next-dispatchable.sh and gen-briefs.py both import this module, so the listing and the generator read one answer.
It makes no network call; every git call is bounded at 60 s. An unreadable input is never evidence of delivery:
changed_elsewhere answers None (unknown), and squash_commit and cited_commit raise OSError for the caller to note.

- comment_delivery(body, own_keys, done_of): the newest mirror comment saying the ticket folds into, or was
  delivered or superseded by, another key that done_of calls Done -> (key, stamp, phrase), else None. A not, never,
  no longer, if, unless or whether earlier in the phrase's sentence skips it, as does an if, unless, whether or
  once later in it; a sentence ends at . ; ! ? or a blank line, never at a soft line wrap. A phrase whose sentence is
  a question is no fold, and a newer not, never or no longer phrase for the same key retracts an older fold. Only
  lines under the exact `## Comments` heading are read, up to a `## ` heading that comes before the first comment block.
- squash_commit(git_dir, ref, pr): the one commit on ref's first-parent line whose subject ends `(#<pr>)`, else None.
- cited_commit(git_dir, ref, key): the newest commit on ref whose subject holds `[<key>]`, else None.
- done_line(body, key): the body has a `## Ticket coverage` item naming key that ends `: done` and is no deferral or
  owed line; when its last `;` clause names another ticket and not key, the `: done` is that ticket's, not key's.
- changed_elsewhere(git_dir, ref, pr, paths, key): for every path, the newest commit after PR <pr>'s squash that
  changed it, does not cite [<key>] in its subject, marks key done and was never reverted -> [(path, sha, subject, pr_number)];
  [] when any path has none; None when unknown (no or over 8 paths, no single squash commit, git failed).
"""
import os
import re
import subprocess

from pr_remainder import COVERAGE_HEAD_RE, DEFERRED_RE, HEADING_RE, LIST_RE, OWED_ANY_RE

FOLD_RE = re.compile(r'\b(?:(?:folds?|folded)\s+into|(?:delivered|superseded)\s+by)\s+\[?([A-Z][A-Z0-9]*-\d+)\]?', re.I)
NEG_RE = re.compile(r'\b(?:not|never|no\s+longer|if|unless|whether)\b(?:(?!\n[ \t]*\n)[^.;!?])*$', re.I)
RETRACT_RE = re.compile(r'\b(?:not|never|no\s+longer)\b(?:(?!\n[ \t]*\n)[^.;!?])*$', re.I)
COND_BEFORE_RE = re.compile(r'\b(?:if|unless|whether)\b(?:(?!\n[ \t]*\n)[^.;!?])*$', re.I)
REVERT_LINE_RE = re.compile(r'^This reverts commit ([0-9a-f]{40})(?:\.|, reversing)?$', re.M)
QUESTION_AFTER_RE = re.compile(r'^(?:(?!\n[ \t]*\n)[^.;!?])*\?')
COMMENTS_HEAD_RE = re.compile(r'^## Comments[ \t]*$', re.M)
PEER_HEAD_RE = re.compile(r'^## ', re.M)
KEY_RE = re.compile(r'(?<![A-Z0-9-])[A-Z][A-Z0-9]*-\d+(?!\d)')
COND_AFTER_RE = re.compile(r'^(?:(?!\n[ \t]*\n)[^.;!?])*?\b(?:if|unless|whether|once)\b', re.I)
MAX_PATHS = 8
GIT_TIMEOUT = 60
DONE_END_RE = re.compile(r':[ \t]*done[^A-Za-z0-9]*$')


def comment_delivery(body, own_keys, done_of):
    head = COMMENTS_HEAD_RE.search(body)
    if head is None:
        return None
    section = body[head.end():]
    peer, first_block = PEER_HEAD_RE.search(section), re.search(r'^### ', section, re.M)
    if peer and (first_block is None or peer.start() < first_block.start()):
        section = section[:peer.start()]
    own = {k.upper() for k in own_keys}
    found = None
    for block in re.split(r'^### ', section, flags=re.M)[1:]:
        heading, _, text = block.partition('\n')
        stamp = heading.partition(' — ')[2].strip()
        for m in FOLD_RE.finditer(text):
            key = m.group(1).upper()
            before, after = text[:m.start()], text[m.end():]
            if key in own or QUESTION_AFTER_RE.search(after):
                continue
            if RETRACT_RE.search(before):
                if found and found[0] == key and not (COND_BEFORE_RE.search(before) or COND_AFTER_RE.search(after)):
                    found = None
                continue
            if NEG_RE.search(before) or COND_AFTER_RE.search(after) or not done_of(key):
                continue
            found = (key, stamp, m.group(0))
    return found


def _git(git_dir, *args):
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    try:
        r = subprocess.run(['git', '-C', git_dir, *args], capture_output=True, text=True, errors='replace',
                           timeout=GIT_TIMEOUT, check=True, env=env)
    except (subprocess.SubprocessError, OSError) as e:
        raise OSError('git %s failed in %s: %s' % (args[0], git_dir, e)) from e
    return r.stdout


def squash_commit(git_dir, ref, pr):
    tail = '(#%s)' % pr
    out = _git(git_dir, 'log', ref, '--first-parent', '--format=%H%x09%s', '-F', '--grep', tail)
    shas = [sha for sha, _, subject in (line.partition('\t') for line in out.splitlines()) if subject.endswith(tail)]
    return shas[0] if len(shas) == 1 else None


def cited_commit(git_dir, ref, key):
    out = _git(git_dir, 'log', ref, '-F', '--grep=[%s]' % key, '--format=%H%x09%s')
    for sha, _, subject in (line.partition('\t') for line in out.splitlines()):
        if '[%s]' % key in subject:
            return sha
    return None


def _coverage_items(body):
    items, current, inside = [], None, False
    for line in (raw.strip() for raw in body.splitlines()):
        heading = HEADING_RE.match(line)
        if heading:
            current = None
            if COVERAGE_HEAD_RE.match(line):
                inside = True
            elif len(heading.group(1)) <= 2:
                inside = False
        elif not inside:
            continue
        elif LIST_RE.match(line):
            current = [line]
            items.append(current)
        elif current and line:
            current.append(line)
        else:
            current = None
    return [' '.join(parts) for parts in items]


def done_line(body, key):
    token = re.compile(r'(?<![A-Z0-9-])' + re.escape(key) + r'(?!\d)')
    def counts(item):
        last = item.rsplit(';', 1)[-1]
        return (token.search(item) and DONE_END_RE.search(item) and not DEFERRED_RE.search(item) and not OWED_ANY_RE.search(item)
                and (token.search(last) or not KEY_RE.search(last)))
    return any(counts(item) for item in _coverage_items(body))


def changed_elsewhere(git_dir, ref, pr, paths, key):
    if not paths or len(paths) > MAX_PATHS:
        return None
    try:
        squash = squash_commit(git_dir, ref, pr)
        if squash is None:
            return None
        out = _git(git_dir, 'log', '%s..%s' % (squash, ref), '--first-parent', '-F', '--grep=This reverts commit', '--format=%H%x1f%B%x1e')
        reverters = {}
        for record in out.split('\x1e'):
            sha, _, message = record.strip('\n').partition('\x1f')
            target = REVERT_LINE_RE.search(message)
            if sha and target:
                reverters.setdefault(target.group(1), []).append(sha)

        def undone(sha):
            return any(not undone(r) for r in reverters.get(sha, ()))
        reverted = {target for target in reverters if undone(target)}
        found = []
        for path in paths:
            out = _git(git_dir, 'log', '%s..%s' % (squash, ref), '-F', '--grep=%s' % key,
                       '--format=%H%x1f%s%x1f%B%x1e', '--', path)
            records = (record.strip('\n').split('\x1f', 2) for record in out.split('\x1e'))
            hit = next(((sha, subject) for sha, subject, message in (r for r in records if len(r) == 3)
                        if sha not in reverted and '[%s]' % key not in subject and done_line(message, key)), None)
            if hit is None:
                return []
            number = re.search(r'\(#(\d+)\)$', hit[1])
            found.append((path, hit[0], hit[1], number.group(1) if number else ''))
        return found
    except OSError:
        return None
