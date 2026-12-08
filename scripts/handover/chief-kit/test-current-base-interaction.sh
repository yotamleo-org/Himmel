#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2031,SC2329  # A && B || C is the check idiom; fixture suite bodies are single-quoted on purpose
# scripts/handover/chief-kit/test-current-base-interaction.sh - suite for
# current-base-interaction.sh (classify, prove, status): the one-hop interaction
# classifier, the combined-tree floor and the paired-control proof executor,
# run against throwaway git fixtures (an origin with refs/pull/<n>/head, an
# anchor clone, a fixture runner that emits the real runner's log shapes).
#
# Platform guard: POSIX bash 3.2+, git >= 2.38 (merge-tree --write-tree).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "$HERE/../../.." && pwd)"
HELPER="$HERE/current-base-interaction.sh"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_RELAY HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_SIGNER 2>/dev/null || true

# shellcheck source=../../lib/himmel-tmp.sh
# shellcheck disable=SC1091
. "$SRC/scripts/lib/himmel-tmp.sh"
TOP="$(himmel_tmp_mkdir ci-interaction)" || { echo "FAIL: himmel_tmp_mkdir"; exit 1; }
trap 'rm -rf "$TOP"' EXIT
export HOME="$TOP/home"; mkdir -p "$HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
export HANDOVER_DIR="$TOP/handover"; mkdir -p "$HANDOVER_DIR"
export HIMMEL_TMP_ROOT="$TOP/tmp"; mkdir -p "$HIMMEL_TMP_ROOT"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@e GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@e
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export STUB_STATE="$TOP/stub-state"; mkdir -p "$STUB_STATE"

fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { grep -qF -e "$3" <<< "$2" && echo "ok - $1" || { echo "FAIL - $1: [$3] not in [$2]"; fails=$((fails+1)); }; }
lacks()    { if grep -qF -e "$3" <<< "$2"; then echo "FAIL - $1: [$3] present in [$2]"; fails=$((fails+1)); else echo "ok - $1"; fi; }

tables() {
  printf '_suite_num() { printf "%%s" "$2"; }\n'
  grep -m1 '^SUITE_TIMEOUT=' "$SRC/scripts/ci/run-shell-tests.sh"
  awk '/^SKIP_LIST="$/{f=1} f{print} f&&/^"$/{exit}' "$SRC/scripts/ci/run-shell-tests.sh"
  awk '/^SUITE_TIER_DEFAULT="$/{f=1} f{print} f&&/^"$/{exit}' "$SRC/scripts/ci/run-shell-tests.sh"
  awk '/^_suite_timeout_for\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$SRC/scripts/ci/run-shell-tests.sh"
}
stub_runner() {
  printf '#!/usr/bin/env bash\n'
  tables
  cat <<'STUB'
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/scripts/lib/portable-timeout.sh" 2>/dev/null
only=""
while [ "$#" -gt 0 ]; do case "$1" in --only-list) only="$2"; shift 2 ;; *) shift ;; esac; done
inv="${INTERACTION_INVOCATION:-none}"
up=$(printf '%s' "$inv" | tr 'a-z' 'A-Z')
rcv="STUB_RC_$up"; hv="STUB_HANG_$up"; nf="STUB_NOSKIPFILE_$up"
[ -z "${!rcv:-}" ] || { echo "stub runner refusing"; exit "${!rcv}"; }
[ -z "${!hv:-}" ] || sleep 600
mf() { [ -z "${SUITE_MANIFEST:-}" ] || printf '%s\n' "$1" >> "$SUITE_MANIFEST"; }
d="${FAIL_LOG_DIR:-}"; [ -z "$d" ] || mkdir -p "$d"
echo "live-witness: on, 1 suites watched, 0 hard, 0 warn"
fail=0 skipped=0
while IFS= read -r s; do
  [ -n "$s" ] || continue
  dir=$(grep -m1 '^# stub: ' "$s" 2>/dev/null | sed 's/^# stub: //')
  key=$(printf '%s' "$s" | tr '/' '_')
  if [ "$dir" = flake-once ]; then
    if [ -e "$STUB_STATE/$key.flaked" ]; then dir=""; else : > "$STUB_STATE/$key.flaked"; dir=flake; fi
  fi
  case "$dir" in
    manifest-skip) mf "skip $s"; echo "[SKIP] $s"; continue ;;
    cap-alert)
      line="CAP-ALERT $s (ran 60s, cap 60s, rc=124) - watchdog cap hit again on the retry, no FAIL row of its own; not failing the run"
      echo "$line"; [ -z "$d" ] || printf '%s\n' "$line" >> "$d/cap-alerts.txt"; mf "ran 0 $s"; continue ;;
    no-retry) echo "[NO-RETRY] $s (ran 60s) exceeded its 60s cap"; mf "ran 124 $s"; fail=1; echo "[FAIL] $s (rc=124, 60s)"; continue ;;
    flake)
      echo "[FLAKE] $s (first run rc=1, passed on retry, 2s)"
      [ -z "$d" ] || printf '{"suite":"%s"}\n' "$s" >> "$d/flake-ledger.jsonl"; mf "ran 0 $s"; continue ;;
    skip-pass)
      mf "ran 0 $s"; echo "[PASS] $s (1s)"; skipped=$((skipped + 1))
      [ -n "${!nf:-}" ] || [ -z "$d" ] || printf '%s\n' "$s" >> "$d/skip-passes.txt"; continue ;;
  esac
  sout=$(bash "$s" 2>&1); rc=$?
  [ "$dir" != show ] || printf '%s\n' "$sout"
  if [ "$rc" -eq 0 ]; then echo "[PASS] $s (1s)"; mf "ran 0 $s"; else echo "[FAIL] $s (rc=$rc, 1s)"; mf "ran $rc $s"; fail=1; fi
done < "$only"
printf '== Summary ==\n head: x\n PASS: 0\n SKIP: 0\n FAIL: %s\n skipped=%s (suites counted in PASS that printed a SKIP line)\n' "$fail" "$skipped"
[ "$fail" -eq 0 ]
STUB
}

skel() {
  local d="$1" f
  mkdir -p "$d"/scripts/{ci,lib,cr,handover/chief-kit,hooks,lanes,x,y,lint,cfg,js}
  for f in ci/home-canary.sh ci/live-witness.sh lib/prim.sh lib/canon-path.sh lib/portable-timeout.sh lib/review-default-base.sh lib/go-gate.sh \
           cr/impacted-suites.sh cr/anchor-handoff.sh handover/suite-coverage.sh handover/chief-kit/current-base-interaction.sh; do
    cp "$SRC/scripts/$f" "$d/scripts/$f" 2>/dev/null
  done
  stub_runner > "$d/scripts/ci/run-shell-tests.sh"
  printf 'scripts/lint/test-scan.sh\t^scripts/cfg/.*\\.json$\n' > "$d/scripts/ci/tree-invariant-suites.txt"
  printf '# suite\treason\n' > "$d/scripts/ci/interaction-x3-exclusions.txt"
  printf '# suite\tseconds\nscripts/x/test-slow.sh\t45\n' > "$d/scripts/ci/suite-durations.tsv"
  printf '# suite\ttier\treason\n' > "$d/scripts/ci/suite-tiers.tsv"
  {
    printf '#!/usr/bin/env bash\nMAX=3\nROW a1\nROW a2\n'
    for i in 1 2 3 4 5 6 7 8; do printf 'echo spacer%s >/dev/null\n' "$i"; done | sed 's/^/:; /'
    printf 'n=$(grep -c "^ROW " "$0")\n[ "$n" -le "$MAX" ]\n'
  } > "$d/scripts/hooks/test-inv.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$d/scripts/lint/test-scan.sh"
  printf '{}\n' > "$d/scripts/cfg/a.json"; printf '{}\n' > "$d/scripts/cfg/b.json"
  printf 'echo tool\n' > "$d/scripts/x/tool.sh"
  printf '#!/usr/bin/env bash\nbash scripts/x/tool.sh > /dev/null\n' > "$d/scripts/x/test-tool.sh"
  printf 'V=v1\n' > "$d/scripts/lib/helper-lib.sh"
  printf '#!/usr/bin/env bash\n. scripts/lib/helper-lib.sh\nexit 0\n' > "$d/scripts/x/test-caller.sh"
  printf 'echo old\n' > "$d/scripts/lib/old-name.sh"; printf 'echo gone\n' > "$d/scripts/lib/gone-lib.sh"
  printf 'echo other\n' > "$d/scripts/x/other.sh"; printf 'echo b\n' > "$d/scripts/y/b.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$d/scripts/x/test-user.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$d/scripts/x/test-slow.sh"
  printf 'good\n' > "$d/scripts/cfg/state.txt"
}

G() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$SEED" "$@"; }
fx_new() {
  FX="$(himmel_tmp_mkdir fx)" || exit 1
  SEED="$FX/seed"; ORIGIN="$FX/origin.git"; ANCHOR="$FX/anchor"
  skel "$SEED"
  git init -q -b main "$SEED"
}
fx_put() { mkdir -p "$(dirname "$SEED/$1")"; printf '%s' "$2" > "$SEED/$1"; }
fx_append() { printf '%s\n' "$2" >> "$SEED/$1"; }
fx_ins() { sed -i.bak "/$2/a\\
$3" "$SEED/$1" && rm -f "$SEED/$1.bak"; }
fx_rm() { rm -f "$SEED/$1"; }
fx_mv() { mkdir -p "$(dirname "$SEED/$2")"; mv "$SEED/$1" "$SEED/$2"; }
fx_commit() { G add -A && G commit -q -m "$1" --allow-empty; }
fx_seal() {
  fx_commit base
  git init -q --bare -b main "$ORIGIN"
  G remote add origin "$ORIGIN"; G push -q origin main
  git clone -q "$ORIGIN" "$ANCHOR"
  MAIN0=$(G rev-parse HEAD)
}
fx_co() { G checkout -q -B "$1" "${2:-$MAIN0}"; }
fx_pr() { fx_commit "pr $1"; H=$(G rev-parse HEAD); G push -q -f origin "HEAD:refs/pull/$1/head"; }
fx_main() { G checkout -q main; MAIN0=$(G rev-parse HEAD); }
fx_push_main() { fx_commit "$1"; G push -q origin HEAD:main; B=$(G rev-parse HEAD); git -C "$ANCHOR" pull -q --ff-only; }
fx_push_main_stale() { fx_commit "$1"; G push -q origin HEAD:main; B=$(G rev-parse HEAD); }

hx() {
  OUT=$(HIMMEL_INTERACTION_ANCHOR="$ANCHOR" bash "$HELPER" "$@" 2> "$FX/err"); RC=$?
  ERR=$(cat "$FX/err"); : "$ERR"
}
kv() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p" | head -n 1; }
sv() { printf '%s\n' "$OUT" | awk -v s="$1" -v k="$2" '$1 == "suite=" s { for (i = 1; i <= NF; i++) if (index($i, k "=") == 1) { print substr($i, length(k) + 2); exit } }'; }
recpath() { printf '%s/.locks/interaction/%s.%s.%s' "$HANDOVER_DIR" "$1" "$2" "$3"; }

inv_h() { fx_ins scripts/hooks/test-inv.sh '^ROW a1' 'ROW h'; }
inv_m() { sed -i.bak 's/^:; echo spacer8.*/&\nROW b/' "$SEED/scripts/hooks/test-inv.sh"; rm -f "$SEED/scripts/hooks/test-inv.sh.bak"; }
mid_m() { sed -i.bak '3a\
# m' "$SEED/$1"; rm -f "$SEED/$1.bak"; }
fx_suite() {
  local i
  { printf '#!/usr/bin/env bash\n# stub: %s\n' "${2:--}"; for i in 1 2 3 4 5 6; do printf ':\n'; done; if [ -n "${4:-}" ]; then printf '%s\nexit $?\n' "$4"; else printf ':\nexit %s\n' "${3:-0}"; fi; } > "$SEED/$1"
}
witness_pair() {
  fx_new; fx_seal
  fx_co pr1; inv_h; fx_pr 1
  fx_main; inv_m
  fx_push_main "main adds b"
}

echo "== (a) witness shape: same file, separate hunks =="
witness_pair
hx classify 1 "$H"
check "(a) class INTERACTION" "$(kv class)" INTERACTION
contains "(a) X1 edge" "$(kv edges)" "X1:"
contains "(a) F1 holds the shared suite" "$(kv floor)" scripts/hooks/test-inv.sh
check "(a) suite eligible with no duration row" "$(kv floor_provable)" yes
check "(a) classify exit 0" "$RC" 0
hx prove 1 "$H"
check "(a) result FAIL" "$(kv result)" FAIL
check "(a) prove exit 1" "$RC" 1
check "(a) status fail" "$(sv scripts/hooks/test-inv.sh status)" fail
check "(a) head control passed" "$(sv scripts/hooks/test-inv.sh ctl_head)" pass
check "(a) base control passed" "$(sv scripts/hooks/test-inv.sh ctl_base)" pass
[ -f "$(recpath 1 "$H" "$B")" ] && echo "ok - (a) record written" || { echo "FAIL - (a) no record"; fails=$((fails+1)); }
hx status 1 "$H"
check "(a) status refuses a FAIL record" "$RC" 1

echo "== (b) X3a: one tree-invariant row hit from both sides =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/cfg/a.json '{"h":1}'; fx_pr 1
fx_main; fx_append scripts/cfg/b.json '{"b":1}'; fx_push_main "main edits b.json"
hx classify 1 "$H"
check "(b) class" "$(kv class)" INTERACTION
contains "(b) X3 edge" "$(kv edges)" "X3:1"
contains "(b) F4 suite" "$(kv floor)" scripts/lint/test-scan.sh

echo "== (b2) X3b: one side edits the invariant suite, the other a matched path =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/lint/test-scan.sh '# h'; fx_pr 1
fx_main; fx_append scripts/cfg/b.json '{"b":1}'; fx_push_main "main edits b.json"
hx classify 1 "$H"
check "(b2) class" "$(kv class)" INTERACTION
contains "(b2) F4 suite" "$(kv floor)" scripts/lint/test-scan.sh

echo "== (c) X2: one-hop source edge =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/test-caller.sh '# h edit'; fx_pr 1
fx_main; fx_append scripts/lib/helper-lib.sh 'W=1'; fx_push_main "main edits helper-lib"
hx classify 1 "$H"
check "(c) class" "$(kv class)" INTERACTION
contains "(c) X2 edge" "$(kv edges)" "X2:1"
contains "(c) F3 holds the changed source suite" "$(kv floor)" scripts/x/test-caller.sh

echo "== (d) disjoint =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/other.sh '# h'; fx_pr 1
fx_main; fx_append scripts/y/b.sh '# b'; fx_push_main "main edits b.sh"
hx classify 1 "$H"
check "(d) class DISJOINT" "$(kv class)" DISJOINT
check "(d) empty floor" "$(kv floor)" ""
hx status 1 "$H"
check "(d) status ok" "$RC" 0
contains "(d) status line" "$OUT" "class=DISJOINT"

echo "== (e) delete on main, reference on the PR =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/test-user.sh 'bash scripts/lib/gone-lib.sh'; fx_pr 1
fx_main; fx_rm scripts/lib/gone-lib.sh; fx_push_main "main deletes gone-lib"
hx classify 1 "$H"
check "(e) class INTERACTION" "$(kv class)" INTERACTION
contains "(e) X2 edge" "$(kv edges)" "X2:"

echo "== (f) rename on one side, edit of the old name on the other =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/lib/old-name.sh '# h'; fx_pr 1
fx_main; fx_mv scripts/lib/old-name.sh scripts/lib/new-name.sh; fx_push_main "main renames"
hx classify 1 "$H"
check "(f) class INTERACTION" "$(kv class)" INTERACTION
contains "(f) X1 through the old name" "$(kv edges)" "X1:"

echo "== (g) conflict =="
fx_new; fx_seal
fx_co pr1; printf 'echo h\n' > "$SEED/scripts/x/other.sh"; fx_pr 1
fx_main; printf 'echo m\n' > "$SEED/scripts/x/other.sh"; fx_push_main "main edits other.sh"
hx classify 1 "$H"
check "(g) class CONFLICT" "$(kv class)" CONFLICT
check "(g) exit 5" "$RC" 5

echo "== (h) stale anchor =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/other.sh '# h'; fx_pr 1
fx_main; fx_append scripts/ci/run-shell-tests.sh '# wiring change'; fx_push_main_stale "main edits the runner"
hx classify 1 "$H"
check "(h) UNKNOWN" "$(kv class)" UNKNOWN
check "(h) reason" "$(kv reason)" anchor-stale
check "(h) exit 2" "$RC" 2
git -C "$ANCHOR" pull -q --ff-only
hx classify 1 "$H"
check "(h) classifies after the anchor is updated" "$(kv class)" DISJOINT

echo "== (i) classifier over the ceiling =="
fx_new
printf '#!/usr/bin/env bash\ncase "${1:-}" in --lister-id) echo stub; exit 0 ;; --direct-match) sleep 5; exit 0 ;; esac\nexit 0\n' > "$SEED/scripts/cr/impacted-suites.sh"
fx_seal
fx_co pr1; fx_append scripts/x/test-caller.sh '# h'; fx_pr 1
fx_main; fx_append scripts/lib/helper-lib.sh 'W=1'; fx_push_main "main edits helper-lib"
INTERACTION_CLASSIFY_TIMEOUT=1 hx classify 1 "$H"
check "(i) UNKNOWN" "$(kv class)" UNKNOWN
check "(i) ceiling" "$(kv reason)" ceiling
check "(i) exit 2, retry" "$RC" 2

echo "== (j) fails at T and at H: env =="
fx_new; fx_suite scripts/x/test-env.sh - 1; fx_seal
fx_co pr1; fx_append scripts/x/test-env.sh '# h'; fx_pr 1
fx_main; mid_m scripts/x/test-env.sh; fx_push_main "main edits test-env"
hx prove 1 "$H"
check "(j) env, not fail" "$(sv scripts/x/test-env.sh status)" env
check "(j) BLOCKED env" "$(kv result):$(kv kind)" BLOCKED:env
check "(j) exit 4" "$RC" 4

echo "== (k) passes at H, fails at B and T: env =="
fx_new; fx_put scripts/x/test-k.sh $'#!/usr/bin/env bash\necho a\necho b\necho c\necho d\necho e\necho f\necho g\n'; fx_seal
fx_co pr1; fx_append scripts/x/test-k.sh '# h tail'; fx_pr 1
fx_main; sed -i.bak '2i exit 1' "$SEED/scripts/x/test-k.sh"; rm -f "$SEED/scripts/x/test-k.sh.bak"; fx_push_main "main breaks test-k"
hx prove 1 "$H"
check "(k) env" "$(sv scripts/x/test-k.sh status)" env
check "(k) head passed" "$(sv scripts/x/test-k.sh ctl_head)" pass
check "(k) base failed" "$(sv scripts/x/test-k.sh ctl_base)" fail
check "(k) BLOCKED env" "$(kv result):$(kv kind)" BLOCKED:env

echo "== (l)(n) runner refusals are retry, never env =="
witness_pair
STUB_RC_TPRIME=5 hx prove 1 "$H"
check "(l) T runner-rc-5 refused" "$(sv scripts/hooks/test-inv.sh status)" refused
check "(l) BLOCKED retry" "$(kv result):$(kv kind)" BLOCKED:retry
check "(l) exit 2" "$RC" 2
for n in 2 5; do
  STUB_RC_HEAD=$n hx prove 1 "$H"
  check "(n) head control rc $n refused" "$(sv scripts/hooks/test-inv.sh ctl_head)" refused
  check "(n) rc $n BLOCKED retry not env" "$(kv result):$(kv kind)" BLOCKED:retry
done
STUB_HANG_HEAD=1 INTERACTION_TEST_CANARY_TIMEOUT=3 hx prove 1 "$H"
check "(n) canary timeout in the control is unrun" "$(sv scripts/hooks/test-inv.sh ctl_head)" unrun
check "(n) canary timeout BLOCKED retry" "$(kv result):$(kv kind)" BLOCKED:retry

echo "== (m) duration eligibility =="
fx_new; fx_suite scripts/x/test-fresh.sh; fx_seal
fx_co pr1; fx_append scripts/x/test-fresh.sh '# h'; fx_pr 1
fx_main; mid_m scripts/x/test-fresh.sh; fx_push_main "main edits test-fresh"
hx prove 1 "$H"
check "(m) no duration row: eligible and PASS" "$(kv result)" PASS
check "(m) exit 0" "$RC" 0
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/test-slow.sh '# h'; fx_pr 1
fx_main; fx_ins scripts/x/test-slow.sh '^#!' '# m'; fx_push_main "main edits test-slow"
hx classify 1 "$H"
contains "(m) a 45 s row is not provable" "$(kv floor_provable)" "no:"

echo "== (o)(o2)(o3) PR edits the runner set: structural, nothing runs =="
for f in scripts/ci/run-shell-tests.sh scripts/ci/home-canary.sh scripts/lib/portable-timeout.sh; do
  fx_new; fx_seal
  fx_co pr1; printf 'echo ran >> "$STUB_STATE/sentinel"\n' >> "$SEED/$f"; inv_h; fx_pr 1
  fx_main; inv_m; fx_push_main "main edits test-inv"
  rm -f "$STUB_STATE/sentinel"
  hx prove 1 "$H"
  check "($f) BLOCKED structural" "$(kv result):$(kv kind)" BLOCKED:structural
  contains "($f) reason names the path" "$(kv reason)" "runner-set-changed:$f"
  [ ! -e "$STUB_STATE/sentinel" ] && echo "ok - ($f) the PR copy never ran" || { echo "FAIL - ($f) sentinel written"; fails=$((fails+1)); }
  check "($f) exit 4" "$RC" 4
done

echo "== (p) JS floor suite: structural =="
fx_new; fx_suite scripts/js/a.test.mjs; fx_seal
fx_co pr1; fx_append scripts/js/a.test.mjs '// h'; fx_pr 1
fx_main; mid_m scripts/js/a.test.mjs; fx_push_main "main edits a.test.mjs"
hx prove 1 "$H"
check "(p) BLOCKED structural" "$(kv result):$(kv kind)" BLOCKED:structural
contains "(p) reason" "$(kv reason)" floor-not-provable

echo "== (q) suite added by the PR only =="
fx_new; fx_put scripts/lib/shared-lib.sh $'V=v1\n'; fx_seal
fx_co pr1; fx_put scripts/x/test-new.sh $'#!/usr/bin/env bash\nbash scripts/lib/shared-lib.sh\ngrep -q "^V=v1" scripts/lib/shared-lib.sh\n'; fx_pr 1
fx_main; fx_put scripts/lib/shared-lib.sh $'V=v2\n'; fx_push_main "main bumps shared-lib"
hx prove 1 "$H"
check "(q) fail" "$(sv scripts/x/test-new.sh status)" fail
check "(q) absent on base: ctl_base=-" "$(sv scripts/x/test-new.sh ctl_base)" -
check "(q) result FAIL" "$(kv result)" FAIL

echo "== (r) exclusions silence X3 =="
fx_new; printf 'scripts/lint/test-scan.sh\tper-file scanner\n' >> "$SEED/scripts/ci/interaction-x3-exclusions.txt"; fx_seal
before=$(cat "$SEED/scripts/ci/tree-invariant-suites.txt")
fx_co pr1; fx_append scripts/cfg/a.json '{"h":1}'; fx_pr 1
fx_main; fx_append scripts/cfg/b.json '{"b":1}'; fx_push_main "main edits b.json"
hx classify 1 "$H"
check "(r) DISJOINT" "$(kv class)" DISJOINT
check "(r) registry untouched" "$(cat "$SEED/scripts/ci/tree-invariant-suites.txt")" "$before"

echo "== (s) canary-only failure: structural =="
fx_new; fx_suite scripts/x/test-leak.sh show 0 'cat "$HOME/.env"'; fx_seal
fx_co pr1; fx_append scripts/x/test-leak.sh '# h'; fx_pr 1
fx_main; mid_m scripts/x/test-leak.sh; fx_push_main "main edits test-leak"
hx prove 1 "$H"
check "(s) BLOCKED structural" "$(kv result):$(kv kind)" BLOCKED:structural
contains "(s) canary reason" "$(kv reason)" "canary:"

mk_stub_pair() {
  fx_new; fx_suite scripts/x/test-st.sh "$1"; fx_seal
  fx_co pr1; fx_append scripts/x/test-st.sh '# h'; fx_pr 1
  fx_main; mid_m scripts/x/test-st.sh; fx_push_main "main edits test-st"
}

echo "== (t) cap hit on both attempts, no FAIL row =="
mk_stub_pair cap-alert
hx prove 1 "$H"
check "(t) timeout" "$(sv scripts/x/test-st.sh status)" timeout
check "(t) BLOCKED structural" "$(kv result):$(kv kind)" BLOCKED:structural
mk_stub_pair no-retry
hx prove 1 "$H"
check "(t) NO-RETRY cap line is timeout" "$(sv scripts/x/test-st.sh status)" timeout

echo "== (u) skip-only pass in the bare scratch: env =="
mk_stub_pair skip-pass
hx prove 1 "$H"
check "(u) env" "$(sv scripts/x/test-st.sh status)" env
check "(u) BLOCKED env" "$(kv result):$(kv kind)" BLOCKED:env
STUB_NOSKIPFILE_TPRIME=1 hx prove 1 "$H"
check "(u) older runner, skipped=1 fallback" "$(sv scripts/x/test-st.sh status)" env

echo "== (v)(z) flaky then timeout; a clean re-run passes =="
mk_stub_pair flake
hx prove 1 "$H"
check "(v) flaky" "$(sv scripts/x/test-st.sh status)" flaky
check "(v) BLOCKED retry" "$(kv result):$(kv kind)" BLOCKED:retry
hx prove 1 "$H"
check "(v) second flaky escalates to timeout" "$(sv scripts/x/test-st.sh status)" timeout
check "(v) BLOCKED structural" "$(kv result):$(kv kind)" BLOCKED:structural
mk_stub_pair flake-once
hx prove 1 "$H"
check "(z) first run flaky" "$(sv scripts/x/test-st.sh status)" flaky
hx prove 1 "$H"
check "(z) clean re-run PASS" "$(kv result)" PASS
logs=$(find "$HANDOVER_DIR/.locks/interaction/logs/1.$H.$B" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d " ")
check "(z) a fresh log directory per run" "$logs" 2

echo "== (w) manifest skip: env =="
mk_stub_pair manifest-skip
hx prove 1 "$H"
check "(w) env" "$(sv scripts/x/test-st.sh status)" env

echo "== (x) anchor refs and objects unchanged =="
witness_pair
refs_before=$(git -C "$ANCHOR" for-each-ref); objs_before=$(git -C "$ANCHOR" count-objects -v | sed -n '/^count:/p;/^in-pack:/p')
hx classify 1 "$H"; hx prove 1 "$H"
check "(x) refs identical" "$(git -C "$ANCHOR" for-each-ref)" "$refs_before"
check "(x) object counts identical" "$(git -C "$ANCHOR" count-objects -v | sed -n '/^count:/p;/^in-pack:/p')" "$objs_before"

echo "== (y) runner and canary return codes map to refused =="
witness_pair
for n in 3 4 6 75 96 125 143; do
  STUB_RC_TPRIME=$n hx prove 1 "$H"
  check "(y) rc $n refused" "$(sv scripts/hooks/test-inv.sh status)" refused
  contains "(y) rc $n reason" "$(kv reason)" "runner-rc-$n"
  check "(y) rc $n BLOCKED retry" "$(kv result):$(kv kind)" BLOCKED:retry
done

echo "== (aa) a control-confirmed fail outranks an env suite =="
fx_new; fx_suite scripts/x/test-env2.sh - 1; fx_seal
fx_co pr1; inv_h; fx_append scripts/x/test-env2.sh '# h'; fx_pr 1
fx_main; inv_m; mid_m scripts/x/test-env2.sh; fx_push_main "main"
hx prove 1 "$H"
check "(aa) inv fail" "$(sv scripts/hooks/test-inv.sh status)" fail
check "(aa) env2 env" "$(sv scripts/x/test-env2.sh status)" env
check "(aa) FAIL outranks BLOCKED" "$(kv result)" FAIL
check "(aa) exit 1" "$RC" 1

echo "== (ab-prove) fix PR while main is red on the floor suite: env =="
fx_new; fx_suite scripts/x/test-fix.sh - 0 'grep -q good scripts/cfg/state.txt'; fx_seal
fx_co pr1; fx_append scripts/x/test-fix.sh '# fix'; fx_pr 1
fx_main; printf 'bad\n' > "$SEED/scripts/cfg/state.txt"; mid_m scripts/x/test-fix.sh; fx_push_main "main goes red"
hx prove 1 "$H"
check "(ab-prove) B control fails" "$(sv scripts/x/test-fix.sh ctl_base)" fail
check "(ab-prove) status env, not fail" "$(sv scripts/x/test-fix.sh status)" env

echo "== (ac) the floor is machine-computed; a judge can only add =="
fx_new
cat >> "$SEED/scripts/lib/go-gate.sh" <<'OVR'
go_trust_verdict() { return 0; }
go_verdict_scope() { printf 'u/b'; }
OVR
fx_suite scripts/x/test-extra.sh
fx_seal
fx_co pr1; inv_h; fx_pr 1
fx_main; inv_m; fx_push_main "main adds b"
hx classify 1 "$H"
lacks "(ac) a plain classify has no F5 suite" "$(kv floor)" test-extra
mkdir -p "$HANDOVER_DIR/u/b/verdicts/q1"
printf '## Verdict\n\n**GO** for head `%s`\n\npr: 1\n\ninteraction-drop: scripts/hooks/test-inv.sh\ninteraction-add: scripts/x/test-extra.sh\n' "$H" > "$HANDOVER_DIR/u/b/verdicts/q1/v.md"
hx classify 1 "$H" --judge q1
contains "(ac) interaction-add widens" "$(kv floor)" scripts/x/test-extra.sh
contains "(ac) a drop line removes nothing" "$(kv floor)" scripts/hooks/test-inv.sh
hx prove 1 "$H"
check "(ac) plain prove records judge_qid -" "$(grep -c '^judge_qid=-$' "$(recpath 1 "$H" "$B")")" 1
hx status 1 "$H" --judge q1
check "(ac) a record for another judge_qid is ignored as missing" "$RC" 1

echo "== (ae) X2 sources are code only; F2 is caller-side =="
fx_new; fx_seal
fx_co pr1; fx_put docs/note.md 'see scripts/y/b.sh for the flow
'; fx_pr 1
fx_main; fx_append scripts/y/b.sh '# b'; fx_push_main "main edits b.sh"
hx classify 1 "$H"
check "(ae) a doc that names a changed script is not an X2 edge" "$(kv class):$(kv edges)" "DISJOINT:X1:0,X2:0,X3:0"
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/tool.sh '. scripts/lib/helper-lib.sh'; fx_pr 1
fx_main; fx_append scripts/lib/helper-lib.sh 'W=1'; fx_push_main "main edits helper-lib"
hx classify 1 "$H"
check "(ae) a changed script that sources a changed lib is X2" "$(kv class)" INTERACTION
contains "(ae) the floor holds the suite that exercises the source script" "$(kv floor)" scripts/x/test-tool.sh
lacks "(ae) the floor does not hold every suite that names the hub target" "$(kv floor)" scripts/x/test-caller.sh

echo "== (af) a floor over budget is not run and falls back to a merge of main =="
fx_new
for n in 1 2 3 4 5 6 7 8 9 10 11; do fx_put "scripts/x/test-hub$n.sh" '#!/usr/bin/env bash
bash scripts/lib/hub.sh
exit 0
'; done
fx_put scripts/lib/hub.sh 'a
b
c
d
e
f
'
fx_seal
fx_co pr1; fx_append scripts/lib/hub.sh '# h'; fx_pr 1; H1=$H
fx_main; mid_m scripts/lib/hub.sh; fx_push_main "main edits hub"; B1=$B
fx_push_main "squash one (#1)"
hx classify 1 "$H1"
check "(af) the class is still INTERACTION" "$(kv class)" INTERACTION
check "(af) the floor holds 11 suites" "$(kv floor | tr ',' '\n' | grep -c .)" 11
hx prove 1 "$H1"
check "(af) prove exits 4" "$RC" 4
check "(af) result BLOCKED" "$(kv result)" BLOCKED
check "(af) kind budget" "$(kv kind)" budget
check "(af) no suite ran" "$(sv scripts/x/test-hub1.sh status)" unrun
hx status 1 "$H1"
check "(af) status refuses" "$RC" 1
contains "(af) status names the fallback" "$OUT" "blocked-budget"
contains "(af) status points at a merge of main" "$OUT" "merge main into the branch"
hx replay --witness none --recall off
contains "(af) replay counts the budget fallback" "$OUT" "interaction=1 budget_fallback=1"
contains "(af) replay T2 counts it as a rebase" "$OUT" "T2 no-rebase share 0/1 = 0.0%"
TSV=$(ls "$HANDOVER_DIR"/.locks/interaction/replay-*.tsv)
check "(af) the row is BLOCKED budget" "$(awk -F'\t' '$1 == 1 { print $8 ":" $9 }' "$TSV")" "BLOCKED:budget"
fx_new
for n in 1 2 3; do fx_put "scripts/x/test-hub$n.sh" '#!/usr/bin/env bash
bash scripts/lib/hub.sh
exit 0
'; fx_append scripts/ci/suite-durations.tsv "scripts/x/test-hub$n.sh	50"; done
fx_put scripts/lib/hub.sh 'a
b
c
d
e
f
'
fx_seal
fx_co pr1; fx_append scripts/lib/hub.sh '# h'; fx_pr 1
fx_main; mid_m scripts/lib/hub.sh; fx_push_main "main edits hub"
hx prove 1 "$H"
check "(af) three suites at 50s are over the 120s estimate" "$(kv kind)" budget
fx_new
for n in 1 2 3; do fx_put "scripts/x/test-hub$n.sh" '#!/usr/bin/env bash
bash scripts/lib/hub.sh
exit 0
'; fx_append scripts/ci/suite-durations.tsv "scripts/x/test-hub$n.sh	30"; done
fx_put scripts/lib/hub.sh 'a
b
c
d
e
f
'
fx_seal
fx_co pr1; fx_append scripts/lib/hub.sh '# h'; fx_pr 1
fx_main; mid_m scripts/lib/hub.sh; fx_push_main "main edits hub"
hx prove 1 "$H"
check "(af) three suites at 30s are within budget and run" "$(kv result)" PASS
PSHA=$( { sha256sum "$(recpath 1 "$H" "$B")" 2>/dev/null || shasum -a 256 "$(recpath 1 "$H" "$B")"; } | cut -d' ' -f1)
hx status 1 "$H" --b0 "$B" --proof "proof:$PSHA"
check "(af) a proof at the unchanged base is accepted" "$RC" 0
hx status 1 "$H" --b0 "$B" --proof "proof:0000"
check "(af) a proof with the wrong hash is refused" "$RC" 1

echo "== (ag) an option with no value refuses instead of looping =="
hx status 1 "$H1" --b0
check "(ag) status --b0 with no value exits 2" "$RC" 2
hx classify 1 "$H1" --since
check "(ag) classify --since with no value exits 2" "$RC" 2
hx replay --limit
check "(ag) replay --limit with no value exits 2" "$RC" 2

echo "== (ad) replay: window pairs, witness, thresholds and recall =="
fx_new; fx_seal
fx_co pr1; inv_h; fx_pr 1; H1=$H
fx_co pr3; fx_append scripts/x/other.sh '# h3'; fx_pr 3
fx_main; inv_m; fx_push_main "main adds b"; B1=$B
fx_push_main "squash one (#1)"; P1=$B
fx_append scripts/y/b.sh '# b3'; fx_push_main "main edits b.sh"; B3=$B
fx_push_main "squash three (#3)"; P3=$B
fx_co pr2 main; fx_append scripts/x/other.sh '# h2'; fx_pr 2
fx_main; fx_push_main "squash two (#2)"
mkdir -p "$TOP/ghbin"
cat > "$TOP/ghbin/gh" <<'GHSTUB'
#!/usr/bin/env bash
case " $* " in
  *" run list "*) cat "$GH_RUNS" ;;
  *" pr checks "*) printf '0\n' ;;
  *" run view "*) printf 'scripts/hooks/test-inv.sh\n' ;;
esac
GHSTUB
chmod +x "$TOP/ghbin/gh"
printf '%s\tfailure\t2\t11\n%s\tsuccess\t1\t10\n%s\tfailure\t2\t13\n%s\tsuccess\t1\t12\n' "$P1" "$B1" "$P3" "$B3" > "$TOP/runs.tsv"
refs_before=$(git -C "$ANCHOR" for-each-ref | cksum)
objs_before=$(git -C "$ANCHOR" count-objects -v | cksum)
rm -f "$HANDOVER_DIR"/.locks/interaction/replay-*.tsv
GH_RUNS="$TOP/runs.tsv" PATH="$TOP/ghbin:$PATH" hx replay --witness "$H1" "$B3" "$B1" scripts/hooks/test-inv.sh
[ "$RC" -eq 1 ] || printf '%s\n' "$ERR"
check "(ad) a miss on a threshold exits 1" "$RC" 1
contains "(ad) two pairs replayed, the up-to-date PR skipped" "$OUT" "pairs N=2 N_def=2 interaction=1 budget_fallback=0"
contains "(ad) witness passes" "$OUT" "T1 witness PASS"
contains "(ad) threshold 2 passes with no rebase on both" "$OUT" "T2 no-rebase share 2/2 = 100.0%"
contains "(ad) threshold 6 reports the classifier" "$OUT" "T6 classifier"
contains "(ad) recall names the missed pr" "$OUT" "T7 miss pr=3 class=DISJOINT failed-jobs=scripts/hooks/test-inv.sh"
contains "(ad) recall counts the hit" "$OUT" "T7 recall MISS (1/2 interaction reds classified INTERACTION)"
contains "(ad) the verdict line" "$OUT" "REPLAY MISS"
TSV=$(ls "$HANDOVER_DIR"/.locks/interaction/replay-*.tsv)
check "(ad) the tsv has a header and two rows" "$(wc -l < "$TSV" | tr -d ' ')" 3
check "(ad) pr 1 is INTERACTION and control-confirmed FAIL" "$(awk -F'\t' '$1 == 1 { print $4 ":" $8 }' "$TSV")" "INTERACTION:FAIL"
check "(ad) pr 3 is DISJOINT with no floor result" "$(awk -F'\t' '$1 == 3 { print $4 ":" $8 }' "$TSV")" "DISJOINT:-"
check "(ad) the up-to-date pr 2 has no row" "$(awk -F'\t' '$1 == 2' "$TSV" | wc -l | tr -d ' ')" 0
check "(ad) replay leaves the anchor refs unchanged" "$(git -C "$ANCHOR" for-each-ref | cksum)" "$refs_before"
check "(ad) replay leaves the anchor object store unchanged" "$(git -C "$ANCHOR" count-objects -v | cksum)" "$objs_before"
HIMMEL_CONSOLE_LEG=1 hx replay --witness none --recall off
check "(ad) a console leg cannot replay" "$RC" 3

