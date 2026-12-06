#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
#
# Tests for scripts/ci/budgets.mjs and the limits/ folder it reads.
#
# Each case builds a throwaway git repo with its own limits/soft.tsv, copies in the
# scripts the check runs, stages the change under test and runs
# `node scripts/ci/budgets.mjs check` the way the pre-commit entry runs it. The
# real repo is read only by the rows that check the shipped files (trust paths,
# the inventory, the pre-commit entry, the budget literals).
#
# Usage: bash scripts/ci/test-budgets.sh
# Exit: 0 all cases passed, 1 at least one failed.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
SG="git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null"
REASON='Loaded into every session.'

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

T="$(mktemp -d "${TMPDIR:-.}/budgets.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT

out="" rc=0

row() { printf '%s\t%s\t%s\t%s\t%s\n' "$@"; }

soft_default() {
    printf '# id\tlimit\tunit\tmeasure\treason\n'
    row claude-md.himmel-bytes "${1:-300}" bytes claude-md:himmel "${2:-$REASON}"
    row listing.project-chars "${3:-1000}" chars listing:project 'Project commands and skills.'
    row listing.plugin-chars 1000 chars listing:plugins 'Enabled plugin listing.'
    row doc.worker-preface 100 bytes doc:docs/handover/worker-preface.md 'Worker preface page.'
}

write_cm() {
    awk -v n="$2" 'BEGIN { for (i = 0; i < n - 1; i++) printf "x"; printf "\n" }' > "$1"
    printf '## graphify\nupstream text\n' >> "$1"
}

pad() { awk -v n="$2" 'BEGIN { for (i = 0; i < n; i++) printf "x" }' > "$1"; }

g() { local r="$1"; shift; $SG -C "$r" "$@"; }

fresh() {
    R="$T/$1"
    mkdir -p "$R/scripts/ci" "$R/scripts/lanes" "$R/scripts/guardrails" "$R/limits" "$R/docs/handover" "$R/.claude/commands" "$R/marketplace/.claude-plugin"
    cp "$REPO/scripts/ci/budgets.mjs" "$REPO/scripts/ci/check-claude-md-budget.sh" "$REPO/scripts/ci/check-doc-byte-budgets.sh" "$R/scripts/ci/" 2>/dev/null
    cp "$REPO/scripts/lanes/skill-cost.mjs" "$R/scripts/lanes/"
    cp "$REPO/scripts/guardrails/lib.sh" "$R/scripts/guardrails/"
    soft_default > "$R/limits/soft.tsv"
    write_cm "$R/CLAUDE.md" 200
    pad "$R/docs/handover/worker-preface.md" 50
    printf -- '---\ndescription: A command\n---\nbody\n' > "$R/.claude/commands/a.md"
    printf '{"enabledPlugins":{}}\n' > "$R/.claude/settings.json"
    printf '{"plugins":[]}\n' > "$R/marketplace/.claude-plugin/marketplace.json"
    printf 'readme\n' > "$R/README.md"
    g "$R" init -q . && g "$R" add -A && g "$R" commit -qm base || return 1
    : > "$R/.himmel-dev"
}

soft() { soft_default "$@" > "$R/limits/soft.tsv"; g "$R" add limits/soft.tsv; }

chk() { out=$(cd "$R" && node scripts/ci/budgets.mjs check 2>&1); rc=$?; }
msr() { out=$(cd "$R" && node scripts/ci/budgets.mjs measure "$@" 2>&1); rc=$?; }

expect() {
    local name="$1" want="$2" p
    shift 2
    if [ "$rc" -ne "$want" ]; then fail "$name: want rc $want got $rc: $out"; return; fi
    for p in "$@"; do
        if ! grep -qF -- "$p" <<< "$out"; then fail "$name: output lacks '$p': $out"; return; fi
    done
    pass "$name"
}

echo "== over and within budget =="
fresh over; write_cm "$R/CLAUDE.md" 400; g "$R" add CLAUDE.md; chk
expect over-budget-refused 1 'budget: claude-md.himmel-bytes is 400 bytes, over its limit 300 (+100)' 'limits/soft.tsv'
fresh atlimit; write_cm "$R/CLAUDE.md" 300; g "$R" add CLAUDE.md; chk
expect at-limit-passes 0
fresh within; write_cm "$R/CLAUDE.md" 250; g "$R" add CLAUDE.md; chk
expect within-budget-passes 0

