#!/usr/bin/env bash
# evidence: the scratch cleanup lists old test folders and dead codex shims right in the himmel temp root; a folder such as warden-review, a file of somebody else, working shims, entries of a session folder in use and every entry of a T3 shared folder stay.
# verify: fix
# feature: housekeeping
# mutate: scripts/tmp-reap.sh::worktree_from_outside "$e"::+1
# not-shown: a run with --apply, and real process lists (https://man7.org/linux/man-pages/man5/proc.5.html); this one says it is macOS and has stand-ins for ps and lsof
set -u

repo="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev13857.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
real="$(cd "$tmp" && pwd -P)" || fail "the scratch folder cannot be entered"
tmp="$real"
disk="$tmp/disk"; shared="$disk/session.plain"
mkdir -p "$shared/prim.aB3xY9" "$disk/prim.aB3xY9" "$disk/warden-review" "$disk/codex-shim-1" "$disk/codex-shim-2" "$tmp/empty" "$tmp/home" "$tmp/bin" || fail "the fixture folders could not be made"
chmod 700 "$shared/prim.aB3xY9" "$disk/prim.aB3xY9" "$disk/warden-review" || fail "the fixture modes could not be set"
: > "$disk/notes.txt" || fail "the fixture file could not be made"
ln -s "$tmp/gone" "$disk/codex-shim-1/codex" || fail "the dead link could not be made"
ln -s "$tmp/bin/ps" "$disk/codex-shim-2/codex" || fail "the working link could not be made"
mkdir -p "$disk/session.t3-x/prim.aB3xY9" || fail "the shared fixture could not be made"
git init -q "$tmp/main" || fail "the fixture repository could not be made"
printf '#!/bin/sh\necho "session TMPDIR=%s"\n' "$shared" > "$tmp/bin/ps"
printf '#!/bin/sh\necho p1\necho n/usr/lib/x\n' > "$tmp/bin/lsof"
chmod +x "$tmp/bin/ps" "$tmp/bin/lsof"
find "$disk" -mindepth 1 -exec touch -h -t 200001010000 {} + || fail "the fixtures could not be aged"

out="$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" HIMMEL_TMP_ROOT="$disk" TMP_REAP_PLATFORM=darwin TMP_REAP_REPO="$tmp/main" \
    TMP_REAP_TMP_ROOT="$tmp/empty" TMP_REAP_ARCHIVE_ROOT="$tmp/archive" TMP_REAP_STATUS_FILE="$tmp/status.json" TMP_REAP_T3_BIN="$tmp/none" \
    TMP_REAP_CRONTAB="$tmp/none" TMP_REAP_ATQ="$tmp/none" TMP_REAP_AT="$tmp/none" bash "$repo/scripts/tmp-reap.sh" --dry-run 2>&1)" || fail "the dry run did not finish"
printf '%s\n' "$out" | grep -F "$disk/" | sed "s|$tmp|<tmp>|g"

listed() { printf '%s\n' "$out" | grep -qF "REAP temp-root $1 ("; }
for e in "$shared/prim.aB3xY9" "$disk/warden-review" "$disk/notes.txt" "$disk/codex-shim-2"; do
    ! listed "$e" || fail "${e#"$disk"/} is listed for deletion"
done
listed "$disk/prim.aB3xY9" || fail "an old test folder is not listed"
listed "$disk/codex-shim-1" || fail "a shim whose link leads nowhere is not listed"

! printf '%s\n' "$out" | grep -qF "REAP temp-root $disk/session.t3-x/" || fail "an entry of a T3 shared folder is listed for deletion"

echo "EVIDENCE-CLAIM holds"
