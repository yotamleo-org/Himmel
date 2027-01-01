#!/usr/bin/env bash
# lifecycle-update-e2e.sh — the VM lifecycle acceptance harness: install, update twice, sanity probes, uninstall and residue checks on a restored clone.
# STATION-ONLY: never run from CI. Usage: lifecycle-update-e2e.sh <branch|sha> [--update-budget <secs>] [--purge-state] [--disposable-machine] (flag > HIMMEL_LC_UPDATE_BUDGET_S > default).
# Exit: 0 green; 1 a stage verdict failed; 2 usage, refused precondition or failed harness step; 3 SKIP (vm.mode none or remote); 130 or 143 stopped by INT or TERM, after the cleanup.
set -uo pipefail
# shellcheck disable=SC2029 # deliberate: guest commands are built client-side.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LC_REPO="${HIMMEL_LC_REPO_ROOT:-$REPO_ROOT}"
# shellcheck source=../lib/prim.sh
. "$REPO_ROOT/scripts/lib/prim.sh" || exit 2

LC_BUDGET_DEFAULT=180
LC_HARD_DEFAULT=2400

usage() {
    echo "usage: scripts/vm/lifecycle-update-e2e.sh <branch|sha> [--update-budget <secs>] [--purge-state] [--disposable-machine]" >&2
    echo "  the update-2 budget defaults to ${LC_BUDGET_DEFAULT}s: the slowest second run in the POC took 114s, times 1.5, rounded up to the next 30s" >&2
    exit 2
}
fail() {
    echo "ERROR: lifecycle-update-e2e: $1" >&2
    exit 2
}
positive_int() { [[ "$1" =~ ^[1-9][0-9]*$ ]]; }

REF="" PURGE=0 BUDGET="" BUDGET_SOURCE="" DISPOSABLE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --purge-state) PURGE=1; shift ;;
        --disposable-machine) DISPOSABLE=1; shift ;;
        --update-budget)
            if [ $# -lt 2 ] || ! positive_int "$2"; then usage; fi
            BUDGET="$2" BUDGET_SOURCE=flag; shift 2 ;;
        -h|--help) usage ;;
        -*) usage ;;
        *) [ -z "$REF" ] || usage; REF="$1"; shift ;;
    esac
done
[ -n "$REF" ] || usage
if [ -z "$BUDGET" ]; then
    if [ -n "${HIMMEL_LC_UPDATE_BUDGET_S:-}" ]; then
        positive_int "$HIMMEL_LC_UPDATE_BUDGET_S" || fail "HIMMEL_LC_UPDATE_BUDGET_S must be a positive integer without a leading zero, got '$HIMMEL_LC_UPDATE_BUDGET_S'"
        BUDGET="$HIMMEL_LC_UPDATE_BUDGET_S" BUDGET_SOURCE=env
    else
        BUDGET="$LC_BUDGET_DEFAULT" BUDGET_SOURCE=default
    fi
fi
HARD_S="${HIMMEL_LC_UPDATE_HARD_S:-$LC_HARD_DEFAULT}"
positive_int "$HARD_S" || fail "HIMMEL_LC_UPDATE_HARD_S must be a positive integer without a leading zero, got '$HARD_S'"

SHA=$(git -C "$LC_REPO" rev-parse --verify --quiet "$REF^{commit}") || fail "cannot resolve '$REF' to a commit in $LC_REPO"

# shellcheck source=../lib/vm-guest-excludes.sh
. "$REPO_ROOT/scripts/lib/vm-guest-excludes.sh"
if [ "$DISPOSABLE" = 1 ]; then
    # shellcheck source=lib/vm-clone.sh
    . "$REPO_ROOT/scripts/vm/lib/vm-clone.sh"
    GUEST_USER=himmel-lc CLONE_NAME=this-machine SNAPSHOT=none
    if ! command -v sudo >/dev/null 2>&1 || ! sudo -n true 2>/dev/null; then fail "--disposable-machine needs passwordless sudo"; fi
    sudo -n env -i PATH=/usr/local/bin:/usr/bin:/bin sh -c 'command -v node' >/dev/null 2>&1 || fail "--disposable-machine needs node in /usr/local/bin or /usr/bin"
    ! id -u "$GUEST_USER" >/dev/null 2>&1 || fail "the user $GUEST_USER already exists: this machine is not fresh"
