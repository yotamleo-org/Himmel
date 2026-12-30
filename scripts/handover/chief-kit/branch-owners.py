#!/usr/bin/env python3
"""branch-owners.py collect --repo <path> [--background]
branch-owners.py report  --repo <path> [--names <file>]

Which local branches (and worktrees) hold work the trunk lacks, and who owns them.

collect asks git, GitHub and Jira (minutes) and writes one result per repository,
${HIMMEL_STATE_DIR:-~/.himmel/state}/branch-list/<id>.json, with its caches beside it. One run at a
time holds <id>.lock. A run that could not read a source keeps the last complete list and records the
source. --background starts such a run and returns, but only when the list is over 24 hours old and
the last try over an hour. Nothing in the repository is fetched, deleted or changed.

report prints the section for the next chief (seconds) and writes every name to --names. It reads that
result and, in the handover root:
  branch-owners.tsv           branch<TAB>owner[<TAB>date]   good at any commit, the last line counts
  branch-teams.tsv            owner<TAB>thread id           an owner runs while one of these threads
                                                            is in the T3 thread list and not settled
  branch-owners-proposed.tsv  branch<TAB>owner
It also reads the state database's branch rows: a branch whose row names a running thread is owned without a line
in the two files above. A row changes nothing else, and with the database off, empty or unreadable nothing at all.
With no list, or one over 26 hours old, it starts a collect in the background.
Names file: status, ticket, branch, head, age in days, owner, uncommitted (yes|no|unread). Status is
OWNED, PROPOSED, NO-OWNER, UNCHECKED (it has an owner, the threads were never read) or CLOSED (ticket).

A pull request counts as taken back when a trunk commit reverts it by its commit or its number: any on a line
that begins with "Reverts" or "This reverts", or anywhere in a commit titled "revert: ..." or "revert(...): ...".
Exit: 0 ok or another run holds the lock; 3 collect could not read a source; else a failure.
"""
import argparse, collections, hashlib, json, os, re, shlex, socket, subprocess as sp, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
LIB = os.path.join(HERE, '..', '..', 'lib')
HOUR = 3600
SHOWN = 40
for name in ('GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE', 'GIT_OBJECT_DIRECTORY',
             'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_PREFIX', 'GIT_IMPLICIT_WORK_TREE', 'GIT_GRAFT_FILE',
             'GIT_REPLACE_REF_BASE', 'GIT_SHALLOW_FILE', 'GIT_CONFIG', 'GIT_CONFIG_PARAMETERS', 'GIT_CONFIG_COUNT'):
    os.environ.pop(name, None)


class Unread(Exception):
    pass


def run(cmd, cwd, limit=120, stdin=None, env=None):
    try:
        r = sp.run(cmd, cwd=cwd, input=stdin, env=env, capture_output=True, text=True, errors='replace', timeout=limit)
    except (OSError, sp.TimeoutExpired) as e:
        raise Unread(str(e)[:200])
    if r.returncode:
        raise Unread((r.stderr.strip() or f'exit {r.returncode}')[:200])
    return r.stdout


def git(cwd, *args, **kw):
    return run(['git', '--no-optional-locks', *args], cwd, **kw)


def succeeds(cwd, *args):
    try:
        git(cwd, *args)
        return True
    except Unread:
        return False


def is_ancestor(repo, head, of):
    return succeeds(repo, 'merge-base', '--is-ancestor', head, of)


def trunk_ref(repo):
    try:
        named = git(repo, 'symbolic-ref', '-q', 'refs/remotes/origin/HEAD').strip()[len('refs/remotes/'):]
    except Unread:
        named = ''
    return next((n for n in (named, 'origin/main', 'origin/master')
                 if n and succeeds(repo, 'rev-parse', '--verify', '-q', n + '^{commit}')), None)


def has_git_entry(path):
    while not os.path.lexists(os.path.join(path, '.git')):
        if path == os.path.dirname(path):
            return False
        path = os.path.dirname(path)
    return True


def common_dir(repo):
    try:
        return os.path.realpath(git(repo, 'rev-parse', '--path-format=absolute', '--git-common-dir').strip())
    except Unread:
        return os.path.realpath(os.path.join(repo, '.git'))


