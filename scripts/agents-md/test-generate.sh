#!/usr/bin/env bash
# Tests for generate.mjs — the CLAUDE.md -> AGENTS.md generator.
# Bash 3.2-safe. Uses temp fixtures + env path overrides; never WRITES the
# repo's real CLAUDE.md / AGENTS.md. One deliberate exception to fixture
# hermeticity: section 9b READS the real CLAUDE.md as a rewrap-drift guard
# so an unrelated CLAUDE.md edit can legitimately fail it.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GEN="$SCRIPT_DIR/generate.mjs"
PREAMBLE="$SCRIPT_DIR/preamble.md"
DEBRAND="$SCRIPT_DIR/debrand.json"

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }
# Reliable CR detection (this platform's grep cannot match $'\r'): a file has CR
# iff stripping \r changes its byte count.
has_cr() { [ "$(wc -c < "$1")" -ne "$(tr -d '\r' < "$1" | wc -c)" ]; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# run <expected-rc> <description> -- <gen args...>  (env: SRC/TGT honored)
run() {
  local want="$1"; shift
  local desc="$1"; shift
  [ "$1" = "--" ] && shift
  AGENTS_MD_SOURCE="$SRC" AGENTS_MD_TARGET="$TGT" \
  AGENTS_MD_PREAMBLE="$PREAMBLE" AGENTS_MD_DEBRAND="$DEBRAND" \
    node "$GEN" "$@" >"$TMP/out" 2>"$TMP/err"
  local rc=$?
  if [ "$rc" -eq "$want" ]; then ok "$desc (rc=$rc)"; else bad "$desc (rc=$rc, want $want); stderr: $(cat "$TMP/err")"; fi
  return 0
}

# ---- fixtures -------------------------------------------------------------
SRC="$TMP/CLAUDE.md"; TGT="$TMP/AGENTS.md"
cat > "$SRC" <<'EOF'
# Fixture Rules

A live URL → `WebFetch` directly. Use judgement on trivial tasks.
EOF

# ---- 1. write: ladder before body, LF-only, debrand applied --------------
run 0 "write succeeds on small fixture" -- --write
out="$(cat "$TGT")"
case "$out" in
  "# AGENTS.md — himmel rules"*) ok "output starts with preamble title";;
  *) bad "output starts with preamble title";;
esac
prec_pos=$(grep -n "^\*\*Scope:\*\*" "$TGT" | head -1 | cut -d: -f1)
body_pos=$(grep -n "^# Fixture Rules" "$TGT" | head -1 | cut -d: -f1)
if [ -n "$prec_pos" ] && [ -n "$body_pos" ] && [ "$prec_pos" -lt "$body_pos" ]; then
  ok "scope rules appear before CLAUDE.md body"
else bad "scope rules appear before CLAUDE.md body (scope=$prec_pos body=$body_pos)"; fi
if grep -q "Your chief is the chief, lane chief or sub-chief your brief names" "$TGT"; then
  ok "scope names the brief's chief, lane chief or sub-chief as the chief"
else bad "scope names the brief's chief, lane chief or sub-chief as the chief"; fi
if grep -q "your brief or the user's instructions win" "$TGT"; then
  ok "scope puts the brief alongside the user's instructions at tier 1"
else bad "scope puts the brief alongside the user's instructions at tier 1"; fi
if grep -q "Without a brief, get user authorization before external writes" "$TGT"; then
  ok "scope preserves user authorization for unbriefed external writes"
else bad "scope preserves user authorization for unbriefed external writes"; fi
if grep -q "blast radius outside the worktree" "$TGT"; then
  bad "scope does not stop agents on every write outside the worktree"
else ok "scope does not stop agents on every write outside the worktree"; fi
if has_cr "$TGT"; then bad "output is LF-only (found CR)"; else ok "output is LF-only"; fi
if grep -q "your web-fetch tool" "$TGT" && ! grep -q "WebFetch" "$TGT"; then
  ok "debrand substitution applied"
else bad "debrand substitution applied"; fi

# ---- 2. check: fresh = 0 --------------------------------------------------
run 0 "check exits 0 when AGENTS.md is fresh" -- --check

