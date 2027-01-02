#!/usr/bin/env bash
# test-full-run-green.sh: a release is built only after a finished, green full run of main at its commit.
# Promise: a version whose commit was never fully tested, or tested red, is not published.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
workflow="$here/../../.github/workflows/release.yml"
tmp="$(mktemp -d "${TMPDIR:-$HOME}/full-run-green.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
sha=1111111111111111111111111111111111111111
other=2222222222222222222222222222222222222222
fail=0
ok() { echo "PASS $1"; }
no() { echo "FAIL $1"; fail=1; }

cat > "$tmp/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$ANSWERS/asked"
[ ! -e "$ANSWERS/broken" ] || { echo "HTTP 503" >&2; exit 1; }
cat "$ANSWERS/runs"
STUB
chmod +x "$tmp/gh"
run() {
    local status="$1" conclusion="$2" commit="${3:-$sha}" branch="${4:-main}" event="${5:-workflow_dispatch}" hour="${6:-10}"
    jq -nc --arg s "$status" --arg c "$conclusion" --arg h "$commit" --arg b "$branch" --arg e "$event" --arg t "$hour" \
        '{status:$s, conclusion:(if $c == "" then null else $c end), head_sha:$h, head_branch:$b, event:$e, created_at:"2027-01-01T\($t):00:00Z", run_number:($t | tonumber), html_url:"https://example.invalid/run"}'
}
ask() { ANSWERS="$tmp" GITHUB_REPOSITORY=o/r PATH="$tmp:$PATH" bash "$here/full-run-green.sh" "$sha" > "$tmp/out" 2>&1; }
runs() { jq -sc '{workflow_runs: .}' > "$tmp/runs"; }
goes() { if ask; then ok "$1"; else no "$1: $(cat "$tmp/out")"; fi; }
stops() {
    ask
    if [ "$?" -eq 1 ] && grep -q 'nothing is published' "$tmp/out" && grep -q 'gh workflow run ci.yml --ref main' "$tmp/out"; then ok "$1"; else no "$1: $(cat "$tmp/out")"; fi
}

run completed success | runs;                                   goes  "a green full run of main at the commit"
if grep -qF "head_sha=$sha&branch=main&event=workflow_dispatch" "$tmp/asked"; then ok "the question names the commit, main and the full run"; else no "asked: $(cat "$tmp/asked")"; fi
{ run completed success "" "" "" 12; run completed failure "" "" "" 10; } | runs; goes "red first, green later"
: | runs;                                                       stops "no run at all"
run completed failure | runs;                                   stops "a red run"
run in_progress "" | runs;                                      stops "a running one"
run completed cancelled | runs;                                 stops "a cancelled one"
run completed "success but odd" | runs;                         stops "a result that only begins like success"
{ run completed success "" "" "" 10; run completed failure "" "" "" 12; } | runs; stops "green first, red later"
run completed success "$sha" feature pull_request | runs;       stops "a pull request's run"
run completed success "$sha" main pull_request | runs;          stops "a pull request's run from a branch named main"
run completed success "$other" | runs;                          stops "a green run of another commit"
echo '{"message":"x"}' > "$tmp/runs";                           stops "an answer without runs"
echo 'not json' > "$tmp/runs";                                  stops "an answer that cannot be read"
: > "$tmp/runs";                                                stops "an empty answer"
run completed success | runs; : > "$tmp/broken";                stops "GitHub does not answer"
rm "$tmp/broken"

ask_line="$(grep -n 'full-run-green.sh' "$workflow" | cut -d: -f1)"
build_line="$(grep -n 'build-tarball.sh' "$workflow" | cut -d: -f1)"
if [ -n "$ask_line" ] && [ "$ask_line" -lt "$build_line" ]; then ok "release.yml asks before it builds"; else no "release.yml: asks at '$ask_line', builds at '$build_line'"; fi
if [ "$(grep -cE '^ +actions: read$' "$workflow")" = 1 ] && ! grep -qE 'actions: write' "$workflow"; then ok "the job may read runs and not change them"; else no "release.yml: the right to read runs"; fi
exit "$fail"
