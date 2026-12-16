#!/usr/bin/env bash
# evidence: T3 instances get a disk TMPDIR, and tmp-reap removes unused /tmp scratch files, test leftovers (cgroup-*, status-drift-state) and empty session dirs while keeping held ones and session.t3-*.
# not-shown: a live T3 server reading these settings, the real T3 settings file, the real /tmp, the cron install, and macOS.
# mutate: scripts/tmp-reap.sh:53
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree=$PWD
[ -f "$tree/scripts/tmp-reap.sh" ] || fail "run this driver from the repository root"
work="$(mktemp -d "${TMPDIR:?}/ev-11773.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
work="$(cd "$work" && pwd -P)" || fail "no scratch directory"
hold=""
trap '[ -z "$hold" ] || kill "$hold" 2>/dev/null; rm -rf "$work"' EXIT
mkdir -p "$work/home" "$work/tmp" "$work/disk" || fail "no scratch roots"

printf '#!/usr/bin/env bash\nexit 0\n' >"$work/none.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n[ "${2:-}" = --mcp-config ] || echo "/stable/h/$1.json"\n' >"$work/resolver.sh"
chmod +x "$work/resolver.sh"
printf '{"providerInstances":{}}' >"$work/settings.json"

id=claudeAgent_a
t3dirp="$work/disk/session.t3-$id"
echo "1. provider-instances --apply"
HOME="$work/home" HIMMEL_TMP_ROOT="$work/disk" T3_PI_PROFILES=a T3_PI_RESOLVER="$work/resolver.sh" \
    T3_PI_AGY_PROFILES="$work/none.sh" T3_PI_CODEX_PROFILES="$work/none.sh" \
    bash "$tree/scripts/t3/provider-instances.sh" --apply --settings-file "$work/settings.json" >/dev/null 2>&1 || fail "the apply failed"
got="$(jq -r --arg i "$id" '.providerInstances[$i].environment // [] | map(select(.name | endswith("TMPDIR"))) | map("\(.name)=\(.value)") | sort | join(" ")' "$work/settings.json")"
got="${got//"$work"/<work>}"
echo "   $id: ${got:-no temp dir entry}"
want="CLAUDE_CODE_TMPDIR=/tmp"
want="$want TMPDIR=<work>/disk/session.t3-$id"
[ "$got" = "$want" ] || fail "the instance has no disk TMPDIR"
[ -d "$t3dirp" ] || fail "the TMPDIR directory was not made"

echo "2. tmp-reap --apply over a scratch /tmp and temp root"
for f in gh-read.unused gh-read.held tmp.other; do printf 'x\n' >"$work/tmp/$f"; touch -t 200001010000 "$work/tmp/$f"; done
for f in cgroup-order-unused status-drift-state.unused; do printf 'x\n' >"$work/tmp/$f"; touch -t 200001010000 "$work/tmp/$f"; done
mkdir -p "$work/disk/session.empty"
touch -d '3 hours ago' "$work/disk/session.empty"
touch -t 200001010000 "$t3dirp"
( exec 3<"$work/tmp/gh-read.held"; exec sleep 60 ) &
hold=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    [ "$(readlink "/proc/$hold/fd/3" 2>/dev/null)" != "$work/tmp/gh-read.held" ] || break
    sleep 0.1
done
[ "$(readlink "/proc/$hold/fd/3" 2>/dev/null)" = "$work/tmp/gh-read.held" ] || fail "the holder never opened its file"
HOME="$work/home" HIMMEL_TMP_ROOT="$work/disk" TMP_REAP_TMP_ROOT="$work/tmp" TMP_REAP_ARCHIVE_ROOT="$work/archive" \
    TMP_REAP_SESSIONS_DIR="$work/sessions" TMP_REAP_STATUS_FILE="$work/status.json" TMP_REAP_T3_BIN="$work/no-t3" \
    TMP_REAP_REPO="$work/no-repo" TMP_REAP_CRONTAB="$work/no-crontab" TMP_REAP_ATQ="$work/no-atq" \
    bash "$tree/scripts/tmp-reap.sh" --apply >"$work/reap.out" 2>&1
rc=$?
state() { if [ -e "$1" ]; then echo kept; else echo removed; fi; }
unused="$(state "$work/tmp/gh-read.unused")"
held="$(state "$work/tmp/gh-read.held")"
other="$(state "$work/tmp/tmp.other")"
empty="$(state "$work/disk/session.empty")"
t3dir="$(state "$t3dirp")"
left="$(state "$work/tmp/cgroup-order-unused")/$(state "$work/tmp/status-drift-state.unused")"
echo "   test leftovers cgroup-order/status-drift-state: $left"
echo "   exit $rc: unused gh-read file $unused, held file $held, tmp.* $other, empty session $empty, session.t3 $t3dir"
[ "$rc" = 0 ] || { sed "s|$work|<work>|g" "$work/reap.out"; fail "tmp-reap exited $rc"; }
[ "$unused $held $other $empty $t3dir" = "removed kept kept removed kept" ] || fail "the reaper left or removed the wrong entries"
[ "$left" = "removed/removed" ] || fail "the reaper left unused test leftovers in /tmp"
echo "EVIDENCE-CLAIM holds"
