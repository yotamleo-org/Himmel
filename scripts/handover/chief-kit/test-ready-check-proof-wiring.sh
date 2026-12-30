#!/usr/bin/env bash
# Promise: ready-check fails a modified script that gains a long flag or owes proof with no live caller (Check 17b, the PR 7097 shape, never passing on an unreadable head or diff) and fails an owed-proof PR whose proof bar is missing, tautological or unwired (Check 7b, also under --only 7 with the head absent locally).
# shellcheck disable=SC2015,SC2034,SC2153,SC2154
KP=HIMMEL
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

PW_ORIGIN="$tmp/pw-origin.git"
PW_SEED="$tmp/pw-seed"
PW_N=0
PW_HEAD=""
PW_RUN=""
git init -q --bare "$PW_ORIGIN"
git -C "$PW_ORIGIN" symbolic-ref HEAD refs/heads/main
git init -q -b main "$PW_SEED"
git -C "$PW_SEED" config user.email t@example.com
git -C "$PW_SEED" config user.name tester
git -C "$PW_SEED" remote add origin "$PW_ORIGIN"
pw_w() { mkdir -p "$(dirname "$PW_SEED/$1")"; printf '%b' "$2" > "$PW_SEED/$1"; }
pw_w .github/workflows/ci.yml 'name: ci\non: [push]\njobs:\n  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: bash scripts/cr/panel-first-pass.sh\n'
pw_w scripts/cr/panel-first-pass.sh '#!/usr/bin/env bash\nset -u\npython3 -I scripts/cr/prefilter-rerank.py --model m\n'
pw_w scripts/cr/prefilter-rerank.py '#!/usr/bin/env python3\nimport argparse\np = argparse.ArgumentParser()\np.add_argument("--model")\nprint(p.parse_args())\n'
pw_w scripts/probe/orphan-tool.sh '#!/usr/bin/env bash\necho orphan\n'
pw_w README.md 'readme\n'
git -C "$PW_SEED" add -A
git -C "$PW_SEED" commit -q -m "chore: base"
PW_BASE=$(git -C "$PW_SEED" rev-parse HEAD)
git -C "$PW_SEED" push -q origin HEAD:refs/heads/main

pw_clone() {
    PW_N=$((PW_N + 1))
    PW_RUN="$tmp/pw-run-$PW_N"
    git clone -q --no-local "$PW_ORIGIN" "$PW_RUN"
}
pw_pr() {
    git -C "$PW_SEED" add -A
    git -C "$PW_SEED" commit -q -m "feat(x): [$KP-100] change $PW_N"
    PW_HEAD=$(git -C "$PW_SEED" rev-parse HEAD)
    [ "${1:-}" = nopublish ] || git -C "$PW_SEED" push -q -f origin "HEAD:refs/pull/$PR/head"
    git -C "$PW_SEED" reset -q --hard "$PW_BASE"
    pw_clone
}
pw_absent() { git -C "$PW_RUN" cat-file -e "$PW_HEAD^{commit}" 2>/dev/null && echo present || echo absent; }
pw_run() {
    local keep_repo="$REPO" keep_sha="$SHA"
    REPO="$PW_RUN"; SHA="$PW_HEAD"; STUB_HEAD="$PW_HEAD"
    : > "$GH_LOG"
    rc=0
    case "$1" in
        only7) out=$(RUN_MODE=only7 run) || rc=$? ;;
        *) out=$(run) || rc=$? ;;
    esac
    REPO="$keep_repo"; SHA="$keep_sha"; unset STUB_HEAD
}
PW_REAL_GIT=$(command -v git)
mkdir -p "$tmp/gitshim"
printf '#!/usr/bin/env bash\ncase " $* " in *" diff "*"--name-status"*) echo "fatal: shim" >&2; exit 128 ;; esac\nexec %s "$@"\n' "$PW_REAL_GIT" > "$tmp/gitshim/git"
chmod +x "$tmp/gitshim/git"
PW_REAL_PY=$(command -v python3)
mkdir -p "$tmp/pyshim"
printf '#!/usr/bin/env bash\ncase " $* " in *"proof-bar-lint.py"*) cat >/dev/null; exit 1 ;; esac\nexec %s "$@"\n' "$PW_REAL_PY" > "$tmp/pyshim/python3"
chmod +x "$tmp/pyshim/python3"

