#!/usr/bin/env bash
# Shard of test-block-write-into-main-checkout.sh (split, so each
# suite stays under its CI per-suite cap): the cd/cwd-tracking and
# install/rsync/dd/eval rows (and its CR rounds).
# Same fixtures + harness as the parent suite via lib-test-write-fence.sh;
# the FIXTURE RULE lives in test-block-write-into-main-checkout.sh.
# shellcheck disable=SC2154  # pass/fail are defined by the sourced lib
# shellcheck source=lib-test-write-fence.sh
. "$(dirname "$0")/lib-test-write-fence.sh"

echo "== install/rsync/dd/cd-then-relative/eval-bash-c pre-existing gaps =="

check_both "13 install SRC into primary (last operand)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"install $FIX/wt/src.txt $FIX/primary/dest.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "13b install SRC into wt (last operand) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"install $FIX/wt/src.txt $FIX/wt/dest.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "14 install -t primary" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"install -t $FIX/primary $FIX/wt/src.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "14b install -t wt allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"install -t $FIX/wt $FIX/wt/src.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "14c install --target-directory=primary" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"install --target-directory=$FIX/primary $FIX/wt/src.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "15 rsync SRC into primary" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rsync -a $FIX/wt/src.txt $FIX/primary/dest.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "15b rsync SRC into wt allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rsync -a $FIX/wt/src.txt $FIX/wt/dest.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "16 dd of=primary" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"dd if=/dev/zero of=$FIX/primary/dd.img\",\"cwd\":\"$FIX/wt\"}}"
check_both "16b dd of=wt allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"dd if=/dev/zero of=$FIX/wt/dd.img\",\"cwd\":\"$FIX/wt\"}}"

check_both "17 cd primary && echo x > a.txt (relative write after cd)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "17b cd wt && echo x > a.txt (relative write after cd) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "18 cd primary; echo x > a.txt (relative write after cd)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "18b cd wt; echo x > a.txt (relative write after cd) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "19 eval redirect into primary" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"eval \\\"echo hi > $FIX/primary/a.txt\\\"\",\"cwd\":\"$FIX/wt\"}}"
check_both "19b eval redirect into wt (provably scratch) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"eval \\\"echo hi > $FIX/wt/a.txt\\\"\",\"cwd\":\"$FIX/wt\"}}"

check_both "20 bash -c redirect into primary" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -c \\\"echo hi > $FIX/primary/a.txt\\\"\",\"cwd\":\"$FIX/wt\"}}"
check_both "20b bash -c redirect into wt (provably scratch) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -c \\\"echo hi > $FIX/wt/a.txt\\\"\",\"cwd\":\"$FIX/wt\"}}"

check_both "21 sh -c cp into primary" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sh -c \\\"cp $FIX/wt/src.txt $FIX/primary/dest.txt\\\"\",\"cwd\":\"$FIX/wt\"}}"
check_both "21b sh -c cp into wt (provably scratch) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sh -c \\\"cp $FIX/wt/src.txt $FIX/wt/dest.txt\\\"\",\"cwd\":\"$FIX/wt\"}}"

check_both "22 zsh -c rm into primary" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"zsh -c \\\"rm $FIX/primary/a.txt\\\"\",\"cwd\":\"$FIX/wt\"}}"
check_both "22b zsh -c rm into wt (provably scratch) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"zsh -c \\\"rm $FIX/wt/wtfile.txt\\\"\",\"cwd\":\"$FIX/wt\"}}"

echo "== CR follow-up fixes (codex-1/2/3) =="

check_both "23 install -d primary/newdir (directory-creation mode) denies (codex-2)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"install -d $FIX/primary/newdir\",\"cwd\":\"$FIX/wt\"}}"
check_both "23b install -d wt/newdir (directory-creation mode) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"install -d $FIX/wt/newdir\",\"cwd\":\"$FIX/wt\"}}"

check_both "24 popd; cd ../elsewhere && echo x > a.txt (relative cd after popd stays unresolved) denies (codex-1)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"popd; cd ../elsewhere && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "24b popd; cd $FIX/wt && echo x > a.txt (absolute cd after popd re-resolves) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"popd; cd $FIX/wt && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "25 bash -ce redirect into primary (combined short-flag cluster) denies (codex-3)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -ce \\\"echo hi > $FIX/primary/a.txt\\\"\",\"cwd\":\"$FIX/wt\"}}"
check_both "25b bash -ce redirect into wt (combined short-flag cluster) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -ce \\\"echo hi > $FIX/wt/a.txt\\\"\",\"cwd\":\"$FIX/wt\"}}"

check_both "26 eval 'echo hi >primary/a.txt' (attached redirect target) denies (codex-1)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"eval 'echo hi >$FIX/primary/a.txt'\",\"cwd\":\"$FIX/wt\"}}"
check_both "26b eval 'echo hi >wt/a.txt' (attached redirect target) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"eval 'echo hi >$FIX/wt/a.txt'\",\"cwd\":\"$FIX/wt\"}}"
check_both "26c bash -c \"echo hi >primary/a.txt\" (attached redirect target) denies (codex-1)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -c \\\"echo hi >$FIX/primary/a.txt\\\"\",\"cwd\":\"$FIX/wt\"}}"

echo "== CR round 3 (codex-1/2 on the interp-body scan) =="

check_both "27 bash -c 'cd primary && git commit' denies (codex-1 round 3)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -c 'cd $FIX/primary && git commit --allow-empty -m x'\",\"cwd\":\"$FIX/wt\"}}"
check_both "27b bash -c 'cd wt && git commit' allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -c 'cd $FIX/wt && git commit --allow-empty -m x'\",\"cwd\":\"$FIX/wt\"}}"

check_both "28 bash -c 'cd primary; echo x > a.txt' denies (codex-2 round 3)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -c 'cd $FIX/primary; echo x > a.txt'\",\"cwd\":\"$FIX/wt\"}}"
check_both "28b bash -c 'cd wt; echo x > a.txt' allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -c 'cd $FIX/wt; echo x > a.txt'\",\"cwd\":\"$FIX/wt\"}}"

echo "== CR round 4 (codex-1 on the interp-body scan) =="

check_both "29 bash -c 'cd primary; echo x > a.txt; cd wt' denies (codex-1 round 4)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -c 'cd $FIX/primary; echo x > a.txt; cd $FIX/wt'\",\"cwd\":\"$FIX/wt\"}}"
check_both "29b bash -c 'cd wt; echo x > a.txt; cd wt' allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -c 'cd $FIX/wt; echo x > a.txt; cd $FIX/wt'\",\"cwd\":\"$FIX/wt\"}}"

echo "== CR round 5 (codex-1 on 'cd --' handling) =="

check_both "30 cd -- primary; echo x > a.txt' denies (codex-1 round 5)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd -- $FIX/primary; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "30b cd -- wt; echo x > a.txt' allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd -- $FIX/wt; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "30c cd -- primary && git commit denies (codex-1 round 5, git-arm)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd -- $FIX/primary && git commit --allow-empty -m x\",\"cwd\":\"$FIX/wt\"}}"
check_both "30d cd -- wt && git commit allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd -- $FIX/wt && git commit --allow-empty -m x\",\"cwd\":\"$FIX/wt\"}}"

echo "== CR round 6 (codex-3, rsync separated-value options) =="

check_both "31 rsync SRC primary/dest --exclude pattern denies (codex-3 round 6)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rsync -a $FIX/wt/ $FIX/primary/dest --exclude pattern\",\"cwd\":\"$FIX/wt\"}}"
check_both "31b rsync SRC wt/dest --exclude pattern allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rsync -a $FIX/wt/ $FIX/wt/dest --exclude pattern\",\"cwd\":\"$FIX/wt\"}}"

echo "== CR round 7 (CodeRabbit review, PR #1307) =="

check_both "32 cd primary; pushd; echo x > a.txt denies (bare pushd not HOME, CodeRabbit #1307)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; pushd; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "32b cd wt; pushd; echo x > a.txt allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt; pushd; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "33 pushd primary; pushd wt; pushd +1; echo x > a.txt denies (CodeRabbit #1307)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"pushd $FIX/primary; pushd $FIX/wt; pushd +1; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "33b same, but absolute write target allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"pushd $FIX/primary; pushd $FIX/wt; pushd +1; echo x > $FIX/wt/a.txt\",\"cwd\":\"$FIX/wt\"}}"

