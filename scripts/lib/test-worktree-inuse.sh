#!/usr/bin/env bash
# test-worktree-inuse.sh — self-contained tests for worktree_in_use /
# worktree_intact (scripts/lib/worktree-inuse.sh).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TMPDIR_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/worktree-inuse.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMPDIR_ROOT"' EXIT

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

_pass=0
_fail=0
pass() { echo "PASS: $1"; _pass=$((_pass + 1)); }
fail() { echo "FAIL: $1"; _fail=$((_fail + 1)); }

WT_INUSE_LIB="$SCRIPT_DIR/worktree-inuse.sh"
# shellcheck source=scripts/lib/worktree-inuse.sh
# shellcheck disable=SC1091
if ! . "$WT_INUSE_LIB" 2>/dev/null; then
    echo "SKIP: $WT_INUSE_LIB not found — tests would all fail with source error"
    echo "      Create scripts/lib/worktree-inuse.sh, then re-run this test."
    exit 1
fi

t1_dir="$TMPDIR_ROOT/t1-wt"
mkdir -p "$t1_dir"
touch "$t1_dir/.git"
if worktree_in_use "$t1_dir"; then
    fail "T1: a free directory was reported in-use"
else
    pass "T1: a free directory is reported free (rc 1)"
fi
if [ -d "$t1_dir" ]; then
    pass "T1: the original path exists after the probe"
else
    fail "T1: the original path is gone after the probe"
fi
if [ -e "$t1_dir.worktree-inuse-probe" ]; then
    fail "T1: a stranded probe path was left behind"
else
    pass "T1: no probe path left behind"
fi

t2_dir="$TMPDIR_ROOT/t2-wt"
mkdir -p "$t2_dir"
mkdir -p "$t2_dir.worktree-inuse-probe"
if worktree_in_use "$t2_dir"; then
    pass "T2: a pre-existing stray probe is reported in-use (rc 0)"
else
    fail "T2: a pre-existing stray probe was NOT reported in-use"
fi
if [ "$WORKTREE_INUSE_RESULT" = "probe-stranded" ]; then
    pass "T2: result is probe-stranded"
else
    fail "T2: result was '$WORKTREE_INUSE_RESULT', expected probe-stranded"
fi
if grepq "$WORKTREE_INUSE_DETAIL" -F "$t2_dir.worktree-inuse-probe" && grepq "$WORKTREE_INUSE_DETAIL" -F "$t2_dir" && ! grepq "$WORKTREE_INUSE_DETAIL" -F "mv '"; then
    pass "T2: detail names both paths and does not advise mv"
else
    fail "T2: detail did not name both paths without an mv command: $WORKTREE_INUSE_DETAIL"
fi
rm -rf "$t2_dir.worktree-inuse-probe"

