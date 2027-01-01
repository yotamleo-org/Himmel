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
RM = 'scripts/config-ui/roadmap.ts'
LR = 'scripts/handover/launch-record.sh'
BP = 'scripts/vm/boat/boat-pool.sh'
OT = 'scripts/state/order-tables.mjs'
DF = '.github/ci-image/Dockerfile'
IP = 'scripts/machine-setup/installer-pins.sh'
CASES = {
 '13101': [('the page reads no proof lines', RM, 'return target || model ? { target: detached(', LINE),
           ('the page shows the default instead of the written target', RM, 'detached(target ?? "sandbox")', '"sandbox"'),
           ('the Jira tool has another default', 'scripts/jira/src/proof-meta.ts', "DEFAULT_PROOF_TARGET: ProofTarget = 'sandbox'", "DEFAULT_PROOF_TARGET: ProofTarget = 'container'")],
 '13191': [('the installer has no checksum for the pin', IP, '1.5.0:bun-linux-x64) echo', LINE),
           ('the CI image has another version', DF, 'ARG BUN_VERSION=1.5.0', 'ARG BUN_VERSION=1.4.5'),
           ('the CI image has another checksum', DF, 'ARG BUN_SHA256=a88270', 'ARG BUN_SHA256=b88270')],
 '14338': [('the installer has no checksum for the pin', IP, '1.5.0:bun-linux-x64) echo', LINE),
           ('the CI image has another version', DF, 'ARG BUN_VERSION=1.5.0', 'ARG BUN_VERSION=1.4.5'),
           ('the CI image has another checksum', DF, 'ARG BUN_SHA256=a88270', 'ARG BUN_SHA256=b88270')],
 '14152': [('no earlier record is looked at', LR, '|| logs+=("$log")', LINE),
           ('every number counts as taken', LR, 'session_id=t3:.* route_id=$route_id( |\\$)"', 'session_id=t3:.*"')],
 '14390': [("the branch's own ignore list is used", BP, '$SCRATCH/tree/.gitleaksignore" ] || mv', LINE),
           ('paid starts not yet rated do not count', 'scripts/vm/boat/lib/provider-instabox.sh', 'def unrated: [.starts.extraMonthUSD - rated, 0] | max;', 'def unrated: 0;'),
           ('a signal leaves the machine', BP, 'trap on_exit EXIT', ':')],
 '14470': [('the line with the words is gone', OT, 'return { stage: m?.[1].toLowerCase(), state:', LINE),
           ('NOBODY reads as running', OT, "NOBODY: 'open'", "NOBODY: 'running'"),
           ('NOBODY keeps its owner', 'scripts/state/import-work.mjs', "who: stage === 'nobody' ? '' : word(", "who: word(")],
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
sys.exit(bad > 0)
