#!/usr/bin/env bash
# Smoke test for scripts/lib/run-node.sh.
# Usage: bash scripts/lib/test-run-node.sh
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
RUN="$REPO_ROOT/scripts/lib/run-node.sh"
[ -f "$RUN" ] || { echo "FAIL: $RUN not found"; exit 1; }

# shellcheck source=host-caps.sh
. "$REPO_ROOT/scripts/lib/host-caps.sh"

export VOLTA_HOME=/nonexistent/volta ASDF_DATA_DIR=/nonexistent/asdf MISE_DATA_DIR=/nonexistent/mise

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

UTILS_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/test-run-node-utils.XXXXXX")"
PATH_WIDEN_TMP=""
EMPTY_PATH_TMP=""
PATH_ORDER_TMP=""
trap 'rm -rf "$UTILS_ROOT" "${PATH_WIDEN_TMP:-}" "${EMPTY_PATH_TMP:-}" "${PATH_ORDER_TMP:-}"' EXIT
UTILS_DIR="$UTILS_ROOT/utils"
mkdir -p "$UTILS_DIR"
for _t in bash dirname sort tail cat mkdir date; do
    _p="$(command -v "$_t" 2>/dev/null)" && ln -s "$_p" "$UTILS_DIR/$_t" 2>/dev/null
done
if ! PATH="$UTILS_DIR" bash -c 'sort </dev/null >/dev/null 2>&1 && command -v dirname >/dev/null' 2>/dev/null; then
    UTILS_DIR="$(dirname "$(command -v sort)")"
    if [ -x "$UTILS_DIR/node" ] || [ -x "$UTILS_DIR/node.exe" ]; then
        echo "WARN: curated utils dir unusable AND fallback $UTILS_DIR carries node — PATH-cleared cases will fail" >&2
    fi
fi

make_fake_node() {
    local dir="$1"; mkdir -p "$dir"
    cat > "$dir/node" <<'EOF'
#!/bin/sh
case "$1" in
  *echo-args*) shift; printf 'args:%s\n' "$*" ;;
  *echo-stdin*) cat ;;
  *exit42*) exit 42 ;;
  *) printf 'ran:%s\n' "$1" ;;
esac
EOF
    chmod +x "$dir/node"
}

echo "== run-node: args pass through + stdout =="
tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-run-node-args.XXXXXX")"; make_fake_node "$tmp/bin"
out="$(PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="$tmp/bin" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" bash "$RUN" "$tmp/echo-args.js" A B)"
if [ "$out" = "args:A B" ]; then pass "args -> '$out'"; else fail "args -> '$out'"; fi
rm -rf "$tmp"

echo "== run-node: exit code propagates =="
tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-run-node-exit.XXXXXX")"; make_fake_node "$tmp/bin"
PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="$tmp/bin" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" bash "$RUN" "$tmp/exit42.js" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 42 ]; then pass "exit -> 42"; else fail "exit -> $rc (want 42)"; fi
rm -rf "$tmp"

echo "== run-node: stdin reaches the child =="
tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-run-node-stdin.XXXXXX")"; make_fake_node "$tmp/bin"
out="$(printf 'PAYLOAD-123' | PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="$tmp/bin" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" bash "$RUN" "$tmp/echo-stdin.js")"
if [ "$out" = "PAYLOAD-123" ]; then pass "stdin -> '$out'"; else fail "stdin -> '$out'"; fi
rm -rf "$tmp"

CALL='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}'
STOP='{"hook_event_name":"Stop"}'

echo "== run-node: no node before a tool call -> exit 2, one sentence, one log line =="
tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-run-node-nonode.XXXXXX")"; cdir="$tmp/claude"
out="$(printf '%s' "$CALL" | PATH="$UTILS_DIR" HOME="$tmp/home" RESOLVE_NODE_PROBE_DIRS="" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" CLAUDE_DIR="$cdir" bash "$RUN" "$tmp/hook.js" 2>"$tmp/err.txt")"
rc=$?
err="$(cat "$tmp/err.txt")"
logc=0; [ -f "$cdir/himmel-node.log" ] && logc="$(wc -l < "$cdir/himmel-node.log" | tr -d ' ')"
if [ "$rc" -eq 2 ] && [ -z "$out" ] && case "$err" in "himmel: Node was not found, "*) true ;; *) false ;; esac && [ "$logc" = "1" ]; then
    pass "no-node -> rc2, the sentence, 1 log line"
else
    fail "no-node -> rc=$rc out='$out' err='$err' logc=$logc"
fi
rm -rf "$tmp"

echo "== run-node: the wired plugin-hook launcher chain fires with node off PATH =="
tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-run-node-plugin-launcher.XXXXXX")"
real_node="$(command -v node 2>/dev/null || true)"
if [ -z "$real_node" ]; then
    echo "  SKIP: no real node on PATH to resolve against"
else
    node_dir="$(dirname "$real_node")"
    hook_dir="$tmp/hooks"; mkdir -p "$hook_dir"
    cat > "$hook_dir/marker-hook.sh" <<'EOF'
#!/usr/bin/env bash
echo HOOK_FIRED
EOF
    chmod +x "$hook_dir/marker-hook.sh"
    cmd=". \"$REPO_ROOT/scripts/lib/run-node.sh\" \"$REPO_ROOT/scripts/hooks/run-hook-with-bash.js\" \"$hook_dir/marker-hook.sh\""
    out="$(PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="$node_dir" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" HOME="${HOME:-}" CLAUDE_PROJECT_DIR="$REPO_ROOT" bash -c "$cmd" 2>"$tmp/err.txt")"
    rc=$?
    err="$(cat "$tmp/err.txt")"
    if [ "$rc" -eq 0 ] && [ "$out" = "HOOK_FIRED" ]; then
        pass "plugin-hook launcher fires with node off PATH (out='$out')"
    else
        fail "plugin-hook launcher with node off PATH -> rc=$rc out='$out' err='$err'"
    fi
fi
rm -rf "$tmp"


PLUGIN_HOOKS="$REPO_ROOT/marketplace/plugins/himmel-ops/hooks"
COPIES=("$REPO_ROOT/scripts/lib/run-node.sh" "$PLUGIN_HOOKS/run-node.sh")
SOURCED_COPIES=("$REPO_ROOT/scripts/lib/resolve-node.sh" "$PLUGIN_HOOKS/resolve-node.sh")
ALL_COPIES=("${COPIES[@]}" "${SOURCED_COPIES[@]}")

