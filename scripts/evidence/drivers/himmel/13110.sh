#!/usr/bin/env bash
# evidence: launch checks fail closed on an existing unreadable or corrupt Codex bank cache
# verify: fix
# mutate: scripts/t3/launch-preflight.sh::"cache unreadable"*::+1
# not-shown: a real operator bank cache and macOS; the records are synthetic and built in the bwrap sandbox (https://github.com/containers/bubblewrap)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-13110.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'chmod -R u+rwx "$w" 2>/dev/null; rm -rf "$w"' EXIT
mkdir -p "$w/repo" "$w/home"
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/lint.sh"
printf '# launch brief\nROUTE: build\n\n> **Writes:** scripts/t3/x.sh\n' > "$w/brief.md"
export HOME="$w/home" UNGUARDED_LAUNCH_OK=1

pf() {
    CODEX_USAGE_CACHE="$w/bank.json" LAUNCH_PREFLIGHT_LINT="$w/lint.sh" LAUNCH_PREFLIGHT_NO_FETCH=1 \
        bash scripts/t3/launch-preflight.sh check "$w/brief.md" --repo "$w/repo" --instance codex_x 2>&1
}

echo "1. bank cache absent (fresh start) -> launch not refused"
rm -f "$w/bank.json"
out="$(pf)"; rc=$?
echo "   rc=$rc"
[ "$rc" -eq 0 ] || fail "an absent bank cache was refused (rc $rc)"

echo "2. bank cache present but corrupt JSON -> refused"
echo '{not json' > "$w/bank.json"
out="$(pf)"; rc=$?
echo "   rc=$rc"
[ "$rc" -eq 1 ] || fail "a corrupt bank cache was not refused (rc $rc)"
case "$out" in *"BANK unreadable"*) ;; *) fail "the refusal does not name the bank cache" ;; esac

echo "3. bank cache valid -> launch; present but unreadable (chmod 000) -> refused"
printf '{"capturedAt":"%s","limits":[{"usedPercent":10,"windowDurationMins":10080,"resetsAt":"2099-01-01T00:00:00Z"}]}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$w/bank.json"
out="$(pf)"; rc=$?
echo "   valid cache rc=$rc"
[ "$rc" -eq 0 ] || fail "a valid bank cache was refused (rc $rc)"
chmod 000 "$w/bank.json"
out="$(pf)"; rc=$?
chmod 600 "$w/bank.json"
echo "   chmod 000 rc=$rc"
if [ "$(id -u)" = 0 ]; then
    echo "   skipped: running as root, chmod 000 is not enforced"
else
    [ "$rc" -eq 1 ] || fail "an unreadable bank cache was not refused (rc $rc)"
    case "$out" in *"BANK unreadable"*) ;; *) fail "the unreadable refusal does not name the bank cache" ;; esac
fi

echo "EVIDENCE-CLAIM holds"
exit 0