F34_CMD="cd \`echo $FIX/primary\`; echo x > a.txt"
F34_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$F34_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "34 cd \`echo primary\`; echo x > a.txt denies (CodeRabbit #1307)" block "$F34_JSON"
check_both_reason "34 fail-closed deny names the one-literal-write retry" "$F34_JSON" \
    "one write per Bash call"
F34B_CMD="cd \`echo $FIX/primary\`; echo x > $FIX/wt/a.txt"
F34B_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$F34B_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "34b same, but absolute write target allows" allow "$F34B_JSON"

F35_CMD="/bin/sh -c \"echo hi > $FIX/primary/a.txt\""
F35_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$F35_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "35 /bin/sh -c denies path-qualified shell body write (CodeRabbit #1307)" block "$F35_JSON"
F35B_CMD="/bin/sh -c \"echo hi > $FIX/wt/a.txt\""
F35B_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$F35B_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "35b /bin/sh -c allows a worktree body write" allow "$F35B_JSON"

check_both "36 install SRC primary/dest -m 755 denies (CodeRabbit #1307)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"install $FIX/wt/src.txt $FIX/primary/dest.txt -m 755\",\"cwd\":\"$FIX/wt\"}}"
check_both "36b install SRC wt/dest -m 755 allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"install $FIX/wt/src.txt $FIX/wt/dest.txt -m 755\",\"cwd\":\"$FIX/wt\"}}"

check_both "37 rsync SRC primary/dest -T /tmp/foo denies (CodeRabbit #1307)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rsync -a $FIX/wt/src.txt $FIX/primary/dest.txt -T /tmp/foo\",\"cwd\":\"$FIX/wt\"}}"
check_both "37b rsync SRC wt/dest -T /tmp/foo allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rsync -a $FIX/wt/src.txt $FIX/wt/dest.txt -T /tmp/foo\",\"cwd\":\"$FIX/wt\"}}"

F38_CMD="bash -c 'dd if=/dev/zero of=$FIX/primary/dd.img'"
F38_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$F38_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "38 bash -c dd of=primary/dd.img denies (CodeRabbit #1307)" block "$F38_JSON"
F38B_CMD="bash -c 'dd if=/dev/zero of=$FIX/wt/dd.img'"
F38B_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$F38B_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "38b bash -c dd of=wt/dd.img allows" allow "$F38B_JSON"

echo "== CR round 8 (CodeRabbit review threads, PR #1307) =="

F39_CMD="dash -c \"echo hi > $FIX/primary/a.txt\""
F39_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$F39_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "39 dash -c denies a primary body write (CodeRabbit #1307)" block "$F39_JSON"
F39B_CMD="dash -c \"echo hi > $FIX/wt/a.txt\""
F39B_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$F39B_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "39b dash -c allows a worktree body write" allow "$F39B_JSON"

check_both "40 rsync SRC primary/dest --iconv utf8 denies (CodeRabbit #1307)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rsync -a $FIX/wt/src.txt $FIX/primary/dest.txt --iconv utf8\",\"cwd\":\"$FIX/wt\"}}"
check_both "40b rsync SRC wt/dest --iconv utf8 allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rsync -a $FIX/wt/src.txt $FIX/wt/dest.txt --iconv utf8\",\"cwd\":\"$FIX/wt\"}}"

check_both "41 rsync ./ user@host:/srv/app from primary cwd allows (remote dest, CodeRabbit #1307)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rsync -a ./ user@host:/srv/app\",\"cwd\":\"$FIX/primary\"}}"
check_both "41b rsync SRC primary/dest (local) still denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rsync -a $FIX/wt/src.txt $FIX/primary/dest.txt\",\"cwd\":\"$FIX/wt\"}}"

F42_CMD="bash -c 'install --target-directory=$FIX/primary $FIX/wt/src.txt'"
F42_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$F42_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "42 bash -c install --target-directory=primary denies (CodeRabbit #1307)" block "$F42_JSON"
F42B_CMD="bash -c 'install --target-directory=$FIX/wt $FIX/wt/src.txt'"
F42B_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$F42B_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "42b bash -c install --target-directory=wt allows" allow "$F42B_JSON"

echo "== CR round 9 (judge J1307O verdict — union fix: cd tracking may only ADD denies, C1) =="

check_both "43 fromP: cd wt/nope; echo x > a.txt (nonexistent cd target shape) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt/nope; echo x > a.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "44 fromP: cd wt/nope; touch b.txt (same shape, touch) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt/nope; touch b.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "45 fromP: cd wt/nope; cp wt/src.txt b.txt (same shape, cp dest) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt/nope; cp $FIX/wt/src.txt b.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "46 fromP: cd primary || cd wt; echo x > a.txt (primary-cwd half — first cd succeeds so the || never runs) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary || cd $FIX/wt; echo x > a.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "47 fromP: (cd wt && true); echo x > a.txt (subshell cd never escapes) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"(cd $FIX/wt && true); echo x > a.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "48 fromP: false && cd wt; echo x > a.txt (short-circuited cd never runs) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"false && cd $FIX/wt; echo x > a.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "49 fromP: true || cd wt; echo x > a.txt (short-circuited cd never runs) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"true || cd $FIX/wt; echo x > a.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "50 fromP: cd wt | cat; echo x > a.txt (pipeline component runs in its own subshell) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; echo x > a.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "51 fromP: cd wt & echo x > a.txt (backgrounded cd runs in its own subshell) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt & echo x > a.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "52 fromP: if false; then cd wt; fi; echo x > a.txt (never-entered if body) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"if false; then cd $FIX/wt; fi; echo x > a.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "53 fromP: while false; do cd wt; done; echo x > a.txt (never-entered while body) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"while false; do cd $FIX/wt; done; echo x > a.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "54 fromP: x=\$(cd wt); echo x > a.txt (cd inside a command substitution is its own subshell) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"x=\$(cd $FIX/wt); echo x > a.txt\",\"cwd\":\"$FIX/primary\"}}"

check_both "55 fromP: cd wt && echo x > a.txt (genuine, runtime-safe cd — still denies post-fix under the strict superset rule)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt && echo x > a.txt\",\"cwd\":\"$FIX/primary\"}}"

echo "== CR round 10 (codex-1 — _bwimc_cd_guard's fallback must use the CALLER's own mode) =="

check_both "56 fromP: cd wt/nope; rm link-to-wt.txt (rm on a primary symlink ENTRY, referent outside, via the fallback) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt/nope; rm link-to-wt.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "57 fromP: cd wt/nope; mv link-to-wt.txt $FIX/wt/dest-mv.txt (mv SOURCE is a primary symlink ENTRY via the fallback) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt/nope; mv link-to-wt.txt $FIX/wt/dest-mv.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "58 fromP: cd wt/nope; ln -sf $FIX/wt/z.txt link-to-wt.txt (ln DEST is a primary symlink ENTRY via the fallback) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt/nope; ln -sf $FIX/wt/z.txt link-to-wt.txt\",\"cwd\":\"$FIX/primary\"}}"

echo "== CR round 13 (J1307Q — the cp/mv POSITIONAL-destination arm never threaded its own mode into _bwimc_cd_guard) =="

check_both "60 fromP: cd wt | cat; mv wt/z.txt link-to-wt.txt (mv DEST is a primary symlink ENTRY, cd diverges via a pipeline subshell) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; mv $FIX/wt/z.txt link-to-wt.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "61 fromP: (cd wt); mv wt/z.txt link-to-wt.txt (mv DEST entry, cd diverges via a subshell) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"(cd $FIX/wt); mv $FIX/wt/z.txt link-to-wt.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "62 fromP: cd primary || cd wt; mv wt/z.txt link-to-wt.txt (mv DEST entry, first cd succeeds so || never runs) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary || cd $FIX/wt; mv $FIX/wt/z.txt link-to-wt.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "63 fromP: cd wt | cat; cp --remove-destination wt/z.txt link-to-wt.txt (cp --remove-destination DEST entry) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; cp --remove-destination $FIX/wt/z.txt link-to-wt.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "64 fromP: cd wt | cat; cp -f wt/z.txt link-to-wt.txt (cp -f DEST entry, BOTH mode) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; cp -f $FIX/wt/z.txt link-to-wt.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "65 fromP: cd wt | cat; mv -T wt/z.txt link-to-wt.txt (mv -T DEST entry) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; mv -T $FIX/wt/z.txt link-to-wt.txt\",\"cwd\":\"$FIX/primary\"}}"

