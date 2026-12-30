#!/usr/bin/env bash
# shellcheck disable=SC2015
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_REAL="$(cd "$HERE/../../.." && pwd)"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/chief-digest.XXXXXX")" || { echo "test-chief-digest: mktemp -d failed" >&2; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"; mkdir -p "$HOME"
export HIMMELCTL_CACHE_DIR="$tmp/himmelctl-cache"
export HANDOVER_REGISTRY="$tmp/no-registry-for-this-suite.json"
export BRIDGE_ROOT="$tmp/bridge"
export UNGUARDED_LAUNCH_OK=1
printf '#!/usr/bin/env bash\necho "bank-preflight: worker=unknown five_hour=9.0 seven_day=91.0 extra_usage=n/a"\necho PROCEED\n' > "$tmp/facts-bank.sh"
{
    printf '#!/usr/bin/env bash\n'
    i=1
    while [ "$i" -le 60 ]; do
        printf 'echo "#%s [DEMO-%s] a deliberately long stub pull request title that pads this line out to well past a hundred bytes (feat/branch-%s)"\n' "$i" "$i" "$i"
        i=$((i + 1))
    done
} > "$tmp/facts-prs.sh"
export HANDOFF_FACTS_BANK="$tmp/facts-bank.sh" HANDOFF_FACTS_PRS="$tmp/facts-prs.sh"
printf '[]\n' > "$tmp/orphan-prs-none.json"
export CHIEF_ORPHAN_SCAN="$tmp/no-orphan-scan" ORPHAN_PR_CHECK_PRS="$tmp/orphan-prs-none.json"

fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

BOUND=8000

fixture_repo="$tmp/repo"
mkdir -p "$fixture_repo/scripts" "$fixture_repo/docs"
git init -q "$fixture_repo"
for _e in "$REPO_REAL"/scripts/* "$REPO_REAL"/docs/*; do
    case "$_e" in
        "$REPO_REAL/scripts/handover"|"$REPO_REAL/scripts/lib") cp -R "$_e" "$fixture_repo/scripts/" ;;
        "$REPO_REAL/docs/handover") cp -R "$_e" "$fixture_repo/docs/" ;;
        "$REPO_REAL"/scripts/*) ln -s "$_e" "$fixture_repo/scripts/${_e##*/}" ;;
        *) ln -s "$_e" "$fixture_repo/docs/${_e##*/}" ;;
    esac
