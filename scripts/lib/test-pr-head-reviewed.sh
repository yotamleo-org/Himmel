#!/usr/bin/env bash
# Promise: lane publication requires both the review and the checked-out branch certificate after activation.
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
[ "$*" = "verify --branch topic --tip $(git rev-parse HEAD) --record-only" ] && [ -f .git/certificate ]
STUB
reviewed() { pr_head_reviewed "$PWD" "$PWD/.git" "$tip"; }
reviewed
touch .git/active
if reviewed; then echo "FAIL uncertified publication"; exit 1; fi
touch .git/certificate
reviewed
git checkout -q --detach
if reviewed; then echo "FAIL detached publication"; exit 1; fi
git remote set-url origin https://github.com/yotamleo-org/himmel-voice.git
reviewed
