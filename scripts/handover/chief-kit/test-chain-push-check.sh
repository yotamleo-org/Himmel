#!/usr/bin/env bash
# Offline git fixtures catch missed conflicts and false upgrades.
# Platform guard: the chief kit runs under bash.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
exec python3 -I - "$HERE/chain-push-check.sh" <<'PY'
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

SUT = sys.argv.pop()
KP = 'HIMMEL'


class PushCheck(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='chain-push-check-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.repo = self.root / 'repo'
        self.repo.mkdir()
        self.env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        self.env.update(HOME=str(self.root), HIMMEL_CONFIG_DIR=str(self.root / 'config'),
                        GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL=os.devnull,
                        GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                        GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')
        self.git('init', '-q', '-b', 'main')
        (self.repo / 'shared file').write_text('top\n' + 'middle\n' * 20 + 'bottom\n')
        (self.repo / 'other').write_text('base\n')
        self.git('add', 'shared file', 'other')
        self.git('commit', '-qm', 'base')
        self.base = self.git('rev-parse', 'HEAD')
        self.local = self.commit('local', 'shared file', 'top', 'local')
        self.clean = self.commit('clean', 'shared file', 'bottom', 'clean')
        self.conflict = self.commit('conflict', 'shared file', 'top', 'conflict')
        self.disjoint = self.commit('disjoint', 'other', 'base', 'different')
        self.git('checkout', '-q', 'local')
        self.fixture = self.root / 'responses.json'
        self.fake = self.root / 'gh'
        self.fake.write_text('#!/usr/bin/env python3\n'
                             'import json, re, sys, time\n'
                             'from pathlib import Path\n'
                             'data = json.loads(Path(__file__).with_name("responses.json").read_text())\n'
                             'args = sys.argv[1:]\n'
                             'def asked(what):\n'
                             '    with Path(__file__).with_name("asked").open("a") as log: log.write(what + "\\n")\n'
                             'if len(args) > 1 and args[1] in data.get("hang", []): time.sleep(120)\n'
                             'if args[:2] == ["pr", "view"] and "headRefOid" in args: print(data["pr-heads"][args[2]]); sys.exit(0)\n'
                             'if args[:2] == ["pr", "list"]: print("42"); sys.exit(0)\n'
                             'if args[:2] == ["pr", "view"]: print("feat(handover): [' + KP + '-7711] fixture"); sys.exit(0)\n'
                             'if args[:2] == ["pr", "edit"]: sys.exit(0)\n'
                             'if args[:2] == ["repo", "view"]:\n'
                             '    with Path(__file__).with_name("repo-lookups").open("a") as log: log.write("lookup\\n")\n'
                             '    asked("repo view"); print("fixture/repo"); sys.exit(0)\n'
                             'if args[:2] == ["api", "graphql"]:\n'
                             '    if "answer" in data: print(data["answer"][0]); sys.exit(data["answer"][1])\n'
                             '    if "nodes" not in data: sys.exit("fixture API failure: graphql")\n'
                             '    given = " ".join(args)\n'
                             '    if "--slurp" not in args or "--paginate" not in args or not all(s in given for s in ("$endCursor:String", "after:$endCursor", "pageInfo{hasNextPage endCursor}")): sys.exit("missing pagination")\n'
                             '    if "owner=fixture" not in args or "name=repo" not in args or "states:OPEN" not in given: sys.exit("wrong list question")\n'
                             '    size = data["page-size"] or int(re.search(r"pullRequests\\([^)]*first:([0-9]+)", given)[1])\n'
                             '    nodes = data["nodes"]\n'
                             '    if "files(" not in given: nodes = data.get("updated", nodes)\n'
                             '    if "files(" not in given and "after-files" in data and "/files?" in Path(__file__).with_name("asked").read_text(): nodes = data["after-files"]\n'
                             '    parts = [nodes[i:i + size] for i in range(0, len(nodes), size)] or [[]]\n'
                             '    out = [{"data": {"repository": {"pullRequests": {"pageInfo": {"hasNextPage": i + 1 < len(parts), "endCursor": str(i)}, "nodes": part}}}} for i, part in enumerate(parts)]\n'
                             '    if "--paginate" not in args: out = out[:1]\n'
                             '    for _ in out: asked("list")\n'
                             '    print(json.dumps(out)); sys.exit(0)\n'
                             'if len(args) == 4 and args[0] == "api" and args[2:] == ["--jq", ".head.sha"]:\n'
                             '    asked(args[1]); print(data[args[1]]); sys.exit(0)\n'
                             'if len(args) != 4 or args[0] != "api" or args[2:] != ["--paginate", "--slurp"]:\n'
                             '    sys.exit("unexpected gh arguments: " + repr(args))\n'
                             'if args[1] not in data: sys.exit("fixture API failure: " + args[1])\n'
                             'for _ in data[args[1]]: asked(args[1])\n'
                             'print(json.dumps(data[args[1]]))\n')
        self.fake.chmod(0o700)
        self.env['GH_CMD'] = str(self.fake)
        self.responses([])

    def git(self, *args):
        p = subprocess.run(['git', '-C', str(self.repo), *args], env=self.env,
                           text=True, capture_output=True, check=True)
        return p.stdout.strip()

    def commit(self, branch, file, old, new):
        self.git('checkout', '-qb', branch, self.base)
        path = self.repo / file
        path.write_text(path.read_text().replace(old, new))
        self.git('add', file)
        self.git('commit', '-qm', branch)
        return self.git('rev-parse', 'HEAD')

    def pr(self, number, sha, branch, filename='shared file', previous=None):
        row = {'filename': filename, 'status': 'modified'}
        if previous:
            row.update(status='renamed', previous_filename=previous)
        return ({'number': number, 'head': {'sha': sha, 'ref': branch,
                                          'repo': {'full_name': 'fixture/repo'}},
                 'base': {'ref': 'main'}}, row)

    def node(self, pr, file):
        kind = 'RENAMED' if file['status'] == 'renamed' else 'MODIFIED'
        home = pr['head']['repo'] and {'nameWithOwner': pr['head']['repo']['full_name']}
        return {'number': pr['number'], 'headRefOid': pr['head']['sha'], 'headRefName': pr['head']['ref'],
                'headRepository': home,
                'files': {'totalCount': 1, 'nodes': [{'path': file['filename'], 'changeType': kind}]}}

    def change(self, edit):
        data = json.loads(self.fixture.read_text())
        edit(data)
        self.fixture.write_text(json.dumps(data))

    def asked(self):
        log = self.root / 'asked'
        return log.read_text().splitlines() if log.exists() else []

    def responses(self, prs):
        # One PR per page catches accidentally ignoring pagination.
        data = {'repos/fixture/repo/pulls?state=open&per_page=100': [[pr] for pr, _ in prs] or [[]],
                'pr-heads': {str(pr['number']): pr['head']['sha'] for pr, _ in prs}, 'hang': [],
                'nodes': [self.node(pr, file) for pr, file in prs], 'page-size': 1}
        for pr, file in prs:
            data['repos/fixture/repo/pulls/%d/files?per_page=100' % pr['number']] = [[], [file]]
            data['repos/fixture/repo/pulls/%d' % pr['number']] = pr['head']['sha']
        self.fixture.write_text(json.dumps(data))

    def check(self, args=('--base', 'main'), **env):
        e = dict(self.env, **env)
        # The bound keeps a hung stub from stalling the suite; main hangs here and fails the row.
        return subprocess.run(['bash', SUT, '--repo-dir', str(self.repo), '--repo', 'fixture/repo', *args],
                              env=e, text=True, capture_output=True, timeout=30)

    def test_conflict_upgrades_edge_and_preserves_dirty_worktree(self):
        self.responses([self.pr(10, self.conflict, 'conflict')])
        (self.repo / 'other').write_text('uncommitted\n')
        self.git('add', 'other')
        (self.repo / 'untracked').write_text('keep\n')
        before = (self.git('rev-parse', 'HEAD'), self.git('status', '--porcelain'),
                  self.git('diff', '--cached'), (self.repo / 'shared file').read_bytes())
        p = self.check()
        self.assertEqual(p.returncode, 1, p.stderr)
        self.assertIn('FINDING edge-upgraded 10', p.stdout)
        self.assertIn('H2', p.stdout)
        self.assertIn('shared file', p.stdout)
        after = (self.git('rev-parse', 'HEAD'), self.git('status', '--porcelain'),
                 self.git('diff', '--cached'), (self.repo / 'shared file').read_bytes())
        self.assertEqual(after, before)

    def test_clean_shared_file_is_not_an_upgrade(self):
        self.responses([self.pr(11, self.clean, 'clean')])
        p = self.check()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn('FINDING', p.stdout)

    def test_all_pages_checked_and_current_pr_skipped(self):
        self.responses([self.pr(1, self.conflict, 'local'), self.pr(11, self.clean, 'clean'),
                        self.pr(12, self.conflict, 'conflict'), self.pr(13, self.conflict, 'second')])
        p = self.check()
        self.assertEqual(p.returncode, 1, p.stderr)
        self.assertNotIn('edge-upgraded 1 ', p.stdout)
        self.assertIn('edge-upgraded 12 ', p.stdout)
        self.assertIn('edge-upgraded 13 ', p.stdout)

    def test_rename_previous_path_is_an_overlap(self):
        self.responses([self.pr(14, self.conflict, 'conflict', filename='renamed', previous='shared file')])
        p = self.check()
        self.assertEqual(p.returncode, 1, p.stderr)
        self.assertIn('FINDING edge-upgraded 14', p.stdout)

    def test_no_overlap_does_not_need_peer_object(self):
        self.responses([self.pr(15, 'f' * 40, 'disjoint', filename='other')])
        p = self.check()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn('FINDING', p.stdout)

    def test_api_failure_is_not_a_clean_result(self):
        self.fixture.write_text('{}')
        p = self.check()
        self.assertEqual(p.returncode, 2, p.stderr)
        self.assertNotIn('FINDING', p.stdout)

    def test_file_api_failure_is_not_a_clean_result(self):
        self.responses([self.pr(10, self.conflict, 'conflict', filename='renamed', previous='shared file')])
        data = json.loads(self.fixture.read_text())
        del data['repos/fixture/repo/pulls/10/files?per_page=100']
        self.fixture.write_text(json.dumps(data))
        p = self.check()
        self.assertEqual(p.returncode, 2, p.stderr)

    def test_missing_overlapping_head_is_not_clean(self):
        self.responses([self.pr(16, 'f' * 40, 'missing')])
        p = self.check()
        self.assertEqual(p.returncode, 2, p.stderr)
        self.assertIn('SKIPPED 16 ', p.stdout)
        self.assertIn('unavailable locally', p.stdout)
        self.assertIn('PEERS checked=0 skipped=1 conflicting=0', p.stdout)

    def test_peer_push_during_file_read_is_not_clean(self):
        self.responses([self.pr(17, self.clean, 'moving', filename='other', previous='older')])
        data = json.loads(self.fixture.read_text())
        data['repos/fixture/repo/pulls/17'] = self.conflict
        self.fixture.write_text(json.dumps(data))
        p = self.check()
        self.assertEqual(p.returncode, 2, p.stderr)
        self.assertIn('SKIPPED 17 ', p.stdout)
        self.assertIn('head changed', p.stdout)

    def test_early_page_push_during_pagination_is_not_clean(self):
        self.responses([self.pr(17, self.disjoint, 'moving', filename='other'), self.pr(11, self.clean, 'clean')])
        self.change(lambda data: data.update(updated=[{'number': 17, 'headRefOid': self.conflict},
                                                    {'number': 11, 'headRefOid': self.clean}]))
        p = self.check()
        self.assertEqual(p.returncode, 3, p.stderr)
        self.assertIn('SKIPPED 17 head changed', p.stdout)
        self.assertIn('CHECKED 11 clean', p.stdout)
        self.assertIn('PEERS checked=1 skipped=1 conflicting=0', p.stdout)

    def test_push_while_another_pr_is_read_by_itself_is_not_clean(self):
        self.responses([self.pr(10, self.conflict, 'conflict', filename='renamed', previous='shared file'),
                        self.pr(11, self.clean, 'clean')])
        self.change(lambda data: data.update({'after-files': [{'number': 10, 'headRefOid': self.conflict},
                                                             {'number': 11, 'headRefOid': self.conflict}]}))
        p = self.check()
        self.assertEqual(p.returncode, 1, p.stderr)
        self.assertIn('CONFLICT 10 ', p.stdout)
        self.assertIn('SKIPPED 11 head changed', p.stdout)

    def test_later_read_failure_does_not_hide_found_conflict(self):
        self.responses([self.pr(10, self.conflict, 'conflict'),
                        self.pr(18, self.clean, 'clean', filename='renamed', previous='shared file')])
        data = json.loads(self.fixture.read_text())
        del data['repos/fixture/repo/pulls/18/files?per_page=100']
        self.fixture.write_text(json.dumps(data))
        p = self.check()
        self.assertEqual(p.returncode, 1, p.stderr)
        self.assertIn('FINDING edge-upgraded 10', p.stdout)
        self.assertIn('CONFLICT 10 ', p.stdout)
        self.assertIn('SKIPPED 18 ', p.stdout)
        self.assertIn('PEERS checked=1 skipped=1 conflicting=1', p.stdout)

    def test_unreadable_peer_is_skipped_and_the_others_are_checked(self):
        self.responses([self.pr(11, self.clean, 'clean'), self.pr(16, 'f' * 40, 'missing')])
        p = self.check()
        self.assertEqual(p.returncode, 3, p.stderr)
        self.assertIn('CHECKED 11 clean', p.stdout)
        self.assertIn('SKIPPED 16 ', p.stdout)
        self.assertIn('PEERS checked=1 skipped=1 conflicting=0', p.stdout)

    def test_hanging_gh_is_bounded_and_reported_as_timeout(self):
        self.responses([self.pr(10, self.conflict, 'conflict', filename='renamed', previous='shared file'),
                        self.pr(11, self.clean, 'clean')])
        data = json.loads(self.fixture.read_text())
        data['hang'] = ['repos/fixture/repo/pulls/10/files?per_page=100']
        self.fixture.write_text(json.dumps(data))
        p = self.check(CHAIN_PUSH_CHECK_TIMEOUT='1')
        self.assertEqual(p.returncode, 3, p.stderr)
        self.assertIn('TIMEOUT 10 ', p.stdout)
        self.assertIn('CHECKED 11 clean', p.stdout)
        self.assertIn('PEERS checked=1 skipped=1 conflicting=0', p.stdout)

    def test_95_open_prs_take_at_most_five_questions(self):
        prs = [self.pr(n, 'f' * 40, 'peer-%d' % n, filename='other') for n in range(195, 100, -1)]
        prs[60] = self.pr(135, self.conflict, 'conflict')
        self.responses(prs)
        self.change(lambda data: data.update({'page-size': 0, 'repos/fixture/repo/pulls?state=open&per_page=100': [[pr for pr, _ in prs]]}))
        p = subprocess.run(['bash', SUT, '--repo-dir', str(self.repo), '--base', 'main'],
                           env=self.env, text=True, capture_output=True, timeout=60)
        self.assertEqual(p.returncode, 1, p.stderr)
        want = ['CHECKED %d disjoint' % n if n != 135 else 'CONFLICT 135 ["shared file"]' for n in range(195, 100, -1)]
        self.assertEqual([line for line in p.stdout.splitlines() if not line.startswith('FINDING')],
                         want + ['PEERS checked=95 skipped=0 conflicting=1'])
        self.assertLessEqual(len(self.asked()), 5, self.asked())

    def test_only_an_entry_the_list_cannot_tell_whole_is_read_by_itself(self):
        many = [{'path': 'f%d' % n, 'changeType': 'ADDED'} for n in range(100)]
        cases = {'over 100 files': {'totalCount': 101, 'nodes': many}, 'no files read': None,
                 'an unread file': {'totalCount': 1, 'nodes': [None]}, 'no file at all': {'totalCount': 0, 'nodes': []},
                 'a copied file': {'totalCount': 1, 'nodes': [{'path': 'other', 'changeType': 'COPIED'}]},
                 'a renamed file': {'totalCount': 1, 'nodes': [{'path': 'other', 'changeType': 'RENAMED'}]}}
        for name, files in cases.items():
            with self.subTest(name):
                (self.root / 'asked').unlink(missing_ok=True)
                self.responses([self.pr(12, self.clean, 'clean'), self.pr(31, self.conflict, 'conflict')])
                self.change(lambda data: data['nodes'][1].update(files=files))
                p = self.check()
                self.assertEqual(p.returncode, 1, p.stderr)
                self.assertIn('CHECKED 12 clean', p.stdout)
                self.assertIn('CONFLICT 31 ["shared file"]', p.stdout)
                self.assertEqual({re.search(r'pulls/([0-9]+)', q)[1] for q in self.asked() if '/pulls/' in q}, {'31'})

    def test_a_list_that_is_refused_or_cut_off_is_unknown_never_free(self):
        page = {'data': {'repository': {'pullRequests': {'pageInfo': {'hasNextPage': False, 'endCursor': None}, 'nodes': []}}}}
        cut = json.loads(json.dumps(page))
        cut['data']['repository']['pullRequests']['pageInfo']['hasNextPage'] = True
        answers = {'refused for the limit': ('{"message":"API rate limit exceeded"}', 1), 'refused after a page': (json.dumps([page]), 1),
                   'cut off between pages': (json.dumps([page, cut]), 0), 'cut off inside a page': (json.dumps([page])[:-9], 0),
                   'errors beside the data': (json.dumps([dict(page, errors=[{'type': 'RATE_LIMITED'}])]), 0),
                   'no page': ('[]', 0), 'no list': ('{}', 0), 'no repository': ('[{"data":{"repository":null}}]', 0)}
        for nodes in ({}, ''):
            page['data']['repository']['pullRequests']['nodes'] = nodes
            answers['bad nodes ' + repr(nodes)] = (json.dumps([page]), 0)
        for name, answer in answers.items():
            with self.subTest(name):
                self.responses([])
                self.change(lambda data: data.update(answer=answer))
                p = self.check()
                self.assertEqual(p.returncode, 2, p.stdout)
                self.assertEqual(p.stdout, '')
                self.assertIn('unreadable', p.stderr)

    def test_an_entry_without_a_pull_request_is_skipped_not_free(self):
        self.responses([self.pr(11, self.clean, 'clean')])
        self.change(lambda data: data['nodes'].append(None))
        p = self.check()
        self.assertEqual(p.returncode, 3, p.stderr)
        self.assertIn('CHECKED 11 clean', p.stdout)
        self.assertIn('SKIPPED ? ', p.stdout)

    def test_no_open_pr_is_free_with_one_question(self):
        p = self.check()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(p.stdout, 'PEERS checked=0 skipped=0 conflicting=0\n')
        self.assertEqual(len(self.asked()), 1)

    def test_pr_peer_mode_reads_current_heads(self):
        pair = ('--pr', '20', '--peer', '12')
        self.responses([self.pr(20, self.local, 'local'), self.pr(12, self.conflict, 'conflict')])
        p = self.check(args=pair)
        self.assertEqual(p.returncode, 1, p.stderr)
        self.assertIn('HEADS 20=%s 12=%s' % (self.local, self.conflict), p.stdout)
        self.assertIn('CONFLICT 12 ', p.stdout)
        self.assertIn('PEERS checked=1 skipped=0 conflicting=1', p.stdout)
        # A new push to PR 12 changes the heads the next call reports.
        self.responses([self.pr(20, self.local, 'local'), self.pr(12, self.clean, 'clean')])
        p = self.check(args=pair)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn('HEADS 20=%s 12=%s' % (self.local, self.clean), p.stdout)
        self.assertIn('CHECKED 12 clean', p.stdout)

    def test_malformed_pr_peer_request_is_a_usage_error_not_a_conflict(self):
        for args in (('--pr', '20'), ('--peer', '12'), ('--pr', '0', '--peer', '12')):
            with self.subTest(args=args):
                p = self.check(args=args)
                self.assertEqual(p.returncode, 2, p.stderr)
                self.assertEqual(p.stdout, '')

    def test_pr_peer_mode_reports_the_pair(self):
        self.responses([self.pr(20, self.local, 'local'), self.pr(12, self.conflict, 'conflict')])
        p = self.check(args=('--pr', '20', '--peer', '12'))
        self.assertEqual(p.returncode, 1, p.stderr)
        self.assertIn('HEADS 20=', p.stdout)

    def test_deleted_fork_warns_and_remaining_prs_are_checked(self):
        orphan = self.pr(19, self.clean, 'local')
        orphan[0]['head']['repo'] = None
        self.responses([orphan, self.pr(10, self.conflict, 'conflict')])
        p = self.check()
        self.assertEqual(p.returncode, 1, p.stderr)
        self.assertIn('WARN', p.stderr)
        self.assertIn('PR 19', p.stderr)
        self.assertIn('FINDING edge-upgraded 10', p.stdout)

    def test_worker_pr_open_surfaces_advisory_without_changing_publication(self):
        self.git('branch', '-m', 'feat/' + KP.lower() + '-7711-local')
        self.git('remote', 'add', 'origin', 'https://github.com/fixture/repo.git')
        self.git('update-ref', 'refs/remotes/origin/main', self.base)
        self.git('update-ref', 'refs/remotes/origin/feat/' + KP.lower() + '-7711-local', self.local)
        self.git('branch', '--set-upstream-to=origin/feat/' + KP.lower() + '-7711-local')
        self.responses([self.pr(10, self.conflict, 'conflict')])
        title, body = self.root / 'title', self.root / 'body'
        title.write_text('feat(handover): [' + KP + '-7711] fixture\n')
        body.write_text('## User summary\nOperators can read what this change does for them.\n\nFixture body\n\n## Ticket coverage\n- the ask: done\n')
        env = dict(self.env, FORGE='github', CR_APP='0', WORKER_SESSION_JIRA_STATUS='0',
                   JIRA_PROJECT_KEY='HIMMEL')
        worker = Path(SUT).parents[2] / 'lanes' / 'worker-pr-open.sh'
        lookups = self.root / 'repo-lookups'
        p = subprocess.run(['bash', str(worker), str(title), str(body)], cwd=self.repo,
                           env=env, text=True, capture_output=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(p.stdout.strip(), 'PR 42 https://github.com/fixture/repo/pull/42 ' + self.local)
        self.assertIn('FINDING edge-upgraded 10', p.stderr)
        # PR update needs one lookup for its URL; the checker adds one.
        self.assertEqual(len(lookups.read_text().splitlines()), 2)


unittest.main(verbosity=2)
PY