done
C="$fixture_repo/scripts/handover/chief/chief.sh"
root="$tmp/handovers"
export HIMMEL_RELEASE_STATE_DIR="$tmp/releases"
mkdir -p "$root" "$HIMMEL_RELEASE_STATE_DIR"
today="$(date +%F)"
datepin="$tmp/datepin"; mkdir -p "$datepin"
printf '#!/bin/sh\nif [ "$*" = "+%%F" ]; then echo %s; else exec %s "$@"; fi\n' "$today" "$(command -v date)" > "$datepin/date"; chmod +x "$datepin/date"
PATH="$datepin:$PATH"; export PATH
chief() { ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/work" bash "$C" "$@" ); }

chief new --bucket dgsrc >/dev/null 2>&1
docA="$root/tester/dgsrc/DEMO-nextleg-${today}A-chief.md"
printf '%s\n' '# worker' '## Results' '- 10:00 READY 5 aaaa GREEN' '- 10:05 WRAPPED — done' > "$root/tester/dgsrc/DEMO-1-N9-wrapped.md"
printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — working' > "$root/tester/dgsrc/DEMO-0-N1-live.md"
printf '{"schema":1,"workers":[{"label":"N9","doc":"%s"},{"label":"N1","doc":"%s"}]}\n' "$root/tester/dgsrc/DEMO-1-N9-wrapped.md" "$root/tester/dgsrc/DEMO-0-N1-live.md" > "${docA%.md}.fleet.json"
bash "$fixture_repo/scripts/handover/chief-kit/owe.sh" add --bucket "$root/tester/dgsrc" --chief ZZ --kind proof --text 'run the live succession proof' >/dev/null
mkdir -p "$root/tester/dgsrc/specs/designs"
printf 'design\n' > "$root/tester/dgsrc/specs/designs/DEMO-951-digest-design.md"
longname="$(printf 'z%.0s' $(seq 1 400))"
printf '[{"name":"alpha-chain"},{"name":"%s"}]\n' "$longname" > "$root/tester/dgsrc/focus-chains.json"
LIVE='workers: `N1:AP-N1-aaaa1111:lock-one:111`' awk '
    /^workers:/ && !d { print ENVIRON["LIVE"]; d = 1; next }
    { print }' "$docA" > "$docA.new" && mv "$docA.new" "$docA"
docB="$root/tester/dgdst/DEMO-nextleg-${today}B-chief.md"
handoff="${docA%.md}-HANDOFF.md"
digest="${docA%.md}-DIGEST.md"
rc=0
out="$(chief next --bucket dgdst --doc "$docA" 2>&1)" || rc=$?
check "0 next succeeds on the fixture" "$rc" "0"
marker_txt="$(cat "$(printf '%s\n' "$out" | sed -n 's/^relay-on-live: //p' | head -n 1)" 2>/dev/null)"

named="$(sed -n 's/^> predecessor.s learnings in \*\*\([^*]*\)\*\*.*$/\1/p' "$docB" | head -n 1)"
named_path="$root/tester/dgsrc/${named##*/}"
check "1 the preface names a file that exists" "$([ -f "$named_path" ] && echo yes)" "yes"
named_bytes="$(wc -c < "$named_path" 2>/dev/null | tr -d ' ')"
check "1 the fixture HANDOFF is itself over the bound (the old injection)" "$([ "$(wc -c < "$handoff" | tr -d ' ')" -gt "$BOUND" ] && echo yes)" "yes"
check "1 the preface names the DIGEST, not the HANDOFF" "${named##*-}" "DIGEST.md"
check "1 the file the successor reads first is under $BOUND bytes" "$([ "${named_bytes:-999999}" -le "$BOUND" ] && echo yes)" "yes"
check "1 next prints the digest path" "$(printf '%s\n' "$out" | grep -c '^digest: ')" "1"
check "1 the HANDOFF skeleton is still written" "$([ -s "$handoff" ] && echo yes)" "yes"
check "1 the open-PR list is capped with a +N more pointer" "$(grep -c '^… +[0-9]* more' "$digest" 2>/dev/null)" "$(grep -c '^… +[0-9]* more — ' "$digest" 2>/dev/null)"
check "1 a +N more pointer exists in the digest" "$([ "$(grep -c '^… +[0-9]* more — ' "$digest" 2>/dev/null)" -ge 1 ] && echo yes)" "yes"
chief new --bucket dgsrc2 >/dev/null 2>&1
docA2="$root/tester/dgsrc2/DEMO-nextleg-${today}A-chief.md"
DIGEST_BUDGET_BYTES=1500 chief next --bucket dgdst3 --doc "$docA2" >/dev/null 2>&1
check "1 over a tight budget every list falls back to a pointer" "$(grep -c 'over the digest budget' "${docA2%.md}-DIGEST.md" 2>/dev/null | awk '{ print ($1 >= 3) ? "yes" : "no" }')" "yes"
check "1 over a tight budget the queue line points at the queue, not last GO" "$(grep -c 'Held queue:\*\* over the digest budget — read .queue:. in the Live' "${docA2%.md}-DIGEST.md" 2>/dev/null)" "1"
check "1 forced overflow points only at the live viewer" \
    "$(awk '/successor-owed.py/ { route++ } /## Owed/ { raw++ } END { print (route == 1 && !raw ? "yes" : "no") }' "${docA2%.md}-DIGEST.md")" "yes"

tpl="$REPO_REAL/docs/handover/chief-handoff-template.md"
labels="$(awk '/^<!-- digest-template:/ { exit } /^\*\*[^*]+:\*\*/ { s = $0; sub(/^\*\*/, "", s); sub(/:\*\*.*/, "", s); print s }' "$tpl")"
missing=""
while IFS= read -r l; do
    [ -n "$l" ] || continue
    case "$l" in Operator) continue ;; esac
    base="${l%% (*}"
    base="${base%% at write}"
    grep -qF -- "**$base" "$digest" 2>/dev/null || missing="$missing [$l]"
