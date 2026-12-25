#!/usr/bin/env bash
# verify: feature
# evidence: once a day the station pulse names a ticket with a wrong state and an open pull request nobody looks after, keeps a pull request that has a builder out of the list, and writes nothing to GitHub.
# mutate: scripts/observability/station-state-pulse.sh::step_pr_owners "$repo"
set -u
# not-shown: the live T3 database, Jira and GitHub, replaced by a made-up database, a stub drift check and a stub gh, so nothing is shown about what the real drift check does with Jira (https://cli.github.com/manual/gh_pr_list)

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
unset GH_TOKEN GITHUB_TOKEN HIMMEL_FOCUS_DRIFT TICKET_STATUS_STATE_DIR HIMMEL_QUOTA_DIR CP_STATE_DIR T3CODE_HOME DRIFT_SUMMARY_KNOWN PULSE_PR_OWNERS
mkdir -p "$HOME" "$HANDOVER_DIR/me/himmel" "$HIMMEL_CONFIG_DIR" "$HIMMEL_JIRA_MIRROR" "$PULSE_STATE_DIR" "$T3_USERDATA" "$w/bin" "$w/ghroot"
dot=.
: > "$w/ghroot/${dot}env"; : > "$REMOTE_LOG"

for s in quiet alert; do printf '#!/usr/bin/env bash\nexit 0\n' > "$w/$s"; done
cat > "$w/git" <<'EOF'
#!/usr/bin/env bash
[ "$3" != rev-parse ] || echo aaa
exit 0
EOF
cat > "$w/drift" <<'EOF'
#!/usr/bin/env bash
echo 'DONE-WITH-OPEN-PR ACME-7 Done with open PR #7 | writer=jira | fix=x'
echo 'sdrift=1:abcd1234'
EOF
cat > "$w/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >> "$REMOTE_LOG"
pr() { printf '{"number":%s,"title":"fix: [ACME-%s] x","headRefName":"fix/acme-%s","headRefOid":"aaaaaaaaa","baseRefName":"main","reviewDecision":"","isCrossRepository":false,"author":{"login":"dev"}}' "$1" "$1" "$1"; }
case "$*" in
    "pr list --state open "*) printf '[%s,%s]\n' "$(pr 7)" "$(pr 8)" ;;
    "pr list --state merged "*) echo '[]' ;;
    *mutation*|*" -X"*|*" --method"*|*" --input"*) echo "WRITE gh $*" >> "$REMOTE_LOG"; exit 97 ;;
    "api graphql "*|"api -i graphql "*|"pr view "*) echo '{}' ;;
    "pr checks "*) echo '[]' ;;
    *" -f "*|*" -F "*|*" --field "*|*" --raw-field "*) echo "WRITE gh $*" >> "$REMOTE_LOG"; exit 97 ;;
    "api "*) echo '{}' ;;
    *) echo "WRITE gh $*" >> "$REMOTE_LOG"; exit 97 ;;
esac
EOF
chmod +x "$w/quiet" "$w/alert" "$w/git" "$w/drift" "$w/bin/gh"
name=statev2.sqlite
python3 -I - "$T3_USERDATA/$name" <<'PY' || fail "made-up T3 database"
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, title TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
con.execute("CREATE TABLE orchestration_v2_projection_messages (message_id TEXT, thread_id TEXT, role TEXT, created_at TEXT, payload_json TEXT)")
body = {"pullRequests": [{"repository": "Acme/App", "number": 8, "source": "agent"}]}
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-build','b',NULL,NULL,?)", (json.dumps(body),))
con.execute("INSERT INTO orchestration_v2_projection_messages VALUES ('m1','t-build','user','1',?)", (json.dumps({"text": "ROUTE: build"}),))
con.commit()
PY

PATH="$w/bin:$PATH" GH_REPO=acme/app GH_READ_ENV_ROOT="$w/ghroot" \
    PULSE_SYNC="$w/quiet" PULSE_OWED="$w/quiet" PULSE_SWEEP="$w/quiet" PULSE_USAGE="$w/quiet" PULSE_CHIEF_LOAD="$w/quiet" \
    PULSE_FOCUS="$w/quiet" PULSE_BOARD="$w/quiet" PULSE_BRANCHES="$w/quiet" PULSE_ALERT="$w/alert" PULSE_GIT="$w/git" PULSE_DRIFT="$w/drift" \
    bash "$PULSE" run > "$w/out" 2>&1

D="$PULSE_STATE_DIR/daily"
grep -q 'ACME-7' "$D/ticket_drift.txt" 2>/dev/null || { tail -n 20 "$w/out"; fail "the wrong ticket state is not named"; }
grep -q '^UNOWNED 7 ' "$D/pr_owners.txt" 2>/dev/null || { tail -n 20 "$w/out"; fail "the pull request without an owner is not named"; }
! grep -q ' 8 fix/acme-8' "$D/pr_owners.txt" || fail "a pull request with a builder is listed"
! grep -q '^WRITE' "$REMOTE_LOG" || fail "a write to GitHub was tried"
echo "EVIDENCE-CLAIM holds"
