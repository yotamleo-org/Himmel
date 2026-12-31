#!/usr/bin/env bash
# Smoke suite for scripts/hooks/chief-compact-reinject.sh:
# a chief session gets its `## Live state` + `## Compact instructions`
# re-injected verbatim on SessionStart:compact; every other session gets
# NOTHING — that negative case is the one that matters most, since this hook
# fires on every compaction fleet-wide.
#
# PLATFORM GUARD: bash 3.2-safe, and Linux-only for the
# session-resolution cases (session-name.sh has no /proc on other
# platforms; the HIMMEL_CONSOLE_DOC path it exercises is platform-neutral).
set -uo pipefail
KP=HIMMEL
kp=$(printf %s "$KP" | tr "[:upper:]" "[:lower:]")

HOOKS="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOKS/chief-compact-reinject.sh"
[ -f "$HOOK" ] || { echo "hook not found: $HOOK" >&2; exit 1; }

# shellcheck source=scripts/lib/sha256-bin.sh
. "$HOOKS/../lib/sha256-bin.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/chief-compact-reinject-test.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

mk_chief_doc() {
    cat > "$1" <<'DOC'
# Some Chief

## Live state

workers: `N1:nonce-abc:lock-tok-1:1234`, `N2:nonce-def:lock-tok-2:5678`
queue: N1
last GO: `#780:21b77d1`
acked: none

## Compact instructions

Carry the queue and last GO forward verbatim.

## Results

- LIVE 09:00
DOC
}

CMDLINE_SC="$TMP/cmdline-some-chief"
printf 'claude\0-n\0some-chief\0' > "$CMDLINE_SC"
sc_env() { env CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_SC" "$@"; }

echo "== chief doc via HIMMEL_CONSOLE_DOC (own name matches) -> emits Live state + Compact instructions + COMPACTED line =="
DOC1="$TMP/some-chief.md"
mk_chief_doc "$DOC1"
out="$(sc_env env HIMMEL_CONSOLE_DOC="$DOC1" bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "exits 0"; else bad "expected rc 0, got $rc"; fi
case "$out" in
    *'## Live state'*) ok "output contains Live state heading" ;;
    *) bad "output missing '## Live state' - got: $out" ;;
esac
# shellcheck disable=SC2016  # backtick worker span, literal fixture text
case "$out" in
    *'workers: `N1:nonce-abc:lock-tok-1:1234`'*) ok "output contains the workers: line verbatim" ;;
    *) bad "output missing verbatim workers: line - got: $out" ;;
esac
case "$out" in
    *'## Compact instructions'*'Carry the queue and last GO forward verbatim.'*) ok "output contains Compact instructions verbatim" ;;
    *) bad "output missing Compact instructions body - got: $out" ;;
esac
case "$out" in
    *'COMPACTED'*'Live state above'*) ok "output names the COMPACTED bullet" ;;
    *) bad "output missing the COMPACTED instruction line - got: $out" ;;
esac
case "$out" in
    *'## Results'*) bad "output leaked past Live state's own section boundary into ## Results" ;;
    *) ok "output does not leak the doc's ## Results section" ;;
esac

echo "== a ### subheading appended after ## Live state is NOT re-injected (only ## boundaries end a section) =="
DOC1B="$TMP/some-chief.md"
# shellcheck disable=SC2016  # backtick worker span, literal fixture text
printf '%s\n' "# Some Chief" "" "## Live state" "" \
    'workers: `N1:nonce-abc:lock-tok-1:1234`' "" \
    "### MILESTONE 1 -- appended after Live state, must not leak" "" \
    "## Results" "" "- LIVE 09:00" > "$DOC1B"
out="$(sc_env env HIMMEL_CONSOLE_DOC="$DOC1B" bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "milestone-after-Live-state doc still exits 0"; else bad "expected rc 0, got $rc"; fi
case "$out" in
    *'MILESTONE 1'*) bad "output leaked a ### subheading appended after ## Live state - got: $out" ;;
    *) ok "output does not leak a ### subheading appended after ## Live state" ;;
esac

echo "== a fenced code block inside ## Live state containing its own ## line does not truncate the section (fence-aware terminator) =="
DOC1C="$TMP/some-chief.md"
printf '%s\n' "# Some Chief" "" "## Live state" "" \
    "workers: N1 token-abc" "" \
    '```markdown' "## Something else entirely" "example body" '```' "" \
    "CRITICAL: lock token lock-tok-XYZ" "" \
    "## Results" "" "- LIVE 09:00" > "$DOC1C"
out="$(sc_env env HIMMEL_CONSOLE_DOC="$DOC1C" bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "fenced-heading doc still exits 0"; else bad "expected rc 0, got $rc"; fi
case "$out" in
    *'lock-tok-XYZ'*) ok "output preserves content after a fenced ## line inside Live state" ;;
    *) bad "output silently dropped content past a fenced ## line - got: $out" ;;
esac
case "$out" in
    *'## Results'*) bad "output leaked past Live state's own section boundary into ## Results" ;;
    *) ok "output still stops at the real ## Results boundary" ;;
