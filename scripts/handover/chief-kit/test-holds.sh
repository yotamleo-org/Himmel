#!/usr/bin/env bash
# test-holds.sh — hermetic tests for holds.py, the single-writer holds register and its CLI.
#
# HOME, HANDOVER_DIR and the queue-lock runtime dirs are pinned to a temp dir at the top, so no row, event or
# lock ever lands in the real ~/.himmel/state/holds or the live release queue; a row at the end asserts no row of this run
# (named by its temp path) is in the real register. Locks are real queue-lock.sh locks under the temp handover root. gh and a
# counting/failing queue-lock are stubs. Races use 2 real processes.
#
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${HOLDS_SUT:-$HERE/holds.py}"
QL="$HERE/../queue-lock.sh"
if ! command -v python3 >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
    printf 'SKIP - test-holds.sh (python3 or git not installed)\n'
    exit 0
fi

REAL_HOME="$HOME"

W="$(mktemp -d "${TMPDIR:-/tmp}/holds-test.XXXXXX")" || exit 1
W="$(cd "$W" && pwd -P)"
trap 'chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"' EXIT  # restore modes first: a chmod 000 row would block the cleanup

export HOME="$W/home" HANDOVER_DIR="$W/h" XDG_RUNTIME_DIR="$W/xdg" HIMMELCTL_CACHE_DIR="$W/cache" HIMMEL_CONFIG_DIR="$W/cfg"
mkdir -p "$HOME" "$HANDOVER_DIR/u/r/sub" "$XDG_RUNTIME_DIR" "$HIMMELCTL_CACHE_DIR" "$HIMMEL_CONFIG_DIR" "$W/bin"
chmod 700 "$XDG_RUNTIME_DIR"
: > "$HIMMELCTL_CACHE_DIR/.env"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_DOC HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC HIMMEL_HOLD_LABEL WRITE_HOLD_OK HOLDS_QUEUE_LOCK HOLDS_GH QUEUE_LOCK_TTL_SECONDS CLAUDE_CODE_SESSION_ID
export CLAUDE_CONFIG_DIR="$HOME/.claude"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

fails=0
total=0
pass() { total=$((total + 1)); printf 'ok - %s\n' "$1"; }
fail() { total=$((total + 1)); printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }
contains() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in '$2')" ;; esac; }
# owner_set <lock dir> <field> <value>: rewrite one field of a lock's owner.json (portable, no sed -i)
owner_set() {
    python3 -I -c "
import json, sys
p = sys.argv[1] + '/owner.json'
d = json.load(open(p)); d[sys.argv[2]] = sys.argv[3]
open(p, 'w').write(json.dumps(d, separators=(',', ':')) + '\n')" "$1" "$2" "$3"
}

hp() { python3 -I "$SUT" "$@"; }
RC=0 OUT="" ERR=""
run() { OUT=$("$@" 2>"$W/err"); RC=$?; ERR=$(<"$W/err"); }

R="$W/repo"
mkdir -p "$R"
git -C "$R" init -q -b main
mkdir -p "$R/scripts/lib" "$R/scripts/ci"
: > "$R/scripts/lib/rename-aliases.tsv"
echo seed > "$R/seed.txt"
git -C "$R" add -A
git -C "$R" commit -q -m base

REG="$HOME/.himmel/state/holds"
EVENTS="$REG/events.log"
esc() { local s="${1//%/%25}"; printf '%s' "${s//\//%2F}"; }
slugdir() { printf '%s/%s' "$REG" "$(esc "${1:-$R}")"; }
rowf() { printf '%s/%s' "$(slugdir "${2:-$R}")" "$(esc "$1")"; }
touch_ago() { local s="$1"; shift; touch "$@" && python3 -c 'import os,sys,time; t=time.time()-int(sys.argv[1]); [os.utime(f,(t,t)) for f in sys.argv[2:]]' "$s" "$@"; }
ev_count() { if [ -f "$EVENTS" ]; then wc -l < "$EVENTS" | tr -d ' '; else echo 0; fi; }
# put_row <path> <key> <label> <doc> [source] [pr] [repo]: a row written by hand, aged past the grace
put_row() {
    local f
    f="$(rowf "$1" "${7:-}")"
    mkdir -p "$(dirname "$f")"
    printf '%s\t%s\t%s\t%s\t%s\n' "$2" "$3" "$4" "${5:-brief}" "${6:-}" > "$f"
    touch_ago 7200 "$f"
}
mkdoc() { local f="$HANDOVER_DIR/u/r/$1"; mkdir -p "$(dirname "$f")"; printf '%s\n' "${2:-# doc}" > "$f"; printf '%s' "$f"; }
lock_hold() { bash "$QL" acquire "$1" "${2:-sess-$(basename "$1")}" > /dev/null 2>&1; }
lock_host() { sed -n 's/.*"host":"\([^"]*\)".*/\1/p' "$1/owner.json" | head -n 1; }
lock_dir_of() { printf '%s/.locks/queue/u__r__%s.lock' "$HANDOVER_DIR" "$(basename "$1" .md)"; }

# stubs
cat > "$W/bin/gh-open" <<'STUB'
#!/usr/bin/env bash
echo OPEN
STUB
cat > "$W/bin/gh-merged" <<'STUB'
#!/usr/bin/env bash
echo MERGED
STUB
cat > "$W/bin/gh-hang" <<'STUB'
#!/usr/bin/env bash
exec sleep 30
STUB
cat > "$W/bin/ql-rc1" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
cat > "$W/bin/ql-free" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$W/ql-free-calls"
exit 0
STUB
cat > "$W/bin/ql-count" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$W/ql-calls"
exec bash "$QL" "\$@"
STUB
chmod +x "$W/bin/"*

K1=PROJ-9101 K2=PROJ-9102

# ---- no module yet: the whole suite is RED until holds.py exists
if [ ! -f "$SUT" ]; then
    fail "holds.py exists ($SUT)"
fi

# ---- I1: a second claim is refused and names the holder; a grant lets it through
D01="$(mkdoc PROJ-9101-case.md)"
lock_hold "$D01"
put_row scripts/c01.sh $K1 alpha "$D01"
run hp claim --key $K2 --label beta --doc "$(mkdoc PROJ-9102-case.md)" --repo "$R" scripts/c01.sh
same "I1 second claim on a live holder's file exits 1" "$RC" 1
contains "I1 the refusal names the holder" "$ERR" "$K1"
run hp grant --key $K2 --repo "$R" scripts/c01.sh
same "I1 grant exits 0" "$RC" 0
run hp claim --key $K2 --label beta --doc "$(mkdoc PROJ-9102-case.md)" --repo "$R" scripts/c01.sh
same "I1 the granted key claims the file" "$RC" 0
same "I1 the holder's row is untouched by the grant" "$(cut -f1 "$(rowf scripts/c01.sh)")" "$K1"

# ---- I4 and I3: liveness goes by key
DB="$(mkdoc PROJ-9102-case.md)"
put_row scripts/c02.sh PROJ-9112 alpha "$(mkdoc PROJ-9112-case.md)"
touch "$(rowf scripts/c02.sh)"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c02.sh
same "I4 a row inside the arm grace is alive (lock free)" "$RC" 1

put_row scripts/c03.sh PROJ-9113 alpha "$(mkdoc PROJ-9113-case.md)"
touch_ago -3600 "$(rowf scripts/c03.sh)"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c03.sh
same "I4 a future mtime counts as inside the grace" "$RC" 1

D04A="$(mkdoc PROJ-9114-case.md)"
D04B="$(mkdoc sub/PROJ-9114-second.md)"
lock_hold "$D04B"
put_row scripts/c04.sh PROJ-9114 alpha "$D04A"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c04.sh
same "I4 a second doc of the key, one level down, held keeps the row alive" "$RC" 1

put_row scripts/c05.sh PROJ-9115 alpha "$(mkdoc PROJ-9115-case.md)" pr 77
run env HOLDS_GH="$W/bin/gh-open" python3 -I "$SUT" claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c05.sh
same "I4 an open PR keeps the row alive" "$RC" 1

put_row scripts/c06.sh PROJ-9116 alpha "$(mkdoc PROJ-9116-case.md)"
before="$(ev_count)"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c06.sh
same "I4 a dead holder never blocks (no lock, no PR, no RESUME doc)" "$RC" 0
same "I4 the row is now the taker's" "$(cut -f1 "$(rowf scripts/c06.sh)")" "$K2"
contains "I4 the takeover is in events.log" "$(tail -n +$((before + 1)) "$EVENTS")" takeover

D07="$(mkdoc PROJ-9117-case.md '- 10:00 WRAPPED — done')"
mkdoc PROJ-9117-N1-RESUME.md '# resume doc' > /dev/null
put_row scripts/c07.sh PROJ-9117 alpha "$D07"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c07.sh
same "I3 a wrapped worker with an unwrapped RESUME doc under 24 h keeps its rows" "$RC" 1

# a RESUME doc is consumed only by an explicit mention (a WRAPPED doc names it outside its last bullet), never by a file mtime,
# a shared leg number or a shared stem: a stale hold costs a 24 h wait, a wrong release a double launch.
# The old real shape (the worker wrapped its own doc, same leg, no mention) used to release the rows; it now holds.
D11R="$(mkdoc PROJ-9420-N1b-RESUME.md '# resume doc')"
touch_ago 3600 "$D11R"
D11="$(mkdoc PROJ-9420-N1-case.md '- 10:00 WRAPPED — PR merged')"
put_row scripts/c11.sh PROJ-9420 alpha "$D11"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c11.sh
same "I3 a RESUME doc with no marks and a newer same-leg WRAPPED doc with no link to it holds (changed: a leg number is no link)" "$RC" 1
D12R="$(mkdoc PROJ-9421-N1b-RESUME.md '# resume doc')"
touch_ago 3600 "$D12R"
D12="$(mkdoc PROJ-9421-N1-case.md '- 10:00 WRAPPED — resume doc PROJ-9421-N1b-RESUME.md')"
put_row scripts/c12.sh PROJ-9421 alpha "$D12"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c12.sh
same "I3 ... unless that WRAPPED bullet hands off to the RESUME doc (the successor lives)" "$RC" 1
# a newer WRAPPED doc proves nothing about a RESUME doc it has no link to (the 24 h residual the chief accepted)
D13R="$(mkdoc PROJ-9422-N1b-RESUME.md '# resume doc')"
touch_ago 3600 "$D13R"
D13="$(mkdoc PROJ-9422-N2-case.md '- 10:00 WRAPPED — PR merged')"
put_row scripts/c13.sh PROJ-9422 alpha "$D13"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c13.sh
same "I3 a different-leg newer WRAPPED doc with no mention of the RESUME doc holds (unchanged result, now because no link exists, not because of the leg)" "$RC" 1
D14R="$(mkdoc PROJ-9423-N1b-RESUME.md '# resume doc')"
touch_ago 3600 "$D14R"
D14="$(mkdoc PROJ-9423-N2-case.md $'> **Prior art:** PROJ-9423-N1b-RESUME.md\n- 10:00 WRAPPED — PR merged')"
put_row scripts/c14.sh PROJ-9423 alpha "$D14"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c14.sh
same "I3 a different-leg WRAPPED doc naming the RESUME doc outside its last WRAPPED bullet consumes it" "$RC" 0
D15R="$(mkdoc PROJ-9424-case-RESUME.md '# resume doc')"
touch_ago 3600 "$D15R"
D15="$(mkdoc PROJ-9424-case.md '- 10:00 WRAPPED — PR merged')"
put_row scripts/c15.sh PROJ-9424 alpha "$D15"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c15.sh
same "I3 a WRAPPED doc named as the RESUME doc minus -RESUME, with no mention of it, holds (changed: a shared stem is no link)" "$RC" 1
# a RESUME doc made AFTER its stem doc wrapped is new live work: the stem doc's WRAPPED bullet cannot have released it
D18="$(mkdoc PROJ-9427-case.md '- 10:00 WRAPPED — PR merged')"
touch_ago 10800 "$D18"
mkdoc PROJ-9427-case-RESUME.md '# resume doc, made after the stem doc wrapped' > /dev/null
put_row scripts/c18.sh PROJ-9427 alpha "$D18"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c18.sh
same "I3 a RESUME doc created after its stem doc wrapped, the last WRAPPED bullet not naming it, holds" "$RC" 1
D16R="$(mkdoc PROJ-9425-N7f-RESUME.md '# resume doc')"
touch_ago 3600 "$D16R"
D16="$(mkdoc PROJ-9425-N7c-case.md $'- 09:00 LIVE — PROJ-9425-N7f-RESUME.md\n- 10:00 WRAPPED — handed to PROJ-9425-N7f-RESUME.md')"
put_row scripts/c16.sh PROJ-9425 alpha "$D16"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c16.sh
same "I3 a same-leg WRAPPED doc whose last bullet names the RESUME doc still holds, a mention elsewhere too" "$RC" 1
# touching an old WRAPPED doc of the leg (a later edit bumps its mtime past the RESUME doc) must not release a live RESUME's rows
D17R="$(mkdoc PROJ-9426-N3b-RESUME.md '# resume doc')"
touch_ago 3600 "$D17R"
D17="$(mkdoc PROJ-9426-N3-case.md '- 10:00 WRAPPED — PR merged')"
touch_ago 10800 "$D17"
touch "$D17"
put_row scripts/c17.sh PROJ-9426 alpha "$D17"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c17.sh
same "I3 touching an old WRAPPED doc of the leg no longer releases a live RESUME doc's rows" "$RC" 1

mkdoc PROJ-9118-N1-RESUME.md '# resume doc' > /dev/null
touch_ago 90000 "$HANDOVER_DIR/u/r/PROJ-9118-N1-RESUME.md"
put_row scripts/c08.sh PROJ-9118 alpha "$(mkdoc PROJ-9118-case.md)"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c08.sh
same "I3 a RESUME doc over 24 h no longer holds the rows (taken over)" "$RC" 0
# and the late launch is refused, naming the new holder
run hp seed --key PROJ-9118 --label alpha --doc "$(mkdoc PROJ-9118-seed.md '> **Writes:** scripts/c08.sh')" --repo "$R"
same "I3 the late launch is refused" "$RC" 1
contains "I3 the late launch names the new holder" "$ERR" "$K2"

mkdoc PROJ-9119-N1-RESUME.md '- 09:00 WRAPPED — done' > /dev/null
put_row scripts/c09.sh PROJ-9119 alpha "$(mkdoc PROJ-9119-case.md)"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c09.sh
same "I3 a WRAPPED RESUME doc holds nothing" "$RC" 0

# real queue-lock states: CORRUPT blocks, plain STALE blocks, STALE-DEAD passes, another host's token blocks
D10="$(mkdoc PROJ-9120-case.md)"
mkdir -p "$(lock_dir_of "$D10")"
put_row scripts/c10.sh PROJ-9120 alpha "$D10"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c10.sh
same "I4 a CORRUPT lock blocks" "$RC" 1

D11="$(mkdoc PROJ-9121-case.md)"
lock_hold "$D11" "sess-live-$$"
host="$(lock_host "$(lock_dir_of "$D11")")"
owner_set "$(lock_dir_of "$D11")" session "${host}-pid1"
put_row scripts/c11.sh PROJ-9121 alpha "$D11"
run env QUEUE_LOCK_TTL_SECONDS=0 python3 -I "$SUT" claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c11.sh
same "I4 a plain STALE lock (death not proven) blocks" "$RC" 1

D12="$(mkdoc PROJ-9122-case.md)"
lock_hold "$D12" "sess-x"
sleep 0 & deadpid=$!
wait "$deadpid"
owner_set "$(lock_dir_of "$D12")" session "${host}-pid${deadpid}"
put_row scripts/c12.sh PROJ-9122 alpha "$D12"
run env QUEUE_LOCK_TTL_SECONDS=0 python3 -I "$SUT" claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c12.sh
same "I4 a STALE-DEAD lock passes (taken over)" "$RC" 0

D13="$(mkdoc PROJ-9123-case.md)"
lock_hold "$D13" "sess-y"
owner_set "$(lock_dir_of "$D13")" host some-other-host
put_row scripts/c13.sh PROJ-9123 alpha "$D13"
run env QUEUE_LOCK_TTL_SECONDS=0 python3 -I "$SUT" claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c13.sh
same "I4 another host's token (death not proven) blocks" "$RC" 1

# Review Focus 5: a merged PR's row is freed lazily
put_row scripts/c14.sh PR-88 branch:x "" pr 88
run env HOLDS_GH="$W/bin/gh-merged" python3 -I "$SUT" claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c14.sh
same "RF5 a merged PR row is dead, claim passes" "$RC" 0

# ---- I11: parallel claims, parallel takers, refused seed
hp claim --key PROJ-9131 --label p1 --doc "$(mkdoc PROJ-9131-case.md)" --repo "$R" scripts/c20.sh > "$W/o1" 2> "$W/e1" &
p1=$!
hp claim --key PROJ-9132 --label p2 --doc "$(mkdoc PROJ-9132-case.md)" --repo "$R" scripts/c20.sh > "$W/o2" 2> "$W/e2" &
p2=$!
wait "$p1"; r1=$?
wait "$p2"; r2=$?
same "I11 2 claims on one path: one exit 0, one exit 1" "$(printf '%s%s' "$(( r1 < r2 ? r1 : r2 ))" "$(( r1 > r2 ? r1 : r2 ))")" 01
same "I11 2 claims on one path leave one row" "$(find "$(slugdir)" -name "$(esc scripts/c20.sh)*" | wc -l | tr -d ' ')" 1

put_row scripts/c21.sh PROJ-9133 alpha "$(mkdoc PROJ-9133-case.md)"
hp claim --key PROJ-9134 --label t1 --doc "$(mkdoc PROJ-9134-case.md)" --repo "$R" scripts/c21.sh > /dev/null 2>&1 &
p1=$!
hp claim --key PROJ-9135 --label t2 --doc "$(mkdoc PROJ-9135-case.md)" --repo "$R" scripts/c21.sh > /dev/null 2>&1 &
p2=$!
wait "$p1"; r1=$?
wait "$p2"; r2=$?
same "I11 2 takers of one dead row: one winner" "$(printf '%s%s' "$(( r1 < r2 ? r1 : r2 ))" "$(( r1 > r2 ? r1 : r2 ))")" 01
same "I11 2 takers leave one row, no leftover temp or moved file" "$(find "$(slugdir)" \( -name "*c21.sh*" -o -name '%00*' \) | wc -l | tr -d ' ')" 1

D22="$(mkdoc PROJ-9136-case.md)"
lock_hold "$D22"
put_row scripts/c22c.sh PROJ-9136 alpha "$D22"
DS="$(mkdoc PROJ-9137-case.md '> **Writes:** scripts/c22a.sh scripts/c22b.sh scripts/c22c.sh')"
run hp seed --key PROJ-9137 --label seeder --doc "$DS" --repo "$R"
same "I11 a seed refused on its third file exits 1" "$RC" 1
same "I11 a refused seed leaves no row (first file)" "$([ -e "$(rowf scripts/c22a.sh)" ] && echo row || echo none)" none
same "I11 a refused seed leaves no row (second file)" "$([ -e "$(rowf scripts/c22b.sh)" ] && echo row || echo none)" none

# seed with one file granted passes it; an ungranted file in the same seed is refused
D23="$(mkdoc PROJ-9138-case.md)"
lock_hold "$D23"
put_row scripts/c23x.sh PROJ-9138 alpha "$D23"
put_row scripts/c23z.sh PROJ-9138 alpha "$D23"
hp grant --key PROJ-9139 --repo "$R" scripts/c23x.sh > /dev/null 2>&1
DS2="$(mkdoc PROJ-9139-case.md '> **Writes:** scripts/c23x.sh scripts/c23y.sh')"
run hp seed --key PROJ-9139 --label seeder --doc "$DS2" --repo "$R"
same "I11 a seed passes a file granted to its key" "$RC" 0
same "I11 the seed row for the free file is published" "$(cut -f1,4 "$(rowf scripts/c23y.sh)" | tr '\t' ' ')" "PROJ-9139 brief"
DS3="$(mkdoc PROJ-9140-case.md '> **Writes:** scripts/c23x.sh scripts/c23w.sh scripts/c23z.sh')"
run hp seed --key PROJ-9140 --label seeder --doc "$DS3" --repo "$R"
same "I11 an ungranted file in the same seed is refused" "$RC" 1
same "I11 ... and its earlier row is rolled back" "$([ -e "$(rowf scripts/c23w.sh)" ] && echo row || echo none)" none

# ---- I5: every fault passes, one events.log line (stderr when the log itself cannot be written)
fault_case() {  # fault_case <name> <path> <env-prefix...> ; the row at <path> must already exist
    local name="$1" path="$2" before; shift 2
    before="$(ev_count)"
    run env "$@" python3 -I "$SUT" claim --key $K2 --label beta --doc "$DB" --repo "$R" "$path"
    same "I5 $name passes" "$RC" 0
    same "I5 $name leaves one events.log line" "$(( $(ev_count) - before ))" 1
}
put_row scripts/f2.sh PROJ-9150 alpha "$(mkdoc PROJ-9150-case.md)"
printf 'not a row\n' > "$(rowf scripts/f2.sh)"
touch_ago 7200 "$(rowf scripts/f2.sh)"
fault_case "a corrupt row" scripts/f2.sh X=1
same "I5 the corrupt row is left in place" "$(cat "$(rowf scripts/f2.sh)")" "not a row"
put_row scripts/f3.sh PROJ-9151 alpha "$(mkdoc PROJ-9151-case.md)"
fault_case "a queue-lock that returns rc 1" scripts/f3.sh HOLDS_QUEUE_LOCK="$W/bin/ql-rc1"
same "I5 ... and the row stays the holder's" "$(cut -f1 "$(rowf scripts/f3.sh)")" PROJ-9151
put_row scripts/f4.sh PROJ-9152 alpha "$(mkdoc PROJ-9152-case.md)"
fault_case "a missing queue-lock.sh" scripts/f4.sh HOLDS_QUEUE_LOCK="$W/bin/no-such-queue-lock"
put_row scripts/f5.sh PR-99 branch:x "$(mkdoc PROJ-9153-case.md)" pr 99
t0=$(date +%s)
fault_case "a gh that hangs past 5 s" scripts/f5.sh HOLDS_GH="$W/bin/gh-hang"
t1=$(date +%s)
if [ $((t1 - t0)) -lt 15 ]; then pass "I5 the hung gh is cut off (took $((t1 - t0)) s)"; else fail "I5 the hung gh is cut off (took $((t1 - t0)) s)"; fi
put_row scripts/f6.sh PROJ-9154 alpha "$(mkdoc PROJ-9154-case.md)"
mkdir -p "$W/long"
long="scripts/$(printf 'a%.0s' $(seq 300)).sh"
before="$(ev_count)"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" "$long"
same "RF4 a path of 300 bytes passes" "$RC" 0
same "RF4 ... and holds no row" "$(find "$(slugdir)" -name 'aaaa*' | wc -l | tr -d ' ')" 0
same "RF4 ... leaving one events.log line" "$(( $(ev_count) - before ))" 1

if [ "$(id -u)" != 0 ]; then
    chmod 000 "$REG"
    run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/f7.sh
    chmod 755 "$REG"
    same "I5 an unreadable register passes" "$RC" 0
    if [ -n "$ERR" ]; then pass "I5 ... and says so on stderr (the log cannot be written)"; else fail "I5 ... and says so on stderr"; fi
    HOME_RO="$W/home-ro"
    mkdir -p "$HOME_RO/.himmel/state/holds"
    chmod 555 "$HOME_RO/.himmel/state/holds"
    run env HOME="$HOME_RO" python3 -I "$SUT" claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/f8.sh
    same "I5 a read-only register dir (disk full) passes" "$RC" 0
    if [ -n "$ERR" ]; then pass "I5 ... with a stderr line, since events.log cannot be written"; else fail "I5 ... with a stderr line"; fi
    chmod 755 "$HOME_RO/.himmel/state/holds"