echo "== raising, lowering, retiring =="
fresh raise; write_cm "$R/CLAUDE.md" 400; g "$R" add CLAUDE.md; soft 500 'Needs room for the new rule.'; chk
expect raise-with-reason-passes 0
fresh raiseold; soft 500; chk
expect raise-old-reason-refused 1 'with the old reason' 'claude-md.himmel-bytes'
fresh raisews; soft 500 'Loaded  into every   session.'; chk
expect whitespace-only-reason-change-refused 1 'with the old reason' 'claude-md.himmel-bytes'
fresh lower; soft 250; chk
expect lower-without-reason-passes 0
fresh retireold; soft - ; chk
expect retire-old-reason-refused 1 'with the old reason' 'claude-md.himmel-bytes'
fresh retirenew; soft - 'Retired: the budget moved to the page that owns it.'; chk
expect retire-with-reason-passes 0
msr
expect retired-row-measured-as-retired 0 'claude-md.himmel-bytes retired'
fresh newrow; pad "$R/docs/handover/extra.md" 10
{ soft_default; row doc.extra 100 bytes doc:docs/handover/extra.md 'The extra page.'; } > "$R/limits/soft.tsv"
g "$R" add limits/soft.tsv docs/handover/extra.md; chk
expect new-row-passes 0

echo "== deleting, renaming, re-pointing =="
fresh rmrow; soft_default | grep -v '^doc.worker-preface' > "$R/limits/soft.tsv"; g "$R" add limits/soft.tsv; chk
expect row-removed-refused 1 'budget: row doc.worker-preface was removed' 'To retire it, keep the row, set its limit to -'
fresh rmfile; g "$R" rm -q -f limits/soft.tsv; chk
n_removed=$(grep -c 'was removed' <<< "$out")
if [ "$rc" -eq 1 ] && [ "$n_removed" -eq 4 ]; then pass soft-file-deleted-refused; else fail "soft-file-deleted-refused: rc=$rc removed=$n_removed out=$out"; fi
fresh rename; soft_default | awk -F'\t' -v OFS='\t' '$1 == "claude-md.himmel-bytes" { $1 = "claude-md.bytes"; $2 = 400 } 1' > "$R/limits/soft.tsv"; g "$R" add limits/soft.tsv; chk
expect id-renamed-raise-refused 1 'budget: row claude-md.himmel-bytes was removed'
fresh swap; soft_default | awk -F'\t' -v OFS='\t' '$1 == "listing.project-chars" { $4 = "listing:plugins" } 1' > "$R/limits/soft.tsv"; g "$R" add limits/soft.tsv; chk
expect measure-swapped-refused 1 'budget: row listing.project-chars was loosened' 'measure'
fresh unit; soft_default | awk -F'\t' -v OFS='\t' '$1 == "claude-md.himmel-bytes" { $3 = "chars" } 1' > "$R/limits/soft.tsv"; g "$R" add limits/soft.tsv; chk
expect unit-changed-refused 1 'budget: row claude-md.himmel-bytes was loosened' 'unit'

echo "== malformed files =="
fresh emptyreason; { soft_default | head -n 2; printf 'listing.plugin-chars\t1000\tchars\tlisting:plugins\t\n'; } > "$R/limits/soft.tsv"; g "$R" add limits/soft.tsv; chk
expect empty-reason-refused 2 'listing.plugin-chars'
fresh dupid; { soft_default; row claude-md.himmel-bytes 300 bytes claude-md:himmel 'Again.'; } > "$R/limits/soft.tsv"; g "$R" add limits/soft.tsv; chk
expect malformed-duplicate-id 2 'claude-md.himmel-bytes'
fresh badlimit; soft_default | awk -F'\t' -v OFS='\t' '$1 == "claude-md.himmel-bytes" { $2 = "abc" } 1' > "$R/limits/soft.tsv"; g "$R" add limits/soft.tsv; chk
expect malformed-limit 2 'claude-md.himmel-bytes'
fresh badkey; soft_default | awk -F'\t' -v OFS='\t' '$4 == "claude-md:himmel" { $4 = "foo:x" } 1' > "$R/limits/soft.tsv"; g "$R" add limits/soft.tsv; chk
expect malformed-measure-key 2 'claude-md.himmel-bytes'
fresh fourcols; { soft_default; printf 'doc.short\t100\tbytes\tdoc:docs/handover/worker-preface.md\n'; } > "$R/limits/soft.tsv"; g "$R" add limits/soft.tsv; chk
expect malformed-four-columns 2 'doc.short'

