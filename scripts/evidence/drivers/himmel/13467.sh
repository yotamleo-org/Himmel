#!/usr/bin/env bash
# evidence: an old or missing usage reading starts no Claude thread, no Codex thread, no worker and no plugin evaluation, and a clear yes starts each of them
# verify: fix
# mutate: scripts/t3/launch-preflight.sh::*) refuse B "BANK unreadable lane=native
# not-shown: a real launch and the real usage of an account; the answers of the usage check are made up. The nightly and weekly jobs, the scheduled launch and the second try of an API call are covered by their own tests
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

# shellcheck source=scripts/lib/prim.sh
. scripts/lib/prim.sh || fail "scripts/lib/prim.sh is missing"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" LAUNCH_PREFLIGHT_NO_FETCH=1 LAUNCH_PREFLIGHT_LINT="$w/lint.sh" LAUNCH_PREFLIGHT_USAGE_PREFLIGHT="$w/usage.sh" CODEX_USAGE_CACHE="$w/codex.json"
tree="$w/tree"
mkdir -p "$HOME" "$w/repo" "$w/bin" "$tree/scripts/handover/chief-kit" "$tree/scripts/lib"
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/lint.sh"
printf '#!/usr/bin/env bash\ncat "%s/verdict"\n' "$w" > "$w/usage.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n[ "$1" != acquire ] || echo "release-token: \\`host-pid42\\`"\n' > "$tree/scripts/handover/queue-lock.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$tree/scripts/handover/chief-kit/append-results.sh"
printf '#!/usr/bin/env bash\necho "99.0.0 (Claude Code)"\n' > "$w/bin/claude"
chmod +x "$w/bin/claude"
cp "$w/usage.sh" "$tree/scripts/lib/usage-preflight.sh"
cp scripts/handover/worker-start.sh "$tree/scripts/handover/"
cp scripts/lib/git-clean.sh scripts/lib/canon-path.sh "$tree/scripts/lib/"
cp scripts/plugin-eval-preflight.sh "$tree/scripts/"
printf '# ABC-1 launch brief\nROUTE: build\n\n> **Writes:** docs/x.md\n' > "$w/brief.md"
{ git init -q "$tree" && git init -q "$w/work"; } || fail "no made-up repository"
git -C "$w/work" -c user.name=ev -c user.email=ev commit -q --allow-empty -m base || fail "no made-up commit"
base="$(git -C "$w/work" rev-parse HEAD)"

claude_thread() { bash scripts/t3/launch-preflight.sh check "$w/brief.md" --repo "$w/repo" --instance claudeAgent_x --model sonnet --effort high; }
codex_thread() { bash scripts/t3/launch-preflight.sh check "$w/brief.md" --repo "$w/repo" --instance codex_x; }
worker() { (cd "$w/work" && bash "$tree/scripts/handover/worker-start.sh" "$w/brief.md" "$base" effort=high model=m); }
plugin_eval() { PATH="$w/bin:$PATH" bash "$tree/scripts/plugin-eval-preflight.sh"; }

wrong=""
try() {
    local want="$1" what="$2" got=starts
    "$what" > "$w/out" 2>&1 || got=refused
    echo "  $what: $got"
    [ "$got" = "$want" ] || { wrong="$wrong $what"; tail -n 3 "$w/out" | sed 's/^/    /'; }
}
week() { printf '{"capturedAt":"%s","limits":[{"usedPercent":10,"windowDurationMins":10080,"resetsAt":"2099-01-01T00:00:00Z"}]}\n' "$1" > "$CODEX_USAGE_CACHE"; }

echo "the usage is read and there is room:"
echo PROCEED > "$w/verdict"
week "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
for what in claude_thread codex_thread worker plugin_eval; do try starts "$what"; done
for answer in BANK-STALE BANK-UNKNOWN; do
    echo "the usage cannot be read ($answer):"
    echo "$answer" > "$w/verdict"
    week 2020-01-01T00:00:00Z
    for what in claude_thread codex_thread worker plugin_eval; do try refused "$what"; done
done
[ -z "$wrong" ] || fail "wrong answer for:$wrong"
echo "EVIDENCE-CLAIM holds"
