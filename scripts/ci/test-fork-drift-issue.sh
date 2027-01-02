#!/usr/bin/env bash
# Smoke test for scripts/ci/fork-drift-issue.sh. Uses DRY_RUN=1
# so no gh, no auth, no network — asserts the issue-state decisions per guard
# exit code from the emitted DRY: gh command lines.
set -uo pipefail
unset DRY_RUN_LOOKUP

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/scripts/ci/fork-drift-issue.sh"
fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

REP="$(mktemp)"; printf 'graphify: BEHIND (v0.9.16)\n' >"$REP"

has()   { if grepq "$2" "$1"; then ok "$3"; else bad "$3; out: $2"; fi; }
hasnt() { if grepq "$2" "$1"; then bad "$3; out: $2"; else ok "$3"; fi; }

if bash -n "$SCRIPT"; then ok "syntax (bash -n)"; else bad "syntax"; fi

bash "$SCRIPT" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then ok "no args -> exit 2"; else bad "no args exit=$rc (expected 2)"; fi
bash "$SCRIPT" 2 /no/such/file >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then ok "missing report file -> exit 2"; else bad "missing report exit=$rc (expected 2)"; fi

out="$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="" bash "$SCRIPT" 2 "$REP" 2>&1)"
has 'DRY: gh issue create' "$out" "rc2/no-issue -> creates"
has 'DRY: gh label create' "$out" "rc2 ensures marker label exists"
hasnt 'gh issue edit' "$out" "rc2/no-issue does not edit"
hasnt 'gh issue close' "$out" "rc2 never closes"

out="$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="42" bash "$SCRIPT" 2 "$REP" 2>&1)"
has 'DRY: gh issue edit 42' "$out" "rc2/existing -> edits #42 (refresh in place)"
has 'DRY: gh issue comment 42' "$out" "rc2/existing -> adds still-drifting comment"
hasnt 'gh issue create' "$out" "rc2/existing never creates a duplicate"

out="$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="42" bash "$SCRIPT" 0 "$REP" 2>&1)"
has 'DRY: gh issue close 42' "$out" "rc0/existing -> closes #42"
hasnt 'gh issue create' "$out" "rc0 never creates"

out="$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="" bash "$SCRIPT" 0 "$REP" 2>&1)"
hasnt 'DRY: gh issue ' "$out" "rc0/no-issue -> no gh issue mutation"

out="$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="42" bash "$SCRIPT" 3 "$REP" 2>&1)"; rc=$?
hasnt 'DRY: gh issue ' "$out" "rc3 -> issue state unchanged (proved nothing)"
if [ "$rc" -eq 0 ]; then ok "rc3 -> exit 0 (benign incomplete)"; else bad "rc3 exit=$rc (expected 0)"; fi

out="$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="42" bash "$SCRIPT" 127 "$REP" 2>&1)"; rc=$?
if [ "$rc" -eq 1 ]; then ok "rc127 (unexpected) -> exit 1 (broken guard is visible)"; else bad "rc127 exit=$rc (expected 1)"; fi
hasnt 'DRY: gh issue ' "$out" "rc127 -> no issue mutation"

out="$(DRY_RUN=1 DRY_RUN_LOOKUP_FAIL=1 bash "$SCRIPT" 2 "$REP" 2>&1)"; rc=$?
if [ "$rc" -eq 1 ]; then ok "rc2 + lookup-failure -> exit 1 (bail)"; else bad "rc2 + lookup-failure exit=$rc (expected 1)"; fi
hasnt 'DRY: gh issue create' "$out" "rc2 + lookup-failure never creates (no duplicate)"
out="$(DRY_RUN=1 DRY_RUN_LOOKUP_FAIL=1 bash "$SCRIPT" 0 "$REP" 2>&1)"; rc=$?
if [ "$rc" -eq 1 ]; then ok "rc0 + lookup-failure -> exit 1 (propagate)"; else bad "rc0 + lookup-failure exit=$rc (expected 1)"; fi
hasnt 'DRY: gh issue close' "$out" "rc0 + lookup-failure never closes blindly"