COV='## Ticket coverage\n- ask one: done\n'
PROOF_OK='Proof-command: bash scripts/cr/panel-first-pass.sh\nProof-pass: exit 0 and the shadow log has rows\nProof-fail: exit 1 and the shadow log is empty\n'
OWED='- the shadow log fills: owed -> proof by 2026-12-20\n'
RUN_FLAGS="--observe --contract no"
TAUT='- subagent pin drift is measured: owed -> proof by 2026-12-20\nProof-command: bash scripts/cr/panel-first-pass.sh\nProof-pass: jq .drift is over\nProof-fail: jq .drift is none\n'
NOCALLER='Proof-command: bash scripts/probe/orphan-tool.sh\nProof-pass: exit 0\nProof-fail: exit 1\n'
NOSCRIPT='Proof-command: bash scripts/probe/no-such-tool.sh\nProof-pass: exit 0\nProof-fail: exit 1\n'
SAME='Proof-command: bash scripts/cr/panel-first-pass.sh\nProof-pass: same output\nProof-fail: same output\n'

pw_flag() { pw_w scripts/cr/prefilter-rerank.py '#!/usr/bin/env python3\nimport argparse\np = argparse.ArgumentParser()\np.add_argument("--model")\np.add_argument("--shadow-log")\nprint(p.parse_args())\n'; }
pw_plain() { pw_w scripts/cr/prefilter-rerank.py '#!/usr/bin/env python3\nimport argparse\np = argparse.ArgumentParser()\np.add_argument("--model")\nprint("x", p.parse_args())\n'; }

pw_flag; pw_pr
check "17b PR 7097 replay: the head is absent locally" "$(pw_absent)" absent
STUB_BODY="${COV}Remaining: cutover once shadow-eval rows accumulate\n" pw_run full
contains "17b 7097 replay FAILs" "$out" "[FAIL] 17b. modified-script wiring:"
contains "17b 7097 replay names the flag and the script" "$out" "scripts/cr/prefilter-rerank.py adds --shadow-log"
check "17b 7097 replay: the check fetched the head itself" "$(pw_absent)" present
[ "$rc" -ne 0 ] && echo "ok - 17b 7097 replay: exit non-zero" || { echo "FAIL - 17b 7097 replay: exit 0"; fails=$((fails+1)); }

STUB_BODY="$COV" pw_run full
contains "17b a new flag with no caller, proof or Remaining line FAILs" "$out" "[FAIL] 17b. modified-script wiring:"
STUB_BODY="${COV}Remaining: pass --shadow-log from panel-first-pass.sh in the next slice\n" pw_run full
contains "17b a Remaining line naming the flag as the next wiring step passes" "$out" "[PASS] 17b. modified-script wiring"
STUB_BODY="${COV}Proof-command: python3 -I scripts/cr/prefilter-rerank.py --shadow-log /dev/null\n" pw_run full
contains "17b a Proof-command passing the flag passes" "$out" "[PASS] 17b. modified-script wiring"
STUB_BODY="${COV}Proof-command: HIMMEL_CR_SHADOW_LOG=/dev/null python3 -I scripts/cr/prefilter-rerank.py\n" pw_run full
contains "17b a Proof-command setting the flag's env seam passes" "$out" "[PASS] 17b. modified-script wiring"

pw_flag; pw_w scripts/cr/panel-first-pass.sh '#!/usr/bin/env bash\nset -u\npython3 -I scripts/cr/prefilter-rerank.py --model m --shadow-log /dev/null\n'; pw_pr
STUB_BODY="$COV" pw_run full
contains "17b a live caller passing the flag passes" "$out" "[PASS] 17b. modified-script wiring"

pw_plain; pw_pr
STUB_BODY="$COV" pw_run full
contains "17b an ordinary bugfix to a wired script passes" "$out" "[PASS] 17b. modified-script wiring"
pw_w README.md 'readme two\n'; pw_pr
STUB_BODY="$COV" pw_run full
notcontains "17b a doc-only PR prints nothing" "$out" "] 17b."

