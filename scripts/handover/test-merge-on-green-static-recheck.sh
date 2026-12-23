#!/usr/bin/env bash
# selector: tree-scan
# merge-on-green.sh re-checks the static registries on the MERGE of the live
# base and the PR head. Fixture pairs of branches: each member is green alone,
# the pair is red together; the second one merged must be refused (exit 24).
# Every fixture repo lives under a mktemp dir; the real HOME is never touched.
#
# Usage: bash scripts/handover/test-merge-on-green-static-recheck.sh
# shellcheck disable=SC2016,SC2034  # fixture scripts are written literally; MOG_LIB_ONLY and MOG_SETUP_SHA are read by the sourced harness
set -uo pipefail
MOG_LIB_ONLY=1
# shellcheck source=scripts/handover/test-merge-on-green.sh
. "$(dirname "${BASH_SOURCE[0]}")/test-merge-on-green.sh"
# shellcheck source=/dev/null
. "$(dirname "${BASH_SOURCE[0]}")/../lib/portable-timeout.sh"
export MERGE_STATIC_RECHECK=1 ARMAUTOMERGE=1

SR_ROOT="$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel)"
SR_G="git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null"
SR_SC_VER=$(shellcheck --version 2>/dev/null | sed -n 2p | sed 's/^version: //')
SR_PIN="v${SR_SC_VER:-0.0.0}.1"

no_merge_call() {
    if [ "$(grep -c '^pr merge ' "$LAST_GH_LOG")" -eq 0 ]; then pass; else fail "$1 (expected zero merge calls)"; fi
}