body_of() { sed -n '/^DRY-BODY-BEGIN$/,/^DRY-BODY-END$/p' <<< "$1"; }
mixed="$(mktemp)" || exit 1
cat >"$mixed" <<'RPT'
== pinned remotes (SHA-pin vs HEAD; fork → true-upstream release) ==
  claude-obsidian: CURRENT  (fork tracks AgriciDaniel/claude-obsidian @ v2.2.0; pin v2.2.0)
  taste-skill-core: BEHIND   (Leonxlnx/taste-skill upstream is 2 commit(s) ahead — pin a60a36d -> f624f37)
  impeccable: BEHIND   (pbakaus/impeccable latest tag skill-v4.6.0; fork synced to skill-v4.5.2 — re-sync fork, bump synced_base + fork tag, then bump marketplace ref)

== carried upstreams (registry + installed marketplaces) ==
  mkt:ui-ux-pro-max-skill: BEHIND   (nextlevelbuilder/ui-ux-pro-max-skill upstream is 1 commit(s) ahead — 7246805 -> 6166631)  [mkt-manual]
  mkt:openai-codex: CURRENT  (openai/codex-plugin-cc @ db52e28)  [mkt-auto]

== pinned tools and packages (npm/bun deps, pre-commit revs, actions, oxlint) ==
  npm:@types/node 26.6.4 (marketplace/plugins/claude-hud): VENDORED (upstream-owned pin; follows upstream — bump via /fork-resync, upstream advance watched by upstreams.json)
  gh:gitleaks/gitleaks v8.30.1 (.github/workflows/ci.yml, .pre-commit-config.yaml): CURRENT  (latest v8.30.1)
  npm:react 19.3.0 (scripts/config-ui/agui-web): BEHIND   (latest 19.3.1 — bump)

DRIFT DETECTED — see the BEHIND and DRIFT rows above.
RPT
out="$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="" bash "$SCRIPT" 2 "$mixed" 2>&1)"
b="$(body_of "$out")"
has '^### Needs update (4)' "$b" "mixed: body has 'Needs update (4)'"
has '^| taste-skill-core | upstream pin | a60a36d | f624f37 | bump the marketplace.json sha pin to f624f37 |' "$b" "mixed: plain sha-pin row is an upstream pin with the sha-bump action"
has '^| impeccable | skill fork | skill-v4.5.2 | skill-v4.6.0 | /fork-resync impeccable |' "$b" "mixed: real skill-fork row keeps /fork-resync"
has '^| mkt:ui-ux-pro-max-skill | carried tool | 7246805 | 6166631 | station tool: VM-first upgrade |' "$b" "mixed: carried-tool row"
has '^| npm:react | npm package | 19.3.0 | 19.3.1 | bump scripts/config-ui/agui-web to 19.3.1 plus synced_base in scripts/upstreams.json |' "$b" "mixed: npm row with exact action"
has 'no action unless upstream advances' "$b" "mixed: VENDORED group labelled"
has '^- npm:@types/node 26.6.4' "$b" "mixed: VENDORED row listed in its group"
has '<details>' "$b" "mixed: CURRENT rows collapsed in <details>"
has 'claude-obsidian: CURRENT' "$b" "mixed: CURRENT row kept inside the details block"
first="$(grep -n 'Needs update' <<<"$b" | head -1 | cut -d: -f1)"; det="$(grep -n '<details>' <<<"$b" | head -1 | cut -d: -f1)"
if [ -n "$first" ] && [ -n "$det" ] && [ "$first" -lt "$det" ]; then ok "mixed: table precedes the details block"; else bad "mixed: table must precede details ($first / $det)"; fi
has 'fork-drift-behind: impeccable,mkt:ui-ux-pro-max-skill,npm:react,taste-skill-core' "$b" "mixed: machine marker lists BEHIND names (sorted)"