pw_w scripts/probe/orphan-tool.sh '#!/usr/bin/env bash\necho orphan two\n'; pw_pr
STUB_BODY="${COV}- scripts/probe/orphan-tool.sh is run by hand: owed -> proof by 2026-12-20\n" pw_run full
contains "17b owed -> proof naming an unwired script FAILs" "$out" "scripts/probe/orphan-tool.sh: an owed-proof or accumulation PR needs a live caller"
STUB_BODY="${COV}- scripts/probe/orphan-tool.sh is run by hand: owed -> proof by 2026-12-20\nProof-command: bash scripts/probe/orphan-tool.sh\n" pw_run full
contains "17b a manual proof CLI its Proof-command invokes passes" "$out" "[PASS] 17b. modified-script wiring"
STUB_BODY="${COV}Remaining: cutover once scripts/probe/orphan-tool.sh rows accumulate\nProof-command: bash scripts/probe/orphan-tool.sh\n" pw_run full
contains "17b an accumulation Remaining line gets no manual-CLI exemption" "$out" "scripts/probe/orphan-tool.sh: an owed-proof or accumulation PR needs a live caller"
STUB_BODY="$COV" pw_run full
contains "17b an unwired legacy script touched by an ordinary PR passes" "$out" "[PASS] 17b. modified-script wiring"
STUB_BODY="$COV| a cell | owed -> proof on a script |\n" pw_run full
contains "17b prose that only mentions owed -> proof makes no modified script owe a caller" "$out" "[PASS] 17b. modified-script wiring"

pw_flag; pw_pr nopublish
STUB_BODY="$COV" pw_run full
contains "17b an unfetchable head FAILs, never PASSes" "$out" "[FAIL] 17b. modified-script wiring not checked (cannot fetch PR head $PW_HEAD"
notcontains "17b an unfetchable head never prints a 17b PASS" "$out" "[PASS] 17b."
contains "13745 a fetch that works without the head says so" "$out" "fetched, but the pull request head does not hold it"
git -C "$PW_SEED" checkout -q --orphan pw-orphan
git -C "$PW_SEED" commit -q --allow-empty -m "chore: unrelated history"
PW_HEAD=$(git -C "$PW_SEED" rev-parse HEAD)
git -C "$PW_SEED" push -q -f origin "HEAD:refs/pull/$PR/head"
git -C "$PW_SEED" checkout -q -f main
pw_clone
STUB_BODY="$COV" pw_run full
contains "17b a head with no merge-base FAILs" "$out" "[FAIL] 17b. modified-script wiring not checked (cannot read the merge-base with origin/main)"
pw_flag; pw_pr
PATH="$tmp/gitshim:$PATH" STUB_BODY="$COV" pw_run full
contains "17b a failing diff FAILs, never PASSes" "$out" "[FAIL] 17b. modified-script wiring not checked (cannot read the diff against the merge-base)"

pw_w scripts/cr/prefilter-rerank.py '#!/usr/bin/env python3\nimport argparse\np = argparse.ArgumentParser()\np.add_argument("--model")\np.add_argument(\n    "--shadow-log",\n    help="x",\n)\nprint(p.parse_args())\n'; pw_pr
STUB_BODY="$COV" pw_run full
contains "17b a flag declared on the line after add_argument( is seen" "$out" "scripts/cr/prefilter-rerank.py adds --shadow-log"

pw_w scripts/cr/prefilter-rerank.py '#!/usr/bin/env python3\nimport argparse\np = argparse.ArgumentParser()\np.add_argument("--model")\np.add_argument(\n    "-s", "--shadow-log",\n)\nprint(p.parse_args())\n'; pw_pr
STUB_BODY="$COV" pw_run full
contains "17b a long flag after a short alias on the continuation line is seen" "$out" "[FAIL] 17b. modified-script wiring:"

