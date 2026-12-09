#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2034,SC2153,SC2154  # A && B || C is intentional in check()/contains(); GO_TMP, fails, check, ROOT* ... come from testlib-go.sh
# scripts/handover/chief-kit/test-go-deliver.sh - go.sh GO delivery (GD1-GD19), cwd independence (S32) and the go-gate load check (S9).
# Promise: go.sh writes its GO from any cwd, hands the GO to the PR's worker (SENT / NOT-SENT) and refuses to run on an unloadable go-gate.sh.
# Platform guard: POSIX bash 3.2+.
KP=HIMMEL
set -uo pipefail

# shellcheck source=scripts/handover/chief-kit/testlib-go.sh
# shellcheck disable=SC1091
. "$(dirname "$0")/testlib-go.sh"

mkdir -p "$NOWHERE32" || { echo "FAIL: nowhere32 setup" >&2; exit 1; }
git init -q "$DECOY32" && git -C "$DECOY32" remote add origin https://github.com/other/luna.git \
  || { echo "FAIL: decoy32 setup" >&2; exit 1; }
for cwd32 in "$NOWHERE32" "$DECOY32" "$READY_REPO"; do
  rm -rf "$ROOT32"; mkdir -p "$ROOT32" || { echo "FAIL: root32 setup" >&2; exit 1; }
  rc=0; out=$(cd "$cwd32" && HANDOVER_DIR="$ROOT32" CHIEF_SESSION_NAME=chief-x bash "$SCRIPT" --contract yes 77 "$SHA" 2>&1) || rc=$?
  check "cwd ${cwd32##*/}: go.sh exits 0, as from the checkout" "$rc" "0"
  check "cwd ${cwd32##*/}: the GO is written" "$(test -f "$ROOT32/.locks/go/77.$SHA" && echo yes)" "yes"
done

unset CENSUS33_SLEEP CENSUS33_RC CENSUS33 BUS33_MODE BUS33_TOK BUS_NAME33 SCRIPT33
TOK33=CJ-N1-b07851f7; BTOK33=CJ-N1-aaaa1111; H833="${SHA:0:8}"
STEM33=$KP-1-N1-go-s1-2026-11-26; STEM33B=$KP-1-N1b-go-s1-2026-11-26; STEM33N2=$KP-2-N2-go-s1-2026-11-26
ANCHOR33="$(cd "$HERE/../../.." && pwd)"
mkdir -p "$D33/bin" "$D33/fx"
W33="$D33/fx/$STEM33.md"; W33N2="$D33/fx/$STEM33N2.md"; C33="$D33/fx/chief-33.md"
GDIR33="$D33/root"; GO33="$GDIR33/.locks/go/42.$SHA"
BUSLOG33="$D33/bus.log"; BODY33="$D33/bus.body"; export BUSLOG33 BODY33
CENSUS33_DEF=$(printf '4242\t%s' "$STEM33")
cat > "$D33/bin/bus" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = register ]; then
    printf 'register %s\n' "$*" >> "$BUSLOG33"
    [ "${BUS33_REG:-ok}" = ok ] || { echo "bus: name already registered: $2" >&2; exit 1; }
    : > "$BUSLOG33.reg"; exit 0
fi
[ "$1" = send ] || exit 64
printf 'send %s\n' "$2" >> "$BUSLOG33"
case "${BUS33_MODE:-ok}" in
    noedge|noedgefail) [ -e "$BUSLOG33.reg" ] || { echo "bus: no edge to $2; your edges: (none)" >&2; exit 1; } ;;
esac
cp "$3" "$BODY33"
case "${BUS33_MODE:-ok}" in
    noedgefail) echo "bus: rejected after register" >&2; exit 1 ;;
    ok|noedge) echo "sent #7 to $2" ;;
    fail) printf 'bus: rejected token %s: %s\n' "$BUS33_TOK" "$(tr '\n' ' ' < "$3")" >&2; exit 1 ;;
    straddle) printf '%0145d%s tail\n' 0 "$BUS33_TOK" >&2; exit 1 ;;
    noref) printf 'bus: rejected token %s\n' "$BUS33_TOK"; exit 0 ;;
    sleep) exec sleep 60 ;;
