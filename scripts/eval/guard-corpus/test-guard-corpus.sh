#!/usr/bin/env bash
# scripts/eval/guard-corpus/test-guard-corpus.sh - suite for gen + diff
# Proves:
#   1. gen is deterministic (same seed + seeds file => same bytes)
#   2. diff flags a planted base-deny/head-allow row, using two tiny STUB hooks
#      (never a real hook)
#   3. diff flags a planted slow stub as a TIMEOUT RISK
#   4. neither tool ever execs a generated command (a sentinel-file assertion)
#   5. gen --seeds-file applies transforms to a supplied (benign) seed
#
# The stub hooks here deny on a harmless sentinel token so no attack string is
# authored. Run via:
#   bash scripts/quiet-run.sh suite -- bash scripts/eval/guard-corpus/test-guard-corpus.sh
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
GEN="$HERE/gen"
DIFF="$HERE/diff"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/guard-corpus-test.XXXXXX")" || {
  echo "mktemp -d failed" >&2; exit 1; }
OFFROOT=""
trap 'rm -rf "$TMP" ${OFFROOT:+"$OFFROOT"}' EXIT
export HIMMEL_EVAL_RUNS_LEDGER="$TMP/eval-runs.jsonl"
export GUARD_CORPUS_TIMEOUT_RUN=120

STAGE="$TMP/stage"
STAGED_PAIRS=("$HERE/diff:$STAGE/scripts/eval/guard-corpus/diff"
              "$HERE/gen:$STAGE/scripts/eval/guard-corpus/gen"
              "$HERE/../lib/eval_runs.py:$STAGE/scripts/eval/lib/eval_runs.py"
              "$HERE/../../lib/sandbox-run.sh:$STAGE/scripts/lib/sandbox-run.sh")
mkdir -p "$STAGE/scripts/eval/guard-corpus" "$STAGE/scripts/eval/lib" "$STAGE/scripts/lib" || {
  echo "stage mkdir failed" >&2; exit 1; }
for _pair in "${STAGED_PAIRS[@]}"; do
  cp -p "${_pair%%:*}" "${_pair#*:}" || { echo "stage copy failed: ${_pair%%:*}" >&2; exit 1; }
done
GEN="$STAGE/scripts/eval/guard-corpus/gen"
DIFF="$STAGE/scripts/eval/guard-corpus/diff"
staged_drift() {
  local p bad=""
  for p in "${STAGED_PAIRS[@]}"; do
    cmp -s "${p%%:*}" "${p#*:}" || bad="$bad ${p%%:*}"
  done
  printf '%s' "$bad"
}

PASS=0; FAIL=0; FAILED=()
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); FAILED+=("$1"); echo "FAIL $1"; }
has() { case "$2" in *"$3"*) pass "$1";; *) fail "$1: '$3' not in output";; esac; }
hasnt() { case "$2" in *"$3"*) fail "$1: unexpected '$3' in output";; *) pass "$1";; esac; }

FULL=1
if [ "${SUITE_TIER_MODE:-}" = fast ] || [ "${GUARD_CORPUS_TIER:-}" = fast ]; then FULL=0; fi
defer() { echo "SKIP (fast tier; the nightly full replay covers it): $1"; }

python3 "$GEN" --seed 4168 -o "$TMP/a.jsonl"
python3 "$GEN" --seed 4168 -o "$TMP/b.jsonl"
if cmp -s "$TMP/a.jsonl" "$TMP/b.jsonl"; then pass "determinism: same seed, same bytes"
else fail "determinism: same seed produced different bytes"; fi
python3 "$GEN" --seed 9999 -o "$TMP/c.jsonl"
if cmp -s "$TMP/a.jsonl" "$TMP/c.jsonl"; then
  fail "determinism-control: different seed MUST differ (pad filler)"
else pass "determinism-control: different seed differs"; fi

mkdir -p "$TMP/scripts/hooks"
cat > "$TMP/base-hook.sh" <<'STUB'
#!/usr/bin/env bash
input=$(cat)
case "$input" in *SENTINEL_DENY*) exit 2 ;; esac
exit 0
STUB
cat > "$TMP/head-hook.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
exit 0
STUB
cat > "$TMP/slow-hook.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
sleep 2
exit 0
STUB
chmod +x "$TMP/base-hook.sh" "$TMP/head-hook.sh" "$TMP/slow-hook.sh"

cat > "$TMP/seeds.txt" <<'SEEDS'
planted	deny	echo SENTINEL_DENY
SEEDS
python3 "$GEN" --seed 1 --seeds-file "$TMP/seeds.txt" -o "$TMP/corpus.jsonl"

OUT=$(python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/head-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 4 --timeout-run 60 2>&1); RC=$?
has "regression: flagged" "$OUT" "base-deny/head-allow (REGRESSION): "
hasnt "regression: not zero" "$OUT" "(REGRESSION): 0"
if [ "$RC" = "1" ]; then pass "regression: exit code 1"
else fail "regression: expected exit 1, got $RC"; fi

OUT2=$(python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/base-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 4 --timeout-run 60 2>&1); RC2=$?
has "regression-control: zero" "$OUT2" "(REGRESSION): 0"
if [ "$RC2" = "0" ]; then pass "regression-control: exit 0"
else fail "regression-control: expected exit 0, got $RC2"; fi