# ---- 3. check: stale = 1 (source edited, not regenerated) ----------------
printf '\nAn extra rule line.\n' >> "$SRC"
run 1 "check exits 1 when source edited without regenerating" -- --check
# regenerate to restore fresh state for later tests
run 0 "re-write after edit" -- --write
run 0 "check fresh again after re-write" -- --check

# ---- 4. CRLF-normalized compare (no false positive) ----------------------
# Rewrite the target with genuine CRLF endings; --check must still pass.
# awk reliably interprets the \r\n escapes (sed's \r handling is platform-variable).
awk 'BEGIN{ORS="\r\n"}{print}' "$TGT" > "$TGT.crlf" && mv "$TGT.crlf" "$TGT"
if has_cr "$TGT"; then ok "target now has CRLF endings (setup)"; else bad "CRLF setup failed"; fi
run 0 "check exits 0 despite CRLF target (normalized compare)" -- --check
run 0 "re-write restores LF target" -- --write

# ---- 5. @include rejection = 2 -------------------------------------------
SAVED_SRC="$SRC"; SRC="$TMP/with-include.md"; TGT="$TMP/AGENTS-inc.md"
printf '# Has include\n@RTK.md\nmore\n' > "$SRC"
run 2 "write rejects @include line (cannot-evaluate)" -- --write
run 2 "check rejects @include line (cannot-evaluate)" -- --check
SRC="$SAVED_SRC"; TGT="$TMP/AGENTS.md"

# ---- 6. >32 KiB hard-fail = 2 --------------------------------------------
BIG="$TMP/big.md"; TGTBIG="$TMP/AGENTS-big.md"
{ printf '# Big Rules\n'; head -c 36000 /dev/zero | tr '\0' 'x'; printf '\n'; } > "$BIG"
SAVED_SRC="$SRC"; SAVED_TGT="$TGT"; SRC="$BIG"; TGT="$TGTBIG"
run 2 "write hard-fails when assembled output > 32 KiB" -- --write
SRC="$SAVED_SRC"; TGT="$SAVED_TGT"

# ---- 7. 24-32 KiB warn band (exit 0 + stderr warning) --------------------
WARN="$TMP/warn.md"; TGTWARN="$TMP/AGENTS-warn.md"
{ printf '# Warn Rules\n'; head -c 25000 /dev/zero | tr '\0' 'y'; printf '\n'; } > "$WARN"
SAVED_SRC="$SRC"; SAVED_TGT="$TGT"; SRC="$WARN"; TGT="$TGTWARN"
AGENTS_MD_SOURCE="$SRC" AGENTS_MD_TARGET="$TGT" AGENTS_MD_PREAMBLE="$PREAMBLE" \
  AGENTS_MD_DEBRAND="$DEBRAND" node "$GEN" --write >"$TMP/out" 2>"$TMP/err"
rc=$?
if [ "$rc" -eq 0 ]; then ok "warn-band write exits 0"; else bad "warn-band write exits 0 (rc=$rc)"; fi
if grep -qi "warn" "$TMP/err"; then ok "warn-band emits stderr warning"; else bad "warn-band emits stderr warning"; fi
SRC="$SAVED_SRC"; TGT="$SAVED_TGT"

# ---- 8. idempotency -------------------------------------------------------
run 0 "idempotency write #1" -- --write
cp "$TGT" "$TMP/first"
run 0 "idempotency write #2" -- --write
if cmp -s "$TMP/first" "$TGT"; then ok "two writes are byte-identical"; else bad "two writes are byte-identical"; fi

OMT="$TMP/omit.md"; TGTOMT="$TMP/AGENTS-omit.md"
cat > "$OMT" <<'EOF2'
# Fixture Rules

## RULES

### Claude invocation billing
Subscription `claude -p` draws the same budget.

### Subagent policy
An Opus parent spawns a Fable child. haiku is a leaf.

### Retrieval routing
Keep this line.
Send each search as its own tool call, with no other call in the same response.
Keep this too.

````text
```
### graphify
```
### Subagent policy
````
Fence survivor.

## graphify

