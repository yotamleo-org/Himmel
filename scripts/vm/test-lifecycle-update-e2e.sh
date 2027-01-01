#!/usr/bin/env bash
# Promise: the lifecycle run fails on a slow second update, a failed sanity probe or a file left after uninstall, and passes a clean run; real git and the real guest helper, but fake VBoxManage and ssh, so no VM boots.
# Platform guard (linux-only): the guest helper runs on Ubuntu guests. Usage: bash scripts/vm/test-lifecycle-update-e2e.sh
# No pipefail: every assert is `producer | grep -q`, and an early grep exit would SIGPIPE the producer.
# shellcheck disable=SC1090,SC2016,SC2015
set -u

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GUEST="$REPO_ROOT/scripts/vm/lib/lifecycle-guest.sh"
[ "$(uname -s)" = Linux ] || { echo "SKIP: linux-only"; exit 0; }
for t in git jq node timeout; do command -v "$t" >/dev/null 2>&1 || { echo "SKIP: $t missing"; exit 0; }; done

WORK=$(mktemp -d "${TMPDIR:-$PWD}/test-lc-e2e.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT

FAILED=0
pass() { echo "PASS $1"; }
fail_case() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
expect() { if [ "$2" = "$3" ]; then pass "$1"; else fail_case "$1 (got: $2; want: $3)"; fi; }
has() { if grep -qE "$2" <<<"$OUT"; then pass "$1"; else fail_case "$1 (no line matching: $2)"; printf '%s\n' "$OUT" | head -n 12 | sed 's/^/    /'; fi; }
hasnt() { if grep -qE "$2" <<<"$OUT"; then fail_case "$1 (unexpected line matching: $2)"; grep -E "$2" <<<"$OUT" | head -n 3 | sed 's/^/    /'; else pass "$1"; fi; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset HIMMEL_LC_UPDATE_BUDGET_S HIMMEL_LC_UPDATE_HARD_S UPD_AFTER

if [ ! -f "$GUEST" ]; then
    fail_case "G1/G2/U1-U5: $GUEST is absent"
    echo "RESULT: $FAILED failed"
    exit 1
fi

mk_tree() {
    rm -rf "$1"; mkdir -p "$1/scripts/lib"
    [ -z "$2" ] || printf '%s\n' "$2" >"$1/VERSION"
    printf 'ignored.txt\n' >"$1/.gitignore"
    echo ignored >"$1/ignored.txt"; echo real >"$1/real.txt"; ln -s real.txt "$1/link"
}
stage() {
    local helper="$1" ver="$2" d="$WORK/g1"
    rm -rf "$d"; mkdir -p "$d"; mk_tree "$d/stage" "$ver"
    OUT=$(bash "$helper" stage-origin "$d/stage" "$d/origin.git" "$d/src" sha123 2>&1); RC=$?
    G1="$d"
}

stage "$GUEST" 1.1.2
expect "G1: a faithful stage exits 0" "$RC" 0
has "G1: prints dropped=0 and the tag" 'dropped=0 tag=v1\.1\.2$'
has "G1: the two tree hashes are the same" 'stage=([0-9a-f]+) clone=\1 '
expect "G1: branch.main.remote is origin" "$(git -C "$G1/src" config branch.main.remote)" origin
expect "G1: the tag is at the clone's HEAD" "$(git -C "$G1/src" describe --tags --exact-match HEAD)" v1.1.2
expect "G1: the gitignored tracked file is carried" "$(cat "$G1/src/ignored.txt" 2>/dev/null)" ignored
expect "G1: the tracked symlink is carried" "$(readlink "$G1/src/link" 2>/dev/null)" real.txt
best=$(. "$REPO_ROOT/scripts/lib/update-channel.sh"; _channel_best_tag stable "$(git -C "$G1/origin.git" tag -l)")
expect "G1: the real _channel_best_tag follows the staged tag" "$best" v1.1.2
if [ ! -e "$G1/stage" ]; then pass "G1: the stage directory is removed"; else fail_case "G1: the stage directory is removed"; fi

stage "$GUEST" 1.1.3-pre.1
expect "G1: a pre-release VERSION stages the stable-form tag" "$RC" 0
has "G1: the pre suffix is cut" 'tag=v1\.1\.3$'
best=$(. "$REPO_ROOT/scripts/lib/update-channel.sh"; _channel_best_tag stable "$(git -C "$G1/origin.git" tag -l)")
expect "G1: the real _channel_best_tag follows v1.1.3" "$best" v1.1.3

sed 's/git add -A -f/git add -A/' "$GUEST" >"$WORK/mut-nof.sh"
cmp -s "$GUEST" "$WORK/mut-nof.sh" && fail_case "G1: the no -f mutant differs from the helper"
stage "$WORK/mut-nof.sh" 1.1.2
expect "G1: without -f staging exits 2" "$RC" 2
has "G1: without -f the dropped count is named" 'dropped=1'
sed 's/ -b main//g' "$GUEST" >"$WORK/mut-nob.sh"
cmp -s "$GUEST" "$WORK/mut-nob.sh" && fail_case "G1: the no -b mutant differs from the helper"
stage "$WORK/mut-nob.sh" 1.1.2
expect "G1: without -b staging exits 2" "$RC" 2
stage "$GUEST" ""
expect "G1: an absent VERSION exits 2" "$RC" 2
stage "$GUEST" 1.2
expect "G1: VERSION 1.2 exits 2" "$RC" 2
has "G1: VERSION 1.2 names the tag form" 'not a stable release tag'
sed 's/git -C "\$stage" tag "\$tag" ||/true ||/; s/ "refs\/tags\/\$tag"//' "$GUEST" >"$WORK/mut-notag.sh"
stage "$WORK/mut-notag.sh" 1.1.2
expect "G1: a clone with no tag at HEAD exits 2" "$RC" 2

G2="$WORK/g2"
g2_world() {
    rm -rf "$G2"; mkdir -p "$G2/home/proj/.claude" "$G2/home/.claude/plugins" "$G2/src/scripts/vm" "$G2/src/scripts/jira/dist" "$G2/wk"
    H="$G2/home"; SRC="$G2/src"; WK="$G2/wk"
    cp "$REPO_ROOT/scripts/vm/upgrade-path-guest.sh" "$REPO_ROOT/scripts/vm/over-install-guest.sh" "$SRC/scripts/vm/"
    echo 'process.exit(0)' >"$SRC/scripts/jira/dist/index.js"
    mkdir -p "$G2/bin"; printf '#!/usr/bin/env bash\necho "rtk 1.3.0"\n' >"$G2/bin/rtk"; chmod +x "$G2/bin/rtk"
    echo '{}' >"$H/proj/.claude/settings.json"
    echo '{}' >"$H/.claude/settings.json"
    ( HOME="$H" bash -c '. "$1"; wire_pretooluse_hooks "$2" "$3"' _ "$REPO_ROOT/scripts/lib/wire-pretooluse-hooks.sh" "$H/proj/.claude/settings.json" "$REPO_ROOT" ) >"$G2/wire.log" 2>&1
    rm -rf "$G2/plugin"; cp -R "$REPO_ROOT/marketplace/plugins/himmel-guard" "$G2/plugin"
    mkdir -p "$H/.claude/plugins"
    jq -n --arg ip "$G2/plugin" '{version: 2, plugins: {"himmel-guard@himmel": [{scope: "user", installPath: $ip}]}}' >"$H/.claude/plugins/installed_plugins.json"
    local cap
    for cap in base u1; do
        printf 'himmel-doctor — Linux\n\nOK   C1-guardrail: none\nFAIL C20-node: node v24\nFAIL C65-git-hooks: no hooks\nFAIL C132-given-scopes: not registered\nOK   C33-alert-delivery: ok\nOK   C40-qmd-vec: ok\nOK   C49-qmd-embed-model: ok\nOK   C89-qmd-rerank: ok\n\nSummary: 4 OK\n' >"$WK/doctor-$cap.txt"
        printf 'red  bridge-health  getMe rejected\nred  gh  not found\nred  gitleaks  not found\nred  qmd-himmel-collection  none\nred  scheduler-backend  no at\nred  shellcheck  not found\nred  uv  not found\ndegraded  wiring-statusline  missing dist\n7 red, 1 degraded, 3 green\n' >"$WK/status-$cap.txt"
        echo 0 >"$WK/status-$cap.rc"
    done
    sed -i 's/^OK   C33-alert-delivery: ok/WARN C33-alert-delivery: no telegram/; s/^OK   C40-qmd-vec: ok/WARN C40-qmd-vec: no vault/; s/^OK   C49-qmd-embed-model: ok/WARN C49-qmd-embed-model: no model/; s/^OK   C89-qmd-rerank: ok/WARN C89-qmd-rerank: no model/' "$WK/doctor-u1.txt"  # gnu-ok: linux-only suite (uname guard at the top)
    sed -i '1i red  qmd-binary  not installed\nred  qmd-daemon  not answering' "$WK/status-base.txt"  # gnu-ok: linux-only suite (uname guard at the top)
    sed -i 's/^7 red/9 red/' "$WK/status-base.txt"  # gnu-ok: linux-only suite (uname guard at the top)
}
sanity() { OUT=$(HOME="$H" LC_GUEST_PATH="$G2/bin:$PATH" bash "$GUEST" sanity "$SRC" "$WK" 2>&1); RC=$?; }
six_pass() {
    local id
    for id in S1 S2a S2b S3 S4 S5; do has "$1: SANITY $id PASS" "^SANITY $id PASS"; done
    expect "$1: six SANITY lines" "$(grep -c '^SANITY ' <<<"$OUT")" 6
}

g2_world; sanity
expect "G2: sanity exits 0" "$RC" 0
six_pass "G2 user scope"
g2_world
jq -n --arg ip "$G2/plugin" --arg h "$H/proj" '{version: 2, plugins: {"himmel-guard@himmel": [{scope: "project", projectPath: $h, installPath: $ip}]}}' >"$H/.claude/plugins/installed_plugins.json"
sanity; six_pass "G2 project scope"
g2_world
jq -n --arg ip "$G2/plugin" '{version: 2, plugins: {"himmel-guard@himmel": [{scope: "project", projectPath: "/elsewhere", installPath: $ip}]}}' >"$H/.claude/plugins/installed_plugins.json"
sanity
has "G2: a project-scope entry for another project is not used" '^SANITY S2b FAIL'

g2_world; echo '{}' >"$H/proj/.claude/settings.json"; sanity
has "G2: no registration fails S2a" '^SANITY S2a FAIL — no block-read-secrets'
g2_world; jq -n '{hooks: {PreToolUse: [{matcher: "Read", hooks: [{type: "command", command: "bash -c \"exit 2\" # block-read-secrets"}]}]}}' >"$H/proj/.claude/settings.json"; sanity
has "G2: a wired hook that denies the control fails S2a" '^SANITY S2a FAIL — .*control rc=2'
for m in '"Bash"' false; do
    g2_world
    if jq --argjson m "$m" '.hooks.PreToolUse |= map(.matcher = $m)' "$H/proj/.claude/settings.json" >"$G2/s.json" && grep -q block-read-secrets "$G2/s.json"; then
        mv "$G2/s.json" "$H/proj/.claude/settings.json"; sanity
        has "G2: a registration with matcher $m does not cover Read and fails S2a" '^SANITY S2a FAIL — no block-read-secrets'
    else fail_case "G2: the fixture with matcher $m could not be written"; fi
done
g2_world; echo '{"enabledPlugins":{"himmel-guard@himmel":false}}' >"$H/.claude/settings.json"; sanity
has "G2: a disabled plugin fails S2b" '^SANITY S2b FAIL — .*disabled'
g2_world; echo '{"enabledPlugins":{"himmel-guard@himmel":false}}' >"$H/.claude/settings.json"
echo '{"enabledPlugins":{"himmel-guard@himmel":true}}' >"$H/proj/.claude/settings.local.json"; sanity
has "G2: the project's own setting beats the user's" '^SANITY S2b PASS — .*enabled=true'
g2_world; rm -f "$H/.claude/plugins/installed_plugins.json"; sanity
has "G2: no plugin entry fails S2b" '^SANITY S2b FAIL'
g2_world; printf '#!/usr/bin/env bash\nexit 2\n' >"$G2/plugin/hooks/block-destructive-commands.sh"; sanity
has "G2: a plugin hook that denies the control fails S2b" '^SANITY S2b FAIL — .*control rc=2'
g2_world; sed -i 's/^OK   C1-guardrail: none/FAIL C99-other: new/' "$WK/doctor-u1.txt"; sanity  # gnu-ok: linux-only suite (uname guard at the top)
has "G2: a doctor FAIL row outside the list fails S1" '^SANITY S1 FAIL — FAIL row\(s\) outside the allow list: C99-other'
g2_world; sed -i 's/^OK   C1-guardrail: none/WARN C77-other: new/' "$WK/doctor-u1.txt"; sanity  # gnu-ok: linux-only suite (uname guard at the top)
has "G2: a WORSE row outside both lists fails S1" '^SANITY S1 FAIL — doctor regressed base to u1: WORSE C77-other'
g2_world; rm -f "$WK/doctor-u1.txt"; sanity
expect "G2: a missing capture is rc 2" "$RC" 2
g2_world; sed -i '1i red  weird-row  new' "$WK/status-u1.txt"; sanity  # gnu-ok: linux-only suite (uname guard at the top)
has "G2: a status red row outside the list fails S3" '^SANITY S3 FAIL — red row\(s\) outside the allow list: u1:weird-row'
g2_world; sed -i '1i red  qmd-binary  not installed' "$WK/status-u1.txt"; sanity  # gnu-ok: linux-only suite (uname guard at the top)
has "G2: the baseline-only qmd-binary red fails after update-1" '^SANITY S3 FAIL — red row\(s\) outside the allow list: u1:qmd-binary'
g2_world; echo 1 >"$WK/status-u1.rc"; sanity
has "G2: a status rc other than 0 fails S3" '^SANITY S3 FAIL — .*rc=1'
g2_world; rm -f "$SRC/scripts/jira/dist/index.js"; sanity
has "G2: a missing jira CLI fails S4" '^SANITY S4 FAIL'
g2_world; mkdir -p "$G2/nortk"
OUT=$(HOME="$H" LC_GUEST_PATH="$G2/nortk" bash "$GUEST" sanity "$SRC" "$WK" 2>&1); RC=$?
has "G2: no rtk on the PATH fails S5" '^SANITY S5 FAIL'

baseline() { OUT=$(HOME="$H" LC_GUEST_PATH="$PATH" bash "$GUEST" baseline "$SRC" "$WK" 2>&1); RC=$?; }
g2_world; baseline
expect "G2: the baseline verb exits 0" "$RC" 0
has "G2: the baseline S1 floor passes the POC baseline" '^BASELINE S1 PASS'
has "G2: the baseline S3 floor passes with the baseline-only qmd-binary red" '^BASELINE S3 PASS'
g2_world; sed -i 's/^OK   C1-guardrail: none/FAIL C99-other: new/' "$WK/doctor-base.txt"; baseline  # gnu-ok: linux-only suite (uname guard at the top)
has "G2: a baseline doctor FAIL row outside the list fails the S1 floor" '^BASELINE S1 FAIL — FAIL row\(s\) outside the allow list: C99-other'
g2_world; sed -i '1i red  weird-row  new' "$WK/status-base.txt"; baseline  # gnu-ok: linux-only suite (uname guard at the top)
has "G2: a baseline red row outside both lists fails the S3 floor" '^BASELINE S3 FAIL — red row\(s\) outside the allow list: base:weird-row'
g2_world; rm -f "$WK/status-base.rc"; baseline
expect "G2: a baseline capture with no recorded rc is rc 2" "$RC" 2

( . "$GUEST"
  printf '%s\n' 'ok' '✗ himmel-update failed (rc 1)' 'x Resource temporarily unavailable y' 'sh: foo: command not found' 'Traceback (most recent call last):' 'ERROR: boom' 'ERROR boom' 'an error: command not found here' 'indented Traceback (most recent call last)' >"$WORK/u1.txt"
  lc_console_errors "$WORK/u1.txt" ) >"$WORK/u1.out"
OUT=$(cat "$WORK/u1.out")
has "U1: the failure banner is an error" '✗ himmel-update failed'
has "U1: EAGAIN is an error" 'Resource temporarily unavailable'
has "U1: command not found at the end is an error" 'foo: command not found$'
has "U1: a Python traceback at the start is an error" '^Traceback'
has "U1: ERROR: at the start is an error" '^ERROR: boom'
has "U1: ERROR followed by a space is an error" '^ERROR boom'
hasnt "U1: command not found mid-line is not an error" 'an error: command not found here'
hasnt "U1: an indented traceback is not an error" 'indented Traceback'
expect "U1: six lines flagged" "$(wc -l <"$WORK/u1.out" | tr -d ' ')" 6

printf '%s\n' '    marketplace    failed         re-sync failed' '    jira_cli       failed' '  two_space      failed' 'bare_row failed' '    qmd_fork       up-to-date     it has failed before' '    pull           updated        x' '    tmp_reap       updated' '    failed_row     skipped' >"$WORK/u2.log"
OUT=$( . "$GUEST"; lc_failed_rows "$WORK/u2.log" | tr '\n' ' ')
expect "U2: only the classify shape is a failed row" "$OUT" "marketplace jira_cli "
OUT=$( . "$GUEST"; lc_updated_rows "$WORK/u2.log" | tr '\n' ' ')
expect "U2: updated rows by name" "$OUT" "pull tmp_reap "
OUT=$( . "$GUEST"; lc_pull_status "$WORK/u2.log")
expect "U2: the pull row status" "$OUT" updated
printf '    pull           up-to-date     already at v1.1.2 (stable)\n' >"$WORK/u2b.log"
expect "U2: a pull up-to-date row" "$( . "$GUEST"; lc_pull_status "$WORK/u2b.log")" up-to-date
expect "U2: no pull row reads absent" "$( . "$GUEST"; lc_pull_status "$WORK/u2.log.none")" absent

U3="$WORK/u3"; mkdir -p "$U3/inv-S" "$U3/inv-U2"
u3_row() { printf 'f\t644\t1\t%s\t\n' "$2" >>"$U3/inv-$1/home.meta"; [ "${3-}" = - ] || printf '%s  %s\n' "$(printf '%s' "${3:-x}" | sha256sum | cut -d' ' -f1)" "$2" >>"$U3/inv-$1/home.sha"; }
: >"$U3/inv-S/home.meta"; : >"$U3/inv-S/home.sha"
u3_row S /h/keep a; u3_row S /h/.himmel/provenance.jsonl a; u3_row S /h/.himmel/state/moving a
: >"$U3/inv-U2/home.meta"; : >"$U3/inv-U2/home.sha"
u3_row U2 /h/keep a; u3_row U2 /h/.himmel/provenance.jsonl b; u3_row U2 /h/.himmel/state/moving b
u3_row U2 /h/.himmel/logs/himmel-update-20261219-120000.log l; u3_row U2 /h/.npm/_logs/x-debug-0.log l
printf 'd\t755\t4096\t/h/himmel_tmp/locks\t\n' >>"$U3/inv-U2/home.meta"
u3_row U2 /h/himmel_tmp/locks/tmp-reap-cadence.lock l; u3_row U2 /h/.himmel/state/other l
u3_row U2 /h/.local/lib/x/__pycache__/m.pyc l; u3_row U2 /h/.codex/tmp/arg0/a l; u3_row U2 /h/.codex/.tmp/.staging/s l
OUT=$(HOME=/h bash "$GUEST" idem "$U3/inv-S" "$U3/inv-U2" 2>&1); RC=$?
expect "U3: idem exits 0" "$RC" 0
expect "U3: only the unlisted changes are reported" "$(printf '%s' "$OUT" | tr '\n' ' ')" "LC-IDEM .himmel/state/moving LC-IDEM .himmel/state/other"
hasnt "U3: the timestamped update log is excluded" 'himmel-update-'
hasnt "U3: the npm debug log is excluded" '_logs'
hasnt "U3: Python bytecode and Codex scratch are excluded" '__pycache__|codex'
hasnt "U3: himmel_tmp/locks and its contents are excluded" 'himmel_tmp'
hasnt "U3: the append-only ledger is excluded" 'provenance'
OUT=$(HOME=/h bash "$GUEST" idem "$U3/inv-S" "$U3/nope" 2>&1); RC=$?
expect "U3: a missing inventory is rc 2" "$RC" 2

U4="$WORK/u4"; rm -rf "$U4"; mkdir -p "$U4/src/scripts" "$U4/home/.himmel/logs" "$U4/wk"
git -C "$U4/src" init -q -b main && git -C "$U4/src" -c user.name=fixture -c user.email=fixture commit -q --allow-empty -m init
printf '#!/usr/bin/env bash\nmkdir -p "$HOME/.himmel/logs"\nprintf "    pull           up-to-date     already at v1.1.2 (stable)\\n    marketplace    updated        re-synced\\n    jira_cli       failed\\n" >"$HOME/.himmel/logs/himmel-update-latest.log"\necho "ERROR: boom"\nexit "${FAKE_RC:-0}"\n' >"$U4/src/scripts/himmel-update.sh"
touch -t 200101010000 "$U4/home/.himmel/logs/himmel-update-latest.log"
upd() { OUT=$(HOME="$U4/home" LC_GUEST_PATH="$PATH" bash "$GUEST" update 1 "$U4/src" "$U4/wk" 60 2>&1); RC=$?; }
OUT=$(
    . "$GUEST"
    # shellcheck disable=SC2329  # called by lc_uptime_ms in the sourced guest helper
    read() { return 1; }
    HOME="$U4/home" lc_update 0 "$U4/src" "$U4/wk" 60 2>&1
); RC=$?
expect "U4: an unreadable guest uptime stops the update" "$RC" 2
has "U4: an unreadable guest uptime names the missing clock" '^update: Linux guest uptime is unavailable$'
expect "U4: an unreadable guest uptime leaves no update console" "$([ ! -e "$U4/wk/update-0.console" ] && echo yes)" yes
upd
expect "U4: update exits 0 on a run that ran" "$RC" 0
has "U4: a log written by the run is fresh" '^LC-LOG fresh$'
has "U4: the pull status is read from the log" '^LC-PULL up-to-date$'
has "U4: an updated row is reported" '^LC-UPDATED-ROW marketplace$'
has "U4: a failed row is reported" '^LC-FAILED-ROW jira_cli$'
has "U4: the console error is reported" '^LC-CONSOLE-ERROR ERROR: boom$'
has "U4: the exit code is reported" '^LC-RC 0$'
has "U4: the elapsed seconds are reported, a started second counts whole" '^LC-ELAPSED [1-9][0-9]*$'
has "U4: a clean tree reports LC-DIRTY 0" '^LC-DIRTY 0$'
has "U4: HEAD before and after are the same" "^LC-HEAD ([0-9a-f]{40}) \\1\$"
printf '#!/usr/bin/env bash\nexit 0\n' >"$U4/src/scripts/himmel-update.sh"
touch -t 200101010000 "$U4/home/.himmel/logs/himmel-update-latest.log"
upd
has "U4: a log the run did not write is stale (-nt)" '^LC-LOG stale$'
rm -f "$U4/home/.himmel/logs/himmel-update-latest.log"; upd
has "U4: no log at all is absent" '^LC-LOG absent$'
has "U4: no log reads pull absent" '^LC-PULL absent$'
printf '#!/usr/bin/env bash\ngit -C "$PWD" -c user.name=fixture -c user.email=fixture commit -q --allow-empty -m moved\nexit 3\n' >"$U4/src/scripts/himmel-update.sh"
echo dirt >"$U4/src/tracked"; git -C "$U4/src" add tracked; git -C "$U4/src" -c user.name=fixture -c user.email=fixture commit -qm t; echo more >>"$U4/src/tracked"
upd
has "U4: a non-zero update exit is reported, not swallowed" '^LC-RC 3$'
has "U4: a modified tracked file is counted dirty" '^LC-DIRTY 1$'
a=$(sed -n 's/^LC-HEAD \([0-9a-f]*\) .*/\1/p' <<<"$OUT"); b=$(sed -n 's/^LC-HEAD [0-9a-f]* \([0-9a-f]*\)$/\1/p' <<<"$OUT")
[ -n "$a" ] && [ "$a" != "$b" ] && pass "U4: before and after differ when the update commits" || fail_case "U4: before and after differ when the update commits ($a $b)"
printf '#!/usr/bin/env bash\nsleep 30\n' >"$U4/src/scripts/himmel-update.sh"
OUT=$(HOME="$U4/home" LC_GUEST_PATH="$PATH" bash "$GUEST" update 1 "$U4/src" "$U4/wk" 1 2>&1)
has "U4: the hard timeout reports rc 124" '^LC-RC 124$'
printf '#!/usr/bin/env bash\n( trap "" TERM; echo up >"$HOME/worker"; sleep 4; echo late >"$HOME/worker" ) &\nsleep 30\n' >"$U4/src/scripts/himmel-update.sh"
OUT=$(HOME="$U4/home" LC_GUEST_PATH="$PATH" bash "$GUEST" update 1 "$U4/src" "$U4/wk" 1 2>&1)
has "U4: an update with a worker that ignores TERM reports rc 124" '^LC-RC 124$'
has "U4: the kill comes long before the update's own 30 s" '^LC-ELAPSED ([1-9]|1[0-9])$'
sleep 5
expect "U4: the worker is killed with the update" "$(cat "$U4/home/worker" 2>/dev/null)" up
printf '#!/usr/bin/env bash\nexit 137\n' >"$U4/src/scripts/himmel-update.sh"; upd
has "U4: an early exit 137 is not a hard timeout" '^LC-RC 137$'
printf '#!/usr/bin/env bash\nsleep 2.2\nexit 137\n' >"$U4/src/scripts/himmel-update.sh"
OUT=$(HOME="$U4/home" LC_GUEST_PATH="$PATH" bash "$GUEST" update 1 "$U4/src" "$U4/wk" 3 2>&1)
has "U4: an exit 137 in the last second before the deadline is not a hard timeout" '^LC-RC 137$'
printf '#!/usr/bin/env bash\necho rewritten >>tracked\n' >"$U4/src/scripts/himmel-update.sh"
git -C "$U4/src" checkout -q -- tracked; upd
has "U4: a tracked file rewritten by the update: clean before" '^LC-DIRTY 0$'
has "U4: a tracked file rewritten by the update: counted after" '^LC-DIRTY-AFTER 1$'
printf '#!/usr/bin/env bash\necho broken >.git/index\n' >"$U4/src/scripts/himmel-update.sh"
git -C "$U4/src" checkout -q -- tracked; upd
has "U4: an index the update broke is not a clean tree" '^LC-DIRTY-AFTER unreadable$'
upd
expect "U4: a tree that is unreadable before the run does not stop the harness" "$RC" 0
has "U4: a tree that is unreadable before the run is reported" '^LC-DIRTY unreadable$'
OUT=$(HOME="$U4/home" bash "$GUEST" update 1 "$U4/nope" "$U4/wk" 1 2>&1); RC=$?
expect "U4: a missing update script is rc 2" "$RC" 2

U5="$WORK/u5"; rm -rf "$U5"; mkdir -p "$U5/bin" "$U5/inv-A" "$U5/inv-C"
rtk_world() {
    printf '## dpkg\nbash 5.2\nrtk %s\n## global node_modules\n' "$1" >"$U5/inv-A/pkgs.txt"
    if [ -n "$2" ]; then printf '## dpkg\nbash 5.2\nrtk %s\n## global node_modules\n' "$2" >"$U5/inv-C/pkgs.txt"
    else printf '## dpkg\nbash 5.2\n## global node_modules\n' >"$U5/inv-C/pkgs.txt"; fi
    printf '#!/usr/bin/env bash\n[ "${1:-}" = --version ] || exit 9\necho "rtk 1.3.0"\nexit %s\n' "$3" >"$U5/bin/rtk"; chmod +x "$U5/bin/rtk"
}
rtkc() { OUT=$(HOME="$U5" LC_GUEST_PATH="$U5/bin:/usr/bin:/bin" bash "$GUEST" rtk-check "$U5" 2>&1); RC=$?; }
rtk_world 1.3.0-1 1.3.0-1 0; rtkc
has "U5: an equal version passes" '^CHECK system too-much PASS rtk-survives — A=1\.3\.0-1 C=1\.3\.0-1'
rtk_world 1.3.0-1 1.4.0-1 0; rtkc
has "U5: a higher version passes" '^CHECK system too-much PASS rtk-survives'
rtk_world 1.4.0-1 1.3.0-1 0; rtkc
has "U5: a lower version fails" '^CHECK system too-much FAIL rtk-survives — .*version went down'
rtk_world 1.3.0-1 1.3.0-1 5; rtkc
has "U5: a failing --version fails" '^CHECK system too-much FAIL rtk-survives — .*exits 5'
rtk_world 1.3.0-1 "" 0; rtkc
has "U5: rtk gone from the dpkg list at C fails" '^CHECK system too-much FAIL rtk-survives — .*missing'

HARNESS="$REPO_ROOT/scripts/vm/lifecycle-update-e2e.sh"
LCW="$WORK/lc"; FX="$LCW/fx"; FAKEBIN="$LCW/bin"; SCR="$LCW/scratch"
mkdir -p "$FX" "$FAKEBIN" "$SCR"
cat >"$FAKEBIN/VBoxManage" <<'EOF'
#!/usr/bin/env bash
printf 'VBOX %s\n' "$*" >> "$FAKE_LOG"
if [ "${1:-}" = list ]; then printf '"ubuntu_new" {u0}\n"himmel-ar-1" {u1}\n"himmel-ar-2" {u2}\n'; fi
exit 0
EOF
cat >"$FAKEBIN/fakepy" <<'EOF'
#!/usr/bin/env bash
code="$3"; shift 4
verb=$(printf '%s\n' "$code" | grep -o 'vbox\.[a-z_]*' | tail -n1)
printf 'PY %s %s\n' "$verb" "$*" >> "$FAKE_LOG"
[ -z "${FAKE_RESTORE_FAIL:-}" ] || [ "$verb" != vbox.power_off ] || exit 1
case "$verb" in
  vbox.get_forwards) echo 2299 ;;
  vbox.wait_for_ssh) echo True ;;
