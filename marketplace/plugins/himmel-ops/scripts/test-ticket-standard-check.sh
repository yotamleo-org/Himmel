#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-ticket-standard-check.sh — ticket-standard-check.sh refuse/warn/park rules.
# Hermetic: every draft and queue lives in a mktemp dir; HANDOVER_DIR is never read
# because TICKET_STANDARD_QUEUE_DIR is always forced.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
tool="$here/ticket-standard-check.sh"
td="$(mktemp -d "${TMPDIR:-/tmp}/ticket-standard.XXXXXX")" || { echo "FAIL - mktemp"; exit 1; }
trap 'chmod -R u+w "$td" 2>/dev/null; rm -rf "$td"' EXIT
fails=0
ok(){ echo "ok - $1"; }
bad(){ echo "FAIL - $1"; fails=$((fails+1)); }
check(){ [ "$2" = "$3" ] && ok "$1" || bad "$1: [$2]!=[$3]"; }
has(){ case "$2" in *"$3"*) ok "$1";; *) bad "$1: [$3] not in [$2]";; esac; }
hasnt(){ case "$2" in *"$3"*) bad "$1: [$3] found in [$2]";; *) ok "$1";; esac; }

mkdraft(){
  local f="$1"; shift
  local s body out=""
  for s in Impact What Why Plan DoD Proof "Agent detail"; do
    case " $* " in *" $s "*) continue;; esac
    case "$s" in
      Impact) body="Anyone filing a ticket sees right away what is missing.";;
      What) body="Check a ticket draft before it is filed.";;
      Why) body="Tickets without a plan fail late.";;
      Plan) body="1. Write the checker.
2. Add the tests.";;
      DoD) body="- A draft missing a DoD is refused.";;
      Proof) body="Run the checker on a real draft: refused, then accepted.";;
      "Agent detail") body="Script lives in the himmel-ops plugin.";;
    esac
    out+="## $s"$'\n'"$body"$'\n\n'
  done
  printf '%s' "$out" >"$f"
}
qcount(){ find "$1" -type f 2>/dev/null | wc -l | tr -d ' '; }
run(){
  local t="$1" d="$2" q="$3"; shift 3
  out="$(TICKET_STANDARD_QUEUE_DIR="$q" bash "$tool" --type "$t" --draft "$d" "$@" 2>&1)"; rc=$?
}