done <<EOF
$labels
EOF
check "2 every mechanical HANDOFF field is in the digest; missing:${missing:- none}" "${missing:- none}" " none"
check "2 the template lists fields to check" "$([ -n "$labels" ] && echo yes)" "yes"
check "2 the digest names the successor doc to start from" "$([ "$(grep -cF -- "$(basename "$docB")" "$digest")" -ge 1 ] && echo yes)" "yes"
check "2 the digest carries the head line" "$(grep -c '^\*\*Head:\*\* .' "$digest")" "1"
check "2 the digest has no unrendered slot" "$(grep -c '{{[A-Z_]*}}' "$digest")" "0"
check "2 the successor doc keeps the live worker nonce" "$(grep -c 'AP-N1-aaaa1111' "$docB")" "1"
check "2 the digest carries no worker nonce" "$(grep -c 'AP-N[0-9]*-' "$digest")" "0"
chief new --bucket dgsrc6 >/dev/null 2>&1
docA6="$root/tester/dgsrc6/DEMO-nextleg-${today}A-chief.md"
printf '[{"name":"%s"}]\n' "$(printf 'y%.0s' $(seq 1 4200))" > "$root/tester/dgsrc6/focus-chains.json"
chief next --bucket dgdst6 --doc "$docA6" >/dev/null 2>&1
check "2 a chain line cut at the width cap names a pointer" "$(grep -A1 '^\*\*Chain order:' "${docA6%.md}-DIGEST.md" | grep -c 'line(s) cut — ')" "1"
chief new --bucket dgsrc7 >/dev/null 2>&1
docA7="$root/tester/dgsrc7/DEMO-nextleg-${today}A-chief.md"
mkdir "${docA7%.md}-DIGEST.md"
rc7=0
chief next --bucket dgdst7 --doc "$docA7" >/dev/null 2>&1 || rc7=$?
check "2 a directory at the digest path refuses the hand-over" "$([ "$rc7" -ne 0 ] && echo yes)" "yes"
check "2 the digest carries a wrapped worker whose PR is still open" "$(grep -c '^- PR #5 (N9), orphan since .*DEMO-1-N9-wrapped.md' "$digest")" "1"
check "2 the small digest points only at the live viewer" "$(grep -c 'successor-owed.py' "$digest")" "1"
check "2 the digest carries the in-flight design pointer" "$(grep -c '^- specs/designs/DEMO-951-digest-design.md — design, DEMO-951' "$digest")" "1"
check "2 the digest carries the focus-chains order" "$(grep -c 'Chain order (focus-chains.json): alpha-chain' "$digest")" "1"
check "2 a long chain order is not cut short" "$(grep -cF -- "$longname" "$digest")" "1"
leftover=0
for _f in "$root/tester/dgsrc"/*DIGEST.md.*; do [ -e "$_f" ] && leftover=$((leftover + 1)); done
check "2 no temp file is left beside the digest" "$leftover" "0"
check "2 the digest has a read-before-first-dispatch trigger" "$(grep -c '^\*\*READ BEFORE YOUR FIRST DISPATCH' "$digest")" "1"
check "2 the digest names the three hand-filled HANDOFF sections" "$(grep -c 'Rulings and judgement notes.*Wrapped this shift.*Open operator items' "$digest")" "1"
check "2 the digest has the orphan-gate line" "$(grep -c '^Orphan gate: ' "$digest")" "1"
check "2 the preface has balanced parentheses" "$(sed -n 's/^> predecessor.s learnings in \(.*\)$/\1/p' "$docB" | head -n 1 | awk '{ o = gsub(/\(/, "("); c = gsub(/\)/, ")"); print (o == c) ? "yes" : "no" }')" "yes"
chief new --bucket dgsrc4 >/dev/null 2>&1
docA4="$root/tester/dgsrc4/DEMO-nextleg-${today}A-chief.md"
printf 'KEEP\n' > "${docA4%.md}-DIGEST.md"
out4="$(chief next --bucket dgdst4 --doc "$docA4" 2>&1)"
check "2 an existing digest is left unchanged" "$(cat "${docA4%.md}-DIGEST.md")" "KEEP"
check "2 next says the digest exists" "$(printf '%s\n' "$out4" | grep -c '^digest: .* (exists — left unchanged)$')" "1"

check "3 next arms exactly one relay-on-live marker" "$(printf '%s\n' "$out" | grep -c '^relay-on-live: ')" "1"
check "3 the marker names the successor session and doc, two lines" "$(printf '%s\n' "$marker_txt" | wc -l | tr -d ' ')" "2"
check "3 marker line 1 is the successor session" "$(printf '%s\n' "$marker_txt" | sed -n 1p)" "DEMO-nextleg-${today}B-chief"
check "3 marker line 2 is the successor doc" "$(printf '%s\n' "$marker_txt" | sed -n 2p)" "$docB"
ss="$REPO_REAL/docs/handover/chief-sections/successor-start.md"
check "3 successor-start.md states the single relay once" "$(grep -c 'sends exactly one relay at hand-over' "$ss")" "1"
check "3 successor-start.md has the successor read the digest" "$(grep -c 'DIGEST' "$ss" | awk '{ print ($1 >= 1) ? "yes" : "no" }')" "yes"
check "3 the digest says the predecessor relays once" "$(grep -c 'relays once' "$digest")" "1"

chief new --bucket owed-src >/dev/null 2>&1
owed_bucket="$root/tester/owed-src"
owed_a="$owed_bucket/DEMO-nextleg-${today}A-chief.md"
owed_b="$owed_bucket/DEMO-nextleg-${today}B-chief.md"
owed_c="$root/tester/owed-dst/DEMO-nextleg-${today}C-chief.md"
owed_add() {
    bash "$fixture_repo/scripts/handover/chief-kit/owe.sh" add --bucket "$owed_bucket" --chief A "$@" >/dev/null
}
owed_read() {
    local digest_file="$1" chief_doc="$2" command
    shift 2
    command="$(awk -F '\140' '/successor-owed.py/ { print $2 }' "$digest_file")"
    case "$command" in 'python3 scripts/handover/chief-kit/successor-owed.py '*) ;; *) return 1 ;; esac
    (cd "$fixture_repo" && HIMMEL_CONSOLE_DOC="$chief_doc" bash -c "$command \"\$@\"" -- "$@")
}

check "4 first succession before any obligation has an empty live list" \
    "$(owed_read "${docA2%.md}-DIGEST.md" "$root/tester/dgdst3/DEMO-nextleg-${today}B-chief.md" --full)" "[]"

owed_add --kind ruling --text 'chief must decide before dispatch'
owed_add --kind step --key DEMO-12 --text 'Proof needs a throwaway repo before dispatch' \
    --metadata '{"actor":"proof","action":"next-step","due":"2099-12-01"}'
owed_add --kind step --key DEMO-13 --text 'stage the credentials' \
    --metadata '{"actor":"operator","action":"next-step","due":"2026-07-01"}'
owed_add --kind proof --key DEMO-14 --text 'review the proof artifact' \
    --metadata '{"actor":"chief","action":"validate-proof"}'
chief next --bucket owed-src --doc "$owed_a" >/dev/null 2>&1
check "4 generated same-bucket command resolves the incoming chief doc" \
    "$(owed_read "${owed_a%.md}-DIGEST.md" "$owed_b" --id o3 | jq -r '.actor')" "operator"

owed_add --kind ruling --text 'new chief ruling'
DIGEST_BUDGET_BYTES=1500 chief next --bucket owed-dst --doc "$owed_b" >/dev/null 2>&1
owed_digest="${owed_b%.md}-DIGEST.md"
owed_handoff="${owed_b%.md}-HANDOFF.md"
check "4 cross-bucket command names the generated absolute doc" \
    "$(grep successor-owed.py "$owed_digest" | grep -cF -- "$owed_c")" "1"
check "4 full snapshot retains every row at generation" "$(grep -c '^- o[0-9]' "$owed_handoff")" "5"

owed_add --kind step --key DEMO-16 --text 'new live operator blocker' \
    --metadata '{"actor":"operator","action":"next-step"}'
bash "$fixture_repo/scripts/handover/chief-kit/owe.sh" close --bucket "$owed_bucket" --id o5 --key decision-5 >/dev/null
owed() { owed_read "$owed_digest" "" "$@"; }
owed_view="$(owed 2>&1)"
check "4 live additions and closures show after handoff" \
    "$(printf '%s\n' "$owed_view" | awk '/^o[0-9]+ / {print $1}' | sort | paste -sd, -)" "o1,o2,o3,o4,o6"
check "4 new open row is marked" "$(printf '%s\n' "$owed_view" | grep -c '^o6 .*new/changed.*operator.*next-step')" "1"
check "4 change filter isolates the new obligation" "$(owed --changed | awk '/^o[0-9]+ / {print $1}')" "o6"
check "4 true operator, chief, and unknown actors are explicit" \
    "$(printf '%s\n' "$owed_view" | grep -cE '^o(3 .*operator.*next-step.*2026-07-01|4 .*chief.*validate-proof|1 .*unknown.*unknown)')" "3"
check "4 proof staging text stays indexed and first-dispatch gate is named" \
    "$(printf '%s\n' "$owed_view" | grep -ciE '^o2 .*throwaway repo|before .*first dispatch.*staging')" "2"
check "4 ID lookup is one complete live row with recorder and actor" \
    "$(owed --id o6 | jq -r '[.id,.chief,.actor,.text] | join("|")')" 'o6|A|operator|new live operator blocker'
check "4 closed ID returns no row" "$(owed --id o5 2>/dev/null | wc -c | tr -d ' ')" "0"
for query in '--full --key UNMATCHED' '--id o6 --actor chief' '--full --changed' '--full --page 1'; do
    rc=0
    read -r -a query_args <<< "$query"
    result="$(owed "${query_args[@]}" 2>/dev/null)" || rc=$?
    check "4 incompatible options $query fail without dumping rows" "$rc/${#result}" "2/0"
done

owed_baseline="${owed_a%.md}-HANDOFF.md"
owed_epoch="$(owed --id o3 | jq -r '.epoch')"
sed "/^- o3 /s/owed since [^ ]* by/owed since $owed_epoch by/" "$owed_baseline" > "$owed_baseline.new"
mv "$owed_baseline.new" "$owed_baseline"
check "4 an exact epoch timestamp preserves a standing row" "$(owed --changed | awk '/^o[0-9]+ / {print $1}')" "o6"
sed 's/learnings in \*\*[^*]*-DIGEST.md\*\* and the full HANDOFF/learnings are in/' "$owed_b" > "$owed_b.new"
mv "$owed_b.new" "$owed_b"
{
    printf '\n> orphan-pr check unavailable (rc=2): this handover was not gated on unowned open PRs; run orphan-pr-check.sh\n'
    printf '\n> HANDOFF over budget: 8001 bytes (limit 8000); wrapped-PR list 12 bytes\n'
} >> "$owed_baseline"
check "4 legacy preface and generated footers compare normally" "$(owed | grep -c '1 new or changed')" "1"
sed 's/stage the credentials/stage the old credentials/' "$owed_baseline" > "$owed_baseline.new"
mv "$owed_baseline.new" "$owed_baseline"
check "4 same ID with different text counts as changed" "$(owed | grep -c '2 new or changed')" "1"

mv "$owed_baseline" "$owed_baseline.saved"
printf '## Owed\n\nEvery row of %s/./owed.jsonl is closed.\n' "$owed_bucket" > "$owed_baseline"
check "4 an empty snapshot with a canonical ledger alias is a known baseline" \
    "$(owed | grep -c '5 new or changed')" "1"
: > "$owed_baseline"
for baseline in empty corrupt missing; do
    case "$baseline" in
        corrupt) printf '## Owed\n\nill-formed\n' > "$owed_baseline" ;;
        missing) rm "$owed_baseline" ;;
    esac
    owed_view="$(owed 2>&1)"
    check "4 $baseline baseline is reported and every open ID remains indexed" \
        "$(printf '%s\n' "$owed_view" | grep -cE '^(Baseline unavailable|o[0-9]+ )')" "6"
    check "4 $baseline baseline gives explicit full-list route" \
        "$(printf '%s\n' "$owed_view" | grep -c -- '--full')" "1"
done
cp "$owed_baseline.saved" "$owed_baseline"
cp "$owed_handoff" "$owed_handoff.saved"
sed "s@$owed_bucket/owed.jsonl@$root/tester/owed-dst/owed.jsonl@" "$owed_handoff.saved" > "$owed_handoff"
rc=0
owed_view="$(owed --id o6 2>&1)" || rc=$?
check "4 conflicting ledger declaration refuses lookup" \
    "$rc/$(printf '%s\n' "$owed_view" | grep -c 'conflicting ledger reference')" "1/1"
mv "$owed_handoff.saved" "$owed_handoff"
sed '/^## Owed/,$d' "$owed_handoff" > "$owed_handoff.new"
mv "$owed_handoff.new" "$owed_handoff"
check "4 handwritten HANDOFF without an Owed section still uses live rows" "$(owed --id o6 | jq -r '.id')" "o6"
check "4 fallback full list retains every live row" "$(owed --full | jq 'length')" "5"

mkdir "$tmp/alias"
ln -s "$root/tester" "$tmp/alias/tester"
check "4 canonicalizes incoming and predecessor references" \
    "$(cd "$fixture_repo" && python3 scripts/handover/chief-kit/successor-owed.py "$tmp/alias/tester/owed-dst/$(basename "$owed_c")" --id o6 | jq -r '.id')" "o6"
cp "$owed_c" "$owed_c.saved"
sed "1s@to @to $root/tester/owed-dst/@" "$owed_c.saved" > "$owed_c"
rc=0
owed_view="$(owed 2>&1)" || rc=$?
check "4 a title naming an unrelated directory is rejected" "$rc/$(printf '%s\n' "$owed_view" | grep -c 'conflicting predecessor')" "1/1"
mv "$owed_c.saved" "$owed_c"

mv "$owed_bucket/owed.jsonl" "$owed_bucket/owed.saved"
for live in missing unreadable malformed; do
    case "$live" in
        unreadable) mkdir "$owed_bucket/owed.jsonl" ;;
        malformed) rmdir "$owed_bucket/owed.jsonl"; printf '{invalid\n' > "$owed_bucket/owed.jsonl" ;;
    esac
    rc=0
    owed_view="$(owed --id o6 2>&1)" || rc=$?
    check "4 $live live ledger fails with a full open-list command and no row dump" \
        "$rc/$(printf '%s\n' "$owed_view" | grep -c 'owe.sh list --json --bucket')/$(printf '%s\n' "$owed_view" | grep -c '^o[0-9]')" "1/1/0"
done
mv "$owed_bucket/owed.saved" "$owed_bucket/owed.jsonl"

python3 - "$owed_bucket/owed.jsonl" <<'PY_FIXTURE'
import json
import sys
with open(sys.argv[1], "a", encoding="utf-8") as ledger:
    for number in range(100, 7100, 100):
        row = dict(op="add", id=f"o{number}", ts="2026-11-30T00:00:00Z", epoch=1795996800,
                   chief="A", kind="step", text="é" * 8000, actor="chief", action="next-step")
        ledger.write(json.dumps(row) + "\n")
    row.update(id="o9000", key="DEMO-9000", actor="operator", text="operator must provide staging access")
    ledger.write(json.dumps(row) + "\n")
PY_FIXTURE
owed_view="$(owed 2>&1)"
check "4 a long and sparse ledger has a bounded first page" \
    "$(printf '%s\n' "$owed_view" | wc -c | awk '{ print ($1 <= 8000) ? "yes" : "no" }')" "yes"
check "4 each multibyte preview is bounded" \
    "$(printf '%s\n' "$owed_view" | LC_ALL=C awk '/^o[0-9]+ / { if (length > max) max=length } END { print (max > 0 && max <= 224 ? "yes" : "no") }')" "yes"
check "4 overflow reports a page route" "$(printf '%s\n' "$owed_view" | grep -c -- '--page 2')" "1"
check "4 next page contains sparse IDs and does not repeat the first" \
    "$(owed --page 2 | awk 'NR==FNR { if (/^o[0-9]+ /) rows[$1]; next } /^o[0-9]+ / { found=1; if ($1 in rows) duplicate=1 } END { print (found && !duplicate ? "yes" : "no") }' <(printf '%s\n' "$owed_view") -)" "yes"
check "4 actor filter exposes the staging blocker outside the first page" \
    "$(owed --actor operator | grep -c '^o9000 .*operator must provide staging access')" "1"
check "4 key filter exposes the exact obligation" "$(owed --key DEMO-9000 | grep -c '^o9000 ')" "1"
check "4 full live row keeps multibyte text beyond the preview cap" "$(owed --id o7000 | jq '.text | length')" "8000"

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
