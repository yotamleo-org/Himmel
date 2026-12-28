#!/usr/bin/env bash
set -uo pipefail
unset HANDOVER_DIR HIMMEL_WORKER_SESSION_TABS

REPO_ROOT="$(git rev-parse --show-toplevel)"
OPS=scripts/station-ops
PASS=0
FAIL=0
pass() { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        got: %s\n' "$2"; FAIL=$((FAIL+1)); }
assert_contains() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1" "$3" ;; esac; }
assert_absent() { case "$3" in *"$2"*) fail "$1" "$3" ;; *) pass "$1" ;; esac; }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "$3"; fi; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/bypass-service-test.XXXXXX")" || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf "$tmp"' EXIT

g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@"; }

mk() {
    D="$tmp/$1"; R="$D/repo"; B="$D/bucket"; Q="$B/bypass-queue"; H="$D/home"; BIN="$D/bin"; U="$D/units"
    mkdir -p "$R/$OPS/units" "$R/scripts/himmelctl/lib" "$Q" "$H" "$BIN" "$U"
    local f
    for f in bypass-launchd.sh bypass-service.sh bypass-flag-tiers.tsv units/himmel-bypass-launchd.service units/com.himmel.bypass-launchd.plist; do
        [ -f "$REPO_ROOT/$OPS/$f" ] && cp "$REPO_ROOT/$OPS/$f" "$R/$OPS/$f"
    done
    cp "$REPO_ROOT/scripts/himmelctl/lib/bypass-flags.json" "$R/scripts/himmelctl/lib/bypass-flags.json"
    mkdir -p "$R/scripts/lib" "$R/scripts/hooks" && cp "$REPO_ROOT/scripts/lib/handover-path.sh" "$R/scripts/lib/handover-path.sh"
    cp "$REPO_ROOT/scripts/hooks/t3-maintainer-lib.sh" "$R/scripts/hooks/t3-maintainer-lib.sh"
    g -C "$R" init -q && g -C "$R" add -A && g -C "$R" commit -q -m seed
    cat > "$BIN/systemctl" <<'STUB'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >> "$STUB_DIR/calls"
[ "${1:-}" = --user ] && shift
verb=${1:-}; shift
case $verb in enable|disable|restart|try-restart|reset-failed|is-enabled|is-active|show)
    case " $* " in *" himmel-bypass-launchd.service "*) ;; *) echo "stub: wrong unit: $*" >&2; exit 5 ;; esac ;;
esac
case $verb in
    daemon-reload) [ -z "${STUB_RELOAD_FAIL:-}" ] || { echo "stub: daemon-reload failed" >&2; exit 1; } ;;
    is-enabled) [ -e "$STUB_DIR/enabled" ] && { echo enabled; exit 0; }; echo disabled; exit 1 ;;
    is-active) [ -e "$STUB_DIR/active" ] && { echo active; exit 0; }; echo inactive; exit 3 ;;
    enable) touch "$STUB_DIR/enabled"; case " $* " in *" --now "*) touch "$STUB_DIR/active" ;; esac ;;
    disable) rm -f "$STUB_DIR/enabled"; case " $* " in *" --now "*) rm -f "$STUB_DIR/active" ;; esac ;;
    restart) touch "$STUB_DIR/active"; [ -z "${STUB_LOADED:-}" ] || printf '%s\n' "$STUB_LOADED" > "$STUB_Q/.loaded" ;;
    try-restart) [ -e "$STUB_DIR/active" ] || exit 0; [ -z "${STUB_LOADED:-}" ] || printf '%s\n' "$STUB_LOADED" > "$STUB_Q/.loaded" ;;
    show) echo "MainPID=4242"; echo "ActiveEnterTimestamp=Tue 2026-11-24 21:00:00 CET" ;;
esac
exit 0
STUB
    cat > "$BIN/loginctl" <<'STUB'
#!/usr/bin/env bash
printf 'loginctl %s\n' "$*" >> "$STUB_DIR/calls"
case ${1:-} in
    enable-linger) [ -z "${STUB_LINGER_FAIL:-}" ] || { echo "Access denied" >&2; exit 1; }; touch "$STUB_DIR/linger" ;;
    show-user) [ -e "$STUB_DIR/linger" ] && echo yes || echo no ;;
esac
exit 0
STUB
    cat > "$BIN/launchctl" <<'STUB'
#!/usr/bin/env bash
printf 'launchctl %s\n' "$*" >> "$STUB_DIR/calls"
case ${1:-} in
    bootout|print|kickstart) case " $* " in *" gui/$(id -u)/com.himmel.bypass-launchd "*) ;; *) echo "stub: wrong target: $*" >&2; exit 5 ;; esac ;;
    bootstrap) { [ "$#" -eq 3 ] && [ "$2" = "gui/$(id -u)" ] && [ "$3" = "$HOME/Library/LaunchAgents/com.himmel.bypass-launchd.plist" ] && [ -f "$3" ]; } || { echo "stub: bad bootstrap: $*" >&2; exit 5; } ;;