# shellcheck disable=SC2016 # Backticks in Markdown fixtures are literal data.
humanizer_rows(){
  local facts="$here/humanizer-facts.py" original="$td/original.md" rewrite="$td/rewrite.md"
  printf 'ACME-6967 checks 42 rows in scripts/check.sh using `bash scripts/check.sh --count 42`.\n' >"$original"
  printf 'Using `bash scripts/check.sh --count 42`, scripts/check.sh checks 42 rows for ACME-6967.\n' >"$rewrite"
  out="$(python3 -I "$facts" "$original" "$rewrite" 2>&1)"; rc=$?
  check "faithful rewrite passes" "$rc" 0
  for pair in 'ACME-6967 ACME-6968' '42 43' 'scripts/check.sh scripts/other.sh' '--count --total'; do
    from="${pair% *}"; to="${pair#* }"
    sed "s|$from|$to|g" "$original" >"$rewrite"
    out="$(python3 -I "$facts" "$original" "$rewrite" 2>&1)"; rc=$?
    check "changed fact $from refused" "$rc" 1
  done
  printf '\n```bash\nbash scripts/check.sh --count 42\n```\n' >>"$original"
  cp "$original" "$rewrite"
  out="$(python3 -I "$facts" "$original" "$rewrite" 2>&1)"; rc=$?
  check "unchanged fenced command passes" "$rc" 0
  sed 's/bash scripts\/check.sh/sh scripts\/check.sh/g' "$original" >"$rewrite"
  out="$(python3 -I "$facts" "$original" "$rewrite" 2>&1)"; rc=$?
  check "changed fenced command refused" "$rc" 1
  for removed in ACME-6967 42; do
    sed "s/$removed//g" "$original" >"$rewrite"
    out="$(python3 -I "$facts" "$original" "$rewrite" 2>&1)"; rc=$?
    check "dropped $removed refused" "$rc" 1
  done
  printf 'Read .env before filing.\n' >"$td/dotfile.md"
  printf 'Read .other before filing.\n' >"$rewrite"
  out="$(python3 -I "$facts" "$td/dotfile.md" "$rewrite" 2>&1)"; rc=$?
  check "changed bare dotfile refused" "$rc" 1
  printf 'bash scripts/check.sh --count 42\n' >"$td/command.md"
  printf 'bash scripts/check.sh --total 42\n' >"$rewrite"
  out="$(python3 -I "$facts" "$td/command.md" "$rewrite" 2>&1)"; rc=$?
  check "changed bare command refused" "$rc" 1
  printf 'ACME-6967 took 42 seconds.\n' >"$td/number.md"
  printf 'ACME-6967 took 142 seconds.\n' >"$rewrite"
  out="$(python3 -I "$facts" "$td/number.md" "$rewrite" 2>&1)"; rc=$?
  check "number substring is not preservation" "$rc" 1
  printf 'Use v1.2 before filing.\n' >"$td/version.md"
  printf 'Use v9.2 before filing.\n' >"$rewrite"
  out="$(python3 -I "$facts" "$td/version.md" "$rewrite" 2>&1)"; rc=$?
  check "changed prefixed version refused" "$rc" 1
  printf 'Before filing, use v1.2.\n' >"$rewrite"
  out="$(python3 -I "$facts" "$td/version.md" "$rewrite" 2>&1)"; rc=$?
  check "faithful prefixed version passes" "$rc" 0
  printf 'Read scripts/check before filing.\n' >"$td/path.md"
  printf 'Read scripts/other before filing.\n' >"$rewrite"
  out="$(python3 -I "$facts" "$td/path.md" "$rewrite" 2>&1)"; rc=$?
  check "changed extensionless path refused" "$rc" 1
  printf 'Before filing, read scripts/check.\n' >"$rewrite"
  out="$(python3 -I "$facts" "$td/path.md" "$rewrite" 2>&1)"; rc=$?
  check "faithful extensionless path passes" "$rc" 0
  printf 'Use 1e3 rows before filing.\n' >"$td/exponent.md"
  printf 'Use 2e3 rows before filing.\n' >"$rewrite"
  out="$(python3 -I "$facts" "$td/exponent.md" "$rewrite" 2>&1)"; rc=$?
  check "changed exponent number refused" "$rc" 1
  printf 'Before filing, use 1e3 rows.\n' >"$rewrite"
  out="$(python3 -I "$facts" "$td/exponent.md" "$rewrite" 2>&1)"; rc=$?
  check "faithful exponent number passes" "$rc" 0
  printf 'Before filing, read .env.\n' >"$rewrite"
  out="$(python3 -I "$facts" "$td/dotfile.md" "$rewrite" 2>&1)"; rc=$?
  check "faithful sentence-final dotfile passes" "$rc" 0
  printf 'Before filing, read .other.\n' >"$rewrite"
  out="$(python3 -I "$facts" "$td/dotfile.md" "$rewrite" 2>&1)"; rc=$?
  check "changed sentence-final dotfile refused" "$rc" 1
  : >"$rewrite"
  out="$(python3 -I "$facts" "$original" "$rewrite" 2>&1)"; rc=$?
  check "empty rewrite refused" "$rc" 1
  printf 'Run ``echo `pwd` `` before filing.\n' >"$td/nested.md"
  printf 'Run ``echo `whoami` `` before filing.\n' >"$rewrite"
  out="$(python3 -I "$facts" "$td/nested.md" "$rewrite" 2>&1)"; rc=$?
  check "changed nested-backtick command refused" "$rc" 1
  cp "$td/nested.md" "$rewrite"
  out="$(python3 -I "$facts" "$td/nested.md" "$rewrite" 2>&1)"; rc=$?
  check "faithful nested-backtick command passes" "$rc" 0
  printf '    cd staging\n    pwd\n' >"$td/indented.md"
  printf '    pwd\n    cd staging\n' >"$rewrite"
  out="$(python3 -I "$facts" "$td/indented.md" "$rewrite" 2>&1)"; rc=$?
  check "reordered indented commands refused" "$rc" 1
  cp "$td/indented.md" "$rewrite"
  out="$(python3 -I "$facts" "$td/indented.md" "$rewrite" 2>&1)"; rc=$?
  check "faithful indented block passes" "$rc" 0
  mkdraft "$td/ticket-original.md"
  printf 'ACME-6967 covers 42 rows.\n' >>"$td/ticket-original.md"
  sed 's/42/43/' "$td/ticket-original.md" >"$rewrite"
  run Task "$td/ticket-original.md" "$td/q-humanizer" --sector X --rewrite "$rewrite"
  check "unsafe rewrite never blocks original ticket" "$rc" 0
  has "unsafe rewrite reported" "$out" "rewrite refused"
  sed 's/Tickets without a plan fail late./Without a plan, tickets fail late./' "$td/ticket-original.md" >"$rewrite"
  run Task "$td/ticket-original.md" "$td/q-humanizer" --sector X --rewrite "$rewrite"
  check "faithful ticket rewrite accepted" "$rc" 0
  has "chosen ticket body identified" "$out" "humanizer: accepted"
  run Task "$td/ticket-original.md" "$td/q-humanizer" --sector X
  check "skip never blocks ticket" "$rc" 0
  has "ticket offers deterministic pass" "$out" "deterministic"
  hasnt "ticket does not offer a model rewrite" "$out" "/humanizer"
  run Task "$td/ticket-original.md" "$td/q-humanizer" --sector X --rewrite "$td/absent.md"
  check "missing rewrite never blocks original" "$rc" 0
  mkdraft "$rewrite" Proof
  printf 'ACME-6967 covers 42 rows.\n' >>"$rewrite"
  run Task "$td/ticket-original.md" "$td/q-humanizer" --sector X --rewrite "$rewrite"
  check "accepted facts cannot bypass missing Proof" "$rc" 1

  cat >"$original" <<'NORMALIZE'
**Proof** — ACME-6967 checks 42 rows in scripts/check.sh.
- `check` – “Ready” and ‘done’.
Additionally — review the robust result.
NORMALIZE
  printf '**Proof:** ACME-6967 checks 42 rows in scripts/check.sh.\n- `check`: "Ready" and '\''done'\''.\nAdditionally, review the robust result.\n' >"$td/expected.md"
  before="$(cksum <"$original")"
  out="$(python3 -I "$facts" --normalize "$original" "$rewrite" 2>&1)"; rc=$?
  check "deterministic normalization succeeds" "$rc" 0
  check "normalization changes only the specified punctuation" "$(cat "$rewrite")" "$(cat "$td/expected.md")"
  check "normalization leaves original untouched" "$(cksum <"$original")" "$before"
  has "banned words are advisory flags" "$out" "word flags (advisory only): additionally, robust"
  out="$(python3 -I "$facts" "$original" "$rewrite" 2>&1)"; rc=$?
  check "normalized candidate passes independent fact check" "$rc" 0
  out="$(python3 -I "$facts" --normalize "$rewrite" "$td/again.md" 2>&1)"; rc=$?
  check "normalization is repeatable" "$rc" 0
  check "normalization is idempotent" "$(cat "$td/again.md" 2>/dev/null)" "$(cat "$rewrite")"
  out="$(python3 -I "$facts" --normalize "$original" "$original" 2>&1)"; rc=$?
  check "normalization refuses in-place output" "$rc" 2
  check "in-place refusal preserves original" "$(cksum <"$original")" "$before"
  printf 'Run `printf “do not change”` before filing.\n' >"$td/protected.md"
  out="$(python3 -I "$facts" --normalize "$td/protected.md" "$td/protected-out.md" 2>&1)"; rc=$?
  check "normalization refuses changed protected code" "$rc" 1
  check "unsafe normalization writes no candidate" "$([ -e "$td/protected-out.md" ] && printf yes || printf no)" no
}