pw_w scripts/cr/panel-first-pass.sh '#!/usr/bin/env bash\nset -u\npython3 -I scripts/cr/prefilter-rerank.py --model m\ngetopt -o s -l shadow-log:\n'; pw_pr
STUB_BODY="$COV" pw_run full
contains "17b a getopt -l long name is seen" "$out" "scripts/cr/panel-first-pass.sh adds --shadow-log"
pw_w scripts/cr/panel-first-pass.sh '#!/usr/bin/env bash\nset -u\npython3 -I scripts/cr/prefilter-rerank.py --model m\ngetopt --longoptions model,shadow-log\n'; pw_pr
STUB_BODY="$COV" pw_run full
contains "17b a getopt --longoptions list names the flag in it" "$out" "--shadow-log"
notcontains "17b a getopt --longoptions list never names --longoptions as the flag" "$out" "--longoptions"

pw_w scripts/cr/prefilter-rerank.py '#!/usr/bin/env python3\nimport argparse\np = argparse.ArgumentParser()\np.add_argument("--model")\np.add_argument("--long")\nprint(p.parse_args())\n'; pw_pr
STUB_BODY="$COV" pw_run full
contains "17b an argparse flag literally named --long is seen" "$out" "scripts/cr/prefilter-rerank.py adds --long"

pw_w scripts/cr/prefilter-rerank.py '#!/usr/bin/env python3\nimport argparse\np = argparse.ArgumentParser(\n    description="see --other-tool for more",\n)\np.add_argument("--model")\nprint(p.parse_args())\n'; pw_pr
STUB_BODY="$COV" pw_run full
contains "17b a flag named in an ArgumentParser( description is not a new flag" "$out" "[PASS] 17b. modified-script wiring"

pw_w scripts/cr/panel-first-pass.sh '#!/usr/bin/env bash\nset -u\npython3 -I scripts/cr/prefilter-rerank.py --model m\ncase x in\n  "--shadow-log") shift ;;\nesac\n'; pw_pr
STUB_BODY="$COV" pw_run full
contains "17b a double-quoted case arm flag is seen" "$out" "scripts/cr/panel-first-pass.sh adds --shadow-log"

PW_STAND_IN='#!/usr/bin/env bash\nset -u\npython3 -I scripts/cr/prefilter-rerank.py --model m\ncat > gh <<EOF\ncase x in\n  *"--state open"*) ;;\nesac\nEOF\n'
pw_w scripts/cr/panel-first-pass.sh "$PW_STAND_IN"; pw_pr
STUB_BODY="$COV" pw_run full
contains "17b a flag in a stand-in the script writes into a file is not its own" "$out" "[PASS] 17b. modified-script wiring"
pw_w scripts/cr/panel-first-pass.sh "${PW_STAND_IN}case x in\n  --shadow-log) shift ;;\nesac\n"; pw_pr
STUB_BODY="$COV" pw_run full
contains "17b a real flag beside a written stand-in still FAILs" "$out" "scripts/cr/panel-first-pass.sh adds --shadow-log"
notcontains "17b the stand-in's flag is not named beside the real one" "$out" "adds --state"
pw_w scripts/cr/panel-first-pass.sh '#!/usr/bin/env bash\nset -u\npython3 -I scripts/cr/prefilter-rerank.py --model m\ncat > gh <<EOF\ncase x in\n  --shadow-log) shift ;;\nesac\n'; pw_pr
STUB_BODY="$COV" pw_run full
contains "17b a here-document that never closes hides nothing" "$out" "scripts/cr/panel-first-pass.sh adds --shadow-log"
cat > "$PW_SEED/scripts/cr/panel-first-pass.sh" <<'FIXTURE'
#!/usr/bin/env bash
set -u
python3 -I scripts/cr/prefilter-rerank.py --model m
cat > gh <<EOF
$(case x in
  --shadow-log) echo y ;;
esac)
EOF
FIXTURE
pw_pr
STUB_BODY="$COV" pw_run full
contains "17b a flag the script itself runs inside a here-document still counts" "$out" "scripts/cr/panel-first-pass.sh adds --shadow-log"
cat > "$PW_SEED/scripts/cr/panel-first-pass.sh" <<'FIXTURE'
#!/usr/bin/env bash
set -u
python3 -I scripts/cr/prefilter-rerank.py --model m
cat > gh <<'EOF-GH'
case x in
  --state) $(shift) ;;
