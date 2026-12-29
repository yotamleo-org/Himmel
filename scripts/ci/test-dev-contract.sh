#!/usr/bin/env bash
# Promise: required checks run against the proposed head even when branch tools lie.
# shellcheck disable=SC2016
set -Euo pipefail
trap 'exit 1' ERR
root=$(cd "$(dirname "$0")/../.." && pwd)
export TMPDIR=${TMPDIR:-$(python3 -I -c 'import tempfile; print(tempfile.gettempdir())')}
d=$(mktemp -d "$TMPDIR/contract.XXXXXXXX") || exit 1
trap 'rm -rf "$d"' EXIT
a=$d/anchor
mkdir -p "$a/scripts"/{ci,lib,lint,cr,hooks,verify,evidence}
for f in evidence/{required.sh,secret-scan.mjs,verify.py} ci/{dev-contract,verify-pr-evidence,check-pr-body-local,check-host-file-read-sinks,check-test-ratchet}.sh verify/paths.tsv lib/{dev-receipt,go-gate,jira-project,himmel-tmp,project-mode,load-dotenv,attest-trailers,check-pr-title,ticket-id-internal,review-default-base}.sh lib/pr_{remainder,user_summary}.py hooks/check-commit-msg.sh lint/{check-no-tmp-literal.sh,no-tmp-literal-allow.tsv} cr/pr-check-context.sh; do
    cp "$root/scripts/$f" "$a/scripts/$f"
done
policy=marketplace/plugins/himmel-ops/scripts
mkdir -p "$a/$policy"
cp "$root/$policy"/ticket-policy{,-cli}.mjs "$a/$policy/"
export HIMMEL_JIRA_MIRROR=$d
shim=$d/shim
mkdir "$shim"
if [ "$(uname -s)" != Linux ]; then
    printf '#!/bin/sh\necho Linux\n' >"$shim/uname"
fi
if ! command -v bwrap >/dev/null 2>&1 || [ "$(uname -s)" != Linux ]; then
    cat >"$shim/bwrap" <<'STUB'
#!/usr/bin/env python3
import argparse, os
from pathlib import Path

parser = argparse.ArgumentParser(add_help=False, allow_abbrev=False)
for flag in ('--die-with-parent', '--unshare-all', '--new-session', '--clearenv'):
    parser.add_argument(flag, action='store_true', required=True)
for flag in ('--setenv', '--ro-bind', '--bind'):
    parser.add_argument(flag, nargs=2, action='append', default=[])
for flag, target in (('--proc', '/proc'), ('--dev', '/dev'), ('--chdir', '/repo')):
    parser.add_argument(flag, choices=[target], required=True)
parser.add_argument('command', nargs='*')
args = parser.parse_args()
scripts = Path(__file__).resolve().parents[1] / 'anchor/scripts'
anchors = [Path(src).resolve() for src, dst in args.ro_bind if dst == '/anchor/scripts']
if anchors != [scripts] or not any(dst == '/repo' for _, dst in args.ro_bind):
    parser.error('expected read-only fixture scripts and repository')
if len(args.bind) != 1 or args.bind[0][1] != '/out' or not Path(args.bind[0][0]).is_dir():
    parser.error('expected one writable output directory')
cmd = args.command
if len(cmd) != 7 or cmd[:2] != ['node', '/anchor/scripts/verify/t3-registration.mjs'] or cmd[-1] != '/out':
    parser.error('expected the registration fixture')
os.execvp('node', ['node', str(scripts / 'verify/t3-registration.mjs'), *cmd[2:-1], args.bind[0][0]])
STUB
fi
if ! command -v flock >/dev/null 2>&1; then
    printf '#!/usr/bin/env python3\nimport fcntl, sys\na = sys.argv[1:]\nwhile a and a[0].startswith("-"):\n    a = a[2:] if a[0] == "-w" else a[1:]\nfcntl.flock(int(a[0]), fcntl.LOCK_EX)\n' >"$shim/flock"
fi
if [ "$(uname -s)" != Linux ]; then
    printf '#!/bin/sh\nif [ "$1" = -f ] && [ "$2" = -c ] && [ "$3" = %%T ]; then echo apfs; exit 0; fi\nexec /usr/bin/stat "$@"\n' >"$shim/stat"
