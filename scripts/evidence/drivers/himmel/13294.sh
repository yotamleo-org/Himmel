#!/usr/bin/env bash
# evidence: the scratch cleanup keeps a ticket folder whose git worktree was registered through a link to the scratch root, and still lists a folder without a worktree.
# not-shown: worktree.sh prune, a macOS run, or a cleanup with --apply; git records a worktree by the path it was given (https://git-scm.com/docs/git-worktree#_details)
# verify: fix
# mutate: scripts/tmp-reap.sh::(cd "$w" 2>/dev/null && pwd -P) || :
set -u

repo="${EVIDENCE_REPO:-$PWD}"

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev13294.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd -P)"
disk="$tmp/disk"; link="$tmp/link"; main="$tmp/main"
project=HIMMEL # env-literal-ok: the cleanup under test matches this folder prefix
mkdir -p "$disk" "$tmp/empty" "$tmp/home"
ln -s "$disk" "$link"

git init -q "$main" || fail "the fixture repository could not be made"
git -C "$main" -c user.email=fixture -c user.name=fixture -c commit.gpgsign=false commit -q --allow-empty -m x || fail "the fixture commit failed"
git -C "$main" remote add origin "$main" || fail "the fixture origin could not be added"
mkdir "$tmp/bin"; printf '#!/bin/sh\necho "[]"\n' > "$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
for n in 9001 9002; do
    mkdir "$disk/$project-$n"
    git -C "$main" worktree add -q --detach "$disk/$project-$n/wt" || fail "the fixture worktree could not be added"
done
mkdir "$disk/$project-9003"
printf '%s/wt/.git\n' "$link/$project-9001" > "$(git -C "$disk/$project-9001/wt" rev-parse --absolute-git-dir)/gitdir"
git -C "$main" worktree list --porcelain | grep -qxF "worktree $link/$project-9001/wt" || fail "git does not list the fixture worktree through the link"
find "$disk" -mindepth 1 -exec touch -t 200001010000 {} +

out="$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" HIMMEL_TMP_ROOT="$link" TMP_REAP_REPO="$main" TMP_REAP_TMP_ROOT="$tmp/empty" TMP_REAP_ARCHIVE_ROOT="$tmp/archive" \
    TMP_REAP_STATUS_FILE="$tmp/status.json" TMP_REAP_T3_BIN="$tmp/none" TMP_REAP_CRONTAB="$tmp/none" TMP_REAP_ATQ="$tmp/none" TMP_REAP_AT="$tmp/none" \
    bash "$repo/scripts/tmp-reap.sh" --dry-run 2>&1)" || fail "the dry run did not finish"
printf '%s\n' "$out" | grep -F "$disk/$project-" | sed "s|$tmp|<tmp>|g"

verdict() { printf '%s\n' "$out" | grep -qF "$1 temp-root $disk/$project-$2 ("; }
verdict REAP 9003 || fail "the folder without a worktree is not listed for deletion"
verdict KEEP 9002 || fail "the worktree registered by its real path is not kept"
verdict KEEP 9001 || fail "the worktree registered through the link is listed for deletion"

echo "EVIDENCE-CLAIM holds"
