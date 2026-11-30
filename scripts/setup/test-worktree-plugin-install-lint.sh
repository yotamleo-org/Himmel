#!/usr/bin/env bash
# test-worktree-plugin-install-lint.sh — the lint behind doctor C76: no file outside
# the table below runs `claude plugin install`, so a worker launch, a worktree setup or a
# close never adds a plugin install of its own (Claude Code itself records one per
# folder; that source is a separate fix). A new call site must be added to ALLOWED with its
# reason, which a reviewer then reads. Comment, echo and printf lines never count.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

PASS=0
FAIL=0
_pass() { printf 'PASS  %s\n' "$1"; PASS=$(( PASS + 1 )); }
_fail() { printf 'FAIL  %s\n  -> %s\n' "$1" "$2"; FAIL=$(( FAIL + 1 )); }

ALLOWED=(
    'marketplace/.claude-plugin/marketplace.json|description text'
    'scripts/adopt.sh|adopter setup, runs install-plugins.sh for the adopter project'
    'scripts/cloud/setup-env.sh|cloud sandbox, user scope'
    'scripts/himmel-doctor.sh|remedy text'
    'scripts/himmelctl/lib/probes.js|error message text'
    'templates/luna-second-brain/scripts/upgrade.sh|report row text for the vault'
    'scripts/himmel-update.sh|reinstall of an enabled plugin, user scope'
    'scripts/lib/vmsdk.py|test VM, --scope user'
    'scripts/machine-setup/install-plugins.sh|the scoped installer driven by setup and adopt'
    'scripts/machine-setup/migrate-plugin-to-himmel.sh|one-time migration of a plugin the user already has'
    'scripts/machine-setup/plugin-profile.sh|message text'
    'scripts/vm/adopt-plugins-e2e.sh|VM e2e comment'
    'templates/luna-second-brain/scripts/setup.sh|message text for the vault'
)

RE="[\"} ]plugin +install\\b|['\"]plugin['\"], *['\"]install['\"]"

offenders() {
    local root="$1" f code
    while IFS= read -r f; do
        [ -f "$root/$f" ] || continue
        code="$(grep -v -E '^[[:space:]]*(#|//)' "$root/$f" 2>/dev/null | grep -v -E '^[[:space:]]*(echo|printf) ([^`$]|[$][^(])*$')"
        if grep -q -E "$RE" <<< "$code"; then printf '%s\n' "$f"; fi
    done
}

allowed_file() {
    local f="$1" row
    for row in "${ALLOWED[@]}"; do [ "${row%%|*}" = "$f" ] && return 0; done
    return 1
}

candidates() {
    local all
    all="$(git -C "$REPO_ROOT" ls-files)" || return 1
    [ -n "$all" ] || return 1
    printf '%s\n' "$all" | grep -v -E '(^|/)test-|^docs/|\.md$|^scripts/eval/|fixtures/|/tests?/'
}

bad=""
if cands="$(candidates)"; then
    while IFS= read -r f; do allowed_file "$f" || bad="$bad $f"; done < <(printf '%s\n' "$cands" | offenders "$REPO_ROOT")
else
    bad=" (the candidate scan itself failed)"
fi
NAME="no tracked file outside the allowed table runs a plugin install"
if [ -z "$bad" ]; then _pass "$NAME"; else _fail "$NAME" "not in ALLOWED:$bad"; fi

launch_paths="scripts/handover/chief-kit/headed-arm-worker.sh scripts/handover/chief-kit/close-wrapped-worker.sh scripts/handover/chief-kit/close-sweep.sh scripts/worktree.sh scripts/_new-worktree.sh scripts/lanes/worker-claude-launcher.sh"
hits=""
for f in $launch_paths; do
    [ -f "$REPO_ROOT/$f" ] || { hits="$hits (missing: $f)"; continue; }
    [ -z "$(printf '%s\n' "$f" | offenders "$REPO_ROOT")" ] || hits="$hits $f"
done
NAME="the worker launch, worktree setup and close scripts run no plugin install"
if [ -z "$hits" ]; then _pass "$NAME"; else _fail "$NAME" "$hits"; fi

T="${TMPDIR:-/tmp}"; T="${T%/}/test-nwpi-$$"
mkdir -p "$T/scripts" || exit 2
# shellcheck disable=SC2064
trap "rm -rf '$T'" EXIT
printf '#!/usr/bin/env bash\nclaude plugin install qmd@himmel --scope project\n' > "$T/scripts/new-launch.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n"$claude_bin" plugin install "$spec" --scope local\n' > "$T/scripts/quoted.sh"
printf 'run_step(["claude","x"])\nspawn("claude", ["plugin", "install", id])\n' > "$T/scripts/spawn.mjs"
printf '#!/usr/bin/env bash\n# claude plugin install qmd@himmel\necho "run: claude plugin install x"\nprintf "claude plugin install y"\n' > "$T/scripts/text-only.sh"
got="$(printf '%s\n' scripts/new-launch.sh scripts/quoted.sh scripts/spawn.mjs scripts/text-only.sh | offenders "$T" | tr '\n' ' ')"
NAME="the lint flags a planted project-scope install, a quoted-binary one and a spawn-argument one, and not comment or echo text"
if [ "$got" = "scripts/new-launch.sh scripts/quoted.sh scripts/spawn.mjs " ]; then _pass "$NAME"; else _fail "$NAME" "flagged=[$got]"; fi

# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n"$BIN" plugin install "$spec" --scope project\n' > "$T/scripts/bin-var.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\necho "done: $(claude plugin install x --scope local)"\n' > "$T/scripts/echo-subst.sh"
got="$(printf '%s\n' scripts/bin-var.sh scripts/echo-subst.sh | offenders "$T" | tr '\n' ' ')"
NAME="the lint flags an install through any variable binary, and one run inside a command substitution on an echo line"
if [ "$got" = "scripts/bin-var.sh scripts/echo-subst.sh " ]; then _pass "$NAME"; else _fail "$NAME" "flagged=[$got]"; fi

NAME="a scan that finds no candidate file fails instead of passing empty"
if candidates >/dev/null 2>&1 && ! (REPO_ROOT="$T/no-such-repo"; candidates) >/dev/null 2>&1; then _pass "$NAME"; else _fail "$NAME" "the candidate scan does not fail on an unreadable repo"; fi

NAME="a planted file is refused because it is not in the allowed table"
if ! allowed_file scripts/new-launch.sh && allowed_file scripts/himmel-update.sh; then _pass "$NAME"; else _fail "$NAME" "table check wrong"; fi

echo ""
printf 'Results: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