esac

echo "== an UNTERMINATED fence inside ## Live state does not leak the doc tail to EOF =="
DOC1D="$TMP/some-chief.md"
printf '%s\n' "# Some Chief" "" "## Live state" "" \
    "workers: N1 token-abc" "" \
    '```unterminated' "fence never closes" "" \
    "## Results" "" "- LIVE 09:00" "" \
    "SECRET-TAIL-SHOULD-NOT-APPEAR" > "$DOC1D"
out="$(sc_env env HIMMEL_CONSOLE_DOC="$DOC1D" bash "$HOOK" 2>"$TMP/stderr1d")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "unterminated-fence doc still exits 0"; else bad "expected rc 0, got $rc"; fi
case "$out" in
    *'SECRET-TAIL-SHOULD-NOT-APPEAR'*) bad "output leaked the doc tail past an unterminated fence - got: $out" ;;
    *) ok "output does not leak the doc tail past an unterminated fence" ;;
esac
case "$out" in
    *'## Results'*) bad "output leaked into ## Results after an unterminated fence" ;;
    *) ok "output stops at the plain ## Results boundary when the fence is unterminated" ;;
esac
case "$(cat "$TMP/stderr1d")" in
    *"$DOC1D"*'Live state'*) ok "warns on stderr naming the doc and the section" ;;
    *) bad "expected a stderr warning naming the doc - got: $(cat "$TMP/stderr1d")" ;;
esac
case "$out" in
    *'falling back'*) bad "the stderr warning leaked onto stdout - got: $out" ;;
    *) ok "the warning does not leak onto stdout" ;;
esac

echo "== an INDENTED fence inside ## Live state containing a ## line still toggles =="
DOC1E="$TMP/some-chief.md"
printf '%s\n' "# Some Chief" "" "## Live state" "" \
    "workers: N1 token-abc" "" \
    '  ```markdown' "## Something else entirely" "example body" '  ```' "" \
    "CRITICAL: lock token lock-tok-ABC" "" \
    "## Results" "" "- LIVE 09:00" > "$DOC1E"
out="$(sc_env env HIMMEL_CONSOLE_DOC="$DOC1E" bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "indented-fence doc still exits 0"; else bad "expected rc 0, got $rc"; fi
case "$out" in
    *'lock-tok-ABC'*) ok "output preserves content after an indented fence's ## line" ;;
    *) bad "output silently dropped content past an indented fence - got: $out" ;;
esac
case "$out" in
    *'## Results'*) bad "output leaked past Live state's own section boundary into ## Results" ;;
    *) ok "output still stops at the real ## Results boundary" ;;
esac

echo "== a 4-backtick fence containing a nested 3-backtick line is NOT closed by the shorter marker =="
DOC1F="$TMP/some-chief.md"
printf '%s\n' "# Some Chief" "" "## Live state" "" \
    "workers: N1 token-abc" "" \
    '````markdown' '```' "## Nested example heading, inside the 3-backtick inner fence" '```' '````' "" \
    "CRITICAL: lock token lock-tok-NESTED" "" \
    "## Results" "" "- LIVE 09:00" > "$DOC1F"
out="$(sc_env env HIMMEL_CONSOLE_DOC="$DOC1F" bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "longer-fence doc still exits 0"; else bad "expected rc 0, got $rc"; fi
case "$out" in
    *'lock-tok-NESTED'*) ok "output preserves content after a 4-backtick fence with a nested 3-backtick line" ;;
    *) bad "output was truncated by the nested shorter fence marker - got: $out" ;;
esac
case "$out" in
    *'## Results'*) bad "output leaked past Live state's own section boundary into ## Results" ;;
    *) ok "output still stops at the real ## Results boundary" ;;
esac

