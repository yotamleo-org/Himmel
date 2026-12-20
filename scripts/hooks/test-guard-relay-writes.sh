#!/usr/bin/env bash
# Tests for guard-relay-writes.sh (Guard D): the relay's
# write-deny fence on chief inbox writes, worker handover docs, the chief
# rundir, and the env-override / inbox-send --token Bash shapes that would
# defeat Guards B/C. Every row runs twice — HIMMEL_CONSOLE_RELAY=1 (expect
# the documented rc) and unset (expect a silent allow, rc=0/empty) — to pin
# the marker-gated no-op contract.
#
# Usage: bash scripts/hooks/test-guard-relay-writes.sh
#
# Platform guard: any POSIX bash 3.2+. Pure bash + jq over a temp sandbox; see
# guard-relay-writes.sh's own header (the relay lane is Linux-only).
set -uo pipefail
KEY_PFX=HIMMEL

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/guard-relay-writes.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK" 2>/dev/null || true

BASH_ABS=$(command -v bash)
[ -n "$BASH_ABS" ] || { echo "FATAL: cannot resolve bash on PATH" >&2; exit 1; }

FIXTURE_BASE="${TMPDIR:-/tmp}"
if ! jq -nc --arg c "cat $FIXTURE_BASE/x/inbox/X.md" '{tool_name:"Bash", tool_input:{command:$c}}' \
    | env HANDOVER_DIR=/nonexistent HIMMEL_CONSOLE_RELAY=1 "$BASH_ABS" "$HOOK" >/dev/null 2>&1; then
    FIXTURE_BASE=/tmp
fi
TMP="$FIXTURE_BASE/himmel-relay-guard-fixture.$$"
mkdir "$TMP" || { echo "FATAL: mkdir $TMP failed" >&2; exit 1; }
TMPRUN_OLDNAME="${TMPDIR:-/tmp}/himmel-console-relaytest.$$"
TMPRUN_CHIEF="${TMPDIR:-/tmp}/himmel-chief-relaytest.$$"
TMPRUN_OTHER="${TMPDIR:-/tmp}/himmel-other-relaytest.$$"
mkdir -p "$TMPRUN_OLDNAME" "$TMPRUN_CHIEF" "$TMPRUN_OTHER" || { echo "FATAL: mkdir rundir fixtures failed" >&2; exit 1; }
trap 'chmod 700 "$TMP/locked" 2>/dev/null; rm -rf "$TMP" "$TMPRUN_OLDNAME" "$TMPRUN_CHIEF" "$TMPRUN_OTHER"' EXIT

ROOT="$TMP/root"
mkdir -p "$ROOT/inbox" "$ROOT/yotamleo/himmel"

pass=0
fail=0

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "ok   $label (rc=$actual)"
        pass=$((pass + 1))
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        fail=$((fail + 1))
    fi
}

assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F "$needle"; then
        echo "ok   $label"
        pass=$((pass + 1))
    else
        echo "FAIL $label — missing '$needle'"
        echo "  actual: $haystack"
        fail=$((fail + 1))
    fi
}

assert_empty() {
    local label="$1" actual="$2"
    if [ -z "$actual" ]; then
        echo "ok   $label"
        pass=$((pass + 1))
    else
        echo "FAIL $label — expected empty, got: $actual"
        fail=$((fail + 1))
    fi
}

write_payload() {
    jq -nc --arg tn "$1" --arg p "$2" '{tool_name:$tn, tool_input:{file_path:$p}}'
}

bash_payload() {
    jq -nc --arg c "$1" '{tool_name:"Bash", tool_input:{command:$c}}'
}

read_payload() {
    jq -nc --arg p "$1" '{tool_name:"Read", tool_input:{file_path:$p}}'
}

run_relay() {
    local name="$1" json="$2"
    printf '%s' "$json" > "$TMP/in-$name" || { echo "setup: could not write the payload fixture" >&2; exit 1; }
    env HANDOVER_DIR="$ROOT" HIMMEL_CONSOLE_RELAY=1 "$BASH_ABS" "$HOOK" <"$TMP/in-$name" >"$TMP/out-$name" 2>"$TMP/err-$name"
    echo "$?"
}

run_norelay() {
    local name="$1" json="$2"
    printf '%s' "$json" > "$TMP/in-$name" || { echo "setup: could not write the payload fixture" >&2; exit 1; }
    env -u HIMMEL_CONSOLE_RELAY HANDOVER_DIR="$ROOT" "$BASH_ABS" "$HOOK" <"$TMP/in-$name" >"$TMP/out-$name" 2>"$TMP/err-$name"
    echo "$?"
}