. "$SRC/scripts/lib/go-gate.sh"
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
GHBIN="$TOP/ghbin"; mkdir -p "$GHBIN"
{
  printf '%s\n' '#!/usr/bin/env bash'
  cat <<'GHSTUB2'
printf '%s\n' "$*" >> "$GHD/calls"
[ ! -f "$GHD/sleep" ] || sleep 30
[ ! -f "$GHD/delay" ] || sleep "$(cat "$GHD/delay")"
key=$(printf '%s' "$2" | tr -c 'A-Za-z0-9' '_')
[ -f "$GHD/$key" ] || exit 1
cat "$GHD/$key"
GHSTUB2
} > "$GHBIN/gh"
chmod +x "$GHBIN/gh"
cx() { HIMMEL_TEST=1 INTERACTION_NWO=o/n INTERACTION_GH="$GHBIN/gh" GHD="$GHD" hx "$@"; }
gput() { cat > "$GHD/$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '_')"; }
gfile() { printf '%s/%s' "$GHD" "$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '_')"; }
gmut() { local f x; f=$(gfile "$1"); x=$(jq -c "${@:2}" "$f") && printf '%s' "$x" > "$f"; }
gdel() { rm -f "$GHD/$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '_')"; }
runs_path() { printf 'repos/o/n/actions/runs?head_sha=%s&event=pull_request&per_page=100&page=%s' "$H" "${1:-1}"; }
jrun() {
  local c='"success"'; [ "${3:-}" = null ] && c=null || { [ -z "${3:-}" ] || c="\"$3\""; }
  printf '{"id":%s,"run_attempt":1,"path":"%s","head_sha":"%s","event":"pull_request","status":"%s","conclusion":%s,"created_at":"%s","updated_at":"%s","repository":{"full_name":"o/n"}}' \
    "$1" "${6:-.github/workflows/ci.yml}" "$H" "${2:-completed}" "$c" "${5:-$CREATED}" "${4:-2026-12-07T10:00:00Z}"
}
jruns() { local t="$1" out="" sep=""; shift; for r in "$@"; do out="$out$sep$r"; sep=","; done; printf '{"total_count":%s,"workflow_runs":[%s]}' "$t" "$out"; }
mklog() {
  local t=2026-12-07T13:41 m="$1" h="$2" b="$3" n="${4:-1}"
  printf '\xef\xbb\xbf%s:27.0389646Z Current runner version: %s\n' "$t" "'2.338.2'"
  printf '%s:27.6783438Z ##[group]Run actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1\n%s:27.6784701Z with:\n%s:27.6785293Z   fetch-depth: 0\n' "$t" "$t" "$t"
  printf '%s:38.5019675Z  * [new tag]             v1.1.1        -> v1.1.1\n' "$t"
  printf '%s:38.5020613Z  * [new ref]             %s -> pull/%s/merge\n%s:38.5022023Z ##[endgroup]\n' "$t" "$m" "$n" "$t"
  printf '%s:39.2897556Z HEAD is now at %s Merge %s into %s\n%s:39.2954636Z ##[endgroup]\n' "$t" "${m:0:9}" "$h" "$b" "$t"
  printf '%s:39.4644742Z ##[group]Run set -o pipefail\n%s:40.0000000Z \033[36;1mgit fetch\033[0m\n%s:54.7798921Z Post job cleanup.\n' "$t" "$t" "$t"
}
okjobs() { printf '{"total_count":2,"jobs":[{"id":9001,"name":"plan","status":"completed","conclusion":"success"},{"id":9002,"name":"lint","status":"completed","conclusion":"success"}]}'; }
gput_run() {
  local rid="$1" pj="$2" bci="$3" m t
  m=$(G merge-tree --write-tree --no-messages "$bci" "$H" | head -n 1)
  t="$m"; m=$(G commit-tree "$t" -p "$bci" -p "$H" -m ci)
  okjobs | sed "s/9001/$pj/" | gput "repos/o/n/actions/runs/$rid/attempts/1/jobs?per_page=100"
  mklog "$m" "$H" "$bci" > "$TOP/log.$rid"; gput "repos/o/n/actions/jobs/$pj/logs" < "$TOP/log.$rid"
  printf '{"sha":"%s","tree":{"sha":"%s"},"parents":[{"sha":"%s"},{"sha":"%s"}]}' "$m" "$t" "$bci" "$H" | gput "repos/o/n/git/commits/$m"
  CIM="$m" CIT="$t"
}
pr_h() { inv_h; }
b_later() { fx_append scripts/y/b.sh '# later'; }
ci_fx() {
  fx_new; fx_seal; A0=$MAIN0
  fx_co pr1; "${1:-pr_h}"; fx_pr 1
  fx_main; "${2:-inv_m}"; fx_push_main "ci base"; BCI=$B
  "${3:-b_later}"; fx_push_main "later main"
  GHD="$TOP/gh.$RANDOM"; mkdir -p "$GHD"
  rm -rf "$HANDOVER_DIR/.locks/interaction"
  CREATED=$(iso $(( $(date +%s) + 3600 )))
  jruns 1 "$(jrun 5001)" | gput "$(runs_path 1)"
  gput_run 5001 9001 "$BCI"; M1="$CIM"; T1="$CIT"
}
ckb() {
  cx classify 1 "$H"
  check "$1 ci_base" "$(kv ci_base)" "$2"
  case "$2" in unresolved:*) check "$1 falls back to A" "$(kv b0)" "$A0"; check "$1 source" "$(kv b0_source)" "merge-base:${2#unresolved:}" ;; esac
}

echo "== CB1 the CI base is the diff base =="
ci_fx
cx classify 1 "$H"
check "CB1 b0 is B_ci" "$(kv b0)" "$BCI"
check "CB1 b0_source" "$(kv b0_source)" ci
check "CB1 ci_run" "$(kv ci_run)" 5001.1
check "CB1 class" "$(kv class)" DISJOINT
check "CB1 disposition" "$(kv disposition)" unrelated
check "CB1 ci_base" "$(kv ci_base)" "$BCI"
cx classify 1 "$H" --since merge-base
check "CB23 --since merge-base class" "$(kv class)" INTERACTION
check "CB23 --since merge-base b0" "$(kv b0)" "$A0"
contains "CB23 --since merge-base floor" "$(kv floor)" scripts/hooks/test-inv.sh
cx classify 1 "$H" --since "$A0"
check "CB23 --since sha source" "$(kv b0_source)" explicit
check "CB23 --since sha class" "$(kv class)" INTERACTION
contains "CB23 --since sha edges" "$(kv edges)" "X1:"

echo "== CB2-CB5 enumeration outcomes =="
ci_fx; jruns 1 "$(jrun 5001 completed failure)" | gput "$(runs_path 1)"; ckb CB2 unresolved:newest-run-not-green
check "CB2 disposition" "$(kv disposition)" needs-proof
ci_fx; gput_run 5002 9101 "$BCI"; jruns 2 "$(jrun 5001)" "$(jrun 5002 completed success 2026-12-07T11:00:00Z)" | gput "$(runs_path 1)"
cx classify 1 "$H"; check "CB3 newer green run" "$(kv ci_run)" 5002.1; check "CB3 b0" "$(kv b0)" "$BCI"
ci_fx; jruns 2 "$(jrun 5001)" "$(jrun 5002 completed failure 2026-12-07T11:00:00Z)" | gput "$(runs_path 1)"; ckb CB4 unresolved:newest-run-not-green
ci_fx; jruns 1 "$(jrun 5001 completed success 2026-12-07T10:00:00Z "$CREATED" .github/workflows/other.yml)" | gput "$(runs_path 1)"; ckb "CB5 path" unresolved:no-completed-run
ci_fx; jruns 1 "$(jrun 5001 | sed 's/"event":"pull_request"/"event":"push"/')" | gput "$(runs_path 1)"; ckb "CB5 event" unresolved:no-completed-run
ci_fx; jruns 1 "$(jrun 5001 | sed 's#"full_name":"o/n"#"full_name":"x/y"#')" | gput "$(runs_path 1)"; ckb "CB5 repo" unresolved:no-completed-run

echo "== CB6 jobs =="
ci_fx; okjobs | sed 's/"name":"plan","status":"completed","conclusion":"success"/"name":"plan","status":"completed","conclusion":"failure"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 failed" unresolved:plan-not-success
ci_fx; okjobs | sed 's/"name":"plan","status":"completed","conclusion":"success"/"name":"plan","status":"completed","conclusion":"skipped"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 skipped" unresolved:plan-not-success
ci_fx; okjobs | sed 's/"plan"/"other"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 none" unresolved:no-plan-job
ci_fx; okjobs | sed 's/"lint"/"plan"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 two" unresolved:ambiguous-plan-job
ci_fx; okjobs | sed 's/"total_count":2/"total_count":3/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 count" unresolved:inconsistent-jobs
ci_fx; okjobs | sed 's/9002/9001/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 repeated id" unresolved:inconsistent-jobs
ci_fx; okjobs | sed 's/"name":"lint"/"nom":"lint"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 no name" unresolved:inconsistent-jobs
ci_fx; okjobs | sed 's/"id":9002/"id":"x"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 id type" unresolved:inconsistent-jobs
ci_fx; okjobs | sed 's/"name":"lint","status":"completed","conclusion":"success"/"name":"lint","status":"completed","conclusion":"ok"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 conclusion set" unresolved:inconsistent-jobs
ci_fx; okjobs | sed 's/"name":"lint","status":"completed","conclusion":"success"/"name":"lint","status":"completed","conclusion":null/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 null completed" unresolved:inconsistent-jobs

echo "== CB7 checkout record =="
LOGP="repos/o/n/actions/jobs/9001/logs"
ci_fx; sed 's/\[new ref\]/[new tag]/' "$TOP/log.5001" | gput "$LOGP"; ckb "CB7 no record" unresolved:no-checkout-record
ci_fx
{ sed -n 1,9p "$TOP/log.5001"; sed -n '1,9p' "$TOP/log.5001" | sed 1d; sed -n '10,$p' "$TOP/log.5001"; } | gput "$LOGP"; ckb "CB7 ambiguous" unresolved:ambiguous-checkout-record
ci_fx; gdel "$LOGP"; ckb "CB7 failed read" unresolved:log-unavailable
ci_fx; : | gput "$LOGP"; ckb "CB7 empty body" unresolved:log-unavailable
ci_fx; sed "s/^[^ ]* //; s/ \{1,\}/$(printf '\t')/" "$TOP/log.5001" | gput "$LOGP"; ckb "CB7 tab columns" unresolved:no-checkout-record
ci_fx; sed '/^[^ ]* ##\[group\]Run actions\/checkout@/s/actions\/checkout@[0-9a-f]*/git fetch/' "$TOP/log.5001" | gput "$LOGP"; ckb "CB7 later step" unresolved:no-checkout-record
ci_fx; { grep -v 'new ref\]\|HEAD is now at' "$TOP/log.5001"; grep 'new ref\]\|HEAD is now at' "$TOP/log.5001"; } | gput "$LOGP"; ckb "CB7 after cleanup" unresolved:no-checkout-record
ci_fx; sed 's/\[new ref\] /[new ref]     /; s/ Merge / Merge   /' "$TOP/log.5001" | gput "$LOGP"
cx classify 1 "$H"; check "CB7 runs of blanks resolve" "$(kv ci_base)" "$BCI"

echo "== CB8 CB9 CB10 provenance =="
ci_fx; sed 's#pull/1/merge#pull/2/merge#' "$TOP/log.5001" | gput "$LOGP"; ckb CB8-pr unresolved:pr-mismatch
ci_fx; sed "s/Merge $H/Merge $(printf '%040d' 7)/" "$TOP/log.5001" | gput "$LOGP"; ckb CB8-head unresolved:head-mismatch
ci_fx; printf '{"sha":"%s","tree":{"sha":"%s"},"parents":[{"sha":"%s"},{"sha":"%s"}]}' "$M1" "$T1" "$H" "$BCI" | gput "repos/o/n/git/commits/$M1"; ckb CB9-parents unresolved:merge-object-mismatch
ci_fx; printf '{"sha":"%s","tree":{"sha":"%s"},"parents":[{"sha":"%s"},{"sha":"%s"}]}' "$M1" "$(printf '%040d' 5)" "$BCI" "$H" | gput "repos/o/n/git/commits/$M1"; ckb CB9-tree unresolved:tree-mismatch
ci_fx; gdel "repos/o/n/git/commits/$M1"; ckb CB9-unavailable unresolved:merge-object-unavailable
ci_fx
G checkout -q -B side "$A0"; fx_append scripts/x/other.sh '# side'; fx_commit side; SIDE=$(G rev-parse HEAD); G push -q origin side; git -C "$ANCHOR" fetch -q origin
gput_run 5001 9001 "$SIDE"; ckb CB10-not-ancestor unresolved:not-ancestor
ci_fx
G checkout -q -B side2 "$A0"; fx_append scripts/x/other.sh '# side2'; fx_commit side2; SIDE2=$(G rev-parse HEAD); G push -q origin side2
G checkout -q main; G merge -q --no-ff -m "merge side2" "$SIDE2"; G push -q origin HEAD:main; B=$(G rev-parse HEAD); git -C "$ANCHOR" pull -q --ff-only
gput_run 5001 9001 "$SIDE2"; ckb CB10-not-first-parent unresolved:not-first-parent
ci_fx; jruns 1 "$(jrun 5001 completed success 2026-12-07T10:00:00Z "$(iso $(( $(date +%s) - 7200 )))")" | gput "$(runs_path 1)"; ckb CB10-claim-after-run unresolved:claim-after-run

echo "== CB11 the resolver is bounded =="
ci_fx; : > "$GHD/sleep"
cx classify 1 "$H"
check "CB11 timeout" "$(kv ci_base)" unresolved:timeout
[ "$(kv ci_base_secs)" -le 11 ] && echo "ok - CB11 ci_base_secs at most 11" || { echo "FAIL - CB11 ci_base_secs $(kv ci_base_secs)"; fails=$((fails+1)); }
check "CB11 class still printed" "$(kv class)" INTERACTION

echo "== CB12 cache =="
CACHE="$HANDOVER_DIR/.locks/interaction/ci-base"
ci_fx; cx classify 1 "$H"
[ "$(find "$CACHE" -type f | wc -l | tr -d ' ')" = 1 ] && echo "ok - CB12 cache written" || { echo "FAIL - CB12 cache not written"; fails=$((fails+1)); }
gdel "repos/o/n/git/commits/$M1"; gdel "$LOGP"; gdel "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"
cx classify 1 "$H"; check "CB12a cache serves a failing log, commit and jobs" "$(kv ci_base)" "$BCI"
gdel "$(runs_path 1)"; ckb CB12b unresolved:gh-failed
jruns 1 "$(jrun 5001 | sed 's/"head_sha":"[0-9a-f]*"/"head_sha":"abc"/')" | gput "$(runs_path 1)"; ckb CB12f unresolved:inconsistent-enumeration
ci_fx; cx classify 1 "$H"; gput_run 5002 9101 "$BCI"; jruns 2 "$(jrun 5001)" "$(jrun 5002 completed success 2026-12-07T11:00:00Z)" | gput "$(runs_path 1)"
cx classify 1 "$H"; check "CB12c newer run" "$(kv ci_run)" 5002.1
[ -f "$CACHE/1.$H.5002.1" ] && echo "ok - CB12c wrote its own entry" || { echo "FAIL - CB12c no entry"; fails=$((fails+1)); }
ci_fx; cx classify 1 "$H"; sed -i.bak 's/^ci_base=.*/ci_base=0000000000000000000000000000000000000001/' "$CACHE/1.$H.5001.1"; rm -f "$CACHE/1.$H.5001.1.bak"; : > "$GHD/calls"
cx classify 1 "$H"; check "CB12e a corrupt entry is ignored" "$(kv ci_base)" "$BCI"
contains "CB12e the API path ran" "$(cat "$GHD/calls")" "attempts/1/jobs"
ci_fx; G checkout -q -B side3 "$A0"; fx_append scripts/x/other.sh '# side3'; fx_commit side3; SIDE3=$(G rev-parse HEAD); G push -q origin side3
G checkout -q main; G merge -q --no-ff -m "merge side3" "$SIDE3"; G push -q origin HEAD:main; git -C "$ANCHOR" pull -q --ff-only
gput_run 5001 9001 "$SIDE3"; cx classify 1 "$H"
gdel "repos/o/n/git/commits/$CIM"; gdel "$LOGP"; gdel "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"
ckb CB12d unresolved:not-first-parent

echo "== CB26 enumeration =="
fill() { jq -n --argjson from "$1" --argjson to "$2" --arg c "$CREATED" '[range($from; $to) | {id: ., run_attempt: 1, path: ".github/workflows/other.yml", head_sha: ("a" * 40), event: "pull_request", status: "completed", conclusion: "success", created_at: $c, updated_at: "2026-12-07T09:00:00Z", repository: {full_name: "o/n"}}]'; }
big_fx() {
  ci_fx
  local real; real=$(jrun 5001 completed success 2026-12-07T10:00:00Z)
  { printf '{"total_count":150,"workflow_runs":'; fill 1 101; printf '}'; } | gput "$(runs_path 1)"
  { printf '{"total_count":150,"workflow_runs":'; { fill 101 150 | jq -c '.[]'; printf '%s\n' "$real"; } | jq -s -c '.'; printf '}'; } | gput "$(runs_path 2)"
}
big_fx; cx classify 1 "$H"
check "CB26 150 runs, newest on page 2" "$(kv b0)" "$BCI"; check "CB26 source" "$(kv b0_source)" ci; check "CB26 run" "$(kv ci_run)" 5001.1
big_fx; gmut "$(runs_path 2)" '.workflow_runs |= .[0:20]'; ckb "CB26 short page 2" unresolved:inconsistent-enumeration
big_fx; gmut "$(runs_path 2)" --slurpfile p1 "$(gfile "$(runs_path 1)")" '.workflow_runs |= ($p1[0].workflow_runs[0:10] + .[10:])'; ckb "CB26 repeated ids" unresolved:inconsistent-enumeration
big_fx; gmut "$(runs_path 2)" '.total_count = 151'; ckb "CB26 other total_count" unresolved:inconsistent-enumeration
for mut in 'del(.updated_at)' '.updated_at="2026-12-07 10:00"' '.head_sha=(.head_sha[0:39])' '.head_sha=(.head_sha|ascii_upcase)' '.run_attempt=0' '.run_attempt="1"' '.status="done"' '.conclusion="ok"' '.conclusion=null' 'del(.repository)' '.repository.full_name="himmel"' '.event=null'; do
  big_fx; gmut "$(runs_path 1)" ".workflow_runs[0] |= ($mut)"; ckb "CB26 [$mut]" unresolved:inconsistent-enumeration
