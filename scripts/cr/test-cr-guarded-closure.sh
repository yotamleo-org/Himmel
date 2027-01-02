#!/usr/bin/env bash
# selector: tree-scan
# Drift test for pr-check-context.sh's cr_guarded set.
# For pr-check-outside.sh the closure covers the one-argument classifier form only; its --pr form is
# pinned in NOT_RUN below (it runs only as the anchor's own copy).
#
# On a step-0 cr_diff_state=no verdict himmel_dir stays at the BRANCH, so
# every script a later /pr-check step runs through <himmel_dir> - and every
# file those scripts source or exec - runs the branch's bytes. "no" is only
# safe if all of those files lie inside cr_guarded (the paths the step-0 diff
# and byte manifest cover). This suite DERIVES that closure instead of
# trusting a hand-kept list:
#   seeds = every <himmel_dir>/scripts/... target named in the runbook twins
#           + every non-test script at the top of scripts/cr/;
#   edges = source/exec sites (`.`, source, bash, sh, node, bun, tsx, deno,
#           python, python3, exec) and direct script calls in command
#           position ("$DIR/x.sh" ...) and script paths stored in a variable
#           (X="$DIR/x.sh", ${X:-$DIR/x.sh}, an env prefix) on non-comment
#           lines, plus relative JS require/import, static or dynamic;
# and fails when a reached file exists outside cr_guarded. On a failure,
# widen cr_guarded (and cr_pathspecs, and the runbook precheck) or prove the
# site is not reached on the "no" path.
#
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"

fail=0
pass=0
check() { if [ "$1" = "$2" ]; then pass=$((pass + 1)); else echo "FAIL: $3 - got '$1' want '$2'"; fail=1; fi; }

normalize() {
  local IFS=/ seg out=()
  set -f
  # shellcheck disable=SC2086  # deliberate split on /
  set -- $1
  set +f
  for seg in "$@"; do
    case "$seg" in
      ''|.) ;;
      ..) [ "${#out[@]}" -gt 0 ] && unset 'out[${#out[@]}-1]' ;;
      *) out+=("$seg") ;;
    esac
  done
  printf '%s\n' "${out[*]}"
}

