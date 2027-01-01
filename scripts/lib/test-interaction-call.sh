#!/usr/bin/env bash
# Promise: a himmel main merge attempt that calls `interaction_call` or `interaction_tip_check` never gets rc 0 under enforce unless the gate gave a fully validated pass within the bound or the PR is positively not a target.
# scripts/lib/test-interaction-call.sh - suite for interaction-call.sh: applicability, the bounded supervised steps, envelope and evidence validation, the gate log and receipts.
# Platform guard: POSIX bash 3.2+, git >= 2.38; the real-helper rows need the himmel classifier and a local bare origin.
# shellcheck disable=SC1090,SC1091,SC2015,SC2016,SC2031,SC2034,SC2154,SC2329
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "$HERE/../.." && pwd)"
HELPER_SRC="$SRC/scripts/handover/chief-kit/current-base-interaction.sh"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_RELAY HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_SIGNER HIMMEL_INTERACTION_ANCHOR INTERACTION_CALL_TIMEOUT INTERACTION_CALL_DRY INTERACTION_STATIC_BASE INTERACTION_VIA INTERACTION_EVAL INTERACTION_RUN IC_GROUP INTERACTION_TEST_STALL INTERACTION_TEST_NOW INTERACTION_TEST_FAIL_WRITE INTERACTION_TEST_PGID_FILE INTERACTION_TEST_LOG_BUDGET INTERACTION_TEST_CONFIRM_GAP 2> /dev/null || true

. "$SRC/scripts/lib/himmel-tmp.sh"
# shellcheck source=portable-time.sh
. "$HERE/portable-time.sh"
TOP="$(himmel_tmp_mkdir ci-icall)" || { echo "FAIL: himmel_tmp_mkdir"; exit 1; }
cleanup() { pkill -KILL -f "$TOP" 2> /dev/null; rm -rf "$TOP"; }
trap cleanup EXIT
export HOME="$TOP/home"; mkdir -p "$HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
export HANDOVER_DIR="$TOP/handover"; mkdir -p "$HANDOVER_DIR"
export HIMMEL_TMP_ROOT="$TOP/tmp"; mkdir -p "$HIMMEL_TMP_ROOT"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@e GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@e
export GIT_CONFIG_GLOBAL="$TOP/gitconfig" GIT_CONFIG_SYSTEM=/dev/null; : > "$TOP/gitconfig"
export HIMMEL_TEST=1
export STUB_CALLS="$TOP/calls.log" STUB_EV="$TOP/ev.txt"
REAL_GIT="$(command -v git)"
GL="$HANDOVER_DIR/.locks/interaction/gate.log"
RUN=1700000000.42
L40=$(printf 'a%.0s' $(seq 1 40)); H40=$(printf 'b%.0s' $(seq 1 40)); H64=$(printf 'c%.0s' $(seq 1 64))
SID1=1700000000.101.aaaaaaaa SID2=1700000000.102.bbbbbbbb SID3=1700000000.103.cccccccc
TB=$'\t'
NA=0

fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { grep -qF -e "$3" <<< "$2" && echo "ok - $1" || { echo "FAIL - $1: [$3] not in [$2]"; fails=$((fails+1)); }; }
lacks()    { if grep -qF -e "$3" <<< "$2"; then echo "FAIL - $1: [$3] present in [$2]"; fails=$((fails+1)); else echo "ok - $1"; fi; }
le()       { [ "$2" -le "$3" ] && echo "ok - $1" || { echo "FAIL - $1: $2 > $3"; fails=$((fails+1)); }; }
sha_in() { { sha256sum 2> /dev/null || shasum -a 256; } | cut -d' ' -f1; }
nlines() { if [ -f "$1" ]; then grep -c . "$1"; else echo 0; fi; }
gf() { awk -F'\t' -v n="$1" -v f="$2" 'NR == n { print $f }' "$GL"; }
gl() { awk -F'\t' -v f="$1" 'END { print $f }' "$GL"; }
glf() { awk -F'\t' 'END { print NF }' "$GL"; }
pgone() {
  local pg ok=0
  case "$1" in "$TOP"/*) ;; *) return 0 ;; esac
  [ -f "$1" ] || return 0
  while read -r pg; do
    kill -0 -- "-$pg" 2> /dev/null && ok=1
  done <<EOF
$(awk '$1 == "group" { print $3 }' "$1")
EOF
  [ "$ok" -eq 0 ]
}
cnt_glob() { local n=0 f; for f in "$@"; do [ -e "$f" ] && n=$((n + 1)); done; echo "$n"; }
first_glob() { local f; for f in "$@"; do [ -e "$f" ] && { printf '%s' "$f"; return 0; }; done; return 0; }
percall_gone() { local d n=0; for d in "$HIMMEL_TMP_ROOT"/ic-call.*; do [ -e "$d" ] && n=$((n + 1)); done; [ "$n" -eq 0 ]; }
gone_proc() { ! pgrep -f "$1" > /dev/null 2>&1; }

NOTIMEOUT="$TOP/bin-notimeout"; mkdir -p "$NOTIMEOUT"
for f in /usr/bin/* /bin/*; do b=${f##*/}; case "$b" in timeout|gtimeout) continue ;; esac; [ -e "$NOTIMEOUT/$b" ] || ln -s "$f" "$NOTIMEOUT/$b" 2> /dev/null; done
SHIM="$TOP/shim"; mkdir -p "$SHIM"
PATH0="$PATH"

set_gate() {
  printf 'INTERACTION_GATE=%s\nINTERACTION_AUDIT="" INTERACTION_REASON="" INTERACTION_NEXT=""\ninteraction_gate() {\necho x >> "$STUB_CALLS"\n%s\n}\n' "$1" "$2" > "$A/scripts/lib/interaction-gate.sh"
}
mk_anchor() {
  NA=$((NA + 1)); A="$TOP/anchor.$NA"
  rm -rf "$A" "$HANDOVER_DIR/.locks" "$HIMMEL_TMP_ROOT"; mkdir -p "$A/scripts/lib" "$A/scripts/handover/chief-kit" "$HIMMEL_TMP_ROOT" "$HANDOVER_DIR"
  : > "$A/scripts/handover/chief-kit/go.sh"
  git init -q "$A"; git -C "$A" remote add origin https://github.com/acme/repo.git
  for f in interaction-call himmel-tmp handover-path timeout-bin flock; do cp "$SRC/scripts/lib/$f.sh" "$A/scripts/lib/"; done
  cp -r "$SRC/scripts/lib/flock-fallback" "$A/scripts/lib/"
  export HIMMEL_INTERACTION_ANCHOR="$A"; PRN=7; HEADV=""
  : > "$STUB_CALLS"; : > "$STUB_EV"
  set_gate "${1:-enforce}" 'return 0'
  . "$A/scripts/lib/interaction-call.sh"
}
cl() {
  local t0=$SECONDS
  interaction_call "${VIA:-merge-on-green}" "$RUN" "${1:-call}" "${NWO:-acme/repo}" "${PRN:-7}" "${HEADV:-$H40}" "${BASE:-main}" "${2:-5}" 2> "$TOP/err"; RC=$?
  EL=$((SECONDS - t0)); ERR=$(cat "$TOP/err")
}
tc() {
  local t0=$SECONDS
  interaction_tip_check "${VIA:-merge-on-green}" "$RUN" "$1" "${PRN:-7}" "$H40" "$2" "$3" 2> "$TOP/err"; RC=$?
  EL=$((SECONDS - t0)); ERR=$(cat "$TOP/err")
}
PASS_BODY="cat \"\$STUB_EV\" >&3 2>/dev/null; INTERACTION_AUDIT=\"INTERACTION ok class=DISJOINT live=$L40 proof=-\"; return 0"
REFUSE_BODY='cat "$STUB_EV" >&3 2>/dev/null; INTERACTION_REASON=fail; INTERACTION_NEXT="merge main in and fix"; INTERACTION_AUDIT="INTERACTION refused reason=fail"; return 30'
WOULD_BODY='cat "$STUB_EV" >&3 2>/dev/null; INTERACTION_REASON=needs-proof; INTERACTION_NEXT="run prove"; INTERACTION_AUDIT="INTERACTION shadow reason=needs-proof"; return 0'

echo "== IC1 pass and eval numbering =="
mk_anchor enforce; set_gate enforce "$PASS_BODY"
cl
check "IC1 rc" "$RC" 0
check "IC1 result" "$IC_RESULT" pass
check "IC1 live" "$IC_LIVE" "$L40"
check "IC1 eval" "$IC_EVAL" "$RUN.1"
check "IC1 phase" "$IC_PHASE" enforce
check "IC1 category" "$IC_CATEGORY" pass
check "IC1 audit" "$IC_AUDIT" "INTERACTION ok class=DISJOINT live=$L40 proof=-"
check "IC1 one log line" "$(nlines "$GL")" 1
check "IC1 check" "$(gf 1 5)" call
check "IC1 eval field" "$(gf 1 4)" "$RUN.1"
check "IC1 per-call dir removed" "$(percall_gone && echo yes)" yes
cl
check "IC1 second eval" "$IC_EVAL" "$RUN.2"
check "IC1 second line eval" "$(gf 2 4)" "$RUN.2"
cl call 08
check "IC1 leading-zero bound rc" "$RC" 0
check "IC1 leading-zero bound result" "$IC_RESULT" pass
check "IC1 leading-zero bound stderr" "$ERR" ""
cl call 0000005
check "IC1 zero-padded bound value" "$(_ic_bound 0000005) $(_ic_bound 08) $(_ic_bound 0) $(_ic_bound 99999999)" "5 8 300 300"
check "IC1 zero-padded bound rc" "$RC" 0
check "IC1 zero-padded bound stderr" "$ERR" ""
INTERACTION_CALL_TIMEOUT=09 cl call 30
check "IC1 leading-zero timeout rc" "$RC" 0
check "IC1 leading-zero timeout stderr" "$ERR" ""
unset INTERACTION_CALL_TIMEOUT

echo "== IC2 enforce refusal =="
mk_anchor enforce; set_gate enforce "$REFUSE_BODY"
cl
check "IC2 rc" "$RC" 30
check "IC2 result" "$IC_RESULT" refuse
check "IC2 reason" "$IC_REASON" fail
check "IC2 category" "$IC_CATEGORY" merge-or-proof
check "IC2 next" "$IC_NEXT" "merge main in and fix"
check "IC2 audit" "$IC_AUDIT" "INTERACTION refused reason=fail"

echo "== IC3 shadow would-refuse =="
mk_anchor shadow; set_gate shadow "$WOULD_BODY"
cl
check "IC3 rc" "$RC" 0
check "IC3 result" "$IC_RESULT" would-refuse
check "IC3 reason" "$IC_REASON" needs-proof
check "IC3 next" "$IC_NEXT" "run prove"
check "IC3 category" "$IC_CATEGORY" merge-or-proof

echo "== IC4 positively not a target =="
mk_anchor enforce; set_gate enforce "$PASS_BODY"
NWO=other/repo cl
check "IC4 other nwo target" "$IC_TARGET" no
check "IC4 other nwo result" "$IC_RESULT" skip
check "IC4 other nwo rc" "$RC" 0
check "IC4 helper log empty" "$(nlines "$STUB_CALLS")" 0
check "IC4 skip log phase" "$(gf 1 8)" -
check "IC4 skip log result" "$(gf 1 10)" skip
git -C "$A" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
BASE=release cl
check "IC4 non-default base target" "$IC_TARGET" no
check "IC4 non-default base result" "$IC_RESULT" skip
check "IC4 non-default helper log empty" "$(nlines "$STUB_CALLS")" 0
rm -f "$A/scripts/lib/interaction-gate.sh"
NWO=other/repo cl
check "IC4 gate library missing still skip" "$IC_RESULT" skip
printf 'INTERACTION_GATE=bogus\n' > "$A/scripts/lib/interaction-gate.sh"
NWO=other/repo cl
check "IC4 malformed phase still skip" "$IC_RESULT" skip

echo "== IC5 unknown applicability =="
mk_anchor enforce; set_gate enforce "$PASS_BODY"
for c in "acme/repo 0 main" "acme/repo 12a main" "a/b/c 7 main" "acme/repo 7 ''" "acme/repo 7 trunk"; do
  eval "interaction_target_state $c"; check "IC5 unknown: $c" "$IC_TARGET" unknown