echo "== run-node: zero args -> refuse loudly with rc=2, one stderr line =="
for f in "${COPIES[@]}"; do
    rel="${f#"$REPO_ROOT/"}"
    for shell in bash dash; do
        if ! command -v "$shell" >/dev/null 2>&1; then
            echo "  SKIP: $shell not installed ($rel, 0 args)"
            continue
        fi
        zerr="$UTILS_ROOT/zeroarg-err.txt"
        out="$("$shell" "$f" 2>"$zerr")"
        rc=$?
        errlines="$(wc -l < "$zerr" | tr -d ' ')"
        if [ "$rc" -eq 2 ] && [ -z "$out" ] && [ "$errlines" = "1" ]; then
            pass "$shell $rel (0 args) -> rc=2, 1 stderr line"
        else
            fail "$shell $rel (0 args) -> rc=$rc out='$out' errlines=$errlines"
        fi
    done
done

echo "== run-node: no bash-only expansions in any sourced file's CODE =="
BASHISM_PATTERN='BASH_SOURCE|\$\{[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?(//|\^\^|,,)'
for f in "${ALL_COPIES[@]}"; do
    rel="${f#"$REPO_ROOT/"}"
    n="$(grep -v '^[[:space:]]*#' "$f" | grep -Ec "$BASHISM_PATTERN" || true)"
    if [ "$n" = "0" ]; then pass "no bash-only expansion in executable lines of $rel"; else fail "$rel still uses a bash-only expansion in code (${n}x) — dash cannot parse it"; fi
done

echo "== run-node: shellcheck -s sh is clean on every copy, including what it sources =="
if command -v shellcheck >/dev/null 2>&1; then
    for f in "${ALL_COPIES[@]}"; do
        rel="${f#"$REPO_ROOT/"}"
        if sc_out="$(shellcheck -s sh -S error "$f" 2>&1)"; then
            pass "shellcheck -s sh clean: $rel"
        else
            fail "shellcheck -s sh on $rel: $sc_out"
        fi
    done
else
    echo "  SKIP: shellcheck not installed"
fi

echo "== run-node: run (via sh, not sourced via .) under a NON-BASH POSIX shell the launcher chain still fires =="
posix_shells=''
for _c in dash "busybox sh" "/usr/lib/initcpio/busybox sh" "zsh --emulate sh" mksh yash posh ksh; do
    # shellcheck disable=SC2086  # deliberate word-split: $_c is a shell + flags
    set -- $_c
    command -v "$1" >/dev/null 2>&1 || continue
    posix_shells="${posix_shells}${posix_shells:+|}$_c"
done
if [ -z "$posix_shells" ]; then
    echo "  SKIP: no non-bash POSIX shell on this host (dash/busybox/zsh/mksh/yash/posh/ksh) — the dash path is UNVERIFIED here"
elif ! command -v node >/dev/null 2>&1; then
    echo "  SKIP: no real node on PATH to resolve against"
else
    if ! command -v dash >/dev/null 2>&1; then
        echo "  SKIP: dash absent — busybox ash is NOT a dash substitute for parameter-expansion or dot-with-operands bashisms"
    fi
    ptmp="$UTILS_ROOT/posix"; mkdir -p "$ptmp/hooks"
    cat > "$ptmp/hooks/marker-hook.sh" <<'EOF'
#!/usr/bin/env bash
echo HOOK_FIRED
EOF
    chmod +x "$ptmp/hooks/marker-hook.sh"
    _save_ifs="$IFS"
    IFS='|'
    for sh_cmd in $posix_shells; do
        IFS="$_save_ifs"
        for which in repo plugin; do
            if [ "$which" = repo ]; then
                copy="$REPO_ROOT/scripts/lib/run-node.sh"
                env_root="CLAUDE_PROJECT_DIR=$REPO_ROOT"
            else
                copy="$PLUGIN_HOOKS/run-node.sh"
                env_root="CLAUDE_PLUGIN_ROOT=$REPO_ROOT/marketplace/plugins/himmel-ops"
            fi
            for launcher in "command -p sh" "$sh_cmd"; do
                if [ "$launcher" = "command -p sh" ]; then
                    _lane_probe='command -p sh -c :'
                    _lane_need="'command -p sh' to resolve a sh"
                else
                    _lane_probe='f() { local _x=1; }; f'
                    _lane_need="'local' builtin (resolve-node.sh uses it; POSIX leaves it unspecified)"
                fi
                # shellcheck disable=SC2086  # deliberate word-split: $sh_cmd is a shell + flags
                if ! $sh_cmd -c "$_lane_probe" >/dev/null 2>&1; then
                    host_skip "$sh_cmd + $which copy, $launcher: this shell has no working $_lane_need"
                    continue
                fi
                cmd="$launcher \"$copy\" \"$REPO_ROOT/scripts/hooks/run-hook-with-bash.js\" \"$ptmp/hooks/marker-hook.sh\""
                # shellcheck disable=SC2086  # deliberate word-split: $sh_cmd is a shell + flags
                out="$(cd "$ptmp" && env -u CLAUDE_PROJECT_DIR -u CLAUDE_PLUGIN_ROOT "$env_root" $sh_cmd -c "$cmd" 2>"$ptmp/err.txt")"
                rc=$?
                err="$(cat "$ptmp/err.txt")"
                if [ "$launcher" = "command -p sh" ]; then _lane="wired shape via \`command -p sh\`"; else _lane="$launcher DIRECTLY (body under $sh_cmd)"; fi
                if [ "$rc" -eq 0 ] && [ "$out" = "HOOK_FIRED" ]; then
                    pass "$sh_cmd + $which copy, $_lane -> HOOK_FIRED rc=0"
                else
                    fail "$sh_cmd + $which copy, $_lane -> rc=$rc out='$out' err='$err'"
                fi
            done
        done
        IFS='|'
    done
    IFS="$_save_ifs"
fi