def result_base(repo):
    state = os.environ.get('HIMMEL_STATE_DIR') or os.path.expanduser('~/.himmel/state')
    return os.path.join(state, 'branch-list', hashlib.sha256(common_dir(repo).encode()).hexdigest()[:12])


def load(path):
    try:
        with open(path) as f:
            value = json.load(f)
        return value if isinstance(value, dict) else {}
    except (OSError, ValueError):
        return {}


def load_result(base):
    result = load(base + '.json')
    rows = result.get('rows') or []
    sound = isinstance(result.get('at', 0), int) and isinstance(rows, list) and all(isinstance(r, list) and len(r) == 6 for r in rows)
    return result if sound else {}


def write(path, text):
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(f'{path}.{os.getpid()}', 'w') as f:
            f.write(text)
        os.replace(f'{path}.{os.getpid()}', path)
        return True
    except OSError as e:
        print(f'branch-owners: not written: {e}', file=sys.stderr)
        return False


def save(path, value):
    return write(path, json.dumps(value))


def settings():
    """(Jira project key, handover root) as the primary checkout of this script has them; '' for none"""
    primary = os.path.dirname(common_dir(HERE))
    out = run(['bash', '-c', '. "$1/load-dotenv.sh" && . "$1/handover-path.sh" && cd "$2" &&'
               ' load_dotenv --root "$2" JIRA_PROJECT_KEY HANDOVER_DIR && printf "%s\\n" "${JIRA_PROJECT_KEY:-}"'
               ' && { handover_root || echo; }', '_', LIB, primary], primary).split('\n')
    return out[0], out[1]


def command(name, default):
    return shlex.split(os.environ.get(name) or default)


def gh(repo, *args):
    return run(command('BRANCH_OWNERS_GH', 'bash ' + shlex.quote(os.path.join(LIB, 'gh-read.sh'))) + list(args), repo)


def open_prs(repo):
    """{branch: [head]} of this repository's open pull requests"""
    opened = collections.defaultdict(list)
    try:
        prs = json.loads(gh(repo, 'pr', 'list', '--state', 'open', '--limit', '1000', '--json', 'headRefName,headRefOid,isCrossRepository'))
        for p in prs:
            if not p['isCrossRepository']:
                opened[p['headRefName']].append(p['headRefOid'])
    except (ValueError, KeyError, TypeError):
        raise Unread('the open PR list could not be parsed')
    if len(prs) >= 1000:
        raise Unread('there are more than 1000 open PRs')
    return opened


def commit_prs(repo, trunk, heads, cache, undone):
    """(heads inside a PR merged into the trunk and not taken back, heads inside an open PR of this repository)"""
    old = load(cache)
    known = old.get('shipped', {}) if old.get('trunk') == trunk else {}

    def shipped():
        return {h for h, merges in known.items() if not all(undone(*m) for m in merges)}

    def revoked():
        return {h for h, merges in known.items() if merges and all(undone(*m) for m in merges)}

    todo, held = sorted(set(heads) - shipped()), set()
    for chunk in (todo[i:i + 50] for i in range(0, len(todo), 50)):
        asked = ' '.join(f'c{i}: object(oid: "{h}") {{ ... on Commit {{ associatedPullRequests(first: 20) {{ nodes'
                         ' { number merged state isCrossRepository baseRefName mergeCommit { oid } } } } }' for i, h in enumerate(chunk))
        out = gh(repo, 'api', 'graphql', '-F', 'owner={owner}', '-F', 'name={repo}', '-f',
                 'query=query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) { ' + asked + ' } }')
        try:
            found = json.loads(out)['data']['repository']
            for i, head in enumerate(chunk):
                prs = ((found[f'c{i}'] or {}).get('associatedPullRequests') or {}).get('nodes', [])
                merges = [[(p['mergeCommit'] or {}).get('oid', ''), p['number']] for p in prs if p['merged'] and p['baseRefName'] == trunk]
                if merges:
                    known[head] = merges
                if any(p['state'] == 'OPEN' and not p['isCrossRepository'] for p in prs):
                    held.add(head)
        except (ValueError, KeyError, TypeError, AttributeError):
            raise Unread('the commit PR list could not be parsed')
        save(cache, {'trunk': trunk, 'shipped': known})
    return shipped(), held, revoked()


