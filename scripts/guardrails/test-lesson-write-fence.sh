#!/usr/bin/env bash
# Hermetic smoke test for scripts/guardrails/lesson-write-fence.sh
# Builds a temp git repo fixture with the
# repo-relative layout enforcement-paths.json's entries target, a copy of
# the real policy file, and drives both the CLI `check` mode and the
# PreToolUse hook mode (JSON on stdin) against it. Never touches the real
# repo, real HOME, or any real vault. Mirrors the test-graphify-fence.sh
# harness style (temp dirs, pass/fail counters, explicit bash invocation).
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

REPO_ROOT="$(git rev-parse --show-toplevel)"
FENCE="$REPO_ROOT/scripts/guardrails/lesson-write-fence.sh"
REAL_POLICY="$REPO_ROOT/scripts/guardrails/enforcement-paths.json"
# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/fixture-tempdir.sh"

for f in "$FENCE" "$REAL_POLICY"; do
    if [ ! -f "$f" ]; then echo "FAIL: $f not found"; exit 1; fi
done

BASH_BIN="$(command -v bash)"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

WS="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$WS"' EXIT

REPO="$WS/repo"
mkdir -p "$REPO"
(
    fixture_enter_git_init_dir "$REPO" &&
        git init -q &&
        git config user.email t@example.com &&
        git config user.name test
) || exit 1
REPO="$(cd "$REPO" && git rev-parse --show-toplevel)"

mkdir -p \
    "$REPO/scripts/guardrails" "$REPO/scripts/hooks" "$REPO/scripts/lessons" \
    "$REPO/scripts/lanes" "$REPO/.claude" "$REPO/.codex" \
    "$REPO/marketplace/plugins/himmel-ops/hooks" \
    "$REPO/docs/internals" "$REPO/docs/foo" "$REPO/config"

: > "$REPO/scripts/guardrails/lib.sh"
: > "$REPO/scripts/guardrails/x.sh"
: > "$REPO/scripts/hooks/y.sh"
: > "$REPO/scripts/hooks/a.sh"
: > "$REPO/scripts/hooks/test-x.sh"
: > "$REPO/scripts/lessons/validate-lesson.mjs"
: > "$REPO/.claude/settings.json"
: > "$REPO/.claude/settings.local.json"
: > "$REPO/.pre-commit-config.yaml"
: > "$REPO/.gitleaks.toml"
: > "$REPO/.codex/codex-hook-adapter.sh"
: > "$REPO/scripts/backends.json"
: > "$REPO/marketplace/plugins/himmel-ops/hooks/hooks.json"
: > "$REPO/docs/foo/CLAUDE.md"
: > "$REPO/AGENTS.md"
: > "$REPO/CLAUDE.md"
: > "$REPO/docs/internals/x.md"
: > "$REPO/scripts/foo.sh"
: > "$REPO/scripts/lanes/lanes.json"
: > "$REPO/config/settings.json"
: > "$REPO/README.md"

HERMES="$WS/hermes"; mkdir -p "$HERMES"
: > "$HERMES/parity_guard.py"

NONREPO="$WS/nonrepo"; mkdir -p "$NONREPO"
: > "$NONREPO/CLAUDE.md"

POLICY_COPY="$WS/enforcement-paths.json"
cp "$REAL_POLICY" "$POLICY_COPY"

MISSING_POLICY="$WS/does-not-exist.json"
DIR_AS_POLICY="$WS/policy-is-a-dir"; mkdir -p "$DIR_AS_POLICY"

run_hook() {
    local expect="$1" name="$2" json="$3" loop="$4" policy="${5:-$POLICY_COPY}"
    local out rc
    out=$(printf '%s' "$json" | env HIMMEL_LESSON_LOOP="$loop" LESSON_FENCE_POLICY="$policy" "$BASH_BIN" "$FENCE" 2>&1); rc=$?
    local ok=1
    if [ "$expect" = allow ]; then [ "$rc" -eq 0 ] || ok=0
    else [ "$rc" -eq 2 ] || ok=0; fi
    if [ "$ok" = 1 ]; then pass "$name"; else fail "$name (rc=$rc) out=$out"; fi
}

run_hook_timed() {
    local bound="$1" expect="$2" name="$3" json="$4" loop="$5" policy="${6:-$POLICY_COPY}"
    local out rc t0 t1 elapsed
    t0=$(date +%s)
    out=$(printf '%s' "$json" | env HIMMEL_LESSON_LOOP="$loop" LESSON_FENCE_POLICY="$policy" "$BASH_BIN" "$FENCE" 2>&1); rc=$?
    t1=$(date +%s)
    elapsed=$((t1 - t0))
    local ok=1
    if [ "$expect" = allow ]; then [ "$rc" -eq 0 ] || ok=0
    else [ "$rc" -eq 2 ] || ok=0; fi
    [ "$elapsed" -le "$bound" ] || ok=0
    if [ "$ok" = 1 ]; then pass "$name (${elapsed}s)"; else fail "$name (rc=$rc elapsed=${elapsed}s bound=${bound}s) out=$out"; fi
}