if [ "${1:-}" = --humanizer-only ]; then
  humanizer_rows
  [ "$fails" -eq 0 ] && { echo PASS; exit 0; }
  echo "FAILED: $fails"; exit 1
fi
humanizer_rows

q="$td/q1"; mkdraft "$td/t1.md" DoD; before="$(cksum <"$td/t1.md")"
run Task "$td/t1.md" "$q" --sector "Planning & tracking"
check "Task missing DoD exits 1" "$rc" 1
has "names DoD" "$out" "DoD"
check "one queue file" "$(qcount "$q")" 1
has "prints queue path" "$out" "$q"
check "original unchanged" "$(cksum <"$td/t1.md")" "$before"
qf="$(find "$q" -type f | head -1)"
check "queue copy equals draft" "$(cksum <"$qf")" "$before"

run Task "$td/t1.md" "$q" --sector X
check "second refusal exits 1" "$rc" 1
check "two queue files, none overwritten" "$(qcount "$q")" 2

for s in Impact What Why Plan Proof "Agent detail"; do
  q="$td/q-$s"; mkdraft "$td/d.md" "$s"
  run Task "$td/d.md" "$q" --sector X
  check "Task missing $s exits 1" "$rc" 1
  has "Task missing $s named" "$out" "$s"
done

q="$td/q-ph"; mkdraft "$td/ph.md" Proof; printf '## Proof\nTBD\n' >>"$td/ph.md"
run Task "$td/ph.md" "$q" --sector X
check "placeholder Proof exits 1" "$rc" 1
has "placeholder Proof named" "$out" "Proof"

q="$td/q-notes"; mkdraft "$td/notes.md" Proof "Agent detail"
printf '## Proof\n\n## Notes\nsome unrelated line\n\n## Agent detail\nfiles\n' >>"$td/notes.md"
run Task "$td/notes.md" "$q" --sector X
check "empty Proof before ## Notes exits 1" "$rc" 1
has "empty Proof before ## Notes named" "$out" "Proof"

q="$td/q-bold"; mkdraft "$td/bold.md" Proof "Agent detail"
printf '## Proof\n\n**Notes**\n\n## Agent detail\nfiles\n' >>"$td/bold.md"
run Task "$td/bold.md" "$q" --sector X
check "Proof holding only **Notes** exits 1" "$rc" 1
mkdraft "$td/bold2.md" Proof "Agent detail"
printf '## Proof\n\n**Notes**\nRun the checker on a real draft.\n\n## Agent detail\nfiles\n' >>"$td/bold2.md"
run Task "$td/bold2.md" "$q" --sector X
check "a line after **Notes** stays in Proof, exits 0" "$rc" 0
mkdraft "$td/bold3.md" Proof
printf '**Proof**\nRun the checker on a real draft.\n' >>"$td/bold3.md"
run Task "$td/bold3.md" "$q" --sector X
check "a bold **Proof** line is not the Proof heading, exits 1" "$rc" 1
mkdraft "$td/bare.md" DoD Proof
printf 'DoD\n- A draft missing a DoD is refused.\n\nProof\nRun the checker on a real draft.\n' >>"$td/bare.md"
run Task "$td/bare.md" "$q" --sector X
check "bare DoD and Proof lines, as the Jira mirror renders headings, exit 0" "$rc" 0
q="$td/q-boldph"; mkdraft "$td/boldph.md" Proof; printf '## Proof\n**TBD**\n' >>"$td/boldph.md"
run Task "$td/boldph.md" "$q" --sector X
check "bold-wrapped TBD Proof exits 1" "$rc" 1

