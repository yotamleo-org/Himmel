#!/usr/bin/env bash
# test-synth-input-check.sh — hermetic: a scratch vault, no claude.
# Mirrors test-bank-preflight.sh's shape — the sibling verdict-token helper.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$REPO/scripts/luna/synth-input-check.sh"
PASS=0; FAIL=0; SKIP=0
W="$(mktemp -d -t synth-input-check.XXXXXX)"; trap 'rm -rf "$W"' EXIT

check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok - $1";
  else FAIL=$((FAIL+1)); echo "FAIL - $1: expected '$2' got '$3'"; fi; }

verdict() { bash "$SUT" "$1" 2>>"$W/err.log"; }

write_clip() { printf -- '---\ntriaged_at: 2026-08-23\nprocessed: true\n---\nbody\n' > "$1"; }

V="$W/v-empty"; mkdir -p "$V"
check "no Clippings dir -> NONE" NONE "$(verdict "$V")"

V="$W/v-untriaged"; mkdir -p "$V/Clippings"
printf -- '---\nharvested_at: 2026-08-23\n---\nbody\n' > "$V/Clippings/raw.md"
check "harvested but untriaged clip -> NONE" NONE "$(verdict "$V")"

V="$W/v-fresh"; mkdir -p "$V/Clippings"
write_clip "$V/Clippings/a.md"
check "triaged clip, no reference -> NEW" NEW "$(verdict "$V")"

verdict "$V" >/dev/null
bash "$SUT" --stamp "$V" 2>>"$W/err.log"
check "stamp written" 0 "$([ -f "$V/Clippings/_synthesis/.cadence-last-synth" ] && echo 0 || echo 1)"
check "after a completed worker -> NONE" NONE "$(verdict "$V")"

sleep 1
write_clip "$V/Clippings/b.md"
check "clip newer than the stamp -> NEW" NEW "$(verdict "$V")"

V="$W/v-nopending"; mkdir -p "$V/Clippings/_synthesis"
write_clip "$V/Clippings/a.md"
bash "$SUT" --stamp "$V" 2>>"$W/err.log"
check "--stamp without a pending mark writes no stamp" 1 \
  "$([ -f "$V/Clippings/_synthesis/.cadence-last-synth" ] && echo 0 || echo 1)"
check "--stamp without a pending mark leaves the clip NEW" NEW "$(verdict "$V")"

V="$W/v-page"; mkdir -p "$V/Clippings/_synthesis"
write_clip "$V/Clippings/old.md"
sleep 1
printf 'theme\n' > "$V/Clippings/_synthesis/theme.md"
check "clip older than newest synthesis page -> NONE" NONE "$(verdict "$V")"
sleep 1
write_clip "$V/Clippings/new.md"
check "clip newer than newest synthesis page -> NEW" NEW "$(verdict "$V")"

V="$W/v-subtrees"; mkdir -p "$V/Clippings/_done/2026-08" "$V/Clippings/_synthesis"
printf 'seed\n' > "$V/Clippings/_synthesis/theme.md"
sleep 1
write_clip "$V/Clippings/_done/2026-08/graduated.md"
check "a graduated clip under _done -> NONE" NONE "$(verdict "$V")"

V="$W/v-window"; mkdir -p "$V/Clippings"
write_clip "$V/Clippings/a.md"
check "gate opens" NEW "$(verdict "$V")"
check "gate left a pending mark" 0 "$([ -f "$V/Clippings/_synthesis/.cadence-last-synth.pending" ] && echo 0 || echo 1)"
sleep 1
write_clip "$V/Clippings/mid-session.md"
sleep 1
bash "$SUT" --stamp "$V" 2>>"$W/err.log"
check "pending mark consumed by --stamp" 1 "$([ -f "$V/Clippings/_synthesis/.cadence-last-synth.pending" ] && echo 0 || echo 1)"
check "clip triaged mid-session is still NEW" NEW "$(verdict "$V")"

V="$W/v-unreadable"; mkdir -p "$V/Clippings"
printf 'not a clip\n' > "$V/Clippings/x.md"
chmod 000 "$V/Clippings/x.md" 2>/dev/null
if [ -r "$V/Clippings/x.md" ]; then
    echo "SKIP - unreadable-candidate case (chmod 000 not enforced on this host)"
    SKIP=$((SKIP+1))
