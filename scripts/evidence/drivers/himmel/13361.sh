#!/usr/bin/env bash
# evidence: A proof row that a ruling made pointless closes as OVERTAKEN: the ledger line and the ticket comment both hold the ruling text and who ruled. Without a ruling the close is refused and the row stays open (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/handover/chief-kit/owe.sh::--ruling) [ "$#" -ge 2 ] || usage; RULING="$2"
# not-shown: the real Jira command, which a local stand-in replaces here, and two closes of one row at once (https://man7.org)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
owe=scripts/handover/chief-kit/owe.sh
[ -f "$owe" ] || fail "no owed-ledger script at this ref"

. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT

cat > "$w/jira.sh" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    comment)
        if [ "$3" = --adf-file ]; then jq -r '.content[].content[].text' "$4" >> "$STUB_DIR/c.$2"
        else printf '%s\n' "$3" >> "$STUB_DIR/c.$2"; fi ;;
    comments) cat "$STUB_DIR/c.$2" 2>/dev/null || true ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$w/jira.sh" || fail "cannot write the Jira stand-in"
export STUB_DIR="$w" OWE_JIRA_CLI="$w/jira.sh"

bash "$owe" add --bucket "$w" --chief demo --kind proof --key ACME-1 --text "prove the route" --metadata '{}' >/dev/null ||
    fail "cannot file the proof row"

said="$(bash "$owe" close --bucket "$w" --chief demo --key ACME-1 --id o1 --proof-result OVERTAKEN 2>&1)"
bare=$?
closes="$(jq -rs '[.[] | select(.op == "close")] | length' "$w/owed.jsonl")" || fail "cannot read the ledger"
echo "close without a ruling: exit $bare, closed rows: $closes, said: $said"

bash "$owe" close --bucket "$w" --chief demo --key ACME-1 --id o1 --proof-result OVERTAKEN --ruling "the route was removed" >/dev/null
rc=$?
ledger="$(jq -rs '[.[] | select(.op == "close") | "\(.ref) \(.proof_result) ruled-by=\(.ruled_by): \(.ruling)"] | join(", ")' "$w/owed.jsonl")" ||
    fail "cannot read the ledger"
comment="$(cat "$w/c.ACME-1" 2>/dev/null)"
echo "close with a ruling: exit $rc"
echo "ledger: ${ledger:-none}"
echo "comment: ${comment:-none}"

[ "$rc" -eq 0 ] || fail "the close with a ruling was refused"
case "$bare|$closes|$said" in
    "2|0|"*"needs --ruling"*) ;;
    *) fail "a close without a ruling was not refused for lacking the ruling" ;;
esac
[ "$ledger" = "o1 OVERTAKEN ruled-by=demo: the route was removed" ] || fail "the ledger line lacks the ruling or who ruled"
case "$comment" in
    "PROOF o1 OVERTAKEN "????-??-??" ruled-by=demo: the route was removed") ;;
    *) fail "the ticket comment lacks the ruling or who ruled" ;;
esac
echo "EVIDENCE-CLAIM holds"