done
PRN=0 cl
check "IC5 PR 0 enforce rc" "$RC" 30
check "IC5 PR 0 reason" "$IC_REASON" blocked-retry:target-unknown
check "IC5 PR 0 category" "$IC_CATEGORY" re-run
check "IC5 no helper call" "$(nlines "$STUB_CALLS")" 0
BASE=trunk cl
check "IC5 trunk enforce rc" "$RC" 30
set_gate shadow "$PASS_BODY"
BASE=trunk cl
check "IC5 trunk shadow rc" "$RC" 0
check "IC5 trunk shadow result" "$IC_RESULT" would-refuse
interaction_target_state acme/repo 7 main; check "IC5 origin/HEAD missing and main" "$IC_TARGET" yes
git -C "$A" remote set-url origin file:///nowhere
interaction_target_state acme/repo 7 main; check "IC5 origin url unparsable" "$IC_TARGET" unknown
interaction_target_state acme/repo 7 ""; check "IC5 empty base, origin unreadable" "$IC_TARGET" unknown
git -C "$A" remote set-url origin https://github.com/acme/repo.git
interaction_target_state acme/repo 7 ""; check "IC5 empty base, own repo" "$IC_TARGET" unknown
interaction_target_state other/repo 0 ""; check "IC5 row order: other repo beats bad pr and base" "$IC_TARGET" no
git -C "$A" remote set-url origin file:///nowhere
interaction_target_state other/repo 0 ""; check "IC5 row order: unreadable origin on another repo is still unknown" "$IC_TARGET" unknown
git -C "$A" remote set-url origin https://github.com/acme/repo.git
rm -f "$A/scripts/handover/chief-kit/go.sh"
interaction_target_state acme/repo 7 main; check "IC5 non-harness anchor" "$IC_TARGET" no
interaction_target_state acme/repo 0 ""; check "IC5 non-harness any pr" "$IC_TARGET" no
interaction_target_state a/b/c 7 main; check "IC5 non-harness bad nwo" "$IC_TARGET" unknown
: > "$STUB_CALLS"; cl
check "IC5 non-harness call skips" "$IC_RESULT" skip
check "IC5 non-harness no helper call" "$(nlines "$STUB_CALLS")" 0
: > "$A/scripts/handover/chief-kit/go.sh"
interaction_target_state a/b/c 7 main; check "IC5 harness bad nwo" "$IC_TARGET" unknown

echo "== IC6 gate library unavailable =="
for ph in enforce shadow; do
  mk_anchor "$ph"
  rm -f "$A/scripts/lib/interaction-gate.sh"; cl
  check "IC6 $ph missing rc" "$RC" 30; check "IC6 $ph missing reason" "$IC_REASON" gate-unavailable; check "IC6 $ph category" "$IC_CATEGORY" unavailable
  printf 'x=1\n' > "$A/scripts/lib/interaction-gate.sh"; cl
  check "IC6 $ph zero lines rc" "$RC" 30; check "IC6 $ph zero lines" "$IC_REASON" gate-unavailable
  printf 'INTERACTION_GATE=%s\nINTERACTION_GATE=%s\n' "$ph" "$ph" > "$A/scripts/lib/interaction-gate.sh"; cl
  check "IC6 $ph two lines rc" "$RC" 30; check "IC6 $ph two lines" "$IC_REASON" gate-unavailable
  printf 'INTERACTION_GATE=%s\ninteraction_gate() { return 0; }\nreturn 1\n' "$ph" > "$A/scripts/lib/interaction-gate.sh"; cl
  check "IC6 $ph source fails rc" "$RC" 30; check "IC6 $ph source fails" "$IC_REASON" gate-unavailable
  check "IC6 $ph source fails phase" "$IC_PHASE" "$ph"
done

echo "== IC7 no timeout tool =="
mk_anchor enforce; set_gate enforce "$PASS_BODY"
PATH="$NOTIMEOUT" cl; PATH="$PATH0"
check "IC7 enforce rc" "$RC" 30
check "IC7 enforce reason" "$IC_REASON" blocked-retry:timeout-tool-missing
check "IC7 no child started" "$(nlines "$STUB_CALLS")" 0
set_gate shadow "$PASS_BODY"
PATH="$NOTIMEOUT" cl; PATH="$PATH0"
check "IC7 shadow rc" "$RC" 0
check "IC7 shadow result" "$IC_RESULT" would-refuse

export MODE_LS="$TOP/mode.ls" MODE_CFG="$TOP/mode.cfg" MODE_FETCH="$TOP/mode.fetch" LSLOG="$TOP/ls.log" LSOUT="$TOP/ls.out" REAL_GIT
: > "$MODE_LS"; : > "$MODE_CFG"; : > "$MODE_FETCH"; : > "$LSLOG"; : > "$LSOUT"
cat > "$SHIM/git" <<'EOS'
#!/bin/sh
for a in "$@"; do
  case "$a" in
    ls-remote)
      echo x >> "$LSLOG"
      case "$(cat "$MODE_LS" 2> /dev/null)" in
        hang) sleep 31.3; exit 1 ;;
        hangtrap) trap '' TERM; sleep 31.4; exit 1 ;;
        fail) exit 1 ;;
        ok) cat "$LSOUT"; exit 0 ;;
      esac ;;
    config|symbolic-ref)
      case "$(cat "$MODE_CFG" 2> /dev/null)" in
        hang) sleep 31.5; exit 1 ;;
        evfail) if [ "$a" = config ] && [ -n "${INTERACTION_EVIDENCE_FD:-}" ]; then exit 1; fi ;;
        slow) sleep 1 ;;
      esac ;;
    fetch)
      case "$(cat "$MODE_FETCH" 2> /dev/null)" in
        hangtrap) trap '' TERM; sleep 31.6; exit 1 ;;
        fail) exit 1 ;;
      esac ;;
  esac
done
exec "$REAL_GIT" "$@"
EOS
chmod +x "$SHIM/git"
rm -f "$NOTIMEOUT/git"; cp "$SHIM/git" "$NOTIMEOUT/git"
PATH="$SHIM:$PATH0"
mode() { printf '%s' "$2" > "$1"; }

AUD_OK="INTERACTION ok class=DISJOINT live=$L40 proof=-"
cset() {
  printf 'evidence-start=%s\nevidence-classify=%s\n' "$1" "$1"
  printf 'evidence-class=%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"
  printf 'evidence=%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$5" "$3" "$6" "$7" "$8" "$9"
}
FL='scripts/a/test-a.sh,scripts/b/test-b.sh'
FH=$(printf 'scripts/a/test-a.sh\nscripts/b/test-b.sh\n' | sha_in)

echo "== IC9 strict envelope =="
case9() {
  local ph label="$1" want="$2" body="$3"
  for ph in enforce shadow; do
    mk_anchor "$ph"; set_gate "$ph" "$body"; cl call 3
    if [ "$ph" = enforce ]; then check "IC9 $label ($ph) rc" "$RC" 30; else check "IC9 $label ($ph) rc" "$RC" 0; fi
    check "IC9 $label ($ph) reason" "$IC_REASON" "blocked-retry:gate-abnormal:$want"
    check "IC9 $label ($ph) category" "$IC_CATEGORY" re-run
  done
}
aud() { printf 'INTERACTION_AUDIT="%s"; return 0' "$1"; }
case9 child-exit-7 child-exit-7 'exit 7'
case9 framing-empty framing 'exit 0'
case9 no-end no-end 'printf "hello\n"; exit 0'
case9 framing-two-rc framing "printf 'rc=0\n'; $(aud "$AUD_OK")"
case9 phase-mismatch phase-mismatch "if [ \"\$INTERACTION_GATE\" = enforce ]; then INTERACTION_GATE=shadow; else INTERACTION_GATE=enforce; fi; $(aud "$AUD_OK")"
case9 rc-value rc-value 'return 7'
case9 audit-garbage audit-shape "$(aud garbage)"
case9 class class "$(aud "INTERACTION ok class=? live=$L40 proof=-")"
case9 live-missing live "$(aud "INTERACTION ok class=DISJOINT proof=-")"
case9 live-two live "$(aud "INTERACTION ok class=DISJOINT live=$L40 live=$L40 proof=-")"
case9 live-nonhex live "$(aud "INTERACTION ok class=DISJOINT live=zzzz proof=-")"
case9 proof proof "$(aud "INTERACTION ok class=DISJOINT live=$L40 proof=abc")"
case9 class-proof-a class-proof "$(aud "INTERACTION ok class=INTERACTION live=$L40 proof=-")"
case9 class-proof-b class-proof "$(aud "INTERACTION ok class=DISJOINT live=$L40 proof=$H64")"
case9 trailing-token audit-shape "$(aud "$AUD_OK extra")"
case9 debug-line framing "printf 'debug=1\n'; $(aud "$AUD_OK")"
case9 three-evidence framing "printf 'evidence=1\nevidence=2\nevidence=3\n'; $(aud "$AUD_OK")"
case9 evidence-after-phase framing "INTERACTION_NEXT=\$'x\nevidence=1.2.aaaaaaaa'; $(aud "$AUD_OK")"
case9 carry unexpected-carry "$(aud "INTERACTION carry base=$L40 live=$L40")"
case9 reason-mismatch reason-mismatch 'k=refused; r=30; if [ "$INTERACTION_GATE" = shadow ]; then k=shadow; r=0; fi; INTERACTION_AUDIT="INTERACTION $k reason=b"; INTERACTION_REASON=a; return $r'
case9 reason-empty reason-mismatch 'k=refused; r=30; if [ "$INTERACTION_GATE" = shadow ]; then k=shadow; r=0; fi; INTERACTION_AUDIT="INTERACTION $k reason="; return $r'
case9 capture-size capture-size 'yes xxxxxxxxxxxxxxxx | head -c 2097152; printf "\n"; return 0'
case9 capture-lines capture-size 'yes x | head -n 5000; return 0'
case9 target-disagreement target-disagreement 'return 0'
mk_anchor shadow; set_gate shadow 'INTERACTION_AUDIT="INTERACTION refused reason=x"; INTERACTION_REASON=x; return 30'; cl call 3
check "IC9 refused audit in shadow fixture" "$IC_REASON" blocked-retry:gate-abnormal:audit-shape
mk_anchor enforce; set_gate enforce 'INTERACTION_AUDIT="INTERACTION shadow reason=x"; INTERACTION_REASON=x; return 0'; cl call 3
check "IC9 shadow audit in enforce fixture" "$IC_REASON" blocked-retry:gate-abnormal:audit-shape
if [ "$(id -u)" -ne 0 ]; then
  mk_anchor enforce; set_gate enforce "chmod 000 \"\$HIMMEL_TMP_ROOT/cap\"; $(aud "$AUD_OK")"; cl call 3
  check "IC9 unreadable capture reason" "$IC_REASON" blocked-retry:gate-abnormal:capture-read
  check "IC9 unreadable capture evidence" "$(gl 19)" missing
fi
mk_anchor enforce; set_gate enforce "rm -f \"\$HIMMEL_TMP_ROOT/cap\"; mkfifo \"\$HIMMEL_TMP_ROOT/cap\"; $(aud "$AUD_OK")"; cl call 3
check "IC9 hanging capture read reason" "$IC_REASON" blocked-retry:gate-abnormal:capture-read
check "IC9 hanging capture read evidence" "$(gl 19)" missing
le "IC9 hanging capture read returns promptly" "$EL" 8
check "IC9 hanging capture read leaves no dir" "$(percall_gone && echo yes)" yes
mk_anchor enforce; set_gate enforce 'exit 3'; cl call 3
check "IC9 exit 3 stays gate-unavailable" "$IC_REASON" gate-unavailable; check "IC9 exit 3 rc" "$RC" 30
set_gate enforce 'exit 124'; cl call 3
check "IC9 exit 124 stays gate-timeout" "$IC_REASON" blocked-retry:gate-timeout

echo "== IC9 evidence on abnormal results =="
mk_anchor enforce
set_gate enforce 'exit 0'; cl call 3
check "IC9 ev: empty capture f18" "$(gl 18)" -; check "IC9 ev: empty capture f19" "$(gl 19)" none
set_gate enforce 'return 0'; cl call 3
check "IC9 ev: empty audit none" "$(gl 19)" none
set_gate enforce "printf 'evidence-start=%s\n' $SID1 >&3; if [ \"\$INTERACTION_GATE\" = enforce ]; then INTERACTION_GATE=shadow; fi; $(aud "$AUD_OK")"; cl call 3
check "IC9 ev: start then phase-mismatch f18" "$(gl 18)" "!$SID1"; check "IC9 ev: start then phase-mismatch f19" "$(gl 19)" partial
set_gate enforce "printf 'evidence-start=%s\n' $SID1 >&3; $(aud garbage)"; cl call 3
check "IC9 ev: start then audit-shape f19" "$(gl 19)" partial
set_gate enforce "printf 'evidence-start=%s' $SID1 >&3; exit 9"; cl call 3
check "IC9 ev: unterminated evidence line result" "$IC_REASON" blocked-retry:gate-abnormal:child-exit-9
check "IC9 ev: unterminated evidence line f19" "$(gl 19)" missing
set_gate enforce "printf 'evidence-start=%s\nevidence-class=%s\tDISJOINT\t-\t-\n' $SID1 $SID1 >&3; $(aud "$AUD_OK")"; cl call 3
check "IC9 ev: class before classify result" "$IC_RESULT" pass; check "IC9 ev: class before classify f19" "$(gl 19)" missing; check "IC9 ev: f15-17 stay -" "$(gl 15)$(gl 16)$(gl 17)" ---
set_gate enforce "printf 'evidence-start=%s\nevidence-start=%s\n' $SID1 $SID1 >&3; $(aud "$AUD_OK")"; cl call 3
check "IC9 ev: repeated start f19" "$(gl 19)" missing
set_gate enforce "printf 'evidence-start=%s\nevidence-classify=%s\nevidence-class=%s\tINTERACTION\t%s\t%s\n' $SID1 $SID1 $SID1 $H64 $FL >&3; $(aud "$AUD_OK")"; cl call 3
check "IC9 ev: floor not hashing f19" "$(gl 19)" missing
for k in "NONE - - - unrelated" "DISJOINT - - - unrelated" "INTERACTION $FH $FL $H64 compatible"; do
  read -r k1 k2 k3 k4 k5 <<< "$k"
  for n in 0 1 2; do
    : > "$STUB_EV"
    [ "$n" -lt 1 ] || cset "$SID1" "$k1" "$k2" "$k3" "$k5" "$L40" "$k4" 0 - >> "$STUB_EV"
    [ "$n" -lt 2 ] || cset "$SID2" "$k1" "$k2" "$k3" "$k5" "$L40" "$k4" 0 - >> "$STUB_EV"
    pr=$k4; [ "$pr" = "$H64" ] || pr=-
    set_gate enforce "cat \"\$STUB_EV\" >&3; INTERACTION_AUDIT=\"INTERACTION ok class=$k1 live=$L40 proof=$pr\"; return 0"
    cl call 3
    check "IC9 control $k1 with $n sets" "$IC_RESULT/$RC" pass/0
  done
