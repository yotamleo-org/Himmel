#!/usr/bin/env bash
# after-report.sh — run the shell-unit after-report (the local twin of the shell-unit CI job) inside a VirtualBox linked-clone VM.
# Usage: after-report.sh <branch> <pr>; clones restore to the suite-ready-v4 snapshot (HIMMEL_VM_AR_SNAPSHOT); on failure it names the host fallback.
# Platform guard (linux-only): drives VirtualBox linked clones via VBoxManage and ssh/scp on the Linux station.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/vm/port-alloc.sh
. "$REPO_ROOT/scripts/vm/port-alloc.sh"
# shellcheck source=scripts/vm/lib/vm-clone.sh
. "$REPO_ROOT/scripts/vm/lib/vm-clone.sh"

BRANCH="${1:-}"
PR="${2:-}"

usage() {
    echo "usage: scripts/vm/after-report.sh <branch> <pr>" >&2
    exit 2
}
if [ -z "$BRANCH" ] || [ -z "$PR" ]; then
    usage
fi
case "$BRANCH" in
    *[!A-Za-z0-9._/-]*)
        echo "after-report.sh: invalid branch '$BRANCH' (branch/tag characters only)" >&2
        exit 2
        ;;
esac
case "$PR" in
    ''|*[!0-9]*)
        echo "after-report.sh: PR must be a number, got '$PR'" >&2
        exit 2
        ;;
esac

HOST_FALLBACK="bash scripts/ci/run-shell-tests.sh --changed-since origin/main --pr $PR"

fail() {
    echo "ERROR: VM after-report runner did not complete: $1" >&2
    echo "Run the host after-report instead:" >&2
    echo "  $HOST_FALLBACK" >&2
    exit 1
}

vm_env_init

# shellcheck source=scripts/vm/vm-lock.sh
. "$REPO_ROOT/scripts/vm/vm-lock.sh"

vm_pool_load
if [ -n "$VM_POOL_ERROR" ]; then
    echo "after-report.sh: vm.pool config error: $VM_POOL_NOTE (fix ~/.himmel/config.json, docs/setup/vms.md)" >&2
    exit 2
fi
MAX="$VM_POOL_MAX"
case "$MAX" in
    ''|*[!0-9]*|0)
        echo "after-report.sh: HIMMEL_VM_AR_MAX must be a positive integer, got '$MAX'" >&2
        exit 2
        ;;
esac

SOURCE_VM="$VM_POOL_SOURCE"
SNAPSHOT="$VM_POOL_SNAPSHOT"
VMS_JSON="$REPO_ROOT/scripts/lib/vms.json"

if [ -n "${HIMMEL_VM_AR_GUEST_USER:-}" ]; then
    GUEST_USER="$HIMMEL_VM_AR_GUEST_USER"
else
    # shellcheck disable=SC2034  # read by vm_ssh/vm_scp in the sourced lib
    GUEST_USER=$("$HIMMEL_VM_PYTHON" -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
u = (d.get(sys.argv[2]) or d.get("ubuntu_new", {})).get("user")
sys.exit(1) if not u else print(u)
' "$VMS_JSON" "$SOURCE_VM" 2>/dev/null) || fail "no literal 'user' set for '$SOURCE_VM' or 'ubuntu_new' in scripts/lib/vms.json — that JSON field is the single line to fix"
fi

vm_slot_acquire

vm_lock_acquire_waiting "$CLONE_NAME"
_vm_lock_rc=$?
case "$_vm_lock_rc" in
    0) ;;
    5) fail "timed out waiting for the vm-lock on '$CLONE_NAME' (HIMMEL_VM_LOCK_WAIT=${HIMMEL_VM_LOCK_WAIT:-0}s)" ;;
    *) fail "could not acquire the vm-lock on '$CLONE_NAME' — see the REFUSED line above" ;;
esac

GUEST_TMP=""
cleanup_guest_token() {
    [ -n "${GUEST_TMP:-}" ] || return 0
    guest_ssh "rm -rf '$GUEST_TMP'" >/dev/null 2>&1 || true
}

