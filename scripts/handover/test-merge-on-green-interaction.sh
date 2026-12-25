#!/usr/bin/env bash
# Promise: a himmel main PR whose combined tree the interaction gate refuses, or whose tip moved after the last gate result, is never merged by merge-on-green under enforce, on the first attempt or a retry.
# selector: tree-scan
# shellcheck disable=SC2016,SC2034  # fixture scripts are written literally; MOG_LIB_ONLY and MOG_SETUP_SHA are read by the sourced harness
set -uo pipefail
MOG_LIB_ONLY=1
# shellcheck source=scripts/handover/test-merge-on-green.sh
. "$(dirname "${BASH_SOURCE[0]}")/test-merge-on-green.sh"
export ARMAUTOMERGE=1 USER_SLUG=u

IC_REAL_GIT=$(command -v git)
IC_T1=1111111111111111111111111111111111111111
IC_T2=2222222222222222222222222222222222222222
export HANDOVER_DIR="$MOG_SUITE_TMP/handover"
mkdir -p "$HANDOVER_DIR"
IC_GL="$HANDOVER_DIR/.locks/interaction/gate.log"
IC_TITLE='fix(x): [ACME-1] restart'

ic_setup() {
    local a="$1" g="git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null" w
    mkdir -p "$a/scripts/lib" "$a/scripts/handover/chief-kit" "$a/bin"
    if [ "${IC_SOLO:-0}" = 1 ]; then
        $g -C "$a" config --local himmel.mergeMode solo
        rm -f "$a/scripts/lib/interaction-call.sh"
    else
        : > "$a/scripts/handover/chief-kit/go.sh"
        if [ "${IC_NOLIB:-0}" != 1 ]; then
            for w in interaction-call himmel-tmp timeout-bin handover-path flock; do cp "$SCRIPT_DIR/../lib/$w.sh" "$a/scripts/lib/$w.sh" || return 1; done
            cp -r "$SCRIPT_DIR/../lib/flock-fallback" "$a/scripts/lib/" || return 1
        else
            rm -f "$a/scripts/lib/interaction-call.sh"
        fi
        if [ "${IC_NOGATE:-0}" != 1 ]; then
            cat > "$a/scripts/lib/interaction-gate.sh" <<GATE
INTERACTION_GATE=${IC_PHASE:-enforce}
_IGD="\$(cd "\$(dirname "\${BASH_SOURCE[0]}")/../.." && pwd)"
INTERACTION_AUDIT="" INTERACTION_REASON="" INTERACTION_NEXT=""
_ig_nth() { local i=1 w last=""; for w in \$1; do last=\$w; [ "\$i" -ne "\$2" ] || { printf '%s' "\$w"; return; }; i=\$((i + 1)); done; printf '%s' "\$last"; }
interaction_gate() {
    local n mode live slp
    echo "\$1 \$2 \$3 \$4" >> "\$_IGD/ig.calls"
    n=\$(grep -c . "\$_IGD/ig.calls")
    mode=\$(_ig_nth "\${IG_MODES:-pass}" "\$n"); live=\$(_ig_nth "\${IG_LIVES:-$IC_T1}" "\$n"); slp=\$(_ig_nth "\${IG_SLEEPS:-0}" "\$n")
    [ "\$slp" = 0 ] || sleep "\$slp"
    if [ "\${IG_BREAK:-0}" = "\$n" ]; then sed -i.bak 's/^INTERACTION_GATE=.*/INTERACTION_GATE=bogus/' "\$_IGD/scripts/lib/interaction-gate.sh" && rm -f "\$_IGD/scripts/lib/interaction-gate.sh.bak"; fi
    case "\$mode" in
        pass) INTERACTION_AUDIT="INTERACTION ok class=DISJOINT live=\$live proof=-"; INTERACTION_REASON=""; return 0 ;;
        *) INTERACTION_REASON=\$mode
           if [ "\$INTERACTION_GATE" = enforce ]; then INTERACTION_AUDIT="INTERACTION refused reason=\$mode"; return 30; fi
           INTERACTION_AUDIT="INTERACTION shadow reason=\$mode"; return 0 ;;
    esac
}
GATE
        fi
    fi
    # shellcheck disable=SC2086 # tip list is intentionally word-split
    printf '%s\n' ${IC_TIPS:-$IC_T1} > "$a/tips"
    cat > "$a/bin/git" <<SHIM
