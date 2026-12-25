#!/usr/bin/env bash
# evidence: a chief tick pool pass that runs past its 300 s cap leaves a pool-timeout row, a timeout fingerprint and an unavailable timeout queue head, next-dispatchable gets a 270 s deadline so a slow pass cuts itself first, and not-ready.sh (the status page's dispatcher-pass panel) shows the capped pass as its banner
# verify: fix
# mutate: scripts/handover/chief-kit/tick.sh::pd_script='cc="${2%.rows}.closecand"; nd=${NEXT_DISPATCH_DEADLINE:-}; case "$nd" in ""|*[!0-9]*) nd=270 ;; *) [ "$nd" -gt 0 ] && [ "$nd" -lt 270 ] || nd=270 ;; esac; NEXT_DISPATCH_DEADLINE=$nd timeout -k 2 300 bash "$1" "${@:7}" >"$2.$$" 2>/dev/null; rc=$?; if [ "$rc" -eq 0 ] && rm -f "$cc" && mv -f "$2.$$" "$2"; then printf "%s\n" "$3" >"${2%.rows}.fp"; timeout -k 2 60 python3 -I -c "$4" "$2" "$5" "$6" >"$cc.$$" 2>/dev/null && mv -f "$cc.$$" "$cc"; rm -f "$cc.$$"; elif [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then rm -f "$cc"; printf "# pool-timeout POOL-TIMEOUT next-dispatchable ran past cap=300s nothing-was-judged %s\n" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$2.$$" && mv -f "$2.$$" "$2" && printf "timeout\n" >"${2%.rows}.fp"; fi; rm -f "$2.$$"'
set -u
# not-shown: a real next-dispatchable pass on a loaded station (the tick-queue suite stubs it and shims the 300 s cap of https://www.gnu.org/software/coreutils/ to 1 s), and the status page render, which lives in the state repo and prints the not-ready.sh banner shown here

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
cd "$ROOT" || fail "no checkout"

suite=scripts/handover/chief-kit/test-tick-queue.sh
[ -f "$suite" ] || fail "the tick-queue suite is absent"
echo "== $suite (the tick pool pass rows)"
out="$(bash "$suite" 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(ok|FAIL) - T1[23]|failure'
bad=""
for row in 'T12 RED: the snapshot read gets a deadline under the 300 s cap' 'T13 RED: a pass killed at its cap leaves a pool-timeout row' \
    'T13: the capped pass leaves a fingerprint no input matches' 'T13: the tick that waited reads the capped snapshot as unavailable timeout'; do
    printf '%s\n' "$out" | grep -qF -- "ok - $row" || bad="$bad [$row]"
done

echo "== not-ready.sh on a capped pass (what the status page shows)"
w="$(mktemp -d "${TMPDIR:?}/ev-12984.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/mirror/HIMMEL" "$w/state" "$w/specs"
printf '# chief\n\n## Live state\n' > "$w/doc.md"
printf '%s-8020\n' HIMMEL > "$w/keys"
snap="$w/state/tick-pool-$(printf '%s\n%s' "$w/doc.md" "$w/mirror" | cksum | cut -d' ' -f1)"
printf '# pool-timeout POOL-TIMEOUT next-dispatchable ran past cap=300s nothing-was-judged 2026-11-28T04:18:00Z\n' > "$snap.rows"
printf 'timeout\n' > "$snap.fp"
nr="$(HIMMEL_TEST_FIXTURE=1 NOT_READY_STATE_DIR="$w/state" NOT_READY_PRIMARY="$w" \
    bash scripts/handover/chief-kit/not-ready.sh --doc "$w/doc.md" --keys "$w/keys" --version v1.1.3 --mirror "$w/mirror" --specs "$w/specs" 2>&1)"
printf '%s\n' "$nr" | sed -n '1,2p'
printf '%s\n' "$nr" | grep -qF 'banner=# pool-timeout POOL-TIMEOUT next-dispatchable ran past cap=300s' || bad="$bad [not-ready banner]"

[ "$rc" -eq 0 ] || bad="$bad [suite exit $rc]"
[ -z "$bad" ] || fail "missing:$bad"
echo "EVIDENCE-CLAIM holds"
exit 0
