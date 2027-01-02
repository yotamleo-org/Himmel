#!/usr/bin/env bash
# Real runs against exports; only external gh/cron/notification IO is stubbed.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 -I - "$here/security-audit-cadence.sh" <<'PY'
import csv
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import urllib.request
import urllib.response

SCRIPT = Path(sys.argv.pop())

class Audit(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.exports = self.root / 'exports'
        self.exports.mkdir()
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.env = dict(os.environ, HOME=str(self.root),
                        SECURITY_AUDIT_STATE_DIR=str(self.root / 'state'),
                        SECURITY_AUDIT_EXPORT_DIR=str(self.exports),
                        SECURITY_AUDIT_SNYK_DIR=str(self.root / 'snyk'),
                        SECURITY_AUDIT_GITHUB='off', SECURITY_AUDIT_CODERABBIT='off',
                        SECURITY_AUDIT_CRONTAB=str(self.bin / 'crontab'),
                        SECURITY_AUDIT_RUNNER_DIR=str(self.root / 'runner'),
                        CADENCE_ALERT_FILE=str(self.root / 'alerts'),
                        CADENCE_ALERT_DEDUPE_DIR=str(self.root / 'sent'),
                        CADENCE_ALERT_SEND_FAILED_MARK=str(self.root / 'send-failed'),
                        CADENCE_ALERT_SEND_CMD=str(self.bin / 'notify'),
                        PATH=str(self.bin) + os.pathsep + os.environ['PATH'])
        self.executable('notify', '#!/bin/sh\nprintf "%s\\n" "$*" >> "$HOME/notified"\n')
        self.executable('crontab', '#!/bin/sh\nif [ "$1" = -l ]; then\n  if [ -f "$HOME/cron" ]; then cat "$HOME/cron"; else echo "no crontab for test" >&2; exit 1; fi\nelse cat > "$HOME/cron"; fi\n')

    def executable(self, name, text):
        p = self.bin / name
        p.write_text(text)
        p.chmod(0o700)

    def run_audit(self, *args):
        proc = subprocess.run(['bash', str(SCRIPT), *args], env=self.env,
                              text=True, capture_output=True, timeout=20)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        return proc.stdout

    def run_once(self):
        return self.run_audit('run', '--repo', 'example/project')

    def report(self):
        reports = sorted((self.root / 'state' / 'reports').glob('*.md'))
        self.assertTrue(reports, 'run must write a dated report')
        return reports[-1].read_text()

    def export(self, name='coderabbit', rows=None):
        if rows is None:
            rows = [('project', 'src/a.py', '9', 'CWE-79', 'high', 'open')]
        with (self.exports / (name + '.csv')).open('w', newline='') as f:
            w = csv.writer(f)
            w.writerow(['repository', 'file', 'start_line', 'cwe', 'severity', 'state'])
            w.writerows(rows)

    # A source's missing/unknown state is not evidence that an old finding closed.
    def test_unknown_csv_state_retains_baseline(self):
        self.export()
        self.run_once()
        self.export(rows=[('project', 'src/a.py', '9', 'CWE-79', 'high', '')])
        self.assertIn('SKIP coderabbit', self.run_once())
        self.assertIn('New: 0; Closed: 0', self.report())

    # Even an empty export needs scope headers before it can close previous rows.
    def test_header_only_export_missing_repository(self):
        self.export()
        self.run_once()
        (self.exports / 'coderabbit.csv').write_text('severity,file,state,cwe\n')
        self.assertIn('SKIP coderabbit', self.run_once())
        self.assertIn('New: 0; Closed: 0', self.report())

    # Wrong-repo rows cannot prove closure, even when all those rows are closed.
    def test_nonmatching_export_retains_baseline(self):
        for target, state in [('other/project', 'open'), ('other/project', 'closed'),
                              ('https://unknown.example/example/project', 'open')]:
            with self.subTest(target=target, state=state):
                self.export()
                self.run_once()
                baseline = (self.root / 'state' / 'state.json').read_bytes()
                self.export(rows=[(target, 'src/a.py', '9', 'CWE-79', 'high', state)])
                self.assertIn('SKIP coderabbit', self.run_once())
                self.assertIn('New: 0; Closed: 0', self.report())
                self.assertEqual((self.root / 'state' / 'state.json').read_bytes(), baseline)

    # A recognized GitHub repository URL must not silently discard its findings.
    def test_https_repository_export(self):
        self.export(rows=[('https://github.com/example/project', 'src/a.py', '9',
                           'CWE-79', 'high', 'open')])
        self.assertIn('OK coderabbit: 1 open rows', self.run_once())
        self.assertIn('New: 1; Closed: 0', self.report())

    # Failed delivery must leave the snapshot unchanged so a retry still alerts.
    def test_failed_send_retains_baseline(self):
        self.export(rows=[])
        self.run_once()
        baseline = (self.root / 'state' / 'state.json').read_bytes()
        self.export()
        self.executable('notify', '#!/bin/sh\nexit 1\n')
        proc = subprocess.run(['bash', str(SCRIPT), 'run', '--repo', 'example/project'],
                              env=self.env, text=True, capture_output=True, timeout=20)
        self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)
        self.assertEqual((self.root / 'state' / 'state.json').read_bytes(), baseline)
        self.executable('notify', '#!/bin/sh\nprintf "%s\\n" "$*" >> "$HOME/notified"\n')
        self.run_once()
        self.assertIn('New: 1; Closed: 0', self.report())
        self.assertTrue((self.root / 'notified').exists())

    # Reusing one state directory for another repository is a local config error.
    def test_other_repository_state_refused(self):
        self.export()
        self.run_once()
        baseline = (self.root / 'state' / 'state.json').read_bytes()
        proc = subprocess.run(['bash', str(SCRIPT), 'run', '--repo', 'other/project'],
                              env=self.env, text=True, capture_output=True, timeout=20)
        self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)
        self.assertIn('state belongs to a different repository', proc.stderr)
        self.assertEqual((self.root / 'state' / 'state.json').read_bytes(), baseline)

    # Repository override must not inherit a different checkout's Snyk inventory.
    def test_snyk_report_repository_binding(self):
        d = self.root / 'snyk'
        d.mkdir()
        data = {'repo': 'other/project', 'code_status': 'quota', 'code': None,
                'open_source': [{'displayTargetFile': 'package-lock.json',
                                 'vulnerabilities': [{'id': 'GHSA-123', 'severity': 'critical'}]}]}
        (d / '2026-10-30.json').write_text(json.dumps(data))
        self.assertIn('SKIP snyk:', self.run_once())
        self.assertIn('New: 0; Closed: 0', self.report())

    # Promotions between alerting severities still need a fresh notification.
    def test_high_to_critical_promotion(self):
        self.export()
        self.run_once()
        self.export(rows=[('project', 'src/a.py', '9', 'CWE-79', 'critical', 'open')])
        self.run_once()
        self.assertEqual(len((self.root / 'notified').read_text().splitlines()), 2)
        self.assertIn('<code>critical</code>', self.report().split('## Severity escalations')[1])

    # The shell's documented IO failure code must not depend on a Python traceback.
    def test_local_io_error_exit_code(self):
        target = self.root / 'not-a-directory'
        target.write_text('occupied')
        self.env['SECURITY_AUDIT_STATE_DIR'] = str(target)
        proc = subprocess.run(['bash', str(SCRIPT), 'run', '--repo', 'example/project'],
                              env=self.env, text=True, capture_output=True, timeout=20)
        self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)

    # Missing adapters must not turn an optional cadence into a failing job.
    def test_no_scanner(self):
        out = self.run_once()
        for source in ('github-code', 'github-dependabot', 'github-secret',
                       'snyk', 'arnica', 'coderabbit'):
            self.assertIn('SKIP ' + source, out)
        self.assertIn('New: 0; Closed: 0', self.report())

    # Losing stable identity would make the second run re-alert on the same finding.
    def test_repeat_run(self):
        self.export()
        self.run_once()
        self.assertIn('New: 1; Closed: 0', self.report())
        self.run_once()
        self.assertIn('New: 0; Closed: 0', self.report())
        self.assertEqual(len((self.root / 'notified').read_text().splitlines()), 1)

    # A new High row must be reported/notified, and its later closure reported once.
    def test_new_and_closed(self):
        self.export(rows=[])
        self.run_once()
        self.export()
        self.run_once()
        self.assertIn('New: 1; Closed: 0', self.report())
        self.assertTrue((self.root / 'notified').exists())
        self.export(rows=[])
        self.run_once()
        self.assertIn('New: 0; Closed: 1', self.report())
        self.run_once()
        self.assertIn('New: 0; Closed: 0', self.report())

    # Disabling, deleting or corrupting a source is not evidence of closure.
    def test_skip_preserves_baseline(self):
        self.export()
        self.run_once()
        (self.exports / 'coderabbit.csv').write_text('wrong,headers\n1,2\n')
        self.assertIn('SKIP coderabbit', self.run_once())
        self.assertIn('New: 0; Closed: 0', self.report())
        self.export()
        self.run_once()
        self.assertIn('New: 0; Closed: 0', self.report())

    # Duplicate reports from different sources must merge, not double-count or close early.
    def test_cross_source_dedup(self):
        self.export()
        self.export('arnica')
        self.run_once()
        self.assertIn('New: 1; Closed: 0', self.report())
        self.assertIn('arnica, coderabbit', self.report())
        self.export(rows=[])
        self.run_once()
        self.assertIn('New: 0; Closed: 0', self.report())

    # Real export URL locations normalize; CSV text is never executed or interpolated.
    def test_arnica_url_and_untrusted_csv(self):
        with (self.exports / 'arnica.csv').open('w', newline='') as f:
            w = csv.writer(f)
            w.writerow(['Severity', 'Status', 'Asset', 'File', 'Type', 'Description'])
            w.writerow(['High', 'Open', 'github://example/project#main',
                        'https://github.com/example/project/blob/abc/src/a.py#L9',
                        'License', '$(touch PWNED)\n"untrusted"'])
        self.run_once()
        report = self.report()
        self.assertIn('src/a.py', report)
        self.assertIn('New: 1; Closed: 0', report)
        self.assertNotIn('touch PWNED', report)
        self.assertFalse((self.root / 'PWNED').exists())

    # Multi-repository exports must not attribute unrelated findings to this repo.
    def test_repository_filter(self):
        self.export(rows=[('other', 'src/a.py', '9', 'CWE-79', 'high', 'open')])
        self.run_once()
        self.assertIn('New: 0; Closed: 0', self.report())

    def scan(self, day, *findings, os_ids=()):
        d = self.root / 'snyk'
        d.mkdir(exist_ok=True)
        results = [{'ruleId': 'javascript/reDOS', 'level': level, 'fingerprints': {'identity': name} if name else {},
                    'locations': [{'physicalLocation': {'artifactLocation': {'uri': uri}, 'region': {'startLine': line}}}]}
                   for name, uri, line, level in findings]
        (d / f'2026-10-{day}.json').write_text(json.dumps({
            'repo': 'example/project', 'code_status': 'ok', 'code': {'runs': [{'results': results}]},
            'open_source': [{'path': 'package.json', 'vulnerabilities': [{'id': i, 'severity': 'high'} for i in os_ids]}]}))

    def alerts(self):
        p = self.root / 'notified'
        return len(p.read_text().splitlines()) if p.exists() else 0

    # A finding whose line moved is the same finding when its scanner says so: no alert, no closure.
    def test_moved_line(self):
        self.scan(10, ('id-1', 'src/a.js', 9, 'error'))
        self.run_once()
        self.scan(11, ('id-1', 'src/a.js', 14, 'error'))
        self.run_once()
        self.assertIn('New: 0; Closed: 0; Moved: 1', self.report())
        self.assertEqual(self.alerts(), 1)
        self.scan(12, ('id-1', 'src/a.js', 15, 'error'), ('id-2', 'src/a.js', 40, 'error'))
        self.run_once()
        self.assertIn('New: 1; Closed: 0; Moved: 1', self.report())
        self.assertIn('<code>40</code>', self.report())
        self.assertEqual(self.alerts(), 2)

    # Another finding of the same rule in the same file is new, on another line, on the same line and without an id.
    def test_not_a_moved_line(self):
        self.scan(10, ('id-1', 'src/a.js', 9, 'error'))
        self.run_once()
        self.scan(11, ('id-2', 'src/a.js', 14, 'error'))
        self.run_once()
        self.assertIn('New: 1; Closed: 1; Moved: 0', self.report())
        self.scan(12, ('id-3', 'src/a.js', 14, 'error'))
        self.run_once()
        self.assertIn('New: 1; Closed: 0; Moved: 0', self.report())
        self.scan(13, ('', 'src/a.js', 20, 'error'))
        self.run_once()
        self.assertIn('New: 1; Closed: 1; Moved: 0', self.report())
        self.assertEqual(self.alerts(), 4)

    # A second scanner on the line hides neither a new id there nor its own new finding on a line another one moved to.
    def test_two_scanners_on_one_line(self):
        def second(file, line):
            with (self.exports / 'arnica.csv').open('w', newline='') as f:
                csv.writer(f).writerows([['Severity', 'Status', 'Asset', 'File', 'Start_Line', 'Type'],
                                         ['High', 'Open', 'example/project', file, line, 'javascript/reDOS']])
        self.scan(10, ('id-1', 'src/a.js', 9, 'error'))
        self.run_once()
        self.scan(11, ('id-2', 'src/a.js', 9, 'error'))
        second('src/a.js', 9)
        self.run_once()
        self.assertIn('New: 1; Closed: 0; Moved: 0', self.report())
        self.scan(12, ('id-3', 'src/b.js', 9, 'error'))
        self.run_once()
        self.scan(13, ('id-3', 'src/b.js', 14, 'error'))
        second('src/b.js', 14)
        self.run_once()
        self.assertIn('Moved: 0', self.report())
        self.assertIn('<code>14</code>', self.report())

    # Two scanners report a line; one finding moves with its id, and an unrelated one without an id stands where it lands.
    def test_moved_beside_new_without_id(self):
        def second(line):
            with (self.exports / 'arnica.csv').open('w', newline='') as f:
                csv.writer(f).writerows([['Severity', 'Status', 'Asset', 'File', 'Start_Line', 'Type'],
                                         ['High', 'Open', 'example/project', 'src/a.js', line, 'javascript/reDOS']])
        self.scan(10, ('id-1', 'src/a.js', 9, 'error'))
        second(9)
        self.run_once()
        self.scan(11, ('id-1', 'src/a.js', 14, 'error'))
        second(14)
        self.run_once()
        self.assertIn('New: 1; Closed: 1; Moved: 0', self.report())
        self.assertEqual(self.alerts(), 2)

    # A finding that moves onto the line of another one, or away from it, is no new finding.
    def test_moved_onto_and_off_another(self):
        self.scan(10, ('id-1', 'src/a.js', 9, 'error'), ('id-2', 'src/a.js', 14, 'error'))
        self.run_once()
        self.scan(11, ('id-1', 'src/a.js', 14, 'error'), ('id-2', 'src/a.js', 14, 'error'))
        self.run_once()
        self.assertIn('New: 0; Closed: 0', self.report())
        self.scan(12, ('id-1', 'src/a.js', 14, 'error'), ('id-2', 'src/a.js', 20, 'error'))
        self.run_once()
        self.assertIn('New: 0; Closed: 0; Moved: 1', self.report())
        self.assertEqual(self.alerts(), 1)

    # A medium finding rings nobody, until the second model calls it a danger; then it rings once, like a high one.
    def test_medium_code_finding_rings_only_as_a_danger(self):
        self.scan(10)
        self.run_once()
        self.scan(11, ('id-1', 'src/a.js', 9, 'warning'))
        self.run_once()
        self.assertEqual(self.alerts(), 0)
        kept = self.root / '.himmel/state/snyk-scan/medium.json'
        kept.parent.mkdir(parents=True)
        kept.write_text(json.dumps({'last': '2026-10-12', 'seen': {'id-1 mark': {'verdict': 'danger'}}}))
        for day in (12, 13):
            self.scan(day, ('id-1', 'src/a.js', 9, 'warning'))
            self.run_once()
            self.assertEqual(self.alerts(), 1)
        self.export(rows=[('project', 'src/b.py', '9', 'CWE-79', 'medium', 'open')])
        self.run_once()
        self.assertIn('New: 1; Closed: 0', self.report())
        self.assertEqual(self.alerts(), 1)

    # A damaged file of the second model's answers hides no high finding.
    def test_damaged_answers_hide_no_high_finding(self):
        self.scan(10)
        self.run_once()
        kept = self.root / '.himmel/state/snyk-scan/medium.json'
        kept.parent.mkdir(parents=True)
        for day, damaged in ((11, '{'), (12, '{}'), (13, '[]')):
            kept.write_text(damaged)
            self.scan(day, (f'id-{day}', f'src/{day}.js', 9, 'error'))
            self.assertIn('WARN snyk-code: medium.json cannot be read', self.run_once())
            self.assertEqual(self.alerts(), day - 10)

    # A report that holds only the code part says nothing about packages: none closes, and none is new when they are read again.
    def test_code_only_report_keeps_packages(self):
        self.scan(10, os_ids=('SNYK-1',))
        self.run_once()
        self.assertEqual(self.alerts(), 1)
        self.scan(11, ('id-1', 'src/a.js', 9, 'error'))
        file = self.root / 'snyk' / '2026-10-11.json'
        file.write_text(json.dumps(dict(json.loads(file.read_text()), open_source=None)))
        self.assertIn('SKIP snyk:', self.run_once())
        self.assertIn('New: 1; Closed: 0', self.report())
        self.assertEqual(self.alerts(), 2)
        self.scan(12, ('id-1', 'src/a.js', 9, 'error'), os_ids=('SNYK-1',))
        self.run_once()
        self.assertIn('New: 0; Closed: 0', self.report())
        self.assertEqual(self.alerts(), 2)

    # A moved row that became worse still alerts.
    def test_moved_line_promoted(self):
        self.scan(10, ('id-1', 'src/a.js', 9, 'warning'))
        self.run_once()
        self.assertEqual(self.alerts(), 0)
        self.scan(11, ('id-1', 'src/a.js', 14, 'error'))
        self.run_once()
        self.assertEqual(self.alerts(), 1)

    # So does one that became worse while it moved onto the line of one that was as bad before.
    def test_promoted_onto_another(self):
        self.scan(10, ('id-1', 'src/a.js', 9, 'warning'), ('id-2', 'src/a.js', 14, 'error'))
        self.run_once()
        self.assertEqual(self.alerts(), 1)
        self.scan(11, ('id-1', 'src/a.js', 14, 'error'), ('id-2', 'src/a.js', 14, 'error'))
        self.run_once()
        self.assertEqual(self.alerts(), 2)

    # A finding on the triage list does not alert; the same id in another file does, and so does one marked fixed that comes back or one with a word that settles nothing.
    def test_triaged_code_finding(self):
        triage = self.root / 'triage.tsv'
        triage.write_text('# note\nid-1\tfalse-positive\tjavascript/reDOS\tsrc/a.js\tlooked at\nid-2\tfixed\tjavascript/reDOS\tsrc/a.js\tgone\nid-3\tunsure\tjavascript/reDOS\tsrc/a.js\tlater\n')
        self.env['SNYK_SCAN_TRIAGE'] = str(triage)
        self.scan(10, ('id-1', 'src/a.js', 5, 'error'))
        self.assertIn('0 open rows, 1 already triaged', self.run_once())
        self.assertEqual(self.alerts(), 0)
        self.scan(11, ('id-1', 'src/b.js', 5, 'error'))
        self.run_once()
        self.assertEqual(self.alerts(), 1)
        self.scan(12, ('id-1', 'src/a.js', 5, 'error'), ('id-2', 'src/a.js', 9, 'error'), ('id-3', 'src/a.js', 12, 'error'))
        self.assertIn('2 open rows, 1 already triaged', self.run_once())
        self.assertEqual(self.alerts(), 2)

    # A bound row counts only while the first and the last line of the finding's path and the named check are as they were judged.
    def test_bound_triage_row(self):
        repo = self.root / 'code'
        (repo / 'src').mkdir(parents=True)
        git = ['git', '-C', str(repo), '-c', 'user.name=t', '-c', 'user.email=t@t']
        subprocess.run([*git, 'init', '-q'], check=True)
        subprocess.run([*git, 'remote', 'add', 'origin', 'https://github.com/example/project.git'], check=True)
        triage = self.root / 'triage.tsv'
        self.env['SNYK_SCAN_TRIAGE'] = str(triage)

        def scan(day, *lines):
            (repo / 'src/a.js').write_text('\n'.join(lines) + '\n')
            subprocess.run([*git, 'add', '-A'], check=True)
            subprocess.run([*git, 'commit', '-q', '--allow-empty', '-m', day], check=True)
            self.scan(day, ('id-1', 'src/a.js', 1, 'error'))
            file = self.root / 'snyk' / f'2026-10-{day}.json'
            data = json.loads(file.read_text())
            data.update(repo=str(repo), head=subprocess.check_output([*git, 'rev-parse', 'HEAD'], text=True).strip())
            steps = [{'location': {'physicalLocation': {'artifactLocation': {'uri': 'src/a.js'}, 'region': {'startLine': n}}}} for n in (1, 2, 4)]
            data['code']['runs'][0]['results'][0]['codeFlows'] = [{'threadFlows': [{'locations': steps}]}]
            file.write_text(json.dumps(data))
            return file

        triage.write_text('')
        first = scan('10', 'a = ask()', 'b = a', 'check(b)', 'run(b)')
        said = subprocess.check_output([sys.executable, '-I', str(SCRIPT.parent / 'snyk-triage.py'), str(first), str(triage)], text=True)
        mark = said.rstrip('\n').split('\t')[5]
        triage.write_text(f'id-1\tfalse-positive\tjavascript/reDOS\tsrc/a.js\tlooked at\t{mark}\tsrc/a.js: check(b)\n')
        quiet, open_again = '0 open rows, 1 already triaged', '1 open rows, 0 already triaged'
        for day, lines, want in (('11', ('a = ask()', 'b = a', 'check(b)', 'run(b)'), quiet),
                                 ('12', ('a = ask()', 'b = a + 1', 'check(b)', 'run(b)'), quiet),
                                 ('13', ('a = ask()', 'b = a', 'pass(b)', 'run(b)'), open_again),
                                 ('14', ('a = ask()', 'b = a', 'check(b)', 'run(b, 1)'), open_again),
                                 ('15', ('a = ask(1)', 'b = a', 'check(b)', 'run(b)'), open_again)):
            with self.subTest(day=day):
                scan(day, *lines)
                self.assertIn(want, self.run_once())

    # Without its triage list every finding counts, and the rest of the report is still read.
    def test_triage_list_missing(self):
        self.env['SNYK_SCAN_TRIAGE'] = str(self.root / 'none.tsv')
        self.scan(10, ('id-1', 'src/a.js', 5, 'error'), os_ids=('GHSA-1',))
        self.assertIn('the triage list cannot be read', self.run_once())
        self.assertIn('New: 2; Closed: 0', self.report())

    # Reading Snyk's existing report must spend zero new tests, including quota skips.
    def test_snyk_report(self):
        d = self.root / 'snyk'
        d.mkdir()
        data = {'repo': 'example/project', 'code_status': 'quota', 'code': None,
                'open_source': [{'displayTargetFile': 'package-lock.json',
                                 'vulnerabilities': [{'id': 'GHSA-123', 'severity': 'critical'}]}]}
        (d / '2026-10-30.json').write_text(json.dumps(data))
        self.executable('snyk', '#!/bin/sh\ntouch "$HOME/SCAN-CALLED"; exit 99\n')
        out = self.run_once()
        self.assertIn('SKIP snyk-code', out)
        self.assertIn('New: 1; Closed: 0', self.report())
        self.assertFalse((self.root / 'SCAN-CALLED').exists())

    # A GitHub API failure or incomplete pagination must not fabricate closures.
    def test_github_reads_and_failure(self):
        self.env['SECURITY_AUDIT_GITHUB'] = 'on'
        self.executable('gh', '''#!/bin/sh
case "$*" in
  *code-scanning/alerts*)
    [ ! -f "$HOME/api-off" ] || exit 1
    printf '%s\\n' '[[{"state":"open","rule":{"id":"CWE-79","security_severity_level":"high"},"most_recent_instance":{"location":{"path":"src/a.py","start_line":9}}}]]' ;;
  *dependabot/alerts*) printf '%s\\n' '[[{"state":"open","dependency":{"manifest_path":"package-lock.json"},"security_advisory":{"ghsa_id":"GHSA-123","severity":"critical"}}]]' ;;
  *secret-scanning/alerts*) printf '%s\\n' '[[{"state":"open","secret_type":"token","secret":"DO-NOT-PERSIST","locations_url":"https://api.github.com/repos/example/project/secret-scanning/alerts/1/locations"}]]' ;;
  *alerts/1/locations*) printf '%s\\n' '[[{"type":"commit","details":{"path":"src/secret.py","start_line":4}}]]' ;;
  *) exit 90 ;;
esac
''')
        self.run_once()
        self.assertIn('New: 3; Closed: 0', self.report())
        self.assertNotIn('DO-NOT-PERSIST', (self.root / 'state' / 'state.json').read_text())
        (self.root / 'api-off').touch()
        self.assertIn('SKIP github-code', self.run_once())
        self.assertIn('New: 0; Closed: 0', self.report())

    # Malformed external rows are unavailable, not a failed job or clean snapshot.
    def test_malformed_github_row(self):
        self.env['SECURITY_AUDIT_GITHUB'] = 'on'
        self.executable('gh', '#!/bin/sh\nprintf \'%s\\n\' \'[[null]]\'\n')
        out = self.run_once()
        self.assertIn('SKIP github-code', out)
        self.assertIn('New: 0; Closed: 0', self.report())

    # Real urllib dispatch, including redirect policy; replace transport/keyring IO only.
    def run_api(self, pages, redirect=False):
        self.env['SECURITY_AUDIT_CODERABBIT'] = 'on'
        self.env['SECURITY_AUDIT_CODERABBIT_REPO_ID'] = '42'
        calls = []
        def http_open(handler, request):
            calls.append(request)
            payload = {} if redirect else pages.pop(0)
            response = urllib.response.addinfourl(io.BytesIO(json.dumps(payload).encode()),
                        {'location': 'https://untrusted.example/collect'} if redirect else {},
                        request.full_url, 302 if redirect else 200)
            response.msg = 'Found' if redirect else 'OK'
            return response
        def read_key(argv, **kwargs):
            self.assertEqual(argv[-3:], ['get', '--no-dotenv', 'CODERABBIT_API_KEY'])
            self.assertNotIn('fixture-key', ' '.join(argv))
            return 'CODERABBIT_API_KEY=fixture-key\n'
        code = SCRIPT.read_text().split("<<'PY'\n", 1)[1].split('\nPY\n', 1)[0]
        scope = {}
        with patch.dict(os.environ, self.env, clear=True), \
             patch.object(sys, 'argv', ['audit', 'example/project', str(SCRIPT.parent), '']), \
             patch('subprocess.check_output', side_effect=read_key), \
             patch('urllib.request.HTTPSHandler.https_open', new=http_open), \
             patch('sys.stdout', new=io.StringIO()):
            try:
                exec(compile(code, str(SCRIPT), 'exec'), scope)
            finally:
                if 'lock' in scope:
                    scope['lock'].close()
        return calls

    # Run the embedded production engine through both cursor pages.
    def test_coderabbit_api_pagination(self):
        calls = self.run_api([
            {'data': [{'repository_id': '42', 'state': 'open', 'file_path': 'src/a.py',
                       'start_line': 9, 'cwe': 'CWE-79', 'severity': 'high'}], 'next_cursor': 'next'},
            {'data': [], 'next_cursor': None},
        ])
        self.assertEqual(len(calls), 2)
        self.assertIn('repo_id=42', calls[0].full_url)
        self.assertIn('cursor=next', calls[1].full_url)
        self.assertIn('New: 1; Closed: 0', self.report())
        self.assertNotIn('fixture-key', (self.root / 'state' / 'state.json').read_text())

    # A provider row from another repository is unavailable, not a clean snapshot.
    def test_coderabbit_wrong_repository_retains_baseline(self):
        self.export()
        self.run_once()
        baseline = (self.root / 'state' / 'state.json').read_bytes()
        (self.exports / 'coderabbit.csv').unlink()
        self.run_api([{'data': [{'repository_id': '99', 'state': 'open', 'file_path': 'src/other.py',
                                 'start_line': 3, 'cwe': 'CWE-89', 'severity': 'high'}], 'next_cursor': None}])
        self.assertIn('SKIP coderabbit', self.report())
        self.assertIn('New: 0; Closed: 0', self.report())
        self.assertEqual((self.root / 'state' / 'state.json').read_bytes(), baseline)

    # Real redirect dispatch must refuse before any credential-bearing second request.
    def test_coderabbit_redirect_refused(self):
        self.export()
        self.run_once()
        baseline = (self.root / 'state' / 'state.json').read_bytes()
        (self.exports / 'coderabbit.csv').unlink()
        calls = self.run_api([], redirect=True)
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0].host, 'api.coderabbit.ai')
        self.assertIn('SKIP coderabbit', self.report())
        self.assertEqual((self.root / 'state' / 'state.json').read_bytes(), baseline)

    # A path containing shell syntax must stay a path in the generated cron command.
    def test_schedule_quotes_runner_path(self):
        self.env['SECURITY_AUDIT_RUNNER_DIR'] = str(self.root / 'runner-$(touch INJECTED)')
        self.run_audit('arm')
        entry = (self.root / 'cron').read_text().strip().split(maxsplit=5)[5]
        subprocess.run(['bash', '-c', entry], cwd=self.root, env=self.env,
                       capture_output=True, timeout=20)
        self.assertFalse((self.root / 'INJECTED').exists())

    # Two cadences arming at the same moment must both land, with the unrelated job.
    def test_concurrent_arms_keep_both_changes(self):
        self.executable('slowcron', '#!/bin/sh\n[ "$1" = -l ] && sleep 0.4\nexec "%s" "$@"\n' % (self.bin / 'crontab'))
        (self.root / 'cron').write_text('0 1 * * * /other/job # HIMMEL-Other\n')
        doctor = SCRIPT.parents[1] / 'doctor-cadence.sh'
        env = dict(self.env, SECURITY_AUDIT_CRONTAB=str(self.bin / 'slowcron'),
                   DOCTORCAD_CRONTAB=str(self.bin / 'slowcron'),
                   DOCTORCAD_RUNNER_DIR=str(self.root / 'doctor-runner'))
        procs = [subprocess.Popen(['bash', str(path), 'arm'], env=env, text=True,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
                 for path in (SCRIPT, doctor)]
        for proc in procs:
            out, _ = proc.communicate(timeout=30)
            self.assertEqual(proc.returncode, 0, out)
        cron = (self.root / 'cron').read_text()
        for tag in ('HIMMEL-SecurityAudit', 'HIMMEL-Doctor', 'HIMMEL-Other'):
            self.assertEqual(cron.count('# ' + tag), 1, cron)

    def runner_payload(self):
        primary = self.root / 'primary'
        payload = primary / 'scripts' / 'security' / 'security-audit-cadence.sh'
        payload.parent.mkdir(parents=True)
        payload.write_text('#!/bin/sh\nprintf "fixture run\\n"\nexit "${AUDIT_TEST_RC:-0}"\n')
        self.executable('git', '#!/bin/sh\nprintf "%s/primary/.git\\n" "$HOME"\n')

    # The real generated runner must preserve failure and expose it to cadence probes.
    def test_runner_status_contract(self):
        self.runner_payload()
        self.run_audit('arm', '--time', '09:00')
        runner = self.root / 'runner' / 'security-audit-cadence.sh'
        for rc in (0, 2):
            proc = subprocess.run(['bash', str(runner)], env=dict(self.env, AUDIT_TEST_RC=str(rc)),
                                  text=True, capture_output=True, timeout=20)
            self.assertEqual(proc.returncode, rc, proc.stdout + proc.stderr)
            self.assertEqual((self.root / 'runner' / 'last-run.log').read_text().splitlines()[-1],
                             f'[exit rc={rc}]')
            status = self.run_audit('status')
            self.assertRegex(status, r'^ARMED\s+HIMMEL-SecurityAudit \(cron: 00 09 \* \* 1\)')
            self.assertRegex(status, r'  run log\s+.* \(last write: \d{4}-\d\d-\d\d \d\d:\d\d\)')
            self.assertIn(f'last line: [exit rc={rc}]', status)
        entry = (self.root / 'cron').read_text()
        (self.root / 'cron').write_text(entry + entry)
        self.assertIn('[DUPLICATE: 2 cron entries]', self.run_audit('status'))
        (self.root / 'cron').write_text(entry + '  # ' + entry)
        status_paused_copy = self.run_audit('status')
        self.assertIn('ARMED', status_paused_copy)
        self.assertNotIn('DUPLICATE', status_paused_copy)
        (self.root / 'cron').write_text('  # ' + entry)
        self.assertIn('not armed', self.run_audit('status'))
        (self.root / 'cron').write_text(entry)

    # Installer probes must judge the real status, not an invented healthy fixture.
    def test_installer_cadence_probe(self):
        repo = SCRIPT.parents[2]
        manifest = json.loads((repo / 'scripts/install/manifest.json').read_text())
        item = next((row for row in manifest['items'] if row['id'] == 'cadence-runs-security-audit'), None)
        self.assertIsNotNone(item, 'registry cadence needs its installer probe')
        self.runner_payload()
        self.run_audit('arm')
        runner = self.root / 'runner' / 'security-audit-cadence.sh'
        code = '''const {runProbe} = require(process.argv[1]);
const item = JSON.parse(process.argv[2]);
console.log(JSON.stringify(runProbe(item, {repoRoot: process.argv[3], scope: 'user', env: process.env})));'''
        for rc, expected in ((0, 'present'), (2, 'degraded')):
            proc = subprocess.run(['bash', str(runner)], env=dict(self.env, AUDIT_TEST_RC=str(rc)),
                                  text=True, capture_output=True, timeout=20)
            self.assertEqual(proc.returncode, rc)
            result = subprocess.run(['node', '-e', code, str(repo / 'scripts/himmelctl/lib/probes.js'),
                                     json.dumps(item), str(repo)], env=self.env,
                                    text=True, capture_output=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stderr)
            actual = json.loads(result.stdout)
            self.assertEqual(actual['actual'], expected, actual)
            if rc:
                self.assertIn('failing', actual['detail'])

    # Schedule management must preserve unrelated cron entries and start unarmed.
    def test_schedule(self):
        self.assertIn('not armed', self.run_audit('status'))
        (self.root / 'cron').write_text('0 0 * * * /keep-this\n')
        self.run_audit('arm', '--dry-run')
        self.assertNotIn('HIMMEL-SecurityAudit', (self.root / 'cron').read_text())
        self.run_audit('arm')
        self.assertIn('ARMED', self.run_audit('status'))
        self.assertIn('/keep-this', (self.root / 'cron').read_text())
        self.run_audit('disarm')
        self.assertEqual((self.root / 'cron').read_text(), '0 0 * * * /keep-this\n')

unittest.main(verbosity=2)
PY