esac
exit 0
STUB
    chmod +x "$BIN/systemctl" "$BIN/loginctl" "$BIN/launchctl"
    : > "$D/calls"
}
svc() {
    env -u CLAUDECODE BYPASSD_SERVICE_OS="${BYPASSD_SERVICE_OS:-Linux}" HOME="$H" PATH="$BIN:$PATH" HIMMELCTL_SYSTEMD_USER_UNIT_DIR="$U" STUB_DIR="$D" STUB_Q="$Q" \
        BYPASSD_CONFIRM_SECS=1 "$@" 2>&1
}
svc_run() { svc bash "$R/$OPS/bypass-service.sh" "$@"; }
svc_cc() {
    env CLAUDECODE=1 BYPASSD_SERVICE_OS="${BYPASSD_SERVICE_OS:-Linux}" HOME="$H" PATH="$BIN:$PATH" HIMMELCTL_SYSTEMD_USER_UNIT_DIR="$U" STUB_DIR="$D" STUB_Q="$Q" \
        BYPASSD_CONFIRM_SECS=1 STUB_LOADED="${STUB_LOADED:-}" bash "$R/$OPS/bypass-service.sh" "$@" 2>&1
}
cur_ids() {
    local f id out=""
    for f in $OPS/bypass-launchd.sh $OPS/bypass-flag-tiers.tsv scripts/himmelctl/lib/bypass-flags.json scripts/hooks/t3-maintainer-lib.sh \
        scripts/lib/load-dotenv.sh scripts/lib/himmel-secrets scripts/lib/test-run-guard scripts/lib/himmel-tmp.sh scripts/lib/portable-timeout.sh; do
        id=$(g -C "$R" rev-parse --verify -q "HEAD:$f") || id=-
        out+="${out:+/}$id"
    done
    printf '%s' "$out"
}
calls() { cat "$D/calls" 2>/dev/null; }
UNIT=himmel-bypass-launchd.service
PLIST=com.himmel.bypass-launchd.plist

echo "== the templates exist and render without a placeholder left =="
mk render
assert_eq "the systemd unit template is in the checkout" yes "$([ -f "$R/$OPS/units/$UNIT" ] && echo yes || echo no)"
assert_eq "the LaunchAgent template is in the checkout" yes "$([ -f "$R/$OPS/units/$PLIST" ] && echo yes || echo no)"
out=$(svc_run render --bucket "$B"); rc=$?
assert_eq "render of the systemd unit exits 0" 0 "$rc"
for want in "Restart=on-failure" "WatchdogSec=" "Type=notify" "NotifyAccess=all" "KillMode=process" "Environment=BYPASSD_SERVICE=1" \
    "--until forever" "--bucket $B" "$R/$OPS/bypass-launchd.sh" "WantedBy=default.target" "RestartPreventExitStatus=3" \
    "UnsetEnvironment=" "BYPASSD_SEND" "BYPASSD_LAUNCHER" "BYPASSD_CHILD_PASS" "BYPASSD_T3_BIN" "BYPASSD_T3_PROJECT" "BYPASSD_T3_SETTLE" "BYPASSD_T3_TIMEOUT" "T3M_DB" "T3CODE_HOME" "HIMMEL_PROFILE_SETTINGS_DIR" "RESOLVE_NODE_PROBE_DIRS" "RESOLVE_NODE_NVM_ROOT" "FNM_DIR" "BASH_ENV" "Environment=HOME=%h" "Environment=DBUS_SESSION_BUS_ADDRESS=unix:path=%t/bus" "Environment=TELEGRAM_ACCESS_PATH=%h/.claude/channels/telegram/access.json" \
    "Environment=BRIDGE_ROOT=%h/.claude/handover/bridge" \
    "ExecStart=/bin/bash -p " "Environment=PATH=/usr/local/bin:/usr/bin:/bin" "Environment=LC_ALL=C" "Environment=TZ=UTC" \
    "SHELLOPTS" "BASHOPTS" "PS4" "POSIXLY_CORRECT" "LOCPATH" "GCONV_PATH"; do
    assert_contains "the rendered unit has: $want" "$want" "$out"