#!/usr/bin/env bash
case " \$* " in
    *" ls-remote "*refs/heads/main*)
        d="$a"
        echo "ls-remote" >> "\$d/ls.log"
        n=\$(grep -c . "\$d/ls.log")
        t=\$(sed -n "\${n}p" "\$d/tips"); [ -n "\$t" ] || t=\$(tail -n 1 "\$d/tips")
        [ "\$t" != FAIL ] || exit 1
        printf '%s\trefs/heads/main\n' "\$t"; exit 0 ;;
esac
exec "$IC_REAL_GIT" "\$@"
SHIM
    chmod +x "$a/bin/git"
    : > "$a/ig.calls"; : > "$a/ls.log"
    $g -C "$a" add -A && $g -C "$a" commit -qm "interaction fixture" && $g -C "$a" push -q origin HEAD:refs/heads/main || return 1
    MOG_SETUP_SHA="$($g -C "$a" rev-parse HEAD)"
    [ "${IC_SOLO:-0}" = 1 ] || ic_go "$MOG_SETUP_SHA" || return 1
    IC_SNAP="$($g -C "$a" for-each-ref | cksum)$($g -C "$a" count-objects -v | cksum)"
    printf '%s\n' "$IC_SNAP" > "$a/snap.before"
}
ic_go() {
    local mac
    mac=$(bash -c '. "$1"; go_mac 77 "$2" "$3" "" yes' _ "$SCRIPT_DIR/../lib/go-gate.sh" "$1" "${STUB_NWO:-owner/repo}") || return 1
    mkdir -p "$HANDOVER_DIR/.locks/go" && printf 'pr=77\nhead=%s\ncontract=yes\nmac=%s\n' "$1" "$mac" > "$HANDOVER_DIR/.locks/go/77.$1"
}
ic_run() {
    rm -rf "$HANDOVER_DIR/.locks"
    [ "${IC_SOLO:-0}" = 1 ] || set -- "$@" --go "$HANDOVER_DIR/.locks/go/77.@SHA@"
    MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=ic_setup STUB_PR_TITLE="$IC_TITLE" run_mog "$@"
}
mkdir -p "$HOME/.config/himmel"
[ -s "$HOME/.config/himmel/go-hmac.key" ] || printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"

eq() { if [ "$2" = "$3" ]; then pass; else fail "$1 (got '$2', want '$3')"; fi; }
gl_checks() { if [ -f "$IC_GL" ]; then cut -f5 "$IC_GL" | tr '\n' ' ' | sed 's/ $//'; fi; }
gl_f() { awk -F'\t' -v c="$1" -v f="$2" '$5 == c { v = $f } END { print v }' "$IC_GL" 2>/dev/null; }
ig_calls() { grep -c . "$LAST_TMP/ig.calls" 2>/dev/null || true; }
merge_count() { grep -c "^pr merge " "$LAST_GH_LOG" 2>/dev/null || true; }
asrt_no_merge() { eq "$1: no merge call" "$(merge_count)" 0; }
asrt_outcome() {
    eq "$1: one outcome line" "$(awk -F"\t" '$5 == "outcome"' "$IC_GL" 2>/dev/null | grep -c .)" 1
    eq "$1: outcome result" "$(gl_f outcome 10)" "$2"
    eq "$1: outcome reason" "$(gl_f outcome 11)" "$3"
}
status_rows() { jq -s -c "[.[] | select($1)] | length" "$LAST_TMP/ts/status-events.jsonl" 2>/dev/null || echo unreadable; }

echo "== merge-on-green interaction gate =="

IC_PHASE=shadow IG_MODES=fail ic_run 0 "MG1: shadow early would-refuse, --dry-run exits 0" -- --dry-run
assert_audit_has "MG1: shadow audit" "INTERACTION shadow reason=fail"
eq "MG1: early line result" "$(gl_f early 10)" would-refuse
eq "MG1: early line is a dry call" "$(gl_f early 20)" 1
eq "MG1: only the early line" "$(gl_checks)" early
asrt_no_merge "MG1"