echo "== a Live state over 10 KB is not cut: the short output names the lines of the doc that hold all of it =="
DOC1G="$TMP/some-chief.md"
long_doc() {
    local filler_lines="$1"
    printf '%s\n' "# Some Chief" "" '```text' "## Compact instructions" "" "an example" '```' ""
    printf '%s\n' "## Live state" "" "workers: N1 token-abc" '```text' "## Fenced heading" '```'
    awk -v n="$filler_lines" 'BEGIN { for (i = 1; i <= n; i++) printf "queue-note-%03d: a line that only fills the section up to its size.\n", i }'
    printf '%s\n' "LAST-LIVE-LINE lock-tok-END" "" "## Compact instructions" "" "Carry the queue forward." "" "## Results" "" "- LIVE 09:00"
}
doc_lines_named_for() {
    local heading="$1" offset limit
    offset="$(printf '%s\n' "$out" | sed -n "s/.*: offset \([0-9]*\), limit [0-9]* ($heading, .*/\1/p")"
    limit="$(printf '%s\n' "$out" | sed -n "s/.*: offset [0-9]*, limit \([0-9]*\) ($heading, .*/\1/p")"
    [ -n "$offset" ] && [ -n "$limit" ] || return 0
    sed -n "${offset},$((offset + limit - 1))p" "$DOC1G"
}
for lines in 200 4000; do
    long_doc "$lines" > "$DOC1G"
    out="$(sc_env env HIMMEL_CONSOLE_DOC="$DOC1G" bash "$HOOK")"; rc=$?
    if [ "$rc" -eq 0 ]; then ok "a $lines-line Live state exits 0"; else bad "expected rc 0, got $rc"; fi
    size="$(printf '%s' "$out" | wc -c | tr -d ' ')"
    if [ "$size" -lt 2000 ]; then ok "a $lines-line Live state gives a short output"; else bad "a $lines-line Live state printed $size bytes, over the cap of a hook"; fi
    case "$out" in
        *'Read tool'*"- $DOC1G: "*) ok "the output names the Read tool and the doc" ;;
        *) bad "output does not tell the chief to read its doc - got: $(printf '%.300s' "$out")" ;;
    esac
    want="$(sed -n '/^## Live state$/,/^LAST-LIVE-LINE/p' "$DOC1G")"
    if [ "$(doc_lines_named_for '## Live state')" = "$want" ]; then ok "the named lines are the whole Live state, first to last"; else bad "the named lines are not the whole Live state"; fi
    want="$(printf '%s\n' "## Compact instructions" "" "Carry the queue forward.")"
    if [ "$(doc_lines_named_for '## Compact instructions')" = "$want" ]; then ok "the named lines are the whole Compact instructions"; else bad "the named lines are not the whole Compact instructions"; fi
done

echo "== control: sections under the 9,000-byte cutoff still arrive whole =="
long_doc 120 > "$DOC1G"
out="$(sc_env env HIMMEL_CONSOLE_DOC="$DOC1G" bash "$HOOK")"
size="$(printf '%s' "$out" | wc -c | tr -d ' ')"
case "$out" in
    '## Live state'*'queue-note-120'*'LAST-LIVE-LINE'*'Carry the queue forward.'*COMPACTED*) ok "a Live state of $size bytes is printed whole" ;;
    *) bad "a Live state under the cap was not printed whole" ;;
esac
case "$out" in
    *'an example'*) bad "a fenced example of a heading was taken for the section" ;;
    *) ok "a fenced example of a heading is not taken for the section" ;;
esac

echo "== a line put above the Live state while the hook runs does not lose the state =="
real_awk="$(command -v awk)"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/awk" <<STUB
#!/usr/bin/env bash
"$real_awk" "\$@"; rc=\$?
{ echo "a new first line"; cat "$DOC1G"; } > "$TMP/grown" && cat "$TMP/grown" > "$DOC1G"
exit "\$rc"
STUB
chmod 755 "$TMP/bin/awk"
long_doc 5 > "$DOC1G"
out="$(sc_env env PATH="$TMP/bin:$PATH" HIMMEL_CONSOLE_DOC="$DOC1G" bash "$HOOK")"
if [ "$(sed -n 1p "$DOC1G")" = "a new first line" ]; then ok "the fixture doc did change during the run"; else bad "the fixture doc did not change, so this row proves nothing"; fi
case "$out" in
    '## Live state'*'LAST-LIVE-LINE'*'Carry the queue forward.'*) ok "both sections arrive whole" ;;
    *) bad "an edit during the run lost a section - got: $out" ;;
esac

echo "== an unterminated fence before the Live state does not hide it =="
printf '%s\n' "# Some Chief" "" '```text' "never closed" "" "## Live state" "" "workers: N1 token-abc" "" "## Results" "" "- LIVE 09:00" > "$DOC1G"
out="$(sc_env env HIMMEL_CONSOLE_DOC="$DOC1G" bash "$HOOK" 2>/dev/null)"
case "$out" in
    '## Live state'*'token-abc'*) ok "the Live state is still found" ;;
    *) bad "an unterminated fence above it hid the Live state - got: $out" ;;
esac

echo "== doc has no ## Live state section -> one-line warning, still rc 0, no COMPACTED promise =="
DOC2="$TMP/bare-chief.md"
printf '# Bare Chief\n\n## Results\n\n- LIVE 09:00\n' > "$DOC2"
CMDLINE_BC="$TMP/cmdline-bare-chief"
printf 'claude\0-n\0bare-chief\0' > "$CMDLINE_BC"
out="$(env CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_BC" HIMMEL_CONSOLE_DOC="$DOC2" bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "no-Live-state doc still exits 0"; else bad "expected rc 0, got $rc"; fi
case "$out" in
    *'no "## Live state" section'*) ok "warns about the missing section" ;;
    *) bad "expected a missing-section warning - got: $out" ;;
esac
case "$out" in
    *COMPACTED*) bad "should not promise a COMPACTED bullet when there is nothing to re-inject" ;;
    *) ok "does not print the COMPACTED line when Live state is absent" ;;
esac

