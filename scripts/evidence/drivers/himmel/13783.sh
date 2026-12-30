#!/usr/bin/env bash
# evidence: A stop command killed during its send, then repeated, leaves status successful.
# not-shown: a real T3 server; a stand-in answers the thread commands, and no hold placed by hand is tried
# verify: fix
# mutate: scripts/handover/chief-kit/stop.sh::printf '#retried\t%s\n' "$stamp" >> "$old" || say "WARNING: could not record retry in $old"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
stop="$PWD/scripts/handover/chief-kit/stop.sh"
w="$(mktemp -d "${TMPDIR:?}/13783.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat > "$w/t3" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "thread list") cat "$STUB_LIST" ;;
  "thread show") jq -c --arg k "$3" '{thread: (map(select(.threadId == $k)) | first), messages: []}' "$STUB_LIST" ;;
  "thread send") if [ -n "${STUB_HANG:-}" ]; then : > "$STUB_LOG.hanging"; sleep 30; exit 1; fi
      body="$(cat)"; q="'"; rid="run-$$"
      sqlite3 -cmd ".timeout 15000" "$T3_SEND_DB" "INSERT INTO orchestration_v2_projection_runs VALUES ('$rid','$3',json_object('startedAt','2026-01-01T00:00:00Z'));
        INSERT INTO orchestration_v2_projection_messages VALUES ('m-$rid','$3','$rid','user','2026-01-01T00:00:00Z',json_object('text','${body//$q/$q$q}'))" ;;
esac
STUB
chmod +x "$w/t3"
printf '[{"threadId":"id-idle","title":"idle-one","status":"idle","settled":false,"latestRunId":"r0","projectId":"p"}]\n' > "$w/list.json"
export T3_SEND_BIN="$w/t3" T3_SEND_PROJECT="$w" STUB_LIST="$w/list.json" T3_THREAD_ID=id-me
u="$w/u"
export HOME="$u"
export XDG_STATE_HOME="$u/state"
export T3CODE_HOME="$u/t3"
export T3_SEND_DB="$u/t3.db"
export STUB_LOG="$u/sends"
mkdir -p "$T3CODE_HOME/userdata"
cd "$T3CODE_HOME/userdata" || fail "no fixture folder"
jq -n '{providerInstances:{worker:{driver:"claudeAgent",enabled:true,config:{}}}}' > settings.json
cd "$w" || fail "no scratch"
sqlite3 "$T3_SEND_DB" "CREATE TABLE orchestration_v2_projection_projects (x);
  CREATE TABLE projection_projects (project_id, workspace_root, deleted_at);
  CREATE TABLE orchestration_v2_projection_threads (thread_id, provider_instance_id, payload_json);
  CREATE TABLE orchestration_v2_projection_runs (run_id, thread_id, payload_json);
  CREATE TABLE orchestration_v2_projection_runtime_requests (thread_id, kind, status);
  CREATE TABLE orchestration_v2_projection_messages (message_id, thread_id, run_id, role, created_at, payload_json);
  INSERT INTO projection_projects VALUES ('p', '$w', NULL);
  INSERT INTO orchestration_v2_projection_threads VALUES ('id-me','worker','{}'), ('id-idle','worker','{}');"

echo "stop.sh pr 7, killed during the send"
STUB_HANG=1 setsid bash "$stop" pr 7 "wrong head" --tell idle-one >"$w/out" 2>&1 &
p=$!
for _ in {1..300}; do
  [ -e "$STUB_LOG.hanging" ] && break
  sleep 0.2
done
[ -e "$STUB_LOG.hanging" ] || { tail -n 5 "$w/out"; fail "the send never started"; }
kill -KILL -- "-$p" 2>/dev/null; wait "$p" 2>/dev/null
bash "$stop" status >"$w/out" 2>&1; rc=$?
echo "after the kill: status rc=$rc"; grep -F 'still being sent' "$w/out"
[ "$rc" -ne 0 ] || fail "the broken-off send did not show"
bash "$stop" pr 7 "wrong head" --tell idle-one >"$w/out" 2>&1; echo "repeat: rc=$?"
bash "$stop" status >"$w/out" 2>&1; rc=$?
echo "after the repeat: status rc=$rc"; grep -E 'retried|still being sent|in force' "$w/out"
[ "$rc" -eq 0 ] || fail "status still fails after the repeat"
echo "EVIDENCE-CLAIM holds"