SR_DOCS="$MOG_SUITE_TMP/sr-docs"
sr_die() { echo "FATAL: $1" >&2; exit 1; }
sr_probe_env() { env -u CLAUDE_MD_MAX_BYTES -u BASH_ENV "$@"; }
sr_counted() {
    local line
    line=$(sr_probe_env CLAUDE_MD_MAX_BYTES=0 bash "$SR_ROOT/scripts/ci/check-claude-md-budget.sh" "$1" 2>&1 | grep -o 'is [0-9]* B of himmel content' | head -n 1)
    [ -n "$line" ] || sr_die "check-claude-md-budget.sh printed no 'is <n> B of himmel content' line for $1"
    line=${line#is }; echo "${line%% *}"
}
sr_line() { head -c $(($1 - 1)) /dev/zero | tr '\0' t; echo; }
mkdir -p "$SR_DOCS/probe/scripts/ci" "$SR_DOCS/probe/docs/handover" "$SR_DOCS/probe/.claude/commands" || sr_die "cannot create $SR_DOCS"
cp "$SR_ROOT/scripts/ci/check-doc-byte-budgets.sh" "$SR_DOCS/probe/scripts/ci/" || sr_die "cannot copy the table script"
if [ -f "$SR_ROOT/limits/soft.tsv" ]; then
    mkdir -p "$SR_DOCS/probe/limits" || sr_die "cannot create the probe limits dir"
    cp "$SR_ROOT/limits/soft.tsv" "$SR_DOCS/probe/limits/soft.tsv" || sr_die "cannot seed the probe soft file"
fi
for sr_f in docs/handover/worker-preface.md docs/handover/worker-preface-native.md docs/handover/worker-preface-claudex.md docs/handover/worker-preface-openrouter.md docs/handover/chief-template.md .claude/commands/pr-check.md; do printf 'x' > "$SR_DOCS/probe/$sr_f"; done
SR_PREFACE_MAX=$(sr_probe_env bash "$SR_DOCS/probe/scripts/ci/check-doc-byte-budgets.sh" | sed -n 's|^doc-byte-budgets: ok docs/handover/worker-preface.md [0-9]* <= \([0-9]*\)$|\1|p')
[ -n "$SR_PREFACE_MAX" ] || sr_die "the table script printed no ok line for the preface"
head -c 1048576 /dev/zero | tr '\0' x > "$SR_DOCS/probe-big.md"
printf '\n## graphify\nbody\n' >> "$SR_DOCS/probe-big.md"
SR_CMD_MAX=$(sr_probe_env bash "$SR_ROOT/scripts/ci/check-claude-md-budget.sh" "$SR_DOCS/probe-big.md" 2>&1 | sed -n 's/.*over the \([0-9]*\) B always-on budget.*/\1/p' | head -n 1)
[ -n "$SR_CMD_MAX" ] || sr_die "check-claude-md-budget.sh printed no 'over the <max> B' line"
sr_pf_total=$((SR_PREFACE_MAX - 100))
{ for ((sr_i = 0; sr_i < sr_pf_total / 99; sr_i++)); do sr_line 99; done
  sr_rem=$((sr_pf_total % 99)); [ "$sr_rem" -eq 0 ] || sr_line "$sr_rem"; } > "$SR_DOCS/worker-preface.md"
sr_pf_size=$(wc -c < "$SR_DOCS/worker-preface.md"); sr_pf_size=${sr_pf_size//[!0-9]/}
{ [ "$sr_pf_size" -gt $((SR_PREFACE_MAX - 143)) ] && [ "$sr_pf_size" -le $((SR_PREFACE_MAX - 77)) ]; } \
    || sr_die "the fixture preface is $sr_pf_size bytes, outside the window (${SR_PREFACE_MAX} - 143, ${SR_PREFACE_MAX} - 77]"
printf 'template\n' > "$SR_DOCS/chief-template.md"
printf 'pr-check\n' > "$SR_DOCS/pr-check.md"
printf '# fixture\n## graphify\nupstream text\n## Rules\n' > "$SR_DOCS/CLAUDE.md"
sr_c0=$(sr_counted "$SR_DOCS/CLAUDE.md")
sr_n=$(((SR_CMD_MAX - 150 - sr_c0) / 50))
[ "$sr_n" -gt 0 ] || sr_die "the checker's max ($SR_CMD_MAX) leaves no room for the fixture CLAUDE.md"
for ((sr_i = 0; sr_i < sr_n; sr_i++)); do sr_line 50; done >> "$SR_DOCS/CLAUDE.md"
sr_cmd_size=$(sr_counted "$SR_DOCS/CLAUDE.md")
{ [ "$sr_cmd_size" -gt $((SR_CMD_MAX - 200)) ] && [ "$sr_cmd_size" -le $((SR_CMD_MAX - 100)) ]; } \
    || sr_die "the fixture CLAUDE.md counts $sr_cmd_size B, outside the window (${SR_CMD_MAX} - 200, ${SR_CMD_MAX} - 100]"
printf 'x' > "$SR_DOCS/link-target"
printf '#!/usr/bin/env bash\nexport CLAUDE_MD_MAX_BYTES=999999\n' > "$SR_DOCS/bashenv.sh"

sr_apply() {
    local a="$1"
    case "$2" in
        wire)
            printf '#!/usr/bin/env bash\nexit 0\n' > "$a/scripts/hooks/n-hook.sh"
            jq '.hooks.PreToolUse[0].hooks += [{"command":"bash scripts/hooks/n-hook.sh"}]' "$a/.claude/settings.json" > "$a/s.tmp" \
                && mv "$a/s.tmp" "$a/.claude/settings.json" ;;
        allow)
            printf '#!/usr/bin/env bash\nexit 0\n' > "$a/scripts/hooks/n-hook.sh"
            echo 'n-hook.sh|called only from install.sh' >> "$a/scripts/testing/unwired-hooks-allowlist.txt" ;;
        clean-a) mkdir -p "$a/docs" && echo a > "$a/docs/a.txt" ;;
        clean-b) mkdir -p "$a/docs" && echo b > "$a/docs/b.txt" ;;
        sink)    printf '#!/usr/bin/env bash\ncontent=$(cat "$1")\necho "$content"\n' > "$a/scripts/read-sink.sh" ;;
        lint)    printf '#!/usr/bin/env bash\nfor f in $(ls); do echo "$f"; done\n' > "$a/scripts/bad-lint.sh" ;;
        ledgers) mkdir -p "$a/docs" && : > "$a/docs/.fail-ledgers" ;;
        conflict-x) mkdir -p "$a/docs" && echo x > "$a/docs/c.txt" ;;
        conflict-y) mkdir -p "$a/docs" && echo y > "$a/docs/c.txt" ;;
        pref-top) { sr_line 66; cat "$a/docs/handover/worker-preface.md"; } > "$a/s.tmp" && mv "$a/s.tmp" "$a/docs/handover/worker-preface.md" ;;
        pref-end) sr_line 77 >> "$a/docs/handover/worker-preface.md" ;;
        doc-row-raised)
            sr_line 100 >> "$a/docs/handover/worker-preface.md"; sr_line 100 >> "$a/docs/handover/worker-preface.md"
            mkdir -p "$a/limits"
            if [ -f "$a/limits/soft.tsv" ]; then
                awk -F'\t' -v OFS='\t' -v n=$((SR_PREFACE_MAX + 1000)) '$1 == "doc.worker-preface" { $2 = n; $5 = "Raised in the same change." } 1' "$a/limits/soft.tsv" > "$a/s.tmp" && mv "$a/s.tmp" "$a/limits/soft.tsv"
            else
                printf 'doc.worker-preface\t%s\tbytes\tdoc:docs/handover/worker-preface.md\tRaised in the same change.\n' $((SR_PREFACE_MAX + 1000)) > "$a/limits/soft.tsv"
            fi ;;
        cmd-top) awk -v l="$(sr_line 100)" '{ print } /^## Rules$/ { print l }' "$a/CLAUDE.md" > "$a/s.tmp" && mv "$a/s.tmp" "$a/CLAUDE.md" ;;
        cmd-end) sr_line 100 >> "$a/CLAUDE.md" ;;
        tmpl-gone) rm -f "$a/docs/handover/chief-template.md" ;;
        cmd-nograph) grep -vx '## graphify' "$a/CLAUDE.md" > "$a/s.tmp"; mv "$a/s.tmp" "$a/CLAUDE.md" ;;
        cmd-gone) rm -f "$a/CLAUDE.md" ;;
        cmd-link) rm -f "$a/CLAUDE.md" && ln -s "$SR_DOCS/link-target" "$a/CLAUDE.md" ;;
        none) : ;;
        *) return 1 ;;
    esac
}

