#!/usr/bin/env bash
# evidence: station-sync.sh --pr does not restart the Status page for a merge the main checkout does not have yet, says the restart is owed, and the next sync after the checkout has moved restarts it exactly once.
# verify: fix
# not-shown: The real himmel-ui.service, the rebuild itself, GitHub and the live main checkout (https://www.freedesktop.org/software/systemd/man/latest/systemctl.html); a stand-in for the update counts the restarts, a stand-in names the merge, the checkout is a scratch repository.
# mutate: scripts/handover/chief-kit/station-sync.sh::git -C "$PRIMARY" merge-base --is-ancestor "$1" HEAD 2>/dev/null
set -u

. scripts/lib/prim.sh
d="$(tmpdir)" || exit 1
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/home"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

p="$d/primary"
git init -q "$p" || fail "no scratch repository"
pgit() { git -C "$p" -c user.name=fixture -c user.email=fixture -c commit.gpgsign=false "$@"; }
mkdir -p "$p/scripts/config-ui"
echo old > "$p/scripts/config-ui/server.ts"
{ pgit add -A && pgit commit -qm old; } || fail "no scratch commit"
old="$(pgit rev-parse HEAD)"
echo new > "$p/scripts/config-ui/server.ts"
pgit commit -qam new || fail "no scratch merge"
merged="$(pgit rev-parse HEAD)"
pgit reset -q --hard "$old" || fail "the scratch checkout did not go back"

cat > "$d/update" <<'EOS'
#!/usr/bin/env bash
[ "$1" = "--versions" ] && printf '    himmel         current  v1          v1\n'
[ "$1 ${2:-}" != "--only config_ui" ] || git -C "$SS_PRIMARY" rev-parse HEAD >> "$RESTARTS"
exit 0
EOS
cat > "$d/gh" <<'EOS'
#!/usr/bin/env bash
echo "PR-MERGE main $MERGED"
echo scripts/config-ui/server.ts
EOS
printf '#!/usr/bin/env bash\nexit 0\n' > "$d/usage"
chmod +x "$d/update" "$d/gh" "$d/usage"
: > "$d/restarts"
: > "$d/files"
sync_run() {
    HOME="$d/home" SS_PRIMARY="$p" SS_UPDATE="$d/update" SS_GH="$d/gh" MERGED="$merged" SS_STATE="$d/state" \
        SS_QMD_CLONE="$d/none" SS_SYSTEMCTL="$d/none" RESTARTS="$d/restarts" SS_USAGE_COMPUTE="$d/usage" \
        HIMMEL_USAGE_STORE="$d/store" SS_USAGE_DIAG_DIR="$d/store" \
        bash scripts/handover/chief-kit/station-sync.sh "$@" 2>&1
}

first="$(sync_run --pr 1)"
show() { grep -E 'config_ui|^STATION=' | sed -E 's/ [0-9a-f]{40}//; s/ \(list: [^)]*\)//; s/[=:]/& /g'; }
printf '%s\n' "$first" | show
n="$(wc -l < "$d/restarts" | tr -d ' ')"
echo "restarts before the checkout moved: $n, state: $(sed 's/:/: /g' "$d/state")"
[ "$n" = 0 ] || fail "the page was restarted on the old code"
case "$first" in *"the Status page restart is owed"*) ;; *) fail "no line says a restart is owed" ;; esac
case "$(cat "$d/state")" in BEHIND:*config_ui-waiting*) ;; *) fail "the owed restart is not in the state" ;; esac

pgit merge -q --ff-only "$merged" || fail "the scratch checkout did not move"
second="$(sync_run --files "$d/files")"
printf '%s\n' "$second" | show
n="$(wc -l < "$d/restarts" | tr -d ' ')"
echo "restarts after the checkout moved: $n, state: $(sed 's/:/: /g' "$d/state")"
[ "$n" = 1 ] || fail "expected exactly one restart after the checkout moved, got $n"
[ "$(cat "$d/restarts")" = "$merged" ] || fail "the restart did not load the merged commit"
[ "$(cat "$d/state")" = ok ] || fail "the marker stayed after the restart"
sync_run --files "$d/files" >/dev/null || fail "the further sync exits non-zero"
[ "$(wc -l < "$d/restarts" | tr -d ' ')" = 1 ] || fail "a further sync restarted again"
[ "$(cat "$d/state")" = ok ] || fail "the further sync left a marker"
echo "EVIDENCE-CLAIM holds"
