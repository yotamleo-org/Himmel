#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains(), as in test-go.sh
# scripts/handover/chief-kit/test-append-results.sh - suite for
# append-results.sh, the helper that appends a worker's marker
# bullet at a handover doc's true EOF so it can never land mid-doc (the
# Edit-tool-anchors-on-an-old-bullet failure close-wrapped-worker.sh hit twice
# in one shift):
#   1. doc whose Results section is last  -> bullet appended at EOF, `- HH:MM ` prefix
#   2. doc with no trailing newline        -> bullet still lands as its own line
#   3. missing doc                        -> rc != 0, nothing written
#   4. doc with no `## Results` heading   -> rc != 0, doc unchanged
#   5. close-wrapped-worker.sh's WRAPPED gate (worker_tail_status, the shared
#      parser) accepts a WRAPPED bullet the helper appended AFTER older
#      out-of-order bullets, first try
#   6. a `## Results-old` heading (grep -q's old prefix match)
#      is rejected -> rc != 0, doc unchanged (word-boundary match only)
#
# Hermetic: temp dir only. Platform guard: POSIX bash 3.2+.
KP=HIMMEL
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/append-results.sh"
TAIL_STATUS_LIB="$HERE/../../lib/worker-tail-status.sh"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/append-results-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd)"
fails=0
mkdir -p "$tmp/vault/.git"
cp "$HERE/../../../templates/luna-second-brain/.gitleaks.toml" "$tmp/vault/.gitleaks.toml"
export TICK_VAULT_DIR="$tmp/vault"
# shellcheck disable=SC2016  # $* and $2 expand in the stub, not here
printf '#!/bin/sh\necho "$*" >> "%s/bus.log"\necho "adopted: legx chief old -> $2"\n' "$tmp" > "$tmp/bus"
chmod +x "$tmp/bus"
export APPEND_RESULTS_BUS="$tmp/bus"
export HIMMEL_BUS_NAME=legx
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)) ;; esac; }

d1="$tmp/d1.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE fixture\n' > "$d1"
rc=0; bash "$SCRIPT" "$d1" "READY fixture" >/dev/null 2>&1 || rc=$?
check "1: appends rc 0" "$rc" 0
last_line="$(tail -n 1 "$d1")"
contains "1: last line is the new bullet body" "$last_line" "READY fixture"
case "$last_line" in
    "- "[0-9][0-9]:[0-9][0-9]" READY fixture") echo "ok - 1: last line has - HH:MM prefix" ;;
    *) echo "FAIL - 1: last line has no - HH:MM prefix: [$last_line]"; fails=$((fails+1)) ;;
esac
bullet_count1="$(grep -c '^- ' "$d1")"
check "1: old bullet is still present (2 bullets total)" "$bullet_count1" 2

d2="$tmp/d2.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE fixture' > "$d2"
rc=0; bash "$SCRIPT" "$d2" "WRAPPED fixture" >/dev/null 2>&1 || rc=$?
check "2: appends rc 0 despite missing trailing newline" "$rc" 0
contains "2: original last line preserved intact" "$(sed -n '5p' "$d2")" "- 10:00 LIVE fixture"
last_line2="$(tail -n 1 "$d2")"
contains "2: new bullet is its own line" "$last_line2" "WRAPPED fixture"
bullet_count2="$(grep -c '^- ' "$d2")"
check "2: two distinct bullets (not glued together)" "$bullet_count2" 2

rc=0; bash "$SCRIPT" "$tmp/does-not-exist.md" "LIVE fixture" >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] && echo "ok - 3: missing doc rc != 0" || { echo "FAIL - 3: missing doc rc == 0"; fails=$((fails+1)); }
[ -e "$tmp/does-not-exist.md" ] && { echo "FAIL - 3: missing doc got created"; fails=$((fails+1)); } || echo "ok - 3: nothing written"

d4="$tmp/d4.md"
printf '# worker\n\nno results section here\n' > "$d4"
before_d4="$(cat "$d4")"
rc=0; bash "$SCRIPT" "$d4" "LIVE fixture" >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] && echo "ok - 4: no Results heading rc != 0" || { echo "FAIL - 4: no Results heading rc == 0"; fails=$((fails+1)); }
after_d4="$(cat "$d4")"
check "4: doc unchanged" "$after_d4" "$before_d4"

d5="$tmp/d5.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE start\n- 09:30 FINDING q1\n- 09:35 RESOLVED ruled\n- 09:40 READY 123 abc GREEN\n' > "$d5"
rc=0; bash "$SCRIPT" "$d5" "WRAPPED merged" >/dev/null 2>&1 || rc=$?
check "5: append succeeds rc 0" "$rc" 0
# shellcheck source=scripts/lib/worker-tail-status.sh
# shellcheck disable=SC1090,SC1091
. "$TAIL_STATUS_LIB"
marker="$(worker_tail_status "$d5")"
check "5: worker_tail_status reads WRAPPED first try" "$marker" "WRAPPED"

d6="$tmp/d6.md"
printf '# worker\n\n## Results-old\n\nstale content\n' > "$d6"
before_d6="$tmp/d6.before"
cp "$d6" "$before_d6"
rc=0; bash "$SCRIPT" "$d6" "LIVE fixture" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 4 ] && echo "ok - 6: '## Results-old' heading rc == 4 (no-heading refusal, not a real Results heading)" || { echo "FAIL - 6: '## Results-old' heading rc == $rc, want 4"; fails=$((fails+1)); }
cmp -s "$d6" "$before_d6" && echo "ok - 6: doc unchanged" || { echo "FAIL - 6: doc unchanged"; fails=$((fails+1)); }

d7="$tmp/d7.md"
printf '# worker\n\nYour RETASK token is X-1.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE working\n' > "$d7"
printf '%s\n' '- 10:01 PARKED-BANK historical row' >> "$d7"
check "7: the saved legacy marker is readable" "$(worker_tail_status "$d7")" "PARKED-BANK"
rc=0; bash "$SCRIPT" "$d7" "PARKED-BANK waiting; earlier marker was PARKED-BANK" >/dev/null 2>&1 || rc=$?
check "7: legacy input appends" "$rc" 0
check "7: new row uses the current marker and preserves the message" \
    "$(tail -1 "$d7" | cut -d' ' -f3-)" "PARKED-USAGE waiting; earlier marker was PARKED-BANK"
bash "$SCRIPT" "$d7" "RESUMED bank lifted" >/dev/null 2>&1
check "7: worker_tail_status reads RESUMED" "$(worker_tail_status "$d7")" "RESUMED"
rc=0; bash "$SCRIPT" "$d7" "PARKED-USAGE committed and pushed, waiting for RESUME" >/dev/null 2>&1 || rc=$?
check "7: PARKED-USAGE append rc 0" "$rc" 0
check "7: worker_tail_status reads PARKED-USAGE, not the earlier RESUMED" "$(worker_tail_status "$d7")" "PARKED-USAGE"
bash "$SCRIPT" "$d7" "RESUMED usage lifted" >/dev/null 2>&1
before_d7="$tmp/d7.before"; cp "$d7" "$before_d7"
rc=0; bash "$SCRIPT" "$d7" "SHIPPED the thing" >/dev/null 2>&1 || rc=$?
check "7: a coined leading marker is refused rc 6" "$rc" 6
cmp -s "$d7" "$before_d7" && echo "ok - 7: refused doc unchanged" || { echo "FAIL - 7: refused doc unchanged"; fails=$((fails+1)); }
for ok in "CONSULT design :: q :: read: x" "SUCCESSION accepted: a replaces b" "MAIN-RED job case" "ANSWER use easing X" "Released the lock"; do
    rc=0; bash "$SCRIPT" "$d7" "$ok" >/dev/null 2>&1 || rc=$?
    check "7: non-status bullet '${ok%% *}' still appends" "$rc" 0
