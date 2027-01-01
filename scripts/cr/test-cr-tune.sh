#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C intentional in check() and final assert
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$(cd "$HERE/../.." && pwd)"; SCRIPT="$REPO/scripts/handover/cr-tune.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fails=0

check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { grepq "$2" -F "$3" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }
not_contains() { grepq "$2" -F "$3" && { echo "FAIL - $1: output must NOT contain [$3]"; fails=$((fails+1)); } || echo "ok - $1"; }

{
  echo '{"kind":"finding","ts":"2026-07-01T10:00:00Z","branch":"b1","head":"aaaa111","model":"modelA","finding_id":"modelA-1","severity":"imp","file":"scripts/foo.sh","line":10,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-07-01T10:01:00Z","branch":"b1","head":"aaaa111","model":"modelA","finding_id":"modelA-2","severity":"imp","file":"scripts/foo.sh","line":20,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-07-01T10:02:00Z","branch":"b1","head":"aaaa111","model":"modelA","finding_id":"modelA-3","severity":"crit","file":"scripts/bar.sh","line":5,"verdict":"disproved"}'
  echo '{"kind":"finding","ts":"2026-07-02T10:00:00Z","branch":"b2","head":"bbbb222","model":"modelB","finding_id":"modelB-1","severity":"crit","file":"scripts/test-foo.sh","line":1,"verdict":"disproved"}'
  echo '{"kind":"finding","ts":"2026-07-02T10:01:00Z","branch":"b2","head":"bbbb222","model":"modelB","finding_id":"modelB-2","severity":"crit","file":"scripts/test-bar.sh","line":2,"verdict":"disproved"}'
  echo '{"kind":"finding","ts":"2026-07-02T10:02:00Z","branch":"b2","head":"bbbb222","model":"modelB","finding_id":"modelB-3","severity":"crit","file":"scripts/test-baz.sh","line":3,"verdict":"disproved"}'
  echo '{"kind":"finding","ts":"2026-07-03T10:00:00Z","branch":"b3","head":"cccc333","model":"modelB","finding_id":"modelB-r2-1","severity":"imp","file":"scripts/check-ci.sh","line":9,"verdict":"disproved"}'
  echo '{"kind":"finding","ts":"2026-07-03T10:01:00Z","branch":"b3","head":"cccc333","model":"modelA","finding_id":"modelA-4","severity":"sug","file":"docs/x.md","line":1,"verdict":"unaddressed"}'
  echo '{"kind":"avail","ts":"2026-07-01T10:00:00Z","branch":"b1","head":"aaaa111","model":"modelA","status":"ok"}'
  echo '{"kind":"avail","ts":"2026-07-02T10:00:00Z","branch":"b2","head":"bbbb222","model":"modelA","status":"unavailable"}'
  echo '{"kind":"avail","ts":"2026-07-02T10:00:01Z","branch":"b2","head":"bbbb222","model":"modelB","status":"ok"}'
  echo '{"kind":"finding","ts":"2026-07-01T10:03:00Z","branch":"b1","head":"aaaa111","model":"modelC","finding_id":"modelC-1","severity":"imp","file":"scripts/qux.sh","line":7,"verdict":"n"}'
  echo '{"kind":"finding","ts":"2026-07-01T10:04:00Z","branch":"b1","head":"aaaa111","model":"modelC","finding_id":"modelC-r10-1","severity":"imp","file":"scripts/qux.sh","line":8,"verdict":"agreed"}'
  echo '{"kind":"usage","ts":"2026-07-01T10:00:00Z","model":"modelA","est_tokens":123}'
  echo 'not-json-garbage-line'
} > "$tmp/ledger.jsonl"

out="$(CR_LEDGER="$tmp/ledger.jsonl" bash "$SCRIPT" 2>&1)"
rc=$?

contains "modelA row present" "$out" "modelA"
contains "modelA n=4" "$out" "modelA: n=4"
contains "modelA agreed=2" "$out" "agreed=2"
contains "modelA disproved=1" "$out" "disproved=1"
contains "modelA unaddressed=1" "$out" "unaddressed=1"
contains "modelA avail 1/2" "$out" "avail=1/2"

contains "modelB row present" "$out" "modelB"
contains "modelB n=4" "$out" "modelB: n=4"
contains "modelB disproved=4" "$out" "disproved=4"
contains "modelB disproved 100%" "$out" "disproved=4 (100%)"

contains "severity calibration section present" "$out" "== severity calibration flags"
contains "modelB crit flag present" "$out" "modelB crit:"
contains "modelB crit 3/3 disproved" "$out" "3/3 disproved (100%)"

