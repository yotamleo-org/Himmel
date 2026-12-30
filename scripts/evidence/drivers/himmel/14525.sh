#!/usr/bin/env bash
# evidence: the list of open threads answers from T3's database and names the unsettled thread; the rights comparison of the profile folds still holds
# verify: fix
# mutate: scripts/t3/thread-list.sh::json.dump(open_threads(con), sys.stdout)::+1
# not-shown: T3's own database, a scratch one stands in; what the installed plugins bring, every plugin here is an empty folder (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-14525.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
reg="$repo/scripts/lanes/plugin-profiles.json"

mkdir -p "$w/plugins/empty" || fail "no scratch plugins"
jq --arg dir "$w/plugins/empty" '{plugins: ([.catalog[] | {key: ., value: [{scope: "user", installPath: $dir}]}] | from_entries)}' \
    "$reg" >"$w/plugins/installed_plugins.json" || fail "cannot list the catalog plugins"

compare() { node "$repo/scripts/lanes/rights-compare.mjs" --registry "$1" --plugins "$w/plugins" >"$w/out" 2>&1; }

echo "1. the shipped registry"
compare "$reg" || fail "the shipped folds do not pass"
grep -qx 'OK worker-gcp -> worker-impl' "$w/out" || fail "worker-gcp was not compared with worker-impl"
echo "  every fold: not wider;"

echo "2. one extra allow rule on the replacing entry"
jq '.profiles["worker-impl"].vmLaunch = true' "$reg" >"$w/allow.json" || fail "cannot plant the rule"
compare "$w/allow.json"
[ $? -eq 1 ] || fail "an extra allow rule is not refused"
grep -q '^  + allow ' "$w/out" || fail "the refusal names no allow rule"
echo "  refused, naming the rule;"

echo "3. one extra tool server on the replacing entry"
jq '.profiles["worker-impl"].mcpServers += ["playwright"]' "$reg" >"$w/server.json" || fail "cannot plant the server"
compare "$w/server.json"
[ $? -eq 1 ] || fail "an extra tool server is not refused"
grep -q '^  + server list playwright ' "$w/out" || fail "the refusal names no tool server"
echo "  refused, naming the server;"

echo "4. the open threads of a scratch T3 database"
mkdir -p "$w/db" || fail "no scratch database folder"
python3 -I - "$w/db/statev2.sqlite" <<'PY' || fail "cannot write the scratch database"
import json, sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, title TEXT, created_at TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
for tid, settled in (("open", None), ("done", "settled")):
    payload = {"settledOverride": settled, "modelSelection": {"instanceId": "i"}}
    c.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,'1','1',NULL,NULL,?)", (tid, tid, json.dumps(payload)))
c.commit()
PY
bash "$repo/scripts/t3/thread-list.sh" --open "$w/db" >"$w/open" 2>/dev/null || fail "the open-thread list gives no answer"
jq -e '.instances == {"i": ["open (open)"]}' "$w/open" >/dev/null || fail "the open-thread list does not name the unsettled thread"
echo "  the unsettled thread is named, the settled one is not;"

echo "EVIDENCE-CLAIM holds"