done
big_fx; gmut "$(runs_path 1)" '.total_count = 301'; ckb "CB26 301" unresolved:too-many-runs
ci_fx; jruns 2 "$(jrun 5001)" "$(jrun 5002 completed success 2026-12-07T10:00:00Z)" | gput "$(runs_path 1)"; ckb "CB26 tie" unresolved:ambiguous-newest-run
ci_fx; jruns 2 "$(jrun 5001)" "$(jrun 5002 in_progress null 2026-12-07T11:00:00Z)" | gput "$(runs_path 1)"; ckb "CB26 in progress" unresolved:run-in-progress

echo "== CB13 v3 proofs =="
inv_helper() { fx_append scripts/x/test-caller.sh '# h'; inv_h; }
b_helperlib() { fx_append scripts/lib/helper-lib.sh 'W=1'; }
ci_fx inv_helper inv_m b_helperlib
cx classify 1 "$H"
check "CB13 CI floor is the caller only" "$(kv floor)" scripts/x/test-caller.sh
cx prove 1 "$H"
check "CB13a prove PASS" "$(kv result)" PASS
REC="$(recpath 1 "$H" "$B")"
contains "CB13a v3 schema" "$(cat "$REC")" "schema=himmel-interaction-proof-v3"
contains "CB13a record b0" "$(cat "$REC")" "b0=$BCI"
contains "CB13a record b0_source" "$(cat "$REC")" "b0_source=ci"
cx status 1 "$H"
check "CB13a status exit" "$RC" 0
contains "CB13a compatible" "$OUT" "INTERACTION-DISPOSITION compatible"
PSHA=$( { sha256sum "$REC" 2>/dev/null || shasum -a 256 "$REC"; } | cut -d' ' -f1)
contains "CB13a proof sha printed" "$OUT" "proof=$PSHA"
rec_rewrite() { local f="$1" body mac; shift; body=$(sed '/^mac=/d' "$f" | sed "$@"); mac=$(go_msg_mac himmel-interaction-v1 "$body"); printf '%s\nmac=%s\n' "$body" "$mac" > "$f"; }
cp "$REC" "$TOP/rec.keep"
rec_rewrite "$REC" "s/^b0=.*/b0=$A0/"
cx status 1 "$H"; check "CB13b another b0 is needs-proof" "$RC" 1; contains "CB13b disposition" "$OUT" "INTERACTION-DISPOSITION needs-proof"
cp "$TOP/rec.keep" "$REC"; rec_rewrite "$REC" 's/^schema=.*/schema=himmel-interaction-proof-v2/'
cx status 1 "$H"; check "CB13c a v2 record at live B needs a proof" "$RC" 1; contains "CB13c disposition" "$OUT" "INTERACTION-DISPOSITION needs-proof"
PSHA=$( { sha256sum "$REC" 2>/dev/null || shasum -a 256 "$REC"; } | cut -d' ' -f1)
cx status 1 "$H" --b0 "$B" --proof "proof:$PSHA"
check "CB13d explicit accepts a v2 record" "$RC" 0; contains "CB13d compatible" "$OUT" "INTERACTION-DISPOSITION compatible"
cp "$TOP/rec.keep" "$REC"; PSHA=$( { sha256sum "$REC" 2>/dev/null || shasum -a 256 "$REC"; } | cut -d' ' -f1)
cx status 1 "$H" --b0 "$B" --proof "proof:$PSHA"
check "CB13d explicit accepts a v3 record proved at an older B0" "$RC" 0
cx status 1 "$H" --b0 "$B" --proof proof:0000
check "CB13d wrong hash exits 1" "$RC" 1; contains "CB13d proof-mismatch" "$OUT" "INTERACTION-DISPOSITION unproven:proof-mismatch"

echo "== CB16 carried proofs =="
cp "$TOP/rec.keep" "$REC"
fx_append scripts/y/b.sh '# unrelated'; fx_push_main "unrelated after proof"; B2=$B
cx status 1 "$H"
check "CB16a carried exit" "$RC" 0; contains "CB16a compatible" "$OUT" "INTERACTION-DISPOSITION compatible"
contains "CB16a primary class" "$OUT" "base=$B2 class=INTERACTION"
mv "$GHD/$(printf '%s' "$(runs_path 1)" | tr -c 'A-Za-z0-9' '_')" "$TOP/p1.keep"
cx status 1 "$H"; check "CB16b B0 older than the record's b0" "$RC" 1; contains "CB16b needs-proof" "$OUT" "INTERACTION-DISPOSITION needs-proof"
mv "$TOP/p1.keep" "$GHD/$(printf '%s' "$(runs_path 1)" | tr -c 'A-Za-z0-9' '_')"
cp "$REC" "$TOP/rec.pass"
rec_rewrite "$REC" 's/^floor=.*/floor=scripts\/x\/test-other-suite.sh/'
cx status 1 "$H"; check "CB16d a floor suite absent from the record" "$RC" 1; contains "CB16d needs-proof" "$OUT" "INTERACTION-DISPOSITION needs-proof"
cp "$TOP/rec.pass" "$REC"
fx_append scripts/lib/helper-lib.sh 'X=1'; fx_push_main "interacting increment"
cx status 1 "$H"; check "CB16e an interacting increment" "$RC" 1; contains "CB16e needs-proof" "$OUT" "INTERACTION-DISPOSITION needs-proof"

echo "== CB16c a newer CI base still a descendant of the record's b0 =="
b_u1_e() { fx_append scripts/y/b.sh '# u1'; fx_commit u1; U1=$(G rev-parse HEAD); fx_append scripts/lib/helper-lib.sh 'W=1'; }
ci_fx inv_helper inv_m b_u1_e
cx prove 1 "$H"; check "CB16c prove" "$(kv result)" PASS
fx_append scripts/y/b.sh '# u2'; fx_push_main "unrelated u2"; B2=$B
gput_run 5002 9101 "$U1"
jruns 2 "$(jrun 5001)" "$(jrun 5002 completed success 2026-12-07T11:00:00Z)" | gput "$(runs_path 1)"
cx classify 1 "$H"; check "CB16c the newer run resolves U1" "$(kv b0)" "$U1"
cx status 1 "$H"
check "CB16c carried across a newer B_ci" "$RC" 0; contains "CB16c compatible" "$OUT" "INTERACTION-DISPOSITION compatible"
contains "CB16c primary class" "$OUT" "base=$B2 class=INTERACTION"

echo "== CB14 CB15 CB17 dispositions =="
witness_pair
hx prove 1 "$H"
hx status 1 "$H"
check "CB14 exit 1" "$RC" 1; contains "CB14 material" "$OUT" "INTERACTION-DISPOSITION material"
witness_pair
hx status 1 "$H"
check "CB17 no record exit" "$RC" 1; contains "CB17 needs-proof" "$OUT" "INTERACTION-DISPOSITION needs-proof"
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/other.sh '# h'; fx_pr 1
fx_main; fx_append scripts/y/b.sh '# b'; fx_push_main "main edits b.sh"
hx status 1 "$H"
check "CB15 exit 0" "$RC" 0; contains "CB15 unrelated" "$OUT" "INTERACTION-DISPOSITION unrelated"
CB15N=0; for f in "$HANDOVER_DIR/.locks/interaction/1.$H"*; do [ -e "$f" ] && CB15N=$((CB15N+1)); done
check "CB15 no record written" "$CB15N" 0
fx_new; fx_seal
fx_co pr1; printf 'echo h\n' > "$SEED/scripts/x/other.sh"; fx_pr 1
fx_main; printf 'echo m\n' > "$SEED/scripts/x/other.sh"; fx_push_main "main edits other.sh"
hx status 1 "$H"
check "CB17 conflict exit" "$RC" 5; contains "CB17 conflict" "$OUT" "INTERACTION-DISPOSITION conflict"
fx_new; fx_suite scripts/x/test-env.sh - 1; fx_seal
fx_co pr1; fx_append scripts/x/test-env.sh '# h'; fx_pr 1
fx_main; mid_m scripts/x/test-env.sh; fx_push_main "main edits test-env"
hx prove 1 "$H"; hx status 1 "$H"
check "CB17 blocked env exit" "$RC" 1; contains "CB17 blocked-env" "$OUT" "INTERACTION-DISPOSITION unproven:blocked-env"
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/test-caller.sh '# h'; fx_pr 1
fx_main; fx_append scripts/lib/helper-lib.sh 'W=1'; fx_push_main "main edits helper-lib"; B1=$B
hx prove 1 "$H"; check "CB17 explicit fixture proves" "$(kv result)" PASS
PSHA=$( { sha256sum "$(recpath 1 "$H" "$B1")" 2>/dev/null || shasum -a 256 "$(recpath 1 "$H" "$B1")"; } | cut -d' ' -f1)
fx_append scripts/y/b.sh '# later'; fx_push_main "unrelated"
hx status 1 "$H" --b0 "$B1" --proof "proof:$PSHA"
check "CB17 matching explicit proof" "$RC" 0; contains "CB17 compatible" "$OUT" "INTERACTION-DISPOSITION compatible"
hx status 1 "$H" --b0 "$B1" --proof "proof:$(printf '%064d' 3)"
check "CB17 wrong explicit proof" "$RC" 1; contains "CB17 proof-mismatch" "$OUT" "INTERACTION-DISPOSITION unproven:proof-mismatch"

echo "== CB18 refusal dispositions =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/other.sh '# h'; fx_pr 1
fx_main; fx_append scripts/ci/run-shell-tests.sh '# wiring change'; fx_push_main_stale "main edits the runner"
hx status 1 "$H"
check "CB18 anchor-stale exit 2" "$RC" 2; contains "CB18 anchor-stale disposition" "$OUT" "INTERACTION-DISPOSITION unproven:blocked-retry:anchor-stale"
fx_new
printf '#!/usr/bin/env bash\ncase "${1:-}" in --lister-id) echo stub; exit 0 ;; --direct-match) sleep 5; exit 0 ;; esac\nexit 0\n' > "$SEED/scripts/cr/impacted-suites.sh"
fx_seal
fx_co pr1; fx_append scripts/x/test-caller.sh '# h'; fx_pr 1
fx_main; fx_append scripts/lib/helper-lib.sh 'W=1'; fx_push_main "main edits helper-lib"
INTERACTION_CLASSIFY_TIMEOUT=1 hx status 1 "$H"
check "CB18 ceiling exit 2" "$RC" 2; contains "CB18 ceiling disposition" "$OUT" "INTERACTION-DISPOSITION unproven:blocked-retry:ceiling"
fx_new
for n in 1 2 3 4 5 6 7 8 9 10 11; do fx_put "scripts/x/test-hub$n.sh" '#!/usr/bin/env bash
bash scripts/lib/hub.sh
exit 0
'; done
fx_put scripts/lib/hub.sh 'a
b
c
d
e
f
'
fx_seal
fx_co pr1; fx_append scripts/lib/hub.sh '# h'; fx_pr 1
fx_main; mid_m scripts/lib/hub.sh; fx_push_main "main edits hub"
hx prove 1 "$H"; hx status 1 "$H"
check "CB18 budget exit 1" "$RC" 1; contains "CB18 budget disposition" "$OUT" "INTERACTION-DISPOSITION unproven:blocked-budget"

echo "== CB19 edge detail =="
witness_pair
hx classify 1 "$H"
contains "CB19 x1_paths" "$(kv x1_paths)" scripts/hooks/test-inv.sh
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/test-caller.sh '# h edit'; fx_pr 1
fx_main; fx_append scripts/lib/helper-lib.sh 'W=1'; fx_push_main "main edits helper-lib"
hx classify 1 "$H"
contains "CB19 x2_pairs" "$(kv x2_pairs)" ">"
contains "CB19 x2_pairs names the caller" "$(kv x2_pairs)" scripts/x/test-caller.sh
fx_new; fx_seal
fx_co pr1; fx_append scripts/cfg/a.json '{"h":1}'; fx_pr 1
fx_main; fx_append scripts/cfg/b.json '{"b":1}'; fx_push_main "main edits b.json"
hx classify 1 "$H"
check "CB19 x3_suites" "$(kv x3_suites)" scripts/lint/test-scan.sh
fx_new
for n in 1 2 3 4 5 6 7 8 9 10 11 12; do fx_put "scripts/cfg/f$n.txt" 'a
b
c
d
e
f
'; done
fx_seal
fx_co pr1; for n in 1 2 3 4 5 6 7 8 9 10 11 12; do fx_append "scripts/cfg/f$n.txt" '# h'; done; fx_pr 1
fx_main; for n in 1 2 3 4 5 6 7 8 9 10 11 12; do mid_m "scripts/cfg/f$n.txt"; done; fx_push_main "main edits twelve"
hx classify 1 "$H"
check "CB19 ten paths printed" "$(kv x1_paths | tr ',' '\n' | grep -c 'cfg/f')" 10
contains "CB19 the rest is counted" "$(kv x1_paths)" "+2"

echo "== CB20 a verdict never sets the disposition =="
fx_new
cat >> "$SEED/scripts/lib/go-gate.sh" <<'OVR'
go_trust_verdict() { return 0; }
go_verdict_scope() { printf 'u/b'; }
OVR
fx_suite scripts/x/test-extra.sh
fx_seal
fx_co pr1; inv_h; fx_pr 1
fx_main; inv_m; fx_push_main "main adds b"
mkdir -p "$HANDOVER_DIR/u/b/verdicts/q1"
printf '## Verdict\n\n**GO** for head `%s`\n\npr: 1\n\ndisposition: compatible\ninteraction-drop: scripts/hooks/test-inv.sh\ninteraction-add: scripts/x/test-extra.sh\n' "$H" > "$HANDOVER_DIR/u/b/verdicts/q1/v.md"
hx classify 1 "$H" --judge q1
check "CB20 disposition stays needs-proof" "$(kv disposition)" needs-proof
contains "CB20 machine suite kept" "$(kv floor)" scripts/hooks/test-inv.sh
contains "CB20 added suite" "$(kv floor)" scripts/x/test-extra.sh
hx status 1 "$H" --judge q1
check "CB20 status needs-proof" "$RC" 1; contains "CB20 status disposition" "$OUT" "INTERACTION-DISPOSITION needs-proof"

