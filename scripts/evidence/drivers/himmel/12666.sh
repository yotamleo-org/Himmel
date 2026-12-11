#!/usr/bin/env bash
# evidence: after qmd-bin.sh records the pin ref, a shallow pinned qmd fork checkout is not read as unpushed, and a real local commit still is.
# not-shown: the full qmd_install run on the fresh, update and already-served paths (test-qmd-bin.sh, pin ref block) and the bun build
# not-shown: uninstall.sh --purge-state itself, which stays unchanged, and macOS
set -u

WORK="$(mktemp -d "${TMPDIR:?}/ev-12666.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf -- "$WORK"' EXIT
g() { git -c user.name=t -c user.email=t@example.invalid -c protocol.file.allow=always "$@"; }

g init -q "$WORK/origin"
g -C "$WORK/origin" config uploadpack.allowAnySHA1InWant true
echo '{}' > "$WORK/origin/package.json"
g -C "$WORK/origin" add -A
g -C "$WORK/origin" commit -q -m pinned
pin="$(git -C "$WORK/origin" rev-parse HEAD)"

fork="$WORK/fork"
g init -q "$fork"
g -C "$fork" remote add origin "file://$WORK/origin"
g -C "$fork" fetch -q --depth 1 origin "$pin"
g -C "$fork" checkout -q "$pin"
landed="$(git -C "$fork" rev-parse --verify "HEAD^{commit}" 2>/dev/null)" || landed=""
if [ -z "$landed" ] || [ "$landed" != "$pin" ]; then
    echo "EVIDENCE-CLAIM fails: the shallow pinned checkout did not land on the pinned commit"
    exit 1
fi

# shellcheck source=/dev/null
. scripts/lib/qmd-bin.sh
if command -v _qmd_record_pin_ref >/dev/null 2>&1; then
    QMD_FORK_DIR="$fork" QMD_FORK_REF="$pin" _qmd_record_pin_ref
else
    echo "   _qmd_record_pin_ref is not defined in qmd-bin.sh"
fi

unpushed() { git -C "$1" log HEAD --branches --not --remotes --format=%h || echo git-log-failed; }
echo "1. pinned fork as the uninstall guard reads it (git log HEAD --branches --not --remotes)"
left="$(unpushed "$fork")"
echo "   unpushed commits: ${left:-none}"

echo "2. the same fork after one real local commit"
g -C "$fork" commit -q --allow-empty -m "user work"
mine="$(unpushed "$fork")"
echo "   unpushed commits: ${mine:-none}"

bad=""
[ -z "$left" ] || bad="$bad pinned-commit-reads-as-unpushed"
[ "$mine" = "$(git -C "$fork" rev-parse --short HEAD)" ] || bad="$bad local-commit-not-reported"
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