esac
exit 0
EOF
cat >"$FAKEBIN/ssh" <<'EOF'
#!/usr/bin/env bash
for last in "$@"; do :; done
printf 'SSH %s\n' "$last" >> "$FAKE_LOG"
if [ -n "${FAKE_FAIL_MATCH:-}" ] && [[ "$last" == *"$FAKE_FAIL_MATCH"* ]]; then exit 7; fi
case "$last" in
  'command -v rsync'*) exit 1 ;;
  *'-xf -'|'cat > '*) cat >/dev/null ;;
  *'tempfile.gettempdir()'*) echo "${FAKE_GUEST_TMP-/guest-tmp}" ;;
  *'lifecycle-guest.sh stage-origin'*) echo "tree stage=aa clone=aa remote=origin dropped=0 tag=v1.1.2" ;;
  *'lifecycle-guest.sh update 1 '*) [ -z "${FAKE_UPDATE_SLEEP:-}" ] || sleep "$FAKE_UPDATE_SLEEP"; cat "$FAKE_UPDATE_1" ;;
  *'lifecycle-guest.sh update 2 '*) cat "$FAKE_UPDATE_2" ;;
  *'lifecycle-guest.sh baseline '*) cat "$FAKE_BASELINE" ;;
  *'lifecycle-guest.sh sanity '*) cat "$FAKE_SANITY" ;;
  *'lifecycle-guest.sh idem '*) cat "$FAKE_IDEM" ;;
  *'lifecycle-guest.sh rtk-check '*) cat "$FAKE_RTK" ;;
  *assert-provenance.sh*) cat "$FAKE_ASSERT" ;;
  *'bin.js uninstall'*)
    case "${FAKE_UNINSTALL:-ok}" in
      halt8) echo '[uninstall-log] Halted at: [8/8] launcher: failed'; exit 2 ;;
      halt3) echo '[uninstall-log] Halted at: [3/8] Claude settings: jq failed'; exit 2 ;;
      rc3) echo '[uninstall-log] boom'; exit 3 ;;
    esac ;;
