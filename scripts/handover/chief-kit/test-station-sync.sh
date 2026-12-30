#!/usr/bin/env bash
# Platform guard: Linux bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/station-sync.sh"

W="$(mktemp -d "${TMPDIR:-/tmp}/ss-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
export HIMMEL_STATE_HEALTH_ALLOW_DIR="$W"
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] does not contain [$3]"; fails=$((fails+1)) ;; esac; }
lacks()    { case "$2" in *"$3"*) echo "FAIL - $1: [$2] contains [$3]"; fails=$((fails+1)) ;; *) echo "ok - $1" ;; esac; }

cat > "$W/update" <<'EOF2'
#!/usr/bin/env bash
echo "update $*" >> "$SS_CALLS"
[ -z "${SS_T_SEEN:-}" ] || cat "$SS_STATE" > "$SS_T_SEEN"
if [ "$1 $2" = "--only ${SS_T_FAIL:-}" ]; then
    printf '%s\n' "==> config UI rebuild" "    error: bun build exploded" "==> update chain status" \
        "    jira_cli       not-attempted" "    qmd_fork       not-attempted" "    hermes         not-attempted" \
        "    luna_template  not-attempted" "    config_ui      failed         build failed" >&2
    exit 1
fi
if [ "$1" = "--versions" ]; then cat "$SS_T_VERSIONS"; grep -qw behind "$SS_T_VERSIONS" && exit 1; exit 0; fi
exit 0
EOF2
cat > "$W/upgrade" <<'EOF2'
#!/usr/bin/env bash
cat "$SS_T_DRYRUN"
EOF2
chmod +x "$W/update" "$W/upgrade"
cat > "$W/ver-current" <<'EOF2'
==> himmel ecosystem versions
    component      state    installed   available   note
    himmel         current  v1          v1
    luna_template  current  v0.4.73     v0.4.73
    0 behind, 0 undetermined.
EOF2
cat > "$W/ver-behind" <<'EOF2'
==> himmel ecosystem versions
    component      state    installed   available   note
    himmel         current  v1          v1
    luna_template  behind   v0.4.71     v0.4.73
    codex          behind   0.162.1     0.163.0     run /himmel-ops:himmel-update to upgrade
    2 behind, 0 undetermined.
EOF2
: > "$W/dry-clean"
mkdir -p "$W/vault"
export SS_UPDATE="$W/update" SS_UPGRADE="$W/upgrade" SS_CALLS="$W/calls" SS_STATE="$W/station-sync.state" \
       SS_PRIMARY="$W" SS_VAULT="$W/vault" SS_QMD_CLONE="$W/no-such-clone" SS_T_DRYRUN="$W/dry-clean" \
       SS_SYSTEMCTL="$W/no-systemctl"
unset SS_USAGE_DIAG_DIR SS_USAGE_NOW SS_HEALTH_DIR PULSE_HEALTH_DIR PULSE_CHIEF_TARGET
export HIMMEL_USAGE_STORE="$W/usage-store" SS_UCALLS="$W/ucalls" SS_TCALLS="$W/tcalls"
cat > "$W/usage-compute" <<'EOF2'
#!/usr/bin/env bash
echo "usage-compute $*" >> "$SS_UCALLS"
flock -n "$SS_STATE.lock" true; echo "lock-probe rc=$?" >> "$SS_UCALLS"
[ -z "${SS_T_UOUT:-}" ] || echo "$SS_T_UOUT"
[ -z "${SS_T_USTATE:-}" ] || echo "state-during-compute: $(cat "$SS_STATE" 2>/dev/null)" >> "$SS_UCALLS"
[ -z "${SS_T_UERR:-}" ] || echo "$SS_T_UERR" >&2
[ -z "${SS_T_URACE:-}" ] || echo "BEHIND:pending" > "$SS_STATE"
[ -z "${SS_T_UFALSE:-}" ] || echo "BEHIND:usage_stale" > "$SS_STATE"
[ -z "${SS_T_UREG:-}" ] || rm -f "$SS_STATE_HEALTH_REGISTRY"
[ -z "${SS_T_UHOLD:-}" ] || { ( exec 8>"$SS_STATE.lock"; flock 8; while [ ! -e "$SS_T_UHOLD" ]; do sleep 0.05; done ) >/dev/null 2>&1 & until ! flock -n "$SS_STATE.lock" true; do sleep 0.05; done; } # prim-ok: the test holds the state lock until the release file appears
exit "${SS_T_URC:-0}"
EOF2
cat > "$W/timeout" <<'EOF2'
#!/usr/bin/env bash
case " $* " in *" $SS_USAGE_COMPUTE "*) echo "timeout $*" >> "$SS_TCALLS" ;; esac
shift
exec "$@"
EOF2
chmod +x "$W/usage-compute" "$W/timeout"
export SS_USAGE_COMPUTE="$W/usage-compute" SS_TIMEOUT="$W/timeout"
READTOK=ghp_READTOKEN0123456789
mkdir -p "$W/ttroot" "$W/emptyroot" "$W/tt" "$W/himmelcfg"
printf 'himmel_github_token_vm2=%s\n' "$READTOK" > "$W/ttroot/.env"
: > "$W/emptyroot/.env"
ln -s "$HERE/fixtures/gh-two-token-stub.sh" "$W/tt/gh"
export GH_READ_ENV_ROOT="$W/emptyroot" HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$W/himmelcfg"
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY
run() {
    : > "$SS_CALLS"; rm -f "$SS_STATE"
    export SS_T_VERSIONS="$1"; shift
    printf '%s\n' "$@" > "$W/files"
    out="$(bash "$SCRIPT" --files "$W/files" 2>&1)"; rc=$?; calls="$(cat "$SS_CALLS" 2>/dev/null)"
}

bash "$SCRIPT" >/dev/null 2>&1; check "1 no source rc" "$?" 2
bash "$SCRIPT" --files "$W/x" --pr 5 >/dev/null 2>&1; check "1 two sources rc" "$?" 2

run "$W/ver-current" marketplace/plugins/foo/skill.md
check "2 rc" "$rc" 0
contains "2 marketplace step" "$calls" "update --only marketplace"
lacks "2 no jira step" "$calls" "--only jira_cli"
contains "2 versions run" "$calls" "update --versions"
contains "2 station ok" "$out" "STATION=OK"

run "$W/ver-current" scripts/jira/src/a.ts scripts/lib/qmd-bin.sh scripts/lib/graphify-bin.sh docs/x.md
contains "3 jira" "$calls" "update --only jira_cli"
contains "3 qmd" "$calls" "update --only qmd_fork"
contains "3 graphify" "$calls" "update --only graphify"
lacks "3 no marketplace" "$calls" "--only marketplace"
run "$W/ver-current" scripts/config-ui/agui-web/src/main.tsx scripts/config-ui/server.ts
contains "3 config ui step" "$calls" "update --only config_ui"
check "3 config ui step runs once" "$(printf '%s\n' "$calls" | grep -c -- '--only config_ui')" 1
lacks "3 config ui alone runs no jira step" "$calls" "--only jira_cli"
run "$W/ver-current" docs/x.md
check "3 docs only runs no mapped step" "$(printf '%s\n' "$calls" | grep -- '--only' | grep -vcE 'bypass_daemon|cgroup_watch')" 0
check "3 docs only still asks the memory watcher's step, once" "$(printf '%s\n' "$calls" | grep -c -- '--only cgroup_watch')" 1
SS_T_FAIL=cgroup_watch run "$W/ver-current" docs/x.md
check "3 a watcher that was not restarted is in the state" "$(cat "$SS_STATE")" "BEHIND:cgroup_watch-failed"
contains "3 docs only still checks versions" "$calls" "update --versions"

run "$W/ver-behind" docs/x.md
check "4 rc" "$rc" 0
contains "4 behind" "$out" "STATION=BEHIND:luna_template,codex"
check "4 state file" "$(cat "$SS_STATE")" "BEHIND:luna_template,codex"
run "$W/ver-current" docs/x.md
check "4 state cleared" "$(cat "$SS_STATE")" "ok"

cat > "$W/dry-code" <<'EOF2'
  local edits withheld (not overwritten): scripts/foo.sh (backup: none) [baseline: git]
    --- a/foo
    +++ b/foo
    -# old comment
    +echo local-patch
EOF2
SS_T_DRYRUN="$W/dry-code" run "$W/ver-behind" templates/luna-second-brain/scripts/foo.sh
lacks "5 template not applied" "$calls" "--only luna_template"
contains "5 names the file" "$out" "LOCAL-DIFF luna_template scripts/foo.sh"
contains "5 names the hunk" "$out" "echo local-patch"
contains "5 reported behind" "$out" "BEHIND:luna_template"

cat > "$W/dry-comment" <<'EOF2'
  local edits withheld (not overwritten): scripts/foo.sh (backup: none) [baseline: git]
    --- a/foo
    +++ b/foo
    -# old comment
    +# new comment
EOF2
SS_T_DRYRUN="$W/dry-comment" run "$W/ver-current" templates/luna-second-brain/scripts/foo.sh
contains "6 template applied" "$calls" "update --only luna_template"
lacks "6 no local diff" "$out" "LOCAL-DIFF"

cat > "$W/dry-snap" <<'EOF2'
  local edits withheld (not overwritten): .obsidian/app.json (backup: none) [baseline: snapshot]
    recorded at the last upgrade: sha256:abc
EOF2
SS_T_DRYRUN="$W/dry-snap" run "$W/ver-behind" templates/luna-second-brain/.obsidian/app.json
lacks "7 snapshot edit not applied" "$calls" "--only luna_template"
contains "7 names the file" "$out" "LOCAL-DIFF luna_template .obsidian/app.json"

git init -q "$W/clone" && echo a > "$W/clone/f" && git -C "$W/clone" add f \
    && git -C "$W/clone" -c user.name=t -c user.email=t@t commit -qm init && echo b > "$W/clone/f"
SS_QMD_CLONE="$W/clone" run "$W/ver-current" docs/x.md
contains "8 clone edit reported" "$out" "LOCAL-DIFF qmd_fork f"
check "8 edit kept" "$(cat "$W/clone/f")" "b"

