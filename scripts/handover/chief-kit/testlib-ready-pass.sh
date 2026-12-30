# shellcheck shell=bash
# git-env-ok: test fixture; its only git call is `git -C` on a suite-owned temp repo
# scripts/handover/chief-kit/testlib-ready-pass.sh - shared fixture for the
# suites that run go.sh for real. go.sh now runs ready-check.sh
# itself and refuses unless it passes, so a suite that only needs a GO written
# must make ready-check pass: a gh that answers ready-check's queries green, and
# an ok CR-ledger row for the head in the repo go.sh runs from.
# Sourced, never run. bash 3.2-safe.

# ready_pass_bin <dir> - write <dir>/gh. It answers ready-check.sh's queries
# green for head $READY_STUB_HEAD (export it before go.sh runs), and hands every
# other call to the next gh on PATH, so a suite's own gh stub keeps working.
# Prepend <dir> to PATH for the go.sh call only.
KP=${KP:-HIMMEL}
ready_pass_bin() {
    export GH_PR_SNAPSHOT_CACHE_DIR="$1/snapshot-cache"
    mkdir -p "$1" "$1/envroot" "$1/quota" || return 1
    READY_PASS_DIR="$1"
    export GH_READ_ENV_ROOT="$1/envroot" HIMMEL_QUOTA_DIR="$1/quota" READY_STUB_GATE_FILE="$1/owner-gate.mjs"
    mkdir -p "$1/mirror" || return 1
    export HIMMEL_JIRA_MIRROR="$1/mirror"
    printf '## Proof\n\nEvidence: none (class: comment-only; paths: scripts/, .github/, marketplace/, .coderabbit.yaml, .shellcheckrc, package.json) — ready-pass fixture: no recordable path\n' > "$1/mirror/$KP-1.md"
    printf "console.log('codeowner-review-gate: PASS — yotamleo has admin permission — not an outside PR');\n" > "$1/owner-gate.mjs"
    [ -z "${JIRA_CMD:-}" ] || [ "$JIRA_CMD" = "$1/jira" ] || export READY_PASS_JIRA_NEXT="$JIRA_CMD"
    cat > "$1/jira" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-} ${2:-}" = "release core-check" ]; then
    k=""
    while [ "$#" -gt 0 ]; do [ "$1" != --key ] || k="${2:-}"; shift; done
    echo "NOT-CORE $k"; exit 0
fi
[ -z "${READY_PASS_JIRA_NEXT:-}" ] || exec "$READY_PASS_JIRA_NEXT" "$@"
if [ "${1:-}" = get ] && [ "${READY_STUB_JIRA_DOWN:-0}" != 1 ]; then
    printf '%s\tTask\tIn Review\tt\n' "$2"
    [ -z "${READY_STUB_LABELS:-}" ] || printf 'Labels: %s\n' "$READY_STUB_LABELS"
    exit 0
fi
echo "ready-pass jira: unanswered: $*" >&2
exit 1
STUB
    chmod +x "$1/jira"
    export JIRA_CMD="$1/jira"
    cat > "$1/gh" <<'STUB'
