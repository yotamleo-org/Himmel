"""Temporary: runs one proof as it is, then with its claim broken on purpose. Leaves with the next commit."""
import os, subprocess, sys, tempfile
n = sys.argv[1]
root = os.getcwd()
D = f'scripts/evidence/drivers/himmel/{n}.sh'
CD = '.codex/codex-hook-adapter.sh'
SC = 'scripts/eval/stability-scorecard.sh'
RR = 'scripts/evidence/rerun-drivers.sh'
PJ = 'controlplane/internal/memory/guardprompt/secretscan/patterns.json'
TS = 'scripts/lib/ticket-status.sh'
LINE = object()
CASES = {
 '13010': [('the failed count is never raised', 'scripts/evidence/test-mutate-targets.sh', '    [[ $good -eq 1 ]] || failed=$((failed + 1))', '    :'),
           ('one safety proof points at no line', 'scripts/evidence/drivers/himmel/13297.sh', 'export const T = guardAcceptedScratchDir(', 'export const T = noSuchText('),
           ('the runner does not hand on origin/main', RR, ' +refs/remotes/origin/main:refs/remotes/origin/main; then', ' HEAD; then')],
 '13024': [('the pattern line is gone', PJ, '{"name":"github","match":', LINE),
           ('the pattern takes 35 characters', PJ, 'gh[opusr]_[0-9A-Za-z]{36}', 'gh[opusr]_[0-9A-Za-z]{35}'),
           ('the pattern wants 37 characters', PJ, 'gh[opusr]_[0-9A-Za-z]{36}', 'gh[opusr]_[0-9A-Za-z]{37}')],
 '13127': [('a text target is not resolved', RR, 'line="$(MUT_VALUE=', LINE),
           ('a comment line passes as a target', RR, 'case "$path" in *.sh|*.py) body="${body%%#*}" ;; esac', ':'),
           ('a stopped driver is not called a timeout', RR, 'c_timeout=$((c_timeout + 1))', 'c_broken=$((c_broken + 1))')],
 '13297': [('the scratch folder guard line is gone', 'scripts/api-lane/testlib-claude-api.mjs', 'export const T = guardAcceptedScratchDir(', LINE),
           ('a case from the old file has another name', 'scripts/api-lane/claude-api-routing.test.mjs', "test('the launcher moves per-machine prompt sections", "test('the launcher moves some prompt sections"),
           ('the replaced case is gone', 'scripts/api-lane/claude-api-ledger.test.mjs', "test('a reading entered by hand does not add back a settlement that finished before it'", "test('something else'"),
           ('an empty part stays green', 'scripts/api-lane/test-claude-api.sh', 'registered no case in one of its files"; rc=1; fi', 'registered no case in one of its files"; fi')],
 '13423': [('the repository address is not cleaned', TS, '[ "$scp" -eq 0 ] || u=', LINE),
           ('an old form is back in a script that also has accepted findings', TS, None, 'probe_form() { s="${s//\\/\\//\\/}"; }'),
           ('an old form is back in a script without findings', 'scripts/evidence/record.sh', None, 'probe_form() { s="${s//\\/\\//\\/}"; }'),
           ('the lint stops before it reads a file', 'scripts/lint/shell-lint.sh', '\nset -uo pipefail\n', '\nset -uo pipefail\ncase "${1:-}" in *sample.sh) ;; *) exit 1 ;; esac\n')],
 '13903': [('nothing is written', SC, 'crontab_locked_rmw "$bin" "$edit"', LINE),
           ('the write takes no lock', SC, 'crontab_locked_rmw "$bin" "$edit" "$@"', 'CRON_TAB="$("$bin" "$@" -l)"; "$edit" | "$bin" "$@" -')],
 '14230': [('the clock line after bash 5 falls through', CD, 'clock_ms="${t%???}"', LINE, 1),
           ('a refusal in the text is not seen', CD, '[[ $out =~ $deny_pattern ]] && is_deny=1 ;;', ': ;;'),
           ('text that only names a refusal is refused', CD, "deny_pattern='" + '"permissionDecision"[[:space:]]*:[[:space:]]*"deny"' + "'", "deny_pattern='" + '"permissionDecision"' + "'"),
           ('a refusal on two lines passes', CD, "deny_pattern='" + '"permissionDecision"[[:space:]]*:[[:space:]]*"deny"' + "'", "deny_pattern='" + '"permissionDecision"[ \t]*:[ \t]*"deny"' + "'"),
           ('date starts for every check', CD, '  split_end "$(ask_check)"', '  date >/dev/null; split_end "$(ask_check)"'),
           ('grep starts for every check', CD, '  split_end "$(ask_check)"', '  echo x | grep -q x; split_end "$(ask_check)"')],
 '14302': [('no warning', 'scripts/himmel-doctor.sh', 'emit WARN C45-qmd-refresh', LINE),
           ('a scheduled refresh warns too', 'scripts/himmel-doctor.sh', 'emit OK C45-qmd-refresh', 'emit WARN C45-qmd-refresh'),
           ('a commented-out line counts as scheduled', 'scripts/cadence-cron.sh', '!/^[[:space:]]*#/ && index($0, marker)', 'index($0, marker)')],
}
git = lambda *a: subprocess.run(['git', *a], check=True, capture_output=True, text=True).stdout.strip()
base = git('rev-parse', 'HEAD')
bad = 0
def say(ok, label, got):
    global bad
    bad += not ok
    print(f"{'ok ' if ok else 'BAD'} {n} {label}: {got}", flush=True)