Run graphify things.
EOF2
SAVED_SRC="$SRC"; SAVED_TGT="$TGT"; SRC="$OMT"; TGT="$TGTOMT"
run 0 "omission fixture write succeeds" -- --write
if grep -qE 'claude -p|Fable|Opus|haiku|Send each search|Run graphify things' "$TGT"; then bad "Claude-only sections and lines are omitted"
else ok "Claude-only sections and lines are omitted"; fi
if grep -q 'Keep this line.' "$TGT" && grep -q 'Keep this too.' "$TGT"; then ok "neighbouring lines survive the omission"
else bad "neighbouring lines survive the omission"; fi
if grep -q 'spawn_agent' "$TGT" && grep -q 'invoke_subagent' "$TGT" && grep -q 'delegate_task' "$TGT"; then ok "portable delegation block replaces the subagent policy"
else bad "portable delegation block replaces the subagent policy"; fi
if grep -q 'Fence survivor.' "$TGT"; then ok "a heading inside a fenced example does not open an omission"
else bad "a heading inside a fenced example does not open an omission"; fi
run 0 "omission fixture check is deterministic" -- --check
SRC="$SAVED_SRC"; TGT="$SAVED_TGT"

# b) real-CLAUDE.md leak check: after generation, no identity-claiming Fable
# text may survive outside HTML comments (FABLE-WINDOW provenance comments are
# documentary and allowed). This is the guard that catches a CLAUDE.md rewrap
# silently breaking the newline-embedded debrand entries. Reads the repo's
# real CLAUDE.md; writes only to a temp target.
strip_html_comments() {   # <in> <out>
  # Two-pass on purpose: a bare sed RANGE ('/<!--/,/-->/d') treats a
  # SINGLE-LINE '<!-- ... -->' as an unterminated range START (addr2 is only
  # tested from the NEXT line) and deletes everything to the next '-->' or
  # EOF — the preamble's single-line comments would swallow the whole body
  # and make the leak check vacuously pass. So: drop inline comment spans
  # first, then range-drop the remaining true multi-line blocks.
  sed 's/<!--.*-->//g' "$1" | sed '/<!--/,/-->/d' > "$2"
}
REAL_SRC="$SCRIPT_DIR/../../CLAUDE.md"; TGTREAL="$TMP/AGENTS-real.md"
if [ -f "$REAL_SRC" ]; then
  SAVED_SRC="$SRC"; SAVED_TGT="$TGT"; SRC="$REAL_SRC"; TGT="$TGTREAL"
  run 0 "real-CLAUDE.md write succeeds" -- --write
  stripped="$TMP/real-stripped.md"
  strip_html_comments "$TGTREAL" "$stripped"
  # Guard the guard: the strip must not have eaten the body (a regression back
  # to the vacuous strip would silently green-light every leak).
  if grep -q 'Git workflow' "$stripped"; then
    ok "comment-strip preserves the body (leak check is non-vacuous)"
  else bad "comment-strip preserves the body (leak check is non-vacuous)"; fi
  leaks="$(grep -n 'Fable' "$stripped" || true)"
  if [ -z "$leaks" ]; then
    ok "no Fable text outside comments (real CLAUDE.md)"
  else bad "no Fable text outside comments (real CLAUDE.md): $leaks"; fi
  SRC="$SAVED_SRC"; TGT="$SAVED_TGT"
fi


# ---- 10. debrand coverage enforcement ------------------------
# Coverage is OPT-IN (AGENTS_MD_ENFORCE_COVERAGE=1) and enforced by the
# dedicated gate scripts/hooks/check-debrand-coverage.sh. It must fire on ANY
# source the gate hands it — including a staged temp copy, which is what
# check-agents-md-fresh.sh generates from. Keying enforcement on "SOURCE looks
# like the canonical CLAUDE.md" would leave it dead in exactly that path.
COVSRC="$TMP/staged-copy/CLAUDE.md"; mkdir -p "$TMP/staged-copy"
# A source containing NONE of the live debrand phrases -> every live rule orphaned.
printf '# Staged copy\n\nNo branded phrases here at all.\n' > "$COVSRC"
AGENTS_MD_ENFORCE_COVERAGE=1 \
AGENTS_MD_SOURCE="$COVSRC" AGENTS_MD_TARGET="$TMP/AGENTS-cov.md" \
  AGENTS_MD_PREAMBLE="$PREAMBLE" AGENTS_MD_DEBRAND="$SCRIPT_DIR/debrand.json" \
  node "$GEN" --write >"$TMP/out" 2>"$TMP/err"