echo "== CB21 status log and in-band evidence =="
TB=$'\t'
ILOG="$HANDOVER_DIR/.locks/interaction"
EV="$TOP/ev"
PG="$TOP/pgids"
sha_in() { { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1; }
sf() { awk -F'\t' -v n="$1" -v f="$2" 'NR == n { print $f }' "$ILOG/status.log"; }
evl() { sed -n "$1p" "$EV"; }
nlines() { if [ -f "$1" ]; then grep -c . "$1"; else echo 0; fi; }
ngens() { local n=0 f; for f in "$ILOG"/status.log.2*; do [ -e "$f" ] && n=$((n + 1)); done; printf '%s' "$n"; }
firstgen() { local f; for f in "$ILOG"/status.log.2*; do [ -e "$f" ] && { printf '%s' "$f"; return 0; }; done; return 0; }
slog_reset() { rm -rf "$ILOG/status.log" "$ILOG/status.log.lock" "$ILOG/status.log.next" "$ILOG"/status.log.2* "$ILOG/floors"; }
stall_run() {
  : > "$EV"; slog_reset
  HIMMEL_INTERACTION_ANCHOR="$ANCHOR" HIMMEL_TEST=1 INTERACTION_TEST_STALL="$1" INTERACTION_EVIDENCE_FD=3 bash "$HELPER" status 1 "$H" 3> "$EV" > /dev/null 2>&1 &
  SP=$!
  w=0; while [ "$w" -lt 300 ] && [ "$(nlines "$EV")" -lt "$2" ]; do sleep 0.1; w=$((w + 1)); done
  sleep 1
  kill -STOP "$SP"
  pkill -KILL -P "$SP"
  kill -KILL "$SP"
  { wait "$SP"; } 2> /dev/null
}
witness_pair
slog_reset
FSHA=$(printf 'scripts/hooks/test-inv.sh\n' | sha_in)
INTERACTION_VIA=merge-on-green INTERACTION_EVAL=1700000000.42.1 INTERACTION_EVIDENCE_FD=3 hx status 1 "$H" 3> "$EV"
check "CB21 status exit" "$RC" 1
check "CB21 one status-log line" "$(nlines "$ILOG/status.log")" 1
check "CB21 eighteen fields" "$(awk -F'\t' 'NR == 1 { print NF }' "$ILOG/status.log")" 18
check "CB21 pr" "$(sf 1 2)" 1
check "CB21 head" "$(sf 1 3)" "$H"
check "CB21 live base" "$(sf 1 4)" "$B"
check "CB21 b0 source" "$(sf 1 6)" "merge-base:no-nwo"
check "CB21 class" "$(sf 1 8)" INTERACTION
check "CB21 disposition" "$(sf 1 9)" needs-proof
check "CB21 combined tree is a tree id" "$(sf 1 10 | grep -cE '^[0-9a-f]{40}$')" 1
check "CB21 floor hash" "$(sf 1 11)" "$FSHA"
check "CB21 floor list" "$(sf 1 12)" scripts/hooks/test-inv.sh
check "CB21 proof" "$(sf 1 13)" -
check "CB21 carried_from" "$(sf 1 14)" -
check "CB21 role chief" "$(sf 1 15)" chief
check "CB21 via echoes merge-on-green" "$(sf 1 16)" merge-on-green
check "CB21 eval echoes" "$(sf 1 17)" 1700000000.42.1
SID1=$(sf 1 18)
check "CB21 sid shape" "$(printf '%s' "$SID1" | grep -cE '^[0-9]+\.[0-9]+\.[0-9a-f]{8}$')" 1
check "CB21 floors file holds the list" "$(cat "$ILOG/floors/$FSHA")" scripts/hooks/test-inv.sh
check "CB21 four evidence lines" "$(nlines "$EV")" 4
check "CB21 evidence-start" "$(evl 1)" "evidence-start=$SID1"
check "CB21 evidence-classify" "$(evl 2)" "evidence-classify=$SID1"
check "CB21 evidence-class" "$(evl 3)" "evidence-class=${SID1}${TB}INTERACTION${TB}${FSHA}${TB}scripts/hooks/test-inv.sh"
check "CB21 evidence end" "$(evl 4)" "evidence=${SID1}${TB}INTERACTION${TB}needs-proof${TB}${FSHA}${TB}${B}${TB}-${TB}1${TB}interaction"
INTERACTION_VIA=bogus INTERACTION_EVAL=x HIMMEL_CONSOLE_LEG=1 hx status 1 "$H"
check "CB21 bogus via is direct" "$(sf 2 16)" direct
check "CB21 bad eval is a dash" "$(sf 2 17)" -
check "CB21 worker role" "$(sf 2 15)" worker
check "CB21 two calls differ in sid" "$([ "$(sf 2 18)" != "$SID1" ] && echo differ)" differ
check "CB21 no adjacent tabs in the log or the evidence" "$(cat "$ILOG/status.log" "$EV" | grep -c "$TB$TB")" 0
hx status 1 "$H" --bogus
check "CB21 a usage error exits 2" "$RC" 2
check "CB21 a usage error appends none" "$(nlines "$ILOG/status.log")" 2

: > "$EV"; slog_reset
INTERACTION_EVIDENCE_FD=7 hx status 1 "$H"
check "CB21 a closed descriptor changes nothing" "$RC" 1
check "CB21 a closed descriptor prints no error" "$ERR" ""
check "CB21 a closed descriptor still logs" "$(nlines "$ILOG/status.log")" 1
slog_reset
HIMMEL_TEST=0 INTERACTION_TEST_FAIL_WRITE=class INTERACTION_TEST_STALL=after-class INTERACTION_EVIDENCE_FD=3 hx status 1 "$H" 3> "$EV"
check "CB21 the seams are ignored without HIMMEL_TEST=1" "$RC:$(nlines "$EV")" "1:4"
slog_reset
INTERACTION_EVIDENCE_FD=3 hx status 1 "$H" 3< /dev/null
check "CB21 a read-only descriptor exits 2" "$RC" 2
contains "CB21 a read-only descriptor names the reason" "$OUT" "blocked-retry:evidence"
check "CB21 a read-only descriptor logs nothing" "$(nlines "$ILOG/status.log")" 0
slog_reset
HIMMEL_TEST=1 INTERACTION_TEST_FAIL_WRITE=class INTERACTION_EVIDENCE_FD=3 hx status 1 "$H" 3> "$EV"
check "CB21 a failed class write exits 2" "$RC" 2
contains "CB21 a failed class write names the reason" "$OUT" "blocked-retry:evidence"
check "CB21 a failed class write leaves start and classify" "$(nlines "$EV")" 2
check "CB21 a failed class write logs nothing" "$(nlines "$ILOG/status.log")" 0
check "CB21 a failed class write writes no floors file" "$([ -d "$ILOG/floors" ] && echo present || echo absent)" absent

stall_run before-class 1
check "CB21 before-class holds only the start line" "$(nlines "$EV")" 1
stall_run in-classify 2
check "CB21 in-classify holds start and classify" "$(nlines "$EV")" 2
stall_run after-class 3
check "CB21 after-class holds start, classify and class" "$(nlines "$EV")" 3
check "CB21 after-class has no status-log line yet" "$(nlines "$ILOG/status.log")" 0
check "CB21 after-class has no floors file yet" "$([ -d "$ILOG/floors" ] && echo present || echo absent)" absent
stall_run after-log 3
check "CB21 after-log has no end line" "$(nlines "$EV")" 3
check "CB21 after-log has the status-log line" "$(nlines "$ILOG/status.log")" 1
check "CB21 after-log has the floors file" "$(cat "$ILOG/floors/$FSHA")" scripts/hooks/test-inv.sh

OLDH="$H"
git -C "$ANCHOR" remote set-url origin "$FX/missing.git"
slog_reset
INTERACTION_EVIDENCE_FD=3 hx status 1 "$OLDH" 3> "$EV"
git -C "$ANCHOR" remote set-url origin "$ORIGIN"
SIDF=$(evl 1); SIDF="${SIDF#evidence-start=}"
check "CB21 a failed scratch fetch exits 2" "$RC" 2
contains "CB21 a failed scratch fetch disposition" "$OUT" "INTERACTION-DISPOSITION unproven:blocked-retry:fetch"
check "CB21 a failed scratch fetch writes start and end only" "$(nlines "$EV")" 2
check "CB21 its end line is dashes" "$(evl 2)" "evidence=${SIDF}${TB}-${TB}-${TB}-${TB}-${TB}-${TB}2${TB}blocked-retry:fetch"
check "CB21 a failed scratch fetch appends no status-log line" "$(nlines "$ILOG/status.log")" 0

fx_co pr1x; fx_append scripts/x/other.sh '# moved'; fx_pr 1
slog_reset
INTERACTION_EVIDENCE_FD=3 hx status 1 "$OLDH" 3> "$EV"
SIDM=$(evl 1); SIDM="${SIDM#evidence-start=}"
check "CB21 a moved head exits 2" "$RC" 2
check "CB21 a moved head writes four lines" "$(nlines "$EV")" 4
check "CB21 a moved head class line" "$(evl 3)" "evidence-class=${SIDM}${TB}UNKNOWN${TB}-${TB}-"
check "CB21 a moved head end line" "$(evl 4)" "evidence=${SIDM}${TB}UNKNOWN${TB}unproven:blocked-retry:fetch${TB}-${TB}-${TB}-${TB}2${TB}blocked-retry:fetch"
check "CB21 a moved head writes one status-log line" "$(nlines "$ILOG/status.log")" 1
check "CB21 a moved head class" "$(sf 1 8)" UNKNOWN
check "CB21 a moved head disposition" "$(sf 1 9)" "unproven:blocked-retry:fetch"
check "CB21 a moved head names the call's head" "$(sf 1 3)" "$OLDH"
check "CB21 a moved head leaves every unknown field a dash" "$(awk -F'\t' '{ print $4 $5 $6 $7 $10 $11 $12 $13 $14 }' "$ILOG/status.log")" "---------"
G push -q -f origin "$OLDH:refs/pull/1/head"

fx_new
fx_put scripts/cfg/state.txt "$(printf 'a\nb\nc\nd\ne\nf')"
fx_seal
fx_co pr1; fx_append scripts/cfg/state.txt '# h'; fx_pr 1
fx_main; mid_m scripts/cfg/state.txt; fx_push_main "main edits state"
slog_reset
INTERACTION_EVIDENCE_FD=3 hx status 1 "$H" 3> "$EV"
check "CB21 an empty floor is still INTERACTION" "$(sf 1 8)" INTERACTION
check "CB21 an empty floor hash is a dash" "$(sf 1 11)" -
check "CB21 an empty floor list is a dash" "$(sf 1 12)" -
check "CB21 an empty floor writes no floors file" "$([ -d "$ILOG/floors" ] && echo present || echo absent)" absent
SIDE=$(sf 1 18)
check "CB21 an empty floor class line" "$(evl 3)" "evidence-class=${SIDE}${TB}INTERACTION${TB}-${TB}-"

fx_new
LD=$(printf 'd%.0s' $(seq 1 100))
for n in 1 2 3 4 5 6 7 8 9 10 11 12; do fx_put "scripts/x/$LD/$LD/$LD/test-long$n.sh" 'a
b
c
d
e
f
'; done
fx_seal
fx_co pr1; for n in 1 2 3 4 5 6 7 8 9 10 11 12; do fx_append "scripts/x/$LD/$LD/$LD/test-long$n.sh" '# h'; done; fx_pr 1
fx_main; for n in 1 2 3 4 5 6 7 8 9 10 11 12; do mid_m "scripts/x/$LD/$LD/$LD/test-long$n.sh"; done; fx_push_main "main edits twelve suites"
slog_reset
INTERACTION_EVIDENCE_FD=3 hx status 1 "$H" 3> "$EV"
BIGSHA=$(sf 1 11)
check "CB21 a long floor writes the hash reference" "$(sf 1 12)" "@$BIGSHA"
check "CB21 the floors file holds twelve suites" "$(nlines "$ILOG/floors/$BIGSHA")" 12
check "CB21 the floors file hashes to the reference" "$(sha_in < "$ILOG/floors/$BIGSHA")" "$BIGSHA"
check "CB21 the status line stays under 4 KiB" "$([ "$(wc -c < "$ILOG/status.log")" -lt 4096 ] && echo under)" under
check "CB21 the class line carries the full list" "$(evl 3 | cut -f4 | tr ',' '\n' | grep -c .)" 12
check "CB21 the full list matches the floors file" "$(evl 3 | cut -f4)" "$(paste -sd, "$ILOG/floors/$BIGSHA")"

fx_new; fx_seal
fx_co pr1; fx_append scripts/x/other.sh '# h'; fx_pr 1
fx_main; fx_append scripts/y/b.sh '# b'; fx_push_main "main edits b.sh"
slog_reset; mkdir -p "$ILOG"
hx status 1 "$H"
check "CB21 an unrelated call exits 0" "$RC" 0
check "CB21 an unrelated call class" "$(sf 1 8)" DISJOINT
check "CB21 an unrelated call disposition" "$(sf 1 9)" unrelated
slog_reset; mkdir -p "$ILOG"
yes 'filler line for rotation' | head -c 5242881 > "$ILOG/status.log"
PRE_SHA=$(sha_in < "$ILOG/status.log"); PRE_LINES=$(wc -l < "$ILOG/status.log" | tr -d ' ')
hx status 1 "$H"
GEN=$(firstgen)
check "CB21 rotation renames the log once" "$(ngens)" 1
check "CB21 the renamed generation is the old bytes" "$(sha_in < "$GEN")" "$PRE_SHA"
check "CB21 the chain header names it" "$(sed -n 1p "$ILOG/status.log")" "# prev=$(basename "$GEN") lines=$PRE_LINES sha256=$PRE_SHA"
check "CB21 the record is the second line" "$(awk -F'\t' 'NR == 2 { print NF ":" $2 }' "$ILOG/status.log")" "18:1"
check "CB21 no lock or next file remains" "$([ -e "$ILOG/status.log.lock" ] || [ -e "$ILOG/status.log.next" ] && echo left || echo none)" none
slog_reset; mkdir -p "$ILOG"
yes 'filler line for rotation' | head -c 5242881 > "$ILOG/status.log"
PRE_SHA=$(sha_in < "$ILOG/status.log"); PRE_LINES=$(wc -l < "$ILOG/status.log" | tr -d ' ')
for i in $(seq 1 20); do HIMMEL_INTERACTION_ANCHOR="$ANCHOR" bash "$HELPER" status 1 "$H" > /dev/null 2> "$TOP/conc.$i" & done
wait
GEN=$(firstgen)
check "CB21 twenty concurrent calls rotate once" "$(ngens)" 1
check "CB21 every record sits in exactly one generation" "$(cat "$ILOG/status.log" "$GEN" | awk -F'\t' 'NF == 18 && $2 == 1 { print $18 }' | sort -u | wc -l | tr -d ' ')" 20
check "CB21 no record is duplicated" "$(cat "$ILOG/status.log" "$GEN" | awk -F'\t' 'NF == 18 && $2 == 1' | wc -l | tr -d ' ')" 20
check "CB21 the chain header matches under concurrency" "$(sed -n 1p "$ILOG/status.log")" "# prev=$(basename "$GEN") lines=$PRE_LINES sha256=$PRE_SHA"
check "CB21 no concurrent call warned" "$(cat "$TOP"/conc.* | grep -c warning)" 0
slog_reset; mkdir -p "$ILOG" "$TOP/mvshim"
yes 'filler line for rotation' | head -c 5242881 > "$ILOG/status.log"
printf '#!/bin/sh\n[ "${1##*/}" = status.log.next ] && exit 1\nexec %s "$@"\n' "$(command -v mv)" > "$TOP/mvshim/mv"; chmod +x "$TOP/mvshim/mv"
PATH="$TOP/mvshim:$PATH" hx status 1 "$H"
check "CB21 an incomplete rotation leaves the exit" "$RC" 0
check "CB21 an incomplete rotation warns once" "$(grep -c warning <<< "$ERR")" 1
check "CB21 an incomplete rotation appends no unchained record" "$([ -e "$ILOG/status.log" ] && echo present || echo absent)" absent
check "CB21 an incomplete rotation leaves the next file for the next writer" "$([ -e "$ILOG/status.log.next" ] && echo kept)" kept
PATH="$TOP/mvshim:$PATH" hx status 1 "$H"
check "CB21 a failed recovery warns once" "$(grep -c warning <<< "$ERR")" 1
check "CB21 a failed recovery creates no unchained log" "$([ -e "$ILOG/status.log" ] && echo present || echo absent)" absent
check "CB21 a failed recovery keeps the next file" "$([ -e "$ILOG/status.log.next" ] && echo kept)" kept
hx status 1 "$H"
check "CB21 the next writer completes the rotation" "$(sed -n 1p "$ILOG/status.log" | cut -c1-10)" "# prev=sta"
check "CB21 the completed rotation holds the new record second" "$(awk -F'\t' 'NR == 2 { print NF }' "$ILOG/status.log")" 18
slog_reset; mkdir -p "$ILOG/status.log.lock"
hx status 1 "$H"
check "CB21 a held lock leaves the exit" "$RC" 0
contains "CB21 a held lock leaves stdout" "$OUT" "INTERACTION-DISPOSITION unrelated"
check "CB21 a held lock warns once" "$(grep -c warning <<< "$ERR")" 1
check "CB21 a held lock appends nothing" "$(nlines "$ILOG/status.log")" 0
check "CB21 a held lock is not removed while young" "$([ -d "$ILOG/status.log.lock" ] && echo held)" held
HIMMEL_TEST=1 INTERACTION_TEST_NOW=$(( $(date +%s) + 400 )) hx status 1 "$H"
check "CB21 a stale lock is removed once" "$(nlines "$ILOG/status.log"):$([ -d "$ILOG/status.log.lock" ] && echo held || echo free)" "1:free"
check "CB21 a stale lock does not warn" "$(grep -c warning <<< "$ERR")" 0
slog_reset; mkdir -p "$ILOG"; mkfifo "$ILOG/status.log"; : > "$PG"
HIMMEL_TEST=1 INTERACTION_TEST_PGID_FILE="$PG" hx status 1 "$H"
check "CB21 a blocked append leaves the exit" "$RC" 0
contains "CB21 a blocked append leaves stdout" "$OUT" "INTERACTION-DISPOSITION unrelated"
check "CB21 a blocked append warns once" "$(grep -c warning <<< "$ERR")" 1
check "CB21 the append step ran inline" "$(awk '{ print $1 }' "$PG")" inline
check "CB21 the inline step shares the caller's process group" "$(awk '{ print $3 }' "$PG")" "$(ps -o pgid= -p $$ | tr -d ' ')"
check "CB21 no process of the step remains" "$(kill -0 "$(awk '{ print $2 }' "$PG")" 2> /dev/null && echo alive || echo gone)" gone
if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
  check "CB21 the TERM trap released the lock during the blocked open" "$([ -d "$ILOG/status.log.lock" ] && echo held || echo free)" free
fi
rm -f "$ILOG/status.log"; rm -rf "$ILOG/status.log.lock"
if [ "$(id -u)" -ne 0 ]; then
  slog_reset; mkdir -p "$ILOG"; chmod 555 "$ILOG"
  hx status 1 "$H"
  chmod 755 "$ILOG"
  check "CB21 a read-only log directory leaves the exit" "$RC" 0
  contains "CB21 a read-only log directory leaves stdout" "$OUT" "INTERACTION-DISPOSITION unrelated"
  check "CB21 a read-only log directory warns once" "$(grep -c warning <<< "$ERR")" 1
fi

echo "== CB22 replay with a CI-tested base =="
fx_new; fx_seal; A0=$MAIN0
at() { export GIT_COMMITTER_DATE="$1 +0000"; }
T0=$(( $(date +%s) + 10000 ))
fx_co pr1; inv_h; fx_pr 1; H1=$H
fx_main; at $((T0 + 100)); inv_m; fx_push_main "ci base one"; BC1=$B
at $((T0 + 150)); fx_append scripts/y/b.sh '# later one'; fx_push_main "later one"; BL1=$B
at $((T0 + 400)); fx_push_main "squash one (#1)"; P1=$B
fx_co pr2 main; fx_append scripts/x/other.sh '# h2'; fx_pr 2; H2=$H
fx_main; at $((T0 + 500)); fx_append scripts/y/b.sh '# ci base two'; fx_push_main "ci base two"; BC2=$B
at $((T0 + 550)); fx_append scripts/y/b.sh '# later two'; fx_push_main "later two"
at $((T0 + 900)); fx_push_main "squash two (#2)"
fx_co pr3 main; fx_append scripts/x/other.sh '# h3'; fx_pr 3; H3=$H
fx_main; at $((T0 + 1000)); fx_append scripts/y/b.sh '# later three'; fx_push_main "later three"
at $((T0 + 1300)); fx_push_main "squash three (#3)"
unset GIT_COMMITTER_DATE
GHD="$TOP/gh.replay"; rm -rf "$GHD"; mkdir -p "$GHD"
rm -rf "$ILOG"
H="$H1"; jruns 1 "$(jrun 5001 completed success "$(iso $((T0 + 300)))" "$(iso $((T0 + 200)))")" | gput "$(runs_path 1)"; gput_run 5001 9001 "$BC1"
H="$H2"; jruns 2 "$(jrun 6001 completed success "$(iso $((T0 + 700)))" "$(iso $((T0 + 600)))")" "$(jrun 6002 completed success "$(iso $((T0 + 1200)))" "$(iso $((T0 + 950)))")" | gput "$(runs_path 1)"; gput_run 6001 9101 "$BC2"; mklog "$CIM" "$H2" "$BC2" 2 | gput "repos/o/n/actions/jobs/9101/logs"
H="$H3"; jruns 0 | gput "$(runs_path 1)"
refs_before=$(git -C "$ANCHOR" for-each-ref | cksum)
objs_before=$(git -C "$ANCHOR" count-objects -v | cksum)
cx replay --b0 merge-base --witness none --recall off
M12=$(printf '%s' "$OUT" | sed -n 's/^replay main=\([0-9a-f]*\) .*/\1/p')
MB="$ILOG/replay-$M12.tsv"; CI="$ILOG/replay-$M12.ci.tsv"
contains "CB22 merge-base mode counts three pairs" "$OUT" "pairs N=3"
check "CB22 merge-base mode writes the plain file" "$([ -f "$MB" ] && echo yes)" yes
check "CB22 merge-base mode writes no ci file" "$([ -f "$CI" ] && echo yes || echo no)" no
check "CB22 pair 1 is INTERACTION under merge-base" "$(awk -F'\t' '$1 == 1 { print $4 }' "$MB")" INTERACTION
check "CB22 the header has fourteen columns" "$(sed -n 1p "$MB" | awk -F'\t' '{ print NF }')" 14
check "CB22 merge-base columns 11-14 are A, merge-base, 0 and a dash" "$(awk -F'\t' '$1 == 1 { print ($11 == $2) ":" $12 ":" $13 ":" $14 }' "$MB")" "1:merge-base:0:-"
contains "CB22 merge-base T2" "$OUT" "T2 no-rebase share 3/3"
contains "CB22 merge-base T3" "$OUT" "T3 false positives 0/3"
contains "CB22 merge-base reports the resolved count" "$OUT" "ci_base_resolved=0/3"
cx replay --b0 ci --witness "$H1" "$BL1" "$BC1" scripts/hooks/test-inv.sh --recall off
check "CB22 ci mode writes the ci file" "$([ -f "$CI" ] && echo yes)" yes
check "CB22 ci mode leaves the merge-base file as it was" "$([ -f "$MB" ] && echo yes)" yes
contains "CB22 ci mode counts three pairs" "$OUT" "pairs N=3"
check "CB22 pair 1 is DISJOINT under ci" "$(awk -F'\t' '$1 == 1 { print $4 }' "$CI")" DISJOINT
check "CB22 pair 1 resolved its CI base" "$(awk -F'\t' '$1 == 1 { print ($11 == "'"$BC1"'") ":" $12 ":" $14 }' "$CI")" "1:ci:5001.1"
check "CB22 pair 2 used the run completed before its merge" "$(awk -F'\t' '$1 == 2 { print ($11 == "'"$BC2"'") ":" $12 ":" $14 }' "$CI")" "1:ci:6001.1"
check "CB22 pair 3 fell back" "$(awk -F'\t' '$1 == 3 { print ($11 == $2) ":" $12 ":" $14 }' "$CI")" "1:merge-base:no-completed-run:-"
contains "CB22 resolved count" "$OUT" "ci_base_resolved=2/3"
contains "CB22 ci T2" "$OUT" "T2 no-rebase share 3/3"
contains "CB22 ci T3" "$OUT" "T3 false positives 0/3"
contains "CB22 the read cost is printed" "$OUT" "up to 7 per pair"
check "CB22 columns 1-10 keep their shape in both modes" "$(awk -F'\t' 'NR > 1 { print $1 ":" $2 ":" $3 }' "$MB" | sort)" "$(awk -F'\t' 'NR > 1 { print $1 ":" $2 ":" $3 }' "$CI" | sort)"
WIT="$ILOG/replay-$M12.ci.witness.tsv"
check "CB22 the witness file has one row" "$(nlines "$WIT")" 2
check "CB22 the witness row has b0_source witness" "$(awk -F'\t' 'NR == 2 { print $1 ":" $12 }' "$WIT")" "witness:witness"
contains "CB22 the witness row reaches stdout" "$OUT" "T1 witness row"
check "CB22 a plain ci run leaves no ci-base cache" "$([ -d "$ILOG/ci-base" ] && echo present || echo absent)" absent
check "CB22 replay leaves the anchor refs unchanged" "$(git -C "$ANCHOR" for-each-ref | cksum)" "$refs_before"
check "CB22 replay leaves the anchor object store unchanged" "$(git -C "$ANCHOR" count-objects -v | cksum)" "$objs_before"
H="$H2"; jruns 3 "$(jrun 6001 completed success "$(iso $((T0 + 700)))" "$(iso $((T0 + 600)))")" "$(jrun 6002 completed success "$(iso $((T0 + 1200)))" "$(iso $((T0 + 950)))")" "$(jrun 6003 completed success "$(iso $((T0 + 1100)))" "$(iso $((T0 + 650)))")" | gput "$(runs_path 1)"
cx replay --b0 ci --witness none --recall off
check "CB22 a run created before and completed after the merge is in progress" "$(awk -F'\t' '$1 == 2 { print $12 }' "$CI")" "merge-base:run-in-progress"
contains "CB22 resolved count after the in-progress run" "$OUT" "ci_base_resolved=1/3"
printf '2\n' > "$GHD/delay"
cx replay --b0 ci --limit 1 --witness none --recall off
check "CB22 column 13 holds the resolver seconds" "$([ "$(awk -F'\t' '$1 == 3 { print $13 }' "$CI")" -ge 2 ] && echo slow)" slow
check "CB22 column 10 covers the resolver" "$([ "$(awk -F'\t' '$1 == 3 { print $10 - $13 }' "$CI")" -ge 0 ] && [ "$(awk -F'\t' '$1 == 3 { print $10 }' "$CI")" -ge 2 ] && echo covers)" covers
rm -f "$GHD/delay"
cx replay --b0 bogus --witness none --recall off
check "CB22 an unknown --b0 exits 2" "$RC" 2

echo "== CB25 the anchor is never written =="
ci_fx
refs_before=$(git -C "$ANCHOR" for-each-ref | cksum)
objs_before=$(git -C "$ANCHOR" count-objects -v | cksum)
cx classify 1 "$H"
cx status 1 "$H"
cx prove 1 "$H"
contains "CB25 the stub log shows the resolver ran" "$(cat "$GHD/calls")" "actions/runs?head_sha=$H"
check "CB25 the anchor refs are identical" "$(git -C "$ANCHOR" for-each-ref | cksum)" "$refs_before"
check "CB25 the anchor object store is identical" "$(git -C "$ANCHOR" count-objects -v | cksum)" "$objs_before"

echo "== CB16g an older B0 that adds no floor suite is still refused =="
caller_edit() { fx_append scripts/x/test-caller.sh '# h'; }
ci_unrel() { fx_append scripts/y/b.sh '# ci base'; }
ci_fx caller_edit ci_unrel b_helperlib
cx prove 1 "$H"; check "CB16g prove" "$(kv result)" PASS
fx_append scripts/y/b.sh '# unrelated after proof'; fx_push_main "unrelated after proof"
cx status 1 "$H"; check "CB16g the record carries with the CI base" "$RC" 0
mv "$GHD/$(printf '%s' "$(runs_path 1)" | tr -c 'A-Za-z0-9' '_')" "$TOP/p1.keep"
cx classify 1 "$H"
check "CB16g the floor is unchanged under the older B0" "$(kv floor)" scripts/x/test-caller.sh
check "CB16g B0 fell back to an ancestor of the record's b0" "$(kv b0)" "$A0"
cx status 1 "$H"
check "CB16g an older B0 is needs-proof although the floor is covered" "$RC" 1
contains "CB16g disposition" "$OUT" "INTERACTION-DISPOSITION needs-proof"
mv "$TOP/p1.keep" "$GHD/$(printf '%s' "$(runs_path 1)" | tr -c 'A-Za-z0-9' '_')"

echo "== INTERACTION_GH is a test seam =="
ci_fx
printf '[url "%s"]\n\tinsteadOf = https://github.com/o/n.git\n' "$ORIGIN" > "$TOP/gh.gitconfig"
git -C "$ANCHOR" remote set-url origin https://github.com/o/n.git
: > "$GHD/calls"
GIT_CONFIG_GLOBAL="$TOP/gh.gitconfig" GH_READ_ENV_ROOT="$TOP" GH_READ_OFF=1 INTERACTION_GH="$GHBIN/gh" GHD="$GHD" hx classify 1 "$H"
git -C "$ANCHOR" remote set-url origin "$ORIGIN"
check "CB-GH an override without HIMMEL_TEST=1 is ignored" "$(kv ci_base)" "unresolved:gh-failed"
check "CB-GH the override stub was never called" "$(nlines "$GHD/calls")" 0

echo "== caller refusal =="
witness_pair
HIMMEL_CONSOLE_LEG=1 hx prove 1 "$H"
check "(auth) a console leg is refused" "$RC" 3
HIMMEL_CONSOLE_RELAY=1 hx prove 1 "$H"
check "(auth) a relay is refused" "$RC" 3

# shellcheck source=../../lib/interaction-call.sh
. "$SRC/scripts/lib/interaction-call.sh"
SRT0=$(jq -rn '"2026-12-01T00:00:00Z" | fromdateiso8601')
isoz() {
  local t=$1 z era doe yoe y doy mp m dd
  z=$(( t / 86400 + 719468 )); era=$(( z / 146097 )); doe=$(( z - era * 146097 ))
  yoe=$(( (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365 )); y=$(( yoe + era * 400 ))
  doy=$(( doe - (365 * yoe + yoe / 4 - yoe / 100) )); mp=$(( (5 * doy + 2) / 153 ))
  dd=$(( doy - (153 * mp + 2) / 5 + 1 )); if [ "$mp" -lt 10 ]; then m=$(( mp + 3 )); else m=$(( mp - 9 )); fi
  [ "$m" -gt 2 ] || y=$(( y + 1 ))
  printf '%04d-%02d-%02dT%02d:%02d:%02dZ' "$y" "$m" "$dd" $(( t % 86400 / 3600 )) $(( t % 3600 / 60 )) $(( t % 60 ))
}
SRW0=$(isoz "$SRT0")
SRH="$TOP/srh"; SRL="$SRH/.locks/interaction"; SRG="$SRL/gate.log"; SRS="$SRL/status.log"; SRM="$TOP/sr-merges.tsv"; SRJ="$TOP/sr-prs.json"
SRA="$TOP/sranchor"; git init -q "$SRA"
SRGHB="$TOP/srgh.sh"
printf '#!/bin/sh\n[ ! -e "%s" ] || exit 1\ncat "%s"\n' "$TOP/sr-ghfail" "$SRJ" > "$SRGHB"; chmod +x "$SRGHB"
F1=$(printf '1%.0s' $(seq 1 64)); F2=$(printf '2%.0s' $(seq 1 64)); FS_LIST=scripts/hooks/test-inv.sh
SRN=0; SRE=0; SRCUR=0; EV=""; SRSID=""; SRGAT=0
hh() { printf '%040x' "$1"; }
glw() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\tyes\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t0\n' "$(isoz "$1")" "$2" "$3" "$4" "$5" "$6" "$7" "$8" "$9" "${10}" "$(interaction_reason_category "$9" "${10}")" "${11}" "${12}" "${13}" "${14}" "${15}" "${16}" "${17}" "${18:-0}" >> "$SRG"; }
sr_st() { printf '%s\t%s\t%s\t%s\t%s\tmerge-base\t-\t%s\t%s\t%s\t%s\t%s\t-\t-\tchief\tsweep\t%s\t%s\n' "$(isoz "$1")" "$2" "$3" "$(hh 1)" "$(hh 1)" "$6" "$7" "$(hh 2)" "$8" "$9" "$4" "$5" >> "$SRS"; }
rl() { glw "$1" "$2" "$3" - "$6" "$4" "$5" "$7" "$8" "$9" "${11:--}" - - - - "${10:--}" -; }
sr_sid() { SRN=$((SRN + 1)); SRSID=$(printf '%d.%d.%08x' "$SRT0" "$SRN" "$SRN"); }
sr_gh() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "${4:-op}" >> "$SRM"; }
fl_put() { printf '%s\n' "$FS_LIST" > "$SRL/floors/$1"; }
sr_reset() {
  rm -rf "$SRH"; mkdir -p "$SRL/floors"; : > "$SRG"; : > "$SRS"; : > "$SRM"; rm -f "$TOP/sr-ghfail"
  SRN=0; SRE=0; SRCUR=$((SRT0 + 1000))
  glw "$((SRT0 - 100))" sweep old - call 1 "$(hh 1)" - skip - - - - - - - - 0
}
sr_eval() {
  local via=$1 run=$2 pr=$3 head=$4 ck=$5 cls=${6:-DISJOINT} disp=${7:-unrelated} fs=${8:--} res=${9:-pass} rsn=${10:--} ph=${11:-shadow} fl=-
  [ "$fs" = - ] || fl="@$fs"
  sr_sid; SRE=$((SRE + 1)); EV="$run.$SRE"; SRGAT=$((SRCUR + 1))
  sr_st "$SRCUR" "$pr" "$head" "$EV" "$SRSID" "$cls" "$disp" "$fs" "$fl"
  glw "$SRGAT" "$via" "$run" "$EV" "$ck" "$pr" "$head" "$ph" "$res" "$rsn" "$head" - "$cls" "$disp" "$fs" "$SRSID/$cls/$fs" ok
  SRCUR=$((SRCUR + 3))
}
xe() {
  local pr=${XPR:-7000} run=${10:-x$((SRE + 1))}
  SRE=$((SRE + 1)); XEV="$run.$SRE"
  glw "$SRCUR" sweep "$run" "$XEV" "${9:-call}" "$pr" "$(hh "$pr")" "$3" "$1" "$2" "$(hh "$pr")" - "$6" "$7" "$8" "$4" "$5"
  SRCUR=$((SRCUR + 2))
}
sr_sweep() {
  local p=$1 h c
  h=$(hh "$p"); sr_eval sweep "s$p" "$p" "$h" call; c=$((SRGAT + 1))
  rl "$((c + 2))" sweep "s$p" "$p" "$h" outcome - merged - "uncertain@$c" "$h"
  sr_gh "$p" "$((c + 1))" "$h"
}
sr_mog() {
  local p=$1 h t
  h=$(hh "$p"); sr_eval merge-on-green "m$p" "$p" "$h" early; t=$SRCUR
  rl "$t" merge-on-green "m$p" "$p" "$h" late-tip shadow pass - -
  rl "$((t + 1))" merge-on-green "m$p" "$p" "$h" final shadow pass - -
  rl "$((t + 4))" merge-on-green "m$p" "$p" "$h" outcome - merged - "uncertain@$((t + 2))" "$h"
  sr_gh "$p" "$((t + 3))" "$h"; SRCUR=$((t + 6))
}
sr_pad() { local i; for i in $(seq 1 "$1"); do sr_eval sweep "p$i" "$((9000 + i))" "$(hh $((9000 + i)))" call; done; }
base_fx() { local i; sr_reset; for i in $(seq 1 "$1"); do sr_sweep "$((100 + i))"; done; sr_pad "$(( $2 - $1 ))"; }
sr_run() {
  jq -Rn '[inputs | split("\t") | {number: (.[0] | tonumber), mergedAt: (.[1] | tonumber | todate), headRefOid: .[2], baseRefName: "main", mergedBy: {login: .[3]}}]' < "$SRM" > "$SRJ" # read-sink-ok: a fixture file this suite wrote
  OUT=$(HANDOVER_DIR="$SRH" HIMMEL_INTERACTION_ANCHOR="$SRA" HIMMEL_TEST=1 INTERACTION_NWO=o/n INTERACTION_GH="$SRGHB" bash "$HELPER" shadow-report --since "$SRW0" 2>&1); RC=$?
  VERD=$(printf '%s\n' "$OUT" | tail -n 1)
}
V() { sr_run; check "$1" "$VERD" "$2"; [ "$VERD" = "$2" ] || printf '%s\n' "$OUT" | grep '^INCOMPLETE\|^MISS\|^criterion (c)' | head -n 4 | cut -c1-240; }
gmod() { awk -F'\t' -v OFS='\t' "$2 { $3 } { print }" "$SRG" > "$SRG.new" && mv "$SRG.new" "$SRG"; }
smod() { awk -F'\t' -v OFS='\t' "$1 { $2 } { print }" "$SRS" > "$SRS.new" && mv "$SRS.new" "$SRS"; }
gdel_() { awk -F'\t' "!($1)" "$SRG" > "$SRG.new" && mv "$SRG.new" "$SRG"; }
sdel_() { awk -F'\t' "!($1)" "$SRS" > "$SRS.new" && mv "$SRS.new" "$SRS"; }
mk_call() { SRCUR=$(($4 - 1)); sr_eval "$1" "$2" "$3" "$(hh "$3")" call; }

echo "== CB27 shadow-report cohort and criterion =="
base_fx 30 60
sr_run
check "CB27 clean cohort PASS" "$VERD" "SHADOW PASS"; check "CB27 PASS exit" "$RC" 0
contains "CB27 prints E and D" "$OUT" "E=60 D=60"
contains "CB27 prints shadow merges" "$OUT" "shadow merges: 30"
contains "CB27 prints ungated" "$OUT" "ungated merges: 0"
contains "CB27 prints static-base differences" "$OUT" "static-base differences: 0"
contains "CB27 prints category numerators over E" "$OUT" "category over E: pass 60/60"
contains "CB27 prints category numerators over D" "$OUT" "category over D: pass 60/60"
contains "CB27 prints deciding tip checks" "$OUT" "deciding tip checks: main-moved-at-merge=0"
contains "CB27 prints non-deciding" "$OUT" "non-deciding: moved=0"
contains "CB27 prints evidence counts" "$OUT" "evidence over E: ok=60 none=0 partial=0"
mog_late() {
  local p=$1 disp=$2 h t
  h=$(hh "$p"); sr_eval merge-on-green "m$p" "$p" "$h" early; t=$SRCUR
  rl "$t" merge-on-green "m$p" "$p" "$h" late-tip shadow moved - -
  SRCUR=$((t + 1)); sr_eval merge-on-green "m$p" "$p" "$h" late INTERACTION "$disp" "$F1" would-refuse needs-proof
  t=$SRCUR
  rl "$t" merge-on-green "m$p" "$p" "$h" final shadow pass - -
  rl "$((t + 4))" merge-on-green "m$p" "$p" "$h" outcome - merged - "uncertain@$((t + 2))" "$h"
  sr_gh "$p" "$((t + 3))" "$h"; SRCUR=$((t + 6))
}
base_fx 29 57; mog_late 400 needs-proof; fl_put "$F1"
V "CB27 early pass, late INTERACTION would-refuse with its own floor" "SHADOW PASS"
contains "CB27 late floor checked, merge count 30" "$OUT" "shadow merges: 30"
base_fx 29 57; mog_late 400 unrelated; fl_put "$F1"
V "CB27 late deciding disposition unrelated is a MISS" "SHADOW MISS"
contains "CB27 (a) 1/E" "$OUT" "criterion (a) merge-or-proof on unrelated: 1/"
base_fx 29 57; mog_late 400 needs-proof
V "CB27 late floor without a floors file is a MISS under (b)" "SHADOW MISS"
base_fx 30 60; h=$(hh 7000); sr_sid; A1=$SRSID; sr_sid; A2=$SRSID; EVX=x1.$((SRE + 1))
sr_st "$SRCUR" 7000 "$h" "$EVX" "$A1" INTERACTION needs-proof "$F1" "@$F1"; sr_st "$SRCUR" 7000 "$h" "$EVX" "$A2" DISJOINT unrelated - -
XPR=7000 xe pass - shadow "$A1/INTERACTION/$F1,$A2/DISJOINT/-" ok DISJOINT unrelated - call x1
V "CB27 two-sid evaluation whose intermediate INTERACTION floor is unrecoverable" "SHADOW MISS"
fl_put "$F1"; V "CB27 the same with its floors file" "SHADOW PASS"
base_fx 30 30; xe would-refuse blocked-retry:gate-timeout shadow - none - - -
V "CB27 pre-status gate-timeout, |D| = 31, MISS" "SHADOW MISS"
contains "CB27 3.2 percent" "$OUT" "1/31 (3.2 %)"
base_fx 30 60; xe would-refuse blocked-retry:gate-timeout shadow - none - - -
V "CB27 pre-status gate-timeout, |D| = 61, PASS" "SHADOW PASS"
contains "CB27 counted under re-run" "$OUT" "re-run 1/61"
partial_fx() {
  base_fx 30 60; sr_sid; PS=$SRSID; XPR=7001
  sr_st "$SRCUR" 7001 "$(hh 7001)" "x2.$((SRE + 1))" "$PS" INTERACTION needs-proof "$F1" "@$F1"
  xe would-refuse blocked-retry:gate-timeout shadow "$PS/INTERACTION/$F1" partial - - - call x2
}
partial_fx; fl_put "$F1"; V "CB27 partial evaluation with a recoverable floor" "SHADOW PASS"
partial_fx; V "CB27 partial evaluation with an unrecoverable floor" "SHADOW MISS"
partial_fx; fl_put "$F1"; sdel_ "\$18 == \"$PS\""; V "CB27 partial evaluation whose completed sid is not in the status log" "SHADOW INCOMPLETE"
base_fx 30 60; rl "$SRCUR" merge-on-green m400 7002 "$(hh 7002)" late-tip unknown refuse gate-unavailable -
V "CB27 late-tip refuse gate-unavailable is a decision under unavailable" "SHADOW PASS"
contains "CB27 unavailable 1/61" "$OUT" "unavailable 1/61"
base_fx 30 60; pm_cb27() { SRCUR=$((SRT0 + 50000)); mk_call pr-merge pm600 600 "$SRCUR"; rl "$((SRGAT + 2))" pr-merge pm600 600 "$(hh 600)" retry-late-tip shadow pass - -; rl "$((SRGAT + 5))" pr-merge pm600 600 "$(hh 600)" outcome - merged - "uncertain@$((SRGAT + 1)),uncertain@$((SRGAT + 3))" "$(hh 600)"; sr_gh 600 "$((SRGAT + 4))" "$(hh 600)"; }
pm_cb27
V "CB27 a pr-merge run's passing retry-late-tip is not in D" "SHADOW PASS"
contains "CB27 D counts only the call" "$OUT" "D=61"
contains "CB27 tip-pass counted separately" "$OUT" "tip-pass=1"
base_fx 30 60; xe would-refuse main-moved-at-merge shadow - - - - - final; xe would-refuse main-moved-at-merge shadow - - - - - final
rl "$SRCUR" merge-on-green m401 7003 "$(hh 7003)" late-tip shadow moved - -; rl "$SRCUR" merge-on-green m401 7003 "$(hh 7003)" retry-late-tip shadow moved - -
V "CB27 two final main-moved-at-merge among |D| = 62 is a MISS" "SHADOW MISS"
contains "CB27 deciding tip checks printed" "$OUT" "main-moved-at-merge=2"
contains "CB27 moved lines counted apart" "$OUT" "moved=2"
contains "CB27 3.2 percent of 62" "$OUT" "2/62 (3.2 %)"
base_fx 30 60; xe would-refuse gate-unavailable unknown - none - - -
V "CB27 unknown-phase evaluation counted under unavailable" "SHADOW PASS"
base_fx 30 60; xe would-refuse gate-unavailable unknown - ok - - -
V "CB27 the same with a forged ok" "SHADOW INCOMPLETE"
base_fx 30 60; glw "$SRCUR" sweep sk - call 7004 "$(hh 7004)" - skip - - - - - - - -
gmod 1 '$3 == "p1" && $5 == "call"' '$20 = 1'
V "CB27 skip and dry lines are in no count" "SHADOW PASS"
contains "CB27 dry excluded from D" "$OUT" "D=59"
base_fx 30 60; gmod 1 '$3 == "s101" && $5 == "call"' '$14 = "ffffffffffffffffffffffffffffffffffffffff"'
V "CB27 a static base different from live is counted, not refused" "SHADOW PASS"
contains "CB27 static-base difference" "$OUT" "static-base differences: 1"
cb27_ev() {
  base_fx 30 60; XPR=7010; local pr=7010 h; h=$(hh 7010)
  case "$1" in
    disagree) xe would-refuse blocked-retry:gate-abnormal:target-disagreement shadow - "$2" - - - ;;
    framing) xe would-refuse blocked-retry:gate-abnormal:framing shadow - "$2" - - - ;;
    phase) sr_sid; xe would-refuse blocked-retry:gate-abnormal:phase-mismatch shadow "!$SRSID" "$2" - - - ;;
    fetch) sr_sid; xe would-refuse blocked-retry:fetch shadow "=$SRSID" ok - - - ;;
    queued) sr_sid; sr_st "$SRCUR" "$pr" "$h" x9.$((SRE + 1)) "$SRSID" INTERACTION needs-proof "$F1" "@$F1"; xe would-refuse blocked-retry:gate-timeout shadow "~$SRSID/INTERACTION/$F1" "$2" - - - call x9 ;;
    helper) sr_sid; xe would-refuse blocked-retry:helper-missing shadow "$SRSID/DISJOINT/-" "$2" - - - ;;
    passq) sr_sid; xe pass - shadow "~$SRSID/DISJOINT/-,!$SRSID" ok - - - ;;
    cread) xe would-refuse blocked-retry:gate-abnormal:capture-read shadow - missing - - - ;;
    csize) xe would-refuse blocked-retry:gate-abnormal:capture-size shadow - missing - - - ;;
  esac
}
cb27_ev disagree none; V "CB27 target-disagreement, no status (none)" "SHADOW PASS"
cb27_ev framing none; V "CB27 framing, no sid (none)" "SHADOW PASS"
cb27_ev phase partial; V "CB27 phase-mismatch after a started-only status (partial)" "SHADOW PASS"
cb27_ev fetch; V "CB27 fetch refusal ended before classifying (=sid, ok)" "SHADOW PASS"
contains "CB27 fetch counted under re-run" "$OUT" "re-run 1/61"
cb27_ev queued partial; fl_put "$F1"; V "CB27 classified-only INTERACTION floor present" "SHADOW PASS"
cb27_ev queued partial; V "CB27 classified-only INTERACTION floor removed" "SHADOW MISS"
cb27_ev disagree ok; V "CB27 forged ok on target-disagreement" "SHADOW INCOMPLETE"
cb27_ev framing ok; V "CB27 forged ok on framing" "SHADOW INCOMPLETE"
cb27_ev phase ok; V "CB27 forged ok on phase-mismatch" "SHADOW INCOMPLETE"
cb27_ev queued ok; fl_put "$F1"; V "CB27 forged ok on a classified-only partial" "SHADOW INCOMPLETE"
cb27_ev helper none; V "CB27 helper-missing with a sid and none" "SHADOW INCOMPLETE"
cb27_ev passq; V "CB27 pass with ~ and ! entries and ok" "SHADOW INCOMPLETE"
cb27_ev cread; V "CB27 capture-read (missing) is never none" "SHADOW INCOMPLETE"
cb27_ev csize; V "CB27 capture-size (missing)" "SHADOW INCOMPLETE"
base_fx 30 60; sr_sid; XPR=7011; sr_st "$SRCUR" 7011 "$(hh 7011)" "x1.$((SRE + 1))" "$SRSID" INTERACTION needs-proof - -
xe would-refuse needs-proof shadow "$SRSID/INTERACTION/-" ok INTERACTION needs-proof - call x1
V "CB27 empty INTERACTION floor needs no floors file" "SHADOW PASS"
base_fx 30 60; sr_sid; XPR=7011; xe would-refuse blocked-retry:gate-timeout shadow "~$SRSID/INTERACTION/-" partial - - - call x1
V "CB27 classified-only empty floor with no status line" "SHADOW PASS"
base_fx 30 60; sr_sid; XPR=7011; sr_st "$SRCUR" 7011 "$(hh 7011)" "x1.$((SRE + 1))" "$SRSID" INTERACTION needs-proof "$F1" "@$F1"
xe would-refuse blocked-retry:gate-timeout shadow "~$SRSID/INTERACTION/-" partial - - - call x1
V "CB27 empty floor entry whose status line has a hash" "SHADOW INCOMPLETE"

