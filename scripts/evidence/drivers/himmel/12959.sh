#!/usr/bin/env bash
# evidence: a wave of workers is briefed without any launch script: gen-briefs writes the brief and prints the manifest line, the brief passes the brief check, and the headed worker launcher and its launch confirm are gone from the tree.
# verify: fix
# mutate: scripts/handover/chief-kit/gen-briefs.py::print('%s %s %s' % (l['label'], l['nonce'], doc))
# not-shown: a live T3 server (the chief starts each worker thread there, https://github.com/pingdotgg/t3code); Jira, the model router and the worktree step are stubs here
set -u
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY HIMMEL_BUS_NAME HANDOVER_DIR USER_SLUG

broke() { echo "EVIDENCE-HARNESS error: $1"; exit 2; }

cd "${EVIDENCE_REPO:-.}" || broke "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-12959.XXXXXX")" || broke "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
w="$(cd "$w" && pwd -P)" || broke "scratch path"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/user" "$w/cfg" "$w/handovers" "$w/bucket" "$w/repo/.claude/worktrees" "$w/mirror" "$w/state" || broke "folders"
: > "$w/state/status-events.jsonl" || broke "status log"

cat > "$w/jira.js" <<'EOF' || broke "jira stub"
const a = process.argv.slice(2);
const after = (n) => a.slice(a.indexOf(n) + 2);
if (a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else if (a[1] === 'spec-check') for (const k of after('--mirror')) console.log('NO-SPEC ' + k);
else if (a[1] === 'bucket-check') for (const k of after('--mirror')) console.log('IN ' + k + ' current=v1.1.3 via=mirror');
else if (a[0] === 'live-test') process.stdout.write(require('fs').readFileSync(process.env.LT_FILE, 'utf8'));
EOF
printf '#!/bin/sh\nexit 0\n' > "$w/route.sh" || broke "route stub"
printf '#!/bin/sh\nexit 1\n' > "$w/forge-down.sh" || broke "forge stub"
cat > "$w/wt.sh" <<'EOF' || broke "worktree stub"
#!/bin/sh
mkdir -p "$PWD/.claude/worktrees/$(printf '%s' "$1" | tr / +)"
EOF
chmod +x "$w/route.sh" "$w/forge-down.sh" "$w/wt.sh" || broke "stub mode"

prefix=ACME
key="$prefix-9001"
cat > "$w/workers.json" <<EOF || broke "workers file"
[{"label":"N901","completes":"yes","keys":["$key"],"slug":"plain-fix","branch":"fix/acme-9001-plain-fix","title":"a plain fix","desc":"fix the plain thing","why":"it is broken","prior":"none found (searched plain thing)","writes":"scripts/x/","scope":"scripts/x/","scope_short":"scripts/x","commit":"fix(x): [$key] fix the plain thing"}]
EOF

export HOME="$w/user" HIMMEL_CONFIG_DIR="$w/cfg" HIMMEL_CORE_CHECK_BATCH="off"
export GEN_BRIEFS_JIRA_CLI="$w/jira.js" GEN_BRIEFS_MIRROR="$w/mirror" GEN_BRIEFS_ROUTE_CMD="$w/route.sh"
export GEN_BRIEFS_GH_CMD="$w/forge-down.sh"
export GEN_BRIEFS_WORKTREE_CMD="$w/wt.sh"
export GEN_BRIEFS_NO_WT_CHECK="1"
export TICKET_STATUS_STATE_DIR="$w/state" BRIEF_LINT_JIRA_CLI="$w/jira.js" BRIEF_LINT_MIRROR="$w/mirror"

export LT_FILE="$PWD/scripts/jira/src/fixtures/live-test-none.json"

bad=""
kit=scripts/handover/chief-kit
manifest="$w/bucket/fleet.json"
bash "$kit/fleet-manifest.sh" control init "$manifest" --target 4 >/dev/null 2>&1 || broke "manifest"

echo "1. brief one worker"
out=$(python3 "$kit/gen-briefs.py" "$w/workers.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 \
    --chief BZ --bucket "$w/bucket" --date 2026-10-08 \
    --repo "$w/repo" --handover-root "$w/handovers" --manifest "$manifest" 2>&1)
rc=$?
sed -E "s/-[0-9a-f]{8,}/-<token>/g" <<<"${out//"$w"/<scratch>}"
brief=$(find "$w/bucket" -name "$key-*.md" | head -1)
if [ "$rc" = 0 ] && [ -f "$brief" ]; then echo "   ok: brief written"; else bad="$bad no-brief"; fi
if grep -qF 'fleet-manifest.sh add' <<<"$out"; then echo "   ok: manifest line printed"; else bad="$bad no-add-line"; fi

if grep -qE '^N901 .*\.md$' <<<"$out"; then echo "   ok: worker and brief named"; else bad="$bad no-worker-line"; fi

echo "2. no launch script is written"
n=$(find "$w/bucket" -name 'launch-*.sh' | grep -c . || true)
if [ "$n" = 0 ]; then echo "   ok: none"; else echo "   no: $n written"; bad="$bad launch-script-written"; fi

echo "3. the brief check still runs on the brief"
if [ -f "$brief" ] && HANDOVER_DIR="$w/handovers" bash "$kit/brief-lint.sh" "$brief" >/dev/null 2>&1; then echo "   ok: passes"; else bad="$bad brief-check"; fi

echo "4. the headed launcher is gone"
for f in headed-arm-worker.sh launch-confirm.sh; do
    if [ -e "$kit/$f" ]; then echo "   no: $f is on the tree"; bad="$bad $f"; else echo "   ok: $f absent"; fi
done

echo "5. the model wording check on the real tree"
if bash scripts/models/check-wording-sites.sh 2>&1 | tail -3; [ "${PIPESTATUS[0]}" = 0 ]; then echo "   ok: passes"; else bad="$bad wording-check"; fi

if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
