#!/usr/bin/env bash
# test-pr-check-offbox.sh — offline self-test for pr-check-offbox.sh: the real client, pool, guest and runner over small fixture suites, with a fake boat CLI.
# Usage: test-pr-check-offbox.sh [case...]
# Promise: a sandbox result counts only for the exact git tree and the exact run, and every doubt leaves a suite without a verdict.
# shellcheck disable=SC2015,SC2016
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib/himmel-tmp.sh
. "$REPO/scripts/lib/himmel-tmp.sh" || exit 1
WORK="$(himmel_tmp_mkdir offbox-test)" || exit 1
trap 'rm -rf "$WORK"' EXIT

FAILED=0 PASSED=0 SKIPPED=0
CLIENT_BASH=bash
ANCHOR="$WORK/anchor"
CLIENT="$ANCHOR/scripts/cr/pr-check-offbox.sh"
T=scripts/t
PEM="données.pem"
KEY='a"b.key'

check() {
    local label="$1"
    shift
    if "$@"; then PASSED=$((PASSED + 1)); echo "PASS $label"; else
        FAILED=$((FAILED + 1))
        echo "FAIL $label (rc=${rc:-}) $(tail -c 600 "$CASE/err" 2>/dev/null)"
        tail -n 15 "$OUT/canary.log" 2>/dev/null | sed 's/^/    /'
    fi
}
git_as() { git -c user.name=t -c user.email=t@localhost -c commit.gpgsign=false "$@"; }

suite() { printf '#!/usr/bin/env bash\n%s\n' "$2" >"$WORK/tree/$T/test-$1.sh"; }
build_tree() {
    mkdir -p "$WORK/tree/$T" && cp -R "$REPO/scripts/ci" "$REPO/scripts/lib" "$WORK/tree/scripts/" || return 1
    find "$WORK/tree/scripts" -type f \( -name 'test-*' -o -name '*.test.*' \) -exec rm -f {} + || return 1
    suite ok 'exit 0'
    suite ok2 'exit 0'
    suite ok3 'exit 0'
    suite unlisted 'exit 0'
    suite skip 'echo "SKIP x"'
    suite red 'exit 7'
    suite skipred 'echo "SKIP x"; exit 7'
    suite flake '[ -e flake.log ] || { : >flake.log; exit 1; }'
    suite nap 'timeout 1 sleep 5'
    suite slow 'sleep 20'
    suite dark 'exit 0'
    suite stray 'echo left >stray.txt'
    suite tool '[ "$(shfmt)" = stand-in-shfmt ]'
    suite only '[ "$(ls only-*)" = "$(cat expected.txt)" ]'
    suite tree 'set -e
[ "$(cat kept.log)" = kept ]
[ -L link.txt ] && [ "$(readlink link.txt)" = helper.txt ]
[ -x run-me ] && [ ! -x helper.txt ]
[ "$(git rev-list --count refs/remotes/origin/main..HEAD)" = 1 ]
[ "$(git log -1 --format=%an/%s)" = offbox/offbox ]
[ "$(git symbolic-ref refs/remotes/origin/HEAD)" = refs/remotes/origin/main ]'
    suite changer 'cp helper.txt helper.log
echo changed >helper.txt
: >changed.log
for _ in $(seq 100); do [ ! -e seen.log ] || break; sleep 0.2; done
cat helper.log >helper.txt'
    suite watcher 'for _ in $(seq 50); do [ ! -e changed.log ] || break; sleep 0.2; done
[ "$(cat helper.txt)" = changed ] || exit 1
: >seen.log'
    for n in 1 2 3 4 5 6; do suite "pause$n" 'sleep 3'; done
    (
        cd "$WORK/tree" && mkdir templates marketplace packaging && touch templates/kept marketplace/kept packaging/kept && printf '*.log\n' >.gitignore && echo helper >helper.txt && echo kept >kept.log && ln -s helper.txt link.txt &&
            printf '#!/bin/sh\n' >run-me && chmod +x run-me && chmod +x "$T"/*.sh &&
            git init -q -b main . && git add -A && git add -f kept.log && git_as commit -qm base
    )
}
stand_in() { printf '#!/bin/sh\necho stand-in-%s\n' "$1" >"$2" && chmod +x "$2"; }
build_tools() {
    local d="$WORK/make"
    mkdir -p "$WORK/tools" "$d/node/bin" "$d/zip/bun-linux-x64" "$d/wheel/shellcheck_py-1.data/scripts" || return 1
    stand_in node "$d/node/bin/node" && tar -cJf "$WORK/tools/node" -C "$d" node &&
        stand_in bun "$d/zip/bun-linux-x64/bun" && (cd "$d/zip" && python3 -m zipfile -c "$WORK/tools/bun" bun-linux-x64/) &&
        stand_in shellcheck "$d/wheel/shellcheck_py-1.data/scripts/shellcheck" && (cd "$d/wheel" && python3 -m zipfile -c "$WORK/tools/shellcheck" shellcheck_py-1.data/) &&
        stand_in shfmt "$WORK/tools/shfmt"
}
repin() {
    local sum
    sum="$({ sha256sum "$WORK/tools/$3" 2>/dev/null || shasum -a 256 "$WORK/tools/$3"; } | cut -d ' ' -f 1)" && [ "${#sum}" = 64 ] &&
        mkdir -p "$ANCHOR/${1%/*}" && sed "s/\($2\)[0-9a-f]\{64\}/\1$sum/" "$REPO/$1" >"$ANCHOR/$1.new" && mv "$ANCHOR/$1.new" "$ANCHOR/$1"
}
build_anchor() {
    local s
    mkdir -p "$ANCHOR/scripts/cr" "$ANCHOR/scripts/ci" "$ANCHOR/scripts/vm" "$ANCHOR/scripts/hooks/lib" || return 1
    cp -R "$REPO/scripts/lib" "$ANCHOR/scripts/" && cp -R "$REPO/scripts/vm/boat" "$ANCHOR/scripts/vm/" &&
        cp "$REPO/scripts/hooks/lib/hook-jq.sh" "$ANCHOR/scripts/hooks/lib/" &&
        cp "$HERE/pr-check-offbox.sh" "$HERE/pr-check-offbox.guest.sh" "$ANCHOR/scripts/cr/" || return 1
    repin scripts/machine-setup/installer-pins.sh 'NODE_TARBALL_SHA256="' node
    repin scripts/station-ops/gcp-worker.sh 'BUN_SHA256=' bun
    repin .github/workflows/ci.yml 'shfmt_sha=' shfmt
    repin .github/ci-image/requirements-shellcheck.txt 'hash=sha256:' shellcheck
    for s in "$WORK/tree/$T"/test-*.sh; do
        s="$T/${s##*/}"
        case "$s" in
            */test-unlisted.sh) ;;
            */test-ok3.sh) printf 'offbox\t%s\t%s helper.txt\n' "$s" "$s" ;;
            *) printf 'offbox\t%s\t%s\n' "$s" "$s" ;;
        esac
    done >"$ANCHOR/scripts/ci/suite-reasons.tsv"
}