def origin_nwo(repo):
    try:
        url = git(repo, 'remote', 'get-url', 'origin').strip()
    except Unread:
        return ''
    m = re.search(r'(?:://[^/]+/|@[^:]+:)([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?/?$', url)
    return m.group(1).lower() if m else ''


def reverts(repo, main):
    """(a test for merge commit and PR number: is it reverted on the trunk, and the revert not itself reverted?,
    the branch heads whose merge commit or PR number is, the reverted PR numbers)"""
    nwo = origin_nwo(repo)
    pref = rf'(?i:{re.escape(nwo)})?' if nwo else ''
    name = nwo.split('/')[-1]

    def refs_in(s):
        out = set(re.findall(r'\b[0-9a-f]{7,40}\b', s))
        for m in re.finditer(r'(?:([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+))?#(\d+)\b', s):
            prefix, num = m.group(1), m.group(2)
            if not prefix or not nwo or prefix.split('/')[1].lower() == name:
                out.add('#' + num)
        return out

    back = {}
    for entry in git(repo, 'log', '-i', '--grep=revert', '--format=%H%x00%B%x01', main).split('\x01'):
        sha, _, text = entry.lstrip('\n').partition('\0')
        title = text.split('\n')[0]
        own = re.findall(r'\(#(\d+)\)$', title) or re.findall(r'^Merge pull request #(\d+)\b', title)
        sure = {*re.findall(r'(?m)^This reverts commit ([0-9a-f]{40})', text),
                *('#' + n for n in re.findall(rf'(?m)^Reverts {pref}#(\d+)\b', text))} \
            or {'#' + n for n in re.findall(r'^Revert ".*\(#(\d+)\)"', title)}
        said = text if re.match(r'(?i)revert(\(.*?\))?!?:', title) else '\n'.join(re.findall(r'(?m)^(?:This reverts|Reverts)\b.*', text))
        named = sure | (refs_in(said) - {'#' + n for n in own})
        if named:
            back[sha] = own, sure, named

    def void(sha, seen):
        """a wrong yes would hide a branch, so only the exact forms take a revert back"""
        own = back[sha][0]
        return any((sha in sure or own and '#' + own[0] in sure) and not void(other, (*seen, other))
                   for other, (_, sure, _) in back.items() if other not in seen)

    def undone(oid, pr):
        return any((f'#{pr}' in named or any(oid.startswith(w) for w in named)) and not void(sha, (sha,))
                   for sha, (_, _, named) in back.items())

    heads = set()
    for oid in {w for _, _, named in back.values() for w in named if w[0] != '#'}:
        if undone(oid, ''):
            for spec in (oid + '^{commit}', oid + '^2'):
                try:
                    heads.add(git(repo, 'rev-parse', '-q', '--verify', spec).strip())
                except Unread:
                    pass
    nums = {w[1:] for _, _, named in back.values() for w in named if w[0] == '#' and undone('', w[1:])}
    if nums:
        pat = '|'.join(sorted(nums))
        for entry in git(repo, 'log', '-E', rf'--grep=Merge pull request #({pat})|\(#({pat})\)$',
                         '--format=%H%x00%P%x00%s%x01', main).split('\x01'):
            parts = entry.lstrip('\n').split('\0')
            if len(parts) == 3 and parts[0] and parts[0] not in back:
                if re.search(rf'(?:^Merge pull request #({pat})\b|\(#({pat})\)$)', parts[2]):
                    heads.add(parts[0])
                    parents = parts[1].split()
                    if len(parents) >= 2:
                        heads.add(parents[1])
    return undone, heads, nums


def open_keys(primary, project):
    cmd = command('BRANCH_OWNERS_JIRA', 'node scripts/jira/dist/index.js')

    def ask(limit, jql):
        out = run(cmd + ['list', '--limit', str(limit), '--jql', jql], primary)
        return {line.split('\t')[0] for line in out.splitlines() if line.startswith(project + '-')}

    keys = ask(100000, f'project = {project} AND statusCategory != Done')
    if not keys and not ask(1, f'project = {project}'):
        raise Unread('Jira returned no ticket at all')
    return keys


