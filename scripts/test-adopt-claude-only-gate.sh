#!/usr/bin/env bash
set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
adopt="$repo_root/scripts/adopt.sh"
command -v jq >/dev/null 2>&1 || { echo 'FAIL: jq required' >&2; exit 1; }
fail() { echo "FAIL: $1" >&2; exit 1; }
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

work=$(mktemp -d "${TMPDIR:-/tmp}/himmel-adopt-claude-only.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT
export HIMMEL_PROVENANCE_DIR="$work/prov"
export CLAUDE_CONFIG_DIR="$work/claude-config"
saved_path="$PATH"
mkdir -p "$work/bin" "$work/codex-bin" || exit 1
cat > "$work/bin/claude" <<STUB || exit 1
#!/usr/bin/env bash
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
if [ "\$1" = "plugin" ] && [ "\$2" = "list" ]; then
  jq -r '.enabledPlugins | keys[]' "$repo_root/docs/setup/settings-template.json"
fi
exit 0
STUB
chmod +x "$work/bin/claude" || exit 1
printf '#!/usr/bin/env bash\nexit 0\n' > "$work/codex-bin/codex" || exit 1
chmod +x "$work/codex-bin/codex" || exit 1

# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh" || exit 1
for _tool in bash git jq python3 grep sed cat cp mv rm ln mkdir chmod diff wc tr head tail basename dirname mktemp dd sort cut xargs date stat uname id awk cmp find; do
  link_hermetic_tool "$_tool" || exit 1
done
if command -v sha256sum >/dev/null 2>&1; then
  link_hermetic_tool sha256sum || exit 1
else
  link_hermetic_tool shasum || exit 1
fi
real_python3=$(command -v python3) || exit 1
rm -f "$work/bin/python3" || exit 1
cat > "$work/bin/python3" <<STUB || exit 1
#!/usr/bin/env bash
if [ "\$1" = "-m" ] && [ "\$2" = "pip" ]; then
  echo 'pip unavailable in offline test fixture' >&2
  exit 1
fi
exec "$real_python3" "\$@"
STUB
chmod +x "$work/bin/python3" || exit 1
qmd_free_path=$(scrub_path "$PATH" qmd bun npm node uv pipx codex) || exit 1
hermetic_path="$work/bin:$qmd_free_path"

HEAD40=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
cat > "$work/gh" <<STUB || exit 1
#!/usr/bin/env bash
case "\$1 \$2" in
  'pr view') printf '%s\n' '{"number":42,"title":"fix: a softer jump","headRefOid":"$HEAD40","url":"https://github.com/adopter/project/pull/42"}' ;;
  'repo view')
    case "\$*" in
      *defaultBranchRef*) echo main ;;
      *'json url'*) echo https://github.com/adopter/project ;;
      *) echo adopter/project ;;
    esac ;;
  'api graphql')
    case "\$*" in
      *reviewThreads*) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}}}' ;;
      *reviews*) echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":0,"nodes":[]}}}}}' ;;
      *) exit 1 ;;
    esac ;;
  'api repos/adopter/project/contents/scripts/ci/ci-trust-paths.txt?ref=main')
    git show refs/heads/main:scripts/ci/ci-trust-paths.txt 2>/dev/null || { echo 'HTTP 404' >&2; exit 1; } ;;
  'api repos/adopter/project/pulls/42/reviews'*) echo '[]' ;;
  'api repos/adopter/project/pulls/42') case "\$*" in *--jq*) echo '$HEAD40|1' ;; *) echo '{"created_at":"2026-01-01T00:00:00Z"}' ;; esac ;;
  'api repos/adopter/project/commits/$HEAD40/check-suites'*) echo '{"check_suites":[]}' ;;
  'api repos/adopter/project/commits/$HEAD40') echo '{"commit":{"committer":{"date":"2026-01-01T00:00:00Z"}}}' ;;
  'api repos/adopter/project/issues/42/comments'*) echo '[]' ;;
  'api search/issues'*) echo 1 ;;
  'api repos/adopter/project/pulls/42/files'*) printf 'README.md\t\n' ;;
  'api repos/adopter/project/commits/$HEAD40/check-runs'*) echo '{"total_count":1,"check_runs":[{"name":"tests","status":"completed","conclusion":"success"}]}' ;;
  'api repos/adopter/project/commits/$HEAD40/statuses'*) echo '[{"context":"ci","state":"success","creator":{"id":1}}]' ;;
  *) printf 'unexpected gh fixture request: %s\n' "\$*" >&2; exit 1 ;;