case "$(uname -s)" in
    Linux)
        wait_cwd() {
            local pid="$1" want="$2" tries=0
            while [ "$(readlink -f "/proc/$pid/cwd" 2>/dev/null)" != "$want" ] && [ "$tries" -lt 50 ]; do  # gnu-ok: this whole T6-T10 block is uname-gated to Linux, where /proc exists and readlink -f is coreutils' own
                sleep 0.1
                tries=$((tries + 1))
            done
            [ "$(readlink -f "/proc/$pid/cwd" 2>/dev/null)" = "$want" ]  # gnu-ok: same Linux-only gate as the loop above
        }

        t6_dir="$TMPDIR_ROOT/t6-wt"
        mkdir -p "$t6_dir/sub"
        touch "$t6_dir/.git"
        # shellcheck disable=SC2016  # $1 is the CHILD bash's own positional arg (set via the trailing `_ "$t6_dir/sub"`), not meant to expand in this shell
        setsid nohup bash -c 'cd "$1" || exit 1; sleep 30' _ "$t6_dir/sub" >/dev/null 2>&1 &
        T6_HOLDER=$!
        if ! wait_cwd "$T6_HOLDER" "$(cd "$t6_dir/sub" 2>/dev/null && pwd -P)"; then
            fail "T6: the holder never anchored its cwd -- control not established"
        else
            if worktree_in_use "$t6_dir"; then
                pass "T6: a directory held by a live process cwd is reported in-use (rc 0)"
            else
                fail "T6: a directory held by a live process cwd was NOT reported in-use"
            fi
            if [ "$WORKTREE_INUSE_RESULT" = "in-use-confirmed" ]; then
                pass "T6: result is in-use-confirmed"
            else
                fail "T6: result was '$WORKTREE_INUSE_RESULT', expected in-use-confirmed"
            fi
            if grepq "$WORKTREE_INUSE_DETAIL" -F "$T6_HOLDER"; then
                pass "T6: detail names the holder pid"
            else
                fail "T6: detail did not name pid $T6_HOLDER: $WORKTREE_INUSE_DETAIL"
            fi
            if grepq "$WORKTREE_INUSE_DETAIL" -F "(sleep"; then
                pass "T6: detail names the holder command"
            else
                fail "T6: detail did not name the holder command (sleep): $WORKTREE_INUSE_DETAIL"
            fi
            if [ -d "$t6_dir" ]; then
                pass "T6: the held directory survives the probe (no rename was attempted)"
            else
                fail "T6: the held directory is gone after the probe"
            fi
        fi
        kill "$T6_HOLDER" 2>/dev/null
        wait "$T6_HOLDER" 2>/dev/null

        t7_dir="$TMPDIR_ROOT/t7-wt"
        mkdir -p "$t7_dir"
        touch "$t7_dir/.git"
        if worktree_in_use "$t7_dir"; then
            fail "T7: an unheld directory was reported in-use"
        else
            pass "T7: an unheld directory is reported free (rc 1)"
        fi

        t8_dir="$TMPDIR_ROOT/t8-wt"
        t8_sibling="${t8_dir}-sibling"
        mkdir -p "$t8_dir" "$t8_sibling"
        touch "$t8_dir/.git"
        # shellcheck disable=SC2016  # $1 is the CHILD bash's own positional arg (set via the trailing `_ "$t8_sibling"`), not meant to expand in this shell
        setsid nohup bash -c 'cd "$1" || exit 1; sleep 30' _ "$t8_sibling" >/dev/null 2>&1 &
        T8_HOLDER=$!
        if ! wait_cwd "$T8_HOLDER" "$(cd "$t8_sibling" 2>/dev/null && pwd -P)"; then
            fail "T8: the holder never anchored its cwd -- control not established"
        else
            if worktree_in_use "$t8_dir"; then
                fail "T8: a holder in a SIBLING path was reported in-use -- boundary broken"
            else
                pass "T8: a holder in a sibling path sharing a prefix is reported free (rc 1) -- boundary respected"
            fi
        fi
        kill "$T8_HOLDER" 2>/dev/null
        wait "$T8_HOLDER" 2>/dev/null

        t9_dir="$TMPDIR_ROOT/t9-wt"
        mkdir -p "$t9_dir"
        touch "$t9_dir/.git"
        t9_out=$(cd "$t9_dir" && worktree_in_use "$t9_dir"; echo "rc=$?"; echo "RESULT=$WORKTREE_INUSE_RESULT"; echo "DETAIL=$WORKTREE_INUSE_DETAIL")
        if grepq "$t9_out" -F "rc=1"; then
            pass "T9: the calling process's own cwd inside the worktree is reported prunable (rc 1) -- own ancestry excluded"
        else
            fail "T9: own-cwd-inside case was not reported prunable: $t9_out"
        fi
        if grepq "$t9_out" -Fx "RESULT="; then
            pass "T9: no RESULT tag set for the own-ancestry free path"
        else
            fail "T9: expected an EMPTY RESULT (the ordinary free-to-remove path never sets one): $t9_out"
        fi

        t10_dir="$TMPDIR_ROOT/t10-wt"
        t10_elsewhere="$TMPDIR_ROOT"
        mkdir -p "$t10_dir"
        touch "$t10_dir/.git"
        t10_out=$(
            cd "$t10_dir" || exit 1
            bash -c '
                cd "$1" || exit 1
                # shellcheck source=scripts/lib/worktree-inuse.sh
                # shellcheck disable=SC1091
                . "$2"
                worktree_in_use "$3"
                echo "rc=$?"; echo "RESULT=$WORKTREE_INUSE_RESULT"; echo "DETAIL=$WORKTREE_INUSE_DETAIL"
            ' _ "$t10_elsewhere" "$WT_INUSE_LIB" "$t10_dir" &
            t10_child=$!
            wait "$t10_child"
        )
        if grepq "$t10_out" -F "rc=1"; then
            pass "T10: a PARENT process's cwd inside the tree is reported prunable (rc 1) -- ancestry walk, not just self"
        else
            fail "T10: parent-in-tree case was not reported prunable: $t10_out"
        fi
        if grepq "$t10_out" -Fx "RESULT="; then
            pass "T10: no RESULT tag set for the parent-ancestry free path"
        else
            fail "T10: expected an EMPTY RESULT: $t10_out"
        fi

        t11_root="$TMPDIR_ROOT/t11-root"
        mkdir -p "$t11_root/real/wt/sub"
        touch "$t11_root/real/wt/.git"
        ln -s "$t11_root/real" "$t11_root/link"
        # shellcheck disable=SC2016  # $1 is the CHILD bash's own positional arg (set via the trailing `_ "$t11_root/link/wt/sub"`), not meant to expand in this shell
        setsid nohup bash -c 'cd "$1" || exit 1; sleep 30' _ "$t11_root/link/wt/sub" >/dev/null 2>&1 &
        T11_HOLDER=$!
        if ! wait_cwd "$T11_HOLDER" "$(cd "$t11_root/real/wt/sub" 2>/dev/null && pwd -P)"; then
            fail "T11: the holder never anchored its cwd -- control not established"
        else
            if worktree_in_use "$t11_root/link/wt"; then
                pass "T11: a symlink-addressed worktree held by a live process is reported in-use (rc 0)"
            else
                fail "T11: a symlink-addressed worktree held by a live process was NOT reported in-use -- logical/physical path mismatch"
            fi
            if [ "$WORKTREE_INUSE_RESULT" = "in-use-confirmed" ]; then
                pass "T11: result is in-use-confirmed"
            else
                fail "T11: result was '$WORKTREE_INUSE_RESULT', expected in-use-confirmed"
            fi
            if grepq "$WORKTREE_INUSE_DETAIL" -F "$T11_HOLDER"; then
                pass "T11: detail names the holder pid"
            else
                fail "T11: detail did not name pid $T11_HOLDER: $WORKTREE_INUSE_DETAIL"
            fi
        fi
        kill "$T11_HOLDER" 2>/dev/null
        wait "$T11_HOLDER" 2>/dev/null

        t19_root="$TMPDIR_ROOT/t19"
        t19_real="$t19_root/real/wt"
        mkdir -p "$t19_real/sub" "$t19_root/w"
        touch "$t19_real/.git"
        ln -s "$t19_root/real" "$t19_root/link"
        t19_log="$t19_root/starts"
        for t19_prog in readlink find sort cat tr cut awk grep mv; do
            t19_bin="$(command -v "$t19_prog" 2>/dev/null)" || continue
            printf '#!%s\nprintf "%%s\\n" %s >> "%s"\nexec %s "$@"\n' "$BASH" "$t19_prog" "$t19_log" "$t19_bin" > "$t19_root/w/$t19_prog"
            chmod +x "$t19_root/w/$t19_prog"
        done
        t19_table() {
            local root="$1" i
            for i in $(seq 1 "$2"); do
                mkdir -p "$root/$((5000 + i))"
                ln -s "/nonexistent/t19/$i" "$root/$((5000 + i))/cwd"
            done
        }
        t19_run() {
            (
                PATH="$t19_root/w:$PATH"
                WORKTREE_INUSE_PROC="$1" worktree_in_use "$2"
                printf '%s|%s|%s\n' "$?" "$WORKTREE_INUSE_RESULT" "$WORKTREE_INUSE_DETAIL"
            )
        }
        t19_n() { grep -c "^$1\$" "$t19_log" || true; }

        t19_table "$t19_root/p3" 3
        t19_table "$t19_root/p80" 80
        : > "$t19_log"
        t19_a="$(t19_run "$t19_root/p3" "$t19_root/link/wt")"
        t19_r3="$(t19_n readlink)"; t19_n3="$(t19_n find)"
        : > "$t19_log"
        t19_b="$(t19_run "$t19_root/p80" "$t19_root/link/wt")"
        t19_r80="$(t19_n readlink)"; t19_n80="$(t19_n find)"
        if [ "$t19_r3" -eq "$t19_r80" ] && [ "$t19_n3" -eq "$t19_n80" ]; then
            pass "T19: readlink starts $t19_r3 and find starts $t19_n3 for 3 and for 80 processes"
        else
            fail "T19: starts grow with the process table: readlink $t19_r3 then $t19_r80, find $t19_n3 then $t19_n80"
        fi
        case "$t19_a$t19_b" in
            "1||1||") pass "T19: no holder in either table -> free (rc 1)" ;;
            *) fail "T19: expected free for both tables, got '$t19_a' and '$t19_b'" ;;
        esac

        t19_table "$t19_root/ph" 5
        mkdir -p "$t19_root/ph/99" "$t19_root/ph/100"
        t19_phys="$(cd "$t19_real" 2>/dev/null && pwd -P)"
        ln -s "$t19_phys/sub" "$t19_root/ph/99/cwd"
        ln -s "$t19_phys" "$t19_root/ph/100/cwd"
        printf 'sleep\0 30\0' > "$t19_root/ph/99/cmdline"
        printf 'tail\0-f\0' > "$t19_root/ph/100/cmdline"
        : > "$t19_log"
        t19_h="$(t19_run "$t19_root/ph" "$t19_root/link/wt")"
        case "$t19_h" in
            "0|in-use-confirmed|Process 100 has its working directory at '$t19_phys', inside '$t19_root/link/wt'"*"Holder command: (tail -f )."*)
                pass "T19: a holder reached through a symlinked path is named, the lower pid in string order first" ;;
            *) fail "T19: holder answer changed: $t19_h" ;;
        esac
        t19_c="$(t19_n readlink)"
        if [ "$t19_c" -eq 0 ]; then pass "T19: the scan itself starts no readlink"; else fail "T19: readlink started $t19_c times"; fi
        t19_nl="$t19_root/nl/a
