#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # A && B || C is the check idiom; fixture suite bodies are single-quoted on purpose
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

echo "== caller refusal =="
witness_pair
HIMMEL_CONSOLE_LEG=1 hx prove 1 "$H"
check "(auth) a console leg is refused" "$RC" 3
HIMMEL_CONSOLE_RELAY=1 hx prove 1 "$H"
check "(auth) a relay is refused" "$RC" 3

echo
[ "$fails" -eq 0 ] && { echo "OK: all cases passed"; exit 0; }
echo "FAIL: $fails case(s) failed"; exit 1