echo "== HIMMEL_CONSOLE_DOC points at a nonexistent file (own name IS a chief) -> fails safe, falls through to the (also empty) name search, one-line warning =="
EMPTY_ROOT="$TMP/empty-handover-root"
mkdir -p "$EMPTY_ROOT"
out="$(sc_env env HANDOVER_DIR="$EMPTY_ROOT" HANDOVER_REGISTRY="$TMP/missing-registry.json" HIMMEL_CONSOLE_DOC="$TMP/does-not-exist.md" bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "missing doc path exits 0"; else bad "expected rc 0, got $rc"; fi
case "$out" in
    *'NOT re-injected'*) ok "missing doc path falls through to the name search and warns, never trusting the stale path" ;;
    *) bad "expected the not-re-injected warning (stale doc must not print Live state) - got: $out" ;;
esac
case "$out" in
    *'## Live state'*) bad "a stale/missing HIMMEL_CONSOLE_DOC must never emit Live state - got: $out" ;;
    *) ok "no Live state leaks from a stale HIMMEL_CONSOLE_DOC path" ;;
esac

echo "== a WORKER/JUDGE session (own name NOT *-chief) inherits a chief's ambient HIMMEL_CONSOLE_DOC/WORKDIR -- must stay SILENT, never trust it =="
CMDLINE_WORKER_LEAK="$TMP/cmdline-worker-leak"
printf 'claude\0-n\0%s-3599-legN1\0' "$kp" > "$CMDLINE_WORKER_LEAK"
LEAK_DOC="$TMP/some-chief.md"
mk_chief_doc "$LEAK_DOC"
out="$(env CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_WORKER_LEAK" HIMMEL_CONSOLE_DOC="$LEAK_DOC" bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "worker with inherited HIMMEL_CONSOLE_DOC still exits 0"; else bad "expected rc 0, got $rc"; fi
if [ -z "$out" ]; then ok "worker/judge with a leaked HIMMEL_CONSOLE_DOC prints NOTHING (no Live state, no token)"; else bad "SECURITY: worker/judge leaked the chief's Live state via ambient HIMMEL_CONSOLE_DOC - got: $out"; fi

echo "== non-chief session (no HIMMEL_CONSOLE_DOC, session name has no -chief suffix) -> SILENT no-op =="
CMDLINE_WORKER="$TMP/cmdline-worker"
printf 'claude\0-n\0%s-2973-legN5\0' "$kp" > "$CMDLINE_WORKER"
mk_chief_doc "$TMP/acme-2973-legN5.md"
out="$(env -u HIMMEL_CONSOLE_DOC CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_WORKER" HANDOVER_DIR="$TMP" bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "non-chief session exits 0"; else bad "expected rc 0, got $rc"; fi
if [ -z "$out" ]; then ok "non-chief session prints NOTHING"; else bad "expected total silence for a non-chief session - got: $out"; fi

echo "== a session named *-chief re-injects its doc like a *-console one =="
CMDLINE_CHIEF="$TMP/cmdline-roadmap-chief"
printf 'claude\0-n\0roadmap-chief\0' > "$CMDLINE_CHIEF"
CHIEF_DOC_NEW="$TMP/roadmap-chief.md"
mk_chief_doc "$CHIEF_DOC_NEW"
out="$(env CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_CHIEF" HIMMEL_CONSOLE_DOC="$CHIEF_DOC_NEW" bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "chief-named session exits 0"; else bad "expected rc 0, got $rc"; fi
case "$out" in
    *'## Live state'*) ok "chief-named session re-injects Live state" ;;
    *) bad "chief-named session lost the re-inject - got: $out" ;;
esac

echo "== no CLAUDE_PID at all (unresolvable session name) -> SILENT no-op =="
out="$(env -u HIMMEL_CONSOLE_DOC -u CLAUDE_PID bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "unresolvable session exits 0"; else bad "expected rc 0, got $rc"; fi
if [ -z "$out" ]; then ok "unresolvable session prints nothing"; else bad "expected silence - got: $out"; fi

echo "== chief session resolved via the -n/HANDOVER_DIR fallback (no HIMMEL_CONSOLE_DOC) -> emits Live state =="
CMDLINE_CHIEF="$TMP/cmdline-chief"
printf 'claude\0-n\0fixture-2026-09-17-chief\0' > "$CMDLINE_CHIEF"
ROOT="$TMP/handover-root"
mkdir -p "$ROOT/yotamleo/himmel"
DOC3="$ROOT/yotamleo/himmel/fixture-2026-09-17-chief.md"
mk_chief_doc "$DOC3"
out="$(env -u HIMMEL_CONSOLE_DOC CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_CHIEF" HANDOVER_DIR="$ROOT" bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "fallback-resolved chief exits 0"; else bad "expected rc 0, got $rc"; fi
# shellcheck disable=SC2016  # backtick worker span, literal fixture text
case "$out" in
    *'workers: `N1:nonce-abc:lock-tok-1:1234`'*) ok "fallback path finds the doc under HANDOVER_DIR and emits it" ;;
    *) bad "fallback path did not emit the fixture doc's Live state - got: $out" ;;
esac

echo "== HANDOVER_DIR unset, handover_root resolves to a bare inline stub, a sandboxed registry root holds the doc -> Live state is re-injected via the registry fallback =="
N3160_HOME="$TMP/3160-home"
mkdir -p "$N3160_HOME/.claude/handover"
printf '{"repos":{}}\n' > "$N3160_HOME/.claude/handover/registry.json"