b"
        mkdir -p "$t19_nl"
        touch "$t19_nl/.git"
        t19_table "$t19_root/pn" 3
        mkdir -p "$t19_root/pn/101"
        ln -s "$(cd "$t19_nl" && pwd -P)" "$t19_root/pn/101/cwd"
        printf 'tail\0-f\0' > "$t19_root/pn/101/cmdline"
        t19_h="$(t19_run "$t19_root/pn" "$t19_nl")"
        case "$t19_h" in
            "0|in-use-confirmed|Process 101 "*) pass "T19: a holder whose worktree path holds a newline is found" ;;
            *) fail "T19: newline path holder missed: $t19_h" ;;
        esac
        unset -f t19_table t19_run t19_n

        unset -f wait_cwd
        ;;
    *)
        echo "  SKIP: T6-T10 — /proc-based live-holder detection is Linux-only"
        ;;
esac

mk_wt() {
    local root repo wt
    root=$(mktemp -d "$TMPDIR_ROOT/worktree-inuse-fx.XXXXXX") || return 1
    repo="$root/repo"
    git init -q --initial-branch=main "$repo" 2>/dev/null || {
        git init -q "$repo"; git -C "$repo" symbolic-ref HEAD refs/heads/main || true
    }
    git -C "$repo" config user.email t@test.com
    git -C "$repo" config user.name t
    printf 'base\n' > "$repo/README"
    git -C "$repo" add README
    git -C "$repo" commit -q -m base
    wt="$root/wt"
    git -C "$repo" worktree add -q "$wt" -b feat/wt-inuse-test >/dev/null 2>&1
    printf '%s %s\n' "$repo" "$wt"
}

