#!/usr/bin/env bash
# Tests for cr/clear-review-marker.sh — the CR-marker clearing
# chokepoint. The script has NO env seams for the ledger / check-ci / gh (gate
# integrity — a caller-pointed ledger would forge the very evidence the clear
# depends on). So each case builds a REAL temp git repo, copies the script tree
# into it ($tmp/scripts/cr/clear-review-marker.sh + a stub $tmp/scripts/check-ci.sh)
# and puts a stub `gh` FIRST on PATH. The ledger + marker are written at the
# fixed paths under the temp repo's own .git, exactly as the real ones resolve.
set -uo pipefail
_TK='HIMMEL-'

# An --automerge-armed launching shell carries ARMAUTOMERGE=1 +
# CR_MERGE_GATE_OK=1 by design; an ambient value in the operator's shell must
# not decide the result (the 34e/34f precedent in test-check-ci.sh,
# generalized). clear-review-marker.sh does not consult either var today, so this
# is defense-in-depth for the day a sourced lib reads one — the canary case
# below pins today's insensitivity.
unset ARMAUTOMERGE CR_MERGE_GATE_OK CR_REQUIRE_CROSS_MODEL

# A worker shell carries FORCE_COLOR=3, which makes node's
# console.log colour a bare number/boolean (\e[33m0\e[39m) in the values the
# gate parses. Pin it on so the suite catches a regression in any environment.
export FORCE_COLOR=3
# The policy dir comes from the account entry; this seam points it back at HOME.
export HIMMEL_POLICY_FOLLOWS_HOME=1

# grepq <text> [grep-args...] — a `grep -q` test against <text> with NO
# pipeline. printf/echo-into-`grep -q` is a trap under this file's
# `set -o pipefail`: grep -q exits the instant it matches, the producer
# then takes SIGPIPE writing the remainder, and pipefail reports the
# PIPELINE as failed — so a SUCCESSFUL match returns non-zero whenever
# the match lands early in a large input. A here-string is not a pipeline,
# so the status is grep's own verdict alone.
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CLEAR="$SCRIPT_DIR/clear-review-marker.sh"
LEDGER_APPEND="$SCRIPT_DIR/ledger-append.sh"
REVIEW_ROUND="$SCRIPT_DIR/review-round.sh"
LOCK_LIB="$SCRIPT_DIR/../lib/shared-branch-lock.sh"
DEFAULT_BASE_LIB="$SCRIPT_DIR/../lib/review-default-base.sh"
TIMEOUT_BIN_LIB="$SCRIPT_DIR/../lib/timeout-bin.sh"
# shellcheck source=scripts/lib/timeout-bin.sh
# shellcheck disable=SC1091
. "$TIMEOUT_BIN_LIB"
FLOOR_MJS="$SCRIPT_DIR/claude-floor.mjs"
CODEX_SKILL="$ROOT/.agents/skills/pr-check/SKILL.md"
# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/fixture-tempdir.sh"
# Case 2f's mutation control goes through the RED-control
# contract helper rather than a hand-rolled comparison, so the
# mutant's exit status, its produced value and the SPECIFIC predicted wrong
# value are all asserted rather than merely "it differed from something".
# shellcheck source=scripts/lib/red-control.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/red-control.sh"

PASS=0
FAIL=0
LAST_CLEAR_OUT=""
pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }

