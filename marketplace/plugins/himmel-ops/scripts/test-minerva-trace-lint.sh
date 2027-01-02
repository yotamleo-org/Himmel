#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016
# test-minerva-trace-lint.sh — minerva's terminal lint refuses a
# surface-shaped spec with no Fact ownership matrix, a spec with no Invariants
# section, and a plan that names no test for an invariant.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
lint="$here/minerva-trace-lint.sh"
red="$here/fixtures/minerva-trace-lint/red-spec.md"
td="$(mktemp -d "${TMPDIR:-/tmp}/minerva-trace.XXXXXX")" || { echo "FAIL - mktemp"; exit 1; }
trap 'rm -rf "$td"' EXIT
cd "$(git -C "$here" rev-parse --show-toplevel)" || { echo "FAIL - no repo root"; exit 1; }
fails=0
ok(){ echo "ok - $1"; }
bad(){ echo "FAIL - $1"; fails=$((fails+1)); }

expect_refuse(){
  local out rc
  out="$(bash "$lint" "$3" "$4" 2>&1)"; rc=$?
  [ "$rc" -eq 1 ] && ok "$1: exit 1" || bad "$1: expected exit 1, got $rc: $out"
  case "$out" in *"$2"*) ok "$1: names $2";; *) bad "$1: output lacks [$2]: $out";; esac
}
expect_pass(){
  local out
  out="$(bash "$lint" "$2" "$3" 2>&1)" && ok "$1" || bad "$1: expected pass: $out"
}

repo_path="marketplace/plugins/himmel-ops/scripts/minerva-spec-gate.sh"
fact_ok="## Fact ownership