read -r T4A_REPO T4A_WT <<< "$(mk_wt)"
if worktree_intact "$T4A_REPO" "$T4A_WT"; then
    pass "T4a: a whole worktree is intact"
else
    fail "T4a: a whole worktree was reported NOT intact"
fi

read -r T4D_REPO T4D_WT <<< "$(mk_wt)"
T4D_LINK="$(dirname "$T4D_WT")-link"
ln -s "$(dirname "$T4D_WT")" "$T4D_LINK"
if worktree_intact "$T4D_REPO" "$T4D_LINK/$(basename "$T4D_WT")"; then
    pass "T4d: a whole worktree reached through a symlinked path is intact"
else
    fail "T4d: a whole worktree reached through a symlinked path was reported NOT intact"
fi

read -r T4B_REPO T4B_WT <<< "$(mk_wt)"
rm -f "$T4B_WT/.git"
if worktree_intact "$T4B_REPO" "$T4B_WT"; then
    fail "T4b: a worktree missing its .git was reported intact"
else
    pass "T4b: a worktree missing its .git is NOT intact"
fi

read -r T4C_REPO T4C_WT <<< "$(mk_wt)"
rm -rf "$T4C_WT"
git -C "$T4C_REPO" worktree prune >/dev/null 2>&1
mkdir -p "$T4C_WT"
if worktree_intact "$T4C_REPO" "$T4C_WT"; then
    fail "T4c: a worktree with its admin row pruned was reported intact"
else
    pass "T4c: a worktree with its admin row pruned is NOT intact"
fi

t5_dir="$TMPDIR_ROOT/t5-wt"
mkdir -p "$t5_dir"
touch "$t5_dir/.git"
t5_mv_calls=0
# shellcheck disable=SC2329  # called by the sourced worktree_in_use(), not by this file
mv() {
    t5_mv_calls=$((t5_mv_calls + 1))
    if [ "$t5_mv_calls" -eq 2 ]; then
        mkdir -p "$2"
    fi
    command mv "$@"
}
if worktree_in_use "$t5_dir"; then
    pass "T5: a rename-back that nests the tree is reported in-use (rc 0), not free"
else
    fail "T5: a rename-back that nested the tree was reported FREE -- data-loss shape"
fi
if [ "$WORKTREE_INUSE_RESULT" = "probe-stranded" ]; then
    pass "T5: result is probe-stranded"
else
    fail "T5: result was '$WORKTREE_INUSE_RESULT', expected probe-stranded"
fi
if grepq "$WORKTREE_INUSE_DETAIL" -F "$t5_dir" \
    && grepq "$WORKTREE_INUSE_DETAIL" -F "$t5_dir.worktree-inuse-probe" \
    && ! grepq "$WORKTREE_INUSE_DETAIL" -F "mv '" \
    && ! grepq "$WORKTREE_INUSE_DETAIL" -F "rm '"; then
    pass "T5: detail names both paths and contains no mv/rm command"
else
    fail "T5: detail did not name both paths without an mv/rm command: $WORKTREE_INUSE_DETAIL"
fi
unset -f mv