IC_PHASE=enforce IG_MODES=fail ic_run 30 "MG2: enforce early refusal exits 30"
assert_audit_has "MG2: refusal audit" "REFUSED reason=interaction:fail phase=early"
assert_clear_not_invoked "MG2: marker untouched"
asrt_no_merge "MG2"
assert_gh_lacks "MG2: no gh write" "api -X"

IC_PHASE=enforce ic_run 0 "MG3: pass control merges"
eq "MG3: gate-log checks in order" "$(gl_checks)" "early late-tip final outcome"
eq "MG3: one run id" "$(cut -f3 "$IC_GL" | sort -u | wc -l | tr -d ' ')" 1
eq "MG3: outcome merged" "$(gl_f outcome 10)" merged
eq "MG3: outcome head is the polled head" "$(gl_f outcome 13)" "$(gl_f early 7)"
a_i=$(grep -n 'INTERACTION ok' "$LAST_AUDIT" | head -n 1 | cut -d: -f1)
a_m=$(grep -n 'MERGING' "$LAST_AUDIT" | head -n 1 | cut -d: -f1)
if [ -n "$a_i" ] && [ -n "$a_m" ] && [ "$a_i" -lt "$a_m" ]; then pass; else fail "MG3: INTERACTION audit precedes MERGING ($a_i/$a_m)"; fi
eq "MG3: helper called once" "$(ig_calls)" 1
eq "MG3: one merge call" "$(merge_count)" 1

STUB_NWO=other/repo ic_run 0 "MG4: adapter-repo PR skips the gate"
assert_audit_lacks "MG4: no INTERACTION audit" "INTERACTION"
eq "MG4: one skip line" "$(gl_checks)" early
eq "MG4: skip result" "$(gl_f early 10)" skip
eq "MG4: no ls-remote" "$(grep -c . "$LAST_TMP/ls.log" || true)" 0
eq "MG4: helper not called" "$(ig_calls)" 0

for ph in shadow enforce; do
    IC_PHASE=$ph IC_NOLIB=1 ic_run 30 "MG5: library missing ($ph) exits 30"
    assert_audit_has "MG5: library missing ($ph) audited" "REFUSED reason=interaction:gate-unavailable phase=early"
    asrt_no_merge "MG5: library missing ($ph)"
    assert_clear_not_invoked "MG5: library missing ($ph) sink"
    IC_PHASE=$ph IC_NOGATE=1 ic_run 30 "MG5: gate library missing ($ph) exits 30"
    assert_audit_has "MG5: gate missing ($ph) audited" "REFUSED reason=interaction:gate-unavailable phase=early"
    asrt_no_merge "MG5: gate missing ($ph)"
done
IC_SOLO=1 ic_run 0 "MG5: solo adopted control behaves as on base"
assert_audit_has "MG5: solo MERGING audit" "mode=solo"
assert_audit_lacks "MG5: solo has no INTERACTION audit" "INTERACTION"
eq "MG5: solo writes no gate log" "$(gl_checks)" ""

IC_PHASE=enforce MERGE_INTERACTION_TIMEOUT=2 IG_SLEEPS=10 ic_run 30 "MG6: enforce gate timeout exits 30"
assert_audit_has "MG6: timeout reason" "reason=interaction:blocked-retry:gate-timeout"
asrt_no_merge "MG6"
IC_PHASE=shadow MERGE_INTERACTION_TIMEOUT=2 IG_SLEEPS=10 ic_run 0 "MG6: shadow timeout audited, --dry-run exits 0" -- --dry-run
assert_audit_has "MG6: shadow timeout audited" "INTERACTION shadow reason=blocked-retry:gate-timeout"