not_contains "modelA crit not flagged" "$out" "modelA crit:"

check "exit code 0" "$rc" "0"

contains "clusters section present" "$out" "== disproved clusters"
contains "modelB test-fixture cluster n=3" "$out" "modelB test-fixture: 3 disproved"
contains "modelB test-fixture citation test-foo.sh:1" "$out" "scripts/test-foo.sh:1"
contains "modelB test-fixture citation test-bar.sh:2" "$out" "scripts/test-bar.sh:2"
contains "modelB test-fixture citation test-baz.sh:3" "$out" "scripts/test-baz.sh:3"

not_contains "modelA cluster not present (below MIN_CITE)" "$out" "modelA scripts:"

contains "re-litigation section present" "$out" "== re-litigation signals"
contains "modelB re-litigation 1 round-marker, 1 disproved" "$out" "modelB: 1 round-marker findings, 1 disproved"
contains "modelB re-litigation citation modelB-r2-1" "$out" "modelB-r2-1"

out_mincite1="$(CR_LEDGER="$tmp/ledger.jsonl" bash "$SCRIPT" --min-cite 1 2>&1)"
contains "--min-cite 1: modelA scripts cluster n=1" "$out_mincite1" "modelA scripts: 1 disproved"

CR_LEDGER="$tmp/ledger.jsonl" bash "$SCRIPT" --json | node -e 'const j=JSON.parse(require("fs").readFileSync(0,"utf8")); if(!(j.models.length&&j.calibration.length&&j.clusters.length&&j.relitigation.length)) process.exit(1)'
rc_json=$?
check "--json completeness (all four arrays populated)" "$rc_json" "0"

: > "$tmp/empty.jsonl"
out_empty="$(CR_LEDGER="$tmp/empty.jsonl" bash "$SCRIPT" 2>&1)"
rc_empty=$?
contains "empty ledger message" "$out_empty" "no critic scores recorded yet"
check "empty ledger rc=0" "$rc_empty" "0"

CR_LEDGER="$tmp/ledger.jsonl" bash "$SCRIPT" --bogus >/dev/null 2>&1
rc_bogus=$?
check "--bogus rc=2" "$rc_bogus" "2"

CR_LEDGER="$tmp/ledger.jsonl" bash "$SCRIPT" --window >/dev/null 2>&1
rc_window_missing=$?
check "--window (missing arg) rc=2" "$rc_window_missing" "2"

out_window1="$(CR_LEDGER="$tmp/ledger.jsonl" bash "$SCRIPT" --window 1 2>&1)"
contains "--window 1: modelA n=1" "$out_window1" "modelA: n=1"
contains "--window 1: modelB n=1" "$out_window1" "modelB: n=1"

contains "verdict whitelist: bogus verdict counts in n only" "$out" "modelC: n=2 agreed=1 (50%) disproved=0 (0%) conflict=0 unaddressed=0"

contains "-r10- round marker detected" "$out" "modelC: 1 round-marker findings, 0 disproved"
contains "-r10- citation present" "$out" "modelC-r10-1"

CR_LEDGER="$tmp/ledger.jsonl" bash "$SCRIPT" --window abc >/dev/null 2>&1
rc_window_abc=$?
check "--window abc rc=2" "$rc_window_abc" "2"

CR_LEDGER="$tmp/ledger.jsonl" bash "$SCRIPT" --min-cite -1 >/dev/null 2>&1
rc_mincite_neg=$?
check "--min-cite -1 rc=2" "$rc_mincite_neg" "2"