else
    check "unreadable candidate -> NEW (fail-open)" NEW "$(verdict "$V")"
    chmod 644 "$V/Clippings/x.md" 2>/dev/null
fi

V="$W/v-body"; mkdir -p "$V/Clippings"
printf -- '---\nharvested_at: 2026-08-23\n---\nthe triage worker writes triaged_at: to each clip\n' > "$V/Clippings/article.md"
check "triaged_at in the body only -> NONE" NONE "$(verdict "$V")"

V="$W/v-hrule"; mkdir -p "$V/Clippings"
printf -- 'intro\n\n---\ntriaged_at: not really\n' > "$V/Clippings/hrule.md"
check "hrule + triaged_at, no frontmatter -> NONE" NONE "$(verdict "$V")"

write_dated() { printf -- '---\ntriaged_at: %s\nprocessed: true\n---\nbody\n' "$2" > "$1"; }
evidence_vault() {
    V="$W/$1"; mkdir -p "$V/Clippings/_evidence/_rejected" "$V/Clippings/_synthesis"
    printf '2026-08-23T09:00:00Z\n' > "$V/Clippings/_synthesis/.cadence-last-synth"
    touch -t 202608231200 "$V/Clippings/_synthesis/.cadence-last-synth"
}

evidence_vault v-ev-new
write_dated "$V/Clippings/_evidence/new.md" 2026-08-24
touch -t 202608010000 "$V/Clippings/_evidence/new.md"
check "evidence clip dated after the stamp -> NEW" NEW "$(verdict "$V")"

evidence_vault v-ev-refreshed
write_dated "$V/Clippings/_evidence/old.md" 2026-08-22
check "old evidence clip with a refreshed file time -> NONE" NONE "$(verdict "$V")"
printf -- '---\nprocessed: true\n---\ntriaged_at: 2026-12-01\n' > "$V/Clippings/_evidence/undated.md"
check "evidence clip with triaged_at only in the body -> NONE" NONE "$(verdict "$V")"

evidence_vault v-ev-rejected
write_dated "$V/Clippings/_evidence/_rejected/no.md" 2026-08-24
check "rejected evidence clip -> NONE" NONE "$(verdict "$V")"

evidence_vault v-ev-tie
write_dated "$V/Clippings/_evidence/tie.md" 2026-08-23
touch -t 202608231100 "$V/Clippings/_evidence/tie.md"
check "same-day evidence clip older than the stamp -> NONE" NONE "$(verdict "$V")"
touch -t 202608231300 "$V/Clippings/_evidence/tie.md"
check "same-day evidence clip newer than the stamp -> NEW" NEW "$(verdict "$V")"

evidence_vault v-ev-page
rm -f "$V/Clippings/_synthesis/.cadence-last-synth"
printf 'theme\n' > "$V/Clippings/_synthesis/theme.md"
touch -t 202608231200 "$V/Clippings/_synthesis/theme.md"
write_dated "$V/Clippings/_evidence/old.md" 2026-08-22
check "evidence clip dated before the newest synthesis page -> NONE" NONE "$(verdict "$V")"
write_dated "$V/Clippings/_evidence/new.md" 2026-08-24
check "evidence clip dated after the newest synthesis page -> NEW" NEW "$(verdict "$V")"

evidence_vault v-ev-unreadable
write_dated "$V/Clippings/_evidence/x.md" 2026-08-22
chmod 000 "$V/Clippings/_evidence/x.md" 2>/dev/null
if [ -r "$V/Clippings/_evidence/x.md" ]; then
    echo "SKIP - unreadable-evidence case (chmod 000 not enforced on this host)"
    SKIP=$((SKIP+1))
else
    check "unreadable evidence clip -> NEW (fail-open)" NEW "$(verdict "$V")"
    chmod 644 "$V/Clippings/_evidence/x.md" 2>/dev/null
fi

for _rel in luna/synth-input-check.sh lib/usage-preflight.sh lib/flow-run-ledger.sh; do
    _mode=$(git -C "$REPO" ls-files -s -- "scripts/$_rel" 2>/dev/null | awk '{print $1}')
    check "scripts/$_rel is committed executable" 100755 "${_mode:-missing}"
done

bash "$SUT" "$W/does-not-exist" >/dev/null 2>&1
check "missing vault still exits 0" 0 "$?"

echo "---"
echo "pass=$PASS fail=$FAIL skip=$SKIP"
[ "$FAIL" -eq 0 ]