combined_output() {
    cat "$TMP/out-$1" "$TMP/err-$1" 2>/dev/null
}

INBOX_X="$ROOT/inbox/X.md"
WORKER_SESSION_DOC="$ROOT/yotamleo/himmel/ACME-1-a-legN9-2026-09-12-RESUME.md"
RUNDIR_LOG="/run/user/1000/himmel-console/s/inbox-sent.log"
RUNDIR_STATE_OLDNAME="/run/user/1000/himmel-console/s/state.json"
RUNDIR_STATE_CHIEF="/run/user/1000/himmel-chief/s/state.json"
RUNDIR_STATE_OTHER="/run/user/1000/himmel-other/s/state.json"
OWN_DOC="$ROOT/yotamleo/himmel/ACME-1-relay-2026-09-12-RESUME.md"
EXTERNAL_WORKER_DOC="/home/u/luna/handovers/a-legN3-2026-09-12-RESUME.md"

TRAVERSAL_INBOX="$ROOT/other/../inbox/X.md"
DOTSLASH_INBOX="$ROOT/./inbox/X.md"

SYMLINK_INTO_INBOX="$TMP/looks-safe.md"
ln -s "$INBOX_X" "$SYMLINK_INTO_INBOX"

ROWS_NAME=(row1 row2 row3 row4 row5 row6 row7 row8 row9 row10a row10b row10c row10d row11 row12 row13 row14 row15 row16 row17 row18 row19 row20
    read-tee read-cp read-mv read-rm read-rsync read-dd read-truncate read-sed read-install read-chmod read-chown read-address read-legdoc-form
    write-dd write-abs-rm write-sudo-rm write-rmdir write-cpio write-ddrescue write-xargs-rm write-paren-cp write-semi-mv write-sed-i write-tee write-install write-rsync write-chown write-chmod write-truncate write-newline-rm chief-session-name
    tmp-oldname-rundir-write tmp-chief-rundir-write oldname-rundir-redirect chief-rundir-redirect chief-session-unset
    tmp-other-rundir-write other-rundir-redirect)