cat > "$W/update-broken" <<'EOF2'
#!/usr/bin/env bash
echo "update $*" >> "$SS_CALLS"
[ "$1" = "--versions" ] && { echo "boom" >&2; exit 4; }
exit 0
EOF2
chmod +x "$W/update-broken"
SS_UPDATE="$W/update-broken" run "$W/ver-current" docs/x.md
contains "9 unreadable --versions is not OK" "$out" "STATION=BEHIND:unverified"
check "9 state keeps the failure" "$(cat "$SS_STATE")" "BEHIND:unverified"

cat > "$W/upgrade-broken" <<'EOF2'
#!/usr/bin/env bash
echo "partial plan"
exit 2
EOF2
chmod +x "$W/upgrade-broken"
SS_UPGRADE="$W/upgrade-broken" run "$W/ver-behind" templates/luna-second-brain/scripts/foo.sh
lacks "10 failed dry-run: template not applied" "$calls" "--only luna_template"
contains "10 failed dry-run named" "$out" "LOCAL-DIFF luna_template (upgrade.sh --dry-run) rc=2"

cat > "$W/gh-broken" <<'EOF2'
#!/usr/bin/env bash
exit 1
EOF2
chmod +x "$W/gh-broken"
rm -f "$SS_STATE"
out="$(SS_GH="$W/gh-broken" bash "$SCRIPT" --pr 7 2>&1)"
contains "11 gh failure named" "$out" "STATION=failed:gh-pr-view"
check "11 gh failure persisted for tick" "$(cat "$SS_STATE")" "BEHIND:unverified"
rm -f "$HOME/.himmel/state/config-ui-restart-owed"

SS_VAULT="$W/no-such-vault" run "$W/ver-current" templates/luna-second-brain/scripts/foo.sh
lacks "12 unresolved vault: template not applied" "$calls" "--only luna_template"
contains "12 unresolved vault named" "$out" "LOCAL-DIFF luna_template (vault unresolved)"

git init -q "$W/clone2" && echo a > "$W/clone2/f" && git -C "$W/clone2" add f \
    && git -C "$W/clone2" -c user.name=t -c user.email=t@t commit -qm init \
    && git -C "$W/clone2" worktree add -q "$W/wt" 2>/dev/null && echo b > "$W/wt/f"
SS_QMD_CLONE="$W/wt" run "$W/ver-current" docs/x.md
contains "13 linked-worktree clone edit reported" "$out" "LOCAL-DIFF qmd_fork f"

cat > "$W/update-unknown" <<'EOF2'
#!/usr/bin/env bash
echo "update $*" >> "$SS_CALLS"
if [ "$1" = "--versions" ]; then cat "$SS_T_VERSIONS"; exit 3; fi
exit 0
EOF2
chmod +x "$W/update-unknown"
SS_UPDATE="$W/update-unknown" run "$W/ver-current" docs/x.md
contains "14 undetermined components are not OK" "$out" "STATION=BEHIND:unverified"

cat > "$W/update-failstep" <<'EOF2'
#!/usr/bin/env bash
echo "update $*" >> "$SS_CALLS"
if [ "$1" = "--versions" ]; then cat "$SS_T_VERSIONS"; exit 0; fi
[ "$1 $2" != "--only bypass_daemon" ] || exit 0
[ "$1 $2" != "--only cgroup_watch" ] || exit 0
exit 1
EOF2
chmod +x "$W/update-failstep"
SS_UPDATE="$W/update-failstep" run "$W/ver-current" marketplace/plugins/foo/skill.md
contains "15 failed step is not OK" "$out" "STATION=BEHIND:marketplace-failed"

cat > "$W/update-snap" <<'EOF2'
#!/usr/bin/env bash
echo "state-during $1: $(cat "$SS_STATE" 2>/dev/null)" >> "$SS_CALLS"
if [ "$1" = "--versions" ]; then cat "$SS_T_VERSIONS"; exit 0; fi
exit 0
EOF2
chmod +x "$W/update-snap"
: > "$SS_CALLS"; echo ok > "$SS_STATE"; export SS_T_VERSIONS="$W/ver-current"
printf '%s\n' marketplace/plugins/foo/skill.md > "$W/files"
SS_UPDATE="$W/update-snap" bash "$SCRIPT" --files "$W/files" >/dev/null 2>&1
snap="$(cat "$SS_CALLS")"
contains "16 pending while the step runs" "$snap" "state-during --only: BEHIND:pending"
contains "16 pending while versions run" "$snap" "state-during --versions: BEHIND:pending"
check "16 final state replaces pending" "$(cat "$SS_STATE")" "ok"

cat > "$W/update-slow" <<'EOF2'
#!/usr/bin/env bash
if [ "$1" = "--versions" ]; then
    echo "enter $$" >> "$SS_CALLS"; sleep 1; echo "exit $$" >> "$SS_CALLS"
    cat "$SS_T_VERSIONS"; exit 0
fi
exit 0
EOF2
chmod +x "$W/update-slow"
: > "$SS_CALLS"; rm -f "$SS_STATE"; export SS_T_VERSIONS="$W/ver-current"
printf '%s\n' marketplace/plugins/foo/skill.md > "$W/files"
SS_UPDATE="$W/update-slow" bash "$SCRIPT" --files "$W/files" >/dev/null 2>&1 &
p1=$!
SS_UPDATE="$W/update-slow" bash "$SCRIPT" --files "$W/files" >/dev/null 2>&1 &
p2=$!
wait "$p1" "$p2"
seq="$(awk '{ print $1 }' "$SS_CALLS" | paste -sd, -)"
check "17 two syncs do not overlap" "$seq" "enter,exit,enter,exit"
check "17 final state after both runs" "$(cat "$SS_STATE")" "ok"