if command -v zstd >/dev/null 2>&1; then
  arch_dir="$tmp/arch-tune"; mkdir -p "$arch_dir"
  arch_l="$arch_dir/cr-critic-scores.jsonl"
  arch_dup='{"kind":"finding","ts":"2026-12-01T10:00:00Z","branch":"ba","head":"aaaa999","model":"archTune","finding_id":"at-1","severity":"crit","file":"scripts/test-a.sh","line":1,"verdict":"disproved"}'
  {
    printf '%s\n' "$arch_dup"
    printf '{"kind":"finding","ts":"2026-12-01T10:01:00Z","branch":"ba","head":"aaaa999","model":"archTune","finding_id":"at-2","severity":"crit","file":"scripts/test-b.sh","line":2,"verdict":"disproved"}\n'
    printf '{"kind":"finding","ts":"2026-12-01T10:02:00Z","branch":"ba","head":"aaaa999","model":"archTune","finding_id":"at-3","severity":"crit","file":"scripts/test-c.sh","line":3,"verdict":"disproved"}\n'
  } | zstd -cq > "$arch_dir/cr-critic-scores.2026-12-10.jsonl.zst"
  {
    printf '%s\n' "$arch_dup"
    printf '{"kind":"finding","ts":"2026-12-12T10:00:00Z","branch":"bl","head":"bbbb999","model":"liveTune","finding_id":"lt-1","severity":"imp","file":"scripts/x.sh","line":5,"verdict":"agreed"}\n'
  } > "$arch_l"
  out_arch="$(CR_LEDGER="$arch_l" bash "$SCRIPT" 2>&1)"
  contains "archive: archTune n=3 disproved=3 (deduped)" "$out_arch" "archTune: n=3 agreed=0 (0%) disproved=3 (100%)"
  contains "archive: liveTune n=1 agreed=1" "$out_arch" "liveTune: n=1 agreed=1 (100%)"
  contains "archive: archTune calibration flag" "$out_arch" "archTune crit: 3/3 disproved (100%)"
  rm -f "$arch_l"
  out_arch_only="$(CR_LEDGER="$arch_l" bash "$SCRIPT" 2>&1)"
  contains "archive-only: archTune still mined when live file is absent" "$out_arch_only" "archTune: n=3 agreed=0 (0%) disproved=3 (100%)"
  mkdir -p "$tmp/sym-real/sub/dir" "$tmp/sym-real/sub/store"
  cp "$arch_dir/cr-critic-scores.2026-12-10.jsonl.zst" "$tmp/sym-real/sub/store/"
  ln -s "$tmp/sym-real/sub/dir" "$tmp/sym-dir-link"
  ln -s "sym-dir-link/../store/cr-critic-scores.jsonl" "$tmp/hop1.jsonl"
  out_sym="$(CR_LEDGER="$tmp/hop1.jsonl" bash "$SCRIPT" 2>&1)"
  contains "archive: dangling symlink traversing symlinked dir before .. resolves sibling archives" "$out_sym" "archTune: n=3 agreed=0 (0%) disproved=3 (100%)"
  if [ "$(id -u)" -ne 0 ]; then
    mkdir -p "$tmp/no-list-dir"
    chmod 000 "$tmp/no-list-dir"
    CR_LEDGER="$tmp/no-list-dir/cr-critic-scores.jsonl" bash "$SCRIPT" >/dev/null 2>&1; perm_rc=$?
    chmod 755 "$tmp/no-list-dir"
    check "archive: unreadable ledger directory fails closed with exit 2" "$perm_rc" "2"
  fi
  mkdir -p "$tmp/empty-arch"
  : | zstd -cq > "$tmp/empty-arch/cr-critic-scores.2026-12-10.jsonl.zst"; zrc=$?
  check "archive: empty .jsonl.zst fixture created cleanly" "$zrc" "0"
  CR_LEDGER="$tmp/empty-arch/cr-critic-scores.jsonl" bash "$SCRIPT" >/dev/null 2>&1
  check "archive: empty .jsonl.zst fails closed with exit 2" "$?" "2"
  printf 'bad-zstd' > "$arch_dir/cr-critic-scores.2026-12-11.jsonl.zst"
  CR_LEDGER="$arch_l" bash "$SCRIPT" >/dev/null 2>&1
  check "archive: corrupt .jsonl.zst fails closed with exit 2" "$?" "2"
fi

place() { CR_LEDGER="$tmp/ledger.jsonl" bash "$@" 2>&1; echo "rc=$?"; }
check "the old place prints the same report" "$(place "$HERE/cr-tune.sh")" "$(place "$SCRIPT")"
contains "the old place prints a report" "$(place "$HERE/cr-tune.sh")" "modelA: n=4"
check "the old place refuses an unknown option" "$(place "$HERE/cr-tune.sh" --bogus)" $'cr-tune.sh: unknown option --bogus\nrc=2'

git init -q "$tmp/here" && git init -q "$tmp/other" || exit 1
cp "$tmp/ledger.jsonl" "$tmp/here/.git/cr-critic-scores.jsonl" && sed 's/modelA/elsewhere/g' "$tmp/ledger.jsonl" > "$tmp/other/.git/cr-critic-scores.jsonl" || exit 1
for at in "$HERE/cr-tune.sh" "$SCRIPT"; do
  git_dir_out="$(cd "$tmp/here" && env -u CR_LEDGER GIT_DIR="$tmp/other/.git" bash "$at" 2>&1)"
  contains "a set GIT_DIR does not pick the ledger: ${at#"$REPO"/} reads the one it stands in" "$git_dir_out" "modelA: n=4"
  not_contains "${at#"$REPO"/} does not read the ledger of GIT_DIR" "$git_dir_out" "elsewhere"
done

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