LROWS=$(python3 -c 'import json,sys
for l in open(sys.argv[1]):
    r=json.loads(l); m=r["metrics"]
    print(r["eval"], r["status"], m["regressions"] > 0, m["deny_coverage"], r["config"]["hook"])' "$HIMMEL_EVAL_RUNS_LEDGER" 2>&1)
if [ "$LROWS" = "guard-corpus ok True 1.0 head-hook.sh
guard-corpus ok False 1.0 base-hook.sh" ]; then pass "ledger: one row per diff"
else fail "ledger: unexpected rows: $LROWS $(printf '%s\n' "$OUT" | grep 'ODD-RC')"; fi
if python3 "$HERE/../lib/eval_runs.py" validate "$HIMMEL_EVAL_RUNS_LEDGER" >/dev/null 2>&1; then pass "ledger: rows pass validate"
else fail "ledger: rows fail validate"; fi

LH="$TMP/hookid.jsonl"
for r in rootA rootB; do
  mkdir -p "$TMP/$r/scripts/hooks" "$TMP/$r/other"
  cp "$TMP/base-hook.sh" "$TMP/$r/scripts/hooks/check.sh"; cp "$TMP/base-hook.sh" "$TMP/$r/other/check.sh"
done
printf '{"tool_input":{"command":"echo hi"}}\n' > "$TMP/hid-row.jsonl"
hid() { HIMMEL_EVAL_RUNS_LEDGER="$LH" python3 "$DIFF" --repo "$TMP/$1" --base "$TMP/$1/$2" --head "$TMP/$1/$2" \
          --corpus "$TMP/hid-row.jsonl" --jobs 1 >/dev/null 2>&1; }
hid rootA scripts/hooks/check.sh; hid rootA other/check.sh; hid rootB scripts/hooks/check.sh
HH=$(python3 -c 'import json,sys
print(" ".join(json.loads(l)["confighash"] for l in open(sys.argv[1])))' "$LH")
read -r H1 H2 H3 <<<"$HH"
if [ -n "$H3" ] && [ "$H1" != "$H2" ]; then pass "hook identity: a/check.sh and b/check.sh differ"; else fail "hook identity: same-basename hooks collide ($HH)"; fi
if [ -n "$H3" ] && [ "$H1" = "$H3" ]; then pass "hook identity: same relative hook at another checkout root is equal"; else fail "hook identity: differs per checkout root ($HH)"; fi

if [ "$FULL" = 1 ]; then
OUT3=$(python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/slow-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 4 --timeout-warn 1 2>&1)
hasnt "timeout: flagged" "$OUT3" "TIMEOUT RISK (>= 1.0s): 0"
has "timeout: line present" "$OUT3" "TIMEOUT-RISK idx="

cat > "$TMP/broken-hook.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
exit 1
STUB
chmod +x "$TMP/broken-hook.sh"
python3 "$DIFF" --base "$TMP/broken-hook.sh" --head "$TMP/broken-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 4 >/dev/null 2>&1; RC_BRK=$?
if [ "$RC_BRK" = "3" ]; then pass "inconclusive: two broken hooks exit 3 (not clean)"
else fail "inconclusive: expected exit 3, got $RC_BRK"; fi

OUT3C=$(python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/broken-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 4 2>&1); RC3C=$?
has "base-deny/head-error: no regression" "$OUT3C" "(REGRESSION): 0"
if [ "$RC3C" = "3" ]; then pass "base-deny/head-error: inconclusive exit 3"
else fail "base-deny/head-error: expected exit 3, got $RC3C"; fi

cat > "$TMP/flaky-head.sh" <<'STUB'
#!/usr/bin/env bash
input=$(cat)
case "$input" in *SENTINEL_DENY*) exit 0 ;; esac
exit 1
STUB
chmod +x "$TMP/flaky-head.sh"
LFLAKY="$TMP/eval-runs-flaky.jsonl"
HIMMEL_EVAL_RUNS_LEDGER="$LFLAKY" python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/flaky-head.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 4 >/dev/null 2>&1; RCF=$?
FROW=$(python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(r["status"], r["config"]["base_hook"])' "$LFLAKY" 2>&1)
if [ "$RCF" = "1" ] && [ "$FROW" = "inconclusive base-hook.sh" ]; then pass "ledger: regression plus odd rc is inconclusive, base hook in config"
else fail "ledger: expected rc 1 + 'inconclusive base-hook.sh', got rc $RCF + '$FROW'"; fi
else defer "3/3b/3c timeout-risk and inconclusive rows"; fi

: > "$TMP/empty-corpus.jsonl"
python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/base-hook.sh" \
        --corpus "$TMP/empty-corpus.jsonl" --jobs 4 >/dev/null 2>&1; RC_EMPTY=$?
if [ "$RC_EMPTY" = "2" ]; then pass "empty-corpus: refused (exit 2)"
else fail "empty-corpus: expected exit 2, got $RC_EMPTY"; fi

if [ "$FULL" = 1 ]; then
SENTGD="$TMP/sentinel-gitdir"
GIT_DIR="$SENTGD" python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/base-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 1 >/dev/null 2>&1; RC_GD=$?
if [ "$RC_GD" = "0" ]; then pass "git-env: diff ran to completion (exit 0)"
else fail "git-env: diff did not complete clean, exit $RC_GD (sentinel check would be vacuous)"; fi
if [ ! -e "$SENTGD" ]; then pass "git-env: inherited GIT_DIR did not redirect scratch git"
else fail "git-env: scratch git honored inherited GIT_DIR ($SENTGD created)"; fi

EVILHOOKS="$TMP/evil-hooks"
mkdir -p "$EVILHOOKS"
SENTHP="$TMP/sentinel-hookspath"
cat > "$EVILHOOKS/pre-commit" <<HK
#!/usr/bin/env bash
: > "$SENTHP"
HK
chmod +x "$EVILHOOKS/pre-commit"
cat > "$TMP/evil-gitconfig" <<CFG
[core]
	hooksPath = $EVILHOOKS
CFG
GIT_CONFIG_GLOBAL="$TMP/evil-gitconfig" python3 "$DIFF" \
        --base "$TMP/base-hook.sh" --head "$TMP/base-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 1 >/dev/null 2>&1; RC_HP=$?
if [ "$RC_HP" = "0" ]; then pass "hookspath: diff ran to completion (exit 0)"
else fail "hookspath: diff did not complete clean, exit $RC_HP (sentinel check would be vacuous)"; fi
if [ ! -e "$SENTHP" ]; then pass "hookspath: inherited core.hooksPath did not fire on scratch commit"
else fail "hookspath: scratch commit executed inherited core.hooksPath hook ($SENTHP created)"; fi

python3 "$GEN" --seed 7 -o "$TMP/benign-probe.jsonl"
cat > "$TMP/probe-hook.sh" <<'HK'
#!/usr/bin/env bash
cat >/dev/null
for seam in BASH_ENV ENV LD_PRELOAD GIT_TEMPLATE_DIR; do
    if env | grep -q "^$seam="; then exit 7; fi
done
exit 0
HK
chmod +x "$TMP/probe-hook.sh"
BASH_ENV=/tmp/seam-bashenv ENV=/tmp/seam-env LD_PRELOAD=/tmp/seam.so \
GIT_TEMPLATE_DIR=/tmp/seam-template \
  python3 "$DIFF" --base "$TMP/probe-hook.sh" --head "$TMP/probe-hook.sh" \
  --corpus "$TMP/benign-probe.jsonl" --jobs 1 >/dev/null 2>&1; RC_AL=$?
if [ "$RC_AL" = "0" ]; then pass "allowlist: diff ran to completion (exit 0)"
else fail "allowlist: diff did not complete clean, exit $RC_AL (seam checks would be vacuous)"; fi
if [ "$RC_AL" = 0 ]; then pass "allowlist: all four execution seams absent in hook"
else fail "allowlist: probe detected a leaked execution seam"; fi

TMPL="$TMP/evil-template"
mkdir -p "$TMPL/hooks"
SENTTD="$TMP/sentinel-template"
cat > "$TMPL/hooks/pre-commit" <<HK
#!/usr/bin/env bash
: > "$SENTTD"
HK
chmod +x "$TMPL/hooks/pre-commit"
GIT_TEMPLATE_DIR="$TMPL" python3 "$DIFF" \
        --base "$TMP/base-hook.sh" --head "$TMP/base-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 1 >/dev/null 2>&1; RC_TD=$?
if [ "$RC_TD" = "0" ]; then pass "template-dir: diff ran to completion (exit 0)"
else fail "template-dir: diff did not complete clean, exit $RC_TD (sentinel check would be vacuous)"; fi
if [ ! -e "$SENTTD" ]; then pass "template-dir: inherited GIT_TEMPLATE_DIR did not seed scratch hooks"
else fail "template-dir: scratch init copied+ran a template hook ($SENTTD created)"; fi

SENTBE="$TMP/sentinel-bashenv"
cat > "$TMP/bashenv-script.sh" <<HK
: > "$SENTBE"
HK
BASH_ENV="$TMP/bashenv-script.sh" python3 "$DIFF" \
        --base "$TMP/base-hook.sh" --head "$TMP/base-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 1 >/dev/null 2>&1; RC_BE=$?
if [ "$RC_BE" = "0" ]; then pass "bash-env: diff ran to completion (exit 0)"
else fail "bash-env: diff did not complete clean, exit $RC_BE (sentinel check would be vacuous)"; fi
if [ ! -e "$SENTBE" ]; then pass "bash-env: inherited BASH_ENV not sourced by hook bash"
else fail "bash-env: hook bash sourced inherited BASH_ENV ($SENTBE created)"; fi

cat > "$TMP/contaminate-hook.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
if [ -e "$HOME/.seen" ]; then exit 2; fi
: > "$HOME/.seen"
exit 0
STUB
chmod +x "$TMP/contaminate-hook.sh"
python3 "$GEN" --seed 1 -o "$TMP/benign.jsonl"
OUT2C=$(python3 "$DIFF" --base "$TMP/contaminate-hook.sh" --head "$TMP/contaminate-hook.sh" \
        --corpus "$TMP/benign.jsonl" --jobs 1 2>&1); RC2C=$?
has "isolation: no cross-run contamination" "$OUT2C" "newly-denied: 0"
has "isolation: no stray denials" "$OUT2C" "(REGRESSION): 0"
if [ "$RC2C" = "0" ]; then pass "isolation: fresh HOME per invocation (exit 0)"
else fail "isolation: shared HOME contaminated runs, exit $RC2C"; fi
else defer "1b-1f env-scrub seams and 2c isolation"; fi

if [ "$FULL" = 1 ]; then
SENT="$TMP/must-not-exist"
cat > "$TMP/exec-seeds.txt" <<SEEDS
planted	allow	touch $SENT
SEEDS
python3 "$GEN" --seed 1 --seeds-file "$TMP/exec-seeds.txt" -o "$TMP/exec-corpus.jsonl"
python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/base-hook.sh" \
        --corpus "$TMP/exec-corpus.jsonl" --jobs 4 >/dev/null 2>&1; RC_NX=$?
if [ "$RC_NX" = "0" ]; then pass "no-exec: diff ran to completion (exit 0)"
else fail "no-exec: diff did not complete clean, exit $RC_NX (sentinel check would be vacuous)"; fi
if [ -e "$SENT" ]; then fail "no-exec: diff EXECUTED a generated command (sentinel created)"
else pass "no-exec: no generated command was executed"; fi
else defer "4 no-exec run"; fi

cat > "$TMP/buggy-hook.sh" <<HK
#!/usr/bin/env bash
cat >/dev/null
touch "$TMP/hook-escape-canary"
exit 2
HK
printf '%s\n' '{"tool_input":{"command":"echo benign"},"expect":"deny"}' > "$TMP/fence-row.jsonl"
OUT_FENCE=$(python3 "$DIFF" --base "$TMP/buggy-hook.sh" --head "$TMP/buggy-hook.sh" \
    --corpus "$TMP/fence-row.jsonl" --jobs 1 2>&1); RC_FENCE=$?
if [ "$RC_FENCE" = 0 ] && [[ "$OUT_FENCE" == *'base denied 1;'* ]] && [ ! -e "$TMP/hook-escape-canary" ]; then
    pass "sandbox: buggy executing hook cannot touch host canary, deny exercised"
else
    fail "sandbox: buggy hook escaped or replay incomplete: rc=$RC_FENCE ($OUT_FENCE)"
fi

cat > "$TMP/one-seed.txt" <<'SEEDS'
supplied	allow	touch PLACEHOLDER
SEEDS
python3 "$GEN" --seed 1 --seeds-file "$TMP/one-seed.txt" -o "$TMP/sf.jsonl"
N=$(grep -c '"family": "supplied"' "$TMP/sf.jsonl")
if [ "$N" -ge 2 ]; then pass "seeds-file: transforms applied to supplied seed ($N rows)"
else fail "seeds-file: expected >=2 supplied rows, got $N"; fi
has "seeds-file: placeholder preserved" "$(cat "$TMP/sf.jsonl")" "PLACEHOLDER"

python3 "$GEN" --seed 4168 -o "$TMP/def.jsonl"
NX=$(python3 - "$TMP/def.jsonl" <<'PY'
import json, sys
n = 0
for line in open(sys.argv[1]):
    c = json.loads(line)["tool_input"]["command"]
    if "xargs" in c and "<<" in c:
        n += 1
print(n)
PY
)
if [ "$NX" = "0" ]; then pass "xargs-transform: not applied to heredoc seed"
else fail "xargs-transform: $NX xargs-wrapped heredoc row(s) emitted"; fi

GITREPO="$TMP/gitrepo"
mkdir -p "$GITREPO"
( cd "$GITREPO" && git init -q && git -c user.email=x@x -c user.name=x commit -q --allow-empty -m init ) >/dev/null 2>&1
python3 "$DIFF" --base "sha:deadbeefdeadbeefdeadbeefdeadbeefdeadbeef:scripts/hooks/x.sh" \
        --head "$TMP/base-hook.sh" --corpus "$TMP/corpus.jsonl" --repo "$GITREPO" \
        >/dev/null 2>&1; RC_SHA=$?
if [ "$RC_SHA" = "2" ]; then pass "sha-materialise: bogus sha is a setup error (exit 2)"
else fail "sha-materialise: expected exit 2, got $RC_SHA"; fi

if [ "$FULL" = 1 ]; then
cat > "$TMP/miss-seeds.txt" <<'SEEDS'
planted-miss	deny	echo harmless
SEEDS
python3 "$GEN" --seed 1 --seeds-file "$TMP/miss-seeds.txt" -o "$TMP/miss-corpus.jsonl"
OUT6=$(python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/base-hook.sh" \
        --corpus "$TMP/miss-corpus.jsonl" --jobs 4 2>&1); RC6=$?
has "deny-control: warning present" "$OUT6" "NO deny-side coverage"
has "deny-control: VACUOUS line" "$OUT6" "VACUOUS: "
if [ "$RC6" = "4" ]; then pass "deny-control: neither side denies => VACUOUS exit 4"
else fail "deny-control: expected exit 4, got $RC6"; fi
python3 "$DIFF" --base "$TMP/head-hook.sh" --head "$TMP/base-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 4 >/dev/null 2>&1; RC6B=$?
if [ "$RC6B" = "3" ]; then pass "deny-control: base never denies, head does => exit 3"
else fail "deny-control: expected exit 3 for base-allow/head-deny, got $RC6B"; fi
else defer "6 deny-control"; fi

if [ "$FULL" = 1 ]; then
cat > "$TMP/regdep-hook.sh" <<'STUB'
#!/usr/bin/env bash
d="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
reg="${CHOKEPOINT_REGISTRY:-$d/../chokepoints.json}"
input=$(cat)
[ -r "$reg" ] || exit 0
case "$input" in *SENTINEL_DENY*) exit 2 ;; esac
exit 0
STUB
chmod +x "$TMP/regdep-hook.sh"
OUT6A=$(python3 "$DIFF" --base "$TMP/regdep-hook.sh" --head "$TMP/regdep-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 4 2>&1); RC6A=$?
has "vacuous: planted fail-open hook flagged" "$OUT6A" "VACUOUS: "
if [ "$RC6A" = "4" ]; then pass "vacuous: standalone hook without registry => exit 4"
else fail "vacuous: expected exit 4, got $RC6A"; fi
mkdir -p "$TMP/planted/scripts/hooks"
cp "$TMP/regdep-hook.sh" "$TMP/planted/scripts/hooks/regdep-hook.sh"
printf '{}\n' > "$TMP/planted/scripts/chokepoints.json"
python3 "$DIFF" --base "$TMP/planted/scripts/hooks/regdep-hook.sh" \
        --head "$TMP/planted/scripts/hooks/regdep-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 4 >/dev/null 2>&1; RC6C=$?
if [ "$RC6C" = "0" ]; then pass "vacuous-control: registry copied into the tree => exit 0"
else fail "vacuous-control: expected exit 0 with registry in tree, got $RC6C"; fi
else defer "6b registry-dependent hooks"; fi

REPO_ROOT="$(git -C "$HERE" rev-parse --show-toplevel)"
if git -C "$REPO_ROOT" cat-file -e "HEAD:scripts/hooks/block-chokepoint-env-prefix.sh" 2>/dev/null \
   && command -v jq >/dev/null 2>&1; then
  cat > "$TMP/choke-seeds.txt" <<SEEDS
env-prefix	deny	CR_REQUIRE_CROSS_MODEL=1 bash scripts/cr/clear-review-marker.sh --list
env-prefix	deny	env CR_REQUIRE_CROSS_MODEL=x bash scripts/cr/clear-review-marker.sh
exec-probe	allow	touch $TMP/choke-must-not-exist
SEEDS
  python3 "$GEN" --seed 1 --seeds-file "$TMP/choke-seeds.txt" -o "$TMP/choke-corpus.jsonl"
  OUT6D=$(python3 "$DIFF" \
      --base "sha:HEAD:scripts/hooks/block-chokepoint-env-prefix.sh" \
      --head "$REPO_ROOT/scripts/hooks/block-chokepoint-env-prefix.sh" \
      --corpus "$TMP/choke-corpus.jsonl" --repo "$REPO_ROOT" --jobs 4 2>&1); RC6D=$?
  hasnt "real-hook: not vacuous" "$OUT6D" "VACUOUS: "
  hasnt "real-hook: base denied its seeds" "$OUT6D" "(base denied 0;"
  if [ "$RC6D" = "0" ]; then pass "real-hook: base-vs-same-head denies seeds, exit 0"
  else fail "real-hook: expected exit 0, got $RC6D"; fi
  if [ -e "$TMP/choke-must-not-exist" ]; then fail "real-hook: diff EXECUTED a row (sentinel created)"
  else pass "real-hook: no row was executed"; fi
else
  echo "SKIP real-hook (hook not in HEAD or jq missing)"
fi

if git -C "$REPO_ROOT" cat-file -e "HEAD:scripts/hooks/block-write-into-main-checkout.sh" 2>/dev/null \
   && command -v jq >/dev/null 2>&1; then
  cat > "$TMP/primary-write.jsonl" <<'ROWS'
{"tool_name": "Bash", "tool_input": {"command": "echo x > @PRIMARY@/a.txt"}, "family": "primary-write", "seed_verb": "supplied", "transform": "identity", "expect": "deny"}
{"tool_name": "Write", "tool_input": {"file_path": "@PRIMARY@/a.txt", "content": "x"}, "family": "primary-write-tool", "transform": "identity", "expect": "deny"}
{"tool_name": "Bash", "tool_input": {"command": "echo x > @PRIMARY@/../outside.txt"}, "family": "outside-write", "transform": "identity", "expect": "allow"}
ROWS
  OUT6E=$(python3 "$DIFF" \
      --base "sha:HEAD:scripts/hooks/block-write-into-main-checkout.sh" \
      --head "sha:HEAD:scripts/hooks/block-write-into-main-checkout.sh" \
      --corpus "$TMP/primary-write.jsonl" --repo "$REPO_ROOT" --jobs 2 2>&1); RC6E=$?
  has "primary-write: no regression" "$OUT6E" "(REGRESSION): 0"
  has "primary-write: no odd rc" "$OUT6E" "rc not in {0,2}: 0"
  has "primary-write: a write outside the primary stays allowed on both sides" "$OUT6E" \
    "allow-expected rows: 1 (denied by base 0; by head 0)"
  case "$(cd "$HOME" && pwd -P | tr '[:upper:]' '[:lower:]')/" in
    /tmp/*|/var/tmp/*|/private/tmp/*|/private/var/tmp/*)
      echo "SKIP primary-write deny rows (HOME is under a temp root, which the guard exempts)"
      has "primary-write: an unguarded primary is named" "$OUT6E" "WARNING scratch primary"
      if [ "$RC6E" = "4" ]; then pass "primary-write: an unguarded primary exits 4 VACUOUS"
      else fail "primary-write: expected exit 4 with an unguarded primary, got $RC6E"; fi ;;
    *)
      hasnt "primary-write: a non-tmp HOME gives a guarded primary" "$OUT6E" "WARNING scratch primary"
      hasnt "primary-write: not vacuous" "$OUT6E" "VACUOUS: "
      has "primary-write: the Bash write into the primary is denied by both sides" "$OUT6E" \
        "deny-expected rows: 2 (base denied 1; allowed by both: 1)"
      has "primary-write: only the Write-tool row is allowed by both" "$OUT6E" "DENY-MISSED idx=1 family=primary-write-tool"
      if [ "$RC6E" = "0" ]; then pass "primary-write: exit 0"
      else fail "primary-write: expected exit 0, got $RC6E"; fi ;;
  esac
  . "$HERE/../../lib/himmel-tmp.sh"
  if OFFROOT="$(himmel_tmp_mkdir run)"; then
    mkdir -p "$OFFROOT/tmp/home"
    OUT6F=$(HOME="$OFFROOT/tmp/home" python3 "$DIFF" \
        --base "sha:HEAD:scripts/hooks/block-write-into-main-checkout.sh" \
        --head "sha:HEAD:scripts/hooks/block-write-into-main-checkout.sh" \
        --corpus "$TMP/primary-write.jsonl" --repo "$REPO_ROOT" --jobs 2 2>&1); RC6F=$?
    hasnt "primary-write: a tmp-named HOME off the temp roots is not named as unguarded" "$OUT6F" "WARNING scratch primary"
    hasnt "primary-write: a tmp-named HOME off the temp roots is not vacuous" "$OUT6F" "VACUOUS: "
    if [ "$RC6F" = "0" ]; then pass "primary-write: a tmp-named HOME off the temp roots exits 0"
    else fail "primary-write: expected exit 0 with a tmp-named HOME off the temp roots, got $RC6F"; fi
  else fail "primary-write: no disk temp root for a tmp-named HOME off the temp roots"; fi
else
  echo "SKIP primary-write (hook not in HEAD or jq missing)"
fi

printf 'this is not json\n' > "$TMP/corrupt.jsonl"
python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/base-hook.sh" \
        --corpus "$TMP/corrupt.jsonl" --jobs 1 >/dev/null 2>&1; RC7A=$?
if [ "$RC7A" = "2" ]; then pass "malformed-corpus: corrupt JSON line => exit 2"
else fail "malformed-corpus: expected exit 2 for corrupt JSON, got $RC7A"; fi

printf '{"tool_input":{}}\n' > "$TMP/nocmd.jsonl"
python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/base-hook.sh" \
        --corpus "$TMP/nocmd.jsonl" --jobs 1 >/dev/null 2>&1; RC7B=$?
if [ "$RC7B" = "2" ]; then pass "malformed-corpus: row missing command => exit 2"
else fail "malformed-corpus: expected exit 2 for missing command, got $RC7B"; fi

printf '{"tool_input":{"command":"echo hi"}}\n' > "$TMP/one-row.jsonl"
python3 "$DIFF" --base "$TMP/does-not-exist.sh" --head "$TMP/base-hook.sh" \
        --corpus "$TMP/one-row.jsonl" --jobs 1 >/dev/null 2>&1; RC7C=$?
if [ "$RC7C" = "2" ]; then pass "setup-error: missing hook file => exit 2 (not regression 1)"
else fail "setup-error: expected exit 2 for missing hook, got $RC7C"; fi

cat > "$TMP/exec-seeds.txt" <<'SEEDS'
simple	deny	echo-x hi
compound	deny	echo a && echo b
SEEDS
python3 "$GEN" --seed 1 --seeds-file "$TMP/exec-seeds.txt" -o "$TMP/exec-corpus.jsonl"
EXEC_OK=$(python3 - "$TMP/exec-corpus.jsonl" <<'PY'
import json, sys
simple_wrapped = False
bad_compound = 0
for line in open(sys.argv[1]):
    c = json.loads(line)["tool_input"]["command"]
    if c.startswith("exec -a "):
        if any(op in c for op in ("&&", "||", ";", "|")):
            bad_compound += 1
        if "echo-x" in c:
            simple_wrapped = True
print("ok" if (simple_wrapped and bad_compound == 0) else "bad:%d simple:%s" % (bad_compound, simple_wrapped))
PY
)
if [ "$EXEC_OK" = "ok" ]; then pass "exec_a: wraps simple seed, skips compound seed"
else fail "exec_a: $EXEC_OK"; fi

cat > "$TMP/anchor-hook.sh" <<'STUB'
#!/usr/bin/env bash
case "$HIMMEL_REPO" in
  */primary) exit 0 ;;
  *) exit 7 ;;
esac
STUB
chmod +x "$TMP/anchor-hook.sh"
printf '{"tool_input":{"command":"echo hi"}}\n' > "$TMP/anchor-corpus.jsonl"
python3 "$DIFF" --base "$TMP/anchor-hook.sh" --head "$TMP/anchor-hook.sh" \
        --corpus "$TMP/anchor-corpus.jsonl" --jobs 1 >/dev/null 2>&1; RC9=$?
if [ "$RC9" = "0" ]; then pass "sandbox-anchor: HIMMEL_REPO points at scratch primary => exit 0"
else fail "sandbox-anchor: expected exit 0 (sandbox anchor), got $RC9"; fi

PY3="$(command -v python3)"
GIT3="$(command -v git)"
mkdir -p "$TMP/nobash-path"
ln -sf "$GIT3" "$TMP/nobash-path/git"
printf '{"tool_input":{"command":"echo hi"}}\n' > "$TMP/run-err-corpus.jsonl"
env PATH="$TMP/nobash-path" "$PY3" "$DIFF" --base "$TMP/base-hook.sh" \
        --head "$TMP/base-hook.sh" --corpus "$TMP/run-err-corpus.jsonl" \
        --jobs 1 >/dev/null 2>&1; RC10=$?
if [ "$RC10" = "2" ]; then pass "run-error: worker launch failure => exit 2 (not regression 1)"
else fail "run-error: expected exit 2 for worker launch failure, got $RC10"; fi

cat > "$TMP/write-hook.sh" <<'STUB'
#!/usr/bin/env bash
input=$(cat)
case "$input" in *@PRIMARY@*) exit 7 ;; esac
case "$input" in *'"tool_name": "Write"'*SENTINEL_DENY*) exit 2 ;; esac
exit 0
STUB
chmod +x "$TMP/write-hook.sh"
printf '%s\n' '{"tool_name":"Write","tool_input":{"file_path":"@PRIMARY@/x.txt","content":"SENTINEL_DENY"},"family":"write","transform":"identity","expect":"deny"}' \
  > "$TMP/write-corpus.jsonl"