# shellcheck disable=SC2016  # the child shell expands these, not this one
sig_child='
. "$1" # read-sink-ok: the library path under test, passed by this suite
n=0
sig=$3
mv() {
    command mv "$@"
    n=$((n + 1))
    if [ "$n" -eq 1 ]; then kill -s "$sig" $$; fi
    return 0
}
worktree_in_use "$2"
echo "REACHED-AFTER"
'
for t12_sig in TERM INT HUP; do
    t12_dir="$TMPDIR_ROOT/t12-$t12_sig-wt"
    mkdir -p "$t12_dir"
    touch "$t12_dir/.git"
    if command -v perl >/dev/null 2>&1; then
        # shellcheck disable=SC2016  # perl's $SIG, not a shell variable
        t12_out=$(perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' "$BASH" -c "$sig_child" _ "$WT_INUSE_LIB" "$t12_dir" "$t12_sig" 2>&1)
    else
        t12_out=$("$BASH" -c "$sig_child" _ "$WT_INUSE_LIB" "$t12_dir" "$t12_sig" 2>&1)
    fi
    t12_rc=$?
    if [ -e "$t12_dir/.git" ]; then
        pass "T12: SIG$t12_sig between the renames leaves the worktree restored at its path"
    else
        fail "T12: SIG$t12_sig between the renames left the worktree missing from '$t12_dir'"
    fi
    if [ -e "$t12_dir.worktree-inuse-probe" ]; then
        fail "T12: SIG$t12_sig stranded a probe path"
        rm -rf "$t12_dir.worktree-inuse-probe"
    else
        pass "T12: SIG$t12_sig leaves no probe path behind"
    fi
    if [ "$t12_rc" -ne 0 ] && ! grepq "$t12_out" -F "REACHED-AFTER"; then
        pass "T12: SIG$t12_sig still ends the caller (rc $t12_rc), the signal is not swallowed"
    else
        fail "T12: SIG$t12_sig was swallowed (rc $t12_rc): $t12_out"
    fi
done

# shellcheck disable=SC2016  # the child shell expands these, not this one
trap_child='
. "$1" # read-sink-ok: the library path under test, passed by this suite
if [ "$3" = "with" ]; then
    trap "echo exit-trap" EXIT
    trap "echo term-trap" TERM
    trap "echo int-trap" INT
    trap "echo hup-trap" HUP
fi
before=$(trap -p EXIT INT TERM HUP)
worktree_in_use "$2"
rc=$?
after=$(trap -p EXIT INT TERM HUP)
if [ "$before" = "$after" ]; then echo "TRAPS-SAME rc=$rc"; else echo "TRAPS-CHANGED"; printf "%s\n--\n%s\n" "$before" "$after"; fi
if [ "$3" = "with" ]; then trap - EXIT; fi
'
for t13_mode in with without; do
    t13_dir="$TMPDIR_ROOT/t13-$t13_mode-wt"
    mkdir -p "$t13_dir"
    touch "$t13_dir/.git"
    t13_out=$("$BASH" -c "$trap_child" _ "$WT_INUSE_LIB" "$t13_dir" "$t13_mode" 2>&1)
    if grepq "$t13_out" -Fx "TRAPS-SAME rc=1"; then
        pass "T13: the caller's EXIT/INT/TERM/HUP traps ($t13_mode) are unchanged after a clean return"
    else
        fail "T13: the caller's traps ($t13_mode) changed across worktree_in_use: $t13_out"
    fi
done

case "$(uname -s)" in
    Darwin)
        t14_dir="$TMPDIR_ROOT/t14-wt"
        mkdir -p "$t14_dir"
        touch "$t14_dir/.git"
        t14_lsof="$TMPDIR_ROOT/t14-lsof-holder"
        printf '#!%s\nprintf "p%%s\\n" 4242\nexit 0\n' "$BASH" > "$t14_lsof"
        chmod +x "$t14_lsof"
        if WORKTREE_INUSE_LSOF="$t14_lsof" worktree_in_use "$t14_dir" 2>/dev/null \
            && [ "$WORKTREE_INUSE_RESULT" = "in-use-confirmed" ] \
            && grepq "$WORKTREE_INUSE_DETAIL" -F "4242" \
            && [ -e "$t14_dir/.git" ] && [ ! -e "$t14_dir.worktree-inuse-probe" ]; then
            pass "T14: lsof naming a holder is reported in-use-confirmed and nothing is renamed"
        else
            fail "T14: lsof holder not reported (result '$WORKTREE_INUSE_RESULT'): $WORKTREE_INUSE_DETAIL"
        fi

        t14_hang="$TMPDIR_ROOT/t14-lsof-hang"
        printf '#!%s\ntrap "" TERM\nexec sleep 30\n' "$BASH" > "$t14_hang"
        chmod +x "$t14_hang"
        t14_start=$SECONDS
        WORKTREE_INUSE_LSOF="$t14_hang" WORKTREE_INUSE_LSOF_TIMEOUT=1 worktree_in_use "$t14_dir" 2>/dev/null
        t14_rc=$?
        if [ "$t14_rc" -eq 1 ] && [ $((SECONDS - t14_start)) -lt 10 ] && [ -e "$t14_dir/.git" ] && [ ! -e "$t14_dir.worktree-inuse-probe" ]; then
            pass "T14: a hung lsof is cut off and the rename probe still answers (free, rc 1)"
        else
            fail "T14: a hung lsof was not bounded (rc $t14_rc, $((SECONDS - t14_start))s)"
        fi

        t14_none="$TMPDIR_ROOT/t14-lsof-clean"
        printf '#!%s\nexit 1\n' "$BASH" > "$t14_none"
        chmod +x "$t14_none"
        WORKTREE_INUSE_LSOF="$t14_none" worktree_in_use "$t14_dir" 2>/dev/null
        if [ "$?" -eq 1 ]; then
            pass "T14: lsof answering with no holder falls through to the rename probe (free, rc 1)"
        else
            fail "T14: a clean lsof answer was not treated as free"
        fi
        if [ "$WORKTREE_INUSE_UNSURE" = 1 ]; then
            pass "T14: an lsof that lists not even this shell is marked as no answer"
        else
            fail "T14: an empty lsof answer passed as a proof that nobody is inside"
        fi
        t14_part="$TMPDIR_ROOT/t14-lsof-part"
        printf '#!%s\necho p%s\necho "lsof: WARNING: cannot open a directory" >&2\nexit 1\n' "$BASH" "$$" > "$t14_part"
        chmod +x "$t14_part"
        WORKTREE_INUSE_LSOF="$t14_part" worktree_in_use "$t14_dir" 2>/dev/null
        if [ "$?" -eq 1 ] && [ "$WORKTREE_INUSE_UNSURE" = 1 ]; then
            pass "T14: an lsof that lists this shell but could not look everywhere is marked as no answer"
        else
            fail "T14: a partial lsof answer passed as a proof that nobody is inside"
        fi
        printf '#!%s\necho p%s\necho p%s\nexit 1\n' "$BASH" "$$" "$PPID" > "$t14_part"
        WORKTREE_INUSE_LSOF="$t14_part" worktree_in_use "$t14_dir" 2>/dev/null
        if [ "$?" -eq 1 ] && [ "$WORKTREE_INUSE_UNSURE" = 1 ]; then
            pass "T14: a parent process inside the folder is not counted as nobody"
        else
            fail "T14: a parent process inside the folder went unnoticed"
        fi
        WORKTREE_INUSE_LSOF_TIMEOUT=60 worktree_in_use "$t14_dir" 2>/dev/null
        t14_rc=$?
        if [ "$t14_rc" -eq 1 ] && [ -z "$WORKTREE_INUSE_UNSURE" ]; then
            pass "T14: the real lsof says for certain that a free folder is free"
        else
            fail "T14: the real lsof was not sure about a free folder (rc $t14_rc, unsure '$WORKTREE_INUSE_UNSURE')"
        fi
        ;;
    *)
        echo "  SKIP: T14 — the lsof pre-check is Darwin-only"
        ;;
