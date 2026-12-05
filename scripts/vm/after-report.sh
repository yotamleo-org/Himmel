#!/usr/bin/env bash
# after-report.sh — run the shell-unit after-report (the local twin of the
# public shell-unit CI job) inside a VirtualBox linked-clone VM instead of on
# this host.
#
# Platform guard (linux-only): drives VirtualBox linked clones via
# VBoxManage and ssh/scp on the Linux station.
#
# WHY A VM: scripts/ci/run-shell-tests.sh --changed-since origin/main --pr <N>
# takes ~35-45 min per PR here, and every run serialises on ONE machine-wide
# advisory lock —
# with 5-6 workers live the queue becomes the shift's bottleneck. A VM is a
# SEPARATE host, so a run there never contends for that lock at all; this
# script is what makes that separation actually happen.
#
# WHY A STANDALONE SCRIPT, NOT A vmsdk.py VERB: this is a CI/after-report
# WORKFLOW that happens to use a VM, not a VM-lifecycle operation (up/down/
# snapshot/provision — vmsdk.py's actual verb surface). It lives beside the
# rest of the after-report tooling (scripts/quiet-run.sh, the chief launch
# shape), which is bash; vmsdk.py is Python. This script CALLS the SDK/vbox
# primitives (scripts/lib/vbox.py) rather than living inside them.
#
# WHY THE CLONES ARE PERSISTENT AND NEVER DELETED: `VBoxManage unregistervm
# <vm> --delete` is a destructive VM-lifecycle op refused outright by this
# harness's auto-mode classifier, so a create-then-delete-per-run cycle
# cannot run here at all — not "should not," CANNOT. Instead each clone
# (himmel-ar-1 .. himmel-ar-$HIMMEL_VM_AR_MAX) is created ONCE with a
# deterministic name and RESTORED to its own baseline snapshot
# ($HIMMEL_VM_AR_SNAPSHOT, default "suite-ready-v4") before every run — the
# same clean-state guarantee a delete-and-recreate cycle would give, with no
# deletion ever asked for.
#
# WHY THE BASELINE SNAPSHOT IS "suite-ready-v4", NOT AN OLDER SNAPSHOT
# (three image-level design facts, not incident colour — introduced at v2/v3
# and carried forward unchanged into v4; the re-clone below
# reconfirmed them empirically rather than merely inheriting the assumption):
#   1. `VBoxManage clonevm` regenerates the guest's MACs, but the original
#      "suite-ready" (v1) base image's netplan pinned `match: macaddress:` to
#      the SOURCE VM's own MAC — so every linked clone got a NIC matching
#      nothing: no DHCP, no ssh, ever. No clone of that original base could
#      ever have worked. Fixed at IMAGE level: netplan matches on interface
#      NAME (enp0s3), and cloud-init's network config is disabled so it
#      cannot regenerate a MAC-pinned file on its own.
#   2. `VBoxManage snapshot restore` reverts MACHINE CONFIG, not just disk —
#      a per-clone `modifyvm` fix would be silently undone on the very NEXT
#      restore, which is every run. Only an image-level fix persists, which
#      is why v4 (like v3 before it) bakes every machine-config change —
#      bidirectional clipboard AND drag-and-drop, this time — into the
#      snapshot itself rather than patching it per-clone.
#   3. A linked clone INHERITS the source's `/etc/machine-id` and ssh host
#      keys verbatim unless the golden image ships unpersonalised — an
#      identity collision across every clone of the same base, not just a
#      cosmetic duplicate. Fixed at v3 by shipping an UNPERSONALISED golden
#      image: machine-id truncated to zero bytes, the dbus id symlinked to
#      it, host keys removed, and a first-boot oneshot that regenerates
#      both; v4 ships the same unpersonalised state. Each CLONE of that
#      image then regenerates its own identity on ITS first boot — which is
#      also why a clone's own baseline snapshot must be taken AFTER that
#      first boot, never before: snapshotting the still-unpersonalised state
#      would just push the same collision one level down, clone-to-clone
#      this time. The GOLDEN image is the opposite case: it is snapshotted
#      BEFORE any identity exists at all, so "snapshot after first boot" is
#      a rule for a clone's own baseline, never for the golden image itself.
#      If a worker boots `ubuntu_new` to modify the image, it must re-zero
#      `/etc/machine-id`, remove the ssh host keys and re-create
#      `/etc/himmel-regen-identity` before snapshotting, or the new golden
#      image ships personalised. This is not an assumption carried forward
#      untested: the re-clone of himmel-ar-1 from
#      `ubuntu_new@suite-ready-v4` (source snapshot
#      92a7e71a-6dbd-48a9-bda3-fc1ef1dadfc7, new VM UUID
#      f657ac00-5a92-4069-a93e-233975b39d3e) proved it empirically on
#      2026-09-07: machine-id 3234173620d64e4abedbf4756cb3812c and all three
#      ssh host keys (ECDSA SHA256:c7/D07snTSLMRztT4v/nBi70OP2bV8g28cfvewGUlsY,
#      ED25519 SHA256:P+1BfqjlejSTjasOlMj5H1XJDd6m5HgeOCaU4bnxgQ0, RSA
#      SHA256:AMmgHT+b1nf7wOlxa9Ev11iekL/va8F5NXl1iDZcicc) were freshly
#      generated at the clone's first boot, not inherited from `ubuntu_new` —
#      exactly what a correctly-unpersonalised golden image predicts, and
#      the opposite of what the v1/v2 inheritance bug produced.
# The old "suite-ready" (v1) snapshot is DELIBERATELY KEPT, not tidied up:
# himmel-ar-1's linked-clone disk chain still runs back through FOUR
# `ubuntu_new` differencing disks down to the base cloud image — v4 -> ... ->
# v1 -> `ubuntu-noble-24.04-cloudimg.vmdk` — so deleting any snapshot in that
# chain would break the clone. "suite-ready-v2" and "suite-ready-v3" also
# still exist on ubuntu_new for the same reason: superseded, never deleted,
# and not the default.
#
# THE DEFAULT IS "suite-ready-v4". v4 adds, over v3:
# VirtualBox Guest Additions userspace (`virtualbox-guest-utils`, installed
# from the guest side because the host has no VBoxGuestAdditions.iso to
# attach); bidirectional clipboard AND drag-and-drop set as MACHINE CONFIG
# (draganddrop moved disabled -> bidirectional; clipboard was already
# bidirectional); a tty1 auto-login drop-in so an operator has a console to
# reach the guest at all; and node 24.20.0 + npm 11.19.0 + bun 1.4.2 + unzip
# + Claude Code 2.1.263, which closes the runtime-skew precondition
# (v3 shipped node 18.19.1 against this repo's `.nvmrc` pin of 24, and no bun
# at all — the skew measured as the cause of several reds in the
# first VM suite run).
#
# HOW THE MOVE WAS ACTUALLY MADE: NOT by pointing
# this script's default at a newer snapshot name against the SAME clone —
# himmel-ar-1 cannot be REBASED onto a newer source snapshot; a linked
# clone's disk chain is bound to the source snapshot it was cut from, and no
# VBoxManage operation re-points it. Instead the operator ran `VBoxManage
# unregistervm himmel-ar-1 --delete` on the old v3-based clone (machine-id
# 545dddc624234605ab16e348a6706c12) and re-created himmel-ar-1 as a fresh
# linked clone of `ubuntu_new@suite-ready-v4`. It was booted once so
# himmel-firstboot-identity could regenerate machine-id and host keys
# (confirmed empirically, see fact 3 above), then powered off and
# snapshotted as the clone's OWN baseline `suite-ready-v4`
# (6b4330b0-7da8-4ae4-a660-42cca9dd43ae) — never before that first boot, for
# the reason given above. Machine config was reproduced from the persisted
# pre-delete baseline: NAT forward ssh,tcp,127.0.0.1,2231,,22, 4096MB RAM, 4
# cpus, vram 32, vmsvga, nic1 nat, with draganddrop moved disabled ->
# bidirectional to match the new image. Guest content confirmed present:
# node 24.20.0, npm 11.19.0, claude 2.1.263, bun 1.4.2.
#
# KNOWN CAVEAT (do not "fix" this here — it is a separate ticket): bun lives
# at ~/.bun/bin/bun and is on the LOGIN-shell PATH via .bashrc, but is NOT on
# the non-interactive ssh PATH that this script's own guest_ssh() uses (a
# plain `ssh user@host "cmd"`, below). A guest suite run through this script
# therefore does not currently see bun even though the image has it
# installed.
#
# THE VACUOUS-PASS TRAP THIS SCRIPT MUST NEVER FALL INTO AGAIN (read this
# before touching the default for the NEXT migration, v4 -> v5): a snapshot
# merely NAMED suite-ready-vN on a clone that still carries the PREVIOUS
# image's guest content reports green while silently measuring the suites on
# stale software — the exact trap exists to stop, and the reason
# "just rename the snapshot" is never an acceptable migration here.
# Hand-upgrading the guest INSIDE a clone's own writable differencing disk
# (boot it, apt-install the new packages, snapshot that as its own baseline)
# is technically possible and is STILL rejected on MERIT, not impossibility:
# it produces a hand-provisioned near-duplicate of the golden image that no
# longer descends from it, drifting silently out from under whoever
# provisioned it — "restore to the baseline" would then mean "restore to
# whatever someone typed into this one clone." The only sound path,
# demonstrated by this migration: delete the clone for real (an operator
# action — this harness's auto-mode classifier refuses `VBoxManage
# unregistervm --delete` outright, so it CANNOT happen from a session),
# re-clone from the new golden snapshot, boot once to regenerate identity,
# VERIFY machine-id/host-keys are actually fresh (not inherited) and guest
# content actually matches the new image's manifest, THEN move this script's
# SNAPSHOT default together with dry-run-restore.sh's and SKILL.md's — T10 in
# test-after-report.sh asserts all three agree, by design. Editing only the
# docs to claim a newer default, without ever re-cutting the clone, produces
# an outright false claim rather than a vacuous pass, but is exactly as
# unacceptable.
#
# WHY NO clone_himmel(): scripts/lib/vmsdk.py's VM.clone_himmel() is the
# credential-safe pattern this script's guest checkout follows (HTTPS with an
# ephemeral x-access-token PAT, never an operator SSH key) — but it refuses
# when its destination already exists, and the "suite-ready-v4" snapshot
# bakes a WARM checkout at ~/himmel (with origin/main already fetched)
# precisely so every run does NOT re-clone from scratch. This script instead
# does the credential-safe part clone_himmel does — get the PAT from the
# PRIMARY checkout's .env, use it ONLY as a positional `git fetch` source
# URL, never write it into `git remote` config (so it never touches
# .git/config at all, stripping included) — applied to a FETCH of the PR
# branch (and a refresh of origin/main) into that warm checkout instead of a
# fresh clone.
#
# THE GUEST USER, ONE LINE TO CHANGE: the guest SSH login for
# $HIMMEL_VM_AR_SOURCE_VM is read from scripts/lib/vms.json's
# "<source-vm>".user field (a literal, resolved the same way
# scripts/lib/vmsdk.py's VM class now resolves it — literal `user` wins over
# a possibly-stale `user_env`). To repoint every after-report run at a
# different guest login, edit THAT ONE JSON field; $HIMMEL_VM_AR_GUEST_USER
# below is a test/dev override only, never touched in production use.
#
# Usage: scripts/vm/after-report.sh <branch> <pr>
#
# Env (all optional):
#   HIMMEL_VM_AR_MAX          concurrent clone cap (default 2; 1 is valid,
#                             just not the default)
#   HIMMEL_VM_AR_BASE_PORT    port-allocator floor (default 2231 — see
#                             scripts/vm/port-alloc.sh)
#   HIMMEL_VM_AR_SOURCE_VM    base VM to clone from (default ubuntu_new)
#   HIMMEL_VM_AR_SNAPSHOT     baseline snapshot name (default suite-ready-v4)
#   HIMMEL_VM_AR_GUEST_USER   TEST/DEV override for the guest SSH login —
#                             production resolves this from vms.json (see
#                             above); never set in production use
#   HIMMEL_VM_AR_SSH_KEY      ssh identity (default ~/.ssh/id_ed25519)
#   HIMMEL_VM_AR_SUITE_TIMEOUT  guest-side wall-clock cap for the suite run,
#                             seconds (default 3600)
#   HIMMEL_VM_AR_SSH_WAIT     seconds to wait for the guest's ssh banner
#                             after boot before giving up (default 180; a
#                             test seam so an unreachable-guest case does not
#                             have to wait 3 minutes to prove the fallback)
#   HIMMEL_VM_AR_SLOT_WAIT    seconds to wait for a free clone slot before
#                             giving up (default 7200)
#   HIMMEL_VM_AR_LOCK_DIR     clone-slot lock directory (default /tmp; test
#                             seam)
#   VBOXMANAGE_PATH           VBoxManage binary. UNSET requires
#                             HIMMEL_VM_AR_LIVE=1 (see below) — an unset
#                             VBOXMANAGE_PATH can never silently resolve to a
#                             real binary.
#                             When set (a real path, or a test stub) it is
#                             used as-is regardless of HIMMEL_VM_AR_LIVE.
#   HIMMEL_VM_AR_LIVE         must be exactly "1" to let an UNSET
#                             VBOXMANAGE_PATH fall through to the real
#                             default (/usr/bin/VBoxManage on this station).
#                             Never set this for a test — set VBOXMANAGE_PATH
#                             to a stub instead.
#   HIMMEL_VM_PYTHON          venv python for driving scripts/lib/vbox.py
#                             (default ~/.himmel/vm-venv/bin/python — the
#                             system python on this station is
#                             externally-managed)
#   HIMMEL_VM_LOCK, HIMMEL_VM_LOCK_DIR, HIMMEL_VM_LOCK_TTL,
#   HIMMEL_VM_LOCK_WAIT, HIMMEL_VM_LOCK_WAIT_INTERVAL,
#   HIMMEL_VM_QUEUE_STALE_AFTER_CEILING
#                             the vm-lock (scripts/vm/vm-lock.sh) held around
#                             every real VBoxManage-touching span — same
#                             knob shapes as the suite lock's own
#                             SUITE_LOCK*/SUITE_QUEUE_STALE_AFTER_CEILING;
#                             see that file's own header for defaults + design
#   GH_CMD, GH_TIMEOUT_SECS   same knobs run-shell-tests.sh's own --pr post
#                             uses; kept identical so the two posting paths
#                             behave the same under the same overrides
#
# FALLBACK: if the VM runner is unavailable for ANY reason (VBoxManage
# missing, the venv python missing, no free clone slot, the guest
# unreachable, the guest checkout carrying host secrets it must never carry
# — see below), this script FAILS LOUDLY (never a silent green)
# and names the host invocation to run instead:
#   bash scripts/ci/run-shell-tests.sh --changed-since origin/main --pr <N>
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

