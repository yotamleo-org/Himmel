#!/usr/bin/env bash
# evidence: t3-send.sh sends to a thread id without reading the thread list, and with --refuse-settled refuses a settled thread with rc 6, unsent; a stub CLI stands in for T3.
# verify: fix
# mutate: scripts/t3/t3-send.sh::t3_id_shaped() {
set -u
# not-shown: a live T3 server (a stub CLI stands in for https://github.com/pingdotgg/t3code), how long a send takes, the lock under two concurrent senders, and the failed-send read-back

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
REPO="$PWD"
. "$REPO/scripts/lib/prim.sh" || fail "no scripts/lib/prim.sh"
W="$(tmpdir)" || fail "no scratch"
trap 'rm -rf "$W"' EXIT

cat > "$W/t3" <<'EOF'
#!/usr/bin/env bash
echo "$1 $2" >> "$CALLS"
case "$1 $2" in
    "thread list") printf '[{"threadId":"id-a","title":"alpha","status":"idle","settled":%s}]\n' "$SETTLED" ;;
    "thread show") printf '{"thread":{"threadId":"id-a","projectId":"p1","title":"alpha","status":"idle","settled":%s},"messages":[]}\n' "$SETTLED" ;;
    "thread send") cat > /dev/null ;;
esac
EOF
chmod +x "$W/t3"
mkdir -p "$W/t3home/userdata"
printf '{"providerInstances":{}}\n' > "$W/t3home/userdata/settings.json"
printf 'wake\n' > "$W/msg"
sqlite3 "$W/db.sqlite" 'CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT, deleted_at TEXT);' \
    "INSERT INTO projection_projects VALUES ('p1','$W',NULL);" || fail "no fixture database"

send() {
    : > "$W/calls"
    rm -f "$W/ledger"
    env -u T3M_DB T3_SEND_BIN="$W/t3" T3_SEND_PROJECT="$W" T3CODE_HOME="$W/t3home" \
        T3_SEND_LEDGER="$W/ledger" T3_SEND_LOCKDIR="$W/locks" T3_SEND_DB="$W/db.sqlite" CALLS="$W/calls" SETTLED="$1" \
        bash "$REPO/scripts/t3/t3-send.sh" "${@:2}" id-a "$W/msg" > "$W/out" 2>&1
}

send false || { cat "$W/out"; fail "a send to a thread id failed"; }
grep -q '^thread send' "$W/calls" || fail "nothing was sent"
lists="$(grep -c '^thread list' "$W/calls")"
[ "$lists" = 0 ] || fail "a send to a thread id read the thread list $lists times"
send true --refuse-settled
rc=$?
[ "$rc" = 6 ] || fail "--refuse-settled on a settled thread gave rc $rc"
[ "$(grep -c '^thread send' "$W/calls")" = 0 ] || fail "a settled thread was sent to"

echo "a send to a thread id reads no thread list, and a settled thread is refused with rc 6, unsent"
echo "EVIDENCE-CLAIM holds"