done

printf 'shopt -u globasciiranges 2>/dev/null\n' > "$tmp/collate.env"
rc=0; LC_ALL=en_US.UTF-8 BASH_ENV="$tmp/collate.env" bash "$SCRIPT" "$d7" "Released the lock" >/dev/null 2>&1 || rc=$?
check "7: a collating locale does not read a capitalised word as a coined marker" "$rc" 0

d8="$tmp/ACME-9-roadmap-chief.md"
printf '# chief\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d8"
d8b="$tmp/no-worker-label.md"
cp "$d8" "$d8b"
d8leg="$tmp/$KP-9-N1-fixture-2026-10-06.md"
printf '# worker\n\nYour RETASK token is X-1.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d8leg"
for ok in "MERGED #12 → abc123" "VERDICT go on 12" "OPERATOR approved" "READY-STAGE 12" "ACME-9 follow-up filed" "free text bullet"; do
    for doc in "$d8" "$d8b"; do
        rc=0; bash "$SCRIPT" "$doc" "$ok" >/dev/null 2>&1 || rc=$?
        check "8: '${ok%% *}' on ${doc##*/} rc 0" "$rc" 0
    done
done
rc=0; bash "$SCRIPT" "$d8leg" "SHIPPED the thing" >/dev/null 2>&1 || rc=$?
check "8: a worker doc still refuses a coined marker rc 6" "$rc" 6
rc=0; bash "$SCRIPT" "$d8leg" "MERGED #12 → abc123" >/dev/null 2>&1 || rc=$?
check "8: a worker doc refuses MERGED (not worker vocabulary) rc 6" "$rc" 6
d8chief="$tmp/HIMMEL-nextleg-2026-10-25A-roadmap-chief.md"
printf '# chief\n\nN1 RETASK token is X-1.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d8chief"
rc=0; bash "$SCRIPT" "$d8chief" "MERGED #12 → abc123" >/dev/null 2>&1 || rc=$?
check "8: a chief doc takes MERGED rc 0" "$rc" 0

d8new="$tmp/$KP-9-N3-fixture-2026-10-06.md"
printf '# worker\n\nYour RETASK nonce is X-1.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d8new"
rc=0; bash "$SCRIPT" "$d8new" "SHIPPED the thing" >/dev/null 2>&1 || rc=$?
check "8: a RETASK-nonce worker doc refuses a coined marker rc 6" "$rc" 6
rc=0; bash "$SCRIPT" "$d8new" "LIVE working" >/dev/null 2>&1 || rc=$?
check "8: a RETASK-nonce worker doc takes a vocabulary marker rc 0" "$rc" 0
d8prose="$tmp/prose-notes.md"
printf '# notes\n\nPer-worker RETASK nonces use the phrase "Your RETASK nonce is".\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d8prose"
rc=0; bash "$SCRIPT" "$d8prose" "MERGED #12" >/dev/null 2>&1 || rc=$?
check "8: prose naming RETASK nonces is not a worker doc" "$rc" 0

d9="$tmp/$KP-9-N2-fixture-2026-10-06.md"
printf '# worker\n\nYour RETASK token is X-1.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d9"
before_d9="$tmp/d9.before"; cp "$d9" "$before_d9"
for coined in "WIP halfway" "OK done" "PR 12 open" "WIP"; do
    rc=0; bash "$SCRIPT" "$d9" "$coined" >/dev/null 2>&1 || rc=$?
    check "9: short coined '${coined%% *}' refused rc 6" "$rc" 6
done
cmp -s "$d9" "$before_d9" && echo "ok - 9: refused doc unchanged" || { echo "FAIL - 9: refused doc unchanged"; fails=$((fails+1)); }
for real in LIVE FINDING RESOLVED READY BLOCKED HALTED WRAPPED PARKED-BANK PARKED-USAGE RESUMED; do
    rc=0; bash "$SCRIPT" "$d9" "$real x" >/dev/null 2>&1 || rc=$?
    check "9: marker $real still appends" "$rc" 0
done
rc=0; bash "$SCRIPT" "$d9" "A single capital then prose" >/dev/null 2>&1 || rc=$?
check "9: a one-letter lead is prose, appends" "$rc" 0

if command -v gitleaks >/dev/null 2>&1; then
    d10="$tmp/d10.md"
    printf '# worker\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d10"
    lock_tok="cachyos-x8664-pid2124755"
    rc=0; bash "$SCRIPT" "$d10" "LIVE — release-token: \`$lock_tok\`, base 96101f2c32c0ca668ba9e1e5f3415cb14db9572e" >/dev/null 2>&1 || rc=$?
    check "10: a grammar token and a sha append rc 0" "$rc" 0
    cp "$d10" "$tmp/d10.before"
    key="AKIA$(printf 'Z7Q2M5HX%.0s' 1 2)"
    mkdir -p "$tmp/gzname"
    real_mktemp="$(command -v mktemp)"
    cat > "$tmp/gzname/mktemp" <<SH
#!/bin/sh
case "\$1 \$2" in
    "-d "*/prim.XXXXXX) d="\${2%XXXXXX}gzgKkc"; : > "$tmp/gzname/forced"; mkdir "\$d" && echo "\$d" ;;
    */append-results?XXXXXX" ") f="\${1%XXXXXX}gzgKkc"; : > "$tmp/gzname/forced"; : > "\$f"; echo "\$f" ;;
    *) exec "$real_mktemp" "\$@" ;;
