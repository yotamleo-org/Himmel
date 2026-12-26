#!/usr/bin/env bash
# evidence: the scratch cleanup keeps an entry of the temp folder that T3 sessions share for a day after its last change, and while it holds a registered worktree; an older one that nothing uses is still listed.
# verify: fix
# mutate: scripts/tmp-reap.sh::else disk_family_entry "$k" "$DISK_SESSION_IDLE_MIN"; fi
# not-shown: a run with --apply, the warning about a growing pile, macOS, and entries held by a running process (https://man7.org/linux/man-pages/man5/proc.5.html)
set -u

repo="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev13751.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
real="$(cd "$tmp" && pwd -P)" || fail "the scratch folder cannot be entered"
tmp="$real"
disk="$tmp/disk"; main="$tmp/main"; shared="$disk/session.t3-p"
mkdir -p "$shared/old" "$shared/day" "$shared/tree" "$tmp/empty" "$tmp/home"
git init -q "$main" || fail "the fixture repository could not be made"
git -C "$main" -c user.email=fixture -c user.name=fixture -c commit.gpgsign=false commit -q --allow-empty -m x || fail "the fixture commit failed"
git -C "$main" worktree add -q --detach "$shared/tree/wt" || fail "the fixture worktree could not be added"
find "$disk" -mindepth 1 -exec touch -t 200001010000 {} +
day="$(date -v-23H +%Y%m%d%H%M 2>/dev/null || date -d '23 hours ago' +%Y%m%d%H%M)" || fail "the time could not be worked out"
touch -t "$day" "$shared/day" || fail "the fixture time could not be set"

out="$(HOME="$tmp/home" HIMMEL_TMP_ROOT="$disk" TMP_REAP_REPO="$main" TMP_REAP_TMP_ROOT="$tmp/empty" TMP_REAP_ARCHIVE_ROOT="$tmp/archive" \
    TMP_REAP_STATUS_FILE="$tmp/status.json" TMP_REAP_T3_BIN="$tmp/none" TMP_REAP_CRONTAB="$tmp/none" TMP_REAP_ATQ="$tmp/none" TMP_REAP_AT="$tmp/none" \
    bash "$repo/scripts/tmp-reap.sh" --dry-run 2>&1)" || fail "the dry run did not finish"
printf '%s\n' "$out" | grep -F "$disk/" | sed "s|$tmp|<tmp>|g"

verdict() { printf '%s\n' "$out" | grep -qF "$1 temp-root $shared/$2 ("; }
verdict REAP old || fail "an old entry that nothing uses is not listed for deletion"
verdict KEEP day || fail "an entry changed 23 hours ago is listed for deletion"
verdict KEEP tree || fail "an entry that holds a registered worktree is listed for deletion"

echo "EVIDENCE-CLAIM holds"
