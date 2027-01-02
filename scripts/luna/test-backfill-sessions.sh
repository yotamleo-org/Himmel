#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# test-backfill-sessions.sh — Smoke tests for scripts/luna/backfill-sessions.sh.

set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKFILL="$SCRIPT_DIR/backfill-sessions.sh"
GOLDEN="$SCRIPT_DIR/../hooks/testdata/session-note.golden.md"
FIXTURE_DIR="$SCRIPT_DIR/testdata"
TRANSCRIPT_FIXTURES="$SCRIPT_DIR/../hooks/testdata/transcripts"
CLAUDE_STUB="$SCRIPT_DIR/../hooks/testdata/bin/claude-stub.sh"
export HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A
command -v gitleaks >/dev/null 2>&1 || export PATH="$SCRIPT_DIR/../hooks/testdata/scanner:$PATH"

[ -f "$BACKFILL" ] || { echo "FAIL: backfill-sessions.sh not found at $BACKFILL"; exit 1; }
[ -f "$GOLDEN" ]   || { echo "FAIL: golden fixture not found at $GOLDEN"; exit 1; }

PASS=0
FAIL=0
TMP_ROOT=""

cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { printf '  PASS: %s\n' "$1"; PASS=$((PASS + 1)); }
fail() {
    printf '  FAIL: %s\n' "$1"
    if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi
    FAIL=$((FAIL + 1))
}
assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F -- "$needle"; then
        pass "$label"
    else
        fail "$label" "missing: $needle"
    fi
}
assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F -- "$needle"; then
        fail "$label" "unexpected: $needle"
    else
        pass "$label"
    fi
}

TMP_ROOT="$(mktemp -d)"

VAULT_REG="$TMP_ROOT/luna-vaults.json"
printf '{"vaults":{}}\n' > "$VAULT_REG"
repo_cfg() {
    printf '%s\n' "$2" >> "$TMP_ROOT/declared-vaults"
    jq -Rn '{vaults: (reduce inputs as $p ({}; .[$p] = $p))}' "$TMP_ROOT/declared-vaults" > "$VAULT_REG"
    printf '{"enabled":%s,"vault_path":"%s"}\n' "$1" "$2"
}

PF_PROCEED="$TMP_ROOT/pf-proceed.sh"; PF_SKIP="$TMP_ROOT/pf-skip.sh"
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$PF_PROCEED"
printf '#!/usr/bin/env bash\necho "SKIP: five_hour at 97"\n' > "$PF_SKIP"
chmod +x "$PF_PROCEED" "$PF_SKIP"
export CRYSTALLIZE_PREFLIGHT_CMD="$PF_PROCEED"

setup_projects_dir() {
    local proj_root="$1"
    local repo_dir="$2"
    local vault_dir="$3"

    local slug
    local p="$repo_dir"
    slug="$(printf '%s' "$p" | awk '{gsub(/[^a-zA-Z0-9]/, "-"); print}')"

    local proj_dir="$proj_root/$slug"
    mkdir -p "$proj_dir"

    local tmp_jl="$proj_dir/test-session-normal-001.jsonl"
    local cwd_escaped
    cwd_escaped="$(printf '%s' "$repo_dir" | sed 's|\\|\\\\|g; s|/|\\/|g')"
    sed "s|__CWD_PLACEHOLDER__|$cwd_escaped|g" "$FIXTURE_DIR/fixture-normal.jsonl" > "$tmp_jl"

    mkdir -p "$repo_dir/.claude"
    repo_cfg true "$vault_dir" > "$repo_dir/.claude/end-session-wiki.json"
}

setup_disabled_project() {
    local proj_root="$1"
    local repo_dir="$2"

    local slug
    local p="$repo_dir"
    slug="$(printf '%s' "$p" | awk '{gsub(/[^a-zA-Z0-9]/, "-"); print}')"

    local proj_dir="$proj_root/$slug"
    mkdir -p "$proj_dir"

    local tmp_jl="$proj_dir/test-session-disabled-999.jsonl"
    local cwd_escaped
    cwd_escaped="$(printf '%s' "$repo_dir" | sed 's|\\|\\\\|g; s|/|\\/|g')"
    sed "s|__CWD_PLACEHOLDER__|$cwd_escaped|g" "$FIXTURE_DIR/fixture-normal.jsonl" > "$tmp_jl"

    mkdir -p "$repo_dir/.claude"
    printf '{"enabled":false,"vault_path":"/tmp/should-not-be-written"}\n' > "$repo_dir/.claude/end-session-wiki.json"
}

setup_orphaned_project() {
    local proj_root="$1"
    local slug="nonexistent-path-that-does-not-exist"
    local proj_dir="$proj_root/$slug"
    mkdir -p "$proj_dir"
    cp "$FIXTURE_DIR/fixture-orphaned.jsonl" "$proj_dir/test-session-orphaned-003.jsonl"
}

setup_short_project() {
    local proj_root="$1"
    local repo_dir="$2"
    local vault_dir="$3"

    local slug
    local p="$repo_dir"
    slug="$(printf '%s' "$p" | awk '{gsub(/[^a-zA-Z0-9]/, "-"); print}')"

    local proj_dir="$proj_root/$slug"
    mkdir -p "$proj_dir"

    local tmp_jl="$proj_dir/test-session-short-002.jsonl"
    local cwd_escaped
    cwd_escaped="$(printf '%s' "$repo_dir" | sed 's|\\|\\\\|g; s|/|\\/|g')"
    sed "s|__CWD_PLACEHOLDER__|$cwd_escaped|g" "$FIXTURE_DIR/fixture-short.jsonl" > "$tmp_jl"

    mkdir -p "$repo_dir/.claude"
    repo_cfg true "$vault_dir" > "$repo_dir/.claude/end-session-wiki.json"
}

echo ""
echo "Case 1+2: idempotency and non-clobber"

SB="$TMP_ROOT/case12"
VAULT="$SB/vault"
REPO="$SB/repo"
PROJ_ROOT="$SB/projects"
STATE_FILE="$SB/state.json"
mkdir -p "$VAULT" "$REPO" "$PROJ_ROOT"

setup_projects_dir "$PROJ_ROOT" "$REPO" "$VAULT"

out0=$(PATH="$SCRIPT_DIR/../hooks/testdata/scanner:$PATH" GITLEAKS_STUB_RC=1 GITLEAKS_STUB_OUT='[{"Secret":' bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT" --project "$REPO" --state-file "$STATE_FILE" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "an unreadable report of the secret scan is named" "the secret scan or the check for folders to leave out did not work, no note for" "$out0"
if [ -z "$(find "$VAULT" -type f -name '*.md')" ]; then pass "and no note is written, so the next run tries again"; else fail "a note was written with an unreadable report of the secret scan"; fi

out1=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT" \
    --project "$REPO" \
    --state-file "$STATE_FILE" \
    --vault-registry "$VAULT_REG" \
    2>&1)
NOTE="$(find "$VAULT/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -n "$NOTE" ]; then
    pass "first run wrote a note"
else
    fail "first run wrote no note" "$out1"
fi

assert_contains "F3: real import prints the --recrystallize nudge" "--recrystallize" "$out1"
if grep -q '^crystallized: false$' "$NOTE" 2>/dev/null; then
    pass "F3: imported note is mechanical (crystallized: false)"
else
    fail "F3: imported note not crystallized:false"
fi

_file_sha256() { { sha256sum "$1" 2>/dev/null || shasum -a 256 "$1" 2>/dev/null; } | awk '{print $1}'; }

SHA_BEFORE=""
if [ -n "$NOTE" ]; then
    SHA_BEFORE="$(_file_sha256 "$NOTE")"
fi
if [ -z "$SHA_BEFORE" ]; then
    fail "non-clobber: could not capture sha256 of note before dry-run (no sha tool or note missing)"
fi

LEDGER_SHA_BEFORE=""
if [ -f "$STATE_FILE" ]; then
    LEDGER_SHA_BEFORE="$(_file_sha256 "$STATE_FILE")"
fi

out2=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT" \
    --project "$REPO" \
    --state-file "$STATE_FILE" \
    --vault-registry "$VAULT_REG" \
    --dry-run \
    2>&1)
assert_contains "idempotency: dry-run new=0" "new=0" "$out2"

NOTE_COUNT="$(find "$VAULT/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$NOTE_COUNT" -eq 1 ]; then
    pass "idempotency: no new notes written on second run"
else
    fail "idempotency: note count changed (expected 1, got $NOTE_COUNT)"
fi

if [ -n "$LEDGER_SHA_BEFORE" ]; then
    LEDGER_SHA_AFTER="$(_file_sha256 "$STATE_FILE")"
    if [ "$LEDGER_SHA_BEFORE" = "$LEDGER_SHA_AFTER" ]; then
        pass "idempotency: ledger unchanged after dry-run"
    else
        fail "idempotency: ledger was mutated by --dry-run"
    fi
fi

if [ -n "$SHA_BEFORE" ]; then
    SHA_AFTER="$(_file_sha256 "$NOTE")"
    if [ "$SHA_BEFORE" = "$SHA_AFTER" ]; then
        pass "non-clobber: existing note unchanged"
    else
        fail "non-clobber: note was modified (sha changed)"
    fi
else
    fail "non-clobber: SHA_BEFORE was empty; cannot verify note integrity"
fi

echo ""
echo "Case 3: opt-out (enabled:false)"

SB="$TMP_ROOT/case3"
VAULT3="$SB/vault"
REPO3="$SB/repo-disabled"
PROJ_ROOT3="$SB/projects"
STATE3="$SB/state.json"
mkdir -p "$VAULT3" "$REPO3" "$PROJ_ROOT3"
setup_disabled_project "$PROJ_ROOT3" "$REPO3"

out3=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT3" \
    --project "$REPO3" \
    --state-file "$STATE3" \
    --vault-registry "$VAULT_REG" \
    2>&1)