sr_setup() {
    local a="$1" b0 f
    mkdir -p "$a/docs/handover" "$a/scripts/hooks" "$a/scripts/testing" "$a/scripts/observability" "$a/scripts/ci" "$a/scripts/lint" "$a/.claude/commands" || return 1
    for f in scripts/testing/check-unwired-hooks.sh scripts/testing/test-unwired-hooks.sh scripts/ci/check-host-file-read-sinks.sh \
             scripts/lint/shell-lint.sh scripts/lint/shell-lint-batch.py scripts/lint/shell-lint-batch.awk scripts/lint/hook-parse-check.sh \
             scripts/ci/check-doc-byte-budgets.sh scripts/ci/check-claude-md-budget.sh; do
        cp "$SR_ROOT/$f" "$a/$f" || return 1
    done
    cp "$SR_DOCS/worker-preface.md" "$a/docs/handover/worker-preface.md" \
        && cp "$SR_DOCS/probe/docs/handover/worker-preface-native.md" "$a/docs/handover/worker-preface-native.md" \
        && cp "$SR_DOCS/probe/docs/handover/worker-preface-claudex.md" "$a/docs/handover/worker-preface-claudex.md" \
        && cp "$SR_DOCS/probe/docs/handover/worker-preface-openrouter.md" "$a/docs/handover/worker-preface-openrouter.md" \
        && cp "$SR_DOCS/chief-template.md" "$a/docs/handover/chief-template.md" \
        && cp "$SR_DOCS/pr-check.md" "$a/.claude/commands/pr-check.md" \
        && cp "$SR_DOCS/CLAUDE.md" "$a/CLAUDE.md" || return 1
    : > "$a/scripts/lint/shell-lint-baseline.tsv"
    : > "$a/docs/.keep"
    mkdir -p "$a/limits" && : > "$a/limits/.keep" || return 1
    if [ -f "$SR_ROOT/limits/soft.tsv" ]; then cp "$SR_ROOT/limits/soft.tsv" "$a/limits/soft.tsv" || return 1; fi
    printf '#!/usr/bin/env bash\n[ "$#" -eq 0 ] || { echo "FAIL: ledgers stub got arguments: $*"; exit 1; }\n[ ! -e docs/.fail-ledgers ] || { echo "FAIL: ledgers stub"; exit 1; }\necho "PASS ledgers stub"\n' > "$a/scripts/observability/test-ledgers-registry.sh"
    [ "${SR_NOCHK:-0}" != 1 ] || rm -f "$a/scripts/observability/test-ledgers-registry.sh"
    if [ -n "${SR_ABSENT:-}" ]; then
        local -a absent
        IFS=' ' read -r -a absent <<< "$SR_ABSENT"
        for f in "${absent[@]}"; do rm -f "$a/$f"; done
    fi
    [ -z "${SR_DANGLE:-}" ] || { rm -f "$a/$SR_DANGLE" && ln -s /nonexistent-target "$a/$SR_DANGLE" || return 1; }
    for f in bus-deliver-hook.sh bus-deliver-sessionstart.sh bus-deliver-run.js wired-hook.sh check-commit-msg.sh; do
        [ -e "$a/scripts/hooks/$f" ] || : > "$a/scripts/hooks/$f"
    done
    printf 'bus-deliver-run.js|ACME-5030 not wired yet\n' \
        > "$a/scripts/testing/unwired-hooks-allowlist.txt"
    echo '{"hooks":{"PreToolUse":[{"hooks":[{"command":"bash scripts/hooks/wired-hook.sh"},{"command":"bash scripts/hooks/check-commit-msg.sh"},{"command":"bash scripts/hooks/bus-deliver-hook.sh"},{"command":"bash scripts/hooks/bus-deliver-sessionstart.sh"}]}]}}' > "$a/.claude/settings.json"
    printf 'repos:\n  - repo: https://github.com/shellcheck-py/shellcheck-py\n    rev: %s\n    hooks:\n      - id: shellcheck\n' "${SR_PINREV:-$SR_PIN}" > "$a/.pre-commit-config.yaml"
    $SR_G -C "$a" add -A -- scripts docs .claude limits .pre-commit-config.yaml CLAUDE.md && $SR_G -C "$a" commit -qm base && $SR_G -C "$a" push -q origin HEAD:main || return 1
    b0="$($SR_G -C "$a" rev-parse HEAD)"
    sr_apply "$a" "${SR_PR:-none}" || return 1
    $SR_G -C "$a" add -A -- scripts docs .claude limits .pre-commit-config.yaml CLAUDE.md && $SR_G -C "$a" commit -q --allow-empty -m pr || return 1
    MOG_SETUP_SHA="$($SR_G -C "$a" rev-parse HEAD)"
    MOG_SETUP_BASE="$b0"
    if [ "${SR_NOPULL:-0}" != 1 ]; then
        if [ "${SR_STALE:-0}" = 1 ]; then $SR_G -C "$a" push -q origin "$b0:refs/pull/77/head" || return 1
        else $SR_G -C "$a" push -q origin HEAD:refs/pull/77/head || return 1; fi
    fi
    case "${SR_BRANCH:-}" in
        match) $SR_G -C "$a" push -q origin HEAD:refs/heads/feat/stub-head || return 1 ;;
        other) $SR_G -C "$a" commit -q --allow-empty -m branch-ahead && $SR_G -C "$a" push -q origin HEAD:refs/heads/feat/stub-head \
                   && $SR_G -C "$a" reset -q --hard "$MOG_SETUP_SHA" || return 1 ;;
    esac
    if [ "${SR_MOVED:-0}" = 1 ]; then
        $SR_G -C "$a" commit -q --allow-empty -m moved && $SR_G -C "$a" push -q -f origin HEAD:refs/pull/77/head || return 1
    fi
    $SR_G -C "$a" checkout -q -b sibling "$b0" || return 1
    sr_apply "$a" "${SR_SIB:-none}" || return 1
    $SR_G -C "$a" add -A -- scripts docs .claude limits .pre-commit-config.yaml CLAUDE.md && $SR_G -C "$a" commit -q --allow-empty -m sibling && $SR_G -C "$a" push -q origin HEAD:main || return 1
    return 0
}
sr_run() {
    MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=sr_setup run_mog "$@"
}