esac

case "$(uname -s)" in
    Linux)
        # shellcheck disable=SC2016  # these are LITERAL text of the library's own gate line, matched verbatim against the file below -- not meant to expand here
        rc1_gate='    if [ "$(uname -s 2>/dev/null)" = "Linux" ] && [ -d /proc/self ]; then'
        # shellcheck disable=SC2016  # same as above -- literal text, not meant to expand here
        rc1_neutered='    if false && [ "$(uname -s 2>/dev/null)" = "Linux" ] && [ -d /proc/self ]; then'
        rc1_dir=$(mktemp -d "${TMPDIR:-/tmp}/worktree-inuse-rc1.XXXXXX")
        if [ -z "$rc1_dir" ] || [ ! -d "$rc1_dir" ]; then
            fail "RC-1 setup: mktemp -d produced no mutant sandbox — refusing to build fixture paths on an empty root"
        else
            rc1_mutant="$rc1_dir/worktree-inuse.mutant.sh"
            awk -v line="$rc1_gate" -v repl="$rc1_neutered" \
                '$0==line{print repl; next}{print}' "$WT_INUSE_LIB" > "$rc1_mutant"
            rc1_pre=$(grep -Fc -- "$rc1_gate" "$WT_INUSE_LIB")
            rc1_post=$(grep -Fc -- "$rc1_gate" "$rc1_mutant")
            rc1_diff=$(diff "$WT_INUSE_LIB" "$rc1_mutant" | grep -c '^[<>]')
            if [ "$rc1_pre" -eq 1 ] && [ "$rc1_post" -eq 0 ] && [ "$rc1_diff" -eq 2 ]; then
                rc1_wt="$rc1_dir/rc1-wt"
                mkdir -p "$rc1_wt/sub"
                touch "$rc1_wt/.git"
                # shellcheck disable=SC2016  # $1 is the CHILD bash's own positional arg (set via the trailing `_ "$rc1_wt/sub"`), not meant to expand in this shell
                setsid nohup bash -c 'cd "$1" || exit 1; sleep 30' _ "$rc1_wt/sub" >/dev/null 2>&1 &
                RC1_HOLDER=$!
                rc1_want=$(cd "$rc1_wt/sub" 2>/dev/null && pwd -P)
                rc1_tries=0
                while [ "$(readlink -f "/proc/$RC1_HOLDER/cwd" 2>/dev/null)" != "$rc1_want" ] && [ "$rc1_tries" -lt 50 ]; do  # gnu-ok: RC-1 is inside the same Linux-only case arm; /proc and readlink -f are guaranteed there
                    sleep 0.1
                    rc1_tries=$((rc1_tries + 1))
                done
                if [ "$(readlink -f "/proc/$RC1_HOLDER/cwd" 2>/dev/null)" != "$rc1_want" ]; then  # gnu-ok: same Linux-only gate as the loop above
                    fail "RC-1: the holder never anchored its cwd -- control not established"
                else
                    rc1_out=$(
                        # shellcheck source=scripts/lib/worktree-inuse.sh
                        # shellcheck disable=SC1090,SC1091
                        . "$rc1_mutant"
                        worktree_in_use "$rc1_wt"
                        echo "rc=$?"
                        echo "RESULT=$WORKTREE_INUSE_RESULT"
                    )
                    if grepq "$rc1_out" -Fx "rc=1"; then
                        pass "RC-1 RED confirmed: with the /proc arm reverted the SAME held fixture reports FREE (rc 1) — the pre-fix answer T6 exists to overturn, so T6 is not vacuously true"
                    elif grepq "$rc1_out" -Fx "rc=0"; then
                        fail "RC-1: the mutant STILL reported in-use ($rc1_out) — T6 is not proving what it claims; something other than the /proc arm answers here"
                    else
                        fail "RC-1: the mutant produced no usable rc ($rc1_out) — proves nothing"
                    fi
                fi
                kill "$RC1_HOLDER" 2>/dev/null
                wait "$RC1_HOLDER" 2>/dev/null
            else
                fail "RC-1 setup: mutation of the /proc arm gate was not reproduced cleanly (pre=$rc1_pre post=$rc1_post diff_lines=$rc1_diff)"
            fi
            rm -rf "$rc1_dir"
        fi
        ;;
    *)
        echo "  SKIP: RC-1 — the /proc arm it reverts is Linux-only"
        ;;
esac

