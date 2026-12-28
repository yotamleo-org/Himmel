#!/usr/bin/env bash
# evidence: the shell lint reports a test file that copies a system program and passes one that does not; the helper for tests links on macOS and copies elsewhere.
# verify: fix
# mutate: scripts/lint/shell-lint.sh::export COPIED_PROGRAM
# not-shown: the crash on macOS itself, and the changed test files running on macOS, which a stand-in name command imitates here
# not-shown: external ShellCheck diagnostics, skipped so the driver isolates this rule
# shellcheck disable=SC2016  # fixture bodies stay literal
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lint/shell-lint.sh ] || fail "no shell-lint.sh at this ref"

work="$(mktemp -d "${TMPDIR:?}/ev-14426.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$work"' EXIT

lint() { SHELL_LINT_SKIP_SHELLCHECK=1 bash scripts/lint/shell-lint.sh "$@" 2>&1; }
show() {
    local text="${1//"$work/"/}"
    text="${text//"$work"/<work>}"
    printf '%s\n' "${text:-(no output)}" | sed 's/^/  /'
}

{
    printf '%s\n' 'cp "$(command -v bash)" "$d/claude"'
    printf '%s\n' 'cp "$(command -v sleep)" "$d/claude"'
    printf '%s\n' 'cp -p /bin/sh "$d/hook"'
    printf '%s\n' 'cp -- /usr/bin/true "$d/tbin"'
} > "$work/test-old.sh"
{
    printf '%s\n' 'stand_in_program "$(command -v bash)" "$d/claude"'
    printf '%s\n' 'ln -s "$(command -v sleep)" "$d/claude"'
    printf '%s\n' 'cp "$d/stub" "$d/codex"'
} > "$work/test-new.sh"

echo "a test file in the old form:"
old="$(lint "$work/test-old.sh")"; old_rc=$?
show "$old"
echo "a test file in the new form:"
new="$(lint "$work/test-new.sh")"; new_rc=$?
show "$new"

bad=""
[ "$old_rc" -eq 1 ] || bad="$bad old-exit-$old_rc"
for ln in 1 2 3 4; do
    grep -qF "[copied-program] line $ln:" <<< "$old" || bad="$bad missed-line-$ln"
done
[ "$new_rc" -eq 0 ] || bad="$bad new-exit-$new_rc"

changed=(
    scripts/cr/test-panel-first-pass.sh
    scripts/handover/chief-kit/test-chief-kit-e2e.sh
    scripts/handover/chief-kit/test-cr-disposition.sh
    scripts/handover/chief-kit/test-gen-judge-brief.sh
    scripts/handover/chief-kit/test-go.sh
    scripts/handover/chief-kit/test-headed-arm-worker-e.sh
    scripts/handover/chief-kit/test-write-verdict.sh
    scripts/handover/test-arm-resume-bus-rebind.sh
    scripts/handover/test-merge-on-green.sh
    scripts/himmelctl/test/test-operator-gate.sh
    scripts/hooks/test-block-unresolved-cr-merge.sh
    scripts/hooks/test-guard-t3-thread-tools.sh
    scripts/hooks/test-stop-chief-idle-guard.sh
    scripts/ledger/test-ceilings-ledger.sh
    scripts/lib/test-afk-sudo.sh
    scripts/lib/test-go-gate.sh
    scripts/lib/test-ticket-status.sh
    scripts/vm/test-try-install.sh
)
for f in "${changed[@]}"; do
    [ -f "$f" ] || bad="$bad missing-${f##*/}"
done
tree="$(lint "${changed[@]}")"; tree_rc=$?
[ "$tree_rc" -le 1 ] || bad="$bad changed-exit-$tree_rc"
grep -q '^shell-lint: ' <<< "$tree" || bad="$bad changed-unfinished"
found="$(grep -c 'copied-program' <<< "$tree")"
echo "changed test files read: ${#changed[@]}, copied-program findings: $found"
[ "$found" -eq 0 ] || bad="$bad changed-files-$found"

if [ -f scripts/lib/testlib-stand-in-program.sh ]; then
    . scripts/lib/testlib-stand-in-program.sh
    mkdir "$work/mac" "$work/other"
    printf '#!/bin/sh\necho Darwin\n' > "$work/mac/uname"
    printf '#!/bin/sh\necho Linux\n' > "$work/other/uname"
    printf '#!/bin/sh\necho ran\n' > "$work/program"
    chmod +x "$work/mac/uname" "$work/other/uname" "$work/program"
    PATH="$work/mac:$PATH" stand_in_program "$work/program" "$work/on-mac"
    PATH="$work/other:$PATH" stand_in_program "$work/program" "$work/elsewhere"
    mac_kind="file"; [ -L "$work/on-mac" ] && mac_kind="link"
    other_kind="link"; [ -f "$work/elsewhere" ] && [ ! -L "$work/elsewhere" ] && other_kind="file"
    echo "the helper on macOS makes a $mac_kind that says $("$work/on-mac")"
    echo "the helper elsewhere makes a $other_kind that says $("$work/elsewhere")"
    [ "$mac_kind" = link ] && [ "$other_kind" = file ] || bad="$bad helper-kind"
    [ "$("$work/on-mac")" = ran ] && [ "$("$work/elsewhere")" = ran ] || bad="$bad helper-run"
else
    bad="$bad no-helper"
fi

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