else
    pass "I5 (root: unreadable-register rows skipped)"
fi

# off: the sentinel passes a claim of a held path
D30="$(mkdoc PROJ-9160-case.md)"
lock_hold "$D30"
put_row scripts/c30.sh PROJ-9160 alpha "$D30"
run hp off --reason "test fold"
same "off writes the sentinel" "$RC" 0
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c30.sh
same "I5 with the sentinel on, a claim of a held path passes" "$RC" 0
run hp on
same "on removes the sentinel" "$RC" 0
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c30.sh
same "with the sentinel off again, the held path is refused" "$RC" 1

# ---- I9: a worker (HIMMEL_CONSOLE_LEG=1) can neither grant nor switch the barrier off
run env HIMMEL_CONSOLE_LEG=1 python3 -I "$SUT" grant --key $K2 --repo "$R" scripts/c30.sh
same "I9 grant under HIMMEL_CONSOLE_LEG=1 exits 1" "$RC" 1
run env HIMMEL_CONSOLE_LEG=1 python3 -I "$SUT" off --reason sneaky
same "I9 off under HIMMEL_CONSOLE_LEG=1 exits 1" "$RC" 1
same "I9 ... and wrote no sentinel" "$([ -e "$REG/OFF" ] && echo OFF || echo none)" none
run env HIMMEL_CONSOLE_LEG=1 python3 -I "$SUT" on
same "I9 on under HIMMEL_CONSOLE_LEG=1 exits 1" "$RC" 1
run hp grant --key $K2 --repo "$R" .claude/settings.json
same "I9 a grant on .claude/settings.json exits 1" "$RC" 1
contains "I9 ... and says only the operator can" "$ERR" operator
contains "I9 ... and names waiting as an exit" "$ERR" "wait for its release"
contains "I9 ... and names the operator's bypass launch" "$ERR" "the operator launches with WRITE_HOLD_OK=1"
run hp grant --key $K2 --repo "$R" scripts/ci/suite-tiers.tsv
same "I9 a grant on a trust path exits 1" "$RC" 1
contains "I9 ... and names the chief's stamp" "$ERR" "--chief-doc"
contains "I9 ... and names waiting as an exit" "$ERR" "wait for its release"
contains "I9 ... and names the operator's bypass launch" "$ERR" "the operator launches with WRITE_HOLD_OK=1"
run hp grant --key $K2 --repo "$R" scripts/handover/chief-kit/holds-exempt.txt
same "I9 a grant on the exempt list (itself a trust path) exits 1" "$RC" 1

# ---- I10: an exempt file is never held; a file off the list always can be
D31="$(mkdoc PROJ-9161-case.md)"
lock_hold "$D31"
put_row scripts/ci/suite-tiers.tsv PROJ-9161 alpha "$D31"
rm -f "$(rowf scripts/ci/suite-tiers.tsv)"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/ci/suite-tiers.tsv
same "I10 a claim on an exempt path exits 0" "$RC" 0
same "I10 ... and makes no row" "$([ -e "$(rowf scripts/ci/suite-tiers.tsv)" ] && echo row || echo none)" none
run hp claim --key PROJ-9161 --label alpha --doc "$D31" --repo "$R" scripts/c31.sh
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/c31.sh
same "I10 a file off the list can be held" "$RC" 1

# ---- parse
DP="$(mkdoc PROJ-9170-parse.md '# t
> **Writes:** scripts/p1.sh scripts/ptree/ (read only: docs/x.md) scripts/p2.py
> scripts/p3.sh
> **Writes note:** scripts/ignored.sh
> **Other:** scripts/not-writes.sh')"
want="$(printf 'file\tscripts/p1.sh\ntree\tscripts/ptree/\nfile\tscripts/p2.py\nfile\tscripts/p3.sh')"
run hp parse "$DP" --repo "$R"
same "parse: files, trees, parentheses removed, continuation line, Writes note ignored" "$OUT" "$want"
DN="$(mkdoc PROJ-9171-parse.md '> **Writes:** none named')"
run hp parse "$DN" --repo "$R"
same "parse: none named yields no lines" "$OUT" ""
DW="$(mkdoc PROJ-9172-parse.md '> **Writes note:** scripts/ignored.sh')"
run hp parse "$DW" --repo "$R"
same "parse: a Writes note line yields no lines" "$OUT" ""
mkdir -p "$R/scripts/real-dir"
DT="$(mkdoc PROJ-9173-parse.md '> **Writes:** scripts/real-dir scripts/newfile.sh')"
run hp parse "$DT" --repo "$R"
same "parse: an existing directory is a tree, an unwritten file a file" "$OUT" "$(printf 'tree\tscripts/real-dir/\nfile\tscripts/newfile.sh')"
run python3 -I -c "
import importlib.util, sys
s = importlib.util.spec_from_file_location('holds', '$SUT'); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
print(m.parse_text('> **Writes:** scripts/q1.sh', '$R'))"
same "parse_text is importable" "$OUT" "[('file', 'scripts/q1.sh')]"

# ---- read and release
DR="$(mkdoc PROJ-9180-case.md)"
put_row scripts/r1.sh PROJ-9180 lab "$DR"
put_row scripts/r2.sh PROJ-9180 lab "$DR"
put_row scripts/r3.sh PROJ-9180 lab "$DR"
put_row scripts/r4.sh PROJ-9181 other "$(mkdoc PROJ-9181-case.md)"
printf 'scripts/r1.sh\nscripts/r2.sh\nscripts/r3.sh\n' > "$W/paths"
: > "$W/ql-calls"
run env HOLDS_QUEUE_LOCK="$W/bin/ql-count" python3 -I "$SUT" read --repo "$R" --paths-from "$W/paths"
same "read --paths-from keeps only the listed paths" "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" 3
same "read prints path key label source pr state" "$(printf '%s\n' "$OUT" | head -n 1)" "$(printf 'scripts/r1.sh\tPROJ-9180\tlab\tbrief\t\tdead')"
same "read judges a doc once for 3 of its rows" "$(wc -l < "$W/ql-calls" | tr -d ' ')" 1
run env HOLDS_QUEUE_LOCK="$W/bin/ql-rc1" python3 -I "$SUT" read --repo "$R" --paths-from "$W/paths"
contains "read: a failed proof reads state unknown, never free" "$OUT" "$(printf 'lab\tbrief\t\tunknown')"
run hp read --repo "$R" --keys
contains "read --keys lists every holder key, whatever the paths" "$OUT" PROJ-9181
run hp read --repo "$W/no-such-repo-register"
same "read: a repo with no register directory is empty, exit 0" "$RC:$OUT" "0:"
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$(slugdir)"
    run hp read --repo "$R"
    chmod 755 "$(slugdir)"
    same "read: an unreadable register directory exits 3" "$RC" 3
fi

put_row scripts/rel1.sh PROJ-9182 lab "$DR"
hp claim --key PROJ-9182 --label lab --doc "$(mkdoc PROJ-9182-case.md)" --repo "$R" --source brief scripts/rel2.sh > /dev/null 2>&1
hp claim --key PROJ-9182 --label lab --doc "$(mkdoc PROJ-9182-case.md)" --repo "$R" --source claim scripts/rel3.sh > /dev/null 2>&1
printf 'PROJ-9182\tlab\t%s\tbrief\t\n' "$(mkdoc PROJ-9182-case.md)" > "$(rowf scripts/rel4.sh)"
run hp release --key PROJ-9182 --repo "$R" --doc "$(mkdoc PROJ-9182-case.md)"
same "release exits 0" "$RC" 0
same "release removes this doc's brief row" "$([ -e "$(rowf scripts/rel2.sh)" ] && echo row || echo none)" none
same "release removes the other brief row of this doc" "$([ -e "$(rowf scripts/rel4.sh)" ] && echo row || echo none)" none
same "release leaves this doc's claim row" "$([ -e "$(rowf scripts/rel3.sh)" ] && echo row || echo none)" row
same "release leaves another doc's brief row" "$([ -e "$(rowf scripts/rel1.sh)" ] && echo row || echo none)" row

# ---- Review Focus 4: spaces and % round-trip through read
run hp claim --key PROJ-9190 --label lab --doc "$(mkdoc PROJ-9190-case.md)" --repo "$R" 'scripts/a b%c.sh'
same "RF4 a path with a space and % is claimed" "$RC" 0
run hp read --repo "$R"
contains "RF4 ... and round-trips through read" "$OUT" "$(printf 'scripts/a b%%c.sh\tPROJ-9190')"

# ---- repo identity: a linked worktree and its primary share one row
git -C "$R" worktree add -q "$W/wt" -b wt-branch
run hp claim --key PROJ-9191 --label lab --doc "$(mkdoc PROJ-9191-case.md)" --repo "$W/wt" scripts/w1.sh
same "repo identity: claim from a linked worktree exits 0" "$RC" 0
same "repo identity: the row sits in the primary's directory" "$([ -e "$(rowf scripts/w1.sh)" ] && echo row || echo none)" row
run hp read --repo "$R" --paths-from <(printf 'scripts/w1.sh\n')
contains "repo identity: read from the primary shows the worktree's row" "$OUT" PROJ-9191
run hp claim --key PROJ-9192 --label lab --doc "$DB" --repo "$R" scripts/w1.sh
same "repo identity: the primary sees the same claim" "$RC" 1

# ---- an absolute path inside a linked worktree is the same row as its repo-relative spelling
run hp claim --key PROJ-9210 --label lab --doc "$(mkdoc PROJ-9210-case.md)" --repo "$W/wt" "$W/wt/scripts/a1.sh"
same "abs path in a worktree: the claim exits 0" "$RC" 0
same "abs path in a worktree: the row sits under the repo-relative name" "$([ -e "$(rowf scripts/a1.sh)" ] && echo row || echo none)" row
run hp claim --key PROJ-9211 --label lab --doc "$DB" --repo "$R" scripts/a1.sh
same "abs path in a worktree: the repo-relative claim by another key is refused" "$RC" 1

# ---- --repo naming a plain subdirectory of the checkout is not a worktree root
run hp claim --key PROJ-9215 --label lab --doc "$(mkdoc PROJ-9215-case.md)" --repo "$R/scripts" "$R/scripts/sub1.sh"
same "repo subdirectory: the claim exits 0" "$RC" 0
same "repo subdirectory: the row keeps its full repo-relative name" "$([ -e "$(rowf scripts/sub1.sh)" ] && echo row || echo none)" row

# ---- an absolute bucket path outside the repo: seeded, held against a rival, and released with the launch
ABSF="$W/h/u/r/specs/abs-case.md"
DAB1="$(mkdoc PROJ-9212-case.md "> **Writes:** $ABSF")"
DAB2="$(mkdoc PROJ-9213-case.md "> **Writes:** $ABSF")"
run hp seed --key PROJ-9212 --label lab --doc "$DAB1" --repo "$R"
same "abs bucket path: the first seed passes" "$RC" 0
run hp seed --key PROJ-9213 --label lab --doc "$DAB2" --repo "$R"
same "abs bucket path: a rival seed is refused" "$RC" 1
run hp release --key PROJ-9212 --repo "$R" --doc "$DAB1"
run hp seed --key PROJ-9213 --label lab --doc "$DAB2" --repo "$R"
same "abs bucket path: release frees the row, so the rival seed passes" "$RC" 0

S8F="$W/h/u/r/specs/s8-case.md"
S8DA="$(mkdoc ZZS-9701-s8a.md "> **Writes:** $S8F scripts/s8-repo.sh")"
S8DB="$(mkdoc ZZS-9702-s8b.md "> **Writes:** $S8F scripts/s8-repo.sh")"
run hp seed --key ZZS-9703 --label lab --doc "$(mkdoc ZZS-9703-s8c.md '> **Writes:** scripts/s8-repo.sh')" --repo "$R"
same "S8 control, OFF absent: a repo file is claimed by seed" "$RC:$([ -e "$(rowf scripts/s8-repo.sh)" ] && echo row || echo none)" "0:row"
run hp release --key ZZS-9703 --repo "$R" --doc "$HANDOVER_DIR/u/r/ZZS-9703-s8c.md"
: > "$REG/OFF"
run hp seed --key ZZS-9701 --label lab --doc "$S8DA" --repo "$R"
same "S8 OFF present: seed of a brief naming a bucket file passes" "$RC" 0
same "S8 ... and claims an _abs row for it" "$([ -e "$REG/_abs/$(esc "$S8F")" ] && echo row || echo none)" row
same "S8 ... while the repo path in the same brief is skipped (no row)" "$([ -e "$(rowf scripts/s8-repo.sh)" ] && echo row || echo none)" none
run hp seed --key ZZS-9702 --label lab --doc "$S8DB" --repo "$R"
same "S8 OFF present: a second key's seed for the same bucket file exits 1" "$RC" 1
contains "S8 ... with a holds: line naming the holder" "$ERR" "holds: $S8F is held by ZZS-9701"
same "S8 ... and the second key made no repo row either" "$([ -e "$(rowf scripts/s8-repo.sh)" ] && echo row || echo none)" none
run hp release --key ZZS-9701 --repo "$R" --doc "$S8DA"
rm -f "$REG/OFF"

# ---- a key that is not a ticket key is a usage error and makes no row
run hp claim --key not-a-key --label lab --doc "$DB" --repo "$R" scripts/k1.sh
same "bad key: claim exits 2" "$RC" 2
same "bad key: claim makes no row" "$([ -e "$(rowf scripts/k1.sh)" ] && echo row || echo none)" none
run hp seed --key not-a-key --label lab --doc "$DAB1" --repo "$R"
same "bad key: seed exits 2" "$RC" 2
run hp claim --key $'PROJ-9216\n' --label lab --doc "$DB" --repo "$R" scripts/k2.sh
same "bad key: a trailing newline is refused too" "$RC" 2

# ---- a real file whose name looks like a grant sibling is never held (it would read as a grant)
run hp claim --key PROJ-9214 --label lab --doc "$DB" --repo "$R" scripts/x6.sh.grant.PROJ-42
same "grant-looking name: the claim passes" "$RC" 0
same "grant-looking name: no row is made" "$([ -e "$(rowf scripts/x6.sh.grant.PROJ-42)" ] && echo row || echo none)" none

# ---- an unreadable part of the bucket is a fault (unknown), never read as "no successor doc"
if [ "$(id -u)" != 0 ]; then
    put_row scripts/f9.sh PROJ-9220 alpha "$(mkdoc PROJ-9220-case.md)"
    mkdir -p "$HANDOVER_DIR/u/r/locked9"
    chmod 000 "$HANDOVER_DIR/u/r/locked9"
    before="$(ev_count)"
    run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/f9.sh
    chmod 755 "$HANDOVER_DIR/u/r/locked9"
    same "unreadable bucket subdir: the claim passes" "$RC" 0
    same "unreadable bucket subdir: the holder's row is not taken over" "$(cut -f1 "$(rowf scripts/f9.sh)")" PROJ-9220
    same "unreadable bucket subdir: one events.log line" "$(( $(ev_count) - before ))" 1
fi

# ---- F1: a crash is a fault (exit 2 and an events.log line), never a refusal (exit 1)
before="$(ev_count)"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" $'scripts/\xff-crash.sh'  # a lone surrogate: name.encode('utf-8') raises
same "F1 a crash exits 2, never 1 (1 means refused)" "$RC" 2
same "F1 ... and leaves one events.log line" "$(( $(ev_count) - before ))" 1
contains "F1 ... a fault line" "$(tail -n 1 "$EVENTS")" fault
if [ -n "$ERR" ]; then pass "F1 ... and says so on stderr"; else fail "F1 ... and says so on stderr"; fi

# ---- finding 2: git failing for a linked worktree is a fault, never a second slug
mkdir -p "$W/gitfail"
printf '#!/usr/bin/env bash\nexit 128\n' > "$W/gitfail/git"
chmod +x "$W/gitfail/git"
before="$(ev_count)"
run env PATH="$W/gitfail:$PATH" python3 -I "$SUT" claim --key PROJ-9301 --label lab --doc "$DB" --repo "$W/wt" scripts/g1.sh
same "F2 claim, git failing, --repo a linked worktree: fault, exit 2" "$RC" 2
same "F2 ... no row under the worktree's own slug" "$([ -e "$(rowf scripts/g1.sh "$W/wt")" ] && echo row || echo none)" none
same "F2 ... one events.log line" "$(( $(ev_count) - before ))" 1
run env PATH="$W/gitfail:$PATH" python3 -I "$SUT" read --repo "$W/wt"
same "F2 read, git failing, a linked worktree: exit 2, not an empty register" "$RC" 2
run env PATH="$W/gitfail:$PATH" python3 -I "$SUT" alive --repo "$W/wt" scripts/w1.sh
same "F2 alive, git failing, a linked worktree: exit 2, not dead" "$RC:$OUT" "2:"
run env PATH="$W/gitfail:$PATH" python3 -I "$SUT" claim --key PROJ-9302 --label lab --doc "$DB" --repo "$R" scripts/g2.sh
same "F2 git failing, --repo the primary checkout: the path as given is its identity, exit 0" "$RC" 0
same "F2 ... the row sits in the primary's directory" "$([ -e "$(rowf scripts/g2.sh)" ] && echo row || echo none)" row

# ---- findings 3 and 4: a rename alias is folded before the trust test, and an empty registry folds nothing
R2="$W/repo2"
mkdir -p "$R2/scripts/lib" "$R2/scripts/ci"
printf 'scripts/oldci\tscripts/ci\tdirectory\tfail\tx\tx\nscripts/oldx\tscripts/newx\tdirectory\tfail\tx\tx\n' > "$R2/scripts/lib/rename-aliases.tsv"
echo seed > "$R2/seed.txt"
git -C "$R2" init -q -b main || exit 1
git -C "$R2" add -A || exit 1
git -C "$R2" commit -q -m base || exit 1
run hp grant --key $K2 --repo "$R2" scripts/oldci/suite-tiers.tsv
same "F3 a grant on a trust path spelt by its old directory name exits 1" "$RC" 1
same "F3 ... and writes no grant" "$(find "$(slugdir "$R2")" -name '*.grant.*' 2>/dev/null | wc -l | tr -d ' ')" 0
run hp grant --key $K2 --repo "$R2" scripts/oldx/a.sh
same "F4 a grant on an aliased non-trust path exits 0" "$RC" 0
same "F4 ... and sits under the new spelling" "$([ -e "$(rowf scripts/newx/a.sh "$R2").grant.$K2" ] && echo grant || echo none)" grant
run hp claim --key PROJ-9303 --label lab --doc "$DB" --repo "$R2" scripts/oldx/b.sh
same "F4 a claim by the old spelling exits 0" "$RC" 0
same "F4 ... and the row sits under the new spelling" "$([ -e "$(rowf scripts/newx/b.sh "$R2")" ] && echo row || echo none)" row
run hp claim --key PROJ-9304 --label lab --doc "$DB" --repo "$R2" scripts/newx/b.sh
same "F4 the new spelling is the same file: refused" "$RC" 1
run hp claim --key PROJ-9303 --label lab --doc "$DB" --repo "$R" scripts/oldx/b.sh
same "F4 an empty registry: the claim exits 0" "$RC" 0
same "F4 ... and the path stays as written" "$([ -e "$(rowf scripts/oldx/b.sh)" ] && echo row || echo none)" row
run hp claim --key PROJ-9304 --label lab --doc "$DB" --repo "$R" scripts/newx/b.sh
same "F4 an empty registry: the new spelling is another file" "$RC" 0

# ---- finding 5: a path is normalised before it is matched against the repo
run hp claim --key PROJ-9310 --label lab --doc "$DB" --repo "$R" "$R/scripts/../../esc1.sh"
same "F5 a path that climbs out of the repo is not read as inside it" "$([ -e "$(rowf ../esc1.sh)" ] && echo row || echo none)" none
same "F5 ... it is an absolute path, under _abs" "$([ -e "$REG/_abs/$(esc "$W/esc1.sh")" ] && echo row || echo none)" row
run hp claim --key PROJ-9311 --label lab --doc "$DB" --repo "$R" "$R/../repo/scripts/esc2.sh"
same "F5 a path that leaves and re-enters the repo is inside it" "$([ -e "$(rowf scripts/esc2.sh)" ] && echo row || echo none)" row

# ---- finding 6: a doc that cannot be found, or a root that cannot be resolved, is put to the lock or reads unknown
run bash -c 'cd "$1" && shift && exec python3 -I "$@"' _ "$HANDOVER_DIR/u/r" "$SUT" claim --key PROJ-9320 --label lab --doc PROJ-9320-rel.md --repo "$R" scripts/m0.sh
same "F6 --doc is made absolute" "$(cut -f3 "$(rowf scripts/m0.sh)")" "$HANDOVER_DIR/u/r/PROJ-9320-rel.md"
GONE="$HANDOVER_DIR/u/r/PROJ-9321-gone.md"
put_row scripts/m1.sh PROJ-9321 alpha "$GONE"
: > "$W/ql-calls"
run env HOLDS_QUEUE_LOCK="$W/bin/ql-count" python3 -I "$SUT" claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/m1.sh
same "F6 a doc that is gone is still put to the lock (one sweep serves it)" "$(grep -cxF -- 'status --sweep' "$W/ql-calls")" 1
NOB="$W/nobucket/PROJ-9322-case.md"
put_row scripts/m2.sh PROJ-9322 alpha "$NOB"
: > "$W/ql-calls"
run env HOLDS_QUEUE_LOCK="$W/bin/ql-count" python3 -I "$SUT" claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/m2.sh
same "F6 a doc whose bucket is gone is still put to the lock (one sweep serves it)" "$(grep -cxF -- 'status --sweep' "$W/ql-calls")" 1
GL="$(mkdoc PROJ-9324-case.md)"
lock_hold "$GL"
rm -f "$GL"
put_row scripts/m4.sh PROJ-9324 alpha "$GL"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/m4.sh
same "F6 a doc that is gone, its lock still held: alive, refused" "$RC" 1
GR="$(mkdoc PROJ-9323-case.md)"
put_row scripts/m3.sh PROJ-9323 alpha "$GR"
mkdir -p "$W/nogit"
: > "$W/ql-free-calls"
before="$(ev_count)"
run bash -c 'cd "$1" && ql="$2" && shift 2 && exec env -u HANDOVER_DIR HOLDS_QUEUE_LOCK="$ql" python3 -I "$@"' _ "$W/nogit" "$W/bin/ql-free" "$SUT" claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/m3.sh
same "F6 a handover root that cannot be resolved passes (a fault)" "$RC" 0
same "F6 ... the holder's row is not taken over" "$(cut -f1 "$(rowf scripts/m3.sh)")" PROJ-9323
same "F6 ... one events.log line" "$(( $(ev_count) - before ))" 1
same "F6 ... and the lock was asked (one sweep)" "$(grep -cxF -- 'status --sweep' "$W/ql-free-calls")" 1

# ---- F6b: a gone RESUME-named doc with a free lock is dead, not unknown
GRS="$HANDOVER_DIR/u/r/PROJ-9340-N1-RESUME.md"
put_row scripts/rs1.sh PROJ-9340 alpha "$GRS"
before="$(ev_count)"
run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/rs1.sh
same "F6 a gone RESUME-named doc, lock free: the claim exits 0" "$RC" 0
same "F6 ... the holder is dead, the claim takes over" "$(cut -f1 "$(rowf scripts/rs1.sh)")" "$K2"
same "F6 ... as a takeover, not a fault" "$(tail -n +$((before + 1)) "$EVENTS" | cut -f2 | tr '\n' ' ')" "takeover "
run hp alive --repo "$R" scripts/rs1.sh
same "F6 ... and alive says the row is the taker's, never unknown" "$OUT" alive