def worktrees(repo):
    found = []
    for block in git(repo, 'worktree', 'list', '--porcelain').split('\n\n'):
        f = dict((line.split(' ', 1) + [''])[:2] for line in block.splitlines())
        if 'worktree' in f and 'bare' not in f and set(f.get('HEAD', '0')) != {'0'}:
            found.append((f['worktree'], f.get('branch', '')[len('refs/heads/'):], f['HEAD']))
    return found


def uncommitted(path):
    try:
        return 'yes' if git(path, 'status', '--porcelain', '--untracked-files=normal', limit=90).strip() else 'no'
    except Unread:
        return 'unread'


def merge_one(repo, main, head, env):
    try:
        return git(repo, 'merge-tree', '--write-tree', '--no-messages', main, head, env=env).split('\n')[0]
    except Unread:
        return ''


def merge_batch(repo, main, heads, env):
    try:
        out = git(repo, 'merge-tree', '--stdin', '--no-messages', limit=600, env=env,
                  stdin=''.join(f'{main} {h}\n' for h in heads)).split('\0')
        trees, i = [], 0
        for _ in heads:
            trees.append(out[i + 1] if out[i] == '1' else '')
            i = out.index('', i + 2) + 1
        return trees
    except (Unread, ValueError, IndexError):
        return [merge_one(repo, main, h, env) for h in heads]


def landed(repo, main, heads, cache):
    old = load(cache)
    if old.get('main') != main:
        old = {}
    done, missed = set(old.get('landed', [])), set(old.get('missed', []))
    todo = sorted(set(heads) - done - missed)
    if todo:
        tree = git(repo, 'rev-parse', main + '^{tree}').strip()
        chunks = [todo[i::8] for i in range(8) if todo[i::8]]
        with tempfile.TemporaryDirectory(prefix='branch-owners-') as scratch, ThreadPoolExecutor(8) as pool:
            env = dict(os.environ, GIT_OBJECT_DIRECTORY=scratch,
                       GIT_ALTERNATE_OBJECT_DIRECTORIES=os.path.join(common_dir(repo), 'objects'))
            for chunk, trees in zip(chunks, pool.map(lambda c: merge_batch(repo, main, c, env), chunks)):
                for head, got in zip(chunk, trees):
                    (done if got == tree else missed).add(head)
        save(cache, {'main': main, 'landed': sorted(done), 'missed': sorted(missed)})
    return done