new_case() {
    CASE="$WORK/case-$1" OUT=/nonexistent RUNS=0 JOBS=1 LIST=() SEAMS=() rc=""
    F="$CASE/fake" WT="$CASE/wt" ACCOUNT="$CASE/home/.himmel/vm/boat"
    echo "== $1 =="
    mkdir -p "$CASE/bin" "$F" "$CASE/tmp" "$ACCOUNT" "$CASE/evidence/gates" "$CASE/home/.himmel/vm/boat-pool/prepublish" || exit 1
    cp -R "$WORK/template" "$WT" && cp "$ANCHOR/scripts/vm/boat/fixtures/fake-boat-cli.sh" "$CASE/bin/boat" && chmod +x "$CASE/bin/boat" || exit 1
    echo "$$" >"$CASE/home/.himmel/vm/boat-pool/prepublish/watcher.pid"
    echo object >"$F/json"
    echo '{"policy":{"PREPUBLISH_OFFBOX":"boat"}}' >"$CASE/home/.himmel/config.json"
    printf '[url "file://%s/public.git"]\n\tinsteadOf = https://github.com/acme/repo.git\n[protocol "file"]\n\tallow = always\n' "$WORK" >"$CASE/home/.gitconfig"
    jq -cn --arg e "$CASE/evidence" '{account_id: "acct_1", plan: "trial", evidence_dir: $e}' >"$ACCOUNT/config.json"
    local gate plan
    for gate in go-live oc1 oc4 oc5; do
        plan=both
        [ "$gate" != oc1 ] || plan=trial
        jq -cn --arg g "$gate" --arg p "$plan" '{gate: $g, decision: "yes", account_id: "acct_1", plan: $p, date: "2026-01-02T09:00:00Z", recorded_by: "operator"}' >"$CASE/evidence/gates/$gate.json"
    done
    jq -cn '{canStart: true, nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 100, sandboxPlanKey: "trial", keepGoing: {mode: "fail"},
        trialComputeUsedSeconds: 0, trialComputeCapSeconds: 90000,
        starts: {minute: {limit: 100, used: 0}, hour: {limit: 100, used: 0}, day: {limit: 200, used: 0}}}' >"$F/limits.json"
    shim curl 'url="${!#}"
while [ "$#" -gt 1 ]; do [ "$1" != -o ] || to="$2"; shift; done
echo "$url" >>"${0%/*}/../curl.log"
case "$url" in
    https://nodejs.org/*) f=node ;; https://github.com/oven-sh/bun/*) f=bun ;; https://github.com/mvdan/sh/*) f=shfmt ;;
    https://files.pythonhosted.org/*/shellcheck_py-*) f=shellcheck ;; *) exit 22 ;;