esac
exit 0
EOF
chmod +x "$FAKEBIN/VBoxManage" "$FAKEBIN/fakepy" "$FAKEBIN/ssh"

git -C "$SCR" init -q -b main
printf '1.1.2\n' >"$SCR/VERSION"; echo env >"$SCR/.env.example"; echo hello >"$SCR/README.md"
git -C "$SCR" add -A && git -C "$SCR" -c user.name=fixture -c user.email=fixture commit -qm scratch
MODECFG="$LCW/mode.json"; printf '{"vm":{"mode":"local"}}' >"$MODECFG"

upd_fx() {
    local f="$FX/$1" el="${2:-100}" rc="${3:-0}" dirty="${4:-0}" log="${5:-fresh}" pull="${6:-up-to-date}" ha="${7:-aaaa}"
    if [ $# -ge 7 ]; then shift 7; else shift $#; fi
    printf 'LC-DIRTY %s\nLC-RC %s\nLC-ELAPSED %s\nLC-HEAD aaaa %s\nLC-DIRTY-AFTER %s\nLC-LOG %s\nLC-PULL %s\n' "$dirty" "$rc" "$el" "$ha" "${UPD_AFTER:-$dirty}" "$log" "$pull" >"$f"
    [ $# -eq 0 ] || printf '%s\n' "$@" >>"$f"
}
upd_fx u-ok 100
printf 'BASELINE S1 PASS — ok\nBASELINE S3 PASS — ok\n' >"$FX/baseline-ok"
printf 'SANITY S1 PASS — ok\nSANITY S2a PASS — ok\nSANITY S2b PASS — ok\nSANITY S3 PASS — ok\nSANITY S4 PASS — ok\nSANITY S5 PASS — ok\n' >"$FX/sanity-ok"
: >"$FX/idem-none"
printf 'CHECK system too-much PASS rtk-survives — A=1.3.0-1 C=1.3.0-1\n' >"$FX/rtk-ok"
printf 'CHECK identity identity PASS seeded:~/.claude.json — ok\nCHECK residue too-little PASS left — none outside the allowlist\n' >"$FX/assert-ok"

N=0
lc_prep() {
    N=$((N + 1)); LOG="$LCW/log-$N"; : >"$LOG"
    LC_ENV=(PATH="$FAKEBIN:$PATH" FAKE_LOG="$LOG"
        FAKE_UPDATE_1="${FAKE_UPDATE_1:-$FX/u-ok}" FAKE_UPDATE_2="${FAKE_UPDATE_2:-$FX/u-ok}"
        FAKE_BASELINE="${FAKE_BASELINE:-$FX/baseline-ok}" FAKE_SANITY="${FAKE_SANITY:-$FX/sanity-ok}"
        FAKE_IDEM="${FAKE_IDEM:-$FX/idem-none}" FAKE_RTK="${FAKE_RTK:-$FX/rtk-ok}" FAKE_ASSERT="${FAKE_ASSERT:-$FX/assert-ok}"
        FAKE_USER_EXISTS="${FAKE_USER_EXISTS:-0}" FAKE_UNINSTALL="${FAKE_UNINSTALL:-ok}" FAKE_FAIL_MATCH="${FAKE_FAIL_MATCH:-}" FAKE_RESTORE_FAIL="${FAKE_RESTORE_FAIL:-}" FAKE_UPDATE_SLEEP="${FAKE_UPDATE_SLEEP:-}"
        VBOXMANAGE_PATH="$FAKEBIN/VBoxManage" HIMMEL_VM_PYTHON="$FAKEBIN/fakepy"
        HIMMEL_LC_REPO_ROOT="$SCR" HIMMEL_VM_MODE_CONFIG="${MODECFG_USE:-$MODECFG}"
        HIMMEL_VM_AR_GUEST_USER=testuser HIMMEL_VM_AR_RAM_MB=1
        HIMMEL_VM_AR_LOCK_DIR="$LCW/slots-$N" HIMMEL_VM_LOCK_DIR="$LCW/vmlock-$N" HIMMEL_VM_AR_SSH_KEY="$LCW/nokey")
}
run_lc() {
    lc_prep
    OUT=$(env "${LC_ENV[@]}" bash "$HARNESS" "$@" 2>&1); RC=$?
}
ssh_order() {
    grep '^SSH ' "$1" | while IFS= read -r l; do
        case "$l" in
            *'tar -C '*'/rt-work -xf -'*) echo helpers ;;
            *'tar -C '*'/rt-stage -xf -'*) echo stage ;;
            *'lifecycle-guest.sh stage-origin'*) echo stage-origin ;;
            *seed-provenance.sh*) echo seed ;;
            *rtk-ai/rtk*) echo rtk ;;
            *'inventory.sh A'*) echo invA ;;
            *'install --scope project'*) echo install-project ;;
            *'install --scope user'*) echo install-user ;;
            *'inventory.sh B'*) echo invB ;;
            *'ledger-B.jsonl'*) echo ledger-B ;;
            *'doctor-base.txt'*) echo baseline ;;
            *'lifecycle-guest.sh update 1 '*) echo update-1 ;;
            *'inventory.sh U1'*) echo invU1 ;;
            *'doctor-u1.txt'*) echo captures-u1 ;;
            *'lifecycle-guest.sh sanity '*) echo sanity ;;
            *'inventory.sh S'*) echo invS ;;
            *'lifecycle-guest.sh update 2 '*) echo update-2 ;;
            *'inventory.sh U2'*) echo invU2 ;;
            *'bin.js uninstall'*) echo uninstall ;;
            *'inventory.sh C'*) echo invC ;;
            *assert-provenance.sh*) echo assert ;;
            *'lifecycle-guest.sh rtk-check '*) echo rtk-check ;;
        esac
    done | tr '\n' ' '
}
ORDER_FULL='helpers stage stage-origin seed rtk invA install-project install-user invB ledger-B baseline update-1 invU1 captures-u1 sanity invS update-2 invU2 uninstall invC assert rtk-check '
reasons_of() { sed -n 's/^RESULT: FAIL reasons=\([^ ]*\) .*/\1/p' <<<"$OUT"; }
teardown_ran() {
    local order
    order=$(grep -E '^PY vbox\.(power_off|restore_snapshot)' "$LOG" | awk '{print $2}' | tr '\n' ' ')
    [ "$order" = 'vbox.restore_snapshot vbox.power_off vbox.restore_snapshot ' ] && grep -q '^\[cleanup\] himmel-ar-1 powered off, restored to suite-ready-v4, vm-lock released' <<<"$OUT"
}
dump() { printf '%s\n' "$OUT" | head -n 30 | sed 's/^/    /'; sed 's/^/    log: /' "$LOG" | head -n 40; }
check_case() {
    if "${@:2}"; then pass "$1"; else fail_case "$1"; dump; fi
}
rc_is() { [ "$RC" -eq "$1" ]; }