# ---- F1b: argument parsing is inside the fault path too
mkdir -p "$W/gonecwd"
before="$(ev_count)"
run bash -c 'mkdir -p "$1" && cd "$1" && rmdir "$1" && shift && exec python3 -I "$@"' _ "$W/gonecwd" "$SUT" claim --key $K2 --label beta --doc rel.md --repo "$R" scripts/gc1.sh
same "F1 a removed cwd with a relative --doc exits 2, never 1" "$RC" 2
same "F1 ... and leaves one events.log line" "$(( $(ev_count) - before ))" 1

# ---- finding 7: read --keys does not drop a row it cannot read
R4="$W/repo4"
mkdir -p "$R4"
git -C "$R4" init -q -b main || exit 1
run hp claim --key PROJ-9330 --label lab --doc "$DB" --repo "$R4" scripts/z1.sh
run hp read --repo "$R4" --keys
same "F7 read --keys over readable rows exits 0" "$RC" 0
printf 'not a row\n' > "$(rowf scripts/z2.sh "$R4")"
printf 'PROJ-9331\tlab\t%s\tbogus-source\t\n' "$DB" > "$(rowf scripts/z3.sh "$R4")"
printf 'PROJ-9332\tlab\t\377\tbrief\t\n' > "$(rowf scripts/z5.sh "$R4")"
touch_ago 7200 "$(rowf scripts/z2.sh "$R4")" "$(rowf scripts/z3.sh "$R4")" "$(rowf scripts/z5.sh "$R4")"
run hp read --repo "$R4" --keys
same "F7 read --keys with unreadable rows still exits 0 (one junk row must not fault the whole read)" "$RC" 0
contains "F7 ... names the rows on stderr" "$ERR" scripts/z2.sh
contains "F7 ... a row with a recoverable key reads that key unknown, never free" "$OUT" "$(printf 'PROJ-9331\tunknown\t1')"
contains "F7 ... invalid UTF-8 after the key still reads that key unknown" "$OUT" "$(printf 'PROJ-9332\tunknown\t1')"
contains "F7 ... a row with no recoverable key reads ? unknown" "$OUT" "$(printf '?\tunknown\t1')"
contains "F7 ... and still lists the readable holder" "$OUT" PROJ-9330
rm -f "$(rowf scripts/z3.sh "$R4")"
printf 'PROJ-9330\tlab\t%s\tbogus-source\t\n' "$DB" > "$(rowf scripts/z4.sh "$R4")"
run hp read --repo "$R4" --keys
contains "F7 an unreadable row never frees its key: alive stays alive, the count includes the junk row" "$OUT" "$(printf 'PROJ-9330\talive\t2')"

# ---- F6c: a RESUME-named doc that cannot be read is a fault (unknown), never a dead holder
if [ "$(id -u)" != 0 ]; then
    GU="$(mkdoc PROJ-9350-N1-RESUME.md '# resume doc')"
    chmod 000 "$GU"
    put_row scripts/rs2.sh PROJ-9350 alpha "$GU"
    before="$(ev_count)"
    run hp claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/rs2.sh
    chmod 644 "$GU"
    same "F6c an unreadable RESUME doc under 24 h, lock free: the claim passes (a fault)" "$RC" 0
    same "F6c ... the holder's row is left in place" "$(cut -f1 "$(rowf scripts/rs2.sh)")" PROJ-9350
    same "F6c ... one events.log line, a fault" "$(tail -n +$((before + 1)) "$EVENTS" | cut -f2 | tr '\n' ' ')" "fault "
fi

# ---- F7b: a junk row of a key makes that key unknown even when its readable row is dead
R5="$W/repo5"
mkdir -p "$R5"
git -C "$R5" init -q -b main || exit 1
mkdir -p "$(slugdir "$R5")"
printf 'PROJ-9351\tlab\t%s\tbrief\t\n' "$(mkdoc PROJ-9351-case.md)" > "$(rowf scripts/a1.sh "$R5")"
printf 'PROJ-9351\tlab\t%s\tbogus-source\t\n' "$DB" > "$(rowf scripts/b1.sh "$R5")"
touch_ago 7200 "$(rowf scripts/a1.sh "$R5")" "$(rowf scripts/b1.sh "$R5")"
run hp read --repo "$R5" --keys
same "F7b read --keys: a dead row then a junk row of the same key reads that key unknown, never dead" "$(printf '%s\n' "$OUT" | grep '^PROJ-9351')" "$(printf 'PROJ-9351\tunknown\t2')"

# ---- Task 2: seed exit 3 on a claim fault, fallback doc, repoint, deadline, backfill
mkdir -p "$(slugdir)"
printf 'not a row\n' > "$(rowf scripts/t2bad.sh)"
DT1="$(mkdoc PROJ-9401-case.md '> **Writes:** scripts/t2bad.sh scripts/t2ok.sh')"
run hp seed --key PROJ-9401 --label seeder --doc "$DT1" --repo "$R"
same "T2 seed: a claim fault exits 3" "$RC" 3
same "T2 seed: the rows made before and after the fault are kept" "$(cut -f1 "$(rowf scripts/t2ok.sh)")" PROJ-9401

DT2P="$(mkdoc PROJ-9402-N1-case.md '> **Writes:** scripts/t2fb.sh')"
touch_ago 3600 "$DT2P"
DT2="$(mkdoc PROJ-9402-N1b-case-RESUME.md '# resume doc, no Writes line')"
run hp seed --key PROJ-9402 --label N1b --doc "$DT2" --repo "$R"
same "T2 seed: a doc with no Writes line falls back to the newest doc of the key that has one (exit 0)" "$RC" 0
same "T2 seed: the fallback row carries the new doc and label" "$(cut -f1,2,3 "$(rowf scripts/t2fb.sh)" | tr '\t' ' ')" "PROJ-9402 N1b $DT2"
DT3="$(mkdoc PROJ-9403-case-RESUME.md '# resume doc, nothing anywhere')"
run hp seed --key PROJ-9403 --label N3 --doc "$DT3" --repo "$R"
same "T2 seed: no Writes anywhere exits 0" "$RC" 0
same "T2 seed: ... and makes no row" "$(grep -rlF "$DT3" "$(slugdir)" 2>/dev/null | wc -l | tr -d ' ')" 0
# the fallback is for a RESUME doc only; a plain brief with no Writes line seeds nothing of its predecessor's
DT4P="$(mkdoc PROJ-9406-N1-case.md '> **Writes:** scripts/t2fb2.sh')"
touch_ago 3600 "$DT4P"
DT4="$(mkdoc PROJ-9406-N2-case.md '# plain brief, no Writes line')"
run hp seed --key PROJ-9406 --label N2 --doc "$DT4" --repo "$R"
same "T2 seed: a non-RESUME doc with no Writes line does not inherit the predecessor's files: exit 0, no row" "$RC|$([ -e "$(rowf scripts/t2fb2.sh)" ] && echo row || echo none)" "0|none"

put_row scripts/t2rp1.sh PROJ-9404 oldlabel "$HANDOVER_DIR/u/r/PROJ-9404-old.md"
put_row scripts/t2rp2.sh PROJ-9404 oldlabel "$HANDOVER_DIR/u/r/PROJ-9404-old.md"
put_row scripts/t2rp3.sh PROJ-9405 other "$HANDOVER_DIR/u/r/PROJ-9405-old.md"
other_before="$(cat "$(rowf scripts/t2rp3.sh)")"
run hp repoint --key PROJ-9404 --label newlabel --doc "$HANDOVER_DIR/u/r/PROJ-9404-new-RESUME.md" --repo "$R"
same "T2 repoint exits 0" "$RC" 0
same "T2 repoint: the key's first row has the new doc and label" "$(cut -f2,3 "$(rowf scripts/t2rp1.sh)" | tr '\t' ' ')" "newlabel $HANDOVER_DIR/u/r/PROJ-9404-new-RESUME.md"
same "T2 repoint: the key's second row too" "$(cut -f2 "$(rowf scripts/t2rp2.sh)")" newlabel
same "T2 repoint: another key's row is left alone" "$(cat "$(rowf scripts/t2rp3.sh)")" "$other_before"

put_row scripts/t2rp4.sh PROJ-9409 oldlabel "$HANDOVER_DIR/u/r/PROJ-9409-old.md"
rp4="$(rowf scripts/t2rp4.sh)"; rp4_before="$(cat "$rp4")"
run python3 -I -c "
import importlib.util, os
s = importlib.util.spec_from_file_location('holds', '$SUT'); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
def boom(d, name, text): raise OSError(28, 'No space left on device')
m.publish = boom
print(m.repoint_row(os.path.dirname('$rp4'), os.path.basename('$rp4'), 'PROJ-9409', 'newlabel', 'new.md'))
"
same "T2 repoint: a failed write reports a fault" "$OUT" fault
same "T2 repoint: ... and the original row is still there" "$(cat "$rp4" 2>/dev/null)" "$rp4_before"

# the race: a contender claims while repoint has the row renamed aside. It must not take the absent path.
put_row scripts/t2rp5.sh PROJ-9410 oldlabel "$HANDOVER_DIR/u/r/PROJ-9410-old.md"
rp5="$(rowf scripts/t2rp5.sh)"
run python3 -I -c "
import importlib.util, os
s = importlib.util.spec_from_file_location('holds', '$SUT'); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
m.LOCK_WAIT = 0.2
real, seen = os.rename, []
def racing(a, b):
    real(a, b)
    seen.append(m.claim_one('$R', None, 'scripts/t2rp5.sh', '$K2', 'beta', 'b.md', 'manual', ''))
os.rename = racing
print(m.repoint_row(os.path.dirname('$rp5'), os.path.basename('$rp5'), 'PROJ-9410', 'newlabel', 'new.md'), seen[0])
"
same "T2 repoint: a contender during the rename gets a fault, not the row" "$OUT" "repointed fault"
same "T2 repoint: ... and the key keeps its hold, repointed" "$(cut -f1,2 "$rp5" | tr '\t' ' ')" "PROJ-9410 newlabel"
same "T2 repoint: the lock leaves no file in the directory" "$(find "$(dirname "$rp5")" -name '%00*' | wc -l | tr -d ' ')" 0

DT4="$(mkdoc PROJ-9406-case.md '> **Writes:** scripts/t2fr.sh scripts/t2h1.sh scripts/t2h2.sh')"
put_row scripts/t2h1.sh PROJ-9407 holder1 "$(mkdoc PROJ-9407-case.md)"
put_row scripts/t2h2.sh PROJ-9408 holder2 "$(mkdoc PROJ-9408-case.md)"
printf '#!/usr/bin/env bash\necho call >> "%s/ql-hang-calls"\nexec sleep 30\n' "$W" > "$W/bin/ql-hang-count"; chmod 755 "$W/bin/ql-hang-count"
t0="$(date +%s)"
HOLDS_QUEUE_LOCK="$W/bin/ql-hang-count" run hp seed --key PROJ-9406 --label slow --doc "$DT4" --repo "$R" --deadline "$((t0 + 2))"
t1="$(date +%s)"
same "T2 seed: a hanging queue-lock stub passes the deadline, exit 3" "$RC" 3
same "T2 seed: ... inside 20 s (the deadline bounds the stub call)" "$([ "$((t1 - t0))" -lt 20 ] && echo yes || echo no)" yes
contains "T2 seed: ... and it is the between-claims check that stopped it" "$ERR" "deadline passed before"
same "T2 seed: ... after exactly one stub call" "$(wc -l < "$W/ql-hang-calls" | tr -d ' ')" 1
same "T2 seed: ... the row made before the deadline is kept" "$(cut -f1 "$(rowf scripts/t2fr.sh)")" PROJ-9406

# a holder with 10 docs and a hung lock script: the deadline is a ceiling for the whole row, not 15 s a doc
for i in 1 2 3 4 5 6 7 8 9 10; do mkdoc "PROJ-9430-N$i-case.md" '# doc' > /dev/null; done
touch_ago 7200 "$HANDOVER_DIR"/u/r/PROJ-9430-N*-case.md
put_row scripts/t2ten.sh PROJ-9430 ten "$HANDOVER_DIR/u/r/PROJ-9430-N1-case.md"
touch_ago 7200 "$(rowf scripts/t2ten.sh)"
: > "$W/ql-hang-calls"
DT10="$(mkdoc PROJ-9431-case.md '> **Writes:** scripts/t2ten.sh')"
t0="$(date +%s)"
HOLDS_QUEUE_LOCK="$W/bin/ql-hang-count" run hp seed --key PROJ-9431 --label ten --doc "$DT10" --repo "$R" --deadline "$((t0 + 1))"
t1="$(date +%s)"
same "T2 seed: a holder with 10 docs and a hung lock script ends inside 20 s" "$([ "$((t1 - t0))" -lt 20 ] && echo yes || echo no)" yes
same "T2 seed: ... with at most one stub call (past the deadline nothing is spawned)" "$([ "$(wc -l < "$W/ql-hang-calls" | tr -d ' ')" -le 1 ] && echo yes || echo no)" yes

# a deadline that passes inside the LAST claim (or the last repointed row) is still a passed deadline: exit 3
R2="$W/repo-last-row"; mkdir -p "$R2"; git -C "$R2" init -q -b main  # its own register: exactly one row, so only the check after the last row can fire
mkdir -p "$(slugdir "$R2")"
printf '%s\t%s\t%s\t%s\t%s\n' PROJ-9413 slowrp "$HANDOVER_DIR/u/r/PROJ-9413-old.md" brief '' > "$(rowf scripts/t2dl.sh "$R2")"
run python3 -I -c "
import importlib.util, time, argparse
s = importlib.util.spec_from_file_location('holds', '$SUT'); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
def slow_claim(*a, **k): time.sleep(1.2); return 'ok'
m.claim_one = slow_claim
print(m.seed_rows('$R', m.Judge('$R'), 'PROJ-9414', 'N1', 'd.md', '> **Writes:** scripts/t2last.sh', time.time() + 1)[0])
real_rp = m.repoint_row
def slow_rp(*a, **k): time.sleep(1.2); return real_rp(*a, **k)
m.repoint_row = slow_rp
print(m.op_repoint(argparse.Namespace(key='PROJ-9413', label='n', doc='d.md', repo='$R2', deadline=time.time() + 1)))
"
same "T2 seed and repoint: a deadline passed inside the last claim or row exits 3" "$OUT" "$(printf '3\n3')"

# repoint on 3 rows with a deadline that passes inside the first: it stops between rows, the later rows keep their old label
R3="$W/repo-three-rows"; mkdir -p "$R3"; git -C "$R3" init -q -b main
mkdir -p "$(slugdir "$R3")"
for f in a b c; do printf '%s\t%s\t%s\t%s\t%s\n' PROJ-9415 oldlab "$HANDOVER_DIR/u/r/PROJ-9415-old.md" brief '' > "$(rowf scripts/t2m$f.sh "$R3")"; done
run python3 -I -c "
import importlib.util, time, argparse
s = importlib.util.spec_from_file_location('holds', '$SUT'); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
real_rp = m.repoint_row
def slow_rp(*a, **k): time.sleep(1.2); return real_rp(*a, **k)
m.repoint_row = slow_rp
print(m.op_repoint(argparse.Namespace(key='PROJ-9415', label='newlab', doc='d.md', repo='$R3', deadline=time.time() + 1)))
"
same "T2 repoint: a deadline passed between rows exits 3" "$OUT" 3
same "T2 repoint: ... by the between-rows check, not the one after the last row" "$ERR" "holds: the repoint deadline passed"
same "T2 repoint: ... the first row is repointed, the later rows keep their label" "$(cut -f2 "$(rowf scripts/t2ma.sh "$R3")")|$(cut -f2 "$(rowf scripts/t2mb.sh "$R3")")|$(cut -f2 "$(rowf scripts/t2mc.sh "$R3")")" "newlab|oldlab|oldlab"

BM="$W/fleet.json"
BA="$(mkdoc PROJ-9410-N1-case.md '> **Writes:** scripts/t2ba.sh')"
BB="$(mkdoc PROJ-9411-N2-case.md "$(printf '> **Writes:** scripts/t2bb.sh\n\n## Results\n- 10:00 WRAPPED — done')")"
BC="$(mkdoc PROJ-9412-N3-case.md '> **Writes:** scripts/t2ba.sh')"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"},{"doc":"%s","label":"N2"},{"doc":"%s","label":"N3"}]}\n' "$BA" "$BB" "$BC" > "$BM"
run hp backfill --manifest "$BM" --repo "$R"
same "T2 backfill: an overlap is reported, not fatal (exit 0)" "$RC" 0
contains "T2 backfill: the overlap is named" "$OUT" "N3 overlap"
same "T2 backfill: a non-WRAPPED worker gets its row with its label" "$(cut -f1,2 "$(rowf scripts/t2ba.sh)" | tr '\t' ' ')" "PROJ-9410 N1"
same "T2 backfill: a WRAPPED worker gets none" "$([ -e "$(rowf scripts/t2bb.sh)" ] && echo row || echo none)" none
lock_hold "$BA"
touch_ago 7200 "$(rowf scripts/t2ba.sh)"
run hp alive --repo "$R" scripts/t2ba.sh
same "T2 backfill: a row past the grace with the worker's lock held reads alive" "$OUT" alive

# ---- merged PR first, sidecars, _abs keys, directory lines, sync-prs, gc, one lock sweep
G3M="$(mkdoc PROJ-9500-N1-case-RESUME.md '# resume doc, unwrapped, fresh')"
put_row scripts/t3m.sh PROJ-9500 alpha "$G3M" pr 4999
run env HOLDS_GH="$W/bin/gh-merged" python3 -I "$SUT" alive --repo "$R" scripts/t3m.sh
same "T3 a row whose own PR reads merged is dead, though a RESUME doc of its key is fresh" "$OUT" dead
put_row scripts/t3o.sh PROJ-9500 alpha "$G3M" pr 4999
run env HOLDS_GH="$W/bin/gh-open" python3 -I "$SUT" alive --repo "$R" scripts/t3o.sh
same "T3 ... a row whose PR is open stays alive" "$OUT" alive

mkdoc 'PROJ-9501-N1-case-RESUME.md.worker-preface.md' '# sidecar' > /dev/null
mkdoc 'PROJ-9501-N1-case-RESUME.md.worker-contract.md' '# sidecar' > /dev/null
put_row scripts/t3s.sh PROJ-9501 alpha "$HANDOVER_DIR/u/r/PROJ-9501-N1-case.md"
run hp alive --repo "$R" scripts/t3s.sh
same "T3 a .worker-preface.md / .worker-contract.md sidecar is never read as the key's RESUME doc" "$OUT" dead

AB3="$HANDOVER_DIR/u/r/specs/t3abs.md"
DAB3="$(mkdoc PROJ-9502-case.md "> **Writes:** $AB3")"
hp seed --key PROJ-9502 --label lab --doc "$DAB3" --repo "$R" > /dev/null 2>&1
run hp read --repo "$R" --keys
contains "T3 read --keys also walks _abs: a key holding only a bucket file is listed" "$OUT" "$(printf 'PROJ-9502\talive\t1')"
run hp read --repo "$W/no-such-repo-register" --keys
same "T3 read --keys with no repo directory: exit 0, and no repo row listed (_abs is shared by every repo)" "$RC:$(printf '%s\n' "$OUT" | grep -c '^PROJ-9351')" "0:0"

put_row scripts/t3tree/a.sh PROJ-9503 lab "$(mkdoc PROJ-9503-case.md)"
put_row scripts/t3tree/sub/b.sh PROJ-9503 lab "$(mkdoc PROJ-9503-case.md)"
put_row scripts/t3tree-other/c.sh PROJ-9503 lab "$(mkdoc PROJ-9503-case.md)"
printf 'scripts/t3tree/\n' > "$W/paths-tree"
run hp read --repo "$R" --paths-from "$W/paths-tree"
same "T3 a --paths-from line ending in / selects the rows under it (and not a sibling dir with the same prefix)" "$(printf '%s\n' "$OUT" | cut -f1 | sort | paste -sd, -)" "scripts/t3tree/a.sh,scripts/t3tree/sub/b.sh"

printf '5050\tfeat/himmel-9504-x\tfeat(x): [PROJ-9504] t\tscripts/t3pr.sh\n5050\tfeat/himmel-9504-x\tfeat(x): [PROJ-9504] t\tscripts/t3pr-live.sh\n' > "$W/pr-files.tsv"
put_row scripts/t3pr-live.sh PROJ-9599 other "$(mkdoc PROJ-9599-case.md)"
touch "$(rowf scripts/t3pr-live.sh)"
run env HOLDS_GH="$W/bin/gh-open" python3 -I "$SUT" sync-prs --repo "$R" --files-from "$W/pr-files.tsv"
same "T3 sync-prs exits 0" "$RC" 0
same "T3 sync-prs writes a pr row: key from the title, label branch:<head>, source pr, the PR number" "$(cut -f1,2,4,5 "$(rowf scripts/t3pr.sh)" | tr '\t' ' ')" "PROJ-9504 branch:feat/himmel-9504-x pr 5050"
same "T3 sync-prs leaves a file that has a live row alone" "$(cut -f1 "$(rowf scripts/t3pr-live.sh)")" PROJ-9599
printf '5051\tfeat/no-key\tno key in the title\tscripts/t3pr2.sh\n' > "$W/pr-files2.tsv"
run env HOLDS_GH="$W/bin/gh-open" python3 -I "$SUT" sync-prs --repo "$R" --files-from "$W/pr-files2.tsv"
same "T3 sync-prs: a title with no key uses PR-<n>" "$(cut -f1 "$(rowf scripts/t3pr2.sh)")" "PR-5051"

DHA="$(mkdoc "$K1-hold-a.md")"
lock_hold "$DHA"
put_row scripts/tdup.sh $K1 alpha "$DHA"
printf '5065\tfeat/no-key\tno key in the title\tscripts/tdup.sh\n' > "$W/pr-files-dup.tsv"
dup_denies() { grep -c "	deny	scripts/tdup.sh	PR-5065	$1\$" "$EVENTS" || true; }
run env HOLDS_GH="$W/bin/gh-open" python3 -I "$SUT" sync-prs --repo "$R" --files-from "$W/pr-files-dup.tsv"
same "sync-prs over a file a live row holds logs the deny" "$(dup_denies $K1)" 1
run env HOLDS_GH="$W/bin/gh-open" python3 -I "$SUT" sync-prs --repo "$R" --files-from "$W/pr-files-dup.tsv"
same "a second sync-prs over the same held file and the same holder logs no second deny" "$(dup_denies $K1)" 1
DHB="$(mkdoc "$K2-hold-b.md")"
lock_hold "$DHB"
put_row scripts/tdup.sh $K2 alpha "$DHB"
run env HOLDS_GH="$W/bin/gh-open" python3 -I "$SUT" sync-prs --repo "$R" --files-from "$W/pr-files-dup.tsv"
same "a changed holder on the same file is logged again" "$(dup_denies $K2)" 1
rm -f "$(rowf scripts/tdup.sh)"
run env HOLDS_GH="$W/bin/gh-open" python3 -I "$SUT" sync-prs --repo "$R" --files-from "$W/pr-files-dup.tsv"
put_row scripts/tdup.sh $K2 alpha "$DHB"
run env HOLDS_GH="$W/bin/gh-open" python3 -I "$SUT" sync-prs --repo "$R" --files-from "$W/pr-files-dup.tsv"
same "a deny that stopped and came back is logged again" "$(dup_denies $K2)" 2