echo "== CB28 reason categories =="
cat28() { check "CB28 $1 / $2 -> $3" "$(interaction_reason_category "$1" "$2")" "$3"; }
cat28 pass - pass; cat28 skip - pass; cat28 merged - pass; cat28 moved - moved
cat28 not-merged policy-refused outcome; cat28 unconfirmed merge-state-query-failed outcome
cat28 refuse gate-unavailable unavailable; cat28 would-refuse gate-unavailable unavailable
for r in blocked-retry blocked-retry:gate-timeout blocked-retry:gate-abnormal:framing blocked-retry:gate-abnormal:target-disagreement blocked-retry:target-unknown blocked-retry:timeout-tool-missing blocked-retry:helper-missing blocked-retry:status-7 blocked-retry:fetch main-moving main-moved-at-merge blocked-retry:tip-unreadable no-validated-tip; do cat28 would-refuse "$r" re-run; done
for r in needs-proof interaction proof fail conflict blocked-budget blocked-env blocked-structural unproven:proof-mismatch blocked-retryx; do cat28 would-refuse "$r" merge-or-proof; done
cat28 would-refuse bogus unrecognized
base_fx 30 46
sr_sid; S1_=$SRSID; sr_sid; S2_=$SRSID; XPR=7020; sr_st "$SRCUR" 7020 "$(hh 7020)" "x1.$((SRE + 1))" "$S1_" DISJOINT unrelated - -; sr_st "$SRCUR" 7020 "$(hh 7020)" "x1.$((SRE + 1))" "$S2_" DISJOINT unrelated - -
xe would-refuse main-moving shadow "$S1_/DISJOINT/-,$S2_/DISJOINT/-" ok DISJOINT unrelated - call x1
xe would-refuse blocked-retry:gate-timeout shadow - none - - -
xe would-refuse main-moved-at-merge shadow - - - - - final
xe would-refuse gate-unavailable unknown - none - - -
V "CB28 |D| = 50 with four non-pass lines is a MISS" "SHADOW MISS"
contains "CB28 re-run 3/50" "$OUT" "re-run 3/50"
contains "CB28 unavailable 1/50" "$OUT" "unavailable 1/50"
contains "CB28 8 percent" "$OUT" "4/50 (8.0 %)"
xe would-refuse bogus shadow - none - - -
V "CB28 an unrecognized reason is INCOMPLETE, not a MISS" "SHADOW INCOMPLETE"; check "CB28 incomplete exit" "$RC" 2