esac
STUB
mkdir -p "$work/gh-bin" && mv "$work/gh" "$work/gh-bin/gh" && chmod +x "$work/gh-bin/gh" || exit 1
jq -n --arg h "$HEAD40" '{tool_name:"Bash",cwd:"",tool_input:{command:("gh pr merge 42 --squash --match-head-commit " + $h)}}' > "$work/payload.json" || exit 1

adopt_project() {
  local name="$1" pathv="$2" target="$work/$1" home="$work/$1-home"
  mkdir -p "$target/.claude" "$home"
  printf '{"permissions":{"allow":["Read"]}}\n' > "$target/.claude/settings.json"
  ( unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
    HOME="$home" PATH="$pathv" bash "$adopt" --profile core --scope project --target "$target" >/dev/null ) || return 1
  ( unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
    HOME="$home" git -C "$target" init -q -b main \
      && HOME="$home" git -C "$target" config user.name fixture \
      && HOME="$home" git -C "$target" config user.email fixture@example.invalid \
      && HOME="$home" git -C "$target" config --local himmel.coderabbit true \
      && HOME="$home" git -C "$target" remote add origin https://github.com/adopter/project.git \
      && HOME="$home" git -C "$target" add scripts/ci/ci-trust-paths.txt \
      && HOME="$home" git -C "$target" -c commit.gpgsign=false commit -q -m 'chore: install merge trust policy' ) || return 1
}

gate_run() {
  local name="$1"
  shift
  printf '%s\n' "$@" > "$work/$name/.git/cr-critic-scores.jsonl"
  gate_hook "$name"
}

gate_hook() {
  local name="$1" target="$work/$1" home="$work/$1-home" hook_cmd
  hook_cmd=$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[] | select(.command | contains("block-unresolved-cr-merge.sh")) | .command] | if length == 1 then .[0] else empty end' "$target/.claude/settings.json")
  [ -n "$hook_cmd" ] || fail "$name: no merge gate wired"
  jq --arg cwd "$target" '.cwd = $cwd' "$work/payload.json" > "$work/payload-$name.json"
  (
    cd "$target" || exit 1
    unset GH GH_CMD CR_PROFILE CRITICS_JSON CRITICS_BASE_JSON CRITICS_LOCAL_JSON
    unset CR_MERGE_GATE_OK CI_MERGE_GATE_OK HIMMEL_CONSOLE_LEG HIMMELCTL_CACHE_DIR
    PATH="$work/gh-bin:$saved_path" HOME="$home" CLAUDE_PROJECT_DIR="$target" \
      bash -c "$hook_cmd" < "$work/payload-$name.json"
  )
}

claude_ok="{\"kind\":\"avail\",\"head\":\"$HEAD40\",\"model\":\"claude\",\"status\":\"ok\"}"
codex_ok="{\"kind\":\"avail\",\"head\":\"$HEAD40\",\"model\":\"codex\",\"status\":\"ok\"}"

adopt_project claude-only "$hermetic_path" || fail "C1: adopting the Claude-only project failed"
rc=0; out=$(gate_run claude-only "$claude_ok" 2>&1) || rc=$?
[ "$rc" -eq 0 ] || fail "C1: a Claude-only adopter with a Claude review at the head is held (rc=$rc): $out"
echo "ok: C1 a Claude-only adopter merges after its Claude review"

rc=0; out=$(gate_run claude-only 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grepq "$out" -F 'no finished /pr-check'; } || fail "C2: a Claude-only adopter with no review at the head gets a note (rc=$rc): $out"
echo "ok: C2 a Claude-only adopter with no review at the head gets a note"

overlay="$work/claude-only/scripts/cr/critics.local.json"
[ -f "$overlay" ] || fail "C3: no Claude-only overlay seeded"
jq -e '[.panel[] | select(.slug == "codex")][0] | .mode == "best-effort" and .required == false' "$overlay" >/dev/null \
  || fail "C3: the seeded overlay does not relax the codex row"
