#!/usr/bin/env bash
# evidence: when only main changed the suite list, one --fast-local run of main's copy satisfies the finish and collect scripts and the fast-local gate and is reused by a second run of that copy; a record that lacks a suite main's list wants is refused by finish and the gate, gives collect no PASS, and is run again; the refusals name the command that fixes it.
# verify: fix
# mutate: scripts/cr/suite-list-dir.sh::|| dir="$anchor"
# not-shown: the final check itself, whose second run of main's copy stands in here (pr-check-prepublish.sh, suites); the real context, panel, verdict, thread and marker scripts and a real suite runner, replaced by stubs; the real pr-check-finish.sh, pr-check-collect.sh, impacted-suites.sh and home-canary.sh run (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

broken() { echo "driver setup failure: $1 (no claim)"; exit 2; }

src="$(cd "${EVIDENCE_REPO:-.}" && pwd -P)" || broken "EVIDENCE_REPO unreadable"
w="$(mktemp -d "${TMPDIR:?}/ev-13283.XXXXXX")" || broken "mktemp" # prim-ok: the driver runs alone in the sandbox, without the shared lib
w="$(cd "$w" && pwd -P)" || broken "scratch path"
EV_ROOT="$(cd "$TMPDIR" && pwd -P)" || broken "scratch root"
export EV_ROOT
export FX_SUITES="$w/finish-suites"
trap 'rm -rf "$w"' EXIT
export HOME="$w/u" GIT_CONFIG_NOSYSTEM=1 HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 HIMMEL_SUITE_LEDGER="$w/u/ledger"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR HIMMEL_FAST_LOCAL_CLOSURE HIMMEL_SUITES_LOCAL
a="$w/anchor" r="$w/work"
mkdir -p "$HOME" "$w/state" "$a/scripts" "$a/bin" "$r/scripts/handover" "$r/scripts/hooks" "$w/in" || broken "mkdir"

set_always() {
    awk -v list="$2" '/^FAST_LOCAL_ALWAYS="$/ {print; n=split(list,p," "); for(i=1;i<=n;i++) print p[i]; skip=1; next} skip && /^"$/ {skip=0} !skip {print}' \
        "$src/scripts/cr/impacted-suites.sh" > "$1/scripts/cr/impacted-suites.sh" || broken "always list"
}
for d in "$a" "$r"; do
    cp -R "$src/scripts/cr" "$src/scripts/lib" "$src/scripts/ci" "$d/scripts/" || broken "copy scripts"
    mkdir -p "$d/scripts/handover" || broken "copy the shared folder"; find "$src/scripts/handover" -maxdepth 1 -type f ! -name 'test-*' -exec cp {} "$d/scripts/handover/" \;
    find "$d/scripts" -name 'test-*' -exec rm -rf {} + || broken "drop copied suites"
    : > "$d/scripts/ci/tree-invariant-suites.txt"
done
one=scripts/test-fx-one.sh two=scripts/test-fx-two.sh
set_always "$a" "$one $two"
set_always "$r" "$one"