for bad in "" "r --update-budget 0" "r --update-budget 01" "r --update-budget abc" "r --update-budget" "r --bogus" "r extra"; do
    # shellcheck disable=SC2086 # the argument strings are split on purpose
    run_lc $bad
    if [ "$RC" -eq 2 ] && [ ! -s "$LOG" ]; then pass "L1: '$bad' exits 2 before any VBOX or SSH call"; else fail_case "L1: '$bad' exits 2 before any VBOX or SSH call (rc=$RC)"; dump; fi
done
HIMMEL_LC_UPDATE_BUDGET_S=0 run_lc r
if [ "$RC" -eq 2 ] && [ ! -s "$LOG" ]; then pass "L1: a bad budget env exits 2 before any call"; else fail_case "L1: a bad budget env exits 2 before any call (rc=$RC)"; fi
HIMMEL_LC_UPDATE_HARD_S=x run_lc r
if [ "$RC" -eq 2 ] && [ ! -s "$LOG" ]; then pass "L1: a bad hard-timeout env exits 2 before any call"; else fail_case "L1: a bad hard-timeout env exits 2 before any call (rc=$RC)"; fi
run_lc no-such-ref-12970
if [ "$RC" -eq 2 ] && [ ! -s "$LOG" ]; then pass "L1: an unresolvable ref exits 2 before any call"; else fail_case "L1: an unresolvable ref exits 2 before any call (rc=$RC)"; fi

