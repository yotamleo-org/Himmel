#!/usr/bin/env bash
# evidence: A Jira write through the CLI's client changes the written ticket's file in the local copy in the same call, and a station pulse with no chief document renews the copy and its version list; the spool step passes with the real owed-events, and station.heal off skips the heal (https://bun.sh/docs/runtime/typescript).
# not-shown: the real Jira (a stand-in fetch for https://developer.atlassian.com/cloud/jira/platform/ answers), the command layer above the client, and a pulse started by the station's own timer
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
export HOME="$w/home" JIRA_PROJECT_KEY=ACME
copy="$HOME/.himmel/state/jira-mirror/ACME"
mkdir -p "$copy" "$w/pulse" || fail "no scratch directories"
printf '{"lastSync":"2026-12-01T00:00:00.000Z","total":1,"project":"ACME"}\n' > "$copy/.cursor.json"
echo stale > "$copy/ACME-1.md"

echo "1. a comment through the Jira client, against a stand-in Jira"
JIRA_BASE_URL=https://127.0.0.1:9 JIRA_ALLOW_HOST=127.0.0.1:9 JIRA_EMAIL=someone@example.invalid JIRA_API_TOKEN=placeholder NO_COLOR=1 \
    bun --no-install - >"$w/cli.log" 2>&1 <<'JS' || fail "the comment write failed: $(tail -n 3 "$w/cli.log")"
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
chmod +x "$w/jira" "$w/ok" "$w/git-stub"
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

echo "4. a station that is behind, with healing switched off"
mkdir -p "$HOME/.himmel"
printf '{"version":1,"station":{"heal":"off"}}\n' > "$HOME/.himmel/config.json"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\ncase "$*" in *--heal*) : > "%s/heal-started" ;; esac\n' "$w" > "$w/sync"
chmod +x "$w/sync"
echo "BEHIND:plugins" > "$w/pulse/station-sync.state"
HANDOVER_DIR="$w/bucket" HIMMEL_TEST_FIXTURE=1 HIMMEL_STATE_HEALTH_ALLOW_DIR="$w" PULSE_REPO="$repo" PULSE_STATE_DIR="$w/pulse" PULSE_ALERT="$w/ok" PULSE_GIT="$w/git-stub" \
    PULSE_SYNC="$w/sync" PULSE_OWED="$w/ok" PULSE_SWEEP="$w/ok" PULSE_USAGE="$w/ok" PULSE_CHIEF_LOAD="$w/ok" PULSE_BOARD="$w/ok" PULSE_JIRA="$w/jira" \
    bash scripts/observability/station-state-pulse.sh run >"$w/pulse.log" 2>&1 || fail "the pulse with healing off failed: $(tail -n 3 "$w/pulse.log")"
[ ! -e "$w/heal-started" ] || fail "a heal was started although healing is off"
grep -q 'skipped:station.heal is off' "$w/pulse/health/station_heal.json" 2>/dev/null || fail "the skipped heal is not recorded with its reason"
grep -q 'station_heal skipped: station.heal is off' "$w/pulse/state-pulse.log" || fail "the pulse log does not say the heal was skipped"
echo "   the heal is recorded as skipped, with its reason"
echo "EVIDENCE-CLAIM holds"