else
    # shellcheck source=../lib/vm-mode.sh
    . "$REPO_ROOT/scripts/lib/vm-mode.sh"
    vm_mode_e2e_guard "$(basename -- "$0")" || { vm_guard_rc=$?; [ "$vm_guard_rc" = 1 ] && exit 3; exit "$vm_guard_rc"; }
    if [ "$VM_MODE" = remote ]; then
        echo "SKIP: lifecycle needs a local VirtualBox clone" >&2
        exit 3
    fi

    # shellcheck source=../vm/port-alloc.sh
    . "$REPO_ROOT/scripts/vm/port-alloc.sh"
    # shellcheck source=lib/vm-clone.sh
    . "$REPO_ROOT/scripts/vm/lib/vm-clone.sh"
    vm_env_init
    # shellcheck source=vm-lock.sh
    . "$REPO_ROOT/scripts/vm/vm-lock.sh"

    SOURCE_VM="${HIMMEL_VM_AR_SOURCE_VM:-ubuntu_new}"
    SNAPSHOT="${HIMMEL_VM_AR_SNAPSHOT:-suite-ready-v4}"
    if [ -n "${HIMMEL_VM_AR_GUEST_USER:-}" ]; then
        GUEST_USER="$HIMMEL_VM_AR_GUEST_USER"
    else
        GUEST_USER=$("$HIMMEL_VM_PYTHON" -I -c '
import json, sys
u = json.load(open(sys.argv[1])).get(sys.argv[2], {}).get("user")
sys.exit(1) if not u else print(u)
' "$REPO_ROOT/scripts/lib/vms.json" "$SOURCE_VM" 2>/dev/null) \
            || fail "no 'user' for '$SOURCE_VM' in scripts/lib/vms.json"
    fi
    case "$GUEST_USER" in ''|*[!A-Za-z0-9._-]*) fail "invalid guest user '$GUEST_USER'" ;; esac
fi
GHOME="/home/$GUEST_USER"
GENV="env -i HOME=$GHOME PATH=$GHOME/.local/bin:/usr/local/bin:/usr/bin:/bin HIMMELCTL_CACHE_DIR=$GHOME/.claude/himmel HIMMEL_UPDATE_INTERACTIVE=0"

if [ "$DISPOSABLE" = 1 ]; then
    vm_ssh() {
        ( cd / && sudo -n -u "$GUEST_USER" env -i HOME="$GHOME" USER="$GUEST_USER" LOGNAME="$GUEST_USER" SHELL=/bin/bash LANG=C.UTF-8 \
            PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin bash -c "cd \"\$HOME\" || exit 125
$*" )
    }
fi

HOST_TMP=""
LOCKED=0
FINAL=""
# shellcheck disable=SC2317,SC2329 # invoked via `trap cleanup EXIT`
cleanup() {
    local rc=$? off_rc=0 res_rc=0
    if [ "$LOCKED" = 1 ]; then
        vbox_py '
try:
    vbox.power_off(sys.argv[1])
except Exception as e:
    print(f"WARN: power_off {sys.argv[1]} failed: {e}", file=sys.stderr)
    sys.exit(1)
' "$CLONE_NAME" >&2 || off_rc=$?
        vbox_py 'vbox.restore_snapshot(sys.argv[1], sys.argv[2])' "$CLONE_NAME" "$SNAPSHOT" >&2 || res_rc=$?
        vm_lock_release "$CLONE_NAME"
        vm_lock_release "himmel-vm-registry"
        if [ "$off_rc" -eq 0 ] && [ "$res_rc" -eq 0 ]; then
            echo "[cleanup] $CLONE_NAME powered off, restored to $SNAPSHOT, vm-lock released"
        else
            echo "[cleanup] WARN $CLONE_NAME power_off rc=$off_rc restore rc=$res_rc; vm-lock released" >&2
            [ "$rc" -ne 0 ] || rc=2
        fi
    fi
    [ "$DISPOSABLE" = 1 ] || vm_slot_release
    [ -z "$HOST_TMP" ] || rm -rf "$HOST_TMP"
    if [ "$off_rc$res_rc" != 00 ]; then
        case "$FINAL" in
            'RESULT: GREEN '*) FINAL="RESULT: FAIL reasons=cleanup:restore" ;;
            'RESULT: FAIL '*) FINAL=${FINAL/ stages-run=/,cleanup:restore stages-run=} ;;
        esac
    fi
    [ -z "$FINAL" ] || echo "$FINAL"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