unit="$(basename "$HERE/../../telegram/systemd/telegram-bridge.service")"
cat > "$W/systemctl" <<'EOF2'
#!/usr/bin/env bash
echo "systemctl $*" >> "$SS_SC_CALLS"
[ "$2" = "is-enabled" ] && { echo "${SS_T_ENABLED_SAYS:-}"; exit "${SS_T_ENABLED:-0}"; }
[ "$2" != "show" ] || echo "${SS_T_MONO:-}"
exit 0
EOF2
chmod +x "$W/systemctl"
export SS_SYSTEMCTL="$W/systemctl" SS_SC_CALLS="$W/sc-calls"
P="$W/primary"; REC="$W/bridge-restart.sha"
git init -q "$P"
pgit() { git -C "$P" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
pcommit() { mkdir -p "$P/$(dirname "$1")"; echo x >> "$P/$1"; pgit add -A; pgit commit -qm "$1"; pgit update-ref refs/remotes/origin/main HEAD; }
pahead() { pcommit "$1"; pgit reset -q --hard HEAD~1; }
pcommit README.md
export SS_PRIMARY="$P"
run_bridge() {
    : > "$SS_CALLS"; rm -f "$SS_STATE"
    export SS_T_VERSIONS="$W/ver-current"
    printf '%s\n' "$@" > "$W/files"
    out="$(bash "$SCRIPT" --files "$W/files" 2>&1)"; rc=$?; sc="$(cat "$SS_SC_CALLS" 2>/dev/null)"
}
: > "$SS_SC_CALLS"; rm -f "$W/bridge-restart.ts"
run_bridge scripts/lanes/plugin-profiles.json
contains "18 lanes path restarts the bridge" "$sc" "systemctl --user restart $unit"
contains "18 step line" "$out" "STEP bridge_restart rc=0"
check "18 one restart" "$(grep -c ' restart ' "$SS_SC_CALLS")" 1
if [ -s "$W/bridge-restart.ts" ]; then echo "ok - 18 debounce stamp written"; else echo "FAIL - 18 debounce stamp written"; fails=$((fails+1)); fi
pcommit scripts/telegram/poller.ts
run_bridge scripts/telegram/poller.ts
check "19 second sync inside 10 min: still one restart" "$(grep -c ' restart ' "$SS_SC_CALLS")" 1
contains "19 skip names the debounce" "$out" "SKIP bridge_restart debounce"
echo 1 > "$W/bridge-restart.ts"
run_bridge scripts/lib/foo.sh
check "20 stale stamp: restarts again" "$(grep -c ' restart ' "$SS_SC_CALLS")" 2
rm -f "$W/bridge-restart.ts" "$REC"; : > "$SS_SC_CALLS"
run_bridge docs/x.md scripts/handover/foo.sh
lacks "21 outside the three dirs: no restart" "$sc" " restart "
contains "21 skip names the reason" "$out" "SKIP bridge_restart no-bridge-path"
if [ ! -e "$W/bridge-restart.ts" ]; then echo "ok - 21 no stamp"; else echo "FAIL - 21 no stamp"; fails=$((fails+1)); fi
rm -f "$W/bridge-restart.ts"
run_bridge scripts/lib/qmd-bin.sh
contains "23 a scripts/lib pin path also restarts the bridge" "$sc" "systemctl --user restart $unit"
contains "23 and still runs its own step" "$(cat "$SS_CALLS")" "update --only qmd_fork"
cat > "$W/systemctl-fail" <<'EOF2'
#!/usr/bin/env bash
[ "$2" = "restart" ] && exit 1
exit 0
EOF2
chmod +x "$W/systemctl-fail"
rm -f "$W/bridge-restart.ts" "$REC"
SS_SYSTEMCTL="$W/systemctl-fail" run_bridge scripts/lanes/a.json
contains "24 failed restart is reported" "$out" "STEP bridge_restart rc=1"
contains "24 failed restart is not OK" "$out" "STATION=BEHIND:bridge_restart-failed"
if [ ! -e "$W/bridge-restart.ts" ]; then echo "ok - 24 no stamp after a failed restart"; else echo "FAIL - 24 no stamp after a failed restart"; fails=$((fails+1)); fi
rm -f "$W/bridge-restart.ts"; : > "$SS_SC_CALLS"
SS_T_ENABLED=1 run_bridge scripts/lanes/a.json
lacks "22 unit not enabled: no restart" "$sc" " restart "
contains "22 skip names the reason" "$out" "SKIP bridge_restart unit-not-enabled"

sync_again() {
    : > "$SS_CALLS"; export SS_T_VERSIONS="$W/ver-current"
    : > "$W/files"; [ "$#" -eq 0 ] || printf '%s\n' "$@" > "$W/files"
    out="$(bash "$SCRIPT" --files "$W/files" 2>&1)"; rc=$?
}
restarts() { grep -c ' restart ' "$SS_SC_CALLS"; }
phead() { pgit rev-parse HEAD; }
remembered() { head -n 1 "$REC" 2>/dev/null; } # read-sink-ok: a file of this suite's own scratch folder
fresh_bridge() { rm -f "$REC" "$W/bridge-restart.ts" "$SS_STATE"; : > "$SS_SC_CALLS"; }
age_stamp() { echo $(($(date +%s) - 601)) > "$W/bridge-restart.ts"; }

fresh_bridge; phead > "$REC"
pahead scripts/telegram/a.ts
sync_again scripts/telegram/a.ts
check "a merge not in the checkout: no restart" "$(restarts)" 0
contains "a and a line says why" "$out" "SKIP bridge_restart merge-not-in-checkout"
check "a state is BEHIND with the marker" "$(cat "$SS_STATE")" "BEHIND:bridge_restart-waiting"
pgit merge -q --ff-only refs/remotes/origin/main
sync_again
check "a checkout moved, empty file list: exactly one restart" "$(restarts)" 1
check "a the marker is gone" "$(cat "$SS_STATE")" "ok"
check "a the new commit is remembered" "$(remembered)" "$(phead)"
sync_again
check "a and no second restart" "$(restarts)" 1

fresh_bridge
pahead scripts/lanes/a.json
sync_again scripts/lanes/a.json
check "a2 nothing remembered yet, merge not in the checkout: no restart" "$(restarts)" 0
check "a2 state carries the marker" "$(cat "$SS_STATE")" "BEHIND:bridge_restart-waiting"
pgit merge -q --ff-only refs/remotes/origin/main
sync_again
check "a2 the marker alone owes the restart" "$(restarts)" 1
check "a2 the marker is gone" "$(cat "$SS_STATE")" "ok"

fresh_bridge; phead > "$REC"
pahead scripts/lib/unfetched.sh
oid="$(pgit rev-parse refs/remotes/origin/main)"
pgit update-ref refs/remotes/origin/main HEAD
gh_merge() { printf '#!/usr/bin/env bash\ncase "$*" in *mergeCommit*) echo "PR-MERGE %s %s" ;; esac\necho %s\n' "$1" "$2" "$3" > "$W/gh-merge"; }
gh_merge main "$oid" scripts/lib/unfetched.sh
chmod +x "$W/gh-merge"
out="$(SS_GH="$W/gh-merge" bash "$SCRIPT" --pr 9 2>&1)"
check "a3 the PR's merge commit is not in HEAD: no restart" "$(restarts)" 0
check "a3 state carries the marker" "$(cat "$SS_STATE")" "BEHIND:bridge_restart-waiting"
fresh_bridge
SS_GH="$W/gh-merge" bash "$SCRIPT" --pr 9 >/dev/null 2>&1
sync_again
check "a4 retry, nothing remembered, origin/main still old: no restart of the old code" "$(restarts)" 0
check "a4 and the marker stays" "$(cat "$SS_STATE")" "BEHIND:bridge_restart-waiting"
pgit merge -q --ff-only "$oid"
sync_again
check "a4 the merge has arrived: exactly one restart" "$(restarts)" 1
check "a4 the marker is gone" "$(cat "$SS_STATE")" "ok"

fresh_bridge; phead > "$REC"
pahead scripts/lib/release-only.sh
gh_merge release/1 "$(pgit rev-parse refs/remotes/origin/main)" scripts/lib/release-only.sh
pgit update-ref refs/remotes/origin/main HEAD
SS_GH="$W/gh-merge" bash "$SCRIPT" --pr 10 >/dev/null 2>&1
check "a6 a merge into another branch owes nothing here" "$(cat "$SS_STATE")" "ok"
pcommit scripts/lib/after-release.sh
sync_again scripts/lib/after-release.sh
check "a6 and holds no later restart" "$(restarts)" 1
check "a6 and leaves no marker" "$(cat "$SS_STATE")" "ok"

fresh_bridge
gh_merge main "" scripts/lib/unnamed.sh
SS_GH="$W/gh-merge" bash "$SCRIPT" --pr 11 >/dev/null 2>&1
sync_again
check "a7 GitHub names no merge commit yet: no restart of the old code" "$(restarts)" 0
check "a7 and the marker stays" "$(cat "$SS_STATE")" "BEHIND:bridge_restart-waiting"
pcommit scripts/lib/unnamed.sh
sync_again
check "a7 the merge has arrived: one restart" "$(restarts)" 1
check "a7 the marker is gone" "$(cat "$SS_STATE")" "ok"

fresh_bridge; phead > "$REC"
gh_merge main "" scripts/lib/unnamed.sh
out="$(SS_GH="$W/gh-merge" bash "$SCRIPT" --pr 11 2>&1)"; rc=$?
check "a7b the --pr run ends normally" "$rc" 0
contains "a7b and holds for the missing merge commit" "$out" "SKIP bridge_restart merge-not-in-checkout"
check "a7b empty merge commit does not store unnamed" "$(sed -n 3p "$REC")" ""
sync_again
check "a7b without unnamed, a checkout already matching the record clears the marker" "$(cat "$SS_STATE")" "ok"
check "a7b and does not restart on the same commit" "$(restarts)" 0

fresh_bridge
pcommit scripts/lib/here.sh
gh_merge main "" scripts/lib/here.sh
SS_GH="$W/gh-merge" bash "$SCRIPT" --pr 13 >/dev/null 2>&1
check "a7c no record, merge in the checkout, GitHub names no commit: held" "$(cat "$SS_STATE")" "BEHIND:bridge_restart-waiting"
gh_merge main "$(phead)" scripts/lib/here.sh
SS_GH="$W/gh-merge" bash "$SCRIPT" --pr 13 >/dev/null 2>&1
check "a7c once GitHub names the merge commit the hold ends: one restart" "$(restarts)" 1
check "a7c the marker is gone" "$(cat "$SS_STATE")" "ok"

fresh_bridge
pahead scripts/lib/norec.sh
sync_again scripts/lib/norec.sh
check "a2b with no record yet, merge-not-in-checkout does not write HEAD as loaded" "$(remembered)" ""
pgit merge -q --ff-only refs/remotes/origin/main
sync_again
check "a2b and once merged it still restarts" "$(restarts)" 1

fresh_bridge
pcommit docs/before.md
pahead scripts/lib/awaited.sh; oid="$(pgit rev-parse refs/remotes/origin/main)"
pgit reset -q --hard HEAD~1; pgit update-ref refs/remotes/origin/main HEAD
gh_merge main "$oid" scripts/lib/awaited.sh
SS_GH="$W/gh-merge" bash "$SCRIPT" --pr 12 >/dev/null 2>&1
pgit merge -q --ff-only "$oid~1"; pgit update-ref refs/remotes/origin/main HEAD
sync_again
check "a9 the checkout moves by another merge only: the marker stays" "$(cat "$SS_STATE")" "BEHIND:bridge_restart-waiting"
pgit merge -q --ff-only "$oid"; pgit update-ref refs/remotes/origin/main HEAD
sync_again
check "a9 the awaited merge is here: one restart and no marker" "$(restarts) $(cat "$SS_STATE")" "1 ok"

fresh_bridge
pahead scripts/lib/killed.sh
sync_again scripts/lib/killed.sh
echo BEHIND:pending > "$SS_STATE"
pgit merge -q --ff-only refs/remotes/origin/main
sync_again
check "a8 a killed sync lost the marker: the arrived merge still restarts" "$(restarts)" 1
pgit update-ref refs/remotes/origin/main HEAD

fresh_bridge; echo BEHIND:bridge_restart-waiting > "$SS_STATE"
SS_T_ENABLED=1 SS_T_ENABLED_SAYS="" sync_again
check "a5 systemctl gives no answer: the owed restart stays owed" "$(cat "$SS_STATE")" "BEHIND:bridge_restart-waiting"
SS_T_ENABLED=1 SS_T_ENABLED_SAYS=disabled sync_again
check "a5 control: a disabled unit owes nothing" "$(cat "$SS_STATE")" "ok"
check "a5 and neither restarts" "$(restarts)" 0

fresh_bridge; phead > "$REC"
pcommit scripts/lanes/one.json
sync_again scripts/lanes/one.json
check "b first of two merges: one restart at once" "$(restarts)" 1
pcommit scripts/lanes/two.json
sync_again scripts/lanes/two.json
check "b second inside ten minutes: held" "$(restarts)" 1
check "b the held restart is in the state" "$(cat "$SS_STATE")" "BEHIND:bridge_restart-waiting"
age_stamp
SS_T_SEEN="$W/seen" sync_again
check "b while a sync runs the state is exactly BEHIND:pending, as chief-wait.sh and worker-event.sh read it" "$(cat "$W/seen")" "BEHIND:pending"
check "b after the window, without a third merge: restarts" "$(restarts)" 2
check "b the marker is gone" "$(cat "$SS_STATE")" "ok"

fresh_bridge; phead > "$REC"; before="$(phead)"
pcommit scripts/lib/c.sh
SS_SYSTEMCTL="$W/systemctl-fail" sync_again scripts/lib/c.sh
check "c failed restart: nothing remembered" "$(remembered)" "$before"
check "c the state says so" "$(cat "$SS_STATE")" "BEHIND:bridge_restart-failed"
sync_again
check "c the next run tries again" "$(restarts)" 1
check "c and clears the state" "$(cat "$SS_STATE")" "ok"
fresh_bridge
SS_SYSTEMCTL="$W/systemctl-fail" sync_again scripts/lib/c.sh
check "c2 failed with nothing remembered: still nothing" "$([ -e "$REC" ] && echo yes || echo no)" no
sync_again
check "c2 the next run tries again without a file list" "$(restarts)" 1

fresh_bridge; phead > "$REC"
pcommit docs/d.md
sync_again docs/d.md
check "d a merge outside the three paths: no restart" "$(restarts)" 0
contains "d skip names the reason" "$out" "SKIP bridge_restart no-bridge-change"
check "d no marker" "$(cat "$SS_STATE")" "ok"

fresh_bridge; phead > "$REC"
pcommit scripts/lib/e.sh
echo 08 > "$W/bridge-restart.ts"
sync_again
check "e a stamp of 08: restarts" "$(restarts)" 1
lacks "e and no arithmetic error" "$out" "value too great"

fresh_bridge; phead > "$REC"
pcommit scripts/lib/f.sh
printf 'BEHIND:jira_cli,bridge_restart-waiting\n' > "$SS_STATE"; rm -f "$W/station-heal.ts"
export SS_T_VERSIONS="$W/ver-current"; : > "$SS_CALLS"
out="$(bash "$SCRIPT" --heal --bucket "$W/bucket-f" --chief c 2>&1)"
check "f a heal restarts nothing" "$(restarts)" 0
check "f a heal keeps the marker" "$(cat "$SS_STATE")" "BEHIND:bridge_restart-waiting"
printf 'BEHIND:jira_cli,bridge_restart-failed\n' > "$SS_STATE"; rm -f "$W/station-heal.ts"
out="$(bash "$SCRIPT" --heal --bucket "$W/bucket-f" --chief c 2>&1)"
check "f and keeps a failed marker as found" "$(cat "$SS_STATE")" "BEHIND:bridge_restart-failed"

fresh_bridge; mkdir -p "$W/not-a-repo"
SS_PRIMARY="$W/not-a-repo" sync_again docs/x.md
check "g git cannot answer: never OK" "$(cat "$SS_STATE")" "BEHIND:bridge_restart-waiting"
check "g and no restart" "$(restarts)" 0

fresh_bridge
SS_T_MONO=4242 sync_again scripts/lib/h.sh
check "h the start's monotonic stamp is remembered" "$(sed -n 2p "$REC")" 4242

fresh_bridge
export SS_SYSTEMCTL="$W/no-systemctl" SS_PRIMARY="$W"

mkbypass() {
    cat > "$W/$1" <<EOF2
#!/usr/bin/env bash
echo "update \$*" >> "\$SS_CALLS"
if [ "\$1 \$2" = "--only bypass_daemon" ]; then printf '%s\n' '==> bypass launch daemon' '$2'; exit $3; fi
if [ "\$1" = "--versions" ]; then cat "\$SS_T_VERSIONS"; exit 0; fi
exit 0
EOF2
    chmod +x "$W/$1"
}
mkbypass update-failbypass "    failed: systemctl --user try-restart did not run" 1
mkbypass update-inactive "    inactive: the unit is enabled but not running; start it from your shell: himmelctl bypass restart" 0
mkbypass update-notenabled "    not-enabled: bypass daemon is off, turn it on from your shell: himmelctl bypass on" 0
mkbypass update-restarted "    restarted" 0
run_ghfail() {
    : > "$SS_CALLS"; rm -f "$SS_STATE" "$HOME/.himmel/state/config-ui-restart-owed"; export SS_T_VERSIONS="$W/ver-current"
    out="$(SS_GH="$W/gh-broken" bash "$SCRIPT" --pr 5 2>&1)"; rc=$?; calls="$(cat "$SS_CALLS" 2>/dev/null)"
}
first_sync() { printf '%s\n' "$out" | sed -n 1p | grep -cE '^SYNC start=[0-9TZ:-]+ pr=none$'; }

run "$W/ver-current" scripts/station-ops/bypass-launchd.sh
contains "R1 a launcher path runs the step" "$calls" "update --only bypass_daemon"
contains "R1 launcher path: step line" "$out" "STEP bypass_daemon rc=0"
check "R1 launcher path: first line is the dated SYNC line" "$(first_sync)" 1
run "$W/ver-current" docs/x.md
contains "R1 docs only still runs the step" "$calls" "update --only bypass_daemon"
contains "R1 docs only: step line" "$out" "STEP bypass_daemon rc=0"
contains "R1 docs only: station ok" "$out" "STATION=OK"
check "R1 docs only: first line is the dated SYNC line" "$(first_sync)" 1
SS_UPDATE="$W/update-restarted" run "$W/ver-current" docs/x.md
check "R1 restarted: the step's line follows the STEP line" "$(printf '%s\n' "$out" | grep -A1 '^STEP bypass_daemon' | tail -n 1)" "    restarted"
run "$W/ver-current" marketplace/plugins/foo/skill.md scripts/jira/src/a.ts
check "R1-order bypass_daemon is the first step" "$(printf '%s\n' "$calls" | grep -- '--only' | head -n 1)" "update --only bypass_daemon"

run_ghfail
contains "R1b a failing gh still runs the step" "$calls" "update --only bypass_daemon"
contains "R1b and names the gh failure" "$out" "STATION=failed:gh-pr-view"
contains "R1b a failing gh still asks the memory watcher's step" "$calls" "update --only cgroup_watch"
check "R1b current: the state reads unverified only" "$(cat "$SS_STATE")" "BEHIND:unverified"
SS_T_FAIL=cgroup_watch run_ghfail
check "R1b a watcher that was not restarted joins the state" "$(cat "$SS_STATE")" "BEHIND:unverified,cgroup_watch-failed"
SS_UPDATE="$W/update-inactive" run_ghfail
check "R1b inactive: the marker joins the state" "$(cat "$SS_STATE")" "BEHIND:unverified,bypass_daemon-inactive"
SS_UPDATE="$W/update-failbypass" run_ghfail
check "R1b failed: the marker joins the state" "$(cat "$SS_STATE")" "BEHIND:unverified,bypass_daemon-failed"
rm -f "$HOME/.himmel/state/config-ui-restart-owed"

SS_UPDATE="$W/update-failbypass" run "$W/ver-current" docs/x.md
contains "R2a a failing step reports its rc" "$out" "STEP bypass_daemon rc=1"
contains "R2a and is not OK" "$out" "STATION=BEHIND:bypass_daemon-failed"
check "R2a state agrees" "$(cat "$SS_STATE")" "BEHIND:bypass_daemon-failed"
SS_UPDATE="$W/update-inactive" run "$W/ver-current" docs/x.md
contains "R2b an inactive unit prints its line" "$out" "    inactive: the unit is enabled but not running"
contains "R2b and is not OK" "$out" "STATION=BEHIND:bypass_daemon-inactive"
check "R2b state agrees" "$(cat "$SS_STATE")" "BEHIND:bypass_daemon-inactive"
SS_UPDATE="$W/update-notenabled" run "$W/ver-current" docs/x.md
contains "R2c an off unit prints its line" "$out" "    not-enabled: bypass daemon is off"
contains "R2c and is not flagged" "$out" "STATION=OK"

FX="$W/fx"; mkdir -p "$FX/scripts/station-ops" "$W/fxhome"
git init -q "$FX"
cp "$HERE/../../himmel-update.sh" "$FX/scripts/himmel-update.sh"
# shellcheck disable=SC2016
libs="$(sed -n 's|^\. "\$ROOT/\(.*\)"$|\1|p' "$HERE/../../himmel-update.sh")"
check "R2e the copy list is not empty" "$([ -n "$libs" ] && echo yes)" yes
while IFS= read -r lib; do mkdir -p "$FX/$(dirname "$lib")"; cp "$HERE/../../../$lib" "$FX/$lib"; done <<EOF2
$libs
EOF2
printf '#!/usr/bin/env bash\necho "inactive: the unit is enabled but not running; start it from your shell: himmelctl bypass restart"\n' > "$FX/scripts/station-ops/bypass-service.sh"
cat > "$W/update-chain" <<'EOF2'
#!/usr/bin/env bash
echo "update $*" >> "$SS_CALLS"
if [ "$1 $2" = "--only bypass_daemon" ]; then exec bash "$SS_T_FXROOT/scripts/himmel-update.sh" --only bypass_daemon; fi
if [ "$1" = "--versions" ]; then cat "$SS_T_VERSIONS"; exit 0; fi
exit 0
EOF2
chmod +x "$W/update-chain"
direct="$(HOME="$W/fxhome" bash "$FX/scripts/himmel-update.sh" --only bypass_daemon 2>&1)"
contains "R2e validity: the copied step prints its header" "$direct" "==> bypass launch daemon"
contains "R2e validity: and an inactive line" "$direct" "    inactive: the unit is enabled but not running"
SS_T_FXROOT="$FX" HOME="$W/fxhome" SS_UPDATE="$W/update-chain" run "$W/ver-current" docs/x.md
contains "R2e the real re-render reaches the sync" "$out" "STATION=BEHIND:bypass_daemon-inactive"
printf '#!/usr/bin/env bash\necho current\n' > "$FX/scripts/station-ops/bypass-service.sh"
direct="$(HOME="$W/fxhome" bash "$FX/scripts/himmel-update.sh" --only bypass_daemon 2>&1)"
lacks "R2e validity: a current unit prints no header" "$direct" "==> bypass launch daemon"
SS_T_FXROOT="$FX" HOME="$W/fxhome" SS_UPDATE="$W/update-chain" run "$W/ver-current" docs/x.md
contains "R2e a current unit is OK" "$out" "STATION=OK"

mkdir -p "$W/sysbin"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\necho "systemctl $*" >> "$SYS_CALLS"\nexit 0\n' > "$W/sysbin/systemctl"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\necho "launchctl $*" >> "$SYS_CALLS"\nexit 0\n' > "$W/sysbin/launchctl"
chmod +x "$W/sysbin/systemctl" "$W/sysbin/launchctl"
cat > "$W/update-direct" <<'EOF2'
#!/usr/bin/env bash
echo "update $*" >> "$SS_CALLS"
if [ "$1 $2" = "--only bypass_daemon" ]; then systemctl --user try-restart himmel-bypass-launchd.service; fi
if [ "$1" = "--versions" ]; then cat "$SS_T_VERSIONS"; exit 0; fi
exit 0
EOF2
chmod +x "$W/update-direct"
export SYS_CALLS="$W/sys.calls"; : > "$SYS_CALLS"
PATH="$W/sysbin:$PATH" SS_PRIMARY="$P" SS_SYSTEMCTL="$W/sysbin/systemctl" run "$W/ver-current" scripts/station-ops/bypass-launchd.sh
contains "R3 the stubbed run completed" "$out" "STATION=OK"
lacks "R3 the sync names neither unit" "$(cat "$W/sys.calls")" "bypass-launchd"
PATH="$W/sysbin:$PATH" bash "$W/update-direct" --only bypass_daemon
contains "R3 control: a direct restart is caught by the stubs" "$(cat "$W/sys.calls")" "himmel-bypass-launchd"

CUI_MARK="$HOME/.himmel/state/config-ui-rebuild-pending"
mkdir -p "$HOME/.himmel/state"; : > "$CUI_MARK"
run "$W/ver-current" docs/x.md
contains "25 marker owed: the sync runs config_ui though the merge touched no UI path" "$calls" "update --only config_ui"
contains "25 marker still there (the stub left it): the state is not ok" "$out" "STATION=BEHIND:config_ui-failed"
check "25 state file agrees" "$(cat "$SS_STATE")" "BEHIND:config_ui-failed"
rm -f "$CUI_MARK"
run "$W/ver-current" docs/x.md
lacks "26 no marker, no UI path: no config_ui step" "$calls" "--only config_ui"
contains "26 and the station reads ok" "$out" "STATION=OK"
: > "$CUI_MARK"
SS_T_FAIL=config_ui run "$W/ver-current" scripts/config-ui/server.ts
contains "27 a failed config_ui step reports its rc" "$out" "STEP config_ui rc=1"
contains "27 and keeps the step's own error, not just the table" "$out" "config_ui:     error: bun build exploded"
contains "27 and the failed table row" "$out" "config_ui:     config_ui      failed         build failed"
lacks "27 and not the unrelated table rows" "$out" "not-attempted"
check "27 the failure is named once" "$(printf '%s\n' "$out" | grep -c 'STATION=BEHIND:config_ui-failed$')" 1
rm -f "$CUI_MARK"

printf '#!/bin/sh\necho fixture\n' > "$W/pulse-git"
chmod +x "$W/pulse-git"
printf 'exit 0\n' > "$W/pulse-alert"
pulse_usage() {
    HIMMEL_TEST_FIXTURE=1 PULSE_REPO="$HERE/../../.." PULSE_STATE_DIR="$W" \
        PULSE_GIT="$W/pulse-git" PULSE_SYNC=/bin/true PULSE_BRANCHES=/bin/true PULSE_ALERT="$W/pulse-alert" \
        PULSE_USAGE="$SS_USAGE_COMPUTE" PULSE_TIMEOUT="$SS_TIMEOUT" bash "$HERE/../../observability/station-state-pulse.sh" run 2>&1
}
sync_and_pulse() {
    run "$W/ver-current" docs/x.md
    out="$out
$(pulse_usage)"
}

: > "$SS_UCALLS"
run "$W/ver-current" docs/x.md
check "29 a merge never starts the count" "$(grep -c '^usage-compute' "$SS_UCALLS")" 0
: > "$SS_UCALLS"; : > "$SS_TCALLS"; rm -rf "$HIMMEL_USAGE_STORE"
sync_and_pulse
check "29 a pulse runs usage-compute once" "$(grep -c '^usage-compute' "$SS_UCALLS")" 1
lacks "29 incremental: no --print, no --since" "$(cat "$SS_UCALLS")" "--print"
lacks "29 incremental: no --since" "$(cat "$SS_UCALLS")" "--since"
contains "29 bounded by its own budget" "$(cat "$SS_UCALLS")" "--budget-seconds"
check "29 under one timeout" "$(grep -c '^timeout' "$SS_TCALLS")" 1
case "$(cut -d' ' -f2 "$SS_TCALLS")" in ''|*[!0-9]*) echo "FAIL - 29 timeout duration is a plain number"; fails=$((fails+1)) ;; *) echo "ok - 29 timeout duration is a plain number" ;; esac
lacks "29 timeout has no kill flag" "$(cat "$SS_TCALLS")" " -k"
lacks "29 timeout has no kill-after" "$(cat "$SS_TCALLS")" "--kill-after"
lacks "29 timeout has no signal flag" "$(cat "$SS_TCALLS")" " -s"
contains "29 step line" "$(cat "$W/state-pulse.log")" "usage rc=0"
contains "29 station ok" "$out" "STATION=OK"