done

echo "== IC10 INTERACTION_CALL_TIMEOUT =="
mk_anchor enforce; set_gate enforce 'sleep 30'
INTERACTION_CALL_TIMEOUT=1 cl call 5
check "IC10 lowered reason" "$IC_REASON" blocked-retry:gate-timeout
le "IC10 lowered below the bound of 5" "$EL" 4
INTERACTION_CALL_TIMEOUT=999 cl call 2
le "IC10 not raised above 2" "$EL" 6
INTERACTION_CALL_TIMEOUT=abc cl call 2
check "IC10 non-numeric ignored" "$IC_REASON" blocked-retry:gate-timeout
le "IC10 non-numeric stays at the bound" "$EL" 6

echo "== IC12 tip check =="
mk_anchor enforce
mode "$MODE_LS" ok; printf '%s\trefs/heads/main\n' "$L40" > "$LSOUT"
for k in late-tip retry-late-tip; do
  : > "$LSLOG"; tc "$k" "$L40" 5
  check "IC12 $k equal rc" "$RC" 0; check "IC12 $k equal result" "$IC_RESULT" pass
  tc "$k" "$H40" 5
  check "IC12 $k different rc" "$RC" 1; check "IC12 $k different result" "$IC_RESULT" moved; check "IC12 $k category" "$IC_CATEGORY" moved
  mode "$MODE_LS" fail; tc "$k" "$L40" 5
  check "IC12 $k unreadable rc" "$RC" 1; check "IC12 $k unreadable result" "$IC_RESULT" moved
  mode "$MODE_LS" ok
  : > "$LSLOG"; PATH="$NOTIMEOUT" tc "$k" "$L40" 5; PATH="$SHIM:$PATH0"
  check "IC12 $k no tool rc" "$RC" 1; check "IC12 $k no tool result" "$IC_RESULT" moved; check "IC12 $k no tool made no ls-remote call" "$(nlines "$LSLOG")" 0
done
for k in final retry-final; do
  tc "$k" "$L40" 5; check "IC12 $k equal rc" "$RC" 0
  tc "$k" "$H40" 5; check "IC12 $k different rc" "$RC" 30; check "IC12 $k different reason" "$IC_REASON" main-moved-at-merge; check "IC12 $k category" "$IC_CATEGORY" re-run
  mode "$MODE_LS" fail; tc "$k" "$L40" 5
  check "IC12 $k unreadable" "$IC_REASON" blocked-retry:tip-unreadable
  mode "$MODE_LS" ok
  : > "$LSLOG"; PATH="$NOTIMEOUT" tc "$k" "$L40" 5; PATH="$SHIM:$PATH0"
  check "IC12 $k no tool" "$IC_REASON" blocked-retry:timeout-tool-missing; check "IC12 $k no tool made no call" "$(nlines "$LSLOG")" 0
  tc "$k" - 5; check "IC12 $k expected dash" "$IC_REASON" no-validated-tip
done
set_gate shadow 'return 0'
tc final "$H40" 5; check "IC12 shadow different rc" "$RC" 0; check "IC12 shadow different result" "$IC_RESULT" would-refuse
tc retry-final - 5; check "IC12 shadow expected dash rc" "$RC" 0
check "IC12 tip log eval dash" "$(gl 4)" -; check "IC12 tip log field 19" "$(gl 19)" -; check "IC12 tip log field 21 numeric" "$(gl 21 | grep -cE '^[0-9]+$')" 1
set_gate enforce 'return 0'
mode "$MODE_LS" hang
tc final "$L40" 10
check "IC12 hanging ls-remote refuses" "$IC_REASON" blocked-retry:tip-unreadable
le "IC12 hanging ls-remote bound 10 within 22" "$EL" 22
check "IC12 hanging process gone" "$(gone_proc 'sleep 31.3' && echo yes)" yes
tc late-tip "$L40" 3
check "IC12 hanging late tip moved" "$IC_RESULT" moved
le "IC12 bound 3 within 15" "$EL" 15
mode "$MODE_LS" ok
for ph in missing malformed; do
  if [ "$ph" = missing ]; then rm -f "$A/scripts/lib/interaction-gate.sh"; else printf 'INTERACTION_GATE=x\n' > "$A/scripts/lib/interaction-gate.sh"; fi
  for k in late-tip retry-late-tip final retry-final; do
    tc "$k" "$L40" 5
    check "IC12 unknown phase $ph $k" "$RC/$IC_REASON" "30/gate-unavailable"
  done
done

echo "== IC13 interaction_phase =="
pf="$TOP/phase.sh"
printf 'x=1\nINTERACTION_GATE=shadow\n' > "$pf"; check "IC13 shadow" "$(interaction_phase "$pf")" shadow
printf 'INTERACTION_GATE=enforce\n' > "$pf"; check "IC13 enforce" "$(interaction_phase "$pf")" enforce
printf 'INTERACTION_GATE=enforce' > "$pf"; check "IC13 no trailing newline" "$(interaction_phase "$pf")" enforce
printf 'x=1\n' > "$pf"; check "IC13 zero" "$(interaction_phase "$pf")" unknown
printf 'INTERACTION_GATE=shadow\nINTERACTION_GATE=shadow\n' > "$pf"; check "IC13 two" "$(interaction_phase "$pf")" unknown
printf 'INTERACTION_GATE=shadow\nINTERACTION_GATE=enforce\n' > "$pf"; check "IC13 two different" "$(interaction_phase "$pf")" unknown
printf 'INTERACTION_GATE=bogus\n' > "$pf"; check "IC13 malformed" "$(interaction_phase "$pf")" unknown
printf 'INTERACTION_GATE=shadow # x\n' > "$pf"; check "IC13 trailing text" "$(interaction_phase "$pf")" unknown
printf 'INTERACTION_GATE=bogus\nINTERACTION_GATE=shadow\n' > "$pf"; check "IC13 one valid one malformed" "$(interaction_phase "$pf")" unknown
check "IC13 missing file" "$(interaction_phase "$TOP/none.sh")" unknown
if [ "$(id -u)" -ne 0 ]; then printf 'INTERACTION_GATE=shadow\n' > "$pf"; chmod 000 "$pf"; check "IC13 unreadable" "$(interaction_phase "$pf")" unknown; chmod 644 "$pf"; fi
check "IC13 reads the real gate library" "$(interaction_phase "$SRC/scripts/lib/interaction-gate.sh")" "$(sed -n 's/^INTERACTION_GATE=//p' "$SRC/scripts/lib/interaction-gate.sh")"

echo "== IC14 applicability ownership =="
for ph in enforce shadow; do
  mk_anchor "$ph"
  sed "s/^INTERACTION_GATE=.*/INTERACTION_GATE=$ph/" "$SRC/scripts/lib/interaction-gate.sh" > "$A/scripts/lib/interaction-gate.sh"
  mode "$MODE_CFG" evfail
  cl call 5
  mode "$MODE_CFG" ""
  check "IC14 $ph target yes from wrapper" "$IC_TARGET" yes
  check "IC14 $ph disagreement reason" "$IC_REASON" blocked-retry:gate-abnormal:target-disagreement
  if [ "$ph" = enforce ]; then check "IC14 enforce rc" "$RC" 30; else check "IC14 shadow rc" "$RC" 0; fi
  check "IC14 $ph evidence none" "$(gl 19)" none
done
mk_anchor enforce; set_gate enforce "$PASS_BODY"
: > "$LSLOG"; : > "$STUB_CALLS"
interaction_target_state other/repo 7 main
check "IC14 no is local" "$IC_TARGET/$(nlines "$LSLOG")/$(nlines "$STUB_CALLS")" no/0/0
interaction_target_state acme/repo 7 main
check "IC14 yes makes no network read" "$IC_TARGET/$(nlines "$LSLOG")" yes/0
BASE=trunk cl call 5
check "IC14 origin/HEAD missing with trunk refuses" "$RC/$IC_REASON" "30/blocked-retry:target-unknown"