done
assert_absent "the rendered unit has no @ placeholder left" "@" "$out"
assert_absent "the rendered unit drops NoNewPrivileges on purpose (workers keep sudo)" "NoNewPrivileges" "$out"
assert_absent "the rendered unit's PATH has no user directory" ".local/bin" "$(printf '%s\n' "$out" | grep '^Environment=PATH=')"
assert_absent "the rendered unit's PATH has no bun directory" ".bun/bin" "$(printf '%s\n' "$out" | grep '^Environment=PATH=')"
out=$(env -u CLAUDECODE BYPASSD_SERVICE_OS=Darwin HOME="$H" PATH="$BIN:$PATH" STUB_DIR="$D" bash "$R/$OPS/bypass-service.sh" render --bucket "$B" 2>&1); rc=$?
assert_eq "render of the LaunchAgent exits 0" 0 "$rc"
for want in "com.himmel.bypass-launchd" "RunAtLoad" "KeepAlive" "SuccessfulExit" "BYPASSD_SERVICE" "forever" "$B" "ThrottleInterval" \
    "TELEGRAM_ACCESS_PATH" "BRIDGE_ROOT" "<key>HOME</key>" "<string>-p</string>" "<key>LC_ALL</key>" "<key>TZ</key>"; do
    assert_contains "the rendered plist has: $want" "$want" "$out"
done
out_x=$(env -u CLAUDECODE BYPASSD_SERVICE_OS=Darwin HOME="$H/a&b<c" PATH="$BIN:$PATH" STUB_DIR="$D" bash "$R/$OPS/bypass-service.sh" render --bucket "$B" 2>&1)
assert_eq "RED 11031 CR: a HOME with XML characters renders a plist that parses back to the same HOME" "$H/a&b<c" "$(printf '%s' "$out_x" | python3 -I -c 'import plistlib, sys; print(plistlib.loads(sys.stdin.buffer.read())["EnvironmentVariables"]["HOME"], end="")' 2>&1)"
assert_absent "the rendered plist has no @ placeholder left" "@" "$out"
assert_absent "the rendered plist's PATH has no user directory" ".local/bin" "$(printf '%s\n' "$out" | grep -A1 '<key>PATH</key>')"