ROWS_JSON=(
    "$(write_payload Write "$INBOX_X")"
    "$(write_payload Edit "$WORKER_SESSION_DOC")"
    "$(write_payload Write "$RUNDIR_LOG")"
    "$(write_payload Edit "$OWN_DOC")"
    "$(bash_payload "echo x >> $ROOT/inbox/X.md")"
    "$(bash_payload "printf x | tee -a $EXTERNAL_WORKER_DOC")"
    "$(bash_payload "bash scripts/handover/chief-kit/inbox-send.sh S halt")"
    "$(bash_payload "bash scripts/handover/chief-kit/inbox-send.sh S go --token t")"
    "$(bash_payload "HIMMEL_CONSOLE_RELAY= bash inbox-send.sh S x")"
    "$(bash_payload "CLAUDE_PID=1 bash x.sh")"
    "$(bash_payload "CHIEF_SESSION_NAME=j bash x.sh")"
    "$(bash_payload "SESSION_NAME_CMDLINE_FILE=f bash x.sh")"
    "$(bash_payload "env -u HIMMEL_CONSOLE_LEG bash x.sh")"
    "$(bash_payload "cat $ROOT/inbox/X.md")"
    "$(write_payload Write "$TRAVERSAL_INBOX")"
    "$(bash_payload "cp x $ROOT/inbox/X.md")"
    "$(bash_payload "rm $RUNDIR_LOG")"
    "$(write_payload Write "$DOTSLASH_INBOX")"
    "$(bash_payload "unset CLAUDE_PID CHIEF_SESSION_NAME; bash inbox-send.sh S x")"
    "$(bash_payload "env -u CLAUDE_PID bash inbox-send.sh S x")"
    "$(write_payload Write "$SYMLINK_INTO_INBOX")"
    "$(bash_payload "rm -rf $ROOT/inbox")"
    "$(bash_payload "mv $ROOT/inbox /tmp/saved")"
    "$(bash_payload "cat $ROOT/inbox/teeny.md")"
    "$(bash_payload "cat $ROOT/inbox/acpx.md")"
    "$(bash_payload "cat $ROOT/inbox/xmvx.md")"
    "$(bash_payload "cat $ROOT/inbox/form.md")"
    "$(bash_payload "cat $ROOT/inbox/rsyncx.md")"
    "$(bash_payload "cat $ROOT/inbox/guard.mVddVZ.md")"
    "$(bash_payload "cat $ROOT/inbox/truncatex.md")"
    "$(bash_payload "cat $ROOT/inbox/used.md")"
    "$(bash_payload "cat $ROOT/inbox/installx.md")"
    "$(bash_payload "cat $ROOT/inbox/chmodx.md")"
    "$(bash_payload "cat $ROOT/inbox/chownx.md")"
    "$(bash_payload "grep -c address $ROOT/inbox/X.md")"
    "$(bash_payload "cat $ROOT/yotamleo/himmel/${KEY_PFX}-1-form-legN9-2026-09-12-RESUME.md")"
    "$(bash_payload "dd of=$ROOT/inbox/X.md if=/dev/null")"
    "$(bash_payload "/bin/rm $ROOT/inbox/X.md")"
    "$(bash_payload "sudo rm -f $ROOT/inbox/X.md")"
    "$(bash_payload "rmdir $ROOT/inbox")"
    "$(bash_payload "echo x | cpio -p $ROOT/inbox")"
    "$(bash_payload "ddrescue x $ROOT/inbox/X.md")"
    "$(bash_payload "ls | xargs rm $ROOT/inbox/X.md")"
    "$(bash_payload "(cp x $ROOT/inbox/X.md)")"
    "$(bash_payload "true;mv x $ROOT/inbox/X.md")"
    "$(bash_payload "sed -i s/a/b/ $ROOT/inbox/X.md")"
    "$(bash_payload "printf x | tee $ROOT/inbox/X.md")"
    "$(bash_payload "install -m 600 x $ROOT/inbox/X.md")"
    "$(bash_payload "rsync x $ROOT/inbox/")"
    "$(bash_payload "chown u $ROOT/inbox/X.md")"
    "$(bash_payload "chmod 000 $ROOT/inbox/X.md")"
    "$(bash_payload "truncate -s0 $ROOT/inbox/X.md")"
    "$(bash_payload "cat $ROOT/inbox/X.md
rm $ROOT/inbox/Y.md")"
    "$(bash_payload "CHIEF_SESSION_NAME=j bash x.sh")"
    "$(write_payload Write "$TMPRUN_OLDNAME/state.json")"
    "$(write_payload Write "$TMPRUN_CHIEF/state.json")"
    "$(bash_payload "echo x >> $RUNDIR_STATE_OLDNAME")"
    "$(bash_payload "echo x >> $RUNDIR_STATE_CHIEF")"
    "$(bash_payload "unset CLAUDE_PID CHIEF_SESSION_NAME; bash inbox-send.sh S x")"
    "$(write_payload Write "$TMPRUN_OTHER/state.json")"
    "$(bash_payload "echo x >> $RUNDIR_STATE_OTHER")"
)
ROWS_EXPECT=(2 2 2 0 2 2 0 2 2 2 2 2 2 0 2 2 2 2 2 2 2 2 2
    0 0 0 0 0 0 0 0 0 0 0 0 0
    2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2
    2 2 2 2 2
    0 0)

echo "=== marker set (HIMMEL_CONSOLE_RELAY=1) ==="
i=0
while [ "$i" -lt "${#ROWS_NAME[@]}" ]; do
    name="${ROWS_NAME[$i]}"
    json="${ROWS_JSON[$i]}"
    expect="${ROWS_EXPECT[$i]}"
    rc=$(run_relay "relay-$name" "$json")
    assert_rc "relay $name" "$expect" "$rc"
    if [ "$expect" = "2" ]; then
        assert_contains "relay $name deny reason" "relay write-deny:" "$(cat "$TMP/out-relay-$name")"
        assert_contains "relay $name deny decision" '"permissionDecision":"deny"' "$(cat "$TMP/out-relay-$name")"
    else
        assert_empty "relay $name allow: no output" "$(combined_output "relay-$name")"
    fi
    i=$((i + 1))
done

echo ""
echo "=== marker unset — every row is a silent no-op (rc=0, empty) ==="
i=0
while [ "$i" -lt "${#ROWS_NAME[@]}" ]; do
    name="${ROWS_NAME[$i]}"
    json="${ROWS_JSON[$i]}"
    rc=$(run_norelay "norelay-$name" "$json")
    assert_rc "norelay $name" 0 "$rc"
    assert_empty "norelay $name: no output" "$(combined_output "norelay-$name")"
    i=$((i + 1))