echo "== CB29 shadow-report gaps =="
base_fx 31 60; V "CB29 base fixture passes" "SHADOW PASS"; check "CB29 base 31 merges" "$(printf '%s\n' "$OUT" | grep -c '^shadow merges: 31$')" 1
base_fx 31 60; sdel_ "\$18 == \"$(printf '%d.%d.%08x' "$SRT0" 1 1)\""; V "CB29 (a) an evaluation's status line removed" "SHADOW INCOMPLETE"
base_fx 31 60; smod '$17 == "s101.1"' '$9 = "needs-proof"'; V "CB29 (c) status disposition differs from field 16" "SHADOW INCOMPLETE"
base_fx 31 60; smod '$17 == "s101.1"' '$8 = "INTERACTION"'; V "CB29 (c) status class differs from field 15" "SHADOW INCOMPLETE"
base_fx 31 60; smod '$17 == "s101.1"' '$11 = "'"$F2"'"'; V "CB29 (c) status floor hash differs" "SHADOW INCOMPLETE"
base_fx 31 60; sr_sid; sr_st "$SRCUR" 101 "$(hh 101)" s101.1 "$SRSID" DISJOINT unrelated - -; V "CB29 (d) a status line with a sid not in field 18" "SHADOW INCOMPLETE"
base_fx 31 60; printf '%s\n' "$(sed -n 1p "$SRS")" >> "$SRS"; V "CB29 (d) a sid occurring twice" "SHADOW INCOMPLETE"
base_fx 30 60; h=$(hh 7030); sr_sid; D1=$SRSID; sr_sid; D2=$SRSID; sr_sweep 131
sr_st "$SRCUR" 7030 "$h" "x1.$((SRE + 1))" "$D1" DISJOINT unrelated - -; sr_st "$SRCUR" 7030 "$h" "x1.$((SRE + 1))" "$D2" DISJOINT unrelated - -
XPR=7030 xe pass - shadow "$D1/DISJOINT/-,$D2/DISJOINT/-" ok DISJOINT unrelated - call x1
V "CB29 (d) two sids in one second reconcile cleanly" "SHADOW PASS"
base_fx 31 60; xe would-refuse needs-proof shadow - missing - - -; V "CB29 (e) evidence missing" "SHADOW INCOMPLETE"
base_fx 31 60; xe would-refuse needs-proof shadow - mismatch - - -; V "CB29 (e) evidence mismatch" "SHADOW INCOMPLETE"
base_fx 30 60; h=$(hh 701); sr_eval merge-on-green m701 701 "$h" early; t=$SRCUR
rl "$t" merge-on-green m701 701 "$h" final shadow pass - -; rl "$((t + 3))" merge-on-green m701 701 "$h" outcome - merged - "uncertain@$((t + 1))" "$h"; sr_gh 701 "$((t + 2))" "$h"
V "CB29 (f) early final outcome has no late step" "SHADOW INCOMPLETE"
base_fx 31 60; gmod 1 '$5 == "outcome" && $6 == 101' '$13 = "'"$(hh 999)"'"'; V "CB29 (g) outcome head differs from headRefOid" "SHADOW INCOMPLETE"
base_fx 31 60; gmod 1 '$5 == "outcome" && $6 == 101' '$1 = "2026-12-01T00:00:01Z"'; V "CB29 (g) outcome precedes mergedAt" "SHADOW INCOMPLETE"
base_fx 31 60; awk -F'\t' '$5 == "outcome" && $6 == 101' "$SRG" > "$SRG.dup"; cat "$SRG.dup" >> "$SRG"; V "CB29 (g) two outcome merged lines" "SHADOW INCOMPLETE"
base_fx 31 60; gmod 1 '$5 == "outcome" && $6 == 101' '$10 = "unconfirmed"; $11 = "open"; $12 = "outcome"; $13 = "-"'; V "CB29 (h2) outcome unconfirmed, merged later by the operator" "SHADOW INCOMPLETE"
base_fx 31 60; gdel_ '$5 == "outcome" && $6 == 101'; V "CB29 (h) no outcome line, matching merge" "SHADOW INCOMPLETE"
base_fx 31 60; gmod 1 '$5 == "outcome" && $6 == 101' '$10 = "not-merged"; $11 = "refused"; $12 = "outcome"; $13 = "-"; $18 = "rejected@1"'; V "CB29 (h7) both rejected, then an operator merge, is ungated" "SHADOW PASS"
contains "CB29 (h7) one ungated merge" "$OUT" "ungated merges: 1"
base_fx 31 60; gmod 1 '$5 == "outcome" && $6 == 101' '$10 = "not-merged"; $11 = "policy-refused"; $12 = "outcome"; $13 = "-"'; V "CB29 (i) not-merged policy-refused is ungated" "SHADOW PASS"
contains "CB29 (i) listed with mergedBy and reason" "$OUT" "mergedBy op not-merged: policy-refused"
pmc() {
  base_fx 31 60; local T=$((SRT0 + 20000)) h; h=$(hh 510)
  mk_call pr-merge r510 510 "$T"
  rl "$((T + 4))" pr-merge r510 510 "$h" retry-late-tip shadow pass - -
  rl "$4" pr-merge r510 510 "$h" outcome - merged - "$1" "$h"
  sr_gh 510 "$2" "$h"
}
T=$((SRT0 + 20000))
pmc "uncertain@$((T + 1)),uncertain@$((T + 7))" "$((T + 3))" x "$((T + 9))"; V "CB29 (h4a) credited to the first command, PASS kept" "SHADOW PASS"
pmc "rejected@$((T + 1)),uncertain@$((T + 7))" "$((T + 3))" x "$((T + 9))"; V "CB29 (h4b) the only command before mergedAt was rejected" "SHADOW INCOMPLETE"
pmc "uncertain@$((T + 1)),uncertain@$((T + 7))" "$((T - 5))" x "$((T + 9))"; V "CB29 (h4c) every command after mergedAt" "SHADOW INCOMPLETE"
pmc "uncertain@$((T + 1)),uncertain@$((T + 7))" "$((T + 9))" x "$((T + 10))"; V "CB29 (h4d) credited to the retry-late-tip command" "SHADOW PASS"
pmc "uncertain@$((T + 1))" "$((T + 3))" x "$((T + 9))"; V "CB29 (h4e) one verdict for two permitting validations" "SHADOW INCOMPLETE"
pmc "uncertain@$((T + 7)),uncertain@$((T + 1))" "$((T + 9))" x "$((T + 10))"; V "CB29 (h4e) start times out of order" "SHADOW INCOMPLETE"
pmc "uncertain@$((T - 3)),uncertain@$((T + 7))" "$((T + 9))" x "$((T + 10))"; V "CB29 (h4e) a command before its permitting validation" "SHADOW INCOMPLETE"
M=$((T + 5))
pmc "rejected@$M,uncertain@$M" "$M" x "$((M + 2))"; V "CB29 (h9a) two tied commands" "SHADOW INCOMPLETE"
pmc "uncertain@$M,rejected@$M" "$M" x "$((M + 2))"; V "CB29 (h9b) two tied commands, reversed" "SHADOW INCOMPLETE"
pmc "uncertain@$((T + 1)),uncertain@$M" "$M" x "$((M + 2))"; V "CB29 (h9c) a tied command after an earlier one" "SHADOW INCOMPLETE"
pmc "uncertain@$M,uncertain@$((M + 3))" "$M" x "$((M + 5))"; V "CB29 (h9e) the first tied command is credited" "SHADOW PASS"
swc() {
  base_fx 31 60; local h; h=$(hh 520); mk_call sweep s520 520 "$T"
  [ "$3" = none ] || rl "$3" sweep s520 520 "$h" outcome - merged - "$1" "$h"
  sr_gh 520 "$2" "$h"
}
swc "uncertain@$((T + 1))" "$((T + 1))" "$((T + 4))"; V "CB29 (h9d) a lone tied command is a shadow merge" "SHADOW PASS"
swc "rejected@$((T + 1))" "$((T + 1))" "$((T + 4))"; V "CB29 (h9f) a lone tied rejected command" "SHADOW INCOMPLETE"
swc x "$T" none; V "CB29 (h10) a permitting call at mergedAt with no receipt" "SHADOW INCOMPLETE"
swc x "$((T - 5))" none; V "CB29 (n) permitting validation after mergedAt and no receipt is ungated" "SHADOW PASS"
base_fx 31 60; sr_gh 530 "$((T + 1))" "$(hh 530)"; V "CB29 (n) a merged PR with no station line is ungated" "SHADOW PASS"
contains "CB29 (n) listed" "$OUT" "ungated PR 530"
base_fx 31 60; mk_call pr-merge r540 540 "$T"; XPR=540 xe refuse gate-unavailable unknown - none - - - retry-late r540
rl "$((T + 6))" pr-merge r540 540 "$(hh 540)" outcome - merged - "uncertain@$((T + 1))" "$(hh 540)"; sr_gh 540 "$((T + 3))" "$(hh 540)"
V "CB29 (h8) a refused retry-late after a permitted call, credited to the call" "SHADOW PASS"
contains "CB29 (h8) 32 shadow merges" "$OUT" "shadow merges: 32"
base_fx 31 60; mk_call pr-merge r541 541 "$T"; XPR=541 xe refuse gate-unavailable unknown - none - - - retry-late r541; sr_gh 541 "$((T + 3))" "$(hh 541)"
V "CB29 (h6) a lost receipt after a permitted call and a refused second check" "SHADOW INCOMPLETE"
base_fx 31 60; mk_call pr-merge r542 542 "$T"; h=$(hh 542)
SRCUR=$((T + 5)); sr_eval pr-merge r542 542 "$h" retry-late; rl "$((T + 10))" pr-merge r542 542 "$h" outcome - merged - "uncertain@$((T + 1)),uncertain@$((T + 7))" "$h"; sr_gh 542 "$((T + 9))" "$h"
V "CB29 (j) call retry-late outcome counts once" "SHADOW PASS"
base_fx 31 60; mk_call pr-merge r543 543 "$T"; h=$(hh 543); rl "$((T + 4))" pr-merge r543 543 "$h" retry-late-tip shadow moved - -
SRCUR=$((T + 4)); sr_eval pr-merge r543 543 "$h" retry-late; rl "$((T + 10))" pr-merge r543 543 "$h" outcome - merged - "uncertain@$((T + 1)),uncertain@$((T + 7))" "$h"; sr_gh 543 "$((T + 9))" "$h"
V "CB29 (j) the pr-merge second-attempt form call retry-late-tip retry-late outcome" "SHADOW PASS"
mog_retry() {
  base_fx 31 60; local p=550 h t; h=$(hh 550); sr_eval merge-on-green m550 550 "$h" early; t=$SRCUR
  rl "$t" merge-on-green m550 550 "$h" late-tip shadow pass - -; rl "$((t + 1))" merge-on-green m550 550 "$h" final shadow pass - -
  rl "$((t + 3))" merge-on-green m550 550 "$h" retry-late-tip shadow moved - -; SRCUR=$((t + 4)); sr_eval merge-on-green m550 550 "$h" retry-late; t=$SRCUR
  rl "$t" merge-on-green m550 550 "$h" retry-final shadow pass - -
  rl "$((t + 5))" merge-on-green m550 550 "$h" outcome - merged - "uncertain@$((t - 3)),uncertain@$((t + 2))" "$h"; sr_gh 550 "$((t + 4))" "$h"
}
mog_retry; V "CB29 (k) a merge-on-green retry run counts once" "SHADOW PASS"
contains "CB29 (k) 32 shadow merges" "$OUT" "shadow merges: 32"
base_fx 31 60; gmod 1 '$3 == "s101" && $5 == "call"' '$8 = "enforce"'; V "CB29 (l) a decision with phase enforce" "SHADOW INCOMPLETE"
base_fx 31 60; gmod 1 '$3 == "s101" && $5 == "call"' '$8 = "-"'; V "CB29 (l) a call line with phase - and result pass" "SHADOW INCOMPLETE"
base_fx 31 60; printf 'junk\tline\n' >> "$SRG"; V "CB29 (o) a malformed gate line" "SHADOW INCOMPLETE"
base_fx 31 60; : > "$TOP/sr-ghfail"; V "CB29 (o) a failed GitHub read" "SHADOW INCOMPLETE"; rm -f "$TOP/sr-ghfail"
base_fx 31 60; gdel_ '$3 == "old"'; V "CB29 (m) the earliest retained line is later than W0" "SHADOW INCOMPLETE"
rot() {
  base_fx 31 60; GEN="gate.log.20261130T000000Z"; mv "$SRG" "$SRL/$GEN"
  printf '# prev=%s lines=%s sha256=%s\n' "$GEN" "$(wc -l < "$SRL/$GEN" | tr -d ' ')" "$(sha_in < "$SRL/$GEN")" > "$SRG"
}
rot; V "CB29 (m) a valid generation chain passes" "SHADOW PASS"
rot; printf 'x\n' >> "$SRL/$GEN"; V "CB29 (m) a generation whose hash differs" "SHADOW INCOMPLETE"
rot; rm -f "$SRL/$GEN"; V "CB29 (m) a missing generation" "SHADOW INCOMPLETE"
base_fx 29 60; V "CB29 (p) 29 shadow merges is a MISS on count" "SHADOW MISS"
r_fx() { base_fx 31 60; XPR=7040; RH=$(hh 7040); sr_sid; RS=$SRSID; }
r_fx; sr_st "$SRCUR" 7040 "$RH" "x1.$((SRE + 1))" "$RS" INTERACTION needs-proof "$F1" "$FS_LIST"; xe would-refuse blocked-retry:gate-timeout shadow "~$RS/INTERACTION/$F1" partial - - - call x1
V "CB29 (r1) classified-only with a matching status line" "SHADOW PASS"
r_fx; fl_put "$F1"; xe would-refuse blocked-retry:gate-timeout shadow "~$RS/INTERACTION/$F1" partial - - - call x1; V "CB29 (r2) classified-only, no status line, floors file" "SHADOW PASS"
r_fx; xe would-refuse blocked-retry:gate-timeout shadow "~$RS/INTERACTION/$F1" partial - - - call x1; V "CB29 (r2) the floors file removed is a MISS" "SHADOW MISS"
r_fx; sr_st "$SRCUR" 7040 "$RH" "x1.$((SRE + 1))" "$RS" DISJOINT unrelated - -; xe would-refuse blocked-retry:gate-abnormal:phase-mismatch shadow "!$RS" partial - - - call x1; V "CB29 (r3) a status line for a started-only sid" "SHADOW INCOMPLETE"
r_fx; fl_put "$F1"; sr_st "$SRCUR" 7040 "$RH" "x1.$((SRE + 1))" "$RS" DISJOINT unrelated - -; xe would-refuse blocked-retry:gate-timeout shadow "~$RS/INTERACTION/$F1" partial - - - call x1; V "CB29 (r3) a classified-only sid whose status line has another class" "SHADOW INCOMPLETE"
r_fx; xe would-refuse blocked-retry:gate-abnormal:phase-mismatch shadow "!$RS" partial - - - call x1; V "CB29 (r4) a started-only sid with no status line" "SHADOW PASS"
r_fx; xe would-refuse blocked-retry:gate-timeout shadow "?$RS" missing - - - call x1; V "CB29 (r5) a classifying sid, missing" "SHADOW INCOMPLETE"
r_fx; xe would-refuse blocked-retry:gate-timeout shadow "?$RS" partial - - - call x1; V "CB29 (r5) a classifying sid forged partial" "SHADOW INCOMPLETE"
r_fx; sr_st "$SRCUR" 7040 "$RH" "nowhere.1" "$RS" DISJOINT unrelated - -; V "CB29 (r5) an orphan status-log line" "SHADOW INCOMPLETE"
r_fx; fl_put "$F1"; sr_st "$SRCUR" 7040 "$RH" "x1.$((SRE + 1))" "$RS" DISJOINT unrelated - -; xe pass - shadow "$RS/INTERACTION/$F1" ok INTERACTION needs-proof "$F1" call x1; V "CB29 (r6) a completed entry whose status line has another class" "SHADOW INCOMPLETE"
r_fx; sr_st "$SRCUR" 7040 "$RH" "x1.$((SRE + 1))" "$RS" DISJOINT unrelated - -; xe would-refuse blocked-retry:fetch shadow "=$RS" ok - - - call x1; V "CB29 (r7) =sid with a status line" "SHADOW INCOMPLETE"
r_fx; xe would-refuse blocked-retry:fetch shadow "=$RS" ok - - - call x1; V "CB29 (r7) =sid with no status line" "SHADOW PASS"
base_fx 40 80; V "CB29 (q) 40 clean merges, |D| = 80" "SHADOW PASS"
base_fx 40 80; sdel_ "\$18 == \"$(printf '%d.%d.%08x' "$SRT0" 1 1)\""; V "CB29 (q) one lost status line in a large cohort" "SHADOW INCOMPLETE"
base_fx 40 80; gdel_ '$5 == "outcome" && $6 == 102'; V "CB29 (q) one lost receipt in a large cohort" "SHADOW INCOMPLETE"