echo "== a missing page =="
fresh gone; g "$R" rm -q -f docs/handover/worker-preface.md; chk
expect missing-page-retire-recipe 2 'retire row doc.worker-preface'
fresh moved; g "$R" mv docs/handover/worker-preface.md docs/handover/worker-preface-moved.md; chk
expect renamed-page-retire-recipe 2 'retire row doc.worker-preface'

echo "== which commits can refuse =="
fresh unrel; write_cm "$R/CLAUDE.md" 400; g "$R" add CLAUDE.md; g "$R" commit -qm over
printf 'edited\n' > "$R/README.md"; g "$R" add README.md; chk
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass unrelated-commit-while-over; else fail "unrelated-commit-while-over: rc=$rc out=$out"; fi
fresh rel; write_cm "$R/CLAUDE.md" 400; g "$R" add CLAUDE.md; g "$R" commit -qm over
write_cm "$R/CLAUDE.md" 401; g "$R" add CLAUDE.md; chk
expect related-commit-while-over 1 'budget: claude-md.himmel-bytes is 401'
fresh softstaged; soft_default 300 "$REASON" 5 > "$R/limits/soft.tsv"; g "$R" add limits/soft.tsv; g "$R" commit -qm tight
soft_default 290 "$REASON" 5 > "$R/limits/soft.tsv"; g "$R" add limits/soft.tsv; chk
expect soft-file-staged-checks-all 1 'budget: listing.project-chars is'
fresh adopter; rm -f "$R/.himmel-dev"; write_cm "$R/CLAUDE.md" 400; g "$R" add CLAUDE.md; chk
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass adopter-not-refused; else fail "adopter-not-refused: rc=$rc out=$out"; fi

echo "== no network, no model =="
fresh stubs; mkdir -p "$T/stubs"
for s in gh claude curl wget; do printf '#!/bin/sh\ntouch "%s/called-%s"\n' "$T" "$s" > "$T/stubs/$s"; chmod +x "$T/stubs/$s"; done
write_cm "$R/CLAUDE.md" 400; g "$R" add CLAUDE.md
out=$(cd "$R" && PATH="$T/stubs:$PATH" node scripts/ci/budgets.mjs check 2>&1); rc=$?
(cd "$R" && PATH="$T/stubs:$PATH" node scripts/ci/budgets.mjs measure >/dev/null 2>&1)
if ls "$T"/called-* >/dev/null 2>&1; then
    fail "no-network-no-model: a stub ran: $(ls "$T"/called-*)"
elif [ "$rc" -ne 1 ] || ! grep -q 'budget: claude-md.himmel-bytes is 400' <<< "$out"; then
    fail "no-network-no-model: the check did not run to a refusal (rc=$rc): $out"
else
    pass no-network-no-model
fi

echo "== one owner per row =="
fresh owner; pad "$R/docs/handover/worker-preface.md" 77; write_cm "$R/CLAUDE.md" 211
msr --json
mine=$(printf '%s' "$out" | node -e 'const d=JSON.parse(require("fs").readFileSync(0,"utf8"));for(const r of d.rows)console.log(r.id+" "+r.value)' 2>&1)
cm=$(cd "$R" && bash scripts/ci/check-claude-md-budget.sh --count CLAUDE.md 2>&1)
doc=$(cd "$R" && bash scripts/ci/check-doc-byte-budgets.sh --values 2>&1 | awk -F'\t' '$1 == "docs/handover/worker-preface.md" { print $2 }')
lst=$(cd "$R" && node -e 'import("./scripts/lanes/skill-cost.mjs").then((m)=>{const l=m.scanRepoListing(process.cwd());console.log(l.project.chars+" "+l.plugins.chars)})' 2>&1)
want=$(printf 'claude-md.himmel-bytes %s\nlisting.project-chars %s\nlisting.plugin-chars %s\ndoc.worker-preface %s' "$cm" "${lst% *}" "${lst#* }" "$doc")
if [ "$mine" = "$want" ] && [ "$doc" = 77 ] && [ "$cm" = 211 ]; then pass one-owner-per-row; else fail "one-owner-per-row: measure said [$mine], owners say [$want]"; fi