put_row scripts/t3gc1.sh PROJ-9505 lab "$(mkdoc PROJ-9505-case.md)"
: > "$(rowf scripts/t3gc1.sh).grant.PROJ-9598"
put_row scripts/t3gc2.sh PROJ-9506 lab "$(mkdoc PROJ-9506-case.md)"
touch "$(rowf scripts/t3gc2.sh)"
run hp gc --repo "$R"
same "T3 gc exits 0" "$RC" 0
same "T3 gc removes a dead row" "$([ -e "$(rowf scripts/t3gc1.sh)" ] && echo row || echo none)" none
same "T3 gc removes a dead key's grant sibling" "$([ -e "$(rowf scripts/t3gc1.sh).grant.PROJ-9598" ] && echo grant || echo none)" none
same "T3 gc keeps an alive row" "$([ -e "$(rowf scripts/t3gc2.sh)" ] && echo row || echo none)" row

cat > "$W/bin/ql-sweep" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$W/ql-sweep-calls"
case "\$*" in "status --sweep"*) echo "slug=u__r__PROJ-9507-case session=s host=h age=1s status=OK"; exit 0 ;; esac
exit 1
STUB
chmod +x "$W/bin/ql-sweep"
D3A="$(mkdoc PROJ-9507-case.md)"; D3B="$(mkdoc PROJ-9508-case.md)"
put_row scripts/t3w1.sh PROJ-9507 lab "$D3A"
put_row scripts/t3w2.sh PROJ-9507 lab "$D3A"
put_row scripts/t3w3.sh PROJ-9508 lab "$D3B"
printf 'scripts/t3w1.sh\nscripts/t3w2.sh\nscripts/t3w3.sh\n' > "$W/paths-sweep"
: > "$W/ql-sweep-calls"
run env HOLDS_QUEUE_LOCK="$W/bin/ql-sweep" python3 -I "$SUT" read --repo "$R" --paths-from "$W/paths-sweep"
same "T3 one queue-lock status --sweep serves every doc of the read" "$(wc -l < "$W/ql-sweep-calls" | tr -d ' '):$(head -n 1 "$W/ql-sweep-calls")" "1:status --sweep"
same "T3 a doc whose lock slug the sweep lists reads alive" "$(printf '%s\n' "$OUT" | grep 't3w1.sh' | cut -f6)" alive
same "T3 a doc the sweep lists no lock for reads dead" "$(printf '%s\n' "$OUT" | grep 't3w3.sh' | cut -f6)" dead
printf '#!/usr/bin/env bash\necho "a record in a format this reader does not know"\nexit 0\n' > "$W/bin/ql-garbled"
chmod +x "$W/bin/ql-garbled"
run env HOLDS_QUEUE_LOCK="$W/bin/ql-garbled" python3 -I "$SUT" read --repo "$R" --paths-from "$W/paths-sweep"
same "T3 a sweep line it cannot parse makes the lock unknown, not free" "$(printf '%s\n' "$OUT" | grep 't3w3.sh' | cut -f6)" unknown
printf '#!/usr/bin/env bash\necho "sweep: no held locks"\nexit 0\n' > "$W/bin/ql-none"
chmod +x "$W/bin/ql-none"
run env HOLDS_QUEUE_LOCK="$W/bin/ql-none" python3 -I "$SUT" read --repo "$R" --paths-from "$W/paths-sweep"
same "T3 a sweep that says no held locks leaves every doc free, so its rows read dead" "$(printf '%s\n' "$OUT" | grep 't3w3.sh' | cut -f6)" dead

# a row freshened after it was judged dead is live again: remove_dead keeps it when the mtime it was judged at has moved
put_row scripts/t3gc3.sh PROJ-9507 lab "$(mkdoc PROJ-9507-case.md)"
run python3 -I -c 'import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("holds", sys.argv[1]); h = importlib.util.module_from_spec(spec); spec.loader.exec_module(h)
d, n = os.path.split(sys.argv[2]); st, f = h.read_row(sys.argv[2])
print(h.remove_dead(d, n, f, os.path.getmtime(sys.argv[2]) - 100))' "$SUT" "$(rowf scripts/t3gc3.sh)"
same "T3 gc keeps a row whose mtime moved since it was judged dead" "$OUT:$([ -e "$(rowf scripts/t3gc3.sh)" ] && echo row || echo none)" "False:row"

# ---- grant routes: the chief grants a trust-path hold from its own locked doc; the operator grants any path at a terminal
# tty_run <typed answer> <cmd...>: run cmd on a pseudo-terminal (stdin and stderr a TTY, CLAUDECODE unset) and type the
# answer when it asks for the path; OUT is what it printed, RC its exit code. The Claude Code markers (CLAUDECODE,
# CLAUDE_CODE_*) are stripped, as in an operator's own terminal
tty_run() {
    OUT=$(env -u CLAUDECODE python3 -I -c '
import os, pty, sys
pid, fd = pty.fork()
if pid == 0:
    os.execvpe(sys.argv[2], sys.argv[2:], {k: v for k, v in os.environ.items() if not (k == "CLAUDECODE" or k.startswith("CLAUDE_CODE_"))})
out, sent = b"", False
while True:
    try:
        b = os.read(fd, 4096)
    except OSError:
        break
    if not b:
        break
    out += b
    if not sent and b"type the path" in out.lower():
        os.write(fd, sys.argv[1].encode() + b"\n")
        sent = True
st = os.waitpid(pid, 0)[1]
sys.stdout.write(out.decode("utf-8", "replace"))
sys.exit(os.waitstatus_to_exitcode(st))' "$@")
    RC=$?
}
grantf() { printf '%s.grant.%s' "$(rowf "$1")" "$2"; }
# chief_lock <doc> <claude session id> [<lock token>]: hold doc's lock from Claude session <id> (its transcript is the
# lock's liveness marker); me_session <id>: make <id> the Claude session of this suite's process, an ancestor of every call
chief_lock() {
    mkdir -p "$CLAUDE_CONFIG_DIR/projects/p"
    : > "$CLAUDE_CONFIG_DIR/projects/p/$2.jsonl"
    CLAUDE_CODE_SESSION_ID="$2" bash "$QL" acquire "$1" "${3:-sess-$(basename "$1")}" > /dev/null 2>&1
}
me_session() { mkdir -p "$CLAUDE_CONFIG_DIR/sessions"; printf '{"pid":%d,"sessionId":"%s"}\n' "$$" "$1" > "$CLAUDE_CONFIG_DIR/sessions/$$.json"; }
# noclaude <cmd...>: run cmd with the Claude Code markers stripped
noclaude() { python3 -I -c 'import os, sys; os.execvpe(sys.argv[1], sys.argv[1:], {k: v for k, v in os.environ.items() if not (k == "CLAUDECODE" or k.startswith("CLAUDE_CODE_"))})' "$@"; }
me_session sid-chief
DCH="$(mkdoc PROJ-9218-chief.md)"
chief_lock "$DCH" sid-chief chief-sess-9218
run hp grant --key PROJ-9201 --repo "$R" --chief-doc "$DCH" scripts/check-ci.sh
same "C1 a chief holding its own doc's lock grants a trust path" "$RC" 0
same "C1 ... the grant file says grantor=chief and the chief's session" "$(cut -f3,4 "$(grantf scripts/check-ci.sh PROJ-9201)" 2>/dev/null)" "$(printf 'chief\tchief-sess-9218')"
contains "C1 ... and events.log records the grantor and session" "$(tail -n 1 "$EVENTS")" "grantor=chief session=chief-sess-9218"
run env HIMMEL_CONSOLE_DOC="$DCH" python3 -I "$SUT" grant --key PROJ-9202 --repo "$R" scripts/check-ci.sh
same "C2 the chief doc defaults to HIMMEL_CONSOLE_DOC, the chief session's own doc" "$RC" 0
DCX="$(mkdoc PROJ-9218-other-chief.md)"
lock_hold "$DCX" other-chief-sess
run env HIMMEL_CONSOLE_DOC="$DCH" python3 -I "$SUT" grant --key PROJ-9213 --repo "$R" --chief-doc "$DCX" scripts/check-ci.sh
same "C2 a chief session naming another chief's locked doc: refused" "$RC" 1
same "C2 ... and writes no grant" "$([ -e "$(grantf scripts/check-ci.sh PROJ-9213)" ] && echo grant || echo none)" none
run hp grant --key PROJ-9203 --repo "$R" --chief-doc "$(mkdoc PROJ-9218-free-chief.md)" scripts/check-ci.sh
same "C3 a chief doc whose lock is not held: refused" "$RC" 1
same "C3 ... and writes no grant" "$([ -e "$(grantf scripts/check-ci.sh PROJ-9203)" ] && echo grant || echo none)" none
DCO="$(mkdoc PROJ-9218-otherhost-chief.md)"
chief_lock "$DCO" sid-chief
owner_set "$(lock_dir_of "$DCO")" host elsewhere.invalid
run hp grant --key PROJ-9204 --repo "$R" --chief-doc "$DCO" scripts/check-ci.sh
same "C3 a chief doc locked on another host: refused" "$RC" 1
DCS="$(mkdoc PROJ-9218-stale-chief.md)"
lock_hold "$DCS"
owner_set "$(lock_dir_of "$DCS")" heartbeat 2020-01-01T00:00:00Z
run hp grant --key PROJ-9214 --repo "$R" --chief-doc "$DCS" scripts/check-ci.sh
same "C3 a chief doc whose lock is STALE: refused" "$RC" 1
contains "C3 ... because the lock is not held fresh" "$ERR" "status rc 12"
DCU="$(mkdoc PROJ-9218-garbled-chief.md)"
chief_lock "$DCU" sid-chief
owner_set "$(lock_dir_of "$DCU")" heartbeat not-a-time
bash "$QL" status "$DCU" > /dev/null 2>&1
same "C3 control: queue-lock reads an unparsable heartbeat as FRESH" "$?" 11
run hp grant --key PROJ-9215 --repo "$R" --chief-doc "$DCU" scripts/check-ci.sh
same "C3 a chief lock with an unparsable heartbeat: refused for a grant" "$RC" 1
contains "C3 ... the refusal names the heartbeat" "$ERR" "unparsable heartbeat"
DCW="$(mkdoc PROJ-9218-N9-worker-2026-11-05.md)"
chief_lock "$DCW" sid-chief
run hp grant --key PROJ-9216 --repo "$R" --chief-doc "$DCW" scripts/check-ci.sh
same "C8 a worker naming its own held worker doc: refused" "$RC" 1
contains "C8 ... because it is not a chief doc" "$ERR" "is not a chief doc"
DCA="$(mkdoc PROJ-9218-another-chief.md)"
chief_lock "$DCA" sid-another
run hp grant --key PROJ-9217 --repo "$R" --chief-doc "$DCA" scripts/check-ci.sh
same "C8 a caller whose ancestry lacks the lock's holder session: refused" "$RC" 1
contains "C8 ... the refusal says the holder is not this caller" "$ERR" "not this caller"
# a Claude session nested under the chief (a subagent, a nested claude): its own session file is nearer than the chief's
run bash -c 'f="$CLAUDE_CONFIG_DIR/sessions/$$.json"; printf "{\"pid\":%d,\"sessionId\":\"sid-nested\"}\n" "$$" > "$f"; python3 -I "$1" grant --key PROJ-9218 --repo "$2" --chief-doc "$3" scripts/check-ci.sh; rc=$?; rm -f "$f"; exit "$rc"' _ "$SUT" "$R" "$DCH"
same "C8 a Claude session nested under the chief, naming the chief's held doc: refused" "$RC" 1
contains "C8 ... the refusal says the holder is not this caller" "$ERR" "not this caller"
DCN="$(mkdoc PROJ-9218-nolive-chief.md)"
lock_hold "$DCN"
run hp grant --key PROJ-9219 --repo "$R" --chief-doc "$DCN" scripts/check-ci.sh
same "C8 a chief lock with no holder session marker: refused" "$RC" 1
same "C8 ... and none of these writes a grant" "$(find "$(slugdir)" -name '*.grant.PROJ-921[4-9]' | wc -l | tr -d ' ')" 0
run hp grant --key PROJ-9205 --repo "$R" scripts/check-ci.sh
same "C4 a trust path with no chief doc and no terminal: refused" "$RC" 1
contains "C4 ... the refusal prints the chief's command" "$ERR" "--chief-doc"
run env CLAUDECODE=1 python3 -I "$SUT" grant --key PROJ-9205 --repo "$R" scripts/check-ci.sh </dev/null
same "C4 a ! line (no terminal, CLAUDECODE set) is refused on the operator route" "$RC" 1
contains "C4 ... the refusal says a ! line is no operator terminal" "$ERR" "not a ! line in a Claude window"
contains "C4 ... and sends the operator in a Claude window to the chief" "$ERR" "the operator asks the chief, who stamps the grant"
same "C4 ... and writes no grant" "$([ -e "$(grantf scripts/check-ci.sh PROJ-9205)" ] && echo grant || echo none)" none
run env HIMMEL_CONSOLE_LEG=1 python3 -I "$SUT" grant --key PROJ-9206 --repo "$R" --chief-doc "$DCH" scripts/check-ci.sh
same "C5 a worker session naming a held chief doc is still refused" "$RC" 1
run hp grant --key PROJ-9207 --repo "$R" --chief-doc "$DCH" .claude/settings.json
same "C6 the chief cannot grant a settings path" "$RC" 1
contains "C6 ... the refusal says the operator grants it at a terminal" "$ERR" "operator"
run hp grant --key PROJ-9207 --repo "$R" --chief-doc "$DCH" .github/workflows/ci.yml
same "C6 the chief cannot grant a .github/ path" "$RC" 1
same "C6 ... and writes no grant" "$(find "$(slugdir)" -name '*.grant.PROJ-9207' | wc -l | tr -d ' ')" 0
same "C7 grant-route: a trust path is the chief's" "$(hp grant-route --repo "$R" scripts/check-ci.sh)" chief
same "C7 grant-route: a settings path is the operator's" "$(hp grant-route --repo "$R" .claude/settings.json)" operator
same "C7 grant-route: any other path is any" "$(hp grant-route --repo "$R" scripts/c01.sh)" any
tty_run scripts/check-ci.sh python3 -I "$SUT" grant --key PROJ-9208 --repo "$R" scripts/check-ci.sh
same "O1 the operator at a terminal who types the path back grants a trust path" "$RC" 0
same "O1 ... the grant file says grantor=operator" "$(cut -f3 "$(grantf scripts/check-ci.sh PROJ-9208)" 2>/dev/null)" operator
contains "O1 ... and events.log records it" "$(tail -n 1 "$EVENTS")" "grantor=operator"
tty_run .claude/settings.json python3 -I "$SUT" grant --key PROJ-9209 --repo "$R" .claude/settings.json
same "O2 the operator at a terminal grants a settings path" "$RC" 0
same "O2 ... recorded grantor=operator" "$(cut -f3 "$(grantf .claude/settings.json PROJ-9209)" 2>/dev/null)" operator
tty_run scripts/other.sh python3 -I "$SUT" grant --key PROJ-9210 --repo "$R" scripts/check-ci.sh
same "O3 a wrong path typed back: refused" "$RC" 1
same "O3 ... and writes no grant" "$([ -e "$(grantf scripts/check-ci.sh PROJ-9210)" ] && echo grant || echo none)" none
tty_run scripts/check-ci.sh env CLAUDECODE=1 python3 -I "$SUT" grant --key PROJ-9211 --repo "$R" scripts/check-ci.sh
same "O4 a terminal inside a Claude Code session (CLAUDECODE set) is no operator: refused" "$RC" 1
tty_run scripts/check-ci.sh env HIMMEL_CONSOLE_LEG=1 python3 -I "$SUT" grant --key PROJ-9212 --repo "$R" scripts/check-ci.sh
same "O5 a worker session at a terminal is refused" "$RC" 1
tty_run scripts/check-ci.sh env CLAUDE_CODE_ENTRYPOINT=cli python3 -I "$SUT" grant --key PROJ-9220 --repo "$R" scripts/check-ci.sh
same "O6 a terminal carrying a CLAUDE_CODE_* marker is no operator: refused" "$RC" 1
OUT=$(printf 'scripts/check-ci.sh\n' | noclaude python3 -I "$SUT" grant --key PROJ-9221 --repo "$R" scripts/check-ci.sh 2>&1); RC=$?
same "O7 a non-TTY stdin typing the right path, markers unset: refused" "$RC" 1
same "O7 ... and none of these writes a grant" "$(find "$(slugdir)" -name '*.grant.PROJ-922[01]' | wc -l | tr -d ' ')" 0

# ---- the register stays true on its own: on seeds, gc drops Done keys, summary and asks feed the tick
# (a) `on` runs backfill for the chief's fleet manifest: workers launched while the barrier was off get rows
R9="$W/repo-9186"; mkdir -p "$R9"; git -C "$R9" init -q -b main
S1="$(mkdoc PROJ-9601-N1-case.md '> **Writes:** scripts/s9601.sh')"
S2="$(mkdoc PROJ-9602-N2-case.md '> **Writes:** scripts/s9602.sh')"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"},{"doc":"%s","label":"N2"}]}\n' "$S1" "$S2" > "$W/fleet-9186.json"
run hp off --reason "9186 seeding"
same "9186 off writes the sentinel" "$RC" 0
run hp on --workers-from "$W/fleet-9186.json" --repo "$R9"
same "9186 on with a manifest exits 0" "$RC" 0
run hp read --repo "$R9" --keys
contains "9186 after off then on, the first manifest worker's key has rows" "$OUT" "PROJ-9601"
contains "9186 after off then on, the second manifest worker's key has rows" "$OUT" "PROJ-9602"
run hp on
same "9186 on with no manifest is the plain sentinel removal (exit 0)" "$RC" 0

# (b) gc drops brief and pr rows of a Done key or a merged PR, and keeps those of an open one (control)
mkdir -p "$W/mirror9186"
printf -- '---\nkey: "PROJ-9611"\nstatus: "Done"\nstatusCategory: "Done"\n---\n' > "$W/mirror9186/PROJ-9611.md"
printf -- '---\nkey: "PROJ-9613"\nstatus: "In Progress"\nstatusCategory: "In Progress"\n---\n' > "$W/mirror9186/PROJ-9613.md"
cat > "$W/bin/gh-bynum" <<'STUB'
#!/usr/bin/env bash
case "$3" in 4701) echo MERGED ;; *) echo OPEN ;; esac
STUB
chmod +x "$W/bin/gh-bynum"
G1="$(mkdoc PROJ-9611-case.md)"; lock_hold "$G1"   # the Done key's worker still holds its lock: alive to the judge
G2="$(mkdoc PROJ-9612-case.md)"
G3="$(mkdoc PROJ-9613-case.md)"
put_row scripts/g9611.sh PROJ-9611 lab "$G1" brief "" "$R9"
put_row scripts/g9612.sh PROJ-9612 lab "$G2" pr 4701 "$R9"
put_row scripts/g9613.sh PROJ-9613 lab "$G3" pr 4702 "$R9"
: > "$(rowf scripts/g9611.sh "$R9").grant.PROJ-9699"
run env HOLDS_GH="$W/bin/gh-bynum" HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" gc --repo "$R9"
same "9186 gc exits 0" "$RC" 0
same "9186 gc removes the brief row of a key the mirror says is Done, though its worker's lock is held" "$([ -e "$(rowf scripts/g9611.sh "$R9")" ] && echo row || echo none)" none
same "9186 gc removes the grant siblings of that key's row" "$([ -e "$(rowf scripts/g9611.sh "$R9").grant.PROJ-9699" ] && echo grant || echo none)" none
same "9186 gc removes the pr row whose PR reads merged" "$([ -e "$(rowf scripts/g9612.sh "$R9")" ] && echo row || echo none)" none
same "9186 gc keeps the row of an open PR on an in-progress key (control)" "$([ -e "$(rowf scripts/g9613.sh "$R9")" ] && echo row || echo none)" row