q="$td/q-indent"; mkdraft "$td/indent.md" Proof "Agent detail"
printf '## Proof\n\n  ## Notes\nsome unrelated line\n\n## Agent detail\nfiles\n' >>"$td/indent.md"
run Task "$td/indent.md" "$q" --sector X
check "empty Proof before indented heading exits 1" "$rc" 1
q="$td/q-closing"; mkdraft "$td/closing.md" Proof; printf '## Proof ##\nRun it on a real draft.\n' >>"$td/closing.md"
run Task "$td/closing.md" "$q" --sector X
check "heading with closing hashes exits 0" "$rc" 0

mkdir "$td/fakebin"; printf '#!/bin/sh\nexit 3\n' >"$td/fakebin/node"; chmod +x "$td/fakebin/node"
mkdraft "$td/awk.md" Proof
out="$(PATH="$td/fakebin:$PATH" TICKET_STANDARD_QUEUE_DIR="$td/q-awk" bash "$tool" --type Task --draft "$td/awk.md" --sector X 2>&1)"; rc=$?
check "failing node exits 2" "$rc" 2
has "failing node says the draft was not checked" "$out" "not checked"
mkdraft "$td/okn.md"
out="$(PATH="$td/fakebin:$PATH" TICKET_STANDARD_QUEUE_DIR="$td/q-awk" bash "$tool" --type Task --draft "$td/okn.md" --sector X 2>&1)"; rc=$?
check "a complete draft with a failing node still exits 2, never 0" "$rc" 2

q="$td/q-ok"; mkdraft "$td/ok.md"
run Task "$td/ok.md" "$q" --sector X
check "complete Task exits 0" "$rc" 0
check "complete Task parks nothing" "$(qcount "$q")" 0

for t in Story Bug; do
  q="$td/q-$t"; run "$t" "$td/t1.md" "$q" --sector X
  check "$t missing DoD exits 1" "$rc" 1
  check "$t parked" "$(qcount "$q")" 1
done

printf '## Impact\nSomething\n' >"$td/bare.md"
for t in Epic Subtask; do
  q="$td/q-$t"; run "$t" "$td/bare.md" "$q" --sector X
  check "$t without Plan/DoD/Proof exits 0" "$rc" 0
  has "$t warns" "$out" "warn"
  check "$t parks nothing" "$(qcount "$q")" 0
done

q="$td/q-sec"
run Task "$td/ok.md" "$q"
check "no Sector still exits 0" "$rc" 0
has "no Sector warns" "$out" "Sector"
printf 'Sector: Planning & tracking\n' >"$td/sec.md"; cat "$td/ok.md" >>"$td/sec.md"
run Task "$td/sec.md" "$q"
check "Sector line in draft exits 0" "$rc" 0
hasnt "Sector line in draft: no Sector warning" "$out" "Sector"

mkdir "$td/ro"; chmod 500 "$td/ro"
run Task "$td/t1.md" "$td/ro/sub" --sector X
if [ "$(id -u)" -eq 0 ]; then ok "skip read-only dir check as root"
else [ "$rc" -ne 0 ] && ok "unusable queue dir does not exit 0 (rc=$rc)" || bad "unusable queue dir exit 0"; fi
printf 'x' >"$td/file"; run Task "$td/t1.md" "$td/file" --sector X
[ "$rc" -ne 0 ] && ok "queue path that is a file does not exit 0" || bad "queue path file exit 0"

run Nope "$td/ok.md" "$td/q-u"; check "bad --type exits 2" "$rc" 2
run Task "$td/missing.md" "$td/q-u"; check "missing draft exits 2" "$rc" 2

q="$td/q-nc"; mkdraft "$td/nc.md"
run Task "$td/nc.md" "$q" --sector X; check "control complete exits 0" "$rc" 0
mkdraft "$td/nc2.md" Proof; printf '## Proof\n\n' >>"$td/nc2.md"
run Task "$td/nc2.md" "$q" --sector X; check "control emptied Proof exits 1" "$rc" 1