echo "== on writes the unit and turns it on; off writes the stop file and turns it off =="
mk onoff
touch "$Q/stop"
out=$(svc_run on --bucket "$B"); rc=$?
assert_eq "on exits 0" 0 "$rc"
assert_absent "on records no handover dir when the operator's shell has none" "handover_dir=" "$(cat "$H/.himmel/state/bypass-service/config" 2>/dev/null)"
assert_contains "RED B1: the rendered unit unsets HANDOVER_DIR, so the manager's value never reaches the daemon" "UnsetEnvironment=HANDOVER_DIR " "$(cat "$U/$UNIT" 2>/dev/null)"
assert_absent "RED B1: the unit pins no HANDOVER_DIR line" "HANDOVER_DIR=" "$(cat "$U/$UNIT" 2>/dev/null)"
assert_eq "on writes the unit file" yes "$([ -f "$U/$UNIT" ] && echo yes || echo no)"
assert_contains "on runs daemon-reload" "systemctl --user daemon-reload" "$(calls)"
assert_contains "on runs enable --now on the unit" "systemctl --user enable --now $UNIT" "$(calls)"
assert_contains "on enables lingering so a reboot brings it back" "loginctl enable-linger" "$(calls)"
assert_eq "on removes the stop file" no "$([ -e "$Q/stop" ] && echo yes || echo no)"
assert_contains "on remembers the bucket" "bucket=$B" "$(cat "$H/.himmel/state/bypass-service/config" 2>/dev/null)"
out=$(svc_run on); rc=$?
assert_eq "a second on, with no --bucket, reuses the remembered one and exits 0" 0 "$rc"
out=$(svc_run off); rc=$?
assert_eq "off exits 0" 0 "$rc"
assert_eq "off writes the stop file" yes "$([ -e "$Q/stop" ] && echo yes || echo no)"
assert_contains "off disables and stops the unit" "systemctl --user disable --now $UNIT" "$(calls)"
out=$(svc_run on --bucket "$B"); rc=$?
mk handover-dir
mkdir -p "$D/handovers" "$D/state/handovers"
out=$(HANDOVER_DIR="$D/handovers" svc_run on --bucket "$B")
assert_contains "on records the operator's HANDOVER_DIR in the config record" "handover_dir=$D/handovers" "$(cat "$H/.himmel/state/bypass-service/config" 2>/dev/null)"
assert_contains "RED 12284: on records worker_tabs=1 when the operator's shell has no switch" "worker_tabs=1" "$(cat "$H/.himmel/state/bypass-service/config" 2>/dev/null)"
mk worker-tabs
out=$(HIMMEL_WORKER_SESSION_TABS=1 svc_run on --bucket "$B")
assert_contains "RED 11164: on records worker_tabs=1 when the operator's shell has HIMMEL_WORKER_SESSION_TABS=1" "worker_tabs=1" "$(cat "$H/.himmel/state/bypass-service/config" 2>/dev/null)"
mk worker-tabs-other
out=$(HIMMEL_WORKER_SESSION_TABS=0 svc_run on --bucket "$B")
assert_absent "12284: on with the switch off (0) records no worker_tabs line" "worker_tabs=" "$(cat "$H/.himmel/state/bypass-service/config" 2>/dev/null)"
mk handover-rel
mkdir -p "$D/state/handovers"
out=$(cd "$R" && HANDOVER_DIR=../state/handovers svc_run on --bucket "$B"); rc=$?
assert_eq "RED 11031 CR: a relative HANDOVER_DIR that names an existing directory is resolved and the on succeeds" 0 "$rc"
assert_contains "RED 11031 CR: and the config record holds the absolute handover root, not a dropped pin" "handover_dir=$D/state/handovers" "$(cat "$H/.himmel/state/bypass-service/config" 2>/dev/null)"
mk handover-gone
out=$(HANDOVER_DIR="$D/no-such-handovers" svc_run on --bucket "$B"); rc=$?
assert_eq "RED 11031 CR: a HANDOVER_DIR that is not a directory refuses the on (exit 2)" 2 "$rc"
assert_eq "RED 11031 CR: and installs no unit" no "$([ -e "$U/$UNIT" ] && echo yes || echo no)"
out=$(HANDOVER_DIR="PLACEHOLDER-NOT-A-DIR" svc_run on --bucket "$B"); rc=$?
assert_eq "broken HANDOVER_DIR refuses on (exit 2)" 2 "$rc"
assert_contains "broken HANDOVER_DIR keeps is not a directory wording" "HANDOVER_DIR is set but is not a directory" "$out"
assert_contains "broken HANDOVER_DIR keeps cannot be pinned wording" "cannot be pinned" "$out"
assert_absent "broken HANDOVER_DIR prints no placeholder value" "PLACEHOLDER-NOT-A-DIR" "$out"
mk lingerfail
out=$(STUB_LINGER_FAIL=1 svc_run on --bucket "$B"); rc=$?
assert_eq "on with a refused enable-linger still exits 0" 0 "$rc"
assert_contains "on tells the operator the one command to run" "loginctl enable-linger" "$out"
assert_contains "on says lingering is not enabled" "lingering is not enabled" "$out"
mk handstart
printf '#!/usr/bin/env bash\nsleep 60\n' > "$D/bypass-launchd.sh"
bash "$D/bypass-launchd.sh" & HAND=$!
ln -s "$HAND" "$Q/.lock.pid"
out=$(svc_run on --bucket "$B"); rc=$?
kill "$HAND" 2>/dev/null; wait "$HAND" 2>/dev/null
assert_eq "on with a hand-started daemon holding the lock exits 1" 1 "$rc"
assert_contains "on names the live pid" "$HAND" "$out"
assert_absent "on enables nothing while a hand-started daemon runs" "enable" "$(calls)"
mk restartverb
svc_run on --bucket "$B" >/dev/null; : > "$D/calls"
printf '%s\n' "$(cur_ids)" > "$Q/.loaded"
out=$(svc_run restart); rc=$?
assert_eq "restart (the operator's verb) exits 0" 0 "$rc"
assert_contains "restart clears a failed state first" "systemctl --user reset-failed $UNIT" "$(calls)"
assert_contains "restart restarts the unit" "systemctl --user restart $UNIT" "$(calls)"
svc_run off >/dev/null; : > "$D/calls"
out=$(svc_run restart); rc=$?
assert_eq "restart on a daemon that is off exits 2" 2 "$rc"
assert_contains "restart on a daemon that is off names the way back" "himmelctl bypass on" "$out"
assert_absent "restart on a daemon that is off restarts nothing" "restart" "$(calls)"
mk cfgfail
mkdir -p "$H/.himmel/state/bypass-service/config.new"
out=$(svc_run on --bucket "$B"); rc=$?
assert_eq "RED 11031 CR: an on that cannot save its configuration exits 2" 2 "$rc"
assert_absent "RED 11031 CR: and never enables or starts the unit" "enable" "$(calls)"
assert_eq "RED 11031 CR: and leaves no unit file behind" no "$([ -e "$U/$UNIT" ] && echo yes || echo no)"
mk reon
svc_run on --bucket "$B" >/dev/null
: > "$D/calls"
svc_run on --bucket "$B" >/dev/null; rc=$?
assert_eq "a second on with an unchanged unit exits 0" 0 "$rc"
assert_absent "a second on with an unchanged unit restarts nothing" "systemctl --user restart" "$(calls)"
printf '# edited\n' >> "$U/$UNIT"
: > "$D/calls"
svc_run on --bucket "$B" >/dev/null
assert_contains "an on that rewrites a running unit restarts it, so it runs the new unit" "systemctl --user restart $UNIT" "$(calls)"
: > "$D/calls"
mkdir -p "$D/new-handovers"
HANDOVER_DIR="$D/new-handovers" svc_run on --bucket "$B" >/dev/null
assert_contains "RED CR: an on with a changed handover root restarts the running unit, so the pin is read again" "systemctl --user restart $UNIT" "$(calls)"
mk twobucket
svc_run on --bucket "$B" >/dev/null
mkdir -p "$D/bucket2/bypass-queue"
printf '#!/usr/bin/env bash\nsleep 60\n' > "$D/bypass-launchd.sh"
bash "$D/bypass-launchd.sh" & HAND2=$!
ln -s "$HAND2" "$D/bucket2/bypass-queue/.lock.pid"
: > "$D/calls"
out=$(svc_run on --bucket "$D/bucket2"); rc=$?
kill "$HAND2" 2>/dev/null; wait "$HAND2" 2>/dev/null
assert_eq "RED CR: on for another bucket, held by a hand-started daemon, exits 1 although the unit runs" 1 "$rc"
assert_absent "RED CR: and does not restart the running unit" "systemctl --user restart" "$(calls)"
assert_contains "RED CR: and keeps the remembered bucket" "bucket=$B" "$(cat "$H/.himmel/state/bypass-service/config" 2>/dev/null)"
mk mac
out=$(env -u CLAUDECODE BYPASSD_SERVICE_OS=Darwin HOME="$H" PATH="$BIN:$PATH" STUB_DIR="$D" bash "$R/$OPS/bypass-service.sh" on --bucket "$B" 2>&1); rc=$?
assert_eq "RED 11031 CR: macOS on exits 0 (the launchctl stub takes exactly bootstrap gui/<uid> <the installed plist>)" 0 "$rc"
assert_eq "macOS on writes the LaunchAgent" yes "$([ -f "$H/Library/LaunchAgents/$PLIST" ] && echo yes || echo no)"
assert_contains "macOS on bootstraps the installed plist through launchctl" "launchctl bootstrap gui/$(id -u) $H/Library/LaunchAgents/$PLIST" "$(calls)"
assert_absent "macOS on never calls systemctl" "systemctl" "$(calls)"