N3160_WT="$TMP/3160-worktree"
mkdir -p "$N3160_WT/handovers"
git -C "$N3160_WT" init -q >/dev/null 2>&1

N3160_STATE="$TMP/3160-state"
mkdir -p "$N3160_STATE/handovers/yotamleo/himmel"
mk_chief_doc "$N3160_STATE/handovers/yotamleo/himmel/fixture-3160-chief.md"

N3160_REG="$TMP/3160-registry.json"
printf '{"repos":{"state":{"path":"%s","user":"yotamleo","branch_prefix":"handover/"}}}\n' \
    "$N3160_STATE" > "$N3160_REG"

CMDLINE_3160="$TMP/cmdline-3160-chief"
printf 'claude\0-n\0fixture-3160-chief\0' > "$CMDLINE_3160"

reg_before="$(sha256_hex "$N3160_HOME/.claude/handover/registry.json")"
out="$(cd "$N3160_WT" && env -u HANDOVER_DIR -u HIMMEL_CONSOLE_DOC \
    HOME="$N3160_HOME" CLAUDE_CONFIG_DIR="$N3160_HOME/.claude" \
    CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_3160" \
    HANDOVER_REGISTRY="$N3160_REG" bash "$HOOK")"; rc=$?
reg_after="$(sha256_hex "$N3160_HOME/.claude/handover/registry.json")"
if [ "$rc" -eq 0 ]; then ok "registry-root fallback exits 0"; else bad "expected rc 0, got $rc"; fi
# shellcheck disable=SC2016  # backtick worker span, literal fixture text
case "$out" in
    *'workers: `N1:nonce-abc:lock-tok-1:1234`'*) ok "registry-root fallback finds the doc under the sandboxed state repo and emits Live state" ;;
    *) bad "registry-root fallback did not emit the fixture doc's Live state - got: $out" ;;
esac
if [ "$reg_before" = "$reg_after" ]; then ok "the sandboxed default-path registry was untouched by the run"; else bad "the sandboxed default-path registry CHANGED during the run"; fi

echo "== HANDOVER_DIR unset, handover_root's stub misses AND the registry names nobody -> one-line warning naming the searched roots =="
N3160B_WT="$TMP/3160b-worktree"
mkdir -p "$N3160B_WT/handovers"
git -C "$N3160B_WT" init -q >/dev/null 2>&1

N3160B_REG="$TMP/3160b-registry.json"
printf '{"repos":{}}\n' > "$N3160B_REG"

CMDLINE_3160B="$TMP/cmdline-3160b-chief"
printf 'claude\0-n\0fixture-3160b-chief\0' > "$CMDLINE_3160B"

out="$(cd "$N3160B_WT" && env -u HANDOVER_DIR -u HIMMEL_CONSOLE_DOC \
    HOME="$N3160_HOME" CLAUDE_CONFIG_DIR="$N3160_HOME/.claude" \
    CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_3160B" \
    HANDOVER_REGISTRY="$N3160B_REG" bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "no-doc-anywhere fallback exits 0"; else bad "expected rc 0, got $rc"; fi
case "$out" in
    *'NOT re-injected'*) ok "no-doc-anywhere fallback warns Live state was NOT re-injected" ;;
    *) bad "expected a not-re-injected warning - got: $out" ;;
esac
case "$out" in
    *"$N3160B_WT/handovers"*) ok "warning names the searched handover_root stub" ;;
    *) bad "warning did not name the searched handover_root stub - got: $out" ;;
esac

echo "== the registry fallback never fires for a non-chief session name, even with a matching registry root =="
CMDLINE_3160C="$TMP/cmdline-3160c-nonconsole"
printf 'claude\0-n\0fixture-3160-notconsole\0' > "$CMDLINE_3160C"
out="$(cd "$N3160_WT" && env -u HANDOVER_DIR -u HIMMEL_CONSOLE_DOC \
    HOME="$N3160_HOME" CLAUDE_CONFIG_DIR="$N3160_HOME/.claude" \
    CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_3160C" \
    HANDOVER_REGISTRY="$N3160_REG" bash "$HOOK")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "non-chief name with a populated registry still exits 0"; else bad "expected rc 0, got $rc"; fi
if [ -z "$out" ]; then ok "non-chief session stays silent even when the registry holds a matching doc"; else bad "expected total silence - got: $out"; fi

echo "== T3 threads: the state file on record =="
T3="$TMP/t3"
T3_HOME="$T3/home"
RECORDS="$T3_HOME/.himmel/state/thread-docs"
T3_CWD="$T3/cwd"
T3_DOCS="$T3/handover"
mkdir -p "$RECORDS" "$T3_CWD" "$T3_DOCS"
CHILD="thread:delegated-task:command%3Amcp%3Aab-1%3Adelegate-task%3Ae16c-t19"
python3 -I - "$T3/state.sqlite" "$CHILD" <<'PY' || exit 1
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, active_provider_thread_id TEXT, "
            "archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