echo "== merge-on-green static re-check =="

MERGE_STATIC_RECHECK=0 SR_SIB=wire SR_PR=allow sr_run 0 "R0: gate off, the wire/allow pair merges (the defect)"
assert_audit_has "R0: the off switch is audited" "STATIC-RECHECK off"

SR_SIB=wire SR_PR=allow sr_run 24 "R1: second of a wire/allow pair → exit 24"
assert_audit_has "R1: audited as a static-recheck refusal" "REFUSED reason=static-recheck"
assert_audit_has "R1: audit names the failing check" "failed=test-unwired-hooks"
assert_err_has "R1: stderr names the failing check" "test-unwired-hooks"
assert_clear_not_invoked "R1: nothing mutated before the refusal"
no_merge_call "R1: no merge call"
SR_SIB=allow SR_PR=wire sr_run 24 "R1b: second of an allow/wire pair → exit 24"
no_merge_call "R1b: no merge call"

SR_SIB=clean-a SR_PR=clean-b sr_run 0 "R2: a clean pair merges"
assert_audit_has "R2: audited as a pass" "STATIC-RECHECK ok"
assert_err_has "R2: the wall cost is printed" "static re-check passed"
SR_SIB=none SR_PR=allow sr_run 0 "R3: the lone first member merges"
SR_SIB=none SR_PR=wire sr_run 0 "R3b: the lone wiring member merges"

