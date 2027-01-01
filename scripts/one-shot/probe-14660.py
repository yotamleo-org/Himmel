"""Temporary: runs one proof as it is, then with its claim broken on purpose. Leaves with the next commit."""
import os, subprocess, sys, tempfile, time
n = sys.argv[1]
root = os.getcwd()
D = f'scripts/evidence/drivers/himmel/{n}.sh'
CD = '.codex/codex-hook-adapter.sh'
SC = 'scripts/eval/stability-scorecard.sh'
RR = 'scripts/evidence/rerun-drivers.sh'
PJ = 'controlplane/internal/memory/guardprompt/secretscan/patterns.json'
TS = 'scripts/lib/ticket-status.sh'
LINE = object()
RM = 'scripts/config-ui/roadmap.ts'
LR = 'scripts/handover/launch-record.sh'
BP = 'scripts/vm/boat/boat-pool.sh'
OT = 'scripts/state/order-tables.mjs'
DF = '.github/ci-image/Dockerfile'
IP = 'scripts/machine-setup/installer-pins.sh'
CASES = {
 '13010': [('the failed count is never raised', 'scripts/evidence/test-mutate-targets.sh', '    [[ $good -eq 1 ]] || failed=$((failed + 1))', '    :'),
           ('a safety proof points at no line', 'scripts/api-lane/testlib-claude-api.mjs', 'export const T = guardAcceptedScratchDir(', 'export const T = noSuchText('),
           ('an ordinary proof points at no line', 'scripts/cr/coderabbit-local.mjs', 'reapSnapshots(root, stateDir);', LINE),
           ('the check leaves one proof unread', 'scripts/evidence/test-mutate-targets.sh', '\n: > "$scratch/free"\n', '\necho scripts/evidence/drivers/himmel/12840.sh > "$scratch/free"\n')],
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
           ('a script does not parse', 'scripts/evidence/record.sh', None, 'if then'),
           ('the lint stops before it reads a file', 'scripts/lint/shell-lint.sh', '\nset -uo pipefail\n', '\nset -uo pipefail\ncase "${1:-}" in *sample.sh) ;; *) exit 1 ;; esac\n')],
 '13903': [('nothing is written', SC, 'crontab_locked_rmw "$bin" "$edit"', LINE),
           ('the write takes no lock', SC, 'crontab_locked_rmw "$bin" "$edit" "$@"', 'CRON_TAB="$("$bin" "$@" -l)"; "$edit" | "$bin" "$@" -')],
 '14230': [('the clock line after bash 5 falls through', CD, 'clock_ms="${t%???}"', LINE, 1),
           ('a refusal in the text is not seen', CD, '[[ $out =~ $deny_pattern ]] && is_deny=1 ;;', ': ;;'),
           ('text that only names a refusal is refused', CD, "deny_pattern='" + '"permissionDecision"[[:space:]]*:[[:space:]]*"deny"' + "'", "deny_pattern='" + '"permissionDecision"' + "'"),
           ('a refusal on two lines passes', CD, "deny_pattern='" + '"permissionDecision"[[:space:]]*:[[:space:]]*"deny"' + "'", "deny_pattern='" + '"permissionDecision"[ \t]*:[ \t]*"deny"' + "'"),
           ('date starts for every check', CD, '  split_end "$(ask_check)"', '  date >/dev/null; split_end "$(ask_check)"'),
           ('grep starts only for a refusal on two lines', CD, '[[ $out =~ $deny_pattern ]] && is_deny=1 ;;', '[[ $out != *:$' + "'\\n'" + '* ]] || echo x | grep -q x; [[ $out =~ $deny_pattern ]] && is_deny=1 ;;'),
           ('a refusal on two lines is missing in the log', CD, '\n  log_member\n', '\n  [[ $out == *:$' + "'\\n'" + '* ]] || log_member\n'),
           ('grep starts for every check', CD, '  split_end "$(ask_check)"', '  echo x | grep -q x; split_end "$(ask_check)"')],
 '14302': [('no warning', 'scripts/himmel-doctor.sh', 'emit WARN C45-qmd-refresh', LINE),
           ('a scheduled refresh warns too', 'scripts/himmel-doctor.sh', 'emit OK C45-qmd-refresh', 'emit WARN C45-qmd-refresh'),
           ('a commented-out line counts as scheduled', 'scripts/cadence-cron.sh', '!/^[[:space:]]*#/ && index($0, marker)', 'index($0, marker)')],
 '13101': [('the page reads no proof lines', RM, 'return target || model ? { target: detached(', LINE),
           ('the page shows the default instead of the written target', RM, 'detached(target ?? "sandbox")', '"sandbox"'),
           ('the Jira tool has another default', 'scripts/jira/src/proof-meta.ts', "DEFAULT_PROOF_TARGET: ProofTarget = 'sandbox'", "DEFAULT_PROOF_TARGET: ProofTarget = 'container'")],
 '13191': [('the installer has no checksum for the pin', IP, '1.5.0:bun-linux-x64) echo', LINE),
           ('the CI image has another version', DF, 'ARG BUN_VERSION=1.5.0', 'ARG BUN_VERSION=1.4.5'),
           ('the CI image has another checksum', DF, 'ARG BUN_SHA256=a88270', 'ARG BUN_SHA256=b88270')],
 '14338': [('the installer has no checksum for the pin', IP, '1.5.0:bun-linux-x64) echo', LINE),
           ('the CI image has another version', DF, 'ARG BUN_VERSION=1.5.0', 'ARG BUN_VERSION=1.4.5'),
           ('the CI image has another checksum', DF, 'ARG BUN_SHA256=a88270', 'ARG BUN_SHA256=b88270')],
 '13655': [('exit 2 is not a refusal', CD, '[ "$code" = "2" ] && is_deny=1', LINE),
           ('a refusal without a text is not named', CD, 'out="${script##*/} refused this call and gave no reason. Tell the chief."', 'out="refused"')],
 '14152': [('no earlier record is looked at', LR, "launch-record: to give that judge's GO", LINE, 1),
           ('every number counts as taken', LR, 'session_id=t3:.* route_id=$route_id( |\\$)"', 'session_id=t3:.*"')],
 '14390': [("the branch's own ignore list is used", BP, '$SCRATCH/tree/.gitleaksignore" ] || mv', LINE),
           ('paid starts not yet rated do not count', 'scripts/vm/boat/lib/provider-instabox.sh', 'def unrated: [.starts.extraMonthUSD - rated, 0] | max;', 'def unrated: 0;'),
           ('a signal leaves the machine', BP, 'trap on_exit EXIT', ':')],
 '14470': [('the line with the words is gone', 'scripts/state/import-work.mjs', 'next: cut(next, 220), where:', LINE),
           ('NOBODY reads as running', OT, "NOBODY: 'open'", "NOBODY: 'running'"),
           ('NOBODY keeps its owner', 'scripts/state/import-work.mjs', "who: stage === 'nobody' ? '' : word(", "who: word(")],
}
git = lambda *a: subprocess.run(['git', *a], check=True, capture_output=True, text=True).stdout.strip()
base = git('rev-parse', 'HEAD')
bad = 0
def say(ok, label, got, t=[time.time()]):
    global bad
    bad += not ok
    print(f"{'ok ' if ok else 'BAD'} {n} {label}: {got} ({time.time() - t[0]:.0f}s)", flush=True)
    t[0] = time.time()