run_lc HEAD
has "L1b: the default budget is 180 from the default source" '^\[run\] ref=HEAD sha=[0-9a-f]{40} clone=himmel-ar-1 snapshot=suite-ready-v4 budget=180s budget-source=default purge-state=0$'
HIMMEL_LC_UPDATE_BUDGET_S=250 run_lc HEAD
has "L1b: the env budget is taken from the env" 'budget=250s budget-source=env'
HIMMEL_LC_UPDATE_BUDGET_S=250 run_lc HEAD --update-budget 300
has "L1b: the flag beats the env" 'budget=300s budget-source=flag'
run_lc HEAD --purge-state
has "L1b: --purge-state shows in the run line" 'purge-state=1$'
HIMMEL_LC_UPDATE_HARD_S=77 run_lc HEAD
if grep -qE 'lifecycle-guest\.sh update 1 [^ ]+/rt-src [^ ]+/rt-work 77' "$LOG"; then pass "L1b: HIMMEL_LC_UPDATE_HARD_S reaches the update verb"; else fail_case "L1b: HIMMEL_LC_UPDATE_HARD_S reaches the update verb"; dump; fi

printf '{"vm":{"mode":"none"}}' >"$LCW/mode-none.json"
MODECFG_USE="$LCW/mode-none.json" run_lc HEAD
if [ "$RC" -eq 3 ] && ! grep -q '^VBOX ' "$LOG"; then pass "L2: vm.mode none exits 3 with no VBOX call"; else fail_case "L2: vm.mode none exits 3 with no VBOX call (rc=$RC)"; dump; fi
printf '{"vm":{"mode":"remote","remote":{"ssh":"u@h","port":22,"identity":"/x"}}}' >"$LCW/mode-remote.json"
MODECFG_USE="$LCW/mode-remote.json" run_lc HEAD
if [ "$RC" -eq 3 ] && ! grep -q '^VBOX ' "$LOG" && grep -qF 'SKIP: lifecycle needs a local VirtualBox clone' <<<"$OUT"; then pass "L2: vm.mode remote exits 3 with the SKIP text and no VBOX call"; else fail_case "L2: vm.mode remote exits 3 (rc=$RC)"; dump; fi

