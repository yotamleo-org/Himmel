#!/usr/bin/env bash
# evidence: station-sync.sh does not restart the Telegram bridge for a merge the main checkout does not have yet, keeps the station BEHIND, and restarts it exactly once after the checkout has moved, even with an empty file list.
# verify: fix
# not-shown: The real telegram-bridge.service, its 15-minute job and the live main checkout (https://www.freedesktop.org/software/systemd/man/latest/systemctl.html); a stub counts the restarts, the checkout is a scratch repository.
# mutate: scripts/handover/chief-kit/station-sync.sh::case "$rc" in 0) ;; 1) hold="merge-not-in-checkout" ;; *) hold="git-unanswered" ;; esac
set -u

. scripts/lib/prim.sh
d="$(tmpdir)" || exit 1
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/home"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

p="$d/primary"
git init -q "$p" || fail "no scratch repository"
pgit() { git -C "$p" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
mkdir -p "$p/scripts/telegram"
echo old > "$p/scripts/telegram/poller.ts"
{ pgit add -A && pgit commit -qm old; } || fail "no scratch commit"
old="$(pgit rev-parse HEAD)"
echo new > "$p/scripts/telegram/poller.ts"
{ pgit commit -qam new && pgit update-ref refs/remotes/origin/main HEAD && pgit reset -q --hard "$old"; } || fail "no scratch merge"

cat > "$d/update" <<'EOS'
#!/usr/bin/env bash
[ "$1" = "--versions" ] && printf '    himmel         current  v1          v1\n'
exit 0
EOS
cat > "$d/systemctl" <<'EOS'
#!/usr/bin/env bash
[ "$2" != "restart" ] || git -C "$SS_PRIMARY" rev-parse HEAD >> "$RESTARTS"
exit 0
EOS
printf '#!/usr/bin/env bash\nexit 0\n' > "$d/usage"
chmod +x "$d/update" "$d/systemctl" "$d/usage"
printf '%s\n' "$old" > "$d/bridge-restart.sha"
: > "$d/restarts"
sync_run() {
    printf '%s' "$1" > "$d/files"
    HOME="$d/home" SS_PRIMARY="$p" SS_UPDATE="$d/update" SS_STATE="$d/state" SS_QMD_CLONE="$d/none" \
        SS_SYSTEMCTL="$d/systemctl" RESTARTS="$d/restarts" SS_USAGE_COMPUTE="$d/usage" \
        HIMMEL_USAGE_STORE="$d/store" SS_USAGE_DIAG_DIR="$d/store" \
        bash scripts/handover/chief-kit/station-sync.sh --files "$d/files" 2>&1
}

first="$(sync_run 'scripts/telegram/poller.ts
')"
printf '%s\n' "$first" | grep -E 'bridge_restart|^STATION=' | sed 's/[=:]/& /g'
n="$(wc -l < "$d/restarts" | tr -d ' ')"
echo "restarts before the checkout moved: $n, state: $(sed 's/:/: /g' "$d/state")"
[ "$n" = 0 ] || fail "the bridge was restarted on the old code"
case "$(cat "$d/state")" in BEHIND:*bridge_restart-waiting*) ;; *) fail "the owed restart is not in the state" ;; esac

pgit merge -q --ff-only refs/remotes/origin/main || fail "the scratch checkout did not move"
second="$(sync_run '')"
printf '%s\n' "$second" | grep -E 'bridge_restart|^STATION=' | sed 's/[=:]/& /g'
n="$(wc -l < "$d/restarts" | tr -d ' ')"
echo "restarts after the checkout moved: $n, state: $(sed 's/:/: /g' "$d/state")"
[ "$n" = 1 ] || fail "expected exactly one restart after the checkout moved, got $n"
[ "$(cat "$d/restarts")" = "$(pgit rev-parse HEAD)" ] || fail "the restart did not load the merged commit"
[ "$(cat "$d/state")" = ok ] || fail "the marker stayed after the restart"
echo "EVIDENCE-CLAIM holds"