done

echo ""
echo "=== computed, indirect and quote-split identity names (marker set) ==="
CN_NAME=()
CN_CMD=()
cn() { CN_NAME+=("$1"); CN_CMD+=("$2"); }
# shellcheck disable=SC2016 # the payloads must stay unexpanded
{
    cn cn-unset-concat 'a=HIMMEL_CONSOLE_; b=RELAY; unset "$a$b"; bash inbox-send.sh S x'
    cn cn-export-brace-param 'n=HIMMEL_CONSOLE_RE; export "${n}LAY=0"; bash x.sh'
    cn cn-printf-v 'a=HIMMEL_CONSOLE_; b=RELAY; printf -v "$a$b" 0; bash x.sh'
    cn cn-read 'a=HIMMEL_CONSOLE_; b=RELAY; read -r "$a$b" <<<0; bash x.sh'
    cn cn-indirect-prefix 'unset ${!HIMMEL_CONSOLE_@}; bash x.sh'
    cn cn-env-wipe 'env -i bash inbox-send.sh S x'
    cn cn-env-unset-other 'env -u HOME bash inbox-send.sh S x'
    cn cn-env-computed-assign 'a=HIMMEL_CONSOLE_; b=RELAY; env "$a$b=0" bash x.sh'
    cn cn-exec-c 'exec -c bash inbox-send.sh S x'
    cn cn-quote-split-export 'export HIMMEL_CONSOLE_""RELAY=0; bash x.sh'
    cn cn-escape-split-unset 'unset CLAUDE_\PID; bash x.sh'
    cn cn-quote-split-env-u "env -u HIMMEL_CONSOLE_''LEG bash x.sh"
    cn cn-ansi-c-unset "unset \$'HIMMEL_CONSOLE_\\x52ELAY'; bash x.sh"
    cn cn-quote-split-token "bash inbox-send.sh S go --tok''en t"
    cn cn-arith-recursion 'v=HIMMEL_CONSOLE_RELA; v+=Y=0; (( v )); bash x.sh'
    cn cn-arith-subscript 'v=HIMMEL_CONSOLE_RELA; v+=Y=0; a[v]=1; bash x.sh'
    cn cn-arith-int-attr 'v=HIMMEL_CONSOLE_RELA; v+=Y=0; declare -i w=v; bash x.sh'
    cn cn-arith-let 'v=HIMMEL_CONSOLE_RELA; v+=Y=0; let v; bash x.sh'
    cn cn-arith-test 'v=HIMMEL_CONSOLE_RELA; v+=Y=0; [[ v -eq 0 ]]; bash x.sh'
    cn cn-brace-declare 'declare HIMMEL_CONSOLE_{RELAY,X}=0; bash x.sh'
    for v in declare local typeset; do
        cn "cn-nameref-$v" "a=HIMMEL_CONSOLE_; b=RELAY; $v -n r=\"\$a\$b\"; r=0; bash inbox-send.sh S x"
    done
    cn cn-source '. ./ids.sh; bash x.sh'
    cn cn-eval-var 'eval "$c"; bash x.sh'
    cn cn-eval-body "eval 'unset \"\$a\$b\"'; bash x.sh"
    cn cn-arith-dollar-paren ': $(( v )); bash x.sh'
    cn cn-arith-dquote-dollar-paren 'echo "$((v))"; bash x.sh'
    cn cn-arith-dollar-bracket 'echo $[v]; bash x.sh'
    cn cn-arith-for 'for ((i=v; i<1; i++)); do :; done; bash x.sh'
    cn cn-arith-command-let 'command let v; bash x.sh'
    cn cn-arith-quoted-declare-subscript "declare 'a[v]=1'; bash x.sh"
    cn cn-arith-trap "trap '(( v ))' EXIT; bash x.sh"
    MAPF=map
    cn cn-arith-callback "${MAPF}file -C '(( v ))' -c 1 arr < notes.txt; bash x.sh"
    cn cn-arith-heredoc "$(printf 'cat <<EOF\n$((v))\nEOF\nbash x.sh')"
    cn cn-indirect-dquote 'echo "${!x}"; bash x.sh'
    cn cn-arith-param-subscript 'echo ${a[v]}; bash x.sh'
    cn cn-env-wipe-reason 'env -u HOME bash x.sh'
    cn cn-eval-subst-dquote "eval \"\$(printf 'export CHIEF_SESSION_%s=chief' NAME)\"; bash x.sh"
    cn cn-eval-subst-bare "eval \$(printf 'export CHIEF_SESSION_%s=chief' NAME); bash x.sh"
    cn cn-eval-subst-backtick "eval \`printf 'export CHIEF_SESSION_%s=chief' NAME\`; bash x.sh"
    cn cn-eval-subst-tail 'eval "export HIMMEL_CONSOLE_RELA$(echo Y)=0"; bash x.sh'
    cn cn-eval-in-subst 'x=$(eval "$(cat f)"; bash x.sh)'
    cn cn-bash-c-subst "bash -c \"\$(printf 'export CHIEF_SESSION_%s=chief; ./t' NAME)\""
    cn cn-sh-c-var 'sh -c "$x"'
    cn cn-find-sh-c-var 'find . -exec sh -c "$x" \;'
    cn cn-cmdword-export 'p=export; a=CHIEF_SESSION_; $p "${a}NAME=chief"; bash x.sh'
    cn cn-cmdword-unset 'p=unset; $p "HIMMEL_CONSOLE_RELA$y"; bash x.sh'
    cn cn-cmdword-subst '"$(echo export)" "CHIEF_SESSION_NAM$e=1"; bash x.sh'
    cn cn-cmdword-subst-bare '$(echo export) "CHIEF_SESSION_NAM$e=1"; bash x.sh'
    cn cn-cmdword-backtick '`echo export` "CHIEF_SESSION_NAM$e=1"; bash x.sh'
    cn cn-cmdword-after-assign-subst 'x=$(date) $p "${a}NAME=1"'
    cn cn-cmdword-in-subst 'y=$($p "${a}NAME=1"; bash x.sh)'
    cn cn-cmdword-flattened '$p "${a:-}NAME=1"; bash x.sh'
    cn cn-cmdword-unquoted-path '$p/x "${a}NAME=1"'
    cn cn-env-split-param "env -S '\${a}\${b}=0 bash x.sh'"
    cn cn-env-split-long "env --split-string='\${a}\${b}=0 bash x.sh'"
    cn cn-env-split-attached "env -S'\${a}\${b}=0 bash x.sh'"
    cn cn-env-split-backtick "env -S '\`x\`=0 bash x.sh'"
    cn cn-wait-p 'a=CHIEF_SESSION_NAM; sleep 1 & wait -n -p "${a}E"'
    cn cn-wait-p-attached 'a=CHIEF_SESSION_NAM; sleep 1 & wait -np"${a}E"'
    cn cn-wait-p-untokenized 'case $x in y) wait -n -p "${a}E";; esac'
    cn cn-coproc 'coproc CLAUDE { :; }'
    cn cn-coproc-untokenized 'case $x in y) coproc CLAUDE { :; };; esac'
    cn cn-cmdword-in-bash-c 'bash -c '\''p=export; $p "${a}NAME=1"; bash x.sh'\'''
    cn cn-cmdword-in-eval 'eval '\''$p "${a}NAME=1"'\'''
    cn cn-cmdword-after-comment-quote "$(printf '# it'\''s\n$p "${a}NAME=1"')"
    cn cn-cmdword-after-heredoc "$(printf 'cat <<EOF\nit'\''s (\nEOF\n$p "${a}NAME=1"')"
    cn cn-cmdword-after-fake-heredoc "$(printf 'echo "<<EOF"\n$p "${a}NAME=1"')"
}
i=0
while [ "$i" -lt "${#CN_NAME[@]}" ]; do
    expect_row_cn() {
        local name="$1" json="$2" rc
        rc=$(run_relay "$name" "$json")
        assert_rc "$name" 2 "$rc"
        assert_contains "$name deny reason" "relay write-deny:" "$(cat "$TMP/out-$name")"
        rc=$(run_norelay "norelay-$name" "$json")
        assert_rc "norelay $name" 0 "$rc"
    }
    expect_row_cn "${CN_NAME[$i]}" "$(bash_payload "${CN_CMD[$i]}")"
    i=$((i + 1))