q="$td/q-fence"; fn=$'\x60\x60\x60'
mkdraft "$td/f1.md" Proof "Agent detail"; printf '## Proof\n%sbash\n# run the checker\nbash tool.sh --type Task\n%s\n\n## Agent detail\nx\n' "$fn" "$fn" >>"$td/f1.md"
run Task "$td/f1.md" "$q" --sector X; check "fenced Proof with # comment exits 0" "$rc" 0
mkdraft "$td/f2.md" Proof "Agent detail"; printf '## Proof\n\n    # run the checker\n    bash tool.sh --type Task\n\n## Agent detail\nx\n' >>"$td/f2.md"
run Task "$td/f2.md" "$q" --sector X; check "indented-code Proof with # comment exits 0" "$rc" 0
mkdraft "$td/f3.md" Proof "Agent detail"; printf '## Proof\n~~~\n## Plan\nbash tool.sh\n~~~\n\n## Agent detail\nx\n' >>"$td/f3.md"
run Task "$td/f3.md" "$q" --sector X; check "~~~ fence with ## heading line exits 0" "$rc" 0
mkdraft "$td/f4.md" Proof; printf '## Proof\n%s\n%s\n' "$fn" "$fn" >>"$td/f4.md"
run Task "$td/f4.md" "$q" --sector X; check "empty fence pair Proof exits 1" "$rc" 1
mkdraft "$td/f7.md" Proof "Agent detail"; printf '## Proof\n%s\n~~~\n# note\n## Plan\nbash tool.sh\n%s\n\n## Agent detail\nx\n' "$fn" "$fn" >>"$td/f7.md"
run Task "$td/f7.md" "$q" --sector X; check "~~~ inside a backtick fence does not close it" "$rc" 0
mkdraft "$td/f9.md" Plan Proof; printf '## Proof\n    %s\n    cmd\n\n## Plan\n1. step\n' "$fn" >>"$td/f9.md"
run Task "$td/f9.md" "$q" --sector X; check "indented fence-looking line opens no fence" "$rc" 0
mkdraft "$td/f8.md" Proof "Agent detail"; bt="${fn%??}"; printf '## Proof\n%s%s\n%s\n# note\n## Plan\nbash tool.sh\n%s%s\n\n## Agent detail\nx\n' "$fn" "$bt" "$fn" "$fn" "$bt" >>"$td/f8.md"
run Task "$td/f8.md" "$q" --sector X; check "triple fence inside a four-backtick fence does not close it" "$rc" 0
mkdraft "$td/f5.md" Proof "Agent detail"; printf '## Proof\n\n## Agent detail\nx\n' >>"$td/f5.md"
run Task "$td/f5.md" "$q" --sector X; check "heading-only Proof exits 1" "$rc" 1
mkdraft "$td/f6.md" Plan Proof; printf '## Proof\n%s\ncmd\n%s\n## Plan\n\n' "$fn" "$fn" >>"$td/f6.md"
run Task "$td/f6.md" "$q" --sector X; check "empty Plan after fence still ends Proof, exits 1" "$rc" 1
has "empty Plan named" "$out" "Plan"

q="$td/q-metric"
mkdraft "$td/m1.md"; printf 'Labels: audit-6022, ci-red\n' >>"$td/m1.md"
run Task "$td/m1.md" "$q" --sector X
check "CI-labelled draft with no Metric exits 1" "$rc" 1
has "names Metric" "$out" "Metric"
check "metric-less draft is parked" "$(qcount "$q")" 1
mkdraft "$td/m2.md"; printf 'Labels: Guard\nMetric: TBD\n' >>"$td/m2.md"
run Task "$td/m2.md" "$q" --sector X; check "placeholder Metric exits 1" "$rc" 1
mkdraft "$td/m3.md"; printf 'Labels: stability\nMetric: red_main_count falls from 2 to 0\n' >>"$td/m3.md"
run Task "$td/m3.md" "$q" --sector X; check "named Metric exits 0" "$rc" 0
mkdraft "$td/m4.md"; printf 'Labels: operator-directed, theme-ship-loop-gates\n' >>"$td/m4.md"
run Task "$td/m4.md" "$q" --sector X; check "unrelated labels need no Metric" "$rc" 0
mkdraft "$td/m5.md"; printf 'Labels: ci\n' >>"$td/m5.md"
run Epic "$td/m5.md" "$q" --sector X; check "Epic without Metric only warns" "$rc" 0
has "Epic warns about Metric" "$out" "Metric"
mkdraft "$td/m6.md"; printf 'Labels: guardrail\n' >>"$td/m6.md"
run Task "$td/m6.md" "$q" --sector X; check "guardrail label without Metric exits 1" "$rc" 1
mkdraft "$td/m7.md"; printf 'Labels: guardrail\n**Metric:** red_main_count falls\n' >>"$td/m7.md"
run Task "$td/m7.md" "$q" --sector X; check "bold **Metric:** is accepted" "$rc" 0
mkdraft "$td/m8.md"; printf 'Labels: ci\n- Metric: queue_wait_p90 falls\n' >>"$td/m8.md"
run Task "$td/m8.md" "$q" --sector X; check "bulleted - Metric: is accepted" "$rc" 0
mkdraft "$td/m9.md"; printf 'Labels: ci\nMETRIC: queue_wait_p90 falls\n' >>"$td/m9.md"
run Task "$td/m9.md" "$q" --sector X; check "upper-case METRIC: is accepted" "$rc" 0
mkdraft "$td/m10.md"; printf 'Labels: ci\n- **metric:** TBD\n' >>"$td/m10.md"
run Task "$td/m10.md" "$q" --sector X; check "bulleted bold placeholder Metric exits 1" "$rc" 1

