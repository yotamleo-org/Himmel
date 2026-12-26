#!/usr/bin/env bash
# evidence: A worker launcher is written into the bucket's launch folder, so a new wave puts no launcher at the top level of the handover bucket.
# verify: fix
# mutate: scripts/handover/chief-kit/gen-briefs.py::launcher = launchers[l['label']]
# not-shown: the tick's and the woken-proof launcher's reads, a fleet manifest with its sidecar, and a real launch; the repository that holds them is https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
d="$(mktemp -d "${TMPDIR:?}/11583.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
export HOME="$d/home" HANDOVER_DIR="$d/handovers"
export HIMMEL_SECRETS_KEYRING=off
mkdir -p "$HOME" "$d/bucket" "$d/repo" "$d/mirror" "$d/state" "$d/handovers"
: > "$d/state/status-events.jsonl"
cat > "$d/jira.js" <<'EOF'
const a = process.argv.slice(2);
if (a[0] === 'live-test') process.stdout.write(require('fs').readFileSync(process.env.LT_NONE, 'utf8'));
else if (a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else if (a[1] === 'spec-check') for (const k of a.slice(a.indexOf('--mirror') + 2)) console.log('SPEC ok ' + k + ' signed');
else if (a[1] === 'bucket-check') for (const k of a.slice(a.indexOf('--mirror') + 2)) console.log('IN ' + k + ' current=v1.0.0 via=mirror');
EOF
printf '#!/usr/bin/env bash\nexit 1\n' > "$d/gh.sh"
export GEN_BRIEFS_JIRA_CLI="$d/jira.js" BRIEF_LINT_JIRA_CLI="$d/jira.js" GEN_BRIEFS_MIRROR="$d/mirror" BRIEF_LINT_MIRROR="$d/mirror" \
    GEN_BRIEFS_GH_CMD="$d/gh.sh" GEN_BRIEFS_NO_WT_CHECK=1 TICKET_STATUS_STATE_DIR="$d/state" HIMMEL_CORE_CHECK_BATCH=off
export LT_NONE="$PWD/scripts/jira/src/fixtures/live-test-none.json"
cat > "$d/workers.json" <<'EOF'
[{"label":"N901","completes":"yes","keys":["DEMO-1"],"slug":"plain-fix","branch":"fix/demo-1-plain-fix","title":"a plain fix","desc":"fix the plain thing","why":"it is broken","prior":"none found (qmd demo plain fix)","writes":"scripts/x/","scope":"`scripts/x/`","scope_short":"scripts/x","commit":"fix(x): [DEMO-1] fix the plain thing"}]
EOF

out="$(python3 scripts/handover/chief-kit/gen-briefs.py "$d/workers.json" --base 0123456789abcdef --chief demo-chief --bucket "$d/bucket" \
    --date 2026-01-01 --repo "$d/repo" --handover-root "$d/handovers" --work-dir "$d/work" --deadline 1791475000 --no-worktree 2>&1)" \
    || { grep -oE '^[A-Za-z]+Error' <<< "$out" | sed 's/.*/gen-briefs raised & here/'; fail "gen-briefs did not write the wave"; }
top="$(find "$d/bucket" -mindepth 1 -maxdepth 1 -name 'launch-*.sh')" || fail "the bucket could not be listed"
n="$(printf '%s' "$top" | grep -c .)" || [ "$?" = 1 ] || fail "the launchers could not be counted"
echo "launchers at the top level of the made-up bucket after one wave: $((n))"
[ "$((n))" -eq 0 ] || fail "a launcher lies at the top level"
[ -x "$d/bucket/launch/launch-N901.sh" ] || fail "no launcher in the launch folder"
echo "EVIDENCE-CLAIM holds"
