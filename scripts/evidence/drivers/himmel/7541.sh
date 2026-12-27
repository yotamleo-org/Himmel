#!/usr/bin/env bash
# evidence: A resume handover whose first twenty lines are larger than a pipe buffer is still preferred over another file of the same ticket, so arm-resume picks it instead of refusing the ticket as ambiguous.
# verify: fix
# mutate: scripts/telegram/auto-action.sh::head -20 "$_f" 2>/dev/null | grep -iE
# not-shown: native Mac shell-lint checks and live message delivery. Thread lookup and sending use local stubs.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/telegram/auto-action.sh ] || fail "the executor is absent at this ref"
tmp="$(mktemp -d "${TMPDIR:?}/handover-7541.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/home" "$tmp/handovers"

{
    printf -- '---\ntype: handover\n---\n' &&
    awk 'BEGIN { s = "x"; for (i = 0; i < 20; i++) s = s s; print s }'
} > "$tmp/handovers/ACME-1-resume.md" || fail "the large handover was not written"
printf -- '---\ntype: design\n---\n' > "$tmp/handovers/ACME-1-design.md" || fail "the second file was not written"

printf '#!/bin/sh\necho fixture\n' > "$tmp/thread"
printf '#!/bin/sh\necho "sent fixture (stub)"\n' > "$tmp/send"
chmod +x "$tmp/thread" "$tmp/send" || fail "cannot prepare the local stubs"

out="$(HOME="$tmp/home" HANDOVER_DIR="$tmp/handovers" \
    AUTO_ACTION_THREAD_CMD="$tmp/thread" AUTO_ACTION_SEND_CMD="$tmp/send" \
    bash scripts/telegram/auto-action.sh arm-resume ACME-1 smart 2>&1)"
rc=$?
echo "arm-resume ACME-1: exit $rc"
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || fail "the large handover was not preferred"
case "$out" in
    *"resolved=ACME-1-resume.md"*) ;;
    *) fail "another file was resolved" ;;
esac
echo "EVIDENCE-CLAIM holds"