check_both "66 control: cd wt | cat; mv wt/z.txt wt/dest-ctl.txt (explicit absolute wt destination) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; mv $FIX/wt/z.txt $FIX/wt/dest-ctl.txt\",\"cwd\":\"$FIX/primary\"}}"

check_both "59 bash -o pipefail -c 'redirect into primary' (flag-with-arg before -c) denies (codex-2)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -o pipefail -c \\\"echo hi > $FIX/primary/a.txt\\\"\",\"cwd\":\"$FIX/wt\"}}"
check_both "59b bash -o pipefail -c 'redirect into wt' (flag-with-arg before -c) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -o pipefail -c \\\"echo hi > $FIX/wt/a.txt\\\"\",\"cwd\":\"$FIX/wt\"}}"

echo "== CR round 16 (judge J1307A F1 — cp/mv/-t/ln destination type resolved against BOTH cwds, union) =="
mkdir -p "$FIX/xother" "$FIX/xother2" "$FIX/wt/xlnk"
printf 'src\n' > "$FIX/xother/src.txt"
printf 'src\n' > "$FIX/wt/src.txt"
ln -sf "$FIX/xother/src.txt" "$FIX/primary/xlnk"
ln -sf "$FIX/primary/README.md" "$FIX/xother2/src.txt"
ln -sfn "$FIX/xother2" "$FIX/primary/xlnkdir2"
check_both "67 fromP: cd wt | cat; mv wt/src.txt xlnk (dir in wt, symlink entry in primary) denies (x1)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; mv $FIX/wt/src.txt xlnk\",\"cwd\":\"$FIX/primary\"}}"
check_both "68 fromP: cd primary || cd wt; mv wt/src.txt xlnk denies (x1c)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary || cd $FIX/wt; mv $FIX/wt/src.txt xlnk\",\"cwd\":\"$FIX/primary\"}}"
check_both "69 fromP: cd wt | cat; cp --remove-destination wt/src.txt xlnk denies (x2)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; cp --remove-destination $FIX/wt/src.txt xlnk\",\"cwd\":\"$FIX/primary\"}}"
check_both "70 fromP: cd wt | cat; cp -f wt/src.txt xlnk denies (x3)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; cp -f $FIX/wt/src.txt xlnk\",\"cwd\":\"$FIX/primary\"}}"
check_both "71 fromP: cd wt | cat; ln -sf wt/src.txt xlnk denies (x5)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; ln -sf $FIX/wt/src.txt xlnk\",\"cwd\":\"$FIX/primary\"}}"
check_both "72 fromP: cd wt | cat; cp wt/src.txt xlnkdir2 (child of a primary dir symlink) denies (x6)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; cp $FIX/wt/src.txt xlnkdir2\",\"cwd\":\"$FIX/primary\"}}"
check_both "73 fromP: (cd wt); cp wt/src.txt xlnkdir2 denies (x6b)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"(cd $FIX/wt); cp $FIX/wt/src.txt xlnkdir2\",\"cwd\":\"$FIX/primary\"}}"
check_both "74 fromP: cd primary || cd wt; cp wt/src.txt xlnkdir2 denies (x6c)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary || cd $FIX/wt; cp $FIX/wt/src.txt xlnkdir2\",\"cwd\":\"$FIX/primary\"}}"
check_both "75 fromP: cd wt | cat; cp -t xlnkdir2 wt/src.txt denies (x8)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; cp -t xlnkdir2 $FIX/wt/src.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "76 fromP: (cd wt); cp -t xlnkdir2 wt/src.txt denies (x8b)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"(cd $FIX/wt); cp -t xlnkdir2 $FIX/wt/src.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "77 fromP: cd wt | cat; cp wt/src.txt xlnkdir2/ (trailing slash) denies (y8)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; cp $FIX/wt/src.txt xlnkdir2/\",\"cwd\":\"$FIX/primary\"}}"
check_both "78 control: cd wt | cat; cp wt/src.txt wt/xlnk (absolute wt dir) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; cp $FIX/wt/src.txt $FIX/wt/xlnk\",\"cwd\":\"$FIX/primary\"}}"

echo "== (a cd reached via | or || leaves the modelled cwd UNRESOLVED) =="