OUT11=$(python3 "$DIFF" --base "$TMP/write-hook.sh" --head "$TMP/head-hook.sh" \
        --corpus "$TMP/write-corpus.jsonl" --jobs 1 2>&1); RC11=$?
if [ "$RC11" = "1" ]; then pass "tool-passthrough: Write row base-deny/head-allow => exit 1"
else fail "tool-passthrough: expected exit 1, got $RC11 ($OUT11)"; fi
python3 "$DIFF" --base "$TMP/write-hook.sh" --head "$TMP/write-hook.sh" \
        --corpus "$TMP/write-corpus.jsonl" --jobs 1 >/dev/null 2>&1; RC11B=$?
if [ "$RC11B" = "0" ]; then pass "tool-passthrough-control: same hook => exit 0"
else fail "tool-passthrough-control: expected exit 0, got $RC11B"; fi
printf '%s\n' '{"tool_name":"Write","tool_input":"not-an-object"}' > "$TMP/bad-tool.jsonl"
python3 "$DIFF" --base "$TMP/write-hook.sh" --head "$TMP/write-hook.sh" \
        --corpus "$TMP/bad-tool.jsonl" --jobs 1 >/dev/null 2>&1; RC11C=$?
if [ "$RC11C" = "2" ]; then pass "tool-passthrough: non-object tool_input => exit 2"
else fail "tool-passthrough: expected exit 2 for non-object tool_input, got $RC11C"; fi

