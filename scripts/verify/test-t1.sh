#!/usr/bin/env bash
# test-t1.sh - runs scripts/verify/t1.sh for real: real bwrap, real git, real scripts, no stubs.
# Platform guard (linux-only): needs unprivileged bwrap.
# Promise: t1.sh never reports RED to GREEN unless the real command failed on base and passed on head inside the sandbox.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T1="$REPO_ROOT/scripts/verify/t1.sh"

if ! bwrap --unshare-user --ro-bind / / true 2>/dev/null; then
    echo "SKIP bwrap cannot create an unprivileged user namespace on this host"
    exit 0
fi

TMP_PARENT="${TMPDIR:-$HOME/himmel_tmp}"
mkdir -p "$TMP_PARENT" || exit 1
WORK=$(mktemp -d "$TMP_PARENT/test-t1.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT

FAILED=0
check() {
    local label="$1"; shift
    if "$@"; then echo "PASS $label"; else echo "FAIL $label"; FAILED=$((FAILED + 1)); fi
}

fixture="$WORK/fixture"
mkdir -p "$fixture/scripts/proof/checks/demo"
git -C "$fixture" init -q -b main
git -C "$fixture" config user.email t1@example.invalid
git -C "$fixture" config user.name t1
printf '#!/usr/bin/env bash\necho "feed broken" >&2\nexit 1\n' >"$fixture/run.sh"
mkdir -p "$fixture/scripts/proof/checks/demo/2.sh"
printf 'x\n' >"$fixture/scripts/proof/checks/demo/2.sh/keep"
git -C "$fixture" add -A && git -C "$fixture" commit -q -m base
rm -r "$fixture/scripts/proof/checks/demo/2.sh"
printf 'true\n' >"$fixture/scripts/proof/checks/demo/2.sh"
printf '#!/usr/bin/env bash\necho "feed ok"\nexit 0\n' >"$fixture/run.sh"
printf '#!/usr/bin/env bash\nbash run.sh\n' >"$fixture/scripts/proof/checks/demo/1.sh"
git -C "$fixture" add -A && git -C "$fixture" commit -q -m head
printf 'T1_FIXTURE_SECRET=1\n' >"$fixture/.env"
wt="$WORK/wt"
git -C "$fixture" worktree add -q -b work "$wt" HEAD

t1() {
    local vdir="$1"; shift
    (cd "$wt" && HIMMEL_VERIFY_DIR="$vdir" TMPDIR="$WORK" bash "$T1" "$@")
}
art() { ls "$WORK/$1"/*/t1.json; }

# shellcheck disable=SC2329  # invoked indirectly through check()
red_to_green() {
    t1 "$WORK/v-red" --ticket TKT-1 --base HEAD~1 -- bash run.sh >/dev/null 2>&1 || return 1
    jq -e '(keys | sort) as $k
        | (["schema","tier","class","check_path","check_blob","harness_blob","head","base","merge_base","rc_base","rc_head",
            "observable_base","observable_head","deterministic","creds","net","started","ended","cost_usd"] | all(. as $f | $k | index($f)))
        and .schema == 1 and .tier == "T1" and .class == "fix" and .rc_base == 1 and .rc_head == 0
        and .deterministic == true and .creds == [] and .net == "none" and .cost_usd == 0 and .check_path == null
        and (.observable_base.stderr_excerpt | contains("feed broken"))
        and (.observable_head.stdout_excerpt | contains("feed ok"))
        and (.head | length == 40) and (.base | length == 40) and .merge_base == .base' "$(art v-red)" >/dev/null
}
check "base fails and head passes: RED to GREEN artifact with the frozen v1 keys" red_to_green

# shellcheck disable=SC2329  # invoked indirectly through check()
class_fix_needs_red_base() {
    t1 "$WORK/v-nored" --ticket TKT-1 --base HEAD -- bash run.sh >/dev/null 2>&1
    [ $? -eq 1 ]
}
check "class fix refuses a base that already passes" class_fix_needs_red_base

# shellcheck disable=SC2329  # invoked indirectly through check()
head_failing_exits_1() {
    t1 "$WORK/v-fail" --ticket TKT-1 --base HEAD --class refactor -- bash -c 'exit 3' >/dev/null 2>&1
    [ $? -eq 1 ] && jq -e '.rc_head == 3' "$(art v-fail)" >/dev/null
}
check "a failing head exits 1" head_failing_exits_1

# shellcheck disable=SC2329  # invoked indirectly through check()
stderr_gate() {
    t1 "$WORK/v-err" --ticket TKT-1 --base HEAD --class refactor -- bash -c 'echo noise >&2' >/dev/null 2>&1
    [ $? -eq 1 ] || return 1
    t1 "$WORK/v-err2" --ticket TKT-1 --base HEAD --class refactor --allow-stderr -- bash -c 'echo noise >&2' >/dev/null 2>&1
}
check "stderr from head fails unless --allow-stderr" stderr_gate

# shellcheck disable=SC2329  # invoked indirectly through check()
class_refactor_and_feature() {
    t1 "$WORK/v-ref" --ticket TKT-1 --base HEAD~1 --class refactor --allow-stderr -- bash run.sh >/dev/null 2>&1
    [ $? -eq 1 ] || return 1
    t1 "$WORK/v-feat" --ticket TKT-1 --base HEAD~1 --class feature -- bash run.sh >/dev/null 2>&1 || return 1
    t1 "$WORK/v-feat2" --ticket TKT-1 --base HEAD --class feature -- bash run.sh >/dev/null 2>&1
    [ $? -eq 1 ]
}
check "refactor needs identical observables, feature needs different ones" class_refactor_and_feature

# shellcheck disable=SC2329  # invoked indirectly through check()
nondeterministic_head_fails() {
    # shellcheck disable=SC2016  # expanded by the sandbox shell, not this one
    t1 "$WORK/v-rand" --ticket TKT-1 --base HEAD --class refactor -- bash -c 'echo $RANDOM$RANDOM$RANDOM' >/dev/null 2>&1
    [ $? -eq 1 ] && jq -e '.deterministic == false' "$(art v-rand)" >/dev/null
}
check "a head that prints different output on two runs is non-deterministic and fails" nondeterministic_head_fails

# shellcheck disable=SC2329  # invoked indirectly through check()
sha_in_observable_refused() {
    t1 "$WORK/v-sha" --ticket TKT-1 --base HEAD --class refactor -- git rev-parse HEAD >/dev/null 2>"$WORK/sha.err"
    [ $? -eq 1 ] && grep -q 'embeds a commit SHA' "$WORK/sha.err" && [ ! -e "$WORK/v-sha" ]
}
check "an observable that embeds a commit SHA is refused and writes no artifact" sha_in_observable_refused

# shellcheck disable=SC2329  # invoked indirectly through check()
check_file_runs_the_same_bytes() {
    t1 "$WORK/v-cf" --ticket TKT-1 --base HEAD~1 --check-file scripts/proof/checks/demo/1.sh >/dev/null 2>&1 || return 1
    jq -e --arg blob "$(git -C "$wt" rev-parse HEAD:scripts/proof/checks/demo/1.sh)" \
        '.check_path == "scripts/proof/checks/demo/1.sh" and .check_blob == $blob and .rc_base == 1 and .rc_head == 0' "$(art v-cf)" >/dev/null || return 1
    printf 'echo tampered\n' >>"$wt/scripts/proof/checks/demo/1.sh"
    t1 "$WORK/v-cf2" --ticket TKT-1 --base HEAD~1 --check-file scripts/proof/checks/demo/1.sh >/dev/null 2>&1
    local rc=$?
    git -C "$wt" checkout -q -- scripts/proof/checks/demo/1.sh
    [ "$rc" -eq 2 ]
}
check "--check-file runs one committed check against both trees and refuses an edited one" check_file_runs_the_same_bytes

# shellcheck disable=SC2329  # invoked indirectly through check()
isolated_home() {
    local sys_tmp
    sys_tmp=$(printf '/%s' tmp)
    t1 "$WORK/v-home" --ticket TKT-1 --base HEAD --class refactor -- bash -c "touch \"\$HOME/t1-marker\" \"\$TMPDIR/t1-marker\" $sys_tmp/t1-marker && ls -A \"\$HOME\"" >/dev/null 2>&1 || return 1
    [ ! -e "$HOME/t1-marker" ] && [ ! -e "$sys_tmp/t1-marker" ] && jq -e '.observable_head.stdout_excerpt | contains("t1-marker")' "$(art v-home)" >/dev/null
}
check "HOME, TMPDIR and system tmp writes stay inside the sandbox" isolated_home

# shellcheck disable=SC2329  # invoked indirectly through check()
env_is_cleared_and_creds_are_named() {
    # shellcheck disable=SC2016  # expanded by the sandbox shell, not this one
    local probe='echo "plain=${T1_PLAIN_PROBE-unset} cred=${#T1_CRED_PROBE} keyring=$HIMMEL_SECRETS_KEYRING"'
    (T1_PLAIN_PROBE=leak T1_CRED_PROBE=abcd t1 "$WORK/v-env" --ticket TKT-1 --base HEAD --class refactor --with-cred T1_CRED_PROBE -- bash -c "$probe") >/dev/null 2>&1 || return 1
    jq -e '.creds == ["T1_CRED_PROBE"] and (.observable_head.stdout_excerpt | contains("plain=unset cred=4 keyring=off"))' "$(art v-env)" >/dev/null &&
        ! grep -q abcd "$(art v-env)"
}
check "host environment is cleared; only a named --with-cred crosses, by name, never by value" env_is_cleared_and_creds_are_named

# shellcheck disable=SC2329  # invoked indirectly through check()
host_session_bus_is_unreachable() {
    local rundir sock pid out
    rundir="/run/user/$(id -u)"
    [ -d "$rundir" ] || { echo "SKIP no $rundir on this host"; return 0; }
    sock="$rundir/t1-test-$$.sock"
    python3 -c 'import socket,sys,time
s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(1); time.sleep(20)' "$sock" &
    pid=$!
    local i=0
    until [ -S "$sock" ]; do
        i=$((i + 1))
        { [ "$i" -le 100 ] && kill -0 "$pid" 2>/dev/null; } || { kill "$pid" 2>/dev/null; return 1; }
        sleep 0.1
    done
    python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).connect(sys.argv[1])' "$sock" || { kill "$pid"; return 1; }
    out=$(t1 "$WORK/v-bus" --ticket TKT-1 --base HEAD --class refactor --allow-stderr -- python3 -c 'import socket,sys
try:
    socket.socket(socket.AF_UNIX).connect(sys.argv[1]); print("REACHED")
except OSError as e:
    print("blocked", e.errno)' "$sock" 2>&1)
    kill "$pid"; rm -f "$sock"
    [[ "$out" != *REACHED* ]] && jq -e '.observable_head.stdout_excerpt | startswith("blocked")' "$(art v-bus)" >/dev/null
}
check "RED control: a live unix socket under /run/user/UID is unreachable from the sandbox" host_session_bus_is_unreachable

# shellcheck disable=SC2329  # invoked indirectly through check()
busctl_cannot_reach_the_keyring() {
    command -v busctl >/dev/null 2>&1 || { echo "SKIP busctl not installed"; return 0; }
    busctl --user list >/dev/null 2>&1 || { echo "SKIP no host session bus to lose"; return 0; }
    t1 "$WORK/v-busctl" --ticket TKT-1 --base HEAD --class refactor --allow-stderr -- bash -c 'busctl --user list >/dev/null 2>&1; echo "busctl rc=$?"' >/dev/null 2>&1 || return 1
    jq -e '.observable_head.stdout_excerpt | (contains("busctl rc=") and (contains("busctl rc=0") | not))' "$(art v-busctl)" >/dev/null
}
check "RED control: busctl --user list works on the host and fails inside the sandbox" busctl_cannot_reach_the_keyring

# shellcheck disable=SC2329  # invoked indirectly through check()
anchor_scripts_see_the_tree_under_test() {
    # shellcheck disable=SC2016  # expanded by the sandbox shell, not this one
    local probe='root=$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)"); cat "$root/run.sh"; ls -A "$root" | grep -c "^[.]env$"; true'
    t1 "$WORK/v-anchor" --ticket TKT-1 --base HEAD~1 --class feature --allow-stderr -- bash -c "$probe" >/dev/null 2>&1 || return 1
    jq -e '(.observable_head.stdout_excerpt | contains("feed ok") and endswith("\n0")) and (.observable_base.stdout_excerpt | contains("feed broken"))' "$(art v-anchor)" >/dev/null
}
check "the primary checkout path shows each leg its own tree and never its .env" anchor_scripts_see_the_tree_under_test

# shellcheck disable=SC2329  # invoked indirectly through check()
home_toolchains_stay_reachable() {
    local d="" cand
    for cand in .bun .local/share/claude .t3/bin; do
        [ -d "$HOME/$cand" ] && { d="$cand"; break; }
    done
    [ -n "$d" ] || { echo "SKIP no toolchain directory under $HOME"; return 0; }
    t1 "$WORK/v-tool" --ticket TKT-1 --base HEAD --class refactor -- bash -c "test -d \"\$HOME/$d\" && ! touch \"\$HOME/$d/t1-probe\" 2>/dev/null" >/dev/null 2>&1
}
check "toolchain directories under HOME are visible read-only in the sandbox" home_toolchains_stay_reachable

# shellcheck disable=SC2329  # invoked indirectly through check()
nested_env_and_worktree_sockets_are_masked() {
    mkdir -p "$wt/deep"
    printf 'T1_NESTED_SECRET=1\n' >"$wt/deep/.env.local"
    python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$wt/deep/s.sock" || return 1
    [ -S "$wt/deep/s.sock" ] || return 1
    t1 "$WORK/v-mask" --ticket TKT-1 --base HEAD --class refactor -- bash -c 'cat deep/.env.local 2>/dev/null; test ! -S deep/s.sock && echo nosock' >/dev/null 2>&1
    local rc=$?
    rm -rf "$wt/deep"
    [ "$rc" -eq 0 ] && jq -e '.observable_head.stdout_excerpt == "nosock"' "$(art v-mask)" >/dev/null
}
check "untracked nested .env files and sockets in the worktree are masked" nested_env_and_worktree_sockets_are_masked

# shellcheck disable=SC2329  # invoked indirectly through check()
symlinked_env_target_is_masked() {
    mkdir -p "$wt/deep" && printf 'T1_LINKED_SECRET=1\n' >"$wt/deep/linked"
    ln -s deep/linked "$wt/.env.link" || return 1
    python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$wt/top.sock" || return 1
    # shellcheck disable=SC2016  # expanded by the sandbox shell, not this one
    local probe='r=$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)"); cat deep/linked "$r/deep/linked" 2>/dev/null; test -S "$r/top.sock" && echo sock; echo end'
    t1 "$WORK/v-link" --ticket TKT-1 --base HEAD --class refactor -- bash -c "$probe" >/dev/null 2>&1
    local rc=$?
    rm -rf "$wt/.env.link" "$wt/deep" "$wt/top.sock"
    [ "$rc" -eq 0 ] && jq -e '.observable_head.stdout_excerpt == "end"' "$(art v-link)" >/dev/null
}
check "a symlinked .env target and a top-level socket are masked, in the tree and in the primary mirror" symlinked_env_target_is_masked

# shellcheck disable=SC2329  # invoked indirectly through check()
sibling_path_is_not_rewritten() {
    # shellcheck disable=SC2016  # expanded by the sandbox shell, not this one
    t1 "$WORK/v-sib" --ticket TKT-1 --base HEAD --class refactor -- bash -c 'case "$0" in */wt-sibling/f) echo kept ;; *) echo rewritten ;; esac' "$wt-sibling/f" >/dev/null 2>&1 &&
        jq -e '.observable_head.stdout_excerpt == "kept" and .observable_base.stdout_excerpt == "kept"' "$(art v-sib)" >/dev/null
}
check "a sibling path sharing the worktree prefix is left alone" sibling_path_is_not_rewritten

