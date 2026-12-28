#!/usr/bin/env bash
# evidence: bypass-service.sh on refuses, with exit 2 and a message naming the path, a symlink or a directory at ~/.himmel/state/bypass-service/restart-pending, so the file a symlink points at keeps its exact bytes, no unit is installed and nothing is restarted; a regular marker file still works
# verify: fix
# mutate: scripts/station-ops/bypass-service.sh:37
set -u
# not-shown: a real systemd or launchd manager and a real login home (https://www.freedesktop.org/software/systemd/man/latest/systemctl.html); the manager is a stub and the home a scratch directory

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE HANDOVER_DIR CLAUDECODE HIMMEL_WORKER_SESSION_TABS
src="$PWD"
OPS=scripts/station-ops
[ -f "$src/$OPS/bypass-service.sh" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-11123.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

g() { git -c user.name=t -c user.email=t@t "$@"; }

mk() {
    D="$w/$1"; R="$D/repo"; B="$D/bucket"; H="$D/home"; BIN="$D/bin"; U="$D/units"
    mkdir -p "$R/$OPS/units" "$R/scripts/himmelctl/lib" "$R/scripts/lib" "$B/bypass-queue" "$H" "$BIN" "$U"
    local f
    for f in bypass-launchd.sh bypass-service.sh bypass-flag-tiers.tsv units/himmel-bypass-launchd.service units/com.himmel.bypass-launchd.plist; do
        [ -f "$src/$OPS/$f" ] && cp "$src/$OPS/$f" "$R/$OPS/$f"
    done
    cp "$src/scripts/himmelctl/lib/bypass-flags.json" "$R/scripts/himmelctl/lib/"
    cp "$src/scripts/lib/handover-path.sh" "$R/scripts/lib/"
    { g -C "$R" init -q && g -C "$R" add -A && g -C "$R" commit -q --no-verify --no-gpg-sign -m seed; } || fail "fixture repo"
    printf '#!/bin/sh\nprintf "systemctl %%s\\n" "$*" >> "%s/calls"\nexit 0\n' "$D" > "$BIN/systemctl"
    printf '#!/bin/sh\nexit 0\n' > "$BIN/loginctl"
    chmod +x "$BIN/systemctl" "$BIN/loginctl"
    : > "$D/calls"
    M="$H/.himmel/state/bypass-service/restart-pending"
    mkdir -p "$(dirname "$M")"
}
run_on() {
    env HOME="$H" PATH="$BIN:$PATH" HIMMELCTL_SYSTEMD_USER_UNIT_DIR="$U" BYPASSD_SERVICE_OS=Linux BYPASSD_CONFIRM_SECS=1 \
        bash "$R/$OPS/bypass-service.sh" on --bucket "$B" 2>&1
}

mk sym
printf 'victim bytes\n' > "$D/victim"
before="$(cksum < "$D/victim")"
ln -s "$D/victim" "$M"
echo "1. on with a symlink planted at restart-pending, pointing at a file holding 'victim bytes'"
out="$(run_on)"; rc=$?
echo "   exit $rc: $out"
[ "$rc" -eq 2 ] || fail "on exited $rc with a symlink at restart-pending, not 2"
case "$out" in *"$M"*) ;; *) fail "the refusal does not name $M" ;; esac
[ "$(cksum < "$D/victim")" = "$before" ] || fail "the file the symlink points at changed: on wrote through the symlink"
[ -L "$M" ] || fail "the symlink was removed"
[ ! -e "$U/himmel-bypass-launchd.service" ] || fail "a unit was installed despite the refusal"
[ -f "$D/calls" ] && [ ! -s "$D/calls" ] || fail "the service manager was called despite the refusal"
echo "   target bytes unchanged, symlink left, no unit installed, no manager call"

mk dir
mkdir "$M"
echo "2. on with a directory at restart-pending"
out="$(run_on)"; rc=$?
echo "   exit $rc"
[ "$rc" -eq 2 ] || fail "on exited $rc with a directory at restart-pending, not 2"
case "$out" in *"$M"*) ;; *) fail "the refusal does not name $M" ;; esac
[ ! -s "$D/calls" ] || fail "the service manager was called despite the refusal"
[ ! -e "$U/himmel-bypass-launchd.service" ] || fail "a unit was installed despite the refusal"

mk reg
printf 'old\n' > "$M"
echo "3. control: on with a regular marker file"
out="$(run_on)"; rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "on exited $rc with a regular marker file, not 0: $out"
[ -f "$U/himmel-bypass-launchd.service" ] || fail "no unit installed with a regular marker file"
[ ! -e "$M" ] || fail "the regular marker was not cleared after the restart"
grep -q '^systemctl --user restart ' "$D/calls" || fail "the regular marker did not lead to a restart"
echo "EVIDENCE-CLAIM holds"
exit 0