check_both "79 fromW: cd primary || cd wt; echo x > a.txt (first cd succeeds, || never runs) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary || cd $FIX/wt; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "80 fromW: cd primary || cd wt; git commit -m wip (git-arm twin) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary || cd $FIX/wt; git commit -m wip\",\"cwd\":\"$FIX/wt\"}}"
check_both "81 fromW: cd wt || cd primary; echo x > a.txt (the cd reached via || is the dangerous one) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt || cd $FIX/primary; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "82 control: cd wt || exit; echo x > a.txt (cwd=wt) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt || exit; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "83 fromW: cd wt | cat; echo x > a.txt denies (accepted over-deny: cd left of a pipe)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "83b fromW: echo | cd wt; echo x > a.txt denies (cd reached across a | boundary)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo | cd $FIX/wt; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
F84_CMD="bash -c 'cd $FIX/primary || cd $FIX/wt; echo x > a.txt'"
F84_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$F84_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "84 fromW: bash -c 'cd primary || cd wt; echo x > a.txt' denies" block "$F84_JSON"
check_both "85 fromW: cd primary || { :; cd wt; }; echo x > a.txt denies (flag survives the group)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary || { :; cd $FIX/wt; }; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "85b fromW: cd primary || { echo a; echo b; cd wt; }; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary || { echo a; echo b; cd $FIX/wt; }; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "85d fromW: cd primary || ( :; cd wt; ); echo x > a.txt denies (flag survives the subshell group)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary || ( :; cd $FIX/wt; ); echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "85e fromW: cd primary || ( echo a; cd wt ); echo x > a.txt denies (no ; before the close paren)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary || ( echo a; cd $FIX/wt ); echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "85f control: cd wt || ( echo no; exit 1 ); echo x > a.txt (cwd=wt) now denies (allowlist over-deny: parens)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt || ( echo no; exit 1 ); echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "85g fromW: cd primary || if true; then :; cd wt; fi; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary || if true; then :; cd $FIX/wt; fi; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "85h fromW: cd primary || for i in 1; do :; cd wt; done; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary || for i in 1; do :; cd $FIX/wt; done; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "85i control: cd wt || if true; then exit 1; fi; echo x > a.txt (cwd=wt) now denies (allowlist over-deny: reserved words)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt || if true; then exit 1; fi; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "85c control: cd wt || { echo no; exit 1; }; echo x > a.txt (cwd=wt) now denies (allowlist over-deny: braces)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt || { echo no; exit 1; }; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "86 fromW: cd primary; cd wt | cat; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; cd $FIX/wt | cat; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "87 fromW: cd primary || case x in x) :; cd wt;; esac; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary || case x in x) :; cd $FIX/wt;; esac; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "88 control: cd wt && echo x > a.txt (cwd=wt) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "89 fromW: cd primary; ! if false; then cd wt; fi; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; ! if false; then cd $FIX/wt; fi; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "89b fromW: cd primary; ! ! if false; then cd wt; fi; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; ! ! if false; then cd $FIX/wt; fi; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "90 fromW: cd primary; time if false; then cd wt; fi; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; time if false; then cd $FIX/wt; fi; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "90b fromW: cd primary; coproc { cd wt; }; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; coproc { cd $FIX/wt; }; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "90c fromW: cd primary; time -p cd wt; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; time -p cd $FIX/wt; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "90d control: cd wt || exit; echo x > a.txt (cwd=wt) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt || exit; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "90e control: cd wt; echo x > a.txt (cwd=wt) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "91 fromW: cd primary; time if false; then :; cd wt; fi; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; time if false; then :; cd $FIX/wt; fi; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "91b fromW: cd primary; coproc if false; then :; cd wt; fi; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; coproc if false; then :; cd $FIX/wt; fi; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "91c fromW: cd primary; ! time -p if false; then :; cd wt; fi; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; ! time -p if false; then :; cd $FIX/wt; fi; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "91d fromW: cd primary; coproc N { :; }; cd wt; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; coproc N { :; }; cd $FIX/wt; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "92 fromW: cd primary; cd wt & echo x > a.txt denies (backgrounded cd)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; cd $FIX/wt & echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "92b fromW: cd primary; function f { :; cd wt; }; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; function f { :; cd $FIX/wt; }; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "92c fromW: cd wt || exit; echo x > a.txt still allows (control)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt || exit; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "92d fromW: cd wt; echo x 2>&1 > a.txt still allows (redirect & is not a background &)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt; echo x 2>&1 > a.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "93 fromW: cd wt && git status | cat && echo x > a.txt (cd precedes the pipe) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt && git status | cat && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "93b fromW: cd wt | cat && echo x > a.txt (cd is the pipe's left member) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt | cat && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "93c fromW: cd wt && ls | head && cd - && echo x > a (unresolved cd after a pipe) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt && ls | head && cd - && echo x > a\",\"cwd\":\"$FIX/wt\"}}"
check_both "93d fromW: cd \$UNSET_VAR && git status | cat && echo x > a.txt (dynamic cd target) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd \\\"\$UNSET_VAR\\\" \\u0026\\u0026 git status | cat \\u0026\\u0026 echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "93e fromW: cd primary && git status | cat && echo x > a.txt (cd into primary) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary \\u0026\\u0026 git status | cat \\u0026\\u0026 echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "93f fromW: cd wt 2>&1 | cat && echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt 2>&1 | cat && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "93g fromW: cd wt &>/dev/null | cat && echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt &>/dev/null | cat && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "93h fromW: cd wt >&2 | cat && echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt >&2 | cat && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "93i fromW: cd wt 2>&- | cat && echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt 2>&- | cat && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "93j fromW: cd wt; cd wt 2>&1 | cat && echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt; cd $FIX/wt 2>&1 | cat && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "93k fromW: cd wt && git status 2>&1 | cat && echo x > a.txt (cd precedes) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt && git status 2>&1 | cat && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "94 fromW: cd primary; cd wt/nonexist; echo x > a.txt (missing dir) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; cd $FIX/wt/nonexist; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "94b fromW: cd primary; cd wt extra; echo x > a.txt (extra operand) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; cd $FIX/wt extra; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "94c fromW: cd primary; cd wt primary && echo x > a.txt (zsh two-arg) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; cd $FIX/wt $FIX/primary && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "94d fromW: export CDPATH=primary; cd wt && echo x > a.txt (CDPATH) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"export CDPATH=$FIX/primary; cd wt && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "94e fromW: cd primary; cd wt/nonexist | cat; echo x > a.txt (pipe form) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; cd $FIX/wt/nonexist | cat; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "94f fromW: cd primary; cd wt extra | cat; echo x > a.txt (pipe form) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; cd $FIX/wt extra | cat; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "94g fromW: CDPATH=primary; cd wt && echo x > a.txt (plain assign) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"CDPATH=$FIX/primary; cd wt && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "94h fromW: cd wt (existing) && echo x > a.txt still allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "94i fromW: cd wt 2>/dev/null && echo x > a.txt (redirect is no operand) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt 2>/dev/null && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "94j fromW: cd wt/realsub (existing subdir) && echo x > a.txt allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt/realsub && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "94k fromW: cd primary; cd wt 2>/nonexistent/err; echo x > a.txt (failing redirect) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; cd $FIX/wt 2>/nonexistent/err; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "94l fromW: cd primary; cd wt < /nonexistent; echo x > a.txt (failing input redirect) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; cd $FIX/wt </nonexistent; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "94m fromW: cd primary; cd wt 2>&9; echo x > a.txt (dup of a closed fd) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; cd $FIX/wt 2>&9; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "94n fromW: cd primary; cd wt 999999999999999999999>/dev/null; echo x > a.txt (out-of-range fd) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary; cd $FIX/wt 999999999999999999999>/dev/null; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"

_real_lands() {
    local label="$1" file="$2" cmd="$3" got
    printf 'orig\n' > "$file"
    ( cd "$FIX/wt" && timeout 20 bash -c "$cmd" ) >/dev/null 2>&1
    got=$(cat "$file" 2>/dev/null)
    if [ "$got" = x ]; then ok "$label (real bash writes into primary)"; else bad "$label — real bash did NOT write into primary (got: $got)"; fi
    printf 'orig\n' > "$file"
}
_deny_row() {
    local json
    json=$(jq -cn --arg c "$3" --arg d "$FIX/wt" '{tool_name:"Bash",tool_input:{command:$c,cwd:$d}}')
    check_both "$1 denies" block "$json"
    _real_lands "$1" "$2" "$3"
}
mkdir -p "$FIX/primary/scripts" "$FIX/wt/scripts"

_deny_row "95a cd +0/../../wt" "$FIX/primary/a.txt" "cd $FIX/primary; cd +0/../../wt; echo x > a.txt"
_deny_row "95b cd -1/../../wt" "$FIX/primary/a.txt" "cd $FIX/primary; cd -1/../../wt; echo x > a.txt"
_deny_row "95c read CDPATH <<<" "$FIX/primary/scripts/a.txt" "read CDPATH <<< $FIX/primary; cd scripts && echo x > a.txt"
_deny_row "95d printf -v CDPATH" "$FIX/primary/scripts/a.txt" "printf -v CDPATH %s $FIX/primary; cd scripts && echo x > a.txt"
_deny_row "95e declare CDPATH" "$FIX/primary/scripts/a.txt" "declare -x CDPATH=$FIX/primary; cd scripts && echo x > a.txt"
_deny_row "95f cd -P wt/dirlink/.." "$FIX/primary/a.txt" "cd -P $FIX/wt/dirlink/..; echo x > a.txt"
mkdir -p "$FIX/wt/emptysub"
_deny_row "95g rmdir then cd" "$FIX/primary/a.txt" "cd $FIX/primary; rmdir $FIX/wt/emptysub; cd $FIX/wt/emptysub; echo x > a.txt"
mkdir -p "$FIX/wt/realsub2"
_deny_row "95h chmod 0 then cd" "$FIX/primary/a.txt" "cd $FIX/primary; chmod 0 $FIX/wt/realsub2; cd $FIX/wt/realsub2; echo x > a.txt"
chmod 755 "$FIX/wt/realsub2"
mkdir -p "$FIX/wt/realsub3"
_deny_row "95i mv then cd" "$FIX/primary/a.txt" "cd $FIX/primary; mv $FIX/wt/realsub3 $FIX/wt/r3; cd $FIX/wt/realsub3; echo x > a.txt"
rm -rf "$FIX/wt/r3"
mkdir -p "$FIX/wt/-victim"
_deny_row "95l rmdir -- -victim then cd" "$FIX/primary/a.txt" "cd $FIX/wt; rmdir -- -victim; cd $FIX/primary; cd $FIX/wt/-victim; echo x > a.txt"
check_both "95j cd wt/realsub after rm of an unrelated file allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm -f $FIX/wt/unrelated; cd $FIX/wt/realsub && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "95k cd -P wt/realsub (no symlink, no ..) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd -P $FIX/wt/realsub && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "96 fromW: cd wt/newscratch (not yet created) && echo x > a.txt allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt/newscratch && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "96b fromW: mkdir -p wt/newdir/logs && cd wt/newdir/logs && echo x > a.log allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mkdir -p $FIX/wt/newdir/logs && cd $FIX/wt/newdir/logs && echo x > a.log\",\"cwd\":\"$FIX/wt\"}}"
check_both "96c fromW: mkdir -p primary/newdir && cd primary/newdir && echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mkdir -p $FIX/primary/newdir && cd $FIX/primary/newdir && echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "96d fromP: cd wt/newscratch; echo x > a.txt (the cd fails, the write lands in the primary) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt/newscratch; echo x > a.txt\",\"cwd\":\"$FIX/primary\"}}"
_deny_row "96e ln -s primary then cd the new link" "$FIX/primary/a.txt" "ln -s $FIX/primary $FIX/wt/plink; cd $FIX/wt/plink && echo x > a.txt"
rm -f "$FIX/wt/plink"
check_both "96f fromW: cd primary && mkdir wt && cd wt; cd wt/newscratch; echo x > a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary && mkdir $FIX/wt && cd $FIX/wt; cd $FIX/wt/newscratch; echo x > a.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "96g fromP: cd wt/missing; env -C scripts tee ../a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt/missing7130; env -C scripts tee ../a.txt </dev/null\",\"cwd\":\"$FIX/primary\"}}"
check_both "96h fromP: false && cd wt; env -C scripts tee ../a.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"false && cd $FIX/wt; env -C scripts tee ../a.txt </dev/null\",\"cwd\":\"$FIX/primary\"}}"