esac
EOF-GH
FIXTURE
pw_pr
STUB_BODY="$COV" pw_run full
contains "17b a quoted stand-in with a dashed end word is not the script's own" "$out" "[PASS] 17b. modified-script wiring"
cat > "$PW_SEED/scripts/cr/panel-first-pass.sh" <<'FIXTURE'
#!/usr/bin/env bash
set -u
python3 -I scripts/cr/prefilter-rerank.py --model m
bash <<'EOF' > >(tee "$log")
case x in
  --shadow-log) shift ;;
esac
EOF
FIXTURE
pw_pr
STUB_BODY="$COV" pw_run full
contains "17b a here-document bash runs beside a process substitution still counts" "$out" "scripts/cr/panel-first-pass.sh adds --shadow-log"
for opener in "<<'RUN' >\"\$log\" && cat \"\$log\"" "<<'RUN' >\"\$log\" && cat <<'END' >note"; do
    printf '%s\n' '#!/usr/bin/env bash' 'set -u' 'python3 -I scripts/cr/prefilter-rerank.py --model m' "bash $opener" \
        'case x in' '  --shadow-log) shift ;;' 'esac' RUN >"$PW_SEED/scripts/cr/panel-first-pass.sh"
    case "$opener" in *END*) printf '%s\n' text END >>"$PW_SEED/scripts/cr/panel-first-pass.sh" ;; esac
    pw_pr
    STUB_BODY="$COV" pw_run full
    contains "17b a here-document bash runs counts beside a later cat: $opener" "$out" "scripts/cr/panel-first-pass.sh adds --shadow-log"
done
for line in "bash -s -- \"\$(cat ids)\" <<'RUN' >\"\$log\"" "cat <<<\"\$x\" >note; bash <<'RUN'"; do
    printf '%s\n' '#!/usr/bin/env bash' 'set -u' 'python3 -I scripts/cr/prefilter-rerank.py --model m' "$line" \
        'case x in' '  --shadow-log) shift ;;' 'esac' RUN >"$PW_SEED/scripts/cr/panel-first-pass.sh"
    pw_pr
    STUB_BODY="$COV" pw_run full
    contains "17b a here-document bash runs counts when a cat only feeds its line: $line" "$out" "scripts/cr/panel-first-pass.sh adds --shadow-log"
done
PW_REAL_AWK=$(command -v awk)
export PW_REAL_AWK
mkdir -p "$tmp/awkshim"
cat > "$tmp/awkshim/awk" <<'SHIM'
#!/usr/bin/env bash
case "$1" in *"held[++n]"*) exit 2 ;; esac
exec "$PW_REAL_AWK" "$@"
SHIM
chmod +x "$tmp/awkshim/awk"
PATH="$tmp/awkshim:$PATH" STUB_BODY="$COV" pw_run full
contains "17b a failing here-document filter FAILs, never PASSes" "$out" "scripts/cr/panel-first-pass.sh: cannot read its diff against the merge-base"

pw_plain; pw_pr
STUB_BODY="$COV" pw_run full
notcontains "7b a PR owing no proof prints nothing" "$out" "] 7b."
STUB_BODY="$COV| a table cell | owed -> proof on an unwired script | FAIL |\n" pw_run full
notcontains "7b prose that only mentions owed -> proof is not an owed ask" "$out" "] 7b."
STUB_BODY="$COV\n11061 live proof: owed → proof by 2026-12-05\n" pw_run full
notcontains "7b the PR 5894 owed line without a bar is not judged as an owed ask" "$out" "] 7b."
STUB_BODY="$COV$OWED$PROOF_OK" pw_run full
contains "7b a complete bar with a wired command passes" "$out" "[PASS] 7b. proof bar"
STUB_BODY="$COV$OWED" pw_run full
contains "7b a missing bar FAILs" "$out" "[FAIL] 7b. proof bar: the shadow log fills: missing Proof-command"
PATH="$tmp/pyshim:$PATH" STUB_BODY="$COV$OWED$PROOF_OK" pw_run full
contains "7b a lint that dies with rc 1 and no output FAILs, never PASSes" "$out" "[FAIL] 7b. proof bar not checked (proof-bar-lint.py exited 1"
notcontains "7b a lint that dies silently never prints a 7b PASS" "$out" "[PASS] 7b."
STUB_BODY="$COV$OWED$SAME" pw_run full
contains "7b equal pass and fail lines FAIL" "$out" "Proof-pass equals Proof-fail"
STUB_BODY="$COV$TAUT" pw_run full
contains "7b a tautological metric FAILs" "$out" "[FAIL] 7b. proof bar:"
contains "7b the tautology lint names the cited field" "$out" "cites .drift"
STUB_BODY="$COV$OWED$NOCALLER" pw_run full
contains "7b a command script with no live caller FAILs" "$out" "Proof-command path scripts/probe/orphan-tool.sh has no live caller at the head"
STUB_BODY="$COV$OWED$NOSCRIPT" pw_run full
contains "7b a command script absent at the head FAILs" "$out" "does not exist"