: > "$SS_UCALLS"; rm -rf "$W/health"; mkdir -p "$HIMMEL_USAGE_STORE/.lock"
sync_and_pulse
check "30 locked store: compute not started" "$(grep -c '^usage-compute' "$SS_UCALLS")" 0
contains "30 skip names the reason" "$(cat "$W/state-pulse.log")" "SKIP usage_compute store-locked"
contains "30 station still ok" "$out" "STATION=OK"
rm -rf "$HIMMEL_USAGE_STORE"

: > "$SS_UCALLS"
SS_T_URC=3 sync_and_pulse
check "31 sync rc" "$rc" 0
contains "31 failed compute reported" "$out" "usage rc=3"
contains "31 station still ok" "$out" "STATION=OK"
check "31 a failed compute leaves the station value but marks the state" "$(cat "$SS_STATE")" "BEHIND:usage_stale"
contains "31 and prints the health line" "$out" "HEALTH CRITICAL usage last_rc=3"
SS_T_URC=124 sync_and_pulse
contains "31 timed-out compute reported" "$out" "usage rc=124"
contains "31 station still ok after a timeout" "$out" "STATION=OK"

SS_T_UOUT="SECRET-RECORD-CONTENT" sync_and_pulse
lacks "32 compute output is not echoed" "$out" "SECRET-RECORD-CONTENT"