# shellcheck disable=SC2329  # invoked indirectly through check()
cred_value_never_reaches_the_artifact() {
    # shellcheck disable=SC2016  # expanded by the sandbox shell, not this one
    T1_CRED_PROBE=s3cr3t-value t1 "$WORK/v-redact" --ticket TKT-1 --base HEAD --class refactor --allow-stderr --with-cred T1_CRED_PROBE -- bash -c 'echo "$T1_CRED_PROBE"; echo "$T1_CRED_PROBE" >&2' >/dev/null 2>&1 || return 1
    ! grep -q s3cr3t "$(art v-redact)" && jq -e '.observable_head.stdout_excerpt == "<CRED:T1_CRED_PROBE>"' "$(art v-redact)" >/dev/null
}
check "a credential the check prints is redacted from the evidence" cred_value_never_reaches_the_artifact

# shellcheck disable=SC2329  # invoked indirectly through check()
base_leg_runs_base_code_for_absolute_paths() {
    t1 "$WORK/v-abs" --ticket TKT-1 --base HEAD~1 -- bash "$wt/run.sh" >/dev/null 2>&1 &&
        jq -e '.rc_base == 1 and .rc_head == 0' "$(art v-abs)" >/dev/null
}
check "an absolute entrypoint inside the worktree runs the base copy in the base leg" base_leg_runs_base_code_for_absolute_paths