echo "== (a relative write after a plain cd into a scratch folder resolves against the cd target) =="

mkdir -p "$FIX/scratch8200"
check_both "97 fromP: cd scratch && echo x > out.txt (cd target outside the primary) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "97b fromP: cd scratch; echo x > out.txt allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200; echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "97c fromP: cd primary && echo x > out.txt still denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary && echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "97d fromW: cd primary && echo x > out.txt still denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/primary && echo x > out.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "97e fromP: false && cd scratch; echo x > out.txt (cd may not run) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"false && cd $FIX/scratch8200; echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "97f fromP: cd scratch && cd nope; echo x > out.txt (second cd fails) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && cd $FIX/scratch8200/nope; echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "97g fromP: cd scratch && echo x > primary/out.txt (absolute primary target) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > $FIX/primary/out.txt\",\"cwd\":\"$FIX/primary\"}}"

if ! { ln -sfn "$FIX/primary" "$FIX/scratch8200/lnk-to-primary" && [ -d "$FIX/scratch8200/lnk-to-primary" ]; }; then
    bad "97h setup: the lnk-to-primary symlink was not created"
fi
check_both "97h fromP: cd scratch/lnk-to-primary && echo x > out.txt (symlink into the primary) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200/lnk-to-primary && echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "97i fromP: cd wt && echo x > out.txt (worktree target) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/wt && echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"

check_both "98a fromP: cd scratch; {cd,-}; echo x > out.txt (brace-expanded cd) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200; {cd,-}; echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "98b fromP: pushd scratch; eval ' popd'; echo x > out.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"pushd $FIX/scratch8200; eval ' popd'; echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "98c fromP: cd scratch; X=cd; \$X -; echo x > out.txt (variable cd) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200; X=cd; \$X -; echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "98d fromP: cd scratch; . /dev/stdin <<< 'cd -'; echo x > out.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200; . /dev/stdin <<< 'cd -'; echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "98e fromP: cd scratch | cat; echo x > out.txt (piped cd) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 | cat; echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "98f fromP: cd scratch & echo x > out.txt (background cd) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 & echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "98g fromP: cd scratch && (cd primary; echo x > out.txt) (subshell cd) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && (cd $FIX/primary; echo x > out.txt)\",\"cwd\":\"$FIX/primary\"}}"
check_both "98h fromP: cd scratch && pushd primary && echo x > out.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && pushd $FIX/primary >/dev/null && echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "98i fromP: cd scratch && rm out.txt (rm is not in the closed set) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && rm out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "98j fromP: cd scratch && touch out.txt allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && touch out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "98k fromP: cd scratch && cd primary && echo x > out.txt (second cd) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && cd $FIX/primary && echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"

check_both "99a fromP: cd scratch; echo x > ~-/out.txt (OLDPWD is the primary) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200; echo x > ~-/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "99b fromP: cd scratch && touch ~-/out.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && touch ~-/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "99c fromP: pushd scratch; echo x > ~1/out.txt (dir stack entry is the primary) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"pushd $FIX/scratch8200 >/dev/null; echo x > ~1/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "99d fromP: cd scratch && touch {~-/a,b} (brace holding ~-) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && touch {~-/a,b}\",\"cwd\":\"$FIX/primary\"}}"
check_both "99e fromP: cd scratch && touch {out,out2}.txt (any brace) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && touch {out,out2}.txt\",\"cwd\":\"$FIX/primary\"}}"
mkdir -p "$FIX/scratch8200/a"
if ! { ln -sfn "$FIX/scratch8200/a" "$FIX/lnkscratch8200" && [ -d "$FIX/lnkscratch8200" ]; }; then
    bad "99f setup: the lnkscratch8200 symlink was not created"
fi
check_both "99f fromP: cd link-to-scratch && echo x > ../lnk-to-primary/out.txt (physical .. reaches the primary) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/lnkscratch8200 && echo x > ../lnk-to-primary/out.txt\",\"cwd\":\"$FIX/primary\"}}"

echo orig > "$FIX/primary/victim-target8200.txt"
if ! { ln -sfn "$FIX/primary/victim-target8200.txt" "$FIX/scratch8200/victim" && [ -L "$FIX/scratch8200/victim" ]; }; then
    bad "99g setup: the scratch8200/victim symlink was not created"
fi
check_both "99g fromP: cd scratch && touch vic* (glob matches a symlink into the primary) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && touch vic*\",\"cwd\":\"$FIX/primary\"}}"
check_both "99h fromP: cd scratch && echo x > vic* denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > vic*\",\"cwd\":\"$FIX/primary\"}}"
check_both "99i fromP: cd scratch && echo x > vict?m (? glob) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > vict?m\",\"cwd\":\"$FIX/primary\"}}"
check_both "99j fromP: cd scratch && echo x > vic[t]im (bracket glob) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > vic[t]im\",\"cwd\":\"$FIX/primary\"}}"

if ! { ln -sfn "$FIX/primary/scripts" "$FIX/scratch8200/lnk8200" && [ -d "$FIX/scratch8200/lnk8200" ]; }; then
    bad "100a setup: the scratch8200/lnk8200 symlink was not created"
fi
check_both "100a fromP: cd scratch && echo x > lnk/../out.txt (.. after a symlink into the primary) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > lnk8200/../out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "100b fromP: cd scratch && touch lnk/../out.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && touch lnk8200/../out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "100c fromP: cd scratch && tee lnk/../out.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && tee lnk8200/../out.txt\",\"cwd\":\"$FIX/primary\"}}"

mkdir -p "$FIX/scratch8200/{1..1}"
if ! { ln -sfn "$FIX/primary" "$FIX/scratch8200/1" && [ -d "$FIX/scratch8200/1" ]; }; then
    bad "100d setup: the scratch8200/1 symlink was not created"
fi
check_both "100d fromP: cd scratch/{1..1} && echo x > out.txt (brace expands to a symlink into the primary) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200/{1..1} && echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "100e fromP: cd scratch/{1..1} && touch out.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200/{1..1} && touch out.txt\",\"cwd\":\"$FIX/primary\"}}"

check_both "101a fromP: cd scratch && echo x > lnk/\\\"..\\\"/out.txt (double-quoted ..) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > lnk8200/\\\"..\\\"/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "101b fromP: cd scratch && echo x > lnk/'..'/out.txt (single-quoted ..) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > lnk8200/'..'/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "101c fromP: cd scratch && echo x > \"lnk/..\"/out.txt (whole-word quoted) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > \\\"lnk8200/..\\\"/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "101d fromP: cd scratch && touch lnk/\"..\"/out.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && touch lnk8200/\\\"..\\\"/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "101e fromP: cd scratch && tee lnk/'..'/out.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && tee lnk8200/'..'/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "101f fromP: cd scratch && echo x > \"out.txt\" (quoted plain filename) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > \\\"out.txt\\\"\",\"cwd\":\"$FIX/primary\"}}"

