#!/usr/bin/env bash
# evidence: the handover commit holds only the handover files, and a file another session staged outside stays staged.
# not-shown: the real vault, a push, a merge in progress
# verify: fix
# mutate: scripts/handover/auto-commit.sh::_hp_collect_or_die _collect_commit_path diff
set -u

repo="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
w="$(mktemp -d "${TMPDIR:?}/ev-2491.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export GIT_AUTHOR_NAME=ci GIT_AUTHOR_EMAIL=ci GIT_COMMITTER_NAME=ci GIT_COMMITTER_EMAIL=ci
export GIT_AUTHOR_DATE='2000-01-01T00:00:00Z' GIT_COMMITTER_DATE='2000-01-01T00:00:00Z'

vault="$w/vault"
bail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
for d in "$w/code" "$vault"; do
    git init -q "$d" || bail "no scratch repository"
    git -C "$d" commit -q --allow-empty -m init || bail "no first commit"
done
mkdir -p "$vault/notes"
echo "another session's note" > "$vault/other.md"
git -C "$vault" add -- other.md
echo "a new note" > "$vault/notes/mine.md"

echo "1. a scratch vault with another session's file staged and one new handover file"
git -C "$vault" status --short | sed 's/^/   /'
echo "2. the handover commit"
(cd "$w/code" && HANDOVER_DIR="$vault/notes" bash "$repo/scripts/handover/auto-commit.sh" --no-push "ACME-1 a new note") 2>&1 | sed "s#$w#<scratch>#g; s/^/   /"
echo "3. what the commit holds, and what is still staged"
held="$(git -C "$vault" show --name-only --pretty=format: HEAD)"
staged="$(git -C "$vault" diff --cached --name-only)"
printf '   commit holds [ %s ]\n   still staged [ %s ]\n' "$(tr '\n' ' ' <<< "$held")" "$(tr '\n' ' ' <<< "$staged")"
[ "$held" = notes/mine.md ] || { echo "EVIDENCE-CLAIM fails: the commit holds more than the handover file"; exit 1; }
[ "$staged" = other.md ] || { echo "EVIDENCE-CLAIM fails: the other session's file is no longer staged"; exit 1; }
echo "EVIDENCE-CLAIM holds"
exit 0