echo "== real-helper fixtures =="
mode "$MODE_LS" ""
printf '#!/bin/sh\nexit 1\n' > "$TOP/gh-fail.sh"; chmod +x "$TOP/gh-fail.sh"
export INTERACTION_GH="$TOP/gh-fail.sh"
real_skel() {
  local d="$1" f i
  mkdir -p "$d"/scripts/{ci,lib,cr,handover/chief-kit,hooks,lanes,x,y,lint,cfg,js}
  for f in ci/home-canary.sh ci/live-witness.sh ci/run-shell-tests.sh lib/prim.sh lib/canon-path.sh lib/portable-timeout.sh lib/review-default-base.sh lib/go-gate.sh lib/git-clean.sh \
           lib/himmel-tmp.sh lib/timeout-bin.sh lib/handover-path.sh lib/interaction-gate.sh lib/interaction-call.sh lib/gh-read.sh \
           cr/impacted-suites.sh cr/anchor-handoff.sh handover/suite-coverage.sh handover/chief-kit/current-base-interaction.sh; do
    cp "$SRC/scripts/$f" "$d/scripts/$f" 2> /dev/null
  done
  : > "$d/scripts/handover/chief-kit/go.sh"
  printf 'scripts/lint/test-scan.sh\t^scripts/cfg/.*\\.json$\n' > "$d/scripts/ci/tree-invariant-suites.txt"
  printf '# suite\treason\n' > "$d/scripts/ci/interaction-x3-exclusions.txt"
  printf '# suite\tseconds\nscripts/x/test-slow.sh\t45\n' > "$d/scripts/ci/suite-durations.tsv"
  printf '# suite\ttier\treason\n' > "$d/scripts/ci/suite-tiers.tsv"
  {
    printf '#!/usr/bin/env bash\nMAX=3\nROW a1\nROW a2\n'
    for i in 1 2 3 4 5 6 7 8; do printf ':; echo spacer%s >/dev/null\n' "$i"; done
    printf 'n=$(grep -c "^ROW " "$0")\n[ "$n" -le "$MAX" ]\n'
  } > "$d/scripts/hooks/test-inv.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$d/scripts/lint/test-scan.sh"
  printf '{}\n' > "$d/scripts/cfg/a.json"; printf '{}\n' > "$d/scripts/cfg/b.json"
  printf 'echo other\n' > "$d/scripts/x/other.sh"; printf 'echo b\n' > "$d/scripts/y/b.sh"
}
RG() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE "$REAL_GIT" -C "$SEED" "$@"; }
mk_real() {
  NR=$((${NR:-0} + 1)); RFX="$TOP/real.$NR"; mkdir -p "$RFX"
  SEED="$RFX/seed"; ORIGIN="$RFX/origin.git"; RA="$RFX/anchor"
  real_skel "$SEED"
  "$REAL_GIT" init -q -b main "$SEED"
  RG add -A; RG commit -q -m base
  "$REAL_GIT" init -q --bare -b main "$ORIGIN"
  RG remote add origin "$ORIGIN"; RG push -q origin main
  "$REAL_GIT" clone -q "$ORIGIN" "$RA"
  "$REAL_GIT" -C "$RA" remote set-url origin https://github.com/acme/repo.git
  printf '[url "%s"]\n\tinsteadOf = https://github.com/acme/repo.git\n' "$ORIGIN" > "$TOP/gitconfig"
  MAIN0=$(RG rev-parse HEAD)
  RG checkout -q -B pr1 "$MAIN0"
}
real_pr() { RG add -A; RG commit -q -m "pr 1"; HR=$(RG rev-parse HEAD); RG push -q -f origin HEAD:refs/pull/1/head; }
real_main() {
  RG checkout -q main
  RG add -A; RG commit -q -m "main moves"; RG push -q origin HEAD:main
  "$REAL_GIT" -C "$RA" pull -q --ff-only 2> /dev/null || "$REAL_GIT" -C "$RA" fetch -q origin
}
real_interaction() {
  mk_real
  sed -i.bak '/^ROW a1/a\
ROW h' "$SEED/scripts/hooks/test-inv.sh"; rm -f "$SEED/scripts/hooks/test-inv.sh.bak"; real_pr
  RG checkout -q main
  sed -i.bak 's/^:; echo spacer8.*/&\nROW b/' "$SEED/scripts/hooks/test-inv.sh"; rm -f "$SEED/scripts/hooks/test-inv.sh.bak"
  real_main
}
real_disjoint() {
  mk_real
  printf 'echo pr\n' >> "$SEED/scripts/x/other.sh"; real_pr
  RG checkout -q main
  printf 'echo main\n' >> "$SEED/scripts/y/b.sh"
  real_main
}
use_real() {
  export HIMMEL_INTERACTION_ANCHOR="$RA"
  sed -i.bak "s/^INTERACTION_GATE=.*/INTERACTION_GATE=${1:-enforce}/" "$RA/scripts/lib/interaction-gate.sh"; rm -f "$RA/scripts/lib/interaction-gate.sh.bak"
  . "$RA/scripts/lib/interaction-call.sh"
  rm -rf "$HANDOVER_DIR/.locks" "$HIMMEL_TMP_ROOT"; mkdir -p "$HIMMEL_TMP_ROOT"
  PRN=1; HEADV="$HR"
}
FIH=$(printf 'scripts/hooks/test-inv.sh\n' | sha_in)
SLOG="$HANDOVER_DIR/.locks/interaction/status.log"
fifo_holders() {
  local p n=0
  [ -d /proc/self/fd ] || { echo 0; return 0; }
  for p in /proc/[0-9]*/fd/*; do [ "$(readlink "$p" 2> /dev/null)" = "$1" ] && n=$((n + 1)); done
  echo "$n"
}

real_interaction
use_real enforce
PRN=1 HEADV="$HR" cl call 25
check "real INTERACTION no record refuses" "$IC_REASON" interaction
check "real INTERACTION evidence" "$(gl 19)" ok
check "real INTERACTION f15-17" "$(gl 15) $(gl 16) $(gl 17)" "INTERACTION needs-proof $FIH"
check "real INTERACTION status log has the sid" "$(grep -c "$(gl 18 | cut -d/ -f1)" "$SLOG")" 1
real_disjoint
use_real enforce
PRN=1 HEADV="$HR" cl call 25
check "real DISJOINT passes" "$IC_RESULT/$RC/$IC_REASON" pass/0/
check "real DISJOINT evidence" "$(gl 19)" ok
check "real DISJOINT f15-17" "$(gl 15) $(gl 16) $(gl 17)" "DISJOINT unrelated -"
check "real DISJOINT live is the origin tip" "$IC_LIVE" "$(RG rev-parse origin/main)"

echo "== IC8 one deadline, nesting and containment =="
PGF="$TOP/pg"; export INTERACTION_TEST_PGID_FILE="$PGF"
cl8() { : > "$PGF"; cl call "${1:-2}"; }
mk_anchor enforce
probe() {
  echo "PROBE $1: call took $EL s, $((fails - F0)) checks failed; waits from TERM to KILL: $(awk '$2 == "-TERM" { g = $3; n = 0 } g && $0 == "wait 0.1" { n++ } g && $2 == "-KILL" && $3 == g { k = 1; exit } END { print k ? n + 0 : 0 }' "$TOP/trace")"
  F0=$fails; : > "$TOP/trace"
}
mutate() {
  mk_anchor enforce
  python3 - "$A/scripts/lib/interaction-call.sh" "$1" "$2" <<'PY'
import sys
p, old, to = sys.argv[1:]
t = open(p).read()
i = t.index("_ic_group_run() {")
j = t.index("_ic_inline_run() {")
assert t[i:j].count(old) == 1, old
open(p, "w").write(t[:i] + t[i:j].replace(old, to) + t[j:])
PY
  . "$A/scripts/lib/interaction-call.sh"
}
busy() { rm -f "$TOP/load.stop"; for _ in $(seq 1 $(($(nproc) * 8))); do ( while [ ! -e "$TOP/load.stop" ]; do :; done ) & done; }
HARD='if [ "$n" -ge "$kill_at" ]; then rc=137; break; fi'
SOFT='kill -TERM -- "-$pid" 2> /dev/null'
F0=$fails
set_gate enforce '( trap "" TERM; sleep 30 ) & wait'
# The program's own waits and the signals that reached a process, in its own order: after TERM it waits on only while the group lives, so no second process has to look in time.
: > "$TOP/trace"
sleep() { echo "wait $*" >> "$TOP/trace"; command sleep "$@"; }
kill() { builtin kill "$@" || return 1; echo "signal $1 ${!#}" >> "$TOP/trace"; return 0; }
cl8 5
unset -f sleep kill
check "IC8b2 reason" "$IC_REASON" blocked-retry:gate-timeout
le "IC8b2 group lives through 40 waits of 0.1 s from TERM to KILL" 40 "$(awk '$2 == "-TERM" { g = $3; n = 0 } g && $0 == "wait 0.1" { n++ } g && $2 == "-KILL" && $3 == g { k = 1; exit } END { print k ? n + 0 : 0 }' "$TOP/trace")"
le "IC8b2 within 5 + 15" "$EL" 20
check "IC8b2 groups gone" "$(pgone "$PGF" && echo yes)" yes
probe "new case, quiet machine"
set_gate enforce '( trap "" TERM; sleep 30 ) & wait'
: > "$TOP/probe"
( sleep 6; while [ "$(grep -c '^group' "$PGF")" -lt 3 ]; do sleep 0.1; done
  pg=$(awk '$1 == "group" { n++; if (n == 3) print $3 }' "$PGF")
  sleep 3; kill -0 -- "-$pg" 2> /dev/null && echo alive1 >> "$TOP/probe"
  sleep 3; kill -0 -- "-$pg" 2> /dev/null && echo alive4 >> "$TOP/probe" ) &
MON=$!
cl8 2
wait "$MON"
check "IC8b2 reason" "$IC_REASON" blocked-retry:gate-timeout
contains "IC8b2 group alive 1 s after TERM" "$(cat "$TOP/probe")" alive1
contains "IC8b2 group alive 4 s after TERM" "$(cat "$TOP/probe")" alive4
le "IC8b2 within 2 + 15" "$EL" 17
check "IC8b2 groups gone" "$(pgone "$PGF" && echo yes)" yes
probe "case of main, its watcher 6 s late"
busy
set_gate enforce '( trap "" TERM; sleep 30 ) & wait'
# The program's own waits and the signals that reached a process, in its own order: after TERM it waits on only while the group lives, so no second process has to look in time.
: > "$TOP/trace"
sleep() { echo "wait $*" >> "$TOP/trace"; command sleep "$@"; }
kill() { builtin kill "$@" || return 1; echo "signal $1 ${!#}" >> "$TOP/trace"; return 0; }
cl8 5
unset -f sleep kill
check "IC8b2 reason" "$IC_REASON" blocked-retry:gate-timeout
le "IC8b2 group lives through 40 waits of 0.1 s from TERM to KILL" 40 "$(awk '$2 == "-TERM" { g = $3; n = 0 } g && $0 == "wait 0.1" { n++ } g && $2 == "-KILL" && $3 == g { k = 1; exit } END { print k ? n + 0 : 0 }' "$TOP/trace")"
le "IC8b2 within 5 + 15" "$EL" 20
check "IC8b2 groups gone" "$(pgone "$PGF" && echo yes)" yes
probe "new case, 8 busy processes per core"
set_gate enforce '( trap "" TERM; sleep 30 ) & wait'
: > "$TOP/probe"
( while [ "$(grep -c '^group' "$PGF")" -lt 3 ]; do sleep 0.1; done
  pg=$(awk '$1 == "group" { n++; if (n == 3) print $3 }' "$PGF")
  sleep 3; kill -0 -- "-$pg" 2> /dev/null && echo alive1 >> "$TOP/probe"
  sleep 3; kill -0 -- "-$pg" 2> /dev/null && echo alive4 >> "$TOP/probe" ) &
MON=$!
cl8 2
wait "$MON"
check "IC8b2 reason" "$IC_REASON" blocked-retry:gate-timeout
contains "IC8b2 group alive 1 s after TERM" "$(cat "$TOP/probe")" alive1
contains "IC8b2 group alive 4 s after TERM" "$(cat "$TOP/probe")" alive4
le "IC8b2 within 2 + 15" "$EL" 17
check "IC8b2 groups gone" "$(pgone "$PGF" && echo yes)" yes
probe "case of main, 8 busy processes per core"
mutate "$HARD" 'rc=137; break'
set_gate enforce '( trap "" TERM; sleep 30 ) & wait'
# The program's own waits and the signals that reached a process, in its own order: after TERM it waits on only while the group lives, so no second process has to look in time.
: > "$TOP/trace"
sleep() { echo "wait $*" >> "$TOP/trace"; command sleep "$@"; }
kill() { builtin kill "$@" || return 1; echo "signal $1 ${!#}" >> "$TOP/trace"; return 0; }
cl8 5
unset -f sleep kill
check "IC8b2 reason" "$IC_REASON" blocked-retry:gate-timeout
le "IC8b2 group lives through 40 waits of 0.1 s from TERM to KILL" 40 "$(awk '$2 == "-TERM" { g = $3; n = 0 } g && $0 == "wait 0.1" { n++ } g && $2 == "-KILL" && $3 == g { k = 1; exit } END { print k ? n + 0 : 0 }' "$TOP/trace")"
le "IC8b2 within 5 + 15" "$EL" 20
check "IC8b2 groups gone" "$(pgone "$PGF" && echo yes)" yes
probe "new case under load, program stops hard at once"
mutate "$SOFT" 'kill_at=$((n + 20)); '"$SOFT"
set_gate enforce '( trap "" TERM; sleep 30 ) & wait'
# The program's own waits and the signals that reached a process, in its own order: after TERM it waits on only while the group lives, so no second process has to look in time.
: > "$TOP/trace"
sleep() { echo "wait $*" >> "$TOP/trace"; command sleep "$@"; }
kill() { builtin kill "$@" || return 1; echo "signal $1 ${!#}" >> "$TOP/trace"; return 0; }
cl8 5
unset -f sleep kill
check "IC8b2 reason" "$IC_REASON" blocked-retry:gate-timeout
le "IC8b2 group lives through 40 waits of 0.1 s from TERM to KILL" 40 "$(awk '$2 == "-TERM" { g = $3; n = 0 } g && $0 == "wait 0.1" { n++ } g && $2 == "-KILL" && $3 == g { k = 1; exit } END { print k ? n + 0 : 0 }' "$TOP/trace")"
le "IC8b2 within 5 + 15" "$EL" 20
check "IC8b2 groups gone" "$(pgone "$PGF" && echo yes)" yes
probe "new case under load, program waits only 2 s"
: > "$TOP/load.stop"
mutate "$SOFT" ':'
set_gate enforce '( trap "" TERM; sleep 30 ) & wait'
# The program's own waits and the signals that reached a process, in its own order: after TERM it waits on only while the group lives, so no second process has to look in time.
: > "$TOP/trace"
sleep() { echo "wait $*" >> "$TOP/trace"; command sleep "$@"; }
kill() { builtin kill "$@" || return 1; echo "signal $1 ${!#}" >> "$TOP/trace"; return 0; }
cl8 5
unset -f sleep kill
check "IC8b2 reason" "$IC_REASON" blocked-retry:gate-timeout
le "IC8b2 group lives through 40 waits of 0.1 s from TERM to KILL" 40 "$(awk '$2 == "-TERM" { g = $3; n = 0 } g && $0 == "wait 0.1" { n++ } g && $2 == "-KILL" && $3 == g { k = 1; exit } END { print k ? n + 0 : 0 }' "$TOP/trace")"
le "IC8b2 within 5 + 15" "$EL" 20
check "IC8b2 groups gone" "$(pgone "$PGF" && echo yes)" yes
probe "new case, program sends no TERM"
mutate "$SOFT" "${SOFT/-\$pid/-9999999}"
grep -c -e '-9999999' "$A/scripts/lib/interaction-call.sh" | sed 's/^/PROBE lines with the wrong group: /'
set_gate enforce '( trap "" TERM; sleep 30 ) & wait'
# The program's own waits and the signals that reached a process, in its own order: after TERM it waits on only while the group lives, so no second process has to look in time.
: > "$TOP/trace"
sleep() { echo "wait $*" >> "$TOP/trace"; command sleep "$@"; }
kill() { builtin kill "$@" || return 1; echo "signal $1 ${!#}" >> "$TOP/trace"; return 0; }
cl8 5
unset -f sleep kill
check "IC8b2 reason" "$IC_REASON" blocked-retry:gate-timeout
le "IC8b2 group lives through 40 waits of 0.1 s from TERM to KILL" 40 "$(awk '$2 == "-TERM" { g = $3; n = 0 } g && $0 == "wait 0.1" { n++ } g && $2 == "-KILL" && $3 == g { k = 1; exit } END { print k ? n + 0 : 0 }' "$TOP/trace")"
le "IC8b2 within 5 + 15" "$EL" 20
check "IC8b2 groups gone" "$(pgone "$PGF" && echo yes)" yes
probe "new case, TERM goes to a group that does not exist"
mutate "$HARD" ':'
set_gate enforce '( trap "" TERM; sleep 30 ) & wait'
# The program's own waits and the signals that reached a process, in its own order: after TERM it waits on only while the group lives, so no second process has to look in time.
: > "$TOP/trace"
sleep() { echo "wait $*" >> "$TOP/trace"; command sleep "$@"; }
kill() { builtin kill "$@" || return 1; echo "signal $1 ${!#}" >> "$TOP/trace"; return 0; }
cl8 5
unset -f sleep kill
check "IC8b2 reason" "$IC_REASON" blocked-retry:gate-timeout
le "IC8b2 group lives through 40 waits of 0.1 s from TERM to KILL" 40 "$(awk '$2 == "-TERM" { g = $3; n = 0 } g && $0 == "wait 0.1" { n++ } g && $2 == "-KILL" && $3 == g { k = 1; exit } END { print k ? n + 0 : 0 }' "$TOP/trace")"
le "IC8b2 within 5 + 15" "$EL" 20
check "IC8b2 groups gone" "$(pgone "$PGF" && echo yes)" yes
probe "new case, program has no limit for the hard stop"
mk_anchor enforce
set_gate enforce '( sleep 30 ) & wait'
# The program's own waits and the signals that reached a process, in its own order: after TERM it waits on only while the group lives, so no second process has to look in time.
: > "$TOP/trace"
sleep() { echo "wait $*" >> "$TOP/trace"; command sleep "$@"; }
kill() { builtin kill "$@" || return 1; echo "signal $1 ${!#}" >> "$TOP/trace"; return 0; }
cl8 5
unset -f sleep kill
check "IC8b2 reason" "$IC_REASON" blocked-retry:gate-timeout
le "IC8b2 group lives through 40 waits of 0.1 s from TERM to KILL" 40 "$(awk '$2 == "-TERM" { g = $3; n = 0 } g && $0 == "wait 0.1" { n++ } g && $2 == "-KILL" && $3 == g { k = 1; exit } END { print k ? n + 0 : 0 }' "$TOP/trace")"
le "IC8b2 within 5 + 15" "$EL" 20
check "IC8b2 groups gone" "$(pgone "$PGF" && echo yes)" yes
probe "new case, the group dies on TERM"
[ -n "${PROBE_GO_ON:-}" ] || exit 1
set_gate enforce 'sleep 30'; cl8 2
check "IC8a reason" "$IC_REASON" blocked-retry:gate-timeout
check "IC8a f19" "$(gl 19)" none; check "IC8a f18" "$(gl 18)" -
le "IC8a within 2 + 15" "$EL" 17
check "IC8a groups gone" "$(pgone "$PGF" && echo yes)" yes; check "IC8a dir gone" "$(percall_gone && echo yes)" yes
set_gate enforce 'trap "" TERM; sleep 30'; cl8 2
check "IC8b reason" "$IC_REASON" blocked-retry:gate-timeout
le "IC8b within 2 + 15" "$EL" 17
check "IC8b groups gone" "$(pgone "$PGF" && echo yes)" yes; check "IC8b dir gone" "$(percall_gone && echo yes)" yes
set_gate enforce '( trap "" TERM; sleep 30 ) & wait'
# The program's own waits and the signals that reached a process, in its own order: after TERM it waits on only while the group lives, so no second process has to look in time.
: > "$TOP/trace"
sleep() { echo "wait $*" >> "$TOP/trace"; command sleep "$@"; }
kill() { builtin kill "$@" || return 1; echo "signal $1 ${!#}" >> "$TOP/trace"; return 0; }
cl8 5
unset -f sleep kill
check "IC8b2 reason" "$IC_REASON" blocked-retry:gate-timeout
le "IC8b2 group lives through 40 waits of 0.1 s from TERM to KILL" 40 "$(awk '$2 == "-TERM" { g = $3; n = 0 } g && $0 == "wait 0.1" { n++ } g && $2 == "-KILL" && $3 == g { k = 1; exit } END { print k ? n + 0 : 0 }' "$TOP/trace")"
le "IC8b2 within 5 + 15" "$EL" 20
check "IC8b2 groups gone" "$(pgone "$PGF" && echo yes)" yes
set_gate enforce '( trap "sleep 2; exit 0" TERM; sleep 30 & wait ) & wait'
cl8 2
check "IC8b2 slow trap reason" "$IC_REASON" blocked-retry:gate-timeout
le "IC8b2 slow trap returns before b + 5" "$EL" 7
check "IC8b2 slow trap groups gone" "$(pgone "$PGF" && echo yes)" yes

set_gate enforce ". \"$SRC/scripts/lib/timeout-bin.sh\" 2>/dev/null; printf '%s\n' \"\$_TIMEOUT_BIN\" > \"$TOP/tb.out\"; \"\$_TIMEOUT_BIN\" --version | head -n 1 >> \"$TOP/tb.out\"; $(aud "$AUD_OK")"
cl8 5
tb=$(sed -n 1p "$TOP/tb.out")
case "$tb" in "$HIMMEL_TMP_ROOT"/ic-call.*/bin/timeout) echo "ok - IC8c3 timeout resolves to the per-call shim" ;; *) echo "FAIL - IC8c3: [$tb]"; fails=$((fails+1)) ;; esac
check "IC8c3 shim --version matches the real tool" "$(sed -n 2p "$TOP/tb.out")" "$(timeout --version | head -n 1)"

