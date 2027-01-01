#!/usr/bin/env bash
# Project adoption of the merge gate, its trust policy and provenance.
# --merge-gate-only omits hook execution; default also checks merge behavior.
set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
adopt="$repo_root/scripts/adopt.sh"
command -v jq >/dev/null 2>&1 || { echo 'FAIL: jq required' >&2; exit 1; }
fail() { echo "FAIL: $1" >&2; exit 1; }
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

work=$(mktemp -d "${TMPDIR:-/tmp}/himmel-adopt-merge.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT
export HIMMEL_PROVENANCE_DIR="$work/prov"
export CLAUDE_CONFIG_DIR="$work/claude-config"
export HIMMEL_POLICY_FOLLOWS_HOME=1
saved_path="$PATH"
mkdir -p "$work/bin" || exit 1
cat > "$work/bin/claude" <<STUB || exit 1
#!/usr/bin/env bash
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
if [ "\$1" = "plugin" ] && [ "\$2" = "list" ]; then
  jq -r '.enabledPlugins | keys[]' "$repo_root/docs/setup/settings-template.json"
fi
exit 0
STUB
chmod +x "$work/bin/claude" || exit 1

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
export PATH="$work/bin:$qmd_free_path"

test_adopt_merge_gate() (
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_PREFIX
  local target="$work/merge-gate-project" home="$work/merge-gate-home" settings hook_cmd f rc out trust
  trust="$target/scripts/ci/ci-trust-paths.txt"
  mkdir -p "$target/.claude" "$home" "$work/merge-gate-bin"
  printf '{"permissions":{"allow":["Read"]},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo adopter-hook","timeout":17}]}]}}\n' \
    > "$target/.claude/settings.json"
  settings="$target/.claude/settings.json"
  chmod 600 "$settings"
  printf 'outside\n' > "$work/merge-gate-outside"
  ln -s "$work/merge-gate-outside" "$settings.mergegate.tmp" || fail "fixture: no link at the old temp name"
  HOME="$home" bash "$adopt" --profile core --scope project --target "$target" >/dev/null || exit 1
  [ "$(stat -c %a "$settings" 2>/dev/null || stat -f %Lp "$settings")" = 600 ] || fail "the merge-gate write changed the settings file mode"
  [ "$(cat "$work/merge-gate-outside")" = outside ] && [ ! -L "$settings" ] || fail "the merge-gate write followed a link at its old temp name"
  rm -f "$settings.mergegate.tmp"
  for f in scripts/hooks/block-unresolved-cr-merge.sh \
      scripts/lib/review-merge-gate.sh scripts/lib/ci-green-gate.sh scripts/lib/go-gate.sh \
      scripts/lib/coderabbit-signal.sh scripts/lib/coderabbit-body-findings.sh \
      scripts/lib/coderabbit-available.sh scripts/lib/review-ledger-evidence.sh \
      scripts/lib/nwo.sh scripts/lib/critics-config.sh scripts/lib/resolve-node.sh \
      scripts/lib/timeout-bin.sh scripts/lib/handover-path.sh scripts/lib/load-dotenv.sh \
      scripts/lib/user-slug.sh scripts/lib/forge.sh scripts/lib/forge-github.sh \
      scripts/lib/forge-bitbucket.sh scripts/lib/forge-localgit.sh scripts/lib/forge-none.sh \
      scripts/lib/coderabbit-trigger-ledger.sh scripts/lib/project-mode.sh scripts/handover/critics.json \
      scripts/cr/ledger-amend-auth.js scripts/lib/station-id.cjs scripts/lib/model-family.cjs; do
    [ -f "$target/$f" ] || fail "core/project did not copy $f"
    cmp -s "$repo_root/$f" "$target/$f" || fail "adopted trust dependency differs: $f"
  done
  [ -s "$trust" ] || fail "a fresh adopter has no trust list"
  settings="$target/.claude/settings.json"
  hook_cmd=$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[] | select(.command | contains("block-unresolved-cr-merge.sh")) | .command] | if length == 1 then .[0] else empty end' "$settings")
  [ -n "$hook_cmd" ] || fail "core/project must wire exactly one Bash merge gate"
  jq -e '.permissions.allow == ["Read"] and any(.hooks.PreToolUse[].hooks[]; .command == "echo adopter-hook" and .timeout == 17)' "$settings" >/dev/null \
    || fail "merge gate wiring changed adopter settings"
  cp "$settings" "$work/merge-gate-before.json"
  HOME="$home" bash "$adopt" --profile core --scope project --target "$target" >/dev/null || exit 1
  cmp -s "$settings" "$work/merge-gate-before.json" || fail "merge gate wiring not idempotent"
  [ -s "$trust" ] || fail "a fresh adopter has no trust list"
  for f in scripts/hooks/block-unresolved-cr-merge.sh scripts/lib/review-merge-gate.sh \
      scripts/lib/go-gate.sh scripts/lib/ci-green-gate.sh scripts/lib/critics-config.sh \
      scripts/lib/user-slug.sh scripts/lib/resolve-node.sh .claude/settings.json; do
    grep -Eq -f "$trust" <<< "$f" || fail "seeded trust list does not cover $f"
  done
  HOME="$home" git -C "$target" init -q -b main || exit 1
  [ -d "$target/.git" ] || fail "inherited Git variables redirected fixture init outside the target"
  HOME="$home" git -C "$target" config user.name fixture || exit 1
  HOME="$home" git -C "$target" config user.email fixture@example.invalid || exit 1
  HOME="$home" git -C "$target" config --local himmel.coderabbit true || exit 1
  HOME="$home" git -C "$target" remote add origin https://github.com/adopter/project.git || exit 1
  HOME="$home" git -C "$target" add scripts/ci/ci-trust-paths.txt || exit 1
  HOME="$home" git -C "$target" -c commit.gpgsign=false commit -q -m 'chore: install merge trust policy' || exit 1
  printf '%s\n' \
    '{"kind":"avail","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","model":"codex","status":"ok"}' \
    '{"kind":"avail","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","model":"claude","status":"ok"}' \
    > "$target/.git/cr-critic-scores.jsonl"
  cat > "$work/merge-gate-bin/gh" <<'STUB' || exit 1
#!/usr/bin/env bash
case "$1 $2" in
  'pr view') printf '%s\n' '{"number":42,"headRefName":"feature/adopter","headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","url":"https://github.com/adopter/project/pull/42"}' ;;
  'repo view')
    case "$*" in
      *defaultBranchRef*) echo main ;;
      *'json url'*) echo https://github.com/adopter/project ;;
      *) echo adopter/project ;;
    esac ;;
  'api graphql')
    case "$*" in
      *reviewThreads*)
        jq -n --argjson resolved "$(cat .git/fixture-resolved)" '{data:{repository:{pullRequest:{reviewThreads:{pageInfo:{hasNextPage:false},nodes:[{isResolved:$resolved,path:"README.md",line:1,comments:{nodes:[{author:{login:"coderabbitai"}}]}}]}}}}}' ;;
      *reviews*) echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":0,"nodes":[]}}}}}' ;;
      *) exit 1 ;;
    esac ;;
  'api repos/adopter/project/contents/scripts/ci/ci-trust-paths.txt?ref=main')
    git show refs/heads/main:scripts/ci/ci-trust-paths.txt 2>/dev/null || { echo 'HTTP 404' >&2; exit 1; } ;;
  'api repos/adopter/project/pulls/42/reviews'*) echo '[]' ;;
  'api repos/adopter/project/pulls/42') echo 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa|1' ;;
  'api repos/adopter/project/pulls/42/files'*) printf 'README.md\t\n' ;;
  'api repos/adopter/project/commits/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/check-runs'*) echo '{"total_count":1,"check_runs":[{"name":"tests","status":"completed","conclusion":"success"}]}' ;;
  'api repos/adopter/project/commits/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/statuses'*) echo '[{"context":"ci","state":"success","creator":{"id":1}}]' ;;
  *) printf 'unexpected gh fixture request: %s\n' "$*" >&2; exit 1 ;;
