#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # A && B || C pass/fail as in test-append-results.sh; backticks are literal bucket text
# test-handover-token-grammar.sh — every site that mints a token written into
# the handover bucket emits a token of the ONE grammar
# (docs/internals/handover-token-grammar.md), and the vault template's
# .gitleaks.toml passes a bucket file quoting it. Real secret shapes in a
# bucket file still fail. A new token shape fails here, not in the vault.
#   1. queue-lock.sh acquire (real hostname, plus stubbed odd hostnames)
#   2. gen-briefs.py worker nonces (derived letters and --letter)
#   3. gen-judge-brief.py judge nonces (qids the validator accepts)
#   4. git shas and sha256 digests (base/head shas, GO mac= lines)
#   5. RED rows: AWS key, GitHub PAT, generic api key, grammar-prefixed secrets
#   6. one grammar: the toml rule, vault-stall CLOSED_SHAPES and the doc agree
#   7. quoted test-fixture text (fixture stems, small counters) scans clean
# Needs gitleaks; CI shards put the pinned binary on PATH. Run:
#   bash scripts/handover/chief-kit/test-handover-token-grammar.sh
set -u
KP=HIMMEL
kp=himmel
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
CONFIG="$ROOT/templates/luna-second-brain/.gitleaks.toml"
DOC="$ROOT/docs/internals/handover-token-grammar.md"
STALL="$ROOT/scripts/luna/vault-stall-cadence.sh"
command -v gitleaks >/dev/null 2>&1 || { echo "SKIP: gitleaks not installed"; exit 0; }

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/token-grammar-test.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home"; mkdir -p "$HOME" "$WORK/handovers"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY

GRAMMAR="$(awk '/# handover-token grammar/ { getline; print; exit }' "$CONFIG" \
    | sed -e "s/^[[:space:]]*'''//" -e "s/''',[[:space:]]*\$//")"
[ -n "$GRAMMAR" ] && pass "the template carries the handover-token grammar rule" \
    || fail "no handover-token grammar rule in $CONFIG"

fullmatch() { python3 -I -c 'import re,sys; sys.exit(0 if re.fullmatch(sys.argv[1], sys.argv[2]) else 1)' "$GRAMMAR" "$1"; }

scan() { gitleaks dir "$1" --config "$CONFIG" --no-banner --redact --exit-code 42 >/dev/null 2>&1; }

allowed() {
    local f="$WORK/bucket.md"
    if [ -n "$GRAMMAR" ] && fullmatch "$2"; then pass "$1: $2 is in the grammar"
    else fail "$1: $2 is outside the grammar"; fi
    printf -- '- 17:35 LIVE — release-token: `%s`\nRETASK token is `%s`\ntoken=%s.\nnonce: %s\n' "$2" "$2" "$2" "$2" > "$f"
    scan "$f"; local rc=$?
    [ "$rc" -eq 0 ] && pass "$1: a bucket file quoting $2 scans clean" || fail "$1: gitleaks rc=$rc on a bucket file quoting $2"
}

caught() {
    printf '%s\n' "$2" > "$WORK/secret.md"
    scan "$WORK/secret.md"; local rc=$?
    [ "$rc" -eq 42 ] && pass "RED $1 is still caught" || fail "RED $1: gitleaks rc=$rc, expected 42"
}

BUCKET="$HERE/bucket-gitleaks.sh"
retask="R-$(printf 'retask value of this fixture' | git hash-object --stdin | cut -c1-32)"
[[ $retask =~ ^R-[0-9a-f]{32}$ ]] || { echo "SETUP ERROR: the made-up RETASK value has the wrong shape"; exit 1; }

mint_lock() {
    local h="$WORK/h$1"; mkdir -p "$h/u"; printf '# d\n' > "$h/u/doc.md"
    local out; out="$(HANDOVER_DIR="$h" XDG_RUNTIME_DIR="$WORK/run" PATH="$2" \
        bash "$ROOT/scripts/handover/queue-lock.sh" acquire "$h/u/doc.md" 2>/dev/null)"
    printf '%s\n' "$out" | sed -n 's/^release-token: `\(.*\)`$/\1/p'
}
mkdir -p "$WORK/run" && chmod 700 "$WORK/run"
tok="$(mint_lock real "$PATH")"
[ -n "$tok" ] && allowed "queue-lock (this host: $(hostname 2>/dev/null))" "$tok" || fail "queue-lock minted no token"
n=0
for host in fv-az123-456 DESKTOP-7F3K2LQ Ubuntu_VM.local runner--x; do
    n=$((n + 1)); mkdir -p "$WORK/bin$n"
    printf '#!/bin/sh\necho %s\n' "$host" > "$WORK/bin$n/hostname"; chmod +x "$WORK/bin$n/hostname"
    tok="$(mint_lock "$n" "$WORK/bin$n:$PATH")"
    [ -n "$tok" ] && allowed "queue-lock (hostname $host)" "$tok" || fail "queue-lock minted no token for hostname $host"