q="$td/q-edges"
edraft(){ mkdraft "$1" Plan; printf '## Plan\n%s\n' "$2" >>"$1"; }
edraft "$td/e1.md" '1. Land ACME-100 first.
2. Then ACME-101.'
run Task "$td/e1.md" "$q" --sector X
check "multi-ticket Plan with no Edges line exits 1" "$rc" 1
has "refusal names the Edges line" "$out" "Edges:"
check "edge-less multi-ticket draft is parked" "$(qcount "$q")" 1
cp "$td/e1.md" "$td/e2.md"; printf 'Edges: ACME-100 blocks ACME-101 (hard)\n' >>"$td/e2.md"
run Task "$td/e2.md" "$q" --sector X; check "multi-ticket Plan with an Edges line exits 0" "$rc" 0
cp "$td/e1.md" "$td/e3.md"; printf 'Edges: none\n' >>"$td/e3.md"
run Task "$td/e3.md" "$q" --sector X; check "multi-ticket Plan with Edges: none exits 0" "$rc" 0
cp "$td/e1.md" "$td/e4.md"; printf '%s\n' '- **Edges:** ACME-101 soft-blocked by ACME-100' >>"$td/e4.md"
run Task "$td/e4.md" "$q" --sector X; check "bulleted bold Edges line exits 0" "$rc" 0
cp "$td/e1.md" "$td/e5.md"; printf 'Edges: TBD\n' >>"$td/e5.md"
run Task "$td/e5.md" "$q" --sector X; check "placeholder Edges line exits 1" "$rc" 1
edraft "$td/e6.md" '1. Fix ACME-100 and add a row for it.
2. Re-run ACME-100 afterwards.'
run Task "$td/e6.md" "$q" --sector X; check "single-ticket Plan needs no Edges line" "$rc" 0
edraft "$td/e7.md" '1. Read the UTF-8 notes, then run it.'
run Task "$td/e7.md" "$q" --sector X; check "Plan with no ticket key needs no Edges line" "$rc" 0
mkdraft "$td/e8.md"; printf 'ACME-100 and ACME-101 are named outside the Plan.\n' >>"$td/e8.md"
run Task "$td/e8.md" "$q" --sector X; check "keys outside the Plan need no Edges line" "$rc" 0
edraft "$td/e9.md" $'1. Land ACME-100 first.\n### Follow-up\n2. Then ACME-101.'
run Task "$td/e9.md" "$q" --sector X; check "keys under Plan subheadings still need Edges" "$rc" 1
printf '%s\n' 'Edges: ACME-100 blocks ACME-101 (hard)' >>"$td/e9.md"
run Task "$td/e9.md" "$q" --sector X; check "subheaded multi-ticket Plan with Edges exits 0" "$rc" 0
cp "$td/e1.md" "$td/e10.md"; printf '%s\n' '```text' 'Edges: none' '```' >>"$td/e10.md"
run Task "$td/e10.md" "$q" --sector X; check "Edges: none inside a fenced example does not count" "$rc" 1
printf '%s\n' 'Edges: ACME-100 blocks ACME-101 (hard)' >>"$td/e10.md"
run Task "$td/e10.md" "$q" --sector X; check "real Edges line after a fenced example counts" "$rc" 0
cp "$td/e1.md" "$td/e11.md"; printf '%s\n' '````text' '```' 'Edges: none' '```' '````' >>"$td/e11.md"
run Task "$td/e11.md" "$q" --sector X; check "Edges: none inside a longer fence holding a shorter one does not count" "$rc" 1
edraft "$td/e12.md" $'### Step one\n1. Land ACME-100 first.\n### Step two\n2. Then ACME-101.'
printf '%s\n' 'Edges: ACME-100 blocks ACME-101 (hard)' >>"$td/e12.md"
run Task "$td/e12.md" "$q" --sector X; check "Plan whose whole body sits under subheadings passes with Edges" "$rc" 0
edraft "$td/e13.md" $'### First, ABC-100\n1. Land this one first.\n### Then, ABC-101\n2. Then this one.'
run Task "$td/e13.md" "$q" --sector X; check "ticket keys in Plan subheadings count" "$rc" 1
printf '%s\n' 'Edges: none' >>"$td/e13.md"
run Task "$td/e13.md" "$q" --sector X; check "keyed Plan subheadings pass with Edges" "$rc" 0
run Epic "$td/e1.md" "$q" --sector X; check "Epic without Edges only warns" "$rc" 0
has "Epic warns about Edges" "$out" "Edges:"
edraft "$td/e14.md" '1. Land ACME-100 first.
**Step two**
2. Then ACME-101.'
run Task "$td/e14.md" "$q" --sector X; check "a bold pseudo-subheading keeps Plan scope, so its keys still need Edges" "$rc" 1
cp "$td/e1.md" "$td/e15.md"; printf '## Edges\nACME-100 blocks ACME-101 (soft)\n' >>"$td/e15.md"
run Task "$td/e15.md" "$q" --sector X; check "a heading-style Edges with a real value exits 0" "$rc" 0
cp "$td/e1.md" "$td/e16.md"; printf 'Edges:\nACME-100 blocks ACME-101 (hard)\n' >>"$td/e16.md"
run Task "$td/e16.md" "$q" --sector X; check "an Edges value on the next line exits 0" "$rc" 0
cp "$td/e1.md" "$td/e17.md"; printf 'Edges: \342\200\246\n' >>"$td/e17.md"
run Task "$td/e17.md" "$q" --sector X; check "a Unicode ellipsis Edges value exits 1" "$rc" 1
cp "$td/e1.md" "$td/e18.md"; printf 'Edges: the first one goes before the second\n' >>"$td/e18.md"
run Task "$td/e18.md" "$q" --sector X; check "an Edges value naming no ticket and not none exits 1" "$rc" 1