IC_PHASE=enforce IC_TIPS="$IC_T2 $IC_T2" IG_MODES="pass fail" IG_LIVES="$IC_T1 $IC_T2" ic_run 30 "MG7: tip moved, the late call refuses"
eq "MG7: late-tip moved" "$(gl_f late-tip 10)" moved
eq "MG7: late call ran" "$(gl_f late 10)" refuse
eq "MG7: helper called twice" "$(ig_calls)" 2
assert_audit_has "MG7: refusal phase" "REFUSED reason=interaction:fail phase=late"
asrt_no_merge "MG7"
asrt_outcome "MG7" not-merged interaction-refused

IC_PHASE=enforce ic_run 0 "MG8: unchanged tip merges"
eq "MG8: late-tip pass" "$(gl_f late-tip 10)" pass
eq "MG8: helper once" "$(ig_calls)" 1
asrt_outcome "MG8" merged -

IC_PHASE=enforce IC_TIPS="$IC_T1 $IC_T1 $IC_T2 $IC_T2" IG_MODES="pass fail" IG_LIVES="$IC_T1 $IC_T2" STUB_POST_STATE=OPEN \
    STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 ic_run 30 "MG9: retry with a moved tip refuses"
eq "MG9: retry-late-tip moved" "$(gl_f retry-late-tip 10)" moved
eq "MG9: retry-late refused" "$(gl_f retry-late 10)" refuse
eq "MG9: exactly one merge call" "$(merge_count)" 1
asrt_outcome "MG9" not-merged interaction-refused
case "$(gl_f outcome 18)" in rejected@*) pass ;; *) fail "MG9: verdict field is '$(gl_f outcome 18)'" ;; esac
eq "MG9: restart row" "$(status_rows '.event == "merge-restart" and .result == "interaction-refused"')" 1
assert_audit_has "MG9: retry-late refusal audit" "phase=retry-late"

before=""
IC_PHASE=enforce ic_run 0 "MG11: stub-helper run leaves the anchor refs and objects alone"
eq "MG11: helper log non-empty" "$([ "$(ig_calls)" -ge 1 ] && echo yes)" yes
after="$(git -C "$LAST_TMP" for-each-ref | cksum)$(git -C "$LAST_TMP" count-objects -v | cksum)"
eq "MG11: anchor unchanged" "$after" "$(cat "$LAST_TMP/snap.before")"

IC_PHASE=enforce IC_TIPS="$IC_T1 $IC_T2" ic_run 30 "MG12: tip moved at the final check refuses"
assert_audit_has "MG12: final phase" "phase=final"
eq "MG12: final refuse reason" "$(gl_f final 11)" main-moved-at-merge
asrt_no_merge "MG12"
asrt_outcome "MG12" not-merged interaction-refused
IC_PHASE=enforce IC_TIPS="$IC_T1 FAIL" ic_run 30 "MG12: unreadable tip at the final check refuses"
eq "MG12: tip-unreadable reason" "$(gl_f final 11)" blocked-retry:tip-unreadable
IC_PHASE=shadow IC_TIPS="$IC_T1 $IC_T2" ic_run 0 "MG12: shadow logs would-refuse and merges"
eq "MG12: shadow final result" "$(gl_f final 10)" would-refuse
asrt_outcome "MG12" merged -

mog_src="$SCRIPT_DIR/merge-on-green.sh"
l_late=$(grep -n '^_ic_late_step 0$' "$mog_src" | cut -d: -f1)
l_nogo=$(grep -n '^_late_nogo_gate$' "$mog_src" | head -n 1 | cut -d: -f1)
l_merging=$(grep -n 'audit "MERGING repo' "$mog_src" | head -n 1 | cut -d: -f1)
if [ -n "$l_late" ] && [ "$l_late" -lt "$l_nogo" ] && [ "$l_nogo" -lt "$l_merging" ]; then pass; else fail "MG13: late interaction step, no-go read, MERGING order ($l_late/$l_nogo/$l_merging)"; fi
l_rl=$(grep -n '^    _ic_late_step 1$' "$mog_src" | cut -d: -f1)
l_rn=$(awk -v s="$l_rl" 'NR > s && /^    _late_nogo_gate$/ { print NR; exit }' "$mog_src")
if [ -n "$l_rl" ] && [ -n "$l_rn" ] && [ "$l_rl" -lt "$l_rn" ]; then pass; else fail "MG13: retry late step precedes the no-go read ($l_rl/$l_rn)"; fi