esac
cp '"'$WORK/tools'"'/"$f" "$to"'
    write note.txt changed
}
shim() { printf '#!/usr/bin/env bash\n%s\n' "$2" >"$CASE/bin/$1" && chmod +x "$CASE/bin/$1"; }
write() { (cd "$WT" && printf '%s\n' "$2" >"$1" && git add -A && git_as commit -qm "private message $1") || exit 1; }
in_env() { env -i PATH="$CASE/bin:$PATH" HOME="$CASE/home" TMPDIR="$CASE/tmp" HIMMEL_REPO="$ANCHOR" ${SEAMS[@]+"${SEAMS[@]}"} "$@"; }
client() { (cd "$WT" && in_env "$CLIENT_BASH" "$CLIENT" "$@") >"$CASE/stdout" 2>"$CASE/err"; rc=$?; }
offbox() {
    local s
    RUNS=$((RUNS + 1)) OUT="$CASE/out$RUNS"
    for s in "${LIST[@]}"; do echo "$T/test-$s.sh"; done >"$CASE/list"
    client run --mode batch --base "$BASE" --head "$(git -C "$WT" rev-parse HEAD)" --list "$CASE/list" --jobs "$JOBS" --out "$OUT" "$@"
}
rewrite() { printf '#!/usr/bin/env bash\nset -uo pipefail\n%s\n' "$1" >"$F/rewrite-exec" && chmod +x "$F/rewrite-exec"; }
edit_result() {
    printf 'def edit(k; f): .files[k] |= (@base64d | f | @base64);\n%s\n' "$1" >"$F/edit.jq"
    rewrite 'd="${0%/*}"
awk '"'/^OFFBOX1 / { printf \"%s\", \$3 }'"' | base64 --decode | jq -c -f "$d/edit.jq" | base64 | tr -d "\n" >"$d/frame" || exit 9
printf "OFFBOX1 %s %s\n" "$(sha256sum <"$d/frame" | cut -d " " -f 1)" "$(cat "$d/frame")"
exit "$1"'
}

rc_is() { [ "$rc" = "$1" ]; }
no_calls() { [ ! -s "$F/calls.log" ]; }
calls_are() { [ "$(grep -c -- "^$1" "$F/calls.log" 2>/dev/null)" = "$2" ]; }
silent() { [ ! -s "$CASE/stdout" ] && [ ! -s "$CASE/err" ] && [ ! -e "$OUT" ] && [ ! -e "$WT/.git/offbox-runs.jsonl" ]; }
audit() { tail -n 1 "$WT/.git/offbox-runs.jsonl" | jq -r "$1"; }
audit_is() { [ "$(audit "$1")" = "$2" ]; }
sent() { [ "$(cat "$OUT/list")" = "$(printf "$T/test-%s.sh\n" "$@")" ]; }
rows() {
    local want="" r
    for r in "$@"; do want="$want$T/test-${r%%=*}.sh	${r#*=}"$'\n'; done
    [ "$rc" = 0 ] && [ -f "$OUT/verdicts" ] && [ "$(cut -f 1-3 "$OUT/verdicts" | tr '\t' ' ')" = "$(printf '%s' "$want" | tr '\t' ' ')" ]
}
voided() { [ "$rc" = 0 ] && [ -f "$OUT/verdicts" ] && [ ! -s "$OUT/verdicts" ] && grep -qF "no verdicts: $1" "$CASE/err" && audit_is .outcome "no verdicts: $1"; }
refused() {
    [ "$rc" = 75 ] && [ "$(grep '^OFFBOX none: ' "$CASE/err")" = "OFFBOX none: $1" ] && [ -d "$OUT" ] && [ -z "$(ls -A "$OUT")" ] && audit_is .outcome "$1"
}
guest_root() { find "$F/sandboxes/$1" -type d -name himmel-offbox -prune; }

setting_off() {
    LIST=(ok)
    offbox
    check "$1: exit 3" rc_is 3
    check "$1: no output, no file" silent
    check "$1: no CLI call" no_calls
    client enabled
    check "$1: enabled says 3" rc_is 3
}
case_off_is_silent() {
    client enabled
    check "off-is-silent: control: the setting on: enabled says 0" rc_is 0
    echo '{"policy":{"PREPUBLISH_OFFBOX":"yes"}}' >"$CASE/home/.himmel/config.json"
    setting_off "off-is-silent (another value)"
    echo '{"PREPUBLISH_OFFBOX":"boat"}' >"$CASE/home/.himmel/config.json"
    setting_off "off-is-silent (outside policy)"
    rm "$CASE/home/.himmel/config.json"
    setting_off "off-is-silent (no file)"
}
case_env_does_not_enable() {
    mkdir "$CASE/other" && mv "$CASE/home/.himmel/config.json" "$CASE/other/config.json"
    SEAMS=(PREPUBLISH_OFFBOX=boat HIMMEL_CONFIG_DIR="$CASE/other")
    setting_off env-does-not-enable
}
case_symlinked_config_is_off() {
    mv "$CASE/home/.himmel/config.json" "$CASE/config.json" && ln -s "$CASE/config.json" "$CASE/home/.himmel/config.json"
    setting_off symlinked-config-is-off
}
case_test_variable_refused() {
    local fixture
    printf '#!/usr/bin/env bash\necho "$*" >>%q\nexit 1\n' "$CASE/sentinel.log" >"$CASE/sentinel" && chmod +x "$CASE/sentinel"
    mkdir "$CASE/payload" && echo x >"$CASE/payload/x.txt"
    LIST=(ok)
    for fixture in "" 1; do
        SEAMS=(HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$CASE/sentinel" HIMMEL_BOAT_STATE="$ACCOUNT" HIMMEL_BOAT_EVIDENCE="$CASE/evidence"
            HIMMEL_BOAT_POOL_STATE="$CASE/home/.himmel/vm/boat-pool")
        [ -z "$fixture" ] || SEAMS+=(HIMMEL_TEST_FIXTURE=1)
        in_env bash "$ANCHOR/scripts/vm/boat/boat-pool.sh" run --billed --pool prepublish --payload "$CASE/payload" -- true >/dev/null 2>&1
        check "test-variable-refused${fixture:+ (fixture)}: control: the pool reaches the caller's CLI" test -s "$CASE/sentinel.log"
        : >"$CASE/sentinel.log"
        offbox
        check "test-variable-refused${fixture:+ (fixture)}: refused" refused "HIMMEL_BOAT_TEST is set, so the pool would run the caller's CLI"
        check "test-variable-refused${fixture:+ (fixture)}: the caller's CLI is not reached" test ! -s "$CASE/sentinel.log"
    done
}
case_result_argument_refused() {
    LIST=(ok)
    offbox --verdicts "$CASE/list"
    check "result-argument-refused: exit 2" rc_is 2
    check "result-argument-refused: named" grep -qF "unknown option --verdicts" "$CASE/err"
    check "result-argument-refused: no CLI call" no_calls
    offbox --cap SUITE_LOCK_DIR=1
    check "result-argument-refused: a cap outside the list: exit 2" rc_is 2
    mkdir "$CASE/out3"
    offbox
    check "result-argument-refused: an --out that exists: exit 2" rc_is 2
}
case_raw_key_named() {
    LIST=(ok)
    SEAMS=(GH_TOKEN=placeholder)
    offbox
    check "raw-key-named: refused" refused "refused environment variable GH_TOKEN"
    check "raw-key-named: no CLI call" no_calls
}
case_login_in_origin() {
    LIST=(ok)
    git -C "$WT" remote set-url origin https://someone:placeholder@github.com/acme/repo.git
    offbox
    check "login-in-origin: refused" refused "remote.origin.url is not a plain github.com URL"
    check "login-in-origin: the login is not printed" sh -c '! grep -q placeholder "$1" "$2"' _ "$CASE/err" "$WT/.git/offbox-runs.jsonl"
    check "login-in-origin: no CLI call" no_calls
}
case_start_refused() {
    LIST=(ok)
    jq '.canStart = false' "$F/limits.json" >"$F/limits.new" && mv "$F/limits.new" "$F/limits.json"
    offbox
    check "start-refused: refused" refused "admission refused: account-cannot-start"
    check "start-refused: nothing started" calls_are new 0
}
case_empty_list() {
    LIST=(unlisted)
    offbox
    check "empty-list: refused" refused "no suite may leave the station for this head"
    check "empty-list: no CLI call" no_calls
}
case_branch_row_ignored() {
    LIST=(unlisted)
    write scripts/ci/suite-reasons.tsv "offbox	$T/test-unlisted.sh	$T/test-unlisted.sh"
    offbox
    check "branch-row-ignored: refused" refused "no suite may leave the station for this head"
    check "branch-row-ignored: no CLI call" no_calls
}
git_logged() {
    shim git 'echo "$*" >>"${0%/*}/../git.log"
case " $* " in *" diff "*) [ ! -e "${0%/*}/../fail-diff" ] || exit 128 ;; esac
exec '"$(command -v git)"' "$@"'
}
nothing_packed() { grep -q ' diff ' "$CASE/git.log" && ! grep -q 'pack-objects\|commit-tree' "$CASE/git.log"; }
case_fenced_quoted_name() {
    LIST=(ok)
    git_logged
    write "$PEM" x
    offbox
    check "fenced-quoted-name (accent): refused" refused "the diff holds the fenced path $(in_env "$CLIENT_BASH" -c 'printf %q "$1"' _ "$PEM")"
    git -C "$WT" reset -q --hard HEAD~1
    write "$KEY" x
    offbox
    check "fenced-quoted-name (quote): refused" refused "the diff holds the fenced path a\\\"b.key"
    check "fenced-quoted-name: no pack" nothing_packed
    check "fenced-quoted-name: no CLI call" no_calls
}
case_diff_fails() {
    LIST=(ok)
    git_logged
    : >"$CASE/fail-diff"
    offbox
    check "diff-fails: refused" refused "cannot list the changed files"
    check "diff-fails: no pack" nothing_packed
    check "diff-fails: no CLI call" no_calls
}
sourced_files() {
    local s="$1" p d
    awk '!/^[[:space:]]*#/ && /(^|[^[:alnum:]_.\/])(\.|source) "\$/ {
        l = $0
        while (match(l, /\/[A-Za-z0-9_.\/-]+\.sh/)) { print substr(l, RSTART, RLENGTH); l = substr(l, RSTART + RLENGTH) }
    }' "$REPO/$s" | sed -E 's,^/(\.\./)*,,' | sort -u | while IFS= read -r p; do
        for d in "${s%/*}/" scripts/ scripts/lib/ ""; do
            if [ -f "$REPO/$d$p" ]; then printf '%s\n' "$d$p"; break; fi
        done
    done
}
case_rows_are_sound() {
    local kind s files f bad="" n=0 table
    table="$(cat "$REPO/scripts/ci/suite-reasons.tsv")"
    . "$REPO/scripts/lib/suite-bwrap.sh"
    while IFS=$'\t' read -r kind s files; do
        [ "$kind" = offbox ] || continue
        n=$((n + 1))
        [ "${files%% *}" = "$s" ] || bad="$bad $s:first"
        for f in $files; do [ -f "$REPO/$f" ] || bad="$bad $f:missing"; done
        for f in $(sourced_files "$s"); do
            case " $files " in *" $f "*) ;; *) bad="$bad $s:does-not-name:$f" ;; esac
        done
        ! grep -q "^skip	$s	" <<<"$table" || bad="$bad $s:skip"
        ! _sb_direct_reason "$s" >/dev/null || bad="$bad $s:direct"
    done <<<"$table"
    check "rows-are-sound: $n rows, bad:${bad:- none}" test "$n" -gt 0 -a -z "$bad"
    s="$(sourced_files scripts/handover/chief-kit/test-go-gates.sh)"
    check "rows-are-sound: a library sourced through bash -c is seen" grep -Fxq scripts/lib/go-gate.sh <<<"$s"
    check "rows-are-sound: a helper beside the suite is seen" grep -Fxq scripts/handover/chief-kit/testlib-go.sh <<<"$s"
}
case_shipped_rows_are_sent() {
    local table="$ANCHOR/scripts/ci/suite-reasons.tsv" n helper=scripts/handover/chief-kit/tests/testlib-ready-check.sh
    local one='[.none[] | select(. == "scripts/handover/chief-kit/test-ready-check.sh")] | length'
    cp "$table" "$CASE/table" && cp "$REPO/scripts/ci/suite-reasons.tsv" "$table" || exit 1
    jq '.canStart = false' "$F/limits.json" >"$F/limits.new" && mv "$F/limits.new" "$F/limits.json" || exit 1
    awk -F '\t' '$1 == "offbox" {print $2}' "$table" >"$CASE/shipped"
    n="$(wc -l <"$CASE/shipped" | tr -d ' ')" OUT="$CASE/out-all"
    client run --mode batch --base "$BASE" --head "$(git -C "$WT" rev-parse HEAD)" --list "$CASE/shipped" --jobs 1 --out "$OUT"
    check "shipped-rows-are-sent: all $n listed suites are picked" audit_is '.none[]' "$(cat "$CASE/shipped")"
    check "shipped-rows-are-sent: test-ready-check.sh is one of them" audit_is "$one" 1
    mkdir -p "$WT/${helper%/*}" && write "$helper" edited
    OUT="$CASE/out-helper"
    client run --mode batch --base "$BASE" --head "$(git -C "$WT" rev-parse HEAD)" --list "$CASE/shipped" --jobs 1 --out "$OUT"
    check "shipped-rows-are-sent: a head that edits a shared helper keeps its suites" \
        audit_is '.none[]' "$(awk -F '\t' -v f="$helper" '$1 == "offbox" && index(" " $3 " ", " " f " ") == 0 {print $2}' "$table")"
    check "shipped-rows-are-sent: that head keeps test-ready-check.sh" audit_is "$one" 0
    cp "$CASE/table" "$table" || exit 1
}