MERGE_STATIC_RECHECK=0 SR_SIB=wire SR_PR=allow sr_run 0 "R4: MERGE_STATIC_RECHECK=0 → merged"

SR_SIB=conflict-x SR_PR=conflict-y sr_run 0 "R5: a conflicting pair defers, not refused here"
assert_audit_has "R5: audited as skipped on a conflict" "STATIC-RECHECK skipped reason=conflict"

SR_SIB=none SR_PR=sink sr_run 24 "R6: a new host-file read sink → exit 24"
assert_err_has "R6: stderr names the sinks check" "check-host-file-read-sinks"
no_merge_call "R6: no merge call"
SR_SIB=none SR_PR=ledgers sr_run 24 "R6b: a ledgers-registry failure → exit 24"
assert_err_has "R6b: stderr names the ledgers check" "test-ledgers-registry"
if [ -n "$SR_SC_VER" ]; then
    SR_SIB=none SR_PR=lint sr_run 24 "R7: a shell-lint failure → exit 24"
    assert_err_has "R7: stderr names shell-lint" "shell-lint"
    SR_PINREV=v0.0.1.1 SR_SIB=none SR_PR=lint sr_run 0 "R9: shellcheck not the pin → shell-lint skipped"
    assert_err_has "R9: the skip is loud" "shell-lint SKIPPED"
    assert_audit_has "R9: the skip is audited" "skipped=shell-lint"
fi

SR_NOPULL=1 sr_run 24 "R10: PR head unfetchable → exit 24"
no_merge_call "R10: no merge call"
SR_MOVED=1 sr_run 24 "R11: fetched head differs from the certified head → exit 24"
assert_audit_has "R11: audited as a head move" "phase=head-moved"

sr_log_has() { if grep -qF -- "$2" "$LAST_TMP/git-fetch.log" 2>/dev/null; then pass; else fail "$1 (git fetch log lacks '$2')"; fi; }
sr_log_lacks() { if grep -qF -- "$2" "$LAST_TMP/git-fetch.log" 2>/dev/null; then fail "$1 (git fetch log unexpectedly has '$2')"; else pass; fi; }
sr_no_refs() { if [ -z "$(git -C "$LAST_TMP" for-each-ref refs/himmel-mog-static/)" ]; then pass; else fail "$1 (a refs/himmel-mog-static/ ref was left)"; fi; }

MOG_GIT_FETCH_LOG=1 SR_BRANCH=other sr_run 0 "R12d: pull ref at the certified head, branch elsewhere → merged on the pull ref"
sr_pv_d=$(grep -c '^pr view ' "$LAST_GH_LOG"); sr_gh_d=$(grep -c '' "$LAST_GH_LOG")
assert_audit_has "R12d: audited head_ref=pull" "head_ref=pull"
assert_audit_lacks "R12d: no pull= on the pull path" "pull="
sr_log_has "R12d: the pull ref was fetched (the shim is live)" "+refs/pull/77/head:refs/himmel-mog-static/77/head"
sr_log_lacks "R12d: the branch is never fetched when the pull ref matches" "+refs/heads/feat/stub-head:"

MOG_GIT_FETCH_LOG=1 SR_STALE=1 SR_BRANCH=match sr_run 0 "R12a: stale pull ref, branch at the certified head → merged"
assert_audit_has "R12a: audited head_ref=branch with the stale sha" "head_ref=branch pull=$MOG_SETUP_BASE"
assert_err_has "R12a: stderr says the pull ref is stale" "is stale at"
sr_log_has "R12a: the branch was fetched" "+refs/heads/feat/stub-head:refs/himmel-mog-static/77/head"
assert_merge_has "R12a: the merge pins the certified head" "--match-head-commit $MOG_SETUP_SHA"
sr_no_refs "R12a: no static ref left"
if [ "$(grep -c '^pr view ' "$LAST_GH_LOG")" -eq "$sr_pv_d" ]; then pass; else fail "R12a: a pr view call was added"; fi
if [ "$(grep -c '' "$LAST_GH_LOG")" -eq "$sr_gh_d" ]; then pass; else fail "R12a: the gh call count differs from the pull path"; fi