: > "$SS_UCALLS"
rm -rf "$W/health"
SS_T_USTATE=1 sync_and_pulse
contains "33 state is already final when the build runs" "$(cat "$SS_UCALLS")" "state-during-compute: ok"

: > "$SS_UCALLS"; rm -rf "$W/health"
sync_and_pulse
contains "34 the sync lock is free while the build runs" "$(cat "$SS_UCALLS")" "lock-probe rc=0"

printf '#!/usr/bin/env bash\necho marketplace/plugins/foo/skill.md\n' > "$W/gh-files"
chmod +x "$W/gh-files"
TTLOG="$W/tt.log"
logn() { grep -c -E -- "$1" "$TTLOG"; }
tt_pr() {
    : > "$SS_CALLS"; : > "$TTLOG"; rm -f "$SS_STATE"
    export SS_T_VERSIONS="$W/ver-current"
    out="$(env -u SS_GH GH_READ_ENV_ROOT="$1" PATH="$W/tt:$PATH" GH_STUB_DELEGATE="$W/gh-files" GH_STUB_READ_TOKEN="$READTOK" GHLOG="$TTLOG" bash "$SCRIPT" --pr 7 2>&1)"; rc=$?
    calls="$(cat "$SS_CALLS" 2>/dev/null)"
}
GH_STUB_MAINFAIL=rate tt_pr "$W/ttroot"
check "35 main spent: the PR sync exits 0" "$rc" 0
contains "35 main spent: the PR files read returns the paths, so the marketplace step runs" "$calls" "update --only marketplace"
contains "35 main spent: the station is ok" "$out" "STATION=OK"
lacks "35 main spent: no gh-pr-view failure" "$out" "STATION=failed:gh-pr-view"
check "35 main spent: the PR read logs tok=read" "$(logn '^tok=read argv=pr view 7 --json [A-Za-z,]*files')" 1
check "35 main spent: no read logs tok=main" "$(logn '^tok=main ')" 0
tt_pr "$W/emptyroot"
contains "36 control, no read token: the marketplace step runs" "$calls" "update --only marketplace"
check "36 control: the PR read logs tok=main" "$(logn '^tok=main argv=pr view 7 --json [A-Za-z,]*files')" 1
check "36 control: no call logs tok=read" "$(logn '^tok=read ')" 0

HV="$W/heal-versions"
cat > "$W/ver-heal-behind" <<'EOF2'
==> himmel ecosystem versions
    component      state    installed   available   note
    himmel         current  v1          v1
    plugins        behind   1/2         2 declared  version drift: a
    jira_cli       behind   built       source
    hermes         behind   abc1234     def5678
    codex          behind   0.162.1     0.163.0     run /himmel-ops:himmel-update to upgrade
    4 behind, 0 undetermined.
EOF2
cat > "$W/update-heal" <<'EOF2'
#!/usr/bin/env bash
echo "update $*" >> "$SS_CALLS"
case "$1" in
    --only)
        [ "$2" != bypass_daemon ] || [ -z "${SS_T_BYPASS:-}" ] || printf '%s\n' '==> bypass launch daemon' "$SS_T_BYPASS"
        [ "$2" != "${SS_T_FAIL:-}" ] || { printf '%s\n' "error: build exploded" >&2; exit 1; }
        c="$2"; [ "$2" != marketplace ] || c=plugins
        sed "s/^\\(    $c  *\\)behind/\\1current/" "$SS_T_VERSIONS" > "$SS_T_VERSIONS.n" && mv "$SS_T_VERSIONS.n" "$SS_T_VERSIONS"
        exit 0 ;;
    --versions) cat "$SS_T_VERSIONS"; ! grep -qw behind "$SS_T_VERSIONS"; exit ;;
esac
exit 0
EOF2
chmod +x "$W/update-heal"
mkdir -p "$W/bucket"
HEAL_STAMP="$W/station-heal.ts"; HNOW=1700000000
heal() {
    : > "$SS_CALLS"; printf '%s\n' "$1" > "$SS_STATE"
    [ -z "${2:-}" ] || cp "$2" "$HV"
    export SS_T_VERSIONS="$HV"
    out="$(SS_UPDATE="$W/update-heal" SS_HEAL_NOW="${3:-$HNOW}" bash "$SCRIPT" --heal --bucket "$W/bucket" --chief test-chief 2>&1)"; rc=$?
    calls="$(cat "$SS_CALLS" 2>/dev/null)"
}
owed_rows() { bash "$HERE/owe.sh" list --bucket "$W/bucket" | grep -c .; }

bash "$SCRIPT" --heal >/dev/null 2>&1; check "37 --heal without a bucket and chief rc" "$?" 2
bash "$SCRIPT" --heal --pr 5 --bucket "$W/bucket" --chief c >/dev/null 2>&1; check "37 --heal with --pr rc" "$?" 2

: > "$SS_UCALLS"; rm -f "$HEAL_STAMP"
heal "BEHIND:plugins,hermes,jira_cli" "$W/ver-heal-behind"
check "38 heal rc" "$rc" 0
contains "38 plugins runs the marketplace step" "$calls" "update --only marketplace"
contains "38 jira_cli runs its step" "$calls" "update --only jira_cli"
lacks "38 hermes is never healed" "$calls" "--only hermes"
lacks "38 no step for a component the state does not name" "$calls" "--only luna_template"
contains "38 the re-check runs" "$calls" "update --versions"
contains "38 the heal reports codex as still behind and leaves hermes out" "$out" "STATION=BEHIND:codex"
check "38 the state is rewritten as a sync does" "$(cat "$SS_STATE")" "BEHIND:codex"
check "38 the heal runs no usage build" "$(grep -c '^usage-compute' "$SS_UCALLS")" 0
lacks "38 and prints no usage_compute line" "$out" "usage_compute"
check "38 stamp written" "$([ -s "$HEAL_STAMP" ] && echo yes)" "yes"
check "38 --versions then shows neither healed component behind" "$(grep -cE '^ +(plugins|jira_cli) +behind' "$HV")" 0