echo "== CodeRabbit review 6051987338: the placeholder check, the start check, a lost restart, an off with no queue =="
mk placeholder
mkdir -p "$D/@Team@/bucket/bypass-queue"
out=$(svc_run render --bucket "$D/@Team@/bucket"); rc=$?
assert_eq "RED 11031 CR: a bucket path holding two @ characters renders (the check reads the template, not the values)" 0 "$rc"
assert_contains "RED 11031 CR: and the path appears literally in the unit" "--bucket $D/@Team@/bucket" "$out"
printf '@NOPE@\n' >> "$R/$OPS/units/$UNIT"
out=$(svc_run render --bucket "$B"); rc=$?
assert_eq "RED 11031 CR control: a template token this script does not fill still refuses" 2 "$rc"
mk probefail
printf '# uncommitted\n' >> "$R/$OPS/bypass-launchd.sh"
out=$(svc_run on --bucket "$B"); rc=$?
assert_eq "RED 11031 CR: an on whose start check fails exits 2" 2 "$rc"
assert_contains "RED 11031 CR: and says the start check failed" "start check failed" "$out"
assert_eq "RED 11031 CR: and installs no unit" no "$([ -e "$U/$UNIT" ] && echo yes || echo no)"
assert_absent "RED 11031 CR: and enables nothing" "enable" "$(calls)"
mk pendingrestart
svc_run on --bucket "$B" >/dev/null
printf '# edited\n' >> "$U/$UNIT"
: > "$D/calls"
out=$(STUB_RELOAD_FAIL=1 svc_run on --bucket "$B"); rc=$?
assert_eq "RED 11031 CR: an on whose daemon-reload fails exits 2" 2 "$rc"
assert_absent "RED 11031 CR: and did not restart the running unit" "systemctl --user restart" "$(calls)"
: > "$D/calls"
out=$(svc_run on --bucket "$B"); rc=$?
assert_eq "RED 11031 CR: the retry exits 0" 0 "$rc"
assert_contains "RED 11031 CR: and restarts the running unit although the files already match, so it serves the new config" "systemctl --user restart $UNIT" "$(calls)"
: > "$D/calls"
svc_run on --bucket "$B" >/dev/null
assert_absent "RED 11031 CR control: once the restart succeeded a further on restarts nothing" "systemctl --user restart" "$(calls)"
mk offgone
svc_run on --bucket "$B" >/dev/null
rm -rf "$B/bypass-queue"
: > "$D/calls"
out=$(svc_run off); rc=$?
assert_eq "RED 11031 CR: an off whose bucket is gone exits 0" 0 "$rc"
assert_contains "RED 11031 CR: and still disables and stops the unit" "systemctl --user disable --now $UNIT" "$(calls)"
assert_contains "RED 11031 CR: and says the stop file could not be written" "cannot write the stop file" "$out"

echo "== status reads and changes nothing =="
mk status
svc_run on --bucket "$B" >/dev/null
printf '%s\n' "$(cur_ids)" > "$Q/.loaded"; touch "$Q/.heartbeat"
: > "$D/calls"
out=$(svc_run status); rc=$?
assert_eq "status of a running current daemon exits 0" 0 "$rc"
for want in "enabled: yes" "active: yes" "linger: yes" "code: current" "unit: current" "stop file: no" "heartbeat:"; do
    assert_contains "status prints: $want" "$want" "$out"
