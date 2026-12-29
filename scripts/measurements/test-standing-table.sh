#!/usr/bin/env bash
# Promise: the standing test-history table keeps every red CI event across collects, sorts each by what happened next, lists later fix PRs near a cut test, and lists suites that went red on a worker's machine.
# Layer: single-script behaviour through the real CLI (scripts/measurements/standing-table.py) on recorded CI history; no stand-ins for the script itself.
# Nearest: scripts/ci/test-suite-ledger.sh covers writing the local ledger rows; it does not read them back as pre-push reds, and nothing else reads CI history.
# Seen failing: one rule broken at a time in standing-table.py, each turned a case red: the stickiness guard (S3), the failed-suites parser (S1, S2, S3, S6), the named-file match, the fix-title match and the after-the-cut date test (all S7).
# Deterministic: no fixed wait, no network, no wall clock (--now and fixed timestamps), scratch dirs under the himmel temp root, same result from a worktree or the main checkout.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/scripts/measurements/standing-table.py"
FX="$ROOT/scripts/measurements/standing-table-fixtures"
passes=0
fails=0
ok() { echo "ok - $1"; passes=$((passes + 1)); }
bad() { echo "FAIL - $1" >&2; [ $# -lt 2 ] || printf '    %s\n' "$2" >&2; fails=$((fails + 1)); }
grepq() { local text="$1"; shift; grep -q "$@" <<< "$text"; }
st() { python3 -I "$SCRIPT" "$@"; }

# shellcheck source=../lib/himmel-tmp.sh
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/himmel-tmp.sh" || { echo "FAIL - cannot load himmel-tmp.sh" >&2; exit 1; }
TMP="$(himmel_tmp_mkdir standing-table)" || { echo "FAIL - no disk temp root" >&2; exit 1; }
if [ -z "$TMP" ] || [ ! -d "$TMP" ]; then echo "FAIL - no temp dir" >&2; exit 1; fi
trap 'rm -rf "$TMP"' EXIT

must() { "$@" || { echo "FAIL - setup step failed: $*" >&2; exit 1; }; }
gitc() { git -C "$1" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "${@:2}"; }

n_out() { awk -v s="\"suite\": \"$2\"" -v o="\"outcome\": \"$3\"" 'index($0, s) && index($0, o) { n++ } END { print n + 0 }' "$1/events.jsonl"; }
cell() { awk -F'\t' -v s="$2" -v c="$3" '$1 == "suite" { for (i = 1; i <= NF; i++) if ($i == c) k = i } $1 == s { print $k }' "$1"; }

REPO="$TMP/repo"
mkdir -p "$REPO/scripts/foo" "$REPO/scripts/ci"
git init -q -b main "$REPO" || { echo "FAIL - git init failed" >&2; exit 1; }
for f in test-a test-c test-d test-e test-f; do printf '#!/usr/bin/env bash\nexit 0\n' > "$REPO/scripts/foo/$f.sh"; done
printf 'x\n' > "$REPO/scripts/foo/b.test.mjs"
printf 'scripts/foo/test-a.sh\tpr\tguard\n' > "$REPO/scripts/ci/suite-tiers.tsv"
printf 'scripts/foo/test-a.sh\t12\n' > "$REPO/scripts/ci/suite-durations.tsv"
must gitc "$REPO" add -A
must gitc "$REPO" commit -q -m init
HEAD_SHA=$(git -C "$REPO" rev-parse HEAD)
git -C "$REPO" branch feat/x || { echo "FAIL - fixture branch failed" >&2; exit 1; }

STATE="$TMP/state"
out=$(st collect --state "$STATE" --since 2026-12-01 --until 2026-12-02 --repo-dir "$REPO" --fixture "$FX" 2>&1); rc=$?
if [ "$rc" -eq 0 ] \
  && [ "$(n_out "$STATE" scripts/foo/test-a.sh catch-candidate)" = 1 ] \
  && [ "$(n_out "$STATE" scripts/foo/b.test.mjs test-only)" = 1 ] \
  && [ "$(n_out "$STATE" scripts/foo/test-c.sh rerun)" = 1 ] \
  && [ "$(n_out "$STATE" scripts/foo/test-d.sh no-next-push)" = 1 ] \
  && [ "$(n_out "$STATE" scripts/foo/test-e.sh flake)" = 1 ] \
  && grepq "$out" 'events_total=6 '; then
  ok "S1: one run per outcome is sorted; the non-suite lint job makes no event"
else
  bad "S1: rc=$rc" "$out"
fi

out=$(st collect --state "$STATE" --since 2026-12-02 --until 2026-12-03 --repo-dir "$REPO" --fixture "$FX" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$(n_out "$STATE" scripts/foo/test-d.sh catch-candidate)" = 1 ] \
  && [ "$(n_out "$STATE" scripts/foo/test-d.sh no-next-push)" = 0 ] && grepq "$out" 'events_total=6 '; then
  ok "S2: the second collect resolves the no-next-push event into a catch candidate"
else
  bad "S2: rc=$rc" "$out"
fi
cp "$STATE/events.jsonl" "$TMP/events.before"
out=$(st collect --state "$STATE" --since 2026-12-02 --until 2026-12-03 --repo-dir "$REPO" --fixture "$FX" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" 'events_new=0 ' && cmp -s "$TMP/events.before" "$STATE/events.jsonl"; then
  ok "S2: collecting the same window again changes nothing"
else
  bad "S2: repeat collect rc=$rc" "$out"
fi

cp -R "$STATE" "$TMP/state-s3"
python3 -I -c "
import json, sys
p = sys.argv[1] + '/meta.json'
m = json.load(open(p)); m['seen'].pop('7.1'); json.dump(m, open(p, 'w'))" "$TMP/state-s3"
out=$(st collect --state "$TMP/state-s3" --since 2026-12-02 --until 2026-12-02 --repo-dir "$REPO" --fixture "$FX" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" 'events_new=1 ' \
  && [ "$(n_out "$TMP/state-s3" scripts/foo/test-d.sh catch-candidate)" = 1 ] \
  && [ "$(n_out "$TMP/state-s3" scripts/foo/test-d.sh no-next-push)" = 0 ]; then
  ok "S3: a re-read with no next push in window keeps the resolved outcome"
else
  bad "S3: rc=$rc" "$out"
fi

mkdir -p "$TMP/fx-nolist"
sed 's/Failed suites:/Passed suites:/g' "$FX/history.json" > "$TMP/fx-nolist/history.json"
out=$(st collect --state "$TMP/state-s4" --since 2026-12-01 --until 2026-12-02 --repo-dir "$REPO" --fixture "$TMP/fx-nolist" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$(n_out "$TMP/state-s4" scripts/foo/test-a.sh catch-candidate)" = 0 ] \
  && [ "$(n_out "$TMP/state-s4" scripts/foo/test-a.sh no-next-push)" = 0 ] \
  && [ "$(n_out "$TMP/state-s4" '?' infra)" -ge 1 ]; then
  ok "S4: control: a log without the failed-suites block names no suite (infra), so S1 needs the parser"
else
  bad "S4: rc=$rc" "$out"
fi

cp -R "$STATE" "$TMP/state-s5"
out=$(st collect --state "$TMP/state-s5" --since 2026-12-10 --until 2026-12-11 --repo-dir "$REPO" --fixture "$FX" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'gap' && cmp -s "$STATE/events.jsonl" "$TMP/state-s5/events.jsonl"; then
  ok "S5: a --since past the recorded window is refused and writes nothing"
else
  bad "S5: rc=$rc" "$out"
fi
out=$(st collect --state "$TMP/state-s5" --since 2026-12-10 --until 2026-12-11 --repo-dir "$REPO" --fixture "$FX" --allow-gap 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" 'window=2026-12-01\.\.2026-12-11'; then
  ok "S5: --allow-gap accepts it and widens the window"
else
  bad "S5: --allow-gap rc=$rc" "$out"
fi

st collect --state "$TMP/state-s5b" --since 2026-12-10 --until 2026-12-11 --repo-dir "$REPO" --fixture "$FX" > /dev/null 2>&1; rc=$?
out=$(st collect --state "$TMP/state-s5b" --since 2026-12-01 --until 2026-12-02 --repo-dir "$REPO" --fixture "$FX" 2>&1); rc2=$?
if [ "$rc" -eq 0 ] && [ "$rc2" -eq 2 ] && grepq "$out" 'gap'; then
  ok "S5b: collecting days before the recorded window is refused"
else
  bad "S5b: rc=$rc rc2=$rc2" "$out"
fi

st collect --state "$TMP/state-s5c" --since 2026-12-01 --until 2026-12-02 --repo-dir "$REPO" --fixture "$FX" > /dev/null 2>&1; rc=$?
out=$(st collect --state "$TMP/state-s5c" --since 2026-12-03 --until 2026-12-03 --repo-dir "$REPO" --fixture "$FX" 2>&1); rc2=$?
if [ "$rc" -eq 0 ] && [ "$rc2" -eq 0 ] && [ "$(n_out "$TMP/state-s5c" scripts/foo/test-d.sh catch-candidate)" = 1 ] \
  && [ "$(n_out "$TMP/state-s5c" scripts/foo/test-d.sh no-next-push)" = 0 ]; then
  ok "S5c: an unresolved event is resolved by a later collect whose --since is past its day"
else
  bad "S5c: rc=$rc rc2=$rc2" "$out"
fi

out=$(st collect --state "$TMP/state-s5d" --since 2026-12-01 --until 2026-12-02 --fixture "$FX" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'repo-dir'; then
  ok "S5d: collect refuses to run without --repo-dir"
else
  bad "S5d: rc=$rc" "$out"
fi

mkdir -p "$TMP/fx-rerun"
python3 -I -c "
import json, sys
h = json.load(open(sys.argv[1]))
for r in h['runs']['pull_request']:
    if r['id'] == 5:
        r['attempt'] = 2
h['jobs']['5'][0]['attempt'] = 2
h['logs']['105'] = 'Failed suites:\n  scripts/foo/test-x.sh (rc=1)\nDisposition: red\n'
json.dump(h, open(sys.argv[2], 'w'))" "$FX/history.json" "$TMP/fx-rerun/history.json"
st collect --state "$TMP/state-s5e" --since 2026-12-01 --until 2026-12-02 --repo-dir "$REPO" --fixture "$FX" > /dev/null 2>&1; rc=$?
out=$(st collect --state "$TMP/state-s5e" --since 2026-12-01 --until 2026-12-02 --repo-dir "$REPO" --fixture "$TMP/fx-rerun" 2>&1); rc2=$?
if [ "$rc" -eq 0 ] && [ "$rc2" -eq 0 ] && grepq "$out" 'events_total=7 ' \
  && [ "$(n_out "$TMP/state-s5e" scripts/foo/test-x.sh rerun)" = 1 ]; then
  ok "S5e: attempt 2 of an already-read run is read again and its new red suite is recorded"
else
  bad "S5e: rc=$rc rc2=$rc2" "$out"
fi

LEDGER="$TMP/suite-runs.jsonl"
{
  printf '{"v":1,"ts":"2026-12-04T09:00:00Z","suite":"scripts/foo/test-a.sh","head":"%s","rc":1,"sec":3}\n' "$HEAD_SHA"
  printf '{"v":1,"ts":"2026-12-04T09:10:00Z","suite":"scripts/foo/test-a.sh","head":"%s","rc":0,"sec":3}\n' "$HEAD_SHA"
  printf '{"v":1,"ts":"2026-12-04T10:00:00Z","suite":"scripts/foo/test-f.sh","head":"%s","rc":3,"sec":1,"branch":"explicit-br"}\n' "$HEAD_SHA"
  printf '{"v":1,"ts":"2026-10-01T10:00:00Z","suite":"scripts/foo/test-g.sh","head":"%s","rc":1,"sec":1}\n' "$HEAD_SHA"
  printf 'not json\n'
} > "$LEDGER"
out=$(st local-reds --ledger "$LEDGER" --days 14 --now 2026-12-05T00:00:00Z --repo-dir "$REPO" 2>&1); rc=$?
row_a=$(grep 'test-a.sh' <<< "$out"); row_f=$(grep 'test-f.sh' <<< "$out")
if [ "$rc" -eq 0 ] \
  && grepq "$row_a" "feat/x	2026-12-04T09:10:00Z	green-after" \
  && grepq "$row_f" "explicit-br	-	still-red" \
  && ! grepq "$out" 'test-g.sh' \
  && grepq "$out" '^# 2 red local runs in 14 days, 1 followed'; then
  ok "S8: red runs listed with branch; the later green run marks green-after; the old and the unparsable row are out"
else
  bad "S8: rc=$rc" "$out"
fi
out=$(st local-reds --ledger "$LEDGER" --days 14 --now 2026-12-05T00:00:00Z --repo-dir "$REPO" 2>&1 | grep -c 'green-after')
if [ "$out" = 1 ]; then ok "S8: control: only the suite that went green is green-after (test-f is not)"
else bad "S8: green-after rows=$out, want 1"; fi

TBL="$TMP/table.tsv"
out=$(st table --state "$STATE" --repo-dir "$REPO" --ledger "$LEDGER" --out "$TBL" 2>&1); rc=$?
if [ "$rc" -eq 0 ] \
  && grepq "$(head -1 "$TBL")" '^# recorded window 2026-12-01\.\.2026-12-03 (3 days)' \
  && [ "$(cell "$TBL" scripts/foo/test-a.sh catch_candidates)" = 1 ] \
  && [ "$(cell "$TBL" scripts/foo/test-a.sh always_green)" = no ] \
  && [ "$(cell "$TBL" scripts/foo/test-a.sh tier)" = pr ] \
  && [ "$(cell "$TBL" scripts/foo/test-a.sh seconds)" = 12 ] \
  && [ "$(cell "$TBL" scripts/foo/test-a.sh local_red_runs)" = 1 ] \
  && [ "$(cell "$TBL" scripts/foo/test-c.sh rerun)" = 1 ] \
  && [ "$(cell "$TBL" scripts/foo/test-c.sh always_green)" = yes ] \
  && [ "$(cell "$TBL" scripts/foo/test-c.sh tier)" = unlisted ] \
  && [ "$(cell "$TBL" scripts/foo/test-d.sh catch_candidates)" = 1 ] \
  && [ "$(cell "$TBL" scripts/foo/test-e.sh flake)" = 1 ] \
  && [ "$(cell "$TBL" scripts/foo/b.test.mjs test_only)" = 1 ] \
  && [ "$(cell "$TBL" scripts/foo/test-f.sh fail_events)" = 0 ] \
  && [ "$(cell "$TBL" scripts/foo/test-f.sh always_green)" = yes ] \
  && [ "$(cell "$TBL" scripts/foo/test-f.sh local_red_runs)" = 1 ]; then
  ok "S6: table has counts per outcome, tier, seconds, always_green and local red runs per suite"
else
  bad "S6: rc=$rc" "$out"
fi

RR="$TMP/regret-repo"
mkdir -p "$RR/scripts/foo" "$RR/scripts/bar"
git init -q -b main "$RR" || { echo "FAIL - git init failed" >&2; exit 1; }
printf 'echo a\n' > "$RR/scripts/foo/a.sh"
printf 'echo h\n' > "$RR/scripts/foo/helper.sh"
printf 'echo q\n' > "$RR/scripts/bar/q.sh"
printf '#!/usr/bin/env bash\nbash scripts/foo/a.sh\nsource helper.sh\n' > "$RR/scripts/foo/test-a.sh"
must gitc "$RR" add -A
must gitc "$RR" commit -q -m add
must gitc "$RR" rm -q scripts/foo/test-a.sh
must gitc "$RR" commit -q -m cut
CUT=$(git -C "$RR" rev-parse HEAD)
CUTS="$TMP/cuts.tsv"
{
  printf '# batch\tsuite\tcut_commit\tcut_date\tproduct_files\n'
  printf 'B3\tscripts/foo/test-a.sh\t%s\t2026-12-10T00:00:00Z\n' "$CUT"
  printf 'B4\tscripts/foo/test-z.sh\tcafe\t2026-12-10T00:00:00Z\tscripts/foo/z.sh\n'
} > "$CUTS"
out=$(st regret --cuts "$CUTS" --fixes "$FX/fixes.jsonl" --repo-dir "$RR" 2>&1); rc=$?
rows=$(grep -c '^B[0-9]	' <<< "$out")
if [ "$rc" -eq 0 ] && [ "$rows" = 2 ] \
  && grepq "$out" '^B3	scripts/foo/test-a.sh	200	.*	scripts/foo/a.sh	unread' \
  && grepq "$out" '^B3	scripts/foo/test-a.sh	205	.*	scripts/foo/helper.sh	unread' \
  && ! grepq "$out" '	20[1234]	' \
  && grepq "$out" '^# batch B3: 1 cuts, 1 with a later fix PR, 2 candidate rows' \
  && grepq "$out" '^# batch B4: 1 cuts, 0 with a later fix PR, 0 candidate rows'; then
  ok "S7: only fix PRs after the cut that touch a file the cut suite named are listed"
else
  bad "S7: rc=$rc rows=$rows" "$out"
fi
printf 'ACME-77\n' > "$TMP/bug-keys.txt"
out=$(st regret --cuts "$CUTS" --fixes "$FX/fixes.jsonl" --repo-dir "$RR" --bug-keys "$TMP/bug-keys.txt" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" '^B4	scripts/foo/test-z.sh	204	' && grepq "$out" '^# batch B4: 1 cuts, 1 with a later fix PR, 1 candidate rows'; then
  ok "S7: a PR naming a Bug ticket from --bug-keys is listed too"
else
  bad "S7: bug-keys rc=$rc" "$out"
fi

printf 'ACME-7\n' > "$TMP/bug-keys-short.txt"
out=$(st regret --cuts "$CUTS" --fixes "$FX/fixes.jsonl" --repo-dir "$RR" --bug-keys "$TMP/bug-keys-short.txt" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && ! grepq "$out" '	204	'; then
  ok "S7: control: bug key ACME-7 does not match a PR that names ACME-77"
else
  bad "S7: short bug key rc=$rc" "$out"
fi

cp -R "$STATE" "$TMP/state-s10"
cp "$TMP/state-s10/events.jsonl" "$TMP/events.s10"
held=$(python3 -I -c "
import fcntl, subprocess, sys
f = open(sys.argv[1] + '/.collect.lock', 'w')
fcntl.flock(f, fcntl.LOCK_EX)
p = subprocess.run(['python3', '-I', sys.argv[2], 'collect', '--state', sys.argv[1], '--since', '2026-12-02', '--until', '2026-12-03',
                    '--repo-dir', sys.argv[3], '--fixture', sys.argv[4]], capture_output=True, text=True)
print(p.returncode)
print(p.stdout + p.stderr)" "$TMP/state-s10" "$SCRIPT" "$REPO" "$FX")
if [ "$(head -1 <<< "$held")" = 3 ] && grepq "$held" 'locked' && cmp -s "$TMP/events.s10" "$TMP/state-s10/events.jsonl"; then
  ok "S10: a collect on a state another collect holds is refused (rc 3) and writes nothing"
else
  bad "S10: lock rc=$(head -1 <<< "$held")" "$held"
fi
cat > "$TMP/badlock.py" <<'PY'
import fcntl, sys
def bad(*a): raise OSError(9, "Bad file descriptor")
fcntl.flock = bad
import runpy
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
out=$(python3 -I "$TMP/badlock.py" "$SCRIPT" collect --state "$TMP/state-s10" --since 2026-12-02 --until 2026-12-03 --repo-dir "$REPO" --fixture "$FX" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'Bad file descriptor' && ! grepq "$out" 'locked by another'; then
  ok "S10: a lock call that fails is reported (rc 2), not read as another collect"
else
  bad "S10: failed lock call rc=$rc" "$out"
fi
out=$(st collect --state "$TMP/state-s10" --since 2026-12-02 --until 2026-12-03 --repo-dir "$REPO" --fixture "$FX" 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then ok "S10: control: the same collect runs once the lock is free"; else bad "S10: free-lock collect rc=$rc" "$out"; fi

out=$(st local-reds --ledger "$TMP/no-such-ledger.jsonl" --repo-dir "$REPO" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'no-such-ledger'; then
  ok "S10: a --ledger that does not exist is refused, not read as no red runs"
else
  bad "S10: missing ledger rc=$rc" "$out"
fi
out=$(st table --state "$STATE" --repo-dir "$REPO" --ledger "$TMP/no-such-ledger.jsonl" 2>&1); rc=$?
if [ "$rc" -eq 2 ]; then ok "S10: table refuses a missing --ledger too"; else bad "S10: table missing ledger rc=$rc" "$out"; fi
out=$(HIMMEL_SUITE_LEDGER="$TMP/no-such-ledger.jsonl" st local-reds --repo-dir "$REPO" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" '^# 0 red local runs'; then
  ok "S10: control: a missing default ledger is still no red runs"
else
  bad "S10: default ledger rc=$rc" "$out"
fi

mkdir -p "$TMP/state-bad"
printf 'not json\n' > "$TMP/state-bad/events.jsonl"
out=$(st table --state "$TMP/state-bad" --repo-dir "$REPO" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && ! grepq "$out" 'Traceback'; then
  ok "S10: a corrupt state file exits 2 with a message, not a traceback"
else
  bad "S10: corrupt state rc=$rc" "$out"
fi
printf 'B5\tscripts/foo/test-a.sh\tPENDING\tPENDING\tscripts/foo/a.sh\n' > "$TMP/pending-cuts.tsv"
out=$(st regret --cuts "$TMP/pending-cuts.tsv" --fixes "$FX/fixes.jsonl" --repo-dir "$RR" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'still holds PENDING' && ! grepq "$out" 'Traceback'; then
  ok "S10: a cuts row still holding PENDING is refused, not read as a cut that predates every fix"
else
  bad "S10: PENDING cuts rc=$rc" "$out"
fi
out=$(st regret --cuts "$TMP/no-such-cuts.tsv" --fixes "$FX/fixes.jsonl" --repo-dir "$RR" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && ! grepq "$out" 'Traceback'; then
  ok "S10: a --cuts file that does not exist exits 2 with a message"
else
  bad "S10: missing cuts rc=$rc" "$out"
fi

mkdir -p "$TMP/fx-late"
python3 -I -c "
import json, sys
h = json.load(open(sys.argv[1]))
h['runs']['pull_request'] = [r for r in h['runs']['pull_request'] if r['id'] != 8]
h['runs']['pull_request'].append(dict(id=10, attempt=1, branch='b103', sha='D1', pr=103, status='completed', conclusion='success',
                                      created='2026-12-03T09:00:00Z', updated='2026-12-03T09:20:00Z', event='pull_request'))
json.dump(h, open(sys.argv[2], 'w'))" "$FX/history.json" "$TMP/fx-late/history.json"
st collect --state "$TMP/state-late" --since 2026-12-01 --until 2026-12-02 --repo-dir "$REPO" --fixture "$TMP/fx-late" > /dev/null 2>&1; rc=$?
out=$(st collect --state "$TMP/state-late" --since 2026-12-03 --until 2026-12-03 --repo-dir "$REPO" --fixture "$TMP/fx-late" 2>&1); rc2=$?
if [ "$rc" -eq 0 ] && [ "$rc2" -eq 0 ] && [ "$(n_out "$TMP/state-late" scripts/foo/test-d.sh rerun)" = 1 ] \
  && [ "$(n_out "$TMP/state-late" scripts/foo/test-d.sh no-next-push)" = 0 ]; then
  ok "S10: a pending red whose head passes on a later day becomes a rerun"
else
  bad "S10: later-day rerun rc=$rc rc2=$rc2" "$out"
fi

WF="$ROOT/.github/workflows/standing-table-nightly.yml"
if [ -f "$WF" ] && grep -q '^  schedule:' "$WF" && grep -q '^  workflow_dispatch:' "$WF" && grep -q 'since_days' "$WF"; then
  ok "S9: the nightly workflow has a schedule and a workflow_dispatch with since_days"
else
  bad "S9: schedule/workflow_dispatch/since_days missing in $WF"
fi
if [ -f "$WF" ] && bash "$ROOT/scripts/ci/check-no-secrets.sh" "$WF" >/dev/null 2>&1 && ! grep -q 'secrets\.' "$WF"; then
  ok "S9: the nightly workflow interpolates no secret"
else
  bad "S9: secret use in the nightly workflow"
fi
if [ -f "$WF" ] && bash "$ROOT/scripts/ci/check-actions-pinned.sh" "$WF" >/dev/null 2>&1 \
  && [ "$(grep -c 'uses: .*@[0-9a-f]\{40\}' "$WF")" -ge 2 ]; then
  ok "S9: every action in the nightly workflow is pinned to a 40-hex SHA"
else
  bad "S9: unpinned or missing actions in the nightly workflow"
fi
if grep -qx 'standing-table-nightly' "$ROOT/scripts/ci/workflow-red-list.txt" && [ -r "$ROOT/.github/workflows/ci.yml" ] \
  && ! grep -q 'standing-table' "$ROOT/.github/workflows/ci.yml"; then
  ok "S9: the nightly workflow is on the red list and not in ci.yml"
else
  bad "S9: standing-table-nightly is missing from workflow-red-list.txt, or standing-table appears in ci.yml"
fi
if [ -f "$WF" ] && grep -q 'standing-table.py collect' "$WF" && grep -q 'standing-table.py table' "$WF" \
  && grep -q 'upload-artifact@' "$WF" && ! grep -qE 'git (commit|push)' "$WF"; then
  ok "S9: the nightly workflow runs collect then table, uploads an artifact and commits nothing"
else
  bad "S9: collect/table/upload missing, or the workflow commits"
fi
s9_rc=0
s9_out=$(python3 - "$WF" <<'PY'
import json, re, subprocess, sys, yaml

def emit(good, msg):
    print(("ok " if good else "bad ") + msg)

wf = yaml.safe_load(open(sys.argv[1]))
job = wf["jobs"]["standing-table"]
steps = job["steps"]
want = {"actions": "read", "contents": "read"}
norm = lambda d: {str(k): str(v) for k, v in (d or {}).items()}
perms_ok = norm(wf.get("permissions")) == want and ("permissions" not in job or norm(job["permissions"]) == want)
emit(perms_ok, "S9: the effective permissions, top-level and job-level, are exactly actions: read and contents: read")
checkout = next(x for x in steps if str(x.get("uses", "")).startswith("actions/checkout@"))
emit(checkout.get("with", {}).get("persist-credentials") is False, "S9: the checkout step sets persist-credentials: false as an active setting")
lookup = next(x for x in steps if "actions/artifacts" in str(x.get("run", "")))
run = "\n".join(l for l in lookup["run"].splitlines() if not l.lstrip().startswith("#"))
needles = ["gh api --paginate --slurp", '.workflow_run.head_branch == "main"',
           ".workflow_run.head_repository_id == .workflow_run.repository_id",
           ".workflow_run.repository_id != null", ".expired == false", "sort_by(.created_at) | last"]
emit(all(n in run for n in needles) and lookup.get("shell") == "bash",
     "S9: the executed lookup paginates and keeps the main, same-repo, unexpired, created_at-last filter under pipefail")
m = re.search(r"jq -r '([^']*)'", run)
def art(i, ts, branch="main", head=1, repo=1, expired=False):
    return {"expired": expired, "created_at": ts,
            "workflow_run": {"id": i, "head_branch": branch, "head_repository_id": head, "repository_id": repo}}
pages = [{"artifacts": [art(1, "2026-01-01T00:00:00Z"), art(2, "2026-01-09T00:00:00Z", branch="feat"),
                        art(3, "2026-01-08T00:00:00Z", head=2), art(4, "2026-01-07T00:00:00Z", expired=True)]},
         {"artifacts": [art(5, "2026-01-05T00:00:00Z"), art(6, "2026-01-06T00:00:00Z", head=None, repo=None),
                        art(7, "2026-01-03T00:00:00Z")]}]
got = None
if m:
    try:
        r = subprocess.run(["jq", "-r", m.group(1)], input=json.dumps(pages), capture_output=True, text=True)
        got = r.stdout.strip() if r.returncode == 0 else None
        if r.returncode != 0:
            print("jq exited %d: %s" % (r.returncode, r.stderr.strip()), file=sys.stderr)
    except OSError as e:
        got = None
        print("jq could not run: %s" % e, file=sys.stderr)
emit(got == "5", "S9: the lookup picks the newest eligible artifact across pages and skips feature, fork, expired and null-repo ones")
upload = next(x for x in steps if str(x.get("uses", "")).startswith("actions/upload-artifact@"))
emit(upload.get("with", {}).get("overwrite") in (True, "true"), "S9: the upload step sets overwrite: true as an active setting")
PY
) || s9_rc=$?
while read -r l; do
  case "$l" in ok\ *) ok "${l#ok }" ;; *) bad "${l#bad }" ;; esac
done <<< "$s9_out"
if [ "$s9_rc" -ne 0 ] || [ "$(printf '%s\n' "$s9_out" | grep -c '^\(ok\|bad\) ')" -ne 5 ]; then
  bad "S9: the structured workflow checks did not all run (rc=$s9_rc; python3 with yaml and jq are required)"
fi

STUB="$TMP/stub"
mkdir -p "$STUB/bin"
cat > "$STUB/bin/gh" <<'SH'
#!/usr/bin/env bash
ep="${*: -1}"
run() { printf '{"id":%s,"run_attempt":1,"head_branch":"b%s","head_sha":"S%s","pull_requests":[{"number":%s}],"status":"completed","conclusion":"failure","created_at":"2026-12-01T%s:00:00Z","updated_at":"2026-12-01T%s:30:00Z","event":"pull_request"}' "$1" "${3:-$1}" "$1" "${3:-$1}" "$2" "$2"; }
case "$ep" in
  */workflows/ci.yml/runs*event=pull_request\&created=2026-12-01T*)
    if [ -f "$STUB_DIR/later-12" ]; then
      printf '{"total_count":3,"workflow_runs":[%s,%s,%s]}' "$(run 11 10)" "$(run 12 11)" "$(run 13 12 12)"
    else
      printf '{"total_count":2,"workflow_runs":[%s,%s]}' "$(run 11 10)" "$(run 12 11)"
    fi ;;
  */workflows/ci.yml/runs*) printf '{"total_count":0,"workflow_runs":[]}' ;;
  */compare/*) printf '{"files":[]}' ;;
  */jobs\?*)
    id=${ep#*actions/runs/}; id=${id%%/*}
    size=${ep#*per_page=}; size=${size%%&*}
    left=0
    [ ! -f "$STUB_DIR/502-$id" ] || left=$(cat "$STUB_DIR/502-$id")
    [ ! -f "$STUB_DIR/hang-$id" ] || exec sleep 30
    if [ -f "$STUB_DIR/drop-$id" ]; then
      echo 'Get "https://api.github.com/x": read tcp: connection reset by peer' >&2
      exit 1
    fi
    if [ "$size" -gt 50 ] || [ "$left" -gt 0 ]; then
      [ "$left" -eq 0 ] || echo $((left - 1)) > "$STUB_DIR/502-$id"
      echo 'gh: Server Error (HTTP 502)' >&2
      exit 1
    fi
    printf '{"total_count":1,"jobs":[{"id":%s01,"name":"shell-unit-shard (ubuntu-latest, 1)","conclusion":"failure","run_attempt":1}]}' "$id" ;;
  */logs) printf 'Failed suites:\n  scripts/foo/test-a.sh (rc=1)\nDisposition: red\n' ;;
  */pulls/*/files*) printf '[]' ;;
  */pulls/*) printf '{"merged":false}' ;;
  *) echo "stub gh: unexpected $ep" >&2; exit 1 ;;
esac
SH
chmod +x "$STUB/bin/gh"
live() { PATH="$STUB/bin:$PATH" STUB_DIR="$STUB" STANDING_TABLE_RETRY_WAIT=0 st collect --state "$1" --since 2026-12-01 --until 2026-12-01 --repo-dir "$REPO" --repo o/r "${@:2}"; }
held_runs() { python3 -I -c "import json, sys; print(' '.join(sorted(json.load(open(sys.argv[1]))['unread'])))" "$1/meta.json"; }

out=$(live "$TMP/live-ok" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" 'runs_read=2 events_new=2 '; then
  ok "S11: jobs are asked for 50 a page, the size GitHub still answers for a large run"
else
  bad "S11: rc=$rc" "$out"
fi

echo 2 > "$STUB/502-12"
out=$(live "$TMP/live-twice" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" 'runs_read=2 events_new=2 ' && [ -z "$(held_runs "$TMP/live-twice")" ]; then
  ok "S11: a call answered 502 twice is tried a third time and the night is complete"
else
  bad "S11: two 502s rc=$rc" "$out"
fi

echo 3 > "$STUB/502-12"
out=$(live "$TMP/live-held" 2>&1); rc=$?
st table --state "$TMP/live-held" --repo-dir "$REPO" --ledger "$LEDGER" --out "$TMP/held.tsv" > /dev/null 2>&1; rc2=$?
if [ "$rc" -eq 4 ] && [ "$rc2" -eq 0 ] && grepq "$out" 'INCOMPLETE: 1 runs' && [ "$(held_runs "$TMP/live-held")" = 12.1 ] \
  && [ "$(n_out "$TMP/live-held" scripts/foo/test-a.sh no-next-push)" = 1 ] \
  && grepq "$(head -1 "$TMP/held.tsv")" 'INCOMPLETE: 1 runs of ci.yml (2026-12-01\.\.2026-12-01) are not read'; then
  ok "S11: from nothing, a lasting 502 saves what was read, marks the table and exits 4"
else
  bad "S11: lasting 502 rc=$rc rc2=$rc2" "$out"
fi

out=$(live "$TMP/live-held" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" 'events_total=2 ' && [ -z "$(held_runs "$TMP/live-held")" ]; then
  ok "S11: the next collect reads the run left over and the mark goes away"
else
  bad "S11: catch-up rc=$rc" "$out"
fi

touch "$STUB/drop-12"
out=$(live "$TMP/live-drop" 2>&1); rc=$?
rm -f "$STUB/drop-12"
if [ "$rc" -eq 4 ] && grepq "$out" 'INCOMPLETE: 1 runs' && [ "$(held_runs "$TMP/live-drop")" = 12.1 ]; then
  ok "S11: a call whose connection drops every time leaves that run for the next night and saves the rest"
else
  bad "S11: dropped connection rc=$rc" "$out"
fi

out=$(live "$TMP/live-cap" --call-cap 8 2>&1); rc=$?
first=$(held_runs "$TMP/live-cap" 2>/dev/null)
out2=$(live "$TMP/live-cap" --call-cap 8 2>&1); rc2=$?
if [ "$rc" -eq 4 ] && [ "$first" = 12.1 ] && grepq "$out" 'call cap 8 reached' && [ "$rc2" -eq 0 ] && [ -z "$(held_runs "$TMP/live-cap")" ]; then
  ok "S11: a call cap too small for one night saves a part, after a listing that takes half of it, and finishes on the next"
else
  bad "S11: cap rc=$rc first=$first rc2=$rc2" "$out$out2"
fi

echo 999 > "$STUB/502-12"
out=$(live "$TMP/live-old" --until 2027-04-15 2>&1); rc=$?
rm -f "$STUB/502-12"
first=$(held_runs "$TMP/live-old" 2>/dev/null)
out2=$(live "$TMP/live-old" --since 2027-04-15 --until 2027-04-15 2>&1); rc2=$?
if [ "$rc" -eq 4 ] && [ "$first" = 12.1 ] && [ "$rc2" -eq 0 ] && grepq "$out2" 'events_total=2 ' && [ -z "$(held_runs "$TMP/live-old")" ]; then
  ok "S11: a run not read stays owed however old it is, and a later short collect reaches back for it"
else
  bad "S11: old unread rc=$rc first=$first rc2=$rc2" "$out$out2"
fi

live "$TMP/live-redo" > /dev/null 2>&1; rc=$?
touch "$STUB/drop-12" "$STUB/later-12"
out=$(live "$TMP/live-redo" 2>&1); rc2=$?
rm -f "$STUB/drop-12" "$STUB/later-12"
if [ "$rc" -eq 0 ] && [ "$rc2" -eq 4 ] && [ "$(held_runs "$TMP/live-redo")" = 12.1 ]; then
  ok "S11: a run read before whose re-read fails is owed again and the night is red"
else
  bad "S11: failed re-read rc=$rc rc2=$rc2" "$out"
fi

live "$TMP/live-cut" > /dev/null 2>&1; rc=$?
touch "$STUB/later-12"
out=$(live "$TMP/live-cut" --call-cap 8 2>&1); rc2=$?
first=$(held_runs "$TMP/live-cut" 2>/dev/null)
out2=$(live "$TMP/live-cut" 2>&1); rc3=$?
rm -f "$STUB/later-12"
if [ "$rc" -eq 0 ] && [ "$rc2" -eq 4 ] && [ "$first" = 12.1 ] && grepq "$out" 'call cap 8 reached' && [ "$rc3" -eq 0 ] && [ -z "$(held_runs "$TMP/live-cut")" ]; then
  ok "S11: a second look cut by the call cap leaves the run owed and the night red, and the next collect reads it"
else
  bad "S11: cut re-read rc=$rc rc2=$rc2 first=$first rc3=$rc3" "$out$out2"
fi

live "$TMP/live-seen" > /dev/null 2>&1; rc=$?
touch "$STUB/drop-12"
out=$(live "$TMP/live-seen" 2>&1); rc2=$?
rm -f "$STUB/drop-12"
if [ "$rc" -eq 0 ] && [ "$rc2" -eq 0 ] && grepq "$out" 'runs_read=0 '; then
  ok "S11: a run already read is not looked at again while its branch has no later run"
else
  bad "S11: needless second look rc=$rc rc2=$rc2" "$out"
fi

out=$(PATH="$STUB/bin:$PATH" STUB_DIR="$STUB" STANDING_TABLE_RETRY_WAIT=0 python3 -I -c '
import importlib.util, sys
spec = importlib.util.spec_from_file_location("st", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
src = m.GhSource("o/r", 900)
src.began -= m.READ_SECONDS * 0.8
_, done, missed, stats = m.build_events(src, "2026-12-01", "2026-12-01", m.test_universe(sys.argv[2]), set(), set())
early = src.calls
src.jobs(12)
src.began -= m.READ_SECONDS
try:
    src.jobs(11)
    late = "read"
except m.Unread:
    late = "cut"
print(len(done), sorted(missed), early, src.calls, late, stats["why"])
' "$SCRIPT" "$REPO" 2>&1)
if [ "$out" = "0 ['11.1', '12.1'] 4 5 cut the time to read is used up" ]; then
  ok "S11: the runs are read for two thirds of the reading time only, and nothing is asked once all of it is gone"
else
  bad "S11: reading time" "$out"
fi

touch "$STUB/hang-12"
out=$(STANDING_TABLE_CALL_TIMEOUT=1 live "$TMP/live-hang" 2>&1); rc=$?
rm -f "$STUB/hang-12"
if [ "$rc" -eq 4 ] && [ "$(held_runs "$TMP/live-hang")" = 12.1 ]; then
  ok "S11: a call that never answers is given up and the rest is saved"
else
  bad "S11: hanging call rc=$rc" "$out"
fi

touch "$STUB/drop-12"
out=$(PATH="$STUB/bin:$PATH" STUB_DIR="$STUB" STANDING_TABLE_RETRY_WAIT=0 python3 -I -c '
import importlib.util, sys
spec = importlib.util.spec_from_file_location("st", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
src = m.GhSource("o/r", 100)
for _ in range(3):
    try:
        src.jobs(12)
    except m.Unread:
        pass
print(src.calls)
' "$SCRIPT" 2>&1)
rm -f "$STUB/drop-12"
if [ "$out" = 3 ]; then
  ok "S11: a call that failed all its tries is not tried again the same night"
else
  bad "S11: a failed call was paid for again" "$out"
fi

echo "# $passes passed, $fails failed"
[ "$fails" -eq 0 ]
