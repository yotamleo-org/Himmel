#!/usr/bin/env bash
# evidence: usage-compute.sh starts no more jq and node processes for 45 transcripts than for 5 (within 10), and the suite's 600-doc check passes on the real reader and fails when the reader is slowed or opens every doc twice (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/usage/window-pass.mjs::writeFileSync(a.files, planned);
# not-shown: the CI runner's own clock, the rest of test-usage.sh, the ci-minutes.sh batching, --store runs and live transcripts; every session and doc is a synthetic fixture (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}" || fail "no checkout"
d="$(mktemp -d "${TMPDIR:?}/ev-13185.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/home" "$d/bin"
: > "$d/ledger.jsonl"

for tool in jq node; do
    cat > "$d/bin/$tool" <<SH
#!/bin/sh
echo $tool >> "\$STARTS"
exec "$(command -v "$tool")" "\$@"
SH
    chmod +x "$d/bin/$tool"
done

starts() {
    local n="$1" i=0 p="$d/p$1"
    mkdir -p "$p/slug"
    while [ "$i" -lt "$n" ]; do
        printf '{"type":"custom-title","customTitle":"LKB-1-N%s-x"}\n{"type":"assistant","timestamp":"2026-01-01T00:00:02.000Z","requestId":"r%s","message":{"id":"m%s","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":1}}}\n' "$i" "$i" "$i" > "$p/slug/s$i.jsonl"
        i=$((i + 1))
    done
    : > "$d/starts.$n"
    HOME="$d/home" STARTS="$d/starts.$n" PATH="$d/bin:$PATH" bash scripts/usage/usage-compute.sh --projects "$p" --ledger "$d/ledger.jsonl" --print \
        > "$d/out.$n" 2> "$d/err.$n" || { tail -n 3 "$d/err.$n"; fail "usage-compute.sh did not finish on $n transcripts"; } # read-sink-ok: the stderr of the fixture run
    [ "$(jq -s 'map(select(.kind == "phase-cost")) | length' "$d/out.$n")" = "$n" ] || fail "the run on $n transcripts did not give $n phase-cost rows"
}

echo "1. jq and node starts of one usage-compute.sh run"
starts 5
starts 45
few="$(wc -l < "$d/starts.5" | tr -d ' ')"
many="$(wc -l < "$d/starts.45" | tr -d ' ')"
echo "   5 transcripts: $few starts, 45 transcripts: $many starts, per extra transcript: $(((many - few) / 40))"
[ $((many - few)) -le 10 ] || fail "each extra transcript starts $(((many - few) / 40)) more processes"

echo "2. the suite's own 600-doc check"
kit=scripts/handover/chief-kit
mkdir -p "$d/t/$kit"
cp -R scripts/usage scripts/lib scripts/lanes scripts/models "$d/t/scripts/" || fail "the scripts could not be copied"
cp $kit/*.py "$d/t/$kit/" || fail "the doc reader could not be copied"
cp scripts/handover/proof_staging.py scripts/handover/proof-validate.py scripts/handover/platform-dropped.re "$d/t/scripts/handover/" || fail "the moved helpers could not be copied"
reader() { awk -v extra="$1" '{ print } /^def writer_keys_of_doc\(doc\):$/ { print "    " extra }' $kit/gen-briefs.py; }
reader "__import__('time').sleep(0.03)" > "$d/slow.py"
reader "open(doc, encoding='utf-8').read()" > "$d/twice.py"
{
    awk '!head { print; if ($0 == "L") head = 1; next } /^BK="\$ROOT\/bk"/ { on = 1 } on && $0 == "" { exit } on { print }' scripts/usage/test-usage.sh
    for t in slow twice; do
        echo "echo '== $t'; cp '$d/$t.py' $kit/gen-briefs.py; : > \"\$BK_LOG\""
        awk '/^bkt0=/ { on = 1 } on && $0 == "" { exit } on { print }' scripts/usage/test-usage.sh
    done
} > "$d/t/scripts/usage/doc-check.sh"
(cd "$d/t" && HOME="$d/home" bash scripts/usage/doc-check.sh > "$d/check.log" 2>&1)
awk -v d="$d" 'BEGIN { t = "real" } /^== / { t = $2; next } { print > (d "/" t ".log") }' "$d/check.log"
for t in real slow twice; do
    echo "   $t reader: $(grep 'reading 600 worker docs' "$d/$t.log" || echo 'the check did not run')"
done
grep -q '^ok: 600 long-named legs' "$d/real.log" || fail "the 600 docs were not all classified"
grep -q '^ok: reading 600 worker docs adds under 15 seconds$' "$d/real.log" || fail "the check does not pass on the real reader"
grep -q '^FAIL: reading 600 worker docs' "$d/slow.log" || fail "the check passes on a slowed reader"
grep -q '^FAIL: reading 600 worker docs' "$d/twice.log" || fail "the check passes on a reader that opens every doc twice"
echo "EVIDENCE-CLAIM holds"
exit 0
