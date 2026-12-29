#!/usr/bin/env bash
# evidence: a red-main postmortem probe killed at its deadline leaves nothing in the temp folder, and the next full run reports the red run and keeps no scratch.
# not-shown: the live tick, the real GitHub API, the real /tmp, the other leftover families, and macOS.
# mutate: scripts/handover/chief-kit/red-main-postmortem.sh::work="$state.work"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree=$PWD
probe="$tree/scripts/handover/chief-kit/red-main-postmortem.sh"
[ -f "$probe" ] || fail "run this driver from the repository root"
work="$(mktemp -d "${TMPDIR:?}/ev-11773.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/tmp" "$work/state" "$work/home" || fail "no scratch roots"

printf '900\taaaa\tfailure\n899\tbbbb\tsuccess\n' >"$work/runs"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n[ "${2:-}" = list ] && { cat "%s/runs"; exit 0; }\n[ -f "%s/fast" ] && exit 0\nexec sleep 5\n' "$work" "$work" >"$work/gh"
chmod +x "$work/gh"

run() {
    HOME="$work/home" TMPDIR="$work/tmp" RED_MAIN_GH="$work/gh" RED_MAIN_REPO="$tree" RED_MAIN_STATE="$work/state/seen" "$@"
}

echo "1. probe killed during the artifact download"
run timeout -s KILL 2 bash "$probe" >/dev/null 2>&1
rc=$?
left="$(ls -A "$work/tmp")"
if [ -z "$left" ]; then state=empty; else state="has leftovers"; fi
echo "   exit $rc, temp folder: $state"
[ "$rc" = 137 ] || fail "the probe was not killed at its bound"
[ -z "$left" ] || fail "the killed probe left scratch in the temp folder"

echo "2. next full run"
: >"$work/fast"
out="$(run bash "$probe" 2>/dev/null)"
extra="$(find "$work/state" -mindepth 1 ! -name seen ! -name seen.lock)"
echo "   $out"
if [ -z "$extra" ]; then state=none; else state=some; fi
echo "   extra files beside the seen file: $state"
case "$out" in "red-main run 900 unknown: no failing-suite list"*) ;; *) fail "the full run did not report the red run" ;; esac
[ -z "$extra" ] || fail "scratch was left beside the seen file"
[ -z "$(ls -A "$work/tmp")" ] || fail "the full run left scratch in the temp folder"
echo "EVIDENCE-CLAIM holds"
