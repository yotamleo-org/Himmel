#!/usr/bin/env bash
# Promise: only private, intact proof for these exact inputs can verify.
set -Euo pipefail
trap 'exit 1' ERR
root=$(cd "$(dirname "$0")/../.." && pwd)
export TMPDIR=${TMPDIR:-$(python3 -I -c 'import tempfile; print(tempfile.gettempdir())')}
d=$(mktemp -d "$TMPDIR/receipt.XXXXXXXX") || exit 1
trap 'rm -rf "$d"' EXIT
cd "$d" || exit 1
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git init -q -b main
git config user.name test
export JIRA_PROJECT_KEY=HIMMEL
key=$JIRA_PROJECT_KEY-42
git config user.email test@example.org
echo base >README.md
git add .
git commit -qm base
git update-ref refs/remotes/origin/main HEAD
git switch -qc topic
mkdir docs
echo '{}' >docs/receipt.json
git add .
git commit -qm spoof
echo "feat: [$key] test proof" >.git/title
printf '## User summary\nPeople can check their work before review.\n## Release note\n- new: people can check their work before review\n## Ticket coverage\n- check: done\n## RED -> GREEN\nProof failed before the fix.\n' >.git/body
run() {
    local tool=ci/dev-contract.sh
    if [ "${1:-}" = --verify ]; then
        tool=lib/dev-receipt.sh
        shift
    fi
    bash "$root/scripts/$tool" --base "${base:-origin/main}" --head "$(git rev-parse HEAD)" --title-file .git/title --body-file .git/body "$@"
}
red() {
    if run --verify >.git/log 2>&1; then echo "unexpected pass: $1"; exit 1; fi
    grep -Ei 'receipt|changed|stale|private' .git/log || { cat .git/log; exit 1; }
    echo "RED $1"
}
red branch-json
test ! -e .git/dev-contract
run
run --verify
if run --head invalid; then exit 1; fi
run --verify
dir=.git/dev-contract
file=$dir/receipt.json
python3 -I - "$dir" "$file" <<'PY'
import os,sys
for p,m in zip(sys.argv[1:],(0o700,0o600)):
    assert os.stat(p).st_mode & 0o777 == m
PY
cp -p "$file" .git/save
printf ' ' >>"$file"
red tamper
rm "$file"
ln -s ../save "$file"
red symlink
rm "$file"
cp -p .git/save "$file"
chmod 644 "$file"
red public
chmod 600 "$file"
git update-ref refs/remotes/origin/other origin/main
base=origin/other red ref
git remote add origin https://example.invalid/other
red destination
run
git switch -qc other
red branch
git switch -q topic
printf '\n' >>.git/body
red body
run
echo "feat: [$key] revised proof" >.git/title
red title
run
git update-ref refs/remotes/origin/main HEAD
if run --verify; then echo 'accepted changed target'; exit 1; fi
git update-ref refs/remotes/origin/main HEAD^
run --verify
echo changed >>README.md
git commit -qam changed
red head
run
mv "$dir" .git/other
ln -s other "$dir"
red directory
echo 'PASS receipt integrity'