esac
STUB
# shellcheck disable=SC2016  # the stub expands CENSUS33 when it runs
printf '#!/usr/bin/env bash\n[ -z "${CENSUS33_SLEEP:-}" ] || exec sleep "$CENSUS33_SLEEP"\nprintf "%%s\\n" "${CENSUS33:-}"\nexit "${CENSUS33_RC:-0}"\n' > "$D33/bin/census"
chmod +x "$D33/bin/bus" "$D33/bin/census"
w33() {
  { printf '# %s\n\n' "$2"
    # shellcheck disable=SC2016  # the backticks are the RETASK line's literal markers
    [ "$3" = - ] || printf '> **RETASK:** your nonce is `%s`.\n' "$3"
    [ "${5:-0}" = 0 ] || printf '> **Merge:** chief\n'
    printf '\n## Results\n\n%s\n' "$4"; } > "$1"
}
c33() { printf '# chief\n\n## Live state\n\n%s\n\n## Results\n' "$2" > "$1"; }
m33() { printf '{"workers":[%s]}\n' "$2" > "${1%.md}.fleet.json"; }
row33() { printf '{"label":"%s","doc":"%s"%s}' "$1" "$2" "${3:+,\"lane\":\"$3\"}"; }
fx33() {
  rm -rf "$GDIR33" "$BUSLOG33" "$BODY33" "${C33%.md}.fleet.json"; mkdir -p "$GDIR33"
  w33 "$W33" N1 "$BTOK33" "- 10:00 READY 42 $SHA GREEN"
  c33 "$C33" "workers: \`N1:$TOK33:lock-n1:4242\`"
  m33 "$C33" "$(row33 N1 "$W33" native)"
}
go33() {
  rc33=0
  out33=$(env -u HIMMEL_BUS_NAME HANDOVER_DIR="$GDIR33" GO_DELIVER_BUS="$D33/bin/bus" GO_DELIVER_CENSUS="$D33/bin/census" \
    CENSUS33="${CENSUS33-$CENSUS33_DEF}" ${BUS_NAME33:+HIMMEL_BUS_NAME="$BUS_NAME33"} \
    bash "${SCRIPT33:-$SCRIPT}" "$@" 2>"$D33/err") || rc33=$?
  err33=$(cat "$D33/err")
}
nrec33() { if [ -f "$BUSLOG33" ]; then wc -l < "$BUSLOG33" | tr -d ' '; else echo 0; fi; }
tokleak33() {
  { printf '%s\n' "$out33" | grep -v '^SENDMESSAGE to='; printf '%s\n' "$err33"; fxread33 "$GO33"
    find "$GDIR33" -path '*/verdicts/*' -type f -exec cat {} + 2>/dev/null; } | grep -cE "$TOK33|$BTOK33" || true
}
fxread33() { case "$1" in "$D33"/*) cat "$1" 2>/dev/null ;; esac; }
line33() { printf '%s\n' "$out33" | sed -n "${1}p"; }
msg33() {
  # shellcheck disable=SC2016  # the backticks are the message's literal markers
  printf 'GO 42 %s - merge with: bash %q%s --go %q\nYour token `%s`.' "$SHA" "$ANCHOR33/scripts/handover/merge-on-green.sh" "$2" "$GO33" "$1"
}

fx33; go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD1: exit 0" "$rc33" "0"
check "GD1: one bus record, to N1's session" "$(cat "$BUSLOG33" 2>/dev/null)" "send $STEM33"
check "GD1: the body names the merge and quotes the Live state token" "$(fxread33 "$BODY33")" "$(msg33 "$TOK33" " --jira-transition")"
check "GD1: stdout is SENT, then the GO path" "$out33" "SENT 42 $H833 to N1 bus=#7"$'\n'"$GO33"
check "GD1: no token in stdout, stderr, the GO file or the record" "$(tokleak33)" "0"
fx33; READY_STUB_HEAD=0000000000000000000000000000000000000000 go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD1c: ready-check refuses -> exit 4, no bus record" "$rc33|$(nrec33)" "4|0"

fx33; w33 "$W33" N1 "$BTOK33" "- 10:00 READY 43 $SHA GREEN"; go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD2: no manifest worker names PR 42 -> NOT-SENT" "$(line33 1)" "NOT-SENT 42 $H833 reason=no-manifest-worker"
check "GD2: exit 0, the GO file exists, no record" "$rc33|$(test -f "$GO33" && echo yes)|$(nrec33)" "0|yes|0"
check "GD2c: the last stdout line is the GO path" "${out33##*$'\n'}" "$GO33"

fx33; c33 "$C33" "workers: \`N1:NONCE-UNKNOWN:lock-n1:4242\`"; go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD3: a NONCE-UNKNOWN span -> the body quotes the brief's token" "$(fxread33 "$BODY33")" "$(msg33 "$BTOK33" " --jira-transition")"
fx33; c33 "$C33" "workers: \`N1:NONCE-UNKNOWN:lock-n1:4242\`"; w33 "$W33" N1 - "- 10:00 READY 42 $SHA GREEN"
go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD3c: no usable token -> NOT-SENT no-token, no record" "$(line33 1)|$(nrec33)" "NOT-SENT 42 $H833 reason=no-token N1|0"
check "GD3c: no line carries NONCE-UNKNOWN" "$(printf '%s\n%s\n' "$out33" "$err33" | grep -c NONCE-UNKNOWN)" "0"

fx33; BUS33_MODE=fail BUS33_TOK="$TOK33" go33 --doc "$C33" --contract yes 42 "$SHA"
case "$(line33 1)" in
  "NOT-SENT 42 $H833 reason=bus-failed bus send exit 1: bus: rejected token <token>: GO 42 "*) echo "ok - GD4: bus-failed names the redacted error" ;;
  *) echo "FAIL - GD4: bus-failed line: [$(line33 1)]"; fails=$((fails+1)) ;;
esac
check "GD4: then the SENDMESSAGE line to N1's session" "$(line33 2)" "SENDMESSAGE to=$STEM33 :: $(msg33 "$TOK33" " --jira-transition" | tr '\n' ' ')"
check "GD4: the GO path last, exit 0" "${out33##*$'\n'}|$rc33" "$GO33|0"
check "GD4: no token outside the SENDMESSAGE line" "$(tokleak33)" "0"
fx33; BUS33_MODE=straddle BUS33_TOK="$TOK33" go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD4d: a token across character 150 is redacted before the cut" "$(line33 1 | grep -c 'CJ-N1')|$(line33 1 | grep -c 'reason=bus-failed bus send exit 1: 0000')" "0|1"
fx33; BUS33_MODE=noref BUS33_TOK="$TOK33" go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD4e: exit 0 with no record number -> bus-failed, redacted" "$(line33 1)" "NOT-SENT 42 $H833 reason=bus-failed bus send printed no record number: bus: rejected token <token>"
check "GD4e: no token outside the SENDMESSAGE line" "$(tokleak33)" "0"
fx33; mkdir -p "$GDIR33/$VSCOPE"; cp "$C33" "$GDIR33/$VSCOPE/chief-33.md"; cp "${C33%.md}.fleet.json" "$GDIR33/$VSCOPE/chief-33.fleet.json"
BUS_NAME33=chief-33 go33 --fix-main-red 9 42 "$SHA"
check "GD4c: a FIX-GO with a resolvable chief doc: exit 0, the fix-GO file is written" "$rc33|$(test -f "$GDIR33/.locks/go/fix-main-red.42.$SHA.9" && echo yes)" "0|yes"
check "GD4c: no bus record and no SENT or NOT-SENT line" "$(nrec33)|$(grep -cE '^(SENT|NOT-SENT) ' <<< "$out33")" "0|0"
if command -v timeout >/dev/null 2>&1; then
  fx33; t33=$SECONDS; BUS33_MODE='sleep' go33 --doc "$C33" --contract yes 42 "$SHA"; t33=$((SECONDS - t33))
  check "GD4b: a hung bus send is cut: bus-failed, exit 0, the path last" "$(line33 1 | grep -c 'reason=bus-failed bus send exit 124')|$rc33|${out33##*$'\n'}" "1|0|$GO33"
  check "GD4b: within 30 s" "$([ "$t33" -lt 30 ] && echo yes || echo "no ($t33 s)")" "yes"
else
  echo "ok - GD4b: skipped, no timeout binary"
fi

rm -f "$BUSLOG33.reg"; fx33; BUS33_MODE=noedge BUS_NAME33=chief-33 go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD4f: an inherited worker with no edge is registered under this chief, then sent: SENT, no NOT-SENT" "$(line33 1)|$(grep -c NOT-SENT <<< "$out33")" "SENT 42 $H833 to N1 bus=#7|0"
check "GD4f: send, the launch's register call (--role worker --chief <this chief>), then the send again" "$(tr '\n' '|' < "$BUSLOG33")" "send $STEM33|register register $STEM33 --role worker --chief chief-33|send $STEM33|"
rm -f "$BUSLOG33.reg"; fx33; BUS33_MODE=noedge BUS33_REG=refuse BUS_NAME33=chief-33 go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD4g: a refused register keeps the NOT-SENT no edge line and the SENDMESSAGE fallback, exit 0" "$(line33 1 | grep -c 'reason=bus-failed bus send exit 1: bus: no edge to')|$(line33 2 | grep -c '^SENDMESSAGE to=')|$rc33|$(nrec33)" "1|1|0|2"
check "GD4g: the NOT-SENT line names why the register was refused" "$(line33 1 | grep -c '; register exit 1: bus: name already registered')" "1"
rm -f "$BUSLOG33.reg"; fx33; BUS33_MODE=noedgefail BUS_NAME33=chief-33 go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD4i: a send that still fails after a good register: NOT-SENT bus-failed, the SENDMESSAGE fallback, exit 0, one register only" "$(line33 1 | grep -c 'reason=bus-failed bus send exit 1: bus: rejected after register')|$(line33 2 | grep -c '^SENDMESSAGE to=')|$rc33|$(tr '\n' '|' < "$BUSLOG33")" "1|1|0|send $STEM33|register register $STEM33 --role worker --chief chief-33|send $STEM33|"
rm -f "$BUSLOG33.reg"; fx33; BUS33_MODE=fail BUS33_TOK="$TOK33" BUS_NAME33=chief-33 go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD4h: a send refused for another reason registers nothing" "$(tr '\n' '|' < "$BUSLOG33")" "send $STEM33|"
rm -f "$BUSLOG33.reg"

fx33; mkdir -p "$GDIR33/$VSCOPE"; cp "$C33" "$GDIR33/$VSCOPE/chief-33.md"; cp "${C33%.md}.fleet.json" "$GDIR33/$VSCOPE/chief-33.fleet.json"
BUS_NAME33=chief-33 go33 --contract yes 42 "$SHA"
check "GD5: no --doc, the chief doc from HIMMEL_BUS_NAME -> SENT" "$(line33 1)" "SENT 42 $H833 to N1 bus=#7"
fx33; rc33=0; HANDOVER_DIR="$GDIR33" HIMMEL_CONSOLE_LEG=1 GO_DELIVER_BUS="$D33/bin/bus" GO_DELIVER_CENSUS="$D33/bin/census" \
  _as_claude bash "$SCRIPT" --doc "$C33" --contract yes 42 "$SHA" >/dev/null 2>&1 || rc33=$?
check "GD5c: a worker -> exit 3, no record" "$rc33|$(nrec33)" "3|0"

fx33; m33 "$C33" "$(row33 N1 "$W33" claudex)"; go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD6: a claudex worker -> NOT-SENT lane-claudex" "$(line33 1)|$(nrec33)" "NOT-SENT 42 $H833 reason=lane-claudex|0"
fx33; m33 "$C33" "$(row33 N1 "$W33")"; go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD6c: a row with no lane -> no record" "$(line33 1)|$(nrec33)" "NOT-SENT 42 $H833 reason=lane-unknown|0"

fx33; go33 --no-deliver --contract yes 42 "$SHA"
check "GD7: --no-deliver -> the path alone, exit 0, no record" "$out33|$rc33|$(nrec33)" "$GO33|0|0"
fx33; rm -f "$ROOT23/.locks/go/88.$SHA"; mkdir -p "$ROOT23/$VSCOPE"
w33 "$W33" N1 "$BTOK33" "- 10:00 READY 88 $SHA GREEN"
cp "$C33" "$ROOT23/$VSCOPE/chief-33.md"; m33 "$ROOT23/$VSCOPE/chief-33.md" "$(row33 N1 "$W33" native)"
averdict u/acme--widget W1 "repo: acme/widget"
rc33=0; out33=$(PATH="$A23_BIN:$PATH" HANDOVER_DIR="$ROOT23" HIMMEL_BUS_NAME=chief-33 GO_DELIVER_BUS="$D33/bin/bus" GO_DELIVER_CENSUS="$D33/bin/census" \
  CENSUS33="$CENSUS33_DEF" bash "$SCRIPT" --repo acme/widget --trust-reviewed W1 88 "$SHA" 2>/dev/null) || rc33=$?
check "GD7c: a fork GO with a resolvable chief doc: exit 0, the GO file is written" "$rc33|$(test -f "$ROOT23/.locks/go/88.$SHA" && echo yes)" "0|yes"
check "GD7c: no bus record and no SENT or NOT-SENT line" "$(nrec33)|$(grep -cE '^(SENT|NOT-SENT) ' <<< "$out33")" "0|0"
rm -f "$ROOT23/.locks/go/88.$SHA"

fx33; w33 "$W33" N1 "$BTOK33" "- 10:00 READY 42 $SHA GREEN" 1; go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD8: a Merge: chief brief is GOed by hand -> SENT" "$(line33 1)" "SENT 42 $H833 to N1 bus=#7"
fx33; go33 --no-deliver --repo o/r --trust-reviewed q33 42 "$SHA"
check "GD8c: --no-deliver with --repo -> exit 2" "$rc33|$(nrec33)" "2|0"

fx33; VPR=42 verdict "$GDIR33" q33 "**GO** for head \`$SHA\`."; go33 --doc "$C33" --contract yes --trust-reviewed q33 42 "$SHA"
check "GD9: a trust-reviewed GO -> SENT" "$(line33 1)" "SENT 42 $H833 to N1 bus=#7"
fx33; go33 --doc "$C33" --contract yes --trust-reviewed q33 42 "$SHA"
check "GD9c: no verdict -> exit 5, no record" "$rc33|$(nrec33)" "5|0"

fx33; go33 --contract yes 42 "$SHA"
check "GD11: no --doc and no HIMMEL_BUS_NAME -> NOT-SENT no-chief-doc" "$(line33 1)|$(nrec33)" "NOT-SENT 42 $H833 reason=no-chief-doc|0"
fx33; rm -f "${C33%.md}.fleet.json"; go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD12: no fleet manifest -> NOT-SENT no-manifest" "$(line33 1)" "NOT-SENT 42 $H833 reason=no-manifest"

fx33; w33 "$W33N2" N2 CJ-N2-cccc2222 "- 10:00 READY 42 $SHA GREEN"
c33 "$C33" "workers: \`N1:$TOK33:lock-n1:4242\` \`N2:CJ-N2-dddd3333:lock-n2:4343\`"
m33 "$C33" "$(row33 N1 "$W33" native),$(row33 N2 "$W33N2" native)"
CENSUS33="$CENSUS33_DEF"$'\n'"$(printf '4343\t%s' "$STEM33N2")" go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD13: two rows name PR 42 -> the last one is sent to" "$(line33 1)|$(cat "$BUSLOG33" 2>/dev/null)" "SENT 42 $H833 to N2 bus=#7|send $STEM33N2"

fx33; CENSUS33="" go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD14: no live session -> NOT-SENT no-session" "$(line33 1)|$(nrec33)" "NOT-SENT 42 $H833 reason=no-session N1 (0 live matches)|0"
check "GD14: then the SENDMESSAGE line to the worker doc's stem" "$(line33 2)" "SENDMESSAGE to=$STEM33 :: $(msg33 "$TOK33" " --jira-transition" | tr '\n' ' ')"
if command -v timeout >/dev/null 2>&1; then
  fx33; t33=$SECONDS; CENSUS33_SLEEP=60 go33 --doc "$C33" --contract yes 42 "$SHA"; t33=$((SECONDS - t33))
  check "GD19: a hung census is cut at 10 s: no-session, the path last, within 30 s" "$(line33 1)|${out33##*$'\n'}|$([ "$t33" -lt 30 ] && echo fast || echo "slow ($t33 s)")" "NOT-SENT 42 $H833 reason=no-session N1 (0 live matches)|$GO33|fast"
else
  echo "ok - GD19: skipped, no timeout binary"
fi
fx33; CENSUS33_RC=3 go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD18: an incomplete census (exit 3) is never read as a unique match" "$(line33 1)|$(nrec33)" "NOT-SENT 42 $H833 reason=no-session N1 (0 live matches)|0"
fx33; CENSUS33="$(printf '4242\t%s' "$STEM33B")" go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD15: a worker relaunched under a lettered label -> SENT" "$(line33 1)|$(cat "$BUSLOG33" 2>/dev/null)" "SENT 42 $H833 to N1 bus=#7|send $STEM33B"

fx33; mkdir -p "$GDIR33/$VSCOPE"; cp "$C33" "$GDIR33/$VSCOPE/chief-33.md"; cp "${C33%.md}.fleet.json" "$GDIR33/$VSCOPE/chief-33.fleet.json"
BUS_NAME33=chief-33 go33 --doc "$D33/fx/missing.md" --contract yes 42 "$SHA"
check "GD16: an unreadable --doc never falls back to HIMMEL_BUS_NAME" "$(line33 1)|$(nrec33)" "NOT-SENT 42 $H833 reason=no-chief-doc|0"

LT33="$D33/libtree"; mkdir -p "$LT33/scripts/handover/chief-kit"
git init -q "$LT33"
for e in "$ANCHOR33"/scripts/*; do [ "${e##*/}" = handover ] || ln -s "$e" "$LT33/scripts/${e##*/}"; done
for e in "$ANCHOR33"/scripts/handover/*; do [ "${e##*/}" = chief-kit ] || ln -s "$e" "$LT33/scripts/handover/${e##*/}"; done
for e in "$ANCHOR33"/scripts/handover/chief-kit/*; do [ "${e##*/}" = go-deliver.sh ] || ln -s "$e" "$LT33/scripts/handover/chief-kit/${e##*/}"; done
printf 'return 1\n' > "$LT33/scripts/handover/chief-kit/go-deliver.sh"
fx33; SCRIPT33="$LT33/scripts/handover/chief-kit/go.sh" go33 --doc "$C33" --contract yes 42 "$SHA"
check "GD17: an unloadable library -> NOT-SENT no-library, exit 0, the path last" "$(line33 1)|$rc33|${out33##*$'\n'}|$(nrec33)" "NOT-SENT 42 $H833 reason=no-library|0|$GO33|0"
# shellcheck disable=SC2016  # the spy expands its own $4 when it runs
printf '. %q || return 1\ngd_worker_token() { printf "%%s\\n" "${4:-<none>}" >> %q; return 1; }\n' "$ANCHOR33/scripts/handover/chief-kit/go-deliver.sh" "$D33/root.log" > "$LT33/scripts/handover/chief-kit/go-deliver.sh"
fx33; SCRIPT33="$LT33/scripts/handover/chief-kit/go.sh" go33 --doc "$C33" --contract yes 42 "$SHA"
EXP33=$(HANDOVER_DIR="$GDIR33"; . "$ANCHOR33/scripts/lib/handover-path.sh" && . "$ANCHOR33/scripts/lib/go-gate.sh" && go_resolve_root "$ANCHOR33")
check "GD18: go.sh hands gd_worker_token its own resolved GO root" "$(sort -u "$D33/root.log" 2>/dev/null)|$([ -n "$EXP33" ] && echo resolved)" "$EXP33|resolved"

tp33() { grep -Ev '^[[:space:]]*(#|$)' "$1" > "$D33/pat"; grep -qE -f "$D33/pat" <<< "$2" && echo yes || echo no; }
TRUST33="$ANCHOR33/scripts/ci/ci-trust-paths.txt"; CORE33="$ANCHOR33/scripts/ci/core-paths.txt"
for p33 in scripts/handover/chief-kit/go-deliver.sh scripts/lanes/lib/claude-sessions.sh \
           marketplace/plugins/himmel-bus/bin/bus marketplace/plugins/himmel-bus/lib/store.mjs; do
  check "TP1: $p33 is a CI trust path" "$(tp33 "$TRUST33" "$p33")" "yes"
done
check "TP1: go-deliver.sh is a core path" "$(tp33 "$CORE33" scripts/handover/chief-kit/go-deliver.sh)" "yes"
check "TP1c: go.sh is a trust and a core path" "$(tp33 "$TRUST33" scripts/handover/chief-kit/go.sh)|$(tp33 "$CORE33" scripts/handover/chief-kit/go.sh)" "yes|yes"
check "TP1c: a path no line names matches neither list" "$(tp33 "$TRUST33" zz/no-such-path)|$(tp33 "$CORE33" zz/no-such-path)" "no|no"

S9="$GO_TMP/s9"; S9ROOT="$S9-root"; rm -rf "$S9"; mkdir -p "$S9/scripts/handover/chief-kit" "$S9/scripts/cr"
git init -q "$S9"
cp "$SCRIPT" "$S9/scripts/handover/chief-kit/go.sh"
cp "$HERE/reply-readback.sh" "$S9/scripts/handover/chief-kit/reply-readback.sh"
cp -R "$HERE/../../lib" "$S9/scripts/lib"
cp "$HERE/../../cr/anchor-handoff.sh" "$S9/scripts/cr/anchor-handoff.sh"
for s9 in ready-check.sh cr-disposition.sh write-verdict.sh; do
  # shellcheck disable=SC2016  # the stub body expands at run time
  printf '%s\n' '#!/usr/bin/env bash' 'echo "stub output"' 'exit "${STUB_RC:-0}"' > "$S9/scripts/handover/chief-kit/$s9"
done
mkdir -p "$S9ROOT"
go9() { (cd "$S9" && HANDOVER_DIR="$S9ROOT" STUB_RC=1 bash "$S9/scripts/handover/chief-kit/go.sh" --contract yes 77 "$SHA" 2>&1); }
rc=0; out=$(go9) || rc=$?
check "S9 control: the untouched copy loads go-gate.sh and reaches ready-check, whose fail is exit 4" "$rc" "4"
check "S9 control: ...with no cannot-load line" "$(printf '%s\n' "$out" | grep -c 'cannot load scripts/lib/go-gate.sh')" "0"
printf '\nunset -f go_supersede_of\n' >> "$S9/scripts/lib/go-gate.sh"
rc=0; out=$(go9) || rc=$?
check "S9: go_supersede_of undefined after sourcing go-gate.sh -> exit 1" "$rc" "1"
contains "S9: ...with the cannot-load line" "$out" "cannot load scripts/lib/go-gate.sh"
rm -rf "$S9" "$S9ROOT"

echo "---"
if [ "$fails" -eq 0 ]; then
  echo "PASS - test-go-deliver.sh"
  exit 0
else
  echo "FAIL - test-go-deliver.sh ($fails failure(s))"
  exit 1
fi