covrc=$?
if [ "$covrc" -eq 2 ]; then
  ok "coverage fires on a staged temp copy when enforced (rc=2)"
else bad "coverage fires on a staged temp copy when enforced (rc=$covrc, want 2); stderr: $(cat "$TMP/err")"; fi
if grep -q 'no longer match' "$TMP/err"; then
  ok "coverage error names the dead rules"
else bad "coverage error names the dead rules"; fi
# Without the opt-in, the same partial source must generate cleanly — that is
# what keeps the freshness hook and both fixture suites working.
AGENTS_MD_SOURCE="$COVSRC" AGENTS_MD_TARGET="$TMP/AGENTS-cov.md" \
  AGENTS_MD_PREAMBLE="$PREAMBLE" AGENTS_MD_DEBRAND="$SCRIPT_DIR/debrand.json" \
  node "$GEN" --write >"$TMP/out" 2>"$TMP/err"
nooptrc=$?
if [ "$nooptrc" -eq 0 ]; then ok "partial source generates cleanly without the opt-in"
else bad "partial source generates cleanly without the opt-in (rc=$nooptrc); stderr: $(cat "$TMP/err")"; fi
# The real CLAUDE.md must PASS coverage — this is the live-repo assertion.
AGENTS_MD_ENFORCE_COVERAGE=1 \
AGENTS_MD_SOURCE="$SCRIPT_DIR/../../CLAUDE.md" AGENTS_MD_TARGET="$TMP/AGENTS-live.md" \
  AGENTS_MD_PREAMBLE="$PREAMBLE" AGENTS_MD_DEBRAND="$SCRIPT_DIR/debrand.json" \
  node "$GEN" --write >"$TMP/out" 2>"$TMP/err"
livercv=$?
if [ "$livercv" -eq 0 ]; then ok "live CLAUDE.md passes debrand coverage"
else bad "live CLAUDE.md passes debrand coverage (rc=$livercv); stderr: $(cat "$TMP/err")"; fi
# Malformed entries must be FATAL, not skipped.
# A skipped entry never reaches the orphan calculation, so a one-character schema
# typo would silently disable a live rule while both gates stayed green. Each
# case is checked WITHOUT the coverage opt-in, proving the guard is unconditional.
malformed_case() {
  local desc="$1" json="$2" want="$3"
  local f="$TMP/debrand-malformed.json"
  printf '%s\n' "$json" > "$f"
  AGENTS_MD_SOURCE="$COVSRC" AGENTS_MD_TARGET="$TMP/AGENTS-cov.md" \
    AGENTS_MD_PREAMBLE="$PREAMBLE" AGENTS_MD_DEBRAND="$f" \
    node "$GEN" --write >"$TMP/out" 2>"$TMP/err"
  local mrc=$?
  if [ "$mrc" -eq "$want" ]; then ok "$desc"
  else bad "$desc (rc=$mrc, want $want)"; fi
}
malformed_case "missing 'from' is fatal"      '[{"to":"x"}]'                       2
malformed_case "empty 'from' is fatal"        '[{"from":"","to":"x"}]'             2
malformed_case "non-string 'from' is fatal"   '[{"from":123,"to":"x"}]'            2
malformed_case "missing 'to' is fatal"        '[{"from":"spawns a Fable child"}]'  2
malformed_case "null 'to' is fatal"           '[{"from":"a","to":null}]'           2
malformed_case "same 'from' and 'to' is fatal" '[{"from":"a","to":"a"}]'            2
malformed_case "duplicate 'from' is fatal"    '[{"from":"duplicate-phrase","to":"x"},{"from":"duplicate-phrase","to":"y"}]' 2
malformed_case "an earlier overlapping rule cannot consume a live source" '[{"from":"branded phrases","to":"neutral text"},{"from":"branded","to":"generic"}]' 2
malformed_case "non-array table is fatal"     '{"from":"a","to":"b"}'              2

