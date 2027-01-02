#!/usr/bin/env bash
# evidence: of an entry for every profile, an update removes exactly the four folded and twelve unused Claude ones, the retired signer and twelve Antigravity ones; the open-thread list answers; the folds add no right
# verify: fix
# mutate: scripts/t3/provider-instances.sh::[ "${pair%%:*}" != codex ] || continue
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
c.executescript("""
CREATE TABLE orchestration_v2_projection_runs (run_id, thread_id, ordinal, status, payload_json);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id, thread_id, payload_json);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id, thread_id, run_id, type, status, payload_json);
""")
for tid, settled in (("open", None), ("done", "settled")):
    payload = {"settledOverride": settled, "modelSelection": {"instanceId": "i"}}
    c.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,'1','1',NULL,NULL,?)", (tid, tid, json.dumps(payload)))
c.commit()
PY
bash "$repo/scripts/t3/thread-list.sh" --open "$w/db" >"$w/open" 2>/dev/null || fail "the open-thread list gives no answer"
jq -e '.instances == {"i": ["open (open)"]}' "$w/open" >/dev/null || fail "the open-thread list does not name the unsettled thread"
echo "  the unsettled thread is named, the settled one is not;"

echo "5. what an update removes when every profile has an entry"
f="$w/checkout"
mkdir -p "$f/scripts/himmelctl" "$f/marketplace/plugins" "$w/h/.claude/himmel" "$w/seeded" || fail "no scratch checkout"
for d in lib lanes t3 codex guardrails antigravity himmelctl/lib; do
    cp -R "$repo/scripts/$d" "$f/scripts/$d" || fail "cannot copy scripts/$d"
done
cp "$repo/scripts/chokepoints.json" "$f/scripts/chokepoints.json" || fail "cannot copy the chokepoint list"
for m in "$repo"/marketplace/plugins/*/.mcp.json; do
    [ -f "$m" ] || continue
    p="${m%/.mcp.json}"
    mkdir -p "$f/marketplace/plugins/${p##*/}" || fail "cannot make a plugin folder"
    cp "$m" "$f/marketplace/plugins/${p##*/}/.mcp.json" || fail "cannot copy a plugin server file"
done
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n[ "${2:-}" = --mcp-config ] || echo "/stable/h1/$1.json"\n' >"$f/scripts/lanes/profile-settings.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\ncase "$1" in --purposes) echo "{}" ;; --apply|--list|--check) ;; *) exit 2 ;; esac\n' >"$f/scripts/codex/codex-profiles.sh"
git -C "$f" init -q || fail "cannot start the scratch checkout"
git -C "$f" add -A || fail "cannot stage the scratch checkout"
git -C "$f" -c user.name=t -c user.email=t@t commit -qm fixture || fail "cannot commit the scratch checkout"
jq -n --slurpfile c "$reg" --slurpfile a "$repo/scripts/t3/antigravity-profiles.json" --slurpfile x "$repo/scripts/codex/codex-profiles.json" '
  def names($r): ($r[0].profiles | keys_unsorted[]);
  {providerInstances: ([
    (names($c) | {key: ("claudeAgent_" + .), value: {driver: "claudeAgent", enabled: true, usageAccess: "allowed",
        config: {launchArgs: ("--settings /x/0123456789ab/" + (if . == "operator" then "artifact-deny" else . end) + ".json")}}}),
    (names($a) | {key: ("antigravity_" + .), value: ({driver: "antigravity", enabled: true}
        + (if . == "chief" then {} else {environment: [{name: "HIMMEL_CONSOLE_LEG", value: "1"}]} end))}),
    (names($x) | {key: ("codex_" + .), value: {driver: "codex", enabled: true, config: {launchArgs: "-c \u0027skills.config=[]\u0027"}}})
  ] | from_entries)}' >"$w/seeded/settings.json" || fail "cannot seed the settings file"
cp "$w/seeded/settings.json" "$w/before.json" || fail "cannot keep the seeded file"
HOME="$w/h" HIMMEL_TMP_ROOT="$w/disk" T3_PI_PROFILES="worker-impl" bash "$f/scripts/t3/provider-instances.sh" --apply --close-working-sessions \
    --settings-file "$w/seeded/settings.json" >"$w/update" 2>&1 || { tail -n 5 "$w/update"; fail "the update does not run"; }
# shellcheck disable=SC2016
removed="$(jq -r --slurpfile now "$w/seeded/settings.json" '.providerInstances | keys[] | select($now[0].providerInstances[.] == null)' "$w/before.json" | LC_ALL=C sort | tr '\n' ' ')"
want="antigravity_code-ui antigravity_design-a11y antigravity_design-reference antigravity_design-trial antigravity_lane-content antigravity_lane-impl antigravity_worker-bus antigravity_worker-docs antigravity_worker-e2e antigravity_worker-eval antigravity_worker-gcp antigravity_worker-vm claudeAgent_bare claudeAgent_chief-relay claudeAgent_code claudeAgent_design-3d claudeAgent_design-a11y claudeAgent_design-diagram claudeAgent_design-imagegen claudeAgent_design-motion claudeAgent_design-reference claudeAgent_design-slides claudeAgent_design-trial claudeAgent_lane-content claudeAgent_signer claudeAgent_worker-bus claudeAgent_worker-docs claudeAgent_worker-eval claudeAgent_worker-gcp "
[ "$removed" = "$want" ] || fail "the update removes another set: $removed"
echo "  exactly the four folded and twelve unused Claude entries, the retired signer and twelve Antigravity ones are removed;"

echo "EVIDENCE-CLAIM holds"
