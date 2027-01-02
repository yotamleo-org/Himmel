#!/usr/bin/env bash
# Promise: a title that main cannot take stops its own pull request, and a robot's or an outsider's change needs no ticket.
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)" || exit 1
# shellcheck source=../lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 1
T="$(tmpdir)" || exit 1
trap 'rm -rf "$T"' EXIT
fails=0

awk '/^      - name: The title is one that main can take$/ { on = 1; next }
  on && /^      - / { exit }
  on && run { sub(/^          /, ""); print }
  on && /^        run: \|$/ { run = 1 }' "$root/.github/workflows/pr.yml" > "$T/step.sh"
[ -s "$T/step.sh" ] || { echo 'FAIL - pr.yml has no step for the title' >&2; exit 1; }
if grep -q "if: .*github.event_name == 'pull_request' }}$" < <(grep -A1 '^      - name: The title is one that main can take$' "$root/.github/workflows/pr.yml"); then
  echo 'ok - a run started for the checksum robot has no pull request in its event and asks for no title'
else
  echo 'FAIL - the title step also runs where no pull request is in the event' >&2; fails=$((fails + 1))
fi

R="$T/repo"
mkdir -p "$R/scripts/lib" "$R/scripts/hooks" "$R/scripts/ci" "$T/bin" || exit 1
cp "$root/scripts/lib/"{check-pr-title,ticket-id-internal,load-dotenv,project-mode}.sh "$R/scripts/lib/"
cp "$root/scripts/hooks/check-commit-msg.sh" "$R/scripts/hooks/"
cp "$root/scripts/ci/ticket-id-internal-authors.txt" "$R/scripts/ci/"
g() { git -C "$R" -c user.name='dependabot[bot]' -c user.email=t@example.com "$@"; }
g init -q && g add -A && g commit -qm start || exit 1
printf 'exit 0\n' > "$R/scripts/lib/check-pr-title.sh"
g commit -qam 'the change weakens its own check' || exit 1
cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1 $2 $3 $4" = 'api repos/o/r/pulls/7 --jq .title' ] && printf '%s\n' "$TITLE"
GH
chmod +x "$T/bin/gh"

row() {
  local want="$1" what="$2" rc=0
  rm -rf "$T/runner" && mkdir "$T/runner"
  (cd "$R" && env PATH="$T/bin:$PATH" RUNNER_TEMP="$T/runner" GITHUB_REPOSITORY=o/r PR=7 TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME \
    ACCOUNT="$3" TITLE="$4" bash -e "$T/step.sh") > "$T/out" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || rc=1
  if [ "$rc" = "$want" ]; then echo "ok - $what"; else echo "FAIL - $what: want $want, got $rc: $(tail -3 "$T/out")" >&2; fails=$((fails + 1)); fi
}
own="$(grep -v '^#' "$root/scripts/ci/ticket-id-internal-authors.txt" | grep -m1 .)"
row 0 'our account with a ticket' "$own" 'fix(x): [ACME-1] it works'
row 1 'our account without a ticket, though the commits carry a robot as author' "$own" 'chore(deps): bump a from 1 to 2'
row 0 'dependabot without a ticket' 'dependabot[bot]' 'chore(deps): Bump a from 1 to 2 in /core'
row 0 'another robot without a ticket' 'github-actions[bot]' 'chore(hooks): the newest checksums'
row 1 'another robot without the shape' 'github-actions[bot]' 'the newest checksums'
row 0 'an outsider without a ticket' somebody 'fix(x): it works'
row 1 'an outsider without the shape' somebody 'It works now'
row 1 'an account that only looks like the robot' 'dependabot-bot' 'Bump a from 1 to 2'

[ "$fails" -eq 0 ] || { echo "$fails failed" >&2; exit 1; }
echo 'all passed'