q="$td/q-policy"
mkdraft "$td/p1.md" Plan; printf '## Plan\nWrite the checker, then add the tests.\n' >>"$td/p1.md"
run Task "$td/p1.md" "$q" --sector X; check "a prose-only Plan exits 1" "$rc" 1
mkdraft "$td/p2.md" Proof; printf '## Proof\n%sa%s\nRun it.\n' "$fn" '`' >>"$td/p2.md"
run Task "$td/p2.md" "$q" --sector X; check "a backtick fence whose info string has a backtick opens no fence" "$rc" 0
mkdraft "$td/p3.md"
run Task "$td/p3.md" "$q" --sector X --labels ci,standalone; check "--labels ci with no Metric exits 1" "$rc" 1
has "--labels ci names Metric" "$out" "Metric"
run Task "$td/p3.md" "$q" --sector X --labels standalone; check "--labels with no metric family exits 0" "$rc" 0
has "a pass says it checked the body only" "$out" "body check passed"
cp "$td/p3.md" "$td/p4.md"; printf 'Labels: ci\nMetric: red_main_count falls\n' >>"$td/p4.md"
run Task "$td/p4.md" "$q" --sector X --labels guard; check "--labels disagreeing with the draft Labels: line exits 1" "$rc" 1
has "the mismatch is named" "$out" "Labels"
run Task "$td/p4.md" "$q" --sector X --labels ci; check "--labels agreeing with the draft Labels: line exits 0" "$rc" 0
mkdraft "$td/p5.md"; printf 'Labels: ci\n' >>"$td/p5.md"
run Task "$td/p5.md" "$q" --sector X --labels ''; check "an explicitly empty --labels is the empty set: a mismatch, never the draft line's ci" "$rc" 1
hasnt "an empty --labels does not ask for the draft line's Metric" "$out" "Metric"

q="$td/q-voice"
mkdraft "$td/v0.md"; { printf 'The fix is ready in 15 minutes.\n\n'; cat "$td/v0.md"; } >"$td/v1.md"
run Task "$td/v1.md" "$q" --sector X; check "a top line saying ready in 15 minutes is refused" "$rc" 1
has "the refusal names the time estimate" "$out" "time estimate"
{ printf 'The checker refuses a draft whose top line gives a time estimate.\n\n'; cat "$td/v0.md"; } >"$td/v2.md"
run Task "$td/v2.md" "$q" --sector X; check "a clean top line passes the voice check" "$rc" 0
vt="$td/vtree"; mkdir -p "$vt/marketplace/plugins/himmel-ops"; cp -R "$here" "$vt/marketplace/plugins/himmel-ops/scripts"
out="$(cd "$td" && env -u HIMMEL_REPO TICKET_STANDARD_QUEUE_DIR="$q" bash "$vt/marketplace/plugins/himmel-ops/scripts/ticket-standard-check.sh" --type Task --draft "$td/v1.md" --sector X 2>&1)"; rc=$?
check "a copied tree with no voice linter and no HIMMEL_REPO still checks the rest of the draft" "$rc" 0
has "a missing voice linter is named, not silent" "$out" "voice not checked"
mkdir -p "$vt/scripts/lint"; printf 'exit 3\n' >"$vt/scripts/lint/check-operator-voice.sh"
out="$(cd "$td" && env -u HIMMEL_REPO TICKET_STANDARD_QUEUE_DIR="$q" bash "$vt/marketplace/plugins/himmel-ops/scripts/ticket-standard-check.sh" --type Task --draft "$td/v2.md" --sector X 2>&1)"; rc=$?
check "a voice linter that fails to run makes the draft unchecked (exit 2)" "$rc" 2
has "the failed voice run is named" "$out" "operator-voice check could not run"