rm -f "$HEAL_STAMP"
heal "ok" "$W/ver-current"
contains "39 an ok station is not healed" "$out" "SKIP heal not-behind"
lacks "39 and runs no step" "$calls" "--only"
check "39 and runs no re-check" "$(printf '%s\n' "$calls" | grep -c -- '--versions')" 0
check "39 the state stays ok" "$(cat "$SS_STATE")" "ok"
heal "BEHIND:codex" "$W/ver-heal-behind"
contains "39 a component with no step stays reported" "$out" "SKIP heal nothing-healable"
lacks "39 and runs no step" "$calls" "--only"
heal "BEHIND:hermes" "$W/ver-heal-behind"
contains "39 a behind hermes stays reported" "$out" "SKIP heal nothing-healable"
lacks "39 and no hermes update runs" "$calls" "--only"
heal "BEHIND:pending" "$W/ver-heal-behind"
contains "39 a sync in flight is not healed" "$out" "SKIP heal nothing-healable"
check "39 neither case stamped" "$([ -e "$HEAL_STAMP" ] && echo yes || echo no)" "no"

rm -f "$HEAL_STAMP"
heal "BEHIND:jira_cli" "$W/ver-heal-behind"
contains "40 the first heal runs" "$calls" "update --only jira_cli"
heal "BEHIND:jira_cli" "$W/ver-heal-behind" "$((HNOW + 60))"
contains "40 a heal inside the window backs off" "$out" "SKIP heal backoff"
lacks "40 and runs nothing" "$calls" "update"
check "40 and leaves the state alone" "$(cat "$SS_STATE")" "BEHIND:jira_cli"
heal "BEHIND:jira_cli" "$W/ver-heal-behind" "$((HNOW + 1801))"
contains "40 a heal after the window runs again" "$calls" "update --only jira_cli"

rm -f "$HEAL_STAMP" "$W/bucket/owed.jsonl"
SS_T_FAIL=jira_cli heal "BEHIND:jira_cli" "$W/ver-heal-behind"
contains "41 a failing step reports its rc" "$out" "STEP jira_cli rc=1"
contains "41 and the station stays behind, naming the failed step" "$out" "jira_cli-failed"
check "41 exactly one owed row" "$(owed_rows)" 1
contains "41 the row names the component" "$(bash "$HERE/owe.sh" list --bucket "$W/bucket")" "jira_cli"
contains "41 the row is a step row" "$(bash "$HERE/owe.sh" list --bucket "$W/bucket")" "step"
SS_T_FAIL=jira_cli heal "BEHIND:jira_cli" "$W/ver-heal-behind" "$((HNOW + 60))"
contains "41 the second heal inside the window backs off" "$out" "SKIP heal backoff"
lacks "41 and retries nothing" "$calls" "--only"
check "41 and adds no owed row" "$(owed_rows)" 1
SS_T_FAIL=jira_cli heal "BEHIND:jira_cli" "$W/ver-heal-behind" "$((HNOW + 1801))"
contains "41 a heal after the window retries" "$calls" "update --only jira_cli"
check "41 the same failure that day replays the one row" "$(owed_rows)" 1

rm -rf "$HEAL_STAMP"; mkdir "$HEAL_STAMP"
heal "BEHIND:jira_cli" "$W/ver-heal-behind"
contains "42 a stamp that cannot be written skips the heal" "$out" "SKIP heal no-stamp"
lacks "42 and runs no step" "$calls" "--only"
rmdir "$HEAL_STAMP"

cat > "$W/ver-heal-plugins" <<'EOF2'
==> himmel ecosystem versions
    component      state    installed   available   note
    plugins        behind   1/2         2 declared  version drift: a
    1 behind, 0 undetermined.
EOF2
inactive_line="    inactive: the unit is enabled but not running; start it from your shell: himmelctl bypass restart"
rm -f "$HEAL_STAMP" "$W/bucket/owed.jsonl"
heal "BEHIND:bypass_daemon-inactive" "$W/ver-current"
contains "R2d a marker-only state runs the step" "$calls" "update --only bypass_daemon"
contains "R2d and a current unit clears the marker" "$out" "STATION=OK"
check "R2d the state reads ok" "$(cat "$SS_STATE")" "ok"

rm -f "$HEAL_STAMP"
SS_T_BYPASS="$inactive_line" heal "BEHIND:bypass_daemon-inactive" "$W/ver-current"
contains "R2d a still-stopped unit is asked again" "$calls" "update --only bypass_daemon"
contains "R2d and keeps the marker" "$out" "STATION=BEHIND:bypass_daemon-inactive"
check "R2d the state keeps the marker" "$(cat "$SS_STATE")" "BEHIND:bypass_daemon-inactive"
lacks "R2d and files no false owed row" "$out" "OWED station-heal"
check "R2d no owed row exists" "$(owed_rows)" 0

rm -f "$HEAL_STAMP"
heal "BEHIND:plugins,bypass_daemon-failed" "$W/ver-heal-plugins"
contains "R2d a failed marker beside plugins runs the bypass step" "$calls" "update --only bypass_daemon"
contains "R2d and the marketplace step" "$calls" "update --only marketplace"
check "R2d a current unit clears the failed marker" "$(cat "$SS_STATE")" "ok"

rm -f "$HEAL_STAMP"
SS_T_BYPASS="$inactive_line" heal "BEHIND:bypass_daemon-failed" "$W/ver-current"
check "R2d the marker is rewritten from the fresh output" "$(cat "$SS_STATE")" "BEHIND:bypass_daemon-inactive"

rm -f "$HEAL_STAMP" "$W/bucket/owed.jsonl"
SS_T_FAIL=bypass_daemon heal "BEHIND:bypass_daemon-inactive" "$W/ver-current"
check "R2d a failing step rewrites the marker to failed" "$(cat "$SS_STATE")" "BEHIND:bypass_daemon-failed"
check "R2d and files one owed row" "$(owed_rows)" 1

rm -f "$HEAL_STAMP"
heal "BEHIND:jira_cli" "$W/ver-heal-behind"
contains "R2d control: the heal ran" "$calls" "update --only jira_cli"
lacks "R2d control: no marker, no bypass step" "$calls" "bypass_daemon"
lacks "R2d control: no marker, no watcher step" "$calls" "cgroup_watch"

rm -f "$HEAL_STAMP"
heal "BEHIND:cgroup_watch-failed" "$W/ver-current"
contains "R2e a watcher that was not restarted is tried again" "$calls" "update --only cgroup_watch"
check "R2e and the state reads ok after it" "$(cat "$SS_STATE")" "ok"
rm -f "$HEAL_STAMP"
SS_T_FAIL=cgroup_watch heal "BEHIND:cgroup_watch-failed" "$W/ver-current"
check "R2e a second failure stays in the state" "$(cat "$SS_STATE")" "BEHIND:cgroup_watch-failed"

. "$HERE/../../lib/state-health.sh" || exit 1