# (c) summary: live workers with no rows / stale rows / pending trust-path asks, from local state only
R10="$W/repo-9186-summary"; mkdir -p "$R10/scripts/lib"; git -C "$R10" init -q -b main
: > "$R10/scripts/lib/rename-aliases.tsv"
L1="$(mkdoc PROJ-9621-N1-case.md '> **Writes:** scripts/s9621.sh')"      # live, has Writes, no rows
L2="$(mkdoc PROJ-9622-N2-case.md '# a doc with no Writes line')"          # live, nothing to hold: not counted
put_row scripts/s9623.sh PROJ-9611 lab "$G1" brief "" "$R10"             # a stale row (Done key)
put_row scripts/s9624.sh PROJ-9613 lab "$G3" pr 4702 "$R10"               # a pr row whose PR is still open
put_row scripts/check-ci.sh PROJ-9625 holder "$(mkdoc PROJ-9625-case.md)" brief "" "$R10"
lock_hold "$(mkdoc PROJ-9625-case.md)"
run hp claim --key PROJ-9626 --label asker --doc "$(mkdoc PROJ-9626-case.md)" --repo "$R10" scripts/check-ci.sh
same "9186 a claim on a held trust path is refused (the deny the ask is read from)" "$RC" 1
OUT=$(printf '%s\n%s\n' "$L1" "$L2" | env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" summary --repo "$R10" --live-docs - --open-prs '#4702' 2>/dev/null)
same "9186 summary: one live worker with no rows, one stale row, one pending trust-path ask" "$OUT" "1/1/1"
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10"
KIT_P="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)"; KIT_P="${KIT_P%/.git}"  # the checkout holds.py runs from, not the repo --repo names (R10 has no kit)
same "9186 asks names the key, the path, the full paste-ready grant command located from the running kit, and the kind (R3.3)" "$OUT" "$(printf 'PROJ-9626\tscripts/check-ci.sh\tPROJ-9625\tpython3 -I %s/scripts/handover/chief-kit/holds.py grant --key PROJ-9626 --repo %s scripts/check-ci.sh\thold-ask-chief' "$KIT_P" "$R10")"
R11="$W/repo-r33-operator"; mkdir -p "$R11/scripts/lib"; git -C "$R11" init -q -b main
: > "$R11/scripts/lib/rename-aliases.tsv"
put_row .github/workflows/ci.yml PROJ-9625 holder "$(mkdoc PROJ-9625-case.md)" brief "" "$R11"
run hp claim --key PROJ-9626 --label asker --doc "$(mkdoc PROJ-9626-case.md)" --repo "$R11" .github/workflows/ci.yml
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R11"
same "R3.3 an ask on a CI workflow prints hold-ask-operator as field 5" "$(printf '%s' "$OUT" | cut -f5)" hold-ask-operator
same "R3.3 ... in a five-field line" "$(printf '%s' "$OUT" | awk -F'\t' '{print NF}')" 5
OUT=$(printf '%s\n' "$L1" | env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" summary --repo "$R10" --live-docs - --open-prs none 2>/dev/null)
same "9186 summary: with no open PR the pr row is stale too (2), no other count moves" "$OUT" "1/2/1"
D9626="$(mkdoc PROJ-9626-case.md)"
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10" --open-prs '#4702'
same "10632 an ask whose asker has no lock and no row on an open PR is dropped" "$RC:$OUT" "0:"
printf 'PROJ-9626\tlab\n' > "$(rowf scripts/s9626b.sh "$R10")"
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10" --open-prs '#4702'
same "10632 an unparseable row of the asker's key keeps the ask" "$RC:$(printf '%s' "$OUT" | cut -f1)" "0:PROJ-9626"
printf 'junk\n' > "$(rowf scripts/s9626b.sh "$R10")"
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10" --open-prs '#4702'
same "10632 an unparseable row whose key cannot be read keeps every ask" "$RC:$(printf '%s' "$OUT" | cut -f1)" "0:PROJ-9626"
rm -f "$(rowf scripts/s9626b.sh "$R10")"
put_row scripts/s9626.sh PROJ-9626 lab "$D9626" pr 4702 "$R10"
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10" --open-prs '#4702'
same "10632 the asker's row on an open PR keeps the ask" "$RC:$(printf '%s' "$OUT" | cut -f1,5)" "$(printf '0:PROJ-9626\thold-ask-chief')"
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10" --open-prs none
same "10632 the same row once its PR is no longer open drops the ask" "$RC:$OUT" "0:"
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10" --open-prs '?'
same "10632 an unread open-PR list (?) keeps the ask" "$RC:$(printf '%s' "$OUT" | cut -f1)" "0:PROJ-9626"
run env HOLDS_QUEUE_LOCK="$W/bin/ql-rc1" HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10" --open-prs none
same "10632 a queue-lock sweep that fails keeps the ask" "$RC:$(printf '%s' "$OUT" | cut -f1)" "0:PROJ-9626"
lock_hold "$D9626"
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10" --open-prs none
same "10632 a live worker (its lock held) keeps the ask with no open PR" "$RC:$(printf '%s' "$OUT" | cut -f1)" "0:PROJ-9626"
rm -f "$(rowf scripts/s9626.sh "$R10")"
: > "$(rowf scripts/check-ci.sh "$R10").grant.PROJ-9626"
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10"
same "9186 a granted ask is no longer pending" "$OUT" ""
printf '%s\tdeny\tscripts/ci/free-11544.sh\tPROJ-11544\tnobody\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$EVENTS"
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10"
same "11544 a deny of a trust path nobody holds is a pending chief ask" "$RC:$(printf '%s' "$OUT" | cut -f1-3,5)" "$(printf '0:PROJ-11544\tscripts/ci/free-11544.sh\tnobody\thold-ask-chief')"
put_row scripts/ci/free-11544.sh PROJ-9627 holder "$(mkdoc PROJ-9627-case.md)" brief "" "$R10"
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10"
same "11544 a nobody ask stays pending over a row of another key (a dead holder's)" "$RC:$(printf '%s' "$OUT" | cut -f1)" "0:PROJ-11544"
put_row scripts/ci/free-11544.sh PROJ-11544 asker "$(mkdoc PROJ-11544-case.md)" claim "" "$R10"
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10"
same "11544 a nobody ask drops once the asker holds the path" "$RC:$OUT" "0:"
rm -f "$(rowf scripts/ci/free-11544.sh "$R10")"
put_row scripts/ci/dead-11544.sh PROJ-9627 holder "$(mkdoc PROJ-9627-case.md)" brief "" "$R10"
before="$(ev_count)"
run hp claim --key PROJ-11545 --label asker --doc "$(mkdoc PROJ-11545-case.md)" --repo "$R10" --free-route scripts/ci/dead-11544.sh
same "11544 claim --free-route on a dead holder's trust-path row: exit 1" "$RC" 1
contains "11544 ... names the route" "$ERR" "holds-free: chief"
same "11544 ... takes nothing over" "$(cut -f1 "$(rowf scripts/ci/dead-11544.sh "$R10")")" PROJ-9627
same "11544 ... logs one deny naming no holder" "$(ev_count):$(tail -n 1 "$EVENTS" | cut -f2-5)" "$((before + 1)):$(printf 'deny\tscripts/ci/dead-11544.sh\tPROJ-11545\tnobody')"
run hp claim --key PROJ-11545 --label asker --doc "$(mkdoc PROJ-11545-case.md)" --repo "$R10" --free-route scripts/d-11544.sh
same "11544 claim --free-route on a non-trust path: claimed (exit 0)" "$RC" 0
put_row scripts/d-11544.sh PROJ-9627 holder "$(mkdoc PROJ-9627-case.md)" brief "" "$R10"
run hp claim --key PROJ-11545 --label asker --doc "$(mkdoc PROJ-11545-case.md)" --repo "$R10" --free-route scripts/d-11544.sh
same "11544 claim --free-route on a dead holder's non-trust row: taken over (exit 0)" "$RC:$(cut -f1 "$(rowf scripts/d-11544.sh "$R10")")" 0:PROJ-11545
run hp claim --key PROJ-11545 --label asker --doc "$(mkdoc PROJ-11545-case.md)" --repo "$R10" scripts/ci/dead-11544.sh
same "11544 claim with no --free-route still takes a dead holder's trust-path row over" "$RC:$(cut -f1 "$(rowf scripts/ci/dead-11544.sh "$R10")")" 0:PROJ-11545
: > "$(rowf scripts/ci/free-11544.sh "$R10").grant.PROJ-11544"
run env HOLDS_MIRROR="$W/mirror9186" python3 -I "$SUT" asks --repo "$R10"
same "11544 a granted free ask is no longer pending" "$RC:$OUT" "0:"
run hp summary --repo "$W/repo-9186-no-register"
same "9186 summary prints nothing when this repo has never had a register directory" "$RC:$OUT" "0:"
if [ "$(id -u)" != 0 ]; then  # root reads a mode-000 directory
    chmod 000 "$(slugdir "$R10")"
    run hp summary --repo "$R10"
    chmod 755 "$(slugdir "$R10")"
    same "9186 summary on an unreadable register directory exits 3 with no count (the tick shows hreg=?)" "$RC:$OUT" "3:"
fi

# the refusal text names the route that exists
put_row scripts/r9186.sh PROJ-9628 lab "$(mkdoc PROJ-9628-case.md)" brief "" "$R9"
touch "$(rowf scripts/r9186.sh "$R9")"
run hp claim --key PROJ-9627 --label asker --doc "$(mkdoc PROJ-9627-case.md)" --repo "$R9" scripts/r9186.sh
case "$ERR" in *"ask your chief: HOLD-ASK"*) fail "9186 the refusal no longer names the HOLD-ASK route that has no consumer" ;; *) pass "9186 the refusal no longer names the HOLD-ASK route that has no consumer" ;; esac
same "8725 the path off every list routes any" "$(hp grant-route --repo "$R9" scripts/r9186.sh)" any
contains "8725 route any: the refusal sends a HOLD-ASK" "$ERR" "Message your chief: HOLD-ASK scripts/r9186.sh PROJ-9627"
case "$ERR" in *WRITE_HOLD_OK*) fail "8725 route any: the refusal does not name the bypass" ;; *) pass "8725 route any: the refusal does not name the bypass" ;; esac
# refused_text <path> <asker key>: a live rival's row on the path, then that asker's claim; $ERR is the refusal
refused_text() {
    local rival=PROJ-9628
    put_row "$1" "$rival" lab "$(mkdoc "$rival-case.md")" brief "" "$R9"
    touch "$(rowf "$1" "$R9")"
    run hp claim --key "$2" --label asker --doc "$(mkdoc "$2-case.md")" --repo "$R9" "$1"
}
same "8725 scripts/check-ci.sh routes chief" "$(hp grant-route --repo "$R9" scripts/check-ci.sh)" chief
refused_text scripts/check-ci.sh PROJ-9626
same "8725 route chief: the claim is refused" "$RC" 1
contains "9186 the refusal tells the worker the chief sees the deny on its tick and grants it" "$ERR" "hreg="
contains "8725 route chief: the refusal names the chief's stamp" "$ERR" "can stamp a grant with --chief-doc"
contains "8725 route chief: the refusal names waiting and the bypass launch" "$ERR" "Otherwise wait for its release, or the operator launches with WRITE_HOLD_OK=1"
contains "R4.5 the trust-path refusal says the operator is paged if the ask is still pending after 30 minutes" "$ERR" "the operator is paged if the ask is still pending after 30 minutes"
case "$ERR" in *"the operator is paged with the grant command"*) fail "R4.5 ... and no longer says the operator is paged now" ;; *) pass "R4.5 ... and no longer says the operator is paged now" ;; esac
case "$ERR" in *HOLD-ASK*) fail "8725 route chief: the refusal sends no HOLD-ASK" ;; *) pass "8725 route chief: the refusal sends no HOLD-ASK" ;; esac
same "8725 a CI workflow routes operator" "$(hp grant-route --repo "$R9" .github/workflows/x.yml)" operator
refused_text .github/workflows/x.yml PROJ-9625
same "8725 route operator: the claim is refused" "$RC" 1
contains "8725 route operator: only the operator grants" "$ERR" "only the operator grants it"
contains "8725 route operator: the refusal names waiting and the bypass launch" "$ERR" "Otherwise wait for its release, or the operator launches with WRITE_HOLD_OK=1"
case "$ERR" in *--chief-doc*|*HOLD-ASK*) fail "8725 route operator: the refusal names no chief stamp and no HOLD-ASK" ;; *) pass "8725 route operator: the refusal names no chief stamp and no HOLD-ASK" ;; esac
# copy_claim <list content for printf %b, or - for no list> <path> <asker key>: the same claim, by a holds.py copy beside that
# list. Every caller reads rc 1 as a deny and passes on rc 2, so a bad list must leave the deny a deny.
copy_claim() {
    local d="$W/trust-$3" rival=PROJ-9628
    mkdir -p "$d/scripts/handover/chief-kit" "$d/scripts/ci"
    cp "$SUT" "$d/scripts/handover/chief-kit/holds.py"
    if [ "$1" != - ]; then printf '%b' "$1" > "$d/scripts/ci/ci-trust-paths.txt"; fi
    put_row "$2" "$rival" lab "$(mkdoc "$rival-case.md")" brief "" "$R9"
    touch "$(rowf "$2" "$R9")"
    run python3 -I "$d/scripts/handover/chief-kit/holds.py" claim --key "$3" --label asker --doc "$(mkdoc "$3-case.md")" --repo "$R9" "$2"
}
copy_claim '^scripts/tl-good\\.sh$\n' scripts/tl-good.sh PROJ-9624
same "8725 control: a copy beside a good list is refused" "$RC" 1
contains "8725 control: the copy reads its own list, the path routes chief" "$ERR" "can stamp a grant with --chief-doc"
copy_claim '*bad\n' scripts/tl-invalid.sh PROJ-9623
same "8725 an invalid pattern in the list: the claim is still refused" "$RC" 1
contains "8725 an invalid pattern in the list: the refusal is a holds: line" "$ERR" "holds: scripts/tl-invalid.sh is held by"
copy_claim '\0377\n' scripts/tl-bytes.sh PROJ-9622
same "8725 a non-UTF-8 byte in the list: the claim is still refused" "$RC" 1
contains "8725 a non-UTF-8 byte in the list: the refusal is a holds: line" "$ERR" "holds: scripts/tl-bytes.sh is held by"
copy_claim - scripts/tl-missing.sh PROJ-9621
same "8725 no list: the claim is still refused" "$RC" 1
contains "8725 no list: the refusal is a holds: line" "$ERR" "holds: scripts/tl-missing.sh is held by"
copy_claim - .github/workflows/tl-missing.yml PROJ-9620
same "8725 no list, a CI workflow: the claim is still refused" "$RC" 1
contains "8725 no list, a CI workflow: it still routes operator" "$ERR" "only the operator grants it"
copy_claim '*bad\n' .github/workflows/tl-invalid.yml PROJ-9619
same "8725 an invalid list, a CI workflow: the claim is still refused" "$RC" 1
contains "8725 an invalid list, a CI workflow: it still routes operator" "$ERR" "only the operator grants it"
run python3 -I "$W/trust-PROJ-9623/scripts/handover/chief-kit/holds.py" grant --key PROJ-9623 --repo "$R9" scripts/tl-invalid.sh
same "8725 an invalid list: a grant still refuses" "$RC" 2
same "8725 an invalid list: a grant writes nothing" "$(find "$(slugdir "$R9")" -name '*.grant.PROJ-9623' | wc -l | tr -d ' ')" 0

# ---- 8725 Task 5: git-check --staged and --push read git's own file lists (I2, I7, I12)
# A real repo with an origin and linked worktrees; the commit and push hooks are the real entries of .pre-commit-config.yaml,
# so `git commit -a` and `git commit <path>` run the check against git's temporary index.
CFG="$HERE/../../../.pre-commit-config.yaml"
cat > "$W/entry.py" <<'PY'
import re, sys
lines = open(sys.argv[1], encoding='utf-8').read().split('\n')
want = re.compile(r'\s*- id: ' + re.escape(sys.argv[2]) + r'\s*$')
i = next((n for n, l in enumerate(lines) if want.match(l)), None)
if i is None:
    sys.exit(1)
for j in range(i + 1, len(lines)):
    if re.match(r'\s*- id: ', lines[j]):
        sys.exit(1)
    m = re.match(r'(\s*)entry:\s*(>-|\|-?)?\s*(.*)$', lines[j])
    if not m:
        continue
    if not m.group(2):
        print(m.group(3))
        sys.exit(0)
    body = []
    for l in lines[j + 1:]:
        if l.strip() and len(l) - len(l.lstrip()) <= len(m.group(1)):
            break
        body.append(l.strip())
    print(' '.join(body))
    sys.exit(0)
sys.exit(1)
PY
ENTRY_C="$(python3 -I "$W/entry.py" "$CFG" write-hold-commit)"
ENTRY_P="$(python3 -I "$W/entry.py" "$CFG" write-hold-push)"
same "T5 the config has a write-hold-commit entry" "$([ -n "$ENTRY_C" ] && echo yes || echo no)" yes
same "T5 the config has a write-hold-push entry" "$([ -n "$ENTRY_P" ] && echo yes || echo no)" yes

GC="$W/gc" GCO="$W/gc-origin.git"
git init -q --bare "$GCO"
git init -q -b main "$GC"
git -C "$GC" remote add origin "$GCO"
mkdir -p "$GC/scripts/lib" "$GC/scripts/handover/chief-kit"
: > "$GC/scripts/lib/rename-aliases.tsv"
cp "$SUT" "$GC/scripts/handover/chief-kit/holds.py"
for n in a1 c1 d1 f1 g1 m1 h1 j1 j2 q1 hs hs2 st1; do echo "$n" > "$GC/$n.txt"; done
git -C "$GC" add -A
git -C "$GC" commit -q -m base
git -C "$GC" push -q origin main
BASE0="$(git -C "$GC" rev-parse HEAD)"
mkdir -p "$GC/.git/hooks"  # an image whose git has no template dir creates none
printf '#!/bin/sh\n%s\n' "$ENTRY_C" > "$GC/.git/hooks/pre-commit"
printf '#!/bin/sh\n%s\n' "$ENTRY_P" > "$GC/.git/hooks/pre-push"
chmod +x "$GC/.git/hooks/pre-commit" "$GC/.git/hooks/pre-push"
cat > "$W/bin/gh-base" <<'STUB'
#!/usr/bin/env bash
case "$*" in *baseRefName*) echo "${GH_BASE:-main}" ;; *) echo OPEN ;; esac
STUB
chmod +x "$W/bin/gh-base"
export GH_BASE=main
export HOLDS_QUEUE_LOCK="$QL"  # the temp repo's holds.py copy has no queue-lock.sh beside it

gcwt() { git -C "$GC" worktree add -q "$W/gcw-$1" -b "feat/$1" "${2:-origin/main}" > /dev/null 2>&1; printf '%s' "$W/gcw-$1"; }
# asw <worktree> <key> <doc or ""> <label> <command...>: run in the worktree as that holder
# shellcheck disable=SC2086,SC2329  # the doc path has no whitespace and an empty doc drops the variable; asw is called through run
asw() { local wt=$1 key=$2 doc=$3 label=$4; shift 4; ( cd "$wt" && env HIMMEL_HOLD_KEY="$key" ${doc:+HIMMEL_HOLD_DOC="$doc"} HIMMEL_HOLD_LABEL="$label" "$@" ); }
gcdoc_a="$(mkdoc "$K1-gc.md")"; lock_hold "$gcdoc_a"
gcdoc_b="$(mkdoc "$K2-gc.md")"; lock_hold "$gcdoc_b"
GCQ=(python3 -I "$SUT" git-check)

# a shell write (sed -i) then a commit by key B on a file key A holds: git's own list, no shell text involved
GW="$(gcwt sed)"
put_row a1.txt $K1 alpha "$gcdoc_a" brief "" "$GC"
( cd "$GW" && sed -i.bak 's/^/x/' a1.txt && rm -f a1.txt.bak && git add a1.txt )
run asw "$GW" $K2 "$gcdoc_b" beta git commit -q -m sed-change
same "T5 an in-place shell rewrite then a commit by B on a file A holds is refused" "$((RC != 0))" 1
contains "T5 the refusal names the holder" "$ERR" "$K1"
same "T5 the refused file is not committed" "$(git -C "$GW" log --format=%s -1)" base
git -C "$GW" reset -q; git -C "$GW" checkout -q -- a1.txt

# an unheld file: the commit passes and claims a row carrying doc and label
GW="$(gcwt claim)"
( cd "$GW" && echo b >> c1.txt && git add c1.txt )
run asw "$GW" $K2 "$gcdoc_b" beta git commit -q -m claim-it
same "T5 an unheld commit passes" "$RC" 0
same "T5 the commit claims a row with doc and label" "$(cut -f1-4 "$(rowf c1.txt "$GC")" 2>/dev/null | tr '\t' ' ')" "$K2 beta $gcdoc_b claim"

# I12: that row aged past the grace, the holder's real lock held: a rival's commit is refused
touch_ago 7200 "$(rowf c1.txt "$GC")"
GW="$(gcwt rival)"
( cd "$GW" && echo r >> c1.txt && git add c1.txt )
run asw "$GW" $K1 "$gcdoc_a" alpha git commit -q -m rival
same "T5 I12 an aged own row with the holder's lock held refuses a rival" "$((RC != 0))" 1
contains "T5 I12 the refusal names the holder" "$ERR" "$K2"

# HIMMEL_HOLD_KEY with no HIMMEL_HOLD_DOC: the commit passes and publishes no row
GW="$(gcwt nodoc)"
( cd "$GW" && echo b >> d1.txt && git add d1.txt )
run asw "$GW" $K2 "" beta git commit -q -m nodoc
same "T5 no HIMMEL_HOLD_DOC: the commit passes" "$RC" 0
same "T5 no HIMMEL_HOLD_DOC: no row" "$([ -e "$(rowf d1.txt "$GC")" ] && echo row || echo none)" none

# I2: two keys on disjoint files both commit and push
GW1="$(gcwt disj-a)"; GW2="$(gcwt disj-b)"
( cd "$GW1" && echo 1 > e1.txt && git add e1.txt )
( cd "$GW2" && echo 2 > e2.txt && git add e2.txt )
run asw "$GW1" $K1 "$gcdoc_a" alpha git commit -q -m e1
same "T5 I2 key A commits its file" "$RC" 0
run asw "$GW2" $K2 "$gcdoc_b" beta git commit -q -m e2
same "T5 I2 key B commits its file" "$RC" 0
run asw "$GW1" $K1 "$gcdoc_a" alpha git push -q origin HEAD
same "T5 I2 key A pushes" "$RC" 0
run asw "$GW2" $K2 "$gcdoc_b" beta git push -q origin HEAD
same "T5 I2 key B pushes" "$RC" 0

# git mv and git rm claim both names
GW="$(gcwt mvrm)"
( cd "$GW" && git mv f1.txt f2.txt && git rm -q g1.txt )
run asw "$GW" $K2 "$gcdoc_b" beta git commit -q -m mvrm
same "T5 git mv and git rm commit" "$RC" 0
same "T5 git mv claims the old name" "$(cut -f1 "$(rowf f1.txt "$GC")" 2>/dev/null)" $K2
same "T5 git mv claims the new name" "$(cut -f1 "$(rowf f2.txt "$GC")" 2>/dev/null)" $K2
same "T5 git rm claims the removed name" "$(cut -f1 "$(rowf g1.txt "$GC")" 2>/dev/null)" $K2

# a conflicted merge-forward carries a third party's files: the commit passes and claims nothing
GW="$(gcwt merge "$BASE0")"
( cd "$GW" && echo mine > m1.txt && git add m1.txt && git commit -q -m mine )
( cd "$GC" && echo theirs > m1.txt && echo x > x1.txt && echo y > y1.txt && git add -A && git commit -q -m main-moves && git push -q origin main )
put_row x1.txt $K1 alpha "$gcdoc_a" brief "" "$GC"
( cd "$GW" && git merge -q origin/main > /dev/null 2>&1; echo resolved > m1.txt; git add -A )
run asw "$GW" $K2 "$gcdoc_b" beta git commit -q --no-edit
same "T5 a conflicted merge-forward commit passes (a rival holds a file of main's delta)" "$RC" 0
same "T5 a conflicted merge-forward claims nothing of main's delta" "$([ -e "$(rowf y1.txt "$GC")" ] && echo row || echo none)" none

# a rebase in progress is skipped (control: the same staged file is refused once it is over)
GW="$(gcwt rebase)"
put_row h1.txt $K1 alpha "$gcdoc_a" brief "" "$GC"
( cd "$GW" && echo z >> h1.txt && git add h1.txt && mkdir "$(git rev-parse --git-path rebase-merge)" )
run asw "$GW" $K2 "$gcdoc_b" beta "${GCQ[@]}" --staged
same "T5 a rebase in progress is skipped" "$RC" 0
( cd "$GW" && rmdir "$(git rev-parse --git-path rebase-merge)" )
run asw "$GW" $K2 "$gcdoc_b" beta "${GCQ[@]}" --staged
same "T5 control: the staged held file is refused once the rebase is over" "$RC" 1

# a push after a rebase lists only the worker's files (main's delta holds x1.txt, which a rival holds)
GW="$(gcwt rebased "$BASE0")"
( cd "$GW" && echo r > r1.txt && git add r1.txt && git commit -q -m r1 && git rebase -q origin/main > /dev/null 2>&1 )
run asw "$GW" $K2 "$gcdoc_b" beta "${GCQ[@]}" --push
same "T5 a push after a rebase lists only the worker's files" "$RC" 0

# pr rows on push: a fresh row refuses, over 30 minutes passes, the own branch's row passes
GW="$(gcwt prrow)"
( cd "$GW" && echo q >> q1.txt && git add q1.txt && WRITE_HOLD_OK=1 git commit -q -m q1 )
put_row q1.txt $K1 branch:feat/other "" pr 55 "$GC"; touch "$(rowf q1.txt "$GC")"
run asw "$GW" $K2 "$gcdoc_b" beta env HOLDS_GH="$W/bin/gh-base" "${GCQ[@]}" --push
same "T5 a push over a file a fresh pr row holds is refused" "$RC" 1
contains "T5 the push refusal names the holder" "$ERR" "$K1"
touch_ago 1860 "$(rowf q1.txt "$GC")"
run asw "$GW" $K2 "$gcdoc_b" beta env HOLDS_GH="$W/bin/gh-base" "${GCQ[@]}" --push
same "T5 a pr row over 30 minutes old passes" "$RC" 0
put_row q1.txt $K1 branch:feat/prrow "" pr 55 "$GC"; touch "$(rowf q1.txt "$GC")"
run asw "$GW" $K2 "$gcdoc_b" beta env HOLDS_GH="$W/bin/gh-base" "${GCQ[@]}" --push
same "T5 a pr row of the own branch passes" "$RC" 0