only="$(mktemp)" || exit 1; printf '== x ==\n  graphify: BEHIND   (a/b upstream is 1 commit(s) ahead — pin aaaaaaa -> bbbbbbb)\n\nDRIFT DETECTED\n' >"$only"
b="$(body_of "$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="" bash "$SCRIPT" 2 "$only" 2>&1)")"
has '^### Needs update (1)' "$b" "behind-only: 'Needs update (1)'"
hasnt 'no action unless upstream advances' "$b" "behind-only: no VENDORED group"

ven="$(mktemp)" || exit 1; printf '== x ==\n  npm:c8 11.0.0 (marketplace/plugins/claude-hud): VENDORED (upstream-owned pin; follows upstream)\n' >"$ven"
b="$(body_of "$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="" bash "$SCRIPT" 2 "$ven" 2>&1)")"
has '^### Needs update (0)' "$b" "vendored-only: 'Needs update (0)'"
has 'no action unless upstream advances' "$b" "vendored-only: VENDORED group present"

out="$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="42" bash "$SCRIPT" 0 "$ven" 2>&1)"
has 'DRY: gh issue close 42' "$out" "nothing-behind: issue closes"

old='<!-- fork-drift-behind: npm:react,old-item -->'
out="$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="42" DRY_RUN_OLD_BODY="$old" bash "$SCRIPT" 2 "$mixed" 2>&1)"
has 'Still drifting: 4 items (+impeccable, mkt:ui-ux-pro-max-skill, taste-skill-core; -old-item since last run)' "$out" "comment: count + added/cleared delta"
out="$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="42" DRY_RUN_OLD_BODY="<!-- fork-drift-behind: impeccable,mkt:ui-ux-pro-max-skill,npm:react,taste-skill-core -->" bash "$SCRIPT" 2 "$mixed" 2>&1)"
has 'Still drifting: 4 items (no change since last run)' "$out" "comment: unchanged set"
rm -f "$mixed" "$only" "$ven"

fakebin="$(mktemp -d)" || exit 1
glog="$fakebin/calls.log"
cat >"$fakebin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALL_LOG"
case "$1 $2" in
  "issue list") echo 42 ;;
  "issue view") echo '<!-- fork-drift-behind: old-item -->' ;;
esac
exit 0
GH
chmod +x "$fakebin/gh"
GH_CALL_LOG="$glog" PATH="$fakebin:$PATH" bash "$SCRIPT" 2 "$REP" >/dev/null 2>&1
view_n="$(grep -n '^issue view' "$glog" | head -1 | cut -d: -f1)"; edit_n="$(grep -n '^issue edit' "$glog" | head -1 | cut -d: -f1)"
if [ -n "$view_n" ] && [ -n "$edit_n" ] && [ "$view_n" -lt "$edit_n" ]; then ok "previous body read before the edit"; else bad "issue view ($view_n) must precede issue edit ($edit_n)"; fi
rm -rf "$fakebin"

fakebin="$(mktemp -d)" || exit 1
glog="$fakebin/calls.log"
cat >"$fakebin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALL_LOG"
case "$1 $2" in
  "issue list") echo 42 ;;
  "issue view") exit 1 ;;
esac
exit 0
GH
chmod +x "$fakebin/gh"
GH_CALL_LOG="$glog" PATH="$fakebin:$PATH" bash "$SCRIPT" 2 "$REP" >/dev/null 2>&1
if grep -q 'change since last run unavailable' < <(grep '^issue comment' "$glog"); then ok "failed body read reports unavailable history"; else bad "failed body read must say history unavailable: $(grep '^issue comment' "$glog")"; fi
rm -rf "$fakebin"

forks="$(mktemp "${TMPDIR:-/tmp}/fork-drift-report.XXXXXX")" || exit 1
cat > "$forks" <<'RPT'
== fork branches (upstream default-branch comparison) ==
  yotamleo/fast@main: BEHIND   (fork-behind upstream=owner/fast@main behind=5 ahead=0 action=gh repo sync yotamleo/fast --branch main)
  yotamleo/carried@himmel/pin: BEHIND   (fork-behind upstream=owner/carried@main behind=3 ahead=2 action=/fork-resync)
  yotamleo/renamed@main: BEHIND   (fork-behind upstream=owner/renamed@trunk behind=6 ahead=0 action=/fork-resync)
  yotamleo/held@main: HELD (reviewed compatibility hold)