pw_plain; pw_pr
check "7b --only 7: the head is absent locally" "$(pw_absent)" absent
STUB_BODY="$COV$OWED$PROOF_OK" pw_run only7
contains "7b --only 7 fetches the absent head and judges the proof path" "$out" "[PASS] 7b. proof bar"
check "7b --only 7: the head was fetched" "$(pw_absent)" present
pw_plain; pw_pr
STUB_BODY="$COV$OWED$NOCALLER" pw_run only7
contains "7b --only 7 judges the proof path of the fetched head" "$out" "Proof-command path scripts/probe/orphan-tool.sh has no live caller at the head"
[ "$rc" -ne 0 ] && echo "ok - 7b --only 7: a bad bar exits non-zero" || { echo "FAIL - 7b --only 7: a bad bar exited 0"; fails=$((fails+1)); }
STUB_BODY="$COV$OWED" pw_run only7
contains "7b --only 7 FAILs a missing bar" "$out" "[FAIL] 7b. proof bar: the shadow log fills: missing Proof-command"
notcontains "7b --only 7 never runs 17b" "$out" "17b."
pw_plain; pw_pr nopublish
STUB_BODY="$COV$OWED$PROOF_OK" pw_run only7
contains "7b --only 7 FAILs an unfetchable head" "$out" "[FAIL] 7b. proof bar not checked (cannot fetch PR head $PW_HEAD"
PW_HEAD=""
STUB_BODY="$COV$OWED$PROOF_OK" pw_run only7
contains "7b --only 7 FAILs an unreadable head" "$out" "[FAIL] 7b. proof bar not checked (cannot read the PR head)"