#!/usr/bin/env bash
# READY_STUB_BODY / READY_STUB_TITLE (set, even to empty) replace the PR body and title a suite's GO is written for.
DEFAULT_SUMMARY='## User summary\nOperators can read what this change does for them without opening the ticket.\n\n'
DEFAULT_BODY='## Ticket coverage\n- ask: done\n\nRED then GREEN: the new row failed before the change\n'
[ -z "${READY_STUB_DEFAULT_BODY:-}" ] || DEFAULT_BODY="$READY_STUB_DEFAULT_BODY"
k=@@KP@@
DEFAULT_TITLE="fix(x): [$k-1] t (#1)"
t="${READY_STUB_TITLE-$DEFAULT_TITLE}"
while [ -n "${HIMMEL_JIRA_MIRROR:-}" ] && [[ "$t" =~ \[([A-Za-z][A-Za-z0-9]*-[0-9]+)\] ]]; do
    kk=$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:lower:]' '[:upper:]')
    [ -f "$HIMMEL_JIRA_MIRROR/$kk.md" ] || printf '## Proof\n\nEvidence: none (class: comment-only; paths: scripts/, .github/, marketplace/, .coderabbit.yaml, .shellcheckrc, package.json) — ready-pass fixture: no recordable path\n' > "$HIMMEL_JIRA_MIRROR/$kk.md"
    t=${t#*"${BASH_REMATCH[0]}"}
done
case "${READY_STUB_DEPENDABOT:-0}:$*" in
    1:"pr view "*"--json author "*) echo app/dependabot; exit 0 ;;
    1:*"api --paginate"*"/files --jq .[] | {filename"*) printf '{"filename":"package.json","status":"modified"}\n'; exit 0 ;;
    1:*"api --paginate"*"/files --jq "*) exit 0 ;;