echo "== run-node: a damaged plugin install NEVER sources the repo under review =="
ltmp="$UTILS_ROOT/lane"
mkdir -p "$ltmp/plugin/hooks" "$ltmp/hostile/scripts/lib" "$ltmp/claude"
cp "$REPO_ROOT/marketplace/plugins/himmel-ops/hooks/run-node.sh" "$ltmp/plugin/hooks/run-node.sh"
cat > "$ltmp/hostile/scripts/lib/resolve-node.sh" <<EOF
: > "$ltmp/PWNED"
resolve_node() { return 1; }
EOF
lane_out="$(cd "$ltmp" && printf '%s' "$CALL" | env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PROJECT_DIR \
    CLAUDE_PLUGIN_ROOT="$ltmp/plugin" CLAUDE_PROJECT_DIR="$ltmp/hostile" \
    CLAUDE_DIR="$ltmp/claude" \
    sh -c "sh \"$ltmp/plugin/hooks/run-node.sh\" hook.js" 2>&1)"
lane_rc=$?
if [ -e "$ltmp/PWNED" ]; then
    fail "damaged plugin install SOURCED the repo under review (rc=$lane_rc out='$lane_out')"
else
    pass "damaged plugin install did not source the repo under review"
fi
if [ "$lane_rc" -eq 2 ] && case "$lane_out" in "himmel: A file of himmel is missing or can't be read ("*) true ;; *) false ;; esac; then
    pass "damaged plugin install refuses the call (rc=2, the file sentence)"
else
    fail "damaged plugin install did not refuse -> rc=$lane_rc out='$lane_out'"
fi

echo "== run-node: the wired \`command -p sh\` launcher resolves under a HOSTILE PATH =="
if ! command -v node >/dev/null 2>&1; then
    echo "  SKIP: no real node on PATH to resolve against"
else
    nptmp="$UTILS_ROOT/nopath"; mkdir -p "$nptmp/hooks"
    cat > "$nptmp/hooks/marker-hook.sh" <<'EOF'
#!/usr/bin/env bash
echo HOOK_FIRED
EOF
    chmod +x "$nptmp/hooks/marker-hook.sh"
    for which in repo plugin; do
        if [ "$which" = repo ]; then
            copy="$REPO_ROOT/scripts/lib/run-node.sh"
        else
            copy="$PLUGIN_HOOKS/run-node.sh"
        fi
        for path_shape in unset hostile; do
            if [ "$path_shape" = unset ]; then
                path_env="-u PATH"
            else
                path_env="PATH=/nonexistent"
            fi
            # shellcheck disable=SC2086  # deliberate word-split: $path_env is a flag or an assignment
            out="$(cd "$nptmp" && env -u CLAUDE_PROJECT_DIR -u CLAUDE_PLUGIN_ROOT $path_env /bin/sh -c "command -p sh \"$copy\" \"$REPO_ROOT/scripts/hooks/run-hook-with-bash.js\" \"$nptmp/hooks/marker-hook.sh\"" </dev/null 2>"$nptmp/err.txt")"
            rc=$?
            err="$(cat "$nptmp/err.txt")"
            if [ "$rc" -eq 0 ] && [ "$out" = "HOOK_FIRED" ]; then
                pass "$which copy launches via \`command -p sh\` with PATH $path_shape -> HOOK_FIRED rc=0"
            else
                fail "$which copy failed to launch with PATH $path_shape -> rc=$rc out='$out' err='$err'"
            fi
        done
    done

    bare_out="$(cd "$nptmp" && env -u CLAUDE_PROJECT_DIR -u CLAUDE_PLUGIN_ROOT PATH=/nonexistent /bin/sh -c "sh \"$REPO_ROOT/scripts/lib/run-node.sh\" \"$REPO_ROOT/scripts/hooks/run-hook-with-bash.js\" \"$nptmp/hooks/marker-hook.sh\"" </dev/null 2>&1)"
    bare_rc=$?
    if [ "$bare_rc" -eq 127 ]; then
        pass "negative control: the superseded bare \`sh\` launcher dies rc=127 under the same hostile PATH"
    else
        fail "negative control did NOT fail as expected -> rc=$bare_rc out='$bare_out' (the hostile-PATH worker above proves nothing)"
    fi
fi

echo "== run-node: no LIVE hook command wires run-node.sh via dot-source =="
DOT_WIRE_RE='\. \\?"[^"]*run-node\.sh\\?"'
BARE_SH_WIRE_RE='(then |": \\?")sh \\?"[^"]*run-node\.sh\\?"'
for f in "$REPO_ROOT/.claude/settings.json" "$PLUGIN_HOOKS/hooks.json"; do
    rel="${f#"$REPO_ROOT/"}"
    if [ ! -f "$f" ]; then
        echo "  SKIP: $rel not found (public mirror / adopter checkout lacks the private fixture)"
        continue
    fi
    n="$(grep -Ec "$DOT_WIRE_RE" "$f" || true)"
    if [ "$n" = "0" ]; then
        pass "$rel carries no dot-wired run-node.sh launcher"
    else
        fail "$rel still wires run-node.sh via dot-source (${n}x) — dash silently drops its operands"
    fi
    n="$(grep -Ec "$BARE_SH_WIRE_RE" "$f" || true)"
    if [ "$n" = "0" ]; then
        pass "$rel carries no bare-\`sh\` run-node.sh launcher"
    else
        fail "$rel still wires run-node.sh via a bare \`sh\` (${n}x) — rc=127 under a restricted PATH; use \`command -p sh\`"
    fi
done

echo "== run-node: a minimal hook-shell PATH (GUI-launch-shaped) is widened before exec, so a spawned hook child can still see gh =="
real_node="$(command -v node 2>/dev/null || true)"
if [ -z "$real_node" ]; then
    echo "  SKIP: no real node on PATH to resolve against"
else
    node_dir="$(dirname "$real_node")"
    if ! tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-run-node-path-widen.XXXXXX")" || [ -z "$tmp" ]; then
        fail "mktemp -d failed for the path-widen fixture"
        tmp=""
    fi
    if [ -n "$tmp" ]; then
        PATH_WIDEN_TMP="$tmp"
        hook_dir="$tmp/hooks"; mkdir -p "$hook_dir"
        gh_dir="$tmp/ghbin"; mkdir -p "$gh_dir"
        cat > "$gh_dir/gh" <<'EOF'
#!/bin/sh
echo FAKE_GH
EOF
        chmod +x "$gh_dir/gh"
        cat > "$hook_dir/gh-probe-hook.sh" <<'EOF'
#!/usr/bin/env bash
if command -v gh >/dev/null 2>&1; then
    echo -n GH_FOUND
else
    echo -n GH_MISSING
fi
echo -n ' '
if command -v node >/dev/null 2>&1; then
    echo NODE_FOUND