# build_repo_template — builds the make_repo fixture tree ONCE
# into REPO_TEMPLATE instead of re-running the full git init/commit/push
# sequence per call (~99 call sites). Micro-A/B (5 reps): build-from-scratch
# 37.8s vs template-copy 2.0s — the copy path wins by ~18x, so make_repo()
# below just cp -r's this template. Byte-for-byte the same build the old
# per-call make_repo() did (git sequence + the three dirs + the three cp's).
REPO_TEMPLATE=""
build_repo_template() {
    REPO_TEMPLATE=$(fixture_mktemp_dir) || return 1
    (
        fixture_enter_git_init_dir "$REPO_TEMPLATE" || exit 1
        git init -q -b main .
        git config user.email t@t.t; git config user.name t
        echo hi > f.txt
        git add f.txt
        git commit -qm "base"
        git checkout -qb feat/x
        echo more >> f.txt
        echo ':' > g.sh
        git add g.sh
        git commit -qam "work"
        git init -q --bare .git/test-origin.git
        git remote add origin .git/test-origin.git
        git push -q -u origin feat/x
    ) >/dev/null 2>&1 || { rm -rf "$REPO_TEMPLATE"; return 1; }
    # this file is `set -uo pipefail` (no -e by house style), so
    # each of these must be guarded explicitly — an unguarded failure here would
    # let the function return 0 with a half-built template (e.g. no TEMPLATE_SHA,
    # or scripts/cr missing) that every make_repo() copy would then silently share.
    TEMPLATE_SHA=$(git -C "$REPO_TEMPLATE" rev-parse --verify refs/heads/feat/x) \
        || { echo "FAIL: rev-parse refs/heads/feat/x failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    mkdir -p "$REPO_TEMPLATE/scripts/cr" "$REPO_TEMPLATE/scripts/lib" "$REPO_TEMPLATE/bin" \
        || { echo "FAIL: mkdir of template scaffold dirs failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$CLEAR" "$REPO_TEMPLATE/scripts/cr/clear-review-marker.sh" \
        || { echo "FAIL: cp clear-review-marker.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    # Every chokepoint fails closed without its seam-guard lib.
    cp "$(dirname "$CLEAR")/../lib/chokepoint-seam-guard.sh" "$REPO_TEMPLATE/scripts/lib/chokepoint-seam-guard.sh" \
        || { echo "FAIL: cp chokepoint-seam-guard.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    # Present so the retired-name cases (L3b, 9b-old) would catch an alias re-added through env-alias.sh.
    cp "$(dirname "$CLEAR")/../lib/env-alias.sh" "$(dirname "$CLEAR")/../lib/legacy-names.sh" "$REPO_TEMPLATE/scripts/lib/" \
        || { echo "FAIL: cp env-alias.sh and legacy-names.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$LEDGER_APPEND" "$REPO_TEMPLATE/scripts/cr/ledger-append.sh" \
        || { echo "FAIL: cp ledger-append.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/blast-scope.cjs" "$REPO_TEMPLATE/scripts/cr/blast-scope.cjs" \
        || { echo "FAIL: cp blast-scope.cjs into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/anchor-handoff.sh" "$REPO_TEMPLATE/scripts/cr/anchor-handoff.sh" \
        || { echo "FAIL: cp anchor-handoff.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/set-impl-family.sh" "$REPO_TEMPLATE/scripts/cr/set-impl-family.sh" \
        || { echo "FAIL: cp set-impl-family.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    # clear-review-marker.sh's new branch-wide gate shells out to its
    # sibling review-round.sh promote -- a missing copy would fail every case
    # that reaches that gate at once (promote-error, exit 14).
    cp "$REVIEW_ROUND" "$REPO_TEMPLATE/scripts/cr/review-round.sh" \
        || { echo "FAIL: cp review-round.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    # The amend readers and the writer load the signed-amend helper.
    cp "$(dirname "$CLEAR")/ledger-amend-auth.js" "$REPO_TEMPLATE/scripts/cr/ledger-amend-auth.js" \
        || { echo "FAIL: cp ledger-amend-auth.js into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    # The copied tree must carry the branch-lock lib the clear
    # path now takes around its read-validate-delete section — the script
    # refuses without it, so a missing copy would fail every case at once.
    cp "$LOCK_LIB" "$REPO_TEMPLATE/scripts/lib/shared-branch-lock.sh" \
        || { echo "FAIL: cp shared-branch-lock.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    # The floor provenance check binds its base through this lib.
    cp "$DEFAULT_BASE_LIB" "$REPO_TEMPLATE/scripts/lib/review-default-base.sh" \
        || { echo "FAIL: cp review-default-base.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    # The ls-remote timeout bound sources this lib; without a copy
    # here _TIMEOUT_BIN degrades to empty in every case, silently skipping the
    # timeout wrapper the fix depends on.
    cp "$TIMEOUT_BIN_LIB" "$REPO_TEMPLATE/scripts/lib/timeout-bin.sh" \
        || { echo "FAIL: cp timeout-bin.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    # The Claude-only-clear operator alert sends through this lib.
    cp "$(dirname "$CLEAR")/../lib/merge-block-alert.sh" "$REPO_TEMPLATE/scripts/lib/merge-block-alert.sh" \
        || { echo "FAIL: cp merge-block-alert.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    # The floor provenance check verifies the artifact's stamp here.
    cp "$FLOOR_MJS" "$REPO_TEMPLATE/scripts/cr/claude-floor.mjs" \
        || { echo "FAIL: cp claude-floor.mjs into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    mkdir -p "$REPO_TEMPLATE/scripts/lint" \
        || { echo "FAIL: mkdir of template scripts/lint failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/../lint/check-history-comments.sh" "$(dirname "$CLEAR")/../lint/ticket-refs.awk" "$(dirname "$CLEAR")/../lint/ticket-ref-allow.tsv" "$REPO_TEMPLATE/scripts/lint/" \
        || { echo "FAIL: cp history-comments gate files into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    # anchor-handoff.sh's self-anchor check now also requires
    # the anchor's own git index to track the relative entry path (closing
    # the orphaned-worktree bypass) - without this, these scripts/cr/*.sh
    # copies are untracked in the template repo and a relative entry with
    # HIMMEL_REPO=$tmp (the legitimate self-anchor case these fixtures rely
    # on) falls through to the hand-off path instead of self-anchoring.
    git -C "$REPO_TEMPLATE" add -A scripts/cr scripts/lib scripts/lint bin \
        || { echo "FAIL: git add of template scaffold scripts failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
}
# A throwaway floor signing key pair — never the real
# ~/.himmel/cr-floor-key (the gate reads CR_FLOOR_KEY_DIR).
FLOOR_KEYS=$(fixture_mktemp_dir) || { echo "FAIL: mktemp for the floor key dir failed" >&2; exit 1; }
export CR_FLOOR_KEY_DIR="$FLOOR_KEYS/keys"
export HOME="$FLOOR_KEYS/home"
mkdir -p "$HOME"
trap '[ -n "$REPO_TEMPLATE" ] && rm -rf "$REPO_TEMPLATE"; rm -rf "$FLOOR_KEYS"' EXIT
node "$FLOOR_MJS" init-key >/dev/null || { echo "FAIL: floor key init failed" >&2; exit 1; }
# The Claude-only-clear operator alert must never reach a real
# Telegram bridge from this suite: every case defaults to a no-op sender and a
# fixture operator id; the 5p-alert cases swap in a logging sink per repo.
printf '{"allowFrom":["12345"]}\n' > "$FLOOR_KEYS/access.json"
export TELEGRAM_ACCESS_PATH="$FLOOR_KEYS/access.json"
export MERGE_BLOCK_ALERT_CMD=true
# stub_alert_sink <tmp> <rc> — a sender that appends "chat|text" to <tmp>/alert.log and exits <rc>.
stub_alert_sink() {
    # shellcheck disable=SC2016  # the sink script's $1/$2 expand when it runs, not here
    printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$1" "$2" >> %q\nprintf "%%s\\n" "${3:-}" >> %q\nexit %s\n' "$1/alert.log" "$1/alert.kind" "$2" > "$1/bin/alert-sink"
    chmod +x "$1/bin/alert-sink"
    export MERGE_BLOCK_ALERT_CMD="$1/bin/alert-sink"
}
alert_count() { if [ -f "$1/alert.log" ]; then wc -l < "$1/alert.log" | tr -d ' '; else echo 0; fi; }
build_repo_template || { echo "FAIL: could not build repo template fixture" >&2; exit 1; }

# make_repo — a temp git repo with one commit on branch `feat/x`, copied from
# REPO_TEMPLATE (built once above) rather than rebuilt per call. Sets the
# shared vars `tmp` and `sha` directly rather than echoing them
# whitespace-separated for `read` (coderabbit): a mktemp path containing a space
# would split across both values and corrupt the harness. Scripts here run on
# Windows Git Bash / macOS / Linux, where a spaced TMPDIR is entirely possible.
make_repo() {
    tmp=$(fixture_mktemp_dir) || return 1
    cp -r "$REPO_TEMPLATE"/. "$tmp"/ || { rm -rf "$tmp"; return 1; }
    sha="$TEMPLATE_SHA"
}

# write_marker <tmp> <sha> [lane] [endpoint] [base] [ts]
# 7-field format (identity contract): endpoint defaults to the
# repo-relative URL of make_repo's real test-origin bare (clear-cr-marker runs
# with cwd=$tmp, so ls-remote resolves it); base defaults to the repo's main.
write_marker() {
    local tmp="$1" sha="$2" lane="${3:-full}" endpoint="${4:-.git/test-origin.git}" base="${5:-}" ts="${6:-2026-07-16T10:00:00+02:00}"
    if [ -z "$base" ]; then
        base=$(git -C "$tmp" rev-parse --verify refs/heads/main 2>/dev/null || echo deadbeef)
    fi
    mkdir -p "$tmp/.git/cr-pending/feat"
    printf '%s | %s | %s | origin | refs/heads/feat/x | %s | %s\n' "$ts" "$sha" "$lane" "$endpoint" "$base" > "$tmp/.git/cr-pending/feat/x"
}

# write_ledger <tmp> <jsonl-lines...>
write_ledger() {
    local tmp="$1"; shift
    : > "$tmp/.git/cr-critic-scores.jsonl"
    local l
    for l in "$@"; do printf '%s\n' "$l" >> "$tmp/.git/cr-critic-scores.jsonl"; done
}

avail_ok()   { printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}' "$1"; }
avail_bad()  { printf '{"kind":"avail","head":"%s","model":"coderabbit","status":"unavailable"}' "$1"; }
# The Claude-only floor evidence: a self-review avail row with
# model "claude", the ONLY avail row a zero-external-critic adopter produces.
avail_ok_claude() { printf '{"kind":"avail","head":"%s","model":"claude","status":"ok"}' "$1"; }
# The context-free floor reviewer's row (claude-floor-review.sh
# writes it). Same model family as "claude": never cross-model evidence.
avail_ok_floor() { printf '{"kind":"avail","head":"%s","model":"claude-floor","status":"ok"}' "$1"; }
# write_floor_artifact <tmp> <head> [diff-hash-override] [unsigned] — the
# provenance artifact claude-floor-review.sh leaves at
# <git-common-dir>/cr-floor/<head>.json, stamped with the test key pair (a 4th
# argument `unsigned` leaves it as a session could hand-write it). The diff
# hash is computed exactly as the gate recomputes it (main...head).
write_floor_artifact() {
    local tmp="$1" head="$2" hash="${3:-}" unsigned="${4:-}" base art
    # The gate binds the base to the REMOTE default branch, so publish main.
    git -C "$tmp" push -q origin main >/dev/null 2>&1
    base=$(git -C "$tmp" rev-parse --verify refs/heads/main)
    [ -n "$hash" ] || hash=$(git -C "$tmp" diff --no-color --no-ext-diff "$base...$head" | git -C "$tmp" hash-object --stdin)
    mkdir -p "$tmp/.git/cr-floor"
    art="$tmp/.git/cr-floor/$head.json"
    printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"00000000-0000-4000-8000-000000000001","dispatch_id":"00000000-0000-4000-8000-0000000000d1","model":"claude-floor","same_model":true,"context_free":true,"findings":[]}\n' \
        "$head" "$base" "$hash" > "$art"
    [ "$unsigned" = unsigned ] && return 0
    # The registry row claude-headless.sh would have written for that dispatch.
    printf '{"id":"00000000-0000-4000-8000-0000000000d1","status":"completed","outcome":{"is_error":false,"session_id":"00000000-0000-4000-8000-000000000001"}}\n' > "$tmp/floor-row.json"
    node "$FLOOR_MJS" sign "$art" "$tmp/floor-row.json" > "$art.signed" && mv "$art.signed" "$art"
}
# avail_reason <head> <model> <status> [reason] — a non-Claude
# avail row carrying an optional --reason (failure classification),
# the shape CR_FLOOR_FALLBACK=claude-only reads to judge verified exhaustion.
avail_reason() {
    local head="$1" model="$2" status="$3" reason="${4:-}"
    if [ -n "$reason" ]; then
        printf '{"kind":"avail","head":"%s","model":"%s","status":"%s","reason":"%s"}' "$head" "$model" "$status" "$reason"
    else
        printf '{"kind":"avail","head":"%s","model":"%s","status":"%s"}' "$head" "$model" "$status"
    fi
}
finding()    { printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-1","severity":"%s","file":"a.sh","line":1,"verdict":"%s"}' "$1" "$2" "$3"; }

# stub_gh <tmp> <pr-number-or-empty> [head-sha]
# Empty pr => the genuine "no PR yet" shape. NOTE the shape is `gh pr list --head`,
# NOT `gh pr view`: a head query with no match SUCCEEDS with empty output. (An
# rc=1 "no pull requests found" is the `pr view` shape — this gate no longer
# uses it, because a positional lookup would resolve a numeric branch to a PR
# number.) A real auth/network failure is a DIFFERENT shape — see stub_gh_broken.
#
# The gate now asks for `number,headRefOid`, so the stub emits the real
# `<number> <full-sha>` pair. head-sha defaults to the branch tip (the normal
# pushed-PR state); pass a different SHA for the mismatch case.
stub_gh() {
    local tmp="$1" pr="${2:-}" head="${3:-${sha:-}}"
    if [ -z "$pr" ]; then
        cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
# Fail closed unless the lookup is an explicit --head query — a positional
# `gh pr view <branch>` must never satisfy these tests (coderabbit).
for a in "$@"; do [ "$a" = "--head" ] && exit 0; done
echo "positional PR lookup used" >&2
exit 1
STUB
    else
        cat > "$tmp/bin/gh" <<STUB
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" = "--head" ] && { echo "$pr $head"; exit 0; }; done
echo "positional PR lookup used" >&2
exit 1
STUB
    fi
    chmod +x "$tmp/bin/gh"
}

# stub_gh_broken <tmp> — gh fails for a reason that is NOT "no PR" (auth
# expired, network, API 500). The PR state is UNKNOWN, so the gate must refuse
# rather than fall through to the pre-PR path (codex-1).
stub_gh_broken() {
    cat > "$1/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "HTTP 401: Bad credentials" >&2
exit 1
STUB
    chmod +x "$1/bin/gh"
}

# stub_check_ci <tmp> <rc> [stdout]
stub_check_ci() {
    printf '#!/usr/bin/env bash\n' > "$1/scripts/check-ci.sh"
    if [ -n "${3:-}" ]; then printf "printf '%%s\\n' %q\n" "$3" >> "$1/scripts/check-ci.sh"; fi
    printf 'exit %s\n' "$2" >> "$1/scripts/check-ci.sh"
    chmod +x "$1/scripts/check-ci.sh"
}

# run_clear <tmp> <expected-rc> <name> [args...]
run_clear() {
    local tmp="$1" expected="$2" name="$3"; shift 3
    local rc=0 out _env=()
    [ -n "${CM_ANCHOR_SELF:-}" ] && _env=(HIMMEL_REPO="$tmp")
    out=$(cd "$tmp" && env ${_env[@]+"${_env[@]}"} PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" "$@" 2>&1) || rc=$?
    LAST_CLEAR_OUT="$out"
    if [ "$rc" -eq "$expected" ]; then pass; else
        fail "$name (expected rc=$expected, got $rc)"; echo "    out: $out" >&2
    fi
}

# append_ledger <tmp> <name> <kind+args...>
append_ledger() {
    local tmp="$1" name="$2"; shift 2
    local rc=0 out
    out=$(cd "$tmp" && bash "$tmp/scripts/cr/ledger-append.sh" "$@" 2>&1) || rc=$?
    if [ "$rc" -eq 0 ]; then pass; else
        fail "$name (ledger append rc=$rc)"; echo "    out: $out" >&2
    fi
}

marker_exists() { [ -f "$1/.git/cr-pending/feat/x" ]; }

# write_sweeps <tmp> <SWEEP-lines...> — the variant-sweep records
# write-verdicts.sh sweep appends for branch feat/x.
write_sweeps() {
    local tmp="$1" l; shift
    mkdir -p "$tmp/.git/cr-class-sweeps/feat"
    : > "$tmp/.git/cr-class-sweeps/feat/x"
    for l in "$@"; do printf '%s\n' "$l" >> "$tmp/.git/cr-class-sweeps/feat/x"; done
}

# site_files — stage a.sh, b.sh and c.sh in the cwd repo, so the
# sites a sweep record names exist at the tip gate 4d checks them against.
site_files() {
    printf 'echo a\n' > a.sh; printf 'echo b\n' > b.sh; printf 'echo c\n' > c.sh
    git add a.sh b.sh c.sh
}

echo "== clear-review-marker.sh tests =="

# Codex /pr-check contract: ledger evidence must precede the sanctioned clear
# chokepoint, and the skill must not self-declare clean with a bare marker rm.
#
# The skill now resolves `himmel_dir=$(git rev-parse --show-toplevel)`
# and spells every himmel script as "$himmel_dir/scripts/cr/<name>.sh", i.e. the
# closing quote lands AFTER `.sh`, which silently un-matched the pre-2226
# `<name>.sh <subcommand>` patterns. What the contract is actually about is
# WHICH script runs with WHICH subcommand, never how the path was spelled, so
# these patterns accept the quoted-var form, an absolute literal and a bare
# relative path alike — and still fail if the invocation disappears.
#
# The blocking-finding evidence verb is now `amend`, not
# `finding`, and that is the contract change these patterns track. The
# PRODUCERS (critic-panel.sh, codex-adv-harvest.sh)
# self-write each finding row with the reviewer's own file/line/text, so the
# skill's job shrank to recording a verdict on a row that already exists —
# an id and a closed-vocabulary word, carrying no reviewer-authored byte
# through a shell fence. What these three assertions are actually about is
# unchanged: blocking-finding evidence reaches the ledger, it does so BEFORE
# the clear chokepoint, and each such command binds the full HEAD SHA. Only
# the subcommand that carries it moved.
# shellcheck disable=SC2016  # ERE fragment; $ is an anchor, do not expand
skill_invocation_re() {
    printf 'bash [^[:space:]]*%s\\.sh"?[[:space:]]+%s([[:space:]]|$)' "$1" "$2"
}
if grep -Eq "$(skill_invocation_re ledger-append amend)" "$CODEX_SKILL"; then pass; else
    fail "Codex skill records blocking findings in the CR ledger"
fi
if grep -Eq "$(skill_invocation_re ledger-append avail)" "$CODEX_SKILL"; then pass; else
    fail "Codex skill records critic availability in the CR ledger"
fi
# The full HEAD SHA is no longer captured into a shell variable —
# the runbook uses SUBSTITUTED-LITERAL form rather than shell-variable form,
# because a Codex fence inherits no variables
# between blocks (each fenced block is a separate process) — so
# `head=$(...)` never survives to a later block anyway. Step
# 0 calls scripts/cr/pr-check-context.sh, and the runbook's prose instructs
# carrying its printed `head=` line forward as the SUBSTITUTED LITERAL
# `<head>` into every later block. Pin all three links of that chain — the
# context call, the prose that instructs carrying `head=` forward as `<head>`,
# and at least one `--head <head>` binding — so swapping in a fresh
# `git rev-parse HEAD` (or any other `head=` capture) or dropping the binding
# still fails here.
# shellcheck disable=SC2016  # literal markdown backticks in the quoted prose; not command substitution
if grep -Eq 'bash [^[:space:]]*pr-check-context\.sh"?' "$CODEX_SKILL" \
    && grep -Fq -- 'substituted literal `<branch>` / `<head>` / `<marker>`' "$CODEX_SKILL" \
    && grep -Fq -- '--head <head>' "$CODEX_SKILL"; then pass; else
    fail "Codex skill records ledger evidence with the full HEAD SHA"
fi
# The clear invocation is now spelled with the substituted
# literal `'<branch>'`, not the shell variable `"$branch"` (same fence-block
# rationale as above).
if grep -Eq "$(skill_invocation_re clear-review-marker "'<branch>'")" "$CODEX_SKILL"; then pass; else
    fail "Codex skill routes marker clearing through clear-review-marker.sh"
fi
# shellcheck disable=SC2016  # literal forbidden contract; do not expand $marker
if grep -Eq '(^|[;&|])[[:space:]]*(if[[:space:]]+)?!?[[:space:]]*rm([[:space:]]|$)[^;&|]*(\$marker|\$\{marker\})' "$CODEX_SKILL"; then
    fail "Codex skill must not clear its CR marker with direct rm"
else
    pass
fi

# Ordering contract (coderabbit-2): the skill must document the
# HEAD capture + ledger evidence (finding + avail) BEFORE it invokes the
# sanctioned clear chokepoint — guards against a future reorder that would
# clear before recording evidence. (The ledger-append calls span multiple
# lines, so ordering tracks each command's FIRST occurrence; the --head <head>
# binding is asserted separately below.) the `head` anchor is now
# the pr-check-context.sh invocation itself — that IS the capture point in
# literal-form (there is no `head=...` shell assignment left to anchor on).
contract_order_ok() {
    # Only lines with NO backtick count as the executable contract (codex-1 on
    # PR #2086): every anchor below matches on TEXT, so a prose sentence that
    # merely mentions one of these commands could satisfy an ordering
    # constraint the real, executable step never satisfies -- e.g. a future
    # paragraph above step 0 saying "run `bash .../pr-check-context.sh` first"
    # would become the `head` anchor and let a genuine reorder of the step-0
    # command past the ledger appends still pass. In this file's runbooks the
    # executable steps live in INDENTED code blocks (no backticks) while every
    # prose mention is markdown inline code (backticked), so excluding
    # backticked lines separates the two exactly. Fail-closed by construction:
    # if the shape ever changes so no unbackticked line matches, the anchor is
    # simply never set and contract_order_ok returns FALSE.
    awk '
        /`/ { next }
        !head  && /bash [^[:space:]]*pr-check-context\.sh"?/                { head = NR }
        !find_ && /bash [^[:space:]]*ledger-append\.sh"?[[:space:]]+amend/   { find_ = NR }
        !avail && /bash [^[:space:]]*ledger-append\.sh"?[[:space:]]+avail/   { avail = NR }
        !clear && /bash [^[:space:]]*clear-review-marker\.sh"?[[:space:]]+.?<branch>/ { clear = NR }
        END { exit !(head && find_ && avail && clear &&
                     head < find_ && head < avail &&
                     find_ < clear && avail < clear) }
    ' "$CODEX_SKILL"
}
if contract_order_ok; then pass; else
    fail "Codex skill records ledger evidence before marker clearing"
fi
# Each ledger-append command must bind --head <head> within its OWN
# (multi-line) continuation block — not merely somewhere in the file (coderabbit
# r2). Walk each `ledger-append.sh <kind>` command to its end-of-continuation.
# The bound literal is now `<head>`, not `"$head"` — same
# fence-block rationale as the assertions above.
# shellcheck disable=SC2016  # awk field refs ($0) below; do not expand
ledger_command_has_head() {
    awk -v kind="$1" '
        $0 ~ "bash [^[:space:]]*ledger-append\\.sh\"?[[:space:]]+" kind {
            if (command) invalid = 1
            command = 1
            bound = 0
            seen = 1
        }
        command {
            if (index($0, "--head <head>")) bound = 1
            if ($0 !~ /\\[[:space:]]*$/) {
                if (!bound) invalid = 1
                command = 0
            }
        }
        END { exit !(seen && !command && !invalid) }
    ' "$CODEX_SKILL"
}
if ledger_command_has_head amend && ledger_command_has_head avail; then
    pass
else
    fail "Codex skill binds each ledger evidence command to the full HEAD SHA"
fi

# 1. No marker at all → nothing to do, exit 0.
make_repo || exit 1
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "no marker → exit 0"
rm -rf "$tmp"

# 2. Happy path, pre-PR: marker SHA == tip, a critic responded, no findings.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "pre-PR clean → exit 0"
if marker_exists "$tmp"; then fail "pre-PR clean: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" 'stale-marker-superseded-by-ledger-at-tip'; then
    fail "fresh marker clear must use the ordinary audit path"
else
    pass
fi
rm -rf "$tmp"

# 2b. The ledger's SHORT head must match the full tip (prefix match).
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:7}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "short-sha ledger head matches full tip → exit 0"
rm -rf "$tmp"

# stub_git_log_lsremote_argv <tmp> — records the exact argv of every
# `ls-remote` invocation to a file, then execs the real git so the flow
# proceeds normally. Used to pin the `--` separator: without it,
# a marker_endpoint value crafted to start with `-` is parsed as an ls-remote
# OPTION instead of the repository argument.
stub_git_log_lsremote_argv() {
    local tmp="$1" real
    real=$(command -v git)
    cat > "$tmp/bin/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "ls-remote" ]; then
    printf '%s\n' "\$*" >> "$tmp/.lsremote-argv"
fi
exec "$real" "\$@"
STUB
    chmod +x "$tmp/bin/git"
}

# 2b1. `git ls-remote --heads` must invoke with a `--` separator
# before the endpoint/ref positionals, so a marker_endpoint on-disk value that
# happens to start with `-` cannot be parsed as an ls-remote OPTION.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_git_log_lsremote_argv "$tmp"
run_clear "$tmp" 0 "fixture: ordinary clear still succeeds with the argv-logging git shim"
lsremote_argv="$(cat "$tmp/.lsremote-argv" 2>/dev/null || true)"
if [ -n "$lsremote_argv" ] && grepq "$lsremote_argv" -F -- '--heads -- '; then
    pass "ls-remote invoked with -- before the positionals"
else
    fail "ls-remote missing the -- separator before positionals: ${lsremote_argv:-<no argv log>}"
fi
rm -rf "$tmp"

# stub_git_lsremote_sleep <tmp> <sleep-seconds> — makes `git
# ls-remote` hang past the configured timeout so resolve_marker_remote_head's
# DISTINCT timeout path (rc=2, not the generic "unreadable" rc=1) can be
# exercised without a genuinely unreachable network endpoint. Every other git
# subcommand execs straight through to the real binary.
stub_git_lsremote_sleep() {
    local tmp="$1" secs="$2" real
    real=$(command -v git)
    cat > "$tmp/bin/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "ls-remote" ]; then
    sleep $secs
    exit 1
fi
exec "$real" "\$@"
STUB
    chmod +x "$tmp/bin/git"
}

# stub_timeout_capture <tmp> — replaces the `timeout`/`gtimeout` binary
# resolve_marker_remote_head calls through with one that records the DURATION
# it was invoked with (to <tmp>/timeout_secs.log) and immediately reports a
# timeout (rc=124), without actually sleeping. This lets a test assert WHICH
# bound was selected (CodeRabbit dd570f08: a 0 must resolve to the 20s
# default, not reach the real timeout binary as a literal 0, which GNU
# `timeout` reads as "no timeout") without waiting out a real 20s bound.
stub_timeout_capture() {
    local tmp="$1"
    cat > "$tmp/bin/timeout" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then
    echo "timeout (stub) 1.0"
    exit 0
fi
shift 2
secs="\$1"
echo "\$secs" > "$tmp/timeout_secs.log"
exit 124
STUB
    chmod +x "$tmp/bin/timeout"
}

# 2b1a. an unresponsive push endpoint must refuse with a DISTINCT
# "timed out" reason, not the generic "remote-head-unreadable" one, and must
# not hang the gate past the configured bound (CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS
# overrides the 20s default so this test does not itself wait 20s).
# Skipped without a GNU timeout on PATH: clear-review-marker.sh's own bound then
# degrades to unbounded (see timeout-bin.sh), so the stub's 5s sleep would
# never hit the "past its timeout bound" path this case exists to exercise --
# it would instead fall through to the generic unreadable-remote refusal.
if [ -z "$_TIMEOUT_BIN" ]; then
    echo "  SKIP: ls-remote timeout case -- no GNU timeout/gtimeout on PATH"
else
    make_repo || exit 1
    write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    stub_git_lsremote_sleep "$tmp" 5
    export CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS=1
    run_clear "$tmp" 16 "ls-remote past its timeout bound -> exit 16 (fail closed)"
    unset CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS
    case "$LAST_CLEAR_OUT" in
        *"reason=remote-head-timeout"*|*"timed out"*)
            pass "ls-remote timeout: refusal names the DISTINCT timeout reason, not just the exit code" ;;
        *)
            fail "ls-remote timeout: refusal must name a distinct timeout reason, not the generic unreadable one" "out: $LAST_CLEAR_OUT" ;;
    esac
    rm -rf "$tmp"
fi

# 2b1b. CodeRabbit (dd570f08): CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS=0 must select
# the 20s default, not disable GNU timeout -- the repo documents 0 as an
# explicit opt-out for other timeout settings, but resolve_marker_remote_head
# has no unbounded mode: a 0 that reached `timeout` verbatim would mean "no
# timeout" to GNU timeout and let an unresponsive endpoint wedge the gate.
# Asserts the SELECTED duration directly (via stub_timeout_capture) rather
# than waiting out a real 20s bound.
if [ -z "$_TIMEOUT_BIN" ]; then
    echo "  SKIP: ls-remote timeout=0 case -- no GNU timeout/gtimeout on PATH"
else
    make_repo || exit 1
    write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    stub_timeout_capture "$tmp"
    export CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS=0
    run_clear "$tmp" 16 "CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS=0 -> the 20s default bound still applies, not unbounded"
    unset CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS
    captured_secs=$(cat "$tmp/timeout_secs.log" 2>/dev/null || true)
    case "$LAST_CLEAR_OUT" in
        *"reason=remote-head-timeout"*|*"timed out"*)
            if [ "$captured_secs" = "20" ]; then
                pass "ls-remote timeout=0: falls back to the 20s default (captured duration=$captured_secs), still reports the DISTINCT timeout reason"
            else
                fail "ls-remote timeout=0: expected the timeout binary to be invoked with duration=20, got '$captured_secs'" "out: $LAST_CLEAR_OUT"
            fi ;;
        *)
            fail "ls-remote timeout=0: expected the default-bound timeout reason" "out: $LAST_CLEAR_OUT" ;;
    esac
    rm -rf "$tmp"
fi

# 2b2. critic-panel writes raw finding rows at the full SHA, while
# a runbook using a short HEAD used to append the adjudicated verdict under a
# parallel short key. The short verdict append must normalize onto the full-key
# finding, so the disproved panel candidate stops blocking the marker.
make_repo || exit 1
_short=$(git -C "$tmp" rev-parse --short "$sha")
write_marker "$tmp" "$sha"
append_ledger "$tmp" "panel raw finding at full head" finding \
    --branch feat/x --head "$sha" --model codex --id codex-1 \
    --severity imp --file scripts/example.sh --line 7 --verdict ""
append_ledger "$tmp" "adjudicated verdict append at short head" finding \
    --branch feat/x --head "$_short" --model codex --id codex-1 \
    --severity imp --file scripts/example.sh --line 7 --verdict disproved
append_ledger "$tmp" "responder at short head normalizes" avail \
    --branch feat/x --head "$_short" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "full panel row plus short disproved verdict clears → exit 0"
if marker_exists "$tmp"; then fail "full+short verdict normalization: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 2d. A ledger head that only ABBREVIATES ambiguously must NOT certify the tip.
# This is finding (b) from public #468: the shipped gate matched ledger heads by
# string prefix, so a record written for a DIFFERENT commit whose abbreviation
# collides with the tip satisfied gates 3/4 — evidence for one commit clearing
# the marker of another.
#
# A real 7-char collision cannot be brute-forced in a test, so we produce the
# state a collision CREATES: a prefix git itself calls ambiguous. Copying an
# existing commit object to a filename sharing the tip's first 7 chars gives the
# prefix two commit candidates ("error: short object ID <x> is ambiguous"), which
# is exactly what the ledger head would hit in the real case. Resolve-then-compare
# yields no match => 14. Prefix matching yields a CLEARED marker => 0.
make_repo || exit 1
_tip7="${sha:0:7}"
_other=$(git -C "$tmp" rev-parse --verify "refs/heads/feat/x^")
cp "$tmp/.git/objects/${_other:0:2}/${_other:2}" \
   "$tmp/.git/objects/${sha:0:2}/${sha:2:5}aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
# Guard: assert the setup really produced AMBIGUITY, else this test passes
# vacuously (a test that cannot fail is worse than no test). A non-zero
# rev-parse alone is not enough (coderabbit): it would also cover a setup that
# broke for an unrelated reason, and the exit-14 assertion below would then be
# testing something other than the collision shape this case exists for. Require
# git's own ambiguity diagnostic. LC_ALL=C pins the message; `2>&1 >/dev/null`
# captures stderr ONLY (order matters — stderr to the capture, stdout dropped),
# and --quiet is omitted so the diagnostic is actually emitted.
_amb_err=$(LC_ALL=C git -C "$tmp" rev-parse --verify "${_tip7}^{commit}" 2>&1 >/dev/null)
_amb_rc=$?
if [ "$_amb_rc" -eq 0 ]; then
    fail "2d setup: '${_tip7}' still resolves — the ambiguity was not created"
elif ! grepq "$_amb_err" 'is ambiguous'; then
    fail "2d setup: '${_tip7}' failed to resolve but NOT from ambiguity — the collision shape was not reproduced (git said: ${_amb_err})"
else
    write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "$_tip7")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    run_clear "$tmp" 14 "ambiguous ledger abbreviation does not certify the tip → exit 14"
    if marker_exists "$tmp"; then pass; else fail "ambiguous ledger head: marker must REMAIN"; fi
fi
rm -rf "$tmp"

# 2c. A too-short/garbage head must NOT match everything (the >=7 guard).
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" '{"kind":"avail","head":"x","model":"codex","status":"ok"}'
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "garbage 1-char ledger head does not match → exit 14"
if marker_exists "$tmp"; then pass; else fail "garbage head: marker must REMAIN"; fi
rm -rf "$tmp"

# 2e. A short head naming a DIFFERENT, resolvable commit must not certify the
# tip. This is the shape ~every historical row in the real,
# append-only ledger has, and the one the prefix pre-filter short-circuits: the
# head resolves fine, it is simply not this commit. The verdict must be
# identical to what resolve-then-compare produced before the filter existed
# (refuse, 14) — the filter is a performance guard, never a decision. Paired
# with case 1's "short-sha ledger head matches full tip" (a short head that IS a
# prefix must still resolve and still clear) and with 2d (a prefix that is
# AMBIGUOUS must still resolve to nothing and still refuse), this pins all three
# arms of atHead.
make_repo || exit 1
_other=$(git -C "$tmp" rev-parse --verify "refs/heads/feat/x^")
_other8="${_other:0:8}"
# Guard against a vacuous pass: the case only exercises the pre-filter if the
# other head really is (a) resolvable and (b) NOT a prefix of the tip. A first-
# byte collision would silently turn this into a re-run of 2d.
if [ "${sha:0:8}" = "$_other8" ]; then
    fail "2e setup: '$_other8' collides with the tip prefix — non-prefix shape not reproduced"
elif ! git -C "$tmp" rev-parse --verify --quiet "${_other8}^{commit}" >/dev/null 2>&1; then
    fail "2e setup: '$_other8' does not resolve — the resolvable-other-commit shape was not reproduced"
else
    write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "$_other8")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    run_clear "$tmp" 14 "short ledger head at a DIFFERENT commit does not certify the tip → exit 14"
    if marker_exists "$tmp"; then pass; else fail "short head at other commit: marker must REMAIN"; fi
fi
rm -rf "$tmp"

# _audit_reason <captured-stdout> — the refusal reason out of
# clear-review-marker.sh's own audit line. audit() writes "<ts> clear-cr-marker
# REFUSED reason=<r> ..." to STDOUT (the transcript); diagnostics go to stderr.
# Case 2f asserts on this reason because the mutant and the shipped script must
# refuse for the SAME reason: the prefix pre-filter is a performance
# guard, never a decision. That invariance is the half of the evidence that
# makes the resolve() spawn the ONLY discriminator between the two arms
_audit_reason() {
    printf '%s\n' "$1" \
        | sed -n 's/.*clear-cr-marker REFUSED reason=\([^ ]*\).*/\1/p' \
        | sed -n '1p'
}

# 2f. Prefix pre-filter, MUTATION test (a regression test that checks only the
# unchanged refusal verdict would still pass if the prefix pre-filter
# were removed). 2e above pins the VERDICT the filter must never change, but
# resolve()-then-compare produces the SAME exit-14 refusal with or without the
# filter, so 2e alone cannot tell whether the filter still runs. This case adds
# the missing half: prove the filter actually SKIPS the resolve() git spawn for
# a non-prefix head on the shipped script (unmutated arm), then build a mutant
# copy of clear-review-marker.sh with the ONE filter line removed and prove that
# mutant (a) still refuses with the SAME verdict — the filter is a performance
# guard, never a decision — while (b) NOW spawning the resolve() call the
# filter used to skip. Arm (b) is the property that goes RED if the real
# filter is ever deleted; 2e's verdict-only assertion cannot see that at all.
#
# Arm (b) is now stated as a single RED-control CONTRACT assertion
# (scripts/lib/red-control.sh) instead of three hand-rolled
# comparisons. The contract asserts the mutant RAN (rc=14, same refusal), that
# it PRODUCED a value, and that the value is the SPECIFIC predicted wrong one —
# `reason=<same> marker=present resolve_spawned=yes`. The audited refusal
# reason is deliberately part of the observed value: it is the INVARIANCE half
# of the evidence (the pre-filter must not change the verdict), so a mutant
# that refused for some OTHER reason is reported as wrong-mutation rather than
# silently credited with the spawn it caused. Both predicted values are derived
# from the unmutated arm above, never hardcoded.
#
# Instrumented via GIT_TRACE, not a PATH shim: clear-review-marker.sh's resolve()
# runs `git rev-parse ...` from inside an embedded `node -e` script via
# child_process.execFileSync("git", ...), with no shell. On native Windows
# that spawn resolves "git" straight to the real .exe on PATH — the loader
# only auto-appends ".exe", never the shell's PATHEXT list, so a PATH-shimmed
# *extensionless* script (the shape stub_git_log_lsremote_argv above uses for
# BASH-invoked git calls) is invisible to it, and Node refuses to spawn a
# `.cmd`/`.bat` shim at all without `shell:true`. git's own GIT_TRACE facility
# sidesteps both: the real git binary honors it, execFileSync's child inherits
# it like any other env var, and it needs no executable stub at all.
make_repo || exit 1
_other=$(git -C "$tmp" rev-parse --verify "refs/heads/feat/x^")
_other8="${_other:0:8}"
# Same two setup guards as 2e above — still needed here for the same reason.
if [ "${sha:0:8}" = "$_other8" ]; then
    fail "2f setup: '$_other8' collides with the tip prefix — non-prefix shape not reproduced"
elif ! git -C "$tmp" rev-parse --verify --quiet "${_other8}^{commit}" >/dev/null 2>&1; then
    fail "2f setup: '$_other8' does not resolve — the resolvable-other-commit shape was not reproduced"
else
    write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "$_other8")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    # The exact resolve() invocation atHead makes for this head — git's own
    # trace quotes it (single-quoted: the args contain `{`/`}`).
    _resolve_needle="rev-parse --verify --quiet '${_other8}^{commit}'"

    # Unmutated arm: the shipped script. stdout (the audit transcript) is
    # captured SEPARATELY from stderr now — the audited refusal reason feeds
    # the RED control's predicted values below and must not be polluted by
    # diagnostics; stderr is still surfaced in every failure message here.
    rm -f "$tmp/.git-trace.log"
    _rc=0
    _errfile="$tmp/.2f-unmutated.err"
    _out=$(cd "$tmp" && GIT_TRACE="$tmp/.git-trace.log" bash "$tmp/scripts/cr/clear-review-marker.sh" 2>"$_errfile") || _rc=$?
    _err=$(cat "$_errfile" 2>/dev/null)
    if [ "$_rc" -eq 14 ]; then pass; else fail "2f unmutated: expected refusal rc=14, got $_rc ($_out — stderr: $_err)"; fi
    if marker_exists "$tmp"; then pass; else fail "2f unmutated: marker must REMAIN (stderr: $_err)"; fi
    # THREE arms, not two. The old two-arm form treated a MISSING
    # or EMPTY trace log as proof the filter skipped the spawn — absence of
    # evidence scored as evidence, the same vacuity class the RED-control
    # contract exists to refuse. The unmutated run always spawns other git
    # calls, so a non-empty trace is the normal case and an empty one means the
    # instrumentation, not the filter, is what failed.
    _trace_unmutated=""
    [ -s "$tmp/.git-trace.log" ] && _trace_unmutated=$(cat "$tmp/.git-trace.log")
    if [ -z "$_trace_unmutated" ]; then
        _resolve_unmutated="no-trace"
        fail "2f unmutated: GIT_TRACE wrote no trace to $tmp/.git-trace.log — the 'the pre-filter skipped the resolve() spawn' conclusion would rest on an ABSENT trace, which proves nothing either way"
    elif grepq "$_trace_unmutated" -F -- "$_resolve_needle"; then
        _resolve_unmutated="yes"
        fail "2f unmutated: the prefix pre-filter did not skip the resolve() spawn for the non-prefix head — it is not actually filtering"
    else
        _resolve_unmutated="no"
        pass
    fi
    _reason_unmutated=$(_audit_reason "$_out")

    # Build the mutant: byte-identical except the ONE prefix pre-filter
    # line is removed. Verify the mutation actually applied (present before,
    # absent after, and the diff is exactly that one line) before trusting the
    # result — a no-op edit here would let this whole case pass vacuously,
    # mirroring the 2d/2e setup guards above.
    _prefilter_line='      if (!e.FULL_SHA.startsWith(h)) return false;'
    awk -v line="$_prefilter_line" '$0 != line' "$tmp/scripts/cr/clear-review-marker.sh" > "$tmp/scripts/cr/clear-cr-marker.mutant.sh"
    _pre_count=$(grep -Fc -- "$_prefilter_line" "$tmp/scripts/cr/clear-review-marker.sh")
    _post_count=$(grep -Fc -- "$_prefilter_line" "$tmp/scripts/cr/clear-cr-marker.mutant.sh")
    _diff_lines=$(diff "$tmp/scripts/cr/clear-review-marker.sh" "$tmp/scripts/cr/clear-cr-marker.mutant.sh" | grep -c '^[<>]')
    if [ -z "$_reason_unmutated" ]; then
        fail "2f setup: the unmutated arm audited no REFUSED reason (stdout: $_out) — an empty reason would silently weaken BOTH predicted values of the RED control below"
    elif [ "$_pre_count" -ge 1 ] && [ "$_post_count" -eq 0 ] && [ "$_diff_lines" -eq 1 ]; then
        rm -f "$tmp/.git-trace.log"
        # The helper's stderr capture lands in $tmp, which this case already
        # `rm -rf`s below.
        # shellcheck disable=SC2034  # read by the sourced red-control.sh
        RED_CONTROL_TMPDIR="$tmp"
        red_control_run --cwd "$tmp" --env GIT_TRACE="$tmp/.git-trace.log" \
            -- bash "$tmp/scripts/cr/clear-cr-marker.mutant.sh"
        # Same three arms as the unmutated side: `no-trace` must NOT collapse
        # into `no`, or a mutant whose instrumentation silently failed would
        # read as "the spawn did not happen".
        _trace_mutant=""
        [ -s "$tmp/.git-trace.log" ] && _trace_mutant=$(cat "$tmp/.git-trace.log")
        if [ -z "$_trace_mutant" ]; then
            _resolve_mutant="no-trace"
        elif grepq "$_trace_mutant" -F -- "$_resolve_needle"; then
            _resolve_mutant="yes"
        else
            _resolve_mutant="no"
        fi
        _marker_mutant=absent
        marker_exists "$tmp" && _marker_mutant=present
        if red_control_assert --label "2f" --expect-rc 14 \
            --observed     "reason=$(_audit_reason "$RED_CONTROL_OUT") marker=$_marker_mutant resolve_spawned=$_resolve_mutant" \
            --expect-wrong "reason=$_reason_unmutated marker=present resolve_spawned=yes" \
            --correct      "reason=$_reason_unmutated marker=present resolve_spawned=$_resolve_unmutated" \
            --note "removing the prefix pre-filter forces the resolve() git spawn the filter used to skip, while the verdict is unchanged (same audited refusal reason, marker still present, same rc=14) — GitHub #2010"
        then
            pass
        else
            fail "2f mutant: RED control did not hold (see the RED-control diagnostic above)"
        fi
    else
        fail "2f setup: mutation of the prefix pre-filter line was not reproduced cleanly (pre=$_pre_count post=$_post_count diff_lines=$_diff_lines)"
    fi
    rm -f "$tmp/scripts/cr/clear-cr-marker.mutant.sh" "$tmp/.git-trace.log"
fi
rm -rf "$tmp"

# 3. Remote at A + local/ledger at B must refuse. `gh pr create --head feat/x`
# opens from the REMOTE ref and does not push, so local evidence for B must never
# clear a marker while origin still proposes A.
make_repo || exit 1
write_marker "$tmp" "$sha"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later reviewed work") >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_ledger "$tmp" "$(avail_ok "${_tip:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "remote at A + local reviewed B → exit 16"
if marker_exists "$tmp"; then pass; else fail "remote/local mismatch: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'REFUSED reason=remote-head-mismatch'; then
    pass
else
    fail "remote/local mismatch refusal must identify the remote head binding"
fi
rm -rf "$tmp"

# 3a2. Legacy 3-field marker (older writer, no remote binding at
# all) -> refuse with reason=unbound-marker-remote, and the remedy text must
# name the up-to-date-push trap + empty-commit recovery (the safety net for
# unbound paths the other fixes don't reach, e.g. a marker written by an
# older writer).
make_repo || exit 1
mkdir -p "$tmp/.git/cr-pending/feat"
printf '2026-07-16T10:00:00+02:00 | %s | full\n' "$sha" > "$tmp/.git/cr-pending/feat/x"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "3-field marker without remote binding → exit 16"
if marker_exists "$tmp"; then pass; else fail "unbound-remote marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'REFUSED reason=unbound-marker-remote'; then
    pass
else
    fail "3-field marker refusal must carry reason=unbound-marker-remote, not a generic failure"
fi
if grepq "$LAST_CLEAR_OUT" 'KNOWN TRAP:'; then
    pass
else
    fail "unbound-marker-remote remedy must name the up-to-date trap + empty-commit recovery"
fi
rm -rf "$tmp"

# 3b. Pre-endpoint 5-field marker (older writer) → refuse with the SPECIFIC
# unbound-endpoint reason, never rc alone: remint by re-push.
make_repo || exit 1
mkdir -p "$tmp/.git/cr-pending/feat"
printf '2026-07-16T10:00:00+02:00 | %s | full | origin | refs/heads/feat/x\n' "$sha" > "$tmp/.git/cr-pending/feat/x"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "5-field marker without endpoint+base → exit 16"
if marker_exists "$tmp"; then pass; else fail "unbound-endpoint marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'REFUSED reason=unbound-marker-endpoint'; then
    pass
else
    fail "5-field marker refusal must carry reason=unbound-marker-endpoint, not a generic failure"
fi
if grepq "$LAST_CLEAR_OUT" 'KNOWN TRAP:'; then
    pass
else
    fail "unbound-marker-endpoint remedy must name the up-to-date trap + empty-commit recovery"
fi
rm -rf "$tmp"

# 3c. Alias mutated AFTER the push (this repo's lane tooling repoints
# remote.origin.url/pushurl as a quarantine mechanism): the marker's recorded
# ENDPOINT must be consulted, so clearance still SUCCEEDS while the alias is
# dead. Alias-resolving code would fail remote-head-unreadable
# here — the discriminating direction.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
git -C "$tmp" remote set-url origin "$tmp/nonexistent.git"
run_clear "$tmp" 0 "mutated alias + intact endpoint → exit 0 (endpoint consulted, not alias)"
if marker_exists "$tmp"; then fail "endpoint-verified clear: marker should be GONE despite dead alias"; else pass; fi
rm -rf "$tmp"

# 3d. Fetch/push divergence: the marker's endpoint names the repo the push
# actually targeted, whose head is OLDER than the tip; the alias still resolves
# to the up-to-date test-origin. Alias-resolving code would clear; the endpoint
# head must refuse with remote-head-mismatch naming the endpoint.
make_repo || exit 1
_old=$(git -C "$tmp" rev-parse --verify "refs/heads/feat/x^")
(cd "$tmp" && git init -q --bare .git/test-pushdest.git && git push -q .git/test-pushdest.git "$_old:refs/heads/feat/x") >/dev/null 2>&1
write_marker "$tmp" "$sha" full .git/test-pushdest.git
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "endpoint head differs though alias head matches → exit 16"
if marker_exists "$tmp"; then pass; else fail "endpoint-mismatch marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'reason=remote-head-mismatch' &&
   grepq "$LAST_CLEAR_OUT" 'test-pushdest'; then
    pass
else
    fail "endpoint-mismatch refusal must name the ENDPOINT it checked (not the alias)"
fi
rm -rf "$tmp"

# 3a. Once the actual remote is at the ledger-certified current tip, a stale
# full-lane marker may still clear through the explicit ledger-backed fallback.
make_repo || exit 1
write_marker "$tmp" "$sha"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later reviewed work" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_ledger "$tmp" "$(avail_ok "${_tip:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "stale marker + pushed clean ledger tip → exit 0"
if marker_exists "$tmp"; then fail "stale marker + pushed clean tip: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" 'WARNING: marker certifies' &&
   grepq "$LAST_CLEAR_OUT" 'CLEARED reason=stale-marker-superseded-by-ledger-at-tip'; then
    pass
else
    fail "stale-marker clearance must warn and audit the ledger-backed fallback" "$LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

# 3a. A stale docs-audit marker must never clear on lane-less ledger evidence at
# the newer tip. The docs lane was selected from the old marker BEFORE this gate,
# and avail rows do not record which lane reviewed the code. Refuse repeatedly
# until a new push remints the marker and reclassifies the current diff.
make_repo || exit 1
write_marker "$tmp" "$sha" docs-audit
(cd "$tmp" && printf 'code\n' > code.sh && git add code.sh && git commit -qm "later code work" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_ledger "$tmp" "$(avail_ok "${_tip:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "stale docs-audit marker + code at tip cannot clear through docs lane → exit 14"
if marker_exists "$tmp"; then pass; else fail "stale docs lane: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'REFUSED reason=stale-docs-lane-untrusted'; then
    pass
else
    fail "stale docs lane refusal must identify the untrusted lane"
fi
run_clear "$tmp" 14 "repeating clear without a remint still refuses stale docs lane → exit 14"
if marker_exists "$tmp"; then pass; else fail "repeated stale docs clear: marker must REMAIN"; fi
rm -rf "$tmp"

# 3b. Stale marker + NO responders at the current tip still refuses. Evidence at
# the old marker SHA must not certify the new code.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later unreviewed work" && git push -q origin feat/x) >/dev/null 2>&1
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "stale marker + no responders at tip → exit 14"
if marker_exists "$tmp"; then pass; else fail "stale marker without tip evidence: marker must REMAIN"; fi
rm -rf "$tmp"

# 3c. Stale marker + a responder AND an unresolved blocker at the current tip
# still refuses at gate 4; the fallback is not a bypass.
make_repo || exit 1
write_marker "$tmp" "$sha"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later blocked work" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_ledger "$tmp" "$(avail_ok "${_tip:0:8}")" "$(finding "${_tip:0:8}" imp agreed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "stale marker + blocking finding at tip → exit 15"
if marker_exists "$tmp"; then pass; else fail "stale marker with tip blocker: marker must REMAIN"; fi
rm -rf "$tmp"

# 4. Zero responders = MISSING signal, not clean (the CodeRabbit rate-limit
# shape). An `unavailable` record alone must NOT clear the gate.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_bad "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "only 'unavailable' critics → exit 14 (missing != clean)"
if marker_exists "$tmp"; then pass; else fail "no responders: marker must REMAIN"; fi
rm -rf "$tmp"

# 4a. a `score` row (one per completed critic run, carrying the raw
# artifact path) is EVIDENCE about a verdict, not a responder — it must never
# satisfy gate 3 on its own, and must not disturb a clear that has a real avail.
_score_row() { printf '{"kind":"score","head":"%s","model":"codex","critical":0,"important":0,"suggestions":0,"raw_path":"/x/y.raw"}' "$1"; }
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(_score_row "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "a score row alone is not a responder → exit 14"
if marker_exists "$tmp"; then pass; else fail "score row alone: marker must REMAIN"; fi
rm -rf "$tmp"
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(_score_row "${sha:0:8}")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "score row + real responder clears exactly as before → exit 0"
rm -rf "$tmp"

# 4a-1. a lane=full marker on a branch with `score` rows but no
# `preflight` row stamped before its first `score` row is refused (/pr-check
# step 2.8 was skipped). Rows carry the branch + ts the real writer stamps.
_pf_score() { printf '{"kind":"score","ts":"%s","branch":"feat/x","head":"%s","model":"codex","critical":0,"important":0,"suggestions":0,"raw_path":"/x/y.raw"}' "$1" "$2"; }
_pf_row()   { printf '{"kind":"preflight","ts":"%s","branch":"feat/x","head":"%s","hits":[],"hit_n":0,"fixed":0,"waived":0,"checked":0}' "$1" "$2"; }
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(_pf_score 2026-11-01T10:05:00Z deadbeef0)" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "score rows and no preflight row on a full lane → exit 14"
if marker_exists "$tmp"; then pass; else fail "no preflight row: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" -F 'step 2.8' && grepq "$LAST_CLEAR_OUT" -F 'ledger-append.sh preflight --head'; then pass; else fail "refusal must name step 2.8 and the exact preflight command: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# Control: a preflight row stamped before the first score row clears as before.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(_pf_row 2026-11-01T09:00:00Z "$sha")" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "preflight row before the first score row → exit 0"
rm -rf "$tmp"

# A preflight row stamped AFTER the first score row does not count.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(_pf_row 2026-11-01T11:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "preflight row only after the first score row → exit 14"
rm -rf "$tmp"

# A preflight row of ANOTHER branch does not count.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(_pf_row 2026-11-01T09:00:00Z "$sha" | sed 's|feat/x|feat/other|')" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "another branch's preflight row does not count → exit 14"
rm -rf "$tmp"

# Exempt: a branch whose first score row predates the gate.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(_pf_score 2026-10-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "first score row predates the gate → exit 0"
rm -rf "$tmp"

# 4e-a. Only a score row at a commit this branch added counts. A design-skill
# row at a spec id, a row at the base and a row at a commit off the branch all
# precede the preflight; the first score at a branch commit follows it.
make_repo || exit 1
write_marker "$tmp" "$sha"
_pf_main=$(git -C "$tmp" rev-parse --verify refs/heads/main)
_pf_side=$(git -C "$tmp" commit-tree "$_pf_main^{tree}" -p "$_pf_main" -m side)
write_ledger "$tmp" "$(_pf_score 2026-11-01T03:39:00Z himmel-8519-spec)" "$(_pf_score 2026-11-01T04:21:00Z "${_pf_main:0:8}")" \
    "$(_pf_score 2026-11-01T05:00:00Z "${_pf_side:0:8}")" "$(_pf_row 2026-11-01T07:17:54Z "$sha")" \
    "$(_pf_score 2026-11-01T07:19:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "4e-a score rows off the branch before the preflight do not count → exit 0"
rm -rf "$tmp"

# 4e-b. Control: a branch commit scored before any preflight is still refused,
# and a design-skill row from before the gate shipped earns it no exemption.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(_pf_score 2026-10-01T10:00:00Z himmel-8519-spec)" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" \
    "$(_pf_row 2026-11-01T11:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "4e-b a branch commit scored before the preflight → exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-preflight'; then pass; else
    fail "4e-b must refuse with reason=missing-preflight: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 4e-e. The shape a real design panel writes: critic-first-pass.sh stamps the full
# commit at HEAD, here the base the branch was cut from, before any preflight.
make_repo || exit 1
write_marker "$tmp" "$sha"
_pf_base=$(git -C "$tmp" rev-parse --verify refs/heads/main)
write_ledger "$tmp" "$(_pf_score 2026-11-01T03:39:00Z "$_pf_base")" "$(_pf_row 2026-11-01T07:17:54Z "$sha")" \
    "$(_pf_score 2026-11-01T07:19:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "4e-e a design panel score at the base commit before the preflight does not count → exit 0"
rm -rf "$tmp"

_pf_docs_then_code() {
    { git -C "$tmp" reset -q --soft main && mkdir -p "$tmp/docs" && echo d > "$tmp/docs/a.md" \
        && git -C "$tmp" add docs/a.md && git -C "$tmp" commit -qm docs -- docs/a.md && _pf_docs=$(git -C "$tmp" rev-parse --verify HEAD) \
        && git -C "$tmp" commit -qam code && sha=$(git -C "$tmp" rev-parse --verify HEAD) \
        && git -C "$tmp" push -q -f origin feat/x; } >/dev/null 2>&1
}
make_repo || exit 1
if _pf_docs_then_code; then
    write_marker "$tmp" "$sha"
    write_ledger "$tmp" "$(_pf_score 2026-11-10T03:38:35Z "${_pf_docs:0:8}")" "$(_pf_row 2026-11-10T03:48:01Z "$sha")" \
        "$(_pf_score 2026-11-10T03:48:13Z "$sha")" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    run_clear "$tmp" 0 "4e-f a docs-audit round then a full-lane round with its own preflight → exit 0"
else fail "4e-f fixture: docs then code history"; fi
rm -rf "$tmp"

make_repo || exit 1
if _pf_docs_then_code; then
    write_marker "$tmp" "$sha"
    write_ledger "$tmp" "$(_pf_score 2026-11-10T03:38:35Z "${_pf_docs:0:8}")" "$(_pf_score 2026-11-10T03:48:13Z "$sha")" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    run_clear "$tmp" 14 "4e-g a docs-audit round then a full-lane round with no preflight → exit 14"
    if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-preflight'; then pass; else
        fail "4e-g must refuse with reason=missing-preflight: $LAST_CLEAR_OUT"; fi
else fail "4e-g fixture: docs then code history"; fi
rm -rf "$tmp"

make_repo || exit 1
if _pf_docs_then_code && { git -C "$tmp" checkout -q main && echo m > "$tmp/m.sh" && git -C "$tmp" add m.sh \
    && git -C "$tmp" commit -qm base-moved && git -C "$tmp" checkout -q feat/x && git -C "$tmp" merge -q --no-edit main \
    && sha=$(git -C "$tmp" rev-parse --verify HEAD) && git -C "$tmp" push -q origin main feat/x; } >/dev/null 2>&1; then
    write_marker "$tmp" "$sha"
    write_ledger "$tmp" "$(_pf_score 2026-11-10T03:38:35Z "${_pf_docs:0:8}")" "$(_pf_row 2026-11-10T03:48:01Z "$sha")" \
        "$(_pf_score 2026-11-10T03:48:13Z "$sha")" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    run_clear "$tmp" 0 "4e-h a docs round, then the base merged into the branch, then a full-lane round → exit 0"
else fail "4e-h fixture: docs then code history with a merged-forward base"; fi
rm -rf "$tmp"

# 4e-c. Fail closed: a merge-base that cannot be read never reports ok.
make_repo || exit 1
write_marker "$tmp" "$sha" full .git/test-origin.git deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
write_ledger "$tmp" "$(_pf_row 2026-11-01T09:00:00Z "$sha")" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "4e-c an unreadable merge-base fails closed → exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=preflight-unreadable'; then pass; else
    fail "4e-c must refuse with reason=preflight-unreadable: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "4e-c: marker must REMAIN"; fi
rm -rf "$tmp"

# 4e-d. Fail closed: a commit-shaped head that resolves to nothing, or a score
# row with no head at all, might be this branch's, so neither reports ok.
for _pf_bad in deadbeef0 ""; do
    make_repo || exit 1
    write_marker "$tmp" "$sha"
    write_ledger "$tmp" "$(_pf_row 2026-11-01T09:00:00Z "$sha")" "$(_pf_score 2026-11-01T09:30:00Z "$_pf_bad")" \
        "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    run_clear "$tmp" 14 "4e-d an unreadable score head [$_pf_bad] fails closed → exit 14"
    if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=preflight-unreadable'; then pass; else
        fail "4e-d [$_pf_bad] must refuse with reason=preflight-unreadable: $LAST_CLEAR_OUT"; fi
    rm -rf "$tmp"
done

# Exempt: the docs-audit lane owes no step 2.8 pass.
make_repo || exit 1
write_marker "$tmp" "$sha" docs-audit
write_ledger "$tmp" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "docs-audit lane with score rows and no preflight → exit 0"
rm -rf "$tmp"

# 4f. A lane=full marker whose diff touches a guard or gate file needs a
# `blast` row (the blast-radius pass) stamped with the branch, at any head.
# _bl_row <branch> <head> <status> [reason]
_bl_row() { printf '{"kind":"blast","ts":"2026-11-01T10:30:00Z","branch":"%s","head":"%s","status":"%s"%s}' "$1" "$2" "$3" "${4:+,\"reason\":\"$4\"}"; }
# guard_tip <tmp> <path> — commit <path> alone on feat/x, push it, and point
# `sha` at the new tip so the marker binds a diff that touches <path>.
guard_tip() {
    mkdir -p "$1/$(dirname "$2")" && echo 'exit 0' > "$1/$2" \
        && git -C "$1" add -- "$2" && git -C "$1" commit -q -m guard -- "$2" \
        && git -C "$1" push -q origin feat/x >/dev/null 2>&1 \
        && sha=$(git -C "$1" rev-parse --verify HEAD)
}
# blast_case <path> <lane> <first-score-ts> <ledger-extra...> — a fixture
# whose tip changes <path>, with a marker minted after the blast gate, an
# avail-ok row, a preflight row before the first score row, and the extra
# rows given.
_bl_ts=2026-11-01T10:00:00+00:00
blast_case() {
    local path="$1" lane="$2" score_ts="$3"; shift 3
    make_repo || exit 1
    guard_tip "$tmp" "$path" || { fail "guard_tip $path"; return 1; }
    write_marker "$tmp" "$sha" "$lane" "" "" "$_bl_ts"
    write_ledger "$tmp" "$(_pf_row 2026-09-01T09:00:00Z "$sha")" "$(_pf_score "$score_ts" "$sha")" "$(avail_ok "${sha:0:8}")" "$@"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
}
blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z
run_clear "$tmp" 14 "guard diff, full lane, no blast row → exit 14"
if marker_exists "$tmp"; then pass; else fail "no blast row: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" -F 'ledger-append.sh blast --head' && grepq "$LAST_CLEAR_OUT" -F 'reason=missing-blast-radius'; then pass; else fail "refusal must name the exact blast row command and reason=missing-blast-radius: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

blast_case scripts/ci/check-x.sh full 2026-11-01T10:00:00Z
run_clear "$tmp" 14 "gate-script diff (scripts/ci/check-*), no blast row → exit 14"
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z "$(_bl_row feat/x deadbeef0 ran)"
run_clear "$tmp" 0 "guard diff with a blast row at an earlier head → exit 0"
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z "$(_bl_row feat/x deadbeef0 off 'rename only')"
run_clear "$tmp" 0 "guard diff with an off row and a reason → exit 0"
if grepq "$(cat "$tmp/.git/clear-cr-marker.log" 2>/dev/null)" -F 'blast=off reason=rename only'; then pass; else fail "an off-row clear must audit blast=off and its reason"; fi
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z "$(_bl_row feat/x deadbeef0 off)"
run_clear "$tmp" 14 "an off row with no reason does not count → exit 14"
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z "$(_bl_row feat/other deadbeef0 ran)"
run_clear "$tmp" 14 "only another branch's blast row → exit 14"
rm -rf "$tmp"

blast_case scripts/hooks/test-x.sh full 2026-11-01T10:00:00Z
run_clear "$tmp" 0 "diff changes only a hook test file → exit 0"
rm -rf "$tmp"

blast_case scripts/hooks/fixtures/guard-x.sh full 2026-11-01T10:00:00Z
run_clear "$tmp" 0 "diff changes only a hook fixture file → exit 0"
rm -rf "$tmp"

# The scope lives in blast-scope.cjs: a gate whose module is missing refuses closed.
blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z "$(_bl_row feat/x deadbeef0 ran)"
rm -f "$tmp/scripts/cr/blast-scope.cjs"
run_clear "$tmp" 14 "blast-scope.cjs missing → exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'reason=blast-radius-unreadable'; then pass; else fail "a missing blast-scope.cjs must refuse as unreadable: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# blast-scope.cjs CLI: NUL-separated paths in, touched or untouched out.
_bs_cli() { printf '%b' "$1" | node "$(dirname "$CLEAR")/blast-scope.cjs"; }
if [ "$(_bs_cli 'docs/a.md\0scripts/hooks/guard-x.sh\0')" = touched ]; then pass; else fail "blast-scope CLI: a guard path must print touched"; fi
if [ "$(_bs_cli 'scripts/hooks/test-x.sh\0scripts/hooks/fixtures/a.sh\0docs/a.md')" = untouched ]; then pass; else fail "blast-scope CLI: test-* and fixture paths must print untouched"; fi
node "$(dirname "$CLEAR")/blast-scope.cjs" < "$(dirname "$CLEAR")" >/dev/null 2>&1; _bs_rc=$?
if [ "$_bs_rc" -eq 2 ]; then pass; else fail "blast-scope CLI: an unreadable stdin must exit 2 (got $_bs_rc)"; fi

# A rename out of scope still touches the guard: git's default rename
# detection would list only the destination.
make_repo || exit 1
guard_tip "$tmp" scripts/hooks/guard-x.sh || fail "guard_tip scripts/hooks/guard-x.sh"
_bl_base="$sha"
if ! { mkdir -p "$tmp/docs" && git -C "$tmp" mv scripts/hooks/guard-x.sh docs/guard-x.sh \
    && git -C "$tmp" commit -q -m move -- scripts/hooks/guard-x.sh docs/guard-x.sh && git -C "$tmp" push -q origin feat/x >/dev/null 2>&1; }; then
    fail "rename fixture"
fi
sha=$(git -C "$tmp" rev-parse --verify HEAD)
write_marker "$tmp" "$sha" full "" "$_bl_base" "$_bl_ts"
write_ledger "$tmp" "$(_pf_row 2026-09-01T09:00:00Z "$sha")" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "guard file renamed out of scope, no blast row → exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'reason=missing-blast-radius'; then pass; else fail "a rename out of scope must refuse for the blast row: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh docs-audit 2026-11-01T10:00:00Z
run_clear "$tmp" 0 "docs-audit lane owes no blast row → exit 0"
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-10-01T10:00:00Z
run_clear "$tmp" 0 "first score row predates the blast gate → exit 0"
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z
write_marker "$tmp" "$sha" full "" "" 2026-10-01T10:00:00+00:00
run_clear "$tmp" 0 "marker minted before the blast gate → exit 0"
rm -rf "$tmp"

make_repo || exit 1
guard_tip "$tmp" scripts/hooks/guard-x.sh || fail "guard_tip scripts/hooks/guard-x.sh"
write_marker "$tmp" "$sha" full "" "" "$_bl_ts"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "guard diff on a branch with no score row (Claude floor only) → exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'reason=missing-blast-radius'; then pass; else fail "a floor-only guard diff must refuse for the blast row: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# A marker base that looks like a git option is a revision, never an option.
blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z
write_marker "$tmp" "$sha" full "" "--output=$tmp/owned" "$_bl_ts"
run_clear "$tmp" 14 "marker base shaped like a git option → exit 14"
if [ -z "$(find "$tmp" -maxdepth 1 -name 'owned*' -print -quit)" ]; then pass; else fail "a marker base must never be read as a git diff option"; fi
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z "$(_bl_row feat/x deadbeef0 off 'rename only via=forged')"
run_clear "$tmp" 0 "off row whose reason carries a key=value → exit 0"
if grepq "$(cat "$tmp/.git/clear-cr-marker.log" 2>/dev/null)" -F 'via=forged'; then fail "an off reason must not add a field to the CLEARED audit line"; else pass; fi
rm -rf "$tmp"

_cm_ts=2026-12-01T10:00:00+00:00
_CM_CODE='# keep the lock order stable\necho hi\n'
_CM_GONE=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
_cm_row() { printf '{"kind":"comments","ts":"2026-12-01T10:30:00Z","branch":"%s","head":"%s","status":"%s"%s%s}' "$1" "$2" "$3" "${4:+,\"count\":$4}" "${5:+,\"reason\":\"$5\"}"; }
cm_commit() {
    mkdir -p "$1/$(dirname "$2")" && printf '%b' "$3" > "$1/$2" \
        && git -C "$1" add -- "$2" && git -C "$1" commit -q -m "add $2" -- "$2" \
        && git -C "$1" push -q origin feat/x >/dev/null 2>&1 \
        && sha=$(git -C "$1" rev-parse --verify HEAD)
}
cm_start() {
    make_repo || exit 1
    cm_commit "$tmp" src/a.sh "$_CM_CODE" || fail "cm_commit src/a.sh"
    _cm_c1="$sha"
}
cm_finish() {
    local ts="$1"; shift
    write_marker "$tmp" "$sha" full "" "" "$ts"
    write_ledger "$tmp" "$(_pf_row 2026-09-01T09:00:00Z "$sha")" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")" "$@"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
}
cm_reason() { if grepq "$LAST_CLEAR_OUT" -F "reason=$1"; then pass; else fail "$2: must refuse with reason=$1: $LAST_CLEAR_OUT"; fi; }
CM_ANCHOR_SELF=1

cm_start; cm_finish "$_cm_ts"
run_clear "$tmp" 14 "diff adds a code comment, no comments row → exit 14"
cm_reason missing-comment-review "no comments row"
if marker_exists "$tmp"; then pass; else fail "no comments row: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" -F 'ledger-append.sh comments --head'; then pass; else fail "the refusal must name the comments row command: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

cm_start; cm_finish "$_cm_ts" "$(_cm_row feat/x "$sha" ok 2)"
run_clear "$tmp" 0 "comments row at the clearing head → exit 0"
if grepq "$(cat "$tmp/.git/clear-cr-marker.log" 2>/dev/null)" -F 'comments=ok'; then pass; else fail "a row-backed clear must audit comments=ok"; fi
rm -rf "$tmp"

cm_start; cm_commit "$tmp" src/b.sh '# a second reason\necho 2\n' || fail "cm_commit src/b.sh"
cm_finish "$_cm_ts" "$(_cm_row feat/x "$_cm_c1" ok 1)"
run_clear "$tmp" 14 "row at an earlier head, a later commit adds a comment → exit 14"
cm_reason missing-comment-review "earlier row, later comment"
rm -rf "$tmp"

cm_start; cm_commit "$tmp" notes.txt 'plain prose\n' || fail "cm_commit notes.txt"
cm_finish "$_cm_ts" "$(_cm_row feat/x "$_cm_c1" ok 1)"
run_clear "$tmp" 0 "row at an earlier head, a later commit adds no comment → exit 0"
rm -rf "$tmp"

cm_start; cm_finish "$_cm_ts" "$(_cm_row feat/x "$sha" off '' codex-lane)"
run_clear "$tmp" 0 "off row with reason codex-lane → exit 0"
if grepq "$(cat "$tmp/.git/clear-cr-marker.log" 2>/dev/null)" -F 'comments=off reason=codex-lane'; then pass; else fail "an off-row clear must audit comments=off and its reason"; fi
rm -rf "$tmp"

cm_start; cm_finish "$_cm_ts" "$(_cm_row feat/other "$sha" ok 1)"
run_clear "$tmp" 14 "only another branch's comments row → exit 14"
rm -rf "$tmp"

make_repo || exit 1
cm_commit "$tmp" src/n.sh 'echo hi\n' || fail "cm_commit src/n.sh"
cm_finish "$_cm_ts"
run_clear "$tmp" 0 "diff adds code but no comment line, no row → exit 0"
rm -rf "$tmp"

make_repo || exit 1
cm_commit "$tmp" src/j.js '/**\n * Does the thing.\n */\nmodule.exports = 1;\n' || fail "cm_commit src/j.js"
cm_finish "$_cm_ts"
run_clear "$tmp" 14 "diff adds only a JSDoc block, no row → exit 14"
cm_reason missing-comment-review "JSDoc block"
rm -rf "$tmp"

cm_start; rm -f "$tmp/scripts/lint/ticket-refs.awk"; cm_finish "$_cm_ts"
run_clear "$tmp" 14 "the comment counter cannot run (ticket-refs.awk missing), no row → exit 14"
cm_reason comment-review-unreadable "counter without its classifier"
rm -rf "$tmp"

cm_start; rm -f "$tmp/scripts/lint/check-history-comments.sh"; cm_finish "$_cm_ts"
run_clear "$tmp" 14 "the comment counter is missing, no row → exit 14"
cm_reason comment-review-unreadable "counter missing"
rm -rf "$tmp"

cm_start; cm_commit "$tmp" src/b.sh '# a second reason\necho 2\n' || fail "cm_commit src/b.sh"
cm_finish "$_cm_ts" "$(_cm_row feat/x "$_CM_GONE" ok 1)"
run_clear "$tmp" 14 "the only row sits at an earlier head that does not resolve → exit 14"
cm_reason comment-review-unreadable "unresolvable earlier row"
if grepq "$LAST_CLEAR_OUT" -F 'ledger-append.sh comments --head'; then pass; else fail "the unreadable refusal must name the comments row command: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

cm_start
if ! { git -C "$tmp" checkout -q -b side main && echo s > "$tmp/side.txt" && git -C "$tmp" add side.txt \
    && git -C "$tmp" commit -q -m side -- side.txt && _cm_side=$(git -C "$tmp" rev-parse --verify HEAD) \
    && git -C "$tmp" checkout -q feat/x; }; then fail "side branch fixture"; fi
cm_commit "$tmp" src/b.sh '# a second reason\necho 2\n' || fail "cm_commit src/b.sh"
cm_finish "$_cm_ts" "$(_cm_row feat/x "$_cm_side" ok 1)"
run_clear "$tmp" 14 "the only row sits at a head that is not an ancestor of the tip → exit 14"
cm_reason comment-review-unreadable "non-ancestor earlier row"
rm -rf "$tmp"

cm_start; cm_finish "$_cm_ts" "$(_cm_row feat/x "$_CM_GONE" ok 1)" "$(_cm_row feat/x "$sha" ok 1)"
run_clear "$tmp" 0 "an unresolvable old row plus a row at the clearing head → exit 0"
rm -rf "$tmp"

cm_start; cm_finish "$_cm_ts" "$(_cm_row feat/x "$sha" ok)"
run_clear "$tmp" 14 "an ok row with no count does not count → exit 14"
cm_reason missing-comment-review "ok row without a count"
rm -rf "$tmp"

cm_start; cm_finish "$_cm_ts" "$(_cm_row feat/x "$sha" off '' because)"
run_clear "$tmp" 14 "an off row whose reason is not codex-lane or agent-not-loaded does not count → exit 14"
cm_reason missing-comment-review "off row with another reason"
rm -rf "$tmp"

cm_start; cm_finish 2026-10-01T10:00:00+00:00
run_clear "$tmp" 0 "marker minted before the comments gate, no row → exit 0"
rm -rf "$tmp"

cm_run_anchored() {
    local rc=0 out
    out=$(cd "$1" && env -u CR_ANCHOR_HANDED_OFF HIMMEL_REPO="$2" PATH="$1/bin:$PATH" bash scripts/cr/clear-review-marker.sh 2>&1) || rc=$?
    LAST_CLEAR_OUT="$out"
    if [ "$rc" -eq "$3" ]; then pass; else fail "$4 (expected rc=$3, got $rc)"; echo "    out: $out" >&2; fi
}
cm_anchor_case() {
    make_repo || exit 1; _cm_anchor="$tmp"; stub_check_ci "$_cm_anchor" 0
    cm_start
    printf '#!/usr/bin/env bash\necho 0\n' > "$tmp/scripts/lint/check-history-comments.sh"
    if ! { git -C "$tmp" add -- scripts/lint/check-history-comments.sh && git -C "$tmp" commit -q -m "gate prints 0" -- scripts/lint/check-history-comments.sh \
        && git -C "$tmp" push -q origin feat/x >/dev/null 2>&1 && sha=$(git -C "$tmp" rev-parse --verify HEAD); }; then fail "anchor fixture gate edit"; fi
}
cm_anchor_case; cm_finish "$_cm_ts"
cm_run_anchored "$tmp" "$_cm_anchor" 14 "a branch gate that prints 0 does not hide a code comment from the anchor's gate"
cm_reason missing-comment-review "anchored gate"
rm -rf "$tmp" "$_cm_anchor"

cm_anchor_case; cm_finish "$_cm_ts" "$(_cm_row feat/x "$sha" ok 1)"
cm_run_anchored "$tmp" "$_cm_anchor" 0 "the same anchored run with a row at the clearing head → exit 0"
rm -rf "$tmp" "$_cm_anchor"

cm_anchor_case; rm -f "$_cm_anchor/scripts/lint/ticket-refs.awk"; cm_finish "$_cm_ts"
cm_run_anchored "$tmp" "$_cm_anchor" 14 "an anchor without ticket-refs.awk, no row → exit 14"
cm_reason comment-review-unreadable "anchor without its classifier"
rm -rf "$tmp" "$_cm_anchor"

# The runbook clears by absolute path, so the branch's gate copy runs and its own lint sits beside it.
cm_run_abs() {
    local rc=0 out _e=(HIMMEL_REPO="$2")
    [ "$2" = UNSET ] && _e=(-u HIMMEL_REPO)
    out=$(cd "$1" && env -u CR_ANCHOR_HANDED_OFF "${_e[@]}" PATH="$1/bin:$PATH" bash "$1/scripts/cr/clear-review-marker.sh" 2>&1) || rc=$?
    LAST_CLEAR_OUT="$out"
    if [ "$rc" -eq "$3" ]; then pass; else fail "$4 (expected rc=$3, got $rc)"; echo "    out: $out" >&2; fi
}
cm_anchor_case; cm_finish "$_cm_ts"
cm_run_abs "$tmp" "$_cm_anchor" 14 "absolute-path clear: a branch lint that prints 0 does not hide a code comment from the anchor's counter"
cm_reason missing-comment-review "absolute path, branch lint prints 0"
rm -rf "$tmp" "$_cm_anchor"

cm_anchor_case; cm_finish "$_cm_ts"
cm_run_abs "$tmp" UNSET 14 "absolute-path clear with HIMMEL_REPO unset refuses closed"
cm_reason comment-review-unreadable "HIMMEL_REPO unset"
rm -rf "$tmp" "$_cm_anchor"

cm_anchor_case; cm_finish "$_cm_ts"
cm_run_abs "$tmp" . 14 "absolute-path clear with HIMMEL_REPO=. (cwd's own lint prints 0) refuses closed"
cm_reason comment-review-unreadable "HIMMEL_REPO relative"
rm -rf "$tmp" "$_cm_anchor"
CM_ANCHOR_SELF=

# 4b. Empty ledger → no evidence /pr-check ever ran → refuse.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "empty ledger → exit 14"
rm -rf "$tmp"

# 4c. Ledger records exist but for a DIFFERENT sha → no evidence at this head.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "deadbeef")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "ledger evidence for another sha → exit 14"
rm -rf "$tmp"

# 4d. Codex skill integration: a clean panel writes an avail-ok row through
# ledger-append.sh, then the chokepoint clears the marker.
make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "Codex clean panel appends avail-ok" avail \
    --branch feat/x --head "$sha" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "Codex clean ledger evidence → exit 0"
if marker_exists "$tmp"; then fail "Codex clean path: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 4e. Codex skill integration: a recorded Important finding remains blocking
# even with a responder row, so the chokepoint refuses with exit 15.
make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "Codex blocker appends finding" finding \
    --branch feat/x --head "$sha" --model codex --id codex-1 \
    --severity imp --file scripts/example.sh --line 7 --verdict agreed
append_ledger "$tmp" "Codex blocker appends avail-ok" avail \
    --branch feat/x --head "$sha" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "Codex blocking ledger finding → exit 15"
if marker_exists "$tmp"; then pass; else fail "Codex blocker path: marker must REMAIN"; fi
rm -rf "$tmp"

# 4f. Codex skill integration: unavailable-only evidence is not a response, so
# the chokepoint refuses with exit 14 and retains the marker.
make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "Codex unavailable panel appends row" avail \
    --branch feat/x --head "$sha" --model codex --status unavailable
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "Codex no avail-ok evidence → exit 14"
if marker_exists "$tmp"; then pass; else fail "Codex no-responder path: marker must REMAIN"; fi
rm -rf "$tmp"

# 4f-1/4f-2. Incident fixture: a critic (glm) that TIMED OUT on
# run 1 and SUCCEEDED on run 2 at the SAME head used to have its run-2
# avail-ok silently dropped by ledger-append.sh's flat (head,model) dedup,
# permanently wedging this gate at that SHA. ledger-append.sh now
# monotone-supersedes (unavailable -> ok appends); this exercises the real
# writer via append_ledger, then asserts the chokepoint reads the resulting
# ledger correctly.
make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "glm times out on run 1" avail \
    --branch feat/x --head "$sha" --model glm --status unavailable
append_ledger "$tmp" "glm succeeds on run 2 at the SAME head" avail \
    --branch feat/x --head "$sha" --model glm --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "avail unavailable-then-ok at the same head clears"
if marker_exists "$tmp"; then fail "avail unavailable-then-ok fixture: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# Variant: the supersession identity is (head, model) ONLY, so an
# unavailable -> ok recovery supersedes even when the two readings came back on
# DIFFERENT artifacts (a critic timed out probing the diff, then succeeded
# probing the spec at the same head). The writer appends the ok across the
# artifact change and the chokepoint reads the effective ok -> marker clears.
# Stale unavailable evidence must not survive a recovery that merely changed arms.
make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "glm unavailable probing the diff arm" avail \
    --branch feat/x --head "$sha" --model glm --status unavailable --artifact diff
append_ledger "$tmp" "glm ok probing the spec arm at the SAME head" avail \
    --branch feat/x --head "$sha" --model glm --status ok --artifact spec
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "avail unavailable-then-ok across artifacts clears"
if marker_exists "$tmp"; then fail "avail unavailable-then-ok across artifacts fixture: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# Negative: once a critic has recorded ok, a LATER unavailable attempt for the
# same head must never un-clear the gate — ledger-append.sh refuses to write
# the downgrade, so a branch that already cleared cannot be wedged retroactively
# by a subsequent flaky/rate-limited re-run.
make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "glm succeeds first" avail \
    --branch feat/x --head "$sha" --model glm --status ok
append_ledger "$tmp" "glm later attempt times out (must not downgrade)" avail \
    --branch feat/x --head "$sha" --model glm --status unavailable
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "a later ok->unavailable attempt does not un-clear"
if marker_exists "$tmp"; then fail "later ok->unavailable negative: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 4g-4j. Claude-only floor / availability escape hatch. The gate
# must be adopter-portable: a config with ZERO external critics (no codex / glm /
# CodeRabbit) still clears on the session's own diff review, recorded as
# `avail --model claude --status ok`. The floor opens for lane ABSENCE, never for
# a lane that ATTEMPTED and failed (that records `unavailable`). The
# failed-lane-as-SOLE-evidence → exit 14 shape is already covered by tests 4 / 4f
# (coderabbit / codex `unavailable`-only); the cases here add the claude-floor
# story on top of it.

# 4g. Claude-only floor is sufficient evidence: a single `avail claude ok` row
# (written through the REAL ledger-append path /pr-check step 4.5 uses) with zero
# findings clears the marker — the zero-external-critic adopter path.
make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "Claude floor appends avail-ok" avail \
    --branch feat/x --head "$sha" --model claude --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "Claude-only floor (avail claude ok, no findings) → exit 0"
if marker_exists "$tmp"; then fail "Claude floor clear path: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 4h. A configured external lane that ATTEMPTED and FAILED records `unavailable`,
# but that MISSING signal does not retain the marker when the Claude floor
# covered the HEAD — fail-open because the failed lane is not the SOLE evidence.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(avail_bad "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "Claude floor + failed external lane (unavailable) → exit 0"
if marker_exists "$tmp"; then fail "Claude floor + failed lane: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 4j. The floor itself is fail-closed on a blocker: a Claude self-review that
# RESPONDED (avail ok) AND recorded a blocking finding stays closed (exit 15) —
# a review happening is not the same as a review being clean.
make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "Claude floor blocker appends finding" finding \
    --branch feat/x --head "$sha" --model claude --id claude-1 \
    --severity crit --file scripts/example.sh --line 7 --verdict agreed
append_ledger "$tmp" "Claude floor blocker appends avail-ok" avail \
    --branch feat/x --head "$sha" --model claude --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "Claude floor with a blocking finding → exit 15"
if marker_exists "$tmp"; then pass; else fail "Claude floor blocker: marker must REMAIN"; fi
rm -rf "$tmp"

# 4k-4o. Opt-in cross-model floor (CR_REQUIRE_CROSS_MODEL). When set,
# the Claude self-review floor alone is NOT a sufficient responder — a NON-claude
# critic must have recorded `avail ... ok` at this SHA. Default off keeps the
# adopter behaviour (a claude-only floor clears — covered by 4g).
# The test copy has no scripts/lib/load-dotenv.sh, so the script's .env load is a
# no-op and the process env set here is authoritative.
export CR_REQUIRE_CROSS_MODEL=1

# 4k. Required-on + ONLY the Claude floor responded → cross-model missing →
# exit 14, marker REMAINS. This is the operator's "claude alone is not enough".
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
run_clear "$tmp" 14 "cross-model required + claude-only floor → exit 14"
if marker_exists "$tmp"; then pass; else fail "cross-model required, claude-only: marker must REMAIN"; fi
rm -rf "$tmp"

# 4l. Required-on + Claude floor + an EXTERNAL responder (codex ok) → cross-model
# met → exit 0, marker GONE.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "cross-model required + claude + codex ok → exit 0"
if marker_exists "$tmp"; then fail "cross-model met: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 4l1. the codex adversarial pass is removed, so a retired
# `codex-adv` avail row is NOT cross-model evidence. Claude floor + ONLY a
# codex-adv ok row → exit 14, marker REMAINS; with the panel's codex row beside
# it the gate clears exactly as in 4l.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" \
    "$(printf '{"kind":"avail","head":"%s","model":"codex-adv","status":"ok"}' "${sha:0:8}")"
run_clear "$tmp" 14 "cross-model required + claude + ONLY a retired codex-adv row → exit 14"
if marker_exists "$tmp"; then pass; else fail "codex-adv-only row must not satisfy 3b: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" \
    "$(printf '{"kind":"avail","head":"%s","model":"codex-adv","status":"ok"}' "${sha:0:8}")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "cross-model required + claude + codex-adv + panel codex ok → exit 0 (panel row still satisfies 3b)"
if marker_exists "$tmp"; then fail "panel codex row present: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 4l2. a CURRENT docs-audit marker is allowed to clear under the
# opt-in cross-model floor when the docs-audit lane recorded Claude AND a
# non-Claude responder at the FULL head SHA. This guards the lane-specific
# shape the /pr-check docs-audit runbook must now produce.
make_repo || exit 1
write_marker "$tmp" "$sha" docs-audit
append_ledger "$tmp" "docs-audit appends claude avail-ok at full sha" avail \
    --branch feat/x --head "$sha" --model claude --status ok
append_ledger "$tmp" "docs-audit appends codex avail-ok at full sha" avail \
    --branch feat/x --head "$sha" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "docs-audit + CR_REQUIRE_CROSS_MODEL + claude+codex ok at full sha → exit 0"
if marker_exists "$tmp"; then fail "docs-audit cross-model met: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 4l3. Inverse: the same docs-audit marker remains closed when the
# lane records only Claude, because CR_REQUIRE_CROSS_MODEL requires a non-Claude
# `avail ... ok` responder even on docs-only diffs.
make_repo || exit 1
write_marker "$tmp" "$sha" docs-audit
append_ledger "$tmp" "docs-audit appends claude-only avail-ok at full sha" avail \
    --branch feat/x --head "$sha" --model claude --status ok
run_clear "$tmp" 14 "docs-audit + CR_REQUIRE_CROSS_MODEL + claude-only at full sha → exit 14"
if marker_exists "$tmp"; then pass; else fail "docs-audit claude-only: marker must REMAIN"; fi
rm -rf "$tmp"

# 4m. Required-on + Claude floor + an external lane that ATTEMPTED and FAILED
# (coderabbit unavailable) → still no non-claude OK row → exit 14, marker REMAINS.
# The key case: a failed cross-model lane is NOT papered over by the floor here.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(avail_bad "${sha:0:8}")"
run_clear "$tmp" 14 "cross-model required + claude + failed external → exit 14"
if marker_exists "$tmp"; then pass; else fail "cross-model required, failed external: marker must REMAIN"; fi
rm -rf "$tmp"

# 4n. Required-on + an external responder ALONE (codex ok, no claude row) →
# cross-model met → exit 0, marker GONE (the requirement is >=1 non-claude, not
# "claude PLUS one").
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "cross-model required + external-only responder → exit 0"
if marker_exists "$tmp"; then fail "external-only responder: marker should be GONE"; else pass; fi
rm -rf "$tmp"

unset CR_REQUIRE_CROSS_MODEL

# 4o. Truthy guard: CR_REQUIRE_CROSS_MODEL=0 means OFF (not "any non-empty = on"),
# so a claude-only floor still clears — a `=0` in .env must not silently gate.
export CR_REQUIRE_CROSS_MODEL=0
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "CR_REQUIRE_CROSS_MODEL=0 is OFF → claude-only floor clears"
if marker_exists "$tmp"; then fail "flag=0 (off): marker should be GONE"; else pass; fi
rm -rf "$tmp"
unset CR_REQUIRE_CROSS_MODEL

# 4o1-4o4. Gate 3c: a recorded implementer family (cr-impl-family/<branch>)
# needs >=1 ok responder of ANOTHER family. No record = no change (4o above).
write_impl_family() { mkdir -p "$1/.git/cr-impl-family/feat"; printf '%s\n' "$2" > "$1/.git/cr-impl-family/feat/x"; }

# 4o1. Implementer claude + ONLY claude responders → exit 14, marker REMAINS.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_impl_family "$tmp" claude
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(avail_ok_floor "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "impl family claude + claude/claude-floor only → exit 14"
if marker_exists "$tmp"; then pass; else fail "same-family only: marker must REMAIN"; fi
rm -rf "$tmp"

# 4o2. Implementer codex + ONLY codex responders → exit 14.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_impl_family "$tmp" codex
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "impl family codex + codex only → exit 14"
if marker_exists "$tmp"; then pass; else fail "codex-on-codex: marker must REMAIN"; fi
rm -rf "$tmp"

# 4o2b. Implementer claude + claude + a retired codex-adv row → not another family → exit 14.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_impl_family "$tmp" claude
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(printf '{"kind":"avail","head":"%s","model":"codex-adv","status":"ok"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "impl family claude + retired codex-adv row → exit 14"
if marker_exists "$tmp"; then pass; else fail "codex-adv must not count as another family: marker must REMAIN"; fi
rm -rf "$tmp"

# 4o3. Implementer codex + a claude responder → another family reviewed → exit 0.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_impl_family "$tmp" codex
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "impl family codex + claude ok → exit 0"
if marker_exists "$tmp"; then fail "cross-family met: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 4o4. An empty record file fails CLOSED (unreadable identity is not 'unset').
make_repo || exit 1
write_marker "$tmp" "$sha"; write_impl_family "$tmp" ""
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "empty impl-family record → exit 14 (fail closed)"
rm -rf "$tmp"

# 4o4b. A dangling symlink record fails CLOSED too (it is not 'unset').
make_repo || exit 1
write_marker "$tmp" "$sha"
mkdir -p "$tmp/.git/cr-impl-family/feat" && ln -s "$tmp/nowhere" "$tmp/.git/cr-impl-family/feat/x"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "dangling impl-family record → exit 14 (fail closed)"
rm -rf "$tmp"

# 4o5. set-impl-family.sh writes the record the gate reads (round trip).
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
if (cd "$tmp" && git checkout -q feat/x 2>/dev/null && bash scripts/cr/set-impl-family.sh Claude >/dev/null 2>&1) \
    && [ "$(cat "$tmp/.git/cr-impl-family/feat/x" 2>/dev/null)" = "claude" ]; then pass; else fail "set-impl-family.sh must write the lowercased record"; fi
run_clear "$tmp" 14 "record written by set-impl-family.sh gates a claude-only review"
if (cd "$tmp" && bash scripts/cr/set-impl-family.sh 'bad family' >/dev/null 2>&1); then fail "set-impl-family.sh must refuse a bad family"; else pass; fi
rm -rf "$tmp"

# 4p. Production .env bridge (glm-1 CR suggestion). Cases 4k-4o set the flag via
# the PROCESS env; the flag's REAL entry point is clear-review-marker.sh sourcing
# scripts/lib/load-dotenv.sh and reading CR_REQUIRE_CROSS_MODEL from the primary
# checkout's .env. Exercise THAT path: copy the real load-dotenv.sh into the temp
# script tree, write the temp repo's .env, and leave the process env UNSET (4o
# unset it) so the .env is the sole source. A .env-only flag + claude-only floor
# must gate (exit 14) — which can only happen if the bridge actually read .env.
# HOME points at an empty temp dir, so there is no ~/.himmel/config.json and the
# legacy .env fallback is the path under test (with its deprecation notice).
_real_home="$HOME"
make_repo || exit 1
mkdir -p "$tmp/scripts/lib" "$tmp/home"
cp "$SCRIPT_DIR/../lib/load-dotenv.sh" "$tmp/scripts/lib/load-dotenv.sh"
printf 'CR_REQUIRE_CROSS_MODEL=1\n' > "$tmp/.env"
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
export HOME="$tmp/home"
run_clear "$tmp" 14 ".env bridge (no process-env): flag read from .env + claude-only floor → exit 14"
export HOME="$_real_home"
if marker_exists "$tmp"; then pass; else fail ".env bridge: marker must REMAIN"; fi
case "$LAST_CLEAR_OUT" in *DEPRECATED*) pass ;; *) fail ".env bridge: legacy read must print the deprecation notice" ;; esac
rm -rf "$tmp"

# 4p2. The policy file wins: CR_REQUIRE_CROSS_MODEL=1 in ~/.himmel/config.json
# .policy, no .env, process env unset → gate ON → exit 14.
make_repo || exit 1
mkdir -p "$tmp/scripts/lib" "$tmp/home/.himmel"
cp "$SCRIPT_DIR/../lib/load-dotenv.sh" "$tmp/scripts/lib/load-dotenv.sh"
printf '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1"}}\n' > "$tmp/home/.himmel/config.json"
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
export HOME="$tmp/home"
run_clear "$tmp" 14 "policy file flag + claude-only floor → exit 14"
export HOME="$_real_home"
if marker_exists "$tmp"; then pass; else fail "policy file flag: marker must REMAIN"; fi
rm -rf "$tmp"

# 4r. Malformed/legacy avail row with NO model field must not satisfy the
# cross-model requirement (codex-1/glm-2 CR round). `o.model && o.model !==
# "claude"` requires a NAMED external critic; a bare `!== "claude"` would JS-match
# a missing model (undefined !== "claude" is true) and let a model-less `avail ok`
# clear the gate without any external review. Flag on + claude floor + a model-less
# ok row → still 0 non-claude → exit 14 (fail closed).
export CR_REQUIRE_CROSS_MODEL=1
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(printf '{"kind":"avail","head":"%s","status":"ok"}' "${sha:0:8}")"
run_clear "$tmp" 14 "model-less avail ok does not satisfy cross-model → exit 14"
if marker_exists "$tmp"; then pass; else fail "model-less avail: marker must REMAIN"; fi
rm -rf "$tmp"
unset CR_REQUIRE_CROSS_MODEL

# 4s. Normalisation guard (coderabbit-1/2): a whitespace-padded, mis-cased
# " Claude " model is the floor, not cross-model evidence — the model check
# trims AND lowercases before comparing. Flag on + claude floor + an avail-ok row
# with model " Claude " → still 0 non-claude → exit 14.
export CR_REQUIRE_CROSS_MODEL=1
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(printf '{"kind":"avail","head":"%s","model":" Claude ","status":"ok"}' "${sha:0:8}")"
run_clear "$tmp" 14 "whitespace/mis-cased Claude is not cross-model → exit 14"
if marker_exists "$tmp"; then pass; else fail "whitespace/mis-cased Claude: marker must REMAIN"; fi
rm -rf "$tmp"
unset CR_REQUIRE_CROSS_MODEL

# 4t. The process env does NOT override gate policy. CR_REQUIRE_CROSS_MODEL=1 in
# ~/.himmel/config.json .policy and a process CR_REQUIRE_CROSS_MODEL=0: load_policy
# ignores the env, the gate stays ON and the claude-only floor refuses (exit 14).
# (Before the policy split the env won here and the marker cleared.)
make_repo || exit 1
mkdir -p "$tmp/scripts/lib" "$tmp/home/.himmel"
cp "$SCRIPT_DIR/../lib/load-dotenv.sh" "$tmp/scripts/lib/load-dotenv.sh"
printf '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1"}}\n' > "$tmp/home/.himmel/config.json"
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
export CR_REQUIRE_CROSS_MODEL=0
export HOME="$tmp/home"
run_clear "$tmp" 14 "process-env 0 does not override policy-file 1 → exit 14"
export HOME="$_real_home"
if marker_exists "$tmp"; then pass; else fail "env-ignoring policy: marker must REMAIN"; fi
case "$LAST_CLEAR_OUT" in *"ignoring process-env CR_REQUIRE_CROSS_MODEL"*) pass ;; *) fail "env-ignoring policy: notice missing" ;; esac
unset CR_REQUIRE_CROSS_MODEL
rm -rf "$tmp"

# 4u. Whitespace-padded flag value (coderabbit App): ' true ' from .env/env must
# still enable the gate — the truthy check trims before matching, so a padded
# value cannot silently disable an intended opt-in. Padded flag + claude-only
# floor → gate ON → exit 14.
export CR_REQUIRE_CROSS_MODEL=' true '
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
run_clear "$tmp" 14 "padded ' true ' flag still enables the gate → exit 14"
if marker_exists "$tmp"; then pass; else fail "padded truthy flag: marker must REMAIN"; fi
rm -rf "$tmp"
unset CR_REQUIRE_CROSS_MODEL

# 4v. Fail-closed on .env LOAD failure (coderabbit App thread 1 / glm-1). If
# load_dotenv returns non-zero (a genuine .env read failure — permission/race),
# clear-cr-marker must REFUSE (exit 14), never fall through to
# require_cross_model=0 and clear WITHOUT the configured cross-model evidence.
# Portably simulate the read failure with a stub load-dotenv.sh that returns 1
# (chmod-based unreadable-file tests are unreliable on Git Bash/Windows). An
# external responder is present so that, absent the fail-closed, the marker WOULD
# clear — proving the refuse comes from the load failure, not a missing responder.
make_repo || exit 1
mkdir -p "$tmp/scripts/lib"
printf '#!/usr/bin/env bash\nload_dotenv() { return 1; }\nload_policy() { return 1; }\n' > "$tmp/scripts/lib/load-dotenv.sh"
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
run_clear "$tmp" 14 "load_dotenv failure → fail-closed refuse → exit 14"
if marker_exists "$tmp"; then pass; else fail "load failure: marker must REMAIN"; fi
rm -rf "$tmp"

# 4w. A lib without load_policy (a load-dotenv.sh from before the split) must
# refuse rather than fall back to reading the flags from the process env.
make_repo || exit 1
mkdir -p "$tmp/scripts/lib"
printf '#!/usr/bin/env bash\nload_dotenv() { return 0; }\n_load_dotenv_primary_for() { printf .; }\n' > "$tmp/scripts/lib/load-dotenv.sh"
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
run_clear "$tmp" 14 "lib without load_policy → fail-closed refuse → exit 14"
if marker_exists "$tmp"; then pass; else fail "no load_policy: marker must REMAIN"; fi
rm -rf "$tmp"

# 5. Blocking findings at this head → refuse.
for _sev in crit imp; do
    for _v in agreed conflict unaddressed; do
        make_repo || exit 1
        write_marker "$tmp" "$sha"
        write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" "$_sev" "$_v")"
        stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
        run_clear "$tmp" 15 "$_sev finding verdict=$_v → exit 15"
        if marker_exists "$tmp"; then pass; else fail "$_sev/$_v: marker must REMAIN"; fi
        rm -rf "$tmp"
    done
done

# 6. A DISPROVED crit is not blocking (the runbook's adjudication rule).
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" crit disproved)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "disproved crit is not blocking → exit 0"
rm -rf "$tmp"

# 6a-1. an `amend` supersede record is APPLIED before gate 4
# judges. Incident 1: a blocking imp recorded honestly wedged the branch, and
# re-appending at a lower severity silently no-op'd, so the only escapes were a
# hand-edit of the JSONL or an operator. The amend must actually take effect
# here, or the verb is theatre.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp agreed)" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"out of diff"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "amend severity imp->sug unblocks gate 4 → exit 0"
rm -rf "$tmp"

# 6a-1s. Past the ledger's first signed amend, a hand-written amend lowering
# imp->sug is dropped, so gate 4 still blocks; the same amend written through
# ledger-append.sh, which signs it, unblocks as above.
make_repo || exit 1
mkdir -p "$tmp/home/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$tmp/home/.config/himmel/go-hmac.key"
_real_home="$HOME"
export HOME="$tmp/home"
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" \
  "$(printf '{"kind":"finding","branch":"feat/x","head":"%s","model":"codex","finding_id":"codex-1","severity":"imp","file":"a.sh","line":1,"verdict":"unaddressed"}' "${sha:0:8}")"
append_ledger "$tmp" "6a-1s signed cutover amend" amend --head "${sha:0:8}" --id codex-1 --set "reason=cutover row" --reason "first signed amend"
printf '{"kind":"amend","branch":"feat/x","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"hand-written"}\n' "${sha:0:8}" >> "$tmp/.git/cr-critic-scores.jsonl"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "unsigned amend imp->sug after the cutover still blocks gate 4 → exit 15"
if marker_exists "$tmp"; then pass; else fail "6a-1s: marker must REMAIN"; fi
append_ledger "$tmp" "6a-1s signed lowering" amend --head "${sha:0:8}" --id codex-1 --set severity=sug --reason "out of diff"
run_clear "$tmp" 0 "signed amend imp->sug unblocks gate 4 → exit 0"
export HOME="$_real_home"
rm -rf "$tmp"

# 6a-1a. the message announcing a merged amend must not claim it
# was APPLIED at this head. $applied_amends is the list the READ pass merges
# IN MEMORY while evaluating a run; it is never a write to the ledger. The old
# wording ("applied amend(s) at <sha>" / audit tag AMENDS with applied=) read
# exactly like ledger corruption when this was filed: checked against the live
# ledger, ZERO amend rows carried a target_head equal to the clearing head of a
# run that printed ~200 of them — the 271 amend rows span 120 distinct
# target_head values, each keeping the head its finding was actually raised
# against. Assert the new phrasing fires AND the old phrasing is absent, so a
# future edit cannot silently restore the false claim.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp agreed)" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"out of diff"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "amend-merge message case → exit 0"
if grepq "$LAST_CLEAR_OUT" -F "merged amend(s) while evaluating ${sha:0:8}:"; then pass; else
    fail "merge message must say MERGED WHILE EVALUATING this head: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F "applied amend"; then
    fail "merge message must NOT claim the amend was APPLIED: $LAST_CLEAR_OUT"
else
    pass
fi
if grepq "$LAST_CLEAR_OUT" -F "AMENDS-MERGED branch=feat/x sha=$sha"; then pass; else
    fail "audit line must carry AMENDS-MERGED with branch= and sha= intact: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F "merged=codex-1"; then pass; else
    fail "audit line must carry a merged= key naming the amend: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F "applied="; then
    fail "audit line must NOT carry the old applied= key: $LAST_CLEAR_OUT"
else
    pass
fi
rm -rf "$tmp"

# 6a-1b. the amend key gains branch. Two branches can
# legitimately sit at the same head, and finding ids are minted
# in per-producer stream order (not globally unique), so an amend recorded
# while some OTHER branch was being judged must never leak into this run
# (branch feat/x, from make_repo). Without branch scoping, this amend would
# silently unblock gate 4 here even though it was never this branch's call.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" \
  "$(printf '{"kind":"finding","branch":"feat/x","head":"%s","model":"codex","finding_id":"codex-xbr","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "${sha:0:8}")" \
  "$(printf '{"kind":"amend","branch":"other-branch","target_head":"%s","finding_id":"codex-xbr","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"other branch own call"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "an amend recorded for a different branch does not unblock THIS branch → exit 15"
rm -rf "$tmp"

# 6a-1c. Positive control for 6a-1b: the SAME branch's own amend still
# applies. The finding row itself carries branch=feat/x - AE round-2 keys the
# scoped lookup on the FINDING ROW's own branch, not the branch this gate run
# happens to be judging, so the finding must actually carry the branch the
# amend targets. The amend's set carries a terminal verdict (deferred, not a
# severity-only tweak): review-round.sh's own branch-wide still-open gate
# (4c, a separate consumer) treats an agreed verdict still
# standing at the judged head as needing a real disposition regardless of
# severity - unrelated to this ticket's branch-keying fix, so the fixture
# gives it one to isolate what THIS control is actually proving.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" \
  "$(printf '{"kind":"finding","branch":"feat/x","head":"%s","model":"codex","finding_id":"codex-xbr2","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "${sha:0:8}")" \
  "$(printf '{"kind":"amend","branch":"feat/x","target_head":"%s","finding_id":"codex-xbr2","artifact":"diff","perspective":"off","set":{"severity":"sug","verdict":"deferred","deferred_to":"HIMMEL-TEST"},"reason":"this branch own call"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "an amend recorded for THIS branch still unblocks it → exit 0"
rm -rf "$tmp"

# 6a-1d. Back-compat control: a legacy amend with no branch field still
# applies to any branch.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" \
  "$(printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-xbr3","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "${sha:0:8}")" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-xbr3","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"legacy amend, no branch field"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "a legacy branchless amend still applies to any branch (back-compat) → exit 0"
rm -rf "$tmp"

# 6a-1e. the AMENDS audit line must name only the amend whose
# target row is at the head being judged, not every amend the ledger has ever
# recorded for a matching (head,id,artifact,perspective). Ledger holds one
# amend at a FOREIGN head (never at this tip, so its finding never passes
# atHead) alongside one amend that actually unblocks this run.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" \
  "$(printf '{"kind":"finding","head":"deadbeef","model":"codex","finding_id":"codex-foreign","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}')" \
  "$(printf '{"kind":"amend","target_head":"deadbeef","finding_id":"codex-foreign","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"unrelated finding at an unrelated head"}')" \
  "$(printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-judged","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "${sha:0:8}")" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-judged","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"the one this run actually acts on"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "audit-scoped amend run clears → exit 0"
if grepq "$LAST_CLEAR_OUT" -F "merged=codex-judged"; then pass; else
    fail "AMENDS audit line must name the head-scoped amend: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F "codex-foreign"; then
    fail "AMENDS audit line must NOT name an amend whose finding is not at the judged head: $LAST_CLEAR_OUT"
else
    pass
fi
rm -rf "$tmp"

# 6a-1f. amendSetFor must key on the FINDING
# ROW's own branch, not the branch this clear-review-marker.sh run is judging
# (e.BRANCH, here feat/x via write_marker). A finding and its amend both
# recorded for a DIFFERENT branch (feat/y) than the one being judged must
# still see the amend apply: the main gate-4b loop evaluates every finding at
# the judged HEAD regardless of its own branch (two branches can share a
# head), so keying the lookup on e.BRANCH instead of the row's
# own o.branch would silently miss this amend.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" \
  "$(printf '{"kind":"finding","branch":"feat/y","head":"%s","model":"codex","finding_id":"codex-r1","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "${sha:0:8}")" \
  "$(printf '{"kind":"amend","branch":"feat/y","target_head":"%s","finding_id":"codex-r1","artifact":"diff","perspective":"off","set":{"severity":"sug","verdict":"deferred","deferred_to":"HIMMEL-TEST"},"reason":"feat/y own adjudication, this run judges feat/x"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "amend keyed on the finding row's own branch (feat/y) applies even though this run judges feat/x (an amend's identity includes its branch)"
rm -rf "$tmp"

# 6a-2. Incident 2: the finding was keyed to the head that FIXES it instead of
# the head it was raised against. An amend that re-keys `head` must move the
# finding OFF this head entirely. The AMENDS
# audit line must still name this amend, because its ORIGINAL target_head
# (the judged sha) matches even though the re-keyed head (deadbeef) moved the
# finding off it — checking only the re-keyed/effective head would silently
# drop this amend from the audit trail the moment it does its job.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp agreed)" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"head":"deadbeef"},"reason":"raised against deadbeef, mis-keyed"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "amend re-keying head moves the finding off this SHA → exit 0"
if grepq "$LAST_CLEAR_OUT" -F "merged=codex-1"; then pass; else
    fail "AMENDS audit line must name a move-off-head amend by its ORIGINAL target_head: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

# 6a-3. An amend must not be a universal unblock: one that leaves the finding
# blocking still blocks.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp agreed)" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"file":"b.sh"},"reason":"wrong file"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "an amend that does not clear the finding still blocks → exit 15"
rm -rf "$tmp"

# 6a-4. An amend record is metadata, not review evidence — it must never count
# toward the gate-3 responder floor.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"x"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "an amend alone is not a responder → exit 14"
rm -rf "$tmp"

# 6c. a TRACKED deferral clears gate 4. Before this the only
# mechanical exits for an honest out-of-diff crit|imp were a downgrade to sug or
# a false `disproved`, so the gate pushed an honest session toward mis-recording.
deferred_finding() { printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-1","severity":"imp","file":"a.sh","line":1,"verdict":"deferred","deferred_to":"%s","reason":"%s"}' "$1" "$2" "$3"; }
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(deferred_finding "${sha:0:8}" "${_TK}1293" "pre-existing, already public")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "tracked deferral (ticket + reason) is not blocking → exit 0"
rm -rf "$tmp"

# 6d. …but a deferral is only honest if it is TRACKED. A bare `deferred`, or one
# missing either half of the evidence, must STILL block — otherwise the verdict
# is just a cheaper lie than `disproved`.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp deferred)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "bare deferred with no ticket still blocks → exit 15"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(deferred_finding "${sha:0:8}" "${_TK}1293" "")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "deferral with a ticket but no reason still blocks → exit 15"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(deferred_finding "${sha:0:8}" "not-a-ticket" "why")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "deferral with a malformed ticket key still blocks → exit 15"
rm -rf "$tmp"

# 6e. glm-3 — deferring an ALREADY-RECORDED finding through amend must actually
# clear gate 4. The gate reads the FINDING-level reason, so an amend that sets
# only verdict+ticket leaves it blocking; this is the end-to-end shape the
# gate's own error message prints, so if it does not work the hint is a trap.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp agreed)" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"verdict":"deferred","deferred_to":"%s","reason":"pre-existing, already public"},"reason":"deferred after review"}' "${sha:0:8}" "${_TK}1293")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "amend to a TRACKED deferral clears gate 4 → exit 0"
rm -rf "$tmp"

# …and the half-done version must NOT clear: verdict+ticket with no
# finding-level reason is exactly the dead end glm-3 found.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp agreed)" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"verdict":"deferred","deferred_to":"%s"},"reason":"deferred after review"}' "${sha:0:8}" "${_TK}1293")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "amend deferral without a finding-level reason still blocks → exit 15"
rm -rf "$tmp"

# 6f. codex-1 — the ticket-key check must be an anchored regex, not a glob.
# `HI-1x` passes a `[A-Z][A-Z0-9]*-[0-9]*` glob and must still block here.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(deferred_finding "${sha:0:8}" "HI-1x" "why")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "ticket key with a trailing non-digit still blocks → exit 15"
rm -rf "$tmp"

# 6g. the blocking-findings deferral hint may use the
# tip's short form, and the printed command must WORK when run. New writes
# normalize to full SHA keys; legacy rows may still be short. This captures the
# PRINTED hint and RUNS it end-to-end (substituting only its placeholders), not a
# hand-written equivalent.
make_repo || exit 1
# Pass a short head the way old /pr-check did; ledger-append normalizes the row,
# and the hint's short --head normalizes back to the same full key.
_short=$(git -C "$tmp" rev-parse --short "$sha")
write_marker "$tmp" "$sha"
append_ledger "$tmp" "blocker at short head" finding \
    --branch feat/x --head "$_short" --model codex --id codex-1 \
    --severity imp --file scripts/example.sh --line 7 --verdict agreed
append_ledger "$tmp" "responder at short head" avail \
    --branch feat/x --head "$_short" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
_rc=0
out=$(cd "$tmp" && PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" 2>&1) || _rc=$?
if [ "$_rc" -eq 15 ]; then pass; else fail "blocking finding → exit 15 (got $_rc): $out"; fi
# Capture the printed amend hint and the --head it carries.
hint=$(printf '%s\n' "$out" | grep 'ledger-append.sh amend' | sed 's/^[[:space:]]*//')
if [ -n "$hint" ]; then pass; else fail "no amend hint printed"; fi
hint_head=$(printf '%s' "$hint" | sed -n 's/.*--head \([^ ]*\).*/\1/p')
# The crux: the hint's abbreviated head is accepted by ledger-append and
# resolves to the full key used for current rows.
if [ "$hint_head" = "$_short" ]; then pass; else fail "hint --head is an unambiguous short form (got '$hint_head', expected '$_short')"; fi
if [ -n "$hint_head" ] && [ "$hint_head" != "$sha" ]; then pass; else fail "hint --head should stay abbreviated for readability"; fi
# Run the PRINTED hint end-to-end: substitute its placeholders and execute it
# verbatim. The relative `scripts/cr/ledger-append.sh` resolves from $tmp, where
# make_repo copied the script tree — so this exercises the real amend path with
# the hint's own --head value. HIMMEL_REPO names the fixture as the anchor
# The relative entry then runs the fixture's own copy instead of
# refusing (unset, as in CI) or handing off to the operator's checkout (set).
cmd="$hint"
cmd=${cmd//<finding-id>/codex-1}
cmd=${cmd//<TICKET>/HIMMEL-1327}
cmd=${cmd//<escape|hardening|polish>/hardening}
cmd=${cmd//\[--set fu_why=<unseen-failure|no-check|vacuous-check|no-recovery|silent-rot> when hardening\]/--set fu_why=no-check}
cmd=${cmd//<why it is out of scope here>/pre-existing}
cmd="$cmd --set class=new:hint-fixture"
_amend_rc=0
_amend_out=$(cd "$tmp" && HIMMEL_REPO="$tmp" bash -c "$cmd" 2>&1) || _amend_rc=$?
if [ "$_amend_rc" -eq 0 ]; then pass; else fail "printed amend hint runs end-to-end (rc=$_amend_rc): $_amend_out"; fi
# And it must actually have amended the target: re-running the gate now clears
# (the finding is a tracked deferral, no longer blocking) — exit 0, marker GONE.
# A hint whose --head never matched would have left the finding blocking (exit 15).
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
_clear_rc=0
(cd "$tmp" && PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" >/dev/null 2>&1) || _clear_rc=$?
if [ "$_clear_rc" -eq 0 ]; then pass; else fail "after running the printed hint, the finding is deferred and the gate clears (got $_clear_rc)"; fi
if marker_exists "$tmp"; then fail "after the printed amend, the marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 6b. A Suggestion never blocks.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" sug agreed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "sug finding does not block → exit 0"
rm -rf "$tmp"

# 7. POST-PR: a PR exists and check-ci is green → clear (operator).
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" 42; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "post-PR + check-ci green → exit 0"
if marker_exists "$tmp"; then fail "post-PR green: marker should be GONE"; else pass; fi
_green_audit=$(cat "$tmp/.git/clear-cr-marker.log")
if grepq "$_green_audit" 'carry=freshness-panel'; then
    fail "ordinary green clear must not gain a freshness carry annotation"
else
    pass
fi
rm -rf "$tmp"

# 7a. POST-PR: a successful freshness-panel carry is displayed live and its
# provenance is copied into the durable CLEARED audit line.
make_repo
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" 42
stub_check_ci "$tmp" 0 "check-ci: FRESHNESS panel carry stale_anchor=shaOLD head=$sha PR #42; threads resolved; carried responders=1 models=codex (HIMMEL-1718)."
run_clear "$tmp" 0 "post-PR + freshness panel carry → exit 0"
if marker_exists "$tmp"; then fail "freshness carry: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" 'FRESHNESS panel carry stale_anchor=shaOLD'; then pass; else
    fail "freshness carry stdout remains visible through tee"
fi
_carry_audit=$(cat "$tmp/.git/clear-cr-marker.log")
if grepq "$_carry_audit" 'CLEARED.*carry=freshness-panel stale_anchor=shaOLD responders=1 models=codex'; then
    pass
else
    fail "freshness carry provenance is recorded on the CLEARED audit line"
fi
rm -rf "$tmp"

# 7b. POST-PR: check-ci NOT green → refuse even though the ledger is clean.
# 3 = unresolved threads / changes requested, 1 = red CI, 2 = cannot evaluate.
for _rc in 1 2 3; do
    make_repo || exit 1
    write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" 42; stub_check_ci "$tmp" "$_rc"
    run_clear "$tmp" 16 "post-PR + check-ci rc=$_rc → exit 16"
    if marker_exists "$tmp"; then pass; else fail "post-PR rc=$_rc: marker must REMAIN"; fi
    rm -rf "$tmp"
done

# 7c. POST-PR but check-ci.sh is missing → cannot certify CI → refuse.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" 42
run_clear "$tmp" 16 "post-PR + check-ci.sh absent → exit 16"
rm -rf "$tmp"

# 7d. gh FAILS for a non-"no PR" reason → PR state UNKNOWN → refuse (codex-1).
# Without this the gate FAILS OPEN: a transient gh outage looks like "no PR",
# skipping the post-PR CI check entirely and clearing the marker unverified.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh_broken "$tmp"; stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "gh auth/network failure → exit 16 (not treated as no-PR)"
if marker_exists "$tmp"; then pass; else fail "gh failure: marker must REMAIN"; fi
rm -rf "$tmp"

# 7e. gh absent entirely → cannot determine PR state → refuse (codex-1).
# run_clear prepends $tmp/bin to the REAL PATH, so deleting the stub would still
# find the system gh. Build a minimal PATH holding only git+node's own dirs. If
# gh happens to live alongside them, SKIP loudly rather than pass vacuously — a
# test that cannot fail is worse than no test.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0
# Include every tool the script legitimately uses BEFORE the gh check (awk to
# parse the marker, date/rm for the audit) — omitting them makes the script fail
# earlier for an unrelated reason (exit 12) and the assertion would be testing
# the harness, not the gate.
_min_path="$(dirname "$(command -v git)"):$(dirname "$(command -v node)")"
for _t in awk date rm sed grep; do
    _min_path="$_min_path:$(dirname "$(command -v "$_t")")"
done
if PATH="$_min_path" command -v gh >/dev/null 2>&1; then
    echo "SKIP gh shares a dir with git/node — cannot simulate an absent gh here"
else
    # Resolve bash ABSOLUTELY — under the minimal PATH the interpreter itself
    # would not be found (rc 127), which is not the refusal we are asserting.
    _bash=$(command -v bash)
    _rc=0
    (cd "$tmp" && PATH="$_min_path" "$_bash" "$tmp/scripts/cr/clear-review-marker.sh" 2>&1) >/dev/null || _rc=$?
    if [ "$_rc" -eq 11 ]; then pass; else fail "gh not on PATH → exit 11 (got $_rc)"; fi
    if marker_exists "$tmp"; then pass; else fail "gh absent: marker must REMAIN"; fi

    # 7f. ...but with NO marker, gh is never needed: the documented no-op must
    # still exit 0 without gh. Requiring gh up-front broke this.
    rm -f "$tmp/.git/cr-pending/feat/x"
    _rc2=0
    (cd "$tmp" && PATH="$_min_path" "$_bash" "$tmp/scripts/cr/clear-review-marker.sh" 2>&1) >/dev/null || _rc2=$?
    if [ "$_rc2" -eq 0 ]; then pass; else fail "no marker + no gh → exit 0 no-op (got $_rc2)"; fi
fi
rm -rf "$tmp"

# 7g. A malformed ledger record => UNKNOWN verdict => refuse (coderabbit).
# The dangerous shape: a readable `avail ok` beside a CORRUPTED finding line.
# Skipping the bad line would clear the marker having never evaluated it.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" '{"kind":"finding","head":"trunc'
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "malformed ledger record → exit 14"
if marker_exists "$tmp"; then pass; else fail "malformed ledger: marker must REMAIN"; fi
rm -rf "$tmp"

# 7h. A numeric branch name must NOT be resolved as a PR number (coderabbit).
# `gh pr view 42` would return PR #42 — a different PR whose CI would then
# certify this branch. The --head query is unambiguous; assert we pass --head.
make_repo || exit 1
(cd "$tmp" && git branch -m feat/x 42 && git push -q origin refs/heads/42:refs/heads/42) >/dev/null 2>&1
_numsha=$(git -C "$tmp" rev-parse --verify refs/heads/42)
mkdir -p "$tmp/.git/cr-pending"
_numbase=$(git -C "$tmp" rev-parse --verify refs/heads/main)
printf '2026-07-16T10:00:00+02:00 | %s | full | origin | refs/heads/42 | .git/test-origin.git | %s\n' "$_numsha" "$_numbase" > "$tmp/.git/cr-pending/42"
write_ledger "$tmp" "$(avail_ok "${_numsha:0:8}")"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
# Fail closed unless invoked with an explicit --head query (never positional).
for a in "$@"; do [ "$a" = "--head" ] && { echo ""; exit 0; }; done
echo "positional PR lookup used — a numeric branch would hit the wrong PR" >&2
exit 1
STUB
chmod +x "$tmp/bin/gh"
stub_check_ci "$tmp" 0
_rc=0
out=$(cd "$tmp" && PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" 42 2>&1) || _rc=$?
if [ "$_rc" -eq 0 ]; then pass; else fail "numeric branch uses --head lookup (rc=$_rc: $out)"; fi
if [ -f "$tmp/.git/cr-pending/42" ]; then fail "numeric branch: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 7h2. A SUCCESSFUL gh call returning unexpected text must NOT be filtered down
# to "no PR". Stripping non-numeric lines would silently
# take the pre-PR path and skip check-ci — a fail-open on garbage output.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "Warning: something unexpected"
exit 0
STUB
chmod +x "$tmp/bin/gh"
stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "gh returns unexpected text (rc 0) → exit 16, not no-PR"
if marker_exists "$tmp"; then pass; else fail "garbage PR lookup: marker must REMAIN"; fi
rm -rf "$tmp"

# 7i2. POST-PR: the PR head is NOT the certified SHA → refuse (finding (a),
# public #468). check-ci.sh evaluates the PR HEAD, so a GREEN PR sitting at a
# different commit would otherwise satisfy gate 5 for code the review never
# covered. check-ci is stubbed green precisely to prove the head binding — not
# CI — is what refuses.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" 42 "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"; stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "PR head != certified SHA (CI green) → exit 16"
if marker_exists "$tmp"; then pass; else fail "PR head mismatch: marker must REMAIN"; fi
rm -rf "$tmp"

# 7i. Two open PRs for one head → ambiguous → refuse rather than guess.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
cat > "$tmp/bin/gh" <<STUB
#!/usr/bin/env bash
printf '41 %s\n42 %s\n' "$sha" "$sha"
exit 0
STUB
chmod +x "$tmp/bin/gh"
stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "two open PRs for the head → exit 16 (ambiguous)"
if marker_exists "$tmp"; then pass; else fail "ambiguous PRs: marker must REMAIN"; fi
rm -rf "$tmp"

# 7j. TOCTOU: the marker is rewritten WHILE the gates run (a concurrent push).
# The final re-validation must refuse — deleting the new marker would open
# `gh pr create` for a SHA no critic reviewed. The stub gh rewrites the marker
# mid-run, standing in for check-cr-before-push.sh landing a push.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
cat > "$tmp/bin/gh" <<STUB
#!/usr/bin/env bash
# Simulate a push landing during the gate: marker now certifies a NEWER sha.
printf '2026-07-16T10:05:00+02:00 | %s | full | origin | refs/heads/feat/x\n' "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef" > "$tmp/.git/cr-pending/feat/x"
echo ""
exit 0
STUB
chmod +x "$tmp/bin/gh"
stub_check_ci "$tmp" 0
run_clear "$tmp" 13 "marker rewritten mid-gate (concurrent push) → exit 13"
if marker_exists "$tmp"; then pass; else fail "raced marker: the NEW marker must REMAIN"; fi
rm -rf "$tmp"

# 8. --dry-run runs every gate but never clears.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "--dry-run passing gates → exit 0" --dry-run
if marker_exists "$tmp"; then pass; else fail "--dry-run must NOT clear the marker"; fi
rm -rf "$tmp"

# 9. Usage errors.
make_repo || exit 1
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 10 "unknown option → exit 10" --bogus
run_clear "$tmp" 10 "two branches → exit 10" feat/x feat/y
rm -rf "$tmp"

# 10. An explicit branch arg other than the checked-out branch is refused
# Clearing writes shared per-branch state, so only cwd's branch
# may be cleared. A matching explicit arg still clears.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
(cd "$tmp" && git checkout -q main) >/dev/null 2>&1
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 12 "explicit branch arg from another branch → exit 12" feat/x
if grepq "$LAST_CLEAR_OUT" "not the branch checked out"; then pass; else fail "foreign-branch refusal names the reason (got: $LAST_CLEAR_OUT)"; fi
if marker_exists "$tmp"; then pass; else fail "foreign branch: marker must STAY"; fi
(cd "$tmp" && git checkout -q --detach feat/x) >/dev/null 2>&1
run_clear "$tmp" 12 "explicit branch arg on a detached HEAD → exit 12" feat/x
if marker_exists "$tmp"; then pass; else fail "detached HEAD: marker must STAY"; fi
(cd "$tmp" && git checkout -q feat/x) >/dev/null 2>&1
run_clear "$tmp" 0 "explicit arg naming the checked-out branch → exit 0" feat/x
if marker_exists "$tmp"; then fail "explicit branch: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 11. --help exits 0 and documents every exit code (use
# an anchored range, so a header edit cannot truncate the reference).
help_out=$(bash "$CLEAR" --help 2>&1)
help_rc=$?
if [ "$help_rc" -eq 0 ]; then pass; else fail "--help exits 0 (got $help_rc)"; fi
for _code in 0 10 11 12 13 14 15 16; do
    if grepq "$help_out" -E "^ *${_code} +[a-z]"; then
        pass
    else
        fail "--help documents exit code ${_code}"
    fi
done
if grepq "$help_out" 'set -uo pipefail'; then
    fail "--help leaks the 'set -uo pipefail' code line"
else
    pass
fi

# Hermeticity canary. clear-review-marker.sh does not consult the
# armed-session bypass env (ARMAUTOMERGE/CR_MERGE_GATE_OK), so a block fixture
# STILL blocks (exit 14, no responders at the current tip) with both exported
# into the suite's env — pinning that insensitivity so a future change wiring
# either var into the clear chokepoint fails HERE (clears an unreviewed marker)
# rather than failing open. The startup unset above is the matching defense-in-depth.
export ARMAUTOMERGE=1 CR_MERGE_GATE_OK=1
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later work" && git push -q origin feat/x) >/dev/null 2>&1
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "armed bypass env does not clear stale marker without tip evidence"
if marker_exists "$tmp"; then pass; else fail "armed-env stale marker: marker must REMAIN"; fi
rm -rf "$tmp"
unset ARMAUTOMERGE CR_MERGE_GATE_OK

# A ledger row can be stamped with a branch+head whose diff does
# not contain the file the finding is about, and the resulting refusal must be
# distinguishable from a legitimate one. make_repo's feat/x touches ONLY
# f.txt, so a finding on scripts/handover/merge-on-green.sh (the real 2026-08-10
# shape: a docs-only branch wedged by an Important about that file) is provably
# out of this head's diff. The gate must STILL refuse — the note is diagnostic,
# never a bypass — but must now say WHY the evidence does not belong here.
make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "out-of-diff blocker appends finding" finding \
    --branch feat/x --head "$sha" --model codex --id codex-1 \
    --severity imp --file scripts/handover/merge-on-green.sh --line 478
append_ledger "$tmp" "out-of-diff blocker appends avail-ok" avail \
    --branch feat/x --head "$sha" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "out-of-diff blocking finding still refuses → exit 15"
if grepq "$LAST_CLEAR_OUT" -F 'PROVENANCE:'; then pass; else
    fail "out-of-diff blocker: refusal must carry the PROVENANCE note: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'codex-1[scripts/handover/merge-on-green.sh]'; then pass; else
    fail "out-of-diff blocker: PROVENANCE note must name the finding and its file: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "out-of-diff blocker: marker must REMAIN"; fi
rm -rf "$tmp"

# The other half, and the one that keeps the note honest: a blocking finding
# about a file the branch DOES touch is a legitimate refusal and must NOT be
# smeared as misattributed. A note that fired on every refusal would teach the
# reader to defer real findings.
make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "in-diff blocker appends finding" finding \
    --branch feat/x --head "$sha" --model codex --id codex-1 \
    --severity imp --file f.txt --line 1
append_ledger "$tmp" "in-diff blocker appends avail-ok" avail \
    --branch feat/x --head "$sha" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "in-diff blocking finding still refuses → exit 15"
if grepq "$LAST_CLEAR_OUT" -F 'PROVENANCE'; then
    fail "in-diff blocker: must NOT be flagged as out-of-diff: $LAST_CLEAR_OUT"
else pass; fi
rm -rf "$tmp"

# Contract: a blocking finding on a file the branch
# DOES touch is never flagged out-of-diff, whatever its name looks like. The
# fixture uses an awkward (non-ASCII) name because that is where a naive
# comparison breaks; a backslash/tab name exercises the same path but cannot be
# created on Windows, so it would skip on the primary dev platform.
make_repo || exit 1
_weird=$(printf 'caf\303\251.sh')
(cd "$tmp" && printf 'x\n' > "$_weird" && git add -A && git commit -qm weird \
    && git push -q origin feat/x) >/dev/null 2>&1
sha=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$sha"
append_ledger "$tmp" "quoted-path blocker appends finding" finding \
    --branch feat/x --head "$sha" --model codex --id codex-1 \
    --severity imp --file "$_weird" --line 1
append_ledger "$tmp" "quoted-path blocker appends avail-ok" avail \
    --branch feat/x --head "$sha" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "quoted-path blocking finding still refuses → exit 15"
if grepq "$LAST_CLEAR_OUT" -F 'PROVENANCE'; then
    fail "quoted-path blocker: an IN-diff path git must quote was falsely flagged out-of-diff: $LAST_CLEAR_OUT"
else pass; fi
rm -rf "$tmp"

# ── the marker lock + the LANE half of the re-validation ───────
# The marker has exactly two writers — this script and check-cr-before-push.sh
# — and the gates between the first read and the unlink take minutes. These
# cases pin the mutual exclusion and the lane comparison. Every one asserts the
# specific REFUSAL REASON, never a bare non-zero rc: fail-closed
# bugs and fail-closed features produce identical exit codes.

# marker_lock_dir <tmp> — the branch's lock dir under the CR-marker namespace,
# or empty when the branch is unlocked. The directory NAME is the lock lib's
# business (it slugs the branch), so it is discovered by glob rather than
# re-derived here.
marker_lock_dir() {
    local d
    for d in "$1/.git/himmel-cr-marker"/*.lock; do
        if [ -d "$d" ]; then printf '%s' "$d"; return 0; fi
    done
    return 0
}

# stub_gh_repush <tmp> <lane> <sha> — a `gh` stub that REWRITES the marker
# before answering, i.e. a push landing while the gates run. gate 5 calls gh
# after the marker was read and before the final re-validation, so this is the
# real mid-gate window rather than a simulation of one.
stub_gh_repush() {
    local tmp="$1" lane="$2" newsha="$3" base
    base=$(git -C "$tmp" rev-parse --verify refs/heads/main 2>/dev/null || echo deadbeef)
    cat > "$tmp/bin/gh" <<STUB
#!/usr/bin/env bash
printf '2026-07-16T10:30:00+02:00 | %s | %s | origin | refs/heads/feat/x | %s | %s\n' \
    "$newsha" "$lane" ".git/test-origin.git" "$base" > "$tmp/.git/cr-pending/feat/x"
for a in "\$@"; do [ "\$a" = "--head" ] && exit 0; done
echo "positional PR lookup used" >&2
exit 1
STUB
    chmod +x "$tmp/bin/gh"
}

# L1. The lane is reminted full -> docs-audit mid-gate. The stale-marker
# fallback reads the lane BEFORE the gates, so without this comparison the
# docs-audit refusal it owes is never applied to the marker actually deleted.
make_repo || exit 1
write_marker "$tmp" "$sha" full
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0
stub_gh_repush "$tmp" docs-audit "$sha"
run_clear "$tmp" 13 "lane reminted docs-audit mid-gate → exit 13"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=raced-lane-changed'; then pass; else
    fail "mid-gate lane change must refuse with reason=raced-lane-changed: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F "'full' -> 'docs-audit'"; then pass; else
    fail "mid-gate lane refusal must NAME both lanes: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "lane-raced marker must REMAIN"; fi
rm -rf "$tmp"

# L2. The other half: a mid-gate SHA remint is refused NAMING the sha it
# refused on, not merely with a non-zero rc.
make_repo || exit 1
_prev=$(git -C "$tmp" rev-parse --verify "refs/heads/feat/x^")
write_marker "$tmp" "$sha" full
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0
stub_gh_repush "$tmp" full "$_prev"
run_clear "$tmp" 13 "marker SHA rewritten mid-gate → exit 13"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=raced-during-gate'; then pass; else
    fail "mid-gate SHA remint must refuse with reason=raced-during-gate: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F "${_prev:0:8}"; then pass; else
    fail "mid-gate SHA refusal must NAME the SHA that replaced the certified one: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "sha-raced marker must REMAIN"; fi
rm -rf "$tmp"

# L3. A concurrent writer HOLDS the lock: the clear waits its bound, then
# refuses loudly (it must never delete a marker another writer is replacing).
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$tmp/scripts/lib/shared-branch-lock.sh" \
    acquire "$tmp" feat/x pre-push-writer >/dev/null 2>&1 || fail "L3: the fixture did not acquire the marker lock"
export REVIEW_MARKER_LOCK_WAIT_SECONDS=1
run_clear "$tmp" 13 "held marker lock → waits its bound, then exit 13"
unset REVIEW_MARKER_LOCK_WAIT_SECONDS
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=marker-lock-busy'; then pass; else
    fail "a held marker lock must refuse with reason=marker-lock-busy: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'pre-push-writer'; then pass; else
    fail "the busy refusal must NAME the holder (owner.json), not just time out: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F '(waited 1s,'; then pass; else
    fail "REVIEW_MARKER_LOCK_WAIT_SECONDS=1 must set the wait: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "lock-busy: marker must REMAIN"; fi
rm -rf "$tmp"

# L3b. The retired CR_MARKER_LOCK_WAIT_SECONDS is ignored even with legacy # old-term-ok
# names on (the default): the wait stays the 10 s default.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$tmp/scripts/lib/shared-branch-lock.sh" \
    acquire "$tmp" feat/x pre-push-writer >/dev/null 2>&1 || fail "L3b: the fixture did not acquire the marker lock"
export CR_MARKER_LOCK_WAIT_SECONDS=1 HIMMEL_LEGACY_NAMES=1 # old-term-ok
run_clear "$tmp" 13 "L3b held marker lock, old wait name → exit 13"
unset CR_MARKER_LOCK_WAIT_SECONDS HIMMEL_LEGACY_NAMES # old-term-ok
if grepq "$LAST_CLEAR_OUT" -F '(waited 10s,'; then pass; else
    fail "L3b: CR_MARKER_LOCK_WAIT_SECONDS must be ignored (want the 10s default): $LAST_CLEAR_OUT"; fi # old-term-ok
rm -rf "$tmp"

# L4. A STALE lock (its holder died) must not wedge the branch forever: the
# TTL reclaims it, the clear proceeds, and the lock is released on the way out.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$tmp/scripts/lib/shared-branch-lock.sh" \
    acquire "$tmp" feat/x dead-writer >/dev/null 2>&1 || fail "L4: the fixture did not acquire the marker lock"
printf '{"pid":1,"lane":"dead-writer","branch":"feat/x","acquired_at":"2026-01-01T00:00:00Z","acquired_epoch":%s}\n' \
    "$(( $(date +%s) - 4000 ))" > "$(marker_lock_dir "$tmp")/owner.json"
run_clear "$tmp" 0 "stale marker lock is reclaimed → exit 0"
if grepq "$LAST_CLEAR_OUT" -F 'RECLAIMING a stale lock'; then pass; else
    fail "reclaiming a stale lock must leave a loud trail: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then fail "stale-lock reclaim: marker should be CLEARED"; else pass; fi
if [ -d "$(marker_lock_dir "$tmp")" ]; then
    fail "the marker lock must be released after a successful clear"
else pass; fi
rm -rf "$tmp"

# L5. No lock lib => no mutual exclusion. Refuse rather than fall back to the
# racy re-read: this is the gate whose failure opens `gh pr create`.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
rm -f "$tmp/scripts/lib/shared-branch-lock.sh"
run_clear "$tmp" 11 "missing branch-lock lib → exit 11"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=no-marker-lock-lib'; then pass; else
    fail "a missing lock lib must refuse with reason=no-marker-lock-lib: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "no-lock-lib: marker must REMAIN"; fi
rm -rf "$tmp"

# stub_git_steal_lock <tmp> — a `git` shim that hands the marker lock to
# another writer on the SECOND ls-remote, i.e. exactly inside the locked
# critical section (gate 2 makes the first call, the final re-validation the
# second). Everything else passes straight through to the real git. This is the
# TTL's own cost: a critical section that outruns the TTL can be reclaimed
# under the run that holds it.
stub_git_steal_lock() {
    local tmp="$1" real
    real=$(command -v git)
    cat > "$tmp/bin/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "ls-remote" ]; then
    n=0
    [ -f "$tmp/.lsremote-n" ] && n=\$(cat "$tmp/.lsremote-n")
    n=\$((n + 1))
    echo "\$n" > "$tmp/.lsremote-n"
    if [ "\$n" -ge 2 ]; then
        for d in "$tmp/.git/himmel-cr-marker"/*.lock; do
            [ -d "\$d" ] || continue
            printf '{"pid":424242,"lane":"other-writer","branch":"feat/x","acquired_at":"2026-01-01T00:00:00Z","acquired_epoch":1}\n' > "\$d/owner.json"
        done
    fi
fi
exec "$real" "\$@"
STUB
    chmod +x "$tmp/bin/git"
}

# L6. The lock is reclaimed WHILE this run holds it: exclusion is gone, so the
# unlink must not happen — and the new holder's lock must not be released by
# the run that lost it.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_git_steal_lock "$tmp"
run_clear "$tmp" 13 "marker lock reclaimed mid-section → exit 13"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=marker-lock-lost'; then pass; else
    fail "losing the lock mid-section must refuse with reason=marker-lock-lost: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "lock-lost: marker must REMAIN"; fi
if [ -d "$(marker_lock_dir "$tmp")" ]; then pass; else
    fail "the run that LOST the lock must not release the new holder's lock"; fi
rm -rf "$tmp"

# stub_git_repush_marker <tmp> <sha> — like stub_git_steal_lock, but it
# rewrites the MARKER on the second ls-remote: a re-push landing after every
# field re-validation has already passed, in the last gap before the unlink.
# Same SHA and lane, so every field comparison still matches and only the
# certificate's own bytes differ — which is precisely what the claim-then-
# delete check exists to catch.
stub_git_repush_marker() {
    local tmp="$1" newsha="$2" real base
    real=$(command -v git)
    base=$(git -C "$tmp" rev-parse --verify refs/heads/main 2>/dev/null || echo deadbeef)
    cat > "$tmp/bin/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "ls-remote" ]; then
    n=0
    [ -f "$tmp/.lsremote-n" ] && n=\$(cat "$tmp/.lsremote-n")
    n=\$((n + 1))
    echo "\$n" > "$tmp/.lsremote-n"
    if [ "\$n" -ge 2 ]; then
        printf '2026-07-16T11:45:00+02:00 | %s | full | origin | refs/heads/feat/x | %s | %s\n' \
            "$newsha" ".git/test-origin.git" "$base" > "$tmp/.git/cr-pending/feat/x"
    fi
fi
exec "$real" "\$@"
STUB
    chmod +x "$tmp/bin/git"
}

# L7. The marker is rewritten in the LAST gap — after the final re-validation,
# before the unlink. No lock closes that gap (a holder starved past the TTL
# loses the lock between the two), so the unlink claims the file by rename and
# deletes only the bytes it validated. The re-pushed marker must survive.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_git_repush_marker "$tmp" "$sha"
run_clear "$tmp" 13 "marker rewritten after the final check → exit 13"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=marker-content-changed'; then pass; else
    fail "a marker rewritten in the last gap must refuse with reason=marker-content-changed: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else
    fail "the re-pushed marker must SURVIVE — deleting it is the bug this ticket exists to close"; fi
if grepq "$(cat "$tmp/.git/cr-pending/feat/x")" -F '11:45:00'; then pass; else
    fail "the surviving marker must be the RE-PUSHED one, not the stale certificate restored over it"; fi
rm -rf "$tmp"

# stub_lock_lib_empty_owner <tmp> — the REAL lock lib, plus one mutation: every
# successful acquire leaves a ZERO-BYTE owner.json. That is a state acquire
# itself produces (it creates the file by redirect and, by design, keeps rc 0
# when the printf fails — a full disk), and it cannot be provoked from outside,
# because the write lives INSIDE acquire. `cat` then yields nothing, so the
# holder record every ownership check compares against is EMPTY.
stub_lock_lib_empty_owner() {
    local tmp="$1"
    cp "$LOCK_LIB" "$tmp/scripts/lib/shared-branch-lock-real.sh"
    cat > "$tmp/scripts/lib/shared-branch-lock.sh" <<STUB
#!/usr/bin/env bash
rc=0
bash "$tmp/scripts/lib/shared-branch-lock-real.sh" "\$@" || rc=\$?
if [ "\$rc" -eq 0 ] && { [ "\$1" = "acquire" ] || [ "\$1" = "acquire-wait" ]; }; then
    for d in "$tmp/.git/himmel-cr-marker"/*.lock; do
        [ -d "\$d" ] && : > "\$d/owner.json"
    done
fi
exit \$rc
STUB
}

# L8. The acquire succeeded but its holder record is EMPTY. The
# pre-unlink re-check compares that record against itself, so "" == "" would
# PASS for any holder — including a replacement one — and the release would
# then have no record to be conditional on, i.e. an unconditional rm of a
# possibly LIVE lock. Refuse instead: nothing unlinked, lock left alone.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_lock_lib_empty_owner "$tmp"
run_clear "$tmp" 13 "empty holder record after acquire → exit 13"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=marker-lock-owner-unreadable'; then pass; else
    fail "an unreadable holder record must refuse with reason=marker-lock-owner-unreadable: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else
    fail "empty holder record: the marker must REMAIN (nothing may be unlinked without proven exclusion)"; fi
if [ -d "$(marker_lock_dir "$tmp")" ]; then pass; else
    fail "empty holder record: the lock must be LEFT ALONE — with no record it cannot be told from a replacement holder's"; fi
# The lock is left behind, so the refusal owes a recovery command that actually
# works: the namespace must be a PREFIX of the release, not a parenthetical
# after it (a copy-paste of that would release the DEFAULT namespace's lock).
if grepq "$LAST_CLEAR_OUT" -F 'SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash scripts/lib/shared-branch-lock.sh release'; then pass; else
    fail "the refusal must name a copy-pasteable namespaced release: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# ── Foreign-repo fence ──────────────────────────────────
# clear-review-marker.sh has NO env seams by design (file header) — it resolves
# marker/lock/log paths via `git rev-parse --git-common-dir` off cwd alone, so
# it already operates on whichever repo the caller's cwd sits in; no --repo
# flag was added. Prove it two ways with this suite's OWN make_repo fixture
# (a genuinely foreign temp repo, not the himmel checkout): a clean clear at
# its own tip, and a refusal at a stale head — and confirm NEITHER run leaves
# a mark on himmel's own git-common-dir artifacts (cr-pending/,
# clear-cr-marker.log). NOT covered here (codex CR round): the
# himmel-cr-marker/ lock namespace — a lock is acquired-then-released WITHIN
# one clear-review-marker.sh invocation, so a post-run absence check would pass
# whether or not the run ever touched himmel's namespace mid-flight; proving
# that needs an in-flight probe (like the OTHER lock tests in this file use),
# out of scope for a no-touch fence.
HIMMEL_GITDIR="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)"

# The no-touch assertion must be CONCURRENCY-SAFE. himmel's own cr-pending/,
# clear-cr-marker.log and himmel-cr-marker/ are LIVE shared state: any other
# session in this checkout (a parallel /pr-check, another worktree's push) can
# legitimately add a marker or append a log line while this suite runs. A
# whole-directory hash comparison would then fail for a reason that has
# nothing to do with the code under test — a spurious red on the merge gate,
# which is worse than no fence at all.
#
# So assert the PRECISE property instead: the foreign-repo runs below must
# leave nothing ABOUT THE FIXTURE in himmel's git dir. Unrelated concurrent
# entries are ignored; a leaked fixture marker or a log line naming the
# fixture path is caught exactly.
list_pending() {
    if [ -d "$HIMMEL_GITDIR/cr-pending" ]; then
        ( cd "$HIMMEL_GITDIR/cr-pending" && find . -type f | sort )
    fi
}
BEFORE_PENDING_LIST="$(list_pending)"
BEFORE_LOG_LINES=0
[ -f "$HIMMEL_GITDIR/clear-cr-marker.log" ] && \
    BEFORE_LOG_LINES=$(wc -l < "$HIMMEL_GITDIR/clear-cr-marker.log")

# B1: clean clear at the fixture's own real tip (mirrors case 2 above).
make_repo || exit 1
FIXTURE_PATHS="$tmp"
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "foreign-repo clean clear at own tip → exit 0"
if marker_exists "$tmp"; then fail "foreign-repo clean clear: marker should be GONE"; else pass; fi
# Positive half of the no-touch pair: the audit trail landed in the FIXTURE.
FIXTURE_LOG_SEEN=""
[ -f "$tmp/.git/clear-cr-marker.log" ] && FIXTURE_LOG_SEEN=1
rm -rf "$tmp"

# B2: refuse at a STALE head — the marker certifies an earlier sha, the branch
# has since moved, and nothing at the new tip supersedes it (mirrors case 3b
# above, the minimal reproduction of "refuse").
make_repo || exit 1
FIXTURE_PATHS="$FIXTURE_PATHS
$tmp"
write_marker "$tmp" "$sha"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later unreviewed work" && git push -q origin feat/x) >/dev/null 2>&1
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "foreign-repo refuse at stale head → exit 14"
if marker_exists "$tmp"; then pass; else fail "foreign-repo stale head: marker must REMAIN"; fi
rm -rf "$tmp"

# (a) No cr-pending entry that this run ADDED may name the fixture branch.
# Entries added by a concurrent session are ignored on purpose — see the
# concurrency note above.
added_pending=$(printf '%s\n' "$(list_pending)" | grep -Fxv -f <(printf '%s\n' "$BEFORE_PENDING_LIST") 2>/dev/null || true)
leaked=$(printf '%s\n' "$added_pending" | grep -E '(^|/)feat/x$' || true)
if [ -z "$leaked" ]; then pass; else
    fail "the foreign-repo run leaked a marker into himmel's own cr-pending/: $leaked"; fi

# (b) No clear-cr-marker.log line APPENDED by this run may name a fixture path
# — the log is himmel's, and a foreign clear must never be recorded in it.
if [ -f "$HIMMEL_GITDIR/clear-cr-marker.log" ]; then
    appended=$(tail -n "+$((BEFORE_LOG_LINES + 1))" "$HIMMEL_GITDIR/clear-cr-marker.log" 2>/dev/null || true)
else
    appended=""
fi
log_leak=""
while IFS= read -r fx; do
    [ -n "$fx" ] || continue
    case "$appended" in *"$fx"*) log_leak="$fx" ;; esac
done <<EOF
$FIXTURE_PATHS
EOF
if [ -z "$log_leak" ]; then pass; else
    fail "the foreign-repo run appended a line naming the fixture ($log_leak) to himmel's own clear-cr-marker.log"; fi

# (c) The fixture's OWN log must exist — positive evidence the audit trail
# landed in the reviewed repo. Concurrency-immune, and it is the half that
# actually proves cwd selected the repo.
if [ -n "$FIXTURE_LOG_SEEN" ]; then pass; else
    fail "the foreign-repo clear wrote no clear-cr-marker.log inside the fixture"; fi

# 8. Unadjudicated findings at the current head (gate 4b). Gate 4
# never blocks on `sug`, so a suggestion could be left with verdict:"" forever
# and the marker would still clear — this closes that gap.

# 8a. A sug finding with NO verdict at the tip must refuse (exit 14), name the
# finding id in the refusal, and leave the marker in place.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" sug "")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "sug finding with no verdict at tip -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-findings'; then pass; else
    fail "unadjudicated sug must refuse with reason=unadjudicated-findings: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'codex-1'; then pass; else
    fail "the refusal must name the unadjudicated finding id: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "unadjudicated sug: marker must REMAIN"; fi
rm -rf "$tmp"

# 8b. The SAME finding, now with --verdict disproved recorded -> clears as
# before (gate 4b is satisfied once a decision exists, whatever it is).
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" sug disproved)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "sug finding with verdict=disproved clears -> exit 0"
if marker_exists "$tmp"; then fail "adjudicated sug: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 8c. A sug finding recorded with NO verdict, whose verdict is then supplied by
# a later `amend` row -> clears. Proves amends are applied BEFORE the null
# check, same as gate 4.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" sug "")" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"verdict":"agreed"},"reason":"adjudicated after CR"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "amend supplies the missing verdict -> exit 0"
if marker_exists "$tmp"; then fail "amend-adjudicated sug: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 8d. An unadjudicated finding recorded at a SUPERSEDED head (not the current
# tip) DOES block, branch-wide: review-round.sh
# promote walks every round's ledger rows on the branch, not just the tip, and
# tags an empty verdict at ANY head as still-open. A tip-only rule
# does not apply here -- promote's stance wins, so a decision must exist for
# every round before the branch can clear, not just the current one.
make_repo || exit 1
(cd "$tmp" && echo x >> f.txt && git commit -qam "later reviewed work" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$_tip"
write_ledger "$tmp" "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"sug","file":"a.sh","line":1,"verdict":""}' "${sha:0:8}")" "$(avail_ok "${_tip:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "unadjudicated finding on a superseded head blocks branch-wide -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round'; then pass; else
    fail "superseded-head unadjudicated must refuse with reason=unadjudicated-earlier-round: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'codex-1'; then pass; else
    fail "the refusal must name the still-open finding id: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "superseded-head unadjudicated: marker must REMAIN"; fi
rm -rf "$tmp"

# 8e. Unadjudicated findings recorded at an EARLIER round head, with the
# CURRENT round's own finding fully adjudicated, must still block: gate 4b is
# tip-only and would pass here, but review-round.sh promote's branch-wide
# still-open check catches the earlier round's open business.
make_repo || exit 1
_r1="${sha:0:8}"
(cd "$tmp" && echo x >> f.txt && site_files && git commit -qam "round 2" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$_tip"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1-imp","severity":"imp","file":"a.sh","line":1,"verdict":""}' "$_r1")" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1-sug","severity":"sug","file":"a.sh","line":2,"verdict":""}' "$_r1")" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1-crit","severity":"crit","verdict":""}' "$_r1")" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1-escape","severity":"sug","fu_class":"escape","verdict":""}' "$_r1")" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r2-fixed","severity":"sug","file":"a.sh","line":3,"verdict":"fixed"}' "${_tip:0:8}")" \
    "$(avail_ok "${_tip:0:8}")"
# r2-fixed carries its variant-sweep record, so gate 4d passes and
# this case still reaches the gate 4c it exists to test.
write_sweeps "$tmp" "SWEEP [r2-fixed@${_tip:0:8}] class=typo :: single-site search=git grep -n teh -- a.sh b.sh c.sh"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "earlier-round unadjudicated findings block even though tip is fully adjudicated -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round'; then pass; else
    fail "earlier-round unadjudicated must refuse with reason=unadjudicated-earlier-round: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'r1-imp'; then pass; else
    fail "the refusal must name round-1 finding r1-imp: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'r1-sug'; then pass; else
    fail "the refusal must name round-1 finding r1-sug: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F "scripts/cr/review-round.sh defer --head $_tip --branch feat/x"; then pass; else
    fail "11392 earlier-round suggestion refusal must give the tip defer command"; fi
if [ "$(grep -cF 'scripts/cr/review-round.sh defer --head' <<< "$LAST_CLEAR_OUT")" -eq 1 ]; then pass; else
    fail "11392 Important, Critical and escape rows must get no defer command"; fi
if grepq "$LAST_CLEAR_OUT" -F 'ledger-append.sh amend --head' && ! grepq "$LAST_CLEAR_OUT" -F '<agreed-or-disproved>'; then pass; else
    fail "11392 excluded rows must get guidance to record the actual verdict"; fi
if marker_exists "$tmp"; then pass; else fail "earlier-round unadjudicated: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
_r1="$sha"
(cd "$tmp" && echo x >> f.txt && git commit -qam "round 2" && git push -q origin feat/x) >/dev/null 2>&1 || exit 1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$_tip"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"sug"}' "$_r1")" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"codex-2","severity":"sug"}' "$_r1")" \
    "$(avail_ok "${_tip:0:8}")"
mkdir -p "$tmp/.git/cr-review-rounds/feat"
printf '2\n' > "$tmp/.git/cr-review-rounds/feat/x.round"
cp "$SCRIPT_DIR/../lib/"{go-gate,load-dotenv,project-mode}.sh "$tmp/scripts/lib/" || exit 1
cp "$SCRIPT_DIR/"{known-findings.json,write-verdicts.sh} "$tmp/scripts/cr/" || exit 1
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
    'pr list') case "$*" in *'number,headRefOid'*) printf '6158 %s\n' "$(git rev-parse HEAD)";; *) echo 6158;; esac ;;
    'repo view') echo 'example/replay main' ;;
    'api repos/example/replay/contents/scripts/ci/ci-trust-paths.txt?ref=main') echo '^scripts/' ;;
    'api repos/example/replay/pulls/6158') printf '%s|1\n' "$(git rev-parse HEAD)" ;;
    'api repos/example/replay/pulls/6158/files') printf 'f.txt\t\n' ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$tmp/bin/gh"
stub_check_ci "$tmp" 0
_defer_rc=0
_defer_out=$(cd "$tmp" && PATH="$tmp/bin:$PATH" GH="$tmp/bin/gh" TRACKER=local CR_DEFER_TO='' \
    bash "$tmp/scripts/cr/review-round.sh" defer --branch feat/x --head "$_tip" 2>&1) || _defer_rc=$?
if [ "$_defer_rc" -eq 0 ] && ! marker_exists "$tmp"; then pass; else
    fail "11392 PR 6158 replay must defer at the tip and clear the marker (rc=$_defer_rc): $_defer_out"; fi
write_marker "$tmp" "$_tip"
run_clear "$tmp" 0 "11392 PR 6158 replay clears again without a manual amend"
rm -rf "$tmp"

# 8f. --dry-run must NEVER mutate the shared ledger via the branch-wide gate
# 4c check, even when an earlier round head carries an `agreed` finding that
# `review-round.sh promote` would otherwise flip to `verdict=fixed` as a side
# effect of computing still-open (a real
# `promote` call amends the ledger; --dry-run's contract is report-only).
# Reproduces the exact shape: an `agreed`-disposed row at
# an earlier round, tip fully adjudicated -- a non-dry-run run would call
# promote and it would write; --dry-run must skip that call entirely.
make_repo || exit 1
_r1="${sha:0:8}"
(cd "$tmp" && echo x >> f.txt && site_files && git commit -qam "round 2" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$_tip"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1-agreed","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "$_r1")" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r2-fixed","severity":"sug","file":"a.sh","line":3,"verdict":"fixed"}' "${_tip:0:8}")" \
    "$(avail_ok "${_tip:0:8}")"
# Both rows are agreed-and-fixed on this branch, so gate 4d needs
# their variant-sweep records before this dry run can report a pass.
write_sweeps "$tmp" "SWEEP [r1-agreed@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4" \
    "SWEEP [r2-fixed@${_tip:0:8}] class=typo :: single-site search=git grep -n typo -- a.sh b.sh c.sh"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
_ledger_before="$(cat "$tmp/.git/cr-critic-scores.jsonl")"
run_clear "$tmp" 0 "--dry-run with a promotable earlier-round row -> exit 0, gate 4c skipped" --dry-run
if marker_exists "$tmp"; then pass; else fail "8f dry-run: marker must REMAIN"; fi
_ledger_after="$(cat "$tmp/.git/cr-critic-scores.jsonl")"
if [ "$_ledger_before" = "$_ledger_after" ]; then pass; else
    fail "8f dry-run must NEVER write to the shared ledger -- content changed: before=[$_ledger_before] after=[$_ledger_after]"; fi
if grepq "$LAST_CLEAR_OUT" -F 'skipping the branch-wide still-open check'; then pass; else
    fail "8f dry-run must say it skipped the mutating branch-wide check: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 8g-8l. Gate 4d: a finding on this branch whose effective verdict
# is agreed or fixed needs a variant-sweep record (write-verdicts.sh sweep) in
# <git-common-dir>/cr-class-sweeps/<branch>, keyed <id>@<head>. Shared fixture:
# the first round at $sha raised r1 (agreed, fixed by the second round), the
# second round at the tip recorded r2 as fixed within the round.
sweep_fixture() {
    make_repo || exit 1
    _r1="${sha:0:8}"
    (cd "$tmp" && echo x >> f.txt && site_files && git commit -qam "round 2" && git push -q origin feat/x) >/dev/null 2>&1
    _tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    write_marker "$tmp" "$_tip"
    write_ledger "$tmp" \
        "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1","severity":"imp","file":"a.sh","line":1,"verdict":"agreed","fingerprint":"fp-r1"}' "$_r1")" \
        "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r2","severity":"sug","file":"a.sh","line":3,"verdict":"fixed"}' "${_tip:0:8}")" \
        "$(avail_ok "${_tip:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
}

# 8g. No sweep record -> refused exit 14, naming both rows; marker stays.
sweep_fixture
run_clear "$tmp" 14 "8g agreed-and-fixed findings with no variant-sweep record -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep'; then pass; else
    fail "8g must refuse with reason=missing-variant-sweep: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F "r1@$_r1" && grepq "$LAST_CLEAR_OUT" -F "r2@${_tip:0:8}"; then pass; else
    fail "8g must name every finding missing a sweep as <id>@<head>: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "8g: marker must REMAIN"; fi
# 7372: the refusal explains the reason tag after an id and the allowed single-site search options.
if grepq "$LAST_CLEAR_OUT" -F 'names why that record failed' && grepq "$LAST_CLEAR_OUT" -F 'sites= form'; then pass; else
    fail "8g must teach the reason tag and the sites= fallback: $LAST_CLEAR_OUT"; fi
# 8h. --dry-run refuses the same way (gate 4d is read-only).
run_clear "$tmp" 14 "8h --dry-run also refuses a missing variant-sweep record" --dry-run
rm -rf "$tmp"

# 8i. Both records present (multi-site and single-site shapes) -> clears.
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@${sha:0:12}] class=unquoted path :: sites=a.sh:1, b.sh:4, c.sh:9" \
    "SWEEP [r2@$_tip] class=typo :: single-site search=git grep -n teh -- a.sh b.sh c.sh"
run_clear "$tmp" 0 "8i every agreed-and-fixed finding has a variant-sweep record -> exit 0"
if marker_exists "$tmp"; then fail "8i: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 8j. A record naming the right id at the WRONG head does not count.
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@${_tip:0:8}] class=unquoted path :: sites=a.sh:1, b.sh:4" \
    "SWEEP [r2@$_tip] class=typo :: single-site search=git grep -n teh -- a.sh b.sh c.sh"
run_clear "$tmp" 14 "8j variant-sweep record at a sha that is not the finding head -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F "r1@$_r1" && ! grepq "$LAST_CLEAR_OUT" -F "r2@${_tip:0:8}"; then pass; else
    fail "8j must name r1 only: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 8k. A malformed record (one site, no search) does not count either.
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1" \
    "SWEEP [r2@$_tip] class=typo :: single-site search=git grep -n teh -- a.sh b.sh c.sh"
run_clear "$tmp" 14 "8k a one-site sweep with no backing search is not a record -> exit 14"
rm -rf "$tmp"

# 8l. An agreed finding later DEFERRED to a ticket needs no sweep; a legacy row
# with no branch stamp is exempt. Only r2 carries a record.
sweep_fixture
append_ledger "$tmp" "8l defer r1" amend --head "$_r1" --id r1 --set verdict=deferred \
    --set deferred_to=HIMMEL-9 --set fu_class=hardening --set fu_why=no-check --set class=new:sweep-fixture --set reason="out of scope" --reason "deferred after review"
printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"legacy","severity":"imp","file":"a.sh","line":5,"verdict":"agreed"}\n' "$_r1" >> "$tmp/.git/cr-critic-scores.jsonl"
write_sweeps "$tmp" "SWEEP [r2@$_tip] class=typo :: single-site search=git grep -n teh -- a.sh b.sh c.sh"
run_clear "$tmp" 0 "8l deferred-after-agreed and legacy unstamped rows need no sweep -> exit 0"
rm -rf "$tmp"

# 8m-8t. a record is bound to evidence the gate re-checks at the
# tip. Each case keeps r2's valid record so only r1's record decides.
_r2_ok="SWEEP [r2@\$_tip] class=typo :: single-site search=git grep -n teh -- a.sh b.sh c.sh"
# 8m. A forged multi-site record naming a site that does not exist -> refused.
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1, nope.sh:2" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8m a sweep naming a site absent at the tip is not a record -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F "r1@$_r1" && grepq "$LAST_CLEAR_OUT" -F 'nope.sh'; then pass; else
    fail "8m must name r1 and the missing site: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
# 8n. A multi-site record that omits the finding's own file -> refused.
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=b.sh:4, c.sh:9" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8n a sweep whose sites omit the finding's own file is not a record -> exit 14"
rm -rf "$tmp"
# 8n-dup. A multi-site record that repeats one path is one site, not two -> refused.
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1, a.sh:1" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8n-dup a sweep listing one path twice is not a multi-site record -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'sites-not-distinct'; then pass; else
    fail "8n-dup must name sites-not-distinct: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
# 8o. A single-site record whose search is prose, not a git grep -> refused.
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: single-site search=looked everywhere, nothing else" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8o a single-site search that is not a git grep is not a record -> exit 14"
rm -rf "$tmp"
# 8p. A single-site search the tip falsifies (it hits a file other than the
# finding's own) -> refused; a search over the same scope whose only hit is the
# finding's file clears.
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: single-site search=git grep -n -F \"echo b\" -- b.sh c.sh" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8p a single-site search that hits another file at the tip -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'b.sh'; then pass; else fail "8p must name the other site the search hit: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: single-site search=git grep -n -F 'echo a' -- a.sh b.sh c.sh" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 0 "8p a single-site search whose only hit is the finding's own file clears -> exit 0"
rm -rf "$tmp"
# 8p-scope. A search scoped to the finding's file alone cannot hit a sibling, so
# it proves no sweep: b.sh carries the same text the search would have found.
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: single-site search=git grep -n -F echo -- a.sh" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8p-scope a search scoped to the finding's file alone is not a sweep -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'search-scope-single-file'; then pass; else
    fail "8p-scope must name search-scope-single-file: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
# 8q. A search option that runs a program is refused, and never runs.
sweep_fixture
# The pager is a script that drops a canary, so a run is observable
# (a bare touch pager only bumped a.sh's mtime). The control runs git directly
# in the worktree and must trip the canary, or the absence below proves nothing.
printf '#!/bin/sh\ntouch "%s/pager.ran"\n' "$tmp" > "$tmp/pager.sh"; chmod +x "$tmp/pager.sh"
(cd "$tmp" && git grep -q --open-files-in-pager=./pager.sh -e echo -- a.sh) >/dev/null 2>&1
if [ -e "$tmp/pager.ran" ]; then pass; else fail "8q control: the pager canary must fire when git runs the option directly"; fi
rm -f "$tmp/pager.ran"
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: single-site search=git grep --open-files-in-pager=./pager.sh -e echo -- a.sh" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8q a search carrying a program-running option is not a record -> exit 14"
# Rc 14 alone also held when git itself rejected the option
# (search-failed), so the allowlist could be deleted unseen. Name the refusal.
if grepq "$LAST_CLEAR_OUT" -F 'search-option-refused:--open-files-in-pager=./pager.sh'; then pass; else
    fail "8q must name search-option-refused for the long option: $LAST_CLEAR_OUT"; fi
if [ -e "$tmp/pager.ran" ] || [ -e "$tmp/a.sh.ran" ] || [ -e "$tmp/echo" ]; then fail "8q the refused search must never run"; else pass; fi
rm -rf "$tmp"
# 8r. A raw verdict spelled Agreed is still agreed.
sweep_fixture
printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r3","severity":"sug","file":"a.sh","line":7,"verdict":"Agreed"}\n' "${_tip:0:8}" >> "$tmp/.git/cr-critic-scores.jsonl"
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8r a raw verdict spelled Agreed still needs a variant-sweep record -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F "r3@${_tip:0:8}"; then pass; else fail "8r must name r3: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
# 8s. a variant-sweep path that cannot be read is audited as a
# sweep failure naming the sweep path, not as an unreadable ledger.
sweep_fixture
mkdir -p "$tmp/.git/cr-class-sweeps/feat/x"
run_clear "$tmp" 14 "8s an unreadable variant-sweep record refuses -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'reason=variant-sweep-unreadable' && grepq "$LAST_CLEAR_OUT" -F 'cr-class-sweeps/feat/x' \
    && ! grepq "$LAST_CLEAR_OUT" -F 'reason=ledger-unreadable'; then pass; else
    fail "8s must audit variant-sweep-unreadable naming the sweep path: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
# 8t. r1 agreed at the abbreviated head, then disproved at the
# full head of the same commit. The later row wins, so r1 needs no record.
sweep_fixture
printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1","severity":"imp","file":"a.sh","line":1,"verdict":"disproved"}\n' "$sha" >> "$tmp/.git/cr-critic-scores.jsonl"
write_sweeps "$tmp" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 0 "8t a later full-head row supersedes the abbreviated-head agreed row -> exit 0"
rm -rf "$tmp"
# 8u. a hit path git would quote (core.quotePath) is compared as its
# real name. The finding file is u-umlaut.sh and the search's only hit IS that
# file, so the record must clear (it was refused as search-hits-other-site).
sweep_fixture
_uf=$(printf '\303\274.sh')
(cd "$tmp" && printf 'echo u\n' > "$_uf" && git add "$_uf" && git commit -qm "round 3" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$_tip"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1","severity":"sug","file":"%s","line":1,"verdict":"fixed"}' "${_tip:0:8}" "$_uf")" \
    "$(avail_ok "${_tip:0:8}")"
write_sweeps "$tmp" "SWEEP [r1@${_tip:0:8}] class=quoted path :: single-site search=git grep -n -F 'echo u' -- $_uf b.sh c.sh"
run_clear "$tmp" 0 "8u a search whose only hit is a non-ASCII finding file clears -> exit 0"
if grepq "$LAST_CLEAR_OUT" -F 'search-hits-other-site'; then fail "8u must not report the quoted finding path as another site: $LAST_CLEAR_OUT"; else pass; fi
rm -rf "$tmp"
# 8v. a sites= entry must be a file. scripts/cr is a tree at the
# tip, which cat-file -e accepts, so the record was a record.
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1, scripts/cr" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8v a sweep naming a directory as a site is not a record -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'site-not-a-file:scripts/cr'; then pass; else
    fail "8v must name site-not-a-file:scripts/cr: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
# 8w. a later disproved row at a fabricated head that merely extends
# r1's abbreviated head does not resolve to r1's commit, so it must not erase
# r1's sweep requirement.
sweep_fixture
printf '{"kind":"finding","head":"%sffffff","branch":"feat/x","model":"codex","finding_id":"r1","severity":"imp","file":"a.sh","line":1,"verdict":"disproved"}\n' "$_r1" >> "$tmp/.git/cr-critic-scores.jsonl"
write_sweeps "$tmp" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8w a disproved row at a fabricated extension of the head does not supersede r1 -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F "r1@$_r1"; then pass; else fail "8w must name r1: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
# 8x. --check-sweeps judges candidate records with the gate's own
# checks and touches nothing: a bad record exits 14, a good one exits 0, and
# neither needs a marker.
sweep_fixture
printf 'SWEEP [r1@%s] class=unquoted path :: sites=a.sh:1, nope.sh:2\n' "$_r1" > "$tmp/cand.txt"
run_clear "$tmp" 14 "8x --check-sweeps refuses a record the gate would refuse" --check-sweeps "$tmp/cand.txt"
if grepq "$LAST_CLEAR_OUT" -F 'site-not-at-tip:nope.sh'; then pass; else fail "8x must name the fault: $LAST_CLEAR_OUT"; fi
printf 'SWEEP [r1@%s] class=unquoted path :: sites=a.sh:1, b.sh:4\n' "$_r1" > "$tmp/cand.txt"
run_clear "$tmp" 0 "8x --check-sweeps accepts a record the gate would accept" --check-sweeps "$tmp/cand.txt"
if marker_exists "$tmp"; then pass; else fail "8x --check-sweeps must leave the marker alone"; fi
rm -rf "$tmp"

# 8y. two heads that do not resolve (a garbage-collected round, or
# a typed one) are not "the same commit" merely because both resolve to null.
# A later disproved row at deadbeef0ff must not erase the agreed row at
# deadbeef0 - resolve(sh) !== null is what keeps null === null from coalescing.
sweep_fixture
printf '{"kind":"finding","head":"deadbeef0","branch":"feat/x","model":"codex","finding_id":"r9","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}\n' >> "$tmp/.git/cr-critic-scores.jsonl"
printf '{"kind":"finding","head":"deadbeef0ff","branch":"feat/x","model":"codex","finding_id":"r9","severity":"imp","file":"a.sh","line":1,"verdict":"disproved"}\n' >> "$tmp/.git/cr-critic-scores.jsonl"
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8y a disproved row at one unresolvable head does not supersede an agreed row at another -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F "r9@deadbeef0(agreed)"; then pass; else fail "8y must name r9@deadbeef0: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
# 8y-gc. Intended behaviour, pinned: a round head whose commit is
# gone is still judged by its own spelling. It is not forgiven, and not refused
# for being gone: a record naming it (sites checked at the tip) clears it.
sweep_fixture
printf '{"kind":"finding","head":"deadbeef0","branch":"feat/x","model":"codex","finding_id":"r9","severity":"imp","file":"a.sh","line":1,"verdict":"fixed"}\n' >> "$tmp/.git/cr-critic-scores.jsonl"
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4" "${_r2_ok/\$_tip/$_tip}" \
    "SWEEP [r9@deadbeef0] class=gone :: sites=a.sh:1, c.sh:9"
run_clear "$tmp" 0 "8y-gc a fixed row at a garbage-collected head is cleared by a record naming it -> exit 0"
rm -rf "$tmp"
# 8z. a sites= entry must be a regular file (100644/100755), not a
# symlink (120000). A link names no content, so it proves no sweep of it; an
# executable regular file is a site like any other.
sweep_fixture
(cd "$tmp" && ln -s a.sh link.sh && printf 'echo run\n' > run.sh && chmod +x run.sh && git add link.sh run.sh \
    && git commit -qm "round 3" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$_tip"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1","severity":"sug","file":"a.sh","line":1,"verdict":"fixed"}' "${_tip:0:8}")" \
    "$(avail_ok "${_tip:0:8}")"
write_sweeps "$tmp" "SWEEP [r1@${_tip:0:8}] class=linked :: sites=a.sh:1, link.sh"
run_clear "$tmp" 14 "8z a sweep naming a symlink as a site is not a record -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'site-not-a-file:link.sh'; then pass; else
    fail "8z must name site-not-a-file:link.sh: $LAST_CLEAR_OUT"; fi
write_sweeps "$tmp" "SWEEP [r1@${_tip:0:8}] class=linked :: sites=a.sh:1, run.sh:1"
run_clear "$tmp" 0 "8z a sweep naming an executable regular file as a site clears -> exit 0"
rm -rf "$tmp"
# 8z-head. Intended behaviour, pinned: --check-sweeps with no ref
# for the branch judges against HEAD (the checkout the record was written from),
# so a record naming a site HEAD lacks is refused and one HEAD has is accepted.
sweep_fixture
(cd "$tmp" && git checkout -q --detach && git branch -q -D feat/x) >/dev/null 2>&1
if git -C "$tmp" show-ref --verify --quiet refs/heads/feat/x; then
    fail "8z-head setup: refs/heads/feat/x still exists, the HEAD fallback is not exercised"; else pass; fi
printf 'SWEEP [r1@%s] class=unquoted path :: sites=a.sh:1, nope.sh:2\n' "$_r1" > "$tmp/cand.txt"
run_clear "$tmp" 14 "8z-head --check-sweeps with no branch ref judges against HEAD: absent site refused" --check-sweeps "$tmp/cand.txt" feat/x
printf 'SWEEP [r1@%s] class=unquoted path :: sites=a.sh:1, b.sh:4\n' "$_r1" > "$tmp/cand.txt"
run_clear "$tmp" 0 "8z-head --check-sweeps with no branch ref judges against HEAD: present sites accepted" --check-sweeps "$tmp/cand.txt" feat/x
rm -rf "$tmp"
# 8z-sub. sites resolve from the repo root, not the cwd.
# From a subdirectory a nested regular file is a site, and a root symlink whose
# name a cwd file shadows is still a symlink.
sweep_fixture
(cd "$tmp" && mkdir -p sub && ln -s a.sh l.sh && printf "echo n\n" > sub/l.sh && cp a.sh sub/a.sh && git add l.sh sub/l.sh sub/a.sh \
    && git commit -qm "round 3" && git push -q origin feat/x) >/dev/null 2>&1
printf 'SWEEP [r1@%s] class=unquoted path :: sites=a.sh:1, sub/l.sh:1\n' "$_r1" > "$tmp/cand.txt"
rc=0; out=$(cd "$tmp/sub" && PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" --check-sweeps "$tmp/cand.txt" feat/x 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then pass; else fail "8z-sub nested regular site from a subdir must be accepted (rc=$rc): $out"; fi
printf 'SWEEP [r1@%s] class=unquoted path :: sites=a.sh:1, l.sh:1\n' "$_r1" > "$tmp/cand.txt"
rc=0; out=$(cd "$tmp/sub" && PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" --check-sweeps "$tmp/cand.txt" feat/x 2>&1) || rc=$?
if [ "$rc" -eq 14 ] && printf '%s' "$out" | grep -qF 'site-not-a-file:l.sh'; then pass; else
    fail "8z-sub a root symlink shadowed by sub/l.sh must be refused from a subdir (rc=$rc): $out"; fi
rm -rf "$tmp"
# 8z-grep. a single-site search's pathspec resolves from the repo
# root like sites do. From sub/ the cwd-relative reading spans only sub/a.sh (one
# file), so a root-scoped search over a.sh b.sh c.sh was refused as
# search-scope-single-file.
sweep_fixture
(cd "$tmp" && mkdir -p sub && cp a.sh sub/a.sh && git add sub/a.sh \
    && git commit -qm "round 3" && git push -q origin feat/x) >/dev/null 2>&1
printf "SWEEP [r1@%s] class=typo :: single-site search=git grep -n -F 'echo a' -- a.sh b.sh c.sh\n" "$_r1" > "$tmp/cand.txt"
rc=0; out=$(cd "$tmp/sub" && PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" --check-sweeps "$tmp/cand.txt" feat/x 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then pass; else fail "8z-grep a root-scoped search must clear from a subdir (rc=$rc): $out"; fi
rm -rf "$tmp"
# 8z-cost. a -P pattern over the length cap is refused up front,
# naming the cap, instead of being left to the search timeout.
sweep_fixture
_long=$(printf 'a%.0s' $(seq 1 300))
printf "SWEEP [r1@%s] class=typo :: single-site search=git grep -n -P -e 'echo a|%s' -- a.sh b.sh c.sh\n" "$_r1" "$_long" > "$tmp/cand.txt"
run_clear "$tmp" 14 "8z-cost an over-long -P pattern is refused -> exit 14" --check-sweeps "$tmp/cand.txt" feat/x
if grepq "$LAST_CLEAR_OUT" -F 'search-pattern-too-costly'; then pass; else
    fail "8z-cost must name search-pattern-too-costly: $LAST_CLEAR_OUT"; fi
printf "SWEEP [r1@%s] class=typo :: single-site search=git grep -n -P -e 'echo a' -- a.sh b.sh c.sh\n" "$_r1" > "$tmp/cand.txt"
run_clear "$tmp" 0 "8z-cost a short -P pattern still clears -> exit 0" --check-sweeps "$tmp/cand.txt" feat/x
rm -rf "$tmp"

# 8aa-8ad. A spec or plan finding written by the design skill (--head <spec-id>
# --artifact spec|plan, a head that is not a commit) edits a document outside the
# tree, so it has no code class to sweep: gate 4d skips a row only when its
# artifact is exactly spec or plan AND its head is not a commit hex. Every other
# row (no artifact, a misspelled one, a spec row at a commit head) is collected.
# 8aa. fixed spec and plan rows at non-commit heads, no diff row -> clears.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"himmel-8519-spec","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"imp","file":"","line":0,"artifact":"spec","verdict":"fixed"}')" \
    "$(printf '{"kind":"finding","head":"himmel-8519-plan","branch":"feat/x","model":"claude","finding_id":"claude-18","severity":"imp","file":"","line":0,"artifact":"plan","verdict":"fixed"}')" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "8aa fixed spec and plan rows at non-commit heads need no variant-sweep record -> exit 0"
if marker_exists "$tmp"; then fail "8aa: marker should be GONE"; else pass; fi
rm -rf "$tmp"

# 8aa-agreed. The same rows still `agreed` clear both the sweep gate and gate 4c
# (review-round promote): no later commit could ever fix a document outside the tree.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"himmel-8519-spec","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"imp","file":"","line":0,"artifact":"spec","verdict":"agreed"}')" \
    "$(printf '{"kind":"finding","head":"himmel-8519-plan","branch":"feat/x","model":"claude","finding_id":"claude-18","severity":"imp","file":"","line":0,"artifact":"plan","verdict":"agreed"}')" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "8aa-agreed agreed spec and plan rows at non-commit heads clear the sweep gate and gate 4c -> exit 0"
if marker_exists "$tmp"; then fail "8aa-agreed: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"coderabbit-outside","finding_id":"cr-drift-0123456789ab","severity":"sug","file":"(review body)","line":0,"verdict":"fixed"}' "$sha")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "8ae a cr-drift row on (review body) needs no variant-sweep record -> exit 0"
if marker_exists "$tmp"; then fail "8ae: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"d9","severity":"sug","file":"(review body)","line":0,"verdict":"fixed"}' "$sha")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8ae-control a non-drift (review body) row with no sweep is still refused -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep'; then pass; else
    fail "8ae-control must refuse missing-variant-sweep: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"coderabbit-outside","finding_id":"cr-drift-0123456789ab","severity":"sug","file":"a.sh","line":1,"verdict":"fixed"}' "$sha")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8ae-control-id a cr-drift id on a real file with no sweep is still refused -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep'; then pass; else
    fail "8ae-control-id must refuse missing-variant-sweep: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 8aa-diff. Control: an agreed diff finding at a superseded head on that same
# branch, with its sweep record, is still held by gate 4c, naming only that row.
sweep_fixture
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"himmel-8519-spec","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"imp","file":"","line":0,"artifact":"spec","verdict":"agreed"}')" \
    "$(printf '{"kind":"finding","head":"himmel-8519-plan","branch":"feat/x","model":"claude","finding_id":"claude-18","severity":"imp","file":"","line":0,"artifact":"plan","verdict":"agreed"}')" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"d1","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "$_r1")" \
    "$(avail_ok "${_tip:0:8}")"
write_sweeps "$tmp" "SWEEP [d1@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4"
run_clear "$tmp" 14 "8aa-diff an agreed diff finding at a superseded head is still held -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round' && grepq "$LAST_CLEAR_OUT" -F "still-open d1@$_r1"; then pass; else
    fail "8aa-diff must refuse with reason=unadjudicated-earlier-round naming d1@$_r1: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'still-open codex-1' || grepq "$LAST_CLEAR_OUT" -F 'still-open claude-18'; then
    fail "8aa-diff must not hold the spec or plan rows: $LAST_CLEAR_OUT"; else pass; fi
rm -rf "$tmp"

# 8aa-diff-nonhex. Control: an agreed diff row at a non-commit head never leaves
# gate 4c; only artifact spec or plan does. The clear path stops at the sweep gate
# first (SWEEP_RE takes hex heads only), so promote is asked directly as well.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"himmel-8519-spec","branch":"feat/x","model":"codex","finding_id":"d2","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}')" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8aa-diff-nonhex an agreed diff row at a non-commit head is refused -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep'; then pass; else
    fail "8aa-diff-nonhex must stop at the sweep gate: $LAST_CLEAR_OUT"; fi
_nh_rc=0
_nh_out=$(cd "$tmp" && bash "$tmp/scripts/cr/review-round.sh" promote --branch feat/x --head "$sha" 2>&1) || _nh_rc=$?
if [ "$_nh_rc" -eq 3 ] && grepq "$_nh_out" -F 'still-open d2@himmel-8'; then pass; else
    fail "8aa-diff-nonhex promote must hold d2@himmel-8519-spec (rc=$_nh_rc): $_nh_out"; fi
rm -rf "$tmp"

# 8aa-diff-prefix. Same control through the whole clear path: a head that starts
# with a commit hex satisfies the sweep gate's prefix match, so gate 4c decides.
sweep_fixture
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s-spec","branch":"feat/x","model":"codex","finding_id":"d3","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "$_r1")" \
    "$(avail_ok "${_tip:0:8}")"
write_sweeps "$tmp" "SWEEP [d3@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4"
run_clear "$tmp" 14 "8aa-diff-prefix an agreed diff row past the sweep gate at a non-commit head stays open -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round' && grepq "$LAST_CLEAR_OUT" -F "still-open d3@$_r1"; then pass; else
    fail "8aa-diff-prefix must refuse with reason=unadjudicated-earlier-round naming d3: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 8aa-commit. Control: an agreed spec row at a real commit head is a code finding
# and stays open, so a bare artifact test cannot let a mislabelled row slip through.
sweep_fixture
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"s1","severity":"imp","file":"a.sh","line":1,"artifact":"spec","verdict":"agreed"}' "$_r1")" \
    "$(avail_ok "${_tip:0:8}")"
write_sweeps "$tmp" "SWEEP [s1@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4"
run_clear "$tmp" 14 "8aa-commit an agreed spec row at a commit head stays open -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round' && grepq "$LAST_CLEAR_OUT" -F "still-open s1@$_r1"; then pass; else
    fail "8aa-commit must refuse with reason=unadjudicated-earlier-round naming s1@$_r1: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 8aa-rekey. Control: a spec row re-keyed onto a commit is at a commit head, so it
# stays open too. The sweep gate reads the same amended head.
sweep_fixture
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"himmel-8519-spec","branch":"feat/x","model":"codex","finding_id":"s2","severity":"sug","file":"a.sh","line":1,"artifact":"spec","verdict":"agreed"}')" \
    "$(avail_ok "${_tip:0:8}")"
append_ledger "$tmp" "8aa-rekey re-key the spec row" amend --head himmel-8519-spec --id s2 --artifact spec --set "head=$_r1" --reason "the finding is about this commit"
write_sweeps "$tmp" "SWEEP [s2@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4"
run_clear "$tmp" 14 "8aa-rekey a spec row re-keyed onto a commit stays open -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round' && grepq "$LAST_CLEAR_OUT" -F 'still-open s2@himmel-8'; then pass; else
    fail "8aa-rekey must refuse with reason=unadjudicated-earlier-round naming s2: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 8aa-empty. Control: only an agreed row leaves the check. A spec row nobody has
# decided still needs its decision.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"himmel-8519-spec","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"imp","file":"","line":0,"artifact":"spec","verdict":""}')" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8aa-empty an undecided spec row at a non-commit head stays open -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round'; then pass; else
    fail "8aa-empty must refuse with reason=unadjudicated-earlier-round: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 8aa-nohead. Control: an agreed spec row with no head at all does not leave the
# check either; promote refuses it as it did.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"imp","file":"","line":0,"artifact":"spec","verdict":"agreed"}')" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8aa-nohead an agreed spec row with no head stays refused -> exit 14"
if marker_exists "$tmp"; then pass; else fail "8aa-nohead: marker must REMAIN"; fi
rm -rf "$tmp"

# 8ab. Control: the same spec and plan rows plus an agreed DIFF finding with no
# sweep record -> still refused, naming only the diff row.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"himmel-8519-spec","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"imp","file":"","line":0,"artifact":"spec","verdict":"agreed"}')" \
    "$(printf '{"kind":"finding","head":"himmel-8519-plan","branch":"feat/x","model":"claude","finding_id":"claude-18","severity":"imp","file":"","line":0,"artifact":"plan","verdict":"agreed"}')" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"d1","severity":"sug","file":"a.sh","line":1,"verdict":"agreed"}' "${sha:0:8}")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8ab an agreed diff finding with no sweep record is still refused beside spec and plan rows -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep' && grepq "$LAST_CLEAR_OUT" -F "d1@${sha:0:8}"; then pass; else
    fail "8ab must refuse missing-variant-sweep naming d1@${sha:0:8}: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'himmel-8519-spec' || grepq "$LAST_CLEAR_OUT" -F 'himmel-8519-plan'; then
    fail "8ab must not name the spec or plan rows: $LAST_CLEAR_OUT"; else pass; fi
if marker_exists "$tmp"; then pass; else fail "8ab: marker must REMAIN"; fi
rm -rf "$tmp"

# 8ac. Fail closed: only an artifact of exactly spec or plan skips the sweep. A
# fixed row spelled "Diff" is still a code finding and needs its record.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"d2","severity":"sug","file":"a.sh","line":1,"artifact":"Diff","verdict":"fixed"}' "${sha:0:8}")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8ac a fixed row with artifact Diff and no sweep record is refused -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep' && grepq "$LAST_CLEAR_OUT" -F "d2@${sha:0:8}"; then pass; else
    fail "8ac must refuse missing-variant-sweep naming d2@${sha:0:8}: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 8ad. A spec row at a real commit head is not a document finding the design skill
# wrote: it still needs its sweep record.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"s1","severity":"sug","file":"a.sh","line":1,"artifact":"spec","verdict":"fixed"}' "${sha:0:8}")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8ad a fixed spec row at a commit head and no sweep record is refused -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep' && grepq "$LAST_CLEAR_OUT" -F "s1@${sha:0:8}"; then pass; else
    fail "8ad must refuse missing-variant-sweep naming s1@${sha:0:8}: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 5a-5e. CR_FLOOR_FALLBACK=claude-only gate-3b escape. All five
# cases require cross-model (else gate 3b never runs) and a Claude avail-ok row
# (the floor). The fallback fires ONLY when every non-Claude lane that recorded
# ANY avail row at this head is unavailable with a VERIFIED-exhaustion reason
# (quota/rate-limit) — never on silence, timeout, an unclassified rc, or a
# mix where even one lane is not exhaustion-classed.
export CR_REQUIRE_CROSS_MODEL=1

# 5a. codex unavailable reason=quota + claude ok + knob set -> clears (exit 0).
export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable quota)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "5a CR_FLOOR_FALLBACK=claude-only + codex quota-exhausted + claude ok -> exit 0"
if marker_exists "$tmp"; then fail "5a floor-fallback accepted: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" 'FLOOR-FALLBACK\|claude-only'; then pass; else
    fail "5a floor-fallback acceptance must be named in the output"
fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK

# 5b. Same ledger, knob UNSET -> exit 14 (unchanged default refusal).
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable quota)"
run_clear "$tmp" 14 "5b same ledger, CR_FLOOR_FALLBACK unset -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5b fallback unset: marker must REMAIN"; fi
rm -rf "$tmp"

# 5c. codex unavailable with NO reason + knob set -> exit 14 (unclassified
# exhaustion is not verified exhaustion).
export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable)"
run_clear "$tmp" 14 "5c codex unavailable with no reason + knob set -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5c no-reason unavailable: marker must REMAIN"; fi
rm -rf "$tmp"

# 5d. codex unavailable reason=timeout + knob set -> exit 14 (timeout is not a
# verified-exhaustion class — a failing lane is usually OUR config).
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable timeout)"
run_clear "$tmp" 14 "5d codex unavailable reason=timeout + knob set -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5d reason=timeout: marker must REMAIN"; fi
rm -rf "$tmp"

# 5e. Two non-Claude lanes, one reason=quota one reason=config + knob set ->
# exit 14 (ALL must be exhaustion-classed, not just one).
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" \
    "$(avail_reason "${sha:0:8}" codex unavailable quota)" \
    "$(avail_reason "${sha:0:8}" glm unavailable config)"
run_clear "$tmp" 14 "5e one exhausted + one config-broken non-Claude lane + knob set -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5e mixed exhaustion: marker must REMAIN"; fi
rm -rf "$tmp"

# 5f. Silence is not exhaustion: ONLY a claude avail-ok row, ZERO non-Claude
# avail rows at all (none recorded, none attempted) + knob set -> exit 14, the
# ORDINARY no-cross-model message, NOT FLOOR-FALLBACK (pins
# nonClaudeAvailModels.length > 0 — a lane that never even ran is not
# "verified exhausted").
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")"
run_clear "$tmp" 14 "5f claude-only, zero non-Claude avail rows + knob set -> exit 14 (silence != exhaustion)"
if marker_exists "$tmp"; then pass; else fail "5f silence: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'FLOOR-FALLBACK'; then
    fail "5f must NOT report a floor-fallback acceptance — no lane ever ran"
else
    pass
fi
if grepq "$LAST_CLEAR_OUT" 'no non-Claude'; then pass; else
    fail "5f must print the ordinary no-cross-model refusal message"
fi
rm -rf "$tmp"

# 5g. Genuine last-write-wins: TWO raw avail lines for the SAME non-Claude
# model at the SAME head — unavailable(quota) then unavailable(config) — must
# resolve to the LAST (config) reading, not the first. config is not an
# exhaustion class, so this refuses (exit 14) even though an earlier line at
# this exact head said quota. Pins the JS Map overwrite semantics directly via
# raw JSONL synthesis, independent of ledger-append.sh's own write-time dedup.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" \
    "$(avail_reason "${sha:0:8}" codex unavailable quota)" \
    "$(avail_reason "${sha:0:8}" codex unavailable config)"
run_clear "$tmp" 14 "5g last-write-wins: unavailable(quota) then unavailable(config) -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5g last-write-wins: marker must REMAIN"; fi
rm -rf "$tmp"

# 5h. critic-panel.sh now records a
# non-Claude avail row for a critic THIS RUN deselected (tier filter exclusion
# or the keep-one cap) instead of leaving silence — see
# scripts/cr/critic-panel.sh's _tier_excluded_raw/_keepone_dropped_raw. Pin
# that its literal reason vocabulary (reason=tier-excluded,
# reason=keep-one-skipped) is NOT exhaustion-classed here, same as any other
# non-exhaustion reason (5c-5g): one exhausted lane + one deselected-but-
# available lane + knob set -> still refuses (exit 14).
export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" \
    "$(avail_reason "${sha:0:8}" codex unavailable quota)" \
    "$(avail_reason "${sha:0:8}" glm unavailable tier-excluded)"
run_clear "$tmp" 14 "5h one exhausted + one deselected (reason=tier-excluded) non-Claude lane + knob set -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5h deselected-but-available lane: marker must REMAIN"; fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK

# 5i: same pin as 5h for the OTHER new reason
# string critic-panel.sh's keep-one cap emits
# (reason=keep-one-skipped) -- 5h only exercised reason=tier-excluded, so a
# regression narrowing EXHAUSTION_REASONS' complement to just that one string
# would have slipped through unnoticed.
export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" \
    "$(avail_reason "${sha:0:8}" codex unavailable quota)" \
    "$(avail_reason "${sha:0:8}" glm unavailable keep-one-skipped)"
run_clear "$tmp" 14 "5i one exhausted + one deselected (reason=keep-one-skipped) non-Claude lane + knob set -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5i deselected-but-available lane: marker must REMAIN"; fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK

# 5j. reason=quota-long specifically -- the exact bucket
# failure-classify.sh now emits for codex's own usage-limit wording (a
# multi-day-out absolute reset date). 5a only pins the literal reason
# "quota"; this closes the loop for the actual string the fixed classifier
# produces, so a future narrowing of EXHAUSTION_REASONS' membership away
# from "quota-long" specifically would be caught here, not just generically.
export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable quota-long)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "5j reason=quota-long (codex usage-limit bucket) + claude ok -> exit 0"
if marker_exists "$tmp"; then fail "5j floor-fallback accepted: marker should be GONE"; else pass; fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK

# 5k-5m. The ticket claimed the floor + CR_FLOOR_FALLBACK were
# "jointly unsatisfiable"; gate 3b in fact already accepts a verified exhaustion
# row (5a/5j). These cases pin the two things the suite above left implicit, so
# the claim cannot silently become true: the AUTH-FAULT RED control, and the row
# shape a real codex 429 leaves in the live ledger.
export CR_FLOOR_FALLBACK=claude-only

# 5k. Every reason failure-classify.sh (and the panel's own config/deselect
# vocabulary) can record that is NOT a verified-exhaustion class must still keep
# the marker CLOSED with the floor on and the knob set — an auth fault (401/403),
# a 404/4xx, a 5xx, a malformed or empty reply, a config error, an unclassified
# rc. Never routed around: it must be diagnosed. Uses a FULL 40-char head, as
# the live ledger does.
for _r in auth http-4xx http-5xx malformed-output empty-response config generic-rc-1; do
    make_repo || exit 1
    write_marker "$tmp" "$sha"
    write_floor_artifact "$tmp" "$sha"
    write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable "$_r")"
    run_clear "$tmp" 14 "5k codex unavailable reason=$_r + claude ok + floor on + knob set -> exit 14"
    if marker_exists "$tmp"; then pass; else fail "5k reason=$_r: marker must REMAIN"; fi
    if grepq "$LAST_CLEAR_OUT" 'FLOOR-FALLBACK'; then
        fail "5k reason=$_r must NOT report a floor-fallback acceptance"
    else
        pass
    fi
    rm -rf "$tmp"
done
unset _r

# 5l. The shape a real codex HTTP 429 leaves in the live ledger (2026-09-19
# rows; the detail text here is representative, not verbatim): full 40-char
# head, branch/ts/artifact/perspective, reason=quota-5h and a provider detail
# line, next to the Claude ok row. Floor on + knob set -> the
# marker clears, and the audit line names the full head and the exhausted lane.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(printf '{"kind":"avail","ts":"2026-09-19T00:50:19Z","branch":"feat/x","head":"%s","model":"codex","status":"unavailable","artifact":"diff","perspective":"off","reason":"quota-5h","detail":"ChatGPT or Codex Subscription rate-limited every one of 3 attempts: HTTP 429: The usage limit has been reached"}' "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "5l real codex quota-5h row (full head + detail) + claude ok + floor on + knob set -> exit 0"
if marker_exists "$tmp"; then fail "5l real-shape floor-fallback accepted: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F "FLOOR-FALLBACK branch=feat/x sha=$sha reason=claude-only-floor-accepted exhausted=codex(reason=quota-5h)"; then pass; else
    fail "5l audit line must name the full head and the exhausted lane: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

# 5m. Head scoping: the SAME real quota-5h row recorded at a DIFFERENT head (an
# earlier push) must not cover the tip. At the tip only the Claude row exists, so
# there is no non-Claude attempt at this head -> exit 14, marker stays.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(avail_reason "0000000000000000000000000000000000000000" codex unavailable quota-5h)"
run_clear "$tmp" 14 "5m quota-5h row at a DIFFERENT head + claude ok at tip + knob set -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5m other-head exhaustion: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'FLOOR-FALLBACK'; then
    fail "5m must NOT accept another head's exhaustion row"
else
    pass
fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK

# 5n-5w. The floor that unlocks CR_FLOOR_FALLBACK is a REAL
# context-free review (scripts/cr/claude-floor-review.sh), never a row the
# session records about itself: only a `claude-floor` avail-ok row backed by
# its provenance artifact at <git-common-dir>/cr-floor/<head>.json unlocks it.
# claude-floor is the Claude model family — it is NEVER cross-model evidence.
export CR_FLOOR_FALLBACK=claude-only

# 5n. The pre-3107 shape: a plain session-written `claude` ok row + codex
# quota-exhausted + knob set -> REFUSES now (the floor must be the reviewer's).
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
run_clear "$tmp" 14 "5n plain claude self-review row + codex quota-5h + knob set -> exit 14 (not the context-free floor)"
if marker_exists "$tmp"; then pass; else fail "5n session-written claude row: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'claude-floor-review.sh'; then pass; else
    fail "5n refusal must point at the floor reviewer script: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

# 5o. claude-floor is NOT cross-model: floor row alone, cross-model required,
# knob UNSET -> exit 14 (before 3107 any non-"claude" slug counted as a
# non-Claude responder, so this cleared).
unset CR_FLOOR_FALLBACK
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")"
run_clear "$tmp" 14 "5o claude-floor ok row alone + cross-model required + knob unset -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5o claude-floor counted as cross-model: marker must REMAIN"; fi
rm -rf "$tmp"
export CR_FLOOR_FALLBACK=claude-only

# 5p. The operator's case: CodeRabbit rate-limited + codex quota-exhausted +
# a real floor review -> clears, and the audit line records the unlocking
# lanes AND that the review was same-model + context-free.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(avail_reason "$sha" coderabbit unavailable rate-limit)" \
    "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "5p coderabbit rate-limit + codex quota-5h + claude-floor -> exit 0"
if marker_exists "$tmp"; then fail "5p floor accepted: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F 'exhausted=coderabbit(reason=rate-limit) codex(reason=quota-5h)'; then pass; else
    fail "5p audit must name both unlocking lanes: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F 'same_model=1 context_free=1'; then pass; else
    fail "5p audit must record same-model + context-free: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" 'NOT cross-model'; then pass; else
    fail "5p operator message must say the floor is not cross-model coverage: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

# 5p-alert. A clear through the Claude floor tells the operator
# once per (repo, branch-or-PR, head); a cross-model clear says nothing; a failed
# send never changes the verdict.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(avail_reason "$sha" coderabbit unavailable rate-limit)" \
    "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_alert_sink "$tmp" 0
run_clear "$tmp" 0 "5p-alert floor clear -> exit 0"
if [ "$(alert_count "$tmp")" = 1 ]; then pass; else fail "5p-alert floor clear must send exactly one alert (got $(alert_count "$tmp"))"; fi
alert_line=$(cat "$tmp/alert.log" 2>/dev/null || true)
if grepq "$alert_line" -F '12345|' && grepq "$alert_line" -F 'feat/x' && grepq "$alert_line" -F "${sha:0:12}" \
        && grepq "$alert_line" -F 'coderabbit(reason=rate-limit)' && grepq "$alert_line" -F 'codex(reason=quota-5h)'; then pass; else
    fail "5p-alert alert must go to the operator and name branch, head and exhausted lanes: $alert_line"
fi
if [ "$(cat "$tmp/alert.kind" 2>/dev/null)" = claude-only-clear ]; then pass; else
    fail "5p-alert alert must pass its kind claude-only-clear to the sender: $(cat "$tmp/alert.kind" 2>/dev/null)"
fi
# A second clear at the same head sends no second alert.
write_marker "$tmp" "$sha"
run_clear "$tmp" 0 "5p-alert second floor clear at the same head -> exit 0"
if [ "$(alert_count "$tmp")" = 1 ]; then pass; else fail "5p-alert second clear at the same head must not re-alert (got $(alert_count "$tmp"))"; fi
rm -rf "$tmp"

# 5p-alert-cross. A cross-model clear (codex reviewed) sends no alert.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_alert_sink "$tmp" 0
run_clear "$tmp" 0 "5p-alert-cross cross-model clear -> exit 0"
if [ "$(alert_count "$tmp")" = 0 ]; then pass; else fail "5p-alert-cross a cross-model clear must send no alert (got $(alert_count "$tmp"))"; fi
rm -rf "$tmp"

# 5p-alert-fail. A failed send leaves the exit code and the clear unchanged,
# is logged, and leaves no sentinel, so a later clear at the head may still alert.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(avail_reason "$sha" coderabbit unavailable rate-limit)" \
    "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_alert_sink "$tmp" 1
run_clear "$tmp" 0 "5p-alert-fail failed send -> exit 0 unchanged"
if marker_exists "$tmp"; then fail "5p-alert-fail the clear must still happen"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F 'FLOOR-ALERT-FAILED'; then pass; else fail "5p-alert-fail the failure must be logged: $LAST_CLEAR_OUT"; fi
if grepq "$(cat "$tmp/.git/clear-cr-marker.log")" -F 'FLOOR-ALERT-FAILED'; then pass; else fail "5p-alert-fail the failure must reach the clear log"; fi
write_marker "$tmp" "$sha"
stub_alert_sink "$tmp" 0
run_clear "$tmp" 0 "5p-alert-fail retry with a working sender -> exit 0"
if [ "$(alert_count "$tmp")" = 2 ]; then pass; else fail "5p-alert-fail a failed send must not consume the once-per-head slot (got $(alert_count "$tmp") lines)"; fi
rm -rf "$tmp"
export MERGE_BLOCK_ALERT_CMD=true

# 5q. A VACUOUS CodeRabbit pass (a success status with no review behind it)
# qualifies as exhausted — for model coderabbit only.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(avail_reason "$sha" coderabbit unavailable vacuous)" \
    "$(avail_reason "$sha" codex unavailable quota-long)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "5q coderabbit vacuous + codex quota-long + claude-floor -> exit 0"
if grepq "$LAST_CLEAR_OUT" -F 'coderabbit(reason=vacuous)'; then pass; else
    fail "5q audit must name the vacuous coderabbit lane: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

# 5r. reason=vacuous on any lane OTHER than coderabbit is not exhaustion.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable vacuous)"
run_clear "$tmp" 14 "5r codex reason=vacuous + claude-floor -> exit 14 (vacuous is coderabbit-only)"
if marker_exists "$tmp"; then pass; else fail "5r codex vacuous: marker must REMAIN"; fi
rm -rf "$tmp"

# 5s. A 401 on codex still REFUSES next to a rate-limited CodeRabbit and a
# real floor review — same fixture as 5p, only codex's reason varies.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(avail_reason "$sha" coderabbit unavailable rate-limit)" \
    "$(avail_reason "$sha" codex unavailable auth)"
run_clear "$tmp" 14 "5s coderabbit rate-limit + codex auth(401) + claude-floor -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5s auth fault: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'FLOOR-FALLBACK'; then fail "5s must NOT report a floor-fallback acceptance"; else pass; fi
rm -rf "$tmp"

# 5t. Provenance: a claude-floor row with NO artifact (a hand-appended row)
# -> exit 14.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
run_clear "$tmp" 14 "5t claude-floor row without its provenance artifact -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5t no artifact: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'provenance'; then pass; else fail "5t must name the missing provenance: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 5u. Provenance: an artifact whose diff hash does not match the diff at this
# head (a review of some OTHER diff) -> exit 14.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha" "0000000000000000000000000000000000000000"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
run_clear "$tmp" 14 "5u floor artifact with a stale diff hash -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5u stale diff hash: marker must REMAIN"; fi
rm -rf "$tmp"

# 5v. Empty panel, explicit: critics.json lists NO panel critic, so no
# non-Claude lane can ever record a row. A real floor review + knob set ->
# clears, labelled empty-panel.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
printf '{"panel":[]}\n' > "$tmp/scripts/cr/critics.json"
write_ledger "$tmp" "$(avail_ok_floor "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "5v empty panel (critics.json panel=[]) + claude-floor -> exit 0"
if grepq "$LAST_CLEAR_OUT" -F 'exhausted=empty-panel'; then pass; else
    fail "5v audit must label the empty-panel unlock: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

# 5w. Silence with a NON-empty panel is still not exhaustion: floor row, zero
# non-Claude rows, critics.json lists codex -> exit 14.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
printf '{"panel":[{"slug":"codex"}]}\n' > "$tmp/scripts/cr/critics.json"
write_ledger "$tmp" "$(avail_ok_floor "$sha")"
run_clear "$tmp" 14 "5w non-empty panel, zero non-Claude rows + claude-floor -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5w silence: marker must REMAIN"; fi
rm -rf "$tmp"

# 5x. Provenance: an artifact based on a MID-BRANCH commit (its hash matches
# that narrower range) reviewed only the newest slice of the branch -> exit 14.
make_repo || exit 1
( cd "$tmp" && echo a > mid.txt && git add mid.txt && git commit -qm mid &&
  echo b > tip.txt && git add tip.txt && git commit -qm tip && git push -q origin feat/x ) >/dev/null 2>&1
sha=$(git -C "$tmp" rev-parse HEAD); mid=$(git -C "$tmp" rev-parse HEAD~1)
write_marker "$tmp" "$sha"
mkdir -p "$tmp/.git/cr-floor"
printf '{"schema":1,"head":"%s","base":"%s","diff_hash":"%s","session_id":"00000000-0000-4000-8000-000000000001","findings":[]}\n' \
    "$sha" "$mid" "$(git -C "$tmp" diff --no-color --no-ext-diff "$mid...$sha" | git -C "$tmp" hash-object --stdin)" > "$tmp/.git/cr-floor/$sha.json"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "5x floor artifact based on a mid-branch commit -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5x partial-range review: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'default branch'; then pass; else fail "5x must name the base problem: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 5y. A LOCAL main that contains a mid-branch commit is not the default branch:
# only the remote default (origin/HEAD, else origin/main) binds the base.
make_repo || exit 1
( cd "$tmp" && git push -q origin main && echo a > mid.txt && git add mid.txt && git commit -qm mid &&
  echo b > tip.txt && git add tip.txt && git commit -qm tip && git push -q origin feat/x &&
  git branch -f main HEAD~1 ) >/dev/null 2>&1
sha=$(git -C "$tmp" rev-parse HEAD); mid=$(git -C "$tmp" rev-parse HEAD~1)
write_marker "$tmp" "$sha"
mkdir -p "$tmp/.git/cr-floor"
printf '{"schema":1,"head":"%s","base":"%s","diff_hash":"%s","session_id":"00000000-0000-4000-8000-000000000001","findings":[]}\n' \
    "$sha" "$mid" "$(git -C "$tmp" diff --no-color --no-ext-diff "$mid...$sha" | git -C "$tmp" hash-object --stdin)" > "$tmp/.git/cr-floor/$sha.json"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "5y base on a local main holding a mid-branch commit -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5y local-main base: marker must REMAIN"; fi
rm -rf "$tmp"

# 5z. No remote default branch to bind to -> refuse (fail-closed), even though
# the base is on local main.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
git -C "$tmp" update-ref -d refs/remotes/origin/main >/dev/null 2>&1
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "5z no origin/HEAD or origin/main -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5z no remote default: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'default branch'; then pass; else fail "5z must name the missing default branch: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 5za. a HAND-WRITTEN artifact — right head, right base, the
# correct diff hash, an invented session id, no stamp — is exactly what the
# authoring session could forge. It must not unlock the floor.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha" "" unsigned
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "5za hand-written (unstamped) floor artifact -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5za forged artifact: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'no ed25519 stamp'; then pass; else fail "5za must name the missing stamp: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 5zb. A stamped artifact edited after signing (the session id swapped) no
# longer verifies -> exit 14.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
jq -c '.session_id = "forged-session"' "$tmp/.git/cr-floor/$sha.json" > "$tmp/art.tmp" && mv "$tmp/art.tmp" "$tmp/.git/cr-floor/$sha.json"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "5zb stamped artifact edited after signing -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5zb tampered artifact: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'does not verify'; then pass; else fail "5zb must name the bad signature: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

# 5zc. No public key provisioned -> fail CLOSED, naming the operator's init
# command; never a silent fall-back to the unsigned check.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
CR_FLOOR_KEY_DIR="$FLOOR_KEYS/absent" run_clear "$tmp" 14 "5zc no floor signing key provisioned -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5zc no key: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" -F 'claude-floor.mjs init-key'; then pass; else fail "5zc must name the init command: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK

unset CR_REQUIRE_CROSS_MODEL
# 6a-6e. the floor path gets its OWN identity at the CLEARING
# outcome, not only in the mid-run FLOOR-FALLBACK note. Before this ticket a
# marker cleared on the same-model floor and one cleared by a genuine codex
# review ended with a byte-identical `CLEARED branch=... sha=... responders=1`
# audit line and a byte-identical "CR clean" message, so the durable record in
# clear-cr-marker.log could not answer "was this PR ever reviewed by a
# non-Claude lane?". Gate 3b itself already tells the two apart (5o); these
# cases pin that the ANSWER reaches the operator and the log.
export CR_REQUIRE_CROSS_MODEL=1

# 6a. A genuine non-Claude responder: the clear is tagged cross-model, and
# nothing in it claims a floor.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "6a genuine codex responder + cross-model required -> exit 0"
if grepq "$LAST_CLEAR_OUT" -F 'CLEARED branch=feat/x'; then pass; else fail "6a expected a CLEARED audit line: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'via=cross-model non_claude=1'; then pass; else
    fail "6a CLEARED line must name the cross-model basis: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F 'via=claude-floor'; then fail "6a must not claim a floor clear"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F 'ON THE SAME-MODEL FLOOR'; then fail "6a must not claim a same-model floor"; else pass; fi
rm -rf "$tmp"

# 6b. The floor path: same rc, same marker outcome — but the CLEARED audit
# line and the operator-facing line both SAY a same-model floor review is what
# cleared it, and which lane failures unlocked it.
export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "6b claude-floor + codex quota-5h -> exit 0"
if marker_exists "$tmp"; then fail "6b floor accepted: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F 'CLEARED branch=feat/x'; then pass; else fail "6b expected a CLEARED audit line: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'via=claude-floor same_model=1 context_free=1 exhausted=codex(reason=quota-5h)'; then pass; else
    fail "6b CLEARED line must name the floor basis and the unlocking lane: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F 'via=cross-model'; then fail "6b must not claim cross-model coverage"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F 'CR clean — marker cleared for feat/x'; then pass; else
    fail "6b the CR-clean line must keep its reported prefix: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F 'ON THE SAME-MODEL FLOOR'; then pass; else
    fail "6b the CR-clean line must say a same-model floor cleared it: $LAST_CLEAR_OUT"
fi
# The durable log, not just the transcript, carries the distinction.
if grep -qF 'via=claude-floor same_model=1 context_free=1' "$tmp/.git/clear-cr-marker.log" 2>/dev/null; then pass; else
    fail "6b clear-cr-marker.log must carry the floor basis: $(cat "$tmp/.git/clear-cr-marker.log" 2>/dev/null)"
fi
rm -rf "$tmp"

# 6c. Unchanged refusal: a claude-only floor WITHOUT the fallback knob still
# exits 14 and clears nothing, so nothing above weakened gate 3b.
unset CR_FLOOR_FALLBACK
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
run_clear "$tmp" 14 "6c claude-floor + knob unset -> exit 14 (unchanged)"
if marker_exists "$tmp"; then pass; else fail "6c knob unset: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" -F 'via='; then fail "6c a refusal records no clearing basis: $LAST_CLEAR_OUT"; else pass; fi
rm -rf "$tmp"

# 6d. The stale-marker clear carries the basis too — it is the same clearing
# outcome, reached by the ledger-at-tip path.
export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later reviewed work" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_floor_artifact "$tmp" "$_tip"
write_ledger "$tmp" "$(avail_ok_floor "$_tip")" "$(avail_reason "$_tip" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "6d stale marker superseded by the floor at tip -> exit 0"
if grepq "$LAST_CLEAR_OUT" -F 'CLEARED reason=stale-marker-superseded-by-ledger-at-tip'; then pass; else
    fail "6d expected the stale-marker CLEARED line: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F 'via=claude-floor same_model=1 context_free=1'; then pass; else
    fail "6d the stale-marker clear must carry the floor basis too: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK
unset CR_REQUIRE_CROSS_MODEL

# 6e. Default (CR_REQUIRE_CROSS_MODEL unset): the adopter-portable Claude-only
# floor still clears and its CLEARED line is byte-identical to before this
# ticket — no `via=` tag, because with the opt-in off there is no cross-model
# claim to qualify.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "6e CR_REQUIRE_CROSS_MODEL unset + claude-only floor -> exit 0"
if grepq "$LAST_CLEAR_OUT" -F "CLEARED branch=feat/x sha=$sha responders=1"; then pass; else
    fail "6e default CLEARED line changed shape: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F 'via='; then fail "6e default path must carry no basis tag: $LAST_CLEAR_OUT"; else pass; fi
rm -rf "$tmp"

# 9. GraphQL budget preflight before the PR lookup. The fixture
# copies scripts/lib selectively, so the shared helper is copied in explicitly
# here; every case above ran WITHOUT it (the documented fail-open on a missing
# helper). gh is a stub that fakes the X-Ratelimit-* headers of `gh api -i
# graphql`; `sleep` is a PATH stub that records its argument and "wakes" the
# budget, so a 40 s wait costs no real time. run_clear puts $tmp/bin first.
GHB_LIB_SRC="$SCRIPT_DIR/../lib/gh-graphql-budget.sh"
stub_budget() {   # stub_budget <tmp> <reset-seconds-from-now>  (exhausted until slept)
    local tmp="$1"
    mkdir -p "$tmp/scripts/lib"
    cp "$GHB_LIB_SRC" "$tmp/scripts/lib/gh-graphql-budget.sh"
    [ -n "${2:-}" ] && echo "$(( $(date +%s) + $2 ))" > "$tmp/exhausted"
    cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
D="$(dirname "$0")/.."
case " $* " in
    *" -i "*)
        if [ -f "$D/exhausted" ] && [ ! -f "$D/woke" ]; then rem=0; rst=$(cat "$D/exhausted"); else rem=5000; rst=$(( $(date +%s) + 3000 )); fi
        printf 'HTTP/2.0 200 OK\r\nX-Ratelimit-Remaining: %s\r\nX-Ratelimit-Reset: %s\r\n\r\n{}\n' "$rem" "$rst"
        [ "$rem" -gt 0 ] || exit 1
        exit 0 ;;
esac
for a in "$@"; do [ "$a" = "--head" ] && exit 0; done
exit 1
STUB
    cat > "$tmp/bin/sleep" <<'STUB'
#!/usr/bin/env bash
D="$(dirname "$0")/.."
# A short sleep is a timeout wrapper's poll (the macOS fallback `timeout` sleeps
# the whole bound): run it for real, or the bounded ls-remote reads as timed out.
case "$1" in
    ''|*[!0-9]*) ;;
    *) if [ "$1" -lt 30 ]; then PATH="${PATH#"$(dirname "$0")":}" exec sleep "$1"; fi ;;
esac
echo "$1" >> "$D/sleeps.log"
touch "$D/woke"
STUB
    chmod +x "$tmp/bin/gh" "$tmp/bin/sleep"
}
biggest_sleep() { sort -n "$1/sleeps.log" 2>/dev/null | tail -1; }

# 9a. exhausted, reset inside the bound: sleeps until the reset, then the lookup
# succeeds (no PR yet) and the marker clears -- NOT pr-lookup-failed.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0; stub_budget "$tmp" 40
run_clear "$tmp" 0 "9a exhausted budget, reset inside the bound -> waits, then clears (exit 0)"
b=$(biggest_sleep "$tmp")
if [ "${b:-0}" -ge 30 ] 2>/dev/null; then pass; else fail "9a slept toward the reset (biggest sleep '${b:-none}', want >= 30)"; fi
if marker_exists "$tmp"; then fail "9a: marker should be GONE after the wait"; else pass; fi
rm -rf "$tmp"

# 9b. exhausted, reset BEYOND CLEAR_REVIEW_MARKER_BUDGET_WAIT: refuses with the
# existing exit 16, keeps the marker, names the cause, never sleeps.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0; stub_budget "$tmp" 100
CLEAR_REVIEW_MARKER_BUDGET_WAIT=30 run_clear "$tmp" 16 "9b reset beyond the bound -> exit 16 (rc meaning unchanged)"
if marker_exists "$tmp"; then pass; else fail "9b: marker must REMAIN"; fi
if [ ! -s "$tmp/sleeps.log" ]; then pass; else fail "9b: must not sleep past the bound"; fi
if grep -q 'reason=graphql-budget-exhausted' "$tmp/.git/clear-cr-marker.log" 2>/dev/null; then pass; else fail "9b: audit line names graphql-budget-exhausted"; fi
rm -rf "$tmp"

# 9b-old. The retired CLEAR_CR_MARKER_BUDGET_WAIT is ignored even with legacy # old-term-ok
# names on (the default): a reset at 200 s sits inside the 300 s default, so
# the clear waits for it and clears instead of refusing at the old name's 30.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0; stub_budget "$tmp" 200
HIMMEL_LEGACY_NAMES=1 CLEAR_REVIEW_MARKER_BUDGET_WAIT='' CLEAR_CR_MARKER_BUDGET_WAIT=30 run_clear "$tmp" 0 "9b-old: CLEAR_CR_MARKER_BUDGET_WAIT is ignored -> waits under the default bound, clears (exit 0)" # old-term-ok
b=$(biggest_sleep "$tmp")
if [ "${b:-0}" -ge 100 ] 2>/dev/null; then pass; else fail "9b-old slept toward the reset (biggest sleep '${b:-none}', want >= 100, above the old name's 30)"; fi
rm -rf "$tmp"

# 9c. healthy budget: one header read, no sleep, normal clear.
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0; stub_budget "$tmp" ""
run_clear "$tmp" 0 "9c healthy budget -> exit 0"
if [ ! -s "$tmp/sleeps.log" ]; then pass; else fail "9c: healthy budget must not sleep"; fi
rm -rf "$tmp"

# 10a-10c. a panel certify refusal (critic-panel.sh exit 6) is
# recorded as an avail row (reason=certify-refused) and HOLDS the gate closed at
# that SHA, whatever another lane's avail ok says. 10c: it binds one SHA only.
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(avail_reason "${sha:0:8}" critic-panel unavailable certify-refused)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "10a certify-refused row + another lane's avail ok at the same SHA -> exit 14"
if marker_exists "$tmp"; then pass; else fail "10a: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" -F 'certify-refused'; then pass; else fail "10a: refusal must name certify-refused: $LAST_CLEAR_OUT"; fi
if grep -q 'reason=panel-certify-refused' "$tmp/.git/clear-cr-marker.log" 2>/dev/null; then pass; else fail "10a: audit line names panel-certify-refused"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(avail_reason deadbeef critic-panel unavailable certify-refused)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "10c certify-refused row at ANOTHER head does not hold this SHA -> exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable record-failed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "10e ok then record-failed for the same model at the same SHA -> exit 14"
if marker_exists "$tmp"; then pass; else fail "10e: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(avail_reason "${sha:0:8}" glm unavailable record-failed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "10f record-failed for ANOTHER model does not void this model's ok -> exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_reason deadbeef codex unavailable record-failed)" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "10g record-failed at ANOTHER head does not void the ok -> exit 0"
rm -rf "$tmp"

# 10d. the certify-refused extraction fails CLOSED. A node
# failure in that one step used to leave the flag empty, and `${…:-0}` read it
# as "no refusal".
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
_real_node="$(command -v node)"
printf '#!/usr/bin/env bash\ncase "$*" in *"JSON.parse(s).certifyRefused"*) exit 1 ;; esac\nexec "%s" "$@"\n' "$_real_node" > "$tmp/bin/node"
chmod +x "$tmp/bin/node"
run_clear "$tmp" 14 "10d certify-refused extraction failure fails closed -> exit 14"
if marker_exists "$tmp"; then pass; else fail "10d: marker must REMAIN"; fi
if grep -q 'reason=certify-refused-unreadable' "$tmp/.git/clear-cr-marker.log" 2>/dev/null; then pass; else fail "10d: audit line names certify-refused-unreadable"; fi
rm -rf "$tmp"

# 11a-11e. a pre-PR commit after the last review round (rounds
# 1-3 plus the delta ran at head A, a test-file fix B landed, no PR yet) used to
# deadlock: no critic row at B, and the one delta round is spent. When B only
# touches test paths and has no ledger rows of its own, gate 3
# is evaluated at the last counted round head A, which a critic did review.
# review_b <tmp> <path> <content> -- commit <content> at <path> on top of $sha,
# push it, and point the marker at the new tip (sets B).
review_b() {
    local t="$1" p="$2" c="$3"
    # The copied fixture scripts differ from the template commit, so settle them
    # into the reviewed head A first: A..B must hold ONLY the delta under test.
    git -C "$t" add -A >/dev/null 2>&1
    git -C "$t" commit -qm "A: reviewed head" >/dev/null 2>&1
    sha=$(git -C "$t" rev-parse --verify refs/heads/feat/x)
    mkdir -p "$t/$(dirname "$p")"
    printf '%s\n' "$c" >> "$t/$p"
    git -C "$t" add "$p" >/dev/null 2>&1
    git -C "$t" commit -qm "fix: $p" >/dev/null 2>&1
    git -C "$t" push -q origin feat/x >/dev/null 2>&1
    B=$(git -C "$t" rev-parse --verify refs/heads/feat/x)
    [ "$B" != "$sha" ] || fail "review_b: the delta commit did not advance the branch past the reviewed head"
    write_marker "$t" "$B"
    mkdir -p "$t/.git/cr-review-rounds/feat"
    printf '%s\n' "$sha" > "$t/.git/cr-review-rounds/feat/x.head"
}

# 11a. test-only B, no rows at B, A reviewed and clean -> clears with no operator.
make_repo || exit 1
review_b "$tmp" scripts/cr/test-x.sh "echo renamed"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "11a trivial descendant of the reviewed head clears at gate 3 -> exit 0"
if marker_exists "$tmp"; then fail "11a: marker must be cleared"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F 'reviewed head'; then pass; else fail "11a: the clearance must name the reviewed head: $LAST_CLEAR_OUT"; fi
# ready-check item 4 reads exactly this predicate: a status=ok row whose head equals the READY head.
n=$(jq -R -r --arg h "$B" 'fromjson? | select(.head == $h and .status == "ok") | .head' "$tmp/.git/cr-critic-scores.jsonl" | wc -l | tr -d ' ')
if [ "$n" -ge 1 ]; then pass; else fail "11a: the cleared head must carry a status=ok ledger row (ready-check item 4), got $n"; fi
if grep -F "\"head\":\"$B\"" "$tmp/.git/cr-critic-scores.jsonl" | grep -qF "$sha"; then pass; else fail "11a: the row must name the reviewed head it inherits from"; fi
rm -rf "$tmp"

# 11b. a non-test B is NOT reviewed -> still refused (no-responders).
make_repo || exit 1
review_b "$tmp" f.txt "echo changed behaviour"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11b non-trivial unreviewed delta is still refused -> exit 14"
if marker_exists "$tmp"; then pass; else fail "11b: marker must REMAIN"; fi
_11b_rc=0; grep -qF "\"head\":\"$B\"" "$tmp/.git/cr-critic-scores.jsonl" || _11b_rc=$?
if [ "$_11b_rc" -eq 1 ]; then pass; else fail "11b: a refused non-trivial head must get no ledger row (grep rc=$_11b_rc)"; fi
rm -rf "$tmp"

# 11c. a blocking finding at A still blocks B (the gates run at A, not around it).
make_repo || exit 1
review_b "$tmp" scripts/cr/test-x.sh "echo renamed"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" crit "")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "11c a blocking finding at the reviewed head still refuses -> exit 15"
rm -rf "$tmp"

# 11d. B carries its own ledger rows (a panel ran there): those are authoritative,
# so a row-less-but-blocked B is judged on its own rows, never on A's.
make_repo || exit 1
review_b "$tmp" scripts/cr/test-x.sh "echo renamed"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(avail_bad "$B")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11d a head with its own ledger rows is judged on them -> exit 14"
rm -rf "$tmp"

# 11e. no recorded round head -> no fallback (fail closed).
make_repo || exit 1
review_b "$tmp" scripts/cr/test-x.sh "echo renamed"
rm -f "$tmp/.git/cr-review-rounds/feat/x.head"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11e no counted round head recorded -> exit 14"
rm -rf "$tmp"

# 11f. a comment-only delta in a NON-test script is not reviewed code: the
# fallback takes test paths only (a "# " line in a .sh or a skill .md can still
# change what runs or what an agent reads), so this stays refused.
make_repo || exit 1
review_b "$tmp" scripts/cr/clear-review-marker.sh "# a comment only delta"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11f comment-only delta in a non-test script is refused -> exit 14"
if marker_exists "$tmp"; then pass; else fail "11f: marker must REMAIN"; fi
rm -rf "$tmp"

# 11g. the recorded round head is a symlink -> ignored (same-uid redirect).
make_repo || exit 1
review_b "$tmp" scripts/cr/test-x.sh "echo renamed"
rm -f "$tmp/.git/cr-review-rounds/feat/x.head"
printf '%s\n' "$sha" > "$tmp/real-head"
ln -s "$tmp/real-head" "$tmp/.git/cr-review-rounds/feat/x.head"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11g a symlinked round head file is refused -> exit 14"
rm -rf "$tmp"

# 11h. a short or non-hex recorded round head -> no fallback.
make_repo || exit 1
review_b "$tmp" scripts/cr/test-x.sh "echo renamed"
printf '%s\n' "${sha:0:7}" > "$tmp/.git/cr-review-rounds/feat/x.head"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11h a short round head is refused -> exit 14"
rm -rf "$tmp"
make_repo || exit 1
review_b "$tmp" scripts/cr/test-x.sh "echo renamed"
printf '%s\n' "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz" > "$tmp/.git/cr-review-rounds/feat/x.head"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11h a non-hex round head is refused -> exit 14"
rm -rf "$tmp"

# 12a-12e. a signed judge GO at the tip stands in for the panel on a post-cap
# delta, so the gates run at the reviewed head. A finding fixed in that delta
# is still `fixed` (not disproved or deferred) at the reviewed head, and gate 4
# must not wedge the very case the judge-go path exists for.
# stub_judge_go <tmp> -- the copied review-round.sh answers `judge-go` with an
# accepted record and delegates every other verb to the real script (the verb
# itself is covered by test-pr-check-rounds.sh).
stub_judge_go() {
    local t="$1"
    mv "$t/scripts/cr/review-round.sh" "$t/scripts/cr/review-round.real.sh"
    # shellcheck disable=SC2016  # the $-refs belong to the stub script being written
    printf '#!/usr/bin/env bash\nif [ "${1:-}" = judge-go ]; then printf "%%s\\n" "jTEST/GO"; exit 0; fi\nexec bash "${BASH_SOURCE[0]%%/*}/review-round.real.sh" "$@"\n' > "$t/scripts/cr/review-round.sh"
}

# 12a. judge GO + a fixed Important at the reviewed head clears, audited with the judge qid.
make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
stub_judge_go "$tmp"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp fixed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "12a judge-go clears a fixed Important at the reviewed head -> exit 0"
if marker_exists "$tmp"; then fail "12a: marker must be cleared"; else pass; fi
if grep -F ' JUDGE-GO ' "$tmp/.git/clear-cr-marker.log" | grep -qF 'source=judge:jTEST/GO'; then pass; else fail "12a: the audit must carry the JUDGE-GO line with the judge qid"; fi
if grep -F 'FIXED-UNDER-JUDGE-GO' "$tmp/.git/clear-cr-marker.log" | grep -qF 'codex-1'; then pass; else fail "12a: the audit must name the fixed finding the judge GO covered"; fi
rm -rf "$tmp"

# 12b. the same fixed Important without a judge GO still refuses (gate 4 unchanged).
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp fixed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "12b a fixed Important without judge-go still refuses -> exit 15"
if marker_exists "$tmp"; then pass; else fail "12b: marker must REMAIN"; fi
rm -rf "$tmp"

# 12c. judge GO + an unadjudicated Important still refuses.
make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
stub_judge_go "$tmp"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp "")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "12c judge-go plus an unadjudicated Important still refuses -> exit 15"
if marker_exists "$tmp"; then pass; else fail "12c: marker must REMAIN"; fi
rm -rf "$tmp"

# 12d. judge GO + an agreed (still open) Important still refuses: only fixed is accepted.
make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
stub_judge_go "$tmp"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp agreed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "12d judge-go plus an agreed-not-fixed Important still refuses -> exit 15"
rm -rf "$tmp"

# 12e. a test-only trivial descendant is not the judge-go path: a fixed Important
# at the reviewed head still refuses there.
make_repo || exit 1
review_b "$tmp" scripts/cr/test-x.sh "echo renamed"
stub_judge_go "$tmp"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp fixed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "12e trivial-descendant plus a fixed Important still refuses -> exit 15"
rm -rf "$tmp"

# 12f. the live shape (PR 3342): the Important was raised at the reviewed head R,
# fixed in a descendant F of R, and the GO is signed at a later tip T. F is an
# ancestor of T and was never reviewed; the gates still run at R.
make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
fix_sha="$B"
printf '%s\n' "echo after the fix" >> "$tmp/f.txt"
git -C "$tmp" commit -qam "fix: later" >/dev/null 2>&1
git -C "$tmp" push -q origin feat/x >/dev/null 2>&1
T=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
if [ "$T" != "$fix_sha" ] && git -C "$tmp" merge-base --is-ancestor "$fix_sha" "$T" && git -C "$tmp" merge-base --is-ancestor "$sha" "$fix_sha"; then pass; else fail "12f: fixture must be reviewed head, then fix, then tip"; fi
write_marker "$tmp" "$T"
stub_judge_go "$tmp"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp fixed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "12f judge-go at a tip past the fix commit clears a fixed Important -> exit 0"
if marker_exists "$tmp"; then fail "12f: marker must be cleared"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" scripts/cr/test-x.sh "echo renamed"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(printf '{"kind":"judge-go","ts":"2026-11-29T00:00:00Z","branch":"feat/x","head":"%s","status":"ok","source":"judge:jTEST/GO"}' "$B")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "12g a judge-go row at the tip recorded first does not stop the trivial-descendant clear -> exit 0"
if marker_exists "$tmp"; then fail "12g: marker must be cleared"; else pass; fi
rm -rf "$tmp"

# 13a-13j. --check-findings --tip <sha> [--assume-go] <branch> is the GO-time read of
# gates 4 and 4b. It runs the merge's own ledger verdict at the head the merge would gate on, and writes
# nothing (no marker, no ledger row, no audit line). --assume-go reads the head the merge gates on once
# the chief's GO exists: judge-go counts as accepted, so the gates run at the recorded round head with a
# `fixed` verdict passing. The PR 4611 shape: an Important raised at the reviewed head A, never ruled,
# a non-test delta B on top; the merge refused it at gate 4 (exit 15) after ready-check had passed.
# 13a. the 4611 shape: refused under the assumed GO, as the merge refuses it once the GO is written.
make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp "")"
run_clear "$tmp" 15 "13a an unruled Important at the reviewed head refuses under the assumed GO -> exit 15" --check-findings --tip "$B" --assume-go feat/x
if grepq "$LAST_CLEAR_OUT" -F 'codex-1'; then pass; else fail "13a: the refusal must name the finding: $LAST_CLEAR_OUT"; fi
# Without the assumed GO the tip is judged on its own rows, as the merge does before a GO exists.
run_clear "$tmp" 0 "13a2 the same ledger without the assumed GO reads the tip's own rows -> exit 0" --check-findings --tip "$B" feat/x
rm -rf "$tmp"

# 13b. control: the same finding ruled disproved passes under the assumed GO.
make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp disproved)"
run_clear "$tmp" 0 "13b a disproved Important passes under the assumed GO -> exit 0" --check-findings --tip "$B" --assume-go feat/x
# control: a TRACKED deferral (ticket key and reason) passes, a bare one blocks.
write_ledger "$tmp" "$(avail_ok "$sha")" "$(printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-1","severity":"imp","file":"a.sh","line":1,"verdict":"deferred","deferred_to":"%s","reason":"out of scope"}' "$sha" "${_TK}1")"
run_clear "$tmp" 0 "13b2 a tracked deferral passes under the assumed GO -> exit 0" --check-findings --tip "$B" --assume-go feat/x
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp deferred)"
run_clear "$tmp" 15 "13b3 a bare deferral still blocks under the assumed GO -> exit 15" --check-findings --tip "$B" --assume-go feat/x
rm -rf "$tmp"

# 13c. `fixed` passes only under the GO: gate 4's own rule, shared with the merge.
make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp fixed)"
run_clear "$tmp" 0 "13c a fixed Important at the reviewed head passes under the assumed GO -> exit 0" --check-findings --tip "$B" --assume-go feat/x
rm -rf "$tmp"
make_repo || exit 1
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp fixed)"
run_clear "$tmp" 15 "13c2 a fixed Important at the tip itself, with no judge GO, refuses -> exit 15" --check-findings --tip "$sha" feat/x
rm -rf "$tmp"

# 13d. gate 4b: a finding with no verdict at the head, any severity, is refused.
make_repo || exit 1
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" sug "")"
run_clear "$tmp" 14 "13d an unadjudicated suggestion refuses -> exit 14" --check-findings --tip "$sha" feat/x
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" sug agreed)"
run_clear "$tmp" 0 "13d2 a suggestion with a verdict passes -> exit 0" --check-findings --tip "$sha" feat/x
printf '%s\n' 'not json' >> "$tmp/.git/cr-critic-scores.jsonl"
run_clear "$tmp" 14 "13d3 a malformed ledger line refuses (an unknown verdict is not a clean one) -> exit 14" --check-findings --tip "$sha" feat/x
rm -rf "$tmp"

# 13e. the trivial-descendant shape: a test-only delta is gated strictly at the reviewed head, no GO needed.
make_repo || exit 1
review_b "$tmp" scripts/cr/test-x.sh "echo renamed"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" crit "")"
run_clear "$tmp" 15 "13e a blocking finding at the reviewed head of a test-only delta refuses -> exit 15" --check-findings --tip "$B" feat/x
rm -rf "$tmp"

# 13f. read-only: the ledger, the marker, the audit log and the round state are untouched.
make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp "")"
before=$(cksum < "$tmp/.git/cr-critic-scores.jsonl")
run_clear "$tmp" 15 "13f the read-only run refuses the 4611 shape -> exit 15" --check-findings --tip "$B" --assume-go feat/x
after=$(cksum < "$tmp/.git/cr-critic-scores.jsonl")
if [ "$before" = "$after" ]; then pass; else fail "13f: the ledger must be byte-identical after a check"; fi
if marker_exists "$tmp"; then pass; else fail "13f: the marker must remain"; fi
if [ ! -e "$tmp/.git/clear-cr-marker.log" ]; then pass; else fail "13f: a check must write no audit line"; fi
rm -rf "$tmp"

# 13g. usage: the mode needs --tip, and --tip / --assume-go need the mode.
make_repo || exit 1
write_ledger "$tmp" "$(avail_ok "$sha")"
run_clear "$tmp" 10 "13g --check-findings without --tip is a usage error -> exit 10" --check-findings feat/x
run_clear "$tmp" 10 "13g2 --tip without --check-findings is a usage error -> exit 10" --tip "$sha" feat/x
run_clear "$tmp" 10 "13g3 --assume-go without --check-findings is a usage error -> exit 10" --assume-go feat/x
run_clear "$tmp" 10 "13g4 --check-findings with --dry-run is a usage error -> exit 10" --check-findings --tip "$sha" --dry-run feat/x
run_clear "$tmp" 10 "13g5 a short --tip is a usage error -> exit 10" --check-findings --tip "${sha:0:12}" feat/x
run_clear "$tmp" 0 "13g6 a head this repository does not hold is read in the ledger by name when the branch has no round head -> exit 0" --check-findings --tip 0000000000000000000000000000000000000000 feat/x
mkdir -p "$tmp/.git/cr-review-rounds/feat"
printf '%s\n' "$sha" > "$tmp/.git/cr-review-rounds/feat/x.head"
run_clear "$tmp" 12 "13g7 the same head with a recorded round head refuses (the review head cannot be chosen) -> exit 12" --check-findings --tip 0000000000000000000000000000000000000000 feat/x
run_clear "$tmp" 0 "13g8 a clean ledger passes -> exit 0" --check-findings --tip "$sha" feat/x
rm -rf "$tmp"

# 13h. parity: the same 4611 ledger through the real merge-time clear (a judge GO at the tip, the marker
# present) and through the GO-time check gives the same verdict, and so does the ruled control.
make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
stub_judge_go "$tmp"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp "")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "13h the merge-time clear refuses the 4611 shape -> exit 15"
run_clear "$tmp" 15 "13h2 the GO-time check refuses the same ledger -> exit 15" --check-findings --tip "$B" --assume-go feat/x
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp disproved)"
run_clear "$tmp" 0 "13h3 the GO-time check passes the ruled ledger -> exit 0" --check-findings --tip "$B" --assume-go feat/x
run_clear "$tmp" 0 "13h4 the merge-time clear passes the ruled ledger -> exit 0"
rm -rf "$tmp"

# 13i. gate 4c at GO time: a finding left unadjudicated at an EARLIER round head A, with a clean tip B
# (its own ok row, no rows of its own), passes gates 4 and 4b and is refused by the merge at gate 4c. The check reads that
# verdict from review-round.sh promote --check: same still-open line as the merge-time clear, ledger byte-identical.
# Gate 4c reads only rows stamped with the branch (review-round.sh promote), unlike gates 4 and 4b.
bfinding() { printf '{"kind":"finding","branch":"feat/x","head":"%s","model":"codex","finding_id":"codex-1","severity":"%s","file":"a.sh","line":1,"verdict":"%s"}' "$1" "$2" "$3"; }
make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(avail_ok "$B")" "$(bfinding "$sha" imp "")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
before=$(cksum < "$tmp/.git/cr-critic-scores.jsonl"); lines_before=$(wc -l < "$tmp/.git/cr-critic-scores.jsonl")
run_clear "$tmp" 14 "13i the GO-time check refuses what gate 4c refuses -> exit 14" --check-findings --tip "$B" feat/x
check_out="$LAST_CLEAR_OUT"
if [ "$(cksum < "$tmp/.git/cr-critic-scores.jsonl")" = "$before" ] && [ "$(wc -l < "$tmp/.git/cr-critic-scores.jsonl")" = "$lines_before" ]; then pass; else fail "13i: the check must leave the ledger byte-identical with no new line"; fi
if [ ! -e "$tmp/.git/clear-cr-marker.log" ]; then pass; else fail "13i: a check must write no audit line"; fi
run_clear "$tmp" 14 "13i3 the merge-time clear refuses the same ledger at gate 4c -> exit 14"
merge_out="$LAST_CLEAR_OUT"
check_line=$(printf '%s\n' "$check_out" | grep -F 'still-open codex-1@' || true)
merge_line=$(printf '%s\n' "$merge_out" | grep -F 'still-open codex-1@' || true)
if [ -n "$check_line" ] && [ "$check_line" = "$merge_line" ]; then pass; else fail "13i: one verdict - the reason line must be the same (check: '$check_line' merge: '$merge_line')"; fi
rm -rf "$tmp"
# 13i4. control: the same finding ruled disproved is accepted by gate 4c, and the check exits 0 with the ledger untouched.
make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(avail_ok "$B")" "$(bfinding "$sha" imp disproved)"
before=$(cksum < "$tmp/.git/cr-critic-scores.jsonl")
run_clear "$tmp" 0 "13i4 a ruled finding at the earlier head passes the GO-time check -> exit 0" --check-findings --tip "$B" feat/x
run_clear "$tmp" 0 "13i5 and under the assumed GO -> exit 0" --check-findings --tip "$B" --assume-go feat/x
if [ "$(cksum < "$tmp/.git/cr-critic-scores.jsonl")" = "$before" ]; then pass; else fail "13i4: the check must leave the ledger byte-identical"; fi
rm -rf "$tmp"

make_repo || exit 1
write_ledger "$tmp" "$(avail_ok "$sha")"
_real_node="$(command -v node)"
printf '#!/usr/bin/env bash\nprintf "start\\n" >> "%s/node.count"\nexec "%s" "$@"\n' "$tmp" "$_real_node" > "$tmp/bin/node"
chmod +x "$tmp/bin/node"
: > "$tmp/node.count"
run_clear "$tmp" 0 "13k --check-findings on a tip this repository does not hold exits 0" --check-findings --tip 0000000000000000000000000000000000000001 feat/x
_k_starts=$(wc -l < "$tmp/node.count")
if [ "$((_k_starts + 0))" -eq 3 ]; then pass; else fail "13k: --check-findings must start node 3 times (panel read, ledger reader, one field read), got $_k_starts"; fi
rm -rf "$tmp"

_ref_verdict_js() {
    case "$1" in
        responders) _js='()=>console.log(String(JSON.parse(s).responders))' ;;
        non_claude_responders) _js='()=>console.log(String(JSON.parse(s).nonClaudeResponders))' ;;
        other_family_responders) _js='()=>console.log(String(JSON.parse(s).otherFamilyResponders))' ;;
        blocking) _js='()=>console.log(JSON.parse(s).blocking.join(" "))' ;;
        malformed) _js='()=>console.log(String(JSON.parse(s).malformed))' ;;
        deferred) _js='()=>console.log((JSON.parse(s).deferred||[]).join(" "))' ;;
        fixed_under_go) _js='()=>console.log((JSON.parse(s).fixedUnderGo||[]).join(" "))' ;;
        applied_amends) _js='()=>console.log((JSON.parse(s).applied||[]).join(" "))' ;;
        unadjudicated_count) _js='()=>console.log(String((JSON.parse(s).unadjudicated||[]).length))' ;;
        missing_sweep) _js='()=>{const m=JSON.parse(s).missingSweep;if(Array.isArray(m))console.log("ok "+m.join(" "));}' ;;
        certify_refused) _js='()=>{const c=JSON.parse(s).certifyRefused;if(typeof c==="boolean")console.log(c?"1":"0");}' ;;
        floor_fallback_eligible) _js='()=>console.log(String(JSON.parse(s).floorFallbackEligible?1:0))' ;;
        exhausted_lanes) _js='()=>console.log((JSON.parse(s).exhaustedLanes||[]).join(" "))' ;;
    esac
}
_ref_field() {
    { _ref_val="$(printf '%s' "$2" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",'"$1"')' 2>/dev/null)"; } 2>/dev/null
}
_13l_names="responders non_claude_responders other_family_responders blocking malformed deferred fixed_under_go applied_amends unadjudicated_count missing_sweep certify_refused floor_fallback_eligible exhausted_lanes"
_13l_docs=(
    '{"responders":0,"nonClaudeResponders":false,"otherFamilyResponders":"a=b","malformed":"-n","deferred":["x\ny","z\n\n"],"fixedUnderGo":["a\u0000b"],"applied":[" lead","trail "],"unadjudicated":[1,2],"missingSweep":"str","certifyRefused":5,"floorFallbackEligible":false,"exhaustedLanes":["--flag","a=b"]}'
    '{"responders":" 3 ","nonClaudeResponders":"\n","otherFamilyResponders":2,"blocking":["-x","a=b"],"malformed":0,"deferred":[],"fixedUnderGo":["f\n"],"applied":[],"unadjudicated":[],"missingSweep":["m1\n","m2"],"certifyRefused":true,"floorFallbackEligible":1,"exhaustedLanes":[]}'
    '{"blocking":[],"missingSweep":[],"certifyRefused":false,"floorFallbackEligible":null,"malformed":"  ","responders":"\n\n"}'
    '{"blocking":"str","deferred":"str","unadjudicated":"str"}'
    '{}'
    'null'
    'not json'
)
make_repo || exit 1
unset -f _cr_fields_verdict
sed -n '/^_cr_fields_verdict() {$/,/^}$/p' "$CLEAR" > "$tmp/cr-fields.sh"
# shellcheck disable=SC1091
. "$tmp/cr-fields.sh"
if ! declare -F _cr_fields_verdict >/dev/null; then
    fail "13l: no _cr_fields_verdict function in clear-review-marker.sh (nothing to extract)"
else
    _13l_i=0
    for _13l_doc in "${_13l_docs[@]}"; do
        _13l_i=$((_13l_i + 1))
        _cr_fields_verdict <<<"$_13l_doc"
        _13l_bad=""
        for _13l_n in $_13l_names; do
            _ref_verdict_js "$_13l_n"
            _ref_field "$_js" "$_13l_doc"
            _13l_v="F_$_13l_n"; _13l_got="${!_13l_v}"
            if [ "$_13l_got" != "$_ref_val" ]; then
                _13l_bad="$_13l_bad $_13l_n(got '$_13l_got', want '$_ref_val')"
            fi
        done
        if [ -z "$_13l_bad" ]; then pass; else fail "13l document $_13l_i: variables differ from the per-field snippets:$_13l_bad"; fi
    done
fi
rm -rf "$tmp"

mf_case() {
    make_repo || exit 1
    git -C "$tmp" commit -qm "scaffold" >/dev/null 2>&1
    git -C "$tmp" branch -f main feat/x
    mkdir -p "$tmp/src" && printf '# keep the lock order stable\necho a\n' > "$tmp/src/a.sh"
    git -C "$tmp" add src/a.sh && git -C "$tmp" commit -qm "A: reviewed head" -- src/a.sh
    sha=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    git -C "$tmp" checkout -q main
    mkdir -p "$tmp/src" && printf '# main keeps its own reason\necho m\n' > "$tmp/src/m.sh"
    git -C "$tmp" add src/m.sh && git -C "$tmp" commit -qm "main: m" -- src/m.sh
    git -C "$tmp" checkout -q feat/x
    git -C "$tmp" merge -q --no-ff --no-edit main >/dev/null 2>&1 || fail "mf_case: merge-forward"
    if [ -n "${1:-}" ]; then
        printf '%b' "$1" > "$tmp/src/b.sh"
        git -C "$tmp" add src/b.sh && git -C "$tmp" commit -qm "branch: b" -- src/b.sh
    fi
    git -C "$tmp" push -q origin feat/x >/dev/null 2>&1
    B=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    write_marker "$tmp" "$B" full "" "" "$_cm_ts"
    mkdir -p "$tmp/.git/cr-review-rounds/feat"
    printf '%s\n' "$sha" > "$tmp/.git/cr-review-rounds/feat/x.head"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
}
CM_ANCHOR_SELF=1

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(avail_ok "$B")" "$(_cm_row feat/x "$sha" ok 1)"
run_clear "$tmp" 0 "14a a comments row at A covers B when A..B only merges main's commented lines -> exit 0"
rm -rf "$tmp"

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)"
run_clear "$tmp" 0 "14b a clean merge-forward tip with no rows of its own is gated at the reviewed head -> exit 0"
if grep -F "\"head\":\"$B\"" "$tmp/.git/cr-critic-scores.jsonl" | grep -qF "trivial-descendant of reviewed head $sha"; then pass; else fail "14b: the cleared tip must carry a row naming the reviewed head"; fi
rm -rf "$tmp"

mf_case '# a branch reason\necho b\n'
write_ledger "$tmp" "$(avail_ok "$sha")" "$(avail_ok "$B")" "$(_cm_row feat/x "$sha" ok 1)"
run_clear "$tmp" 14 "14c a branch-authored comment beside a merge-forward still needs its review -> exit 14"
cm_reason missing-comment-review "branch comment after a merge-forward"
rm -rf "$tmp"

mf_case 'echo b\n'
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)"
run_clear "$tmp" 14 "14d a branch-authored change beside a merge-forward is not carried -> exit 14"
_14d_rc=0; grep -qF "\"head\":\"$B\"" "$tmp/.git/cr-critic-scores.jsonl" || _14d_rc=$?
if [ "$_14d_rc" -eq 1 ]; then pass; else fail "14d: a refused tip must get no ledger row (grep rc=$_14d_rc)"; fi
rm -rf "$tmp"

_disp_row() { printf '{"kind":"amend","ts":"2026-12-01T10:31:00Z","branch":"feat/x","target_head":"%s","finding_id":"cr-drift-0123456789ab","artifact":"diff","perspective":"off","set":{"disposition":"%s"},"reason":"disposition recorded by chief","source":"chief","attest":[],"pr":1,"head":"%s","mac":"00"}' "$1" "$2" "$3"; }

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)" "$(_disp_row "$sha" "drift:disproved" "$B")"
run_clear "$tmp" 0 "14e a chief drift ruling at a clean merge-forward tip keeps the carry -> exit 0"
_14e_rows=$(grep -F "\"head\":\"$B\"" "$tmp/.git/cr-critic-scores.jsonl")
if grep -qF "trivial-descendant of reviewed head $sha" <<<"$_14e_rows"; then pass; else fail "14e: the cleared tip must carry a row naming the reviewed head"; fi
rm -rf "$tmp"

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)" "$(_disp_row "$sha" "fix-here" "$B")"
run_clear "$tmp" 0 "14f a chief fix-here record at a clean merge-forward tip keeps the carry -> exit 0"
rm -rf "$tmp"

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"f1","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "$B")"
run_clear "$tmp" 14 "14g-control a finding row at a merge-forward tip is its own review and blocks the carry -> exit 14"
rm -rf "$tmp"

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)" \
    "$(printf '{"kind":"amend","ts":"2026-12-01T10:31:00Z","branch":"feat/x","target_head":"%s","finding_id":"f1","set":{"verdict":"fixed"},"reason":"x","head":"%s"}' "$sha" "$B")"
run_clear "$tmp" 14 "14h-control a verdict amend at a merge-forward tip is not a disposition row and blocks the carry -> exit 14"
rm -rf "$tmp"

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)" \
    "$(printf '{"kind":"amend","ts":"2026-12-01T10:31:00Z","branch":"feat/x","target_head":"%s","finding_id":"f1","set":{"disposition":"fix-here","verdict":"fixed"},"reason":"x","head":"%s"}' "$sha" "$B")"
run_clear "$tmp" 14 "14i-control an amend setting a disposition and a verdict is not a pure disposition row and blocks the carry -> exit 14"
rm -rf "$tmp"

mfc_case() {
    make_repo || exit 1
    git -C "$tmp" commit -qm "scaffold" >/dev/null 2>&1
    printf 'l1\nl2\nl3\nl4\nl5\n' > "$tmp/c.txt"
    git -C "$tmp" add c.txt && git -C "$tmp" commit -qm "scaffold c" -- c.txt
    git -C "$tmp" branch -f main feat/x
    sed 's/^l2$/L2/' "$tmp/c.txt" > "$tmp/c.new" && mv "$tmp/c.new" "$tmp/c.txt"
    git -C "$tmp" commit -qam "A: reviewed head"
    sha=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    git -C "$tmp" checkout -q main
    case "$1" in
        next) sed 's/^l4$/L4/' "$tmp/c.txt" > "$tmp/c.new" && mv "$tmp/c.new" "$tmp/c.txt" && git -C "$tmp" commit -qam "main: next to the PR hunk" ;;
        own) sed 's/^l2$/L2/' "$tmp/c.txt" > "$tmp/c.new" && mv "$tmp/c.new" "$tmp/c.txt" && git -C "$tmp" commit -qam "main: the PR's own change" ;;
        rename) git -C "$tmp" mv c.txt d.txt && git -C "$tmp" commit -qm "main: rename" ;;
        pick) printf 'fix\n' > "$tmp/fix.txt" && git -C "$tmp" add fix.txt && git -C "$tmp" commit -qm "main: fix" ;;
        keep) git -C "$tmp" rm -q c.txt && git -C "$tmp" commit -qm "main: delete c" ;;
    esac
    mfc_main=$(git -C "$tmp" rev-parse main)
    git -C "$tmp" checkout -q feat/x
    [ "$1" != pick ] || git -C "$tmp" cherry-pick "$mfc_main" >/dev/null 2>&1 || fail "mfc_case: cherry-pick"
    if [ "$1" = keep ]; then
        git -C "$tmp" merge -q --no-ff --no-edit main >/dev/null 2>&1
        { git -C "$tmp" add c.txt && git -C "$tmp" commit -q --no-edit >/dev/null 2>&1; } || fail "mfc_case: keep ours"
    else
        git -C "$tmp" merge -q --no-ff --no-edit main >/dev/null 2>&1 || fail "mfc_case $1: merge"
    fi
    git -C "$tmp" push -q origin feat/x >/dev/null 2>&1
    B=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    write_marker "$tmp" "$B" full "" "" "$_cm_ts"
    mkdir -p "$tmp/.git/cr-review-rounds/feat"
    printf '%s\n' "$sha" > "$tmp/.git/cr-review-rounds/feat/x.head"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    write_ledger "$tmp" "$(avail_ok "$sha")"
}
for mfc_kind in next own rename pick keep; do
    mfc_case "$mfc_kind"
    run_clear "$tmp" 0 "10578 merge-carried-cases ($mfc_kind): the marker carries the merge of main at the reviewed head -> exit 0"
    case "$LAST_CLEAR_OUT" in *"only merges"*"cleanly into the reviewed head"*) pass ;; *) fail "10578 merge-carried-cases ($mfc_kind): the carry names the clean merge (got: $LAST_CLEAR_OUT)" ;; esac
    rm -rf "$tmp"
done
CM_ANCHOR_SELF=

legacy_gate_text() {
    printf '%s\n' "$1" | sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:?[0-9]{2})/<TS>/g'
}
for legacy_slot in codex coderabbit; do
    make_repo || exit 1
    write_marker "$tmp" "$sha"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    write_ledger "$tmp" "$(avail_reason "$sha" "$legacy_slot" ok)"
    legacy_home="$tmp/legacy-home"
    mkdir -p "$legacy_home/.config/himmel"
    printf '%064d\n' 1 > "$legacy_home/.config/himmel/go-hmac.key"
    HOME="$legacy_home" run_clear "$tmp" 0 "C4 legacy $legacy_slot, before lineage" --dry-run
    legacy_clear=$(legacy_gate_text "$LAST_CLEAR_OUT")
    HOME="$legacy_home" CR_LEDGER="$tmp/.git/cr-critic-scores.jsonl" bash "$LEDGER_APPEND" lineage \
        --branch feat/x --kind-of model --family google --model gemini-4-neon --source t3:fixture --actor launcher >/dev/null || exit 1
    HOME="$legacy_home" run_clear "$tmp" 0 "C4 legacy $legacy_slot, with lineage" --dry-run
    stamped_clear=$(legacy_gate_text "$LAST_CLEAR_OUT")
    if [ "$stamped_clear" = "$legacy_clear" ]; then
        pass
    else
        fail "C4 changed the key-unset gate output for $legacy_slot"
        printf 'before:\n%s\nafter:\n%s\n' "$legacy_clear" "$stamped_clear" >&2
    fi
    rm -rf "$tmp"
done

family_repo() {
    make_repo || return 1
    local lib="$SCRIPT_DIR/../lib" policy=""
    mkdir -p "$tmp/scripts/guardrails" "$tmp/home/.himmel" "$tmp/home/.config/himmel" || return 1
    cp "$lib/model-family.cjs" "$lib/critics-config.sh" "$lib/resolve-node.sh" "$lib/load-dotenv.sh" "$tmp/scripts/lib/" || return 1
    cp "$SCRIPT_DIR/../guardrails/lib.sh" "$tmp/scripts/guardrails/lib.sh" || return 1
    printf '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"hard"}],"standby":[{"slug":"gemini","provider":"google"}]}\n' \
        > "$tmp/scripts/cr/critics.json"
    printf '%064d\n' 1 > "$tmp/home/.config/himmel/go-hmac.key"
    [ -z "${1:-}" ] || policy="\"CR_IMPL_FAMILY_SINCE\":\"$1\""
    [ -z "${2:-}" ] || policy="$policy${policy:+,}\"CR_REQUIRE_CROSS_MODEL\":\"$2\""
    [ -z "${3:-}" ] || policy="$policy${policy:+,}\"CR_FLOOR_FALLBACK\":\"$3\""
    printf '{"policy":{%s}}\n' "$policy" > "$tmp/home/.himmel/config.json"
    write_marker "$tmp" "$sha"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
}
family_row() {
    local fam
    fam=$(node "$tmp/scripts/lib/model-family.cjs" family "$4" 2>/dev/null) || fam=unknown
    HOME="$tmp/home" CR_LEDGER="$tmp/.git/cr-critic-scores.jsonl" bash "$tmp/scripts/cr/ledger-append.sh" lineage \
        --branch feat/x --kind-of "$1" --family "$fam" --model "$4" --source "$2" --actor "$3" >/dev/null \
        || fail "family_row $1 $2 $4 did not append"
}
family_stamp() { family_row model "$1" launcher "$2"; }
family_void() { family_row void "$1" chief "$2"; }
family_slot() { printf '{"kind":"avail","head":"%s","model":"%s","status":"ok","responding_model":"%s"}' "$sha" "$1" "$2"; }
family_clear() { local t="$1"; shift; HOME="$t/home" run_clear "$t" "$@"; }
family_refuses() {
    family_clear "$1" 14 "$2"
    if marker_exists "$1" && grepq "$LAST_CLEAR_OUT" -F "$3"; then pass; else fail "$2: marker must remain with [$3]"; fi
}
family_clears() {
    family_clear "$1" 0 "$2"
    if marker_exists "$1"; then fail "$2: marker should be gone"; elif grepq "$LAST_CLEAR_OUT" -F "$3"; then pass; else fail "$2: output lacks [$3]"; fi
}
gate_text() {
    printf '%s\n' "$1" | sed -E "s/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:?[0-9]{2})/<TS>/g; s#$tmp#<TMP>#g; s/$sha/<SHA>/g; s/${sha:0:8}/<SHA8>/g"
}
golden_check() {
    local name="$1" want="$2" got
    got=$(gate_text "$LAST_CLEAR_OUT")
    if [ "$got" = "$want" ]; then pass; else fail "$name differs from the base text"; printf 'want:\n%s\ngot:\n%s\n' "$want" "$got" >&2; fi
}
golden_for() {
    local cleared='<TS> clear-cr-marker CLEARED branch=feat/x sha=<SHA> responders=1
clear-cr-marker: CR clean — marker cleared for feat/x (<SHA8>). Safe to gh pr create.'
    case "$1" in
        codex|coderabbit) printf '%s' "$cleared" ;;
        hermes-refused) printf '%s' "clear-cr-marker: implementer family 'hermes' is recorded for feat/x but no 'avail ... ok' responder of another family exists at <SHA8> — run a cross-family critic (hermes/codex work routes to a Claude critic), then re-run.
<TS> clear-cr-marker REFUSED reason=no-cross-family branch=feat/x sha=<SHA> impl_family=hermes responders=1" ;;
        hermes-codex) printf '%s' '<TS> clear-cr-marker CLEARED branch=feat/x sha=<SHA> responders=1
clear-cr-marker: CR clean — marker cleared for feat/x (<SHA8>). Safe to gh pr create.' ;;
    esac
}

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gemini-4-carbon)"
family_stamp t3:fixture gemini-4-neon
family_refuses "$tmp" "C1 google author, google responder" "reason=no-cross-model author=google"
rm -rf "$tmp"

for flag in 1 ""; do
    family_repo 2020-01-01 "$flag" || exit 1
    write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)"
    family_stamp t3:fixture gpt-6.2-sol
    family_clears "$tmp" "C2 openai author, gemini slot responder (flag=${flag:-unset})" "responder=google"
    rm -rf "$tmp"
done

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
family_stamp t3:fixture gpt-6.2-sol
family_refuses "$tmp" "C3 openai author, openai responder" "reason=no-cross-model author=openai"
rm -rf "$tmp"

for slot in codex coderabbit; do
    family_repo "" || exit 1
    write_ledger "$tmp" "$(avail_reason "$sha" "$slot" ok)"
    family_stamp t3:fixture gemini-4-neon
    family_clear "$tmp" 0 "C4 key unset, google lineage, $slot-only head"
    if marker_exists "$tmp"; then fail "C4 $slot-only head: marker should be gone"; else pass; fi
    golden_check "C4 $slot-only head" "$(golden_for "$slot")"
    rm -rf "$tmp"
done

family_set() { HOME="$tmp/home" bash "$tmp/scripts/cr/set-impl-family.sh" "$@" --worktree "$tmp" >/dev/null 2>&1; }
family_positional() { (cd "$tmp" && HOME="$tmp/home" bash "$tmp/scripts/cr/set-impl-family.sh" "$1" feat/x); }
forge_last() {
    sed -E "\$ s/\"actor\":\"[a-z]+\"/\"actor\":\"$1\"/" "$tmp/.git/cr-critic-scores.jsonl" > "$tmp/forged.jsonl" \
        && mv "$tmp/forged.jsonl" "$tmp/.git/cr-critic-scores.jsonl"
}

family_repo 2020-01-01 || exit 1
git -C "$tmp" push -q origin main
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_refuses "$tmp" "C5 key before the merge-base, no lineage" "reason=no-impl-family"
if grepq "$LAST_CLEAR_OUT" -F -- "--author none"; then pass; else fail "C5 refusal must name the chief act"; fi
rm -rf "$tmp"

family_repo 2099-12-31 || exit 1
git -C "$tmp" push -q origin main
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_positional hermes || fail "C5 old unstamped branch must accept an unmapped positional family"
if [ -f "$tmp/.git/cr-impl-family/feat/x" ] && grep -Fxq hermes "$tmp/.git/cr-impl-family/feat/x"; then
    pass
else
    fail "C5 old unstamped branch must retain the legacy family record"
fi
family_clear "$tmp" 0 "C5 key after the merge-base, no lineage"
if grepq "$LAST_CLEAR_OUT" -F "mode=family"; then fail "C5 a legacy branch must not clear in family mode"; else pass; fi
rm -rf "$tmp"

family_repo 2020-01-01 || exit 1
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_refuses "$tmp" "C5 no origin default branch" "reason=cut-date-unknown"
rm -rf "$tmp"

family_repo 2026-12-1 || exit 1
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_refuses "$tmp" "C5 malformed key" "reason=cutover-key-invalid"
rm -rf "$tmp"

family_repo 2030-01-01 || exit 1
git -C "$tmp" push -q origin main
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_clear "$tmp" 0 "C5c legacy branch before the merge-forward" --dry-run
git -C "$tmp" checkout -q main
GIT_AUTHOR_DATE=2031-01-01T00:00:00Z GIT_COMMITTER_DATE=2031-01-01T00:00:00Z git -C "$tmp" commit -q --allow-empty -m later
git -C "$tmp" push -q origin main
git -C "$tmp" checkout -q feat/x
git -C "$tmp" merge -q --no-edit main
git -C "$tmp" push -q origin feat/x
sha=$(git -C "$tmp" rev-parse HEAD)
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_refuses "$tmp" "C5c merged-forward past the key" "reason=no-impl-family"
rm -rf "$tmp"

for c6 in codex floor gemini; do
    family_repo 2020-01-01 1 || exit 1
    case "$c6" in
        codex) write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)" ;;
        floor) write_ledger "$tmp" "$(avail_ok_floor "$sha")" ;;
        gemini) write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)" ;;
    esac
    family_stamp t3:a claude-opus-5-5
    family_stamp t3:b gpt-6.2-sol
    if [ "$c6" = gemini ]; then
        family_clears "$tmp" "C6 anthropic and openai authors, gemini slot" "responder=google"
    else
        family_refuses "$tmp" "C6 anthropic and openai authors, $c6 only" "reason=no-cross-model author=anthropic,openai"
    fi
    rm -rf "$tmp"
done

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)"
family_stamp t3:good gpt-6.2-sol
family_stamp t3:forged claude-opus-5-5
forge_last chief2
family_refuses "$tmp" "C7 forged row beside a valid one" "reason=impl-family-unverified"
family_void t3:forged claude-opus-5-5
family_clears "$tmp" "C7 a void of the forged source and model releases the branch" "responder=google"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)"
family_stamp t3:forged gpt-6.2-sol
forge_last chief2
family_refuses "$tmp" "C7 a forged row alone holds the branch" "reason=impl-family-unverified"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)"
family_stamp t3:good gpt-6.2-sol
family_stamp t3:forged claude-opus-5-5
forge_last chief2
family_void t3:forged claude-opus-5-5
forge_last sweep
family_refuses "$tmp" "C7b a void whose mac fails retires nothing" "reason=impl-family-unverified"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
rc=0; family_set --model auto --source t3:x --actor launcher || rc=$?
if [ "$rc" -eq 10 ]; then pass; else fail "C8 --model auto must exit 10, got $rc"; fi
family_refuses "$tmp" "C8 an unknown author model" "reason=impl-family-unknown"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
ledger_file="$tmp/.git/cr-critic-scores.jsonl"
family_set --model gemini-4-neon --source t3:x --actor launcher || fail "C8 initial writer call must succeed"
rc=0; family_set --model auto --source t3:x --actor launcher || rc=$?
[ "$rc" -eq 10 ] || fail "C8 intervening unknown model must exit 10, got $rc"
earlier_rows=$(grep '"kind":"lineage"' "$ledger_file")
family_set --model gemini-4-neon --source t3:x --actor launcher || fail "C8 replacement writer call must succeed"
family_set --model gemini-4-neon --source t3:x --actor launcher || fail "C8 repeated writer call must succeed"
if [ "$(grep -c '"kind":"lineage"' "$ledger_file")" -eq 3 ]; then pass; else fail "C8 Y, auto, Y must leave three rows and a repeat none"; fi
if [ "$(grep '"kind":"lineage"' "$ledger_file" | head -n 2)" = "$earlier_rows" ]; then pass; else fail "C8 earlier rows must stay byte-identical"; fi
family_clears "$tmp" "C8 Y, auto, Y clears" "responder=openai"
rm -rf "$tmp"

for author in claude-opus-5-5 gpt-6.2-sol; do
    family_repo 2020-01-01 1 claude-only || exit 1
    write_floor_artifact "$tmp" "$sha"
    write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable quota-5h)"
    family_stamp t3:x "$author"
    if [ "$author" = claude-opus-5-5 ]; then
        family_clears "$tmp" "C9 anthropic author, codex quota, valid floor" "responder=floor"
    else
        family_refuses "$tmp" "C9 openai author, same fixture" "reason=no-cross-family"
    fi
    rm -rf "$tmp"
done

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" \
    '{"kind":"avail","head":"'"$sha"'","model":"claude","status":"ok","responding_model":"claude-opus-5-5"}' \
    '{"kind":"avail","head":"'"$sha"'","model":"claude","status":"ok","responding_model":"claude-opus-5-5","detail":"trivial-descendant of reviewed head '"$sha"' (carried by clear-cr-marker)"}'
family_stamp t3:x gpt-6.2-sol
family_refuses "$tmp" "C10 openai author, worker claude ok and a carry row" "reason=no-cross-model author=openai"
rm -rf "$tmp"

family_repo "" || exit 1
family_positional hermes || fail "C11 key unset must accept the legacy positional family"
write_ledger "$tmp" "$(avail_reason "$sha" hermes-x ok)"
family_clear "$tmp" 14 "C11 key unset, hermes record, hermes-x responder"
golden_check "C11 hermes-x refusal" "$(golden_for hermes-refused)"
rm -rf "$tmp"

family_repo "" || exit 1
write_impl_family "$tmp" hermes
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_clear "$tmp" 0 "C11 key unset, hermes record, codex responder"
golden_check "C11 codex clear" "$(golden_for hermes-codex)"
rm -rf "$tmp"

family_repo 2020-01-01 1 claude-only || exit 1
write_floor_artifact "$tmp" "$sha" "" unsigned
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable quota-5h)"
family_stamp t3:x claude-opus-5-5
family_refuses "$tmp" "C12a anthropic author, floor without provenance" "no valid provenance"
rm -rf "$tmp"

family_repo 2020-01-01 1 claude-only || exit 1
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable quota-5h)"
family_stamp t3:x gpt-6.2-sol
family_refuses "$tmp" "C12b openai author, floor with provenance" "reason=no-cross-family"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
family_set --author none --source t3:x --actor chief || fail "C13 author-none writer call must succeed"
family_clears "$tmp" "C13 --author none and a codex slot row" "author=none"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
family_stamp t3:x gpt-6.2-sol
family_stamp t3:x gemini-4-neon
family_void t3:x gemini-4-neon
family_refuses "$tmp" "C13 a void of the google model leaves openai" "reason=no-cross-model author=openai"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
family_stamp t3:x gpt-6.2-sol
family_void t3:x gpt-6.2-sol
family_refuses "$tmp" "C13b a void alone leaves no author" "reason=no-impl-family"
family_stamp t3:x gpt-6.2-sol
family_refuses "$tmp" "C13b a re-stamp after the void counts" "reason=no-cross-model author=openai"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gemini-4-neon)" "$(family_slot codex gpt-6.2-sol)"
family_stamp t3:x gpt-6.2-sol
family_refuses "$tmp" "the latest slot response replaces earlier acceptance" "reason=no-cross-model author=openai"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
family_positional codex || fail "C14 key set must accept a mapped positional family"
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
family_stamp t3:x claude-opus-5-5
family_refuses "$tmp" "C14 record codex plus lineage anthropic" "reason=no-cross-model author=anthropic,openai"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
family_stamp t3:x claude-opus-5-5
rc=0
family_positional hermes || rc=$?
if [ "$rc" -eq 10 ] && [ ! -e "$tmp/.git/cr-impl-family/feat/x" ]; then
    pass
else
    fail "an unmapped positional family must exit 10 without writing after cutover, got $rc"
fi
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
rm "$tmp/scripts/lib/model-family.cjs"
family_refuses "$tmp" "C15 key set, module missing" "reason=family-module"
rm -rf "$tmp"

family_repo "" || exit 1
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
rm "$tmp/scripts/lib/model-family.cjs"
family_clear "$tmp" 0 "C15 key unset, module missing"
golden_check "C15 key unset" "$(golden_for codex)"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot gemini-advisory gemini-4-carbon)"
family_stamp t3:x gpt-6.2-sol
family_refuses "$tmp" "C16 cross-family responder from a non-slot row" "reason=no-cross-model author=openai"
rm -rf "$tmp"

echo
echo "clear-cr-marker: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