| Fact | Existing surfaces | Owner after | Non-owners |
|---|---|---|---|
| item health | \`$repo_path\` | the feed | doctor delegates, shown as evidence |
| cadence state | none (grep: \`cadence-state\`) | the feed | n/a |
"
inv_ok="## Invariants

- I1 — one fact is one row, whichever surfaces compute it.
"
printf 'plan\n\n- Task 1: I1 — Test: `scripts/test-feed.sh` feeds a fact from two real sources.\n' >"$td/plan.md"
printf 'plan\n\n- Task 1: I1 is covered somewhere.\n' >"$td/plan-untraced.md"

expect_refuse "RED fixture: no Fact ownership" "fact ownership" "$red" "$td/plan.md"
expect_refuse "RED fixture: no Invariants" "invariants" "$red" "$td/plan.md"

{ cat "$red"; echo; printf '%s\n' "$fact_ok"; printf '%s\n' "$inv_ok"; } >"$td/green.md"
expect_pass "GREEN fixture passes" "$td/green.md" "$td/plan.md"

expect_refuse "untraced invariant" "I1" "$td/green.md" "$td/plan-untraced.md"

{ cat "$red"; echo; printf '%s\n' "## Fact ownership

| Fact | Existing surfaces | Owner after | Non-owners |
|---|---|---|---|
| item health | the doctor, probably | the feed | n/a |
"; printf '%s\n' "$inv_ok"; } >"$td/no-grep.md"
expect_refuse "row without path or grep record" "item health" "$td/no-grep.md" "$td/plan.md"

sed "s#$repo_path#scripts/no-such-file.sh#" "$td/green.md" >"$td/dangling.md"
expect_refuse "cited path missing" "no-such-file" "$td/dangling.md" "$td/plan.md"

sed "s#\`$repo_path\`#\`*\`#" "$td/green.md" >"$td/glob.md"
expect_refuse "glob token not expanded" "cites *," "$td/glob.md" "$td/plan.md"

printf '# Feed rework\n\n## Health\n\nRework it.\n\n## Invariants\n\nnone\n' >"$td/h2-only.md"
expect_refuse "surface word in first H2 heading" "fact ownership" "$td/h2-only.md" "$td/plan.md"

sed 's/^- I1 — /none\n- I1 — /' "$td/green.md" >"$td/none-plus.md"
expect_refuse "none beside an I<n> line" "I1" "$td/none-plus.md" "$td/plan-untraced.md"

sed 's/| the feed | doctor delegates/|  | doctor delegates/' "$td/green.md" >"$td/no-owner.md"
expect_refuse "row without an owner" "names no owner" "$td/no-owner.md" "$td/plan.md"

sed 's/^- I1 — /- every row has one owner.\n- I1 — /' "$td/green.md" >"$td/unnumbered.md"
expect_refuse "unnumbered invariant bullet" "not an I<n> line" "$td/unnumbered.md" "$td/plan.md"

sed 's/^- I1 — /Never let two surfaces own a fact.\n- I1 — /' "$td/green.md" >"$td/prose-rule.md"
expect_refuse "unnumbered prose rule" "not an I<n> line" "$td/prose-rule.md" "$td/plan.md"
sed 's/^- I1 — .*/&\n  whichever surfaces compute it./' "$td/green.md" >"$td/continued.md"
expect_pass "indented continuation of an I<n> line passes" "$td/continued.md" "$td/plan.md"

sed 's/| Owner after |/| After |/' "$td/green.md" >"$td/non-owners-only.md"
expect_refuse "Non-owners column is not an owner column" "no '## Fact ownership' table" "$td/non-owners-only.md" "$td/plan.md"

sed "s#\`$repo_path\`#\`/etc/hosts\`#" "$td/green.md" >"$td/abs.md"
expect_refuse "absolute path refused" "/etc/hosts" "$td/abs.md" "$td/plan.md"
sed "s#\`$repo_path\`#\`../../../../etc/hosts\`#" "$td/green.md" >"$td/dotdot.md"
expect_refuse "path escaping the repo refused" "etc/hosts" "$td/dotdot.md" "$td/plan.md"

sed 's/none (grep: `cadence-state`)/none (grep:/' "$td/green.md" >"$td/half-grep.md"
expect_refuse "incomplete grep record" "cadence state" "$td/half-grep.md" "$td/plan.md"

printf '# Rename a flag\n\n## 1. Goal\n\nRename the flag.\n\n## Invariants\n\nnone\n' >"$td/plain.md"
expect_pass "non-surface spec with Invariants: none passes" "$td/plain.md" "$td/plan.md"

sed "s#\`$repo_path\`#\`$repo_path\` (\`--held\`, \`ROW_REGISTRIES\`)#" "$td/green.md" >"$td/words.md"
expect_pass "non-path backticked words beside a real path pass" "$td/words.md" "$td/plan.md"
sed "s#\`$repo_path\`#\`--held\` \`ROW_REGISTRIES\`#" "$td/green.md" >"$td/words-only.md"
expect_refuse "cell of only non-path words is refused" "item health" "$td/words-only.md" "$td/plan.md"
sed "s#\`$repo_path\`#\`no-such-top.sh\`#" "$td/green.md" >"$td/top-missing.md"
expect_refuse "missing top-level file refused" "no-such-top.sh" "$td/top-missing.md" "$td/plan.md"

mkdir -p "$td/own/notes" && printf 'x\n' >"$td/own/notes/only-here.md"
sed "s#\`$repo_path\`#\`notes/only-here.md\`#" "$td/green.md" >"$td/own-path.md"
expect_refuse "path only in the spec's own repo, no second root" "notes/only-here.md" "$td/own-path.md" "$td/plan.md"
out="$(bash "$lint" "$td/own-path.md" "$td/plan.md" "$td/own" 2>&1)" && ok "path in the second root passes" || bad "path in the second root: $out"
out="$(bash "$lint" "$td/dangling.md" "$td/plan.md" "$td/own" 2>&1)"; rc=$?
[ "$rc" -eq 1 ] && ok "path in neither root: exit 1" || bad "path in neither root: expected exit 1, got $rc: $out"

printf '# Feed rework\n\n## Goal\n\nRework it.\n\n## Health\n\nMore.\n\n## Invariants\n\nnone\n' >"$td/later-h2.md"
expect_refuse "surface word in a later H2 heading" "fact ownership" "$td/later-h2.md" "$td/plan.md"
{ printf '# Rename a flag\n\n## 1. Goal\n\nRename the flag.\n\n'; printf '%s\n' "$fact_ok"; printf '%s\n' "$inv_ok"; } >"$td/plain-fo.md"
expect_pass "plain spec with a valid Fact ownership section passes" "$td/plain-fo.md" "$td/plan.md"
sed "s#$repo_path#scripts/no-such-file.sh#" "$td/plain-fo.md" >"$td/plain-fo-bad.md"
expect_refuse "Fact ownership section on a plain spec is still checked" "no-such-file" "$td/plain-fo-bad.md" "$td/plan.md"

printf '# Rename a flag\n\n## 1. Goal\n\nRename.\n\n```\n## Health\n```\n\n## Invariants\n\nnone\n' >"$td/fenced.md"
expect_pass "surface word in a fenced example heading passes" "$td/fenced.md" "$td/plan.md"
sed 's/^## Fact ownership$/## Fact ownership ##/' "$td/plain-fo-bad.md" >"$td/closing-hashes.md"
expect_refuse "closing-hash Fact ownership heading is checked" "no-such-file" "$td/closing-hashes.md" "$td/plan.md"

sed 's/^## Fact ownership$/## 3. Fact ownership/' "$td/plain-fo-bad.md" >"$td/numbered.md"
expect_refuse "numbered Fact ownership heading is checked" "no-such-file" "$td/numbered.md" "$td/plan.md"
printf '# Rename a flag\n\n## 1. Goal\n\nRename.\n\n## 2. Notes\n\nThe doctor reads it.\n\n## Invariants\n\nnone\n' >"$td/late-body.md"
expect_refuse "surface word in a later section body" "fact ownership" "$td/late-body.md" "$td/plan.md"
printf '# Rename a flag\n\n## 1. Goal\n\nRename.\n\n```\nthe doctor reads it\n```\n\n## Invariants\n\nnone\n' >"$td/fenced-body.md"
expect_pass "surface word inside a code fence does not trigger" "$td/fenced-body.md" "$td/plan.md"

