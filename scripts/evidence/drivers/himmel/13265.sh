#!/usr/bin/env bash
# evidence: the scratch cleanup keeps a ticket's quiet folder while a branch has its number, and still lists one whose number nothing has.
# verify: fix
# mutate: scripts/tmp-reap.sh::if [ "${3:-}" = family ] && ticket_held "$1"; then
# not-shown: a real answer from GitHub about open PRs (https://cli.github.com/manual/gh_pr_list), a run with --apply, and macOS
set -u

repo="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev13265.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
real="$(cd "$tmp" && pwd -P)" || fail "the scratch folder cannot be entered"
tmp="$real"
disk="$tmp/disk"; main="$tmp/main"
project=HIMMEL # env-literal-ok: the cleanup under test matches this folder prefix
mkdir -p "$disk/$project-9001" "$disk/$project-9002" "$tmp/empty" "$tmp/home" "$tmp/bin" || fail "the fixture folders could not be made"
echo work > "$disk/$project-9001/work.bundle" || fail "the fixture bundle could not be written"

git init -q "$main" || fail "the fixture repository could not be made"
git -C "$main" -c user.email=fixture -c user.name=fixture -c commit.gpgsign=false commit -q --allow-empty -m x || fail "the fixture commit failed"
git -C "$main" remote add origin "$main" || fail "the fixture origin could not be added"
git -C "$main" branch "fix/$project-9001-topic" || fail "the fixture branch could not be made"
printf '#!/bin/sh\necho "[]"\n' > "$tmp/bin/gh"
chmod +x "$tmp/bin/gh"
find "$disk" -mindepth 1 -exec touch -t 200001010000 {} +

out="$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" HIMMEL_TMP_ROOT="$disk" TMP_REAP_REPO="$main" TMP_REAP_TMP_ROOT="$tmp/empty" TMP_REAP_ARCHIVE_ROOT="$tmp/archive" \
    TMP_REAP_STATUS_FILE="$tmp/status.json" TMP_REAP_T3_BIN="$tmp/none" TMP_REAP_CRONTAB="$tmp/none" TMP_REAP_ATQ="$tmp/none" TMP_REAP_AT="$tmp/none" \
    bash "$repo/scripts/tmp-reap.sh" --dry-run 2>&1)" || fail "the dry run did not finish"
printf '%s\n' "$out" | grep -F "$disk/$project-" | sed "s|$tmp|<tmp>|g"

verdict() { printf '%s\n' "$out" | grep -qF "$1 temp-root $disk/$project-$2 ("; }
verdict REAP 9002 || fail "the folder whose number nothing has is not listed for deletion"
verdict KEEP 9001 || fail "the folder with a bundle is listed for deletion while its branch exists"

echo "EVIDENCE-CLAIM holds"
