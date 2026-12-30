#!/usr/bin/env bash
# evidence: the weekly guard false-positive eval files a ticket for a flagged guard that the real ticket body rules accept, and passes a reason that names the guard for the duplicate search.
# verify: fix
# not-shown: The real Jira and its duplicate search (https://developer.atlassian.com/cloud/jira/platform/rest/v3/intro/); a stand-in runs the body rules of the ticket command on the job's text and asks for the reason.
# mutate: scripts/eval/guard-fp-eval.mjs::'Metric: guard_denials_24h',
set -u

cd "${EVIDENCE_REPO:-.}" || exit 1
d="$(mktemp -d "${TMPDIR:?}/ev-13436.XXXXXX")" || exit 1 # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/home"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

node scripts/eval/fixtures/guard-fp-eval/make-fixture.mjs "$d/dirty" >/dev/null || fail "no fixture"
cat > "$d/policy.mjs" <<'EOS'
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
const { validateTicketBody } = await import(pathToFileURL(resolve('marketplace/plugins/himmel-ops/scripts/ticket-policy.mjs')).href);
const r = validateTicketBody({ format: 'markdown', body: readFileSync(process.argv[2], 'utf8') }, { issueType: 'Task', labels: ['guard-fp-tuning', 'standalone'] });
if (!r.valid) process.exit(1);
EOS
cat > "$d/jira" <<'EOS'
#!/usr/bin/env bash
[ "$1" = create ] || exit 0
body="" reason="" prev=""
for a in "$@"; do
    [ "$prev" != --desc-file ] || body="$a"
    [ "$prev" != --new-reason ] || reason="$a"
    prev="$a"
done
node "$POLICY" "$body" || { echo "jira: refused: the ticket body rules" >&2; exit 1; }
case "$reason" in *noisy-guard*) ;; *) echo "jira: refused: the duplicate search got no reason" >&2; exit 1 ;; esac
echo TST-1
EOS
chmod +x "$d/jira"

export JIRA_PROJECT_KEY="TST"
out="$(HOME="$d/home" GUARD_FP_JIRA="$d/jira" POLICY="$d/policy.mjs" GUARD_FP_EPIC='' \
    node scripts/eval/guard-fp-eval.mjs --now 2026-12-08T12:00:00Z --claude-dir "$d/dirty/claude" --log "$d/dirty/hook-runs.jsonl" 2>&1)"; rc=$?
printf '%s\n' "$out" | grep -oE '^ +(filed TST-1|FAIL create)'
echo "eval rc $rc"
[ "$rc" = 0 ] || fail "the ticket was refused"
case "$out" in *"filed TST-1"*) ;; *) fail "no ticket was filed" ;; esac
echo "EVIDENCE-CLAIM holds"