IC_PHASE=enforce MERGE_ON_GREEN_RESTART_DEADLINE_SECS=12 STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_NEW=1 \
    ic_run 14 "MG14b: 12 s left, no retry call fits, exit 14"
eq "MG14b: one merge call" "$(merge_count)" 1
eq "MG14b: no retry-late call" "$(gl_f retry-late 10)" ""
IC_PHASE=enforce MERGE_ON_GREEN_RESTART_DEADLINE_SECS=27 IG_MODES="pass pass pass" IG_SLEEPS="0 60" IG_BREAK=0 IC_TIPS="$IC_T1 $IC_T1 $IC_T2 $IC_T2" \
    IG_LIVES="$IC_T1" STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_NEW=1 ic_run 30 "MG14b: retry-late call bounded by the deadline refuses"
eq "MG14b: retry-late timeout reason" "$(gl_f retry-late 11)" blocked-retry:gate-timeout
eq "MG14b: still one merge call" "$(merge_count)" 1

IC_PHASE=shadow IG_MODES="fail fail" ic_run 0 "MG16: shadow without a validated tip re-calls late"
eq "MG16: gate-log checks" "$(gl_checks)" "early late final outcome"
eq "MG16: final line" "$(gl_f final 10)/$(gl_f final 11)" "would-refuse/no-validated-tip"
asrt_outcome "MG16" merged -

IC_PHASE=enforce IG_BREAK=1 ic_run 30 "MG17: malformed phase line after the early pass refuses at late"
assert_audit_has "MG17: gate-unavailable at late" "REFUSED reason=interaction:gate-unavailable phase=late"
asrt_no_merge "MG17"

IC_PHASE=enforce STUB_MERGE_FAIL=1 STUB_POST_STATE=MERGED ic_run 0 "MG18: rc 1 then MERGED at the head → merged"
asrt_outcome "MG18 merged-after-rc1" merged -
case "$(gl_f outcome 18)" in uncertain@*) pass ;; *) fail "MG18: verdicts '$(gl_f outcome 18)'" ;; esac
IC_PHASE=enforce STUB_POST_STATE=OPEN ic_run 15 "MG18: rc 0 then OPEN → unconfirmed"
asrt_outcome "MG18 open" unconfirmed merge-unconfirmed
IC_PHASE=enforce STUB_POST_HEAD=0123456789abcdef0123456789abcdef01234567 ic_run 15 "MG18: rc 0 then MERGED at another head"
asrt_outcome "MG18 head" not-merged head-mismatch
eq "MG18: merged head recorded" "$(gl_f outcome 13)" 0123456789abcdef0123456789abcdef01234567
IC_PHASE=enforce STUB_POST_BASE=other ic_run 15 "MG18: rc 0 then MERGED on another base"
asrt_outcome "MG18 base" not-merged base-mismatch
IC_PHASE=enforce STUB_MERGE_FAIL=1 STUB_POST_STATE_FAIL=1 ic_run 15 "MG18: rc 1 then the state query fails"
asrt_outcome "MG18 query" unconfirmed merge-state-query-failed
IC_PHASE=enforce STUB_POST_STATE=CLOSED ic_run 15 "MG18: rc 0 then CLOSED"
asrt_outcome "MG18 closed" not-merged merge-unconfirmed
IC_PHASE=enforce STUB_MERGE_FAIL=1 STUB_POST_STATE=CLOSED ic_run 15 "MG18: rc 1 then CLOSED"
asrt_outcome "MG18 failed" not-merged merge-failed
IC_PHASE=enforce STUB_MERGE_POLICY_REFUSED=1 STUB_POST_STATE=OPEN ic_run 18 "MG18: policy refusal without restart"
asrt_outcome "MG18 policy" not-merged policy-refused
case "$(gl_f outcome 18)" in rejected@*) pass ;; *) fail "MG18: policy verdicts '$(gl_f outcome 18)'" ;; esac

echo
echo "merge-on-green interaction: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