# A narrowed pr row (it carries a doc: narrow --apply made it) is never stale, however old; a doc-less pr row
# (sync-prs) over 30 minutes still passes. The holder's lock is held, gh fails, the row is aged 2 hours.
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/bin/gh-down"; chmod +x "$W/bin/gh-down"
put_row q1.txt $K1 branch:feat/other "" pr 55 "$GC"
run asw "$GW" $K2 "$gcdoc_b" beta env HOLDS_GH="$W/bin/gh-down" "${GCQ[@]}" --push
same "T5 F1 control: a doc-less pr row aged 2 h passes --push" "$RC" 0
run asw "$GW" $K2 "$gcdoc_b" beta env HOLDS_GH="$W/bin/gh-down" python3 -I "$SUT" narrow --check --key $K2 --repo "$GC" --doc "$gcdoc_b" --base main --label beta
same "T5 F1 control: a doc-less pr row aged 2 h passes narrow --check" "$RC" 0
put_row q1.txt $K1 alpha "$gcdoc_a" pr 55 "$GC"
run asw "$GW" $K2 "$gcdoc_b" beta env HOLDS_GH="$W/bin/gh-down" "${GCQ[@]}" --push
same "T5 F1 a narrowed pr row aged 2 h, its holder's lock held, refuses --push" "$RC" 1
contains "T5 F1 the --push refusal names the holder" "$ERR" "$K1"
run asw "$GW" $K2 "$gcdoc_b" beta env HOLDS_GH="$W/bin/gh-down" python3 -I "$SUT" narrow --check --key $K2 --repo "$GC" --doc "$gcdoc_b" --base main --label beta
same "T5 F1 a narrowed pr row aged 2 h refuses narrow --check" "$RC" 1
contains "T5 F1 narrow --check names the holder" "$ERR" "$K1"
contains "T5 F2 a doc with no Writes line still runs the rival check, the line is unavailable" "$OUT" "outside-writes: unavailable (no Writes line)"
GW="$(gcwt narrowed)"
( cd "$GW" && echo q >> q1.txt && git add q1.txt )
run asw "$GW" $K2 "$gcdoc_b" beta env HOLDS_GH="$W/bin/gh-down" "${GCQ[@]}" --staged
same "T5 F1 a narrowed pr row aged 2 h refuses --staged" "$RC" 1
put_row q1.txt $K1 branch:feat/other "" pr 55 "$GC"
run asw "$GW" $K2 "$gcdoc_b" beta env HOLDS_GH="$W/bin/gh-down" "${GCQ[@]}" --staged
same "T5 F1 control: a doc-less pr row aged 2 h passes --staged" "$RC" 0
git -C "$GW" reset -q; git -C "$GW" checkout -q -- q1.txt

# git commit -a and git commit <path> run the hook against a temporary index
GW="$(gcwt tmpidx)"
put_row j1.txt $K1 alpha "$gcdoc_a" brief "" "$GC"; put_row j2.txt $K1 alpha "$gcdoc_a" brief "" "$GC"
( cd "$GW" && echo 1 >> j1.txt )
run asw "$GW" $K2 "$gcdoc_b" beta git commit -q -a -m all
same "T5 git commit -a on a file a rival holds is refused" "$((RC != 0))" 1
contains "T5 git commit -a names the holder" "$ERR" "$K1"
git -C "$GW" checkout -q -- j1.txt
( cd "$GW" && echo 2 >> j2.txt )
run asw "$GW" $K2 "$gcdoc_b" beta git commit -q -m path j2.txt
same "T5 git commit <path> on a file a rival holds is refused" "$((RC != 0))" 1
contains "T5 git commit <path> names the holder" "$ERR" "$K1"

# a stacked child with a live parent PR: the base is the parent branch, so its files are not the child's
( cd "$GC" && git checkout -q -b feat/parent origin/main && echo p > p1.txt && git add p1.txt && git commit -q -m parent && git push -q origin feat/parent && git checkout -q main )
GW="$(gcwt child origin/feat/parent)"
( cd "$GW" && echo c > c9.txt && git add c9.txt && git commit -q -m child )
put_row p1.txt $K1 branch:feat/parent "" pr 77 "$GC"; touch "$(rowf p1.txt "$GC")"
run asw "$GW" $K2 "$gcdoc_b" beta env HOLDS_GH="$W/bin/gh-base" GH_BASE=feat/parent "${GCQ[@]}" --push
same "T5 a stacked child with a live parent PR passes its push" "$RC" 0
run asw "$GW" $K2 "$gcdoc_b" beta env HOLDS_GH="$W/bin/gh-base" GH_BASE=main "${GCQ[@]}" --push
same "T5 control: the same push against origin/main lists the parent's file and is refused" "$RC" 1

# the bypass, the OFF sentinel and the marker each pass both checks
GW="$(gcwt bypass)"
put_row hs.txt $K1 alpha "$gcdoc_a" brief "" "$GC"; put_row hs2.txt $K1 alpha "$gcdoc_a" brief "" "$GC"
( cd "$GW" && echo 1 >> hs.txt && git add hs.txt && WRITE_HOLD_OK=1 git commit -q -m hs && echo 2 >> hs2.txt && git add hs2.txt )
run asw "$GW" $K2 "$gcdoc_b" beta "${GCQ[@]}" --staged
same "T5 control: --staged refuses a held file" "$RC" 1
run asw "$GW" $K2 "$gcdoc_b" beta "${GCQ[@]}" --push
same "T5 control: --push refuses a held file" "$RC" 1
run asw "$GW" $K2 "$gcdoc_b" beta env WRITE_HOLD_OK=1 "${GCQ[@]}" --staged
same "T5 WRITE_HOLD_OK=1 passes --staged" "$RC" 0
run asw "$GW" $K2 "$gcdoc_b" beta env WRITE_HOLD_OK=1 "${GCQ[@]}" --push
same "T5 WRITE_HOLD_OK=1 passes --push" "$RC" 0
: > "$REG/OFF"
run asw "$GW" $K2 "$gcdoc_b" beta "${GCQ[@]}" --staged
same "T5 the OFF sentinel passes --staged" "$RC" 0
run asw "$GW" $K2 "$gcdoc_b" beta "${GCQ[@]}" --push
same "T5 the OFF sentinel passes --push" "$RC" 0
rm -f "$REG/OFF"
: > "$GC/.single-writer"
run asw "$GW" $K2 "$gcdoc_b" beta "${GCQ[@]}" --staged
same "T5 the marker at the primary passes --staged" "$RC" 0
run asw "$GW" $K2 "$gcdoc_b" beta "${GCQ[@]}" --push
same "T5 the marker at the primary passes --push" "$RC" 0
rm -f "$GC/.single-writer"

# faults pass: an unreadable register, and origin/main missing
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$(slugdir "$GC")"
    run asw "$GW" $K2 "$gcdoc_b" beta "${GCQ[@]}" --staged
    chmod 755 "$(slugdir "$GC")"
    same "T5 an unreadable register exits 0" "$RC" 0
fi
GN="$W/gc-noremote"
git init -q -b main "$GN"; echo n > "$GN/n1.txt"; git -C "$GN" add -A; git -C "$GN" commit -q -m base
git -C "$GN" checkout -q -b feat/n; echo m >> "$GN/n1.txt"; git -C "$GN" add -A; git -C "$GN" commit -q -m n
put_row n1.txt $K1 alpha "$gcdoc_a" brief "" "$GN"
run asw "$GN" $K2 "$gcdoc_b" beta "${GCQ[@]}" --push
same "T5 origin/main missing exits 0" "$RC" 0
git -C "$GN" update-ref refs/remotes/origin/main "$(git -C "$GN" rev-parse main)"
run asw "$GN" $K2 "$gcdoc_b" beta "${GCQ[@]}" --push
same "T5 control: with origin/main present the same push is refused" "$RC" 1

# the real entry: a holds.py that exits 1 with no holds: line lets the commit pass; a holds: line refuses; OFF is read first
GW="$(gcwt entry)"
( cd "$GW" && printf 'import sys\nsys.exit(1)\n' > scripts/handover/chief-kit/holds.py && echo e >> st1.txt && git add st1.txt )
run asw "$GW" $K2 "$gcdoc_b" beta git commit -q -m stub
same "T5 a holds.py stub exiting 1 with no holds: line lets the commit pass" "$RC" 0
( cd "$GW" && printf 'def (:\n' > scripts/handover/chief-kit/holds.py && echo e >> st1.txt && git add st1.txt )
run asw "$GW" $K2 "$gcdoc_b" beta git commit -q -m syntax
same "T5 a holds.py with a SyntaxError lets the commit pass" "$RC" 0
( cd "$GW" && printf 'import sys\nsys.stderr.write("holds: stub refusal\\n")\nsys.exit(1)\n' > scripts/handover/chief-kit/holds.py && echo e >> st1.txt && git add st1.txt )
run asw "$GW" $K2 "$gcdoc_b" beta git commit -q -m refuse
same "T5 control: a stub exiting 1 with a holds: line refuses the commit" "$((RC != 0))" 1
: > "$REG/OFF"
run asw "$GW" $K2 "$gcdoc_b" beta git commit -q -m off
same "T5 the entry stats OFF first: the refusing stub is never run" "$RC" 0
rm -f "$REG/OFF"
unset HOLDS_QUEUE_LOCK GH_BASE

READTOK=ghp_READTOKEN0123456789
mkdir -p "$W/ttroot" "$W/emptyroot" "$W/tt" "$W/hcfg"
printf 'himmel_github_token_vm2=%s\n' "$READTOK" > "$W/ttroot/.env"
: > "$W/emptyroot/.env"
ln -s "$HERE/fixtures/gh-two-token-stub.sh" "$W/tt/gh"
TTLOG="$W/tt.log"
TTW=(env -u HOLDS_GH -u GH_TOKEN -u GITHUB_TOKEN -u himmel_github_token_vm2 -u CREDENTIALS_DIRECTORY -u GH_READ_NO_MAIN_FALLBACK
    GH_READ_ENV_ROOT="$W/ttroot" PATH="$W/tt:$PATH" GH_STUB_READ_TOKEN="$READTOK" GHLOG="$TTLOG" HIMMEL_SECRETS_KEYRING=off)
ttlog() { grep -c -E -- "$1" "$TTLOG" || true; }
cat > "$W/bin/gh-env" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${GH_READ_QUIET:-unset}" > "$GH_ENV_FILE"
echo OPEN
STUB
chmod +x "$W/bin/gh-env"
for nf in "" 1; do
    nfl="${nf:+ with GH_READ_NO_MAIN_FALLBACK=1}"
    put_row scripts/s7m.sh PROJ-9500 alpha "$G3M" pr 4999
    : > "$TTLOG"
    run "${TTW[@]}" ${nf:+GH_READ_NO_MAIN_FALLBACK=1} GH_STUB_DELEGATE="$W/bin/gh-merged" GH_STUB_MAINFAIL=rate python3 -I "$SUT" alive --repo "$R" scripts/s7m.sh
    same "S7 main spent$nfl: a row whose PR is merged reads dead, not a fault" "$OUT" dead
    same "S7 main spent$nfl: the pr_state read logs tok=read" "$(ttlog '^tok=read argv=pr view 4999 --json state')" 1
    same "S7 main spent$nfl: no pr_state read logs tok=main" "$(ttlog '^tok=main ')" 0
    put_row scripts/s7o.sh PROJ-9500 alpha "$G3M" pr 4999
    : > "$TTLOG"
    run "${TTW[@]}" ${nf:+GH_READ_NO_MAIN_FALLBACK=1} GH_STUB_DELEGATE="$W/bin/gh-open" GH_STUB_MAINFAIL=rate python3 -I "$SUT" claim --key $K2 --label beta --doc "$DB" --repo "$R" scripts/s7o.sh
    same "S7 main spent$nfl: an open PR keeps the row held" "$RC" 1
    same "S7 main spent$nfl: the open PR read logs tok=read" "$(ttlog '^tok=read argv=pr view 4999 --json state')" 1
done
put_row scripts/s7c.sh PROJ-9500 alpha "$G3M" pr 4999
: > "$TTLOG"
run "${TTW[@]}" GH_READ_ENV_ROOT="$W/emptyroot" GH_STUB_DELEGATE="$W/bin/gh-merged" python3 -I "$SUT" alive --repo "$R" scripts/s7c.sh
same "S7 control, no read token: the merged PR still reads dead" "$OUT" dead
same "S7 control: the pr_state read logs tok=main" "$(ttlog '^tok=main argv=pr view 4999 --json state')" 1
put_row scripts/s7q.sh PROJ-9500 alpha "$G3M" pr 4999
: > "$W/envq"
run "${TTW[@]}" GH_READ_ENV_ROOT="$W/emptyroot" GH_STUB_DELEGATE="$W/bin/gh-env" GH_ENV_FILE="$W/envq" python3 -I "$SUT" alive --repo "$R" scripts/s7q.sh
same "S7 no read token: the gh child runs with GH_READ_QUIET=1" "$(cat "$W/envq")" 1
not_contains() { case "$2" in *"$3"*) fail "$1 (found '$3')" ;; *) pass "$1" ;; esac; }
not_contains "S7 no read token: no gh-read: line on the caller's stderr" "$ERR" "gh-read:"
put_row scripts/s7h.sh PROJ-9500 alpha "$G3M" pr 4999
: > "$W/envq"; : > "$TTLOG"
run "${TTW[@]}" GH_ENV_FILE="$W/envq" HOLDS_GH="$W/bin/gh-env" python3 -I "$SUT" alive --repo "$R" scripts/s7h.sh
same "S7 HOLDS_GH set: the gh child also runs with GH_READ_QUIET=1" "$(cat "$W/envq")" 1
same "S7 HOLDS_GH set: the helper is not used (no tok line logged)" "$(ttlog '^tok=')" 0

for nf in "" 1; do
    nfl="${nf:+ with GH_READ_NO_MAIN_FALLBACK=1}"
    GW="$(gcwt "ttchild${nf:-0}" origin/feat/parent)"
    ( cd "$GW" && echo c > "c8-${nf:-0}.txt" && git add "c8-${nf:-0}.txt" && git commit -q -m child8 )
    put_row p1.txt $K1 branch:feat/parent "" pr 77 "$GC"; touch "$(rowf p1.txt "$GC")"
    : > "$TTLOG"
    run asw "$GW" $K2 "$gcdoc_b" beta "${TTW[@]}" ${nf:+GH_READ_NO_MAIN_FALLBACK=1} GH_STUB_DELEGATE="$W/bin/gh-base" GH_BASE=feat/parent GH_STUB_MAINFAIL=rate "${GCQ[@]}" --push
    same "S7 main spent$nfl: the stacked child's base reads as the parent branch and the push passes" "$RC" 0
    same "S7 main spent$nfl: the base read logs tok=read" "$(ttlog '^tok=read argv=pr view --json baseRefName')" 1
    same "S7 main spent$nfl: the base read logs no tok=main" "$(ttlog '^tok=main ')" 0
done
GW="$(gcwt ttchildc origin/feat/parent)"
( cd "$GW" && echo c > c8-c.txt && git add c8-c.txt && git commit -q -m child8c )
: > "$TTLOG"
run asw "$GW" $K2 "$gcdoc_b" beta "${TTW[@]}" GH_READ_ENV_ROOT="$W/emptyroot" GH_STUB_DELEGATE="$W/bin/gh-base" GH_BASE=feat/parent "${GCQ[@]}" --push
same "S7 control, no read token: the base read answers on main and the push passes" "$RC" 0
same "S7 control: the base read logs tok=main" "$(ttlog '^tok=main argv=pr view --json baseRefName')" 1
: > "$TTLOG"
run asw "$GW" $K2 "$gcdoc_b" beta "${TTW[@]}" HOLDS_QUEUE_LOCK="$QL" GH_STUB_DELEGATE="$W/bin/gh-base" GH_BASE=feat/parent python3 -I "$GC/scripts/handover/chief-kit/holds.py" git-check --push
same "S7 no helper beside holds.py: the base read falls back to gh on main and the push passes" "$RC" 0
same "S7 no helper: the base read logs tok=main" "$(ttlog '^tok=main argv=pr view --json baseRefName')" 1

# ---- a gc pass resumes where the last one stopped, so a slow alive prefix cannot starve a later dead row
# Each pass is a fresh process (a restart) with the BOX shrunk, so a register bigger than one box takes several passes.
GCSLOW="$W/bin/gh-gcslow"
# shellcheck disable=SC2016  # the stub's $3 and ${GC_GH_SLEEP} stay literal
printf '#!/usr/bin/env bash\nsleep "${GC_GH_SLEEP:-0}"\ncase "$3" in 7*) echo OPEN ;; *) echo MERGED ;; esac\n' > "$GCSLOW"
chmod +x "$GCSLOW"
cat > "$W/gcbox.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("holds", sys.argv[1]); h = importlib.util.module_from_spec(spec); spec.loader.exec_module(h)
h.BOX = float(sys.argv[2]); sys.exit(h.main(["gc", "--repo", sys.argv[3]]))
PY
# shellcheck disable=SC2329  # run through `run gcbox`
gcbox() { # <BOX seconds> <repo>: one gc pass in a new process
    python3 -I "$W/gcbox.py" "$SUT" "$1" "$2"
}
gone_or_row() { if [ -e "$1" ]; then echo row; else echo none; fi; }
GCCUR() { printf '%s/gc-cursor.%s' "$REG" "$(esc "$1")"; }
GCLOCK() { printf '%s/gc-lock.%s' "$REG" "$(esc "$1")"; }

RG="$W/repo-gc"; mkdir -p "$RG"; git -C "$RG" init -q -b main
for i in 1 2 3 4 5 6; do put_row "scripts/a$i.sh" "PROJ-970$i" lab "" pr "700$i" "$RG"; done
put_row scripts/z1.sh PROJ-9791 lab "" pr 8001 "$RG"
put_row scripts/z2.sh PROJ-9792 lab "" pr 8002 "$RG"
for _ in 1 2 3 4 5 6 7 8; do HOLDS_GH="$GCSLOW" GC_GH_SLEEP=0.4 run gcbox 1.0 "$RG"; done
same "9885 gc: a restarted boxed pass reaches the dead rows behind a slow alive prefix" \
    "$(gone_or_row "$(rowf scripts/z1.sh "$RG")")/$(gone_or_row "$(rowf scripts/z2.sh "$RG")")" none/none
same "9885 gc: ... and every alive row of the prefix is still there" \
    "$(for i in 1 2 3 4 5 6; do gone_or_row "$(rowf "scripts/a$i.sh" "$RG")"; done | sort -u | tr '\n' ' ')" "row "
contains "9885 gc: a pass says whether it covered the whole register" "$OUT" "cycle="
same "9885 gc: the last pass of a swept register exits 0" "$RC" 0

# a dead row added behind the cursor is reached on the next sweep; a corrupt or foreign cursor costs progress, never a crash or a removal
put_row scripts/z3.sh PROJ-9793 lab "" pr 8003 "$RG"
printf 'not json at all' > "$(GCCUR "$RG")"
HOLDS_GH="$GCSLOW" run gcbox 10 "$RG"
same "9885 gc: a corrupt cursor is read as no progress: exit 0 and the dead row goes" "$RC/$(gone_or_row "$(rowf scripts/z3.sh "$RG")")" "0/none"
same "9885 gc: ... and the corrupt cursor is rewritten as one JSON object with a position and a cycle origin" "$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["v"], isinstance(d["dir"], int), isinstance(d["name"], str), isinstance(d["odir"], int), isinstance(d["oname"], str))' "$(GCCUR "$RG")" 2>&1)" "2 True True True True"
put_row scripts/z4.sh PROJ-9794 lab "" pr 8004 "$RG"
printf '{"v":9,"dir":0,"name":"scripts%%2Fz9.sh"}\n' > "$(GCCUR "$RG")"
HOLDS_GH="$GCSLOW" run gcbox 10 "$RG"
same "9885 gc: a cursor of a format it does not know is ignored, not obeyed" "$RC/$(gone_or_row "$(rowf scripts/z4.sh "$RG")")" "0/none"
put_row scripts/z5.sh PROJ-9795 lab "" pr 8005 "$RG"
printf '{"v":1,"dir":1,"name":"zzzz"}\n' > "$(GCCUR "$RG")"
HOLDS_GH="$GCSLOW" run gcbox 10 "$RG"
same "9885 gc: a cursor past the last row wraps to the first" "$RC/$(gone_or_row "$(rowf scripts/z5.sh "$RG")")" "0/none"
put_row scripts/z6.sh PROJ-9796 lab "" pr 8006 "$RG"
printf '{"v":1,"dir":0,"name":"scripts%%2Fa3-gone.sh"}\n' > "$(GCCUR "$RG")"
HOLDS_GH="$GCSLOW" run gcbox 10 "$RG"
same "9885 gc: a cursor naming a row that is gone resumes at the next name" "$RC/$(gone_or_row "$(rowf scripts/z6.sh "$RG")")" "0/none"

# one gc pass at a time per repo: a second one exits 0 at once, judges nothing and moves nothing
put_row scripts/z7.sh PROJ-9797 lab "" pr 8007 "$RG"
python3 -I -c 'import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o644); fcntl.flock(fd, fcntl.LOCK_EX); print("held", flush=True); time.sleep(float(sys.argv[2]))' "$(GCLOCK "$RG")" 4 > "$W/gcheld" &
GCHOLD=$!
n=0; while [ ! -s "$W/gcheld" ] && [ "$n" -lt 100 ]; do sleep 0.05; n=$((n + 1)); done
t0=$(date +%s)
HOLDS_GH="$GCSLOW" run gcbox 10 "$RG"
t1=$(date +%s)
same "9885 gc: a second pass while one is running exits 0 inside 3 s" "$RC/$([ "$((t1 - t0))" -lt 3 ] && echo fast || echo slow)" "0/fast"
contains "9885 gc: ... and says it was busy, not that the cycle completed" "$OUT" "busy"
not_contains "9885 gc: ... without claiming a swept cycle" "$OUT" "cycle=complete"
same "9885 gc: ... and removes nothing while the other pass holds the register" "$(gone_or_row "$(rowf scripts/z7.sh "$RG")")" row
wait "$GCHOLD"
HOLDS_GH="$GCSLOW" run gcbox 10 "$RG"
same "9885 gc: once the other pass is done the next one removes the row" "$RC/$(gone_or_row "$(rowf scripts/z7.sh "$RG")")" "0/none"

# the _abs directory is part of the same sweep: a slow main directory cannot starve a dead bucket-file row
RH="$W/repo-gc-abs"; mkdir -p "$RH"; git -C "$RH" init -q -b main
rm -rf "$REG/_abs"; mkdir -p "$REG/_abs"
for i in 1 2 3 4 5 6; do put_row "scripts/h$i.sh" "PROJ-971$i" lab "" pr "700$i" "$RH"; done
ABSROW="$REG/_abs/$(esc /abs/bucket/h-dead.md)"
printf 'PROJ-9719\tlab\t\tbrief\t\n' > "$ABSROW"; touch_ago 7200 "$ABSROW"
for _ in 1 2 3 4 5 6 7 8; do HOLDS_GH="$GCSLOW" GC_GH_SLEEP=0.4 run gcbox 1.0 "$RH"; done
same "9885 gc: a dead _abs row is reached behind a slow main directory" "$(gone_or_row "$ABSROW")" none

# a row is never removed for its age or for a judge that timed out or faulted
RU="$W/repo-gc-keep"; mkdir -p "$RU"; git -C "$RU" init -q -b main
put_row scripts/u1.sh PROJ-9731 lab "" pr 7031 "$RU"; touch_ago 2592000 "$(rowf scripts/u1.sh "$RU")"
put_row scripts/u2.sh PROJ-9732 lab "$(mkdoc PROJ-9732-case.md)" brief "" "$RU"; touch_ago 2592000 "$(rowf scripts/u2.sh "$RU")"
printf '#!/usr/bin/env bash\nexit 2\n' > "$W/bin/ql-fault9885"; chmod +x "$W/bin/ql-fault9885"
for _ in 1 2 3; do HOLDS_QUEUE_LOCK="$W/bin/ql-fault9885" HOLDS_GH="$GCSLOW" run gcbox 10 "$RU"; done
same "9885 gc: a 30-day-old alive row (its PR is open) survives full sweeps" "$(gone_or_row "$(rowf scripts/u1.sh "$RU")")" row
same "9885 gc: a 30-day-old row whose lock answer faults is unknown and survives full sweeps" "$(gone_or_row "$(rowf scripts/u2.sh "$RU")")" row
for _ in 1 2 3; do HOLDS_GH="$GCSLOW" GC_GH_SLEEP=3 run gcbox 1.0 "$RU"; done
same "9885 gc: ... and so does a row whose gh call outlasts the box" "$(gone_or_row "$(rowf scripts/u1.sh "$RU")")" row