ro_dir="$TMPDIR_ROOT/ro-wt"
mkdir -p "$ro_dir"
touch "$ro_dir/.git"
ro_parent_before=$(stat -c '%i %y' "$TMPDIR_ROOT" 2>/dev/null || stat -f '%i %m' "$TMPDIR_ROOT")
ro_dir_before=$(stat -c '%i %y %z' "$ro_dir" 2>/dev/null || stat -f '%i %m %c' "$ro_dir")
if WORKTREE_INUSE_READONLY=1 worktree_in_use "$ro_dir"; then
    fail "RO: a free directory was reported in-use in read-only mode"
else
    pass "RO: a free directory is reported free in read-only mode (rc 1)"
fi
ro_parent_after=$(stat -c '%i %y' "$TMPDIR_ROOT" 2>/dev/null || stat -f '%i %m' "$TMPDIR_ROOT")
ro_dir_after=$(stat -c '%i %y %z' "$ro_dir" 2>/dev/null || stat -f '%i %m %c' "$ro_dir")
if [ "$ro_parent_before" = "$ro_parent_after" ] && [ "$ro_dir_before" = "$ro_dir_after" ]; then
    pass "RO: read-only mode renamed nothing (parent mtime, dir inode/mtime/ctime unchanged)"
else
    fail "RO: read-only mode touched the directory (parent '$ro_parent_before' -> '$ro_parent_after'; dir '$ro_dir_before' -> '$ro_dir_after')"
fi

ko_dir="$TMPDIR_ROOT/ko-wt"
mkdir -p "$ko_dir/.scratch" "$TMPDIR_ROOT/ko-home"
git init -q "$ko_dir" || { echo "FAIL: KO setup: git init" >&2; exit 1; }
mkdir -p "$ko_dir/.git/info"
printf '.scratch/\n' >> "$ko_dir/.git/info/exclude"
printf 'n\n' > "$ko_dir/.scratch/n"
ko_run() (
    unset T3_USERDATA T3CODE_HOME
    export HOME="$TMPDIR_ROOT/ko-home" WORKER_SESSION_SCRATCH_OK=1
    # shellcheck source=scripts/lib/worktree-inuse.sh
    # shellcheck disable=SC1091
    . "$WT_INUSE_LIB" || exit 1
    "$@" 2>&1
    rc=$?
    echo "rc=$rc reason=$WORKTREE_KEEP_REASON"
)
ko_out=$(ko_run worktree_keep_reason "$ko_dir")
if [ "$ko_out" = "rc=0 reason=ignored files that may be user data, first: .scratch/" ]; then
    pass "KO: WORKER_SESSION_SCRATCH_OK=1 from outside does not loosen worktree_keep_reason"
else
    fail "KO: WORKER_SESSION_SCRATCH_OK=1 from outside changed worktree_keep_reason: $ko_out"
fi
ko_out=$(ko_run is_ignorable_ignored_stray .himmel-scratch/gate-e2e/n)
if [ "$ko_out" = "rc=1 reason=" ]; then
    pass "KO: WORKER_SESSION_SCRATCH_OK=1 from outside does not make a scratch file ignorable"
else
    fail "KO: WORKER_SESSION_SCRATCH_OK=1 from outside changed is_ignorable_ignored_stray: $ko_out"
fi
ko_out=$(ko_run is_ignorable_ignored_stray .himmel-scratch/gate-e2e/n 1)
if [ "$ko_out" = "rc=0 reason=" ]; then
    pass "KO: a caller that passes 1 still gets a scratch file as ignorable"
else
    fail "KO: a caller that passes 1 does not get a scratch file as ignorable: $ko_out"
fi

if [ "$(uname -s)" = Linux ]; then
    fo_dir="$TMPDIR_ROOT/open-files"
    mkdir -p "$fo_dir/used[1]" "$fo_dir/free" "$fo_dir/no-proc"
    fo_answer() { WORKTREE_INUSE_PROC="$1" worktree_file_open "$2" && echo open || echo free; }
    exec 7> "$fo_dir/used[1]/log"
    fo_out="$(fo_answer /proc "$fo_dir/used[1]") $(fo_answer /proc "$fo_dir/free") $(fo_answer "$fo_dir/no-proc" "$fo_dir/free")"
    exec 7>&-
    if [ "$fo_out" = "open free open" ]; then
        pass "open files: a folder counts as free only when the look at the running programs worked"
    else
        fail "open files: used, free and no look gave: $fo_out"
    fi
fi

