#!/usr/bin/env bash
# evidence: claude-openrouter --print-env prints the launch settings with no key, and the proof verifiers accept only a complete host log paired with a clean teardown.
# verify: feature
# mutate: scripts/vm/microvm/poc.sh::else if ($0 !~ / ctl=[^ ]/ || $0 ~ / ctl=[^ ]+=(000)?$/) bad("row " $2 " has no control")
set -u
# not-shown: no real GCP call, VM or model call; the image build, the guest boot over hybrid vsock (https://man7.org/linux/man-pages/man7/vsock.7.html) and every live host phase are unproven here.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
export HIMMEL_TMP_ROOT="${HOME:?}/himmel_tmp"
mkdir -p "$HIMMEL_TMP_ROOT" || fail "no scratch root"
T=$(mktemp -d "$HIMMEL_TMP_ROOT/ev13039.XXXXXX") || fail "no scratch" # prim-ok: the driver runs alone and sources nothing
trap 'rm -rf "$T"' EXIT

echo "1. print-env with a fake balance endpoint ."
cat > "$T/curl" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
for last in "$@"; do :; done
case "$last" in */key) echo '{"data":{"limit":null,"limit_remaining":null}}' ;; *) echo '{"data":{"total_credits":20,"total_usage":1}}' ;; esac
STUB
chmod +x "$T/curl"
printf '{"providers":{"openrouter":{"region":"US","note":"fixture"}},"rules":[{"corpus":"*","provider":"openrouter","purpose":"*","verdict":"allow","why":"fixture"}],"default":"deny"}\n' > "$T/matrix.json"
out=$(env HOME="$T" PATH="$T:$PATH" OPENROUTER_API_KEY="ev-key" OPENROUTER_NO_SEED=1 CLAUDE_OPENROUTER_EGRESS_MATRIX="$T/matrix.json" \
    bash scripts/claude-openrouter --print-env 2> "$T/err") || fail "print-env exited non-zero: $(tail -n 1 "$T/err")"
grep -qx 'ANTHROPIC_API_KEY=' <<< "$out" || fail "print-env printed no empty ANTHROPIC_API_KEY line"
! grep -q 'ev-key' <<< "$out" || fail "print-env printed the key"
[ ! -e "$T/.claude-openrouter" ] || fail "print-env seeded a config dir"
grep -E '^ANTHROPIC_(BASE_URL|MODEL)=' <<< "$out" | sed 's/=/ is /; s/$/ ./'

echo "2. the verifiers and the host import, on fixtures and local repos ."
log=$(bash scripts/vm/microvm/test-poc-station.sh 2>&1) || { grep '^FAIL' <<< "$log" | head -n 5; fail "the station suite failed"; }
for line in "verify-log accepts a complete log" "verify-log rejects a PASS with an empty ctl" "verify-log rejects two non-overlapping CONC" \
    "verify-evidence rejects a failed teardown" "collect and import carry" "import refuses M4 probe 5" "one teardown of exactly"; do
    grep -q "^ok - $line" <<< "$log" || fail "the suite does not show: $line"
    echo "ok - $line ."
done

echo "EVIDENCE-CLAIM holds"
