#!/usr/bin/env bash
# evidence: ready-check.sh hands jq only the CR-ledger rows that can match this PR, and its ledger checks still pass.
# not-shown: the live ledger, live GitHub reads, timing, and macOS
# not-shown: the byte-for-byte comparison of old and new output, which test-ready-check-ledger-differential.sh and the PR body carry
set -u

# shellcheck disable=SC2016
body='
KP=HIMMEL
set -uo pipefail
. "$(dirname "$0")/tests/testlib-ready-check.sh"

reset_stubs
STUB_BODY="## Ticket coverage\n- ask one: done\n"
i=0
while [ "$i" -lt 200 ]; do
    i=$((i + 1))
    printf "[\"avail\",\"--branch\",\"noise-%s\",\"--head\",\"%040d\",\"--model\",\"codex\",\"--status\",\"ok\"]\n" "$i" "$i"
done > "$tmp/noise.ops"
(cd "$REPO" && CR_LEDGER="$LEDGER" bash "$HERE/../../cr/ledger-append.sh" batch --ops-file "$tmp/noise.ops") > "$tmp/noise.log" 2>&1 || { tail -n 3 "$tmp/noise.log"; echo "EVIDENCE-CLAIM fails: the fixture ledger could not be written"; exit 1; }
echo "the fixture ledger holds $(wc -l < "$LEDGER") rows, 200 of them for other branches and heads" # read-sink-ok: the fixture ledger this driver wrote

mkdir -p "$tmp/shim"
: > "$tmp/seen"
printf "%s\n" "#!/usr/bin/env bash" \
    "for a in \"\$@\"; do case \"\$a\" in *cr-critic-scores.jsonl) grep -c noise- \"\$a\" >> \"$tmp/seen\"; exec $(command -v jq) \"\$@\" ;; esac; done" \
    "case \" \$* \" in *\" -R\"*) if [ -p /dev/stdin ]; then f=\$(mktemp \"$tmp/shim/in.XXXXXX\") || exit 1; cat > \"\$f\"; grep -c noise- \"\$f\" >> \"$tmp/seen\"; exec $(command -v jq) \"\$@\" < \"\$f\"; fi ;; esac" \
    "exec $(command -v jq) \"\$@\"" > "$tmp/shim/jq"  # prim-ok: the driver runs alone in the sandbox, its scratch dir goes with testlib trap
chmod +x "$tmp/shim/jq"
PATH="$tmp/shim:$PATH"

out=$(run 2>&1)
handed=$(awk "{ n += \$1 } END { print n + 0 }" "$tmp/seen")
reads=$(grep -c . "$tmp/seen")
printf "%s\n" "$out" | grep -E "^\[[A-Z]+\] (4|7)\. " | sed "s/$SHA/<head>/g"
echo "jq ledger reads: $reads; other-branch rows handed to jq across them: $handed"

bad=""
case "$out" in *"[PASS] 4."*) ;; *) bad="$bad check-4" ;; esac
case "$out" in *"[PASS] 7."*) ;; *) bad="$bad check-7" ;; esac
[ "$reads" -gt 0 ] || bad="$bad no-ledger-read-seen"
[ "$handed" -eq 0 ] || bad="$bad jq-parsed-$handed-unrelated-rows"
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
'

cd scripts/handover/chief-kit || exit 1
bash -c "$body" "$PWD/evidence-12593"