cleanup_without_home() {
    local f
    for f in "$@"; do
        awk -v file="${f##*/}" '
            function fixture_path(value) {
                return value ~ /^"\$[a-zA-Z_][a-zA-Z_0-9]*(\/[a-zA-Z_0-9-]+)*";?$/ &&
                    value !~ /^"\$(HOME|TMPDIR|HIMMEL_WORKTREE_LOG_DIR)["\/]/
            }
            BEGIN {
                paths = split("HOME TMPDIR HIMMEL_WORKTREE_LOG_DIR", path)
                overrides = split("T3CODE_HOME T3_USERDATA CLAUDE_CONFIG_DIR HIMMEL_INSTALLED_PLUGINS_JSON", override)
            }
            /^[[:space:]]*(#|echo |printf )/ { next }
            /^[[:space:]]*[A-Z_]+="\$SCRIPT_DIR\/worktree\.sh"/ {
                script = $1
                sub(/=.*/, "", script)
            }
            /bash "[^"]*\/worktree\.sh" prune/ ||
            (script && (index($0, "\"$" script "\" prune") || index($0, "\"$" script "\" \"$@\""))) {
                for (i = 1; i <= paths; i++)
                    if (!exported[path[i]]) print file ": " path[i]
                for (i = 1; i <= overrides; i++)
                    if (!cleared[override[i]]) print file ": " override[i]
                exit
            }
            $1 == "export" || $1 == "unset" {
                for (i = 2; i <= NF; i++) {
                    if ($i ~ /^#/) break
                    if ($1 == "unset") {
                        cleared[$i] = 1
                        delete exported[$i]
                    } else if (split($i, pair, "=") > 1) {
                        exported[pair[1]] = fixture_path(pair[2])
                    }
                }
            }
        ' "$f" || printf '%s (not read)\n' "${f##*/}"
    done
}
hm_dir="$TMPDIR_ROOT/own-home"
mkdir -p "$hm_dir"
hm_call="bash \"\$S/worktree.sh\" prune"
hm_paths="export HOME=\"\$T/home\" TMPDIR=\"\$T/tmp\" HIMMEL_WORKTREE_LOG_DIR=\"\$T/logs\""
hm_unset='unset T3CODE_HOME T3_USERDATA CLAUDE_CONFIG_DIR HIMMEL_INSTALLED_PLUGINS_JSON'
printf '%s\n' "$hm_unset" "export HOME=\"\${HOME:-\$T/home}\" TMPDIR=\"\$TMPDIR\" HIMMEL_WORKTREE_LOG_DIR=\"\$HIMMEL_WORKTREE_LOG_DIR\"" "$hm_call" > "$hm_dir/test-defaults.sh"
printf '%s\n' "$hm_unset" "$hm_call" > "$hm_dir/test-forgets.sh"
printf '%s\n' "$hm_paths" "$hm_call" > "$hm_dir/test-inherits.sh"
printf '%s\n' "$hm_unset" "$hm_call" "$hm_paths" > "$hm_dir/test-late.sh"
printf "echo '%s'\n" "$hm_call" > "$hm_dir/test-mentions.sh"
printf '%s\n' "$hm_unset" "export HOME=\"\$T/home\"" "$hm_call" > "$hm_dir/test-no-log-folder.sh"
printf '%s\n' "$hm_unset" "export T3CODE_HOME=\"\$T/t3\" HIMMEL_WORKTREE_LOG_DIR=\"\$T/logs\"" "$hm_call" > "$hm_dir/test-other-home.sh"
printf '%s\n' "WT=\"\$SCRIPT_DIR/worktree.sh\"" "bash \"\$WT\" pr-cache" > "$hm_dir/test-read-only.sh"
printf '%s\n' "$hm_paths" "$hm_unset" "$hm_call" > "$hm_dir/test-remembers.sh"
printf '%s\n' "WT=\"\$SCRIPT_DIR/worktree.sh\"" "$hm_unset" "bash \"\$WT\" prune" "$hm_paths" > "$hm_dir/test-variable.sh"
hm_out=$(cleanup_without_home "$hm_dir"/test-*.sh "$hm_dir/test-absent.sh" 2>/dev/null)
hm_expected=$(cat <<'EOF'
test-defaults.sh: HOME
test-defaults.sh: TMPDIR
test-defaults.sh: HIMMEL_WORKTREE_LOG_DIR
test-forgets.sh: HOME
test-forgets.sh: TMPDIR
test-forgets.sh: HIMMEL_WORKTREE_LOG_DIR
test-inherits.sh: T3CODE_HOME
test-inherits.sh: T3_USERDATA
test-inherits.sh: CLAUDE_CONFIG_DIR
test-inherits.sh: HIMMEL_INSTALLED_PLUGINS_JSON
test-late.sh: HOME
test-late.sh: TMPDIR
test-late.sh: HIMMEL_WORKTREE_LOG_DIR
test-no-log-folder.sh: TMPDIR
test-no-log-folder.sh: HIMMEL_WORKTREE_LOG_DIR
test-other-home.sh: HOME
test-other-home.sh: TMPDIR
test-variable.sh: HOME
test-variable.sh: TMPDIR
test-variable.sh: HIMMEL_WORKTREE_LOG_DIR
test-absent.sh (not read)
EOF
)
if [ "$hm_out" = "$hm_expected" ]; then
    pass "HOME: the check names missing or late setup and inherited paths, and ignores a printed command"
else
    fail "HOME: the check named: $hm_out"
fi
hm_files=()
while IFS= read -r hm_f; do
    hm_files+=("$SCRIPT_DIR/../../$hm_f")
done < <(git -C "$SCRIPT_DIR/../.." ls-files -- '*test-*.sh')
hm_out=$(cleanup_without_home ${hm_files[@]+"${hm_files[@]}"})
if [ "${#hm_files[@]}" -gt 0 ] && [ -z "$hm_out" ]; then
    pass "HOME: fixture paths precede the first recognized cleanup command, including in helper definitions"
else
    fail "HOME: ${#hm_files[@]} suites read, without a home, temp folder or log folder of their own: $hm_out"
fi

echo ""
echo "Results: $_pass passed, $_fail failed"
[ "$_fail" -eq 0 ]