done
for verb in enable disable restart start stop daemon-reload enable-linger bootstrap kickstart; do
    assert_absent "status never runs $verb" " $verb" "$(calls)"
done
printf 'aaaaaaaaaaaa/bbbbbbbbbbbb/cccccccccccc\n' > "$Q/.loaded"
assert_contains "status says STALE when the loaded ids differ from the checkout" "code: STALE" "$(svc_run status)"
printf '# edited\n' >> "$U/$UNIT"
assert_contains "status says the unit is STALE against the template" "unit: STALE" "$(svc_run status)"
assert_contains "and names himmelctl bypass on" "himmelctl bypass on" "$(svc_run status)"

echo "== a Claude session cannot turn the unit on, off or restart it; status still works =="
mk claude
for verb in on off restart; do
    out=$(svc_cc "$verb" --bucket "$B"); rc=$?
    assert_eq "$verb under CLAUDECODE exits 2" 2 "$rc"
    assert_contains "$verb under CLAUDECODE says it refuses" "refusing" "$out"
done
assert_eq "the refused verbs wrote no unit file" no "$([ -e "$U/$UNIT" ] && echo yes || echo no)"
assert_eq "the refused verbs ran no service manager command" "" "$(calls)"
assert_contains "status under CLAUDECODE still answers" "enabled:" "$(svc_cc status)"

echo "== restart-if-changed restarts only an enabled unit whose script bytes changed (also under CLAUDECODE) =="
mk rc
svc_run on --bucket "$B" >/dev/null
UNIT_SUM=$(cksum < "$U/$UNIT")
printf 'aaaaaaaaaaaa/bbbbbbbbbbbb/cccccccccccc\n' > "$Q/.loaded"
: > "$D/calls"
out=$(STUB_LOADED=$(cur_ids) svc_cc restart-if-changed); rc=$?
assert_eq "an enabled unit with changed ids: exit 0" 0 "$rc"
assert_contains "it says restarted" "restarted" "$out"
assert_eq "it try-restarted the unit exactly once" 1 "$(grep -c "systemctl --user try-restart $UNIT" "$D/calls")"
assert_eq "the service-manager verbs it ran are only is-enabled, is-active, show and try-restart" "" \
    "$(awk '{print $3}' "$D/calls" | sort -u | grep -v -x -e is-enabled -e is-active -e show -e try-restart)"
for verb in enable daemon-reload link edit set-environment import-environment disable reset-failed; do
    assert_absent "the restart path never runs $verb" "systemctl --user $verb" "$(calls)"