jq -e '[.panel[] | select(.slug == "claude")][0] | .mode == "hard"' "$overlay" >/dev/null \
  || fail "C3: the seeded overlay has no hard claude row"
[ "$(jq -c '[.panel[] | select(.slug == "claude")][0] | [.model, .effort]' "$overlay")" = "$(jq -c '.claude_floor | [.model, .effort]' "$repo_root/scripts/handover/critics.json")" ] \
  || fail "C3: with no node on PATH the claude row is not the registry's claude_floor model and effort"
echo "ok: C3 the seeded overlay relaxes codex and makes claude the hard reviewer"

adopt_project codex-station "$work/codex-bin:$hermetic_path" || fail "N1: adopting the codex project failed"
[ ! -e "$work/codex-station/scripts/cr/critics.local.json" ] || fail "N1: an overlay was seeded on a station that has codex"
rc=0; out=$(gate_run codex-station "$claude_ok" 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grepq "$out" -F 'no finished /pr-check'; } || fail "N1: a Codex-enabled adopter with no /pr-check at the head gets a note (rc=$rc): $out"
rc=0; out=$(gate_run codex-station "$codex_ok" 2>&1) || rc=$?
[ "$rc" -eq 0 ] || fail "N1: a Codex-enabled adopter with a codex pass must merge (rc=$rc): $out"
echo "ok: N1 a Codex-enabled adopter keeps codex hard and required"

reviewed() {
  local target="$work/$1" role="$2" model="$3" writer="${4:-}"
  ( cd "$target" && unset HIMMEL_REPO && PATH="$saved_path" HOME="$work/$1-home" \
      bash "$repo_root/scripts/handover/record-review.sh" "$role" feat/x "$HEAD40" "$model" ${writer:+"$writer"} >/dev/null ) \
    || fail "recording the $role answer in $1 failed"
}
older() {
  printf '{"kind":"avail","head":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","model":"codex","status":"ok"}\n' > "$work/$1/.git/cr-critic-scores.jsonl"
}
expect() {
  local row="$1" want="$2" name="$3" rc=0
  out=$(gate_hook "$name" 2>&1) || rc=$?
  [ "$rc" -eq "$want" ] || fail "$row ($name): want exit $want, got $rc: $out"
}
says() { grepq "$out" -F -- "$2" || fail "$1: the answer does not say '$2': $out"; }

NOTE='no finished /pr-check is recorded for commit'
for name in claude-only codex-station; do
  older "$name"
  expect U1 0 "$name"
  says U1 "$NOTE $HEAD40"
  says U1 '(missing: reader)'
  says U1 'run /pr-check on this branch'
  reviewed "$name" reader gpt-6.2-sol
  expect U2 0 "$name"
  ! grepq "$out" -F "$NOTE" || fail "U2 ($name): a recorded code review is called missing: $out"
  reviewed "$name" judge 'claude-opus-5-6[1m]'
  expect U3 0 "$name"
  ! grepq "$out" -F "$NOTE" || fail "U3 ($name): a finished /pr-check is called missing: $out"
  echo "ok: U1-U3 $name: an older record holds no merge, and a missing review is a note"

  rm -f "$work/$name/.git/cr-critic-scores.jsonl"
  expect U4 0 "$name"
  says U4 "$NOTE $HEAD40"
  git -C "$work/$name" config --local himmel.coderabbit false
  expect U5 0 "$name"
  git -C "$work/$name" config --local himmel.coderabbit true
  echo "ok: U4-U5 $name: a project without any record merges, armed for CodeRabbit or not"

  printf '{"kind":"finding","head":"%s","finding_id":"f-1","model":"%s","severity":"imp","verdict":"open"}\n' "$HEAD40" "$([ "$name" = claude-only ] && echo claude || echo codex)" > "$work/$name/.git/cr-critic-scores.jsonl"
  expect U6 2 "$name"
  says U6 'has open finding(s)'
  echo "ok: U6 $name: an open finding still holds"
done