def runner():
    r = subprocess.run(['bash', RR, '--driver', D, '--report-only'], capture_output=True, text=True)
    return ' '.join((r.stdout.splitlines() or [r.stderr[-300:]])[0].split('\t')[1:])
def direct():
    with tempfile.TemporaryDirectory() as t:
        os.makedirs(t + '/tmp')
        os.makedirs(t + '/home')
        r = subprocess.run(['env', f'TMPDIR={t}/tmp', f'HOME={t}/home', 'HIMMEL_POLICY_FOLLOWS_HOME=1', f'EVIDENCE_REPO={root}',
                            f'GIT_CONFIG_GLOBAL={t}/home/.gitconfig', 'GIT_AUTHOR_NAME=p', 'GIT_AUTHOR_EMAIL=p@invalid',
                            'GIT_COMMITTER_NAME=p', 'GIT_COMMITTER_EMAIL=p@invalid', 'bash', D],
                           capture_output=True, text=True, stdin=subprocess.DEVNULL)
    claim = [x for x in r.stdout.splitlines() if x.startswith('EVIDENCE-CLAIM')]
    return f"rc {r.returncode} {claim[0] if claim else 'no claim line: ' + r.stderr[-300:]}"
def restore():
    git('reset', '-q', '--hard', base)
    git('clean', '-fdq')
got = runner()
say(got == 'holds rc 0', 'as it is, through the runner', got)
got = direct()
say(got == 'rc 0 EVIDENCE-CLAIM holds', 'as it is', got)
restore()
for case in CASES[n]:
    label, path, old, new = case[:4]
    offset = case[4] if len(case) > 4 else 0
    text = open(path, encoding='utf-8').read()
    if old is None:
        text += new + '\n'
    elif new is LINE:
        rows = text.split('\n')
        at = [i for i, x in enumerate(rows) if old in x]
        assert len(at) == 1, (path, old, at)
        rows[at[0] + offset] = ''
        text = '\n'.join(rows)
    else:
        assert text.count(old) == 1, (path, old, text.count(old))
        text = text.replace(old, new)
    open(path, 'w', encoding='utf-8').write(text)
    git('-c', 'user.name=probe', '-c', 'user.email=probe@invalid', 'commit', '-qam', 'broken on purpose')
    got = runner() if label.startswith('the runner') else direct()
    say('EVIDENCE-CLAIM fails' in got, label, got)
    restore()
if n == '13010':
    def suite():
        r = subprocess.run(['bash', 'scripts/evidence/test-rerun-drivers.sh'], capture_output=True, text=True)
        rows = [x for x in r.stdout.splitlines() if x.startswith('FAIL')]
        return f"rc {r.returncode} {' / '.join(rows)[:300]}"
    got = suite()
    say(got == 'rc 0 ', 'the test of the runner', got)
    _, path, old, new = CASES[n][2]
    text = open(path, encoding='utf-8').read()
    open(path, 'w', encoding='utf-8').write(text.replace(old, new))
    got = suite()
    say('FAIL origin/main on a branch' in got, 'the test of the runner, without origin/main handed on', got)
sys.exit(bad > 0)
