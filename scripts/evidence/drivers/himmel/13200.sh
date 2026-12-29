#!/usr/bin/env bash
# evidence: the doctor ages a clip from a bare-epoch telegram_ts, and the thread backfill reports that a checked single post leaves the thread queue while a failed check does not.
# verify: fix
# mutate: scripts/lib/doctor-luna-checks.sh::ts=$((10#$stamp))
# not-shown: the applied frontmatter write (needs https://github.com/nodeca/js-yaml), a nightly run of the backfill and macOS
set -u

tmp="$(mktemp -d "${TMPDIR:?}/ev-13200.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" HIMMEL_STATE_DIR="$tmp/state" LUNA_STATE_DIR="$tmp/luna-state"
mkdir -p "$HOME" "$tmp/doctor/Clippings" "$tmp/x/Clippings"
printf '#!/bin/sh\necho "00 02 * * * x # HIMMEL-Pipeline-Harvest"\n' > "$tmp/crontab"
chmod +x "$tmp/crontab"; export PIPELINE_CRONTAB="$tmp/crontab"
bad=""

echo "1. a clip sent one hour ago, stamped with a bare epoch, in an older file"
now=1800000000
printf -- '---\ntelegram_ts: %s\nneeds_thread: true\n---\nbody\n' "$((now - 3600))" > "$tmp/doctor/Clippings/a.md"
line="$(HIMMEL_DOCTOR_NOW=$now LUNA_VAULT_PATH="$tmp/doctor" bash scripts/himmel-doctor.sh --only C136 --no-color --root "$PWD" 2>&1 | grep C136-)"
echo "   $line (want an OK line with a 1h wait)"
case "$line" in "OK "*"wait 1h"*) ;; *) bad="$bad epoch-misread" ;; esac

printf -- '---\nsource: https://x.com/solo/status/81\nneeds_thread: true\n---\n## The Idea\nonly post\n' > "$tmp/x/Clippings/a.md"
printf '{"status":"error"}' > "$tmp/scrapling.json"
backfill() { FXT_SCRAPLING_FIXTURE="$tmp/scrapling.json" FXT_THREAD_FIXTURE="$tmp/thread.json" node marketplace/plugins/obsidian-triage/tools/x-thread-backfill.mjs --vault "$tmp/x" 2>/dev/null; }

echo "2. a flagged clip whose post has no continuation"
printf '{"code":200,"thread":[{"id":"81","author":{"screen_name":"solo"},"text":"only post"}]}' > "$tmp/thread.json"
out="$(backfill)"; rc=$?
n="$(printf '%s\n' "$out" | grep -c '^thread flags to clear: 1$')"
echo "   exit $rc (want 0), flags to clear: $n (want 1)"
[ "$rc" = 0 ] || bad="$bad backfill-failed"
[ "$n" = 1 ] || bad="$bad single-post-stuck"

echo "3. the same clip when the check fails"
printf '{"code":500}' > "$tmp/thread.json"
out="$(backfill)"; rc=$?
n="$(printf '%s\n' "$out" | grep -c '^thread flags')"
echo "   exit $rc (want 0), flags to clear: $n (want 0)"
[ "$rc" = 0 ] || bad="$bad backfill-failed"
[ "$n" = 0 ] || bad="$bad failed-check-cleared"

echo "4. the backfill suite: its dry-run and keeps-the-flag cases need no js-yaml"
TMPDIR="$tmp" node marketplace/plugins/obsidian-triage/tools/test-x-thread-backfill.mjs > "$tmp/suite.log" 2>&1
n="$(grep -c -E '^ok - (a dry run|.* keeps needs_thread)' "$tmp/suite.log")"
echo "   those cases passed: $n (want 4)"
[ "$n" = 4 ] || bad="$bad suite-failed"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
