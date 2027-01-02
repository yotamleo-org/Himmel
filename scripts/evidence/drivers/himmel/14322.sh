#!/usr/bin/env bash
# evidence: the update's Codex step does not run the installer while T3's state shows a working Codex session, and runs it while only a Claude session works.
# verify: fix
# mutate: scripts/himmel-update.sh::echo "    skip: install-himmel-codex.sh not found::+9
# not-shown: a real Codex and a real T3 (https://github.com/openai/codex); the installer is a stand-in and T3's state is made up, read by the real thread-list.sh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-14322.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/root/scripts/codex" "$w/t3/userdata" "$w/codex/plugins/cache" "$w/bin" || fail "cannot build fixtures"
cp -R "$src/scripts/t3" "$src/scripts/lib" "$w/root/scripts/" || fail "cannot copy the scripts"
printf '#!/usr/bin/env bash\necho ran >> %q\n' "$w/installed" > "$w/root/scripts/codex/install-himmel-codex.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/bin/codex"
chmod +x "$w/bin/codex"

step() {
    python3 -I - "$w/t3/userdata" "$1" "$$" <<'PY' || fail "cannot make T3's state"
import datetime, json, os, sqlite3, sys
folder, name, pid = sys.argv[1], sys.argv[2], int(sys.argv[3])
db = os.path.join(folder, "statev2.sqlite")
if os.path.exists(db):
    os.remove(db)
con = sqlite3.connect(db)
p = "orchestration_v2_projection_"
con.execute(f"create table {p}threads (thread_id, title, created_at, updated_at, payload_json, deleted_at, archived_at, project_id)")
con.execute(f"create table {p}runs (thread_id, run_id, ordinal, status, payload_json)")
con.execute(f"create table {p}provider_threads (thread_id, provider_thread_id, payload_json)")
con.execute(f"create table {p}turn_items (thread_id, turn_item_id, run_id, type, status, payload_json)")
who = json.dumps({"providerInstanceId": name})
con.execute(f"insert into {p}threads values ('t', 't', '', '', ?, null, null, 'x')", (who,))
con.execute(f"insert into {p}runs values ('t', 'r', 1, 'running', ?)", (who,))
con.commit()
with open(os.path.join(folder, "server-runtime.json"), "w") as f:
    json.dump({"pid": pid, "startedAt": datetime.datetime.now(datetime.timezone.utc).isoformat()}, f)
PY
    rm -f "$w/installed"
    out="$(HOME="$w" HIMMEL_UPDATE_LIB=1 CODEX_BIN="$w/bin/codex" CODEX_HOME="$w/codex" T3CODE_HOME="$w/t3" \
        bash -c '. "$1/scripts/himmel-update.sh"; ROOT="$2"; update_codex apply' _ "$src" "$w/root" 2>&1)" \
        || fail "the step ended with an error: $out"
    printf '%s\n' "$out" | sed 's/^/   /'
    echo "(end of the step)"
}

echo "a Codex session works"
step codex
[ ! -e "$w/installed" ] || fail "the installer ran beside a working Codex session"
case "$out" in *"a session works: codex"*) ;; *) fail "the step does not say which session it waits for" ;; esac

echo "control: only a Claude session works"
step claudeAgent
[ -e "$w/installed" ] || fail "a working Claude session held the installer back"

echo "EVIDENCE-CLAIM holds"