case_cold_guest() {
    LIST=(tree skip ok)
    write second.txt two
    write third.txt three
    offbox
    check "cold-guest: exit 0" rc_is 0
    check "cold-guest: raw row of the first suite" grep -qx "ran 0 $T/test-tree.sh" "$OUT/manifest"
    check "cold-guest: raw row of the suite that skips" grep -qx "ran 0 $T/test-skip.sh" "$OUT/manifest"
    check "cold-guest: the skip list names it" test "$(cat "$OUT/fail-logs/skip-passes.txt")" = "$T/test-skip.sh"
    check "cold-guest: verdicts" rows "tree=pass	0" "ok=pass	0"
    check "cold-guest: four pinned downloads" test "$(wc -l <"$CASE/curl.log" | tr -d ' ')" = 4
    check "cold-guest: audit" audit_is '[.start, .outcome, (.passed | length), .none[0], .head] | join(" ")' \
        "new finished 2 $T/test-skip.sh $(git -C "$WT" rev-parse HEAD)"
}
case_unlisted_stays() {
    LIST=(unlisted ok)
    offbox
    check "unlisted-stays: only the listed suite is sent" sent ok
    check "unlisted-stays: only it runs in the guest" test "$(grep '^ran ' "$OUT/manifest")" = "ran 0 $T/test-ok.sh"
    check "unlisted-stays: verdicts" rows "ok=pass	0"
}
case_edited_suite_stays() {
    LIST=(ok ok2 ok3)
    write "$T/test-ok.sh" 'command -v "$t" || exit 0'
    offbox
    check "edited-suite-stays: the clean siblings are sent" sent ok2 ok3
    git -C "$WT" reset -q --hard HEAD~1
    write helper.txt edited
    offbox
    check "edited-suite-stays: a head that edits a helper of the row keeps the suite" sent ok ok2
}
case_warm_other_worktree() {
    LIST=(only)
    git -C "$WT" checkout -q -b one
    write only-a.txt a
    write expected.txt only-a.txt
    offbox
    check "warm-other-worktree: first branch" rows "only=pass	0"
    git -C "$WT" checkout -q -B two "$BASE"
    write only-b.txt b
    write expected.txt only-b.txt
    offbox
    check "warm-other-worktree: second branch sees only its own files" rows "only=pass	0"
    check "warm-other-worktree: the same sandbox" audit_is '[.start, .sandbox] | join(" ")' "reused bx_fake1"
}
case_cached_tool_changed() {
    local root
    LIST=(tool)
    offbox
    check "cached-tool-changed: first run" rows "tool=pass	0"
    root="$(guest_root bx_fake1)"
    printf '#!/bin/sh\necho planted\n' | tee "$root/dl/shfmt" "$root/run/bin/shfmt" >/dev/null
    offbox
    check "cached-tool-changed: the second run uses the pinned bytes" rows "tool=pass	0"
    check "cached-tool-changed: the same sandbox" audit_is .start reused
    check "cached-tool-changed: only the changed archive is fetched again" test "$(grep -c mvdan "$CASE/curl.log") $(wc -l <"$CASE/curl.log" | tr -d ' ')" = "2 5"
}
case_guest_locks_apart() {
    local held="$CASE/held" holder control
    LIST=(ok)
    mkdir -p "$held/scan" "$held/slots/slot-1" "$CASE/real" "$CASE/plain-home"
    printf 'pid=%s\nhost=%s\nstarted=%s\n' "$$" "${HOSTNAME:-$(hostname)}" "$(date +%s)" >"$held/scan/owner"
    printf 'pid=%s\nidentity=\nlabel=held\nstarted=%s\n' "$$" "$(date +%s)" >"$held/slots/slot-1/owner"
    flock -x "$held/host.rw" sleep 300 &
    holder=$!
    mv "$CASE/bin/boat" "$CASE/real/boat"
    shim boat "export SUITE_LOCK_DIR='$held/scan' SUITE_HOST_LOCK='$held/host' HIMMEL_SUITE_SEMAPHORE_DIR='$held/slots' HIMMEL_SUITE_SLOTS=1 SUITE_LOCK_WAIT=1
exec '$CASE/real/boat' \"\$@\""
    (cd "$WT" && env -i PATH="$PATH" HOME="$CASE/plain-home" TMPDIR="$CASE/tmp" HIMMEL_TMP_ROOT="$CASE/tmp" SUITE_LOCK_DIR="$held/scan" SUITE_HOST_LOCK="$held/host" \
        HIMMEL_SUITE_SEMAPHORE_DIR="$held/slots" HIMMEL_SUITE_SLOTS=1 SUITE_LOCK_WAIT=1 timeout 60 bash scripts/ci/run-shell-tests.sh --only-list <(echo "$T/test-ok.sh") . >"$CASE/control" 2>&1)
    control=$?
    check "guest-locks-apart: control: the held locks stop a plain run (rc $control)" test "$control" != 0
    offbox
    check "guest-locks-apart: the guest still passes" rows "ok=pass	0"
    pkill -P "$holder" 2>/dev/null
    kill "$holder" 2>/dev/null
    wait "$holder" 2>/dev/null
}
case_root_guest_refused() {
    LIST=(ok)
    shim id 'if [ "$*" = -u ]; then echo 0; else exec '"$(command -v id)"' "$@"; fi'
    offbox
    check "root-guest-refused: refused" refused "the sandbox run ended with exit 1: refused root, for which some suites skip cases"
}
two_jobs() {
    LIST=(changer watcher)
    JOBS=1
    offbox
    check "$1: with 1 the second suite is red" rows "changer=pass	0" "watcher=red	1"
    JOBS=2
    offbox
}
case_one_job() {
    if [ "$(cd "$WT" && in_env bash -c '. scripts/lib/suite-bwrap.sh && suite_bwrap_decide /dev/null/offbox' 2>/dev/null)" != bwrap ]; then
        SKIPPED=$((SKIPPED + 1))
        echo "SKIP one-job: no working bubblewrap here"
        return
    fi
    two_jobs one-job
    check "one-job: with 2 both pass" rows "changer=pass	0" "watcher=pass	0"
}
case_no_bwrap_one_job() {
    printf '_sb_probe() { return 1; }\n' >>"$WT/scripts/lib/suite-bwrap.sh"
    write note.txt no-bwrap
    two_jobs no-bwrap-one-job
    check "no-bwrap-one-job: with 2 they still run one at a time" rows "changer=pass	0" "watcher=red	1"
}
case_tree_before_differs() {
    LIST=(ok)
    edit_result '.before = ("0" * 40)'
    offbox
    check "tree-before-differs: refused" refused "the sandbox did not test the head's tree"
}
case_tree_after_differs() {
    LIST=(ok)
    edit_result '.after = ("0" * 40) | .changed = ["helper.txt"]'
    offbox
    check "tree-after-differs: refused" refused "a suite changed the checkout: helper.txt"
}
case_stray_file_voids() {
    LIST=(ok stray)
    offbox
    check "stray-file-voids: refused, with the path" refused "a suite changed the checkout: stray.txt"
}
case_exit_124_with_frame() {
    LIST=(ok)
    rewrite 'cat; exit 124'
    offbox
    check "exit-124-with-frame: control: the frame is complete" grep -q '^OFFBOX1 [0-9a-f]* [A-Za-z0-9+/=]*$' "$F/exec.out"
    check "exit-124-with-frame: refused" refused "the sandbox run ended with exit 124"
}
case_wrong_nonce() {
    LIST=(ok)
    edit_result '.nonce = ("0" * 32)'
    offbox
    check "wrong-nonce: refused" refused "the result belongs to another run"
}
case_wrong_hash() {
    LIST=(ok)
    rewrite 'sed "s/^OFFBOX1 ......../OFFBOX1 00000000/"'
    offbox
    check "wrong-hash: refused" refused "the result does not match its SHA-256"
}
case_two_frames() {
    LIST=(ok)
    rewrite 'tee "$0.copy"; cat "$0.copy"'
    offbox
    check "two-frames: refused" refused "the sandbox printed 2 result lines, not one"
}
case_cut_output() {
    LIST=(ok)
    rewrite 'head -c 900'
    offbox
    check "cut-output: refused" refused "the sandbox's output is cut off"
}
case_json_lines() {
    LIST=(ok red)
    echo lines >"$F/json"
    offbox
    check "json-lines: decoded" rows "ok=pass	0" "red=red	7"
}
case_runner_abort() {
    LIST=(ok ok2)
    edit_result '.exit = 3'
    offbox
    check "runner-abort: control: the rows are intact" test "$(grep -c '^ran 0 ' "$OUT/manifest")" = 2
    check "runner-abort: no row" voided "the runner ended with exit 3"
}
case_no_summary() {
    LIST=(ok ok2)
    edit_result 'edit("log"; sub("== Summary ==\n"; ""))'
    offbox
    check "no-summary: no row" voided "the log has no single whole summary"
}
case_pass_count_differs() {
    LIST=(ok ok2)
    edit_result 'edit("log"; sub("\n PASS: 2\n"; "\n PASS: 3\n"))'
    offbox
    check "pass-count-differs: no row" voided "the log has 2 pass lines, its summary says 3"
}
case_skip_list_missing() {
    LIST=(skip ok)
    edit_result '.files.skips = null'
    offbox
    check "skip-list-missing: no row" voided "the skip list has 0 suites, the summary says 1"
}
case_skip_list_cut() {
    LIST=(skip ok)
    edit_result 'edit("skips"; .[:-3])'
    offbox
    check "skip-list-cut (no last newline): no row" voided "the manifest or the skip list is cut off"
    edit_result 'edit("skips"; .[:-3] + "\n")'
    offbox
    check "skip-list-cut (with it): no row" voided "the skip list names a path that was not sent, or one twice"
}
case_manifest_cut() {
    LIST=(ok ok2)
    edit_result 'edit("manifest"; .[:-3])'
    offbox
    check "manifest-cut: no row" voided "the manifest or the skip list is cut off"
}
case_double_pass_line() {
    LIST=(ok ok2 ok3)
    edit_result "edit(\"log\"; sub(\"\\n\\\\[PASS\\\\] $T/test-ok2.sh\"; \"\\n[PASS] $T/test-ok.sh\"))"
    offbox
    check "double-pass-line: control: three pass lines" test "$(grep -c '^\[PASS\]' "$OUT/canary.log")" = 3
    check "double-pass-line: a row for the clean sibling only" rows "ok3=pass	0"
}
case_alert_line_lost() {
    LIST=(slow ok)
    edit_result 'edit("log"; sub("\nCAP-ALERT [^\n]*"; ""))'
    offbox --cap SUITE_TIMEOUT=2
    check "alert-line-lost: control: the runner printed one" sh -c 'grep -q "^ CAP-ALERT: 1" "$1" && ! grep -q "^CAP-ALERT " "$1"' _ "$OUT/canary.log"
    check "alert-line-lost: a row for the clean sibling only" rows "ok=pass	0"
}
no_row() {
    LIST=("$2" ok)
    offbox
    check "$1: control: the log shows it" grep -q "$3" "$OUT/canary.log"
    check "$1: a row for the clean sibling only" rows "ok=pass	0"
}
case_flake() { no_row flake flake "^\[FLAKE\] $T/test-flake.sh"; }
case_skip_inside_pass() { no_row skip-inside-pass skip "^\[PASS\] $T/test-skip.sh"; }
case_skip_then_red() { no_row skip-then-red skipred "^\[RED-SKIP\] $T/test-skipred.sh"; }
case_suite_exit_124() { no_row suite-exit-124 nap "$T/test-nap.sh.*rc=124"; }
case_not_started() {
    printf '%s\n' 'suite_bwrap_decide() { echo bwrap; }' 'suite_bwrap_prepare_tmp() { :; }' \
        'suite_bwrap_argv() { case "${!#}" in *test-dark.sh) return 1 ;; esac; SUITE_BWRAP_ARGV=(env); }' >>"$WT/scripts/lib/suite-bwrap.sh"
    write note.txt dark
    no_row not-started dark "^\[NOT-STARTED\] $T/test-dark.sh"
    check "not-started: control: it looks like a red" grep -q "^\[FAIL\] $T/test-dark.sh (rc=1" "$OUT/canary.log"
}
case_unrun_row() {
    LIST=(pause1 pause2 pause3 pause4 pause5 pause6)
    offbox --cap SUITE_RUN_BUDGET=12
    check "unrun-row: control: some ran, some did not" sh -c 'grep -q "^ran 0 " "$1" && grep -q "^unrun " "$1"' _ "$OUT/manifest"
    check "unrun-row: exactly the suites that ran have a row" test "$(sed -n 's/^ran 0 //p' "$OUT/manifest")" = "$(cut -f 1 "$OUT/verdicts")"
}
case_red_7() {
    LIST=(red ok)
    offbox
    check "red-7: verdicts" rows "red=red	7" "ok=pass	0"
    check "red-7: audit" audit_is '.red[0]' "$T/test-red.sh"
}
case_audit_line() {
    LIST=(ok)
    offbox
    SEAMS=(GH_TOKEN=placeholder)
    offbox
    SEAMS=()
    LIST=(unlisted)
    offbox
    check "audit-line: one valid line for each attempt" test "$(jq -c 'select(.time and .mode == "batch" and .head and .tree and .outcome and (.seconds | type) == "number")' "$WT/.git/offbox-runs.jsonl" | wc -l | tr -d ' ')" = 3
    check "audit-line: nothing else in the file" test "$(wc -l <"$WT/.git/offbox-runs.jsonl" | tr -d ' ')" = 3
}
case_interrupted() {
    local pid
    LIST=(pause1)
    echo "$T/test-pause1.sh" >"$CASE/list"
    OUT="$CASE/out1"
    (cd "$WT" && exec env -i PATH="$CASE/bin:$PATH" HOME="$CASE/home" TMPDIR="$CASE/tmp" HIMMEL_REPO="$ANCHOR" "$CLIENT_BASH" "$CLIENT" run --mode batch \
        --base "$BASE" --head "$(git rev-parse HEAD)" --list "$CASE/list" --jobs 1 --out "$OUT") >"$CASE/stdout" 2>"$CASE/err" &
    pid=$!
    for _ in $(seq 300); do ! grep -q '^exec .*guest.sh' "$F/calls.log" 2>/dev/null || break; sleep 0.1; done
    kill -TERM "$pid"
    wait "$pid"
    rc=$?
    check "interrupted: exit 143" rc_is 143
    check "interrupted: nothing is left in --out" test -d "$OUT" -a -z "$(ls -A "$OUT")"
    check "interrupted: audit" audit_is .outcome interrupted
    for _ in $(seq 300); do [ ! -s "$F/ended.log" ] || break; sleep 0.1; done
    check "interrupted: its sandbox is deleted" test "$(cat "$F/ended.log")" = "delete bx_fake1"
}