esac
case "$*" in
    "repo view --json owner,name"*) printf '%s main\n' "${READY_STUB_NWO:-o/r}"; exit 0 ;;
    "pr view "*"--json headRefOid,state,title"*)
        [ "${READY_STUB_PRED_KEYLESS:-}" != 1 ] || { printf '{"headRefOid":"%s","state":"OPEN","title":"chore: keyless"}\n' "${READY_STUB_HEAD:-}"; exit 0; } ;;
    "pr view "*"--json headRefName,isCrossRepository") printf '{"headRefName":"%s","isCrossRepository":false}\n' "${READY_STUB_BRANCH:-b}"; exit 0 ;;
    "pr view "*"--json title,body"*)
        [ "${READY_STUB_TEXT_FAIL:-0}" != 1 ] || { echo "boom" >&2; exit 1; }
        jq -nc --arg t "${READY_STUB_TITLE-$DEFAULT_TITLE}" --arg b "$(printf '%b' "${READY_STUB_SUMMARY-$DEFAULT_SUMMARY}${READY_STUB_TEXT-${READY_STUB_BODY-$DEFAULT_BODY}}")" '{title: $t, body: $b}'; exit $? ;;
    "pr view "*" -R "*"--json title --jq .title")
        [ "${READY_STUB_TITLE_FAIL:-0}" != 1 ] || { echo "boom" >&2; exit 1; }
        printf '%s\n' "${READY_STUB_HOLD_TITLE-${READY_STUB_TITLE-$DEFAULT_TITLE}}"; exit 0 ;;
    # cr-disposition.sh check (go.sh): the PR's head branch.
    "pr view "*"--json headRefName"*) printf '%s\n' "${READY_STUB_BRANCH:-b}"; exit 0 ;;
    # trust_path_check (ready-check check 12): the default branch's list, then the
    # PR's head + file count and its file listing. Default = no trust path.
    *"contents/scripts/ci/ci-trust-paths.txt"*)
        [ "${READY_STUB_TRUST_LIST_FAIL:-0}" = 1 ] && { echo "boom" >&2; exit 1; }
        printf '^scripts/ci/\n^scripts/lib/\n'; exit 0 ;;
    "api repos/"*"/pulls/"*"/files --paginate"*) printf '%s\t\n' "${READY_STUB_TRUST_FILE:-scripts/x.sh}"; exit 0 ;;
    "api repos/"*"/pulls/"*"changed_files"*) printf '%s|1\n' "${READY_STUB_HEAD:-}"; exit 0 ;;
    *"--json headRefOid,mergeStateStatus"*) printf '%s %s\n' "${READY_STUB_HEAD:-}" "${READY_STUB_MSS:-CLEAN}"; exit 0 ;;
    *"--json statusCheckRollup"*) printf '%s' '[{"name":"build","status":"COMPLETED","conclusion":"SUCCESS"}]'; exit 0 ;;
    *"--json commits"*)
        [ -z "${READY_STUB_COMMITS:-}" ] || { printf '%s' "$READY_STUB_COMMITS" | jq -c '[.[] | {messageHeadline, messageBody}]'; exit 0; }
        printf '%s' '[{"messageHeadline":"fix(x): [@@KP@@-1] t (#1)","messageBody":"Platforms tested: linux\nSecurity reviewed: manual"}]'
        exit 0 ;;
    *"--json body"*) printf '%b' "${READY_STUB_SUMMARY-$DEFAULT_SUMMARY}${READY_STUB_BODY-$DEFAULT_BODY}"; exit 0 ;;
    # owner-review reads (ready-check's owner-review line): the base read, the required-set reads and the gate script,
    # answered as an owner PR whose gate script prints the rule-a PASS. Any other owner-review read hits the sentinel.
    # the quota probe the required-set read runs first: a healthy budget, never a call to GitHub
    "api -i graphql -f query={rateLimit{remaining}}"|"api -i user")
        printf 'HTTP/2.0 200 OK\r\nX-Ratelimit-Limit: 5000\r\nX-Ratelimit-Remaining: 4900\r\nX-Ratelimit-Reset: %s\r\n\r\n{}\n' "$(( $(date +%s) + 3000 ))"; exit 0 ;;
    "api repos/"*"/pulls/"*" --jq [.base.ref,.base.sha,.head.sha]|@tsv") printf 'main\t0123456789abcdef0123456789abcdef01234567\t%s\n' "${READY_STUB_HEAD:-}"; exit 0 ;;
    "api repos/{owner}/{repo}/rules/branches/"*)
        printf '%s' '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"codeowner-review-gate","integration_id":15368}]}}]'; exit 0 ;;
    "api repos/{owner}/{repo}/branches/"*"/protection/required_status_checks") echo "gh: Branch not protected (HTTP 404)" >&2; exit 1 ;;
    "api -H Accept: application/vnd.github.raw repos/"*"/contents/scripts/ci/codeowner-review-gate.mjs?ref="*) cat "${READY_STUB_GATE_FILE:?}"; exit $? ;;
    "api repos/"*"/collaborators/"*|"api -H Accept: application/vnd.github.raw repos/"*"/contents/.github/CODEOWNERS"*|"api --paginate repos/"*"/reviews?"*|"api --paginate repos/"*"/files?"*|"api repos/{owner}/{repo}/"*)
        printf '%s\n' "$*" >> "${READY_STUB_SENTINEL_LOG:-/dev/null}"; echo "ready-pass gh: unanswered owner-review read: $*" >&2; exit 1 ;;
    'api repos/'*'/pulls/'*) printf '%s\n' "${READY_STUB_HEAD:-}"; exit 0 ;;
    *':pullRequest(number:'*)
        jq -n --arg h "${READY_STUB_HEAD:-}" --arg mss "${READY_STUB_MSS:-CLEAN}" --arg args "$*" --arg b "${READY_STUB_GQL_BRANCH-${READY_STUB_BRANCH:-b}}" --arg t "${READY_STUB_TITLE-$DEFAULT_TITLE}" \
            --arg body "$(printf '%b' "${READY_STUB_SUMMARY-$DEFAULT_SUMMARY}${READY_STUB_BODY-$DEFAULT_BODY}")" '
            ($args | capture("p(?<n>[0-9]+):pullRequest").n) as $n |
            {data:{repository:{("p"+$n):{number:($n|tonumber),headRefOid:$h,headRefName:$b,title:$t,mergeStateStatus:$mss,reviewDecision:null,isCrossRepository:false,author:(if env.READY_STUB_DEPENDABOT == "1" then {__typename:"Bot",login:"dependabot",id:"BOT_stub"} else {__typename:"User",login:"yotamleo",id:"U_stub"} end),
                body:$body,
                commits:{nodes:[{commit:{oid:$h,messageHeadline:"fix(x): [@@KP@@-1] t (#1)",messageBody:"Platforms tested: linux\nSecurity reviewed: manual",parents:{totalCount:1}}}],pageInfo:{hasNextPage:false,endCursor:null}},
                reviewThreads:{nodes:[],pageInfo:{hasNextPage:false,endCursor:null}},
                statusCheckRollup:{contexts:{nodes:[{__typename:"CheckRun",name:"build",status:"COMPLETED",conclusion:"SUCCESS"}],pageInfo:{hasNextPage:false,endCursor:null}}}
            }}}}' \
            | jq -c --argjson c "${READY_STUB_COMMITS:-null}" '
                if $c == null then . else .data.repository |= with_entries(.value.commits.nodes = [$c[] | {commit: .}]) end'
        exit $? ;;
    # ready-check row 15 (CodeRabbit rate-limit advisory): no statuses at the head, so it
    # prints nothing. Unanswered, a suite whose own gh stub sits in front of this one
    # bounces the call between the two stubs until row 15's 20 s deadline.
    "api repos/"*"/commits/"*"/statuses"*) printf '[]\n'; exit 0 ;;
    *"commits(first:100)"*) exit 0 ;;
    *"api graphql"*) printf '0 false null\n'; exit 0 ;;
    *"api --paginate"*"/files"*'{filename'*) printf '{"filename":"scripts/x.sh","status":"modified"}\n'; exit 0 ;;
    *"api --paginate"*"/files"*'select(.status'*) exit 0 ;;
    *"api --paginate"*"/files"*) printf 'scripts/x.sh\n'; exit 0 ;;