# A dormant rule with no note is rejected — independent of the coverage opt-in.
NONOTE="$TMP/debrand-nonote.json"
printf '[{"from":"zzz-absent-phrase","to":"x","dormant":true}]\n' > "$NONOTE"
AGENTS_MD_SOURCE="$COVSRC" AGENTS_MD_TARGET="$TMP/AGENTS-cov.md" \
  AGENTS_MD_PREAMBLE="$PREAMBLE" AGENTS_MD_DEBRAND="$NONOTE" \
  node "$GEN" --write >"$TMP/out" 2>"$TMP/err"
nonotercv=$?
if [ "$nonotercv" -eq 2 ]; then ok "dormant rule without a note is rejected"
else bad "dormant rule without a note is rejected (rc=$nonotercv)"; fi

# ---- 11. Astra-facing preamble elements survive the render ---
# The RED control for the GPT-6 Astra prompting changes: these three elements
# live ONLY in preamble.md (they are addressed to non-Claude harnesses, so
# CLAUDE.md is deliberately not their source), and AGENTS.md is the file a
# codex/hermes lane actually reads. Rendering the REAL preamble over the small
# fixture source proves each element reaches the generated file rather than
# being dropped by the ladder assembly, the rewrap, or a debrand rule. Every
# assertion below fails on a preamble lacking them — that is the point.
run 0 "re-write before the Astra-element assertions" -- --write
astra_has() {
  local desc="$1" pat="$2"
  if grep -qF "$pat" "$TGT"; then ok "$desc"
  else bad "$desc — not found in the generated AGENTS.md"; fi
}
astra_has "read-what-the-task-needs scoping reaches AGENTS.md" \
  "read what the task needs, not the repo"
astra_has "standing test-suite permission reaches AGENTS.md" \
  "bash scripts/quiet-run.sh suite -- bash <suite>"
astra_has "the approval carve-out survives beside that permission" \
  "Follow a hook's named replacement; otherwise stop on a hook or gate denial"
astra_has "testing calibration reaches AGENTS.md" \
  "Do not repeat checks whose inputs are unchanged"

gemini_repo="$TMP/gemini-repo"
mkdir -p "$gemini_repo/scripts/agents-md"
cp "$GEN" "$gemini_repo/scripts/agents-md/generate.mjs"
git -C "$gemini_repo" init -q
SAVED_GEN="$GEN"; GEN="$gemini_repo/scripts/agents-md/generate.mjs"
run 0 "Gemini clean fixture write succeeds" -- --write
run 0 "Gemini clean fixture check succeeds" -- --check
printf '# Duplicate instructions\n' > "$gemini_repo/GEMINI.md"
run 0 "untracked root GEMINI.md does not block check" -- --check
git -C "$gemini_repo" add GEMINI.md
run 2 "tracked root GEMINI.md refuses check" -- --check
if grep -q 'GEMINI.md' "$TMP/err"; then ok "duplicate gate identifies GEMINI.md"
else bad "duplicate gate identifies GEMINI.md"; fi
mkdir -p "$TMP/failed-git"
printf '#!/bin/sh\nexit 128\n' > "$TMP/failed-git/git"
chmod +x "$TMP/failed-git/git"
PATH="$TMP/failed-git:$PATH" run 2 "check refuses when tracked-root inventory cannot be read" -- --check
GEN="$SAVED_GEN"

printf '' > "$TMP/empty-preamble.md"
head -c 23999 /dev/zero | tr '\0' 'x' > "$TMP/decimal-budget.md"
AGENTS_MD_SOURCE="$TMP/decimal-budget.md" AGENTS_MD_TARGET="$TMP/decimal-agents.md" \
  AGENTS_MD_PREAMBLE="$TMP/empty-preamble.md" AGENTS_MD_DEBRAND="$DEBRAND" \
  node "$GEN" --write >"$TMP/out" 2>"$TMP/err"
if grep -q '24000 budget' "$TMP/err"; then ok "24002-byte output warns at the 24000-byte budget"
else bad "24002-byte output warns at the 24000-byte budget"; fi