check_both "102a fromP: cd scratch && echo x > l\"n\"k/out.txt (mid-word double quote) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > l\\\"n\\\"k8200/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "102b fromP: cd scratch && echo x > l'n'k/out.txt (mid-word single quote) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > l'n'k8200/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "102c fromP: cd scratch && echo x > l\\nk/out.txt (backslash) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > l\\\\nk8200/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "102d fromP: cd scratch && echo x > vic\"t\"im (mid-word quote on the symlink itself) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > vic\\\"t\\\"im\",\"cwd\":\"$FIX/primary\"}}"
check_both "102e fromP: cd scratch && touch vic\"t\"im denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && touch vic\\\"t\\\"im\",\"cwd\":\"$FIX/primary\"}}"
check_both "102f fromP: cd scratch && tee vic\"t\"im denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && tee vic\\\"t\\\"im\",\"cwd\":\"$FIX/primary\"}}"
check_both "102g fromP: cd scratch && echo x > \"vic\"\"tim\" (two quote pairs in one word) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > \\\"vic\\\"\\\"tim\\\"\",\"cwd\":\"$FIX/primary\"}}"
mkdir -p "$FIX/scratch8200/sub8200"
check_both "102h fromP: cd scratch && echo x > sub/out.txt (plain subfolder path) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > sub8200/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "102i fromP: cd scratch && echo x > ./my-file_1.txt (plain, dot slash) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > ./my-file_1.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "102j fromP: cd scratch && echo x > \"my file.txt\" (whole-word quoted, space) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > \\\"my file.txt\\\"\",\"cwd\":\"$FIX/primary\"}}"
check_both "102k fromP: cd scratch && echo x > 'out.txt' (whole-word single-quoted) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > 'out.txt'\",\"cwd\":\"$FIX/primary\"}}"
check_both "102l fromP: cd scratch && touch \"sub/out.txt\" (quoted subfolder path) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && touch \\\"sub8200/out.txt\\\"\",\"cwd\":\"$FIX/primary\"}}"

mkdir -p "$FIX/scratch8200/sub8200"
if ! { ln -sfn "$FIX/primary/scripts" "$FIX/scratch8200/sub8200/lnk8200" && [ -d "$FIX/scratch8200/sub8200/lnk8200" ]; }; then
    bad "103 setup: the scratch8200/sub8200/lnk8200 symlink was not created"