con.execute("CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, payload_json TEXT)")


def thread(tid, active, profile, archived=None, deleted=None):
    body = {"modelSelection": {"instanceId": profile}} if profile else {}
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?)", (tid, active, archived, deleted, json.dumps(body)))


def session(pid, tid, sid):
    con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?)",
                (pid, tid, json.dumps({"nativeThreadRef": {"nativeId": sid}})))


for sid, tid, profile in (("s-chief", "mcp:chief-1", "claudeAgent_claude_chief"), ("s-terminal", "mcp:chief-2", "claudeAgent_chief"),
                          ("s-child", sys.argv[2], "claudeAgent_claude_chief"), ("s-worker", "mcp:worker-1", "claudeAgent_worker-impl"),
                          ("s-relay", "mcp:relay-1", "claudeAgent_claude_chief_relay"), ("s-hooks", "mcp:hooks-1", "claudeAgent_maintainer-hooks"),
                          ("s-plain", "mcp:plain-1", None), ("s-form", "mcp:form-1", "claudeAgent_claude_chief"),
                          ("s-badid", "../escape", "claudeAgent_claude_chief")):
    thread(tid, "pt-" + sid, profile)
    session("pt-" + sid, tid, sid)
session("pt-old-chief", "mcp:chief-1", "s-before-restart")
thread("mcp:gone-1", "pt-gone", "claudeAgent_claude_chief", archived="2026-12-24")
session("pt-gone", "mcp:gone-1", "s-archived")
thread("mcp:gone-2", "pt-gone2", "claudeAgent_claude_chief", deleted="2026-12-24")
session("pt-gone2", "mcp:gone-2", "s-deleted")
for sid, other, active in (("s-two-open", "mcp:other-1", "pt-other-1"), ("s-inactive", "mcp:other-2", "pt-newer"),
                           ("s-one-archived", "mcp:other-3", "pt-other-3")):
    own = "mcp:own-" + sid
    thread(own, "pt-own-" + sid, "claudeAgent_claude_chief")
    session("pt-own-" + sid, own, sid)
    n = other[-1]
    thread(other, active, "claudeAgent_claude_chief", archived="2026-12-24" if sid == "s-one-archived" else None)
    session("pt-other-" + n, other, sid)
thread("mcp:own-s-empty", "pt-own-empty", "claudeAgent_claude_chief")
session("pt-own-empty", "mcp:own-s-empty", "s-empty")
session("pt-nobody", "", "s-empty")
con.commit()
PY
printf 'not a database, only text\n' > "$T3/broken.sqlite"
printf 'claude\0--output-format\0stream-json\0' > "$T3/cmdline"
printf '777 (claude) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 4242 20\n' > "$T3/stat"
STATE_DOC="$T3/my state.md"
printf '# Relaunch\n\nnotes\n\n## Live state\n\nworkers: N1\nqueue: N2\n\n## Goal\n' > "$STATE_DOC"
PLAIN_DOC="$T3/plain.md"
printf '# Relaunch\n\nno such section\n' > "$PLAIN_DOC"

T3_CMDLINE="$T3/cmdline" T3_DB="$T3/state.sqlite" T3_ENTRY=t3-code T3_INPUT_SID="" T3_AGENT=null T3_REG_PID=777 T3_SOURCE=compact
reinject() {
    jq -nc --arg t "$2" --arg s "$1" --arg e "$T3_ENTRY" --argjson p "$T3_REG_PID" \
        '{pid:$p,sessionId:$s,procStart:"4242",entrypoint:$e,name:$t}' > "$T3/registry.json"
    jq -nc --arg s "${T3_INPUT_SID:-$1}" --argjson a "$T3_AGENT" --arg src "$T3_SOURCE" \
        '{hook_event_name:"SessionStart",source:$src,session_id:$s,agent_id:$a}' > "$T3/input.json"
    (cd "$T3_CWD" && env -u HIMMEL_CONSOLE_DOC -u CLAUDE_CONFIG_DIR -u T3CODE_HOME HOME="$T3_HOME" HANDOVER_DIR="$T3_DOCS" \
        HANDOVER_REGISTRY="$T3/no-registry.json" CLAUDE_PID=777 SESSION_NAME_CMDLINE_FILE="$T3_CMDLINE" \
        SESSION_NAME_REGISTRY_FILE="$T3/registry.json" SESSION_NAME_PROC_STAT_FILE="$T3/stat" \
        CHIEF_REINJECT_T3_DB="$T3_DB" bash "$HOOK" < "$T3/input.json" 2>&1)
}
record() { printf '%s\n' "$2" > "$RECORDS/$1"; }
is() { if [ "$3" = "$2" ]; then ok "$1"; else bad "$1 - got: $3"; fi; }
has() { case "$3" in *$'\n'*) bad "$1 - more than one line: $3" ;; *"$2"*) ok "$1" ;; *) bad "$1 - got: $3" ;; esac; }
UNNAMED="No state file can be named for this thread"
NO_RECORD="has no state file on record"
TITLE="Epoch 16 chief priorities"