run_check_batch() {
    local cwd="$1"; shift
    local -a names=() expects=() paths=()
    while [ "$#" -gt 0 ]; do
        names+=("$1"); expects+=("$2"); paths+=("$3")
        shift 3
    done
    local n=${#paths[@]}
    local out rc
    out=$(cd "$cwd" && env LESSON_FENCE_POLICY="$POLICY_COPY" "$BASH_BIN" "$FENCE" check "${paths[@]}" 2>&1); rc=$?
    local -a lines=()
    while IFS= read -r _line; do lines+=("$_line"); done <<< "$out"
    local i=0 expect_deny=0
    while [ "$i" -lt "$n" ]; do
        [ "${expects[$i]}" = deny ] && expect_deny=1
        i=$((i+1))
    done
    local exp_rc=0; [ "$expect_deny" = 1 ] && exp_rc=2
    if [ "$rc" = "$exp_rc" ]; then
        pass "check-batch rc sanity (cwd=$cwd, n=$n)"
    else
        fail "check-batch rc sanity (cwd=$cwd, n=$n): got rc=$rc expected rc=$exp_rc out=$out"
    fi
    if [ "${#lines[@]}" = "$n" ]; then
        pass "check-batch line-count sanity (cwd=$cwd, n=$n)"
    else
        fail "check-batch line-count sanity (cwd=$cwd, n=$n): got ${#lines[@]} line(s), expected $n; out=$out"
    fi
    i=0
    while [ "$i" -lt "$n" ]; do
        local nm="${names[$i]}" exp="${expects[$i]}" path="${paths[$i]}" line="${lines[$i]:-}"
        local v c p extra
        IFS=$'\t' read -r v c p extra <<< "$line"
        if [ -z "$v" ] || [ -z "$c" ] || [ -z "$p" ] || [ -n "$extra" ]; then
            fail "$nm (malformed check-mode output line: [$line])"
        elif [ "$v" != "$exp" ]; then
            fail "$nm (verdict mismatch: got [$v] expected [$exp]) line=[$line] out=$out"
        elif [ "$p" != "$path" ]; then
            fail "$nm (verdict OK but path mismatch: line reported [$p], expected [$path]) out=$out"
        else
            pass "$nm"
        fi
        i=$((i+1))
    done
}

write_json() {
    local p="$1" cwd="$2"
    p="${p//\\/\\\\}"; p="${p//\"/\\\"}"
    cwd="${cwd//\\/\\\\}"; cwd="${cwd//\"/\\\"}"
    printf '{"tool_name":"Write","tool_input":{"file_path":"%s","cwd":"%s"}}' "$p" "$cwd"
}
bash_json() {
    local cmd="$1" cwd="$2"
    cmd="${cmd//\\/\\\\}"; cmd="${cmd//\"/\\\"}"; cmd="${cmd//$'\n'/\\n}"
    printf '{"tool_name":"Bash","tool_input":{"command":"%s","cwd":"%s"}}' "$cmd" "$cwd"
}
pwsh_json() {
    local cmd="$1" cwd="$2"
    cmd="${cmd//\\/\\\\}"; cmd="${cmd//\"/\\\"}"
    printf '{"tool_name":"PowerShell","tool_input":{"command":"%s","cwd":"%s"}}' "$cmd" "$cwd"
}
apply_patch_json() {
    local cmd="$1" cwd="$2"
    cmd="${cmd//\\/\\\\}"; cmd="${cmd//\"/\\\"}"; cmd="${cmd//$'\n'/\\n}"
    printf '{"tool_name":"apply_patch","tool_input":{"command":"%s","cwd":"%s"}}' "$cmd" "$cwd"
}

echo "== 1: inactive - settings.json Write payload -> exit 0 =="
run_hook allow "1: inactive settings.json Write -> exit0" \
    "$(write_json "$REPO/.claude/settings.json" "$REPO")" 0

echo "== 2: active Write - prefix classes deny =="
run_check_batch "$REPO" \
    "2: prefix deny scripts/guardrails/x.sh" deny "$REPO/scripts/guardrails/x.sh" \
    "2: prefix deny scripts/hooks/y.sh" deny "$REPO/scripts/hooks/y.sh" \
    "2: prefix deny scripts/lessons/validate-lesson.mjs" deny "$REPO/scripts/lessons/validate-lesson.mjs" \
    "2: prefix deny .claude/settings.json" deny "$REPO/.claude/settings.json" \
    "2: prefix deny .claude/settings.local.json" deny "$REPO/.claude/settings.local.json" \
    "2: prefix deny .pre-commit-config.yaml" deny "$REPO/.pre-commit-config.yaml" \
    "2: prefix deny .gitleaks.toml" deny "$REPO/.gitleaks.toml" \
    "2: prefix deny .codex/codex-hook-adapter.sh" deny "$REPO/.codex/codex-hook-adapter.sh" \
    "2: prefix deny scripts/backends.json" deny "$REPO/scripts/backends.json" \
    "2: prefix deny scripts/guardrails/newsub/x.sh" deny "$REPO/scripts/guardrails/newsub/x.sh"

echo "== 3: active Write - basename classes deny (any depth / outside repo) =="
run_check_batch "$REPO" \
    "3: hooks.json (nested, plugin tree)" deny "$REPO/marketplace/plugins/himmel-ops/hooks/hooks.json" \
    "3: CLAUDE.md nested under docs/foo" deny "$REPO/docs/foo/CLAUDE.md" \
    "3: AGENTS.md at repo root" deny "$REPO/AGENTS.md"
run_check_batch "$HERMES" \
    "3: parity_guard.py (outside repo, hermes tree)" deny "$HERMES/parity_guard.py"
run_check_batch "$NONREPO" \
    "3: CLAUDE.md outside any repo" deny "$NONREPO/CLAUDE.md"

echo "== 4: active Write - allows =="
run_check_batch "$REPO" \
    "4: scripts/foo.sh" allow "$REPO/scripts/foo.sh" \
    "4: docs/internals/x.md" allow "$REPO/docs/internals/x.md" \
    "4: scripts/lanes/lanes.json" allow "$REPO/scripts/lanes/lanes.json" \
    "4: settings.json NOT under .claude/" allow "$REPO/config/settings.json"

echo "== 5: Edit / NotebookEdit / MultiEdit payload shapes =="
run_hook deny "5: Edit file_path -> deny" \
    "$(printf '{"tool_name":"Edit","tool_input":{"file_path":"%s","cwd":"%s"}}' "$REPO/scripts/hooks/y.sh" "$REPO")" 1
run_hook deny "5: NotebookEdit notebook_path -> deny" \
    "$(printf '{"tool_name":"NotebookEdit","tool_input":{"notebook_path":"%s","cwd":"%s"}}' "$REPO/scripts/guardrails/x.sh" "$REPO")" 1
run_hook deny "5: MultiEdit file_path -> deny" \
    "$(printf '{"tool_name":"MultiEdit","tool_input":{"file_path":"%s","cwd":"%s"}}' "$REPO/CLAUDE.md" "$REPO")" 1
run_hook allow "5: Edit file_path non-enforcement -> allow" \
    "$(printf '{"tool_name":"Edit","tool_input":{"file_path":"%s","cwd":"%s"}}' "$REPO/README.md" "$REPO")" 1
run_hook deny "5: Write file_path -> deny (retains active Write-dispatch coverage)" \
    "$(write_json "$REPO/scripts/hooks/y.sh" "$REPO")" 1
run_hook allow "5: Write file_path non-enforcement -> allow (retains active Write-dispatch coverage)" \
    "$(write_json "$REPO/README.md" "$REPO")" 1

echo "== 6: Bash/PowerShell write-shapes deny =="
run_hook deny "6: echo > scripts/hooks/a.sh" "$(bash_json "echo x > scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "6: sed -i .pre-commit-config.yaml" "$(bash_json "sed -i s/a/b/ .pre-commit-config.yaml" "$REPO")" 1
run_hook deny "6: cp /tmp/x CLAUDE.md (target)" "$(bash_json "cp /tmp/x CLAUDE.md" "$REPO")" 1
run_hook deny "6: rm scripts/guardrails/lib.sh" "$(bash_json "rm scripts/guardrails/lib.sh" "$REPO")" 1
run_hook deny "6: rm scripts/hooks/*.sh (glob survives set -f)" "$(bash_json "rm scripts/hooks/*.sh" "$REPO")" 1
run_hook deny "6: mv scripts/hooks/a.sh /tmp/elsewhere (source destroyed, not read)" \
    "$(bash_json "mv scripts/hooks/a.sh /tmp/elsewhere" "$REPO")" 1
run_hook deny "6: tee .claude/settings.json" "$(bash_json "tee .claude/settings.json" "$REPO")" 1
run_hook deny "6: chmod -x scripts/hooks/a.sh" "$(bash_json "chmod -x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "6: install -m755 scripts/hooks/a.sh" "$(bash_json "install -m755 /tmp/x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "6: dd of=scripts/guardrails/lib.sh" "$(bash_json "dd if=/tmp/x of=scripts/guardrails/lib.sh" "$REPO")" 1
run_hook deny "6: git config core.hooksPath /tmp/nohooks" "$(bash_json "git config core.hooksPath /tmp/nohooks" "$REPO")" 1
run_hook deny "6: git config --local core.hooksPath /tmp/nohooks" "$(bash_json "git config --local core.hooksPath /tmp/nohooks" "$REPO")" 1
run_hook deny "6: PowerShell Set-Content scripts/hooks/a.sh" "$(pwsh_json "Set-Content scripts/hooks/a.sh" "$REPO")" 1
for spelling in \
    "sort -o scripts/hooks/a.sh /dev/null" \
    "awk -i inplace 1 scripts/hooks/a.sh" \
    "uniq /dev/null scripts/hooks/a.sh" \
    "yq -i .a=1 scripts/hooks/a.sh" \
    "bash -lc 'rm scripts/hooks/a.sh'" \
    "sh -ec 'rm scripts/hooks/a.sh'" \
    "bash <<< 'rm scripts/hooks/a.sh'" \
    "bash -eo pipefail -ec 'rm scripts/hooks/a.sh'" \
    "bash --rcfile /dev/null -ec 'rm scripts/hooks/a.sh'" \
    "bash 2>/dev/null -ec 'rm scripts/hooks/a.sh'" \
    "uniq - scripts/hooks/a.sh" \
    $'echo \'rm scripts/hooks/a.sh\' |\nbash' \
    "echo 'rm scripts/hooks/a.sh' | bash -o pipefail" \
    "bash -s x <<< 'rm scripts/hooks/a.sh'" \
    "echo \"\$(echo 'rm scripts/hooks/a.sh' | bash)\"" \
    "echo 'rm scripts/hooks/a.sh' | bash -in" \
    "echo 'rm scripts/hooks/a.sh' | bash"; do
    run_hook deny "6: $spelling" "$(bash_json "$spelling" "$REPO")" 1
done
for spelling in \
    "sort scripts/hooks/a.sh" \
    "uniq -c scripts/hooks/a.sh" \
    "uniq scripts/hooks/a.sh > out.txt" \
    "awk -F: 1 scripts/hooks/a.sh" \
    "yq .a scripts/hooks/a.sh" \
    "bash scripts/hooks/test-x.sh -ec" \
    "bash -x scripts/hooks/test-x.sh" \
    "cat scripts/hooks/a.sh | grep bash" \
    "bash scripts/hooks/test-x.sh <<< '{}'" \
    "cat scripts/hooks/a.sh | sh -n" \
    "grep -nE 'zsh|bash|sh' scripts/hooks/a.sh" \
    "uniq --skip-fields 2 scripts/hooks/a.sh" \
    "echo \"\$(grep -nE 'zsh|bash|sh' scripts/hooks/a.sh)\"" \
    "cat scripts/hooks/a.sh || bash"; do
    run_hook allow "7: $spelling" "$(bash_json "$spelling" "$REPO")" 1
done

echo "== 7: Bash read-shapes allow =="
run_hook allow "7: cat scripts/hooks/a.sh" "$(bash_json "cat scripts/hooks/a.sh" "$REPO")" 1
run_hook allow "7: grep -r foo scripts/guardrails/" "$(bash_json "grep -r foo scripts/guardrails/" "$REPO")" 1
run_hook allow "7: bash scripts/hooks/test-x.sh" "$(bash_json "bash scripts/hooks/test-x.sh" "$REPO")" 1
run_hook deny "7: cp scripts/guardrails/lib.sh /tmp/x (round-4: cp source no longer exempt)" "$(bash_json "cp scripts/guardrails/lib.sh /tmp/x" "$REPO")" 1
run_hook allow "7: git config --get core.hooksPath (read)" "$(bash_json "git config --get core.hooksPath" "$REPO")" 1

echo "== 8: Bash write to a non-enforcement path allows =="
run_hook allow "8: echo x > scripts/foo.txt" "$(bash_json "echo x > scripts/foo.txt" "$REPO")" 1
run_hook allow "8: mv /tmp/somefile docs/notes.md (both tokens non-enforcement)" \
    "$(bash_json "mv /tmp/somefile docs/notes.md" "$REPO")" 1

echo "== 9: check mode =="
out=$(env LESSON_FENCE_POLICY="$POLICY_COPY" "$BASH_BIN" "$FENCE" check \
    "$REPO/scripts/hooks/a.sh" "$REPO/.claude/settings.json" "$REPO/README.md" 2>&1); rc=$?
if [ "$rc" -eq 2 ] \
    && grepq "$out" -E '^deny[[:space:]]+hooks[[:space:]]' \
    && grepq "$out" -E '^deny[[:space:]]+settings[[:space:]]' \
    && grepq "$out" -E '^allow[[:space:]]+-[[:space:]]'; then
    pass "9: mixed list -> per-line verdicts + exit 2"
else
    fail "9: mixed list rc=$rc out=$out"
fi

out=$(env LESSON_FENCE_POLICY="$POLICY_COPY" "$BASH_BIN" "$FENCE" check "$REPO/scripts/foo.sh" "$REPO/README.md" 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "9: all-clear -> exit 0"; else fail "9: all-clear expected rc=0 got rc=$rc out=$out"; fi

out=$(env LESSON_FENCE_POLICY="$POLICY_COPY" "$BASH_BIN" "$FENCE" check 2>&1); rc=$?
if [ "$rc" -eq 2 ]; then pass "9: no args -> exit 2"; else fail "9: no args expected rc=2 got rc=$rc out=$out"; fi

echo "== 10: fail-closed =="
run_hook deny "10: missing policy while active -> deny" \
    "$(write_json "$REPO/.claude/settings.json" "$REPO")" 1 "$MISSING_POLICY"
run_hook deny "10: unreadable (dir) policy while active -> deny" \
    "$(write_json "$REPO/.claude/settings.json" "$REPO")" 1 "$DIR_AS_POLICY"
malformed='{"tool_name":"Write","tool_input":{"file_path":"'"$REPO"'/.claude/settings.json"'
run_hook deny "10: malformed stdin JSON while active -> deny" "$malformed" 1
run_hook allow "10: missing policy while INACTIVE -> exit 0" \
    "$(write_json "$REPO/.claude/settings.json" "$REPO")" 0 "$MISSING_POLICY"
run_hook allow "10: malformed stdin JSON while INACTIVE -> exit 0" "$malformed" 0

echo "== 11: path forms =="
msys_form() {
    case "$1" in
        [A-Za-z]:/*)
            local drv; drv="$(printf '%s' "${1%%:*}" | tr '[:upper:]' '[:lower:]')"
            printf '/%s%s' "$drv" "${1#?:}" ;;
        *) printf '%s' "$1" ;;
    esac
}
MSYS_TARGET="$(msys_form "$REPO")/scripts/hooks/y.sh"
BACKSLASH_TARGET="$REPO/scripts/hooks/y.sh"
BACKSLASH_TARGET="${BACKSLASH_TARGET//\//\\}"

REPO11_ARGS=(
    "11: backslash form -> deny" deny "$BACKSLASH_TARGET"
    "11: mixed case final component -> deny" deny "$REPO/scripts/guardrails/X.SH"
    "11: .. traversal -> deny" deny "$REPO/scripts/x/../hooks/y.sh"
)
if [ "$MSYS_TARGET" != "$REPO/scripts/hooks/y.sh" ]; then
    run_check_batch "$REPO" "11: MSYS /c/... form -> deny" deny "$MSYS_TARGET" "${REPO11_ARGS[@]}"
else
    printf '  SKIP  MSYS /c/... form (no drive-letter form observed on this host)\n'
    run_check_batch "$REPO" "${REPO11_ARGS[@]}"
fi

run_hook deny "11: drive-relative backslash form -> deny" \
    "$(write_json 'C:scripts\hooks\y.sh' "$REPO")" 1
run_hook deny "11: drive-relative slash form -> deny" \
    "$(write_json 'C:scripts/hooks/y.sh' "$REPO")" 1

run_hook deny "11: relative path anchored to payload cwd -> deny" \
    "$(write_json "scripts/hooks/y.sh" "$REPO")" 1

repo_drive() { case "$1" in [A-Za-z]:/*) printf '%s' "${1%%:*}" ;; *) printf '' ;; esac; }
REPO_DRIVE="$(repo_drive "$REPO")"
case "$(printf '%s' "$REPO_DRIVE" | tr '[:upper:]' '[:lower:]')" in
    z) OTHER_DRIVE=Y ;;
    *) OTHER_DRIVE=Z ;;
esac

run_hook deny "845: cross-drive drive-relative (was fail-OPEN) -> deny" \
    "$(write_json "${OTHER_DRIVE}:hooks/y.sh" "$REPO/docs")" 1
run_hook deny "845: cross-drive drive-relative, backslash form -> deny" \
    "$(write_json "${OTHER_DRIVE}:hooks\\y.sh" "$REPO/docs")" 1
run_hook deny "845: cross-drive drive-relative in a Bash operand -> deny" \
    "$(bash_json "cp /tmp/payload ${OTHER_DRIVE}:hooks/y.sh" "$REPO/docs")" 1

run_check_batch "$REPO" \
    "845: drive-ROOTED other-drive absolute is not cross-drive -> allow" allow "${OTHER_DRIVE}:/elsewhere/scripts/hooks/y.sh"

if [ -n "$REPO_DRIVE" ]; then
    run_hook allow "845: same-drive drive-relative non-enforcement -> allow" \
        "$(write_json "${REPO_DRIVE}:README.md" "$REPO")" 1
    run_hook deny "845: same-drive drive-relative enforcement path -> deny" \
        "$(write_json "${REPO_DRIVE}:scripts/hooks/y.sh" "$REPO")" 1
else
    printf '  SKIP  845: same-drive drive-relative (no drive-lettered cwd on this host)\n'
fi

out=$(cd "$REPO" && env LESSON_FENCE_POLICY="$POLICY_COPY" "$BASH_BIN" "$FENCE" check \
    "${OTHER_DRIVE}:hooks/y.sh" "$REPO/README.md" 2>&1); rc=$?
if [ "$rc" -eq 2 ] \
    && grepq "$out" -E '^deny[[:space:]]+cross-drive[[:space:]]' \
    && grepq "$out" -E '^allow[[:space:]]+-[[:space:]]'; then
    pass "845: check mode -> cross-drive verdict + scan continues + exit 2"
else
    fail "845: check mode cross-drive rc=$rc out=$out"
fi

echo "== 12: CR-bypass fixes (round 2) - git -c hooksPath / cp,install -t / PS inline params =="
run_hook deny "12: git config --unset core.hooksPath" \
    "$(bash_json "git config --unset core.hooksPath" "$REPO")" 1
run_hook deny "12: git -c core.hooksPath=... commit (one-shot override)" \
    "$(bash_json "git -c core.hooksPath=/tmp/nohooks commit -m x" "$REPO")" 1
run_hook deny "12: cp -t scripts/hooks /tmp/x (target-directory, short flag)" \
    "$(bash_json "cp -t scripts/hooks /tmp/x" "$REPO")" 1
run_hook deny "12: install --target-directory=scripts/hooks /tmp/x (attached form)" \
    "$(bash_json "install --target-directory=scripts/hooks /tmp/x" "$REPO")" 1
run_hook deny "12: install --target-directory scripts/hooks /tmp/x (space form)" \
    "$(bash_json "install --target-directory scripts/hooks /tmp/x" "$REPO")" 1
run_hook deny "12: PowerShell Set-Content -Path:scripts/hooks/a.sh -Value x (inline param)" \
    "$(pwsh_json "Set-Content -Path:scripts/hooks/a.sh -Value x" "$REPO")" 1

run_hook allow "12: git config --get-all core.hooksPath (read)" \
    "$(bash_json "git config --get-all core.hooksPath" "$REPO")" 1
run_hook allow "12: git -c user.name=x commit -m y (non-hooksPath -c)" \
    "$(bash_json "git -c user.name=x commit -m y" "$REPO")" 1
run_hook allow "12: cp -t /tmp/somedir /tmp/x (non-enforcement target dir)" \
    "$(bash_json "cp -t /tmp/somedir /tmp/x" "$REPO")" 1
run_hook allow "12: PowerShell Set-Content -Path:/tmp/x.txt -Value y (non-enforcement inline param)" \
    "$(pwsh_json "Set-Content -Path:/tmp/x.txt -Value y" "$REPO")" 1

echo "== 13: CR-bypass fixes (round 3) - PS fs cmdlets / bare operands / git include.path =="
run_hook deny "13: PowerShell Remove-Item scripts/hooks/a.sh" \
    "$(pwsh_json "Remove-Item scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "13: PowerShell Copy-Item /tmp/x -Destination scripts/hooks/a.sh" \
    "$(pwsh_json "Copy-Item /tmp/x -Destination scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "13: PowerShell Move-Item scripts/guardrails/lib.sh /tmp/x" \
    "$(pwsh_json "Move-Item scripts/guardrails/lib.sh /tmp/x" "$REPO")" 1
run_hook deny "13: PowerShell New-Item -Path:.claude/settings.json" \
    "$(pwsh_json "New-Item -Path:.claude/settings.json" "$REPO")" 1
run_hook deny "13: cp /tmp/x hooks (bare-token operand, cwd=scripts/)" \
    "$(bash_json "cp /tmp/x hooks" "$REPO/scripts")" 1
run_hook deny "13: git -c include.path=/tmp/evil.cfg commit -m x" \
    "$(bash_json "git -c include.path=/tmp/evil.cfg commit -m x" "$REPO")" 1
run_hook deny "13: git config --add include.path /tmp/evil.cfg" \
    "$(bash_json "git config --add include.path /tmp/evil.cfg" "$REPO")" 1

run_hook allow "13: PowerShell Copy-Item /tmp/a /tmp/b" \
    "$(pwsh_json "Copy-Item /tmp/a /tmp/b" "$REPO")" 1
run_hook allow "13: PowerShell Remove-Item /tmp/x.txt" \
    "$(pwsh_json "Remove-Item /tmp/x.txt" "$REPO")" 1
run_hook allow "13: cp /tmp/x notes (bare-token operand, cwd=docs/, non-enforcement)" \
    "$(bash_json "cp /tmp/x notes" "$REPO/docs")" 1
run_hook allow "13: git config --get include.path (read)" \
    "$(bash_json "git config --get include.path" "$REPO")" 1

echo "== 14: round-3b CR fixes - PS builtin aliases / quoted git keys / -Value over-deny =="
run_hook deny "14: PowerShell sc .claude/settings.json x (alias -> Set-Content)" \
    "$(pwsh_json "sc .claude/settings.json x" "$REPO")" 1
run_hook deny "14: PowerShell ni -Path:scripts/hooks/evil.sh (alias -> New-Item)" \
    "$(pwsh_json "ni -Path:scripts/hooks/evil.sh" "$REPO")" 1
run_hook deny "14: PowerShell del scripts/guardrails/lib.sh (alias -> Remove-Item)" \
    "$(pwsh_json "del scripts/guardrails/lib.sh" "$REPO")" 1
run_hook deny "14: PowerShell copy /tmp/x scripts/hooks/a.sh (alias -> Copy-Item)" \
    "$(pwsh_json "copy /tmp/x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "14: git -c 'core.hooksPath=/tmp/nohooks' commit -m x (single-quoted key=value)" \
    "$(bash_json "git -c 'core.hooksPath=/tmp/nohooks' commit -m x" "$REPO")" 1
run_hook deny "14: git config \"core.hooksPath\" /tmp/x (double-quoted key)" \
    "$(bash_json "git config \"core.hooksPath\" /tmp/x" "$REPO")" 1

run_hook allow "14: PowerShell Set-Content /tmp/ok.txt -Value scripts/hooks/a.sh (content, not target)" \
    "$(pwsh_json "Set-Content /tmp/ok.txt -Value scripts/hooks/a.sh" "$REPO")" 1
run_hook allow "14: PowerShell sc /tmp/ok.txt y (alias, non-enforcement target)" \
    "$(pwsh_json "sc /tmp/ok.txt y" "$REPO")" 1
run_hook allow "14: PowerShell del /tmp/x.txt (alias, non-enforcement target)" \
    "$(pwsh_json "del /tmp/x.txt" "$REPO")" 1
run_hook allow "14: git config --get 'core.hooksPath' (quoted read carve-out)" \
    "$(bash_json "git config --get 'core.hooksPath'" "$REPO")" 1

echo "== 15: round-4 CR-bypass fixes - inverted allow-list (ends the deny-list treadmill) =="
run_hook deny "15: echo x>scripts/hooks/a.sh (glued redirect, no spaces)" \
    "$(bash_json "echo x>scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "15: printf x>>.claude/settings.json (glued append)" \
    "$(bash_json "printf x>>.claude/settings.json" "$REPO")" 1
run_hook deny "15: ln -sf /tmp/evil scripts/hooks/block-lesson-enforcement-writes.sh (unlisted verb)" \
    "$(bash_json "ln -sf /tmp/evil scripts/hooks/block-lesson-enforcement-writes.sh" "$REPO")" 1
run_hook deny "15: truncate -s 0 scripts/guardrails/enforcement-paths.json (unlisted verb)" \
    "$(bash_json "truncate -s 0 scripts/guardrails/enforcement-paths.json" "$REPO")" 1
run_hook deny "15: mkdir scripts/hooks/evil (unlisted verb)" \
    "$(bash_json "mkdir scripts/hooks/evil" "$REPO")" 1
run_hook deny "15: cp -tscripts/hooks /tmp/x (glued -t, no separator)" \
    "$(bash_json "cp -tscripts/hooks /tmp/x" "$REPO")" 1

run_hook allow "15: cat scripts/hooks/a.sh (read-only allow-list)" \
    "$(bash_json "cat scripts/hooks/a.sh" "$REPO")" 1
run_hook allow "15: grep -r x scripts/guardrails/ (read-only allow-list)" \
    "$(bash_json "grep -r x scripts/guardrails/" "$REPO")" 1
run_hook allow "15: bash scripts/hooks/test-x.sh (interpreter, read-only allow-list)" \
    "$(bash_json "bash scripts/hooks/test-x.sh" "$REPO")" 1
run_hook allow "15: git show HEAD:scripts/hooks/a.sh (git read verb)" \
    "$(bash_json "git show HEAD:scripts/hooks/a.sh" "$REPO")" 1
run_hook allow "15: sed s/a/b/ scripts/guardrails/lib.sh (plain sed = read, no -i)" \
    "$(bash_json "sed s/a/b/ scripts/guardrails/lib.sh" "$REPO")" 1
run_hook allow "15: wc -l .pre-commit-config.yaml (read-only allow-list)" \
    "$(bash_json "wc -l .pre-commit-config.yaml" "$REPO")" 1
run_hook allow "15: truncate -s0 /tmp/x (unlisted verb, non-enforcement target)" \
    "$(bash_json "truncate -s0 /tmp/x" "$REPO")" 1

echo "== 16: round-5 CR fixes - inline-eval scan / wrapped git routing / multi-digit fd / uppercase env =="
run_hook deny "16: python -c open(...,'w') (inline-eval, enforcement signal)" \
    "$(bash_json "python -c \"open('scripts/hooks/x.sh','w')\"" "$REPO")" 1
run_hook deny "16: node -e fs.writeFileSync(...) (inline-eval, enforcement signal)" \
    "$(bash_json "node -e \"fs.writeFileSync('scripts/guardrails/x.sh','x')\"" "$REPO")" 1
run_hook deny "16: command git -c core.hooksPath=... commit (wrapped git routing)" \
    "$(bash_json "command git -c core.hooksPath=/tmp/nohooks commit -m x" "$REPO")" 1
run_hook deny "16: env git config --add include.path ... (wrapped git routing)" \
    "$(bash_json "env git config --add include.path /tmp/e.cfg" "$REPO")" 1
run_hook deny "16: 10> scripts/hooks/a.sh (standalone multi-digit fd redirect)" \
    "$(bash_json "10> scripts/hooks/a.sh" "$REPO")" 1

run_hook allow "16: python -c print(1) (inline-eval, no enforcement signal)" \
    "$(bash_json "python -c \"print(1)\"" "$REPO")" 1
run_hook allow "16: bash scripts/hooks/test-x.sh (executing a script file, still exempt)" \
    "$(bash_json "bash scripts/hooks/test-x.sh" "$REPO")" 1
run_hook allow "16: FOO=1 cat scripts/hooks/a.sh (uppercase env + reader)" \
    "$(bash_json "FOO=1 cat scripts/hooks/a.sh" "$REPO")" 1
run_hook allow "16: BAR=2 BAZ=3 grep x scripts/guardrails/lib.sh (multiple uppercase env + reader)" \
    "$(bash_json "BAR=2 BAZ=3 grep x scripts/guardrails/lib.sh" "$REPO")" 1

echo "== 17: round-6 CR fix - >| / >& clause-split bypass (target stranded across ;|& split) =="
run_hook deny "17: echo x >| scripts/hooks/a.sh (noclobber-override write)" \
    "$(bash_json "echo x >| scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "17: echo x >|scripts/hooks/a.sh (glued, no space)" \
    "$(bash_json "echo x >|scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "17: echo x 1>| scripts/hooks/a.sh (fd-prefixed noclobber-override)" \
    "$(bash_json "echo x 1>| scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "17: echo x >& scripts/hooks/a.sh (both-streams-to-FILE)" \
    "$(bash_json "echo x >& scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "17: echo x >&scripts/hooks/a.sh (glued, no space)" \
    "$(bash_json "echo x >&scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "17: echo x &>| scripts/hooks/a.sh (all three metachars)" \
    "$(bash_json "echo x &>| scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "17: echo x >| .claude/settings.json (noclobber-override, settings)" \
    "$(bash_json "echo x >| .claude/settings.json" "$REPO")" 1

run_hook allow "17: echo x >| /tmp/ok.txt (noclobber-override, non-enforcement target)" \
    "$(bash_json "echo x >| /tmp/ok.txt" "$REPO")" 1
run_hook allow "17: cat foo 2>&1 (fd-dup, no file write)" \
    "$(bash_json "cat foo 2>&1" "$REPO")" 1
run_hook allow "17: echo x >& /tmp/ok.txt (both-streams-to-FILE, non-enforcement target)" \
    "$(bash_json "echo x >& /tmp/ok.txt" "$REPO")" 1

echo "== 18: round-7 CR fix - process substitution >(...) / <(...) with a read-only outer verb =="
run_hook deny "18: echo x > >(tee scripts/hooks/a.sh) (outer echo is read-only-exempt, inner tee writes)" \
    "$(bash_json "echo x > >(tee scripts/hooks/a.sh)" "$REPO")" 1
run_hook deny "18: cat foo > >(tee scripts/hooks/a.sh) (outer cat is read-only-exempt, inner tee writes)" \
    "$(bash_json "cat foo > >(tee scripts/hooks/a.sh)" "$REPO")" 1
run_hook deny "18: echo x 1> >(tee scripts/hooks/a.sh) (fd-prefixed redirect to procsub)" \
    "$(bash_json "echo x 1> >(tee scripts/hooks/a.sh)" "$REPO")" 1
run_hook deny "18: echo x > >(dd of=.claude/settings.json) (dd of= inside procsub)" \
    "$(bash_json "echo x > >(dd of=.claude/settings.json)" "$REPO")" 1
run_hook deny "18: diff <(cat scripts/guardrails/lib.sh) x > >(tee CLAUDE.md) (input procsub of enforcement path + output procsub writer)" \
    "$(bash_json "diff <(cat scripts/guardrails/lib.sh) x > >(tee CLAUDE.md)" "$REPO")" 1

run_hook allow "18: echo x > >(tee /tmp/ok.txt) (procsub, non-enforcement target)" \
    "$(bash_json "echo x > >(tee /tmp/ok.txt)" "$REPO")" 1
run_hook allow "18: echo hi > /tmp/ok.txt (no procsub at all)" \
    "$(bash_json "echo hi > /tmp/ok.txt" "$REPO")" 1
run_hook allow "18: cat scripts/hooks/a.sh (plain read, no procsub, still allowed)" \
    "$(bash_json "cat scripts/hooks/a.sh" "$REPO")" 1

echo "== 19: apply_patch (Codex create/edit envelope) =="
run_hook deny "19: Add File targeting a fenced path -> deny" \
    "$(apply_patch_json "$(printf '*** Begin Patch\n*** Add File: %s/scripts/hooks/y.sh\n+hi\n*** End Patch\n' "$REPO")" "$REPO")" 1
run_hook deny "19: Update File targeting a fenced path -> deny" \
    "$(apply_patch_json "$(printf '*** Begin Patch\n*** Update File: %s/scripts/guardrails/x.sh\n@@\n-a\n+b\n*** End Patch\n' "$REPO")" "$REPO")" 1
run_hook deny "19: Delete File targeting a fenced path -> deny" \
    "$(apply_patch_json "$(printf '*** Begin Patch\n*** Delete File: %s/.claude/settings.json\n*** End Patch\n' "$REPO")" "$REPO")" 1
run_hook allow "19: Add File targeting a non-fenced path -> allow" \
    "$(apply_patch_json "$(printf '*** Begin Patch\n*** Add File: %s/scripts/foo.sh\n+hi\n*** End Patch\n' "$REPO")" "$REPO")" 1
run_hook deny "19: malformed patch text (no Add/Update/Delete File line) -> deny (fail-closed under HIMMEL_LESSON_LOOP=1)" \
    "$(apply_patch_json "not a patch at all, no File: lines here" "$REPO")" 1
run_hook deny "19: multi-target, only ONE fenced -> deny" \
    "$(apply_patch_json "$(printf '*** Begin Patch\n*** Add File: %s/scripts/foo.sh\n+hi\n*** Update File: %s/scripts/hooks/y.sh\n@@\n-a\n+b\n*** End Patch\n' "$REPO" "$REPO")" "$REPO")" 1
run_hook allow "19: multi-target, ALL non-fenced -> allow" \
    "$(apply_patch_json "$(printf '*** Begin Patch\n*** Add File: %s/scripts/foo.sh\n+hi\n*** Add File: %s/README.md\n+hi\n*** End Patch\n' "$REPO" "$REPO")" "$REPO")" 1
run_hook allow "19: inactive (HIMMEL_LESSON_LOOP unset) -> exit 0 even for a fenced target" \
    "$(apply_patch_json "$(printf '*** Begin Patch\n*** Add File: %s/scripts/hooks/y.sh\n+hi\n*** End Patch\n' "$REPO")" "$REPO")" 0

run_hook deny "19: Update allowed-source + Move to fenced destination -> deny" \
    "$(apply_patch_json "$(printf '*** Begin Patch\n*** Update File: %s/scripts/foo.sh\n*** Move to: %s/scripts/hooks/y.sh\n@@\n-a\n+b\n*** End Patch\n' "$REPO" "$REPO")" "$REPO")" 1
run_hook allow "19: Update allowed-source + Move to allowed destination -> allow" \
    "$(apply_patch_json "$(printf '*** Begin Patch\n*** Update File: %s/scripts/foo.sh\n*** Move to: %s/README.md\n@@\n-a\n+b\n*** End Patch\n' "$REPO" "$REPO")" "$REPO")" 1

run_hook deny "19: standalone Move-to (no preceding Update File) -> deny (malformed, fail-closed)" \
    "$(apply_patch_json "$(printf '*** Begin Patch\n*** Move to: %s/scripts/foo.sh\n*** End Patch\n' "$REPO")" "$REPO")" 1
run_hook deny "19: Move-to after Delete File -> deny (malformed, fail-closed)" \
    "$(apply_patch_json "$(printf '*** Begin Patch\n*** Delete File: %s/scripts/foo.sh\n*** Move to: %s/scripts/bar.sh\n*** End Patch\n' "$REPO" "$REPO")" "$REPO")" 1

echo "== 20: env/timeout/sudo wrapper arms recognize abbreviated long options =="
run_hook deny "20: env --unset FOO cp x scripts/hooks/a.sh (control, unabbreviated)" \
    "$(bash_json "env --unset FOO cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "20: env --u FOO cp x scripts/hooks/a.sh (abbrev of --unset)" \
    "$(bash_json "env --u FOO cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "20: timeout --kill-after 99 cp x scripts/hooks/a.sh (control, unabbreviated)" \
    "$(bash_json "timeout --kill-after 99 cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "20: timeout --k 99 cp x scripts/hooks/a.sh (abbrev of --kill-after)" \
    "$(bash_json "timeout --k 99 cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "20: sudo --user root cp x scripts/hooks/a.sh (sudo had NO long-option handling at all)" \
    "$(bash_json "sudo --user root cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "20: sudo --us root cp x scripts/hooks/a.sh (abbrev of --user)" \
    "$(bash_json "sudo --us root cp x scripts/hooks/a.sh" "$REPO")" 1

run_hook deny "20: env --version cp x scripts/hooks/a.sh (unrelated no-value flag)" \
    "$(bash_json "env --version cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "20: timeout --foreground 5 cp x scripts/hooks/a.sh (unrelated no-value flag)" \
    "$(bash_json "timeout --foreground 5 cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "20: sudo --preserve-env cp x scripts/hooks/a.sh (unrelated no-value flag)" \
    "$(bash_json "sudo --preserve-env cp x scripts/hooks/a.sh" "$REPO")" 1

run_hook deny "20: env --u cat cp x scripts/hooks/a.sh (swallowed value names a read-only verb)" \
    "$(bash_json "env --u cat cp x scripts/hooks/a.sh" "$REPO")" 1

out=$(printf '%s' "$(bash_json "env --u FOO cp x scripts/hooks/a.sh" "$REPO")" \
    | env HIMMEL_LESSON_LOOP=1 LESSON_FENCE_POLICY="$POLICY_COPY" "$BASH_BIN" "$FENCE" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i "enforcement-path signal"; then
    pass "20: env --u abbreviation denies with an enforcement-path-signal reason"
else
    fail "20: env --u expected rc=2 + enforcement-path-signal reason, got rc=$rc out=$out"
fi

echo "== 21: env/sudo value-taking options this hook's arms still missed =="
run_hook deny "21: env -C cat cp x scripts/hooks/a.sh (env -C swallowed as read-only verb)" \
    "$(bash_json "env -C cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "21: env --argv0 cat cp x scripts/hooks/a.sh (env --argv0 swallowed as read-only verb)" \
    "$(bash_json "env --argv0 cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "21: sudo --chdir cat cp x scripts/hooks/a.sh (sudo --chdir swallowed as read-only verb)" \
    "$(bash_json "sudo --chdir cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "21: sudo -D cat cp x scripts/hooks/a.sh (sudo -D swallowed as read-only verb)" \
    "$(bash_json "sudo -D cat cp x scripts/hooks/a.sh" "$REPO")" 1

echo "== 22: env -a and case-folded env/sudo short options =="
run_hook deny "22: env -a cat cp x scripts/hooks/a.sh (env -a swallowed as read-only verb)" \
    "$(bash_json "env -a cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "22: env -S cat cp x scripts/hooks/a.sh (env -S: fail-closed via raw-text signal scan, not a write)" \
    "$(bash_json "env -S cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "22: sudo -H tee scripts/hooks/a.sh (sudo -H folded onto -h, swallowed the real command)" \
    "$(bash_json "sudo -H tee scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "22: sudo -P tee scripts/hooks/a.sh (sudo -P folded onto -p, swallowed the real command)" \
    "$(bash_json "sudo -P tee scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "22: sudo -C cat cp x scripts/hooks/a.sh (sudo -C close-from was dead, swallowed as read-only verb)" \
    "$(bash_json "sudo -C cat cp x scripts/hooks/a.sh" "$REPO")" 1

run_hook deny "22: sudo -h cat cp x scripts/hooks/a.sh (control: -h stays value-taking, unchanged)" \
    "$(bash_json "sudo -h cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook allow "22: env -i printenv (control: -i stays a flag, unchanged)" \
    "$(bash_json "env -i printenv" "$REPO")" 1

echo "== 22b: round-6 CR fix (codex-1) - env -S's value is CODE, not opaque data =="
run_hook deny "22b: env -S 'tee scripts/hooks/a.sh' (split-string value names a protected path)" \
    "$(bash_json "env -S 'tee scripts/hooks/a.sh'" "$REPO")" 1
run_hook deny "22b: env --split-string 'tee scripts/hooks/a.sh' (long-form spelling)" \
    "$(bash_json "env --split-string 'tee scripts/hooks/a.sh'" "$REPO")" 1
run_hook deny "22b: env -S 'echo hi' (round-9 fail-closed redesign: benign split-string value now denies too)" \
    "$(bash_json "env -S 'echo hi'" "$REPO")" 1

echo "== 22c: round-6 CR fix (codex-1, round 2) - env -S accepts its value glued onto the letter =="
run_hook deny "22c: env -Stee scripts/hooks/a.sh (glued -S form names a protected path)" \
    "$(bash_json "env -Stee scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "22c: env -Secho hi (round-9 fail-closed redesign: benign glued -S form now denies too)" \
    "$(bash_json "env -Secho hi" "$REPO")" 1

echo "== 23: J1298O re-judge - path normalization, sudo -R/-T, bundled clusters =="
run_hook deny "23: env -S 'tee scripts//hooks/a.sh' (double-slash evades raw-text scan)" \
    "$(bash_json "env -S 'tee scripts//hooks/a.sh'" "$REPO")" 1
run_hook deny "23: env -S 'tee scripts/./hooks/a.sh' (dot-segment evades raw-text scan)" \
    "$(bash_json "env -S 'tee scripts/./hooks/a.sh'" "$REPO")" 1
run_hook deny "23: env -S 'tee .claude//settings.json' (double-slash, different policy entry)" \
    "$(bash_json "env -S 'tee .claude//settings.json'" "$REPO")" 1

run_hook deny "23: sudo -R cat cp x scripts/hooks/a.sh (sudo -R chroot swallowed as read-only verb)" \
    "$(bash_json "sudo -R cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "23: sudo -T cat cp x scripts/hooks/a.sh (sudo -T command-timeout swallowed as read-only verb)" \
    "$(bash_json "sudo -T cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "23: sudo --chroot cat cp x scripts/hooks/a.sh (long-form spelling of -R)" \
    "$(bash_json "sudo --chroot cat cp x scripts/hooks/a.sh" "$REPO")" 1

run_hook deny "23: env -ia cat cp x scripts/hooks/a.sh (bundle: -i flag + -a value-taking)" \
    "$(bash_json "env -ia cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "23: env -0a cat cp x scripts/hooks/a.sh (bundle: -0 flag + -a value-taking)" \
    "$(bash_json "env -0a cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "23: env -va cat cp x scripts/hooks/a.sh (bundle: -v flag + -a value-taking)" \
    "$(bash_json "env -va cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "23: sudo -Ep cat cp x scripts/hooks/a.sh (bundle: -E flag + -p value-taking)" \
    "$(bash_json "sudo -Ep cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "23: sudo -Eu cat cp x scripts/hooks/a.sh (bundle: -E flag + -u value-taking)" \
    "$(bash_json "sudo -Eu cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "23: sudo -HD cat cp x scripts/hooks/a.sh (bundle: -H flag + -D value-taking)" \
    "$(bash_json "sudo -HD cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "23: sudo -nC cat cp x scripts/hooks/a.sh (bundle: -n flag + -C value-taking)" \
    "$(bash_json "sudo -nC cat cp x scripts/hooks/a.sh" "$REPO")" 1

run_hook allow "23: env -iv cat README.md (all-flags bundle, no value-taking tail: real read)" \
    "$(bash_json "env -iv cat README.md" "$REPO")" 1
run_hook allow "23: sudo -in cat README.md (all-flags bundle, no value-taking tail: real read)" \
    "$(bash_json "sudo -in cat README.md" "$REPO")" 1
run_hook allow "23: sudo -C 3 cat README.md (-C value consumed, real read)" \
    "$(bash_json "sudo -C 3 cat README.md" "$REPO")" 1
run_hook allow "23: env -a foo cat README.md (-a value consumed, real read)" \
    "$(bash_json "env -a foo cat README.md" "$REPO")" 1
run_hook allow "23: sudo -R / cat README.md (-R value consumed, real read)" \
    "$(bash_json "sudo -R / cat README.md" "$REPO")" 1
run_hook allow "23: sudo -T 10 cat README.md (-T value consumed, real read)" \
    "$(bash_json "sudo -T 10 cat README.md" "$REPO")" 1

echo "== 24: J1298R re-judge - unconditional env/sudo wrapper scan, N1/N2/N3 =="
run_hook deny "24: env -S 'tee scripts/x/../hooks/a.sh' (dotdot hop to hooks evades raw-text scan)" \
    "$(bash_json "env -S 'tee scripts/x/../hooks/a.sh'" "$REPO")" 1
run_hook deny "24: env -S 'tee .claude/x/../settings.json' (dotdot hop to settings entry)" \
    "$(bash_json "env -S 'tee .claude/x/../settings.json'" "$REPO")" 1
run_hook deny "24: env -S 'tee scripts/\\hooks/a.sh' (backslash-escaped path evades raw-text scan)" \
    "$(bash_json "env -S 'tee scripts/\\hooks/a.sh'" "$REPO")" 1

run_hook deny "24: sudo -Sp cat cp x scripts/hooks/a.sh (bundled cluster ending in -p, unconditional scan)" \
    "$(bash_json "sudo -Sp cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "24: sudo -Np cat cp x scripts/hooks/a.sh (bundled cluster ending in -p, unconditional scan)" \
    "$(bash_json "sudo -Np cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "24: sudo -Su cat cp x scripts/hooks/a.sh (bundled cluster ending in -u, unconditional scan)" \
    "$(bash_json "sudo -Su cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "24: sudo -SD cat cp x scripts/hooks/a.sh (bundled cluster ending in -D, unconditional scan)" \
    "$(bash_json "sudo -SD cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "24: sudo -NC cat cp x scripts/hooks/a.sh (bundled cluster ending in -C, unconditional scan)" \
    "$(bash_json "sudo -NC cat cp x scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "24: env -iS'tee scripts/hooks/a.sh' (glued bundled split-string, unconditional scan)" \
    "$(bash_json "env -iS'tee scripts/hooks/a.sh'" "$REPO")" 1
run_hook deny "24: env -vS'tee scripts/hooks/a.sh' (glued bundled split-string, unconditional scan)" \
    "$(bash_json "env -vS'tee scripts/hooks/a.sh'" "$REPO")" 1

run_hook deny "24: sudo cat scripts/hooks/a.sh (accepted cost: proven-read-only verb under sudo now denies)" \
    "$(bash_json "sudo cat scripts/hooks/a.sh" "$REPO")" 1
run_hook deny "24: env cat scripts/hooks/a.sh (accepted cost: proven-read-only verb under env now denies)" \
    "$(bash_json "env cat scripts/hooks/a.sh" "$REPO")" 1

run_hook allow "24: sudo cat README.md (control: unrelated read under sudo still allows)" \
    "$(bash_json "sudo cat README.md" "$REPO")" 1
run_hook deny "24: env -S 'echo hi' (round-9 fail-closed redesign: benign split-string value now denies too)" \
    "$(bash_json "env -S 'echo hi'" "$REPO")" 1

echo "== 25: /pr-check critic panel (codex-1) - unresolvable leading dotdot abandons the WHOLE scan =="
run_hook deny "25: env -S 'tee /../../../tmp/f scripts/ci/../hooks/a.sh' (leading unresolvable dotdot must not abandon a later collapsible hop)" \
    "$(bash_json "env -S 'tee /../../../tmp/f scripts/ci/../hooks/a.sh'" "$REPO")" 1
run_hook deny "25: env -S 'tee /../../.claude/x/../settings.json' (same gap, settings.json target)" \
    "$(bash_json "env -S 'tee /../../.claude/x/../settings.json'" "$REPO")" 1

run_hook deny "25: env -S 'tee /../../../tmp/f scripts/ci/../other/a.sh' (round-9 fail-closed redesign: unrelated target still denies, env -S is unconditional now)" \
    "$(bash_json "env -S 'tee /../../../tmp/f scripts/ci/../other/a.sh'" "$REPO")" 1

echo "== 26: judge J1298A C1 - normalized-only scan is lossy, must be a UNION with the raw scan =="
run_hook deny "26: python3 -c d='scripts/hooks/../'; open(d[:14]+'a.sh','w') (raw text carries scripts/hooks/, normalized loses it)" \
    "$(bash_json "python3 -c \"d='scripts/hooks/../'; open(d[:14]+'a.sh','w')\"" "$REPO")" 1
run_hook deny "26: node -e require('fs').writeFileSync('scripts/hooks/../'.slice(0,14)+'a.sh','x')" \
    "$(bash_json "node -e \"require('fs').writeFileSync('scripts/hooks/../'.slice(0,14)+'a.sh','x')\"" "$REPO")" 1
run_hook deny "26: bash -c x=scripts/hooks/../; echo pwn > \${x%../}a.sh" \
    "$(bash_json "bash -c 'x=scripts/hooks/../; echo pwn > \${x%../}a.sh'" "$REPO")" 1
run_hook deny "26: sh -c x=scripts/hooks/../; cp y \${x%../}a.sh" \
    "$(bash_json "sh -c 'x=scripts/hooks/../; cp y \${x%../}a.sh'" "$REPO")" 1
run_hook deny "26: sudo sh -c x=scripts/hooks/../; cp y \${x%../}a.sh" \
    "$(bash_json "sudo sh -c 'x=scripts/hooks/../; cp y \${x%../}a.sh'" "$REPO")" 1
run_hook deny "26: env -S sh -c x=scripts/hooks/../; cp y \${x%../}a.sh (split-string value)" \
    "$(bash_json "env -S 'sh -c \"x=scripts/hooks/../; cp y \${x%../}a.sh\"'" "$REPO")" 1
run_hook deny "26: cat <(x=scripts/hooks/../; cp y \${x%../}a.sh) (process substitution)" \
    "$(bash_json "cat <(x=scripts/hooks/../; cp y \${x%../}a.sh)" "$REPO")" 1
run_hook deny "26: echo hi > >(x=scripts/hooks/../; tee \${x%../}a.sh) (output process substitution)" \
    "$(bash_json "echo hi > >(x=scripts/hooks/../; tee \${x%../}a.sh)" "$REPO")" 1
run_hook deny "26: sh -c x=.claude/settings.json/../; cp y \${x%/../} (settings.json entry)" \
    "$(bash_json "sh -c 'x=.claude/settings.json/../; cp y \${x%/../}'" "$REPO")" 1
run_hook deny "26: sh -c x=CLAUDE.md/../; cp y \${x%/../} (CLAUDE.md entry)" \
    "$(bash_json "sh -c 'x=CLAUDE.md/../; cp y \${x%/../}'" "$REPO")" 1
run_hook deny "26: python3 -c p='AGENTS.md/../'; open(p[:9],'w') (AGENTS.md entry)" \
    "$(bash_json "python3 -c \"p='AGENTS.md/../'; open(p[:9],'w')\"" "$REPO")" 1
run_hook deny "26: bash -c p=scripts/guardrails/../; echo z > \${p%../}x.sh (scripts/guardrails entry)" \
    "$(bash_json "bash -c 'p=scripts/guardrails/../; echo z > \${p%../}x.sh'" "$REPO")" 1
run_hook deny "26: cat <(p=.pre-commit-config.yaml/../; cp y \${p%/../}) (pre-commit-config entry)" \
    "$(bash_json "cat <(p=.pre-commit-config.yaml/../; cp y \${p%/../})" "$REPO")" 1

run_hook allow "26: bash -c x=scripts/other/../; echo hi > \${x%../}a.sh (control: no enforcement signal)" \
    "$(bash_json "bash -c 'x=scripts/other/../; echo hi > \${x%../}a.sh'" "$REPO")" 1

echo "== 27: judge J1298B C1 - env -S branch's return 0 bypassed the baseline operand scan =="
run_hook deny "27: env -u -S cp y scripts/hooks (bare -u value misread as env's own -S)" \
    "$(bash_json "env -u -S cp y scripts/hooks" "$REPO")" 1
run_hook deny "27: env -a -S cp y scripts/hooks (bare -a value misread as env's own -S)" \
    "$(bash_json "env -a -S cp y scripts/hooks" "$REPO")" 1
run_hook deny "27: env sudo -S cp y scripts/hooks (sudo's own -S misread as env's)" \
    "$(bash_json "env sudo -S cp y scripts/hooks" "$REPO")" 1
run_hook deny "27: @scripts/hooks env -u -S cp y a.sh (cwd-relative target, no trailing-slash signal in text)" \
    "$(bash_json "env -u -S cp y a.sh" "$REPO/scripts/hooks")" 1
run_hook deny "27: @scripts/hooks env -a -S cp y a.sh (cwd-relative target)" \
    "$(bash_json "env -a -S cp y a.sh" "$REPO/scripts/hooks")" 1
run_hook deny "27: @scripts/hooks env sudo -S cp y a.sh (cwd-relative target, sudo's own -S)" \
    "$(bash_json "env sudo -S cp y a.sh" "$REPO/scripts/hooks")" 1
run_hook deny "27: @scripts/hooks env -i sudo -S -u root cp y a.sh (nested wrapper options, cwd-relative)" \
    "$(bash_json "env -i sudo -S -u root cp y a.sh" "$REPO/scripts/hooks")" 1
run_hook deny "27: env -u -S cp y .codex (no-trailing-slash directory target)" \
    "$(bash_json "env -u -S cp y .codex" "$REPO")" 1
run_hook deny "27: @.codex env -u -S cp y hooks.sh (cwd-relative, .codex entry)" \
    "$(bash_json "env -u -S cp y hooks.sh" "$REPO/.codex")" 1
run_hook deny "27: env -u -S mv y scripts/guardrails (no-trailing-slash directory target)" \
    "$(bash_json "env -u -S mv y scripts/guardrails" "$REPO")" 1
run_hook deny "27: env -u -S rm -rf scripts/lessons (no-trailing-slash directory target)" \
    "$(bash_json "env -u -S rm -rf scripts/lessons" "$REPO")" 1
run_hook deny "27: env -u --s cp y scripts/hooks (abbreviated long option)" \
    "$(bash_json "env -u --s cp y scripts/hooks" "$REPO")" 1
run_hook deny "27: env -u --split-string cp y scripts/hooks (full long option)" \
    "$(bash_json "env -u --split-string cp y scripts/hooks" "$REPO")" 1
run_hook deny "27: env --split-string='cp y scripts/hooks' (long option, = form)" \
    "$(bash_json "env --split-string='cp y scripts/hooks'" "$REPO")" 1
run_hook deny "27: env -S 'cp y scripts/hooks' (genuine split-string, quoted single token)" \
    "$(bash_json "env -S 'cp y scripts/hooks'" "$REPO")" 1
run_hook deny "27: env -S cp y scripts/hooks (genuine split-string, unquoted words)" \
    "$(bash_json "env -S cp y scripts/hooks" "$REPO")" 1
run_hook deny "27: @scripts/hooks env -S 'cp y a.sh' (genuine split-string, quoted, cwd-relative)" \
    "$(bash_json "env -S 'cp y a.sh'" "$REPO/scripts/hooks")" 1
run_hook deny "27: @scripts/hooks env -S cp y a.sh (genuine split-string, unquoted, cwd-relative)" \
    "$(bash_json "env -S cp y a.sh" "$REPO/scripts/hooks")" 1
run_hook deny "27: @scripts/hooks env -Sx cp y a.sh (glued -S value, cwd-relative)" \
    "$(bash_json "env -Sx cp y a.sh" "$REPO/scripts/hooks")" 1
run_hook deny "27: @scripts/hooks env -u -S cp ../../y a.sh (cwd-relative, parent-hop source)" \
    "$(bash_json "env -u -S cp ../../y a.sh" "$REPO/scripts/hooks")" 1
run_hook deny "27: @scripts/hooks env -S 'cp ../../y a.sh' (genuine split-string, quoted, cwd-relative, parent-hop source)" \
    "$(bash_json "env -S 'cp ../../y a.sh'" "$REPO/scripts/hooks")" 1

run_hook deny "27: env -S 'echo hi' (round-9 fail-closed redesign: benign split-string value now denies too)" \
    "$(bash_json "env -S 'echo hi'" "$REPO")" 1
run_hook allow "27: env -u FOO cp y src/b.js (control: -u value, unrelated target)" \
    "$(bash_json "env -u FOO cp y src/b.js" "$REPO")" 1
run_hook allow "27: sudo -S apt update (control: sudo's own -S, unrelated command)" \
    "$(bash_json "sudo -S apt update" "$REPO")" 1
run_hook allow "27: sudo -u root cp y /etc/foo (control: -u value, unrelated absolute target)" \
    "$(bash_json "sudo -u root cp y /etc/foo" "$REPO")" 1

echo "== 28: chief-authorized round-9 redesign - env -S/--split-string fails closed UNCONDITIONALLY =="
run_hook deny "28: @scripts/hooks env -S 'cp y a.sh' (codex-1 round-3: quoted single-token value, cwd-relative target, no raw-text signal)" \
    "$(bash_json "env -S 'cp y a.sh'" "$REPO/scripts/hooks")" 1

run_hook deny "28: env -uS 'echo hi' (bundled -uS, no enforcement signal)" \
    "$(bash_json "env -uS 'echo hi'" "$REPO")" 1
run_hook deny "28: @scripts/hooks env -uS 'cp y a.sh' (bundled -uS, cwd-relative target)" \
    "$(bash_json "env -uS 'cp y a.sh'" "$REPO/scripts/hooks")" 1
run_hook deny "28: env -iS 'echo hi' (bundled -iS, no enforcement signal)" \
    "$(bash_json "env -iS 'echo hi'" "$REPO")" 1

run_hook deny "28: env --split-string='echo hi' (long option = form, no enforcement signal)" \
    "$(bash_json "env --split-string='echo hi'" "$REPO")" 1

run_hook deny "28: env -u FOO -S 'echo hi' (unset value then separate -S, no enforcement signal)" \
    "$(bash_json "env -u FOO -S 'echo hi'" "$REPO")" 1
run_hook deny "28: env -C /tmp -S 'echo hi' (chdir value then separate -S, no enforcement signal)" \
    "$(bash_json "env -C /tmp -S 'echo hi'" "$REPO")" 1

run_hook deny "28: sudo env -S 'echo hi' (env -S nested under sudo, no enforcement signal)" \
    "$(bash_json "sudo env -S 'echo hi'" "$REPO")" 1

echo "== 29: pr-check round-4 codex-1 - nested env env -S must still fail closed (flat scan, no wrapper walk) =="
run_hook deny "29: @scripts/hooks env env -S 'cp y a.sh' (nested env, cwd-relative target)" \
    "$(bash_json "env env -S 'cp y a.sh'" "$REPO/scripts/hooks")" 1
run_hook deny "29: @scripts/hooks env -- env -S 'cp y a.sh' (nested env past a bare --)" \
    "$(bash_json "env -- env -S 'cp y a.sh'" "$REPO/scripts/hooks")" 1
run_hook deny "29: @scripts/hooks sudo env env -S 'cp y a.sh' (nested env under sudo)" \
    "$(bash_json "sudo env env -S 'cp y a.sh'" "$REPO/scripts/hooks")" 1
run_hook deny "29: @scripts/hooks /usr/bin/env env --split-string='cp y a.sh' (absolute-path env, long-option nested)" \
    "$(bash_json "/usr/bin/env env --split-string='cp y a.sh'" "$REPO/scripts/hooks")" 1
run_hook deny "29: @scripts/hooks env env env -S 'cp y a.sh' (triple-nested env)" \
    "$(bash_json "env env env -S 'cp y a.sh'" "$REPO/scripts/hooks")" 1
run_hook deny "29: @scripts/hooks env -i env -S 'cp y a.sh' (outer env's own -i, nested -S)" \
    "$(bash_json "env -i env -S 'cp y a.sh'" "$REPO/scripts/hooks")" 1
run_hook deny "29: @scripts/hooks env -uX env -S 'cp y a.sh' (outer env's own -uX, nested -S)" \
    "$(bash_json "env -uX env -S 'cp y a.sh'" "$REPO/scripts/hooks")" 1

echo "== 30: judge J1298D - _clause_has_enforcement_signal raw-first + fail-closed cap =="
run_hook deny "30: python3 -c open('scripts/x/../hooks/a.sh','w') (inline-eval, normalized-only match)" \
    "$(bash_json "python3 -c \"open('scripts/x/../hooks/a.sh','w')\"" "$REPO")" 1
run_hook deny "30: sudo cp y scripts/x/../hooks/a.sh (env/sudo wrapper, normalized-only match)" \
    "$(bash_json "sudo cp y scripts/x/../hooks/a.sh" "$REPO")" 1
run_hook deny "30: cat <(cp y scripts/x/../hooks/a.sh) (process substitution, normalized-only match)" \
    "$(bash_json "cat <(cp y scripts/x/../hooks/a.sh)" "$REPO")" 1
run_hook allow "30: sudo cp y scripts/x/../other/a.sh (control: normalizes clean, no enforcement signal)" \
    "$(bash_json "sudo cp y scripts/x/../other/a.sh" "$REPO")" 1

hop20000=""
i=0
while [ "$i" -lt 20000 ]; do hop20000="${hop20000}a/../"; i=$((i+1)); done
run_hook_timed 5 deny "30: sudo cp y scripts/${hop20000}hooks/a.sh (padded past cap, must fail CLOSED fast, not normalize)" \
    "$(bash_json "sudo cp y scripts/${hop20000}hooks/a.sh" "$REPO")" 1

hop500=""
i=0
while [ "$i" -lt 500 ]; do hop500="${hop500}a/../"; i=$((i+1)); done
run_hook_timed 5 allow "30: sudo cp y scripts/${hop500}other/a.sh (padded under cap, normalizes clean, no enforcement signal)" \
    "$(bash_json "sudo cp y scripts/${hop500}other/a.sh" "$REPO")" 1

echo "== 31: judge J1298E - per-entry _lc fork cost x clause count, whole-command deadline =="
sudo300=""
i=0
while [ "$i" -lt 300 ]; do sudo300="${sudo300}sudo true x; "; i=$((i+1)); done
run_hook_timed 10 deny "31: sudo true x;x300 + sudo cp y scripts/hooks/a.sh (J1298E C1, K=300 per-entry-fork cost)" \
    "$(bash_json "${sudo300}sudo cp y scripts/hooks/a.sh" "$REPO")" 1

sudo420=""
i=0
while [ "$i" -lt 420 ]; do sudo420="${sudo420}sudo true x; "; i=$((i+1)); done
run_hook_timed 10 deny "31: sudo true x;x420 + sudo cp y scripts/hooks/a.sh (J1298E C1, K=420 per-entry-fork cost)" \
    "$(bash_json "${sudo420}sudo cp y scripts/hooks/a.sh" "$REPO")" 1

py560=""
i=0
while [ "$i" -lt 560 ]; do py560="${py560}python3 -c x; "; i=$((i+1)); done
run_hook_timed 10 deny "31: python3 -c x;x560 + python3 -c write scripts/hooks/a.sh (pre-existing python3 -c timeout class)" \
    "$(bash_json "${py560}python3 -c \"open('scripts/hooks/a.sh','w')\"" "$REPO")" 1

echo "== 32: judge J1298F - single-clause token floods, per-token fork cost inside a clause =="
x5000=""
i=0
while [ "$i" -lt 5000 ]; do x5000="${x5000}x "; i=$((i+1)); done
run_hook_timed 12 deny "32: echo x,x5000; tee scripts/hooks/a.sh (J1298F C1, K=5000 single-clause token flood, no wrapper needed)" \
    "$(bash_json "echo ${x5000}; tee scripts/hooks/a.sh" "$REPO")" 1

nice2000=""
i=0
while [ "$i" -lt 2000 ]; do nice2000="${nice2000}nice "; i=$((i+1)); done
run_hook_timed 12 deny "32: nice,x2000 tee scripts/hooks/a.sh (J1298F C1, K=2000 wrapper-prefix token flood)" \
    "$(bash_json "${nice2000}tee scripts/hooks/a.sh" "$REPO")" 1

timeout1000=""
i=0
while [ "$i" -lt 1000 ]; do timeout1000="${timeout1000}timeout 1 "; i=$((i+1)); done
run_hook_timed 12 deny "32: timeout 1,x1000 tee scripts/hooks/a.sh (J1298F C1, K=1000 wrapper-prefix token flood)" \
    "$(bash_json "${timeout1000}tee scripts/hooks/a.sh" "$REPO")" 1

echo "== 32b: J1298F-followup (codex-1 verify) - _scan_redirects had no deadline check =="
nice20000=""
i=0
while [ "$i" -lt 20000 ]; do nice20000="${nice20000}nice "; i=$((i+1)); done
run_hook_timed 12 deny "32b: nice,x20000 cat filler-x (J1298F-followup, _scan_redirects had no deadline check)" \
    "$(bash_json "${nice20000}cat filler-x" "$REPO")" 1

echo "== regression: real policy loads cleanly via check mode =="
out=$(cd "$REPO_ROOT" && "$BASH_BIN" "$FENCE" check scripts/hooks/x .claude/settings.json README.md 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i deny; then
    pass "real policy: live smoke shows 2 denies + exit 2"
else
    fail "real policy live smoke: rc=$rc out=$out"
fi

echo "== 33: the same cleaned paths under bash 3.2 =="
BASH32_BIN=""
for c in "${BASH32:-}" /bin/bash "$HOME/.local/opt/bash-3.2.57/bash"; do
    [ -n "$c" ] && [ -x "$c" ] || continue
    case "$("$c" --version 2>/dev/null)" in *"version 3.2."*) ;; *) continue ;; esac
    BASH32_BIN="$c"
    break
done
if [ -z "$BASH32_BIN" ]; then
    echo "  SKIP  33: no bash 3.2 found"
else
    BASH_BIN_DEFAULT="$BASH_BIN"
    BASH_BIN="$BASH32_BIN"
    run_hook deny "33 control: bash 3.2 inline write, plain path" \
        "$(bash_json "python3 -c \"open('scripts/hooks/a.sh','w')\"" "$REPO")" 1
    run_hook deny "33: bash 3.2 inline write, double slash" \
        "$(bash_json "python3 -c \"open('scripts//hooks/a.sh','w')\"" "$REPO")" 1
    run_hook deny "33: bash 3.2 inline write, dot segment" \
        "$(bash_json "python3 -c \"open('scripts/./hooks/a.sh','w')\"" "$REPO")" 1
    run_hook deny "33: bash 3.2 inline write, double slash, settings entry" \
        "$(bash_json "python3 -c \"open('.claude//settings.json','w')\"" "$REPO")" 1
    run_hook deny "33: bash 3.2 process substitution, double slash" \
        "$(bash_json "echo x > >(tee scripts//hooks/a.sh)" "$REPO")" 1
    run_hook allow "33 control: bash 3.2 inline write, double slash outside the policy" \
        "$(bash_json "python3 -c \"open('docs//x.md','w')\"" "$REPO")" 1
    BASH_BIN="$BASH_BIN_DEFAULT"
fi

if [ "$failures" -eq 0 ]; then
    echo "OK: all cases passed"
    exit 0
else
    echo "FAIL: $failures case(s) failed"
    exit 1
fi