expect_refuse "spec given as its own plan" "the plan is the spec" "$td/green.md" "$td/green.md"
expect_pass "spec with Invariants: none may stand in for its plan" "$td/plain.md" "$td/plain.md"

sed "s#\`$repo_path\`#\`$repo_path:12\`#" "$td/green.md" >"$td/line.md"
expect_refuse "path:line cell names the suffix" ":12" "$td/line.md" "$td/plan.md"
expect_refuse "path:line cell names the passing form" "name its function bare" "$td/line.md" "$td/plan.md"
sed "s#\`$repo_path\`#\`$repo_path:12-14\`#" "$td/green.md" >"$td/range.md"
expect_refuse "path:range cell names the passing form" "name its function bare" "$td/range.md" "$td/plan.md"
sed "s#\`$repo_path\`#\`minerva-spec-gate.sh\`#" "$td/green.md" >"$td/bare.md"
expect_refuse "bare file name cites the repo-relative path" "cite its repo-relative path" "$td/bare.md" "$td/plan.md"
sed "s#\`$repo_path\`#\`$repo_path\` \`parseAsync\`#" "$td/green.md" >"$td/func.md"
expect_pass "path plus a bare function name passes" "$td/func.md" "$td/plan.md"
sed "s#\`$repo_path\`#\`$repo_path\` \`program.parseAsync\`#" "$td/green.md" >"$td/dotted.md"
expect_refuse "dotted function name is refused as a path" "program.parseAsync, which does not exist" "$td/dotted.md" "$td/plan.md"

spec_only(){
  local out rc
  out="$(bash "$lint" --spec-only "$4" ${5:+"$5"} 2>&1)"; rc=$?
  [ "$rc" -eq "$2" ] && ok "$1: exit $2" || bad "$1: expected exit $2, got $rc: $out"
  case "$out" in *"$3"*) ok "$1: names $3";; *) bad "$1: output lacks [$3]: $out";; esac
}
spec_only "--spec-only refuses a bare-name cell" 1 "cite its repo-relative path" "$td/bare.md"
spec_only "--spec-only refuses a non-I<n> invariant line" 1 "not an I<n> line" "$td/unnumbered.md"
spec_only "--spec-only passes an I1 with no plan test line" 0 "minerva-trace-lint: ok" "$td/green.md"
spec_only "--spec-only honours the second root" 0 "minerva-trace-lint: ok" "$td/own-path.md" "$td/own"
spec_only "--spec-only with a missing spec is a usage error" 2 "usage" "$td/absent.md"

mkdir -p "$td/state/handovers/u/r/specs/designs"
env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git init -q "$td/state" || bad "git init of the state repository"
state="$(cd "$td/state" && pwd -P)"; bucket="$state/handovers/u/r"; : > "$bucket/chains.json"
for cite in chains.json handovers/u/r/chains.json no-such-chains.json; do
  sed "s#$repo_path#$cite#" "$td/green.md" >"$bucket/specs/designs/spec.md"
  want=0; case "$cite" in no-such-*) want=1;; esac
  for alt in "$bucket" "$state" none; do
    if [ "$alt" = none ]; then set --; else set -- "$alt"; fi
    out="$(bash "$lint" "$bucket/specs/designs/spec.md" "$td/plan.md" "$@" 2>&1)"; rc=$?
    label="a spec in a state repository cites $cite, third argument $alt"
    [ "$rc" -eq "$want" ] && ok "$label: exit $want" || bad "$label: expected exit $want, got $rc: $out"
  done
done
out="$(bash "$lint" "$bucket/specs/designs/spec.md" "$td/plan.md" "$state" 2>&1)"
case "$out" in *"$state or "*"$state"[!/]*) bad "the refusal names a folder twice: $out";; *) ok "the refusal names each folder once";; esac
case "$out" in *"$state or $bucket"*) ok "the refusal names every folder it looked in";; *) bad "the refusal lacks [$state or $bucket]: $out";; esac

mkdir -p "$td/other/specs/designs"; : > "$td/other/no-such-chains.json"
( cd "$bucket" && CDPATH="$td/other" bash "$lint" specs/designs/spec.md "$td/plan.md" ) >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && ok "a folder from CDPATH is not taken for the spec's" || bad "a folder from CDPATH is taken for the spec's: exit $rc"

bash "$lint" "$td/absent.md" "$td/plan.md" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && ok "missing spec: exit 2" || bad "missing spec: expected exit 2, got $rc"

[ "$fails" -eq 0 ] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILED"; exit 1; }
