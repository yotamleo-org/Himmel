#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2031,SC2034,SC2329  # A && B || C is the check idiom; fixture suite bodies are single-quoted on purpose; the suites read these names
# scripts/handover/chief-kit/fixtures/interaction-suite-fixture.sh - the throwaway git
# fixtures and check helpers shared by test-current-base-interaction.sh and
# test-current-base-interaction-report.sh. Sourced, never run: the caller sets HERE, SRC and HELPER.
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
