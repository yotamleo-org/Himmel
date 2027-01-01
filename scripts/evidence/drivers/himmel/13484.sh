#!/usr/bin/env bash
# verify: feature
# evidence: once a day the station pulse names a ticket in work that no open pull request and no live thread carries, keeps one with a pull request and one with a thread out of the list, and writes nothing to GitHub.
# mutate: scripts/observability/station-state-pulse.sh::step_ticket_drift "$repo"
set -u
# not-shown: the live T3 database, Jira and GitHub, replaced by a made-up database, a made-up Jira copy and a stub gh (https://cli.github.com/manual/gh_pr_list)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
PULSE="$ROOT/scripts/observability/station-state-pulse.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-13484.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HIMMEL_SECRETS_KEYRING=off
p=ACME
export HOME="$w/home" HIMMEL_STATE_HEALTH_ALLOW_DIR="$w" HIMMEL_TEST_FIXTURE=1
export HANDOVER_DIR="$w/handover" HIMMEL_CONFIG_DIR="$w/conf" JIRA_PROJECT_KEY="$p" HIMMEL_JIRA_MIRROR="$w/mirror"
export PULSE_STATE_DIR="$w/state" PULSE_REPO="$ROOT" PULSE_UNIT_DIR="$w/units" REMOTE_LOG="$w/remote" T3_USERDATA="$w/t3"
unset GH_TOKEN GITHUB_TOKEN TICKET_STATUS_STATE_DIR HIMMEL_QUOTA_DIR CP_STATE_DIR T3CODE_HOME PULSE_DRIFT
mkdir -p "$HOME" "$HANDOVER_DIR/me/himmel" "$HIMMEL_CONFIG_DIR" "$HIMMEL_JIRA_MIRROR" "$PULSE_STATE_DIR" "$T3_USERDATA" "$w/bin" "$w/ghroot"
dot=.
: > "$w/ghroot/${dot}env"; : > "$REMOTE_LOG"

for s in quiet alert; do printf '#!/usr/bin/env bash\nexit 0\n' > "$w/$s"; done
cat > "$w/git" <<'EOF'
#!/usr/bin/env bash
[ "$3" != rev-parse ] || echo aaa
exit 0
EOF
echo '{"lastSync":"2026-01-02T00:00:00.000Z","total":3}' > "$HIMMEL_JIRA_MIRROR/.cursor.json"
for n in 6 7 8; do
    printf -- '---\nkey: "ACME-%s"\nstatus: "In Progress"\nstatusCategory: "In Progress"\nupdated: "2026-01-01T00:00:00.000Z"\n---\n' "$n" > "$HIMMEL_JIRA_MIRROR/ACME-$n.md"
done
cat > "$w/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >> "$REMOTE_LOG"
pr() { printf '{"number":%s,"title":"fix: [ACME-%s] x","headRefName":"fix/acme-%s","headRefOid":"aaaaaaaaa","baseRefName":"main","reviewDecision":"","isCrossRepository":false,"author":{"login":"dev"}}' "$1" "$1" "$1"; }
case "$*" in
    "pr list --state open "*) printf '[%s]\n' "$(pr 7)" ;;
    "pr list --state merged "*) echo '[]' ;;
    *mutation*|*" -X"*|*" --method"*|*" --input"*) echo "WRITE gh $*" >> "$REMOTE_LOG"; exit 97 ;;
    "api graphql "*|"api -i graphql "*|"pr view "*) echo '{}' ;;
    "pr checks "*) echo '[]' ;;
    *" -f "*|*" -F "*|*" --field "*|*" --raw-field "*) echo "WRITE gh $*" >> "$REMOTE_LOG"; exit 97 ;;
    "api "*) echo '{}' ;;
    *) echo "WRITE gh $*" >> "$REMOTE_LOG"; exit 97 ;;
esac
EOF
chmod +x "$w/quiet" "$w/alert" "$w/git" "$w/bin/gh"
name=statev2.sqlite
python3 -I - "$T3_USERDATA/$name" <<'PY' || fail "made-up T3 database"
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, title TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-build','ACME-8 build',NULL,NULL,'{}')")
con.commit()
PY

PATH="$w/bin:$PATH" GH_REPO=acme/app GH_READ_ENV_ROOT="$w/ghroot" \
    PULSE_SYNC="$w/quiet" PULSE_OWED="$w/quiet" PULSE_SWEEP="$w/quiet" PULSE_USAGE="$w/quiet" PULSE_CHIEF_LOAD="$w/quiet" \
    PULSE_BOARD="$w/quiet" PULSE_BRANCHES="$w/quiet" PULSE_ALERT="$w/alert" PULSE_GIT="$w/git" \
    bash "$PULSE" run > "$w/out" 2>&1

D="$PULSE_STATE_DIR/daily"
grep -q '^NOBODY ACME-6 ' "$D/ticket_drift.txt" 2>/dev/null || { tail -n 20 "$w/out"; fail "the ticket nobody works on is not named"; }
! grep -q 'ACME-7' "$D/ticket_drift.txt" || fail "a ticket with an open pull request is listed"
! grep -q 'ACME-8' "$D/ticket_drift.txt" || fail "a ticket with a thread is listed"
! grep -q '^WRITE' "$REMOTE_LOG" || fail "a write to GitHub was tried"
echo "EVIDENCE-CLAIM holds"