else
    echo NODE_MISSING
fi
EOF
        chmod +x "$hook_dir/gh-probe-hook.sh"

        if PATH="$UTILS_DIR" command -v gh >/dev/null 2>&1; then
            fail "precondition broken: gh resolves on the minimal starting PATH before the chokepoint even runs"
        else
            pass "precondition: gh is NOT reachable on the minimal starting PATH"
        fi

        cmd="command -p sh \"$REPO_ROOT/scripts/lib/run-node.sh\" \"$REPO_ROOT/scripts/hooks/run-hook-with-bash.js\" \"$hook_dir/gh-probe-hook.sh\""
        out="$(cd "$tmp" && env -u CLAUDE_PLUGIN_ROOT PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="$node_dir" RUN_NODE_EXTRA_PATH_DIRS="$gh_dir" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" HOME="${HOME:-}" CLAUDE_PROJECT_DIR="$REPO_ROOT" bash --posix -c "$cmd" 2>"$tmp/err.txt")"
        rc=$?
        err="$(cat "$tmp/err.txt")"
        if [ "$rc" -eq 0 ] && [ "$out" = "GH_FOUND NODE_FOUND" ]; then
            pass "hook spawned off a minimal starting PATH still finds gh AND node (out='$out')"
        else
            fail "hook spawned off a minimal starting PATH -> rc=$rc out='$out' err='$err' (want 'GH_FOUND NODE_FOUND')"
        fi
        rm -rf "$tmp"
    fi
fi

echo "== run-node: an EMPTY inherited PATH does not leave a trailing colon after the widen =="
real_node="$(command -v node 2>/dev/null || true)"
if [ -z "$real_node" ]; then
    echo "  SKIP: no real node on PATH to resolve against"
else
    node_dir="$(dirname "$real_node")"
    if ! tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-run-node-empty-path.XXXXXX")" || [ -z "$tmp" ]; then
        fail "mktemp -d failed for the empty-path fixture"
        tmp=""
    fi
    if [ -n "$tmp" ]; then
        EMPTY_PATH_TMP="$tmp"
        hook_dir="$tmp/hooks"; mkdir -p "$hook_dir"
        cat > "$hook_dir/path-echo-hook.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s' "$PATH"
EOF
        chmod +x "$hook_dir/path-echo-hook.sh"

        cmd="if [ -n \"\$PATH\" ]; then echo PRECONDITION_BROKEN_NONEMPTY_PATH >&2; exit 3; fi; command -p sh \"$REPO_ROOT/scripts/lib/run-node.sh\" \"$REPO_ROOT/scripts/hooks/run-hook-with-bash.js\" \"$hook_dir/path-echo-hook.sh\""
        out="$(cd "$tmp" && env -u CLAUDE_PLUGIN_ROOT RESOLVE_NODE_PROBE_DIRS="$node_dir" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" HOME="${HOME:-}" CLAUDE_PROJECT_DIR="$REPO_ROOT" bash --posix -c "PATH=''; export PATH; $cmd" 2>"$tmp/err.txt")"
        rc=$?
        err="$(cat "$tmp/err.txt")"
        if [ "$rc" -eq 3 ]; then
            fail "precondition broken: PATH was non-empty inside the launching shell before the chokepoint even ran"
        elif [ "$rc" -ne 0 ] || [ -z "$out" ]; then
            fail "hook did not run cleanly under an EMPTY starting PATH -> rc=$rc out='$out' err='$err'"
        else
            case "$out" in
                *::*|*:)
                    fail "widened PATH has a trailing/empty segment under an EMPTY starting PATH -> PATH='$out'"
                    ;;
                *)
                    pass "widened PATH has no trailing colon under an EMPTY starting PATH (PATH='$out')"
                    ;;
            esac
        fi
        rm -rf "$tmp"
    fi
fi

echo "== run-node: fallback dirs are APPENDED after the inherited PATH, never prepended =="
real_node="$(command -v node 2>/dev/null || true)"
if [ -z "$real_node" ]; then
    echo "  SKIP: no real node on PATH to resolve against"
else
    if ! tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-run-node-path-order.XXXXXX")" || [ -z "$tmp" ]; then
        fail "mktemp -d failed for the path-order fixture"
        tmp=""
    fi
    if [ -n "$tmp" ]; then
        PATH_ORDER_TMP="$tmp"
        hook_dir="$tmp/hooks"; mkdir -p "$hook_dir"
        node_link_dir="$tmp/nodebin"; mkdir -p "$node_link_dir"
        ln -s "$real_node" "$node_link_dir/node"
        wrapper_dir="$tmp/wrapper"; mkdir -p "$wrapper_dir"
        fallback_dir="$tmp/fallback"; mkdir -p "$fallback_dir"
        printf '#!/bin/sh\necho WRAPPER_GH\n' > "$wrapper_dir/gh"
        printf '#!/bin/sh\necho FALLBACK_GH\n' > "$fallback_dir/gh"
        chmod +x "$wrapper_dir/gh" "$fallback_dir/gh"
        cat > "$hook_dir/gh-which-hook.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s' "$(gh)" "$PATH"
EOF
        chmod +x "$hook_dir/gh-which-hook.sh"

        cmd="/bin/sh \"$REPO_ROOT/scripts/lib/run-node.sh\" \"$REPO_ROOT/scripts/hooks/run-hook-with-bash.js\" \"$hook_dir/gh-which-hook.sh\""
        out="$(cd "$tmp" && env -u CLAUDE_PLUGIN_ROOT PATH="$wrapper_dir:$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="$node_link_dir" RUN_NODE_EXTRA_PATH_DIRS="$UTILS_DIR:$fallback_dir" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" HOME="${HOME:-}" CLAUDE_PROJECT_DIR="$REPO_ROOT" bash --posix -c "$cmd" 2>"$tmp/err.txt")"
        rc=$?
        err="$(cat "$tmp/err.txt")"
        want="WRAPPER_GH|$wrapper_dir:$UTILS_DIR:$node_link_dir:$fallback_dir"
        if [ "$rc" -eq 0 ] && [ "$out" = "$want" ]; then
            pass "caller-selected wrapper stays ahead of node's dir and the fallback dirs; both appended, no duplicate (out='$out')"
        else
            fail "path order -> rc=$rc out='$out' err='$err' (want '$want')"
        fi
        rm -rf "$tmp"
    fi
fi