for f in "$one" "$two"; do printf ': orphan-check.sh\nexit 0\n' > "$r/$f"; done
printf '%s\t1\n%s\t1\n' "$one" "$two" > "$r/scripts/ci/suite-durations.tsv"
: > "$r/scripts/ci/suite-tiers.tsv"
printf 'fast_local_prepush_gate "$@"\n' > "$r/scripts/hooks/check-cr-before-push.sh"
printf '  - id: code-review-before-push\n' > "$r/.pre-commit-config.yaml"
printf 'a\n' > "$r/scripts/cr/orphan-check.sh"
printf '#!/usr/bin/env bash\nprintf "mode impacted\\nreason fixture\\nsuite %s\\nsuite %s\\n"\n' "$one" "$two" > "$r/scripts/ci/impacted-selection.sh"
cat > "$r/scripts/handover/suite-coverage.sh" <<'EOS'
#!/usr/bin/env bash
[ "$1" != --runner ] || shift 4
for s in "$@"; do printf '%s: runs in PR CI (cap 60s)\n' "$s"; done
EOS
cat > "$r/scripts/ci/run-shell-tests.sh" <<'EOS'
#!/usr/bin/env bash
printf 'mode full\nreason fixture\n' > "$SUITE_MANIFEST"
dir=$(cd "$(dirname "$2")" && pwd -P) || exit 2
real=$dir/$(basename "$2")
case "$real" in "$EV_ROOT"/*) ;; *) echo "runner stub: list outside the scratch root" >&2; exit 2 ;; esac
while IFS= read -r s; do printf 'ran 0 %s\n' "$s" >> "$SUITE_MANIFEST"; done < "$real"
d=$FAIL_LOG_DIR
: > "$d/.run-complete"
echo 'live-witness: on, 2 suites watched, 0 hard, 0 warn'
EOS

cat > "$w/stub.sh" <<'EOS'
#!/usr/bin/env bash
case "$(basename "$0")" in
    pr-check-context.sh)
        echo "pr-check-context: branch=feat/x"
        echo "pr-check-context: head=$(git rev-parse HEAD)"
        echo "pr-check-context: base=main"
        echo "pr-check-context: himmel_dir=$FX_HIMMEL_DIR" ;;
    panel-first-pass.sh) printf '## %s (0 found)\n' "Critical Issues" "Important Issues" "Suggestions" ;;
    orphan-check.sh) echo "orphan-check: 0 unaddressed phase-A candidate(s)" ;;
esac
exit 0
EOS
for n in pr-check-context panel-first-pass write-verdicts orphan-check clear-review-marker review-round; do
    for d in "$a" "$r"; do cp "$w/stub.sh" "$d/scripts/cr/$n.sh" || broken "stub $n"; done
done
cp "$w/stub.sh" "$r/scripts/check-ci.sh"
mv "$a/scripts/cr/pr-check-finish.sh" "$a/scripts/cr/pr-check-finish-real.sh" || broken "wrap finish"
cat > "$a/scripts/cr/pr-check-finish.sh" <<'EOS'
#!/usr/bin/env bash
args=("$@")
for ((i = 0; i < $#; i++)); do
    [ "${args[i]}" != --suites ] || cp "${args[i + 1]}" "$FX_SUITES"
done
exec bash "$(dirname "$0")/pr-check-finish-real.sh" "$@"
EOS
printf '#!/usr/bin/env bash\nexit 0\n' > "$a/bin/gh"
chmod +x "$a/bin/gh"

g() { git -C "$r" -c user.email=fixture -c user.name=Fixture -c commit.gpgSign=false "$@"; }
g init -q -b feat/x || broken "git init"
g add -A || broken "git add"
g commit -qm 'chore: old main' || broken "base commit"
base="$(g rev-parse HEAD)"
cp "$a/scripts/cr/impacted-suites.sh" "$r/scripts/cr/impacted-suites.sh" || broken "main's list"
g commit -qam 'chore: newer main' || broken "newer main commit"
newer="$(g rev-parse HEAD)"
g update-ref refs/remotes/origin/main "$newer" || broken "origin/main"

commit_edit() {
    g reset -q --hard "$base" || broken "reset"
    printf '# edit\n' >> "$r/$1"
    g commit -qam "fix: edit $1" || broken "head commit"
    head="$(g rev-parse HEAD)"
}
fast_local() {
    (cd "$r" && bash "$1/scripts/cr/impacted-suites.sh" --fast-local "$base..$head" --state-dir "$w/state" --lock-dir "$w/lock") > "$w/run" 2>&1 ||
        { cat "$w/run"; broken "--fast-local run"; }
}
run_list() {
    rm -rf "$r/.git/fast-local"
    fast_local "$1"
}
run_id() { awk -F '\t' '$1=="run_id" {print $2}' "$r/.git/fast-local/$head.tsv"; }
final_check() {
    was="$(run_id)"
    fast_local "$a"
    if [ "$(run_id)" = "$was" ]; then ran="no new run"; else ran="a new run"; fi
}
finish() {
    (cd "$r" && bash "$a/scripts/cr/impacted-suites.sh" "$base..$head") 2>/dev/null | sort -u > "$w/imp"
    awk -v one="$one" -v two="$two" '$0==one || $0==two {next} {print "SUITE " $0 " = SKIP fixture"}' "$w/imp" > "$w/in/suites"
    printf 'SUITE %s = PASS\nSUITE %s = %s\n' "$one" "$two" "$1" >> "$w/in/suites"
    echo x > "$w/in/verdicts"
    rc=0
    (cd "$r" && PATH="$a/bin:$PATH" HIMMEL_REPO="$a" FX_HIMMEL_DIR="$2" bash "$a/scripts/cr/pr-check-finish.sh" --prepublish --head "$head" --verdicts "$w/in/verdicts" --suites "$w/in/suites") > "$w/fin" 2>&1 || rc=$?
}
collected() { grep -c " = $1\$" "$FX_SUITES" 2>/dev/null; }
collect() {
    rm -f "$FX_SUITES"
    rc=0
    (cd "$r" && PATH="$a/bin:$PATH" HIMMEL_REPO="$a" FX_HIMMEL_DIR="$1" bash "$a/scripts/cr/pr-check-collect.sh" --prepublish --auto-finish-clean) > "$w/col" 2>&1 || rc=$?
}
gate() {
    grc=0
    (cd "$r" && bash "$a/scripts/cr/impacted-suites.sh" --fast-local-gate "$base..$head" --gate-source anchor) > "$w/gate" 2>/dev/null || grc=$?
}
bad=""
want() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "fails $1 (got $3, want $2)"; bad="$bad [$1]"; fi; }
says() { if grep -qF -- "$2" "$3"; then echo "ok    $1"; else echo "fails $1"; bad="$bad [$1]"; fi; }

echo "main's list: one, two. The branch's older list: one. The branch edits another review script, so finish runs from the branch."
commit_edit scripts/cr/orphan-check.sh
run_list "$a"
gate; want "main's copy ran: the fast-local gate accepts the record" 0 "$grc"
finish PASS "$r"; want "main's copy ran: the finish script accepts the same record" 0 "$rc"
collect "$r"; want "main's copy ran: the collect script closes a clean review with the same record" 0 "$rc"
want "main's copy ran: collect takes both suites from that record as PASS" 2 "$(collected PASS)"
final_check; want "main's copy ran: the final check takes the same record" "no new run" "$ran"

run_list "$r"
gate; want "the older copy ran, suite two is missing: the fast-local gate refuses" 1 "$grc"
finish PASS "$r"; want "the older copy ran, suite two is missing: the finish script refuses" 21 "$rc"
says "the finish refusal names main's copy and the command" "run: bash $(printf %q "$a/scripts/cr/impacted-suites.sh") --fast-local origin/main..$head" "$w/fin"
says "the gate refusal names the same copy" "bash \"$a/scripts/cr/impacted-suites.sh\" --fast-local" "$w/gate"
collect "$r"
want "the older copy ran, suite two is missing: collect takes no PASS from that record" 0 "$(collected PASS)"
want "and leaves suite two to CI" 1 "$(grep -cxF "SUITE $two = CI" "$FX_SUITES" 2>/dev/null)"
final_check; want "the older copy ran, suite two is missing: the final check runs the tests again" "a new run" "$ran"

echo "The branch changes the list itself: nothing moves."
commit_edit scripts/cr/impacted-suites.sh
run_list "$a"
finish PASS "$r"; want "own list, main's copy ran: finish still wants the branch's record" 21 "$rc"
run_list "$r"
finish CI "$r"; want "own list, own copy ran: finish accepts" 0 "$rc"
gate; want "own list, own copy ran: the fast-local gate still wants main's record" 1 "$grc"

echo "The checkout is behind: its list is one, main's is one, two. The branch is built on main."
set_always "$a" "$one"
base="$newer"
commit_edit scripts/cr/orphan-check.sh
run_list "$a"
finish PASS "$r"; want "checkout behind, its copy ran: the finish script refuses" 21 "$rc"
says "that refusal names the branch's copy and the command" "run: bash $(printf %q "$r/scripts/cr/impacted-suites.sh") --fast-local origin/main..$head" "$w/fin"

if [ -z "$bad" ]; then echo 'EVIDENCE-CLAIM holds'; exit 0; fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
