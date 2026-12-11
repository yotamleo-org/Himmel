#!/usr/bin/env bash
# evidence: go.sh answers an open predecessor of a PR-title ticket with exit 12, a refusal row and no GO file.
# not-shown: the live Jira and GitHub reads, for which fixed stubs stand in
# not-shown: the typed override, the auto-go and batch callers, and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "$PWD/ev-go.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/tree/marketplace/plugins" || fail "cannot make the fixture tree"
cp -R scripts "$w/tree/scripts" || fail "cannot copy the scripts tree"
cp -R marketplace/plugins/himmel-ops "$w/tree/marketplace/plugins/himmel-ops" || fail "cannot copy the ticket policy plugin"
git init -q "$w/tree" || fail "cannot make the fixture checkout"
git -C "$w/tree" remote add origin https://example.invalid/o/r.git || fail "cannot add the fixture remote"

cat > "$w/run.sh" <<'RUN'
set -uo pipefail
KP=ACME
. "$1/scripts/handover/chief-kit/testlib-go.sh"
cat > "$GO_TMP/bin/jira-pred" <<'JIRA'
#!/usr/bin/env bash
case "$1 $2" in
    "links ACME-1") printf '1\tBlocks\tinward=ACME-5\toutward=ACME-1\tACME-5 blocks ACME-1\n' ;;
    "links "*) exit 0 ;;
    "get ACME-5") printf 'ACME-5\tTask\tIn Progress\tthe blocker\n' ;;
    *) exit 1 ;;
esac
JIRA
chmod +x "$GO_TMP/bin/jira-pred"
R="$GO_TMP/ev-root"
mkdir -p "$R"
echo 'PR 77 title: fix(x): [ACME-1] t (#1)'
echo 'jira stub: ACME-5 blocks ACME-1, and ACME-5 is In Progress'
echo '$ go.sh --no-deliver --contract yes 77 <head>'
rc=0
out="$(CHAIN_PLAN_JIRA_CMD="$GO_TMP/bin/jira-pred" HANDOVER_DIR="$R" bash "$SCRIPT" --no-deliver --contract yes 77 "$SHA" 2>&1)" || rc=$?
printf '%s\n' "$out" | grep -E '^REFUSE' || echo '(go.sh printed no refusal line)'
go="$(find "$R/.locks/go" -type f -name '77.*' 2>/dev/null | wc -l | tr -d ' ')"
rows="$(find "$R" -type f -name 'go-refused-77-*.json' 2>/dev/null | wc -l | tr -d ' ')"
echo "exit $rc, GO files $go, refusal rows $rows"
bad=""
[ "$rc" = 12 ] || bad="$bad exit=$rc"
[ "$go" = 0 ] || bad="$bad go-file-written"
[ "$rows" = 1 ] || bad="$bad refusal-rows=$rows"
case "$out" in *"REFUSE-PAIR ACME-1 ACME-5 open"*) ;; *) bad="$bad no-refused-pair" ;; esac
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
RUN

HIMMEL_TMP_ROOT="$w/tmp" bash "$w/run.sh" "$w/tree"