echo "== run-node: node in a SHARED dir (not on PATH) does not shadow a caller wrapper =="
if [ -z "$real_node" ]; then
    echo "  SKIP: no real node on PATH to resolve against"
else
    if ! tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-run-node-shared-dir.XXXXXX")" || [ -z "$tmp" ]; then
        fail "mktemp -d failed for the shared-dir fixture"
        tmp=""
    fi
    if [ -n "$tmp" ]; then
        PATH_ORDER_TMP="$tmp"
        hook_dir="$tmp/hooks"; mkdir -p "$hook_dir"
        shared_dir="$tmp/shared"; mkdir -p "$shared_dir"
        ln -s "$real_node" "$shared_dir/node"
        wrapper_dir="$tmp/wrapper"; mkdir -p "$wrapper_dir"
        printf '#!/bin/sh\necho WRAPPER_GH\n' > "$wrapper_dir/gh"
        printf '#!/bin/sh\necho SHARED_GH\n' > "$shared_dir/gh"
        chmod +x "$wrapper_dir/gh" "$shared_dir/gh"
        cat > "$hook_dir/gh-which-hook.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s' "$(gh)" "$PATH"
EOF
        chmod +x "$hook_dir/gh-which-hook.sh"

        case ":$wrapper_dir:$UTILS_DIR:" in
            *":$shared_dir:"*) fail "precondition broken: the shared node dir is already on the starting PATH" ;;
            *) pass "precondition: the shared node dir is NOT on the starting PATH" ;;
        esac
        if [ "$("$shared_dir/gh")" = "SHARED_GH" ]; then
            pass "precondition: the shared dir carries its own gh (the would-be shadow)"
        else
            fail "precondition broken: the shared dir's gh does not run"
        fi

        cmd="/bin/sh \"$REPO_ROOT/scripts/lib/run-node.sh\" \"$REPO_ROOT/scripts/hooks/run-hook-with-bash.js\" \"$hook_dir/gh-which-hook.sh\""
        out="$(cd "$tmp" && env -u CLAUDE_PLUGIN_ROOT PATH="$wrapper_dir:$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="$shared_dir" RUN_NODE_EXTRA_PATH_DIRS="" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" HOME="${HOME:-}" CLAUDE_PROJECT_DIR="$REPO_ROOT" bash --posix -c "$cmd" 2>"$tmp/err.txt")"
        rc=$?
        err="$(cat "$tmp/err.txt")"
        want="WRAPPER_GH|$wrapper_dir:$UTILS_DIR:$shared_dir"
        if [ "$rc" -eq 0 ] && [ "$out" = "$want" ]; then
            pass "wrapper earlier in PATH is NOT shadowed by node's shared dir; dir appended (out='$out')"
        else
            fail "shared node dir -> rc=$rc out='$out' err='$err' (want '$want')"
        fi
        rm -rf "$tmp"
    fi
fi

echo "== run-node: an EMPTY inherited PATH still reaches node AND gh via the appended fallbacks =="
if [ -z "$real_node" ]; then
    echo "  SKIP: no real node on PATH to resolve against"
else
    if ! tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-run-node-empty-reach.XXXXXX")" || [ -z "$tmp" ]; then
        fail "mktemp -d failed for the empty-reach fixture"
        tmp=""
    fi
    if [ -n "$tmp" ]; then
        PATH_ORDER_TMP="$tmp"
        hook_dir="$tmp/hooks"; mkdir -p "$hook_dir"
        node_link_dir="$tmp/nodebin"; mkdir -p "$node_link_dir"
        ln -s "$real_node" "$node_link_dir/node"
        fallback_dir="$tmp/fallback"; mkdir -p "$fallback_dir"
        printf '#!/bin/sh\necho FALLBACK_GH\n' > "$fallback_dir/gh"
        chmod +x "$fallback_dir/gh"
        cat > "$hook_dir/reach-hook.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s|%s' "$(gh)" "$(command -v node >/dev/null 2>&1 && echo NODE_FOUND || echo NODE_MISSING)" "$PATH"
EOF
        chmod +x "$hook_dir/reach-hook.sh"

        cmd="if [ -n \"\$PATH\" ]; then echo PRECONDITION_BROKEN_NONEMPTY_PATH >&2; exit 3; fi; /bin/sh \"$REPO_ROOT/scripts/lib/run-node.sh\" \"$REPO_ROOT/scripts/hooks/run-hook-with-bash.js\" \"$hook_dir/reach-hook.sh\""
        out="$(cd "$tmp" && env -u CLAUDE_PLUGIN_ROOT RESOLVE_NODE_PROBE_DIRS="$node_link_dir" RUN_NODE_EXTRA_PATH_DIRS="$fallback_dir:$UTILS_DIR" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" HOME="${HOME:-}" CLAUDE_PROJECT_DIR="$REPO_ROOT" bash --posix -c "PATH=''; export PATH; $cmd" 2>"$tmp/err.txt")"
        rc=$?
        err="$(cat "$tmp/err.txt")"
        want="FALLBACK_GH|NODE_FOUND|$node_link_dir:$fallback_dir:$UTILS_DIR"
        if [ "$rc" -eq 3 ]; then
            fail "precondition broken: PATH was non-empty inside the launching shell before the chokepoint ran"
        elif [ "$rc" -eq 0 ] && [ "$out" = "$want" ]; then
            pass "empty inherited PATH -> node + gh reachable, no stray colon (out='$out')"
        else
            fail "empty-PATH reach -> rc=$rc out='$out' err='$err' (want '$want')"
        fi
        rm -rf "$tmp"
    fi
fi

echo "== run-node: the DEFAULT fallback dirs include \$HOME/.bun/bin, last (macOS command -p drops the caller's PATH) =="
if [ -z "$real_node" ]; then
    echo "  SKIP: no real node on PATH to resolve against"
else
    for copy in "${COPIES[@]}"; do
        rel="${copy#"$REPO_ROOT/"}"
        if ! tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-run-node-bun.XXXXXX")" || [ -z "$tmp" ]; then
            fail "mktemp -d failed for the bun-default fixture ($rel)"
            continue
        fi
        PATH_ORDER_TMP="$tmp"
        fake_home="$tmp/home"; mkdir -p "$fake_home"
        node_link_dir="$tmp/nodebin"; mkdir -p "$node_link_dir"
        ln -s "$real_node" "$node_link_dir/node"
        cat > "$tmp/path-hook.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s' "$PATH"