pcli="$here/ticket-policy-cli.mjs"
printf 'Impact\nx\nDoD\n- the DoD line\nProof\nthe proof line\nAgent detail\nthe detail line\n' >"$td/t1.md"
out="$(node "$pcli" --sections DoD,Proof --draft "$td/t1.md" 2>&1)"; rc=$?
check "T1 --sections without --type exits 0 on plain headings" "$rc" 0
has "T1 plain headings: the DoD text" "$out" '"DoD":"the DoD line'
has "T1 plain headings: the Proof text" "$out" '"Proof":"the proof line'
hasnt "T1 plain headings: no next-section text" "$out" "the detail line"
printf '## Impact\nx\n## DoD\n- the DoD line\n## Proof\nthe proof line\n## Agent detail\nthe detail line\n' >"$td/t2.md"
out="$(node "$pcli" --sections DoD,Proof --draft "$td/t2.md" 2>&1)"; rc=$?
check "T2 --sections exits 0 on ## headings" "$rc" 0
has "T2 ## headings: the DoD text" "$out" '"DoD":"the DoD line'
has "T2 ## headings: the Proof text" "$out" '"Proof":"the proof line'
hasnt "T2 ## headings: no next-section text" "$out" "the detail line"
printf '## Impact\nx\n## DoD\n- the DoD line\n## Agent detail\nthe detail line\n' >"$td/t3.md"
out="$(node "$pcli" --sections DoD,Proof --draft "$td/t3.md" 2>&1)"; rc=$?
check "T3 a draft with no Proof section exits 0" "$rc" 0
has "T3 a missing section is the empty string" "$out" '"Proof":""'

signin(){
  local f="$td/s-$1.md"
  mkdraft "$f" "$1"
  printf '## %s\n%s\n' "$1" "$2" >>"$f"
  run Task "$f" "$q" --sector X
}
warned(){
  signin "$2" "$3"
  check "$1: exits 0" "$rc" 0
  has "$1: warns and quotes the sentence" "$out" "may ask for a sign-in on a test machine: \"$4"
}
quiet(){
  signin "$2" "$3"
  check "$1: exits 0" "$rc" 0
  hasnt "$1: no warning" "$out" "may ask for a sign-in"
}
# shellcheck disable=SC2016
{
warned "S1 a sign-in command for a test VM" Proof 'Run `claude auth login` on the test VM, then the suite.' 'Run'
warned "S2 signing in to Claude on a guest" DoD '- Sign in to Claude on the guest and run the suite.' 'Sign in to Claude'
warned "S3 a sign-in command in a code block" Proof $'On a fresh VM:\n\n```bash\nclaude setup-token\n```' 'claude setup-token'
quiet "S4 a sign-in with no test machine" Proof 'The operator runs claude auth login on the station.'
quiet "S5 a section outside Plan, DoD and Proof" 'Agent detail' 'Today a test VM asks you to run claude auth login.'
warned "S6 a sign-in on a laptop beside a suite on a VM" Proof 'Sign in on your laptop. Run the suite on a test VM.' 'Sign in on your laptop.'
warned "S7 a negation elsewhere in the sentence" Proof 'Run claude auth login on the test VM, then verify the suite does not hang.' 'Run claude auth login'
warned "S8 an old sign-in being described" Proof 'The test VM previously ran claude auth login at startup. Verify it now uses OpenRouter.' 'The test VM previously ran'
f="$td/s-split.md"
mkdraft "$f" Plan Proof
printf '## Plan\n1. Run the suite on a fresh test VM.\n## Proof\nSign in to Claude there before running it.\n' >>"$f"
run Task "$f" "$q" --sector X
check "S9 the machine named in Plan, the sign-in in Proof: exits 0" "$rc" 0
hasnt "S9 the machine named in Plan, the sign-in in Proof: no warning" "$out" "may ask for a sign-in"
warned "S10 sign into" Proof 'Sign into Claude on the test VM' 'Sign into Claude'
warned "S11 a test host" Proof 'On the test host, run claude auth login' 'On the test host'
warned "S13 a bare /login on a test VM" Proof 'On the test VM, enter `/login` in Claude Code.' 'On the test VM'
warned "S14 a test server" Proof 'On the test server, run claude auth login' 'On the test server'
quiet "S15 a guest account is no test machine" Proof 'Log in as a guest on your laptop.'
warned "S16 clauses joined by a semicolon are quoted whole" Proof 'Run claude auth login; then start the suite on the test VM.' 'Run claude auth login; then start the suite on the test VM.'
warned "S17 a sentence with control characters" Proof $'Run claude auth login \e[2K on the test VM.' 'Run claude auth login'
hasnt "S17 no control character reaches the output" "$out" $'\e'
warned "S18 the step is quoted, not the word login before it" Proof 'The login page of the test VM is open. Run claude auth login there.' 'Run claude auth login there.'
}
signin Proof 'Sign in to Claude on the test VM.'
run Epic "$td/s-Proof.md" "$q" --sector X
check "S12 an Epic exits 0" "$rc" 0
has "S12 an Epic warns" "$out" "may ask for a sign-in on a test machine"

[ "$fails" -eq 0 ] && { echo "PASS"; exit 0; } || { echo "FAILED: $fails"; exit 1; }