esac
STUB
  chmod +x "$work/merge-gate-bin/gh" || exit 1
  for f in check-runs statuses; do
    rc=0; out=$("$work/merge-gate-bin/gh" api "repos/adopter/project/commits/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/$f" 2>&1) || rc=$?
    [ "$rc" -ne 0 ] || fail "wrong-SHA $f query received green fixture data: $out"
  done
  echo "ok: gh fixture refuses check-runs and statuses for the wrong head"
  if [ "${1:-}" != --merge-gate-only ]; then
    jq -n --arg cwd "$target" '{tool_name:"Bash",cwd:$cwd,tool_input:{command:"gh pr merge 42 --squash --match-head-commit aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}' > "$work/merge-gate-payload.json"
    merge_gate_run() (
      cd "$target" || exit 1
      unset GH GH_CMD CR_PROFILE CRITICS_JSON CRITICS_BASE_JSON CRITICS_LOCAL_JSON
      unset CR_MERGE_GATE_OK CI_MERGE_GATE_OK HIMMEL_CONSOLE_LEG HIMMELCTL_CACHE_DIR
      PATH="$work/merge-gate-bin:$saved_path" HOME="$home" CLAUDE_PROJECT_DIR="$target" \
        bash -c "$hook_cmd" < "$work/merge-gate-payload.json"
    )
    printf 'false\n' > "$target/.git/fixture-resolved"
    rc=0; out=$(merge_gate_run 2>&1) || rc=$?
    [ "$rc" -eq 2 ] || fail "unresolved finding must refuse (rc=$rc): $out"
    grepq "$out" 'unresolved CodeRabbit review thread' \
      || fail "merge refused for something other than the finding: $out"
    printf 'true\n' > "$target/.git/fixture-resolved"
    rc=0; out=$(merge_gate_run 2>&1) || rc=$?
    [ "$rc" -eq 0 ] || fail "resolved finding must allow a clean adopted merge (rc=$rc): $out"
    echo "ok: adopted hook refuses unresolved finding and allows resolved finding with green CI"
    mkdir -p "$home/.config/himmel" || fail "no fixture config folder"
    printf '%064d\n' 1 > "$home/.config/himmel/go-hmac.key" || fail "no fixture signing key"
    (cd "$target" && PATH="$saved_path" HOME="$home" CR_LEDGER="$target/.git/cr-critic-scores.jsonl" bash "$repo_root/scripts/cr/ledger-append.sh" lineage \
      --branch feature/other --kind-of model --family openai --model gpt-6.2-sol --source t3:fixture --actor launcher >/dev/null 2>&1) \
      || fail "the writer row of another branch did not append"
    rc=0; out=$(merge_gate_run 2>&1) || rc=$?
    [ "$rc" -eq 0 ] || fail "a writer row of another branch must not hold an adopted merge (rc=$rc): $out"
    echo "ok: a writer row of another branch leaves the adopted merge as it was"
  fi
  core_lines=$(grep -Ev '^(#|$)' "$repo_root/scripts/ci/ci-trust-paths-core.txt") || fail "no core trust list"
  while IFS= read -r f; do
    grep -qxF -e "$f" "$trust" || fail "the seeded trust list lacks the core line $f"
  done <<< "$core_lines"
  echo "ok: the seeded trust list holds every core line"
  local anchor="$work/core-anchor" sha
  mkdir -p "$anchor/scripts/ci"
  HOME="$home" git -C "$anchor" init -q || exit 1
  HOME="$home" git -C "$anchor" remote add origin https://github.com/yotamleo-org/Himmel.git || exit 1
  cp "$repo_root/scripts/ci/ci-trust-paths-core.txt" "$anchor/scripts/ci/" || exit 1
  HOME="$home" git -C "$anchor" add -A && HOME="$home" git -C "$anchor" -c user.name=fixture \
    -c user.email=fixture@example.invalid -c commit.gpgsign=false commit -q -m anchor || exit 1
  HOME="$home" git clone -q --bare "$anchor" "$work/core-anchor-origin.git" || exit 1
  HOME="$home" git -C "$anchor" config "url.$work/core-anchor-origin.git.insteadOf" https://github.com/yotamleo-org/Himmel.git || exit 1
  cat > "$work/core-gh" <<STUB || exit 1