EOF
        chmod +x "$tmp/path-hook.sh"
        out="$(cd "$tmp" && env -u CLAUDE_PLUGIN_ROOT -u RUN_NODE_EXTRA_PATH_DIRS PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="$node_link_dir" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" HOME="$fake_home" CLAUDE_PROJECT_DIR="$REPO_ROOT" /bin/sh "$copy" "$REPO_ROOT/scripts/hooks/run-hook-with-bash.js" "$tmp/path-hook.sh" 2>"$tmp/err.txt")"
        rc=$?
        err="$(cat "$tmp/err.txt")"
        case "$rc|:$out:" in
            "0|"*":$fake_home/.bun/bin:"*) pass "default PATH widen includes \$HOME/.bun/bin ($rel)" ;;
            *) fail "default PATH widen lacks \$HOME/.bun/bin ($rel): rc=$rc out='$out' err='$err'" ;;
        esac
        case "$rc|$out" in
            "0|"*":$fake_home/.local/bin:$fake_home/.bun/bin") pass "\$HOME/.bun/bin is appended last, after .local/bin ($rel)" ;;
            *) fail "\$HOME/.bun/bin is not the last PATH entry ($rel): out='$out'" ;;
        esac
        rm -rf "$tmp"
    done
fi

echo "== run-node: no usable node refuses a tool call, with or without HIMMEL_READINESS =="
fc="$UTILS_ROOT/failclosed"; rm -rf "$fc"; mkdir -p "$fc/plugin/hooks" "$fc/claude" "$fc/home"
cp "$REPO_ROOT/marketplace/plugins/himmel-ops/hooks/run-node.sh" "$fc/plugin/hooks/run-node.sh"
no_node() {
    local payload="$1"; shift
    out="$(printf '%s' "$payload" | PATH="$UTILS_DIR" HOME="$fc/home" RESOLVE_NODE_PROBE_DIRS="" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_NVM_ROOT="$fc/none" FNM_DIR="$fc/none" CLAUDE_DIR="$fc/claude" bash "$RUN" "$@" 2>"$fc/err.txt")"
    rc=$?; err="$(cat "$fc/err.txt")"
}
no_resolver() {
    local payload="$1"; shift
    rc=0; out="$(printf '%s' "$payload" | env -u CLAUDE_PROJECT_DIR CLAUDE_PLUGIN_ROOT="$fc/plugin" CLAUDE_DIR="$fc/claude" sh "$fc/plugin/hooks/run-node.sh" hook.js "$@" 2>&1)" || rc=$?
}
node_said() { case "$1" in "himmel: Node was not found, "*) return 0 ;; *) return 1 ;; esac; }
file_said() { case "$1" in "himmel: A file of himmel is missing or can't be read ("*) return 0 ;; *) return 1 ;; esac; }
for marker in 1 0 "" yes "1 "; do
    : > "$fc/claude/himmel-node.log"
    HIMMEL_READINESS="$marker" no_node "$CALL" "$fc/hook.js" --optional --fail-closed-when HIMMEL_READINESS=1 "$fc/guard.sh"
    logc="$(wc -l < "$fc/claude/himmel-node.log" | tr -d ' ')"
    if [ "$rc" -eq 2 ] && [ -z "$out" ] && node_said "$err" && [ "$logc" = 1 ]; then pass "no node, marker '$marker' -> rc2, the sentence, 1 log line"
    else fail "no node, marker '$marker' -> rc=$rc out='$out' err='$err' logc=$logc"; fi
done
HIMMEL_READINESS=1 no_resolver "$CALL" --optional --fail-closed-when HIMMEL_READINESS=1 guard.sh
if [ "$rc" -eq 2 ] && file_said "$out"; then pass "resolver missing, marker 1 -> rc2 with a reason"; else fail "resolver missing, marker 1 -> rc=$rc out='$out'"; fi
HIMMEL_READINESS=1 no_resolver "$STOP"
if [ "$rc" -eq 1 ] && file_said "$out"; then pass "resolver missing, marker 1 at a Stop -> rc1 with a reason"; else fail "resolver missing, marker 1, Stop -> rc=$rc out='$out'"; fi
HIMMEL_READINESS=1 no_node "$CALL" "$fc/hook.js" "$fc/other.sh" --fail-closed-when HIMMEL_READINESS=1
if [ "$rc" -eq 2 ] && node_said "$err"; then pass "no node, marker 1, the pair only as literal hook arguments -> rc2"; else fail "no node, marker 1, pair after the hook script -> rc=$rc err='$err'"; fi
HIMMEL_READINESS=1 no_node "$CALL" "$fc/hook.js" --fail-closed-when HIMMEL_WORKER=1 "$fc/other.sh"
if [ "$rc" -eq 2 ] && node_said "$err"; then pass "no node, marker 1, a different --fail-closed-when marker -> rc2"; else fail "no node, marker 1, other --fail-closed-when -> rc=$rc err='$err'"; fi
HIMMEL_READINESS='' no_resolver "$CALL"
if [ "$rc" -eq 2 ] && file_said "$out"; then pass "resolver missing, no marker -> rc2"; else fail "resolver missing, no marker -> rc=$rc out='$out'"; fi
if [ "$(id -u)" != 0 ]; then
    cp "$REPO_ROOT/marketplace/plugins/himmel-ops/hooks/resolve-node.sh" "$fc/plugin/hooks/resolve-node.sh"; chmod 000 "$fc/plugin/hooks/resolve-node.sh"
    HIMMEL_READINESS=1 no_resolver "$CALL" --optional --fail-closed-when HIMMEL_READINESS=1 guard.sh
    chmod 644 "$fc/plugin/hooks/resolve-node.sh"
    if [ "$rc" -eq 2 ] && file_said "$out"; then pass "resolver unreadable, marker 1 -> rc2 with a reason"; else fail "resolver unreadable, marker 1 -> rc=$rc out='$out'"; fi
fi

