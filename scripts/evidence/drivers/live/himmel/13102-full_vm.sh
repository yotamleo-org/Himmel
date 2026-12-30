#!/usr/bin/env bash
# runs-on: station
# standalone-cli: operator — run by hand as LIVE_VM=<guest> LIVE_PORT=<port> bash <this file> to check a live full VM
# Platform guard (posix-bash): POSIX bash 3.2+; drives the clone named in LIVE_VM on LIVE_PORT through ssh and guest-exec.sh.
set -uo pipefail

TREE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../../.." && pwd)"
LOOP="$TREE/scripts/vm/builder-vm-loop.sh"
GEXEC="$TREE/scripts/vm/guest-exec.sh"
SESSION="live-check-$$"
SCRATCH=""
GUEST_DIR="\$HOME/himmel-live-check/$SESSION"

claim_fails() {
    printf 'LIVE-CLAIM fails: %s\n' "$1"
    exit 1
}

cleanup() {
    [ -z "${LIVE_VM:-}" ] || bash "$GEXEC" "$LIVE_VM" -- "rm -rf \"$GUEST_DIR\"" >/dev/null 2>&1
    [ -z "$SCRATCH" ] || rm -rf "$SCRATCH"
    return 0
}
trap cleanup EXIT

sha256_of() { { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1; }

local_listing() {
    local f m
    (
        cd "$SCRATCH/wt" || exit 1
        git ls-files -co --exclude-standard | LC_ALL=C sort | while IFS= read -r f; do
            m=644
            [ ! -x "$f" ] || m=755
            printf './%s %s %s\n' "$f" "$m" "$(sha256_of <"$f")"
        done
    )
}

guest_listing() {
    bash "$GEXEC" "$LIVE_VM" -- "cd \"$GUEST_DIR\" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do m=\$(stat -c %a \"\$f\" 2>/dev/null || stat -f %Lp \"\$f\"); h=\$(sha256sum \"\$f\" 2>/dev/null || shasum -a 256 \"\$f\"); printf '%s %s %s\\n' \"\$f\" \"\$m\" \"\${h%% *}\"; done" | tr -d '\r'
}

compare() {
    local stage="$1" want got diff_out
    want="$SCRATCH/want.txt"
    got="$SCRATCH/got.txt"
    local_listing >"$want" || claim_fails "cannot list the scratch repository"
    guest_listing >"$got" || claim_fails "$stage: cannot read the guest folder back through guest-exec.sh"
    [ -s "$got" ] || claim_fails "$stage: the guest folder is empty or missing"
    if ! diff_out="$(diff "$want" "$got")"; then
        claim_fails "$stage: $(printf '%s' "$diff_out" | grep '^[<>]' | head -n 4 | tr '\n' ';')"
    fi
}

{ [ -f "$LOOP" ] && grep -q '^# loop-lib: 1$' "$LOOP"; } || claim_fails "the loop has no copy library"
[ -n "${LIVE_VM:-}" ] && [ -n "${LIVE_PORT:-}" ] || claim_fails "LIVE_VM or LIVE_PORT is not set"
[ -f "$GEXEC" ] || claim_fails "the exported tree has no guest-exec.sh"

TMPDIR="${TMPDIR:-$HOME/himmel_tmp}"
mkdir -p "$TMPDIR" || claim_fails "cannot make the scratch parent folder"
# shellcheck source=../../../../lib/prim.sh
. "$TREE/scripts/lib/prim.sh"
SCRATCH="$(tmpdir)" || claim_fails "cannot make a scratch folder"
mkdir -p "$SCRATCH/wt/dir" "$SCRATCH/state" || claim_fails "cannot make the scratch repository"
git -C "$SCRATCH/wt" init -q || claim_fails "cannot start the scratch repository"
printf 'alpha\n' >"$SCRATCH/wt/a.txt"
printf '#!/bin/sh\necho b\n' >"$SCRATCH/wt/b.sh"
printf 'gone soon\n' >"$SCRATCH/wt/c.txt"
printf 'nested\n' >"$SCRATCH/wt/dir/d.txt"
git -C "$SCRATCH/wt" add -A || claim_fails "cannot stage the scratch repository"

export HIMMEL_TMP_ROOT="$SCRATCH/state"
STEP_LOG="$SCRATCH/loop.log"

refusal_of() {
    (
        # shellcheck source=../../../../vm/builder-vm-loop.sh
        . "$LOOP" || exit 9
        declare -F prove_secrets >/dev/null || exit 9
        prove_secrets "$1"
    ) >>"$STEP_LOG" 2>&1
}

mkdir -p "$SCRATCH/clean" "$SCRATCH/secret" || claim_fails "cannot make the scratch trees"
printf 'ok\n' >"$SCRATCH/clean/a.txt"
printf 'S=1\n' >"$SCRATCH/secret/.env"
rc=0
refusal_of "$SCRATCH/secret" || rc=$?
[ "$rc" -eq 3 ] || claim_fails "the loop does not refuse a committed secret before a proof (exit $rc)"
refusal_of "$SCRATCH/clean" || claim_fails "the loop refuses a clean tree before a proof"

copy_step() {
    (
        # shellcheck source=../../../../vm/builder-vm-loop.sh
        . "$LOOP" || exit 1
        export G_SESSION="$SESSION" G_VM="$LIVE_VM" G_TARGET=vbox G_PORT="$LIVE_PORT" G_CLONE=1
        export G_WT="$SCRATCH/wt" G_DIR="$GUEST_DIR"
        mkdir -p "$STATE_DIR" || exit 1
        push_changes "$1"
    ) >>"$STEP_LOG" 2>&1
}

copy_step full || claim_fails "the first copy to the guest failed: $(tail -n 2 "$STEP_LOG" | tr '\n' ' ')"
compare "after the first copy"

printf 'alpha changed\n' >"$SCRATCH/wt/a.txt"
chmod +x "$SCRATCH/wt/dir/d.txt"
rm -f "$SCRATCH/wt/c.txt"
git -C "$SCRATCH/wt" add -A

copy_step delta || claim_fails "the second copy to the guest failed: $(tail -n 2 "$STEP_LOG" | tr '\n' ' ')"
compare "after the second copy"

cleanup
trap - EXIT
printf 'LIVE-CLAIM holds\n'
exit 0