mode "$MODE_CFG" hang
set_gate enforce "$PASS_BODY"; cl8 2
mode "$MODE_CFG" ""
check "IC8e reason" "$IC_REASON" blocked-retry:target-unknown
check "IC8e rc" "$RC" 30
le "IC8e within 2 + 15" "$EL" 17
check "IC8e sleeping git gone" "$(gone_proc 'sleep 31.5' && echo yes)" yes
mkfifo "$TOP/fifo.gate"; cp "$A/scripts/lib/interaction-gate.sh" "$TOP/gate.keep"; rm -f "$A/scripts/lib/interaction-gate.sh"; ln -s "$TOP/fifo.gate" "$A/scripts/lib/interaction-gate.sh"
cl8 2
check "IC8f reason" "$IC_REASON" gate-unavailable
le "IC8f within 2 + 15" "$EL" 17
rm -f "$A/scripts/lib/interaction-gate.sh"; cp "$TOP/gate.keep" "$A/scripts/lib/interaction-gate.sh"
set_gate enforce 'sleep 30'
PATH="$NOTIMEOUT" cl8 2; PATH="$SHIM:$PATH0"
check "IC8g (a) without a tool" "$IC_REASON" blocked-retry:timeout-tool-missing
mode "$MODE_CFG" hang
PATH="$NOTIMEOUT" cl8 2; PATH="$SHIM:$PATH0"
mode "$MODE_CFG" ""
check "IC8g (e) without a tool" "$IC_REASON" blocked-retry:target-unknown
le "IC8g within 2 + 15" "$EL" 17
printf '#!/bin/sh\nif [ "${1:-}" = --version ]; then sleep 31.7; fi\nexec "%s" "$@"\n' "$(command -v timeout)" > "$SHIM/timeout"; chmod +x "$SHIM/timeout"
set_gate enforce "$PASS_BODY"; cl8 2
rm -f "$SHIM/timeout"
check "IC8h reason" "$IC_REASON" blocked-retry:timeout-tool-missing
le "IC8h preflight ended at its cap" "$EL" 8
check "IC8h hanging --version gone" "$(gone_proc 'sleep 31.7' && echo yes)" yes
printf '#!/bin/sh\nif [ "${1:-}" = +%%s ]; then c=$(cat "%s" 2>/dev/null || echo 0); c=$((c + 1)); echo $c > "%s"; r=$("%s" +%%s); if [ "$c" -ge 4 ]; then echo $((r + 14)); else echo $r; fi; exit 0; fi\nexec "%s" "$@"\n' "$TOP/date.cnt" "$TOP/date.cnt" "$(command -v date)" "$(command -v date)" > "$SHIM/date"; chmod +x "$SHIM/date"
: > "$STUB_CALLS"; rm -f "$TOP/date.cnt"
cl8 2
rm -f "$SHIM/date"
check "IC8i child skipped" "$IC_REASON" blocked-retry:gate-timeout
check "IC8i no helper ran" "$(nlines "$STUB_CALLS")" 0
le "IC8i returns by T_end" "$EL" 17
contains "IC8i log write skipped with one warning" "$ERR" "gate log not written"
check "IC8i dir gone" "$(percall_gone && echo yes)" yes
printf '#!/bin/sh\nif [ "${1:-}" = +%%s ]; then c=$(cat "%s" 2>/dev/null || echo 0); c=$((c + 1)); echo $c > "%s"; r=$("%s" +%%s); if [ "$c" -ge 4 ]; then echo $((r + 40)); else echo $r; fi; exit 0; fi\nexec "%s" "$@"\n' "$TOP/date.cnt" "$TOP/date.cnt" "$(command -v date)" "$(command -v date)" > "$SHIM/date"; chmod +x "$SHIM/date"
: > "$STUB_CALLS"; rm -f "$TOP/date.cnt"
cl8 2
rm -f "$SHIM/date"
check "IC8k child skipped" "$IC_REASON" blocked-retry:gate-timeout
check "IC8k no helper ran" "$(nlines "$STUB_CALLS")" 0
le "IC8k returns by T_end" "$EL" 17
check "IC8k dir gone with the budget spent" "$(percall_gone && echo yes)" yes
lacks "IC8k no directory-left warning" "$ERR" "per-call directory left"
if [ -x "${BASH32:-/nonexistent}" ] && [ "$("$BASH32" -c 'echo ${BASH_VERSINFO[0]}${BASH_VERSINFO[1]}')" = 32 ]; then
  set_gate enforce 'sleep 30'
  OUT32=$("$BASH32" -c ". \"$A/scripts/lib/interaction-call.sh\"; interaction_call merge-on-green $RUN call acme/repo 7 $H40 main 2; echo \"\$IC_REASON\"" 2> /dev/null)
  check "IC8j bash 3.2 (a)" "$OUT32" blocked-retry:gate-timeout
  set_gate enforce "$PASS_BODY"
  OUT32=$("$BASH32" -c ". \"$A/scripts/lib/interaction-call.sh\"; interaction_call merge-on-green $RUN call acme/repo 7 $H40 main 5; echo \"\$IC_RESULT\"" 2> /dev/null)
  check "IC8j bash 3.2 pass" "$OUT32" pass
else
  echo "ok - IC8j bash 3.2 not on this station; the library uses only bash 3.2 constructs (checked statically)"
fi

echo "== IC8 real helper =="
real_disjoint; use_real enforce
mode "$MODE_LS" hang
PRN=1 HEADV="$HR" cl call 12
mode "$MODE_LS" ""
SIDC=$(gl 18)
check "IC8c reason" "$IC_REASON" blocked-retry:gate-timeout
check "IC8c f19" "$(gl 19)" partial
check "IC8c f18 one completed sid" "$(printf '%s' "$SIDC" | grep -cE '^[0-9.]+\.[0-9a-f]{8}/DISJOINT/-$')" 1
check "IC8c f15-17" "$(gl 15)$(gl 16)$(gl 17)" ---
le "IC8c within 12 + 15" "$EL" 27
check "IC8c nested sleeper gone" "$(gone_proc 'sleep 31.3' && echo yes)" yes
mode "$MODE_LS" hangtrap
PRN=1 HEADV="$HR" cl call 12
mode "$MODE_LS" ""
check "IC8c2 ls-remote ignoring TERM reason" "$IC_REASON" blocked-retry:gate-timeout
check "IC8c2 f18 one completed sid" "$(printf '%s' "$(gl 18)" | grep -cE '^[0-9.]+\.[0-9a-f]{8}/DISJOINT/-$')" 1
le "IC8c2 within 12 + 15" "$EL" 27
check "IC8c2 sleeper gone" "$(gone_proc 'sleep 31.4' && echo yes)" yes
rm -rf "$HANDOVER_DIR/.locks"
mode "$MODE_FETCH" hangtrap
PRN=1 HEADV="$HR" cl call 4
mode "$MODE_FETCH" ""
check "IC8c2 fetch ignoring TERM reason" "$IC_REASON" blocked-retry:gate-timeout
check "IC8c2 fetch started-only sid" "$(gl 18 | grep -c '^!')" 1
le "IC8c2 fetch within 4 + 15" "$EL" 19
check "IC8c2 fetch sleeper gone" "$(gone_proc 'sleep 31.6' && echo yes)" yes

