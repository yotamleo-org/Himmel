#!/usr/bin/env bash
set -uo pipefail

repo_root=$(git rev-parse --show-toplevel) || exit 1
. "$repo_root/scripts/lib/canon-path.sh"

fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok: $1"; }

SCOPE=(scripts marketplace .claude)
NOT_TESTS=(':!**/test/**' ':!**/test-*' ':!**/*.test.*' ':!**/*.md')
STATE_WRITER=scripts/himmelctl/lib/state.js

STATE_ALLOW='scripts/himmelctl/lib/state.js
scripts/himmelctl/bin.js
scripts/himmelctl/lib/status-report.js
scripts/himmelctl/lib/install-engine.js
scripts/himmelctl/lib/migrate-scopes.js'

REGISTRY_TRANSITIONAL='scripts/lib/launch-guard-check.sh
scripts/handover/chief-kit/adopted-primary.sh
scripts/handover/chief-kit/headed-arm-worker.sh
scripts/config-ui/projects.ts'

OTHER_STATE_JSON='scripts/t3/pr-transition-poll.mjs
scripts/codex/companion-liveness.sh
scripts/config-ui/shift.ts
scripts/handover/chief-kit/focus-refresh.sh
scripts/handover/chief-kit/tick.sh
scripts/himmel-doctor.sh
scripts/vm/lib/seed-provenance.sh'

REGISTRY_OTHER_FACT='marketplace/plugins/handover/.claude-plugin/plugin.json
marketplace/plugins/himmel-pa/src/paths.mjs
scripts/eval/judge-accuracy/judge_accuracy.py
scripts/eval/prose-ablation/marks/P2-handover-plugin.tsv
scripts/evidence/drivers/himmel/12553.sh
scripts/handover/arm-resume.sh
scripts/handover/artifact-sync.sh
scripts/handover/auto-commit.sh
scripts/handover/chief-kit/close-facts.sh
scripts/handover/chief-kit/fleet-manifest.sh
scripts/handover/chief/chief.sh
scripts/handover/queue-lock.sh
scripts/handover/register-state.sh
scripts/handover/resolve-active-item.sh
scripts/handover/resume.sh
scripts/himmel-doctor.sh
scripts/himmelctl/bin.js
scripts/himmelctl/lib/adopter-profile.js
scripts/himmelctl/lib/candidates.js
scripts/himmelctl/tbd-delta.json
scripts/install/capture-operator-profile.mjs
scripts/install/uninstall-manifest.tsv
scripts/lib/user-slug.sh
scripts/setup.sh
scripts/setup/check-user-slug.sh
scripts/upstreams/upstream-watch.sh'

is_test_file() {
  case "$1" in
    */test/*|*/tests/*|*/fixtures/*|*/test-*|test-*|*.test.*) return 0 ;;
  esac
  return 1
}
in_list() { grep -qxF -- "$1" <<< "$2"; }

registry_classes_of() {
  local f="$1" n=0
  if is_test_file "$f"; then n=$((n + 1)); fi
  if in_list "$f" "$REGISTRY_TRANSITIONAL"; then n=$((n + 1)); fi
  if in_list "$f" "$REGISTRY_OTHER_FACT"; then n=$((n + 1)); fi
  echo "$n"
}

check_tree() {
  local dir="$1" bad=0 f hits
  g() { git -C "$dir" grep "$@"; }

  hits=$(g -lE 'state\.(targets|given)\[[^]]*\] *=|state\.(targets|given) *=|delete +state\.(targets|given)|Object\.assign\(state\.(targets|given)' -- "${SCOPE[@]}" "${NOT_TESTS[@]}")
  grep -qxF "$STATE_WRITER" <<< "$hits" || { echo "the writer grep did not find $STATE_WRITER; the scan cannot be trusted"; bad=1; }
  for f in $hits; do
    [ "$f" = "$STATE_WRITER" ] || { echo "writer outside $STATE_WRITER: $f"; bad=1; }
  done

  hits=$(g -lE 'state\.json"? *> |> *"?[^ ]*state\.json|-i[^ ]* .*state\.json' -- "${SCOPE[@]}" "${NOT_TESTS[@]}")
  for f in $hits; do
    in_list "$f" "$OTHER_STATE_JSON" || in_list "$f" "$STATE_ALLOW" || { echo "a jq or sed write naming state.json: $f"; bad=1; }
  done

  local readers given
  readers=$(g -lE 'state\.json|lib/state(\.js)?|\./state(\.js)?.\)' -- "${SCOPE[@]}" | while read -r f; do
    grep -qE '\.(targets|given)\b|(targets|given)\[' "$dir/$f" 2>/dev/null && echo "$f"
  done)
  for f in $readers; do
    is_test_file "$f" && continue
    in_list "$f" "$STATE_ALLOW" || in_list "$f" "$OTHER_STATE_JSON" || { echo "an unclassed state reader: $f"; bad=1; }
  done
  given=$(for f in $readers; do grep -lE '\.given\b|given\[' "$dir/$f" 2>/dev/null; done | sed "s|^$dir/||")
  for f in $given; do
    is_test_file "$f" && continue
    [ "$f" = "$STATE_WRITER" ] || { echo "a given reader outside $STATE_WRITER: $f"; bad=1; }
  done

  hits=$(g -lE 'register-state\.sh"? --check|handover/registry\.json|[^-]registry\.json' -- "${SCOPE[@]}" ':!**/*.md')
  for f in $hits; do
    [ "$(registry_classes_of "$f")" = 1 ] || { echo "a registry reader in $(registry_classes_of "$f") classes, want exactly one: $f"; bad=1; }
  done
  return $bad
}