done

printf '#!/usr/bin/env bash\necho "created worktree $1"\n' > "$WORK/wt.sh"; chmod +x "$WORK/wt.sh"
mkdir -p "$WORK/stub-jira"
cat > "$WORK/stub-jira/index.js" <<'STUBEOF'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else if (a[0] === 'live-test') process.stdout.write(require('fs').readFileSync(process.env.LT_NONE, 'utf8'));
else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
STUBEOF
export GEN_BRIEFS_JIRA_CLI="$WORK/stub-jira/index.js" LT_NONE="$HERE/../../jira/src/fixtures/live-test-none.json"
printf '%s\n' '[{"label":"N901","keys":["@@KP@@-9001"],"slug":"plain-fix","branch":"fix/@@kp@@-9001-plain-fix","title":"a plain fix","desc":"fix the plain thing","why":"it is broken","prior":"@@KP@@-9000 (the earlier fix). Source: `git log -3 -- scripts/x`.","writes":"none named","scope":"`scripts/x/`","scope_short":"scripts/x","completes":"yes","commit":"fix(x): [@@KP@@-9001] fix the plain thing"}]' | sed "s/@@KP@@/$KP/g; s/@@kp@@/$kp/g" > "$WORK/workers.json"
n=0
for letter in "" ABC; do
    n=$((n + 1)); mkdir -p "$WORK/repo$n"
    out="$(GEN_BRIEFS_WORKTREE_CMD="$WORK/wt.sh" GEN_BRIEFS_NO_WT_CHECK=1 python3 "$HERE/gen-briefs.py" "$WORK/workers.json" \
        --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief \
        --bucket "$WORK/briefs$n" --date 2026-10-08 --repo "$WORK/repo$n" --handover-root "$WORK/handovers" \
        ${letter:+--letter "$letter"} 2>/dev/null)"
    tok="$(printf '%s\n' "$out" | awk '$1 == "N901" && $2 != "worktree:" { print $2 }')"
    [ -n "$tok" ] && allowed "gen-briefs (letter ${letter:-derived})" "$tok" || fail "gen-briefs minted no nonce (letter ${letter:-derived})"
    sed "s/$tok/$retask/g" "$WORK/briefs$n"/*-N901-*.md > "$WORK/gen-brief.md"
    if grep -F "your RETASK nonce is \`$retask\`" "$WORK/gen-brief.md" >/dev/null && bash "$BUCKET" --config "$CONFIG" "$WORK/gen-brief.md" >/dev/null 2>&1; then
        pass "a fresh gen-briefs brief with an R-32hex value scans clean (letter ${letter:-derived})"
    else
        fail "a fresh gen-briefs brief with an R-32hex value keeps the old wording or is refused by the scan (letter ${letter:-derived})"
    fi
done
sed "s/D-D1-TOKEN/$retask/g" "$HERE/fixtures/drift-brief-plain.golden" > "$WORK/drift-brief.md"
if grep -F "$retask" "$WORK/drift-brief.md" >/dev/null && bash "$BUCKET" --config "$CONFIG" "$WORK/drift-brief.md" >/dev/null 2>&1; then
    pass "the drift brief with an R-32hex value scans clean"
else
    fail "the drift brief with an R-32hex value is refused by the scan"
fi

mkdir -p "$WORK/stub-gh" "$WORK/gh-live"
cat > "$WORK/stub-gh/gh" <<'GHEOF'
#!/usr/bin/env bash
[ "$1 $2" = "pr view" ] && [ -f "$GH_STUB_DIR/$3" ] && { cat "$GH_STUB_DIR/$3"; exit 0; }
exit 1
GHEOF
chmod +x "$WORK/stub-gh/gh"
export GEN_JUDGE_BRIEF_GH="$WORK/stub-gh/gh" GH_STUB_DIR="$WORK/gh-live"
git init -q "$WORK/hrepo" && git -C "$WORK/hrepo" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m head \
    && HEAD40="$(git -C "$WORK/hrepo" rev-parse HEAD)" && cd "$WORK/hrepo" || { echo "FAIL: head fixture repo"; exit 1; }
printf '%s\n' "$HEAD40" > "$GH_STUB_DIR/2599"
n=0
for qid_letter in j2599a: ACME-4999: J12_tune: jX3206m: J12A: legN9b: j2599a:ABC; do
    n=$((n + 1)); qid="${qid_letter%%:*}"; letter="${qid_letter#*:}"
    printf '{"qid": "%s", "ticket": "ACME-3746", "pr": 2599, "head": "%s", "question": "Is it?", "reason": "a dispute", "prior": "ACME-3254. Source: qmd.", "tier": {"category": "design", "reason": "a design call"}}\n' "$qid" "$HEAD40" > "$WORK/spec$n.json"
    out="$(python3 "$HERE/gen-judge-brief.py" "$WORK/spec$n.json" --chief HIMMEL-nextleg-2026-10-13Z-roadmap-chief \
        --bucket "$WORK/judge$n" --date 2026-10-13 --handover-root "$WORK/handovers" --scratch-root "$WORK/verdicts" \
        ${letter:+--letter "$letter"} 2>/dev/null)"
    tok="$(printf '%s\n' "$out" | awk -v q="$qid" '$1 == q { print $2 }')"
    [ -n "$tok" ] && allowed "gen-judge-brief (qid $qid, letter ${letter:-derived})" "$tok" || fail "gen-judge-brief minted no nonce for qid $qid"
done

allowed "git commit sha" "$(git -C "$ROOT" rev-parse HEAD)"
allowed "sha256 digest (GO mac= line)" "$(printf 'go' | sha256sum | cut -d' ' -f1)"
allowed "legacy 6-hex RETASK nonce" "Y-N204-a68d71"
allowed "fresh-worker recovery nonce" "V-N236b-1d281f74"
allowed "release token from the yotamasus station" "yotamasus-pid11439"

aws="AKIA$(printf 'Z7Q2M5HX%.0s' 1 2)"
pat="ghp_$(printf '8fK2mQ9xLr4T%.0s' 1 2 3)"
gen="$(printf 'Zx8qL2vN7pR4tY6w%.0s' 1 2)"
short="$(printf 'qK7xL2m%.0s' 1 2)"
caught "AWS access key" "aws_access_key_id = $aws"
caught "GitHub PAT" "export GITHUB_TOKEN=$pat"
caught "generic api key" "api_key = \"$gen\""
caught "nonce-prefixed secret" "token=S-N2802-7023775e$gen"
caught "lock-token-prefixed secret" "token=cachyos-x8664-pid2124755$gen"
low_entropy_sha="D0DA1B9A3E6A26FE42830EE3AFF8033321830E3F"
printf 'secret = %s\n' "$low_entropy_sha" > "$WORK/low-entropy.md"
scan "$WORK/low-entropy.md"; rc=$?
[ "$rc" -eq 0 ] && pass "RED control: an upper-cased sha can scan clean, so the row below pins its value" \
    || fail "RED control: gitleaks rc=$rc on the low-entropy upper-cased sha, expected 0"
upper_hex="$(printf '3F9A7C2E5B8D1046%.0s' 1 2 3 | cut -c1-40)"
caught "upper-case 40-char token" "secret = $upper_hex"
caught "secret in the label slot" "token=S-$gen-abcd"
caught "short secret in the label slot" "token=Z-$short-1a2b3c4d"
caught "secret after a fixture segment" "key = \"wq-fixture-$gen\""
lowsec="$(printf 'q7zk2m%.0s' 1 2)"
caught "lowercase secret after a fixture segment" "secret = \"fixture-$lowsec\""
caught "split secret after a fixture segment" "secret = \"fixture-$lowsec-$(printf 'p4nr8v%.0s' 1 2)-$(printf 'w3jy9t%.0s' 1 2)\""
duffel="duffel_live_$(printf 'zx8ql2vn7pr4ty6w%.0s' 1 2 3 | cut -c1-41)"
caught "provider token shaped as a counter" "$duffel=0"
caught "high-entropy counter value" "secret_count=$gen"

counter="launch_markers=0"
stem="-fixture-epoch1"
printf '%s\n' "Prose said \"keys scrubbed, \`$counter\`\" in a session note." \
    "reset, the stem \`<key>$stem\` and epoch-1 spec" > "$WORK/fixture.md"
grep -qF -- "$counter" "$WORK/fixture.md" && grep -qF -- "<key>$stem" "$WORK/fixture.md" \
    || fail "section 7 fixture file was not written with both lines"
scan "$WORK/fixture.md"; rc=$?
[ "$rc" -eq 0 ] && pass "quoted test-fixture text scans clean" || fail "quoted test-fixture text: gitleaks rc=$rc, expected 0"

stem_md="-fixture-epoch1.md"
printf '%s\n' "spec file \`<key>$stem_md\` written for epoch 1" > "$WORK/fixture-md.md"
grep -qF -- "<key>$stem_md" "$WORK/fixture-md.md" || fail "section 7 .md fixture file was not written"
scan "$WORK/fixture-md.md"; rc=$?
[ "$rc" -eq 0 ] && pass "quoted .md fixture file name scans clean" || fail "quoted .md fixture file name: gitleaks rc=$rc, expected 0"
caught "secret after the .md fixture name" "key = \"$stem_md$gen\""

n=0
for t in "S-N2802-7023775e$gen" "ab-$gen-pid1" "$aws" "$pat" "S-$gen-abcd" "Z-$short-1a2b3c4d" "S-N2802_${gen}-abcd"; do
    n=$((n + 1))
    if [ -n "$GRAMMAR" ] && fullmatch "$t"; then fail "RED grammar admits secret-shaped token #$n"; else pass "RED grammar refuses a secret-shaped token"; fi
done
printf '{"qid": "%s", "ticket": "ACME-3746", "pr": 2599, "head": "%s", "question": "Is it?", "reason": "a dispute", "prior": "ACME-3254. Source: qmd.", "tier": {"category": "design", "reason": "a design call"}}\n' "$gen" "$HEAD40" > "$WORK/spec-secret.json"
err="$(python3 "$HERE/gen-judge-brief.py" "$WORK/spec-secret.json" --chief HIMMEL-nextleg-2026-10-13Z-roadmap-chief \
    --bucket "$WORK/judge-secret" --date 2026-10-13 --handover-root "$WORK/handovers" --scratch-root "$WORK/verdicts" 2>&1 >/dev/null)"
case "$err" in *"qid '$gen' must be"*) pass "RED gen-judge-brief refuses a high-entropy qid" ;;
    *) fail "RED gen-judge-brief did not refuse the high-entropy qid (stderr: ${err:-none})" ;; esac

shapes="$(sed -n "/^CLOSED_SHAPES=/,/'\$/p" "$STALL")"
case "$shapes" in *"	$GRAMMAR'"*) pass "vault-stall CLOSED_SHAPES carries the grammar verbatim" ;;
    *) fail "vault-stall CLOSED_SHAPES does not carry the grammar verbatim" ;; esac
[ -f "$DOC" ] && grep -qF -- "$GRAMMAR" "$DOC" && pass "the grammar doc states the rule verbatim" \
    || fail "$DOC does not state the rule verbatim"

if fullmatch "$retask"; then fail "the R-32hex value is in the grammar: the rows below prove nothing"; fi
bucket_rc() {
    printf '%s %s: `%s`\n' "$1" "$2" "$retask" > "$WORK/nonce.md"
    bash "$BUCKET" --config "$CONFIG" "$WORK/nonce.md" >/dev/null 2>&1; echo $?
}
for shape in 'Your RETASK|is' 'Last|' 'accepted by|chain,'; do
    pre="${shape%|*}"; post="${shape#*|}"
    for word in token nonce; do
        label="$pre $word${post:+ $post}"
        if [ "$post" = "chain," ]; then
            printf '%s %s %s `%s`\n' "$pre" "$word" "$post" "$retask" > "$WORK/nonce.md"
            bash "$BUCKET" --config "$CONFIG" "$WORK/nonce.md" >/dev/null 2>&1; rc=$?
        else
            rc="$(bucket_rc "$pre" "$word${post:+ $post}")"
        fi
        if [ "$word" = token ]; then
            [ "$rc" -eq 1 ] && pass "old wording refused: $label" || fail "old wording '$label': bucket-gitleaks rc=$rc, expected 1"
        else
            [ "$rc" -eq 0 ] && pass "new wording passes: $label" || fail "new wording '$label': bucket-gitleaks rc=$rc, expected 0"
        fi
    done
done
for t in worker-brief judge-brief rm-brief; do
    sed -E "s/<chief letter>-(N<n>|<qid>|RM-<R>)-<hex>/$retask/g; s/<token>/$retask/g" \
        "$ROOT/docs/handover/$t-template.md" > "$WORK/$t.md"
    if ! sed 's/^> //' "$WORK/$t.md" | tr '\n' ' ' | grep -F "Your RETASK nonce is \`$retask\`" >/dev/null; then
        fail "$t-template: no RETASK declaration with the fixture value"
        continue
    fi
    bash "$BUCKET" --config "$CONFIG" "$WORK/$t.md" >/dev/null 2>&1; rc=$?
    [ "$rc" -eq 0 ] && pass "$t-template filled with an R-32hex value scans clean" || fail "$t-template filled with an R-32hex value: bucket-gitleaks rc=$rc, expected 0"
    [ "$t" = worker-brief ] || continue
    sed 's/RETASK nonce/RETASK token/g' "$WORK/$t.md" > "$WORK/$t-old.md"
    bash "$BUCKET" --config "$CONFIG" "$WORK/$t-old.md" >/dev/null 2>&1; rc=$?
    [ "$rc" -eq 1 ] && pass "$t-template with the old wording is refused" || fail "$t-template with the old wording: bucket-gitleaks rc=$rc, expected 1"
done

if [ "$fails" -eq 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