STATION_CASES="off-is-silent env-does-not-enable symlinked-config-is-off test-variable-refused result-argument-refused raw-key-named login-in-origin start-refused
empty-list branch-row-ignored fenced-quoted-name diff-fails rows-are-sound shipped-rows-are-sent"
GUEST_CASES="cold-guest unlisted-stays edited-suite-stays warm-other-worktree cached-tool-changed guest-locks-apart root-guest-refused one-job no-bwrap-one-job
tree-before-differs tree-after-differs stray-file-voids exit-124-with-frame wrong-nonce wrong-hash two-frames cut-output json-lines
runner-abort no-summary pass-count-differs skip-list-missing skip-list-cut manifest-cut double-pass-line alert-line-lost flake skip-inside-pass skip-then-red
not-started suite-exit-124 unrun-row red-7 audit-line interrupted"
run_cases() {
    local c
    for c in "$@"; do
        case " $STATION_CASES $GUEST_CASES " in *[[:space:]]"$c"[[:space:]]*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac
        new_case "$c$SUFFIX"
        "case_${c//-/_}"
        rm -rf "$CASE"
    done
}
run_lanes() {
    local lane c n log
    for lane in 0 1 2 3; do
        (
            n=0
            for c in "$@"; do
                [ $((n % 4)) != "$lane" ] || run_cases "$c"
                n=$((n + 1))
            done
            : >"$WORK/lane$lane.finished"
        ) >"$WORK/lane$lane.log" 2>&1 &
    done
    wait
    for lane in 0 1 2 3; do
        log="$WORK/lane$lane.log"
        [ -e "$WORK/lane$lane.finished" ] || echo "FAIL lane $lane did not finish" >>"$log"
        cat "$log"
        PASSED=$((PASSED + $(grep -c '^PASS ' "$log"))) FAILED=$((FAILED + $(grep -c '^FAIL ' "$log"))) SKIPPED=$((SKIPPED + $(grep -c '^SKIP ' "$log")))
    done
}