done
assert_absent "the restart path never touches lingering" "enable-linger" "$(calls)"
assert_eq "the unit file is byte-identical after the restart" "$UNIT_SUM" "$(cksum < "$U/$UNIT")"
printf '%s\n' "$(cur_ids)" > "$Q/.loaded"; : > "$D/calls"
out=$(svc_cc restart-if-changed); rc=$?
assert_contains "unchanged ids: says current" "current" "$out"
assert_absent "unchanged ids: no restart" "restart" "$(calls)"
printf 'aaaaaaaaaaaa/bbbbbbbbbbbb/cccccccccccc\n' > "$Q/.loaded"; : > "$D/calls"
out=$(svc_cc restart-if-changed --check)
assert_contains "--check says it would restart" "would restart" "$out"
assert_absent "--check restarts nothing" "restart" "$(calls)"
printf 'granted_at=x\n' > "$Q/r.req.pending"
out=$(svc_cc restart-if-changed); rc=$?
assert_eq "RED 10860: while a request you approved is running, exit 0" 0 "$rc"
assert_contains "RED 10860: and it says deferred" "deferred: " "$out"
assert_absent "RED 10860: and restarts nothing" "restart" "$(calls)"
rm -f "$Q/r.req.pending"
mkfifo "$Q/r.req.pending"; : > "$D/fifo.out"
STUB_LOADED=$(cur_ids) svc_cc restart-if-changed > "$D/fifo.out" & fp=$!
for _ in $(seq 100); do kill -0 "$fp" 2>/dev/null || break; sleep 0.1; done
assert_contains "RED 10860: a named pipe in the queue does not hang the update" "restarted" "$(cat "$D/fifo.out")"
kill "$fp" 2>/dev/null; wait "$fp" 2>/dev/null; rm -f "$Q/r.req.pending"
printf 'aaaaaaaaaaaa/bbbbbbbbbbbb/cccccccccccc\n' > "$Q/.loaded"; : > "$D/calls"
printf '# half an edit\n' >> "$R/$OPS/bypass-flag-tiers.tsv"
out=$(svc_cc restart-if-changed); rc=$?
assert_eq "10860: an update does not replace a running daemon with code that cannot start, exit 1" 1 "$rc"
assert_contains "RED 10860: and names the reason" "uncommitted changes" "$out"
assert_absent "RED 10860: and leaves the running daemon alone" "restart" "$(calls)"
g -C "$R" checkout -q -- "$OPS/bypass-flag-tiers.tsv"
out=$(svc_cc restart-if-changed); rc=$?
assert_eq "a restart that does not load the new code exits 1" 1 "$rc"
assert_contains "and says so" "did not" "$out"
rm -f "$Q/.loaded"; : > "$D/calls"
out=$(STUB_LOADED=$(cur_ids) svc_cc restart-if-changed)
assert_contains "a missing .loaded counts as changed" "restarted" "$out"
printf 'aaaaaaaaaaaa/bbbbbbbbbbbb/cccccccccccc\n' > "$Q/.loaded"
rm -f "$D/active"; : > "$D/calls"
out=$(svc_cc restart-if-changed); rc=$?
assert_eq "an enabled but stopped unit: exit 0" 0 "$rc"
assert_contains "an enabled but stopped unit: says inactive and names the operator's command" "himmelctl bypass restart" "$out"
assert_absent "an enabled but stopped unit is never started by the update" "restart" "$(calls)"
assert_eq "and stays stopped" no "$([ -e "$D/active" ] && echo yes || echo no)"
touch "$Q/.restarting"; printf '%s\n' "$(cur_ids)" > "$Q/.loaded"
(sleep 2; touch "$D/active") &
out=$(svc_cc restart-if-changed)
assert_contains "RED 10860: a daemon that is restarting itself is waited for, not called inactive" "current" "$out"
wait
g -C "$R" commit -q --allow-empty -m unrelated
assert_contains "10860: a commit that changes no watched file is current" "current" "$(svc_cc restart-if-changed --check)"
printf '# later\n' >> "$R/scripts/hooks/t3-maintainer-lib.sh"; g -C "$R" commit -q -am "lib only"
assert_contains "RED 10860: a commit that changes only t3-maintainer-lib.sh is seen as changed" "would restart" "$(svc_cc restart-if-changed --check)"
rm -f "$D/enabled" "$Q/.restarting"; : > "$D/calls"
out=$(svc_cc restart-if-changed); rc=$?
assert_eq "a disabled unit: exit 0" 0 "$rc"
assert_contains "a disabled unit: names the one command" "himmelctl bypass on" "$out"
assert_absent "a disabled unit is never restarted" "restart" "$(calls)"
mk nocfg
out=$(svc_cc restart-if-changed); rc=$?
assert_eq "no config record: exit 0" 0 "$rc"
assert_contains "no config record: names the one command" "himmelctl bypass on" "$out"
assert_absent "no config record: nothing run" "systemctl --user restart" "$(calls)"
out=$(env -u CLAUDECODE BYPASSD_SERVICE_OS=Darwin HOME="$H" PATH=/usr/bin:/bin bash "$R/$OPS/bypass-service.sh" restart-if-changed 2>&1); rc=$?
assert_eq "RED m1: no config record on a host with no service manager: exit 0" 0 "$rc"
assert_contains "RED m1: and names the one command, no manager probe" "himmelctl bypass on" "$out"