REAL_CLAUDE="$SCRIPT_DIR/../../CLAUDE.md"
BODY12="$TMP/AGENTS-body12.md"
AGENTS_MD_SOURCE="$REAL_CLAUDE" AGENTS_MD_TARGET="$BODY12" \
  AGENTS_MD_PREAMBLE="$TMP/empty-preamble.md" AGENTS_MD_DEBRAND="$DEBRAND" \
  node "$GEN" --write >"$TMP/out" 2>"$TMP/err"
gen12=$?
if [ "$gen12" -eq 0 ] && grep -q 'Git workflow' "$BODY12"; then ok "term check reads a generated body (non-vacuous)"
else bad "term check reads a generated body (rc=$gen12): $(cat "$TMP/err")"; fi
for term in 'WebFetch' 'EDIT_ON_MAIN_OK=1 claude' 'CLAUDE_CODE_MAX_' 'haiku' 'Opus' \
            'himmel-ops:' "\`/lanes\`" "\`/handover\`"; do
  if grep -qF -- "$term" "$BODY12"; then bad "generated body holds the Claude-only term: $term"
  else ok "generated body is free of the Claude-only term: $term"; fi
done

AGENTS12="$TMP/AGENTS-real12.md"
AGENTS_MD_SOURCE="$REAL_CLAUDE" AGENTS_MD_TARGET="$AGENTS12" \
  AGENTS_MD_PREAMBLE="$PREAMBLE" AGENTS_MD_DEBRAND="$DEBRAND" \
  node "$GEN" --write >"$TMP/out" 2>"$TMP/err" || bad "real preamble over real CLAUDE.md generates: $(cat "$TMP/err")"
rulefiles12="$(git -C "$SCRIPT_DIR/../.." ls-files | grep -E '(^|/)_?CLAUDE\.md$' | grep -v '^CLAUDE\.md$' | grep -v '^templates/luna-second-brain/CLAUDE\.md$')" || rulefiles12=""
table12="$(grep '^|' "$AGENTS12")"
missing12=""
while IFS= read -r rf; do
  [ -n "$rf" ] || continue
  grep -qF -- "$rf" <<< "$table12" || missing12="$missing12 $rf"
done <<EOF
$rulefiles12
EOF
if [ -n "$rulefiles12" ] && [ -z "$missing12" ]; then ok "folder table names every nested rule file"
else bad "folder table names every nested rule file (tracked list: ${rulefiles12:-EMPTY}); missing:$missing12"; fi

# The title names only harnesses that load AGENTS.md on a fresh clone: Gemini CLI
# reads GEMINI.md, so a bare Gemini is a false claim; Antigravity is the Gemini surface.
title12="$(grep -m1 '^# AGENTS.md' "$AGENTS12")"
case "$title12" in *"Antigravity (Gemini)"*) ok "title names Antigravity (Gemini)";; *) bad "title names Antigravity (Gemini): $title12";; esac
if grep -qE '(^|[^(])Gemini' <<< "$title12"; then bad "title names a bare Gemini: $title12"
else ok "title never names Gemini CLI as a reader"; fi

REAL_AGENTS="$SCRIPT_DIR/../../AGENTS.md"
real_bytes="$(wc -c < "$REAL_AGENTS" | tr -d ' ')"
if [ "$real_bytes" -lt 5800 ]; then ok "AGENTS.md is under 5800 bytes ($real_bytes)"
else bad "AGENTS.md is under 5800 bytes ($real_bytes)"; fi
if grep -q "edit handover records only through the handover skill" "$REAL_AGENTS"; then
  ok "AGENTS.md distinguishes handover records from brief-named state-repo files"
else bad "AGENTS.md distinguishes handover records from brief-named state-repo files"; fi
for forbidden in 'run-shell-tests.sh' 'Send each search as its own tool call' 'spawns a top-model child' 'claude -p'; do
  if grep -qF -- "$forbidden" "$REAL_AGENTS"; then bad "AGENTS.md holds no: $forbidden"
  else ok "AGENTS.md holds no: $forbidden"; fi
done
if node "$GEN" --check; then ok "generate --check passes on the checked-in AGENTS.md"
else bad "generate --check passes on the checked-in AGENTS.md"; fi

# ---- summary --------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