build_tree && build_tools && build_anchor || { echo "FAIL set-up"; exit 1; }
BASE="$(git -C "$WORK/tree" rev-parse HEAD)" && git clone -q --bare "$WORK/tree" "$WORK/public.git" && git clone -q "$WORK/public.git" "$WORK/template" &&
    git -C "$WORK/template" remote set-url origin git@github.com:acme/repo.git || { echo "FAIL set-up"; exit 1; }

SUFFIX=""
if [ "$#" -gt 0 ]; then
    run_cases "$@"
else
    # shellcheck disable=SC2086
    run_cases $STATION_CASES
    if [ "$(uname -s)" != Linux ] || [ "$(id -u)" = 0 ]; then
        SKIPPED=$((SKIPPED + 1))
        echo "SKIP the guest cases: the guest needs Linux and a user other than root"
    else
        # shellcheck disable=SC2086
        run_lanes $GUEST_CASES
    fi
    if [ -x /bin/bash ] && [ "$(/bin/bash -c 'echo "${BASH_VERSINFO[0]}"')" = 3 ]; then
        CLIENT_BASH=/bin/bash SUFFIX=-bash3
        # shellcheck disable=SC2086
        run_cases $STATION_CASES
    fi
fi
echo "pr-check-offbox: $PASSED passed, $FAILED failed, $SKIPPED skipped"
[ "$FAILED" = 0 ]
