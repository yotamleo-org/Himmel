#!/usr/bin/env bash
# evidence: tmp-reap --apply keeps a dead session dir that a systemd user .service or drop-in under XDG_DATA_HOME names, and reaps a dead session dir that nothing names.
# verify: fix
# not-shown: a real systemd user manager reading these units (https://www.freedesktop.org/software/systemd/man/latest/systemd.unit.html); the unit files are synthetic
# mutate: scripts/tmp-reap.sh::local d="${XDG_DATA_HOME:-$h/.local/share}"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/tmp-reap.sh ] || fail "no tmp-reap at this ref"
[ -r /proc/self/stat ] || fail "no /proc on this host, so nothing was checked"
src="$PWD"

w="$(mktemp -d "${TMPDIR:?}/ev-12934.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT

dk="$w/disk"
units="$w/data/systemd/user"
mkdir -p "$dk/session.svc/sub" "$dk/session.drop/sub" "$dk/session.ctl/sub" "$units/a.service.d" "$w/tmp" "$w/sessions" "$w/h" || fail "fixture"
for n in svc drop ctl; do echo x > "$dk/session.$n/sub/f"; done
printf '[Service]\nWorkingDirectory=%s/session.svc\n' "$dk" > "$units/a.service"
printf '[Service]\nEnvironment=TMPDIR=%s/session.drop\n' "$dk" > "$units/a.service.d/10-tmp.conf"
find "$dk" -exec touch -t 200001010000 {} +
git init -q "$w/repo" || fail "fixture repo"

export TMP_REAP_GO_FILE="$w/tmp-reap.go" TMP_REAP_MACHINE_ID=test-machine
HIMMEL_TMP_ROOT="$dk" bash "$src/scripts/tmp-reap.sh" --allow > /dev/null || fail "--allow failed"
echo "1. tmp-reap --apply; under XDG_DATA_HOME a .service names session.svc and a drop-in names session.drop"
env HIMMEL_TMP_ROOT="$dk" TMP_REAP_TMP_ROOT="$w/tmp" TMP_REAP_ARCHIVE_ROOT="$w/archive" TMP_REAP_SESSIONS_DIR="$w/sessions" \
    TMP_REAP_STATUS_FILE="$w/state/last.json" TMP_REAP_T3_BIN="$w/no-t3" TMP_REAP_REPO="$w/repo" TMP_REAP_HOME="$w/h" \
    TMP_REAP_CRONTAB="$w/no-crontab" TMP_REAP_ATQ="$w/no-atq" XDG_CONFIG_HOME="$w/config" XDG_DATA_HOME="$w/data" \
    bash "$src/scripts/tmp-reap.sh" --apply > "$w/reap.log" 2>&1
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "tmp-reap --apply exited $rc"
for n in svc drop ctl; do
    state=reaped
    [ ! -e "$dk/session.$n/sub/f" ] || state=kept
    echo "   session.$n $state"
done
[ ! -e "$dk/session.ctl/sub/f" ] || fail "the unnamed folder was not reaped, so the run shows nothing"
[ -e "$dk/session.svc/sub/f" ] || fail "the folder the .service names was deleted"
[ -e "$dk/session.drop/sub/f" ] || fail "the folder the drop-in names was deleted"
echo "EVIDENCE-CLAIM holds"