# shellcheck disable=SC2317,SC2329 # invoked indirectly via `trap cleanup EXIT` below
cleanup() {
    local rc=$?
    cleanup_guest_token
    local poweroff_rc=0
    vbox_py '
try:
    vbox.power_off(sys.argv[1])
except Exception as e:
    print(f"WARN: power_off {sys.argv[1]} failed: {e}", file=sys.stderr)
    sys.exit(1)
' "$CLONE_NAME" 2>&1 >&2 || poweroff_rc=$?
    if [ "$poweroff_rc" -ne 0 ] && [ "$rc" -eq 0 ]; then
        rc=1
    fi
    vm_lock_release "$CLONE_NAME"
    vm_lock_release "himmel-vm-registry"
    vm_slot_release
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

vm_clone_ensure "$SNAPSHOT"

vm_restore "$SNAPSHOT"

vm_boot
guest_ssh() { vm_ssh "$@"; }

# shellcheck source=scripts/lib/load-dotenv.sh
. "$REPO_ROOT/scripts/lib/load-dotenv.sh"
load_dotenv himmel_github_token_vm
[ -n "${himmel_github_token_vm:-}" ] || fail "himmel_github_token_vm not set in the primary checkout's .env"
FETCH_URL="https://github.com/yotamleo-org/Himmel.git" # leak-allow: hostname the actual private repo this VM script fetches from # env-literal-ok: the VM suite fetches the one himmel repo
# shellcheck disable=SC2088 # a REMOTE path handed to guest_ssh's command
GUEST_DEST="~/himmel"

# prim-ok: this directory is created on the guest before himmel is staged there; the host's tmpdir cannot create it.
GUEST_TMP=$(guest_ssh "umask 077 && mktemp -d -t after-report.XXXXXX") \
    || fail "could not create a guest tmp dir for the ephemeral fetch token"
GUEST_TOKEN_FILE="$GUEST_TMP/token"
GUEST_ASKPASS="$GUEST_TMP/askpass"

IFS= read -r -d '' ASKPASS_SETUP <<EOF || true
cat > '$GUEST_ASKPASS' <<'INNER_EOF'
#!/usr/bin/env bash
case "\$1" in
    Username*) printf '%s' x-access-token ;;
    *) cat '$GUEST_TOKEN_FILE' ;;
esac
INNER_EOF
chmod 700 '$GUEST_ASKPASS'
EOF
ASKPASS_SETUP=${ASKPASS_SETUP%$'\n'}
if ! guest_ssh "$ASKPASS_SETUP"; then
    cleanup_guest_token
    fail "could not write the guest askpass helper"
fi

if ! printf '%s' "$himmel_github_token_vm" | guest_ssh "umask 077 && cat > '$GUEST_TOKEN_FILE'"; then
    cleanup_guest_token
    fail "could not deliver the fetch token to the guest"
fi

UNSHALLOW=""
guest_ssh "test -f $GUEST_DEST/.git/shallow" && UNSHALLOW="--unshallow"

guest_ssh "GIT_ASKPASS='$GUEST_ASKPASS' GIT_TERMINAL_PROMPT=0 git -C $GUEST_DEST fetch $UNSHALLOW '$FETCH_URL' '+main:refs/remotes/origin/main' \
  && GIT_ASKPASS='$GUEST_ASKPASS' GIT_TERMINAL_PROMPT=0 git -C $GUEST_DEST fetch '$FETCH_URL' '+$BRANCH:refs/remotes/origin/$BRANCH' \
  && git -C $GUEST_DEST checkout -B '$BRANCH' 'origin/$BRANCH'"
FETCH_RC=$?
cleanup_guest_token
[ "$FETCH_RC" -eq 0 ] || fail "guest checkout of branch '$BRANCH' failed (fetch or checkout)"

for p in .env .claude/settings.local.json .himmel-dev; do
    guest_ssh "test -e $GUEST_DEST/$p"
    _absence_rc=$?
    case "$_absence_rc" in
        1) ;;
        0) fail "guest checkout carries '$p' — refusing to run the suite (a guest checkout must never carry host secrets or local settings)" ;;
        *) fail "could not verify '$p' is absent from the guest checkout (ssh exited $_absence_rc, not a confirmed 0/1 — likely a transport failure) — refusing to run the suite rather than assume it is safe" ;;
    esac
done

REPORT_HEAD=$(guest_ssh "git -C $GUEST_DEST rev-parse HEAD") \
    || fail "could not resolve the guest checkout's HEAD"
REPORT_HEAD=$(printf '%s' "$REPORT_HEAD" | tr -d '[:space:]')

TICKET=$(printf '%s' "$BRANCH" | grep -ioE '[a-z]+-[0-9]+' | head -n1 | tr '[:upper:]' '[:lower:]')
if [ -z "$TICKET" ]; then
    TICKET=$(printf '%s' "$BRANCH" | tr -c 'A-Za-z0-9' '-' | tr '[:upper:]' '[:lower:]' | sed -E 's/-+/-/g; s/^-|-$//g')
fi
TS=$(date +%Y%m%d-%H%M%S)
LOG_DIR="${HOME:?}/.himmel/state/vm-logs"
vm_private_dir "$LOG_DIR" || fail "cannot use the run-log folder $LOG_DIR (a symbolic link, not owned by this user, or not creatable)"
LOCAL_LOG="$LOG_DIR/quiet-run-ar-${TICKET}-${TS}.log"
REMOTE_LOG="himmel-ar-run.log"
SUITE_TIMEOUT="${HIMMEL_VM_AR_SUITE_TIMEOUT:-3600}"

guest_ssh "cd $GUEST_DEST && rm -f $REMOTE_LOG && PATH=\"\$HOME/.bun/bin:\$PATH\" timeout $SUITE_TIMEOUT bash scripts/ci/run-shell-tests.sh --changed-since origin/main >$REMOTE_LOG 2>&1; echo EXITCODE=\$? >>$REMOTE_LOG"
guest_run_rc=$?
[ "$guest_run_rc" -ne 255 ] || fail "ssh transport to $CLONE_NAME failed while running the suite (rc 255)"