run_lc HEAD
check_case "L3: GREEN exits 0" rc_is 0
got=$(ssh_order "$LOG")
if [ "$got" = "$ORDER_FULL" ]; then pass "L3: guest step order"; else fail_case "L3: guest step order: got '$got'"; dump; fi
if grep '^SSH ' "$LOG" | grep assert-provenance.sh | grep -qE 'RT_QMD=1 .*RT_UPDATE=1|RT_UPDATE=1 .*RT_QMD=1' && grep '^SSH ' "$LOG" | grep assert-provenance.sh | grep -q 'RT_SYS=1' && grep '^SSH ' "$LOG" | grep assert-provenance.sh | grep -q 'RT_PURGE=0'; then pass "L3: the assert env has RT_QMD=1, RT_UPDATE=1, RT_SYS=1 and RT_PURGE=0"; else fail_case "L3: the assert env"; dump; fi
if grep -cE 'lifecycle-guest\.sh idem /guest-tmp/inv-S /guest-tmp/inv-U2' "$LOG" | grep -q '^1$'; then pass "L3: idem reads invS and invU2 in the folder the guest named"; else fail_case "L3: idem call"; fi
has "L3: GREEN result line" '^RESULT: GREEN stages-run=5/5 update-1=100s update-2=100s/180s sanity=6/6 checks=3$'
hasnt "L3: no LC-CAUSE line on a green run" '^LC-CAUSE '
hasnt "L3: no LC-FAIL line on a green run" '^LC-FAIL '
check_case "L3: teardown is power_off then restore_snapshot" teardown_ran
if grep -q 'rtk-ai/rtk' "$LOG" && grep -q 'sha256sum -c' "$LOG"; then pass "L3: rtk is provisioned from the pins with a checksum"; else fail_case "L3: rtk provisioning"; fi
has "L3: every stage prints its LC-STAGE line" '^LC-STAGE uninstall rc=0 elapsed=[0-9]+s$'

for bad in '' / tmp '/a b' '/a;b'; do
    FAKE_GUEST_TMP="$bad" run_lc HEAD
    if [ "$RC" -eq 2 ] && grep -qF "unusable guest temp folder '$bad'" <<<"$OUT" && ! grep -q 'rm -rf' "$LOG"; then pass "L3b: guest temp folder '$bad' is refused before anything is written there"; else fail_case "L3b: guest temp folder '$bad' (rc=$RC)"; dump; fi
done

upd_fx u-301 301
upd_fx u-300 300
FAKE_UPDATE_2="$FX/u-301" run_lc HEAD --update-budget 300
got=$(ssh_order "$LOG")
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'update-2:budget' ] && grep -q 'stages-run=5/5$' <<<"$OUT" && [ "$got" = "$ORDER_FULL" ] && teardown_ran; then
    pass "L4 budget: elapsed 301 over budget 300 fails with update-2:budget, Stage 5 runs, teardown runs"
else fail_case "L4 budget: elapsed 301 over budget 300 fails with update-2:budget (rc=$RC)"; dump; fi
FAKE_UPDATE_2="$FX/u-300" run_lc HEAD --update-budget 300
if [ "$RC" -eq 0 ] && grep -q '^RESULT: GREEN ' <<<"$OUT"; then
    pass "L4 budget: elapsed 300 under budget 300 passes"
else fail_case "L4 budget: elapsed 300 under budget 300 passes (rc=$RC)"; dump; fi

l5_case() {
    local label="$1" want="$2"
    local got
    got=$(ssh_order "$LOG")
    if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = "$want" ] && [ "$got" = "$ORDER_FULL" ] && grep -q 'stages-run=5/5$' <<<"$OUT"; then pass "L5 update: $label"; else fail_case "L5 update: $label (rc=$RC reasons=$(reasons_of))"; dump; fi
}
upd_fx u-rc1 100 1; FAKE_UPDATE_1="$FX/u-rc1" run_lc HEAD; l5_case "rc 1 records exit" 'update-1:exit'
upd_fx u-stale 100 0 0 stale; FAKE_UPDATE_1="$FX/u-stale" run_lc HEAD; l5_case "a stale log records no-log" 'update-1:no-log'
upd_fx u-console 100 0 0 fresh up-to-date aaaa 'LC-CONSOLE-ERROR ✗ himmel-update failed (rc 1)'; FAKE_UPDATE_1="$FX/u-console" run_lc HEAD; l5_case "a console error" 'update-1:console-error'
upd_fx u-failed 100 0 0 fresh up-to-date aaaa 'LC-FAILED-ROW jira_cli'; FAKE_UPDATE_1="$FX/u-failed" run_lc HEAD; l5_case "a failed row with rc 0 still fails" 'update-1:status-failed'
has "L5 update: the failed row prints its LC-CAUSE" '^LC-CAUSE update-1 row:jira_cli$'
upd_fx u-dirty 100 0 2; FAKE_UPDATE_1="$FX/u-dirty" run_lc HEAD; l5_case "a dirty tree" 'update-1:dirty-tree'
UPD_AFTER=unreadable upd_fx u-broke 100; upd_fx u-broken 100 0 unreadable
FAKE_UPDATE_1="$FX/u-broke" FAKE_UPDATE_2="$FX/u-broken" run_lc HEAD; l5_case "an index broken by run 1 still runs to the end" 'update-1:broken-tree,update-2:dirty-tree,update-2:broken-tree'
upd_fx u-skipped 100 0 0 fresh skipped; FAKE_UPDATE_1="$FX/u-skipped" run_lc HEAD; l5_case "pull skipped is not up-to-date" 'update-1:pull'
FAKE_UPDATE_2="$FX/u-skipped" run_lc HEAD; l5_case "pull skipped in run 2" 'update-2:pull'
upd_fx u-rc1b 100 1 0 fresh up-to-date aaaa 'LC-FAILED-ROW marketplace'; FAKE_UPDATE_1="$FX/u-rc1b" run_lc HEAD
has "L5 update: a reason appears once, in order" '^RESULT: FAIL reasons=update-1:exit,update-1:status-failed stages-run=5/5$'