out="$(reinject s-chief "$TITLE")"
has "chief profile, no record: says so" "$NO_RECORD" "$out"
has "chief profile, no record: gives the command with the thread's own id" "thread-doc.sh set --thread mcp:chief-1 --doc" "$out"
has "the other chief profile, no record: says so" "$NO_RECORD" "$(reinject s-terminal x)"
for s in s-worker s-relay s-hooks s-plain; do is "$s without a record: silent" "" "$(reinject "$s" "some title")"; done

record mcp:CHIEF-1 "$STATE_DOC"
has "a record whose name differs only in upper and lower case: not this thread's" "$NO_RECORD" "$(reinject s-chief "$TITLE")"
rm -f "$RECORDS/mcp:CHIEF-1"

record mcp:chief-1 "$STATE_DOC"
is "chief with a record: path, first line and length of the Live state" \
    "You have just compacted. Your state file is $STATE_DOC. Read it whole before any other action; its Live state starts at line 5 and has 5 lines." \
    "$(reinject s-chief "$TITLE")"
record "$CHILD" "$PLAIN_DOC"
is "delegated thread with a record: its own path, no section named" \
    "You have just compacted. Your state file is $PLAIN_DOC. Read it whole before any other action." \
    "$(reinject s-child "E16 T19 Sub-Chief: T3 Code parity")"
record mcp:worker-1 "$PLAIN_DOC"
has "worker with a record: its own path" "Your state file is $PLAIN_DOC." "$(reinject s-worker "T6 desk")"
record mcp:worker-1 "$T3/no-such.md"
has "a record whose file is gone: says so with the path" "$T3/no-such.md, but it is gone" "$(reinject s-worker "T6 desk")"
rm -f "$RECORDS/mcp:worker-1"

for s in s-two-open s-one-archived s-inactive s-empty; do
    record "mcp:own-$s" "$STATE_DOC"
    has "$s: no path" "$UNNAMED" "$(reinject "$s" "$TITLE")"
done
for t in mcp:gone-1 mcp:gone-2; do record "$t" "$STATE_DOC"; done
for s in s-archived s-deleted s-before-restart s-nobody s-badid; do has "$s: no path" "$UNNAMED" "$(reinject "$s" "$TITLE")"; done
T3_AGENT='"helper-1"'
has "a helper in the thread: no path" "$UNNAMED" "$(reinject s-chief "$TITLE")"
T3_AGENT=null

for form in 'printf ""' 'printf "/a\n/b\n"' 'printf "notes/state.md\n"' 'printf "/a\033[31m\n"' 'printf "/a\377\n"'; do
    bash -c "$form" > "$RECORDS/mcp:form-1"
    has "record made by $form: not shown" "$UNNAMED" "$(reinject s-form "$TITLE")"
done
rm -f "$RECORDS/mcp:form-1"; ln -s "$STATE_DOC" "$RECORDS/mcp:form-1"
has "a record that is a link: not followed" "$UNNAMED" "$(reinject s-form "$TITLE")"
rm -f "$RECORDS/mcp:form-1"; mkdir "$RECORDS/mcp:form-1"
has "a record that is a folder" "$UNNAMED" "$(reinject s-form "$TITLE")"
rmdir "$RECORDS/mcp:form-1"

for db in "$T3/no-such.sqlite" "$T3/broken.sqlite"; do
    T3_DB="$db"
    has "${db##*/}: no path" "$UNNAMED" "$(reinject s-chief "$TITLE")"
done
T3_DB="$T3/state.sqlite"

mk_chief_doc "$T3_DOCS/demo-chief.md"
printf 'claude\0-n\0demo-chief\0' > "$T3/cmdline-n"
T3_CMDLINE="$T3/cmdline-n"
by_name="$(reinject s-chief demo-chief)"
case "$by_name" in '## Live state'*COMPACTED*) ok "-n in the argv: the document of that name, whatever the registry file says" ;; *) bad "-n in the argv - got: $by_name" ;; esac
is "-n in the argv, a session T3 does not know: the same" "$by_name" "$(reinject s-nobody demo-chief)"
printf 'claude\0-n\0lost-chief\0' > "$T3/cmdline-n"
lost="$(reinject s-chief lost-chief)"
case "$lost" in *'NOT re-injected'*) ok "a fitting name without a document: the warning" ;; *) bad "a fitting name without a document - got: $lost" ;; esac
T3_CMDLINE="$T3/cmdline"
is "title demo-chief, no record: its document" "$by_name" "$(reinject s-plain demo-chief)"
is "title lost-chief, no record, no document: the warning stays" "$lost" "$(reinject s-plain lost-chief)"
printf 'relative.md\n' > "$RECORDS/mcp:form-1"
is "title demo-chief, malformed record: its document" "$by_name" "$(reinject s-form demo-chief)"
is "title demo-chief, no match: its document" "$by_name" "$(reinject s-nobody demo-chief)"
T3_DB="$T3/broken.sqlite"
is "title demo-chief, unreadable database: its document" "$by_name" "$(reinject s-plain demo-chief)"
T3_DB="$T3/state.sqlite"
has "title demo-chief with a record: the record wins" "Your state file is $STATE_DOC." "$(reinject s-chief demo-chief)"