#!/usr/bin/env bash
g() { git -C "$target" "\$@"; }
case "\$2" in
  repos/adopter/project/contents/*\?ref=main)
    f=\${2#repos/adopter/project/contents/}; f=\${f%%\?ref=main}
    g show "main:\$f" 2>/dev/null || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; } ;;
  repos/adopter/project/pulls/7) printf '%s|%s\n' "\$(g rev-parse pr)" "\$(g diff --name-only main...pr | wc -l | tr -d ' ')" ;;
  repos/adopter/project/pulls/7/files) g diff --name-only main...pr | sed 's/\$/\t/' ;;
  *) printf 'unexpected gh fixture request: %s\n' "\$*" >&2; exit 1 ;;
esac
STUB
  chmod +x "$work/core-gh" || exit 1
  core_pr() {
    HOME="$home" git -C "$target" checkout -q -B pr main && printf 'pr\n' >> "$target/$1" \
      && HOME="$home" git -C "$target" add "$1" && HOME="$home" git -C "$target" -c commit.gpgsign=false commit -q -m pr \
      && HOME="$home" git -C "$target" checkout -q main && git -C "$target" rev-parse pr
  }
  core_check() {
    GH="$work/core-gh" bash -c '. "$1"; shift; trust_path_check "$@"' _ "$repo_root/scripts/lib/go-gate.sh" adopter/project 7 "$1" main "$anchor" 2>&1
  }
  jq -e '(.env.HIMMEL_REPO // null) == null' "$settings" >/dev/null \
    || fail "core/project wrote env.HIMMEL_REPO, an absolute clone path, into the shared file"
  HOME="$home" git -C "$target" add .claude/settings.json || exit 1
  printf '^deploy/\n' >> "$trust" && mkdir -p "$target/deploy" "$target/src" \
    && printf 'deploy\n' > "$target/deploy/prod.sh" && printf 'app\n' > "$target/src/app.sh" \
    && HOME="$home" git -C "$target" add scripts/ci/ci-trust-paths.txt deploy src \
    && HOME="$home" git -C "$target" -c commit.gpgsign=false commit -q -m 'chore: declare deploy/ a trust path' || exit 1
  sha=$(core_pr deploy/prod.sh) || exit 1
  rc=0; out=$(core_check "$sha") || rc=$?
  [ "$rc:$out" = '0:hit deploy/prod.sh' ] \
    || fail "R6: an adopter-declared path is not a trust-path hit (rc=$rc): $out"
  sha=$(core_pr src/app.sh) || exit 1
  rc=0; out=$(core_check "$sha") || rc=$?
  [ "$rc:$out" = '0:none' ] || fail "R7: an undeclared src/app.sh is not none (rc=$rc): $out"
  sha=$(core_pr .claude/settings.json) || exit 1
  rc=0; out=$(core_check "$sha") || rc=$?
  [ "$rc:$out" = '0:hit .claude/settings.json' ] \
    || fail "R8: a core path is not a hit beside an adopter line (rc=$rc): $out"
  echo "ok: an adopter-declared path is a trust-path hit; an undeclared path stays none; core paths still hit"
  local critics_row='^scripts/handover/critics[.]json$'
  mkdir -p "$target/scripts/handover" || exit 1
  sha=$(core_pr scripts/handover/critics.json) || exit 1
  rc=0; out=$(core_check "$sha") || rc=$?
  [ "$rc:$out" = '0:hit scripts/handover/critics.json' ] \
    || fail "a fresh project does not hit the reviewer list at its new place (rc=$rc): $out"
  cp "$trust" "$work/core-full" && grep -vxF "$critics_row" "$work/core-full" > "$trust" || exit 1
  HOME="$home" git -C "$target" add scripts/ci/ci-trust-paths.txt || exit 1
  HOME="$home" git -C "$target" -c commit.gpgsign=false commit -q -m 'chore: an older trust list' || exit 1
  sha=$(core_pr scripts/handover/critics.json) || exit 1
  rc=0; out=$(core_check "$sha") || rc=$?
  [ "$rc:$out" = "2:list core-missing $critics_row" ] \
    || fail "an older project let the reviewer list at its new place through (rc=$rc): $out"
  cp "$work/core-full" "$trust" && HOME="$home" git -C "$target" add scripts/ci/ci-trust-paths.txt || exit 1
  HOME="$home" git -C "$target" -c commit.gpgsign=false commit -q -m 'chore: add the named row' || exit 1
  sha=$(core_pr scripts/handover/critics.json) || exit 1
  rc=0; out=$(core_check "$sha") || rc=$?
  [ "$rc:$out" = '0:hit scripts/handover/critics.json' ] \
    || fail "the added row does not make the new place a hit (rc=$rc): $out"
  echo "ok: the reviewer list at its new place hits; an older list refuses with the row to add"
  grep -vxF '^[.]claude/settings[.]json$' "$trust" > "$work/core-trimmed" && cp "$work/core-trimmed" "$trust" || exit 1
  HOME="$home" git -C "$target" add scripts/ci/ci-trust-paths.txt || exit 1
  HOME="$home" git -C "$target" -c commit.gpgsign=false commit -q -m 'chore: trim the trust list' || exit 1
  sha=$(core_pr .claude/settings.json) || exit 1
  rc=0; out=$(core_check "$sha") || rc=$?
  [ "$rc:$out" = '2:list core-missing ^[.]claude/settings[.]json$' ] \
    || fail "R2: a trimmed adopter list let .claude/settings.json through (rc=$rc): $out"
  printf 'readme\n' > "$target/README.md" && HOME="$home" git -C "$target" add README.md \
    && HOME="$home" git -C "$target" -c commit.gpgsign=false commit -q -m readme || exit 1
  sha=$(core_pr README.md) || exit 1
  rc=0; out=$(core_check "$sha") || rc=$?
  [ "$rc:$out" = '0:none' ] || fail "R5: an undeclared README.md is not none (rc=$rc): $out"
  HOME="$home" git -C "$target" rm -q scripts/ci/ci-trust-paths.txt \
    && HOME="$home" git -C "$target" -c commit.gpgsign=false commit -q -m 'chore: drop the trust list' || exit 1
  sha=$(core_pr .claude/settings.json) || exit 1
  rc=0; out=$(core_check "$sha") || rc=$?
  case "$rc:$out" in
    '2:list scripts/ci/ci-trust-paths.txt is missing on adopter/project@main'*adopted*) ;;
    *) fail "R1: an adopted repo with its list deleted was not refused (rc=$rc): $out" ;;
  esac
  echo "ok: an adopted repo's deleted or trimmed list refuses; an undeclared path stays none"
  local old_list="$target/scripts/cr/critics.json" new_list="$target/scripts/handover/critics.json"
  named_list() (
    unset CRITICS_JSON CRITICS_BASE_JSON CRITICS_LOCAL_JSON
    PATH="$saved_path" HOME="$home" bash -c '. "$1/scripts/lib/critics-config.sh" && critics_config_resolve' _ "$1" | jq -r .files.base
  )
  printf '{"panel":[{"slug":"old-list","provider":"test","mode":"hard"}]}\n' > "$old_list" && cp "$old_list" "$work/old-list-before" || exit 1
  rm -f "$new_list"
  HOME="$home" git -C "$target" rm -q --cached --ignore-unmatch scripts/handover/critics.json || exit 1
  HOME="$home" git -C "$target" add scripts/cr/critics.json || exit 1
  HOME="$home" git -C "$target" -c commit.gpgsign=false commit -q -m 'chore: an older reviewer list' || exit 1
  case "$(named_list "$target")" in */scripts/cr/critics.json@main) ;; *) fail "an older project does not read its committed reviewer list: $(named_list "$target")" ;; esac
  printf '# adopter-owned list\n^private-policy/\n' > "$trust"
  HOME="$home" bash "$adopt" --profile core --scope project --target "$target" >/dev/null || exit 1
  [ "$(cat "$trust")" = $'# adopter-owned list\n^private-policy/' ] \
    || fail "re-adopt overwrote the adopter trust list"
  cmp -s "$repo_root/scripts/handover/critics.json" "$new_list" || fail "the update did not bring the reviewer list to its new place"
  cmp -s "$old_list" "$work/old-list-before" || fail "the update changed the old reviewer list"
  local updated="$work/merge-gate-updated"
  HOME="$home" git clone -q "$target" "$updated" && mkdir -p "$updated/scripts/lib" "$updated/scripts/handover" \
    && cp "$target/scripts/lib/critics-config.sh" "$target/scripts/lib/resolve-node.sh" "$updated/scripts/lib/" \
    && cp "$new_list" "$updated/scripts/handover/" && HOME="$home" git -C "$updated" add scripts/handover/critics.json \
    && HOME="$home" git -C "$updated" -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false commit -q -m 'chore: commit the update' || exit 1
  case "$(named_list "$updated")" in */scripts/handover/critics.json@main) ;; *) fail "the committed update does not decide the reviewer list: $(named_list "$updated")" ;; esac
  echo "ok: an update over an old reviewer list brings the new one, which decides once committed; the old file is left alone"
  echo "ok: adopted merge gate and transitive helpers are byte-identical; wiring preserves settings and is idempotent; trust list is seeded but never overwritten"
  local fresh="$work/merge-gate-fresh-project" ledger="$work/merge-gate-fresh-ledger"
  mkdir -p "$fresh"
  HOME="$home" HIMMEL_PROVENANCE_DIR="$ledger" bash "$adopt" --profile core --scope project --target "$fresh" >/dev/null || exit 1
  jq -se '[.[] | select(.kind == "json-elem" and .unit == "/hooks/PreToolUse" and .op == "insert")] | length == 4 and all(.[]; .container_created == true)' "$ledger/provenance.jsonl" >/dev/null \
    || fail "every inserted hook must record ownership of the newly created PreToolUse container"
  local rows
  rows=$(awk '/^PORTABLE_FILES=\(/ { f = 1; next } f && /^\)/ { exit } f { n++ } END { print n + 2 }' "$adopt")
  local skills=("$repo_root"/templates/project-skills/*/SKILL.md)
  rows=$((rows + 2 * ${#skills[@]}))
  jq -se --argjson rows "$rows" '[.[] | select(.kind == "file" and .manifest_row == "adopter-scripts")] | length == $rows' "$ledger/provenance.jsonl" >/dev/null \
    || fail "expected $rows file rows: the list in adopt.sh and each skill in two places, plus the trust policy and Claude-only overlay seeds"
  echo "ok: all four hooks record fresh-container ownership for uninstall; all $rows file rows recorded"
)

mkdir -p "$work/merge-gate-foreign-worktree"
GIT_DIR="$work/merge-gate-foreign.git" GIT_WORK_TREE="$work/merge-gate-foreign-worktree" test_adopt_merge_gate "${1:-}" || exit 1
[ ! -e "$work/merge-gate-foreign.git" ] || fail "fixture setup wrote the inherited Git directory"