if [ -n "${_TIMEOUT_BIN:-$(command -v timeout || command -v gtimeout)}" ]; then
    pw_real_sleep=$(command -v sleep)
    mkdir -p "$tmp/fetchshim" "$tmp/hangshim"
    pw_real_timeout=$(command -v timeout || command -v gtimeout)
    mkdir -p "$tmp/boundshim" "$tmp/slowshim" "$tmp/credshim"
    printf '#!/usr/bin/env bash\ncase " $* " in *"refs/heads/main:"*) exec %s 600 ;; esac\nexec %s "$@"\n' "$pw_real_sleep" "$PW_REAL_GIT" > "$tmp/hangshim/git"
    printf '#!/usr/bin/env bash\ncase " $* " in *" fetch "*"refs/heads/main:"*) %s 1 ;; *" fetch "*"refs/pull/"*) exec %s 600 ;; esac\nexec %s "$@"\n' "$pw_real_sleep" "$pw_real_sleep" "$PW_REAL_GIT" > "$tmp/slowshim/git"
    printf '#!/usr/bin/env bash\ncase " $* " in *" fetch "*) [ -e %q ] || { : > %q; echo "fatal: first fault" >&2; exit 128; }; echo "fatal: unable to access https://u:pw@hidden/tail@h.invalid/x" >&2; exit 128 ;; esac\nexec %s "$@"\n' "$tmp/credshim.seen" "$tmp/credshim.seen" "$PW_REAL_GIT" > "$tmp/credshim/git"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nexec %s "$@"\n' "$tmp/bounds.log" "$pw_real_timeout" > "$tmp/boundshim/timeout"
    printf '#!/usr/bin/env bash\n' > "$tmp/fetchshim/sleep"
    chmod +x "$tmp/fetchshim/sleep" "$tmp/hangshim/git" "$tmp/slowshim/git" "$tmp/credshim/git" "$tmp/boundshim/timeout"
    pw_lock() {
        pw_plain; pw_pr
        git -C "$PW_SEED" commit -q --allow-empty -m "chore: main moves"
        PW_BASE=$(git -C "$PW_SEED" rev-parse HEAD)
        git -C "$PW_SEED" push -q origin HEAD:refs/heads/main
        PW_LOCK="$PW_RUN/.git/refs/remotes/origin/main.lock"
        mkdir -p "${PW_LOCK%/*}"
        : > "$PW_LOCK"
    }
    pw_lock
    printf '#!/usr/bin/env bash\n[ ! /dev/stdout -ef /dev/null ] || exec %q "$@"\nrm -f %q\n' "$pw_real_sleep" "$PW_LOCK" > "$tmp/fetchshim/sleep"
    PATH="$tmp/fetchshim:$PATH" STUB_BODY="$COV" pw_run full
    contains "13745 a lock released after the first try: the fetch is tried again and passes" "$out" "[PASS] 17b. modified-script wiring"
    notcontains "13745 a released lock leaves no fetch failure" "$out" "cannot fetch"
    pw_lock
    printf "#!/usr/bin/env bash\n[ ! /dev/stdout -ef /dev/null ] || exec %q \"\$@\"\ncase \"\$1\" in 1|2) echo \"\$1\" >> %q ;; *) exec %q \"\$@\" ;; esac\n" "$pw_real_sleep" "$tmp/pauses.log" "$pw_real_sleep" > "$tmp/fetchshim/sleep"
    : > "$tmp/pauses.log"
    PATH="$tmp/fetchshim:$PATH" STUB_BODY="$COV" pw_run full
    contains "13745 a lock held for good FAILs with git's own words" "$out" "[FAIL] 17b. modified-script wiring not checked (cannot fetch origin/main: error: cannot lock ref"
    notcontains "13745 a lock held for good never passes 17b" "$out" "[PASS] 17b."
    check "13745 a lock held for good is tried three times, with two pauses" "$(tr '\n' ' ' < "$tmp/pauses.log")" "1 2 "
    pw_plain; pw_pr
    PATH="$tmp/hangshim:$PATH" READY_CHECK_FETCH_LIMIT=1 STUB_BODY="$COV" pw_run full
    contains "13745 a fetch that never ends is stopped and the row says so" "$out" "cannot fetch origin/main: timed out, limit 1 s"
    pw_plain; pw_pr
    : > "$tmp/bounds.log"
    PATH="$tmp/boundshim:$PATH" STUB_BODY="$COV" pw_run full
    check "13745 the first try of the first fetch gets the whole 25 s" "$(grep -m1 ' git fetch ' "$tmp/bounds.log" | cut -d' ' -f1-3)" "-k 5 25"
    pw_plain; pw_pr
    : > "$tmp/bounds.log"
    PATH="$tmp/boundshim:$tmp/slowshim:$PATH" READY_CHECK_FETCH_LIMIT=8 STUB_BODY="$COV" pw_run full
    contains "13745 a head that never answers after a slow main FAILs as timed out" "$out" "cannot fetch PR head $PW_HEAD: timed out, limit 8 s"
    check "13745 the head's fetch gets only what main left" "$(grep ' git fetch .*refs/pull/' "$tmp/bounds.log" | head -n1 | cut -d' ' -f3 | grep -cx '[1-7]')" "1"
    pw_plain; pw_pr
    : > "$tmp/bounds.log"
    PATH="$tmp/boundshim:$tmp/credshim:$tmp/fetchshim:$PATH" READY_CHECK_FETCH_LIMIT=99 STUB_BODY="$COV" pw_run full
    contains "13745 a password in an address is left out" "$out" "https://h.invalid/x"
    notcontains "13745 no part of that password is printed" "$out" "hidden"
    contains "13745 two different failures are both shown" "$out" "first try: fatal: first fault"
    check "13745 the test setting cannot raise the limit" "$(grep -m1 ' git fetch ' "$tmp/bounds.log" | cut -d' ' -f1-3)" "-k 5 25"
else
    echo "SKIP - 13745 fetch rows: no timeout binary"
fi

if [ "$fails" -eq 0 ]; then
    echo "all passed"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