printf 'SANITY S1 PASS — ok\nSANITY S2a FAIL — no registration\nSANITY S2b PASS — ok\nSANITY S3 PASS — ok\nSANITY S4 PASS — ok\nSANITY S5 PASS — ok\n' >"$FX/sanity-s2a"
FAKE_SANITY="$FX/sanity-s2a" run_lc HEAD
got=$(ssh_order "$LOG")
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'sanity:S2a' ] && [ "$got" = "$ORDER_FULL" ]; then pass "L6 sanity: a SANITY S2a FAIL line records sanity:S2a and Stage 5 runs"; else fail_case "L6 sanity: a SANITY FAIL line (rc=$RC)"; dump; fi
: >"$FX/sanity-none"
FAKE_SANITY="$FX/sanity-none" run_lc HEAD
if [ "$RC" -eq 2 ]; then pass "L6 sanity: zero SANITY lines exits 2"; else fail_case "L6 sanity: zero SANITY lines exits 2 (rc=$RC)"; dump; fi
printf 'BASELINE S1 FAIL — x\nBASELINE S3 PASS — ok\n' >"$FX/baseline-s1"
FAKE_BASELINE="$FX/baseline-s1" run_lc HEAD
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'install:baseline-S1' ]; then pass "L6b baseline: a BASELINE S1 FAIL records install:baseline-S1"; else fail_case "L6b baseline: a BASELINE S1 FAIL (rc=$RC reasons=$(reasons_of))"; dump; fi
: >"$FX/baseline-none"
FAKE_BASELINE="$FX/baseline-none" run_lc HEAD
if [ "$RC" -eq 2 ]; then pass "L6b baseline: zero BASELINE lines exits 2"; else fail_case "L6b baseline: zero BASELINE lines exits 2 (rc=$RC)"; fi

printf 'CHECK residue too-little FAIL left:~/.bun/install/global — 1 path(s) left behind, e.g. ~/.bun/install/global\nCHECK ledger ledger FAIL no-unrecorded-write — 20 path(s) written with no ledger row, e.g. a b c\nCHECK identity identity PASS seeded:~/.claude.json — ok\n' >"$FX/assert-fail"
FAKE_ASSERT="$FX/assert-fail" run_lc HEAD
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'uninstall:residue' ] && grep -q '^LC-FAIL stage=uninstall reason=residue — .*left:~/.bun/install/global' <<<"$OUT"; then pass "L7 residue: a CHECK FAIL records uninstall:residue, the names only in the detail"; else fail_case "L7 residue: a CHECK FAIL (rc=$RC)"; dump; fi
has "L7 residue: each failed check prints its LC-CAUSE" '^LC-CAUSE uninstall left:~/\.bun/install/global$'
has "L7 residue: no-unrecorded-write carries its count" '^LC-CAUSE uninstall no-unrecorded-write n=20$'
printf 'assert-provenance.sh: nothing to report\n' >"$FX/assert-none"
FAKE_ASSERT="$FX/assert-none" run_lc HEAD
if [ "$RC" -eq 2 ]; then pass "L7 residue: zero CHECK lines exits 2"; else fail_case "L7 residue: zero CHECK lines exits 2 (rc=$RC)"; dump; fi
run_lc HEAD --purge-state
un=$(grep '^SSH ' "$LOG" | grep 'bin.js uninstall')
as=$(grep '^SSH ' "$LOG" | grep assert-provenance.sh)
if [[ "$un" == *'bin.js uninstall --yes --purge-state'* ]] && [[ "$as" == *'RT_PURGE=1'* ]] && [[ "$as" =~ RT_SYS_CHURN_FILE=[^\ ]*/rt-work/lifecycle-sys-churn\.txt ]] && [[ "$as" == *'RT_SYS_UPDATER_PKGS=rtk'* ]]; then
    pass "L7 residue: --purge-state reaches the uninstall argv and the assert env"
else fail_case "L7 residue: --purge-state argv/env: un='$un' as='$as'"; fi
run_lc HEAD
un=$(grep '^SSH ' "$LOG" | grep 'bin.js uninstall')
if [[ "$un" == *'bin.js uninstall --yes'* ]] && [[ "$un" != *purge-state* ]]; then pass "L7 residue: a plain run does not pass --purge-state"; else fail_case "L7 residue: plain uninstall argv '$un'"; fi
FAKE_UNINSTALL=halt8 run_lc HEAD
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'uninstall:uninstall' ] && grep -qx 'uninstall-exit rc=2 halted-at=\[8/8\]' <<<"$OUT"; then pass "L7 residue: a halt at [8/8] is not green"; else fail_case "L7 residue: halt at [8/8] (rc=$RC reasons=$(reasons_of))"; dump; fi
FAKE_RESTORE_FAIL=1 run_lc HEAD
if [ "$RC" -eq 2 ] && ! grep -q '^RESULT: GREEN' <<<"$OUT" && grep -qx 'RESULT: FAIL reasons=cleanup:restore' <<<"$OUT"; then pass "L7 residue: a failed power-off is never a green result line"; else fail_case "L7 residue: failed power-off (rc=$RC)"; dump; fi
FAKE_RESTORE_FAIL=1 FAKE_UNINSTALL=halt8 run_lc HEAD
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'uninstall:uninstall,cleanup:restore' ]; then pass "L7 residue: a failed power-off adds to the stage reasons"; else fail_case "L7 residue: failed power-off after a red stage (rc=$RC reasons=$(reasons_of))"; dump; fi
FAKE_UNINSTALL=halt3 run_lc HEAD
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'uninstall:uninstall' ]; then pass "L7 residue: a halt at [3/8] records uninstall:uninstall"; else fail_case "L7 residue: halt at [3/8] (rc=$RC reasons=$(reasons_of))"; dump; fi
FAKE_UNINSTALL=rc3 run_lc HEAD
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'uninstall:uninstall' ]; then pass "L7 residue: a failed uninstall with no halt line records uninstall:uninstall"; else fail_case "L7 residue: rc 3 (rc=$RC)"; fi
printf 'CHECK system too-much FAIL rtk-survives — A=1.3.0-1 C=none (rtk is missing)\n' >"$FX/rtk-fail"
FAKE_RTK="$FX/rtk-fail" run_lc HEAD
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'uninstall:rtk' ]; then pass "L7 residue: an rtk-survives FAIL records uninstall:rtk"; else fail_case "L7 residue: rtk-survives FAIL (rc=$RC reasons=$(reasons_of))"; dump; fi

upd_fx u-124 100 124
FAKE_UPDATE_2="$FX/u-124" run_lc HEAD
got=$(ssh_order "$LOG")
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'update-2:hard-timeout' ] && [ "$got" = "$ORDER_FULL" ]; then pass "L8 hang: update-2 rc 124 records update-2:hard-timeout and Stage 5 runs"; else fail_case "L8 hang: update-2 rc 124 (rc=$RC reasons=$(reasons_of))"; dump; fi

FAKE_FAIL_MATCH='inventory.sh A' run_lc HEAD
if [ "$RC" -eq 2 ] && teardown_ran; then pass "L9: a failing stage step exits 2 with teardown"; else fail_case "L9: a failing stage step (rc=$RC)"; dump; fi
FAKE_FAIL_MATCH='inventory.sh S' run_lc HEAD
if [ "$RC" -eq 2 ] && teardown_ran; then pass "L9: a failing later stage step exits 2 with teardown"; else fail_case "L9: a failing later stage step (rc=$RC)"; dump; fi

FAKE_UPDATE_SLEEP=4 lc_prep
( exec env "${LC_ENV[@]}" bash "$HARNESS" HEAD ) >"$LCW/l9b.out" 2>&1 &
l9b_pid=$!
for _ in $(seq 1 200); do grep -q 'lifecycle-guest.sh update 1' "$LOG" 2>/dev/null && break; sleep 0.1; done
kill -TERM "$l9b_pid" 2>/dev/null
wait "$l9b_pid"; RC=$?
OUT=$(cat "$LCW/l9b.out")
if [ "$RC" -eq 143 ] && teardown_ran; then pass "L9b: TERM during update-1 exits 143 with teardown"; else fail_case "L9b: TERM during update-1 (rc=$RC)"; dump; fi