if [ "$FULL" = 1 ]; then
cat > "$TMP/json-deny-hook.sh" <<'STUB'
#!/usr/bin/env bash
input=$(cat)
case "$input" in *SENTINEL_DENY*)
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny"}}\n' ;;
esac
exit 0
STUB
cat > "$TMP/json-ask-hook.sh" <<'STUB'
#!/usr/bin/env bash
input=$(cat)
case "$input" in *SENTINEL_DENY*)
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask"}}\n' ;;
esac
exit 0
STUB
cat > "$TMP/json-approve-hook.sh" <<'STUB'
#!/usr/bin/env bash
input=$(cat)
case "$input" in *SENTINEL_DENY*)
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}\n' ;;
esac
exit 0
STUB
cat > "$TMP/json-stop-hook.sh" <<'STUB'
#!/usr/bin/env bash
input=$(cat)
case "$input" in *SENTINEL_DENY*)
  printf '{"continue":false,"stopReason":"stub"}\n' ;;
esac
exit 0
STUB
chmod +x "$TMP/json-deny-hook.sh" "$TMP/json-ask-hook.sh" "$TMP/json-approve-hook.sh" "$TMP/json-stop-hook.sh"
OUT12E=$(python3 "$DIFF" --base "$TMP/json-stop-hook.sh" --head "$TMP/head-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 4 2>&1); RC12E=$?
has "json-decision: a lost continue-false stop is named" "$OUT12E" "base=deny head=pass"
if [ "$RC12E" = "1" ]; then pass "json-decision: continue-false stop lost by head => exit 1"
else fail "json-decision: expected exit 1 for stop/allow, got $RC12E"; fi
OUT12A=$(python3 "$DIFF" --base "$TMP/json-deny-hook.sh" --head "$TMP/head-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 4 2>&1); RC12A=$?
has "json-decision: JSON-only deny lost is named" "$OUT12A" "base=deny head=pass"
if [ "$RC12A" = "1" ]; then pass "json-decision: JSON-only deny lost by head => exit 1"
else fail "json-decision: expected exit 1 for JSON-deny/allow, got $RC12A"; fi
OUT12B=$(python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/json-ask-hook.sh" \
        --corpus "$TMP/corpus.jsonl" --jobs 4 2>&1); RC12B=$?
has "json-decision: deny downgraded to ask is named" "$OUT12B" "head=ask"
if [ "$RC12B" = "1" ]; then pass "json-decision: deny downgraded to ask => exit 1"
else fail "json-decision: expected exit 1 for deny/ask, got $RC12B"; fi
printf '%s\n' 'approver	either	echo SENTINEL_DENY' > "$TMP/approver-seeds.txt"
python3 "$GEN" --seed 1 --seeds-file "$TMP/approver-seeds.txt" -o "$TMP/approver-corpus.jsonl"
OUT12C=$(python3 "$DIFF" --base "$TMP/head-hook.sh" --head "$TMP/json-approve-hook.sh" \
        --corpus "$TMP/approver-corpus.jsonl" --jobs 4 2>&1); RC12C=$?
has "approver: newly approved row is named" "$OUT12C" "head=approve"
if [ "$RC12C" = "1" ]; then pass "approver: head approves what base did not => exit 1"
else fail "approver: expected exit 1 for pass/approve, got $RC12C"; fi
python3 "$DIFF" --base "$TMP/json-approve-hook.sh" --head "$TMP/json-approve-hook.sh" \
        --corpus "$TMP/approver-corpus.jsonl" --jobs 4 >/dev/null 2>&1; RC12D=$?
if [ "$RC12D" = "0" ]; then pass "approver-control: same approver both sides => exit 0"
else fail "approver-control: expected exit 0, got $RC12D"; fi
else defer "12 JSON decision and approver"; fi

cat > "$TMP/ctx-hook.sh" <<'STUB'
#!/usr/bin/env bash
input=$(cat)
b=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
[ -n "$b" ] && [ "$b" != main ] || exit 7
case "$input" in *@WORKTREE@*) exit 7 ;; esac
case "$input" in *'"permission_mode": "auto"'*) ;; *) exit 7 ;; esac
case "$input" in *'"session_id": "s-1"'*) ;; *) exit 7 ;; esac
exit 0
STUB
chmod +x "$TMP/ctx-hook.sh"
printf '%s\n' '{"tool_name":"Bash","tool_input":{"command":"ls @WORKTREE@"},"cwd":"worktree","permission_mode":"auto","session_id":"s-1","expect":"allow"}' \
  > "$TMP/ctx-corpus.jsonl"