if [ "$DISPOSABLE" = 1 ]; then
    echo "[run] ref=$REF sha=$SHA clone=$CLONE_NAME snapshot=$SNAPSHOT budget=${BUDGET}s budget-source=$BUDGET_SOURCE purge-state=$PURGE"
    sudo -n useradd -m -d "$GHOME" -s /bin/bash "$GUEST_USER" || fail "cannot make the user $GUEST_USER"
    printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$GUEST_USER" | sudo -n tee "/etc/sudoers.d/$GUEST_USER" >/dev/null || fail "cannot give $GUEST_USER sudo"
    sudo -n chmod 440 "/etc/sudoers.d/$GUEST_USER" || fail "cannot close the sudo rule of $GUEST_USER"
else
    vm_slot_acquire
    vm_lock_acquire_waiting "$CLONE_NAME"
    case $? in
        0) LOCKED=1 ;;
        5) fail "timed out waiting for the vm-lock on '$CLONE_NAME'" ;;
        *) fail "could not acquire the vm-lock on '$CLONE_NAME'" ;;
    esac
    echo "[run] ref=$REF sha=$SHA clone=$CLONE_NAME snapshot=$SNAPSHOT budget=${BUDGET}s budget-source=$BUDGET_SOURCE purge-state=$PURGE"
    vm_clone_ensure "$SNAPSHOT"
    vm_restore "$SNAPSHOT"
    vm_boot
fi

GUEST_TMP=$(vm_ssh "python3 -I -c 'import tempfile; print(tempfile.gettempdir())'" </dev/null) || fail "step guest-tmp failed"
[[ "$GUEST_TMP" =~ ^(/[A-Za-z0-9._-]+)+$ ]] || fail "unusable guest temp folder '$GUEST_TMP'"
SRC=$GUEST_TMP/rt-src
STAGE=$GUEST_TMP/rt-stage
ORIGIN=$GUEST_TMP/rt-origin.git
WORKDIR=$GUEST_TMP/rt-work
GUEST_HELPER="$WORKDIR/lifecycle-guest.sh"

REASONS=()
CAUSES=()
STAGES_RUN=0
STAGE_START=0
STAGE_REASONS=0
CHECKS=0
U1_ELAPSED=0
U2_ELAPSED=0
SANITY_PASS=0
SANITY_TOTAL=0