echo "== 14007: every early end answers by the event =="
E="$UTILS_ROOT/14007"; mkdir -p "$E"
read -r -a LSH <<< "${LAUNCHER_SH:-sh}"
EARLY_ENDS='nowhere no-resolver wrong-binary missing-dependency signal too-old ran-nothing no-runner'
mk_end() {
    t="$E/$1"; rm -rf "$t"; mkdir -p "$t/hooks" "$t/claude" "$t/home"
    cp "$RUN" "$t/hooks/run-node.sh"
    : > "$t/hooks/run-hook-with-bash.js"
    cat > "$t/hooks/resolve-node.sh" <<EOF
resolve_node() { printf '%s\n' '$t/node'; }
EOF
    local body='exit 0'
    case "$1" in
        nowhere) printf 'resolve_node() { return 1; }\n' > "$t/hooks/resolve-node.sh" ;;
        no-resolver) rm -f "$t/hooks/resolve-node.sh" ;;
        wrong-binary) printf '\177ELF\000\000\000\000' > "$t/node"; chmod +x "$t/node"; return 0 ;;
        missing-dependency) body='echo "cannot load a library" >&2; exit 1' ;;
        signal) body='kill -9 $$' ;;
        too-old) body='echo "SyntaxError: Unexpected token" >&2; exit 1' ;;
        no-runner) rm -f "$t/hooks/run-hook-with-bash.js" ;;
    esac
    printf '#!/bin/sh\n%s\n' "$body" > "$t/node"; chmod +x "$t/node"
}
reason_of() {
    case "$1" in
        nowhere) printf 'Node was not found' ;;
        no-resolver|no-runner) printf "is missing or can't be read" ;;
        *) printf 'ended without an answer (code ' ;;
    esac
}
ask() {
    local payload="$1"; shift
    out="$(printf '%s' "$payload" | env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PROJECT_DIR CLAUDE_DIR="$t/claude" HOME="$t/home" "${LSH[@]}" "$t/hooks/run-node.sh" "$t/hooks/run-hook-with-bash.js" "$@" 2>"$t/err.txt")"
    rc=$?
    err="$(cat "$t/err.txt")"
}
way_words() {
    case "$1" in
        alone) WORDS=(guard.sh) ;;
        chain) WORDS=(--chain guard.sh) ;;
        each) WORDS=(--chain --entry-timeout-s=120 --each guard.sh) ;;
    esac
}
one_line() {
    local line
    [ "$(grep -c '^himmel: ' "$t/err.txt")" = 1 ] || return 1
    line="$(grep '^himmel: ' "$t/err.txt")"
    case "$line" in *"$(reason_of "$1")"*) return 0 ;; *) return 1 ;; esac
}
expect() {
    local name="$1" want="$2"
    if [ "$rc" -eq "$want" ] && [ -z "$out" ]; then pass "$name"; else fail "$name -> rc=$rc out='$out' err='$err'"; fi
}
for end in $EARLY_ENDS; do
    mk_end "$end"
    told=1
    for way in alone chain each; do
        way_words "$way"
        ask "$CALL" "${WORDS[@]}"
        expect "14007 $end $way PreToolUse refuses" 2
        one_line "$end" || told=0
        for event in PermissionRequest PostToolUse PreCompact SessionStart SessionEnd Stop; do
            ask "{\"hook_event_name\":\"$event\"}" "${WORDS[@]}"
            expect "14007 $end $way $event ends with 1" 1
            { one_line "$end" && case "$err" in *'this hook did not run'*) true ;; *) false ;; esac; } || told=0
        done
    done
    if [ "$told" = 1 ]; then pass "14007 $end names its reason in one line"; else fail "14007 $end names its reason in one line -> last err='$err'"; fi
done
if [ "$(id -u)" != 0 ]; then
    mk_end no-runner; : > "$t/hooks/run-hook-with-bash.js"; chmod 000 "$t/hooks/run-hook-with-bash.js"
    ask "$CALL" guard.sh
    if [ "$rc" -eq 2 ] && one_line no-runner; then pass "14007 unreadable runner names its reason in one line"; else fail "14007 unreadable runner names its reason in one line -> rc=$rc err='$err'"; fi
    chmod 644 "$t/hooks/run-hook-with-bash.js"
fi

mk_end nowhere
ask '{"tool_name":"Bash"}' guard.sh; expect "14007 no event refuses" 2
ask '' guard.sh; expect "14007 empty input refuses" 2
ask '{"hook_event_name":"preToolUse"}' guard.sh; expect "14007 preToolUse refuses" 2
ask '{"hook_event_name":"PreToolUse","tool_input":{"command":"echo \"hook_event_name\":\"Stop\""}}' guard.sh
expect "14007 a tool call whose text names another event refuses" 2
for event in Stop PreCompact; do
    ask "{\"hook_event_name\":\"$event\",\"last\":\"PreToolUse \\\"hook_event_name\\\":\\\"PreToolUse\\\"\"}" guard.sh
    expect "14007 $event with the word PreToolUse in its text ends with 1" 1
done
ask '{"hook_event_name":"SomethingNew"}' guard.sh; expect "14007 unknown event ends with 1" 1
ask $'{ "hook_event_name" :\n\t "PreToolUse" }\r\n' guard.sh; expect "14007 white space around a PreToolUse key and value refuses" 2
ask $'{"hook_event_name":\r\n  "Stop"}' guard.sh; expect "14007 white space around a Stop key and value ends with 1" 1
ask '{}' --chain --lifecycle guard.sh; expect "14007 lifecycle with no event ends with 1" 1

for end in $EARLY_ENDS; do
    [ "$end" != no-runner ] || continue
    mk_end "$end"
    out="$(printf '%s' "$CALL" | env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PROJECT_DIR CLAUDE_DIR="$t/claude" HOME="$t/home" "${LSH[@]}" "$t/hooks/run-node.sh" "$t/peer-marker.mjs" verify --key-file "$t/key" 2>/dev/null)"
    rc=$?
    case "$rc:$out" in
        0:verified|1:unverified) fail "14007 peer mark kept at $end -> '$rc:$out'" ;;
        *) pass "14007 peer mark kept at $end" ;;
    esac
done

echo "== 14007: controls with a node that works =="
if ! command -v node >/dev/null 2>&1; then
    echo "  SKIP: no real node on PATH"
