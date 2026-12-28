#!/usr/bin/env bash
# evidence: a very large fetch call for a walled page is refused every time; before, the hook launcher sometimes crashed on it and the call went ahead
# verify: fix
# mutate: marketplace/plugins/himmel-ops/hooks/run-hook-with-bash.js::return fs.readFileSync(0).toString('utf8');
# not-shown: the skip wrapper scripts/hooks/guardrail-skip-in-himmel.js, whose own suite stands in for the crash
# not-shown: macOS, Windows, other node versions, and a real fetch, which needs the network
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "EVIDENCE-SETUP $1"; exit 2; }

cd "${EVIDENCE_REPO:-$(pwd)}" || setup "no repository"
PLUGIN="marketplace/plugins/himmel-ops"
[ -f "$PLUGIN/hooks/hooks.json" ] || setup "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-14399.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
ulimit -c 0
unset WALLED_TOOLING_DIR
export HOME="$w/home"
export GIT_CONFIG_NOSYSTEM="1"
export CLAUDE_PLUGIN_ROOT="$w/plugin" CLAUDE_CONFIG_DIR="$w/cfg" CLAUDE_PROJECT_DIR="$w/repo"
export WEBFETCH_WALLED_LOG="/dev/null"
export HIMMEL_WEBFETCH_WALLED_OK="0"
mkdir -p "$HOME" "$CLAUDE_PLUGIN_ROOT" "$CLAUDE_CONFIG_DIR" || setup "fixture folders"
cp -R "$PLUGIN/hooks" "$CLAUDE_PLUGIN_ROOT/hooks" || setup "fixture plugin"
git init -q "$w/repo" || setup "fixture repo"
cmd="$(jq -r '.hooks.PreToolUse[].hooks[].command | select(contains("redirect-webfetch-walled-hosts.sh"))' "$PLUGIN/hooks/hooks.json")"
[ -n "$cmd" ] || setup "no wired walled-page command"

call() { jq -nc --argjson n "$1" --arg u "$2" '{session_id:"s",tool_use_id:("a" * $n),tool_name:"WebFetch",tool_input:{url:$u,prompt:"p"}}'; }
large="$(call 10100000 'https://x.com/a/status/1')" || setup "no large call"
plain="$(call 8 'https://example.com/')" || setup "no plain call"

printf '%s' "$plain" | sh -c "$cmd" >/dev/null 2>&1
rc=$?
echo "a small call for an open page: exit $rc (0 lets it through)"
[ "$rc" -eq 0 ] || fail "an open page was not let through"

refused=0 crashed=0 through=0
for _ in $(seq 100); do
    printf '%s' "$large" | sh -c "$cmd" >/dev/null 2>&1
    rc=${PIPESTATUS[1]}
    case "$rc" in
        2) refused=$((refused + 1)) ;;
        134 | 139) crashed=$((crashed + 1)) ;;
        *) through=$((through + 1)) ;;
    esac
done
echo "a large call for a walled page, 100 times:"
echo "  refused:                   $refused"
echo "  launcher crashed:          $crashed"
echo "  let through without crash: $through"
[ "$refused" -eq 100 ] || fail "the walled page was not refused every time"
echo "EVIDENCE-CLAIM holds"
