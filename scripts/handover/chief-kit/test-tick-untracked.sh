#!/usr/bin/env bash
# Promise: a tick over a manifest with one listed worker, one unlisted live session and one unlisted open PR prints exactly two orphan lines; a partial scan keeps its lines and marks untracked= with ?; the scan is off unless TICK_ORPHAN_CMD names it and never reaches live gh.
# PLATFORM GUARD: the chief kit is Linux-only (pgrep and a /proc census); gh is a stub and the census a fake /proc.
# shellcheck disable=SC2154  # fails, W, SUT, HERE come from the sourced tick-test-fixture.sh
set -uo pipefail
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')

HERE="$(cd "$(dirname "$0")" && pwd)"
if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
    printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
    exit 1
fi

same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }
field() { printf '%s\n' "$2" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -n 1; }
orphans_of() { printf '%s\n' "$1" | grep -c '^# orphan ' || true; }

LISTED="$KP-1-N1-alpha-2026-01-01"
UNLISTED="$KP-2-N2-beta-2026-01-01"
DOC="$W/handover/$LISTED.md"
FLEET="$W/handover/chief.fleet.json"
mkdir -p "$W/handover"
{ echo "# $KP-1 N1 alpha"; echo; echo "## Results (newest at the bottom)"; echo; echo "- 09:30 LIVE - building"; } > "$DOC"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$DOC" > "$FLEET"

mkcmdline 301 claude -n "$LISTED" work
mkcmdline 302 claude -n "$UNLISTED" work
mk_pgrep_x "$W/bin" 301 302

mkdir -p "$W/gh"
cat > "$W/gh/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$UT_CALLS"
case "$*" in
    "pr list "*) [ "${UT_LIST_FAIL:-0}" = 1 ] && { echo "gh-stub: list failed" >&2; exit 1; }; cat "$UT_PRS"; exit 0 ;;
esac
echo "gh-stub: unhandled: $*" >&2; exit 1
STUB
chmod +x "$W/gh/gh"
export UT_CALLS="$W/gh.calls" UT_PRS="$W/prs.json"
: > "$UT_CALLS"
printf '[{"number":11,"headRefName":"feat/%s-1-alpha","isCrossRepository":false,"author":{"login":"yotamleo"}},{"number":12,"headRefName":"feat/%s-3-gamma","isCrossRepository":false,"author":{"login":"yotamleo"}}]\n' "$kp" "$kp" > "$UT_PRS"
export ORPHAN_SCAN_GH="$W/gh/gh"

ut_tick() { bash "$SUT" --workers-from "$FLEET" 2>/dev/null; }

out_off="$(ut_tick)"
same 'the fixture leaves the scan off: no orphan line' "$(orphans_of "$out_off")" '0'
same 'the fixture leaves the scan off: no untracked= field' "$(field untracked "$(printf '%s\n' "$out_off" | grep '^TICK ')")" ''
same 'the fixture leaves the scan off: gh was never called' "$(wc -l < "$UT_CALLS" | tr -d ' ')" '0'
out_unset="$(env -u TICK_ORPHAN_CMD bash "$SUT" --workers-from "$FLEET" 2>/dev/null)"
same 'TICK_ORPHAN_CMD unset: no orphan line' "$(orphans_of "$out_unset")" '0'
same 'TICK_ORPHAN_CMD unset: gh was never called' "$(wc -l < "$UT_CALLS" | tr -d ' ')" '0'

export TICK_ORPHAN_CMD="$HERE/orphan-scan.sh"
out="$(ut_tick)"
same 'one listed worker, one unlisted live session and one unlisted open PR print exactly two orphan lines' "$(orphans_of "$out")" '2'
contains 'the unlisted session is named' "$out" "# orphan session $UNLISTED "
contains 'the unlisted PR is named' "$out" '# orphan pr 12 '
not_contains 'the listed worker is no orphan' "$out" "orphan session $LISTED"
not_contains "the listed worker's PR is no orphan" "$out" '# orphan pr 11 '
same 'the TICK line counts them' "$(field untracked "$(printf '%s\n' "$out" | grep '^TICK ')")" '2'

out_self="$(HIMMEL_CONSOLE_NAME="$UNLISTED" ut_tick)"
same 'the chief session itself (HIMMEL_CONSOLE_NAME) is not an orphan' "$(printf '%s\n' "$out_self" | grep -c "orphan session $UNLISTED")" '0'
same 'with the session excluded one orphan line is left' "$(orphans_of "$out_self")" '1'

out_ttl="$(TICK_DOCTOR_TTL_MIN=0 ut_tick)"
same 'TICK_DOCTOR_TTL_MIN=0 turns the scan off' "$(orphans_of "$out_ttl")" '0'

out_none="$(TICK_ORPHAN_CMD="$W/no-such-scan" ut_tick)"
same 'a missing scan script prints no orphan line' "$(orphans_of "$out_none")" '0'
same 'a missing scan script leaves the tick answering' "$(printf '%s\n' "$out_none" | grep -c '^TICK ')" '1'

out_part="$(UT_LIST_FAIL=1 ut_tick)"
contains 'a partial scan (gh pr list failed) still prints the session line' "$out_part" "# orphan session $UNLISTED "
same 'a partial scan prints no PR line' "$(printf '%s\n' "$out_part" | grep -c '^# orphan pr ')" '0'
same 'a partial scan marks the field with ?' "$(field untracked "$(printf '%s\n' "$out_part" | grep '^TICK ')")" '1?'

printf '#!/usr/bin/env bash\nexit 2\n' > "$W/refuse-scan.sh"
out_refuse="$(TICK_ORPHAN_CMD="$W/refuse-scan.sh" ut_tick)"
same 'a refused scan (exit 2) marks the field with !, not absent' "$(field untracked "$(printf '%s\n' "$out_refuse" | grep '^TICK ')")" '!'
same 'a refused scan prints no orphan line' "$(orphans_of "$out_refuse")" '0'

printf '[{"number":11,"headRefName":"feat/%s-1-alpha","isCrossRepository":false,"author":{"login":"yotamleo"}}]\n' "$kp" > "$UT_PRS"
mkcmdline 302 claude -n "$LISTED-r2" work
out_clean="$(ut_tick)"
same 'a clean fleet prints no orphan line' "$(orphans_of "$out_clean")" '0'
same 'a clean fleet prints no untracked= field' "$(field untracked "$(printf '%s\n' "$out_clean" | grep '^TICK ')")" ''
same 'a clean fleet still answers' "$(printf '%s\n' "$out_clean" | grep -c '^TICK ')" '1'

printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