esac
self=$(cd "$(dirname "$0")" && pwd)
IFS=:
for d in $PATH; do
    { [ "$d" = "$self" ] || [ "$(cd "$d" 2>/dev/null && pwd)" = "$self" ]; } && continue  # swallow-ok: an unreadable PATH entry yields empty, which never equals $self
    [ -x "$d/gh" ] && exec "$d/gh" "$@"
done
echo "ready-pass gh: no gh after $self on PATH for: $*" >&2
exit 1
STUB
sed -i.kpbak "s/@@KP@@/$KP/g" "$1/gh"; rm -f "$1/gh".kpbak  # prim-ok: test fixture placeholder fill
    chmod +x "$1/gh"
}

READY_PASS_CHIEFKIT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ready_pass_owner_review() {
    READY_STUB_SENTINEL_LOG="${READY_PASS_DIR:-/dev/null}/sentinel.log" bash "$READY_PASS_CHIEFKIT/ready-check.sh" --owner-review "${1:-83}" 2>/dev/null
}
# shellcheck disable=SC2034  # read by the suites that source this fixture
READY_PASS_OWNER_LINE='owner-review: not-required (rule-a: yotamleo has admin permission; check at head: none)'

READY_PASS_APPEND="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../cr" && pwd)/ledger-append.sh"
ready_pass_ledger() {
    local repo="$1" gd s
    shift
    gd=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir) || return 1
    for s in "$@"; do
        CR_LEDGER="$gd/cr-critic-scores.jsonl" bash "$READY_PASS_APPEND" avail \
            --branch b --head "$s" --model codex --status ok || return 1
    done
}

ready_pass_origin() {
    local repo="$1" base="${2:-}" gd
    git -C "$repo" remote get-url origin >/dev/null 2>&1 && return 0
    gd=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir) || return 1
    if [ -z "$base" ] && ! base=$(git -C "$repo" rev-parse -q --verify 'HEAD^{commit}'); then
        base=$(GIT_AUTHOR_DATE="@1 +0000" GIT_COMMITTER_DATE="@1 +0000" git -C "$repo" -c user.name=t -c user.email=t@example.com \
            commit-tree -m "chore: ready-pass base" "$(git -C "$repo" hash-object -t tree -w /dev/null)") || return 1
        git -C "$repo" update-ref HEAD "$base" || return 1
    fi
    git init -q --bare "$gd/ready-pass-origin.git" || return 1
    git -C "$repo" remote add origin "$gd/ready-pass-origin.git" || return 1
    git -C "$repo" push -q origin "$base:refs/heads/main" || return 1
    git -C "$repo" fetch -q origin "+refs/heads/main:refs/remotes/origin/main"
}