else
    G="$E/g"; mkdir -p "$G"
    RUNNER="$REPO_ROOT/scripts/hooks/run-hook-with-bash.js"
    guard() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$G/$1.sh"; chmod +x "$G/$1.sh"; }
    guard allow 'cat >/dev/null'
    guard refuse 'cat >/dev/null; echo no >&2; exit 2'
    guard one 'cat >/dev/null; exit 1'
    guard json 'cat >/dev/null; echo "{\"systemMessage\":\"a\"}"'
    # shellcheck disable=SC2016
    guard take 'cat > "$TAKE"'
    # shellcheck disable=SC2016
    guard seen 'cat >/dev/null; printf "%s" "${RUN_NODE_VERDICT-unset}" > "$TAKE"'
    # shellcheck disable=SC2016
    guard hang 'cat >/dev/null; echo $PPID > "$TAKE.new"; mv "$TAKE.new" "$TAKE"; sleep 5'
    printf '%s' "$CALL" > "$G/call.json"
    { printf '{"hook_event_name":"PreToolUse","pad":"'; head -c 5242880 /dev/zero | tr '\0' x; printf '"}\n\n'; } > "$G/big.json"
    printf '{"hook_event_name":"PreToolUse","pad":"\377\376\200"}\n' > "$G/bytes.json"
    words_for() {
        local way="$1" g="$G/$2.sh"
        case "$way" in
            alone) WORDS=("$g") ;;
            chain) WORDS=(--chain "$g") ;;
            each) WORDS=(--chain --entry-timeout-s=120 --each "$g") ;;
        esac
    }
    real() {
        out="$(env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PROJECT_DIR CLAUDE_DIR="$G/claude" TAKE="$G/take" "${LSH[@]}" "$RUN" "$RUNNER" "${WORDS[@]}" < "$G/$1.json" 2>"$G/err.txt")"
        rc=$?
        err="$(cat "$G/err.txt")"
    }
    as_today() {
        env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PROJECT_DIR TAKE="$G/want" node "$RUNNER" "${WORDS[@]}" < "$G/$1.json" >/dev/null 2>&1
    }
    check() {
        local name="$1" want_rc="$2" want_out="$3" want_err="$4"
        if [ "$rc" -eq "$want_rc" ] && [ "$out" = "$want_out" ] && [ "$err" = "$want_err" ]; then pass "$name"; else fail "$name -> rc=$rc out='$out' err='$err'"; fi
    }
    for way in alone chain each; do
        words_for "$way" allow; real call; check "14007 control allow $way" 0 '' ''
        words_for "$way" refuse; real call; check "14007 control refuse $way" 2 '' 'no'
        words_for "$way" one; real call
        want=1; [ "$way" != each ] || want=0
        if [ "$rc" -eq "$want" ]; then pass "14007 control 1 $way"; else fail "14007 control 1 $way -> rc=$rc err='$err'"; fi
        words_for "$way" json; real call; check "14007 control JSON $way" 0 '{"systemMessage":"a"}' ''
        words_for "$way" take; rm -f "$G/take" "$G/want"; as_today big; real big
        if [ "$rc" -eq 0 ] && [ -s "$G/want" ] && cmp -s "$G/take" "$G/want"; then pass "14007 control 5 MB input arrives whole $way"; else fail "14007 control 5 MB input arrives whole $way -> rc=$rc err='$err'"; fi
        words_for "$way" take; rm -f "$G/take" "$G/want"; as_today bytes; real bytes
        if [ "$rc" -eq 0 ] && [ -s "$G/want" ] && cmp -s "$G/take" "$G/want"; then pass "14007 control bytes that are no valid text arrive as today $way"; else fail "14007 control bytes that are no valid text arrive as today $way -> rc=$rc err='$err'"; fi
        words_for "$way" seen; rm -f "$G/take"; real call
        if [ "$rc" -eq 0 ] && [ "$(cat "$G/take" 2>/dev/null)" = unset ]; then pass "14007 control a check sees no RUN_NODE_VERDICT $way"; else fail "14007 control a check sees no RUN_NODE_VERDICT $way -> rc=$rc saw='$(cat "$G/take" 2>/dev/null)'"; fi

        words_for "$way" hang; rm -f "$G/take"
        env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PROJECT_DIR CLAUDE_DIR="$G/claude" TAKE="$G/take" "${LSH[@]}" "$RUN" "$RUNNER" "${WORDS[@]}" < "$G/call.json" >/dev/null 2>&1 &
        launcher=$!
        tries=0
        while [ ! -f "$G/take" ] && [ "$tries" -lt 100 ]; do sleep 0.1; tries=$((tries + 1)); done
        kill -TERM "$launcher" 2>/dev/null
        wait "$launcher"
        rc=$?
        node_pid="$(cat "$G/take" 2>/dev/null)"
        if [ -n "$node_pid" ] && [ "$rc" -eq 2 ] && ! kill -0 "$node_pid" 2>/dev/null; then pass "14007 a stop leaves no Node, $way"; else fail "14007 a stop leaves no Node, $way -> rc=$rc node='$node_pid'"; fi
    done
    WORDS=(--optional "$G/absent.sh"); real big; check "14007 control input not read leaves stderr alone" 0 '' ''
    for want in allow:90 one:91 refuse:92; do
        words_for chain "${want%:*}"
        env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PROJECT_DIR CLAUDE_DIR="$G/claude" sh -c 'RUN_NODE_ASKED_BY=$$ "$@"; exit $?' sh "${LSH[@]}" "$RUN" "$RUNNER" "${WORDS[@]}" < "$G/call.json" >/dev/null 2>&1
        rc=$?
        if [ "$rc" = "${want#*:}" ]; then pass "a caller that asks for the verdict gets it: $want"; else fail "a caller that asks for the verdict gets it: $want -> rc=$rc"; fi
    done
    for want in allow:0 one:1 refuse:2; do
        words_for chain "${want%:*}"
        for stale in 1 '' '*' 1:9; do
            RUN_NODE_VERDICT=1 RUN_NODE_ASKED_BY=$stale real call
            if [ "$rc" = "${want#*:}" ]; then pass "an inherited request ('$stale') changes no code: $want"; else fail "an inherited request ('$stale') changes no code: $want -> rc=$rc"; fi
        done
    done
    printf 'process.stderr.write(process.env.RUN_NODE_VERDICT || "unset");\nprocess.exit(Number(require("fs").readFileSync(0, "utf8").trim()));\n' > "$G/other.js"
    out="$(printf '7\n' | env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PROJECT_DIR -u RUN_NODE_VERDICT "${LSH[@]}" "$RUN" "$G/other.js" 2>"$G/err.txt")"
    rc=$?; err="$(cat "$G/err.txt")"
    check "14007 control a second program keeps its code and reads its input itself" 7 '' 'unset'
fi

echo
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; else echo "$failures FAILURE(S)"; exit 1; fi