MAX="${HIMMEL_VM_AR_MAX:-2}"
case "$MAX" in
    ''|*[!0-9]*|0)
        echo "after-report.sh: HIMMEL_VM_AR_MAX must be a positive integer, got '$MAX'" >&2
        exit 2
        ;;
esac

SOURCE_VM="${HIMMEL_VM_AR_SOURCE_VM:-ubuntu_new}"
SNAPSHOT="${HIMMEL_VM_AR_SNAPSHOT:-suite-ready-v4}"
VMS_JSON="$REPO_ROOT/scripts/lib/vms.json"

if [ -n "${HIMMEL_VM_AR_GUEST_USER:-}" ]; then
    GUEST_USER="$HIMMEL_VM_AR_GUEST_USER"
else
    # shellcheck disable=SC2034  # read by vm_ssh/vm_scp in the sourced lib
    GUEST_USER=$("$HIMMEL_VM_PYTHON" -c '
import json, sys
d = json.load(open(sys.argv[1]))
u = d.get(sys.argv[2], {}).get("user")
sys.exit(1) if not u else print(u)
' "$VMS_JSON" "$SOURCE_VM" 2>/dev/null) || fail "no literal 'user' set for '$SOURCE_VM' in scripts/lib/vms.json — that JSON field is the single line to fix"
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

# directly in the fetch URL (`https://x-access-token:$TOKEN@github.com/...`).
# shellcheck source=scripts/lib/load-dotenv.sh
. "$REPO_ROOT/scripts/lib/load-dotenv.sh"
load_dotenv himmel_github_token_vm
[ -n "${himmel_github_token_vm:-}" ] || fail "himmel_github_token_vm not set in the primary checkout's .env"
FETCH_URL="https://github.com/yotamleo-org/Himmel.git" # leak-allow: hostname the actual private repo this VM script fetches from # env-literal-ok: the VM suite fetches the one himmel repo
# shellcheck disable=SC2088 # a REMOTE path handed to guest_ssh's command
GUEST_DEST="~/himmel"

# prim-ok: this directory is created on the guest before himmel is staged there; the host's tmpdir cannot create it.
GUEST_TMP=$(guest_ssh "umask 077 && mktemp -d") \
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
LOCAL_LOG="/tmp/quiet-run-ar-${TICKET}-${TS}.log"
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
