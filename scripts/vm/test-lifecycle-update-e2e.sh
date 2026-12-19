#!/usr/bin/env bash
# test-lifecycle-update-e2e.sh — hermetic coverage for lib/lifecycle-guest.sh and lifecycle-update-e2e.sh (real git, real helper, fake VBoxManage and ssh).
# Platform guard (linux-only): the guest helper runs on Ubuntu guests. Usage: bash scripts/vm/test-lifecycle-update-e2e.sh
# No pipefail: every assert is `producer | grep -q`, and an early grep exit would SIGPIPE the producer.
# shellcheck disable=SC1090,SC2016,SC2015
set -u

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GUEST="$REPO_ROOT/scripts/vm/lib/lifecycle-guest.sh"
[ "$(uname -s)" = Linux ] || { echo "SKIP: linux-only"; exit 0; }
for t in git jq node timeout; do command -v "$t" >/dev/null 2>&1 || { echo "SKIP: $t missing"; exit 0; }; done

WORK=$(mktemp -d "${TMPDIR:-/tmp}/test-lc-e2e.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT

FAILED=0
pass() { echo "PASS $1"; }
fail_case() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
expect() { if [ "$2" = "$3" ]; then pass "$1"; else fail_case "$1 (got: $2; want: $3)"; fi; }
has() { if grep -qE "$2" <<<"$OUT"; then pass "$1"; else fail_case "$1 (no line matching: $2)"; printf '%s\n' "$OUT" | head -n 12 | sed 's/^/    /'; fi; }
hasnt() { if grep -qE "$2" <<<"$OUT"; then fail_case "$1 (unexpected line matching: $2)"; grep -E "$2" <<<"$OUT" | head -n 3 | sed 's/^/    /'; else pass "$1"; fi; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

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
sanity() { OUT=$(HOME="$H" LC_GUEST_PATH="$PATH" bash "$GUEST" sanity "$SRC" "$WK" 2>&1); RC=$?; }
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
OUT=$(HOME=/h bash "$GUEST" idem "$U3/inv-S" "$U3/inv-U2" 2>&1); RC=$?
expect "U3: idem exits 0" "$RC" 0
expect "U3: only the unlisted changes are reported" "$(printf '%s' "$OUT" | tr '\n' ' ')" "LC-IDEM .himmel/state/moving LC-IDEM .himmel/state/other"
hasnt "U3: the timestamped update log is excluded" 'himmel-update-'
hasnt "U3: the npm debug log is excluded" '_logs'
hasnt "U3: himmel_tmp/locks and its contents are excluded" 'himmel_tmp'
hasnt "U3: the append-only ledger is excluded" 'provenance'
OUT=$(HOME=/h bash "$GUEST" idem "$U3/inv-S" "$U3/nope" 2>&1); RC=$?
expect "U3: a missing inventory is rc 2" "$RC" 2

U4="$WORK/u4"; rm -rf "$U4"; mkdir -p "$U4/src/scripts" "$U4/home/.himmel/logs" "$U4/wk"
git -C "$U4/src" init -q -b main && git -C "$U4/src" -c user.name=t -c user.email=t@invalid commit -q --allow-empty -m init
printf '#!/usr/bin/env bash\nmkdir -p "$HOME/.himmel/logs"\nprintf "    pull           up-to-date     already at v1.1.2 (stable)\\n    marketplace    updated        re-synced\\n    jira_cli       failed\\n" >"$HOME/.himmel/logs/himmel-update-latest.log"\necho "ERROR: boom"\nexit "${FAKE_RC:-0}"\n' >"$U4/src/scripts/himmel-update.sh"
touch -d '2001-01-01 00:00:00' "$U4/home/.himmel/logs/himmel-update-latest.log"
upd() { OUT=$(HOME="$U4/home" LC_GUEST_PATH="$PATH" bash "$GUEST" update 1 "$U4/src" "$U4/wk" 60 2>&1); RC=$?; }
upd
expect "U4: update exits 0 on a run that ran" "$RC" 0
has "U4: a log written by the run is fresh" '^LC-LOG fresh$'
has "U4: the pull status is read from the log" '^LC-PULL up-to-date$'
has "U4: an updated row is reported" '^LC-UPDATED-ROW marketplace$'
has "U4: a failed row is reported" '^LC-FAILED-ROW jira_cli$'
has "U4: the console error is reported" '^LC-CONSOLE-ERROR ERROR: boom$'
has "U4: the exit code is reported" '^LC-RC 0$'
has "U4: the elapsed seconds are reported" '^LC-ELAPSED [0-9]+$'
has "U4: a clean tree reports LC-DIRTY 0" '^LC-DIRTY 0$'
has "U4: HEAD before and after are the same" "^LC-HEAD ([0-9a-f]{40}) \\1\$"
printf '#!/usr/bin/env bash\nexit 0\n' >"$U4/src/scripts/himmel-update.sh"
touch -d '2001-01-01 00:00:00' "$U4/home/.himmel/logs/himmel-update-latest.log"
upd
has "U4: a log the run did not write is stale (-nt)" '^LC-LOG stale$'
rm -f "$U4/home/.himmel/logs/himmel-update-latest.log"; upd
has "U4: no log at all is absent" '^LC-LOG absent$'
has "U4: no log reads pull absent" '^LC-PULL absent$'
printf '#!/usr/bin/env bash\ngit -C "$PWD" -c user.name=t -c user.email=t@invalid commit -q --allow-empty -m moved\nexit 3\n' >"$U4/src/scripts/himmel-update.sh"
echo dirt >"$U4/src/tracked"; git -C "$U4/src" add tracked; git -C "$U4/src" -c user.name=t -c user.email=t@invalid commit -qm t; echo more >>"$U4/src/tracked"
upd
has "U4: a non-zero update exit is reported, not swallowed" '^LC-RC 3$'
has "U4: a modified tracked file is counted dirty" '^LC-DIRTY 1$'
a=$(sed -n 's/^LC-HEAD \([0-9a-f]*\) .*/\1/p' <<<"$OUT"); b=$(sed -n 's/^LC-HEAD [0-9a-f]* \([0-9a-f]*\)$/\1/p' <<<"$OUT")
[ -n "$a" ] && [ "$a" != "$b" ] && pass "U4: before and after differ when the update commits" || fail_case "U4: before and after differ when the update commits ($a $b)"
printf '#!/usr/bin/env bash\nsleep 30\n' >"$U4/src/scripts/himmel-update.sh"
OUT=$(HOME="$U4/home" LC_GUEST_PATH="$PATH" bash "$GUEST" update 1 "$U4/src" "$U4/wk" 1 2>&1)
has "U4: the hard timeout reports rc 124" '^LC-RC 124$'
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

echo
echo "RESULT: $FAILED failed"
[ "$FAILED" -eq 0 ]