PATH_RE='(\$\{?[A-Za-z_][A-Za-z0-9_]*\}?|[)}])?/?[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*\.(sh|js|mjs|cjs|ts|py)'
CMD_RE='(^|[;&|(]|\$\(|(then|do|else)[[:space:]])[[:space:]]*"?\$\{?[A-Za-z_][A-Za-z0-9_]*\}?/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*\.(sh|py|ts|mjs|cjs|js)'
ASSIGN_RE='[A-Za-z_][A-Za-z0-9_]*=|:-'
raw_edges() {
  local f="$1" dir raw tail target cand sibling
  dir="$(dirname "$f")"
  {
    grep -E '(^|[;&|({[:space:]])(\.|source|bash|sh|node|bun|tsx|deno|python|python3|exec)[[:space:]]' "$ROOT/$f" 2>/dev/null \
      | grep -vE '^[[:space:]]*#' | grep -oE "$PATH_RE"
    grep -vE '^[[:space:]]*#' "$ROOT/$f" 2>/dev/null | grep -oE "$CMD_RE" | grep -oE "$PATH_RE"
    grep -vE '^[[:space:]]*#' "$ROOT/$f" 2>/dev/null | grep -E "$ASSIGN_RE" | grep -oE "$PATH_RE"
    grep -oE "(require\\(|createRequire\\([^)]*\\)\\(|import\\([[:space:]]*|from[[:space:]]+|import[[:space:]]+)['\"]\\.{1,2}/[^'\"]+['\"]" "$ROOT/$f" 2>/dev/null \
      | grep -oE "\\.{1,2}/[^'\"]+"
  } | while IFS= read -r raw; do
    tail="$raw"
    case "$tail" in
      '$'*|')'*|'}'*)
        tail="${tail#*/}"
        for target in "$(normalize "$tail")" "$(normalize "$dir/$tail")"; do
          [ -f "$ROOT/$target" ] && printf '%s\n' "$target"
        done
        continue ;;
    esac
    case "$tail" in
      /scripts/*|scripts/*) target="$(normalize "${tail#/}")" ;;
      *) target="$(normalize "$dir/${tail#/}")" ;;
    esac
    case "$target" in
      *.js) sibling="${target%.js}.ts" ;;
      *.mjs) sibling="${target%.mjs}.ts" ;;
      *) sibling="$target" ;;
    esac
    for cand in "$target" "$sibling" "$target.ts" "$target.js" "$target.mjs" "$target.cjs" "$target/index.js"; do
      [ -f "$ROOT/$cand" ] && { printf '%s\n' "$cand"; break; }
    done
  done
}

edges() {
  local f="$1" target
  raw_edges "$f" | sort -u | while IFS= read -r target; do
    case "$target" in
      scripts/jira/dist/*) [[ $'\n'"$DIST_PRIMARY" == *$'\n'"$f::"* ]] && continue ;;
    esac
    [[ $'\n'"$NOT_RUN"$'\n' =~ $'\n'"$f -> $target x"[0-9]+$'\n' ]] || printf '%s\n' "$target"
  done
}

pin_mismatch() {
  local parent="${1%% -> *}" target="${1#* -> }" want got
  want="${target##* x}"
  target="${target% x*}"
  got="$(raw_edges "$parent" | grep -cxF -- "$target")"
  [ "$got" = "$want" ] || printf '%s -> %s: %s extractor sites, pinned x%s\n' "$parent" "$target" "$got" "$want"
}

NOT_RUN="scripts/cr/pr-check-prepublish.sh -> scripts/guardrails/leak-classes.sh x1
scripts/cr/pr-check-prepublish.sh -> scripts/vm/boat/test-boat-run.sh x1
scripts/handover/install-cr-gate.sh -> scripts/hooks/check-cr-before-push.sh x2
scripts/cr/pr-check-outside.sh -> scripts/handover/chief-kit/ready-check.sh x2
scripts/lib/wire-statusline.sh -> marketplace/plugins/claude-hud/dist/index.js x1
scripts/lib/usage-preflight.sh -> scripts/lanes/codex-usage-probe.ts x2
scripts/lanes/bank-status-core.mjs -> scripts/lanes/codex-usage-probe.ts x1
scripts/cr/live-gate-e2e.sh -> scripts/handover/chief-kit/ready-check.sh x1
scripts/cr/outside-security-audit.sh -> scripts/handover/chief-kit/ready-check.sh x2
scripts/cr/dependabot-go.sh -> scripts/api-lane/judge-call.sh x2
scripts/cr/dependabot-go.sh -> scripts/lib/interaction-call.sh x2
scripts/hooks/block-fork-sync-pr.sh -> scripts/upstreams/resync-fork.sh x1
scripts/handover/merge-on-green.sh -> scripts/eval/bug-origin/bug-origin-report.py x1
scripts/handover/merge-on-green.sh -> scripts/eval/conflicts/conflicts.py x1
scripts/handover/merge-on-green.sh -> scripts/lib/interaction-call.sh x2
scripts/handover/merge-on-green.sh -> scripts/handover/chief-kit/station-sync.sh x1
scripts/handover/merge-on-green.sh -> scripts/handover/done-check.sh x1
scripts/handover/merge-on-green.sh -> scripts/state/merge-waits.mjs x1
scripts/handover/suite-coverage.sh -> scripts/ci/run-shell-tests.sh x1
scripts/cr/impacted-suites.sh -> scripts/ci/pr-plan.sh x3
scripts/cr/impacted-suites.sh -> scripts/ci/impacted-selection.sh x3
scripts/ci/run-shell-tests.sh -> scripts/handover/test-merge-on-green.sh x1
scripts/ci/run-shell-tests.sh -> scripts/handover/test-merge-on-green-b.sh x1
scripts/ci/run-shell-tests.sh -> scripts/handover/test-merge-on-green-c.sh x1
scripts/ci/run-shell-tests.sh -> scripts/handover/test-merge-on-green-d.sh x1
scripts/ci/run-shell-tests.sh -> scripts/himmelctl/test/test-standalone-bundle.sh x1
scripts/lanes/worker-pr-open.sh -> scripts/t3/ready-wake.sh x2
scripts/cr/pr-check-offbox.sh -> scripts/vm/boat/boat-pool.sh x3
scripts/cr/pr-check-offbox.sh -> scripts/vm/google/google-pool.sh x2
scripts/cr/shellcheck-away.sh -> scripts/vm/boat/boat-pool.sh x1
scripts/cr/pr-check-offbox-keeper.sh -> scripts/testing/test-documented-commands.sh x1
scripts/cr/pr-check-offbox.sh -> scripts/vm/boat/lib/boat-fence.sh x1
scripts/cr/pr-check-offbox.sh -> scripts/machine-setup/installer-pins.sh x1
scripts/cr/pr-check-offbox.sh -> scripts/station-ops/gcp-worker.sh x2
scripts/cr/pr-check-offbox.sh -> scripts/qa/qa-model-replay.mjs x2
scripts/cr/pr-check-offbox-keeper.sh -> scripts/qa/qa-model-replay.mjs x1
scripts/cr/pr-check-offbox-keeper.sh -> scripts/test-tarball-install-vm.sh x1
scripts/lib/tests-github.sh -> scripts/jira/live/jira-live.test.ts x3
scripts/cr/escape-classes.sh -> scripts/handover/escape-classes.sh x1
scripts/cr/advisory-rows.sh -> scripts/handover/advisory-rows.sh x1"

DIST_PRIMARY="scripts/lib/ticket-status.sh::dirname \"\\\$common\"\\)/scripts/jira/dist/index\\.js
scripts/lib/go-gate.sh::dirname \"\\\$common\"\\)/scripts/jira/dist/index\\.js
scripts/handover/chief-kit/cr-disposition.sh::dirname \"\\\$common\"\\)/scripts/jira/dist/index\\.js
scripts/handover/merge-on-green.sh::(\\\$repo_root/|cd \"\\\$repo_root\" && (HIMMEL_VERSION_WRITER=merge-stamp )?node )scripts/jira/dist/index\\.js
scripts/telegram/run.ts::\\\$\\{(p\\.cwd|primary)\\}/scripts/jira/dist/index\\.js
scripts/cr/class-recurrence.sh::dirname \"\\\$common\"\\)/scripts/jira/dist/index\\.js
scripts/cr/mark-deferred-escape.sh::\\(cd \"\\\$\\(dirname \"\\\$common\"\\)\" && JIRA_PROJECT_KEY=\"\\\$\\{JIRA_PROJECT_KEY:-HIMMEL\\}\" node scripts/jira/dist/index\\.js
scripts/handover/known-findings.sh::path\\.dirname\\(common\\), \"scripts/jira/dist/index\\.js
scripts/cr/review-round.sh::\\\$primary_root/scripts/jira/dist/index\\.js
scripts/lib/tracker-jira.sh::dirname \"\\\$common\"\\)/scripts/jira/dist/index\\.js
scripts/api-lane/claude-api.sh::dirname \"\\\$common\"\\)/scripts/jira/dist/index\\.js
scripts/lib/jira-cli-path.sh::cli=\"\\\$root/scripts/jira/dist/index\\.js
scripts/lib/preflight-adopter.sh::scripts/jira/dist/index\\.js not built"

closure() {
  local seen="" queue f e
  queue="$(
    grep -ohE '<himmel_dir>/scripts/[A-Za-z0-9_./-]+\.(sh|js|mjs|py)' \
      "$ROOT/.claude/commands/pr-check.md" "$ROOT"/scripts/cr/pr-check-ref/*.md "$ROOT/.agents/skills/pr-check/SKILL.md" \
      | sed 's#^<himmel_dir>/##'
    for f in "$ROOT"/scripts/cr/*.sh "$ROOT"/scripts/cr/*.js "$ROOT"/scripts/cr/*.mjs; do
      [ -f "$f" ] || continue
      case "$(basename "$f")" in (test-*) continue ;; esac
      printf '%s\n' "${f#"$ROOT"/}"
    done
  )"
  while [ -n "$queue" ]; do
    f="${queue%%$'\n'*}"
    if [ "$f" = "$queue" ]; then queue=""; else queue="${queue#*$'\n'}"; fi
    [ -f "$ROOT/$f" ] || continue
    grep -qxF -- "$f" <<< "$seen" && continue
    seen="$seen$f"$'\n'
    for e in $(edges "$f"); do
      grep -qxF -- "$e" <<< "$seen" || queue="${queue:+$queue$'\n'}$e"
    done
  done
  printf '%s' "$seen" | sort -u
}

unreadable() {
  local f
  while IFS= read -r f; do
    [ -n "$f" ] && [ ! -r "$ROOT/$f" ] && printf '%s\n' "$f"
  done
  return 0
}

outside() {
  local guarded="$1" f g hit
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    hit=no
    for g in $guarded; do
      case "$f" in "$g"|"$g"/*) hit=yes; break ;; esac
    done
    [ "$hit" = no ] && printf '%s\n' "$f"
  done
}

cr_guarded="$(sed -n '/^cr_guarded="/,/"$/p' "$DIR/pr-check-context.sh" | sed 's/^cr_guarded="//; s/"$//' | tr '\n' ' ')"
check "$([ -n "$cr_guarded" ] && echo parsed || echo empty)" "parsed" "cr_guarded parsed from pr-check-context.sh"

pathspec_block="$(sed -n '/^cr_pathspecs=(/,/)$/p' "$DIR/pr-check-context.sh")"
for g in $cr_guarded; do
  if [ -d "$ROOT/$g" ]; then want=":(top)$g/"; else want=":(top)$g"; fi
  check "$(printf '%s\n' "$pathspec_block" | grep -cF "'$want'")" "1" "cr_pathspecs carries '$want' for cr_guarded entry $g"
done
n_specs="$(printf '%s\n' "$pathspec_block" | grep -oE "':\\(top\\)[^']+'" | grep -c .)"
n_guarded="$(printf '%s\n' "$cr_guarded" | tr ' ' '\n' | grep -c .)"
check "$n_specs" "$n_guarded" "cr_pathspecs has exactly one :(top) include per cr_guarded entry"
moved_missing=""
for g in cr-scores.sh cr-tune.sh coderabbit-count.mjs standards-cadence.sh known-findings.sh known-findings.json critics.json perspectives/evidence-claim.md perspectives/outside-security.md install-cr-gate.sh set-impl-family.sh blast-scope.cjs critic-pair.cjs single-family.sh claude-floor.mjs; do
  case " $cr_guarded " in *" scripts/handover/$g "*) ;; *) moved_missing="$moved_missing $g" ;; esac
done
check "$moved_missing" "" "every review program that moves from scripts/cr to scripts/handover is compared at its new place"
js_missing=""
js_beside=""
for g in $cr_guarded; do
  case "$g" in scripts/jira/src/*.ts) ;; *) continue ;; esac
  case " $cr_guarded " in *" ${g%.ts}.js "*) ;; *) js_missing="$js_missing $g" ;; esac
  [ ! -e "$ROOT/${g%.ts}.js" ] || js_beside="$js_beside ${g%.ts}.js"
done
check "$js_missing" "" "every guarded .ts file of the engine has its .js name in cr_guarded, which would load in its place"
check "$js_beside" "" "no guarded .ts file of the engine has a .js file beside it, which would load in its place"

fx="$(mktemp -d "${TMPDIR:-/tmp}/cr-closure.XXXXXX")" || exit 1
mkdir -p "$fx/scripts/cr" "$fx/scripts/lib" "$fx/tools"
for n in a b c d; do : > "$fx/scripts/lib/$n.sh"; done
: > "$fx/tools/e.sh"
cat > "$fx/scripts/cr/caller.sh" <<'EOF'
"$ROOT/scripts/lib/a.sh" --flag
x=$("$DIR/../lib/b.sh")
if true; then "$ROOT/scripts/lib/c.sh"; fi
true && "$ROOT/scripts/lib/d.sh"
bash "$ROOT/tools/e.sh"
# "$ROOT/scripts/lib/commented.sh"
EOF
got="$(ROOT="$fx" edges scripts/cr/caller.sh | tr '\n' ' ')"
check "$got" "scripts/lib/a.sh scripts/lib/b.sh scripts/lib/c.sh scripts/lib/d.sh tools/e.sh " "edges() sees direct script calls in command position and repo-root paths outside scripts/"
: > "$fx/tools/f.sh"; : > "$fx/scripts/lib/g.sh"; : > "$fx/tools/h.sh"; : > "$fx/scripts/cr/helper.ts"
cat > "$fx/scripts/cr/assigner.sh" <<'EOF'
INVOKE="${X_INVOKE:-$SCRIPT_DIR/../../tools/f.sh}"
BRIDGE="$HERE/../lib/g.sh" node -e 'run(process.env.BRIDGE)'
P="$REPO/tools/h.sh"
EOF
printf 'import { q } from "./helper";\n' > "$fx/scripts/cr/importer.js"
got="$(ROOT="$fx" edges scripts/cr/assigner.sh | tr '\n' ' ')"
check "$got" "scripts/lib/g.sh tools/f.sh tools/h.sh " "edges() sees script paths stored in a variable (default, env prefix, assignment)"
check "$(ROOT="$fx" edges scripts/cr/importer.js)" "scripts/cr/helper.ts" "edges() resolves an extensionless relative import"
mkdir -p "$fx/scripts/telegram"
for n in r1 r2 r3 r4 r6 dyn; do : > "$fx/scripts/telegram/$n.ts"; done
cat > "$fx/scripts/lib/runner.sh" <<'EOF'
$tmo bun "$LIB/../telegram/r1.ts" reply "$chat"
tsx "$LIB/../telegram/r2.ts"
deno run "$LIB/../telegram/r3.ts"
python "$LIB/../telegram/r4.ts"
if true; then "$LIB/../telegram/r6.ts"; fi
EOF
printf 'const { f } = await import("./dyn");\n' > "$fx/scripts/telegram/importer.ts"
got="$(ROOT="$fx" edges scripts/lib/runner.sh | tr '\n' ' ')"
check "$got" "scripts/telegram/r1.ts scripts/telegram/r2.ts scripts/telegram/r3.ts scripts/telegram/r4.ts scripts/telegram/r6.ts " "edges() sees bun/tsx/deno/python runners and a direct .ts call"
check "$(ROOT="$fx" edges scripts/telegram/importer.ts)" "scripts/telegram/dyn.ts" "edges() sees a dynamic import()"
mkdir -p "$fx/scripts/jira/src/release" "$fx/scripts/jira/src/commands"
for n in release/one.ts release/two.ts release/both.ts release/both.js commands/three.ts commands/index.ts; do : > "$fx/scripts/jira/src/$n"; done
sibling_edges() {
  printf '%s\n' "$1" > "$fx/scripts/jira/src/release/importer.ts"
  ROOT="$fx" edges scripts/jira/src/release/importer.ts
}
check "$(sibling_edges "import { a } from './one.js';")" "scripts/jira/src/release/one.ts" "edges() reads a .js import as the .ts file beside it when the .js file is missing"
check "$(sibling_edges "const { b } = await import('./two.mjs');")" "scripts/jira/src/release/two.ts" "edges() reads a .mjs import as the .ts file beside it when the .mjs file is missing"
check "$(sibling_edges "import { c } from './both.js';")" "scripts/jira/src/release/both.js" "edges() keeps the literal .js file when both exist"
check "$(sibling_edges "import { d } from '../commands/three.js';")" "scripts/jira/src/commands/three.ts" "edges() reads a .js import through another folder as its .ts file"
check "$(sibling_edges "import { e } from '../commands/index.js';")" "scripts/jira/src/commands/index.ts" "edges() reads a folder's index.js import as its index.ts"
check "$(sibling_edges "import { f } from './gone.js';")" "" "edges() reports nothing when neither the .js nor the .ts file exists"
check "$(edges scripts/telegram/chief-route.ts | grep -cxF scripts/jira/src/release/pinned.ts)" "1" "chief-route directly imports pinned.ts once"
check "$(edges scripts/jira/src/release/pinned.ts)" "" "pinned.ts has no project dependencies"
: > "$fx/scripts/lib/locked.sh"; chmod 000 "$fx/scripts/lib/locked.sh"
if [ -r "$fx/scripts/lib/locked.sh" ]; then
  echo "skip: unreadable() control (running with read-all privileges)"
else
  check "$(printf 'scripts/lib/a.sh\nscripts/lib/locked.sh\n' | ROOT="$fx" unreadable)" "scripts/lib/locked.sh" "unreadable() names a reached file edges() cannot read"
fi
chmod 600 "$fx/scripts/lib/locked.sh"
mkdir -p "$fx/scripts/jira/dist" "$fx/scripts/handover/chief-kit"
: > "$fx/scripts/jira/dist/index.js"
# shellcheck disable=SC2016  # fixture text, the $ must stay literal
printf '%s\n' '_jira="${X_CLI:-$SCRIPT_DIR/../jira/dist/index.js}"' > "$fx/scripts/handover/relative-dist.sh"
# shellcheck disable=SC2016  # fixture text, the $ must stay literal
printf '%s\n' 'node "$repo_root/scripts/jira/dist/index.js" get' > "$fx/scripts/lib/ticket-status.sh"
check "$(ROOT="$fx" edges scripts/handover/relative-dist.sh)" "scripts/jira/dist/index.js" "edges() keeps a script-relative scripts/jira/dist edge"
check "$(ROOT="$fx" edges scripts/lib/ticket-status.sh)" "" "edges() drops the dist edge of a DIST_PRIMARY-pinned parent"
: >"$fx/scripts/handover/chief-kit/ready-check.sh"
# shellcheck disable=SC2016  # fixture text, the $ must stay literal
awk -v extra='bash "$here/../handover/chief-kit/ready-check.sh" --outside "$PR"' '$0 == "PR=\"${1:-}\"" { print extra } { print }' \
  "$ROOT/scripts/cr/pr-check-outside.sh" > "$fx/scripts/cr/pr-check-outside.sh"
pin="$(grep -F 'scripts/cr/pr-check-outside.sh -> scripts/handover/chief-kit/ready-check.sh' <<< "$NOT_RUN")"
check "$(ROOT="$fx" pin_mismatch "$pin")" "scripts/cr/pr-check-outside.sh -> scripts/handover/chief-kit/ready-check.sh: 3 extractor sites, pinned x2" \
  "a third extractor site naming ready-check.sh in pr-check-outside.sh fails the site count"
rm -rf "$fx"

while IFS= read -r pin; do
  target="${pin#* -> }"
  check "$(NOT_RUN='' edges "${pin%% -> *}" | grep -cxF -- "${target% x*}")" "1" "NOT_RUN pin is still an edge: $pin"
done <<< "$NOT_RUN"

while IFS= read -r pin; do
  check "$(pin_mismatch "$pin")" "" "NOT_RUN pin site count holds: $pin"
done <<< "$NOT_RUN"

for data in scripts/handover/test-merge-on-green.sh scripts/handover/test-merge-on-green-b.sh scripts/handover/test-merge-on-green-c.sh scripts/handover/test-merge-on-green-d.sh; do
  check "$(grep '^live_hard=' "$ROOT/scripts/ci/run-shell-tests.sh" | grep -cF "$data")" "1" "runner data-only pin stays in live_hard: $data"
done
data=scripts/himmelctl/test/test-standalone-bundle.sh
# shellcheck disable=SC2016
check "$(grep '^live_hard_standalone=' "$ROOT/scripts/ci/run-shell-tests.sh" | grep -cF "$data") $(grep '^live_hard=' "$ROOT/scripts/ci/run-shell-tests.sh" | grep -cF '$live_hard_standalone ')" "1 1" "runner data-only pin stays in live_hard: $data"

while IFS= read -r pin; do
  dist_lines="$(grep -vE '^[[:space:]]*#' "$ROOT/${pin%%::*}" | grep -F 'jira/dist')"
  refs="$(printf '%s\n' "$dist_lines" | grep -oF 'jira/dist' | wc -l)"
  pinned="$(printf '%s\n' "$dist_lines" | grep -oE -- "${pin#*::}" | wc -l)"
  check "$refs" "$pinned" "DIST_PRIMARY pin covers every jira/dist reference: ${pin%%::*}"
  check "$([[ "$pinned" -gt 0 ]] && echo held || echo gone)" "held" "DIST_PRIMARY pin still holds: ${pin%%::*}"
done <<< "$DIST_PRIMARY"

prepublish="$DIR/pr-check-prepublish.sh"
check "$(grep -cF "bash \"\$main/scripts/guardrails/leak-classes.sh\"" "$prepublish") $(grep -cF "leak-classes.sh" "$prepublish")" "1 1" "prepublish runs the leak scan only from its copy of main"
check "$(grep -cF "git archive \"\$base\" scripts/guardrails " "$prepublish") $(grep -cE "(^|[^[:alnum:]_])main=" "$prepublish")" "1 1" "prepublish fills that copy from the base alone"
# shellcheck disable=SC2016
check "$(grep -cF -- "-v long_when_rented=scripts/vm/boat/test-boat-run.sh " "$prepublish") $(grep -cF "test-boat-run.sh" "$prepublish") $(grep -cF '|| $1 == long_when_rented) &&' "$prepublish") $(grep -oF long_when_rented "$prepublish" | grep -c .)" "1 1 1 2" "prepublish only compares with the name of the rented machine's suite"
offbox="$DIR/pr-check-offbox.sh"
while read -r sites target; do
  # shellcheck disable=SC2016
  check "$(grep -cF '"$HIMMEL_REPO/'"$target"'"' "$offbox") $(grep -cF "$target" "$offbox")" "$sites $sites" "offbox names $target only through the anchor"
done <<'EOF'
3 scripts/vm/boat/boat-pool.sh
2 scripts/vm/google/google-pool.sh
1 scripts/vm/boat/lib/boat-fence.sh
1 scripts/machine-setup/installer-pins.sh
2 scripts/station-ops/gcp-worker.sh
1 scripts/qa/qa-model-replay.mjs
EOF
# shellcheck disable=SC2016
check "$(grep -cF '"$HIMMEL_REPO/scripts/vm/boat/boat-pool.sh"' "$DIR/shellcheck-away.sh") $(grep -cF boat-pool.sh "$DIR/shellcheck-away.sh")" "1 1" "shellcheck-away names boat-pool only through the anchor"
# shellcheck disable=SC2016
keeper="$(grep -F 'scripts/qa/qa-model-replay.mjs' "$DIR/pr-check-offbox-keeper.sh")"
# shellcheck disable=SC2016
check "$(grep -cF 'node "$anchor/scripts/qa/qa-model-replay.mjs"' <<<"$keeper") $(grep -c . <<<"$keeper")" "1 1" "the keeper runs the model program only from the machine's copy of the anchor"
for new in scripts/cr/pr-check-offbox-checkout.sh scripts/cr/pr-check-offbox-keeper.sh scripts/cr/pr-check-offbox-nonshell.sh; do
  for list in core trust; do
    file="$ROOT/scripts/ci/core-paths.txt"
    [ "$list" = core ] || file="$ROOT/scripts/ci/ci-trust-paths.txt"
    check "$(printf '%s\n' "$new" | grep -cEf <(grep -E '^[^#]' "$file"))" 1 "$new counts as $list"
  done
done

reached="$(closure)"
echo "closure ($(printf '%s\n' "$reached" | grep -c .) files reached from the runbook and scripts/cr):"
printf '%s\n' "$reached" | grep -v '^scripts/cr/' | sed 's/^/  /'

for known in scripts/check-ci.sh scripts/handover/resolve-active-item.sh scripts/lib/handover-path.sh scripts/lib/load-dotenv.sh scripts/guardrails/lib.sh \
    scripts/ci/home-canary.sh scripts/ci/run-shell-tests.sh scripts/ci/live-witness.sh scripts/ci/suite-ledger.sh scripts/ci/impacted-selection.sh \
    scripts/telegram/chief-route.ts scripts/telegram/bus.ts scripts/telegram/chief-heartbeat-watch.ts scripts/telegram/poller.ts \
    scripts/jira/src/release/pinned.ts; do
  check "$(printf '%s\n' "$reached" | grep -cxF "$known")" "1" "closure reaches $known"
done

check "$(printf '%s\n' "$reached" | unreadable)" "" "every reached file was readable, so no edge was dropped"

escaped="$(printf '%s\n' "$reached" | outside "$cr_guarded")"
check "$escaped" "" "every file reached on the no path lies inside cr_guarded"

fx="$(. "$ROOT/scripts/lib/prim.sh" && tmpdir)" || exit 1
{ mkdir -p "$fx/scripts/jira/dist" && : > "$fx/scripts/jira/dist/index.js"; } || exit 1
unpinned=""
while IFS= read -r f; do
  case "$f" in scripts/jira/dist/*) continue ;; esac
  grep -qF 'jira/dist' "$ROOT/$f" || continue
  { mkdir -p "$fx/$(dirname "$f")" && cp "$ROOT/$f" "$fx/$f"; } || { echo "FAIL: cannot copy $f to the scratch folder"; exit 1; }
  case "$(ROOT="$fx" edges "$f")" in *scripts/jira/dist/*) unpinned="$unpinned$f " ;; esac
done <<< "$reached"
rm -rf "$fx"
check "$unpinned" "" "with a built scripts/jira/dist no reached file leads into it, DIST_PRIMARY pins aside"

without_pinned="$(printf '%s\n' "$cr_guarded" | tr ' ' '\n' | grep -vxF scripts/jira/src/release/pinned.ts)"
red="$(printf '%s\n' "$reached" | outside "$without_pinned")"
check "$(grep -cxF scripts/jira/src/release/pinned.ts <<< "$red")" "1" "RED pinned guard omission"
if grep -qxF scripts/jira/src/release/pinned.ts <<< "$red"; then echo "RED pinned guard omission confirmed: scripts/jira/src/release/pinned.ts is unguarded"; fi

red="$(printf '%s\n' "$reached" | outside "scripts/cr scripts/guardrails/lib.sh")"
if grep -qxF scripts/lib/load-dotenv.sh <<< "$red"; then
  echo "RED control confirmed: the pre-closure-fix set (scripts/cr scripts/guardrails/lib.sh) leaves $(printf '%s\n' "$red" | grep -c .) reached files unguarded, incl. scripts/lib/load-dotenv.sh"
  pass=$((pass + 1))
else
  echo "FAIL: RED control - the pre-closure-fix set was not caught (got: $red)"
  fail=1
fi

red="$(printf '%s\n' "$reached" | outside "scripts/cr scripts/lib scripts/guardrails/lib.sh scripts/check-ci.sh scripts/handover/resolve-active-item.sh")"
for missed in scripts/handover/append-cr-findings.sh scripts/handover/append-cr-bugs.sh scripts/statusline/usage-cache-producer.sh; do
  check "$(grep -cxF "$missed" <<< "$red")" "1" "RED control: the 3f62af60 set leaves $missed unguarded"
done

echo "test-cr-guarded-closure: $pass passed, fail=$fail"
exit "$fail"
