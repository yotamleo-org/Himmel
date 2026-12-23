#!/usr/bin/env bash
# evidence: the two path lints accept the literal guard's payload lines and its two shell-name lines, and still refuse any other line, a scratch write in the suite included
# verify: fix
# mutate: scripts/lint/no-tmp-literal-allow.tsv::the suite never runs them
# not-shown: the guard rewrite these rows are for, which lands in its own PR (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="${EVIDENCE_REPO:-$PWD}"
w="$(mktemp -d "${TMPDIR:?}/ev-12449.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
t="/""tmp" x="ex""e"
r="$w/lint-repo"
hooks="$r/scripts/hooks"
cmds="$hooks/fixtures/guard-pr-check-literal-cmdpos"
mkdir -p "$w/home" "$r/scripts/lint" "$r/scripts/handover/chief-kit" "$cmds" || fail "no lint repo"
for f in check-no-tmp-literal.sh no-tmp-literal-allow.tsv check-platform-dropped.sh platform-dropped-allow.json; do
    cp "$src/scripts/lint/$f" "$r/scripts/lint/" || fail "no copy of $f"
done
cp "$src/scripts/handover/chief-kit/platform-dropped.re" "$r/scripts/handover/chief-kit/" || fail "no detector copy"
g() { env -i PATH="/usr/bin:/bin" HOME="$w/home" git -C "$r" "$@"; }
{ g init -q && g config user.name fixture && g config user.email fixture && g add scripts && g commit -qm base; } || fail "no base commit"
save() { { g add scripts && g commit -qm "$1"; } || fail "no $1 commit"; }
lint() { (cd "$r" && env -i PATH="/usr/bin:/bin" HOME="$w/home" TMPDIR="$w" bash "scripts/lint/$1" --range HEAD~1 > "$w/lint.out" 2>&1); }

printf 'judged R4 "[copy, then run]" "cp a.sh %s/b.sh; bash %s/b.sh"\n' "$t" "$t" > "$hooks/test-guard-pr-check-literal.sh" || fail "no suite fixture"
printf 'printf x > %s/note.md\n' "$t" > "$cmds/allow-note.cmd" || fail "no payload fixture"
sed "s/@X@/$x/" > "$hooks/guard-pr-check-literal.sh" <<'LINES' || fail "no guard fixture"
| ("(?:^|[\\s;&|(\"'=])(?:[^\\s;&|(\"'=]*/)?(?:(?:" + ($SHELLS | join("|")) + ")(?:\\.@X@)?|source|\\.|exec|eval)\\s+(?:-\\S+\\s+)*\\S*(?:" + $names_re + ")\\.sh") as $RUNGATE
  def pname: bname | sub("\\A=+"; "") as $b | ($b | ascii_downcase | sub("\\.@X@\\z"; "")) as $c | if $c | isin($SHELLS) then $c else $b end;
LINES
save added
for l in check-no-tmp-literal.sh check-platform-dropped.sh; do
    lint "$l" || fail "$l refused an intended line"
    echo "ok   $l accepts the intended lines"
done

printf '%s\n' "printf x > $t/run.log" "echo 'bash scripts/cr/write-verdicts.sh' | tee $t/run.log" "judged allow \"[a]\" \"ls\" > $t/run.log" "judged allow \"[a]\" \"ls\" > \"$t/run.log\"" "judged allow \"[a]\" \"\$(printf x > $t/run.log)\"" "judged allow \"[a]\" \"\$\`printf x > $t/run.log \$\`\"" >> "$hooks/test-guard-pr-check-literal.sh" || fail "no control"
printf 'tool.%s\n' "$x" >> "$hooks/guard-pr-check-literal.sh" || fail "no control"
save control
for l in check-no-tmp-literal.sh check-platform-dropped.sh; do
    lint "$l"
    rc=$?
    [ "$rc" -eq 1 ] || fail "$l let another line through (exit $rc)"
    if [ "$l" = check-no-tmp-literal.sh ]; then
        n=$(grep -c "run.log" "$w/lint.out")
        [ "$n" -eq 6 ] || fail "$l named $n of 6 scratch writes in the suite"
    fi
    echo "ok   $l refuses another line"
done
echo "EVIDENCE-CLAIM holds"