echo "== a symlink or non-regular entry at restart-pending is refused, never followed =="
svc_lin() { svc env BYPASSD_SERVICE_OS=Linux bash "$R/$OPS/bypass-service.sh" "$@"; }
MARK() { printf '%s' "$H/.himmel/state/bypass-service/restart-pending"; }
mk pendsym
svc_lin on --bucket "$B" >/dev/null
printf '# edited\n' >> "$U/$UNIT"
UNIT_SUM=$(cksum < "$U/$UNIT")
printf 'victim bytes\n' > "$D/victim"
VICTIM_SUM=$(cksum < "$D/victim")
ln -s "$D/victim" "$(MARK)"
: > "$D/calls"
out=$(svc_lin on --bucket "$B"); rc=$?
assert_eq "RED 11123: an on with a symlink at restart-pending exits 2" 2 "$rc"
assert_contains "RED 11123: and names the marker path" "$(MARK)" "$out"
assert_eq "RED 11123: the symlink target keeps its exact bytes" "$VICTIM_SUM" "$(cksum < "$D/victim")"
assert_eq "RED 11123: the symlink is left in place, not removed" yes "$([ -L "$(MARK)" ] && echo yes || echo no)"
assert_eq "RED 11123: the installed unit is not touched" "$UNIT_SUM" "$(cksum < "$U/$UNIT")"
assert_absent "RED 11123: nothing is restarted or reloaded" "systemctl --user" "$(calls)"
mk pendsym2
mkdir -p "$H/.himmel/state/bypass-service"
ln -s "$D/nowhere" "$(MARK)"
out=$(svc_lin on --bucket "$B"); rc=$?
assert_eq "RED 11123: a dangling symlink at restart-pending also exits 2" 2 "$rc"
assert_eq "RED 11123: and installs no unit" no "$([ -e "$U/$UNIT" ] && echo yes || echo no)"
assert_eq "RED 11123: and creates nothing at the dangling target" no "$([ -e "$D/nowhere" ] && echo yes || echo no)"
mk pendsym3
mkdir -p "$(MARK)"
out=$(svc_lin on --bucket "$B"); rc=$?
assert_eq "RED 11123: a directory at restart-pending exits 2" 2 "$rc"
assert_eq "RED 11123: and installs no unit" no "$([ -e "$U/$UNIT" ] && echo yes || echo no)"
mk pendreg
svc_lin on --bucket "$B" >/dev/null
printf '# edited\n' >> "$U/$UNIT"
printf 'old\n' > "$(MARK)"
out=$(svc_lin on --bucket "$B"); rc=$?
assert_eq "11123 control: a regular marker file still lets on exit 0" 0 "$rc"
assert_eq "11123 control: and the marker is cleared after the restart" no "$([ -e "$(MARK)" ] && echo yes || echo no)"
assert_eq "11123 control: and the unit is installed" yes "$([ -f "$U/$UNIT" ] && echo yes || echo no)"
mk pendlate
mv "$BIN/systemctl" "$BIN/systemctl.real"
printf '#!/bin/sh\ncase "$*" in *"enable --now"*) mkdir -p "%s" ;; esac\nexec "%s" "$@"\n' "$(MARK)" "$BIN/systemctl.real" > "$BIN/systemctl"
chmod +x "$BIN/systemctl"
out=$(svc_lin on --bucket "$B"); rc=$?
assert_eq "11123 late: an entry that appears after the install exits 2" 2 "$rc"
assert_contains "11123 late: and names the marker path" "$(MARK)" "$out"
assert_absent "11123 late: and does not say that nothing was changed" "Nothing was changed" "$out"
mk pendlink
svc_lin on --bucket "$B" >/dev/null
printf '# edited\n' >> "$U/$UNIT"
mkdir "$D/elsewhere"
cat > "$BIN/mktemp" <<STUB
#!/bin/sh
case "\$1" in *restart-pending.*) ln -s "$D/elsewhere" "$(MARK)"; : > "$D/planted" ;; esac
exec "$(command -v mktemp)" "\$@"
STUB
chmod +x "$BIN/mktemp"
out=$(svc_lin on --bucket "$B"); rc=$?
assert_eq "11123 swap: the link was planted" yes "$([ -e "$D/planted" ] && echo yes || echo no)"
assert_eq "RED 11123 swap: a link to a directory that appears after the check is replaced, on exits 0" 0 "$rc"
assert_eq "RED 11123 swap: and nothing is written into the directory it names" "" "$(ls -A "$D/elsewhere")"
mk pendbsd
svc_lin on --bucket "$B" >/dev/null
printf '# edited\n' >> "$U/$UNIT"
UNIT_SUM=$(cksum < "$U/$UNIT")
cat > "$BIN/mktemp" <<STUB
#!/bin/sh
case "\$1" in *restart-pending.*) mkdir "$(MARK)" ;; esac
exec "$(command -v mktemp)" "\$@"
STUB
cat > "$BIN/mv" <<STUB
#!/bin/sh
case "\$1" in -fT) exit 64 ;; -fh) shift; exec "$(command -v mv)" -f "\$@" ;; esac
exec "$(command -v mv)" "\$@"
STUB
chmod +x "$BIN/mktemp" "$BIN/mv"
out=$(svc_lin on --bucket "$B"); rc=$?
assert_eq "RED 11123 bsd: a directory that appears after the check, with a mv that moves into it, exits 2" 2 "$rc"
assert_eq "RED 11123 bsd: and the installed unit is not touched" "$UNIT_SUM" "$(cksum < "$U/$UNIT")"
mk pendmac
mkdir -p "$H/.himmel/state/bypass-service"
printf 'victim bytes\n' > "$D/victim"
ln -s "$D/victim" "$(MARK)"
out=$(env -u CLAUDECODE BYPASSD_SERVICE_OS=Darwin HOME="$H" PATH="$BIN:$PATH" STUB_DIR="$D" bash "$R/$OPS/bypass-service.sh" on --bucket "$B" 2>&1); rc=$?
assert_eq "RED 11123: a macOS on with a symlink at restart-pending exits 2" 2 "$rc"
assert_eq "RED 11123: and installs no LaunchAgent" no "$([ -e "$H/Library/LaunchAgents/$PLIST" ] && echo yes || echo no)"
assert_eq "RED 11123: and leaves the symlink and its target in place" "victim bytes" "$([ -L "$(MARK)" ] && cat "$D/victim")"
assert_absent "RED 11123: and never calls launchctl bootstrap" "bootstrap" "$(calls)"

echo
echo "bypass-service: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