STORE_FILE="$HIMMEL_USAGE_STORE/build-checkpoint.json"
printf 'usage\tactive\t1800\t3600\t%s\tusage\tw\t-\to\ncache_health\tscheduled\t3600\t5400\t%s\tcache_health\tw\t-\to\n' "$STORE_FILE" "$W/no-such-cache-history" > "$W/hreg.tsv"
export SS_STATE_HEALTH_REGISTRY="$W/hreg.tsv"
stamp_ago() { date -d "@$(($(date +%s) - $1))" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$(($(date +%s) - $1))" +%Y%m%d%H%M.%S; } # gnu-ok: BSD date -r is the fallback
age_store() { mkdir -p "$HIMMEL_USAGE_STORE"; echo '{}' > "$STORE_FILE"; touch -t "$(stamp_ago "$1")" "$STORE_FILE"; }
rm -rf "$HIMMEL_USAGE_STORE" "$W/health"; age_store 7200
mkdir -p "$HIMMEL_USAGE_STORE/.lock"
sync_and_pulse
contains "43 a store two hours old past a one hour limit is a CRITICAL health line" "$out" "HEALTH CRITICAL usage stale 12"
contains "43 and the state names it, so the tick shows it" "$(cat "$SS_STATE")" "BEHIND:usage_stale"
check "43 the sync still exits 0" "$rc" 0
lacks "43 an entry whose file does not exist is quiet" "$out" "cache_health"
run "$W/ver-behind" docs/x.md
contains "43 a behind component keeps its name beside the stale store" "$(cat "$SS_STATE")" "BEHIND:luna_template,codex,usage_stale"
rm -rf "$HIMMEL_USAGE_STORE/.lock" "$W/health"; age_store 600
sync_and_pulse
lacks "43 control: a store ten minutes old and a clean build print no health line" "$out" "HEALTH"
check "43 control: and the state reads ok" "$(cat "$SS_STATE")" "ok"
check "43 control: a clean build records rc 0" "$(grep -c '"last_rc":0' "$W/health/usage.json")" 1

rm -rf "$W/health"
SS_T_URC=124 SS_T_UERR="jq: out of memory" sync_and_pulse
contains "44 a non-zero compute rc is a CRITICAL health line" "$out" "HEALTH CRITICAL usage last_rc=124"
contains "44 and marks the state" "$(cat "$SS_STATE")" "BEHIND:usage_stale"
contains "44 the stderr tail is kept in the health record" "$(cat "$W/health/usage.json")" "jq: out of memory"
lacks "44 and is not echoed" "$out" "out of memory"

: > "$SS_UCALLS"
SS_T_URC=124 SS_T_URACE=1 sync_and_pulse
check "45 a newer sync's state is not overwritten after the build" "$(cat "$SS_STATE")" "BEHIND:pending"

rm -f "$HEAL_STAMP"; : > "$SS_UCALLS"
heal "ok" "$W/ver-current"
check "46 a heal leaves the count to the pulse" "$(grep -c '^usage-compute' "$SS_UCALLS")" 0
pulse_usage
check "46 the pulse retries the CRITICAL usage record" "$(grep -c '^usage-compute' "$SS_UCALLS")" 1
check "46 and a clean build clears the state" "$(cat "$SS_STATE")" "ok"
rm -f "$HEAL_STAMP"; : > "$SS_UCALLS"
rm -rf "$W/health"
heal "BEHIND:usage_stale" "$W/ver-current"
SS_T_URC=124 pulse_usage
check "46 a heal whose build fails stays behind" "$(cat "$SS_STATE")" "BEHIND:usage_stale"
rm -f "$HEAL_STAMP"; : > "$SS_UCALLS"
state_health_record "$W/health" usage 0 built
heal "ok" "$W/ver-current"
contains "46 a heal of a healthy ok station stays out" "$out" "SKIP heal not-behind"
check "46 and runs no build" "$(grep -c '^usage-compute' "$SS_UCALLS")" 0
age_store 600; : > "$W/no-such-cache-history"; touch -t "$(stamp_ago 7200)" "$W/no-such-cache-history"
rm -f "$HEAL_STAMP"; : > "$SS_UCALLS"
heal "BEHIND:cache_health_stale,jira_cli" "$W/ver-heal-behind"
contains "48 a heal of a non-usage step runs it" "$calls" "update --only jira_cli"
contains "48 and keeps the stale cache_health marker in the state" "$(cat "$SS_STATE")" "cache_health_stale"
check "48 and runs no usage build" "$(grep -c '^usage-compute' "$SS_UCALLS")" 0
rm -f "$W/no-such-cache-history"

rm -rf "$W/health"; age_store 600; mkdir -p "$HIMMEL_USAGE_STORE/.lock"
sync_and_pulse
lacks "49 one skipped build prints no health line" "$out" "HEALTH"
sync_and_pulse
contains "49 two skipped builds in a row warn" "$out" "HEALTH WARN usage skipped_x2"
check "49 and the state stays ok, a skip is no CRITICAL" "$(cat "$SS_STATE")" "ok"
rmdir "$HIMMEL_USAGE_STORE/.lock"
sync_and_pulse
contains "49 a build resets the count" "$(cat "$W/health/usage.json")" '"consecutive_skips":0'
rm -rf "$W/health" "$W/release"; age_store 600; : > "$SS_CALLS"; : > "$SS_UCALLS"
export SS_T_VERSIONS="$W/ver-current"; printf '%s\n' docs/x.md > "$W/files"; rm -f "$SS_STATE"
bash "$SCRIPT" --files "$W/files" >/dev/null
SS_T_UHOLD="$W/release" SS_T_URC=124 pulse_usage > "$W/bg.out" 2>&1 &
bgpid=$!
i=0; until grep -q 'HEALTH CRITICAL usage' "$W/bg.out" 2>/dev/null || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i+1)); done
contains "50 the first judgement saw the failed build" "$(cat "$W/bg.out")" "HEALTH CRITICAL usage last_rc=124"
state_health_record "$W/health" usage 0 built; age_store 600
: > "$W/release"
wait "$bgpid"
check "50 a newer sync's clean record is honoured under the lock, not overwritten with a stale marker" "$(cat "$SS_STATE")" "ok"
rm -rf "$W/health"; age_store 600
SS_T_UFALSE=1 sync_and_pulse
check "51 a false stale marker a late sync left is cleared by the sync that finishes after a clean build" "$(cat "$SS_STATE")" "ok"
rm -rf "$W/health"; age_store 600
SS_T_UFALSE=1 SS_T_URC=124 sync_and_pulse
contains "51 control: a marker beside a build that really failed survives the reconciliation" "$(cat "$SS_STATE")" "BEHIND:usage_stale"
cp "$W/hreg.tsv" "$W/hreg.bak"; rm -rf "$W/health"; age_store 600
SS_T_UFALSE=1 SS_T_UREG=1 sync_and_pulse
check "52 an unreadable registry leaves an existing stale marker as found" "$(cat "$SS_STATE")" "BEHIND:usage_stale"
cp "$W/hreg.bak" "$W/hreg.tsv"
rm -rf "$W/health"; age_store 7200; : > "$SS_UCALLS"
SS_T_USTATE=1 sync_and_pulse
contains "53 a stale store reads stale while the build runs, never ok" "$(cat "$SS_UCALLS")" "state-during-compute: BEHIND:usage_stale"
rm -rf "$W/health"; age_store 600; : > "$SS_UCALLS"
cp "$W/hreg.tsv" "$W/hreg.keep"; rm -f "$W/hreg.tsv"
export SS_T_VERSIONS="$W/ver-current"; printf '%s\n' docs/x.md > "$W/files"; printf '%s\n' "BEHIND:usage_stale" > "$SS_STATE"
bash "$SCRIPT" --files "$W/files" >/dev/null 2>&1
SS_T_USTATE=1 pulse_usage
contains "54 an unreadable registry leaves the stale marker as found while the build runs" "$(cat "$SS_UCALLS")" "state-during-compute: BEHIND:usage_stale"
: > "$SS_UCALLS"; rm -f "$HEAL_STAMP"
heal "BEHIND:cache_health_stale,jira_cli" "$W/ver-heal-behind"
contains "54 a heal that cannot read the registry keeps the stale marker as found" "$(cat "$SS_STATE")" "cache_health_stale"
cp "$W/hreg.keep" "$W/hreg.tsv"
rm -rf "$HIMMEL_USAGE_STORE"
unset SS_STATE_HEALTH_REGISTRY

rm -rf "$HIMMEL_USAGE_STORE" "$W/health"; mkdir -p "$HIMMEL_USAGE_STORE"
SS_T_URC=3 SS_T_UERR="boom first failure" sync_and_pulse
lacks "55 a first failed compute alone raises no ALERT" "$out" "ALERT usage_store"
check "55 and counts one failure" "$(cat "$HIMMEL_USAGE_STORE/sync-failures")" 1
SS_T_URC=3 SS_T_UERR='boom ghp_ABCDEF0123456789ABCDEF0123 github_pat_ZYXWVU9876543210ZYXWVU9876 {"token":"JSONSECRET12345"} final' sync_and_pulse
contains "55 a second consecutive failure raises the structured ALERT" "$out" "ALERT usage_store stale=no consecutive_failures=2 last_rc=3"
contains "55 the failure stderr tail is preserved" "$(cat "$HIMMEL_USAGE_STORE/last-failure.txt")" "boom"
lacks "55 and carries no token" "$(cat "$HIMMEL_USAGE_STORE/last-failure.txt")" "ABCDEF0123456789"
lacks "55 and carries no fine-grained token" "$(cat "$HIMMEL_USAGE_STORE/last-failure.txt")" "ZYXWVU9876543210"
lacks "55 and carries no JSON token field" "$(cat "$HIMMEL_USAGE_STORE/last-failure.txt")" "JSONSECRET12345"
check "55 the sync still exits 0" "$rc" 0
sync_and_pulse
lacks "56 a clean run raises no ALERT" "$out" "ALERT usage_store"
check "56 and clears the failure counter" "$([ -e "$HIMMEL_USAGE_STORE/sync-failures" ] && echo present || echo cleared)" cleared
rm -rf "$HIMMEL_USAGE_STORE"; mkdir -p "$HIMMEL_USAGE_STORE"
echo '{}' > "$HIMMEL_USAGE_STORE/records.jsonl"; touch -t "$(stamp_ago 172800)" "$HIMMEL_USAGE_STORE/records.jsonl"
sync_and_pulse
contains "57 a records file two days old raises ALERT stale" "$out" "ALERT usage_store stale=records_age="
rm -rf "$HIMMEL_USAGE_STORE"; mkdir -p "$HIMMEL_USAGE_STORE"
echo '{"last_window":"2000-01-01"}' > "$HIMMEL_USAGE_STORE/build-checkpoint.json"
sync_and_pulse
contains "58 an old checkpoint last_window raises ALERT stale" "$out" "ALERT usage_store stale=last_window=2000-01-01"
SS_USAGE_NOW=946771200 sync_and_pulse
lacks "58 control: an injected clock one day after the window is fresh" "$out" "ALERT usage_store"
rm -rf "$HIMMEL_USAGE_STORE"

REAL_REG="$HERE/../../lib/state-health-registry.tsv"
check "47 the shipped registry names the usage store" "$(awk -F'\t' '$1=="usage" && $2=="active" && $5 ~ /usage\/build-checkpoint.json$/' "$REAL_REG" | wc -l | tr -d ' ')" 1

run "$W/ver-heal-behind" docs/x.md
check "83 a behind hermes is not counted" "$(printf '%s\n' "$out" | grep '^STATION=')" "STATION=BEHIND:plugins,jira_cli,codex"

rm -f "$CUI_MARK"
U="$W/ui-primary"
git init -q "$U"
ugit() { git -C "$U" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
ucommit() { echo x >> "$U/$1"; ugit add -A; ugit commit -qm "$1"; }
uahead() { ucommit "$1"; ugit rev-parse HEAD; ugit reset -q --hard HEAD~1; }
mkdir -p "$U/scripts/config-ui"
ucommit scripts/config-ui/a
CUI_OWED="$HOME/.himmel/state/config-ui-restart-owed"
cat > "$W/update-ui" <<'EOF2'
#!/usr/bin/env bash
echo "update $*" >> "$SS_CALLS"
if [ "$1" = "--versions" ]; then cat "$SS_T_VERSIONS"; exit 0; fi
if [ "$1 $2" = "--only config_ui" ]; then
    [ -z "${SS_T_UIFAIL:-}" ] || exit 1
    git -C "$SS_PRIMARY" rev-parse HEAD >> "$SS_UIBUILDS"
    [ -z "${SS_T_PROBE:-}" ] || { flock -n "$SS_STATE.lock" true; echo "rc=$?" > "$SS_T_PROBE"; }
    rm -f "$HOME/.himmel/state/config-ui-rebuild-pending"
fi
exit 0
EOF2
cat > "$W/gh-ui" <<'EOF2'
#!/usr/bin/env bash
[ -z "${SS_T_GHDOWN:-}" ] || exit 1
if [ "$1" = api ]; then
    case "$2" in *'path=scripts/config-ui&'*) ;; *) exit 1 ;; esac
    [ -z "${SS_T_NEWEST:-}" ] || { echo "$SS_T_NEWEST"; exit 0; }
    git -C "$(git -C "$SS_PRIMARY" remote get-url origin)" log -1 --format=%H main -- scripts/config-ui
    exit