SR_STALE=1 SR_BRANCH=other sr_run 24 "R12b: stale pull ref, branch elsewhere → exit 24"
assert_audit_has "R12b: audited as a branch mismatch" "fallback=branch-mismatch"
no_merge_call "R12b: no merge call"
STUB_CROSS_REPO=true SR_STALE=1 SR_BRANCH=match sr_run 24 "R12c: cross-repository PR → exit 24"
assert_audit_has "R12c: audited as cross-repo" "fallback=cross-repo"
no_merge_call "R12c: no merge call"
SR_STALE=1 sr_run 24 "R12e: stale pull ref, no branch → exit 24"
assert_audit_has "R12e: audited as a failed fetch" "fallback=fetch-failed"
no_merge_call "R12e: no merge call"
STUB_HEAD_BRANCH='bad..name' SR_STALE=1 SR_BRANCH=match sr_run 24 "R12f: a rejected head branch name → exit 24"
assert_audit_has "R12f: audited as a bad ref name" "fallback=bad-ref-name"
no_merge_call "R12f: no merge call"
STUB_HEAD_BRANCH='@{-1}' SR_STALE=1 SR_BRANCH=match sr_run 24 "R12g: a head branch that git rewrites (@{-1}) → exit 24"
if sr_rw=$(git -C "$LAST_TMP" check-ref-format --branch '@{-1}' 2>/dev/null) && [ -n "$sr_rw" ] && [ "$sr_rw" != '@{-1}' ]; then pass; else fail "R12g: control: check-ref-format must rewrite @{-1} in the anchor"; fi
assert_audit_has "R12g: audited as a bad ref name" "fallback=bad-ref-name"
no_merge_call "R12g: no merge call"
STUB_CROSS_REPO='' MOG_GIT_FETCH_LOG=1 SR_STALE=1 SR_BRANCH=match sr_run 13 "R12h: an empty isCrossRepository → exit 13"
assert_audit_has "R12h: audited as malformed meta" "REFUSED reason=malformed-meta"
sr_log_lacks "R12h: nothing is fetched" "+refs/heads/feat/stub-head:"
no_merge_call "R12h: no merge call"
STUB_BASE='main|false' STUB_CROSS_REPO=true MOG_GIT_FETCH_LOG=1 SR_STALE=1 SR_BRANCH=match sr_run 13 "R12m: a | in the base branch shifts the fields so a cross-repo PR reads same-repo → exit 13"
assert_audit_has "R12m: audited as malformed meta" "REFUSED reason=malformed-meta"
assert_audit_lacks "R12m: no fallback is attempted" "head_ref="
sr_log_lacks "R12m: no branch is fetched" "+refs/heads/"
no_merge_call "R12m: no merge call"
STUB_HEAD_BRANCH='-o' SR_STALE=1 SR_BRANCH=match sr_run 24 "R12n: a head branch with a leading - → exit 24"
assert_audit_has "R12n: audited as a bad ref name" "fallback=bad-ref-name"
no_merge_call "R12n: no merge call"
STUB_HEAD_BRANCH='a b' SR_STALE=1 SR_BRANCH=match sr_run 24 "R12o: a head branch with a space → exit 24"
assert_audit_has "R12o: audited as a bad ref name" "fallback=bad-ref-name"
no_merge_call "R12o: no merge call"
SR_SIB=conflict-x SR_PR=conflict-y SR_STALE=1 SR_BRANCH=match sr_run 0 "R12i: stale pull ref, conflicting pair → deferred, not refused"
assert_audit_has "R12i: the conflict skip is audited" "reason=conflict"
assert_audit_has "R12i: the conflict skip names the stale sha" "head_ref=branch pull=$MOG_SETUP_BASE"
MOG_ANCHOR_URL=git@github-work:owner/repo.git SR_STALE=1 SR_BRANCH=match sr_run 24 "R12j: an origin that cannot be parsed → exit 24"
assert_audit_has "R12j: audited as another repo" "fallback=other-repo"
no_merge_call "R12j: no merge call"
SR_NOPULL=1 SR_BRANCH=match sr_run 24 "R12k: no pull ref, a matching branch → still exit 24"
assert_audit_has "R12k: audited as a fetch failure" "phase=fetch"
assert_audit_lacks "R12k: no fallback is attempted" "head_ref="
no_merge_call "R12k: no merge call"
SR_STALE=1 SR_BRANCH=match SR_SIB=wire SR_PR=allow sr_run 24 "R12l: the recheck judges the certified head, not the stale one"
assert_audit_has "R12l: the PR content fails the checks" "failed=test-unwired-hooks"
no_merge_call "R12l: no merge call"
SR_NOCHK=1 sr_run 24 "R13: a missing check script fails closed → exit 24"
assert_err_has "R13: stderr names the missing check" "missing from the merge result"