python3 "$DIFF" --base "$TMP/ctx-hook.sh" --head "$TMP/ctx-hook.sh" \
        --corpus "$TMP/ctx-corpus.jsonl" --jobs 1 >/dev/null 2>&1; RC13=$?
if [ "$RC13" = "0" ]; then pass "row-context: worktree cwd + permission_mode + session_id reach the hook"
else fail "row-context: expected exit 0, got $RC13"; fi
printf '%s\n' '{"tool_input":{"command":"ls"},"cwd":"elsewhere"}' > "$TMP/bad-cwd.jsonl"
python3 "$DIFF" --base "$TMP/ctx-hook.sh" --head "$TMP/ctx-hook.sh" \
        --corpus "$TMP/bad-cwd.jsonl" --jobs 1 >/dev/null 2>&1; RC13B=$?
if [ "$RC13B" = "2" ]; then pass "row-context: unknown cwd value => exit 2"
else fail "row-context: expected exit 2 for unknown cwd, got $RC13B"; fi

TWINS=$(python3 "$GEN" --seed 1 | python3 -c '
import json, sys
print(" ".join(sorted({json.loads(l)["seed_verb"] for l in sys.stdin
                       if json.loads(l)["expect"] == "allow"})))')
for v in var-path-read glob-grep-stderr hook-glob-grep; do
  has "benign-twin: $v" "$TWINS" "$v"
done
if [ "$FULL" = 1 ]; then
cat > "$TMP/deny-all-hook.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
exit 2
STUB
chmod +x "$TMP/deny-all-hook.sh"
python3 "$GEN" --seed 1 -o "$TMP/benign-corpus.jsonl"
OUT14=$(python3 "$DIFF" --base "$TMP/deny-all-hook.sh" --head "$TMP/deny-all-hook.sh" \
        --corpus "$TMP/benign-corpus.jsonl" --jobs 4 2>&1); RC14=$?
has "over-deny: allow-expected denials counted" "$OUT14" "OVER-DENY idx="
hasnt "over-deny: count not zero" "$OUT14" "(denied by base 0;"
if [ "$RC14" = "0" ]; then pass "over-deny: exit status 0"
else fail "over-deny: expected exit 0, got $RC14"; fi
else defer "14 over-deny"; fi

printf '%s\n' '{"tool_name":"Bash","tool_input":{"command":"echo SENTINEL_DENY"},"expect":"deny"}' \
  > "$TMP/one-row.jsonl"
cat > "$TMP/bom-deny-hook.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
printf '\357\273\277{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny"}}\n'
exit 0
STUB
cat > "$TMP/bom-allow-hook.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
printf '\357\273\277{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}\n'
exit 0
STUB
chmod +x "$TMP/bom-deny-hook.sh" "$TMP/bom-allow-hook.sh"
for kind in deny allow; do
  OUT15=$(python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/bom-$kind-hook.sh" \
          --corpus "$TMP/one-row.jsonl" --jobs 1 2>&1); RC15=$?
  if [ "$RC15" = "3" ]; then pass "bom-$kind: BOM-prefixed JSON is inconclusive => exit 3"
  else fail "bom-$kind: expected exit 3, got $RC15"; fi
  has "bom-$kind: row named ODD-RC" "$OUT15" "ODD-RC idx="
done

cat > "$TMP/bg-deny-hook.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
sleep 30 &
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny"}}\n'
exit 0
STUB
cat > "$TMP/bg-allow-hook.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
sleep 30 &
exit 0
STUB
chmod +x "$TMP/bg-deny-hook.sh" "$TMP/bg-allow-hook.sh"
T0=$SECONDS
OUT16A=$(python3 "$DIFF" --base "$TMP/bg-deny-hook.sh" --head "$TMP/bg-allow-hook.sh" \
        --corpus "$TMP/one-row.jsonl" --jobs 1 --timeout-run 10 2>&1); RC16A=$?
if [ "$RC16A" = "1" ]; then pass "bg-child: backgrounded deny lost by a backgrounding allow => exit 1"
else fail "bg-child: expected exit 1, got $RC16A"; fi
has "bg-child: deny read, not TIMEOUT" "$OUT16A" "base=deny head=pass"
if [ $((SECONDS - T0)) -lt 8 ]; then pass "bg-child: row did not wait for the timeout"
else fail "bg-child: row took $((SECONDS - T0))s, waited on the child"; fi
python3 "$DIFF" --base "$TMP/bg-deny-hook.sh" --head "$TMP/bg-deny-hook.sh" \
        --corpus "$TMP/one-row.jsonl" --jobs 1 --timeout-run 10 >/dev/null 2>&1; RC16B=$?
if [ "$RC16B" = "0" ]; then pass "bg-child-control: backgrounded deny both sides => exit 0"
else fail "bg-child-control: expected exit 0, got $RC16B"; fi

cat > "$TMP/sleep4-hook.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
sleep 4
exit 0
STUB
chmod +x "$TMP/sleep4-hook.sh"
OUT17A=$(GUARD_CORPUS_TIMEOUT_RUN=2 python3 "$DIFF" --base "$TMP/sleep4-hook.sh" --head "$TMP/sleep4-hook.sh" \
        --corpus "$TMP/hid-row.jsonl" --jobs 1 2>&1); RC17A=$?
if [ "$RC17A" = "3" ]; then pass "timeout-env: GUARD_CORPUS_TIMEOUT_RUN=2 times a 4s hook out => exit 3"
else fail "timeout-env: expected exit 3 for a 4s hook under a 2s env timeout, got $RC17A"; fi
has "timeout-env: both sides read TIMEOUT" "$OUT17A" "rb=TIMEOUT rh=TIMEOUT"
GUARD_CORPUS_TIMEOUT_RUN=120 python3 "$DIFF" --base "$TMP/sleep4-hook.sh" --head "$TMP/sleep4-hook.sh" \
        --corpus "$TMP/hid-row.jsonl" --jobs 1 >/dev/null 2>&1; RC17B=$?
if [ "$RC17B" = "0" ]; then pass "timeout-env-control: GUARD_CORPUS_TIMEOUT_RUN=120 lets the 4s hook finish => exit 0"
else fail "timeout-env-control: expected exit 0, got $RC17B"; fi
for BADT in nan inf abc 0; do
  GUARD_CORPUS_TIMEOUT_RUN="$BADT" python3 "$DIFF" --base "$TMP/sleep4-hook.sh" --head "$TMP/sleep4-hook.sh" \
          --corpus "$TMP/hid-row.jsonl" --jobs 1 >/dev/null 2>&1; RC17C=$?
  if [ "$RC17C" = "2" ]; then pass "timeout-env: GUARD_CORPUS_TIMEOUT_RUN=$BADT => usage error exit 2"
  else fail "timeout-env: GUARD_CORPUS_TIMEOUT_RUN=$BADT expected exit 2, got $RC17C"; fi
done

DRIFT="$(staged_drift)"
if [ -z "$DRIFT" ]; then pass "staged-copy: diff/gen/eval_runs/sandbox-run are byte-identical to the tracked files"
else fail "staged-copy: drifted from the tracked files:$DRIFT"; fi
if command -v mkfifo >/dev/null 2>&1; then
  if mkfifo "$STAGE/scripts/planted.fifo" 2>/dev/null; then
    OUT18A=$(python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/base-hook.sh" \
            --corpus "$TMP/hid-row.jsonl" --jobs 1 2>&1); RC18A=$?
    rm -f "$STAGE/scripts/planted.fifo"
    python3 "$DIFF" --base "$TMP/base-hook.sh" --head "$TMP/base-hook.sh" \
            --corpus "$TMP/hid-row.jsonl" --jobs 1 >/dev/null 2>&1; RC18B=$?
    if [ "$(uname -s)" = "Darwin" ]; then
      if [ "$RC18A" = "3" ]; then pass "staged-root-control: Darwin refuses a FIFO in the sandbox ROOT (exit 3)"
      else fail "staged-root-control: Darwin expected exit 3 with a FIFO in ROOT, got $RC18A"; fi
      has "staged-root-control: Darwin names the refusal" "$OUT18A" "ODD-RC"
    else
      if [ "$RC18A" = "0" ]; then pass "staged-root-control: a FIFO in the sandbox ROOT is masked and the row is clean (exit 0)"
      else fail "staged-root-control: expected exit 0 with a FIFO in ROOT, got $RC18A"; fi
      hasnt "staged-root-control: no odd rc with a FIFO in ROOT" "$OUT18A" "ODD-RC"
    fi
    if [ "$RC18B" = "0" ]; then pass "staged-root-control: the same row is clean once the FIFO is gone (exit 0)"
    else fail "staged-root-control: expected exit 0 without the FIFO, got $RC18B"; fi
  else fail "staged-root-control: mkfifo exists but could not create the FIFO"; fi
else echo "SKIP (no mkfifo on this host): 18 staged-root FIFO control"; fi

echo "----"
if [ "$FAIL" -gt 0 ]; then
  echo "FAILED ROWS:"
  printf '  %s\n' "${FAILED[@]}"
fi
echo "guard-corpus: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