# the scheduled pass (gc --keep-aged-resume) keeps a row whose only sign of death is an unwrapped RESUME doc past 24 hours and counts it;
# every other removal stands, and a hand-run gc, which is a person's decision, still releases such a row
RAGE="$W/repo-gc-aged"; mkdir -p "$RAGE"; git -C "$RAGE" init -q -b main
cat > "$W/bin/gh-gcaged" <<'STUB'
#!/usr/bin/env bash
case "$3" in 9871) echo MERGED ;; 9872) echo CLOSED ;; *) echo OPEN ;; esac
STUB
chmod +x "$W/bin/gh-gcaged"
mkdir -p "$W/mirror-gcaged"
printf -- '---\nkey: "PROJ-9867"\nstatus: "Done"\nstatusCategory: "Done"\n---\n' > "$W/mirror-gcaged/PROJ-9867.md"
agedoc() { local f; f="$(mkdoc "$1" "$2")"; touch_ago "$3" "$f"; printf '%s' "$f"; }  # <name> <text> <age in seconds>
PARKED=$'# resume doc\n- 10:00 PARKED-BANK stopped for takeover'
WRAPPED=$'# resume doc\n- 09:00 WRAPPED — done'
AG1="$(agedoc PROJ-9861-N1-RESUME.md "$PARKED" 108000)"
put_row scripts/ag1.sh PROJ-9861 lab "$AG1" brief "" "$RAGE"
put_row scripts/ag1b.sh PROJ-9861 lab "$AG1" brief "" "$RAGE"
put_row scripts/ag2.sh PROJ-9862 lab "$(agedoc PROJ-9862-N1-RESUME.md "$WRAPPED" 3600)" brief "" "$RAGE"
put_row scripts/ag2b.sh PROJ-9872 lab "$(agedoc PROJ-9872-N1-RESUME.md "$WRAPPED" 108000)" brief "" "$RAGE"
agedoc PROJ-9863-N1b-RESUME.md '# resume doc' 108000 > /dev/null
put_row scripts/ag3.sh PROJ-9863 lab "$(mkdoc PROJ-9863-N2-case.md $'> **Prior art:** PROJ-9863-N1b-RESUME.md\n- 10:00 WRAPPED — PR merged')" brief "" "$RAGE"
put_row scripts/ag4.sh PROJ-9864 lab "$(agedoc PROJ-9864-N1-RESUME.md "$PARKED" 3600)" brief "" "$RAGE"
put_row scripts/ag5.sh PROJ-9865 lab "$(agedoc PROJ-9865-N1-RESUME.md "$PARKED" 108000)" pr 9871 "$RAGE"
put_row scripts/ag6.sh PROJ-9866 lab "$(agedoc PROJ-9866-N1-RESUME.md "$PARKED" 108000)" pr 9872 "$RAGE"
put_row scripts/ag7.sh PROJ-9867 lab "$(agedoc PROJ-9867-N1-RESUME.md "$PARKED" 108000)" brief "" "$RAGE"
put_row scripts/ag8.sh PROJ-9868 lab "$(mkdoc PROJ-9868-case.md)" brief "" "$RAGE"
AG9="$(agedoc PROJ-9869-N1-RESUME.md "$PARKED" 108000)"; lock_hold "$AG9"
put_row scripts/ag9.sh PROJ-9869 lab "$AG9" brief "" "$RAGE"
put_row scripts/ag10.sh PROJ-9870 lab "$(agedoc PROJ-9870-N1-RESUME.md "$PARKED" 108000)" pr 9873 "$RAGE"
: > "$(rowf scripts/ag4.sh "$RAGE").grant.PROJ-9861"
: > "$(rowf scripts/ag4.sh "$RAGE").grant.PROJ-9862"
agrow() { gone_or_row "$(rowf "scripts/$1.sh" "$RAGE")"; }
run env HOLDS_GH="$W/bin/gh-gcaged" HOLDS_MIRROR="$W/mirror-gcaged" python3 -I "$SUT" gc --repo "$RAGE" --keep-aged-resume
same "gc keep-aged: a scheduled pass exits 0" "$RC" 0
same "gc keep-aged: ... and says how many rows it kept for a decision, and how many it removed" "$OUT" "gc visited=12 removed=7 cut=0 rows=12 cycle=complete waiting=2"
same "gc keep-aged: a row whose unwrapped RESUME doc is past 24 hours, with no lock and no PR, stays (every row of the key)" "$(agrow ag1)/$(agrow ag1b)" row/row
same "gc keep-aged: a fresh unwrapped RESUME doc keeps its row as before" "$(agrow ag4)" row
same "gc keep-aged: a held lock keeps a row whose RESUME doc is past 24 hours, an open PR too" "$(agrow ag9)/$(agrow ag10)" row/row
same "gc keep-aged: a WRAPPED RESUME doc, fresh or past 24 hours, still releases its row" "$(agrow ag2)/$(agrow ag2b)" none/none
same "gc keep-aged: a RESUME doc a WRAPPED doc names is consumed, so its row is still removed" "$(agrow ag3)" none
same "gc keep-aged: a merged or a closed PR still removes its row, whatever RESUME doc of the key is past 24 hours" "$(agrow ag5)/$(agrow ag6)" none/none
same "gc keep-aged: a key the mirror reads Done still has its row removed" "$(agrow ag7)" none
same "gc keep-aged: a row with no lock, no PR and no RESUME doc is still removed" "$(agrow ag8)" none
same "gc keep-aged: the grant of a key whose rows wait stays, the grant of a removed key goes" "$(gone_or_row "$(rowf scripts/ag4.sh "$RAGE").grant.PROJ-9861")/$(gone_or_row "$(rowf scripts/ag4.sh "$RAGE").grant.PROJ-9862")" row/none
run hp alive --repo "$RAGE" scripts/ag1.sh
same "gc keep-aged: alive and read still call such a row dead (the barrier is unchanged)" "$OUT" dead
run env HOLDS_GH="$W/bin/gh-gcaged" HOLDS_MIRROR="$W/mirror-gcaged" python3 -I "$SUT" gc --repo "$RAGE"
same "gc keep-aged: a hand-run gc exits 0 and prints no count" "$RC/$OUT" "0/gc visited=5 removed=2 cut=0 rows=5 cycle=complete"
same "gc keep-aged: ... it releases the rows that waited" "$(agrow ag1)/$(agrow ag1b)" none/none
same "gc keep-aged: ... and leaves the rows that are alive" "$(agrow ag4)/$(agrow ag9)/$(agrow ag10)" row/row/row

# the cursor and the lock sit in the holds root beside sync-denied, never among a register's rows: no verb sees them as a row
GCNAMES="$(find "$REG" -maxdepth 1 -type f \( -name 'gc-cursor.*' -o -name 'gc-lock.*' \) -printf '%f\n' | sed 's/%2F.*//' | sort -u | tr '\n' ' ')"
same "9885 gc: its state is two files per repo in the holds root, named like sync-denied" "$GCNAMES" "gc-cursor. gc-lock. "
same "9885 gc: ... and no register directory holds a file the pass added" "$(find "$REG" -mindepth 2 -type f \( -name 'gc-*' -o -name '%00gc-*' \) | grep -c . || true)" 0
READ_BEFORE="$(HOLDS_GH="$GCSLOW" python3 -I "$SUT" read --repo "$RG"; python3 -I "$SUT" summary --repo "$RG")"
rm -f "$(GCCUR "$RG")" "$(GCLOCK "$RG")"
READ_AFTER="$(HOLDS_GH="$GCSLOW" python3 -I "$SUT" read --repo "$RG"; python3 -I "$SUT" summary --repo "$RG")"
same "9885 gc: read and summary answer the same with or without its cursor and lock files" "$READ_BEFORE" "$READ_AFTER"

# ---- a cycle spans boxed passes, progress survives a death, a row the deadline cut is not called judged
cat > "$W/bin/gh-gckeyed" <<'STUB'
#!/usr/bin/env bash
echo "$3" >> "$GC_GH_LOG"
sleep "${GC_GH_SLEEP:-0}"
[ "$3" != 7002 ] || sleep "${GC_GH_SLOW:-0}"
case "$3" in 7*) echo OPEN ;; *) echo MERGED ;; esac
STUB
chmod +x "$W/bin/gh-gckeyed"
GCKEYED="$W/bin/gh-gckeyed"; GCLOG="$W/gc-gh.log"
gccur() { python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["name"])' "$(GCCUR "$1")" 2>/dev/null; }
cat > "$W/gcpoison.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("holds", sys.argv[1]); h = importlib.util.module_from_spec(spec); spec.loader.exec_module(h)
orig = h.Judge.row_state
def row_state(self, f, mt):
    if f[0] == sys.argv[4]:
        raise RuntimeError("synthetic poison row")
    return orig(self, f, mt)
h.Judge.row_state = row_state
h.BOX = float(sys.argv[2]); sys.exit(h.main(["gc", "--repo", sys.argv[3]]))
PY

# a register bigger than one box: the cycle ends after one revolution across passes, each row judged once, orphan grants go at once
RC1="$W/repo-cyc"; mkdir -p "$RC1"; git -C "$RC1" init -q -b main
for i in $(seq 1 60); do put_row "scripts/c$(printf '%03d' "$i").sh" "PROJ-96$(printf '%02d' "$i")" lab "" pr "$((7200 + i))" "$RC1"; done
ORPH="$(slugdir "$RC1")/$(esc scripts/gone.sh).grant.PROJ-9501"
: > "$ORPH"; : > "$GCLOG"; done_at=""
for p in 1 2 3 4 5 6 7 8; do
    HOLDS_GH="$GCKEYED" GC_GH_LOG="$GCLOG" GC_GH_SLEEP=0.05 run gcbox 1.0 "$RC1"
    [ "$p" != 1 ] || same "9885 cycle: an orphan grant goes on the first pass although the cycle is not over" "$(gone_or_row "$ORPH")" none
    case "$OUT" in *cycle=complete*) done_at="$p"; break ;; esac
done
same "9885 cycle: a register bigger than one box completes its cycle across boxed passes" "$([ -n "$done_at" ] && [ "$done_at" -gt 1 ] && echo spans || echo "no:$done_at")" spans
same "9885 cycle: ... and the only rows asked twice are the one the box cut at the end of a pass (at most one per pass), none a finished row" "$([ "$(sort "$GCLOG" | uniq -d | grep -c . || true)" -le "$((done_at - 1))" ] && echo ok || echo many)/$(sort -u "$GCLOG" | grep -c .)" "ok/60"

# rows that come and go during a cycle: a row ahead of the cursor is judged in this cycle, one behind it in the next
RD="$W/repo-cyc2"; mkdir -p "$RD"; git -C "$RD" init -q -b main
for i in $(seq 1 40); do put_row "scripts/d$(printf '%03d' "$i").sh" "PROJ-95$(printf '%02d' "$i")" lab "" pr "$((7300 + i))" "$RD"; done
: > "$GCLOG"
HOLDS_GH="$GCKEYED" GC_GH_LOG="$GCLOG" GC_GH_SLEEP=0.05 run gcbox 1.0 "$RD"
contains "9885 cycle: the first pass of a big register is partial" "$OUT" "cycle=partial"
rm -f "$(rowf scripts/d001.sh "$RD")" "$(rowf scripts/d002.sh "$RD")" "$(rowf scripts/d003.sh "$RD")"
put_row scripts/0000-behind.sh PROJ-9591 lab "" pr 8301 "$RD"
put_row scripts/zzzz-ahead.sh PROJ-9592 lab "" pr 8302 "$RD"
done_at=""
for p in 1 2 3 4 5 6 7 8; do
    HOLDS_GH="$GCKEYED" GC_GH_LOG="$GCLOG" GC_GH_SLEEP=0.05 run gcbox 1.0 "$RD"
    case "$OUT" in *cycle=complete*) done_at="$p"; break ;; esac
done
same "9885 cycle: the cycle still completes after rows were removed and added behind and ahead of the cursor" "$([ -n "$done_at" ] && echo yes || echo no)" yes
same "9885 cycle: a dead row added ahead of the cursor is judged in the same cycle" "$(gone_or_row "$(rowf scripts/zzzz-ahead.sh "$RD")")" none
same "9885 cycle: a dead row added behind it waits for the next cycle" "$(gone_or_row "$(rowf scripts/0000-behind.sh "$RD")")" row
done_at=""
for p in 1 2 3 4 5 6 7 8; do
    HOLDS_GH="$GCKEYED" GC_GH_LOG="$GCLOG" GC_GH_SLEEP=0.05 run gcbox 1.0 "$RD"
    case "$OUT" in *cycle=complete*) done_at="$p"; break ;; esac
done
same "9885 cycle: ... and is judged when the next cycle comes round" "$([ -n "$done_at" ] && echo yes || echo no)/$(gone_or_row "$(rowf scripts/0000-behind.sh "$RD")")" "yes/none"

# a cursor of the first format (a position only) is accepted and starts a cycle there; the next write is the new format
RV="$W/repo-cyc3"; mkdir -p "$RV"; git -C "$RV" init -q -b main
put_row scripts/v1.sh PROJ-9611 lab "" pr 8611 "$RV"; put_row scripts/v2.sh PROJ-9612 lab "" pr 8612 "$RV"
put_row scripts/v3.sh PROJ-9613 lab "" pr 8613 "$RV"; put_row scripts/v4.sh PROJ-9614 lab "" pr 7614 "$RV"
printf '{"v":1,"dir":0,"name":"scripts%%2Fv2.sh"}\n' > "$(GCCUR "$RV")"
HOLDS_GH="$GCKEYED" GC_GH_LOG="$GCLOG" run gcbox 10 "$RV"
same "9885 cycle: a cursor of the first format is read as a cycle started at its position (every row judged)" "$(gone_or_row "$(rowf scripts/v1.sh "$RV")")/$(gone_or_row "$(rowf scripts/v3.sh "$RV")")/$(gone_or_row "$(rowf scripts/v4.sh "$RV")")" "none/none/row"
contains "9885 cycle: ... and that pass completes the cycle" "$OUT" "cycle=complete"
same "9885 cycle: ... and rewrites the cursor in the new format" "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["v"])' "$(GCCUR "$RV")" 2>&1)" 2

# a row that raises stops that pass, but the next one starts behind it: the tail is never starved by a crash
RP="$W/repo-poison"; mkdir -p "$RP"; git -C "$RP" init -q -b main
put_row scripts/p1.sh PROJ-9411 lab "" pr 8401 "$RP"; put_row scripts/p2.sh PROJ-9412 lab "" pr 8402 "$RP"; put_row scripts/p3.sh PROJ-9413 lab "" pr 8403 "$RP"
put_row scripts/px.sh PROJ-9419 lab "" pr 7401 "$RP"
put_row scripts/z1.sh PROJ-9421 lab "" pr 8404 "$RP"; put_row scripts/z2.sh PROJ-9422 lab "" pr 8405 "$RP"; put_row scripts/z3.sh PROJ-9423 lab "" pr 8406 "$RP"
HOLDS_GH="$GCKEYED" GC_GH_LOG="$W/gc-gh-poison.log" run python3 -I "$W/gcpoison.py" "$SUT" 30 "$RP" PROJ-9419
same "9885 progress: a pass that hits a raising row exits 2 and has removed the dead rows before it" "$RC/$(gone_or_row "$(rowf scripts/p1.sh "$RP")")/$(gone_or_row "$(rowf scripts/p3.sh "$RP")")" "2/none/none"
HOLDS_GH="$GCKEYED" GC_GH_LOG="$W/gc-gh-poison.log" run python3 -I "$W/gcpoison.py" "$SUT" 30 "$RP" PROJ-9419
same "9885 progress: the next pass gets past the raising row to the dead rows behind it" "$(gone_or_row "$(rowf scripts/z1.sh "$RP")")/$(gone_or_row "$(rowf scripts/z3.sh "$RP")")" "none/none"
same "9885 progress: ... and the raising row itself is kept, never read as dead" "$(gone_or_row "$(rowf scripts/px.sh "$RP")")" row

# a pass killed mid-sweep leaves its place; the next pass starts behind it, not at the first row
RK="$W/repo-kill"; mkdir -p "$RK"; git -C "$RK" init -q -b main
for i in 1 2 3 4 5 6 7 8; do put_row "scripts/k$i.sh" "PROJ-948$i" lab "" pr "710$i" "$RK"; done
: > "$GCLOG"
HOLDS_GH="$GCKEYED" GC_GH_LOG="$GCLOG" GC_GH_SLEEP=0.3 timeout -s KILL 1.5 python3 -I "$W/gcbox.py" "$SUT" 30 "$RK" > /dev/null 2>&1
same "9885 progress: the test's pass was killed mid-sweep" "$?" 137
same "9885 progress: a pass killed mid-sweep leaves a cursor" "$([ -s "$(GCCUR "$RK")" ] && echo cursor || echo none)" cursor
KN="$(gccur "$RK")"; KN="${KN#scripts%2Fk}"; KN="${KN%.sh}"
: > "$GCLOG"
HOLDS_GH="$GCKEYED" GC_GH_LOG="$GCLOG" run gcbox 30 "$RK"
same "9885 progress: the next pass starts behind the killed pass's place" "$(head -n 1 "$GCLOG")" "$((7100 + KN + 1))"  # read-sink-ok: GCLOG is this suite's own stub log under its scratch dir

# a row the deadline cut is not called judged: it is retried first next pass, unless it was already the first of a pass
RF="$W/repo-cut"; mkdir -p "$RF"; git -C "$RF" init -q -b main
put_row scripts/f1.sh PROJ-9441 lab "" pr 7001 "$RF"; put_row scripts/f2.sh PROJ-9442 lab "" pr 7002 "$RF"
put_row scripts/f3.sh PROJ-9443 lab "" pr 7003 "$RF"; put_row scripts/f4.sh PROJ-9444 lab "" pr 7004 "$RF"
put_row scripts/f9.sh PROJ-9449 lab "" pr 8449 "$RF"
: > "$GCLOG"
HOLDS_GH="$GCKEYED" GC_GH_LOG="$GCLOG" GC_GH_SLOW=3 run gcbox 1.0 "$RF"
same "9885 cut: a row the box cut after another row is not passed over (the cursor stays on the row before it)" "$(gccur "$RF")" "scripts%2Ff1.sh"
contains "9885 cut: ... and the pass counts it as cut, not judged" "$OUT" "cut=1"
contains "9885 cut: ... and is partial" "$OUT" "cycle=partial"
HOLDS_GH="$GCKEYED" GC_GH_LOG="$GCLOG" GC_GH_SLOW=3 run gcbox 1.0 "$RF"
same "9885 cut: a row cut as the first of a pass is passed over, so it cannot starve the rows behind it" "$(gccur "$RF")" "scripts%2Ff2.sh"
contains "9885 cut: ... and is still reported as cut" "$OUT" "cut=1"
HOLDS_GH="$GCKEYED" GC_GH_LOG="$GCLOG" GC_GH_SLOW=3 run gcbox 1.0 "$RF"
contains "9885 cut: the pass behind the slow row completes the cycle" "$OUT" "cycle=complete"
same "9885 cut: ... removed the dead tail and kept every alive row (the cut one included)" "$(gone_or_row "$(rowf scripts/f9.sh "$RF")")/$(gone_or_row "$(rowf scripts/f2.sh "$RF")")/$(gone_or_row "$(rowf scripts/f4.sh "$RF")")" "none/row/row"

# one predicate says whether a repo is gone, for the doctor and the cadence alike: only a real ENOENT is gone
mkdir -p "$W/gone-parent"
run hp repo-gone --repo "$W/gone-parent/no-such-repo"
same "9885 gone: a missing path under a searchable directory is gone (exit 0)" "$RC" 0
run hp repo-gone --repo "$R"
same "9885 gone: an existing repo is not gone (exit 1)" "$RC" 1
run hp repo-gone --repo relative/path
same "9885 gone: a relative path is not proven gone (exit 1)" "$RC" 1
ln -s "$W/gone-parent/nowhere" "$W/gone-dangling"
run hp repo-gone --repo "$W/gone-dangling"
same "9885 gone: a dangling symlink still exists (exit 1)" "$RC" 1
: > "$W/gone-file"
run hp repo-gone --repo "$W/gone-file"
same "9885 gone: a path that exists as a file is not gone (exit 1)" "$RC" 1
if [ "$(id -u)" -ne 0 ]; then
    mkdir -p "$W/gone-locked/under"; chmod 000 "$W/gone-locked"
    run hp repo-gone --repo "$W/gone-locked/under"
    chmod 700 "$W/gone-locked"
    same "9885 gone: a path behind a directory this user cannot search is unknown, not gone (exit 1)" "$RC" 1
else
    printf 'SKIP - 9885 gone: unsearchable parent (root searches any directory)\n'
fi

cat > "$W/gcwritefail.py" <<'PY'
import errno, importlib.util, sys
spec = importlib.util.spec_from_file_location("holds", sys.argv[1])
h = importlib.util.module_from_spec(spec); spec.loader.exec_module(h)
replace = h.os.replace
cursor = h.gc_state_path("gc-cursor", h.primary_of(sys.argv[2]))
def fail_cursor(src, dst):
    if dst == cursor:
        raise OSError(errno.ENOSPC, "fixture cursor storage full")
    return replace(src, dst)
h.os.replace = fail_cursor
sys.exit(h.main(["gc", "--repo", sys.argv[2]]))
PY
cat > "$W/bin/gh-gcwritefail" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
chmod +x "$W/bin/gh-gcwritefail"
RW="$W/repo-cursor-write-failure"; mkdir -p "$RW"; git -C "$RW" init -q -b main
for i in $(seq 1 30); do put_row "scripts/w$i.sh" "PROJ-97$i" lab "" pr "$((7500 + i))" "$RW"; done
HOLDS_GH="$W/bin/gh-gcwritefail" run python3 -I "$W/gcwritefail.py" "$SUT" "$RW"
same "gc cursor write failure keeps the sweep usable" "$RC" 0
same "gc cursor write failure emits one diagnostic per sweep, not one per row" "$(printf '%s\n' "$ERR" | grep -c '^holds: cannot write the gc cursor:' || true)" 1
same "gc cursor write failure preserves unknown claims at both ends of the sweep" "$(gone_or_row "$(rowf scripts/w1.sh "$RW")")/$(gone_or_row "$(rowf scripts/w30.sh "$RW")")" "row/row"

# a crash residue of a cursor write is only a stray file in the holds root: gc and read ignore it
: > "$REG/%00999.gc-cursor"
HOLDS_GH="$GCKEYED" GC_GH_LOG="$GCLOG" run gcbox 10 "$RV"
same "9885 residue: a leftover %00<pid>.gc-cursor in the holds root does not disturb gc" "$RC" 0
run hp read --repo "$RV"
same "9885 residue: ... or read" "$RC" 0
rm -f "$REG/%00999.gc-cursor"

cat > "$W/grantrace.py" <<'PY'
import contextlib, importlib.util, io, os, sys, time
spec = importlib.util.spec_from_file_location("holds", sys.argv[1]); h = importlib.util.module_from_spec(spec); spec.loader.exec_module(h)
h.LOCK_WAIT = 0.3
repo, row, doc = sys.argv[2], sys.argv[3], sys.argv[4]
grant = row + '.grant.PROJ-9802'
real_lock, real_link = h.dir_lock, os.link
state = {'locks': 0}
def dir_lock(d):
    state['locks'] += 1
    if state['locks'] == 2:
        os.utime(row, None)
    return real_lock(d)
def link(src, dst, *a, **k):
    if '%00taken' in os.path.basename(src) and dst == row:
        with contextlib.redirect_stdout(io.StringIO()):
            h.main(['gc', '--repo', repo])
    return real_link(src, dst, *a, **k)
