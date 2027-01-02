#!/usr/bin/env bash
# evidence: Two timer passes press one tests PR and one docs PR with signed GOs. A trust-listed test stays out even with a trust-reviewed GO.
# not-shown: GitHub, Jira, T3, the merge script and the systemd timer; all are stand-ins, the merge script records its arguments and merges nothing (https://github.com/yotamleo-org/Himmel)
# verify: feature
# mutate: scripts/lib/go-gate.sh::MERGE_CLASSES+=" code"
set -u

ROOT="${EVIDENCE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "EVIDENCE-SETUP $1"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev12982.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf -- "$w"' EXIT
w="$(cd "$w" && pwd -P)" || setup "no scratch directory"

co="$w/checkout" home="$w/home" root="$w/handovers" st="$w/stub"
cp="$w/cp"
mkdir -p "$co/scripts/handover" "$co/scripts/t3" "$cp" "$home/.config/himmel" "$home/.t3/userdata" "$root/.locks/go" "$st/bin" || setup "fixture directories"
cp -R "$ROOT/scripts/lib" "$co/scripts/lib" || setup "copy lib"
cp -R "$ROOT/scripts/handover/chief-kit" "$co/scripts/handover/chief-kit" || setup "copy chief kit"
cp "$ROOT/scripts/handover/silent-go-merge.sh" "$co/scripts/handover/" || setup "copy the merge program"
cp "$ROOT/scripts/t3/thread-list.sh" "$co/scripts/t3/thread-list.sh" || setup "copy thread list"
export ST="$st"

cat > "$co/scripts/handover/merge-on-green.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$ST/presses"
EOF
cat > "$co/scripts/t3/t3-send.sh" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
EOF
cat > "$st/ready.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$st/t3-cli.sh" <<'EOF'
#!/usr/bin/env bash
echo "Unrecognized flag: --unsettled"
exit 1
EOF
cat > "$st/jira.sh" <<'EOF'
#!/usr/bin/env bash
case " $* " in *" --json "*) printf '{"key":"%s","fields":{"labels":[]}}\n' "$2"; exit 0 ;; esac
printf '%s\tOpen\tfixture\n' "$2"
EOF
cat > "$st/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 ${2:-}" in
    "repo view") echo "Owner/Repo main" ;;
    "pr list") cat "$ST/list" ;;
    "pr view") echo "ACME-$3 fixture" ;;
    "api repos/Owner/Repo/contents/scripts/ci/ci-trust-paths.txt?ref=main") printf '%s\n' '^scripts/x/test-y\.sh$' ;;
    "api repos/Owner/Repo/contents/.claude/settings.json?ref=main") echo "HTTP 404"; exit 1 ;;
    api\ repos/Owner/Repo/pulls/*/files) x=${2%/files}; cat "$ST/files.${x##*/}" ;;
    api\ repos/Owner/Repo/pulls/*) n=${2##*/}; printf '%040d|1\n' "$n" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$st/t3-cli.sh" "$st/jira.sh" "$st/bin/gh"

printf 'scripts/x/test-y.sh\n' > "$st/files.78"
printf 'scripts/a/test-a.sh\n' > "$st/files.77"
printf 'docs/guide.md\n' > "$st/files.79"
for n in 78 77 79; do printf '%s\t%040d\tb%s\tfalse\tCLEAN\n' "$n" "$n" "$n"; done > "$st/list"

git -C "$co" init -q || setup "git init"
git -C "$co" -c user.name=ev -c user.email= -c commit.gpgsign=false commit -q --allow-empty -m base || setup "base commit"
git clone -q --bare "$co" "$w/bare.git" || setup "bare clone"
git -C "$co" remote add origin https://github.com/owner/repo || setup "origin"
git -C "$co" config "url.$w/bare.git.insteadOf" https://github.com/owner/repo || setup "origin rewrite"

printf '%064d\n' 0 | tr 0 a > "$home/.config/himmel/go-hmac.key"
for n in 77 78 79; do
    head="$(printf '%040d' "$n")" trust=""
    [ "$n" != 78 ] || trust=judge-1
    mac="$(HOME="$home" bash -c '. "$1/go-gate.sh" && go_mac "$2" "$3" Owner/Repo "$4" yes' _ "$co/scripts/lib" "$n" "$head" "$trust")" || setup "sign GO $n"
    { printf 'pr=%s\nhead=%s\n' "$n" "$head"; [ -z "$trust" ] || printf 'trust-reviewed=%s\n' "$trust"; printf 'contract=yes\nmac=%s\n' "$mac"; } > "$root/.locks/go/$n.$head"
done

printf '# chief\n\n## Live state\n\n## Results\n- 01:00 LIVE\n' > "$w/chief.md"
printf '{"v":1,"chiefs":{"c1":{"nwo":"owner/repo","mode":"t3","threadId":"chief-1","doc":"%s","registered_epoch":1}}}\n' "$w/chief.md" > "$cp/chief-target.json"
python3 -I - "$home/.t3/userdata/statev2.sqlite" "$co" <<'PY' || setup "thread database"
import json, sqlite3, sys
db, repo = sys.argv[1:3]
con = sqlite3.connect(db)
con.execute("CREATE TABLE projection_projects (project_id, workspace_root, deleted_at)")
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id, title, created_at, updated_at, payload_json, project_id, deleted_at, archived_at)")
con.execute("CREATE TABLE orchestration_v2_projection_runs (thread_id, run_id, ordinal, status, payload_json)")
con.execute("CREATE TABLE orchestration_v2_projection_provider_threads (thread_id, provider_thread_id, payload_json)")
con.execute("CREATE TABLE orchestration_v2_projection_turn_items (thread_id, turn_item_id, run_id, type, status, payload_json)")
con.execute("INSERT INTO projection_projects VALUES ('p1', ?, NULL)", (repo,))
for tid, branch in (("chief-1", None), ("w77", "b77"), ("w78", "b78"), ("w79", "b79")):
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, ?, '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', ?, 'p1', NULL, NULL)",
                (tid, tid, json.dumps({"branch": branch, "pullRequests": []})))
con.commit()
PY

pass() {
    (cd "$co" && env HOME="$home" PATH="$st/bin:$PATH" HANDOVER_DIR="$root" USER_SLUG=ev HIMMEL_TEST_FIXTURE=1 JIRA_CMD="$st/jira.sh" \
        T3_SEND_BIN="$st/t3-cli.sh" T3_USERDATA="$home/.t3/userdata" CHIEF_SILENT_GO_READY_CHECK="$st/ready.sh" \
        CHIEF_WAIT_PAGE_CMD=true GH_READ_ENV_ROOT="$w/no-env" GH_READ_QUIET=1 CP_STATE_DIR="$cp" \
        bash scripts/handover/silent-go-merge.sh --go-scan --state "$cp/merge-runner.log")
}

pass
first="77 --jira-transition --go $root/.locks/go/77.$(printf '%040d' 77)"
[ "$(cat "$st/presses" 2>/dev/null)" = "$first" ] || fail "the first pass should press only the tests PR"
grep -v '^77' "$st/list" > "$w/list.rest"; mv "$w/list.rest" "$st/list"
pass
echo "presses:"
sed "s|$root|<handovers>|" "$st/presses" 2>/dev/null
[ "$(cat "$st/presses" 2>/dev/null)" = "$first
79 --jira-transition --go $root/.locks/go/79.$(printf '%040d' 79)" ] ||
    fail "the second pass should press only the docs PR"
echo "EVIDENCE-CLAIM holds"
exit 0