fi
echo "PR-MERGE ${SS_T_BASE:-main} ${SS_T_OID:-}"
echo "${SS_T_PATH:-scripts/config-ui/server.ts}"
EOF2
chmod +x "$W/update-ui" "$W/gh-ui"
export SS_UIBUILDS="$W/ui-builds"
ui() {
    : > "$SS_CALLS"; export SS_T_VERSIONS="$W/ver-current"
    out="$(SS_PRIMARY="$U" SS_UPDATE="$W/update-ui" SS_GH="$W/gh-ui" bash "$SCRIPT" "$@" 2>&1)"
}
ui_pulse() { : > "$W/files"; ui --files "$W/files"; }
ui_reset() { rm -f "$CUI_MARK" "$CUI_OWED" "$HOME/.himmel/state/config-ui-built-tree" "$SS_STATE"; : > "$SS_UIBUILDS"; }
builds() { wc -l < "$SS_UIBUILDS" | tr -d ' '; }
mark() { if [ -e "$CUI_OWED" ]; then echo yes; else echo no; fi; }

ui_reset
oid="$(uahead one)"
SS_T_OID="$oid" ui --pr 20
check "59 sync before the pull: no rebuild of the old code" "$(builds)" 0
check "59 the mark is set" "$(mark)" yes
check "59 the failed-build mark, which the hourly rebuild acts on, stays unset" "$([ -e "$CUI_MARK" ] && echo yes || echo no)" no
contains "59 a line says a restart is owed" "$out" "SKIP config_ui merge-not-in-checkout"
check "59 the state is not ok" "$(cat "$SS_STATE")" "BEHIND:config_ui-waiting"
ui_pulse
check "60 still not pulled: still no rebuild" "$(builds) $(mark)" "0 yes"
SS_T_PATH=docs/x.md SS_T_OID="$(ugit rev-parse HEAD)" ui --pr 21
check "60 another PR that is here does not release it" "$(builds) $(mark)" "0 yes"
ugit merge -q --ff-only "$oid"
ui_pulse
check "61 the later sync makes up for it: one restart, on the merged code" "$(cat "$SS_UIBUILDS")" "$oid"
check "61 the mark is gone and the state ok" "$(mark) $(cat "$SS_STATE")" "no ok"
ui_pulse
check "61 exactly once" "$(builds)" 1

ui_reset
SS_T_OID="$oid" ui --pr 22
check "62 sync after the pull: exactly one restart, no mark" "$(builds) $(mark) $(cat "$SS_STATE")" "1 no ok"

ui_reset
SS_T_OID="" ui --pr 23
check "63 merge commit not known: no restart, the mark" "$(builds) $(mark)" "0 yes"
contains "63 a plain line" "$out" "SKIP config_ui merge-commit-not-known"
check "63 never a success" "$(cat "$SS_STATE")" "BEHIND:config_ui-waiting"
ui_pulse
check "63 still not named: still waiting" "$(builds) $(mark)" "0 yes"
SS_T_OID="$oid" ui_pulse
check "63 named and here: one restart, mark gone" "$(builds) $(mark) $(cat "$SS_STATE")" "1 no ok"

ui_reset
SS_T_GHDOWN=1 ui --pr 24
check "64 GitHub does not answer: no restart, the mark" "$(builds) $(mark)" "0 yes"
contains "64 a plain line" "$out" "SKIP config_ui merge-commit-not-known"
contains "64 and still names the failure" "$out" "STATION=failed:gh-pr-view"
oid2="$(uahead two)"
SS_T_OID="$oid2" ui_pulse
check "64 answered but not pulled: waiting" "$(builds) $(mark)" "0 yes"
ugit merge -q --ff-only "$oid2"
SS_T_OID="$oid2" ui_pulse
check "64 pulled: one restart, mark gone" "$(builds) $(mark) $(cat "$SS_STATE")" "1 no ok"

ui_reset
SS_T_PATH=docs/x.md SS_T_OID="$(uahead three)" ui --pr 25
check "65 control, a merge off the page before the pull: nothing happens" "$(builds) $(mark) $(cat "$SS_STATE")" "0 no ok"

ui_reset
SS_T_BASE=release/1 SS_T_OID="$(uahead four)" ui --pr 26
check "66 a merge into another branch owes nothing here" "$(builds) $(mark) $(cat "$SS_STATE")" "0 no ok"

dead=0000000000000000000000000000000000000000
ui_reset
printf '%s\n' "$dead" "$(ugit rev-parse HEAD)" > "$CUI_OWED"
ui_pulse
check "67 a commit never found holds back no other line" "$(builds) $(cat "$CUI_OWED")" "1 $dead"
check "67 and stays visible" "$(cat "$SS_STATE")" "BEHIND:config_ui-waiting"
SS_T_OID="$(ugit rev-parse HEAD)" ui --pr 27
check "67 nor a later merge that is here" "$(builds)" 2

ui_reset
oid5="$(uahead scripts/config-ui/a)"
SS_T_OID="$oid5" ui --pr 28
ugit merge -q --ff-only "$oid5"
ugit rev-parse HEAD:scripts/config-ui > "$HOME/.himmel/state/config-ui-built-tree"
ui_pulse
check "68 the hourly rebuild got there first: no second restart" "$(builds) $(mark) $(cat "$SS_STATE")" "0 no ok"

ui_reset
ugit rev-parse HEAD > "$CUI_OWED"
SS_T_UIFAIL=1 ui_pulse
check "69 a failed rebuild keeps the line" "$(mark) $(cat "$SS_STATE")" "yes BEHIND:config_ui-failed"
ui_pulse
check "69 the next sync makes up for it" "$(builds) $(mark) $(cat "$SS_STATE")" "1 no ok"

ui_reset
SS_T_GHDOWN=1 ui --pr 29
SS_T_PATH=docs/x.md SS_T_OID="$(ugit rev-parse HEAD)" ui_pulse
check "70 an unread PR that turns out to be off the page: no restart" "$(builds) $(mark) $(cat "$SS_STATE")" "0 no ok"

ui_reset
mkdir -p "$CUI_OWED"
SS_T_GHDOWN=1 ui --pr 30
contains "71 a list that cannot be written is said so" "$out" "SKIP config_ui mark-not-written"
rmdir "$CUI_OWED"

ui_files() { printf '%s\n' scripts/config-ui/a > "$W/files"; ui --files "$W/files"; }
ui_reset
oid6="$(uahead scripts/config-ui/a)"
ugit update-ref refs/remotes/origin/main "$oid6"
ui_files
check "72 changed paths before the pull: no restart, the mark" "$(builds) $(mark) $(cat "$SS_STATE")" "0 yes BEHIND:config_ui-waiting"
ugit merge -q --ff-only "$oid6"
SS_T_OID="$oid6" ui --pr 31
ugit rev-parse HEAD:scripts/config-ui > "$HOME/.himmel/state/config-ui-built-tree"
ui_files
check "73 changed paths after the merge was built: no second restart" "$(builds) $(mark) $(cat "$SS_STATE")" "1 no ok"
SS_T_OID="$oid6" ui --pr 31
check "74 the same merge named again after the build: no restart" "$(builds)" 1

ui_reset
ugit rev-parse HEAD > "$CUI_OWED"
chmod 000 "$CUI_OWED"
if [ ! -r "$CUI_OWED" ]; then
    ui_pulse
    check "75 a list that cannot be read is kept and said" "$(mark) $(cat "$SS_STATE")" "yes BEHIND:config_ui-waiting"
fi
chmod 600 "$CUI_OWED"

ui_reset
ugit rev-parse HEAD:scripts/config-ui > "$HOME/.himmel/state/config-ui-built-tree"
oid7="$(uahead scripts/config-ui/a)"
ugit update-ref refs/heads/upstream "$oid7"
git init -q --bare "$W/ui-origin"
ugit remote add origin "$W/ui-origin"
git -C "$W/ui-origin" fetch -q "$U" refs/heads/upstream:refs/heads/main
ugit update-ref refs/remotes/origin/main "$oid6"
ui_files
check "76 stale origin/main cannot dismiss an unseen merge" "$(builds) $(mark) $(cat "$SS_STATE")" "0 yes BEHIND:config_ui-waiting"
ugit merge -q --ff-only "$oid7"
ui_pulse
check "76 the next pulse builds the merged checkout" "$(cat "$SS_UIBUILDS") $(mark) $(cat "$SS_STATE")" "$oid7 no ok"

ui_reset
ugit update-ref refs/remotes/origin/main "$oid7"
mkdir "$CUI_OWED"
check "77 setup: the list path is a directory" "$([ -d "$CUI_OWED" ] && echo yes || echo no)" yes
ui_files
check "77 an unwritable list cannot suppress a ready build" "$(cat "$SS_UIBUILDS") $(cat "$SS_STATE")" "$oid7 ok"
rmdir "$CUI_OWED"

ui_reset
ucommit scripts/config-ui/a
oid8="$(ugit rev-parse HEAD)"
ucommit unrelated
git -C "$W/ui-origin" fetch -q "$U" HEAD:refs/heads/main
ugit reset -q --hard "$oid8"
ui_files
check "78 an unrelated commit behind the page merge does not delay the restart" "$(cat "$SS_UIBUILDS") $(mark) $(cat "$SS_STATE")" "$oid8 no ok"

ui_reset
SS_T_NEWEST=null ui_files
check "79 an answer that names no commit keeps the notification" "$(builds) $(cat "$CUI_OWED" 2>/dev/null) $(cat "$SS_STATE")" "0 files BEHIND:config_ui-waiting"

ui_reset
SS_T_PROBE="$W/ui-probe" ui_files
check "80 no second sync can add to the list between its read and its rewrite" "$(cat "$W/ui-probe" 2>/dev/null)" "rc=1"

ui_reset
oid9="$(uahead scripts/config-ui/a)"
mkdir "$CUI_OWED"
SS_T_OID="$oid9" ui --pr 32
rmdir "$CUI_OWED"
ugit merge -q --ff-only "$oid9"
git -C "$W/ui-origin" fetch -q "$U" +HEAD:refs/heads/main
ui_pulse
check "81 a restart whose list could not be written is still made up" "$(cat "$SS_UIBUILDS") $(cat "$SS_STATE")" "$oid9 ok"

ui_reset
ugit remote rename origin upstream
oid10="$(uahead scripts/config-ui/a)"
SS_T_NEWEST="$oid10" ui_files
check "82 a remote with another name is asked before any restart" "$(builds) $(mark) $(cat "$SS_STATE")" "0 yes BEHIND:config_ui-waiting"
ugit remote rename upstream origin

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