out=$(check_tree "$repo_root") || fail "the tree breaks the single-reader rule: $out"
ok "state.js alone writes targets and given; every state and registry reader is classed"

for f in $(printf '%s\n%s\n%s\n' "$REGISTRY_TRANSITIONAL" "$REGISTRY_OTHER_FACT" "$OTHER_STATE_JSON"); do
  [ -e "$repo_root/$f" ] || fail "the class list names $f, which does not exist"
done
ok "every named file in the class lists exists"

work_raw=$(mktemp -d -t single-reader.XXXXXX) || fail "mktemp failed"
trap 'rm -rf "$work_raw"' EXIT
work=$(canon_path_native "$work_raw") || fail "cannot canonicalise $work_raw"

fixture_tree() {
  local d="$work/$1"
  mkdir -p "$d/scripts/himmelctl/lib" || fail "cannot create $d"
  cp "$repo_root/$STATE_WRITER" "$d/$STATE_WRITER" || fail "cannot copy state.js"
  git -C "$d" init -q || fail "git init failed"
  echo "$d"
}

clean=$(fixture_tree clean) || fail "cannot build the clean fixture tree"
git -C "$clean" add -A || fail "git add failed"
out=$(check_tree "$clean") || fail "control: the clean fixture tree fails: $out"
ok "control: a tree with only state.js passes"

reader=$(fixture_tree reader) || fail "cannot build the reader fixture tree"
mkdir -p "$reader/scripts" || fail "mkdir failed"
cat > "$reader/scripts/x.sh" <<'PLANT'
#!/usr/bin/env bash
jq ".targets" "$HOME/.claude/himmel/state.json"
PLANT
git -C "$reader" add -A || fail "git add failed"
out=$(check_tree "$reader") && fail "RED: a planted scripts/x.sh reading state.json .targets passes"
grep -q 'scripts/x.sh' <<< "$out" || fail "RED: the planted reader is not named: $out"
ok "RED: a planted shell reader of state.json .targets fails"

sibling=$(fixture_tree sibling) || fail "cannot build the sibling fixture tree"
printf "const state = require('./state.js').load();\nconsole.log(state.given);\n" > "$sibling/scripts/himmelctl/lib/new-reader.js"
git -C "$sibling" add -A || fail "git add failed"
out=$(check_tree "$sibling") && fail "RED: a sibling import reading .given passes"
grep -q 'new-reader.js' <<< "$out" || fail "RED: the sibling reader is not named: $out"
ok "RED: a sibling import of state.js reading .given fails"

writer=$(fixture_tree writer) || fail "cannot build the writer fixture tree"
mkdir -p "$writer/scripts/other" || fail "mkdir failed"
printf 'const state = require("./state");\nObject.assign(state.given, { "/x": {} });\n' > "$writer/scripts/other/w.js"
git -C "$writer" add -A || fail "git add failed"
out=$(check_tree "$writer") && fail "RED: a planted Object.assign(state.given, ...) passes"
grep -q 'scripts/other/w.js' <<< "$out" || fail "RED: the planted writer is not named: $out"
ok "RED: a planted Object.assign(state.given, ...) in a .js fails"

sedw=$(fixture_tree sedw) || fail "cannot build the sedw fixture tree"
mkdir -p "$sedw/scripts" || fail "mkdir failed"
cat > "$sedw/scripts/z.sh" <<'PLANT'
#!/usr/bin/env bash
jq '.x = 1' /dev/null > "$HOME/.claude/himmel/state.json"
PLANT
git -C "$sedw" add -A || fail "git add failed"
out=$(check_tree "$sedw") && fail "RED: a planted jq write to state.json passes"
grep -q 'scripts/z.sh' <<< "$out" || fail "RED: the planted jq writer is not named: $out"
ok "RED: a planted jq write naming state.json fails"

echo "PASS: test-given-scopes-single-reader.sh"