echo "== the shipped files =="
rc=0
grep -q 6144 "$REPO/scripts/ci/check-claude-md-budget.sh" && rc=1
grep -q 'ROWS=' "$REPO/scripts/ci/check-doc-byte-budgets.sh" && rc=1
[ -f "$REPO/limits/soft.tsv" ] || rc=1
while read -r n; do
    grep -Eqw -- "$n" "$REPO/scripts/ci/budgets.mjs" 2>/dev/null && rc=1
done < <(awk -F'\t' '$0 !~ /^#/ && $2 ~ /^[0-9]+$/ { print $2 }' "$REPO/limits/soft.tsv" 2>/dev/null)
grep -Eq 'LIMITS_|SOFT_FILE|process\.env' "$REPO/scripts/ci/budgets.mjs" "$REPO/scripts/ci/check-claude-md-budget.sh" "$REPO/scripts/ci/check-doc-byte-budgets.sh" && rc=1
# shellcheck disable=SC2016
extra=$(grep -o '\${[A-Z_]*:-' "$REPO/scripts/ci/check-claude-md-budget.sh" | tr -d '${:-' | grep -vx -e TMPDIR -e CLAUDE_MD_MAX_BYTES)
[ -z "$extra" ] || rc=1
if [ "$rc" -eq 0 ]; then pass no-literal-in-checks; else fail "no-literal-in-checks: a budget literal or a new env name is in a check script (extra=$extra)"; fi

matches_any() {
    local p
    while IFS= read -r p; do
        case "$p" in ''|'#'*) continue ;; esac
        if grep -Eq -- "$p" <<< "$2"; then return 0; fi
    done < "$1"
    return 1
}
rc=0
[ -f "$REPO/limits/soft.tsv" ] || rc=1
for f in "$REPO/scripts/ci/ci-trust-paths.txt" "$REPO/scripts/ci/core-paths.txt"; do
    if matches_any "$f" limits/soft.tsv || matches_any "$f" limits/protected.tsv; then rc=1; fi
done
for p in scripts/ci/budgets.mjs scripts/ci/check-claude-md-budget.sh scripts/ci/check-doc-byte-budgets.sh .pre-commit-config.yaml; do
    matches_any "$REPO/scripts/ci/ci-trust-paths.txt" "$p" || rc=1
done
if [ "$rc" -eq 0 ]; then pass soft-not-trust-path; else fail "soft-not-trust-path: limits/ matches a trust or core pattern, or an enforcing file no longer does"; fi

rc=0 bad=""
if [ ! -f "$REPO/limits/protected.tsv" ]; then rc=1 bad="no limits/protected.tsv"; fi
while IFS=$'\t' read -r id value _ home needle _ _; do
    case "$id" in ''|'#'*) continue ;; esac
    needle=${needle//\\t/$'\t'}
    if ! [[ "$value" =~ ^([0-9]+(\.[0-9]+)?|-)$ ]]; then rc=1; bad="$bad $id:value"; continue; fi
    if [ ! -f "$REPO/$home" ]; then rc=1; bad="$bad $id:home"; continue; fi
    if ! grep -qF -e "$needle" "$REPO/$home"; then rc=1; bad="$bad $id:needle"; continue; fi
    needle_lines=$(grep -F -e "$needle" "$REPO/$home")
    if [ "$value" != "-" ] && ! grep -qF -e "$value" <<< "$needle_lines"; then rc=1; bad="$bad $id:value-not-on-line"; fi
done < "$REPO/limits/protected.tsv"
if [ "$rc" -eq 0 ]; then pass inventory-needles; else fail "inventory-needles:$bad"; fi

block=$(awk '/^ *- id: budgets$/ { on = 1; print; next } on && /^ *- id: / { exit } on' "$REPO/.pre-commit-config.yaml")
if grep -q 'entry: node scripts/ci/budgets.mjs check' <<< "$block" && grep -q 'always_run: true' <<< "$block" && grep -q 'pass_filenames: false' <<< "$block"; then
    pass precommit-entry
else
    fail "precommit-entry: the budgets entry is missing or wrong: $block"
fi

echo
if [ "$failures" -eq 0 ]; then echo "all cases passed"; exit 0; fi
printf '%s case(s) failed\n' "$failures"
exit 1
