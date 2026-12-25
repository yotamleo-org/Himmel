#!/usr/bin/env bash
# evidence: the handover commit holds only the handover files, and a file another session staged outside stays staged.
# not-shown: the real vault, a push, a merge in progress
set -u

repo="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
w="$(mktemp -d "${TMPDIR:?}/ev-2491.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=t@example.invalid

vault="$w/vault"
bail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
for d in "$w/code" "$vault"; do
    git init -q "$d" || bail "no scratch repository"
    git -C "$d" commit -q --allow-empty -m init || bail "no first commit"
done
mkdir -p "$vault/handovers"
echo "another session's note" > "$vault/other.md"
git -C "$vault" add -- other.md
echo "own handover" > "$vault/handovers/own.md"

echo "1. a scratch vault with another session's file staged and one new handover file"
git -C "$vault" status --short | sed 's/^/   /'
echo "2. the handover commit"
(cd "$w/code" && HANDOVER_DIR="$vault/handovers" bash "$repo/scripts/handover/auto-commit.sh" --no-push "ACME-1 own handover") 2>&1 | sed "s#$w#<scratch>#g; s/^/   /"
echo "3. what the commit holds, and what is still staged"
held="$(git -C "$vault" show --name-only --pretty=format: HEAD)"
staged="$(git -C "$vault" diff --cached --name-only)"
printf '   commit: %s\n   staged: %s\n' "$(tr '\n' ' ' <<< "$held")" "$staged"
[ "$held" = handovers/own.md ] || { echo "EVIDENCE-CLAIM fails: the commit holds more than the handover file"; exit 1; }
[ "$staged" = other.md ] || { echo "EVIDENCE-CLAIM fails: the other session's file is no longer staged"; exit 1; }
echo "EVIDENCE-CLAIM holds"
exit 0