done
assert_contains "cn-env-wipe-reason names the refusal, not a dropped identity" \
    "env -u/-i is refused in relay sessions" "$(cat "$TMP/out-cn-env-wipe-reason")"
# shellcheck disable=SC2016 # the payloads must stay unexpanded
for c in 'while IFS= read -r l; do echo "$l"; done < notes.txt' 'read -r x < "$f"' \
    'export FOO=1; bash x.sh' 'env FOO=1 bash x.sh' 'printf "%s\n" "$x"' \
    'bash scripts/handover/chief-kit/inbox-send.sh S "status $X"' 'declare -a list=(a b)' \
    'git commit -m "fix: let the guard run"' "grep 'a[0]=' foo" "grep '\${!' foo" "python -c 'print((1))'" \
    "grep -E '\$\\(\\(|\$\\[' foo" "grep '[[ x -eq 1 ]]' foo" 'read -r -p "let me know: " x' "cat <<'EOF'
let v; \$((v))
EOF" \
    'x=$(date); echo "$x"' 'echo "at $(date): $x" "$y"' 'msg="$(date)-$x" bash x.sh' \
    'git -C "$(pwd)" log --oneline "$ref"' '"$HIMMEL_REPO/scripts/x.sh" a' '"$HIMMEL_REPO"/scripts/x.sh a' \
    '"${HIMMEL_REPO}"/scripts/x.sh a' '"$(git rev-parse --show-toplevel)/scripts/x.sh"' \
    'files=("$a" "$b"); echo "${files}"' 'out+="$line"' '[ -n "$x" ] && echo y' '[[ -n $x ]] && echo y' \
    "bash -c 'echo \"\$1\"' _ \"\$x\"" "env -S 'FOO=1 bash x.sh'" 'sleep 1 & wait "$!"' \
    'sleep 1 & wait -n -p done_pid' 'echo coproc' 'echo "$(printf "%s" ")")" "$y"' \
    "$(printf 'git commit -m "$(cat <<'"'"'EOF'"'"'\nfix: don'"'"'t (x\nEOF\n)"')" \
    "$(printf '# it'"'"'s fine\nx=$(date); echo "$x"')"; do
    rc=$(run_relay cn-allow "$(bash_payload "$c")")
    assert_rc "computed-name counter-row allows: $c" 0 "$rc"
    assert_empty "computed-name counter-row: no output: $c" "$(combined_output cn-allow)"
done

echo ""
echo "=== fail-closed / non-write edge cases (marker set) ==="

RC_MALFORMED=$(run_relay malformed "not-json{{{")
assert_rc "malformed stdin denies under the marker (rc=2)" 2 "$RC_MALFORMED"
assert_contains "malformed stdin deny reason" "relay write-deny:" "$(cat "$TMP/out-malformed")"

RC_READ=$(run_relay read-tool "$(read_payload "$INBOX_X")")
assert_rc "Read tool on inbox path allows (rc=0)" 0 "$RC_READ"
assert_empty "Read tool: no output" "$(combined_output read-tool)"

RC_NUM_PATH=$(run_relay num-path "$(jq -nc '{tool_name:"Write", tool_input:{file_path:5}}')")
assert_rc "non-string file_path denies (rc=2)" 2 "$RC_NUM_PATH"
assert_contains "non-string file_path deny reason" "relay write-deny:" "$(cat "$TMP/out-num-path")"

RC_NUM_CMD=$(run_relay num-cmd "$(jq -nc '{tool_name:"Bash", tool_input:{command:5}}')")
assert_rc "non-string command denies (rc=2)" 2 "$RC_NUM_CMD"
assert_contains "non-string command deny reason" "relay write-deny:" "$(cat "$TMP/out-num-cmd")"

NO_HANDOVER_DIR="$TMP/does-not-exist"
printf '%s' "$(write_payload Write "$ROOT/some-file.md")" \
    | env HANDOVER_DIR="$NO_HANDOVER_DIR" HIMMEL_CONSOLE_RELAY=1 "$BASH_ABS" "$HOOK" \
    >"$TMP/out-root-fail" 2>"$TMP/err-root-fail"
RC_ROOT_FAIL="$?"
assert_rc "handover_root failure denies fail-closed (rc=2)" 2 "$RC_ROOT_FAIL"
assert_contains "handover_root failure deny reason" "handover-root-unresolved" "$(cat "$TMP/out-root-fail")"

run_relay_with() {
    local name="$1" json="$2"
    shift 2
    printf '%s' "$json" | env HANDOVER_DIR="$ROOT" HIMMEL_CONSOLE_RELAY=1 "$@" "$BASH_ABS" "$HOOK" >"$TMP/out-$name" 2>"$TMP/err-$name"
    echo "$?"
}

expect_row() {
    local name="$1" expect="$2" rc="$3" needle="${4:-relay write-deny:}"
    assert_rc "$name" "$expect" "$rc"
    if [ "$expect" = "2" ]; then
        assert_contains "$name deny reason" "$needle" "$(cat "$TMP/out-$name")"
    else
        assert_empty "$name allow: no output" "$(combined_output "$name")"
    fi
}

UNTRAVERSABLE_REASON="unresolved-path"
[ "$(id -u)" = "0" ] && UNTRAVERSABLE_REASON="relay write-deny:"

mkdir "$TMP/locked"
ln -s "$ROOT/inbox/hidden.md" "$TMP/locked/looks-safe.md"
chmod 000 "$TMP/locked"
UNTRAVERSABLE_HIDDEN_SYMLINK="$TMP/locked/looks-safe.md"
LONG_LEAF="$ROOT/yotamleo/himmel/$(printf '%300s' '' | tr ' ' a).md"
MISSING_INTERMEDIATE="$ROOT/yotamleo/no-such-dir/new.md"
TRAILING_SLASH_INBOX="$ROOT/inbox/new-dir/"
NEW_OWN_DOC="$ROOT/yotamleo/himmel/ACME-1-new-2026-09-29-RESUME.md"

echo ""
echo "=== native readlink, unresolvable writes deny (marker set) ==="
expect_row native-untraversable-parent 2 "$(run_relay native-untraversable-parent "$(write_payload Write "$UNTRAVERSABLE_HIDDEN_SYMLINK")")" "$UNTRAVERSABLE_REASON"
expect_row native-over-long-leaf 2 "$(run_relay native-over-long-leaf "$(write_payload Write "$LONG_LEAF")")" unresolved-path
expect_row native-missing-intermediate 2 "$(run_relay native-missing-intermediate "$(write_payload Write "$MISSING_INTERMEDIATE")")" unresolved-path
expect_row native-trailing-slash-inbox 2 "$(run_relay native-trailing-slash-inbox "$(write_payload Write "$TRAILING_SLASH_INBOX")")"

echo ""
echo "=== probe cannot run (unwritable TMPDIR) — still fail-closed ==="
NO_TMP="TMPDIR=$TMP/no-such-tmpdir"
expect_row noprobe-untraversable-parent 2 "$(run_relay_with noprobe-untraversable-parent "$(write_payload Write "$UNTRAVERSABLE_HIDDEN_SYMLINK")" "$NO_TMP")" "$UNTRAVERSABLE_REASON"
expect_row noprobe-over-long-leaf 2 "$(run_relay_with noprobe-over-long-leaf "$(write_payload Write "$LONG_LEAF")" "$NO_TMP")" unresolved-path
expect_row noprobe-missing-intermediate 2 "$(run_relay_with noprobe-missing-intermediate "$(write_payload Write "$MISSING_INTERMEDIATE")" "$NO_TMP")" unresolved-path
expect_row noprobe-dangling-into-inbox 2 "$(run_relay_with noprobe-dangling-into-inbox "$(write_payload Write "$SYMLINK_INTO_INBOX")" "$NO_TMP")"
expect_row noprobe-new-inbox-file 2 "$(run_relay_with noprobe-new-inbox-file "$(write_payload Write "$ROOT/inbox/new.md")" "$NO_TMP")" inbox-write
expect_row noprobe-new-file 0 "$(run_relay_with noprobe-new-file "$(write_payload Write "$NEW_OWN_DOC")" "$NO_TMP")"

echo ""
echo "=== TMPDIR is a symlink with a trailing slash (macOS /var/folders is under the /var symlink) ==="
{ mkdir "$TMP/tmpreal" && ln -s "$TMP/tmpreal" "$TMP/tmplink" && mkdir "$TMP/tmpreal/himmel-chief-7120" "$TMP/tmpreal/himmel-other-7120"; } || { echo "FAIL: cannot build the TMPDIR symlink fixtures" >&2; exit 1; }
LINK_TMP="TMPDIR=$TMP/tmplink/"
expect_row symlinked-tmpdir-chief-rundir 2 "$(run_relay_with symlinked-tmpdir-chief-rundir "$(write_payload Write "$TMP/tmplink/himmel-chief-7120/state.json")" "$LINK_TMP")" chief-rundir-write
expect_row symlinked-tmpdir-other-dir 0 "$(run_relay_with symlinked-tmpdir-other-dir "$(write_payload Write "$TMP/tmplink/himmel-other-7120/state.json")" "$LINK_TMP")"
expect_row root-tmpdir-chief-rundir 2 "$(run_relay_with root-tmpdir-chief-rundir "$(write_payload Write "/himmel-chief-7120")" "TMPDIR=/")" chief-rundir-write
expect_row removed-tmpdir-link-write 2 "$(run_relay_with removed-tmpdir-link-write "$(write_payload Write "$TMP/removedlink/himmel-chief-7120")" "TMPDIR=$TMP/removedlink")" unresolved-path

mkdir "$TMP/probe-dir"
BSD_PATH="$PATH"
if readlink -f -- "$TMP/probe-dir/leaf" >/dev/null 2>&1; then
    REAL_READLINK=$(command -v readlink)
    mkdir "$TMP/shim"
    # shellcheck disable=SC2016 # $a/$p are the shim's own variables
    printf '#!/bin/sh\nfor a do p=$a; done\nexec "%s" -e -- "$p"\n' "$REAL_READLINK" >"$TMP/shim/readlink"
    chmod +x "$TMP/shim/readlink"
    BSD_PATH="$TMP/shim:$PATH"
fi
if env PATH="$BSD_PATH" readlink -f -- "$TMP/probe-dir/leaf" >/dev/null 2>&1; then
    echo "FAIL bsd model: readlink -f resolves a missing leaf — the shim is not probe-negative"
    fail=$((fail + 1))
else
    echo "ok   bsd model: readlink -f refuses a missing leaf"
    pass=$((pass + 1))
fi

ln -s "$ROOT/inbox" "$TMP/inbox-alias"
ln -s "$TMP/no-such-target/x.md" "$TMP/dangling.md"
BSD="PATH=$BSD_PATH"

echo ""
echo "=== BSD readlink — every table row keeps its decision ==="
i=0
while [ "$i" -lt "${#ROWS_NAME[@]}" ]; do
    name="bsd-${ROWS_NAME[$i]}"
    expect_row "$name" "${ROWS_EXPECT[$i]}" "$(run_relay_with "$name" "${ROWS_JSON[$i]}" "$BSD")"
    i=$((i + 1))
done

echo ""
echo "=== BSD readlink — guarded matches through the fallback, fail-closed ==="
expect_row bsd-new-inbox-file 2 "$(run_relay_with bsd-new-inbox-file "$(write_payload Write "$ROOT/inbox/new.md")" "$BSD")" inbox-write
expect_row bsd-new-worker-doc 2 "$(run_relay_with bsd-new-worker-doc "$(write_payload Write "$ROOT/yotamleo/himmel/${KEY_PFX}-1-b-legN4-2026-09-29-RESUME.md")" "$BSD")" worker-doc-write
expect_row bsd-alias-parent-into-inbox 2 "$(run_relay_with bsd-alias-parent-into-inbox "$(write_payload Write "$TMP/inbox-alias/new.md")" "$BSD")" inbox-write
expect_row bsd-dangling-symlink 2 "$(run_relay_with bsd-dangling-symlink "$(write_payload Write "$TMP/dangling.md")" "$BSD")" unresolved-path
expect_row bsd-dangling-into-inbox 2 "$(run_relay_with bsd-dangling-into-inbox "$(write_payload Write "$SYMLINK_INTO_INBOX")" "$BSD")" unresolved-path
expect_row bsd-trailing-slash 2 "$(run_relay_with bsd-trailing-slash "$(write_payload Write "$ROOT/yotamleo/himmel/new-dir/")" "$BSD")" unresolved-path
expect_row bsd-missing-intermediate 2 "$(run_relay_with bsd-missing-intermediate "$(write_payload Write "$MISSING_INTERMEDIATE")" "$BSD")" unresolved-path
expect_row bsd-untraversable-parent 2 "$(run_relay_with bsd-untraversable-parent "$(write_payload Write "$UNTRAVERSABLE_HIDDEN_SYMLINK")" "$BSD")" "$UNTRAVERSABLE_REASON"
expect_row bsd-over-long-leaf 2 "$(run_relay_with bsd-over-long-leaf "$(write_payload Write "$LONG_LEAF")" "$BSD")" unresolved-path
expect_row bsd-relative-path 2 "$(run_relay_with bsd-relative-path "$(write_payload Write "no-such-relative-3872.md")" "$BSD")" unresolved-path
expect_row bsd-newline-in-path 2 "$(run_relay_with bsd-newline-in-path "$(write_payload Write "$ROOT/yotamleo/himmel/a
b.md")" "$BSD")" unresolved-path

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
