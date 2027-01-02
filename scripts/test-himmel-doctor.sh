#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# shellcheck disable=SC2154  # failures is set by the sourced testlib
# Usage: bash scripts/test-himmel-doctor.sh
# suite-sandbox: git-overlay
KP=HIMMEL
set -uo pipefail
# shellcheck source=tests/testlib-himmel-doctor.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-himmel-doctor.sh"
# shellcheck source=lib/worktree-prune-scoped.sh
. "$REPO_ROOT/scripts/lib/worktree-prune-scoped.sh" || exit 2
# shellcheck source=lib/portable-time.sh
. "$REPO_ROOT/scripts/lib/portable-time.sh" || exit 2
export HIMMEL_DOCTOR_FRESHNESS_SKIP=1
trap 'rm -rf "$HIMMEL_DOCTOR_NOOP_HANDOVER" "$FAKEROOT" "$HIMMEL_DOCTOR_PROC_BASE" "$HIMMEL_DOCTOR_SYSTEMCTL_BASE" "$DOCTOR_CRON_STUB_DIR" "$C8_EMPTY"' EXIT

echo "== clean settings (node resolvable) -> exit 0 =="
t="$(mktemp -d)"; write_settings "$t/claude" "$WRAPPER"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --no-color 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then pass "clean -> rc0"; else fail "clean -> rc=$rc; $(printf '%s' "$out" | grep FAIL)"; fi
rm -rf "$t"

echo "== counts file: full run writes it, subset run does not =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-counts.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }; write_settings "$t/claude" "$WRAPPER"
sub_out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" CLAUDE_DIR="$t/claude" HOME="$t/home" HIMMEL_DOCTOR_STATE_DIR="$t/sub" bash "$DOC" --no-color 2>&1)"
if grepq "$sub_out" 'Summary:' && [ ! -e "$t/sub/counts" ]; then pass "subset run (SKIP seams set) reaches its Summary and writes no counts"; else fail "subset run: no Summary or wrote counts: $(printf '%s' "$sub_out" | tail -3)"; fi
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" CLAUDE_DIR="$t/claude" HOME="$t/home" HIMMEL_DOCTOR_STATE_DIR="$t/full" DOCTOR_OBSERVABILITY_SKIP=0 DOCTOR_ORPHAN_SCAN_SKIP=0 bash "$DOC" --no-color 2>&1)"
want="$(printf '%s\n' "$out" | sed -n -E 's/^Summary: ([0-9]+) FAIL +([0-9]+) WARN.*/fail=\1 warn=\2/p')"
if [ -n "$want" ] && [ "$(cat "$t/full/counts" 2>/dev/null)" = "$want" ]; then pass "full run writes counts matching its Summary ($want)"; else fail "full run counts '$(cat "$t/full/counts" 2>/dev/null)' != '$want'"; fi
echo "== report.json: every answer of a full run, and a run of single checks renews only its own =="
if [ ! -e "$t/sub/report.json" ]; then pass "a subset run (SKIP seams set) saves no answers"; else fail "a subset run saved answers"; fi
saved_ids() { jq -r '.rows[] | "\(.sev) \(.id)"' "$1" | sort; }
if [ -n "$want" ] && [ "$(saved_ids "$t/full/report.json")" = "$(printf '%s\n' "$out" | sed -n -E 's/^(OK|INFO|WARN|FAIL) +([^ :]+):.*/\1 \2/p' | sort)" ]; then pass "a full run saves every answer it prints"; else fail "the saved answers are not the printed ones"; fi
jq '.at = "2020-01-01T00:00:00Z" | .rows |= map(.at = "2020-01-01T00:00:00Z" | .msg = "old" | .remedy = "x" * 9000)' "$t/full/report.json" > "$t/r" && mv "$t/r" "$t/full/report.json"
before_ids="$(saved_ids "$t/full/report.json")"
one_check() { RESOLVE_NODE_PROBE_DIRS="$FAKENODE" CLAUDE_DIR="$t/claude" HOME="$t/home" HIMMEL_DOCTOR_STATE_DIR="$1" DOCTOR_OBSERVABILITY_SKIP=0 DOCTOR_ORPHAN_SCAN_SKIP=0 bash "$DOC" --only C39 --no-color >/dev/null 2>&1; }
one_check "$t/full"
if [ "$(jq -r '[.rows[] | select(.msg != "old") | .id] | unique | join(" ")' "$t/full/report.json")" = C39-gtimeout-darwin ] && [ "$(jq -r .at "$t/full/report.json")" = 2020-01-01T00:00:00Z ] && [ "$(saved_ids "$t/full/report.json")" = "$before_ids" ]; then pass "--only renews its own answer and leaves the others and the time of the full run"; else fail "--only changed more or less than its own answer"; fi
one_check "$t/none"
if [ ! -e "$t/none/report.json" ]; then pass "--only without a full run before it saves nothing"; else fail "--only alone made a report"; fi
tsv_agrees_with_run() {
    local d="$1" run="$2" nl nd ne wl rows ids
    rows="$(grep '^FAIL \|^WARN ' "$d/last.tsv" | sort)"; nl="$(printf '%s\n' "$rows" | grep -c .)"
    ids="$(printf '%s\n' "$run" | sed -n -E 's/^(FAIL|WARN) +([^ :]+):.*/\1 \2/p' | sort -u)"; nd="$(printf '%s\n' "$ids" | grep -c .)"
    ne="$(printf '%s\n' "$run" | grep -c -E '^(FAIL|WARN) ')"
    wl="$(sed -n -E 's/^fail=([0-9]+) warn=([0-9]+)$/\1 \2/p' "$d/counts" | awk '{print $1+$2}')"
    [ "$rows" = "$ids" ] && [ "$wl" = "$ne" ] && { AGREE="$nl rows = $nd distinct ids, counts $wl = $ne emits"; return 0; }
    AGREE="last.tsv has $nl rows, run has $nd distinct ids; counts say $wl, run emitted $ne"; return 1
}
if [ -e "$t/full/last.tsv" ]; then
    if tsv_agrees_with_run "$t/full" "$out"; then pass "full run writes last.tsv matching the counts ($AGREE)"; else fail "last.tsv vs counts: $AGREE"; fi
else fail "full run did not write last.tsv"; fi
ctl="$t/ctl"; mkdir -p "$ctl"; ctl_out="$(printf 'WARN C1-a: x\nWARN C1-a: y\nFAIL C2-b: z\n')"
printf 'WARN C1-a\nWARN C1-a\nFAIL C2-b\n' > "$ctl/keys"
( . "$REPO_ROOT/scripts/doctor-counts.sh" && doctor_state_publish "$ctl" "$ctl/keys" 1 2 )
if tsv_agrees_with_run "$ctl" "$ctl_out"; then pass "control: a doubled id publishes one row and counts twice ($AGREE)"; else fail "control: a doubled id disagrees: $AGREE"; fi
printf 'fail=1 warn=1\n' > "$ctl/counts"
if tsv_agrees_with_run "$ctl" "$ctl_out"; then fail "control: counts from another run still agree"; else pass "control: counts from another run disagree"; fi
printf 'fail=1 warn=2\n' > "$ctl/counts"; printf 'FAIL C2-b\n' > "$ctl/last.tsv"
if tsv_agrees_with_run "$ctl" "$ctl_out"; then fail "control: a last.tsv from another run still agrees"; else pass "control: a last.tsv from another run disagrees"; fi
printf 'FAIL C9-z\nWARN C1-a\n' > "$ctl/last.tsv"
if tsv_agrees_with_run "$ctl" "$ctl_out"; then fail "control: a same-sized last.tsv with another id still agrees"; else pass "control: a same-sized last.tsv with another id disagrees"; fi
WTD="$t/wt"
if git -C "$REPO_ROOT" worktree add -q --detach "$WTD" HEAD 2>/dev/null; then
    cp "$REPO_ROOT/scripts/himmel-doctor.sh" "$REPO_ROOT/scripts/doctor-counts.sh" "$WTD/scripts/"
    cp "$REPO_ROOT/scripts/lib/himmel-secrets" "$REPO_ROOT/scripts/lib/load-dotenv.sh" "$WTD/scripts/lib/"
    (cd "$WTD" && RESOLVE_NODE_PROBE_DIRS="$FAKENODE" CLAUDE_DIR="$t/claude" HOME="$t/home" HIMMEL_DOCTOR_STATE_DIR="$t/wtstate" DOCTOR_OBSERVABILITY_SKIP=0 DOCTOR_ORPHAN_SCAN_SKIP=0 bash "$WTD/scripts/himmel-doctor.sh" --no-color >/dev/null 2>&1)
    if [ -n "$want" ] && [ "$(cat "$t/wtstate/counts" 2>/dev/null)" = "$want" ] && cmp -s "$t/full/last.tsv" "$t/wtstate/last.tsv"; then pass "a worktree run publishes the same counts and last.tsv as the primary run"; else fail "worktree run state differs from the primary run: '$(cat "$t/wtstate/counts" 2>/dev/null)' vs '$want'"; fi
    root_out="$(cd "$WTD" && RESOLVE_NODE_PROBE_DIRS="$FAKENODE" CLAUDE_DIR="$t/claude" HOME="$t/home" HIMMEL_DOCTOR_STATE_DIR="$t/rootstate" DOCTOR_OBSERVABILITY_SKIP=0 DOCTOR_ORPHAN_SCAN_SKIP=0 bash "$WTD/scripts/himmel-doctor.sh" --no-color --root "$WTD" 2>&1)"
    if grepq "$root_out" 'Summary:' && [ ! -e "$t/rootstate/counts" ] && [ ! -e "$t/rootstate/last.tsv" ]; then pass "a --root run completes its report and publishes no counts and no last.tsv"; else fail "a --root run: no Summary or wrote state"; fi
    git -C "$REPO_ROOT" worktree remove --force "$WTD" >/dev/null 2>&1; worktree_prune_under "$REPO_ROOT" "$WTD"
else fail "could not create the worktree fixture"; fi
rm -rf "$t"

echo "== --json -> stdout is one JSON object per emit, nothing else =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-json.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }; write_settings "$t/claude" "$WRAPPER"
txt="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --no-color 2>/dev/null)"; rc_txt=$?
js="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --json --no-color 2>/dev/null)"; rc_js=$?
n_txt="$(grep -cE '^(FAIL|WARN|INFO|OK) ' <<< "$txt")"
n_js="$(grep -c . <<< "$js")"
if jq -e -s 'length > 0 and all(.[]; (keys == ["id","msg","remedy","scope","sev"]) and (.sev | IN("FAIL","WARN","INFO","OK")))' <<< "$js" >/dev/null 2>&1; then
    pass "--json -> every stdout line is a {sev,id,msg,remedy,scope} object"
else
    fail "--json -> stdout is not JSON lines: $(head -3 <<< "$js")"
fi
sc="$(jq -r 'select(.id | test("^C(22|38|44|45|80|83|40|12)-")) | select(.scope != "shared") | .id' <<< "$js")"
if [ -z "$sc" ] && [ "$(jq -r 'select(.id | test("^C(22|38|44|80)-")) | .id' <<< "$js" | grep -c .)" -ge 3 ]; then
    pass "--json -> C22 C38 C44 C45 C80 C83 (and C40, C12) declare scope shared"
else
    fail "--json -> machine checks not declared shared: [$sc]"
fi
if [ "$n_js" -eq "$n_txt" ] && [ "$n_txt" -gt 0 ]; then pass "--json -> $n_js rows = $n_txt text emits"; else fail "--json -> $n_js rows vs $n_txt text emits"; fi
if [ "$rc_js" -eq "$rc_txt" ]; then pass "--json -> exit code matches text run ($rc_js)"; else fail "--json -> rc=$rc_js vs text rc=$rc_txt"; fi
if grepq "$js" 'Summary:'; then fail "--json -> Summary line leaked to stdout"; else pass "--json -> Summary line kept off stdout"; fi
rm -rf "$t"

write_mcp_warn() {
    printf '{ "mcpServers": { "obsidian-vault": { "command": "uvx", "args": ["x"] } }, "hooks": {} }\n' > "$1/settings.json"
}

echo "== C45: daily qmd refresh on this computer =="
t="$(mktemp -d)" || exit 1
mkdir -p "$t/home" "$t/claude"
echo 4242 > "$t/mcp.pid"
printf '#!/bin/sh\necho "1024 01:00 qmd mcp"\n' > "$t/ps"
printf '#!/bin/sh\necho enabled\n' > "$t/systemctl"
printf '#!/bin/sh\necho "no crontab for tester" >&2\nexit 1\n' > "$t/crontab"
chmod +x "$t/ps" "$t/systemctl" "$t/crontab"
c45_refresh() {
    HOME="$t/home" CLAUDE_DIR="$t/claude" HIMMEL_DOCTOR_QMD_SYSTEMCTL="$t/systemctl" \
        HIMMEL_DOCTOR_QMD_PIDFILE="$t/mcp.pid" HIMMEL_DOCTOR_QMD_PS="$t/ps" \
        HIMMEL_DOCTOR_QMD_INDEX="$t/index.sqlite" QMD_REFRESH_STAMP="$t/refresh-stamp" \
        QMD_CADENCE_CRONTAB="$t/crontab" bash "$DOC" --only C45 --no-color "$@" 2>&1
}
touch -t 202001010000 "$t/index.sqlite"
touch "$t/index.sqlite-wal"
out="$(c45_refresh)"
if grepq "$out" 'WARN C45-qmd-refresh' && grepq "$out" -F 'bash scripts/luna/qmd-cadence.sh arm'; then
    pass "C45 warns about the old index and gives the local arm command"
else fail "C45 old index without a schedule -> $out"; fi
printf '#!/bin/sh\necho "  # 0 5 * * * /runner # HIMMEL-Qmd-Reindex"\n' > "$t/crontab"
out="$(c45_refresh)"
if grepq "$out" 'WARN C45-qmd-refresh' && ! grepq "$out" 'OK   C45-qmd-refresh'; then
    pass "C45 ignores a commented-out refresh job"
else fail "C45 old index with a commented-out schedule -> $out"; fi
printf '#!/bin/sh\necho "0 5 * * * /runner # HIMMEL-Qmd-Reindex"\n' > "$t/crontab"
mkdir -p "$t/project/scripts"
ln -s "$REPO_ROOT/scripts/lib" "$t/project/scripts/lib"
out="$(c45_refresh --root "$t/project")"
if grepq "$out" 'OK   C45-qmd-refresh' && ! grepq "$out" 'WARN C45-qmd-refresh'; then
    pass "C45 sees the station schedule before the first refresh runs even with --root"
else fail "C45 old index with a schedule -> $out"; fi
printf '#!/bin/sh\nexit 2\n' > "$t/crontab"
out="$(c45_refresh)"
if grepq "$out" 'INFO C45-qmd-refresh' && ! grepq "$out" -E '^(WARN|OK|FAIL) +C45-qmd-refresh'; then
    pass "C45 reports an unreadable schedule without guessing whether it is armed"
else fail "C45 failed schedule lookup -> $out"; fi
printf '#!/bin/sh\necho "no crontab for tester" >&2\nexit 1\n' > "$t/crontab"
touch "$t/refresh-stamp"
out="$(c45_refresh)"
if grepq "$out" 'OK   C45-qmd-daemon' && ! grepq "$out" 'C45-qmd-refresh'; then
    pass "C45 accepts a recent refresh even when the database did not change"
else fail "C45 recent refresh -> $out"; fi
touch -r "$t/index.sqlite" "$t/refresh-stamp"
touch "$t/index.sqlite"
out="$(c45_refresh)"
if grepq "$out" 'OK   C45-qmd-daemon' && ! grepq "$out" 'C45-qmd-refresh'; then
    pass "C45 accepts a fresh index despite an old refresh stamp"
else fail "C45 fresh index with an old stamp -> $out"; fi
touch -r "$t/refresh-stamp" "$t/index.sqlite"
printf 'write\n' > "$t/index.sqlite-wal"
out="$(c45_refresh)"
if grepq "$out" 'OK   C45-qmd-daemon' && ! grepq "$out" 'C45-qmd-refresh'; then
    pass "C45 accepts a fresh nonempty WAL despite an old index and stamp"
else fail "C45 fresh WAL with an old index and stamp -> $out"; fi
touch -t 202101010000 "$t/index.sqlite-wal"
out="$(c45_refresh)"
if grepq "$out" 'WARN C45-qmd-refresh'; then
    pass "C45 warns when the nonempty WAL is newer than the index but also stale"
else fail "C45 stale nonempty WAL -> $out"; fi
mv "$t/refresh-stamp" "$t/stamp-target"
touch -t 202201010000 "$t/stamp-target"
ln -s "$t/stamp-target" "$t/refresh-stamp"
out="$(c45_refresh)"
if grepq "$out" 'WARN C45-qmd-refresh'; then
    pass "C45 uses the age of the refresh stamp even through a new symlink"
else fail "C45 symlink to a stale stamp -> $out"; fi
rm -rf "$t"

echo "== --file-issue with gh stub -> creates with resolved repo =="
t="$(mktemp -d -t himmel-doctor-issue.XXXXXX)" || exit 1; mkdir -p "$t/claude"; write_mcp_warn "$t/claude"; make_gh "$t/gh" create
out="$(PATH="$t/gh:$PATH" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C6 --file-issue --repo me/repo --no-color 2>&1)"
if grepq "$out" 'CREATE me/repo'; then pass "file-issue -> created"; else fail "file-issue -> $(printf '%s' "$out" | tail -3)"; fi
rm -rf "$t"

echo "== --file-issue dedup (existing open issue) -> skip create =="
t="$(mktemp -d -t himmel-doctor-issue.XXXXXX)" || exit 1; mkdir -p "$t/claude"; write_mcp_warn "$t/claude"; make_gh "$t/gh" exists
out="$(PATH="$t/gh:$PATH" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C6 --file-issue --repo me/repo --no-color 2>&1)"
if grepq "$out" 'already exists' && ! grepq "$out" 'CREATE'; then pass "dedup -> skipped"; else fail "dedup -> $(printf '%s' "$out" | tail -3)"; fi
rm -rf "$t"

echo "== --file-issue with gh ABSENT -> graceful, no crash =="
if PATH="$NOGH" bash -c 'git --version >/dev/null 2>&1 && jq --version >/dev/null 2>&1 && ! command -v gh >/dev/null 2>&1' 2>/dev/null; then
    t="$(mktemp -d -t himmel-doctor-issue.XXXXXX)" || exit 1; mkdir -p "$t/claude"; write_mcp_warn "$t/claude"
    out="$(PATH="$NOGH" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C6 --file-issue --repo me/repo --no-color 2>&1)"; rc=$?
    if grepq "$out" 'gh not found' && { [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; }; then pass "gh-absent -> graceful (rc=$rc)"; else fail "gh-absent -> rc=$rc; $(printf '%s' "$out" | tail -3)"; fi
    rm -rf "$t"
else
    pass "gh-absent -> (skipped: could not build a gh-less PATH on this host)"
fi

rm -rf "$t"

echo "== C1-guardrail: an existing machine-wide guard on a missing node -> FAIL, --fix leaves it =="
t="$(mktemp -d -t himmel-doctor-c1.XXXXXX)" || exit 1
write_guardrail_settings "$t/claude" "$t/gone/node"
out="$(CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C1 --fix --no-color 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" 'FAIL C1-guardrail' && grepq "$out" -F "$t/gone/node" && grep -qF "$t/gone/node" "$t/claude/settings.json"; then pass "guardrail stale node -> FAIL, settings untouched"; else fail "guardrail stale node -> rc=$rc; $(printf '%s' "$out" | grep C1-guardrail)"; fi
rm -rf "$t"

c3_run() {
    DOCTOR_MCP_PLUGINS_GLOB="$1/none/*.mcp.json" CLAUDE_DIR="$1/claude" HOME="$1/home" bash "$DOC" --only C3 --no-color 2>&1
}
c3_vault() {
    mkdir -p "$1/claude"; v="$1/home/Documents/luna"; mkdir -p "$v"
    git -C "$v" init -q 2>/dev/null; git -C "$v" config user.email t@t; git -C "$v" config user.name t
    : > "$v/.single-writer"; mkdir -p "$v/.git/info"; echo .single-writer >> "$v/.git/info/exclude"; write_settings "$1/claude" "$WRAPPER"
}

echo "== C3: stale dirty non-handover path in a single-writer vault -> WARN, no manual-commit advice =="
t="$(mktemp -d)" || exit 1; c3_vault "$t"
echo dirty > "$v/note.md"
out="$(HIMMEL_DOCTOR_C3_NOW=$(( $(date +%s) + 7200 )) c3_run "$t")"
if grepq "$out" 'WARN C3-luna' && ! grepq "$out" 'git -C .* commit'; then pass "C3 -> WARN (stale dirty non-handover)"; else fail "C3 stale -> $(printf '%s' "$out" | grep C3)"; fi
rm -rf "$t"

echo "== C3: stale dirty path in a LOCAL-ONLY vault (no remote, no sync plugin) -> WARN says commit it =="
t="$(mktemp -d)" || exit 1; c3_vault "$t"; echo dirty > "$v/note.md"
out="$(HIMMEL_DOCTOR_C3_NOW=$(( $(date +%s) + 7200 )) c3_run "$t")"
if grepq "$out" 'WARN C3-luna' && grepq "$out" -F 'commit it' && ! grepq "$out" -F 'do not hand-commit' && ! grepq "$out" -F 'sync is stuck'; then pass "C3 local-only -> commit it"; else fail "C3 local-only -> $(printf '%s' "$out" | grep -A2 C3)"; fi
rm -rf "$t"

echo "== C3: the local-only remedy sends a PR-lane path to a branch, never add -A =="
t="$(mktemp -d -t doctor-c3.XXXXXX)" || exit 1; c3_vault "$t"; echo dirty > "$v/note.md"
out="$(HIMMEL_DOCTOR_C3_NOW=$(( $(date +%s) + 7200 )) c3_run "$t")"
if grepq "$out" -F 'PR-lane' && grepq "$out" -F 'git switch -c' && ! grepq "$out" -F 'git add -A'; then pass "C3 local-only remedy -> branch for PR-lane paths"; else fail "C3 local-only branch remedy -> $(printf '%s' "$out" | grep -A2 C3)"; fi
rm -rf "$t"

echo "== C3: the local-only remedy names the opt-in key and the real arm command =="
t="$(mktemp -d "${TMPDIR:-/tmp}/doctor-c3.XXXXXX")" || exit 1; c3_vault "$t"; echo dirty > "$v/note.md"
out="$(HIMMEL_DOCTOR_C3_NOW=$(( $(date +%s) + 7200 )) c3_run "$t")"
if grepq "$out" 'WARN C3-luna' && grepq "$out" -F 'LUNA_VAULT_AUTOCOMMIT=1' && grepq "$out" -F "scripts/luna/vault-stall-cadence.sh arm --vault $v"; then pass "C3 local-only remedy -> key + arm command"; else fail "C3 local-only remedy -> $(printf '%s' "$out" | grep -A2 C3)"; fi
rm -rf "$t"

echo "== C3: stale dirty path in a vault WITH a remote -> WARN keeps the sync-stuck advice =="
t="$(mktemp -d)" || exit 1; c3_vault "$t"; git -C "$v" remote add origin https://example.invalid/luna.git; echo dirty > "$v/note.md"
out="$(HIMMEL_DOCTOR_C3_NOW=$(( $(date +%s) + 7200 )) c3_run "$t")"
if grepq "$out" 'WARN C3-luna' && grepq "$out" -F 'do not hand-commit' && ! grepq "$out" -F 'commit it'; then pass "C3 remote -> sync advice"; else fail "C3 remote -> $(printf '%s' "$out" | grep -A2 C3)"; fi
rm -rf "$t"

echo "== C3: stale dirty path in a vault with a sync plugin but no remote -> WARN keeps the sync-stuck advice =="
t="$(mktemp -d)" || exit 1; c3_vault "$t"; mkdir -p "$v/.obsidian/plugins/obsidian-github-sync"; echo dirty > "$v/note.md"
out="$(HIMMEL_DOCTOR_C3_NOW=$(( $(date +%s) + 7200 )) c3_run "$t")"
if grepq "$out" 'WARN C3-luna' && grepq "$out" -F 'do not hand-commit' && ! grepq "$out" -F 'commit it'; then pass "C3 sync plugin -> sync advice"; else fail "C3 sync plugin -> $(printf '%s' "$out" | grep -A2 C3)"; fi
rm -rf "$t"

echo "== C3: fresh dirty non-handover path -> OK =="
t="$(mktemp -d)" || exit 1; c3_vault "$t"; echo dirty > "$v/note.md"
out="$(c3_run "$t")"
if grepq "$out" 'OK  *C3-luna' && ! grepq "$out" 'WARN C3-luna'; then pass "C3 fresh dirty -> OK"; else fail "C3 fresh -> $(printf '%s' "$out" | grep C3)"; fi
rm -rf "$t"

echo "== C3: handovers/-only dirt (even old) -> OK =="
t="$(mktemp -d)" || exit 1; c3_vault "$t"; mkdir -p "$v/handovers/u/r"
echo wip > "$v/handovers/u/r/doc.md"
out="$(HIMMEL_DOCTOR_C3_NOW=$(( $(date +%s) + 7200 )) c3_run "$t")"
if grepq "$out" 'OK  *C3-luna' && ! grepq "$out" 'WARN C3-luna'; then pass "C3 handovers-only -> OK"; else fail "C3 handovers-only -> $(printf '%s' "$out" | grep C3)"; fi
rm -rf "$t"

echo "== C3: fresh dirty non-ASCII / quote-bearing names -> OK (not resolved as a missing quoted path) =="
t="$(mktemp -d)" || exit 1; c3_vault "$t"; echo dirty > "$v/café.md"; echo dirty > "$v/say \"hi\".md"
out="$(c3_run "$t")"
if grepq "$out" 'OK  *C3-luna' && ! grepq "$out" 'WARN C3-luna'; then pass "C3 escaped names -> OK"; else fail "C3 escaped names -> $(printf '%s' "$out" | grep C3)"; fi
rm -rf "$t"

echo "== C3: freshly moved file (unstaged delete + new path) after a recent commit -> OK =="
t="$(mktemp -d)" || exit 1; c3_vault "$t"; echo n > "$v/inbox.md"; touch -t 202001010000 "$v/inbox.md"
git -C "$v" add inbox.md; git -C "$v" commit -qm init; mkdir -p "$v/notes"; mv "$v/inbox.md" "$v/notes/inbox.md"
out="$(c3_run "$t")"
if grepq "$out" 'OK  *C3-luna' && ! grepq "$out" 'WARN C3-luna'; then pass "C3 fresh move -> OK"; else fail "C3 fresh move -> $(printf '%s' "$out" | grep C3)"; fi
rm -rf "$t"

echo "== C3: a leading-zero dirty window (08) is decimal on the deletion path =="
t="$(mktemp -d)" || exit 1; c3_vault "$t"; echo n > "$v/gone.md"; git -C "$v" add gone.md; git -C "$v" commit -qm init; rm "$v/gone.md"
out="$(HIMMEL_DOCTOR_C3_DIRTY_MIN=08 c3_run "$t")"
if grepq "$out" 'OK  *C3-luna' && ! grepq "$out" -F 'value too great'; then pass "C3 dirty window 08 -> decimal"; else fail "C3 dirty window 08 -> $(printf '%s' "$out" | grep -E 'C3|value too great')"; fi
rm -rf "$t"

echo "== C3: freshly staged rename of an old-mtime file -> OK (destination aged by its rename) =="
t="$(mktemp -d)" || exit 1; c3_vault "$t"; echo n > "$v/inbox.md"; touch -t 202001010000 "$v/inbox.md"
git -C "$v" add inbox.md; git -C "$v" commit -qm init; mkdir -p "$v/notes"; git -C "$v" mv inbox.md notes/inbox.md
out="$(c3_run "$t")"
if grepq "$out" 'OK  *C3-luna' && ! grepq "$out" 'WARN C3-luna'; then pass "C3 fresh rename -> OK"; else fail "C3 fresh rename -> $(printf '%s' "$out" | grep C3)"; fi
rm -rf "$t"

echo "== C3: deletion when the vault's last commit is older than the window -> WARN =="
t="$(mktemp -d)" || exit 1; c3_vault "$t"; echo n > "$v/gone.md"; git -C "$v" add gone.md
GIT_AUTHOR_DATE=2020-01-01T00:00:00Z GIT_COMMITTER_DATE=2020-01-01T00:00:00Z git -C "$v" commit -qm init; rm "$v/gone.md"
out="$(c3_run "$t")"
if grepq "$out" 'WARN C3-luna.*gone.md'; then pass "C3 old deletion -> WARN"; else fail "C3 old deletion -> $(printf '%s' "$out" | grep C3)"; fi
rm -rf "$t"

echo "== C4: forge decided on the origin's HOST, not a URL substring (fixtures/forge-origins.tsv) =="
_c4_body="$(awk '/^check_c4\(\)/{found=1} found{print} found && /^\}$/{exit}' "$DOC")"
_c4_tsv="$REPO_ROOT/scripts/lib/fixtures/forge-origins.tsv"
_c4_repo="$(mktemp -d "${TMPDIR:-/tmp}/c4-forge.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
git init -q "$_c4_repo"
c4_run() {
    git -C "$_c4_repo" remote remove origin 2>/dev/null
    git -C "$_c4_repo" remote add origin "$1"
    # shellcheck disable=SC2016  # the script text is meant to expand in the child shell
    ( cd "$_c4_repo" && env -u FORGE ${2:+FORGE="$2"} REPO_ROOT="$REPO_ROOT" bash -c \
        'set -uo pipefail; emit() { printf "%s %s\n" "$1" "$2"; }; '"$_c4_body"'; check_c4' 2>&1 )
}
_c4_n=0
while IFS=$'\t' read -r _c4_want _c4_url; do
    case "$_c4_want" in ''|'#'*) continue ;; esac
    _c4_got="$(c4_run "$_c4_url")"
    # shellcheck disable=SC2016  # $1 expands in the child shell
    _c4_fd="$(cd "$_c4_repo" && env -u FORGE bash -c '. "$1/scripts/lib/forge.sh"; forge_detect 2>/dev/null' _ "$REPO_ROOT")" || true
    [ -n "$_c4_fd" ] || _c4_fd=none
    if [ -z "$_c4_got" ]; then pass "C4 '$_c4_url' ($_c4_want) -> nothing"; else fail "C4 '$_c4_url' ($_c4_want) -> expected nothing, got '$_c4_got'"; fi
    if [ "$_c4_fd" != "$_c4_want" ]; then fail "C4 '$_c4_url': forge_detect says '$_c4_fd', fixture says '$_c4_want'"; fi
    _c4_n=$((_c4_n+1))
done < "$_c4_tsv"
if [ "$_c4_n" -ge 30 ]; then pass "C4 origin table was read ($_c4_n cases)"; else fail "C4 origin table was read: only $_c4_n cases from $_c4_tsv"; fi
git -C "$_c4_repo" config himmel.forge bitbucket
_c4_got="$(c4_run 'https://bitbucket.org/t/r.git' github)"
git -C "$_c4_repo" config --unset himmel.forge
if [ "$_c4_got" = "INFO C4-forge" ]; then pass "C4 names a project that is still set to Bitbucket"; else fail "C4 names a project that is still set to Bitbucket -> '$_c4_got'"; fi
_c4_got="$(c4_run 'https://github.com/o/r.git' bitbucket)"
if [ "$_c4_got" = "INFO C4-forge" ]; then pass "C4 names a leftover FORGE=bitbucket"; else fail "C4 names a leftover FORGE=bitbucket -> '$_c4_got'"; fi
rm -rf "$_c4_repo"

echo "== issue repo: resolve_issue_repo decides on the origin's HOST, not a URL substring =="
_ri_body="$(awk '/^resolve_issue_repo\(\)/{found=1} found{print} found && /^\}$/{exit}' "$DOC")"
_ri_repo="$(mktemp -d "${TMPDIR:-/tmp}/ri-forge.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
git init -q "$_ri_repo"
ri_run() {
    git -C "$_ri_repo" remote remove origin 2>/dev/null
    git -C "$_ri_repo" remote add origin "$1"
    # shellcheck disable=SC2016  # the script text is meant to expand in the child shell
    # scp-like origins under test (git@github.com: -> https://github.com/) before they are read.
    ( cd "$_ri_repo" && env -u FORGE -u HIMMEL_DOCTOR_ISSUE_REPO GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null ${2:+FORGE="$2"} REPO_ROOT="$REPO_ROOT" bash -c \
        'set -uo pipefail; REPO_FLAG=""; '"$_ri_body"'; if r="$(resolve_issue_repo)"; then printf "%s\n" "$r"; else echo none; fi' 2>/dev/null )
}
_ri_n=0
while IFS=$'\t' read -r _ri_want _ri_url; do
    case "$_ri_want" in ''|'#'*) continue ;; esac
    _ri_got="$(ri_run "$_ri_url")"
    if [ "$_ri_got" = "$_ri_want" ]; then pass "issue repo '$_ri_url' -> $_ri_got"; else fail "issue repo '$_ri_url' -> expected '$_ri_want', got '$_ri_got'"; fi
    _ri_n=$((_ri_n+1))
done <<'ROWS'
o/r	https://github.com/o/r.git
o/r	https://github.com/o/r
o/r	https://github.com/o/r/
o/r	https://user:tok@github.com/o/r.git
o/r	https://github.com:443/o/r.git
o/r	ssh://git@github.com/o/r.git
o/r	ssh://git@ssh.github.com:443/o/r.git
o/r	git@github.com:o/r.git
o/r	github.com:o/r.git
O/R	https://GitHub.COM/O/R.git
o/r	https://github.com/o/r/github.com/x
bitbucket.org/widgets	https://github.com/bitbucket.org/widgets.git
o/r	https://github.com./o/r.git
o/r	https://github.com.:443/o/r.git
o/r	ssh://git@ssh.github.com.:443/o/r.git
o/r	git@github.com.:o/r.git
o/r	github.com.:o/r.git
none	https://evil.example/github.com/x/y
none	https://user@evil.example/u@github.com:o/r.git
none	git@evil.example:github.com/x/y.git
none	https://notgithub.com/o/r.git
none	git@notgithub.com:o/r.git
none	https://github.com.example.net/o/r.git
none	https://github.com../o/r.git
none	https://github.example.com/o/r.git
none	https://gitlab.com/github.com/o/r.git
none	https://bitbucket.org/github.com/x/y
none	git@bitbucket.org:github.com/x/y.git
none	/srv/git/github.com/o/r.git
none	file:///srv/git/github.com/o/r.git
none	github.com/o/r.git
none	git@github.com:o/r.git://y
none	https://github.com/o/r.git://y
none	https://github.com/o
ROWS
if [ "$_ri_n" -ge 30 ]; then pass "issue repo origin table was read ($_ri_n cases)"; else fail "issue repo origin table was read: only $_ri_n cases"; fi
_ri_m=0
while IFS=$'\t' read -r _ri_want _ri_url; do
    case "$_ri_want" in ''|'#'*) continue ;; esac
    _ri_got="$(ri_run "$_ri_url")"
    if [ "$_ri_want" = github ]; then
        case "$_ri_got" in none|'') fail "issue repo forge-table github '$_ri_url' -> '$_ri_got'" ;; *) pass "issue repo forge-table github '$_ri_url' -> $_ri_got" ;; esac
    elif [ "$_ri_got" = none ]; then pass "issue repo forge-table $_ri_want '$_ri_url' -> none"; else fail "issue repo forge-table $_ri_want '$_ri_url' -> expected none, got '$_ri_got'"; fi
    _ri_m=$((_ri_m+1))
done < "$REPO_ROOT/scripts/lib/fixtures/forge-origins.tsv"
if [ "$_ri_m" -ge 30 ]; then pass "issue repo forge table was read ($_ri_m cases)"; else fail "issue repo forge table was read: only $_ri_m cases"; fi
_ri_got="$(ri_run 'https://github.com/o/r.git' bitbucket)"
if [ "$_ri_got" = o/r ]; then pass "issue repo ignores an inherited FORGE (github origin)"; else fail "issue repo ignores an inherited FORGE (github origin) -> '$_ri_got'"; fi
_ri_got="$(ri_run 'https://bitbucket.org/t/r.git' github)"
if [ "$_ri_got" = none ]; then pass "issue repo ignores an inherited FORGE (bitbucket origin)"; else fail "issue repo ignores an inherited FORGE (bitbucket origin) -> '$_ri_got'"; fi
rm -rf "$_ri_repo"

echo "== C26: no salus vault -> OK skipped =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c26.XXXXXX")"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C26 --no-color 2>&1)"
if grepq "$out" 'OK   C26-salus-marker' && grepq "$out" 'no salus vault found'; then pass "C26 -> OK (no vault)"; else fail "C26 no-vault -> $(printf '%s' "$out" | grep C26)"; fi
rm -rf "$t"

echo "== C26: salus vault with no .salus-profile -> OK skipped (not a salus deployment) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c26.XXXXXX")"; mkdir -p "$t/claude"; v="$t/home/Documents/salus"; mkdir -p "$v"
write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C26 --no-color 2>&1)"
if grepq "$out" 'OK   C26-salus-marker' && grepq "$out" 'not a salus-profile deployment'; then pass "C26 -> OK (no .salus-profile)"; else fail "C26 no-profile -> $(printf '%s' "$out" | grep C26)"; fi
rm -rf "$t"

echo "== C26: .salus-profile present, .salus absent -> WARN (armed-but-inert) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c26.XXXXXX")"; mkdir -p "$t/claude"; v="$t/home/Documents/salus"; mkdir -p "$v"
: > "$v/.salus-profile"
write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C26 --no-color 2>&1)"
if grepq "$out" 'WARN C26-salus-marker' && grepq "$out" 'armed-but-inert'; then pass "C26 -> WARN (profile without .salus)"; else fail "C26 profile-only -> $(printf '%s' "$out" | grep C26)"; fi
rm -rf "$t"

echo "== C26: both .salus-profile and .salus present -> OK armed =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c26.XXXXXX")"; mkdir -p "$t/claude"; v="$t/home/Documents/salus"; mkdir -p "$v"
: > "$v/.salus-profile"; : > "$v/.salus"
write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C26 --no-color 2>&1)"
if grepq "$out" 'OK   C26-salus-marker' && grepq "$out" 'PHI guards are armed'; then pass "C26 -> OK (both markers present)"; else fail "C26 both-markers -> $(printf '%s' "$out" | grep C26)"; fi
rm -rf "$t"

echo "== C27: no claude-glm config dir -> OK skipped =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c27.XXXXXX")"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C27 --no-color 2>&1)"
if grepq "$out" 'OK   C27-guard-signals' && grepq "$out" 'declared here'; then pass "C27 -> OK (no config dir)"; else fail "C27 no-dir -> $(printf '%s' "$out" | grep C27)"; fi
rm -rf "$t"

echo "== C27: config dir present, no phi-roots/egress-denylist files -> OK skipped =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c27.XXXXXX")"; mkdir -p "$t/claude"; mkdir -p "$t/home/.config/claude-glm"
write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C27 --no-color 2>&1)"
if grepq "$out" 'OK   C27-guard-signals' && grepq "$out" 'readable regular files'; then pass "C27 -> OK (nothing declared)"; else fail "C27 empty-dir -> $(printf '%s' "$out" | grep C27)"; fi
rm -rf "$t"

echo "== C27: readable phi-roots + egress-denylist -> OK =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c27.XXXXXX")"; mkdir -p "$t/claude"; mkdir -p "$t/home/.config/claude-glm"
: > "$t/home/.config/claude-glm/phi-roots"; : > "$t/home/.config/claude-glm/egress-denylist"
write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C27 --no-color 2>&1)"
if grepq "$out" 'OK   C27-guard-signals' && grepq "$out" 'readable regular files'; then pass "C27 -> OK (both readable)"; else fail "C27 readable -> $(printf '%s' "$out" | grep C27)"; fi
rm -rf "$t"

echo "== C27: phi-roots exists but is a directory (not a readable regular file) -> WARN (inert signal) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c27.XXXXXX")"; mkdir -p "$t/claude"
mkdir -p "$t/home/.config/claude-glm/phi-roots"
write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C27 --no-color 2>&1)"
if grepq "$out" 'WARN C27-guard-signals' && grepq "$out" 'not a readable regular file'; then pass "C27 -> WARN (phi-roots is a directory)"; else fail "C27 unreadable -> $(printf '%s' "$out" | grep C27)"; fi
rm -rf "$t"

c27_row() {
    HIMMEL_DOCTOR_ROOT="$REPO_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$1/none/*.mcp.json" CLAUDE_DIR="$1/claude" HOME="$1/home" bash "$DOC" --only C27 --no-color 2>&1 | grep -A1 'C27-guard-signals'
}
c27_fixture() {
    local d
    d="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c27.XXXXXX")" || exit 1
    mkdir -p "$d/claude" "$d/home/.config/claude-glm" "$d/home/.config/himmel/phi"
    write_settings "$d/claude" "$WRAPPER"
    printf '%s' "$d"
}

echo "== C27: a root only under the old path -> WARN that forbids removing it =="
t="$(c27_fixture)" || exit 1; rmdir "$t/home/.config/himmel/phi"; printf '/synthetic/phi\n' > "$t/home/.config/claude-glm/phi-roots"
out="$(c27_row "$t")"
if grepq "$out" 'WARN C27-guard-signals' && grepq "$out" 'stays authoritative' && grepq "$out" 'Do NOT move or remove' && grepq "$out" 'no action is needed' && ! grepq "$out" -i 'copy'; then pass "C27 -> WARN (old only, keep it, no copy advice)"; else fail "C27 old-only -> $out"; fi
rm -rf "$t"

echo "== C27: a root only under the neutral dir -> FAIL, not enforced =="
t="$(c27_fixture)" || exit 1; printf '/synthetic/phi\n' > "$t/home/.config/himmel/phi/phi-roots"
out="$(c27_row "$t")"
if grepq "$out" 'FAIL C27-guard-signals' && grepq "$out" 'NOT enforced' && grepq "$out" '1 PHI root'; then pass "C27 -> FAIL (neutral only)"; else fail "C27 neutral-only -> $out"; fi
rm -rf "$t"

echo "== C27: both dirs but the neutral list has an extra root -> FAIL counts it =="
t="$(c27_fixture)" || exit 1; printf '/synthetic/phi\n/synthetic/extra\n' > "$t/home/.config/himmel/phi/phi-roots"; printf '/synthetic/phi\n' > "$t/home/.config/claude-glm/phi-roots"
out="$(c27_row "$t")"
if grepq "$out" 'FAIL C27-guard-signals' && grepq "$out" '1 PHI root'; then pass "C27 -> FAIL (extra neutral root)"; else fail "C27 extra-root -> $out"; fi
rm -rf "$t"

echo "== C27: no list entry appears anywhere in the doctor's output (--file-issue can post it) =="
t="$(c27_fixture)" || exit 1; printf '/synthetic/phi\n/synthetic/extra\n' > "$t/home/.config/himmel/phi/phi-roots"; printf '/synthetic/phi\n' > "$t/home/.config/claude-glm/phi-roots"
out="$(HIMMEL_DOCTOR_ROOT="$REPO_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --no-color 2>&1)"
if grepq "$out" 'FAIL C27-guard-signals' && ! grepq "$out" '/synthetic/'; then pass "C27 -> no list entry in the output"; else fail "C27 entry-leak -> $(printf '%s' "$out" | grep -A1 C27)"; fi
rm -rf "$t"

echo "== C27: both dirs hold the same roots -> OK =="
t="$(c27_fixture)" || exit 1; printf '/synthetic/phi\n' > "$t/home/.config/himmel/phi/phi-roots"; printf '/synthetic/phi\n' > "$t/home/.config/claude-glm/phi-roots"
out="$(c27_row "$t")"
if grepq "$out" 'OK   C27-guard-signals' && grepq "$out" 'readable regular files'; then pass "C27 -> OK (mirrored)"; else fail "C27 mirrored -> $out"; fi
rm -rf "$t"

echo "== C27: an unreadable neutral list -> FAIL =="
t="$(c27_fixture)" || exit 1; mkdir -p "$t/home/.config/himmel/phi/phi-roots"
out="$(c27_row "$t")"
if grepq "$out" 'FAIL C27-guard-signals' && grepq "$out" 'cannot be read'; then pass "C27 -> FAIL (unreadable neutral list)"; else fail "C27 unreadable-neutral -> $out"; fi
rm -rf "$t"

echo "== C27: a plain file where the neutral dir belongs -> FAIL, never skipped =="
t="$(c27_fixture)" || exit 1; rm -rf "$t/home/.config/claude-glm"; rmdir "$t/home/.config/himmel/phi"; : > "$t/home/.config/himmel/phi"
out="$(c27_row "$t")"
if grepq "$out" 'FAIL C27-guard-signals' && grepq "$out" 'cannot be read'; then pass "C27 -> FAIL (neutral dir is a file)"; else fail "C27 neutral-file -> $out"; fi
rm -rf "$t"

echo "== C27: a locked parent of the neutral dir and no old dir -> FAIL, never skipped =="
t="$(c27_fixture)" || exit 1; rm -rf "$t/home/.config/claude-glm"; rmdir "$t/home/.config/himmel/phi"
if chmod 000 "$t/home/.config/himmel" 2>/dev/null && [ ! -x "$t/home/.config/himmel" ]; then
    out="$(c27_row "$t")"
    if grepq "$out" 'FAIL C27-guard-signals' && grepq "$out" 'cannot be read'; then pass "C27 -> FAIL (locked parent of the neutral dir)"; else fail "C27 locked-parent -> $out"; fi
else
    echo "  SKIP  C27 locked-parent case (chmod 000 did not deny access on this fs/user)"
fi
chmod 755 "$t/home/.config/himmel" 2>/dev/null
rm -rf "$t"

echo "== C6: bare-interpreter MCP server -> WARN =="
t="$(mktemp -d)"; mkdir -p "$t/claude"
cat > "$t/claude/settings.json" <<'EOF'
{ "mcpServers": { "obsidian-vault": { "command": "uvx", "args": ["mcp-obsidian"] } }, "hooks": {} }
EOF
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C6 --no-color 2>&1)"
if grepq "$out" 'WARN C6-mcp' && grepq "$out" 'obsidian-vault(uvx)'; then pass "C6 -> WARN (uvx)"; else fail "C6 -> $(printf '%s' "$out" | grep C6)"; fi
rm -rf "$t"

echo "== C6: absolute-command MCP server -> OK =="
t="$(mktemp -d)"; mkdir -p "$t/claude"
cat > "$t/claude/settings.json" <<'EOF'
{ "mcpServers": { "x": { "command": "/usr/local/bin/foo" } }, "hooks": {} }
EOF
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C6 --no-color 2>&1)"
if grepq "$out" 'OK   C6-mcp'; then pass "C6 -> OK (absolute)"; else fail "C6 -> $(printf '%s' "$out" | grep C6)"; fi
rm -rf "$t"

echo "== C6: a plugin .mcp.json under a path with a space is still scanned -> WARN =="
t="$(mktemp -d)" || exit 1; mkdir -p "$t/claude" "$t/plug ins/p1"
printf '{ "hooks": {} }\n' > "$t/claude/settings.json"
printf '{ "mcpServers": { "spaced": { "command": "uvx" } } }\n' > "$t/plug ins/p1/.mcp.json"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/plug ins/*/.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C6 --no-color 2>&1)"
if grepq "$out" 'WARN C6-mcp' && grepq "$out" -F 'spaced(uvx)'; then pass "C6 -> WARN (path with a space)"; else fail "C6 spaced path -> $(printf '%s' "$out" | grep C6)"; fi
rm -rf "$t"

echo "== C6-hooks: bare deno hook on a host without deno -> WARN =="
if PATH="$TOOLS_PATH" bash -c '! command -v deno >/dev/null 2>&1' 2>/dev/null; then
    t="$(mktemp -d)"; mkdir -p "$t/claude"
    cat > "$t/claude/settings.json" <<'EOF'
{ "mcpServers": {}, "hooks": { "SessionEnd": [ { "hooks": [ { "type": "command", "command": "deno run \"/x/end-session-wiki.ts\"", "shell": "bash" } ] } ] } }
EOF
    out="$(PATH="$TOOLS_PATH" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$t/none" FNM_DIR="$t/none" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C6 --no-color 2>&1)"
    if grepq "$out" 'WARN C6-hooks' && grepq "$out" 'deno'; then pass "C6-hooks -> WARN (deno absent)"; else fail "C6-hooks -> $(printf '%s' "$out" | grep C6-hooks)"; fi
    rm -rf "$t"
else
    pass "C6-hooks -> WARN (skipped: deno present under TOOLS_PATH on this host)"
fi

echo "== C6-hooks: wrapper-routed hook (leading bash) -> OK =="
t="$(mktemp -d)"; mkdir -p "$t/claude"
cat > "$t/claude/settings.json" <<'EOF'
{ "mcpServers": {}, "hooks": { "SessionEnd": [ { "hooks": [ { "type": "command", "command": "bash \"/x/scripts/lib/run-node.sh\" \"/x/end-session-wiki.js\"", "shell": "bash" } ] } ] } }
EOF
out="$(PATH="$TOOLS_PATH" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$t/none" FNM_DIR="$t/none" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C6 --no-color 2>&1)"
if grepq "$out" 'OK   C6-hooks'; then pass "C6-hooks -> OK (wrapper-routed)"; else fail "C6-hooks -> $(printf '%s' "$out" | grep C6-hooks)"; fi
rm -rf "$t"

make_wt_repo() {
    local d="$1"
    mkdir -p "$d"
    git -C "$d" init -q
    git -C "$d" config user.email t@t
    git -C "$d" config user.name t
    printf 'init\n' > "$d/README.md"
    git -C "$d" add README.md
    git -C "$d" commit -q -m "init"
}

make_gh_stub() {
    local d="$1" merged_branch="$2"
    mkdir -p "$d"
    if [ "$merged_branch" = "FAIL" ]; then
        printf '#!/bin/sh\nexit 1\n' > "$d/gh"
    else
        cat > "$d/gh" <<EOF
#!/bin/sh
# Stub for: gh api graphql ... -f bN=BRANCH (C7's batched lookup). C7_STUB_DROP
# names a branch GitHub leaves unanswered, C7_STUB_FAIL one whose lookup fails.
[ "\$1" = api ] || exit 9
echo call >> "$d/calls"
for a in "\$@"; do
    [ -z "\${C7_STUB_FAIL:-}" ] || [ "\${a#b*=}" != "\$C7_STUB_FAIL" ] || exit 1
done
printf '{"data":{"repository":{'
sep=
for a in "\$@"; do
    case "\$a" in b[0-9]*=*) ;; *) continue ;; esac
    v=\${a#*=}
    [ "\$v" != "\${C7_STUB_DROP:-}" ] || continue
    c=0; [ "\$v" != "$merged_branch" ] || c=1
    printf '%s"%s":{"totalCount":%s}' "\$sep" "\${a%%=*}" "\$c"
    sep=,
done
echo '}}}'
EOF
    fi
    chmod +x "$d/gh"
}

echo "== C7: merged-PR worktree -> WARN C7-shipped =="
t="$(mktemp -d)"
make_wt_repo "$t/repo"
_defbranch="$(git -C "$t/repo" rev-parse --abbrev-ref HEAD)"
git -C "$t/repo" checkout -q -b feat/shipped
git -C "$t/repo" checkout -q "$_defbranch"
git -C "$t/repo" worktree add -q "$t/wt-shipped" "feat/shipped"
make_gh_stub "$t/stub" "feat/shipped"
write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_WORKTREE_ROOT="$t/repo" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    FORGE=github GH_CMD="$t/stub/gh" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" \
    bash "$DOC" --only C7 --no-color 2>&1)"
if grepq "$out" 'WARN' && grepq "$out" 'C7-shipped' && grepq "$out" 'feat/shipped'; then
    pass "C7 -> WARN (merged branch flagged)"
else
    fail "C7 -> expected WARN C7-shipped feat/shipped; got: $(printf '%s' "$out" | grep C7)"
fi
rm -rf "$t"

echo "== C7: untracked-only merged-PR worktree -> WARN C7-shipped with the UNTRACKED remediation =="
t="$(mktemp -d)"
make_wt_repo "$t/repo"
_defbranch1c="$(git -C "$t/repo" rev-parse --abbrev-ref HEAD)"
git -C "$t/repo" checkout -q -b feat/shipped-untracked
git -C "$t/repo" checkout -q "$_defbranch1c"
git -C "$t/repo" worktree add -q "$t/wt-shipped-untracked" "feat/shipped-untracked"
printf 'a forgotten spec\n' > "$t/wt-shipped-untracked/FORGOTTEN-SPEC.md"
make_gh_stub "$t/stub" "feat/shipped-untracked"
write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_WORKTREE_ROOT="$t/repo" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    FORGE=github GH_CMD="$t/stub/gh" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" \
    bash "$DOC" --only C7 --no-color 2>&1)"
if grepq "$out" 'WARN' && grepq "$out" 'C7-shipped' && grepq "$out" 'feat/shipped-untracked' \
    && grepq "$out" 'has UNTRACKED files' && grepq "$out" 'dry-run'; then
    pass "C7 -> WARN (untracked-only merged branch gets the UNTRACKED remediation)"
else
    fail "C7 -> expected the UNTRACKED remediation for feat/shipped-untracked; got: $(printf '%s' "$out" | grep C7)"
fi
rm -rf "$t"

echo "== C7: dirty merged-PR worktree -> WARN C7-shipped with 'will refuse' remediation =="
t="$(mktemp -d)"
make_wt_repo "$t/repo"
_defbranch1b="$(git -C "$t/repo" rev-parse --abbrev-ref HEAD)"
git -C "$t/repo" checkout -q -b feat/shipped-dirty
git -C "$t/repo" checkout -q "$_defbranch1b"
git -C "$t/repo" worktree add -q "$t/wt-shipped-dirty" "feat/shipped-dirty"
printf 'uncommitted\n' >> "$t/wt-shipped-dirty/README.md"
make_gh_stub "$t/stub" "feat/shipped-dirty"
write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_WORKTREE_ROOT="$t/repo" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    FORGE=github GH_CMD="$t/stub/gh" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" \
    bash "$DOC" --only C7 --no-color 2>&1)"
if grepq "$out" 'WARN' && grepq "$out" 'C7-shipped' && grepq "$out" 'feat/shipped-dirty' \
    && grepq "$out" 'refuses to prune it' && grepq "$out" 'do NOT just commit in place'; then
    pass "C7 -> WARN (dirty merged branch gets the 'will refuse' remediation)"
else
    fail "C7 -> expected WARN C7-shipped feat/shipped-dirty with dirty-worktree remediation; got: $(printf '%s' "$out" | grep C7)"
fi
rm -rf "$t"

echo "== C7: no merged worktrees -> OK C7-shipped =="
t="$(mktemp -d)"
make_wt_repo "$t/repo"
_defbranch2="$(git -C "$t/repo" rev-parse --abbrev-ref HEAD)"
git -C "$t/repo" checkout -q -b feat/not-merged
git -C "$t/repo" checkout -q "$_defbranch2"
git -C "$t/repo" worktree add -q "$t/wt-live" "feat/not-merged"
make_gh_stub "$t/stub" "__no_match__"
write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_WORKTREE_ROOT="$t/repo" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    FORGE=github GH_CMD="$t/stub/gh" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" \
    bash "$DOC" --only C7 --no-color 2>&1)"
if grepq "$out" 'OK   C7-shipped'; then
    pass "C7 -> OK (no merged worktrees)"
else
    fail "C7 -> expected OK C7-shipped; got: $(printf '%s' "$out" | grep C7)"
fi
rm -rf "$t"

echo "== C7: forge-error -> INFO C7-shipped skipped =="
t="$(mktemp -d)"
make_wt_repo "$t/repo"
_defbranch3="$(git -C "$t/repo" rev-parse --abbrev-ref HEAD)"
git -C "$t/repo" checkout -q -b feat/unreachable
git -C "$t/repo" checkout -q "$_defbranch3"
git -C "$t/repo" worktree add -q "$t/wt-unreachable" "feat/unreachable"
make_gh_stub "$t/stub" "FAIL"
write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_WORKTREE_ROOT="$t/repo" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    FORGE=github GH_CMD="$t/stub/gh" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" \
    bash "$DOC" --only C7 --no-color 2>&1)"
if grepq "$out" 'INFO' && grepq "$out" 'C7-shipped' && grepq "$out" 'skipped'; then
    pass "C7 -> INFO (forge unreachable)"
else
    fail "C7 -> expected INFO C7-shipped skipped; got: $(printf '%s' "$out" | grep C7)"
fi
rm -rf "$t"

echo "== C7: locked worktree with merged branch -> NOT flagged =="
t="$(mktemp -d)"
make_wt_repo "$t/repo"
_defbranch4="$(git -C "$t/repo" rev-parse --abbrev-ref HEAD)"
git -C "$t/repo" checkout -q -b feat/locked-merged
git -C "$t/repo" checkout -q "$_defbranch4"
git -C "$t/repo" worktree add -q "$t/wt-locked" "feat/locked-merged"
git -C "$t/repo" worktree lock "$t/wt-locked" 2>/dev/null || true
make_gh_stub "$t/stub" "feat/locked-merged"
write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_WORKTREE_ROOT="$t/repo" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    FORGE=github GH_CMD="$t/stub/gh" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" \
    bash "$DOC" --only C7 --no-color 2>&1)"
if grepq "$(printf '%s' "$out" | grep 'WARN')" 'C7-shipped'; then
    fail "C7 -> locked worktree must not be flagged; got WARN"
else
    pass "C7 -> locked worktree not flagged"
fi
rm -rf "$t"

echo "== C7: one lookup per 100 branches, a partial answer, the probe deadline =="
t="$(. "$REPO_ROOT/scripts/lib/prim.sh" && tmpdir)" || { fail "C7: tmpdir failed"; exit 1; }
make_wt_repo "$t/repo"
for i in $(seq 1 101); do
    git -C "$t/repo" worktree add -q --no-checkout -b "feat/b$i" "$t/wt$i"
done
make_gh_stub "$t/stub" "feat/b99"
write_settings "$t/claude" "$WRAPPER"
c7_run() {
    env DOCTOR_WORKTREE_ROOT="$t/repo" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
        FORGE=github GH_CMD="$t/stub/gh" CLAUDE_DIR="$t/claude" HOME="$t/home" \
        C7_STUB_DROP="" C7_STUB_FAIL="" "$@" bash "$DOC" --only C7 --no-color 2>&1
}
out="$(c7_run)"
calls="$(wc -l < "$t/stub/calls" | tr -d ' ')"
if [ "$calls" = 2 ] && grepq "$out" -F '(branch feat/b99) maps to a MERGED PR'; then pass "C7 101 branches -> 2 lookups, the second page is read"; else fail "C7 pages: calls=$calls; $(printf '%s' "$out" | grep C7)"; fi
out="$(c7_run C7_STUB_DROP=feat/b5)"
if grepq "$out" -F 'WARN C7-shipped: merged-PR worktree scan is not judged healthy: looked at 100 of 101 branches' && ! grepq "$out" 'OK   C7'; then pass "C7 an unanswered name -> WARN, never OK"; else fail "C7 partial: $(printf '%s' "$out" | grep C7)"; fi
out="$(c7_run C7_STUB_FAIL=feat/b1)"
if grepq "$out" -F '(branch feat/b99) maps to a MERGED PR' && grepq "$out" -F 'looked at 1 of 101 branches'; then pass "C7 a failed first lookup -> the next page is still read"; else fail "C7 failed page: $(printf '%s' "$out" | grep C7)"; fi
out="$(c7_run DOCTOR_C7_PROBE_SECS=09)"
if grepq "$out" -F '(branch feat/b99) maps to a MERGED PR' && ! grepq "$out" -F 'state not read'; then pass "C7 a probe limit with a leading zero is a decimal number"; else fail "C7 leading zero: $(printf '%s' "$out" | grep -A1 C7)"; fi
out="$(c7_run DOCTOR_C7_PROBE_SECS=0)"
if grepq "$out" -F '(branch feat/b99) maps to a MERGED PR' && grepq "$out" -F 'state not read'; then pass "C7 past the probe deadline -> still warned, state not read"; else fail "C7 deadline: $(printf '%s' "$out" | grep -A1 C7)"; fi
rm -rf "$t"

echo "== C7 STATIC: check_c7 body must not contain destructive git verbs =="
_c7_body="$(awk '/^check_c7\(\)/{found=1} found{print} found && /^\}$/{exit}' "$DOC")"
_static_fail=0
for _verb in "worktree remove" "branch -D" " push " " reset " " checkout " "rm " "git clean" "clean -"; do
    if grepq "$_c7_body" -F "$_verb"; then
        fail "C7 STATIC: found forbidden verb '$_verb' in check_c7 body"
        _static_fail=1
    fi
done
if [ "$_static_fail" -eq 0 ]; then
    pass "C7 STATIC: no destructive verbs in check_c7 body"
fi

echo "== C8: model names in timed jobs and the first judge =="
t="$(mktemp -d)" || exit 1 # prim-ok: removed at the end of this block
mkdir -p "$t/claude" "$t/home/.claude/x-cadence" "$t/home/.himmel/state"; write_settings "$t/claude" "$WRAPPER"
printf '%s\n' '{"version":1,"updated":"2026-12-01","family_defaults":{"gpt":"gpt-6.2-sol"},"models":[{"id":"gpt-6.2-sol","family":"gpt","line":"gpt:sol","version":"6.2","status":"current"},{"id":"gpt-6.1-sol","family":"gpt","line":"gpt:sol","version":"6.1","status":"selectable"}]}' > "$t/sm.json"
c8m() {
    printf '#!/bin/sh\nrun --model %s\n' "$2" > "$t/home/.claude/x-cadence/x.sh"
    printf '{"judge_fallback":{"order":[{"provider":"openai","model":"%s"}]}}\n' "$1" > "$t/home/.himmel/state/lane-policy.json"
    c8m_run
}
c8m_run() {
    SUPPORTED_MODELS_FILE="$t/sm.json" CLAUDE_DIR="$t/claude" HOME="$t/home" RESOLVE_NODE_PROBE_DIRS="$FAKENODE" \
        DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" bash "$DOC" --only C8 --root "$REPO_ROOT" --no-color > "$t/out" 2>&1 \
        || { echo "doctor rc=$?"; return; }
    cat "$t/out"
}
c8m_job() {
    printf '#!/bin/sh\n%s\n' "$1" > "$t/home/.claude/x-cadence/x.sh"
    c8m_run
}
out="$(c8m gpt-6.2-sol gpt-6.2-sol)"
if grepq "$out" 'OK   C8-cadence: the first judge and every timed job name a current model'; then pass "C8 models -> OK when both are current"; else fail "C8 models current -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m gpt-6.2-sol "'gpt-6.1-sol'")"
if grepq "$out" 'WARN C8-cadence: models that are not current: x-cadence/x.sh names gpt-6.1-sol'; then pass "C8 models -> WARN on an old model in a timed job"; else fail "C8 models old job -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m gpt-6.1-sol gpt-6.2-sol)"
if grepq "$out" 'WARN C8-cadence: models that are not current: the first judge names gpt-6.1-sol'; then pass "C8 models -> WARN on an old first judge"; else fail "C8 models old judge -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m gpt-6.2-sol "\"\$MODEL\"")"
if grepq "$out" 'INFO C8-cadence: model names not checked: x-cadence/x.sh names no readable model'; then pass "C8 models -> not checked for a variable"; else fail "C8 models variable -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m gpt-6.2-sol 'gpt-6.2-sol # was --model gpt-6.1-sol')"
if grepq "$out" 'OK   C8-cadence: the first judge and every timed job name a current model'; then pass "C8 models -> a comment names no model"; else fail "C8 models comment -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m gpt-6.2-sol "$(printf '\\\n  gpt-6.2-sol')")"
if grepq "$out" 'OK   C8-cadence: the first judge and every timed job name a current model'; then pass "C8 models -> reads a continued line"; else fail "C8 models continued -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m gpt-6.2-sol '')"
if grepq "$out" 'x-cadence/x.sh names no readable model'; then pass "C8 models -> not checked for an empty model"; else fail "C8 models empty -> $(printf '%s' "$out" | grep C8)"; fi
printf '#!/bin/sh\n/opt/bin/claude -p go\n' > "$t/home/.claude/x-cadence/x.sh"
out="$(c8m_run)"
if grepq "$out" 'x-cadence/x.sh calls claude with no --model' && ! grepq "$out" 'name a current model'; then pass "C8 models -> not checked for the CLI default"; else fail "C8 models default -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m_job 'exec claude -p go')"
if grepq "$out" 'x-cadence/x.sh calls claude with no --model'; then pass "C8 models -> sees an exec claude call"; else fail "C8 models exec -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m_job 'claude -p one && claude -p two --model gpt-6.2-sol')"
if grepq "$out" 'x-cadence/x.sh calls claude with no --model'; then pass "C8 models -> judges each command of a line"; else fail "C8 models two calls -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m_job "$(printf 'cat <<EOF\nIt%ss time\nEOF\n# run --model gpt-6.1-sol\nrun --model gpt-6.2-sol' "'")")"
if grepq "$out" 'OK   C8-cadence: the first judge and every timed job name a current model'; then pass "C8 models -> a heredoc body is not read"; else fail "C8 models heredoc -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m_job "run -p 'Document the --model option' --model gpt-6.2-sol")"
if grepq "$out" 'OK   C8-cadence: the first judge and every timed job name a current model'; then pass "C8 models -> a prompt names no model"; else fail "C8 models prompt -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m_job "run -p \"Today is \$(date). Explain the --model option\" --model gpt-6.2-sol")"
if grepq "$out" 'OK   C8-cadence: the first judge and every timed job name a current model'; then pass "C8 models -> a substitution ends at its bracket"; else fail "C8 models prompt after substitution -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m_job "x=\"\$(run -p ')' --model gpt-6.1-sol)\"")"
if grepq "$out" 'x-cadence/x.sh names gpt-6.1-sol'; then pass "C8 models -> a quoted bracket does not end a substitution"; else fail "C8 models quoted bracket -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m_job "x=\"\$(run --model gpt-6.1-sol -p go)\"")"
if grepq "$out" 'x-cadence/x.sh names gpt-6.1-sol'; then pass "C8 models -> reads a captured call"; else fail "C8 models captured -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m_job "$(printf 'cat <<END-PROMPT\nhello\nEND-PROMPT\nrun --model gpt-6.1-sol')")"
if grepq "$out" 'x-cadence/x.sh names gpt-6.1-sol'; then pass "C8 models -> reads past a hyphenated heredoc"; else fail "C8 models hyphen heredoc -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m_job "command claude \"\$prompt\"")"
if grepq "$out" 'x-cadence/x.sh calls claude with no --model'; then pass "C8 models -> sees a command claude call"; else fail "C8 models command -> $(printf '%s' "$out" | grep C8)"; fi
out="$(c8m "gpt-6.2-sol'" gpt-6.2-sol)"
if grepq "$out" "the first judge names gpt-6.2-sol'"; then pass "C8 models -> the policy's id is read as written"; else fail "C8 models policy id -> $(printf '%s' "$out" | grep C8)"; fi
printf '{"judge_fallback":' > "$t/home/.himmel/state/lane-policy.json"
out="$(c8m_run)"
if grepq "$out" 'cannot be read (invalid JSON)' && ! grepq "$out" 'name a current model'; then pass "C8 models -> not checked for a broken policy"; else fail "C8 models broken policy -> $(printf '%s' "$out" | grep C8)"; fi
rm -f "$t/home/.himmel/state/lane-policy.json"
out="$(c8m_run)"
if grepq "$out" 'model names not checked: the live model policy' && ! grepq "$out" 'name a current model'; then pass "C8 models -> not checked without a policy"; else fail "C8 models no policy -> $(printf '%s' "$out" | grep C8)"; fi
rm -f "$t/sm.json"
out="$(c8m_run)"
if grepq "$out" 'model names not checked: the model list' && ! grepq "$out" 'name a current model'; then pass "C8 models -> not checked without the model list"; else fail "C8 models no list -> $(printf '%s' "$out" | grep C8)"; fi
rm -rf "$t"

echo "== C8: no armed cadence runners -> OK C8-cadence =="
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" PIPELINE_BAT_DIR="$t/pipeline-empty" \
    DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" \
    bash "$DOC" --only C8 --no-color 2>&1)"
if grepq "$out" 'OK   C8-cadence: no armed cadence runners (skipped)'; then pass "C8 -> OK (no runners)"; else fail "C8 -> $(printf '%s' "$out" | grep C8)"; fi
rm -rf "$t"

echo "== C8: stale qmd runner -> WARN + qmd re-arm hint =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/qmd"; write_settings "$t/claude" "$WRAPPER"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho old qmd\n' "$STALE_CADENCE_VER" > "$t/qmd/qmd-reindex.sh"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" PIPELINE_BAT_DIR="$t/pipeline-empty" \
    QMD_CADENCE_BAT_DIR="$t/qmd" \
    DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" \
    bash "$DOC" --only C8 --root "$REPO_ROOT" --no-color 2>&1)"
if grepq "$out" 'WARN C8-cadence: qmd-cadence runners are stale' \
    && grepq "$out" 'bash scripts/luna/qmd-cadence.sh arm --force'; then
    pass "C8 -> WARN (stale qmd runner)"
else
    fail "C8 -> $(printf '%s' "$out" | grep C8)"
fi
rm -rf "$t"

echo "== C8: stale upstream-watch runner -> WARN + upstream-watch re-arm hint =="
t="$(mktemp -d)" || exit 1; mkdir -p "$t/claude" "$t/uw"; write_settings "$t/claude" "$WRAPPER"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho old upstream-watch\n' "$STALE_CADENCE_VER" > "$t/uw/upstream-watch.sh"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" PIPELINE_BAT_DIR="$t/pipeline-empty" \
    QMD_CADENCE_BAT_DIR="$t/qmd-empty" UPSTREAMWATCH_BAT_DIR="$t/uw" \
    DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" \
    bash "$DOC" --only C8 --root "$REPO_ROOT" --no-color 2>&1)"
if grepq "$out" 'WARN C8-cadence: upstream-watch-cadence runners are stale' \
    && grepq "$out" 'bash scripts/upstreams/upstream-watch-cadence.sh arm --force'; then
    pass "C8 -> WARN (stale upstream-watch runner)"
else
    fail "C8 -> $(printf '%s' "$out" | grep C8)"
fi
rm -rf "$t"

echo "== C8: stale drift-fix runner -> WARN + drift-fix re-arm hint =="
t="$(mktemp -d -t doctor-c8.XXXXXX)" || exit 1; mkdir -p "$t/claude" "$t/df"; write_settings "$t/claude" "$WRAPPER"
cat > "$t/crontab" <<'EOF'
#!/bin/sh
[ "${1:-}" != -l ] || printf '%s\n' "0 5 * * * bash drift-fix.sh # HIMMEL-DriftFix" "30 5 * * * bash fork-resync.sh # HIMMEL-ForkResync"
EOF
chmod +x "$t/crontab"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho old drift-fix\n' "$STALE_CADENCE_VER" > "$t/df/drift-fix.sh"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" PIPELINE_BAT_DIR="$t/pipeline-empty" \
    QMD_CADENCE_BAT_DIR="$t/qmd-empty" DRIFTFIX_BAT_DIR="$t/df" DRIFTFIX_CRONTAB="$t/crontab" \
    DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" \
    bash "$DOC" --only C8 --root "$REPO_ROOT" --no-color 2>&1)"
if grepq "$out" 'WARN C8-cadence: drift-fix-cadence runners are stale' \
    && grepq "$out" 'bash scripts/upstreams/drift-fix-cadence.sh arm --force'; then
    pass "C8 -> WARN (stale drift-fix runner)"
else
    fail "C8 -> $(printf '%s' "$out" | grep C8)"
fi
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho current drift-fix\n' "$CADENCE_VER" > "$t/df/drift-fix.sh"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" PIPELINE_BAT_DIR="$t/pipeline-empty" \
    QMD_CADENCE_BAT_DIR="$t/qmd-empty" DRIFTFIX_BAT_DIR="$t/df" DRIFTFIX_CRONTAB="$t/crontab" \
    DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" \
    bash "$DOC" --only C8 --no-color 2>&1)"
if grepq "$out" 'OK   C8-cadence: drift-fix-cadence runners current' \
    && ! grepq "$out" 'WARN C8-cadence: drift-fix-cadence'; then
    pass "C8 -> OK (current drift-fix runner)"
else
    fail "C8 -> $(printf '%s' "$out" | grep C8)"
fi
cat > "$t/crontab" <<'EOF'
#!/bin/sh
[ "${1:-}" != -l ] || echo "30 5 * * * bash fork-resync.sh # HIMMEL-ForkResync"
EOF
chmod +x "$t/crontab"
c8_resync_only() {
    printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\n' "$STALE_CADENCE_VER" > "$t/df/drift-fix.sh"
    printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\n' "$1" > "$t/df/fork-resync.sh"
    out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" PIPELINE_BAT_DIR="$t/pipeline-empty" \
        QMD_CADENCE_BAT_DIR="$t/qmd-empty" DRIFTFIX_BAT_DIR="$t/df" DRIFTFIX_CRONTAB="$t/crontab" \
        DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" \
        bash "$DOC" --only C8 --root "$REPO_ROOT" --no-color 2>&1)"
}
c8_resync_only "$CADENCE_VER"
if grepq "$out" 'OK   C8-cadence: drift-fix-cadence runners current' \
    && ! grepq "$out" 'WARN C8-cadence: drift-fix-cadence'; then
    pass "C8 -> OK (the old runner belongs to the job that is switched off)"
else
    fail "C8 -> $(printf '%s' "$out" | grep C8)"
fi
c8_resync_only "$STALE_CADENCE_VER"
if grepq "$out" 'WARN C8-cadence: drift-fix-cadence runners are stale' \
    && grepq "$out" 'drift-fix-cadence.sh arm --force .*--only fork-resync'; then
    pass "C8 -> WARN, and the advice renews only the job that runs"
else
    fail "C8 -> $(printf '%s' "$out" | grep C8)"
fi
for answer in 'exit 0' 'echo "no crontab for user" >&2; exit 1'; do
    printf '#!/bin/sh\n%s\n' "$answer" > "$t/crontab"
    c8_resync_only "$STALE_CADENCE_VER"
    if grepq "$out" 'C8-cadence' && ! grepq "$out" 'WARN C8-cadence' && ! grepq "$out" 'arm --force'; then
        pass "C8 -> both jobs switched off: no warning and no advice to start them ($answer)"
    else
        fail "C8 both off ($answer) -> $(printf '%s' "$out" | grep -A1 C8)"
    fi
done
printf '#!/bin/sh\necho "cannot open the spool" >&2; exit 1\n' > "$t/crontab"
c8_resync_only "$STALE_CADENCE_VER"
if grepq "$out" 'WARN C8-cadence: drift-fix-cadence runners are stale'; then pass "C8 -> WARN when the timers cannot be read"; else fail "C8 unreadable timers -> $(printf '%s' "$out" | grep C8)"; fi
rm -rf "$t"

echo "== C8: pipeline-only current runner -> OK, no false nudges =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/pipeline"; write_settings "$t/claude" "$WRAPPER"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho current runner\n' "$CADENCE_VER" > "$t/pipeline/pipeline-harvest.sh"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" PIPELINE_BAT_DIR="$t/pipeline" \
    DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" \
    bash "$DOC" --only C8 --no-color 2>&1)"
if grepq "$out" 'OK   C8-cadence: pipeline-cadence runners current' \
    && ! grepq "$out" 'WARN C8-cadence'; then
    pass "C8 -> OK (pipeline-only current runner)"
else
    fail "C8 -> $(printf '%s' "$out" | grep C8)"
fi
rm -rf "$t"

echo "== C9 linux at+atd live -> OK =="
t="$(mktemp -d)"; b="$t/bin"; mkdir -p "$b"
printf '#!/bin/sh\nexit 0\n' > "$b/at"; chmod +x "$b/at"
out="$(SCHEDULER_BACKEND_OS=linux SCHEDULER_BACKEND_ATD_ACTIVE=1 PATH="$b:$TOOLS_PATH" \
       CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C9 --no-color 2>&1)"
if grepq "$out" 'OK   C9-scheduler'; then pass "C9 linux ok"; else fail "C9 linux ok: $(printf '%s' "$out" | grep C9)"; fi
rm -rf "$t"

echo "== C9 linux at+atd dead -> WARN + remediation =="
t="$(mktemp -d)"; b="$t/bin"; mkdir -p "$b"
printf '#!/bin/sh\nexit 0\n' > "$b/at"; chmod +x "$b/at"
out="$(SCHEDULER_BACKEND_OS=linux SCHEDULER_BACKEND_ATD_ACTIVE=0 PATH="$b:$TOOLS_PATH" \
       CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C9 --no-color 2>&1)"
if grepq "$out" 'WARN C9-scheduler'; then pass "C9 linux disabled WARN"; else fail "C9 disabled: $(printf '%s' "$out" | grep C9)"; fi
if grepq "$out" 'systemctl enable --now atd'; then pass "C9 remediation shown"; else fail "C9 remediation missing"; fi
rm -rf "$t"

echo "== C9 macos crontab -> WARN ok-cron, NOT 'install at' =="
t="$(mktemp -d)"; b="$t/bin"; mkdir -p "$b"
printf '#!/bin/sh\nexit 0\n' > "$b/crontab"; chmod +x "$b/crontab"
out="$(SCHEDULER_BACKEND_OS=macos PATH="$b:$TOOLS_PATH" \
       CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C9 --no-color 2>&1)"
if grepq "$out" 'WARN C9-scheduler'; then pass "C9 macos warn"; else fail "C9 macos: $(printf '%s' "$out" | grep C9)"; fi
if grepq "$out" 'apt install'; then fail "C9 macos wrongly suggests apt"; else pass "C9 macos no apt advice"; fi
rm -rf "$t"

echo "== C9: install profile chose no always-on and no armed jobs -> INFO, never WARN (even with no backend) =="
t="$(mktemp -d "${TMPDIR:-$HOME/himmel_tmp}/himmel-doctor-c9.XXXXXX")" || exit 1; b="$t/bin"; mkdir -p "$b" "$t/cache"
printf '{"schemaVersion":2,"alwaysOn":false,"cadences":{"pipeline":"off"},"handover":{"mode":"inline","path":""}}\n' > "$t/cache/install-profile.json"
out="$(SCHEDULER_BACKEND_OS=macos PATH="$b:$TOOLS_PATH" HIMMELCTL_CACHE_DIR="$t/cache" \
       CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C9 --no-color 2>&1)"
if grepq "$out" 'INFO C9-scheduler' && ! grepq "$out" 'WARN C9-scheduler'; then pass "C9 unchosen -> INFO"; else fail "C9 unchosen: $(printf '%s' "$out" | grep C9)"; fi
echo "== C9: install profile chose always-on -> a missing backend still WARNs =="
printf '{"schemaVersion":2,"alwaysOn":true}\n' > "$t/cache/install-profile.json"
out="$(SCHEDULER_BACKEND_OS=macos PATH="$b:$TOOLS_PATH" HIMMELCTL_CACHE_DIR="$t/cache" \
       CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C9 --no-color 2>&1)"
if grepq "$out" 'WARN C9-scheduler'; then pass "C9 chosen -> WARN"; else fail "C9 chosen: $(printf '%s' "$out" | grep C9)"; fi
echo "== C9: a profile with no alwaysOn answer recorded still WARNs =="
printf '{"schemaVersion":2}\n' > "$t/cache/install-profile.json"
out="$(SCHEDULER_BACKEND_OS=macos PATH="$b:$TOOLS_PATH" HIMMELCTL_CACHE_DIR="$t/cache" \
       CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C9 --no-color 2>&1)"
if grepq "$out" 'WARN C9-scheduler'; then pass "C9 unrecorded -> WARN"; else fail "C9 unrecorded: $(printf '%s' "$out" | grep C9)"; fi
echo "== C9: an armed job in the profile still WARNs =="
printf '{"schemaVersion":2,"alwaysOn":false,"cadences":{"pipeline":"armed"}}\n' > "$t/cache/install-profile.json"
out="$(SCHEDULER_BACKEND_OS=macos PATH="$b:$TOOLS_PATH" HIMMELCTL_CACHE_DIR="$t/cache" \
       CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C9 --no-color 2>&1)"
if grepq "$out" 'WARN C9-scheduler'; then pass "C9 armed -> WARN"; else fail "C9 armed: $(printf '%s' "$out" | grep C9)"; fi
rm -rf "$t"

echo "== C13: himmel-ops hooks.json target missing -> WARN C13-plugin-hooks =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/plugin-hooks"; write_settings "$t/claude" "$WRAPPER"
cat > "$t/plugin-hooks/hooks.json" <<'EOF'
{ "hooks": { "PreToolUse": [ { "matcher": "Bash", "hooks": [ { "type": "command", "command": "bash -c 'h=\"$CLAUDE_PROJECT_DIR/scripts/hooks/no-such-hook.sh\"; if [ -f \"$h\" ]; then exec bash \"$h\"; fi'" } ] } ] } } }
EOF
out="$(DOCTOR_HIMMEL_OPS_HOOKS_JSON="$t/plugin-hooks/hooks.json" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C13 --no-color 2>&1)"
if grepq "$out" 'WARN C13-plugin-hooks' && grepq "$out" 'scripts/hooks/no-such-hook.sh'; then pass "C13 -> WARN (missing hook target)"; else fail "C13 -> $(printf '%s' "$out" | grep C13)"; fi
rm -rf "$t"

echo "== C13: shipped himmel-ops hooks.json targets exist -> OK C13-plugin-hooks =="
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C13 --no-color 2>&1)"
if grepq "$out" 'OK   C13-plugin-hooks'; then pass "C13 -> OK (shipped hook targets exist)"; else fail "C13 -> $(printf '%s' "$out" | grep C13)"; fi
rm -rf "$t"

echo "== C13: stale UNPINNED plugin-cache version is ignored, a PINNED one still warns =="
t="$(mktemp -d -t c13pin.XXXXXX)" || exit 1; mkdir -p "$t/claude/plugins/cache/himmel/himmel-ops/0.1.0/hooks" "$t/claude/plugins/cache/himmel/himmel-ops/0.2.0/hooks"; write_settings "$t/claude" "$WRAPPER"
cat > "$t/claude/plugins/cache/himmel/himmel-ops/0.1.0/hooks/hooks.json" <<'EOF'
{ "hooks": { "PreToolUse": [ { "matcher": "Bash", "hooks": [ { "type": "command", "command": "bash -c 'h=\"$CLAUDE_PROJECT_DIR/scripts/hooks/stale-gone-hook.sh\"; [ -f \"$h\" ] && exec bash \"$h\"'" } ] } ] } }
EOF
echo '{ "hooks": {} }' > "$t/claude/plugins/cache/himmel/himmel-ops/0.2.0/hooks/hooks.json"
echo "{ \"version\": 2, \"plugins\": { \"himmel-ops@himmel\": [ { \"scope\": \"user\", \"installPath\": \"$t/claude/plugins/cache/himmel/himmel-ops/0.2.0\" } ] } }" > "$t/claude/plugins/installed_plugins.json"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C13 --no-color 2>&1)"
if grepq "$out" 'OK   C13-plugin-hooks' && ! grepq "$out" 'WARN C13-plugin-hooks'; then pass "C13 -> OK (unpinned stale cache version ignored)"; else fail "C13 unpinned -> $(printf '%s' "$out" | grep C13)"; fi
echo "{ \"version\": 2, \"plugins\": { \"himmel-ops@himmel\": [ { \"scope\": \"user\", \"installPath\": \"$t/claude/plugins/cache/himmel/himmel-ops/0.2.0\" }, \"garbage\" ] } }" > "$t/claude/plugins/installed_plugins.json"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C13 --no-color 2>&1)"
if grepq "$out" 'WARN C13-plugin-hooks' && grepq "$out" 'stale-gone-hook.sh'; then pass "C13 -> WARN (malformed registry falls back to the whole cache)"; else fail "C13 malformed registry -> $(printf '%s' "$out" | grep C13)"; fi
echo "{ \"version\": 2, \"plugins\": { \"himmel-ops@himmel\": [ { \"scope\": \"user\", \"installPath\": \"$t/claude/plugins/cache/himmel/himmel-ops/9.9.9\" } ] } }" > "$t/claude/plugins/installed_plugins.json"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C13 --no-color 2>&1)"
if grepq "$out" 'WARN C13-plugin-hooks' && grepq "$out" '9.9.9'; then pass "C13 -> WARN (pinned install has no hooks.json)"; else fail "C13 pinned no manifest -> $(printf '%s' "$out" | grep C13)"; fi
echo "{ \"version\": 2, \"plugins\": { \"himmel-ops@himmel\": [ { \"scope\": \"project\", \"installPath\": \"$t/claude/plugins/cache/himmel/himmel-ops/0.1.0\" } ] } }" > "$t/claude/plugins/installed_plugins.json"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C13 --no-color 2>&1)"
if grepq "$out" 'WARN C13-plugin-hooks' && grepq "$out" 'stale-gone-hook.sh'; then pass "C13 -> WARN (pinned stale version)"; else fail "C13 pinned -> $(printf '%s' "$out" | grep C13)"; fi
rm -rf "$t"

echo "== C13: stale project pin vs directory-sourced served himmel-ops -> INFO, a missing served hook still WARNs =="
t="$(mktemp -d -t c13dir.XXXXXX)" || exit 1
cp="$t/claude/plugins/cache/himmel/himmel-ops"; sv="$t/mkt/plugins/himmel-ops"
mkdir -p "$cp/0.4.8/hooks" "$cp/0.4.112/hooks" "$sv/.claude-plugin" "$sv/hooks"; write_settings "$t/claude" "$WRAPPER"
cat > "$cp/0.4.8/hooks/hooks.json" <<'EOF'
{ "hooks": { "PreToolUse": [ { "matcher": "Bash", "hooks": [ { "type": "command", "command": "bash -c 'h=\"$CLAUDE_PROJECT_DIR/scripts/hooks/block-rogue-codex-wsl.sh\"; [ -f \"$h\" ] && exec bash \"$h\"'" } ] } ] } }
EOF
echo '{ "hooks": {} }' > "$cp/0.4.112/hooks/hooks.json"
echo '{ "hooks": {} }' > "$sv/hooks/hooks.json"
echo '{ "name": "himmel-ops", "version": "0.4.112" }' > "$sv/.claude-plugin/plugin.json"
cat > "$t/claude/plugins/known_marketplaces.json" <<EOF
{ "himmel": { "source": { "source": "directory", "path": "$t/mkt" }, "installLocation": "$t/mkt", "autoUpdate": true } }
EOF
cat > "$t/claude/plugins/installed_plugins.json" <<EOF
{ "version": 2, "plugins": { "himmel-ops@himmel": [
  { "scope": "user", "projectPath": null, "installPath": "$cp/0.4.112", "version": "0.4.112", "installedAt": "2026-09-04T12:17:57.732Z", "lastUpdated": "2026-10-19T00:08:11.517Z" },
  { "scope": "project", "projectPath": "$t/proj", "installPath": "$cp/0.4.8", "version": "0.4.8", "installedAt": "2026-09-09T21:32:31.522Z", "lastUpdated": "2026-09-09T21:32:31.522Z", "gitCommitSha": "585394f96703279b0f227a70d37f10ca829bb728" } ] } }
EOF
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C13 --no-color 2>&1)"
c13_rem="$(printf '%s\n' "$out" | grep -A1 'WARN C13-plugin-hooks' | tail -n 1)"
c13_q_inst="$(printf '%q' "$t/claude/plugins/installed_plugins.json")"
c13_q_cdir="$(printf '%q' "$t/claude")"
if grepq "$out" 'WARN C13-plugin-hooks' && ! grepq "$out" 'INFO C13-plugin-hooks' && grepq "$out" '0.4.8' && grepq "$c13_rem" 'dedupe-plugin-installs\.sh.*--prune-gone --marketplace himmel' && grepq "$c13_rem" -F "HIMMEL_INSTALLED_PLUGINS_JSON=$c13_q_inst" && ! grepq "$c13_rem" -- '--scope project' && ! grepq "$c13_rem" 'cd '; then pass "C13 -> WARN (stale project pin skipped, safe registry-only prune remedy given)"; else fail "C13 stale pin -> $(printf '%s' "$out" | grep -A1 C13)"; fi
cat > "$t/claude/plugins/installed_plugins.json" <<EOF
{ "version": 2, "plugins": { "himmel-ops@himmel": [
  { "scope": "user", "projectPath": null, "installPath": "$cp/0.4.8", "version": "0.4.8", "installedAt": "2026-09-04T12:17:57.732Z", "lastUpdated": "2026-10-19T00:08:11.517Z" },
  { "scope": "project", "projectPath": "$REPO_ROOT", "installPath": "$cp/0.4.8", "version": "0.4.8", "installedAt": "2026-09-09T21:32:31.522Z", "lastUpdated": "2026-09-09T21:32:31.522Z" },
  { "scope": "local", "projectPath": "$t/wt-stale", "installPath": "$cp/0.4.8", "version": "0.4.8", "installedAt": "2026-09-09T21:32:31.522Z", "lastUpdated": "2026-09-09T21:32:31.522Z" } ] } }
EOF
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C13 --no-color 2>&1)"
c13_rem="$(printf '%s\n' "$out" | grep -A1 'WARN C13-plugin-hooks' | tail -n 1)"
c13_dedupe_n="$(printf '%s\n' "$c13_rem" | grep -o 'dedupe-plugin-installs\.sh' | wc -l | tr -d ' ')"
if grepq "$out" 'WARN C13-plugin-hooks' && grepq "$c13_rem" -F "CLAUDE_CONFIG_DIR=$c13_q_cdir claude plugin uninstall himmel-ops@himmel --scope user" && grepq "$c13_rem" 'dedupe-plugin-installs\.sh.*--prune-gone --marketplace himmel' && grepq "$c13_rem" -F "HIMMEL_INSTALLED_PLUGINS_JSON=$c13_q_inst" && [ "$c13_dedupe_n" -eq 1 ] && ! grepq "$c13_rem" -- '--scope project' && ! grepq "$c13_rem" -- '--scope local' && ! grepq "$c13_rem" 'cd '; then pass "C13 -> WARN (stale repo-root project/local pins use one registry-only prune remedy, keep user-scope remedy, never cd or --scope project/local)"; else fail "C13 stale repo-root pin -> $(printf '%s' "$out" | grep -A1 C13)"; fi
cat > "$t/claude/plugins/installed_plugins.json" <<EOF
{ "version": 2, "plugins": { "himmel-ops@himmel": [
  { "scope": "user", "projectPath": null, "installPath": "$cp/0.4.112", "version": "0.4.112", "installedAt": "2026-09-04T12:17:57.732Z", "lastUpdated": "2026-10-19T00:08:11.517Z" },
  { "scope": "project", "projectPath": "$t/proj", "installPath": "$cp/0.4.8", "version": "0.4.8", "installedAt": "2026-09-09T21:32:31.522Z", "lastUpdated": "2026-09-09T21:32:31.522Z", "gitCommitSha": "585394f96703279b0f227a70d37f10ca829bb728" } ] } }
EOF
cat > "$sv/hooks/hooks.json" <<'EOF'
{ "hooks": { "PreToolUse": [ { "matcher": "Bash", "hooks": [ { "type": "command", "command": "bash -c 'h=\"$CLAUDE_PROJECT_DIR/scripts/hooks/served-gone-hook.sh\"; [ -f \"$h\" ] && exec bash \"$h\"'" } ] } ] } }
EOF
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C13 --no-color 2>&1)"
if grepq "$out" 'WARN C13-plugin-hooks' && grepq "$out" 'served-gone-hook.sh'; then pass "C13 -> WARN (missing hook in the served hooks.json)"; else fail "C13 served missing -> $(printf '%s' "$out" | grep C13)"; fi
rm "$sv/hooks/hooks.json"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C13,C14 --no-color 2>&1)"
if grepq "$out" 'WARN C13-plugin-hooks' && grepq "$out" 'block-rogue-codex-wsl.sh'; then pass "C13 -> WARN (served plugin has no hooks.json, stale pins are not skipped)"; else fail "C13 served no hooks.json -> $(printf '%s' "$out" | grep C13)"; fi
rm -rf "$t"

FAKEOLLAMA="$FAKEROOT/ollamabin"; mkdir -p "$FAKEOLLAMA"
printf '#!/bin/sh\necho ollama version fake\n' > "$FAKEOLLAMA/ollama"; chmod +x "$FAKEOLLAMA/ollama"

C14_WT_ROOT="$FAKEROOT/c14-empty"; mkdir -p "$C14_WT_ROOT"

echo "== C14: ollama not on PATH -> OK C14-ollama-no-cloud (skipped) =="
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
out="$(PATH="$TOOLS_PATH" DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C14 --no-color 2>&1)"
if grepq "$out" 'OK   C14-ollama-no-cloud' && grepq "$out" 'not on PATH' && grepq "$out" -F 'local Ollama is unused' && ! grepq "$out" -F 'ollama-local lane'; then pass "C14 -> OK (ollama absent, skipped)"; else fail "C14 absent -> $(printf '%s' "$out" | grep C14)"; fi
rm -rf "$t"

echo "== C14: ollama present, OLLAMA_NO_CLOUD unset -> WARN C14-ollama-no-cloud =="
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
out="$(PATH="$FAKEOLLAMA:$TOOLS_PATH" DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" env -u OLLAMA_NO_CLOUD bash "$DOC" --only C14 --no-color 2>&1)"
if grepq "$out" 'WARN C14-ollama-no-cloud' && grepq "$out" 'pin unset'; then pass "C14 -> WARN (ollama present, pin unset)"; else fail "C14 unset -> $(printf '%s' "$out" | grep C14)"; fi
rm -rf "$t"

echo "== C14: ollama present, OLLAMA_NO_CLOUD=1 -> OK C14-ollama-no-cloud =="
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
out="$(PATH="$FAKEOLLAMA:$TOOLS_PATH" OLLAMA_NO_CLOUD=1 DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C14 --no-color 2>&1)"
if grepq "$out" 'OK   C14-ollama-no-cloud' && grepq "$out" 'pin is set' && grepq "$out" -F 'local Ollama is unused'; then pass "C14 -> OK (pin set)"; else fail "C14 set -> $(printf '%s' "$out" | grep C14)"; fi
rm -rf "$t"

echo "== C16: no himmelctl install profile -> INFO graceful skip, exit 0 =="
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
EMPTYCACHE="$t/cache-empty"; mkdir -p "$EMPTYCACHE"
out="$(HIMMELCTL_CACHE_DIR="$EMPTYCACHE" DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C16 --no-color 2>&1)"; rc=$?
if grepq "$out" 'INFO C16-status' && grepq "$out" 'no himmelctl install profile found' && [ "$rc" -eq 0 ]; then
    pass "C16 -> INFO (no profile, graceful skip, rc0)"
else
    fail "C16 no-profile -> rc=$rc; $(printf '%s' "$out" | grep C16)"
fi
rm -rf "$t"

if command -v node >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    echo "== C16: himmelctl status reports a red item -> WARN C16-status surfaces it =="
    t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"

    fixtureRepo="$t/fixture-repo"
    mkdir -p "$fixtureRepo/scripts/install" "$fixtureRepo/scripts/jira/dist" "$fixtureRepo/scripts/lib"
    cp "$REPO_ROOT/scripts/install/manifest.json" "$fixtureRepo/scripts/install/manifest.json"
    : > "$fixtureRepo/scripts/jira/dist/index.js"
    : > "$fixtureRepo/scripts/lib/doc-guard-map.sh"

    targetC16="$t/target"
    mkdir -p "$targetC16/.claude" "$targetC16/scripts/guardrails"
    : > "$targetC16/scripts/guardrails/lib.sh"
    cat > "$targetC16/.claude/settings.json" <<'JSON'
{"statusLine":{"command":"bash foo.sh"},"enabledPlugins":{"foo@bar":true}}
JSON
    cacheC16="$t/cache"; mkdir -p "$cacheC16"
    cat > "$cacheC16/install-profile.json" <<'JSON'
{"role":"adopter","tier":"standard","scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false}
JSON

    out="$(cd "$targetC16" && HIMMELCTL_REPO_ROOT="$fixtureRepo" HIMMELCTL_CACHE_DIR="$cacheC16" \
        DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
        CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C16 --no-color 2>&1)"
    c16block="$(printf '%s\n' "$out" | awk '
        /WARN[[:space:]]+C16-status/ { capture = 1; next }
        capture && /^(FAIL|WARN|INFO|OK)[[:space:]]/ { exit }
        capture { print }
    ')"
    if [ -n "$c16block" ] && grepq "$c16block" 'pre-commit-hooks'; then
        pass "C16 -> WARN (delegated red item surfaced)"
    else
        fail "C16 red-item -> $(printf '%s' "$out" | grep -A6 C16-status)"
    fi
    rm -rf "$t"
else
    pass "C16 -> WARN (skipped: node/jq not both available on this host)"
fi

c16_setup() {
    c16_t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c16.XXXXXX")" || { fail "C16 setup: mktemp -d failed"; exit 1; }
    mkdir -p "$c16_t/scripts/himmelctl" "$c16_t/home" "$c16_t/claude" "$c16_t/cache"
    ln -s "$REPO_ROOT/scripts/lib" "$c16_t/scripts/lib"
    printf '{"role":"adopter"}' > "$c16_t/cache/install-profile.json"
    mkdir -p "$c16_t/home/.himmel"; printf '{"policy":{}}' > "$c16_t/home/.himmel/config.json"
    cat > "$c16_t/scripts/himmelctl/bin.js" <<'JS'
const fs = require('fs'), path = require('path');
if (!fs.existsSync(path.join(process.env.HIMMELCTL_CACHE_DIR, 'install-profile.json'))) process.exit(2);
process.stdout.write(JSON.stringify({ items: [] }));
JS
}
c16_run() {
    (cd "$c16_t" && env HIMMEL_REPO="$c16_t" HIMMEL_DOCTOR_ROOT="$c16_t" HIMMELCTL_CACHE_DIR="$c16_t/cache" CLAUDE_DIR="$c16_t/claude" HOME="$c16_t/home" \
        DOCTOR_OBSERVABILITY_SKIP=1 "$@" "$BASH" "$DOC" --only C16 --no-color 2>/dev/null)
}
c16_warn() { printf '%s\n' "$1" | sed -n 's/^Summary: .* \([0-9][0-9]*\) WARN .*/\1/p'; }
c16_info() { printf '%s\n' "$1" | sed -n 's/^Summary: .* \([0-9][0-9]*\) INFO.*/\1/p'; }
c16_expect() {
    local label="$1" base="$2" out="$3" sev="$4" needle="$5" dw di line want_dw="${6:-}" want_di="${7:-}"
    dw=$(( $(c16_warn "$out") - $(c16_warn "$base") )); di=$(( $(c16_info "$out") - $(c16_info "$base") ))
    if [ -z "$want_dw" ]; then if [ "$sev" = WARN ]; then want_dw=1 want_di=0; else want_dw=0 want_di=1; fi; fi
    line="$(printf '%s\n' "$out" | grep 'C16-status')"
    if [ "$(printf '%s\n' "$line" | grep -c .)" -eq 1 ] && grepq "$line" "^$sev C16-status" && grepq "$line" -F "$needle" \
       && [ "$dw" -eq "$want_dw" ] && [ "$di" -eq "$want_di" ]; then
        pass "C16 $label -> $sev (n_warn +$dw, n_info +$di vs baseline)"
    else
        fail "C16 $label -> want $sev +${want_dw}w/+${want_di}i, got +${dw}w/+${di}i; ${line}"
    fi
}

if command -v node >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    echo "== C16 severity: healthy install (profile, status --json ok, 0 items) -> OK, no WARN (false-positive control) =="
    c16_setup
    c16_base="$(c16_run)"
    if grepq "$c16_base" '^OK *C16-status' && ! grepq "$c16_base" '^WARN *C16-status' \
       && ! grepq "$c16_base" '^INFO *C16-status'; then
        pass "C16 healthy -> OK C16-status only"
    else
        fail "C16 healthy baseline -> $(printf '%s' "$c16_base" | grep C16-status)"
    fi
    rm -rf "$c16_t"

    echo "== C16 severity: rc=2 no install profile -> INFO (not applicable, never opted in) =="
    c16_setup; rm -f "$c16_t/cache/install-profile.json"
    c16_expect "no profile (rc=2)" "$c16_base" "$(c16_run)" INFO 'no himmelctl install profile'
    rm -rf "$c16_t"

    echo "== C16 severity: himmelctl/bin.js missing -> WARN naming the lost coverage =="
    c16_setup; rm -f "$c16_t/scripts/himmelctl/bin.js"
    c16_expect "bin.js missing" "$c16_base" "$(c16_run)" WARN 'NOT being checked'
    rm -rf "$c16_t"

    echo "== C16 severity: status --json exits non-zero -> WARN naming the lost coverage =="
    c16_setup
    printf 'process.exit(1);\n' > "$c16_t/scripts/himmelctl/bin.js"
    c16_expect "status exits 1" "$c16_base" "$(c16_run)" WARN 'NOT being checked'
    rm -rf "$c16_t"

    echo "== C16 severity: status --json prints non-JSON -> WARN naming the lost coverage =="
    c16_setup
    printf 'process.stdout.write("not json at all");\n' > "$c16_t/scripts/himmelctl/bin.js"
    c16_expect "unparsable output" "$c16_base" "$(c16_run)" WARN 'NOT being checked'
    rm -rf "$c16_t"

    echo "== C16 severity: status --json prints valid JSON of the wrong schema ({}) -> WARN, never a false OK =="
    c16_setup
    printf 'process.stdout.write("{}");\n' > "$c16_t/scripts/himmelctl/bin.js"
    c16_expect "wrong schema" "$c16_base" "$(c16_run)" WARN 'NOT being checked'
    rm -rf "$c16_t"

    echo "== C16 severity: jq missing on a machine with an install profile -> WARN naming the lost coverage =="
    c16_setup
    C16_NOJQ="$c16_t/nojq"; mkdir -p "$C16_NOJQ"
    for _tool in bash sh git node sort tail sed cat date mktemp mkdir dirname uname wc tr head cp rm mv chmod grep basename; do
        _p="$(command -v "$_tool" 2>/dev/null)" && ln -sf "$_p" "$C16_NOJQ/$_tool" 2>/dev/null
    done
    if PATH="$C16_NOJQ" bash -c 'command -v jq >/dev/null 2>&1'; then fail "C16 no-jq: precondition -- jq is on the curated PATH"; else
        mv "$c16_t/cache/install-profile.json" "$c16_t/profile.bak"; c16_nojq_base="$(c16_run PATH="$C16_NOJQ")"
        mv "$c16_t/profile.bak" "$c16_t/cache/install-profile.json"
        c16_expect "jq missing" "$c16_nojq_base" "$(c16_run PATH="$C16_NOJQ")" WARN 'NOT being checked' 1 -1
    fi
    rm -rf "$c16_t"

    echo "== C16 severity: no node resolvable, NO install profile -> INFO; with a profile (install ran once) -> WARN =="
    c16_setup
    if PATH="$NOGH" bash -c 'command -v node >/dev/null 2>&1'; then fail "C16 no-node: precondition -- node is on the curated PATH"; else
        c16_nonode() { c16_run PATH="$NOGH" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$c16_t/none" FNM_DIR="$c16_t/none"; }
        mv "$c16_t/cache/install-profile.json" "$c16_t/profile.bak"; c16_nonode_np="$(c16_nonode)"
        mv "$c16_t/profile.bak" "$c16_t/cache/install-profile.json"; c16_nonode_p="$(c16_nonode)"
        c16_expect "no node, no profile" "$c16_nonode_p" "$c16_nonode_np" INFO 'no node found' -1 1
        c16_expect "no node, profile present" "$c16_nonode_np" "$c16_nonode_p" WARN 'NOT being checked' 1 -1
    fi
    rm -rf "$c16_t"
else
    pass "C16 severity discrimination -> (skipped: node/jq not both available on this host)"
fi

echo "== C17: skill not enabled -> OK (nothing to check, no false-positive) =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/claude/commands"; write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C17 --no-color 2>&1)"; rc=$?
if grepq "$out" 'OK   C17-dep-readiness' && [ "$rc" -eq 0 ]; then
    pass "C17 -> OK (no declared skill enabled)"
else
    fail "C17 not-enabled -> rc=$rc; $(printf '%s' "$out" | grep C17)"
fi
rm -rf "$t"

echo "== C17: enabled + keyed + doc clean -> OK C17-dep-readiness =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/claude/commands" "$t/home/.config/obsidian-second-brain"
write_settings "$t/claude" "$WRAPPER"
printf 'x-read command\n' > "$t/claude/commands/x-read.md"
printf 'XAI_API_KEY=abc123\n' > "$t/home/.config/obsidian-second-brain/.env"
printf 'nothing stale here\n' > "$t/catalog.md"
out="$(DEP_READY_CATALOG="$t/catalog.md" DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C17 --no-color 2>&1)"; rc=$?
if grepq "$out" 'OK   C17-dep-readiness' && [ "$rc" -eq 0 ]; then
    pass "C17 -> OK (enabled, keyed, doc clean)"
else
    fail "C17 clean -> rc=$rc; $(printf '%s' "$out" | grep C17)"
fi
rm -rf "$t"

echo "== C17: enabled but key absent -> WARN C17-dep-readiness (key-missing) =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/claude/commands" "$t/home/.config/obsidian-second-brain"
write_settings "$t/claude" "$WRAPPER"
printf 'x-read command\n' > "$t/claude/commands/x-read.md"
printf 'SOME_OTHER_KEY=x\n' > "$t/home/.config/obsidian-second-brain/.env"
printf 'nothing stale here\n' > "$t/catalog.md"
out="$(DEP_READY_CATALOG="$t/catalog.md" DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C17 --no-color 2>&1)"; rc=$?
if grepq "$out" 'WARN C17-dep-readiness' && grepq "$out" 'x-read is enabled but XAI_API_KEY is absent/blank' && [ "$rc" -eq 0 ]; then
    pass "C17 -> WARN (key-missing, never-fatal)"
else
    fail "C17 key-missing -> rc=$rc; $(printf '%s' "$out" | grep -A4 C17)"
fi
rm -rf "$t"

echo "== C17: enabled + keyed but catalog still says disabled -> WARN (doc-disabled) =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/claude/commands" "$t/home/.config/obsidian-second-brain"
write_settings "$t/claude" "$WRAPPER"
printf 'x-read command\n' > "$t/claude/commands/x-read.md"
printf 'XAI_API_KEY=abc123\n' > "$t/home/.config/obsidian-second-brain/.env"
printf '**Research toolkit:** disabled (needs XAI + Perplexity API keys)\n' > "$t/catalog.md"
out="$(DEP_READY_CATALOG="$t/catalog.md" DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C17 --no-color 2>&1)"; rc=$?
if grepq "$out" 'WARN C17-dep-readiness' && grepq "$out" 'x-read is enabled+keyed but a doc still marks its toolkit disabled' && [ "$rc" -eq 0 ]; then
    pass "C17 -> WARN (doc-disabled, never-fatal)"
else
    fail "C17 doc-disabled -> rc=$rc; $(printf '%s' "$out" | grep -A4 C17)"
fi
rm -rf "$t"

echo "== C17: enabled but key is quoted-empty (KEY=\"\") -> WARN (key-missing) =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/claude/commands" "$t/home/.config/obsidian-second-brain"
write_settings "$t/claude" "$WRAPPER"
printf 'x-read command\n' > "$t/claude/commands/x-read.md"
printf 'XAI_API_KEY=""\n' > "$t/home/.config/obsidian-second-brain/.env"
printf 'nothing stale here\n' > "$t/catalog.md"
out="$(DEP_READY_CATALOG="$t/catalog.md" DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C17 --no-color 2>&1)"; rc=$?
if grepq "$out" 'WARN C17-dep-readiness' && grepq "$out" 'x-read is enabled but XAI_API_KEY is absent/blank' && [ "$rc" -eq 0 ]; then
    pass "C17 -> WARN (quoted-empty value treated as missing)"
else
    fail "C17 quoted-empty -> rc=$rc; $(printf '%s' "$out" | grep -A4 C17)"
fi
rm -rf "$t"

echo "== C17: enabled but key is quoted whitespace-only (KEY=\"   \") -> WARN (key-missing) =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/claude/commands" "$t/home/.config/obsidian-second-brain"
write_settings "$t/claude" "$WRAPPER"
printf 'x-read command\n' > "$t/claude/commands/x-read.md"
printf 'XAI_API_KEY="   "\n' > "$t/home/.config/obsidian-second-brain/.env"
printf 'nothing stale here\n' > "$t/catalog.md"
out="$(DEP_READY_CATALOG="$t/catalog.md" DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C17 --no-color 2>&1)"; rc=$?
if grepq "$out" 'WARN C17-dep-readiness' && grepq "$out" 'x-read is enabled but XAI_API_KEY is absent/blank' && [ "$rc" -eq 0 ]; then
    pass "C17 -> WARN (quoted whitespace-only value treated as missing)"
else
    fail "C17 quoted-whitespace -> rc=$rc; $(printf '%s' "$out" | grep -A4 C17)"
fi
rm -rf "$t"

have_jq_c19=0
command -v jq >/dev/null 2>&1 && have_jq_c19=1

echo "== C19: stale assets + empty rules + dead exporter -> WARNs, rc0 =="
t="$(mktemp -d -t himmel-doctor-c19.XXXXXX)" || exit 1; mkdir -p "$t/claude" "$t/install/dashboards" "$t/bin"; write_settings "$t/claude" "$WRAPPER"
printf 'stale prometheus\n' > "$t/install/prometheus.yml"
printf 'stale rules\n' > "$t/install/alerts.rules.yml"
printf 'stale dashboard\n' > "$t/install/dashboards/stale.json"
cat > "$t/bin/curl" <<'EOF'
#!/bin/sh
url=''
for arg in "$@"; do url="$arg"; done
case "$url" in
  */api/v1/rules) printf '%s\n' '{"status":"success","data":{"groups":[]}}' ;;
  *:9877/metrics) exit 7 ;;
  *) exit 22 ;;
esac
EOF
chmod +x "$t/bin/curl"
out="$(DOCTOR_OBSERVABILITY_SKIP=0 DOCTOR_OBSERVABILITY_DESIRED=1 DOCTOR_OBSERVABILITY_GRAFANA=1 DOCTOR_OBSERVABILITY_INSTALL_DIR="$t/install" DOCTOR_CURL_BIN="$t/bin/curl" \
    DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C19 --no-color 2>&1)"; rc=$?
if [ "$have_jq_c19" -eq 1 ]; then
    rules_expect='Prometheus has zero rule groups'
else
    rules_expect='jq unavailable'
fi
if [ "$rc" -eq 0 ] \
    && grepq "$out" 'observability stack stale — re-run install-grafana.sh' \
    && grepq "$out" "$rules_expect" \
    && grepq "$out" 'flow exporter on http://127.0.0.1:9877/metrics is not answering' \
    && grepq "$out" 'Grafana on http://127.0.0.1:3000/api/health is not answering'; then
    pass "C19 -> all four observability drift/readiness WARNs, never-fatal"
else
    fail "C19 unhealthy -> rc=$rc; $(printf '%s' "$out" | grep C19)"
fi
rm -rf "$t"

echo "== C19: matching assets + nonempty rules + live exporter -> all OK =="
t="$(mktemp -d -t himmel-doctor-c19.XXXXXX)" || exit 1; mkdir -p "$t/claude" "$t/install/dashboards" "$t/bin"; write_settings "$t/claude" "$WRAPPER"
cp "$REPO_ROOT/scripts/observability/prometheus.yml" "$t/install/prometheus.yml"
cp "$REPO_ROOT/scripts/observability/alerts.rules.yml" "$t/install/alerts.rules.yml"
cp "$REPO_ROOT/scripts/observability/dashboards/"*.json "$t/install/dashboards/"
cat > "$t/bin/curl" <<'EOF'
#!/bin/sh
url=''
for arg in "$@"; do url="$arg"; done
case "$url" in
  */api/v1/rules) printf '%s\n' '{"status":"success","data":{"groups":[{"name":"himmel-observability"}]}}' ;;
  *:9877/metrics) printf '%s\n' 'flow_run_outcome_total 1' ;;
  *:3000/api/health) printf '%s\n' '{"database":"ok","version":"test"}' ;;
  *) exit 22 ;;
esac
EOF
chmod +x "$t/bin/curl"
out="$(HIMMEL_DOCTOR_ROOT="$REPO_ROOT" DOCTOR_OBSERVABILITY_SKIP=0 DOCTOR_OBSERVABILITY_DESIRED=1 DOCTOR_OBSERVABILITY_GRAFANA=1 DOCTOR_OBSERVABILITY_INSTALL_DIR="$t/install" DOCTOR_CURL_BIN="$t/bin/curl" \
    DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C19 --no-color 2>&1)"; rc=$?
if [ "$have_jq_c19" -eq 1 ]; then
    rules_expect='Prometheus reports 1 rule group(s)'
else
    rules_expect='jq unavailable'
fi
if [ "$rc" -eq 0 ] \
    && ! grepq "$out" 'WARN C19-observability' \
    && grepq "$out" 'installed observability assets match the repo copies' \
    && grepq "$out" "$rules_expect" \
    && grepq "$out" 'flow exporter answers on http://127.0.0.1:9877/metrics' \
    && grepq "$out" 'Grafana answers on http://127.0.0.1:3000/api/health'; then
    pass "C19 -> matching stack and live endpoints report OK"
else
    fail "C19 healthy -> rc=$rc; $(printf '%s' "$out" | grep C19)"
fi
rm -rf "$t"

echo "== C19: cmp/diff unavailable -> INFO, never claims assets match (regression) =="
NOCMPDIFF_ENV="$FAKEROOT/nocmpdiff.env"
cat > "$NOCMPDIFF_ENV" <<'EOF'
command() {
    if [ "$1" = "-v" ]; then
        case "$2" in cmp|diff) return 1 ;; esac
    fi
    builtin command "$@"
}
EOF
if BASH_ENV="$NOCMPDIFF_ENV" bash -c '! command -v cmp >/dev/null 2>&1 && ! command -v diff >/dev/null 2>&1 && command -v git >/dev/null 2>&1'; then
    pass "C19 cmp/diff fixture -> BASH_ENV command() override hides cmp/diff, keeps the rest"
else
    fail "C19 cmp/diff fixture -> BASH_ENV command() override did not take effect"
fi
t="$(mktemp -d -t himmel-doctor-c19.XXXXXX)" || exit 1; mkdir -p "$t/claude" "$t/install/dashboards" "$t/bin"; write_settings "$t/claude" "$WRAPPER"
cp "$REPO_ROOT/scripts/observability/prometheus.yml" "$t/install/prometheus.yml"
cp "$REPO_ROOT/scripts/observability/alerts.rules.yml" "$t/install/alerts.rules.yml"
cp "$REPO_ROOT/scripts/observability/dashboards/"*.json "$t/install/dashboards/"
cat > "$t/bin/curl" <<'EOF'
#!/bin/sh
url=''
for arg in "$@"; do url="$arg"; done
case "$url" in
  */api/v1/rules) printf '%s\n' '{"status":"success","data":{"groups":[{"name":"himmel-observability"}]}}' ;;
  *:9877/metrics) printf '%s\n' 'flow_run_outcome_total 1' ;;
  *:3000/api/health) printf '%s\n' '{"database":"ok","version":"test"}' ;;
  *) exit 22 ;;
esac
EOF
chmod +x "$t/bin/curl"
out="$(BASH_ENV="$NOCMPDIFF_ENV" HIMMEL_DOCTOR_ROOT="$REPO_ROOT" DOCTOR_OBSERVABILITY_SKIP=0 DOCTOR_OBSERVABILITY_DESIRED=1 DOCTOR_OBSERVABILITY_GRAFANA=1 DOCTOR_OBSERVABILITY_INSTALL_DIR="$t/install" DOCTOR_CURL_BIN="$t/bin/curl" \
    DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C19,C20 --no-color 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] \
    && grepq "$out" 'cmp/diff unavailable — installed observability assets not compared' \
    && ! grepq "$out" 'installed observability assets match the repo copies'; then
    pass "C19 -> cmp/diff unavailable emits INFO, never claims a match it never checked"
else
    fail "C19 cmp/diff-unavailable -> rc=$rc; $(printf '%s' "$out" | grep C19)"
fi
rm -rf "$t"

C20_NODE="$FAKEROOT/c20node"; mkdir -p "$C20_NODE"
c20_node_stub() { printf '#!/bin/sh\necho %s\n' "$1" > "$C20_NODE/node"; chmod +x "$C20_NODE/node"; }

echo "== C20: node major != .nvmrc -> FAIL C20-node, fatal =="
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
printf '24\n' > "$t/nvmrc"; c20_node_stub v26.7.0
out="$(DOCTOR_NVMRC="$t/nvmrc" \
    DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" NODE_MAJOR_DRIFT_OK=0 CI="" GITHUB_ACTIONS="" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" PATH="$C20_NODE:$PATH" bash "$DOC" --only C20 --no-color 2>&1)"; rc=$?
if grepq "$out" 'FAIL C20-node' && grepq "$out" 'v26.7.0' && grepq "$out" 'pins 24' && [ "$rc" -eq 1 ]; then
    pass "C20 -> FAIL (running major != pin, exit 1)"
else
    fail "C20 drift -> rc=$rc; $(printf '%s' "$out" | grep -A2 C20)"
fi
out="$(DOCTOR_NVMRC="$t/nvmrc" \
    DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" NODE_MAJOR_DRIFT_OK=1 CI="" GITHUB_ACTIONS="" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" PATH="$C20_NODE:$PATH" bash "$DOC" --only C20 --no-color 2>&1)"; rc=$?
if grepq "$out" 'WARN C20-node' && grepq "$out" 'NODE_MAJOR_DRIFT_OK=1' && [ "$rc" -eq 0 ]; then
    pass "C20 -> WARN under NODE_MAJOR_DRIFT_OK=1 (bypass honoured, exit 0)"
else
    fail "C20 bypass -> rc=$rc; $(printf '%s' "$out" | grep -A2 C20)"
fi
out="$(DOCTOR_NVMRC="$t/nvmrc" \
    DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" NODE_MAJOR_DRIFT_OK=0 CI=true GITHUB_ACTIONS="" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" PATH="$C20_NODE:$PATH" bash "$DOC" --only C20 --no-color 2>&1)"; rc=$?
if grepq "$out" 'WARN C20-node' && grepq "$out" -F 'CI — advisory here' && [ "$rc" -eq 0 ]; then
    pass "C20 -> WARN under \$CI (a runner's node is not this operator's to fix)"
else
    fail "C20 under CI -> rc=$rc; $(printf '%s' "$out" | grep -A2 C20)"
fi
if [ "$(cat "$t/nvmrc")" = "24" ]; then
    pass "C20 left .nvmrc untouched (the bump is an operator decision)"
else
    fail "C20 rewrote .nvmrc to '$(cat "$t/nvmrc")'"
fi
rm -rf "$t"

echo "== C20: node major == .nvmrc -> OK (negative control) =="
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
printf 'v24\n' > "$t/nvmrc"; c20_node_stub v24.9.0
out="$(DOCTOR_NVMRC="$t/nvmrc" \
    DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" PATH="$C20_NODE:$PATH" bash "$DOC" --only C20 --no-color 2>&1)"; rc=$?
if grepq "$out" 'OK   C20-node' && ! grepq "$out" 'WARN C20-node' && [ "$rc" -eq 0 ]; then
    pass "C20 -> OK (aligned major, no false drift)"
else
    fail "C20 aligned -> rc=$rc; $(printf '%s' "$out" | grep -A2 C20)"
fi
rm -rf "$t"

echo "== C20: a version-shaped-but-unreadable node is never reported as aligned =="
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
printf '24\n' > "$t/nvmrc"; c20_node_stub v24-corrupt
out="$(DOCTOR_NVMRC="$t/nvmrc" \
    DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" PATH="$C20_NODE:$PATH" bash "$DOC" --only C20 --no-color 2>&1)"; rc=$?
if grepq "$out" 'INFO C20-node' && ! grepq "$out" 'matches the .nvmrc pin' && [ "$rc" -eq 0 ]; then
    pass "C20 -> INFO (unreadable version, never a false 'aligned')"
else
    fail "C20 unreadable -> rc=$rc; $(printf '%s' "$out" | grep -A2 C20)"
fi
rm -rf "$t"

make_c23_repo() {
    local d="$1"
    mkdir -p "$d"
    git -C "$d" init -q
    git -C "$d" config user.email t@t
    git -C "$d" config user.name t
    printf 'base\n' > "$d/base.md"
    git -C "$d" add base.md
    git -C "$d" commit -q -m init
    git -C "$d" branch -M main
    git -C "$d" update-ref refs/remotes/origin/main refs/heads/main
}

echo "== C23: no unlanded work -> OK C23-unlanded =="
t="$(mktemp -d)"; make_c23_repo "$t/repo"; write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_UNLANDED_DIR="$t/repo" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C23 --no-color 2>&1)"
if grepq "$out" 'OK   C23-unlanded'; then pass "C23 -> OK (no unlanded branches)"; else fail "C23 -> $(printf '%s' "$out" | grep C23)"; fi
rm -rf "$t"

echo "== C23: fresh UNLANDED-LIVE branch, no PR -> INFO (not aged) =="
t="$(mktemp -d)"; make_c23_repo "$t/repo"; write_settings "$t/claude" "$WRAPPER"
git -C "$t/repo" checkout -q -b feat/fresh-unlanded
printf 'work\n' > "$t/repo/work.md"; git -C "$t/repo" add work.md
GIT_AUTHOR_DATE="@$(date +%s) +0000" GIT_COMMITTER_DATE="@$(date +%s) +0000" git -C "$t/repo" commit -q -m "feat: add work"
git -C "$t/repo" checkout -q main
out="$(DOCTOR_UNLANDED_DIR="$t/repo" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    GH_CMD="$t/no-such-gh" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C23 --no-color 2>&1)"
if grepq "$out" 'INFO C23-unlanded' && grepq "$out" -F 'none aged' && ! grepq "$out" 'WARN C23-unlanded'; then
    pass "C23 -> INFO (fresh unlanded, not aged)"
else
    fail "C23 fresh -> $(printf '%s' "$out" | grep C23)"
fi
rm -rf "$t"

echo "== C23: AGED UNLANDED-LIVE branch, no PR -> WARN C23-unlanded =="
t="$(mktemp -d)"; make_c23_repo "$t/repo"; write_settings "$t/claude" "$WRAPPER"
git -C "$t/repo" checkout -q -b feat/aged-unlanded
printf 'work\n' > "$t/repo/work.md"; git -C "$t/repo" add work.md
GIT_AUTHOR_DATE="@$(( $(date +%s) - 50*3600 )) +0000" GIT_COMMITTER_DATE="@$(( $(date +%s) - 50*3600 )) +0000" git -C "$t/repo" commit -q -m "feat: add old work"
git -C "$t/repo" checkout -q main
out="$(DOCTOR_UNLANDED_DIR="$t/repo" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    GH_CMD="$t/no-such-gh" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C23 --no-color 2>&1)"
if grepq "$out" 'WARN C23-unlanded' && grepq "$out" -F 'aged unlanded'; then
    pass "C23 -> WARN (aged unlanded branch)"
else
    fail "C23 aged -> $(printf '%s' "$out" | grep C23)"
fi
rm -rf "$t"

echo "== C23: only a LANDED-ELSEWHERE branch (empty delta), no UNLANDED-LIVE -> INFO =="
t="$(mktemp -d)"; make_c23_repo "$t/repo"; write_settings "$t/claude" "$WRAPPER"
git -C "$t/repo" checkout -q -b feat/already-landed
printf 'extra\n' > "$t/repo/extra.md"; git -C "$t/repo" add extra.md; git -C "$t/repo" commit -q -m "add extra"
rm -f "$t/repo/extra.md"; git -C "$t/repo" add -A; git -C "$t/repo" commit -q -m "revert extra"
git -C "$t/repo" checkout -q main
out="$(DOCTOR_UNLANDED_DIR="$t/repo" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    GH_CMD="$t/no-such-gh" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C23 --no-color 2>&1)"
if grepq "$out" 'INFO C23-unlanded' && grepq "$out" -F 'landed-elsewhere' && ! grepq "$out" 'WARN C23-unlanded'; then
    pass "C23 -> INFO (landed-elsewhere only, no unlanded live work)"
else
    fail "C23 landed-elsewhere -> $(printf '%s' "$out" | grep C23)"
fi
rm -rf "$t"

echo "== C23: unresolvable base (no origin/main ref at all) -> INFO, not a false-clean OK =="
t="$(mktemp -d)"; make_wt_repo "$t/repo"; write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_UNLANDED_DIR="$t/repo" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    GH_CMD="$t/no-such-gh" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C23 --no-color 2>&1)"
if grepq "$out" 'INFO C23-unlanded' && grepq "$out" -F 'scan produced no data' && ! grepq "$out" 'OK   C23-unlanded'; then
    pass "C23 -> INFO (unresolvable base, never a false-clean OK)"
else
    fail "C23 unresolvable-base -> $(printf '%s' "$out" | grep C23)"
fi
rm -rf "$t"

echo "== C23: DOCTOR_UNLANDED_DIR points at a nonexistent directory -> INFO, not a false-clean OK =="
t="$(mktemp -d)"; write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_UNLANDED_DIR="$t/no-such-dir" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    GH_CMD="$t/no-such-gh" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C23 --no-color 2>&1)"
if grepq "$out" 'INFO C23-unlanded' && grepq "$out" -F 'scan produced no data' && ! grepq "$out" 'OK   C23-unlanded'; then
    pass "C23 -> INFO (cd-into-scan_dir failure, never a false-clean OK)"
else
    fail "C23 cd-failure -> $(printf '%s' "$out" | grep C23)"
fi
rm -rf "$t"

# shellcheck disable=SC2016  # single-quoted $1/$2/$3 are emitted literally for the fake binary's own /bin/sh
fake_task_probe() {
    local dir="$1"; shift
    mkdir -p "$dir"
    {
        printf '#!/bin/sh\n'
        printf 'if [ "$1" = "-l" ]; then\n'
        printf '    :\n'
        for n in "$@"; do printf '    printf "%%s\\n" "0 0 * * * true # %s"\n' "$n"; done
        printf 'fi\n'
        printf 'exit 0\n'
    } > "$dir/crontab"
    chmod +x "$dir/crontab"
}

echo "== C24: no observability registry -> OK C24-cadence-registry =="
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'OK   C24-cadence-registry' && grepq "$out" -F 'no cadence observability registry yet'; then
    pass "C24 -> OK (no registry)"
else
    fail "C24 no-registry -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: registry present, empty expected_tasks -> OK C24-cadence-registry =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/home/.himmel"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[],"expected_tasks":[]}\n' > "$t/home/.himmel/observability.json"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'OK   C24-cadence-registry' && grepq "$out" -F 'no cadence tasks expected'; then
    pass "C24 -> OK (empty expected_tasks)"
else
    fail "C24 empty-expected -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: malformed registry (invalid JSON) -> INFO, not a false-clean OK (codex-3) =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/home/.himmel"; write_settings "$t/claude" "$WRAPPER"
printf '{not valid json\n' > "$t/home/.himmel/observability.json"
out="$(DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'INFO C24-cadence-registry' && grepq "$out" -F 'could not be parsed' && ! grepq "$out" 'OK   C24-cadence-registry'; then
    pass "C24 -> INFO (malformed registry, never a false-clean OK)"
else
    fail "C24 malformed -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: expected task present on the live scheduler -> OK C24-cadence-registry =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[{"name":"qmd","cadence_seconds":14400}],"expected_tasks":["HIMMEL-Qmd-Reindex"]}\n' > "$t/home/.himmel/observability.json"
fake_task_probe "$t/probe" "HIMMEL-Qmd-Reindex"
out="$(PATH="$t/probe:$PATH" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'OK   C24-cadence-registry' && grepq "$out" -F 'expected cadence task(s) present' && ! grepq "$out" 'WARN C24-cadence-registry'; then
    pass "C24 -> OK (expected task present)"
else
    fail "C24 present -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: expected task ABSENT from the live scheduler -> WARN C24-cadence-registry =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[{"name":"qmd","cadence_seconds":14400}],"expected_tasks":["HIMMEL-Qmd-Reindex"]}\n' > "$t/home/.himmel/observability.json"
fake_task_probe "$t/probe"
out="$(PATH="$t/probe:$PATH" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'WARN C24-cadence-registry' && grepq "$out" -F 'expected-but-absent cadence task(s): HIMMEL-Qmd-Reindex'; then
    pass "C24 -> WARN (expected task absent)"
else
    fail "C24 absent -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

# shellcheck disable=SC2016  # $1 is emitted literally for the fake binary's own /bin/sh
fake_cron_lines() {
    local dir="$1" n; shift
    mkdir -p "$dir"
    : > "$dir/crontab.txt"
    for n in "$@"; do printf '%s\n' "$n" >> "$dir/crontab.txt"; done
    printf '#!/bin/sh\nif [ "$1" = "-l" ]; then cat "%s/crontab.txt"; fi\nexit 0\n' "$dir" > "$dir/crontab"
    chmod +x "$dir/crontab"
}
c24_run() {
    PATH="$1/probe:$PATH" DOCTOR_MCP_PLUGINS_GLOB="$1/none/*.mcp.json" CLAUDE_DIR="$1/claude" HOME="$1/home" bash "$DOC" --only C24 --no-color 2>&1
}

echo "== C24: retired code-map tasks are ignored in expected_tasks and retired runners, while live and custom runners still alert =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[],"expected_tasks":["HIMMEL-GraphMap-Luna","HIMMEL-GraphMap-Himmel","HIMMEL-GraphMapAst-Luna","HIMMEL-GraphMapAst-Himmel","HIMMEL-GraphPublish-Himmel","HIMMEL-GraphSemantic-Luna","HIMMEL-GraphChoices"]}\n' > "$t/home/.himmel/observability.json"
fake_cron_lines "$t/probe" \
    "15 06 * * * $t/home/.claude/graphmap-cadence/graphmap-luna.sh # HIMMEL-GraphMap-Luna" \
    "15 06 * * * $t/home/.claude/graphmap-cadence/graphmap-himmel.sh # HIMMEL-GraphMap-Himmel" \
    "15 06 * * * $t/home/.claude/graphmap-cadence/graphmap-ast-luna.sh # HIMMEL-GraphMapAst-Luna" \
    "15 06 * * * $t/home/.claude/graphmap-cadence/graphmap-ast-himmel.sh # HIMMEL-GraphMapAst-Himmel" \
    "15 06 * * * $t/home/.claude/graphmap-cadence/graphmap-publish-himmel.sh # HIMMEL-GraphPublish-Himmel" \
    "15 06 * * * $t/home/.claude/graphmap-cadence/graphmap-semantic-luna.sh # HIMMEL-GraphSemantic-Luna" \
    "15 06 * * * $t/home/.claude/graph-choices-cadence/graph-choices.sh # HIMMEL-GraphChoices"
out="$(GRAPHMAP_BAT_DIR="" GRAPH_CHOICES_BAT_DIR="" c24_run "$t")"
if grepq "$out" 'OK   C24-cadence-registry' && grepq "$out" -F 'no cadence tasks expected' && ! grepq "$out" -E '(WARN|FAIL) C24-cadence-registry'; then
    pass "C24 -> OK (retired code-map tasks and retired runners ignored)"
else
    fail "C24 retired-only -> $(printf '%s' "$out" | grep C24)"
fi
printf '{"flows":[],"expected_tasks":["HIMMEL-GraphMap-Himmel","HIMMEL-Qmd-Reindex"]}\n' > "$t/home/.himmel/observability.json"
fake_cron_lines "$t/probe" \
    "15 06 * * * $t/missing-custom-runner.sh # HIMMEL-GraphMap-Custom" \
    "20 06 * * * $t/opt/other/graphmap-luna.sh # HIMMEL-GraphMap-Luna" \
    "25 06 * * * $t/home/.claude/graphmap-cadence/graphmap-himmel.sh ; $t/opt/backup.sh # HIMMEL-GraphMap-Himmel" \
    "30 06 * * * /bin/sh $t/home/.claude/graphmap-cadence/graphmap-ast-luna.sh ; $t/opt/second.sh # HIMMEL-GraphMapAst-Luna" \
    "35 06 * * * $t/home/.claude/graphmap-cadence/graphmap-ast-himmel.sh; $t/opt/third.sh # HIMMEL-GraphMapAst-Himmel" \
    "40 06 * * * \"$t/home/.claude/graphmap-cadence/graphmap-semantic-luna.sh\"; $t/opt/fourth.sh # HIMMEL-GraphSemantic-Luna" \
    "45 06 * * * $t/home/.claude/graphmap-cadence/graphmap-publish-himmel.sh;$t/opt/fifth.sh # HIMMEL-GraphPublish-Himmel" \
    "50 06 * * * \"$t/home/.claude/graphmap-cadence/graphmap-luna.sh\";$t/opt/sixth.sh # HIMMEL-GraphMap-Luna" \
    "55 06 * * * '$t/home/.claude/graph-choices-cadence/graph-choices.sh'&&$t/opt/seventh.sh # HIMMEL-GraphChoices"
out="$(GRAPHMAP_BAT_DIR="" GRAPH_CHOICES_BAT_DIR="" c24_run "$t")"
if grepq "$out" 'WARN C24-cadence-registry' && grepq "$out" -F 'HIMMEL-Qmd-Reindex' && ! grepq "$out" -F 'graphmap-cadence/' && ! grepq "$out" -F 'graph-choices-cadence/' \
    && grepq "$out" -F 'opt/backup.sh' && grepq "$out" -F 'opt/second.sh' \
    && grepq "$out" -F 'opt/third.sh' && grepq "$out" -F 'opt/fourth.sh' && grepq "$out" -F 'opt/fifth.sh' \
    && grepq "$out" -F 'opt/sixth.sh' && grepq "$out" -F 'opt/seventh.sh' \
    && grepq "$out" 'FAIL C24-cadence-registry' && grepq "$out" -F 'HIMMEL-GraphMap-Custom' && grepq "$out" -F 'opt/other/graphmap-luna.sh'; then
    pass "C24 -> WARN names only the absent live task and FAIL still catches custom runners and a second program on a retired line"
else
    fail "C24 retired+live+custom -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== Retired checks C68 C86 C99 are absent from --only =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/home"; write_settings "$t/claude" "$WRAPPER"
retired_ok=1
for cid in C68 C86 C99; do
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --no-color --only "$cid" >/dev/null 2>&1
    if [ "$?" -ne 2 ]; then retired_ok=0; fail "retired $cid still accepted by --only"; fi
done
if [ "$retired_ok" -eq 1 ]; then pass "retired checks C68 C86 C99 are rejected by --only (rc 2)"; fi
rm -rf "$t"

echo "== C24: runner exists but calls a missing script -> FAIL naming the script =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 dead script: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home" "$t/probe" "$t/runner"; write_settings "$t/claude" "$WRAPPER"
printf '#!/usr/bin/env bash\nbash %s/scripts/eval/leg-digest/failure-review-cadence.sh run --vault %s/vault\n' "$t" "$t" > "$t/runner/failure-review-cadence.sh"
chmod +x "$t/runner/failure-review-cadence.sh"
fake_cron_lines "$t/probe" "15 06 * * * \"$t/runner/failure-review-cadence.sh\" # HIMMEL-FailureReview"
out="$(c24_run "$t")"
if grepq "$out" 'FAIL C24-cadence-registry' && grepq "$out" -F "$t/scripts/eval/leg-digest/failure-review-cadence.sh" && grepq "$out" -F 'arm --force'; then
    pass "C24 -> FAIL (runner calls a missing script; path and re-arm remedy named)"
else
    fail "C24 dead script -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: the runner itself is missing -> FAIL naming the runner =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 dead runner: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
fake_cron_lines "$t/probe" "15 06 * * * \"$t/runner/failure-review-cadence.sh\" # HIMMEL-FailureReview"
out="$(c24_run "$t")"
if grepq "$out" 'FAIL C24-cadence-registry' && grepq "$out" -F "$t/runner/failure-review-cadence.sh"; then
    pass "C24 -> FAIL (runner missing; path named)"
else
    fail "C24 dead runner -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: runner and script both exist, plus a bare-command cron line -> no FAIL =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 live runner: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home" "$t/probe" "$t/runner" "$t/scripts/eval/worker-digest"; write_settings "$t/claude" "$WRAPPER"
: > "$t/scripts/eval/worker-digest/failure-review-cadence.sh"
printf '#!/usr/bin/env bash\nbash %s/scripts/eval/worker-digest/failure-review-cadence.sh run --vault %s/vault\n' "$t" "$t" > "$t/runner/failure-review-cadence.sh"
chmod +x "$t/runner/failure-review-cadence.sh"
fake_cron_lines "$t/probe" "15 06 * * * \"$t/runner/failure-review-cadence.sh\" # HIMMEL-FailureReview" "0 0 * * * true # HIMMEL-Qmd-Reindex"
out="$(c24_run "$t")"
if ! grepq "$out" 'FAIL C24-cadence-registry'; then
    pass "C24 -> no FAIL (live runner and script; a non-path command is skipped)"
else
    fail "C24 live runner -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: the suite reads an empty stub crontab, never the real one =="
if [ "$(command -v crontab)" = "$DOCTOR_CRON_STUB_DIR/crontab" ] && [ -z "$(crontab -l)" ]; then
    pass "C24 -> the default crontab on PATH is the empty suite stub"
else
    fail "C24 hermetic crontab -> $(command -v crontab)"
fi

echo "== C24: a quoted runner path with a space is not resolved -> no false FAIL =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 quoted space: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
fake_cron_lines "$t/probe" "15 06 * * * \"$t/no such dir/runner.sh\" # HIMMEL-FailureReview"
out="$(c24_run "$t")"
if ! grepq "$out" 'FAIL C24-cadence-registry'; then
    pass "C24 -> no FAIL (unterminated quote word is skipped, not printed as a dead path)"
else
    fail "C24 quoted space -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: a backslash-escaped runner path with a space is not resolved -> no false FAIL =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 escaped space: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
fake_cron_lines "$t/probe" "15 06 * * * $t/no\\ such\\ dir/runner.sh # HIMMEL-FailureReview"
out="$(c24_run "$t")"
if ! grepq "$out" 'FAIL C24-cadence-registry'; then
    pass "C24 -> no FAIL (trailing-backslash word is skipped)"
else
    fail "C24 escaped space -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: a commented-out HIMMEL row is not a cron row -> no FAIL =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 commented row: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
fake_cron_lines "$t/probe" "# 15 06 * * * \"$t/runner/gone.sh\" # HIMMEL-FailureReview"
out="$(c24_run "$t")"
if ! grepq "$out" 'FAIL C24-cadence-registry'; then
    pass "C24 -> no FAIL (commented-out row is ignored)"
else
    fail "C24 commented row -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

c24_runner_case() {
    local label="$1" expect="$2" needle="$3" t out l; shift 3
    t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 $label: mktemp -d failed"; exit 1; }
    mkdir -p "$t/claude" "$t/home" "$t/probe" "$t/runner" "$t/scripts/lib"; write_settings "$t/claude" "$WRAPPER"
    : > "$t/scripts/lib/usage-preflight.sh"
    { printf '#!/usr/bin/env bash\n'; for l in "$@"; do printf '%s\n' "${l//@T@/$t}"; done; } > "$t/runner/r.sh"
    chmod +x "$t/runner/r.sh"
    fake_cron_lines "$t/probe" "15 06 * * * \"$t/runner/r.sh\" # HIMMEL-FailureReview"
    out="$(c24_run "$t")"
    if [ "$expect" = fail ]; then
        if grepq "$out" 'FAIL C24-cadence-registry' && grepq "$out" -F "${needle//@T@/$t}"; then pass "C24 $label -> FAIL naming the script"; else fail "C24 $label -> $(printf '%s' "$out" | grep C24)"; fi
    else
        if grepq "$out" 'C24-cadence-registry' && ! grepq "$out" 'FAIL C24-cadence-registry'; then pass "C24 $label -> no FAIL"; else fail "C24 $label -> $(printf '%s' "$out" | grep C24)"; fi
    fi
    rm -rf "$t"
}
echo "== C24: runner shapes the cadence generators write =="
# shellcheck disable=SC2016  # the runner lines keep their $ literal
c24_runner_case 'a $( ) capture whose assignment opens the command' ok '' \
    '_bank=$(CADENCE_USAGE_WORKER=x @T@/scripts/lib/usage-preflight.sh) || _bank='
# shellcheck disable=SC2016
c24_runner_case 'a brace group around a script (control: existing script)' ok '' \
    '{ [ "$_o" = complete ] && @T@/scripts/lib/usage-preflight.sh --stamp .; } || true'
# shellcheck disable=SC2016
c24_runner_case 'a missing script after an opening parenthesis' fail '@T@/missing/q.sh' \
    '_rc=0; ( /usr/bin/bash @T@/missing/q.sh --qmd-bin x; _m=$?; exit $_m )'
# shellcheck disable=SC2016
c24_runner_case 'a missing script after unset' fail '@T@/missing/a.sh' \
    '_rc=0; unset X; /usr/bin/bash @T@/missing/a.sh'
# shellcheck disable=SC2016
c24_runner_case 'a missing script after --qmd-js' fail '@T@/missing/qmd.js' \
    '/usr/bin/bash @T@/scripts/lib/usage-preflight.sh --qmd-bin /usr/bin/qmd --qmd-js @T@/missing/qmd.js'
# shellcheck disable=SC2016
c24_runner_case 'a missing script in --qmd-js= form' fail '@T@/missing/qmd-eq.js' \
    '/usr/bin/bash @T@/scripts/lib/usage-preflight.sh --qmd-bin /usr/bin/qmd --qmd-js=@T@/missing/qmd-eq.js'
# shellcheck disable=SC2016
c24_runner_case 'a missing script inside x=$(...)' fail '@T@/missing/sub.sh' \
    'x=$(@T@/missing/sub.sh)'
# shellcheck disable=SC2016
c24_runner_case 'a missing script inside quoted x="$(...)"' fail '@T@/missing/sub-quoted.sh' \
    'x="$(@T@/missing/sub-quoted.sh)"'
# shellcheck disable=SC2016
c24_runner_case 'a missing script with arguments inside quoted x="$(... --flag)"' fail '@T@/missing/sub-args.sh' \
    'x="$(@T@/missing/sub-args.sh --flag)"'
# shellcheck disable=SC2016
c24_runner_case 'a missing script via bash inside quoted x="$(bash ... --flag)"' fail '@T@/missing/sub-bash.sh' \
    'x="$(bash @T@/missing/sub-bash.sh --flag)"'
# shellcheck disable=SC2016
c24_runner_case 'a missing script after -- inside quoted x="$(bash -- ...)"' fail '@T@/missing/sub-dash.sh' \
    'x="$(bash -- @T@/missing/sub-dash.sh)"'
# shellcheck disable=SC2016
c24_runner_case 'a missing script printed by echo inside quoted x="$(echo ... --flag)" is ignored' ok '' \
    'x="$(echo @T@/missing/sub-echo.sh --flag)"'
# shellcheck disable=SC2016
c24_runner_case 'a missing script glued after ; following echo inside quoted x="$(echo hello;...)" fails' fail '@T@/missing/sub-semi.sh' \
    'x="$(echo hello;@T@/missing/sub-semi.sh)"'
# shellcheck disable=SC2016
c24_runner_case 'a missing script printed by echo after a space inside quoted x="$( echo ... --flag)" is ignored' ok '' \
    'x="$( echo @T@/missing/sub-echo-sp.sh --flag)"'
# shellcheck disable=SC2016
c24_runner_case 'a missing script after a quoted echo arg and ; inside x="$(echo '\''hello'\'';...)" fails' fail '@T@/missing/sub-qsemi.sh' \
    "x=\"\$(echo 'hello';@T@/missing/sub-qsemi.sh)\""
# shellcheck disable=SC2016
c24_runner_case 'an escaped semicolon inside echo does not split a command in x="$(echo hello\;...)"' ok '' \
    'x="$(echo hello\;@T@/missing/sub-escsemi.sh)"'
# shellcheck disable=SC2016
c24_runner_case 'a missing script after echo --flag ;... inside x="$(...)" fails' fail '@T@/missing/sub-flagsemi.sh' \
    'x="$(echo --flag ;@T@/missing/sub-flagsemi.sh)"'
# shellcheck disable=SC2016
c24_runner_case 'a missing script after a multi-word quoted echo arg and ; inside x="$(echo '\''hello world'\'';...)" fails' fail '@T@/missing/sub-qspace.sh' \
    "x=\"\$(echo 'hello world';@T@/missing/sub-qspace.sh)\""
# shellcheck disable=SC2016
c24_runner_case 'a literal } inside an echo argument does not split a command in x="$(echo hello}...)"' ok '' \
    'x="$(echo hello}@T@/missing/sub-brace.sh)"'
# shellcheck disable=SC2016
c24_runner_case 'a literal double quote inside a single-quoted echo arg does not hide a following ; command' fail '@T@/missing/sub-mixq.sh' \
    "x=\"\$(echo 'say\" hello';@T@/missing/sub-mixq.sh)\""
# shellcheck disable=SC2016
c24_runner_case 'an unclosed quote opened after ; in the same token still quotes following words' ok '' \
    "true;printf>'prefix @T@/missing/decoy.sh suffix'"
# shellcheck disable=SC2016
c24_runner_case 'an unclosed quote opened in an assignment after ; still quotes following words' ok '' \
    "true;FOO='prefix @T@/missing/decoy-assign.sh suffix'"
# shellcheck disable=SC2016
c24_runner_case 'a missing script glued to a redirect' fail '@T@/missing/redir.sh' \
    '@T@/missing/redir.sh>@T@/out.log'
# shellcheck disable=SC2016
c24_runner_case 'a missing script glued to a pipe' fail '@T@/missing/pipe.sh' \
    '@T@/missing/pipe.sh|cat'
# shellcheck disable=SC2016
c24_runner_case 'a missing script mentioned in echo text is ignored' ok '' \
    'echo "would run @T@/missing/echoed.sh now"'
# shellcheck disable=SC2016
c24_runner_case 'a missing script mentioned in env echo text is ignored' ok '' \
    'env echo "would run @T@/missing/echoed-env.sh now"'
# shellcheck disable=SC2016
c24_runner_case 'a missing script in an inline comment is ignored' ok '' \
    'true # replaced @T@/missing/commented.sh'
# shellcheck disable=SC2016
c24_runner_case 'a quoted hash does not hide a following missing script' fail '@T@/missing/after-hash.sh' \
    'printf "%s\n" "issue #123"; @T@/missing/after-hash.sh'
# shellcheck disable=SC2016
c24_runner_case 'a missing script behind a same-line [ -x ... ] && gate is ignored' ok '' \
    '[ -x @T@/missing/gated.sh ] && @T@/missing/gated.sh'
# shellcheck disable=SC2016
c24_runner_case 'a missing script behind a multi-line if [ -x ... ] gate is ignored' ok '' \
    'if [ -x @T@/missing/gated2.sh ]; then' \
    '  @T@/missing/gated2.sh' \
    'fi'
# shellcheck disable=SC2016
c24_runner_case 'control: a missing script after [ -x ... ] || still fails' fail '@T@/missing/or-gated.sh' \
    '[ -x @T@/missing/or-gated.sh ] || @T@/missing/or-gated.sh'
# shellcheck disable=SC2016
c24_runner_case 'control: a missing script after [ ! -x ... ] && still fails' fail '@T@/missing/neg-gated.sh' \
    '[ ! -x @T@/missing/neg-gated.sh ] && @T@/missing/neg-gated.sh'
# shellcheck disable=SC2016
c24_runner_case 'control: a missing script in the else branch of if [ -x ... ] still fails' fail '@T@/missing/else-gated.sh' \
    'if [ -x @T@/missing/else-gated.sh ]; then' \
    '  true' \
    'else' \
    '  @T@/missing/else-gated.sh' \
    'fi'
# shellcheck disable=SC2016
c24_runner_case 'a missing script after glued ]&& still fails' fail '@T@/missing/glued.sh' \
    '[ -x @T@/scripts/lib/usage-preflight.sh ]&& @T@/missing/glued.sh'
# shellcheck disable=SC2016
c24_runner_case 'an unconditional second call after a semicolon is not suppressed by an earlier [ -x ... ] && gate' fail '@T@/missing/semi.sh' \
    '[ -x @T@/missing/semi.sh ] && @T@/missing/semi.sh; @T@/missing/semi.sh'
# shellcheck disable=SC2016
c24_runner_case 'an OR fallback after a gated command is not suppressed by the earlier [ -x ... ] && gate' fail '@T@/missing/or-after.sh' \
    '[ -x @T@/missing/or-after.sh ] && @T@/missing/or-after.sh || @T@/missing/or-after.sh'

echo "== C24: gated path is skipped while ungated sibling fails =="
t="$(mktemp -d "$(dirname "$HIMMEL_DOCTOR_NOOP_HANDOVER")/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 gated sibling: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home" "$t/probe" "$t/runner"; write_settings "$t/claude" "$WRAPPER"
printf '#!/usr/bin/env bash\n[ -x %s/missing/gated.sh ] && %s/missing/other.sh\n' "$t" "$t" > "$t/runner/r.sh"
chmod +x "$t/runner/r.sh"
fake_cron_lines "$t/probe" "15 06 * * * \"$t/runner/r.sh\" # HIMMEL-FailureReview"
out="$(c24_run "$t")"
if grepq "$out" 'FAIL C24-cadence-registry' && grepq "$out" -F "$t/missing/other.sh" && ! grepq "$out" -F "$t/missing/gated.sh"; then
    pass "C24 gated sibling -> FAIL names only the ungated path"
else
    fail "C24 gated sibling -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: /bin/sh /runner.sh and bash --norc /runner.sh walk into the runner script =="
t="$(mktemp -d "$(dirname "$HIMMEL_DOCTOR_NOOP_HANDOVER")/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 /bin/sh runner: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home" "$t/probe" "$t/runner"; write_settings "$t/claude" "$WRAPPER"
printf '#!/bin/sh\n%s/missing/inside-sh.sh\n' "$t" > "$t/runner/r.sh"
chmod +x "$t/runner/r.sh"
fake_cron_lines "$t/probe" "15 06 * * * /bin/sh \"$t/runner/r.sh\" # HIMMEL-FailureReview"
out="$(c24_run "$t")"
if grepq "$out" 'FAIL C24-cadence-registry' && grepq "$out" -F "$t/missing/inside-sh.sh"; then
    pass "C24 /bin/sh runner -> FAIL naming the dead script inside the runner"
else
    fail "C24 /bin/sh runner -> $(printf '%s' "$out" | grep C24)"
fi
fake_cron_lines "$t/probe" "15 06 * * * bash --norc \"$t/runner/r.sh\" # HIMMEL-FailureReview"
out="$(c24_run "$t")"
if grepq "$out" 'FAIL C24-cadence-registry' && grepq "$out" -F "$t/missing/inside-sh.sh"; then
    pass "C24 bash --norc runner -> FAIL naming the dead script inside the runner"
else
    fail "C24 bash --norc runner -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: the runners the real pipeline-cadence.sh arm writes walk clean =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 real arm: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home" "$t/probe" "$t/pc" "$t/vault" "$t/bin"; write_settings "$t/claude" "$WRAPPER"
printf '#!/bin/sh\nexit 0\n' > "$t/bin/claude"; chmod +x "$t/bin/claude"
# shellcheck disable=SC2016  # the stub's own $1 stays literal
printf '#!/bin/sh\ncase "$1" in -l) cat "%s/state" 2>/dev/null || { echo "no crontab for tester" >&2; exit 1; } ;; -) cat > "%s/state" ;; esac\n' "$t" "$t" > "$t/armcron"
chmod +x "$t/armcron"
if env OSTYPE=linux-gnu HOME="$t/home" PATH="$t/bin:$PATH" PIPELINE_CRONTAB="$t/armcron" PIPELINE_BAT_DIR="$t/pc" \
    bash "$REPO_ROOT/scripts/luna/pipeline-cadence.sh" arm --vault "$t/vault" > /dev/null 2>&1 && [ -s "$t/state" ]; then
    cp "$t/state" "$t/probe/crontab.txt"
    # shellcheck disable=SC2016
    printf '#!/bin/sh\nif [ "$1" = "-l" ]; then cat "%s/probe/crontab.txt"; fi\n' "$t" > "$t/probe/crontab"; chmod +x "$t/probe/crontab"
    out="$(c24_run "$t")"
    if [ "$(grep -c 'HIMMEL-Pipeline' "$t/probe/crontab.txt")" -eq 4 ] && grepq "$out" 'C24-cadence-registry' && ! grepq "$out" 'FAIL C24-cadence-registry'; then
        pass "C24 -> no FAIL over the four runners pipeline-cadence.sh arm writes"
    else
        fail "C24 real arm -> $(printf '%s' "$out" | grep C24)"
    fi
else
    fail "C24 real arm: pipeline-cadence.sh arm did not install the runners"
fi
rm -rf "$t"

echo "== C24: an indented commented-out HIMMEL row is not a cron row -> no FAIL =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 indented comment: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
fake_cron_lines "$t/probe" "  # 15 06 * * * \"$t/runner/gone.sh\" # HIMMEL-FailureReview"
out="$(c24_run "$t")"
if grepq "$out" 'C24-cadence-registry' && ! grepq "$out" 'FAIL C24-cadence-registry'; then
    pass "C24 -> no FAIL (an indented commented-out row is ignored)"
else
    fail "C24 indented comment -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: an absolute data path after an option flag is not a script -> no false FAIL =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 option operand: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home" "$t/probe" "$t/runner"; write_settings "$t/claude" "$WRAPPER"
: > "$t/runner/r.sh"; chmod +x "$t/runner/r.sh"
fake_cron_lines "$t/probe" "15 06 * * * \"$t/runner/r.sh\" --output $t/out/generated.js # HIMMEL-FailureReview"
out="$(c24_run "$t")"
if grep -qF '# HIMMEL-FailureReview' < <(PATH="$t/probe:$PATH" crontab -l 2>/dev/null) && grepq "$out" 'C24-cadence-registry' && ! grepq "$out" 'FAIL C24-cadence-registry'; then
    pass "C24 -> no FAIL (the operand of an option flag is data, not a script)"
else
    fail "C24 option operand -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: an interpreter flag before a missing script on the cron row -> FAIL naming the script =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 interpreter flag row: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
fake_cron_lines "$t/probe" "15 06 * * * bash -e $t/missing/s.sh # HIMMEL-FailureReview"
out="$(c24_run "$t")"
if grepq "$out" 'FAIL C24-cadence-registry' && grepq "$out" -F "$t/missing/s.sh"; then
    pass "C24 -> FAIL (a boolean interpreter flag does not hide the missing script)"
else
    fail "C24 interpreter flag row -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: an interpreter flag before a missing script inside the runner -> FAIL naming the script =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-dead.XXXXXX")" || { fail "C24 interpreter flag runner: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home" "$t/probe" "$t/runner"; write_settings "$t/claude" "$WRAPPER"
printf '#!/usr/bin/env bash\nbash -e %s/missing/s.sh run\n' "$t" > "$t/runner/r.sh"
chmod +x "$t/runner/r.sh"
fake_cron_lines "$t/probe" "15 06 * * * \"$t/runner/r.sh\" # HIMMEL-FailureReview"
out="$(c24_run "$t")"
if grepq "$out" 'FAIL C24-cadence-registry' && grepq "$out" -F "$t/missing/s.sh"; then
    pass "C24 -> FAIL (a boolean interpreter flag inside the runner does not hide the missing script)"
else
    fail "C24 interpreter flag runner -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: scheduler probe itself fails (access-denied/transient) -> INFO, not a false-mass-WARN (codex-1, CR round 3) =="
t="$(mktemp -d)"; mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[{"name":"qmd","cadence_seconds":14400}],"expected_tasks":["HIMMEL-Qmd-Reindex"]}\n' > "$t/home/.himmel/observability.json"
printf '#!/bin/sh\necho "crontab: permission denied" >&2\nexit 1\n' > "$t/probe/crontab"; chmod +x "$t/probe/crontab"
out="$(PATH="$t/probe:$PATH" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'INFO C24-cadence-registry' && grepq "$out" -F 'unreachable' && ! grepq "$out" 'WARN C24-cadence-registry' && ! grepq "$out" 'OK   C24-cadence-registry'; then
    pass "C24 -> INFO (scheduler probe unavailable, never a false mass-WARN)"
else
    fail "C24 scheduler-unavailable -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: HimmelTelegramBridge armed via systemd, no crontab row -> present, OK (the ticket's bug: pre-fix this WARNs) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-sysd.XXXXXX")" || { fail "C24 systemd-present: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[],"expected_tasks":["HimmelTelegramBridge"]}\n' > "$t/home/.himmel/observability.json"
fake_task_probe "$t/probe"
fake_systemctl "$t/probe" enabled 424242 0
out="$(PATH="$FAKEBIN:$t/probe:$PATH" HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'OK   C24-cadence-registry' && grepq "$out" -F 'expected cadence task(s) present' && ! grepq "$out" 'WARN C24-cadence-registry'; then
    pass "C24 -> OK (HimmelTelegramBridge present via systemd)"
else
    fail "C24 systemd-present -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24 (CR round 1 E1): HimmelTelegramBridge enabled-runtime (not permanent 'enabled') -> STILL present, OK -- a narrower repeat of this ticket's own bug if misclassified =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-sysd.XXXXXX")" || { fail "C24 systemd-enabled-runtime: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[],"expected_tasks":["HimmelTelegramBridge"]}\n' > "$t/home/.himmel/observability.json"
fake_task_probe "$t/probe"
fake_systemctl "$t/probe" enabledruntime 424242 0
out="$(PATH="$FAKEBIN:$t/probe:$PATH" HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'OK   C24-cadence-registry' && grepq "$out" -F 'expected cadence task(s) present' && ! grepq "$out" 'WARN C24-cadence-registry'; then
    pass "C24 -> OK (enabled-runtime counts as present, same as enabled)"
else
    fail "C24 systemd-enabled-runtime -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: HimmelTelegramBridge NOT enabled via systemd, no crontab row -> still absent, WARN (fix must not blanket-excuse the task) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-sysd.XXXXXX")" || { fail "C24 systemd-disabled: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[],"expected_tasks":["HimmelTelegramBridge"]}\n' > "$t/home/.himmel/observability.json"
fake_task_probe "$t/probe"
fake_systemctl "$t/probe" disabled
out="$(PATH="$FAKEBIN:$t/probe:$PATH" HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'WARN C24-cadence-registry' && grepq "$out" -F 'HimmelTelegramBridge'; then
    pass "C24 -> WARN (systemd reports NOT enabled, still counted absent)"
else
    fail "C24 systemd-disabled -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: HimmelTelegramBridge expected, NO systemctl at all -> falls back to crontab probe, unchanged pre-fix behavior =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-sysd.XXXXXX")" || { fail "C24 no-systemctl: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[],"expected_tasks":["HimmelTelegramBridge"]}\n' > "$t/home/.himmel/observability.json"
fake_task_probe "$t/probe"
out="$(PATH="$FAKEBIN:$t/probe:$PATH" HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/no-such-systemctl" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'WARN C24-cadence-registry' && grepq "$out" -F 'HimmelTelegramBridge'; then
    pass "C24 -> WARN (no systemctl on PATH, crontab-only fallback unchanged)"
else
    fail "C24 no-systemctl -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: a NON-bridge task expected, systemctl reports enabled -> the systemd probe must NOT leak to other tasks (still WARN) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-sysd.XXXXXX")" || { fail "C24 no-leak: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[{"name":"qmd","cadence_seconds":14400}],"expected_tasks":["HIMMEL-Qmd-Reindex"]}\n' > "$t/home/.himmel/observability.json"
fake_task_probe "$t/probe"
fake_systemctl "$t/probe" enabled 424242 0
out="$(PATH="$FAKEBIN:$t/probe:$PATH" HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'WARN C24-cadence-registry' && grepq "$out" -F 'HIMMEL-Qmd-Reindex'; then
    pass "C24 -> WARN (a non-bridge task stays crontab-only, systemd probe did not leak)"
else
    fail "C24 no-leak -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24: systemctl present but the user bus is unreachable -> falls back to crontab (crontab HAS the row -> OK, proves it was NOT read as absent) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-sysd.XXXXXX")" || { fail "C24 bus-unreachable: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[],"expected_tasks":["HimmelTelegramBridge"]}\n' > "$t/home/.himmel/observability.json"
fake_task_probe "$t/probe" "HimmelTelegramBridge"
fake_systemctl "$t/probe" busfail
out="$(PATH="$FAKEBIN:$t/probe:$PATH" HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'OK   C24-cadence-registry' && ! grepq "$out" 'WARN C24-cadence-registry'; then
    pass "C24 -> OK (bus-unreachable fell back to crontab instead of being read as absent)"
else
    fail "C24 bus-unreachable -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24 (CR round 1 E5): same, but the OLDER systemd bus-failure wording ('Failed to connect to bus: ...') -> also falls back to crontab, not read as absent =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-sysd.XXXXXX")" || { fail "C24 bus-unreachable-old: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[],"expected_tasks":["HimmelTelegramBridge"]}\n' > "$t/home/.himmel/observability.json"
fake_task_probe "$t/probe" "HimmelTelegramBridge"
fake_systemctl "$t/probe" busfailold
out="$(PATH="$FAKEBIN:$t/probe:$PATH" HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'OK   C24-cadence-registry' && ! grepq "$out" 'WARN C24-cadence-registry'; then
    pass "C24 -> OK (older bus-unreachable wording also falls back to crontab, not read as absent)"
else
    fail "C24 bus-unreachable-old -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24 (CR round 1 finding 2): unrecognized/permission-error is-enabled output falls back to crontab like bus-unreachable (crontab HAS the row -> OK, not misread as 'disabled') =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-sysd.XXXXXX")" || { fail "C24 finding-2: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[],"expected_tasks":["HimmelTelegramBridge"]}\n' > "$t/home/.himmel/observability.json"
fake_task_probe "$t/probe" "HimmelTelegramBridge"
fake_systemctl "$t/probe" permdenied
out="$(PATH="$FAKEBIN:$t/probe:$PATH" HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'OK   C24-cadence-registry' && ! grepq "$out" 'WARN C24-cadence-registry'; then
    pass "C24 -> OK (unrecognized/permission-error output falls back to crontab instead of being misread as 'disabled')"
else
    fail "C24 finding-2 -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C30 (CR round 1 finding 2): unrecognized/permission-error is-enabled output -> INFO, must NEVER claim 'installed but not enabled' (the probe proved nothing) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c30.XXXXXX")" || { fail "C30 finding-2: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
fake_systemctl "$t/probe" permdenied
out="$(HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C30 --no-color 2>&1)"
c30_line="$(printf '%s' "$out" | grep 'INFO C30-bridge-liveness')"
if grepq "$c30_line" -F 'probe output unrecognised' && grepq "$c30_line" -F 'Failed to get unit file state for telegram-bridge.service: Permission denied' && ! grepq "$c30_line" -F 'bus unreachable' && ! grepq "$out" 'WARN C30-bridge-liveness' && ! grepq "$out" -F 'installed but not enabled'; then
    pass "C30 -> INFO (unrecognized probe output reported without claiming the bus is unreachable)"
else
    fail "C30 permission-denied cause -> $(printf '%s' "$out" | grep C30)"
fi
fake_systemctl "$t/probe" unrecognised
out="$(HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C30 --no-color 2>&1)"
c30_line="$(printf '%s' "$out" | grep 'INFO C30-bridge-liveness')"
if grepq "$c30_line" -F 'probe output unrecognised (invented future state)' && ! grepq "$c30_line" -F 'bus unreachable' && ! grepq "$out" -F 'second diagnostic line' && ! grepq "$out" 'WARN C30-bridge-liveness' && ! grepq "$out" -F 'installed but not enabled'; then
    pass "C30 -> INFO (unrecognised output reports only its first line, without inventing a bus failure)"
else
    fail "C30 unrecognised-output cause -> $(printf '%s' "$out" | grep -A1 C30)"
fi
rm -rf "$t"

echo "== C77: bridge poller started before the newest commit to scripts/telegram, scripts/lanes or scripts/lib -> WARN C77-bridge-stale =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c77.XXXXXX")" || { fail "C77: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/probe" "$t/repo/scripts/telegram" "$t/repo/scripts/lib"; write_settings "$t/claude" "$WRAPPER"
git -C "$t/repo" init -q
printf 'x\n' > "$t/repo/scripts/lib/a.sh"
git -C "$t/repo" add -A
GIT_AUTHOR_DATE='2026-10-27T10:00:00Z' GIT_COMMITTER_DATE='2026-10-27T10:00:00Z' git -C "$t/repo" -c user.name=t -c user.email=t@t commit -q -m 'fix: lib change'
fake_systemctl "$t/probe" enabled 424242 0 '@1792000000'
out="$(HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --no-color --only C77 --root "$t/repo" 2>&1)"
if grepq "$out" 'WARN C77-bridge-stale' && grepq "$out" -F 'fix: lib change'; then
    pass "C77 -> WARN (poller started before the newest commit touching the bridge's import graph)"
else
    fail "C77 stale poller -> $(printf '%s' "$out" | grep -A1 C77)"
fi
mkdir -p "$t/home/.himmel/state"
out="$(HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --no-color --only C77 --root "$t/repo" 2>&1)"
if grepq "$out" -F 'automatic after station-sync' && grepq "$out" -F 'last restart: never'; then
    pass "C77 fix line says the restart is automatic and that none has run yet"
else
    fail "C77 fix line (no stamp) -> $(printf '%s' "$out" | grep -A1 C77)"
fi
if grepq "$out" -F 'bash scripts/handover/restart-telegram-bridge.sh' && ! grepq "$out" -F 'chief-kit/restart-telegram-bridge.sh' && grepq "$out" -F 'this check never restarts it' && ! grepq "$out" -F 'systemctl --user restart'; then
    pass "C77 fix line points at scripts/handover/restart-telegram-bridge.sh, not a raw systemctl restart"
else
    fail "C77 fix line (restart helper) -> $(printf '%s' "$out" | grep -A1 C77)"
fi
printf '1792000000\n' > "$t/home/.himmel/state/bridge-restart.ts"
out="$(HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --no-color --only C77 --root "$t/repo" 2>&1)"
if grepq "$out" -F 'automatic after station-sync' && grepq "$out" -F "last restart: $(date -d @1792000000 '+%F %H:%M' 2>/dev/null || date -r 1792000000 '+%F %H:%M')"; then  # gnu-ok: BSD date -r follows on this same line
    pass "C77 fix line names when station-sync last restarted the bridge"
else
    fail "C77 fix line (stamp) -> $(printf '%s' "$out" | grep -A1 C77)"
fi
fake_systemctl "$t/probe" enabled 424242 0 '@1893000000'
out="$(HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --no-color --only C77 --root "$t/repo" 2>&1)"
if grepq "$out" 'OK   C77-bridge-stale' && ! grepq "$out" 'WARN C77-bridge-stale'; then
    pass "C77 -> OK (poller started after the newest bridge commit)"
else
    fail "C77 fresh poller -> $(printf '%s' "$out" | grep -A1 C77)"
fi
fake_systemctl "$t/probe" enabled 424242 0 'garbage'
out="$(HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --no-color --only C77 --root "$t/repo" 2>&1)"
if grepq "$out" 'INFO C77-bridge-stale' && grepq "$out" -F 'unreadable' && ! grepq "$out" 'OK   C77-bridge-stale'; then
    pass "C77 -> INFO unreadable when the start time cannot be parsed"
else
    fail "C77 unreadable start time -> $(printf '%s' "$out" | grep -A1 C77)"
fi
c77_old="$(git -C "$t/repo" rev-parse HEAD)"
printf 'y\n' >> "$t/repo/scripts/lib/a.sh"
GIT_AUTHOR_DATE='2026-10-28T10:00:00Z' GIT_COMMITTER_DATE='2026-10-28T10:00:00Z' git -C "$t/repo" -c user.name=t -c user.email=t@t commit -q -am 'fix: newer lib change'
fake_systemctl "$t/probe" enabled 424242 0 '@1893000000'
mv "$t/probe/systemctl" "$t/probe/systemctl.base"
cat > "$t/probe/systemctl" <<STUB
case "\$*" in *ActiveEnterTimestampMonotonic*) cat "$t/mono"; exit 0 ;; esac
exec "$t/probe/systemctl.base" "\$@"
STUB
chmod +x "$t/probe/systemctl"
c77_run() { HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --no-color --only C77 --root "$t/repo" 2>&1; }
echo 555 > "$t/mono"
printf '%s\n555\n' "$c77_old" > "$t/home/.himmel/state/bridge-restart.sha"
out="$(c77_run)"
if grepq "$out" 'WARN C77-bridge-stale' && grepq "$out" -F 'fix: newer lib change' && grepq "$out" -F 'bash scripts/handover/restart-telegram-bridge.sh' && ! grepq "$out" -F 'chief-kit/restart-telegram-bridge.sh'; then
    pass "C77 -> WARN (commit older than the start, but the remembered commit lacks it)"
else
    fail "C77 remembered commit lacks it -> $(printf '%s' "$out" | grep -A1 C77)"
fi
if ! grepq "$out" -F 'a restart is owed'; then
    pass "C77 fix line claims no owed restart without the marker"
else
    fail "C77 owed without marker -> $(printf '%s' "$out" | grep -A1 C77)"
fi
printf 'BEHIND:bridge_restart-waiting\n' > "$t/home/.himmel/state/station-sync.state"
out="$(c77_run)"
if grepq "$out" -F 'a restart is owed'; then
    pass "C77 fix line says a restart is owed"
else
    fail "C77 fix line (owed) -> $(printf '%s' "$out" | grep -A1 C77)"
fi
rm -f "$t/home/.himmel/state/station-sync.state"
printf '%s\n555\n' "$(git -C "$t/repo" rev-parse HEAD)" > "$t/home/.himmel/state/bridge-restart.sha"
out="$(c77_run)"
if grepq "$out" 'OK   C77-bridge-stale' && grepq "$out" -F 'started by station-sync on'; then
    pass "C77 -> OK (the remembered commit has it)"
else
    fail "C77 remembered commit has it -> $(printf '%s' "$out" | grep -A1 C77)"
fi
echo 999 > "$t/mono"
printf '%s\n555\n' "$c77_old" > "$t/home/.himmel/state/bridge-restart.sha"
out="$(c77_run)"
if grepq "$out" 'OK   C77-bridge-stale' && ! grepq "$out" -F 'started by station-sync on'; then
    pass "C77 -> time rule when the running start is not the recorded one (restarted by hand)"
else
    fail "C77 hand restart -> $(printf '%s' "$out" | grep -A1 C77)"
fi
rm -f "$t/home/.himmel/state/bridge-restart.sha"
printf 'z\n' >> "$t/repo/scripts/lib/a.sh"
GIT_COMMITTER_DATE='@1793300000 +0000' git -C "$t/repo" -c user.name=t -c user.email=t@t commit -q -am 'fix: queued lib change (#77)'
fake_systemctl "$t/probe" enabled 424242 0 '@1793300600'
echo 'echo 1793301200' > "$t/landed-gh"
out="$(LANDED_AT_GH="$t/landed-gh" c77_run)"
if grepq "$out" 'WARN C77-bridge-stale' && grepq "$out" -F 'fix: queued lib change'; then
    pass "C77 -> WARN (poller started after the commit was built and before it was merged)"
else
    fail "C77 started between build and merge -> $(printf '%s' "$out" | grep -A1 C77)"
fi
echo 'echo 1793300300' > "$t/landed-gh"
out="$(LANDED_AT_GH="$t/landed-gh" c77_run)"
if grepq "$out" 'OK   C77-bridge-stale' && ! grepq "$out" 'WARN C77-bridge-stale'; then
    pass "C77 -> OK (poller started after the merge)"
else
    fail "C77 started after the merge -> $(printf '%s' "$out" | grep -A1 C77)"
fi
fake_systemctl "$t/probe" notfound
out="$(HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --no-color --only C77 --root "$t/repo" 2>&1)"
if ! grepq "$out" 'WARN C77-bridge-stale' && ! grepq "$out" 'FAIL C77-bridge-stale'; then
    pass "C77 -> no finding when no bridge unit is installed (most adopters have none)"
else
    fail "C77 no unit -> $(printf '%s' "$out" | grep -A1 C77)"
fi
rm -rf "$t"

echo "== C24 (CR round 1 finding 3): systemd bus unreachable AND no crontab row -> INDETERMINATE, never a false expected-but-absent WARN, never silently dropped =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-sysd.XXXXXX")" || { fail "C24 finding-3: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[],"expected_tasks":["HimmelTelegramBridge"]}\n' > "$t/home/.himmel/observability.json"
fake_task_probe "$t/probe"
fake_systemctl "$t/probe" busfail
out="$(PATH="$FAKEBIN:$t/probe:$PATH" HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if ! grepq "$out" 'WARN C24-cadence-registry' && grepq "$out" 'INFO C24-cadence-registry' && grepq "$out" -F 'UNDETERMINED' && grepq "$out" -F 'HimmelTelegramBridge'; then
    pass "C24 -> INFO indeterminate (bus-unreachable + no crontab row is UNDETERMINED, never a false expected-but-absent WARN, never silently dropped)"
else
    fail "C24 finding-3 -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24 (CR round 4): HimmelTelegramBridge armed via systemd, crontab NOT ON PATH AT ALL -> present, OK (this is the finding: crontab-unavailable must not skip the whole check) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-nocron.XXXXXX")" || { fail "C24 nocron-present: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[],"expected_tasks":["HimmelTelegramBridge"]}\n' > "$t/home/.himmel/observability.json"
fake_systemctl "$t/probe" enabled 424242 0
out="$(PATH="$FAKEBIN:$t/probe:$NOGH" HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'OK   C24-cadence-registry' && grepq "$out" -F 'expected cadence task(s) present' && ! grepq "$out" 'WARN C24-cadence-registry'; then
    pass "C24 -> OK (HimmelTelegramBridge present via systemd even with no crontab reachable on PATH at all)"
else
    fail "C24 nocron-present -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24 (CR round 4): HimmelTelegramBridge NOT enabled via systemd, crontab NOT on PATH at all -> still absent, WARN (proves the fix does not blanket-excuse the bridge) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-nocron.XXXXXX")" || { fail "C24 nocron-absent: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[],"expected_tasks":["HimmelTelegramBridge"]}\n' > "$t/home/.himmel/observability.json"
fake_systemctl "$t/probe" disabled
out="$(PATH="$FAKEBIN:$t/probe:$NOGH" HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
if grepq "$out" 'WARN C24-cadence-registry' && grepq "$out" -F 'HimmelTelegramBridge'; then
    pass "C24 -> WARN (systemd reports NOT enabled -- genuinely absent even with crontab unreachable entirely)"
else
    fail "C24 nocron-absent -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24 (CR round 4): mixed registry -- bridge armed via systemd + a crontab-ONLY sibling task, crontab NOT on PATH at all -> bridge PRESENT, sibling task INDETERMINATE (never joins the WARN, never silently dropped) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-nocron.XXXXXX")" || { fail "C24 nocron-mixed: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[{"name":"qmd","cadence_seconds":14400}],"expected_tasks":["HimmelTelegramBridge","HIMMEL-Qmd-Reindex"]}\n' > "$t/home/.himmel/observability.json"
fake_systemctl "$t/probe" enabled 424242 0
out="$(PATH="$FAKEBIN:$t/probe:$NOGH" HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24 --no-color 2>&1)"
c24_indet_ctx="$(grep -A1 -F 'UNDETERMINED enablement (crontab itself is unreachable, and these tasks have no other backend): HIMMEL-Qmd-Reindex' <<< "$out")"
if ! grepq "$out" 'WARN C24-cadence-registry' && grepq "$out" 'OK   C24-cadence-registry' && grepq "$out" 'INFO C24-cadence-registry' && [ -n "$c24_indet_ctx" ] && grepq "$c24_indet_ctx" -F 'crontab -l' && ! grepq "$c24_indet_ctx" 'telegram-bridge.service'; then
    pass "C24 -> bridge present via systemd, crontab-only sibling task INDETERMINATE naming CRONTAB (not systemd) as its cause, recommending crontab -l (not systemctl)"
else
    fail "C24 nocron-mixed -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

echo "== C24 (CR round 5): HimmelTelegramBridge indeterminate for BOTH reasons -- systemd bus unreachable AND crontab itself unreachable -- must say so honestly, not pick one =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c24-nocron.XXXXXX")" || { fail "C24 both-causes: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/home/.himmel" "$t/probe"; write_settings "$t/claude" "$WRAPPER"
printf '{"flows":[],"expected_tasks":["HimmelTelegramBridge"]}\n' > "$t/home/.himmel/observability.json"
fake_systemctl "$t/probe" busfail
out="$(PATH="$FAKEBIN:$t/probe:$NOGH" HIMMEL_DOCTOR_SYSTEMCTL="$t/probe/systemctl" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C24,C25 --no-color 2>&1)"
if ! grepq "$out" 'WARN C24-cadence-registry' && grepq "$out" 'INFO C24-cadence-registry' && grepq "$out" -F 'HimmelTelegramBridge has UNDETERMINED enablement — neither backend could answer' && grepq "$out" -F 'systemctl --user is-enabled telegram-bridge.service, and crontab -l'; then
    pass "C24 -> HimmelTelegramBridge INDETERMINATE names BOTH backends (systemd unknown + crontab unreachable), recommends both remedies"
else
    fail "C24 both-causes -> $(printf '%s' "$out" | grep C24)"
fi
rm -rf "$t"

C25DIR="$FAKEROOT/c25"; mkdir -p "$C25DIR"
cat > "$C25DIR/fixture-orphans" <<'EOF'
100|99|bash /home/x/.claude/projects/sess-1/watch-branches.sh
99|98|bash --live-session
4242|9999|bash /home/x/.claude-glm/projects/sess-2/poll.sh
5150|4242|sleep 5
6200|6100|bash run.sh | tee /home/x/.claude/projects/sess-3/watch.log
EOF
printf '#!/bin/sh\ncat "%s"\n' "$C25DIR/fixture-orphans" > "$C25DIR/shim-orphans"
chmod +x "$C25DIR/shim-orphans"

echo "== C25: scratchpad watcher with a dead parent -> WARN naming the dead parent =="
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" DOCTOR_ORPHAN_SCAN_SKIP=0 DOCTOR_ORPHAN_SCAN_SHIM="$C25DIR/shim-orphans" \
    DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C25 --no-color 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" 'WARN C25-orphans' \
    && grepq "$out" 'pid 4242 (parent pid 9999 is dead)' \
    && grepq "$out" 'pid 6200 (parent pid 6100 is dead)' \
    && grepq "$out" 'sess-2/poll.sh'; then
    pass "C25 -> WARN names each dead parent (9999, 6100), never-fatal"
else
    fail "C25 orphan -> rc=$rc; $(printf '%s' "$out" | grep C25)"
fi
if grepq "$out" 'watch-branches.sh'; then
    fail "C25 flagged pid 100 whose parent (99) is alive"
else
    pass "C25 -> live-parent watcher (pid 100) not flagged"
fi
rm -rf "$t"

echo "== C25: a | inside the command line survives the field split =="
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" DOCTOR_ORPHAN_SCAN_SKIP=0 DOCTOR_ORPHAN_SCAN_SHIM="$C25DIR/shim-orphans" \
    DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C25 --no-color 2>&1)"
if grepq "$out" 'pid 6200' && grepq "$out" 'watch.log'; then
    pass "C25 -> text after an embedded | in a command line is still scanned"
else
    fail "C25 -> command line truncated at an embedded |: $(printf '%s' "$out" | grep C25)"
fi
rm -rf "$t"

echo "== C25: no scratchpad watchers -> OK =="
cat > "$C25DIR/fixture-clean" <<'EOF'
100|99|bash /usr/bin/top
200|199|node /opt/app/server.js
300|299|bash /c/Users/x/projects/himmel/scripts/lib/watch-loop.sh
EOF
printf '#!/bin/sh\ncat "%s"\n' "$C25DIR/fixture-clean" > "$C25DIR/shim-clean"
chmod +x "$C25DIR/shim-clean"
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" DOCTOR_ORPHAN_SCAN_SKIP=0 DOCTOR_ORPHAN_SCAN_SHIM="$C25DIR/shim-clean" \
    DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C25 --no-color 2>&1)"; rc=$?
if grepq "$out" 'OK   C25-orphans' && ! grepq "$out" 'WARN C25-orphans' && [ "$rc" -eq 0 ]; then
    pass "C25 -> OK (no scratchpad references at all)"
else
    fail "C25 clean -> rc=$rc; $(printf '%s' "$out" | grep C25)"
fi
rm -rf "$t"

echo "== C25: scan failure -> loud WARN, never a false clean =="
printf '#!/bin/sh\nexit 3\n' > "$C25DIR/shim-fail"; chmod +x "$C25DIR/shim-fail"
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" DOCTOR_ORPHAN_SCAN_SKIP=0 DOCTOR_ORPHAN_SCAN_SHIM="$C25DIR/shim-fail" \
    DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C25 --no-color 2>&1)"
if grepq "$out" 'WARN C25-orphans' && grepq "$out" 'cannot evaluate'; then
    pass "C25 -> scan failure emits a loud cannot-evaluate WARN"
else
    fail "C25 scan-failure -> $(printf '%s' "$out" | grep C25)"
fi
rm -rf "$t"

echo "== C25: skip seam -> OK skipped =="
t="$(mktemp -d)"; mkdir -p "$t/claude"; write_settings "$t/claude" "$WRAPPER"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" DOCTOR_ORPHAN_SCAN_SKIP=1 \
    DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C25 --no-color 2>&1)"
if grepq "$out" 'OK   C25-orphans' && grepq "$out" 'skipped by test seam'; then
    pass "C25 -> skip seam reports OK skipped"
else
    fail "C25 skip -> $(printf '%s' "$out" | grep C25)"
fi
rm -rf "$t"

echo "== C25 STATIC: check_c25 body must not terminate processes itself =="
_c25_body="$(awk '/^check_c25\(\)/{found=1} found{print} found && /^\}$/{exit}' "$DOC")"
_static25=0
for _verb in "Stop-Process" "kill -"; do
    if grepq "$_c25_body" -F "$_verb"; then
        fail "C25 STATIC: found forbidden verb '$_verb' in check_c25 body"
        _static25=1
    fi
done
if [ "$_static25" -eq 0 ]; then
    pass "C25 STATIC: no self-terminate verbs in check_c25 body"
fi

c29_mkproc() {
    local root="$1" pid="$2" name="$3" comm="$4"; shift 4
    mkdir -p "$root/$pid"
    printf '%s\n' "$comm" > "$root/$pid/comm"
    printf 'claude\0--model\0claude-fable-5-1\0-n\0%s\0load doc.md and continue\0' "$name" > "$root/$pid/cmdline"
    : > "$root/$pid/environ"
    local v
    for v in "$@"; do printf '%s\0' "$v" >> "$root/$pid/environ"; done
}

echo "== C29: child-session marker with no persistence flag -> WARN, names the pid =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c29.XXXXXX")" || { fail "C29 positive: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
c29_mkproc "$t/proc" 5001 "ACME-2545-worker" claude 'CLAUDE_CODE_CHILD_SESSION=1'
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/proc" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color 2>&1)"
if grepq "$out" 'WARN C29-child-session' && grepq "$out" 'pid 5001' && grepq "$out" 'ACME-2545-worker'; then
    pass "C29 -> WARN names pid 5001 and the session"
else
    fail "C29 positive -> $(printf '%s' "$out" | grep C29)"
fi
rm -rf "$t"

echo "== C29 CONTROL: same marker WITH persistence forced -> no WARN =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c29.XXXXXX")" || { fail "C29 control-persistence: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
c29_mkproc "$t/proc" 5002 "ACME-2545-worker" claude 'CLAUDE_CODE_CHILD_SESSION=1' 'CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1'
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/proc" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color 2>&1)"
if grepq "$out" 'OK   C29-child-session' && ! grepq "$out" 'WARN C29-child-session'; then
    pass "C29 -> OK (persistence already forced, no nag)"
else
    fail "C29 control-persistence -> $(printf '%s' "$out" | grep C29)"
fi
rm -rf "$t"

echo "== C29 CONTROL: claude process with NEITHER var -> no WARN =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c29.XXXXXX")" || { fail "C29 control-neither: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
c29_mkproc "$t/proc" 5003 "ACME-2545-worker" claude
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/proc" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color 2>&1)"
if grepq "$out" 'OK   C29-child-session' && ! grepq "$out" 'WARN C29-child-session'; then
    pass "C29 -> OK (a plain human-launched session, neither var set)"
else
    fail "C29 control-neither -> $(printf '%s' "$out" | grep C29)"
fi
rm -rf "$t"

echo "== C29 CONTROL: absent proc root and no ps -E -> clean skip, never a false WARN =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c29.XXXXXX")" || { fail "C29 control-absent: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/no-such-proc" HIMMEL_DOCTOR_PS="$t/no-such-ps" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color 2>&1)"
if grepq "$out" 'OK   C29-child-session' && ! grepq "$out" 'WARN C29-child-session'; then
    pass "C29 -> OK (no procfs on this platform, clean skip)"
else
    fail "C29 control-absent -> $(printf '%s' "$out" | grep C29)"
fi
rm -rf "$t"

echo "== C29 CONTROL: konsole LAUNCHER (not claude) whose cmdline quotes claude -n HIMMEL-... -> no WARN =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c29.XXXXXX")" || { fail "C29 control-launcher: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
c29_mkproc "$t/proc" 5004 "ACME-2545-worker" konsole 'CLAUDE_CODE_CHILD_SESSION=1'
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/proc" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color 2>&1)"
if grepq "$out" 'OK   C29-child-session' && ! grepq "$out" 'WARN C29-child-session'; then
    pass "C29 -> OK (konsole launcher, not claude, never flagged)"
else
    fail "C29 control-launcher -> $(printf '%s' "$out" | grep C29)"
fi
rm -rf "$t"

echo "== C29: EMPTY persistence value is absent, not present -> still WARN (r3-codex-4) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c29.XXXXXX")" || { fail "C29 empty-persistence: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
c29_mkproc "$t/proc" 5005 "ACME-2545-worker" claude 'CLAUDE_CODE_CHILD_SESSION=1' 'CLAUDE_CODE_FORCE_SESSION_PERSISTENCE='
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/proc" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color 2>&1)"
if grepq "$out" 'WARN C29-child-session' && grepq "$out" 'pid 5005'; then
    pass "C29 -> WARN fires on an empty persistence value"
else
    fail "C29 empty-persistence -> $(printf '%s' "$out" | grep C29)"
fi
rm -rf "$t"

echo "== C29 (r11-codex-3): a DECOY -n name inside prompt text, positioned BEFORE the genuine -n option -> WARN names the REAL session, never the decoy =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c29.XXXXXX")" || { fail "C29 decoy-name: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
mkdir -p "$t/proc/5006"
printf '%s\n' claude > "$t/proc/5006/comm"
printf 'claude\0--model\0claude-fable-5-1\0load context for -n HIMMEL-decoy and continue\0-n\0HIMMEL-real\0' > "$t/proc/5006/cmdline"
printf 'CLAUDE_CODE_CHILD_SESSION=1\0' > "$t/proc/5006/environ"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/proc" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color 2>&1)"
if grepq "$out" 'WARN C29-child-session' && grepq "$out" 'pid 5006' && grepq "$out" 'HIMMEL-real' && ! grepq "$out" 'HIMMEL-decoy'; then
    pass "C29 -> WARN names the genuine session (HIMMEL-real), never the decoy prompt text"
else
    fail "C29 decoy-name -> $(printf '%s' "$out" | grep C29)"
fi
rm -rf "$t"

echo "== C29: UNNAMED session and an adopter's ticket key are both flagged (no HIMMEL- gate) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c29.XXXXXX")" || { fail "C29 any-key: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
c29_mkproc "$t/proc" 5007 "ACME-7-worker" claude 'CLAUDE_CODE_CHILD_SESSION=1'
mkdir -p "$t/proc/5008"
printf '%s\n' claude > "$t/proc/5008/comm"
printf 'claude\0' > "$t/proc/5008/cmdline"
printf 'CLAUDE_CODE_CHILD_SESSION=1\0' > "$t/proc/5008/environ"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/proc" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color 2>&1)"
if grepq "$out" 'WARN C29-child-session: 2 running' && grepq "$out" 'pid 5007 (ACME-7-worker)' && grepq "$out" 'pid 5008 (unnamed)'; then
    pass "C29 -> WARN names the ACME- session and the unnamed one"
else
    fail "C29 any-key -> $(printf '%s' "$out" | grep -A3 C29)"
fi
rm -rf "$t"

echo "== C29 CONTROL: a genuine child (a claude ANCESTOR via stat ppid) -> no WARN =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c29.XXXXXX")" || { fail "C29 control-child: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
c29_mkproc "$t/proc" 6001 "parent" claude
printf '6001 (claude) S 1 6001\n' > "$t/proc/6001/stat"
mkdir -p "$t/proc/6002"
printf '%s\n' 'b) S 9 (x' > "$t/proc/6002/comm"
printf '6002 (b) S 9 (x) S 6001 6002\n' > "$t/proc/6002/stat"
c29_mkproc "$t/proc" 6003 "child" claude 'CLAUDE_CODE_CHILD_SESSION=1'
printf '6003 (claude) S 6002 6003\n' > "$t/proc/6003/stat"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/proc" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color 2>&1)"
if grepq "$out" 'OK   C29-child-session' && ! grepq "$out" 'WARN C29-child-session'; then
    pass "C29 -> OK (a claude under a claude is a real child session)"
else
    fail "C29 control-child -> $(printf '%s' "$out" | grep -A3 C29)"
fi
rm -rf "$t"

echo "== C29: an orphaned headless claude (-p / --print) or a daemon service with the marker -> no WARN =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c29.XXXXXX")" || { fail "C29 headless: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
c29_mkproc "$t/proc" 5101 "p-mode" claude 'CLAUDE_CODE_CHILD_SESSION=1'
printf 'claude\0-p\0hello\0' > "$t/proc/5101/cmdline"
c29_mkproc "$t/proc" 5102 "print-mode" claude 'CLAUDE_CODE_CHILD_SESSION=1'
printf 'claude\0--print\0hello\0' > "$t/proc/5102/cmdline"
c29_mkproc "$t/proc" 5103 "daemon" claude 'CLAUDE_CODE_CHILD_SESSION=1'
printf 'claude\0daemon\0run\0' > "$t/proc/5103/cmdline"
c29_mkproc "$t/proc" 5104 "npm-daemon" claude 'CLAUDE_CODE_CHILD_SESSION=1'
printf 'node\0/x/cli.js\0daemon\0run\0' > "$t/proc/5104/cmdline"
c29_mkproc "$t/proc" 5105 "interactive" claude 'CLAUDE_CODE_CHILD_SESSION=1'
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/proc" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color 2>&1)"
if grepq "$out" 'WARN C29-child-session: 1 running' && grepq "$out" 'pid 5105 (interactive)' \
    && ! grepq "$out" 'pid 5101' && ! grepq "$out" 'pid 5102' && ! grepq "$out" 'pid 5103' && ! grepq "$out" 'pid 5104'; then
    pass "C29 -> headless and daemon roots skipped, the interactive one still flagged"
else
    fail "C29 headless -> $(printf '%s' "$out" | grep -A6 C29)"
fi
rm -rf "$t"

echo "== C29 (macOS route): no procfs -> ps -axo tree + ps -E environ; only the marked ROOT claude is flagged =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c29.XXXXXX")" || { fail "C29 ps-route: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
fix="$t/fix"; mkdir -p "$fix"
cat > "$fix/table" <<'TABLE'
    1     0 /sbin/launchd
  100     1 /Applications/iTerm.app/Contents/MacOS/iTerm2
  150   100 -zsh
  200   150 claude
  250   200 /bin/zsh
  300   250 claude
  400     1 claude
  500     1 /Users/x/.local/bin/claude
  600     1 /Applications/Obsidian.app/Contents/MacOS/Obsidian Helper (GPU)
  700     1 claude
  800     1 claude
TABLE
printf 'claude' > "$fix/200.args"; printf 'TERM=xterm CLAUDE_PID=89183 CLAUDE_CODE_CHILD_SESSION=1' > "$fix/200.env"
printf 'claude --model m hi' > "$fix/300.args"; printf 'CLAUDE_CODE_CHILD_SESSION=1' > "$fix/300.env"
printf 'claude say CLAUDE_CODE_CHILD_SESSION=1 here' > "$fix/400.args"; printf 'HOME=/x' > "$fix/400.env"
printf 'claude' > "$fix/500.args"; printf 'CLAUDE_CODE_CHILD_SESSION=1' > "$fix/500.env"
printf 'claude -p hello' > "$fix/700.args"; printf 'CLAUDE_CODE_CHILD_SESSION=1' > "$fix/700.env"
printf 'claude daemon run' > "$fix/800.args"; printf 'CLAUDE_CODE_CHILD_SESSION=1' > "$fix/800.env"
cat > "$t/ps" <<PS
#!/usr/bin/env bash
fix="$fix"
a="\$*"; p="\${a##* }"
case "\$*" in
    "-ww -axo pid=,ppid=,comm=") cat "\$fix/table" ;;
    "-E -ww -o command= -p "*) [ -f "\$fix/\$p.args" ] || exit 0
        printf '%s %s\n' "\$(cat "\$fix/\$p.args")" "\$(cat "\$fix/\$p.env")" ;;
    "-ww -o command= -p "*) [ -f "\$fix/\$p.args" ] || exit 1; cat "\$fix/\$p.args"; echo ;;
    "-o tty= -p "*) printf 'ttys%03d \n' "\$p" ;;
    *) exit 1 ;;
esac
PS
chmod +x "$t/ps"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/no-such-proc" HIMMEL_DOCTOR_PS="$t/ps" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color 2>&1)"
if grepq "$out" 'WARN C29-child-session: 2 running' && grepq "$out" 'pid 200 (tty ttys200)' && grepq "$out" 'pid 500 (tty ttys500)' \
    && ! grepq "$out" 'pid 300' && ! grepq "$out" 'pid 400' && ! grepq "$out" 'pid 700' && ! grepq "$out" 'pid 800'; then
    pass "C29 -> WARN on macOS names only the marked interactive root claudes, by tty"
else
    fail "C29 ps-route -> $(printf '%s' "$out" | grep -A6 C29)"
fi
rm -rf "$t"

echo "== C29 (macOS route): a Mac app still carrying a DEAD claude's marker is named; a live one and a shell are not (SCRUM-2) =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c29.XXXXXX")" || { fail "C29 ps-carrier: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
fix="$t/fix"; mkdir -p "$fix"
cat > "$fix/table" <<'TABLE'
    1     0 /sbin/launchd
  100     1 /Applications/Raycast.app/Contents/MacOS/Raycast
  110   100 /Applications/Raycast.app/Contents/Frameworks/Raycast Helper (GPU)
  120     1 /Applications/iTerm.app/Contents/MacOS/iTerm2
  130   120 -zsh
  140     1 /Applications/Obsidian.app/Contents/MacOS/Obsidian
  300   130 claude
TABLE
printf '/Applications/Raycast.app/Contents/MacOS/Raycast' > "$fix/100.args"; printf 'CLAUDE_PID=89183 CLAUDE_CODE_CHILD_SESSION=1' > "$fix/100.env"
printf 'helper' > "$fix/110.args"; printf 'CLAUDE_PID=89183 CLAUDE_CODE_CHILD_SESSION=1' > "$fix/110.env"
printf 'iTerm2' > "$fix/120.args"; printf 'CLAUDE_PID=300 CLAUDE_CODE_CHILD_SESSION=1' > "$fix/120.env"
printf -- '-zsh' > "$fix/130.args"; printf 'CLAUDE_PID=89183 CLAUDE_CODE_CHILD_SESSION=1' > "$fix/130.env"
printf 'Obsidian' > "$fix/140.args"; printf 'CLAUDE_PID=89183 CLAUDE_CODE_CHILD_SESSION=1 CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1' > "$fix/140.env"
printf 'claude' > "$fix/300.args"; printf 'HOME=/x' > "$fix/300.env"
cat > "$t/ps" <<PS
#!/usr/bin/env bash
fix="$fix"
a="\$*"; p="\${a##* }"
case "\$*" in
    "-ww -axo pid=,ppid=,comm=") cat "\$fix/table" ;;
    "-E -ww -o command= -p "*) [ -f "\$fix/\$p.args" ] || exit 0
        printf '%s %s\n' "\$(cat "\$fix/\$p.args")" "\$(cat "\$fix/\$p.env")" ;;
    "-ww -o command= -p "*) [ -f "\$fix/\$p.args" ] || exit 1; cat "\$fix/\$p.args"; echo ;;
    "-o tty= -p "*) printf 'ttys%03d \n' "\$p" ;;
    *) exit 1 ;;
esac
PS
chmod +x "$t/ps"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/no-such-proc" HIMMEL_DOCTOR_PS="$t/ps" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color 2>&1)"
if grepq "$out" 'WARN C29-child-session: 1 Mac app' && grepq "$out" 'pid 100 (Raycast)' \
    && grepq "$out" 'saves no transcript: Raycast ' && ! grepq "$out" 'pid 110' && ! grepq "$out" 'iTerm' && ! grepq "$out" 'pid 130' && ! grepq "$out" 'Obsidian' && ! grepq "$out" 'running claude session'; then
    pass "C29 -> WARN names the Mac app carrying a dead claude's marker, once per app"
else
    fail "C29 ps-carrier -> $(printf '%s' "$out" | grep -A6 C29)"
fi
rm -rf "$t"

echo "== C84: a station with neither USER_SLUG nor HIMMEL_RELEASE_STATE_DIR gets one note =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c84root.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }; write_settings "$t/claude" "$WRAPPER"; mkdir -p "$t/repo" "$t/home"
out="$(USER_SLUG='' HIMMEL_RELEASE_STATE_DIR='' HANDOVER_DIR="$t/handover" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --no-color --only C84 --root "$t/repo" 2>&1)"
if [ "$(grep -c 'INFO C84-release-queue: neither USER_SLUG nor HIMMEL_RELEASE_STATE_DIR' <<< "$out")" = 1 ]; then pass "C84 -> one note line naming USER_SLUG when neither variable is set"; else fail "C84 neither -> $(printf '%s' "$out" | grep C84)"; fi
out="$(USER_SLUG=someone HIMMEL_RELEASE_STATE_DIR='' HANDOVER_DIR="$t/handover" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --no-color --only C84 --root "$t/repo" 2>&1)"
if ! grepq "$out" 'neither USER_SLUG nor HIMMEL_RELEASE_STATE_DIR'; then pass "C84 -> no note when USER_SLUG is set"; else fail "C84 USER_SLUG set -> $(printf '%s' "$out" | grep C84)"; fi
rm -rf "$t"

echo "== C84: the new-only unplaced WARN (S4): new tickets warn; legacy, pending and serious-later alone stay quiet =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-unp.XXXXXX")" || { fail "C84 unplaced: mktemp -d failed"; exit 1; }
mkdir -p "$t/home" "$t/claude" "$t/h/release/R1" "$t/mirror/ACME" "$t/git/scripts/jira/src/release"
printf '{"name":"R1"}\n' > "$t/h/release/R1/release.json"
printf '# chief\n## Live state\nrelease: R1\n' > "$t/h/X-chief.md"
printf 'v1.1.3\tfalse\t\tfalse\n' > "$t/mirror/ACME.versions.tsv"
unp_ticket() {
    printf -- '---\nkey: "ACME-%s"\ntype: "Task"\nstatus: "x"\nstatusCategory: "To Do"\npriority: "%s"\nlabels: []\nfixVersions: %s\nparent: null\ncreated: "%sT10:00:00.000+0100"\nsector: "S"\n---\n\n# ACME-%s: t\n' "$1" "$2" "$3" "$4" "$1" > "$t/mirror/ACME/ACME-$1.md"
}
cat > "$t/probe" <<'EOF'
#!/usr/bin/env bash
printf '{"status":"OK","current":"v1.1.3","versions":["v1.1.3","v1.1.4"],"requests":{"open":[],"claimed":[],"oldest_open":null,"pending_keys":%s}}\n' "${UNP_PENDING:-[]}"
EOF
git -C "$t/git" init -q . && git -C "$t/git" config user.email t@t && git -C "$t/git" config user.name t
: > "$t/git/scripts/jira/src/release/door.ts"; git -C "$t/git" add -A
GIT_AUTHOR_DATE="2026-11-23T12:00:00" GIT_COMMITTER_DATE="2026-11-23T12:00:00" git -C "$t/git" commit -q -m door
unp_run() { HIMMEL_DOOR_REPO="$t/git" NEXT_DISPATCH_MIRROR="$t/mirror/ACME" JIRA_PROJECT_KEY=ACME HIMMEL_DOCTOR_RM_STATE_PROBE="$t/probe" HIMMEL_RELEASE_STATE_DIR="$t/h/release" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C84 --no-color 2>&1; }
rm -f "$t/mirror/ACME/"*.md
unp_ticket 1 Medium '[]' 2026-11-24
out="$(unp_run)"
if grepq "$out" 'WARN C84-release-queue: 1 open ticket(s) filed since the door shipped'; then pass "C84 one new unplaced ticket -> WARN"; else fail "C84 new unplaced -> $(printf '%s' "$out" | grep C84)"; fi
rm -f "$t/mirror/ACME/"*.md
unp_ticket 2 Medium '[]' 2026-11-01
out="$(unp_run)"
if ! grepq "$out" 'filed since the door shipped'; then pass "C84 a legacy unplaced ticket alone -> no unplaced WARN"; else fail "C84 legacy only -> $(printf '%s' "$out" | grep C84)"; fi
rm -f "$t/mirror/ACME/"*.md
unp_ticket 3 Medium '[]' 2026-11-24
out="$(UNP_PENDING='["ACME-3"]' unp_run)"
if ! grepq "$out" 'filed since the door shipped'; then pass "C84 a pending unplaced ticket alone -> no unplaced WARN"; else fail "C84 pending only -> $(printf '%s' "$out" | grep C84)"; fi
rm -f "$t/mirror/ACME/"*.md
unp_ticket 4 High '["v1.1.4"]' 2026-11-24
out="$(unp_run)"
if ! grepq "$out" 'filed since the door shipped'; then pass "C84 a serious-later ticket alone -> no unplaced WARN"; else fail "C84 serious-later only -> $(printf '%s' "$out" | grep C84)"; fi
if [ "$(sed -n '/^_c84_unplaced()/,/^}/p' "$DOC" | grep -c 'git ')" = 0 ]; then pass "C84 the doctor runs no git read of its own for the date"; else fail "C84 the doctor reads git itself"; fi
rm -rf "$t"

echo "== C95: the repo-gone probes run inside the holds read budget =="
# shellcheck disable=SC1091
{ . "$REPO_ROOT/scripts/lib/timeout-bin.sh"; } 2>/dev/null || _TIMEOUT_BIN=""
if [ -n "${_TIMEOUT_BIN:-}" ]; then
    t="$(mktemp -d "${TMPDIR:-/tmp}/c95-probe.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }
    mkdir -p "$t/root/scripts/handover/chief-kit" "$t/claude" "$t/r1" "$t/r2"
    ln -s "$REPO_ROOT/scripts/lib" "$t/root/scripts/lib"
    cat > "$t/root/scripts/handover/chief-kit/holds.py" <<'EOF'
import os, sys, time
if sys.argv[1] == 'repo-gone':
    repo = sys.argv[sys.argv.index('--repo') + 1]
    open(os.environ['C95_STUB_LOG'], 'a').write(repo + '\n')
    time.sleep(12)
    sys.exit(1 if os.path.lexists(repo) else 0)
sys.exit(0)
EOF
    for r in "$t/r1" "$t/r2" "$t/r3"; do e="${r//%/%25}"; mkdir -p "$t/home/.himmel/state/holds/${e//\//%2F}"; done
    : > "$t/probes.log"
    SECONDS=0
    out="$(env CLAUDE_DIR="$t/claude" HOME="$t/home" HIMMEL_DOCTOR_HOLDS_T=4 C95_STUB_LOG="$t/probes.log" "$_TIMEOUT_BIN" -k 2 40 bash "$DOC" --root "$t/root" --only C95 --no-color 2>&1 < /dev/null)"
    if grep -Fxq -- "$t/r1" "$t/probes.log" && ! grep -Fxq -- "$t/r3" "$t/probes.log"; then pass "C95 no repo-gone probe starts once the budget is spent"; else fail "C95 a probe started after the budget ($(tr '\n' ' ' < "$t/probes.log"))"; fi
    if grepq "$out" -E "WARN C95-barrier-off.*NOT ATTEMPTED for $t/r3"; then pass "C95 the register no probe had time for is reported NOT ATTEMPTED, not skipped as gone"; else fail "C95 unprobed register -> $(printf '%s' "$out" | head -4)"; fi
    if [ "$SECONDS" -lt 8 ]; then pass "C95 a probe sleeping past the budget is cut by what is left of it (${SECONDS}s)"; else fail "C95 probes ran past the budget (${SECONDS}s)"; fi
    rm -rf "$t"
else
    echo "  SKIP: C95 probe budget — no timeout binary"
fi

echo "== C101: a guard refusal class with no owning open ticket -> WARN =="
t="$(mktemp -d "${TMPDIR:-/tmp}/c101.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }
mkdir -p "$t/claude" "$t/mirror" "$t/home/.himmel/state"
c101_row() {
    jq -cn --arg rule "$1" --arg instance "$2" --arg title "${3:-}" \
        '{v:1, ts:(now - ($ENV.C101_AGE // "0" | tonumber) * 86400 | todate), host:"h", source:"guard-t3-thread-tools", kind:"refusal", guard:"guard-t3-thread-tools", rule:$rule, instance:$instance, title:$title}' >> "$t/rows.jsonl"
}
c101_ticket() {
    printf -- '---\nkey: "ACME-%s"\nstatusCategory: "%s"\n---\n\n%s\n' "$1" "$2" "$3" > "$t/mirror/ACME-$1.md"
}
c101_run() {
    env CLAUDE_DIR="$t/claude" HOME="$t/home" HIMMEL_JIRA_MIRROR="$t/mirror" HIMMEL_GUARD_REFUSALS_LOG="${1-$t/rows.jsonl}" bash "$DOC" --only C101 --no-color 2>&1
}
out="$(c101_run)"
if grepq "$out" 'OK   C101-guard-refusals'; then pass "C101 a missing row file passes"; else fail "C101 missing file -> $out"; fi
: > "$t/rows.jsonl"
out="$(c101_run)"
if grepq "$out" 'OK   C101-guard-refusals'; then pass "C101 an empty row file passes"; else fail "C101 empty file -> $out"; fi
c101_row off-narrow antigravity "Orchestrator (Neon) sk-SETTINGSVALUE"
c101_row off-narrow antigravity "Orchestrator (Carbon)"
c101_ticket 1 "To Do" 'guard-t3-thread-tools refuses something else (rule off-narrow-extra)'
c101_ticket 2 "Done" 'guard-t3-thread-tools rule off-narrow, fixed'
c101_ticket 4 "To Do" 'guard-t3-thread-tools rules off-narrow.extra and off-narrow:v2 and x.off-narrow'
out="$(c101_run)"
if grepq "$out" -F 'WARN C101-guard-refusals: guard refusal class with no owning open ticket: guard=guard-t3-thread-tools rule=off-narrow instance=antigravity count=2'; then pass "C101 an unowned class WARNs with guard, rule, instance and count (a Done ticket and a longer rule name do not own it)"; else fail "C101 unowned -> $out"; fi
if ! grepq "$out" -E 'Orchestrator|SETTINGSVALUE'; then pass "C101 no thread title or row text is printed"; else fail "C101 leaked row text -> $out"; fi
c101_ticket 3 "In Progress" 'The guard guard-t3-thread-tools refuses with rule off-narrow.'
out="$(c101_run)"
if grepq "$out" 'OK   C101-guard-refusals' && ! grepq "$out" 'WARN C101'; then pass "C101 a class an open ticket names does not WARN"; else fail "C101 owned -> $out"; fi
chmod 000 "$t/mirror/ACME-1.md"
if [ -r "$t/mirror/ACME-1.md" ]; then
    echo "  SKIP: C101 unreadable mirror file — this user can read a mode-000 file"
else
    out="$(c101_run)"
    if grepq "$out" 'INFO C101-guard-refusals: the Jira mirror' && ! grepq "$out" 'OK   C101'; then pass "C101 a mirror that cannot be fully read -> INFO, not judged"; else fail "C101 partial mirror -> $out"; fi
fi
chmod 644 "$t/mirror/ACME-1.md"
out="$(HIMMEL_LEDGERS_JSON="$t/no-ledgers.json" c101_run "")"
if grepq "$out" 'INFO C101-guard-refusals: ledger registry unreadable' && ! grepq "$out" 'OK   C101'; then pass "C101 an unreadable ledger registry -> INFO, not OK"; else fail "C101 no registry -> $out"; fi
c101_row bypass-instance,off-narrow codex
out="$(c101_run)"
if grepq "$out" -F 'rule=bypass-instance,off-narrow instance=codex count=1' && ! grepq "$out" -F 'instance=antigravity'; then pass "C101 a joined rule list needs every rule named; the owned class stays quiet"; else fail "C101 joined rules -> $out"; fi
rm -f "$t/rows.jsonl"; c101_row non-string-instance '{"apiKey": "hunter2 value"}'
out="$(c101_run)"
if grepq "$out" -F 'rule=non-string-instance instance=non-token count=1' && ! grepq "$out" hunter2; then pass "C101 a field that is not a plain token prints as non-token"; else fail "C101 non-token -> $out"; fi
C101_AGE=8 c101_row old-rule ''
out="$(c101_run)"
if grepq "$out" -F 'rule=non-string-instance instance=non-token count=1 in the last 7 days (1 older kind(s), last seen more than 7 days ago, not judged)' && ! grepq "$out" old-rule; then pass "C101 a kind last seen 8 days ago is left out and counted in the same line"; else fail "C101 old kind -> $out"; fi
C101_AGE=6 c101_row old-rule ''
out="$(c101_run)"
if grepq "$out" -F 'rule=old-rule instance=- count=1 in the last 7 days' && ! grepq "$out" 'older kind'; then pass "C101 the same kind seen again 6 days ago is judged"; else fail "C101 recent again -> $out"; fi
rm -f "$t/rows.jsonl"; C101_AGE=8 c101_row old-rule ''
out="$(c101_run)"
if grepq "$out" -F 'OK   C101-guard-refusals: no guard refusal in the last 7 days (1 older kind(s)'; then pass "C101 only old rows -> OK, and the line says so"; else fail "C101 only old -> $out"; fi
for c101_ts in '' - 1798848000 "$(date -u +%Y-%m-%d)T00:00:00-05:00"; do
    jq -cn --arg ts "$c101_ts" '{ts:$ts, kind:"refusal", guard:"guard-t3-thread-tools", rule:"no-date"}' > "$t/rows.jsonl"
    out="$(c101_run)"
    if grepq "$out" -F 'WARN C101-guard-refusals: guard refusal class with no owning open ticket: guard=guard-t3-thread-tools rule=no-date'; then pass "C101 a row whose time cannot be read ('$c101_ts') is judged"; else fail "C101 time '$c101_ts' -> $out"; fi
done
rm -f "$t/rows.jsonl"; c101_row non-string-instance '{"apiKey": "hunter2 value"}'
cp "$t/rows.jsonl" "$t/home/.himmel/state/guard-refusals.jsonl"
out="$(c101_run "")"
if grepq "$out" -F 'instance=non-token count=1'; then pass "C101 with no override the path comes from the ledger registry"; else fail "C101 default path -> $out"; fi
rm -f "$t/rows.jsonl"; c101_row 'maintainer-inherit (env)' ''
c101_ticket 5 "To Do" 'guard-t3-thread-tools rule off-narrow only'
out="$(c101_run)"
if grepq "$out" -F 'rule=maintainer-inherit instance=- count=1'; then pass "C101 (env) with no ticket for its rule -> WARN under the rule name (another rule's ticket does not own it)"; else fail "C101 (env) unowned -> $out"; fi
c101_ticket 6 "To Do" 'guard-t3-thread-tools refuses under rule maintainer-inherit.'
c101_row 'maintainer-inherit (session-db)' ''
out="$(c101_run)"
if grepq "$out" 'OK   C101-guard-refusals' && ! grepq "$out" 'WARN C101'; then pass "C101 an open ticket naming the rule owns (env) and (session-db) rows"; else fail "C101 (env) owned -> $out"; fi
c101_row 'maintainer-inherit (other)' ''
out="$(c101_run)"
if grepq "$out" -F 'rule=non-token instance=- count=1'; then pass "C101 another ending is not cut and stays unowned"; else fail "C101 other ending -> $out"; fi
mv "$t/mirror" "$t/mirror.gone"
out="$(c101_run)"
if grepq "$out" 'INFO C101-guard-refusals' && ! grepq "$out" 'WARN C101'; then pass "C101 no ticket mirror -> INFO, ownership not judged"; else fail "C101 no mirror -> $out"; fi
mkdir "$t/rows.dir"
out="$(c101_run "$t/rows.dir")"
if grepq "$out" 'INFO C101-guard-refusals'; then pass "C101 a path that is no readable file is not judged"; else fail "C101 unreadable -> $out"; fi
rm -rf "$t"

echo "== C105: the doctor counts memory notes that point at dead paths or closed work =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c105.XXXXXX")" || { fail "C105: mktemp -d failed"; exit 1; }
mkdir -p "$t/mem" "$t/mirror/HIMMEL"
c105_run() { env -u CLAUDE_CONFIG_DIR LUNA_VAULT_PATH="${2-$t/no-vault}" MEMDIR="${1-$t/mem}" MEMORY_TRUTH_REPO= MEMORY_TRUTH_REF=HEAD MEMORY_TRUTH_MIRROR="$t/mirror" JIRA_PROJECT_KEY=HIMMEL CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C105 --no-color 2>&1; }
printf -- '---\nname: live\n---\n\nRun scripts/himmel-doctor.sh now.\n' > "$t/mem/live.md"
out="$(c105_run)"
if grepq "$out" 'OK   C105-memory-truth' && ! grepq "$out" 'WARN C105'; then pass "C105 a note naming a path on main -> OK"; else fail "C105 live path -> $out"; fi
printf -- '---\nname: dead\n---\n\nRun scripts/no-such-dir-c105/gone.sh now.\nWork waits on %s-9.\n' "$KP" > "$t/mem/dead.md"
printf -- '---\nkey: "%s-9"\nstatusCategory: "Done"\n---\n' "$KP" > "$t/mirror/HIMMEL/${KP}-9.md"
out="$(c105_run)"
if grepq "$out" -F 'WARN C105-memory-truth: 2 memory note finding(s)' && grepq "$out" -F 'check-memory-truth.sh lists them'; then pass "C105 a dead path and a closed wait -> WARN counting 2"; else fail "C105 dead path -> $out"; fi
mv "$t/mirror" "$t/mirror.gone"
out="$(c105_run)"
if grepq "$out" -F 'WARN C105-memory-truth: 1 memory note finding(s)' && grepq "$out" -F 'the waited-on tickets were not checked'; then pass "C105 a dead path with no mirror -> WARN that names the unchecked tickets"; else fail "C105 no mirror -> $out"; fi
mv "$t/mirror.gone" "$t/mirror"
mkdir -p "$t/mem-model"
printf -- '---\nname: model\n---\n\nUse claude-fable-5-1 for this.\n' > "$t/mem-model/model.md"
out="$(c105_run "$t/mem-model")"
if grepq "$out" -F 'WARN C105-memory-truth: 1 memory note finding(s)' && ! grepq "$out" -F 'WARN C105-memory-truth: 0 '; then pass "C105 a stale model name -> WARN counting 1, never 0"; else fail "C105 stale model -> $out"; fi
mkdir -p "$t/mem-kw" "$t/ledger"
printf -- '---\nname: kw\n---\n\nThe merge queue runs on the Mac mini only\n' > "$t/mem-kw/kw.md"
printf 'note\tline\tverdict\taction\told text\tevidence\tnew text\nkw.md\t1\twrong\tapplied\tThe merge queue runs on the Mac mini only\tev\tThe merge queue runs on the station\n' > "$t/ledger/c.tsv"
out="$(MEMORY_TRUTH_LEDGER="$t/ledger" c105_run "$t/mem-kw")"
if grepq "$out" -F 'WARN C105-memory-truth: 1 memory note finding(s)'; then pass "C105 a returned corrected line (known-wrong) -> WARN counting 1, never 0"; else fail "C105 known-wrong -> $out"; fi
out="$(c105_run "$t/no-store")"
if grepq "$out" 'INFO C105-memory-truth: check not run' && ! grepq "$out" 'OK   C105'; then pass "C105 no memory store -> INFO, not OK"; else fail "C105 no store -> $out"; fi
rm -f "$t/mem/dead.md"
out="$(c105_run)"
if grepq "$out" 'OK   C105-memory-truth' && ! grepq "$out" 'no-vault'; then pass "C105 a vault that is not there is left out without a word"; else fail "C105 no vault -> $out"; fi
mkdir -p "$t/vault"; git -C "$t/vault" init -q
out="$(c105_run "$t/mem" "$t/vault")"
if grepq "$out" 'OK   C105-memory-truth'; then pass "C105 a vault with no memory folder is left out without a word"; else fail "C105 vault without a store -> $out"; fi
c105_vault="$(cd "$t/vault" && env -u CLAUDE_CONFIG_DIR HOME="$t/home" bash -c ". \"\$1\" && memory_resolve_memdir" _ "$REPO_ROOT/scripts/lib/memory-slug.sh")"
case "$c105_vault" in "$t"/home/*) ;; *) fail "C105: the vault fixture store is not under the scratch home: '$c105_vault'"; exit 1 ;; esac
mkdir -p "$c105_vault"
printf -- '---\nname: v\n---\n\nRun scripts/no-such-dir-c105/gone.sh now.\nRun \140bash scripts/himmel-doctor.sh --no-such-flag-c105\140 too.\n' > "$c105_vault/v.md"
out="$(c105_run "$t/mem" "$t/vault")"
if grepq "$out" -F 'WARN C105-memory-truth: 2 memory note finding(s)' && grepq "$out" -F "MEMORY_TRUTH_OWN=$(cd "$t/vault" && pwd) MEMDIR=$c105_vault bash"; then pass "C105 a dead path and a dead flag in the vault's memory folder -> WARN counting 2, naming the folder"; else fail "C105 vault store -> $out"; fi
mv "$c105_vault/v.md" "$t/v.kept"
mkdir -p "$t/vault/scripts"
printf 'exit 0\n' > "$t/vault/scripts/vault-only-c105.sh"
printf -- '---\nname: own\n---\n\nRun scripts/vault-only-c105.sh now.\n' > "$c105_vault/own.md"
out="$(c105_run "$t/mem" "$t/vault")"
if grepq "$out" 'OK   C105-memory-truth'; then pass "C105 a vault note naming a script only the vault has -> OK"; else fail "C105 vault's own script -> $out"; fi
printf 'exit 0\n' > "$t/vault/scripts/himmel-doctor.sh"
printf -- '---\nname: own\n---\n\nRun \140bash scripts/himmel-doctor.sh --vault-only-c105\140 now.\n' > "$c105_vault/own.md"
out="$(c105_run "$t/mem" "$t/vault")"
if grepq "$out" 'OK   C105-memory-truth'; then pass "C105 an option of the vault's own copy of a script -> OK"; else fail "C105 vault's own option -> $out"; fi
rm -rf "$t/vault/scripts" "$c105_vault/own.md"
mv "$t/v.kept" "$c105_vault/v.md"
printf -- '---\nname: dead\n---\n\nRun scripts/no-such-dir-c105/gone.sh now.\n' > "$t/mem/dead.md"
out="$(c105_run "$t/mem" "$t/vault")"
if grepq "$out" -F 'WARN C105-memory-truth: 3 memory note finding(s)'; then pass "C105 counts both memory folders together"; else fail "C105 both stores -> $out"; fi
out="$(c105_run "$t/no-store" "$t/vault")"
if grepq "$out" -F 'WARN C105-memory-truth: 2 memory note finding(s)' && grepq "$out" -F 'one memory folder was not checked'; then pass "C105 a missing first folder is named beside the vault's findings"; else fail "C105 one store missing -> $out"; fi
out="$(c105_run "$c105_vault" "$t/vault")"
if grepq "$out" -F 'WARN C105-memory-truth: 2 memory note finding(s)'; then pass "C105 the vault folder named as the first folder is read once"; else fail "C105 same store twice -> $out"; fi
rm -f "$t/mem/dead.md"
mkdir -p "$t/mem-wait"
printf -- '---\nname: w\n---\n\nWork waits on %s-9.\nBy decision 901 it is closed.\n' "$KP" > "$t/mem-wait/w.md"
mv "$t/mirror" "$t/mirror.gone"
out="$(MEMORY_TRUTH_RULINGS="$t/none.jsonl" c105_run "$t/mem-wait")"
direct="$(cd "$REPO_ROOT" && env MEMDIR="$t/mem-wait" MEMORY_TRUTH_REPO="$REPO_ROOT" MEMORY_TRUTH_REF=HEAD MEMORY_TRUTH_MIRROR="$t/mirror" MEMORY_TRUTH_RULINGS="$t/none.jsonl" MEMORY_TRUTH_LEDGER="$t/no-ledger" JIRA_PROJECT_KEY=HIMMEL HOME="$t/home" bash scripts/memory/check-memory-truth.sh 2>&1)"
if grepq "$(grep -m1 '^memory-truth:' <<< "$direct")" -F 'dead-decision is not configured'; then pass "C105 the fixture prints another notice first"; else fail "C105 fixture notice -> $direct"; fi
mv "$t/mirror.gone" "$t/mirror"
if grepq "$out" -F 'check not run: memory-truth: Jira mirror missing or unreadable'; then pass "C105 a missing ticket mirror is named before other notices"; else fail "C105 mirror notice -> $out"; fi
if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$c105_vault"
    out="$(c105_run "$t/mem" "$t/vault")"
    chmod 700 "$c105_vault"
    if ! grepq "$out" 'OK   C105' && grepq "$out" -F 'cannot read the memory dir'; then pass "C105 an unreadable vault folder is not OK"; else fail "C105 unreadable vault -> $out"; fi
fi
mkdir -p "$t/vault-nogit"
out="$(GIT_CEILING_DIRECTORIES="$t" c105_run "$t/mem" "$t/vault-nogit")"
if ! grepq "$out" 'OK   C105' && grepq "$out" -F "the vault's memory folder was not found"; then pass "C105 a vault whose memory folder cannot be found is not OK"; else fail "C105 vault not resolved -> $out"; fi
rm -rf "$t"

echo "== C139: the doctor checks the memory store's structure, from any start folder =="
t="$(. "$REPO_ROOT/scripts/lib/prim.sh" && tmpdir)" || { fail "C139: tmpdir failed"; exit 1; }
mkdir -p "$t/repo" "$t/vault" "$t/home" "$t/claude" "$t/luna"
ln -s "$REPO_ROOT/scripts" "$t/repo/scripts"
git -C "$t/repo" init -q; git -C "$t/vault" init -q
c139_store() { ( cd "$1" && env -u CLAUDE_CONFIG_DIR HOME="$t/home" bash -c ". \"\$1\" && memory_resolve_memdir" _ "$REPO_ROOT/scripts/lib/memory-slug.sh" ); }
store="$(c139_store "$t/repo")"; other="$(c139_store "$t/vault")"
case "$store" in "$t"/home/*) ;; *) fail "C139: the fixture store is not under the scratch home: '$store'"; exit 1 ;; esac
case "$other" in "$t"/home/*) ;; *) fail "C139: the vault fixture store is not under the scratch home: '$other'"; exit 1 ;; esac
mkdir -p "$store" "$other"
c139_run() { ( cd "$1" && env -u MEMDIR -u CLAUDE_CONFIG_DIR LUNA_VAULT_PATH="${2-$t/luna}" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --root "$t/repo" --only C139 --no-color 2>&1 ); }
c139_seed() { printf -- '- [a](a.md) — hook\n' > "$store/MEMORY.md"; printf 'sentinel-body-c139\n' > "$store/a.md"; }
c139_seed
printf -- '- [gone](gone-other-store.md) — hook\n' > "$other/MEMORY.md"
for from in home vault; do
    out="$(c139_run "$t/$from")"
    if grepq "$out" 'OK   C139-memory-structure' && ! grepq "$out" 'WARN C139'; then pass "C139 a clean store, started from the $from folder -> OK"; else fail "C139 clean from $from -> $out"; fi
done
printf -- '- [a](a.md) — %0210d\n' 0 > "$store/MEMORY.md"
for from in home vault; do
    out="$(c139_run "$t/$from")"
    if grepq "$out" -F 'WARN C139-memory-structure: memory structure finding(s): over-length index lines 1' && grepq "$out" -F 'audit-memory-capture.sh --structure lists them'; then pass "C139 an over-length index line, from the $from folder -> WARN with kind and count"; else fail "C139 over-length from $from -> $out"; fi
done
c139_seed
printf -- '- [k](api-token.md) — hook\n' >> "$store/MEMORY.md"; printf 'sentinel-body-c139 [x](no-such-note.md)\n' > "$store/api-token.md"
out="$(c139_run "$t/home")"
if grepq "$out" 'OK   C139-memory-structure' && grepq "$out" -F '1 secret-named note(s) not opened' && ! grepq "$out" 'sentinel-body-c139\|no-such-note'; then pass "C139 a secret-named note is counted, not opened"; else fail "C139 secret-named note -> $out"; fi
rm -f "$store/api-token.md"; c139_seed
printf 'sentinel-body-c139 [x](no-such-note.md)\n' > "$store/a.md"
out="$(c139_run "$t/home")"
if grepq "$out" -F 'finding(s): dead links 1' && ! grepq "$out" 'sentinel-body-c139\|no-such-note'; then pass "C139 a dead link -> WARN counting 1, no note content"; else fail "C139 dead link -> $out"; fi
c139_seed
printf 'orphan\n' > "$store/orphan.md"; printf 'see [[no-such-wiki-c139]]\n' > "$store/a.md"
out="$(c139_run "$t/home")"
if grepq "$out" -F 'unreachable notes 1, dead wikilinks 1'; then pass "C139 an unreachable note and a dead wikilink -> both counted"; else fail "C139 unreachable and wikilink -> $out"; fi
out="$(c139_run "$t/home" "")"
if grepq "$out" -F 'WARN C139-memory-structure: setup error' && grepq "$out" -F 'vault is unresolvable' && ! grepq "$out" 'OK   C139\|no-such-wiki-c139'; then pass "C139 no vault path -> setup-error WARN, not OK"; else fail "C139 no vault -> $out"; fi
rm -rf "$store"
out="$(c139_run "$t/vault")"
if grepq "$out" -F 'WARN C139-memory-structure: setup error' && grepq "$out" -F 'memory dir not found' && ! grepq "$out" 'OK   C139'; then pass "C139 no memory store -> setup-error WARN, not OK"; else fail "C139 no store -> $out"; fi
rm -rf "$t"

echo "== C141: the doctor warns about T3 worktree folders git does not list =="
t="$(. "$REPO_ROOT/scripts/lib/prim.sh" && tmpdir)" || { fail "C141: tmpdir failed"; exit 1; }
mkdir -p "$t/proj" "$t/home" "$t/claude" "$t/plain"
ln -s "$REPO_ROOT/scripts" "$t/proj/scripts"
ln -s "$REPO_ROOT/scripts" "$t/plain/scripts"
git -C "$t/proj" init -q
git -C "$t/proj" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
c141_dir="$t/home/.t3/worktrees/proj"
c141_proc=""; [ -r /proc/self/cwd ] && c141_proc=/proc
c141_run() { env HIMMEL_DOCTOR_PROC="${c141_proc:-$t/no-proc}" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --root "${1-$t/proj}" --only C141 --no-color 2>&1; }
c141_snap() { { find "$t/home" "$t/proj/.git" -print | LC_ALL=C sort; ls -lRA "$t/home" "$t/proj/.git"; git -C "$t/proj" worktree list --porcelain; } 2>&1; }
c141_out="$(c141_run)"
if grepq "$c141_out" 'OK   C141-unlisted-t3-worktrees' && ! grepq "$c141_out" 'WARN C141'; then pass "C141 no T3 worktrees folder at all -> OK"; else fail "C141 no folder -> $c141_out"; fi
mkdir -p "$c141_dir"
git -C "$t/proj" worktree add -q --detach "$c141_dir/listed-one" HEAD
git -C "$t/proj" worktree add -q --detach "$c141_dir/listed two" HEAD
ln -s "$REPO_ROOT/scripts" "$c141_dir/listed-one/scripts"
c141_out="$(c141_run)"
if grepq "$c141_out" 'OK   C141-unlisted-t3-worktrees' && ! grepq "$c141_out" 'WARN C141'; then pass "C141 only listed worktrees (one with a space in its name) -> OK"; else fail "C141 only listed -> $c141_out"; fi
mkdir -p "$c141_dir/dangling" "$c141_dir/no-git" "$c141_dir/.hidden-leftover"
printf 'gitdir: %s/proj/.git/worktrees/gone\n' "$t" > "$c141_dir/dangling/.git"
head -c 2097152 /dev/zero > "$c141_dir/dangling/blob"
head -c 2097152 /dev/zero > "$c141_dir/no-git/blob"
printf 'x\n' > "$c141_dir/.hidden-leftover/f"
mkdir -p "$t/outside"; head -c 1048576 /dev/zero > "$t/outside/big"
ln -s "$t/outside" "$c141_dir/symlinked-folder"
printf 'x\n' > "$c141_dir/a-plain-file"
before="$(c141_snap)"
c141_out="$(c141_run)"
after="$(c141_snap)"
if grepq "$c141_out" -F 'WARN C141-unlisted-t3-worktrees: 3 folders' && grepq "$c141_out" -F 'dangling' && grepq "$c141_out" -F 'no-git' && grepq "$c141_out" -F '.hidden-leftover'; then pass "C141 a dangling .git, a folder without .git and a dotfolder -> WARN with count 3 naming each"; else fail "C141 warn -> $c141_out"; fi
if grepq "$c141_out" -F '4.0M' && ! grepq "$c141_out" -F 'listed-one' && ! grepq "$c141_out" -F 'listed two' && ! grepq "$c141_out" -F 'symlinked-folder' && ! grepq "$c141_out" -F 'a-plain-file'; then pass "C141 reports the total size; a listed worktree, a symlink and a plain file are not counted"; else fail "C141 size or exclusions -> $c141_out"; fi
if grepq "$c141_out" -F 'compare each folder with its branch' && ! grepq "$c141_out" -E 'rm -r|prune'; then pass "C141 the remedy says to compare with the branch and offers no delete command"; else fail "C141 remedy -> $c141_out"; fi
if [ "$before" = "$after" ] && [ -f "$c141_dir/dangling/.git" ] && [ -f "$c141_dir/no-git/blob" ]; then pass "C141 changes nothing on disk (listing and git worktree list identical before and after)"; else fail "C141 changed the disk: $(diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") | head -5)"; fi
git -C "$t/proj" worktree add -q --detach "$c141_dir/holder/inner" HEAD
c141_out="$(c141_run)"
if grepq "$c141_out" -F 'WARN C141-unlisted-t3-worktrees: 3 folders' && ! grepq "$c141_out" -F 'holder'; then pass "C141 a folder holding a listed worktree deeper down is not reported"; else fail "C141 nested -> $c141_out"; fi
git -C "$t/proj" worktree remove --force "$c141_dir/holder/inner"; rmdir "$c141_dir/holder"
c141_out="$(c141_run "$c141_dir/listed-one")"
if grepq "$c141_out" -F 'WARN C141-unlisted-t3-worktrees: 3 folders'; then pass "C141 run from inside a listed worktree finds the same folder"; else fail "C141 from a worktree -> $c141_out"; fi
c141_out="$(c141_run "$t/plain")"
if grepq "$c141_out" 'INFO C141-unlisted-t3-worktrees' && ! grepq "$c141_out" 'WARN C141\|OK   C141'; then pass "C141 a root git cannot list -> INFO, never a guess about every folder"; else fail "C141 no git -> $c141_out"; fi
c141_out="$(HIMMEL_DOCTOR_T3_SCAN_BUDGET=0 c141_run)"
if grepq "$c141_out" -F 'WARN C141-unlisted-t3-worktrees: 3 folders' && grepq "$c141_out" -F 'capped'; then pass "C141 a spent size budget still counts the folders and says the scan was capped"; else fail "C141 capped -> $c141_out"; fi
c141_out="$(HIMMEL_DOCTOR_T3_SCAN_BUDGET=09 c141_run)"
if grepq "$c141_out" -F 'WARN C141-unlisted-t3-worktrees: 3 folders' && ! grepq "$c141_out" -F 'capped'; then pass "C141 a size budget with a leading zero is read as decimal"; else fail "C141 budget 09 -> $c141_out"; fi
(cd "$c141_dir/dangling" && exec sleep 60) >/dev/null 2>&1 &
c141_pid=$!
sleep 1
c141_out="$(c141_run)"
kill "$c141_pid" 2>/dev/null; wait "$c141_pid" 2>/dev/null
if grepq "$c141_out" -E 'live process.*dangling' && ! grepq "$c141_out" -E 'live process.*no-git'; then pass "C141 a folder with a running process inside is named separately"; else fail "C141 live process -> $c141_out"; fi
c141_out="$(c141_run)"
if ! grepq "$c141_out" -F 'live process'; then pass "C141 without a running process no live-process note"; else fail "C141 stale live note -> $c141_out"; fi
git -C "$t/proj" worktree remove --force "$c141_dir/listed-one"; git -C "$t/proj" worktree remove --force "$c141_dir/listed two"
rm -rf "$c141_dir" "$t/outside"; mkdir -p "$c141_dir"
c141_i=0; while [ "$c141_i" -lt 200 ]; do mkdir -p "$c141_dir/leftover-$c141_i"; printf 'x\n' > "$c141_dir/leftover-$c141_i/f"; c141_i=$((c141_i+1)); done
c141_t0=$SECONDS
c141_out="$(c141_run)"
c141_dt=$((SECONDS - c141_t0))
if grepq "$c141_out" -F 'WARN C141-unlisted-t3-worktrees: 200 folders' && [ "$c141_dt" -lt 20 ]; then pass "C141 200 unlisted folders -> WARN with count 200 in ${c141_dt}s"; else fail "C141 200 folders (${c141_dt}s) -> $(printf '%s' "$c141_out" | head -3)"; fi
rm -rf "$t"

echo "== C143: the doctor reports how large the Codex and Antigravity stores are =="
mkdir -p "$HOME/himmel_tmp/c143-store-sizes"
t="$(mktemp -d "$HOME/himmel_tmp/c143-store-sizes/c143.XXXXXX")" || { fail "C143: mktemp -d failed"; exit 1; }
mkdir -p "$t/home" "$t/claude"
c143_codex="$t/home/.codex"; c143_agy="$t/home/.t3/userdata/providers/antigravity"
c143_run() { env CODEX_HOME= T3CODE_HOME= CLAUDE_DIR="$t/claude" HOME="$t/home" "$@" bash "$DOC" --root "$REPO_ROOT" --only C143 --no-color 2>&1; }
c143_snap() { { find "$t/home" -print | LC_ALL=C sort; ls -lRA "$t/home"; } 2>&1; }
c143_out="$(c143_run)"
if grepq "$c143_out" 'OK   C143-agent-store-sizes' && grepq "$c143_out" -F 'not present: Codex sessions, Codex archived sessions, Codex thread database, Antigravity provider homes' && ! grepq "$c143_out" 'WARN C143\|FAIL C143'; then pass "C143 no store at all -> OK, each one 'not present'"; else fail "C143 none -> $c143_out"; fi
mkdir -p "$c143_codex/sessions/2026" "$c143_codex/archived_sessions" "$c143_agy/home-a" "$c143_agy/home-b"
head -c 3145728 /dev/zero > "$c143_codex/sessions/2026/one"
head -c 1048576 /dev/zero > "$c143_codex/archived_sessions/old"
head -c 2097152 /dev/zero > "$c143_codex/state_5.sqlite"
head -c 1048576 /dev/zero > "$c143_agy/home-a/f"
head -c 1048576 /dev/zero > "$c143_agy/home-b/f"
before="$(c143_snap)"
c143_out="$(c143_run)"
after="$(c143_snap)"
if grepq "$c143_out" 'OK   C143-agent-store-sizes' && grepq "$c143_out" -F 'Codex sessions 3.0M (1 files)' && grepq "$c143_out" -F 'Codex archived sessions 1.0M' && grepq "$c143_out" -F 'Codex thread database 2.0M' && grepq "$c143_out" -F 'Antigravity provider homes 2.0M (2 homes, 2 files)' && ! grepq "$c143_out" 'not present'; then pass "C143 stores under their limits -> OK with each size"; else fail "C143 ok -> $c143_out"; fi
c143_js="$(env CODEX_HOME= T3CODE_HOME= CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --root "$REPO_ROOT" --only C143 --json --no-color 2>/dev/null)"
if [ "$(jq -r 'select(.id == "C143-agent-store-sizes") | .scope' <<< "$c143_js")" = shared ]; then pass "C143 --json -> the machine-wide row is scope shared"; else fail "C143 scope -> $c143_js"; fi
if [ "$before" = "$after" ]; then pass "C143 changes nothing on disk (listing identical before and after)"; else fail "C143 changed the disk: $(diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") | head -5)"; fi
c143_out="$(c143_run HIMMEL_DOCTOR_CODEX_ARCHIVED_MAX_MB=0 HIMMEL_DOCTOR_CODEX_SESSIONS_MAX_MB=2)"
if grepq "$c143_out" 'WARN C143-agent-store-sizes: Codex sessions 3.0M is over its 2.0M limit' && ! grepq "$c143_out" -F 'Codex archived sessions 1.0M is over' && grepq "$c143_out" -F 'HIMMEL_DOCTOR_CODEX_SESSIONS_MAX_MB' && grepq "$c143_out" -F 'copy the history out first' && grepq "$c143_out" -F 'retention job' && grepq "$c143_out" -F 'covers Claude Code only' && grepq "$c143_out" -F 'leaving out credential files'; then pass "C143 one store over its limit -> WARN naming that store, with the setting and the remedy"; else fail "C143 warn -> $c143_out"; fi
c143_out="$(c143_run HIMMEL_DOCTOR_AGY_MAX_MB=1 HIMMEL_DOCTOR_CODEX_DB_MAX_MB=1)"
if grepq "$c143_out" -F 'Codex thread database 2.0M is over its 1.0M limit' && grepq "$c143_out" -F 'Antigravity provider homes 2.0M is over its 1.0M limit'; then pass "C143 the database and the Antigravity homes each have their own limit"; else fail "C143 db and agy -> $c143_out"; fi
c143_out="$(c143_run HIMMEL_DOCTOR_CODEX_SESSIONS_MAX_MB=08)"
if grepq "$c143_out" 'OK   C143-agent-store-sizes' && ! grepq "$c143_out" -F 'value too great'; then pass "C143 a limit with a leading zero is read as decimal"; else fail "C143 leading zero -> $c143_out"; fi
rm -r "$c143_codex/archived_sessions" "$c143_codex/state_5.sqlite"
c143_out="$(c143_run)"
if grepq "$c143_out" 'OK   C143-agent-store-sizes' && grepq "$c143_out" -F 'not present: Codex archived sessions, Codex thread database' && grepq "$c143_out" -F 'Codex sessions 3.0M'; then pass "C143 a missing store is 'not present', not an error"; else fail "C143 missing -> $c143_out"; fi
mv "$c143_codex/sessions" "$t/moved-sessions" && ln -s "$t/moved-sessions" "$c143_codex/sessions"
head -c 2097152 /dev/zero > "$t/moved-db" && ln -s "$t/moved-db" "$c143_codex/state_5.sqlite"
c143_out="$(c143_run)"
if grepq "$c143_out" -F 'Codex sessions 3.0M (1 files)' && grepq "$c143_out" -F 'Codex thread database 2.0M'; then pass "C143 a symlinked store and database are sized at their targets"; else fail "C143 symlink -> $c143_out"; fi
mv "$c143_agy/home-b" "$t/moved-home" && ln -s "$t/moved-home" "$c143_agy/home-b"
c143_out="$(c143_run)"
if [ -L "$c143_agy/home-b" ] && grepq "$c143_out" -F 'Antigravity provider homes 2.0M (2 homes, 2 files)'; then pass "C143 a symlinked provider home is sized at its target"; else fail "C143 symlinked home -> $c143_out"; fi
ln -s "$c143_agy/home-a" "$c143_agy/home-c"; ln -s "$t/moved-home" "$c143_agy/home-d"
c143_out="$(c143_run)"
if [ -L "$c143_agy/home-c" ] && [ -L "$c143_agy/home-d" ] && grepq "$c143_out" -F 'Antigravity provider homes 2.0M (4 homes, 2 files)'; then pass "C143 two homes that reach the same files count them once"; else fail "C143 aliased homes -> $c143_out"; fi
rm "$c143_agy/home-c" "$c143_agy/home-d"
c143_out="$(cd "$t/home" && c143_run CODEX_HOME=.codex CDPATH=.:/usr)"
if grepq "$c143_out" -F 'Codex sessions 3.0M (1 files)'; then pass "C143 a relative CODEX_HOME is sized with CDPATH exported"; else fail "C143 relative CODEX_HOME -> $c143_out"; fi
mkdir -p "$c143_agy/home-b/locked" && : > "$c143_agy/home-b/locked/f" && chmod 000 "$c143_agy/home-b/locked"
c143_out="$(c143_run)"
if [ -r "$c143_agy/home-b/locked" ]; then pass "C143 unreadable folder: not testable as this user"; elif grepq "$c143_out" 'INFO C143-agent-store-sizes' && grepq "$c143_out" -F 'some files could not be read for: Antigravity provider homes'; then pass "C143 an unreadable folder -> INFO, not OK"; else fail "C143 unreadable -> $c143_out"; fi
chmod 700 "$c143_agy/home-b/locked" && rm -r "$c143_agy/home-b/locked"
c143_big="$c143_agy/home-a/many"; mkdir -p "$c143_big"
(cd "$c143_big" && seq 1 100000 | xargs touch)
c143_t0=$SECONDS
c143_out="$(c143_run HIMMEL_DOCTOR_STORE_SCAN_BUDGET=0)"
c143_dt=$((SECONDS - c143_t0))
if grepq "$c143_out" 'INFO C143-agent-store-sizes' && grepq "$c143_out" -F 'Antigravity provider homes' && grepq "$c143_out" -F '(partial)' && grepq "$c143_out" -F 'scan time cap' && [ "$c143_dt" -lt 15 ]; then pass "C143 100,000 empty files stop at the time cap and report the size as partial (${c143_dt}s)"; else fail "C143 cap (${c143_dt}s) -> $c143_out"; fi
c143_out="$(c143_run HIMMEL_DOCTOR_STORE_SCAN_BUDGET=300)"
if grepq "$c143_out" -F '100002 files' && ! grepq "$c143_out" -F 'partial'; then pass "C143 a scan within its cap counts all 100,002 files and is not partial"; else fail "C143 full -> $c143_out"; fi
rm -r "$t"

echo "== C146: the doctor flags a cronie.service sandbox that kills Node cron jobs =="
t="$(mktemp -d -t himmel-doctor-c146.XXXXXX)" || { fail "C146: mktemp -d failed"; exit 1; }
mkdir -p "$t/home" "$t/claude" "$t/mac"
printf '#!/bin/sh\necho Darwin\n' > "$t/mac/uname"
cat > "$t/systemctl" <<'EOF'
#!/bin/sh
d="$(dirname "$0")"
printf '%s\n' "$*" >> "$d/calls"
[ -f "$d/show" ] && cat "$d/show"
EOF
chmod +x "$t/mac/uname" "$t/systemctl"
c146_show() { printf 'LoadState=%s\nMemoryDenyWriteExecute=%s\nPrivateTmp=%s\nProtectProc=%s\n' "$1" "$2" "$3" "${4:-default}" > "$t/show"; }
c146_run() { env PATH="$FAKEBIN:$PATH" HIMMEL_DOCTOR_SYSTEMCTL="$t/systemctl" CLAUDE_DIR="$t/claude" HOME="$t/home" "$@" bash "$DOC" --root "$REPO_ROOT" --only C146 --no-color 2>&1; }
c146_dir=/etc/systemd/system/cronie.service.d
c146_fix="sudo mkdir -p $c146_dir && printf '[Service]\\nMemoryDenyWriteExecute=no\\nPrivateTmp=no\\nProtectProc=default\\n' | sudo tee $c146_dir/10-himmel-compat.conf && sudo systemctl daemon-reload && sudo systemctl restart cronie.service"
for c146_ptmp in yes no; do
    c146_show loaded yes "$c146_ptmp"
    c146_out="$(c146_run)"; c146_rc=$?
    if [ "$c146_rc" -eq 1 ] && grepq "$c146_out" -F 'FAIL C146-cronie-compat: cronie.service runs with MemoryDenyWriteExecute=yes' && grepq "$c146_out" -F "$c146_fix"; then pass "C146 MemoryDenyWriteExecute=yes, PrivateTmp=$c146_ptmp -> FAIL, exit 1, with the whole drop-in command"; else fail "C146 mdwe=yes ptmp=$c146_ptmp (rc=$c146_rc) -> $c146_out"; fi
done
c146_show loaded no yes
c146_out="$(c146_run)"; c146_rc=$?
if [ "$c146_rc" -eq 0 ] && grepq "$c146_out" -F 'WARN C146-cronie-compat: cronie.service runs with PrivateTmp=yes' && grepq "$c146_out" -F "$c146_fix"; then pass "C146 only PrivateTmp=yes -> WARN, exit 0, with the same drop-in command"; else fail "C146 warn (rc=$c146_rc) -> $c146_out"; fi
c146_show loaded no no invisible
c146_out="$(c146_run)"; c146_rc=$?
if [ "$c146_rc" -eq 0 ] && grepq "$c146_out" -F 'WARN C146-cronie-compat: cronie.service runs with ProtectProc=invisible' && grepq "$c146_out" -F "$c146_fix"; then pass "C146 only ProtectProc=invisible -> WARN, exit 0, with the same drop-in command"; else fail "C146 protectproc (rc=$c146_rc) -> $c146_out"; fi
for c146_pproc in noaccess ptraceable; do
    c146_show loaded no no "$c146_pproc"
    c146_out="$(c146_run)"; c146_rc=$?
    if [ "$c146_rc" -eq 0 ] && grepq "$c146_out" -F "WARN C146-cronie-compat: cronie.service runs with ProtectProc=$c146_pproc" && grepq "$c146_out" -F "$c146_fix"; then pass "C146 ProtectProc=$c146_pproc -> WARN, not OK"; else fail "C146 $c146_pproc (rc=$c146_rc) -> $c146_out"; fi
done
c146_show loaded yes yes default
c146_out="$(c146_run)"; c146_rc=$?
if [ "$c146_rc" -eq 1 ] && grepq "$c146_out" -F 'FAIL C146-cronie-compat' && grepq "$c146_out" -F "$c146_fix"; then pass "C146 ProtectProc=default alone does not lift MemoryDenyWriteExecute=yes -> FAIL"; else fail "C146 protectproc-only drop-in (rc=$c146_rc) -> $c146_out"; fi
c146_show loaded no no
c146_out="$(c146_run)"; c146_rc=$?
if [ "$c146_rc" -eq 0 ] && grepq "$c146_out" 'OK   C146-cronie-compat: .*MemoryDenyWriteExecute=no, PrivateTmp=no and ProtectProc=default'; then pass "C146 all three settings compatible -> OK"; else fail "C146 ok (rc=$c146_rc) -> $c146_out"; fi
c146_show not-found yes yes
c146_out="$(c146_run)"; c146_rc=$?
if [ "$c146_rc" -eq 0 ] && grepq "$c146_out" -F 'OK   C146-cronie-compat: cronie.service is not loaded'; then pass "C146 cronie.service not loaded -> OK"; else fail "C146 not-found (rc=$c146_rc) -> $c146_out"; fi
printf 'LoadState=loaded\nPrivateTmp=no\n' > "$t/show"
c146_out="$(c146_run)"; c146_rc=$?
if [ "$c146_rc" -eq 0 ] && grepq "$c146_out" -F 'INFO C146-cronie-compat' && ! grepq "$c146_out" 'OK   C146'; then pass "C146 a setting systemctl does not report -> INFO, not OK"; else fail "C146 no property (rc=$c146_rc) -> $c146_out"; fi
printf 'LoadState=loaded\nMemoryDenyWriteExecute=no\nPrivateTmp=no\n' > "$t/show"
c146_out="$(c146_run)"; c146_rc=$?
if [ "$c146_rc" -eq 0 ] && grepq "$c146_out" -F 'INFO C146-cronie-compat' && ! grepq "$c146_out" 'OK   C146'; then pass "C146 ProtectProc not reported -> INFO, not OK"; else fail "C146 no ProtectProc (rc=$c146_rc) -> $c146_out"; fi
rm "$t/show"
c146_out="$(c146_run)"; c146_rc=$?
if [ "$c146_rc" -eq 0 ] && grepq "$c146_out" -F 'INFO C146-cronie-compat' && ! grepq "$c146_out" 'OK   C146'; then pass "C146 systemctl that cannot answer -> INFO, not OK"; else fail "C146 unreadable (rc=$c146_rc) -> $c146_out"; fi
if [ -s "$t/calls" ] && ! grep -qv '^show cronie.service ' "$t/calls"; then pass "C146 only ever runs systemctl show"; else fail "C146 systemctl calls -> $(cat "$t/calls" 2>&1)"; fi
c146_show loaded yes yes
c146_out="$(c146_run HIMMEL_DOCTOR_SYSTEMCTL="$t/no-such-systemctl")"; c146_rc=$?
if [ "$c146_rc" -eq 0 ] && grepq "$c146_out" 'OK   C146-cronie-compat'; then pass "C146 a Linux host without systemctl -> OK"; else fail "C146 no systemctl (rc=$c146_rc) -> $c146_out"; fi
: > "$t/calls"
c146_out="$(c146_run PATH="$t/mac:$PATH")"; c146_rc=$?
if [ "$c146_rc" -eq 0 ] && grepq "$c146_out" 'OK   C146-cronie-compat' && [ ! -s "$t/calls" ]; then pass "C146 macOS -> OK without running systemctl"; else fail "C146 macOS (rc=$c146_rc) -> $c146_out"; fi
: > "$t/calls"
c146_out="$(c146_run PATH="$t/mac:$PATH" HIMMEL_DOCTOR_CRONIE_FIXTURE="$t/show")"; c146_rc=$?
if [ "$c146_rc" -eq 1 ] && grepq "$c146_out" -F 'FAIL C146-cronie-compat' && [ ! -s "$t/calls" ]; then pass "C146 HIMMEL_DOCTOR_CRONIE_FIXTURE -> judged from the file on any OS, without running systemctl"; else fail "C146 fixture (rc=$c146_rc) -> $c146_out"; fi
c146_js="$(env PATH="$FAKEBIN:$PATH" HIMMEL_DOCTOR_SYSTEMCTL="$t/systemctl" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --root "$REPO_ROOT" --only C146 --json --no-color 2>/dev/null)"
if [ "$(jq -r 'select(.id == "C146-cronie-compat") | "\(.sev) \(.scope)"' <<< "$c146_js")" = "FAIL shared" ]; then pass "C146 --json -> the machine-wide row is scope shared"; else fail "C146 scope -> $c146_js"; fi
rm -r "$t"

echo "== C106: the doctor lists untracked files in the Codex and Antigravity discovery folders =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c106.XXXXXX")" || { fail "C106: mktemp -d failed"; exit 1; }
mkdir -p "$t/repo" "$t/home" "$t/claude" "$t/plain"
ln -s "$REPO_ROOT/scripts" "$t/repo/scripts"
ln -s "$REPO_ROOT/scripts" "$t/plain/scripts"
git -C "$t/repo" init -q
c106_run() { env CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --root "${1-$t/repo}" --only C106 --no-color 2>&1; }
mkdir -p "$t/repo/.agents/skills/kept"
printf -- '---\nname: kept\n---\n' > "$t/repo/.agents/skills/kept/SKILL.md"
git -C "$t/repo" add .agents/skills/kept/SKILL.md
out="$(c106_run)"
if grepq "$out" 'OK   C106-untracked-agent-files' && ! grepq "$out" 'WARN C106'; then pass "C106 only a tracked skill -> OK"; else fail "C106 tracked skill -> $out"; fi
mkdir -p "$t/repo/.agents/skills/source-command-planted"
printf -- '---\nname: planted\n---\n' > "$t/repo/.agents/skills/source-command-planted/SKILL.md"
out="$(c106_run)"
if grepq "$out" 'WARN C106-untracked-agent-files: 1 untracked file' && grepq "$out" -F '.agents/skills/source-command-planted/SKILL.md'; then pass "C106 a planted untracked skill folder -> WARN naming the file"; else fail "C106 planted skill -> $out"; fi
if [ -f "$t/repo/.agents/skills/source-command-planted/SKILL.md" ]; then pass "C106 leaves the planted file in place"; else fail "C106 removed the planted file"; fi
printf '%s\n' '.agents/skills/source-command-*/' '.codex/*' > "$t/repo/.gitignore"
mkdir -p "$t/repo/.codex/agents" "$t/repo/.agents/workflows" "$t/repo/.agents/rules" "$t/repo/.codex/skills/graphify"
printf 'x\n' > "$t/repo/.codex/agents/gemini-subagent.toml"
printf 'x\n' > "$t/repo/.agents/workflows/graphify.md"
printf 'x\n' > "$t/repo/.agents/rules/graphify.md"
printf 'x\n' > "$t/repo/.codex/skills/graphify/SKILL.md"
out="$(c106_run)"
if grepq "$out" 'WARN C106-untracked-agent-files: 5 untracked file' && grepq "$out" -F '.codex/agents/gemini-subagent.toml' && grepq "$out" -F '.agents/workflows/graphify.md' && grepq "$out" -F '.agents/rules/graphify.md' && grepq "$out" -F '.codex/skills/graphify/SKILL.md'; then pass "C106 gitignored files in all five folders are listed too"; else fail "C106 five folders -> $out"; fi
rm -rf "$t/repo/.agents/skills/source-command-planted" "$t/repo/.codex" "$t/repo/.agents/workflows" "$t/repo/.agents/rules"
out="$(c106_run)"
if grepq "$out" 'OK   C106-untracked-agent-files' && ! grepq "$out" 'WARN C106'; then pass "C106 planted files removed -> OK"; else fail "C106 after removal -> $out"; fi
out="$(c106_run "$t/plain")"
if grepq "$out" 'INFO C106-untracked-agent-files: check not run' && ! grepq "$out" 'OK   C106'; then pass "C106 a root that is no git checkout -> INFO, not OK"; else fail "C106 no checkout -> $out"; fi
mkdir -p "$t/repo/sub"
ln -s "$REPO_ROOT/scripts" "$t/repo/sub/scripts"
out="$(c106_run "$t/repo/sub")"
if grepq "$out" -F 'INFO C106-untracked-agent-files: check not run: ' && grepq "$out" -F 'is not the top of a git checkout' && ! grepq "$out" 'OK   C106'; then pass "C106 a root inside a checkout, not at its top -> INFO, not OK"; else fail "C106 nested root -> $out"; fi
printf 'x\n' > "$t/repo/.agents/skills/kept/stray.md"
printf 'not an index' > "$t/repo/.git/index"
out="$(c106_run)"
if grepq "$out" -F 'INFO C106-untracked-agent-files: check not run: ' && grepq "$out" -F 'git could not list the untracked files' && ! grepq "$out" 'OK   C106'; then pass "C106 a git that cannot list files -> INFO, not OK"; else fail "C106 corrupt index -> $out"; fi
rm -rf "$t"

c11819_wrap() {
    local wd="$1" lg="$2" prog real; shift 2
    mkdir -p "$wd"; : > "$lg"
    for prog in "$@"; do
        real="$(command -v "$prog" 2>/dev/null)" || continue
        printf '#!%s\nprintf "%%s\\n" %s >> "%s"\nexec %s "$@"\n' "$BASH" "$prog" "$lg" "$real" > "$wd/$prog"
        chmod +x "$wd/$prog"
    done
}
c11819_n() { grep -c "^$2\$" "$1" || true; }
c11819_proc() {
    local root="$1" i
    mkdir -p "$root/self"; ln -sfn "$root" "$root/self/cwd"
    for i in $(seq 1 "$2"); do
        mkdir -p "$root/$((8000 + i))"
        printf 'bash\n' > "$root/$((8000 + i))/comm"
        printf '%s (bash) S 1 1 1 0 -1\n' "$((8000 + i))" > "$root/$((8000 + i))/stat"
        printf 'bash\0' > "$root/$((8000 + i))/cmdline"
        : > "$root/$((8000 + i))/environ"
    done
}

echo "== site 1: the C29 process table gives the same rows =="
t="$(mktemp -d -t himmel-doctor-c29t.XXXXXX)" || { fail "11819 site 1: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
c29_mkproc "$t/proc" 7001 "w9001-root" claude 'CLAUDE_CODE_CHILD_SESSION=1'
c29_mkproc "$t/proc" 7002 "w9002-child" claude 'CLAUDE_CODE_CHILD_SESSION=1'
c29_mkproc "$t/proc" 7003 "x" 'we) ird'
c29_mkproc "$t/proc" 7004 "w9004-behind-odd-parent" claude 'CLAUDE_CODE_CHILD_SESSION=1'
c29_mkproc "$t/proc" 7005 "w9005-newline-name" claude 'CLAUDE_CODE_CHILD_SESSION=1'
printf '7001 (claude) S 1 7001 7001 0\n' > "$t/proc/7001/stat"
printf '7002 (claude) S 7001 7001 7001 0\n' > "$t/proc/7002/stat"
printf '7003 (we) ird) S 1 7003 7003 0\n' > "$t/proc/7003/stat"
printf '7004 (claude) S 7003 7003 7003 0\n' > "$t/proc/7004/stat"
printf '7005 (cl\nde) S 1 7005 7005 0\n' > "$t/proc/7005/stat"
out="$(RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/proc" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color 2>&1)"
rows="$(printf '%s\n' "$out" | grep -F '· pid 700')"
if grepq "$out" 'WARN C29-child-session: 3 running claude' && [ "$rows" = "       · pid 7001 (w9001-root)
       · pid 7004 (w9004-behind-odd-parent)
       · pid 7005 (w9005-newline-name)" ]; then
    pass "11819 site 1: only the three root claudes are reported, a comm with ') ' or a newline in it parsed"
else
    fail "11819 site 1 rows -> $(printf '%s' "$out" | grep -A3 C29)"
fi
rm -rf "$t"

echo "== site 1: a bigger process table starts no more programs =="
t="$(mktemp -d -t himmel-doctor-c29n.XXXXXX)" || { fail "11819 site 1 count: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
c11819_wrap "$t/w" "$t/starts" cat readlink grep find sort
c11819_proc "$t/p3" 3; c11819_proc "$t/p40" 40
PATH="$t/w:$PATH" RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/p3" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color >"$t/o3" 2>&1
c3="$(c11819_n "$t/starts" cat)"; : > "$t/starts"
PATH="$t/w:$PATH" RESOLVE_NODE_PROBE_DIRS="$FAKENODE" HIMMEL_DOCTOR_PROC="$t/p40" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C29 --no-color >"$t/o40" 2>&1
c40="$(c11819_n "$t/starts" cat)"
if ! grepq "$(cat "$t/o3")" -F 'C29-child-session: no claude child-session launchers' || ! grepq "$(cat "$t/o40")" -F 'C29-child-session: no claude child-session launchers'; then
    fail "11819 site 1: the C29 check did not run to its clean line"
elif [ "$c3" -eq "$c40" ]; then
    pass "11819 site 1: cat starts are $c3 for 3 processes and $c40 for 40"
else
    fail "11819 site 1: cat starts grow with the process table: 3 processes $c3, 40 processes $c40"
fi
rm -rf "$t"

echo "== C126: the worktree ceiling and the live count =="
t="$(mktemp -d -t himmel-doctor-c126.XXXXXX)" || exit 1; mkdir -p "$t/cfg" "$t/bin"
c126_git="$(command -v git)"
cat > "$t/bin/git" <<SHIM
#!/bin/sh
case " \$* " in
    *" worktree list "*) printf 'worktree /x/main\0\0worktree /x/.claude/worktrees/a\0\0worktree /x/.claude/worktrees/b\0\0worktree /x/.claude/worktrees/c\0\0'; exit 0 ;;
esac
exec "$c126_git" "\$@"
SHIM
chmod +x "$t/bin/git"
c126_run() { printf '{"policy":{"HIMMEL_WORKTREE_CEILING":%s,"HIMMEL_WORKTREE_ALARM":%s,"workflowGuards":{"worktree_ceiling":%s}}}\n' "$1" "$2" "${3:-true}" > "$t/cfg/config.json"; PATH="$t/bin:$PATH" HOME="$t/home" HIMMEL_CONFIG_DIR="$t/cfg" bash "$DOC" --root "$REPO_ROOT" --no-color --only C126 2>&1; }
out="$(c126_run 4 4)"
if grepq "$out" -F "OK   C126-worktree-ceiling" && grepq "$out" -F "3 live worktrees (alarm 4, ceiling 4)"; then pass "C126 one under the alarm and the ceiling -> OK naming the live count, alarm and ceiling"; else fail "C126 healthy -> $(printf '%s' "$out" | head -4)"; fi
out="$(c126_run 4 3)"
if grepq "$out" -F "WARN C126-worktree-ceiling" && grepq "$out" -F "3 live worktrees, past the alarm 3 (ceiling 4)"; then pass "C126 exactly at the alarm -> WARN"; else fail "C126 alarm -> $(printf '%s' "$out" | head -4)"; fi
out="$(c126_run 3 3)"
if grepq "$out" -F "WARN C126-worktree-ceiling" && grepq "$out" -F "3 live worktrees, ceiling 3 (alarm 3): every worktree launch" && grepq "$out" -F 'HIMMEL_WORKTREE_CEILING'; then pass "C126 exactly at the ceiling -> WARN naming the key to raise"; else fail "C126 ceiling -> $(printf '%s' "$out" | head -4)"; fi
out="$(c126_run 3 3 false)"
if grepq "$out" -F "OK   C126-worktree-ceiling" && grepq "$out" -F "ceiling enforcement is off" && ! grepq "$out" -F "WARN C126"; then pass "C126 guard off -> OK advisory, no refusal warning"; else fail "C126 off -> $(printf '%s' "$out" | head -4)"; fi
rm -rf "$t"

echo "== C127: pin-check row (SKIP without a key; exit 0 OK; 1 and 3 WARN; anything else FAIL; bounded) =="
t="$(mktemp -d -t himmel-doctor-c127.XXXXXX)" || exit 1; mkdir -p "$t/rel/R1" "$t/keys" "$t/home" "$t/claude"
printf '{"name":"R1"}\n' > "$t/rel/R1/release.json"
cat > "$t/probe" <<'PROBE'
#!/usr/bin/env bash
[ -z "${C127_SLEEP:-}" ] || sleep "$C127_SLEEP"
printf 'PIN O-R1-0001 %s\n' "${C127_LINE:-ok archive+live}"
exit "${C127_RC:-0}"
PROBE
c127_run() { HIMMEL_DOCTOR_PIN_CHECK_PROBE="$t/probe" HIMMEL_RELEASE_STATE_DIR="$t/rel" HIMMEL_RELEASE_KEY_DIR="$t/keys" HIMMEL_DOCTOR_PIN_CHECK_DEADLINE="${C127_DEADLINE:-20}" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --root "$REPO_ROOT" --only C127 --no-color 2>&1; }
out="$(c127_run)"
if grepq "$out" -F 'INFO C127-pin-check' && grepq "$out" -F 'SKIP' && grepq "$out" -F 'R1 (no release key)' && ! grepq "$out" -F 'OK   C127'; then pass "C127 no release key -> explicit SKIP naming the release"; else fail "C127 no key -> $(printf '%s' "$out" | head -4)"; fi
: > "$t/keys/R1.key"
out="$(c127_run)"
if grepq "$out" -F 'OK   C127-pin-check'; then pass "C127 key present, rc 0 -> OK"; else fail "C127 rc 0 -> $(printf '%s' "$out" | head -4)"; fi
out="$(C127_RC=1 C127_LINE='DRIFT live file was rewritten' c127_run)"
if grepq "$out" -F 'WARN C127-pin-check' && grepq "$out" -F 'unresolved pins' && grepq "$out" -F 'DRIFT'; then pass "C127 rc 1 -> WARN naming the unresolved pins"; else fail "C127 rc 1 -> $(printf '%s' "$out" | head -4)"; fi
out="$(C127_RC=3 c127_run)"
if grepq "$out" -F 'WARN C127-pin-check' && grepq "$out" -F 'ledger is unreadable'; then pass "C127 rc 3 -> WARN"; else fail "C127 rc 3 -> $(printf '%s' "$out" | head -4)"; fi
for c127_rc in 2 5 127; do
    out="$(C127_RC=$c127_rc c127_run)"
    if grepq "$out" -F 'FAIL C127-pin-check' && grepq "$out" -F "exited $c127_rc"; then pass "C127 rc $c127_rc -> FAIL"; else fail "C127 rc $c127_rc -> $(printf '%s' "$out" | head -4)"; fi
done
mkdir -p "$t/rel/R2"; printf '{"name":"R2"}\n' > "$t/rel/R2/release.json"
out="$(c127_run)"
if grepq "$out" -F 'OK   C127-pin-check' && grepq "$out" -F 'not checked, SKIP: R2 (no release key)'; then pass "C127 one release checked, one without a key -> OK that names the unchecked release"; else fail "C127 partial skip -> $(printf '%s' "$out" | head -4)"; fi
: > "$t/keys/R2.key"
cat > "$t/probe2" <<'PROBE'
#!/usr/bin/env bash
case "$1" in R1) exit 1 ;; *) exit 2 ;; esac
PROBE
out="$(HIMMEL_DOCTOR_PIN_CHECK_PROBE="$t/probe2" HIMMEL_RELEASE_STATE_DIR="$t/rel" HIMMEL_RELEASE_KEY_DIR="$t/keys" CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --root "$REPO_ROOT" --only C127 --no-color 2>&1)"
if grepq "$out" -F 'FAIL C127-pin-check' && grepq "$out" -F 'R2 pin-check exited 2' && ! grepq "$out" -F ': ; '; then pass "C127 a WARN release and a FAIL release -> FAIL without a stray separator"; else fail "C127 mixed -> $(printf '%s' "$out" | head -4)"; fi
rm -f "$t/keys/R2.key" "$t/rel/R2/release.json"
out="$(C127_SLEEP=30 C127_DEADLINE=1 c127_run)"
if grepq "$out" -F 'FAIL C127-pin-check' && grepq "$out" -F '1s deadline'; then pass "C127 a pin-check past its deadline -> FAIL, bounded"; else fail "C127 deadline -> $(printf '%s' "$out" | head -4)"; fi
rm -rf "$t"

echo "== C128: the 24-hour agent fault count =="
t="$(mktemp -d -t himmel-doctor-c128.XXXXXX)" || exit 1; mkdir -p "$t/home"
c128_now=1800000000
c128_row() { printf '{"ts":%s,"v":1,"kind":"%s","surface":"s","summary":"x"}\n' "$1" "$2"; }
c128_run() { HIMMEL_AGENT_FAULTS_FILE="$t/faults.jsonl" HIMMEL_FAULT_NOW="$c128_now" HOME="$t/home" bash "$DOC" --root "$REPO_ROOT" --only C128 --no-color 2>&1; }
out="$(c128_run)"
if grepq "$out" -F 'OK   C128-agent-faults' && grepq "$out" -F 'no agent faults'; then pass "C128 no fault file -> OK"; else fail "C128 no file -> $(printf '%s' "$out" | head -4)"; fi
{ c128_row $((c128_now - 100)) env; c128_row $((c128_now - 200)) env; c128_row $((c128_now - 300)) credential; c128_row $((c128_now - 90000)) guard-fp; } > "$t/faults.jsonl"
out="$(c128_run)"
if grepq "$out" -F 'INFO C128-agent-faults' && grepq "$out" -F '3 agent fault(s) in the last 24 hours (env=2, credential=1)' && grepq "$out" -F 'bash scripts/handover/report-fault.sh --count' && ! grepq "$out" -F 'chief-kit/report-fault.sh' && ! grepq "$out" -F 'guard-fp'; then pass "C128 recent rows -> INFO naming the non-zero kinds, a row older than 24h left out"; else fail "C128 recent -> $(printf '%s' "$out" | head -4)"; fi
{ c128_row "$c128_now" hook-crash; c128_row "$c128_now" hook-timeout; c128_row "$c128_now" env; c128_row $((c128_now - 90000)) hook-timeout; } > "$t/faults.jsonl"
out="$(c128_run)"
if grepq "$out" -F 'INFO C128-agent-faults' && grepq "$out" -F 'hook-crash=1, hook-timeout=1'; then pass "C128 two recent hook failures are counted without warning"; else fail "C128 below threshold -> $out"; fi
c128_row "$c128_now" hook-crash >> "$t/faults.jsonl"
out="$(c128_run)"
if grepq "$out" -F 'WARN C128-agent-faults' && grepq "$out" -F '3 hook crashes or timeouts' && grepq "$out" -F 'hook-crash=2, hook-timeout=1'; then pass "C128 third recent hook failure warns"; else fail "C128 threshold -> $out"; fi
c128_row $((c128_now - 90000)) env > "$t/faults.jsonl"
out="$(c128_run)"
if grepq "$out" -F 'OK   C128-agent-faults'; then pass "C128 only rows older than 24h -> OK"; else fail "C128 old rows -> $(printf '%s' "$out" | head -4)"; fi
c128_row $((c128_now - 100)) env > "$t/faults.jsonl"; chmod 000 "$t/faults.jsonl"
if [ -r "$t/faults.jsonl" ]; then
    echo "  SKIP  C128 an unreadable fault file: mode 000 still reads here (e.g. as root)"
else
    out="$(c128_run)"
    if grepq "$out" -F 'INFO C128-agent-faults' && grepq "$out" -F 'could not be read' && grepq "$out" -F 'bash scripts/handover/report-fault.sh --count' && ! grepq "$out" -F 'chief-kit/report-fault.sh'; then pass "C128 an unreadable fault file -> INFO, never an all-clear"; else fail "C128 unreadable -> $(printf '%s' "$out" | head -4)"; fi
fi
chmod 600 "$t/faults.jsonl"
rm -rf "$t"

echo "== C129: a periodic state store past its limit, or whose writer failed, is a FAIL =="
t="$(mktemp -d -t himmel-doctor-c129.XXXXXX)" || exit 1; mkdir -p "$t/home/st" "$t/health"
echo '{}' > "$t/home/st/fresh.json"; echo '{}' > "$t/home/st/old.json"; old_stamp="$(date -d "@$(($(date +%s) - 7200))" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$(($(date +%s) - 7200))" +%Y%m%d%H%M.%S)" # gnu-ok: BSD date -r is the fallback
touch -t "$old_stamp" "$t/home/st/old.json"
printf 'fresh\tactive\t600\t3600\t~/st/fresh.json\tfresh\tw\t-\to\n' > "$t/fresh.tsv"
printf 'fresh\tactive\t600\t3600\t~/st/fresh.json\tfresh\tw\t-\to\nold\tactive\t600\t3600\t~/st/old.json\told\tw\t-\to\n' > "$t/both.tsv"
export HIMMEL_STATE_HEALTH_ALLOW_DIR="$t"
c129_run() { HIMMEL_STATE_HEALTH_REGISTRY="$1" HIMMEL_STATE_HEALTH_DIR="$t/health" HOME="$t/home" bash "$DOC" --root "$REPO_ROOT" --only C129 --no-color 2>&1; }
out="$(c129_run "$t/fresh.tsv")"
if grepq "$out" -F 'OK   C129-state-health' && ! grepq "$out" -F 'FAIL C129'; then pass "C129 a fresh store -> OK, quiet"; else fail "C129 fresh -> $(printf '%s' "$out" | head -4)"; fi
out="$(HIMMEL_STATE_HEALTH_REGISTRY="$t/both.tsv" HIMMEL_STATE_HEALTH_DIR="$t/health" HOME="$t/home" bash "$DOC" --root "$REPO_ROOT" --only C129 --json --no-color 2>&1)"
if [ "$(printf '%s\n' "$out" | grep '^{' | jq -r 'select(.id | startswith("C129-")) | .scope' 2>/dev/null)" = shared ]; then pass "C129 is a shared check"; else fail "C129 --json scope -> $(printf '%s' "$out" | head -3)"; fi
mkdir -p "$t/elsewhere"
out="$(HIMMEL_STATE_HEALTH_ALLOW_DIR="$t/elsewhere" c129_run "$t/both.tsv")"
if grepq "$out" -F 'FAIL C129-state-health' && grepq "$out" -F 'registry could not be read'; then pass "C129 a registry the library refuses -> FAIL, never a quiet OK"; else fail "C129 refused registry -> $(printf '%s' "$out" | head -4)"; fi
if [ "$(id -u)" -ne 0 ]; then
    cp "$t/both.tsv" "$t/locked.tsv"; chmod 000 "$t/locked.tsv"
    out="$(c129_run "$t/locked.tsv")"
    if grepq "$out" -F 'FAIL C129-state-health' && grepq "$out" -F 'registry could not be read'; then pass "C129 an unreadable registry -> FAIL, never INFO"; else fail "C129 unreadable registry -> $(printf '%s' "$out" | head -4)"; fi
else
    echo "  SKIP  C129 unreadable registry: root reads a mode 000 file"
fi
out="$(c129_run "$t/absent.tsv")"
if grepq "$out" -F 'INFO C129-state-health' && ! grepq "$out" -F 'FAIL C129'; then pass "C129 a registry that does not exist -> INFO"; else fail "C129 absent registry -> $(printf '%s' "$out" | head -4)"; fi
out="$(c129_run "$t/both.tsv")"
if grepq "$out" -F 'FAIL C129-state-health' && grepq "$out" -F 'old stale 120m over the limit of 60m' && grepq "$out" -F 'bash scripts/handover/station-sync.sh' && ! grepq "$out" -F 'chief-kit/station-sync.sh' && ! grepq "$out" -F 'WARN C129'; then pass "C129 a store two hours old past a one hour limit -> FAIL (critical), never WARN"; else fail "C129 stale -> $(printf '%s' "$out" | head -4)"; fi
HIMMEL_STATE_HEALTH_REGISTRY="$t/both.tsv" HIMMEL_STATE_HEALTH_DIR="$t/health" HOME="$t/home" bash "$DOC" --root "$REPO_ROOT" --only C129 --no-color >/dev/null 2>&1; c129_rc=$?
if [ "$c129_rc" -eq 1 ]; then pass "C129 a stale store makes the doctor exit 1"; else fail "C129 stale exit -> $c129_rc"; fi
printf '{"id":"fresh","last_rc":124,"last_ts":1,"last_ok_ts":1,"consecutive_skips":0,"note":""}\n' > "$t/health/fresh.json"
out="$(c129_run "$t/fresh.tsv")"
if grepq "$out" -F 'FAIL C129-state-health' && grepq "$out" -F 'fresh last_rc=124'; then pass "C129 a writer whose last run failed -> FAIL"; else fail "C129 last_rc -> $(printf '%s' "$out" | head -4)"; fi
printf '{"id":"fresh","last_rc":0,"last_ts":1,"last_ok_ts":1,"consecutive_skips":3,"note":""}\n' > "$t/health/fresh.json"
out="$(c129_run "$t/fresh.tsv")"
if grepq "$out" -F 'WARN C129-state-health' && grepq "$out" -F 'fresh skipped_x3'; then pass "C129 three skips in a row -> WARN"; else fail "C129 skips -> $(printf '%s' "$out" | head -4)"; fi
c129_setup_fail() { echo "FAIL: C129 fixture setup failed at line $1"; exit 1; }
mkdir -p "$t/healroot/scripts" || c129_setup_fail "$LINENO"
rm -f "$t/health/fresh.json"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nn=$(date +%%s)\nprintf '"'"'{"id":"old","last_rc":0,"last_ts":%%s,"last_ok_ts":%%s,"consecutive_skips":0,"note":""}\\n'"'"' "$n" "$n" > "%s/health/old.json"\n' "$t" > "$t/healroot/scripts/heal-old.sh" || c129_setup_fail "$LINENO"
printf '#!/usr/bin/env bash\nexit 0\n' > "$t/healroot/scripts/heal-nothing.sh" || c129_setup_fail "$LINENO"
printf 'old\tactive\t600\t3600\t~/st/old.json\told\tw\tbash scripts/heal-old.sh\to\n' > "$t/heal.tsv" || c129_setup_fail "$LINENO"
printf 'old\tactive\t600\t3600\t~/st/old.json\told\tw\tbash scripts/heal-nothing.sh\to\n' > "$t/noheal.tsv" || c129_setup_fail "$LINENO"
printf 'old\tactive\t600\t3600\t~/st/old.json\told\tw\trm -f scripts/heal-old.sh\to\n' > "$t/badheal.tsv" || c129_setup_fail "$LINENO"
c129_fix() { HIMMEL_STATE_HEALTH_HEAL_ROOT="$t/healroot" HIMMEL_STATE_HEALTH_REGISTRY="$1" HIMMEL_STATE_HEALTH_DIR="$t/health" HOME="$t/home" bash "$DOC" --root "$REPO_ROOT" --only C129 --fix --no-color 2>&1; }
out="$(c129_run "$t/heal.tsv")"
if grepq "$out" -F 'FAIL C129-state-health' && [ ! -e "$t/health/old.json" ]; then pass "C129 without --fix no heal runs"; else fail "C129 no-fix -> $(printf '%s' "$out" | head -4)"; fi
out="$(c129_fix "$t/heal.tsv")"
if grepq "$out" -F 'healing old with: bash scripts/heal-old.sh' && grepq "$out" -F 'OK   C129-state-health' && ! grepq "$out" -F 'FAIL C129'; then pass "C129 --fix runs a failing row's heal command and the store reads OK"; else fail "C129 --fix -> $(printf '%s' "$out" | head -5)"; fi
rm -f "$t/health/old.json"
out="$(c129_fix "$t/noheal.tsv")"
if grepq "$out" -F 'FAIL C129-state-health'; then pass "C129 --fix whose heal changes nothing -> still FAIL"; else fail "C129 --fix no effect -> $(printf '%s' "$out" | head -5)"; fi
out="$(c129_fix "$t/badheal.tsv")"
if grepq "$out" -F 'refusing the heal for old' && grepq "$out" -F 'FAIL C129-state-health' && [ -e "$t/healroot/scripts/heal-old.sh" ]; then pass "C129 --fix refuses a heal that is not a 'bash scripts/' command"; else fail "C129 --fix bad heal -> $(printf '%s' "$out" | head -5)"; fi
printf '#!/usr/bin/env bash\n: > "%s/escaped"\n' "$t" > "$t/healroot/escape.sh" || c129_setup_fail "$LINENO"
printf 'old\tactive\t600\t3600\t~/st/old.json\told\tw\tbash scripts/../escape.sh\to\n' > "$t/dotdot.tsv" || c129_setup_fail "$LINENO"
out="$(c129_fix "$t/dotdot.tsv")"
if grepq "$out" -F 'refusing the heal for old' && [ ! -e "$t/escaped" ]; then pass "C129 --fix refuses a heal script path that climbs out of scripts/"; else fail "C129 --fix dotdot heal -> $(printf '%s' "$out" | head -5)"; fi
printf '#!/usr/bin/env bash\n: > "%s/escaped-link"\n' "$t" > "$t/outside.sh" || c129_setup_fail "$LINENO"
ln -s "$t/outside.sh" "$t/healroot/scripts/link-out.sh" || c129_setup_fail "$LINENO"
printf 'old\tactive\t600\t3600\t~/st/old.json\told\tw\tbash scripts/link-out.sh\to\n' > "$t/linkout.tsv" || c129_setup_fail "$LINENO"
out="$(c129_fix "$t/linkout.tsv")"
if [ -L "$t/healroot/scripts/link-out.sh" ] && [ -s "$t/healroot/scripts/link-out.sh" ] && grepq "$out" -F 'refusing the heal for old' && [ ! -e "$t/escaped-link" ]; then pass "C129 --fix refuses a heal script that is a symlink out of scripts/"; else fail "C129 --fix symlink heal -> $(printf '%s' "$out" | head -5)"; fi
mkdir -p "$t/away/sub" || c129_setup_fail "$LINENO"
printf '#!/usr/bin/env bash\n: > "%s/escaped-dotdot"\n' "$t" > "$t/away/evil.sh" || c129_setup_fail "$LINENO"
printf '#!/usr/bin/env bash\nexit 0\n' > "$t/healroot/scripts/evil.sh" || c129_setup_fail "$LINENO"
ln -s "$t/away/sub" "$t/healroot/scripts/dirlink" || c129_setup_fail "$LINENO"
ln -s dirlink/../evil.sh "$t/healroot/scripts/link-dd.sh" || c129_setup_fail "$LINENO"
printf 'old\tactive\t600\t3600\t~/st/old.json\told\tw\tbash scripts/link-dd.sh\to\n' > "$t/linkdd.tsv" || c129_setup_fail "$LINENO"
out="$(c129_fix "$t/linkdd.tsv")"
if [ -L "$t/healroot/scripts/link-dd.sh" ] && [ -s "$t/healroot/scripts/link-dd.sh" ] && grepq "$out" -F 'refusing the heal for old' && [ ! -e "$t/escaped-dotdot" ]; then pass "C129 --fix resolves '..' after a symlinked dir the way the kernel does"; else fail "C129 --fix dotdot-through-symlink heal -> $(printf '%s' "$out" | head -5)"; fi
ln -s heal-old.sh "$t/healroot/scripts/link-in.sh" || c129_setup_fail "$LINENO"
printf 'old\tactive\t600\t3600\t~/st/old.json\told\tw\tbash scripts/link-in.sh\to\n' > "$t/linkin.tsv" || c129_setup_fail "$LINENO"
rm -f "$t/health/old.json"
out="$(c129_fix "$t/linkin.tsv")"
if grepq "$out" -F 'healing old with: bash scripts/link-in.sh' && [ -e "$t/health/old.json" ]; then pass "C129 --fix still runs a heal that is a symlink inside scripts/"; else fail "C129 --fix inner symlink heal -> $(printf '%s' "$out" | head -5)"; fi
rm -f "$t/health/old.json"
if [ "$(id -u)" -ne 0 ]; then
    printf '#!/usr/bin/env bash\nchmod 000 "%s/lockme.tsv"\n' "$t" > "$t/healroot/scripts/heal-lock.sh"
    printf 'old\tactive\t600\t3600\t~/st/old.json\told\tw\tbash scripts/heal-lock.sh\to\n' > "$t/lockme.tsv"
    out="$(c129_fix "$t/lockme.tsv")"
    if grepq "$out" -F 'FAIL C129-state-health' && grepq "$out" -F 'could not be read' && ! grepq "$out" -F 'OK   C129'; then pass "C129 --fix whose heal leaves the registry unreadable -> FAIL, never OK"; else fail "C129 --fix unreadable after heal -> $(printf '%s' "$out" | head -5)"; fi
else
    echo "  SKIP  C129 --fix unreadable after heal: root reads a mode 000 file"
fi
rm -rf "$t"

if [ "$(uname -s)" != Linux ] || ! find /dev/null -maxdepth 0 -printf '' >/dev/null 2>&1; then
    if [ "$(uname -s)" = Linux ]; then fail "11819 site 2: this Linux host's find has no -printf, which the C25 scan needs"; else echo "  SKIP  11819 site 2: the C25 cwd add-on reads procfs, which is Linux-only"; fi
    if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; else echo "$failures FAILURE(S)"; exit 1; fi
fi
echo "== site 2: the C25 cwd add-on gives the same rows =="
t="$(mktemp -d -t himmel-doctor-c25n.XXXXXX)" || { fail "11819 site 2: mktemp -d failed"; exit 1; }
write_settings "$t/claude" "$WRAPPER"
c11819_proc "$t/proc" 3
for pid in 99 100 101 102; do mkdir -p "$t/proc/$pid"; done
ln -s /home/x/.claude/projects/s9/work "$t/proc/99/cwd"
ln -s /home/x/.claude-glm/projects/s1/work "$t/proc/100/cwd"
ln -s /home/x/plain/dir "$t/proc/101/cwd"
ln -s /home/x/.claude/projects/s2/work "$t/proc/102/cwd"
cat > "$t/ps-table" <<'PS'
99|9001|sleep 60
100|9002|sleep 60
101|9003|sleep 60
102|1|sleep 60
PS
printf '#!/bin/sh\ncat "%s"\n' "$t/ps-table" > "$t/shim"; chmod +x "$t/shim"
run25() { PATH="${1:-$PATH}" RESOLVE_NODE_PROBE_DIRS="$FAKENODE" DOCTOR_ORPHAN_SCAN_SKIP=0 DOCTOR_ORPHAN_SCAN_SHIM="$t/shim" \
    HIMMEL_DOCTOR_PROC="$t/proc" DOCTOR_WORKTREE_ROOT="$C14_WT_ROOT" DOCTOR_MCP_PLUGINS_GLOB="$t/none/*.mcp.json" \
    CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --only C25 --no-color 2>&1; }
out="$(run25)"
want25='· pid 99 (parent pid 9001 is dead): (cwd) /home/x/.claude/projects/s9/work       · pid 102 (parent pid 1 is dead): (cwd) /home/x/.claude/projects/s2/work       · pid 100 (parent pid 9002 is dead): (cwd) /home/x/.claude-glm/projects/s1/work'
if grepq "$out" 'WARN C25-orphans: 3 orphaned' && grepq "$out" -F "$want25"; then
    pass "11819 site 2: the three scratchpad holders are reported in the old order"
else
    fail "11819 site 2 rows -> $(printf '%s' "$out" | grep -A5 C25)"
fi

echo "== site 2: a bigger process table starts no more programs =="
c11819_wrap "$t/w" "$t/starts" readlink grep find sort
run25 "$t/w:$PATH" >/dev/null
r3="$(c11819_n "$t/starts" readlink)"; g3="$(c11819_n "$t/starts" grep)"; : > "$t/starts"
c11819_proc "$t/proc" 60
run25 "$t/w:$PATH" >/dev/null
r60="$(c11819_n "$t/starts" readlink)"; g60="$(c11819_n "$t/starts" grep)"
if [ "$r3" -eq "$r60" ] && [ "$g3" -eq "$g60" ]; then
    pass "11819 site 2: readlink starts $r3, grep starts $g3 for 7 and for 64 processes"
else
    fail "11819 site 2: starts grow with the process table: readlink $r3 then $r60, grep $g3 then $g60"
fi
rm -rf "$t"

echo "== C79: a version-behind @himmel plugin warns, in user and in live project scopes =="
t="$(mktemp -d -t c79.XXXXXX)" || { echo "FAIL: mktemp -d failed"; exit 1; }
mkdir -p "$t/root/marketplace/.claude-plugin" "$t/root/marketplace/plugins/pp/.claude-plugin" "$t/claude/plugins" "$t/proj" "$t/home"
echo '{ "plugins": [ { "name": "pp", "source": "plugins/pp" } ] }' > "$t/root/marketplace/.claude-plugin/marketplace.json"
echo '{ "name": "pp", "version": "1.1.0" }' > "$t/root/marketplace/plugins/pp/.claude-plugin/plugin.json"
echo '{ "enabledPlugins": { "pp@himmel": true } }' > "$t/claude/settings.json"
for v in 1.0.0 1.1.0; do mkdir -p "$t/cache/$v/.claude-plugin"; echo "{ \"name\": \"pp\", \"version\": \"$v\" }" > "$t/cache/$v/.claude-plugin/plugin.json"; done
cp "$t/root/marketplace/plugins/pp/.claude-plugin/plugin.json" "$t/cache/1.1.0/.claude-plugin/plugin.json"
c79_run() { CLAUDE_DIR="$t/claude" HOME="$t/home" bash "$DOC" --root "$t/root" --only C79 --no-color 2>&1; }
c79_installed() { printf '{ "version": 2, "plugins": { "pp@himmel": [ %s ] } }\n' "$1" > "$t/claude/plugins/installed_plugins.json"; }
c79_installed "{ \"scope\": \"user\", \"projectPath\": null, \"installPath\": \"$t/cache/1.0.0\", \"version\": \"1.0.0\" }"
out="$(c79_run)"
if grepq "$out" 'WARN C79-plugin-cache-drift' && grepq "$out" -F 'pp@himmel 1.0.0 (checkout 1.1.0, user)'; then pass "C79 a user-scope plugin behind the checkout -> WARN naming both versions"; else fail "C79 user behind -> $(printf '%s' "$out" | grep C79)"; fi
c79_installed "{ \"scope\": \"user\", \"projectPath\": null, \"installPath\": \"$t/cache/1.1.0\", \"version\": \"1.1.0\" }, { \"scope\": \"project\", \"projectPath\": \"$t/proj\", \"installPath\": \"$t/cache/1.0.0\", \"version\": \"1.0.0\" }"
out="$(c79_run)"
if grepq "$out" 'WARN C79-plugin-cache-drift' && grepq "$out" -F "(checkout 1.1.0, project $t/proj)" && ! grepq "$out" 'OK   C79'; then pass "C79 a live project-scope pin behind the checkout -> WARN naming the project"; else fail "C79 project behind -> $(printf '%s' "$out" | grep C79)"; fi
c79_installed "{ \"scope\": \"user\", \"projectPath\": null, \"installPath\": \"$t/cache/1.1.0\", \"version\": \"1.1.0\" }, { \"scope\": \"project\", \"projectPath\": \"$t/gone\", \"installPath\": \"$t/cache/1.0.0\", \"version\": \"1.0.0\" }"
out="$(c79_run)"
if grepq "$out" 'OK   C79-plugin-cache-drift' && ! grepq "$out" 'WARN C79'; then pass "C79 current user pin + a project pin whose project is gone -> OK"; else fail "C79 current -> $(printf '%s' "$out" | grep C79)"; fi
rm -rf "$t"

echo "== C130: built trees, user services, himmelctl launcher, station-sync.state =="
t="$(mktemp -d -t c130.XXXXXX)" || { echo "FAIL: mktemp -d failed"; exit 1; }
mkdir -p "$t/root/scripts/jira/src" "$t/root/scripts/jira/dist" "$t/home/.config/systemd/user" "$t/bin" "$t/claude" "$t/ctl"
c130_run() { env HIMMEL_DOCTOR_FRESHNESS_SKIP=0 HIMMEL_DOCTOR_STATION_SYNC_MAX_AGE=172800 CLAUDE_DIR="$t/claude" HOME="$t/home" XDG_CONFIG_HOME="$t/home/.config" HIMMEL_DOCTOR_SYSTEMCTL="$t/bin/systemctl" HIMMELCTL_BIN_DIR="$t/ctl" SS_STATE="$t/home/ss.state" "$@" bash "$DOC" --root "$t/root" --only C130 --no-color 2>&1; }
printf '%s\n' '#!/bin/sh' 'exit 3' > "$t/bin/systemctl"; chmod +x "$t/bin/systemctl"
rm -rf "$t/root/scripts/jira"
out="$(c130_run)"
if ! grepq "$out" -E '^(OK  |WARN|FAIL|INFO)'; then pass "C130 nothing installed -> no row, no WARN or FAIL"; else fail "C130 empty -> $out"; fi
mkdir -p "$t/root/scripts/jira/src" "$t/root/scripts/jira/dist"
echo 'x' > "$t/root/scripts/jira/src/a.ts"; echo 'y' > "$t/root/scripts/jira/dist/index.js"
touch -t 202601010000 "$t/root/scripts/jira/dist/index.js"; touch -t 202602010000 "$t/root/scripts/jira/src/a.ts"
out="$(c130_run)"
if grepq "$out" 'WARN C130-dist: built output' && grepq "$out" -F 'scripts/jira/dist is older than scripts/jira/src/a.ts'; then pass "C130 dist older than its source -> WARN naming both"; else fail "C130 stale dist -> $(printf '%s' "$out" | grep C130)"; fi
touch -t 202603010000 "$t/root/scripts/jira/dist/index.js"
out="$(c130_run)"
if grepq "$out" 'OK   C130-freshness: [0-9]* installed component' && ! grepq "$out" 'WARN C130'; then pass "C130 rebuilt dist -> OK"; else fail "C130 fresh dist -> $(printf '%s' "$out" | grep C130)"; fi
mv "$t/root/scripts/jira/dist/index.js" "$t/idx.js"
out="$(c130_run)"
if grepq "$out" -F 'scripts/jira/dist is empty (a failed build)'; then pass "C130 an empty dist left by a failed build -> WARN, not OK"; else fail "C130 empty dist -> $out"; fi
mv "$t/idx.js" "$t/root/scripts/jira/dist/index.js"
mkdir -p "$t/sp ace/scripts/jira/src" "$t/sp ace/scripts/jira/dist"
echo x > "$t/sp ace/scripts/jira/src/a.ts"; echo y > "$t/sp ace/scripts/jira/dist/index.js"
touch -t 202601010000 "$t/sp ace/scripts/jira/dist/index.js"; touch -t 202602010000 "$t/sp ace/scripts/jira/src/a.ts"
out="$(env HIMMEL_DOCTOR_FRESHNESS_SKIP=0 CLAUDE_DIR="$t/claude" HOME="$t/home" XDG_CONFIG_HOME="$t/home/.config" HIMMEL_DOCTOR_SYSTEMCTL="$t/bin/systemctl" HIMMELCTL_BIN_DIR="$t/ctl" SS_STATE="$t/home/ss.state" bash "$DOC" --root "$t/sp ace" --only C130 --no-color 2>&1)"
if grepq "$out" 'WARN C130-dist' && grepq "$out" -F 'older than scripts/jira/src/a.ts'; then pass "C130 a checkout path with a space still finds the stale dist"; else fail "C130 spaced root -> $out"; fi
mkdir -p "$t/root/scripts/config-ui/agui-web/src" "$t/root/scripts/config-ui/agui-web/dist"
echo a > "$t/root/scripts/config-ui/agui-web/src/m.tsx"; echo b > "$t/root/scripts/config-ui/agui-web/dist/app.js"
touch -t 202601010000 "$t/root/scripts/config-ui/agui-web/dist/app.js"; touch -t 202602010000 "$t/root/scripts/config-ui/agui-web/src/m.tsx"
out="$(c130_run)"
if grepq "$out" -F 'scripts/config-ui/agui-web/dist is older than'; then pass "C130 the agui-web dist is checked too"; else fail "C130 agui-web -> $(printf '%s' "$out" | grep C130)"; fi
rm -rf "$t/root/scripts/config-ui" "$t/root/scripts/jira"
# shellcheck disable=SC2016
printf '%s\n' '#!/bin/sh' 'case "$2" in is-active) echo active ;; show) echo 4242 ;; esac' > "$t/bin/systemctl"; chmod +x "$t/bin/systemctl"
mkdir -p "$t/proc/4242"
printf '%s\n' '[Service]' "ExecStart=\"/bin/sh\" \"$t/svc.sh\" --service" > "$t/home/.config/systemd/user/himmel-ui.service"
echo 'echo hi' > "$t/svc.sh"; touch -t 202602010000 "$t/svc.sh"
touch -t 202601010000 "$t/proc/4242"
out="$(c130_run HIMMEL_DOCTOR_PROC="$t/proc")"
if grepq "$out" 'WARN C130-service: user service' && grepq "$out" 'himmel-ui'; then pass "C130 a service started before its script changed -> WARN naming it"; else fail "C130 stale daemon -> $(printf '%s' "$out" | grep C130)"; fi
touch -t 202603010000 "$t/proc/4242"
out="$(c130_run HIMMEL_DOCTOR_PROC="$t/proc")"
if grepq "$out" 'OK   C130-freshness: [0-9]* installed component' && ! grepq "$out" 'WARN C130'; then pass "C130 a service started after its script changed -> OK"; else fail "C130 fresh daemon -> $(printf '%s' "$out" | grep C130)"; fi
rm -f "$t/home/.config/systemd/user/himmel-ui.service"
printf '%s\n' "const t = \"$t/gone/bin.js\";" "const f = \"$t/fb.js\";" > "$t/ctl/himmelctl.js"
out="$(c130_run)"
if grepq "$out" 'WARN C130-himmelctl: the .*himmelctl' && grepq "$out" -F "$t/gone/bin.js"; then pass "C130 a himmelctl launcher whose target is gone -> WARN"; else fail "C130 himmelctl -> $(printf '%s' "$out" | grep C130)"; fi
mkdir -p "$t/root/scripts/himmelctl"; echo s > "$t/root/scripts/himmelctl/standalone.js"; echo b > "$t/fb.js"; echo t > "$t/tgt.js"
printf '%s\n' "const t = \"$t/tgt.js\";" "const f = \"$t/fb.js\";" > "$t/ctl/himmelctl.js"
touch -t 202601010000 "$t/fb.js"; touch -t 202602010000 "$t/root/scripts/himmelctl/standalone.js"
out="$(c130_run)"
if grepq "$out" 'WARN C130-himmelctl: the .*himmelctl' && grepq "$out" 'older than scripts/himmelctl/standalone.js'; then pass "C130 a himmelctl bundle older than its source -> WARN"; else fail "C130 himmelctl bundle -> $(printf '%s' "$out" | grep C130)"; fi
rm -f "$t/ctl/himmelctl.js"
echo ok > "$t/home/ss.state"; portable_touch_ago 14400 "$t/home/ss.state"
out="$(c130_run)"
if grepq "$out" 'WARN C130-station-sync: station-sync.state' && grepq "$out" -F 'bash scripts/handover/station-sync.sh, then check its timer' && ! grepq "$out" -F 'chief-kit/station-sync.sh'; then pass "C130 a station-sync.state untouched for days -> WARN"; else fail "C130 station-sync -> $(printf '%s' "$out" | grep C130)"; fi
touch "$t/home/ss.state"
out="$(c130_run)"
if grepq "$out" 'OK   C130-freshness: [0-9]* installed component' && ! grepq "$out" 'WARN C130'; then pass "C130 a fresh station-sync.state -> OK"; else fail "C130 fresh sync -> $(printf '%s' "$out" | grep C130)"; fi
mkdir -p "$t/home/.himmel/state"; printf 'BEHIND:plugins,usage_stale\n' > "$t/home/ss.state"
printf '{"version":1,"station":{"heal":"off"}}\n' > "$t/home/.himmel/config.json"
out="$(c130_run)"
if grepq "$out" -F 'INFO C130-station-heal: Healing the station is switched off (no pulse has skipped a heal since) (setting station.heal); it stays behind on: plugins; switch it on: himmelctl config set station.heal on'; then pass "C130 heal off with no skip yet -> INFO saying so"; else fail "C130 heal off -> $(printf '%s' "$out" | grep C130)"; fi
echo 1766551200 > "$t/home/.himmel/state/station-heal-off-since"
out="$(c130_run)"
if grepq "$out" 'INFO C130-station-heal: Healing the station is switched off since [0-9][0-9] Dec [0-9][0-9]:[0-9][0-9] '; then pass "C130 heal off -> INFO with the time it began"; else fail "C130 heal since -> $(printf '%s' "$out" | grep C130)"; fi
printf '{"version":1,"station":{"heal":"maybe"}}\n' > "$t/home/.himmel/config.json"
out="$(c130_run)"
if grepq "$out" 'WARN C130-station-heal: .*not on or off'; then pass "C130 an invalid station.heal -> WARN"; else fail "C130 heal invalid -> $(printf '%s' "$out" | grep C130)"; fi
printf 'not json\n' > "$t/home/.himmel/config.json"
out="$(c130_run)"
if grepq "$out" 'WARN C130-station-heal: .*cannot be read'; then pass "C130 an unreadable config -> WARN"; else fail "C130 heal unreadable -> $(printf '%s' "$out" | grep C130)"; fi
printf '{"version":1,"station":{"heal":"on"}}\n' > "$t/home/.himmel/config.json"
out="$(c130_run)"
if ! grepq "$out" 'C130-station-heal'; then pass "C130 heal on -> no line"; else fail "C130 heal on -> $(printf '%s' "$out" | grep C130)"; fi
rm -f "$t/home/.himmel/config.json" "$t/home/.himmel/state/station-heal-off-since"; printf 'ok\n' > "$t/home/ss.state"
rm -rf "$t"

echo "== C131: the state database ledger, on fixtures built by the real himmel-state =="
c131_js="$REPO_ROOT/scripts/state/himmel-state.mjs"
mkdir -p "$HOME/himmel_tmp"
t="$(mktemp -d "$HOME/himmel_tmp/himmel-doctor-c131.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }
chmod 700 "$t"
c131_ago() { date -u -d "$1 hours ago" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-"$1"H +%Y-%m-%dT%H:%M:%SZ; }
c131_cli() { HOME="$t/home" HIMMEL_TMP_ROOT="$t" HIMMEL_STATE_DB_DIR="$t/db" node "$c131_js" "$@" >/dev/null 2>&1; }
c131_run() { HIMMEL_DOCTOR_SYSTEMCTL=false HIMMEL_STATE_LEDGER_DIR="" HOME="$t/home" HIMMEL_TMP_ROOT="$t" HIMMEL_STATE_DB_DIR="$t/db" HIMMEL_BUCKET_DIR="$t/bucket" bash "$DOC" --root "$REPO_ROOT" --no-color --only C131 2>&1; }
c131_reset() { rm -rf "${t:?}/db" "${t:?}/home" "${t:?}/bucket"; mkdir -p "$t/home" "$t/bucket"; }
c131_reset
out="$(c131_run)"
if grepq "$out" 'INFO C131-state-db: no state database and no export' && ! grepq "$out" 'FAIL C131'; then pass "C131 no database and no export -> INFO, never a FAIL"; else fail "C131 unset -> $(printf '%s' "$out" | grep C131)"; fi
c131_cli migrate; c131_cli enable; c131_cli export "$t/bucket/state-ledger"; c131_cli backup
out="$(c131_run)"
if grepq "$out" 'OK   C131-state-chain' && grepq "$out" 'OK   C131-state-export' && grepq "$out" 'OK   C131-state-backup' && ! grepq "$out" 'FAIL C131'; then pass "C131 a fresh export and backup on a verified chain -> all OK"; else fail "C131 healthy -> $(printf '%s' "$out" | grep C131)"; fi
c131_arm() { mkdir -p "$t/home/.himmel/state"; : > "$t/home/.himmel/state/state-ledger.log"; }
c131_reset
HIMMEL_STATE_NOW="$(c131_ago 3)" c131_cli migrate; HIMMEL_STATE_NOW="$(c131_ago 3)" c131_cli enable
out="$(c131_run)"
if grepq "$out" 'WARN C131-state-export: the hourly state-ledger cadence is not armed: the export lags' && grepq "$out" 'WARN C131-state-backup: the hourly state-ledger cadence is not armed: no state database backup' && grepq "$out" 'arm the cadence' && ! grepq "$out" 'FAIL C131'; then pass "C131 no run log and no timer, nothing exported or backed up -> WARN naming the arm step, never a FAIL"; else fail "C131 unarmed -> $(printf '%s' "$out" | grep C131)"; fi
c131_arm
out="$(c131_run)"
if grepq "$out" -E 'FAIL C131-state-export: the export lags the database by 1[0-9][0-9] minutes' && grepq "$out" 'FAIL C131-state-backup: no state database backup exists' && grepq "$out" 'OK   C131-state-chain'; then pass "C131 the same state once the cadence has run -> FAIL on the export and the backup"; else fail "C131 armed stale -> $(printf '%s' "$out" | grep C131)"; fi
c131_cli backup
out="$(c131_run)"
if grepq "$out" -E 'FAIL C131-state-export: the export lags the database by 1[0-9][0-9] minutes' && grepq "$out" 'OK   C131-state-backup'; then pass "C131 events three hours old and never exported -> FAIL on the export alone"; else fail "C131 stale export -> $(printf '%s' "$out" | grep C131)"; fi
c131_reset
c131_cli migrate; c131_cli enable
rm -f "$t/db/himmel-state.db-wal" "$t/db/himmel-state.db-shm"; printf 'not a database' > "$t/db/himmel-state.db"
out="$(c131_run)"
if grepq "$out" 'WARN C131-state-ledger: the hourly state-ledger cadence is not armed: the state database or its export cannot be read' && ! grepq "$out" 'FAIL C131'; then pass "C131 a corrupt database, unarmed -> WARN"; else fail "C131 corrupt unarmed -> $(printf '%s' "$out" | grep C131)"; fi
c131_arm
out="$(c131_run)"
if grepq "$out" 'FAIL C131-state-ledger: the state database or its export cannot be read'; then pass "C131 a corrupt database, armed -> FAIL, never an unchecked INFO"; else fail "C131 corrupt armed -> $(printf '%s' "$out" | grep C131)"; fi
c131_reset
c131_arm
c131_cli migrate; c131_cli enable; c131_cli export "$t/bucket/state-ledger"; HIMMEL_STATE_NOW="$(c131_ago 3)" c131_cli backup
out="$(c131_run)"
if grepq "$out" -E 'FAIL C131-state-backup: the newest state database backup is 1[0-9][0-9] minutes old' && grepq "$out" 'OK   C131-state-export'; then pass "C131 a three-hour-old backup -> FAIL on the backup alone"; else fail "C131 old backup -> $(printf '%s' "$out" | grep C131)"; fi
c131_reset
c131_cli migrate; c131_cli enable; c131_cli export "$t/bucket/state-ledger"; c131_cli backup
node "${c131_js%/*}/tests/break-chain.mjs" "$t/db/himmel-state.db"
out="$(c131_run)"
if grepq "$out" 'FAIL C131-state-chain: the event chain is broken at event 2'; then pass "C131 an edited event row -> FAIL naming the first broken event"; else fail "C131 broken chain -> $(printf '%s' "$out" | grep C131)"; fi
c131_reset
c131_cli migrate; c131_cli enable; c131_cli export "$t/bucket/state-ledger"; c131_cli backup
rm -f "$t/db/himmel-state.db" "$t/db/himmel-state.db-wal" "$t/db/himmel-state.db-shm"
out="$(c131_run)"
if grepq "$out" 'FAIL C131-state-db: the state database is missing' && grepq "$out" 'a lost database, never a rollback'; then pass "C131 the database file removed, last exported event not a disable -> FAIL"; else fail "C131 lost database -> $(printf '%s' "$out" | grep C131)"; fi
c131_reset
c131_cli migrate; c131_cli enable; c131_cli disable; c131_cli export "$t/bucket/state-ledger"; c131_cli backup
rm -f "$t/db/himmel-state.db" "$t/db/himmel-state.db-wal" "$t/db/himmel-state.db-shm"
out="$(c131_run)"
if grepq "$out" 'OK   C131-state-db: the state database is absent and its last exported event is state.disable' && ! grepq "$out" 'FAIL C131'; then pass "C131 the database file removed, last exported event is a disable -> OK"; else fail "C131 rollback -> $(printf '%s' "$out" | grep C131)"; fi
for f in "$t/bucket/state-ledger"/events-*.jsonl; do printf 'not json\n' >> "$f"; done
out="$(c131_run)"
if grepq "$out" 'FAIL C131-state-db: the state database is missing and its export cannot be read'; then pass "C131 no database and an unreadable export -> FAIL"; else fail "C131 lost, bad export -> $(printf '%s' "$out" | grep C131)"; fi
c131_reset
c131_cli migrate; c131_cli enable; c131_cli export "$t/bucket/state-ledger"; c131_cli backup
rm -rf "$t/db"; c131_cli migrate; c131_cli enable
out="$(c131_run)"
if grepq "$out" 'FAIL C131-state-export: the export ends at event 5 but the database holds a different event there'; then pass "C131 an export from another database -> FAIL"; else fail "C131 diverged -> $(printf '%s' "$out" | grep C131)"; fi
rm -rf "$t"

echo "== C23: a partial scan is WARN, and only a parallel run sets the budget =="
t="$(mktemp -d -t c23p.XXXXXX)" || { echo "FAIL: mktemp -d failed"; exit 1; }
mkdir -p "$t/root/scripts" "$t/claude" "$t/home"
ln -s "$REPO_ROOT/scripts/lib" "$t/root/scripts/lib"
# shellcheck disable=SC2016
printf '%s\n' 'echo "${UNLANDED_BUDGET_SECS:-unset}" >> "$BUDGET_SEEN"' 'printf "PARTIAL 3 9\n"' > "$t/root/scripts/unlanded-work.sh"
c23_partial() { env -u UNLANDED_BUDGET_SECS CLAUDE_DIR="$t/claude" HOME="$t/home" BUDGET_SEEN="$t/seen" DOCTOR_UNLANDED_DIR="$t/root" "$@" 2>&1 < /dev/null; }
out="$(c23_partial bash "$DOC" --root "$t/root" --only C23 --no-color)"
if grepq "$out" -F 'WARN C23-unlanded: unlanded-work scan ran out of time, not judged healthy: looked at 3 of 9' && ! grepq "$out" 'OK   C23' && [ "$(cat "$t/seen")" = unset ]; then pass "C23 alone: no budget set, a PARTIAL answer -> WARN"; else fail "C23 partial -> seen=$(cat "$t/seen" 2>/dev/null); $(printf '%s' "$out" | grep C23)"; fi
if [ -n "${_TIMEOUT_BIN:-}" ]; then
    : > "$t/seen"
    out="$(c23_partial HIMMEL_DOCTOR_HEAVY_TIMEOUT=30 DOCTOR_OBSERVABILITY_SKIP=1 DOCTOR_ORPHAN_SCAN_SKIP=1 "$_TIMEOUT_BIN" -k 2 170 bash "$DOC" --root "$t/root" --no-color)"
    if grepq "$out" -F 'WARN C23-unlanded: unlanded-work scan ran out of time' && grep -qx 20 "$t/seen"; then pass "C23 in a full run gets two thirds of the bound"; else fail "C23 budget -> seen=$(cat "$t/seen"); $(printf '%s' "$out" | grep C23)"; fi
else
    echo "  SKIP: heavy budget — no timeout binary"
fi
rm -rf "$t"

echo "== C13 stale pin and a hung heavy check are WARN, never INFO =="
c13_src="$(sed -n '/^check_c13()/,/^}/p' "$DOC")"
if grepq "$c13_src" 'emit INFO C13-plugin-hooks "served'; then fail "C13 still emits INFO for a stale pin"; else pass "C13 stale pin is not an INFO"; fi
if [ -n "${_TIMEOUT_BIN:-}" ]; then
    t="$(mktemp -d -t c23t.XXXXXX)" || { echo "FAIL: mktemp -d failed"; exit 1; }
    mkdir -p "$t/root/scripts" "$t/claude" "$t/home"
    ln -s "$REPO_ROOT/scripts/lib" "$t/root/scripts/lib"
    printf '%s\n' 'sleep 30' > "$t/root/scripts/unlanded-work.sh"
    out="$(CLAUDE_DIR="$t/claude" HOME="$t/home" HIMMEL_DOCTOR_HEAVY_TIMEOUT=2 DOCTOR_OBSERVABILITY_SKIP=1 DOCTOR_ORPHAN_SCAN_SKIP=1 DOCTOR_UNLANDED_DIR="$t/root" "$_TIMEOUT_BIN" -k 2 170 bash "$DOC" --root "$t/root" --no-color 2>&1 < /dev/null)"
    if grepq "$out" -E 'WARN C23-unlanded: TIMEOUT: check C23 hung past its 2s bound' && ! grepq "$out" 'INFO C23-unlanded'; then pass "C23 a hung scan -> WARN naming the check and the bound"; else fail "C23 timeout -> $(printf '%s' "$out" | grep C23)"; fi
    rm -rf "$t"
else
    echo "  SKIP: heavy timeout — no timeout binary"
fi

echo "== C140: the doctor reports a profile whose declared skill is gone =="
t="$(. "$REPO_ROOT/scripts/lib/prim.sh" && tmpdir)" || { fail "C140: tmpdir failed"; exit 1; }
mkdir -p "$t/home" "$t/home2/.claude/plugins"
printf '#!/usr/bin/env bash\necho "profile-e2e: 3 passed, 0 failed"\n' > "$t/ok.sh"
printf '#!/usr/bin/env bash\necho "FAIL antigravity_creative: rc=2 skillAllow names with no skill on disk: cook"\necho "profile-e2e: 2 passed, 1 failed"\nexit 1\n' > "$t/bad.sh"
printf '#!/usr/bin/env bash\necho "boom" >&2\nexit 2\n' > "$t/crash.sh"
c140_run() { HIMMEL_DOCTOR_PROFILE_E2E="$1" HOME="${2:-$t/home2}" bash "$DOC" --root "$REPO_ROOT" --only C140 --no-color 2>&1; }
out="$(c140_run "$t/bad.sh" "$t/home")"
if grepq "$out" 'INFO C140-profile-e2e: no Claude plugin cache' && ! grepq "$out" 'WARN C140'; then pass "C140 no plugin cache -> INFO, not a WARN per profile"; else fail "C140 no cache -> $out"; fi
out="$(c140_run "$t/ok.sh")"
if grepq "$out" 'OK   C140-profile-e2e' && ! grepq "$out" 'WARN C140'; then pass "C140 clean profiles -> OK"; else fail "C140 clean -> $out"; fi
out="$(c140_run "$t/bad.sh")"
if grepq "$out" -F 'WARN C140-profile-e2e: antigravity_creative: rc=2 skillAllow names with no skill on disk: cook'; then pass "C140 a missing declared skill -> WARN naming it"; else fail "C140 missing skill -> $out"; fi
out="$(c140_run "$t/crash.sh")"
if grepq "$out" -F 'WARN C140-profile-e2e: profile-e2e.sh exited rc=2: boom'; then pass "C140 a crashed check -> WARN with its rc"; else fail "C140 crash -> $out"; fi
printf '#!/usr/bin/env bash\necho "FAIL ran: $*"\nexit 1\n' > "$t/args.sh"
mkdir -p "$t/home2/.claude/himmel"
c140_args() {
    printf '%s\n' "$1" > "$t/home2/.claude/himmel/install-profile.json"
    out="$(c140_run "$t/args.sh")"
    if grepq "$out" "WARN C140-profile-e2e: ran: $2\$"; then pass "C140 answers '$1' -> the check runs with $2"; else fail "C140 answers '$1' -> $out"; fi
}
c140_args '{"lanes":[],"lanesMeaningful":true}' '--quiet --lanes '
c140_args '{"lanes":["codex"],"lanesMeaningful":true}' '--quiet --lanes codex'
c140_args '{"lanes":["antigravity","deepseek","codex"]}' '--quiet --lanes codex,antigravity'
for answers in '{"lanes":[]}' '{}' broken; do c140_args "$answers" --quiet; done
printf '{"lanes":["codex"]}\n' > "$t/home2/.claude/himmel/install-profile.json"
out="$(c140_run "$t/ok.sh")"
if grepq "$out" 'OK   C140-profile-e2e: every profile of Claude and of the tools chosen'; then pass "C140 a choice -> OK says what was checked"; else fail "C140 choice, clean -> $out"; fi
rm -rf "$t"

echo "== C48: a RAM-disk /tmp warns above 50%, every other or unreadable type at 80% =="
t="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c48.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted"\necho "x 100 0 0 ${C48_PCT}%% /tmp"\n' > "$t/df"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$C48_TYPE"\n[ -n "$C48_TYPE" ]\n' > "$t/stat"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$2"\nexit 1\n' > "$t/bsd-stat"
chmod +x "$t/df" "$t/stat" "$t/bsd-stat"
c48_row() {
    out="$(C48_PCT="$2" C48_TYPE="$3" HIMMEL_DOCTOR_TMP_DF="$t/df" HIMMEL_DOCTOR_TMP_STAT="$t/${5:-stat}" HOME="$t/home" bash "$DOC" --only C48 --no-color 2>&1)"
    if grepq "$out" -F "$4"; then pass "C48 $1"; else fail "C48 $1 -> $(printf '%s' "$out" | grep C48)"; fi
}
for type in tmpfs ramfs; do
    c48_row "$type at 60% warns and says it uses memory" 60 "$type" "WARN C48-tmp-usage: /tmp is 60% full (warn above 50%); it is a RAM disk ($type), so these files use memory"
done
c48_row "RAM disk at 51% warns" 51 tmpfs "WARN C48-tmp-usage"
c48_row "RAM disk at 50% is OK" 50 tmpfs "OK   C48-tmp-usage"
c48_row "RAM disk at 40% is OK" 40 tmpfs "OK   C48-tmp-usage: /tmp is 40% full (warn above 50%); it is a RAM disk (tmpfs), so these files use memory"
c48_row "disk at 60% is OK" 60 btrfs "OK   C48-tmp-usage: /tmp is 60% full (warn at 80%)"
c48_row "disk at 80% warns" 80 btrfs "WARN C48-tmp-usage: /tmp is 80% full (warn at 80%)"
c48_row "disk at 85% warns" 85 btrfs "WARN C48-tmp-usage"
c48_own="$t/scratch/claude-$(id -u)"
printf '#!/bin/sh\necho "x on / type ext4 (rw)"\necho "y on %s type ext4 (rw)"\n' "$c48_own" > "$t/mounts"
printf '#!/bin/sh\necho "x on / (apfs, local)"\necho "y on %s (apfs, local)"\n' "$c48_own" > "$t/mounts-mac"
printf '#!/bin/sh\necho "x on / type ext4 (rw)"\necho "y on %s-other type ext4 (rw)"\n' "$c48_own" > "$t/mounts-none"
chmod +x "$t/mounts" "$t/mounts-mac" "$t/mounts-none"
c48_scratch() { C48_PCT="$1" C48_TYPE=btrfs HIMMEL_DOCTOR_TMP_MOUNT="$t/$2" HIMMEL_DOCTOR_TMP_DF="$t/df" HIMMEL_DOCTOR_TMP_STAT="$t/stat" HOME="$t/home" bash "$DOC" --only C48 --no-color 2>&1; }
for c48_case in "85 WARN" "40 OK  "; do
    out="$(c48_scratch "${c48_case%% *}" mounts)"
    if grepq "$out" -F "${c48_case#* } C48-tmp-usage: the disk under Claude's scratch folder $c48_own is ${c48_case%% *}% full (warn at 80%)"; then
        pass "C48 a scratch folder on a disk of its own gets its own line (${c48_case%% *}%)"
    else fail "C48 own scratch disk ${c48_case%% *}% -> $(printf '%s' "$out" | grep C48)"; fi
done
out="$(c48_scratch 85 mounts-mac)"
if grepq "$out" -F "WARN C48-tmp-usage: the disk under Claude's scratch folder $c48_own is 85% full"; then pass "C48 the mount list as macOS prints it is read too"; else fail "C48 macOS mount list -> $(printf '%s' "$out" | grep C48)"; fi
out="$(c48_scratch 40 mounts-none)"
if grepq "$out" -F "OK   C48-tmp-usage" && ! grepq "$out" -F "scratch folder"; then pass "C48 no disk of its own -> no second line"; else fail "C48 no own disk -> $(printf '%s' "$out" | grep C48)"; fi
c48_row "unreadable type at 60% is OK" 60 "" "OK   C48-tmp-usage: /tmp is 60% full (warn at 80%)"
c48_row "unreadable type at 85% warns" 85 "" "WARN C48-tmp-usage"
c48_row "BSD stat at 60% is OK" 60 "" "OK   C48-tmp-usage: /tmp is 60% full (warn at 80%)" bsd-stat
c48_row "BSD stat at 85% warns" 85 "" "WARN C48-tmp-usage" bsd-stat
rm -rf "$t"

echo "== Stage 3: moved scripts/handover helpers run with chief-kit/ and scripts/cr/ absent =="
t="$(. "$REPO_ROOT/scripts/lib/prim.sh" && tmpdir)" || { fail "Stage 3: tmpdir failed"; exit 1; }
mkdir -p "$t/root/scripts/handover" "$t/home" "$t/claude" "$t/conf"
cp "$DOC" "$t/root/scripts/himmel-doctor.sh"
ln -s "$REPO_ROOT/scripts/lib" "$t/root/scripts/lib"
for _hf in restart-telegram-bridge.sh fleet-manifest.sh report-fault.sh station-sync.sh drift-summary.mjs; do
    cp "$REPO_ROOT/scripts/handover/$_hf" "$t/root/scripts/handover/$_hf"
done
if [ -e "$t/root/scripts/handover/chief-kit" ] || [ -e "$t/root/scripts/cr" ]; then
    fail "Stage 3 fixture unexpectedly contains chief-kit or scripts/cr"
else
    _s3_now=1800000000
    printf '{"ts":%s,"v":1,"kind":"env","surface":"s","summary":"x"}\n' "$((_s3_now - 60))" > "$t/faults.jsonl"
    out="$(HIMMEL_AGENT_FAULTS_FILE="$t/faults.jsonl" HIMMEL_FAULT_NOW="$_s3_now" HOME="$t/home" CLAUDE_DIR="$t/claude" bash "$t/root/scripts/himmel-doctor.sh" --root "$t/root" --only C128 --no-color 2>&1)"
    if grepq "$out" -F 'INFO C128-agent-faults: 1 agent fault(s) in the last 24 hours (env=1)' && grepq "$out" -F 'bash scripts/handover/report-fault.sh --count' && ! grepq "$out" -F 'chief-kit/'; then
        pass "Stage 3 C128 runs scripts/handover/report-fault.sh with chief-kit/ and scripts/cr/ absent"
    else
        fail "Stage 3 C128 -> $(printf '%s' "$out" | head -6)"
    fi

    printf 'VERSION-DRIFT FIXT-6691 says x | writer=release-manager | fix=jira release request v1.1.3\nsdrift=1:abc\n' > "$t/focus-drift.txt"
    out="$(HIMMEL_DOCTOR_FOCUS_DRIFT="$t/focus-drift.txt" HIMMEL_CONFIG_DIR="$t/conf" DRIFT_SUMMARY_KNOWN="$t/known.tsv" HOME="$t/home" CLAUDE_DIR="$t/claude" bash "$t/root/scripts/himmel-doctor.sh" --root "$t/root" --only C80 --no-color 2>&1)"
    if grepq "$out" -F 'WARN C80-status-drift: 1 real row, single-user' && ! grepq "$out" -F 'could not read'; then
        pass "Stage 3 C80 runs scripts/handover/drift-summary.mjs with chief-kit/ and scripts/cr/ absent"
    else
        fail "Stage 3 C80 -> $(printf '%s' "$out" | head -6)"
    fi
fi
rm -rf "$t"

if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; else echo "$failures FAILURE(S)"; exit 1; fi