RPT
b="$(body_of "$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="" bash "$SCRIPT" 2 "$forks" 2>&1)")"
has '^| yotamleo/fast@main | fork-behind | behind=5 ahead=0 | owner/fast@main | use-upstream owner/fast (no carried commits: point pins and installs at upstream, no sync) |' "$b" "fork-behind: zero carried commits says use-upstream"
has '^| yotamleo/carried@himmel/pin | fork-behind | behind=3 ahead=2 | owner/carried@main | auto-sync: bash scripts/upstreams/resync-fork.sh --sync yotamleo/carried |' "$b" "fork-behind: carried commits auto-sync and keep both counts"
has '^| yotamleo/renamed@main | fork-behind | behind=6 ahead=0 | owner/renamed@trunk | use-upstream owner/renamed (no carried commits: point pins and installs at upstream, no sync) |' "$b" "fork-behind: differing branch names with zero carried commits still say use-upstream"
hasnt 'gh repo sync' "$b" "fork-behind: no row asks for a hand sync"
has '^### Needs update (3)' "$b" "fork-behind: held row is not actionable"
rm -f "$forks"
real="$(mktemp "${TMPDIR:-/tmp}/fork-drift-real.XXXXXX")" || exit 1
printf '== fork branches (upstream default-branch comparison) ==\n  yotamleo-org/graphify@himmel-main: BEHIND   (fork-behind upstream=Graphify-Labs/graphify@v8 behind=162 ahead=5 action=/fork-resync)\n' > "$real"
b="$(body_of "$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="" bash "$SCRIPT" 2 "$real" 2>&1)")"
has '^| yotamleo-org/graphify@himmel-main | fork-behind | behind=162 ahead=5 | Graphify-Labs/graphify@v8 | auto-sync: bash scripts/upstreams/resync-fork.sh --sync yotamleo-org/graphify |' "$b" "fork-behind: real graphify row auto-syncs"
rm -f "$real"
two="$(mktemp "${TMPDIR:-/tmp}/fork-drift-two.XXXXXX")" || exit 1
cat > "$two" <<'RPT'
== fork branches (upstream default-branch comparison) ==
  yotamleo-org/graphify@himmel-main: BEHIND   (fork-behind upstream=Graphify-Labs/graphify@v8 behind=212 ahead=5 action=/fork-resync)
  yotamleo-org/graphify@v8: BEHIND   (fork-behind upstream=Graphify-Labs/graphify@v8 behind=177 ahead=0 action=gh repo sync yotamleo-org/graphify --branch v8)
  yotamleo/current@main: CURRENT  (fork-behind upstream=owner/current@trunk behind=0 ahead=4)
  yotamleo/current@dev: BEHIND   (fork-behind upstream=owner/current@trunk behind=2 ahead=0 action=gh repo sync yotamleo/current --branch dev)
  yotamleo-org/effective-html@himmel-main: HELD (env-literal-ok: fork identity registry; pinned by marketplace.json at e4b08eb as the carrier of upstream plannotator/effective-html#31 (next 16.4.1); re-pin to upstream once #31 merges)
  yotamleo-org/effective-html@main: BEHIND   (fork-behind upstream=plannotator/effective-html@main behind=2 ahead=0 action=gh repo sync yotamleo-org/effective-html --branch main)
RPT
b="$(body_of "$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="" bash "$SCRIPT" 2 "$two" 2>&1)")"
has '^| yotamleo-org/graphify@v8 | fork-behind | behind=177 ahead=0 | Graphify-Labs/graphify@v8 | auto-sync: bash scripts/upstreams/resync-fork.sh --sync yotamleo-org/graphify |' "$b" "fork-behind: default branch of a carried fork auto-syncs, never use-upstream"
has '^| yotamleo/current@dev | fork-behind | behind=2 ahead=0 | owner/current@trunk | auto-sync: bash scripts/upstreams/resync-fork.sh --sync yotamleo/current |' "$b" "fork-behind: a current carried branch still marks its fork carried"
has '^| yotamleo-org/effective-html@main | fork-behind | behind=2 ahead=0 | plannotator/effective-html@main | none: another branch of yotamleo-org/effective-html is HELD, so no sync and no use-upstream until the hold lifts |' "$b" "fork-behind: a held branch keeps its fork, never use-upstream or a sync"
rm -f "$two"