older codex-station
reviewed codex-station reader claude-sonnet-5-6
reviewed codex-station judge claude-opus-5-6
mkdir -p "$work/codex-station-home/.himmel"
printf '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1"}}\n' > "$work/codex-station-home/.himmel/config.json"
export HIMMEL_POLICY_FOLLOWS_HOME=1
expect U7 2 codex-station
says U7 'CR_REQUIRE_CROSS_MODEL'
older codex-station
reviewed codex-station reader some-unknown-model
reviewed codex-station judge claude-opus-5-6
expect U7 2 codex-station
says U7 'a model that is not Claude'
older codex-station
expect U7 2 codex-station
says U7 '(missing: reader and judge)'
says U7 'CR_MERGE_GATE_OK=1'
rm -f "$work/codex-station/.git/cr-critic-scores.jsonl"
git -C "$work/codex-station" config --local himmel.coderabbit false
expect U7 2 codex-station
says U7 '(missing: reader and judge)'
rm -f "$work/codex-station-home/.himmel/config.json"
expect U7 0 codex-station
unset HIMMEL_POLICY_FOLLOWS_HOME
echo "ok: U7 a user who asks for a model that is not Claude still gets one"

printf '{"panel":[{"slug":"codex","mode":"hard"}]}\n' > "$work/codex-station/scripts/cr/critics.local.json"
expect U8 2 codex-station
says U8 '(missing: reader and judge)'
git -C "$work/codex-station" config --local himmel.coderabbit true
reviewed codex-station reader claude-sonnet-5-6
reviewed codex-station judge claude-opus-5-6
expect U8 2 codex-station
says U8 'a reading by codex, which your own reviewer list requires'
older codex-station
reviewed codex-station reader gpt-6.2-sol
reviewed codex-station judge claude-opus-5-6
expect U8 0 codex-station
rm -f "$work/codex-station/scripts/cr/critics.local.json"
mkdir -p "$work/codex-station/scripts/handover/chief-kit"
expect U8 2 codex-station
says U8 'codex (hard) is not-yet-run'
rmdir "$work/codex-station/scripts/handover/chief-kit"
echo "ok: U8 a reviewer that the user requires, and the rule of himmel itself, stay as they are"
choose() { git -C "$work/$1" config --local himmel.codeReview "$2"; }
name=codex-station
older "$name"
choose "$name" off
expect W1 0 "$name"
! grepq "$out" -F "$NOTE" || fail "W1 ($name): a note although the review is switched off: $out"
choose "$name" gpt-6.2-sol
expect W1 0 "$name"
says W1 "$NOTE $HEAD40"
choose "$name" cross-family-only
expect W2 2 "$name"
says W2 'cross-family code review'
says W2 'nobody has read it'
says W2 'code-review.sh next'
says W2 'git config --local himmel.codeReview cross-family'
reviewed "$name" reader gpt-6.2-sol
expect W3 2 "$name"
says W3 'does not say which models wrote and read it'
older "$name"
reviewed "$name" reader claude-sonnet-5-6 claude-opus-5-6
expect W4 2 "$name"
says W4 'same family as the writer'
reviewed "$name" reader gpt-6.2-sol claude-opus-5-6
expect W5 0 "$name"
choose "$name" 'two words'
expect W6 2 "$name"
says W6 'himmel.codeReview is neither'
git -C "$work/$name" config --local --unset himmel.codeReview
expect W7 0 "$name"
echo "ok: W1-W7 $name: cross-family-only holds until another family has read the commit, every other value only notes"
choose claude-only cross-family-only
cp "$overlay" "$work/overlay-kept.json"
printf '{"review":"no_code_review"}\n' > "$overlay"
older claude-only
expect W8 2 claude-only
says W8 'nobody has read it'
mkdir -p "$work/claude-only-home/.himmel"
printf '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1"}}\n' > "$work/claude-only-home/.himmel/config.json"
export HIMMEL_POLICY_FOLLOWS_HOME=1
expect W8 2 claude-only
says W8 'nobody has read it'
unset HIMMEL_POLICY_FOLLOWS_HOME
rm "$work/claude-only-home/.himmel/config.json"
reviewed claude-only reader gpt-6.2-sol claude-opus-5-6
expect W8 0 claude-only
cp "$work/overlay-kept.json" "$overlay"
git -C "$work/claude-only" config --local --unset himmel.codeReview
echo "ok: W8 cross-family-only also holds where the reviewer list asks for no review"
mv "$work/codex-station/scripts/handover/code-review.sh" "$work/code-review.kept"
choose codex-station cross-family-only
older codex-station
expect W9 2 codex-station
says W9 'nobody has read it'
git -C "$work/codex-station" config --local --unset himmel.codeReview
expect W9 0 codex-station
says W9 "$NOTE $HEAD40"
mv "$work/code-review.kept" "$work/codex-station/scripts/handover/code-review.sh"
echo "ok: W9 a project without the program gets the note, and still holds where the user asked for another family only"