SR_ALL3="scripts/testing/test-unwired-hooks.sh scripts/observability/test-ledgers-registry.sh scripts/ci/check-host-file-read-sinks.sh"
sr_solo_setup() { git -C "$1" config --local himmel.mergeMode solo && sr_setup "$1"; }
sr_solo_run() { MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=sr_solo_setup run_mog "$@"; }
SR_ABSENT="$SR_ALL3" SR_PR=clean-b sr_solo_run 0 "R13s-a: solo, all three checks absent → merged"
assert_audit_has "R13s-a: unwired-hooks skip audited" "STATIC-RECHECK skipped check=test-unwired-hooks reason=solo-absent"
assert_audit_has "R13s-a: ledgers skip audited" "STATIC-RECHECK skipped check=test-ledgers-registry reason=solo-absent"
assert_audit_has "R13s-a: host-file-read-sinks skip audited" "STATIC-RECHECK skipped check=check-host-file-read-sinks reason=solo-absent"
assert_audit_has "R13s-a: the merge is audited as solo" "mode=solo"
SR_ABSENT="scripts/observability/test-ledgers-registry.sh scripts/ci/check-host-file-read-sinks.sh" SR_SIB=wire SR_PR=allow \
    sr_solo_run 24 "R13s-b: solo, one check present and failing → exit 24"
assert_audit_has "R13s-b: the present check still fails closed" "failed=test-unwired-hooks"
no_merge_call "R13s-b: no merge call"
SR_ABSENT="scripts/ci/check-host-file-read-sinks.sh" SR_PR=clean-b sr_run 24 "R13s-c: not solo, one check absent → exit 24"
assert_err_has "R13s-c: stderr names the missing check" "missing from the merge result"
no_merge_call "R13s-c: no merge call"
SR_DANGLE="scripts/ci/check-host-file-read-sinks.sh" SR_PR=clean-b sr_solo_run 24 "R13s-d: solo, a dangling symlink at the script path is present, not absent → exit 24"
assert_err_has "R13s-d: stderr names the missing check" "missing from the merge result"
no_merge_call "R13s-d: no merge call"

SR_SIB=wire SR_PR=allow sr_run 24 "R14: --dry-run reports the refusal" --dry-run
assert_clear_not_invoked "R14: nothing mutated"

STUB_NWO=other/repo SR_SIB=wire SR_PR=allow sr_run 0 "R18: PR on another repo → merged, recheck skipped"
assert_audit_has "R18: audited as skipped for another repo" "STATIC-RECHECK skipped reason=other-repo"
MOG_ANCHOR_URL=git@gh-alias:owner/repo.git STUB_NWO=other/repo SR_SIB=wire SR_PR=allow sr_run 24 "R18b: unprovable origin → recheck runs, refuses"
STUB_NWO=Owner/Repo SR_SIB=wire SR_PR=allow sr_run 24 "R18c: same repo, other case → recheck runs"