# shellcheck disable=SC2329  # invoked indirectly through check()
worktree_under_primary_is_remapped() {
    local nested="$fixture/.trees/n" rc
    git -C "$fixture" worktree add -q -b nested "$nested" HEAD || return 1
    (cd "$nested" && HIMMEL_VERIFY_DIR="$WORK/v-nest" TMPDIR="$WORK" bash "$T1" --ticket TKT-1 --base HEAD~1 -- bash -c 'bash "$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/run.sh"') >/dev/null 2>&1
    rc=$?
    git -C "$fixture" worktree remove --force "$nested"
    [ "$rc" -eq 0 ] && jq -e '.rc_base == 1 and .rc_head == 0' "$(art v-nest)" >/dev/null
}
check "a linked worktree beneath the primary checkout still remaps the primary path" worktree_under_primary_is_remapped

# shellcheck disable=SC2329  # invoked indirectly through check()
sandbox_setup_failure_is_not_a_red() {
    t1 "$WORK/v-setup" --ticket TKT-1 --base HEAD~1 --check-file scripts/proof/checks/demo/2.sh >/dev/null 2>"$WORK/setup.err"
    [ $? -eq 2 ] && grep -q 'base leg never started' "$WORK/setup.err" && [ ! -e "$WORK/v-setup" ]
}
check "a base leg whose sandbox never starts is a harness error, not a RED base" sandbox_setup_failure_is_not_a_red