def survey(repo, base, unread):
    """(rows, notes); a row is ticket, branch, head, commit time, uncommitted, ticket closed"""
    refs = [line.split('\t', 3) for line in git(
        repo, 'for-each-ref', 'refs/heads',
        '--format=%(refname:lstrip=2)%09%(objectname)%09%(committerdate:unix)%09%(contents:subject)').split('\n') if line.count('\t') > 2]
    trees = worktrees(repo)
    if not refs and not trees:
        return [], []
    main_name = trunk_ref(repo)
    if not main_name:
        alone = len(refs) <= 1 and not git(repo, 'for-each-ref', 'refs/remotes').strip()
        if alone or {r[0] for r in refs} <= {'main', 'master'}:
            return [], ['origin has no trunk here: no branch was compared']
        raise Unread('no trunk: origin/HEAD, origin/main and origin/master are all missing'
                     ' (git remote set-head origin -a)')
    trunk = main_name[len('origin/'):]
    main = git(repo, 'rev-parse', main_name).strip()
    contained = set(git(repo, 'for-each-ref', 'refs/heads', '--merged', main, '--format=%(objectname)').split())
    project = settings()[0]
    notes = [] if project else ['JIRA_PROJECT_KEY is not set: branches of closed tickets are not told apart']

    def source(name, default, work, *args):
        try:
            return work(*args)
        except Unread as e:
            unread[name] = str(e)
            return default

    with ThreadPoolExecutor(32) as pool:
        dirty = dict(zip((t[0] for t in trees), pool.map(uncommitted, (t[0] for t in trees))))
    opened = source('GitHub', {}, open_prs, repo)
    keys = source('Jira', None, open_keys, os.path.dirname(common_dir(HERE)), project) if project else None
    undone, reverted, rev_prs = reverts(repo, main)
    open_heads = {h for heads in opened.values() for h in heads}

    def pushed(head, pr_heads):
        return any(head == h or is_ancestor(repo, head, h) for h in pr_heads)

    info = {r[0]: (r[1], int(r[2]), r[3]) for r in refs}
    state = {}
    for path, branch, head in trees:
        if branch:
            if dirty[path] != 'no':
                state[branch] = dirty[path]
        elif dirty[path] != 'no' or not (
                is_ancestor(repo, head, main)
                or git(repo, 'for-each-ref', '--count=1', '--contains', head, 'refs/heads').strip()
                or pushed(head, open_heads)):
            when, subject = git(repo, 'show', '-s', '--format=%ct%x09%s', head).rstrip('\n').split('\t', 1)
            info['detached:' + path] = (head, int(when), subject)
            state['detached:' + path] = dirty[path]

    if rev_prs:
        check_contained = {h for h in (info[n][0] for n in info) if h in contained - reverted and h != main}
        if check_contained:
            _, _, revoked = source('GitHub', (set(), set(), set()), commit_prs, repo, trunk, check_contained, base + '-shipped.json', undone)
            reverted = reverted | (revoked & check_contained)

    own = {name for name, (head, _, _) in info.items() if head not in contained - reverted and head not in open_heads}
    left = [n for n in info if (n in own or state.get(n, 'no') != 'no')
            and (state.get(n, 'no') != 'no' or not (n in opened and pushed(info[n][0], opened[n])))]
    ask = {info[n][0] for n in left if n in own} - contained
    gone = landed(repo, main, ask, base + '-merge.json')
    inside, held, _ = source('GitHub', (set(), set(), set()), commit_prs, repo, trunk, ask - gone, base + '-shipped.json', undone)
    gone = gone | inside | held

    rows = []
    for name in sorted(left, key=lambda n: -info[n][1]):
        head, when, subject = info[name]
        if (name not in own or head in gone) and state.get(name, 'no') == 'no':
            continue
        found = project and next(filter(None, (re.search(rf'(?i)(?<![a-z0-9]){re.escape(project)}-(\d+)', t)
                                               for t in (name, subject))), None)
        ticket = f'{project}-{found.group(1)}' if found else ''
        rows.append([ticket, name, head, when, state.get(name, 'no'), bool(ticket and keys is not None and ticket not in keys)])
    return rows, notes