printf 'not a record\n' > "$work/codex-station/.git/cr-critic-scores.jsonl"
expect U9 2 codex-station
says U9 'cannot be read'
echo "ok: U9 a damaged record still holds an armed project"

mkdir -p "$work/owned/scripts/cr"
printf '{"panel":[{"slug":"coderabbit","mode":"hard"}]}\n' > "$work/owned/scripts/cr/critics.local.json"
adopt_project owned "$hermetic_path" || fail "N2: adopting with an existing overlay failed"
[ "$(cat "$work/owned/scripts/cr/critics.local.json")" = '{"panel":[{"slug":"coderabbit","mode":"hard"}]}' ] \
  || fail "N2: the adopter's own overlay was replaced"
echo "ok: N2 an adopter-owned overlay is kept"

cp "$overlay" "$work/overlay-before.json"
HOME="$work/claude-only-home" PATH="$hermetic_path" bash "$adopt" --profile core --scope project --target "$work/claude-only" >/dev/null || fail "N3: re-adopt failed"
cmp -s "$overlay" "$work/overlay-before.json" || fail "N3: re-adopt changed the seeded overlay"
echo "ok: N3 re-adopting leaves the seeded overlay as it was"

later() { HOME="$work/$1-home" PATH="$work/codex-bin:$hermetic_path" bash "$adopt" --profile core --scope project --target "$work/$1" 2>&1; }
adopt_project later-codex "$hermetic_path" || fail "L1: adopting without codex failed"
chmod 600 "$work/later-codex/scripts/cr/critics.local.json"
out=$(later later-codex) || fail "L1: the install with codex failed: $out"
grepq "$out" 'codex is here now' || fail "L1: the install does not say that codex reviews again"
rc=0; out=$(gate_run later-codex "$claude_ok" 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grepq "$out" -F 'codex hard review-note' && grepq "$out" -F 'no finished /pr-check'; } || fail "L1: a project that got codex later gets a note without a review (rc=$rc): $out"
rc=0; out=$(gate_run later-codex "$codex_ok" 2>&1) || rc=$?
[ "$rc" -eq 0 ] || fail "L1: a project that got codex later is held after a codex pass (rc=$rc): $out"
[ -n "$(find "$work/later-codex/scripts/cr/critics.local.json" -perm 600)" ] || fail "L1: a private reviewer list became readable for others"
cp "$work/later-codex/scripts/cr/critics.local.json" "$work/relaxed.json"
out=$(later later-codex) || fail "L1: the third install failed: $out"
cmp -s "$work/later-codex/scripts/cr/critics.local.json" "$work/relaxed.json" || fail "L1: a third install changed the reviewer list again"
echo "ok: L1 a project that gets codex later asks for the codex review after the next install"

cp -R "$work/later-codex" "$work/later-clone" || fail "L3: fixture"
git -C "$work/later-codex" status >/dev/null 2>&1 || fail "L3: fixture"
out=$(HOME="$work/later-codex-home" PATH="$hermetic_path" bash "$adopt" --profile core --scope project --target "$work/later-codex" 2>&1) || fail "L3: the install after codex left failed: $out"
grepq "$out" 'no codex CLI found any more' || fail "L3: the install does not say that Claude reviews alone again: $out"
rc=0; out=$(gate_run later-codex "$claude_ok" 2>&1) || rc=$?
[ "$rc" -eq 0 ] || fail "L3: a project that lost codex is held after the Claude review (rc=$rc): $out"
out=$(HOME="$work/later-codex-home" PATH="$hermetic_path" bash "$adopt" --profile core --scope project --target "$work/later-clone" 2>&1) || fail "L3: the install in a copy failed: $out"
grepq "$out" 'there is no codex CLI here' || fail "L3: the install in a copy does not name the list it kept: $out"
cmp -s "$work/later-clone/scripts/cr/critics.local.json" "$work/relaxed.json" || fail "L3: a list that another install wrote was replaced"
echo "ok: L3 a project that loses codex again reviews with Claude alone after the next install"

