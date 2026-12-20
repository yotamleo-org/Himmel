#!/usr/bin/env bash
# evidence: each config UI test is attested on its own, and a VM receipt re-signed for another ticket is refused
# verify: feature
# mutate: scripts/verify/t2.sh:332
set -u
# not-shown: the merge gates that will read these, the VM run itself, and the Playwright (https://playwright.dev/docs/intro) browser run that the committed report stands in for

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

fx="$(mktemp -d "${TMPDIR:?}/ev-13043.XXXXXX")" || fail "no fixture dir" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf -- "$fx"' EXIT
H=0123456789012345678901234567890123456789
att="$(GITHUB_WORKSPACE=/repo node scripts/evidence/e2e-attest.mjs scripts/evidence/fixtures/e2e-attest/report.json "$H" 42 1 2>/dev/null)" || fail "no per-test attestation"
jq -r '.tests[] | "\(.title): expected \(.expected_status), got \(.statuses|join(","))"' <<<"$att" || fail "unreadable attestation"
grep -qF '"statuses":["failed","passed"]' <<<"$att" || fail "a retried test lost its first failure"

mkdir -p "$fx/.config/himmel" || fail "cannot make the key dir"
printf '%064d\n' 7 >"$fx/.config/himmel/go-hmac.key" || fail "cannot write the test key"
export HOME="$fx"
. scripts/verify/t2.sh
declare -F t2_receipt_body >/dev/null || fail "no receipt writer"
row="$(printf 'vm-a\tvm\t{"harness":"scripts/vm/h.sh","argv":["scripts/vm/h.sh"],"asserts":["boots"]}\t^scripts/vm/')"
printf 'PASS boots\nRESULT: 0 failure(s)\n' >"$fx/out" || fail "cannot write the harness output"
t2_receipt_body "$H" "$H" TEST-1 vm-a "$row" "$H" 0 "$fx/out" >"$fx/good" || fail "no receipt"
t2_receipt_verify "$fx/good" "$H" "$H" TEST-1 vm-a "$row" "$H" "$H" || fail "the receipt's own ticket was refused"
echo "the receipt passes for its own ticket"
wrong="$(jq -cS '.key="TEST-2" | del(.mac)' "$fx/good")" || fail "cannot edit the receipt"
jq -c --arg m "$(t2_receipt_mac "$wrong")" '. + {mac:$m}' <<<"$wrong" >"$fx/wrong" || fail "cannot re-sign"
out="$(t2_receipt_verify "$fx/wrong" "$H" "$H" TEST-1 vm-a "$row" "$H" "$H")" && fail "a receipt re-signed for another ticket passed"
echo "$out"
[ "$out" = "receipt: FAIL key" ] || fail "refused for another reason: $out"
echo "EVIDENCE-CLAIM holds"