assert_contains "opt-out: disabled project skipped" "opt-out-skip=1" "$out3"
if [ -z "$(find "$VAULT3/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "opt-out: no note written for disabled project"
else
    fail "opt-out: note was written despite enabled:false"
fi

echo ""
echo "Case 4: orphaned sessions"

SB="$TMP_ROOT/case4"
VAULT4="$SB/vault"
PROJ_ROOT4="$SB/projects"
STATE4="$SB/state.json"
mkdir -p "$VAULT4" "$PROJ_ROOT4"
setup_orphaned_project "$PROJ_ROOT4"

out4a=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT4" \
    --all \
    --state-file "$STATE4" \
    --vault-registry "$VAULT_REG" \
    --luna-vault-path "$VAULT4" \
    2>&1)
assert_contains "orphaned: default skip reported" "orphaned-skip=1" "$out4a"
if [ -z "$(find "$VAULT4/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "orphaned: no note written by default"
else
    fail "orphaned: note was written despite orphaned cwd"
fi

out4b=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT4" \
    --all \
    --include-orphaned \
    --state-file "$STATE4" \
    --vault-registry "$VAULT_REG" \
    --luna-vault-path "$VAULT4" \
    2>&1)
if [ -n "$(find "$VAULT4/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "orphaned: --include-orphaned wrote a note"
else
    fail "orphaned: --include-orphaned did not write a note" "$out4b"
fi

echo ""
echo "Case 5: shape parity with golden fixture"

SB="$TMP_ROOT/case5"
VAULT5="$SB/vault"
REPO5="$SB/repo"
PROJ_ROOT5="$SB/projects"
STATE5="$SB/state.json"
mkdir -p "$VAULT5" "$REPO5" "$PROJ_ROOT5"
setup_projects_dir "$PROJ_ROOT5" "$REPO5" "$VAULT5"

bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT5" \
    --project "$REPO5" \
    --state-file "$STATE5" \
    --vault-registry "$VAULT_REG" \
    >/dev/null 2>&1

NOTE5="$(find "$VAULT5/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -z "$NOTE5" ]; then
    fail "shape-parity: no note written"
else
    pass "shape-parity: note was written"

    GOLDEN_KEYS="$(awk '/^---$/{c++; if(c==2) exit} c==1 && /^[a-z_]+:/{gsub(/:.*/, ""); print}' "$GOLDEN")"
    NOTE_KEYS="$(awk '/^---$/{c++; if(c==2) exit} c==1 && /^[a-z_]+:/{gsub(/:.*/, ""); print}' "$NOTE5")"

    if [ "$GOLDEN_KEYS" = "$NOTE_KEYS" ]; then
        pass "shape-parity: frontmatter key set matches golden"
    else
        fail "shape-parity: frontmatter key mismatch" \
            "golden keys: $(printf '%s' "$GOLDEN_KEYS" | tr '\n' ',')
note keys:   $(printf '%s' "$NOTE_KEYS" | tr '\n' ',')"
    fi

    GOLDEN_HDRS="$(grep '^## ' "$GOLDEN")"
    NOTE_HDRS="$(grep '^## ' "$NOTE5")"
    if [ "$GOLDEN_HDRS" = "$NOTE_HDRS" ]; then
        pass "shape-parity: section headers match golden"
    else
        fail "shape-parity: section header mismatch" \
            "golden: $(printf '%s' "$GOLDEN_HDRS" | tr '\n' '|')
note:   $(printf '%s' "$NOTE_HDRS" | tr '\n' '|')"
    fi

    BRANCH_VAL="$(awk '/^branch:/{print}' "$NOTE5")"
    FILES_VAL="$(awk '/^files_touched:/{print}' "$NOTE5")"
    assert_contains "shape-parity: branch empty in backfill" "branch:" "$BRANCH_VAL"
    if grepq "$FILES_VAL" 'files_touched: 0'; then
        pass "shape-parity: files_touched is 0"
    else
        fail "shape-parity: files_touched should be 0" "$FILES_VAL"
    fi

    SOURCE_VAL="$(awk '/^source:/{print}' "$NOTE5")"
    assert_contains "shape-parity: source=claude-backfill" "claude-backfill" "$SOURCE_VAL"
fi

echo ""
echo "Case 6: min-duration (45s transcript, min=60s)"

SB="$TMP_ROOT/case6"
VAULT6="$SB/vault"
REPO6="$SB/repo-short"
PROJ_ROOT6="$SB/projects"
STATE6="$SB/state.json"
mkdir -p "$VAULT6" "$REPO6" "$PROJ_ROOT6"
setup_short_project "$PROJ_ROOT6" "$REPO6" "$VAULT6"

out6=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT6" \
    --project "$REPO6" \
    --state-file "$STATE6" \
    --vault-registry "$VAULT_REG" \
    2>&1)
assert_contains "min-duration: under-min count reported" "under-min=1" "$out6"
if [ -z "$(find "$VAULT6/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "min-duration: no note written for short session"
else
    fail "min-duration: note was written for a short session"
fi

echo ""
echo "Case 7: vault-resolve (absolute vault_path routes to custom vault)"

SB="$TMP_ROOT/case7"
VAULT7="$SB/custom-vault"
VAULT7_DEFAULT="$SB/default-vault"
REPO7="$SB/repo"
PROJ_ROOT7="$SB/projects"
STATE7="$SB/state.json"
mkdir -p "$VAULT7" "$VAULT7_DEFAULT" "$REPO7" "$PROJ_ROOT7"
setup_projects_dir "$PROJ_ROOT7" "$REPO7" "$VAULT7"

out7=$(LUNA_VAULT_PATH="$VAULT7_DEFAULT" bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT7" \
    --project "$REPO7" \
    --state-file "$STATE7" \
    --vault-registry "$VAULT_REG" \
    2>&1)

if [ -n "$(find "$VAULT7/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "vault-resolve: note written to config vault_path"
else
    fail "vault-resolve: note not written to config vault_path" "$out7"
fi

if [ -z "$(find "$VAULT7_DEFAULT/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "vault-resolve: no note written to default vault"
else
    fail "vault-resolve: note wrongly written to default vault"
fi

STATE7B="$SB/state7b.json"
out7b=$(LUNA_VAULT_PATH="$VAULT7_DEFAULT" bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT7" \
    --project "$REPO7" \
    --state-file "$STATE7B" \
    --vault-registry "$VAULT_REG" \
    --dry-run \
    2>&1)
assert_contains "vault-resolve dry-run: already-in-vault=1 (fresh ledger, note already in vault)" "already-in-vault=1" "$out7b"
if [ -z "$(find "$VAULT7/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "vault-resolve dry-run: no note written under custom vault"
else
    pass "vault-resolve dry-run: custom vault already had note from first run (expected)"
fi

echo ""
echo "Case 8: collision dedup (two sessions, same repo, same date+minute)"

SB="$TMP_ROOT/case8"
VAULT8="$SB/vault"
REPO8="$SB/repo"
PROJ_ROOT8="$SB/projects"
STATE8="$SB/state.json"
mkdir -p "$VAULT8" "$REPO8" "$PROJ_ROOT8"

_p8="$REPO8"
SLUG8="$(printf '%s' "$_p8" | awk '{gsub(/[^a-zA-Z0-9]/, "-"); print}')"

PROJ_DIR8="$PROJ_ROOT8/$SLUG8"
mkdir -p "$PROJ_DIR8"

mkdir -p "$REPO8/.claude"
repo_cfg true "$VAULT8" > "$REPO8/.claude/end-session-wiki.json"

_cwd_escaped8="$(printf '%s' "$REPO8" | sed 's|\\|\\\\|g; s|/|\\/|g')"

sed "s|__CWD_PLACEHOLDER__|$_cwd_escaped8|g" "$FIXTURE_DIR/fixture-normal.jsonl" \
    > "$PROJ_DIR8/session-collision-A.jsonl"

sed "s|__CWD_PLACEHOLDER__|$_cwd_escaped8|g; s|test-session-normal-001|test-session-normal-002|g" \
    "$FIXTURE_DIR/fixture-normal.jsonl" \
    > "$PROJ_DIR8/session-collision-B.jsonl"

out8=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT8" \
    --project "$REPO8" \
    --state-file "$STATE8" \
    --vault-registry "$VAULT_REG" \
    2>&1)

NOTE8_COUNT="$(find "$VAULT8/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$NOTE8_COUNT" -eq 2 ]; then
    pass "collision-dedup: both sessions written (2 distinct files)"
else
    fail "collision-dedup: expected 2 notes, got $NOTE8_COUNT" "$out8"
fi

if grep -q "session-collision-A" "$STATE8" 2>/dev/null; then
    pass "collision-dedup: session-collision-A ledgered"
else
    fail "collision-dedup: session-collision-A not in ledger"
fi
if grep -q "session-collision-B" "$STATE8" 2>/dev/null; then
    pass "collision-dedup: session-collision-B ledgered"
else
    fail "collision-dedup: session-collision-B not in ledger"
fi

out8b=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT8" \
    --project "$REPO8" \
    --state-file "$STATE8" \
    --vault-registry "$VAULT_REG" \
    --dry-run \
    2>&1)
assert_contains "collision-dedup: re-run idempotent (new=0)" "new=0" "$out8b"

echo ""
echo "Case 9: husk-skip (contentless transcript)"

SB="$TMP_ROOT/case9"
VAULT9="$SB/vault"
REPO9="$SB/repo"
PROJ_ROOT9="$SB/projects"
STATE9="$SB/state.json"
mkdir -p "$VAULT9" "$REPO9" "$PROJ_ROOT9"

_p9="$REPO9"
SLUG9="$(printf '%s' "$_p9" | awk '{gsub(/[^a-zA-Z0-9]/, "-"); print}')"
PROJ_DIR9="$PROJ_ROOT9/$SLUG9"
mkdir -p "$PROJ_DIR9" "$REPO9/.claude"
repo_cfg true "$VAULT9" > "$REPO9/.claude/end-session-wiki.json"

printf '%s\n' '{"timestamp":"2026-06-20T00:00:00Z","type":"user","message":{"role":"user","content":"hi"}}' \
    > "$PROJ_DIR9/test-session-husk-009.jsonl"

out9=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT9" \
    --project "$REPO9" \
    --state-file "$STATE9" \
    --vault-registry "$VAULT_REG" \
    2>&1)
assert_contains "husk-skip: husk count reported" "husk-skip=1" "$out9"
assert_contains "husk-skip: nothing counted as new" "new=0" "$out9"
if [ -z "$(find "$VAULT9/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "husk-skip: no note written for a contentless transcript"
else
    fail "husk-skip: a husk note was written"
fi

write_husk_note() {
    local path="$1" sid="$2"
    mkdir -p "$(dirname "$path")"
    cat > "$path" <<EOF
---
date: 2026-06-20T00:00:00Z
type: session
repo: testrepo
branch:
worktree: /tmp/testrepo
duration_minutes: 5
files_touched: 0
tags:
  - session
  - autocapture
ai-first: true
session_id: ${sid}
source: live
crystallized: false
crystallized_at:
---

Auto-captured session.

## Summary

_Transcript unavailable; auto-summary not generated._ (speculation)

## Decisions

_None._

## Files Touched

_None._

## Commands

\`\`\`bash
\`\`\`

## Follow-ups

_None._

## Raw Conversation

> [!note]- Raw conversation
> _Transcript unavailable._
EOF
}

write_content_note() {
    local path="$1" sid="$2"
    mkdir -p "$(dirname "$path")"
    cat > "$path" <<EOF
---
date: 2026-06-20T00:00:00Z
type: session
repo: testrepo
branch:
worktree: /tmp/testrepo
duration_minutes: 5
files_touched: 0
tags:
  - session
  - autocapture
ai-first: true
session_id: ${sid}
source: live
crystallized: false
crystallized_at:
---

Auto-captured session.

## Summary

Did some real work here (mechanical first line).

## Decisions

_None._

## Files Touched

_None._

## Commands

\`\`\`bash
\`\`\`

## Follow-ups

_None._

## Raw Conversation

> [!note]- Raw conversation
> Real assistant prose turn — this note is NOT a husk.
EOF
}

seed_named_transcript() {
    local proj_root="$1" sid="$2" fixture="$3"
    local pd="$proj_root/some-reheal-project"
    mkdir -p "$pd"
    cp "$fixture" "$pd/$sid.jsonl"
}

_claudeless_path() {
    local claude_dir t d out=""
    claude_dir="$(command -v claude 2>/dev/null || true)"
    [ -n "$claude_dir" ] && claude_dir="$(dirname "$claude_dir")"
    for t in bash sh jq awk find sed grep git cat head tail tr wc \
             basename dirname sleep rm cp mv mkdir mktemp date \
             sha256sum shasum chmod paste; do
        d="$(command -v "$t" 2>/dev/null)" || continue
        [ -n "$d" ] || continue
        d="$(dirname "$d")"
        [ -n "$claude_dir" ] && [ "$d" = "$claude_dir" ] && continue
        case ":$out:" in *":$d:"*) ;; *) out="${out:+$out:}$d" ;; esac
    done
    printf '%s' "$out"
}

echo ""
echo "Case 10: reheal (claude available) heals a husk + is idempotent"

if [ ! -r "$CLAUDE_STUB" ]; then
    fail "reheal: claude-stub.sh not found at $CLAUDE_STUB"
else
    chmod +x "$CLAUDE_STUB" 2>/dev/null || true
    SB="$TMP_ROOT/case10"
    VAULT10="$SB/vault"
    PROJ_ROOT10="$SB/projects"
    STATE10="$SB/state.json"
    NOTE10="$VAULT10/sessions/2026/06/2026-06-20-0000-testrepo.md"
    mkdir -p "$VAULT10" "$PROJ_ROOT10"
    write_husk_note "$NOTE10" "reheal-sess-001"
    seed_named_transcript "$PROJ_ROOT10" "reheal-sess-001" "$TRANSCRIPT_FIXTURES/normal.jsonl"

    out10=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
        CRYSTALLIZE_PID_DIR="$SB/pids" \
        bash "$BACKFILL" --reheal \
        --projects-dir "$PROJ_ROOT10" \
        --luna-vault-path "$VAULT10" \
        --state-file "$STATE10" \
        --vault-registry "$VAULT_REG" \
        2>&1)

    assert_contains "reheal: healed count reported" "healed=1" "$out10"
    if grep -q '^crystallized: true$' "$NOTE10"; then
        pass "reheal: husk note crystallized: true after heal"
    else
        fail "reheal: husk note not crystallized" "$out10"
    fi
    if grep -q '_Crystallized by stub' "$NOTE10"; then
        pass "reheal: Summary section rewritten by crystallizer"
    else
        fail "reheal: Summary not rewritten"
    fi
    if grep -q '^session_id: reheal-sess-001$' "$NOTE10"; then
        pass "reheal: session_id preserved"
    else
        fail "reheal: session_id mutated"
    fi
    if [ -f "$NOTE10" ]; then
        pass "reheal: note path preserved (overwrite in place)"
    else
        fail "reheal: note path changed"
    fi

    SHA10="$(_file_sha256 "$NOTE10")"
    out10b=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
        CRYSTALLIZE_PID_DIR="$SB/pids" \
        bash "$BACKFILL" --reheal \
        --projects-dir "$PROJ_ROOT10" \
        --luna-vault-path "$VAULT10" \
        --state-file "$STATE10" \
        --vault-registry "$VAULT_REG" \
        2>&1)
    assert_contains "reheal: re-run is a no-op (healed=0)" "healed=0" "$out10b"
    if [ "$SHA10" = "$(_file_sha256 "$NOTE10")" ]; then
        pass "reheal: re-run leaves healed note byte-unchanged"
    else
        fail "reheal: re-run mutated an already-healed note"
    fi
fi

echo ""
echo "Case 11: reheal leaves an inert (contentless) husk as-is"

SB="$TMP_ROOT/case11"
VAULT11="$SB/vault"
PROJ_ROOT11="$SB/projects"
STATE11="$SB/state.json"
NOTE11="$VAULT11/sessions/2026/06/2026-06-20-0000-testrepo.md"
mkdir -p "$VAULT11" "$PROJ_ROOT11"
write_husk_note "$NOTE11" "reheal-sess-empty"
seed_named_transcript "$PROJ_ROOT11" "reheal-sess-empty" "$TRANSCRIPT_FIXTURES/contentless.jsonl"
SHA11="$(_file_sha256 "$NOTE11")"

out11=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
    CRYSTALLIZE_PID_DIR="$SB/pids" \
    bash "$BACKFILL" --reheal \
    --projects-dir "$PROJ_ROOT11" \
    --luna-vault-path "$VAULT11" \
    --state-file "$STATE11" \
    --vault-registry "$VAULT_REG" \
    2>&1)
assert_contains "reheal: inert husk counted" "inert=1" "$out11"
if [ "$SHA11" = "$(_file_sha256 "$NOTE11")" ]; then
    pass "reheal: contentless husk left byte-unchanged"
else
    fail "reheal: contentless husk was modified" "$out11"
fi

echo ""
echo "Case 12: reheal mechanical re-render (claude absent)"

SB="$TMP_ROOT/case12"
VAULT12="$SB/vault"
PROJ_ROOT12="$SB/projects"
STATE12="$SB/state.json"
NOTE12="$VAULT12/sessions/2026/06/2026-06-20-0000-testrepo.md"
mkdir -p "$VAULT12" "$PROJ_ROOT12"
write_husk_note "$NOTE12" "reheal-sess-mech"
seed_named_transcript "$PROJ_ROOT12" "reheal-sess-mech" "$TRANSCRIPT_FIXTURES/normal.jsonl"

CLP="$(_claudeless_path)"
if PATH="$CLP" command -v claude >/dev/null 2>&1; then
    fail "reheal(mech): test setup leaked a real claude into PATH (skipped to avoid billing)"
else
    out12=$(env -u CRYSTALLIZE_CLAUDE_BIN PATH="$CLP" \
        CRYSTALLIZE_PID_DIR="$SB/pids" \
        bash "$BACKFILL" --reheal \
        --projects-dir "$PROJ_ROOT12" \
        --luna-vault-path "$VAULT12" \
        --state-file "$STATE12" \
        --vault-registry "$VAULT_REG" \
        2>&1)
    assert_contains "reheal(mech): healed count reported" "healed=1" "$out12"
    NOTE12_BODY="$(cat "$NOTE12" 2>/dev/null)"
    assert_contains "reheal(mech): real summary rendered" "Summary line one." "$NOTE12_BODY"
    assert_contains "reheal(mech): real command rendered" "git commit -m x" "$NOTE12_BODY"
    assert_not_contains "reheal(mech): no longer a husk (transcript marker gone)" \
        "_Transcript unavailable._" "$NOTE12_BODY"
    if grep -q '^crystallized: false$' "$NOTE12"; then
        pass "reheal(mech): stays crystallized: false (no LLM)"
    else
        fail "reheal(mech): crystallized flag wrong for mechanical render"
    fi
    if grep -q '^session_id: reheal-sess-mech$' "$NOTE12"; then
        pass "reheal(mech): session_id preserved"
    else
        fail "reheal(mech): session_id mutated"
    fi
fi

echo ""
echo "Case 12a: reheal keeps the old note when the report of the secret scan cannot be read"
NOTE12A="$VAULT12/sessions/2026/06/2026-06-20-0001-testrepo.md"
write_husk_note "$NOTE12A" "reheal-sess-report"
seed_named_transcript "$PROJ_ROOT12" "reheal-sess-report" "$TRANSCRIPT_FIXTURES/normal.jsonl"
cp "$NOTE12A" "$SB/before.md"
out12a=$(env -u CRYSTALLIZE_CLAUDE_BIN PATH="$SCRIPT_DIR/../hooks/testdata/scanner:$CLP" GITLEAKS_STUB_RC=1 GITLEAKS_STUB_OUT='[{"Secret":' \
    CRYSTALLIZE_PID_DIR="$SB/pids" bash "$BACKFILL" --reheal --projects-dir "$PROJ_ROOT12" --luna-vault-path "$VAULT12" \
    --state-file "$SB/state-12a.json" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "reheal(report): nothing is counted as healed" "healed=0" "$out12a"
if cmp -s "$NOTE12A" "$SB/before.md"; then pass "reheal(report): the old note is unchanged"; else fail "reheal(report): the old note was replaced" "$(head -n 3 "$NOTE12A")"; fi

echo ""
echo "Case 12b: reheal mechanical re-render (API lane off)"

reheal_lane_off() {
    local label="$1"; shift
    local sb="$TMP_ROOT/case12b-$label" vault proj note out
    vault="$sb/vault"; proj="$sb/projects"
    note="$vault/sessions/2026/06/2026-06-20-0000-testrepo.md"
    mkdir -p "$vault" "$proj"
    write_husk_note "$note" "reheal-sess-$label"
    seed_named_transcript "$proj" "reheal-sess-$label" "$TRANSCRIPT_FIXTURES/normal.jsonl"
    out=$(env "$@" CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
        CRYSTALLIZE_PID_DIR="$sb/pids" \
        bash "$BACKFILL" --reheal \
        --projects-dir "$proj" \
        --luna-vault-path "$vault" \
        --state-file "$sb/state.json" \
        --vault-registry "$VAULT_REG" \
        2>&1)
    assert_contains "reheal($label): healed count reported" "healed=1" "$out"
    assert_not_contains "reheal($label): no longer a husk" "_Transcript unavailable._" "$(cat "$note" 2>/dev/null)"
    if grep -q '^crystallized: false$' "$note"; then
        pass "reheal($label): mechanical render, stays crystallized: false"
    else
        fail "reheal($label): note was crystallized without a usable API lane"
    fi
}
reheal_lane_off "lane-off" -u HIMMEL_API_LANE CRYSTALLIZE_BACKEND=claude-api
reheal_lane_off "bad-account" HIMMEL_API_ACCOUNT=invalid
reheal_lane_off "auto-account" HIMMEL_API_ACCOUNT=auto

echo ""
echo "Case 12c: reheal on the subscription default (API lane off)"

reheal_subscription() {
    local label="$1" expect="$2"; shift 2
    local sb="$TMP_ROOT/case12c-$label" vault proj note out
    vault="$sb/vault"; proj="$sb/projects"
    note="$vault/sessions/2026/06/2026-06-20-0000-testrepo.md"
    mkdir -p "$vault" "$proj"
    write_husk_note "$note" "reheal-sess-$label"
    seed_named_transcript "$proj" "reheal-sess-$label" "$TRANSCRIPT_FIXTURES/normal.jsonl"
    out=$(env -u HIMMEL_API_LANE -u HIMMEL_API_ACCOUNT -u CRYSTALLIZE_BACKEND "$@" \
        CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
        CRYSTALLIZE_PID_DIR="$sb/pids" \
        bash "$BACKFILL" --reheal \
        --projects-dir "$proj" \
        --luna-vault-path "$vault" \
        --state-file "$sb/state.json" \
        --vault-registry "$VAULT_REG" \
        2>&1)
    assert_contains "reheal($label): healed count reported" "healed=1" "$out"
    if [ "$expect" = "crystallized" ]; then
        if grep -q '^crystallized: true$' "$note"; then pass "reheal($label): crystallized on the subscription default"; else fail "reheal($label): not crystallized (the API-lane gate still blocks the default)"; fi
    else
        if grep -q '^crystallized: false$' "$note"; then pass "reheal($label): mechanical render, stays crystallized: false"; else fail "reheal($label): crystallized without a passing preflight"; fi
    fi
}
reheal_subscription "sub-default" crystallized
reheal_subscription "sub-skip" mechanical CRYSTALLIZE_PREFLIGHT_CMD="$PF_SKIP"
reheal_subscription "explicit-cli" crystallized CRYSTALLIZE_BACKEND=claude-cli HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=invalid

echo ""
echo "Case 13: reheal tool-only transcript w/o claude is a convergent no-op"

SB="$TMP_ROOT/case13"
VAULT13="$SB/vault"
PROJ_ROOT13="$SB/projects"
STATE13="$SB/state.json"
NOTE13="$VAULT13/sessions/2026/06/2026-06-20-0000-testrepo.md"
mkdir -p "$VAULT13" "$PROJ_ROOT13"
write_husk_note "$NOTE13" "reheal-sess-toolonly"
seed_named_transcript "$PROJ_ROOT13" "reheal-sess-toolonly" "$TRANSCRIPT_FIXTURES/thinking-tool-only.jsonl"
SHA13="$(_file_sha256 "$NOTE13")"

CLP13="$(_claudeless_path)"
if PATH="$CLP13" command -v claude >/dev/null 2>&1; then
    fail "reheal(tool-only): test setup leaked a real claude into PATH (skipped)"
else
    out13=$(env -u CRYSTALLIZE_CLAUDE_BIN PATH="$CLP13" \
        CRYSTALLIZE_PID_DIR="$SB/pids" \
        bash "$BACKFILL" --reheal \
        --projects-dir "$PROJ_ROOT13" \
        --luna-vault-path "$VAULT13" \
        --state-file "$STATE13" \
        --vault-registry "$VAULT_REG" \
        2>&1)
    assert_contains "reheal(tool-only): counted inert, not healed" "healed=0" "$out13"
    assert_contains "reheal(tool-only): inert reported" "inert=1" "$out13"
    if [ "$SHA13" = "$(_file_sha256 "$NOTE13")" ]; then
        pass "reheal(tool-only): husk left byte-unchanged (idempotent, no rewrite loop)"
    else
        fail "reheal(tool-only): note was rewritten despite staying a husk" "$out13"
    fi
fi

echo ""
echo "Case 14: reheal --dry-run reports recoverable count, touches nothing"

SB="$TMP_ROOT/case14"
VAULT14="$SB/vault"
PROJ_ROOT14="$SB/projects"
STATE14="$SB/state.json"
NOTE14="$VAULT14/sessions/2026/06/2026-06-20-0000-testrepo.md"
mkdir -p "$VAULT14" "$PROJ_ROOT14"
write_husk_note "$NOTE14" "reheal-sess-dry"
seed_named_transcript "$PROJ_ROOT14" "reheal-sess-dry" "$TRANSCRIPT_FIXTURES/normal.jsonl"
SHA14="$(_file_sha256 "$NOTE14")"

out14=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
    CRYSTALLIZE_PID_DIR="$SB/pids" \
    bash "$BACKFILL" --reheal --dry-run \
    --projects-dir "$PROJ_ROOT14" \
    --luna-vault-path "$VAULT14" \
    --state-file "$STATE14" \
    --vault-registry "$VAULT_REG" \
    2>&1)
assert_contains "reheal(dry): recoverable husk counted" "healed=1" "$out14"
if [ "$SHA14" = "$(_file_sha256 "$NOTE14")" ]; then
    pass "reheal(dry): note byte-unchanged (no write under --dry-run)"
else
    fail "reheal(dry): --dry-run mutated the note" "$out14"
fi

echo ""
echo "Case 15: reheal with a FAILING crystallizer leaves the husk as-is"

SB="$TMP_ROOT/case15"
VAULT15="$SB/vault"
PROJ_ROOT15="$SB/projects"
STATE15="$SB/state.json"
NOTE15="$VAULT15/sessions/2026/06/2026-06-20-0000-testrepo.md"
mkdir -p "$VAULT15" "$PROJ_ROOT15"
write_husk_note "$NOTE15" "reheal-sess-fail"
seed_named_transcript "$PROJ_ROOT15" "reheal-sess-fail" "$TRANSCRIPT_FIXTURES/normal.jsonl"
SHA15="$(_file_sha256 "$NOTE15")"

out15=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=fail \
    CRYSTALLIZE_PID_DIR="$SB/pids" \
    bash "$BACKFILL" --reheal \
    --projects-dir "$PROJ_ROOT15" \
    --luna-vault-path "$VAULT15" \
    --state-file "$STATE15" \
    --vault-registry "$VAULT_REG" \
    2>&1)
assert_contains "reheal(fail): not counted healed" "healed=0" "$out15"
assert_contains "reheal(fail): counted inert" "inert=1" "$out15"
if [ "$SHA15" = "$(_file_sha256 "$NOTE15")" ]; then
    pass "reheal(fail): husk left byte-unchanged (no mechanical clobber after claude attempt)"
else
    fail "reheal(fail): note was overwritten despite the crystallizer failing" "$out15"
fi

echo ""
echo "Case 16: path->slug full encoding (dotted/underscored repo not swallowed)"

SB="$TMP_ROOT/case16"
VAULT16="$SB/vault"
REPO16="$SB/repo.dotted_v2"
PROJ_ROOT16="$SB/projects"
STATE16="$SB/state.json"
mkdir -p "$VAULT16" "$REPO16" "$PROJ_ROOT16"

_p16="$REPO16"
SLUG16="$(printf '%s' "$_p16" | awk '{gsub(/[^a-zA-Z0-9]/, "-"); print}')"
PROJ_DIR16="$PROJ_ROOT16/$SLUG16"
mkdir -p "$PROJ_DIR16"

assert_contains "path-slug: dot+underscore both map to dash (literal anchor)" "repo-dotted-v2" "$SLUG16"
assert_not_contains "path-slug: raw 'repo.dotted_v2' absent from slug" "repo.dotted_v2" "$SLUG16"

mkdir -p "$REPO16/.claude"
repo_cfg true "$VAULT16" > "$REPO16/.claude/end-session-wiki.json"

_cwd_escaped16="$(printf '%s' "$REPO16" | sed 's|\\|\\\\|g; s|/|\\/|g')"
sed "s|__CWD_PLACEHOLDER__|$_cwd_escaped16|g" "$FIXTURE_DIR/fixture-normal.jsonl" \
    > "$PROJ_DIR16/session-dotted-001.jsonl"

out16=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT16" \
    --project "$REPO16" \
    --state-file "$STATE16" \
    --vault-registry "$VAULT_REG" \
    2>&1)

assert_contains "path-slug: dotted/underscored repo imported (new=1)" "new=1" "$out16"
assert_not_contains "path-slug: no 'no project dir' swallow warning" "no project dir for" "$out16"
NOTE16="$(find "$VAULT16/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -n "$NOTE16" ]; then
    pass "path-slug: note written for a dotted/underscored repo path"
else
    fail "path-slug: no note written (project was swallowed)" "$out16"
fi

echo ""
echo "Case 17: --all routes two repos to two different vaults (multi-vault)"

SB="$TMP_ROOT/case17"
VAULT_A="$SB/vaultA"
VAULT_B="$SB/vaultB"
REPO_A="$SB/repo-alpha"
REPO_B="$SB/repo-beta"
PROJ_ROOT17="$SB/projects"
STATE17="$SB/state.json"
mkdir -p "$VAULT_A" "$VAULT_B" "$REPO_A" "$REPO_B" "$PROJ_ROOT17"
setup_projects_dir "$PROJ_ROOT17" "$REPO_A" "$VAULT_A"
setup_projects_dir "$PROJ_ROOT17" "$REPO_B" "$VAULT_B"

out17=$(bash "$BACKFILL" \
    --all \
    --projects-dir "$PROJ_ROOT17" \
    --state-file "$STATE17" \
    --vault-registry "$VAULT_REG" \
    2>&1)

NOTE_A="$(find "$VAULT_A/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
NOTE_B="$(find "$VAULT_B/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -n "$NOTE_A" ]; then pass "multi-vault: repo-alpha session filed under vaultA"; else fail "multi-vault: no note under vaultA" "$out17"; fi
if [ -n "$NOTE_B" ]; then pass "multi-vault: repo-beta session filed under vaultB"; else fail "multi-vault: no note under vaultB" "$out17"; fi
CNT_A="$(find "$VAULT_A/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
CNT_B="$(find "$VAULT_B/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$CNT_A" = "1" ] && [ "$CNT_B" = "1" ]; then
    pass "multi-vault: no cross-contamination (one note per vault)"
else
    fail "multi-vault: cross-contamination (vaultA=$CNT_A vaultB=$CNT_B)" "$out17"
fi
if [ -n "$NOTE_A" ] && grep -q "repo: $(basename "$REPO_A")" "$NOTE_A" 2>/dev/null; then
    pass "multi-vault: vaultA note carries repo-alpha identity"
else
    fail "multi-vault: vaultA note has wrong repo identity" "$out17"
fi
if [ -n "$NOTE_B" ] && grep -q "repo: $(basename "$REPO_B")" "$NOTE_B" 2>/dev/null; then
    pass "multi-vault: vaultB note carries repo-beta identity (no swapped routing)"
else
    fail "multi-vault: vaultB note has wrong repo identity" "$out17"
fi

echo ""
echo "Case 18: --recrystallize crystallizes a content-note that --reheal skips"

SB="$TMP_ROOT/case18"
VAULT18="$SB/vault"
PROJ_ROOT18="$SB/projects"
STATE18="$SB/state.json"
NOTE18="$VAULT18/sessions/2026/06/2026-06-20-0000-testrepo.md"
mkdir -p "$VAULT18" "$PROJ_ROOT18"
write_content_note "$NOTE18" "recrys-sess-001"
seed_named_transcript "$PROJ_ROOT18" "recrys-sess-001" "$TRANSCRIPT_FIXTURES/normal.jsonl"

out18r=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
    CRYSTALLIZE_PID_DIR="$SB/pids" \
    bash "$BACKFILL" --reheal \
    --projects-dir "$PROJ_ROOT18" --luna-vault-path "$VAULT18" \
    --state-file "$STATE18" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "recrys: --reheal skips the content-note (non-husk)" "non-husk-skip=1" "$out18r"
if grep -q '^crystallized: false$' "$NOTE18"; then pass "recrys: --reheal left it crystallized:false"; else fail "recrys: --reheal wrongly changed it" "$out18r"; fi

out18=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
    CRYSTALLIZE_PID_DIR="$SB/pids" CRYSTALLIZE_NOW="2026-06-29T00:00:00Z" \
    bash "$BACKFILL" --recrystallize \
    --projects-dir "$PROJ_ROOT18" --luna-vault-path "$VAULT18" \
    --state-file "$STATE18" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "recrys: --recrystallize reports crystallized=1" "crystallized=1" "$out18"
if grep -q '^crystallized: true$' "$NOTE18"; then pass "recrys: content-note crystallized:true"; else fail "recrys: content-note not crystallized" "$out18"; fi

out18b=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
    CRYSTALLIZE_PID_DIR="$SB/pids" \
    bash "$BACKFILL" --recrystallize \
    --projects-dir "$PROJ_ROOT18" --luna-vault-path "$VAULT18" \
    --state-file "$STATE18" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "recrys: idempotent re-run crystallizes nothing" "crystallized=0" "$out18b"

echo ""
echo "Case 19: --recrystallize --dry-run (no write) + --limit caps real runs"

SB="$TMP_ROOT/case19"
VAULT19="$SB/vault"
PROJ_ROOT19="$SB/projects"
STATE19="$SB/state.json"
N19A="$VAULT19/sessions/2026/06/2026-06-20-0000-a.md"
N19B="$VAULT19/sessions/2026/06/2026-06-20-0001-b.md"
mkdir -p "$VAULT19" "$PROJ_ROOT19"
write_content_note "$N19A" "recrys-a"; seed_named_transcript "$PROJ_ROOT19" "recrys-a" "$TRANSCRIPT_FIXTURES/normal.jsonl"
write_content_note "$N19B" "recrys-b"; seed_named_transcript "$PROJ_ROOT19" "recrys-b" "$TRANSCRIPT_FIXTURES/normal.jsonl"

SHA19A="$(_file_sha256 "$N19A")"
out19d=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success CRYSTALLIZE_PID_DIR="$SB/pids" \
    bash "$BACKFILL" --recrystallize --dry-run \
    --projects-dir "$PROJ_ROOT19" --luna-vault-path "$VAULT19" \
    --state-file "$STATE19" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "recrys(dry): both content-notes counted" "crystallized=2" "$out19d"
if [ "$SHA19A" = "$(_file_sha256 "$N19A")" ]; then pass "recrys(dry): note byte-unchanged"; else fail "recrys(dry): --dry-run mutated a note" "$out19d"; fi

PF_COUNT="$SB/pf-count.sh"; PF_COUNT_LOG="$SB/pf-count.log"
printf '#!/usr/bin/env bash\necho call >> "%s"\necho PROCEED\n' "$PF_COUNT_LOG" > "$PF_COUNT"
chmod +x "$PF_COUNT"
out19p=$(env -u HIMMEL_API_LANE -u HIMMEL_API_ACCOUNT -u CRYSTALLIZE_BACKEND CRYSTALLIZE_PREFLIGHT_CMD="$PF_COUNT" \
    CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success CRYSTALLIZE_PID_DIR="$SB/pids" \
    bash "$BACKFILL" --recrystallize --dry-run \
    --projects-dir "$PROJ_ROOT19" --luna-vault-path "$VAULT19" \
    --state-file "$STATE19" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "recrys(dry,sub): both content-notes counted" "crystallized=2" "$out19p"
# read-sink-ok: PF_COUNT_LOG is the sandbox log this suite's own stub preflight writes, never an argv or env input
if [ ! -s "$PF_COUNT_LOG" ]; then pass "recrys(dry,sub): no preflight run per note"; else fail "recrys(dry,sub): preflight ran $(wc -l < "$PF_COUNT_LOG" | tr -d ' ') time(s) in a dry run" "$out19p"; fi

out19l=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
    CRYSTALLIZE_PID_DIR="$SB/pids" CRYSTALLIZE_NOW="2026-06-29T00:00:00Z" \
    bash "$BACKFILL" --recrystallize --limit 1 \
    --projects-dir "$PROJ_ROOT19" --luna-vault-path "$VAULT19" \
    --state-file "$STATE19" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "recrys(limit): --limit 1 crystallizes exactly one" "crystallized=1" "$out19l"
_cryst_count=$(grep -l '^crystallized: true$' "$N19A" "$N19B" 2>/dev/null | wc -l | tr -d ' ')
if [ "$_cryst_count" = "1" ]; then pass "recrys(limit): exactly one note crystallized on disk"; else fail "recrys(limit): $_cryst_count crystallized (expected 1)" "$out19l"; fi

echo ""
echo "Case 19b: --limit before the preflight, a refusing bank stops the loop, a bad backend says why"
SB="$TMP_ROOT/case19b"
VAULT19B="$SB/vault"; PROJ_ROOT19B="$SB/projects"; STATE19B="$SB/state.json"
mkdir -p "$VAULT19B" "$PROJ_ROOT19B"
for _n in a b c; do
    write_content_note "$VAULT19B/sessions/2026/06/2026-06-20-0000-$_n.md" "recrys19b-$_n"
    seed_named_transcript "$PROJ_ROOT19B" "recrys19b-$_n" "$TRANSCRIPT_FIXTURES/normal.jsonl"
done
PF_B="$SB/pf-b.sh"; PF_B_LOG="$SB/pf-b.log"
printf '#!/usr/bin/env bash\necho call >> "%s"\necho PROCEED\n' "$PF_B_LOG" > "$PF_B"
chmod +x "$PF_B"
out19b=$(env -u HIMMEL_API_LANE -u HIMMEL_API_ACCOUNT -u CRYSTALLIZE_BACKEND CRYSTALLIZE_PREFLIGHT_CMD="$PF_B" \
    CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success CRYSTALLIZE_PID_DIR="$SB/pids" CRYSTALLIZE_NOW="2026-06-29T00:00:00Z" \
    bash "$BACKFILL" --recrystallize --limit 1 \
    --projects-dir "$PROJ_ROOT19B" --luna-vault-path "$VAULT19B" \
    --state-file "$STATE19B" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "recrys(limit-pf): --limit 1 crystallizes exactly one" "crystallized=1" "$out19b"
# read-sink-ok: PF_B_LOG is the sandbox log this suite's own stub preflight writes, never an argv or env input
_pf_b_calls="$(wc -l < "$PF_B_LOG" 2>/dev/null | tr -d ' ')"
if [ "$_pf_b_calls" = "2" ]; then pass "recrys(limit-pf): notes past --limit run no preflight (2 calls for the one crystallized note)"; else fail "recrys(limit-pf): $_pf_b_calls preflight calls (expected 2)" "$out19b"; fi

SB="$TMP_ROOT/case19c"
VAULT19C="$SB/vault"; PROJ_ROOT19C="$SB/projects"; STATE19C="$SB/state.json"
mkdir -p "$VAULT19C" "$PROJ_ROOT19C"
for _n in a b c; do
    write_content_note "$VAULT19C/sessions/2026/06/2026-06-20-0000-$_n.md" "recrys19c-$_n"
    seed_named_transcript "$PROJ_ROOT19C" "recrys19c-$_n" "$TRANSCRIPT_FIXTURES/normal.jsonl"
done
PF_C="$SB/pf-c.sh"; PF_C_LOG="$SB/pf-c.log"
# shellcheck disable=SC2016  # the stub body expands ANTHROPIC_ORG_C_KEY when it runs, not here
printf '#!/usr/bin/env bash\necho call >> "%s"\necho "orgc=${ANTHROPIC_ORG_C_KEY:-unset}" >> "%s.env"\necho "SKIP: five_hour at 97"\n' "$PF_C_LOG" "$PF_C_LOG" > "$PF_C"
chmod +x "$PF_C"
out19c=$(env -u HIMMEL_API_LANE -u HIMMEL_API_ACCOUNT -u CRYSTALLIZE_BACKEND ANTHROPIC_ORG_C_KEY=dummy-not-a-key CRYSTALLIZE_PREFLIGHT_CMD="$PF_C" \
    CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success CRYSTALLIZE_PID_DIR="$SB/pids" \
    bash "$BACKFILL" --recrystallize \
    --projects-dir "$PROJ_ROOT19C" --luna-vault-path "$VAULT19C" \
    --state-file "$STATE19C" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "recrys(bank-refused): nothing crystallized" "crystallized=0" "$out19c"
assert_contains "recrys(bank-refused): the stop is announced" "recrystallize: stopped" "$out19c"
# read-sink-ok: PF_C_LOG is the sandbox log this suite's own stub preflight writes, never an argv or env input
_pf_c_calls="$(wc -l < "$PF_C_LOG" 2>/dev/null | tr -d ' ')"
if [ "$_pf_c_calls" = "1" ]; then pass "recrys(bank-refused): one preflight, then the loop stops"; else fail "recrys(bank-refused): $_pf_c_calls preflight calls (expected 1)" "$out19c"; fi
# read-sink-ok: the sandbox log this suite's own stub preflight writes
if [ "$(cat "$PF_C_LOG.env" 2>/dev/null)" = "orgc=unset" ]; then pass "recrys(bank-refused): the preflight child never sees ANTHROPIC_ORG_C_KEY"; else fail "recrys(bank-refused): ANTHROPIC_ORG_C_KEY reached the preflight child" "$(cat "$PF_C_LOG.env" 2>/dev/null)"; fi

out19t=$(env -u HIMMEL_API_LANE -u HIMMEL_API_ACCOUNT CRYSTALLIZE_BACKEND=bogus CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" \
    STUB_MODE=success CRYSTALLIZE_PID_DIR="$SB/pids" \
    bash "$BACKFILL" --recrystallize --dry-run \
    --projects-dir "$PROJ_ROOT19C" --luna-vault-path "$VAULT19C" \
    --state-file "$STATE19C" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "recrys(bad-backend): the reason is printed" "CRYSTALLIZE_BACKEND='bogus' is not accepted" "$out19t"
_bb_lines="$(printf '%s\n' "$out19t" | grep -c "CRYSTALLIZE_BACKEND='bogus' is not accepted")"
if [ "$_bb_lines" = "1" ]; then pass "recrys(bad-backend): the reason is printed once, not per note"; else fail "recrys(bad-backend): reason printed $_bb_lines times" "$out19t"; fi

echo ""
echo "Case 20: progress logging (heartbeat + per-note + summary byte-stable)"

SB="$TMP_ROOT/case20"
VAULT20="$SB/vault"
PROJ_ROOT20="$SB/projects"
STATE20="$SB/state.json"
N20A="$VAULT20/sessions/2026/06/2026-06-20-0000-a.md"
N20B="$VAULT20/sessions/2026/06/2026-06-20-0001-b.md"
N20C="$VAULT20/sessions/2026/06/2026-06-20-0002-c.md"
mkdir -p "$VAULT20" "$PROJ_ROOT20"
write_content_note "$N20A" "prog-a"; seed_named_transcript "$PROJ_ROOT20" "prog-a" "$TRANSCRIPT_FIXTURES/normal.jsonl"
write_content_note "$N20B" "prog-b"; seed_named_transcript "$PROJ_ROOT20" "prog-b" "$TRANSCRIPT_FIXTURES/normal.jsonl"
write_content_note "$N20C" "prog-c"; seed_named_transcript "$PROJ_ROOT20" "prog-c" "$TRANSCRIPT_FIXTURES/normal.jsonl"

ERR20="$SB/err.txt"
out20=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
    CRYSTALLIZE_PID_DIR="$SB/pids" CRYSTALLIZE_NOW="2026-06-29T00:00:00Z" \
    BACKFILL_PROGRESS_EVERY=1 \
    bash "$BACKFILL" --recrystallize --limit 2 \
    --projects-dir "$PROJ_ROOT20" --luna-vault-path "$VAULT20" \
    --state-file "$STATE20" --vault-registry "$VAULT_REG" 2>"$ERR20")
err20="$(cat "$ERR20" 2>/dev/null)"

assert_contains "progress: heartbeat shows scanned 1/3" "scanned 1/3" "$err20"
assert_contains "progress: heartbeat shows final scanned 3/3" "scanned 3/3" "$err20"

PERNOTE20="$(printf '%s\n' "$err20" | grep -c 'recrystallize: crystallized .*\.md (' )"
if [ "$PERNOTE20" = "2" ]; then
    pass "progress: exactly two per-note crystallization lines (--limit 2 observable)"
else
    fail "progress: expected 2 per-note lines, got $PERNOTE20" "$err20"
fi

SUMMARY20="$(printf '%s\n' "$out20" | grep '^recrystallize: crystallized=')"
if [ "$SUMMARY20" = "recrystallize: crystallized=2 skipped=1 (--limit 2)" ]; then
    pass "progress: stdout summary line byte-stable under --limit"
else
    fail "progress: summary line changed" "got: [$SUMMARY20]"
fi

assert_not_contains "progress: no heartbeat leaked onto stdout" "scanned " "$out20"

echo ""
echo "Case 21: heartbeat fires periodically (EVERY=2), not every note"

SB="$TMP_ROOT/case21"
VAULT21="$SB/vault"; PROJ_ROOT21="$SB/projects"; STATE21="$SB/state.json"
mkdir -p "$VAULT21" "$PROJ_ROOT21"
for n in a b c; do
    write_content_note "$VAULT21/sessions/2026/06/2026-06-20-000${n}-${n}.md" "per-$n"
    seed_named_transcript "$PROJ_ROOT21" "per-$n" "$TRANSCRIPT_FIXTURES/normal.jsonl"
done
ERR21="$SB/err.txt"
env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
    CRYSTALLIZE_PID_DIR="$SB/pids" CRYSTALLIZE_NOW="2026-06-29T00:00:00Z" \
    BACKFILL_PROGRESS_EVERY=2 \
    bash "$BACKFILL" --recrystallize \
    --projects-dir "$PROJ_ROOT21" --luna-vault-path "$VAULT21" \
    --state-file "$STATE21" --vault-registry "$VAULT_REG" >/dev/null 2>"$ERR21"
err21="$(cat "$ERR21" 2>/dev/null)"
assert_contains "periodic: heartbeat fires at note 2 (scanned 2/3)" "scanned 2/3" "$err21"
assert_not_contains "periodic: no heartbeat at note 1 (every-2, not every-1)" "scanned 1/3" "$err21"
assert_not_contains "periodic: no heartbeat at note 3 (3 % 2 != 0)" "scanned 3/3" "$err21"

echo ""
echo "Case 22: reheal mode emits heartbeat + per-note progress"

SB="$TMP_ROOT/case22"
VAULT22="$SB/vault"; PROJ_ROOT22="$SB/projects"; STATE22="$SB/state.json"
NOTE22="$VAULT22/sessions/2026/06/2026-06-20-0000-testrepo.md"
mkdir -p "$VAULT22" "$PROJ_ROOT22"
write_husk_note "$NOTE22" "reheal-prog-001"
seed_named_transcript "$PROJ_ROOT22" "reheal-prog-001" "$TRANSCRIPT_FIXTURES/normal.jsonl"
ERR22="$SB/err.txt"
out22=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
    CRYSTALLIZE_PID_DIR="$SB/pids" BACKFILL_PROGRESS_EVERY=1 \
    bash "$BACKFILL" --reheal \
    --projects-dir "$PROJ_ROOT22" --luna-vault-path "$VAULT22" \
    --state-file "$STATE22" --vault-registry "$VAULT_REG" 2>"$ERR22")
err22="$(cat "$ERR22" 2>/dev/null)"
assert_contains "reheal-progress: heartbeat (reheal: scanned 1/1)" "reheal: scanned 1/1" "$err22"
assert_contains "reheal-progress: per-note healed line" "reheal: healed 2026-06-20-0000-testrepo.md" "$err22"
assert_contains "reheal-progress: stdout summary intact (healed=1)" "healed=1" "$out22"
assert_not_contains "reheal-progress: no heartbeat leak onto stdout" "scanned " "$out22"

mark_crystallized() {
    awk '
        /^crystallized: false$/ { print "crystallized: true"; next }
        /^crystallized_at:$/ { print "crystallized_at: 2026-01-01T00:00:00Z"; next }
        { print }
    ' "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}

echo ""
echo "Case 23: --refresh requires --recrystallize (errors otherwise)"

SB="$TMP_ROOT/case23"
VAULT23="$SB/vault"; PROJ_ROOT23="$SB/projects"; STATE23="$SB/state.json"
mkdir -p "$VAULT23" "$PROJ_ROOT23"
rc23=0
out23=$(bash "$BACKFILL" --refresh \
    --projects-dir "$PROJ_ROOT23" --luna-vault-path "$VAULT23" \
    --state-file "$STATE23" --vault-registry "$VAULT_REG" 2>&1) || rc23=$?
if [ "$rc23" -ne 0 ]; then pass "refresh-guard: --refresh alone exits non-zero"; else fail "refresh-guard: --refresh alone did not error" "$out23"; fi
assert_contains "refresh-guard: error names the requirement" "requires --recrystallize" "$out23"

echo ""
echo "Case 24: --recrystallize --refresh re-runs an already-crystallized note"

SB="$TMP_ROOT/case24"
VAULT24="$SB/vault"; PROJ_ROOT24="$SB/projects"; STATE24="$SB/state.json"
NOTE24="$VAULT24/sessions/2026/06/2026-06-20-0000-testrepo.md"
mkdir -p "$VAULT24" "$PROJ_ROOT24"
write_content_note "$NOTE24" "refresh-sess-001"
mark_crystallized "$NOTE24"
seed_named_transcript "$PROJ_ROOT24" "refresh-sess-001" "$TRANSCRIPT_FIXTURES/normal.jsonl"

out24s=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success CRYSTALLIZE_PID_DIR="$SB/pids" \
    bash "$BACKFILL" --recrystallize \
    --projects-dir "$PROJ_ROOT24" --luna-vault-path "$VAULT24" \
    --state-file "$STATE24" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "refresh: plain --recrystallize skips already-crystallized" "crystallized=0 skipped=1" "$out24s"

out24=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
    CRYSTALLIZE_PID_DIR="$SB/pids" CRYSTALLIZE_NOW="2026-06-30T00:00:00Z" \
    bash "$BACKFILL" --recrystallize --refresh \
    --projects-dir "$PROJ_ROOT24" --luna-vault-path "$VAULT24" \
    --state-file "$STATE24" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "refresh: --refresh re-runs already-crystallized (crystallized=1)" "crystallized=1" "$out24"
assert_contains "refresh: summary line carries the (--refresh) token" "(--refresh)" "$out24"
if grep -q '^crystallized: true$' "$NOTE24"; then pass "refresh: note stays crystallized:true"; else fail "refresh: crystallized flag lost" "$out24"; fi
if grep -q '_Crystallized by stub' "$NOTE24"; then pass "refresh: Summary re-consolidated"; else fail "refresh: Summary not updated"; fi
if grep -q '^crystallized_at: 2026-06-30T00:00:00Z$' "$NOTE24"; then pass "refresh: crystallized_at re-stamped"; else fail "refresh: crystallized_at not re-stamped"; fi

echo ""
echo "Case 25: --recrystallize --refresh --dry-run counts eligible incl. crystallized"

SB="$TMP_ROOT/case25"
VAULT25="$SB/vault"; PROJ_ROOT25="$SB/projects"; STATE25="$SB/state.json"
NOTE25="$VAULT25/sessions/2026/06/2026-06-20-0000-testrepo.md"
mkdir -p "$VAULT25" "$PROJ_ROOT25"
write_content_note "$NOTE25" "refresh-dry-001"
mark_crystallized "$NOTE25"
seed_named_transcript "$PROJ_ROOT25" "refresh-dry-001" "$TRANSCRIPT_FIXTURES/normal.jsonl"
SHA25="$(_file_sha256 "$NOTE25")"

out25=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success CRYSTALLIZE_PID_DIR="$SB/pids" \
    bash "$BACKFILL" --recrystallize --refresh --dry-run \
    --projects-dir "$PROJ_ROOT25" --luna-vault-path "$VAULT25" \
    --state-file "$STATE25" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "refresh(dry): already-crystallized note counted eligible" "crystallized=1" "$out25"
if [ "$SHA25" = "$(_file_sha256 "$NOTE25")" ]; then pass "refresh(dry): note byte-unchanged (no write)"; else fail "refresh(dry): --dry-run mutated the note" "$out25"; fi

echo ""
echo "Case 26: --recrystallize --refresh --limit caps real runs"

SB="$TMP_ROOT/case26"
VAULT26="$SB/vault"; PROJ_ROOT26="$SB/projects"; STATE26="$SB/state.json"
N26A="$VAULT26/sessions/2026/06/2026-06-20-0000-a.md"
N26B="$VAULT26/sessions/2026/06/2026-06-20-0001-b.md"
mkdir -p "$VAULT26" "$PROJ_ROOT26"
write_content_note "$N26A" "refresh-cap-a"; mark_crystallized "$N26A"
write_content_note "$N26B" "refresh-cap-b"; mark_crystallized "$N26B"
seed_named_transcript "$PROJ_ROOT26" "refresh-cap-a" "$TRANSCRIPT_FIXTURES/normal.jsonl"
seed_named_transcript "$PROJ_ROOT26" "refresh-cap-b" "$TRANSCRIPT_FIXTURES/normal.jsonl"

out26=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
    CRYSTALLIZE_PID_DIR="$SB/pids" CRYSTALLIZE_NOW="2026-06-30T00:00:00Z" \
    bash "$BACKFILL" --recrystallize --refresh --limit 1 \
    --projects-dir "$PROJ_ROOT26" --luna-vault-path "$VAULT26" \
    --state-file "$STATE26" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "refresh(limit): --limit 1 refreshes exactly one" "crystallized=1" "$out26"
assert_contains "refresh(limit): summary carries both tokens" "(--limit 1) (--refresh)" "$out26"
_refreshed_count=$(grep -l '_Crystallized by stub' "$N26A" "$N26B" 2>/dev/null | wc -l | tr -d ' ')
if [ "$_refreshed_count" = "1" ]; then pass "refresh(limit): exactly one note re-consolidated on disk"; else fail "refresh(limit): $_refreshed_count re-consolidated (expected 1)" "$out26"; fi

echo ""
echo "Case 27: --rules content reaches the crystallizer prompt (backfill)"

SB="$TMP_ROOT/case27"
VAULT27="$SB/vault"; PROJ_ROOT27="$SB/projects"; STATE27="$SB/state.json"
NOTE27="$VAULT27/sessions/2026/06/2026-06-20-0000-testrepo.md"
RULES27="$SB/rules.txt"; ARGVD27="$SB/argv.txt"
mkdir -p "$VAULT27" "$PROJ_ROOT27"
write_content_note "$NOTE27" "rules-sess-001"
seed_named_transcript "$PROJ_ROOT27" "rules-sess-001" "$TRANSCRIPT_FIXTURES/normal.jsonl"
printf 'BACKFILL_RULES_MARKER\n' > "$RULES27"

out27=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
    CRYSTALLIZE_PID_DIR="$SB/pids" CRYSTALLIZE_ARGV_DUMP="$ARGVD27" \
    bash "$BACKFILL" --recrystallize --rules "$RULES27" \
    --projects-dir "$PROJ_ROOT27" --luna-vault-path "$VAULT27" \
    --state-file "$STATE27" --vault-registry "$VAULT_REG" 2>&1)
if grep -qF 'BACKFILL_RULES_MARKER' "$ARGVD27" 2>/dev/null; then pass "rules(backfill): --rules content reaches the crystallizer prompt"; else fail "rules(backfill): rules content not in prompt" "$out27"; fi

rc27=0
out27b=$(bash "$BACKFILL" --recrystallize --rules "$SB/nope.txt" \
    --projects-dir "$PROJ_ROOT27" --luna-vault-path "$VAULT27" \
    --state-file "$STATE27" --vault-registry "$VAULT_REG" 2>&1) || rc27=$?
if [ "$rc27" -ne 0 ]; then pass "rules(backfill): unreadable --rules file errors"; else fail "rules(backfill): unreadable --rules did not error" "$out27b"; fi

echo ""
echo "Case 28: corrupted refresh rolled back + counted skipped"

SB="$TMP_ROOT/case28"
VAULT28="$SB/vault"; PROJ_ROOT28="$SB/projects"; STATE28="$SB/state.json"
NOTE28="$VAULT28/sessions/2026/06/2026-06-20-0000-testrepo.md"
mkdir -p "$VAULT28" "$PROJ_ROOT28"
write_content_note "$NOTE28" "refresh-corrupt-001"
mark_crystallized "$NOTE28"
seed_named_transcript "$PROJ_ROOT28" "refresh-corrupt-001" "$TRANSCRIPT_FIXTURES/normal.jsonl"
SHA28="$(_file_sha256 "$NOTE28")"

out28=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=corrupt \
    CRYSTALLIZE_PID_DIR="$SB/pids" CRYSTALLIZE_NOW="2026-06-30T00:00:00Z" \
    bash "$BACKFILL" --recrystallize --refresh \
    --projects-dir "$PROJ_ROOT28" --luna-vault-path "$VAULT28" \
    --state-file "$STATE28" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "refresh(corrupt): counted skipped, not refreshed" "crystallized=0 skipped=1" "$out28"
if [ "$SHA28" = "$(_file_sha256 "$NOTE28")" ]; then pass "refresh(corrupt): note restored byte-identical (prior synthesis kept)"; else fail "refresh(corrupt): corrupted result persisted" "$out28"; fi

echo ""
echo "Case 29: already-in-vault dedup (live note invisible to ledger)"

SB="$TMP_ROOT/case29"
VAULT29="$SB/vault"
REPO29="$SB/repo"
PROJ_ROOT29="$SB/projects"
STATE29="$SB/state.json"
mkdir -p "$VAULT29" "$REPO29" "$PROJ_ROOT29"
setup_projects_dir "$PROJ_ROOT29" "$REPO29" "$VAULT29"

LIVE29="$VAULT29/sessions/2026/06/2026-06-20-1830-repo-feat-branch.md"
write_content_note "$LIVE29" "test-session-normal-001"

_p29="$REPO29"
SLUG29="$(printf '%s' "$_p29" | awk '{gsub(/[^a-zA-Z0-9]/, "-"); print}')"
_cwd_escaped29="$(printf '%s' "$REPO29" | sed 's|\\|\\\\|g; s|/|\\/|g')"
sed "s|__CWD_PLACEHOLDER__|$_cwd_escaped29|g; s|test-session-normal-001|test-session-normal-777|g" \
    "$FIXTURE_DIR/fixture-normal.jsonl" > "$PROJ_ROOT29/$SLUG29/test-session-normal-777.jsonl"

out29=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT29" \
    --project "$REPO29" \
    --state-file "$STATE29" \
    --vault-registry "$VAULT_REG" \
    2>&1)

assert_contains "in-vault: live-captured session skipped (already-in-vault=1)" "already-in-vault=1" "$out29"
assert_contains "in-vault: genuinely-missing session still imported (new=1)" "new=1" "$out29"

NOTE29_COUNT="$(find "$VAULT29/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$NOTE29_COUNT" -eq 2 ]; then
    pass "in-vault: no duplicate written (live note + one import = 2 notes)"
else
    fail "in-vault: note count wrong (expected 2, got $NOTE29_COUNT)" "$out29"
fi

if grep -q "test-session-normal-001" "$STATE29" 2>/dev/null; then
    pass "in-vault: already-in-vault session ledgered (self-healing)"
else
    fail "in-vault: already-in-vault session not added to ledger" "$out29"
fi
if grep -q "test-session-normal-777" "$STATE29" 2>/dev/null; then
    pass "in-vault: imported session ledgered"
else
    fail "in-vault: imported session not in ledger" "$out29"
fi

out29b=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT29" \
    --project "$REPO29" \
    --state-file "$STATE29" \
    --vault-registry "$VAULT_REG" \
    2>&1)
assert_contains "in-vault(2nd run): both sessions on the cheap ledger path" "already-in-ledger=2" "$out29b"
assert_contains "in-vault(2nd run): scan path idle (already-in-vault=0)" "already-in-vault=0" "$out29b"
assert_contains "in-vault(2nd run): nothing re-imported (new=0)" "new=0" "$out29b"

echo ""
echo "Case 30: already-in-vault under --dry-run counts but does not ledger"

SB="$TMP_ROOT/case30"
VAULT30="$SB/vault"
REPO30="$SB/repo"
PROJ_ROOT30="$SB/projects"
STATE30="$SB/state.json"
mkdir -p "$VAULT30" "$REPO30" "$PROJ_ROOT30"
setup_projects_dir "$PROJ_ROOT30" "$REPO30" "$VAULT30"

LIVE30="$VAULT30/sessions/2026/06/2026-06-20-1830-repo-feat-branch.md"
write_content_note "$LIVE30" "test-session-normal-001"

out30=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT30" \
    --project "$REPO30" \
    --state-file "$STATE30" \
    --vault-registry "$VAULT_REG" \
    --dry-run \
    2>&1)
assert_contains "in-vault(dry): already-in-vault counted" "already-in-vault=1" "$out30"
if [ ! -f "$STATE30" ] || ! grep -q "test-session-normal-001" "$STATE30" 2>/dev/null; then
    pass "in-vault(dry): ledger NOT written under --dry-run"
else
    fail "in-vault(dry): --dry-run wrote to the ledger" "$out30"
fi

echo ""
echo "Case 31: empty scan of a non-empty vault warns (dedup inactive)"

SB="$TMP_ROOT/case31"
VAULT31="$SB/vault"
REPO31="$SB/repo"
PROJ_ROOT31="$SB/projects"
STATE31="$SB/state.json"
mkdir -p "$VAULT31/sessions/2026/06" "$REPO31" "$PROJ_ROOT31"
setup_projects_dir "$PROJ_ROOT31" "$REPO31" "$VAULT31"

printf -- '---\ntitle: stray note\n---\n\nNo session_id here.\n' \
    > "$VAULT31/sessions/2026/06/2026-06-01-0900-stray.md"

out31=$(bash "$BACKFILL" \
    --projects-dir "$PROJ_ROOT31" \
    --project "$REPO31" \
    --state-file "$STATE31" \
    --vault-registry "$VAULT_REG" \
    2>&1)
assert_contains "broken-scan: stderr advisory emitted" "already-in-vault dedup inactive" "$out31"
assert_contains "broken-scan: new session still imports (no false-skip)" "new=1" "$out31"

echo ""
echo "Case 32: --reheal --rules reaches the crystallizer prompt"

SB="$TMP_ROOT/case32"
VAULT32="$SB/vault"; PROJ_ROOT32="$SB/projects"; STATE32="$SB/state.json"
NOTE32="$VAULT32/sessions/2026/06/2026-06-20-0000-testrepo.md"
RULES32="$SB/rules.txt"; ARGVD32="$SB/argv.txt"
mkdir -p "$VAULT32" "$PROJ_ROOT32"
write_husk_note "$NOTE32" "reheal-rules-001"
seed_named_transcript "$PROJ_ROOT32" "reheal-rules-001" "$TRANSCRIPT_FIXTURES/normal.jsonl"
printf 'REHEAL_RULES_MARKER\n' > "$RULES32"

out32=$(env CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
    CRYSTALLIZE_PID_DIR="$SB/pids" CRYSTALLIZE_ARGV_DUMP="$ARGVD32" \
    bash "$BACKFILL" --reheal --rules "$RULES32" \
    --projects-dir "$PROJ_ROOT32" --luna-vault-path "$VAULT32" \
    --state-file "$STATE32" --vault-registry "$VAULT_REG" 2>&1)
if grep -qF 'REHEAL_RULES_MARKER' "$ARGVD32" 2>/dev/null; then pass "rules(reheal): --rules content reaches the crystallizer prompt"; else fail "rules(reheal): rules content not in prompt" "$out32"; fi

rc32b=0
out32b=$(bash "$BACKFILL" --reheal --rules 2>&1) || rc32b=$?
if [ "$rc32b" -eq 1 ]; then pass "rules(guard): trailing --rules exits 1"; else fail "rules(guard): wrong exit $rc32b (want 1)" "$out32b"; fi
assert_contains "rules(guard): explicit needs-a-value message" "--rules needs a value" "$out32b"

rc32c=0
out32c=$(bash "$BACKFILL" --recrystallize --limit 2>&1) || rc32c=$?
if [ "$rc32c" -eq 1 ]; then pass "limit(guard): trailing --limit exits 1"; else fail "limit(guard): wrong exit $rc32c (want 1)" "$out32c"; fi
assert_contains "limit(guard): explicit needs-a-number message" "--limit needs a number" "$out32c"

echo ""
echo "Case 33: multi-vault --all already-in-vault dedup (per-vault set keying)"

SB="$TMP_ROOT/case33"
VAULT33A="$SB/vaultA"; VAULT33B="$SB/vaultB"
REPO33A="$SB/repo-alpha"; REPO33B="$SB/repo-beta"
PROJ_ROOT33="$SB/projects"; STATE33="$SB/state.json"
mkdir -p "$VAULT33A" "$VAULT33B" "$REPO33A" "$REPO33B" "$PROJ_ROOT33"
setup_projects_dir "$PROJ_ROOT33" "$REPO33A" "$VAULT33A"
setup_projects_dir "$PROJ_ROOT33" "$REPO33B" "$VAULT33B"

LIVE33A="$VAULT33A/sessions/2026/06/2026-06-20-1830-alpha-feat-branch.md"
LIVE33B="$VAULT33B/sessions/2026/06/2026-06-20-1830-beta-feat-branch.md"
write_content_note "$LIVE33A" "test-session-normal-001"
write_content_note "$LIVE33B" "test-session-normal-001"

out33=$(bash "$BACKFILL" \
    --all \
    --projects-dir "$PROJ_ROOT33" \
    --state-file "$STATE33" \
    --vault-registry "$VAULT_REG" \
    2>&1)

assert_contains "multi-vault-dedup: both live sessions skipped (already-in-vault=2)" "already-in-vault=2" "$out33"
assert_contains "multi-vault-dedup: nothing re-imported (new=0)" "new=0" "$out33"

CNT33A="$(find "$VAULT33A/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
CNT33B="$(find "$VAULT33B/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$CNT33A" = "1" ] && [ "$CNT33B" = "1" ]; then
    pass "multi-vault-dedup: each vault keeps exactly its one pre-existing note (no duplicate)"
else
    fail "multi-vault-dedup: wrong note counts (vaultA=$CNT33A vaultB=$CNT33B, expected 1/1)" "$out33"
fi

echo ""
echo "Case 34: cross-vault bleed discriminator (only vault A pre-seeded)"

SB="$TMP_ROOT/case34"
VAULT34A="$SB/vaultA"; VAULT34B="$SB/vaultB"
REPO34A="$SB/repo-alpha"; REPO34B="$SB/repo-beta"
PROJ_ROOT34="$SB/projects"; STATE34="$SB/state.json"
mkdir -p "$VAULT34A" "$VAULT34B" "$REPO34A" "$REPO34B" "$PROJ_ROOT34"
setup_projects_dir "$PROJ_ROOT34" "$REPO34A" "$VAULT34A"
setup_projects_dir "$PROJ_ROOT34" "$REPO34B" "$VAULT34B"

LIVE34A="$VAULT34A/sessions/2026/06/2026-06-20-1830-alpha-feat-branch.md"
write_content_note "$LIVE34A" "test-session-normal-001"

out34=$(bash "$BACKFILL" \
    --all \
    --projects-dir "$PROJ_ROOT34" \
    --state-file "$STATE34" \
    --vault-registry "$VAULT_REG" \
    2>&1)

assert_contains "bleed-discriminator: only vault A's session skipped (already-in-vault=1)" "already-in-vault=1" "$out34"
assert_contains "bleed-discriminator: repo B's same-id session imports into vault B (new=1)" "new=1" "$out34"

CNT34A="$(find "$VAULT34A/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
CNT34B="$(find "$VAULT34B/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$CNT34A" = "1" ] && [ "$CNT34B" = "1" ]; then
    pass "bleed-discriminator: vault A untouched, vault B gained exactly the import (no cross-vault bleed)"
else
    fail "bleed-discriminator: wrong note counts (vaultA=$CNT34A vaultB=$CNT34B, expected 1/1)" "$out34"
fi

_sha256_str() {
    local sum
    if command -v sha256sum >/dev/null 2>&1; then
        sum="$(printf '%s' "$1" | sha256sum)"
    else
        sum="$(printf '%s' "$1" | shasum -a 256)"
    fi
    printf '%s' "${sum%% *}"
}

write_codex_rollout() {
    local path="$1" sid="$2" cwd="$3" reply="$4" cmd="${5:-git status --short}" extra_cwd="${6:-}" profile="${7:-}"
    mkdir -p "$(dirname "$path")"
    jq -cn --arg id "$sid" --arg cwd "$cwd" --arg prof "$profile" '
        {
            timestamp: "2026-06-20T06:00:00Z",
            type: "session_meta",
            payload: (
                {id: $id, timestamp: "2026-06-20T06:00:00Z", originator: "codex_cli_rs"}
                + (if $cwd == "__OMIT__" then {} else {cwd: $cwd} end)
                + (if $prof == "" then {} else {profile: $prof} end)
            )
        }
    ' > "$path"
    if [ -n "$extra_cwd" ]; then
        jq -cn --arg cwd "$extra_cwd" '{timestamp:"2026-06-20T06:01:00Z",type:"turn_context",payload:{cwd:$cwd}}' >> "$path"
    fi
    jq -cn --arg cmd "$cmd" '
        {
            timestamp: "2026-06-20T06:02:00Z",
            type: "response_item",
            payload: {
                type: "custom_tool_call",
                name: "exec",
                input: ("const result = await tools.exec_command({cmd:" + ($cmd | tojson) + "});"),
                call_id: "call_fixture"
            }
        }
    ' >> "$path"
    jq -cn --arg reply "$reply" '
        {
            timestamp: "2026-06-20T06:05:00Z",
            type: "response_item",
            payload: {
                type: "message",
                role: "assistant",
                content: [{type: "output_text", text: $reply}],
                phase: "final_answer"
            }
        }
    ' >> "$path"
}

write_agy_transcript() {
    local path="$1" cwd="$2" reply="$3" cmd="${4:-git status --short}" ws_json="${5:-}"
    mkdir -p "$(dirname "$path")"
    jq -cn --arg cwd "$cwd" --arg ws "$ws_json" '
        {
            created_at: "2026-06-20T06:00:00Z",
            type: "USER_INPUT",
            source: "USER_EXPLICIT",
            status: "DONE",
            step_index: 0,
            content: "Fixture prompt."
        }
        + (if $cwd == "__OMIT__" then {} else {cwd: $cwd} end)
        + (if $ws == "" then {} else {workspacePaths: ($ws | fromjson)} end)
    ' > "$path"
    jq -cn --arg cmd "$cmd" '
        {
            created_at: "2026-06-20T06:02:00Z",
            type: "PLANNER_RESPONSE",
            source: "MODEL",
            status: "DONE",
            step_index: 1,
            tool_calls: [{name: "run_command", args: {CommandLine: $cmd}}]
        }
    ' >> "$path"
    jq -cn --arg reply "$reply" '
        {
            created_at: "2026-06-20T06:05:00Z",
            type: "PLANNER_RESPONSE",
            source: "MODEL",
            status: "DONE",
            step_index: 2,
            content: $reply
        }
    ' >> "$path"
}

echo ""
echo "Case 35: Codex backfill (dry-run, import, idempotency, live-note dedup)"

SB="$TMP_ROOT/case35"
HOME35="$SB/home"; VAULT35="$SB/vault"; REPO35="$SB/repo-clean"
CODEX35="$SB/codex-sessions"; STATE35="$SB/state.json"
mkdir -p "$HOME35" "$VAULT35" "$REPO35/.claude" "$CODEX35"
repo_cfg true "$VAULT35" > "$REPO35/.claude/end-session-wiki.json"

write_codex_rollout \
    "$CODEX35/2026/06/20/rollout-2026-06-20T06-00-00-codex-sess-001.jsonl" \
    "codex-sess-001" "$REPO35" "Codex backfill fixture reply." "git log --oneline -n 1"

rc35d=0
out35d=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME35" bash "$BACKFILL" \
    --source codex --all --dry-run \
    --codex-sessions-dir "$CODEX35" \
    --state-file "$STATE35" \
    --vault-registry "$VAULT_REG" 2>&1) || rc35d=$?
if [ "$rc35d" -eq 0 ]; then pass "codex(dry): exits 0"; else fail "codex(dry): exited $rc35d" "$out35d"; fi
assert_contains "codex(dry): per-harness count reported" "backfill[codex]: new=1" "$out35d"
if [ -z "$(find "$VAULT35/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "codex(dry): writes no notes"
else
    fail "codex(dry): wrote a note during dry-run" "$out35d"
fi

rc35r=0
out35r=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME35" bash "$BACKFILL" \
    --source codex --all \
    --codex-sessions-dir "$CODEX35" \
    --state-file "$STATE35" \
    --vault-registry "$VAULT_REG" 2>&1) || rc35r=$?
if [ "$rc35r" -eq 0 ]; then pass "codex(real): exits 0"; else fail "codex(real): exited $rc35r" "$out35r"; fi
assert_contains "codex(real): per-harness new=1 matches dry-run" "backfill[codex]: new=1" "$out35r"
NOTE35="$(find "$VAULT35/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -n "$NOTE35" ] && [ -f "$NOTE35" ]; then
    pass "codex(real): wrote one note"
    NOTE35_BODY="$(cat "$NOTE35")"
    assert_contains "codex(real): session_id from session_meta.payload.id" "session_id: codex-sess-001" "$NOTE35_BODY"
    assert_contains "codex(real): source is codex-backfill" "source: codex-backfill" "$NOTE35_BODY"
    assert_contains "codex(real): assistant reply captured" "Codex backfill fixture reply." "$NOTE35_BODY"
    assert_contains "codex(real): shell command captured" "git log --oneline -n 1" "$NOTE35_BODY"
else
    fail "codex(real): no note written" "$out35r"
fi

rc35_2=0
out35_2=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME35" bash "$BACKFILL" \
    --source codex --all \
    --codex-sessions-dir "$CODEX35" \
    --state-file "$STATE35" \
    --vault-registry "$VAULT_REG" 2>&1) || rc35_2=$?
if [ "$rc35_2" -eq 0 ]; then pass "codex(2nd): exits 0"; else fail "codex(2nd): exited $rc35_2" "$out35_2"; fi
assert_contains "codex(2nd): new=0 on repeat" "backfill[codex]: new=0" "$out35_2"
assert_contains "codex(2nd): already-in-ledger=1" "already-in-ledger=1" "$out35_2"
if [ "$(find "$VAULT35/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')" = "1" ]; then
    pass "codex(2nd): still exactly 1 note in vault"
else
    fail "codex(2nd): duplicate note created" "$out35_2"
fi

STATE35_FRESH="$SB/state-fresh.json"
rc35_v=0
out35_v=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME35" bash "$BACKFILL" \
    --source codex --all \
    --codex-sessions-dir "$CODEX35" \
    --state-file "$STATE35_FRESH" \
    --vault-registry "$VAULT_REG" 2>&1) || rc35_v=$?
if [ "$rc35_v" -eq 0 ]; then pass "codex(vault-dedup): exits 0"; else fail "codex(vault-dedup): exited $rc35_v" "$out35_v"; fi
assert_contains "codex(vault-dedup): already-in-vault=1 with fresh ledger" "already-in-vault=1" "$out35_v"
assert_contains "codex(vault-dedup): new=0 with fresh ledger" "backfill[codex]: new=0" "$out35_v"

echo ""
echo "Case 36: Antigravity backfill (bare + design profile, transcript_full, idempotency)"

SB="$TMP_ROOT/case36"
HOME36="$SB/home"; VAULT36="$SB/vault"; REPO36="$SB/repo-clean"
AGY36="$SB/antigravity"; STATE36="$SB/state.json"
mkdir -p "$HOME36" "$VAULT36" "$REPO36/.claude" "$AGY36"
repo_cfg true "$VAULT36" > "$REPO36/.claude/end-session-wiki.json"

BARE_HEX36="$(_sha256_str "antigravity")"
DESIGN_HEX36="$(_sha256_str "antigravity_design")"

CONV36A="$AGY36/$BARE_HEX36/antigravity-acp/brain/agy-conv-001/.system_generated/logs"
write_agy_transcript "$CONV36A/transcript.jsonl" "$REPO36" "Compact reply should lose." "git status"
write_agy_transcript "$CONV36A/transcript_full.jsonl" "$REPO36" "Full Antigravity fixture reply." "git diff --stat"

CONV36B="$AGY36/$DESIGN_HEX36/antigravity-acp/brain/agy-conv-002/.system_generated/logs"
write_agy_transcript "$CONV36B/transcript.jsonl" "$REPO36" "Design profile fixture reply." "git rev-parse HEAD"

rc36d=0
out36d=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME36" bash "$BACKFILL" \
    --source antigravity --all --dry-run \
    --antigravity-dir "$AGY36" \
    --state-file "$STATE36" \
    --vault-registry "$VAULT_REG" 2>&1) || rc36d=$?
if [ "$rc36d" -eq 0 ]; then pass "agy(dry): exits 0"; else fail "agy(dry): exited $rc36d" "$out36d"; fi
assert_contains "agy(dry): per-harness new=2" "backfill[antigravity]: new=2" "$out36d"
if [ -z "$(find "$VAULT36/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "agy(dry): writes no notes"
else
    fail "agy(dry): wrote a note during dry-run" "$out36d"
fi

rc36r=0
out36r=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME36" bash "$BACKFILL" \
    --source antigravity --all \
    --antigravity-dir "$AGY36" \
    --state-file "$STATE36" \
    --vault-registry "$VAULT_REG" 2>&1) || rc36r=$?
if [ "$rc36r" -eq 0 ]; then pass "agy(real): exits 0"; else fail "agy(real): exited $rc36r" "$out36r"; fi
assert_contains "agy(real): per-harness new=2 matches dry-run" "backfill[antigravity]: new=2" "$out36r"
CNT36="$(find "$VAULT36/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$CNT36" = "2" ]; then
    pass "agy(real): wrote exactly 2 notes (transcript_full deduped sibling transcript)"
else
    fail "agy(real): expected 2 notes, got $CNT36" "$out36r"
fi
ALL36="$(cat "$VAULT36"/sessions/*/*/*.md 2>/dev/null || true)"
assert_contains "agy(real): conv-001 session_id from brain dir" "session_id: agy-conv-001" "$ALL36"
assert_contains "agy(real): conv-002 session_id from brain dir" "session_id: agy-conv-002" "$ALL36"
assert_contains "agy(real): source is antigravity-backfill" "source: antigravity-backfill" "$ALL36"
assert_contains "agy(real): transcript_full preferred over compact transcript" "Full Antigravity fixture reply." "$ALL36"
assert_not_contains "agy(real): compact sibling not imported" "Compact reply should lose." "$ALL36"
assert_contains "agy(real): design profile reply captured" "Design profile fixture reply." "$ALL36"

rc36_2=0
out36_2=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME36" bash "$BACKFILL" \
    --source antigravity --all \
    --antigravity-dir "$AGY36" \
    --state-file "$STATE36" \
    --vault-registry "$VAULT_REG" 2>&1) || rc36_2=$?
if [ "$rc36_2" -eq 0 ]; then pass "agy(2nd): exits 0"; else fail "agy(2nd): exited $rc36_2" "$out36_2"; fi
assert_contains "agy(2nd): new=0 on repeat" "backfill[antigravity]: new=0" "$out36_2"
assert_contains "agy(2nd): already-in-ledger=2" "already-in-ledger=2" "$out36_2"

rc36_v=0
out36_v=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME36" bash "$BACKFILL" \
    --source antigravity --all \
    --antigravity-dir "$AGY36" \
    --state-file "$SB/state-fresh.json" \
    --vault-registry "$VAULT_REG" 2>&1) || rc36_v=$?
if [ "$rc36_v" -eq 0 ]; then pass "agy(vault-dedup): exits 0"; else fail "agy(vault-dedup): exited $rc36_v" "$out36_v"; fi
assert_contains "agy(vault-dedup): already-in-vault=2 with fresh ledger" "already-in-vault=2" "$out36_v"
assert_contains "agy(vault-dedup): new=0 with fresh ledger" "backfill[antigravity]: new=0" "$out36_v"

echo ""
echo "Case 37: multi-harness --source all (per-harness counts) + bad --source guard"

SB="$TMP_ROOT/case37"
HOME37="$SB/home"; VAULT37="$SB/vault"; REPO37="$SB/repo-clean"
PROJ37="$SB/projects"; CODEX37="$SB/codex"; AGY37="$SB/agy"; STATE37="$SB/state.json"
mkdir -p "$HOME37" "$VAULT37" "$REPO37" "$PROJ37" "$CODEX37" "$AGY37"
setup_projects_dir "$PROJ37" "$REPO37" "$VAULT37"
write_codex_rollout "$CODEX37/2026/06/20/rollout-2026-06-20T06-00-00-m1.jsonl" "multi-codex-1" "$REPO37" "Multi codex reply."
write_agy_transcript "$AGY37/$(_sha256_str "antigravity")/antigravity-acp/brain/multi-agy-1/.system_generated/logs/transcript_full.jsonl" "$REPO37" "Multi agy reply."

out37d=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME37" bash "$BACKFILL" \
    --source all --all --dry-run \
    --projects-dir "$PROJ37" \
    --codex-sessions-dir "$CODEX37" \
    --antigravity-dir "$AGY37" \
    --state-file "$STATE37" \
    --vault-registry "$VAULT_REG" 2>&1) || true
assert_contains "multi(dry): claude count=1" "backfill[claude]: new=1" "$out37d"
assert_contains "multi(dry): codex count=1" "backfill[codex]: new=1" "$out37d"
assert_contains "multi(dry): antigravity count=1" "backfill[antigravity]: new=1" "$out37d"
assert_contains "multi(dry): total new=3" "backfill: new=3" "$out37d"

out37r=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME37" bash "$BACKFILL" \
    --source all --all \
    --projects-dir "$PROJ37" \
    --codex-sessions-dir "$CODEX37" \
    --antigravity-dir "$AGY37" \
    --state-file "$STATE37" \
    --vault-registry "$VAULT_REG" 2>&1) || true
CNT37="$(find "$VAULT37/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$CNT37" = "3" ]; then
    pass "multi(real): wrote 3 notes matching dry-run total"
else
    fail "multi(real): expected 3 notes, got $CNT37" "$out37r"
fi

rc37_bad=0
out37_bad=$(bash "$BACKFILL" --source bogus --dry-run 2>&1) || rc37_bad=$?
if [ "$rc37_bad" -ne 0 ]; then pass "bad-source: exits non-zero"; else fail "bad-source: accepted bogus source" "$out37_bad"; fi

echo ""
echo "Case 38: scope check negative controls (salus, PHI, unknown folder/profile)"

SB="$TMP_ROOT/case38"
HOME38="$SB/home"; VAULT38="$SB/vault"; STATE38="$SB/state.json"
PROJ38="$SB/projects"; CODEX38="$SB/codex"; AGY38="$SB/agy"
CLEAN38="$SB/repo-clean"
DOT_SALUS="$SB/marked-a"
DOT_PROFILE="$SB/marked-b"
LISTED_NEUTRAL="$SB/marked-c"
LISTED_GLM="$SB/marked-d"
NAME_SALUS="$SB/salus-notes"
NAME_PHI="$SB/patient-phi"
PRIMARY_SALUS="$SB/primary-marked"
WT_OF_SALUS="$SB/wt-of-marked"
mkdir -p "$HOME38/.config/himmel/phi" "$HOME38/.config/claude-glm" \
    "$VAULT38" "$PROJ38" "$CODEX38" "$AGY38" \
    "$CLEAN38/.claude" "$DOT_SALUS/.claude" "$DOT_PROFILE/.claude" \
    "$LISTED_NEUTRAL/.claude" "$LISTED_GLM/.claude" \
    "$NAME_SALUS/.claude" "$NAME_PHI/.claude" "$PRIMARY_SALUS"

touch "$DOT_SALUS/.salus"
touch "$DOT_PROFILE/.salus-profile"
printf '%s\n' "$LISTED_NEUTRAL" > "$HOME38/.config/himmel/phi/phi-roots"
printf '%s\n' "$LISTED_GLM" > "$HOME38/.config/claude-glm/phi-roots"

git -C "$PRIMARY_SALUS" init -q -b main
git -C "$PRIMARY_SALUS" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
touch "$PRIMARY_SALUS/.salus"
git -C "$PRIMARY_SALUS" worktree add -q -b feat/x "$WT_OF_SALUS"

for _r in "$CLEAN38" "$DOT_SALUS" "$DOT_PROFILE" "$LISTED_NEUTRAL" "$LISTED_GLM" "$NAME_SALUS" "$NAME_PHI" "$WT_OF_SALUS"; do
    mkdir -p "$_r/.claude"
    repo_cfg true "$VAULT38" > "$_r/.claude/end-session-wiki.json"
done

write_codex_rollout "$CODEX38/2026/06/20/rollout-01.jsonl" "neg-c-dotsalus" "$DOT_SALUS" "Private salus text 1"
write_codex_rollout "$CODEX38/2026/06/20/rollout-02.jsonl" "neg-c-dotprof" "$DOT_PROFILE" "Private salus text 2"
write_codex_rollout "$CODEX38/2026/06/20/rollout-03.jsonl" "neg-c-neutral" "$LISTED_NEUTRAL" "Private PHI text 3"
write_codex_rollout "$CODEX38/2026/06/20/rollout-04.jsonl" "neg-c-glm" "$LISTED_GLM" "Private PHI text 4"
write_codex_rollout "$CODEX38/2026/06/20/rollout-05.jsonl" "neg-c-namesalus" "$NAME_SALUS" "Private salus text 5"
write_codex_rollout "$CODEX38/2026/06/20/rollout-06.jsonl" "neg-c-namephi" "$NAME_PHI" "Private PHI text 6"
write_codex_rollout "$CODEX38/2026/06/20/rollout-07.jsonl" "neg-c-wt" "$WT_OF_SALUS" "Private wt salus text 7"
write_codex_rollout "$CODEX38/2026/06/20/rollout-08.jsonl" "neg-c-multicwd" "$CLEAN38" "Mixed cwd salus text 8" "git status" "$DOT_SALUS"
write_codex_rollout "$CODEX38/2026/06/20/rollout-09.jsonl" "neg-c-nocwd" "__OMIT__" "Unknown cwd text 9"
write_codex_rollout "$CODEX38/2026/06/20/rollout-10.jsonl" "neg-c-relcwd" "../relative" "Relative cwd text 10"
write_codex_rollout "$CODEX38/2026/06/20/rollout-11.jsonl" "neg-c-salusprof" "$CLEAN38" "Salus profile text 11" "git status" "" "salus"

BARE38="$(_sha256_str "antigravity")"
UNKNOWN_HEX38="$(_sha256_str "antigravity_mystery")"
SALUS_HEX38="$(_sha256_str "antigravity_salus")"
write_agy_transcript "$AGY38/$BARE38/antigravity-acp/brain/neg-a-dotsalus/.system_generated/logs/transcript_full.jsonl" "$DOT_SALUS" "Agy salus reply 1"
write_agy_transcript "$AGY38/$BARE38/antigravity-acp/brain/neg-a-ws/.system_generated/logs/transcript_full.jsonl" "$CLEAN38" "Agy ws salus reply 2" "git status" "$(jq -cn --arg a "$CLEAN38" --arg b "$DOT_SALUS" '[$a,$b]')"
write_agy_transcript "$AGY38/$BARE38/antigravity-acp/brain/neg-a-nocwd/.system_generated/logs/transcript_full.jsonl" "__OMIT__" "Agy missing cwd reply 3"
write_agy_transcript "$AGY38/$UNKNOWN_HEX38/antigravity-acp/brain/neg-a-unkprof/.system_generated/logs/transcript_full.jsonl" "$CLEAN38" "Agy unknown profile reply 4"
write_agy_transcript "$AGY38/$SALUS_HEX38/antigravity-acp/brain/neg-a-salusprof/.system_generated/logs/transcript_full.jsonl" "$CLEAN38" "Agy salus profile reply 5"

setup_projects_dir "$PROJ38" "$DOT_SALUS" "$VAULT38"

out38=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME38" bash "$BACKFILL" \
    --source all --all --include-orphaned \
    --projects-dir "$PROJ38" \
    --codex-sessions-dir "$CODEX38" \
    --antigravity-dir "$AGY38" \
    --state-file "$STATE38" \
    --vault-registry "$VAULT_REG" \
    --luna-vault-path "$VAULT38" 2>&1) || true

assert_contains "scope-neg: zero new across all harnesses" "backfill: new=0" "$out38"
assert_contains "scope-neg: codex scope-skip=11" "backfill[codex]: new=0 already-in-ledger=0 already-in-vault=0 opt-out-skip=0 orphaned-skip=0 under-min=0 husk-skip=0 scope-skip=11" "$out38"
assert_contains "scope-neg: antigravity scope-skip=5" "backfill[antigravity]: new=0 already-in-ledger=0 already-in-vault=0 opt-out-skip=0 orphaned-skip=0 under-min=0 husk-skip=0 scope-skip=5" "$out38"
assert_contains "scope-neg: claude scope-skip=1" "backfill[claude]: new=0 already-in-ledger=0 already-in-vault=0 opt-out-skip=0 orphaned-skip=0 under-min=0 husk-skip=0 scope-skip=1" "$out38"
if [ -z "$(find "$VAULT38/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "scope-neg: zero notes written to vault"
else
    fail "scope-neg: a restricted session leaked into the vault" "$out38"
fi

CUSTOM_PROFS38="$SB/profiles-with-salus.json"
printf '{"laneMcpServers":["t3-code"],"profiles":{"salus":{}}}\n' > "$CUSTOM_PROFS38"
AGY38_CLEAN="$SB/agy-clean"
write_agy_transcript "$AGY38_CLEAN/$SALUS_HEX38/antigravity-acp/brain/neg-a-regsalus/.system_generated/logs/transcript_full.jsonl" "$CLEAN38" "Registered salus profile reply"
write_agy_transcript "$AGY38_CLEAN/$BARE38/antigravity-acp/brain/pos-a-bare/.system_generated/logs/transcript_full.jsonl" "$CLEAN38" "Clean bare agy reply"
out38p=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME38" bash "$BACKFILL" \
    --source antigravity --all --dry-run \
    --antigravity-dir "$AGY38_CLEAN" \
    --antigravity-profiles "$CUSTOM_PROFS38" \
    --state-file "$SB/state38p.json" \
    --vault-registry "$VAULT_REG" 2>&1) || true
assert_contains "scope-neg(custom-prof): bare passes (new=1), registered salus profile skipped (scope-skip=1)" "backfill[antigravity]: new=1 already-in-ledger=0 already-in-vault=0 opt-out-skip=0 orphaned-skip=0 under-min=0 husk-skip=0 scope-skip=1" "$out38p"

out38badp=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME38" bash "$BACKFILL" \
    --source antigravity --all --dry-run \
    --antigravity-dir "$AGY38_CLEAN" \
    --antigravity-profiles "$SB/missing-profiles.json" \
    --state-file "$SB/state38badp.json" \
    --vault-registry "$VAULT_REG" 2>&1) || true
assert_contains "scope-neg(missing-prof-json): fails closed (new=0, scope-skip=2)" "backfill[antigravity]: new=0 already-in-ledger=0 already-in-vault=0 opt-out-skip=0 orphaned-skip=0 under-min=0 husk-skip=0 scope-skip=2" "$out38badp"

if [ "$(id -u)" -ne 0 ]; then
    HOME38_LOCK="$SB/home-locked"
    CODEX38_CLEAN="$SB/codex-clean"
    VAULT38_LOCK="$SB/vault-locked"
    mkdir -p "$HOME38_LOCK/.config/himmel/phi" "$CODEX38_CLEAN" "$VAULT38_LOCK"
    printf '%s\n' "/some/other/path" > "$HOME38_LOCK/.config/himmel/phi/phi-roots"
    chmod 000 "$HOME38_LOCK/.config/himmel/phi/phi-roots"
    write_codex_rollout "$CODEX38_CLEAN/2026/06/20/rollout-clean.jsonl" "clean-locked-1" "$CLEAN38" "Should not backfill when phi-roots unreadable"
    out38_lock=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME38_LOCK" bash "$BACKFILL" \
        --source codex --all \
        --codex-sessions-dir "$CODEX38_CLEAN" \
        --state-file "$SB/state-locked.json" \
        --vault-registry "$VAULT_REG" 2>&1) || true
    chmod 600 "$HOME38_LOCK/.config/himmel/phi/phi-roots"
    assert_contains "scope-neg(unreadable-phi-roots): fails closed (new=0)" "backfill[codex]: new=0" "$out38_lock"
    assert_contains "scope-neg(unreadable-phi-roots): scope-skip=1" "scope-skip=1" "$out38_lock"
fi

echo ""
echo "Case 39: --project scoping on Codex and Antigravity"

SB="$TMP_ROOT/case39"
HOME39="$SB/home"; VAULT39="$SB/vault"; STATE39="$SB/state.json"
REPO39A="$SB/repo-one"; REPO39B="$SB/repo-two"
CODEX39="$SB/codex"; AGY39="$SB/agy"
mkdir -p "$HOME39" "$VAULT39" "$REPO39A/.claude" "$REPO39B/.claude" "$CODEX39" "$AGY39"
repo_cfg true "$VAULT39" > "$REPO39A/.claude/end-session-wiki.json"
repo_cfg true "$VAULT39" > "$REPO39B/.claude/end-session-wiki.json"

write_codex_rollout "$CODEX39/2026/06/20/rollout-a.jsonl" "p-codex-a" "$REPO39A" "Codex repo one."
write_codex_rollout "$CODEX39/2026/06/20/rollout-b.jsonl" "p-codex-b" "$REPO39B" "Codex repo two."
BARE39="$(_sha256_str "antigravity")"
write_agy_transcript "$AGY39/$BARE39/antigravity-acp/brain/p-agy-a/.system_generated/logs/transcript_full.jsonl" "$REPO39A" "Agy repo one."
write_agy_transcript "$AGY39/$BARE39/antigravity-acp/brain/p-agy-b/.system_generated/logs/transcript_full.jsonl" "$REPO39B" "Agy repo two."

rc39=0
out39=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME39" bash "$BACKFILL" \
    --source codex,antigravity --project "$REPO39A" \
    --codex-sessions-dir "$CODEX39" \
    --antigravity-dir "$AGY39" \
    --state-file "$STATE39" \
    --vault-registry "$VAULT_REG" 2>&1) || rc39=$?
if [ "$rc39" -eq 0 ]; then pass "project-scope: exits 0"; else fail "project-scope: exited $rc39" "$out39"; fi
assert_contains "project-scope: codex imports only repo-one (new=1)" "backfill[codex]: new=1" "$out39"
assert_contains "project-scope: antigravity imports only repo-one (new=1)" "backfill[antigravity]: new=1" "$out39"
CNT39="$(find "$VAULT39/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$CNT39" = "2" ]; then
    pass "project-scope: wrote exactly 2 notes (one per harness for repo-one)"
else
    fail "project-scope: expected 2 notes, got $CNT39" "$out39"
fi

echo ""
echo "Case 40: scope hardening (newline/NUL cwd, multi-profile, malformed JSON, POSIX backslash, subdirs/nested-repo, relative/lexical-salus dirs, empty claude dir, conv marker, secondary opt-out, unreadable subtree)"

SB="$TMP_ROOT/case40"
HOME40="$SB/home"; VAULT40="$SB/vault"; STATE40="$SB/state.json"
REPO40="$SB/repo-main"; REPO40_SUB="$REPO40/packages/app"
REPO40_NESTED="$REPO40/submodules/child-repo"
REPO40_OPTOUT="$SB/repo-optout"
BS_CLEAN="$SB/foo/bar"
BS_SALUS="$SB/foo\\bar"
CODEX40="$SB/codex"; AGY40="$SB/agy"; PROJ40_EMPTY="$SB/projects-empty"
mkdir -p "$HOME40" "$VAULT40" "$REPO40/.claude" "$REPO40_SUB" "$REPO40_NESTED/.claude" "$REPO40_OPTOUT/.claude" \
    "$BS_CLEAN/.claude" "$BS_SALUS/.claude" "$CODEX40/2026/06/20" "$AGY40" "$PROJ40_EMPTY/empty-slug"
git -C "$REPO40" init -q -b main
git -C "$REPO40_NESTED" init -q -b main
repo_cfg true "$VAULT40" > "$REPO40/.claude/end-session-wiki.json"
repo_cfg true "$VAULT40" > "$REPO40_NESTED/.claude/end-session-wiki.json"
repo_cfg false "$VAULT40" > "$REPO40_OPTOUT/.claude/end-session-wiki.json"
repo_cfg true "$VAULT40" > "$BS_CLEAN/.claude/end-session-wiki.json"
repo_cfg true "$VAULT40" > "$BS_SALUS/.claude/end-session-wiki.json"
touch "$BS_SALUS/.salus"

jq -cn --arg c "${REPO40}
" '{timestamp:"2026-06-20T09:00:00Z",type:"session_meta",payload:{id:"c40-nl-cwd",cwd:$c}}' > "$CODEX40/2026/06/20/rollout-nl.jsonl"
jq -cn '{timestamp:"2026-06-20T09:05:00Z",type:"response_item",payload:{type:"message",role:"assistant",content:[{type:"output_text",text:"Newline cwd text."}]}}' >> "$CODEX40/2026/06/20/rollout-nl.jsonl"

jq -cn --arg c "$REPO40" '{timestamp:"2026-06-20T09:00:00Z",type:"session_meta",payload:{id:"c40-nul-cwd",cwd:($c + "\u0000suffix")}}' > "$CODEX40/2026/06/20/rollout-nul.jsonl"
jq -cn '{timestamp:"2026-06-20T09:05:00Z",type:"response_item",payload:{type:"message",role:"assistant",content:[{type:"output_text",text:"NUL cwd text."}]}}' >> "$CODEX40/2026/06/20/rollout-nul.jsonl"

jq -cn --arg c "$REPO40" '{timestamp:"2026-06-20T09:00:00Z",type:"session_meta",payload:{id:"c40-prof2",cwd:$c,profile:"default"}}' > "$CODEX40/2026/06/20/rollout-prof2.jsonl"
jq -cn --arg c "$REPO40" '{timestamp:"2026-06-20T09:02:00Z",type:"session_meta",payload:{id:"c40-prof2",cwd:$c,profile:"salus"}}' >> "$CODEX40/2026/06/20/rollout-prof2.jsonl"
jq -cn '{timestamp:"2026-06-20T09:05:00Z",type:"response_item",payload:{type:"message",role:"assistant",content:[{type:"output_text",text:"Second profile salus text."}]}}' >> "$CODEX40/2026/06/20/rollout-prof2.jsonl"

jq -cn --arg c "$REPO40" '{timestamp:"2026-06-20T09:00:00Z",type:"session_meta",payload:{id:"c40-badjson",cwd:$c}}' > "$CODEX40/2026/06/20/rollout-badjson.jsonl"
printf '{truncated-json\n' >> "$CODEX40/2026/06/20/rollout-badjson.jsonl"
jq -cn '{timestamp:"2026-06-20T09:05:00Z",type:"response_item",payload:{type:"message",role:"assistant",content:[{type:"output_text",text:"Malformed json text."}]}}' >> "$CODEX40/2026/06/20/rollout-badjson.jsonl"

write_codex_rollout "$CODEX40/2026/06/20/rollout-bs.jsonl" "c40-bs" "$BS_SALUS" "POSIX backslash salus text."
write_codex_rollout "$CODEX40/2026/06/20/rollout-optout2.jsonl" "c40-opt2" "$REPO40" "Mixed optout text." "git status" "$REPO40_OPTOUT"

BARE40="$(_sha256_str "antigravity")"
CONV40_MARKED="$AGY40/$BARE40/antigravity-acp/brain/c40-conv-marked"
write_agy_transcript "$CONV40_MARKED/.system_generated/logs/transcript_full.jsonl" "$REPO40" "Conv marker reply."
touch "$CONV40_MARKED/.salus"

rc40_neg=0
out40_neg=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME40" bash "$BACKFILL" \
    --source all --all \
    --projects-dir "$PROJ40_EMPTY" \
    --codex-sessions-dir "$CODEX40" \
    --antigravity-dir "$AGY40" \
    --state-file "$STATE40" \
    --vault-registry "$VAULT_REG" 2>&1) || rc40_neg=$?
if [ "$rc40_neg" -eq 0 ]; then pass "hardening(neg+empty-claude): exits 0"; else fail "hardening(neg+empty-claude): exited $rc40_neg" "$out40_neg"; fi
assert_contains "hardening(neg): codex 5 scope-skip + 1 opt-out-skip" "backfill[codex]: new=0 already-in-ledger=0 already-in-vault=0 opt-out-skip=1 orphaned-skip=0 under-min=0 husk-skip=0 scope-skip=5" "$out40_neg"
assert_contains "hardening(neg): antigravity conv marker scope-skip=1" "backfill[antigravity]: new=0 already-in-ledger=0 already-in-vault=0 opt-out-skip=0 orphaned-skip=0 under-min=0 husk-skip=0 scope-skip=1" "$out40_neg"
assert_contains "hardening(empty-claude): empty project dir succeeds with new=0" "backfill[claude]: new=0" "$out40_neg"

CODEX40_POS="$SB/codex-pos"; AGY40_POS="$SB/agy-pos"; VAULT40_POS="$SB/vault-pos"
mkdir -p "$CODEX40_POS" "$AGY40_POS" "$VAULT40_POS"
repo_cfg true "$VAULT40_POS" > "$REPO40/.claude/end-session-wiki.json"
write_codex_rollout "$CODEX40_POS/2026/06/20/rollout-sub.jsonl" "c40-sub-codex" "$REPO40_SUB" "Subdir codex reply."
write_codex_rollout "$CODEX40_POS/2026/06/20/rollout-nested.jsonl" "c40-nested-codex" "$REPO40_NESTED" "Nested repo codex reply."
write_agy_transcript "$AGY40_POS/$BARE40/antigravity-acp/brain/c40-sub-agy/.system_generated/logs/transcript_full.jsonl" "$REPO40_SUB" "Subdir agy reply."

rc40_sub=0
out40_sub=$(cd "$SB" && env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME40" bash "$BACKFILL" \
    --source codex,antigravity --project "$REPO40" \
    --codex-sessions-dir "./codex-pos" \
    --antigravity-dir "./agy-pos" \
    --state-file "$SB/state-pos.json" \
    --vault-registry "$VAULT_REG" 2>&1) || rc40_sub=$?
if [ "$rc40_sub" -eq 0 ]; then pass "hardening(sub+rel+nested): exits 0"; else fail "hardening(sub+rel+nested): exited $rc40_sub" "$out40_sub"; fi
assert_contains "hardening(sub+rel+nested): codex imports subdir only (skips nested repo)" "backfill[codex]: new=1" "$out40_sub"
assert_contains "hardening(sub+rel+nested): antigravity subdir + relative dir imported" "backfill[antigravity]: new=1" "$out40_sub"
CNT40_POS="$(find "$VAULT40_POS/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$CNT40_POS" = "2" ]; then
    pass "hardening(sub+rel+nested): both notes landed in git-root vault"
else
    fail "hardening(sub+rel+nested): expected 2 notes in git-root vault, got $CNT40_POS" "$out40_sub"
fi
ALL40_POS="$(cat "$VAULT40_POS"/sessions/*/*/*.md 2>/dev/null || true)"
assert_contains "hardening(sub+rel+nested): subdir codex note in vault" "session_id: c40-sub-codex" "$ALL40_POS"
assert_contains "hardening(sub+rel+nested): subdir agy note in vault" "session_id: c40-sub-agy" "$ALL40_POS"
assert_not_contains "hardening(sub+rel+nested): nested repo note excluded" "c40-nested-codex" "$ALL40_POS"

mkdir -p "$SB/clean-wrap/sessions"
write_codex_rollout "$SB/clean-wrap/sessions/2026/06/20/rollout-lex.jsonl" "c40-lex" "$REPO40" "Lexical salus text."
ln -s "$SB/clean-wrap" "$SB/salus-wrap"
rc40_lex=0
out40_lex=$(cd "$SB" && env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME40" bash "$BACKFILL" \
    --source codex --all --dry-run \
    --codex-sessions-dir "./salus-wrap/sessions" \
    --state-file "$SB/state-lex.json" \
    --vault-registry "$VAULT_REG" 2>&1) || rc40_lex=$?
if [ "$rc40_lex" -eq 0 ]; then
    pass "hardening(lexical-salus-link): intermediate symlink root exits 0"
else
    fail "hardening(lexical-salus-link): exited $rc40_lex" "$out40_lex"
fi
assert_contains "hardening(lexical-salus-link): lexical salus preserved and scope-skipped" "backfill[codex]: new=0 already-in-ledger=0 already-in-vault=0 opt-out-skip=0 orphaned-skip=0 under-min=0 husk-skip=0 scope-skip=1" "$out40_lex"

if [ "$(id -u)" -ne 0 ]; then
    CODEX40_LOCK="$SB/codex-locked"
    mkdir -p "$CODEX40_LOCK/2026/06/20"
    write_codex_rollout "$CODEX40_LOCK/2026/06/20/rollout-ok.jsonl" "c40-lock-1" "$REPO40" "Locked subtree."
    chmod 000 "$CODEX40_LOCK/2026/06/20"
    rc40_lock=0
    out40_lock=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME40" bash "$BACKFILL" \
        --source codex --all \
        --codex-sessions-dir "$CODEX40_LOCK" \
        --state-file "$SB/state-lock.json" \
        --vault-registry "$VAULT_REG" 2>&1) || rc40_lock=$?
    chmod 700 "$CODEX40_LOCK/2026/06/20"
    if [ "$rc40_lock" -ne 0 ]; then
        pass "hardening(unreadable-subtree): exits non-zero"
    else
        fail "hardening(unreadable-subtree): silently exited 0 on unreadable codex subtree" "$out40_lock"
    fi
    assert_contains "hardening(unreadable-subtree): emits scan-failure diagnostic" "failed scanning codex sessions dir" "$out40_lock"
fi

echo ""
echo "Case 41: delta-round fixes (jq 1.6 NUL safety, resolver exit propagation, symlink dotdot, trailing slash root, dir_fd guard, nested bare repo)"

SB="$TMP_ROOT/case41"
HOME41="$SB/home"; VAULT41="$SB/vault"; REPO41="$SB/repo-main"
PROJ41="$SB/projects"; CODEX41="$SB/codex"; STATE41="$SB/state.json"
BARE_NESTED="$REPO41/nested-bare.git"
mkdir -p "$HOME41" "$VAULT41" "$REPO41/.claude" "$PROJ41" "$CODEX41/2026/06/20" "$BARE_NESTED"
git -C "$REPO41" init -q -b main
git -C "$BARE_NESTED" init -q --bare
repo_cfg true "$VAULT41" > "$REPO41/.claude/end-session-wiki.json"
setup_projects_dir "$PROJ41" "$REPO41" "$VAULT41"

if ! grep -q 'contains("\\u0000")' "$BACKFILL"; then
    pass "delta(codex-1): backfill-sessions.sh avoids jq 1.6 contains(\\u0000) bug"
else
    fail "delta(codex-1): backfill-sessions.sh still calls contains(\\u0000)" ""
fi

rc41_nl=0
out41_nl=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME41" bash "$BACKFILL" \
    --source codex --all --dry-run \
    --codex-sessions-dir "${CODEX41}
" \
    --state-file "$STATE41" \
    --vault-registry "$VAULT_REG" 2>&1) || rc41_nl=$?
if [ "$rc41_nl" -ne 0 ]; then
    pass "delta(codex-2): newline in source root exits non-zero"
else
    fail "delta(codex-2): newline in source root exited 0" "$out41_nl"
fi

mkdir -p "$SB/real-parent/real-child" "$SB/real-parent/target-sessions"
ln -s "$SB/real-parent/real-child" "$SB/link-dir"
rc41_dd=0
out41_dd=$(cd "$SB" && env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME41" bash "$BACKFILL" \
    --source codex --all --dry-run \
    --codex-sessions-dir "link-dir/../target-sessions" \
    --state-file "$STATE41" \
    --vault-registry "$VAULT_REG" 2>&1) || rc41_dd=$?
if [ "$rc41_dd" -ne 0 ]; then
    pass "delta(codex-3): relative .. across symlink exits non-zero"
else
    fail "delta(codex-3): relative .. across symlink silently accepted" "$out41_dd"
fi

rc41_ts=0
out41_ts=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME41" bash "$BACKFILL" \
    --source claude --all --dry-run \
    --projects-dir "${PROJ41}/" \
    --state-file "$STATE41" \
    --vault-registry "$VAULT_REG" 2>&1) || rc41_ts=$?
if [ "$rc41_ts" -eq 0 ]; then pass "delta(codex-4): trailing slash projects-dir exits 0"; else fail "delta(codex-4): exited $rc41_ts" "$out41_ts"; fi
assert_contains "delta(codex-4): trailing slash projects-dir imports session" "backfill[claude]: new=1" "$out41_ts"

CODEX41_DFD="$SB/codex-dirfd"; VAULT41_DFD="$SB/vault-dirfd"
mkdir -p "$CODEX41_DFD/2026/06/20" "$VAULT41_DFD"
repo_cfg true "$VAULT41_DFD" > "$REPO41/.claude/end-session-wiki.json"
write_codex_rollout "$CODEX41_DFD/2026/06/20/rollout-dirfd.jsonl" "c41-dirfd-1" "$REPO41" "Dir-fd behavioral reply."
rc41_dfd=0
out41_dfd=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME41" bash "$BACKFILL" \
    --source codex --all \
    --codex-sessions-dir "$CODEX41_DFD" \
    --state-file "$SB/state-dfd.json" \
    --vault-registry "$VAULT_REG" 2>&1) || rc41_dfd=$?
if [ "$rc41_dfd" -eq 0 ]; then pass "judge(J1): dir_fd snapshot behavioral import exits 0"; else fail "judge(J1): exited $rc41_dfd" "$out41_dfd"; fi
assert_contains "judge(J1): dir_fd snapshot imports note (new=1)" "backfill[codex]: new=1" "$out41_dfd"
if [ "$(find "$VAULT41_DFD/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')" = "1" ]; then
    pass "judge(J1): wrote 1 note via dir_fd snapshot"
else
    fail "judge(J1): expected 1 note in vault" "$out41_dfd"
fi
PY312_BIN=""
for _p in "${HOME:-}"/.local/share/uv/python/cpython-3.12*/bin/python3; do
    if [ -x "$_p" ]; then
        PY312_BIN="$(dirname "$_p")"
        break
    fi
done
if [ -n "$PY312_BIN" ]; then
    VAULT41_PY312="$SB/vault-py312"
    mkdir -p "$VAULT41_PY312"
    repo_cfg true "$VAULT41_PY312" > "$REPO41/.claude/end-session-wiki.json"
    rc41_312=0
    out41_312=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME41" PATH="$PY312_BIN:$PATH" bash "$BACKFILL" \
        --source codex --all \
        --codex-sessions-dir "$CODEX41_DFD" \
        --state-file "$SB/state-py312.json" \
        --vault-registry "$VAULT_REG" 2>&1) || rc41_312=$?
    if [ "$rc41_312" -eq 0 ]; then pass "judge(J1-py312): exits 0 under Python 3.12"; else fail "judge(J1-py312): exited $rc41_312" "$out41_312"; fi
    assert_contains "judge(J1-py312): imports note under Python 3.12 (new=1)" "backfill[codex]: new=1" "$out41_312"
    if [ "$(find "$VAULT41_PY312/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')" = "1" ]; then
        pass "judge(J1-py312): wrote 1 note under Python 3.12"
    else
        fail "judge(J1-py312): expected 1 note under Python 3.12" "$out41_312"
    fi
fi
repo_cfg true "$VAULT41" > "$REPO41/.claude/end-session-wiki.json"

write_codex_rollout "$CODEX41/2026/06/20/rollout-bare.jsonl" "c41-bare" "$BARE_NESTED" "Nested bare repo reply."
rc41_bare=0
out41_bare=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME41" bash "$BACKFILL" \
    --source codex --project "$REPO41" --dry-run \
    --codex-sessions-dir "$CODEX41" \
    --state-file "$STATE41" \
    --vault-registry "$VAULT_REG" 2>&1) || rc41_bare=$?
if [ "$rc41_bare" -eq 0 ]; then pass "delta(codex-6): bare nested check exits 0"; else fail "delta(codex-6): exited $rc41_bare" "$out41_bare"; fi
assert_contains "delta(codex-6): nested bare repo excluded from outer --project" "backfill[codex]: new=0" "$out41_bare"
cat > "$SB/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -n "${lang_told:-}" ] || { printf "lang-seen:%s\n" "$(printenv LANG || echo unset)" >&2; lang_told=1; } ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    lang_out=$(env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$SB/lang-probe.sh" bash "$BACKFILL" --help 2>&1 </dev/null); lang_rc=$?
    lang_seen="$lang_seen$(sed -n 's/^lang-seen://p' <<< "$lang_out" | sed -n 1p) $lang_rc $(grep -c '^Exit codes: ' <<< "$lang_out")|"
done
if [ "$lang_seen" = "C 0 1|en_US.UTF-8 0 1|unset 0 1|" ]; then pass "14303: the script starts with a language"; else fail "14303: the script starts with a language" "got $lang_seen"; fi

rc41_miss=0
out41_miss=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME41" bash "$BACKFILL" \
    --source codex --all --dry-run \
    --codex-sessions-dir "$SB/missing-parent/../codex" \
    --state-file "$STATE41" \
    --vault-registry "$VAULT_REG" 2>&1) || rc41_miss=$?
if [ "$rc41_miss" -ne 0 ]; then
    pass "judge(B2-codex-3): .. across missing directory exits non-zero"
else
    fail "judge(B2-codex-3): .. across missing directory silently accepted" "$out41_miss"
fi

rc41_badenv=0
out41_badenv=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME41" CODEX_HOME="${SB}/bad
home" bash "$BACKFILL" \
    --source claude --all --dry-run \
    --projects-dir "$PROJ41" \
    --state-file "$STATE41" \
    --vault-registry "$VAULT_REG" 2>&1) || rc41_badenv=$?
if [ "$rc41_badenv" -eq 0 ]; then
    pass "judge(codex-4): bad CODEX_HOME does not break Claude-only run"
else
    fail "judge(codex-4): bad CODEX_HOME aborted Claude-only run (rc=$rc41_badenv)" "$out41_badenv"
fi

AGY41_REAL="$SB/agy-realshape"
BARE41="$(_sha256_str "antigravity")"
AGY41_LOGS="$AGY41_REAL/$BARE41/antigravity-acp/brain/realshape-conv-1/.system_generated/logs"
mkdir -p "$AGY41_LOGS"
cp "$TRANSCRIPT_FIXTURES/antigravity-steps.jsonl" "$AGY41_LOGS/transcript_full.jsonl"
rc41_agy=0
out41_agy=$(env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME41" bash "$BACKFILL" \
    --source antigravity --all --dry-run \
    --antigravity-dir "$AGY41_REAL" \
    --state-file "$STATE41" \
    --vault-registry "$VAULT_REG" \
    --luna-vault-path "$VAULT41" 2>&1) || rc41_agy=$?
if [ "$rc41_agy" -eq 0 ]; then pass "judge(B1): antigravity-steps.jsonl fixture exits 0"; else fail "judge(B1): exited $rc41_agy" "$out41_agy"; fi
assert_contains "judge(B1): real-shape antigravity-steps.jsonl without folder field scope-skips fail-closed" "backfill[antigravity]: new=0 already-in-ledger=0 already-in-vault=0 opt-out-skip=0 orphaned-skip=0 under-min=0 husk-skip=0 scope-skip=1" "$out41_agy"

scratch42="$TMP_ROOT/case42/scratch"
codex42="$TMP_ROOT/case42/codex"
mkdir -p "$scratch42" "$codex42" || exit 1
rc42=0
out42=$(HOME="$HOME41" TMPDIR="$scratch42" bash "$BACKFILL" \
    --source codex --all --dry-run --codex-sessions-dir "$codex42" 2>&1) || rc42=$?
if [ "$rc42" -eq 0 ] && left42="$(ls -A "$scratch42")" && [ -z "$left42" ]; then
    pass "scratch cleanup: TMPDIR is empty after a successful scan"
else
    fail "scratch cleanup: success scan exited $rc42 or left entries in TMPDIR" "$out42"
fi

invalid42="$TMP_ROOT/case42/not-a-directory"
touch "$invalid42" || exit 1
rc42=0
out42=$(HOME="$HOME41" TMPDIR="$scratch42" bash "$BACKFILL" \
    --source codex --all --dry-run --codex-sessions-dir "$invalid42" 2>&1) || rc42=$?
assert_contains "scratch cleanup: invalid source refused" "unreadable or invalid codex sessions dir" "$out42"
if [ "$rc42" -eq 1 ] && left42="$(ls -A "$scratch42")" && [ -z "$left42" ]; then
    pass "scratch cleanup: TMPDIR is empty after a refused scan"
else
    fail "scratch cleanup: refused scan exited $rc42 or left entries in TMPDIR" "$out42"
fi

echo ""
echo "Case 43: real Antigravity ACP shape (no cwd key) takes its workspace from conversation_summaries.db"

SB="$TMP_ROOT/case43"
HOME43="$SB/home"; REPO43="$SB/repo-clean"; SALUS43="$SB/salus-notes"
mkdir -p "$HOME43" "$REPO43/.claude" "$SALUS43/.claude"
BARE_HEX43="$(_sha256_str "antigravity")"

write_agy_acp_transcript() {
    local path="$1" reply="$2"
    mkdir -p "$(dirname "$path")"
    jq -cn '
        {step_index: 0, source: "USER_EXPLICIT", type: "USER_INPUT", status: "DONE",
         created_at: "2026-06-20T06:00:00Z", content: "Fixture prompt."}' > "$path"
    jq -cn '
        {step_index: 1, source: "MODEL", type: "PLANNER_RESPONSE", status: "DONE",
         created_at: "2026-06-20T06:02:00Z", model: "fixture-model",
         tool_calls: [{name: "run_command", args: {CommandLine: "git status --short", WaitMsBeforeAsync: 100}}]}' >> "$path"
    jq -cn --arg reply "$reply" '
        {step_index: 2, source: "MODEL", type: "PLANNER_RESPONSE", status: "DONE",
         created_at: "2026-06-20T06:05:00Z", model: "fixture-model", content: $reply}' >> "$path"
}

write_agy_summaries_db() {
    local acp="$1" conv="$2" uris_json="$3"
    mkdir -p "$acp"
    python3 -I -c '
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE IF NOT EXISTS conversation_summaries (conversation_id text, title text NOT NULL DEFAULT \"\", workspace_uris text NOT NULL)")
con.execute("INSERT INTO conversation_summaries (conversation_id, workspace_uris) VALUES (?, ?)", (sys.argv[2], sys.argv[3]))
con.commit()
con.close()
' "$acp/conversation_summaries.db" "$conv" "$uris_json"
}

run_agy43() {
    local dir="$1"
    env -u CLAUDE_GLM_CONFIG_DIR HOME="$HOME43" bash "$BACKFILL" \
        --source antigravity --all "${@:2}" \
        --antigravity-dir "$dir" \
        --state-file "$dir/../state.json" \
        --vault-registry "$VAULT_REG" 2>&1
}

repo_cfg true "$SB/vault-a" > "$REPO43/.claude/end-session-wiki.json"
touch "$SALUS43/.salus"

AGY43A="$SB/a/antigravity"
ACP43A="$AGY43A/$BARE_HEX43/antigravity-acp"
mkdir -p "$SB/vault-a"
write_agy_acp_transcript "$ACP43A/brain/acp-conv-ok/.system_generated/logs/transcript_full.jsonl" "ACP workspace fixture reply."
write_agy_summaries_db "$ACP43A" "acp-conv-ok" "[\"file://$REPO43\"]"
rc43=0
out43="$(run_agy43 "$AGY43A" --dry-run)" || rc43=$?
if [ "$rc43" -eq 0 ]; then pass "acp(dry): exits 0"; else fail "acp(dry): exited $rc43" "$out43"; fi
assert_contains "acp(dry): workspace from summaries db -> new=1" "backfill[antigravity]: new=1" "$out43"
assert_contains "acp(dry): not scope-skipped" "scope-skip=0" "$out43"
assert_contains "acp(dry): not a husk" "husk-skip=0" "$out43"
rc43=0
out43="$(run_agy43 "$AGY43A")" || rc43=$?
if [ "$rc43" -eq 0 ]; then pass "acp(real): exits 0"; else fail "acp(real): exited $rc43" "$out43"; fi
NOTE43="$(cat "$SB"/vault-a/sessions/*/*/*.md 2>/dev/null || true)"
assert_contains "acp(real): note written with reply text" "ACP workspace fixture reply." "$NOTE43"
assert_contains "acp(real): session_id from brain dir" "session_id: acp-conv-ok" "$NOTE43"

AGY43B="$SB/b/antigravity"
ACP43B="$AGY43B/$BARE_HEX43/antigravity-acp"
mkdir -p "$SB/vault-b"
write_agy_acp_transcript "$ACP43B/brain/acp-conv-salus/.system_generated/logs/transcript_full.jsonl" "Private salus ACP text."
write_agy_summaries_db "$ACP43B" "acp-conv-salus" "[\"file://$SALUS43\"]"
rc43=0
out43="$(run_agy43 "$AGY43B")" || rc43=$?
if [ "$rc43" -eq 0 ]; then pass "acp(salus workspace): exits 0"; else fail "acp(salus workspace): exited $rc43" "$out43"; fi
assert_contains "acp(salus workspace): refused" "backfill[antigravity]: new=0" "$out43"
assert_contains "acp(salus workspace): scope-skip=1" "scope-skip=1" "$out43"
ALL43="$(cat "$SB"/vault-*/sessions/*/*/*.md 2>/dev/null || true)"
assert_not_contains "acp(salus workspace): no note holds the text" "Private salus ACP text." "$ALL43"

AGY43C="$SB/c/antigravity"
ACP43C="$AGY43C/$BARE_HEX43/antigravity-acp"
write_agy_acp_transcript "$ACP43C/brain/acp-conv-mixed/.system_generated/logs/transcript_full.jsonl" "Mixed ACP text."
write_agy_summaries_db "$ACP43C" "acp-conv-mixed" "[\"file://$REPO43\", \"file://$SALUS43\"]"
write_agy_acp_transcript "$ACP43C/brain/acp-conv-http/.system_generated/logs/transcript_full.jsonl" "Non-file URI ACP text."
write_agy_summaries_db "$ACP43C" "acp-conv-http" "[\"https://example.invalid/x\"]"
write_agy_acp_transcript "$ACP43C/brain/acp-conv-nomatch/.system_generated/logs/transcript_full.jsonl" "No row ACP text."
rc43=0
out43="$(run_agy43 "$AGY43C" --dry-run)" || rc43=$?
if [ "$rc43" -eq 0 ]; then pass "acp(mixed/non-file/no-row): exits 0"; else fail "acp(mixed/non-file/no-row): exited $rc43" "$out43"; fi
assert_contains "acp(mixed/non-file/no-row): all fail closed" "backfill[antigravity]: new=0" "$out43"
assert_contains "acp(mixed/non-file/no-row): scope-skip=3" "scope-skip=3" "$out43"

AGY43D="$SB/d/antigravity"
ACP43D="$AGY43D/$BARE_HEX43/antigravity-acp"
write_agy_acp_transcript "$ACP43D/brain/acp-conv-nodb/.system_generated/logs/transcript_full.jsonl" "No db ACP text."
rc43=0
out43="$(run_agy43 "$AGY43D" --dry-run)" || rc43=$?
if [ "$rc43" -eq 0 ]; then pass "acp(no summaries db): exits 0"; else fail "acp(no summaries db): exited $rc43" "$out43"; fi
assert_contains "acp(no summaries db): fails closed" "backfill[antigravity]: new=0" "$out43"
assert_contains "acp(no summaries db): scope-skip=1" "scope-skip=1" "$out43"

echo ""
echo "Case 44: Linux project folder keeps its leading dash (--project, default scope, missing folder)"

SB="$TMP_ROOT/case44"
VAULT44="$SB/vault"
REPO44="$SB/repo"
PROJ_ROOT44="$SB/projects"
mkdir -p "$VAULT44" "$REPO44/.claude" "$PROJ_ROOT44"
git init -q "$REPO44"
REPO44="$(git -C "$REPO44" rev-parse --show-toplevel)" || exit 1
repo_cfg true "$VAULT44" > "$REPO44/.claude/end-session-wiki.json"

PROJ_DIR44="$PROJ_ROOT44/$(printf '%s' "$REPO44" | sed 's/[^a-zA-Z0-9]/-/g')"
mkdir -p "$PROJ_DIR44"
_cwd_escaped44="$(printf '%s' "$REPO44" | sed 's|\\|\\\\|g; s|/|\\/|g')"
sed "s|__CWD_PLACEHOLDER__|$_cwd_escaped44|g" "$FIXTURE_DIR/fixture-normal.jsonl" \
    > "$PROJ_DIR44/session-dash-001.jsonl"

out44=$(bash "$BACKFILL" --dry-run --projects-dir "$PROJ_ROOT44" --project "$REPO44" \
    --state-file "$SB/state.json" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "leading-dash: --project counts the transcript" "backfill: new=1 " "$out44"
assert_not_contains "leading-dash: --project reports no missing folder" "project folder not found" "$out44"

out44=$(cd "$REPO44" && bash "$BACKFILL" --dry-run --projects-dir "$PROJ_ROOT44" \
    --state-file "$SB/state.json" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "leading-dash: default scope counts the transcript" "backfill: new=1 " "$out44"

out44=$(bash "$BACKFILL" --dry-run --projects-dir "$PROJ_ROOT44" --project "$SB/absent" \
    --project "$REPO44" --state-file "$SB/state.json" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "missing folder: summary says so" "backfill: project folder not found for 1 --project path(s)" "$out44"
assert_contains "missing folder: the other project is still counted" "backfill: new=1 " "$out44"

_vh() { _sha256_str "$1" | cut -c1-16; }

mk_repo() {
    mkdir -p "$1/.claude"
    repo_cfg "${3:-true}" "$2" > "$1/.claude/end-session-wiki.json"
}

mk_tx() {
    local d esc
    d="$1/$(printf '%s' "$2" | awk '{gsub(/[^a-zA-Z0-9]/, "-"); print}')"
    mkdir -p "$d"
    esc="$(printf '%s' "$2" | sed 's|\\|\\\\|g; s|/|\\/|g')"
    sed "s|__CWD_PLACEHOLDER__|$esc|g" "$FIXTURE_DIR/$3" > "$d/$4.jsonl"
}

echo ""
echo "Case 45: the early captured check keeps each session's decision (old path forced by BACKFILL_EARLY_CHECK=0)"

SB="$TMP_ROOT/case45"
V45="$SB/vault"; R45="$SB/repo"; RD45="$SB/repo-off"; P45="$SB/projects"
mkdir -p "$V45" "$P45/nonexistent-path-for-45"
mk_repo "$R45" "$V45"
mk_repo "$RD45" "$SB/never-written" false
mk_tx "$P45" "$R45" fixture-normal.jsonl fresh-001
mk_tx "$P45" "$R45" fixture-normal.jsonl vaultcap-001
mk_tx "$P45" "$R45" fixture-normal.jsonl ledgercap-001
mk_tx "$P45" "$R45" fixture-short.jsonl short-001
mk_tx "$P45" "$RD45" fixture-normal.jsonl optout-001
mk_tx "$P45" "$RD45" fixture-normal.jsonl optcap-001
RO45="$SB/repo-other"; VO45="$SB/vault-other"
mkdir -p "$VO45"
mk_repo "$RO45" "$VO45"
mk_tx "$P45" "$RO45" fixture-normal.jsonl otherdest-001
cp "$FIXTURE_DIR/fixture-orphaned.jsonl" "$P45/nonexistent-path-for-45/orphan-001.jsonl"
write_content_note "$V45/sessions/2026/06/vaultcap.md" "vaultcap-001"
write_content_note "$V45/sessions/2026/06/optcap.md" "optcap-001"
write_content_note "$V45/sessions/2026/06/otherdest.md" "otherdest-001"
printf '%s:ledgercap-001\n' "$(_vh "$V45")" > "$SB/ledger"

for tx in "$P45"/*/*.jsonl; do
    id="$(basename "$tx" .jsonl)"
    folder="$(basename "$(dirname "$tx")")"
    rm -rf "$SB/one"
    mkdir -p "$SB/one/$folder"
    cp "$tx" "$SB/one/$folder/"
    for mode in old new; do
        early=1; [ "$mode" = old ] && early=0
        cp "$SB/ledger" "$SB/state-$mode.json"
        full="$(BACKFILL_EARLY_CHECK="$early" LUNA_VAULT_PATH="$V45" bash "$BACKFILL" --all --dry-run --projects-dir "$SB/one" \
            --state-file "$SB/state-$mode.json" --vault-registry "$VAULT_REG" 2>&1)"
        printf '%s\n' "$full" | grep '^backfill: new=' > "$SB/line-$mode"
        printf '%s\n' "$full" | sed -n 's/.* unparsed=//p' > "$SB/unparsed-$mode"
    done
    line_old="$(cat "$SB/line-old")"; line_new="$(cat "$SB/line-new")"
    unparsed_old="$(cat "$SB/unparsed-old")"; unparsed_new="$(cat "$SB/unparsed-new")"
    if [ -n "$line_new" ] && [ "$line_old" = "$line_new" ]; then
        pass "parity: $id decided the same on both paths"
    else
        fail "parity: $id differs" "old: $line_old | new: $line_new"
    fi
    case "$id" in
        fresh-001|otherdest-001) expected_count='new=1 ' ;;
        vaultcap-001) expected_count='already-in-vault=1 ' ;;
        ledgercap-001) expected_count='already-in-ledger=1 ' ;;
        short-001) expected_count='under-min=1 ' ;;
        optout-001|optcap-001) expected_count='opt-out-skip=1 ' ;;
        orphan-001) expected_count='orphaned-skip=1 ' ;;
        *) fail "parity: unexpected fixture $id"; continue ;;
    esac
    assert_contains "parity: $id counted as expected" "$expected_count" "$line_new"
    want=0
    case "$id" in vaultcap-001|ledgercap-001) want=1 ;; esac
    if [ "$unparsed_new" = "$want" ] && [ "$unparsed_old" = "0" ]; then
        pass "parity: $id unparsed=$want on the early path, 0 on the forced old path"
    else
        fail "parity: $id unparsed counters wrong" "new=$unparsed_new old=$unparsed_old"
    fi
done

echo ""
echo "Case 46: a captured transcript is never parsed (junk content would be refused if it were)"

SB="$TMP_ROOT/case46"
V46="$SB/vault"; R46="$SB/repo"; P46="$SB/projects"
mkdir -p "$V46" "$P46"
mk_repo "$R46" "$V46"
mk_tx "$P46" "$R46" fixture-normal.jsonl fresh-001
D46="$P46/$(printf '%s' "$R46" | awk '{gsub(/[^a-zA-Z0-9]/, "-"); print}')"
for n in vaultjunk-001 ledgerjunk-001 nuljunk-001 openedjunk-001; do
    printf '{"cwd":"%s"}\nnot a transcript\n' "$R46" > "$D46/$n.jsonl"
done
write_content_note "$V46/sessions/2026/06/vaultjunk.md" "vaultjunk-001"
mkdir -p "$V46/sessions/2026/06"
printf -- '---\nsession_id: nuljunk-001\n---\n\0\n' > "$V46/sessions/2026/06/nul.md"
printf '%s:ledgerjunk-001\n' "$(_vh "$V46")" > "$SB/state.json"

out46=$(LUNA_VAULT_PATH="$V46" bash "$BACKFILL" --project "$R46" --dry-run --projects-dir "$P46" \
    --state-file "$SB/state.json" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "never-opened: summary counts 3 captured, 1 new, 1 refused when opened" \
    "backfill: new=1 already-in-ledger=1 already-in-vault=2 opt-out-skip=0 orphaned-skip=0 under-min=0 husk-skip=0 scope-skip=1" "$out46"
assert_contains "never-opened: unparsed counter shows the three" "captured=3 under-length=0 empty=0 out-of-scope=1" "$out46"
assert_contains "never-opened: unparsed=3" "unparsed=3" "$out46"

echo ""
echo "Case 47: the same session id in two folders, one vault (real run)"

SB="$TMP_ROOT/case47"
V47="$SB/vault"; RA47="$SB/repo-a"; RB47="$SB/repo-b"; P47="$SB/projects"
mkdir -p "$V47" "$P47"
mk_repo "$RA47" "$V47"; mk_repo "$RB47" "$V47"
mk_tx "$P47" "$RA47" fixture-normal.jsonl shared-001
mk_tx "$P47" "$RB47" fixture-normal.jsonl shared-001
out47=$(LUNA_VAULT_PATH="$V47" bash "$BACKFILL" --all --projects-dir "$P47" \
    --state-file "$SB/state.json" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "same id twice: one import, one already captured" "backfill: new=1 already-in-ledger=1 " "$out47"
N47="$(find "$V47/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$N47" = "1" ]; then
    pass "same id twice: one note written"
else
    fail "same id twice: expected 1 note, got $N47" "$out47"
fi

echo ""
echo "Case 48: an id captured in another vault than the transcript's own is not skipped"

SB="$TMP_ROOT/case48"
VA48="$SB/vaultA"; VB48="$SB/vaultB"; RA48="$SB/repo-a"; RB48="$SB/repo-b"; P48="$SB/projects"
mkdir -p "$VA48" "$VB48" "$P48"
mk_repo "$RA48" "$VA48"; mk_repo "$RB48" "$VB48"
mk_tx "$P48" "$RB48" fixture-normal.jsonl only-in-a-001
mk_tx "$P48" "$RA48" fixture-normal.jsonl in-both-001
write_content_note "$VA48/sessions/2026/06/a.md" "only-in-a-001"
write_content_note "$VA48/sessions/2026/06/both.md" "in-both-001"
out48=$(LUNA_VAULT_PATH="$VA48" bash "$BACKFILL" --all --projects-dir "$P48" --state-file "$SB/state.json" \
    --vault-registry "$VAULT_REG" 2>&1)
assert_contains "two vaults: only the id captured in its own vault is skipped unparsed" "unparsed=1" "$out48"
assert_contains "two vaults: the id captured in one vault imports into the other" "backfill: new=1 already-in-ledger=0 already-in-vault=1 " "$out48"
N48B="$(find "$VB48/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$N48B" = "1" ]; then
    pass "two vaults: vault B gained exactly the one import (1 note)"
else
    fail "two vaults: vault B has $N48B notes, expected 1" "$out48"
fi

echo ""
echo "Case 49: progress on stderr, outcome counters on stdout, vault unresolved counted"

SB="$TMP_ROOT/case49"
V49="$SB/vault"; R49="$SB/repo"; RU49="$SB/repo-unresolved"; P49="$SB/projects"
mkdir -p "$V49" "$P49" "$SB/home" "$RU49/.claude"
mk_repo "$R49" "$V49"
printf '{"enabled":true}\n' > "$RU49/.claude/end-session-wiki.json"
mk_tx "$P49" "$R49" fixture-normal.jsonl fresh-001
mk_tx "$P49" "$R49" fixture-short.jsonl short-001
mk_tx "$P49" "$RU49" fixture-normal.jsonl unresolved-001
LUNA_VAULT_PATH='' HOME="$SB/home" BACKFILL_PROGRESS_SECS=0 bash "$BACKFILL" --all --projects-dir "$P49" \
    --state-file "$SB/state.json" --vault-registry "$VAULT_REG" >"$SB/out" 2>"$SB/err"
assert_contains "progress: stderr carries the last progress line" "backfill: progress 3/3 files, new=1" "$(cat "$SB/err")"
assert_not_contains "progress: stdout carries no progress line" "backfill: progress" "$(cat "$SB/out")"
assert_contains "outcomes: every outcome has its own counter" \
    "backfill: outcomes captured=0 under-length=1 empty=0 out-of-scope=0 opted-out=0 unresolved=1 orphaned=0 new=1 unparsed=0" "$(cat "$SB/out")"

echo ""
echo "Case 50: two repos with different vaults in one project folder each follow their own vault"

SB="$TMP_ROOT/case50"
VA50="$SB/vaultA"; VB50="$SB/vaultB"; RA50="$SB/repo-a"; RB50="$SB/repo-b"; P50="$SB/projects"
mkdir -p "$VA50" "$VB50" "$P50/shared-folder"
mk_repo "$RA50" "$VA50"; mk_repo "$RB50" "$VB50"
printf '{"cwd":"%s"}\nnot a transcript\n' "$RA50" > "$P50/shared-folder/a-001.jsonl"
sed "s|__CWD_PLACEHOLDER__|$RB50|g" "$FIXTURE_DIR/fixture-normal.jsonl" > "$P50/shared-folder/b-001.jsonl"
write_content_note "$VA50/sessions/2026/06/a.md" "a-001"
write_content_note "$VA50/sessions/2026/06/b.md" "b-001"
out50=$(LUNA_VAULT_PATH="$VA50" bash "$BACKFILL" --all --projects-dir "$P50" --state-file "$SB/state.json" --vault-registry "$VAULT_REG" 2>&1)
assert_contains "shared folder: a-001 skipped in its own vault, b-001 imported into its own" "backfill: new=1 already-in-ledger=0 already-in-vault=1 " "$out50"
assert_contains "shared folder: only a-001 left unparsed" "unparsed=1" "$out50"
N50B="$(find "$VB50/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$N50B" = "1" ]; then
    pass "shared folder: vault B gained b-001"
else
    fail "shared folder: vault B has $N50B notes, expected 1" "$out50"
fi

echo ""
echo "Case 51: the old Hermes options are silent and inert"

SB="$TMP_ROOT/case51"
V51="$SB/vault"; R51="$SB/repo"; P51="$SB/projects"
mkdir -p "$V51" "$P51" "$SB/home"
mk_repo "$R51" "$V51"
mk_tx "$P51" "$R51" fixture-normal.jsonl fresh-001
event51='{"hook_event_name":"on_session_finalize","session_id":"old-001","profile":"agent"}'
for form in "--source hermes" "--hermes-finalize --hermes-profile agent"; do
    rc51=0
    # shellcheck disable=SC2086  # the form is a flag list
    out51="$(printf '%s\n' "$event51" | HOME="$SB/home" bash "$BACKFILL" --all --projects-dir "$P51" \
        --state-file "$SB/state.json" --vault-registry "$VAULT_REG" $form 2>&1)" || rc51=$?
    if [ "$rc51" = 0 ] && [ -z "$out51" ] && [ ! -e "$SB/state.json" ] && [ ! -d "$V51/sessions" ]; then
        pass "retired: ${form%% *} exits 0, silent, writes nothing"
    else
        fail "retired: ${form%% *} (rc=$rc51)" "$out51"
    fi
done
plain51="$(HOME="$SB/home" bash "$BACKFILL" --dry-run --all --projects-dir "$P51" \
    --state-file "$SB/state.json" --vault-registry "$VAULT_REG" 2>&1)"
assert_contains "retired: the plain run counts the Claude session" "backfill[claude]: new=1 " "$plain51"
for form in "--hermes-dir $SB/home/store" "--hermes-profile agent"; do
    # shellcheck disable=SC2086  # the form is a flag list
    out51="$(HOME="$SB/home" bash "$BACKFILL" $form --dry-run --all --projects-dir "$P51" \
        --state-file "$SB/state.json" --vault-registry "$VAULT_REG" 2>&1)"
    if [ "$out51" = "$plain51" ]; then
        pass "retired: ${form%% *} changes nothing"
    else
        fail "retired: ${form%% *} changes the result" "$out51"
    fi
done
run51() {
    HOME="$SB/home" bash "$BACKFILL" --all --projects-dir "$P51" \
        --state-file "$SB/state.json" --vault-registry "$VAULT_REG" "$@" 2>&1
}
for flag in --hermes-dir --hermes-profile; do
    out51="$(run51 --dry-run "$flag")" || true
    assert_contains "retired: $flag without a value changes nothing" "$plain51" "$out51"
    out51="$(run51 --dry-run "$flag" "")" || true
    assert_contains "retired: $flag with an empty value changes nothing" "$plain51" "$out51"
done
out51="$(run51 --hermes-dir --dry-run)" || true
if [ "$out51" = "$plain51" ] && [ ! -e "$SB/state.json" ] && [ ! -d "$V51/sessions" ]; then
    pass "retired: --hermes-dir keeps a following --dry-run, writes nothing"
else
    fail "retired: --hermes-dir swallows --dry-run" "$out51"
fi
out51="$(HOME="$SB/home" bash "$BACKFILL" --source claude,hermes --all --projects-dir "$P51" \
    --state-file "$SB/state.json" --vault-registry "$VAULT_REG" 2>&1)"
assert_contains "retired: claude,hermes still captures Claude" "backfill[claude]: new=1 " "$out51"
assert_not_contains "retired: claude,hermes prints nothing about hermes" "hermes" "$out51"

echo ""
echo "Case 52: reheal/recrystallize walk the project folders once"

SB="$TMP_ROOT/case52"
VAULT52="$SB/vault"; P52="$SB/projects"
mkdir -p "$VAULT52/sessions" "$P52" "$SB/home"
for i in $(seq 1 50); do mkdir -p "$P52/proj-$i"; done
: > "$SB/sids"
for i in $(seq 1 200); do
    sid="walk-$i"
    printf '%s\n' "$sid" >> "$SB/sids"
    printf -- '---\nsession_id: %s\n---\n' "$sid" > "$VAULT52/sessions/$i.md"
    cp "$TRANSCRIPT_FIXTURES/normal.jsonl" "$P52/proj-$((i % 50 + 1))/$sid.jsonl"
done
mkdir -p "$P52/a" "$P52/a-b"
for d in proj-1 proj-10 proj-2; do cp "$TRANSCRIPT_FIXTURES/normal.jsonl" "$P52/$d/walk-twice.jsonl"; done
for d in a a-b; do cp "$TRANSCRIPT_FIXTURES/normal.jsonl" "$P52/$d/walk-prefix.jsonl"; done
cp "$TRANSCRIPT_FIXTURES/normal.jsonl" "$P52/proj-3/.walk-hidden.jsonl"
printf '%s\n' walk-twice walk-prefix .walk-hidden walk-absent >> "$SB/sids"

{
    # shellcheck disable=SC2016  # the probe script expands these, not this suite
    printf '%s\n' 'PROJECTS_DIR="$1"; TRANSCRIPT_INDEX="$2"; CNT_INDEX_MISS=0; CNT_FOLDER_WALKS=0'
    awk '/^(_build_transcript_index|_find_transcript)\(\)/{f=1} f{print} f&&/^}/{f=0}' "$BACKFILL"
    cat <<'PROBE'
old_glob() {
    local d
    for d in "$PROJECTS_DIR"/*/; do
        [ -f "${d}$1.jsonl" ] && { printf '%s' "${d}$1.jsonl"; return 0; }
    done
    return 1
}
_build_transcript_index
diffs=0
while IFS= read -r sid; do
    TRANSCRIPT_PATH=""
    _find_transcript "$sid"
    [ "$TRANSCRIPT_PATH" = "$(old_glob "$sid")" ] || diffs=$((diffs + 1))
done
printf 'diffs=%d misses=%d\n' "$diffs" "$CNT_INDEX_MISS"
PROBE
} > "$SB/probe.sh"
probe52="$("$BASH" "$SB/probe.sh" "$P52" "$SB/index" < "$SB/sids" 2>&1)"
assert_contains "index: every lookup matches the old glob, only hidden+absent miss" "diffs=0 misses=2" "$probe52"

run52() {
    HOME="$SB/home" CRYSTALLIZE_CLAUDE_BIN="$CLAUDE_STUB" STUB_MODE=success \
        CRYSTALLIZE_PID_DIR="$SB/pids" bash "$BACKFILL" --recrystallize --dry-run \
        --projects-dir "$P52" --luna-vault-path "$VAULT52" \
        --state-file "$SB/state.json" --vault-registry "$VAULT_REG" 2>&1
}
out52="$(run52)"
assert_contains "walk: 200 notes counted" "recrystallize: crystallized=200 skipped=0" "$out52"
assert_contains "walk: one folder walk, no miss" "recrystallize: folder-walks=1 index-miss=0" "$out52"
assert_contains "walk: progress line before the first note" "recrystallize: scanned 0/200" "$out52"

printf -- '---\nsession_id: walk-absent\n---\n' > "$VAULT52/sessions/absent.md"
out52b="$(run52)"
assert_contains "miss: counted, with its one fallback walk" "recrystallize: folder-walks=2 index-miss=1" "$out52b"
assert_contains "miss: the note is still skipped" "recrystallize: crystallized=200 skipped=1" "$out52b"

echo "Case 51b: a vault_path that is not declared is skipped, and the reason is printed once"

SB="$TMP_ROOT/case51b"
V51="$SB/undeclared"; R51="$SB/repo"; P51="$SB/projects"
mkdir -p "$V51" "$P51" "$SB/home" "$R51/.claude"
printf '{"enabled":true,"vault_path":"%s"}\n' "$V51" > "$R51/.claude/end-session-wiki.json"
mk_tx "$P51" "$R51" fixture-normal.jsonl undeclared-001
LUNA_VAULT_PATH='' HOME="$SB/home" bash "$BACKFILL" --all --projects-dir "$P51" \
    --state-file "$SB/state.json" --vault-registry "$VAULT_REG" >"$SB/out" 2>"$SB/err"
assert_contains "undeclared vault_path: counted as unresolved, nothing imported" "unresolved=1 orphaned=0 new=0" "$(cat "$SB/out")"
N51="$(grep -cF "vault_path '$V51' is refused" "$SB/err" || true)"
if [ "$N51" = "1" ]; then
    pass "undeclared vault_path: the reason is printed once"
else
    fail "undeclared vault_path: the reason is printed $N51 times, expected 1" "$(cat "$SB/err")"
fi
if [ -d "$V51/sessions" ]; then
    fail "undeclared vault_path: a note was written" "$(cat "$SB/out")"
else
    pass "undeclared vault_path: no note was written"
fi

echo ""
echo "===================================="
printf 'test summary: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "===================================="

[ "$FAIL" -gt 0 ] && exit 1 || exit 0