h.dir_lock = dir_lock; os.link = link
rc = h.main(['claim', '--key', 'PROJ-9803', '--label', 'beta', '--doc', doc, '--repo', repo, 'scripts/race.sh'])
os.link = real_link
print('rc=%s row=%s grant=%s' % (rc, os.path.exists(row), os.path.exists(grant)))
PY
RR="$W/repo-grant-race"; mkdir -p "$RR"; git -C "$RR" init -q -b main
RRDOC="$(mkdoc PROJ-9801-race.md)"
put_row scripts/race.sh PROJ-9801 alpha "$RRDOC" brief "" "$RR"
: > "$(rowf scripts/race.sh "$RR").grant.PROJ-9802"
run python3 -I "$W/grantrace.py" "$SUT" "$RR" "$(rowf scripts/race.sh "$RR")" "$RRDOC"
same "10373 X09-10: a gc pass during the contender's restore leaves the live row's grant, the freshened row is restored and the claim is refused" "$RC/$OUT" "0/rc=1 row=True grant=True"

RX="$W/repo-abs-pr"; mkdir -p "$RX"; git -C "$RX" init -q -b main
printf '#!/usr/bin/env bash\necho MERGED\n' > "$W/bin/gh-merged10373"; chmod +x "$W/bin/gh-merged10373"
rm -rf "$REG/_abs"; mkdir -p "$REG/_abs"
ABSPR="$REG/_abs/$(esc /abs/bucket/other-repo-pr.md)"
printf 'PROJ-9811\tlab\t\tpr\t42\n' > "$ABSPR"; touch_ago 7200 "$ABSPR"
ABSBR="$REG/_abs/$(esc /abs/bucket/no-holder.md)"
printf 'PROJ-9812\tlab\t\tbrief\t\n' > "$ABSBR"; touch_ago 7200 "$ABSBR"
HOLDS_GH="$W/bin/gh-merged10373" run gcbox 10 "$RX"
same "10373 X16-2: a repository's gc leaves an absolute pr row whose PR state it reads from its own repository" "$RC/$(gone_or_row "$ABSPR")" "0/row"
same "10373 X16-2: ... and still removes an absolute row that is not a pull-request row and has no holder" "$RC/$(gone_or_row "$ABSBR")" "0/none"

cat > "$W/keeprow.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("holds", sys.argv[1]); h = importlib.util.module_from_spec(spec); spec.loader.exec_module(h)
h.remove_dead = lambda d, n, fields, mtime: False
sys.exit(h.main(["gc", "--repo", sys.argv[2]]))
PY
RK="$W/repo-dead-key-row"; mkdir -p "$RK"; git -C "$RK" init -q -b main
put_row scripts/kd1.sh PROJ-9831 lab "" brief "" "$RK"
put_row scripts/kd2.sh PROJ-9832 lab "" pr 7100 "$RK"
: > "$(rowf scripts/kd2.sh "$RK").grant.PROJ-9831"
HOLDS_GH="$GCSLOW" run python3 -I "$W/keeprow.py" "$SUT" "$RK"
same "10373 gc: a grant to a key judged dead stays while a row of that key is still there" "$RC/$(gone_or_row "$(rowf scripts/kd2.sh "$RK").grant.PROJ-9831")" "0/row"

cat > "$W/lockabs.py" <<'PY'
import fcntl, importlib.util, os, sys
spec = importlib.util.spec_from_file_location("holds", sys.argv[1]); h = importlib.util.module_from_spec(spec); spec.loader.exec_module(h)
h.LOCK_WAIT = 0.3
fd = os.open(sys.argv[3], os.O_RDONLY); fcntl.flock(fd, fcntl.LOCK_EX)
sys.exit(h.main(["gc", "--repo", sys.argv[2]]))
PY
RL="$W/repo-both-dirs"; mkdir -p "$RL"; git -C "$RL" init -q -b main
put_row scripts/kl1.sh PROJ-9841 lab "" brief "" "$RL"
put_row scripts/kl2.sh PROJ-9842 lab "" pr 7100 "$RL"
: > "$(rowf scripts/kl2.sh "$RL").grant.PROJ-9841"
mkdir -p "$REG/_abs"
HOLDS_GH="$GCSLOW" run python3 -I "$W/lockabs.py" "$SUT" "$RL" "$REG/_abs"
same "10373 gc: a dead key's grant stays while the other register directory is locked by a writer, and the pass completes" "$RC/$(gone_or_row "$(rowf scripts/kl2.sh "$RL").grant.PROJ-9841")" "0/row"
RL2="$W/repo-both-dirs-free"; mkdir -p "$RL2"; git -C "$RL2" init -q -b main
put_row scripts/kl1.sh PROJ-9841 lab "" brief "" "$RL2"
put_row scripts/kl2.sh PROJ-9842 lab "" pr 7100 "$RL2"
: > "$(rowf scripts/kl2.sh "$RL2").grant.PROJ-9841"
HOLDS_GH="$GCSLOW" run gcbox 10 "$RL2"
same "10373 gc: ... and goes when no writer holds either directory" "$RC/$(gone_or_row "$(rowf scripts/kl2.sh "$RL2").grant.PROJ-9841")" "0/none"

RP4="$W/repo-p4" RP4O="$W/repo-p4-origin.git" RP4W="$W/repo-p4-wt" RP4R="$W/repo-p4-rival"
git init -q --bare "$RP4O"
git init -q -b main "$RP4"
git -C "$RP4" remote add origin "$RP4O"
mkdir -p "$RP4/scripts/lib"
: > "$RP4/scripts/lib/rename-aliases.tsv"
for f in touched broad1 broad2 reverted synced otherpr; do echo base > "$RP4/scripts/$f.sh"; done
git -C "$RP4" add -A
git -C "$RP4" commit -q -m base
git -C "$RP4" push -q origin main
git -C "$RP4" worktree add -q "$RP4W" -b feat/p4-park origin/main
git -C "$RP4" worktree add -q "$RP4R" -b feat/p4-rival origin/main
cat > "$W/bin/gh-p4" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *"--json number"*) echo 441 ;;
    *"--json baseRefName"*) echo main ;;
    *"pr view 441"*) echo "${P4_STATE:-OPEN}" ;;
    *) echo OPEN ;;
esac
STUB
chmod +x "$W/bin/gh-p4"
DP4A="$(mkdoc PROJ-9901-N1-park.md '> **Writes:** scripts/touched.sh scripts/broad1.sh scripts/broad2.sh')"
DP4B="$(mkdoc PROJ-9902-N2-rival.md '> **Writes:** scripts/broad1.sh scripts/broad2.sh scripts/reverted.sh')"
P4TOK="sess-p4-9901-$$"
lock_hold "$DP4A" "$P4TOK"
lock_hold "$DP4B" "sess-p4-9902-$$"
run hp seed --key PROJ-9901 --label N1 --doc "$DP4A" --repo "$RP4"
same "P4: initial broad Writes seed exits 0" "$RC" 0
run hp claim --key PROJ-9901 --label N1 --doc "$DP4A" --repo "$RP4" --source claim scripts/reverted.sh
same "P4: transient claim on uncommitted file exits 0" "$RC" 0
put_row scripts/otherpr.sh PROJ-9901 N1 "$DP4A" pr 440 "$RP4"
put_row scripts/synced.sh PR-441 branch:feat/p4-park "" pr 441 "$RP4"; touch "$(rowf scripts/synced.sh "$RP4")"
echo edit1 >> "$RP4W/scripts/touched.sh"
echo edit1 >> "$RP4W/scripts/broad1.sh"
echo edit1 >> "$RP4W/scripts/synced.sh"
git -C "$RP4W" add -A
git -C "$RP4W" commit -q -m c1
run bash -c 'cd "$1" && shift && exec env HOLDS_GH="$1" python3 -I "$2" narrow --pr-park --key PROJ-9901 --label N1 --doc "$3" --repo "$4"' _ "$RP4" "$(command -v false)" "$SUT" "$DP4A" "$RP4W"
same "P4: narrow --pr-park whose PR lookup fails exits 0 and frees nothing" \
    "$RC/$(gone_or_row "$(rowf scripts/broad2.sh "$RP4")")" "0/row"
same "P4: failed lookup has no positive park acknowledgement" "$OUT" ""
run hp narrow --pr-park --key PROJ-9901 --label N1 --doc "$DP4A" --repo "$RP4W" --pr 441 --expected-base 0000000000000000000000000000000000000000
same "P4: mismatched expected base keeps broad hold and cannot acknowledge park" \
    "$RC/$OUT/$(gone_or_row "$(rowf scripts/broad2.sh "$RP4")")" "0//row"
run hp narrow --pr-park --key PROJ-9901 --label N1 --doc "$DP4A" --repo "$RP4W" --pr 441 --expected-head 0000000000000000000000000000000000000000
same "P4: mismatched expected head keeps broad hold and cannot acknowledge park" \
    "$RC/$OUT/$(gone_or_row "$(rowf scripts/broad2.sh "$RP4")")" "0//row"
run bash -c 'cd "$1" && shift && exec env HOLDS_GH="$1" python3 -I "$2" narrow --pr-park --key PROJ-9901 --label N1 --doc "$3" --repo "$4"' _ "$RP4" "$W/bin/gh-p4" "$SUT" "$DP4A" "$RP4W"
same "P4: narrow --pr-park from primary with --repo <worktree> and default --base main exits 0" "$RC" 0
same "P4: successful registration acknowledges the exact PR" "$OUT" "PR-PARK-REGISTERED 441"
same "P4: untouched Writes row remains unchanged at PR park" \
    "$(cut -f1,2,3,4 "$(rowf scripts/broad2.sh "$RP4")" 2>/dev/null | tr '\t' ' ')" "PROJ-9901 N1 $DP4A brief"
same "P4: uncommitted claim remains unchanged at PR park" \
    "$(cut -f1,2,3,4 "$(rowf scripts/reverted.sh "$RP4")" 2>/dev/null | tr '\t' ' ')" "PROJ-9901 N1 $DP4A claim"
same "P4: sync-prs PR-N row on the same PR is upgraded to the worker key's doc-bearing row" \
    "$(cut -f1,2,3,4,5 "$(rowf scripts/synced.sh "$RP4")" 2>/dev/null | tr '\t' ' ')" "PROJ-9901 N1 $DP4A pr 441"
git -C "$RP4W" checkout -q origin/main -- scripts/broad1.sh
git -C "$RP4W" commit -q -m drop-broad1
run bash -c 'cd "$1" && shift && exec env HOLDS_GH="$1" python3 -I "$2" narrow --to-branch-diff --key PROJ-9901 --label N1 --doc "$3" --repo "$4" --pr 441' _ "$RP4" "$W/bin/gh-p4" "$SUT" "$DP4A" "$RP4W"
same "P4: narrow --to-branch-diff frees a same-PR row dropped from origin/main...HEAD while keeping another PR's row" \
    "$RC/$(gone_or_row "$(rowf scripts/broad1.sh "$RP4")")/$(gone_or_row "$(rowf scripts/otherpr.sh "$RP4")")" "0/none/row"
printf '\n- 10:00 LIVE — PR-OPEN-PARKED pr=441\n' >> "$DP4A"
bash "$QL" release "$DP4A" "$P4TOK" >/dev/null 2>&1
same "P4: parked worker released its queue lock (status rc 0)" "$(bash "$QL" status "$DP4A" >/dev/null 2>&1; echo $?)" 0
touch_ago 7200 "$(rowf scripts/touched.sh "$RP4")" "$(rowf scripts/synced.sh "$RP4")"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$DP4A" > "$W/fleet-p4.json"
run env HOLDS_GH="$W/bin/gh-p4" python3 -I "$SUT" backfill --manifest "$W/fleet-p4.json" --repo "$RP4"
same "P4: backfill does not re-seed freed broad Writes of a narrowed PR-parked worker" \
    "$RC/$(gone_or_row "$(rowf scripts/broad1.sh "$RP4")")/$(gone_or_row "$(rowf scripts/broad2.sh "$RP4")")" "0/none/none"
run env HOLDS_GH="$W/bin/gh-p4" python3 -I "$SUT" seed --key PROJ-9902 --label N2 --doc "$DP4B" --repo "$RP4"
same "P4: concurrent worker immediately seeds the freed broad Writes files" "$RC" 0
run env HOLDS_GH="$W/bin/gh-p4" python3 -I "$SUT" claim --key PROJ-9902 --label N2 --doc "$DP4B" --repo "$RP4" scripts/touched.sh
same "P4: concurrent claim on touched PR file is refused after parked worker exited (open PR)" "$RC" 1
contains "P4: refusal names the parked PR holder" "$ERR" "PROJ-9901"
echo rival >> "$RP4R/scripts/touched.sh"
git -C "$RP4R" add scripts/touched.sh
run asw "$RP4R" PROJ-9902 "$DP4B" N2 env HOLDS_GH="$W/bin/gh-p4" python3 -I "$SUT" git-check --staged
same "P4: concurrent git-check --staged on touched PR file is refused after parked worker exited" "$RC" 1
git -C "$RP4R" reset -q; git -C "$RP4R" checkout -q -- scripts/touched.sh
run env HOLDS_GH="$W/bin/gh-p4" python3 -I "$SUT" gc --repo "$RP4"
same "P4: gc retains touched PR rows while PR is open after worker slot release" \
    "$RC/$(gone_or_row "$(rowf scripts/touched.sh "$RP4")")/$(gone_or_row "$(rowf scripts/synced.sh "$RP4")")" "0/row/row"
run env HOLDS_GH="$W/bin/gh-p4" P4_STATE=MERGED python3 -I "$SUT" claim --key PROJ-9902 --label N2 --doc "$DP4B" --repo "$RP4" scripts/touched.sh
same "P4: once PR merges, concurrent worker immediately claims the touched file" "$RC:$(cut -f1 "$(rowf scripts/touched.sh "$RP4")")" "0:PROJ-9902"
run env HOLDS_GH="$W/bin/gh-p4" P4_STATE=MERGED python3 -I "$SUT" gc --repo "$RP4"
same "P4: once PR merges, gc removes the remaining merged-PR row" "$(gone_or_row "$(rowf scripts/synced.sh "$RP4")")" "none"
rm -f "$(rowf scripts/touched.sh "$RP4")" "$(rowf scripts/broad1.sh "$RP4")" "$(rowf scripts/broad2.sh "$RP4")" "$(rowf scripts/reverted.sh "$RP4")" "$(rowf scripts/otherpr.sh "$RP4")"

DP4S1="$(mkdoc PROJ-9910-N1-slice1.md '> **Writes:** scripts/touched.sh scripts/broad1.sh')"
DP4S2="$(mkdoc PROJ-9910-N2-slice2.md '> **Writes:** scripts/broad2.sh')"
lock_hold "$DP4S1" "sess-p4-9910a-$$"
lock_hold "$DP4S2" "sess-p4-9910b-$$"
put_row scripts/touched.sh PROJ-9910 N1 "$DP4S1" pr 441 "$RP4"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"},{"doc":"%s","label":"N2"}]}\n' "$DP4S1" "$DP4S2" > "$W/fleet-p4-sib.json"
run env HOLDS_GH="$W/bin/gh-p4" python3 -I "$SUT" backfill --manifest "$W/fleet-p4-sib.json" --repo "$RP4"
same "P4: backfill skips narrowed slice N1 while seeding sibling slice N2 on the same ticket key" \
    "$RC/$(gone_or_row "$(rowf scripts/broad1.sh "$RP4")")/$(cut -f1,2 "$(rowf scripts/broad2.sh "$RP4")" 2>/dev/null | tr '\t' ' ')" "0/none/PROJ-9910 N2"
put_row scripts/broad1.sh PROJ-9910 N1 "$DP4S1" brief "" "$RP4"
run env HOLDS_GH="$W/bin/gh-p4" python3 -I "$SUT" narrow --to-branch-diff --key PROJ-9910 --label N1 --doc "$DP4S1" --repo "$RP4" --worktree "$RP4W" --pr 441
same "P4: sibling N1 narrow frees N1 untouched row while keeping sibling N2 active hold" "$RC/$(gone_or_row "$(rowf scripts/broad1.sh "$RP4")")/$(cut -f1,2 "$(rowf scripts/broad2.sh "$RP4")" 2>/dev/null | tr '\t' ' ')" "0/none/PROJ-9910 N2"
rm -f "$(rowf scripts/broad2.sh "$RP4")"
run env HOLDS_GH="$W/bin/gh-p4" P4_STATE=MERGED python3 -I "$SUT" backfill --manifest "$W/fleet-p4-sib.json" --repo "$RP4"
same "P4: backfill seeds worker when its prior narrowed PR row is already MERGED" \
    "$RC/$(cut -f1,2 "$(rowf scripts/broad1.sh "$RP4")" 2>/dev/null | tr '\t' ' ')" "0/PROJ-9910 N1"
rm -f "$(rowf scripts/touched.sh "$RP4")" "$(rowf scripts/synced.sh "$RP4")" "$(rowf scripts/broad1.sh "$RP4")" "$(rowf scripts/broad2.sh "$RP4")"

DP4RACE="$(mkdoc PROJ-9911-N1-race.md '> **Writes:** scripts/touched.sh scripts/broad1.sh scripts/broad2.sh')"
lock_hold "$DP4RACE" "sess-p4-9911-$$"
run hp seed --key PROJ-9911 --label N1 --doc "$DP4RACE" --repo "$RP4"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$DP4RACE" > "$W/fleet-p4-race.json"
cat > "$W/backfillrace.py" <<'PY'
import importlib.util, subprocess, sys
sut, manifest, repo, wt, doc, gh = sys.argv[1:7]
spec = importlib.util.spec_from_file_location("holds", sut)
h = importlib.util.module_from_spec(spec)
spec.loader.exec_module(h)
orig_parse = h.parse_text
fired = [False]
def hooked_parse(text, r=None):
    res = orig_parse(text, r)
    if not fired[0]:
        fired[0] = True
        env = dict(__import__("os").environ, HOLDS_GH=gh)
        result = subprocess.run([sys.executable, "-I", sut, "narrow", "--pr-park", "--key", "PROJ-9911", "--label", "N1", "--doc", doc, "--repo", wt, "--pr", "441"], check=True, env=env, capture_output=True, text=True)
        assert result.stdout.strip() == "PR-PARK-REGISTERED 441", result
    return res
h.parse_text = hooked_parse
sys.exit(h.main(["backfill", "--manifest", manifest, "--repo", repo]))
PY
run env HOLDS_GH="$W/bin/gh-p4" python3 -I "$W/backfillrace.py" "$SUT" "$W/fleet-p4-race.json" "$RP4" "$RP4W" "$DP4RACE" "$W/bin/gh-p4"
same "P4: concurrent park registration during backfill preserves broad brief rows" \
    "$RC/$OUT/$(gone_or_row "$(rowf scripts/broad1.sh "$RP4")")/$(gone_or_row "$(rowf scripts/broad2.sh "$RP4")")" "0/backfill: N1 narrowed/row/row"
rm -f "$(rowf scripts/touched.sh "$RP4")" "$(rowf scripts/synced.sh "$RP4")" "$(rowf scripts/broad1.sh "$RP4")" "$(rowf scripts/broad2.sh "$RP4")"

touch "$W/p4-unr.md"; DP4UNR="$(mkdoc PROJ-9913-N1-unr.md "> **Writes:** $W/p4-unr.md")"; lock_hold "$DP4UNR" "sess-p4-9913-$$"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$DP4UNR" > "$W/fleet-p4-unr.json"
python3 -I -c 'import importlib.util,os,subprocess,sys; s,m,r,w,d,g=sys.argv[1:7]; sp=importlib.util.spec_from_file_location("h",s); h=importlib.util.module_from_spec(sp); sp.loader.exec_module(h); o,f=h.dir_lock,[0]
def lk(p):
    if not f[0]:
        f[0]=1
        result=subprocess.run([sys.executable,"-I",s,"narrow","--pr-park","--key","PROJ-9913","--label","N1","--doc",d,"--repo",w,"--pr","441"],check=True,env=dict(os.environ,HOLDS_GH=g),capture_output=True,text=True)
        assert result.stdout.strip()=="PR-PARK-REGISTERED 441",result
    return o(p)
h.dir_lock=lk; sys.exit(h.main(["backfill","--manifest",m,"--repo",r]))' "$SUT" "$W/fleet-p4-unr.json" "$RP4" "$RP4W" "$DP4UNR" "$W/bin/gh-p4" > "$W/out-ar"
same "P4: concurrent narrow before _abs dir_lock skips _abs seed" "$(cat "$W/out-ar")/$(gone_or_row "$(rowf "$W/p4-unr.md" _abs)")" "backfill: N1 narrowed/none"
rm -f "$(rowf scripts/touched.sh "$RP4")" "$(rowf scripts/synced.sh "$RP4")"; mkdir -p "$(slugdir "$RP4")"; chmod 000 "$(slugdir "$RP4")"
run env HOLDS_GH="$W/bin/gh-p4" python3 -I "$SUT" backfill --manifest "$W/fleet-p4-unr.json" --repo "$RP4"; chmod 700 "$(slugdir "$RP4")"
same "P4: backfill faults without seeding when register dir cannot be enumerated" "$RC/$OUT/$(gone_or_row "$(rowf "$W/p4-unr.md" _abs)")" "3/backfill: N1 fault/none"

RP4U="$W/repo-p4-unrel" RP4UO="$W/repo-p4-unrel-origin.git"
git init -q --bare "$RP4UO"
git init -q -b main "$RP4U"
git -C "$RP4U" remote add origin "$RP4UO"
mkdir -p "$RP4U/scripts"
echo base > "$RP4U/scripts/touched.sh"
git -C "$RP4U" add -A
git -C "$RP4U" commit -q -m base
git -C "$RP4U" push -q origin main
git -C "$RP4U" checkout -q -b feat/unrel
echo unrel >> "$RP4U/scripts/touched.sh"
git -C "$RP4U" commit -q -a -m unrel-edit
DP4WT="$(mkdoc PROJ-9912-N1-wt.md '> **Writes:** scripts/touched.sh scripts/broad2.sh')"
lock_hold "$DP4WT" "sess-p4-9912-$$"
run hp seed --key PROJ-9912 --label N1 --doc "$DP4WT" --repo "$RP4"
run env HOLDS_GH="$W/bin/gh-p4" python3 -I "$SUT" narrow --to-branch-diff --key PROJ-9912 --label N1 --doc "$DP4WT" --repo "$RP4" --worktree "$RP4U" --pr 441
same "P4: narrow rejects --worktree from an unrelated repository without freeing target holds" \
    "$RC/$(gone_or_row "$(rowf scripts/broad2.sh "$RP4")")" "0/row"
run env HOLDS_GH="$W/bin/gh-p4" python3 -I "$SUT" narrow --to-branch-diff --key PROJ-9912 --label N1 --doc "$DP4WT" --repo "$RP4" --worktree "$RP4W" --pr 441
same "P4: narrow accepts --worktree belonging to target repository and frees untouched hold" \
    "$RC/$(gone_or_row "$(rowf scripts/broad2.sh "$RP4")")" "0/none"

# ---- the real register was never touched
# a before/after compare of the live register fails when a real worker writes during the run. Every row this
# suite writes names a doc or repo under $W, a path unique to this run: none may appear in the real register.
same "no row or event of this suite reached the real ~/.himmel/state/holds" "$(grep -rlF "$W" "$REAL_HOME/.himmel/state/holds" 2>/dev/null | grep -c . || true)" 0

if [ "$fails" -eq 0 ]; then
    printf 'test-holds: %d passed, 0 failed\n' "$total"
    exit 0
fi
printf 'test-holds: %d passed, %d failed\n' "$((total - fails))" "$fails"
exit 1