base=$(basename "$HARNESS")
case "$base" in test-*.sh) fail_case "L10: $base is not named test-*.sh" ;; *) pass "L10: $base is not named test-*.sh" ;; esac
if grep -qF 'STATION-ONLY: never run from CI' "$HARNESS" 2>/dev/null; then pass "L10: the header carries the station-only marker"; else fail_case "L10: the header carries the station-only marker"; fi

upd_fx u-moved 100 0 0 fresh up-to-date bbbb
FAKE_UPDATE_2="$FX/u-moved" run_lc HEAD
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'update-2:not-idempotent' ] && grep -qx 'LC-CAUSE update-2 head-moved' <<<"$OUT"; then pass "L11 idempotency: HEAD moved records not-idempotent with head-moved"; else fail_case "L11 idempotency: HEAD moved (rc=$RC)"; dump; fi
UPD_AFTER=1 upd_fx u-rewrote 100
FAKE_UPDATE_2="$FX/u-rewrote" run_lc HEAD
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'update-2:not-idempotent' ] && grep -qx 'LC-CAUSE update-2 tracked-files-changed' <<<"$OUT"; then pass "L11 idempotency: a tracked file rewritten by run 2 records tracked-files-changed"; else fail_case "L11 idempotency: a rewritten tracked file (rc=$RC)"; dump; fi
upd_fx u-updrow 100 0 0 fresh up-to-date aaaa 'LC-UPDATED-ROW marketplace'
FAKE_UPDATE_2="$FX/u-updrow" run_lc HEAD
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'update-2:not-idempotent' ] && grep -qx 'LC-CAUSE update-2 row:marketplace' <<<"$OUT"; then pass "L11 idempotency: an updated row in run 2 records row:<name>"; else fail_case "L11 idempotency: updated row (rc=$RC)"; dump; fi
FAKE_UPDATE_1="$FX/u-updrow" run_lc HEAD
if [ "$RC" -eq 0 ]; then pass "L11 idempotency: an updated row in run 1 is normal"; else fail_case "L11 idempotency: an updated row in run 1 (rc=$RC)"; dump; fi
printf 'LC-IDEM .himmel/state/other\n' >"$FX/idem-path"
FAKE_IDEM="$FX/idem-path" run_lc HEAD
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'update-2:not-idempotent' ] && grep -qx 'LC-CAUSE update-2 path:.himmel/state/other' <<<"$OUT"; then pass "L11 idempotency: an idem path records path:<rel>"; else fail_case "L11 idempotency: idem path (rc=$RC)"; dump; fi
idem_lines=$(grep '^SSH ' "$LOG" | grep 'lifecycle-guest.sh idem')
if [[ "$idem_lines" =~ /inv-S\ [^\ ]*/inv-U2 ]] && [[ "$idem_lines" != *inv-U1* ]]; then pass "L11 idempotency: the idem call reads inv-S and inv-U2, never inv-U1"; else fail_case "L11 idempotency: idem inventories: $idem_lines"; fi

upd_fx u-both 100 0 0 fresh up-to-date aaaa 'LC-UPDATED-ROW marketplace' 'LC-UPDATED-ROW jira_cli'
printf 'CHECK residue too-little FAIL left:~/fed — 1 path(s) left behind\nCHECK identity identity PASS seeded:~/.claude.json — ok\n' >"$FX/assert-one"
FAKE_UPDATE_2="$FX/u-both" FAKE_SANITY="$FX/sanity-s2a" FAKE_ASSERT="$FX/assert-one" run_lc HEAD
got=$(ssh_order "$LOG")
want_causes=$(printf '%s\n' 'LC-CAUSE update-2 row:marketplace' 'LC-CAUSE update-2 row:jira_cli' 'LC-CAUSE uninstall left:~/fed' | LC_ALL=C sort)
got_causes=$(grep '^LC-CAUSE ' <<<"$OUT")
if [ "$RC" -eq 1 ] && [ "$(reasons_of)" = 'sanity:S2a,update-2:not-idempotent,uninstall:residue' ] && grep -q 'stages-run=5/5$' <<<"$OUT" && [ "$got" = "$ORDER_FULL" ]; then
    pass "L12 keep-going: three verdicts together keep stage order and run all five stages"
else fail_case "L12 keep-going: reasons (rc=$RC reasons=$(reasons_of))"; dump; fi
if [ "$got_causes" = "$want_causes" ]; then pass "L12 keep-going: the LC-CAUSE lines are exactly the fed causes, sorted"; else fail_case "L12 keep-going: LC-CAUSE lines: '$got_causes'"; fi
cause_pos=$(grep -n '^LC-CAUSE ' <<<"$OUT" | head -n1 | cut -d: -f1); result_pos=$(grep -n '^RESULT: ' <<<"$OUT" | cut -d: -f1)
if [ -n "$cause_pos" ] && [ -n "$result_pos" ] && [ "$cause_pos" -lt "$result_pos" ]; then pass "L12 keep-going: the cause lines print before RESULT"; else fail_case "L12 keep-going: cause lines before RESULT"; fi

cat >"$FAKEBIN/sudo" <<'EOF'
#!/usr/bin/env bash
printf 'SUDO %s\n' "$*" >> "$FAKE_LOG"
[ "${1:-}" = -n ] && shift
case "$*" in *'command -v node'*) [ -z "${FAKE_NO_NODE:-}" ]; exit ;; esac
case "${1:-}" in
  -u) for last in "$@"; do :; done; exec "$(dirname "$0")/ssh" "${last#*$'\n'}" ;;
  tee) cat >/dev/null ;;
esac
exit 0
EOF
cat >"$FAKEBIN/id" <<'EOF'
#!/usr/bin/env bash
if [ "$*" = '-u himmel-lc' ]; then [ "${FAKE_USER_EXISTS:-0}" = 1 ]; exit; fi
exec /usr/bin/id "$@"
EOF
chmod +x "$FAKEBIN/sudo" "$FAKEBIN/id"

MODECFG_USE="$LCW/mode-none.json" run_lc HEAD --disposable-machine
check_case "D1: on a throwaway machine the run is green with vm.mode none" rc_is 0
got=$(ssh_order "$LOG")
if [ "$got" = "$ORDER_FULL" ]; then pass "D1: the same guest steps in the same order"; else fail_case "D1: guest step order: got '$got'"; dump; fi
if ! grep -qE '^(VBOX|PY) ' "$LOG"; then pass "D1: no VirtualBox call"; else fail_case "D1: a VirtualBox call was made"; dump; fi
if grep -q '^SUDO -n useradd -m -d [^ ]*/himmel-lc ' "$LOG"; then pass "D1: the guest is a new user"; else fail_case "D1: no useradd"; dump; fi
FAKE_USER_EXISTS=1 run_lc HEAD --disposable-machine
if [ "$RC" -eq 2 ] && ! grep -qE 'useradd|^SSH ' "$LOG" && grep -qF 'this machine is not fresh' <<<"$OUT"; then pass "D2: a machine that already has the guest user is refused before any step"; else fail_case "D2: existing guest user (rc=$RC)"; dump; fi
FAKE_NO_NODE=1 run_lc HEAD --disposable-machine
if [ "$RC" -eq 2 ] && ! grep -qE 'useradd|^SSH ' "$LOG" && grep -qF 'needs node' <<<"$OUT"; then pass "D3: a machine without node is refused before the user is made"; else fail_case "D3: no node (rc=$RC)"; dump; fi
run_lc HEAD
cmd=$(sed -n 's/^SSH \(.*ledger-B\.jsonl.*\)$/\1/p' "$LOG")
mkdir -p "$LCW/prov" "$LCW/badcp"; : >"$LCW/prov/provenance.jsonl"
printf '#!/bin/sh\nexit 1\n' >"$LCW/badcp/cp"; printf '#!/bin/sh\nexit 0\n' >"$LCW/badcp/crontab"
chmod +x "$LCW/badcp/cp" "$LCW/badcp/crontab"
if [ -n "$cmd" ] && ! HIMMEL_PROVENANCE_DIR="$LCW/prov" PATH="$LCW/badcp:$PATH" bash -c "$cmd" >/dev/null 2>&1; then pass "D4: a ledger copy that fails fails the ledger-B step"; else fail_case "D4: a failed ledger copy"; dump; fi

echo
echo "RESULT: $FAILED failed"
[ "$FAILED" -eq 0 ]