T3_INPUT_SID="s-other"; is "another session id in the input: as before" "" "$(reinject s-chief "$TITLE")"; T3_INPUT_SID=""
T3_ENTRY=cli; is "another entrypoint: as before" "" "$(reinject s-chief "$TITLE")"; T3_ENTRY=t3-code
T3_REG_PID=778; is "the registry file of another process: as before" "" "$(reinject s-chief "$TITLE")"; T3_REG_PID=777

is "a worker without a record: silent" "" "$(reinject s-worker "T6 desk")"
python3 -I - "$T3/state.sqlite" <<'PY' || exit 1
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("UPDATE orchestration_v2_projection_threads SET payload_json = ? WHERE thread_id = 'mcp:worker-1'",
            (json.dumps({"modelSelection": {"instanceId": "claudeAgent_claude_chief"}}),))
con.commit()
PY
has "the same thread, moved to a chief profile: says so" "$NO_RECORD" "$(reinject s-worker "T6 desk")"

echo "== T3 threads: a session that was started again =="
AGAIN="This session was started again."
LOST="Programs that ran in the background and a turn that was running are gone."
silent() { local got rc; got="$(reinject "$2" "$3")"; rc=$?; is "$1: silent, exit 0" "0:" "$rc:$got"; }
mkdir -p "$T3/bin"
printf '#!/bin/sh\necho ran >> "%s"\nexec "%s" "$@"\n' "$T3/find-ran" "$(command -v find)" > "$T3/bin/find"
chmod +x "$T3/bin/find"
printf 'claude\0-n\0demo-chief\0' > "$T3/cmdline-n"
for again in resume startup; do
    T3_SOURCE="$again"
    is "$again with a record: path, first line and length of the Live state" \
        "$AGAIN $LOST Your state file is $STATE_DOC. Read it whole before any other action; its Live state starts at line 5 and has 5 lines." \
        "$(reinject s-chief "$TITLE")"
    is "$again with a record, no Live state section: the path alone" \
        "$AGAIN $LOST Your state file is $PLAIN_DOC. Read it whole before any other action." "$(reinject s-child "$TITLE")"
    record mcp:plain-1 "$T3/no-such.md"
    is "$again with the file gone: says so with the path" \
        "$AGAIN Your state file on record is $T3/no-such.md, but it is gone or cannot be read. Find it before any other action, then set the record again." \
        "$(reinject s-plain "$TITLE")"
    rm -f "$RECORDS/mcp:plain-1"
    silent "control, silent before the change too: $again of a plain thread without a record" s-plain "$TITLE"
    silent "$again in a thread with a chief profile and no record" s-terminal "$TITLE"
    silent "$again of a session T3 does not know" s-nobody "$TITLE"
    T3_AGENT='"helper-1"'
    silent "$again as a helper" s-chief "$TITLE"
    T3_AGENT=null

    T3_CMDLINE="$T3/cmdline-n"
    silent "$again of a terminal chief known by its name" s-chief demo-chief
    rm -f "$T3/find-ran"
    PATH="$T3/bin:$PATH" reinject s-chief demo-chief >/dev/null
    if [ -e "$T3/find-ran" ]; then bad "$again of that chief searched the handover roots"; else ok "$again of that chief does not search the handover roots"; fi
    T3_SOURCE=compact
    PATH="$T3/bin:$PATH" reinject s-chief demo-chief >/dev/null
    if [ -s "$T3/find-ran" ]; then ok "a compaction of that chief does search them"; else bad "a compaction of that chief did not search the handover roots"; fi
    T3_CMDLINE="$T3/cmdline"
done
T3_AGENT='{"source":"resume"}'
has "a compaction with another source in a nested object: still a compaction" "$UNNAMED" "$(reinject s-chief "$TITLE")"
T3_CMDLINE="$T3/cmdline-n"
is "the same for a terminal chief known by its name: its document" "$by_name" "$(reinject s-chief demo-chief)"
T3_CMDLINE="$T3/cmdline" T3_AGENT=null
out="$(sc_env env HIMMEL_CONSOLE_DOC="$DOC1" bash "$HOOK" <<<'{"source":"resume"')"
case "$out" in '## Live state'*COMPACTED*) ok "an input jq cannot read: handled as a compaction" ;; *) bad "an input jq cannot read - got: $out" ;; esac

mkfifo "$T3/open-input"
exec 8<>"$T3/open-input"
began=$SECONDS
sc_env env HIMMEL_CONSOLE_DOC="$DOC1" bash "$HOOK" <&8 >/dev/null 2>&1 & waiting=$!
while kill -0 "$waiting" 2>/dev/null && [ $((SECONDS - began)) -lt 30 ]; do sleep 0.1; done
if kill "$waiting" 2>/dev/null; then bad "a terminal session waits for its input"; else ok "a terminal session does not wait for its input"; fi
exec 8>&-

echo
printf '%d ok, %d FAILED\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
