#!/usr/bin/env bash
# evidence: a judge GO at the head carries an older suggestion deferral to it, and an Important finding recorded again as a suggestion stays refused.
# verify: fix
# mutate: scripts/handover/chief-kit/ready-check.sh::and never_above($f)
# not-shown: the whole ready check against a real pull request; only its ledger step runs here. See https://github.com/yotamleo-org/Himmel
set -uo pipefail

repo="${EVIDENCE_REPO:-$PWD}"
script="$repo/scripts/handover/chief-kit/ready-check.sh"

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

[ -f "$script" ] || fail "no ready-check.sh at this ref"
tmp="$(mktemp -d "${TMPDIR:?}/ev9545.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

sed -n '/^ledger_grep()/,/^}/p; /^ledger_grep_closure()/,/^}/p; /^cov_ledger_keys()/,/^}/p' "$script" > "$tmp/fns.sh"
# shellcheck source=/dev/null
. "$tmp/fns.sh" || fail "the ledger step cannot be loaded"
export PR=77
head=cafebabecafebabecafebabecafebabecafebabe
old=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
br=feat/x

finding() {
    printf '{"kind":"finding","branch":"%s","head":"%s","finding_id":"codex-1","severity":"%s","verdict":"deferred","deferred_to":"ACME-50","fu_class":"polish"}\n' "$br" "$old" "$1"
}
go_row() { printf '{"kind":"judge-go","branch":"%s","head":"%s","status":"ok","source":"judge:j1/x"}\n' "$br" "$head"; }
keys() { cov_ledger_keys "$tmp/ledger.jsonl" "$head" "$br" | cut -f1; }

{ finding sug; go_row; } > "$tmp/ledger.jsonl"
got="$(keys)" || fail "the ledger step failed"
echo "suggestion with a judge GO: '$got'"
[ "$got" = ACME-50 ] || fail "the judge GO does not carry the suggestion deferral"

{ finding sug; } > "$tmp/ledger.jsonl"
got="$(keys)" || fail "the ledger step failed"
echo "suggestion without a judge GO: '$got'"
[ -z "$got" ] || fail "the deferral is carried without any judge GO"

{ finding sug; finding imp; finding sug; go_row; } > "$tmp/ledger.jsonl"
got="$(keys)" || fail "the ledger step failed"
echo "Important recorded again as a suggestion: '$got'"
[ -z "$got" ] || fail "an Important finding is carried by the judge GO alone"
echo "EVIDENCE-CLAIM holds"