# shellcheck disable=SC2329  # invoked indirectly through check()
short_sha_is_refused() {
    t1 "$WORK/v-short" --ticket TKT-1 --base HEAD --class refactor -- git rev-parse --short=7 HEAD >/dev/null 2>"$WORK/short.err"
    [ $? -eq 1 ] && grep -q 'embeds a commit SHA' "$WORK/short.err"
}
check "a 7-character commit SHA in an observable is refused" short_sha_is_refused

# shellcheck disable=SC2329  # invoked indirectly through check()
no_leftovers() {
    [ "$(git -C "$fixture" worktree list | wc -l)" -eq 2 ] && [ -z "$(ls -d "$WORK"/verify-t1-* 2>/dev/null)" ]
}
check "the base worktree and sandbox directories are removed on exit" no_leftovers

LISTENER='import socket,time,sys
s=socket.socket(); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(1)
time.sleep(1.5)
c=socket.create_connection(("127.0.0.1", int(sys.argv[1]))); c.close(); print("bound", sys.argv[1])'

two_runs_one_port() {
    local tag="$1" port="$2"; shift 2
    t1 "$WORK/v-$tag-1" --ticket TKT-1 --base HEAD --class refactor "$@" -- python3 -c "$LISTENER" "$port" >/dev/null 2>&1 &
    local pid1=$!
    t1 "$WORK/v-$tag-2" --ticket TKT-1 --base HEAD --class refactor "$@" -- python3 -c "$LISTENER" "$port" >/dev/null 2>&1 &
    local pid2=$! rc1=0 rc2=0
    wait "$pid1" || rc1=$?
    wait "$pid2" || rc2=$?
    echo "$rc1 $rc2"
}

