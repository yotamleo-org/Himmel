#!/usr/bin/env bash
# evidence: tick.sh --pool-dispositions counts invalid or unknown pool-disposition annotations separately in # pool-invalid and board.mjs surfaces invalid_annotations and warning in pool JSON while keeping open, in_flight, dispositioned and undispositioned unchanged (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/handover/chief-kit/tick.sh::print("# pool-invalid %d" % len(invalid))
# tools: node, python3
# not-shown: live GitHub and Jira reads; the fixture uses a synthetic disposition snapshot and tick stub (https://nodejs.org)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/handover/chief-kit/tick.sh ] || fail "no tick.sh at this ref"
[ -f scripts/handover/chief-kit/board.mjs ] || fail "no board.mjs at this ref"
command -v node >/dev/null || fail "node is not installed"

w="$(mktemp -d "${TMPDIR:?}/ev-7934.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/bin" "$w/repo" "$w/tx"
printf '%s\n' '# chief' '' '## Live state' \
    'pool-disposition: ACME-4 question operator decision 268' \
    'pool-disposition: ACME-5 slice ACME-900' \
    'pool-disposition: ACME-999 question operator decision 268' \
    '' '## Results' > "$w/chief.md"
printf '%s\n' \
    '# disposition ACME-4 label operator-decision' \
    '# disposition ACME-5 classification BLOCKED: broad task' > "$w/pool.rows"

pd_out="$(bash scripts/handover/chief-kit/tick.sh --pool-dispositions --doc "$w/chief.md" < "$w/pool.rows" 2>/dev/null)" || fail "tick.sh --pool-dispositions failed"
printf '%s\n' "$pd_out"
printf '%s\n' "$pd_out" | grep -qxF '# pool-counts 2/0/2/0' || fail "expected # pool-counts 2/0/2/0"
printf '%s\n' "$pd_out" | grep -qxF '# pool-invalid 1' || fail "expected # pool-invalid 1"
printf '%s\n' "$pd_out" | grep -q '^# pool-unresolved invalid ACME-999 ' || fail "expected # pool-unresolved invalid ACME-999"

grep -v 'ACME-999' "$w/chief.md" > "$w/chief-clean.md"
pd_clean="$(bash scripts/handover/chief-kit/tick.sh --pool-dispositions --doc "$w/chief-clean.md" < "$w/pool.rows" 2>/dev/null)" || fail "clean tick.sh --pool-dispositions failed"
printf '%s\n' "$pd_clean" | grep -qxF '# pool-counts 2/0/2/0' || fail "clean expected # pool-counts 2/0/2/0"
if printf '%s\n' "$pd_clean" | grep -q '^# pool-invalid '; then fail "clean still had # pool-invalid"; fi

cat > "$w/bin/tick-stub" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' 'TICK 12:34 hb=skip workers= livestate=ok procs=0 ceiling=ok atq=0 suites=0alive/0dead prs= usage=5h8/wk42/codex=? fill=10 tails= inbox=none tick=UNKNOWN fleet=1/5 capacity=ok pool=2/0/2/0 pool-invalid=1'
printf '%s\n' 'board-fp=deadbeefdeadbeef'
EOF
cat > "$w/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '[]\n'
EOF
printf 'claude_sessions() { :; }\n' > "$w/bin/sessions.sh"
chmod +x "$w/bin/tick-stub" "$w/bin/gh"

PATH="$w/bin:$PATH" HOME="$w" TRACKER=none FORGE=none \
    BOARD_TICK="$w/bin/tick-stub" BOARD_SESSIONS="$w/bin/sessions.sh" \
    BOARD_TRANSCRIPTS="$w/tx" CR_LEDGER="$w/no-cr.jsonl" BOARD_MIRROR="$w/no-mirror" \
    BOARD_KNOWN_FINDINGS="$w/bin/no-kf" \
    node scripts/handover/chief-kit/board.mjs --doc "$w/chief.md" --repo "$w/repo" --json "$w/board.json" >/dev/null 2>&1 \
    || fail "board.mjs failed"

pool_json="$(node -p "JSON.stringify(JSON.parse(require('fs').readFileSync(process.argv[1],'utf8')).pool)" "$w/board.json")" || fail "cannot read pool JSON"
echo "board.pool=$pool_json"
node -e 'const p = JSON.parse(process.argv[1]); if (p.open !== 2 || p.in_flight !== 0 || p.dispositioned !== 2 || p.undispositioned !== 0 || p.invalid_annotations !== 1 || !String(p.warning || "").includes("1 invalid pool annotation")) process.exit(1);' "$pool_json" \
    || fail "board.pool mismatch: $pool_json"

echo "EVIDENCE-CLAIM holds"
