#!/usr/bin/env bash
# Promise: lane publication requires the record of the upload check for the checked-out branch, its title and its text.
set -Euo pipefail
trap 'exit 1' ERR
root=$(cd "$(dirname "$0")/../.." && pwd)
. "$root/scripts/lib/pr-head-reviewed.sh"
tmp=$(mktemp -d -t publish.XXXXXX) || exit 1
trap 'rm -rf "$tmp"' EXIT
export HIMMEL_REPO="$tmp/anchor"
mkdir -p "$HIMMEL_REPO/scripts/cr"
git init -q --bare -b main "$tmp/origin"
git clone -q "$tmp/origin" "$tmp/work"
cd "$tmp/work" || exit 1
git -c user.name=fixture -c user.email=fixture commit -qm base --allow-empty
git push -q origin main
git checkout -qb topic
tip=$(git rev-parse HEAD)
printf '{"kind":"avail","head":"%s","status":"ok"}\n' "$tip" > .git/cr-critic-scores.jsonl
cat > "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" <<'STUB'
if [ "$1" = active ]; then [ -f .git/active ] || exit 3; exit 0; fi
verify() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --branch) [ "$2" = topic ] || return 1; shift 2 ;;
            --tip) [ "$2" = "$(git rev-parse HEAD)" ] || return 1; shift 2 ;;
            --record-only) shift ;;
            --title-file) [ "$(cat "$2")" = "$(cat .git/certified-title 2>/dev/null)" ] || return 1; shift 2 ;; # read-sink-ok: test stub reads fixture title/body under scratch temp dir
            --body-file) [ "$(cat "$2")" = "$(cat .git/certified-body 2>/dev/null)" ] || return 1; shift 2 ;; # read-sink-ok: test stub reads fixture title/body under scratch temp dir
            *) return 1 ;;
        esac
    done
    [ -f .git/certificate ]
}
verify "${@:2}"
STUB
reviewed() { pr_head_reviewed "$PWD" "$PWD/.git" "$tip"; }
reviewed
touch .git/active
if reviewed; then echo "FAIL uncertified publication"; exit 1; fi
touch .git/certificate
reviewed
rm .git/cr-critic-scores.jsonl
reviewed || { echo "FAIL a checked branch without a review row"; exit 1; }
: > t.txt
: > b.md
pr_head_reviewed "$PWD" "$PWD/.git" "$tip" t.txt b.md || { echo "FAIL title and body files not passed to verify"; exit 1; }
printf 'changed\n' > t.txt
if pr_head_reviewed "$PWD" "$PWD/.git" "$tip" t.txt b.md; then echo "FAIL changed title certified on the new anchor"; exit 1; fi
: > t.txt
git checkout -q --detach
if reviewed; then echo "FAIL detached publication"; exit 1; fi
git remote set-url origin https://github.com/yotamleo-org/himmel-voice.git
reviewed
echo "PASS pr-head-reviewed"