vm_scp "$GUEST_DEST/$REMOTE_LOG" "$LOCAL_LOG" \
    || fail "could not copy the after-report log back from $CLONE_NAME"

SUITE_RC=$(grep -oE '^EXITCODE=[0-9]+' "$LOCAL_LOG" | tail -n1 | cut -d= -f2)
[ -n "$SUITE_RC" ] || fail "after-report log at $LOCAL_LOG has no EXITCODE marker — the guest run may have been interrupted"

scanning_line=$(grep -m1 '^scanning: ' "$LOCAL_LOG" 2>/dev/null || true)
[ -n "$scanning_line" ] || scanning_line="scanning: unknown (no scanning line in the guest log)"
if grep -q '^== Summary ==' "$LOCAL_LOG"; then
    pass=$(grep -oE '^ PASS: [0-9]+' "$LOCAL_LOG" | tail -n1 | awk '{print $2}')
    skip=$(grep -oE '^ SKIP: [0-9]+' "$LOCAL_LOG" | tail -n1 | awk '{print $2}')
    fail_count=$(grep -oE '^ FAIL: [0-9]+' "$LOCAL_LOG" | tail -n1 | awk '{print $2}')
    timed_out=$(grep -oE '^ TIMED OUT: [0-9]+' "$LOCAL_LOG" | tail -n1 | awk '{print $3}')
    cap_exceeded=$(grep -oE '^ CAP EXCEEDED \(assertions passing\): [0-9]+' "$LOCAL_LOG" | tail -n1 | awk '{print $NF}')
    flakes=$(grep -oE '^ FLAKE: [0-9]+' "$LOCAL_LOG" | tail -n1 | awk '{print $2}')
    budget_expired=0
    grep -q '^ERROR: run budget of' "$LOCAL_LOG" && budget_expired=1

    summary_block=$(printf '== Summary ==\n head: %s\n %s\n scope: %s\n PASS: %s\n SKIP: %s\n FAIL: %s' \
        "$REPORT_HEAD" "$scanning_line" "scripts" "${pass:-0}" "${skip:-0}" "${fail_count:-0}")
    if [ -n "$timed_out" ] && [ "$timed_out" -gt 0 ] 2>/dev/null; then
        summary_block="${summary_block}
$(printf ' TIMED OUT: %s (counted in FAIL)' "$timed_out")"
    fi
    if [ -n "$cap_exceeded" ] && [ "$cap_exceeded" -gt 0 ] 2>/dev/null; then
        summary_block="${summary_block}
$(printf ' CAP EXCEEDED (assertions passing): %s' "$cap_exceeded")"
    fi
    if [ -n "$flakes" ]; then
        summary_block="${summary_block}
$(printf ' FLAKE: %s (failed once, passed on the single retry; red unless quarantined)' "$flakes")"
    fi
    if [ "$budget_expired" -eq 1 ]; then
        summary_block="${summary_block}
$(printf ' TRUNCATED: yes (run budget expired — not every suite ran)')"
    fi
    summary_block="${summary_block}
$(printf ' CHANGED-SINCE: origin/main (suites were conditionally filtered — not full scope coverage)')"
    summary_block="${summary_block}
$(printf ' RAN-IN: VM clone %s (a separate host, not this machine'"'"'s lock domain)' "$CLONE_NAME")"
else
    summary_block=$(printf 'DIED-BEFORE-SUMMARY: the guest run exited (rc=%s) before printing its own "== Summary ==" — no PASS/SKIP/FAIL verdict exists for this run.\n head: %s\n %s\n scope: %s\n RAN-IN: VM clone %s' \
        "$SUITE_RC" "$REPORT_HEAD" "$scanning_line" "scripts" "$CLONE_NAME")
    [ "$SUITE_RC" -ne 0 ] || SUITE_RC=1
fi

if command -v "${GH_CMD:-gh}" >/dev/null 2>&1; then
    _gh_report_cmd=("${GH_CMD:-gh}" pr comment "$PR" --body "$summary_block")
    if command -v timeout >/dev/null 2>&1; then
        _gh_report_cmd=(timeout "${GH_TIMEOUT_SECS:-30}" "${_gh_report_cmd[@]}")
    fi
    if _gh_report_out=$("${_gh_report_cmd[@]}" 2>/dev/null); then
        _own_comment_helper="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/scripts/lib/pr-poll-own-comment.sh"
        if [ -n "$_gh_report_out" ] && [ -r "$_own_comment_helper" ]; then
            bash "$_own_comment_helper" record "$_gh_report_out" vm-after-report "$PR" >/dev/null || true
        fi
        echo "NOTE: after-report posted to PR #$PR"
    else
        echo "WARN: could not post the after-report to PR #$PR (gh pr comment failed) — the log at $LOCAL_LOG is still the record." >&2
    fi
else
    echo "WARN: 'gh' is not on PATH — could not post the after-report to PR #$PR." >&2
fi

echo "after-report log: $LOCAL_LOG"
exit "$SUITE_RC"