adopt_project later-changed "$hermetic_path" || fail "L2: adopting without codex failed"
changed="$work/later-changed/scripts/cr/critics.local.json"
jq '.panel[1].effort = "high"' "$changed" > "$work/changed.json" || fail "L2: fixture"
cp "$work/changed.json" "$changed" || fail "L2: fixture"
out=$(later later-changed) || fail "L2: the install with codex failed: $out"
cmp -s "$changed" "$work/changed.json" || fail "L2: a reviewer list that the user changed was replaced"
grepq "$out" 'kept scripts/cr/critics.local.json' || fail "L2: the install does not name the list it kept: $out"
jq 'del(._generated)' "$work/changed.json" > "$changed" || fail "L2: fixture"
cp "$changed" "$work/changed.json" || fail "L2: fixture"
out=$(later later-changed) || fail "L2: the second install with codex failed: $out"
cmp -s "$changed" "$work/changed.json" || fail "L2: a reviewer list without our note was replaced"
grepq "$out" 'kept scripts/cr/critics.local.json' || fail "L2: the install is silent about a changed list without our note: $out"
echo "ok: L2 a generated reviewer list that the user changed is kept, and the install says so"

old_list="$work/claude-only/scripts/cr/critics.json"
new_list="$work/claude-only/scripts/handover/critics.json"
printf '{"panel":[{"slug":"old-list","provider":"test","mode":"hard"}]}\n' > "$old_list"
cp "$old_list" "$work/old-list-before.json"
rm -f "$new_list"
HOME="$work/claude-only-home" PATH="$hermetic_path" bash "$adopt" --profile core --scope project --target "$work/claude-only" >/dev/null || fail "N5: the update over an old reviewer list failed"
cmp -s "$repo_root/scripts/handover/critics.json" "$new_list" || fail "N5: the update did not bring the reviewer list to its new place"
cmp -s "$old_list" "$work/old-list-before.json" || fail "N5: the update changed the old reviewer list"
named=$(unset CRITICS_JSON CRITICS_BASE_JSON CRITICS_LOCAL_JSON GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
  PATH="$saved_path" HOME="$work/claude-only-home" bash -c '. "$1/scripts/lib/critics-config.sh" && critics_config_resolve' _ "$work/claude-only" | jq -r .files.base)
[ -f "$named" ] && [ "$named" -ef "$new_list" ] || fail "N5: after the update the resolver names $named"
rc=0; out=$(gate_run claude-only "$claude_ok" 2>&1) || rc=$?
[ "$rc" -eq 0 ] || fail "N5: after the update a Claude-only adopter with a Claude review is held (rc=$rc): $out"
echo "ok: N5 an update over an old reviewer list uses the new one and leaves the old file alone"

mkdir -p "$work/owned-commit/scripts/cr" "$work/owned-commit-home"
echo '{"panel":[]}' > "$work/owned-commit/scripts/cr/critics.local.json"
adopt_committed() {
  local target="$work/$1" home="$work/$1-home"
  mkdir -p "$target" "$home"
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  HOME="$home" git -C "$target" init -q -b main || return 1
  HOME="$home" git -C "$target" config user.name fixture || return 1
  HOME="$home" git -C "$target" config user.email fixture@example.invalid || return 1
  HOME="$home" git -C "$target" commit -q --allow-empty -m 'chore: initial commit' || return 1
  HOME="$home" PATH="$hermetic_path" bash "$adopt" --profile core --scope project --target "$target" --commit-install >/dev/null
}
adopt_committed owned-commit || fail "N4: adopting with --commit-install failed"
committed=$(git -C "$work/owned-commit" show --name-only --format= HEAD)
grepq "$committed" '^scripts/lib/review-merge-gate.sh$' || fail "N4: the install was not committed"
grepq "$committed" 'critics.local.json' && fail "N4: the install commit swept in the adopter's own overlay"
echo "ok: N4 the install commit leaves an adopter-owned overlay alone"

adopt_committed seeded-commit || fail "C4: adopting with --commit-install failed"
committed=$(git -C "$work/seeded-commit" show --name-only --format= HEAD)
grepq "$committed" '^scripts/cr/critics.local.json$' \
  || fail "C4: the install commit left the seeded overlay out"
echo "ok: C4 the install commit carries the seeded overlay"