lc_fail() {
    local key="$1:$2" r
    for r in "${REASONS[@]+"${REASONS[@]}"}"; do [ "$r" != "$key" ] || return 0; done
    REASONS+=("$key")
    echo "LC-FAIL stage=$1 reason=$2 — ${3:-}"
}
lc_cause() { CAUSES+=("LC-CAUSE $1 $2"); }
stage_begin() { STAGE_START=$SECONDS; STAGE_REASONS=${#REASONS[@]}; }
stage_end() {
    local rc=0
    [ "${#REASONS[@]}" -le "$STAGE_REASONS" ] || rc=1
    echo "LC-STAGE $1 rc=$rc elapsed=$((SECONDS - STAGE_START))s"
    STAGES_RUN=$((STAGES_RUN + 1))
}
gstep() {
    local name="$1" rc
    echo "[step] $name"
    vm_ssh "$2" </dev/null
    rc=$?
    [ "$rc" -eq 0 ] || fail "step $name failed (rc=$rc)"
}
gcap() {
    local name="$1"
    echo "[step] $name"
    G_OUT=$(vm_ssh "$2" </dev/null)
    G_RC=$?
    [ -z "$G_OUT" ] || printf '%s\n' "$G_OUT"
}
gcap_ok() {
    gcap "$1" "$2"
    [ "$G_RC" -eq 0 ] || fail "step $1 failed (rc=$G_RC)"
}

HOST_TMP=$(tmpdir) || fail "mktemp failed"
git -C "$LC_REPO" archive "$SHA" | tar -x -C "$HOST_TMP" || fail "git archive $SHA failed"
TOP=()
while IFS= read -r f; do TOP+=("$f"); done < <(ls -A "$HOST_TMP")

stage_begin
echo "[step] helpers"
tar -C "$REPO_ROOT/scripts/vm/lib" -cf - seed-provenance.sh assert-provenance.sh inventory.sh invdiff.py lifecycle-guest.sh lifecycle-sys-churn.txt \
    | vm_ssh "rm -rf $WORKDIR && mkdir -p $WORKDIR && tar -C $WORKDIR -xf -" || fail "step helpers failed"
echo "[step] stage"
if [ "$DISPOSABLE" = 1 ]; then
    tar -C "$HOST_TMP" -cf - . | vm_ssh "rm -rf $STAGE && mkdir -p $STAGE && tar -C $STAGE -xf -" || fail "step stage failed"
else
    # shellcheck disable=SC2153  # PORT is set by vm_restore in the sourced vm-clone.sh
    rsync_e="ssh -i ${HIMMEL_VM_AR_SSH_KEY:-$HOME/.ssh/id_ed25519} -p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes"
    vm_stage_tree "$HOST_TMP" "$STAGE" vm_ssh "$rsync_e" "$GUEST_USER@127.0.0.1" "${TOP[@]}" || fail "step stage failed"
fi
gcap_ok stage-origin "bash $GUEST_HELPER stage-origin $STAGE $ORIGIN $SRC $SHA"
gstep seed "HIMMEL_RT_GUEST=1 RT_PROFILE=core RT_QMD=0 bash $WORKDIR/seed-provenance.sh"
# shellcheck disable=SC2016
gstep rtk '. '"$SRC"'/scripts/machine-setup/installer-pins.sh && d="$HOME/rt-rtk"; mkdir -m 755 "$d" || exit 1; curl -fsSL -o "$d/rt-rtk.deb" "https://github.com/rtk-ai/rtk/releases/download/v${RTK_VERSION}/rtk_${RTK_VERSION}-1_amd64.deb" && echo "$RTK_DEB_SHA256  $d/rt-rtk.deb" | sha256sum -c - && sudo apt install -y "$d/rt-rtk.deb"; rc=$?; rm -rf "$d"; exit $rc'
# shellcheck disable=SC2016
gstep codex '[ -x "$HOME/.local/bin/codex" ] || { mkdir -p "$HOME/.local/bin" && printf "#!/bin/sh\nexit 0\n" >"$HOME/.local/bin/codex" && chmod +x "$HOME/.local/bin/codex"; }'
gstep invA "bash $WORKDIR/inventory.sh A"
gstep guard-optin "jq '. + {guardPlugin: true}' $SRC/docs/setup/profiles/adopter-project.install-profile.json >$WORKDIR/profile-project.json"
for scope in project user; do
    from="" seam=""
    [ "$scope" != project ] || from=" --from-profile $WORKDIR/profile-project.json"
    [ "$scope" != user ] || seam=" HIMMEL_USER_SCOPE_INSTALL=1"
    gstep "install-$scope" "cd $GHOME/proj && $GENV$seam node $SRC/scripts/himmelctl/bin.js install --scope $scope$from --without-search >$WORKDIR/install-$scope.log 2>&1; rc=\$?; sed 's/^/[install-$scope-log] /' $WORKDIR/install-$scope.log; exit \$rc"
done
gstep invB "bash $WORKDIR/inventory.sh B"
gstep ledger-B "L=\${HIMMEL_PROVENANCE_DIR:-$GHOME/.himmel}/provenance.jsonl; [ ! -f \$L ] || cp \$L $WORKDIR/ledger-B.jsonl || exit 1; { crontab -l >$WORKDIR/crontab-B.txt 2>/dev/null; true; }"
capture_cmd() {
    echo "cd $SRC && $GENV bash scripts/himmel-doctor.sh --no-color >$WORKDIR/doctor-$1.txt 2>&1; cd / && $GENV bash -lc 'himmelctl status' >$WORKDIR/status-$1.txt 2>&1; echo \$? >$WORKDIR/status-$1.rc; true"
}
gstep baseline "$(capture_cmd base)"
gcap_ok baseline-floors "bash $GUEST_HELPER baseline $SRC $WORKDIR"
BASELINE_LINES=$(printf '%s\n' "$G_OUT" | grep -c '^BASELINE ')
[ "$BASELINE_LINES" -gt 0 ] || fail "the baseline floors printed no BASELINE line"
while IFS= read -r l; do
    id=$(sed -n 's/^BASELINE \([A-Za-z0-9]*\) FAIL.*/\1/p' <<<"$l")
    [ -z "$id" ] || lc_fail install "baseline-$id" "${l#BASELINE "$id" FAIL — }"
done <<<"$(printf '%s\n' "$G_OUT" | grep '^BASELINE ')"
stage_end install

U_RC="" U_EL="" U_DIRTY="" U_DIRTY_A="" U_LOG="" U_PULL="" U_HEAD_B="" U_HEAD_A="" U_FAILED=() U_UPDATED=() U_CONSOLE=()
run_update() {
    local n="$1" l
    U_RC="" U_EL="" U_DIRTY="" U_DIRTY_A="" U_LOG="" U_PULL="" U_HEAD_B="" U_HEAD_A="" U_FAILED=() U_UPDATED=() U_CONSOLE=()
    gcap_ok "update-$n" "bash $GUEST_HELPER update $n $SRC $WORKDIR $HARD_S"
    while IFS= read -r l; do
        case "$l" in
            'LC-RC '*) U_RC=${l#LC-RC } ;;
            'LC-ELAPSED '*) U_EL=${l#LC-ELAPSED } ;;
            'LC-DIRTY '*) U_DIRTY=${l#LC-DIRTY } ;;
            'LC-DIRTY-AFTER '*) U_DIRTY_A=${l#LC-DIRTY-AFTER } ;;
            'LC-LOG '*) U_LOG=${l#LC-LOG } ;;
            'LC-PULL '*) U_PULL=${l#LC-PULL } ;;
            'LC-HEAD '*) read -r U_HEAD_B U_HEAD_A <<<"${l#LC-HEAD }" ;;
            'LC-FAILED-ROW '*) U_FAILED+=("${l#LC-FAILED-ROW }") ;;
            'LC-UPDATED-ROW '*) U_UPDATED+=("${l#LC-UPDATED-ROW }") ;;
            'LC-CONSOLE-ERROR '*) U_CONSOLE+=("${l#LC-CONSOLE-ERROR }") ;;
        esac
    done <<<"$G_OUT"
    [ -n "$U_RC" ] && [ -n "$U_EL" ] || fail "update-$n printed no LC-RC or LC-ELAPSED line"
}
update_verdicts() {
    local stage="$1" r
    [ "${U_DIRTY:-0}" = 0 ] || lc_fail "$stage" dirty-tree "modified tracked files before the run: $U_DIRTY"
    [ "$U_DIRTY_A" != unreadable ] || lc_fail "$stage" broken-tree "git status fails after the run"
    if [ "$U_RC" -eq 124 ]; then lc_fail "$stage" hard-timeout "killed after ${HARD_S}s"
    elif [ "$U_RC" -ne 0 ]; then lc_fail "$stage" exit "himmel-update.sh exited $U_RC"; fi
    [ "$U_LOG" = fresh ] || lc_fail "$stage" no-log "the update log is $U_LOG"
    if [ "${#U_FAILED[@]}" -gt 0 ]; then
        lc_fail "$stage" status-failed "failed row(s): ${U_FAILED[*]}"
        for r in "${U_FAILED[@]}"; do lc_cause "$stage" "row:$r"; done
    fi
    [ "${#U_CONSOLE[@]}" -eq 0 ] || lc_fail "$stage" console-error "${U_CONSOLE[0]}"
    [ "$U_PULL" = up-to-date ] || lc_fail "$stage" pull "the pull row is '$U_PULL', not up-to-date"
}

