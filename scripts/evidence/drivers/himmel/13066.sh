#!/usr/bin/env bash
# evidence: worker-pr-open.sh opens no PR for a core change with no signed spec, and still opens one when the spec is signed
# verify: fix
# mutate: scripts/lanes/worker-pr-open.sh::    core_spec_judge || exit 1
# not-shown: GitHub (a gh stub records the calls), the real jira CLI (a stub answers core-check and spec-check), macOS (https://git-scm.com/docs/git-ls-remote)
set -Euo pipefail
trap 'echo "fixture error at $LINENO"; exit 2' ERR
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CR_LEDGER HIMMEL_JIRA_MIRROR HIMMEL_HOLD_DOC HIMMEL_HOLD_KEY
repo=$PWD
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" JIRA_PROJECT_KEY="ACME" TICKET_STATUS_STATE_DIR="$w/state" GIT_CONFIG_NOSYSTEM="1"
anchor="$w/anchor"
mkdir -p "$HOME" "$anchor/scripts/jira/dist" "$anchor/scripts/cr" "$w/bin"
# shellcheck disable=SC2016
printf 'case "$1" in active|verify) exit 0 ;; esac\n' > "$anchor/scripts/cr/pr-check-prepublish.sh"
cat > "$anchor/scripts/jira/dist/index.js" <<'JS'
const [, verb] = process.argv.slice(2);
const at = (f) => process.argv[process.argv.indexOf(f) + 1];
const spec = process.env.SPEC_STATE;
if (verb === 'core-check') console.log(`CORE ${at('--key')} core/loop.sh`);
else { console.log(spec === 'OK' ? 'SPEC ok ACME-1 s.md O-1' : 'NO-SPEC ACME-1'); process.exit(spec === 'OK' ? 0 : 1); }
JS
cat > "$w/bin/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$ARGV_LOG"
case "$*" in
    "pr list"*) ;;
    "pr create"*) echo "https://github.com/owner/repo/pull/9" ;;
    *) exit 99 ;;
esac
GH
chmod +x "$w/bin/gh"
git init -q --bare "$w/origin"
git -C "$w/origin" symbolic-ref HEAD refs/heads/main
git init -q "$w/work"
cd "$w/work" || exit 2
git config user.name fixture
git config user.email fixture
git checkout -q -b main 2>/dev/null || true
git remote add origin "$w/origin"
mkdir -p scripts/ci core
printf '^core/\n' > scripts/ci/core-paths.txt
echo base > core/loop.sh
git add -A
git commit -qm base
git push -q origin main
git checkout -qb feat/acme-1-x
echo change >> core/loop.sh
git commit -qam change
git push -q -u origin feat/acme-1-x
printf '{"kind":"avail","head":"%s","status":"ok"}\n' "$(git rev-parse HEAD)" > .git/cr-critic-scores.jsonl
printf 'fix(x): [ACME-1] change the loop\n' > "$w/title"
printf '## User summary\nWorkers see the loop change.\n\n## Ticket coverage\n- the ask: done\n' > "$w/body"
export ARGV_LOG="$w/argv"
open() {
    : > "$ARGV_LOG"
    rc=0
    SPEC_STATE=$1 FORGE=github CR_APP=0 GH_CMD="$w/bin/gh" HIMMEL_REPO="$anchor" WORKER_SESSION_JIRA_STATUS=0 \
        bash "$repo/scripts/lanes/worker-pr-open.sh" "$w/title" "$w/body" > "$w/out" 2>&1 || rc=$?
}
fail() { tail -8 "$w/out"; echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
open NO-SPEC
if grep -q '^pr create' "$ARGV_LOG"; then fail "a PR was opened for a core change with no spec"; fi
[ "$rc" = 1 ] || fail "the open exited $rc"
grep -q 'ACME-1 core/loop.sh has no signed spec (NO-SPEC)' "$w/out" || fail "the refusal does not name the key"
echo "unsigned core change: refused, no PR"
open OK
if [ "$rc" != 0 ] || ! grep -q '^pr create' "$ARGV_LOG"; then fail "a signed core change did not open"; fi
echo "signed core change: PR opened"
echo "EVIDENCE-CLAIM holds"