SR_SIB=pref-top SR_PR=pref-end sr_run 24 "R19: a pair under the preface budget alone, over it together → exit 24"
assert_err_has "R19: stderr names the table check" "doc-byte-budgets"
assert_audit_has "R19: audit names the table check" "failed=doc-byte-budgets"
assert_audit_lacks "R19: the pair merges cleanly, so it is judged and not deferred" "reason=conflict"
no_merge_call "R19: no merge call"
SR_SIB=pref-top SR_PR=clean-b sr_run 0 "R19b: sibling-only growth, PR clean → merged"
SR_SIB=clean-a SR_PR=pref-end sr_run 0 "R19b2: PR-only growth, sibling clean → merged"
SR_SIB=cmd-top SR_PR=cmd-end sr_run 24 "R19c: a CLAUDE.md pair over its budget together → exit 24"
assert_err_has "R19c: stderr names the CLAUDE.md check" "claude-md-budget"
assert_audit_has "R19c: audit names the CLAUDE.md check" "failed=claude-md-budget"
assert_audit_lacks "R19c: the pair merges cleanly, so it is judged and not deferred" "reason=conflict"
no_merge_call "R19c: no merge call"
SR_SIB=cmd-top SR_PR=clean-b sr_run 0 "R19c2: sibling-only CLAUDE.md growth → merged"
SR_SIB=clean-a SR_PR=cmd-end sr_run 0 "R19c2b: PR-only CLAUDE.md growth → merged"
CLAUDE_MD_MAX_BYTES=999999 SR_SIB=cmd-top SR_PR=cmd-end sr_run 24 "R19d: CLAUDE_MD_MAX_BYTES in the merging environment does not lift the budget"
BASH_ENV="$SR_DOCS/bashenv.sh" SR_SIB=cmd-top SR_PR=cmd-end sr_run 24 "R19d2: a BASH_ENV file that sets CLAUDE_MD_MAX_BYTES does not lift the budget"
SR_SIB=none SR_PR=doc-row-raised sr_run 0 "R19f: a PR that raises a doc row in its own limits/soft.tsv → merged"
SR_SIB=none SR_PR=tmpl-gone sr_run 24 "R19e: a deleted budgeted doc → exit 24"
assert_err_has "R19e: stderr names the table check" "doc-byte-budgets"
SR_SIB=none SR_PR=cmd-nograph sr_run 24 "R19g: CLAUDE.md without its graphify heading → exit 24"
assert_err_has "R19g: stderr names the CLAUDE.md check" "claude-md-budget"
SR_SIB=none SR_PR=cmd-gone sr_run 24 "R19h: a deleted CLAUDE.md → exit 24"
assert_err_has "R19h: stderr names the CLAUDE.md check" "claude-md-budget"
SR_SIB=none SR_PR=cmd-link sr_run 24 "R19i: a symlinked CLAUDE.md → exit 24"
assert_err_has "R19i: stderr names the CLAUDE.md check" "claude-md-budget"
assert_err_has "R19i: the link is refused before any read" "CLAUDE.md is a symlink in the merge result"
SR_ABSENT="scripts/ci/check-doc-byte-budgets.sh scripts/ci/check-claude-md-budget.sh" SR_PR=clean-b sr_solo_run 0 "R19s: solo, both budget scripts absent → merged"
assert_audit_has "R19s: the table skip is audited" "STATIC-RECHECK skipped check=doc-byte-budgets reason=solo-absent"
assert_audit_has "R19s: the CLAUDE.md skip is audited" "STATIC-RECHECK skipped check=claude-md-budget reason=solo-absent"
SR_ABSENT="scripts/ci/check-claude-md-budget.sh" SR_PR=cmd-link sr_solo_run 0 "R19s2: solo, the checker absent and CLAUDE.md a symlink → skipped, merged"
assert_audit_has "R19s2: the skip is audited" "STATIC-RECHECK skipped check=claude-md-budget reason=solo-absent"

sr_path_without() {
    local d="$1" p f IFS=:
    mkdir -p "$d" || return 1
    for p in $PATH; do
        [ -d "$p" ] || continue
        for f in "$p"/*; do
            { [ -f "$f" ] && [ -x "$f" ]; } || continue
            case "${f##*/}" in timeout|gtimeout) continue ;; esac
            [ -e "$d/${f##*/}" ] || ln -s "$f" "$d/${f##*/}"
        done
    done
}
sr_timeout_stub() {
    mkdir -p "$1" || return 1
    printf '#!/usr/bin/env bash\necho "$1 $2 $3" >> "$SR_TO_LOG"\nshift 3\nexec "$@"\n' > "$1/$2" && chmod +x "$1/$2"
}
SR_NT="$MOG_SUITE_TMP/sr-notimeout"
SR_TO_LOG="$MOG_SUITE_TMP/sr-timeout.log"
export SR_TO_LOG
sr_path_without "$SR_NT"
sr_timeout_stub "$MOG_SUITE_TMP/sr-gt" gtimeout
sr_timeout_stub "$MOG_SUITE_TMP/sr-to" timeout
PATH="$SR_NT" SR_SIB=none SR_PR=clean-b sr_run 24 "R15: neither timeout nor gtimeout on PATH → exit 24"
assert_err_has "R15: stderr names the missing tool" "gtimeout"
assert_audit_has "R15: audited as a missing ceiling tool" "phase=no-timeout"
no_merge_call "R15: no merge call"
: > "$SR_TO_LOG"
PATH="$MOG_SUITE_TMP/sr-gt:$SR_NT" SR_SIB=none SR_PR=clean-b sr_run 0 "R16: gtimeout stands in for timeout → merged"
if grep -q -- '^-k 10 150$' "$SR_TO_LOG"; then pass; else fail "R16: gtimeout was not run with -k 10 150"; fi
: > "$SR_TO_LOG"
PATH="$MOG_SUITE_TMP/sr-to:$SR_NT" SR_SIB=none SR_PR=clean-b sr_run 0 "R17: timeout is run with a kill-after grace → merged"
if grep -q -- '^-k 10 150$' "$SR_TO_LOG"; then pass; else fail "R17: timeout was not run with -k 10 150"; fi

echo
echo "merge-on-green static re-check: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