def take_lock(path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
    return sp.run(['bash', '-c', '. "$1/flock.sh" || exit 9; himmel_flock -n "$2"', '_', LIB, str(fd)],
                  pass_fds=[fd]).returncode


def collect(repo):
    base = result_base(repo)
    busy = take_lock(base + '.lock')
    if busy:
        print('branch-owners: another run is making the list' if busy == 1
              else f'branch-owners: the lock could not be taken (exit {busy})', file=sys.stderr)
        return 0 if busy == 1 else 1
    old, unread, now = load_result(base), {}, int(time.time())
    read, new = dict(old.get('read') or {}), None
    try:
        rows, notes = survey(repo, base, unread)
        new = {'at': now, 'rows': rows, 'notes': notes, 'complete': not unread}
        read.update({s: now for s in ('git', 'GitHub', 'Jira') if s not in unread})
    except Unread as e:
        unread['git'] = str(e)
    except Exception as e:
        unread['the script itself'] = repr(e)[:200]
    if new is None or unread and old.get('complete'):
        new = {k: old[k] for k in ('at', 'rows', 'notes', 'complete') if k in old}
    if not save(base + '.json', dict(new, tried=now, unread=unread, read=read)):
        return 1
    print(f'branch-owners: {len(new.get("rows", []))} branches with unshipped work, in {time.time() - now:.0f}s: {base}.json',
          file=sys.stderr)
    for name, why in unread.items():
        print(f'branch-owners: NOT READ: {name}: {why}', file=sys.stderr)
    return 3 if unread else 0


def start(repo):
    cmd = ['nice', '-n', '19', sys.executable, os.path.abspath(__file__), 'collect', '--repo', repo]
    if os.environ.get('INVOCATION_ID'):
        keep = [f'--setenv={k}' for k in os.environ
                if k in ('PATH', 'HOME', 'HIMMEL_STATE_DIR', 'HIMMEL_CONFIG_DIR', 'JIRA_PROJECT_KEY') or k.startswith('BRANCH_OWNERS_')]
        try:
            run(['systemd-run', '--user', '--collect', '--quiet', *keep, *cmd], repo, limit=20)
            return
        except Unread:
            pass
    sp.Popen(cmd, stdin=sp.DEVNULL, stdout=sp.DEVNULL, stderr=sp.DEVNULL, start_new_session=True)


def background(repo):
    result, now = load_result(result_base(repo)), time.time()
    if now - result.get('at', 0) > 24 * HOUR and now - result.get('tried', 0) > HOUR:
        start(repo)
        print('branch-owners: a run was started')
    else:
        print('branch-owners: not due')
    return 0


def table(folder, name):
    try:
        with open(os.path.join(folder, name), errors='replace') as f:
            rows = [[c.strip() for c in line.split('\t')[:2]] for line in f if not line.startswith('#')]
    except FileNotFoundError:
        return []
    except OSError as e:
        raise Unread(str(e))
    return [r for r in rows if len(r) == 2 and all(r)]


def stamp(epoch):
    return time.strftime('%Y-%m-%d %H:%MZ', time.gmtime(epoch)) if epoch else 'never'


def running_threads(base, missing, show):
    """ids of the threads that are not settled, of the last good reading if this one fails; None if there never was one"""
    seen = load(base + '-threads.json')
    try:
        default = 'bash ' + shlex.quote(os.path.join(HERE, '..', '..', 't3', 'thread-list.sh'))
        threads = json.loads(run(command('BRANCH_OWNERS_THREADS', default) + ['--census'], HERE, limit=60))['threads']
        seen = {'at': int(time.time()), 'live': [t['threadId'] for t in threads if t['state'] != 'settled']}
        save(base + '-threads.json', seen)
    except (Unread, ValueError, KeyError, TypeError) as e:
        missing.append(('the T3 thread list', str(e) or repr(e), seen.get('at'), show))
    return seen.get('live')


def row_holders(repo):
    """{branch: holder} of this checkout's branch rows; {} when the database is off, empty or unreadable"""
    try:
        tool = os.path.join(HERE, '..', '..', 'state', 'tree-rows.mjs')
        here = socket.gethostname(), common_dir(repo)
        found = json.loads(run(['node', tool, 'list', '--type', 'branch', '--json'], HERE, limit=60))
        return {r['body']['name']: r['body']['holder'] for r in found
                if (r['body']['host'], r['body']['repo']) == here and r['body'].get('holder')}
    except (Unread, ValueError, KeyError, TypeError):
        return {}


def with_owners(repo, rows, base, missing, show):
    """(handover root, the rows of the names file)"""
    owners, teams, proposed, root = {}, collections.defaultdict(set), {}, ''
    try:
        root = settings()[1]
        if not root:
            raise Unread('no handover root: set HANDOVER_DIR')
        owners, proposed = dict(table(root, 'branch-owners.tsv')), dict(table(root, 'branch-owners-proposed.tsv'))
        for owner, thread in table(root, 'branch-teams.tsv'):
            teams[owner].add(thread)
    except Unread as e:
        missing.append(('the owner files', str(e), None, show))
    held = row_holders(repo)
    live = running_threads(base, missing, show) if any(owners.get(r[1]) in teams or r[1] in held for r in rows) else []
    out = []
    for ticket, branch, head, when, flag, closed in rows:
        who, holder = owners.get(branch, ''), held.get(branch, '')
        if closed:
            status = 'CLOSED'
        elif who in teams and live is None:
            status = 'UNCHECKED'
        elif who in teams and teams[who] & set(live):
            status = 'OWNED'
        elif live and holder in live:
            status, who = 'OWNED', holder
        elif live is None and holder:
            status, who = 'UNCHECKED', who or holder
        else:
            who = who or proposed.get(branch, '')
            status = 'PROPOSED' if who else 'NO-OWNER'
        out.append([status, ticket, branch, head, str(int((time.time() - when) // (24 * HOUR))), who, flag])
    return root, out


def short(items):
    return items[:SHOWN] + ([f'and {len(items) - SHOWN} more'] if len(items) > SHOWN else [])


def report(repo, names):
    if not has_git_entry(repo):
        print(f'branch-owners: {repo} is no Git repository: there is no branch to list', file=sys.stderr)
        return 0
    base, now = result_base(repo), time.time()
    result, me = load_result(base), ['python3', os.path.abspath(__file__)]
    rows, listed, read = result.get('rows'), result.get('at', 0), result.get('read') or {}
    names = names or base + '-names.tsv'
    again = shlex.join([*me, 'collect', '--repo', repo])
    show = shlex.join([*me, 'report', '--repo', repo, '--names', names])
    missing = [(s, why, read.get(s), again) for s, why in (result.get('unread') or {}).items()]
    try:
        if not git(repo, 'for-each-ref', '--count=1').strip():
            return 0
    except Unread as e:
        missing = [m for m in missing if m[0] != 'git'] + [('git', str(e), read.get('git'), again)]

    text, points, todo = [], [], 0
    coming = rows is None or not 0 <= now - listed <= 26 * HOUR
    if rows is not None:
        text.append(f'The list is of {stamp(listed)} ({max(0, now - listed) / HOUR:.0f} hours old). Branches and commits made after that are not in it.'
                    + ('' if result.get('complete') else ' A source was missing for it: it can name branches that are shipped.'))
    if coming:
        start(repo)
        text.append(('The list of local branches with unshipped work' if rows is None else 'A new one')
                    + f' is still being made (about 3 minutes) and will be in {base}.json. Then run `{show}`:'
                      f' it prints the branches and writes every name to {names}.'
                      f' If the file is not there after 10 minutes, run `{again}` and read what it says.')
        print(f'branch-owners: warning: {"there is no list yet" if rows is None else text[0]}; a new one is being made', file=sys.stderr)
    if rows is not None:
        root, out = with_owners(repo, rows, base, missing, show)
        header = ['# status', 'ticket', 'branch', 'head', 'days', 'owner', 'uncommitted']
        listing = ''.join('\t'.join(r) + '\n' for r in [header, *out])
        if not write(names, listing):
            names = base + '-names.tsv'
            write(names, listing)
        count = collections.Counter(r[0] for r in out)
        todo = len(out) - count['OWNED'] - count['CLOSED']
        text.append(f'{todo} of {len(out) - count["CLOSED"]} local branches with unshipped work have no owner who is known to run.'
                    f' {count["CLOSED"]} more belong to closed tickets. Every name: {names}.')
        if todo:
            text.append(f'Give each an owner: add a line with branch, owner and date to {os.path.join(root, "branch-owners.tsv")}'
                        f' and one with owner and thread id to {os.path.join(root, "branch-teams.tsv")}, separated by tabs.')
        text += [n + '.' for n in result.get('notes') or []]
        if count['UNCHECKED']:
            points.append(f'- {count["UNCHECKED"]} have an owner, but whether that owner runs is not known.')
        offers = collections.Counter(r[5][:60] for r in out if r[0] == 'PROPOSED').most_common()
        if offers:
            points.append('- Proposed owners: ' + ', '.join(short([f'{who} {n}' for who, n in offers])))
        bare = [r[2] + {'yes': ' (uncommitted work)', 'unread': ' (uncommitted work could not be read)'}.get(r[6], '')
                for r in out if r[0] == 'NO-OWNER']
        if bare:
            points += ['- No proposal:', *('  - ' + b for b in short(bare))]
    points = [f'- {s} could not be read ({" ".join(why.split())}); last read: {stamp(at)}. Read it again: `{cmd}`'
              for s, why, at, cmd in missing] + points
    for m in missing:
        print(f'branch-owners: warning: {m[0]} could not be read: {m[1]}', file=sys.stderr)
    title = 'First task: give these branches an owner' if todo or missing or coming else 'Local branches with unshipped work'
    print('\n'.join([f'## {title}', '', ' '.join(text), *([''] if points else []), *points]))
    return 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('verb', choices=('collect', 'report'))
    ap.add_argument('--repo', required=True, type=os.path.abspath)
    ap.add_argument('--names', type=os.path.abspath)
    ap.add_argument('--background', action='store_true')
    args = ap.parse_args()
    if args.verb == 'report':
        return report(args.repo, args.names)
    return background(args.repo) if args.background else collect(args.repo)


if __name__ == '__main__':
    sys.exit(main())