fi
for s in "$shim"/*; do if [ -e "$s" ]; then chmod +x "$s"; fi; done
export PATH="$shim:$PATH"
echo "echo test-billed-optin: all passed" >"$a/scripts/ci/test-billed-optin.sh"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git init -q -b main "$d/repo"
cd "$d/repo" || exit 1
git config user.name test
export JIRA_PROJECT_KEY=HIMMEL
key=$JIRA_PROJECT_KEY-42
git init -q -b main "$a"
printf '## Proof\nCheck the feature\n' >"$d/$key.md"
printf '[ "${1:-}" != --print-header ] || exec bash "%s" --print-header "$2"\nexit 1\n' "$root/scripts/evidence/record.sh" >"$a/scripts/evidence/record.sh"
git config user.email test@example.org
commit() { git add .; git commit -qm change; }
echo base > README.md
commit
git update-ref refs/remotes/origin/main HEAD
git switch -qc topic
title=$d/title
body=$d/body
printf 'feat: [%s] check details\n' "$key" >"$title"
printf '## User summary\nAuthors see missing proof before submitting a request.\n## Ticket coverage\n- lint: done\n## RED -> GREEN\nCaught missing proof.\n' >"$d/good"
cp "$d/good" "$body"
run() {
    bash "$a/scripts/ci/dev-contract.sh" --base "${base:-origin/main}" --head "$(git rev-parse HEAD)" --title-file "$title" --body-file "$body" "$@"
}
red() {
    if run "${@:2}" >"$d/log" 2>&1; then echo "unexpected pass for $1"; exit 1; fi
    grep -Ei "$1" "$d/log" || { cat "$d/log"; exit 1; }
    echo "RED $1"
}
red 'empty|scope'
echo topic >>README.md
commit
run
run --verify
mv "$d/$key.md" "$d/first"
touch '   '
commit
red 'unknown scope'
rm '   '
commit
mv "$d/first" "$d/$key.md"
printf 'feat: [%s] [%s-43] check both\n' "$key" "$JIRA_PROJECT_KEY" >"$title"
red 'policy.*mirror'
mv "$d/$key.md" "$d/first"
red 'policy.*mirror'
mv "$d/first" "$d/$key.md"
cp "$d/$key.md" "$d/$JIRA_PROJECT_KEY-43.md"
run
printf 'feat: [%s] check details\n' "$key" >"$title"
run
echo '# policy' >>"$a/scripts/lint/no-tmp-literal-allow.tsv"
red stale --verify
run
echo '# tool' >>"$a/scripts/lib/pr_remainder.py"
red stale --verify
echo dirty >dirty
red clean
rm dirty
base=origin/unknown red 'resolve|unknown'
title=$d/good red title
tail -n +3 "$d/good" >"$body"
red 'User summary'
cp "$d/good" "$body"
echo TODO >>"$body"
red placeholder
sed '/^- lint/d' "$d/good" >"$body"
red coverage
sed "s/: done/: deferred -> $key/" "$d/good" >"$body"
red remainder
cp "$d/good" "$body"
printf '## DoD\n- second item\n' >"$d/ticket"
red 'second item' --ticket-file "$d/ticket"
mkdir -p scripts/{ci,himmelctl,cr}
echo 'exit 0' >scripts/ci/check-host-file-read-sinks.sh
cp "$root/scripts/ci/test-check-host-file-read-sinks-fixtures/flag-argv-cat.fixture" bad.sh
commit
red allowlist
echo 'exit 0' >test-new.sh
rm bad.sh
commit
red Promise
rm test-new.sh
printf 'echo /%s/file\n' tmp >scripts/ci/path.sh
commit
red 'literal'
git update-ref refs/remotes/origin/stack HEAD
git switch -qc stacked
echo extra >>README.md
commit
base=origin/stack
run
run --verify
mkdir -p scripts/evidence/drivers/himmel
driver=scripts/evidence/drivers/himmel/42.sh
printf '# evidence: feature\n# not-shown: production\n# verify: fix\n# mutate: feature.sh:1\nexit 99\n' >"$driver"
echo 'echo new' >feature.sh
echo 'exit 99' >scripts/ci/verify-pr-evidence.sh
commit
printf '## DoD\n- lint\n## Proof\nEvidence: before-after\n' >"$d/ticket"
cp "$d/$key.md" "$d/saved"
printf '## Proof\nEvidence: none (class: host-tool; paths: scripts/, feature.sh) — requires a host service\n' >"$d/$key.md"
run
red 'policy.*ticket' --ticket-file "$d/ticket"
mv "$d/$key.md" "$d/$JIRA_PROJECT_KEY-43.md"
mv "$d/saved" "$d/$key.md"
touch .git/dev-contract/sentinel
export DEV_CONTRACT_PRIVATE_SENTINEL=private
cat >"$a/scripts/evidence/record.sh" <<'STUB'
set -eu
[ "${1:-}" != --print-header ] || exec bash @REAL@ --print-header "$2"
test "$PWD" = "$(git rev-parse --show-toplevel)"
test ! -e "$(git rev-parse --absolute-git-dir)/dev-contract/sentinel"
test -z "${DEV_CONTRACT_PRIVATE_SENTINEL:-}"
test ! -e scripts/evidence/drivers/himmel/42.sh
git cat-file -e "$8^{commit}"
test "$1" = --mode && test "$2" = verify || exit 4
python3 -I - "$@" <<'PYTHON'
import hashlib, json, subprocess, sys
from pathlib import Path
opts = dict(zip(sys.argv[1::2], sys.argv[2::2]))
out = Path(opts['--out'])
(out / 'frames').mkdir(parents=True, exist_ok=True)
for name in ('transcript.txt','final.txt','frames/00001.txt'):
    (out / name).write_text('feature.sh')
opened = subprocess.check_output(['git', 'ls-tree', '-r', '--name-only', opts['--ref']])
(out / 'opened.txt').write_bytes(opened)
path = 'scripts/evidence/drivers/himmel/42.sh'
blob = subprocess.check_output(['git', 'rev-parse', opts['--driver-ref'] + ':' + path], text=True).strip()
data = dict(mode='verify', sandbox='bwrap', test=False, side=opts['--side'], ref=opts['--ref'],
            driver_blob=blob, opened_sha256=hashlib.sha256(opened).hexdigest(),
            exit=int(opts['--expect'] == 'fails'), claim=opts['--expect'])
(out / 'side.json').write_text(json.dumps(data))
PYTHON
STUB
sed "s|@REAL@|$root/scripts/evidence/record.sh|" "$a/scripts/evidence/record.sh" >"$d/record-stub"
mv "$d/record-stub" "$a/scripts/evidence/record.sh"
printf 'feat: [%s-43] [%s] check both\n' "$JIRA_PROJECT_KEY" "$key" >"$title"
mkdir "$d/drafts"
cp "$d/ticket" "$d/drafts/$key.md"
run --ticket-file "$d/drafts/$key.md"
run --verify --ticket-file "$d/drafts/$key.md"
printf '%s\n' '---' 'type: Task' "key: \"$key\"" '---' >"$d/draft"
cat "$d/ticket" >>"$d/draft"
run --ticket-file "$d/draft"
cp "$d/ticket" "$d/drafts/$JIRA_PROJECT_KEY-43.md"
red 'policy.*ticket' --ticket-file "$d/drafts/$JIRA_PROJECT_KEY-43.md"
printf 'feat: [%s] check details\n' "$key" >"$title"
run
run --verify
cp "$driver" "$d/fix-driver"
printf '# evidence: feature\n# not-shown: production\n# verify: refactor\n# mutate: feature.sh:1\n# mutate: scripts/ci/verify-pr-evidence.sh::exit 99\nexit 99\n' >"$driver"
commit
printf 'refactor: [%s] check details\n' "$key" >"$title"
run
run --verify
cp "$d/fix-driver" "$driver"
commit
printf 'feat: [%s] check details\n' "$key" >"$title"
run
cp "$a/scripts/ci/verify-pr-evidence.sh" "$d/original"
sed "s/report\['tickets'\] = tickets/&; tickets[keys[0]]['reason'] = 'wrong'/" "$d/original" >"$a/scripts/ci/verify-pr-evidence.sh"
red 'invalid.*verify-pr-evidence'
mv "$d/original" "$a/scripts/ci/verify-pr-evidence.sh"
run
echo '# revision' >>"$driver"
commit
red 'incomplete receipt|stale' --verify
run
echo 'New Proof' >>"$d/$key.md"
red stale --verify
mv "$d/$key.md" "$d/mirror"
red policy
mv "$d/mirror" "$d/$key.md"
cp "$driver" "$d/with-control"
sed '/^# mutate:/d' "$d/with-control" >"$driver"
commit
red 'control.*no # mutate'
mv "$d/with-control" "$driver"
commit
cp "$a/scripts/evidence/record.sh" "$d/record"
echo 'echo EVIDENCE-REFUSED no-sandbox-available >&2; exit 2' >"$a/scripts/evidence/record.sh"
red 'tool.*no-sandbox'
grep -q '"category":"tool"' .git/dev-contract/failed-rehearsal.json
mv "$d/record" "$a/scripts/evidence/record.sh"
echo 'spawn("bash")' >scripts/himmelctl/sample.js
commit
red 'pending.*run-hook-with-bash'
node_suite=$a/scripts/hooks/run-hook-with-bash.test.mjs
echo 'console.log("DEFERRED")' >"$node_suite"
red deferred
echo 'console.log("SKIP")' >"$node_suite"
red skip
printf '%s\n' 'console.log("    ok 1 - nested # SKIP disabled\nok 1 - no covered call site spawns\n# skipped 1")' >"$node_suite"
red 'skipped Bash'
echo 'process.exit(124)' >"$node_suite"
red 'timeout|124'
cp "$root/scripts/hooks/run-hook-with-bash.test.mjs" "$node_suite"
cp -R "$root/scripts/hooks/." "$a/scripts/hooks/"
cp -R "$root/scripts/lib/." "$a/scripts/lib/"
git update-index --assume-unchanged scripts/himmelctl/sample.js
echo 'const ok = true' >scripts/himmelctl/sample.js
red 'RESOLVED bash'
git update-index --no-assume-unchanged scripts/himmelctl/sample.js
echo '# changed' >scripts/cr/pr-check-context.sh
commit
red 'pending.*test-cr-guarded-closure'
cp "$root/scripts/cr/test-cr-guarded-closure.sh" "$a/scripts/cr/"
red 'cr_guarded|closure.*failed'
echo 'echo test-cr-guarded-closure: 1 passed, fail=0' >"$a/scripts/cr/test-cr-guarded-closure.sh"
run
run --verify
cp "$a/scripts/ci/verify-pr-evidence.sh" "$d/producer"
sed 's/^set -uo pipefail$/exit 9/' "$d/producer" >"$a/scripts/ci/verify-pr-evidence.sh"
red 'exit 9'
red 'No such file.*dev-contract/key' --verify
rm "$a/scripts/ci/verify-pr-evidence.sh"
red 'pending.*verify-pr-evidence'
mkdir -p scripts/lanes
echo '{}' >scripts/lanes/lanes.json
commit
red 'pending.*t3-registration'
cp "$d/producer" "$a/scripts/ci/verify-pr-evidence.sh"
cat >"$a/scripts/verify/t3-registration.mjs" <<'STUB'
import {writeFileSync} from 'node:fs';
const [required, flag, head, out, dir] = process.argv.slice(2);
if (required !== '--required' || flag !== '--head' || out !== '--out') process.exit(2);
writeFileSync(dir + '/receipt.json', JSON.stringify({
  head, status:'passed', negative_restart:false, ids:['codex_design', 'codex_creative'],
  build_hash:'a'.repeat(64), settings_hash:'b'.repeat(64)
}));
STUB
red 'invalid.*registration'
sed 's/negative_restart:false/negative_restart:true/' "$a/scripts/verify/t3-registration.mjs" >"$d/valid"
mv "$d/valid" "$a/scripts/verify/t3-registration.mjs"
run
run --verify
git clone -q --shared . "$d/borrowed"
git -C "$d/borrowed" update-ref refs/remotes/origin/stack "$(git rev-parse origin/stack)"
(cd "$d/borrowed" && run && run --verify) || exit 1
echo '{}' >package.json
commit
red 'pending.*test-check-manifest-coverage'
echo 'PASS contract'
