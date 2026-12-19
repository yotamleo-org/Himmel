#!/usr/bin/env bash
# evidence: go.sh --trust-reviewed refuses a real GO recorded on a non-Opus model when it is a first judge or its delta from the judged head touches a trust path, and still writes the same delta on Opus, so a trust-class delta judge cannot run on Sonnet unnoticed.
# not-shown: a live Sonnet judge dispatch; the fixture writes the signed verdicts a judge's write-verdict.sh would
# mutate: scripts/handover/chief-kit/go.sh:634
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

[ -e .git ] || { git init -q && git add -A && git -c user.name=evidence -c user.email=evidence@invalid commit -qm tree; } || fail "cannot make a throwaway repo"

export KP=HIMMEL
export HIMMEL_TMP_ROOT="${TMPDIR:?}/himmel_tmp"
# shellcheck disable=SC1091
. scripts/handover/chief-kit/testlib-go.sh >/dev/null || fail "cannot load the go.sh test fixture"
set +e

mverdict() {
    local model="$1" head="$2" name="$3" extra="${4:-}" vf
    vf="$ROOT29/$VSCOPE/verdicts/J/$name.md"
    mkdir -p "$ROOT29/$VSCOPE/verdicts/J"
    # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    printf '# VERDICT J - judge\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 93\nmodel: %s\neffort: high\n%s\nreason\n\n## Evidence checked\n\ne\n' "$head" "$model" "$extra" > "$vf"
    vsign J "$vf" || fail "cannot sign a fixture verdict"
}

ROOT29="$GO_TMP/root29"; mkdir -p "$ROOT29"
fx="$GO_TMP/fx29"
git init -q "$fx"
fxg() { git -C "$fx" -c commit.gpgsign=false -c user.name=evidence -c user.email=evidence@invalid "$@"; }
mkdir -p "$fx/scripts/ci" "$fx/src" "$fx/docs"
printf '^scripts/ci/\n' > "$fx/scripts/ci/ci-trust-paths.txt"
seq 1 10 > "$fx/src/a.txt"
printf 'c\n' > "$fx/docs/c.md"
fxg add -A && fxg commit -qm base
P=$(fxg rev-parse HEAD)
fxg update-ref refs/remotes/origin/main "$P"
ready_pass_origin "$fx" "$P"
fxg checkout -q -b a "$P"
printf 'a\n' >> "$fx/docs/c.md"; fxg add -A && fxg commit -qm a
A=$(fxg rev-parse HEAD)
printf 'w\n' > "$fx/scripts/ci/w.sh"; fxg add -A && fxg commit -qm w
W=$(fxg rev-parse HEAD)
printf 's\n' >> "$fx/docs/c.md"; fxg add -A && fxg commit -qm s
S=$(fxg rev-parse HEAD)
ready_pass_ledger "$fx" "$A" "$W" "$S"

gow() {
    local r=0
    ( cd "$fx" && HIMMEL_REPO="$fx" READY_STUB_HEAD="$1" HANDOVER_DIR="$ROOT29" bash "$SCRIPT" --contract yes --trust-reviewed J 93 "$1" >/dev/null 2>&1 ) || r=$?
    printf '%s:%s' "$r" "$([ -e "$ROOT29/.locks/go/93.$1" ] && echo go || echo none)"
    rm -f "$ROOT29/.locks/go/93.$1"
}

mverdict claude-opus-5-5 "$A" judge-A $'finding: src/a.txt:3-4'
mverdict claude-sonnet-5-5 "$W" judge-W-sonnet
got=$(gow "$W")
echo "1. a Sonnet GO on a trust delta from the judged head: $got"
[ "$got" = "10:none" ] || fail "a Sonnet GO on a trust delta was not refused: $got"

mverdict claude-opus-5-5 "$W" judge-W-sonnet
got=$(gow "$W")
echo "2. the same delta on an Opus GO: $got"
[ "$got" = "0:go" ] || fail "an Opus GO on a trust delta was not written: $got"

rm -rf "$ROOT29/$VSCOPE/verdicts"
mverdict claude-sonnet-5-5 "$A" judge-A-sonnet
got=$(gow "$A")
echo "3. a Sonnet first judge with no earlier judged head: $got"
[ "$got" = "10:none" ] || fail "a Sonnet first judge was not refused: $got"

rm -rf "$ROOT29/$VSCOPE/verdicts"
mverdict claude-sonnet-5-5 "$W" judge-W-sonnet
mverdict claude-sonnet-5-5 "$S" judge-S-sonnet
got=$(gow "$S")
echo "4. a Sonnet GO on a docs-only descendant of a head only a Sonnet verdict ruled on: $got"
[ "$got" = "10:none" ] || fail "a Sonnet GO resting on a Sonnet-only prior was not refused: $got"

echo "EVIDENCE-CLAIM holds"
