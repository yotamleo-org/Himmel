#!/usr/bin/env bash
# evidence: A Jira write through the CLI's client changes the written ticket's file in the local copy in the same call, and a station pulse with no chief document renews the copy and its version list; the spool step passes with the real owed-events (https://bun.sh/docs/runtime/typescript).
# not-shown: the real Jira (a stand-in fetch for https://developer.atlassian.com/cloud/jira/platform/ answers), the command layer above the client, a pulse started by the station's own timer, and that station.heal off skips the heal (covered by scripts/observability/test-station-state-pulse.sh)
# verify: fix
# tools: bun
# mutate: scripts/observability/station-state-pulse.sh::step_jira_copy "$repo"
set -u
unset "${!PULSE_@}" HIMMEL_JIRA_MIRROR

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
command -v bun >/dev/null || { echo "setup: no bun"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-7219.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" JIRA_PROJECT_KEY="ACME"
. scripts/lib/ticket-status.sh
unset TICKET_STATUS_STATE_DIR
copy=$(ts_state_dir)/jira-mirror/$JIRA_PROJECT_KEY
mkdir -p "$copy" "$w/pulse" || fail "no scratch directories"
printf '{"lastSync":"2026-12-01T00:00:00.000Z","total":1,"project":"ACME"}\n' > "$copy/.cursor.json"
echo stale > "$copy/ACME-1.md"

echo "1. a comment through the Jira client, against a stand-in Jira"
NO_COLOR=1 bun --no-install - >"$w/cli.log" 2>&1 <<'JS' || fail "the comment write failed: $(tail -n 3 "$w/cli.log")"
const host = "127.0.0.1:9";
Object.assign(process.env, { JIRA_BASE_URL: `https://${host}`, JIRA_ALLOW_HOST: host, JIRA_EMAIL: "u", JIRA_API_TOKEN: "t" });
globalThis.fetch = async (input) => {
  const path = new URL(String(input)).pathname;
  const body = path.endsWith("/myself") ? { accountId: "me" }
    : path.endsWith("/issue/ACME-1") ? { key: "ACME-1", fields: { summary: "written just now", comment: { comments: [], total: 0 } } }
    : {};
  return new Response(JSON.stringify(body), { headers: { "content-type": "application/json" } });
};
const { request } = await import("./scripts/jira/src/client.ts");
await request("POST", "/issue/ACME-1/comment", { body: {} });
JS
grep -q 'written just now' "$copy/ACME-1.md" || fail "the copy's file did not change with the write"
echo "   the ticket's file holds the new text"

echo "2. a pulse with no chief document"
cat > "$w/jira" <<EOF
#!/usr/bin/env bash
case "\$1" in
    mirror) echo renewed > "$copy/ACME-2.md" ;;
    versions) echo v-new ;;
esac
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/ok"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\ncase "$3" in rev-parse) echo aaa ;; esac\n' > "$w/git-stub"
printf '#!/usr/bin/env bash\necho sdrift=0:00000000\n' > "$w/drift"
chmod +x "$w/jira" "$w/ok" "$w/git-stub" "$w/drift"
export PULSE_DRIFT="$w/drift" PULSE_PR_OWNERS="$w/ok"
echo v-old > "$copy.versions.tsv"
HIMMEL_TEST_FIXTURE=1 HIMMEL_STATE_HEALTH_ALLOW_DIR="$w" PULSE_REPO="$repo" PULSE_STATE_DIR="$w/pulse" PULSE_ALERT="$w/ok" PULSE_GIT="$w/git-stub" \
    PULSE_SYNC="$w/ok" PULSE_OWED="$w/ok" PULSE_SWEEP="$w/ok" PULSE_USAGE="$w/ok" PULSE_CHIEF_LOAD="$w/ok" PULSE_BOARD="$w/ok" PULSE_JIRA="$w/jira" \
    bash scripts/observability/station-state-pulse.sh run >"$w/pulse.log" 2>&1 || fail "the pulse failed: $(tail -n 3 "$w/pulse.log")"
[ -f "$copy/ACME-2.md" ] || fail "the pulse did not renew the copy"
[ "$(cat "$copy.versions.tsv")" = v-new ] || fail "the pulse did not renew the version list"
echo "   the copy and the version list are renewed"

echo "3. a pulse with a chief document, through the real owed-events call"
mkdir -p "$w/bucket" "$w/pulse/cp" || fail "no scratch directories"
: > "$w/bucket/chief-a.md"
printf '{"chiefs":{"chief-a":{"state":"active","doc":"%s"}},"epochs":{},"v":1}\n' "$w/bucket/chief-a.md" > "$w/pulse/cp/chief-target.json"
HANDOVER_DIR="$w/bucket" HIMMEL_TEST_FIXTURE=1 HIMMEL_STATE_HEALTH_ALLOW_DIR="$w" PULSE_REPO="$repo" PULSE_STATE_DIR="$w/pulse" PULSE_ALERT="$w/ok" PULSE_GIT="$w/git-stub" \
    PULSE_SYNC="$w/ok" PULSE_SWEEP="$w/ok" PULSE_USAGE="$w/ok" PULSE_CHIEF_LOAD="$w/ok" PULSE_BOARD="$w/ok" PULSE_JIRA="$w/jira" \
    bash scripts/observability/station-state-pulse.sh run >"$w/pulse.log" 2>&1 || fail "the pulse with a chief document failed: $(tail -n 3 "$w/pulse.log")"
grep -q '"last_rc":0,.*"consecutive_skips":0' "$w/pulse/health/owe_spool.json" 2>/dev/null || fail "the spool step did not run"
echo "   the spool step ends good"
echo "EVIDENCE-CLAIM holds"