def runner():
    r = subprocess.run(['bash', RR, '--driver', D, '--report-only'], capture_output=True, text=True)
    return ' '.join((r.stdout.splitlines() or [r.stderr[-300:]])[0].split('\t')[1:])
def direct(root=root):
    with tempfile.TemporaryDirectory() as t:
        os.makedirs(t + '/tmp')
        os.makedirs(t + '/home')
        r = subprocess.run(['env', f'TMPDIR={t}/tmp', f'HOME={t}/home', 'HIMMEL_POLICY_FOLLOWS_HOME=1', f'EVIDENCE_REPO={root}',
                            f'GIT_CONFIG_GLOBAL={t}/home/.gitconfig', 'GIT_AUTHOR_NAME=p', 'GIT_AUTHOR_EMAIL=p@invalid',
                            'GIT_COMMITTER_NAME=p', 'GIT_COMMITTER_EMAIL=p@invalid', 'bash', D],
                           capture_output=True, text=True, stdin=subprocess.DEVNULL, cwd=root)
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
    target = 'scripts/cr/coderabbit-local.mjs'
    def drop(top):
        text = open(f'{top}/{target}', encoding='utf-8').read()
        assert text.count('reapSnapshots(root, stateDir);') == 1
        open(f'{top}/{target}', 'w', encoding='utf-8').write(text.replace('reapSnapshots(root, stateDir);', ''))
    drop(root)
    got = direct()
    say('EVIDENCE-CLAIM fails' in got, 'an ordinary proof points at no line, not committed', got)
    restore()
    with tempfile.TemporaryDirectory() as plain:
        subprocess.run(['bash', '-c', 'git archive HEAD | tar -x -C "$1"', '_', plain], check=True)
        got = direct(plain)
        say(got == 'rc 0 EVIDENCE-CLAIM holds', 'as it is, in a tree without git', got)
        drop(plain)
        got = direct(plain)
        say('EVIDENCE-CLAIM fails' in got, 'an ordinary proof points at no line, in a tree without git', got)
sys.exit(bad > 0)