stage_begin
run_update 1
U1_ELAPSED=$U_EL
update_verdicts update-1
gstep invU1 "bash $WORKDIR/inventory.sh U1"
gstep captures-u1 "$(capture_cmd u1)"
stage_end update-1

stage_begin
gcap_ok sanity "bash $GUEST_HELPER sanity $SRC $WORKDIR"
SANITY_TOTAL=$(printf '%s\n' "$G_OUT" | grep -c '^SANITY ')
[ "$SANITY_TOTAL" -gt 0 ] || fail "the sanity stage printed no SANITY line"
SANITY_PASS=$(printf '%s\n' "$G_OUT" | grep -c '^SANITY [A-Za-z0-9]* PASS')
while IFS= read -r l; do
    id=$(sed -n 's/^SANITY \([A-Za-z0-9]*\) FAIL.*/\1/p' <<<"$l")
    [ -z "$id" ] || lc_fail sanity "$id" "${l#SANITY "$id" FAIL — }"
done <<<"$(printf '%s\n' "$G_OUT" | grep '^SANITY ')"
gstep invS "bash $WORKDIR/inventory.sh S"
stage_end sanity

stage_begin
run_update 2
U2_ELAPSED=$U_EL
update_verdicts update-2
[ "$U_EL" -le "$BUDGET" ] || lc_fail update-2 budget "elapsed ${U_EL}s > budget ${BUDGET}s"
gstep invU2 "bash $WORKDIR/inventory.sh U2"
IDEM_CAUSES=()
[ "$U_HEAD_B" = "$U_HEAD_A" ] || IDEM_CAUSES+=("head-moved")
[ "$U_DIRTY_A" = "${U_DIRTY:-0}" ] || IDEM_CAUSES+=("tracked-files-changed")
for r in "${U_UPDATED[@]+"${U_UPDATED[@]}"}"; do IDEM_CAUSES+=("row:$r"); done
gcap_ok idem "bash $GUEST_HELPER idem $GUEST_TMP/inv-S $GUEST_TMP/inv-U2"
while IFS= read -r l; do
    case "$l" in 'LC-IDEM '*) IDEM_CAUSES+=("path:${l#LC-IDEM }") ;; esac