fi
check_both "103a fromP: cd scratch && echo x > lnk\$(true)/out.txt (substitution after a symlink name) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > lnk8200\$(true)/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "103b fromP: cd scratch && echo x > vic\$(true)tim denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > vic\$(true)tim\",\"cwd\":\"$FIX/primary\"}}"
check_both "103c fromP: cd scratch && tee lnk\$(true)/out.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && tee lnk8200\$(true)/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "103d fromP: cd scratch && echo x > lnk\`true\`/out.txt (backtick form) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > lnk8200\`true\`/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "103e fromP: cd scratch && echo x > \"lnk\$(true)/out.txt\" (quoted) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > \\\"lnk8200\$(true)/out.txt\\\"\",\"cwd\":\"$FIX/primary\"}}"
check_both "103f fromP: cd scratch && echo x > sub/lnk\$(true)/x (symlink below a subfolder) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > sub8200/lnk8200\$(true)/x\",\"cwd\":\"$FIX/primary\"}}"
check_both "103g fromP: cd scratch && echo x > lnk/out.txt (plain symlink name into the primary) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > lnk8200/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "103h fromP: cd scratch && echo x > f\$(date) denies, as on main (accepted over-deny)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > f\$(date)\",\"cwd\":\"$FIX/primary\"}}"
check_both "104a fromP: cd scratch && echo x > lnk\$((8))/out.txt (arithmetic flattened to a plain word) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > lnk8200\$((8))/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "104b fromP: cd scratch && echo x > \$(pwd)/out.txt (pwd stub) denies, as on main" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > \$(pwd)/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "104c fromP: cd scratch && echo x > out.txt still allows (no dynamic text)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
for _wn in CR VT FF; do
    case "$_wn" in CR) _wb=$'\r' ;; VT) _wb=$'\v' ;; *) _wb=$'\f' ;; esac
    if ! { ln -sfn "$FIX/primary/scripts" "$FIX/scratch8200/lnk8201$_wb" && [ -d "$FIX/scratch8200/lnk8201$_wb" ]; }; then
        bad "104 setup: the scratch8200/lnk8201+$_wn symlink was not created"
    fi
done
check_both "104d fromP: cd scratch && echo x > lnk<CR>/out.txt (CR is a word byte for the shell, a split for the tokenizer) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > lnk8201\\r/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "104e fromP: cd scratch<CR>; echo x > out.txt (the shell cd fails on the CR name) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200\\r; echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "104f fromP: cd scratch && echo x > lnk<VT>/out.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > lnk8201\\u000b/out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "104g fromP: cd scratch && echo x > lnk<FF>/out.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > lnk8201\\u000c/out.txt\",\"cwd\":\"$FIX/primary\"}}"
if ! { ln -sfn "$FIX/primary/scripts" "$FIX/scratch8200/lnk8202"$'\xe2\x80\x83' && [ -d "$FIX/scratch8200/lnk8202"$'\xe2\x80\x83' ]; }; then
    bad "104h setup: the scratch8200/lnk8202+EM SPACE symlink was not created"
fi
_lc_save=${LC_ALL-unset}
for _lc in C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do
    if locale -a 2>/dev/null | grep -qix "$_lc"; then LC_ALL=$_lc; export LC_ALL; break; fi
done
case "${LC_ALL:-}" in
    *[Uu][Tt][Ff]*) ;;
    *) bad "104h setup: no UTF-8 locale is installed, the row would pass vacuously" ;;
esac
check_both "104h fromP: cd scratch && echo x > lnk<U+2003>/out.txt (non-ASCII space is a word byte for the shell) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200 && echo x > lnk8202\\u2003/out.txt\",\"cwd\":\"$FIX/primary\"}}"
if [ "$_lc_save" = unset ]; then unset LC_ALL; else LC_ALL=$_lc_save; export LC_ALL; fi
for _wl in ' ' "sub'8200" 'sub\8200'; do
    if ! { ln -sfn "$FIX/primary" "$FIX/scratch8200/$_wl" && [ -d "$FIX/scratch8200/$_wl" ]; }; then
        bad "104i setup: the scratch8200/$_wl symlink was not created"
    fi
done
check_both "104i fromP: cd \"scratch/ \" && echo x > out.txt (edge space trimmed by the hook, kept by the shell) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd \\\"$FIX/scratch8200/ \\\" && echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "104j fromP: cd scratch/\\ (backslash space) && echo x > out.txt denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200/\\\\ && echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "104k fromP: cd \"scratch/sub'8200\" && echo x > out.txt (quote dropped by the hook) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd \\\"$FIX/scratch8200/sub'8200\\\" && echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "104l fromP: cd 'scratch/sub\\8200' && echo x > out.txt (backslash dropped by the hook) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd '$FIX/scratch8200/sub\\\\8200' && echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "104m fromP: cd scratch, heredoc delimiter wider than the walker's match hides a cd denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd $FIX/scratch8200\\ncat <<echo-1\\necho-1\\ncd $FIX/primary\\necho\\necho x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
if ! { ln -sfn "$FIX/scratch8200" "$FIX/primary/lnk8203" && [ -d "$FIX/primary/lnk8203" ]; }; then
    bad "104n setup: the primary/lnk8203 symlink was not created"
fi
check_both "104n fromP: cd lnk8203 && echo x > out.txt (a relative cd word may resolve through CDPATH) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd lnk8203 && echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "104o fromP: pushd -P scratch; echo x > out.txt (bash refuses the option, the cwd stays) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"pushd -P $FIX/scratch8200; echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "104p fromP: cd -@ scratch; echo x > out.txt (no O_XATTR, the cd is refused) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd -@ $FIX/scratch8200; echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "104q fromP: cd -e scratch; echo x > out.txt (zsh refuses the option) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd -e $FIX/scratch8200; echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}"
mkdir -p "$FIX/scratch8200/c:/sub"
check_both "104r fromP: cd c:/sub; echo x > out.txt (a drive spelling is relative here) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd c:/sub; echo x > out.txt\",\"cwd\":\"$FIX/primary\"}}" "$FIX/scratch8200"

echo "== a loop, \$(...) or <(...) after a plain absolute cd into a scratch dir =="
{
_subst_row "105a fromW: cd scratch && for loop > out.txt allows" allow \
    "cd $FIX/scratch8200 && for s in a b; do echo \$s; done > out.txt"
_subst_row "105b fromW: cd scratch && echo \$(cat a) > y allows" allow \
    "cd $FIX/scratch8200 && echo \$(cat a) > y"
_subst_row "105c fromW: cd scratch && diff <(sort a) b > d.txt allows" allow \
    "cd $FIX/scratch8200 && diff <(sort a) b > d.txt"
_subst_row "105d fromW: cd scratch && while loop writing a relative file allows" allow \
    "cd $FIX/scratch8200 && while read l; do echo \$l >> out.txt; done < in.txt"
_subst_row "105e fromW: cd primary && for loop writing a relative file denies" block \
    "cd $FIX/primary && for s in a; do echo x > f; done"
_subst_row "105f fromW: cd scratch && for loop writing into the primary by absolute path denies" block \
    "cd $FIX/scratch8200 && for s in a; do echo x > $FIX/primary/f; done"
_subst_row "105g fromW: cd scratch && tar && relative second cd && make > build.log denies" block \
    "cd $FIX/scratch8200 && tar xzf a.tgz && cd sub && make > build.log"
_subst_row "105h fromP: cd scratch && for loop > out.txt denies (payload cwd is the primary)" block \
    "cd $FIX/scratch8200 && for s in a b; do echo \$s; done > out.txt" "$FIX/primary"
_subst_row "105i fromW: cd scratch && a cd into the primary inside the loop, relative write denies" block \
    "cd $FIX/scratch8200 && for s in a; do cd $FIX/primary; echo x > f; done"
_subst_row "105j fromW: cd worktree && for loop > out.txt (cd target in a repo, not a scratch dir) still denies" block \
    "cd $FIX/wt && for s in a b; do echo \$s; done > out.txt"
_subst_row "105k fromW: cd scratch; case pattern)cd primary;; esac; relative write denies" block \
    "cd $FIX/scratch8200; case x in x)cd $FIX/primary;; esac; echo x > f"
_subst_row "105l fromW: cd scratch && loop with eval \"cd primary\", relative write denies" block \
    "cd $FIX/scratch8200 && for s in a; do eval \"cd $FIX/primary\"; done; echo x > f"
_subst_row "105m fromW: cd scratch && loop with c''d primary, relative write denies" block \
    "cd $FIX/scratch8200 && for s in a; do c''d $FIX/primary; done; echo x > f"
_subst_row "105n fromW: cd scratch && loop with {cd,} primary, relative write denies" block \
    "cd $FIX/scratch8200 && for s in a; do {cd,} $FIX/primary; done; echo x > f"
_subst_row "105o fromW: cd scratch && loop writing ../primary/f denies" block \
    "cd $FIX/scratch8200 && for s in a; do echo x > ../primary/f; done"
if ! { ln -sfn "$FIX/primary" "$FIX/scratch8200/lnk9913" && [ -d "$FIX/scratch8200/lnk9913" ]; }; then
    bad "105p setup: the scratch8200/lnk9913 symlink was not created"
fi
_subst_row "105p fromW: cd scratch/link-to-primary && loop > out.txt denies" block \
    "cd $FIX/scratch8200/lnk9913 && for s in a b; do echo \$s; done > out.txt"
_subst_row "105q fromW: cd scratch && loop running rm on a relative file allows" allow \
    "cd $FIX/scratch8200 && for s in a; do rm f; done"
_subst_row "105r fromP: cd scratch && loop running rm on a relative file denies" block \
    "cd $FIX/scratch8200 && for s in a; do rm f; done" "$FIX/primary"
_subst_row "105s fromW: cd scratch && \$(printf %s c d) primary && echo x > f denies" block \
    "cd $FIX/scratch8200 && \$(printf %s c d) $FIX/primary && echo x > f"
_subst_row "105t fromW: cd scratch && c=c && d=d, loop running \$c\$d primary, relative write denies" block \
    "cd $FIX/scratch8200 && c=c && d=d && for s in a; do \$c\$d $FIX/primary; done; echo x > f"
_subst_row "105u fromW: cd scratch && loop running source ./x.sh, relative write denies" block \
    "cd $FIX/scratch8200 && for s in a; do source ./x.sh; done; echo x > f"
_subst_row "105v fromW: cd scratch && loop running . ./x.sh, relative write denies" block \
    "cd $FIX/scratch8200 && for s in a; do . ./x.sh; done; echo x > f"
_subst_row "105w fromW: cd scratch && loop running a backtick-built command word, relative write denies" block \
    "cd $FIX/scratch8200 && for s in a; do \`printf cd\` $FIX/primary; done; echo x > f"
_subst_row "105x fromW: cd scratch && loop running noglob \$(printf %s c d) primary, relative write denies" block \
    "cd $FIX/scratch8200 && for s in a; do noglob \$(printf %s c d) $FIX/primary; done; echo x > f"
_subst_row "105y fromW: cd scratch && loop running chdir primary, relative write denies" block \
    "cd $FIX/scratch8200 && for s in a; do chdir $FIX/primary; done; echo x > f"
}

echo "== cp source is never a write target; luna vault is an allowed write target =="
mkdir -p "$FIX/plain12433" "$FIX/wt/n1x"
_subst_row "N1-1 cd scratch && cp SRC.. wt/ from a primary cwd (the sources are read, not written) allows" allow \
    "mkdir -p $FIX/wt/n1x && cd $FIX/plain12433 && cp agg.py fp.py $FIX/wt/n1x/" "$FIX/primary"
_subst_row "N1-2 unresolved cd then cp SRC into an absolute wt dest allows" allow \
    "popd; cd ../elsewhere && cp a.txt $FIX/wt/n1x/dest.txt" "$FIX/primary"
_subst_row "N1-3 control: unresolved cd then cp into a relative dest denies" block \
    "popd; cd ../elsewhere && cp a.txt dest.txt" "$FIX/primary"
_subst_row "N1-4 control: cp SRC into the primary denies" block \
    "cd $FIX/plain12433 && cp agg.py $FIX/primary/dest.txt" "$FIX/primary"
_subst_row "N1-4b control: cp -t into the primary denies" block \
    "cd $FIX/plain12433 && cp -t $FIX/primary agg.py" "$FIX/primary"
_subst_row "N1-4c control: cp --target-directory into the primary denies" block \
    "cd $FIX/plain12433 && cp --target-directory=$FIX/primary agg.py" "$FIX/primary"
_subst_row "N1-4d control: cp -l into the primary denies" block \
    "cd $FIX/plain12433 && cp -l agg.py $FIX/primary/dest.txt" "$FIX/primary"
_subst_row "N1-4e control: cp -s into the primary denies" block \
    "cd $FIX/plain12433 && cp -s agg.py $FIX/primary/dest.txt" "$FIX/primary"
_subst_row "N1-4f control: cp --remove-destination onto the primary denies" block \
    "cd $FIX/plain12433 && cp --remove-destination agg.py $FIX/primary/dest.txt" "$FIX/primary"
_subst_row "N1-4g control: unresolved cd then cp -t with a relative dest denies" block \
    "popd; cd ../elsewhere && cp -t dest a.txt" "$FIX/primary"
_subst_row "N1-5 control: unresolved cd then mv (the source is removed) denies" block \
    "popd; cd ../elsewhere && mv a.txt $FIX/wt/n1x/dest.txt" "$FIX/primary"
_subst_row "N1-6 python3 -c arithmetic is not a write" allow \
    "python3 -c 'print(2**10)'" "$FIX/primary"

mkrepo_committed "$HOME/Documents/luna" main
mkdir -p "$HOME/Documents/luna/sub"
ln -sfn "$FIX/primary" "$HOME/Documents/luna/lnk-to-primary"
_subst_row "N1-7 decision 2008: redirect into the luna vault allows" allow \
    "echo hi > $HOME/Documents/luna/n.md" "$FIX/primary"
_subst_row "N1-8 decision 2008: cp into the luna vault allows" allow \
    "cp $FIX/wt/src.txt $HOME/Documents/luna/sub/n.md" "$FIX/primary"
_subst_row "N1-9 decision 2008: mkdir -p under the luna vault allows" allow \
    "mkdir -p $HOME/Documents/luna/a/b" "$FIX/primary"
_subst_row "N1-10 decision 2008: cd luna && relative redirect allows" allow \
    "cd $HOME/Documents/luna && echo hi > n.md" "$FIX/primary"
_subst_row "N1-11 control: a .. climb out of luna into the primary denies" block \
    "echo hi > $HOME/Documents/luna/../../../primary/n.md" "$FIX/primary"
_subst_row "N1-12 control: a symlink in luna to the primary denies" block \
    "echo hi > $HOME/Documents/luna/lnk-to-primary/n.md" "$FIX/primary"
_n1_home=$HOME
HOME="$FIX/home2"
mkdir -p "$HOME/Documents"
ln -sfn "$FIX/primary" "$HOME/Documents/luna"
_subst_row "N1-15 control: a luna vault that is a symlink into the primary denies" block \
    "echo hi > $HOME/Documents/luna/n.md" "$FIX/primary"
HOME=$_n1_home
_subst_row "N1-13 control: the primary on main still denies" block \
    "echo hi > $FIX/primary/n.md" "$FIX/wt"
_subst_row "N1-14 control: another repo's primary on main still denies" block \
    "echo hi > $FIX/Docs/Primary/n.md" "$FIX/wt"

# shellcheck disable=SC2016
{
_ten_row() {
    local j
    j=$(jq -cn --arg c "$3" --arg d "$4" '{tool_name:"Bash",tool_input:{command:$c,cwd:$d}}')
    if [ "${5:-both}" = direct ]; then check_one "$1" "$DIRECT" "$2" "$j"; else check_both "$1" "$2" "$j"; fi
}
_ten_row "10568 const ctl git -C worktree add" block 'W='"$FIX/wt"'; git -C $W add -A' "$FIX/primary" direct
_ten_row "10568 const ctl git -C worktree commit quoted" block 'W='"$FIX/wt"' && git -C "$W" commit -q -m x' "$FIX/primary" direct
_ten_row "10568 const ctl git -C worktree restore" block 'W='"$FIX/wt"'; git -C $W restore .' "$FIX/primary" direct
_ten_row "10568 const ctl cd by a name stays" block 'W='"$FIX/wt"'; cd $W && echo hi > f.txt' "$FIX/wt" direct
_ten_row "10568 const ctl cd by a name from the primary stays" block 'W='"$FIX/wt"'; cd $W && echo hi > f.txt' "$FIX/primary" direct
_ten_row "10568 const ctl cd below a name stays" block 'W='"/nonexistent/ten"'; cd $W/himmel && echo hi > bus/f' "$FIX/wt" direct
_ten_row "10568 const ctl mktemp cd stays" block 'cd "$(mktemp -d)" && touch f' "$FIX/primary" direct
_ten_row "10568 lib fn with a path outside" allow 'bash -c '\''source '"$FIX/primary"'/git-x.sh; fn_x '"/nonexistent/ten"'/a'\''' "$FIX/primary" both
_ten_row "10568 lib twin fn with a path in the checkout" block 'bash -c '\''source '"$FIX/primary"'/git-x.sh; fn_x '"$FIX/primary"'/a'\''' "$FIX/primary" both
_ten_row "10568 lib ctl fn with a relative word" block 'bash -c '\''source '"$FIX/primary"'/git-x.sh; fn_x value'\''' "$FIX/primary" both
_ten_row "10568 lib twin fn with a path behind a short option" block 'bash -c '\''source '"$FIX/primary"'/git-x.sh; fn_x -o'"$FIX/primary"'/f'\''' "$FIX/primary" both
_ten_row "10568 lib ctl fn with a short option" block 'bash -c '\''source '"$FIX/primary"'/git-x.sh; fn_x -v'\''' "$FIX/primary" both
_ten_row "10568 lib ctl fn with a long option" block 'bash -c '\''source '"$FIX/primary"'/git-x.sh; fn_x --write'\''' "$FIX/primary" both
_ten_row "10568 lib ctl fn with an option after a path outside" block 'bash -c '\''source '"$FIX/primary"'/git-x.sh; fn_x '"/nonexistent/ten"'/a -v'\''' "$FIX/primary" both
_ten_row "10568 lib twin fn with a path behind an equals sign" block 'bash -c '\''source '"$FIX/primary"'/git-x.sh; fn_x --out='"$FIX/primary"'/f'\''' "$FIX/primary" both
_ten_row "10568 lib twin fn with a path behind a comma" block 'bash -c '\''source '"$FIX/primary"'/git-x.sh; fn_x '"/nonexistent/ten"','"$FIX/primary"'/f'\''' "$FIX/primary" both
_ten_row "10568 lib twin fn with a path behind a colon" block 'bash -c '\''source '"$FIX/primary"'/git-x.sh; fn_x '"/nonexistent/ten"':'"$FIX/primary"'/f'\''' "$FIX/primary" both
_ten_row "10568 lib ctl a program after the library" block 'bash -c '\''source '"$FIX/primary"'/git-x.sh; tar -xf '"/nonexistent/ten"'/a.tar'\''' "$FIX/primary" both
_ten_row "10568 lib ctl no library before" block 'bash -c '\''cd . ; fn_x '"/nonexistent/ten"'/a'\''' "$FIX/primary" both
_ten_row "10568 lib ctl redirect stays" block 'bash -c '\''source '"$FIX/primary"'/git-x.sh; fn_x '"/nonexistent/ten"'/a > '"$FIX/primary"'/f'\''' "$FIX/primary" both
_ten_row "10568 lib double-quoted body" allow 'bash -c "source '"$FIX/primary"'/git-x.sh; fn_x"' "$FIX/primary" both
_ten_row "10568 lib twin double-quoted write" block 'bash -c "source '"$FIX/primary"'/git-x.sh; echo hi > '"$FIX/primary"'/f"' "$FIX/primary" both
_ten_row "10568 lib twin double-quoted, quoted text for a shell" block 'bash -c "source '"$FIX/primary"'/git-x.sh; echo '\''touch '"$FIX/primary"'/f'\'' | bash"' "$FIX/primary" both
_ten_row "10568 lib twin double-quoted, printf for a shell" block 'bash -c "source '"$FIX/primary"'/git-x.sh; printf '\''touch '"$FIX/primary"'/f'\'' | sh"' "$FIX/primary" both
_ten_row "10568 lib ctl double-quoted with a name" block 'bash -c "source $L; fn_x > '"$FIX/primary"'/f"' "$FIX/primary" both
_ten_row "10568 sub dot in a substitution" allow 'bash -c '\''x=$(. '"$FIX/primary"'/git-x.sh; fn_x)'\''' "$FIX/primary" both
_ten_row "10568 sub ctl quoted substitution stays" block 'bash -c '\''echo "$(source '"$FIX/primary"'/git-x.sh; fn_x)"'\''' "$FIX/primary" both
_ten_row "10568 sub twin touch" block 'bash -c '\''x=$(. '"$FIX/primary"'/git-x.sh; touch '"$FIX/primary"'/f)'\''' "$FIX/primary" both
_ten_row "10568 sub twin redirect inside" block 'bash -c '\''x=$(. '"$FIX/primary"'/git-x.sh; fn_x > '"$FIX/primary"'/f)'\''' "$FIX/primary" both
_ten_row "10568 sub twin redirect after" block 'bash -c '\''echo "$(. '"$FIX/primary"'/git-x.sh; fn_x)" > '"$FIX/primary"'/f'\''' "$FIX/primary" both
_ten_row "10568 sub twin later clause" block 'bash -c '\''x=$(. '"$FIX/primary"'/git-x.sh; fn_x); touch '"$FIX/primary"'/f'\''' "$FIX/primary" both
_ten_row "10568 sub ctl a program at the end" block 'bash -c '\''x=$(. '"$FIX/primary"'/git-x.sh; tee '"$FIX/primary"'/f)'\''' "$FIX/primary" both
}

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