echo "== CB24 real status through the real gate through interaction_call =="
REAL_GIT24=$(command -v git); SHIM24="$TOP/shim24"; mkdir -p "$SHIM24"
export REAL_GIT24 MODE24="$TOP/mode24" ADV24="$TOP/adv24.sh" RO24="$TOP/ro24"
cat > "$SHIM24/git" <<'EOS'
#!/bin/sh
mode=$(cat "$MODE24" 2> /dev/null)
for a in "$@"; do
  case "$a" in
    fetch) [ "$mode" != fetch-fail ] || exit 1 ;;
    refs/heads/main)
      case "$mode" in
        ls-fail) exit 1 ;;
        advance|advance-ro)
          if [ ! -e "$MODE24.done" ]; then
            : > "$MODE24.done"; sh "$ADV24"
            [ "$mode" != advance-ro ] || chmod a-w "$(cat "$RO24")" # read-sink-ok: a fixture file this suite wrote
          fi ;;
      esac ;;
  esac
done
exec "$REAL_GIT24" "$@"
EOS
chmod +x "$SHIM24/git"
printf '#!/bin/sh\nexit 1\n' > "$TOP/gh-fail24.sh"; chmod +x "$TOP/gh-fail24.sh"
cb24_fx() {
  local f
  fx_new
  mkdir -p "$SEED/scripts/lib" "$SEED/scripts/handover/chief-kit"
  for f in git-clean himmel-tmp timeout-bin handover-path interaction-gate interaction-call gh-read; do cp "$SRC/scripts/lib/$f.sh" "$SEED/scripts/lib/"; done
  : > "$SEED/scripts/handover/chief-kit/go.sh"
  fx_seal
  fx_co pr1
  case "$1" in
    disjoint) fx_append scripts/x/other.sh '# h'; fx_pr 1; fx_main; fx_append scripts/y/b.sh '# b'; fx_push_main "main edits b.sh" ;;
    interaction) inv_h; fx_pr 1; fx_main; inv_m; fx_push_main "main adds b" ;;
    twostep) inv_h; fx_pr 1; fx_main; fx_append scripts/y/b.sh '# b'; fx_push_main "main edits b.sh" ;;
  esac
  git -C "$ANCHOR" remote set-url origin https://github.com/o/n.git
  printf '[url "%s"]\n\tinsteadOf = https://github.com/o/n.git\n' "$ORIGIN" > "$TOP/gh24.gitconfig"
  printf '#!/bin/sh\nsed -i.bak "s/^:; echo spacer8.*/&\\nROW b/" "%s/scripts/hooks/test-inv.sh"; rm -f "%s/scripts/hooks/test-inv.sh.bak"\n"%s" -C "%s" add -A\n"%s" -C "%s" commit -q -m adv\n"%s" -C "%s" push -q origin HEAD:main\n"%s" -C "%s" pull -q --ff-only\n' \
    "$SEED" "$SEED" "$REAL_GIT24" "$SEED" "$REAL_GIT24" "$SEED" "$REAL_GIT24" "$SEED" "$REAL_GIT24" "$ANCHOR" > "$ADV24"
  : > "$MODE24"; rm -f "$MODE24.done"
}
cb24_env() {
  export GIT_CONFIG_GLOBAL="$TOP/gh24.gitconfig" HIMMEL_INTERACTION_ANCHOR="$ANCHOR" HIMMEL_TEST=1 INTERACTION_GH="$TOP/gh-fail24.sh" HANDOVER_DIR="$SRH"
  sed -i.bak "s/^INTERACTION_GATE=.*/INTERACTION_GATE=$1/" "$ANCHOR/scripts/lib/interaction-gate.sh"; rm -f "$ANCHOR/scripts/lib/interaction-gate.sh.bak"
  . "$ANCHOR/scripts/lib/interaction-call.sh"
}
cb24_end() { export GIT_CONFIG_GLOBAL=/dev/null HANDOVER_DIR="$TOP/handover"; unset HIMMEL_INTERACTION_ANCHOR HIMMEL_TEST INTERACTION_GH; chmod -R u+w "$SRH" 2> /dev/null; }
g24() { awk -F'\t' -v f="$1" 'END { print $f }' "$SRG"; }
cb24_call() {
  CB24N=$((CB24N + 1)); CB24RUN="1700000000.$CB24N"
  PATH="$SHIM24:$PATH" interaction_call sweep "$CB24RUN" call o/n 1 "$H" main 25 2> "$TOP/err24"; CB24RC=$?
}
cb24_merge() {
  local c; c=$(date +%s)
  interaction_receipt sweep "$CB24RUN" 1 "$H" "uncertain@$c" merged "" "$H"
  sr_gh 1 "$c" "$H" op
}
CB24N=0
cb24_fx disjoint; base_fx 29 59; cb24_env shadow
refs24=$(git -C "$ANCHOR" for-each-ref); objs24=$(git -C "$ANCHOR" count-objects -v | sed -n '/^count:/p;/^in-pack:/p')
cb24_call
check "CB24 unrelated rc" "$CB24RC" 0; check "CB24 unrelated result" "$IC_RESULT" pass
check "CB24 unrelated live is 40 hex" "$(printf '%s' "$IC_LIVE" | grep -cE '^[0-9a-f]{40}$')" 1
check "CB24 unrelated fields 15-17" "$(g24 15) $(g24 16) $(g24 17)" "DISJOINT unrelated -"
check "CB24 unrelated one sid" "$(g24 18 | grep -c ,)" 0
check "CB24 unrelated the sid is on exactly one status line" "$(grep -c "$(g24 18 | cut -d/ -f1)" "$SRS")" 1
check "CB24 unrelated evidence" "$(g24 19)" ok
cb24_merge; V "CB24 unrelated, with its merge, over a clean cohort" "SHADOW PASS"
check "CB25 CB24 call and report leave the anchor refs unchanged" "$(git -C "$ANCHOR" for-each-ref)" "$refs24"
check "CB25 CB24 call and report leave the anchor objects unchanged" "$(git -C "$ANCHOR" count-objects -v | sed -n '/^count:/p;/^in-pack:/p')" "$objs24"
cb24_end

cb24_fx interaction; base_fx 29 59; cb24_end; cb24_env shadow; hx prove 1 "$H"
cb24_call
check "CB24 material shadow rc" "$CB24RC" 0; check "CB24 material shadow result" "$IC_RESULT" would-refuse; check "CB24 material reason" "$IC_REASON" fail
check "CB24 material fields 15-17" "$(g24 15) $(g24 16) $(g24 17)" "INTERACTION material $FSHA"; check "CB24 material evidence" "$(g24 19)" ok
sed -i.bak "s/^INTERACTION_GATE=.*/INTERACTION_GATE=enforce/" "$ANCHOR/scripts/lib/interaction-gate.sh"; rm -f "$ANCHOR/scripts/lib/interaction-gate.sh.bak"
cb24_call
check "CB24 material enforce rc" "$CB24RC" 30; check "CB24 material enforce result" "$IC_RESULT" refuse
cb24_end

cb24_two() {
  cb24_fx twostep; base_fx "$1" 59; cb24_env shadow
  printf '%s\n' "$SRS" > "$RO24"
  printf '%s\n' "$2" > "$MODE24"
  cb24_call
}
cb24_two 29 advance
check "CB24 two-status result" "$IC_RESULT" would-refuse; check "CB24 two-status reason" "$IC_REASON" interaction
check "CB24 two-status lists two sids" "$(g24 18 | tr ',' '\n' | grep -c .)" 2
check "CB24 two-status deciding fields" "$(g24 15) $(g24 16)" "INTERACTION needs-proof"
check "CB24 two-status evidence" "$(g24 19)" ok
SID_A=$(g24 18 | cut -d, -f1 | cut -d/ -f1); SID_B=$(g24 18 | cut -d, -f2 | cut -d/ -f1)
check "CB24 two-status first record differs" "$(awk -F'\t' -v s="$SID_A" '$18 == s { print $8 " " $9 }' "$SRS")" "DISJOINT unrelated"
check "CB24 two-status second record" "$(awk -F'\t' -v s="$SID_B" '$18 == s { print $8 " " $9 " " $11 }' "$SRS")" "INTERACTION needs-proof $(g24 17)"
CTRL24="$IC_RESULT $CB24RC $(g24 15) $(g24 16) $(g24 17) $(g24 19)"
cb24_merge; V "CB24 two-status evaluation over a clean cohort" "SHADOW PASS"
cb24_end
cb24_two 30 advance-ro
check "CB24 read-only second append: same outcome and deciding fields" "$IC_RESULT $CB24RC $(g24 15) $(g24 16) $(g24 17) $(g24 19)" "$CTRL24"
check "CB24 read-only second append: both sids listed" "$(g24 18 | tr ',' '\n' | grep -c .)" 2
check "CB24 read-only second append: only the first record" "$(grep -c . "$SRS")" 60
cb24_merge; V "CB24 read-only second append makes the report INCOMPLETE" "SHADOW INCOMPLETE"
cb24_end

cb24_one() {
  cb24_fx disjoint; base_fx 29 59
  [ "$1" != head-moved ] || { OLDH=$H; fx_co pr1b; fx_append scripts/x/other.sh '# again'; fx_pr 1; H=$OLDH; }
  cb24_env shadow; printf '%s\n' "$1" > "$MODE24"
  cb24_call
}
cb24_one fetch-fail
check "CB24 f1 reason" "$IC_REASON" blocked-retry:fetch; check "CB24 f1 sid is =<sid>" "$(g24 18 | cut -c1)" "="
check "CB24 f1 fields 15-17" "$(g24 15) $(g24 16) $(g24 17)" "- - -"; check "CB24 f1 evidence" "$(g24 19)" ok
check "CB24 f1 no status line for the sid" "$(grep -c "$(g24 18 | cut -c2-)" "$SRS")" 0
check "CB24 f1 no floors file" "$(find "$SRL/floors" -type f | wc -l | tr -d ' ')" 0
cb24_merge; V "CB24 f1 over a clean cohort" "SHADOW PASS"; contains "CB24 f1 counted under re-run" "$OUT" "re-run 1/60"
sr_st "$SRCUR" 1 "$H" "$CB24RUN.1" "$(g24 18 | cut -c2-)" DISJOINT unrelated - -; V "CB24 f1 with a forged status line" "SHADOW INCOMPLETE"
cb24_end
cb24_one ls-fail
check "CB24 f2 reason" "$IC_REASON" blocked-retry:fetch; check "CB24 f2 sid" "$(g24 18 | cut -d/ -f2-)" "DISJOINT/-"
check "CB24 f2 fields 15-17" "$(g24 15) $(g24 16) $(g24 17)" "DISJOINT unrelated -"; check "CB24 f2 evidence" "$(g24 19)" ok
check "CB24 f2 one status line for the sid" "$(grep -c "$(g24 18 | cut -d/ -f1)" "$SRS")" 1
cb24_merge; V "CB24 f2 over a clean cohort" "SHADOW PASS"; contains "CB24 f2 counted under re-run" "$OUT" "re-run 1/60"
cb24_end
cb24_one head-moved
check "CB24 f3 reason" "$IC_REASON" blocked-retry:fetch; check "CB24 f3 sid" "$(g24 18 | cut -d/ -f2-)" "UNKNOWN/-"
check "CB24 f3 fields 15-17" "$(g24 15) $(g24 16) $(g24 17)" "UNKNOWN unproven:blocked-retry:fetch -"; check "CB24 f3 evidence" "$(g24 19)" ok
check "CB24 f3 one status line, class UNKNOWN" "$(grep -c "$(g24 18 | cut -d/ -f1)" "$SRS")" 1
check "CB24 f3 status line disposition" "$(awk -F'\t' 'END { print $8 " " $9 }' "$SRS")" "UNKNOWN unproven:blocked-retry:fetch"
cb24_merge; V "CB24 f3 over a clean cohort" "SHADOW PASS"; contains "CB24 f3 counted under re-run" "$OUT" "re-run 1/60"
cb24_end

echo
[ "$fails" -eq 0 ] && { echo "OK: all cases passed"; exit 0; }
echo "FAIL: $fails case(s) failed"; exit 1