words="$(mktemp "${two%/*}/fork-drift-words.XXXXXX")" || exit 1
cat > "$words" <<'RPT'
== model wording (registry ids and prompting guides) ==
  claude-opus-9-9: DRIFT    (new model id in scripts/lanes/lanes.json; family opus; 2 wording sites to re-check)
      - site-one docs/a.md
      - site-two docs/b.md
  openai-models: ? page not fetched (https://example.invalid/models.md) — UNCHECKED
RPT
b="$(body_of "$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="" bash "$SCRIPT" 2 "$words" 2>&1)")"
has '^### Wording sites to re-check' "$b" "wording: has its own section"
has 'claude-opus-9-9: DRIFT' "$b" "wording: the finding is in the body"
has '  - site-two docs/b.md' "$b" "wording: every listed site is in the body"
has 'openai-models: ? page not fetched' "$b" "wording: an unfetched page is shown as unchecked"
has 'fork-drift-behind: model-wording:claude-opus-9-9' "$b" "wording: the finding is in the machine marker"
has '^### Needs update (0)' "$b" "wording: no pin row is added"
has 'For a wording finding, re-check the listed sites' "$b" "wording: the closing line says what to do with a finding"

verdicts="$(mktemp "${two%/*}/fork-drift-verdicts.XXXXXX")" || exit 1
printf '== fork branches (upstream default-branch comparison) ==\n  o/a@main: RETIRE   (upstream pull request u/a#1 is merged)\n  o/b@main: ARCHIVE IT (role dormant)\n  o/c: UNREGISTERED (no row)\n  o/d@main: HOLD INCOMPLETE (no hold-owner)\n  o/e: GONE     (GitHub has no such repository)\n' > "$verdicts"
b="$(body_of "$(DRY_RUN=1 DRY_RUN_OPEN_ISSUE="" bash "$SCRIPT" 2 "$verdicts" 2>&1)")"
has '^### Needs update (5)' "$b" "verdicts: each fork finding is a row"
has 'o/a@main | fork: RETIRE | - | - | upstream pull request u/a#1 is merged' "$b" "verdicts: retire row carries its reason"
has 'fork-drift-behind: o/a@main,o/b@main,o/c,o/d@main,o/e' "$b" "verdicts: findings are in the machine marker"
rm -f "$verdicts"

live="$(mktemp -d "${two%/*}/fork-drift-live.XXXXXX")" || exit 1
cat > "$live/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
case "$1 $2" in
  'issue list') echo 77 ;;
  'issue view') echo '<!-- fork-drift-behind: npm:react -->' ;;
esac
GH
chmod +x "$live/gh"
out="$(PATH="$live:$PATH" GH_CALLS="$live/calls" DRY_RUN=1 DRY_RUN_LOOKUP=live bash "$SCRIPT" 2 "$words" 2>&1)"
has '^DRY: gh issue edit 77 ' "$out" "live dry run: names the issue that is really open"
grep -Evq '^issue (list|view) ' "$live/calls"; other=$?
if [ ! -s "$live/calls" ] || [ "$other" -gt 1 ]; then bad "live dry run: no readable call log"
elif [ "$other" -eq 0 ]; then bad "live dry run: called gh to change something: $(cat "$live/calls")"; else ok "live dry run: only reads from GitHub"; fi
rm -rf "$words" "$live"

rm -f "$REP"
echo ""
if [ "$fails" -ne 0 ]; then echo "$fails check(s) failed."; exit 1; fi
echo "all checks passed."
