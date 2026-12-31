#!/usr/bin/env bash
# evidence: with one local branch nobody owns and one owned branch, chief.sh next and chief-target.sh register go on, and the successor's record names the first and not the second
# not-shown: a real GitHub (https://cli.github.com/manual/gh_pr_list), Jira or T3 thread list (all three are stubs), the daily start from the station pulse, a list that is too old or missing (both in test-branch-owners.sh), the owner check of the work folder (a stand-in reads the sandbox's nobody-owned root as root) and the timed run on the real repository
# verify: feature
# mutate: scripts/handover/chief-kit/branch-owners.py::out.append([status, ticket, branch, head,
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13410.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)"

while IFS= read -r v; do unset "$v"; done < <(env | sed -n 's/^\(GIT_[A-Z0-9_]*\)=.*/\1/p')
unset INVOCATION_ID
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$w/gitconfig" HOME="$w/u"
{ git config --global user.name fixture && git config --global user.email fixture; } || fail "no fixture identity"
export HIMMELCTL_CACHE_DIR="$w/cache" HANDOVER_REGISTRY="$w/no-registry.json" BRIDGE_ROOT="$w/bridge"
export HIMMEL_TEST_FIXTURE=1 HIMMEL_RELEASE_STATE_DIR="$w/releases" HIMMEL_CONFIG_DIR="$w/config" TICKET_STATUS_STATE_DIR="$w/tickets"
export HIMMEL_STATE_DIR="$w/state" HANDOVER_DIR="$w/handovers"
printf '[]\n' > "$w/no-prs.json"
printf '#!/bin/sh\nexit 0\n' > "$w/none.sh"
printf '#!/bin/sh\necho "# open-notes: complete n=0 unverified=0 merge_hidden=0 mirror_cursor_age_min=0"\n' > "$w/notes.sh"
printf '#!/bin/sh\necho "bank-preflight: worker=unknown five_hour=9.0 seven_day=91.0 extra_usage=n/a"\necho PROCEED\n' > "$w/bank.sh"
# shellcheck disable=SC2016
printf '#!/bin/sh\ncase "$1" in api) echo %s ;; *) echo "[]" ;; esac\n' "'{\"data\":{\"repository\":{\"c0\":null,\"c1\":null}}}'" > "$w/gh.sh"
printf '#!/bin/sh\nprintf "DEMO-101\\tTask\\tTo Do\\topen\\n"\n' > "$w/jira.sh"
printf '#!/bin/sh\necho %s\n' "'{\"threads\":[{\"threadId\":\"thr-a\",\"state\":\"running\"}]}'" > "$w/threads.sh"
export ORPHAN_PR_CHECK_PRS="$w/no-prs.json" CHIEF_DUTY_SWEEP_PRS="$w/no-prs.json" CHIEF_MUST_RESUME_ROWS="$w/none.sh"
export NEXT_DISPATCH_MIRROR="$w/mirror" HIMMEL_JIRA_MIRROR="$w/mirror" CHIEF_OPEN_NOTES="$w/notes.sh" ACTION_ZERO_SCRIPT="$w/none.sh"
export HANDOFF_FACTS_BANK="$w/bank.sh" HANDOFF_FACTS_PRS="$w/none.sh" CHIEF_TARGET_THREAD_LIST="sh $w/threads.sh"
export BRANCH_OWNERS_GH="sh $w/gh.sh" BRANCH_OWNERS_JIRA="sh $w/jira.sh" BRANCH_OWNERS_THREADS="sh $w/threads.sh" JIRA_PROJECT_KEY="DEMO"
mkdir -p "$HOME" "$w/bin" "$w/mirror" "$w/releases" "$w/handovers" "$w/repo/scripts" "$w/repo/docs"
cat > "$w/bin/stat" <<'EOF'
#!/bin/sh
out="$(/usr/bin/stat "$@")" || exit $?
[ "$1 $2 $out" != "-c %u 65534" ] || out=0
printf '%s\n' "$out"
EOF
chmod +x "$w/bin/stat"
export PATH="$w/bin:$PATH"

R="$w/repo"
git init -q -b main "$R" || fail "cannot make the scratch repository"
for e in "$src"/scripts/* "$src"/docs/*; do
    case "$e" in
        "$src/scripts/handover"|"$src/scripts/lib") cp -R "$e" "$R/scripts/" ;;
        "$src/docs/handover") cp -R "$e" "$R/docs/" ;;
        "$src"/scripts/*) ln -s "$e" "$R/scripts/${e##*/}" ;;
        *) ln -s "$e" "$R/docs/${e##*/}" ;;
    esac
done
mkdir -p "$R/.git/info"
printf '/scripts/\n/docs/\n' >> "$R/.git/info/exclude"
echo base > "$R/base.txt"
{ git -C "$R" add base.txt && git -C "$R" commit -qm base && git -C "$R" update-ref refs/remotes/origin/main main; } || fail "no base commit"
for b in nobody owned; do
    { git -C "$R" checkout -q -b "feat/demo-101-$b" main && echo work > "$R/$b.txt" && git -C "$R" add "$b.txt" && git -C "$R" commit -qm "$b" && git -C "$R" checkout -q main; } || fail "no unshipped branch"
done
{ cd "$w/handovers" && printf 'feat/demo-101-owned\tteam a\n' > branch-owners.tsv \
    && printf 'team a\tthr-a\n' > branch-teams.tsv && cd "$OLDPWD"; } || fail "no owner lists"

chief() { (cd "$R" && USER_SLUG=tester CHIEF_WORK_DIR="$w/work" bash scripts/handover/chief/chief.sh "$@"); }
out="$(chief new --bucket b 2>&1)" || { printf '%s\n' "$out" | tail -n 5; fail "chief new failed"; }
doc="$(find "$w/handovers" -name 'DEMO-nextleg-*A-chief.md')"
[ -f "$doc" ] || fail "chief new left no single chief document"

(cd "$R/scripts/handover/chief-kit" && python3 branch-owners.py collect --repo "$R") > "$w/collect.out" 2>&1; rc=$?
echo "1. the list is made -> rc $rc"
out="$(chief next --bucket b --doc "$doc" 2>&1)"; rc=$?
echo "2. chief next with a branch nobody owns -> rc $rc"
[ "$rc" = 0 ] || { printf '%s\n' "$out" | tail -n 5; fail "chief next did not go on"; }
succ="$(find "$w/handovers" -name 'DEMO-nextleg-*B-chief.md')"
[ -f "$succ" ] || fail "chief next left no single successor document"
grep -q '^  - feat/demo-101-nobody' "$succ" || fail "the successor's record does not name the branch nobody owns"
grep -q '^## First task: give these branches an owner' "$succ" || fail "the successor's record does not make it the first task"
echo "3. the successor's record names the branch nobody owns, as the first task"
! grep -q 'feat/demo-101-owned' "$succ" || fail "the successor's record names the owned branch"
echo "4. it does not name the owned one"

out="$(CP_STATE_DIR="$w/cp" bash "$R/scripts/handover/chief-kit/chief-target.sh" register --chief c1 --nwo acme/app --mode t3 --thread thr-a --doc "$doc" 2>&1)"; rc=$?
echo "5. registration with a branch nobody owns -> rc $rc"
{ [ "$rc" = 0 ] && grep -q '^  - feat/demo-101-nobody' <<<"$out"; } || fail "registration did not go on and name the branch"

echo "EVIDENCE-CLAIM holds"