ready_pass_merge_main() {
    local repo="$1" gd mtip blob tree
    gd=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir) || return 1
    mtip=$(git -C "$repo" rev-parse --verify refs/remotes/origin/main) || return 1
    blob=$(printf '%s\n' "$mtip" | git -C "$repo" hash-object -w --stdin) || return 1
    rm -f "$gd/ready-pass-index"
    GIT_INDEX_FILE="$gd/ready-pass-index" git -C "$repo" read-tree "$mtip" || return 1
    GIT_INDEX_FILE="$gd/ready-pass-index" git -C "$repo" update-index --add --cacheinfo "100644,$blob,docs/main-${mtip:0:12}.md" || return 1
    tree=$(GIT_INDEX_FILE="$gd/ready-pass-index" git -C "$repo" write-tree) || return 1
    rm -f "$gd/ready-pass-index"
    mtip=$(git -C "$repo" -c user.name=t -c user.email=t@example.com commit-tree -p "$mtip" -m "chore: main moves on" "$tree") || return 1
    git -C "$repo" update-ref refs/remotes/origin/main "$mtip" || return 1
    case "$(git -C "$repo" remote get-url origin)" in
        */ready-pass-origin.git) git -C "$repo" push -q origin "$mtip:refs/heads/main" || return 1 ;;
    esac
    git -C "$repo" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false merge -q --no-ff --no-edit "$mtip" >/dev/null || return 1
    git -C "$repo" rev-parse HEAD
}

ready_pass_repo() {
    local repo="$1" label="${2:-head}" base blob rows tree key=HIMMEL
    ready_pass_origin "$repo" || return 1
    base=$(git -C "$repo" rev-parse refs/remotes/origin/main) || return 1
    blob=$(printf 'fixture\n' | git -C "$repo" hash-object -w --stdin) || return 1
    rows=$(git -C "$repo" ls-tree "$base") || return 1
    tree=$(printf '%s%s100644 blob %s\tready-pass-fixture.md\n' "$rows" "${rows:+$'\n'}" "$blob" | git -C "$repo" mktree) || return 1
    GIT_AUTHOR_DATE="@1 +0000" GIT_COMMITTER_DATE="@1 +0000" git -C "$repo" -c user.name=t -c user.email=t@example.com \
        commit-tree -p "$base" -m "feat(x): [$key-1] ready-pass $label" "$tree"
}

ready_pass_commit() {
    local repo="$1" parent="$2" path="$3" blob idx tree
    idx="$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)/ready-pass.idx" || return 1
    GIT_INDEX_FILE="$idx" git -C "$repo" read-tree "$parent" || return 1
    if [ "$#" -ge 4 ]; then
        blob=$(printf '%s\n' "$4" | git -C "$repo" hash-object -w --stdin) || return 1
        GIT_INDEX_FILE="$idx" git -C "$repo" update-index --add --cacheinfo "100644,$blob,$path" || return 1
    else
        GIT_INDEX_FILE="$idx" git -C "$repo" update-index --force-remove "$path" || return 1
    fi
    tree=$(GIT_INDEX_FILE="$idx" git -C "$repo" write-tree) || return 1
    git -C "$repo" -c user.name=t -c user.email=t@example.com commit-tree -p "$parent" -m "feat(x): [$KP-1] change $path" "$tree"
}
# shellcheck disable=SC2034  # read by the suites that source this fixture
READY_PASS_PROOF=scripts/evidence/drivers/himmel/1.sh
ready_pass_proof() { ready_pass_commit "$1" "$2" "$READY_PASS_PROOF" "$(printf '#!/usr/bin/env bash\n# verify: %s' "$3")"; }
