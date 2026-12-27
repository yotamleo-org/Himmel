#!/usr/bin/env bash
# evidence: when the intake batch append fails after a ticket is filed, the failure router says so, exits non-zero, and the next run writes the line once without filing again.
# verify: fix
# mutate: scripts/eval/worker-digest/failure_router.py::return 1 if unqueued else 0
# not-shown: the real Jira CLI, a full disk and a torn partial line in the batch file; the append is made to fail by a fake CLI that turns the batch path into a directory (https://peps.python.org/pep-3151/)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
router="$PWD/scripts/eval/worker-digest/failure_router.py"
work="$(mktemp -d "${TMPDIR:?}/ev10108.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT

cat >"$work/jira" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
case "$1" in
  list) exit 0 ;;
  create) echo create >>"$d/creates"
          [ -f "$d/break" ] && { rm -f "$d/batch.tsv" && mkdir "$d/batch.tsv"; }
          echo "Created ACME-1" ;;
  *) exit 9 ;;
esac
EOF
chmod +x "$work/jira"
for n in N1 N2 N3; do
    printf '{"v":1,"ts":"2026-10-06T10:00:00Z","host":"h","source":"scripts/eval/worker-digest/worker_ledger.py","kind":"leg-failure","session":"4670c1a5-0000-4000-8000-00000000000%s","leg":"%s","console":"c","ticket":"ACME-4670","pr":1990,"agent":{"id":"main","role":"leg","kind":"c","model":"claude-opus-5-5"},"class":"denied/guard-demo","failure":"denied","count":2,"identical_retry":1,"stopped":true,"recovered":false,"first_ts":1,"last_ts":2,"tool_call_ids":["c"]}\n' "${n#N}" "$n"
done >"$work/ledger.jsonl"

read -r JIRA_PROJECT_KEY <<<ACME
export JIRA_PROJECT_KEY
export HIMMEL_FAILURE_ROUTES_GO="$work/go"
touch "$work/go"

route() {
    python3 "$router" route --ledger "$work/ledger.jsonl" --state "$work/state.json" \
        --log "$work/log.jsonl" --inbox "$work/inbox.md" --now 2026-10-07T12:00:00Z --jira-bin "$work/jira" \
        --notify-cmd true --intake-batch "$work/batch.tsv" 2>&1
}

touch "$work/break"
out="$(route)"; rc=$?
rm -f "$work/break"
said=no; grep -q '^failure-router: denied/guard-demo ACME-1 .*intake batch' <<<"$out" && said=yes
echo "failed append: run exit is non-zero: $([ "$rc" -ne 0 ] && echo yes || echo no); ticket and failed write named: $said"
rmdir "$work/batch.tsv" 2>/dev/null
route >/dev/null || { echo "EVIDENCE-CLAIM fails: first retry failed"; exit 1; }
printf 'ACME-1\tdenied/guard-demo\t2026-10-06\n' >"$work/expected"
cmp -s "$work/expected" "$work/batch.tsv" || { echo "EVIDENCE-CLAIM fails: first retry did not deliver the exact row"; exit 1; }
route >/dev/null || { echo "EVIDENCE-CLAIM fails: second retry failed"; exit 1; }
queued="$(grep -c '^ACME-1' "$work/batch.tsv" 2>/dev/null)"
created="$(grep -c create "$work/creates" 2>/dev/null)"
echo "after two later runs: batch lines for the ticket: ${queued:-0}; tickets created: ${created:-0}"

if [ "$rc" -ne 0 ] && [ "$said" = yes ] && [ "${queued:-0}" = 1 ] && [ "${created:-0}" = 1 ]; then
    echo "EVIDENCE-CLAIM holds"
else
    echo "EVIDENCE-CLAIM fails: the filed ticket did not reach the intake batch exactly once with the failure said"
    exit 1
fi