esac
SH
    chmod +x "$tmp/gzname/mktemp"
    rc=0; err="$(TMPDIR="$tmp/gzname" PATH="$tmp/gzname:$PATH" bash "$SCRIPT" "$d10" "FINDING aws_access_key_id = $key" 2>&1 >/dev/null)" || rc=$?
    check "10: the scan file got the forced name" "$([ -f "$tmp/gzname/forced" ] && echo forced)" forced
    check "10: a secret-shaped bullet is refused rc 7" "$rc" 7
    contains "10: the refusal carries the reword hint" "$err" "reword the bullet"
    case "$err" in *"$key"*) echo "FAIL - 10: the refusal echoes the secret"; fails=$((fails+1)) ;; *) echo "ok - 10: the refusal never echoes the secret" ;; esac
    nonce10="R-$(printf 'retask value of this fixture' | git hash-object --stdin | cut -c1-32)"
    [[ $nonce10 =~ ^R-[0-9a-f]{32}$ ]] || { echo "SETUP ERROR: the made-up RETASK value has the wrong shape"; exit 1; }
    cp "$d10" "$tmp/d10.nonce"
    for shape in 'your RETASK @ is:' 'Last @:' 'accepted by @ chain,'; do
        rc=0; err="$(bash "$SCRIPT" "$d10" "FINDING ${shape/@/token} \`$nonce10\`" 2>&1 >/dev/null)" || rc=$?
        check "10: '${shape/@/token}' before a RETASK value is refused rc 7" "$rc" 7
        contains "10: '${shape/@/token}': the refusal names the wording to use" "$err" 'write "nonce", not "token"'
        contains "10: '${shape/@/token}': the refusal names file and line" "$err" "$d10 line $(($(wc -l < "$d10") + 1)) "
        case "$err" in *"$nonce10"*) check "10: '${shape/@/token}': the refusal never echoes the value" echoed hidden ;; esac
        rc=0; bash "$SCRIPT" "$tmp/d10.nonce" "FINDING ${shape/@/nonce} \`$nonce10\`" >/dev/null 2>&1 || rc=$?
        check "10: '${shape/@/nonce}' appends" "$rc" 0
    done
    printf '# worker\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n\n## State\n\n- a\n- b\n' > "$tmp/d10.state"
    rc=0; err="$(bash "$SCRIPT" "$tmp/d10.state" "FINDING Last token: \`$nonce10\`" 2>&1 >/dev/null)" || rc=$?
    check "10: refused with a section after Results rc 7" "$rc" 7
    contains "10: the refusal names the line under Results, not the end of the file" "$err" "d10.state line 6 "
    cmp -s "$d10" "$tmp/d10.before" && echo "ok - 10: refused doc unchanged" || { echo "FAIL - 10: refused doc unchanged"; fails=$((fails+1)); }
else
    echo "ok - 10: skipped (gitleaks not installed)"
fi
mkdir -p "$tmp/badgl"
printf '#!/bin/sh\nexit 3\n' > "$tmp/badgl/gitleaks"; chmod +x "$tmp/badgl/gitleaks"
d10b="$tmp/d10b.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d10b"
rc=0; err="$(PATH="$tmp/badgl:$PATH" bash "$SCRIPT" "$d10b" "READY unscanned" 2>&1 >/dev/null)" || rc=$?
check "10: an unusable gitleaks still appends rc 0" "$rc" 0
contains "10: an unusable gitleaks is said, not taken for clean" "$err" "WITHOUT a secret scan"
cp "$d10b" "$tmp/d10b.before"
rc=0; TMPDIR="$tmp/no-such-folder" bash "$SCRIPT" "$d10b" "READY no scan folder" >/dev/null 2>&1 || rc=$?
check "10: no folder for the scan file refuses rc 13" "$rc" 13
cmp -s "$d10b" "$tmp/d10b.before" && echo "ok - 10: refused doc unchanged without a scan folder" || { echo "FAIL - 10: doc changed without a scan"; fails=$((fails+1)); }

d11="$tmp/$KP-9-N2-fixture-2026-10-21.md"
printf '# worker\n\nYour RETASK token is X-2.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d11"
: > "$tmp/bus.log"
rc=0; bash "$SCRIPT" "$d11" "SUCCESSION accepted: CON-B-chief replaces CON-A-chief" >/dev/null 2>&1 || rc=$?
check "11: the acknowledgement appends rc 0" "$rc" 0
check "11: the bus adopts the new chief" "$(cat "$tmp/bus.log")" "adopt CON-B-chief"
check "11: the adopt result is a bullet, its arrow never a '>'" "$(grep -c '^- [0-9:]* bus-adopt: adopted: legx chief old → CON-B-chief$' "$d11")" 1
check "11: the SUCCESSION bullet stays the newest line" "$(tail -n 1 "$d11" | sed 's/^- [0-9:]* //')" "SUCCESSION accepted: CON-B-chief replaces CON-A-chief"
printf '#!/bin/sh\necho "bus: CON-C-chief does not succeed CON-B-chief" >&2\nexit 1\n' > "$tmp/bus"
rc=0; bash "$SCRIPT" "$d11" "SUCCESSION accepted: CON-C-chief replaces CON-B-chief" >/dev/null 2>&1 || rc=$?
check "11: a refused adopt still appends rc 0" "$rc" 0
check "11: a refused adopt is recorded with its reason" "$(grep -c '^- [0-9:]* bus-adopt: refused (bus: CON-C-chief does not succeed CON-B-chief)$' "$d11")" 1
check "11: after a refusal the SUCCESSION bullet stays the newest line" "$(tail -n 1 "$d11" | sed 's/^- [0-9:]* //')" "SUCCESSION accepted: CON-C-chief replaces CON-B-chief"
printf '#!/bin/sh\necho "$*" >> "%s/bus.log"\n' "$tmp" > "$tmp/bus"
: > "$tmp/bus.log"
bash "$SCRIPT" "$d11" "SUCCESSION accepted: CON-D-chief replaces CON-C-chief and more" >/dev/null 2>&1
bash "$SCRIPT" "$d8" "SUCCESSION accepted: CON-D-chief replaces CON-C-chief" >/dev/null 2>&1
check "11: no adopt for trailing text or a chief doc" "$(cat "$tmp/bus.log")" ""
HIMMEL_BUS_NAME='' bash "$SCRIPT" "$d11" "SUCCESSION accepted: CON-E-chief replaces CON-D-chief" >/dev/null 2>&1
check "11: a worker with no bus identity runs no adopt" "$(cat "$tmp/bus.log")" ""
check "11: a worker with no bus identity gets no bus-adopt bullet" "$(tail -n 2 "$d11" | grep -c 'bus-adopt:')" 0
printf '#!/bin/sh\nexec sleep 30\n' > "$tmp/bus"
rc=0; APPEND_RESULTS_BUS_TIMEOUT=1 bash "$SCRIPT" "$d11" "SUCCESSION accepted: CON-F-chief replaces CON-E-chief" >/dev/null 2>&1 || rc=$?
check "11: a stalled adopt still appends rc 0" "$rc" 0
check "11: a stalled adopt is recorded as timed out" "$(grep -c '^- [0-9:]* bus-adopt: refused (timed out after 1s)$' "$d11")" 1
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$*" >> "%s/bus.log"\necho "adopted: legx chief $2 -> $2"\n' "$tmp" > "$tmp/bus"
: > "$tmp/bus.log"
before11="$(grep -c 'bus-adopt:' "$d11")"
bash "$SCRIPT" "$d11" "SUCCESSION accepted: CON-F-chief replaces CON-E-chief" >/dev/null 2>&1
check "11: a repeated acknowledgement still runs the adopt" "$(cat "$tmp/bus.log")" "adopt CON-F-chief"
check "11: an unchanged chief writes no bus-adopt bullet" "$(grep -c 'bus-adopt:' "$d11")" "$before11"

d12="$tmp/$KP-9-N3-fixture-2026-10-21.md"
printf '# worker\n\nYour RETASK token is X-3.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n- 10:05 SUCCESSION accepted: CON-B-chief replaces CON-A-chief\n- 10:09 SUCCESSION accepted: CON-C-chief replaces CON-B-chief\n' > "$d12"
# shellcheck disable=SC2016  # $* and $2 expand in the stub, not here
printf '#!/bin/sh\necho "$*" >> "%s/bus.log"\necho "adopted: legx chief CON-A-chief -> $2"\n' "$tmp" > "$tmp/bus"
: > "$tmp/bus.log"
rc=0; bash "$SCRIPT" "$d12" "LIVE working" >/dev/null 2>&1 || rc=$?
check "12: the marker bullet appends rc 0" "$rc" 0
check "12: the bus adopts the newest accepted successor" "$(cat "$tmp/bus.log")" "adopt CON-C-chief"
check "12: a changed chief is recorded as a bus-adopt bullet" "$(grep -c '^- [0-9:]* bus-adopt: adopted: legx chief CON-A-chief → CON-C-chief$' "$d12")" 1
check "12: the marker bullet stays the newest line" "$(tail -n 1 "$d12" | sed 's/^- [0-9:]* //')" "LIVE working"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$*" >> "%s/bus.log"\necho "adopted: legx chief $2 -> $2"\n' "$tmp" > "$tmp/bus"
: > "$tmp/bus.log"
bash "$SCRIPT" "$d12" "READY 1 abc GREEN" >/dev/null 2>&1
check "12: an already-adopted worker still runs the idempotent adopt" "$(cat "$tmp/bus.log")" "adopt CON-C-chief"
check "12: no change writes no bus-adopt bullet" "$(grep -c 'bus-adopt:' "$d12")" 1
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$*" >> "%s/bus.log"\necho "bus: chief CON-B-chief on the chain to CON-C-chief is still live" >&2\nexit 1\n' "$tmp" > "$tmp/bus"
: > "$tmp/bus.log"
rc=0; bash "$SCRIPT" "$d12" "BLOCKED waiting" >/dev/null 2>&1 || rc=$?
check "12: a refused re-adopt was attempted" "$(cat "$tmp/bus.log")" "adopt CON-C-chief"
check "12: a refused re-adopt still appends rc 0" "$rc" 0
check "12: a refused re-adopt writes no bullet" "$(grep -c 'bus-adopt:' "$d12")" 1
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$*" >> "%s/bus.log"\n' "$tmp" > "$tmp/bus"
: > "$tmp/bus.log"
bash "$SCRIPT" "$d12" "CONSULT design :: q :: read: x" >/dev/null 2>&1
check "12: a non-marker bullet runs no adopt" "$(cat "$tmp/bus.log")" ""
d12b="$tmp/$KP-9-N4-fixture-2026-10-21.md"
printf '# worker\n\nYour RETASK token is X-4.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d12b"
bash "$SCRIPT" "$d12b" "LIVE no succession yet" >/dev/null 2>&1
check "12: a doc with no accepted succession runs no adopt" "$(cat "$tmp/bus.log")" ""
HIMMEL_BUS_NAME='' bash "$SCRIPT" "$d12" "LIVE unbound" >/dev/null 2>&1
check "12: a worker with no bus identity runs no re-adopt" "$(cat "$tmp/bus.log")" ""

anc13="$tmp/anchor13"
mkdir -p "$anc13/scripts/handover/chief-kit" "$anc13/scripts/lib" "$anc13/marketplace/plugins/himmel-bus/bin"
for f13 in append-results.sh bucket-gitleaks.sh worker-doc-lock.sh; do cp "$HERE/$f13" "$anc13/scripts/handover/chief-kit/$f13"; done
cp "$HERE/../../lib/git-clean.sh" "$HERE/../../lib/jira-cli-path.sh" "$HERE/../../lib/flock.sh" "$HERE/../../lib/prim.sh" "$anc13/scripts/lib/" || { echo "FAIL: fixture setup (cp)" >&2; exit 1; }
cp -r "$HERE/../../lib/flock-fallback" "$anc13/scripts/lib/" || { echo "FAIL: fixture setup (cp)" >&2; exit 1; }
# shellcheck disable=SC2016  # $2 expands in the stub, not here
printf '#!/bin/sh\necho "adopted: legx chief CON-A-chief -> $2"\n' > "$anc13/marketplace/plugins/himmel-bus/bin/bus"
chmod +x "$anc13/marketplace/plugins/himmel-bus/bin/bus"
git13() { git -C "$anc13" -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
git13 init -q
git13 add -A
git13 commit -q -m fixture
wt13="$tmp/wt13"
git13 worktree add -q "$wt13" -b leg13
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "bus: old chief CON-A-chief is not gone and sent no relay naming $2" >&2\nexit 1\n' > "$wt13/marketplace/plugins/himmel-bus/bin/bus"
d13="$tmp/$KP-9-N5-fixture-2026-10-21.md"
printf '# worker\n\nYour RETASK token is X-5.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d13"
rc=0; env -u APPEND_RESULTS_BUS bash "$wt13/scripts/handover/chief-kit/append-results.sh" "$d13" "SUCCESSION accepted: CON-B-chief replaces CON-A-chief" >/dev/null 2>&1 || rc=$?
check "13: the acknowledgement appends rc 0" "$rc" 0
check "13: a stale worktree bus adopts through the anchor's" "$(grep -c '^- [0-9:]* bus-adopt: adopted: legx chief CON-A-chief → CON-B-chief \[via anchor\]$' "$d13")" 1
rm -f "$anc13/marketplace/plugins/himmel-bus/bin/bus"
d13b="$tmp/$KP-9-N6-fixture-2026-10-21.md"
printf '# worker\n\nYour RETASK token is X-6.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d13b"
rc=0; env -u APPEND_RESULTS_BUS bash "$wt13/scripts/handover/chief-kit/append-results.sh" "$d13b" "SUCCESSION accepted: CON-B-chief replaces CON-A-chief" >/dev/null 2>&1 || rc=$?
check "13: no anchor bus still appends rc 0" "$rc" 0
check "13: no anchor bus falls back to the worktree copy and says so" "$(grep -c '^- [0-9:]* bus-adopt: refused (bus: old chief CON-A-chief is not gone and sent no relay naming CON-B-chief) \[via worktree\]$' "$d13b")" 1
d13c="$tmp/$KP-9-N7-fixture-2026-10-21.md"
printf '# worker\n\nYour RETASK token is X-7.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d13c"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "adopted: legx chief old -> $2"\n' > "$tmp/bus"
rc=0; bash "$wt13/scripts/handover/chief-kit/append-results.sh" "$d13c" "SUCCESSION accepted: CON-B-chief replaces CON-A-chief" >/dev/null 2>&1 || rc=$?
check "13: an explicit APPEND_RESULTS_BUS still wins and is not labelled" "$(grep -c '^- [0-9:]* bus-adopt: adopted: legx chief old → CON-B-chief$' "$d13c")" 1

d14="$tmp/$KP-9-N14-fixture-2026-11-08-RESUME.md"
printf '# worker\n\nYour RETASK token is X-14.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n\n## State at hand-off\n\n- committed\n\n## Remaining steps\n\n- ship\n\n## Traps learned\n\n- a trap\n' > "$d14"
WORKER_SESSION_JIRA_STATUS=0 bash "$SCRIPT" "$d14" "WRAPPED fixture" >/dev/null 2>&1
check "14: the bullet is the line right after the old Results bullet" "$(sed -n '8p' "$d14" | sed 's/^- [0-9:]* //')" "WRAPPED fixture"
check "14: the blank line then the State heading follow it" "$(sed -n '9,10p' "$d14" | tr '\n' '|')" "|## State at hand-off|"
check "14: the later sections are unchanged" "$(sed -n '11,$p' "$d14" | tr '\n' '|')" "|- committed||## Remaining steps||- ship||## Traps learned||- a trap|"
check "14: the file's last line is still the old trap bullet" "$(tail -n 1 "$d14")" "- a trap"
d14b="$tmp/$KP-9-N15-fixture-2026-11-08-RESUME.md"
printf '# worker\n\nYour RETASK token is X-15.\n\n## Results (newest at the bottom)\n\n## Chief Rulings (newest at the bottom)\n\n- 10:00 ruling\n\n## Traps learned\n\n- a trap\n' > "$d14b"
WORKER_SESSION_JIRA_STATUS=0 bash "$SCRIPT" "$d14b" "LIVE fixture" >/dev/null 2>&1
check "14: with a Chief Rulings section after Results the bullet lands at its end, in doc order" "$(sed -n '9,10p' "$d14b" | sed 's/^- [0-9:]* //' | tr '\n' '|')" "ruling|LIVE fixture|"

mkdir -p "$tmp/sep/co/scripts/lib" "$tmp/sep/meta"
cp "$HERE/../../lib/git-clean.sh" "$HERE/../../lib/jira-cli-path.sh" "$HERE/../../lib/flock.sh" "$HERE/../../lib/prim.sh" "$tmp/sep/co/scripts/lib/" || { echo "FAIL: fixture setup (cp)" >&2; exit 1; }
cp -r "$HERE/../../lib/flock-fallback" "$tmp/sep/co/scripts/lib/" || { echo "FAIL: fixture setup (cp)" >&2; exit 1; }
git init -q --separate-git-dir "$tmp/sep/meta/gitdir" "$tmp/sep/co"
check "14: the separate-git-dir fixture was built" "$([ -f "$tmp/sep/co/.git" ] && [ -d "$tmp/sep/meta/gitdir" ] && echo built)" built
# shellcheck disable=SC2016  # $1 expands in the child shell
check "14: a separate git dir names no primary root, never its parent" "$(bash -c '. "$1"; himmel_primary_root; echo "rc=$?"' _ "$tmp/sep/co/scripts/lib/jira-cli-path.sh")" "rc=1"

K1=ACME-1; K2=ACME-2
JIRA15="$tmp/jira15"
cat > "$JIRA15" <<'STUB'
#!/bin/sh
echo "$*" >> "$STUB_DIR/calls.log"
case "$1" in
    comment) [ -z "${STUB_FAIL:-}" ] || exit 1; printf '%s\n' "$3" >> "$STUB_DIR/comments.$2" ;;
    comments) cat "$STUB_DIR/comments.$2" 2>/dev/null; exit 0 ;;
esac
STUB
chmod +x "$JIRA15"
export OWE_JIRA_CLI="$JIRA15" STUB_DIR="$tmp"
d15="$tmp/ACME-9-CH-fixture-2026-11-24-chief.md"
printf '# chief\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d15"
rc=0; bash "$SCRIPT" "$d15" "PROOF ACME-1 o87 PASS 2026-11-23 doc:706" >/dev/null 2>&1 || rc=$?
check "15: a PROOF bullet appends rc 0" "$rc" 0
check "15: the bullet is in the doc" "$(grep -c " PROOF $K1 o87 PASS 2026-11-23 doc:706\$" "$d15")" 1
check "15: the ticket carries the PROOF line keyed by the row id" "$(cat "$tmp/comments.$K1" 2>/dev/null)" "PROOF o87 PASS 2026-11-23 doc:706"
rc=0; bash "$SCRIPT" "$d15" "LIVE-PROOF ACME-2 o3 FAIL 2026-11-23 specs/audits/slice-a.md capacity none, link confirmed" >/dev/null 2>&1 || rc=$?
check "15: a LIVE-PROOF bullet with a trailing note appends rc 0" "$rc" 0
check "15: the LIVE-PROOF line is on its own ticket without the note" "$(cat "$tmp/comments.$K2" 2>/dev/null)" "PROOF o3 FAIL 2026-11-23 specs/audits/slice-a.md"
rm -f "$tmp/calls.log"; before15="$(cat "$d15")"
rc=0; bash "$SCRIPT" "$d15" "PROOF slice A passed, link confirmed" >/dev/null 2>&1 || rc=$?
check "15: a PROOF bullet with no key and row id is refused rc 8" "$rc" 8
check "15: a refused PROOF bullet leaves the doc unchanged" "$(cat "$d15")" "$before15"
check "15: a refused PROOF bullet calls nothing" "$(cat "$tmp/calls.log" 2>/dev/null)" ""
rc=0; STUB_FAIL=1 bash "$SCRIPT" "$d15" "PROOF ACME-1 o88 PASS 2026-11-23 doc:729" >/dev/null 2>&1 || rc=$?
check "15: a ticket that refuses the comment fails rc 9" "$rc" 9
check "15: a failed mirror leaves the doc unchanged" "$(cat "$d15")" "$before15"
rm -f "$tmp/calls.log"
rc=0; bash "$SCRIPT" "$d15" "PROOF VERDICT CLOSE evidence=specs/audits/x.md" >/dev/null 2>&1 || rc=$?
check "15: a PROOF VERDICT bullet is not a result line and appends" "$rc" 0
rc=0; bash "$SCRIPT" "$d15" "MERGED PROOF in a free text" >/dev/null 2>&1 || rc=$?
check "15: a bullet that does not lead with PROOF is not mirrored" "$(cat "$tmp/calls.log" 2>/dev/null)" ""
unset OWE_JIRA_CLI STUB_DIR

JIRA16="$tmp/jira16"
cat > "$JIRA16" <<'STUB'
#!/bin/sh
echo "$*" >> "$STUB_DIR/calls.log"
echo "JIRA_PROJECT_KEY=${JIRA_PROJECT_KEY:-}" >> "$STUB_DIR/calls.log"
a=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
b=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
case "$STUB_SIGN" in
    ok) echo "SIGN-CHECK OK spec-sha=$a plan-sha=$b" ;;
    refuse) echo "SIGN-CHECK REFUSED: x"; exit 1 ;;
    stale) echo "error: unknown command 'sign-check'" >&2; exit 1 ;;
esac
STUB
chmod +x "$JIRA16"
export OWE_JIRA_CLI="$JIRA16" STUB_DIR="$tmp"
sha_a="$(printf 'a%.0s' {1..64})"; sha_b="$(printf 'b%.0s' {1..64})"; sha_c="$(printf 'c%.0s' {1..64})"
d16="$tmp/$KP-9-N16-fixture-2026-11-27.md"
printf '# worker\n\nYour RETASK token is X-16.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$d16"
cp "$d16" "$tmp/d16.before"
files16="spec=/s/spec.md plan=/s/plan.md spec-return=/s/r1.md plan-return=/s/r2.md keys=$K1"
ready16="LIVE — READY-TO-SIGN $files16 spec-sha=$sha_a plan-sha=$sha_b"
run16() { rm -f "$tmp/calls.log"; rc=0; err="$(STUB_SIGN="$1" WORKER_SESSION_JIRA_STATUS=0 bash "$SCRIPT" "$2" "$3" 2>&1 >/dev/null)" || rc=$?; }
calls16() { cat "$tmp/calls.log" 2>/dev/null; }
refused16() {
    check "16: $1: exit $2" "$rc" "$2"
    cmp -s "$d16" "$tmp/d16.before" && echo "ok - 16: $1: doc unchanged" || { echo "FAIL - 16: $1: doc unchanged"; fails=$((fails+1)); cp "$tmp/d16.before" "$d16"; }
}
run16 refuse "$d16" "$ready16"
refused16 "refused bytes" 10
contains "16: the refusal prints sign-check's own line" "$err" "SIGN-CHECK REFUSED: x"
run16 ok "$d16" "LIVE — READY-TO-SIGN $files16 spec-sha=$sha_c plan-sha=$sha_b"
refused16 "another spec-sha" 10
run16 ok "$d16" "LIVE — READY-TO-SIGN $files16 spec-sha=$sha_a plan-sha=$sha_c"
refused16 "another plan-sha" 10
run16 ok "$d16" "LIVE — READY-TO-SIGN spec=/s/spec.md plan=/s/plan.md spec-return=/s/r1.md keys=$K1 spec-sha=$sha_a plan-sha=$sha_b"
refused16 "no plan-return" 10
contains "16: the missing field is named" "$err" "plan-return"
check "16: a missing field calls nothing" "$(calls16)" ""
run16 ok "$d16" "LIVE — READY-TO-SIGN spec=s/spec.md plan=/s/plan.md spec-return=/s/r1.md plan-return=/s/r2.md keys=$K1 spec-sha=$sha_a plan-sha=$sha_b"
refused16 "a relative spec path" 10
check "16: a relative spec path calls nothing" "$(calls16)" ""
run16 ok "$d16" "$ready16 route=foo"
refused16 "another route" 10
check "16: another route calls nothing" "$(calls16)" ""
for again in spec=/s/other.md plan-return=/s/other.md "keys=$K2" "spec-sha=$sha_c" route=spec; do
    run16 ok "$d16" "$ready16 route=spec-review $again"
    refused16 "a second ${again%%=*}= field" 10
    check "16: a second ${again%%=*}= field calls nothing" "$(calls16)" ""
done
run16 stale "$d16" "$ready16"
refused16 "a build with no sign-check" 11
contains "16: it says sign-check is unavailable" "$err" "sign-check unavailable"

run16 ok "$d16" "$ready16"
check "16: accepted bytes with matching shas append rc 0" "$rc" 0
check "16: the checked bullet is in the doc" "$(tail -n 1 "$d16" | sed 's/^- [0-9:]* //')" "$ready16"
contains "16: the CLI saw the bullet's files" "$(calls16)" "release sign-check --keys $K1 --spec /s/spec.md --plan /s/plan.md --verdict /s/r1.md --verdict /s/r2.md"
contains "16: the CLI ran under the first key's project" "$(calls16)" "JIRA_PROJECT_KEY=ACME"
run16 ok "$d16" "RESOLVED — $ready16 route=spec-review"
check "16: a spec-review bullet appends rc 0" "$rc" 0
contains "16: the route reaches the CLI" "$(calls16)" "--route spec-review"
run16 refuse "$d16" "LIVE ready to sign soon"
check "16: a bullet without the token appends rc 0" "$rc" 0
check "16: a bullet without the token calls nothing" "$(calls16)" ""
d16chief="$tmp/$KP-9-N16-fixture-2026-11-27-chief.md"
cp "$d16" "$d16chief"
run16 refuse "$d16chief" "$ready16"
check "16: a chief doc takes the token unchecked, rc 0" "$rc" 0
check "16: a chief doc calls nothing" "$(calls16)" ""

left_out=""
jira_src="$(cd "$HERE/../../jira" && pwd)"
sha16() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
if command -v bun >/dev/null 2>&1 && [ -n "$(command -v sha256sum shasum)" ] && [ -d "$jira_src/node_modules/commander" ]; then
    printf '#!/bin/sh\nexec bun "%s/src/index.ts" "$@"\n' "$jira_src" > "$tmp/jira-real"
    chmod +x "$tmp/jira-real"
    export OWE_JIRA_CLI="$tmp/jira-real"
    fx="$tmp/fx16/specs/designs"; mkdir -p "$fx"
    spec16="$fx/$K1-fixture.md"; plan16="$fx/$K1-fixture-plan.md"
    printf '{"median_seq":1,"sigma":0.5,"dod":{"passed":true}}\n' > "$fx/est.json"
    printf -- '---\nplan: %s\n---\n# fixture\n\nKey: %s\n\nEstimate record: est.json\n\n## Alternatives considered\n\n- none other.\n\n## Invariants\n\nnone\n\n## Definition of done\n\n1. it works.\n' "$plan16" "$K1" > "$spec16"
    printf '# plan\n' > "$plan16"
    printf 'SPEC CLEAN\n' > "$spec16.critic-spec-r1.md"
    printf 'PLAN CLEAN\n' > "$spec16.critic-plan-r1.md"
    seed_rc=0; seed_out="$(bun "$HERE/../../telegram/chief-route.ts" round-seed --all "$tmp/fx16/specs" 2>&1)" || seed_rc=$?
    [ "$seed_rc" -eq 0 ] || printf '%s\n' "$seed_out"
    check "16: the made-up spec's rounds are in its specs folder's ledger" "$seed_rc" 0
    spec_sha="$(sha16 "$spec16")"; plan_sha="$(sha16 "$plan16")"
    real16="LIVE — READY-TO-SIGN spec=$spec16 plan=$plan16 spec-return=$spec16.critic-spec-r1.md plan-return=$spec16.critic-plan-r1.md keys=$K1 spec-sha=$spec_sha plan-sha=$plan_sha"
    cp "$d16" "$tmp/d16.before"
    run16 unused "$d16" "$real16"
    check "16: the real verb's OK line is read: rc 0" "$rc" 0
    check "16: the bullet quoting the real shas is written" "$(tail -n 1 "$d16" | sed 's/^- [0-9:]* //')" "$real16"
    [ "$rc" -eq 0 ] || printf '%s\n' "$err"
    grep -v '^Estimate record:' "$spec16" > "$fx/spec.tmp" && mv "$fx/spec.tmp" "$spec16"
    cp "$d16" "$tmp/d16.before"
    run16 unused "$d16" "$real16"
    refused16 "the real verb on a spec with no estimate record" 10
    contains "16: the real refusal is printed" "$err" "SIGN-CHECK REFUSED: "
    contains "16: the real refusal names the spec gate" "$err" "minerva-spec-gate"
else
    left_out=" (7 real-verb rows of check 16 did not run)"
    echo "SKIP: 16: 7 real-verb rows (no bun, sha tool or scripts/jira/node_modules)"
fi
unset OWE_JIRA_CLI STUB_DIR

G="$tmp/gate"; mkdir -p "$G/handovers"
GSHA="$(printf 'a%.0s' $(seq 1 40))"; GHEAD="$(printf 'b%.0s' $(seq 1 40))"
cat > "$G/gh" <<'STUB'
#!/bin/sh
echo "$*" >> "$GATE_LOG"
pr="$3"
case "$*" in
    *"--json body"*) cat "$GATE_DIR/body-$pr" 2>/dev/null; exit 0 ;;
esac
case "$(cat "$GATE_DIR/mode-$pr" 2>/dev/null)" in
    merged) printf '{"state":"MERGED","mergeCommit":{"oid":"%s"},"mergedAt":"2026-12-01T10:00:00Z","headRefOid":"%s"}\n' "$GATE_SHA" "$GATE_HEAD" ;;
    open) printf '{"state":"OPEN","mergeCommit":null,"mergedAt":null,"headRefOid":"%s"}\n' "$GATE_HEAD" ;;
    hang) sleep 60 ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$G/gh"
cat > "$G/jira" <<'STUB'
#!/bin/sh
case "$1" in
    comment) printf '%s\n' "$3" >> "$GATE_DIR/c.$2" ;;
    comments) cat "$GATE_DIR/c.$2" 2>/dev/null; exit 0 ;;
esac
STUB
chmod +x "$G/jira"
gn=0
gate_new() {
    gn=$((gn + 1)); GD="$G/c$gn"; mkdir -p "$GD/handovers/u/b" "$GD/state" "$GD/repo"
    git -C "$GD/repo" init -q -b main; git -C "$GD/repo" remote add origin https://github.com/owner/repo.git
    GB="$GD/handovers/u/b"; GDOC="$GB/ACME-9101-N19101-gate-2026-12-01.md"
    printf -- '---\nresume_cwd: %s\n---\n# gate\n> RETASK token HC-x\n## Results (newest at the bottom)\n- 10:00 LIVE start\n- 10:10 READY 9001 %s GREEN\n' "$GD/repo" "$GHEAD" > "$GDOC"
    echo merged > "$GD/mode-9001"
}
gate_row() {
    local n=0 extra="${1:-}"
    [ -n "$extra" ] || extra='{}'
    [ ! -f "$GB/owed.jsonl" ] || n=$(grep -c '"op":"add"' "$GB/owed.jsonl")
    jq -nc --arg id "o$((n + 1))" --argjson extra "$extra" '{op:"add",id:$id,ts:"2026-12-01T12:00:00Z",epoch:1796126400,chief:"c",kind:"step",key:"ACME-9101",text:"run the live proof",actor:"proof",due:"2026-12-05",action:"next-step",source_pr:9001} + $extra' >> "$GB/owed.jsonl"
}
gate_run() {
    local doc="${2:-$GDOC}"
    rc=0
    gout="$(GATE_DIR="$GD" GATE_LOG="$GD/gh.log" GATE_SHA="$GSHA" GATE_HEAD="$GHEAD" CLOSE_FACTS_GH="$G/gh" PROOF_WAKE_GH="$G/gh" \
        HANDOVER_DIR="$GD/handovers" TICKET_STATUS_STATE_DIR="$GD/state" OWE_JIRA_CLI="$G/jira" OWE_NOW_EPOCH=1796126400 PROOF_WAKE_NOW=1796126400 \
        WORKER_SESSION_JIRA_STATUS=0 PROOF_WAKE_GH_TIMEOUT=2 CLOSE_FACTS_GH_TIMEOUT=2 HANDOVER_REGISTRY="$GD/none.json" bash "$SCRIPT" "$doc" "$1" 2>&1)" || rc=$?
}
gate_close_pass() {
    GATE_DIR="$GD" OWE_JIRA_CLI="$G/jira" OWE_NOW_EPOCH=1796126400 bash "$HERE/owe.sh" close --bucket "$GB" --id "$1" --key ACME-9101 --proof-result PASS --proof-artifact doc:1 >/dev/null 2>&1
}
gate_wrote() { grep -c "WRAPPED merged" "$GDOC"; }

gate_new; gate_row
gate_run "WRAPPED merged"
check "11532-wrap-owed-proof: an unrun owned proof row refuses the WRAPPED append (exit 12)" "$rc" 12
contains "11532-wrap-owed-proof: the refusal names the row" "$gout" "BLOCKING o1 ACME-9101"
check "11532-wrap-owed-proof: no bullet is written" "$(gate_wrote)" 0
gate_close_pass o1
gate_run "WRAPPED merged"
check "11532-wrap-owed-proof: after owe.sh close --proof-result PASS the append exits 0" "$rc" 0
check "11532-wrap-owed-proof: and the bullet is written" "$(gate_wrote)" 1

gate_new; gate_row '{"due":"2026-12-05"}'
GATE_DIR="$GD" OWE_JIRA_CLI="$G/jira" OWE_NOW_EPOCH=1796126400 bash "$HERE/owe.sh" rewake --bucket "$GB" --id o1 --wake date:2026-12-05 --reason "waits on the nightly" --since-sha "$GSHA" --since-ts 2026-12-01T10:00:00Z >/dev/null 2>&1
gate_run "WRAPPED merged"
check "11532-wrap-woken-date-ok: a row with a date wake and a reason passes" "$rc" 0

gate_new; gate_row "{\"proof_wake\":{\"kind\":\"merges\",\"arg\":\"20\",\"reason\":\"r\",\"attempt\":1,\"origin_ts\":\"2026-12-01T12:00:00Z\",\"expires\":\"2026-12-14\",\"since\":{\"sha\":\"$GSHA\",\"ts\":\"2026-12-01T10:00:00Z\"}}}"
gate_run "WRAPPED merged"
check "11532-wrap-merges-woken-ok: a merges wake with a reason now passes the wrap" "$rc" 0

gate_new; gate_row
GATE_DIR="$GD" bash "$HERE/owe.sh" rewake --bucket "$GB" --id o1 --wake now --reason "run it" >/dev/null 2>&1
check "11532-wrap-now-blocks: the now rewake itself succeeded" "$?" "0"
check "11532-wrap-now-blocks: its successor carries a now wake" "$(jq -rs '[.[] | select(.op == "add" and .rewake_of == "o1")] | .[0].proof_wake.kind' "$GB/owed.jsonl")" "now"
gate_run "WRAPPED merged"
check "11532-wrap-now-blocks: a now wake blocks" "$rc" 12

gate_new; gate_row "{\"proof_wake\":{\"kind\":\"date\",\"arg\":\"2026-11-20\",\"reason\":\"r\",\"attempt\":1,\"origin_ts\":\"2026-11-11T00:00:00Z\",\"expires\":\"2026-11-25\",\"since\":{\"sha\":\"$GSHA\",\"ts\":\"2026-11-11T00:00:00Z\"}}}"
gate_run "WRAPPED merged"
check "11532-wrap-expired-blocks: an expired wake blocks" "$rc" 12

gate_new; gate_row '{"source_pr":9500,"text":"an older merge owes this"}'
gate_run "WRAPPED merged"
check "11532-wrap-also-open: another merge's open proof row never blocks" "$rc" 0
contains "11532-wrap-also-open: and prints as ALSO-OPEN" "$gout" "ALSO-OPEN o1"

gate_new; gate_row '{"text":"run it on a fresh test VM"}'
gate_run "WRAPPED merged"
check "11532-wrap-staged-vm: a row naming a test VM is staged and passes" "$rc" 0
gate_new; gate_row '{"text":"there is no VM for this"}'
gate_run "WRAPPED merged"
check "11532-wrap-staged-vm: no VM is no stage and blocks" "$rc" 12

gate_new; gate_row; gate_close_pass o1
gate_run "WRAPPED merged; owed → proof by 2026-12-05"
check "11532-wrap-prose-owed: an owed phrase naming no owned row id exits 12" "$rc" 12
contains "11532-wrap-prose-owed: the remedy says to write a ledger row" "$gout" "write the owed proof as a ledger row"
gate_run "WRAPPED merged; owed → proof o999"
check "11532-wrap-prose-owed: an unrelated o<n> exits 12" "$rc" 12
gate_run "WRAPPED merged; o148 met earlier"
check "11532-benign-oid-mention-not-judged: a bare o<n> mention is not judged" "$rc" 0

gate_new; gate_row
gate_run "WRAPPED merged"
check "11532-stale-local-ref: the local origin/main never fetched the merge, gh says MERGED: still gated" "$rc" 12

gate_new; gate_row; echo open > "$GD/mode-9001"
gate_run "WRAPPED merged"
check "11532-not-merged-not-gated: an open PR is not gated" "$rc" 0

gate_new; gate_row; echo fail > "$GD/mode-9001"
gate_run "WRAPPED merged"
check "11532-gh-unreadable-exit-13: gh failing is exit 13" "$rc" 13
check "11532-gh-unreadable-exit-13: nothing is written" "$(gate_wrote)" 0
contains "11532-gh-unreadable-exit-13: the message says to send BLOCKED" "$gout" "send BLOCKED to your chief"
gate_new; gate_row; echo hang > "$GD/mode-9001"
t0=$(date +%s); gate_run "WRAPPED merged"; t1=$(date +%s)
check "11532-gh-hang-exit-13: a hung gh is exit 13" "$rc" 13
[ $((t1 - t0)) -lt 30 ] && echo "ok - 11532-gh-hang-exit-13: and is cut off" || { echo "FAIL - 11532-gh-hang-exit-13: took $((t1 - t0))s"; fails=$((fails+1)); }

gate_new; gate_row
CHIEFDOC="$GB/HIMMEL-nextleg-2026-12-01HC-recovery-chief.md"; cp "$GDOC" "$CHIEFDOC"
gate_run "WRAPPED merged" "$CHIEFDOC"
check "11532-chief-doc-not-gated: a chief doc is never gated" "$rc" 0

gate_new; gate_row
gate_run "HALTED merged"
check "11532-halted-not-gated: a HALTED bullet is never gated" "$rc" 0
gate_run "BLOCKED merged"
check "11532-halted-not-gated: nor a BLOCKED one" "$rc" 0

gate_new; gate_row
AD="$GD/adopter"; mkdir -p "$AD"; git -C "$AD" init -q -b main; git -C "$AD" remote add origin https://github.com/acme/adopter.git
git -C "$AD" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
git -C "$AD" worktree add -q "$AD/.claude/worktrees/wt" -b wt >/dev/null 2>&1
sed "s#resume_cwd: .*#resume_cwd: $AD/.claude/worktrees/wt#" "$GDOC" > "$GDOC.tmp" && mv "$GDOC.tmp" "$GDOC"
gate_run "WRAPPED merged"
check "11532-adopter-repo: a non-himmel worktree resolves its own repo and is gated" "$rc" 12
contains "11532-adopter-repo: gh is asked about the adopter's repo" "$(cat "$GD/gh.log")" "--repo acme/adopter"

gate_new; gate_row
RES="$GB/ACME-9101-N19101-gate-2026-12-01-RESUME.md"; cp "$GDOC" "$RES"
gate_run "WRAPPED merged" "$RES"
check "11532-resume-doc-gated: a RESUME doc is gated" "$rc" 12
LEG="$GB/ACME-9101-leg7-2026-12-01.md"; cp "$GDOC" "$LEG"
gate_run "WRAPPED merged" "$LEG"
check "11532-legacy-leg-doc-gated: a legacy -leg<k>- doc is gated" "$rc" 12

gate_new; gate_row
T3="$GD/t3repo"; mkdir -p "$T3"; git -C "$T3" init -q -b main; git -C "$T3" remote add origin https://github.com/owner/repo.git
git -C "$T3" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
git -C "$T3" worktree add -q "$T3/.t3/worktrees/w" -b w >/dev/null 2>&1
sed "/^resume_cwd:/d" "$GDOC" > "$GDOC.tmp" && printf -- '- 10:11 LIVE in %s/.t3/worktrees/w\n' "$T3" >> "$GDOC.tmp" && mv "$GDOC.tmp" "$GDOC"
gate_run "WRAPPED merged"
check "11532-t3-worktree-doc-gated: a doc that names only a T3 worktree is gated" "$rc" 12

gate_new; gate_row
grep -v "READY" "$GDOC" > "$GDOC.tmp" && mv "$GDOC.tmp" "$GDOC"
sed -i.bak "/^resume_cwd:/d" "$GDOC"; rm -f "$GDOC.bak"
gate_run "WRAPPED merged"
check "11532-no-pr-no-worktree-not-gated: no READY bullet and no worktree is not gated" "$rc" 0

gate_new; gate_row
sed "/^resume_cwd:/d" "$GDOC" > "$GDOC.tmp" && mv "$GDOC.tmp" "$GDOC"
gate_run "WRAPPED merged"
check "11532-doc-repo-empty-exit-13: a READY bullet whose repo cannot be found is exit 13" "$rc" 13

gate_new
printf '#!/bin/sh\nexit 7\n' > "$GD/py"; chmod +x "$GD/py"; gate_row
rc=0; gout="$(GATE_DIR="$GD" GATE_LOG="$GD/gh.log" GATE_SHA="$GSHA" GATE_HEAD="$GHEAD" CLOSE_FACTS_GH="$G/gh" HANDOVER_DIR="$GD/handovers" TICKET_STATUS_STATE_DIR="$GD/state" WORKER_SESSION_JIRA_STATUS=0 PROOF_WAKE_PYTHON="$GD/py" bash "$SCRIPT" "$GDOC" "WRAPPED merged" 2>&1)" || rc=$?
check "11532-check-crash-exit-13: a check that crashes is exit 13, never a write" "$rc|$(gate_wrote)" "13|0"

gate_new; printf 'not json\n' > "$GB/owed.jsonl"
gate_run "WRAPPED merged"
check "11532-check-unreadable-ledger-exit-13: an unreadable ledger is exit 13" "$rc" 13

gate_new
printf '%s\n' '{"schema":1,"kind":"owed","ts":"2026-12-01T10:00:00Z","key":"ACME-9101","pr":9001,"repo":"owner/repo","who":"proof","due":"2026-12-05","ask":"the live proof","text":"the live proof: owed → proof by 2026-12-05","identity":"'"$(printf 'e%.0s' $(seq 1 64))"'","metadata":{"actor":"proof","due":"2026-12-05","wake":"complete the accepted PR #9001 remainder","action":"next-step","capability":"read-only proof worker"}}' > "$GD/state/owe-spool.jsonl"
gate_run "WRAPPED merged"
check "11532-wrap-spool-only-row: a row only in the spool is pulled and blocks" "$rc" 12
contains "11532-wrap-spool-only-row: it is in the ledger now, owned by the PR" "$(jq -r '.source_pr' "$GB/owed.jsonl")" 9001

gate_new; gate_row
rc=0; gout="$(GATE_DIR="$GD" GATE_LOG="$GD/gh.log" GATE_SHA="$GSHA" GATE_HEAD="$GHEAD" CLOSE_FACTS_GH="$G/gh" PROOF_WAKE_GH="$G/gh" HANDOVER_DIR="$GD/absent" TICKET_STATUS_STATE_DIR="$GD/state" WORKER_SESSION_JIRA_STATUS=0 bash "$SCRIPT" "$GDOC" "WRAPPED merged" 2>&1)" || rc=$?
check "11532-pull-missing-input-exit-13: a handover root that does not resolve is exit 13" "$rc|$(gate_wrote)" "13|0"

gate_new
printf '## Ticket coverage\n- run the live proof: owed → proof by 2026-12-05\n' > "$GD/body-9001"
gate_run "WRAPPED merged"
check "11532-body-line-without-row-blocks: an owed proof line of the body with no row exits 12 (after the gate rebuilds it)" "$rc" 12
check "11532-body-line-rebuilt-unblocks: the gate rebuilt the row from the body" "$(jq -r '.source_pr' "$GB/owed.jsonl")" 9001
gate_close_pass o1
gate_run "WRAPPED merged"
check "11532-body-line-rebuilt-unblocks: once the rebuilt row has run the wrap passes" "$rc" 0
gate_new
printf '## Ticket coverage\n- the code: done\n- run the live proof: owed → proof by 2026-12-05\n' > "$GD/body-9001"
gate_run "WRAPPED merged"
check "11532-completing-merge-checked: a completing merge's owed proof line is checked too" "$rc" 12

gate_new; gate_row
printf -- '- 10:12 READY 9002 %s GREEN\n' "$GHEAD" >> "$GDOC"; echo merged > "$GD/mode-9002"
gate_row '{"source_pr":9002,"text":"second merge proof"}'; gate_close_pass o1
gate_run "WRAPPED merged"
check "11532-two-merged-prs-both-checked: an unrun row of the second merged PR blocks" "$rc" 12
contains "11532-two-merged-prs-both-checked: and names it" "$gout" "BLOCKING o2"

gate_new; gate_row
K="$GD/kit"; mkdir -p "$K/handover/chief-kit" "$K/lib"
cp "$SCRIPT" "$HERE/close-facts.sh" "$K/handover/chief-kit/"
cp "$HERE/../../lib/git-clean.sh" "$HERE/../../lib/worker-identity.sh" "$K/lib/"
printf 'worker_identity() { return 139; }\n' >> "$K/lib/worker-identity.sh"
real_script="$SCRIPT"; SCRIPT="$K/handover/chief-kit/append-results.sh"
gate_run "WRAPPED merged"
SCRIPT="$real_script"
check "14377-label-exit-13: a worker label that cannot be read is exit 13" "$rc|$(gate_wrote)" "13|0"
contains "14377-label-exit-13: and says why" "$gout" "cannot derive the worker label"

if [ "$fails" -eq 0 ]; then echo "ALL PASS$left_out"; exit 0; fi
echo "$fails FAILED$left_out"; exit 1
