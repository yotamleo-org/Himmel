#!/usr/bin/env bash
# evidence: the scratch cleanup lists old unused entries of the temp folder that running sessions share, and old test folders beside it; entries in use and names written by hand stay.
# verify: fix
# mutate: scripts/tmp-reap.sh::*) made_by_mktemp "$e" && disk_family_entry
# not-shown: a run with --apply, and real process lists (https://man7.org/linux/man-pages/man5/proc.5.html); this one says it is macOS and has stand-ins for ps and lsof
set -u

repo="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev13751.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
real="$(cd "$tmp" && pwd -P)" || fail "the scratch folder cannot be entered"
tmp="$real"
disk="$tmp/disk"; shared="$disk/session.t3-p"
mkdir -p "$shared/old" "$shared/open" "$shared/named" "$disk/prim.aB3xY9" "$disk/warden-review" "$tmp/empty" "$tmp/home" "$tmp/bin"
git init -q "$tmp/main" || fail "the fixture repository could not be made"
find "$disk" -mindepth 1 -exec touch -t 200001010000 {} +
printf '#!/bin/sh\necho "session TMPDIR=%s"\necho "tool TMPDIR=%s/named"\n' "$shared" "$shared" > "$tmp/bin/ps"
printf '#!/bin/sh\necho p1\necho "n%s/open/f"\n' "$shared" > "$tmp/bin/lsof"
chmod +x "$tmp/bin/ps" "$tmp/bin/lsof"

out="$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" HIMMEL_TMP_ROOT="$disk" TMP_REAP_PLATFORM=darwin TMP_REAP_REPO="$tmp/main" \
    TMP_REAP_TMP_ROOT="$tmp/empty" TMP_REAP_ARCHIVE_ROOT="$tmp/archive" TMP_REAP_STATUS_FILE="$tmp/status.json" TMP_REAP_T3_BIN="$tmp/none" \
    TMP_REAP_CRONTAB="$tmp/none" TMP_REAP_ATQ="$tmp/none" TMP_REAP_AT="$tmp/none" bash "$repo/scripts/tmp-reap.sh" --dry-run 2>&1)" || fail "the dry run did not finish"
printf '%s\n' "$out" | grep -F "$disk/" | sed "s|$tmp|<tmp>|g"

listed() { printf '%s\n' "$out" | grep -qF "REAP temp-root $1 ("; }
for e in "$shared/open" "$shared/named" "$disk/warden-review"; do
    ! listed "$e" || fail "${e#"$disk"/} is listed for deletion"
done
listed "$shared/old" || fail "an old unused entry of the shared folder is not listed"
listed "$disk/prim.aB3xY9" || fail "an old test folder is not listed"

echo "EVIDENCE-CLAIM holds"