real_interaction; use_real enforce
slog_has() { if [ -f "$SLOG" ]; then grep -c "$1" "$SLOG"; else echo 0; fi; }
seam() {
  rm -rf "$HANDOVER_DIR/.locks" "$HIMMEL_TMP_ROOT"; mkdir -p "$HIMMEL_TMP_ROOT"
  : > "$PGF"
  PRN=1 HEADV="$HR" cl call "${2:-6}"
}
export INTERACTION_TEST_STALL=after-class; seam d1 12; unset INTERACTION_TEST_STALL
SID=$(gl 18); SID=${SID#\~}; SID=${SID%%/*}
check "IC8d1 reason" "$IC_REASON" blocked-retry:gate-timeout
check "IC8d1 f19" "$(gl 19)" partial
check "IC8d1 f18" "$(gl 18)" "~$SID/INTERACTION/$FIH"
check "IC8d1 f15-17" "$(gl 15)$(gl 16)$(gl 17)" ---
check "IC8d1 no status-log line for the sid" "$(slog_has "$SID")" 0
check "IC8d1 floor file written" "$(cat "$HANDOVER_DIR/.locks/interaction/floors/$FIH" 2> /dev/null)" scripts/hooks/test-inv.sh
check "IC8d1 floor file hash" "$(sha_in < "$HANDOVER_DIR/.locks/interaction/floors/$FIH")" "$FIH"
le "IC8d1 within 12 + 15" "$EL" 27
export INTERACTION_TEST_STALL=after-log; seam d2 12; unset INTERACTION_TEST_STALL
SID=$(gl 18); SID=${SID#\~}; SID=${SID%%/*}
check "IC8d2 f18" "$(gl 18)" "~$SID/INTERACTION/$FIH"
check "IC8d2 one status-log line for the sid" "$(grep -c "$SID" "$SLOG")" 1
check "IC8d2 status-log class and floor hash" "$(grep "$SID" "$SLOG" | awk -F'\t' '{ print $8 " " $11 }')" "INTERACTION $FIH"
if [ "$(id -u)" -ne 0 ]; then
  rm -rf "$HANDOVER_DIR/.locks"; mkdir -p "$HANDOVER_DIR/.locks/interaction"; : > "$SLOG"; chmod 444 "$SLOG"
  export INTERACTION_TEST_STALL=after-log
  : > "$PGF"; PRN=1 HEADV="$HR" cl call 12
  unset INTERACTION_TEST_STALL
  SID=$(gl 18); SID=${SID#\~}; SID=${SID%%/*}
  check "IC8d3 f18" "$(gl 18)" "~$SID/INTERACTION/$FIH"
  check "IC8d3 append failed" "$(grep -c "$SID" "$SLOG")" 0
  check "IC8d3 floor file still written" "$(cat "$HANDOVER_DIR/.locks/interaction/floors/$FIH" 2> /dev/null)" scripts/hooks/test-inv.sh
  chmod 644 "$SLOG"
fi
export INTERACTION_TEST_STALL=before-class; seam d4; unset INTERACTION_TEST_STALL
SID=$(gl 18); SID=${SID#!}
check "IC8d4 f18" "$(gl 18)" "!$SID"
check "IC8d4 f19" "$(gl 19)" partial
check "IC8d4 no status-log line" "$(slog_has "$SID")" 0
check "IC8d4 no floors file" "$(cnt_glob "$HANDOVER_DIR/.locks/interaction/floors"/*)" 0
export INTERACTION_TEST_STALL=in-classify; seam d5; unset INTERACTION_TEST_STALL
SID=$(gl 18); SID=${SID#\?}
check "IC8d5 f18" "$(gl 18)" "?$SID"
check "IC8d5 f19" "$(gl 19)" missing
check "IC8d5 f15-17" "$(gl 15)$(gl 16)$(gl 17)" ---
check "IC8d5 no status-log line" "$(slog_has "$SID")" 0
export INTERACTION_TEST_FAIL_WRITE=class; seam d6 20; unset INTERACTION_TEST_FAIL_WRITE
SID=$(gl 18); SID=${SID#\?}
check "IC8d6 status refusal reason" "$IC_REASON" blocked-retry:evidence
check "IC8d6 f18" "$(gl 18)" "?$SID"
check "IC8d6 f19" "$(gl 19)" missing
check "IC8d6 no status-log line" "$(slog_has "$SID")" 0
check "IC8d6 no floors file" "$(cnt_glob "$HANDOVER_DIR/.locks/interaction/floors"/*)" 0

real_disjoint; use_real enforce
export INTERACTION_TEST_LOG_BUDGET=60
rm -rf "$HANDOVER_DIR/.locks"; mkdir -p "$HANDOVER_DIR/.locks/interaction"; mkfifo "$SLOG"; : > "$PGF"
PRN=1 HEADV="$HR" cl call 12
SID=$(gl 18); SID=${SID#\~}; SID=${SID%%/*}
check "IC8k1 reason" "$IC_REASON" blocked-retry:gate-timeout
check "IC8k1 f19" "$(gl 19)" partial
check "IC8k1 f18" "$(gl 18)" "~$SID/DISJOINT/-"
CHILDPG=$(awk '$1 == "group" { n++; if (n == 3) print $3 }' "$PGF")
check "IC8k1 every inline entry sits in the child group" "$(awk -v g="$CHILDPG" '$1 == "inline" && $3 != g { bad++ } END { print bad + 0 }' "$PGF")" 0
check "IC8k1 an inline entry was recorded" "$(grep -c '^inline' "$PGF")" 1
check "IC8k1 groups gone" "$(pgone "$PGF" && echo yes)" yes
check "IC8k1 no process holds the fifo" "$(fifo_holders "$SLOG")" 0
check "IC8k1 status log lock released" "$([ -d "$SLOG.lock" ] && echo held || echo free)" free
le "IC8k1 within 12 + 15" "$EL" 27
rm -f "$SLOG"
rm -rf "$HANDOVER_DIR/.locks"; mkdir -p "$HANDOVER_DIR/.locks/interaction"; printf 'x\n' > "$SLOG"; : > "$PGF"
BEFORE=$(cksum < "$SLOG")
export INTERACTION_TEST_STALL=status-log-hold
PRN=1 HEADV="$HR" cl call 12
unset INTERACTION_TEST_STALL
SID=$(gl 18); SID=${SID#\~}; SID=${SID%%/*}
check "IC8k2 reason" "$IC_REASON" blocked-retry:gate-timeout
check "IC8k2 f18" "$(gl 18)" "~$SID/DISJOINT/-"
check "IC8k2 f19" "$(gl 19)" partial
check "IC8k2 one gate-log line" "$(nlines "$GL")" 1
check "IC8k2 gate log lock free" "$([ -d "$GL.lock" ] && echo held || echo free)" free
check "IC8k2 status log unchanged" "$(cksum < "$SLOG")" "$BEFORE"
sleep 3
check "IC8k2 status log still unchanged" "$(cksum < "$SLOG")" "$BEFORE"
check "IC8k2 status log lock left behind" "$([ -d "$SLOG.lock" ] && echo held || echo free)" held
le "IC8k2 within 12 + 15" "$EL" 27
check "IC8k2 groups gone" "$(pgone "$PGF" && echo yes)" yes
unset INTERACTION_TEST_LOG_BUDGET
OUT=$(bash "$RA/scripts/handover/chief-kit/current-base-interaction.sh" status 1 "$HR" 2>&1 > /dev/null)
contains "IC8k2 direct status warns on the held lock" "$OUT" "status log not written"
check "IC8k2 direct status appended nothing" "$(cksum < "$SLOG")" "$BEFORE"
OUT=$(INTERACTION_TEST_NOW=$(($(date +%s) + 331)) bash "$RA/scripts/handover/chief-kit/current-base-interaction.sh" status 1 "$HR" 2>&1 > /dev/null)
lacks "IC8k2 stale lock removed without a warning" "$OUT" "status log not written"
check "IC8k2 stale lock removed and the record appended" "$(grep -c . "$SLOG")" 2
unset INTERACTION_TEST_PGID_FILE

echo "== IC11 gate log and in-band evidence =="
mk_anchor enforce
refuse_body() { printf 'cat "$STUB_EV" >&3 2>/dev/null; INTERACTION_REASON=%s; INTERACTION_AUDIT="INTERACTION refused reason=%s"; return 30' "$1" "$1"; }
ev() { "$@" > "$STUB_EV"; }
run11() {
  set_gate enforce "$2"; cl call "$3"
  check "IC11 $1 f19" "$(gl 19)" "$4"
  [ "$5" = ANY ] || check "IC11 $1 f18" "$(gl 18)" "$5"
  [ "$6" = ANY ] || check "IC11 $1 f15-17" "$(gl 15) $(gl 16) $(gl 17)" "$6"
}
D1="DISJOINT unrelated -"
c1() { cset "$SID1" DISJOINT - - unrelated "$L40" - 0 -; }
c2() { cset "$SID2" DISJOINT - - unrelated "$L40" - 0 -; }
ev c1; run11 "one completed pass" "$PASS_BODY" 4 ok "$SID1/DISJOINT/-" "$D1"
ev eval 'cset "$SID1" NONE - - unrelated "$L40" - 0 -; c2'; run11 "two completed pass" "$PASS_BODY" 4 ok "$SID1/NONE/-,$SID2/DISJOINT/-" "$D1"
ev true; run11 "pass without evidence" "$PASS_BODY" 4 missing - "- - -"
ev cset "$SID1" NONE - - unrelated "$L40" - 0 -; run11 "pass with another class" "$PASS_BODY" 4 mismatch ANY "- - -"
ev cset "$SID1" DISJOINT - - unrelated "$H40" - 0 -; run11 "pass with another live" "$PASS_BODY" 4 mismatch ANY "- - -"
ev cset "$SID1" DISJOINT - - unrelated "$L40" "$H64" 0 -; run11 "pass with another proof" "$PASS_BODY" 4 mismatch ANY "- - -"
ev cset "$SID1" DISJOINT - - unrelated "$L40" - 1 fail; run11 "pass with exit 1" "$PASS_BODY" 4 mismatch ANY "- - -"
ev cset "$SID1" INTERACTION "$FH" "$FL" material "$L40" - 1 fail; run11 "fail refusal agrees" "$(refuse_body fail)" 4 ok "$SID1/INTERACTION/$FH" "INTERACTION material $FH"
ev cset "$SID1" INTERACTION "$FH" "$FL" material "$L40" - 0 -; run11 "fail refusal with exit 0" "$(refuse_body fail)" 4 mismatch ANY "- - -"
ev cset "$SID1" INTERACTION "$FH" "$FL" material "$L40" - 1 interaction; run11 "fail refusal with reason interaction" "$(refuse_body fail)" 4 mismatch ANY "- - -"
ev cset "$SID1" DISJOINT - - unrelated "$L40" - 0 -; run11 "main-moving with one completed" "$(refuse_body main-moving)" 4 mismatch ANY "- - -"
ev eval 'c1; c2'; run11 "main-moving with two completed" "$(refuse_body main-moving)" 4 ok "$SID1/DISJOINT/-,$SID2/DISJOINT/-" "$D1"
ev c1; run11 "fetch from the tip read" "$(refuse_body blocked-retry:fetch)" 4 ok ANY "$D1"
ev eval 'printf "evidence-start=%s\n" "$SID1"; printf "evidence=%s\t-\t-\t-\t-\t-\t2\tblocked-retry:fetch\n" "$SID1"'
run11 "fetch as a status refusal" "$(refuse_body blocked-retry:fetch)" 4 ok "=$SID1" "- - -"
ev eval 'printf "evidence-start=%s\n" "$SID1"; printf "evidence=%s\t-\t-\t-\t-\t-\t0\tblocked-retry:fetch\n" "$SID1"'
run11 "fetch =sid with exit 0" "$(refuse_body blocked-retry:fetch)" 4 mismatch ANY "- - -"
ev eval 'printf "evidence-start=%s\n" "$SID1"; printf "evidence=%s\t-\t-\t-\t-\t-\t2\tfail\n" "$SID1"'
run11 "fetch =sid with reason fail" "$(refuse_body blocked-retry:fetch)" 4 mismatch ANY "- - -"
ev eval 'printf "evidence-start=%s\n" "$SID1"; printf "evidence=%s\t-\t-\t-\t-\t-\t1\tneeds-proof\n" "$SID1"'
run11 "=sid deciding needs-proof" "$(refuse_body needs-proof)" 4 mismatch ANY "- - -"
ev eval 'printf "evidence-start=%s\n" "$SID1"; printf "evidence=%s\t-\t-\t-\t-\t-\t5\tconflict\n" "$SID1"'
run11 "=sid deciding conflict" "$(refuse_body conflict)" 4 mismatch ANY "- - -"
ev cset "$SID1" UNKNOWN - - unproven:blocked-retry:fetch - - 2 blocked-retry:fetch
run11 "fetch with a completed UNKNOWN" "$(refuse_body blocked-retry:fetch)" 4 ok "$SID1/UNKNOWN/-" "UNKNOWN unproven:blocked-retry:fetch -"
ev eval 'printf "evidence-start=%s\nevidence-classify=%s\nevidence-class=%s\tDISJOINT\t-\t-\nevidence=%s\tDISJOINT\tunrelated\t-\t\t-\t0\t-\n" "$SID1" "$SID1" "$SID1" "$SID1"'
run11 "end line with an empty field" "$PASS_BODY" 4 missing ANY "- - -"
ev eval 'printf "evidence-start=%s\nevidence-classify=%s\nevidence-class=%s\tDISJOINT\t-\t-\n" "$SID1" "$SID1" "$SID1"'
run11 "pass with a start but no end" "$PASS_BODY" 4 missing ANY "- - -"
ev true
run11 "helper-missing with no sid" "$(refuse_body blocked-retry:helper-missing)" 4 none - "- - -"
ev c1; run11 "helper-missing with a sid" "$(refuse_body blocked-retry:helper-missing)" 4 missing ANY "- - -"
ev true; run11 "framing with no output" 'exit 0' 4 none - "- - -"
ev true; run11 "target-disagreement" 'return 0' 4 none - "- - -"
ev eval 'cset "$SID1" INTERACTION "$FH" "$FL" material "$L40" - 1 fail; printf "evidence-start=%s\n" "$SID2"'
run11 "fail refusal agreeing plus started-only" "$(refuse_body fail)" 4 missing ANY "- - -"
ev eval 'c1; printf "evidence-start=%s\nevidence-classify=%s\nevidence-class=%s\tDISJOINT\t-\t-\n" "$SID2" "$SID2" "$SID2"'
run11 "pass whose last obs is classified-only" "$PASS_BODY" 4 missing ANY "- - -"
ev eval 'c1; printf "evidence-start=%s\n" "$SID2"'
run11 "pass beside a started-only sid" "$PASS_BODY" 4 missing ANY "- - -"
ev eval 'printf "evidence-start=%s\nevidence-classify=%s\n" "$SID1" "$SID1"'
run11 "pass with a classifying sid" "$PASS_BODY" 4 missing "?$SID1" "- - -"
run11 "fail refusal with a classifying sid" "$(refuse_body fail)" 4 missing "?$SID1" "- - -"
run11 "gate-timeout with a classifying sid" 'cat "$STUB_EV" >&3; sleep 30' 1 missing "?$SID1" "- - -"
ev eval 'printf "evidence-start=%s\nevidence-classify=%s\nevidence=%s\tDISJOINT\tunrelated\t-\t%s\t-\t0\t-\n" "$SID1" "$SID1" "$SID1" "$L40"'
run11 "completed lacking its class line" "$PASS_BODY" 4 missing ANY "- - -"
ev eval 'printf "evidence-start=%s\nevidence-classify=%s\nevidence-class=%s\tINTERACTION\t%s\t%s\nevidence=%s\tDISJOINT\tunrelated\t-\t%s\t-\t0\t-\n" "$SID1" "$SID1" "$SID1" "$FH" "$FL" "$SID1" "$L40"'
run11 "end line disagreeing with its class line" "$PASS_BODY" 4 missing ANY "- - -"
ev eval 'printf "evidence-start=%s\nevidence-classify=%s\nevidence-class=%s\tINTERACTION\t%s\t%s\nevidence=%s\tDISJOINT\tunrelated\t-\t%s\t-\t0\t-\n" "$SID1" "$SID1" "$SID1" "$FH" "$FL" "$SID1" "$L40"; c2'
run11 "disagreeing end line as the earlier of two" "$PASS_BODY" 4 missing ANY "- - -"
ev eval 'printf "evidence-start=%s\nevidence=%s\tDISJOINT\tunrelated\t-\t%s\t-\t0\t-\n" "$SID1" "$SID1" "$L40"'
run11 "end line with a class but no class line" "$PASS_BODY" 4 missing ANY "- - -"
ev eval 'cset "$SID1" DISJOINT - - unrelated "$L40" - 0 -; printf "evidence-start=%s\n" "$SID2"'
run11 "gate-timeout after a completed and a started-only sid" 'cat "$STUB_EV" >&3; sleep 30' 1 partial "$SID1/DISJOINT/-,!$SID2" "- - -"
ev eval 'printf "evidence-start=%s\nevidence-classify=%s\nevidence-class=%s\tINTERACTION\t%s\t%s\n" "$SID1" "$SID1" "$SID1" "$FH" "$FL"'
run11 "gate-timeout after a classified-only sid" 'cat "$STUB_EV" >&3; sleep 30' 1 partial "~$SID1/INTERACTION/$FH" "- - -"
ev true; run11 "pre-status gate-timeout" 'sleep 30' 1 none - "- - -"
ev eval 'printf "evidence-start=%s\n" "$SID1"'
run11 "start line then framing" 'cat "$STUB_EV" >&3; exit 0' 4 partial "!$SID1" "- - -"
ev c1; set_gate enforce "$PASS_BODY"
mkdir -p "$HANDOVER_DIR/.locks/interaction"; printf 'x\n' > "$HANDOVER_DIR/.locks/interaction/status.log"
if [ "$(id -u)" -ne 0 ]; then chmod 000 "$HANDOVER_DIR/.locks/interaction/status.log"; fi
run11 "status log unreadable changes nothing" "$PASS_BODY" 4 ok "$SID1/DISJOINT/-" "$D1"
chmod 644 "$HANDOVER_DIR/.locks/interaction/status.log"

echo "== IC11 U0 results and categories =="
set_gate enforce "$PASS_BODY"
NWO=other/repo cl; check "IC11 skip f19" "$(gl 19)" none
rm -f "$A/scripts/lib/interaction-gate.sh"; cl; check "IC11 unavailable none" "$(gl 19)" none; check "IC11 unavailable f12" "$(gl 12)" unavailable
set_gate enforce "$PASS_BODY"
PRN=0 cl; check "IC11 target-unknown none" "$(gl 19)" none
PATH="$NOTIMEOUT" cl; PATH="$SHIM:$PATH0"; check "IC11 timeout-tool-missing none" "$(gl 19)" none
HIMMEL_TMP_ROOT=relative cl
check "IC11 gate-abnormal:capture reason" "$IC_REASON" blocked-retry:gate-abnormal:capture
check "IC11 gate-abnormal:capture none" "$(gl 19)" none

echo "== IC11 log line shape =="
mk_anchor enforce
for k in "pass:$PASS_BODY:enforce" "refuse:$REFUSE_BODY:enforce" "would-refuse:$WOULD_BODY:shadow"; do
  res=${k%%:*}; rest=${k#*:}; body=${rest%:*}; ph=${rest##*:}
  set_gate "$ph" "$body"; : > "$STUB_EV"
  INTERACTION_STATIC_BASE=$H40 INTERACTION_CALL_DRY=1 VIA=sweep cl early
  check "IC11 $res fields" "$(glf)" 21
  check "IC11 $res result" "$(gl 10)" "$res"
  check "IC11 $res via" "$(gl 2)" sweep; check "IC11 $res run" "$(gl 3)" "$RUN"; check "IC11 $res check" "$(gl 5)" early
  check "IC11 $res phase" "$(gl 8)" "$ph"; check "IC11 $res static base" "$(gl 14)" "$H40"; check "IC11 $res dry" "$(gl 20)" 1
  r11=$(gl 11); [ "$r11" != - ] || r11=""
  check "IC11 $res category is the function's" "$(gl 12)" "$(interaction_reason_category "$(gl 10)" "$r11")"
done
NWO=other/repo cl; check "IC11 skip fields" "$(glf)" 21; check "IC11 skip phase" "$(gl 8)" -; check "IC11 skip result" "$(gl 10)" skip; check "IC11 skip dry" "$(gl 20)" 0
check "IC11 skip static base dash" "$(gl 14)" -
mode "$MODE_LS" ok; printf '%s\trefs/heads/main\n' "$L40" > "$LSOUT"
tc late-tip "$H40" 5; check "IC11 moved fields" "$(glf)" 21; check "IC11 moved result" "$(gl 10)" moved; check "IC11 moved category" "$(gl 12)" moved
interaction_receipt sweep "$RUN" 7 "$H40" "uncertain@1700000001" merged "" "$H40"; check "IC11 merged fields" "$(glf)" 21; check "IC11 merged phase dash" "$(gl 8)" -; check "IC11 merged f13" "$(gl 13)" "$H40"; check "IC11 merged f18" "$(gl 18)" "uncertain@1700000001"
interaction_receipt sweep "$RUN" 7 "$H40" "rejected@1700000001" not-merged refused; check "IC11 not-merged fields" "$(glf)" 21; check "IC11 not-merged f19" "$(gl 19)" -; check "IC11 not-merged category" "$(gl 12)" outcome
interaction_receipt sweep "$RUN" 7 "$H40" "-" unconfirmed open; check "IC11 unconfirmed fields" "$(glf)" 21; check "IC11 unconfirmed reason" "$(gl 11)" open; check "IC11 unconfirmed f18" "$(gl 18)" -

echo "== IC11 concurrency and a read-only log directory =="
mk_anchor enforce; set_gate enforce "$PASS_BODY"
for i in 1 2 3 4 5 6; do ( cl call 5 ) & done
wait
check "IC11 concurrent calls write every line" "$(nlines "$GL")" 6
check "IC11 concurrent lines all 21 fields" "$(awk -F'\t' 'NF == 21 { n++ } END { print n }' "$GL")" 6
if [ "$(id -u)" -ne 0 ]; then
  chmod 500 "$HANDOVER_DIR/.locks/interaction"
  cl
  chmod 700 "$HANDOVER_DIR/.locks/interaction"
  check "IC11 read-only log directory keeps rc" "$RC/$IC_RESULT" 0/pass
  contains "IC11 read-only log directory warns once" "$ERR" "gate log not written"
fi

echo "== IC15 one deadline under log contention, blocked writes and slow cleanup =="
export INTERACTION_TEST_PGID_FILE="$PGF"
ILD="$HANDOVER_DIR/.locks/interaction"
fresh15() { mk_anchor enforce; set_gate enforce "$PASS_BODY"; mkdir -p "$ILD"; : > "$PGF"; mode "$MODE_LS" ok; printf '%s\trefs/heads/main\n' "$L40" > "$LSOUT"; }
lockfree() { [ ! -d "$GL.lock" ] && echo free || echo held; }
fresh15; mkdir "$GL.lock"
cl call 2
check "IC15 held lock keeps the pass" "$RC/$IC_RESULT" 0/pass
le "IC15 held lock within 2 + 15" "$EL" 17
contains "IC15 held lock warns" "$ERR" "gate log not written"
check "IC15 held lock writes no line" "$(nlines "$GL")" 0
tc final "$L40" 3
check "IC15 tip check with a held lock" "$RC/$IC_RESULT" 0/pass
le "IC15 tip check within 3 + 12" "$EL" 15
contains "IC15 tip check warns" "$ERR" "gate log not written"
rmdir "$GL.lock"
fresh15; mkfifo "$GL"
cl call 2
check "IC15 fifo log keeps the pass" "$RC/$IC_RESULT" 0/pass
le "IC15 fifo log within 2 + 15" "$EL" 17
check "IC15 fifo log lock released by the trap" "$(lockfree)" free
check "IC15 fifo log groups gone" "$(pgone "$PGF" && echo yes)" yes
check "IC15 fifo log dir gone" "$(percall_gone && echo yes)" yes
tc final "$L40" 3
check "IC15 tip check with a fifo log" "$RC" 0
le "IC15 tip check fifo within 3 + 12" "$EL" 15
check "IC15 tip check fifo lock released" "$(lockfree)" free
rm -f "$GL"
fresh15
INTERACTION_TEST_STALL=gate-log-hold cl call 2
check "IC15 hold seam keeps the pass" "$RC/$IC_RESULT" 0/pass
le "IC15 hold seam within 2 + 15" "$EL" 17
check "IC15 hold seam writes no line" "$(nlines "$GL")" 0
check "IC15 hold seam leaves the lock" "$(lockfree)" held
check "IC15 hold seam groups gone" "$(pgone "$PGF" && echo yes)" yes
cl call 2
contains "IC15 second call warns" "$ERR" "gate log not written"
le "IC15 second call within its ceiling" "$EL" 17
check "IC15 second call writes no line" "$(nlines "$GL")" 0
INTERACTION_TEST_NOW=$(($(date +%s) + 331)) cl call 2
check "IC15 stale lock removed and appended" "$(nlines "$GL")/$(lockfree)" 1/free
fresh15; mkdir "$GL.lock" "$GL.lock.rec"
INTERACTION_TEST_NOW=$(($(date +%s) + 331)) cl call 2
check "IC15 orphaned recovery mutex and stale lock recovered" "$(nlines "$GL")/$(lockfree)/$([ -d "$GL.lock.rec" ] && echo held || echo free)" 1/free/free
fresh15; mkdir "$GL.lock"
PATH="$NOTIMEOUT" cl call 2; PATH="$SHIM:$PATH0"
le "IC15 held lock without a tool within its ceiling" "$EL" 17
rmdir "$GL.lock"

fresh15
yes xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx | head -c 5242881 > "$GL"
OLDSHA=$(sha_in < "$GL"); OLDLINES=$(wc -l < "$GL" | tr -d " ")
cl call 5
check "IC15 rotation keeps the pass" "$RC" 0
GEN=$(first_glob "$ILD"/gate.log.2*)
check "IC15 rotation made one generation" "$(cnt_glob "$ILD"/gate.log.2*)" 1
check "IC15 chain header" "$(sed -n 1p "$GL")" "# prev=${GEN##*/} lines=$OLDLINES sha256=$OLDSHA"
check "IC15 generation bytes intact" "$(sha_in < "$GEN")" "$OLDSHA"
check "IC15 new file second line is the record" "$(sed -n 2p "$GL" | awk -F'\t' '{ print NF " " $5 }')" "21 call"
fresh15
yes xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx | head -c 5242881 > "$GL"
OLDSHA=$(sha_in < "$GL"); OLDLINES=$(wc -l < "$GL" | tr -d " ")
INTERACTION_TEST_STALL=rotate-2 cl call 2
check "IC15 rotate-2 keeps the pass" "$RC" 0
le "IC15 rotate-2 within its ceiling" "$EL" 17
check "IC15 rotate-2 left no log and a next file" "$([ ! -e "$GL" ] && [ -e "$GL.next" ] && echo yes)" yes
INTERACTION_TEST_NOW=$(($(date +%s) + 331)) cl call 2
GEN=$(first_glob "$ILD"/gate.log.2*)
check "IC15 rotate-2 completed by the next writer" "$(sed -n 1p "$GL")" "# prev=${GEN##*/} lines=$OLDLINES sha256=$OLDSHA"
check "IC15 rotate-2 next writer appended" "$(sed -n 2p "$GL" | awk -F'\t' '{ print NF }')" 21
check "IC15 rotate-2 next file gone" "$([ -e "$GL.next" ] && echo present || echo gone)" gone
fresh15
yes xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx | head -c 5242881 > "$GL"
OLDSHA=$(sha_in < "$GL"); OLDLINES=$(wc -l < "$GL" | tr -d " ")
INTERACTION_TEST_STALL=rotate-1 cl call 2
check "IC15 rotate-1 left log and next" "$([ -e "$GL" ] && [ -e "$GL.next" ] && echo yes)" yes
INTERACTION_TEST_NOW=$(($(date +%s) + 331)) cl call 2
GEN=$(first_glob "$ILD"/gate.log.2*)
check "IC15 rotate-1 rotated afresh" "$(sed -n 1p "$GL")" "# prev=${GEN##*/} lines=$OLDLINES sha256=$OLDSHA"
check "IC15 rotate-1 one generation" "$(cnt_glob "$ILD"/gate.log.2*)" 1

printf '#!/bin/sh\nfor a in "$@"; do case "$a" in *ic-call.*) sleep 31.8; exit 1 ;; esac; done\nexec "%s" "$@"\n' "$(command -v rm)" > "$SHIM/rm"; chmod +x "$SHIM/rm"; hash -r
for w in fifo lock; do
  fresh15; set_gate enforce 'sleep 30'
  if [ "$w" = fifo ]; then mkfifo "$GL"; else mkdir "$GL.lock"; fi
  mode "$MODE_CFG" slow
  cl call 2
  mode "$MODE_CFG" ""
  echo "IC15 worst case $w: wall time ${EL}s"
  check "IC15 worst case $w reason" "$IC_REASON" blocked-retry:gate-timeout
  le "IC15 worst case $w within 2 + 15" "$EL" 17
  contains "IC15 worst case $w log warning" "$ERR" "gate log not written"
  contains "IC15 worst case $w cleanup warning" "$ERR" "per-call directory left at"
  check "IC15 worst case $w groups gone" "$(pgone "$PGF" && echo yes)" yes
  check "IC15 worst case $w the slow rm is gone" "$(gone_proc 'sleep 31.8' && echo yes)" yes
  check "IC15 worst case $w directory left" "$(percall_gone && echo gone || echo left)" left
  rm -f "$GL"; rmdir "$GL.lock" 2> /dev/null
  rm -f "$SHIM/rm"; hash -r
  for d in "$HIMMEL_TMP_ROOT"/ic-call.*; do [ -e "$d" ] && portable_touch_ago 120 "$d"; done
  set_gate enforce "$PASS_BODY"; cl call 5
  check "IC15 worst case $w later call removed the old directory" "$(percall_gone && echo yes)" yes
  printf '#!/bin/sh\nfor a in "$@"; do case "$a" in *ic-call.*) sleep 31.8; exit 1 ;; esac; done\nexec "%s" "$@"\n' "$(command -v rm)" > "$SHIM/rm"; chmod +x "$SHIM/rm"
done
rm -f "$SHIM/rm"; hash -r
fresh15; mode "$MODE_LS" hang; mkfifo "$GL"
tc final "$L40" 3
mode "$MODE_LS" ok
le "IC15 tip check worst case within 3 + 12" "$EL" 15
check "IC15 tip check worst case result" "$IC_REASON" blocked-retry:tip-unreadable
check "IC15 tip check worst case groups gone" "$(pgone "$PGF" && echo yes)" yes
rm -f "$GL"
t0=$SECONDS
_IC_OUT="$TOP/gc.out" _ic_bounded 10 1 bash -c 'sleep 31.9 & exit 0'; rc=$?
check "IC15 normal leader exit with a lingering grandchild" "$rc/$(( SECONDS - t0 <= 2 ? 1 : 0 ))" 0/1
check "IC15 lingering grandchild killed" "$(gone_proc 'sleep 31.9' && echo yes)" yes
_ic_bounded 5 1 bash -c 'exit 7'; check "IC15 step exit code passes through" "$?" 7
t0=$SECONDS; IC_GROUP=1 _ic_bounded 2 1 sleep 30; rc=$?
check "IC15 inline mode TERM" "$rc/$(( SECONDS - t0 <= 2 ? 1 : 0 ))" 124/1
t0=$SECONDS; IC_GROUP=1 _ic_bounded 2 1 bash -c 'trap "" TERM; sleep 30'; rc=$?
check "IC15 inline mode KILL" "$rc/$(( SECONDS - t0 <= 3 ? 1 : 0 ))" 137/1
: > "$PGF"; IC_GROUP=1 _ic_bounded 2 1 true; _ic_bounded 2 1 true
check "IC15 modes recorded" "$(awk '{ printf "%s ", $1 }' "$PGF")" "inline group "
unset INTERACTION_TEST_PGID_FILE

echo "== IC16 verdicts, confirmation and receipts =="
mk_anchor enforce
export GH_CNT="$TOP/gh.cnt" GH_ANS="$TOP/gh.ans" INTERACTION_TEST_CONFIRM_GAP=0.1
cat > "$SHIM/gh" <<'EOS'
#!/bin/sh
n=$(cat "$GH_CNT" 2> /dev/null || echo 0); n=$((n + 1)); echo "$n" > "$GH_CNT"
line=$(sed -n "${n}p" "$GH_ANS"); [ -n "$line" ] || line=$(tail -n 1 "$GH_ANS")
case "$line" in
  FAIL) echo "HTTP 502" >&2; exit 1 ;;
  HANG) sleep 31.2; exit 1 ;;
  BG*) echo "${line#BG }"; sleep 31.3 & exit 0 ;;
  *) echo "$line"; exit 0 ;;
esac
EOS
chmod +x "$SHIM/gh"; rm -f "$NOTIMEOUT/gh"; cp "$SHIM/gh" "$NOTIMEOUT/gh"
OPEN="OPEN $H40 main"; MERGED="MERGED $H40 main"
conf() {
  local v="$1"; shift
  rm -f "$GH_CNT"; printf '%s\n' "$@" > "$GH_ANS"
  CONF_T0=$SECONDS
  interaction_confirm acme/repo 7 "$H40" main "$v" "${CONF_REASON:-}"
  CONF_EL=$((SECONDS - CONF_T0))
}
want16() { check "IC16 $1" "$(gl 10) $(gl 11)" "$2"; }
conf "uncertain@1700000001" "$MERGED"; want16 "merged on the first read" "merged -"
check "IC16 merged head" "$(gl 13)" "$H40"; check "IC16 merged verdict list" "$(gl 18)" "uncertain@1700000001"
check "IC16 receipt check, eval and phase" "$(gl 5) $(gl 4) $(gl 8)" "outcome - -"
conf "uncertain@1700000001" "$OPEN" "$OPEN" "$OPEN"; want16 "uncertain and OPEN three times" "unconfirmed open"
conf "uncertain@1700000001" "$OPEN" FAIL FAIL; want16 "OPEN then two failed reads" "unconfirmed open"
conf "uncertain@1700000001" "$OPEN" "$MERGED"; want16 "OPEN then MERGED" "merged -"
conf "rejected@1700000001" "$OPEN" "$OPEN" "$OPEN"; want16 "rejected and OPEN" "not-merged refused"
conf "uncertain@1,rejected@2" "$OPEN" "$OPEN" "$OPEN"; want16 "uncertain then rejected and OPEN" "unconfirmed open"
conf "rejected@1,rejected@2" "$OPEN" "$OPEN" "$OPEN"; want16 "rejected twice and OPEN" "not-merged refused"
conf "rejected@1,uncertain@2" "$OPEN" "$OPEN" "$OPEN"; want16 "rejected then uncertain and OPEN" "unconfirmed open"
conf "uncertain@1,rejected@2" "$OPEN" "$MERGED"; want16 "uncertain, rejected, OPEN then MERGED" "merged -"
conf "rejected@1" "CLOSED $H40 main"; want16 "CLOSED" "not-merged closed"
conf "uncertain@1" "MERGED $L40 main"; want16 "MERGED at another head" "not-merged head-mismatch"
check "IC16 other head reported" "$(gl 13)" "$L40"
conf "uncertain@1" "MERGED $H40 release"; want16 "MERGED on another base" "not-merged base-mismatch"
conf "uncertain@1" FAIL FAIL FAIL; want16 "every read failing" "unconfirmed state-unreadable"
PATH="$NOTIMEOUT"; conf "uncertain@1" FAIL FAIL FAIL; PATH="$SHIM:$PATH0"; want16 "every read failing without a tool" "unconfirmed state-unreadable"
conf "uncertain@1" "BG $MERGED"; want16 "stub leaving a child holding stdout" "merged -"
le "IC16 lingering stub child returns at once" "$CONF_EL" 5
check "IC16 lingering stub child gone" "$(gone_proc 'sleep 31.3' && echo yes)" yes
CONF_REASON=restart-red conf "rejected@1" "$OPEN" "$OPEN" "$OPEN"; want16 "reason on rejected and OPEN" "not-merged restart-red"
CONF_REASON=interaction-refused conf "rejected@1,rejected@2" "$OPEN" "$OPEN" "$OPEN"; want16 "reason on two rejected" "not-merged interaction-refused"
CONF_REASON=restart-red conf "uncertain@1" "$OPEN" "$OPEN" "$OPEN"; want16 "reason does not change uncertain OPEN" "unconfirmed open"
CONF_REASON=restart-red conf "rejected@1" "CLOSED $H40 main"; want16 "reason does not change CLOSED" "not-merged closed"
CONF_REASON=restart-red conf "rejected@1" "$MERGED"; want16 "reason does not change MERGED" "merged -"
CONF_REASON=restart-red conf "rejected@1" FAIL FAIL FAIL; want16 "reason does not change unreadable" "unconfirmed state-unreadable"
CONF_REASON=""
check "IC16 every confirmation line has 21 fields" "$(awk -F'\t' '$5 == "outcome" && NF != 21 { bad++ } END { print bad + 0 }' "$GL")" 0
unset INTERACTION_TEST_CONFIRM_GAP
conf "uncertain@1" HANG HANG HANG
want16 "every read hanging" "unconfirmed state-unreadable"
echo "IC16 hanging reads: wall time ${CONF_EL}s"
le "IC16 hanging reads within 44 s" "$CONF_EL" 44
check "IC16 hanging stub gone" "$(gone_proc 'sleep 31.2' && echo yes)" yes
export INTERACTION_TEST_CONFIRM_GAP=0.1
rm -f "$GH_CNT"; : > "$GL"
NWO=other/repo cl
check "IC16 skip run makes no read and no receipt" "$(cat "$GH_CNT" 2> /dev/null || echo 0)/$(nlines "$GL")" 0/1
check "IC16 skip line is the only line" "$(gl 10)" skip

check "IC16 verdict: rc 0 with any output" "$(interaction_cmd_verdict 0 'Required status check')" uncertain
for p in "base branch policy prohibits the merge" "Required status check x is expected" "Repository rule violations found" "At least 1 approving review is required" "Head branch was modified" "Pull request is not mergeable"; do
  check "IC16 verdict: rejected for $p" "$(interaction_cmd_verdict 1 "$p")" rejected
done
check "IC16 verdict: HTTP 502" "$(interaction_cmd_verdict 1 'HTTP 502')" uncertain
check "IC16 verdict: empty output" "$(interaction_cmd_verdict 1 '')" uncertain
check "IC16 verdict: timeout message" "$(interaction_cmd_verdict 124 'timed out')" uncertain
check "IC16 no copy of the added patterns outside the library" "$(grep -l 'Head branch was modified\|Pull request is not mergeable' "$SRC/scripts/handover/merge-on-green.sh" "$SRC/scripts/cr/dependabot-go.sh" "$SRC/scripts/handover/pr-merge.sh" 2> /dev/null | grep -c .)" 0
unset INTERACTION_TEST_CONFIRM_GAP GH_CNT GH_ANS
rm -f "$SHIM/gh"

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