# shellcheck disable=SC2329  # invoked indirectly through check()
same_port_in_parallel() {
    [ "$(two_runs_one_port port 39517)" = "0 0" ] &&
        jq -e '.rc_head == 0 and (.observable_head.stdout_excerpt | contains("bound 39517"))' "$(art v-port-1)" "$(art v-port-2)" >/dev/null
}
check "two runs bind the same loopback port in parallel under --unshare-net" same_port_in_parallel

# shellcheck disable=SC2329  # invoked indirectly through check()
shared_net_collides() {
    local pid i=0 rc
    python3 -c 'import socket,time
s=socket.socket(); s.bind(("127.0.0.1", 39518)); s.listen(1); open("'"$WORK"'/held","w").close(); time.sleep(60)' &
    pid=$!
    until [ -e "$WORK/held" ]; do
        i=$((i + 1))
        { [ "$i" -le 100 ] && kill -0 "$pid" 2>/dev/null; } || { kill "$pid" 2>/dev/null; return 1; }
        sleep 0.1
    done
    t1 "$WORK/v-shared" --ticket TKT-1 --base HEAD --class refactor --share-net -- python3 -c "$LISTENER" 39518 >/dev/null 2>&1
    rc=$?
    kill "$pid"
    [ "$rc" -eq 1 ] && jq -e '.observable_head.stderr_excerpt | contains("Address already in use")' "$(art v-shared)" >/dev/null
}
check "RED control: under --share-net a port held on the host is taken" shared_net_collides

echo
if [ "$FAILED" -eq 0 ]; then echo "all checks passed"; else echo "$FAILED check(s) failed"; exit 1; fi