done <<<"$G_OUT"
if [ "${#IDEM_CAUSES[@]}" -gt 0 ]; then
    lc_fail update-2 not-idempotent "${IDEM_CAUSES[*]}"
    for r in "${IDEM_CAUSES[@]}"; do lc_cause update-2 "$r"; done
fi
stage_end update-2

stage_begin
UFLAGS="--yes"
[ "$PURGE" = 0 ] || UFLAGS="--yes --purge-state"
echo "[step] uninstall"
UN_OUT=$(vm_ssh "cd $GHOME/proj && $GENV node $SRC/scripts/himmelctl/bin.js uninstall $UFLAGS >$WORKDIR/uninstall.log 2>&1 </dev/null; rc=\$?; sed 's/^/[uninstall-log] /' $WORKDIR/uninstall.log; exit \$rc" </dev/null)
UN_RC=$?
printf '%s\n' "$UN_OUT"
HALT_N=$(printf '%s\n' "$UN_OUT" | sed -n 's/^\[uninstall-log\] Halted at: \[\([0-9]*\)\/[0-9]*\].*/\1/p' | head -n 1)
HALT_AT=none
[ -z "$HALT_N" ] || HALT_AT="[$HALT_N/8]"
echo "uninstall-exit rc=$UN_RC halted-at=$HALT_AT"
if [ "$UN_RC" -ne 0 ]; then
    lc_fail uninstall uninstall "uninstall exited $UN_RC, halted at $HALT_AT"
fi
gstep invC "bash $WORKDIR/inventory.sh C"
echo "[step] assert"
ASSERT_OUT=$(vm_ssh "HIMMEL_RT_GUEST=1 RT_UPDATE=1 RT_QMD=1 RT_SYS=1 RT_SYS_CHURN_FILE=$WORKDIR/lifecycle-sys-churn.txt RT_SYS_UPDATER_PKGS=rtk RT_PURGE=$PURGE RT_PROFILE=core bash $WORKDIR/assert-provenance.sh" </dev/null) \
    || fail "step assert failed (rc=$?)"
printf '%s\n' "$ASSERT_OUT"
ASSERT_CHECKS=$(printf '%s\n' "$ASSERT_OUT" | grep -c '^CHECK ')
[ "$ASSERT_CHECKS" -gt 0 ] || fail "the guest reported no CHECK lines"
check_names() {
    awk '/^CHECK [^ ]+ [^ ]+ FAIL / { s = $0; sub(/^CHECK [^ ]+ [^ ]+ FAIL /, "", s); i = index(s, " — "); print (i ? substr(s, 1, i - 1) : s) }'
}
RES_NAMES=()
while IFS= read -r name; do
    [ -n "$name" ] || continue
    RES_NAMES+=("$name")
    if [ "$name" = no-unrecorded-write ]; then
        n=$(printf '%s\n' "$ASSERT_OUT" | sed -nE 's/^CHECK [^ ]+ [^ ]+ FAIL no-unrecorded-write — ([0-9]+) path.*/\1/p' | head -n 1)
        lc_cause uninstall "$name n=${n:-0}"
    else
        lc_cause uninstall "$name"
    fi
done < <(printf '%s\n' "$ASSERT_OUT" | check_names)
if [ "${#RES_NAMES[@]}" -gt 0 ]; then
    lc_fail uninstall residue "${#RES_NAMES[@]} check(s) failed, first: ${RES_NAMES[*]:0:3}"
fi
gcap_ok rtk-check "bash $GUEST_HELPER rtk-check $GUEST_TMP"
RTK_CHECKS=$(printf '%s\n' "$G_OUT" | grep -c '^CHECK ')
[ "$RTK_CHECKS" -gt 0 ] || fail "rtk-check printed no CHECK line"
CHECKS=$((ASSERT_CHECKS + RTK_CHECKS))
RTK_FAIL=$(printf '%s\n' "$G_OUT" | check_names | head -n 1)
if [ -n "$RTK_FAIL" ]; then
    lc_cause uninstall "$RTK_FAIL"
    lc_fail uninstall rtk "$(printf '%s\n' "$G_OUT" | grep -m1 'FAIL')"
fi
stage_end uninstall

[ "${#CAUSES[@]}" -eq 0 ] || printf '%s\n' "${CAUSES[@]}" | LC_ALL=C sort -u
if [ "${#REASONS[@]}" -eq 0 ]; then
    FINAL="RESULT: GREEN stages-run=$STAGES_RUN/5 update-1=${U1_ELAPSED}s update-2=${U2_ELAPSED}s/${BUDGET}s sanity=$SANITY_PASS/$SANITY_TOTAL checks=$CHECKS"
    exit 0
fi
FINAL="RESULT: FAIL reasons=$(IFS=,; echo "${REASONS[*]}") stages-run=$STAGES_RUN/5"
exit 1
